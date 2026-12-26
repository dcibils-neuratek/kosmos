/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A Bluetooth controller in software. `btsim.h` says what and why; the
 * section numbers are the Core specification's, Volume 4 Part E.
 */

#include "btsim.h"

#include <string.h>

#include "hci_decode.h"
#include "gap_decode.h"
#include "classic.h"
#include "intelfw.h"
#include "../../include/bytes.h"
#include "../../include/hciring.h"

/* Unknown HCI Command (Volume 1 Part F 1.3). */
#define STATUS_UNKNOWN_COMMAND  0x01u

/* What it answers beyond the setup (Volume 4 Part E 7). */
#define CMD_INQUIRY             0x0401u
#define CMD_INQUIRY_CANCEL      0x0402u
#define CMD_REMOTE_NAME         0x0419u
#define CMD_SET_EVENT_MASK      0x0C01u
#define CMD_WRITE_INQUIRY_MODE  0x0C45u
#define CMD_LE_SET_EVENT_MASK   0x2001u
#define CMD_LE_SCAN_PARAMETERS  0x200Bu
#define CMD_LE_SCAN_ENABLE      0x200Cu

/*
 * **The neighbours**, made up: addresses that are locally administered
 * (02h first) or random static (the two top bits set), so none is any real
 * device's.
 */
static const uint8_t K380[6]  = { 0x80, 0x03, 0x00, 0x53, 0x4B, 0x02 };
static const uint8_t BUDS[6]  = { 0x5B, 0xD5, 0x00, 0x53, 0x4B, 0x02 };
static const uint8_t M557[6]  = { 0x57, 0x55, 0x00, 0x53, 0x4B, 0x02 };

/* Peripheral, keyboard, limited discoverable: 00 25 40. */
#define K380_CLASS   0x002540u
/* Peripheral, pointing device, limited discoverable: 00 25 80. */
#define M557_CLASS   0x002580u
/* Audio and Rendering services; Audio/Video, wearable headset. */
#define BUDS_CLASS   0x240404u

/* 02:4B:4F:53:4D:4F, least significant byte first as HCI carries it. */
const uint8_t btsim_address[6] = { 0x4F, 0x4D, 0x53, 0x4F, 0x4B, 0x02 };

/*
 * Its features (Volume 2 Part C 3.3): what a dual-mode controller of
 * today has, so the stack's choices see what a real one shows - LE (bit
 * 38), Secure Simple Pairing (51), BR/EDR (37 clear), 3-slot and 5-slot
 * packets (0, 1), encryption (2), role switch (5), sniff mode (7),
 * and Extended Inquiry Response (48).
 */
static const uint8_t FEATURES[8] = {
    0xA7, 0x00, 0x00, 0x00, 0x40, 0x00, 0x09, 0x00,
};

/* The event mask a controller starts with (7.3.1): events 1 to 45. */
#define DEFAULT_MASK  0x00001FFFFFFFFFFFull

/* What the K380 types unless told otherwise: what runs `bt` at the
 * prompt, which is how a suite sees its keys arrive (`bluetooth.md` B5). */
#define K380_TEXT     "bt\n"

/* Whether the host would hear this event: Command Complete and Status
 * always, events 1 to 64 by their bit, code minus one (7.3.1). */
static bool unmasked(const struct btsim *s, uint8_t code)
{
    if (code == HCI_EVENT_COMMAND_COMPLETE || code == HCI_EVENT_COMMAND_STATUS
        || code == 0 || code > 64u) {
        return true;
    }
    return (s->event_mask >> (code - 1u) & 1u) != 0;
}

/* A packet into the queue as it is, its type byte first. */
void btsim_queue(struct btsim *s, const uint8_t *packet, unsigned length)
{
    unsigned at;

    if (s->count == BTSIM_QUEUE || length > BTSIM_PACKET_MAX) {
        s->dropped++;
        return;
    }

    at = (s->head + s->count) % BTSIM_QUEUE;
    memcpy(s->queue[at], packet, length);
    s->length[at] = (uint16_t)length;
    s->count++;
}

/* An event, queued after whatever is waiting; dropped and counted when
 * there is no room. */
void btsim_event(struct btsim *s, uint8_t code, const uint8_t *params,
                 unsigned length)
{
    uint8_t p[BTSIM_PACKET_MAX];

    if (3u + length > BTSIM_PACKET_MAX || length > 255u) {
        s->dropped++;
        return;
    }

    if (!unmasked(s, code)) {
        s->masked++;
        return;
    }

    p[0] = HCI_PACKET_EVENT;
    p[1] = code;
    p[2] = (uint8_t)length;

    if (length != 0) {
        memcpy(p + 3, params, length);
    }

    btsim_queue(s, p, 3u + length);
}

/* Command Complete for `opcode`: Num_HCI_Command_Packets 1, the status,
 * then `ret`. */
void btsim_complete(struct btsim *s, uint16_t opcode, uint8_t status,
                    const uint8_t *ret, unsigned length)
{
    uint8_t p[255];

    if (length > 251u) {
        s->dropped++;
        return;
    }

    p[0] = 1;
    put_le16(p + 1, opcode);
    p[3] = status;

    if (length != 0) {
        memcpy(p + 4, ret, length);
    }

    btsim_event(s, HCI_EVENT_COMMAND_COMPLETE, p, 4u + length);
}

/* Command Status: the command taken, its result to follow (7.7.15). */
void btsim_taken(struct btsim *s, uint16_t opcode, uint8_t result)
{
    uint8_t p[4];

    p[0] = result;
    p[1] = 1;
    put_le16(p + 2, opcode);
    btsim_event(s, HCI_EVENT_COMMAND_STATUS, p, 4);
}

/* One Classic neighbour, as an Extended Inquiry Result (7.7.38): its
 * address, its class, RSSI, and 240 bytes of EIR - a name, when it gives
 * one there. */
static void found_classic(struct btsim *s, const uint8_t address[6],
                          uint32_t class_of_device, int8_t rssi,
                          const char *name)
{
    uint8_t p[255];
    unsigned n = name != 0 ? (unsigned)strlen(name) : 0u;

    memset(p, 0, sizeof p);
    p[0] = 1;
    memcpy(p + 1, address, 6);
    p[7] = 1;                               /* page scan repetition R1 */
    p[9] = (uint8_t)class_of_device;
    p[10] = (uint8_t)(class_of_device >> 8);
    p[11] = (uint8_t)(class_of_device >> 16);
    p[14] = (uint8_t)rssi;

    if (n != 0) {
        p[15] = (uint8_t)(1u + n);
        p[16] = 0x09;                       /* Complete Local Name */
        memcpy(p + 17, name, n);
    }

    btsim_event(s, HCI_EVENT_EXTENDED_INQUIRY, p, 255);
}

/* The mouse's advertisement (7.7.65.2): connectable and undirected, a
 * random address, and its data - flags, appearance Mouse (03C2h), the HID
 * service, its name. */
static void found_mouse(struct btsim *s)
{
    static const uint8_t data[] = {
        2, 0x01, 0x06,
        3, 0x19, 0xC2, 0x03,
        3, 0x03, 0x12, 0x18,
        14, 0x09, 'M', 'X', ' ', 'A', 'n', 'y', 'w', 'h', 'e', 'r', 'e',
        ' ', '3',
    };
    uint8_t p[64];
    unsigned at = 0;

    p[at++] = HCI_LE_ADVERTISING_REPORT;
    p[at++] = 1;
    p[at++] = 0x00;                         /* ADV_IND */
    p[at++] = 0x01;                         /* a random address */
    memcpy(p + at, btsim_le_address, 6);
    at += 6;
    p[at++] = (uint8_t)sizeof data;
    memcpy(p + at, data, sizeof data);
    at += sizeof data;
    p[at++] = (uint8_t)(int8_t)-60;

    btsim_event(s, HCI_EVENT_LE_META, p, at);
}

/* Remote Name Request Complete (7.7.4) for whichever neighbour was asked:
 * the headphones answer "Pixel Buds", and an address that is not one of
 * them answers Page Timeout, as a device gone away would. */
static void remote_name(struct btsim *s, const uint8_t address[6])
{
    uint8_t p[255];
    const char *name = 0;

    if (memcmp(address, BUDS, 6) == 0) {
        name = "Pixel Buds";
    } else if (memcmp(address, K380, 6) == 0) {
        name = "Keyboard K380";
    } else if (memcmp(address, M557, 6) == 0) {
        name = "Mouse M557";
    }

    memset(p, 0, sizeof p);
    p[0] = name != 0 ? 0x00 : 0x04;         /* success, or Page Timeout */
    memcpy(p + 1, address, 6);

    if (name != 0) {
        memcpy(p + 7, name, strlen(name));
    }

    btsim_event(s, HCI_EVENT_REMOTE_NAME, p, 255);
}


/*---------------------------------------------- the K380 and the mouse */

/* Their link keys, made up as a controller would make them: sixteen bytes
 * no real device holds. */
static const uint8_t K380_KEY[16] = {
    0x4B, 0x4F, 0x53, 0x4D, 0x4F, 0x53, 0x2D, 0x4B,
    0x33, 0x38, 0x30, 0x2D, 0x6B, 0x65, 0x79, 0x21,
};
static const uint8_t M557_KEY[16] = {
    0x4B, 0x4F, 0x53, 0x4D, 0x4F, 0x53, 0x2D, 0x4D,
    0x35, 0x35, 0x37, 0x2D, 0x6B, 0x65, 0x79, 0x21,
};

/*
 * Their Report descriptors (HID 1.11 6.2.2). The K380: a keyboard laid out
 * as a boot keyboard under ID 1, five LEDs, and one Consumer usage under
 * ID 3. The mouse: five buttons, X and Y in 16 bits, and a wheel, under ID 2.
 */
static const uint8_t K380_DESCRIPTOR[] = {
    0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x85, 0x01,
    0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01,
    0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
    0x95, 0x01, 0x75, 0x08, 0x81, 0x01,
    0x95, 0x05, 0x75, 0x01, 0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x91, 0x02,
    0x95, 0x01, 0x75, 0x03, 0x91, 0x01,
    0x95, 0x06, 0x75, 0x08, 0x15, 0x00, 0x26, 0xFF, 0x00,
    0x05, 0x07, 0x19, 0x00, 0x2A, 0xFF, 0x00, 0x81, 0x00,
    0xC0,
    0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x03,
    0x75, 0x10, 0x95, 0x01, 0x15, 0x00, 0x26, 0x9C, 0x02,
    0x19, 0x00, 0x2A, 0x9C, 0x02, 0x81, 0x00,
    0xC0,
};
static const uint8_t M557_DESCRIPTOR[] = {
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x02, 0x09, 0x01, 0xA1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01,
    0x95, 0x05, 0x75, 0x01, 0x81, 0x02,
    0x95, 0x01, 0x75, 0x03, 0x81, 0x01,
    0x05, 0x01, 0x16, 0x01, 0x80, 0x26, 0xFF, 0x7F, 0x75, 0x10, 0x95, 0x02,
    0x09, 0x30, 0x09, 0x31, 0x81, 0x06,
    0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x01, 0x09, 0x38, 0x81, 0x06,
    0xC0, 0xC0,
};

static void device_start(struct btsim_classic *k, const uint8_t *address,
                          uint16_t handle, uint32_t cod, uint8_t io,
                          const uint8_t *key, const uint8_t *descriptor,
                          unsigned descriptor_length)
{
    k->address = address;
    k->handle = handle;
    k->cod = cod;
    k->io = io;
    k->link_key = key;
    k->descriptor = descriptor;
    k->descriptor_length = descriptor_length;
    k->piece = BTSIM_ACL_PIECE;
}

static struct btsim_classic *by_address(struct btsim *s, const uint8_t *p,
                                        unsigned length)
{
    if (length < 6u) {
        return 0;
    }
    return memcmp(p, K380, 6) == 0 ? &s->k380
         : memcmp(p, M557, 6) == 0 ? &s->mouse : 0;
}

static struct btsim_classic *by_handle(struct btsim *s, uint16_t handle)
{
    return s->k380.connected && handle == s->k380.handle ? &s->k380
         : s->mouse.connected && handle == s->mouse.handle ? &s->mouse : 0;
}

static void with_address(struct btsim *s, const struct btsim_classic *k,
                         uint8_t code, uint8_t status_first, uint8_t status,
                         const uint8_t *after, unsigned n)
{
    uint8_t p[32];
    unsigned at = 0;

    if (status_first) {
        p[at++] = status;
    }
    memcpy(p + at, k->address, 6);
    at += 6;
    if (n != 0) {
        memcpy(p + at, after, n);
        at += n;
    }
    btsim_event(s, code, p, at);
}

static void connection_complete(struct btsim *s, const struct btsim_classic *k,
                                uint8_t status)
{
    uint8_t p[11];

    p[0] = status;
    put_le16(p + 1, k->handle);
    memcpy(p + 3, k->address, 6);
    p[9] = 0x01;                            /* ACL */
    p[10] = 0x00;                           /* not encrypted */
    btsim_event(s, HCI_EVENT_CONNECTION_COMPLETE, p, 11);
}

static void with_handle(struct btsim *s, const struct btsim_classic *k,
                        uint8_t code, uint8_t status, int last)
{
    uint8_t p[4];

    p[0] = status;
    put_le16(p + 1, k->handle);
    p[3] = (uint8_t)last;
    btsim_event(s, code, p, last < 0 ? 3u : 4u);
}

/* A new connection: nothing of the last one's channels. */
static void fresh(struct btsim_classic *k)
{
    k->connected = true;
    k->authenticated = k->encrypted = false;
    k->self_auth = false;
    k->control_host = k->interrupt_host = 0;
    k->control_ours = k->control_theirs = false;
    k->interrupt_ours = k->interrupt_theirs = false;
    k->asked_interrupt = k->on = k->report_protocol = false;
    k->sdp_host = 0;
    k->sdp_ours = k->sdp_theirs = false;
    memset(&k->rx, 0, sizeof k->rx);
}

static void gone(struct btsim *s, struct btsim_classic *k, uint8_t reason)
{
    with_handle(s, k, HCI_EVENT_DISCONNECTED, 0, reason);
    k->connected = false;
    k->calling = false;
}

/*
 * **A frame from a device to the host**, cut into ACL packets of at most
 * `piece` bytes - a start, then continuations - as a controller hands up
 * what came over the air in one-slot packets (Volume 4 Part E 5.4.2).
 */
static void send_frame(struct btsim *s, const struct btsim_classic *k, uint16_t cid,
                  const uint8_t *data, unsigned length)
{
    uint8_t f[256], packet[BTSIM_PACKET_MAX];
    unsigned at = 0, piece = k->piece != 0 ? k->piece : 1u;

    if (4u + length > sizeof f) {
        s->dropped++;
        return;
    }

    /* The basic L2CAP header: the payload's length, the channel (Volume 3
     * Part A 3.1). */
    put_le16(f, (uint16_t)length);
    put_le16(f + 2, cid);
    memcpy(f + 4, data, length);
    length += 4u;

    while (at < length) {
        unsigned n = length - at < piece ? length - at : piece;

        packet[0] = HCI_PACKET_ACL;
        put_le16(packet + 1, (uint16_t)(k->handle | (at == 0 ? 2u : 1u) << 12));
        put_le16(packet + 3, (uint16_t)n);
        memcpy(packet + 5, f + at, n);
        btsim_queue(s, packet, 5u + n);
        at += n;
    }
}

/* One signalling command from a device (Volume 3 Part A 4). */
static void signal_to(struct btsim *s, const struct btsim_classic *k,
                      uint8_t code, uint8_t ident, const uint8_t *data,
                      unsigned length)
{
    uint8_t c[48];

    c[0] = code;
    c[1] = ident;
    put_le16(c + 2, (uint16_t)length);
    memcpy(c + 4, data, length);
    send_frame(s, k, 0x0001, c, 4u + length);
}

static uint8_t next_ident(struct btsim_classic *k)
{
    k->ident = (uint8_t)(k->ident == 255u || k->ident == 0 ? 1u : k->ident + 1u);
    return k->ident;
}

/* Its Configuration Request to the host's CID: an MTU of 672 (4.4). */
static void configure(struct btsim *s, struct btsim_classic *k,
                      uint16_t host_cid)
{
    uint8_t d[8];

    put_le16(d, host_cid);
    put_le16(d + 2, 0);
    d[4] = 0x01;
    d[5] = 2;
    put_le16(d + 6, 672);
    signal_to(s, k, 0x04, next_ident(k), d, 8);
}

/* A Connection Request of its own, for a HID PSM, from its CID (4.2). */
static void open_channel(struct btsim *s, struct btsim_classic *k, uint16_t psm,
                    uint16_t own)
{
    uint8_t d[4];

    put_le16(d, psm);
    put_le16(d + 2, own);
    signal_to(s, k, 0x02, next_ident(k), d, 4);
}

/* A character as a boot keyboard's usage and modifiers (HID Usage Tables
 * 10): letters, digits, space and Return are all it needs to type. */
static bool usage_of(char ch, uint8_t *usage, uint8_t *modifiers)
{
    *modifiers = 0;

    if (ch >= 'a' && ch <= 'z') {
        *usage = (uint8_t)(0x04 + (ch - 'a'));
    } else if (ch >= 'A' && ch <= 'Z') {
        *usage = (uint8_t)(0x04 + (ch - 'A'));
        *modifiers = 0x02;                  /* left shift */
    } else if (ch >= '1' && ch <= '9') {
        *usage = (uint8_t)(0x1E + (ch - '1'));
    } else if (ch == '0') {
        *usage = 0x27;
    } else if (ch == '\n') {
        *usage = 0x28;
    } else if (ch == ' ') {
        *usage = 0x2C;
    } else {
        return false;
    }
    return true;
}

/* The K380's text typed: a report with the key down, one with every key
 * up - DATA Input, ID 1, eight bytes, the same in either protocol. */
static void type_text(struct btsim *s, struct btsim_classic *k)
{
    const char *t = k->text;
    unsigned i;

    for (i = 0; t != 0 && t[i] != 0 && i < 16u; i++) {
        uint8_t r[10] = { 0xA1, 0x01, 0, 0, 0, 0, 0, 0, 0, 0 };

        if (!usage_of(t[i], &r[4], &r[2])) {
            continue;
        }
        send_frame(s, k, k->interrupt_host, r, 10);
        memset(r + 2, 0, 8);
        send_frame(s, k, k->interrupt_host, r, 10);
        k->reports += 2;
    }
}

/* One mouse report, in the protocol that is on: boot's three bytes and a
 * wheel, or its descriptor's six. */
static void mouse_report(struct btsim *s, struct btsim_classic *k,
                         uint8_t buttons, int dx, int dy, int wheel)
{
    uint8_t r[8] = { 0xA1, 0x02, buttons };
    unsigned n;

    if (k->report_protocol) {
        put_le16(r + 3, (uint16_t)dx);
        put_le16(r + 5, (uint16_t)dy);
        r[7] = (uint8_t)wheel;
        n = 8;
    } else {
        r[3] = (uint8_t)(dx < -127 ? -127 : dx > 127 ? 127 : dx);
        r[4] = (uint8_t)(dy < -127 ? -127 : dy > 127 ? 127 : dy);
        r[5] = (uint8_t)wheel;
        n = 6;
    }
    send_frame(s, k, k->interrupt_host, r, n);
    k->reports++;
}

static void mouse_move(struct btsim *s, struct btsim_classic *k)
{
    mouse_report(s, k, 0, BTSIM_MOUSE_DX, BTSIM_MOUSE_DY, 1);
    mouse_report(s, k, 1, 0, 0, 0);
    mouse_report(s, k, 0, 0, 0, 0);
}

/* Both channels configured both ways, and it called: the interrupt
 * channel next, as HID opens control first (HID 1.1 7.2). */
static void progress(struct btsim *s, struct btsim_classic *k)
{
    if (k->calling && k->control_ours && k->control_theirs
        && !k->asked_interrupt) {
        k->asked_interrupt = true;
        open_channel(s, k, 0x0013, BTSIM_K380_INTERRUPT);
    }
}

/* The host's CID for one of its own. */
static uint16_t *host_cid(struct btsim_classic *k, uint16_t own)
{
    return own == BTSIM_K380_CONTROL ? &k->control_host
         : own == BTSIM_K380_INTERRUPT ? &k->interrupt_host
         : own == BTSIM_SDP_CID ? &k->sdp_host : 0;
}

static void configured(struct btsim_classic *k, uint16_t own, bool ours)
{
    bool *flag = own == BTSIM_K380_CONTROL
                 ? (ours ? &k->control_ours : &k->control_theirs)
               : own == BTSIM_K380_INTERRUPT
                 ? (ours ? &k->interrupt_ours : &k->interrupt_theirs)
               : own == BTSIM_SDP_CID ? (ours ? &k->sdp_ours : &k->sdp_theirs)
               : 0;

    if (flag != 0) {
        *flag = true;
    }
}

static void signalling(struct btsim *s, struct btsim_classic *k,
                       const uint8_t *f, unsigned n)
{
    unsigned at = 0;

    while (n - at >= 4u) {
        uint8_t code = f[at], ident = f[at + 1];
        unsigned len = get_le16(f + at + 2);
        const uint8_t *d = f + at + 4;
        uint8_t r[16];

        if (n - at - 4u < len) {
            return;
        }
        at += 4u + len;

        if (code == 0x02 && len >= 4u) {            /* Connection Request */
            uint16_t psm = get_le16(d), scid = get_le16(d + 2);
            uint16_t own = psm == 0x0011 ? BTSIM_K380_CONTROL
                         : psm == 0x0013 ? BTSIM_K380_INTERRUPT
                         : psm == 0x0001 ? BTSIM_SDP_CID : 0;
            /* HID's channels wait for encryption; SDP's does not. */
            uint16_t result = own == 0 ? 0x0002
                            : !k->encrypted && own != BTSIM_SDP_CID ? 0x0003
                            : 0x0000;

            put_le16(r, result == 0 ? own : 0);
            put_le16(r + 2, scid);
            put_le16(r + 4, result);
            put_le16(r + 6, 0);
            signal_to(s, k, 0x03, ident, r, 8);
            if (result == 0) {
                if (own == BTSIM_SDP_CID) {
                    k->sdp_ours = k->sdp_theirs = false;
                }
                *host_cid(k, own) = scid;
                configure(s, k, scid);
            }
        } else if (code == 0x03 && len >= 8u) {     /* Connection Response */
            uint16_t dcid = get_le16(d), scid = get_le16(d + 2);
            uint16_t *host = host_cid(k, scid);

            if (host != 0 && get_le16(d + 4) == 0) {
                *host = dcid;
                configure(s, k, dcid);
            }
        } else if (code == 0x04 && len >= 4u) {     /* Configuration Request */
            uint16_t own = get_le16(d);
            uint16_t *host = host_cid(k, own);

            put_le16(r, host != 0 ? *host : 0);
            put_le16(r + 2, 0);
            put_le16(r + 4, host != 0 ? 0x0000 : 0x0002);
            signal_to(s, k, 0x05, ident, r, 6);
            configured(k, own, false);
        } else if (code == 0x05 && len >= 6u) {     /* Configuration Response */
            if (get_le16(d + 4) == 0) {
                configured(k, get_le16(d), true);
            }
        } else if (code == 0x06 && len >= 4u) {     /* Disconnection Request */
            uint16_t *host = host_cid(k, get_le16(d));

            signal_to(s, k, 0x07, ident, d, 4);
            if (host != 0) {
                *host = 0;
            }
        } else if (code == 0x0A && len >= 2u) {     /* Information Request */
            put_le16(r, get_le16(d));
            put_le16(r + 2, 0x0001);                /* not supported */
            signal_to(s, k, 0x0B, ident, r, 4);
        } else if (code != 0x01 && code != 0x07 && code != 0x0B) {
            put_le16(r, 0x0000);                    /* not understood */
            signal_to(s, k, 0x01, ident, r, 2);
        }

        progress(s, k);
    }
}

/* What the host says on HID's control channel: SET_PROTOCOL, boot or
 * report, is answered HANDSHAKE successful, and the input starts. */
static void control(struct btsim *s, struct btsim_classic *k,
                    const uint8_t *d, unsigned n)
{
    uint8_t answer = 0x00;                  /* HANDSHAKE, successful */

    if (n != 1u || (d[0] != 0x70 && d[0] != 0x71)) {
        answer = 0x03;                      /* HANDSHAKE, unsupported */
    }
    send_frame(s, k, k->control_host, &answer, 1);

    if (answer == 0x00 && !k->on) {
        k->on = true;
        k->report_protocol = d[0] == 0x71;
        if (k->interrupt_host != 0 && k == &s->k380) {
            type_text(s, k);
        } else if (k->interrupt_host != 0) {
            mouse_move(s, k);
        }
    }
}

/*
 * **Its SDP record**, asked for by a Service Search Attribute Request
 * (Volume 3 Part B 4.7): one record, holding HIDDescriptorList (HID 1.1
 * 5.3.4.11) with its Report descriptor. The attribute lists go in parts of
 * at most `BTSIM_SDP_PART` bytes, each with a two-byte continuation state -
 * where the next part starts - so the host must ask again.
 */
static void sdp(struct btsim *s, struct btsim_classic *k, const uint8_t *d,
                unsigned n)
{
    uint8_t lists[200], pdu[BTSIM_SDP_PART + 16];
    unsigned total, from = 0, part, at;

    k->sdp_asked++;
    if (n < 7u || d[0] != 0x06) {
        return;
    }

    /* Past the search pattern, the byte count and the attribute list,
     * each sequence's length in its second byte: the continuation. */
    at = 5u + 2u + d[6];
    at += 2u;
    if (at + 2u > n) {
        return;
    }
    at += 2u + d[at + 1];
    if (at < n && d[at] == 2u && at + 3u <= n) {
        from = (unsigned)d[at + 1] << 8 | d[at + 2];
    }

    /* DES{ DES{ uint16 0206h, DES{ DES{ uint8 22h, text descriptor } } } } */
    at = 0;
    lists[at++] = 0x35;
    lists[at++] = (uint8_t)(k->descriptor_length + 13u);
    lists[at++] = 0x35;
    lists[at++] = (uint8_t)(k->descriptor_length + 11u);
    lists[at++] = 0x09;
    lists[at++] = 0x02;
    lists[at++] = 0x06;
    lists[at++] = 0x35;
    lists[at++] = (uint8_t)(k->descriptor_length + 6u);
    lists[at++] = 0x35;
    lists[at++] = (uint8_t)(k->descriptor_length + 4u);
    lists[at++] = 0x08;
    lists[at++] = 0x22;
    lists[at++] = 0x25;
    lists[at++] = (uint8_t)k->descriptor_length;
    memcpy(lists + at, k->descriptor, k->descriptor_length);
    total = at + k->descriptor_length;

    if (from > total) {
        from = total;
    }
    part = total - from < BTSIM_SDP_PART ? total - from : BTSIM_SDP_PART;

    pdu[0] = 0x07;
    pdu[1] = d[1];
    pdu[2] = d[2];
    pdu[5] = (uint8_t)(part >> 8);
    pdu[6] = (uint8_t)part;
    memcpy(pdu + 7, lists + from, part);
    at = 7u + part;
    if (from + part < total) {
        pdu[at++] = 2;
        pdu[at++] = (uint8_t)((from + part) >> 8);
        pdu[at++] = (uint8_t)(from + part);
    } else {
        pdu[at++] = 0;
    }
    pdu[3] = (uint8_t)((at - 5u) >> 8);
    pdu[4] = (uint8_t)(at - 5u);
    send_frame(s, k, k->sdp_host, pdu, at);
}

/* ACL from the host: a buffer given back for each packet, as a controller
 * does once it has sent it (7.7.19), and each whole frame read. */
static void device_acl(struct btsim *s, const uint8_t *packet,
                        unsigned length)
{
    struct btsim_classic *k;
    struct hci_acl p;
    uint8_t done[5];

    s->acl_taken++;

    if (!hci_decode_acl(packet, length, &p)
        || (k = by_handle(s, p.handle)) == 0) {
        s->acl_refused++;
        return;
    }

    done[0] = 1;
    put_le16(done + 1, k->handle);
    put_le16(done + 3, 1);
    btsim_event(s, HCI_EVENT_COMPLETED_PACKETS, done, 5);

    if (hci_acl_assemble(&k->rx, &p) != HCI_ACL_WHOLE) {
        return;
    }

    {
        const uint8_t *f = k->rx.bytes;
        uint16_t cid = get_le16(f + 2);

        if (cid == 0x0001) {
            signalling(s, k, f + 4, k->rx.have - 4u);
        } else if (cid == BTSIM_K380_CONTROL && k->control_host != 0) {
            control(s, k, f + 4, k->rx.have - 4u);
        } else if (cid == BTSIM_SDP_CID && k->sdp_host != 0) {
            sdp(s, k, f + 4, k->rx.have - 4u);
        }
    }
}

/* A key made: kept, and said to the host's controller with its type. */
static void paired(struct btsim *s, struct btsim_classic *k, uint8_t type)
{
    uint8_t key[17];

    with_address(s, k, HCI_EVENT_PAIRING_COMPLETE, 1, 0, 0, 0);
    k->paired = true;
    memcpy(k->key, k->link_key, 16);
    memcpy(key, k->link_key, 16);
    key[16] = type;
    with_address(s, k, HCI_EVENT_LINK_KEY, 0, 0, key, 17);
    k->authenticated = true;
    with_handle(s, k, HCI_EVENT_AUTH_COMPLETE, 0, -1);
}

/* The person types the six digits on the keyboard, and Return. */
static void type_passkey(struct btsim *s, struct btsim_classic *k)
{
    uint8_t p[1];
    unsigned i;

    p[0] = HCI_KEYPRESS_STARTED;
    with_address(s, k, HCI_EVENT_KEYPRESS, 0, 0, p, 1);
    for (i = 0; i < 6u; i++) {
        p[0] = HCI_KEYPRESS_ENTERED;
        with_address(s, k, HCI_EVENT_KEYPRESS, 0, 0, p, 1);
    }
    p[0] = HCI_KEYPRESS_COMPLETED;
    with_address(s, k, HCI_EVENT_KEYPRESS, 0, 0, p, 1);

    if (k->wrong_passkey) {
        with_address(s, k, HCI_EVENT_PAIRING_COMPLETE, 1,
                     HCI_ERROR_AUTH_FAILURE, 0, 0);
        with_handle(s, k, HCI_EVENT_AUTH_COMPLETE, HCI_ERROR_AUTH_FAILURE, -1);
        return;
    }

    /* Authenticated, P-192, when the host asked for MITM protection
     * (7.7.24); unauthenticated otherwise. */
    paired(s, k, (k->host_auth & 1u) != 0 ? 0x05 : 0x04);
}

void btsim_type(struct btsim *s)
{
    if (s->k380.waiting && s->k380.connected) {
        s->k380.waiting = false;
        type_passkey(s, &s->k380);
    }
}

/*
 * The pairing itself, once the host has said what it can do (Volume 2
 * Part H 7, Volume 3 Part C 5.2.2.6): a host that displays and a keyboard
 * that types is Passkey Entry; a device with nothing to type or show, or a
 * host with nothing to show, is Just Works.
 */
static void pair(struct btsim *s, struct btsim_classic *k, uint8_t host_io)
{
    uint8_t p[8];

    /* What it can do, no out-of-band data, general bonding without MITM of
     * its own (7.7.41). */
    p[0] = k->io;
    p[1] = 0x00;
    p[2] = 0x04;
    with_address(s, k, HCI_EVENT_IO_CAPABILITY_RESPONSE, 0, 0, p, 3);

    if (k->io == HCI_IO_KEYBOARD_ONLY && host_io == HCI_IO_KEYBOARD_ONLY) {
        /* Two keyboards: the host is asked to type too (7.7.43). */
        with_address(s, k, HCI_EVENT_USER_PASSKEY_REQUEST, 0, 0, 0, 0);
        return;
    }
    if (k->io == HCI_IO_NO_INPUT_OUTPUT || host_io == HCI_IO_NO_INPUT_OUTPUT) {
        /* Nothing to show the passkey on: Just Works (7.7.42). */
        put_le32(p, 0);
        with_address(s, k, HCI_EVENT_USER_CONFIRM_REQUEST, 0, 0, p, 4);
        return;
    }

    put_le32(p, BTSIM_PASSKEY);
    with_address(s, k, HCI_EVENT_PASSKEY_NOTIFICATION, 0, 0, p, 4);

    if (k->slow) {
        k->waiting = true;
    } else {
        type_passkey(s, k);
    }
}

static void refused(struct btsim *s, struct btsim_classic *k, uint8_t status)
{
    with_address(s, k, HCI_EVENT_PAIRING_COMPLETE, 1, status, 0, 0);
    with_handle(s, k, HCI_EVENT_AUTH_COMPLETE, status, -1);
}

static bool wake(struct btsim *s, struct btsim_classic *k)
{
    uint8_t p[4];

    if (!k->paired || k->connected || k->calling || (s->scan & 0x02u) == 0) {
        return false;
    }

    k->calling = true;
    k->calls++;
    p[0] = (uint8_t)k->cod;
    p[1] = (uint8_t)(k->cod >> 8);
    p[2] = (uint8_t)(k->cod >> 16);
    p[3] = 0x01;                            /* ACL */
    with_address(s, k, HCI_EVENT_CONNECTION_REQUEST, 0, 0, p, 4);
    return true;
}

bool btsim_k380_wake(struct btsim *s)
{
    return wake(s, &s->k380);
}

/* The commands that reach a Classic device, or speak of one (Volume 4
 * Part E 7.1). False for an opcode that is not one of them. */
static bool device_command(struct btsim *s, uint16_t opcode,
                            const uint8_t *params, unsigned length)
{
    struct btsim_classic *k = by_address(s, params, length);
    struct btsim_classic *h = length >= 2u
                              ? by_handle(s, get_le16(params) & 0x0FFFu) : 0;

    switch (opcode) {
    case HCI_CREATE_CONNECTION:
        if (length < 13u) {
            btsim_complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
        } else if (k != 0 && k->connected) {
            btsim_taken(s, opcode, 0x0B);         /* Connection Already Exists */
        } else {
            btsim_taken(s, opcode, 0);
            if (k != 0) {
                fresh(k);
                connection_complete(s, k, 0);
                if (k->eager) {
                    open_channel(s, k, 0x0011, BTSIM_K380_CONTROL);
                }
            } else {
                uint8_t p[11];

                memset(p, 0, sizeof p);
                p[0] = HCI_ERROR_PAGE_TIMEOUT;
                memcpy(p + 3, params, 6);
                p[9] = 0x01;
                btsim_event(s, HCI_EVENT_CONNECTION_COMPLETE, p, 11);
            }
        }
        return true;

    case HCI_ACCEPT_CONNECTION:
        if (k == 0 || !k->calling || length < 7u) {
            btsim_taken(s, opcode, 0x02);         /* Unknown Connection Identifier */
            return true;
        }
        btsim_taken(s, opcode, 0);
        fresh(k);
        connection_complete(s, k, 0);
        if (k->lazy) {
            /* It asks for HID's control channel straight away and leaves
             * the link's security to the host, which answers pending and
             * authenticates (Volume 3 Part A 4.3). */
            k->self_auth = false;
            open_channel(s, k, 0x0011, BTSIM_K380_CONTROL);
            return true;
        }
        /* It authenticates with the key it holds: the host's controller
         * asks the host for its half (7.7.23). */
        k->self_auth = true;
        with_address(s, k, HCI_EVENT_LINK_KEY_REQUEST, 0, 0, 0, 0);
        return true;

    case HCI_REJECT_CONNECTION:
        btsim_taken(s, opcode, 0);
        if (k != 0 && k->calling && length >= 7u) {
            uint8_t p[11];

            k->calling = false;
            memset(p, 0, sizeof p);
            p[0] = params[6];
            memcpy(p + 3, k->address, 6);
            p[9] = 0x01;
            btsim_event(s, HCI_EVENT_CONNECTION_COMPLETE, p, 11);
        }
        return true;

    case HCI_DISCONNECT:
        if (h == 0) {
            btsim_taken(s, opcode, 0x02);
            return true;
        }
        btsim_taken(s, opcode, 0);
        gone(s, h, 0x16);                   /* Connection Terminated by Local Host */
        return true;

    case HCI_AUTH_REQUESTED:
        if (h == 0) {
            btsim_taken(s, opcode, 0x02);
            return true;
        }
        btsim_taken(s, opcode, 0);
        h->self_auth = false;
        with_address(s, h, HCI_EVENT_LINK_KEY_REQUEST, 0, 0, 0, 0);
        return true;

    case HCI_LINK_KEY_NEGATIVE:
        btsim_complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (k == 0 || !k->connected) {
            return true;
        }
        if (k->calling) {
            k->refused_keys++;
            /* It came back with a key the host no longer has. */
            gone(s, k, HCI_ERROR_AUTH_FAILURE);
        } else if (!s->ssp) {
            /* SSP off: legacy pairing, and its PIN (7.7.22). */
            with_address(s, k, HCI_EVENT_PIN_CODE_REQUEST, 0, 0, 0, 0);
        } else {
            with_address(s, k, HCI_EVENT_IO_CAPABILITY_REQUEST, 0, 0, 0, 0);
        }
        return true;

    case HCI_LINK_KEY_REPLY:
        btsim_complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (k == 0 || !k->connected || length < 22u) {
            return true;
        }
        /* The check a real link makes by challenge and response (Volume
         * 2 Part H 5): the host's key must be the one it holds. */
        if (!k->paired || memcmp(params + 6, k->key, 16) != 0) {
            k->refused_keys++;
            if (k->self_auth) {
                /* Its own authentication failed: it lets the link go. */
                gone(s, k, HCI_ERROR_AUTH_FAILURE);
            } else {
                /* The host's failed: no key at all is Key Missing, a key
                 * that does not answer the challenge Authentication
                 * Failure (7.7.6). */
                with_handle(s, k, HCI_EVENT_AUTH_COMPLETE,
                            k->paired ? HCI_ERROR_AUTH_FAILURE
                                      : HCI_ERROR_KEY_MISSING, -1);
            }
            return true;
        }
        k->authenticated = true;
        if (k->self_auth) {
            /* It turns encryption on itself, then opens HID's control
             * channel: how a K380 reconnects. */
            k->encrypted = true;
            with_handle(s, k, HCI_EVENT_ENCRYPTION_CHANGE, 0, 1);
            open_channel(s, k, 0x0011, BTSIM_K380_CONTROL);
        } else {
            with_handle(s, k, HCI_EVENT_AUTH_COMPLETE, 0, -1);
        }
        return true;

    case HCI_PIN_CODE_NEGATIVE:
        btsim_complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (k != 0 && k->connected) {
            with_handle(s, k, HCI_EVENT_AUTH_COMPLETE, HCI_ERROR_KEY_MISSING, -1);
        }
        return true;

    case HCI_IO_CAPABILITY_REPLY:
        btsim_complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (k != 0 && k->connected && length >= 9u) {
            k->host_auth = params[8];
            pair(s, k, params[6]);
        }
        return true;

    case HCI_IO_CAPABILITY_NEGATIVE:
        btsim_complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (k != 0 && k->connected) {
            refused(s, k, length >= 7u ? params[6] : HCI_ERROR_PAIRING_REFUSED);
        }
        return true;

    case HCI_USER_CONFIRM_REPLY:
        btsim_complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (k != 0 && k->connected) {
            paired(s, k, 0x04);
        }
        return true;

    case HCI_USER_CONFIRM_NEGATIVE:
    case HCI_USER_PASSKEY_NEGATIVE:
        btsim_complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (k != 0 && k->connected) {
            refused(s, k, HCI_ERROR_AUTH_FAILURE);
        }
        return true;

    case HCI_SET_ENCRYPTION:
        if (h == 0 || length < 3u) {
            btsim_taken(s, opcode, 0x02);
            return true;
        }
        btsim_taken(s, opcode, 0);
        if (!h->authenticated) {
            with_handle(s, h, HCI_EVENT_ENCRYPTION_CHANGE,
                        HCI_ERROR_AUTH_FAILURE, 0);
            return true;
        }
        h->encrypted = params[2] != 0;
        with_handle(s, h, HCI_EVENT_ENCRYPTION_CHANGE, 0, h->encrypted ? 1 : 0);
        return true;

    case HCI_WRITE_SSP_MODE:
        s->ssp = length >= 1u && params[0] != 0;
        btsim_complete(s, opcode, 0, 0, 0);
        return true;

    case HCI_WRITE_SCAN_ENABLE:
        s->scan = length >= 1u ? params[0] : 0;
        btsim_complete(s, opcode, 0, 0, 0);
        /* The host listens for pages again - started, or restarted - and
         * a device paired with it calls back. */
        (void)wake(s, &s->k380);
        (void)wake(s, &s->mouse);
        return true;

    default:
        return false;
    }
}

void btsim_start(struct btsim *s)
{
    memset(s, 0, sizeof *s);
    s->event_mask = DEFAULT_MASK;
    s->k380.text = K380_TEXT;
    device_start(&s->k380, K380, BTSIM_K380_HANDLE, K380_CLASS,
                 HCI_IO_KEYBOARD_ONLY, K380_KEY, K380_DESCRIPTOR,
                 sizeof K380_DESCRIPTOR);
    device_start(&s->mouse, M557, BTSIM_MOUSE_HANDLE, M557_CLASS,
                 HCI_IO_NO_INPUT_OUTPUT, M557_KEY, M557_DESCRIPTOR,
                 sizeof M557_DESCRIPTOR);
    s->le.io = 0x03;                        /* NoInputNoOutput */
    btsim_le_start(s);
}

/*------------------------------------------------------- an Intel chip */

bool btsim_intel(struct btsim *s, const uint8_t *file, unsigned long size)
{
    struct btsim_intel *i = &s->intel;

    memset(i, 0, sizeof *i);

    if (file == 0 || size < INTELFW_RSA_HEADER
        || !intelfw_boot_params(file, size, &i->boot_address, &i->build[0],
                                &i->build[1], &i->build[2])) {
        return false;
    }

    i->on = true;
    i->file = file;
    i->size = size;
    i->data_at = INTELFW_RSA_HEADER;
    return true;
}

void btsim_intel_transport(struct btsim *s, bool bootloader)
{
    s->intel.transport_boot = bootloader;
}

/* A vendor event: 0xff, its sub-event, then the rest. */
static void intel_event(struct btsim *s, uint8_t sub, const uint8_t *rest,
                        unsigned length)
{
    uint8_t p[16];

    p[0] = sub;
    memcpy(p + 1, rest, length);
    btsim_event(s, INTEL_VENDOR_EVENT, p, 1u + length);
}

/*
 * One Secure Send fragment, held to the file. The header, the key and the
 * signature come whole and in that order, each from its place - 0, 128 and
 * 388 - and `part_at` is where in the file the next piece of the one being
 * sent belongs; then the data, in order from byte 644.
 */
static void intel_fragment(struct btsim *s, const uint8_t *params,
                           unsigned length)
{
    static const unsigned long starts[3] = {
        0u, INTELFW_CSS_HEADER, INTELFW_CSS_HEADER + INTELFW_PKEY + 4u };
    static const unsigned long ends[3] = {
        INTELFW_CSS_HEADER, INTELFW_CSS_HEADER + INTELFW_PKEY,
        INTELFW_RSA_HEADER };
    static const uint8_t types[3] = { 0x00u, 0x03u, 0x02u };
    struct btsim_intel *i = &s->intel;
    const uint8_t *bytes = params + 1;
    unsigned n = length - 1u;

    i->fragments++;

    if (i->part < 3u) {
        if (i->part_at == 0) {
            i->part_at = starts[i->part];
        }

        if (params[0] != types[i->part] || i->part_at + n > ends[i->part]
            || memcmp(i->file + i->part_at, bytes, n) != 0) {
            i->wrong = true;
        }

        i->part_at += n;

        if (i->part_at >= ends[i->part]) {
            i->part++;
            i->part_at = 0;
        }
    } else if (params[0] == 0x01u) {
        if (i->data_at + n > i->size
            || memcmp(i->file + i->data_at, bytes, n) != 0) {
            i->wrong = true;
        }
        i->data_at += n;
    } else {
        i->wrong = true;            /* a part again, or out of its order */
    }

    btsim_complete(s, INTEL_SECURE_SEND, 0, 0, 0);

    /* The result once the last byte is in, right or not - a bootloader
     * checks the signature over the whole image, at its end. */
    if (!i->loaded && i->data_at >= i->size) {
        uint8_t result[4] = { i->wrong ? 1u : 0u, 0, 0, 0 };

        put_le16(result + 1, INTEL_SECURE_SEND);
        i->loaded = true;
        intel_event(s, INTEL_EVENT_LOADED, result, 4);
    }
}

/* What the Intel chip answers itself; false for what goes on to the
 * ordinary controller, which is everything once it has booted. */
static bool intel_command(struct btsim *s, uint16_t opcode,
                          const uint8_t *params, unsigned length)
{
    struct btsim_intel *i = &s->intel;
    uint8_t ret[24];

    if (!i->on) {
        return false;
    }

    if (opcode == HCI_INTEL_READ_VERSION) {
        ret[0] = 0x37;                      /* hw_platform */
        ret[1] = 0x13;                      /* HrP, the AX201 */
        ret[2] = 32;                        /* hw_revision */
        ret[3] = i->booted ? 0x23 : 0x06;   /* running, or its bootloader */
        ret[4] = 4;                         /* fw_revision */
        ret[5] = i->booted ? i->build[0] : 0;
        ret[6] = i->booted ? i->build[1] : 0;
        ret[7] = i->booted ? i->build[2] : 0;
        ret[8] = 0;
        btsim_complete(s, opcode, 0, ret, 9);
        return true;
    }

    if (i->booted) {
        if (opcode == INTEL_WRITE_DDC) {
            i->ddc++;
            btsim_complete(s, opcode, 0, 0, 0);
            return true;
        }
        return false;
    }

    switch (opcode) {
    case INTEL_READ_BOOT_PARAMS:
        memset(ret, 0, sizeof ret);
        put_le16(ret + 3, 0x0010);          /* dev_revid */
        ret[5] = 1;                         /* secure_boot */
        memcpy(ret + 12, btsim_address, 6);       /* otp_bdaddr */
        ret[20] = 0;                        /* limited_cce: every fragment */
        btsim_complete(s, opcode, 0, ret, 22);
        break;

    case INTEL_SECURE_SEND:
        if (!i->transport_boot || length < 2u) {
            i->refused++;
            btsim_complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
            break;
        }
        intel_fragment(s, params, length);
        break;

    /* No Command Complete answers it (`btusb_send_frame_intel`); the boot
     * notification follows, when the address is the file's and the file
     * went in whole. */
    case INTEL_RESET:
        if (length == 8u && i->loaded && !i->wrong
            && get_le32(params + 4) == i->boot_address) {
            static const uint8_t bootup[6] = { 0, 1, 0, 0, 0, 0 };

            i->booted = true;
            i->boots++;
            intel_event(s, INTEL_EVENT_BOOTUP, bootup, sizeof bootup);
        }
        break;

    default:
        /* The bootloader is no controller yet. */
        btsim_complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
        break;
    }

    return true;
}

void btsim_take(struct btsim *s, const uint8_t *packet, unsigned length)
{
    uint8_t ret[8];
    uint16_t opcode;
    const uint8_t *params = packet + 4;

    if (length >= 1u && packet[0] == HCI_PACKET_ACL) {
        if (!btsim_le_acl(s, packet + 1, length - 1u)) {
            device_acl(s, packet + 1, length - 1u);
        }
        return;
    }

    /* A command is its type, two bytes of opcode, a length, and that many
     * parameters (5.4.1). */
    if (length < 4u || packet[0] != HCI_PACKET_COMMAND
        || length != 4u + packet[3]) {
        return;
    }

    opcode = get_le16(packet + 1);
    s->commands++;

    if (intel_command(s, opcode, params, packet[3])) {
        return;
    }

    if (btsim_le_command(s, opcode, params, packet[3])
        || device_command(s, opcode, params, packet[3])) {
        return;
    }

    switch (opcode) {
    case HCI_RESET:
        /* What was waiting is a controller's state, and a reset ends it. */
        s->count = 0;
        s->reset = true;
        s->event_mask = DEFAULT_MASK;
        s->ssp = false;
        s->scan = 0;
        s->k380.connected = s->k380.calling = false;
        s->mouse.connected = s->mouse.calling = false;
        s->scanning = false;
        btsim_le_start(s);
        btsim_complete(s, opcode, 0, 0, 0);
        break;

    case HCI_READ_LOCAL_VERSION:
        ret[0] = BTSIM_VERSION;
        put_le16(ret + 1, 0x0001);
        ret[3] = BTSIM_VERSION;
        put_le16(ret + 4, BTSIM_COMPANY);
        put_le16(ret + 6, 0x0001);
        btsim_complete(s, opcode, 0, ret, 8);
        break;

    case HCI_READ_BD_ADDR:
        btsim_complete(s, opcode, 0, btsim_address, 6);
        break;

    case HCI_READ_LOCAL_FEATURES:
        btsim_complete(s, opcode, 0, FEATURES, 8);
        break;

    case HCI_READ_BUFFER_SIZE:
        put_le16(ret, BTSIM_ACL_LENGTH);
        ret[2] = 64;
        put_le16(ret + 3, BTSIM_ACL_PACKETS);
        put_le16(ret + 5, 8);
        btsim_complete(s, opcode, 0, ret, 7);
        break;

    case CMD_SET_EVENT_MASK:
        if (packet[3] >= 8u) {
            s->event_mask = get_le64(params);
        }
        btsim_complete(s, opcode, 0, 0, 0);
        break;

    case CMD_WRITE_INQUIRY_MODE:
    case CMD_LE_SET_EVENT_MASK:
    case CMD_LE_SCAN_PARAMETERS:
        btsim_complete(s, opcode, 0, 0, 0);
        break;

    /* Inquiry (7.1.1): taken, then what it finds, then complete. A real
     * one takes seconds; this one's results are all there at once. */
    case CMD_INQUIRY:
        s->inquiries++;
        btsim_taken(s, opcode, 0);
        found_classic(s, K380, K380_CLASS, -48, "Keyboard K380");
        found_classic(s, M557, M557_CLASS, -55, "Mouse M557");
        found_classic(s, BUDS, BUDS_CLASS, -71, 0);
        ret[0] = 0;
        btsim_event(s, HCI_EVENT_INQUIRY_COMPLETE, ret, 1);
        break;

    /* Nothing is in progress by the time a cancel comes: done. */
    case CMD_INQUIRY_CANCEL:
        btsim_complete(s, opcode, 0, 0, 0);
        break;

    /* LE Set Scan Enable (7.8.11): on, then the mouse heard once. */
    case CMD_LE_SCAN_ENABLE:
        btsim_complete(s, opcode, 0, 0, 0);

        if (packet[3] >= 1u && params[0] == 1u && !s->scanning) {
            s->scanning = true;
            if (!s->le.connected && !s->le.asleep) {
                found_mouse(s);
            }
        } else if (packet[3] >= 1u && params[0] == 0u) {
            s->scanning = false;
        }
        break;

    /* Remote Name Request (7.1.19): taken, then the name. */
    case CMD_REMOTE_NAME:
        if (packet[3] < 10u) {
            btsim_complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
            break;
        }
        s->names_asked++;
        btsim_taken(s, opcode, 0);
        remote_name(s, params);
        break;

    default:
        btsim_complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
        break;
    }
}

unsigned btsim_next(struct btsim *s, uint8_t *out, unsigned room)
{
    unsigned n;

    if (s->count == 0) {
        return 0;
    }

    n = s->length[s->head];

    if (n > room) {
        return 0;
    }

    memcpy(out, s->queue[s->head], n);
    s->head = (s->head + 1u) % BTSIM_QUEUE;
    s->count--;

    return n;
}

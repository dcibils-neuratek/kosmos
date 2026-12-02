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
static const uint8_t MOUSE[6] = { 0x33, 0x58, 0x4D, 0x53, 0x4B, 0xF2 };

/* Peripheral, keyboard, limited discoverable: 00 25 40. */
#define K380_CLASS   0x002540u
/* Audio and Rendering services; Audio/Video, wearable headset. */
#define BUDS_CLASS   0x240404u

/* 02:4B:4F:53:4D:4F, least significant byte first as HCI carries it. */
static const uint8_t ADDRESS[6] = { 0x4F, 0x4D, 0x53, 0x4F, 0x4B, 0x02 };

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

void btsim_start(struct btsim *s)
{
    memset(s, 0, sizeof *s);
    s->event_mask = DEFAULT_MASK;
    s->k380.text = K380_TEXT;
    s->k380.piece = BTSIM_ACL_PIECE;
}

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
static void queue(struct btsim *s, const uint8_t *packet, unsigned length)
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
static void event(struct btsim *s, uint8_t code, const uint8_t *params,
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

    queue(s, p, 3u + length);
}

/* Command Complete for `opcode`: Num_HCI_Command_Packets 1, the status,
 * then `ret`. */
static void complete(struct btsim *s, uint16_t opcode, uint8_t status,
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

    event(s, HCI_EVENT_COMMAND_COMPLETE, p, 4u + length);
}

/* Command Status: the command taken, its result to follow (7.7.15). */
static void taken(struct btsim *s, uint16_t opcode, uint8_t result)
{
    uint8_t p[4];

    p[0] = result;
    p[1] = 1;
    put_le16(p + 2, opcode);
    event(s, HCI_EVENT_COMMAND_STATUS, p, 4);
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

    event(s, HCI_EVENT_EXTENDED_INQUIRY, p, 255);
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
    memcpy(p + at, MOUSE, 6);
    at += 6;
    p[at++] = (uint8_t)sizeof data;
    memcpy(p + at, data, sizeof data);
    at += sizeof data;
    p[at++] = (uint8_t)(int8_t)-60;

    event(s, HCI_EVENT_LE_META, p, at);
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
    }

    memset(p, 0, sizeof p);
    p[0] = name != 0 ? 0x00 : 0x04;         /* success, or Page Timeout */
    memcpy(p + 1, address, 6);

    if (name != 0) {
        memcpy(p + 7, name, strlen(name));
    }

    event(s, HCI_EVENT_REMOTE_NAME, p, 255);
}


/*------------------------------------------------------------- the K380 */

/* Its link key, made up as a controller would make one: sixteen bytes no
 * real device holds. */
static const uint8_t K380_KEY[16] = {
    0x4B, 0x4F, 0x53, 0x4D, 0x4F, 0x53, 0x2D, 0x4B,
    0x33, 0x38, 0x30, 0x2D, 0x6B, 0x65, 0x79, 0x21,
};

static void with_address(struct btsim *s, uint8_t code, uint8_t status_first,
                         uint8_t status, const uint8_t *after, unsigned n)
{
    uint8_t p[32];
    unsigned at = 0;

    if (status_first) {
        p[at++] = status;
    }
    memcpy(p + at, K380, 6);
    at += 6;
    if (n != 0) {
        memcpy(p + at, after, n);
        at += n;
    }
    event(s, code, p, at);
}

static void connection_complete(struct btsim *s, uint8_t status)
{
    uint8_t p[11];

    p[0] = status;
    put_le16(p + 1, BTSIM_K380_HANDLE);
    memcpy(p + 3, K380, 6);
    p[9] = 0x01;                            /* ACL */
    p[10] = 0x00;                           /* not encrypted */
    event(s, HCI_EVENT_CONNECTION_COMPLETE, p, 11);
}

static void with_handle(struct btsim *s, uint8_t code, uint8_t status,
                        int last)
{
    uint8_t p[4];

    p[0] = status;
    put_le16(p + 1, BTSIM_K380_HANDLE);
    p[3] = (uint8_t)last;
    event(s, code, p, last < 0 ? 3u : 4u);
}

/* A new connection: nothing of the last one's channels. */
static void k380_fresh(struct btsim_k380 *k)
{
    k->connected = true;
    k->authenticated = k->encrypted = false;
    k->self_auth = false;
    k->control_host = k->interrupt_host = 0;
    k->control_ours = k->control_theirs = false;
    k->interrupt_ours = k->interrupt_theirs = false;
    k->asked_interrupt = k->boot = false;
    memset(&k->rx, 0, sizeof k->rx);
}

static void k380_gone(struct btsim *s, uint8_t reason)
{
    with_handle(s, HCI_EVENT_DISCONNECTED, 0, reason);
    s->k380.connected = false;
    s->k380.calling = false;
}

/*
 * **A frame from the K380 to the host**, cut into ACL packets of at most
 * `piece` bytes - a start, then continuations - as a controller hands up
 * what came over the air in one-slot packets (Volume 4 Part E 5.4.2).
 */
static void k380_frame(struct btsim *s, uint16_t cid, const uint8_t *data,
                       unsigned length)
{
    uint8_t f[64], packet[BTSIM_PACKET_MAX];
    unsigned at = 0, piece = s->k380.piece != 0 ? s->k380.piece : 1u;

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
        put_le16(packet + 1, (uint16_t)(BTSIM_K380_HANDLE
                                        | (at == 0 ? 2u : 1u) << 12));
        put_le16(packet + 3, (uint16_t)n);
        memcpy(packet + 5, f + at, n);
        queue(s, packet, 5u + n);
        at += n;
    }
}

/* One signalling command from the K380 (Volume 3 Part A 4). */
static void k380_signal(struct btsim *s, uint8_t code, uint8_t ident,
                        const uint8_t *data, unsigned length)
{
    uint8_t c[48];

    c[0] = code;
    c[1] = ident;
    put_le16(c + 2, (uint16_t)length);
    memcpy(c + 4, data, length);
    k380_frame(s, 0x0001, c, 4u + length);
}

static uint8_t k380_ident(struct btsim_k380 *k)
{
    k->ident = (uint8_t)(k->ident == 255u || k->ident == 0 ? 1u : k->ident + 1u);
    return k->ident;
}

/* Its Configuration Request to the host's CID: an MTU of 672 (4.4). */
static void k380_configure(struct btsim *s, uint16_t host_cid)
{
    uint8_t d[8];

    put_le16(d, host_cid);
    put_le16(d + 2, 0);
    d[4] = 0x01;
    d[5] = 2;
    put_le16(d + 6, 672);
    k380_signal(s, 0x04, k380_ident(&s->k380), d, 8);
}

/* A Connection Request of its own, for a HID PSM, from its CID (4.2). */
static void k380_connect(struct btsim *s, uint16_t psm, uint16_t own)
{
    uint8_t d[4];

    put_le16(d, psm);
    put_le16(d + 2, own);
    k380_signal(s, 0x02, k380_ident(&s->k380), d, 4);
}

/* A character as a boot keyboard's usage and modifiers (HID Usage Tables
 * 10): letters, digits, space and Return are all it needs to type. */
static bool k380_usage(char ch, uint8_t *usage, uint8_t *modifiers)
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

/* Its text typed: a report with the key down, one with every key up -
 * DATA Input, the boot keyboard's ID, eight bytes (HID 1.1 7.4.9). */
static void k380_type(struct btsim *s)
{
    const char *t = s->k380.text;
    unsigned i;

    for (i = 0; t != 0 && t[i] != 0 && i < 16u; i++) {
        uint8_t r[10] = { 0xA1, 0x01, 0, 0, 0, 0, 0, 0, 0, 0 };

        if (!k380_usage(t[i], &r[4], &r[2])) {
            continue;
        }
        k380_frame(s, s->k380.interrupt_host, r, 10);
        memset(r + 2, 0, 8);
        k380_frame(s, s->k380.interrupt_host, r, 10);
        s->k380.reports += 2;
    }
}

/* Both channels configured both ways, and it called: the interrupt
 * channel next, as HID opens control first (HID 1.1 7.2). */
static void k380_progress(struct btsim *s)
{
    struct btsim_k380 *k = &s->k380;

    if (k->calling && k->control_ours && k->control_theirs
        && !k->asked_interrupt) {
        k->asked_interrupt = true;
        k380_connect(s, 0x0013, BTSIM_K380_INTERRUPT);
    }
}

/* The host's CID for one of its own, and that channel's flags. */
static uint16_t *k380_host_cid(struct btsim_k380 *k, uint16_t own)
{
    return own == BTSIM_K380_CONTROL ? &k->control_host
         : own == BTSIM_K380_INTERRUPT ? &k->interrupt_host : 0;
}

static void k380_signalling(struct btsim *s, const uint8_t *f, unsigned n)
{
    struct btsim_k380 *k = &s->k380;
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
                         : psm == 0x0013 ? BTSIM_K380_INTERRUPT : 0;
            uint16_t result = own == 0 ? 0x0002
                            : !k->encrypted ? 0x0003 : 0x0000;

            put_le16(r, result == 0 ? own : 0);
            put_le16(r + 2, scid);
            put_le16(r + 4, result);
            put_le16(r + 6, 0);
            k380_signal(s, 0x03, ident, r, 8);
            if (result == 0) {
                *k380_host_cid(k, own) = scid;
                k380_configure(s, scid);
            }
        } else if (code == 0x03 && len >= 8u) {     /* Connection Response */
            uint16_t dcid = get_le16(d), scid = get_le16(d + 2);
            uint16_t *host = k380_host_cid(k, scid);

            if (host != 0 && get_le16(d + 4) == 0) {
                *host = dcid;
                k380_configure(s, dcid);
            }
        } else if (code == 0x04 && len >= 4u) {     /* Configuration Request */
            uint16_t own = get_le16(d);
            uint16_t *host = k380_host_cid(k, own);

            put_le16(r, host != 0 ? *host : 0);
            put_le16(r + 2, 0);
            put_le16(r + 4, host != 0 ? 0x0000 : 0x0002);
            k380_signal(s, 0x05, ident, r, 6);
            if (own == BTSIM_K380_CONTROL) {
                k->control_theirs = true;
            } else if (own == BTSIM_K380_INTERRUPT) {
                k->interrupt_theirs = true;
            }
        } else if (code == 0x05 && len >= 6u) {     /* Configuration Response */
            uint16_t own = get_le16(d);

            if (get_le16(d + 4) == 0 && own == BTSIM_K380_CONTROL) {
                k->control_ours = true;
            } else if (get_le16(d + 4) == 0 && own == BTSIM_K380_INTERRUPT) {
                k->interrupt_ours = true;
            }
        } else if (code == 0x06 && len >= 4u) {     /* Disconnection Request */
            uint16_t *host = k380_host_cid(k, get_le16(d));

            k380_signal(s, 0x07, ident, d, 4);
            if (host != 0) {
                *host = 0;
            }
        } else if (code == 0x0A && len >= 2u) {     /* Information Request */
            put_le16(r, get_le16(d));
            put_le16(r + 2, 0x0001);                /* not supported */
            k380_signal(s, 0x0B, ident, r, 4);
        } else if (code != 0x01 && code != 0x07 && code != 0x0B) {
            put_le16(r, 0x0000);                    /* not understood */
            k380_signal(s, 0x01, ident, r, 2);
        }

        k380_progress(s);
    }
}

/* What the host says on HID's control channel: SET_PROTOCOL boot is
 * answered HANDSHAKE successful, and the typing starts. */
static void k380_control(struct btsim *s, const uint8_t *d, unsigned n)
{
    uint8_t answer = 0x00;                  /* HANDSHAKE, successful */

    if (n != 1u || d[0] != 0x70) {
        answer = 0x03;                      /* HANDSHAKE, unsupported */
    }
    k380_frame(s, s->k380.control_host, &answer, 1);

    if (answer == 0x00 && !s->k380.boot) {
        s->k380.boot = true;
        if (s->k380.interrupt_host != 0) {
            k380_type(s);
        }
    }
}

/* ACL from the host: a buffer given back for each packet, as a controller
 * does once it has sent it (7.7.19), and each whole frame read. */
static void k380_acl(struct btsim *s, const uint8_t *packet, unsigned length)
{
    struct btsim_k380 *k = &s->k380;
    struct hci_acl p;
    uint8_t done[5];

    s->acl_taken++;

    if (!hci_decode_acl(packet, length, &p) || !k->connected
        || p.handle != BTSIM_K380_HANDLE) {
        s->acl_refused++;
        return;
    }

    done[0] = 1;
    put_le16(done + 1, BTSIM_K380_HANDLE);
    put_le16(done + 3, 1);
    event(s, HCI_EVENT_COMPLETED_PACKETS, done, 5);

    if (hci_acl_assemble(&k->rx, &p) != HCI_ACL_WHOLE) {
        return;
    }

    {
        const uint8_t *f = k->rx.bytes;
        uint16_t cid = get_le16(f + 2);

        if (cid == 0x0001) {
            k380_signalling(s, f + 4, k->rx.have - 4u);
        } else if (cid == BTSIM_K380_CONTROL && k->control_host != 0) {
            k380_control(s, f + 4, k->rx.have - 4u);
        }
    }
}

/* The pairing itself, once the host has said what it can do (Volume 2
 * Part H 7, Volume 3 Part C 5.2.2.6): a host that displays and a keyboard
 * that types is Passkey Entry. */
static void k380_pair(struct btsim *s, uint8_t host_io)
{
    uint8_t p[8];
    unsigned i;

    /* What it can do: KeyboardOnly, no out-of-band data, general bonding
     * without MITM of its own (7.7.41). */
    p[0] = HCI_IO_KEYBOARD_ONLY;
    p[1] = 0x00;
    p[2] = 0x04;
    with_address(s, HCI_EVENT_IO_CAPABILITY_RESPONSE, 0, 0, p, 3);

    if (host_io == HCI_IO_KEYBOARD_ONLY) {
        /* Two keyboards: the host is asked to type too (7.7.43). */
        with_address(s, HCI_EVENT_USER_PASSKEY_REQUEST, 0, 0, 0, 0);
        return;
    }
    if (host_io == HCI_IO_NO_INPUT_OUTPUT) {
        /* Nothing to show the passkey on: Just Works (7.7.42). */
        put_le32(p, 0);
        with_address(s, HCI_EVENT_USER_CONFIRM_REQUEST, 0, 0, p, 4);
        return;
    }

    put_le32(p, BTSIM_PASSKEY);
    with_address(s, HCI_EVENT_PASSKEY_NOTIFICATION, 0, 0, p, 4);

    /* The person types the six digits on the keyboard, and Return. */
    p[0] = HCI_KEYPRESS_STARTED;
    with_address(s, HCI_EVENT_KEYPRESS, 0, 0, p, 1);
    for (i = 0; i < 6u; i++) {
        p[0] = HCI_KEYPRESS_ENTERED;
        with_address(s, HCI_EVENT_KEYPRESS, 0, 0, p, 1);
    }
    p[0] = HCI_KEYPRESS_COMPLETED;
    with_address(s, HCI_EVENT_KEYPRESS, 0, 0, p, 1);

    if (s->k380.wrong_passkey) {
        with_address(s, HCI_EVENT_PAIRING_COMPLETE, 1, HCI_ERROR_AUTH_FAILURE,
                     0, 0);
        with_handle(s, HCI_EVENT_AUTH_COMPLETE, HCI_ERROR_AUTH_FAILURE, -1);
        return;
    }

    with_address(s, HCI_EVENT_PAIRING_COMPLETE, 1, 0, 0, 0);
    s->k380.paired = true;
    memcpy(s->k380.key, K380_KEY, 16);
    {
        uint8_t key[17];

        memcpy(key, K380_KEY, 16);
        /* Authenticated, P-192, when the host asked for MITM protection
         * (7.7.24); unauthenticated otherwise. */
        key[16] = (s->k380.host_auth & 1u) != 0 ? 0x05 : 0x04;
        with_address(s, HCI_EVENT_LINK_KEY, 0, 0, key, 17);
    }
    s->k380.authenticated = true;
    with_handle(s, HCI_EVENT_AUTH_COMPLETE, 0, -1);
}

/* Just Works confirmed, or a negative answer to a question. */
static void k380_paired_unauthenticated(struct btsim *s)
{
    uint8_t key[17];

    with_address(s, HCI_EVENT_PAIRING_COMPLETE, 1, 0, 0, 0);
    s->k380.paired = true;
    memcpy(s->k380.key, K380_KEY, 16);
    memcpy(key, K380_KEY, 16);
    key[16] = 0x04;
    with_address(s, HCI_EVENT_LINK_KEY, 0, 0, key, 17);
    s->k380.authenticated = true;
    with_handle(s, HCI_EVENT_AUTH_COMPLETE, 0, -1);
}

static void k380_refused(struct btsim *s, uint8_t status)
{
    with_address(s, HCI_EVENT_PAIRING_COMPLETE, 1, status, 0, 0);
    with_handle(s, HCI_EVENT_AUTH_COMPLETE, status, -1);
}

bool btsim_k380_wake(struct btsim *s)
{
    uint8_t p[4];

    if (!s->k380.paired || s->k380.connected || s->k380.calling
        || (s->scan & 0x02u) == 0) {
        return false;
    }

    s->k380.calling = true;
    s->k380.calls++;
    p[0] = (uint8_t)K380_CLASS;
    p[1] = (uint8_t)(K380_CLASS >> 8);
    p[2] = (uint8_t)(K380_CLASS >> 16);
    p[3] = 0x01;                            /* ACL */
    with_address(s, HCI_EVENT_CONNECTION_REQUEST, 0, 0, p, 4);
    return true;
}

/* The commands that reach the K380, or speak of it (Volume 4 Part E 7.1).
 * False for an opcode that is not one of them. */
static bool k380_command(struct btsim *s, uint16_t opcode,
                         const uint8_t *params, unsigned length)
{
    struct btsim_k380 *k = &s->k380;
    bool ours_address = length >= 6u && memcmp(params, K380, 6) == 0;
    bool ours_handle = length >= 2u && k->connected
                       && (get_le16(params) & 0x0FFFu) == BTSIM_K380_HANDLE;

    switch (opcode) {
    case HCI_CREATE_CONNECTION:
        if (length < 13u) {
            complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
        } else if (ours_address && k->connected) {
            taken(s, opcode, 0x0B);         /* Connection Already Exists */
        } else {
            taken(s, opcode, 0);
            if (ours_address) {
                k380_fresh(k);
                connection_complete(s, 0);
                if (k->eager) {
                    k380_connect(s, 0x0011, BTSIM_K380_CONTROL);
                }
            } else {
                uint8_t p[11];

                memset(p, 0, sizeof p);
                p[0] = HCI_ERROR_PAGE_TIMEOUT;
                memcpy(p + 3, params, 6);
                p[9] = 0x01;
                event(s, HCI_EVENT_CONNECTION_COMPLETE, p, 11);
            }
        }
        return true;

    case HCI_ACCEPT_CONNECTION:
        if (!ours_address || !k->calling || length < 7u) {
            taken(s, opcode, 0x02);         /* Unknown Connection Identifier */
            return true;
        }
        taken(s, opcode, 0);
        k380_fresh(k);
        connection_complete(s, 0);
        if (k->lazy) {
            /* It asks for HID's control channel straight away and leaves
             * the link's security to the host, which answers pending and
             * authenticates (Volume 3 Part A 4.3). */
            k->self_auth = false;
            k380_connect(s, 0x0011, BTSIM_K380_CONTROL);
            return true;
        }
        /* It authenticates with the key it holds: the host's controller
         * asks the host for its half (7.7.23). */
        k->self_auth = true;
        with_address(s, HCI_EVENT_LINK_KEY_REQUEST, 0, 0, 0, 0);
        return true;

    case HCI_REJECT_CONNECTION:
        taken(s, opcode, 0);
        if (ours_address && k->calling && length >= 7u) {
            k->calling = false;
            {
                uint8_t p[11];

                memset(p, 0, sizeof p);
                p[0] = params[6];
                memcpy(p + 3, K380, 6);
                p[9] = 0x01;
                event(s, HCI_EVENT_CONNECTION_COMPLETE, p, 11);
            }
        }
        return true;

    case HCI_DISCONNECT:
        if (!ours_handle) {
            taken(s, opcode, 0x02);
            return true;
        }
        taken(s, opcode, 0);
        k380_gone(s, 0x16);                 /* Connection Terminated by Local Host */
        return true;

    case HCI_AUTH_REQUESTED:
        if (!ours_handle) {
            taken(s, opcode, 0x02);
            return true;
        }
        taken(s, opcode, 0);
        k->self_auth = false;
        with_address(s, HCI_EVENT_LINK_KEY_REQUEST, 0, 0, 0, 0);
        return true;

    case HCI_LINK_KEY_NEGATIVE:
        complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (!ours_address || !k->connected) {
            return true;
        }
        if (k->calling) {
            k->refused_keys++;
            /* It came back with a key the host no longer has. */
            k380_gone(s, HCI_ERROR_AUTH_FAILURE);
        } else if (!s->ssp) {
            /* SSP off: legacy pairing, and its PIN (7.7.22). */
            with_address(s, HCI_EVENT_PIN_CODE_REQUEST, 0, 0, 0, 0);
        } else {
            with_address(s, HCI_EVENT_IO_CAPABILITY_REQUEST, 0, 0, 0, 0);
        }
        return true;

    case HCI_LINK_KEY_REPLY:
        complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (!ours_address || !k->connected || length < 22u) {
            return true;
        }
        /* The check a real link makes by challenge and response (Volume
         * 2 Part H 5): the host's key must be the one it holds. */
        if (!k->paired || memcmp(params + 6, k->key, 16) != 0) {
            k->refused_keys++;
            if (k->self_auth) {
                /* Its own authentication failed: it lets the link go. */
                k380_gone(s, HCI_ERROR_AUTH_FAILURE);
            } else {
                /* The host's failed: no key at all is Key Missing, a key
                 * that does not answer the challenge Authentication
                 * Failure (7.7.6). */
                with_handle(s, HCI_EVENT_AUTH_COMPLETE,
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
            with_handle(s, HCI_EVENT_ENCRYPTION_CHANGE, 0, 1);
            k380_connect(s, 0x0011, BTSIM_K380_CONTROL);
        } else {
            with_handle(s, HCI_EVENT_AUTH_COMPLETE, 0, -1);
        }
        return true;

    case HCI_PIN_CODE_NEGATIVE:
        complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (ours_address && k->connected) {
            with_handle(s, HCI_EVENT_AUTH_COMPLETE, HCI_ERROR_KEY_MISSING, -1);
        }
        return true;

    case HCI_IO_CAPABILITY_REPLY:
        complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (ours_address && k->connected && length >= 9u) {
            k->host_auth = params[8];
            k380_pair(s, params[6]);
        }
        return true;

    case HCI_IO_CAPABILITY_NEGATIVE:
        complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (ours_address && k->connected) {
            k380_refused(s, length >= 7u ? params[6] : HCI_ERROR_PAIRING_REFUSED);
        }
        return true;

    case HCI_USER_CONFIRM_REPLY:
        complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (ours_address && k->connected) {
            k380_paired_unauthenticated(s);
        }
        return true;

    case HCI_USER_CONFIRM_NEGATIVE:
    case HCI_USER_PASSKEY_NEGATIVE:
        complete(s, opcode, 0, params, length >= 6u ? 6u : 0u);
        if (ours_address && k->connected) {
            k380_refused(s, HCI_ERROR_AUTH_FAILURE);
        }
        return true;

    case HCI_SET_ENCRYPTION:
        if (!ours_handle || length < 3u) {
            taken(s, opcode, 0x02);
            return true;
        }
        taken(s, opcode, 0);
        if (!k->authenticated) {
            with_handle(s, HCI_EVENT_ENCRYPTION_CHANGE, HCI_ERROR_AUTH_FAILURE, 0);
            return true;
        }
        k->encrypted = params[2] != 0;
        with_handle(s, HCI_EVENT_ENCRYPTION_CHANGE, 0, k->encrypted ? 1 : 0);
        return true;

    case HCI_WRITE_SSP_MODE:
        s->ssp = length >= 1u && params[0] != 0;
        complete(s, opcode, 0, 0, 0);
        return true;

    case HCI_WRITE_SCAN_ENABLE:
        s->scan = length >= 1u ? params[0] : 0;
        complete(s, opcode, 0, 0, 0);
        /* The host listens for pages again - started, or restarted - and
         * a K380 paired with it calls back. */
        (void)btsim_k380_wake(s);
        return true;

    default:
        return false;
    }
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
    event(s, INTEL_VENDOR_EVENT, p, 1u + length);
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

    complete(s, INTEL_SECURE_SEND, 0, 0, 0);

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
        complete(s, opcode, 0, ret, 9);
        return true;
    }

    if (i->booted) {
        if (opcode == INTEL_WRITE_DDC) {
            i->ddc++;
            complete(s, opcode, 0, 0, 0);
            return true;
        }
        return false;
    }

    switch (opcode) {
    case INTEL_READ_BOOT_PARAMS:
        memset(ret, 0, sizeof ret);
        put_le16(ret + 3, 0x0010);          /* dev_revid */
        ret[5] = 1;                         /* secure_boot */
        memcpy(ret + 12, ADDRESS, 6);       /* otp_bdaddr */
        ret[20] = 0;                        /* limited_cce: every fragment */
        complete(s, opcode, 0, ret, 22);
        break;

    case INTEL_SECURE_SEND:
        if (!i->transport_boot || length < 2u) {
            i->refused++;
            complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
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
        complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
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
        k380_acl(s, packet + 1, length - 1u);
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

    if (k380_command(s, opcode, params, packet[3])) {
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
        s->scanning = false;
        complete(s, opcode, 0, 0, 0);
        break;

    case HCI_READ_LOCAL_VERSION:
        ret[0] = BTSIM_VERSION;
        put_le16(ret + 1, 0x0001);
        ret[3] = BTSIM_VERSION;
        put_le16(ret + 4, BTSIM_COMPANY);
        put_le16(ret + 6, 0x0001);
        complete(s, opcode, 0, ret, 8);
        break;

    case HCI_READ_BD_ADDR:
        complete(s, opcode, 0, ADDRESS, 6);
        break;

    case HCI_READ_LOCAL_FEATURES:
        complete(s, opcode, 0, FEATURES, 8);
        break;

    case HCI_READ_BUFFER_SIZE:
        put_le16(ret, BTSIM_ACL_LENGTH);
        ret[2] = 64;
        put_le16(ret + 3, BTSIM_ACL_PACKETS);
        put_le16(ret + 5, 8);
        complete(s, opcode, 0, ret, 7);
        break;

    case CMD_SET_EVENT_MASK:
        if (packet[3] >= 8u) {
            s->event_mask = get_le64(params);
        }
        complete(s, opcode, 0, 0, 0);
        break;

    case CMD_WRITE_INQUIRY_MODE:
    case CMD_LE_SET_EVENT_MASK:
    case CMD_LE_SCAN_PARAMETERS:
        complete(s, opcode, 0, 0, 0);
        break;

    /* Inquiry (7.1.1): taken, then what it finds, then complete. A real
     * one takes seconds; this one's results are all there at once. */
    case CMD_INQUIRY:
        s->inquiries++;
        taken(s, opcode, 0);
        found_classic(s, K380, K380_CLASS, -48, "Keyboard K380");
        found_classic(s, BUDS, BUDS_CLASS, -71, 0);
        ret[0] = 0;
        event(s, HCI_EVENT_INQUIRY_COMPLETE, ret, 1);
        break;

    /* Nothing is in progress by the time a cancel comes: done. */
    case CMD_INQUIRY_CANCEL:
        complete(s, opcode, 0, 0, 0);
        break;

    /* LE Set Scan Enable (7.8.11): on, then the mouse heard once. */
    case CMD_LE_SCAN_ENABLE:
        complete(s, opcode, 0, 0, 0);

        if (packet[3] >= 1u && params[0] == 1u && !s->scanning) {
            s->scanning = true;
            found_mouse(s);
        } else if (packet[3] >= 1u && params[0] == 0u) {
            s->scanning = false;
        }
        break;

    /* Remote Name Request (7.1.19): taken, then the name. */
    case CMD_REMOTE_NAME:
        if (packet[3] < 10u) {
            complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
            break;
        }
        s->names_asked++;
        taken(s, opcode, 0);
        remote_name(s, params);
        break;

    default:
        complete(s, opcode, STATUS_UNKNOWN_COMMAND, 0, 0);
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

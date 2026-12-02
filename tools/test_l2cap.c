/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * L2CAP and a Classic keyboard's whole path, on the host (`bluetooth.md`
 * B5).
 *
 * **L2CAP's bytes** first: `l2cap.c` against the Core specification's
 * layout (Volume 3 Part A 3 and 4), composed here from it - a Connection
 * Request to HID's control PSM is `0C 00 01 00 02 01 04 00 11 00 40 00`,
 * and so on - in both directions: as the side that opens a channel and as
 * the side a keyboard opens one to. And what a device should not send:
 * frames whose length lies, commands longer than their frame, identifier
 * 0, a PSM nobody listens on, a source CID that is not one or is taken,
 * options we do not take.
 *
 * **Then the whole of B5**: `classic.c`, the host's decisions, against
 * `btsim`'s K380, with the commands passed one at a time as `bluetooth.c`
 * passes them and every ACL packet both ways - the K380's cut into pieces
 * as a controller hands them up, the host's cut to the controller's
 * buffer and counted back. A first pairing with the passkey typed; the
 * keyboard typing "kosmos" and Return; a link that sleeps and a keyboard
 * that wakes and reconnects by itself; one that opens a channel before any
 * security; and the ways it fails: a wrong passkey, a controller left with
 * SSP off, an event mask left at its default, an uninvited device, a page
 * nobody answers.
 *
 * **And B7's first piece**: the stack restarted with the keyring's key
 * handed back, page scan on, and the K380 calling back and typing with no
 * passkey - whether it secures the link itself or leaves that to us - and
 * the controls, a stack without the key and one with a wrong key, where no
 * key arrives.
 */

#include <stdio.h>
#include <string.h>

#include "../user/drivers/bluetooth/l2cap.h"
#include "../user/drivers/bluetooth/classic.h"
#include "../user/drivers/bluetooth/btsim.h"
#include "../user/include/hciring.h"

static int checks;
static int fails;

static void check(int ok, const char *what)
{
    if (ok) {
        checks++;
    } else {
        fails++;
        printf("  not ok: %s\n", what);
    }
}

/* ---- L2CAP's bytes --------------------------------------------------- */

static bool frame_is(const struct l2cap_out *o, unsigned i,
                     const uint8_t *bytes, unsigned n)
{
    return i < o->frames && o->length[i] == n
        && memcmp(o->frame[i], bytes, n) == 0;
}

/* A signalling frame from the device holding one command. */
static unsigned sig(uint8_t *f, uint8_t code, uint8_t id, const uint8_t *d,
                    unsigned n)
{
    f[0] = (uint8_t)(4u + n);
    f[1] = 0;
    f[2] = 0x01;
    f[3] = 0x00;
    f[4] = code;
    f[5] = id;
    f[6] = (uint8_t)n;
    f[7] = 0;
    memcpy(f + 8, d, n);
    return 8u + n;
}

static void test_initiator(void)
{
    static struct l2cap_link l;
    static struct l2cap_out o;
    uint8_t f[64];
    unsigned n;
    uint16_t cid;

    l2cap_start(&l);
    l2cap_out_clear(&o);

    cid = l2cap_connect(&l, L2CAP_PSM_HID_CONTROL, &o);
    {
        static const uint8_t want[] = {
            0x08, 0x00, 0x01, 0x00, 0x02, 0x01, 0x04, 0x00, 0x11, 0x00, 0x40, 0x00,
        };
        check(cid == 0x0040 && frame_is(&o, 0, want, sizeof want),
              "l2cap: Connection Request to PSM 11h from CID 40h, as 4.2");
    }

    /* Pending first, then success: dcid 50h, scid 40h. */
    l2cap_out_clear(&o);
    {
        static const uint8_t pending[] = { 0x50, 0, 0x40, 0, 0x01, 0, 0x01, 0 };
        n = sig(f, L2CAP_CONNECTION_RESPONSE, 1, pending, 8);
        l2cap_input(&l, f, n, &o);
        check(o.frames == 0 && o.notes == 0
              && l2cap_channel(&l, cid)->state == L2CAP_WAIT_CONNECT,
              "l2cap: a pending response waits");
    }
    {
        static const uint8_t ok[] = { 0x50, 0, 0x40, 0, 0, 0, 0, 0 };
        static const uint8_t want[] = {
            0x0C, 0x00, 0x01, 0x00, 0x04, 0x02, 0x08, 0x00,
            0x50, 0x00, 0x00, 0x00, 0x01, 0x02, 0xA0, 0x02,
        };
        n = sig(f, L2CAP_CONNECTION_RESPONSE, 1, ok, 8);
        l2cap_input(&l, f, n, &o);
        check(frame_is(&o, 0, want, sizeof want),
              "l2cap: then our Configuration Request, MTU 672, as 4.4");
    }

    /* Their configuration: an MTU of 48, the least, taken. */
    l2cap_out_clear(&o);
    {
        static const uint8_t req[] = { 0x40, 0, 0, 0, 0x01, 2, 48, 0 };
        static const uint8_t want[] = {
            0x0A, 0x00, 0x01, 0x00, 0x05, 0x07, 0x06, 0x00,
            0x50, 0x00, 0x00, 0x00, 0x00, 0x00,
        };
        n = sig(f, L2CAP_CONFIGURE_REQUEST, 7, req, 8);
        l2cap_input(&l, f, n, &o);
        check(frame_is(&o, 0, want, sizeof want) && o.notes == 0
              && l2cap_channel(&l, cid)->remote_mtu == 48,
              "l2cap: their MTU 48 taken, answered with their identifier");
    }

    /* Our configuration accepted: open. */
    l2cap_out_clear(&o);
    {
        static const uint8_t rsp[] = { 0x40, 0, 0, 0, 0, 0 };
        n = sig(f, L2CAP_CONFIGURE_RESPONSE, 2, rsp, 6);
        l2cap_input(&l, f, n, &o);
        check(o.notes == 1 && o.note[0].kind == L2CAP_NOTE_OPEN
              && o.note[0].cid == 0x40 && o.note[0].psm == 0x11,
              "l2cap: configured both ways, open");
    }

    /* Data both ways. */
    l2cap_out_clear(&o);
    {
        static const uint8_t data[] = { 0x02, 0x00, 0x40, 0x00, 0x00, 0x7F };
        static const uint8_t want[] = { 0x01, 0x00, 0x50, 0x00, 0x70 };
        uint8_t b = 0x70;

        l2cap_input(&l, data, sizeof data, &o);
        check(o.notes == 1 && o.note[0].kind == L2CAP_NOTE_DATA
              && o.note[0].length == 2 && o.note[0].data == data + 4,
              "l2cap: data on our CID read");
        check(l2cap_send(&l, cid, &b, 1, &o) && frame_is(&o, 0, want, sizeof want),
              "l2cap: data sent to theirs");
    }

    /* More than their MTU, and data on a CID nobody opened. */
    l2cap_out_clear(&o);
    {
        uint8_t big[60] = { 0 };
        static const uint8_t stray[] = { 0x01, 0x00, 0x41, 0x00, 0x00 };
        unsigned refused = l.refused;

        check(!l2cap_send(&l, cid, big, 49, &o) && o.frames == 0,
              "l2cap: more than their MTU not sent");
        l2cap_input(&l, stray, sizeof stray, &o);
        check(o.notes == 0 && l.refused == refused + 1,
              "l2cap: data on a CID nobody opened refused");
    }

    /* They close it: answered, closed. */
    l2cap_out_clear(&o);
    {
        static const uint8_t req[] = { 0x40, 0, 0x50, 0 };
        static const uint8_t want[] = {
            0x08, 0x00, 0x01, 0x00, 0x07, 0x09, 0x04, 0x00, 0x40, 0, 0x50, 0,
        };
        n = sig(f, L2CAP_DISCONNECT_REQUEST, 9, req, 4);
        l2cap_input(&l, f, n, &o);
        check(frame_is(&o, 0, want, sizeof want) && o.notes == 1
              && o.note[0].kind == L2CAP_NOTE_CLOSED
              && l2cap_channel(&l, cid) == 0, "l2cap: their Disconnection taken");
    }

    /* Refused by the device: security block. */
    l2cap_out_clear(&o);
    cid = l2cap_connect(&l, L2CAP_PSM_HID_INTERRUPT, &o);
    {
        uint8_t refuse[8] = { 0, 0, 0x40, 0, 0x03, 0, 0, 0 };

        refuse[2] = (uint8_t)cid;
        n = sig(f, L2CAP_CONNECTION_RESPONSE, o.frame[0][5], refuse, 8);
        l2cap_out_clear(&o);
        l2cap_input(&l, f, n, &o);
        check(o.notes == 1 && o.note[0].kind == L2CAP_NOTE_CLOSED
              && o.note[0].result == L2CAP_CONNECT_SECURITY
              && l2cap_channel(&l, cid) == 0,
              "l2cap: a refusal closes the channel and says why");
    }

    /* Rejected outright: Command Reject of our request. */
    l2cap_out_clear(&o);
    cid = l2cap_connect(&l, L2CAP_PSM_HID_INTERRUPT, &o);
    {
        static const uint8_t reason[2] = { 0, 0 };

        n = sig(f, L2CAP_COMMAND_REJECT, o.frame[0][5], reason, 2);
        l2cap_out_clear(&o);
        l2cap_input(&l, f, n, &o);
        check(o.notes == 1 && o.note[0].kind == L2CAP_NOTE_CLOSED
              && o.frames == 0 && l2cap_channel(&l, cid) == 0,
              "l2cap: a Command Reject closes it, and is not answered");
    }
}

static void test_acceptor(void)
{
    static struct l2cap_link l;
    static struct l2cap_out o;
    uint8_t f[64];
    unsigned n;

    l2cap_start(&l);
    l2cap_out_clear(&o);

    /* A keyboard opens control on a link not yet secure: pending,
     * authentication pending, and the caller told. */
    {
        static const uint8_t req[] = { 0x11, 0, 0x60, 0 };
        static const uint8_t want[] = {
            0x0C, 0x00, 0x01, 0x00, 0x03, 0x05, 0x08, 0x00,
            0x40, 0x00, 0x60, 0x00, 0x01, 0x00, 0x01, 0x00,
        };
        n = sig(f, L2CAP_CONNECTION_REQUEST, 5, req, 4);
        l2cap_input(&l, f, n, &o);
        check(frame_is(&o, 0, want, sizeof want) && o.notes == 1
              && o.note[0].kind == L2CAP_NOTE_SECURITY,
              "acceptor: pending for security, as 4.3");
    }

    /* Secured: success with the same identifier, then our configuration. */
    l2cap_out_clear(&o);
    l2cap_secured(&l, &o);
    {
        static const uint8_t want[] = {
            0x0C, 0x00, 0x01, 0x00, 0x03, 0x05, 0x08, 0x00,
            0x40, 0x00, 0x60, 0x00, 0x00, 0x00, 0x00, 0x00,
        };
        check(o.frames == 2 && frame_is(&o, 0, want, sizeof want)
              && o.frame[1][4] == L2CAP_CONFIGURE_REQUEST
              && o.frame[1][8] == 0x60,
              "acceptor: secured, success and our Configuration Request");
    }

    /* Now secure: the interrupt channel is taken at once. */
    l2cap_out_clear(&o);
    {
        static const uint8_t req[] = { 0x13, 0, 0x61, 0 };
        n = sig(f, L2CAP_CONNECTION_REQUEST, 6, req, 4);
        l2cap_input(&l, f, n, &o);
        check(o.frames == 2 && o.frame[0][4] == L2CAP_CONNECTION_RESPONSE
              && o.frame[0][12] == 0 && o.frame[0][8] == 0x41,
              "acceptor: secure, the interrupt channel connected at once");
    }

    /* Refusals: SDP's PSM, a fixed CID as source, a source CID taken. */
    {
        static const uint8_t sdp[] = { 0x01, 0, 0x62, 0 };
        static const uint8_t fixed[] = { 0x11, 0, 0x02, 0 };
        static const uint8_t taken[] = { 0x13, 0, 0x61, 0 };

        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONNECTION_REQUEST, 7, sdp, 4);
        l2cap_input(&l, f, n, &o);
        check(o.frames == 1 && o.frame[0][12] == L2CAP_CONNECT_NO_PSM
              && o.frame[0][8] == 0, "acceptor: PSM 1, nobody listens");
        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONNECTION_REQUEST, 8, fixed, 4);
        l2cap_input(&l, f, n, &o);
        check(o.frame[0][12] == L2CAP_CONNECT_BAD_SCID, "acceptor: source CID 2");
        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONNECTION_REQUEST, 9, taken, 4);
        l2cap_input(&l, f, n, &o);
        check(o.frame[0][12] == L2CAP_CONNECT_SCID_TAKEN,
              "acceptor: a source CID already taken");
    }

    /* Configuration we do not take: an MTU under 48, a mode other than
     * Basic, an option we do not know; and a hint we skip. */
    {
        static const uint8_t low[] = { 0x40, 0, 0, 0, 0x01, 2, 20, 0 };
        static const uint8_t rfc[] = {
            0x40, 0, 0, 0, 0x04, 9, 3, 0, 0, 0, 0, 0, 0, 0, 0,
        };
        static const uint8_t odd[] = { 0x40, 0, 0, 0, 0x09, 1, 0 };
        static const uint8_t hint[] = { 0x40, 0, 0, 0, 0x89, 1, 0 };
        static const uint8_t cut[] = { 0x40, 0, 0, 0, 0x01, 4, 0 };

        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONFIGURE_REQUEST, 10, low, 8);
        l2cap_input(&l, f, n, &o);
        check(o.frames == 1 && o.frame[0][12] == L2CAP_CONFIG_UNACCEPTABLE
              && o.frame[0][14] == 0x01 && o.frame[0][16] == 48,
              "config: MTU 20 unacceptable, 48 offered");
        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONFIGURE_REQUEST, 11, rfc, sizeof rfc);
        l2cap_input(&l, f, n, &o);
        check(o.frame[0][12] == L2CAP_CONFIG_UNACCEPTABLE
              && o.frame[0][14] == 0x04 && o.frame[0][16] == 0,
              "config: streaming mode unacceptable, Basic offered");
        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONFIGURE_REQUEST, 12, odd, sizeof odd);
        l2cap_input(&l, f, n, &o);
        check(o.frame[0][12] == L2CAP_CONFIG_UNKNOWN && o.frame[0][14] == 0x09,
              "config: option 9 unknown, named");
        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONFIGURE_REQUEST, 13, hint, sizeof hint);
        l2cap_input(&l, f, n, &o);
        check(o.frame[0][12] == L2CAP_CONFIG_OK, "config: a hint skipped");
        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONFIGURE_REQUEST, 14, cut, sizeof cut);
        l2cap_input(&l, f, n, &o);
        check(o.frame[0][12] == L2CAP_CONFIG_REJECTED,
              "config: an option past the end rejected");
    }

    /* For a CID that is not ours: Command Reject, invalid CID. */
    {
        static const uint8_t req[] = { 0x77, 0, 0, 0 };

        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONFIGURE_REQUEST, 15, req, 4);
        l2cap_input(&l, f, n, &o);
        check(o.frames == 1 && o.frame[0][4] == L2CAP_COMMAND_REJECT
              && o.frame[0][8] == 0x02 && o.frame[0][10] == 0x77,
              "config: a CID not ours, Command Reject 2");
    }

    /* Two commands in one frame, as BR/EDR allows: an information request
     * and an echo. */
    {
        uint8_t two[32] = {
            16, 0, 0x01, 0,
            L2CAP_INFO_REQUEST, 20, 2, 0, 0x02, 0x00,
            L2CAP_ECHO_REQUEST, 21, 2, 0, 'h', 'i',
        };
        l2cap_out_clear(&o);
        l2cap_input(&l, two, 20, &o);
        check(o.frames == 2 && o.frame[0][4] == L2CAP_INFO_RESPONSE
              && o.frame[0][5] == 20 && o.frame[0][10] == 0
              && o.length[0] == 16 && o.frame[1][4] == L2CAP_ECHO_RESPONSE
              && o.frame[1][8] == 'h', "signalling: two commands, both answered");
        two[8] = 0x03;                      /* fixed channels: not supported */
        l2cap_out_clear(&o);
        l2cap_input(&l, two, 10, &o);
        check(o.frames == 0, "signalling: a frame whose length lies refused");
        two[0] = 6;
        l2cap_out_clear(&o);
        l2cap_input(&l, two, 10, &o);
        check(o.frames == 1 && o.frame[0][10] == 1,
              "signalling: fixed channels, not supported");
    }

    /* What is not read at all: a code nobody knows is rejected; identifier
     * 0, a command longer than its frame, one shorter than its code needs. */
    {
        static const uint8_t none[] = { 0 };
        unsigned refused;

        l2cap_out_clear(&o);
        n = sig(f, 0x20, 30, none, 1);
        l2cap_input(&l, f, n, &o);
        check(o.frames == 1 && o.frame[0][4] == L2CAP_COMMAND_REJECT
              && o.frame[0][8] == 0, "signalling: code 20h, not understood");

        refused = l.refused;
        l2cap_out_clear(&o);
        n = sig(f, L2CAP_ECHO_REQUEST, 0, none, 1);
        l2cap_input(&l, f, n, &o);
        check(o.frames == 0 && l.refused == refused + 1,
              "signalling: identifier 0 not read");
        n = sig(f, L2CAP_ECHO_REQUEST, 31, none, 1);
        f[6] = 9;                           /* says 9, carries 1 */
        l2cap_input(&l, f, n, &o);
        check(o.frames == 0 && l.refused == refused + 2,
              "signalling: a command longer than its frame not read");
        n = sig(f, L2CAP_CONNECTION_REQUEST, 32, none, 1);
        l2cap_input(&l, f, n, &o);
        check(o.frames == 0 && l.refused == refused + 3,
              "signalling: a Connection Request of one byte not read");
    }

    /* Every channel taken: no room. */
    {
        static const uint8_t req[] = { 0x11, 0, 0x70, 0 };
        static const uint8_t req2[] = { 0x11, 0, 0x71, 0 };
        static const uint8_t req3[] = { 0x11, 0, 0x72, 0 };

        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONNECTION_REQUEST, 40, req, 4);
        l2cap_input(&l, f, n, &o);
        n = sig(f, L2CAP_CONNECTION_REQUEST, 41, req2, 4);
        l2cap_input(&l, f, n, &o);
        l2cap_out_clear(&o);
        n = sig(f, L2CAP_CONNECTION_REQUEST, 42, req3, 4);
        l2cap_input(&l, f, n, &o);
        check(o.frames == 1 && o.frame[0][12] == L2CAP_CONNECT_NO_ROOM,
              "acceptor: a fifth channel, no room");
    }
}

/* ---- the whole of B5 ------------------------------------------------- */

/*
 * The host's side as `bluetooth.c` runs it: commands queued and sent one
 * at a time, each when the last is answered; events and ACL from the
 * controller to `classic.c`; its ACL to the controller within its
 * buffers; its keys and news kept for the checks.
 */
struct host {
    struct classic   c;
    struct btsim    *sim;
    struct classic_command queue[64];
    unsigned         head, count;
    bool             outstanding;
    uint16_t         sent;
    struct usb_key_change keys[64];
    unsigned         key_count;
    uint32_t         news;
    unsigned         passkeys;
    uint8_t          key_type;
    unsigned         unanswered;    /* answers to nothing sent */
    unsigned         auths;         /* Authentication Requested sent */
};

static void host_apply(struct host *h, const struct classic_out *out)
{
    unsigned i;

    for (i = 0; i < out->commands && h->count < 64; i++) {
        h->queue[(h->head + h->count++) % 64] = out->cmd[i];
    }
    for (i = 0; i < out->key_count && h->key_count < 64; i++) {
        h->keys[h->key_count++] = out->keys[i];
    }
    h->news |= out->news;
    if (out->news & CLASSIC_NEWS_PASSKEY) {
        h->passkeys++;
    }
    if (out->news & CLASSIC_NEWS_PAIRED) {
        h->key_type = out->key_type;
    }
}

/* One command to the controller, as the ring carries it. */
static void send_command(struct btsim *s, uint16_t opcode, const uint8_t *p,
                         unsigned n)
{
    uint8_t packet[300];

    packet[0] = HCI_PACKET_COMMAND;
    hci_command(packet + 1, sizeof packet - 1, opcode, p, n);
    btsim_take(s, packet, 4u + n);
}

/* Until neither side has anything more to say. */
static void run(struct host *h)
{
    uint8_t packet[BTSIM_PACKET_MAX], acl[HCI_RING_SLOT];
    unsigned rounds;

    for (rounds = 0; rounds < 2000; rounds++) {
        struct classic_out out;
        unsigned n;
        bool any = false;

        if (!h->outstanding && h->count != 0) {
            struct classic_command *k = &h->queue[h->head];

            h->head = (h->head + 1u) % 64;
            h->count--;
            h->outstanding = true;
            h->sent = k->opcode;
            h->auths += k->opcode == HCI_AUTH_REQUESTED;
            send_command(h->sim, k->opcode, k->params, k->length);
            any = true;
        }

        while ((n = classic_next_acl(&h->c, acl + 1, sizeof acl - 1)) != 0) {
            acl[0] = HCI_PACKET_ACL;
            btsim_take(h->sim, acl, n + 1u);
            any = true;
        }

        if ((n = btsim_next(h->sim, packet, sizeof packet)) != 0) {
            struct hci_event e;
            struct hci_answer a;

            any = true;
            classic_out_clear(&out);

            if (packet[0] == HCI_PACKET_ACL) {
                classic_acl(&h->c, packet + 1, n - 1, &out);
            } else if (hci_decode_event(packet + 1, n - 1, &e)) {
                if (hci_decode_answer(&e, &a)) {
                    if (h->outstanding && a.opcode == h->sent) {
                        h->outstanding = false;
                        classic_answered(&h->c, &a, &out);
                    } else {
                        h->unanswered++;
                    }
                } else {
                    classic_event(&h->c, &e, &out);
                }
            }
            host_apply(h, &out);
        }

        if (!any) {
            return;
        }
    }
}

/* The stack's setup, as far as Classic is concerned: Reset, the event
 * mask `bluetooth.c` sets - or the default, for the test that leaves it -
 * Secure Simple Pairing and page scan, and the buffers. */
static void host_start_keyed(struct host *h, struct btsim *s, bool mask,
                             bool ssp, uint16_t acl_length,
                             uint16_t acl_packets, const uint8_t *address,
                             const uint8_t *key, uint8_t type);

static void host_start(struct host *h, struct btsim *s, bool mask, bool ssp,
                       uint16_t acl_length, uint16_t acl_packets)
{
    host_start_keyed(h, s, mask, ssp, acl_length, acl_packets, 0, 0, 0);
}

/* The same, with a key handed back from the keyring between the stack's
 * start and its setup, as `bluetooth.c` does after a restart (B7). */
static void host_start_keyed(struct host *h, struct btsim *s, bool mask,
                             bool ssp, uint16_t acl_length,
                             uint16_t acl_packets, const uint8_t *address,
                             const uint8_t *key, uint8_t type)
{
    static const uint8_t stack_mask[8] = {
        0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x5F, 0x3F, 0x2C,
    };
    struct classic_out out;
    unsigned i;

    memset(h, 0, sizeof *h);
    h->sim = s;
    send_command(s, HCI_RESET, 0, 0);
    if (mask) {
        send_command(s, 0x0C01, stack_mask, 8);
    }
    while (btsim_next(s, (uint8_t[BTSIM_PACKET_MAX]){ 0 }, BTSIM_PACKET_MAX)) {
    }

    classic_start(&h->c, acl_length, acl_packets);
    if (key != 0) {
        check(classic_key_add(&h->c, address, key, type),
              "restart: the keyring's key handed back");
    }
    classic_out_clear(&out);
    classic_setup(&out);
    for (i = 0; i < out.commands; i++) {
        if (ssp || out.cmd[i].opcode != HCI_WRITE_SSP_MODE) {
            h->queue[h->count++] = out.cmd[i];
        }
    }
    run(h);
}

static const uint8_t K380[6] = { 0x80, 0x03, 0x00, 0x53, 0x4B, 0x02 };

/* evdev's numbers for the keys "kosmos" and Return, and "bt". */
#define KEY_K      37u
#define KEY_O      24u
#define KEY_S      31u
#define KEY_M      50u
#define KEY_ENTER  28u
#define KEY_B      48u
#define KEY_T      20u

/* Each key down then up, in order. */
static bool typed(const struct host *h, unsigned from, const uint16_t *codes,
                  unsigned n)
{
    unsigned i;

    if (h->key_count - from != 2u * n) {
        return false;
    }
    for (i = 0; i < n; i++) {
        const struct usb_key_change *d = &h->keys[from + 2 * i];

        if (d[0].code != codes[i] || !d[0].down
            || d[1].code != codes[i] || d[1].down) {
            return false;
        }
    }
    return true;
}

static void test_pair_and_type(void)
{
    static struct btsim s;
    static struct host h;
    static const uint16_t kosmos[] = {
        KEY_K, KEY_O, KEY_S, KEY_M, KEY_O, KEY_S, KEY_ENTER,
    };
    static const uint16_t bt[] = { KEY_B, KEY_T, KEY_ENTER };
    const struct classic_link *k;
    struct classic_out out;
    unsigned before;

    btsim_start(&s);
    s.k380.text = "kosmos\n";
    host_start(&h, &s, true, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    check(s.ssp && s.scan == 0x02, "setup: SSP on, page scan only");

    classic_out_clear(&out);
    check(classic_pair(&h.c, K380, &out), "pair: begun");
    host_apply(&h, &out);
    check(h.c.pair.state == CLASSIC_PAIR_CONNECTING, "pair: connecting");
    classic_out_clear(&out);
    check(!classic_pair(&h.c, K380, &out) && out.commands == 0,
          "pair: a second while the first is under way refused");
    run(&h);

    k = classic_link_to(&h.c, K380);
    check(h.passkeys == 1 && h.c.pair.passkey == BTSIM_PASSKEY
          && h.c.pair.remote_io == HCI_IO_KEYBOARD_ONLY,
          "pair: the passkey shown, the K380 a KeyboardOnly device");
    check(h.c.pair.typed == 6, "pair: six digits typed, one notification each");
    check(h.key_type == 0x05 && classic_paired(&h.c, K380),
          "pair: an authenticated link key, kept");
    check(k != 0 && k->authenticated && k->encrypted && k->hid_up
          && h.c.pair.state == CLASSIC_PAIR_DONE,
          "pair: authenticated, encrypted, HID in boot protocol, done");
    check((h.news & (CLASSIC_NEWS_CONNECTED | CLASSIC_NEWS_PAIRED
                     | CLASSIC_NEWS_ENCRYPTED | CLASSIC_NEWS_KEYBOARD))
          == (CLASSIC_NEWS_CONNECTED | CLASSIC_NEWS_PAIRED
              | CLASSIC_NEWS_ENCRYPTED | CLASSIC_NEWS_KEYBOARD)
          && !(h.news & CLASSIC_NEWS_FAILED), "pair: each step said");
    check(typed(&h, 0, kosmos, 7), "typing: k o s m o s Return, down and up");
    check(s.k380.reports == 14 && h.c.acl_free == BTSIM_ACL_PACKETS
          && k->in_flight == 0, "acl: every buffer given back");
    check(h.c.acl_refused == 0 && h.c.tx_dropped == 0 && h.c.events_refused == 0
          && k->rx.refused == 0 && k->l2.refused == 0 && s.dropped == 0
          && s.masked == 0 && s.acl_refused == 0 && h.unanswered == 0,
          "pair: nothing refused, dropped or masked on either side");

    /* It sleeps: the link goes, as the controller says it went. */
    {
        uint8_t p[3] = { (uint8_t)k->handle, 0, 0x13 };

        send_command(&s, HCI_DISCONNECT, p, 3);
        h.news = 0;
        run(&h);
    }
    check(classic_link_to(&h.c, K380) == 0 && (h.news & CLASSIC_NEWS_DISCONNECTED)
          && h.c.pair.state == CLASSIC_PAIR_DONE,
          "sleep: the link gone, the pairing still done");

    /* A key pressed: it pages us, is let in, authenticates with its key,
     * encrypts and opens the channels itself. */
    s.k380.text = "bt\n";
    before = h.key_count;
    h.news = 0;
    check(btsim_k380_wake(&s), "wake: the K380 pages the host");
    run(&h);
    k = classic_link_to(&h.c, K380);
    check(k != 0 && k->encrypted && k->hid_up && h.passkeys == 1
          && !(h.news & CLASSIC_NEWS_REJECTED),
          "wake: let in, encrypted by its key, typing - no passkey again");
    check(typed(&h, before, bt, 3), "wake: it types b t Return");
    check(k != 0 && h.c.acl_free == BTSIM_ACL_PACKETS && k->l2.refused == 0
          && s.dropped == 0, "wake: buffers back, nothing refused");

    /* It closes its channels: the keys it held let go, the link let go. */
    if (k == 0) {
        return;
    }
    {
        static const uint8_t held[10] = { 0xA1, 0x01, 0, 0, 0x0E, 0, 0, 0, 0, 0 };
        uint8_t packet[64];
        unsigned n = 0;

        /* K held, sent as the K380 would on its interrupt channel. */
        packet[n++] = HCI_PACKET_ACL;
        packet[n++] = (uint8_t)k->handle;
        packet[n++] = 0x20;
        packet[n++] = 14;
        packet[n++] = 0;
        packet[n++] = 10;
        packet[n++] = 0;
        packet[n++] = (uint8_t)k->hid.interrupt;
        packet[n++] = 0;
        memcpy(packet + n, held, 10);
        n += 10;
        classic_out_clear(&out);
        classic_acl(&h.c, packet + 1, n - 1, &out);
        host_apply(&h, &out);
        check(h.keys[h.key_count - 1].code == KEY_K
              && h.keys[h.key_count - 1].down, "hold: K down");

        send_command(&s, HCI_DISCONNECT, (uint8_t[3]){ (uint8_t)k->handle, 0,
                                                       0x13 }, 3);
        run(&h);
        check(h.keys[h.key_count - 1].code == KEY_K
              && !h.keys[h.key_count - 1].down,
              "gone: the link's held K let go");
    }
}

/* The K380's frames cut into pieces of 3 bytes, the host's into 5 with
 * one buffer: both reassemblies and the counting carry it. */
static void test_small_pieces(void)
{
    static struct btsim s;
    static struct host h;
    static const uint16_t bt[] = { KEY_B, KEY_T, KEY_ENTER };
    struct classic_out out;
    const struct classic_link *k;

    btsim_start(&s);
    s.k380.piece = 3;
    host_start(&h, &s, true, true, 5, 1);
    classic_out_clear(&out);
    classic_pair(&h.c, K380, &out);
    host_apply(&h, &out);
    run(&h);

    k = classic_link_to(&h.c, K380);
    check(k != 0 && k->hid_up && typed(&h, 0, bt, 3) && h.c.acl_free == 1
          && k->rx.refused == 0 && s.k380.rx.refused == 0,
          "pieces: 3-byte packets up, 5-byte packets down with one buffer");
}

/* A keyboard that opens control before any security: pending, then
 * answered once the pairing has encrypted the link - and the host opens
 * no second control channel beside it. */
static void test_eager(void)
{
    static struct btsim s;
    static struct host h;
    static const uint16_t bt[] = { KEY_B, KEY_T, KEY_ENTER };
    struct classic_out out;
    const struct classic_link *k;

    btsim_start(&s);
    s.k380.eager = true;
    host_start(&h, &s, true, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    classic_out_clear(&out);
    classic_pair(&h.c, K380, &out);
    host_apply(&h, &out);
    run(&h);

    k = classic_link_to(&h.c, K380);
    check(k != 0 && k->hid_up && typed(&h, 0, bt, 3)
          && h.c.pair.state == CLASSIC_PAIR_DONE,
          "eager: its early channel waited for security, then it typed");
    check(k != 0 && k->hid.control == 0x40 && k->hid.interrupt == 0x41,
          "eager: one control channel, one interrupt");
}

static void test_failures(void)
{
    static struct btsim s;
    static struct host h;
    struct classic_out out;

    /* The wrong digits typed. */
    btsim_start(&s);
    s.k380.wrong_passkey = true;
    host_start(&h, &s, true, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    classic_out_clear(&out);
    classic_pair(&h.c, K380, &out);
    host_apply(&h, &out);
    run(&h);
    check(h.c.pair.state == CLASSIC_PAIR_FAILED
          && h.c.pair.why == CLASSIC_WHY_PASSKEY
          && h.c.pair.status == HCI_ERROR_AUTH_FAILURE
          && !classic_paired(&h.c, K380) && classic_link_to(&h.c, K380) == 0
          && !s.k380.connected && h.key_count == 0,
          "wrong passkey: failed, said why, no key, the link let go");

    /* SSP never turned on: the controller falls back to a PIN. */
    btsim_start(&s);
    host_start(&h, &s, true, false, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    classic_out_clear(&out);
    classic_pair(&h.c, K380, &out);
    host_apply(&h, &out);
    run(&h);
    check(h.c.pair.state == CLASSIC_PAIR_FAILED
          && h.c.pair.why == CLASSIC_WHY_LEGACY && !s.k380.connected,
          "SSP off: legacy pairing refused");

    /* The event mask left at its default: SSP's questions never come, and
     * the pairing stays where it was. */
    btsim_start(&s);
    host_start(&h, &s, false, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    classic_out_clear(&out);
    classic_pair(&h.c, K380, &out);
    host_apply(&h, &out);
    run(&h);
    check(h.c.pair.state == CLASSIC_PAIR_AUTHENTICATING && s.masked == 1
          && h.passkeys == 0, "default mask: IO Capability Request kept back");

    /* A page nobody answers. */
    btsim_start(&s);
    host_start(&h, &s, true, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    {
        static const uint8_t nobody[6] = { 1, 2, 3, 4, 5, 0x02 };

        classic_out_clear(&out);
        classic_pair(&h.c, nobody, &out);
        host_apply(&h, &out);
        run(&h);
    }
    check(h.c.pair.state == CLASSIC_PAIR_FAILED
          && h.c.pair.why == CLASSIC_WHY_NO_ANSWER
          && h.c.pair.status == HCI_ERROR_PAGE_TIMEOUT,
          "page timeout: failed, nobody answered");

    /* An uninvited keyboard: paired with a host that has since forgotten
     * it - or never knew it - pages us and is turned away. */
    btsim_start(&s);
    s.k380.paired = true;
    host_start(&h, &s, true, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    check(btsim_k380_wake(&s), "uninvited: it pages");
    run(&h);
    check((h.news & CLASSIC_NEWS_REJECTED) && !s.k380.connected
          && classic_link_to(&h.c, K380) == 0,
          "uninvited: rejected, no link");

    /* Malformed: events shorter than they say, ACL for nobody. */
    {
        static const uint8_t cc[5] = { 0, 0x41, 0, 1, 2 };
        static const uint8_t nocp[4] = { 2, 0x41, 0, 1 };
        static const uint8_t stray[] = { 0x77, 0x20, 1, 0, 0 };
        struct hci_event e = { HCI_EVENT_CONNECTION_COMPLETE, 5, cc };

        classic_out_clear(&out);
        check(classic_event(&h.c, &e, &out) && h.c.events_refused == 1
              && out.commands == 0, "malformed: a short Connection Complete");
        e.code = HCI_EVENT_COMPLETED_PACKETS;
        e.length = 4;
        e.params = nocp;
        classic_event(&h.c, &e, &out);
        check(h.c.events_refused == 2,
              "malformed: Completed Packets whose count lies");
        classic_acl(&h.c, stray, sizeof stray, &out);
        check(h.c.acl_refused == 1, "malformed: ACL for a handle nobody has");
        e.code = HCI_EVENT_COMMAND_COMPLETE;
        check(!classic_event(&h.c, &e, &out), "events: not every event is ours");
    }
}

/*
 * **A paired keyboard comes back** (B7): paired, then the stack restarted -
 * a fresh `struct classic`, as a new process has - while btsim, which lives
 * in the USB driver's process, keeps the K380 and its key. The stack's
 * setup turns page scan on, and the K380 calls back by itself.
 */
static void test_reconnect(void)
{
    static struct btsim s;
    static struct host h, again;
    static const uint16_t bt[] = { KEY_B, KEY_T, KEY_ENTER };
    const struct classic_key *kept;
    const struct classic_link *k;
    struct classic_out out;
    uint8_t stored[CLASSIC_LINK_KEY], wrong[CLASSIC_LINK_KEY], type = 0;
    unsigned calls;

    btsim_start(&s);
    host_start(&h, &s, true, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    check(s.k380.calls == 0, "reconnect: an unpaired K380 does not call");
    classic_out_clear(&out);
    classic_pair(&h.c, K380, &out);
    host_apply(&h, &out);
    run(&h);

    /* What the caller stores when CLASSIC_NEWS_PAIRED is said. */
    kept = classic_key_for(&h.c, K380);
    check(kept != 0 && (h.news & CLASSIC_NEWS_PAIRED) && kept->type == 0x05
          && kept->type == h.key_type
          && memcmp(kept->key, s.k380.key, CLASSIC_LINK_KEY) == 0
          && typed(&h, 0, bt, 3),
          "reconnect: paired, typing, and the key readable for the keyring");
    if (kept == 0) {
        return;
    }
    memcpy(stored, kept->key, sizeof stored);
    type = kept->type;
    memcpy(wrong, stored, sizeof wrong);
    wrong[7] ^= 0x01;

    /* The stack restarts, and the keyring hands the key back. */
    calls = s.k380.calls;
    host_start_keyed(&again, &s, true, true, BTSIM_ACL_LENGTH,
                     BTSIM_ACL_PACKETS, K380, stored, type);
    k = classic_link_to(&again.c, K380);
    check(s.k380.calls == calls + 1, "reconnect: page scan on, the K380 calls");
    check(k != 0 && k->authenticated && k->encrypted && k->hid_up
          && again.passkeys == 0 && again.c.pair.state == CLASSIC_PAIR_NONE
          && s.k380.refused_keys == 0 && again.auths == 0,
          "reconnect: let in, its key taken, encrypted - no passkey");
    check((again.news & (CLASSIC_NEWS_CONNECTED | CLASSIC_NEWS_ENCRYPTED
                         | CLASSIC_NEWS_KEYBOARD))
          == (CLASSIC_NEWS_CONNECTED | CLASSIC_NEWS_ENCRYPTED
              | CLASSIC_NEWS_KEYBOARD)
          && !(again.news & (CLASSIC_NEWS_REJECTED | CLASSIC_NEWS_PAIRED
                             | CLASSIC_NEWS_FAILED | CLASSIC_NEWS_PASSKEY)),
          "reconnect: connected, encrypted, a keyboard - and no new pairing");
    check(k != 0 && k->hid.control != 0 && k->hid.interrupt != 0
          && l2cap_channel(&k->l2, k->hid.control) != 0
          && !l2cap_channel(&k->l2, k->hid.control)->initiator
          && !l2cap_channel(&k->l2, k->hid.interrupt)->initiator,
          "reconnect: both HID channels opened by the keyboard");
    check(typed(&again, 0, bt, 3), "reconnect: its b t Return arrive");
    check(again.c.acl_refused == 0 && again.c.tx_dropped == 0
          && again.c.events_refused == 0 && k != 0 && k->l2.refused == 0
          && again.c.acl_free == BTSIM_ACL_PACKETS && s.dropped == 0
          && s.masked == 0 && again.unanswered == 0,
          "reconnect: nothing refused, dropped or masked");

    /* Control: restarted without the key - the keyring empty. */
    calls = s.k380.calls;
    host_start(&again, &s, true, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    check(s.k380.calls == calls + 1 && (again.news & CLASSIC_NEWS_REJECTED)
          && classic_link_to(&again.c, K380) == 0 && !s.k380.connected
          && again.key_count == 0 && !(again.news & CLASSIC_NEWS_KEYBOARD),
          "no key: the K380 calls and is turned away, no keys");

    /* Control: restarted with the wrong key. */
    host_start_keyed(&again, &s, true, true, BTSIM_ACL_LENGTH,
                     BTSIM_ACL_PACKETS, K380, wrong, type);
    check(s.k380.refused_keys == 1 && !s.k380.connected
          && classic_link_to(&again.c, K380) == 0 && again.key_count == 0
          && (again.news & CLASSIC_NEWS_DISCONNECTED)
          && !(again.news & (CLASSIC_NEWS_KEYBOARD | CLASSIC_NEWS_ENCRYPTED)),
          "wrong key: authentication fails, the link goes, no keys");

    /* A keyboard that leaves the link's security to us: it opens control
     * at once, we answer pending, authenticate with the kept key, encrypt,
     * and only then let the channel open - as Linux does. */
    s.k380.lazy = true;
    host_start_keyed(&again, &s, true, true, BTSIM_ACL_LENGTH,
                     BTSIM_ACL_PACKETS, K380, stored, type);
    k = classic_link_to(&again.c, K380);
    check(k != 0 && k->authenticated && k->encrypted && k->hid_up
          && typed(&again, 0, bt, 3) && s.k380.refused_keys == 1
          && again.passkeys == 0 && again.auths == 1,
          "host secures: authenticated by us, encrypted, then it typed");

    host_start_keyed(&again, &s, true, true, BTSIM_ACL_LENGTH,
                     BTSIM_ACL_PACKETS, K380, wrong, type);
    check(s.k380.refused_keys == 2 && !s.k380.connected
          && classic_link_to(&again.c, K380) == 0 && again.key_count == 0
          && !(again.news & CLASSIC_NEWS_KEYBOARD),
          "host secures, wrong key: Authentication Failure, no keys");
    s.k380.lazy = false;

    /* Pairing from scratch still works after all of that. */
    host_start(&again, &s, true, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    classic_out_clear(&out);
    classic_pair(&again.c, K380, &out);
    host_apply(&again, &out);
    run(&again);
    k = classic_link_to(&again.c, K380);
    check(k != 0 && k->hid_up && again.passkeys == 1
          && again.c.pair.state == CLASSIC_PAIR_DONE,
          "reconnect: pairing again from scratch still works");
}

/* What `classic_key_add` takes, and what it will not push out. */
static void test_key_add(void)
{
    static struct classic c;
    static const uint8_t key[CLASSIC_LINK_KEY] = { 1, 2, 3, 4, 5, 6, 7, 8 };
    static const uint8_t other[CLASSIC_LINK_KEY] = { 9, 9, 9 };
    uint8_t a[6] = { 0x10, 0, 0, 0, 0, 0x02 };
    const struct classic_key *k;
    unsigned i, taken = 0;

    classic_start(&c, 64, 4);
    check(!classic_key_add(&c, a, key, 0x00) && !classic_key_add(&c, a, key, 0x03)
          && !classic_key_add(&c, a, key, 0x06) && !classic_paired(&c, a),
          "key add: legacy, debug and changed-combination keys refused");
    for (i = 0; i < CLASSIC_KEYS_KEPT; i++) {
        a[0] = (uint8_t)(0x10 + i);
        taken += classic_key_add(&c, a, key, i % 2 ? 0x05 : 0x08);
    }
    a[0] = 0x10;
    k = classic_key_for(&c, a);
    check(taken == CLASSIC_KEYS_KEPT && k != 0 && k->type == 0x08
          && memcmp(k->key, key, sizeof key) == 0, "key add: eight kept");
    a[0] = 0x30;
    check(!classic_key_add(&c, a, key, 0x05) && !classic_paired(&c, a),
          "key add: a ninth device refused, nothing pushed out");
    a[0] = 0x13;
    check(classic_key_add(&c, a, other, 0x07)
          && (k = classic_key_for(&c, a)) != 0 && k->type == 0x07
          && memcmp(k->key, other, sizeof other) == 0,
          "key add: a device's key replaced in its own place");
    classic_start(&c, 64, 4);
    check(classic_paired(&c, a), "key add: kept across a new adapter");
}

/* Forgetting (B7): the key dropped, the link ended with a Disconnect, and
 * a device that was never known is nothing to forget. */
static void test_forget(void)
{
    static struct btsim s;
    static struct host h;
    static const uint8_t stranger[6] = { 0x99, 0x88, 0x77, 0x66, 0x55, 0x44 };
    struct classic_out out;
    unsigned i;
    bool disconnect = false;

    btsim_start(&s);
    host_start(&h, &s, true, true, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    classic_out_clear(&out);
    classic_pair(&h.c, K380, &out);
    host_apply(&h, &out);
    run(&h);
    check(classic_paired(&h.c, K380) && classic_link_to(&h.c, K380) != 0,
          "forget: paired and connected first");

    classic_out_clear(&out);
    check(classic_forget(&h.c, K380, &out), "forget: a paired device is forgotten");
    for (i = 0; i < out.commands; i++) {
        disconnect = disconnect || (out.cmd[i].opcode == HCI_DISCONNECT
                                    && out.cmd[i].length == 3
                                    && out.cmd[i].params[2] == 0x13u);
    }
    check(!classic_paired(&h.c, K380) && classic_key_for(&h.c, K380) == 0,
          "forget: its key gone");
    check(disconnect, "forget: a Disconnect, the user's reason (0x13)");
    host_apply(&h, &out);
    run(&h);
    check(classic_link_to(&h.c, K380) == 0 && !s.k380.connected
          && (h.news & CLASSIC_NEWS_DISCONNECTED),
          "forget: the link ended, and said");

    classic_out_clear(&out);
    check(!classic_forget(&h.c, stranger, &out) && out.commands == 0,
          "forget: a device never known - false, and nothing sent");
    classic_out_clear(&out);
    check(!classic_forget(&h.c, K380, &out) && out.commands == 0,
          "forget: forgetting twice is nothing the second time");
}

int main(void)
{
    test_initiator();
    test_acceptor();
    test_pair_and_type();
    test_small_pieces();
    test_eager();
    test_failures();
    test_reconnect();
    test_key_add();
    test_forget();

    printf("l2cap: %d checks, %d failed\n", checks + fails, fails);

    return fails == 0 ? 0 : 1;
}

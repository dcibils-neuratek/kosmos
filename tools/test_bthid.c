/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Bluetooth HID on the host (`bluetooth.md` B5): `bthid.c` and `sdp.c`
 * against the Bluetooth HID Profile 1.1 and the Core specification's SDP
 * (Volume 3 Part B), then a Classic mouse and the K380 through `classic.c`
 * against `btsim`.
 *
 * The fixtures are composed from the specifications, not printed from a
 * device: SET_PROTOCOL boot is 70h and report 71h (7.4.6), HANDSHAKE
 * successful 00h (7.4.1), an input report A1h and its ID (7.4.9). The keys
 * are evdev's codes: KEY_A 30, KEY_B 48, KEY_LEFTSHIFT 42, KEY_VOLUMEUP 115.
 */

#include <stdio.h>
#include <string.h>

#include "../user/drivers/bluetooth/bthid.h"
#include "../user/drivers/bluetooth/sdp.h"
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

#define KEY_A          30u
#define KEY_B          48u
#define KEY_LEFTSHIFT  42u
#define KEY_VOLUMEUP   115u
#define KEY_ENTER      28u
#define KEY_T          20u

static bool has(const struct bthid_input *in, unsigned code, int down)
{
    unsigned i;

    for (i = 0; i < in->key_count; i++) {
        if (in->keys[i].code == code && (in->keys[i].down != 0) == (down != 0)) {
            return true;
        }
    }
    return false;
}

/* One report through `bthid_interrupt`, from nothing. */
static struct bthid_input in;

static unsigned report(struct bthid *h, const uint8_t *data, unsigned n)
{
    memset(&in, 0, sizeof in);
    bthid_interrupt(h, data, n, &in);
    return in.key_count;
}

/* A keyboard laid out as a boot keyboard under ID 1, and one Consumer
 * usage of 16 bits under ID 3 (HID 1.11 6.2.2, HUT 1.4 10 and 15). */
static const uint8_t KEYBOARD[] = {
    0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x85, 0x01,
    0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01,
    0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
    0x95, 0x01, 0x75, 0x08, 0x81, 0x01,
    0x95, 0x06, 0x75, 0x08, 0x15, 0x00, 0x26, 0xFF, 0x00,
    0x05, 0x07, 0x19, 0x00, 0x2A, 0xFF, 0x00, 0x81, 0x00,
    0xC0,
    0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x03,
    0x75, 0x10, 0x95, 0x01, 0x15, 0x00, 0x26, 0x9C, 0x02,
    0x19, 0x00, 0x2A, 0x9C, 0x02, 0x81, 0x00,
    0xC0,
};

/* A mouse under ID 2: three buttons, five bits of padding, X and Y in 16
 * bits, a wheel in 8. */
static const uint8_t MOUSE[] = {
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x02, 0x09, 0x01, 0xA1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01,
    0x95, 0x03, 0x75, 0x01, 0x81, 0x02,
    0x95, 0x01, 0x75, 0x05, 0x81, 0x01,
    0x05, 0x01, 0x16, 0x01, 0x80, 0x26, 0xFF, 0x7F, 0x75, 0x10, 0x95, 0x02,
    0x09, 0x30, 0x09, 0x31, 0x81, 0x06,
    0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x01, 0x09, 0x38, 0x81, 0x06,
    0xC0, 0xC0,
};

static void open_both(struct bthid *h)
{
    bthid_start(h);
    h->control = 0x40;
    h->interrupt = 0x41;
}

static void test_boot(void)
{
    struct bthid h;
    uint8_t b = 0;
    static const uint8_t a_down[10] = { 0xA1, 0x01, 0, 0, 0x04, 0, 0, 0, 0, 0 };
    static const uint8_t ab_down[10] = { 0xA1, 0x01, 0x02, 0, 0x05, 0x04, 0, 0, 0, 0 };
    static const uint8_t none[10] = { 0xA1, 0x01, 0, 0, 0, 0, 0, 0, 0, 0 };
    static const uint8_t rolled[10] = { 0xA1, 0x01, 0, 0, 1, 1, 1, 1, 1, 1 };
    static const uint8_t moved[6] = { 0xA1, 0x02, 0x01, 0x05, 0xFD, 0x01 };
    static const uint8_t short_mouse[4] = { 0xA1, 0x02, 0x01, 0x05 };
    static const uint8_t ok = 0x00, unsupported = 0x03, unplug = 0x15;

    bthid_start(&h);
    h.control = 0x40;
    check(!bthid_ready(&h, &b), "ready: not with control alone");
    h.interrupt = 0x41;
    check(!bthid_ready(&h, &b), "ready: not before the layout is known");
    bthid_describe(&h, 0, 0);
    check(bthid_ready(&h, &b) && b == 0x70, "ready: no descriptor, SET_PROTOCOL boot, 70h");
    check(!bthid_ready(&h, &b), "ready: asked once");

    check(report(&h, a_down, 10) == 0 && h.refused == 1,
          "boot: no report read before the protocol is on");
    check(bthid_control(&h, &ok, 1) == BTHID_ON && h.on,
          "control: HANDSHAKE successful turns it on");
    check(bthid_control(&h, &ok, 1) == BTHID_NOTHING,
          "control: a second HANDSHAKE is nobody's answer");
    check(bthid_control(&h, &ok, 0) == BTHID_NOTHING, "control: empty refused");

    check(report(&h, a_down, 10) == 1 && has(&in, KEY_A, 1), "boot: A down");
    check(report(&h, a_down, 10) == 0, "boot: A held says nothing more");
    check(report(&h, ab_down, 10) == 2 && has(&in, KEY_LEFTSHIFT, 1)
          && has(&in, KEY_B, 1), "boot: shift and B down, A still held");
    check(report(&h, rolled, 10) == 1 && has(&in, KEY_LEFTSHIFT, 0),
          "boot: a rollover says only the modifiers");
    check(report(&h, none, 10) == 2 && has(&in, KEY_A, 0) && has(&in, KEY_B, 0),
          "boot: after a rollover, A and B let go");

    report(&h, moved, 6);
    check(in.moved && in.dx == 5 && in.dy == -3 && in.wheel == 1
          && h.buttons == 1 && in.key_count == 0,
          "boot: a mouse's report under ID 2, a wheel in its fourth byte");
    report(&h, short_mouse, 4);
    check(!in.moved, "boot: a mouse's report shorter than three bytes refused");
    check(report(&h, a_down, 9) == 0 && report(&h, a_down + 1, 9) == 0,
          "boot: a short report, and one with no DATA header, refused");

    report(&h, a_down, 10);
    memset(&in, 0, sizeof in);
    bthid_release(&h, &in);
    check(in.key_count == 1 && has(&in, KEY_A, 0) && in.moved && h.buttons == 0,
          "release: A let go, and the button");
    memset(&in, 0, sizeof in);
    bthid_release(&h, &in);
    check(in.key_count == 0 && !in.moved, "release: once");

    check(bthid_control(&h, &unplug, 1) == BTHID_UNPLUGGED,
          "control: virtual cable unplug, 15h");

    open_both(&h);
    bthid_describe(&h, 0, 0);
    bthid_ready(&h, &b);
    check(bthid_control(&h, &unsupported, 1) == BTHID_REFUSED && !h.on,
          "control: HANDSHAKE unsupported refuses it");
}

static void test_report(void)
{
    struct bthid h;
    uint8_t b = 0;
    static const uint8_t ok = 0x00;
    static const uint8_t a_down[10] = { 0xA1, 0x01, 0, 0, 0x04, 0, 0, 0, 0, 0 };
    static const uint8_t volume_up[4] = { 0xA1, 0x03, 0xE9, 0x00 };
    static const uint8_t volume_off[4] = { 0xA1, 0x03, 0x00, 0x00 };
    static const uint8_t moved[8] = { 0xA1, 0x02, 0x02, 0x2C, 0x01, 0x38, 0xFF, 0xFF };
    static const uint8_t other[3] = { 0xA1, 0x07, 0x00 };

    open_both(&h);
    bthid_describe(&h, KEYBOARD, sizeof KEYBOARD);
    check(h.layout.report && h.layout.keyboard.ok && h.layout.keyboard.id == 1
          && h.layout.media.ok && !h.layout.mouse.ok,
          "report: the keyboard under ID 1 and media keys found");
    check(bthid_ready(&h, &b) && b == 0x71, "report: SET_PROTOCOL report, 71h");
    bthid_control(&h, &ok, 1);
    check(report(&h, a_down, 10) == 1 && has(&in, KEY_A, 1), "report: A down");
    check(report(&h, volume_up, 4) == 1 && has(&in, KEY_VOLUMEUP, 1),
          "report: Volume Up (E9h) down, under ID 3");
    check(report(&h, volume_off, 4) == 1 && has(&in, KEY_VOLUMEUP, 0),
          "report: and up");
    check(report(&h, other, 3) == 0 && h.refused == 0,
          "report: an ID nothing describes says nothing");
    report(&h, volume_up, 4);
    memset(&in, 0, sizeof in);
    bthid_release(&h, &in);
    check(has(&in, KEY_VOLUMEUP, 0) && has(&in, KEY_A, 0),
          "report: the link gone, A and Volume Up let go");

    open_both(&h);
    bthid_describe(&h, MOUSE, sizeof MOUSE);
    check(h.layout.report && h.layout.mouse.ok && h.layout.mouse.id == 2
          && h.layout.mouse.x_bits == 16 && h.layout.mouse.wheel_bits == 8
          && !h.layout.keyboard.ok, "report: the mouse under ID 2, 16-bit X and Y");
    bthid_ready(&h, &b);
    bthid_control(&h, &ok, 1);
    report(&h, moved, 8);
    check(in.moved && in.dx == 300 && in.dy == -200 && in.wheel == -1
          && h.buttons == 2, "report: right button, 300 across, 200 up, a notch down");

    open_both(&h);
    bthid_describe(&h, KEYBOARD, 20);
    check(!h.layout.report, "report: a descriptor cut short is boot protocol");
}

/* ---- SDP ------------------------------------------------------------- */

static void test_sdp(void)
{
    static const uint8_t asked[18] = {
        0x06, 0x00, 0x01, 0x00, 0x0D,
        0x35, 0x03, 0x19, 0x11, 0x24, 0x02, 0x00,
        0x35, 0x03, 0x09, 0x02, 0x06, 0x00,
    };
    struct sdp_query q;
    uint8_t out[SDP_REQUEST_MAX], lists[128], pdu[160];
    const uint8_t *d;
    unsigned n, at = 0, len;

    memset(&q, 0, sizeof q);
    sdp_start(&q);
    n = sdp_request(&q, out);
    check(n == sizeof asked && memcmp(out, asked, n) == 0,
          "sdp: Service Search Attribute Request for 1124h, attribute 0206h");

    /* DES{ DES{ uint16 0206h, DES{ DES{ uint8 22h, text } } } }, with an
     * attribute before it that is not the one asked for. */
    lists[at++] = 0x35; lists[at++] = (uint8_t)(sizeof MOUSE + 19);
    lists[at++] = 0x35; lists[at++] = (uint8_t)(sizeof MOUSE + 17);
    lists[at++] = 0x09; lists[at++] = 0x02; lists[at++] = 0x01;
    lists[at++] = 0x09; lists[at++] = 0x01; lists[at++] = 0x11;
    lists[at++] = 0x09; lists[at++] = 0x02; lists[at++] = 0x06;
    lists[at++] = 0x35; lists[at++] = (uint8_t)(sizeof MOUSE + 6);
    lists[at++] = 0x35; lists[at++] = (uint8_t)(sizeof MOUSE + 4);
    lists[at++] = 0x08; lists[at++] = 0x22;
    lists[at++] = 0x25; lists[at++] = (uint8_t)sizeof MOUSE;
    memcpy(lists + at, MOUSE, sizeof MOUSE);
    at += sizeof MOUSE;

    /* In two parts: the first with a continuation state of three bytes. */
    pdu[0] = 0x07; pdu[1] = 0x00; pdu[2] = 0x01;
    pdu[5] = 0x00; pdu[6] = 30;
    memcpy(pdu + 7, lists, 30);
    pdu[37] = 3; pdu[38] = 0xAA; pdu[39] = 0xBB; pdu[40] = 0xCC;
    pdu[3] = 0; pdu[4] = 36;
    check(sdp_answer(&q, pdu, 41) == SDP_MORE, "sdp: a part, with more to come");
    n = sdp_request(&q, out);
    check(n == sizeof asked + 3 && out[2] == 0x02 && out[4] == 0x10
          && out[17] == 3 && out[18] == 0xAA && out[20] == 0xCC,
          "sdp: asked again with the continuation and the next transaction");
    check(sdp_answer(&q, pdu, 41) == SDP_FAILED,
          "sdp: an answer to the old transaction refused");

    len = at - 30u;
    pdu[2] = 0x02;
    pdu[5] = 0; pdu[6] = (uint8_t)len;
    memcpy(pdu + 7, lists + 30, len);
    pdu[7 + len] = 0;
    pdu[3] = 0; pdu[4] = (uint8_t)(len + 3u);
    check(sdp_answer(&q, pdu, 8 + len) == SDP_DONE, "sdp: the last part");
    check(sdp_report_descriptor(&q, &d, &n) && n == sizeof MOUSE
          && memcmp(d, MOUSE, n) == 0, "sdp: the Report descriptor found");

    /* An error response; a part whose byte count lies. */
    sdp_start(&q);
    sdp_request(&q, out);
    {
        uint8_t err[7] = { 0x01, 0x00, 0x03, 0x00, 0x02, 0x00, 0x02 };

        check(sdp_answer(&q, err, 7) == SDP_FAILED, "sdp: an Error Response");
    }
    sdp_start(&q);
    sdp_request(&q, out);
    pdu[2] = 0x04;
    pdu[6] = 200;
    check(sdp_answer(&q, pdu, 8 + len) == SDP_FAILED,
          "sdp: a byte count past the PDU refused");
    sdp_start(&q);
    memcpy(q.answer, lists, 20);
    q.have = 20;
    check(!sdp_report_descriptor(&q, &d, &n), "sdp: a list cut short has none");
}

/* ---- a Classic mouse and the K380, through classic.c ------------------ */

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
    unsigned         moves;
    int32_t          dx, dy, wheel;
    uint32_t         buttons_seen;  /* each button state, a bit for each */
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
    if (out->moved) {
        h->moves++;
        h->dx += out->dx;
        h->dy += out->dy;
        h->wheel += out->wheel;
        h->buttons_seen |= 1u << classic_buttons(&h->c);
    }
    h->news |= out->news;
}

static void send_command(struct btsim *s, uint16_t opcode, const uint8_t *p,
                         unsigned n)
{
    uint8_t packet[300];

    packet[0] = HCI_PACKET_COMMAND;
    hci_command(packet + 1, sizeof packet - 1, opcode, p, n);
    btsim_take(s, packet, 4u + n);
}

static void run(struct host *h)
{
    uint8_t packet[BTSIM_PACKET_MAX], acl[HCI_RING_SLOT];
    unsigned rounds;

    for (rounds = 0; rounds < 4000; rounds++) {
        struct classic_out out;
        unsigned n;
        bool any = false;

        if (!h->outstanding && h->count != 0) {
            struct classic_command *k = &h->queue[h->head];

            h->head = (h->head + 1u) % 64;
            h->count--;
            h->outstanding = true;
            h->sent = k->opcode;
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

static void host_start(struct host *h, struct btsim *s)
{
    static const uint8_t mask[8] = {
        0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x5F, 0x3F, 0x2C,
    };
    struct classic_out out;
    unsigned i;

    memset(h, 0, sizeof *h);
    h->sim = s;
    send_command(s, HCI_RESET, 0, 0);
    send_command(s, 0x0C01, mask, 8);
    while (btsim_next(s, (uint8_t[BTSIM_PACKET_MAX]){ 0 }, BTSIM_PACKET_MAX)) {
    }
    classic_start(&h->c, BTSIM_ACL_LENGTH, BTSIM_ACL_PACKETS);
    classic_out_clear(&out);
    classic_setup(&out);
    for (i = 0; i < out.commands; i++) {
        h->queue[h->count++] = out.cmd[i];
    }
    run(h);
}

static const uint8_t K380[6] = { 0x80, 0x03, 0x00, 0x53, 0x4B, 0x02 };
static const uint8_t M557[6] = { 0x57, 0x55, 0x00, 0x53, 0x4B, 0x02 };

static void test_mouse(void)
{
    static struct btsim s;
    static struct host h;
    const struct classic_link *k;
    struct classic_out out;

    btsim_start(&s);
    host_start(&h, &s);
    classic_out_clear(&out);
    check(classic_pair(&h.c, M557, &out), "mouse: pairing begun");
    host_apply(&h, &out);
    run(&h);

    k = classic_link_to(&h.c, M557);
    check(h.c.pair.state == CLASSIC_PAIR_DONE
          && h.c.pair.remote_io == HCI_IO_NO_INPUT_OUTPUT && h.c.pair.passkey == 0
          && classic_paired(&h.c, M557)
          && classic_key_for(&h.c, M557)->type == 0x04,
          "mouse: paired by Just Works, an unauthenticated key kept");
    check(k != 0 && k->hid_up && k->hid.layout.report && k->hid.layout.mouse.ok
          && s.mouse.report_protocol && s.mouse.sdp_asked >= 2,
          "mouse: its descriptor read by SDP in parts, report protocol on");
    check(k != 0 && k->sdp_cid == 0 && s.mouse.sdp_host == 0,
          "mouse: the SDP channel closed after");
    check(h.moves == 3 && h.dx == BTSIM_MOUSE_DX && h.dy == BTSIM_MOUSE_DY
          && h.wheel == 1 && h.buttons_seen == 0x3u && h.key_count == 0,
          "mouse: moved, a notch of the wheel, the left button down and up");
    check(k != 0 && k->hid.mouse && !k->hid.keyboard && k->hid.refused == 0
          && k->l2.refused == 0 && h.c.acl_free == BTSIM_ACL_PACKETS
          && s.dropped == 0 && s.acl_refused == 0,
          "mouse: nothing refused or dropped, every buffer back");

    /* The button held as the link goes: let go. */
    {
        uint8_t packet[16] = { HCI_PACKET_ACL, (uint8_t)k->handle, 0x20, 12, 0,
                               8, 0, (uint8_t)k->hid.interrupt, 0,
                               0xA1, 0x02, 0x01, 0, 0, 0, 0 };

        classic_out_clear(&out);
        classic_acl(&h.c, packet + 1, 16, &out);
        host_apply(&h, &out);
        check(classic_buttons(&h.c) == 1, "mouse: left button held");
        h.moves = 0;
        send_command(&s, HCI_DISCONNECT,
                     (uint8_t[3]){ (uint8_t)k->handle, 0, 0x13 }, 3);
        run(&h);
        check(h.moves == 1 && classic_buttons(&h.c) == 0,
              "mouse: the link gone, its button let go");
    }

    /* The K380 beside it: report protocol, a key and Volume Up. */
    classic_out_clear(&out);
    s.k380.text = "t\n";
    classic_pair(&h.c, K380, &out);
    host_apply(&h, &out);
    run(&h);
    k = classic_link_to(&h.c, K380);
    check(k != 0 && k->hid_up && k->hid.layout.keyboard.ok
          && k->hid.layout.media.ok && s.k380.report_protocol
          && h.key_count == 4 && h.keys[0].code == KEY_T
          && h.keys[2].code == KEY_ENTER,
          "K380: in report protocol, it types t and Return");
    {
        uint8_t packet[13] = { HCI_PACKET_ACL, (uint8_t)k->handle, 0x20, 8, 0,
                               4, 0, (uint8_t)k->hid.interrupt, 0,
                               0xA1, 0x03, 0xE9, 0x00 };

        classic_out_clear(&out);
        classic_acl(&h.c, packet + 1, 12, &out);
        check(out.key_count == 1 && out.keys[0].code == KEY_VOLUMEUP
              && out.keys[0].down, "K380: its Volume Up key, by report ID 3");
    }
}

/* A device whose record holds no descriptor: boot protocol. */
static void test_no_record(void)
{
    static struct btsim s;
    static struct host h;
    const struct classic_link *k;
    struct classic_out out;

    btsim_start(&s);
    s.mouse.descriptor_length = 0;
    host_start(&h, &s);
    classic_out_clear(&out);
    classic_pair(&h.c, M557, &out);
    host_apply(&h, &out);
    run(&h);
    k = classic_link_to(&h.c, M557);
    check(k != 0 && k->hid_up && !k->hid.layout.report && !s.mouse.report_protocol
          && h.moves == 3 && h.dx == 127 && h.dy == -127,
          "no record: boot protocol, its movement in bytes");
}

int main(void)
{
    test_boot();
    test_report();
    test_sdp();
    test_mouse();
    test_no_record();

    printf("bthid: %d checks, %d failed\n", checks + fails, fails);
    return fails == 0 ? 0 : 1;
}

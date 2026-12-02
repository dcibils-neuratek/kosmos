/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A Bluetooth keyboard's HID transactions, read on the host (`bluetooth.md`
 * B5): `bthid.c` against the Bluetooth HID Profile 1.1's layout.
 *
 * The fixtures are composed from the profile, not printed from a device:
 * SET_PROTOCOL boot is 70h (7.4.6), HANDSHAKE successful 00h (7.4.1), and
 * a boot keyboard's input report A1h 01h and eight bytes (7.4.9 and the
 * boot protocol's report IDs, 3.3.2). The keys each report gives are the
 * evdev codes `usb_decode_key` gives a USB keyboard's: KEY_A is 30, KEY_B
 * 48, KEY_LEFTSHIFT 42.
 *
 * And what a keyboard does not send: reports before boot protocol is on,
 * a report under the mouse's ID, a short one, a rollover, and a HANDSHAKE
 * nobody asked for.
 */

#include <stdio.h>
#include <string.h>

#include "../user/drivers/bluetooth/bthid.h"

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

static bool has(const struct usb_key_change *k, unsigned n, unsigned code,
                int down)
{
    unsigned i;

    for (i = 0; i < n; i++) {
        if (k[i].code == code && (k[i].down != 0) == (down != 0)) {
            return true;
        }
    }
    return false;
}

int main(void)
{
    struct bthid h;
    struct usb_key_change k[BTHID_CHANGES_MAX];
    uint8_t b = 0;
    unsigned n;
    static const uint8_t a_down[10] = { 0xA1, 0x01, 0, 0, 0x04, 0, 0, 0, 0, 0 };
    static const uint8_t ab_down[10] = { 0xA1, 0x01, 0x02, 0, 0x05, 0x04, 0, 0, 0, 0 };
    static const uint8_t none[10] = { 0xA1, 0x01, 0, 0, 0, 0, 0, 0, 0, 0 };
    static const uint8_t rolled[10] = { 0xA1, 0x01, 0, 0, 1, 1, 1, 1, 1, 1 };
    static const uint8_t mouse[10] = { 0xA1, 0x02, 0, 0, 0x04, 0, 0, 0, 0, 0 };
    static const uint8_t ok = 0x00, unsupported = 0x03, unplug = 0x15;

    bthid_start(&h);

    /* Nothing asked until both channels are open. */
    h.control = 0x40;
    check(!bthid_ready(&h, &b), "ready: not with control alone");
    h.interrupt = 0x41;
    check(bthid_ready(&h, &b) && b == 0x70, "ready: SET_PROTOCOL boot, 70h");
    check(!bthid_ready(&h, &b), "ready: asked once");

    /* A report before the answer is not read: the keyboard may still be in
     * report protocol, whose reports are not a boot keyboard's. */
    check(bthid_interrupt(&h, a_down, 10, k, BTHID_CHANGES_MAX) == 0
          && h.refused == 1, "report: none before boot protocol");

    check(bthid_control(&h, &ok, 1) == BTHID_BOOT_ON && h.boot,
          "control: HANDSHAKE successful turns boot on");
    check(bthid_control(&h, &ok, 1) == BTHID_NOTHING,
          "control: a second HANDSHAKE is nobody's answer");
    check(bthid_control(&h, &ok, 0) == BTHID_NOTHING, "control: empty refused");

    n = bthid_interrupt(&h, a_down, 10, k, BTHID_CHANGES_MAX);
    check(n == 1 && k[0].code == KEY_A && k[0].down, "report: A down");
    n = bthid_interrupt(&h, a_down, 10, k, BTHID_CHANGES_MAX);
    check(n == 0, "report: A held says nothing more");
    n = bthid_interrupt(&h, ab_down, 10, k, BTHID_CHANGES_MAX);
    check(n == 2 && has(k, n, KEY_LEFTSHIFT, 1) && has(k, n, KEY_B, 1),
          "report: shift and B down, A still held, in another slot");

    /* Rollover: nothing about the slots; the next report against what was
     * really down, so A and B let go during it are let go. */
    n = bthid_interrupt(&h, rolled, 10, k, BTHID_CHANGES_MAX);
    check(n == 1 && has(k, n, KEY_LEFTSHIFT, 0), "report: rollover, only shift");
    n = bthid_interrupt(&h, none, 10, k, BTHID_CHANGES_MAX);
    check(n == 2 && has(k, n, KEY_A, 0) && has(k, n, KEY_B, 0),
          "report: after a rollover, A and B let go");

    check(bthid_interrupt(&h, mouse, 10, k, BTHID_CHANGES_MAX) == 0
          && bthid_interrupt(&h, a_down, 9, k, BTHID_CHANGES_MAX) == 0
          && bthid_interrupt(&h, a_down + 1, 9, k, BTHID_CHANGES_MAX) == 0,
          "report: a mouse's ID, a short one, no DATA header refused");

    /* The link goes with A held: A let go, once. */
    bthid_interrupt(&h, a_down, 10, k, BTHID_CHANGES_MAX);
    n = bthid_release(&h, k, BTHID_CHANGES_MAX);
    check(n == 1 && k[0].code == KEY_A && !k[0].down, "release: A let go");
    check(bthid_release(&h, k, BTHID_CHANGES_MAX) == 0, "release: once");

    check(bthid_control(&h, &unplug, 1) == BTHID_UNPLUGGED,
          "control: virtual cable unplug, 15h");

    bthid_start(&h);
    h.control = 0x40;
    h.interrupt = 0x41;
    bthid_ready(&h, &b);
    check(bthid_control(&h, &unsupported, 1) == BTHID_REFUSED && !h.boot,
          "control: HANDSHAKE unsupported refuses boot");

    printf("bthid: %d checks, %d failed\n", checks + fails, fails);

    return fails == 0 ? 0 : 1;
}

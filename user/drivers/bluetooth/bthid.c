/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A Bluetooth keyboard's reports. `bthid.h` says what and why; the section
 * numbers are the Bluetooth HID Profile 1.1's.
 */

#include "bthid.h"

#include <string.h>

void bthid_start(struct bthid *h)
{
    memset(h, 0, sizeof *h);
}

bool bthid_ready(struct bthid *h, uint8_t *out)
{
    if (h->control == 0 || h->interrupt == 0 || h->asked) {
        return false;
    }

    h->asked = true;
    *out = (uint8_t)(BTHID_SET_PROTOCOL << 4 | BTHID_PROTOCOL_BOOT);
    return true;
}

int bthid_control(struct bthid *h, const uint8_t *data, unsigned length)
{
    uint8_t type, parameter;

    if (length < 1u) {
        h->refused++;
        return BTHID_NOTHING;
    }

    type = data[0] >> 4;
    parameter = data[0] & 0x0Fu;

    if (type == BTHID_HANDSHAKE && h->asked && !h->boot) {
        if (parameter == BTHID_HANDSHAKE_OK) {
            h->boot = true;
            return BTHID_BOOT_ON;
        }
        return BTHID_REFUSED;
    }

    if (type == BTHID_CONTROL && parameter == BTHID_UNPLUG) {
        return BTHID_UNPLUGGED;
    }

    /* A HANDSHAKE nobody waits for, DATA on control, a suspend: none of
     * them asks anything of a host that only reads a keyboard. */
    h->refused++;
    return BTHID_NOTHING;
}

/*
 * **A report against the last one.** The slots kept are the last that were
 * not a rollover - six slots of ErrorRollOver say nothing of which keys are
 * down, so the report after one is compared with the real state before it,
 * and a key let go during the rollover is let go here too. A rollover's
 * modifier byte is kept, since those are bits and still true.
 */
static bool rollover(const uint8_t *report)
{
    unsigned i;

    for (i = 2; i < BTHID_KEY_REPORT; i++) {
        if (report[i] != 0x01u) {
            return false;
        }
    }
    return true;
}

unsigned bthid_interrupt(struct bthid *h, const uint8_t *data, unsigned length,
                         struct usb_key_change *out, unsigned max)
{
    const uint8_t *report = data + 2;
    unsigned n;

    /* DATA Input, the boot keyboard's ID, its eight bytes (7.4.9, 3.3.2). */
    if (!h->boot || length != 2u + BTHID_KEY_REPORT
        || data[0] != (BTHID_DATA << 4 | BTHID_DATA_INPUT)
        || data[1] != BTHID_BOOT_KEYBOARD) {
        h->refused++;
        return 0;
    }

    h->reports++;
    n = usb_decode_keys(report, BTHID_KEY_REPORT, h->was, BTHID_KEY_REPORT,
                        out, max);

    if (!rollover(report)) {
        memcpy(h->was, report, BTHID_KEY_REPORT);
    } else {
        h->was[0] = report[0];              /* the modifiers are still bits */
    }

    return n;
}

unsigned bthid_release(struct bthid *h, struct usb_key_change *out,
                       unsigned max)
{
    static const uint8_t none[BTHID_KEY_REPORT] = { 0 };
    unsigned n = usb_decode_keys(none, BTHID_KEY_REPORT, h->was,
                                 BTHID_KEY_REPORT, out, max);

    memset(h->was, 0, sizeof h->was);
    return n;
}

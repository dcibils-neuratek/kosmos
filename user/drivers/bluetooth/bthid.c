/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A Bluetooth keyboard's or mouse's reports. `bthid.h` says what; the
 * section numbers are the Bluetooth HID Profile 1.1's.
 */

#include "bthid.h"

#include <string.h>

void bthid_start(struct bthid *h)
{
    memset(h, 0, sizeof *h);
}

void bthid_layout_read(struct bthid_layout *layout, const uint8_t *descriptor,
                       unsigned length)
{
    memset(layout, 0, sizeof *layout);

    if (descriptor == 0 || length == 0) {
        return;
    }

    usb_decode_keyboard_report(descriptor, length, &layout->keyboard);
    usb_decode_mouse_report(descriptor, length, &layout->mouse);
    usb_decode_media_report(descriptor, length, &layout->media);
    layout->report = layout->keyboard.ok || layout->mouse.ok
                     || layout->media.ok;
}

void bthid_describe(struct bthid *h, const uint8_t *descriptor,
                    unsigned length)
{
    bthid_layout_read(&h->layout, descriptor, length);
    h->described = true;
}

bool bthid_ready(struct bthid *h, uint8_t *out)
{
    if (h->control == 0 || h->interrupt == 0 || !h->described || h->asked) {
        return false;
    }

    h->asked = true;
    *out = (uint8_t)(BTHID_SET_PROTOCOL << 4
                     | (h->layout.report ? BTHID_PROTOCOL_REPORT
                                         : BTHID_PROTOCOL_BOOT));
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

    if (type == BTHID_HANDSHAKE && h->asked && !h->on) {
        if (parameter == BTHID_HANDSHAKE_OK) {
            h->on = true;
            return BTHID_ON;
        }
        return BTHID_REFUSED;
    }

    if (type == BTHID_CONTROL && parameter == BTHID_UNPLUG) {
        return BTHID_UNPLUGGED;
    }

    /* A HANDSHAKE nobody waits for, DATA on control, a suspend: none of
     * them asks anything of a host that only reads input. */
    h->refused++;
    return BTHID_NOTHING;
}

/* Six slots of ErrorRollOver say nothing of which keys are down. */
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

/* A keyboard's eight bytes against the last ones read. After a rollover
 * the slots kept are the last real ones, so a key let go during it is let
 * go by the next report; its modifier byte is kept, since bits stay true. */
static void keys(struct bthid *h, const uint8_t *report, struct bthid_input *in)
{
    in->key_count += usb_decode_keys(report, BTHID_KEY_REPORT, h->was,
                                     BTHID_KEY_REPORT, in->keys + in->key_count,
                                     BTHID_CHANGES_MAX - in->key_count);
    if (!rollover(report)) {
        memcpy(h->was, report, BTHID_KEY_REPORT);
    } else {
        h->was[0] = report[0];
    }
    h->keyboard = true;
}

static void motion(struct bthid *h, uint32_t buttons, int32_t dx, int32_t dy,
                   int32_t wheel, struct bthid_input *in)
{
    h->buttons = buttons & 0x07u;
    h->mouse = true;
    in->moved = true;
    in->dx += dx;
    in->dy += dy;
    in->wheel += wheel;
}

/* A mouse's fields where its descriptor put them, after its ID. */
static void described_motion(struct bthid *h, const uint8_t *body,
                             unsigned length, struct bthid_input *in)
{
    const struct usb_mouse_report *m = &h->layout.mouse;
    uint32_t buttons = (uint32_t)usb_report_field(body, length, m->buttons_at,
                                                  m->buttons < 3u ? m->buttons
                                                                  : 3u, false);
    int32_t wheel = m->wheel_bits != 0
                    ? usb_report_field(body, length, m->wheel_at,
                                       m->wheel_bits, m->wheel_signed)
                    : 0;

    motion(h, buttons,
           usb_report_field(body, length, m->x_at, m->x_bits, m->x_signed),
           usb_report_field(body, length, m->y_at, m->y_bits, m->y_signed),
           wheel, in);
}

static void described(struct bthid *h, const uint8_t *report, unsigned length,
                      struct bthid_input *in)
{
    const struct bthid_layout *l = &h->layout;
    unsigned id = report[0];

    if (l->keyboard.ok && l->keyboard.id == 0 && length == BTHID_KEY_REPORT) {
        keys(h, report, in);
    } else if (l->keyboard.ok && l->keyboard.id == id
               && length == 1u + BTHID_KEY_REPORT) {
        keys(h, report + 1, in);
    } else if (l->mouse.ok && l->mouse.id == 0) {
        described_motion(h, report, length, in);
    } else if (l->mouse.ok && l->mouse.id == id) {
        described_motion(h, report + 1, length - 1u, in);
    } else if (l->media.ok) {
        in->key_count += usb_decode_media_changes(&l->media, report, length,
                                                  &h->media_held,
                                                  in->keys + in->key_count,
                                                  BTHID_CHANGES_MAX
                                                  - in->key_count);
    } else {
        h->refused++;
        return;
    }
    h->reports++;
}

/* Boot protocol: a keyboard's eight bytes under ID 1, a mouse's buttons,
 * X and Y under ID 2, and the wheel in a fourth byte where it sends one. */
static void boot(struct bthid *h, const uint8_t *report, unsigned length,
                 struct bthid_input *in)
{
    if (report[0] == BTHID_BOOT_KEYBOARD && length == 1u + BTHID_KEY_REPORT) {
        keys(h, report + 1, in);
    } else if (report[0] == BTHID_BOOT_MOUSE
               && length >= 1u + BTHID_MOUSE_REPORT) {
        motion(h, report[1], (int8_t)report[2], (int8_t)report[3],
               length > 4u ? (int8_t)report[4] : 0, in);
    } else {
        h->refused++;
        return;
    }
    h->reports++;
}

void bthid_report(struct bthid *h, const uint8_t *report, unsigned length,
                  struct bthid_input *in)
{
    if (length == 0) {
        h->refused++;
    } else if (h->layout.report) {
        described(h, report, length, in);
    } else {
        boot(h, report, length, in);
    }
}

void bthid_interrupt(struct bthid *h, const uint8_t *data, unsigned length,
                     struct bthid_input *in)
{
    if (!h->on || length < 2u
        || data[0] != (BTHID_DATA << 4 | BTHID_DATA_INPUT)) {
        h->refused++;
        return;
    }

    bthid_report(h, data + 1, length - 1u, in);
}

void bthid_release(struct bthid *h, struct bthid_input *in)
{
    static const uint8_t none[BTHID_KEY_REPORT] = { 0 };
    unsigned i;

    in->key_count += usb_decode_keys(none, BTHID_KEY_REPORT, h->was,
                                     BTHID_KEY_REPORT, in->keys + in->key_count,
                                     BTHID_CHANGES_MAX - in->key_count);
    memset(h->was, 0, sizeof h->was);

    for (i = 0; i < h->media_held.n && in->key_count < BTHID_CHANGES_MAX; i++) {
        in->keys[in->key_count].code = h->media_held.code[i];
        in->keys[in->key_count].down = 0;
        in->key_count++;
    }
    memset(&h->media_held, 0, sizeof h->media_held);

    if (h->buttons != 0) {
        h->buttons = 0;
        in->moved = true;
    }
}

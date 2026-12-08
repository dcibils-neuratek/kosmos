/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_BTHID_H
#define KOSMOS_DRIVERS_BLUETOOTH_BTHID_H

/*
 * **A Bluetooth keyboard's or mouse's reports** (`bluetooth.md` B5): the
 * HID profile's transactions on its two L2CAP channels, control and
 * interrupt, as the Bluetooth HID Profile 1.1 lays them out.
 *
 * Every transaction starts with one byte: its type in the high four bits
 * and a parameter in the low four (HID 1.1 7.3). This reads HANDSHAKE,
 * HID_CONTROL's Virtual Cable Unplug and DATA, and sends SET_PROTOCOL.
 *
 * **Report protocol where the device describes its reports**, through the
 * Report descriptor its SDP record carries (`sdp.h`): the keyboard's keys,
 * its media keys and a mouse's movement are found in it by `usb_decode.c`,
 * as a USB device's are. Otherwise **boot protocol**: a keyboard's eight
 * bytes under report ID 1, a mouse's buttons and movement under ID 2
 * (HID 1.1 3.3.2).
 *
 * The keys come out as `usb_key_change`, which the stack hands to
 * `kosmos_key_push`, and a mouse's movement as a motion for
 * `kosmos_pointer_move`, as the USB drivers hand theirs.
 *
 * Pure, no system calls: `tools/test_bthid.c` holds it on the Mac.
 */

#include <stdbool.h>
#include <stdint.h>

#include "../usb/usb_decode.h"

/* Transaction types, the high nibble (HID 1.1 7.4). */
#define BTHID_HANDSHAKE        0x0u
#define BTHID_CONTROL          0x1u
#define BTHID_SET_PROTOCOL     0x7u
#define BTHID_DATA             0xAu

/* Parameters. */
#define BTHID_HANDSHAKE_OK     0x0u
#define BTHID_UNPLUG           0x5u      /* HID_CONTROL: virtual cable unplug */
#define BTHID_PROTOCOL_BOOT    0x0u      /* SET_PROTOCOL */
#define BTHID_PROTOCOL_REPORT  0x1u
#define BTHID_DATA_INPUT       0x1u

#define BTHID_BOOT_KEYBOARD    0x01u     /* boot protocol's report IDs */
#define BTHID_BOOT_MOUSE       0x02u
#define BTHID_KEY_REPORT       8u        /* a keyboard's report after the ID */
#define BTHID_MOUSE_REPORT     3u        /* the least a boot mouse sends */

/* The most key changes one report or one release can make: a keyboard's
 * fourteen and the media keys held. */
#define BTHID_CHANGES_MAX      (14u + 2u * USB_MEDIA_HELD)

/* What a report descriptor says, once read. */
struct bthid_layout {
    bool     report;            /* report protocol: something below is ok */
    struct usb_keyboard_report keyboard;
    struct usb_mouse_report    mouse;
    struct usb_media_report    media;
};

/* A report read: the keys that changed, and how the mouse moved. */
struct bthid_input {
    struct usb_key_change keys[BTHID_CHANGES_MAX];
    unsigned key_count;
    bool     moved;
    int32_t  dx, dy, wheel;
};

struct bthid {
    uint16_t control;           /* our CID of each channel, 0 until open */
    uint16_t interrupt;
    bool     described;         /* the layout is known, or known absent */
    bool     asked;             /* SET_PROTOCOL sent */
    bool     on;                /* and answered with success */
    struct bthid_layout layout;
    uint8_t  was[BTHID_KEY_REPORT];   /* what was down: the last report read */
    struct usb_media_held media_held;
    uint32_t buttons;           /* the mouse's, as last reported */
    bool     keyboard;          /* a keyboard's report has been read */
    bool     mouse;             /* a mouse's report has been read */
    unsigned reports;           /* input reports read */
    unsigned refused;           /* transactions not understood */
};

/* What a transaction on the control channel was. */
enum {
    BTHID_NOTHING = 0,          /* nothing to act on */
    BTHID_ON,                   /* our SET_PROTOCOL answered: reports come */
    BTHID_REFUSED,              /* answered with an error */
    BTHID_UNPLUGGED,            /* the device is leaving: disconnect */
};

void bthid_start(struct bthid *h);

/* The device's Report descriptor, from its SDP record, or none (`length`
 * 0): report protocol when it describes a keyboard, media keys or a mouse,
 * boot protocol otherwise. */
void bthid_describe(struct bthid *h, const uint8_t *descriptor,
                    unsigned length);

/* The same layout read without a link: for LE, whose reports arrive by GATT
 * (`le.h`). */
void bthid_layout_read(struct bthid_layout *layout, const uint8_t *descriptor,
                       unsigned length);

/* Both channels open, the layout known, and no protocol asked for yet: the
 * SET_PROTOCOL byte to send on the control channel into `*out`, and true. */
bool bthid_ready(struct bthid *h, uint8_t *out);

/* A transaction from the control channel: BTHID_NOTHING and the rest. */
int bthid_control(struct bthid *h, const uint8_t *data, unsigned length);

/* A transaction from the interrupt channel, read into `in`: the keys that
 * changed and the motion. Anything but an input report of the protocol
 * that is on gives nothing. */
void bthid_interrupt(struct bthid *h, const uint8_t *data, unsigned length,
                     struct bthid_input *in);

/* One input report, its report ID first where the layout uses them, read
 * against `h->layout` (report protocol) or as a boot report. */
void bthid_report(struct bthid *h, const uint8_t *report, unsigned length,
                  struct bthid_input *in);

/* The link gone: every key still down let go and the buttons released,
 * into `in`. */
void bthid_release(struct bthid *h, struct bthid_input *in);

#endif

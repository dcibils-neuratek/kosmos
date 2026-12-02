/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_BTHID_H
#define KOSMOS_DRIVERS_BLUETOOTH_BTHID_H

/*
 * **A Bluetooth keyboard's reports** (`bluetooth.md` B5): the HID
 * profile's transactions on its two L2CAP channels, control and interrupt,
 * as the Bluetooth HID Profile 1.1 lays them out.
 *
 * Every transaction starts with one byte: its type in the high four bits
 * and a parameter in the low four (HID 1.1 7.3). Of them this reads
 * HANDSHAKE, the answer to a request; HID_CONTROL's Virtual Cable Unplug,
 * a device saying it is leaving for good; and DATA, a report - and it
 * sends one, SET_PROTOCOL, to put the keyboard in **boot protocol**.
 *
 * **Boot protocol first**, as `bluetooth.md` plans: a boot keyboard's
 * input report is a USB boot keyboard's eight bytes, behind a DATA Input
 * header and the boot keyboard's report ID, 1 (HID 1.1 7.4.5) - so
 * `usb_decode_keys` reads it, the comparison USB's keyboard is read with,
 * and the keys that changed are the same `struct usb_key_change` the USB
 * driver hands to `kosmos_key_push`. Report mode, with its descriptor
 * read through SDP, is for the K380's media keys after.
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
#define BTHID_DATA_INPUT       0x1u

#define BTHID_BOOT_KEYBOARD    0x01u     /* a boot keyboard's report ID */
#define BTHID_KEY_REPORT       8u        /* its report after the ID */

/* The most changes one report can make: eight modifiers and six keys. */
#define BTHID_CHANGES_MAX      14u

struct bthid {
    uint16_t control;           /* our CID of each channel, 0 until open */
    uint16_t interrupt;
    bool     asked;             /* SET_PROTOCOL boot sent */
    bool     boot;              /* and answered with success */
    uint8_t  was[BTHID_KEY_REPORT];   /* what was down: the last report read */
    unsigned reports;           /* input reports read */
    unsigned refused;           /* transactions not understood */
};

/* What a transaction on the control channel was. */
enum {
    BTHID_NOTHING = 0,          /* nothing to act on */
    BTHID_BOOT_ON,              /* our SET_PROTOCOL answered: reports come */
    BTHID_REFUSED,              /* answered with an error */
    BTHID_UNPLUGGED,            /* the device is leaving: disconnect */
};

void bthid_start(struct bthid *h);

/* Both channels open and boot protocol not yet asked for: the byte to send
 * on the control channel into `*out`, and true. */
bool bthid_ready(struct bthid *h, uint8_t *out);

/* A transaction from the control channel: BTHID_NOTHING and the rest. */
int bthid_control(struct bthid *h, const uint8_t *data, unsigned length);

/* A transaction from the interrupt channel: the keys that changed into
 * `out`, at most `max`; how many. Anything but a boot keyboard's input
 * report, while in boot protocol, gives none. */
unsigned bthid_interrupt(struct bthid *h, const uint8_t *data, unsigned length,
                         struct usb_key_change *out, unsigned max);

/* The link gone: every key still down let go, into `out`; how many. */
unsigned bthid_release(struct bthid *h, struct usb_key_change *out,
                       unsigned max);

#endif

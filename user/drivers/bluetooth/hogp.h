/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_HOGP_H
#define KOSMOS_DRIVERS_BLUETOOTH_HOGP_H

/*
 * **HID over GATT, as a client** (`bluetooth.md` B6): what a host needs of
 * an LE keyboard or mouse - its HID service found, its Report Map read and
 * its input reports' notifications turned on - in ATT on L2CAP channel 4.
 *
 * ATT and GATT are the Core specification's, Volume 3 Parts F and G; the
 * service, its characteristics and descriptors are the HID over GATT
 * Profile 1.0's and the Assigned Numbers'. In order:
 *
 * 1. Find By Type Value for the primary service 1812h (G 4.4.2).
 * 2. Read By Type for its characteristic declarations (G 4.6.1): the
 *    Report Map, 2A4Bh, and every Report, 2A4Dh.
 * 3. For each Report, Find Information over its descriptors (G 4.7.1):
 *    its Report Reference, 2908h, and its Client Characteristic
 *    Configuration, 2902h; then the Report Reference read, which says the
 *    report's ID and whether it is an input.
 * 4. The Report Map read, in pieces past the first by Read Blob (G 4.8.3).
 * 5. Notifications on, written to each input report's 2902h (G 4.12.3).
 *
 * The ATT MTU stays 23, the default (F 3.2.8): a keyboard's and a mouse's
 * reports fit it.
 *
 * Pure: `tools/test_btle.c` walks it against `btsim`'s LE device.
 */

#include <stdbool.h>
#include <stdint.h>

#define ATT_CID                 0x0004u
#define ATT_MTU                 23u

/* Opcodes (F 3.4). */
#define ATT_ERROR               0x01u
#define ATT_MTU_REQUEST         0x02u
#define ATT_MTU_RESPONSE        0x03u
#define ATT_FIND_INFO_REQUEST   0x04u
#define ATT_FIND_INFO_RESPONSE  0x05u
#define ATT_FIND_VALUE_REQUEST  0x06u
#define ATT_FIND_VALUE_RESPONSE 0x07u
#define ATT_BY_TYPE_REQUEST     0x08u
#define ATT_BY_TYPE_RESPONSE    0x09u
#define ATT_READ_REQUEST        0x0Au
#define ATT_READ_RESPONSE       0x0Bu
#define ATT_BLOB_REQUEST        0x0Cu
#define ATT_BLOB_RESPONSE       0x0Du
#define ATT_GROUP_REQUEST       0x10u
#define ATT_WRITE_REQUEST       0x12u
#define ATT_WRITE_RESPONSE      0x13u
#define ATT_NOTIFICATION        0x1Bu
#define ATT_INDICATION          0x1Du
#define ATT_CONFIRMATION        0x1Eu
#define ATT_COMMAND_FLAG        0x40u   /* a command: never answered */

/* Error codes (F 3.4.1.1). */
#define ATT_ERROR_OFFSET        0x07u
#define ATT_ERROR_NOT_LONG      0x0Bu
#define ATT_ERROR_NOT_SUPPORTED 0x06u
#define ATT_ERROR_NOT_FOUND     0x0Au

/* UUIDs (Assigned Numbers). */
#define GATT_PRIMARY_SERVICE    0x2800u
#define GATT_CHARACTERISTIC     0x2803u
#define GATT_CCCD               0x2902u
#define GATT_REPORT_REFERENCE   0x2908u
#define GATT_HID_SERVICE        0x1812u
#define GATT_REPORT_MAP         0x2A4Bu
#define GATT_REPORT             0x2A4Du

#define GATT_NOTIFY             0x10u   /* a characteristic's property */
#define HOGP_INPUT              1u      /* a Report Reference's type */

#define HOGP_REPORTS            8u
#define HOGP_MAP_MAX            512u    /* the Report Map's longest */

enum hogp_phase {
    HOGP_SERVICE = 0,
    HOGP_CHARACTERISTICS,
    HOGP_DESCRIPTORS,
    HOGP_REFERENCE,
    HOGP_MAP,
    HOGP_NOTIFY,
    HOGP_ON,                    /* every input report notifies */
    HOGP_FAILED,                /* `error`, or 0 when it was not HID */
};

struct hogp_report {
    uint16_t value;             /* its value's handle */
    uint16_t end;               /* the last handle its descriptors may have */
    uint16_t reference, cccd;   /* its descriptors' handles, 0 when none */
    uint8_t  properties;
    uint8_t  id;                /* 0 when the device numbers none */
    uint8_t  type;              /* HOGP_INPUT, output 2, feature 3 */
};

struct hogp {
    uint8_t  phase;             /* enum hogp_phase */
    uint8_t  error;
    uint16_t start, end;        /* the HID service's handles */
    uint16_t next;              /* where the search goes on */
    uint16_t map_handle;
    unsigned at;                /* the report being asked about */
    unsigned reports;
    struct hogp_report report[HOGP_REPORTS];
    uint8_t  map[HOGP_MAP_MAX];
    unsigned map_length;
};

enum {
    HOGP_NOTHING = 0,
    HOGP_MAPPED,                /* `map` read whole: lay the reports out */
    HOGP_READY,                 /* notifications on */
    HOGP_GAVE_UP,               /* HOGP_FAILED */
};

/* Begun: the first request into `out`, its length. */
unsigned hogp_start(struct hogp *h, uint8_t out[ATT_MTU]);

/* One response from the device: the next request into `out` and its
 * length in `*n` (0 for none), and what happened. */
int hogp_take(struct hogp *h, const uint8_t *pdu, unsigned length,
              uint8_t out[ATT_MTU], unsigned *n);

/* After HOGP_MAPPED, once the reports are laid out: notifications turned
 * on, the first write into `out` and its length. 0, and HOGP_FAILED, when
 * no input report can notify. */
unsigned hogp_notify(struct hogp *h, uint8_t out[ATT_MTU]);

/* A notification's input report, its report ID put first where the device
 * numbers them, into `out`: its length, or 0 when it is not one. */
unsigned hogp_input(const struct hogp *h, const uint8_t *pdu, unsigned length,
                    uint8_t out[ATT_MTU]);

/* Our answer to a request the device made of us, which has no attributes:
 * its length in `out`, or 0 for a PDU that wants none. */
unsigned att_refuse(const uint8_t *pdu, unsigned length, uint8_t out[ATT_MTU]);

#endif

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_SDP_H
#define KOSMOS_DRIVERS_BLUETOOTH_SDP_H

/*
 * **A HID device's Report descriptor, asked for by SDP** (`bluetooth.md`
 * B5). One Service Search Attribute Request for the HID service, 1124h,
 * and its HIDDescriptorList attribute, 0206h; the answer put back together
 * across continuations; the descriptor found in it.
 *
 * The section numbers are the Core specification's, Volume 3 Part B: 3 for
 * data elements, 4 for the PDUs. The attribute is the HID Profile 1.1's
 * (5.3.4.11). SDP is big-endian, unlike the rest of Bluetooth.
 *
 * Pure: `tools/test_bthid.c` holds it on the Mac.
 */

#include <stdbool.h>
#include <stdint.h>

#define SDP_PSM                 0x0001u

#define SDP_ERROR_RESPONSE      0x01u
#define SDP_SEARCH_ATTR_REQUEST 0x06u
#define SDP_SEARCH_ATTR_RESPONSE 0x07u

#define SDP_UUID_HID            0x1124u
#define SDP_HID_DESCRIPTORS     0x0206u
#define SDP_REPORT_DESCRIPTOR   0x22u     /* HID 1.1: the Report class type */

#define SDP_CONTINUATION_MAX    16u
#define SDP_ANSWER_MAX          768u      /* the attribute lists, all parts */
#define SDP_ASK_BYTES           512u      /* MaximumAttributeByteCount */
#define SDP_REQUEST_MAX         (5u + 12u + 1u + SDP_CONTINUATION_MAX)

struct sdp_query {
    uint16_t transaction;
    uint8_t  continuation[SDP_CONTINUATION_MAX];
    uint8_t  continuation_length;
    uint8_t  answer[SDP_ANSWER_MAX];
    unsigned have;
};

enum {
    SDP_MORE = 0,               /* send `sdp_request` again */
    SDP_DONE,                   /* `answer[0 .. have)` is whole */
    SDP_FAILED,                 /* an error, or an answer not understood */
};

void sdp_start(struct sdp_query *q);

/* The request, with the continuation the last answer gave: its bytes. */
unsigned sdp_request(struct sdp_query *q, uint8_t out[SDP_REQUEST_MAX]);

/* One PDU from the device. */
int sdp_answer(struct sdp_query *q, const uint8_t *pdu, unsigned length);

/* The Report descriptor in a whole answer: true, and where it lies. */
bool sdp_report_descriptor(const struct sdp_query *q, const uint8_t **out,
                           unsigned *length);

#endif

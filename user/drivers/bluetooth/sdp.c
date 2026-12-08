/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A HID device's Report descriptor by SDP. `sdp.h` says what; the section
 * numbers are the Core specification's, Volume 3 Part B.
 */

#include "sdp.h"

#include <string.h>

/* Data element types (3.2). */
#define DE_UINT     1u
#define DE_TEXT     4u
#define DE_SEQUENCE 6u

static void put_be16(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)(v >> 8);
    p[1] = (uint8_t)v;
}

static uint16_t get_be16(const uint8_t *p)
{
    return (uint16_t)(p[0] << 8 | p[1]);
}

void sdp_start(struct sdp_query *q)
{
    uint16_t transaction = q->transaction;

    memset(q, 0, sizeof *q);
    q->transaction = transaction;
}

unsigned sdp_request(struct sdp_query *q, uint8_t out[SDP_REQUEST_MAX])
{
    static const uint8_t body[12] = {
        0x35, 0x03, 0x19, SDP_UUID_HID >> 8, SDP_UUID_HID & 0xFF,
        SDP_ASK_BYTES >> 8, SDP_ASK_BYTES & 0xFF,
        0x35, 0x03, 0x09, SDP_HID_DESCRIPTORS >> 8, SDP_HID_DESCRIPTORS & 0xFF,
    };
    unsigned n = 5;

    q->transaction++;
    out[0] = SDP_SEARCH_ATTR_REQUEST;
    put_be16(out + 1, q->transaction);
    memcpy(out + n, body, sizeof body);
    n += sizeof body;
    out[n++] = q->continuation_length;
    memcpy(out + n, q->continuation, q->continuation_length);
    n += q->continuation_length;
    put_be16(out + 3, (uint16_t)(n - 5u));
    return n;
}

int sdp_answer(struct sdp_query *q, const uint8_t *pdu, unsigned length)
{
    unsigned count, cont;

    if (length < 5u || get_be16(pdu + 1) != q->transaction
        || get_be16(pdu + 3) != length - 5u
        || pdu[0] != SDP_SEARCH_ATTR_RESPONSE || length < 8u) {
        return SDP_FAILED;
    }

    count = get_be16(pdu + 5);
    if (7u + count + 1u > length) {
        return SDP_FAILED;
    }
    cont = pdu[7 + count];
    if (cont > SDP_CONTINUATION_MAX || 8u + count + cont != length
        || q->have + count > SDP_ANSWER_MAX) {
        return SDP_FAILED;
    }

    memcpy(q->answer + q->have, pdu + 7, count);
    q->have += count;
    memcpy(q->continuation, pdu + 8 + count, cont);
    q->continuation_length = (uint8_t)cont;
    return cont != 0 ? SDP_MORE : SDP_DONE;
}

/* A data element's header at `p`: its type, where its data starts and
 * how long it is. False when it runs past `end`. */
static bool element(const uint8_t *p, const uint8_t *end, unsigned *type,
                    const uint8_t **data, unsigned *length)
{
    static const unsigned fixed[5] = { 1, 2, 4, 8, 16 };
    unsigned index, extra;

    if (p >= end) {
        return false;
    }
    *type = p[0] >> 3;
    index = p[0] & 7u;

    if (*type == 0) {
        *data = p + 1;
        *length = 0;
        return true;
    }
    if (index < 5u) {
        extra = 0;
        *length = fixed[index];
    } else {
        extra = index == 5u ? 1u : index == 6u ? 2u : 4u;
        if ((unsigned)(end - p) < 1u + extra) {
            return false;
        }
        *length = index == 5u ? p[1]
                : index == 6u ? get_be16(p + 1)
                : (unsigned)p[1] << 24 | (unsigned)p[2] << 16
                  | (unsigned)p[3] << 8 | p[4];
    }
    *data = p + 1 + extra;
    return *length <= (unsigned)(end - *data);
}

/* In one HIDDescriptorList, the first descriptor of Report type. */
static bool report_in(const uint8_t *p, const uint8_t *end,
                      const uint8_t **out, unsigned *length)
{
    unsigned type, n;
    const uint8_t *d;

    while (element(p, end, &type, &d, &n)) {
        const uint8_t *q = d, *qe = d + n, *kd, *sd;
        unsigned kt, kn, st, sn;

        if (type == DE_SEQUENCE && element(q, qe, &kt, &kd, &kn)
            && kt == DE_UINT && kn == 1u && kd[0] == SDP_REPORT_DESCRIPTOR
            && element(kd + kn, qe, &st, &sd, &sn) && st == DE_TEXT) {
            *out = sd;
            *length = sn;
            return true;
        }
        p = d + n;
    }
    return false;
}

bool sdp_report_descriptor(const struct sdp_query *q, const uint8_t **out,
                           unsigned *length)
{
    const uint8_t *end = q->answer + q->have, *lists, *record;
    unsigned type, n, rn;

    /* A sequence of records, each a sequence of ID and value pairs. */
    if (!element(q->answer, end, &type, &lists, &n) || type != DE_SEQUENCE) {
        return false;
    }
    end = lists + n;

    while (element(lists, end, &type, &record, &rn)) {
        const uint8_t *p = record, *re = record + rn;

        while (type == DE_SEQUENCE && p < re) {
            unsigned it, vt, in, vn;
            const uint8_t *id, *value;

            if (!element(p, re, &it, &id, &in)
                || !element(id + in, re, &vt, &value, &vn)) {
                break;
            }
            if (it == DE_UINT && in == 2u
                && get_be16(id) == SDP_HID_DESCRIPTORS && vt == DE_SEQUENCE
                && report_in(value, value + vn, out, length)) {
                return true;
            }
            p = value + vn;
        }
        lists = record + rn;
    }
    return false;
}

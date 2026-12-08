/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * HID over GATT, as a client. `hogp.h` says what; the section numbers are
 * the Core specification's, Volume 3.
 */

#include "hogp.h"

#include <string.h>

#include "../../include/bytes.h"

static unsigned ask_range(uint8_t opcode, uint16_t start, uint16_t end,
                          uint16_t type, uint8_t out[ATT_MTU])
{
    out[0] = opcode;
    put_le16(out + 1, start);
    put_le16(out + 3, end);
    if (opcode == ATT_FIND_INFO_REQUEST) {
        return 5;
    }
    put_le16(out + 5, type);
    return 7;
}

static unsigned ask_read(uint16_t handle, uint16_t offset, uint8_t out[ATT_MTU])
{
    out[0] = offset == 0 ? ATT_READ_REQUEST : ATT_BLOB_REQUEST;
    put_le16(out + 1, handle);
    if (offset == 0) {
        return 3;
    }
    put_le16(out + 3, offset);
    return 5;
}

unsigned hogp_start(struct hogp *h, uint8_t out[ATT_MTU])
{
    memset(h, 0, sizeof *h);
    out[0] = ATT_FIND_VALUE_REQUEST;
    put_le16(out + 1, 0x0001);
    put_le16(out + 3, 0xFFFF);
    put_le16(out + 5, GATT_PRIMARY_SERVICE);
    put_le16(out + 7, GATT_HID_SERVICE);
    return 9;
}

/* The next report that needs asking about, from `h->at`, and the request:
 * descriptors, then the reference read. Then the Report Map. */
static unsigned next_question(struct hogp *h, uint8_t out[ATT_MTU])
{
    for (; h->at < h->reports; h->at++) {
        struct hogp_report *r = &h->report[h->at];

        if (h->phase == HOGP_DESCRIPTORS && r->value < r->end) {
            h->next = (uint16_t)(r->value + 1u);
            return ask_range(ATT_FIND_INFO_REQUEST, h->next, r->end, 0, out);
        }
        if (r->reference != 0) {
            h->phase = HOGP_REFERENCE;
            return ask_read(r->reference, 0, out);
        }
        h->phase = HOGP_DESCRIPTORS;
    }

    h->phase = HOGP_MAP;
    return ask_read(h->map_handle, 0, out);
}

/* The next input report whose notifications are off, written on. */
static unsigned next_notify(struct hogp *h, uint8_t out[ATT_MTU])
{
    for (; h->at < h->reports; h->at++) {
        const struct hogp_report *r = &h->report[h->at];

        if (r->type == HOGP_INPUT && r->cccd != 0
            && (r->properties & GATT_NOTIFY) != 0) {
            out[0] = ATT_WRITE_REQUEST;
            put_le16(out + 1, r->cccd);
            put_le16(out + 3, 0x0001);
            h->at++;
            return 5;
        }
    }
    return 0;
}

static int gave_up(struct hogp *h, uint8_t error)
{
    h->phase = HOGP_FAILED;
    h->error = error;
    return HOGP_GAVE_UP;
}

/* Read By Type's characteristic declarations: handle, properties, value
 * handle, UUID (G 3.3.1). Only 16-bit UUIDs name what is looked for. */
static void characteristics(struct hogp *h, const uint8_t *p, unsigned length)
{
    unsigned each = p[1], at;

    for (at = 2; each >= 7u && at + each <= length; at += each) {
        uint16_t declaration = get_le16(p + at);
        uint16_t value = get_le16(p + at + 3);
        uint16_t uuid = each == 7u ? get_le16(p + at + 5) : 0;

        if (h->reports > 0 && h->report[h->reports - 1].end == 0) {
            h->report[h->reports - 1].end = (uint16_t)(declaration - 1u);
        }
        if (uuid == GATT_REPORT_MAP) {
            h->map_handle = value;
        } else if (uuid == GATT_REPORT && h->reports < HOGP_REPORTS) {
            struct hogp_report *r = &h->report[h->reports++];

            memset(r, 0, sizeof *r);
            r->value = value;
            r->properties = p[at + 2];
        }
        h->next = (uint16_t)(declaration + 1u);
    }
}

/* Find Information's handles and 16-bit UUIDs (F 3.4.3.2). */
static void descriptors(struct hogp *h, const uint8_t *p, unsigned length)
{
    struct hogp_report *r = &h->report[h->at];
    unsigned at;

    if (p[1] != 1u) {
        h->next = (uint16_t)(r->end + 1u);  /* 128-bit: none of ours */
        return;
    }
    for (at = 2; at + 4u <= length; at += 4) {
        uint16_t handle = get_le16(p + at), uuid = get_le16(p + at + 2);

        if (uuid == GATT_REPORT_REFERENCE) {
            r->reference = handle;
        } else if (uuid == GATT_CCCD) {
            r->cccd = handle;
        }
        h->next = (uint16_t)(handle + 1u);
    }
}

/* Every characteristic found: each report's descriptors asked for next,
 * or nothing to do when there is no Report Map or no report. */
static int described(struct hogp *h, uint8_t out[ATT_MTU], unsigned *n)
{
    if (h->map_handle == 0 || h->reports == 0) {
        return gave_up(h, 0);
    }
    if (h->report[h->reports - 1].end == 0) {
        h->report[h->reports - 1].end = h->end;
    }
    h->at = 0;
    h->phase = HOGP_DESCRIPTORS;
    *n = next_question(h, out);
    return HOGP_NOTHING;
}

/* An Error Response to the request in progress. Not Found ends a search,
 * and Not Long or Invalid Offset the Report Map. Anything else ends the
 * whole. */
static int error(struct hogp *h, const uint8_t *p, unsigned length,
                 uint8_t out[ATT_MTU], unsigned *n)
{
    uint8_t code = length >= 5u ? p[4] : 0;

    if (code == ATT_ERROR_NOT_FOUND && h->phase == HOGP_SERVICE) {
        return gave_up(h, 0);
    }
    if (code == ATT_ERROR_NOT_FOUND && h->phase == HOGP_CHARACTERISTICS) {
        return described(h, out, n);
    }
    if (code == ATT_ERROR_NOT_FOUND && h->phase == HOGP_DESCRIPTORS) {
        h->phase = HOGP_REFERENCE;
        *n = next_question(h, out);
        return HOGP_NOTHING;
    }
    if ((code == ATT_ERROR_NOT_LONG || code == ATT_ERROR_OFFSET)
        && h->phase == HOGP_MAP && h->map_length > 0) {
        return HOGP_MAPPED;
    }
    return gave_up(h, code);
}

int hogp_take(struct hogp *h, const uint8_t *p, unsigned length,
              uint8_t out[ATT_MTU], unsigned *n)
{
    *n = 0;
    if (length == 0 || h->phase >= HOGP_ON) {
        return HOGP_NOTHING;
    }
    if (p[0] == ATT_ERROR) {
        return error(h, p, length, out, n);
    }

    switch (h->phase) {
    case HOGP_SERVICE:
        if (p[0] != ATT_FIND_VALUE_RESPONSE || length < 5u) {
            break;
        }
        h->start = get_le16(p + 1);
        h->end = get_le16(p + 3);
        h->phase = HOGP_CHARACTERISTICS;
        *n = ask_range(ATT_BY_TYPE_REQUEST, h->start, h->end,
                       GATT_CHARACTERISTIC, out);
        return HOGP_NOTHING;

    case HOGP_CHARACTERISTICS:
        if (p[0] != ATT_BY_TYPE_RESPONSE || length < 2u) {
            break;
        }
        characteristics(h, p, length);
        if (h->next > h->end || h->next == 0) {
            return described(h, out, n);
        }
        *n = ask_range(ATT_BY_TYPE_REQUEST, h->next, h->end,
                       GATT_CHARACTERISTIC, out);
        return HOGP_NOTHING;

    case HOGP_DESCRIPTORS:
        if (p[0] != ATT_FIND_INFO_RESPONSE || length < 2u) {
            break;
        }
        descriptors(h, p, length);
        if (h->next <= h->report[h->at].end && h->next != 0) {
            *n = ask_range(ATT_FIND_INFO_REQUEST, h->next,
                           h->report[h->at].end, 0, out);
            return HOGP_NOTHING;
        }
        h->phase = HOGP_REFERENCE;
        *n = next_question(h, out);
        return HOGP_NOTHING;

    case HOGP_REFERENCE:
        if (p[0] != ATT_READ_RESPONSE || length < 3u) {
            break;
        }
        h->report[h->at].id = p[1];
        h->report[h->at].type = p[2];
        h->at++;
        h->phase = HOGP_DESCRIPTORS;
        *n = next_question(h, out);
        return HOGP_NOTHING;

    case HOGP_MAP:
        if ((p[0] != ATT_READ_RESPONSE && p[0] != ATT_BLOB_RESPONSE)
            || h->map_length + length - 1u > HOGP_MAP_MAX) {
            break;
        }
        memcpy(h->map + h->map_length, p + 1, length - 1u);
        h->map_length += length - 1u;
        if (length < ATT_MTU) {
            return HOGP_MAPPED;
        }
        *n = ask_read(h->map_handle, (uint16_t)h->map_length, out);
        return HOGP_NOTHING;

    case HOGP_NOTIFY:
        if (p[0] != ATT_WRITE_RESPONSE) {
            break;
        }
        *n = next_notify(h, out);
        if (*n == 0) {
            h->phase = HOGP_ON;
            return HOGP_READY;
        }
        return HOGP_NOTHING;

    default:
        break;
    }
    return gave_up(h, ATT_ERROR_NOT_SUPPORTED);
}

unsigned hogp_notify(struct hogp *h, uint8_t out[ATT_MTU])
{
    unsigned n;

    h->phase = HOGP_NOTIFY;
    h->at = 0;
    n = next_notify(h, out);
    if (n == 0) {
        h->phase = HOGP_FAILED;
    }
    return n;
}

unsigned hogp_input(const struct hogp *h, const uint8_t *pdu, unsigned length,
                    uint8_t out[ATT_MTU])
{
    unsigned i, at = 0;

    if (h->phase != HOGP_ON || length < 3u || pdu[0] != ATT_NOTIFICATION) {
        return 0;
    }
    for (i = 0; i < h->reports; i++) {
        const struct hogp_report *r = &h->report[i];

        if (r->value == get_le16(pdu + 1) && r->type == HOGP_INPUT) {
            if (r->id != 0) {
                out[at++] = r->id;
            }
            if (at + length - 3u > ATT_MTU) {
                return 0;
            }
            memcpy(out + at, pdu + 3, length - 3u);
            return at + length - 3u;
        }
    }
    return 0;
}

unsigned att_refuse(const uint8_t *pdu, unsigned length, uint8_t out[ATT_MTU])
{
    uint8_t op = length > 0 ? pdu[0] : 0;

    if (op == ATT_MTU_REQUEST && length == 3u) {
        out[0] = ATT_MTU_RESPONSE;
        put_le16(out + 1, ATT_MTU);
        return 3;
    }
    if (op == ATT_INDICATION) {
        out[0] = ATT_CONFIRMATION;
        return 1;
    }
    /* Responses, notifications and commands are not answered. */
    if (length == 0 || (op & ATT_COMMAND_FLAG) != 0 || (op & 1u) != 0
        || op == ATT_CONFIRMATION) {
        return 0;
    }

    out[0] = ATT_ERROR;
    out[1] = op;
    put_le16(out + 2, length >= 3u ? get_le16(pdu + 1) : 0);
    out[4] = op == ATT_FIND_INFO_REQUEST || op == ATT_FIND_VALUE_REQUEST
             || op == ATT_BY_TYPE_REQUEST || op == ATT_GROUP_REQUEST
             ? ATT_ERROR_NOT_FOUND : ATT_ERROR_NOT_SUPPORTED;
    return 5;
}

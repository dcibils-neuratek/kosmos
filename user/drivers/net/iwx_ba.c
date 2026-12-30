/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#include "iwx_ba.h"

#include <string.h>

#define ACTION              0xd0u   /* a management frame, subtype 13 */
#define CATEGORY_BLOCK_ACK  3u
#define ADDBA_REQUEST       0u
#define ADDBA_RESPONSE      1u
#define DELBA               2u
#define BODY                24u
#define POLICY_IMMEDIATE    (1u << 1)
#define STATUS_DECLINED     37u     /* 9.4.1.9 */
#define DELBA_INITIATOR     (1u << 11)

#define RX_DUPLICATE        (1u << 22)  /* IWX_RX_MPDU_RES_STATUS_DUPLICATE */

/* The reorder word (struct iwx_rx_mpdu_desc): the first number still
 * missing, this frame's own, and whether it is older than the window. */
#define NEXT(m)             ((uint16_t)((m)->reorder & 0xfffu))
#define NUMBER(m)           ((uint16_t)((m)->reorder >> 12 & 0xfffu))
#define TOO_OLD(m)          (((m)->reorder >> 31) != 0)

static uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }

static void put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }

/* Sequence numbers have twelve bits and go round. */
static bool before(uint16_t a, uint16_t b) { return ((a - b) & 0x800u) != 0; }

static bool block_ack(const uint8_t *frame, unsigned length, unsigned body, uint8_t what)
{
    return length >= BODY + body && frame[0] == ACTION &&
           frame[BODY] == CATEGORY_BLOCK_ACK && frame[BODY + 1] == what;
}

bool iwx_ba_request_read(const uint8_t *frame, unsigned length, struct iwx_ba_request *out)
{
    uint16_t parameters;

    if (!block_ack(frame, length, 9u, ADDBA_REQUEST)) return false;
    parameters = le16(frame + BODY + 3);
    out->dialog = frame[BODY + 2];
    out->tid = (uint8_t)(parameters >> 2 & 0xfu);
    out->window = (uint16_t)(parameters >> 6);
    out->first = (uint16_t)(le16(frame + BODY + 7) >> 4);
    if (out->window == 0 || out->window > IWX_BA_WINDOW) out->window = IWX_BA_WINDOW;
    return out->tid < IWX_BA_TIDS && (parameters & POLICY_IMMEDIATE);
}

bool iwx_ba_ended(const uint8_t *frame, unsigned length, uint8_t *tid)
{
    uint16_t parameters;

    if (!block_ack(frame, length, 6u, DELBA)) return false;
    parameters = le16(frame + BODY + 2);
    *tid = (uint8_t)(parameters >> 12);
    return (parameters & DELBA_INITIATOR) != 0 && *tid < IWX_BA_TIDS;
}

void iwx_ba_answer(const struct iwx_ba_request *r, bool agreed, const uint8_t mac[6],
                   const uint8_t bssid[6], uint16_t sequence, uint8_t out[IWX_BA_ANSWER_BYTES])
{
    memset(out, 0, IWX_BA_ANSWER_BYTES);
    out[0] = ACTION;
    memcpy(out + 4, bssid, 6);
    memcpy(out + 10, mac, 6);
    memcpy(out + 16, bssid, 6);
    put16(out + 22, (uint16_t)(sequence << 4));
    out[BODY] = CATEGORY_BLOCK_ACK;
    out[BODY + 1] = ADDBA_RESPONSE;
    out[BODY + 2] = r->dialog;
    put16(out + BODY + 3, agreed ? 0u : STATUS_DECLINED);
    /* No A-MSDU inside a bundle, and no timeout. */
    put16(out + BODY + 5, (uint16_t)(POLICY_IMMEDIATE | r->tid << 2 | r->window << 6));
}

void iwx_ba_start(struct iwx_ba *b, uint8_t id, const struct iwx_ba_request *r,
                  uint8_t (*bytes)[IWX_BA_FRAME_MAX])
{
    memset(b, 0, sizeof(*b));
    b->on = true;
    b->id = id;
    b->tid = r->tid;
    b->window = r->window;
    b->head = r->first;
    b->bytes = bytes;
}

void iwx_ba_release(struct iwx_ba *b, uint16_t next, iwx_ba_give give)
{
    unsigned at;

    for (; b->held != 0 && before(b->head, next); b->head = (b->head + 1u) & 0xfffu) {
        at = b->head % IWX_BA_WINDOW;
        if (!b->slot[at].full) continue;
        b->slot[at].full = false;
        b->held--;
        give(&b->slot[at].m);
    }
    if (before(b->head, next)) b->head = next;
}

void iwx_ba_frame(struct iwx_ba *b, const struct iwx_mpdu *m, iwx_ba_give give)
{
    uint16_t number = NUMBER(m), next = NEXT(m);
    unsigned at = number % IWX_BA_WINDOW;

    if (!b->started) {
        /* Sent before the agreement: outside its count. */
        if (TOO_OLD(m)) {
            give(m);
            return;
        }
        b->started = true;
    }
    if ((m->status & RX_DUPLICATE) || TOO_OLD(m)) return;

    if (b->held == 0 && (before(number, next) || number == b->head)) {
        give(m);
        b->head = before(number, next) ? next : (uint16_t)((number + 1u) & 0xfffu);
        return;
    }
    if (m->length <= IWX_BA_FRAME_MAX && !b->slot[at].full && !before(number, b->head)) {
        memcpy(b->bytes[at], m->frame, m->length);
        b->slot[at].m = *m;
        b->slot[at].m.frame = b->bytes[at];
        b->slot[at].full = true;
        b->held++;
    }
    iwx_ba_release(b, next, give);
}

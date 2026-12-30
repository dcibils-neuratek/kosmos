/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_IWX_BA_H
#define KOSMOS_IWX_BA_H

/*
 * 802.11n's bundles, received: the agreement an access point asks for before
 * it sends several frames at once (ADDBA, 802.11 9.6.4), and the frames put
 * back in order when one inside a bundle had to be sent again.
 *
 * The chip takes the bundles apart and says, with every frame, up to which
 * sequence number nothing is missing. This holds the frames past that point.
 */

#include <stdbool.h>
#include <stdint.h>

#include "iwx_scan.h"

#define IWX_BA_WINDOW       64u     /* frames held at most, per agreement */
#define IWX_BA_FRAME_MAX    2048u
#define IWX_BA_TIDS         8u
#define IWX_BA_ANSWER_BYTES 33u
#define IWX_FRAME_RELEASE     0xc3u /* notifications: no more before a number */
#define IWX_BAR_FRAME_RELEASE 0xc2u

/* What the access point asked for. */
struct iwx_ba_request {
    uint8_t  dialog, tid;
    uint16_t window, first;     /* its first sequence number */
};

/* An ADDBA request read. False for any other frame, and for a delayed
 * agreement, which 802.11 has given up. */
bool iwx_ba_request_read(const uint8_t *frame, unsigned length, struct iwx_ba_request *out);

/* A DELBA from the side that sends the bundles. */
bool iwx_ba_ended(const uint8_t *frame, unsigned length, uint8_t *tid);

/* The answer to a request: agreed, or declined. IWX_BA_ANSWER_BYTES. */
void iwx_ba_answer(const struct iwx_ba_request *r, bool agreed, const uint8_t mac[6],
                   const uint8_t bssid[6], uint16_t sequence, uint8_t out[IWX_BA_ANSWER_BYTES]);

/* One agreement. The held frames' bytes are the caller's memory. */
struct iwx_ba {
    bool     on;
    bool     started;           /* a frame in the window has arrived */
    uint8_t  id, tid;           /* the firmware's number for it */
    uint16_t window, head;      /* the next sequence number to give out */
    unsigned held;
    struct {
        bool            full;
        struct iwx_mpdu m;
    } slot[IWX_BA_WINDOW];
    uint8_t (*bytes)[IWX_BA_FRAME_MAX];     /* IWX_BA_WINDOW of them */
};

void iwx_ba_start(struct iwx_ba *b, uint8_t id, const struct iwx_ba_request *r,
                  uint8_t (*bytes)[IWX_BA_FRAME_MAX]);

typedef void (*iwx_ba_give)(const struct iwx_mpdu *m);

/* A frame under this agreement: given at once, held, or dropped as repeated
 * or too old. Then every held frame that has nothing missing before it. */
void iwx_ba_frame(struct iwx_ba *b, const struct iwx_mpdu *m, iwx_ba_give give);

/* The held frames before `next` given, whatever is missing: the access point
 * has given up on what did not arrive. */
void iwx_ba_release(struct iwx_ba *b, uint16_t next, iwx_ba_give give);

#endif /* KOSMOS_IWX_BA_H */

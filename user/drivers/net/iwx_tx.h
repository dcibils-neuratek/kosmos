/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_IWX_TX_H
#define KOSMOS_DRIVERS_NET_IWX_TX_H

/*
 * Frames onto the AX201's transmit queue (`docs/wifi.md` W8f2), as
 * OpenBSD's `iwx_tx` puts them there: the TX command and the 802.11 header
 * in the slot's head, the body in a buffer of its own, a TFD pointing at
 * both, and the queue's byte count. The queue is the firmware's, added
 * for the station with SCD_QUEUE_CONFIG_CMD and answered here. No
 * registers, so `tools/test_iwxctl.c` holds every byte on the Mac and
 * `iwxsim.c` reads a frame back from its TFD as the chip does.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "iwx_ctl.h"

#define IWX_TX_CMD                     0x1cu
#define IWX_TXPATH_FLUSH               0x1eu
#define IWX_SCD_QUEUE_CONFIG_CMD       0x17u   /* data path group */

#define IWX_MGMT_QUEUE                 1u      /* the command queue's, plus one */
#define IWX_MGMT_TID                   15u
#define IWX_TX_SLOTS                   256u    /* IWX_TX_RING_COUNT */
#define IWX_TX_HEAD_MAX                64u     /* command, TX command, header, padding */
#define IWX_TX_BODY_MAX                2048u   /* a management frame, or a data one */
#define IWX_TX_COUNTS_BYTES            640u    /* struct iwx_agn_scd_bc_tbl */

/* SCD_QUEUE_CONFIG_CMD v3: the management queue added at `tfds`, its byte
 * counts at `counts`, or removed. */
void iwx_tx_queue_add(uint64_t tfds, uint64_t counts, struct iwx_cmd *out);
void iwx_tx_queue_remove(struct iwx_cmd *out);

/* The answer to an add: true for the management queue, its write index at 0. */
bool iwx_tx_queue_answer(const uint8_t *payload, uint32_t length);

/* TXPATH_FLUSH v2, every TID of station 0. */
void iwx_tx_flush(struct iwx_cmd *out);

/* Its answer: true when it names station 0. */
bool iwx_tx_flush_answer(const uint8_t *payload, uint32_t length);

/* The rate word for a frame the firmware is told how to send: the
 * network's lowest basic rate on antenna A, in rate_n_flags version 2. */
uint32_t iwx_tx_rate(const struct iwx_join_bss *bss);

/* Where an 802.11 frame's body starts, or 0 for one too short to say. */
unsigned iwx_tx_header_length(const uint8_t *frame, size_t length);

/*
 * The head of a frame of `length` bytes whose header is `header` long, put
 * on the management queue at slot `idx`: the command header, the TX
 * command and the 802.11 header padded to four bytes. `rate` 0 leaves the
 * rate to the firmware. A `protect`ed frame has its Protected bit set and
 * the firmware adds its CCMP header and MIC under the pairwise key; any
 * other is sent as it is. Returns the head's length.
 */
size_t iwx_tx_head(const uint8_t *frame, size_t length, unsigned header, uint32_t rate,
                   bool protect, uint8_t idx, uint8_t out[IWX_TX_HEAD_MAX]);

/* A TFD for a head at `head_bus` and a body at `body_bus`; no body
 * buffer when `body` is 0. */
void iwx_tx_tfd(uint64_t head_bus, size_t head, uint64_t body_bus, size_t body,
                uint8_t tfd[IWX_TFD_BYTES]);

/* The byte count entry for a frame of `length` bytes in a TFD of `tbs`
 * buffers: four-byte words, and the 64-byte chunks of the TFD to fetch. */
uint16_t iwx_tx_count(size_t length, unsigned tbs);

/* What TX_CMD's notification says about one frame. */
struct iwx_tx_done {
    uint8_t  status;            /* IWX_TX_STATUS_*, the low byte */
    bool     sent;              /* sent, or sent directly */
    uint8_t  again;             /* times it was sent again */
    uint32_t rate;              /* rate_n_flags of the first try */
    uint16_t air_us;            /* the time all its tries took */
    uint16_t next;              /* the slot after the last one done */
};

/* TX_CMD's notification for a frame on the management queue. */
int iwx_tx_done_read(const uint8_t *payload, uint32_t length, struct iwx_tx_done *out);

#endif

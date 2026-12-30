/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The transmit queue's commands and a frame's bytes, as OpenBSD's
 * `iwx_enable_txq`, `iwx_tx` and `iwx_rx_tx_cmd` write and read them for
 * a device before the AX210.
 */

#include <string.h>

#include "../../servers/wifi/ieee80211.h"
#include "iwx_tx.h"

#define SCD_QUEUE_ADD           0u
#define SCD_QUEUE_REMOVE        1u
#define QUEUE_CB_SIZE           5u      /* IWX_TFD_QUEUE_CB_SIZE(256): log2 less 3 */
#define QUEUE_CONFIG_BYTES      36u     /* struct iwx_scd_queue_cfg_cmd */
#define QUEUE_ANSWER_BYTES      8u      /* struct iwx_tx_queue_cfg_rsp */
#define FLUSH_BYTES             8u      /* struct iwx_tx_path_flush_cmd */
#define FLUSH_ANSWER_BYTES      132u    /* struct iwx_tx_path_flush_cmd_rsp */

#define CMD_SHORT_HEADER        4u      /* struct iwx_cmd_header */
#define TX_CMD_BYTES            20u     /* struct iwx_tx_cmd_gen2 */
#define TX_FLAGS_CMD_RATE       (1u << 0)
#define TX_FLAGS_ENCRYPT_DIS    (1u << 1)
#define OFFLOAD_MH_SIZE(x)      ((x) << 8)
#define OFFLOAD_MH_MASK         0x1fu
#define OFFLOAD_PAD             (1u << 13)

#define RATE_ANT_A              (1u << 14)
#define RATE_LEGACY_OFDM        (1u << 8)
#define TB_BYTES                10u     /* struct iwx_tfh_tb */

#define TX_RESP_BYTES           44u     /* struct iwx_tx_resp, one status */
#define TX_STATUS_SUCCESS       0x01u
#define TX_STATUS_DIRECT_DONE   0x02u

/* The 11b and 11a rate sets, whose indices the firmware takes. */
static const uint8_t cck[4] = { 2, 4, 11, 22 };
static const uint8_t ofdm[8] = { 12, 18, 24, 36, 48, 72, 96, 108 };

static uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }

static uint32_t le32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static void put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }

static void put32(uint8_t *p, uint32_t v)
{
    put16(p, (uint16_t)v);
    put16(p + 2, (uint16_t)(v >> 16));
}

static void put64(uint8_t *p, uint64_t v)
{
    put32(p, (uint32_t)v);
    put32(p + 4, (uint32_t)(v >> 32));
}

static uint8_t *command(struct iwx_cmd *out, uint8_t group, uint8_t code, uint16_t length)
{
    memset(out, 0, sizeof(*out));
    out->group = group;
    out->code = code;
    out->length = length;
    return out->payload;
}

void iwx_tx_queue_add(uint64_t tfds, uint64_t counts, struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_DATA_PATH_GROUP, IWX_SCD_QUEUE_CONFIG_CMD, QUEUE_CONFIG_BYTES);

    out->version = 3;
    put32(p, SCD_QUEUE_ADD);
    put32(p + 4, 1u);                   /* station 0 */
    p[8] = IWX_MGMT_TID;
    put32(p + 16, QUEUE_CB_SIZE);
    put64(p + 20, counts);
    put64(p + 28, tfds);
}

void iwx_tx_queue_remove(struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_DATA_PATH_GROUP, IWX_SCD_QUEUE_CONFIG_CMD, QUEUE_CONFIG_BYTES);

    out->version = 3;
    put32(p, SCD_QUEUE_REMOVE);
    put32(p + 4, 1u);
    put32(p + 8, IWX_MGMT_TID);
}

bool iwx_tx_queue_answer(const uint8_t *payload, uint32_t length)
{
    return length == QUEUE_ANSWER_BYTES && le16(payload) == IWX_MGMT_QUEUE &&
           le16(payload + 4) == 0;
}

void iwx_tx_flush(struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_LONG_GROUP, IWX_TXPATH_FLUSH, FLUSH_BYTES);

    put16(p + 4, 0xffffu);
}

bool iwx_tx_flush_answer(const uint8_t *payload, uint32_t length)
{
    return length == FLUSH_ANSWER_BYTES && le16(payload) == 0 && le16(payload + 2) <= 16u;
}

/* `ieee80211_min_basic_rate`: 1 Mb/s on 2.4 GHz and 6 on 5 when none is basic. */
static uint8_t lowest_basic(const struct iwx_join_bss *bss)
{
    uint8_t lowest = 0;
    unsigned i;

    for (i = 0; i < bss->rate_count; i++) {
        uint8_t rate = bss->rates[i] & 0x7fu;

        if ((bss->rates[i] & 0x80u) && (lowest == 0 || rate < lowest)) lowest = rate;
    }
    return lowest ? lowest : bss->channel > 14u ? 12u : 2u;
}

/* `iwx_tx_fill_cmd` for a frame at the lowest basic rate. */
uint32_t iwx_tx_rate(const struct iwx_join_bss *bss)
{
    uint8_t rate = lowest_basic(bss);
    uint32_t i;

    for (i = 0; i < sizeof(cck); i++) {
        if (cck[i] == rate) return RATE_ANT_A | i;
    }
    for (i = 0; i < sizeof(ofdm); i++) {
        if (ofdm[i] == rate) return RATE_ANT_A | RATE_LEGACY_OFDM | i;
    }
    return RATE_ANT_A;
}

unsigned iwx_tx_header_length(const uint8_t *frame, size_t length)
{
    struct ieee80211_hdr h;

    if (ieee80211_parse_header(frame, (unsigned)length, &h) != IEEE80211_OK ||
        h.type == IEEE80211_TYPE_CTRL) {
        return 0;
    }
    return h.length;
}

size_t iwx_tx_head(const uint8_t *frame, size_t length, unsigned header, uint32_t rate,
                   bool protect, uint8_t idx, uint8_t out[IWX_TX_HEAD_MAX])
{
    unsigned pad = (4u - (header & 3u)) & 3u;
    uint16_t offload = (uint16_t)OFFLOAD_MH_SIZE((header / 2u) & OFFLOAD_MH_MASK);
    uint8_t *tx = out + CMD_SHORT_HEADER;
    size_t n = CMD_SHORT_HEADER + TX_CMD_BYTES + header + pad;

    memset(out, 0, n);
    out[0] = IWX_TX_CMD;
    out[2] = idx;
    out[3] = IWX_MGMT_QUEUE;
    if (pad) offload |= OFFLOAD_PAD;
    put16(tx, (uint16_t)length);
    put16(tx + 2, offload);
    put32(tx + 4, (rate ? TX_FLAGS_CMD_RATE : 0u) | (protect ? 0u : TX_FLAGS_ENCRYPT_DIS));
    put32(tx + 16, rate);
    memcpy(tx + TX_CMD_BYTES, frame, header);
    if (protect) tx[TX_CMD_BYTES + 1] |= IEEE80211_FC_PROTECTED;
    return n;
}

/* struct iwx_tfh_tfd: the first 20 bytes of the head, its rest, the body. */
void iwx_tx_tfd(uint64_t head_bus, size_t head, uint64_t body_bus, size_t body,
                uint8_t tfd[IWX_TFD_BYTES])
{
    memset(tfd, 0, IWX_TFD_BYTES);
    put16(tfd, body ? 3 : 2);
    put16(tfd + 2, IWX_FIRST_TB);
    put64(tfd + 4, head_bus);
    put16(tfd + 12, (uint16_t)(head - IWX_FIRST_TB));
    put64(tfd + 14, head_bus + IWX_FIRST_TB);
    if (body) {
        put16(tfd + 22, (uint16_t)body);
        put64(tfd + 24, body_bus);
    }
}

/* `iwx_tx_update_byte_tbl` before the AX210. */
uint16_t iwx_tx_count(size_t length, unsigned tbs)
{
    unsigned filled = 2u + tbs * TB_BYTES;
    unsigned chunks = (filled + 63u) / 64u - 1u;

    return (uint16_t)((length + 3u) / 4u | chunks << 12);
}

/* `iwx_rx_tx_cmd`: one frame, its status, and the slot the ring is done to. */
int iwx_tx_done_read(const uint8_t *payload, uint32_t length, struct iwx_tx_done *out)
{
    if (length < TX_RESP_BYTES + 4u || payload[0] != 1u) return IWX_ERR_MALFORMED;

    out->status = payload[40];
    out->sent = out->status == TX_STATUS_SUCCESS || out->status == TX_STATUS_DIRECT_DONE;
    out->again = payload[3];
    out->rate = le32(payload + 4);
    out->air_us = le16(payload + 8);
    out->next = (uint16_t)le32(payload + TX_RESP_BYTES);
    return out->next < IWX_TX_SLOTS ? IWX_OK : IWX_ERR_MALFORMED;
}

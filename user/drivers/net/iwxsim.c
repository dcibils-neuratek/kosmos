/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The firmware's answers to the init sequence. Every command is answered
 * at its queue slot with its own group and code, as `iwx_cmd_done` expects;
 * NVM access complete is followed by INIT_COMPLETE_NOTIF; NVM_GET_INFO and
 * MCC_UPDATE carry the payloads `iwx_nvm_get` and
 * `iwx_send_update_mcc_cmd` read.
 */

#include <string.h>

#include "iwx_ctl.h"
#include "iwx_join.h"
#include "iwx_scan.h"
#include "iwxsim.h"

#define FRAME_ALIGN    0x40u
#define UNSOLICITED    0x80u            /* a queue id with its top bit set */
#define CHANNELS_V1    51u

static void put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }

static void put32(uint8_t *p, uint32_t v)
{
    put16(p, (uint16_t)v);
    put16(p + 2, (uint16_t)(v >> 16));
}

static uint32_t le32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

void iwxsim_init(struct iwxsim *s, bool nvm_v4)
{
    static const uint8_t seed[32] = { 'i', 'w', 'x', 's', 'i', 'm' };

    memset(s, 0, sizeof(*s));
    wifisim_start(&s->air, seed);
    s->nvm_v4 = nvm_v4;
    s->lar = true;
    s->tx_chains = 0x3;
    s->mcc = (uint16_t)('U' << 8 | 'S');
    s->strap[0] = 0x024b4f53u;          /* 02:4b:4f:53:4d:53, "KOSMS" */
    s->strap[1] = 0x00004d53u;
}

/* One packet into the receive buffer: a length word, the header, the
 * payload, the next one 64 bytes on. */
static void packet(struct iwxsim *s, uint8_t group, uint8_t code, uint8_t idx, uint8_t qid,
                   const uint8_t *payload, uint32_t length)
{
    size_t room = (4u + 4u + length + FRAME_ALIGN - 1u) & ~(size_t)(FRAME_ALIGN - 1u);
    uint8_t *p = s->rx + s->rx_used;

    if (s->rx_used + room + 4u > sizeof(s->rx)) {
        s->why = "the receive buffer is full";
        return;
    }
    memset(p, 0, room);
    put32(p, 4u + length);
    p[4] = code;
    p[5] = group;
    p[6] = idx;
    p[7] = qid;
    if (length) memcpy(p + 8, payload, length);
    s->rx_used += room;
}

/* NVM_GET_INFO's answer: both bands, 11n, 11ac and 11ax, the chains, LAR,
 * and every 2.4 GHz channel but 14 and the 5 GHz ones to 173 valid. */
static uint32_t nvm_answer(const struct iwxsim *s, uint8_t *out)
{
    uint32_t length = s->nvm_v4 ? 468u : 128u;
    unsigned i;

    memset(out, 0, length);
    put16(out + 4, 0x0a1d);
    out[7] = 1;
    put32(out + 8, 0x1f);
    put32(out + 12, s->tx_chains);
    put32(out + 16, s->tx_chains);
    put32(out + 20, s->lar ? 1u : 0u);
    if (s->nvm_v4) put32(out + 24, 110);

    for (i = 0; i < CHANNELS_V1; i++) {
        uint32_t valid = (i != 13 && i < 49) ? 1u : 0u;

        if (s->nvm_v4) put32(out + 28 + 4 * i, valid);
        else put16(out + 24 + 2 * i, (uint16_t)valid);
    }
    return length;
}

/* SCAN_REQ_UMAC, version 14: the channels kept to be walked. */
static bool scan_start(struct iwxsim *s, const uint8_t *p, uint16_t length)
{
    unsigned i;

    if (length != IWX_SCAN_REQ_BYTES) {
        s->why = "a scan request of the wrong size";
        return false;
    }
    s->channel_count = p[IWX_SCAN_AT_CHANNEL_COUNT];
    if (s->channel_count == 0 || s->channel_count > sizeof(s->channels)) {
        s->why = "a scan request with no channels, or too many";
        return false;
    }
    for (i = 0; i < s->channel_count; i++) {
        s->channels[i] = p[IWX_SCAN_AT_CHANNELS + 8u * i + 4u];
    }
    s->passive = ((p[IWX_SCAN_AT_FLAGS] | p[IWX_SCAN_AT_FLAGS + 1] << 8) &
                  IWX_SCAN_FLAG_FORCE_PASSIVE) != 0;
    s->scanning = true;
    s->next = 0;
    return true;
}

/* A frame heard, as RX_MPDU: the descriptor, then the frame. */
static void mpdu(struct iwxsim *s, const uint8_t *frame, unsigned length, int rssi, uint8_t channel)
{
    uint8_t p[IWX_MPDU_DESC_BYTES + WIFISIM_FRAME_MAX];

    memset(p, 0, IWX_MPDU_DESC_BYTES);
    put16(p, (uint16_t)length);
    put32(p + 12, 0x3);                 /* CRC and overrun good */
    p[32] = (uint8_t)-rssi;             /* chain A's energy */
    p[34] = channel;
    memcpy(p + IWX_MPDU_DESC_BYTES, frame, length);
    packet(s, 0, IWX_RX_MPDU_CMD, 0, UNSOLICITED, p, IWX_MPDU_DESC_BYTES + length);
    s->frames++;
}

bool iwxsim_step(struct iwxsim *s)
{
    uint8_t frame[WIFISIM_FRAME_MAX], done[16];
    unsigned length;
    int rssi;

    if (!s->scanning) return false;

    if (s->next == s->channel_count) {
        memset(done, 0, sizeof(done));
        done[4] = (uint8_t)s->channel_count;    /* scanned_channels */
        done[5] = 1;                            /* status: completed */
        packet(s, 0, IWX_SCAN_ITER_COMPLETE_UMAC, 0, UNSOLICITED, done, sizeof(done));
        memset(done, 0, sizeof(done));
        done[6] = 1;
        packet(s, 0, IWX_SCAN_COMPLETE_UMAC, 0, UNSOLICITED, done, sizeof(done));
        s->scanning = false;
        s->scans++;
        return true;
    }

    wifisim_tune(&s->air, s->channels[s->next]);
    s->now += IWXSIM_DWELL_MS;
    wifisim_tick(&s->air, s->now);
    while ((length = wifisim_take(&s->air, frame, sizeof(frame), &rssi)) != 0) {
        mpdu(s, frame, length, rssi, s->channels[s->next]);
    }
    s->next++;
    return true;
}

/*
 * A join's command, kept. Returns the status word a binding or station
 * answers with, 0 for the others, or -1 for one out of order or of the
 * wrong size.
 */
static long join(struct iwxsim *s, uint8_t group, uint8_t code, const uint8_t *p, uint16_t length)
{
    uint32_t action = length >= 8 ? le32(p + 4) : 0;

    if (group == IWX_LONG_GROUP && code == IWX_PHY_CONTEXT_CMD) {
        if (length != 32) return -1;            /* the T14's firmware takes the wide form */
        if (action == IWX_CTXT_REMOVE && s->mac_added) return -1;
        s->phy_channel = action == IWX_CTXT_REMOVE ? 0 : (uint8_t)le32(p + 8);
        return 0;
    }
    if (group == IWX_DATA_PATH_GROUP && code == IWX_RLC_CONFIG_CMD) {
        if (length != 32 || s->phy_channel == 0) return -1;
        s->rlc_chains = le32(p + 4);
        return 0;
    }
    if (group == IWX_LONG_GROUP && code == IWX_MAC_CONTEXT_CMD) {
        if (length != 148 || s->phy_channel == 0) return -1;
        if (action == IWX_CTXT_REMOVE && s->bound) return -1;
        s->mac_added = action != IWX_CTXT_REMOVE;
        memcpy(s->node, p + 16, 6);
        memcpy(s->bssid, p + 24, 6);
        s->mac_filter = le32(p + 52);
        return 0;
    }
    if (group == IWX_LONG_GROUP && code == IWX_BINDING_CONTEXT_CMD) {
        if (length != 28 || !s->mac_added) return -1;
        if (action == IWX_CTXT_REMOVE && s->station) return -1;
        s->bound = action != IWX_CTXT_REMOVE;
        return s->refuse_status == code ? 1 : 0;
    }
    if (group == IWX_LONG_GROUP && code == IWX_ADD_STA) {
        if (length != 48 || !s->bound) return -1;
        s->station = true;
        if (p[0] == 0) memcpy(s->station_addr, p + 8, 6);
        return s->refuse_status == code ? 2 : 1;   /* IWX_ADD_STA_SUCCESS is 1 */
    }
    if (group == IWX_LONG_GROUP && code == IWX_REMOVE_STA) {
        if (length != 4 || !s->station || s->protect_tu) return -1;
        s->station = false;
        return 0;
    }
    if (group == IWX_MAC_CONF_GROUP && code == IWX_SESSION_PROTECTION_CMD) {
        if (length != 24 || !s->station) return -1;
        s->protect_tu = action == IWX_CTXT_REMOVE ? 0 : le32(p + 12);
        return 0;
    }
    return 0;
}

static bool status_answered(uint8_t group, uint8_t code)
{
    return group == IWX_LONG_GROUP && (code == IWX_BINDING_CONTEXT_CMD || code == IWX_ADD_STA);
}

bool iwxsim_command(struct iwxsim *s, const uint8_t *b, size_t length)
{
    uint8_t answer[468] = { 0 };
    uint32_t answer_length = 0;
    uint8_t code, group, idx, qid;
    uint16_t paylen;

    if (length < IWX_CMD_HEADER) {
        s->why = "a command shorter than its header";
        return false;
    }
    code = b[0];
    group = b[1];
    idx = b[2];
    qid = b[3];
    paylen = (uint16_t)(b[4] | b[5] << 8);

    if (group == 0) {
        s->why = "a command in group 0, which API 50 refuses";
        return false;
    }
    if ((size_t)IWX_CMD_HEADER + paylen != length) {
        s->why = "a command whose length is not its header's";
        return false;
    }

    s->commands++;
    s->last_group = group;
    s->last_code = code;

    if (group == IWX_SYSTEM_GROUP && code == IWX_SOC_CONFIGURATION_CMD && paylen >= 4) {
        s->soc_flags = (uint8_t)le32(b + IWX_CMD_HEADER);
    }
    if (group == IWX_LONG_GROUP && code == IWX_TX_ANT_CONFIGURATION_CMD && paylen >= 4) {
        s->tx_ant = le32(b + IWX_CMD_HEADER);
    }
    if (group == IWX_LONG_GROUP && code == IWX_SCAN_CFG_CMD && paylen >= 12) {
        s->scan_tx = le32(b + IWX_CMD_HEADER + 4);
        s->scan_rx = le32(b + IWX_CMD_HEADER + 8);
    }
    if (group == IWX_LONG_GROUP && code == IWX_SCAN_REQ_UMAC && !scan_start(s, b + IWX_CMD_HEADER, paylen)) {
        return false;
    }
    {
        long status = join(s, group, code, b + IWX_CMD_HEADER, paylen);

        if (status < 0) {
            s->why = "a join command out of order, or of the wrong size";
            return false;
        }
        if (status_answered(group, code)) {
            put32(answer, (uint32_t)status);
            answer_length = 4;
        }
    }
    if (group == IWX_NVM_GROUP && code == IWX_NVM_GET_INFO) {
        answer_length = nvm_answer(s, answer);
    }
    if (group == IWX_LONG_GROUP && code == IWX_MCC_UPDATE_CMD) {
        memset(answer, 0, 24);
        put16(answer + 4, s->mcc);
        answer_length = 24;
    }

    packet(s, (uint8_t)(group | (s->refuse_code && code == s->refuse_code ? IWX_CMD_FAILED : 0)), code, idx, qid,
           answer, answer_length);

    if (group == IWX_NVM_GROUP && code == IWX_NVM_ACCESS_COMPLETE) {
        packet(s, 0, IWX_INIT_COMPLETE_NOTIF, 0, UNSOLICITED, NULL, 0);
    }
    return true;
}

void iwxsim_session_end(struct iwxsim *s)
{
    uint8_t notif[16] = { 0 };

    put32(notif + 4, 1);                /* status: it ran */
    s->protect_tu = 0;
    packet(s, IWX_MAC_CONF_GROUP, IWX_SESSION_PROTECTION_NOTIF, 0, UNSOLICITED, notif, sizeof(notif));
}

size_t iwxsim_take(struct iwxsim *s, uint8_t out[IWXSIM_RX_BYTES])
{
    size_t used = s->rx_used;

    memcpy(out, s->rx, used);
    memset(out + used, 0, IWXSIM_RX_BYTES - used);
    s->rx_used = 0;
    return used;
}

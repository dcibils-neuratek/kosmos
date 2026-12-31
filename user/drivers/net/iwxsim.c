/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The firmware's answers to the init sequence. Every command is answered
 * at its queue slot with its own group and code, as `iwx_cmd_done` expects;
 * NVM access complete is followed by INIT_COMPLETE_NOTIF; NVM_GET_INFO and
 * MCC_UPDATE carry the payloads `iwx_nvm_get` and
 * `iwx_send_update_mcc_cmd` read.
 */

#include <string.h>

#include "../../kits/crypto/wpa.h"
#include "iwx_ctl.h"
#include "iwx_join.h"
#include "iwx_scan.h"
#include "iwx_tx.h"
#include "iwxsim.h"

#define FRAME_ALIGN    0x40u
#define UNSOLICITED    0x80u            /* a queue id with its top bit set */
#define CHANNELS_V1    51u
#define STA_DRAIN      (1u << 12)       /* IWX_STA_FLG_DRAIN_FLOW */
#define CCMP_HEADER    8u
#define RX_CCM         (2u << 8)        /* IWX_RX_MPDU_RES_STATUS_SEC_CCM_ENC */
#define RX_DECRYPTED   (1u << 11 | 1u << 6)    /* DEC_DONE, MIC_OK */
#define TX_ENCRYPT_DIS (1u << 1)

static void put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }

static void put32(uint8_t *p, uint32_t v)
{
    put16(p, (uint16_t)v);
    put16(p + 2, (uint16_t)(v >> 16));
}

static uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }

static uint32_t le32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static uint64_t le64(const uint8_t *p) { return le32(p) | (uint64_t)le32(p + 4) << 32; }

static bool refuse(struct iwxsim *s, const char *why)
{
    s->why = why;
    return false;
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
    iwx_mac_from_csr(s->strap[0], s->strap[1], s->air.radio);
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
/*
 * The frame `wifisim_take` just gave, as the chip hands it back. One the
 * air opened goes back as the chip leaves a decrypted frame: the Protected
 * bit and the CCMP header kept, the MIC gone, and the status saying CCM,
 * decrypted and MIC good.
 */
static void mpdu(struct iwxsim *s, const uint8_t *frame, unsigned length, int rssi, uint8_t channel)
{
    uint8_t p[IWX_MPDU_DESC_BYTES + WIFISIM_FRAME_MAX + CCMP_HEADER];
    uint8_t *f = p + IWX_MPDU_DESC_BYTES, *iv;
    uint32_t status = 0x3;              /* CRC and overrun good */
    uint64_t pn = s->air.taken_pn;
    unsigned header;

    memset(p, 0, IWX_MPDU_DESC_BYTES);
    memcpy(f, frame, length);
    if (s->air.taken_sealed) {
        header = wpa_80211_header_bytes(frame);
        memmove(f + header + CCMP_HEADER, f + header, length - header);
        iv = f + header;
        iv[0] = (uint8_t)pn;
        iv[1] = (uint8_t)(pn >> 8);
        iv[2] = 0;
        iv[3] = (uint8_t)(0x20u | s->air.taken_key_id << 6);
        put32(iv + 4, (uint32_t)(pn >> 16));
        f[1] |= 0x40u;
        length += CCMP_HEADER;
        status |= RX_CCM | RX_DECRYPTED;
    }
    put16(p, (uint16_t)length);
    put32(p + 12, status);
    if ((frame[0] & 0x0cu) == 0x08u) {
        put32(p + 28, 0x107u);          /* data at 54 Mb/s, OFDM */
    }
    p[32] = (uint8_t)-rssi;             /* chain A's energy */
    p[34] = channel;
    put32(p + 36, (uint32_t)(s->now * 1000u));  /* gp2, microseconds */
    packet(s, 0, IWX_RX_MPDU_CMD, 0, UNSOLICITED, p, IWX_MPDU_DESC_BYTES + length);
    s->frames++;
}

/* Joined: time on the PHY context's channel, and the frames the MAC
 * context's filter lets in - those to the station, and the group frames
 * its network sent, its beacons among them, known by their transmitter. */
static bool listen(struct iwxsim *s)
{
    uint8_t frame[WIFISIM_FRAME_MAX];
    unsigned length;
    bool heard = false;
    int rssi;

    if (!s->mac_added || s->phy_channel == 0) return false;
    if (s->air.channel != s->phy_channel) wifisim_tune(&s->air, s->phy_channel);
    s->now += IWXSIM_LISTEN_MS;
    wifisim_tick(&s->air, s->now);
    while ((length = wifisim_take(&s->air, frame, sizeof(frame), &rssi)) != 0) {
        if (length < 24u) continue;
        if (memcmp(frame + 4, s->node, 6) == 0 ||
            ((frame[4] & 1u) && memcmp(frame + 10, s->bssid, 6) == 0)) {
            mpdu(s, frame, length, rssi, s->phy_channel);
            heard = true;
        }
    }
    return heard;
}

bool iwxsim_step(struct iwxsim *s)
{
    uint8_t frame[WIFISIM_FRAME_MAX], done[16];
    unsigned length;
    int rssi;

    if (!s->scanning) return listen(s);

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
        if (action == IWX_CTXT_REMOVE && (s->bound || s->assoc_id)) return -1;
        if (!le32(p + IWX_MAC_AT_STA) && (s->pairwise_key || s->group_keys)) return -1;
        if (le32(p + IWX_MAC_AT_STA) && (action != IWX_CTXT_MODIFY || !s->station ||
                                          !le32(p + IWX_MAC_AT_STA + 36))) {
            return -1;
        }
        s->mac_added = action != IWX_CTXT_REMOVE;
        memcpy(s->node, p + 16, 6);
        memcpy(s->bssid, p + 24, 6);
        s->mac_filter = le32(p + 52);
        s->assoc_id = le32(p + IWX_MAC_AT_STA) ? (uint16_t)le32(p + IWX_MAC_AT_STA + 36) : 0;
        s->dtim_interval = le32(p + IWX_MAC_AT_STA + 24);
        return 0;
    }
    if (group == IWX_LONG_GROUP && code == IWX_REPLY_SF_CFG_CMD) {
        if (length != 92) return -1;
        s->sf_state = le32(p);
        return 0;
    }
    if (group == IWX_LONG_GROUP && code == IWX_MCAST_FILTER_CMD) {
        if (length != 12 || !s->mac_added) return -1;
        s->pass_all = p[3] != 0;
        return 0;
    }
    if (group == IWX_LONG_GROUP && code == IWX_MAC_PM_POWER_TABLE) {
        if (length != 40 || !s->mac_added) return -1;
        s->keep_alive = le16(p + 6);
        return 0;
    }
    if (group == IWX_DATA_PATH_GROUP && code == IWX_TLC_MNG_CONFIG_CMD) {
        if (length != 28 || !s->assoc_id || p[0] != 0) return -1;
        s->tlc_rates = le16(p + 10);
        return 0;
    }
    if (group == IWX_DATA_PATH_GROUP && code == IWX_RX_BAID_CMD) {
        uint8_t tid = length == 16 ? p[8] : 8u;

        if (length != 16 || !s->assoc_id || le32(p + 4) != 1u || tid > 7u) return -1;
        if (le32(p) == 0) {
            if (s->bundles & 1u << tid) return 32;      /* no number has it */
            s->bundles |= (uint8_t)(1u << tid);
            return 5 + tid;
        }
        if (le32(p) != 2u || !(s->bundles & 1u << tid)) return -1;
        s->bundles &= (uint8_t)~(1u << tid);
        return 0;
    }
    if (group == IWX_DATA_PATH_GROUP && code == IWX_SEC_KEY_CMD) {
        static const uint8_t no_rsc[8];
        uint32_t id = length == 80 ? le32(p + 8) : 4u, flags = length == 80 ? le32(p + 12) : 0;
        bool group_key = (flags & IWX_KEY_FLAG_MCAST) != 0;
        bool held = group_key ? (s->group_keys >> id & 1u) : s->pairwise_key;

        if (length != 80 || !s->assoc_id || le32(p + 4) != 1u || id > 3u ||
            !(flags & IWX_KEY_FLAG_CCMP) || (!group_key && id != 0)) {
            return -1;
        }
        if (le32(p) == IWX_CTXT_ADD) {
            if (group_key) (void)wifisim_install_group(&s->air, id, p + 16, 16, no_rsc);
            else (void)wifisim_install_pairwise(&s->air, p + 16);
        } else if (le32(p) != IWX_CTXT_REMOVE || !held) {
            return -1;
        } else if (group_key) {
            memset(&s->air.group[id], 0, sizeof(s->air.group[id]));
        } else {
            memset(&s->air.pairwise, 0, sizeof(s->air.pairwise));
        }
        if (!group_key) s->pairwise_key = le32(p) == IWX_CTXT_ADD;
        else if (le32(p) == IWX_CTXT_ADD) s->group_keys |= (uint8_t)(1u << id);
        else s->group_keys &= (uint8_t)~(1u << id);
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
        if (p[0] == 1 && (le32(p + 24) & STA_DRAIN)) {
            if (!s->station) return -1;
            s->draining = (le32(p + 20) & STA_DRAIN) != 0;
        }
        s->station = true;
        if (p[0] == 0) memcpy(s->station_addr, p + 8, 6);
        return s->refuse_status == code ? 2 : 1;   /* IWX_ADD_STA_SUCCESS is 1 */
    }
    if (group == IWX_LONG_GROUP && code == IWX_REMOVE_STA) {
        if (length != 4 || !s->station || s->protect_tu || s->queue) return -1;
        s->station = false;
        return 0;
    }
    if (group == IWX_DATA_PATH_GROUP && code == IWX_SCD_QUEUE_CONFIG_CMD) {
        if (length != 36 || !s->station || le32(p + 4) != 1u || p[8] != IWX_MGMT_TID) return -1;
        if (le32(p) == 0) {                     /* add */
            if (s->queue || le32(p + 16) != 5u || !le64(p + 20) || !le64(p + 28)) return -1;
            s->queue_counts = le64(p + 20);
            s->queue_tfds = le64(p + 28);
            s->queue = true;
            return 0;
        }
        if (!s->queue) return -1;
        s->queue = false;
        return 0;
    }
    if (group == IWX_LONG_GROUP && code == IWX_TXPATH_FLUSH) {
        if (length != 8 || !s->draining) return -1;
        s->flushes++;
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
    return (group == IWX_LONG_GROUP && (code == IWX_BINDING_CONTEXT_CMD || code == IWX_ADD_STA)) ||
           (group == IWX_DATA_PATH_GROUP && code == IWX_RX_BAID_CMD);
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
    if (group == IWX_DATA_PATH_GROUP && code == IWX_SCD_QUEUE_CONFIG_CMD && s->queue) {
        put16(answer, IWX_MGMT_QUEUE);          /* struct iwx_tx_queue_cfg_rsp */
        answer_length = 8;
    }
    if (group == IWX_LONG_GROUP && code == IWX_TXPATH_FLUSH) {
        put16(answer + 2, 1);                   /* one queue, nothing waiting */
        put16(answer + 4, IWX_MGMT_TID);
        put16(answer + 6, IWX_MGMT_QUEUE);
        answer_length = 132;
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

static const uint8_t *at(uint64_t address) { return (const uint8_t *)(uintptr_t)address; }

bool iwxsim_transmit(struct iwxsim *s, const uint8_t tfd[IWX_TFD_BYTES], uint16_t count,
                     uint8_t idx)
{
    uint8_t frame[WIFISIM_FRAME_MAX], done[48];
    unsigned tbs = le16(tfd), first = le16(tfd + 2), rest = le16(tfd + 12);
    unsigned body = tbs == 3 ? le16(tfd + 22) : 0;
    const uint8_t *head = at(le64(tfd + 4)), *tx = head + 4;
    unsigned header, pad, length;
    uint32_t flags, rate;

    if (!s->queue) return refuse(s, "a frame on a queue the firmware doesn't "
                                    "have");
    if ((tbs != 2 && tbs != 3) || first != IWX_FIRST_TB || le64(tfd + 14) != le64(tfd + 4) + first) {
        return refuse(s, "a TFD whose buffers are not a head and a body");
    }
    if (head[0] != IWX_TX_CMD || head[2] != idx || head[3] != IWX_MGMT_QUEUE) {
        return refuse(s, "a TX command with the wrong header");
    }
    length = le16(tx);
    header = (le16(tx + 2) >> 8 & 0x1fu) * 2u;
    pad = (le16(tx + 2) & (1u << 13)) ? 4u - (header & 3u) : 0u;
    flags = le32(tx + 4);
    rate = le32(tx + 16);
    if (first + rest != 4u + 20u + header + pad || header + body != length ||
        length > sizeof(frame)) {
        return refuse(s, "a TX command whose lengths do not add up");
    }
    if (count != (length + 3u) / 4u) return refuse(s, "a byte count that is not the frame's");
    if ((flags & 1u) && (!(rate & (1u << 14)) ||
                         ((rate & (1u << 8)) ? (rate & 0xffu) > 7u
                                             : (rate & 0xffu) > 3u || s->phy_channel > 14u))) {
        return refuse(s, "a rate no radio sends a management frame at");
    }

    memcpy(frame, tx + 20, header);
    if (body) memcpy(frame + header, at(le64(tfd + 24)), body);
    if (frame[1] & 0x40u) {
        if ((flags & TX_ENCRYPT_DIS) || !s->pairwise_key) {
            return refuse(s, "a protected frame with no key in the firmware, or "
                             "marked not to encrypt");
        }
        frame[1] &= (uint8_t)~0x40u;            /* the air seals it under the pairwise key */
        s->sealed++;
    } else if (!(flags & TX_ENCRYPT_DIS)) {
        return refuse(s, "a frame neither protected nor sent in the clear");
    } else if (s->pairwise_key && (frame[0] & 0x0cu) == 0x08u) {
        return refuse(s, "a data frame in the clear under a pairwise key");
    }
    if (s->air.channel != s->phy_channel) wifisim_tune(&s->air, s->phy_channel);
    (void)wifisim_send(&s->air, frame, length);
    s->sent++;

    memset(done, 0, sizeof(done));
    done[0] = 1;                                /* frame_count */
    done[40] = 1;                               /* IWX_TX_STATUS_SUCCESS */
    put32(done + 44, (idx + 1u) % IWX_TX_SLOTS);
    packet(s, 0, IWX_TX_CMD, idx, IWX_MGMT_QUEUE, done, sizeof(done));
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

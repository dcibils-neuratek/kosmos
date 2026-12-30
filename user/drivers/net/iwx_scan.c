/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The scan's commands and what it hears, as OpenBSD's `if_iwx.c` builds
 * and reads them. Each layout is the struct `if_iwxreg.h` names beside it.
 */

#include <string.h>

#include "iwx_scan.h"

/* IWX_UMAC_SCAN_GEN_FLAGS_V2_* */
#define GEN_PASS_ALL            (1u << 1)
#define GEN_NTFY_ITER_COMPLETE  (1u << 2)
#define GEN_ADAPTIVE_DWELL      (1u << 7)

#define PRIORITY_EXT_6          6u
#define DWELL_ACTIVE            10u     /* TUs */
#define DWELL_PASSIVE           110u
#define ADWELL_SOCIAL           10u     /* IWX_SCAN_ADWELL_DEFAULT_N_APS_SOCIAL */
#define ADWELL_2G               2u
#define ADWELL_5G               8u
#define ADWELL_BUDGET_FULL      300u
#define CHAN_ORDER              (1u << 5)  /* IWX_SCAN_CHANNEL_FLAG_ENABLE_CHAN_ORDER */
#define N_APS_GO_FRIENDLY       10u
#define N_APS_SOCIAL            2u
#define BAND_5                  0u      /* IWX_PHY_BAND_5 */
#define BAND_24                 1u

/* struct iwx_scan_req_umac_v14, as offsets: the general parameters, the
 * channels, the schedule, then the probe request's template. */
#define AT_GENERAL              8u
#define AT_SCHEDULE             584u
#define AT_PREQ                 596u
#define AT_PREQ_BUF             (AT_PREQ + 20u)
#define PREQ_BUF_BYTES          512u

/* The probe request's rates, as net80211's 11g and 11a sets with their
 * basic rates marked. A passive scan sends no probe; the firmware still
 * wants the template. */
static const uint8_t rates_11g[8] = { 0x82, 0x84, 0x8b, 0x96, 0x0c, 0x12, 0x18, 0x24 };
static const uint8_t xrates_11g[4] = { 0x30, 0x48, 0x60, 0x6c };
static const uint8_t rates_11a[8] = { 0x8c, 0x12, 0x98, 0x24, 0xb0, 0x48, 0x60, 0x6c };

/* IWX_RX_MPDU_RES_STATUS_CRC_OK and _OVERRUN_OK */
#define MPDU_GOOD               0x3u
#define MPDU_FRAME_MIN          24u     /* struct ieee80211_frame */
#define MPDU_PAD                0x20u   /* IWX_RX_MPDU_MFLG2_PAD */
#define MPDU_AMSDU              0x40u   /* IWX_RX_MPDU_MFLG2_AMSDU */
#define RATE_TWO_STREAMS        (1u << 4)
#define RATE_SHORT_GUARD        (1u << 20)
#define MPDU_ENC_MASK           (7u << 8)
#define MPDU_ENC_CCM            (2u << 8)
#define MPDU_DECRYPTED          (1u << 11 | 1u << 6)    /* DEC_DONE, MIC_OK */
#define CCMP_HEADER             8u
#define CCMP_EXT_IV             0x20u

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

static uint8_t *command(struct iwx_cmd *out, uint8_t code, uint16_t length)
{
    memset(out, 0, sizeof(*out));
    out->group = IWX_LONG_GROUP;
    out->code = code;
    out->length = length;
    return out->payload;
}

void iwx_scan_config(const struct iwx_ctl_facts *f, const struct iwx_nvm *n,
                     struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_SCAN_CFG_CMD, 12);   /* struct iwx_scan_config */

    if (!f->scan_cfg_v5) p[2] = 0xff;                   /* the broadcast station */
    put32(p + 4, iwx_tx_chains(f, n));
    put32(p + 8, iwx_rx_chains(f, n));
}

/* An element of `count` bytes at `at`; returns where the next one starts. */
static unsigned element(uint8_t *buf, unsigned at, uint8_t id, const uint8_t *bytes, uint8_t count)
{
    buf[at] = id;
    buf[at + 1] = count;
    memcpy(buf + at + 2, bytes, count);
    return at + 2u + count;
}

/* `iwx_fill_probe_req` without the HT and VHT elements: a header to
 * everyone, an empty SSID the firmware fills, each band's rates. */
static void probe_template(const struct iwx_ctl_facts *f, const struct iwx_nvm *n,
                           const uint8_t mac[6], uint8_t *preq)
{
    static const uint8_t ds[1] = { 0 };
    uint8_t *buf = preq + 20;
    unsigned at, band;

    buf[0] = 0x40;                                      /* management, probe request */
    memset(buf + 4, 0xff, 6);
    memcpy(buf + 10, mac, 6);
    memset(buf + 16, 0xff, 6);
    at = 26;                                            /* an SSID element, empty */
    put16(preq + 2, (uint16_t)at);                      /* mac_header */

    band = at;
    at = element(buf, at, 1, rates_11g, sizeof(rates_11g));
    at = element(buf, at, 50, xrates_11g, sizeof(xrates_11g));
    if (f->ds_param) at = element(buf, at, 3, ds, 1);
    put16(preq + 4, (uint16_t)band);                    /* band_data[0] */
    put16(preq + 6, (uint16_t)(at - band));

    if (n->band_52) {
        band = at;
        at = element(buf, at, 1, rates_11a, sizeof(rates_11a));
        put16(preq + 8, (uint16_t)band);                /* band_data[1] */
        put16(preq + 10, (uint16_t)(at - band));
    }
    put16(preq + 16, (uint16_t)at);                     /* common_data, empty */
}

void iwx_scan_request(const struct iwx_ctl_facts *f, const struct iwx_nvm *n,
                      const uint8_t mac[6], uint8_t channel, struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_SCAN_REQ_UMAC, IWX_SCAN_REQ_BYTES);
    uint8_t *g = p + AT_GENERAL;                        /* struct iwx_scan_general_params_v10 */
    unsigned limit = f->scan_channels < IWX_SCAN_CHANNELS_MAX ? f->scan_channels
                                                               : IWX_SCAN_CHANNELS_MAX;
    unsigned i, count = 0;

    put32(p + 4, PRIORITY_EXT_6);                       /* ooc_priority */

    put16(g, IWX_SCAN_FLAG_FORCE_PASSIVE | GEN_PASS_ALL | GEN_NTFY_ITER_COMPLETE |
             GEN_ADAPTIVE_DWELL);
    g[4] = g[5] = DWELL_ACTIVE;
    g[6] = ADWELL_2G;
    g[7] = ADWELL_5G;
    g[8] = ADWELL_SOCIAL;
    put16(g + 10, ADWELL_BUDGET_FULL);
    put32(g + 28, PRIORITY_EXT_6);
    g[32] = g[33] = DWELL_PASSIVE;

    /* struct iwx_scan_channel_params_v6 */
    p[IWX_SCAN_AT_CHANNEL_COUNT - 1] = CHAN_ORDER;
    p[IWX_SCAN_AT_CHANNEL_COUNT + 1] = N_APS_GO_FRIENDLY;
    p[IWX_SCAN_AT_CHANNEL_COUNT + 2] = N_APS_SOCIAL;
    for (i = 0; i < n->channels && count < limit; i++) {
        uint8_t *c = p + IWX_SCAN_AT_CHANNELS + 8u * count;   /* struct iwx_scan_channel_cfg_umac */

        if (channel != 0 && n->channel[i] != channel) continue;
        count++;

        c[4] = n->channel[i];
        if (f->scan_ext_chan) {
            c[5] = n->channel[i] <= 14 ? BAND_24 : BAND_5;
            c[6] = 1;                                   /* iter_count */
        } else {
            c[5] = 1;
        }
    }
    p[IWX_SCAN_AT_CHANNEL_COUNT] = (uint8_t)count;

    p[AT_SCHEDULE + 2] = 1;                             /* one iteration, now */
    probe_template(f, n, mac, p + AT_PREQ);
}

/*
 * struct iwx_rx_mpdu_desc, version 1: the frame's length at 0, its status
 * at 12, the two chains' energy and the channel at 32 to 34. Then the frame.
 */
/* `rate_n_flags`, version 2: the modulation in bits 8 to 10, 0 for CCK and
 * 1 for OFDM, and the rate's index in the low four. */
static uint16_t ht_rate(uint32_t flags)
{
    static const uint16_t mcs[8] = { 65, 130, 195, 260, 390, 520, 585, 650 };
    uint32_t rate = mcs[flags & 7u];

    if (flags & RATE_TWO_STREAMS) rate *= 2u;
    if ((flags >> 11 & 7u) == 1u) rate = rate * 27u / 13u;      /* 40 MHz */
    if (flags & RATE_SHORT_GUARD) rate = rate * 10u / 9u;
    return (uint16_t)rate;
}

static uint16_t rate_100kbps(uint32_t flags)
{
    static const uint16_t cck[4] = { 10, 20, 55, 110 };
    static const uint16_t ofdm[8] = { 60, 90, 120, 180, 240, 360, 480, 540 };
    uint32_t modulation = flags >> 8 & 7u, index = flags & 0xfu;

    if (modulation == 0 && index < 4u) return cck[index];
    if (modulation == 1 && index < 8u) return ofdm[index];
    if (modulation == 2) return ht_rate(flags);
    return 0;
}

int iwx_mpdu_read(const uint8_t *payload, uint32_t length, struct iwx_mpdu *out)
{
    int a, b;

    if (length < IWX_MPDU_DESC_BYTES) return IWX_ERR_MALFORMED;
    if ((le32(payload + 12) & MPDU_GOOD) != MPDU_GOOD) return IWX_ERR_MALFORMED;

    out->length = le16(payload);
    if (out->length < MPDU_FRAME_MIN || out->length > length - IWX_MPDU_DESC_BYTES) {
        return IWX_ERR_MALFORMED;
    }
    out->frame = payload + IWX_MPDU_DESC_BYTES;
    out->channel = payload[34];
    out->rate = rate_100kbps(le32(payload + 28));
    out->gp2 = le32(payload + 36);
    out->status = le32(payload + 12);
    out->reorder = le32(payload + 16);
    out->pad = (payload[3] & MPDU_PAD) != 0;
    out->again = (payload[3] & MPDU_AMSDU) != 0 && (payload[4] & 0x7fu) != 0;

    /* `iwx_rxmq_get_signal_strength`: the stronger chain; none heard is -256. */
    a = payload[32] ? -(int)payload[32] : -256;
    b = payload[33] ? -(int)payload[33] : -256;
    out->rssi = a > b ? a : b;
    return IWX_OK;
}

void iwx_bss_from_beacon(const struct ieee80211_bss *beacon, const struct iwx_mpdu *m,
                         struct iwx_join_bss *out)
{
    unsigned n = beacon->rate_count < IWX_BSS_RATES_MAX ? beacon->rate_count : IWX_BSS_RATES_MAX;

    memset(out, 0, sizeof(*out));
    memcpy(out->bssid, beacon->bssid, 6);
    out->channel = beacon->channel ? beacon->channel : m->channel;
    out->interval = beacon->beacon_interval;
    out->capability = beacon->capability;
    out->tsf = beacon->timestamp;
    out->rstamp = m->gp2;
    out->dtim_count = beacon->dtim_count;
    out->dtim_period = beacon->dtim_period;
    memcpy(out->rates, beacon->rates, n);
    out->rate_count = (uint8_t)n;
    out->ht_ampdu = beacon->ht_ampdu;
    out->ht_mcs[0] = beacon->ht_mcs[0];
    out->ht_mcs[1] = beacon->ht_mcs[1];
    out->ht_protection = beacon->ht_protection;
}

/* Where a BSSID is in the list, or `count` if it is not there. */
static unsigned heard_at(const struct iwx_heard *h, const uint8_t bssid[6])
{
    unsigned i;

    for (i = 0; i < h->count && memcmp(h->bss[i].bssid, bssid, 6) != 0; i++) {
    }
    return i;
}

const struct iwx_join_bss *iwx_heard_find(const struct iwx_heard *h, const uint8_t bssid[6])
{
    unsigned i = heard_at(h, bssid);

    return i < h->count ? &h->bss[i] : NULL;
}

bool iwx_heard_add(struct iwx_heard *h, const struct iwx_join_bss *bss)
{
    unsigned i = heard_at(h, bss->bssid);

    h->beacons++;
    if (i < h->count) {
        h->bss[i] = *bss;
        return false;
    }
    if (h->count == IWX_HEARD_MAX) return false;
    h->bss[h->count++] = *bss;
    return true;
}

void iwx_rx_key_set(struct iwx_rx_key *k, uint64_t rsc)
{
    unsigned t;

    k->set = true;
    for (t = 0; t < IWX_RX_TIDS; t++) k->pn[t] = rsc;
}

/* `iwx_rx_hwdecrypt` and `iwx_ccmp_decap`: decrypted with its MIC good,
 * under a key held, with the extended IV, and newer than the last taken. */
static bool ccmp_taken(const struct iwx_mpdu *m, const struct ieee80211_hdr *h,
                       const uint8_t *iv, struct iwx_rx_keys *keys)
{
    struct iwx_rx_key *k = (h->addr1[0] & 1u) ? &keys->group[iv[3] >> 6] : &keys->pairwise;
    unsigned tid = h->qos ? h->qos_control & 0xfu : 0u;
    uint64_t pn = (uint64_t)iv[0] | (uint64_t)iv[1] << 8 | (uint64_t)iv[4] << 16 |
                  (uint64_t)iv[5] << 24 | (uint64_t)iv[6] << 32 | (uint64_t)iv[7] << 40;

    if ((m->status & MPDU_ENC_MASK) != MPDU_ENC_CCM ||
        (m->status & MPDU_DECRYPTED) != MPDU_DECRYPTED) {
        return false;
    }
    if (!k->set || !(iv[3] & CCMP_EXT_IV)) return false;
    if (pn < k->pn[tid] || (pn == k->pn[tid] && !m->again)) return false;
    k->pn[tid] = pn;
    return true;
}

unsigned iwx_rx_open(const struct iwx_mpdu *m, struct iwx_rx_keys *keys, uint8_t *out,
                     unsigned room)
{
    struct ieee80211_hdr h;
    bool sealed;
    unsigned skip, length;

    if (ieee80211_parse_header(m->frame, m->length, &h) != IEEE80211_OK) return 0;
    sealed = (h.flags & IEEE80211_FC_PROTECTED) != 0;
    skip = (sealed ? CCMP_HEADER : 0u) + (m->pad ? 2u : 0u);
    if (m->length < h.length + skip) return 0;
    if (sealed && !ccmp_taken(m, &h, m->frame + h.length, keys)) return 0;

    length = m->length - skip;
    if (length > room) return 0;
    memcpy(out, m->frame, h.length);
    memcpy(out + h.length, m->frame + h.length + skip, length - h.length);
    out[1] &= (uint8_t)~IEEE80211_FC_PROTECTED;
    /* The chip takes an A-MSDU apart and may leave its bit set. */
    if (h.qos) out[h.length - 2u] &= (uint8_t)~0x80u;
    return length;
}

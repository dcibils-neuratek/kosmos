/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The join's commands, as OpenBSD's `iwx_auth` sends them for a station
 * on firmware without the MLD API. Every context is number 0 of colour 0.
 */

#include <string.h>

#include "iwx_join.h"

/* IWX_PHY_RX_CHAIN_*_POS: the valid chains, then how many idle and active. */
#define RX_CHAIN_VALID_POS      1u
#define RX_CHAIN_CNT_POS        10u
#define RX_CHAIN_MIMO_CNT_POS   12u
#define BAND_5                  0u      /* IWX_PHY_BAND_5 */
#define BAND_24                 1u
#define LMAC_5G                 1u      /* IWX_LMAC_5G_INDEX */

#define MAC_TYPE_BSS_STA        5u      /* IWX_FW_MAC_TYPE_BSS_STA */
#define MAC_SHORT_SLOT          (1u << 4)
#define MAC_SHORT_PREAMBLE      (1u << 5)
#define FILTER_ACCEPT_GRP       (1u << 2)
#define FILTER_IN_BEACON        (1u << 6)
#define CAP_SHORT_PREAMBLE      0x0020u
#define CAP_SHORT_SLOT          0x0400u
#define LISTEN_INTERVAL         10u
#define CW_MIN                  15u
#define CW_MAX                  1023u
#define AIFSN                   2u
#define TU_US                   1024u   /* IEEE80211_DUR_TU */

#define STA_FAT_EN_MSK          (3u << 26)
#define STA_MIMO_EN_MSK         (3u << 28)
#define STA_AGG_SIZE_SHIFT      19u
#define STA_AGG_GAP_SHIFT       23u
#define MAC_QOS_TGN             (1u << 1)
#define MAC_HT_PROTECTION       (1u << 23)
#define MAC_FAT_PROTECTION      (1u << 24)
#define TLC_MODE_HT             1u
#define BAID_REMOVE             2u
#define HT_MAX_MPDU             3839u
#define STA_DRAIN_FLOW          (1u << 12)
#define CTXT_INVALID            0xffffffffu

#define SF_FULL_ON              1u      /* IWX_SF_* */
#define SF_INIT_OFF             3u
#define SF_W_MARK_SCAN          4096u
#define SF_W_MARK_LEGACY        4096u
#define SF_W_MARK_MIMO2         8192u
#define SF_LONG_DELAY_AGING     1000000u
#define KEEP_ALIVE_MS           25000u  /* IWX_POWER_KEEP_ALIVE_PERIOD_SEC */
#define TLC_CHAIN_A             1u      /* IWX_TLC_MNG_CHAIN_A_MSK */
#define IEEE80211_MAX_LEN       2312u

/* The firmware's FIFO for each access category in net80211's order,
 * BE, BK, VI, VO (`iwx_ac_to_tx_fifo`). */
static const uint8_t ac_fifo[4] = { 2, 1, 3, 4 };

/* `iwx_rates`' legacy rates, 500 kb/s units, at the firmware's rate
 * indices: CCK at 0 to 3, OFDM at 4 to 15 with the MIMO entries between. */
static const uint8_t rate_at[16] = { 2, 4, 11, 22, 12, 18, 24, 26, 36, 48, 52, 72, 78, 96, 104, 108 };
#define FIRST_OFDM              4
#define LAST_OFDM               15
#define RATE_2M                 1
#define RATE_5M                 2
#define RATE_11M                3
#define RATE_12M                6
#define RATE_24M                9

static void put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }

static void put32(uint8_t *p, uint32_t v)
{
    put16(p, (uint16_t)v);
    put16(p + 2, (uint16_t)(v >> 16));
}

static uint8_t *command(struct iwx_cmd *out, uint8_t group, uint8_t code, uint16_t length)
{
    memset(out, 0, sizeof(*out));
    out->group = group;
    out->code = code;
    out->length = length;
    return out->payload;
}

static bool is_5ghz(uint8_t channel) { return channel > 14u; }

static uint32_t lmac(const struct iwx_ctl_facts *f, uint8_t channel)
{
    return is_5ghz(channel) && f->cdb ? LMAC_5G : 0u;
}

unsigned iwx_rx_streams(const struct iwx_ctl_facts *f, const struct iwx_nvm *n)
{
    return !n->mimo_off && __builtin_popcount(iwx_rx_chains(f, n)) > 1 ? 2u : 1u;
}

/* Both chains listen where the chip has two, since 802.11n may send one
 * stream to each. */
static uint32_t rx_chain_info(const struct iwx_ctl_facts *f, const struct iwx_nvm *n)
{
    unsigned streams = f->baid ? iwx_rx_streams(f, n) : 1u;

    return iwx_rx_chains(f, n) << RX_CHAIN_VALID_POS | streams << RX_CHAIN_CNT_POS |
           streams << RX_CHAIN_MIMO_CNT_POS;
}

/* struct iwx_phy_context_cmd_uhb (32 bytes), or iwx_phy_context_cmd (28)
 * with the short channel form. The chains move to RLC_CONFIG_CMD v2. */
void iwx_join_phy(const struct iwx_ctl_facts *f, const struct iwx_nvm *n,
                  uint8_t channel, uint32_t action, struct iwx_cmd *out)
{
    uint8_t band = is_5ghz(channel) ? BAND_5 : BAND_24;
    uint8_t *p = command(out, IWX_LONG_GROUP, IWX_PHY_CONTEXT_CMD, f->phy_uhb ? 32 : 28);
    unsigned at = f->phy_uhb ? 16 : 12;

    put32(p + 4, action);
    if (f->phy_uhb) {
        put32(p + 8, channel);
        p[12] = band;
    } else {
        p[8] = band;
        p[9] = channel;
    }
    put32(p + at, lmac(f, channel));
    if (!f->rlc) put32(p + at + 4, rx_chain_info(f, n));
}

/* struct iwx_rlc_config_cmd, 32 bytes, for PHY context 0. */
void iwx_join_rlc(const struct iwx_ctl_facts *f, const struct iwx_nvm *n,
                  struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_DATA_PATH_GROUP, IWX_RLC_CONFIG_CMD, 32);

    out->version = 2;
    put32(p + 4, rx_chain_info(f, n));
}

/* `iwx_ridx2rate`: the network's rate at a firmware index, with its basic bit. */
static uint8_t bss_rate(const struct iwx_join_bss *bss, int index)
{
    unsigned i;

    for (i = 0; i < bss->rate_count; i++) {
        if ((bss->rates[i] & 0x7fu) == rate_at[index]) return bss->rates[i];
    }
    return 0;
}

/* `iwx_ack_rates`: the basic rates, and the mandatory ones below the lowest. */
void iwx_ack_rates(const struct iwx_join_bss *bss, uint32_t *cck, uint32_t *ofdm)
{
    int lowest_cck = -1, lowest_ofdm = -1, i;

    *cck = *ofdm = 0;
    if (!is_5ghz(bss->channel)) {
        for (i = 0; i < FIRST_OFDM; i++) {
            if (!(bss_rate(bss, i) & 0x80u)) continue;
            *cck |= 1u << i;
            if (lowest_cck == -1) lowest_cck = i;
        }
    }
    for (i = FIRST_OFDM; i <= LAST_OFDM; i++) {
        if (!(bss_rate(bss, i) & 0x80u)) continue;
        *ofdm |= 1u << (i - FIRST_OFDM);
        if (lowest_ofdm == -1) lowest_ofdm = i;
    }

    if (RATE_24M < lowest_ofdm) *ofdm |= 1u << (RATE_24M - FIRST_OFDM);
    if (RATE_12M < lowest_ofdm) *ofdm |= 1u << (RATE_12M - FIRST_OFDM);
    *ofdm |= 1u;
    if (RATE_11M < lowest_cck) *cck |= 1u << RATE_11M;
    if (RATE_5M < lowest_cck) *cck |= 1u << RATE_5M;
    if (RATE_2M < lowest_cck) *cck |= 1u << RATE_2M;
    *cck |= 1u;
}

/*
 * struct iwx_mac_ctx_cmd, 148 bytes: the common part, the four access
 * categories, then the station's data at 100. Every category waits for the
 * channel as a station without QoS does (802.11 DCF): two slots, then 0 to
 * 15 more, up to 1023 after collisions. Zeros would send over other stations.
 */
void iwx_join_mac(const uint8_t mac[6], const struct iwx_join_bss *bss, uint16_t aid,
                  uint32_t action, struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_LONG_GROUP, IWX_MAC_CONTEXT_CMD, 148);
    uint8_t *sta = p + IWX_MAC_AT_STA;
    bool short_ok = is_5ghz(bss->channel);
    uint32_t cck, ofdm, dtim_off;
    unsigned i;

    put32(p + 4, action);
    if (action == IWX_CTXT_REMOVE) return;

    put32(p + 8, MAC_TYPE_BSS_STA);
    memcpy(p + 16, mac, 6);
    memcpy(p + 24, bss->bssid, 6);
    iwx_ack_rates(bss, &cck, &ofdm);
    put32(p + 32, cck);
    put32(p + 36, ofdm);
    if (short_ok || (bss->capability & CAP_SHORT_PREAMBLE)) put32(p + 44, MAC_SHORT_PREAMBLE);
    if (short_ok || (bss->capability & CAP_SHORT_SLOT)) put32(p + 48, MAC_SHORT_SLOT);
    if (bss->ht) {
        put32(p + 56, MAC_QOS_TGN);
        /* Others on the channel may not hear 802.11n: it is announced to them. */
        if (bss->ht_protection == 1u || bss->ht_protection == 3u) {
            put32(p + 40, MAC_HT_PROTECTION | MAC_FAT_PROTECTION);
        }
    }
    put32(p + 52, FILTER_ACCEPT_GRP |
                  (aid == 0 || bss->dtim_period == 0 ? FILTER_IN_BEACON : 0u));
    for (i = 0; i < 4; i++) {
        uint8_t *ac = p + 60 + 8u * ac_fifo[i];

        put16(ac, CW_MIN);
        put16(ac + 2, CW_MAX);
        ac[4] = AIFSN;
        ac[5] = (uint8_t)(1u << ac_fifo[i]);                    /* fifos_mask */
    }

    /* struct iwx_mac_data_sta; the DTIM's time is the beacon's moved on
     * by the beacons still to come before it. */
    if (aid != 0) {
        dtim_off = (uint32_t)bss->dtim_count * bss->interval * TU_US;
        put32(sta, 1);                                          /* is_assoc */
        put32(sta + 4, bss->rstamp + dtim_off);                 /* dtim_time */
        put32(sta + 8, (uint32_t)(bss->tsf + dtim_off));        /* dtim_tsf */
        put32(sta + 12, (uint32_t)((bss->tsf + dtim_off) >> 32));
        put32(sta + 36, aid);
        put32(sta + 40, bss->rstamp);                           /* assoc_beacon_arrive_time */
    }
    put32(sta + 16, bss->interval);                             /* bi */
    put32(sta + 24, (uint32_t)bss->interval * bss->dtim_period);  /* dtim_interval */
    put32(sta + 32, LISTEN_INTERVAL);
}

/* struct iwx_binding_cmd, 28 bytes. */
void iwx_join_binding(const struct iwx_ctl_facts *f, uint8_t channel, uint32_t action,
                      struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_LONG_GROUP, IWX_BINDING_CONTEXT_CMD, 28);

    put32(p + 4, action);
    put32(p + 12, CTXT_INVALID);                                /* macs[1] and [2] */
    put32(p + 16, CTXT_INVALID);
    put32(p + 24, lmac(f, channel));
}

/* struct iwx_add_sta_cmd, 48 bytes; with 802.11n, the bundles the access
 * point takes. */
void iwx_join_station(const struct iwx_join_bss *bss, bool update, struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_LONG_GROUP, IWX_ADD_STA, 48);

    p[0] = update ? 1 : 0;
    if (!update) memcpy(p + 8, bss->bssid, 6);
    if (update && bss->ht) {
        unsigned gap = bss->ht_ampdu >> 2 & 7u;

        put32(p + 20, (uint32_t)(bss->ht_ampdu & 3u) << STA_AGG_SIZE_SHIFT |
                      (gap >= 4u ? (uint32_t)gap << STA_AGG_GAP_SHIFT : 0u));
        put32(p + 24, STA_FAT_EN_MSK | STA_MIMO_EN_MSK | 0xfu << STA_AGG_SIZE_SHIFT |
                      7u << STA_AGG_GAP_SHIFT);
        return;
    }
    put32(p + 24, STA_FAT_EN_MSK | STA_MIMO_EN_MSK);           /* station_flags_msk */
}

/* struct iwx_add_sta_cmd, a modify of the drain flag alone. */
void iwx_join_drain(bool on, struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_LONG_GROUP, IWX_ADD_STA, 48);

    p[0] = 1;
    put32(p + 20, on ? STA_DRAIN_FLOW : 0u);
    put32(p + 24, STA_DRAIN_FLOW);
}

/* struct iwx_rm_sta_cmd, 4 bytes. */
void iwx_join_remove_station(struct iwx_cmd *out)
{
    command(out, IWX_LONG_GROUP, IWX_REMOVE_STA, 4);
}

/* struct iwx_session_prot_cmd, 24 bytes, for an association. */
void iwx_join_protect(uint32_t duration, uint32_t action, struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_MAC_CONF_GROUP, IWX_SESSION_PROTECTION_CMD, 24);

    put32(p + 4, action);
    put32(p + 12, duration);
}

/* struct iwx_sf_cfg_cmd, 92 bytes (`iwx_fill_sf_command`): full on for a
 * network without HT, or off when leaving it. */
void iwx_join_sf(bool full_on, struct iwx_cmd *out)
{
    static const uint32_t associated[10] = { 2016, 320, 2016, 320, 10016, 2016, 2016, 320, 2016, 320 };
    static const uint32_t unassociated[10] = { 400, 160, 400, 160, 400, 160, 400, 160, 400, 160 };
    uint8_t *p = command(out, 0, IWX_REPLY_SF_CFG_CMD, 92);
    const uint32_t *full = full_on ? associated : unassociated;
    unsigned i;

    put32(p, full_on ? SF_FULL_ON : SF_INIT_OFF);
    put32(p + 4, SF_W_MARK_SCAN);
    put32(p + 8, full_on ? SF_W_MARK_LEGACY : SF_W_MARK_MIMO2);
    for (i = 0; i < 10; i++) {
        put32(p + 12 + 4u * i, SF_LONG_DELAY_AGING);
        put32(p + 52 + 4u * i, full[i]);
    }
}

/* struct iwx_mcast_filter_cmd, 12 bytes: every group frame let in. */
void iwx_join_mcast(const struct iwx_join_bss *bss, struct iwx_cmd *out)
{
    uint8_t *p = command(out, 0, IWX_MCAST_FILTER_CMD, 12);

    p[0] = 1;                                                   /* filter_own */
    p[3] = 1;                                                   /* pass_all */
    memcpy(p + 4, bss->bssid, 6);
}

/* struct iwx_mac_power_cmd, 40 bytes, power save off (`iwx_set_pslevel`
 * at level 0): only the keep-alive, three DTIMs or 25 s, in seconds. */
void iwx_join_power(const struct iwx_join_bss *bss, struct iwx_cmd *out)
{
    uint8_t *p = command(out, 0, IWX_MAC_PM_POWER_TABLE, 40);
    uint32_t dtim_ms = (uint32_t)(bss->dtim_period ? bss->dtim_period : 1u) * bss->interval;
    uint32_t keep_alive = 3u * dtim_ms > KEEP_ALIVE_MS ? 3u * dtim_ms : KEEP_ALIVE_MS;

    put16(p + 6, (uint16_t)((keep_alive + 999u) / 1000u));
}

/* `iwx_rs_rval2idx`: a rate's place in the 11g set, or -1. */
static int rate_index(uint8_t rate)
{
    static const uint8_t g[12] = { 2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108 };
    int i;

    for (i = 0; i < 12; i++) {
        if (g[i] == rate) return i;
    }
    return -1;
}

/* struct iwx_tlc_config_cmd_v4, 28 bytes: the firmware's rate scaling over
 * the network's rates, 20 MHz on chain A, as `iwx_rs_init_v4` sets it up
 * for a network without HT. False for a rate the firmware has no index for. */
bool iwx_join_tlc(const struct iwx_join_bss *bss, struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_DATA_PATH_GROUP, IWX_TLC_MNG_CONFIG_CMD, 28);
    uint16_t rates = 0;
    unsigned i;
    int at;

    for (i = 0; i < bss->rate_count; i++) {
        at = rate_index(bss->rates[i] & 0x7fu);
        if (at < 0) return false;
        rates |= (uint16_t)(1u << at);
    }
    p[6] = TLC_CHAIN_A;
    put16(p + 10, rates);
    put16(p + 24, IEEE80211_MAX_LEN);
    if (bss->ht) {
        p[5] = TLC_MODE_HT;
        put16(p + 12, bss->ht_mcs[0]);                          /* one stream, 20 to 80 MHz */
        put16(p + 24, HT_MAX_MPDU);
    }
    return true;
}

/* struct iwx_sec_key_cmd, 80 bytes (`iwx_mld_set_sta_key_cmd`). A removal
 * names the station, the key's id and its flags. A new key sends from
 * packet number 0. */
void iwx_join_key(bool add, bool pairwise, uint8_t index, const uint8_t *key,
                  struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_DATA_PATH_GROUP, IWX_SEC_KEY_CMD, 80);

    put32(p, add ? IWX_CTXT_ADD : IWX_CTXT_REMOVE);
    put32(p + 4, 1u);                                           /* station 0 */
    put32(p + 8, index);
    put32(p + 12, IWX_KEY_FLAG_CCMP | (pairwise ? 0u : IWX_KEY_FLAG_MCAST));
    if (add) memcpy(p + 16, key, 16);
}

/* struct iwx_rx_baid_cfg_cmd: the action, then what it needs. */
void iwx_join_bundles(uint8_t tid, uint16_t first, uint16_t window, struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_DATA_PATH_GROUP, IWX_RX_BAID_CMD, 16);

    put32(p + 4, 1u);                                           /* station 0 */
    p[8] = tid;
    put16(p + 12, first);
    put16(p + 14, window);
}

void iwx_join_no_bundles(uint8_t tid, int id, struct iwx_cmd *out)
{
    uint8_t *p = command(out, IWX_DATA_PATH_GROUP, IWX_RX_BAID_CMD, 16);

    put32(p, BAID_REMOVE);
    put32(p + 4, id >= 0 ? (uint32_t)id : 1u);
    if (id < 0) put32(p + 8, tid);
}

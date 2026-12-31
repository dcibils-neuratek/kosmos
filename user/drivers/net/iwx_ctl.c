/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The AX201's init sequence after alive, as `iwx_run_init_mvm_ucode` and
 * `iwx_init_hw` send it (OpenBSD's `if_iwx.c`). Each command's layout is
 * the struct `if_iwxreg.h` names beside it.
 */

#include <string.h>

#include "iwx_ctl.h"
#include "iwx_join.h"
#include "iwx_scan.h"
#include "iwx_tx.h"

/* IWX_INIT_NVM, for INIT_EXTENDED_CFG_CMD. */
#define INIT_NVM                (1u << 1)
/* IWX_BT_COEX_WIFI */
#define BT_COEX_WIFI            0x3u
/* IWX_SOC_CONFIG_CMD_FLAGS_* and the LTR delay's place in them. */
#define SOC_DISCRETE            (1u << 0)
#define SOC_LTR_SHIFT           2u
#define SOC_LTR_MASK            0xcu
/* IWX_MCC_SOURCE_* */
#define MCC_SOURCE_OLD_FW       0x00u
#define MCC_SOURCE_GET_CURRENT  0x10u
/* IWX_FW_PHY_CFG_TX_CHAIN */
/* IWX_FW_PHY_CFG_TX_CHAIN and _RX_CHAIN */
#define PHY_TX_CHAIN(v)         (((v) >> 16) & 0xfu)
#define PHY_RX_CHAIN(v)         (((v) >> 20) & 0xfu)

#define ADD_STA_SUCCESS         0x1u
#define PROTECT_TU              900u    /* `iwx_auth`'s, with no beacon interval */
/* IWX_NVM_CHANNEL_VALID */
#define CHANNEL_VALID           (1u << 0)
/* IWX_NVM_MAC_SKU_FLAGS_* */
#define SKU_24                  (1u << 0)
#define SKU_52                  (1u << 1)
#define SKU_HT                  (1u << 2)
#define SKU_VHT                 (1u << 3)
#define SKU_HE                  (1u << 4)
#define SKU_MIMO_OFF            (1u << 5)

#define NVM_V3_BYTES            128u
#define NVM_V4_BYTES            468u
#define CHANNELS_V1             51u     /* IWX_NUM_CHANNELS_V1 */

/* `iwx_nvm_channels_8000`: 2.4 GHz, then 5 GHz. The 6 GHz channels the
 * longer list adds are not read, as the AX201 has none. */
static const uint8_t nvm_channels[CHANNELS_V1] = {
    1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14,
    36, 40, 44, 48, 52, 56, 60, 64, 68, 72, 76, 80, 84, 88, 92,
    96, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144,
    149, 153, 157, 161, 165, 169, 173, 177, 181,
};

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

void iwx_ctl_facts(const struct iwx_firmware *f, const struct iwx_device *d,
                   struct iwx_ctl_facts *out)
{
    memset(out, 0, sizeof(*out));
    out->nvm_v4 = iwx_firmware_api(f, IWX_API_REGULATORY_NVM_INFO);
    out->dqa = iwx_firmware_capa(f, IWX_CAPA_DQA_SUPPORT);
    out->lar_capa = iwx_firmware_capa(f, IWX_CAPA_LAR_SUPPORT);
    out->mcc_source = iwx_firmware_api(f, IWX_API_WIFI_MCC_UPDATE) ||
                      iwx_firmware_capa(f, IWX_CAPA_LAR_MULTI_MCC);
    out->mcc_11ax = iwx_firmware_capa(f, IWX_CAPA_MCC_UPDATE_11AX);
    out->phy_sku = f->phy_sku;
    out->integrated = d->integrated;
    out->ltr_delay = d->ltr_delay;
    out->xtal_latency = d->xtal_latency;
    out->reduced_scan_cfg = iwx_firmware_api(f, IWX_API_REDUCED_SCAN_CONFIG);
    out->scan_cfg_v5 = iwx_firmware_cmd_version(f, IWX_LONG_GROUP, IWX_SCAN_CFG_CMD) >= 5;
    out->scan_version = iwx_firmware_cmd_version(f, IWX_LONG_GROUP, IWX_SCAN_REQ_UMAC);
    out->scan_ext_chan = iwx_firmware_api(f, IWX_API_SCAN_EXT_CHAN_VER);
    out->ds_param = iwx_firmware_capa(f, IWX_CAPA_DS_PARAM_SET_IE);
    out->scan_channels = f->scan_channels;
    out->phy_version = iwx_firmware_cmd_version(f, IWX_LONG_GROUP, IWX_PHY_CONTEXT_CMD);
    out->phy_uhb = iwx_firmware_capa(f, IWX_CAPA_ULTRA_HB_CHANNELS);
    out->cdb = iwx_firmware_capa(f, IWX_CAPA_CDB_SUPPORT);
    out->rlc = iwx_firmware_cmd_version(f, IWX_DATA_PATH_GROUP, IWX_RLC_CONFIG_CMD) == 2;
    out->queue_version = iwx_firmware_cmd_version(f, IWX_DATA_PATH_GROUP, IWX_SCD_QUEUE_CONFIG_CMD);
    out->rate_v2 = iwx_firmware_notif_version(f, IWX_LONG_GROUP, IWX_TX_CMD) > 6;
    out->tlc_version = iwx_firmware_cmd_version(f, IWX_DATA_PATH_GROUP, IWX_TLC_MNG_CONFIG_CMD);
    out->sf_offload = iwx_firmware_api(f, IWX_API_SMART_FIFO_OFFLOAD);
    out->baid = iwx_firmware_capa(f, IWX_CAPA_BAID_ML_SUPPORT);
    out->baid_version = iwx_firmware_cmd_version(f, IWX_DATA_PATH_GROUP, IWX_RX_BAID_CMD);
    out->key_version = iwx_firmware_cmd_version(f, IWX_DATA_PATH_GROUP, IWX_SEC_KEY_CMD);
}

uint32_t iwx_tx_chains(const struct iwx_ctl_facts *f, const struct iwx_nvm *n)
{
    uint32_t file = PHY_TX_CHAIN(f->phy_sku);

    return n->tx_chains ? file & n->tx_chains : file;
}

uint32_t iwx_rx_chains(const struct iwx_ctl_facts *f, const struct iwx_nvm *n)
{
    uint32_t file = PHY_RX_CHAIN(f->phy_sku);

    return n->rx_chains ? file & n->rx_chains : file;
}

void iwx_ctl_start(struct iwx_ctl *c, const struct iwx_ctl_facts *facts)
{
    memset(c, 0, sizeof(*c));
    c->facts = *facts;
    c->stage = IWX_CTL_INIT_CFG;
}

const char *iwx_ctl_stage_name(enum iwx_ctl_stage s)
{
    static const char *const names[] = {
        "init config", "NVM access complete", "NVM read", "antennas",
        "Bluetooth coexistence", "SoC configuration", "queues", "power",
        "regulatory domain", "scan configuration", "beacon filter", "ready",
        "scan", "scanning", "PHY context", "RLC", "MAC context", "binding",
        "station", "management queue", "session protection", "joined",
        "station updated", "MAC context associated", "smart FIFO", "multicast filter",
        "power", "MAC power", "rate scaling", "associated", "key", "bundles", "bundles ended",
        "keys removed",
        "smart FIFO off", "beacon filter off", "MAC context disassociated", "session ended",
        "station drained", "queue flushed", "station undrained", "queue removed", "station removed",
        "binding removed", "MAC context removed", "PHY context removed", "failed",
    };

    _Static_assert(sizeof(names) / sizeof(names[0]) == IWX_CTL_FAILED + 1, "a name per stage");
    return (unsigned)s <= IWX_CTL_FAILED ? names[s] : "?";
}

static void fail(struct iwx_ctl *c, const char *why)
{
    c->stage = IWX_CTL_FAILED;
    c->why = why;
}

/* Fills `out` with one command of `length` zeroed payload bytes. */
static uint8_t *command(struct iwx_cmd *out, uint8_t group, uint8_t code, uint16_t length)
{
    memset(out, 0, sizeof(*out));
    out->group = group;
    out->code = code;
    out->length = length;
    return out->payload;
}

/* The stage's command. False for a stage that sends nothing here. */
static bool stage_command(struct iwx_ctl *c, struct iwx_cmd *out)
{
    const struct iwx_ctl_facts *f = &c->facts;
    uint8_t *p, tid;
    uint32_t flags;

    switch (c->stage) {
    case IWX_CTL_INIT_CFG:              /* struct iwx_init_extended_cfg_cmd */
        put32(command(out, IWX_SYSTEM_GROUP, IWX_INIT_EXTENDED_CFG_CMD, 4), INIT_NVM);
        return true;
    case IWX_CTL_NVM_DONE:              /* struct iwx_nvm_access_complete_cmd */
        command(out, IWX_NVM_GROUP, IWX_NVM_ACCESS_COMPLETE, 4);
        return true;
    case IWX_CTL_NVM_INFO:              /* struct iwx_nvm_get_info */
        command(out, IWX_NVM_GROUP, IWX_NVM_GET_INFO, 4);
        return true;
    case IWX_CTL_TX_ANT:                /* struct iwx_tx_ant_cfg_cmd */
        put32(command(out, 0, IWX_TX_ANT_CONFIGURATION_CMD, 4), iwx_tx_chains(f, &c->nvm));
        return true;
    case IWX_CTL_BT:                    /* struct iwx_bt_coex_cmd */
        put32(command(out, 0, IWX_BT_CONFIG, 8), BT_COEX_WIFI);
        return true;
    case IWX_CTL_SOC:                   /* struct iwx_soc_configuration_cmd */
        flags = f->integrated ? (f->ltr_delay << SOC_LTR_SHIFT) & SOC_LTR_MASK : SOC_DISCRETE;
        p = command(out, IWX_SYSTEM_GROUP, IWX_SOC_CONFIGURATION_CMD, 8);
        put32(p, flags);
        put32(p + 4, f->xtal_latency);
        return true;
    case IWX_CTL_DQA:                   /* struct iwx_dqa_enable_cmd, queue 0 */
        if (!f->dqa) return false;
        command(out, IWX_DATA_PATH_GROUP, IWX_DQA_ENABLE_CMD, 4);
        return true;
    case IWX_CTL_POWER:                 /* struct iwx_device_power_cmd, power save off */
        command(out, 0, IWX_POWER_TABLE_CMD, 4);
        return true;
    case IWX_CTL_MCC:                   /* struct iwx_mcc_update_cmd, "ZZ" */
        if (!c->nvm.lar) return false;
        p = command(out, 0, IWX_MCC_UPDATE_CMD, 28);
        put16(p, (uint16_t)('Z' << 8 | 'Z'));
        p[2] = f->mcc_source ? MCC_SOURCE_GET_CURRENT : MCC_SOURCE_OLD_FW;
        return true;
    case IWX_CTL_SCAN_CFG:
        if (!f->reduced_scan_cfg) return false;
        iwx_scan_config(f, &c->nvm, out);
        return true;
    case IWX_CTL_BEACON_FILTER:         /* struct iwx_beacon_filter_cmd, all off */
        command(out, 0, IWX_BEACON_FILTERING_CMD, 60);
        return true;
    case IWX_CTL_SCAN:
        iwx_scan_request(f, &c->nvm, c->mac, c->scan_channel, out);
        return true;
    case IWX_CTL_JOIN_PHY:
        iwx_join_phy(f, &c->nvm, c->bss.channel, IWX_CTXT_ADD, out);
        return true;
    case IWX_CTL_JOIN_RLC:
        if (!f->rlc) return false;
        iwx_join_rlc(f, &c->nvm, out);
        return true;
    case IWX_CTL_JOIN_MAC:
        iwx_join_mac(c->mac, &c->bss, 0, IWX_CTXT_ADD, out);
        return true;
    case IWX_CTL_JOIN_BINDING:
        iwx_join_binding(f, c->bss.channel, IWX_CTXT_ADD, out);
        return true;
    case IWX_CTL_JOIN_STATION:
        iwx_join_station(&c->bss, false, out);
        return true;
    case IWX_CTL_JOIN_QUEUE:
        iwx_tx_queue_add(c->queue_tfds, c->queue_counts, out);
        return true;
    case IWX_CTL_JOIN_PROTECT:
        iwx_join_protect(c->bss.interval ? c->bss.interval * 9u : PROTECT_TU, IWX_CTXT_ADD, out);
        return true;
    case IWX_CTL_ASSOC_STATION:
        iwx_join_station(&c->bss, true, out);
        return true;
    case IWX_CTL_ASSOC_MAC:
        iwx_join_mac(c->mac, &c->bss, c->aid, IWX_CTXT_MODIFY, out);
        return true;
    case IWX_CTL_ASSOC_SF:
    case IWX_CTL_LEAVE_SF:
        if (f->sf_offload) return false;
        iwx_join_sf(c->stage == IWX_CTL_ASSOC_SF, out);
        return true;
    case IWX_CTL_ASSOC_MCAST:
        iwx_join_mcast(&c->bss, out);
        return true;
    case IWX_CTL_ASSOC_POWER:           /* struct iwx_device_power_cmd, power save off */
        command(out, 0, IWX_POWER_TABLE_CMD, 4);
        return true;
    case IWX_CTL_ASSOC_PM:
        iwx_join_power(&c->bss, out);
        return true;
    case IWX_CTL_ASSOC_TLC:
        (void)iwx_join_tlc(&c->bss, out);
        return true;
    case IWX_CTL_KEY:
        iwx_join_key(true, c->key.pairwise, c->key.index, c->key.key, out);
        return true;
    case IWX_CTL_BUNDLES:
        if (c->ba.end) {
            iwx_join_no_bundles(c->ba.tid, f->baid_version == 1 ? (int)c->ba_ids[c->ba.tid] : -1,
                                out);
        } else {
            iwx_join_bundles(c->ba.tid, c->ba.first, c->ba.window, out);
        }
        return true;
    case IWX_CTL_LEAVE_BUNDLES:
        if (c->ba_tids == 0) return false;
        tid = (uint8_t)__builtin_ctz(c->ba_tids);
        iwx_join_no_bundles(tid, f->baid_version == 1 ? (int)c->ba_ids[tid] : -1, out);
        return true;
    case IWX_CTL_LEAVE_KEYS:            /* the pairwise key, then the group keys by id */
        if (c->pairwise_key) {
            iwx_join_key(false, true, 0, NULL, out);
        } else if (c->group_keys) {
            iwx_join_key(false, false, (uint8_t)__builtin_ctz(c->group_keys), NULL, out);
        } else {
            return false;
        }
        return true;
    case IWX_CTL_LEAVE_BEACON_FILTER:   /* struct iwx_beacon_filter_cmd, all off */
        command(out, 0, IWX_BEACON_FILTERING_CMD, 60);
        return true;
    case IWX_CTL_LEAVE_ASSOC:
        iwx_join_mac(c->mac, &c->bss, 0, IWX_CTXT_MODIFY, out);
        return true;
    case IWX_CTL_LEAVE_PROTECT:
        if (!c->protecting) return false;
        iwx_join_protect(0, IWX_CTXT_REMOVE, out);
        return true;
    case IWX_CTL_LEAVE_DRAIN:
    case IWX_CTL_LEAVE_UNDRAIN:
        iwx_join_drain(c->stage == IWX_CTL_LEAVE_DRAIN, out);
        return true;
    case IWX_CTL_LEAVE_FLUSH:
        iwx_tx_flush(out);
        return true;
    case IWX_CTL_LEAVE_QUEUE:
        iwx_tx_queue_remove(out);
        return true;
    case IWX_CTL_LEAVE_STATION:
        iwx_join_remove_station(out);
        return true;
    case IWX_CTL_LEAVE_BINDING:
        iwx_join_binding(f, c->bss.channel, IWX_CTXT_REMOVE, out);
        return true;
    case IWX_CTL_LEAVE_MAC:
        iwx_join_mac(c->mac, &c->bss, 0, IWX_CTXT_REMOVE, out);
        return true;
    case IWX_CTL_LEAVE_PHY:
        iwx_join_phy(f, &c->nvm, c->bss.channel, IWX_CTXT_REMOVE, out);
        return true;
    default:
        return false;
    }
}

/* Where a stage's command is built only to learn whether it has one. */
static struct iwx_cmd scratch;

/* The stage after this one, skipping those with nothing to send. */
static void advance(struct iwx_ctl *c)
{
    c->sent = c->answered = false;
    do {
        c->stage++;
    } while (c->stage != IWX_CTL_READY && c->stage != IWX_CTL_JOINED &&
             c->stage != IWX_CTL_ASSOCIATED && !stage_command(c, &scratch));
}

bool iwx_ctl_next(struct iwx_ctl *c, uint8_t idx, struct iwx_cmd *out)
{
    if (c->sent) return false;
    if (!stage_command(c, out)) return false;
    c->sent = true;
    c->idx = idx;
    return true;
}

/* An answer to the stage's command: its payload checked, the sequence on. */
static void answered(struct iwx_ctl *c, const struct iwx_rx_packet_view *p)
{
    if (c->stage == IWX_CTL_BUNDLES) {
        bool made = !c->ba.end && !(p->group & IWX_CMD_FAILED) && p->payload_length == 4 &&
                    le32(p->payload) < IWX_BAIDS;

        if (c->ba.end) c->ba_tids &= (uint8_t)~(1u << c->ba.tid);
        c->ba.id = made ? le32(p->payload) : IWX_BAID_REFUSED;
        if (made) {
            c->ba_tids |= (uint8_t)(1u << c->ba.tid);
            c->ba_ids[c->ba.tid] = (uint8_t)c->ba.id;
        }
        c->stage = IWX_CTL_ASSOCIATED;
        c->sent = c->answered = false;
        return;
    }
    if (p->group & IWX_CMD_FAILED) {
        fail(c, "the firmware refused a command");
        return;
    }

    if (c->stage == IWX_CTL_NVM_INFO &&
        iwx_nvm_read(p->payload, p->payload_length, c->facts.nvm_v4, &c->nvm) != IWX_OK) {
        fail(c, "the NVM's answer had the wrong size");
        return;
    }
    if (c->stage == IWX_CTL_NVM_INFO && !c->facts.lar_capa) c->nvm.lar = false;

    /* `iwx_send_cmd_pdu_status`: a binding and a station answer a status word. */
    if (c->stage == IWX_CTL_JOIN_BINDING || c->stage == IWX_CTL_JOIN_STATION ||
        c->stage == IWX_CTL_ASSOC_STATION ||
        c->stage == IWX_CTL_LEAVE_DRAIN || c->stage == IWX_CTL_LEAVE_UNDRAIN) {
        uint32_t status = p->payload_length == 4 ? le32(p->payload) : 0xffffffffu;
        bool ok = c->stage == IWX_CTL_JOIN_BINDING ? status == 0
                                                   : (status & 0xffu) == ADD_STA_SUCCESS;

        if (!ok) {
            fail(c, c->stage == IWX_CTL_JOIN_BINDING ? "the firmware refused the binding"
                                                     : "the firmware refused the station");
            return;
        }
    }
    if (c->stage == IWX_CTL_JOIN_QUEUE && !iwx_tx_queue_answer(p->payload, p->payload_length)) {
        fail(c, "the firmware gave the management queue another number");
        return;
    }
    if (c->stage == IWX_CTL_LEAVE_FLUSH && !iwx_tx_flush_answer(p->payload, p->payload_length)) {
        fail(c, "the flush's answer named another station");
        return;
    }

    if (c->stage == IWX_CTL_MCC) {
        if (p->payload_length < 6) {
            fail(c, "the regulatory answer was short");
            return;
        }
        c->mcc = le16(p->payload + 4);
    }

    c->answered = true;

    /* NVM access complete also waits for the init complete notification. */
    if (c->stage == IWX_CTL_NVM_DONE && !c->init_complete) return;
    if (c->stage == IWX_CTL_SCAN) {
        c->stage = IWX_CTL_SCANNING;
        c->sent = c->answered = false;
        return;
    }
    if (c->stage == IWX_CTL_KEY) {
        if (c->key.pairwise) c->pairwise_key = true;
        else c->group_keys |= (uint8_t)(1u << c->key.index);
        memset(&c->key, 0, sizeof(c->key));
        c->stage = IWX_CTL_ASSOCIATED;
        c->sent = c->answered = false;
        return;
    }
    if (c->stage == IWX_CTL_LEAVE_BUNDLES) {
        c->ba_tids &= (uint8_t)(c->ba_tids - 1u);
        if (c->ba_tids) {
            c->sent = c->answered = false;
            return;
        }
    }
    if (c->stage == IWX_CTL_LEAVE_KEYS) {
        if (c->pairwise_key) c->pairwise_key = false;
        else c->group_keys &= (uint8_t)(c->group_keys - 1u);
        if (c->pairwise_key || c->group_keys) {
            c->sent = c->answered = false;
            return;
        }
    }
    if (c->stage == IWX_CTL_JOIN_PROTECT) c->protecting = true;
    if (c->stage == IWX_CTL_LEAVE_PROTECT) c->protecting = false;
    if (c->stage == IWX_CTL_LEAVE_PHY) {
        c->stage = IWX_CTL_READY;
        c->sent = c->answered = false;
        return;
    }
    advance(c);
}

static bool allowed(const struct iwx_nvm *n, uint8_t channel)
{
    unsigned i;

    for (i = 0; i < n->channels; i++) {
        if (n->channel[i] == channel) return true;
    }
    return channel == 0;
}

bool iwx_ctl_scan(struct iwx_ctl *c, const uint8_t mac[6], uint8_t channel)
{
    if (c->stage != IWX_CTL_READY || !allowed(&c->nvm, channel)) return false;
    if (!c->facts.reduced_scan_cfg) {
        fail(c, "the firmware has no reduced scan configuration");
        return false;
    }
    if (c->facts.scan_version == 17) {
        fail(c, "the firmware wants a version 17 scan request, which Kosmos "
                "lacks");
        return false;
    }
    memcpy(c->mac, mac, 6);
    c->scan_channel = channel;
    c->stage = IWX_CTL_SCAN;
    c->sent = c->answered = false;
    return true;
}

bool iwx_ctl_join(struct iwx_ctl *c, const uint8_t mac[6], const struct iwx_join_bss *bss,
                  uint64_t tfds, uint64_t counts)
{
    if (c->stage != IWX_CTL_READY || bss->channel == 0 || !allowed(&c->nvm, bss->channel)) {
        return false;
    }
    if (c->facts.phy_version != 3 && c->facts.phy_version != 4) {
        fail(c, "the firmware wants a PHY context command other than version 3 or 4");
        return false;
    }
    if (c->facts.queue_version != 3 || !c->facts.rate_v2) {
        fail(c, "the firmware wants a queue command other than version 3, or rate words of version 1");
        return false;
    }
    memcpy(c->mac, mac, 6);
    c->bss = *bss;
    c->queue_tfds = tfds;
    c->queue_counts = counts;
    c->stage = IWX_CTL_JOIN_PHY;
    c->sent = c->answered = false;
    return true;
}

bool iwx_ctl_associate(struct iwx_ctl *c, const struct iwx_join_bss *latest, uint16_t aid)
{
    if (c->stage != IWX_CTL_JOINED || aid == 0 || memcmp(latest->bssid, c->bss.bssid, 6) != 0) {
        return false;
    }
    if (c->facts.tlc_version != 4) {
        fail(c, "the firmware wants a rate scaling command other than version 4");
        return false;
    }
    if (!iwx_join_tlc(&c->bss, &scratch)) {
        fail(c, "the network has a rate the firmware's rate scaling cannot name");
        return false;
    }
    c->bss.tsf = latest->tsf;
    c->bss.rstamp = latest->rstamp;
    c->bss.dtim_count = latest->dtim_count;
    c->bss.dtim_period = latest->dtim_period;
    c->aid = aid;
    c->stage = IWX_CTL_ASSOC_STATION;
    c->sent = c->answered = false;
    return true;
}

bool iwx_ctl_key(struct iwx_ctl *c, bool pairwise, uint8_t index, const uint8_t key[16])
{
    if (c->stage != IWX_CTL_ASSOCIATED || index > 3 || (pairwise && index != 0)) return false;
    if (c->facts.key_version != 1) {
        fail(c, "the firmware wants a key command other than version 1");
        return false;
    }
    c->key.pairwise = pairwise;
    c->key.index = index;
    memcpy(c->key.key, key, 16);
    c->stage = IWX_CTL_KEY;
    c->sent = c->answered = false;
    return true;
}

bool iwx_ctl_bundles(struct iwx_ctl *c, uint8_t tid, uint16_t first, uint16_t window)
{
    if (c->stage != IWX_CTL_ASSOCIATED || tid >= sizeof(c->ba_ids)) return false;
    c->ba.tid = tid;
    c->ba.first = first;
    c->ba.window = window;
    c->ba.end = false;
    c->stage = IWX_CTL_BUNDLES;
    c->sent = c->answered = false;
    return true;
}

bool iwx_ctl_no_bundles(struct iwx_ctl *c, uint8_t tid)
{
    if (!iwx_ctl_bundles(c, tid, 0, 0)) return false;
    c->ba.end = true;
    return true;
}

bool iwx_ctl_leave(struct iwx_ctl *c)
{
    if (c->stage == IWX_CTL_ASSOCIATED) {
        c->stage = IWX_CTL_LEAVE_BUNDLES;
    } else if (c->stage == IWX_CTL_JOINED) {
        c->stage = IWX_CTL_LEAVE_PROTECT;
    } else {
        return false;
    }
    c->aid = 0;
    c->sent = c->answered = false;
    if (!stage_command(c, &scratch)) advance(c);
    return true;
}

/* SCAN_COMPLETE_UMAC or the iteration's: OpenBSD's `iwx_endscan` ends the
 * scan at whichever comes first, and the other is ignored. */
static bool scan_complete(struct iwx_ctl *c, const struct iwx_rx_packet_view *p)
{
    if (c->stage != IWX_CTL_SCANNING) return true;
    if (p->payload_length >= 8) {
        c->scan_status = p->code == IWX_SCAN_COMPLETE_UMAC ? p->payload[6] : p->payload[5];
    }
    c->stage = IWX_CTL_READY;
    c->scans++;
    return true;
}

bool iwx_ctl_packet(struct iwx_ctl *c, const struct iwx_rx_packet_view *p)
{
    if (c->stage == IWX_CTL_FAILED) return false;

    if (p->group == 0 && (p->qid & 0x80u) &&
        (p->code == IWX_SCAN_COMPLETE_UMAC || p->code == IWX_SCAN_ITER_COMPLETE_UMAC)) {
        return scan_complete(c, p);
    }

    /* `iwx_rx_pkt`: a successful association session has ended. */
    if (p->group == IWX_MAC_CONF_GROUP && p->code == IWX_SESSION_PROTECTION_NOTIF &&
        (p->qid & 0x80u)) {
        if (p->payload_length >= 16 && le32(p->payload + 4) == 1 && le32(p->payload + 8) == 0 &&
            le32(p->payload + 12) == 0) {
            c->protecting = false;
        }
        return true;
    }

    if (p->group == 0 && p->code == IWX_INIT_COMPLETE_NOTIF && (p->qid & 0x80u)) {
        c->init_complete = true;
        if (c->stage == IWX_CTL_NVM_DONE && c->answered) advance(c);
        return true;
    }

    /* A command's answer comes from the command queue, at its slot. */
    if (!c->sent || (p->qid & 0x80u) || p->qid != 0 || p->idx != c->idx) return false;

    answered(c, p);
    return true;
}

size_t iwx_cmd_bytes(const struct iwx_cmd *c, uint8_t idx, uint8_t qid, uint8_t *out)
{
    out[0] = c->code;
    out[1] = c->group ? c->group : IWX_LONG_GROUP;
    out[2] = idx;
    out[3] = qid;
    put16(out + 4, c->length);
    out[6] = 0;
    out[7] = c->version;
    memcpy(out + IWX_CMD_HEADER, c->payload, c->length);
    return IWX_CMD_HEADER + c->length;
}

/* struct iwx_tfh_tfd: a count, then 25 buffers of a length and an address. */
void iwx_cmd_tfd(uint64_t bus, size_t bytes, uint8_t tfd[IWX_TFD_BYTES])
{
    size_t first = bytes < IWX_FIRST_TB ? bytes : IWX_FIRST_TB;

    memset(tfd, 0, IWX_TFD_BYTES);
    put16(tfd + 2, (uint16_t)first);
    put64(tfd + 4, bus);
    if (bytes > IWX_FIRST_TB) {
        put16(tfd + 12, (uint16_t)(bytes - IWX_FIRST_TB));
        put64(tfd + 14, bus + IWX_FIRST_TB);
        put16(tfd, 2);
    } else {
        put16(tfd, 1);
    }
}

/*
 * struct iwx_nvm_get_info_rsp: general (flags, version, board, addresses),
 * the MAC SKU's flags, the PHY's chains, then the regulatory part, whose
 * channel profile is 51 sixteen-bit words in version 3 and a count and 110
 * words of 32 bits in version 4.
 */
int iwx_nvm_read(const uint8_t *p, uint32_t length, bool v4, struct iwx_nvm *out)
{
    uint32_t sku;
    unsigned i;

    if (length != (v4 ? NVM_V4_BYTES : NVM_V3_BYTES)) return IWX_ERR_MALFORMED;

    memset(out, 0, sizeof(*out));
    out->version = le16(p + 4);
    sku = le32(p + 8);
    out->band_24 = (sku & SKU_24) != 0;
    out->band_52 = (sku & SKU_52) != 0;
    out->ht = (sku & SKU_HT) != 0;
    out->vht = (sku & SKU_VHT) != 0;
    out->he = (sku & SKU_HE) != 0;
    out->mimo_off = (sku & SKU_MIMO_OFF) != 0;
    out->tx_chains = (uint8_t)le32(p + 12);
    out->rx_chains = (uint8_t)le32(p + 16);
    out->lar = le32(p + 20) != 0;

    for (i = 0; i < CHANNELS_V1; i++) {
        uint32_t flags = v4 ? le32(p + 28 + 4 * i) : le16(p + 24 + 2 * i);
        bool band = i < 14 ? out->band_24 : out->band_52;

        if ((flags & CHANNEL_VALID) && band) out->channel[out->channels++] = nvm_channels[i];
    }
    return IWX_OK;
}

void iwx_mac_from_csr(uint32_t word0, uint32_t word1, uint8_t out[6])
{
    out[0] = (uint8_t)(word0 >> 24);
    out[1] = (uint8_t)(word0 >> 16);
    out[2] = (uint8_t)(word0 >> 8);
    out[3] = (uint8_t)word0;
    out[4] = (uint8_t)(word1 >> 8);
    out[5] = (uint8_t)word1;
}

bool iwx_mac_valid(const uint8_t mac[6])
{
    static const uint8_t zero[6], all[6] = { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };

    return memcmp(mac, zero, 6) != 0 && memcmp(mac, all, 6) != 0 && (mac[0] & 1u) == 0;
}

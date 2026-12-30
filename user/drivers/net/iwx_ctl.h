/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_IWX_CTL_H
#define KOSMOS_DRIVERS_NET_IWX_CTL_H

/*
 * The AX201 after it is alive (`docs/wifi.md` W8c and W8d): the commands
 * that make it a controller, in `iwx_run_init_mvm_ucode` and `iwx_init_hw`'s
 * order, a scan once it is ready, and what it answers. No registers and no system calls, so the same code
 * runs against the chip in `iwx.c` and against `iwxsim.c` on the Mac.
 *
 * The driver asks `iwx_ctl_next` for a command, puts it on the command
 * queue, and hands every packet the chip writes back to `iwx_ctl_packet`.
 * One command is in flight at a time, as `iwx_send_cmd` waits for each.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "iwx_decode.h"

/* Groups and commands (`if_iwxreg.h`). */
#define IWX_LONG_GROUP                 0x01u
#define IWX_SYSTEM_GROUP               0x02u
#define IWX_DATA_PATH_GROUP            0x05u
#define IWX_NVM_GROUP                  0x0cu   /* IWX_REGULATORY_AND_NVM_GROUP */

#define IWX_INIT_COMPLETE_NOTIF        0x04u
#define IWX_POWER_TABLE_CMD            0x77u
#define IWX_TX_ANT_CONFIGURATION_CMD   0x98u
#define IWX_BT_CONFIG                  0x9bu
#define IWX_MCC_UPDATE_CMD             0xc8u
#define IWX_SOC_CONFIGURATION_CMD      0x01u   /* system group */
#define IWX_INIT_EXTENDED_CFG_CMD      0x03u   /* system group */
#define IWX_STATISTICS_NOTIFICATION    0x9du
#define IWX_DQA_ENABLE_CMD             0x00u   /* data path group */
#define IWX_BEACON_FILTER_IN_NOTIF     0xf8u   /* data path group */
#define IWX_NVM_ACCESS_COMPLETE        0x00u   /* NVM group */
#define IWX_NVM_GET_INFO               0x02u   /* NVM group */

#define IWX_CMD_FAILED                 0x40u   /* IWX_CMD_FAILED_MSK, in the group byte */
#define IWX_CMD_HEADER                 8u      /* struct iwx_cmd_header_wide */
#define IWX_CMD_PAYLOAD_MAX            2048u   /* the scan request's 1940 bytes */
#define IWX_TFD_BYTES                  256u    /* struct iwx_tfh_tfd */
#define IWX_FIRST_TB                   20u     /* IWX_FIRST_TB_SIZE */

#define IWX_CHANNELS_MAX               110u    /* IWX_NUM_CHANNELS */

/* `IWX_UCODE_TLV_API_*` and `_CAPA_*` the sequence asks about. */
#define IWX_API_WIFI_MCC_UPDATE        9u
#define IWX_API_REGULATORY_NVM_INFO    48u
#define IWX_API_REDUCED_SCAN_CONFIG    56u
#define IWX_API_SCAN_EXT_CHAN_VER      58u
#define IWX_CAPA_LAR_SUPPORT           1u
#define IWX_CAPA_DS_PARAM_SET_IE       9u
#define IWX_CAPA_DQA_SUPPORT           12u
#define IWX_CAPA_LAR_MULTI_MCC         29u
#define IWX_CAPA_MCC_UPDATE_11AX       89u
#define IWX_CAPA_CDB_SUPPORT           40u
#define IWX_CAPA_ULTRA_HB_CHANNELS     48u
#define IWX_API_SMART_FIFO_OFFLOAD     68u
#define IWX_CAPA_BAID_ML_SUPPORT       63u

/* What the firmware and the device table say, read once. */
struct iwx_ctl_facts {
    bool     nvm_v4;            /* the NVM answer carries 110 channels */
    bool     dqa;
    bool     lar_capa;
    bool     mcc_source;        /* MCC_UPDATE takes a source */
    bool     mcc_11ax;          /* MCC_UPDATE's answer is version 4 */
    uint32_t phy_sku;
    bool     integrated;
    uint32_t ltr_delay, xtal_latency;
    bool     reduced_scan_cfg;  /* SCAN_CFG_CMD's short form */
    bool     scan_cfg_v5;       /* ...with no broadcast station */
    unsigned scan_version;      /* SCAN_REQ_UMAC's */
    bool     scan_ext_chan;     /* a channel names its band */
    bool     ds_param;          /* the probe template carries the channel */
    unsigned scan_channels;     /* how many the firmware scans at most */
    unsigned phy_version;       /* PHY_CONTEXT_CMD's: 3 or 4 are written */
    bool     phy_uhb;           /* its channel in the wide form */
    bool     cdb;               /* a 5 GHz channel on the second LMAC */
    bool     rlc;               /* the receive chains in RLC_CONFIG_CMD v2 */
    unsigned queue_version;     /* SCD_QUEUE_CONFIG_CMD's: 3 is written */
    bool     rate_v2;           /* TX_CMD's notification above version 6 */
    unsigned tlc_version;       /* TLC_MNG_CONFIG_CMD's: 4 is written */
    bool     sf_offload;        /* the firmware runs the smart FIFO itself */
    unsigned key_version;       /* SEC_KEY_CMD's: 1 is written */
    bool     baid;              /* RX_BAID_ALLOCATION_CONFIG_CMD is taken */
    unsigned baid_version;      /* ...and its removal is 1's or 2's */
};

/* What NVM_GET_INFO said (`iwx_nvm_get`). */
struct iwx_nvm {
    uint16_t version;
    bool     band_24, band_52, ht, vht, he, mimo_off;
    uint8_t  tx_chains, rx_chains;
    bool     lar;
    unsigned channels;          /* how many of `channel` the NVM allows */
    uint8_t  channel[IWX_CHANNELS_MAX];
};

/* The network to join, from its beacon. */
#define IWX_BSS_RATES_MAX 16u

struct iwx_join_bss {
    uint8_t  bssid[6];
    uint8_t  channel;
    uint16_t interval;          /* the beacon's, in TUs */
    uint16_t capability;
    uint64_t tsf;               /* the beacon's timestamp */
    uint32_t rstamp;            /* when the chip heard it, by its clock */
    uint8_t  dtim_count, dtim_period;
    uint8_t  rates[IWX_BSS_RATES_MAX];   /* 500 kb/s units; 0x80 marks a basic rate */
    uint8_t  rate_count;
    bool     ht;                /* this station asked for 802.11n */
    uint8_t  ht_ampdu;          /* the network's A-MPDU parameters */
    uint8_t  ht_mcs[2];         /* its rates with one stream and with two */
    uint8_t  ht_protection;     /* who else is on the channel (9.4.2.56) */
};

enum iwx_ctl_stage {
    IWX_CTL_INIT_CFG,
    IWX_CTL_NVM_DONE,
    IWX_CTL_NVM_INFO,
    IWX_CTL_TX_ANT,
    IWX_CTL_BT,
    IWX_CTL_SOC,
    IWX_CTL_DQA,
    IWX_CTL_POWER,
    IWX_CTL_MCC,
    IWX_CTL_SCAN_CFG,
    IWX_CTL_BEACON_FILTER,
    IWX_CTL_READY,
    IWX_CTL_SCAN,               /* the scan request is on the queue */
    IWX_CTL_SCANNING,           /* accepted: frames arrive until it completes */
    IWX_CTL_JOIN_PHY,
    IWX_CTL_JOIN_RLC,
    IWX_CTL_JOIN_MAC,
    IWX_CTL_JOIN_BINDING,
    IWX_CTL_JOIN_STATION,
    IWX_CTL_JOIN_QUEUE,
    IWX_CTL_JOIN_PROTECT,
    IWX_CTL_JOINED,             /* the firmware knows the network */
    IWX_CTL_ASSOC_STATION,      /* `iwx_run`'s order */
    IWX_CTL_ASSOC_MAC,
    IWX_CTL_ASSOC_SF,
    IWX_CTL_ASSOC_MCAST,
    IWX_CTL_ASSOC_POWER,
    IWX_CTL_ASSOC_PM,
    IWX_CTL_ASSOC_TLC,
    IWX_CTL_ASSOCIATED,         /* the firmware knows it is associated */
    IWX_CTL_KEY,                /* a key being installed, back to ASSOCIATED */
    IWX_CTL_BUNDLES,            /* an agreement on bundles, back to ASSOCIATED */
    IWX_CTL_LEAVE_BUNDLES,      /* every agreement ended */
    IWX_CTL_LEAVE_KEYS,         /* `iwx_deauth`'s first step: every key removed */
    IWX_CTL_LEAVE_SF,           /* `iwx_run_stop`, then on as from JOINED */
    IWX_CTL_LEAVE_BEACON_FILTER,
    IWX_CTL_LEAVE_ASSOC,
    IWX_CTL_LEAVE_PROTECT,      /* `iwx_deauth`'s order, back to READY */
    IWX_CTL_LEAVE_DRAIN,        /* `iwx_flush_sta`: drained, flushed, undrained */
    IWX_CTL_LEAVE_FLUSH,
    IWX_CTL_LEAVE_UNDRAIN,
    IWX_CTL_LEAVE_QUEUE,
    IWX_CTL_LEAVE_STATION,
    IWX_CTL_LEAVE_BINDING,
    IWX_CTL_LEAVE_MAC,
    IWX_CTL_LEAVE_PHY,
    IWX_CTL_FAILED,
};

struct iwx_ctl {
    struct iwx_ctl_facts facts;
    enum iwx_ctl_stage stage;
    bool     sent;              /* the stage's command is on the queue */
    bool     answered;          /* ...and its answer is in */
    bool     init_complete;     /* INIT_COMPLETE_NOTIF heard */
    uint8_t  idx;               /* the queue slot it went into */
    uint16_t mcc;               /* the country the firmware chose */
    uint8_t  mac[6];            /* the scan's probe template is sent from it */
    uint8_t  scan_channel;      /* the scan's one channel, or 0 for all */
    unsigned scans;             /* scans completed */
    uint8_t  scan_status;       /* the last one's, 1 when it ran to its end */
    struct iwx_join_bss bss;    /* the network being joined */
    uint16_t aid;               /* its association's id, 0 before */
    bool     pairwise_key;      /* the firmware holds the pairwise key */
    uint8_t  group_keys;        /* ...and a group key for each bit's id */
    struct {
        bool    pairwise;
        uint8_t index;
        uint8_t key[16];
    } key;                      /* the key being installed, wiped once in */
    struct {
        uint8_t  tid;
        uint16_t first, window;
        bool     end;           /* ended rather than made */
        uint32_t id;            /* the firmware's number, IWX_BAID_REFUSED if none */
    } ba;                       /* the agreement being made or ended */
    uint8_t  ba_tids;           /* a bit for each made */
    uint8_t  ba_ids[8];
    uint64_t queue_tfds;        /* the management queue's TFDs and byte counts */
    uint64_t queue_counts;
    bool     protecting;        /* the session has not ended */
    struct iwx_nvm nvm;
    const char *why;            /* what failed, when FAILED */
};

/* One command, as the queue carries it. */
struct iwx_cmd {
    uint8_t  group, code, version;
    uint16_t length;
    uint8_t  payload[IWX_CMD_PAYLOAD_MAX];
};

/* The facts the sequence needs, from the file and the device. */
void iwx_ctl_facts(const struct iwx_firmware *f, const struct iwx_device *d,
                   struct iwx_ctl_facts *out);

void iwx_ctl_start(struct iwx_ctl *c, const struct iwx_ctl_facts *facts);

/* The next command to send, put in slot `idx`: false while one is
 * answered, or when nothing is due. */
bool iwx_ctl_next(struct iwx_ctl *c, uint8_t idx, struct iwx_cmd *out);

/* A packet off the receive ring. Returns true if it moved the sequence. */
bool iwx_ctl_packet(struct iwx_ctl *c, const struct iwx_rx_packet_view *p);

/* A scan of `channel`, or of every channel the NVM allows for 0, from
 * READY. False at any other stage, or for a channel the NVM does not allow.
 * It ends at READY again, with `scans` one higher. */
bool iwx_ctl_scan(struct iwx_ctl *c, const uint8_t mac[6], uint8_t channel);

/* The firmware told the network, from READY: PHY, MAC, binding, station,
 * the management queue at `tfds` with its byte counts at `counts`, and
 * session, ending at JOINED. False at any other stage, or for a channel
 * the NVM does not allow. */
bool iwx_ctl_join(struct iwx_ctl *c, const uint8_t mac[6], const struct iwx_join_bss *bss,
                  uint64_t tfds, uint64_t counts);

/* The firmware told the station is associated as `aid`, from JOINED:
 * the station and MAC context updated, the smart FIFO, the multicast
 * filter, power and rate scaling, ending at ASSOCIATED. `latest` is the
 * network's newest beacon, whose time and DTIM the MAC context takes.
 * False at any other stage, or for another network or an `aid` of 0. */
bool iwx_ctl_associate(struct iwx_ctl *c, const struct iwx_join_bss *latest, uint16_t aid);

/* A CCMP key given to the firmware, from ASSOCIATED and back to it: the
 * pairwise key, or the group key with id `index`, 0 to 3. False at any
 * other stage or for another id. */
bool iwx_ctl_key(struct iwx_ctl *c, bool pairwise, uint8_t index, const uint8_t key[16]);

/* Bundles of up to `window` frames agreed on `tid`, from ASSOCIATED and back
 * to it: `ba.id` is then the firmware's number for them, or
 * IWX_BAID_REFUSED. False at any other stage. */
#define IWX_BAID_REFUSED 0xffffffffu
bool iwx_ctl_bundles(struct iwx_ctl *c, uint8_t tid, uint16_t first, uint16_t window);

/* The agreement on `tid` ended, the same way. */
bool iwx_ctl_no_bundles(struct iwx_ctl *c, uint8_t tid);

/* The firmware told to forget the network, from JOINED or ASSOCIATED,
 * its keys first, ending at READY. */
bool iwx_ctl_leave(struct iwx_ctl *c);

/* The antennas the chip may use, the file's narrowed by the NVM's
 * (`iwx_fw_valid_tx_ant` and `_rx_ant`). */
uint32_t iwx_tx_chains(const struct iwx_ctl_facts *f, const struct iwx_nvm *n);
uint32_t iwx_rx_chains(const struct iwx_ctl_facts *f, const struct iwx_nvm *n);

/* How many streams it can receive at once: 1, or 2 with two antennas. */
unsigned iwx_rx_streams(const struct iwx_ctl_facts *f, const struct iwx_nvm *n);

/* The stage's name, for the log. */
const char *iwx_ctl_stage_name(enum iwx_ctl_stage s);

/*
 * A command as the chip reads it: the wide header and the payload into
 * `out`, which needs IWX_CMD_HEADER + length bytes. A command of group 0 is
 * sent in the long group, as firmware from API 50 wants. Returns its size.
 */
size_t iwx_cmd_bytes(const struct iwx_cmd *c, uint8_t idx, uint8_t qid, uint8_t *out);

/* A TFD for a command whose bytes are at `bus`: the first 20 in one
 * buffer, the rest in a second (`iwx_send_cmd`). */
void iwx_cmd_tfd(uint64_t bus, size_t bytes, uint8_t tfd[IWX_TFD_BYTES]);

/* NVM_GET_INFO's answer, version 3 (128 bytes) or 4 (468). */
int iwx_nvm_read(const uint8_t *p, uint32_t length, bool v4, struct iwx_nvm *out);

/* The MAC address from two CSR words, in `iwx_flip_hw_address`'s order. */
void iwx_mac_from_csr(uint32_t word0, uint32_t word1, uint8_t out[6]);

/* False for all zeros, broadcast, or a multicast address. */
bool iwx_mac_valid(const uint8_t mac[6]);

#endif

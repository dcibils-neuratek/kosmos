/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_IWX_SCAN_H
#define KOSMOS_DRIVERS_NET_IWX_SCAN_H

/*
 * The AX201's scan (`docs/wifi.md` W8d): the scan configuration and the
 * UMAC scan request, version 14 as OpenBSD's `iwx_umac_scan_v14` builds it,
 * the received frames the chip hands back with their descriptor, and the
 * networks heard. No registers, so `tools/test_iwxctl.c` holds it on the Mac.
 */

#include <stdbool.h>
#include <stdint.h>

#include "../../servers/wifi/ieee80211.h"
#include "iwx_ctl.h"

#define IWX_SCAN_CFG_CMD               0x0cu   /* long group */
#define IWX_SCAN_REQ_UMAC              0x0du   /* long group */
#define IWX_SCAN_COMPLETE_UMAC         0x0fu
#define IWX_SCAN_ITER_COMPLETE_UMAC    0xb5u
#define IWX_BEACON_FILTERING_CMD       0xd2u
#define IWX_RX_MPDU_CMD                0xc1u

#define IWX_SCAN_REQ_BYTES             1940u   /* struct iwx_scan_req_umac_v14 */
#define IWX_SCAN_CHANNELS_MAX          67u
#define IWX_MPDU_DESC_BYTES            48u     /* IWX_RX_DESC_SIZE_V1 */

/* Where the request's fields are, for the simulator and the test. */
#define IWX_SCAN_AT_FLAGS              8u
#define IWX_SCAN_AT_CHANNEL_COUNT      45u
#define IWX_SCAN_AT_CHANNELS           48u
#define IWX_SCAN_FLAG_FORCE_PASSIVE    (1u << 11)

/* SCAN_CFG_CMD (`iwx_config_umac_scan_reduced`): the chains it may use. */
void iwx_scan_config(const struct iwx_ctl_facts *f, const struct iwx_nvm *n,
                     struct iwx_cmd *out);

/* A passive scan of `channel`, or of every channel the NVM allows for 0;
 * `mac` goes in the probe request's template. */
void iwx_scan_request(const struct iwx_ctl_facts *f, const struct iwx_nvm *n,
                      const uint8_t mac[6], uint8_t channel, struct iwx_cmd *out);

/* A received frame: the 802.11 bytes, the channel, the signal, and when
 * it arrived by the chip's microsecond clock. */
struct iwx_mpdu {
    const uint8_t *frame;
    unsigned length;
    uint8_t  channel;
    int      rssi;               /* dBm */
    uint16_t rate;               /* 100 kb/s units; 0 for a VHT rate or above */
    uint32_t gp2;                /* gp2_on_air_rise */
    uint32_t status;             /* IWX_RX_MPDU_RES_STATUS_* */
    uint32_t reorder;            /* IWX_RX_MPDU_REORDER_*: its place in a bundle */
    bool     again;              /* a later part of an A-MSDU, with the same packet number */
    bool     pad;                /* two bytes follow the header (and CCMP header) */
};

/* An RX_MPDU packet's payload. IWX_ERR_MALFORMED for one cut short, a bad
 * CRC or an overrun, which the chip reports and OpenBSD drops. */
int iwx_mpdu_read(const uint8_t *payload, uint32_t length, struct iwx_mpdu *out);

/* The receive counters of the keys the firmware holds, by TID; a frame
 * without QoS counts as TID 0 (`iwx_ccmp_decap`). */
#define IWX_RX_TIDS 16u

struct iwx_rx_key {
    bool     set;
    uint64_t pn[IWX_RX_TIDS];    /* the newest packet number taken */
};

struct iwx_rx_keys {
    struct iwx_rx_key pairwise;
    struct iwx_rx_key group[4];  /* by key id */
};

/* A key's counters started: at 0 for a pairwise key, at the handshake's
 * receive counter `rsc` for a group key. */
void iwx_rx_key_set(struct iwx_rx_key *k, uint64_t rsc);

/*
 * A heard frame as the station is given it, into `out`: the chip's padding
 * taken out and, for a frame the chip decrypted, its CCMP header too, the
 * Protected bit cleared, and its packet number held against replay. The
 * chip has already removed the MIC. Returns the length, or 0 for a frame
 * to drop: protected under a key not held, not decrypted, replayed, or
 * longer than `room`.
 */
unsigned iwx_rx_open(const struct iwx_mpdu *m, struct iwx_rx_keys *keys, uint8_t *out,
                     unsigned room);

/* What a join needs from a beacon, heard as `m`. */
void iwx_bss_from_beacon(const struct ieee80211_bss *beacon, const struct iwx_mpdu *m,
                         struct iwx_join_bss *out);

/* The networks heard, each once, as their last beacon described them. */
#define IWX_HEARD_MAX 64u

struct iwx_heard {
    struct iwx_join_bss bss[IWX_HEARD_MAX];
    unsigned count;
    unsigned beacons;            /* every beacon and probe response read */
};

/* A network heard: true the first time, false again or when the list is
 * full. Either way a known network's entry is brought up to date. */
bool iwx_heard_add(struct iwx_heard *h, const struct iwx_join_bss *bss);

/* The network with this BSSID, or NULL if it has not been heard. */
const struct iwx_join_bss *iwx_heard_find(const struct iwx_heard *h, const uint8_t bssid[6]);

#endif

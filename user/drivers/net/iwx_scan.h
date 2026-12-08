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
    uint32_t gp2;                /* gp2_on_air_rise */
};

/* An RX_MPDU packet's payload. IWX_ERR_MALFORMED for one cut short, a bad
 * CRC or an overrun, which the chip reports and OpenBSD drops. */
int iwx_mpdu_read(const uint8_t *payload, uint32_t length, struct iwx_mpdu *out);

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

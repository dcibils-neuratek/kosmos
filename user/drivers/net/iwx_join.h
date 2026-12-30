/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_IWX_JOIN_H
#define KOSMOS_DRIVERS_NET_IWX_JOIN_H

/*
 * The commands that tell the AX201's firmware which network to join
 * (`docs/wifi.md` W8f1), in `iwx_auth`'s order: a PHY context on the
 * channel, its RLC, a MAC context for the BSSID, the binding, the station
 * and a session that keeps the radio there. Each layout is the struct
 * OpenBSD's `if_iwxreg.h` names beside it. No registers, so
 * `tools/test_iwxctl.c` holds every byte on the Mac.
 */

#include <stdbool.h>
#include <stdint.h>

#include "iwx_ctl.h"

#define IWX_PHY_CONTEXT_CMD            0x08u
#define IWX_RLC_CONFIG_CMD             0x08u   /* data path group */
#define IWX_ADD_STA                    0x18u
#define IWX_REMOVE_STA                 0x19u
#define IWX_MAC_CONTEXT_CMD            0x28u
#define IWX_BINDING_CONTEXT_CMD        0x2bu
#define IWX_SESSION_PROTECTION_CMD     0x05u   /* MAC configuration group */
#define IWX_SESSION_PROTECTION_NOTIF   0xfbu
#define IWX_MAC_CONF_GROUP             0x03u
#define IWX_MAC_PM_POWER_TABLE         0xa9u
#define IWX_MCAST_FILTER_CMD           0xd0u
#define IWX_REPLY_SF_CFG_CMD           0xd1u
#define IWX_TLC_MNG_CONFIG_CMD         0x0fu   /* data path group */
#define IWX_RX_BAID_CMD                0x16u   /* data path group */
#define IWX_BAIDS                      32u     /* IWX_MAX_BAID */
#define IWX_SEC_KEY_CMD                0x18u   /* data path group */
#define IWX_KEY_FLAG_CCMP              0x02u   /* IWX_SEC_KEY_FLAG_* */
#define IWX_KEY_FLAG_MCAST             0x40u

#define IWX_CTXT_ADD                   1u      /* IWX_FW_CTXT_ACTION_* */
#define IWX_CTXT_MODIFY                2u
#define IWX_CTXT_REMOVE                3u

/* Where the MAC context's station data starts, for the simulator and the test. */
#define IWX_MAC_AT_STA                 100u

/* PHY context 0 on `channel`, 20 MHz wide. */
void iwx_join_phy(const struct iwx_ctl_facts *f, const struct iwx_nvm *n,
                  uint8_t channel, uint32_t action, struct iwx_cmd *out);

/* The receive chains for PHY context 0, for firmware with RLC_CONFIG_CMD v2. */
void iwx_join_rlc(const struct iwx_ctl_facts *f, const struct iwx_nvm *n,
                  struct iwx_cmd *out);

/* MAC context 0, a station of address `mac` in `bss`: associated with
 * `aid`, or not when `aid` is 0. */
void iwx_join_mac(const uint8_t mac[6], const struct iwx_join_bss *bss, uint16_t aid,
                  uint32_t action, struct iwx_cmd *out);

/* MAC context 0 bound to PHY context 0. */
void iwx_join_binding(const struct iwx_ctl_facts *f, uint8_t channel, uint32_t action,
                      struct iwx_cmd *out);

/* Station 0, the access point, added or (`update`) changed. */
void iwx_join_station(const struct iwx_join_bss *bss, bool update, struct iwx_cmd *out);

/* Station 0's frames drained, or no longer (`iwx_drain_sta`). */
void iwx_join_drain(bool on, struct iwx_cmd *out);

/* Station 0 removed. */
void iwx_join_remove_station(struct iwx_cmd *out);

/* Time on the channel for the association, in TUs. */
void iwx_join_protect(uint32_t duration, uint32_t action, struct iwx_cmd *out);

/* The smart FIFO full on once associated, or off when leaving. */
void iwx_join_sf(bool full_on, struct iwx_cmd *out);

/* The multicast filter, letting every group frame of `bss` in. */
void iwx_join_mcast(const struct iwx_join_bss *bss, struct iwx_cmd *out);

/* MAC context 0's power settings, power save off. */
void iwx_join_power(const struct iwx_join_bss *bss, struct iwx_cmd *out);

/* Rate scaling for station 0, TLC_MNG_CONFIG_CMD v4. False for a rate the
 * firmware cannot name. */
bool iwx_join_tlc(const struct iwx_join_bss *bss, struct iwx_cmd *out);

/* A CCMP key for station 0, added or (`add` false) removed: the pairwise
 * key, or the group key with id `index`. `key` is unused for a removal. */
void iwx_join_key(bool add, bool pairwise, uint8_t index, const uint8_t *key,
                  struct iwx_cmd *out);

/* The firmware's two acknowledgement rate masks for the network's basic rates. */
void iwx_ack_rates(const struct iwx_join_bss *bss, uint32_t *cck, uint32_t *ofdm);

/* struct iwx_rx_baid_cfg_cmd, 16 bytes: an agreement on bundles added for a
 * TID, or removed - by its number for version 1, or by its TID at -1. */
void iwx_join_bundles(uint8_t tid, uint16_t first, uint16_t window, struct iwx_cmd *out);
void iwx_join_no_bundles(uint8_t tid, int id, struct iwx_cmd *out);

#endif

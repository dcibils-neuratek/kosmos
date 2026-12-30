/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_IWXSIM_H
#define KOSMOS_DRIVERS_NET_IWXSIM_H

/*
 * The AX201's firmware in software (`docs/wifi.md` W8g): it reads commands
 * as the chip reads them off the command queue and writes its answers and
 * notifications as the chip writes them into a receive buffer. Only the
 * protocol is here. The registers and the DMA can only be proved on a T14.
 *
 * The air is `wifisim`'s, the three networks W7's tests join. A scan request
 * is walked one channel a step (`iwxsim_step`): the channel tuned, a passive
 * dwell of time passed, and every frame heard written back as the chip's
 * RX_MPDU packet, then the scan's two completion notifications.
 *
 * A join's commands (W8f1) are kept as the firmware would hold them, in
 * the order it needs them: a binding before its MAC context, or a station
 * before its binding, is refused. Once the MAC context is there, each step
 * is time on its channel, and the frames its filter lets in are handed
 * back: those to the station, and the network's group frames (W8f2). An
 * association's commands are refused before a station, and rate scaling
 * before the MAC context is associated.
 *
 * Keys (W8f3) are put into the air's radio side, which does CCMP as this
 * chip does: a frame the TX command says to protect is sealed, a protected
 * frame heard is handed back decrypted with its CCMP header, and a data
 * frame sent in the clear once the pairwise key is held is refused.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "iwx_ctl.h"
#include "wifisim.h"

#define IWXSIM_RX_BYTES    4096u        /* one receive buffer */
#define IWXSIM_DWELL_MS    110u         /* a passive scan's, on each channel */
#define IWXSIM_LISTEN_MS   10u          /* a step's time once a network is joined */

struct iwxsim {
    bool     nvm_v4;                    /* answer NVM_GET_INFO at version 4 */
    bool     lar;                       /* the NVM says LAR is on */
    uint8_t  tx_chains;
    uint8_t  refuse_code;               /* a command answered as failed, or 0 */
    uint16_t mcc;                       /* the country it answers MCC_UPDATE with */
    uint32_t strap[2];                  /* the MAC address's two CSR words */

    unsigned commands;                  /* commands read */
    uint8_t  last_group, last_code;
    uint8_t  soc_flags;                 /* what SOC_CONFIGURATION said */
    uint32_t tx_ant;                    /* what TX_ANT_CONFIGURATION said */
    uint32_t scan_tx, scan_rx;          /* what SCAN_CFG_CMD said */
    uint8_t  refuse_status;             /* a binding or station answered with a bad status */

    /* What the join told it. */
    uint8_t  phy_channel;               /* PHY context 0's, 0 when none */
    uint32_t rlc_chains;                /* RLC_CONFIG's receive chain word */
    bool     mac_added;
    uint8_t  node[6], bssid[6];         /* MAC context 0's addresses */
    uint32_t mac_filter;
    bool     bound;
    bool     station;
    uint8_t  station_addr[6];
    uint32_t protect_tu;                /* the session's, 0 when none */
    bool     queue;                     /* the management queue is added */
    uint64_t queue_tfds, queue_counts;  /* where its TFDs and byte counts are */
    bool     draining;                  /* ADD_STA's drain flag */
    unsigned flushes;
    unsigned sent;                      /* frames taken off the queue */
    uint16_t assoc_id;                  /* the MAC context's, 0 when not associated */
    uint32_t dtim_interval;
    uint32_t sf_state;                  /* what SF_CFG said */
    bool     pass_all;                  /* the multicast filter lets every group frame in */
    uint16_t keep_alive;                /* MAC_PM's, in seconds */
    uint16_t tlc_rates;                 /* rate scaling's non-HT rates */
    uint8_t  bundles;                   /* RX_BAID_ALLOCATION's, a bit per TID */
    uint32_t sta_flags;                 /* ADD_STA's, and its mask */
    uint8_t  tlc_mode;
    bool     pairwise_key;              /* SEC_KEY_CMD's keys, put into the air */
    uint8_t  group_keys;                /* a bit per key id */
    unsigned sealed;                    /* frames sent protected */

    /* The scan request being walked. */
    bool     scanning;
    bool     passive;
    uint8_t  channels[67];
    unsigned channel_count, next;
    unsigned scans;                     /* scans completed */
    unsigned frames;                    /* frames handed back */

    struct wifisim air;
    uint64_t now;                       /* milliseconds, the air's clock */
    const char *why;                    /* a command it could not read */

    uint8_t  rx[IWXSIM_RX_BYTES];       /* the packets not yet taken */
    size_t   rx_used;
};

/* A simulated AX201 with two antennas, both bands and LAR, and `wifisim`'s
 * access points started from a fixed seed. */
void iwxsim_init(struct iwxsim *s, bool nvm_v4);

/* A command's bytes, as `iwx_cmd_bytes` wrote them. False if malformed. */
bool iwxsim_command(struct iwxsim *s, const uint8_t *bytes, size_t length);

/* Time passing: the next channel of a scan, or its end; or, joined, time
 * on the channel. False when neither. */
bool iwxsim_step(struct iwxsim *s);

/*
 * The frame at slot `idx` of the management queue, read as the chip reads
 * it: the TFD's buffers, whose addresses here are the driver's own
 * pointers, and `count`, the slot's byte count. A frame that passes goes
 * on the air and is answered with TX_CMD's notification. False, with
 * `why`, for one the chip would not send.
 */
bool iwxsim_transmit(struct iwxsim *s, const uint8_t tfd[IWX_TFD_BYTES], uint16_t count,
                     uint8_t idx);

/* The association's session over, and SESSION_PROTECTION_NOTIF saying so. */
void iwxsim_session_end(struct iwxsim *s);

/* The receive buffer's packets, ended as the chip ends them, and emptied. */
size_t iwxsim_take(struct iwxsim *s, uint8_t out[IWXSIM_RX_BYTES]);

#endif

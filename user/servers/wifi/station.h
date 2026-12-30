/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_WIFI_STATION_H
#define KOSMOS_SERVERS_WIFI_STATION_H

/*
 * **The station's decisions** (`release1.md` R1-3, W3 and W4): what
 * `wifid` does next, given what just happened. Scanning channel by
 * channel, choosing the network to join, authenticating, associating, the
 * four-way handshake on a secured network, and being connected - and every
 * way out of each of them, with the reason kept.
 *
 * **A pure function of events.** `station_step` is handed one event - a
 * request, a frame, a timer's end - and writes what the caller has to do
 * into a `struct station_out`: send this frame, tune that channel, set a
 * timer, install a key, say the link is up or down. It reads no clock,
 * opens no device and sends nothing itself, so the server and the
 * simulated access point (W6) are both built on it, and
 * `tools/test_station.c` walks it through whole connections on the Mac.
 *
 * **Time is the caller's.** Every event carries `now`, in whatever unit
 * the caller counts in, and the durations in `struct station_config` are
 * in the same unit. A timer action carries a deadline; the caller sends
 * `STATION_EV_TIMER` at or after it. A timer event that arrives for a
 * deadline since replaced is ignored, so the caller never has to cancel
 * one.
 */

#include <stdbool.h>
#include <stdint.h>

#include "ieee80211.h"
#include "eapol.h"

enum station_state {
    STATION_IDLE,
    STATION_SCANNING,
    STATION_AUTHENTICATING,
    STATION_ASSOCIATING,
    STATION_HANDSHAKE,
    STATION_CONNECTED,
};

/*
 * Why the station is idle, kept until the next connection is asked for.
 * `station.code` holds the 802.11 status or reason code where there was
 * one.
 */
enum station_reason {
    STATION_REASON_NONE,
    STATION_REASON_USER,              /* asked to disconnect */
    STATION_REASON_NOT_FOUND,         /* no network of that name answered */
    STATION_REASON_NEEDS_PASSWORD,    /* secured, and no passphrase given */
    STATION_REASON_SECURITY_MISMATCH, /* a passphrase given, and it is open */
    STATION_REASON_UNSUPPORTED,       /* WPA3 only, TKIP only, 802.1X ... */
    STATION_REASON_AUTH_REJECTED,     /* code: the status */
    STATION_REASON_AUTH_TIMEOUT,
    STATION_REASON_ASSOC_REJECTED,    /* code: the status */
    STATION_REASON_ASSOC_TIMEOUT,
    STATION_REASON_HANDSHAKE_TIMEOUT, /* no message 1 came */
    STATION_REASON_WRONG_PASSWORD,    /* the handshake failed on its keys */
    STATION_REASON_HANDSHAKE_FAILED,  /* failed otherwise: elements, GTK */
    STATION_REASON_DEAUTHENTICATED,   /* code: the reason */
    STATION_REASON_DISASSOCIATED,     /* code: the reason */
};

enum station_event_kind {
    STATION_EV_SCAN,         /* look, and say what is there */
    STATION_EV_CONNECT,      /* join `ssid`, with `pmk` when `secured` */
    STATION_EV_DISCONNECT,
    STATION_EV_FRAME,        /* a management frame the radio heard */
    STATION_EV_EAPOL,        /* an EAPOL frame from `from` */
    STATION_EV_TIMER,
};

struct station_event {
    enum station_event_kind kind;
    uint64_t       now;

    /* CONNECT. The PMK is PBKDF2 of the passphrase and the SSID, which the
     * caller computes with the Crypto Kit. */
    uint8_t        ssid[IEEE80211_SSID_MAX];
    unsigned       ssid_length;
    bool           secured;
    uint8_t        pmk[EAPOL_PMK];

    /* FRAME and EAPOL: the bytes, and for a frame the signal it came with
     * and the channel the radio was on. */
    const uint8_t *data;
    unsigned       length;
    int            rssi;
    uint8_t        channel;

    /* EAPOL: who sent it, and 32 fresh random bytes for an SNonce. */
    uint8_t        from[IEEE80211_ADDR];
    uint8_t        snonce[EAPOL_NONCE];
};

enum station_action_kind {
    STATION_ACT_TUNE,            /* `channel` */
    STATION_ACT_SEND_MGMT,       /* `slot`: a whole 802.11 frame */
    STATION_ACT_SEND_EAPOL,      /* `slot`: an Ethernet II frame, 888E, for
                                    the driver to send as data */
    STATION_ACT_TIMER,           /* `deadline` */
    STATION_ACT_INSTALL_PAIRWISE,/* `key`, `key_length`, for `addr` */
    STATION_ACT_INSTALL_GROUP,   /* `key`, `key_length`, `key_index`, `rsc` */
    STATION_ACT_LINK_UP,         /* `addr`: the BSSID */
    STATION_ACT_LINK_DOWN,       /* and every key installed is gone */
    STATION_ACT_SCAN_DONE,       /* `station.results` holds what answered */
    STATION_ACT_FAILED,          /* `station.reason` says why */
    STATION_ACT_NEXT,            /* this access point let go: another is tried */
};

struct station_action {
    enum station_action_kind kind;
    unsigned slot;
    uint8_t  channel;
    uint64_t deadline;
    uint8_t  addr[IEEE80211_ADDR];
    uint32_t cipher;
    uint8_t  key[EAPOL_GTK_MAX];
    unsigned key_length;
    uint8_t  key_index;
    uint8_t  rsc[8];
};

#define STATION_ACTIONS_MAX   8u
#define STATION_FRAMES_MAX    2u
#define STATION_FRAME_MAX   512u

#define STATION_SHUNNED_MAX   4u

/*
 * What one step asks for, in order. A send's frame is `frame[slot]`; a
 * step sends at most two - a deauthentication from the old network and a
 * probe for the new one, when a connection is asked for while connected.
 */
struct station_out {
    struct station_action act[STATION_ACTIONS_MAX];
    unsigned count;
    uint8_t  frame[STATION_FRAMES_MAX][STATION_FRAME_MAX];
    unsigned frame_length[STATION_FRAMES_MAX];
    unsigned frames;
};

#define STATION_CHANNELS_MAX  64u
#define STATION_RESULTS_MAX   32u

struct station_config {
    uint8_t  addr[IEEE80211_ADDR];
    uint8_t  rates[IEEE80211_RATES_MAX];
    unsigned rate_count;
    uint8_t  channels[STATION_CHANNELS_MAX];
    unsigned channel_count;
    bool     passive;          /* listen only, never send a probe */
    uint64_t dwell;            /* on each channel while scanning */
    uint64_t auth_timeout;     /* for each try */
    uint64_t assoc_timeout;
    uint64_t handshake_timeout;
    struct ieee80211_ht ht;    /* what the radio can do of 802.11n */
    unsigned tries;            /* authentication and association, each */
};

struct station {
    struct station_config config;
    const struct wpa_crypto *crypto;

    enum station_state  state;
    enum station_reason reason;
    uint16_t            code;

    /* What was asked for. */
    bool     connecting;
    uint8_t  want_ssid[IEEE80211_SSID_MAX];
    unsigned want_ssid_length;
    bool     secured;
    uint8_t  pmk[EAPOL_PMK];

    /* Access points of this name that failed to answer or refused, in this
     * attempt: the others are tried before it is given up. */
    uint8_t  shunned[STATION_SHUNNED_MAX][IEEE80211_ADDR];
    unsigned shunned_count;

    /* Scanning. */
    struct ieee80211_bss results[STATION_RESULTS_MAX];
    unsigned result_count;
    unsigned scan_index;

    /* The network being joined, or joined. */
    struct ieee80211_bss bss;
    uint32_t akm;
    uint8_t  own_rsn[24];
    unsigned own_rsn_length;
    uint16_t aid;
    unsigned tries;
    unsigned msg1s;            /* message 1s answered in this handshake */
    struct eapol_supplicant supplicant;

    uint64_t deadline;         /* 0: no timer the station is waiting on */
    uint16_t sequence;
};

void station_init(struct station *s, const struct station_config *c,
                  const struct wpa_crypto *crypto);

void station_step(struct station *s, const struct station_event *e,
                  struct station_out *out);

/* What a reason is called, for a log line or a test's message. */
const char *station_reason_name(enum station_reason r);

/*
 * How good an access point is to join, for choosing between two. One on
 * 5 GHz heard clearly comes before any on 2.4, however strong: that band is
 * less crowded, and its signal is weaker for the same distance.
 */
#define STATION_CLEAR   (-70)
#define STATION_BAND_5  60
int station_worth(int rssi, unsigned channel);

#endif /* KOSMOS_SERVERS_WIFI_STATION_H */

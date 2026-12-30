/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_WIFIPROTO_H
#define KOSMOS_WIFIPROTO_H

#include <stdint.h>

/*
 * **`/Devices/wifi`**, the station's door (`docs/wifi.md`): what a program
 * may ask `wifid`, as a declared shape both sides compile against
 * (CLAUDE.md, *A server receives exactly what it expects*).
 *
 * **Nothing here waits.** A join takes seconds - a scan, authentication,
 * association, four handshake messages - and a server that held the caller
 * for them would hold everyone behind it. So `JOIN` and `SCAN` answer at
 * once with the state, and the caller asks `STATE` on its own clock; the
 * Network window does it twice a second while it shows a join.
 *
 * Errors are numbers, and the sentence is composed by whoever shows it.
 */

#define WIFI_OP_STATE   1u      /* how it is: off, scanning, joined, why not */
#define WIFI_OP_SCAN    2u      /* look again; the results come with STATE */
#define WIFI_OP_LIST    3u      /* what answered, from entry `arg` */
#define WIFI_OP_JOIN    4u      /* `ssid`, and `passphrase` when it is secured */
#define WIFI_OP_LEAVE   5u
#define WIFI_OP_RADIO   6u      /* `arg` 1: the radio on; 0: off, leaving first */

#define WIFI_OK               0u
#define WIFI_ERR_NO_RADIO     1u    /* no radio, simulated or real */
#define WIFI_ERR_REQUEST      2u    /* an operation or a field it cannot take */
#define WIFI_ERR_PASSPHRASE   3u    /* WPA2's is 8 to 63 characters */
#define WIFI_ERR_OFF          4u    /* a scan or a join while the radio is off */

/* What the station is doing, `station.h`'s states as numbers. */
#define WIFI_STATE_IDLE            0u
#define WIFI_STATE_SCANNING        1u
#define WIFI_STATE_AUTHENTICATING  2u
#define WIFI_STATE_ASSOCIATING     3u
#define WIFI_STATE_HANDSHAKE       4u
#define WIFI_STATE_CONNECTED       5u
#define WIFI_STATE_OFF             6u    /* turned off (`WIFI_OP_RADIO`), not idle */

/* What a network asks for. */
#define WIFI_SECURITY_OPEN    0u
#define WIFI_SECURITY_WPA2    1u
#define WIFI_SECURITY_WPA3    2u    /* WPA3 only: not joined before W5 */
#define WIFI_SECURITY_OTHER   3u    /* WEP, WPA1, 802.1X: not joined */

#define WIFI_SSID_MAX        32u
#define WIFI_PASSPHRASE_MAX  63u
#define WIFI_LIST_PAGE       16u

struct wifi_request {
    uint32_t op;
    uint32_t arg;                       /* LIST: the first entry */
    uint32_t ssid_length;
    uint32_t passphrase_length;         /* 0: an open network */
    uint8_t  ssid[WIFI_SSID_MAX];
    uint8_t  passphrase[WIFI_PASSPHRASE_MAX + 1];
};

struct wifi_network {
    uint8_t  ssid[WIFI_SSID_MAX];
    uint8_t  ssid_length;
    uint8_t  security;                  /* WIFI_SECURITY_* */
    uint8_t  channel;
    int8_t   rssi;                      /* dBm */
    uint8_t  bssid[6];
    uint8_t  flags;                     /* WIFI_NET_* */
    uint8_t  reserved;
};

/* A router offering WPA3 beside WPA2, joined over WPA2 (the Network
 * window's "WPA2/WPA3, joined over WPA2", `docs/wifi.html`). */
#define WIFI_NET_MIXED  1u

struct wifi_reply {
    uint32_t error;                     /* WIFI_OK, or why not */
    uint32_t radio;                     /* 0 none, 1 simulated, 2 a real one */
    uint32_t state;                     /* WIFI_STATE_* */
    uint32_t reason;                    /* station.h's reason, when it stopped */
    uint32_t code;                      /* the router's status or reason code */
    uint32_t scans;                     /* scans finished, since the start */
    uint32_t count;                     /* networks heard in the last scan */
    uint32_t listed;                    /* entries in `list` */
    struct wifi_network joined;         /* the network joined, or being joined */
    uint8_t  address[6];                /* the radio's own */
    uint16_t rate;                      /* the last data frame's, in 100 kb/s; 0 unknown */
    struct wifi_network list[WIFI_LIST_PAGE];
};

/*
 * What the station keeps in a page init holds while it is started again
 * (`docs/restart.md`, step 4): a radio a person turned off, and a network
 * they left, stay so. The networks and their passwords are the keyring's.
 */
struct wifi_kept {
    uint32_t off;                       /* the radio turned off */
    uint32_t left;                      /* no network joined by itself */
};

_Static_assert(sizeof(struct wifi_network) == 44, "wifi_network is 44 bytes");
_Static_assert(sizeof(struct wifi_request) == 112, "wifi_request is 112 bytes");
_Static_assert(sizeof(struct wifi_reply) <= 1024, "a wifi_reply fits a message");

#endif /* KOSMOS_WIFIPROTO_H */

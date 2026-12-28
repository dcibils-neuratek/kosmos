/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_WIFISIM_H
#define KOSMOS_DRIVERS_NET_WIFISIM_H

/*
 * **A radio in software, with access points behind it** (`docs/wifi.md`,
 * W6): what `wifid` and the stack are tested against, because QEMU has no
 * Wi-Fi card. The Wi-Fi driver puts it where a radio would be under
 * `opt/kosmos/wifi=simulated`, as the USB driver puts `btsim` where a
 * Bluetooth adapter would be, so the station, the rings and the stack are
 * the real ones and only the air is pretended.
 *
 * Seen from the driver it is a radio: it is tuned to a channel, it takes
 * 802.11 frames to transmit (`wifisim_send`), and it hands back the frames
 * it heard (`wifisim_take`), each with the signal it came in at. Data
 * frames are 802.11 both ways, as a radio carries them; turning them into
 * Ethernet is the driver's work, as it is with a real radio.
 *
 * **CCMP is done here, as a real radio does it in hardware.** Once the
 * station's keys are installed (`wifisim_install_pairwise`,
 * `wifisim_install_group`), a data frame the driver sends is sealed before
 * it goes on the air and a protected frame heard is opened before it is
 * handed back, with the Crypto Kit's `wpa_ccmp_seal` and `wpa_ccmp_open`
 * and a replay check on the packet number. So the driver sees plain frames
 * and the air carries protected ones, which is the busiest path's shape on
 * a real radio, and `wifisim.air` keeps the last frame the station sent as
 * it went out, for a test to see that it was protected.
 *
 * **Behind the radio, three networks** - one access point with three
 * BSSs, each on its own channel with a fixed locally administered BSSID:
 *
 *   - `Kosmos Open`, open, on channel 1;
 *   - `Kosmos WPA2`, WPA2-Personal with CCMP and the passphrase
 *     `kosmos-wifi`, on channel 6;
 *   - `Kosmos WPA2` again on channel 36, at 5 GHz and weaker, so that a station
 *     choosing the strongest network of a name has a choice to make.
 *
 * The access point beacons on the tuned channel, answers probe requests
 * (to everyone and by name), takes Open System authentication and
 * association, plays the authenticator's half of the four-way handshake
 * and the group key handshake on the Crypto Kit, and sends a station away
 * with reason 15 when message 2's MIC never comes right - which is how a
 * real access point says "wrong password". One station at a time.
 *
 * **Behind the access point, a network of its own**, 10.77.0.0/24 with
 * the access point's side at 10.77.0.1: ARP for that address, a DHCP
 * server that hands out 10.77.0.2 for an hour with 10.77.0.1 as router and
 * resolver, ICMP echo, a resolver that knows `kosmos.test` and answers
 * NXDOMAIN for every other name, and a TCP responder on port 80 that takes
 * one connection at a time and answers `GET /` with a short page. Every
 * other port is refused with a reset.
 *
 * **Time is the caller's**, in milliseconds, handed in with `wifisim_tick`:
 * beacons, the handshake's retries and TCP's retransmissions run off it.
 *
 * No hardware, no system calls and no allocation, and every length in a
 * frame is a claim that is checked before it is believed:
 * `tools/test_wifisim.c` holds it on the Mac against the real station, the
 * real supplicant and the real Crypto Kit, and feeds it frames that end on
 * an unmapped page.
 */

#include <stdbool.h>
#include <stdint.h>

#define WIFISIM_BSS_COUNT        3u
#define WIFISIM_QUEUE           32u    /* frames heard, waiting to be taken */
#define WIFISIM_FRAME_MAX     1600u    /* a 1500-byte packet, sealed, fits */

#define WIFISIM_BEACON_MS      100u
#define WIFISIM_DTIM           3u      /* beacons from one DTIM to the next */
#define WIFISIM_EAPOL_MS      1000u    /* a handshake message's answer */
#define WIFISIM_EAPOL_TRIES      3u    /* each message sent this often */
#define WIFISIM_TCP_MS        1000u    /* a segment's acknowledgement */
#define WIFISIM_TCP_TRIES        5u

#define WIFISIM_PASSPHRASE    "kosmos-wifi"
#define WIFISIM_LEASE_SECONDS 3600u

/* 10.77.0.1, the access point's side, and 10.77.0.2, the one lease. */
#define WIFISIM_ROUTER_IP     0x0A4D0001u
#define WIFISIM_CLIENT_IP     0x0A4D0002u
#define WIFISIM_NETMASK       0xFFFFFF00u
#define WIFISIM_HTTP_PORT     80u

/* What `wifisim_send` answers. */
#define WIFISIM_OK             0
#define WIFISIM_EFRAME        -1   /* not a frame a radio could send */

struct wifisim_bss {
    uint8_t  bssid[6];
    uint8_t  ssid[32];
    unsigned ssid_length;
    uint8_t  channel;
    int      rssi;                 /* dBm, as the radio reports it */
    bool     secured;
    uint8_t  rsn[24];              /* the RSN element whole, when secured */
    unsigned rsn_length;
};

/* Where the one station stands with the access point. */
enum wifisim_client_state {
    WIFISIM_CLIENT_NONE,
    WIFISIM_CLIENT_AUTHENTICATED,
    WIFISIM_CLIENT_ASSOCIATED,     /* an open network: data allowed */
    WIFISIM_CLIENT_MSG1_SENT,
    WIFISIM_CLIENT_MSG3_SENT,
    WIFISIM_CLIENT_KEYED,          /* the four-way handshake done */
    WIFISIM_CLIENT_REKEYING,       /* a group key message 1 out */
};

struct wifisim_client {
    enum wifisim_client_state state;
    unsigned bss;
    uint8_t  addr[6];
    uint16_t aid;
    uint8_t  rsn[257];             /* its association request's element */
    unsigned rsn_length;
    uint64_t replay;               /* the last counter sent */
    uint8_t  anonce[32];
    uint8_t  ptk[48];
    unsigned tries;
    uint64_t deadline;             /* 0: nothing awaited */
    uint64_t tx_pn;
    uint64_t rx_pn;
    bool     rx_pn_set;
    uint8_t  next_gtk[16];
    uint8_t  next_gtk_index;
};

enum wifisim_tcp_state {
    WIFISIM_TCP_LISTEN,
    WIFISIM_TCP_SYN_RECEIVED,
    WIFISIM_TCP_ESTABLISHED,
    WIFISIM_TCP_ANSWERED,          /* the page and our FIN sent */
};

struct wifisim_tcp {
    enum wifisim_tcp_state state;
    uint8_t  peer_mac[6];
    uint32_t peer_ip;
    uint16_t peer_port;
    uint32_t iss, snd_una, snd_nxt, rcv_nxt;
    bool     peer_fin;
    char     request[512];
    unsigned request_length;
    int      answer;               /* 200, 404 or 400, once chosen */
    const char *page;       /* the body, when `answer` is 200 */
    uint64_t deadline;
    unsigned tries;
    unsigned served;               /* connections closed both ways */
    unsigned resets;               /* resets sent */
};

/* A key the station's side of the radio holds, and the newest packet
 * number heard under it. */
struct wifisim_key {
    bool     set;
    uint8_t  key[16];
    uint64_t rx_pn;
    bool     rx_pn_set;
};

struct wifisim {
    struct wifisim_bss bss[WIFISIM_BSS_COUNT];
    uint8_t  pmk[32];              /* `Kosmos WPA2`'s, both BSSs */
    uint8_t  gtk[16];
    uint8_t  gtk_index;            /* 1 or 2 */
    uint64_t gtk_pn;

    uint8_t  seed[32];
    uint64_t drawn;

    uint8_t  radio[6];             /* the address the radio listens for */
    uint8_t  channel;              /* tuned; 0 before the first tune */
    uint64_t now;
    uint64_t next_beacon;
    uint16_t sequence;
    uint16_t ip_id;

    struct wifisim_client client;
    struct wifisim_tcp    tcp;
    bool     leased;               /* a DHCPACK has gone out */

    /* The station's side of the radio. */
    struct wifisim_key pairwise;
    struct wifisim_key group[4];
    uint64_t tx_pn;
    /* The last frame taken, if it was protected: its packet number and
     * key id, for a radio that hands frames back with their CCMP header. */
    bool     taken_sealed;
    uint64_t taken_pn;
    uint8_t  taken_key_id;

    /* What was heard, oldest first. */
    uint8_t  queue[WIFISIM_QUEUE][WIFISIM_FRAME_MAX];
    uint16_t length[WIFISIM_QUEUE];
    int8_t   rssi[WIFISIM_QUEUE];
    uint8_t  on[WIFISIM_QUEUE];    /* the channel it was sent on */
    unsigned head, count;

    /* The last frame the station sent, as it went on the air. */
    uint8_t  air[WIFISIM_FRAME_MAX];
    unsigned air_length;

    /* Working room, so that no path puts a frame on the stack. */
    uint8_t  rx[WIFISIM_FRAME_MAX + 16];
    uint8_t  tx[WIFISIM_FRAME_MAX + 16];

    /* Counted, for a test and for a log line. */
    unsigned dropped;              /* heard with no room in the queue */
    unsigned refused;              /* malformed, or not for anyone here */
    unsigned sealed, opened;       /* CCMP, both sides together */
    unsigned ccmp_failures;        /* a MIC that did not match */
    unsigned replays;              /* a packet number not newer */
    unsigned mic_failures;         /* EAPOL-Key MICs the access point refused */
    unsigned deauths;              /* sent by the access point */
    uint16_t last_deauth_reason;
    unsigned handshakes;           /* four-way handshakes completed */
    unsigned rekeys;               /* group key handshakes completed */
};

/*
 * Starts the radio and its access point. `seed` makes the ANonces, the
 * GTKs and TCP's initial sequence numbers; the driver draws it from
 * `SYS_ENTROPY`, a test passes a fixed one. Computes `Kosmos WPA2`'s PMK,
 * PBKDF2's 4096 rounds, once.
 */
void wifisim_start(struct wifisim *s, const uint8_t seed[32]);

/* The radio's own address, which the station sends from. */
void wifisim_address(uint8_t out[6]);

void wifisim_tune(struct wifisim *s, uint8_t channel);

/*
 * A frame for the radio to transmit, an 802.11 frame from its frame
 * control. A data frame is sealed under the pairwise key when one is
 * installed. The access points on the tuned channel hear it, and their
 * answers are queued. `WIFISIM_EFRAME` for a frame shorter than its own
 * header or longer than `WIFISIM_FRAME_MAX`; what an access point refuses
 * in a frame that went out is counted in `refused`.
 */
int wifisim_send(struct wifisim *s, const uint8_t *frame, unsigned length);

/* The rate its data frames are said to go at, in 100 kb/s units. */
#define WIFISIM_RATE 540u

/*
 * The next frame heard into `out`, opened when it was protected, and the
 * signal it came at into `*rssi`; its length, or 0 when there is none.
 * Frames sent on a channel since tuned away from, addressed to another
 * station, or protected under a key the radio does not hold are dropped
 * on the way, as a radio drops them. `room` at least `WIFISIM_FRAME_MAX`.
 */
unsigned wifisim_take(struct wifisim *s, uint8_t *out, unsigned room,
                      int *rssi);

/* The time, in milliseconds: beacons and every retry and timeout. */
void wifisim_tick(struct wifisim *s, uint64_t now);

/*
 * The station's keys, as `wifid` installs them on a radio: the TK of the
 * PTK for unicast, and the GTK at its index with the receive counter
 * message 3 named. Only CCMP-128: false for a key that is not 16 bytes or
 * an index outside 0 to 3. `wifisim_clear_keys` is a link that went down.
 */
bool wifisim_install_pairwise(struct wifisim *s, const uint8_t tk[16]);
bool wifisim_install_group(struct wifisim *s, unsigned index,
                           const uint8_t *key, unsigned length,
                           const uint8_t rsc[8]);
void wifisim_clear_keys(struct wifisim *s);

/*
 * The access point hands out a new group key with the group key
 * handshake, as it does on its rekey interval. False when no station has
 * finished a four-way handshake.
 */
bool wifisim_rekey(struct wifisim *s);

#endif /* KOSMOS_DRIVERS_NET_WIFISIM_H */

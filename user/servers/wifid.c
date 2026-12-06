/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **wifid, the Wi-Fi station** (`docs/wifi.md`, W3, W4 and W6): the
 * station's decisions (`wifi/station.c`), the supplicant (`wifi/eapol.c`)
 * and the frames (`wifi/ieee80211.c`) put in a process, with a radio under
 * them and two doors over them.
 *
 *   - `/Devices/wifi` (`wifiproto.h`): the state, a scan, the networks
 *     heard, join and leave. **Nothing there waits**: a join is seconds of
 *     frames, so JOIN answers at once with the state and the caller asks
 *     STATE again on its own clock.
 *   - The stack's wire (`ethproto.h`, `ethring.h`), the same door e1000
 *     and the USB adapter offer. It says there is an adapter only while
 *     the station is joined, so `net.c`, which asks its wires in order and
 *     again while none has answered, takes the radio when there is a
 *     network and a cable first when there is one.
 *
 * **The radio is wifisim for now**, in this process where a driver's ring
 * will be (W7): `opt/kosmos/wifi=simulated`. It is tuned, handed frames
 * and asked for what it heard, and it does CCMP the way a real radio's
 * hardware does, so this file sees plain frames either way.
 *
 * **Data frames go through here** while the radio is in this process:
 * the stack's Ethernet frame becomes an 802.11 one on the way out and back
 * on the way in. With a real radio that moves into its driver and this
 * process sees only management and EAPOL frames (`docs/wifi.md`, *Data: a
 * region or a message*).
 *
 * One thread. It waits on both endpoints at once, and with a deadline
 * while something is under way - a scan, a join, a link up - because
 * wifisim's beacons, its handshake's retries and its TCP's retransmissions
 * run off the time it is given. Idle and alone it waits for a caller.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "ethproto.h"
#include "ethring.h"
#include "wifiproto.h"
#include "../init/say.h"
#include "../kits/crypto/wpa.h"
#include "../drivers/net/wifisim.h"
#include "wifi/ieee80211.h"
#include "wifi/eapol.h"
#include "wifi/station.h"

#define ETHERTYPE_EAPOL  0x888Eu
#define FRAME_MAX        2048u
#define BUSY_MS          20u        /* the deadline while something runs */

static long console = -1;
static long control = -1;           /* /Devices/wifi */
static long frames = -1;            /* the stack's wire */

static struct wifisim sim;
static struct station station;

/*
 * **What the last full scan heard**, which is what LIST and a state's count
 * answer. A join scans for its one network, and the station's results then
 * hold that network alone; Network's page, reading them, dropped every
 * other row for the seconds of the join (`testing.md` 18.1190). So a scan
 * made while joining leaves this as it was.
 */
static struct ieee80211_bss listed_bss[STATION_RESULTS_MAX];
static unsigned listed_count;
static struct station_out out;

static struct {
    uint64_t hz;                    /* the counter's */
    uint64_t tick_hz;               /* the scheduler's */
    uint64_t timer;                 /* the station's deadline, ms; 0 none */
    bool     joined;
    bool     off;                   /* turned off by WIFI_OP_RADIO */
    bool     radio;                 /* a radio was asked for: wifisim, until W7 */
    uint8_t  bssid[6];
    uint16_t sequence;              /* data frames out */
    uint32_t scans;
    struct eth_ring *ring;
    long     ring_cap;
    unsigned in, out, dropped;      /* data frames, for a log line */
} w;

/* Frames are built and read here, never on the stack. */
static uint8_t heard[WIFISIM_FRAME_MAX];
static uint8_t ether[FRAME_MAX];
static uint8_t air[FRAME_MAX];

/*-------------------------------------------------------------- crypto */

/*
 * `eapol.h`'s crypto, the Crypto Kit's `wpa.c` under it. Only the PSK AKM
 * with SHA-1 is joined before WPA3 (W5), and the station refuses the
 * others before a handshake starts, so `sha256` is never asked for here.
 */
static void c_ptk(const uint8_t pmk[EAPOL_PMK], const uint8_t aa[6],
                  const uint8_t spa[6], const uint8_t anonce[EAPOL_NONCE],
                  const uint8_t snonce[EAPOL_NONCE], bool sha256,
                  uint8_t ptk[EAPOL_PTK])
{
    (void)sha256;
    wpa_ptk(pmk, aa, spa, anonce, snonce, ptk, EAPOL_PTK);
}

static void c_mic_sha1(const uint8_t kck[16], const uint8_t *data,
                       unsigned length, uint8_t mic[EAPOL_MIC])
{
    wpa_mic_sha1(kck, data, length, mic);
}

static void c_mic_cmac(const uint8_t kck[16], const uint8_t *data,
                       unsigned length, uint8_t mic[EAPOL_MIC])
{
    wpa_mic_cmac(kck, data, length, mic);
}

static bool c_unwrap(const uint8_t kek[16], const uint8_t *in,
                     unsigned in_length, uint8_t *outp)
{
    return aes_key_unwrap(kek, 16, in, in_length, outp) == 0;
}

static const struct wpa_crypto crypto = {
    .ptk = c_ptk, .mic_sha1 = c_mic_sha1, .mic_cmac = c_mic_cmac,
    .unwrap = c_unwrap,
};

/*---------------------------------------------------------------- time */

static uint64_t now_ms(void)
{
    uint64_t per_ms = w.hz / 1000u;

    return kosmos_ticks() / (per_ms == 0 ? 1u : per_ms);
}

/*--------------------------------------------------------------- radio */

static void put_mac(struct say_line *line, const uint8_t *mac)
{
    unsigned i;

    for (i = 0; i < 6u; i++) {
        if (i != 0) {
            say_text(line, ":");
        }

        say_hex(line, mac[i], 2);
    }
}

static void say_ssid(struct say_line *line, const uint8_t *ssid, unsigned n)
{
    char text[IEEE80211_SSID_MAX + 1];
    unsigned i;

    for (i = 0; i < n && i < IEEE80211_SSID_MAX; i++) {
        text[i] = (ssid[i] >= 0x20 && ssid[i] < 0x7F) ? (char)ssid[i] : '?';
    }

    text[i] = 0;
    say_text(line, text);
}

/* An Ethernet frame to the stack, when it holds the ring. */
static void to_stack(const uint8_t *frame, unsigned length)
{
    uint32_t write, read;

    if (w.ring == NULL || length > ETH_RING_SLOT) {
        w.dropped++;
        return;
    }

    write = w.ring->in_write;
    read = eth_ring_acquire(&w.ring->in_read);

    if (eth_ring_space(write, read) == 0) {
        w.dropped++;
        return;
    }

    memcpy(eth_ring_in(w.ring, write), frame, length);
    w.ring->in_length[write % ETH_RING_SLOTS] = length;
    eth_ring_publish(&w.ring->in_write, write + 1u);
    w.in++;
    (void)kosmos_net_wake();
}

/* An Ethernet frame onto the air, as a data frame to the access point. */
static bool to_air(const uint8_t *frame, unsigned length)
{
    unsigned n;

    if (!w.joined) {
        return false;
    }

    n = ieee80211_from_ethernet(air, sizeof(air), frame, length, w.bssid,
                                w.sequence++);

    return n != 0 && wifisim_send(&sim, air, n) == WIFISIM_OK;
}

/*
 * What the station asked for, in order. A send only queues the answer in
 * the radio; `pump` hands those to the station after every action here
 * has been done, so the station is never stepped from inside its own step.
 */
static void act(void)
{
    unsigned i;
    struct say_line line;

    for (i = 0; i < out.count; i++) {
        const struct station_action *a = &out.act[i];

        switch (a->kind) {
        case STATION_ACT_TUNE:
            wifisim_tune(&sim, a->channel);
            break;

        case STATION_ACT_SEND_MGMT:
            if (a->slot < out.frames) {
                (void)wifisim_send(&sim, out.frame[a->slot],
                                   out.frame_length[a->slot]);
            }
            break;

        case STATION_ACT_SEND_EAPOL:
            if (a->slot < out.frames) {
                unsigned n = ieee80211_from_ethernet(
                    air, sizeof(air), out.frame[a->slot],
                    out.frame_length[a->slot], station.bss.bssid,
                    w.sequence++);

                if (n != 0) {
                    (void)wifisim_send(&sim, air, n);
                }
            }
            break;

        case STATION_ACT_TIMER:
            w.timer = a->deadline;
            break;

        case STATION_ACT_INSTALL_PAIRWISE:
            (void)wifisim_install_pairwise(&sim, a->key);
            break;

        case STATION_ACT_INSTALL_GROUP:
            (void)wifisim_install_group(&sim, a->key_index, a->key,
                                        a->key_length, a->rsc);
            break;

        case STATION_ACT_LINK_UP:
            w.joined = true;
            memcpy(w.bssid, a->addr, 6);

            if (w.ring != NULL) {
                w.ring->link = ETH_LINK_UP;
            }

            say_begin(&line);
            say_text(&line, "wifid: joined ");
            say_ssid(&line, station.bss.ssid, station.bss.ssid_length);
            say_text(&line, " (");
            put_mac(&line, a->addr);
            say_text(&line, ", channel ");
            say_dec(&line, station.bss.channel);
            say_text(&line, station.secured ? ", WPA2)" : ", open)");
            say_send(console, &line);
            break;

        case STATION_ACT_LINK_DOWN:
            w.joined = false;
            wifisim_clear_keys(&sim);

            if (w.ring != NULL) {
                w.ring->link = ETH_LINK_DOWN;
            }

            break;

        case STATION_ACT_SCAN_DONE:
            w.scans++;

            if (!station.connecting || listed_count == 0) {
                listed_count = station.result_count < STATION_RESULTS_MAX
                               ? station.result_count : STATION_RESULTS_MAX;
                memcpy(listed_bss, station.results,
                       listed_count * sizeof(listed_bss[0]));
            }

            say_begin(&line);
            say_text(&line, "wifid: a scan heard ");
            say_dec(&line, station.result_count);
            say_text(&line, station.result_count == 1 ? " network" : " networks");
            say_send(console, &line);
            break;

        case STATION_ACT_FAILED:
            say_begin(&line);
            say_text(&line, "wifid: not joined: ");
            say_text(&line, station_reason_name(station.reason));

            if (station.code != 0) {
                say_text(&line, ", code ");
                say_dec(&line, station.code);
            }

            say_send(console, &line);
            break;
        }
    }

    out.count = 0;
    out.frames = 0;
}

static void step(const struct station_event *e)
{
    memset(&out, 0, sizeof(out));
    station_step(&station, e, &out);
    act();
}

/*
 * Everything the radio heard, each to whoever it is for: management to the
 * station, EAPOL to the station as a supplicant's frame, every other data
 * frame to the stack as Ethernet.
 */
static void pump(void)
{
    unsigned length;
    int rssi = 0;

    while ((length = wifisim_take(&sim, heard, sizeof(heard), &rssi)) != 0) {
        struct ieee80211_hdr h;
        unsigned eth_length = 0;

        if (ieee80211_parse_header(heard, length, &h) != 0) {
            continue;
        }

        if (h.type == 0u) {
            struct station_event e;

            memset(&e, 0, sizeof(e));
            e.kind = STATION_EV_FRAME;
            e.now = now_ms();
            e.data = heard;
            e.length = length;
            e.rssi = rssi;
            e.channel = sim.channel;
            step(&e);
            continue;
        }

        if (h.type != 2u
            || ieee80211_to_ethernet(ether, sizeof(ether), heard, length,
                                     &eth_length) != 0
            || eth_length < 14u) {
            continue;
        }

        if (((unsigned)ether[12] << 8 | ether[13]) == ETHERTYPE_EAPOL) {
            struct station_event e;

            memset(&e, 0, sizeof(e));
            e.kind = STATION_EV_EAPOL;
            e.now = now_ms();
            e.data = ether + 14;
            e.length = eth_length - 14u;
            memcpy(e.from, ether + 6, 6);
            (void)kosmos_entropy(e.snonce, sizeof(e.snonce));
            step(&e);
            continue;
        }

        if (w.joined) {
            to_stack(ether, eth_length);
        }
    }
}

/* Time passes: the radio's, then the station's timer when it is due. */
static void tick(void)
{
    uint64_t now = now_ms();

    wifisim_tick(&sim, now);
    pump();

    if (w.timer != 0 && now >= w.timer) {
        struct station_event e;

        memset(&e, 0, sizeof(e));
        e.kind = STATION_EV_TIMER;
        e.now = now;
        w.timer = 0;
        step(&e);
        pump();
    }
}

/*------------------------------------------------------- /Devices/wifi */

static uint8_t security_of(const struct ieee80211_bss *b)
{
    if (b->rsn.present) {
        if (ieee80211_rsn_has_akm(&b->rsn, IEEE80211_AKM_PSK)
            && ieee80211_rsn_has_pairwise(&b->rsn, IEEE80211_CIPHER_CCMP)) {
            return WIFI_SECURITY_WPA2;
        }

        return ieee80211_rsn_has_akm(&b->rsn, IEEE80211_AKM_SAE)
               ? WIFI_SECURITY_WPA3 : WIFI_SECURITY_OTHER;
    }

    return (b->wpa1 || (b->capability & 0x0010u) != 0)
           ? WIFI_SECURITY_OTHER : WIFI_SECURITY_OPEN;
}

static void network_of(const struct ieee80211_bss *b, struct wifi_network *n)
{
    memset(n, 0, sizeof(*n));
    n->ssid_length = b->ssid_length > WIFI_SSID_MAX ? WIFI_SSID_MAX
                                                     : b->ssid_length;
    memcpy(n->ssid, b->ssid, n->ssid_length);
    n->security = security_of(b);
    if (n->security == WIFI_SECURITY_WPA2
        && ieee80211_rsn_has_akm(&b->rsn, IEEE80211_AKM_SAE)) {
        n->flags |= WIFI_NET_MIXED;
    }
    n->channel = b->channel;
    n->rssi = (int8_t)(b->rssi < -128 ? -128 : b->rssi > 0 ? 0 : b->rssi);
    memcpy(n->bssid, b->bssid, 6);
}

/* The results, strongest first: their places, sorted, never the results. */
static unsigned ranked(unsigned order[STATION_RESULTS_MAX])
{
    unsigned n = listed_count;
    unsigned i, j;

    for (i = 0; i < n; i++) {
        order[i] = i;
    }

    for (i = 1; i < n; i++) {
        unsigned at = order[i];

        for (j = i; j > 0 && listed_bss[order[j - 1]].rssi
                             < listed_bss[at].rssi; j--) {
            order[j] = order[j - 1];
        }

        order[j] = at;
    }

    return n;
}

static void state_into(struct wifi_reply *r)
{
    /* Simulated when it was asked for, until W7; otherwise none, so a
     * window does not offer Wi-Fi on a machine without it (quick settings'
     * tile). The station still answers, as it always has. */
    r->radio = w.radio ? 1u : 0u;
    r->state = w.off ? WIFI_STATE_OFF : (uint32_t)station.state;
    r->reason = (uint32_t)station.reason;
    r->code = station.code;
    r->scans = w.scans;
    r->count = listed_count;

    if (station.state != STATION_IDLE && station.state != STATION_SCANNING) {
        network_of(&station.bss, &r->joined);
    }

    wifisim_address(r->address);
}

static void join(const struct wifi_request *q, struct wifi_reply *r)
{
    struct station_event e;

    if (q->ssid_length == 0 || q->ssid_length > WIFI_SSID_MAX
        || q->passphrase_length > WIFI_PASSPHRASE_MAX) {
        r->error = WIFI_ERR_REQUEST;
        return;
    }

    memset(&e, 0, sizeof(e));
    e.kind = STATION_EV_CONNECT;
    memcpy(e.ssid, q->ssid, q->ssid_length);
    e.ssid_length = q->ssid_length;
    e.secured = q->passphrase_length != 0;

    /* PBKDF2's 4096 rounds, here and once a join, which is the price of a
     * passphrase; the station is handed only the key it makes. */
    if (e.secured && wpa_pmk((const char *)q->passphrase, q->passphrase_length,
                             q->ssid, q->ssid_length, e.pmk) != 0) {
        r->error = WIFI_ERR_PASSPHRASE;
        return;
    }

    e.now = now_ms();
    step(&e);
    memset(e.pmk, 0, sizeof(e.pmk));
    pump();
}

static void answer_control(const struct message *msg, uint64_t sender)
{
    static struct wifi_reply r;
    struct wifi_request q;
    struct message rep;
    unsigned listed = 0;

    memset(&r, 0, sizeof(r));
    memset(&q, 0, sizeof(q));

    if (msg->length < offsetof(struct wifi_request, ssid)
        || msg->length > sizeof(q)) {
        r.error = WIFI_ERR_REQUEST;
    } else {
        memcpy(&q, msg->data, msg->length);
    }

    if (r.error == WIFI_OK) {
        switch (q.op) {
        case WIFI_OP_STATE:
            break;

        case WIFI_OP_SCAN: {
            struct station_event e;

            if (w.off) {
                r.error = WIFI_ERR_OFF;
                break;
            }

            memset(&e, 0, sizeof(e));
            e.kind = STATION_EV_SCAN;
            e.now = now_ms();
            step(&e);
            pump();
            break;
        }

        case WIFI_OP_LIST: {
            unsigned order[STATION_RESULTS_MAX];
            unsigned n = ranked(order), i;

            for (i = q.arg; i < n && listed < WIFI_LIST_PAGE; i++) {
                network_of(&listed_bss[order[i]], &r.list[listed++]);
            }
            break;
        }

        case WIFI_OP_JOIN:
            if (w.off) {
                r.error = WIFI_ERR_OFF;
            } else {
                join(&q, &r);
            }
            break;

        /*
         * **The radio off, and on** (`docs/quicksettings.md` Q2): quick
         * settings' tile and Network's switch. Off leaves the network
         * first, as LEAVE does, and then a scan or a join is refused until
         * it is on again; the state says "off" rather than idle, so a
         * window can tell a radio turned off from one not joined. With
         * wifisim the radio is this process's, so off is a flag; with a
         * real one (W7) it is the driver told to power down.
         */
        case WIFI_OP_RADIO:
            if (q.arg > 1u) {
                r.error = WIFI_ERR_REQUEST;
            } else if (q.arg == 0u && !w.off) {
                struct station_event e;

                if (station.state != STATION_IDLE) {
                    memset(&e, 0, sizeof(e));
                    e.kind = STATION_EV_DISCONNECT;
                    e.now = now_ms();
                    step(&e);
                    pump();
                }

                w.off = true;
                say(console, "wifid: the radio off");
            } else if (q.arg == 1u && w.off) {
                w.off = false;
                say(console, "wifid: the radio on");
            }
            break;

        case WIFI_OP_LEAVE: {
            struct station_event e;

            memset(&e, 0, sizeof(e));
            e.kind = STATION_EV_DISCONNECT;
            e.now = now_ms();
            step(&e);
            pump();
            break;
        }

        default:
            r.error = WIFI_ERR_REQUEST;
            break;
        }
    }

    state_into(&r);
    r.listed = listed;

    memset(&rep, 0, sizeof(rep));
    rep.tag = msg->tag;
    rep.length = (uint32_t)(offsetof(struct wifi_reply, list)
                            + listed * sizeof(struct wifi_network));
    memcpy(rep.data, &r, rep.length);
    (void)kosmos_reply(sender, &rep);
}

/*------------------------------------------------------ the stack's wire */

static void about(struct eth_reply *rep)
{
    rep->present = 1;
    rep->mtu = 1514;
    wifisim_address(rep->mac);
}

/* What the stack put in the ring, onto the air; the answers back to it. */
static void drain_out(void)
{
    uint32_t read = w.ring->out_read;
    uint32_t write = eth_ring_acquire(&w.ring->out_write);

    while (read != write) {
        uint32_t length = w.ring->out_length[read % ETH_RING_SLOTS];

        if (length <= ETH_RING_SLOT && to_air(eth_ring_out(w.ring, read),
                                              length)) {
            w.out++;
        } else {
            w.dropped++;
        }

        read++;
    }

    eth_ring_publish(&w.ring->out_read, read);
    pump();
}

static void answer_frames(const struct message *msg, uint64_t sender, long cap)
{
    struct eth_request req;
    struct eth_reply rep;
    struct message reply;

    memset(&req, 0, sizeof(req));
    memset(&rep, 0, sizeof(rep));

    if (msg->length >= sizeof(req)) {
        memcpy(&req, msg->data, sizeof(req));
    } else {
        rep.error = ETH_ERR_BAD_OP;
    }

    /* **The radio is an adapter whether or not it is joined** (W2): its
     * link, in the ring, says which, and the stack holds the ring either
     * way - so a cable unplugged can hand over to a network joined, and
     * back. Frames sent while joined to nothing are dropped by `to_air`. */
    if (rep.error == ETH_OK) {
        switch (req.op) {
        case ETH_OP_ATTACH: {
            long at;

            /*
             * There is one stack, and a stack attaches again after the
             * link went down and came back (`net.c`, `wire_lost`), with the
             * same ring. So whoever attaches is given the radio, and the
             * ring held before is let go.
             */
            if (w.ring != NULL) {
                if (kosmos_share_unmap((unsigned long)(uintptr_t)w.ring,
                                       (ETH_RING_REGION + 4095u) / 4096u) == 0) {
                    (void)kosmos_cap_drop(w.ring_cap);
                }

                w.ring = NULL;
                w.ring_cap = -1;
            }

            at = cap < 0 ? -1 : kosmos_mem_map(cap);

            if (at < 0 || !eth_ring_valid((struct eth_ring *)(uintptr_t)at)) {
                rep.error = ETH_ERR_NO_RING;
                break;
            }

            w.ring = (struct eth_ring *)(uintptr_t)at;
            w.ring_cap = cap;
            w.ring->link = w.joined ? ETH_LINK_UP : ETH_LINK_DOWN;
            cap = -1;
            about(&rep);
            say(console, "wifid: the network stack has the radio");
            break;
        }

        case ETH_OP_SEND:
            if (w.ring == NULL) {
                rep.error = ETH_ERR_NO_RING;
                break;
            }

            drain_out();
            about(&rep);
            break;

        default:
            rep.error = ETH_ERR_BAD_OP;
            break;
        }
    }

    /* A ring not taken is not kept: the stack asks every second while it
     * has no wire, and each ask brings the capability again. */
    if (cap >= 0) {
        (void)kosmos_cap_drop(cap);
    }

    memset(&reply, 0, sizeof(reply));
    reply.tag = msg->tag;
    reply.length = sizeof(rep);
    memcpy(reply.data, &rep, sizeof(rep));
    (void)kosmos_reply(sender, &reply);
}

/*----------------------------------------------------------------- main */

static bool busy(void)
{
    return station.state != STATION_IDLE || w.timer != 0
           || sim.client.state != WIFISIM_CLIENT_NONE;
}

void wifid_server(long console_cap, long control_cap, long frames_cap)
{
    struct station_config config;
    struct sysinfo info;
    struct say_line line;
    uint8_t seed[32];
    char word[16];
    long n;
    static const uint8_t rates[] = { 0x82, 0x84, 0x8B, 0x96,
                                     0x0C, 0x12, 0x18, 0x24 };
    unsigned i;

    console = console_cap;
    control = control_cap;
    frames = frames_cap;
    memset(&w, 0, sizeof(w));
    w.ring_cap = -1;

    if (kosmos_sysinfo(&info) == 0) {
        w.hz = info.counter_hz;
        w.tick_hz = info.tick_hz;
    }

    if (w.hz == 0) {
        w.hz = 62500000u;
    }

    if (w.tick_hz == 0) {
        w.tick_hz = 250u;
    }

    /* The only radio before W7 is the simulated one, and it is asked for. */
    memset(word, 0, sizeof(word));
    n = kosmos_boot_option("opt/kosmos/wifi", word, sizeof(word) - 1);

    if (n <= 0 || strcmp(word, "simulated") != 0) {
        say(console, "wifid: no radio: opt/kosmos/wifi=simulated is the one "
                     "there is");
    } else {
        w.radio = true;
    }

    if (kosmos_entropy(seed, sizeof(seed)) != (long)sizeof(seed)) {
        memset(seed, 0x5A, sizeof(seed));
    }

    wifisim_start(&sim, seed);
    memset(seed, 0, sizeof(seed));

    memset(&config, 0, sizeof(config));
    wifisim_address(config.addr);
    memcpy(config.rates, rates, sizeof(rates));
    config.rate_count = sizeof(rates);

    for (i = 0; i < 11u; i++) {
        config.channels[i] = (uint8_t)(i + 1u);
    }

    config.channel_count = 11u;
    config.dwell = 40u;
    config.auth_timeout = 300u;
    config.assoc_timeout = 300u;
    /* Longer than wifisim's three tries of message 1 a second apart, so a
     * wrong password ends in its deauthentication and is called that. */
    config.handshake_timeout = 5000u;
    config.tries = 3u;
    station_init(&station, &config, &crypto);

    say_begin(&line);
    say_text(&line, "wifid: a simulated radio, ");
    put_mac(&line, config.addr);
    say_text(&line, "; /Devices/wifi answers");
    say_send(console, &line);

    for (;;) {
        const long ends[2] = { control, frames };
        unsigned long wait = 0;
        struct message msg;
        uint64_t sender = 0;
        long woke;

        if (busy() || w.joined) {
            wait = (unsigned long)(w.tick_hz * BUSY_MS / 1000u);

            if (wait == 0) {
                wait = 1;
            }
        }

        woke = kosmos_irq_wait_any(NULL, 0, wait, ends, 2u);

        if (woke < 0 && woke != SYS_NO_INTERRUPT) {
            kosmos_exit(0);
        }

        while (kosmos_receive(control, &msg, &sender, 1, 0) == 0) {
            answer_control(&msg, sender);
        }

        while (kosmos_receive(frames, &msg, &sender, 1, 0) == 0) {
            answer_frames(&msg, sender,
                          msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1);
        }

        tick();
    }
}

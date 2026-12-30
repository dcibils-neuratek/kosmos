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
 * **Two radios, on the boot word.** `opt/kosmos/wifi=simulated` is
 * wifisim, in this process: tuned, handed frames and asked for what it
 * heard, doing CCMP the way a real radio's hardware does, so this file
 * sees plain frames either way. `opt/kosmos/wifi=usb` is a real one (W7):
 * a Realtek dongle the USB driver holds; `=intel` is the Intel radio
 * `iwx.c` holds (W8e). Either is reached through a region this
 * process makes and hands over once (`wifiring.h`) - what the station
 * asks for goes down it in order, kinds beside frames, and what the radio
 * heard that is the station's comes up it. The driver pulses
 * `/Devices/wifi` when the radio comes or goes and when there is
 * something to read, so nothing here ever waits on it after the attach.
 *
 * **Data frames go through here** only while the radio is in this
 * process: the stack's Ethernet frame becomes an 802.11 one on the way out
 * and back on the way in. With a real radio that is the driver's, on the
 * stack's own USB wire, and this process sees only management and EAPOL
 * frames (`docs/wifi.md`, *Data: a region or a message*).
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
#include "ended.h"
#include "ethproto.h"
#include "ethring.h"
#include "wifiproto.h"
#include "wifiring.h"
#include "keyproto.h"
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
static long radio = -1;             /* the radio in use: its driver's door (`wifiring.h`) */

/* Every radio's driver init handed over, each with a ring of its own. The
 * first one whose ring says it is ready is the one the station uses. */
struct radio_slot {
    long door;
    long ring_cap;
    struct wifi_ring *ring;
    bool attached;
    bool waiting;                   /* its driver ended: nothing is asked of
                                     * the door until a new one pulses */
};

static struct radio_slot slots[2];
static unsigned slot_count;
static struct radio_slot *active;
static long keyring = -1;           /* the keyring's `wifi` door */
static struct wifi_kept *kept;      /* init's page, or NULL */

/* Which radio, on the boot word. */
enum wifid_mode { MODE_NONE, MODE_SIMULATED, MODE_DRIVER };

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
    uint64_t last_tick;             /* when tick() last ran, ms */
    uint64_t held;                  /* ms the timer waited on the driver */
    bool     joined;
    bool     off;                   /* turned off by WIFI_OP_RADIO */
    bool     radio;                 /* a radio was asked for: wifisim, until W7 */
    uint8_t  bssid[6];
    uint16_t sequence;              /* data frames out */
    uint32_t scans;
    struct eth_ring *ring;
    long     ring_cap;
    unsigned in, out, dropped;      /* data frames, for a log line */

    /* A radio in a driver's process (MODE_DRIVER): the USB driver's or iwx's. */
    enum wifid_mode mode;
    struct wifi_ring *wring;        /* the ring of the radio in use */
    bool     attached;              /* its driver took it */
    bool     ready;                 /* the ring says a radio is there */
    uint32_t generation;            /* the radio's we set the station up for */
    uint32_t failed_seen;           /* the driver's `failed`, as last read */
    bool     kick;                  /* requests pushed since the last pulse */
    unsigned full;                  /* requests the ring had no room for */
    uint8_t  address[6];
} w;

#define DRIVER_LOOK_S    3u         /* whether the radio's driver is there */

/* Joining a remembered network by itself (W9b, below). */
#define AUTO_LOOK_MS     30000u     /* a look while not joined */
#define AUTO_LOCKED_MS   5000u      /* the keyring again, while it is locked */
#define AUTO_RETRY_MS    60000u     /* after a join that did not take */
#define AUTO_SOON_MS     3000u      /* the first time it did not */

static struct {
    bool     left;                  /* a person left, or the radio is off */
    bool     asked;                 /* the keeper is reading the keyring */
    bool     looking;               /* a scan of ours is under way */
    bool     tried;                 /* a join of ours is under way */
    bool     failed;                /* the last join of ours did not take */
    uint32_t scans;                 /* w.scans when the look began */
    uint64_t next;                  /* ms; nothing before this */
    uint8_t  ssid[WIFI_SSID_MAX];   /* the network being joined */
    uint8_t  ssid_length;
} autojoin;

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

/*
 * The stack told whether the radio is joined, and to which network: the
 * name first, then the link, so a link up is read with its network.
 */
static void ring_link(bool joined)
{
    uint32_t length = 0, i;

    if (w.ring == NULL) {
        return;
    }

    if (joined) {
        length = station.bss.ssid_length > ETH_NETWORK_MAX ? ETH_NETWORK_MAX
                                                            : station.bss.ssid_length;

        for (i = 0; i < length; i++) {
            w.ring->network[i] = station.bss.ssid[i];
        }
    }

    w.ring->network_length = length;
    RING_BARRIER();
    w.ring->link = joined ? ETH_LINK_UP : ETH_LINK_DOWN;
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

/*------------------------------------------------------- a real radio */

/*
 * One request into the ring's `down`, in the order the station asked
 * (`wifiring.h`). A ring with no room drops it and counts it: thirty-two
 * slots against a step's eight actions at most, with the driver taking
 * them on every pass, so a full ring is a driver that has stopped.
 */
static void radio_push(unsigned kind, const void *bytes, unsigned length)
{
    struct wifi_slot *slot;
    uint32_t write, read;

    if (w.wring == NULL || !w.attached || length > WIFI_RING_SLOT) {
        return;
    }

    write = w.wring->down_write;
    read = wifi_ring_acquire(&w.wring->down_read);

    if (wifi_ring_space(write, read) == 0) {
        if (w.full++ == 0) {
            say(console, "wifid: the radio's ring is full; what the station "
                         "asks for is dropped until the driver takes it");
        }
        return;
    }

    if (length != 0) {
        memcpy(wifi_ring_down(w.wring, write), bytes, length);
    }
    slot = &w.wring->down_slot[write % WIFI_RING_SLOTS];
    slot->length = length;
    slot->kind = (uint8_t)kind;
    slot->channel = 0;
    slot->rssi = 0;
    slot->reserved = 0;
    wifi_ring_publish(&w.wring->down_write, write + 1u);
    w.kick = true;
}

/* The driver told there is something in `down`: a pulse, never a wait. */
static void radio_kick(void)
{
    if (w.kick && radio >= 0) {
        w.kick = false;
        (void)kosmos_pulse(radio, WIFI_PULSE_KICK, 0);
    }
}

static void radio_tune(unsigned channel)
{
    struct wifi_tune t;

    memset(&t, 0, sizeof(t));
    t.channel = channel;
    radio_push(WIFI_DOWN_TUNE, &t, sizeof(t));
}

/* A key for the chip (`wifiring.h`): CCMP's 16 bytes, the suite's type in
 * `cipher` - the driver refuses another, and says so. Wiped after. */
static void radio_key(const struct station_action *a, bool pairwise)
{
    struct wifi_key k;
    unsigned n = a->key_length < sizeof(k.key) ? a->key_length : sizeof(k.key);

    memset(&k, 0, sizeof(k));
    k.pairwise = pairwise ? 1u : 0u;
    k.index = pairwise ? 0u : a->key_index;
    k.cipher = (uint8_t)(a->cipher & 0xFFu);
    k.length = (uint8_t)a->key_length;
    memcpy(k.addr, a->addr, 6);
    memcpy(k.key, a->key, n);
    memcpy(k.rsc, a->rsc, sizeof(k.rsc));
    radio_push(WIFI_DOWN_KEY, &k, sizeof(k));
    memset(&k, 0, sizeof(k));
}

static void radio_join(const uint8_t bssid[6], uint16_t aid)
{
    struct wifi_join j;

    memset(&j, 0, sizeof(j));
    memcpy(j.bssid, bssid, 6);
    j.aid = aid;
    radio_push(WIFI_DOWN_JOIN, &j, sizeof(j));
}

/*
 * What a real radio's station is set up with: its own address from the
 * ring, and a scan's dwell long enough for the stepped tune before it -
 * the tune and the probe after it are taken in order, so the dwell starts
 * a tune early. Channels 1 to 11, which every regulatory domain allows.
 */
static void station_setup(const uint8_t addr[6], bool simulated,
                          unsigned bands);
static void step(const struct station_event *e);

/*
 * **What the ring says the radio is**, read when the driver pulses and
 * after the attach: a radio of a new generation is a station started
 * again on its address; a radio gone ends any connection; a request the
 * driver could not do is said, and a key or a join that failed leaves the
 * network rather than seeming joined.
 */
static bool radio_ready(const struct radio_slot *s)
{
    return s->attached && wifi_ring_acquire(&s->ring->radio) == WIFI_RADIO_READY;
}

/* The radio the station uses from now on. */
static void use_radio(struct radio_slot *s)
{
    active = s;
    radio = s->door;
    w.wring = s->ring;
    w.attached = s->attached;
}

static void radio_look(void)
{
    struct say_line line;
    uint32_t state, failed;
    unsigned i;

    for (i = 0; i < slot_count; i++) {
        struct radio_slot *s = &slots[i];

        if (s->attached && (active == NULL || !radio_ready(active))
            && wifi_ring_acquire(&s->ring->radio) == WIFI_RADIO_READY) {
            if (s != active) {
                use_radio(s);
                w.ready = false;
            }
            break;
        }
    }

    if (w.wring == NULL || !w.attached) {
        return;
    }

    state = wifi_ring_acquire(&w.wring->radio);

    if (state == WIFI_RADIO_READY
        && (!w.ready || w.wring->generation != w.generation)) {
        w.ready = true;
        w.generation = w.wring->generation;
        w.joined = false;
        w.timer = 0;
        w.failed_seen = w.wring->failed;

        for (i = 0; i < 6u; i++) {
            w.address[i] = w.wring->address[i];
        }

        station_setup(w.address, false, w.wring->bands);

        /* A remembered network is looked for at once. */
        autojoin.looking = autojoin.tried = autojoin.failed = false;
        autojoin.next = 0;

        say_begin(&line);
        say_text(&line, "wifid: a radio, ");
        say_hex(&line, w.wring->vendor, 4);
        say_text(&line, ":");
        say_hex(&line, w.wring->product, 4);
        say_text(&line, ", ");
        put_mac(&line, w.address);
        say_text(&line, "; /Devices/wifi answers with it");
        say_send(console, &line);
    } else if (state != WIFI_RADIO_READY && w.ready) {
        w.ready = false;
        w.joined = false;
        w.timer = 0;
        station_setup(w.address, false, 0);   /* idle, its results gone */
        say(console, "wifid: the radio is gone");
    }

    failed = wifi_ring_acquire(&w.wring->failed);

    if (failed != w.failed_seen) {
        unsigned kind = w.wring->failed_kind;
        int result = w.wring->failed_result;

        w.failed_seen = failed;
        say_begin(&line);
        say_text(&line, "wifid: the radio could not ");
        say_text(&line, kind == WIFI_DOWN_TUNE ? "tune"
                        : kind == WIFI_DOWN_KEY ? "take a key"
                        : kind == WIFI_DOWN_JOIN ? "join"
                        : kind == WIFI_DOWN_LEAVE ? "leave" : "do what it was asked");
        say_text(&line, " (");
        if (result < 0) {
            say_text(&line, "-");
            say_dec(&line, (unsigned long)-result);
        } else {
            say_dec(&line, (unsigned long)result);
        }
        say_text(&line, ")");
        say_send(console, &line);

        if ((kind == WIFI_DOWN_KEY || kind == WIFI_DOWN_JOIN)
            && station.state != STATION_IDLE) {
            struct station_event e;

            /* From the loop or a request, never from inside a step. */
            memset(&e, 0, sizeof(e));
            e.kind = STATION_EV_DISCONNECT;
            e.now = now_ms();
            step(&e);
        }
    }
}

/*
 * A driver that ended took its radio with it: the station is told, and the
 * ring emptied for the driver after it. The door is left alone until that
 * one pulses, since a call on it would wait for as long as nobody is there.
 */
static void drivers_look(void)
{
    unsigned i;

    for (i = 0; i < slot_count; i++) {
        struct radio_slot *s = &slots[i];

        if (!s->attached || s->ring->driver == 0 || !kosmos_process_ended(s->ring->driver)) {
            continue;
        }

        say(console, "wifid: the radio's driver ended");
        wifi_ring_publish(&s->ring->radio, WIFI_RADIO_NONE);
        radio_look();
        s->ring->driver = 0;
        s->ring->down_read = s->ring->down_write;
        s->attached = false;
        s->waiting = true;

        if (s == active) {
            w.attached = false;
        }
    }
}

/*
 * **The attach**, the one call this process makes to the driver: the
 * region handed over, and the answer read from the ring after it. Made
 * when the driver first pulses, and again if a scan or a join finds it
 * not made - the driver answers on its next pass.
 */
static void radio_attach(void)
{
    struct wifi_radio_request req;
    struct wifi_radio_reply rep;
    struct message msg, ans;
    struct say_line line;
    unsigned i;

    if (w.mode != MODE_DRIVER) {
        return;
    }

    for (i = 0; i < slot_count; i++) {
        struct radio_slot *s = &slots[i];

        if (s->attached || s->waiting || s->door < 0) {
            continue;
        }

        memset(&req, 0, sizeof(req));
        req.op = WIFI_RADIO_OP_ATTACH;
        memset(&msg, 0, sizeof(msg));
        msg.length = sizeof(req);
        msg.cap_plus_one = (uint32_t)(s->ring_cap + 1);
        memcpy(msg.data, &req, sizeof(req));
        memset(&ans, 0, sizeof(ans));
        memset(&rep, 0, sizeof(rep));

        if (kosmos_call(s->door, &msg, &ans) != 0) {
            s->waiting = true;      /* its driver ended meanwhile */
            continue;
        }

        if (ans.length < sizeof(rep)) {
            rep.error = 0xFFFFFFFFu;
        } else {
            memcpy(&rep, ans.data, sizeof(rep));
        }

        if (rep.error == WIFI_RADIO_OK) {
            s->attached = true;
        } else {
            s->door = -1;           /* refused */
            say_begin(&line);
            say_text(&line, "wifid: a radio's driver would not take its ring (");
            say_dec(&line, rep.error);
            say_text(&line, ")");
            say_send(console, &line);
        }
    }

    if (active != NULL) {
        w.attached = active->attached;
    }
    radio_look();
}

/* Whether a real radio is there to scan or join with, attaching first if
 * the driver has not been handed the ring yet. */
static bool radio_there(void)
{
    radio_attach();
    return w.ready;
}

/*
 * What the station asked for, in order. A send only queues the answer in
 * the radio; `pump` hands those to the station after every action here
 * has been done, so the station is never stepped from inside its own step.
 * A real radio is handed each in its ring, in the same order, and kicked
 * once at the end. A join that failed is left in the radio too, since a
 * radio like the Intel card has been told the network before it answers.
 */
static void act(void)
{
    unsigned i;
    bool left = false;
    struct say_line line;

    for (i = 0; i < out.count; i++) {
        const struct station_action *a = &out.act[i];

        switch (a->kind) {
        case STATION_ACT_TUNE:
            if (w.mode == MODE_DRIVER) {
                radio_tune(a->channel);
            } else {
                wifisim_tune(&sim, a->channel);
            }
            break;

        case STATION_ACT_SEND_MGMT:
            if (a->slot < out.frames && w.mode == MODE_DRIVER) {
                radio_push(WIFI_DOWN_FRAME, out.frame[a->slot],
                           out.frame_length[a->slot]);
            } else if (a->slot < out.frames) {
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

                if (n != 0 && w.mode == MODE_DRIVER) {
                    radio_push(WIFI_DOWN_FRAME, air, n);
                } else if (n != 0) {
                    (void)wifisim_send(&sim, air, n);
                }
            }
            break;

        case STATION_ACT_TIMER:
            w.timer = a->deadline;
            w.held = 0;
            break;

        case STATION_ACT_INSTALL_PAIRWISE:
            if (w.mode == MODE_DRIVER) {
                radio_key(a, true);
            } else {
                (void)wifisim_install_pairwise(&sim, a->key);
            }
            break;

        case STATION_ACT_INSTALL_GROUP:
            if (w.mode == MODE_DRIVER) {
                radio_key(a, false);
            } else {
                (void)wifisim_install_group(&sim, a->key_index, a->key,
                                            a->key_length, a->rsc);
            }
            break;

        case STATION_ACT_LINK_UP:
            w.joined = true;
            memcpy(w.bssid, a->addr, 6);

            /* A real radio told after the keys, in the ring's order: the
             * BSSID, the firmware's connect report, the filter narrowed;
             * and its driver brings the stack's USB wire up. */
            if (w.mode == MODE_DRIVER) {
                radio_join(a->addr, station.aid);
            }

            ring_link(true);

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

            if (w.mode == MODE_DRIVER) {
                radio_push(WIFI_DOWN_LEAVE, NULL, 0);
                left = true;
            } else {
                wifisim_clear_keys(&sim);
            }

            ring_link(false);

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

        case STATION_ACT_NEXT:
            if (w.mode == MODE_DRIVER) {
                radio_push(WIFI_DOWN_LEAVE, NULL, 0);
            }
            say(console, "wifid: that access point refused or did not answer; trying another of the same name");
            break;

        case STATION_ACT_FAILED:
            if (w.mode == MODE_DRIVER && !left) {
                radio_push(WIFI_DOWN_LEAVE, NULL, 0);
                left = true;
            }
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
    radio_kick();
}

static void step(const struct station_event *e)
{
    memset(&out, 0, sizeof(out));
    station_step(&station, e, &out);
    act();
}

/*
 * One frame the radio heard, to whoever it is for: management to the
 * station, EAPOL to the station as a supplicant's frame, every other data
 * frame to the stack as Ethernet - which only wifisim's are; a real
 * radio's driver gives the stack those itself.
 */
static void deliver(const uint8_t *frame, unsigned length, int rssi,
                    unsigned channel)
{
    struct ieee80211_hdr h;
    unsigned eth_length = 0;

    if (ieee80211_parse_header(frame, length, &h) != 0) {
        return;
    }

    if (h.type == 0u) {
        struct station_event e;

        memset(&e, 0, sizeof(e));
        e.kind = STATION_EV_FRAME;
        e.now = now_ms();
        e.data = frame;
        e.length = length;
        e.rssi = rssi;
        e.channel = (uint8_t)channel;
        step(&e);
        return;
    }

    if (h.type != 2u
        || ieee80211_to_ethernet(ether, sizeof(ether), frame, length,
                                 &eth_length) != 0
        || eth_length < 14u) {
        return;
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
        return;
    }

    if (w.joined && w.mode != MODE_DRIVER) {
        to_stack(ether, eth_length);
    }
}

/* Everything the radio heard since the last look. A real radio's frames
 * are copied out of the ring before the slot is given back, since a
 * step may push into `down` and the driver may write `up` meanwhile. */
static void pump(void)
{
    unsigned length;
    int rssi = 0;

    if (w.mode != MODE_DRIVER) {
        while ((length = wifisim_take(&sim, heard, sizeof(heard), &rssi)) != 0) {
            deliver(heard, length, rssi, sim.channel);
        }
        return;
    }

    while (w.wring != NULL && w.attached) {
        uint32_t read = w.wring->up_read;
        uint32_t write = wifi_ring_acquire(&w.wring->up_write);
        const struct wifi_slot *slot;
        unsigned channel;

        if (read == write) {
            break;
        }

        slot = &w.wring->up_slot[read % WIFI_RING_SLOTS];
        length = slot->length;
        rssi = slot->rssi;
        channel = slot->channel;

        if (slot->kind == WIFI_UP_FRAME && length != 0
            && length <= sizeof(heard) && length <= WIFI_RING_SLOT) {
            memcpy(heard, wifi_ring_up(w.wring, read), length);
        } else {
            length = 0;
        }

        wifi_ring_publish(&w.wring->up_read, read + 1u);

        if (length != 0 && w.ready) {
            deliver(heard, length, rssi, channel);
        }
    }
}

#define HOLD_MAX_MS 3000u           /* a driver that stopped still times out */

/* Whether the driver has requests in `down` it has not taken yet, while
 * the station waits on an access point's answer. A scan's dwell is not held,
 * since a driver whose firmware scans may stay behind for all of it. */
static bool radio_behind(void)
{
    return w.mode == MODE_DRIVER && w.wring != NULL && w.attached
           && station.state != STATION_SCANNING
           && wifi_ring_acquire(&w.wring->down_read) != w.wring->down_write;
}

/*
 * Time passes: the radio's, then the station's timer when it is due. While
 * the driver is still working through what was asked, such as the tunes of
 * the scan before a join, the timer waits too, so a timeout counts from
 * when the frame went out.
 */
static void tick(void)
{
    uint64_t now = now_ms();

    if (w.mode != MODE_DRIVER) {
        wifisim_tick(&sim, now);
    }
    pump();

    if (w.timer != 0 && w.last_tick != 0 && now > w.last_tick
        && w.held < HOLD_MAX_MS && radio_behind()) {
        w.timer += now - w.last_tick;
        w.held += now - w.last_tick;
    }
    w.last_tick = now;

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
    r->radio = w.mode == MODE_DRIVER ? (w.ready ? 2u : 0u) : w.radio ? 1u : 0u;
    r->state = w.off ? WIFI_STATE_OFF : (uint32_t)station.state;
    r->reason = (uint32_t)station.reason;
    r->code = station.code;
    r->scans = w.scans;
    r->count = listed_count;

    if (station.state != STATION_IDLE && station.state != STATION_SCANNING) {
        network_of(&station.bss, &r->joined);
    }

    if (w.mode == MODE_DRIVER) {
        memcpy(r->address, w.address, 6);
        r->rate = station.state == STATION_CONNECTED ? (uint16_t)w.wring->rate : 0u;
    } else {
        wifisim_address(r->address);
        r->rate = station.state == STATION_CONNECTED ? WIFISIM_RATE : 0u;
    }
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

/*
 * **A pulse on `/Devices/wifi`**, from a real radio's driver (`wifiring.h`):
 * the radio came or went, or there is something in `up`. Nobody to answer;
 * the first one is also when the ring is handed over.
 */
static void pulsed(const struct message *msg)
{
    struct kosmos_pulse p;

    if (w.mode != MODE_DRIVER || msg->length < sizeof(p)) {
        return;
    }

    memcpy(&p, msg->data, sizeof(p));

    if (p.code == WIFI_PULSE_DRIVER) {
        unsigned i;

        drivers_look();

        for (i = 0; i < slot_count; i++) {
            slots[i].waiting = false;
        }
    }

    /* A radio came or went: any radio not attached yet is handed its ring. */
    if (!w.attached || p.code == WIFI_PULSE_RADIO || p.code == WIFI_PULSE_DRIVER) {
        radio_attach();
    } else if (p.code == WIFI_PULSE_MORE) {
        radio_look();
    }

    pump();
}

static void answer_control(const struct message *msg, uint64_t sender)
{
    static struct wifi_reply r;
    struct wifi_request q;
    struct message rep;
    unsigned listed = 0;

    if (msg->tag == KOSMOS_PULSE_TAG) {
        pulsed(msg);
        return;
    }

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

            if (w.mode == MODE_DRIVER && !radio_there()) {
                r.error = WIFI_ERR_NO_RADIO;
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
            } else if (w.mode == MODE_DRIVER && !radio_there()) {
                r.error = WIFI_ERR_NO_RADIO;
            } else {
                /* A person's join: if it fails, they have time to try again
                 * before a remembered network is joined instead. */
                autojoin.left = false;
                autojoin.tried = false;
                autojoin.next = now_ms() + AUTO_LOOK_MS;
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
                autojoin.left = true;
                say(console, "wifid: the radio off");
            } else if (q.arg == 1u && w.off) {
                w.off = false;
                autojoin.left = false;
                autojoin.next = 0;
                say(console, "wifid: the radio on");
            }
            break;

        case WIFI_OP_LEAVE: {
            struct station_event e;

            autojoin.left = true;
            autojoin.tried = false;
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
    rep->kind = ETH_KIND_RADIO;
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

    /* A real radio's data frames are its driver's, on the stack's USB
     * wire; this door has no adapter behind it then. */
    if (rep.error == ETH_OK && w.mode == MODE_DRIVER) {
        rep.error = ETH_ERR_NO_ADAPTER;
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
            ring_link(w.joined);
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

/*------------------------------------------------- remembered networks */

/*
 * **Joining a remembered network by itself** (`docs/wifi.md` W9b). While
 * the station is idle and nobody left on purpose, it looks every half
 * minute and joins the strongest network heard whose "Join when Kosmos
 * starts" is on. That covers the start, after the person types the login
 * password, and a network that sent the machine away.
 *
 * The keyring is asked on a thread of its own, the keeper, so a keyring
 * held up behind the disk never holds the station (`testing.md` 18.1098).
 * A keyring still locked answers KEY_ERR_LOCKED and is asked again later.
 */
#define KNOWN_MAX        16u

struct known {
    uint8_t ssid[WIFI_SSID_MAX];
    uint8_t ssid_length;
    uint8_t pass[WIFI_PASSPHRASE_MAX];
    uint8_t pass_length;
};

/* What the loop and the keeper share, under `lock`; `posted` is the word
 * the keeper sleeps on. */
static struct {
    kosmos_lock_t     lock;
    volatile uint32_t posted;
    bool              running;
    bool              done;         /* the keeper answered */
    bool              ok;           /* and the keyring was open */
    unsigned          count;
    struct known      known[KNOWN_MAX];
} keeper = { .lock = KOSMOS_LOCK_INIT };

static struct message kmsg, kout;   /* the keeper's alone */

/* One question of the door. KEY_ERR_SEALED when there is no answer; the
 * reply is in `kout`. */
static uint32_t key_ask(uint32_t op, uint32_t after, const struct key_entry *e)
{
    struct key_request *rq = (struct key_request *)kmsg.data;
    const struct key_reply *rp = (const struct key_reply *)kout.data;

    memset(&kmsg, 0, sizeof(kmsg));
    memset(&kout, 0, sizeof(kout));
    kmsg.length = sizeof(*rq);
    rq->op = op;
    rq->entry.id = after;
    rq->entry.kind = KEY_KIND_WIFI;

    if (e != NULL) {
        memcpy(rq->entry.service, e->service, sizeof(rq->entry.service));
        memcpy(rq->entry.account, e->account, sizeof(rq->entry.account));
    }

    if (kosmos_call(keyring, &kmsg, &kout) != 0 || kout.length < sizeof(*rp)) {
        return KEY_ERR_SEALED;
    }

    return rp->error;
}

/*
 * The networks whose "Join when Kosmos starts" is on, with their
 * passphrases, into `out`. False while the keyring is locked or not there.
 */
static bool known_fetch(struct known *out, unsigned *count)
{
    const struct key_reply *rp = (const struct key_reply *)kout.data;
    struct key_entry e;
    uint32_t after = 0;

    *count = 0;

    for (;;) {
        uint32_t error = key_ask(KEY_OP_LIST, after, NULL);
        size_t n;

        if (error == KEY_ERR_NONE) {
            return true;
        }
        if (error != 0) {
            return false;
        }

        after = rp->entry.id;
        e = rp->entry;
        n = strnlen(e.service, sizeof(e.service));

        if (e.kind != KEY_KIND_WIFI || !(e.flags & KEY_AT_START)
            || n == 0 || n > WIFI_SSID_MAX || *count >= KNOWN_MAX) {
            continue;
        }

        if (strcmp(e.account, "open") == 0) {
            memset(&out[*count], 0, sizeof(out[0]));
        } else if (key_ask(KEY_OP_GET, 0, &e) != 0 || rp->secret_bytes < 8
                   || rp->secret_bytes > WIFI_PASSPHRASE_MAX) {
            continue;
        } else {
            memset(&out[*count], 0, sizeof(out[0]));
            memcpy(out[*count].pass, rp->secret, rp->secret_bytes);
            out[*count].pass_length = (uint8_t)rp->secret_bytes;
        }

        memcpy(out[*count].ssid, e.service, n);
        out[*count].ssid_length = (uint8_t)n;
        (*count)++;
        memset(kout.data, 0, sizeof(kout.data));
    }
}

/* The keeper: asleep until the loop posts, then one read of the keyring. */
static void keeper_main(unsigned long unused)
{
    static struct known got[KNOWN_MAX];

    (void)unused;

    for (;;) {
        unsigned count = 0;
        bool ok;

        while (__atomic_load_n(&keeper.posted, __ATOMIC_ACQUIRE) == 0) {
            (void)kosmos_futex_wait(&keeper.posted, 0, 0);
        }
        __atomic_store_n(&keeper.posted, 0, __ATOMIC_RELEASE);

        ok = known_fetch(got, &count);

        kosmos_lock(&keeper.lock);
        memcpy(keeper.known, got, count * sizeof(got[0]));
        keeper.count = count;
        keeper.ok = ok;
        keeper.done = true;
        kosmos_unlock(&keeper.lock);
        memset(got, 0, sizeof(got));
    }
}

/* Whether the loop should wake on its own to look for a network. */
static bool auto_waiting(void)
{
    return keeper.running && !autojoin.left && !w.off
           && (w.mode == MODE_SIMULATED || (w.mode == MODE_DRIVER && w.ready));
}

/* A join of ours came to an end: a refused password is not tried again
 * until a person joins. */
static void auto_ended(void)
{
    struct say_line line;

    autojoin.tried = false;

    if (station.state == STATION_CONNECTED) {
        autojoin.failed = false;
        return;
    }

    if (station.reason != STATION_REASON_WRONG_PASSWORD) {
        if (!autojoin.failed) {
            autojoin.next = now_ms() + AUTO_SOON_MS;
        }
        autojoin.failed = true;
        return;
    }

    autojoin.left = true;
    say_begin(&line);
    say_text(&line, "wifid: ");
    say_ssid(&line, autojoin.ssid, autojoin.ssid_length);
    say_text(&line, " refused its remembered password; not joined by itself again");
    say_send(console, &line);
}

/* The loop's side: ask, look, then join the best one heard. */
static void auto_tick(void)
{
    struct known known[KNOWN_MAX];
    unsigned count, i, j, best = KNOWN_MAX;
    int best_worth = -1000;
    uint64_t now = now_ms();
    bool ok;

    if (autojoin.tried && (station.state == STATION_IDLE
                           || station.state == STATION_CONNECTED)) {
        auto_ended();
    }

    if (!auto_waiting() || station.state != STATION_IDLE || now < autojoin.next) {
        return;
    }

    if (!autojoin.asked) {
        autojoin.asked = true;
        __atomic_store_n(&keeper.posted, 1, __ATOMIC_RELEASE);
        (void)kosmos_futex_wake(&keeper.posted, 1);
        return;
    }

    kosmos_lock(&keeper.lock);
    if (!keeper.done) {
        kosmos_unlock(&keeper.lock);
        return;
    }
    keeper.done = false;
    ok = keeper.ok;
    count = keeper.count;
    memcpy(known, keeper.known, count * sizeof(known[0]));
    memset(keeper.known, 0, sizeof(keeper.known));
    kosmos_unlock(&keeper.lock);

    if (!ok || count == 0) {
        autojoin.asked = false;
        autojoin.next = now + (ok ? AUTO_LOOK_MS : AUTO_LOCKED_MS);
        memset(known, 0, sizeof(known));
        return;
    }

    /* A scan first; the keyring is read again once it has heard. */
    if (!autojoin.looking) {
        struct station_event e;

        memset(&e, 0, sizeof(e));
        e.kind = STATION_EV_SCAN;
        e.now = now;
        autojoin.looking = true;
        autojoin.asked = false;
        autojoin.scans = w.scans;
        step(&e);
        pump();
        memset(known, 0, sizeof(known));
        return;
    }

    autojoin.looking = false;
    autojoin.asked = false;
    autojoin.next = now + AUTO_LOOK_MS;

    for (i = 0; i < listed_count; i++) {
        for (j = 0; j < count; j++) {
            if (listed_bss[i].ssid_length == known[j].ssid_length
                && memcmp(listed_bss[i].ssid, known[j].ssid, known[j].ssid_length) == 0
                && station_worth(listed_bss[i].rssi, listed_bss[i].channel) > best_worth) {
                best = j;
                best_worth = station_worth(listed_bss[i].rssi, listed_bss[i].channel);
            }
        }
    }

    if (best < count && w.scans != autojoin.scans) {
        static struct wifi_reply r;
        struct wifi_request q;
        struct say_line line;

        memset(&q, 0, sizeof(q));
        q.op = WIFI_OP_JOIN;
        q.ssid_length = known[best].ssid_length;
        q.passphrase_length = known[best].pass_length;
        memcpy(q.ssid, known[best].ssid, q.ssid_length);
        memcpy(q.passphrase, known[best].pass, q.passphrase_length);
        memcpy(autojoin.ssid, q.ssid, q.ssid_length);
        autojoin.ssid_length = (uint8_t)q.ssid_length;

        say_begin(&line);
        say_text(&line, "wifid: joining ");
        say_ssid(&line, q.ssid, q.ssid_length);
        say_text(&line, ", remembered");
        say_send(console, &line);

        memset(&r, 0, sizeof(r));
        autojoin.tried = true;
        autojoin.next = now + AUTO_RETRY_MS;
        join(&q, &r);
        memset(&q, 0, sizeof(q));
    }

    memset(known, 0, sizeof(known));
}

/*----------------------------------------------------------------- main */

static bool busy(void)
{
    return station.state != STATION_IDLE || w.timer != 0
           || (w.mode != MODE_DRIVER && sim.client.state != WIFISIM_CLIENT_NONE);
}

/* The 5 GHz channels swept: those a station may probe without first
 * listening for radar. */
static const uint8_t CHANNELS_5[] = { 36, 40, 44, 48, 149, 153, 157, 161, 165 };

/*
 * The station, on an address: wifisim's timings for the simulated radio,
 * and for a real one a dwell that covers the stepped tune before it, and
 * the time a real access point takes to answer over the air. It sweeps
 * channels 1 to 11, and the 5 GHz ones when `bands` has WIFI_BAND_5.
 */
static void station_setup(const uint8_t addr[6], bool simulated,
                          unsigned bands)
{
    static const uint8_t rates[] = { 0x82, 0x84, 0x8B, 0x96,
                                     0x0C, 0x12, 0x18, 0x24,
                                     0x30, 0x48, 0x60, 0x6C };
    struct station_config config;
    unsigned i;

    memset(&config, 0, sizeof(config));
    memcpy(config.addr, addr, 6);
    memcpy(config.rates, rates, sizeof(rates));
    config.rate_count = sizeof(rates);

    for (i = 0; i < 11u; i++) {
        config.channels[config.channel_count++] = (uint8_t)(i + 1u);
    }

    if (bands & WIFI_BAND_5) {
        for (i = 0; i < sizeof(CHANNELS_5); i++) {
            config.channels[config.channel_count++] = CHANNELS_5[i];
        }
    }

    config.dwell = simulated ? 40u : 200u;
    config.auth_timeout = simulated ? 300u : 500u;
    config.assoc_timeout = simulated ? 300u : 500u;
    /* Longer than wifisim's three tries of message 1 a second apart, so a
     * wrong password ends in its deauthentication and is called that. */
    config.handshake_timeout = 5000u;
    config.tries = 3u;
    if (!simulated && w.wring != NULL) {
        config.ht.capabilities = w.wring->ht_capabilities;
        config.ht.ampdu = w.wring->ht_ampdu;
        config.ht.streams = w.wring->ht_streams;
    }
    station_init(&station, &config, &crypto);
}

/* The region a radio's driver is handed, made and stamped here. */
static bool radio_ring(long door)
{
    struct radio_slot *s = &slots[slot_count];
    long cap, at;

    if (door < 0 || slot_count == sizeof(slots) / sizeof(slots[0])) {
        return false;
    }

    cap = kosmos_mem_create(WIFI_RING_PAGES);
    at = cap < 0 ? cap : kosmos_mem_map(cap);

    if (at < 0) {
        if (cap >= 0) {
            (void)kosmos_cap_drop(cap);
        }
        return false;
    }

    memset(s, 0, sizeof(*s));
    s->door = door;
    s->ring_cap = cap;
    s->ring = (struct wifi_ring *)(uintptr_t)at;
    memset(s->ring, 0, sizeof(*s->ring));
    s->ring->magic = WIFI_RING_MAGIC;
    s->ring->slots = WIFI_RING_SLOTS;
    s->ring->slot_bytes = WIFI_RING_SLOT;
    if (slot_count++ == 0) {
        use_radio(s);
    }
    return true;
}

void wifid_server(long console_cap, long control_cap, long frames_cap,
                  long radio_cap, long keyring_cap, long kept_cap, long second_cap)
{
    struct sysinfo info;
    struct say_line line;
    uint8_t seed[32];
    uint8_t addr[6];
    char word[16];
    uint64_t looked_at = 0;
    long n;

    console = console_cap;
    control = control_cap;
    frames = frames_cap;
    keyring = keyring_cap;
    memset(&w, 0, sizeof(w));
    w.ring_cap = -1;

    if (kosmos_sysinfo(&info) == 0) {
        w.hz = info.counter_hz;
        w.tick_hz = info.tick_hz;
    }

    if (w.hz == 0) {
        w.hz = 62500000u;
    }

    if (kept_cap >= 0) {
        long at = kosmos_mem_map(kept_cap);

        kept = at >= 0 ? (struct wifi_kept *)(uintptr_t)at : NULL;
    }

    if (kept != NULL) {
        w.off = kept->off != 0;
        autojoin.left = kept->left != 0;
    }

    if (w.tick_hz == 0) {
        w.tick_hz = 250u;
    }

    /* Which radio: `simulated` by the boot word, and otherwise every real
     * one whose driver's door init handed over, a USB dongle's and an
     * Intel card's. The first to say it is ready is used. */
    memset(word, 0, sizeof(word));
    n = kosmos_boot_option("opt/kosmos/wifi", word, sizeof(word) - 1);

    if (n > 0 && strcmp(word, "simulated") == 0) {
        w.mode = MODE_SIMULATED;
        w.radio = true;
    } else if ((radio_ring(radio_cap) | radio_ring(second_cap)) != 0) {
        w.mode = MODE_DRIVER;
    } else {
        w.mode = MODE_NONE;
        say(console, "wifid: no radio: no door to a radio's driver, or no memory for its ring");
    }

    if (kosmos_entropy(seed, sizeof(seed)) != (long)sizeof(seed)) {
        memset(seed, 0x5A, sizeof(seed));
    }

    wifisim_start(&sim, seed);
    memset(seed, 0, sizeof(seed));

    wifisim_address(addr);
    station_setup(addr, w.mode != MODE_DRIVER, WIFI_BAND_24 | WIFI_BAND_5);

    say_begin(&line);
    if (w.mode == MODE_DRIVER) {
        say_text(&line, "wifid: a radio in a driver is asked for; /Devices/wifi "
                        "answers, and the station starts when the driver "
                        "offers the radio");
    } else {
        say_text(&line, "wifid: a simulated radio, ");
        put_mac(&line, addr);
        say_text(&line, "; /Devices/wifi answers");
    }
    say_send(console, &line);

    keeper.running = keyring >= 0 && kosmos_thread_start(keeper_main, 0) >= 0;

    for (;;) {
        const long ends[2] = { control, frames };
        unsigned long wait = 0;
        struct message msg;
        uint64_t sender = 0;
        long woke;

        /* A real radio pulses when it has something; only the station's
         * own timers want the deadline then. */
        if (busy() || (w.joined && w.mode != MODE_DRIVER)) {
            wait = (unsigned long)(w.tick_hz * BUSY_MS / 1000u);

            if (wait == 0) {
                wait = 1;
            }
        } else if (auto_waiting() && !w.joined) {
            wait = (unsigned long)w.tick_hz;    /* a second, to look again */
        } else if (w.attached) {
            wait = (unsigned long)w.tick_hz * DRIVER_LOOK_S;
        }

        woke = kosmos_irq_wait_any(NULL, 0, wait, ends, 2u);

        if (woke < 0 && woke != SYS_NO_INTERRUPT) {
            kosmos_exit(0);
        }

        while (kosmos_receive(control, &msg, &sender, 1, 0) == 0) {
            kosmos_cap_refuse(&msg);
            answer_control(&msg, sender);
        }

        while (kosmos_receive(frames, &msg, &sender, 1, 0) == 0) {
            answer_frames(&msg, sender,
                          msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1);
        }

        if (now_ms() - looked_at >= DRIVER_LOOK_S * 1000u) {
            looked_at = now_ms();
            drivers_look();
        }

        tick();
        auto_tick();

        if (kept != NULL) {
            kept->off = w.off;
            kept->left = autojoin.left;
        }
    }
}

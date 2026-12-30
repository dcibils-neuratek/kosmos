/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * wifisim, the radio in software (`docs/wifi.md` W6), held on the host
 * against the real station: `station.c`, `eapol.c` and `ieee80211.c` are
 * what `wifid` runs, wired to the Crypto Kit's `wpa.c` through the adapter
 * below - the same one `wifid` will use - so the PBKDF2, the PRF, the
 * MICs, the key wrap and CCMP are all the real ones.
 *
 * The test is the driver: it carries the station's actions to the radio
 * (tune, send, install a key), hands the station what the radio heard,
 * turns data frames into Ethernet as the driver does, and keeps the
 * Ethernet frames that are not EAPOL in an inbox, as the stack's ring
 * would.
 *
 * The walks: an active and a passive scan finding the three networks; the
 * strongest `Kosmos WPA2` chosen, and the weaker one chosen once it is
 * made the stronger; an open join; a WPA2 join with the same keys on both
 * sides and a protected frame each way; a wrong passphrase ending in the
 * station's WRONG_PASSWORD with the access point's reason 15; ARP, DHCP
 * (an offer broadcast under the GTK, an ACK, a NAK), a ping, DNS, and a
 * page fetched over TCP, with a reset for another port and for a second
 * connection; the group key handshake; and every prefix of the frames
 * above fed in ending on an unmapped page. Controls: a wrong key at the
 * radio, a replayed frame, a bad checksum, a rekey with nobody keyed.
 */

#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "../user/drivers/net/wifisim.h"
#include "../user/include/bytes.h"
#include "../user/kits/crypto/wpa.h"
#include "../user/servers/wifi/station.h"

static int checks;
static int fails;

static void check(int ok, const char *what)
{
    if (ok) {
        checks++;
    } else {
        fails++;
        printf("  not ok: %s\n", what);
    }
}

/* ---- The adapter: eapol.h's operations on the Crypto Kit ------------- */

/*
 * `struct wpa_crypto` takes `unsigned` lengths, a `bool` from unwrap and
 * the PTK with a SHA-256 switch; the kit takes `size_t`, answers 0 or -1
 * and has the SHA-1 PRF only. PSK-SHA256's KDF (12.7.1.7.2) is not in the
 * kit yet, so asking for it gives a PTK of zeros, whose MIC no access
 * point will take: a handshake that fails rather than one that pretends.
 */
static void kit_ptk(const uint8_t pmk[32], const uint8_t aa[6],
                    const uint8_t spa[6], const uint8_t anonce[32],
                    const uint8_t snonce[32], bool sha256, uint8_t ptk[48])
{
    if (sha256) {
        memset(ptk, 0, 48);
        return;
    }
    wpa_ptk(pmk, aa, spa, anonce, snonce, ptk, 48);
}

static void kit_mic_sha1(const uint8_t kck[16], const uint8_t *data,
                         unsigned length, uint8_t mic[16])
{
    wpa_mic_sha1(kck, data, length, mic);
}

static void kit_mic_cmac(const uint8_t kck[16], const uint8_t *data,
                         unsigned length, uint8_t mic[16])
{
    wpa_mic_cmac(kck, data, length, mic);
}

static bool kit_unwrap(const uint8_t kek[16], const uint8_t *in,
                       unsigned in_length, uint8_t *out)
{
    return aes_key_unwrap(kek, 16, in, in_length, out) == 0;
}

static const struct wpa_crypto KIT = {
    kit_ptk, kit_mic_sha1, kit_mic_cmac, kit_unwrap
};

/* ---- The guard page ---------------------------------------------------- */

/* Two pages, the second unmapped: `edge(bytes, n)` copies `n` bytes to end
 * exactly where the unmapped one begins, as `test_ieee80211.c` does. */
static uint8_t *guarded;
static long page_size;

static int guard_init(void)
{
    page_size = sysconf(_SC_PAGESIZE);
    guarded = mmap(0, 2 * (size_t)page_size, PROT_READ | PROT_WRITE,
                   MAP_PRIVATE | MAP_ANON, -1, 0);
    return guarded != MAP_FAILED
        && mprotect(guarded + page_size, (size_t)page_size, PROT_NONE) == 0;
}

static const uint8_t *edge(const uint8_t *bytes, unsigned n)
{
    uint8_t *at = guarded + page_size - n;

    memcpy(at, bytes, n);
    return at;
}

/* ---- The driver the test plays ----------------------------------------- */

static struct wifisim sim;
static struct station sta;
static uint64_t now;
static uint8_t me[6];
static uint16_t data_sequence;
static unsigned snonces;

static bool link_up, scan_done, failed;
static unsigned beacons, probe_responses, installs_pairwise, installs_group;

#define INBOX 16u
static uint8_t inbox[INBOX][WIFISIM_FRAME_MAX];
static unsigned inbox_length[INBOX];
static unsigned inbox_count;

static const uint8_t RATES[12] = {
    0x82, 0x84, 0x8B, 0x96, 0x0C, 0x12, 0x18, 0x24, 0x30, 0x48, 0x60, 0x6C
};
static const uint8_t BROADCAST[6] = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
static const uint8_t SEED[32] = "a fixed seed for the test's air";

static void start(bool passive, uint64_t dwell)
{
    struct station_config c;

    memset(&c, 0, sizeof c);
    wifisim_start(&sim, SEED);
    wifisim_address(me);
    memcpy(c.addr, me, 6);
    memcpy(c.rates, RATES, sizeof RATES);
    c.rate_count = sizeof RATES;
    c.channels[0] = 1;
    c.channels[1] = 6;
    c.channels[2] = 36;
    c.channel_count = 3;
    c.passive = passive;
    c.dwell = dwell;
    c.auth_timeout = 200;
    c.assoc_timeout = 200;
    c.handshake_timeout = 5000;      /* longer than the access point's 3 s */
    c.tries = 3;
    station_init(&sta, &c, &KIT);

    now = 0;
    data_sequence = 0;
    link_up = scan_done = failed = false;
    beacons = probe_responses = installs_pairwise = installs_group = 0;
    inbox_count = 0;
}

/* An Ethernet frame from the station, as the driver sends one: into an
 * 802.11 data frame to the access point. */
static int send_ethernet(const uint8_t *eth, unsigned length)
{
    uint8_t f[WIFISIM_FRAME_MAX];
    unsigned n = ieee80211_from_ethernet(f, sizeof f, eth, length,
                                         sta.bss.bssid, data_sequence++);

    return n == 0 ? -100 : wifisim_send(&sim, f, n);
}

/* What the station asked for, carried out. */
static void act(const struct station_out *o)
{
    for (unsigned i = 0; i < o->count; i++) {
        const struct station_action *a = &o->act[i];

        switch (a->kind) {
        case STATION_ACT_TUNE:
            wifisim_tune(&sim, a->channel);
            break;
        case STATION_ACT_SEND_MGMT:
            wifisim_send(&sim, o->frame[a->slot], o->frame_length[a->slot]);
            break;
        case STATION_ACT_SEND_EAPOL:
            send_ethernet(o->frame[a->slot], o->frame_length[a->slot]);
            break;
        case STATION_ACT_TIMER:
            break;                   /* `sta.deadline` holds it */
        case STATION_ACT_NEXT:
            break;                   /* the station tunes to the next itself */
        case STATION_ACT_INSTALL_PAIRWISE:
            wifisim_install_pairwise(&sim, a->key);
            installs_pairwise++;
            break;
        case STATION_ACT_INSTALL_GROUP:
            wifisim_install_group(&sim, a->key_index, a->key, a->key_length,
                                  a->rsc);
            installs_group++;
            break;
        case STATION_ACT_LINK_UP:
            link_up = true;
            break;
        case STATION_ACT_LINK_DOWN:
            link_up = false;
            wifisim_clear_keys(&sim);
            break;
        case STATION_ACT_SCAN_DONE:
            scan_done = true;
            break;
        case STATION_ACT_FAILED:
            failed = true;
            break;
        }
    }
}

static void step(struct station_event *e)
{
    static struct station_out o;

    e->now = now;
    station_step(&sta, e, &o);
    act(&o);
}

/* A frame the radio heard, to the station or, Ethernet, to the inbox. */
static void hear(const uint8_t *f, unsigned n, int rssi)
{
    struct station_event e;
    struct ieee80211_hdr h;
    uint8_t eth[WIFISIM_FRAME_MAX];
    unsigned length;

    if (ieee80211_parse_header(f, n, &h) != IEEE80211_OK) {
        return;
    }
    memset(&e, 0, sizeof e);

    if (h.type == IEEE80211_TYPE_MGMT) {
        if (h.subtype == IEEE80211_BEACON) {
            beacons++;
        } else if (h.subtype == IEEE80211_PROBE_RESP) {
            probe_responses++;
        }
        e.kind = STATION_EV_FRAME;
        e.data = f;
        e.length = n;
        e.rssi = rssi;
        e.channel = sim.channel;
        step(&e);
        return;
    }

    if (ieee80211_to_ethernet(eth, sizeof eth, f, n, &length) != IEEE80211_OK) {
        return;
    }
    if (get_be16(eth + 12) == IEEE80211_ETHERTYPE_EAPOL) {
        e.kind = STATION_EV_EAPOL;
        memcpy(e.from, eth + 6, 6);
        e.data = eth + 14;
        e.length = length - 14u;
        snonces++;
        for (unsigned i = 0; i < 32; i++) {
            e.snonce[i] = (uint8_t)(snonces * 7u + i * 13u);
        }
        step(&e);
        return;
    }
    if (inbox_count < INBOX) {
        memcpy(inbox[inbox_count], eth, length);
        inbox_length[inbox_count++] = length;
    }
}

static void pump(void)
{
    static uint8_t f[WIFISIM_FRAME_MAX];
    unsigned n;
    int rssi;

    while ((n = wifisim_take(&sim, f, sizeof f, &rssi)) != 0) {
        hear(f, n, rssi);
    }
}

/* Time going by in 10 ms steps, until `done` says so or `ms` have gone. */
static void advance_until(uint64_t ms, bool *done)
{
    uint64_t end = now + ms;

    pump();
    while (now < end && (done == 0 || !*done)) {
        now += 10;
        wifisim_tick(&sim, now);
        pump();
        if (sta.deadline != 0 && now >= sta.deadline) {
            struct station_event e;

            memset(&e, 0, sizeof e);
            e.kind = STATION_EV_TIMER;
            step(&e);
            pump();
        }
    }
}

static void connect(const char *ssid, const char *passphrase)
{
    struct station_event e;

    memset(&e, 0, sizeof e);
    e.kind = STATION_EV_CONNECT;
    e.ssid_length = (unsigned)strlen(ssid);
    memcpy(e.ssid, ssid, e.ssid_length);
    if (passphrase != 0) {
        e.secured = true;
        wpa_pmk(passphrase, strlen(passphrase), e.ssid, e.ssid_length, e.pmk);
    }
    link_up = failed = false;
    step(&e);
    pump();
}

static const struct ieee80211_bss *result(const uint8_t *bssid)
{
    for (unsigned i = 0; i < sta.result_count; i++) {
        if (memcmp(sta.results[i].bssid, bssid, 6) == 0) {
            return &sta.results[i];
        }
    }
    return 0;
}

/* ---- Packets the test builds and reads -------------------------------- */

static const uint8_t ROUTER_MAC[6] = { 0x02, 0x4B, 0x4F, 0x53, 0x57, 0xFE };

static uint32_t sum_bytes(uint32_t sum, const uint8_t *p, unsigned n)
{
    for (unsigned i = 0; i + 1 < n; i += 2) {
        sum += get_be16(p + i);
    }
    if (n & 1) {
        sum += (uint32_t)p[n - 1] << 8;
    }
    return sum;
}

static uint16_t fold(uint32_t sum)
{
    while (sum >> 16) {
        sum = (sum & 0xFFFF) + (sum >> 16);
    }
    return (uint16_t)~sum;
}

static uint32_t pseudo(uint32_t src, uint32_t dst, unsigned proto, unsigned n)
{
    return (src >> 16) + (src & 0xFFFF) + (dst >> 16) + (dst & 0xFFFF)
         + proto + n;
}

/* An Ethernet header in `f`; 14. */
static unsigned eth_header(uint8_t *f, const uint8_t *dst, uint16_t type)
{
    memcpy(f, dst, 6);
    memcpy(f + 6, me, 6);
    put_be16(f + 12, type);
    return 14;
}

/* An IPv4 packet at `f + 14` around the `l4` bytes already at `f + 34`;
 * the Ethernet frame's length. */
static unsigned ip_packet(uint8_t *f, const uint8_t *dst_mac, uint32_t src,
                          uint32_t dst, unsigned proto, unsigned l4)
{
    uint8_t *ip = f + 14;

    eth_header(f, dst_mac, 0x0800);
    ip[0] = 0x45;
    ip[1] = 0;
    put_be16(ip + 2, (uint16_t)(20 + l4));
    put_be16(ip + 4, 0x1234);
    put_be16(ip + 6, 0);
    ip[8] = 64;
    ip[9] = (uint8_t)proto;
    put_be16(ip + 10, 0);
    put_be32(ip + 12, src);
    put_be32(ip + 16, dst);
    put_be16(ip + 10, fold(sum_bytes(0, ip, 20)));
    return 34 + l4;
}

/* A UDP datagram whose `n` bytes are at `f + 42`. */
static unsigned udp_packet(uint8_t *f, const uint8_t *dst_mac, uint32_t src,
                           uint32_t dst, uint16_t sport, uint16_t dport,
                           unsigned n)
{
    uint8_t *u = f + 34;

    put_be16(u, sport);
    put_be16(u + 2, dport);
    put_be16(u + 4, (uint16_t)(8 + n));
    put_be16(u + 6, 0);
    put_be16(u + 6, fold(pseudo(src, dst, 17, 8 + n) + sum_bytes(0, u, 8 + n)));
    return ip_packet(f, dst_mac, src, dst, 17, 8 + n);
}

/* A reply in the inbox read down to its transport: IPv4 from 10.77.0.1
 * with a good header checksum, and the transport's bytes. */
static bool read_ip(unsigned i, unsigned *proto, const uint8_t **l4,
                    unsigned *l4n, uint32_t *dst)
{
    const uint8_t *f = inbox[i], *ip = f + 14;
    unsigned n = inbox_length[i], total;

    if (n < 34 || get_be16(f + 12) != 0x0800 || memcmp(f + 6, ROUTER_MAC, 6)
        || ip[0] != 0x45 || fold(sum_bytes(0, ip, 20)) != 0
        || get_be32(ip + 12) != WIFISIM_ROUTER_IP) {
        return false;
    }
    total = get_be16(ip + 2);
    if (total < 20 || total > n - 14) {
        return false;
    }
    *proto = ip[9];
    *l4 = ip + 20;
    *l4n = total - 20;
    *dst = get_be32(ip + 16);
    return true;
}

/* A UDP reply read, its checksum held to the pseudo-header. */
static bool read_udp(unsigned i, uint16_t *sport, uint16_t *dport,
                     const uint8_t **data, unsigned *n, uint32_t *dst)
{
    unsigned proto, l4n;
    const uint8_t *u;

    if (!read_ip(i, &proto, &u, &l4n, dst) || proto != 17 || l4n < 8
        || get_be16(u + 4) != l4n
        || fold(pseudo(WIFISIM_ROUTER_IP, *dst, 17, l4n) + sum_bytes(0, u, l4n))
           != 0) {
        return false;
    }
    *sport = get_be16(u);
    *dport = get_be16(u + 2);
    *data = u + 8;
    *n = l4n - 8;
    return true;
}

/* ---- Scanning ---------------------------------------------------------- */

static void test_scan(void)
{
    struct station_event e;
    const struct ieee80211_bss *open, *wpa6, *wpa11;

    start(false, 60);
    memset(&e, 0, sizeof e);
    e.kind = STATION_EV_SCAN;
    step(&e);
    advance_until(1000, &scan_done);

    check(scan_done, "scan: done");
    check(sta.result_count == 3, "scan: three networks");
    check(probe_responses >= 3, "scan: probe responses heard");

    open = result(sim.bss[0].bssid);
    wpa6 = result(sim.bss[1].bssid);
    wpa11 = result(sim.bss[2].bssid);
    check(open && open->ssid_length == 11
          && memcmp(open->ssid, "Kosmos Open", 11) == 0
          && open->channel == 1 && !open->rsn.present
          && !(open->capability & IEEE80211_CAP_PRIVACY) && open->rssi == -48,
          "scan: Kosmos Open, open, channel 1, -48");
    check(wpa6 && memcmp(wpa6->ssid, "Kosmos WPA2", 11) == 0
          && wpa6->channel == 6 && wpa6->rsn.present
          && (wpa6->capability & IEEE80211_CAP_PRIVACY)
          && wpa6->rsn.group == IEEE80211_CIPHER_CCMP
          && ieee80211_rsn_has_pairwise(&wpa6->rsn, IEEE80211_CIPHER_CCMP)
          && ieee80211_rsn_has_akm(&wpa6->rsn, IEEE80211_AKM_PSK)
          && wpa6->rssi == -52,
          "scan: Kosmos WPA2, CCMP and PSK, channel 6, -52");
    check(wpa11 && wpa11->channel == 36 && wpa11->rsn.present
          && wpa11->rssi == -71, "scan: Kosmos WPA2 again, on 5 GHz channel 36, -71");
    check(wpa6 && wpa6->rsn_element_length == sim.bss[1].rsn_length
          && memcmp(wpa6->rsn_element, sim.bss[1].rsn, sim.bss[1].rsn_length)
             == 0, "scan: the RSN element as the access point keeps it");

    /* Passive: only beacons, which come only on the tuned channel. */
    start(true, 150);
    memset(&e, 0, sizeof e);
    e.kind = STATION_EV_SCAN;
    step(&e);
    advance_until(1000, &scan_done);
    check(scan_done && sta.result_count == 3, "passive scan: three networks");
    check(probe_responses == 0 && beacons >= 3, "passive scan: beacons only");

    /* Control: tuned to channel 3, which nobody is on, nothing beacons. */
    wifisim_tune(&sim, 3);
    beacons = 0;
    advance_until(500, 0);
    check(beacons == 0, "control: no beacons on an empty channel");
}

/* ---- Joining ------------------------------------------------------------ */

static void test_open(void)
{
    start(false, 60);
    connect("Kosmos Open", 0);
    advance_until(2000, &link_up);

    check(link_up, "open: link up");
    check(sta.state == STATION_CONNECTED
          && memcmp(sta.bss.bssid, sim.bss[0].bssid, 6) == 0,
          "open: connected to Kosmos Open");
    check(sim.client.state == WIFISIM_CLIENT_ASSOCIATED && sim.client.aid == 1
          && sta.aid == 1, "open: associated, AID 1");
    check(installs_pairwise == 0 && !sim.pairwise.set, "open: no keys");

    /* A passphrase for an open network is refused by the station. */
    connect("Kosmos Open", WIFISIM_PASSPHRASE);
    advance_until(2000, &failed);
    check(failed && sta.reason == STATION_REASON_SECURITY_MISMATCH,
          "open: a passphrase for it is a mismatch");
}

static void join_wpa2(void)
{
    start(false, 60);
    connect("Kosmos WPA2", WIFISIM_PASSPHRASE);
    advance_until(3000, &link_up);
}

static void test_wpa2(void)
{
    join_wpa2();

    check(link_up && sta.state == STATION_CONNECTED, "wpa2: link up");
    check(memcmp(sta.bss.bssid, sim.bss[1].bssid, 6) == 0,
          "wpa2: the stronger BSS, on channel 6");
    check(sim.client.state == WIFISIM_CLIENT_KEYED && sim.handshakes == 1
          && sim.mic_failures == 0, "wpa2: the access point keyed");
    check(installs_pairwise == 1 && installs_group == 1,
          "wpa2: one pairwise key and one group key installed");
    check(sim.pairwise.set
          && memcmp(sim.pairwise.key, sta.supplicant.ptk + 32, 16) == 0
          && memcmp(sim.client.ptk + 32, sta.supplicant.ptk + 32, 16) == 0,
          "wpa2: the same TK at the radio and at the access point");
    check(sim.group[sim.gtk_index].set
          && memcmp(sim.group[sim.gtk_index].key, sim.gtk, 16) == 0,
          "wpa2: the GTK at its index");

    /* Control: the weaker BSS made the stronger is the one chosen. */
    start(false, 60);
    sim.bss[2].rssi = -40;
    connect("Kosmos WPA2", WIFISIM_PASSPHRASE);
    advance_until(3000, &link_up);
    check(link_up && memcmp(sta.bss.bssid, sim.bss[2].bssid, 6) == 0,
          "control: channel 36 chosen when it is the stronger");
}

static void test_wrong_password(void)
{
    start(false, 60);
    connect("Kosmos WPA2", "not-the-password");
    advance_until(8000, &failed);

    check(failed && sta.state == STATION_IDLE, "wrong password: failed");
    check(sta.reason == STATION_REASON_WRONG_PASSWORD,
          "wrong password: the station says so");
    check(sta.code == IEEE80211_REASON_4WAY_TIMEOUT,
          "wrong password: by the access point's reason 15");
    check(sim.mic_failures == WIFISIM_EAPOL_TRIES,
          "wrong password: message 2's MIC refused each time");
    check(sim.deauths == 1 && sim.last_deauth_reason == 15,
          "wrong password: one deauthentication, reason 15");
    check(sim.handshakes == 0 && installs_pairwise == 0 && !link_up,
          "wrong password: no message 3, no keys");
    check(sim.client.state == WIFISIM_CLIENT_NONE,
          "wrong password: the access point forgot the station");
}

/* ---- Data over the protected link -------------------------------------- */

static unsigned arp_request(uint8_t *f, uint32_t target)
{
    uint8_t *a = f + 14;

    eth_header(f, BROADCAST, 0x0806);
    put_be16(a, 1);
    put_be16(a + 2, 0x0800);
    a[4] = 6;
    a[5] = 4;
    put_be16(a + 6, 1);
    memcpy(a + 8, me, 6);
    put_be32(a + 14, WIFISIM_CLIENT_IP);
    memset(a + 18, 0, 6);
    put_be32(a + 24, target);
    return 42;
}

static void test_ccmp(void)
{
    uint8_t f[64], replay[WIFISIM_FRAME_MAX];
    unsigned n, replay_length, sealed, failures;

    join_wpa2();
    check(link_up, "ccmp: joined");

    inbox_count = 0;
    sealed = sim.sealed;
    n = arp_request(f, WIFISIM_ROUTER_IP);
    check(send_ethernet(f, n) == WIFISIM_OK, "ccmp: ARP sent");
    check((sim.air[1] & IEEE80211_FC_PROTECTED) && sim.air_length == 24 + 8 + 8 + 28 + 8
          && memcmp(sim.air + 24, "\xAA\xAA\x03", 3) != 0,
          "ccmp: on the air it is protected, its LLC not readable");
    pump();
    check(sim.sealed == sealed + 2, "ccmp: sealed both ways");
    check(inbox_count == 1 && inbox_length[0] >= 42
          && get_be16(inbox[0] + 12) == 0x0806
          && get_be16(inbox[0] + 20) == 2
          && memcmp(inbox[0] + 22, ROUTER_MAC, 6) == 0
          && get_be32(inbox[0] + 28) == WIFISIM_ROUTER_IP
          && memcmp(inbox[0], me, 6) == 0,
          "ccmp: ARP answered, opened at the radio");

    /* Control: the same frame again, its packet number already seen. */
    memcpy(replay, sim.air, sim.air_length);
    replay_length = sim.air_length;
    inbox_count = 0;
    check(wifisim_send(&sim, replay, replay_length) == WIFISIM_OK
          && sim.replays == 1, "control: a replayed frame refused");
    pump();
    check(inbox_count == 0, "control: no answer to the replay");

    /* Control: a radio holding the wrong key. */
    failures = sim.ccmp_failures;
    sim.pairwise.key[0] ^= 1;
    inbox_count = 0;
    n = arp_request(f, WIFISIM_ROUTER_IP);
    send_ethernet(f, n);
    pump();
    check(sim.ccmp_failures == failures + 1 && inbox_count == 0,
          "control: sealed under a wrong key, refused, no answer");
    sim.pairwise.key[0] ^= 1;

    /* And an unprotected frame once keyed is refused. */
    {
        unsigned refused = sim.refused;
        uint8_t plain[WIFISIM_FRAME_MAX];
        unsigned m = ieee80211_from_ethernet(plain, sizeof plain, f, n,
                                             sta.bss.bssid, 99);

        sim.pairwise.set = false;          /* the radio sends it clear */
        wifisim_send(&sim, plain, m);
        sim.pairwise.set = true;
        pump();
        check(sim.refused == refused + 1 && inbox_count == 0,
              "control: a clear frame after the handshake refused");
    }
}

/* ---- DHCP --------------------------------------------------------------- */

static unsigned dhcp_message(uint8_t *f, unsigned type, bool broadcast,
                             uint32_t requested, uint32_t server)
{
    uint8_t *d = f + 42;
    unsigned at = 240;

    memset(d, 0, 300);
    d[0] = 1;
    d[1] = 1;
    d[2] = 6;
    put_be32(d + 4, 0xC0FFEE01u);
    put_be16(d + 10, broadcast ? 0x8000 : 0);
    memcpy(d + 28, me, 6);
    put_be32(d + 236, 0x63825363u);
    d[at++] = 53; d[at++] = 1; d[at++] = (uint8_t)type;
    if (requested) {
        d[at++] = 50; d[at++] = 4; put_be32(d + at, requested); at += 4;
    }
    if (server) {
        d[at++] = 54; d[at++] = 4; put_be32(d + at, server); at += 4;
    }
    d[at++] = 255;
    return udp_packet(f, BROADCAST, 0, 0xFFFFFFFFu, 68, 67, 300);
}

/* The option `code` in a DHCP reply, its length in `*n`. */
static const uint8_t *dhcp_option(const uint8_t *d, unsigned length,
                                  unsigned code, unsigned *n)
{
    unsigned at = 240;

    while (at + 2 <= length && d[at] != 255) {
        if (d[at] == 0) {
            at++;
            continue;
        }
        if (d[at] == code) {
            *n = d[at + 1];
            return d + at + 2;
        }
        at += 2u + d[at + 1];
    }
    return 0;
}

static bool dhcp_reply(unsigned i, unsigned type, uint32_t yiaddr,
                       uint32_t *to, const uint8_t **mac)
{
    uint16_t sport, dport;
    const uint8_t *d, *o;
    unsigned n, len;

    if (!read_udp(i, &sport, &dport, &d, &n, to) || sport != 67 || dport != 68
        || n < 240 || d[0] != 2 || get_be32(d + 4) != 0xC0FFEE01u
        || get_be32(d + 16) != yiaddr || memcmp(d + 28, me, 6) != 0) {
        return false;
    }
    *mac = inbox[i];
    o = dhcp_option(d, n, 53, &len);
    if (o == 0 || len != 1 || o[0] != type) {
        return false;
    }
    o = dhcp_option(d, n, 54, &len);
    return o != 0 && len == 4 && get_be32(o) == WIFISIM_ROUTER_IP;
}

static void test_dhcp(void)
{
    uint8_t f[400];
    const uint8_t *mac, *d, *o;
    uint32_t to;
    uint16_t sp, dp;
    unsigned n, len;
    uint64_t group_pn;

    join_wpa2();

    /* DISCOVER asking for a broadcast answer: the OFFER comes under the
     * GTK. */
    inbox_count = 0;
    group_pn = sim.group[sim.gtk_index].rx_pn;
    send_ethernet(f, dhcp_message(f, 1, true, 0, 0));
    pump();
    check(inbox_count == 1 && dhcp_reply(0, 2, WIFISIM_CLIENT_IP, &to, &mac)
          && to == 0xFFFFFFFFu && memcmp(mac, BROADCAST, 6) == 0,
          "dhcp: OFFER of 10.77.0.2, broadcast");
    check(sim.group[sim.gtk_index].rx_pn == group_pn + 1,
          "dhcp: the broadcast opened under the GTK");
    if (inbox_count == 1 && read_udp(0, &sp, &dp, &d, &n, &to)) {
        o = dhcp_option(d, n, 51, &len);
        check(o && len == 4 && get_be32(o) == 3600, "dhcp: an hour's lease");
        o = dhcp_option(d, n, 1, &len);
        check(o && len == 4 && get_be32(o) == 0xFFFFFF00u, "dhcp: /24");
        o = dhcp_option(d, n, 3, &len);
        check(o && len == 4 && get_be32(o) == WIFISIM_ROUTER_IP,
              "dhcp: router 10.77.0.1");
        o = dhcp_option(d, n, 6, &len);
        check(o && len == 4 && get_be32(o) == WIFISIM_ROUTER_IP,
              "dhcp: resolver 10.77.0.1");
    }

    /* REQUEST, unicast answer. */
    inbox_count = 0;
    send_ethernet(f, dhcp_message(f, 3, false, WIFISIM_CLIENT_IP,
                                  WIFISIM_ROUTER_IP));
    pump();
    check(inbox_count == 1 && dhcp_reply(0, 5, WIFISIM_CLIENT_IP, &to, &mac)
          && to == WIFISIM_CLIENT_IP && memcmp(mac, me, 6) == 0 && sim.leased,
          "dhcp: ACK, to 10.77.0.2");

    /* Control: another address asked for is refused. */
    inbox_count = 0;
    send_ethernet(f, dhcp_message(f, 3, false, 0x0A4D0009u, WIFISIM_ROUTER_IP));
    pump();
    check(inbox_count == 1 && dhcp_reply(0, 6, 0, &to, &mac)
          && to == 0xFFFFFFFFu, "control: 10.77.0.9 asked for, NAK");

    /* Control: a REQUEST for another server's offer is not ours. */
    inbox_count = 0;
    send_ethernet(f, dhcp_message(f, 3, false, WIFISIM_CLIENT_IP, 0x0A4D0063u));
    pump();
    check(inbox_count == 0, "control: another server's REQUEST unanswered");
}

/* ---- Ping and DNS --------------------------------------------------------- */

static void test_ping(void)
{
    uint8_t f[200], *icmp = f + 34;
    const uint8_t *l4;
    unsigned proto, l4n, n;
    uint32_t to;

    join_wpa2();

    icmp[0] = 8;
    icmp[1] = 0;
    put_be16(icmp + 2, 0);
    put_be16(icmp + 4, 0x4B53);
    put_be16(icmp + 6, 7);
    memcpy(icmp + 8, "abcdefghijklmnopqrstuvwxyz012345", 32);
    put_be16(icmp + 2, fold(sum_bytes(0, icmp, 40)));
    n = ip_packet(f, ROUTER_MAC, WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP, 1, 40);

    inbox_count = 0;
    send_ethernet(f, n);
    pump();
    check(inbox_count == 1 && read_ip(0, &proto, &l4, &l4n, &to) && proto == 1
          && to == WIFISIM_CLIENT_IP && l4n == 40 && l4[0] == 0
          && get_be16(l4 + 4) == 0x4B53 && get_be16(l4 + 6) == 7
          && memcmp(l4 + 8, icmp + 8, 32) == 0 && fold(sum_bytes(0, l4, 40)) == 0,
          "ping: echo reply with the same id, sequence and data");

    /* Control: a bad checksum is not answered. */
    icmp[10] ^= 0xFF;
    inbox_count = 0;
    send_ethernet(f, n);
    pump();
    check(inbox_count == 0, "control: a bad ICMP checksum, no reply");
}

static unsigned dns_query(uint8_t *f, const char *name, uint16_t type)
{
    uint8_t *d = f + 42;
    unsigned at = 12;
    const char *p = name;

    memset(d, 0, 12);
    put_be16(d, 0xBEEF);
    put_be16(d + 2, 0x0100);                 /* recursion desired */
    put_be16(d + 4, 1);
    while (*p) {
        const char *dot = strchr(p, '.');
        unsigned l = dot ? (unsigned)(dot - p) : (unsigned)strlen(p);

        d[at++] = (uint8_t)l;
        memcpy(d + at, p, l);
        at += l;
        p += l + (dot ? 1 : 0);
    }
    d[at++] = 0;
    put_be16(d + at, type);
    put_be16(d + at + 2, 1);
    at += 4;
    return udp_packet(f, ROUTER_MAC, WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP,
                      5353, 53, at);
}

static void test_dns(void)
{
    uint8_t f[400];
    const uint8_t *d;
    uint16_t sp, dp;
    unsigned n, refused;
    uint32_t to;

    join_wpa2();

    inbox_count = 0;
    send_ethernet(f, dns_query(f, "kosmos.test", 1));
    pump();
    check(inbox_count == 1 && read_udp(0, &sp, &dp, &d, &n, &to) && sp == 53
          && dp == 5353 && get_be16(d) == 0xBEEF && (get_be16(d + 2) & 0x8000)
          && (get_be16(d + 2) & 0x000F) == 0 && get_be16(d + 6) == 1
          && n == 12 + 13 + 4 + 16
          && get_be32(d + n - 4) == WIFISIM_ROUTER_IP,
          "dns: kosmos.test is 10.77.0.1");

    inbox_count = 0;
    send_ethernet(f, dns_query(f, "KOSMOS.Test", 1));
    pump();
    check(inbox_count == 1 && read_udp(0, &sp, &dp, &d, &n, &to)
          && get_be16(d + 6) == 1, "dns: names are not case-sensitive");

    inbox_count = 0;
    send_ethernet(f, dns_query(f, "example.com", 1));
    pump();
    check(inbox_count == 1 && read_udp(0, &sp, &dp, &d, &n, &to)
          && (get_be16(d + 2) & 0x000F) == 3 && get_be16(d + 6) == 0,
          "dns: every other name is NXDOMAIN");

    /* Control: a label longer than the packet. */
    refused = sim.refused;
    n = dns_query(f, "kosmos.test", 1);
    f[42 + 12] = 60;
    put_be16(f + 40, 0);                     /* no UDP checksum to redo */
    inbox_count = 0;
    send_ethernet(f, n);
    pump();
    check(inbox_count == 0 && sim.refused == refused + 1,
          "control: a label past the end refused");
}

/* ---- TCP ------------------------------------------------------------------ */

static unsigned tcp_segment(uint8_t *f, uint16_t sport, uint16_t dport,
                            uint32_t seq, uint32_t ack, unsigned flags,
                            const char *data)
{
    uint8_t *t = f + 34;
    unsigned n = data ? (unsigned)strlen(data) : 0;

    put_be16(t, sport);
    put_be16(t + 2, dport);
    put_be32(t + 4, seq);
    put_be32(t + 8, ack);
    t[12] = 5 << 4;
    t[13] = (uint8_t)flags;
    put_be16(t + 14, 65535);
    put_be16(t + 16, 0);
    put_be16(t + 18, 0);
    memcpy(t + 20, data ? data : "", n);
    put_be16(t + 16, fold(pseudo(WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP, 6, 20 + n)
                          + sum_bytes(0, t, 20 + n)));
    return ip_packet(f, ROUTER_MAC, WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP, 6,
                     20 + n);
}

struct seg {
    uint16_t sport, dport;
    uint32_t seq, ack;
    unsigned flags;
    const uint8_t *data;
    unsigned n;
    unsigned header;
};

static bool read_tcp(unsigned i, struct seg *s)
{
    unsigned proto, l4n;
    const uint8_t *t;
    uint32_t to;

    if (!read_ip(i, &proto, &t, &l4n, &to) || proto != 6 || l4n < 20
        || to != WIFISIM_CLIENT_IP
        || fold(pseudo(WIFISIM_ROUTER_IP, to, 6, l4n) + sum_bytes(0, t, l4n)) != 0) {
        return false;
    }
    s->sport = get_be16(t);
    s->dport = get_be16(t + 2);
    s->seq = get_be32(t + 4);
    s->ack = get_be32(t + 8);
    s->header = (unsigned)(t[12] >> 4) * 4;
    s->flags = t[13];
    s->data = t + s->header;
    s->n = l4n - s->header;
    return true;
}

static bool contains(const uint8_t *p, unsigned n, const char *text)
{
    unsigned m = (unsigned)strlen(text);

    for (unsigned i = 0; i + m <= n; i++) {
        if (memcmp(p + i, text, m) == 0) {
            return true;
        }
    }
    return false;
}

/* SYN, SYN-ACK, ACK; the next sequence number of each side in `*mine`
 * and `*theirs`. */
static bool handshake(uint16_t port, uint32_t *mine, uint32_t *theirs)
{
    uint8_t f[200];
    struct seg s;

    inbox_count = 0;
    send_ethernet(f, tcp_segment(f, port, 80, 1000, 0, 0x02, 0));
    pump();
    if (inbox_count != 1 || !read_tcp(0, &s) || s.flags != (0x02 | 0x10)
        || s.ack != 1001 || s.sport != 80 || s.dport != port
        || s.header != 24 || s.data[-4] != 2 || get_be16(s.data - 2) != 1460) {
        return false;
    }
    *mine = 1001;
    *theirs = s.seq + 1;
    inbox_count = 0;
    send_ethernet(f, tcp_segment(f, port, 80, *mine, *theirs, 0x10, 0));
    pump();
    return inbox_count == 0 && sim.tcp.state == WIFISIM_TCP_ESTABLISHED;
}

static void test_tcp(void)
{
    uint8_t f[400];
    struct seg s;
    uint32_t mine, theirs;
    const char *get = "GET / HTTP/1.0\r\nHost: kosmos.test\r\n\r\n";

    join_wpa2();

    check(handshake(40000, &mine, &theirs), "tcp: SYN, SYN-ACK with MSS, ACK");

    /* Control: a second connection while one is open is reset. */
    inbox_count = 0;
    send_ethernet(f, tcp_segment(f, 40001, 80, 5000, 0, 0x02, 0));
    pump();
    check(inbox_count == 1 && read_tcp(0, &s) && (s.flags & 0x04)
          && s.ack == 5001 && sim.tcp.state == WIFISIM_TCP_ESTABLISHED,
          "control: a second connection reset, the first kept");

    inbox_count = 0;
    send_ethernet(f, tcp_segment(f, 40000, 80, mine, theirs, 0x18, get));
    mine += (uint32_t)strlen(get);
    pump();
    check(inbox_count == 1 && read_tcp(0, &s) && s.seq == theirs
          && s.ack == mine && (s.flags & 0x01) && (s.flags & 0x10)
          && contains(s.data, s.n, "HTTP/1.0 200 OK")
          && contains(s.data, s.n, "Hello from Kosmos Wi-Fi"),
          "tcp: GET / answered with the page and a FIN");
    theirs = s.seq + s.n + 1;

    inbox_count = 0;
    send_ethernet(f, tcp_segment(f, 40000, 80, mine, theirs, 0x11, 0));
    pump();
    check(inbox_count == 1 && read_tcp(0, &s) && s.flags == 0x10
          && s.ack == mine + 1, "tcp: our FIN acknowledged");
    check(sim.tcp.state == WIFISIM_TCP_LISTEN && sim.tcp.served == 1,
          "tcp: closed both ways, listening again");

    /* Another path, another connection. */
    check(handshake(40002, &mine, &theirs), "tcp: a second connection");
    inbox_count = 0;
    send_ethernet(f, tcp_segment(f, 40002, 80, mine, theirs, 0x18,
                                 "GET /nothing HTTP/1.0\r\n\r\n"));
    pump();
    check(inbox_count == 1 && read_tcp(0, &s)
          && contains(s.data, s.n, "404 Not Found"), "tcp: another path, 404");

    /* Its answer not acknowledged: sent again after a second. */
    inbox_count = 0;
    advance_until(1050, 0);
    check(inbox_count >= 1 && read_tcp(0, &s) && s.seq == theirs
          && contains(s.data, s.n, "404 Not Found"),
          "tcp: the answer sent again when not acknowledged");
    inbox_count = 0;
    advance_until(5000, 0);
    check(sim.tcp.state == WIFISIM_TCP_LISTEN && sim.tcp.resets >= 2,
          "tcp: given up with a reset after its tries");

    /* Another port. */
    inbox_count = 0;
    send_ethernet(f, tcp_segment(f, 40003, 81, 7000, 0, 0x02, 0));
    pump();
    check(inbox_count == 1 && read_tcp(0, &s) && s.flags == (0x04 | 0x10)
          && s.ack == 7001 && s.sport == 81, "tcp: port 81 reset");

    /* Control: a bad checksum is not answered at all. */
    inbox_count = 0;
    {
        unsigned n = tcp_segment(f, 40004, 80, 1, 0, 0x02, 0);

        f[34 + 4] ^= 0x55;
        send_ethernet(f, n);
    }
    pump();
    check(inbox_count == 0 && sim.tcp.state == WIFISIM_TCP_LISTEN,
          "control: a bad TCP checksum, nothing");
}

/* ---- The group key handshake ------------------------------------------ */

static void test_rekey(void)
{
    uint8_t f[400];
    const uint8_t *mac;
    uint32_t to;
    uint8_t old_index;

    start(false, 60);
    check(!wifisim_rekey(&sim), "control: no rekey with nobody keyed");

    join_wpa2();
    old_index = sim.gtk_index;
    check(wifisim_rekey(&sim), "rekey: started");
    pump();
    check(sim.rekeys == 1 && sim.client.state == WIFISIM_CLIENT_KEYED
          && sim.gtk_index != old_index, "rekey: the new GTK in use");
    check(installs_group == 2 && sim.group[sim.gtk_index].set
          && memcmp(sim.group[sim.gtk_index].key, sim.gtk, 16) == 0,
          "rekey: the station installed it at its index");
    check(sim.opened >= 2, "rekey: its messages went protected");

    inbox_count = 0;
    send_ethernet(f, dhcp_message(f, 1, true, 0, 0));
    pump();
    check(inbox_count == 1 && dhcp_reply(0, 2, WIFISIM_CLIENT_IP, &to, &mac)
          && sim.group[sim.gtk_index].rx_pn == 1,
          "rekey: a broadcast opened under the new GTK");

    /* The station not answering: three tries, then reason 16. */
    sim.pairwise.key[0] ^= 1;             /* the radio cannot open them */
    check(wifisim_rekey(&sim), "rekey: a second");
    advance_until(4000, 0);
    check(sim.client.state == WIFISIM_CLIENT_NONE
          && sim.last_deauth_reason == 16,
          "rekey: not answered, sent away with reason 16");
}

/* ---- Malformed frames, ending on an unmapped page --------------------- */

/* Every prefix of `f` sent, ending where the guard page begins. */
static void prefixes(const uint8_t *f, unsigned n)
{
    for (unsigned i = 0; i <= n; i++) {
        wifisim_send(&sim, edge(f, i), i);
        pump();
    }
}

/* An 802.11 data frame of the Ethernet frame. */
static unsigned as_data(uint8_t *out, const uint8_t *eth, unsigned n)
{
    return ieee80211_from_ethernet(out, WIFISIM_FRAME_MAX, eth, n,
                                   sta.bss.bssid, 7);
}

static void test_malformed(void)
{
    uint8_t f[600], d[WIFISIM_FRAME_MAX], m[300];
    unsigned n;

    if (!guard_init()) {
        check(0, "malformed: a guard page");
        return;
    }

    check(wifisim_send(&sim, edge(f, 0), 0) == WIFISIM_EFRAME
          && wifisim_send(&sim, edge(f, 9), 9) == WIFISIM_EFRAME,
          "malformed: shorter than a header refused");
    check(wifisim_send(&sim, f, WIFISIM_FRAME_MAX + 1) == WIFISIM_EFRAME,
          "malformed: longer than a frame refused");

    /* Management frames on channel 6. */
    start(false, 60);
    wifisim_tune(&sim, 6);
    n = ieee80211_build_probe_req(m, sizeof m, me, (const uint8_t *)"Kosmos WPA2",
                                  11, RATES, sizeof RATES, 1);
    prefixes(m, n);
    n = ieee80211_build_auth_open(m, sizeof m, sim.bss[1].bssid, me, 2);
    prefixes(m, n);
    {
        uint8_t rsn[24];
        unsigned r = ieee80211_build_rsn(rsn, sizeof rsn, IEEE80211_CIPHER_CCMP,
                                         IEEE80211_CIPHER_CCMP,
                                         IEEE80211_AKM_PSK, 0);

        n = ieee80211_build_assoc_req(m, sizeof m, sim.bss[1].bssid, me, 0x0011,
                                      10, (const uint8_t *)"Kosmos WPA2", 11,
                                      RATES, sizeof RATES, rsn, r, 3);
        prefixes(m, n);
        /* An RSN element whose length runs past the frame. */
        m[n - r + 1] = 200;
        prefixes(m, n);
    }
    n = ieee80211_build_deauth(m, sizeof m, sim.bss[1].bssid, me,
                               sim.bss[1].bssid, 3, 4);
    prefixes(m, n);
    check(1, "malformed: management frames, every prefix");

    /* EAPOL from a station waiting for message 2. */
    start(false, 60);
    connect("Kosmos WPA2", "not-the-password");
    advance_until(500, &link_up);
    check(sim.client.state == WIFISIM_CLIENT_MSG1_SENT,
          "malformed: a handshake under way");
    eth_header(f, sim.bss[1].bssid, IEEE80211_ETHERTYPE_EAPOL);
    {
        uint8_t nonce[32] = { 1 }, rsn[24];
        unsigned r = ieee80211_build_rsn(rsn, sizeof rsn, IEEE80211_CIPHER_CCMP,
                                         IEEE80211_CIPHER_CCMP,
                                         IEEE80211_AKM_PSK, 0);
        unsigned k = eapol_build_key(f + 14, sizeof f - 14,
                                     EAPOL_INFO_PAIRWISE | EAPOL_INFO_MIC | 2,
                                     0, sim.client.replay, nonce, 0, rsn, r);

        n = as_data(d, f, 14 + k);
        prefixes(d, n);
    }
    check(sim.handshakes == 0, "malformed: EAPOL, every prefix");

    /* The network behind an open access point, where clear frames reach
     * every reader. */
    start(false, 60);
    connect("Kosmos Open", 0);
    advance_until(2000, &link_up);
    check(link_up, "malformed: on the open network");

    n = arp_request(f, WIFISIM_ROUTER_IP);
    prefixes(d, as_data(d, f, n));
    n = dhcp_message(f, 1, true, 0, 0);
    prefixes(d, as_data(d, f, n));
    n = dns_query(f, "kosmos.test", 1);
    prefixes(d, as_data(d, f, n));
    n = tcp_segment(f, 41000, 80, 1, 0, 0x02, 0);
    prefixes(d, as_data(d, f, n));
    n = tcp_segment(f, 41000, 80, 2, 0, 0x18, "GET / HTTP/1.0\r\n\r\n");
    prefixes(d, as_data(d, f, n));
    {
        uint8_t *icmp = f + 34;

        memset(icmp, 0, 16);
        icmp[0] = 8;
        put_be16(icmp + 2, fold(sum_bytes(0, icmp, 16)));
        n = ip_packet(f, ROUTER_MAC, WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP, 1, 16);
        prefixes(d, as_data(d, f, n));
    }
    check(1, "malformed: ARP, DHCP, DNS, TCP and ICMP, every prefix");

    /*
     * Cut inside: the IPv4 and UDP lengths and checksums made to agree
     * with every shorter message, so the frame passes the outer readers
     * and it is the DHCP, DNS, ICMP and TCP readers that meet the edge.
     */
    dhcp_message(f, 3, false, WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP);
    for (unsigned i = 0; i <= 300; i++) {
        n = udp_packet(f, BROADCAST, 0, 0xFFFFFFFFu, 68, 67, i);
        n = as_data(d, f, n);
        wifisim_send(&sim, edge(d, n), n);
        pump();
    }
    {
        unsigned q = dns_query(f, "kosmos.test", 1) - 42;

        for (unsigned i = 0; i <= q; i++) {
            n = udp_packet(f, ROUTER_MAC, WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP,
                           5353, 53, i);
            n = as_data(d, f, n);
            wifisim_send(&sim, edge(d, n), n);
            pump();
        }
    }
    tcp_segment(f, 41001, 80, 2, 0, 0x18, "GET / HTTP/1.0\r\n\r\n");
    for (unsigned i = 0; i <= 38; i++) {
        uint8_t *t = f + 34;

        put_be16(t + 16, 0);
        put_be16(t + 16, fold(pseudo(WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP, 6, i)
                              + sum_bytes(0, t, i)));
        n = ip_packet(f, ROUTER_MAC, WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP, 6, i);
        n = as_data(d, f, n);
        wifisim_send(&sim, edge(d, n), n);
        pump();
    }
    for (unsigned i = 0; i <= 16; i++) {
        uint8_t *icmp = f + 34;

        memset(icmp, 0, 16);
        icmp[0] = 8;
        put_be16(icmp + 2, fold(sum_bytes(0, icmp, i)));
        n = ip_packet(f, ROUTER_MAC, WIFISIM_CLIENT_IP, WIFISIM_ROUTER_IP, 1, i);
        n = as_data(d, f, n);
        wifisim_send(&sim, edge(d, n), n);
        pump();
    }
    check(1, "malformed: DHCP, DNS, TCP and ICMP cut inside, every length");

    /* A whole frame of junk after the header, every length. */
    memset(d + 24, 0xAA, 400);
    d[0] = 0x08;
    d[1] = IEEE80211_FC_TO_DS;
    memcpy(d + 4, sim.bss[0].bssid, 6);
    memcpy(d + 10, me, 6);
    memcpy(d + 16, ROUTER_MAC, 6);
    prefixes(d, 424);
    check(1, "malformed: junk data frames");

    /* Still answering after all of it. */
    inbox_count = 0;
    n = arp_request(f, WIFISIM_ROUTER_IP);
    send_ethernet(f, n);
    pump();
    check(inbox_count == 1, "malformed: still answering");

    /* Control: from a station that is not associated, reason 7. */
    memcpy(d, (uint8_t[]){ 0x08, 0x01, 0, 0 }, 4);
    memcpy(d + 10, (uint8_t[]){ 0x02, 1, 2, 3, 4, 5 }, 6);
    wifisim_send(&sim, d, 40);
    check(sim.last_deauth_reason == 7,
          "control: a stranger's data answered with reason 7");
}

int main(void)
{
    test_scan();
    test_open();
    test_wpa2();
    test_wrong_password();
    test_ccmp();
    test_dhcp();
    test_ping();
    test_dns();
    test_tcp();
    test_rekey();
    test_malformed();

    printf("wifisim: %d checks, %d failed\n", checks + fails, fails);
    return fails != 0;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The station and the supplicant, walked through whole connections on the
 * host (`release1.md` R1-3, W3 and W4).
 *
 * The test plays the access point: it builds the beacons, answers
 * authentication and association, and sends the four-way handshake's
 * messages 1 and 3 and a group key message, checking every frame the
 * station sends back. The cryptography is faked - a PTK of mixed bytes, a
 * keyed checksum for the MIC, a key wrap that XORs and carries RFC 3394's
 * integrity value - because `eapol.c` takes it through `struct wpa_crypto`
 * and the real one is the Crypto Kit's, held to the 802.11 Annex J vectors
 * by `tools/test_crypto.c`. What is held here is the protocol: which frame
 * when, which bits, which counter, which key, and every way out.
 *
 * The walks: an open network; a WPA2 network; PSK-SHA256, whose MIC is
 * CMAC's; a wrong passphrase three ways (message 3 never comes, message 3
 * with a MIC this PMK cannot match, and the access point sending the
 * station away with reason 15); the strongest of two access points; a
 * hidden network; not found, needs a password, a passphrase for an open
 * network, WPA3 only; authentication and association refused or never
 * answered; message 3 sent again and a group key sent twice, answered and
 * not installed twice; a replayed message 3; an RSN element changed in
 * message 3; a timer that went stale; a connection asked for while
 * connected; and EAPOL frames malformed every way the reader refuses.
 */

#include <stdio.h>
#include <string.h>

#include "../user/servers/wifi/station.h"
#include "../user/include/bytes.h"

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

/* ---- The fake cryptography ------------------------------------------- */

static unsigned sha1_mics, cmac_mics;

static void fake_ptk(const uint8_t pmk[32], const uint8_t aa[6],
                     const uint8_t spa[6], const uint8_t anonce[32],
                     const uint8_t snonce[32], bool sha256, uint8_t ptk[48])
{
    for (unsigned i = 0; i < 48; i++) {
        ptk[i] = (uint8_t)(pmk[i % 32] ^ aa[i % 6] ^ (spa[i % 6] << 1)
                           ^ anonce[i % 32] ^ snonce[(i + 7) % 32]
                           ^ (i * 31u) ^ (sha256 ? 0x5Au : 0));
    }
}

/* FNV-1a over the key and the bytes, four lanes of it. */
static void fake_mic(const uint8_t kck[16], const uint8_t *data,
                     unsigned length, uint8_t mic[16], uint32_t seed)
{
    for (unsigned lane = 0; lane < 4; lane++) {
        uint32_t h = 2166136261u ^ seed ^ lane * 0x9E3779B9u;

        for (unsigned i = 0; i < 16; i++) {
            h = (h ^ kck[i]) * 16777619u;
        }
        for (unsigned i = 0; i < length; i++) {
            h = (h ^ data[i]) * 16777619u;
        }
        put_le32(mic + 4 * lane, h);
    }
}

static void fake_mic_sha1(const uint8_t kck[16], const uint8_t *data,
                          unsigned length, uint8_t mic[16])
{
    sha1_mics++;
    fake_mic(kck, data, length, mic, 1);
}

static void fake_mic_cmac(const uint8_t kck[16], const uint8_t *data,
                          unsigned length, uint8_t mic[16])
{
    cmac_mics++;
    fake_mic(kck, data, length, mic, 2);
}

/* RFC 3394's default integrity value, A6 eight times, then the data, all
 * XORed with the KEK. */
static unsigned fake_wrap(const uint8_t kek[16], const uint8_t *in,
                          unsigned length, uint8_t *out)
{
    for (unsigned i = 0; i < 8; i++) {
        out[i] = (uint8_t)(0xA6 ^ kek[i % 16]);
    }
    for (unsigned i = 0; i < length; i++) {
        out[8 + i] = (uint8_t)(in[i] ^ kek[(8 + i) % 16]);
    }
    return length + 8;
}

static bool fake_unwrap(const uint8_t kek[16], const uint8_t *in,
                        unsigned in_length, uint8_t *out)
{
    for (unsigned i = 0; i < 8; i++) {
        if ((uint8_t)(in[i] ^ kek[i % 16]) != 0xA6) {
            return false;
        }
    }
    for (unsigned i = 8; i < in_length; i++) {
        out[i - 8] = (uint8_t)(in[i] ^ kek[i % 16]);
    }
    return true;
}

static const struct wpa_crypto CRYPTO = {
    fake_ptk, fake_mic_sha1, fake_mic_cmac, fake_unwrap
};

/* ---- The access point the test plays --------------------------------- */

static const uint8_t STA[6] = { 0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC };

struct ap {
    uint8_t  bssid[6];
    char     ssid[33];
    uint8_t  channel;
    int      rssi;
    bool     secured;
    bool     hidden;
    bool     ht, wmm;           /* 802.11n, and what it needs */
    uint32_t akm;
    uint16_t rsn_caps;
    uint8_t  pmk[32];
    uint8_t  rsn[24];
    unsigned rsn_length;
    uint8_t  anonce[32];
    uint64_t replay;
    uint8_t  ptk[48];
    uint8_t  gtk[16];
    uint8_t  gtk_index;
    uint16_t seq;
};

static void ap_init(struct ap *a, uint8_t last, const char *ssid,
                    uint8_t channel, int rssi, bool secured, uint8_t pmk_byte)
{
    memset(a, 0, sizeof *a);
    a->bssid[0] = 0x00; a->bssid[1] = 0x11; a->bssid[2] = 0x22;
    a->bssid[3] = 0x33; a->bssid[4] = 0x44; a->bssid[5] = last;
    strcpy(a->ssid, ssid);
    a->channel = channel;
    a->rssi = rssi;
    a->secured = secured;
    a->akm = IEEE80211_AKM_PSK;
    memset(a->pmk, pmk_byte, 32);
    for (unsigned i = 0; i < 32; i++) {
        a->anonce[i] = (uint8_t)(0xA0 + i);
    }
    for (unsigned i = 0; i < 16; i++) {
        a->gtk[i] = (uint8_t)(0x60 + i);
    }
    a->gtk_index = 1;
}

static void ap_rsn(struct ap *a)
{
    a->rsn_length = ieee80211_build_rsn(a->rsn, sizeof a->rsn,
                                        IEEE80211_CIPHER_CCMP,
                                        IEEE80211_CIPHER_CCMP, a->akm,
                                        a->rsn_caps);
}

static unsigned mgmt(struct ap *a, uint8_t *f, unsigned subtype,
                     const uint8_t *to)
{
    f[0] = (uint8_t)(subtype << 4);
    f[1] = 0;
    f[2] = 0; f[3] = 0;
    memcpy(f + 4, to, 6);
    memcpy(f + 10, a->bssid, 6);
    memcpy(f + 16, a->bssid, 6);
    put_le16(f + 22, (uint16_t)(a->seq++ << 4));
    return 24;
}

/* A beacon, or a probe response to the station: the name (none when
 * hidden and a beacon), rates, the channel, and RSN when secured. */
static unsigned ap_beacon(struct ap *a, uint8_t *f, bool probe_resp)
{
    static const uint8_t bcast[6] = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
    unsigned n = mgmt(a, f, probe_resp ? IEEE80211_PROBE_RESP
                                       : IEEE80211_BEACON,
                      probe_resp ? STA : bcast);
    unsigned ssid = (a->hidden && !probe_resp) ? 0 : (unsigned)strlen(a->ssid);

    memset(f + n, 0, 8);
    n += 8;
    put_le16(f + n, 100);
    put_le16(f + n + 2, (uint16_t)(IEEE80211_CAP_ESS
                                   | (a->secured ? IEEE80211_CAP_PRIVACY : 0)));
    n += 4;
    f[n++] = 0;
    f[n++] = (uint8_t)ssid;
    memcpy(f + n, a->ssid, ssid);
    n += ssid;
    f[n++] = 1; f[n++] = 4;
    f[n++] = 0x82; f[n++] = 0x84; f[n++] = 0x8B; f[n++] = 0x96;
    f[n++] = 3; f[n++] = 1; f[n++] = a->channel;
    if (a->secured) {
        ap_rsn(a);
        memcpy(f + n, a->rsn, a->rsn_length);
        n += a->rsn_length;
    }
    if (a->ht) {
        memset(f + n, 0, 28);
        f[n] = 45; f[n + 1] = 26;
        f[n + 4] = 0x1B;                    /* bundles of 64 KB, 8 us apart */
        f[n + 5] = f[n + 6] = 0xFF;
        n += 28;
        memset(f + n, 0, 24);
        f[n] = 61; f[n + 1] = 22;
        f[n + 2] = a->channel;
        f[n + 4] = 3;                       /* others without 802.11n here */
        n += 24;
    }
    if (a->wmm) {
        static const uint8_t wmm[9] = { 221, 7, 0, 0x50, 0xF2, 2, 1, 1, 0 };

        memcpy(f + n, wmm, 9);
        n += 9;
    }
    return n;
}

static unsigned ap_auth(struct ap *a, uint8_t *f, uint16_t status)
{
    unsigned n = mgmt(a, f, IEEE80211_AUTH, STA);

    put_le16(f + n, 0);
    put_le16(f + n + 2, 2);
    put_le16(f + n + 4, status);
    return n + 6;
}

static unsigned ap_assoc(struct ap *a, uint8_t *f, uint16_t status)
{
    unsigned n = mgmt(a, f, IEEE80211_ASSOC_RESP, STA);

    put_le16(f + n, IEEE80211_CAP_ESS);
    put_le16(f + n + 2, status);
    put_le16(f + n + 4, 0xC001);
    return n + 6;
}

static unsigned ap_leave(struct ap *a, uint8_t *f, bool deauth,
                         uint16_t reason)
{
    unsigned n = mgmt(a, f, deauth ? IEEE80211_DEAUTH : IEEE80211_DISASSOC,
                      STA);

    put_le16(f + n, reason);
    return n + 2;
}

static unsigned ap_version(const struct ap *a)
{
    return a->akm == IEEE80211_AKM_PSK_SHA256 ? EAPOL_VERSION_CMAC
                                              : EAPOL_VERSION_SHA1;
}

static void ap_sign(const struct ap *a, uint8_t *f, unsigned n,
                    const uint8_t *kck)
{
    uint8_t sum[16];

    if (ap_version(a) == EAPOL_VERSION_CMAC) {
        fake_mic_cmac(kck, f, n, sum);
    } else {
        fake_mic_sha1(kck, f, n, sum);
    }
    memcpy(f + EAPOL_MIC_OFFSET, sum, 16);
}

static unsigned ap_msg1(struct ap *a, uint8_t *f)
{
    return eapol_build_key(f, 512, (uint16_t)(ap_version(a)
                           | EAPOL_INFO_PAIRWISE | EAPOL_INFO_ACK),
                           16, ++a->replay, a->anonce, 0, 0, 0);
}

/* The key data of message 3 or a group message: the elements given, the
 * GTK KDE, padded to eight bytes, wrapped with the KEK. */
static unsigned ap_key_data(const struct ap *a, uint8_t *out,
                            const uint8_t *rsn, unsigned rsn_length,
                            const uint8_t *gtk)
{
    uint8_t plain[128];
    unsigned n = 0;

    if (rsn_length) {
        memcpy(plain, rsn, rsn_length);
        n = rsn_length;
    }
    if (gtk != 0) {
        plain[n++] = 0xDD; plain[n++] = 22;
        plain[n++] = 0x00; plain[n++] = 0x0F; plain[n++] = 0xAC;
        plain[n++] = 0x01;
        plain[n++] = (uint8_t)(a->gtk_index | 0x04);
        plain[n++] = 0;
        memcpy(plain + n, gtk, 16);
        n += 16;
    }
    if (n % 8 != 0 || n < 16) {
        plain[n++] = 0xDD;
        while (n % 8 != 0 || n < 16) {
            plain[n++] = 0;
        }
    }
    return fake_wrap(a->ptk + 16, plain, n, out);
}

static unsigned ap_msg3_with(struct ap *a, uint8_t *f, const uint8_t *rsn,
                             unsigned rsn_length, const uint8_t *kck)
{
    uint8_t data[160], rsc[8] = { 5, 0, 0, 0, 0, 0, 0, 0 };
    unsigned dn = ap_key_data(a, data, rsn, rsn_length, a->gtk);
    unsigned n = eapol_build_key(f, 512, (uint16_t)(ap_version(a)
                                 | EAPOL_INFO_PAIRWISE | EAPOL_INFO_INSTALL
                                 | EAPOL_INFO_ACK | EAPOL_INFO_MIC
                                 | EAPOL_INFO_SECURE | EAPOL_INFO_ENCRYPTED),
                                 16, ++a->replay, a->anonce, rsc, data, dn);

    ap_sign(a, f, n, kck);
    return n;
}

static unsigned ap_msg3(struct ap *a, uint8_t *f)
{
    return ap_msg3_with(a, f, a->rsn, a->rsn_length, a->ptk);
}

static unsigned ap_group1(struct ap *a, uint8_t *f)
{
    uint8_t data[160];
    unsigned dn = ap_key_data(a, data, 0, 0, a->gtk);
    unsigned n = eapol_build_key(f, 512, (uint16_t)(ap_version(a)
                                 | EAPOL_INFO_ACK | EAPOL_INFO_MIC
                                 | EAPOL_INFO_SECURE | EAPOL_INFO_ENCRYPTED),
                                 16, ++a->replay, 0, 0, data, dn);

    ap_sign(a, f, n, a->ptk);
    return n;
}

/* The access point's half of message 2: its PTK from the station's SNonce,
 * and whether the MIC is good under it - which is what a wrong passphrase
 * fails. */
static bool ap_take_msg2(struct ap *a, const uint8_t *eapol, unsigned n,
                         uint8_t snonce_out[32])
{
    struct eapol_key k;
    uint8_t copy[512], want[16];

    if (eapol_parse_key(eapol, n, &k) != EAPOL_OK) {
        return false;
    }
    memcpy(snonce_out, k.nonce, 32);
    fake_ptk(a->pmk, a->bssid, STA, a->anonce, k.nonce,
             a->akm == IEEE80211_AKM_PSK_SHA256, a->ptk);
    memcpy(copy, eapol, k.length);
    memset(copy + EAPOL_MIC_OFFSET, 0, 16);
    if (ap_version(a) == EAPOL_VERSION_CMAC) {
        fake_mic_cmac(a->ptk, copy, k.length, want);
    } else {
        fake_mic_sha1(a->ptk, copy, k.length, want);
    }
    return memcmp(want, k.mic, 16) == 0;
}

static bool ap_mic_good(const struct ap *a, const uint8_t *eapol, unsigned n)
{
    struct eapol_key k;
    uint8_t copy[512], want[16];

    if (eapol_parse_key(eapol, n, &k) != EAPOL_OK) {
        return false;
    }
    memcpy(copy, eapol, k.length);
    memset(copy + EAPOL_MIC_OFFSET, 0, 16);
    if (ap_version(a) == EAPOL_VERSION_CMAC) {
        fake_mic_cmac(a->ptk, copy, k.length, want);
    } else {
        fake_mic_sha1(a->ptk, copy, k.length, want);
    }
    return memcmp(want, k.mic, 16) == 0;
}

/* ---- Driving the station --------------------------------------------- */

static struct station st;
static struct station_out out;
static uint64_t now;

static const struct station_config CONFIG = {
    .addr = { 0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC },
    .rates = { 0x82, 0x84, 0x8B, 0x96, 0x0C, 0x12, 0x18, 0x24,
               0x30, 0x48, 0x60, 0x6C },
    .rate_count = 12,
    .channels = { 1, 6, 11 },
    .channel_count = 3,
    .dwell = 50,
    .auth_timeout = 100,
    .assoc_timeout = 100,
    .handshake_timeout = 1000,
    .tries = 3,
};

static void reset(void)
{
    station_init(&st, &CONFIG, &CRYPTO);
    now = 1000;
}

static void step(struct station_event *e)
{
    e->now = now;
    station_step(&st, e, &out);
}

static unsigned count(enum station_action_kind k)
{
    unsigned n = 0;

    for (unsigned i = 0; i < out.count; i++) {
        n += out.act[i].kind == k;
    }
    return n;
}

static const struct station_action *find(enum station_action_kind k)
{
    for (unsigned i = 0; i < out.count; i++) {
        if (out.act[i].kind == k) {
            return &out.act[i];
        }
    }
    return 0;
}

/* The bytes of the n-th send of kind `k`, and their length. */
static const uint8_t *sent_frame(enum station_action_kind k, unsigned nth,
                                 unsigned *length)
{
    for (unsigned i = 0; i < out.count; i++) {
        if (out.act[i].kind == k && nth-- == 0) {
            *length = out.frame_length[out.act[i].slot];
            return out.frame[out.act[i].slot];
        }
    }
    *length = 0;
    return 0;
}

static void connect(const char *ssid, bool secured, uint8_t pmk_byte)
{
    struct station_event e = { .kind = STATION_EV_CONNECT };

    e.ssid_length = (unsigned)strlen(ssid);
    memcpy(e.ssid, ssid, e.ssid_length);
    e.secured = secured;
    memset(e.pmk, pmk_byte, 32);
    step(&e);
}

static void frame(const uint8_t *f, unsigned n, int rssi, uint8_t channel)
{
    struct station_event e = { .kind = STATION_EV_FRAME };

    e.data = f;
    e.length = n;
    e.rssi = rssi;
    e.channel = channel;
    step(&e);
}

static void fire(void)
{
    struct station_event e = { .kind = STATION_EV_TIMER };

    now = st.deadline;
    step(&e);
}

static void eapol_from(const struct ap *a, const uint8_t *f, unsigned n,
                       uint8_t snonce_byte)
{
    struct station_event e = { .kind = STATION_EV_EAPOL };

    memcpy(e.from, a->bssid, 6);
    e.data = f;
    e.length = n;
    memset(e.snonce, snonce_byte, 32);
    step(&e);
}

/* Every access point in `aps` sends its beacon on each channel the scan
 * visits, and the timers run until the scan is over. */
static void scan_with(struct ap **aps, unsigned n)
{
    uint8_t f[256];

    while (st.state == STATION_SCANNING) {
        for (unsigned i = 0; i < n; i++) {
            unsigned m = ap_beacon(aps[i], f, false);

            frame(f, m, aps[i]->rssi, aps[i]->channel);
        }
        fire();
    }
}

/* From a connection asked for through authentication and association,
 * checking each frame on the way. */
static void join_through(struct ap *a)
{
    uint8_t f[256];
    unsigned n;
    struct ieee80211_hdr h;
    struct ap *aps[1] = { a };

    scan_with(aps, 1);
    check(st.state == STATION_AUTHENTICATING, "join: authenticating");
    check(find(STATION_ACT_TUNE) && find(STATION_ACT_TUNE)->channel
          == a->channel, "join: tuned to the network's channel");

    {
        const uint8_t *s = sent_frame(STATION_ACT_SEND_MGMT, 0, &n);
        struct ieee80211_auth au;

        check(s && ieee80211_parse_auth(s, n, &au) == IEEE80211_OK
              && au.transaction == 1 && memcmp(au.bssid, a->bssid, 6) == 0,
              "join: an open authentication to the network");
    }

    n = ap_auth(a, f, 0);
    frame(f, n, a->rssi, a->channel);
    check(st.state == STATION_ASSOCIATING, "join: associating");
    {
        const uint8_t *s = sent_frame(STATION_ACT_SEND_MGMT, 0, &n);

        check(s && ieee80211_parse_header(s, n, &h) == IEEE80211_OK
              && h.subtype == IEEE80211_ASSOC_REQ
              && memcmp(h.addr1, a->bssid, 6) == 0,
              "join: an association request");
        if (a->secured && s) {
            check(n >= 22 && s[n - 22] == 0x30
                  && get_be32(s + n - 22 + 16) == a->akm,
                  "join: the request carries an RSN element of the AKM");
        }
    }

    n = ap_assoc(a, f, 0);
    frame(f, n, a->rssi, a->channel);
    check(st.aid == 1, "join: AID 1");
}

static void test_open(void)
{
    struct ap a;

    reset();
    ap_init(&a, 0x01, "Cafe", 6, -50, false, 0);

    connect("Cafe", false, 0);
    check(st.state == STATION_SCANNING, "open: scanning");
    check(find(STATION_ACT_TUNE) && find(STATION_ACT_TUNE)->channel == 1,
          "open: the first channel tuned");
    {
        unsigned n;
        const uint8_t *p = sent_frame(STATION_ACT_SEND_MGMT, 0, &n);

        check(p && p[0] == 0x40 && p[24] == 0 && p[25] == 4
              && memcmp(p + 26, "Cafe", 4) == 0,
              "open: a probe request for Cafe");
    }
    check(find(STATION_ACT_TIMER) && find(STATION_ACT_TIMER)->deadline
          == 1050, "open: the dwell's deadline");

    join_through(&a);
    check(st.state == STATION_CONNECTED, "open: connected");
    check(find(STATION_ACT_LINK_UP)
          && memcmp(find(STATION_ACT_LINK_UP)->addr, a.bssid, 6) == 0,
          "open: link up with the BSSID");
    check(count(STATION_ACT_INSTALL_PAIRWISE) == 0, "open: no keys");

    /* A deauthentication while connected: link down, the reason kept. */
    {
        uint8_t f[64];
        unsigned n = ap_leave(&a, f, true, IEEE80211_REASON_INACTIVITY);

        frame(f, n, -50, 6);
        check(st.state == STATION_IDLE
              && st.reason == STATION_REASON_DEAUTHENTICATED
              && st.code == IEEE80211_REASON_INACTIVITY,
              "open: sent away, reason 4 kept");
        check(count(STATION_ACT_LINK_DOWN) == 1
              && count(STATION_ACT_FAILED) == 1
              && count(STATION_ACT_SEND_MGMT) == 0,
              "open: link down, and nothing sent back");
    }
}

/* 802.11n is asked for where the radio and the access point both have it. */
static void test_ht(void)
{
    static const struct { bool radio, ap, wmm, asked; } CASES[] = {
        { true, true, true, true }, { false, true, true, false },
        { true, false, true, false }, { true, true, false, false },
    };

    for (unsigned i = 0; i < 4; i++) {
        struct station_config c = CONFIG;
        const uint8_t *p;
        struct ap a, *aps[1] = { &a };
        uint8_t f[256];
        unsigned n;

        if (CASES[i].radio) {
            c.ht.capabilities = 0x012C;
            c.ht.ampdu = 0x17;
            c.ht.streams = 2;
        }
        station_init(&st, &c, &CRYPTO);
        now = 1000;
        ap_init(&a, 0x01, "Cafe", 6, -50, false, 0);
        a.ht = CASES[i].ap;
        a.wmm = CASES[i].wmm;
        connect("Cafe", false, 0);
        scan_with(aps, 1);
        check(st.bss.ht == a.ht && st.bss.wmm == a.wmm, "ht: the beacon's words read");
        check(!a.ht || (st.bss.ht_ampdu == 0x1B && st.bss.ht_mcs[0] == 0xFF
                        && st.bss.ht_mcs[1] == 0xFF && st.bss.ht_protection == 3),
              "ht: its rates, its bundles and who else is there");
        n = ap_auth(&a, f, 0);
        frame(f, n, -50, 6);
        p = sent_frame(STATION_ACT_SEND_MGMT, 0, &n);
        check(p && ieee80211_asks_ht(p, n) == CASES[i].asked,
              "ht: asked for where both sides have it");
        if (p && CASES[i].asked) {
            p += n - IEEE80211_HT_ELEMENTS;
            check(p[0] == 45 && p[1] == 26 && p[2] == 0x2C && p[3] == 0x01 && p[4] == 0x17
                  && p[5] == 0xFF && p[6] == 0xFF && p[7] == 0 && p[28] == 221 && p[29] == 7
                  && p[33] == 2, "ht: the radio's capabilities, two streams, then WMM");
        }
    }
}

/* The four-way handshake after association; `snonce` is the station's. */
static void handshake(struct ap *a, uint8_t snonce_byte)
{
    uint8_t f[512], snonce[32];
    unsigned n, m;
    const uint8_t *s;
    struct eapol_key k;

    check(st.state == STATION_HANDSHAKE, "wpa2: handshake after association");
    check(find(STATION_ACT_TIMER) && find(STATION_ACT_TIMER)->deadline
          == now + 1000, "wpa2: the handshake's deadline");

    n = ap_msg1(a, f);
    eapol_from(a, f, n, snonce_byte);
    s = sent_frame(STATION_ACT_SEND_EAPOL, 0, &m);
    check(s && m > 14 && memcmp(s, a->bssid, 6) == 0
          && memcmp(s + 6, STA, 6) == 0 && s[12] == 0x88 && s[13] == 0x8E,
          "wpa2: message 2 as Ethernet, to the AP, 888E");
    if (!s) {
        return;
    }
    check(eapol_parse_key(s + 14, m - 14, &k) == EAPOL_OK,
          "wpa2: message 2 reads");
    check(k.info == (ap_version(a) | EAPOL_INFO_PAIRWISE | EAPOL_INFO_MIC),
          "wpa2: message 2's bits: version, pairwise, MIC");
    check(k.replay == a->replay, "wpa2: message 2 has message 1's counter");
    check(k.nonce[0] == snonce_byte && k.nonce[31] == snonce_byte,
          "wpa2: message 2 carries the SNonce");
    check(k.data_length == 22 && k.data[0] == 0x30
          && memcmp(k.data, st.own_rsn, 22) == 0,
          "wpa2: message 2 carries the association request's RSN element");
    check(ap_take_msg2(a, s + 14, m - 14, snonce),
          "wpa2: message 2's MIC good at the AP");
    check(count(STATION_ACT_INSTALL_PAIRWISE) == 0,
          "wpa2: no key after message 1");

    n = ap_msg3(a, f);
    eapol_from(a, f, n, 0);
    s = sent_frame(STATION_ACT_SEND_EAPOL, 0, &m);
    check(s && eapol_parse_key(s + 14, m - 14, &k) == EAPOL_OK
          && k.info == (ap_version(a) | EAPOL_INFO_PAIRWISE | EAPOL_INFO_MIC
                        | EAPOL_INFO_SECURE)
          && k.replay == a->replay && k.data_length == 0,
          "wpa2: message 4: pairwise, MIC, secure, message 3's counter");
    check(s && ap_mic_good(a, s + 14, m - 14), "wpa2: message 4's MIC good");

    check(out.count >= 4 && out.act[0].kind == STATION_ACT_SEND_EAPOL,
          "wpa2: message 4 sent before any key is installed");
    {
        const struct station_action *p = find(STATION_ACT_INSTALL_PAIRWISE);
        const struct station_action *g = find(STATION_ACT_INSTALL_GROUP);

        check(p && p->key_length == 16 && memcmp(p->key, a->ptk + 32, 16) == 0
              && p->cipher == IEEE80211_CIPHER_CCMP
              && memcmp(p->addr, a->bssid, 6) == 0,
              "wpa2: the TK installed, CCMP, for the AP");
        check(g && g->key_length == 16 && memcmp(g->key, a->gtk, 16) == 0
              && g->key_index == 1 && g->rsc[0] == 5,
              "wpa2: the GTK installed, index 1, its RSC");
    }
    check(st.state == STATION_CONNECTED && find(STATION_ACT_LINK_UP),
          "wpa2: connected, link up");
}

static void test_wpa2(void)
{
    struct ap a;
    uint8_t f[512];
    unsigned n, m;
    const uint8_t *s;

    reset();
    sha1_mics = cmac_mics = 0;
    ap_init(&a, 0x02, "Home", 11, -40, true, 0x33);

    connect("Home", true, 0x33);
    join_through(&a);
    handshake(&a, 0x77);
    check(sha1_mics > 0 && cmac_mics == 0, "wpa2: PSK's MIC is HMAC-SHA1's");

    /* Message 3 again, a newer counter: answered, nothing installed. */
    a.replay++;
    n = ap_msg3(&a, f);
    eapol_from(&a, f, n, 0);
    check(count(STATION_ACT_SEND_EAPOL) == 1
          && count(STATION_ACT_INSTALL_PAIRWISE) == 0
          && count(STATION_ACT_INSTALL_GROUP) == 0
          && count(STATION_ACT_LINK_UP) == 0,
          "KRACK: message 3 again answered, its keys not installed twice");

    /* An old counter: dropped. */
    a.replay -= 3;
    n = ap_msg3(&a, f);
    eapol_from(&a, f, n, 0);
    check(out.count == 0, "replay: an old counter dropped");
    a.replay += 3;

    /* A group key: a new GTK installed, message 2 back. */
    a.gtk[0] ^= 0xFF;
    a.gtk_index = 2;
    n = ap_group1(&a, f);
    eapol_from(&a, f, n, 0);
    s = sent_frame(STATION_ACT_SEND_EAPOL, 0, &m);
    {
        struct eapol_key k;

        check(s && eapol_parse_key(s + 14, m - 14, &k) == EAPOL_OK
              && k.info == (EAPOL_VERSION_SHA1 | EAPOL_INFO_MIC
                            | EAPOL_INFO_SECURE)
              && k.replay == a.replay && ap_mic_good(&a, s + 14, m - 14),
              "group: message 2, MIC and secure, not pairwise");
    }
    check(find(STATION_ACT_INSTALL_GROUP)
          && find(STATION_ACT_INSTALL_GROUP)->key_index == 2
          && find(STATION_ACT_INSTALL_GROUP)->key[0] == a.gtk[0],
          "group: the new GTK installed at index 2");
    check(st.state == STATION_CONNECTED, "group: still connected");

    /* The same GTK again: answered, not installed. */
    n = ap_group1(&a, f);
    eapol_from(&a, f, n, 0);
    check(count(STATION_ACT_SEND_EAPOL) == 1
          && count(STATION_ACT_INSTALL_GROUP) == 0,
          "group: the same GTK again not installed twice");

    /* A group message with a bad MIC once connected: dropped, still up. */
    n = ap_group1(&a, f);
    f[EAPOL_MIC_OFFSET] ^= 1;
    eapol_from(&a, f, n, 0);
    check(out.count == 0 && st.state == STATION_CONNECTED,
          "group: a bad MIC once connected is dropped");

    /* From another address: ignored. */
    {
        struct ap other = a;

        other.bssid[5] = 0x99;
        n = ap_group1(&a, f);
        eapol_from(&other, f, n, 0);
        check(out.count == 0, "eapol: from another address ignored");
    }

    /* Disconnect: a deauthentication with reason 3, link down. */
    {
        struct station_event e = { .kind = STATION_EV_DISCONNECT };
        struct ieee80211_leave l;
        const uint8_t *d;

        step(&e);
        d = sent_frame(STATION_ACT_SEND_MGMT, 0, &m);
        check(d && ieee80211_parse_leave(d, m, &l) == IEEE80211_OK
              && l.reason == IEEE80211_REASON_LEAVING
              && memcmp(l.to, a.bssid, 6) == 0,
              "disconnect: deauthentication, reason 3");
        check(count(STATION_ACT_LINK_DOWN) == 1
              && count(STATION_ACT_FAILED) == 0
              && st.state == STATION_IDLE && st.reason == STATION_REASON_USER,
              "disconnect: link down, idle, by the user");
    }
}

static void test_psk_sha256(void)
{
    struct ap a;

    reset();
    sha1_mics = cmac_mics = 0;
    ap_init(&a, 0x03, "Office", 1, -55, true, 0x44);
    a.akm = IEEE80211_AKM_PSK_SHA256;

    connect("Office", true, 0x44);
    join_through(&a);
    check(st.akm == IEEE80211_AKM_PSK_SHA256, "sha256: PSK-SHA256 chosen");
    handshake(&a, 0x12);
    check(cmac_mics > 0 && sha1_mics == 0, "sha256: the MIC is CMAC's");
}

static void test_wrong_password(void)
{
    struct ap a;
    uint8_t f[512], snonce[32];
    unsigned n, m;
    const uint8_t *s;

    /* 1. The AP finds message 2's MIC wrong, sends message 1 again, and
     *    message 3 never comes. */
    reset();
    ap_init(&a, 0x04, "Home", 6, -40, true, 0x33);
    connect("Home", true, 0x34);
    join_through(&a);

    n = ap_msg1(&a, f);
    eapol_from(&a, f, n, 0x01);
    s = sent_frame(STATION_ACT_SEND_EAPOL, 0, &m);
    check(s && !ap_take_msg2(&a, s + 14, m - 14, snonce),
          "wrong: message 2's MIC fails at the AP");

    n = ap_msg1(&a, f);
    eapol_from(&a, f, n, 0x02);
    check(count(STATION_ACT_SEND_EAPOL) == 1,
          "wrong: message 1 again, answered again");

    fire();
    check(st.state == STATION_IDLE
          && st.reason == STATION_REASON_WRONG_PASSWORD,
          "wrong: no message 3 by the deadline is a wrong password");
    {
        struct ieee80211_leave l;
        const uint8_t *d = sent_frame(STATION_ACT_SEND_MGMT, 0, &m);

        check(d && ieee80211_parse_leave(d, m, &l) == IEEE80211_OK
              && l.reason == IEEE80211_REASON_4WAY_TIMEOUT,
              "wrong: the station leaves with reason 15");
        check(count(STATION_ACT_FAILED) == 1
              && count(STATION_ACT_LINK_DOWN) == 0,
              "wrong: failed, and no link to take down");
    }

    /* 2. A message 3 whose MIC this PMK cannot match. */
    reset();
    ap_init(&a, 0x04, "Home", 6, -40, true, 0x33);
    connect("Home", true, 0x34);
    join_through(&a);
    n = ap_msg1(&a, f);
    eapol_from(&a, f, n, 0x01);
    s = sent_frame(STATION_ACT_SEND_EAPOL, 0, &m);
    ap_take_msg2(&a, s + 14, m - 14, snonce);
    n = ap_msg3(&a, f);
    eapol_from(&a, f, n, 0);
    check(st.state == STATION_IDLE
          && st.reason == STATION_REASON_WRONG_PASSWORD
          && count(STATION_ACT_INSTALL_PAIRWISE) == 0,
          "wrong: message 3's MIC wrong is a wrong password, no key");

    /* 3. The AP sends the station away with reason 15. */
    reset();
    ap_init(&a, 0x04, "Home", 6, -40, true, 0x33);
    connect("Home", true, 0x34);
    join_through(&a);
    n = ap_msg1(&a, f);
    eapol_from(&a, f, n, 0x01);
    n = ap_leave(&a, f, true, IEEE80211_REASON_4WAY_TIMEOUT);
    frame(f, n, -40, 6);
    check(st.state == STATION_IDLE
          && st.reason == STATION_REASON_WRONG_PASSWORD
          && st.code == IEEE80211_REASON_4WAY_TIMEOUT,
          "wrong: sent away with 15 after message 1 is a wrong password");

    /* 4. Reason 2 after one message 1 is an access point that still held an
     *    earlier connection; after a second it is a wrong password. */
    for (m = 1; m <= 2; m++) {
        unsigned i;

        reset();
        ap_init(&a, 0x04, "Home", 6, -40, true, 0x33);
        connect("Home", true, 0x33);
        join_through(&a);
        for (i = 0; i < m; i++) {
            n = ap_msg1(&a, f);
            eapol_from(&a, f, n, (uint8_t)(i + 1));
        }
        n = ap_leave(&a, f, true, IEEE80211_REASON_PREV_AUTH_INVALID);
        frame(f, n, -40, 6);
        check(st.state == STATION_IDLE
              && st.reason == (m == 1 ? STATION_REASON_DEAUTHENTICATED
                                      : STATION_REASON_WRONG_PASSWORD),
              m == 1 ? "sent away with 2 after one message 1 is not the password"
                     : "wrong: sent away with 2 after a second message 1 is");
    }

    /* No message 1 at all: a handshake that never started. */
    reset();
    ap_init(&a, 0x04, "Home", 6, -40, true, 0x33);
    connect("Home", true, 0x33);
    join_through(&a);
    fire();
    check(st.reason == STATION_REASON_HANDSHAKE_TIMEOUT,
          "handshake: no message 1 is a handshake timeout");
}

static void test_ie_mismatch(void)
{
    struct ap a;
    uint8_t f[512], snonce[32], rsn[24];
    unsigned n, m;
    const uint8_t *s;

    reset();
    ap_init(&a, 0x05, "Home", 6, -40, true, 0x33);
    connect("Home", true, 0x33);
    join_through(&a);
    n = ap_msg1(&a, f);
    eapol_from(&a, f, n, 0x01);
    s = sent_frame(STATION_ACT_SEND_EAPOL, 0, &m);
    ap_take_msg2(&a, s + 14, m - 14, snonce);

    /* Message 3 says TKIP is the pairwise cipher: a downgrade. */
    memcpy(rsn, a.rsn, a.rsn_length);
    rsn[13] = 0x02;
    n = ap_msg3_with(&a, f, rsn, a.rsn_length, a.ptk);
    eapol_from(&a, f, n, 0);
    check(st.state == STATION_IDLE
          && st.reason == STATION_REASON_HANDSHAKE_FAILED
          && st.code == IEEE80211_REASON_IE_DIFFERENT
          && count(STATION_ACT_INSTALL_PAIRWISE) == 0,
          "IE: message 3's RSN element differs, refused with 17");
    {
        struct ieee80211_leave l;
        const uint8_t *d = sent_frame(STATION_ACT_SEND_MGMT, 0, &m);

        check(d && ieee80211_parse_leave(d, m, &l) == IEEE80211_OK
              && l.reason == IEEE80211_REASON_IE_DIFFERENT,
              "IE: the station leaves with reason 17");
    }

    /* A message 3 with an ANonce of its own: dropped, still waiting. */
    reset();
    ap_init(&a, 0x05, "Home", 6, -40, true, 0x33);
    connect("Home", true, 0x33);
    join_through(&a);
    n = ap_msg1(&a, f);
    eapol_from(&a, f, n, 0x01);
    s = sent_frame(STATION_ACT_SEND_EAPOL, 0, &m);
    ap_take_msg2(&a, s + 14, m - 14, snonce);
    a.anonce[0] ^= 1;
    n = ap_msg3(&a, f);
    eapol_from(&a, f, n, 0);
    check(out.count == 0 && st.state == STATION_HANDSHAKE,
          "ANonce: another message 3's ANonce dropped");
}

static void test_choosing(void)
{
    struct ap far, near, other;
    struct ap *aps[3] = { &far, &near, &other };

    reset();
    ap_init(&far, 0x10, "Home", 1, -80, true, 0x33);
    ap_init(&near, 0x11, "Home", 11, -45, true, 0x33);
    ap_init(&other, 0x12, "Neighbour", 6, -30, true, 0x55);

    connect("Home", true, 0x33);
    scan_with(aps, 3);
    check(find(STATION_ACT_SCAN_DONE) != 0, "choose: the scan said done");
    check(st.result_count == 3, "choose: three networks heard");
    check(st.state == STATION_AUTHENTICATING
          && memcmp(st.bss.bssid, near.bssid, 6) == 0
          && find(STATION_ACT_TUNE)->channel == 11,
          "choose: the strongest Home, on 11");

    /* On 5 GHz and clear, though weaker: chosen. Faint there: not. */
    reset();
    ap_init(&far, 0x10, "Home", 40, -69, true, 0x33);
    ap_init(&near, 0x11, "Home", 11, -20, true, 0x33);
    connect("Home", true, 0x33);
    scan_with(aps, 3);
    check(memcmp(st.bss.bssid, far.bssid, 6) == 0, "choose: 5 GHz heard clearly before a stronger 2.4");
    reset();
    ap_init(&far, 0x10, "Home", 40, -74, true, 0x33);
    ap_init(&near, 0x11, "Home", 11, -71, true, 0x33);
    connect("Home", true, 0x33);
    scan_with(aps, 3);
    check(memcmp(st.bss.bssid, near.bssid, 6) == 0, "choose: a faint 5 GHz gains nothing");

    /* A scan alone: done, idle, the results kept. */
    reset();
    {
        struct station_event e = { .kind = STATION_EV_SCAN };
        unsigned n;
        const uint8_t *p;

        step(&e);
        p = sent_frame(STATION_ACT_SEND_MGMT, 0, &n);
        check(p && p[24] == 0 && p[25] == 0, "scan: a wildcard probe");
    }
    scan_with(aps, 3);
    check(st.state == STATION_IDLE && st.reason == STATION_REASON_NONE
          && st.result_count == 3 && count(STATION_ACT_FAILED) == 0,
          "scan: idle, three results, no failure");

    /* The probe on 5 GHz offers 6 Mb/s and up: 11b's rates are 2.4's. */
    {
        struct station_config c = CONFIG;
        struct station_event e = { .kind = STATION_EV_SCAN };
        static const uint8_t all[12] = { 0x82, 0x84, 0x8B, 0x96, 0x0C, 0x12, 0x18, 0x24,
                                         0x30, 0x48, 0x60, 0x6C };
        unsigned n;
        const uint8_t *p;

        memcpy(c.rates, all, sizeof(all));
        c.rate_count = sizeof(all);
        c.channels[0] = 40;
        station_init(&st, &c, &CRYPTO);
        step(&e);
        p = sent_frame(STATION_ACT_SEND_MGMT, 0, &n);
        check(p && p[26] == 1 && p[27] == 8 && memcmp(p + 28, all + 4, 8) == 0,
              "scan: the eight OFDM rates on 5 GHz, and none of 11b's");
        c.channels[0] = 6;
        station_init(&st, &c, &CRYPTO);
        step(&e);
        p = sent_frame(STATION_ACT_SEND_MGMT, 0, &n);
        check(p && p[27] == 8 && p[36] == 50 && p[37] == 4 && memcmp(p + 38, all + 8, 4) == 0,
              "scan: all twelve on 2.4 GHz, 24 to 54 Mb/s among them");
    }

    /* Passive: no probe at all. */
    {
        struct station_config c = CONFIG;
        struct station_event e = { .kind = STATION_EV_SCAN };

        c.passive = true;
        station_init(&st, &c, &CRYPTO);
        step(&e);
        check(count(STATION_ACT_SEND_MGMT) == 0 && count(STATION_ACT_TUNE) == 1,
              "scan: passive tunes and listens");
    }
}

static void test_hidden(void)
{
    struct ap a;
    uint8_t f[256];
    unsigned n;

    reset();
    ap_init(&a, 0x20, "Secret", 6, -50, false, 0);
    a.hidden = true;

    connect("Secret", false, 0);
    n = ap_beacon(&a, f, false);
    frame(f, n, -50, 6);
    check(st.result_count == 1 && st.results[0].hidden,
          "hidden: the beacon without a name");
    n = ap_beacon(&a, f, true);
    frame(f, n, -48, 6);
    check(st.result_count == 1 && !st.results[0].hidden
          && st.results[0].ssid_length == 6, "hidden: named by the probe "
                                             "response");
    n = ap_beacon(&a, f, false);
    frame(f, n, -47, 6);
    check(st.result_count == 1 && !st.results[0].hidden
          && st.results[0].rssi == -47,
          "hidden: a later beacon keeps the name, updates the signal");
    while (st.state == STATION_SCANNING) {
        fire();
    }
    check(st.state == STATION_AUTHENTICATING, "hidden: joined by name");
}

static void scan_fail(struct ap *a, const char *ssid, bool secured,
                      enum station_reason want, const char *what)
{
    struct ap *aps[1] = { a };

    reset();
    connect(ssid, secured, 0x33);
    scan_with(aps, a ? 1 : 0);
    check(st.state == STATION_IDLE && st.reason == want
          && count(STATION_ACT_FAILED) == 1
          && count(STATION_ACT_SEND_MGMT) == 0, what);
}

static void test_not_joined(void)
{
    struct ap a;

    ap_init(&a, 0x30, "Other", 6, -50, false, 0);
    scan_fail(&a, "Home", false, STATION_REASON_NOT_FOUND,
              "not found: no Home answered");

    ap_init(&a, 0x30, "Home", 6, -50, true, 0x33);
    scan_fail(&a, "Home", false, STATION_REASON_NEEDS_PASSWORD,
              "needs a password: secured, none given");

    ap_init(&a, 0x30, "Home", 6, -50, false, 0);
    scan_fail(&a, "Home", true, STATION_REASON_SECURITY_MISMATCH,
              "mismatch: a passphrase for an open network refused");

    ap_init(&a, 0x30, "Home", 6, -50, true, 0x33);
    a.akm = IEEE80211_AKM_SAE;
    scan_fail(&a, "Home", true, STATION_REASON_UNSUPPORTED,
              "unsupported: WPA3 only");

    ap_init(&a, 0x30, "Home", 6, -50, true, 0x33);
    a.rsn_caps = IEEE80211_RSN_CAP_MFPR | IEEE80211_RSN_CAP_MFPC;
    scan_fail(&a, "Home", true, STATION_REASON_UNSUPPORTED,
              "unsupported: management frame protection required");

    reset();
    {
        struct station_config c = CONFIG;

        c.channel_count = 0;
        station_init(&st, &c, &CRYPTO);
        connect("Home", false, 0);
        check(st.reason == STATION_REASON_NOT_FOUND,
              "not found: no channels to scan");
    }
}

static void test_refused(void)
{
    struct ap a;
    struct ap *aps[1] = { &a };
    uint8_t f[256];
    unsigned n;

    /* Authentication refused, status 17 (too many stations). */
    reset();
    ap_init(&a, 0x40, "Busy", 6, -50, false, 0);
    connect("Busy", false, 0);
    scan_with(aps, 1);
    n = ap_auth(&a, f, 17);
    frame(f, n, -50, 6);
    check(st.reason == STATION_REASON_AUTH_REJECTED && st.code == 17
          && count(STATION_ACT_SEND_MGMT) == 0,
          "auth: refused with 17, nothing sent back");

    /* Authentication never answered: three tries, then given up. */
    reset();
    connect("Busy", false, 0);
    scan_with(aps, 1);
    fire();
    check(st.state == STATION_AUTHENTICATING && st.tries == 2
          && count(STATION_ACT_SEND_MGMT) == 1, "auth: a second try");
    fire();
    check(st.tries == 3, "auth: a third try");
    fire();
    check(st.reason == STATION_REASON_AUTH_TIMEOUT
          && count(STATION_ACT_SEND_MGMT) == 0,
          "auth: three tries and a timeout");

    /* Two of the same name: one refuses, so the other is joined. */
    {
        struct ap best, second;
        struct ap *both[2] = { &best, &second };

        reset();
        ap_init(&best, 0x41, "Home", 6, -40, false, 0);
        ap_init(&second, 0x42, "Home", 11, -60, false, 0);
        connect("Home", false, 0);
        scan_with(both, 2);
        n = ap_auth(&best, f, 17);
        frame(f, n, -40, 6);
        check(count(STATION_ACT_NEXT) == 1 && count(STATION_ACT_FAILED) == 0
              && st.state == STATION_SCANNING, "another: a refusal scans for the next");
        scan_with(both, 2);
        check(st.state == STATION_AUTHENTICATING
              && memcmp(st.bss.bssid, second.bssid, 6) == 0, "another: the second is asked");
        n = ap_auth(&second, f, 17);
        frame(f, n, -60, 11);
        check(st.state == STATION_IDLE && st.reason == STATION_REASON_AUTH_REJECTED,
              "another: both refused, and it ends");
        connect("Home", false, 0);
        scan_with(both, 2);
        check(memcmp(st.bss.bssid, best.bssid, 6) == 0, "another: a new attempt starts from the best");
    }

    /* A stale timer: an event before the deadline does nothing. */
    reset();
    connect("Busy", false, 0);
    {
        struct station_event e = { .kind = STATION_EV_TIMER };

        now += 10;
        step(&e);
        check(out.count == 0 && st.scan_index == 0,
              "timer: before the deadline, nothing");
    }

    /* Association refused. */
    reset();
    connect("Busy", false, 0);
    scan_with(aps, 1);
    n = ap_auth(&a, f, 0);
    frame(f, n, -50, 6);
    n = ap_assoc(&a, f, 17);
    frame(f, n, -50, 6);
    check(st.reason == STATION_REASON_ASSOC_REJECTED && st.code == 17,
          "assoc: refused with 17");

    /* Association never answered. */
    reset();
    connect("Busy", false, 0);
    scan_with(aps, 1);
    n = ap_auth(&a, f, 0);
    frame(f, n, -50, 6);
    fire();
    fire();
    fire();
    check(st.reason == STATION_REASON_ASSOC_TIMEOUT,
          "assoc: three tries and a timeout");

    /* An answer from another access point is not ours. */
    reset();
    connect("Busy", false, 0);
    scan_with(aps, 1);
    {
        struct ap other = a;

        other.bssid[5] = 0x77;
        n = ap_auth(&other, f, 0);
        frame(f, n, -50, 6);
        check(st.state == STATION_AUTHENTICATING && out.count == 0,
              "auth: another AP's answer ignored");
    }

    /* Disassociated while associating. */
    n = ap_auth(&a, f, 0);
    frame(f, n, -50, 6);
    n = ap_leave(&a, f, false, 8);
    frame(f, n, -50, 6);
    check(st.reason == STATION_REASON_DISASSOCIATED && st.code == 8,
          "disassoc: reason 8 kept");
}

static void test_reconnect(void)
{
    struct ap a, b;
    unsigned n;
    const uint8_t *d, *p;

    reset();
    ap_init(&a, 0x50, "First", 6, -50, false, 0);
    ap_init(&b, 0x51, "Second", 1, -50, false, 0);
    connect("First", false, 0);
    join_through(&a);
    check(st.state == STATION_CONNECTED, "reconnect: connected to First");

    connect("Second", false, 0);
    d = sent_frame(STATION_ACT_SEND_MGMT, 0, &n);
    check(d && d[0] == 0xC0 && memcmp(d + 4, a.bssid, 6) == 0,
          "reconnect: First is told the station leaves");
    p = sent_frame(STATION_ACT_SEND_MGMT, 1, &n);
    check(p && p[0] == 0x40 && memcmp(p + 26, "Second", 6) == 0,
          "reconnect: and Second is asked for, in the same step");
    check(count(STATION_ACT_LINK_DOWN) == 1 && count(STATION_ACT_FAILED) == 0
          && st.state == STATION_SCANNING, "reconnect: link down, scanning");
    join_through(&b);
    check(st.state == STATION_CONNECTED
          && memcmp(st.bss.bssid, b.bssid, 6) == 0,
          "reconnect: connected to Second");
}

static void test_eapol_frames(void)
{
    uint8_t f[512], nonce[32] = { 1 };
    struct eapol_key k;
    unsigned n;

    /* Message 1 byte for byte against 12.7.2's layout. */
    n = eapol_build_key(f, sizeof f, EAPOL_VERSION_SHA1 | EAPOL_INFO_PAIRWISE
                        | EAPOL_INFO_ACK, 16, 1, nonce, 0, 0, 0);
    check(n == 99, "eapol: message 1 is 99 bytes");
    check(f[0] == 2 && f[1] == 3 && f[2] == 0 && f[3] == 95
          && f[4] == 2 && f[5] == 0x00 && f[6] == 0x8A
          && f[7] == 0 && f[8] == 16 && f[16] == 1 && f[17] == 1
          && f[97] == 0 && f[98] == 0,
          "eapol: header, descriptor 2, information 008A, length 16, "
          "counter 1, nonce, no data");
    check(eapol_parse_key(f, n, &k) == EAPOL_OK && k.info == 0x008A
          && k.key_length == 16 && k.replay == 1 && k.nonce[0] == 1
          && k.data_length == 0 && k.length == 99, "eapol: message 1 reads");

    /* Link padding after the body is ignored. */
    check(eapol_parse_key(f, n + 10, &k) == EAPOL_OK && k.length == 99,
          "eapol: padding after the body ignored");

    check(eapol_parse_key(f, 3, &k) == EAPOL_ESHORT, "eapol: 3 bytes");
    check(eapol_parse_key(f, 98, &k) == EAPOL_ESHORT,
          "eapol: a byte shorter than the body says");
    {
        uint8_t v[99];

        memcpy(v, f, 99);
        v[1] = 0;                                     /* EAP packet */
        check(eapol_parse_key(v, 99, &k) == EAPOL_ETYPE, "eapol: not a key");
        memcpy(v, f, 99);
        v[4] = 254;                                   /* WPA1 */
        check(eapol_parse_key(v, 99, &k) == EAPOL_ETYPE,
              "eapol: the WPA1 descriptor refused");
        memcpy(v, f, 99);
        v[0] = 0;
        check(eapol_parse_key(v, 99, &k) == EAPOL_EMALFORMED,
              "eapol: version 0 refused");
        memcpy(v, f, 99);
        v[3] = 94;                                    /* body too short */
        check(eapol_parse_key(v, 99, &k) == EAPOL_EMALFORMED,
              "eapol: a body shorter than the fixed fields");
        memcpy(v, f, 99);
        v[98] = 1;                                    /* data past the end */
        check(eapol_parse_key(v, 99, &k) == EAPOL_EMALFORMED,
              "eapol: key data longer than the body");
    }

    /* KDEs: an RSN element, a GTK, padding. */
    {
        const uint8_t kd[] = {
            0x30, 0x02, 0x01, 0x00,
            0xDD, 0x16, 0x00, 0x0F, 0xAC, 0x01, 0x02, 0x00,
            1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
            0xDD, 0x00, 0x00, 0x00,
        };
        struct eapol_kdes d;

        check(eapol_parse_kdes(kd, sizeof kd, &d) == EAPOL_OK
              && d.rsn == kd && d.rsn_length == 4 && d.gtk
              && d.gtk_index == 2 && !d.gtk_tx && d.gtk_length == 16
              && d.gtk_key[0] == 1, "KDE: RSN, GTK index 2, padding");
        check(eapol_parse_kdes(kd, 27, &d) == EAPOL_EMALFORMED,
              "KDE: a GTK cut short");
        {
            uint8_t s[8];

            memcpy(s, kd + 4, 8);
            s[1] = 6;                                 /* a GTK of 0 bytes */
            check(eapol_parse_kdes(s, 8, &d) == EAPOL_EMALFORMED,
                  "KDE: a GTK too short to be one");
        }
    }

    /* The supplicant refuses what it cannot run. */
    {
        struct eapol_supplicant s;
        uint8_t pmk[32] = { 0 }, ie[22] = { 0x30, 20 };

        check(!eapol_supplicant_start(&s, &CRYPTO, pmk, STA, STA,
                                      IEEE80211_AKM_SAE, ie, 22, ie, 22),
              "supplicant: SAE refused");
        check(!eapol_supplicant_start(&s, &CRYPTO, pmk, STA, STA,
                                      IEEE80211_AKM_PSK, ie, 0, ie, 22),
              "supplicant: no element of its own refused");
        check(eapol_supplicant_start(&s, &CRYPTO, pmk, STA, STA,
                                     IEEE80211_AKM_PSK, ie, 22, ie, 22),
              "supplicant: PSK started");

        /* A group message before the pairwise keys: out of order. */
        {
            uint8_t r[512];
            unsigned rl;
            int what;
            struct eapol_install in;

            n = eapol_build_key(f, sizeof f, EAPOL_VERSION_SHA1
                                | EAPOL_INFO_ACK | EAPOL_INFO_MIC
                                | EAPOL_INFO_SECURE | EAPOL_INFO_ENCRYPTED,
                                16, 1, 0, 0, 0, 0);
            check(eapol_supplicant_receive(&s, f, n, nonce, r, sizeof r, &rl,
                                           &what, &in) == EAPOL_ESTATE,
                  "supplicant: a group key before the pairwise refused");

            n = eapol_build_key(f, sizeof f, EAPOL_VERSION_CMAC
                                | EAPOL_INFO_PAIRWISE | EAPOL_INFO_ACK,
                                16, 1, nonce, 0, 0, 0);
            check(eapol_supplicant_receive(&s, f, n, nonce, r, sizeof r, &rl,
                                           &what, &in) == EAPOL_EMALFORMED,
                  "supplicant: CMAC's version for a PSK network refused");

            n = eapol_build_key(f, sizeof f, EAPOL_VERSION_SHA1
                                | EAPOL_INFO_PAIRWISE, 16, 1, nonce, 0, 0, 0);
            check(eapol_supplicant_receive(&s, f, n, nonce, r, sizeof r, &rl,
                                           &what, &in) == EAPOL_ETYPE,
                  "supplicant: a frame without Ack is not the AP's");

            n = eapol_build_key(f, sizeof f, EAPOL_VERSION_SHA1
                                | EAPOL_INFO_PAIRWISE | EAPOL_INFO_ACK,
                                16, 1, nonce, 0, 0, 0);
            check(eapol_supplicant_receive(&s, f, n, nonce, r, 50, &rl,
                                           &what, &in) == EAPOL_EROOM,
                  "supplicant: no room for message 2");
            check(eapol_supplicant_receive(&s, f, n, nonce, r, sizeof r, &rl,
                                           &what, &in) == EAPOL_OK
                  && what == EAPOL_SENT_MSG2 && rl == 99 + 22,
                  "supplicant: message 2 of 121 bytes");
        }
    }
}

int main(void)
{
    test_open();
    test_ht();
    test_wpa2();
    test_psk_sha256();
    test_wrong_password();
    test_ie_mismatch();
    test_choosing();
    test_hidden();
    test_not_joined();
    test_refused();
    test_reconnect();
    test_eapol_frames();

    printf("station: %d checks, %d failed\n", checks + fails, fails);

    return fails == 0 ? 0 : 1;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * 802.11's frames, read and built on the host (`release1.md` R1-3, W3).
 *
 * There is no radio under QEMU, so the frames are written out here byte by
 * byte, in the layout IEEE Std 802.11-2020 gives them and with the elements
 * a home router's beacon carries - a WPA2 network on channel 6 with
 * Supported and Extended rates, a TIM, a country, ERP, HT and WMM - and a
 * 5 GHz probe response that names its channel only in HT Operation. They
 * are composed from the specification by hand; the first frames a
 * real dongle hears go in beside them.
 *
 * And what no access point should send: every prefix of the beacon, each
 * placed to end where an unmapped page begins, so that a read one byte
 * past it faults; elements longer than the frame; an SSID of 33 bytes;
 * RSN elements cut inside a field, with a count of 0, or with more suites
 * than their length holds; and data frames of every kind the conversion
 * to Ethernet refuses.
 */

#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "../user/servers/wifi/ieee80211.h"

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

/* Two pages, the second unmapped: `edge(bytes, n)` copies `n` bytes to end
 * exactly where the unmapped one begins, as `test_btdecode.c` does. */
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

static const uint8_t AP[6]  = { 0x00, 0x11, 0x22, 0x33, 0x44, 0x55 };
static const uint8_t STA[6] = { 0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC };
static const uint8_t BCAST[6] = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };

/* A WPA2-Personal network called "Kosmos" on channel 6. */
static const uint8_t BEACON[] = {
    0x80, 0x00, 0x00, 0x00,                         /* beacon, duration 0 */
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,             /* to everyone */
    0x00, 0x11, 0x22, 0x33, 0x44, 0x55,             /* from the AP */
    0x00, 0x11, 0x22, 0x33, 0x44, 0x55,             /* BSSID */
    0x10, 0x34,                                     /* sequence 0x341 */
    0x00, 0x5A, 0x2E, 0x1D, 0x09, 0x00, 0x00, 0x00, /* timestamp */
    0x64, 0x00,                                     /* 100 TU */
    0x11, 0x04,                                     /* ESS, privacy, slot */
    0x00, 0x06, 'K', 'o', 's', 'm', 'o', 's',       /* SSID */
    0x01, 0x08, 0x82, 0x84, 0x8B, 0x96,             /* rates, 1 2 5.5 11 */
          0x0C, 0x12, 0x18, 0x24,                   /* 6 9 12 18 */
    0x03, 0x01, 0x06,                               /* DS: channel 6 */
    0x05, 0x04, 0x00, 0x01, 0x00, 0x00,             /* TIM */
    0x07, 0x06, 'U', 'S', ' ', 0x01, 0x0B, 0x1E,    /* country */
    0x2A, 0x01, 0x00,                               /* ERP */
    0x32, 0x04, 0x30, 0x48, 0x60, 0x6C,             /* ext rates 24-54 */
    0x30, 0x14, 0x01, 0x00,                         /* RSN, version 1 */
          0x00, 0x0F, 0xAC, 0x04,                   /* group CCMP */
          0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,       /* pairwise CCMP */
          0x01, 0x00, 0x00, 0x0F, 0xAC, 0x02,       /* AKM PSK */
          0x0C, 0x00,                               /* capabilities */
    0x2D, 0x1A, 0xEF, 0x11, 0x1B, 0xFF, 0xFF, 0x00, /* HT capabilities */
          0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
          0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
          0x00, 0x00, 0x00, 0x00,
    0x3D, 0x16, 0x06, 0x08, 0x04, 0x00, 0x00, 0x00, /* HT operation, 6 */
          0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
          0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0xDD, 0x18, 0x00, 0x50, 0xF2, 0x02, 0x01, 0x01, /* WMM */
          0x80, 0x00, 0x03, 0xA4, 0x00, 0x00, 0x27, 0xA4,
          0x00, 0x00, 0x42, 0x43, 0x5E, 0x00, 0x62, 0x32,
          0x2F, 0x00,
};

/* A 5 GHz probe response: WPA2/WPA3 mixed mode, channel 36 named only in
 * HT Operation, management frame protection capable. */
static const uint8_t PROBE_RESP_5G[] = {
    0x50, 0x00, 0x3A, 0x01,
    0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC,             /* to the station */
    0x00, 0x11, 0x22, 0x33, 0x44, 0x66,
    0x00, 0x11, 0x22, 0x33, 0x44, 0x66,
    0x20, 0x00,
    0, 0, 0, 0, 0, 0, 0, 0,
    0x64, 0x00,
    0x11, 0x00,
    0x00, 0x08, 'K', 'o', 's', 'm', 'o', 's', '-', '5',
    0x01, 0x08, 0x8C, 0x12, 0x98, 0x24, 0xB0, 0x48, 0x60, 0x6C,
    0x30, 0x18, 0x01, 0x00,
          0x00, 0x0F, 0xAC, 0x04,
          0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
          0x02, 0x00, 0x00, 0x0F, 0xAC, 0x02, 0x00, 0x0F, 0xAC, 0x08,
          0x80, 0x00,
    0x3D, 0x16, 0x24, 0x05, 0x00, 0x00, 0x00, 0x00,
          0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
          0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
};

static void test_header(void)
{
    struct ieee80211_hdr h;

    check(ieee80211_parse_header(BEACON, sizeof BEACON, &h) == IEEE80211_OK,
          "header: the beacon's read");
    check(h.type == IEEE80211_TYPE_MGMT && h.subtype == IEEE80211_BEACON,
          "header: management, beacon");
    check(memcmp(h.addr1, BCAST, 6) == 0 && memcmp(h.addr2, AP, 6) == 0
          && memcmp(h.addr3, AP, 6) == 0, "header: the three addresses");
    check(h.sequence == 0x341 && h.fragment == 0, "header: sequence 0x341");
    check(h.length == 24, "header: 24 bytes");

    check(ieee80211_parse_header(BEACON, 9, &h) == IEEE80211_ESHORT,
          "header: 9 bytes refused");
    check(ieee80211_parse_header(BEACON, 23, &h) == IEEE80211_ESHORT,
          "header: 23 bytes of a management frame refused");

    {
        uint8_t v[24];

        memcpy(v, BEACON, 24);
        v[0] |= 0x01;                               /* protocol version 1 */
        check(ieee80211_parse_header(v, 24, &h) == IEEE80211_EMALFORMED,
              "header: protocol version 1 refused");
        v[0] = 0x0C;                                /* type 3 */
        check(ieee80211_parse_header(v, 24, &h) == IEEE80211_EMALFORMED,
              "header: type 3 refused");
    }

    {
        /* An ACK: control, subtype 13, ten bytes. */
        const uint8_t ack[] = { 0xD4, 0x00, 0x00, 0x00,
                                0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC };

        check(ieee80211_parse_header(ack, sizeof ack, &h) == IEEE80211_OK
              && h.type == IEEE80211_TYPE_CTRL && h.subtype == 13
              && h.length == 10 && memcmp(h.addr1, STA, 6) == 0,
              "header: an ACK, ten bytes");
    }

    {
        /* A QoS data frame from the DS, four-address and with HT Control. */
        uint8_t q[40] = { 0x88, 0x03 | IEEE80211_FC_ORDER };

        check(ieee80211_parse_header(q, 35, &h) == IEEE80211_ESHORT,
              "header: QoS four-address HT, 35 bytes refused");
        check(ieee80211_parse_header(q, 36, &h) == IEEE80211_OK
              && h.qos && h.has_addr4 && h.length == 36,
              "header: QoS four-address HT is 36 bytes");
    }
}

static void test_beacon(void)
{
    struct ieee80211_bss b;

    check(ieee80211_parse_beacon(BEACON, sizeof BEACON, -47, &b)
          == IEEE80211_OK, "beacon: read");
    check(memcmp(b.bssid, AP, 6) == 0, "beacon: BSSID");
    check(b.ssid_length == 6 && memcmp(b.ssid, "Kosmos", 6) == 0
          && !b.hidden, "beacon: SSID Kosmos");
    check(b.timestamp == 0x091D2E5A00ull, "beacon: timestamp");
    check(b.beacon_interval == 100, "beacon: 100 TU");
    check(b.capability == 0x0411, "beacon: capability");
    check(b.capability & IEEE80211_CAP_PRIVACY, "beacon: privacy");
    check(b.channel == 6, "beacon: channel 6");
    check(b.rate_count == 12 && b.rates[0] == 0x82 && b.rates[11] == 0x6C,
          "beacon: twelve rates, both elements");
    check(b.ht, "beacon: HT");
    check(!b.wpa1, "beacon: no WPA1 element");
    check(b.rssi == -47, "beacon: the signal the caller gave");
    check(b.rsn.present && b.rsn.version == 1, "beacon: RSN version 1");
    check(b.rsn.group == IEEE80211_CIPHER_CCMP, "beacon: group CCMP");
    check(b.rsn.pairwise_count == 1
          && b.rsn.pairwise[0] == IEEE80211_CIPHER_CCMP,
          "beacon: pairwise CCMP");
    check(b.rsn.akm_count == 1 && b.rsn.akm[0] == IEEE80211_AKM_PSK,
          "beacon: AKM PSK");
    check(b.rsn.capabilities == 0x000C, "beacon: RSN capabilities");
    check(!(b.rsn.capabilities & IEEE80211_RSN_CAP_MFPR), "beacon: no MFPR");
    check(b.rsn_element_length == 22 && b.rsn_element[0] == 0x30
          && memcmp(b.rsn_element, BEACON + 80, 22) == 0,
          "beacon: the RSN element's bytes kept");
}

static void test_probe_resp(void)
{
    struct ieee80211_bss b;

    check(ieee80211_parse_beacon(PROBE_RESP_5G, sizeof PROBE_RESP_5G, -60, &b)
          == IEEE80211_OK, "probe response: read");
    check(b.ssid_length == 8 && memcmp(b.ssid, "Kosmos-5", 8) == 0,
          "probe response: SSID");
    check(b.channel == 36, "probe response: channel 36 from HT Operation");
    check(b.rate_count == 8, "probe response: eight rates");
    check(b.rsn.akm_count == 2 && ieee80211_rsn_has_akm(&b.rsn,
          IEEE80211_AKM_PSK) && ieee80211_rsn_has_akm(&b.rsn,
          IEEE80211_AKM_SAE), "probe response: AKMs PSK and SAE");
    check(!ieee80211_rsn_has_akm(&b.rsn, IEEE80211_AKM_PSK_SHA256),
          "probe response: no PSK-SHA256");
    check(b.rsn.capabilities & IEEE80211_RSN_CAP_MFPC,
          "probe response: MFP capable");
    check(!(b.rsn.capabilities & IEEE80211_RSN_CAP_MFPR),
          "probe response: MFP not required");
    check(ieee80211_rsn_has_pairwise(&b.rsn, IEEE80211_CIPHER_CCMP)
          && !ieee80211_rsn_has_pairwise(&b.rsn, IEEE80211_CIPHER_TKIP),
          "probe response: pairwise CCMP only");
}

/* A beacon of `elements` after the fixed fields, into `out`. */
static unsigned beacon_with(uint8_t *out, const uint8_t *elements,
                            unsigned length)
{
    memcpy(out, BEACON, 36);
    memcpy(out + 36, elements, length);
    return 36 + length;
}

static void test_hidden_and_open(void)
{
    struct ieee80211_bss b;
    uint8_t f[128];
    unsigned n;

    {
        const uint8_t e[] = { 0x00, 0x00, 0x01, 0x01, 0x82, 0x03, 0x01, 0x01 };

        n = beacon_with(f, e, sizeof e);
        f[34] = 0x01;                     /* ESS only: open */
        f[35] = 0x00;
        check(ieee80211_parse_beacon(f, n, -70, &b) == IEEE80211_OK
              && b.hidden && b.ssid_length == 0 && b.channel == 1
              && !b.rsn.present && !(b.capability & IEEE80211_CAP_PRIVACY),
              "hidden: an empty SSID, open, channel 1");
    }
    {
        const uint8_t e[] = { 0x00, 0x04, 0, 0, 0, 0 };

        n = beacon_with(f, e, sizeof e);
        check(ieee80211_parse_beacon(f, n, -70, &b) == IEEE80211_OK
              && b.hidden && b.ssid_length == 4,
              "hidden: an SSID of four zeros");
    }
    {
        /* The old WPA element, and no RSN. */
        const uint8_t e[] = { 0x00, 0x01, 'w',
                              0xDD, 0x06, 0x00, 0x50, 0xF2, 0x01, 0x01, 0x00 };

        n = beacon_with(f, e, sizeof e);
        check(ieee80211_parse_beacon(f, n, -70, &b) == IEEE80211_OK
              && b.wpa1 && !b.rsn.present, "WPA1: the vendor element seen");
    }
    {
        /* Two SSIDs: the first is the one. */
        const uint8_t e[] = { 0x00, 0x01, 'a', 0x00, 0x01, 'b' };

        n = beacon_with(f, e, sizeof e);
        check(ieee80211_parse_beacon(f, n, -70, &b) == IEEE80211_OK
              && b.ssid_length == 1 && b.ssid[0] == 'a',
              "elements: the first of two SSIDs");
    }
    {
        /* No elements at all: a beacon of fixed fields only. */
        n = beacon_with(f, 0, 0);
        check(ieee80211_parse_beacon(f, n, -70, &b) == IEEE80211_OK
              && b.ssid_length == 0 && b.channel == 0,
              "elements: none, channel unknown");
    }
}

static void test_rsn(void)
{
    struct ieee80211_rsn r;

    {
        const uint8_t e[] = { 0x01, 0x00 };

        check(ieee80211_parse_rsn(e, sizeof e, &r) == IEEE80211_OK
              && r.group == IEEE80211_CIPHER_CCMP
              && r.pairwise_count == 1
              && r.pairwise[0] == IEEE80211_CIPHER_CCMP
              && r.akm_count == 1 && r.akm[0] == IEEE80211_AKM_8021X,
              "RSN: version alone, the defaults");
    }
    {
        /* Group TKIP, pairwise CCMP and TKIP, PSK-SHA256, caps MFPC, one
         * PMKID, group management BIP. */
        const uint8_t e[] = {
            0x01, 0x00, 0x00, 0x0F, 0xAC, 0x02,
            0x02, 0x00, 0x00, 0x0F, 0xAC, 0x04, 0x00, 0x0F, 0xAC, 0x02,
            0x01, 0x00, 0x00, 0x0F, 0xAC, 0x06,
            0x80, 0x00,
            0x01, 0x00, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
            0x00, 0x0F, 0xAC, 0x06,
        };

        check(ieee80211_parse_rsn(e, sizeof e, &r) == IEEE80211_OK
              && r.group == IEEE80211_CIPHER_TKIP
              && r.pairwise_count == 2
              && ieee80211_rsn_has_pairwise(&r, IEEE80211_CIPHER_TKIP)
              && r.akm[0] == IEEE80211_AKM_PSK_SHA256
              && r.capabilities == IEEE80211_RSN_CAP_MFPC
              && r.pmkid_count == 1
              && r.group_mgmt == IEEE80211_CIPHER_BIP_CMAC,
              "RSN: every field");
    }
    {
        /* Six pairwise suites: counted, four kept. */
        uint8_t e[2 + 4 + 2 + 24];

        e[0] = 1; e[1] = 0;
        e[2] = 0; e[3] = 0x0F; e[4] = 0xAC; e[5] = 4;
        e[6] = 6; e[7] = 0;
        for (unsigned i = 0; i < 6; i++) {
            e[8 + 4 * i] = 0; e[9 + 4 * i] = 0x0F; e[10 + 4 * i] = 0xAC;
            e[11 + 4 * i] = (uint8_t)(i + 1);
        }
        check(ieee80211_parse_rsn(e, sizeof e, &r) == IEEE80211_OK
              && r.pairwise_count == 4 && r.pairwise[3] == IEEE80211_SUITE(4),
              "RSN: six pairwise suites, four kept");
    }

    {
        const uint8_t v2[] = { 0x02, 0x00 };
        const uint8_t cut_group[] = { 0x01, 0x00, 0x00, 0x0F, 0xAC };
        const uint8_t count0[] = { 0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
                                   0x00, 0x00 };
        const uint8_t count2[] = { 0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
                                   0x02, 0x00, 0x00, 0x0F, 0xAC, 0x04 };
        const uint8_t cut_count[] = { 0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
                                      0x01 };
        const uint8_t cut_caps[] = { 0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
                                     0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
                                     0x01, 0x00, 0x00, 0x0F, 0xAC, 0x02,
                                     0x0C };
        const uint8_t pmkids[] = { 0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
                                   0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
                                   0x01, 0x00, 0x00, 0x0F, 0xAC, 0x02,
                                   0x00, 0x00, 0xFF, 0xFF, 1, 2, 3 };

        check(ieee80211_parse_rsn(v2, sizeof v2, &r) == IEEE80211_EMALFORMED,
              "RSN: version 2 refused");
        check(ieee80211_parse_rsn(v2, 1, &r) == IEEE80211_EMALFORMED,
              "RSN: one byte refused");
        check(ieee80211_parse_rsn(cut_group, sizeof cut_group, &r)
              == IEEE80211_EMALFORMED, "RSN: cut inside the group cipher");
        check(ieee80211_parse_rsn(count0, sizeof count0, &r)
              == IEEE80211_EMALFORMED, "RSN: a pairwise count of 0");
        check(ieee80211_parse_rsn(count2, sizeof count2, &r)
              == IEEE80211_EMALFORMED, "RSN: two suites said, one there");
        check(ieee80211_parse_rsn(cut_count, sizeof cut_count, &r)
              == IEEE80211_EMALFORMED, "RSN: cut inside a count");
        check(ieee80211_parse_rsn(cut_caps, sizeof cut_caps, &r)
              == IEEE80211_EMALFORMED, "RSN: cut inside the capabilities");
        check(ieee80211_parse_rsn(pmkids, sizeof pmkids, &r)
              == IEEE80211_EMALFORMED, "RSN: 65535 PMKIDs said");
    }
}

static void test_malformed_beacons(void)
{
    struct ieee80211_bss b;
    uint8_t f[128];
    unsigned n;

    {
        const uint8_t e[] = { 0x00, 0x21, 'a' };    /* 33 said, 1 there */

        n = beacon_with(f, e, sizeof e);
        check(ieee80211_parse_beacon(f, n, 0, &b) == IEEE80211_EMALFORMED,
              "malformed: an element past the frame");
    }
    {
        uint8_t e[35] = { 0x00, 33 };               /* an SSID of 33 */

        n = beacon_with(f, e, sizeof e);
        check(ieee80211_parse_beacon(f, n, 0, &b) == IEEE80211_EMALFORMED,
              "malformed: an SSID of 33 bytes");
    }
    {
        const uint8_t e[] = { 0x03, 0x02, 0x06, 0x00 };

        n = beacon_with(f, e, sizeof e);
        check(ieee80211_parse_beacon(f, n, 0, &b) == IEEE80211_EMALFORMED,
              "malformed: a DS element of 2 bytes");
    }
    {
        const uint8_t e[] = { 0x00, 0x01, 'a', 0x30 };   /* ID, no length */

        n = beacon_with(f, e, sizeof e);
        check(ieee80211_parse_beacon(f, n, 0, &b) == IEEE80211_EMALFORMED,
              "malformed: an element's ID and nothing after");
    }
    {
        const uint8_t e[] = { 0x30, 0x03, 0x01, 0x00, 0x00 };

        n = beacon_with(f, e, sizeof e);
        check(ieee80211_parse_beacon(f, n, 0, &b) == IEEE80211_EMALFORMED
              && b.ssid_length == 0 && !b.rsn.present,
              "malformed: a broken RSN element spoils the frame, and the "
              "struct is left empty");
    }
    {
        const uint8_t e[] = { 0x3D, 0x00 };

        n = beacon_with(f, e, sizeof e);
        check(ieee80211_parse_beacon(f, n, 0, &b) == IEEE80211_EMALFORMED,
              "malformed: an empty HT Operation");
    }

    check(ieee80211_parse_beacon(BEACON, 24 + 11, 0, &b) == IEEE80211_ESHORT,
          "malformed: fixed fields cut short");

    {
        /* An authentication frame is not a beacon. */
        uint8_t a[30];

        memcpy(a, BEACON, 30);
        a[0] = 0xB0;
        check(ieee80211_parse_beacon(a, 30, 0, &b) == IEEE80211_ETYPE,
              "malformed: an authentication frame refused as a beacon");
    }
}

/*
 * Every prefix of the beacon, each ending where the unmapped page begins:
 * a read one byte past faults. A prefix that ends
 * on an element's boundary is a good, shorter beacon; every other one is
 * refused.
 */
static void test_every_prefix(void)
{
    unsigned bad = 0, good = 0, wrong = 0;
    /* Where each element of BEACON ends, after the 36 fixed bytes. */
    static const unsigned bounds[] = {
        36, 44, 54, 57, 63, 71, 74, 80, 102, 130, 154, 180
    };

    for (unsigned n = 0; n < sizeof BEACON; n++) {
        struct ieee80211_bss b;
        int r, boundary = 0;

        r = ieee80211_parse_beacon(edge(BEACON, n), n, 0, &b);

        for (unsigned i = 0; i < sizeof bounds / sizeof bounds[0]; i++) {
            if (bounds[i] == n) {
                boundary = 1;
            }
        }

        if (r == IEEE80211_OK) {
            good++;
        } else {
            bad++;
        }
        if ((r == IEEE80211_OK) != boundary) {
            wrong++;
        }
    }

    check(bounds[sizeof bounds / sizeof bounds[0] - 1] == sizeof BEACON,
          "prefixes: the boundaries add up to the beacon");
    check(wrong == 0, "prefixes: good exactly on an element's boundary");
    check(good == 11 && bad == sizeof BEACON - 11,
          "prefixes: eleven good, the rest refused");
}

static void test_answers(void)
{
    struct ieee80211_auth a;
    struct ieee80211_assoc_resp r;
    struct ieee80211_leave l;

    /* Open System, transaction 2, success: the access point's answer. */
    const uint8_t auth[] = {
        0xB0, 0x00, 0x3A, 0x01,
        0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC,
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55,
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55,
        0x50, 0x01,
        0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
    };
    /* Association response: success, AID 1 with its two top bits set as
     * the specification sends it, and rates after. */
    const uint8_t assoc[] = {
        0x10, 0x00, 0x3A, 0x01,
        0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC,
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55,
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55,
        0x60, 0x01,
        0x11, 0x04, 0x00, 0x00, 0x01, 0xC0,
        0x01, 0x04, 0x82, 0x84, 0x8B, 0x96,
    };
    /* Deauthentication, reason 15; disassociation, reason 8. */
    const uint8_t deauth[] = {
        0xC0, 0x00, 0x3A, 0x01,
        0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC,
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55,
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55,
        0x70, 0x01, 0x0F, 0x00,
    };
    uint8_t disassoc[sizeof deauth];

    check(ieee80211_parse_auth(auth, sizeof auth, &a) == IEEE80211_OK
          && a.algorithm == IEEE80211_AUTH_OPEN && a.transaction == 2
          && a.status == 0 && memcmp(a.from, AP, 6) == 0
          && memcmp(a.bssid, AP, 6) == 0, "auth: open, 2, success");
    check(ieee80211_parse_auth(auth, sizeof auth - 1, &a) == IEEE80211_ESHORT,
          "auth: a byte short refused");
    check(ieee80211_parse_auth(assoc, sizeof assoc, &a) == IEEE80211_ETYPE,
          "auth: an association response refused");

    check(ieee80211_parse_assoc_resp(assoc, sizeof assoc, &r) == IEEE80211_OK
          && r.status == 0 && r.aid == 1 && r.capability == 0x0411,
          "assoc: success, AID 1");
    check(ieee80211_parse_assoc_resp(assoc, 29, &r) == IEEE80211_ESHORT,
          "assoc: cut inside the AID refused");
    check(ieee80211_parse_assoc_resp(auth, sizeof auth, &r) == IEEE80211_ETYPE,
          "assoc: an authentication refused");

    check(ieee80211_parse_leave(deauth, sizeof deauth, &l) == IEEE80211_OK
          && l.deauth && l.reason == IEEE80211_REASON_4WAY_TIMEOUT
          && memcmp(l.from, AP, 6) == 0 && memcmp(l.to, STA, 6) == 0,
          "deauth: reason 15");
    memcpy(disassoc, deauth, sizeof deauth);
    disassoc[0] = 0xA0;
    disassoc[24] = 8;
    check(ieee80211_parse_leave(disassoc, sizeof disassoc, &l) == IEEE80211_OK
          && !l.deauth && l.reason == 8, "disassoc: reason 8");
    check(ieee80211_parse_leave(deauth, 25, &l) == IEEE80211_ESHORT,
          "deauth: cut inside the reason refused");
}

static const uint8_t RATES[] = {
    0x82, 0x84, 0x8B, 0x96, 0x0C, 0x12, 0x18, 0x24, 0x30, 0x48, 0x60, 0x6C
};

static void test_build(void)
{
    uint8_t f[256];
    unsigned n;
    struct ieee80211_hdr h;

    /* Probe request, wildcard: SSID of 0, eight rates and four more. */
    {
        const uint8_t want[] = {
            0x40, 0x00, 0x00, 0x00,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0x70, 0x00,
            0x00, 0x00,
            0x01, 0x08, 0x82, 0x84, 0x8B, 0x96, 0x0C, 0x12, 0x18, 0x24,
            0x32, 0x04, 0x30, 0x48, 0x60, 0x6C,
        };

        n = ieee80211_build_probe_req(f, sizeof f, STA, 0, 0, RATES, 12, 7);
        check(n == sizeof want && memcmp(f, want, n) == 0,
              "build: a wildcard probe request, byte for byte");
        check(ieee80211_build_probe_req(f, n - 1, STA, 0, 0, RATES, 12, 7)
              == 0, "build: a probe request a byte too big for its room");
    }

    n = ieee80211_build_probe_req(f, sizeof f, STA,
                                  (const uint8_t *)"Kosmos", 6, RATES, 4, 8);
    check(n == 24 + 8 + 6 && f[24] == 0 && f[25] == 6
          && memcmp(f + 26, "Kosmos", 6) == 0 && f[32] == 1 && f[33] == 4,
          "build: a probe request for Kosmos, four rates");
    {
        uint8_t long_ssid[33] = { 0 };

        check(ieee80211_build_probe_req(f, sizeof f, STA, long_ssid, 33,
                                        RATES, 4, 8) == 0,
              "build: an SSID of 33 refused");
        check(ieee80211_build_probe_req(f, sizeof f, STA, 0, 0, RATES, 0, 8)
              == 0, "build: no rates refused");
    }

    /* Authentication: open, transaction 1, read back. */
    {
        struct ieee80211_auth a;

        n = ieee80211_build_auth_open(f, sizeof f, AP, STA, 9);
        check(n == 30 && ieee80211_parse_auth(f, n, &a) == IEEE80211_OK
              && a.transaction == 1 && a.algorithm == 0 && a.status == 0
              && memcmp(a.from, STA, 6) == 0 && memcmp(a.bssid, AP, 6) == 0,
              "build: open authentication, read back");
        check(ieee80211_parse_header(f, n, &h) == IEEE80211_OK
              && memcmp(h.addr1, AP, 6) == 0 && h.sequence == 9,
              "build: authentication to the AP, sequence 9");
        check(ieee80211_build_auth_open(f, 29, AP, STA, 9) == 0,
              "build: authentication with 29 bytes of room");
    }

    /* Association request with the WPA2-PSK CCMP element. */
    {
        uint8_t rsn[24];
        unsigned rn = ieee80211_build_rsn(rsn, sizeof rsn,
                                          IEEE80211_CIPHER_CCMP,
                                          IEEE80211_CIPHER_CCMP,
                                          IEEE80211_AKM_PSK, 0);
        const uint8_t want_rsn[] = {
            0x30, 0x14, 0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
            0x01, 0x00, 0x00, 0x0F, 0xAC, 0x04,
            0x01, 0x00, 0x00, 0x0F, 0xAC, 0x02, 0x00, 0x00,
        };
        struct ieee80211_rsn r;

        check(rn == 22 && memcmp(rsn, want_rsn, 22) == 0,
              "build: the WPA2-PSK CCMP RSN element, byte for byte");
        check(ieee80211_parse_rsn(rsn + 2, rn - 2, &r) == IEEE80211_OK
              && r.akm[0] == IEEE80211_AKM_PSK, "build: the element reads back");

        n = ieee80211_build_assoc_req(f, sizeof f, AP, STA, 0x0411, 10,
                                      (const uint8_t *)"Kosmos", 6, RATES, 12,
                                      rsn, rn, 10);
        check(n == 24 + 4 + 8 + 10 + 6 + 22, "build: association request size");
        check(f[0] == 0x00 && f[24] == 0x11 && f[25] == 0x04 && f[26] == 10
              && f[28] == 0 && f[29] == 6 && memcmp(f + 30, "Kosmos", 6) == 0,
              "build: association request's fixed fields and SSID");
        check(memcmp(f + n - 22, want_rsn, 22) == 0,
              "build: association request ends in the RSN element");

        n = ieee80211_build_assoc_req(f, sizeof f, AP, STA, 0x0001, 10,
                                      (const uint8_t *)"Kosmos", 6, RATES, 4,
                                      0, 0, 10);
        check(n == 24 + 4 + 8 + 6, "build: open association request size");

        rsn[1] = 19;
        check(ieee80211_build_assoc_req(f, sizeof f, AP, STA, 0, 10,
                                        (const uint8_t *)"K", 1, RATES, 4,
                                        rsn, rn, 10) == 0,
              "build: an RSN element whose length is wrong refused");
    }

    /* Deauthentication, reason 3. */
    {
        struct ieee80211_leave l;

        n = ieee80211_build_deauth(f, sizeof f, AP, STA, AP,
                                   IEEE80211_REASON_LEAVING, 11);
        check(n == 26 && ieee80211_parse_leave(f, n, &l) == IEEE80211_OK
              && l.deauth && l.reason == 3 && memcmp(l.to, AP, 6) == 0,
              "build: deauthentication, read back");
    }
}

static void test_data(void)
{
    /* An IPv4 packet of four bytes from the station to a host. */
    const uint8_t host[6] = { 0x52, 0x54, 0x00, 0x12, 0x34, 0x56 };
    uint8_t eth[18], f[64], back[64];
    unsigned n, m;

    memcpy(eth, host, 6);
    memcpy(eth + 6, STA, 6);
    eth[12] = 0x08; eth[13] = 0x00;
    eth[14] = 0x45; eth[15] = 0x00; eth[16] = 0x00; eth[17] = 0x14;

    {
        const uint8_t want[] = {
            0x08, 0x01, 0x00, 0x00,
            0x00, 0x11, 0x22, 0x33, 0x44, 0x55,             /* BSSID */
            0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC,             /* source */
            0x52, 0x54, 0x00, 0x12, 0x34, 0x56,             /* destination */
            0x30, 0x00,
            0xAA, 0xAA, 0x03, 0x00, 0x00, 0x00, 0x08, 0x00,
            0x45, 0x00, 0x00, 0x14,
        };

        n = ieee80211_from_ethernet(f, sizeof f, eth, sizeof eth, AP, 3);
        check(n == sizeof want && memcmp(f, want, n) == 0,
              "data: Ethernet to a to-DS data frame, byte for byte");
        check(ieee80211_from_ethernet(f, n - 1, eth, sizeof eth, AP, 3) == 0,
              "data: a byte too little room");
    }
    {
        uint8_t len_frame[18];

        memcpy(len_frame, eth, 18);
        len_frame[12] = 0x00; len_frame[13] = 0x40;
        check(ieee80211_from_ethernet(f, sizeof f, len_frame, 18, AP, 3) == 0,
              "data: an 802.3 length refused out");
        check(ieee80211_from_ethernet(f, sizeof f, eth, 13, AP, 3) == 0,
              "data: thirteen bytes of Ethernet refused");
    }

    /* The same packet coming back: from the DS, to the station. */
    {
        uint8_t in[36] = {
            0x08, 0x02, 0x00, 0x00,
            0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC,             /* to us */
            0x00, 0x11, 0x22, 0x33, 0x44, 0x55,             /* BSSID */
            0x52, 0x54, 0x00, 0x12, 0x34, 0x56,             /* source */
            0x40, 0x00,
            0xAA, 0xAA, 0x03, 0x00, 0x00, 0x00, 0x08, 0x06,
            0xDE, 0xAD, 0xBE, 0xEF,
        };
        const uint8_t want[] = {
            0x02, 0x00, 0x00, 0xAA, 0xBB, 0xCC,
            0x52, 0x54, 0x00, 0x12, 0x34, 0x56,
            0x08, 0x06, 0xDE, 0xAD, 0xBE, 0xEF,
        };
        uint8_t q[38];

        check(ieee80211_to_ethernet(back, sizeof back, in, sizeof in, &m)
              == IEEE80211_OK && m == sizeof want
              && memcmp(back, want, m) == 0,
              "data: a from-DS frame to Ethernet, byte for byte");
        check(ieee80211_to_ethernet(back, 17, in, sizeof in, &m)
              == IEEE80211_EROOM && m == 0, "data: too little room in");

        /* QoS data: two bytes of QoS Control after the addresses. */
        memcpy(q, in, 24);
        q[0] = 0x88;
        q[24] = 0x05; q[25] = 0x00;                         /* TID 5 */
        memcpy(q + 26, in + 24, 12);
        check(ieee80211_to_ethernet(back, sizeof back, q, sizeof q, &m)
              == IEEE80211_OK && m == sizeof want
              && memcmp(back, want, m) == 0, "data: QoS data read past QoS");

        q[24] = 0x85;                                       /* A-MSDU */
        check(ieee80211_to_ethernet(back, sizeof back, q, sizeof q, &m)
              == IEEE80211_ETYPE, "data: an A-MSDU refused");

        {
            uint8_t v[36];

            memcpy(v, in, 36);
            v[29] = 0xF8;                                   /* Bridge-Tunnel */
            check(ieee80211_to_ethernet(back, sizeof back, v, 36, &m)
                  == IEEE80211_OK && back[12] == 0x08 && back[13] == 0x06,
                  "data: Bridge-Tunnel SNAP read as RFC 1042");

            memcpy(v, in, 36);
            v[1] |= IEEE80211_FC_PROTECTED;
            check(ieee80211_to_ethernet(back, sizeof back, v, 36, &m)
                  == IEEE80211_ETYPE, "data: still protected refused");

            memcpy(v, in, 36);
            v[1] = IEEE80211_FC_TO_DS;
            check(ieee80211_to_ethernet(back, sizeof back, v, 36, &m)
                  == IEEE80211_ETYPE, "data: to-DS refused in");

            memcpy(v, in, 36);
            v[0] = 0x48;                                    /* Null */
            check(ieee80211_to_ethernet(back, sizeof back, v, 24, &m)
                  == IEEE80211_ETYPE, "data: a Null frame refused");

            memcpy(v, in, 36);
            v[24] = 0x42; v[25] = 0x42;                     /* not SNAP */
            check(ieee80211_to_ethernet(back, sizeof back, v, 36, &m)
                  == IEEE80211_EMALFORMED, "data: LLC that is not SNAP");

            memcpy(v, in, 36);
            v[30] = 0x00; v[31] = 0x10;
            check(ieee80211_to_ethernet(back, sizeof back, v, 36, &m)
                  == IEEE80211_EMALFORMED, "data: a length for an ethertype");

            memcpy(v, in, 36);
            v[1] |= IEEE80211_FC_MORE_FRAG;
            check(ieee80211_to_ethernet(back, sizeof back, v, 36, &m)
                  == IEEE80211_ETYPE, "data: a fragment refused");

            check(ieee80211_to_ethernet(back, sizeof back, in, 31, &m)
                  == IEEE80211_ESHORT, "data: cut inside SNAP");
            check(ieee80211_to_ethernet(back, sizeof back, BEACON,
                                        sizeof BEACON, &m) == IEEE80211_ETYPE,
                  "data: a beacon refused");
        }

        /* Every prefix, each against the unmapped page. */
        {
            unsigned ok = 0;

            for (unsigned k = 0; k < sizeof in; k++) {
                if (ieee80211_to_ethernet(back, sizeof back, edge(in, k), k,
                                          &m) == IEEE80211_OK) {
                    ok++;
                }
            }
            check(ok == 4, "data: prefixes from SNAP's end on read, the "
                           "shorter ones refused");
        }
    }

    /* EAPOL out: the ethertype the driver hands to wifid. */
    {
        uint8_t e[18];

        memcpy(e, AP, 6);
        memcpy(e + 6, STA, 6);
        e[12] = 0x88; e[13] = 0x8E;
        e[14] = 2; e[15] = 3; e[16] = 0; e[17] = 0;
        n = ieee80211_from_ethernet(f, sizeof f, e, 18, AP, 1);
        check(n == 36 && f[30] == 0x88 && f[31] == 0x8E,
              "data: EAPOL carried with ethertype 888E");
    }
}

int main(void)
{
    if (!guard_init()) {
        printf("ieee80211: no guard page\n");
        return 1;
    }

    test_header();
    test_beacon();
    test_probe_resp();
    test_hidden_and_open();
    test_rsn();
    test_malformed_beacons();
    test_every_prefix();
    test_answers();
    test_build();
    test_data();

    printf("ieee80211: %d checks, %d failed\n", checks + fails, fails);

    return fails == 0 ? 0 : 1;
}

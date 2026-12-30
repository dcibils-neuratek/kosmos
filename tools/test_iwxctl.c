/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The AX201's init sequence, scan and join (`docs/wifi.md` W8c, W8d and
 * W8f1) against `iwxsim`: every command in `iwx_init_hw`'s order, the NVM
 * read at both versions, what the firmware is told, the ways it can stop,
 * a scan hearing `wifisim`'s three networks, and the firmware told which
 * network to join, in `iwx_auth`'s order.
 *
 *   build/host/test_iwxctl
 */

#include <stdio.h>
#include <string.h>

#include "iwx_ctl.h"
#include "iwx_join.h"
#include "iwx_scan.h"
#include "iwx_tx.h"
#include "iwxsim.h"
#include "ieee80211.h"

static int checks, failed;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failed++;
        printf("not ok - %s\n", what);
    }
}

static struct iwx_ctl_facts ax201(bool v4)
{
    struct iwx_ctl_facts f;

    memset(&f, 0, sizeof(f));
    f.nvm_v4 = v4;
    f.dqa = true;
    f.lar_capa = true;
    f.mcc_source = true;
    f.phy_sku = 0x7u << 16 | 0x7u << 20;    /* three TX and RX chains offered */
    f.integrated = true;
    f.ltr_delay = IWX_LTR_DELAY_200;
    f.xtal_latency = 500;
    f.reduced_scan_cfg = true;
    f.scan_cfg_v5 = true;
    f.scan_version = 15;
    f.scan_ext_chan = true;
    f.ds_param = true;
    f.scan_channels = 67;
    f.phy_version = 4;
    f.phy_uhb = true;
    f.rlc = true;
    f.queue_version = 3;
    f.rate_v2 = true;
    f.tlc_version = 4;
    f.key_version = 1;
    return f;
}

static uint16_t le16at(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }

/* Runs the sequence until `until` or a failure; `order` gets each
 * command's group and code. */
static enum iwx_ctl_stage walk(struct iwx_ctl *c, struct iwxsim *s, char *order, size_t room,
                               enum iwx_ctl_stage until)
{
    static uint8_t bytes[IWX_CMD_HEADER + IWX_CMD_PAYLOAD_MAX], rx[IWXSIM_RX_BYTES];
    struct iwx_cmd cmd;
    uint8_t idx = 0;
    int rounds;

    order[0] = '\0';
    for (rounds = 0; rounds < 32 && c->stage != until && c->stage != IWX_CTL_FAILED; rounds++) {
        size_t at = 0, used;
        struct iwx_rx_packet_view p;

        if (iwx_ctl_next(c, idx, &cmd)) {
            size_t n = iwx_cmd_bytes(&cmd, idx, 0, bytes);

            snprintf(order + strlen(order), room - strlen(order), "%s%x.%x",
                     order[0] ? " " : "", bytes[1], bytes[0]);
            iwxsim_command(s, bytes, n);
            idx++;
        }
        used = iwxsim_take(s, rx);
        while (at < used && iwx_rx_packet(rx, sizeof(rx), &at, &p)) iwx_ctl_packet(c, &p);
    }
    return c->stage;
}

/* The packets the simulator has written, read once. */
static void drain(struct iwx_ctl *c, struct iwxsim *s)
{
    static uint8_t rx[IWXSIM_RX_BYTES];
    size_t at = 0, used = iwxsim_take(s, rx);
    struct iwx_rx_packet_view p;

    while (at < used && iwx_rx_packet(rx, sizeof(rx), &at, &p)) iwx_ctl_packet(c, &p);
}

static enum iwx_ctl_stage run(struct iwx_ctl *c, struct iwxsim *s, char *order, size_t room)
{
    return walk(c, s, order, room, IWX_CTL_READY);
}

static void test_sequence(bool v4)
{
    static struct iwxsim s;
    struct iwx_ctl c;
    struct iwx_ctl_facts f = ax201(v4);
    char order[256], line[400];

    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, v4);
    check(run(&c, &s, order, sizeof(order)) == IWX_CTL_READY, v4 ? "v4: ready" : "v3: ready");

    snprintf(line, sizeof(line), "%s: the commands in iwx_init_hw's order: %s", v4 ? "v4" : "v3", order);
    check(strcmp(order, "2.3 c.0 c.2 1.98 1.9b 2.1 5.0 1.77 1.c8 1.c 1.d2") == 0, line);

    check(c.nvm.band_24 && c.nvm.band_52 && c.nvm.he && c.nvm.lar, "the NVM's bands, 11ax and LAR");
    check(c.nvm.version == 0x0a1d && c.nvm.tx_chains == 3, "the NVM's version and chains");
    snprintf(line, sizeof(line), "48 channels allowed, 14 and the last two not: %u", c.nvm.channels);
    check(c.nvm.channels == 48 && c.nvm.channel[12] == 13 && c.nvm.channel[13] == 36 &&
          c.nvm.channel[47] == 173, line);
    check(s.tx_ant == 3, "antennas: the firmware's three and the NVM's two");
    check(s.soc_flags == 4, "SoC: integrated, the 200 us LTR delay in bits 2 and 3");
    check(c.mcc == ('U' << 8 | 'S'), "the regulatory domain the firmware chose");
    check(s.scan_tx == 3 && s.scan_rx == 3, "the scan's chains: the file's three and the NVM's two");
}

static void test_skips(void)
{
    static struct iwxsim s;
    struct iwx_ctl c;
    struct iwx_ctl_facts f = ax201(false);
    char order[256];

    f.dqa = false;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    s.lar = false;
    run(&c, &s, order, sizeof(order));
    check(c.stage == IWX_CTL_READY && strcmp(order, "2.3 c.0 c.2 1.98 1.9b 2.1 1.77 1.c 1.d2") == 0,
          "no DQA without its capability, no MCC without LAR");

    f = ax201(false);
    f.integrated = false;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    check(s.soc_flags == 1, "SoC: a discrete card says so");
}

static void test_failures(void)
{
    static struct iwxsim s;
    struct iwx_ctl c;
    struct iwx_ctl_facts f = ax201(false);
    struct iwx_rx_packet_view p;
    char order[256];
    uint8_t payload[4] = { 0 };

    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    s.refuse_code = IWX_BT_CONFIG;
    check(run(&c, &s, order, sizeof(order)) == IWX_CTL_FAILED, "a refused command stops it");
    check(c.why && strstr(c.why, "refused"), "and says why");

    /* The NVM answered at the other version's size. */
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, true);
    check(run(&c, &s, order, sizeof(order)) == IWX_CTL_FAILED && strstr(c.why, "NVM"),
          "an NVM answer of the wrong size stops it");

    /* An answer at another slot, or from another queue, is not this one's. */
    iwx_ctl_start(&c, &f);
    {
        struct iwx_cmd cmd;

        iwx_ctl_next(&c, 5, &cmd);
    }
    memset(&p, 0, sizeof(p));
    p.group = IWX_SYSTEM_GROUP;
    p.code = IWX_INIT_EXTENDED_CFG_CMD;
    p.payload = payload;
    p.idx = 4;
    check(!iwx_ctl_packet(&c, &p) && c.stage == IWX_CTL_INIT_CFG, "an answer at another slot is ignored");
    p.idx = 5;
    p.qid = 1;
    check(!iwx_ctl_packet(&c, &p), "an answer from another queue is ignored");
    p.qid = 0;
    check(iwx_ctl_packet(&c, &p) && c.stage == IWX_CTL_NVM_DONE, "its own answer moves it on");

    /* NVM access complete waits for the init complete notification too. */
    {
        struct iwx_cmd cmd;

        iwx_ctl_next(&c, 6, &cmd);
    }
    p.group = IWX_NVM_GROUP;
    p.code = IWX_NVM_ACCESS_COMPLETE;
    p.idx = 6;
    iwx_ctl_packet(&c, &p);
    check(c.stage == IWX_CTL_NVM_DONE, "answered, but not until init complete");
    p.group = 0;
    p.code = IWX_INIT_COMPLETE_NOTIF;
    p.idx = 0;
    p.qid = 0x80;
    iwx_ctl_packet(&c, &p);
    check(c.stage == IWX_CTL_NVM_INFO, "init complete heard: on to the NVM");
}

static void test_bytes(void)
{
    static struct iwxsim s;
    struct iwx_cmd cmd;
    uint8_t out[IWX_CMD_HEADER + IWX_CMD_PAYLOAD_MAX], tfd[IWX_TFD_BYTES];

    memset(&cmd, 0, sizeof(cmd));
    cmd.code = IWX_BT_CONFIG;
    cmd.length = 8;
    check(iwx_cmd_bytes(&cmd, 7, 0, out) == 16 && out[1] == IWX_LONG_GROUP && out[2] == 7 &&
          out[4] == 8, "a group 0 command goes in the long group, with its slot and length");

    iwx_cmd_tfd(0x12345000u, 16, tfd);
    check(tfd[0] == 1 && tfd[2] == 16 && tfd[5] == 0x50 && tfd[6] == 0x34,
          "a short command in one buffer");
    iwx_cmd_tfd(0x12345000u, 36, tfd);
    check(tfd[0] == 2 && tfd[2] == 20 && tfd[12] == 16 && tfd[14] == 0x14 && tfd[15] == 0x50,
          "a longer one split after 20 bytes");

    iwxsim_init(&s, false);
    out[1] = 0;
    check(!iwxsim_command(&s, out, 16), "the simulator refuses a group 0 command, as the firmware does");
}

static void test_mac(void)
{
    uint8_t mac[6];

    iwx_mac_from_csr(0x00112233u, 0x00004455u, mac);
    check(mac[0] == 0x00 && mac[1] == 0x11 && mac[3] == 0x33 && mac[4] == 0x44 && mac[5] == 0x55,
          "the MAC address in the straps' order");
    check(iwx_mac_valid(mac), "a unicast address is valid");
    mac[0] = 0x01;
    check(!iwx_mac_valid(mac), "a multicast one is not");
    memset(mac, 0, sizeof(mac));
    check(!iwx_mac_valid(mac), "nor all zeros");
}

/* Walks a scan: commands, the simulator's time, and every packet, with
 * each frame read as the driver reads it. Returns the networks heard. */
static unsigned scan(struct iwx_ctl *c, struct iwxsim *s, struct iwx_heard *h, int *first_rssi)
{
    static uint8_t bytes[IWX_CMD_HEADER + IWX_CMD_PAYLOAD_MAX], rx[IWXSIM_RX_BYTES];
    struct iwx_cmd cmd;
    uint8_t idx = 20;
    int rounds;

    memset(h, 0, sizeof(*h));
    for (rounds = 0; rounds < 128 && c->scans == 0 && c->stage != IWX_CTL_FAILED; rounds++) {
        size_t at = 0, used;
        struct iwx_rx_packet_view p;

        if (iwx_ctl_next(c, idx, &cmd)) {
            iwxsim_command(s, bytes, iwx_cmd_bytes(&cmd, idx, 0, bytes));
            idx++;
        }
        iwxsim_step(s);
        used = iwxsim_take(s, rx);
        while (at < used && iwx_rx_packet(rx, sizeof(rx), &at, &p)) {
            struct iwx_mpdu m;
            struct ieee80211_bss bss;
            struct iwx_join_bss join;

            if (p.group == 0 && p.code == IWX_RX_MPDU_CMD) {
                if (iwx_mpdu_read(p.payload, p.payload_length, &m) != IWX_OK ||
                    ieee80211_parse_beacon(m.frame, m.length, m.rssi, &bss) != IEEE80211_OK) {
                    continue;
                }
                iwx_bss_from_beacon(&bss, &m, &join);
                if (iwx_heard_add(h, &join) && h->count == 1) *first_rssi = m.rssi;
            } else {
                iwx_ctl_packet(c, &p);
            }
        }
    }
    return h->count;
}

static void test_scan(void)
{
    static struct iwxsim s;
    static struct iwx_heard h;
    static const uint8_t mac[6] = { 0x02, 0x4b, 0x4f, 0x53, 0x4d, 0x53 };
    struct iwx_ctl c;
    struct iwx_ctl_facts f = ax201(false);
    char order[256], line[200];
    int rssi = 0;

    iwx_ctl_start(&c, &f);
    check(!iwx_ctl_scan(&c, mac, 0), "no scan before ready");

    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    check(iwx_ctl_scan(&c, mac, 0) && c.stage == IWX_CTL_SCAN, "a scan asked for once ready");
    snprintf(line, sizeof(line), "three networks heard: %u", scan(&c, &s, &h, &rssi));
    check(h.count == 3, line);
    check(c.stage == IWX_CTL_READY && c.scans == 1 && c.scan_status == 1, "the scan completes, and ready again");
    check(s.passive && s.channel_count == 48 && s.channels[0] == 1 && s.channels[13] == 36 &&
          s.channels[47] == 173, "passive, over the NVM's 48 channels in its order");
    check(rssi == -48, "the first network at its signal, from the descriptor's energy");
    {
        const struct iwx_join_bss *open = iwx_heard_find(&h, (const uint8_t *)"\x02\x4b\x4f\x53\x57\x01");

        check(open && open->channel == 1 && open->interval == 100 && open->capability == 0x0401 &&
              open->rate_count == 12 && open->rates[0] == 0x82 && open->rates[11] == 0x6c,
              "Kosmos Open kept as its beacon says: channel, interval, capability, all twelve rates");
        check(open && open->dtim_period == 3 && open->dtim_count < 3 && open->tsf != 0 &&
              open->rstamp == (uint32_t)open->tsf,
              "and its DTIM, its timestamp, and when the chip heard it");
        check(iwx_heard_find(&h, mac) == NULL, "and an address not heard is not found");
    }
    check(h.beacons == 3 && s.frames == 3, "one beacon a dwell on each of the three channels");
    check(iwx_ctl_scan(&c, mac, 0) && c.stage == IWX_CTL_SCAN, "and a second scan may follow");

    f.scan_version = 17;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    check(!iwx_ctl_scan(&c, mac, 0) && c.stage == IWX_CTL_FAILED, "a version 17 scan request is refused");

    f = ax201(false);
    f.reduced_scan_cfg = false;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    check(strcmp(order, "2.3 c.0 c.2 1.98 1.9b 2.1 5.0 1.77 1.c8 1.d2") == 0 && !iwx_ctl_scan(&c, mac, 0),
          "no reduced scan configuration: none sent, and no scan");
}

static void test_request(void)
{
    struct iwx_ctl_facts f = ax201(false);
    struct iwx_nvm n;
    struct iwx_cmd cmd;
    static const uint8_t mac[6] = { 2, 3, 4, 5, 6, 7 };
    const uint8_t *p = cmd.payload, *preq = cmd.payload + 596;

    memset(&n, 0, sizeof(n));
    n.band_24 = n.band_52 = true;
    n.channels = 3;
    n.channel[0] = 6;
    n.channel[1] = 36;
    n.channel[2] = 149;
    iwx_scan_request(&f, &n, mac, 0, &cmd);
    check(cmd.group == IWX_LONG_GROUP && cmd.code == IWX_SCAN_REQ_UMAC && cmd.length == 1940,
          "SCAN_REQ_UMAC, 1940 bytes");
    check(p[45] == 3 && p[52] == 6 && p[53] == 1 && p[54] == 1 && p[60] == 36 && p[61] == 0,
          "each channel with its band and one iteration");
    check(p[8] == 0x86 && p[9] == 0x08 && p[40] == 110 && p[41] == 110,
          "passive, every frame, adaptive dwell, 110 TUs a channel");
    check(p[586] == 1, "one iteration of the schedule");
    check(preq[2] == 26 && preq[20] == 0x40 && preq[30] == 2 && preq[35] == 7 && preq[24] == 0xff,
          "the probe template's header, from the radio's address to everyone");
    check(preq[4] == 26 && preq[6] == 19 && preq[8] == 45 && preq[10] == 10,
          "the 2.4 GHz rates and channel, then the 5 GHz rates");

    f.scan_channels = 2;
    iwx_scan_request(&f, &n, mac, 0, &cmd);
    check(p[45] == 2, "no more channels than the firmware scans");

    f = ax201(false);
    f.scan_ext_chan = false;
    iwx_scan_request(&f, &n, mac, 0, &cmd);
    check(p[52] == 6 && p[53] == 1 && p[54] == 0, "the older channel form: number, then iterations");
}

static void test_mpdu(void)
{
    uint8_t p[IWX_MPDU_DESC_BYTES + 30];
    struct iwx_mpdu m;

    memset(p, 0, sizeof(p));
    p[0] = 30;
    p[12] = 3;
    p[32] = 60;
    p[33] = 52;
    p[34] = 11;
    check(iwx_mpdu_read(p, sizeof(p), &m) == IWX_OK && m.length == 30 && m.channel == 11 &&
          m.rssi == -52 && m.frame == p + IWX_MPDU_DESC_BYTES, "a frame, its channel and the stronger chain");
    p[28] = 2;
    check(iwx_mpdu_read(p, sizeof(p), &m) == IWX_OK && m.rate == 55, "CCK at 5.5 Mb/s");
    p[28] = 7;
    p[29] = 1;
    check(iwx_mpdu_read(p, sizeof(p), &m) == IWX_OK && m.rate == 540, "OFDM at 54 Mb/s");
    p[29] = 2;
    check(iwx_mpdu_read(p, sizeof(p), &m) == IWX_OK && m.rate == 650, "802.11n at 65 Mb/s");
    p[28] = 0x17;
    p[29] = 0x0a;
    p[30] = 0x10;
    check(iwx_mpdu_read(p, sizeof(p), &m) == IWX_OK && m.rate == 3000,
          "and at 300, two streams in 40 MHz with the short guard");
    p[29] = 3;
    check(iwx_mpdu_read(p, sizeof(p), &m) == IWX_OK && m.rate == 0, "an 802.11ac rate is not named");
    p[33] = 0;
    check(iwx_mpdu_read(p, sizeof(p), &m) == IWX_OK && m.rssi == -60, "a chain that heard nothing is ignored");
    p[12] = 1;
    check(iwx_mpdu_read(p, sizeof(p), &m) != IWX_OK, "an overrun is dropped");
    p[12] = 3;
    p[0] = 31;
    check(iwx_mpdu_read(p, sizeof(p), &m) != IWX_OK, "a length past the packet is refused");
    p[0] = 10;
    check(iwx_mpdu_read(p, sizeof(p), &m) != IWX_OK, "a frame shorter than a header is refused");
    check(iwx_mpdu_read(p, IWX_MPDU_DESC_BYTES - 1, &m) != IWX_OK, "a descriptor cut short is refused");
}

/* Kosmos Open as its beacon says it: 11g, short preamble and slot. */
static struct iwx_join_bss open_bss(void)
{
    static const uint8_t rates[8] = { 0x82, 0x84, 0x8b, 0x96, 0x0c, 0x12, 0x18, 0x24 };
    struct iwx_join_bss b;

    memset(&b, 0, sizeof(b));
    memcpy(b.bssid, "\x02\x4b\x4f\x53\x57\x01", 6);
    b.channel = 1;
    b.interval = 100;
    b.capability = 0x0421;
    memcpy(b.rates, rates, sizeof(rates));
    b.rate_count = sizeof(rates);
    return b;
}

static void test_join(void)
{
    static struct iwxsim s;
    static const uint8_t mac[6] = { 0x02, 0x4b, 0x4f, 0x53, 0x4d, 0x53 };
    struct iwx_ctl c;
    struct iwx_ctl_facts f = ax201(false);
    struct iwx_join_bss b = open_bss();
    char order[256];

    iwx_ctl_start(&c, &f);
    check(!iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000), "no join before ready");

    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    b.channel = 14;
    check(!iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000) && c.stage == IWX_CTL_READY,
          "a channel the NVM does not allow is refused, and still ready");
    b = open_bss();
    check(iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000), "a join asked for once ready");
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(c.stage == IWX_CTL_JOINED && s.why == NULL, "the join reaches joined");
    check(strcmp(order, "1.8 5.8 1.28 1.2b 1.18 5.17 3.5") == 0,
          "PHY, RLC, MAC, binding, station, queue and session, in iwx_auth's order");
    check(s.phy_channel == 1 && s.rlc_chains == (0x3u << 1 | 1u << 10 | 1u << 12),
          "the PHY context on channel 1, RLC with both chains valid, one idle and one active");
    check(s.mac_added && memcmp(s.node, mac, 6) == 0 && memcmp(s.bssid, b.bssid, 6) == 0 &&
          s.mac_filter == 0x44, "the MAC context: our address, the BSSID, beacons and group frames let in");
    check(s.bound && s.station && memcmp(s.station_addr, b.bssid, 6) == 0,
          "bound, and the access point added as station 0");
    check(s.protect_tu == 900, "the session held for nine beacon intervals");
    check(s.queue && s.queue_tfds == 0x10000 && s.queue_counts == 0x20000,
          "the management queue given its TFDs and byte counts");
    check(!iwx_ctl_scan(&c, mac, 0), "no scan while joined");

    f.rlc = false;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(c.stage == IWX_CTL_JOINED && strcmp(order, "1.8 1.28 1.2b 1.18 5.17 3.5") == 0,
          "no RLC command for firmware without RLC_CONFIG v2");

    f = ax201(false);
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    s.refuse_status = IWX_ADD_STA;
    run(&c, &s, order, sizeof(order));
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(c.stage == IWX_CTL_FAILED && c.why && strstr(c.why, "station"),
          "a station refused by its status stops the join");

    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    s.refuse_status = IWX_BINDING_CONTEXT_CMD;
    run(&c, &s, order, sizeof(order));
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(c.stage == IWX_CTL_FAILED && c.why && strstr(c.why, "binding"),
          "a binding refused by its status stops the join");

    f = ax201(false);
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    check(!iwx_ctl_leave(&c), "nothing to leave when ready");
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(iwx_ctl_leave(&c), "a leave asked for once joined");
    walk(&c, &s, order, sizeof(order), IWX_CTL_READY);
    check(c.stage == IWX_CTL_READY && s.why == NULL && strcmp(order, "3.5 1.18 1.1e 1.18 5.17 1.19 1.2b 1.28 1.8") == 0,
          "session; station drained, flushed and undrained; queue, station, binding, MAC and PHY removed");
    check(s.flushes == 1 && !s.draining && !s.queue,
          "one flush while drained, and the drain lifted before the queue went");
    check(!s.station && !s.bound && !s.mac_added && s.phy_channel == 0 && s.protect_tu == 0,
          "the firmware holds nothing of the network");
    check(iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000) &&
          walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED) == IWX_CTL_JOINED,
          "and joins again");
    iwxsim_session_end(&s);
    drain(&c, &s);
    iwx_ctl_leave(&c);
    walk(&c, &s, order, sizeof(order), IWX_CTL_READY);
    check(c.stage == IWX_CTL_READY && strcmp(order, "1.18 1.1e 1.18 5.17 1.19 1.2b 1.28 1.8") == 0,
          "a session the firmware ended is not removed again");

    f.phy_version = 5;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    check(!iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000) && c.stage == IWX_CTL_FAILED,
          "a PHY context command of version 5 is refused");

    f = ax201(false);
    f.rate_v2 = false;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    check(!iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000) && c.stage == IWX_CTL_FAILED,
          "firmware wanting rate words of version 1 is refused");
}

static uint32_t at32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

/* 802.11n: what the firmware is told of the network, and an agreement on
 * bundles made, ended, and ended by a leave. */
static void test_ht(void)
{
    static struct iwxsim s;
    static const uint8_t mac[6] = { 0x02, 0x4b, 0x4f, 0x53, 0x4d, 0x53 };
    struct iwx_ctl c;
    struct iwx_ctl_facts f = ax201(false);
    struct iwx_join_bss b = open_bss();
    struct iwx_cmd cmd;
    struct iwx_nvm n;
    const uint8_t *p = cmd.payload;
    char order[256];

    f.baid = true;
    f.baid_version = 2;
    b.ht = true;
    b.ht_ampdu = 0x1b;
    b.ht_mcs[0] = b.ht_mcs[1] = 0xff;
    b.ht_protection = 3;

    memset(&n, 0, sizeof(n));
    n.rx_chains = 3;
    iwx_join_rlc(&f, &n, &cmd);
    check(at32(p + 4) == (3u << 1 | 2u << 10 | 2u << 12), "two chains listen");
    n.mimo_off = true;
    iwx_join_rlc(&f, &n, &cmd);
    check(at32(p + 4) == (3u << 1 | 1u << 10 | 1u << 12), "or one, where two streams are off");
    iwx_join_mac(mac, &b, 1, IWX_CTXT_MODIFY, &cmd);
    check(at32(p + 40) == 0x01800000u && at32(p + 56) == 2, "the MAC context: 802.11n, protected");
    iwx_join_station(&b, false, &cmd);
    check(at32(p + 20) == 0 && at32(p + 24) == 0x3c000000u, "a new station says nothing of it");
    iwx_join_station(&b, true, &cmd);
    check(at32(p + 20) == (3u << 19 | 6u << 23) && at32(p + 24) == 0x3ff80000u,
          "the update says bundles of 64 KB, 8 us apart");
    check(iwx_join_tlc(&b, &cmd) && p[5] == 1 && p[6] == 1 && le16at(p + 12) == 0xff &&
          le16at(p + 14) == 0 && le16at(p + 18) == 0 && le16at(p + 24) == 3839,
          "rate scaling: 802.11n's eight rates on chain A");
    iwx_join_no_bundles(3, 9, &cmd);
    check(cmd.length == 16 && at32(p) == 2 && at32(p + 4) == 9 && at32(p + 8) == 0,
          "version 1 ends an agreement by its number");

    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    b.ht = false;
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(!iwx_ctl_bundles(&c, 0, 0, 64), "no agreement before the association");
    c.bss.ht = true;
    iwx_ctl_associate(&c, &b, 1);
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(iwx_ctl_bundles(&c, 0, 100, 64), "bundles agreed for TID 0");
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(c.stage == IWX_CTL_ASSOCIATED && s.bundles == 1 && c.ba.id == 5 && c.ba_tids == 1 &&
          strcmp(order, "5.16") == 0, "the firmware's number for them is 5");
    iwx_ctl_bundles(&c, 0, 100, 64);
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(c.stage == IWX_CTL_ASSOCIATED && c.ba.id == IWX_BAID_REFUSED,
          "an agreement the firmware refuses is no failure");
    iwx_ctl_bundles(&c, 6, 7, 64);
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(s.bundles == 0x41 && c.ba.id == 11 && c.ba_tids == 0x41, "and a second for TID 6");
    iwx_ctl_no_bundles(&c, 0);
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(s.bundles == 0x40 && c.ba_tids == 0x40, "the first ended");
    iwx_ctl_leave(&c);
    walk(&c, &s, order, sizeof(order), IWX_CTL_READY);
    check(c.stage == IWX_CTL_READY && s.why == NULL && s.bundles == 0 && c.ba_tids == 0 &&
          strncmp(order, "5.16 1.d1", 9) == 0, "and the other as the network is left");
}

/* `iwx_run`'s commands after the join, and `iwx_run_stop`'s before the leave. */
static void test_associate(void)
{
    static struct iwxsim s;
    static const uint8_t mac[6] = { 0x02, 0x4b, 0x4f, 0x53, 0x4d, 0x53 };
    struct iwx_ctl c;
    struct iwx_ctl_facts f = ax201(false);
    struct iwx_join_bss b = open_bss(), latest;
    char order[256];

    b.dtim_period = 3;
    latest = b;
    latest.tsf = 5000000;
    latest.rstamp = 7000000;
    latest.dtim_count = 2;

    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    check(!iwx_ctl_associate(&c, &latest, 1), "no association before the join");
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(!iwx_ctl_associate(&c, &latest, 0), "an association id of 0 is refused");
    memcpy(latest.bssid, mac, 6);
    check(!iwx_ctl_associate(&c, &latest, 1) && c.stage == IWX_CTL_JOINED,
          "so is another network's beacon, and still joined");
    memcpy(latest.bssid, b.bssid, 6);
    check(iwx_ctl_associate(&c, &latest, 1), "an association asked for once joined");
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(c.stage == IWX_CTL_ASSOCIATED && s.why == NULL &&
          strcmp(order, "1.18 1.28 1.d1 1.d0 1.77 1.a9 5.f") == 0,
          "station, MAC, smart FIFO, multicast, power, MAC power and rate scaling, in iwx_run's order");
    check(s.assoc_id == 1 && s.dtim_interval == 300 && s.mac_filter == 0x04,
          "the MAC context associated as 1, a DTIM every 300 TUs, beacons no longer let in");
    check(s.sf_state == 1 && s.pass_all && s.keep_alive == 25 && s.tlc_rates == 0xff,
          "the FIFO full on, every group frame in, a keep-alive of 25 s, eight rates to scale over");
    check(!iwx_ctl_scan(&c, mac, 0), "no scan while associated");

    check(iwx_ctl_leave(&c), "a leave asked for once associated");
    walk(&c, &s, order, sizeof(order), IWX_CTL_READY);
    check(c.stage == IWX_CTL_READY && s.why == NULL &&
          strcmp(order, "1.d1 1.d2 1.28 3.5 1.18 1.1e 1.18 5.17 1.19 1.2b 1.28 1.8") == 0,
          "FIFO off, beacon filter off, MAC disassociated, then the joined leave's order");
    check(s.assoc_id == 0 && s.sf_state == 3 && !s.mac_added, "nothing of the association is left");

    f.sf_offload = true;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    iwx_ctl_associate(&c, &latest, 1);
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(c.stage == IWX_CTL_ASSOCIATED && strcmp(order, "1.18 1.28 1.d0 1.77 1.a9 5.f") == 0,
          "no smart FIFO command for firmware that runs it itself");
    iwx_ctl_leave(&c);
    walk(&c, &s, order, sizeof(order), IWX_CTL_READY);
    check(c.stage == IWX_CTL_READY && strncmp(order, "1.d2 1.28 3.5", 13) == 0, "nor on the way out");

    f = ax201(false);
    f.tlc_version = 3;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(!iwx_ctl_associate(&c, &latest, 1) && c.stage == IWX_CTL_FAILED && c.why &&
          strstr(c.why, "rate scaling"), "firmware wanting another rate scaling command is refused");

    f = ax201(false);
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    b.rates[0] = 0x83;                  /* 1.5 Mb/s, which no 11g index names */
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(!iwx_ctl_associate(&c, &latest, 1) && c.stage == IWX_CTL_FAILED && c.why &&
          strstr(c.why, "rate"), "a rate the firmware cannot name stops the association");
}

static void test_join_bytes(void)
{
    static const uint8_t mac[6] = { 2, 3, 4, 5, 6, 7 };
    static const uint8_t ones[8] = { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };
    struct iwx_ctl_facts f = ax201(false);
    struct iwx_join_bss b = open_bss();
    struct iwx_nvm n;
    struct iwx_cmd cmd;
    const uint8_t *p = cmd.payload;
    uint32_t cck, ofdm;

    memset(&n, 0, sizeof(n));
    n.rx_chains = 0x3;

    iwx_join_phy(&f, &n, 36, IWX_CTXT_ADD, &cmd);
    check(cmd.group == IWX_LONG_GROUP && cmd.code == 0x08 && cmd.length == 32 &&
          at32(p + 4) == 1 && at32(p + 8) == 36 && p[12] == 0 && p[13] == 0 && p[14] == 0 &&
          at32(p + 16) == 0 && at32(p + 20) == 0,
          "PHY context, wide form: channel 36 in the 5 GHz band, 20 MHz, LMAC 0, chains left to RLC");
    f.cdb = true;
    iwx_join_phy(&f, &n, 36, IWX_CTXT_ADD, &cmd);
    check(at32(p + 16) == 1, "with CDB, 5 GHz on the second LMAC");
    iwx_join_phy(&f, &n, 6, IWX_CTXT_ADD, &cmd);
    check(at32(p + 16) == 0 && p[12] == 1, "and 2.4 GHz on the first");
    f = ax201(false);
    f.phy_uhb = false;
    f.rlc = false;
    iwx_join_phy(&f, &n, 6, IWX_CTXT_REMOVE, &cmd);
    check(cmd.length == 28 && at32(p + 4) == 3 && p[8] == 1 && p[9] == 6 &&
          at32(p + 16) == (0x3u << 1 | 1u << 10 | 1u << 12),
          "PHY context, short form: band and channel in bytes, the chains in the command");

    f = ax201(false);
    iwx_join_rlc(&f, &n, &cmd);
    check(cmd.group == IWX_DATA_PATH_GROUP && cmd.code == 0x08 && cmd.version == 2 &&
          cmd.length == 32 && at32(p) == 0 && at32(p + 4) == 0x1406,
          "RLC_CONFIG v2: PHY 0, its chain word");

    iwx_join_mac(mac, &b, 0, IWX_CTXT_ADD, &cmd);
    check(cmd.code == 0x28 && cmd.length == 148 && at32(p + 8) == 5 && at32(p + 12) == 0 &&
          memcmp(p + 16, mac, 6) == 0 && memcmp(p + 24, b.bssid, 6) == 0,
          "MAC context: a BSS station, TSF A, our address and the BSSID");
    check(at32(p + 32) == 0xf && at32(p + 36) == 0x1, "11b basic rates: every CCK rate, and 6 Mb/s");
    check(at32(p + 44) == 0x20 && at32(p + 48) == 0x10 && at32(p + 52) == 0x44,
          "short preamble and slot, as the capability says; beacons and group frames in");
    check(p[60 + 5] == 0 && p[68 + 5] == 2 && p[76 + 5] == 4 && p[84 + 5] == 8 && p[92 + 5] == 16 &&
          at32(p + 60) == 0 && at32(p + 68) == (15u | 1023u << 16) && p[68 + 4] == 2 &&
          at32(p + 92) == (15u | 1023u << 16) && p[92 + 4] == 2,
          "each FIFO's own mask, and the channel waited for as DCF does");
    check(at32(p + 100) == 0 && at32(p + 116) == 100 && at32(p + 132) == 10 && at32(p + 136) == 0,
          "station data: not associated, beacon interval 100, listen interval 10");
    b.capability = 0x0001;
    iwx_join_mac(mac, &b, 0, IWX_CTXT_ADD, &cmd);
    check(at32(p + 44) == 0 && at32(p + 48) == 0, "long preamble and slot when the capability does not say");
    b.channel = 36;
    iwx_join_mac(mac, &b, 0, IWX_CTXT_ADD, &cmd);
    check(at32(p + 44) == 0x20 && at32(p + 48) == 0x10, "and always short on 5 GHz");
    iwx_join_mac(mac, &b, 0, IWX_CTXT_REMOVE, &cmd);
    check(cmd.length == 148 && at32(p + 4) == 3 && at32(p + 8) == 0 && p[16] == 0,
          "a removal carries only its action");

    b = open_bss();
    b.tsf = 0x100000000ull;
    b.rstamp = 1000;
    b.dtim_count = 2;
    b.dtim_period = 3;
    iwx_join_mac(mac, &b, 0x2a, IWX_CTXT_MODIFY, &cmd);
    check(at32(p + 4) == 2 && at32(p + 52) == 0x04 && at32(p + 100) == 1 &&
          at32(p + 104) == 1000 + 204800 && at32(p + 108) == 204800 && at32(p + 112) == 1 &&
          at32(p + 116) == 100 && at32(p + 124) == 300 && at32(p + 136) == 0x2a && at32(p + 140) == 1000,
          "associated: the DTIM two beacons on, by the chip's clock and the network's, id 42, beacons out");
    b.dtim_period = 0;
    iwx_join_mac(mac, &b, 0x2a, IWX_CTXT_MODIFY, &cmd);
    check(at32(p + 52) == 0x44, "beacons still let in when the network gave no DTIM period");

    iwx_join_sf(true, &cmd);
    check(cmd.group == 0 && cmd.code == 0xd1 && cmd.length == 92 && at32(p) == 1 &&
          at32(p + 4) == 4096 && at32(p + 8) == 4096 && at32(p + 12) == 1000000 && at32(p + 48) == 1000000 &&
          at32(p + 52) == 2016 && at32(p + 56) == 320 && at32(p + 68) == 10016 && at32(p + 72) == 2016 &&
          at32(p + 88) == 320, "smart FIFO full on: legacy watermark, a second's long delay, the associated timers");
    iwx_join_sf(false, &cmd);
    check(at32(p) == 3 && at32(p + 8) == 8192 && at32(p + 52) == 400 && at32(p + 88) == 160,
          "and off: the default watermark and timers");
    iwx_join_mcast(&b, &cmd);
    check(cmd.code == 0xd0 && cmd.length == 12 && p[0] == 1 && p[2] == 0 && p[3] == 1 &&
          memcmp(p + 4, b.bssid, 6) == 0, "multicast filter: our own filtered, every group frame passed");
    b.dtim_period = 3;
    iwx_join_power(&b, &cmd);
    check(cmd.code == 0xa9 && cmd.length == 40 && at32(p) == 0 && le16at(p + 4) == 0 &&
          le16at(p + 6) == 25, "MAC power: power save off, the keep-alive at its 25 s floor");
    b.interval = 10000;
    iwx_join_power(&b, &cmd);
    check(le16at(p + 6) == 90, "and three DTIMs when they are longer");
    b = open_bss();
    check(iwx_join_tlc(&b, &cmd) && cmd.group == IWX_DATA_PATH_GROUP && cmd.code == 0x0f &&
          cmd.length == 28 && p[0] == 0 && p[4] == 0 && p[5] == 0 && p[6] == 1 &&
          le16at(p + 10) == 0xff && le16at(p + 24) == 2312,
          "rate scaling: station 0, 20 MHz, non-HT, chain A, the eight rates in 11g order, 2312 bytes");

    b = open_bss();
    b.rates[4] = 0x8c;                  /* 6, 12 and 24 Mb/s basic too */
    b.rates[6] = 0x98;
    b.rates[7] = 0xb0;
    iwx_ack_rates(&b, &cck, &ofdm);
    check(cck == 0xf && ofdm == 0x25, "11g basic rates: CCK 0xf, OFDM 6, 12 and 24 at the firmware's bits");
    b.channel = 36;
    iwx_ack_rates(&b, &cck, &ofdm);
    check(cck == 0x1 && ofdm == 0x25, "on 5 GHz no CCK rate but 1 Mb/s, as iwx_ack_rates leaves it");
    b.rate_count = 1;
    b.rates[0] = 0xa4;                  /* 18 Mb/s alone */
    iwx_ack_rates(&b, &cck, &ofdm);
    check(ofdm == (1u << 4 | 1u << 2 | 1u), "18 Mb/s basic: its bit past the MIMO entry, 12 and 6 below it");

    b = open_bss();
    f.cdb = true;
    iwx_join_binding(&f, 36, IWX_CTXT_ADD, &cmd);
    check(cmd.code == 0x2b && cmd.length == 28 && at32(p) == 0 && at32(p + 4) == 1 &&
          at32(p + 8) == 0 && memcmp(p + 12, ones, 8) == 0 && at32(p + 20) == 0 && at32(p + 24) == 1,
          "binding: MAC 0 and two empty slots to PHY 0, on the 5 GHz LMAC");

    iwx_join_station(&b, false, &cmd);
    check(cmd.code == 0x18 && cmd.length == 48 && p[0] == 0 && memcmp(p + 8, b.bssid, 6) == 0 &&
          p[16] == 0 && at32(p + 24) == 0x3c000000u && p[37] == 0,
          "station 0: the BSSID, a link station, width and MIMO flags masked");
    iwx_join_station(&b, true, &cmd);
    check(p[0] == 1 && p[8] == 0, "an update says so, without the address");

    iwx_join_protect(900, IWX_CTXT_ADD, &cmd);
    check(cmd.group == IWX_MAC_CONF_GROUP && cmd.code == 0x05 && cmd.length == 24 &&
          at32(p + 4) == 1 && at32(p + 8) == 0 && at32(p + 12) == 900,
          "session protection for an association, 900 TUs");
}

/* The management queue's commands, a frame's head, TFD and byte count,
 * TX_CMD's notification, and iwxsim reading a frame back off its TFD. */
static void test_tx(void)
{
    static struct iwxsim s;
    static uint8_t head[IWX_TX_HEAD_MAX], body[64], tfd[IWX_TFD_BYTES];
    static const uint8_t mac[6] = { 0x02, 0x4b, 0x4f, 0x53, 0x4d, 0x53 };
    struct iwx_join_bss b = open_bss();
    struct iwx_cmd cmd;
    struct iwx_tx_done done;
    const uint8_t *p = cmd.payload;
    uint8_t answer[132], frame[64], resp[48];
    size_t n;

    iwx_tx_queue_add(0x1122334455667788ull, 0x99aabbccddeeff00ull, &cmd);
    check(cmd.group == IWX_DATA_PATH_GROUP && cmd.code == 0x17 && cmd.version == 3 &&
          cmd.length == 36 && at32(p) == 0 && at32(p + 4) == 1 && p[8] == 15 &&
          at32(p + 12) == 0 && at32(p + 16) == 5 && at32(p + 20) == 0xddeeff00u &&
          at32(p + 24) == 0x99aabbccu && at32(p + 28) == 0x55667788u && at32(p + 32) == 0x11223344u,
          "queue add: station 0's management TID, 256 slots, byte counts then TFDs");
    iwx_tx_queue_remove(&cmd);
    check(cmd.length == 36 && at32(p) == 1 && at32(p + 4) == 1 && at32(p + 8) == 15,
          "queue remove: the same station and TID");

    memset(answer, 0, sizeof(answer));
    answer[0] = 1;
    check(iwx_tx_queue_answer(answer, 8), "the answer names queue 1 at write index 0");
    answer[0] = 2;
    check(!iwx_tx_queue_answer(answer, 8), "another queue number is refused");
    answer[0] = 1;
    answer[4] = 3;
    check(!iwx_tx_queue_answer(answer, 8) && !iwx_tx_queue_answer(answer, 6),
          "so is another write index, or a short answer");

    iwx_tx_flush(&cmd);
    check(cmd.group == IWX_LONG_GROUP && cmd.code == 0x1e && cmd.length == 8 &&
          at32(p) == 0 && at32(p + 4) == 0xffff, "flush: station 0, every TID");
    memset(answer, 0, sizeof(answer));
    answer[2] = 1;
    check(iwx_tx_flush_answer(answer, 132) && !iwx_tx_flush_answer(answer, 8),
          "the flush's answer is 132 bytes for station 0");

    check(iwx_tx_rate(&b) == (1u << 14), "an 11b network's management frames at 1 Mb/s, CCK, antenna A");
    b.rates[0] = 0x02;                  /* 1 Mb/s no longer basic */
    b.rates[1] = 0x04;
    check(iwx_tx_rate(&b) == (1u << 14 | 2u), "the lowest basic rate, 5.5 Mb/s, CCK index 2");
    b.channel = 36;
    b.rate_count = 2;
    b.rates[0] = 0x0c;                  /* nothing basic */
    check(iwx_tx_rate(&b) == (1u << 14 | 1u << 8), "6 Mb/s OFDM on 5 GHz when nothing is basic");
    b.rates[1] = 0xa4;
    check(iwx_tx_rate(&b) == (1u << 14 | 1u << 8 | 3u), "18 Mb/s basic: OFDM index 3");
    b = open_bss();

    n = ieee80211_build_auth_open(frame, sizeof(frame), b.bssid, mac, 0);
    check(iwx_tx_header_length(frame, n) == 24 && iwx_tx_header_length(frame, 8) == 0,
          "a management header is 24 bytes; a frame cut short has none");
    check(iwx_tx_head(frame, n, 24, iwx_tx_rate(&b), false, 7, head) == 48 &&
          head[0] == 0x1c && head[1] == 0 && head[2] == 7 && head[3] == 1 &&
          at32(head + 4) == (n | 12u << 24) && at32(head + 8) == 3 && at32(head + 20) == (1u << 14) &&
          memcmp(head + 24, frame, 24) == 0,
          "the head: TX_CMD at slot 7 of queue 1, its length, a 12-word header, the rate given");
    frame[0] = 0x88;                    /* QoS data: a 26-byte header */
    check(iwx_tx_header_length(frame, n) == 26 &&
          iwx_tx_head(frame, n, 26, 0, false, 0, head) == 52 && at32(head + 4) == (n | (13u | 1u << 5) << 24) &&
          at32(head + 8) == 2 && at32(head + 20) == 0,
          "a 26-byte header is padded to 28, and rate 0 leaves the rate to the firmware");
    frame[0] = 0xb0;

    iwx_tx_tfd(0x1000, 48, 0x2000, 6, tfd);
    check(at32(tfd) == (3u | 20u << 16) && at32(tfd + 4) == 0x1000 && tfd[12] == 28 && tfd[13] == 0 &&
          at32(tfd + 14) == 0x1014 && tfd[22] == 6 && tfd[23] == 0 && at32(tfd + 24) == 0x2000,
          "the TFD: 20 bytes of head, the rest of it, then the body");
    iwx_tx_tfd(0x1000, 48, 0, 0, tfd);
    check(tfd[0] == 2 && tfd[22] == 0, "no body, two buffers");
    check(iwx_tx_count(30, 3) == 8 && iwx_tx_count(30, 7) == (8u | 1u << 12),
          "byte count: words, and a second 64-byte chunk past six buffers");

    memset(resp, 0, sizeof(resp));
    resp[0] = 1;
    resp[40] = 1;
    resp[44] = 8;
    resp[3] = 2;
    resp[4] = 0x0b;
    resp[8] = 0x2c;
    resp[9] = 0x01;
    check(iwx_tx_done_read(resp, 48, &done) == IWX_OK && done.sent && done.next == 8,
          "TX_CMD's notification: sent, and the ring done to slot 8");
    check(done.again == 2 && done.rate == 0x0b && done.air_us == 300,
          "sent again twice, its rate and its time on the air");
    resp[40] = 0x83;
    check(iwx_tx_done_read(resp, 48, &done) == IWX_OK && !done.sent && done.status == 0x83,
          "a frame not acknowledged");
    check(iwx_tx_done_read(resp, 44, &done) != IWX_OK, "a notification without its slot is refused");

    /* The frame off the queue as the chip reads it, the TFD's addresses
     * being this test's own pointers. */
    iwxsim_init(&s, false);
    s.phy_channel = 1;
    n = ieee80211_build_auth_open(frame, sizeof(frame), b.bssid, mac, 0);
    memcpy(body, frame + 24, n - 24);
    iwx_tx_head(frame, n, 24, iwx_tx_rate(&b), false, 0, head);
    iwx_tx_tfd((uintptr_t)head, 48, (uintptr_t)body, n - 24, tfd);
    check(!iwxsim_transmit(&s, tfd, iwx_tx_count(n, 3), 0) && s.why && strstr(s.why, "queue"),
          "no frame before the queue is added");
    s.why = NULL;
    s.queue = true;
    check(!iwxsim_transmit(&s, tfd, iwx_tx_count(n, 3) + 1, 0) && s.why && strstr(s.why, "byte count"),
          "a byte count that is not the frame's is refused");
    s.why = NULL;
    check(!iwxsim_transmit(&s, tfd, iwx_tx_count(n, 3), 1) && s.why, "so is a head at another slot");
    s.why = NULL;
    check(iwxsim_transmit(&s, tfd, iwx_tx_count(n, 3), 0) && s.sent == 1 &&
          s.air.client.state == WIFISIM_CLIENT_AUTHENTICATED,
          "an authentication frame read off its TFD reaches the access point");
    {
        static uint8_t rx[IWXSIM_RX_BYTES];
        size_t at = 0, used = iwxsim_take(&s, rx);
        struct iwx_rx_packet_view v;

        check(iwx_rx_packet(rx, sizeof(rx), &at, &v) && v.code == 0x1c && v.qid == 1 && v.idx == 0 &&
              iwx_tx_done_read(v.payload, v.payload_length, &done) == IWX_OK && done.sent &&
              done.next == 1 && used > 0,
              "and TX_CMD's notification says it went, the ring done to slot 1");
    }
    {
        static uint8_t rx[IWXSIM_RX_BYTES];
        struct iwx_rx_packet_view v;
        struct iwx_mpdu m;
        size_t at = 0;
        bool answered = false;

        s.mac_added = true;
        memcpy(s.node, mac, 6);
        memcpy(s.bssid, b.bssid, 6);
        (void)iwxsim_step(&s);
        (void)iwxsim_take(&s, rx);
        while (iwx_rx_packet(rx, sizeof(rx), &at, &v)) {
            if (v.group == 0 && v.code == IWX_RX_MPDU_CMD &&
                iwx_mpdu_read(v.payload, v.payload_length, &m) == IWX_OK &&
                m.frame[0] == 0xb0 && memcmp(m.frame + 4, mac, 6) == 0) {
                answered = true;
            }
        }
        check(answered, "the access point's answer comes back to the radio's own address");
    }
}

/* A data frame from the station to `bssid`, LLC and a few bytes of body. */
static unsigned data_frame(uint8_t *f, const uint8_t mac[6], const uint8_t bssid[6])
{
    static const uint8_t body[12] = { 0xaa, 0xaa, 0x03, 0, 0, 0, 0x88, 0x8e, 1, 2, 3, 4 };

    memset(f, 0, 24);
    f[0] = 0x08;
    f[1] = 0x01;                        /* to the DS */
    memcpy(f + 4, bssid, 6);
    memcpy(f + 10, mac, 6);
    memcpy(f + 16, bssid, 6);
    memcpy(f + 24, body, sizeof(body));
    return 24 + sizeof(body);
}

static void test_keys(void)
{
    static struct iwxsim s;
    static const uint8_t mac[6] = { 0x02, 0x4b, 0x4f, 0x53, 0x4d, 0x53 };
    static uint8_t head[IWX_TX_HEAD_MAX], frame[64], body[64];
    uint8_t key[16], tfd[IWX_TFD_BYTES];
    struct iwx_ctl c;
    struct iwx_ctl_facts f = ax201(false);
    struct iwx_join_bss b = open_bss();
    struct iwx_cmd cmd;
    const uint8_t *p = cmd.payload;
    char order[256];
    unsigned i, n;
    bool zero = true;

    for (i = 0; i < 16; i++) key[i] = (uint8_t)(0xa0 + i);

    iwx_join_key(true, true, 0, key, &cmd);
    check(cmd.group == IWX_DATA_PATH_GROUP && cmd.code == 0x18 && cmd.length == 80 &&
          at32(p) == 1 && at32(p + 4) == 1 && at32(p + 8) == 0 && at32(p + 12) == 0x02 &&
          memcmp(p + 16, key, 16) == 0,
          "SEC_KEY_CMD: added for station 0, id 0, CCMP, the key's 16 bytes");
    for (i = 32; i < 80; i++) zero = zero && p[i] == 0;
    check(zero, "and the rest zero: no TKIP keys, both counters from 0");
    iwx_join_key(true, false, 2, key, &cmd);
    check(at32(p + 8) == 2 && at32(p + 12) == 0x42, "a group key: its id, CCMP and multicast");
    iwx_join_key(false, false, 2, NULL, &cmd);
    check(cmd.length == 80 && at32(p) == 3 && at32(p + 8) == 2 && at32(p + 12) == 0x42 && p[16] == 0,
          "a removal names the key and carries no key");

    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    check(!iwx_ctl_key(&c, true, 0, key), "no key before the association");
    iwx_ctl_associate(&c, &b, 1);
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(!iwx_ctl_key(&c, false, 4, key) && !iwx_ctl_key(&c, true, 1, key) &&
          c.stage == IWX_CTL_ASSOCIATED, "a key id past 3, or a pairwise key not at 0, is refused");

    /* A data frame on the queue, as the driver puts one there. */
    s.queue = true;
    n = data_frame(frame, mac, b.bssid);
    memcpy(body, frame + 24, n - 24);
    iwx_tx_head(frame, n, 24, iwx_tx_rate(&b), false, 0, head);
    iwx_tx_tfd((uintptr_t)head, 48, (uintptr_t)body, n - 24, tfd);
    check(iwxsim_transmit(&s, tfd, iwx_tx_count(n, 3), 0) && s.air.air_length == n &&
          !(s.air.air[1] & 0x40), "before the key, a data frame goes out in the clear");

    check(iwx_ctl_key(&c, true, 0, key) && c.stage == IWX_CTL_KEY, "the pairwise key given");
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(c.stage == IWX_CTL_ASSOCIATED && strcmp(order, "5.18") == 0 && c.pairwise_key &&
          s.pairwise_key && s.air.pairwise.set && c.key.key[0] == 0,
          "one SEC_KEY_CMD, the firmware holds it, and the controller's copy is wiped");
    check(iwx_ctl_key(&c, false, 1, key), "a group key given");
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(c.group_keys == 0x2 && s.group_keys == 0x2 && s.air.group[1].set, "held at id 1");

    iwx_tx_head(frame, n, 24, iwx_tx_rate(&b), false, 1, head);
    check(!iwxsim_transmit(&s, tfd, iwx_tx_count(n, 3), 1) && s.why && strstr(s.why, "clear"),
          "a data frame in the clear under the pairwise key is refused");
    s.why = NULL;
    i = iwx_tx_head(frame, n, 24, iwx_tx_rate(&b), true, 1, head);
    check(i == 48 && (at32(head + 4 + 4) & 0x2u) == 0 && (head[4 + 20 + 1] & 0x40) &&
          !(frame[1] & 0x40), "protected: no ENCRYPT_DIS, the Protected bit set in the head's copy");
    check(iwxsim_transmit(&s, tfd, iwx_tx_count(n, 3), 1) && s.sealed == 1 &&
          s.air.air_length == n + 16 && (s.air.air[1] & 0x40),
          "and the air carries it sealed: CCMP header and MIC added");

    check(iwx_ctl_leave(&c), "a leave with two keys held");
    walk(&c, &s, order, sizeof(order), IWX_CTL_READY);
    check(c.stage == IWX_CTL_READY && s.why == NULL && strncmp(order, "5.18 5.18 1.d1 1.d2 1.28", 24) == 0,
          "the pairwise key removed, then the group key, then the association undone");
    check(!c.pairwise_key && !c.group_keys && !s.pairwise_key && !s.group_keys && !s.air.pairwise.set,
          "no key is left anywhere");

    iwxsim_init(&s, false);
    s.assoc_id = 1;
    s.pairwise_key = true;
    s.phy_channel = 1;
    iwx_join_mac(mac, &b, 0, IWX_CTXT_MODIFY, &cmd);
    {
        static uint8_t bytes[IWX_CMD_HEADER + IWX_CMD_PAYLOAD_MAX];
        size_t m = iwx_cmd_bytes(&cmd, 0, 0, bytes);

        check(!iwxsim_command(&s, bytes, m), "the firmware will not disassociate with a key held");
    }

    f.key_version = 2;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    run(&c, &s, order, sizeof(order));
    iwx_ctl_join(&c, mac, &b, 0x10000, 0x20000);
    walk(&c, &s, order, sizeof(order), IWX_CTL_JOINED);
    iwx_ctl_associate(&c, &b, 1);
    walk(&c, &s, order, sizeof(order), IWX_CTL_ASSOCIATED);
    check(!iwx_ctl_key(&c, true, 0, key) && c.stage == IWX_CTL_FAILED && strstr(c.why, "key"),
          "firmware wanting another key command is refused");
}

/* A heard frame's descriptor and bytes, as the chip writes them. */
static void heard_frame(uint8_t *p, const uint8_t *frame, unsigned n, uint32_t status, bool pad)
{
    memset(p, 0, IWX_MPDU_DESC_BYTES);
    p[0] = (uint8_t)n;
    p[3] = pad ? 0x20 : 0;
    p[12] = (uint8_t)status;
    p[13] = (uint8_t)(status >> 8);
    memcpy(p + IWX_MPDU_DESC_BYTES, frame, n);
}

static void test_rx_open(void)
{
    static const uint8_t mac[6] = { 2, 3, 4, 5, 6, 7 }, ap[6] = { 2, 9, 9, 9, 9, 9 };
    uint8_t plain[64], sealed[80], p[IWX_MPDU_DESC_BYTES + 80], out[80];
    struct iwx_rx_keys keys;
    struct iwx_mpdu m;
    unsigned n = data_frame(plain, ap, mac), i;
    uint32_t good = 0x3u | 2u << 8 | 1u << 11 | 1u << 6;

    memset(&keys, 0, sizeof(keys));
    plain[1] = 0x02;                    /* from the DS */
    memcpy(sealed, plain, 24);
    sealed[1] |= 0x40;
    memcpy(sealed + 24, "\x05\x00\x00\x20\x00\x00\x00\x00", 8);    /* PN 5, key id 0 */
    memcpy(sealed + 32, plain + 24, n - 24);

    heard_frame(p, plain, n, 3, false);
    check(iwx_mpdu_read(p, sizeof(p), &m) == IWX_OK && iwx_rx_open(&m, &keys, out, sizeof(out)) == n &&
          memcmp(out, plain, n) == 0, "a frame in the clear goes up as it came");

    heard_frame(p, sealed, n + 8, good, false);
    iwx_mpdu_read(p, sizeof(p), &m);
    check(iwx_rx_open(&m, &keys, out, sizeof(out)) == 0, "a protected frame under no key is dropped");
    iwx_rx_key_set(&keys.pairwise, 0);
    check(iwx_rx_open(&m, &keys, out, sizeof(out)) == n && memcmp(out, plain, n) == 0 &&
          keys.pairwise.pn[0] == 5, "decrypted: CCMP header out, Protected bit cleared, PN 5 taken");
    check(iwx_rx_open(&m, &keys, out, sizeof(out)) == 0, "the same packet number again is a replay");
    sealed[24] = 6;
    heard_frame(p, sealed, n + 8, good & ~(1u << 6), false);
    iwx_mpdu_read(p, sizeof(p), &m);
    check(iwx_rx_open(&m, &keys, out, sizeof(out)) == 0 && keys.pairwise.pn[0] == 5,
          "a MIC the chip did not pass is dropped, and the counter kept");
    heard_frame(p, sealed, n + 8, 3u | 1u << 8 | 1u << 11 | 1u << 6, false);
    iwx_mpdu_read(p, sizeof(p), &m);
    check(iwx_rx_open(&m, &keys, out, sizeof(out)) == 0, "so is one the chip did not open as CCM");
    sealed[27] = 0;
    heard_frame(p, sealed, n + 8, good, false);
    iwx_mpdu_read(p, sizeof(p), &m);
    check(iwx_rx_open(&m, &keys, out, sizeof(out)) == 0, "so is one without the extended IV");
    sealed[27] = 0x20;

    /* A group frame under key id 1, whose handshake said 9. */
    memset(sealed + 4, 0xff, 6);
    sealed[27] = 0x60;
    sealed[24] = 9;
    heard_frame(p, sealed, n + 8, good, false);
    iwx_mpdu_read(p, sizeof(p), &m);
    iwx_rx_key_set(&keys.group[1], 9);
    check(iwx_rx_open(&m, &keys, out, sizeof(out)) == 0, "a group frame at the handshake's counter is a replay");
    sealed[24] = 10;
    heard_frame(p, sealed, n + 8, good, false);
    iwx_mpdu_read(p, sizeof(p), &m);
    check(iwx_rx_open(&m, &keys, out, sizeof(out)) == n && keys.group[1].pn[0] == 10,
          "and one past it is taken under key id 1");

    /* A QoS frame of TID 3 with the chip's two bytes after the CCMP header. */
    memcpy(sealed, plain, 24);
    sealed[0] = 0x88;
    sealed[1] = 0x42;
    sealed[24] = 3;
    sealed[25] = 0;
    memcpy(sealed + 26, "\x07\x00\x00\x20\x00\x00\x00\x00", 8);
    sealed[34] = sealed[35] = 0xee;
    memcpy(sealed + 36, plain + 24, n - 24);
    heard_frame(p, sealed, n + 12, good, true);
    iwx_mpdu_read(p, sizeof(p), &m);
    i = iwx_rx_open(&m, &keys, out, sizeof(out));
    check(i == n + 2 && out[1] == 0x02 && out[24] == 3 && memcmp(out + 26, plain + 24, n - 24) == 0 &&
          keys.pairwise.pn[3] == 7 && keys.pairwise.pn[0] == 5,
          "padding and CCMP header out of a QoS frame, its PN counted under TID 3");
    check(iwx_rx_open(&m, &keys, out, n) == 0, "a frame longer than the room is dropped");
}

int main(void)
{
    test_sequence(false);
    test_sequence(true);
    test_skips();
    test_failures();
    test_bytes();
    test_mac();
    test_scan();
    test_request();
    test_mpdu();
    test_join();
    test_join_bytes();
    test_associate();
    test_ht();
    test_tx();
    test_keys();
    test_rx_open();
    printf("iwxctl: %d checks, %d failed\n", checks, failed);
    return failed != 0;
}

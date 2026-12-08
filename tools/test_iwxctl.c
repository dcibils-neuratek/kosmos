/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The AX201's init sequence (`docs/wifi.md` W8c) against `iwxsim`: every
 * command in `iwx_init_hw`'s order, the NVM read at both versions, what
 * the firmware is told, and the ways it can stop.
 *
 *   build/host/test_iwxctl
 */

#include <stdio.h>
#include <string.h>

#include "iwx_ctl.h"
#include "iwxsim.h"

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
    f.phy_sku = 0x7u << 16;             /* three TX chains offered */
    f.integrated = true;
    f.ltr_delay = IWX_LTR_DELAY_200;
    f.xtal_latency = 500;
    return f;
}

/* Runs the sequence to its end; `order` gets each command's group and code. */
static enum iwx_ctl_stage run(struct iwx_ctl *c, struct iwxsim *s, char *order, size_t room)
{
    static uint8_t bytes[IWX_CMD_HEADER + IWX_CMD_PAYLOAD_MAX], rx[IWXSIM_RX_BYTES];
    struct iwx_cmd cmd;
    uint8_t idx = 0;
    int rounds;

    order[0] = '\0';
    for (rounds = 0; rounds < 32 && c->stage < IWX_CTL_READY; rounds++) {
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

static void test_sequence(bool v4)
{
    struct iwx_ctl c;
    struct iwxsim s;
    struct iwx_ctl_facts f = ax201(v4);
    char order[256], line[400];

    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, v4);
    check(run(&c, &s, order, sizeof(order)) == IWX_CTL_READY, v4 ? "v4: ready" : "v3: ready");

    snprintf(line, sizeof(line), "%s: the commands in iwx_init_hw's order: %s", v4 ? "v4" : "v3", order);
    check(strcmp(order, "2.3 c.0 c.2 1.98 1.9b 2.1 5.0 1.77 1.c8") == 0, line);

    check(c.nvm.band_24 && c.nvm.band_52 && c.nvm.he && c.nvm.lar, "the NVM's bands, 11ax and LAR");
    check(c.nvm.version == 0x0a1d && c.nvm.tx_chains == 3, "the NVM's version and chains");
    snprintf(line, sizeof(line), "48 channels allowed, 14 and the last two not: %u", c.nvm.channels);
    check(c.nvm.channels == 48 && c.nvm.channel[12] == 13 && c.nvm.channel[13] == 36 &&
          c.nvm.channel[47] == 173, line);
    check(s.tx_ant == 3, "antennas: the firmware's three and the NVM's two");
    check(s.soc_flags == 4, "SoC: integrated, the 200 us LTR delay in bits 2 and 3");
    check(c.mcc == ('U' << 8 | 'S'), "the regulatory domain the firmware chose");
}

static void test_skips(void)
{
    struct iwx_ctl c;
    struct iwxsim s;
    struct iwx_ctl_facts f = ax201(false);
    char order[256];

    f.dqa = false;
    iwx_ctl_start(&c, &f);
    iwxsim_init(&s, false);
    s.lar = false;
    run(&c, &s, order, sizeof(order));
    check(c.stage == IWX_CTL_READY && strcmp(order, "2.3 c.0 c.2 1.98 1.9b 2.1 1.77") == 0,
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
    struct iwx_ctl c;
    struct iwxsim s;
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
    struct iwx_cmd cmd;
    uint8_t out[IWX_CMD_HEADER + IWX_CMD_PAYLOAD_MAX], tfd[IWX_TFD_BYTES];
    struct iwxsim s;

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

int main(void)
{
    test_sequence(false);
    test_sequence(true);
    test_skips();
    test_failures();
    test_bytes();
    test_mac();
    printf("iwxctl: %d checks, %d failed\n", checks, failed);
    return failed != 0;
}

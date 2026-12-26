/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The firewall's decisions (`user/servers/fwrules.c`): who is on the local
 * network, whose datagrams are answers, how many connections may be
 * unfinished, and who may reach a program. And its settings, read, written
 * and made into rules (`fwconf.c`).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../user/servers/fwconf.h"
#include "../user/servers/fwrules.h"

static unsigned checks, failed;

static void check(bool ok, const char *what)
{
    checks++;
    if (!ok) {
        failed++;
        printf("FAIL: %s\n", what);
    }
}

#define A(a, b, c, d) ((const uint8_t[4]){ a, b, c, d })

static const char SETTINGS[] =
    "# a comment\n"
    "firewall on\n"
    "ping off\n"
    "home cable 52:55:0a:00:02:02\n"
    "home wifi 3c:84:6a:01:02:03 436173612032 Casa 2\n"
    "home vpn 10.7.0.2\n"
    "public wifi 3c:84:6a:09:09:09 436166c3a9 Caf?\n"
    "program chosen 192.168.1.31,192.168.1.40 /Kosmos/Programs/vncd.lua\n"
    "program nobody /Home/My Programs/a b.lua\n"
    "program anyone /Kosmos/Programs/httpd.lua\n"
    "program chosen - smbd\n"
    "block 192.168.1.66\n";

static int lines(const char *text)
{
    struct fwconf c;
    int line;

    fwconf_init(&c);
    line = fwconf_read(&c, text, strlen(text));
    fwconf_free(&c);
    return line;
}

static void settings(void)
{
    static const char *const BAD[] = {
        "firewall maybe", "home cable 52:55:0a:00:02", "home wifi 52:55:0a:00:02:02",
        "home wifi 52:55:0a:00:02:02 4", "home vpn 10.7.0", "home cable 52:55:0a:00:02:02 x",
        "program some /a", "program local", "program chosen 1.2.3 /a", "block 1.2.3.4.5",
        "block 256.1.1.1", "block", "open everything",
    };
    struct fwconf c, again;
    struct fw_table t;
    static uint64_t rules[512];
    struct net_addr late = { { 192, 168, 1, 77 } };
    struct fw_network n;
    size_t length, length2, i;
    char *text, *text2;
    uint64_t bytes;

    fwconf_init(&c);
    check(fwconf_read(&c, SETTINGS, strlen(SETTINGS)) == 0, "the settings are read");
    check(c.flags == (FW_ON | FW_GUARD), "ping is off and the rest on");
    check(c.networks == 4 && c.programs == 4 && c.blocks == 1, "each line is kept");

    text = fwconf_text(&c, &length);
    fwconf_init(&again);
    check(text != NULL && fwconf_read(&again, text, length) == 0, "what is written is read");
    text2 = fwconf_text(&again, &length2);
    check(text2 != NULL && length == length2 && memcmp(text, text2, length) == 0,
          "and is written the same");
    free(text);
    free(text2);
    fwconf_free(&again);

    for (i = 0; i < sizeof(BAD) / sizeof(BAD[0]); i++) {
        check(lines(BAD[i]) == 1, BAD[i]);
    }
    check(lines("firewall on\n\nblock x\n") == 3, "the line at fault is named");

    bytes = fwconf_rules(&c, &late, 1, rules, sizeof(rules));
    check(bytes <= sizeof(rules) && fw_open(&t, rules, bytes), "the rules open");
    check(!fw_open(&t, rules, bytes - 1), "and do not when cut short");
    check(fw_open(&t, rules, bytes), "the rules open again");

    memset(&n, 0, sizeof(n));
    n.kind = FW_NET_WIFI;
    memcpy(n.router, "\x3c\x84\x6a\x01\x02\x03", 6);
    memcpy(n.name, "Casa 2", 6);
    n.length = 6;
    check(fw_home(&t, &n), "the Wi-Fi at home is Home");
    n.router[5]++;
    check(!fw_home(&t, &n), "the same name with another router is not");
    n = c.network[3].n;
    check(!fw_home(&t, &n) && fwconf_known(&c, &n) != NULL, "nor is a Public one, which is known");
    memset(&n, 0, sizeof(n));
    check(!fw_home(&t, &n) && fwconf_known(&c, &n) == NULL, "nor is no network");

    check(fw_reach(&t, "/Kosmos/Programs/vncd.lua", A(192, 168, 1, 31), true, true) == FW_YES,
          "a chosen computer");
    check(fw_reach(&t, "/Kosmos/Programs/vncd.lua", A(192, 168, 1, 32), true, true)
          == FW_WHY_CHOSEN, "one that is not chosen");
    check(fw_reach(&t, "smbd", A(192, 168, 1, 31), true, true) == FW_WHY_CHOSEN,
          "no computers chosen lets nobody in");
    check(fw_reach(&t, "/Home/My Programs/a b.lua", A(192, 168, 1, 31), true, true)
          == FW_WHY_NOBODY, "a program for nobody");
    check(fw_reach(&t, "/Kosmos/Programs/httpd.lua", A(203, 0, 113, 9), true, false) == FW_YES,
          "one for anyone, from the internet");
    check(fw_reach(&t, "/Kosmos/Programs/httpd.lua", A(203, 0, 113, 9), false, false)
          == FW_WHY_PUBLIC, "and on a Public network, nobody");
    check(fw_reach(&t, "/new.lua", A(192, 168, 1, 31), true, true) == FW_YES,
          "a program with no rule answers the local network");
    check(fw_reach(&t, "/new.lua", A(203, 0, 113, 9), true, false) == FW_WHY_OUTSIDE,
          "and nobody else");
    check(fw_reach(&t, "/Kosmos/Programs/httpd.lua", A(192, 168, 1, 66), true, true)
          == FW_WHY_BLOCKED, "a blocked address");
    check(fw_reach(&t, "/new.lua", late.byte, true, true) == FW_WHY_BLOCKED,
          "and one blocked for a while");
    check(fw_reach(NULL, "/new.lua", late.byte, true, true) == FW_WHY_CLOSED,
          "nobody before the first rules");
    check(fw_ping(&t, A(192, 168, 1, 31), true, true) == FW_WHY_NOBODY, "ping is off");
    t.flags |= FW_PING;
    check(fw_ping(&t, A(192, 168, 1, 31), true, true) == FW_YES, "ping is on");
    check(fw_ping(&t, A(192, 168, 1, 31), false, true) == FW_WHY_PUBLIC, "but not in Public");
    t.flags = 0;
    check(fw_reach(&t, "/new.lua", A(203, 0, 113, 9), false, false) == FW_YES,
          "turned off, everybody may");
    t.flags = FW_CUT;
    check(fw_reach(&t, "/new.lua", A(192, 168, 1, 31), true, true) == FW_WHY_CLOSED,
          "disconnected, nobody may, even turned off");

    ((struct fw_program *)(uintptr_t)t.program)->count = 1000;
    check(!fw_open(&t, rules, bytes), "a rule past the end is refused");

    check(fwconf_program(&c, "smbd", FW_LOCAL, NULL, 0) && c.programs == 4
          && fwconf_rule(&c, "smbd")->reach == FW_LOCAL, "a rule is replaced");
    check(!fwconf_program(&c, "a\nblock", FW_LOCAL, NULL, 0), "a name of two lines is refused");
    check(fwconf_block(&c, (struct net_addr){ { 192, 168, 1, 66 } }, false) && c.blocks == 0,
          "an address let go");
    fwconf_free(&c);
}

static void stops(void)
{
    static struct fw_stops t;
    unsigned i, held = 0;

    for (i = 1; i <= 38; i++) {
        fw_stopped(&t, A(203, 0, 113, 77), FW_WHY_UNUSED, "", (uint16_t)(20 + i), i);
        fw_stopped(&t, A(203, 0, 113, 77), FW_WHY_UNUSED, "", (uint16_t)(20 + i), i);
    }
    check(t.row[0].s.count == 76 && t.row[0].s.ports == 38 && t.next == 1,
          "a scan is one row, with its ports");

    fw_stopped(&t, A(192, 168, 1, 31), FW_WHY_CHOSEN, "vncd", 5900, 1000000);
    for (i = 0; i < 100000; i++) {
        fw_stopped(&t, A(11, (uint8_t)(i >> 16), (uint8_t)(i >> 8), (uint8_t)i), FW_WHY_UNUSED,
                   "", 22, 1000 + i);
    }
    for (i = 0; i < FW_STOPS; i++) {
        held += t.row[i].s.why == FW_WHY_CHOSEN;
    }
    check(held == 1, "a hundred thousand addresses do not push out a newer row");
}

int main(void)
{
    static struct fw_flows flows;
    const uint8_t *me = A(192, 168, 1, 40), *mask = A(255, 255, 255, 0);
    const uint8_t *far = A(203, 0, 113, 9);
    unsigned i, kept = 0;

    check(fw_local(A(192, 168, 1, 7), me, mask), "a neighbour is local");
    check(!fw_local(A(192, 168, 2, 7), me, mask), "the next network is not");
    check(!fw_local(far, me, mask), "the internet is not");
    check(!fw_local(me, me, mask), "this machine's own address from outside is not");
    check(!fw_local(A(192, 168, 1, 255), me, mask), "nor the network's last address");
    check(!fw_local(A(192, 168, 1, 0), me, mask), "nor its first");
    check(!fw_local(far, me, A(0, 0, 0, 0)), "a mask of no bits lets nobody in");
    check(!fw_local(A(0, 0, 0, 0), me, mask), "nor does no address");
    check(fw_local(A(10, 1, 200, 3), A(10, 1, 4, 5), A(255, 255, 0, 0)), "a wider network");
    check(fw_local(A(10, 0, 0, 0), A(10, 0, 0, 1), A(255, 255, 255, 254)), "a network of two");
    check(!fw_local(A(10, 0, 0, 2), A(10, 0, 0, 1), A(255, 255, 255, 255)), "a network of one");

    check(!fw_expected(&flows, 5000, far, 53, 100, 50), "nothing sent, nothing expected");
    fw_sent(&flows, 5000, far, 53, 100);
    check(fw_expected(&flows, 5000, far, 53, 150, 50), "an answer in time");
    check(!fw_expected(&flows, 5000, far, 53, 151, 50), "one too late");
    check(!fw_expected(&flows, 5001, far, 53, 101, 50), "one to another port here");
    check(!fw_expected(&flows, 5000, far, 54, 101, 50), "one from another port there");
    check(!fw_expected(&flows, 5000, A(203, 0, 113, 8), 53, 101, 50), "one from another machine");
    fw_sent(&flows, 5000, far, 53, 200);
    check(fw_expected(&flows, 5000, far, 53, 240, 50), "sent again, expected for longer");
    fw_forget(&flows, 5000);
    check(!fw_expected(&flows, 5000, far, 53, 201, 50), "forgotten with its port");

    /* Many peers: one spoken to all along is kept while others come and go. */
    for (i = 0; i < 100000; i++) {
        uint8_t to[4] = { 11, (uint8_t)(i >> 16), (uint8_t)(i >> 8), (uint8_t)i };

        fw_sent(&flows, 6881, to, 6881, 1000 + i);
        fw_sent(&flows, 51820, far, 51820, 1000 + i);
    }
    check(fw_expected(&flows, 51820, far, 51820, 101000, 50), "a busy flow outlives a hundred thousand others");
    for (i = 99000; i < 100000; i++) {
        uint8_t to[4] = { 11, (uint8_t)(i >> 16), (uint8_t)(i >> 8), (uint8_t)i };

        kept += fw_expected(&flows, 6881, to, 6881, 101000, 5000);
    }
    check(kept > 950, "the last thousand peers are nearly all remembered");

    check(fw_half_open(0, 0, 64) == FW_ROOM, "the first connection");
    check(fw_half_open(63, 31, 64) == FW_ROOM, "the last with room");
    check(fw_half_open(64, 0, 64) == FW_REPLACE, "one more takes the oldest's place");
    check(fw_half_open(40, 32, 64) == FW_REFUSE, "too many from one address");
    check(fw_half_open(64, 32, 64) == FW_REFUSE, "which may not push others out");

    settings();
    stops();

    if (failed == 0) {
        printf("PASS: %u checks on the firewall's rules\n", checks);
    }
    return failed != 0;
}

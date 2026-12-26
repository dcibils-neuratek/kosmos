/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The firewall's decisions (`user/servers/fwrules.c`): who is on the local
 * network, whose datagrams are answers, and how many connections may be
 * unfinished.
 */
#include <stdio.h>
#include <string.h>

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

    if (failed == 0) {
        printf("PASS: %u checks on the firewall's rules\n", checks);
    }
    return failed != 0;
}

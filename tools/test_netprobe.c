/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/* `user/servers/netprobe.c`: the questions it asks, and what it takes for an
 * answer. Every answer is also tried cut short at every length. */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "bytes.h"
#include "inetsum.h"
#include "netprobe.h"

static int checks, failed;

static void is(bool ok, const char *what)
{
    checks++;
    if (!ok) {
        failed++;
        printf("FAIL: %s\n", what);
    }
}

static const uint8_t ROUTER_MAC[6] = { 2, 0, 0, 0, 0, 1 };

static struct netprobe fresh(enum netprobe_kind kind)
{
    struct netprobe p = { .kind = kind, .mac = { 2, 0, 0, 0, 0, 9 }, .address = { 192, 168, 1, 20 },
                          .router = { 192, 168, 1, 1 }, .dns = { 192, 168, 1, 1 },
                          .host = { 93, 184, 216, 34 }, .port = 443 };

    strcpy(p.name, "example.org");
    p.name_length = 11;
    return p;
}

/* Heard whole; and cut anywhere, from memory of exactly that size, never. */
static enum netprobe_said hear(struct netprobe *p, const uint8_t *frame, unsigned length,
                               uint8_t *reply, unsigned *n)
{
    unsigned cut;

    for (cut = 0; cut < length; cut++) {
        struct netprobe q = *p;
        uint8_t *exact = malloc(cut ? cut : 1);

        memcpy(exact, frame, cut);
        if (netprobe_heard(&q, exact, cut, reply, n) != NETPROBE_NOTHING) {
            is(false, "a frame cut short was taken");
        }
        free(exact);
    }

    return netprobe_heard(p, frame, length, reply, n);
}

/* The question turned round into an answer from where it went. */
static void turn(uint8_t *f, uint8_t protocol)
{
    uint8_t t[4];

    memcpy(t, f + 26, 4);
    memcpy(f + 26, f + 30, 4);
    memcpy(f + 30, t, 4);
    memcpy(t, f + 34, 2);
    memcpy(f + 34, f + 36, 2);
    memcpy(f + 36, t, 2);
    f[23] = protocol;
}

static void meet_router(struct netprobe *p)
{
    uint8_t f[NETPROBE_FRAME_MAX], reply[NETPROBE_FRAME_MAX];
    unsigned n = netprobe_ask(p, f), r;

    is(n == 42 && get_be16(f + 12) == 0x0806 && f[0] == 0xff && memcmp(f + 38, p->router, 4) == 0,
       "the router is asked for first");
    f[21] = 2;
    memcpy(f + 22, ROUTER_MAC, 6);
    memcpy(f + 28, p->router, 4);
    memcpy(f + 38, p->address, 4);
    is(hear(p, f, n, reply, &r) == NETPROBE_NOTHING && p->router_known
       && memcmp(p->router_mac, ROUTER_MAC, 6) == 0, "the router's answer is kept");

    f[21] = 1;
    is(netprobe_heard(p, f, n, reply, &r) == NETPROBE_REPLY && r == 42 && reply[21] == 2
       && memcmp(reply, ROUTER_MAC, 6) == 0 && memcmp(reply + 28, p->address, 4) == 0,
       "the router asking for this address is answered");
}

static void name(void)
{
    struct netprobe p = fresh(NETPROBE_NAME);
    uint8_t f[NETPROBE_FRAME_MAX], reply[NETPROBE_FRAME_MAX];
    unsigned n, r;

    meet_router(&p);
    n = netprobe_ask(&p, f);
    is(n == 14 + 20 + 8 + 12 + 13 + 4 && memcmp(f, ROUTER_MAC, 6) == 0 && inet_checksum(f + 14, 20) == 0
       && get_be16(f + 36) == 53 && memcmp(f + 54, "\7example\3org", 13) == 0, "the name is asked again");
    is(netprobe_heard(&p, f, n, reply, &r) == NETPROBE_NOTHING, "its own question is no answer");
    turn(f, 17);
    f[44] |= 0x80;
    f[45] = 2;
    is(hear(&p, f, n, reply, &r) == NETPROBE_NOTHING, "a server that could ask nobody is no answer");
    f[45] = 3;
    is(hear(&p, f, n, reply, &r) == NETPROBE_BACK, "no such name is an answer");
    f[45] = 0;
    is(hear(&p, f, n, reply, &r) == NETPROBE_BACK, "an address is an answer");
    f[43] ^= 1;
    is(hear(&p, f, n, reply, &r) == NETPROBE_NOTHING, "another question's answer is not");
}

static void host(void)
{
    struct netprobe p = fresh(NETPROBE_HOST);
    uint8_t f[NETPROBE_FRAME_MAX], reply[NETPROBE_FRAME_MAX];
    unsigned n, r;

    meet_router(&p);
    n = netprobe_ask(&p, f);
    is(n == 54 && f[47] == 0x02 && get_be16(f + 36) == 443
       && inet_tcp_checksum(f + 26, f + 30, f + 34, 20) == 0, "the computer is asked for a connection");
    turn(f, 6);
    put_be32(f + 42, get_be32(f + 38) + 1);
    f[47] = 0x12;
    is(hear(&p, f, n, reply, &r) == NETPROBE_BACK && r == 54 && reply[47] == 0x04, "opened, and ended at once");
    f[47] = 0x14;
    is(hear(&p, f, n, reply, &r) == NETPROBE_BACK && r == 0, "a refusal is an answer");
    put_be32(f + 42, 7);
    is(hear(&p, f, n, reply, &r) == NETPROBE_NOTHING, "an answer to something else is not");
}

static void lease(void)
{
    struct netprobe p = fresh(NETPROBE_LEASE);
    uint8_t f[NETPROBE_FRAME_MAX], reply[NETPROBE_FRAME_MAX];
    unsigned n = netprobe_ask(&p, f), r;

    is(n == 14 + 20 + 8 + 244 && f[0] == 0xff && get_be16(f + 36) == 67 && f[284] == 1 && f[285] == 255,
       "an address is asked for");
    turn(f, 17);
    f[42] = 2;
    is(netprobe_heard(&p, f, n, reply, &r) == NETPROBE_BACK, "an offer is an answer");
    p.id++;
    is(hear(&p, f, n, reply, &r) == NETPROBE_NOTHING, "an offer to an earlier one is not");
}

int main(void)
{
    struct netprobe none = fresh(NETPROBE_NONE);
    uint8_t f[NETPROBE_FRAME_MAX];

    name();
    host();
    lease();
    is(netprobe_ask(&none, f) == 0, "nothing to ask");
    printf("%s: %d checks on the probe of an adapter not in use\n", failed ? "FAIL" : "PASS", checks);
    return failed != 0;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_NETPROBE_H
#define KOSMOS_SERVERS_NETPROBE_H

/*
 * Whether an adapter that is not in use reaches the internet again
 * (`docs/netadapters.html`, decision 3).
 *
 * The network stack left it because what programs asked for outside got no
 * answer. It asks one of those same things again from time to time, with the
 * address the adapter had, and goes back to it once that is answered. Nobody
 * is contacted that a program had not asked for.
 *
 * No system calls, so `tools/test_netprobe.c` tests it on this Mac.
 */

#include <stdbool.h>
#include <stdint.h>

#define NETPROBE_FRAME_MAX  400u

enum netprobe_kind {
    NETPROBE_NONE,
    NETPROBE_NAME,          /* a name the DNS server gave no address for */
    NETPROBE_HOST,          /* a computer outside that did not answer */
    NETPROBE_LEASE,         /* DHCP gave no address */
};

struct netprobe {
    enum netprobe_kind kind;
    uint8_t  mac[6];                /* the adapter's */
    uint8_t  router_mac[6];
    bool     router_known;
    uint8_t  address[4], router[4], dns[4];     /* its last lease */
    uint8_t  host[4];               /* NETPROBE_HOST */
    uint16_t port;
    char     name[128];             /* NETPROBE_NAME */
    unsigned name_length;
    uint16_t id;                    /* the last question's, never 0 once asked */
};

enum netprobe_said {
    NETPROBE_NOTHING,
    NETPROBE_REPLY,                 /* a frame to send back is in `reply` */
    NETPROBE_BACK,                  /* the internet answers */
};

/* The next question as a whole frame in `frame`, of `NETPROBE_FRAME_MAX`
 * bytes: its length, or 0 when there is nothing to ask. Asks for the router
 * first when its hardware address is not known. */
unsigned netprobe_ask(struct netprobe *p, uint8_t *frame);

/* Reads one frame that arrived on the adapter. */
enum netprobe_said netprobe_heard(struct netprobe *p, const uint8_t *frame, unsigned length,
                                  uint8_t *reply, unsigned *reply_length);

#endif

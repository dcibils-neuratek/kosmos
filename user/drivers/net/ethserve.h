/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_ETHSERVE_H
#define KOSMOS_DRIVERS_NET_ETHSERVE_H

/*
 * The network stack's side of an Ethernet driver: answering what the stack
 * asks (`ethproto.h`), and moving frames through the ring it hands over
 * (`ethring.h`). A driver supplies its card's address and a way to send.
 */

#include <stdbool.h>
#include <stdint.h>

#include "ethring.h"
#include "init/say.h"

struct ethserve {
    const char      *name;          /* what its lines in the log start with */
    long             console;
    long             endpoint;      /* where the stack asks */
    bool             present;       /* whether there is a card to give it */
    uint8_t          mac[6];
    bool           (*send)(const uint8_t *frame, unsigned length);

    struct eth_ring *ring;          /* the stack's, once it has attached */
    long             ring_cap;
    uint32_t         attacher;      /* the stack's process */

    bool             link_said, up, full_duplex;
    unsigned         mbps;
    unsigned long    received, dropped;
};

void ethserve_init(struct ethserve *e, const char *name, long console, long endpoint);

/* Answers every request that is waiting, without waiting for one. */
void ethserve_answer(struct ethserve *e, struct say_line *line);

/* Puts a frame that arrived into the stack's ring, or counts it dropped. */
void ethserve_arrived(struct ethserve *e, const uint8_t *frame, unsigned length);

/* Tells the stack how the link is, and the log when it changed. */
void ethserve_link(struct ethserve *e, struct say_line *line,
                   bool up, unsigned mbps, bool full_duplex);

#endif /* KOSMOS_DRIVERS_NET_ETHSERVE_H */

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/* The network stack's side of an Ethernet driver (`ethserve.h`). */

#include <string.h>

#include "kosmos.h"
#include "ended.h"
#include "ethproto.h"
#include "ethserve.h"

#define RING_PAGES ((ETH_RING_REGION + 4095u) / 4096u)

void ethserve_init(struct ethserve *e, const char *name, long console, long endpoint)
{
    memset(e, 0, sizeof(*e));
    e->name = name;
    e->console = console;
    e->endpoint = endpoint;
    e->ring_cap = -1;
}

static void link_into_ring(struct ethserve *e)
{
    if (e->ring == NULL) {
        return;
    }

    e->ring->link = !e->link_said ? ETH_LINK_UNSAID : e->up ? ETH_LINK_UP : ETH_LINK_DOWN;
    e->ring->link_mbps = e->up ? e->mbps : 0u;
    e->ring->link_duplex = !e->up ? ETH_DUPLEX_UNSAID
                         : e->full_duplex ? ETH_DUPLEX_FULL : ETH_DUPLEX_HALF;
}

/* Takes the stack's ring. One stack at a time, but the ring of one whose
 * process has ended is let go for the one started in its place. */
static uint32_t attach(struct ethserve *e, long cap, struct say_line *line)
{
    struct sender_info who;
    long at;

    if (e->ring != NULL) {
        if (!kosmos_process_ended(e->attacher)) {
            return ETH_ERR_TAKEN;
        }

        if (kosmos_share_unmap((unsigned long)(uintptr_t)e->ring, RING_PAGES) == 0) {
            (void)kosmos_cap_drop(e->ring_cap);
        }

        e->ring = NULL;
        e->ring_cap = -1;
        say_begin(line);
        say_text(line, e->name);
        say_text(line, ": the stack that had it has ended; the new one takes it");
        say_send(e->console, line);
    }

    at = cap < 0 ? -1 : kosmos_mem_map(cap);

    if (at < 0 || !eth_ring_valid((struct eth_ring *)(uintptr_t)at)) {
        return ETH_ERR_NO_RING;
    }

    e->ring = (struct eth_ring *)(uintptr_t)at;
    e->ring_cap = cap;
    e->attacher = kosmos_sender(&who) == 0 ? who.id : 0;
    link_into_ring(e);
    say_begin(line);
    say_text(line, e->name);
    say_text(line, ": the network stack has it; frames go through a ring of ");
    say_dec(line, ETH_RING_SLOTS);
    say_text(line, " each way");
    say_send(e->console, line);
    return ETH_OK;
}

/* Sends every frame the stack has put in the ring. */
static void drain(struct ethserve *e)
{
    uint32_t read = e->ring->out_read;
    uint32_t write = eth_ring_acquire(&e->ring->out_write);

    while (eth_ring_ready(write, read) > 0) {
        uint32_t length = e->ring->out_length[read % ETH_RING_SLOTS];

        if (length >= 14u && length <= ETH_RING_SLOT) {
            (void)e->send(eth_ring_out(e->ring, read), length);
        }

        read++;
        eth_ring_publish(&e->ring->out_read, read);
    }
}

static uint32_t perform(struct ethserve *e, const struct message *msg, long cap,
                        struct say_line *line)
{
    struct eth_request req;

    if (msg->length < sizeof(req)) {
        return ETH_ERR_BAD_OP;
    }

    memcpy(&req, msg->data, sizeof(req));

    if (!e->present) {
        return ETH_ERR_NO_ADAPTER;
    }

    switch (req.op) {
    case ETH_OP_ATTACH:
        return attach(e, cap, line);
    case ETH_OP_SEND:
        if (e->ring == NULL) {
            return ETH_ERR_NO_RING;
        }

        drain(e);
        return ETH_OK;
    default:
        return ETH_ERR_BAD_OP;
    }
}

void ethserve_answer(struct ethserve *e, struct say_line *line)
{
    struct message msg, out;
    struct eth_reply rep;
    uint64_t sender = 0;

    while (e->endpoint >= 0 && kosmos_receive(e->endpoint, &msg, &sender, 1, 0) == 0) {
        long cap = msg.cap_plus_one > 0 ? (long)msg.cap_plus_one - 1 : -1;

        memset(&rep, 0, sizeof(rep));
        rep.error = perform(e, &msg, cap, line);

        if (rep.error == ETH_OK) {
            rep.present = 1;
            rep.mtu = 1514;
            memcpy(rep.mac, e->mac, sizeof(rep.mac));
        }

        /* The stack asks every second for a wire it does not hold, and each
         * time brings a ring. */
        if (cap >= 0 && cap != e->ring_cap) {
            (void)kosmos_cap_drop(cap);
        }

        memset(&out, 0, sizeof(out));
        out.tag = msg.tag;
        out.length = sizeof(rep);
        memcpy(out.data, &rep, sizeof(rep));
        (void)kosmos_reply(sender, &out);
    }
}

void ethserve_arrived(struct ethserve *e, const uint8_t *frame, unsigned length)
{
    uint32_t write;

    if (e->ring == NULL || length > ETH_RING_SLOT) {
        e->dropped++;
        return;
    }

    write = e->ring->in_write;

    if (eth_ring_space(write, eth_ring_acquire(&e->ring->in_read)) == 0) {
        e->dropped++;
        return;
    }

    memcpy(eth_ring_in(e->ring, write), frame, length);
    e->ring->in_length[write % ETH_RING_SLOTS] = length;
    eth_ring_publish(&e->ring->in_write, write + 1u);
    e->received++;
}

void ethserve_link(struct ethserve *e, struct say_line *line,
                   bool up, unsigned mbps, bool full_duplex)
{
    if (e->link_said && up == e->up && mbps == e->mbps && full_duplex == e->full_duplex) {
        return;
    }

    e->link_said = true;
    e->up = up;
    e->mbps = mbps;
    e->full_duplex = full_duplex;
    link_into_ring(e);

    say_begin(line);
    say_text(line, e->name);

    if (!up) {
        say_text(line, ": its link is down");
    } else {
        say_text(line, ": its link is up at ");
        say_dec(line, mbps);
        say_text(line, full_duplex ? " Mb/s, full duplex" : " Mb/s, half duplex");
    }

    say_send(e->console, line);
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * What may reach this machine from outside (`docs/firewall.md`). Decisions
 * only: no packets and no clock of its own, so the Mac can test them.
 */
#ifndef KOSMOS_FWRULES_H
#define KOSMOS_FWRULES_H

#include <stdbool.h>
#include <stdint.h>

/*
 * True when `from` is another machine on the network whose address and mask
 * these are. False for this machine's own address, for the network's first
 * and last addresses, and for a mask of no bits, which would let in everyone.
 */
bool fw_local(const uint8_t from[4], const uint8_t address[4], const uint8_t mask[4]);

/*
 * The machines a program has sent datagrams to, so that their answers are let
 * in from anywhere. A full set forgets the one used longest ago.
 */
#define FW_FLOW_SETS 1024u
#define FW_FLOW_WAYS 4u

struct fw_flow {
    uint64_t at;                /* when a datagram last went, or 0 */
    uint8_t  to[4];
    uint16_t to_port;
    uint16_t port;              /* this machine's */
};

struct fw_flows {
    struct fw_flow set[FW_FLOW_SETS][FW_FLOW_WAYS];
};

/* A datagram went from `port` to `to` at `now`, which is not 0. */
void fw_sent(struct fw_flows *f, uint16_t port, const uint8_t to[4], uint16_t to_port,
             uint64_t now);

/* True when one went there no longer than `within` ago. */
bool fw_expected(const struct fw_flows *f, uint16_t port, const uint8_t from[4],
                 uint16_t from_port, uint64_t now, uint64_t within);

/* Forgets what was sent from `port`, when the program that had it is gone. */
void fw_forget(struct fw_flows *f, uint16_t port);

/*
 * Whether one more connection may start while `all` others are unfinished,
 * `same` of them from its address, and `most` may be. FW_REPLACE means only
 * in place of the oldest.
 */
#define FW_SAME_MAX 32u

enum fw_room { FW_REFUSE, FW_ROOM, FW_REPLACE };

enum fw_room fw_half_open(unsigned all, unsigned same, unsigned most);

#endif

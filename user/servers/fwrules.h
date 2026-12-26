/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * What may reach this machine from outside (`docs/firewall.md`). Decisions
 * only: no packets and no clock of its own, so the Mac can test them.
 */
#ifndef KOSMOS_FWRULES_H
#define KOSMOS_FWRULES_H

#include <stdbool.h>
#include <stdint.h>

#include "fwproto.h"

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

/* The rules, read from a region. The arrays point into it. */
struct fw_table {
    uint32_t flags;
    uint32_t homes, programs, blocked;
    const struct fw_network *home;
    const struct fw_program *program;
    const struct net_addr   *chosen;
    const struct net_addr   *block;
};

/* Opens the `bytes` of rules at `at`. False when they do not hold together. */
bool fw_open(struct fw_table *t, const void *at, uint64_t bytes);

/* How many bytes rules with these counts take. */
uint64_t fw_rules_bytes(uint32_t homes, uint32_t programs, uint32_t chosen, uint32_t blocked);

bool fw_same_network(const struct fw_network *a, const struct fw_network *b);

/* True when `n` is one of the Home networks. */
bool fw_home(const struct fw_table *t, const struct fw_network *n);

/*
 * Whether `from` may reach `program`: FW_YES, or why not. `home` says the
 * network it comes through is a Home one, and `near` that it is on it. A
 * program with no rule is for the local network. `t` is NULL before the
 * first rules, when nobody may.
 */
uint32_t fw_reach(const struct fw_table *t, const char *program, const uint8_t from[4],
                  bool home, bool near);

/* The same, for a ping. */
uint32_t fw_ping(const struct fw_table *t, const uint8_t from[4], bool home, bool near);

/*
 * Who was stopped: a row for each address, reason and program, so that a
 * flood raises a count. A full table gives the row used longest ago.
 */
#define FW_STOPS      256u
#define FW_STOP_PORTS  64u

struct fw_stop_row {
    struct fw_stop s;           /* `ago_s` is filled in when it is read */
    uint64_t at;                /* the last time, or 0 for a free row */
    uint32_t told;              /* of `s.count`, those `firewalld` has heard of */
    uint16_t tried[FW_STOP_PORTS];
};

struct fw_stops {
    struct fw_stop_row row[FW_STOPS];
    uint32_t next;
};

void fw_stopped(struct fw_stops *t, const uint8_t from[4], uint32_t why, const char *program,
                uint16_t port, uint64_t now);

#endif

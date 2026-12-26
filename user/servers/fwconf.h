/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The firewall's settings as text a person can read, and as the rules the
 * network stack takes (`docs/firewall.md`). No I/O, so the Mac can test it.
 */
#ifndef KOSMOS_FWCONF_H
#define KOSMOS_FWCONF_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "fwproto.h"

struct fwconf_program {
    char file[FW_PROGRAM_MAX];
    uint32_t reach;
    uint32_t count;
    struct net_addr *chosen;
};

/* A network this machine has been on, and what a person said it is. */
struct fwconf_network {
    struct fw_network n;
    bool home;                  /* or Public */
};

struct fwconf {
    uint32_t flags;
    struct fwconf_network *network;
    uint32_t networks;
    struct fwconf_program *program;
    uint32_t programs;
    struct net_addr *block;     /* the addresses that stay blocked */
    uint32_t blocks;
};

/* No rules: on, ping answered, sign-ins guarded. */
void fwconf_init(struct fwconf *c);
void fwconf_free(struct fwconf *c);

/*
 * Reads the text of the settings into `c`. Returns 0, or the number of the
 * first line it does not understand, or -1 without memory.
 */
int fwconf_read(struct fwconf *c, const char *text, size_t length);

/* The settings as text, which the caller frees. NULL without memory. */
char *fwconf_text(const struct fwconf *c, size_t *length);

/* The network as it is kept, or NULL for a new one. */
const struct fwconf_network *fwconf_known(const struct fwconf *c, const struct fw_network *n);

/* A network marked Home or Public, and an address blocked or not. False
 * without memory. */
bool fwconf_network(struct fwconf *c, const struct fw_network *n, bool home);
bool fwconf_block(struct fwconf *c, struct net_addr a, bool blocked);

/* A program's rule, in place of the one it had. False for one that cannot be. */
bool fwconf_program(struct fwconf *c, const char *file, uint32_t reach,
                    const struct net_addr *chosen, uint32_t count);

/* The program's rule, or NULL. */
const struct fwconf_program *fwconf_rule(const struct fwconf *c, const char *file);

/*
 * The rules for the stack, with `more` addresses blocked for a while, written
 * at `into`. Returns how many bytes they take, and writes nothing when that
 * is more than `room`.
 */
uint64_t fwconf_rules(const struct fwconf *c, const struct net_addr *more, uint32_t extra,
                      void *into, uint64_t room);

/* An address written out, `1.2.3.4`, whole. False when it is not one. */
bool fwconf_address(const char *text, size_t length, struct net_addr *out);

#endif

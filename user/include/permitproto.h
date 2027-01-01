/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_PERMITPROTO_H
#define KOSMOS_PERMITPROTO_H

#include <stdint.h>

/*
 * What `permitd` answers: what a person allowed each application on the disk
 * (`docs/security.md` D7). `data` holds strings, each with its zero byte.
 *
 * Anybody who starts programs may ask `PERMIT_OP_CHECK`. The rest comes
 * through a second door, which the desktop, Packages and the IDE hold. Init
 * tells the two apart by the badge on each.
 */
#define PERMIT_DOOR_ASK    1u
#define PERMIT_DOOR_MANAGE 2u

/* `data`: what the application asks for. Answered with a letter each: `y`,
 * `n`, or `?` for what nobody was asked. */
#define PERMIT_OP_CHECK    1u
#define PERMIT_OP_ANSWER   2u   /* `data`: one thing; `yes` is the answer */
#define PERMIT_OP_KEEP     3u   /* its files as they are now, its answers kept */
#define PERMIT_OP_INSTALL  4u   /* `path`: a folder Packages filled */
#define PERMIT_OP_FORGET   5u
/* A page of applications from `from`, or of one's answers when `path` names
 * it: each string starts with `P` for Packages or `H` for a person, or with
 * `y` or `n`. */
#define PERMIT_OP_LIST     6u
/* A page of what happened, the newest first: each string is the second since
 * 1970, a letter (`permits.h`), the application, a tab and what was asked. */
#define PERMIT_OP_EVENTS   7u
#define PERMIT_OP_CLEAR    8u   /* what happened, forgotten; `path` is any */

#define PERMIT_OK          0u
#define PERMIT_ERR_BAD_OP  1u
#define PERMIT_ERR_PATH    2u   /* not an application's file */
#define PERMIT_ERR_CHANGED 3u   /* its files changed since; KEEP comes first */
#define PERMIT_ERR_READ    4u   /* a file of it could not be read */
#define PERMIT_ERR_MEMORY  5u
#define PERMIT_ERR_SAVE    6u   /* it holds until the computer turns off */
#define PERMIT_ERR_NONE    7u   /* no record of it */

#define PERMIT_UNKNOWN     0u   /* nobody was asked about it yet */
#define PERMIT_SAME        1u
#define PERMIT_CHANGED     2u

#define PERMIT_PATH_MAX    512u
#define PERMIT_DATA_MAX    1280u

struct permit_request {
    uint32_t op;
    uint32_t yes;
    uint32_t from;
    uint32_t bytes;             /* of `data` */
    char     path[PERMIT_PATH_MAX];
    char     data[PERMIT_DATA_MAX];
};

struct permit_reply {
    uint32_t error;
    uint32_t state;
    uint32_t packaged;
    uint32_t next;              /* where the next page starts, or 0 */
    uint32_t bytes;
    uint32_t reserved;
    char     data[PERMIT_DATA_MAX];
};

_Static_assert(sizeof(struct permit_request) == 1808, "the size the namespace packs");
_Static_assert(sizeof(struct permit_reply) == 1304, "the size the namespace unpacks");

#endif

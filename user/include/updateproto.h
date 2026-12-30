/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_UPDATEPROTO_H
#define KOSMOS_UPDATEPROTO_H

#include <stdint.h>

/*
 * What `/Devices/update` answers: a new Kosmos put on the stick this one
 * started from (`docs/selfupdate.md`, `user/servers/updated.c`).
 *
 * `UPDATE_OP_INSTALL` comes with the new Kosmos in a region and its signed
 * statement in the message. It is answered at once, and the work goes on
 * behind it: `UPDATE_OP_STATE` says how far it is and how it ended.
 */
#define UPDATE_OP_STATE     1u
#define UPDATE_OP_INSTALL   2u
#define UPDATE_OP_BACK      3u  /* the Kosmos in the other place starts next */
#define UPDATE_OP_UP        4u  /* `system started`'s alone: the desktop is up */
#define UPDATE_OP_LOOK      5u  /* find the stick; `good` says whether there is one */

#define UPDATE_OK           0u
#define UPDATE_ERR_BAD_OP   1u
#define UPDATE_ERR_BUSY     2u  /* it is at work already */
#define UPDATE_ERR_NOWHERE  3u  /* no stick here has the two places */
#define UPDATE_ERR_MEMORY   4u
#define UPDATE_ERR_SIGNED   5u  /* the statement is not signed with the key */
#define UPDATE_ERR_STATED   6u  /* signed, and not a statement this reads */
#define UPDATE_ERR_ARCH     7u  /* for another kind of processor */
#define UPDATE_ERR_OLDER    8u  /* older than the one running */
#define UPDATE_ERR_BYTES    9u  /* the bytes are not the ones it names */
#define UPDATE_ERR_ROOM     10u /* larger than a place on the stick */
#define UPDATE_ERR_READ     11u
#define UPDATE_ERR_WRITE    12u
#define UPDATE_ERR_DIFFERS  13u /* what was read back is not what was written */
#define UPDATE_ERR_EMPTY    14u /* no whole Kosmos in the other place */
#define UPDATE_ERR_CALLER   15u /* not for this caller */

#define UPDATE_IDLE         0u
#define UPDATE_CHECKING     1u  /* the signature and the sums */
#define UPDATE_WRITING      2u  /* `done` of `total` blocks */
#define UPDATE_READY        3u  /* the next start is the new one */
#define UPDATE_FAILED       4u  /* `error` says why */

#define UPDATE_STATEMENT    512u

struct update_request {
    uint32_t op;
    uint32_t statement_bytes;
    uint64_t bytes;                     /* the Kosmos's, in the region */
    uint8_t  signature[64];
    char     statement[UPDATE_STATEMENT];
};

struct update_reply {
    uint32_t error;             /* for a state, how the last work ended */
    uint32_t phase;
    uint64_t done, total;       /* blocks, while writing */
    uint32_t place;             /* the one this Kosmos started from; 0: neither */
    uint32_t good;              /* the one that starts next; 0: no stick with places */
    uint32_t trying;            /* the place of a new one, or 0 */
    uint32_t back;              /* 1: a new one was started and did not get there */
};

_Static_assert(sizeof(struct update_request) == 592, "selfupdate.lua packs a request");
_Static_assert(sizeof(struct update_reply) == 40, "selfupdate.lua unpacks a reply");

#endif

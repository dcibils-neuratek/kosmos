/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `/Services`: init's door, which every server and driver it started is
 * listed, stopped, started and restarted through (`docs/restart.md`, step
 * 3). Asked by `service` at the prompt and, later, the Services
 * application; handed only to what holds process control.
 *
 * init is Lua, and packs these with `string.pack`; this header is the
 * agreement both sides read, and `user/lib/service.lua` checks its sizes.
 *
 * A request names a server by its process name - `binfs`, `net` - as `ps`
 * and `kill` do, or for LIST by its place in the list. The reply to LIST is
 * one row, or SERVICE_ERR_END past the last: a list longer than a message
 * holds is asked a row at a time.
 */
#ifndef KOSMOS_SERVICEPROTO_H
#define KOSMOS_SERVICEPROTO_H

#include <stdint.h>

#define SERVICE_OP_LIST     1u      /* row `index`, from 0 */
#define SERVICE_OP_STOP     2u      /* ended, and not started again */
#define SERVICE_OP_START    3u      /* one that is not running */
#define SERVICE_OP_RESTART  4u      /* ended and started again */

#define SERVICE_OK          0u
#define SERVICE_ERR_END     1u      /* no row at that index */
#define SERVICE_ERR_NAME    2u      /* no server of that name */
#define SERVICE_ERR_RUNNING 3u      /* START of one already running */
#define SERVICE_ERR_STOPPED 4u      /* STOP of one not running */
#define SERVICE_ERR_SPAWN   5u      /* the kernel would not start it */
#define SERVICE_ERR_SHAPE   6u      /* not a request of this shape */

#define SERVICE_NAME  24u
#define SERVICE_WHAT  48u

struct service_request {            /* 32 bytes */
    uint32_t op;
    uint32_t index;
    char     name[SERVICE_NAME];    /* NUL-padded */
};

#define SERVICE_RUNNING  1u         /* a process of it is alive */
#define SERVICE_BACK     2u         /* started again when it dies */
#define SERVICE_STOPPED  4u         /* stopped on purpose */
#define SERVICE_GAVE_UP  8u         /* died too often in a minute */
#define SERVICE_LEFT_OUT 16u        /* not started, since the last start did not finish */

struct service_reply {              /* 104 bytes */
    uint32_t status;
    uint32_t flags;                 /* SERVICE_RUNNING and the rest */
    uint32_t process;               /* its id while running, else 0 */
    uint32_t deaths;                /* in all, since boot */
    uint32_t deaths_minute;         /* within the last sixty seconds */
    uint32_t up_seconds;            /* since it was last started */
    uint32_t count;                 /* how many rows the list has */
    uint32_t left_off;              /* times one failed and was not started again */
    char     name[SERVICE_NAME];    /* its process name: `binfs` */
    char     what[SERVICE_WHAT];    /* said in the log: `the program store` */
};

_Static_assert(sizeof(struct service_request) == 32, "a service request is 32 bytes");
_Static_assert(sizeof(struct service_reply) == 104, "a service reply is 104 bytes");

#endif

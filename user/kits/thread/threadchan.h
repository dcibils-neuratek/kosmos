/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **A channel between two threads of one process** (`docs/nowait.md` N2,
 * `docs/threads.md` step 8): one way, one thread putting and one taking.
 *
 * The thread kit gives a worker two of these, one each way. What crosses is
 * a Lua value, serialised by the runtime's own serialiser
 * (`lua/kosmos/serialize.c`) into a block of this process's heap, and what
 * the ring holds is where that block is and how long - so a table crosses
 * as a copy, made once, and no table is ever shared between two states.
 *
 * **Single producer, single consumer, with indices** (`CLAUDE.md`, *Control
 * by message, data by shared memory*): `head` is written only by the
 * thread that puts and `tail` only by the thread that takes; each reads the
 * other's with acquire and publishes its own with release, and nobody takes
 * a lock. Both threads are in one address space, so the "region" is the
 * heap: there is no capability to hand over, and `malloc` is under a lock
 * (`threads.md` step 7), so a block made on one thread is freed on the
 * other.
 *
 * **Two bells** for waiting, which are the only words both sides write, by
 * atomic increment: `bell` rings when something was put or the channel
 * closed, and a taker that found it empty sleeps on it; `room` rings when
 * something was taken or the channel closed, and a putter that found it full
 * sleeps on it. A bell rather than the index itself, because closing has to
 * wake a sleeper without moving an index that belongs to the other side.
 * The sleeping is the caller's (`thread_kosmos.c`, on the futex); this file
 * has no system calls in it, so the host test (`tools/test_threadchan.c`)
 * runs it as it is.
 */

#ifndef KOSMOS_THREADCHAN_H
#define KOSMOS_THREADCHAN_H

#include <stddef.h>
#include <stdint.h>

struct lua_State;

#define TCHAN_OK        0
#define TCHAN_FULL     (-1)     /* put: no slot free; try when `room` rings */
#define TCHAN_EMPTY    (-2)     /* take: nothing yet; try when `bell` rings */
#define TCHAN_CLOSED   (-3)     /* put: closed; take: closed and drained */
#define TCHAN_NOMEM    (-4)
#define TCHAN_TOOBIG   (-5)     /* a value past TCHAN_MOST */
#define TCHAN_VALUE    (-6)     /* a value the serialiser refused */

/*
 * The largest value that crosses: 64 MB serialised. A listing of a thousand
 * names is about 100 KB (`nowait.md`, *The busiest path*); this is a bound
 * on a mistake rather than a size anybody is expected to send.
 */
#define TCHAN_MOST     (64u * 1024u * 1024u)

struct tchan_item {
    unsigned char *bytes;       /* malloc'd; the taker owns it once taken */
    size_t         len;
};

struct tchan {
    volatile uint32_t  head;    /* items put - the putter's alone */
    volatile uint32_t  tail;    /* items taken - the taker's alone */
    volatile uint32_t  closed;  /* either side, once, never undone */
    volatile uint32_t  bell;    /* rung on a put and on close */
    volatile uint32_t  room;    /* rung on a take and on close */
    uint32_t           mask;    /* slots - 1; slots a power of two */
    struct tchan_item *item;
};

/* `slots` rounded up to a power of two, at least 2. TCHAN_OK or NOMEM. */
int  tchan_init(struct tchan *c, uint32_t slots);

/* Every block still in it freed, and the slots. */
void tchan_free(struct tchan *c);

/*
 * A block put: on TCHAN_OK the channel owns `bytes`; on anything else the
 * caller still does. Never waits.
 */
int  tchan_put(struct tchan *c, unsigned char *bytes, size_t len);

/*
 * The oldest block taken, and the caller owns it (`free`). After close,
 * what was put before it is still taken, in order, and only then
 * TCHAN_CLOSED. Never waits.
 */
int  tchan_take(struct tchan *c, unsigned char **bytes, size_t *len);

/* Closed, and both bells rung. A second close changes nothing. */
void tchan_close(struct tchan *c);

/* How many are in it now, as either side sees it. */
uint32_t tchan_count(const struct tchan *c);

/*
 * The value at `index` serialised into a new block (`*bytes`, malloc'd,
 * the caller's), growing the buffer until it fits or TCHAN_MOST says no.
 * TCHAN_OK, TCHAN_VALUE (a function, a userdata, a table too deep - the
 * serialiser's sentence is `serialize_error(*why_rc)`), TCHAN_TOOBIG or
 * TCHAN_NOMEM.
 */
int  tval_pack(struct lua_State *L, int index, unsigned char **bytes, size_t *len,
               int *why_rc);

/* The value in a block, pushed. TCHAN_OK or TCHAN_VALUE (nothing pushed). */
int  tval_unpack(struct lua_State *L, const unsigned char *bytes, size_t len);

/* Both together: the value at `index` packed and put. */
int  tchan_send(struct tchan *c, struct lua_State *L, int index, int *why_rc);

/* A value taken and pushed; the block freed. TCHAN_OK pushes one value. */
int  tchan_receive(struct tchan *c, struct lua_State *L);

/* A sentence for a TCHAN_ code. */
const char *tchan_error(int rc);

#endif /* KOSMOS_THREADCHAN_H */

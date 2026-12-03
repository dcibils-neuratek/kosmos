/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A channel between two threads of one process (`threadchan.h`): the ring,
 * and a Lua value in and out of a block of the heap. No system calls, so
 * the host test runs this file as the guest does.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"

#include "serialize.h"
#include "threadchan.h"

int tchan_init(struct tchan *c, uint32_t slots)
{
    uint32_t n = 2;

    while (n < slots && n < (1u << 20)) {
        n <<= 1;
    }

    memset(c, 0, sizeof(*c));
    c->item = calloc(n, sizeof(*c->item));

    if (c->item == NULL) {
        return TCHAN_NOMEM;
    }

    c->mask = n - 1;
    return TCHAN_OK;
}

void tchan_free(struct tchan *c)
{
    unsigned char *bytes;
    size_t len;

    if (c->item == NULL) {
        return;
    }

    /* What nobody took, given back. Closed first so `take` drains rather
     * than answering empty; both threads are done with it by now. */
    c->closed = 1;

    while (tchan_take(c, &bytes, &len) == TCHAN_OK) {
        free(bytes);
    }

    free(c->item);
    c->item = NULL;
}

uint32_t tchan_count(const struct tchan *c)
{
    uint32_t head = __atomic_load_n(&c->head, __ATOMIC_ACQUIRE);
    uint32_t tail = __atomic_load_n(&c->tail, __ATOMIC_ACQUIRE);

    return head - tail;
}

int tchan_put(struct tchan *c, unsigned char *bytes, size_t len)
{
    /* The putter's own index, read plainly: nobody else writes it. */
    uint32_t head = c->head;
    /* Acquire: a slot the taker has let go of is one it has finished
     * reading, and its reads happen before this thread writes there. */
    uint32_t tail = __atomic_load_n(&c->tail, __ATOMIC_ACQUIRE);

    if (__atomic_load_n(&c->closed, __ATOMIC_ACQUIRE)) {
        return TCHAN_CLOSED;
    }

    if (head - tail > c->mask) {
        return TCHAN_FULL;
    }

    c->item[head & c->mask].bytes = bytes;
    c->item[head & c->mask].len = len;

    /* Release: the slot is written before the taker can see it counted. */
    __atomic_store_n(&c->head, head + 1, __ATOMIC_RELEASE);
    __atomic_add_fetch(&c->bell, 1, __ATOMIC_RELEASE);
    return TCHAN_OK;
}

int tchan_take(struct tchan *c, unsigned char **bytes, size_t *len)
{
    uint32_t tail = c->tail;
    /* Acquire, pairing with `tchan_put`'s release of `head`. */
    uint32_t head = __atomic_load_n(&c->head, __ATOMIC_ACQUIRE);

    if (head == tail) {
        /*
         * Empty - and closed only once empty, so what was put before the
         * close is still delivered. `head` is read again after `closed`:
         * a put that landed between the two reads is taken next time
         * rather than lost behind a "closed".
         */
        if (__atomic_load_n(&c->closed, __ATOMIC_ACQUIRE)
            && __atomic_load_n(&c->head, __ATOMIC_ACQUIRE) == tail) {
            return TCHAN_CLOSED;
        }

        return TCHAN_EMPTY;
    }

    *bytes = c->item[tail & c->mask].bytes;
    *len = c->item[tail & c->mask].len;
    c->item[tail & c->mask].bytes = NULL;

    __atomic_store_n(&c->tail, tail + 1, __ATOMIC_RELEASE);
    __atomic_add_fetch(&c->room, 1, __ATOMIC_RELEASE);
    return TCHAN_OK;
}

void tchan_close(struct tchan *c)
{
    __atomic_store_n(&c->closed, 1, __ATOMIC_RELEASE);
    __atomic_add_fetch(&c->bell, 1, __ATOMIC_RELEASE);
    __atomic_add_fetch(&c->room, 1, __ATOMIC_RELEASE);
}

int tval_pack(lua_State *L, int index, unsigned char **bytes, size_t *len, int *why_rc)
{
    size_t cap = 4096;
    int abs = lua_absindex(L, index);

    *bytes = NULL;
    *len = 0;
    *why_rc = SERIALIZE_OK;

    for (;;) {
        unsigned char *buf = malloc(cap);
        size_t used = 0;
        int rc;

        if (buf == NULL) {
            return TCHAN_NOMEM;
        }

        rc = serialize_pack_into(L, abs, buf, cap, &used);

        if (rc == SERIALIZE_OK) {
            /* Kept at its size: a 4 KB buffer for a 40-byte reply would be
             * a hundred times the memory in a full ring. */
            unsigned char *fit = (used > 0 && used < cap / 2) ? realloc(buf, used) : buf;

            *bytes = (fit != NULL) ? fit : buf;
            *len = used;
            return TCHAN_OK;
        }

        free(buf);

        if (rc != SERIALIZE_ERR_TOO_BIG) {
            *why_rc = rc;
            return TCHAN_VALUE;
        }

        /*
         * Too big for this buffer, or a string past four gigabytes, which
         * the serialiser says the same way: twice the room, until the
         * bound. The value is walked again each time; that is a few
         * walks of a value nobody sends often, against measuring it first,
         * which is a second walk always.
         */
        if (cap >= TCHAN_MOST) {
            return TCHAN_TOOBIG;
        }

        cap *= 2;
    }
}

int tval_unpack(lua_State *L, const unsigned char *bytes, size_t len)
{
    return serialize_unpack_from(L, bytes, len) == SERIALIZE_OK ? TCHAN_OK : TCHAN_VALUE;
}

int tchan_send(struct tchan *c, lua_State *L, int index, int *why_rc)
{
    unsigned char *bytes;
    size_t len;
    int rc;

    /* Refused before the work of packing, when it could not go anyway. */
    if (__atomic_load_n(&c->closed, __ATOMIC_ACQUIRE)) {
        *why_rc = SERIALIZE_OK;
        return TCHAN_CLOSED;
    }

    rc = tval_pack(L, index, &bytes, &len, why_rc);

    if (rc != TCHAN_OK) {
        return rc;
    }

    rc = tchan_put(c, bytes, len);

    if (rc != TCHAN_OK) {
        free(bytes);
    }

    return rc;
}

int tchan_receive(struct tchan *c, lua_State *L)
{
    unsigned char *bytes;
    size_t len;
    int rc = tchan_take(c, &bytes, &len);

    if (rc != TCHAN_OK) {
        return rc;
    }

    rc = tval_unpack(L, bytes, len);
    free(bytes);
    return rc;
}

const char *tchan_error(int rc)
{
    switch (rc) {
    case TCHAN_OK:     return "ok";
    case TCHAN_FULL:   return "full";
    case TCHAN_EMPTY:  return "empty";
    case TCHAN_CLOSED: return "closed";
    case TCHAN_NOMEM:  return "no memory for it";
    case TCHAN_TOOBIG: return "larger than a thread's channel carries";
    case TCHAN_VALUE:  return "a value that cannot cross between threads";
    default:           return "?";
    }
}

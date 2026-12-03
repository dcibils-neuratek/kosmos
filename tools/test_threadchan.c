/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The thread kit's channel, on the host (`user/kits/thread/threadchan.c`,
 * `docs/nowait.md` N2): the ring's order, fullness and wrap; close
 * delivering what came before it; a Lua value crossing from one state to
 * another through the runtime's serialiser, large ones included; values that
 * must not cross refused; and two threads, each with a state of its own,
 * passing a hundred thousand values one way and their answers back.
 *
 * Built by hand or by the Makefile (`docs/nowait.md` has the line):
 *
 *   cc -std=c11 -Wall -Wextra -Werror -O1 -Ilua/upstream -Ilua/kosmos \
 *      -Ikernel -Iarch/aarch64 -Iuser/kits/thread -o test_threadchan \
 *      tools/test_threadchan.c user/kits/thread/threadchan.c \
 *      lua/kosmos/serialize.c <lua/upstream's .c but lua.c, luac.c> -lm -lpthread
 */

#define _POSIX_C_SOURCE 200809L

#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#include "serialize.h"
#include "threadchan.h"

static int checks, failures;

static void check(int ok, const char *what)
{
    checks++;

    if (!ok) {
        failures++;
        printf("FAIL: %s\n", what);
    }
}

static unsigned char *block(int n)
{
    unsigned char *b = malloc(sizeof(int));

    memcpy(b, &n, sizeof(int));
    return b;
}

static int block_value(const unsigned char *b)
{
    int n;

    memcpy(&n, b, sizeof(int));
    return n;
}

static void ring_order_and_fullness(void)
{
    struct tchan c;
    unsigned char *b;
    size_t len;
    int i, rc;

    check(tchan_init(&c, 3) == TCHAN_OK, "a channel is made");
    check(c.mask == 3, "three slots round up to four");

    for (i = 0; i < 4; i++) {
        check(tchan_put(&c, block(i), sizeof(int)) == TCHAN_OK, "a put into room");
    }

    b = block(99);
    check(tchan_put(&c, b, sizeof(int)) == TCHAN_FULL, "the fifth put finds it full");
    free(b);
    check(tchan_count(&c) == 4, "four in it");

    for (i = 0; i < 4; i++) {
        rc = tchan_take(&c, &b, &len);
        check(rc == TCHAN_OK && len == sizeof(int) && block_value(b) == i,
              "taken in the order put");
        if (rc == TCHAN_OK) free(b);
    }

    check(tchan_take(&c, &b, &len) == TCHAN_EMPTY, "then empty");
    check(c.bell == 4 && c.room == 4, "each put and take rang its bell");
    tchan_free(&c);
}

static void ring_wraps(void)
{
    struct tchan c;
    unsigned char *b;
    size_t len;
    int i, ok = 1;

    tchan_init(&c, 8);

    /* Indices near where a 32-bit count wraps, so the sum `head - tail`
     * is what decides fullness and not their order. */
    c.head = c.tail = 0xfffffff0u;

    for (i = 0; i < 1000; i++) {
        if (tchan_put(&c, block(i), sizeof(int)) != TCHAN_OK) ok = 0;
        if (tchan_put(&c, block(i + 1), sizeof(int)) != TCHAN_OK) ok = 0;
        if (tchan_take(&c, &b, &len) != TCHAN_OK || block_value(b) != i) ok = 0; else free(b);
        if (tchan_take(&c, &b, &len) != TCHAN_OK || block_value(b) != i + 1) ok = 0; else free(b);
    }

    check(ok, "two thousand values across the 32-bit wrap, in order");
    check(c.head == c.tail && c.head < 0x1000u, "the indices wrapped");
    tchan_free(&c);
}

static void close_delivers_first(void)
{
    struct tchan c;
    unsigned char *b;
    size_t len;
    int rc;

    tchan_init(&c, 4);
    tchan_put(&c, block(1), sizeof(int));
    tchan_put(&c, block(2), sizeof(int));
    tchan_close(&c);
    tchan_close(&c);

    b = block(3);
    check(tchan_put(&c, b, sizeof(int)) == TCHAN_CLOSED, "a put after close is refused");
    free(b);

    rc = tchan_take(&c, &b, &len);
    check(rc == TCHAN_OK && block_value(b) == 1, "what came before close is still taken");
    if (rc == TCHAN_OK) free(b);
    rc = tchan_take(&c, &b, &len);
    check(rc == TCHAN_OK && block_value(b) == 2, "all of it");
    if (rc == TCHAN_OK) free(b);
    check(tchan_take(&c, &b, &len) == TCHAN_CLOSED, "and only then closed");

    /* What nobody took is freed with the channel (leaks are for the
     * sanitiser to say, if it is on). */
    tchan_free(&c);
    tchan_init(&c, 4);
    tchan_put(&c, block(5), sizeof(int));
    tchan_free(&c);
    check(c.item == NULL, "a channel freed with a value still in it");
}

static lua_State *state(void)
{
    lua_State *L = luaL_newstate();

    luaL_openlibs(L);
    return L;
}

/* `code` run in `L`, its one result left on the stack. */
static void run(lua_State *L, const char *code)
{
    if (luaL_dostring(L, code) != LUA_OK) {
        printf("lua: %s\n", lua_tostring(L, -1));
        exit(2);
    }
}

static void values_cross(void)
{
    lua_State *a = state(), *b = state();
    struct tchan c;
    int why = 0, rc;

    tchan_init(&c, 4);

    run(a, "return { name = 'notes.txt', size = 4096, ratio = 0.5, whole = 2.0,"
           " kind = 'file', ok = true, gone = false, nul = 'a\\0b',"
           " list = { 1, 2, { deep = { er = 'yes' } } } }");
    check(tchan_send(&c, a, -1, &why) == TCHAN_OK, "a table is sent");
    lua_pop(a, 1);

    check(tchan_receive(&c, b) == TCHAN_OK && lua_istable(b, -1), "and arrives as a table");
    lua_setglobal(b, "got");
    run(b, "return got.name == 'notes.txt' and got.size == 4096"
           " and math.type(got.size) == 'integer' and got.ratio == 0.5"
           " and math.type(got.whole) == 'float' and got.ok == true and got.gone == false"
           " and got.nul == 'a\\0b' and #got.nul == 3 and got.list[3].deep.er == 'yes'");
    check(lua_toboolean(b, -1), "every field as it was, integers and floats told apart");
    lua_pop(b, 1);

    /* A listing of a thousand names, about the size `nowait.md` prices:
     * past the first buffer, so the pack grows. */
    run(a, "local t = {} for i = 1, 1000 do t[i] = { name = ('file %04d.txt'):format(i),"
           " kind = 'file', size = i * 7, attrs = { modified = 1700000000 + i } } end"
           " t.last_heard_ms = 12 return t");
    {
        unsigned char *bytes;
        size_t len;

        rc = tval_pack(a, -1, &bytes, &len, &why);
        check(rc == TCHAN_OK && len > 50000, "a thousand entries pack, past the first buffer");
        printf("  a thousand entries: %zu bytes\n", len);
        check(tchan_put(&c, bytes, len) == TCHAN_OK, "and are put");
    }
    lua_pop(a, 1);

    check(tchan_receive(&c, b) == TCHAN_OK, "and taken");
    lua_setglobal(b, "got");
    run(b, "return #got == 1000 and got[1000].name == 'file 1000.txt'"
           " and got[500].attrs.modified == 1700000500 and got.last_heard_ms == 12");
    check(lua_toboolean(b, -1), "the thousandth name and an attribute, as sent");
    lua_pop(b, 1);

    /* A string of four megabytes: grows several times. */
    run(a, "return string.rep('x', 4 * 1024 * 1024)");
    check(tchan_send(&c, a, -1, &why) == TCHAN_OK, "four megabytes are sent");
    lua_pop(a, 1);
    check(tchan_receive(&c, b) == TCHAN_OK && lua_rawlen(b, -1) == 4u * 1024u * 1024u,
          "and arrive whole");
    lua_pop(b, 1);

    run(a, "return { f = print }");
    rc = tchan_send(&c, a, -1, &why);
    check(rc == TCHAN_VALUE && why == SERIALIZE_ERR_TYPE, "a function is refused, by type");
    lua_pop(a, 1);

    run(a, "local t = {} t.me = t return t");
    rc = tchan_send(&c, a, -1, &why);
    check(rc == TCHAN_VALUE && why == SERIALIZE_ERR_DEPTH, "a table holding itself is refused");
    lua_pop(a, 1);

    check(tchan_count(&c) == 0, "nothing refused was put");

    {
        unsigned char junk[3] = { 6, 3, 1 };   /* a table, an int, cut short */
        int top = lua_gettop(b);

        check(tval_unpack(b, junk, sizeof(junk)) == TCHAN_VALUE && lua_gettop(b) == top,
              "bytes that are not a value push nothing");
    }

    run(a, "return nil");
    check(tchan_send(&c, a, -1, &why) == TCHAN_OK, "nil is a value too");
    lua_pop(a, 1);
    check(tchan_receive(&c, b) == TCHAN_OK && lua_isnil(b, -1), "and arrives as nil");
    lua_pop(b, 1);

    tchan_close(&c);
    run(a, "return 1");
    check(tchan_send(&c, a, -1, &why) == TCHAN_CLOSED, "a send on a closed channel says so");
    lua_pop(a, 1);
    check(tchan_receive(&c, b) == TCHAN_CLOSED, "and a receive on it, drained");

    tchan_free(&c);
    lua_close(a);
    lua_close(b);
}

/*
 * Two threads, a state each, as the kit has them: the window's sends jobs,
 * the worker's answers each with the job's number doubled. Waiting is a
 * yield here; on Kosmos it is the futex on the bells.
 */
#define JOBS 100000

struct pair {
    struct tchan to_worker, to_window;
    long sum;
    int  in_order;
};

static void *worker(void *arg)
{
    struct pair *p = arg;
    lua_State *L = state();
    int why;

    p->in_order = 1;

    for (long expect = 1;; expect++) {
        int rc;

        while ((rc = tchan_receive(&p->to_worker, L)) == TCHAN_EMPTY) {
            sched_yield();
        }

        if (rc == TCHAN_CLOSED) break;

        lua_getfield(L, -1, "id");
        if (lua_tointeger(L, -1) != expect) p->in_order = 0;

        lua_newtable(L);
        lua_pushinteger(L, lua_tointeger(L, -2) * 2);
        lua_setfield(L, -2, "answer");

        while ((rc = tchan_send(&p->to_window, L, -1, &why)) == TCHAN_FULL) {
            sched_yield();
        }

        lua_pop(L, 3);
    }

    tchan_close(&p->to_window);
    lua_close(L);
    return NULL;
}

static void two_threads(void)
{
    struct pair p;
    pthread_t t;
    lua_State *L = state();
    long sent = 0, got = 0, sum = 0;
    int why;

    memset(&p, 0, sizeof(p));
    tchan_init(&p.to_worker, 16);
    tchan_init(&p.to_window, 16);
    pthread_create(&t, NULL, worker, &p);

    while (got < JOBS) {
        int rc;

        if (sent < JOBS) {
            lua_newtable(L);
            lua_pushinteger(L, sent + 1);
            lua_setfield(L, -2, "id");

            if (tchan_send(&p.to_worker, L, -1, &why) == TCHAN_OK) sent++;

            lua_pop(L, 1);
        }

        rc = tchan_receive(&p.to_window, L);

        if (rc == TCHAN_OK) {
            lua_getfield(L, -1, "answer");
            sum += (long)lua_tointeger(L, -1);
            lua_pop(L, 2);
            got++;
        } else if (sent == JOBS) {
            sched_yield();
        }
    }

    tchan_close(&p.to_worker);
    pthread_join(t, NULL);

    check(p.in_order, "a hundred thousand jobs arrived in order on the other thread");
    check(sum == (long)JOBS * (JOBS + 1), "and every answer came back");
    check(tchan_receive(&p.to_window, L) == TCHAN_CLOSED, "the worker closed its side as it left");

    tchan_free(&p.to_worker);
    tchan_free(&p.to_window);
    lua_close(L);
}

int main(void)
{
    ring_order_and_fullness();
    ring_wraps();
    close_delivers_first();
    values_cross();
    two_threads();

    printf("test_threadchan: %d checks, %d failed\n", checks, failures);
    return failures == 0 ? 0 : 1;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Thread Kit: a Lua state on a thread of its own** (`docs/nowait.md`
 * N2, `docs/threads.md` step 8). `use("/Kosmos/Kits/thread")`.
 *
 *   local thread = use("/Kosmos/Kits/thread")
 *   local w = thread.start(source, { name = "ask", door = d, code = c, args = v })
 *   w:send(value)        true, or nil and why ("full", "closed", a value refused)
 *   w:receive()          a value, or nil and "empty", or nil, "ended" and why
 *   w:ended()            true and why once the worker's state is gone
 *   w:close()            let go: the worker ends when it next asks for work
 *   thread.collect()     threads that ended after their handle let go, waited for
 *
 * **The worker** is a new thread of this process running a new Lua state
 * (`kosmos_lua_new`), and in it the program environment's own chunk,
 * `init.lua`, in its role `"worker"`: that builds a namespace from a copy
 * of the caller's mounts (`fs.for_worker`), and `use`, `print`, `fs`, `cwd`
 * as a program has them, and runs `source` there with `(channel, args)`.
 * Capabilities are the process's, valid on any of its threads, so a copied
 * mount reaches the same server. The worker's side of the channel:
 *
 *   channel:receive([wait_ticks])   a value; nil, "closed"; nil, "timed out"
 *   channel:send(value)             true, or nil and why; waits while full
 *   channel:closed()                whether the window has let go
 *
 * **Values cross as copies**, serialised by the runtime's serialiser into a
 * block of the heap (`threadchan.h`): no table is shared, so the races a
 * lock exists for cannot be written in Lua. Each state has its own
 * collector, so a worker's garbage never pauses the window.
 *
 * **The answer is a pulse** (`docs/pulses.md`). `door` and `code` are what
 * `window:watch_code` hands out: each value the worker sends, and its end,
 * pulse `door` with `code`, and the window manager turns that into a
 * `changed` event in the window's loop, where `receive` takes it. The kit
 * owns the door from `start` and drops it when both sides are done, so it
 * is never pulsed after it was dropped - a capability's number is reused,
 * and a stray pulse would land on whatever took it.
 *
 * **Who waits for the thread.** An ended thread is kept until a sibling
 * waits for it (`process_thread_wait`). The window's side does, when it
 * sees the end or lets go after it; a worker that ends after its window let
 * go - a window closed while its worker was in a slow call - cannot wait
 * for itself, so it leaves its number in a list the next use of this kit
 * collects (`collect`), and the process's end collects the rest.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "kosmos.h"
#include "kosmos_luastate.h"
#include "kits/kitenv.h"
#include "serialize.h"
#include "threadchan.h"

#define WORKER_HANDLE  "kosmos.thread.worker"
#define WORKER_CHANNEL "kosmos.thread.channel"

/* Sixteen values in flight each way. `window:ask` keeps one; a program of
 * its own may keep more, and a full channel says so rather than growing. */
#define SLOTS 16

#define TIMED_OUT_RC 1      /* `wait_take`'s own, beside TCHAN_ codes */

struct worker {
    struct tchan      to_worker;
    struct tchan      to_window;
    volatile uint32_t refs;     /* the window's handle and the thread */
    volatile uint32_t ended;    /* the worker's state is gone */
    long              index;    /* the thread, in this process */
    long              door;     /* pulsed on each answer and at the end; -1 none */
    uint32_t          code;
    unsigned char    *setup;    /* what the worker's chunk is handed, packed */
    size_t            setup_len;
    char              why[200]; /* why it ended, when it ended on an error */
};

/* The window's handle. `joined` is the window thread's alone. */
struct handle {
    struct worker *w;
    bool           joined;
};

/* ---- threads to collect ------------------------------------------------- */

static kosmos_lock_t reap_lock = KOSMOS_LOCK_INIT;
static long *reap;
static unsigned reap_count, reap_room;

static void reap_later(long index)
{
    kosmos_lock(&reap_lock);

    if (reap_count == reap_room) {
        unsigned want = reap_room ? reap_room * 2 : 8;
        long *grown = realloc(reap, want * sizeof(*reap));

        if (grown == NULL) {
            /* Not collected until the process ends: a slot, not a fault. */
            kosmos_unlock(&reap_lock);
            return;
        }

        reap = grown;
        reap_room = want;
    }

    reap[reap_count++] = index;
    kosmos_unlock(&reap_lock);
}

/* Every thread left to collect, waited for. Each has said it is ending, so
 * a wait is the few instructions until its `kosmos_thread_exit`. */
static unsigned collect(void)
{
    unsigned done = 0;

    for (;;) {
        long index;

        kosmos_lock(&reap_lock);

        if (reap_count == 0) {
            kosmos_unlock(&reap_lock);
            return done;
        }

        index = reap[--reap_count];
        kosmos_unlock(&reap_lock);

        (void)kosmos_thread_wait((unsigned long)index);
        done++;
    }
}

/* ---- a worker's life ---------------------------------------------------- */

static void worker_free(struct worker *w)
{
    tchan_free(&w->to_worker);
    tchan_free(&w->to_window);
    free(w->setup);

    /*
     * Raw, past `kosmos_cap_drop`: that one first has the runtime forget
     * any mapping of the capability (`kosmos_cap_dropping`), from a table
     * the window's thread may be growing. A door is an endpoint and was
     * never mapped, so there is nothing to forget.
     */
    if (w->door >= 0) {
        (void)sys1(SYS_CAP_DROP, w->door);
    }

    free(w);
}

/* True when this let go of the last reference. */
static bool worker_unref(struct worker *w)
{
    return __atomic_sub_fetch(&w->refs, 1, __ATOMIC_ACQ_REL) == 0;
}

/* The window told: an answer is on its channel, or the worker ended. Not
 * once the window let go - its code has gone back to the window manager. */
static void tell(struct worker *w)
{
    if (w->door >= 0 && !__atomic_load_n(&w->to_window.closed, __ATOMIC_ACQUIRE)) {
        (void)kosmos_pulse(w->door, w->code, 1);
    }
}

/* What the worker's own state is handed as its channel. */
static void push_channel(lua_State *L, struct worker *w)
{
    struct worker **box = lua_newuserdatauv(L, sizeof(*box), 0);

    *box = w;
    luaL_setmetatable(L, WORKER_CHANNEL);
}

static void say_why(struct worker *w, const char *why)
{
    size_t n = strlen(why);

    if (n >= sizeof(w->why)) {
        n = sizeof(w->why) - 1;
    }

    memcpy(w->why, why, n);
    w->why[n] = '\0';
}

static int channel_meta(lua_State *L);

static void worker_main(unsigned long arg)
{
    struct worker *w = (struct worker *)(uintptr_t)arg;
    lua_State *L = kosmos_lua_new();
    int status;

    if (L == NULL) {
        say_why(w, "no memory for a lua_State");
    } else {
        channel_meta(L);

        /* The program environment's chunk, in the role that builds a
         * worker: `init.lua`, `if role == "worker"`. */
        status = luaL_loadbufferx(L, (const char *)init_lua, init_lua_len, "=init", "t");

        if (status == LUA_OK) {
            lua_pushliteral(L, "worker");

            if (tval_unpack(L, w->setup, w->setup_len) != TCHAN_OK) {
                lua_pushnil(L);
            }

            push_channel(L, w);
            status = lua_pcall(L, 3, 0, 0);
        }

        if (status != LUA_OK) {
            say_why(w, lua_isstring(L, -1) ? lua_tostring(L, -1) : "its state stopped");
        }

        lua_close(L);
    }

    free(w->setup);
    w->setup = NULL;

    /* No more answers: the window's `receive` says "ended" once it has
     * taken what came before. Ended first, so a window that sees the
     * channel closed sees this too, and waits for the thread there. */
    __atomic_store_n(&w->ended, 1, __ATOMIC_RELEASE);
    tchan_close(&w->to_window);
    tell(w);

    if (worker_unref(w)) {
        /* The window let go first: nobody is left to wait for this thread
         * but the next use of the kit. Its number, then the worker. The
         * index was stored before the handle could let go (`l_start`). */
        long index = w->index;

        worker_free(w);
        reap_later(index);
    }

    kosmos_thread_exit(0);
}

/* ---- the worker's side -------------------------------------------------- */

static struct worker *check_channel(lua_State *L)
{
    return *(struct worker **)luaL_checkudata(L, 1, WORKER_CHANNEL);
}

/* Taken, or waited for on the bell: the bell is read before the look, so a
 * put between the look and the sleep changes it and the sleep returns. */
static int wait_take(struct tchan *c, lua_State *L, unsigned long wait_ticks)
{
    for (;;) {
        uint32_t bell = __atomic_load_n(&c->bell, __ATOMIC_ACQUIRE);
        int rc = tchan_receive(c, L);

        if (rc != TCHAN_EMPTY) {
            return rc;
        }

        if (kosmos_futex_wait(&c->bell, bell, wait_ticks) == SYS_TIMED_OUT) {
            return TIMED_OUT_RC;
        }
    }
}

static int l_channel_receive(lua_State *L)
{
    struct worker *w = check_channel(L);
    lua_Integer ticks = luaL_optinteger(L, 2, 0);
    int rc;

    rc = wait_take(&w->to_worker, L, ticks > 0 ? (unsigned long)ticks : 0);

    if (rc == TCHAN_OK) {
        return 1;
    }

    lua_pushnil(L);
    lua_pushstring(L, rc == TIMED_OUT_RC ? "timed out" : tchan_error(rc));
    return 2;
}

static int l_channel_send(lua_State *L)
{
    struct worker *w = check_channel(L);
    unsigned char *bytes;
    size_t len;
    int why = 0, rc;

    luaL_checkany(L, 2);

    rc = tval_pack(L, 2, &bytes, &len, &why);

    if (rc != TCHAN_OK) {
        lua_pushnil(L);
        lua_pushstring(L, rc == TCHAN_VALUE ? serialize_error(why) : tchan_error(rc));
        return 2;
    }

    for (;;) {
        uint32_t room = __atomic_load_n(&w->to_window.room, __ATOMIC_ACQUIRE);

        rc = tchan_put(&w->to_window, bytes, len);

        if (rc != TCHAN_FULL) {
            break;
        }

        (void)kosmos_futex_wait(&w->to_window.room, room, 0);
    }

    if (rc != TCHAN_OK) {
        free(bytes);
        lua_pushnil(L);
        lua_pushstring(L, tchan_error(rc));
        return 2;
    }

    tell(w);
    lua_pushboolean(L, 1);
    return 1;
}

static int l_channel_closed(lua_State *L)
{
    struct worker *w = check_channel(L);

    lua_pushboolean(L, __atomic_load_n(&w->to_worker.closed, __ATOMIC_ACQUIRE) != 0);
    return 1;
}

static int channel_meta(lua_State *L)
{
    static const luaL_Reg methods[] = {
        { "receive", l_channel_receive },
        { "send",    l_channel_send },
        { "closed",  l_channel_closed },
        { NULL, NULL }
    };

    if (luaL_newmetatable(L, WORKER_CHANNEL)) {
        luaL_newlib(L, methods);
        lua_setfield(L, -2, "__index");
    }

    lua_pop(L, 1);
    return 0;
}

/* ---- the window's side -------------------------------------------------- */

static struct handle *check_handle(lua_State *L)
{
    return luaL_checkudata(L, 1, WORKER_HANDLE);
}

/* Waited for, once, when it has ended and nobody has. */
static void join_if_ended(struct handle *h)
{
    if (h->w != NULL && !h->joined && __atomic_load_n(&h->w->ended, __ATOMIC_ACQUIRE)) {
        (void)kosmos_thread_wait((unsigned long)h->w->index);
        h->joined = true;
    }
}

static int l_send(lua_State *L)
{
    struct handle *h = check_handle(L);
    int why = 0, rc;

    luaL_checkany(L, 2);
    (void)collect();

    if (h->w == NULL) {
        lua_pushnil(L);
        lua_pushliteral(L, "closed");
        return 2;
    }

    rc = tchan_send(&h->w->to_worker, L, 2, &why);

    if (rc != TCHAN_OK) {
        lua_pushnil(L);
        lua_pushstring(L, rc == TCHAN_VALUE ? serialize_error(why) : tchan_error(rc));
        return 2;
    }

    /* A worker asleep on its bell is woken; one that is not costs a call
     * that finds nobody. Asks are a person's pace, not a loop's. */
    (void)kosmos_futex_wake(&h->w->to_worker.bell, 1);
    lua_pushboolean(L, 1);
    return 1;
}

static int l_receive(lua_State *L)
{
    struct handle *h = check_handle(L);
    int rc;

    (void)collect();

    if (h->w == NULL) {
        lua_pushnil(L);
        lua_pushliteral(L, "ended");
        lua_pushliteral(L, "closed");
        return 3;
    }

    rc = tchan_receive(&h->w->to_window, L);

    if (rc == TCHAN_OK) {
        /* Room for the worker, if it waits for some. */
        (void)kosmos_futex_wake(&h->w->to_window.room, 1);
        return 1;
    }

    lua_pushnil(L);

    if (rc == TCHAN_CLOSED) {
        join_if_ended(h);
        lua_pushliteral(L, "ended");
        lua_pushstring(L, h->w->why[0] ? h->w->why : "it finished");
        return 3;
    }

    lua_pushstring(L, tchan_error(rc));
    return 2;
}

static int l_ended(lua_State *L)
{
    struct handle *h = check_handle(L);
    bool ended = h->w == NULL || __atomic_load_n(&h->w->ended, __ATOMIC_ACQUIRE);

    lua_pushboolean(L, ended);

    if (ended && h->w != NULL && h->w->why[0]) {
        lua_pushstring(L, h->w->why);
        return 2;
    }

    return 1;
}

/* Let go. The worker's `receive` says closed, and one waiting for room to
 * answer in is woken and told the same; it ends when its job is done. */
static int l_close(lua_State *L)
{
    struct handle *h = luaL_checkudata(L, 1, WORKER_HANDLE);
    struct worker *w = h->w;

    if (w == NULL) {
        return 0;
    }

    tchan_close(&w->to_worker);
    tchan_close(&w->to_window);
    (void)kosmos_futex_wake(&w->to_worker.bell, 1);
    (void)kosmos_futex_wake(&w->to_window.room, 1);

    join_if_ended(h);
    h->w = NULL;

    /*
     * The last to let go frees it. When that is this side, the worker has
     * let go already - it does so after it says it ended - so its thread is
     * at its end and is waited for here if it was not above: between that
     * look and this, it may have ended and let go.
     */
    {
        long index = w->index;

        if (worker_unref(w)) {
            if (!h->joined) {
                (void)kosmos_thread_wait((unsigned long)index);
                h->joined = true;
            }

            worker_free(w);
        }
    }

    (void)collect();
    return 0;
}

static int l_collect(lua_State *L)
{
    lua_pushinteger(L, (lua_Integer)collect());
    return 1;
}

/*
 * What the worker's `init.lua` is handed: the caller's namespace, from
 * `fs.for_worker()` in the program's own environment, and where it is.
 */
static bool push_setup(lua_State *L, int opts, const char *source, size_t source_len,
                       const char **why)
{
    lua_createtable(L, 0, 8);

    lua_pushlstring(L, source, source_len);
    lua_setfield(L, -2, "source");

    lua_getfield(L, opts, "name");
    if (!lua_isstring(L, -1)) {
        lua_pop(L, 1);
        lua_pushliteral(L, "worker");
    }
    lua_setfield(L, -2, "name");

    lua_getfield(L, opts, "args");
    lua_setfield(L, -2, "args");

    if (!kit_program_has(L, "fs")) {
        *why = "no program's environment above this C: a worker copies its namespace";
        lua_pop(L, 1);
        return false;
    }

    lua_getfield(L, -1, "for_worker");

    if (!lua_isfunction(L, -1)) {
        *why = "this namespace has no for_worker: an image older than the thread kit";
        lua_pop(L, 3);
        return false;
    }

    if (lua_pcall(L, 0, 1, 0) != LUA_OK || !lua_istable(L, -1)) {
        *why = "the namespace would not say what it has";
        lua_pop(L, 3);
        return false;
    }

    lua_setfield(L, -3, "namespace");
    lua_pop(L, 1);                              /* fs */

    if (kit_program_has(L, "cwd")) {
        lua_setfield(L, -2, "cwd");
    }

    lua_getglobal(L, "sys");
    if (lua_istable(L, -1)) {
        lua_getfield(L, -1, "program");
        lua_setfield(L, -3, "program");
    }
    lua_pop(L, 1);

    return true;
}

static int l_start(lua_State *L)
{
    size_t source_len;
    const char *source = luaL_checklstring(L, 1, &source_len);
    const char *why = NULL;
    struct handle *h;
    struct worker *w;
    int pack_why = 0, rc;
    long index;

    lua_settop(L, 2);

    if (lua_isnil(L, 2)) {
        lua_newtable(L);
        lua_replace(L, 2);
    }

    luaL_checktype(L, 2, LUA_TTABLE);
    (void)collect();

    if (!push_setup(L, 2, source, source_len, &why)) {
        lua_pushnil(L);
        lua_pushstring(L, why);
        return 2;
    }

    w = calloc(1, sizeof(*w));

    if (w == NULL || tchan_init(&w->to_worker, SLOTS) != TCHAN_OK
        || tchan_init(&w->to_window, SLOTS) != TCHAN_OK) {
        if (w != NULL) {
            tchan_free(&w->to_worker);
            tchan_free(&w->to_window);
            free(w);
        }
        lua_pushnil(L);
        lua_pushliteral(L, "no memory for a worker");
        return 2;
    }

    rc = tval_pack(L, -1, &w->setup, &w->setup_len, &pack_why);
    lua_pop(L, 1);

    if (rc != TCHAN_OK) {
        tchan_free(&w->to_worker);
        tchan_free(&w->to_window);
        free(w);
        lua_pushnil(L);
        lua_pushfstring(L, "its args cannot cross: %s",
                        rc == TCHAN_VALUE ? serialize_error(pack_why) : tchan_error(rc));
        return 2;
    }

    lua_getfield(L, 2, "door");
    w->door = lua_isinteger(L, -1) ? (long)lua_tointeger(L, -1) : -1;
    lua_pop(L, 1);
    lua_getfield(L, 2, "code");
    w->code = (uint32_t)luaL_optinteger(L, -1, 0);
    lua_pop(L, 1);

    w->refs = 2;

    /* The handle before the thread, so it exists to be let go of only
     * once the thread's number is in it. */
    h = lua_newuserdatauv(L, sizeof(*h), 0);
    h->w = NULL;
    h->joined = false;
    luaL_setmetatable(L, WORKER_HANDLE);

    index = kosmos_thread_start(worker_main, (unsigned long)(uintptr_t)w);

    if (index < 0) {
        /* The door stays the caller's: nothing took it. */
        w->door = -1;
        worker_free(w);
        lua_pushnil(L);
        lua_pushfstring(L, "no thread for a worker (%d)", (int)index);
        return 2;
    }

    /* Before the worker could need it: it reads `index` only after it and
     * this handle have both let go, which is after this store (the
     * reference count's acquire and release order them). */
    w->index = index;
    h->w = w;
    return 1;
}

void kosmos_thread_kit(lua_State *L)
{
    static const luaL_Reg kit[] = {
        { "start",   l_start },
        { "collect", l_collect },
        { NULL, NULL }
    };
    static const luaL_Reg methods[] = {
        { "send",    l_send },
        { "receive", l_receive },
        { "ended",   l_ended },
        { "close",   l_close },
        { NULL, NULL }
    };

    if (luaL_newmetatable(L, WORKER_HANDLE)) {
        luaL_newlib(L, methods);
        lua_setfield(L, -2, "__index");
        lua_pushcfunction(L, l_close);
        lua_setfield(L, -2, "__gc");
    }

    lua_pop(L, 1);
    channel_meta(L);

    luaL_newlib(L, kit);
}

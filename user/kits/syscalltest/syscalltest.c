/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Random input for every system call (`docs/security.md` X1).
 *
 * `attack(seed, threads, ms)` starts that many threads, each making system
 * calls with random numbers and arguments until the time is up. The same
 * seed makes the same calls, thread by thread. The process may end itself
 * on the way, by unmapping its own memory for one; that is allowed.
 */

#include <stdint.h>

#include "kosmos.h"
#include "lua.h"
#include "lauxlib.h"

#define PAGE            4096u
#define BUFFER_PAGES    4u
#define THREADS_MAX     8u
#define KEPT            16u

struct attacker {
    uint64_t state;             /* the generator's */
    uint64_t kept[KEPT];        /* what calls answered: capabilities, addresses */
    unsigned kept_at;
    uintptr_t buffer;
    uint64_t end;               /* the counter when it stops */
    volatile uint64_t calls, accepted;
    volatile uint32_t done;
};

static struct attacker attackers[THREADS_MAX];

static uint64_t next(struct attacker *a)
{
    uint64_t x = a->state;

    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    a->state = x;
    return x * 0x2545F4914F6CDD1Dull;
}

/* One argument: mostly what a call could take or almost take. */
static uint64_t argument(struct attacker *a)
{
    static const uint64_t edges[] = {
        0, 1, ~0ull, ~0ull - 4095, 0x7fffffffull, 0x80000000ull, 0xffffffffull, 0x100000000ull,
        0x7fffffffffffffffull, 0x8000000000000000ull, 0xffffffff80000000ull, 0xffff800000000000ull,
        0x00007ffffffff000ull, 0x0000800000000000ull, 0x0000004000000000ull, 0x40000000ull,
        PAGE - 1, PAGE, PAGE + 1, 0xfffffffffffff001ull,
    };
    uint64_t r = next(a);
    uint64_t v = next(a);

    switch (r % 12) {
    case 0: case 1:
        return v % 8;
    case 2: case 3:
        return v % 64;                                  /* a capability's index */
    case 4: case 5:
        return a->buffer + (v % (BUFFER_PAGES * PAGE / 8)) * 8;
    case 6:                                             /* so near the end that most lengths cross it */
        return a->buffer + BUFFER_PAGES * PAGE - v % 64;
    case 7:
        return edges[v % (sizeof edges / sizeof edges[0])];
    case 8: case 9:
        return a->kept[v % KEPT];
    case 10:
        return (uint64_t)(uintptr_t)&argument + v % PAGE;       /* code, read only */
    default:
        return v;
    }
}

/* Ends its own thread or process: tried seldom, or a run is over at once. */
static int ends_itself(uint64_t n)
{
    return n == SYS_EXIT || n == SYS_THREAD_EXIT;
}

/* Changes memory this program stands on. */
static int changes_memory(uint64_t n)
{
    return n == SYS_UNMAP || n == SYS_SHARE_UNMAP || n == SYS_PROTECT || n == SYS_RELEASE;
}

/* Takes a wait in ticks, in the argument this answers with, or -1. */
static int wait_argument(uint64_t n)
{
    switch (n) {
    case SYS_SLEEP: case SYS_WAIT_INPUT: case SYS_WAIT_INPUT_OR_CALL:
        return 0;
    case SYS_IRQ_WAIT:
        return 1;
    case SYS_FUTEX_WAIT: case SYS_IRQ_WAIT_ANY:
        return 2;
    default:
        return -1;
    }
}

static void attack_thread(unsigned long index)
{
    struct attacker *a = &attackers[index];
    uint64_t *words = (uint64_t *)a->buffer;
    unsigned i;

    while (kosmos_ticks() < a->end) {
        uint64_t n = next(a) % (SYS_MAX + 2), arg[5];
        int wait = wait_argument(n);
        long got;

        if (n >= SYS_MAX) {
            n = argument(a);                            /* no such call, mostly */
        }

        if ((ends_itself(n) && next(a) % 400 != 0)
            || (n == SYS_WRITE && next(a) % 50 != 0)
            || ((n == SYS_THREAD_CREATE || n == SYS_SPAWN) && next(a) % 100 != 0)
            || (changes_memory(n) && next(a) % 20 != 0)) {
            continue;
        }

        for (i = 0; i < 5; i++) {
            arg[i] = argument(a);
        }

        if (changes_memory(n) && next(a) % 16 != 0) {
            arg[0] = a->kept[next(a) % KEPT];
        }

        if (wait >= 0 && next(a) % 32 != 0) {
            arg[wait] = next(a) % 3;
        }

        /* A wait with no end is asked not to block, mostly. */
        if (n == SYS_WAIT && next(a) % 32 != 0) {
            arg[1] = 1;
        } else if (n == SYS_RECEIVE && next(a) % 32 != 0) {
            arg[3] = 1;
        }

        /* A structure to read, of the same kinds of number. */
        for (i = 0; i < 6; i++) {
            words[next(a) % (BUFFER_PAGES * PAGE / 8)] = argument(a);
        }

        got = sys5((long)n, (long)arg[0], (long)arg[1], (long)arg[2], (long)arg[3], (long)arg[4]);
        a->calls++;

        if (got >= 0) {
            a->accepted++;

            if (got > 0) {
                a->kept[a->kept_at++ % KEPT] = (uint64_t)got;
            }
        }
    }

    a->done = 1;
    kosmos_thread_exit(0);
}

/* attack(seed, threads, ms) -> calls made, calls accepted, threads that finished */
static int l_attack(lua_State *L)
{
    uint64_t seed = (uint64_t)luaL_checkinteger(L, 1);
    unsigned threads = (unsigned)luaL_checkinteger(L, 2), i;
    uint64_t ms = (uint64_t)luaL_checkinteger(L, 3);
    static struct sysinfo info;
    uint64_t calls = 0, accepted = 0, done = 0, end;

    luaL_argcheck(L, threads >= 1 && threads <= THREADS_MAX, 2, "one to eight threads");
    luaL_argcheck(L, kosmos_sysinfo(&info) == 0, 1, "no sysinfo");
    end = kosmos_ticks() + info.counter_hz * ms / 1000;

    for (i = 0; i < threads; i++) {
        struct attacker *a = &attackers[i];
        long at = sys1(SYS_MAP, BUFFER_PAGES);

        luaL_argcheck(L, at > 0, 2, "no memory");
        a->state = (seed * 8 + i + 1) * 0x9E3779B97F4A7C15ull;
        a->buffer = (uintptr_t)at;
        a->end = end;
    }

    for (i = 0; i < threads; i++) {
        (void)kosmos_thread_start(attack_thread, i);
    }

    /* A thread may be waiting for good, so none is waited for past the end. */
    while (kosmos_ticks() < end + info.counter_hz / 5) {
        (void)sys1(SYS_SLEEP, 5);
    }

    for (i = 0; i < threads; i++) {
        calls += attackers[i].calls;
        accepted += attackers[i].accepted;
        done += attackers[i].done;
    }

    lua_pushinteger(L, (lua_Integer)calls);
    lua_pushinteger(L, (lua_Integer)accepted);
    lua_pushinteger(L, (lua_Integer)done);
    return 3;
}

void kosmos_syscalltest_kit(lua_State *L)
{
    lua_newtable(L);
    lua_pushcfunction(L, l_attack);
    lua_setfield(L, -2, "attack");
}

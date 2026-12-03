/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Lua's environment inside a process.
 *
 * The kernel had a copy of this once, in `lua/kosmos/kosmos_lua.c`, for the
 * `lua_State` it opened itself. This is the only one left. That it was ever
 * two files rather than one shared one is the point: almost nothing carries
 * across a privilege boundary. Output is a syscall rather than a UART
 * register, the allocator is this process's own heap rather than a shared
 * one, and there is no panic() to fall back on, because a process that
 * cannot continue exits instead of stopping the machine.
 */

#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#include "kosmos_lua.h"
#include "kosmos.h"
#include "kosmos_luastate.h"

void kosmos_lua_write(const char *s, size_t len)
{
    (void)kosmos_write(s, len);
}

void kosmos_lua_writeerror(const char *fmt, ...)
{
    char buf[256];
    va_list ap;
    int n;

    va_start(ap, fmt);
    n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);

    if (n > 0) {
        (void)kosmos_write(buf, (size_t)((n < (int)sizeof(buf))
                                         ? n : (int)sizeof(buf) - 1));
    }
}

long kosmos_lua_time(long *out)
{
    /*
     * The counter, through SYS_TICKS. Not a wall clock, and Lua does not
     * need one: it wants this to seed string hashing, and what that wants is
     * a number that differs between states.
     *
     * This used to be an address off this function's own stack, because a
     * process could not read CNTPCT_EL0 at all. That was weak in the way
     * that matters - two processes from the same image start at the same
     * address and so got the same seed. Mixing in the counter fixes it,
     * since two processes never reach here on the same tick.
     *
     * Still not a defence against an attacker who can choose keys and time
     * the boot. Nothing untrusted reaches a Lua state yet; when something
     * does, this wants real randomness rather than a clock.
     */
    long here = (long)(uintptr_t)&out ^ (long)kosmos_ticks();

    if (out != NULL) {
        *out = here;
    }

    return here;
}

unsigned int kosmos_lua_seed(void)
{
    return (unsigned int)kosmos_lua_time(NULL);
}

/*
 * Lua's allocator, on this process's own heap.
 *
 * `design.md` §5.2 wants exactly this: one lua_State per process with a
 * bounded heap, because a small heap collects fast and the maximum GC pause
 * is the number that decides whether the system stutters. The bound is the
 * heap the kernel mapped, and running into it is an out-of-memory error
 * inside this process rather than pressure on anything else.
 */
static void *user_alloc(void *ud, void *ptr, size_t osize, size_t nsize)
{
    (void)ud;
    (void)osize;

    if (nsize == 0) {
        free(ptr);
        return NULL;
    }

    return realloc(ptr, nsize);
}

/*
 * Which of Lua's own libraries exist in here.
 *
 * `design.md` §5.3 says which and why: no io or os, because there is no
 * global tree and no clock; no package, which wants dlopen; no debug, which
 * breaks every abstraction the capability model rests on. Everything else a
 * process has - a kit, a library - it reaches through its namespace with
 * `use`, and only if it was handed it.
 */
static const luaL_Reg libs[] = {
    { LUA_GNAME,       luaopen_base      },
    { LUA_COLIBNAME,   luaopen_coroutine },
    { LUA_TABLIBNAME,  luaopen_table     },
    { LUA_STRLIBNAME,  luaopen_string    },
    { LUA_MATHLIBNAME, luaopen_math      },
    { LUA_UTF8LIBNAME, luaopen_utf8      },
    { NULL, NULL }
};

/* Registered by `user/init/sys_user.c` and `user/kits/gfx/gfx.c`. */
int luaopen_sys(lua_State *L);
int luaopen_gfx(lua_State *L);

/* `panic_user.c`: a panic's words, heard by a process that is not the
 * console's owner. */
void panic_say(const char *s, unsigned long bytes);

static int at_panic(lua_State *L)
{
    const char *msg = lua_tostring(L, -1);

    panic_say("lua panic: ", 11);
    if (msg != NULL) {
        panic_say(msg, strlen(msg));
    }
    panic_say("\n", 1);

    /*
     * The difference that matters. In the kernel this had to stop the
     * machine; here it ends one process, and everything else carries on.
     * That is what buying isolation with an address space actually bought.
     */
    kosmos_exit(70);
    return 0;
}

/* A table as text and back (`user/init/tabletext.lua`), compiled in. */
extern const unsigned char tabletext_lua[];
extern const unsigned long tabletext_lua_len;

/*
 * The process's state, for C that a Lua program called and that calls back
 * into Lua without being handed one - the Window Kit (`kosmos_window.h`),
 * whose application writes no Lua. One a process: a worker's (below) is
 * never it.
 */
lua_State *kosmos_lua_state;

/*
 * **A state with a program's libraries, and not the process's own** - for
 * a worker on a thread of this process (`kosmos_luastate.h`, the thread
 * kit, `docs/nowait.md` N2). Everything `kosmos_lua_open` gives but `gfx`
 * and being `kosmos_lua_state`: `gfx`'s font loader calls back into the
 * state that set it, which is the window's, on the window's thread.
 */
static lua_State *open_state(int with_gfx);

lua_State *kosmos_lua_new(void)
{
    return open_state(0);
}

lua_State *kosmos_lua_open(void)
{
    lua_State *L = open_state(1);

    if (L != NULL) {
        kosmos_lua_state = L;
    }

    return L;
}

static lua_State *open_state(int with_gfx)
{
    lua_State *L = lua_newstate(user_alloc, NULL);
    const luaL_Reg *lib;

    if (L == NULL) {
        return NULL;
    }

    lua_atpanic(L, at_panic);

    for (lib = libs; lib->func != NULL; lib++) {
        luaL_requiref(L, lib->name, lib->func, 1);
        lua_pop(L, 1);
    }

    luaL_requiref(L, "sys", luaopen_sys, 1);
    lua_pop(L, 1);

    if (with_gfx) {
        luaL_requiref(L, "gfx", luaopen_gfx, 1);
        lua_pop(L, 1);
    }

    /*
     * **`tabletext`**: what a table stored in a file is written and read as
     * (`user/init/tabletext.lua`, values only), for every chunk after it - so
     * a setting is a file a person can read (Diego, 4 October: "I don't like
     * binary files for settings for anything in the system"). A state where
     * it would not load still opens: it stores no table in a file, and says
     * why when one is asked, so a fault here costs settings and not the
     * process.
     */
    if (luaL_loadbufferx(L, (const char *)tabletext_lua, tabletext_lua_len,
                         "=tabletext", "t") == LUA_OK
        && lua_pcall(L, 0, 1, 0) == LUA_OK) {
        lua_setglobal(L, "tabletext");
    } else {
        lua_pop(L, 1);
    }

    /* dofile and loadfile come from luaopen_base and take a path. There is
     * no path to take: what a process reaches is what was mapped into it,
     * and what it reads from its namespace it loads with `load`. */
    lua_pushnil(L);
    lua_setglobal(L, "dofile");
    lua_pushnil(L);
    lua_setglobal(L, "loadfile");

    return L;
}

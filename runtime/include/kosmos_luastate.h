/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **A second Lua state in a process**, for the thread kit
 * (`user/kits/thread/`, `docs/nowait.md` N2).
 *
 * A process's own state is `kosmos_lua_open` (`user/init/lua_glue.c`), and
 * it is also *the* state - `kosmos_lua_state`, which the Window Kit calls
 * back into. A worker's state is made the same way, with the same
 * libraries, and is not that one: `kosmos_lua_new` opens one and leaves
 * `kosmos_lua_state` alone. It has no `gfx`, because `gfx` keeps a font
 * loader that calls back into the state that set it, which is the window's
 * and runs on another thread; a worker that wants to draw hands its
 * answer to the window, which is what a worker is for.
 *
 * `init_lua` is the program environment's own chunk (`user/init/init.lua`,
 * compiled into the image by the build), which the worker runs in its role
 * `"worker"` to get a namespace and `use` built as a program's are.
 */

#ifndef KOSMOS_LUASTATE_H
#define KOSMOS_LUASTATE_H

struct lua_State;

struct lua_State *kosmos_lua_new(void);

extern const unsigned char init_lua[];
extern const unsigned long init_lua_len;

#endif /* KOSMOS_LUASTATE_H */

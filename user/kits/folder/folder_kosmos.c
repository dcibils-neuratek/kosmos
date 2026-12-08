/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Folder Kit's Lua door, `use("/Kosmos/Kits/folder")`.
 *
 *   local f = folder.read(at, bytes)   a region of rows, copied; or nil, why
 *   f:count()                          rows shown
 *   f:more()                           true and where to go on, or false
 *   f:sort(key, reversed)              "name", "size", "kind", "modified", "created"
 *   f:filter(words, extensions, folders_only)
 *   f:row(i)                           { name, kind, size, modified, created, type, inode }
 *   f:name(i), f:type(i)               a row's name, and its type or nil
 *   f:find(prefix, from)               the next row whose name starts so, or nil
 *   f:index(name)                      the row with this name, or nil
 *
 * Rows are counted from 1, in the order shown.
 */

#include <stdint.h>

#include "lua.h"
#include "lauxlib.h"

#include "folder.h"

#define FOLDER "kosmos.folder"

static struct folder *check(lua_State *L)
{
    return luaL_checkudata(L, 1, FOLDER);
}

static int l_read(lua_State *L)
{
    const void *at = (const void *)(uintptr_t)luaL_checkinteger(L, 1);
    lua_Integer bytes = luaL_checkinteger(L, 2);
    struct folder *f;
    const char *why;

    luaL_argcheck(L, bytes >= 0, 2, "a size cannot be negative");

    f = lua_newuserdatauv(L, sizeof *f, 0);
    why = folder_load(f, at, (size_t)bytes);
    if (why != NULL) {
        lua_pushnil(L);
        lua_pushstring(L, why);
        return 2;
    }
    luaL_setmetatable(L, FOLDER);
    return 1;
}

static int l_gc(lua_State *L)
{
    folder_free(check(L));
    return 0;
}

static int l_count(lua_State *L)
{
    lua_pushinteger(L, check(L)->shown);
    return 1;
}

static int l_more(lua_State *L)
{
    struct folder *f = check(L);

    lua_pushboolean(L, f->more);
    if (!f->more) return 1;
    lua_pushinteger(L, (lua_Integer)f->next);
    return 2;
}

static int l_sort(lua_State *L)
{
    struct folder *f = check(L);
    int key = folder_key_named(luaL_optstring(L, 2, "name"));

    luaL_argcheck(L, key >= 0, 2, "sort by name, size, kind, modified or created");
    folder_sort(f, (enum folder_key)key, lua_toboolean(L, 3));
    return 0;
}

static int l_filter(lua_State *L)
{
    const char *why = folder_filter(check(L), luaL_optstring(L, 2, NULL),
                                    luaL_optstring(L, 3, NULL), lua_toboolean(L, 4));

    if (why != NULL) return luaL_error(L, "folder: %s", why);
    return 0;
}

/* The row at a position counted from 1, or luaL_argerror. */
static uint32_t position(lua_State *L, const struct folder *f, int arg)
{
    lua_Integer i = luaL_checkinteger(L, arg);

    luaL_argcheck(L, i >= 1 && i <= f->shown, arg, "no such row");
    return f->order[i - 1];
}

static int l_row(lua_State *L)
{
    struct folder *f = check(L);
    uint32_t row = position(L, f, 2);
    const struct rows_row *r = &f->rows[row];
    const char *s;
    size_t n;

    lua_createtable(L, 0, 7);
    s = folder_name(f, row, &n);
    lua_pushlstring(L, s, n);
    lua_setfield(L, -2, "name");
    lua_pushstring(L, r->kind == ROWS_FOLDER ? "directory" : "file");
    lua_setfield(L, -2, "kind");
    lua_pushinteger(L, (lua_Integer)r->size);
    lua_setfield(L, -2, "size");
    lua_pushinteger(L, (lua_Integer)r->inode);
    lua_setfield(L, -2, "inode");
    if (r->flags & ROWS_DATED) {
        lua_pushinteger(L, (lua_Integer)r->modified);
        lua_setfield(L, -2, "modified");
    }
    if (r->created != 0) {
        lua_pushinteger(L, (lua_Integer)r->created);
        lua_setfield(L, -2, "created");
    }
    if (r->type_len != 0) {
        s = folder_type(f, row, &n);
        lua_pushlstring(L, s, n);
        lua_setfield(L, -2, "type");
    }
    return 1;
}

static int l_name(lua_State *L)
{
    struct folder *f = check(L);
    size_t n;
    const char *s = folder_name(f, position(L, f, 2), &n);

    lua_pushlstring(L, s, n);
    return 1;
}

static int l_type(lua_State *L)
{
    struct folder *f = check(L);
    uint32_t row = position(L, f, 2);
    size_t n;
    const char *s;

    if (f->rows[row].type_len == 0) {
        lua_pushnil(L);
        return 1;
    }
    s = folder_type(f, row, &n);
    lua_pushlstring(L, s, n);
    return 1;
}

static int found(lua_State *L, long at)
{
    if (at < 0) {
        lua_pushnil(L);
    } else {
        lua_pushinteger(L, at + 1);
    }
    return 1;
}

static int l_find(lua_State *L)
{
    struct folder *f = check(L);
    size_t n;
    const char *prefix = luaL_checklstring(L, 2, &n);
    lua_Integer from = luaL_optinteger(L, 3, 1);

    luaL_argcheck(L, from >= 1, 3, "rows are counted from 1");
    return found(L, folder_find(f, prefix, n, (uint32_t)(from - 1)));
}

static int l_index(lua_State *L)
{
    struct folder *f = check(L);
    size_t n;
    const char *name = luaL_checklstring(L, 2, &n);

    return found(L, folder_index(f, name, n));
}

void kosmos_folder_kit(lua_State *L)
{
    static const luaL_Reg methods[] = {
        { "count",  l_count },
        { "more",   l_more },
        { "sort",   l_sort },
        { "filter", l_filter },
        { "row",    l_row },
        { "name",   l_name },
        { "type",   l_type },
        { "find",   l_find },
        { "index",  l_index },
        { NULL, NULL },
    };
    static const luaL_Reg functions[] = {
        { "read", l_read },
        { NULL, NULL },
    };

    if (luaL_newmetatable(L, FOLDER)) {
        luaL_newlib(L, methods);
        lua_setfield(L, -2, "__index");
        lua_pushcfunction(L, l_gc);
        lua_setfield(L, -2, "__gc");
    }
    lua_pop(L, 1);

    luaL_newlib(L, functions);
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The XML Kit's Lua door** - `use("/Kosmos/Kits/xml")` (`docs/office.md`,
 * *Opening the other side's files*). expat reads; `xml.c` resolves the
 * names and joins the text; this turns each event into a Lua call.
 *
 *   local xml = use("/Kosmos/Kits/xml")
 *
 *   local ok, why = xml.parse(bytes, {
 *     ns = { ["http://schemas.openxmlformats.org/wordprocessingml/2006/main"] = "w" },
 *     open = function(name, attrs) end,   -- "w:p", { ["w:val"] = "Title" }
 *     text = function(s) end,             -- the text between two tags, whole
 *     close = function(name) end,         -- "w:p"
 *   })
 *
 *   xml.parse(at, length, handlers)       -- the same over a region's bytes
 *
 * `bytes` is a string; `at, length` is an address this process mapped
 * (`sys.memory_map`, as `compress.inflate_into` takes one) and how many
 * bytes from it, so a part inflated into a region is read where it lies
 * and never becomes a string. A wrong address faults this process and no
 * other, the exposure `gfx.wrap` already carries.
 *
 * **Names are in the caller's prefixes** (`ns`, a namespace's URI to the
 * prefix the caller calls it), never the document's, so `w:p` is `w:p`
 * whether the document wrote `w:p`, `x:p` or a default namespace; a
 * namespace the caller did not name is `{uri}local`, and none at all is
 * `local` (`xml.h`). Keyed by the URI, so two URIs may share a prefix -
 * Office's Transitional and Strict spellings of one vocabulary are both
 * `w`.
 *
 * **`only`**, a set of names, narrows the calls: `open` and `close` come
 * only for the elements in it, and `text` only while one of them is open
 * (the innermost element named in `only` being what the text is in). A
 * reader that wants paragraphs and runs out of a document of drawings and
 * settings pays for no call it would throw away.
 *
 * Returns true, or nil and why: "line 3, column 7: mismatched tag". An
 * error raised inside a handler stops the parse and is raised again from
 * `xml.parse`, after the parser is freed.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "xml.h"

/* Where `parse` keeps what the calls need, on its own stack. */
enum { S_OPEN = 1, S_TEXT, S_CLOSE, S_ONLY, S_ERROR };

struct door {
    lua_State *L;
    int        base;      /* the stack slot before S_OPEN */
    int        has_only;
    long       depth;     /* elements of `only` open, innermost counting */
    int        failed;
};

static int wanted(struct door *d, const char *name, size_t len)
{
    lua_State *L = d->L;
    int        yes;

    if (!d->has_only) {
        return 1;
    }
    lua_pushlstring(L, name, len);
    yes = lua_rawget(L, d->base + S_ONLY) != LUA_TNIL;
    lua_pop(L, 1);
    return yes;
}

/* A handler's call; an error kept in S_ERROR and the parse stopped. */
static int call(struct door *d, int nargs)
{
    lua_State *L = d->L;

    if (lua_pcall(L, nargs, 0, 0) != LUA_OK) {
        lua_replace(L, d->base + S_ERROR);
        d->failed = 1;
        return 1;
    }
    return 0;
}

static int on_open(void *ud, const char *name, size_t len,
                   const char *const *attrs, const size_t *lens, size_t n)
{
    struct door *d = ud;
    lua_State   *L = d->L;
    size_t       i;

    if (!wanted(d, name, len)) {
        return 0;
    }
    d->depth++;
    if (lua_isnil(L, d->base + S_OPEN)) {
        return 0;
    }
    if (!lua_checkstack(L, 4)) {
        lua_pushliteral(L, "xml.parse: no room on the stack");
        lua_replace(L, d->base + S_ERROR);
        d->failed = 1;
        return 1;
    }
    lua_pushvalue(L, d->base + S_OPEN);
    lua_pushlstring(L, name, len);
    lua_createtable(L, 0, (int)n);
    for (i = 0; i < n; i++) {
        lua_pushlstring(L, attrs[2 * i], lens[2 * i]);
        lua_pushlstring(L, attrs[2 * i + 1], lens[2 * i + 1]);
        lua_rawset(L, -3);
    }
    return call(d, 2);
}

static int on_text(void *ud, const char *text, size_t len)
{
    struct door *d = ud;
    lua_State   *L = d->L;

    if ((d->has_only && d->depth == 0) || lua_isnil(L, d->base + S_TEXT)) {
        return 0;
    }
    lua_pushvalue(L, d->base + S_TEXT);
    lua_pushlstring(L, text, len);
    return call(d, 1);
}

static int on_close(void *ud, const char *name, size_t len)
{
    struct door *d = ud;
    lua_State   *L = d->L;

    if (!wanted(d, name, len)) {
        return 0;
    }
    d->depth--;
    if (lua_isnil(L, d->base + S_CLOSE)) {
        return 0;
    }
    lua_pushvalue(L, d->base + S_CLOSE);
    lua_pushlstring(L, name, len);
    return call(d, 1);
}

/* A handler's field: a function, or nothing. */
static void field_fn(lua_State *L, int h, const char *key)
{
    lua_getfield(L, h, key);
    if (!lua_isnil(L, -1) && !lua_isfunction(L, -1)) {
        luaL_error(L, "xml.parse: %s is not a function", key);
    }
}

static int l_parse(lua_State *L)
{
    struct xml_kit_ns      ns[XML_KIT_MAX_NS];
    struct xml_kit_handler h;
    struct xml_kit_error   err;
    struct door            d;
    const char            *bytes;
    size_t                 len, nns = 0;
    int                    hidx, r;

    if (lua_type(L, 1) == LUA_TSTRING) {
        bytes = lua_tolstring(L, 1, &len);
        hidx = 2;
    } else {
        uintptr_t at = (uintptr_t)luaL_checkinteger(L, 1);
        lua_Integer n = luaL_checkinteger(L, 2);

        if (at == 0 || n < 0) {
            return luaL_error(L, "xml.parse: needs a mapped region and a length");
        }
        bytes = (const char *)at;
        len = (size_t)n;
        hidx = 3;
    }
    luaL_checktype(L, hidx, LUA_TTABLE);
    lua_settop(L, hidx);

    /*
     * The prefixes, pointing into strings the handler table holds - which
     * stays on the stack, so they stay alive for the whole parse.
     */
    lua_getfield(L, hidx, "ns");
    if (lua_istable(L, -1)) {
        lua_pushnil(L);
        while (lua_next(L, -2) != 0) {
            if (lua_type(L, -2) != LUA_TSTRING || lua_type(L, -1) != LUA_TSTRING) {
                return luaL_error(L, "xml.parse: ns maps a URI to a prefix, both strings");
            }
            if (nns == XML_KIT_MAX_NS) {
                return luaL_error(L, "xml.parse: more than %d prefixes", XML_KIT_MAX_NS);
            }
            ns[nns].uri = lua_tolstring(L, -2, &ns[nns].uri_len);
            ns[nns].prefix = lua_tolstring(L, -1, &ns[nns].prefix_len);
            nns++;
            lua_pop(L, 1);
        }
    } else if (!lua_isnil(L, -1)) {
        return luaL_error(L, "xml.parse: ns is not a table");
    }
    lua_pop(L, 1);

    d.L = L;
    d.base = lua_gettop(L);
    field_fn(L, hidx, "open");
    field_fn(L, hidx, "text");
    field_fn(L, hidx, "close");
    lua_getfield(L, hidx, "only");
    d.has_only = lua_istable(L, -1);
    if (!d.has_only && !lua_isnil(L, -1)) {
        return luaL_error(L, "xml.parse: only is not a table");
    }
    lua_pushnil(L);                         /* S_ERROR */
    d.depth = 0;
    d.failed = 0;

    h.ud = &d;
    h.open = on_open;
    h.text = on_text;
    h.close = on_close;

    r = xml_kit_parse(bytes, len, ns, nns, &h, &err);

    if (d.failed) {
        lua_pushvalue(L, d.base + S_ERROR);
        return lua_error(L);
    }
    if (r == XML_KIT_OK) {
        lua_pushboolean(L, 1);
        return 1;
    }
    lua_pushnil(L);
    if (r == XML_KIT_MALFORMED) {
        lua_pushfstring(L, "line %d, column %d: %s", (int)err.line, (int)err.column,
                        err.message ? err.message : "not XML");
    } else {
        lua_pushstring(L, err.message ? err.message : "not read");
    }
    return 2;
}

void kosmos_xml_kit(lua_State *L)
{
    static const luaL_Reg functions[] = {
        { "parse", l_parse },
        { NULL, NULL },
    };

    luaL_newlib(L, functions);
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SVG Kit's Lua door, `use("/Kosmos/Kits/svg")`, over `svg_core.c`.
 *
 *   local svg = use("/Kosmos/Kits/svg")
 *
 *   local pic, why = svg.parse(bytes)       a file read; nil and why not
 *   local pic, why = svg.parse(at, length)  the same from a mapped region
 *   local w, h = pic:size()                 the size the file asks for
 *   pic:draw(surface, x, y, w, h, colour)   drawn over a surface, fitted to
 *                                           the box; true, or nil and why
 *   local s, why = pic:surface(w, h, colour)    a new, clear surface of it
 *   local names = pic:skipped()             what the file used that was left
 *                                           out: { "text", "filter" }
 *   pic:free()                              given back now, not when collected
 *
 * `colour` is what `currentColor` means, 0xAARRGGBB, and black when it is not
 * given. A picture is read once and may be drawn at any number of sizes.
 */

#include <stddef.h>
#include <stdint.h>

#include "lua.h"
#include "lauxlib.h"

#include "kits/gfx/gfx_draw.h"
#include "svg_core.h"

#define SVG_MT "kosmos.svg"
#define BLACK  0xff000000

static struct svg *check_svg(lua_State *L)
{
    struct svg *svg = *(struct svg **)luaL_checkudata(L, 1, SVG_MT);

    if (svg == NULL) luaL_error(L, "svg: the picture no longer exists");
    return svg;
}

static int l_parse(lua_State *L)
{
    struct svg **box;
    struct svg_error err;
    const char *bytes;
    size_t len;
    int why;

    if (lua_type(L, 1) == LUA_TSTRING) {
        bytes = lua_tolstring(L, 1, &len);
    } else {
        uintptr_t at = (uintptr_t)luaL_checkinteger(L, 1);
        lua_Integer n = luaL_checkinteger(L, 2);

        if (at == 0 || n < 0) {
            return luaL_error(L, "svg.parse: needs a mapped region and a length");
        }

        bytes = (const char *)at;
        len = (size_t)n;
    }

    /* The userdata first, so an error of Lua's cannot lose the picture. */
    box = lua_newuserdatauv(L, sizeof *box, 0);
    *box = NULL;
    luaL_setmetatable(L, SVG_MT);
    why = svg_parse(bytes, len, box, &err);

    if (why == SVG_OK) return 1;

    lua_pushnil(L);

    if (err.line > 0) {
        lua_pushfstring(L, "line %d, column %d: %s", (int)err.line,
                        (int)err.column, err.message);
    } else {
        lua_pushstring(L, err.message);
    }

    return 2;
}

static int l_free(lua_State *L)
{
    struct svg **box = luaL_checkudata(L, 1, SVG_MT);

    svg_free(*box);
    *box = NULL;
    return 0;
}

static int l_size(lua_State *L)
{
    float w, h;

    svg_size(check_svg(L), &w, &h);
    lua_pushnumber(L, (lua_Number)w);
    lua_pushnumber(L, (lua_Number)h);
    return 2;
}

static int l_skipped(lua_State *L)
{
    uint32_t skipped = svg_skipped(check_svg(L));
    lua_Integer n = 0;

    lua_newtable(L);

    for (unsigned bit = 0; bit < SVG_SKIP_COUNT; bit++) {
        if ((skipped >> bit & 1u) == 0) continue;

        lua_pushstring(L, svg_skip_name(bit));
        lua_rawseti(L, -2, ++n);
    }

    return 1;
}

/* Nil and a sentence for a drawing that stopped. */
static int stopped(lua_State *L, int why)
{
    lua_pushnil(L);
    lua_pushstring(L, why == SVG_MEMORY ? "no memory to draw it"
                                        : "it takes too much work to draw");
    return 2;
}

static int l_draw(lua_State *L)
{
    const struct svg *svg = check_svg(L);
    unsigned w, h, pitch;
    uint32_t *pixels = kosmos_surface_pixels(L, 2, &w, &h, &pitch);
    struct svg_place place = {
        (float)luaL_checknumber(L, 3), (float)luaL_checknumber(L, 4),
        (float)luaL_checknumber(L, 5), (float)luaL_checknumber(L, 6),
        (uint32_t)luaL_optinteger(L, 7, BLACK)
    };
    int why = svg_draw(svg, pixels, pitch, w, h, &place);

    if (why != SVG_OK) return stopped(L, why);

    lua_pushboolean(L, 1);
    return 1;
}

static int l_surface(lua_State *L)
{
    const struct svg *svg = check_svg(L);
    lua_Integer w = luaL_checkinteger(L, 2), h = luaL_checkinteger(L, 3);
    struct svg_place place = { 0, 0, (float)w, (float)h,
                               (uint32_t)luaL_optinteger(L, 4, BLACK) };
    uint32_t *pixels;
    unsigned pitch;
    size_t pages;
    int why;

    if (w < 1 || h < 1 || w > 16384 || h > 16384) {
        return luaL_error(L, "svg: a surface is 1 to 16384 each way");
    }

    pixels = gfx_surface_map((unsigned)w, (unsigned)h, &pitch, &pages);
    if (pixels == NULL) return stopped(L, SVG_MEMORY);

    /* The surface owns the pages from here, whatever the drawing says. */
    gfx_surface_new(L, pixels, (unsigned)w, (unsigned)h, pitch, pages);
    why = svg_draw(svg, pixels, pitch, (unsigned)w, (unsigned)h, &place);
    return why == SVG_OK ? 1 : stopped(L, why);
}

void kosmos_svg_kit(lua_State *L);

void kosmos_svg_kit(lua_State *L)
{
    static const luaL_Reg methods[] = {
        { "size", l_size },
        { "skipped", l_skipped },
        { "draw", l_draw },
        { "surface", l_surface },
        { "free", l_free },
        { "__gc", l_free },
        { NULL, NULL },
    };
    static const luaL_Reg functions[] = {
        { "parse", l_parse },
        { NULL, NULL },
    };

    if (luaL_newmetatable(L, SVG_MT)) {
        luaL_setfuncs(L, methods, 0);
        lua_pushvalue(L, -1);
        lua_setfield(L, -2, "__index");
    }

    lua_pop(L, 1);
    luaL_newlib(L, functions);
}

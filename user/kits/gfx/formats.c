/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `gfx.gif`, `gfx.webp` and `gfx.picture`: the Lua doors to the decoders
 * that came after PNG and JPEG (`docs/pictures.md`).
 *
 *   gfx.gif(bytes)  or  gfx.gif(address, length)      -- the first frame
 *   gfx.webp(bytes) or  gfx.webp(address, length)
 *   gfx.picture(bytes) or gfx.picture(address, length) -- -> surface, kind
 *
 * Each returns a `gfx.surface` in exactly the layout `gfx.png` returns, so
 * everything that draws a picture draws these without knowing where they
 * came from. They sit on the `gfx` table beside `gfx.png` and `gfx.jpeg`
 * for the reason `jpeg.c` gives: whoever opens a picture should not have to
 * know which format lives where.
 *
 * **`gfx.picture` tells the format by the first bytes**, never by a name,
 * and answers the kind as a second value - "png", "jpeg", "gif" or "webp".
 * It is for bytes whose name cannot be trusted or does not exist: a mail's
 * attachment, a page's picture, a song's cover. `pictures.lua` still
 * chooses by the name, because a name is what a file has.
 *
 * **The decoders are not here.** GIF is `gfx_gif_decode_into` in
 * `picture_decode.c` (stb_image), WebP `gfx_webp_decode_into` in
 * `webp_decode.c` (libwebp); what is left here is reading the arguments,
 * and the surface `png.c` lands every picture in.
 */

#include <stddef.h>
#include <stdint.h>

#include "lua.h"
#include "lauxlib.h"

#include "gfx_draw.h"
#include "picture_decode.h"

/*
 * The bytes, as a Lua string or as an address and a length - the second
 * so that a photograph read into a region never becomes a Lua string
 * (`jpeg.c` says why at length).
 */
static const unsigned char *bytes_of(lua_State *L, size_t *length)
{
    if (lua_type(L, 1) == LUA_TNUMBER) {
        *length = (size_t)luaL_checkinteger(L, 2);
        return (const unsigned char *)(uintptr_t)luaL_checkinteger(L, 1);
    }

    return (const unsigned char *)luaL_checklstring(L, 1, length);
}

static int l_gif(lua_State *L)
{
    size_t length = 0;
    const unsigned char *data = bytes_of(L, &length);
    struct gfx_picture_landing r = { NULL, 0, 0 };
    unsigned w = 0, h = 0;
    const char *why = NULL;
    int result;

    result = gfx_gif_decode_into(data, length, gfx_surface_room, &r,
                                 &w, &h, &why);
    return gfx_picture_push(L, result, &r, w, h, "gif", why);
}

static int l_webp(lua_State *L)
{
    size_t length = 0;
    const unsigned char *data = bytes_of(L, &length);
    struct gfx_picture_landing r = { NULL, 0, 0 };
    unsigned w = 0, h = 0;
    const char *why = NULL;
    int result;

    result = gfx_webp_decode_into(data, length, gfx_surface_room, &r,
                                  &w, &h, &why);
    return gfx_picture_push(L, result, &r, w, h, "webp", why);
}

static int l_picture(lua_State *L)
{
    size_t length = 0;
    const unsigned char *data = bytes_of(L, &length);
    struct gfx_picture_landing r = { NULL, 0, 0 };
    unsigned w = 0, h = 0;
    const char *why = NULL;
    const char *kind = NULL;
    int result;

    result = gfx_picture_decode_into(data, length, gfx_surface_room, &r,
                                     &w, &h, &why, &kind);

    /* Raises on failure, with the format's name in front when there is
     * one; on success leaves the surface, and the kind goes after it. */
    gfx_picture_push(L, result, &r, w, h, kind ? kind : "picture", why);
    lua_pushstring(L, kind);
    return 2;
}

void kosmos_formats_open(lua_State *L)
{
    /* Into the `gfx` table, which is on the stack. */
    lua_pushcfunction(L, l_gif);
    lua_setfield(L, -2, "gif");
    lua_pushcfunction(L, l_webp);
    lua_setfield(L, -2, "webp");
    lua_pushcfunction(L, l_picture);
    lua_setfield(L, -2, "picture");
}

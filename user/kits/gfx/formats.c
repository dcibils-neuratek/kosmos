/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `gfx.gif`, `gfx.webp` and `gfx.picture`: the Lua doors to the decoders
 * that came after PNG and JPEG (`docs/pictures.md`).
 *
 *   gfx.gif(bytes)  or  gfx.gif(address, length)      -- the first frame
 *   gfx.webp(bytes) or  gfx.webp(address, length)
 *   gfx.picture(bytes) or gfx.picture(address, length) -- -> surface, kind
 *   gfx.exif(bytes)  or  gfx.exif(address, length)     -- -> facts, or nil, why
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

#include "exif.h"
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

/*
 * **`gfx.exif`**: what a photograph says about itself (`exif.h`), from the
 * first bytes of a JPEG - 128 KB holds the segment in every file a camera
 * writes - as a table of plain values, the strings as they were written and
 * the rationals as numbers. Absent facts are absent keys. Nil and why when
 * the EXIF is broken; an empty table when there is none, which is the
 * common case and not a failure.
 *
 *   orientation      1 to 8 (absent when the picture says nothing)
 *   orientation_at   where its two bytes are, for rewriting it in place
 *   make model lens software
 *   taken            "YYYY:MM:DD HH:MM:SS"
 *   exposure         seconds;  exposure_num, exposure_den as written
 *   fnumber focal    numbers: 5.6, 23
 *   iso flash        flash is the tag's bits; flash & 1 is "it fired"
 *   colour           "sRGB" or "Uncalibrated"
 *   width height     as the camera wrote them
 *   lat lon          signed degrees; altitude in metres, negative below
 *   thumb_at thumb_bytes   the camera's own JPEG thumbnail
 *
 * The arithmetic from rationals to numbers is here, in the door, so the C
 * reader stays integers and the host test holds it to the bytes written.
 */
static void set_text(lua_State *L, const char *key, const char *value)
{
    if (value[0] == 0) return;
    lua_pushstring(L, value);
    lua_setfield(L, -2, key);
}

static void set_number(lua_State *L, const char *key, lua_Number value)
{
    lua_pushnumber(L, value);
    lua_setfield(L, -2, key);
}

static void set_integer(lua_State *L, const char *key, lua_Integer value)
{
    lua_pushinteger(L, value);
    lua_setfield(L, -2, key);
}

static int ratio(const struct gfx_exif_rational *r, lua_Number *out)
{
    if (r->den == 0) return 0;
    *out = (lua_Number)r->num / (lua_Number)r->den;
    return 1;
}

static int degrees(const struct gfx_exif_rational d[3], char ref, lua_Number *out)
{
    lua_Number a, b, c;

    if (!ratio(&d[0], &a) || !ratio(&d[1], &b) || !ratio(&d[2], &c)) return 0;

    *out = a + b / 60 + c / 3600;
    if (ref == 'S' || ref == 'W') *out = -*out;
    return 1;
}

static int l_exif(lua_State *L)
{
    size_t length = 0;
    const unsigned char *data = bytes_of(L, &length);
    struct gfx_exif x;
    const char *why = NULL;
    lua_Number v;
    int r = gfx_exif_read(data, length, &x, &why);

    if (r == GFX_EXIF_REFUSED) {
        lua_pushnil(L);
        lua_pushstring(L, why ? why : "broken EXIF");
        return 2;
    }

    lua_createtable(L, 0, 24);

    if (r == GFX_EXIF_NONE) return 1;

    if (x.orientation) {
        set_integer(L, "orientation", x.orientation);
        set_integer(L, "orientation_at", (lua_Integer)x.orientation_at);
        lua_pushboolean(L, x.big_endian);
        lua_setfield(L, -2, "big_endian");
    }

    set_text(L, "make", x.make);
    set_text(L, "model", x.model);
    set_text(L, "lens", x.lens);
    set_text(L, "software", x.software);
    set_text(L, "taken", x.taken);

    if (ratio(&x.exposure, &v)) {
        set_number(L, "exposure", v);
        set_integer(L, "exposure_num", x.exposure.num);
        set_integer(L, "exposure_den", x.exposure.den);
    }

    if (ratio(&x.fnumber, &v)) set_number(L, "fnumber", v);
    if (ratio(&x.focal, &v)) set_number(L, "focal", v);
    if (x.iso) set_integer(L, "iso", x.iso);
    if (x.flash >= 0) set_integer(L, "flash", x.flash);

    if (x.colour_space == 1) set_text(L, "colour", "sRGB");
    else if (x.colour_space == 0xffff) set_text(L, "colour", "Uncalibrated");

    if (x.width) set_integer(L, "width", x.width);
    if (x.height) set_integer(L, "height", x.height);

    if (x.has_place && degrees(x.lat, x.lat_ref, &v)) {
        set_number(L, "lat", v);
        if (degrees(x.lon, x.lon_ref, &v)) set_number(L, "lon", v);
    }

    if (x.has_altitude && ratio(&x.altitude, &v)) {
        set_number(L, "altitude", x.altitude_ref == 1 ? -v : v);
    }

    if (x.thumb_bytes) {
        set_integer(L, "thumb_at", (lua_Integer)x.thumb_at);
        set_integer(L, "thumb_bytes", (lua_Integer)x.thumb_bytes);
    }

    return 1;
}

/*
 * `gfx.exif_turn(address, length, orientation)`, or a string and an
 * orientation: `gfx_exif_turn`'s change as where, how many bytes go, and
 * the bytes that take their place; nil and why when it cannot be made.
 */
static int l_exif_turn(lua_State *L)
{
    size_t length = 0;
    const unsigned char *data = bytes_of(L, &length);
    unsigned orientation = (unsigned)luaL_checkinteger(L, lua_type(L, 1) == LUA_TNUMBER ? 3 : 2);
    struct gfx_exif_change change;
    const char *why = NULL;
    uint8_t *out = lua_newuserdatauv(L, GFX_EXIF_CHANGE_MOST, 0);

    if (gfx_exif_turn(data, length, orientation, &change, out, &why) < 0) {
        lua_pushnil(L);
        lua_pushstring(L, why);
        return 2;
    }

    lua_pushinteger(L, (lua_Integer)change.at);
    lua_pushinteger(L, (lua_Integer)change.remove);
    lua_pushlstring(L, (const char *)out, change.insert);
    return 3;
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
    lua_pushcfunction(L, l_exif);
    lua_setfield(L, -2, "exif");
    lua_pushcfunction(L, l_exif_turn);
    lua_setfield(L, -2, "exif_turn");
}

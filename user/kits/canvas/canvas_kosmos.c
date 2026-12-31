/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Canvas Kit's Lua door** (`docs/photoedit.md` P3),
 * `/Kosmos/Kits/canvas`: in no image but `media.elf`, beside the Picture
 * Kit, so Kosmos Paint and whatever places a `.paint` after it - Cut,
 * Photo Viewer's edits - stand on one door.
 *
 *   canvas.open(w, h, depth)            a document's pixels, 8 or 16 bits a
 *                                       channel; nil and why on refusal
 *   canvas.blend(name)                  a mode's number ("multiply"), or nil
 *   canvas.blend_name(n)                and back
 *   canvas.PIXELS, GROUP                an entry's kinds (`canvas.h`)
 *   canvas.VISIBLE, CLIP, MASK_ON, PASS_THROUGH    its flags
 *
 *   c:size()                            w, h, depth
 *   c:plane(id, channels [, fill])      a plane: 4 a layer's, 1 a mask's
 *   c:delete_plane(id)
 *   c:place(id, picture, x, y)          a Picture Kit picture laid into a
 *                                       plane, premultiplied, at its depth
 *   c:set(entries)                      the stack (`paintdoc.describe`):
 *                                       an array of { id, parent, kind,
 *                                       flags, blend, opacity (0-65535),
 *                                       plane, mask }, bottom to top
 *   c:focus(id)
 *   c:levels()                          how many pyramid levels have pixels
 *   c:render(surface, level, x, y, w, h [, dx, dy [, bare]])
 *                                       the composite of that rectangle of
 *                                       the level onto the surface at dx,
 *                                       dy, over a checkerboard
 *   c:thumb(id, surface)                one plane, shrunk to the surface
 *   c:tiles(id)                         full, uniform: its tiles that hold
 *                                       pixels
 *   c:write_layer(id, path)             the plane's `.tiles` file
 *   c:read_layer(id, path)              and back, into a new plane
 *   c:stats()                           the core's counts, as a table
 *   c:free()
 *
 * **The `.tiles` file** (`photoedit.md` 3, *The `.paint` document*) is a
 * declared shape, little-endian, read field by field and refused whole if
 * any field is wrong - a document can come from another machine:
 *
 *   header, 40 bytes: "KPTILES1", version 1, the document's w and h, the
 *     plane's bytes a channel (1 or 2) and channels (1 or 4), the tile's
 *     side (128), the number of entries, and two reserved words of 0
 *   entries, 24 bytes each: tx, ty, kind (1 uniform, 2 full), bytes (a full
 *     tile's deflated length, 0 for uniform), and a u64 - a uniform tile's
 *     pixel, or where a full tile's bytes begin
 *   then each full tile's pixels - the part of the tile inside the
 *     document, rows tight - deflated (raw DEFLATE, miniz's `tdefl`)
 *
 * An absent tile has no entry: a layer that is mostly empty is a small file.
 *
 * Single-threaded, as the core is: the render thread and its ring
 * (`photoedit.md` 4, *The busiest path*) are still to come, and `render`
 * runs in the caller's pass. Pixels never cross into Lua.
 */

#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "blendmode.h"
#include "brush_core.h"
#include "canvas_core.h"
#include "gfx_draw.h"
#include "miniz.h"
#include "picture_lua.h"
#include "storage.h"

#define CANVAS_MT "kosmos.canvas"
#define STROKE_MT "kosmos.canvas.stroke"
#define STROKE_DABS 2048           /* the most dabs one sample can make */
#define BAND CANVAS_TILE                  /* rows composited or placed at a time */
#define TILES_MAX ((uint64_t)1 << 32)     /* the most a .tiles file may be: 4 GB */

static const char MAGIC[8] = { 'K', 'P', 'T', 'I', 'L', 'E', 'S', '1' };
#define HEAD_BYTES 40u
#define ENTRY_BYTES 24u

struct plane_rec {
    uint32_t id;
    unsigned channels;
};

struct doc {
    struct canvas *c;
    unsigned w, h, depth;
    struct plane_rec *planes;
    unsigned nplanes, cap;
};

/* ---- the userdata -------------------------------------------------------- */

static struct doc *check_doc(lua_State *L, int i)
{
    struct doc *d = luaL_checkudata(L, i, CANVAS_MT);

    if (d->c == NULL) {
        luaL_error(L, "canvas: this document no longer exists");
    }

    return d;
}

static int fail(lua_State *L, const char *why)
{
    lua_pushnil(L);
    lua_pushstring(L, why);
    return 2;
}

static const char *said(int r)
{
    switch (r) {
    case CANVAS_NO_MEMORY: return "no memory";
    case CANVAS_BUSY:      return "an undo step still uses it";
    case CANVAS_BAD:       return "refused: not a plane, stack or rectangle the canvas has";
    default:               return "refused";
    }
}

static uint32_t check_u32(lua_State *L, int i)
{
    lua_Integer v = luaL_checkinteger(L, i);

    luaL_argcheck(L, v > 0 && v <= 0xffffffff, i, "an id is 1 to 4294967295");
    return (uint32_t)v;
}

static struct plane_rec *plane_find(struct doc *d, uint32_t id)
{
    for (unsigned i = 0; i < d->nplanes; i++) {
        if (d->planes[i].id == id) return &d->planes[i];
    }

    return NULL;
}

static int plane_remember(struct doc *d, uint32_t id, unsigned channels)
{
    if (d->nplanes == d->cap) {
        unsigned cap = d->cap ? d->cap * 2 : 16;
        struct plane_rec *p = realloc(d->planes, cap * sizeof *p);

        if (p == NULL) return CANVAS_NO_MEMORY;
        d->planes = p;
        d->cap = cap;
    }

    d->planes[d->nplanes].id = id;
    d->planes[d->nplanes].channels = channels;
    d->nplanes++;
    return CANVAS_OK;
}

/* A plane's pixel, in bytes: a mask is one 8-bit channel. */
static unsigned px_bytes(const struct doc *d, const struct plane_rec *p)
{
    return p->channels == 1 ? 1u : 4u * (d->depth / 8u);
}

static int l_open(lua_State *L)
{
    lua_Integer w = luaL_checkinteger(L, 1);
    lua_Integer h = luaL_checkinteger(L, 2);
    lua_Integer depth = luaL_optinteger(L, 3, 8);
    struct doc *d;

    if (w < 1 || h < 1 || w > 32768 || h > 32768) return fail(L, "a side is 1 to 32768 pixels");
    if (depth != 8 && depth != 16) return fail(L, "the depth is 8 or 16");

    d = lua_newuserdatauv(L, sizeof *d, 0);
    memset(d, 0, sizeof *d);
    luaL_setmetatable(L, CANVAS_MT);

    d->c = canvas_new((unsigned)w, (unsigned)h, (unsigned)depth);

    if (d->c == NULL) return fail(L, "no memory for the document");

    d->w = (unsigned)w;
    d->h = (unsigned)h;
    d->depth = (unsigned)depth;
    return 1;
}

static int l_free(lua_State *L)
{
    struct doc *d = luaL_checkudata(L, 1, CANVAS_MT);

    if (d->c != NULL) {
        canvas_free(d->c);
        d->c = NULL;
    }

    free(d->planes);
    d->planes = NULL;
    d->nplanes = d->cap = 0;
    return 0;
}

static int l_size(lua_State *L)
{
    struct doc *d = check_doc(L, 1);

    lua_pushinteger(L, d->w);
    lua_pushinteger(L, d->h);
    lua_pushinteger(L, d->depth);
    return 3;
}

static int l_plane(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    uint32_t id = check_u32(L, 2);
    lua_Integer channels = luaL_checkinteger(L, 3);
    lua_Integer fill = luaL_optinteger(L, 4, 255);
    int r;

    if (channels != 1 && channels != 4) return fail(L, "a plane has 1 or 4 channels");
    if (fill < 0 || fill > 255) return fail(L, "a mask's fill is 0 to 255");
    if (plane_find(d, id) != NULL) return fail(L, "the plane already exists");

    r = canvas_plane_new(d->c, id, (unsigned)channels, (uint8_t)fill);

    if (r == CANVAS_OK) r = plane_remember(d, id, (unsigned)channels);
    if (r != CANVAS_OK) return fail(L, said(r));

    lua_pushboolean(L, 1);
    return 1;
}

static int l_delete_plane(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    uint32_t id = check_u32(L, 2);
    struct plane_rec *p = plane_find(d, id);
    int r;

    if (p == NULL) return fail(L, "no such plane");

    r = canvas_plane_delete(d->c, id);

    if (r != CANVAS_OK) return fail(L, said(r));

    *p = d->planes[--d->nplanes];
    lua_pushboolean(L, 1);
    return 1;
}

/* ---- placing a picture --------------------------------------------------- */

/* One unpremultiplied channel `c` of alpha `a`, both 0 to `max`, premultiplied. */
static inline uint32_t premul(uint32_t c, uint32_t a, uint32_t max)
{
    return (c * a + max / 2) / max;
}

/*
 * One row of a picture into a plane's pixels at the document's depth:
 * straight to premultiplied, 8 to 16 bits by `* 257`, 16 to 8 by the
 * rounding `gfx_narrow16` uses. `opaque` takes an 8-bit picture's alpha as full.
 */
static void place_row(uint8_t *out, const uint8_t *in, unsigned w, unsigned from_depth,
                      unsigned to_depth, bool opaque)
{
    for (unsigned x = 0; x < w; x++) {
        uint32_t r, g, b, a;

        if (from_depth == 8) {
            uint32_t v;

            memcpy(&v, in + (size_t)x * 4, 4);
            a = opaque ? 255u : v >> 24;
            r = (v >> 16) & 0xff;
            g = (v >> 8) & 0xff;
            b = v & 0xff;

            if (to_depth == 8) {
                uint8_t *o = out + (size_t)x * 4;

                o[0] = (uint8_t)premul(r, a, 255);
                o[1] = (uint8_t)premul(g, a, 255);
                o[2] = (uint8_t)premul(b, a, 255);
                o[3] = (uint8_t)a;
                continue;
            }

            r *= 257; g *= 257; b *= 257; a *= 257;
        } else {
            uint16_t q[4];

            memcpy(q, in + (size_t)x * 8, 8);
            r = q[0]; g = q[1]; b = q[2]; a = q[3];
        }

        {
            uint16_t p16[4];

            p16[0] = (uint16_t)premul(r, a, 65535);
            p16[1] = (uint16_t)premul(g, a, 65535);
            p16[2] = (uint16_t)premul(b, a, 65535);
            p16[3] = (uint16_t)a;

            if (to_depth == 16) {
                memcpy(out + (size_t)x * 8, p16, 8);
            } else {
                gfx_narrow16(out + (size_t)x * 4, p16, 4);
            }
        }
    }
}

/* Whether every pixel's alpha is 0: a copy of the screen, whose top byte
 * means nothing. */
static bool no_alpha(const struct picture_held *pic)
{
    for (unsigned y = 0; y < pic->h; y++) {
        const uint32_t *row = (const uint32_t *)(const void *)
                              ((const uint8_t *)pic->rows + (size_t)y * pic->pitch);

        for (unsigned x = 0; x < pic->w; x++) {
            if (row[x] >> 24 != 0) return false;
        }
    }

    return true;
}

/* `cv:place(id, picture or surface, x, y)`: laid on a layer, from `x`, `y`. */
static int l_place(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    uint32_t id = check_u32(L, 2);
    struct picture_held *pic = luaL_testudata(L, 3, PICTURE_MT);
    struct picture_held lent = { .depth = 8 };
    bool opaque = false;
    lua_Integer x = luaL_optinteger(L, 4, 0);
    lua_Integer y = luaL_optinteger(L, 5, 0);
    struct plane_rec *p = plane_find(d, id);
    unsigned pxb;
    size_t pitch;
    uint8_t *band;
    int r = CANVAS_OK;

    if (p == NULL || p->channels != 4) return fail(L, "not a layer's plane");

    if (pic == NULL) {
        unsigned sp;

        lent.rows = (void *)kosmos_surface_pixels(L, 3, &lent.w, &lent.h, &sp);
        lent.pitch = sp;
        pic = &lent;
        opaque = no_alpha(pic);
    }

    if (pic->rows == NULL) return fail(L, "the picture no longer exists");
    if (x <= -(lua_Integer)pic->w || y <= -(lua_Integer)pic->h
        || x >= (lua_Integer)d->w || y >= (lua_Integer)d->h) {
        lua_pushboolean(L, 1);                  /* wholly outside: nothing to lay */
        return 1;
    }

    pxb = px_bytes(d, p);
    pitch = (size_t)pic->w * pxb;
    band = malloc(pitch * BAND);

    if (band == NULL) return fail(L, "no memory to place the picture");

    for (unsigned y0 = 0; y0 < pic->h && r == CANVAS_OK; y0 += BAND) {
        unsigned n = pic->h - y0 < BAND ? pic->h - y0 : BAND;

        for (unsigned k = 0; k < n; k++) {
            place_row(band + (size_t)k * pitch,
                      (const uint8_t *)pic->rows + (size_t)(y0 + k) * pic->pitch,
                      pic->w, pic->depth, d->depth, opaque);
        }

        r = canvas_put(d->c, id, (long)x, (long)y + (long)y0, pic->w, n, band, pitch);
    }

    free(band);

    if (r != CANVAS_OK) return fail(L, said(r));

    lua_pushboolean(L, 1);
    return 1;
}

/* ---- the stack ----------------------------------------------------------- */

static int field_u32(lua_State *L, int t, const char *key, uint32_t lo, uint32_t hi,
                     uint32_t *out, int required)
{
    int type = lua_getfield(L, t, key);
    int ok = 1;

    if (type == LUA_TNIL && !required) {
        *out = 0;
    } else if (!lua_isinteger(L, -1)) {
        ok = 0;
    } else {
        lua_Integer v = lua_tointeger(L, -1);

        if (v < (lua_Integer)lo || v > (lua_Integer)hi) ok = 0;
        else *out = (uint32_t)v;
    }

    lua_pop(L, 1);
    return ok;
}

static int l_set(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    lua_Integer n;
    struct canvas_entry *e;
    int r;

    luaL_checktype(L, 2, LUA_TTABLE);
    n = (lua_Integer)lua_rawlen(L, 2);

    if (n > 65536) return fail(L, "a stack is at most 65536 layers");

    e = calloc(n > 0 ? (size_t)n : 1, sizeof *e);

    if (e == NULL) return fail(L, "no memory for the stack");

    for (lua_Integer i = 0; i < n; i++) {
        struct canvas_entry *x = &e[i];
        int ok;

        lua_rawgeti(L, 2, i + 1);

        if (!lua_istable(L, -1)) {
            free(e);
            return fail(L, "an entry is a table");
        }

        ok = field_u32(L, -1, "id", 1, 0xffffffffu, &x->id, 1)
             && field_u32(L, -1, "parent", 0, 0xffffffffu, &x->parent, 0)
             && field_u32(L, -1, "kind", CANVAS_PIXELS, CANVAS_GROUP, &x->kind, 1)
             && field_u32(L, -1, "flags", 0, 0xf, &x->flags, 0)
             && field_u32(L, -1, "blend", 0, GFX_BLEND_MODES - 1, &x->blend, 0)
             && field_u32(L, -1, "opacity", 0, 65535, &x->opacity, 1)
             && field_u32(L, -1, "plane", 0, 0xffffffffu, &x->plane, 0)
             && field_u32(L, -1, "mask", 0, 0xffffffffu, &x->mask, 0);
        lua_pop(L, 1);

        if (!ok) {
            free(e);
            lua_pushnil(L);
            lua_pushfstring(L, "entry %d: a field is missing or out of range", (int)(i + 1));
            return 2;
        }
    }

    r = canvas_set(d->c, e, (unsigned)n);
    free(e);

    if (r != CANVAS_OK) return fail(L, said(r));

    lua_pushboolean(L, 1);
    return 1;
}

static int l_focus(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    lua_Integer id = luaL_optinteger(L, 2, 0);

    luaL_argcheck(L, id >= 0 && id <= 0xffffffff, 2, "an entry's id, or 0");
    lua_pushboolean(L, canvas_focus(d->c, (uint32_t)id) == CANVAS_OK);
    return 1;
}

static int l_levels(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    unsigned l = 1, w = d->w, h = d->h;

    while (l < CANVAS_LEVELS && (w > 1 || h > 1)) {
        w = (w + 1) / 2;
        h = (h + 1) / 2;
        l++;
    }

    lua_pushinteger(L, l);
    return 1;
}

/* ---- the view ------------------------------------------------------------ */

/* The checkerboard under what is transparent: 8-pixel squares, two greys. */
static inline uint32_t checker(long x, long y)
{
    return (((x >> 3) ^ (y >> 3)) & 1) ? 0xd6u : 0xf2u;
}

/*
 * A premultiplied 16-bit pixel over the checkerboard, as the surface's
 * opaque `0xAARRGGBB`: `c + bg * (1 - a)`, then narrowed.
 */
static inline uint32_t over_checker(const uint16_t *p, uint32_t bg)
{
    uint32_t inv = 65535u - p[3];
    uint32_t b16 = bg * 257u;
    uint32_t c[3];

    for (int k = 0; k < 3; k++) {
        uint32_t v = p[k] + (b16 * inv + 32767u) / 65535u;

        c[k] = (v * 255u + 32767u) / 65535u;
    }

    return 0xff000000u | c[0] << 16 | c[1] << 8 | c[2];
}

/* A premultiplied 16-bit pixel as straight `0xAARRGGBB`. */
static inline uint32_t straight(const uint16_t *p)
{
    uint32_t a = p[3], out = (a * 255u + 32767u) / 65535u << 24;

    for (int k = 0; k < 3 && a > 0; k++) {
        uint32_t c = (p[k] * 255u + a / 2) / a;

        out |= (c > 255u ? 255u : c) << (16 - 8 * k);
    }

    return out;
}

/*
 * `cv:render(surface, level, x, y, w, h, dx, dy, bare)`: a part of a level
 * composed into the surface at `dx`, `dy`, over the checkerboard, or with
 * its own transparency when `bare`.
 */
static int l_render(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    unsigned sw, sh, spitch;
    uint32_t *dst = kosmos_surface_pixels(L, 2, &sw, &sh, &spitch);
    lua_Integer level = luaL_checkinteger(L, 3);
    lua_Integer x = luaL_checkinteger(L, 4);
    lua_Integer y = luaL_checkinteger(L, 5);
    lua_Integer w = luaL_checkinteger(L, 6);
    lua_Integer h = luaL_checkinteger(L, 7);
    lua_Integer dx = luaL_optinteger(L, 8, 0);
    lua_Integer dy = luaL_optinteger(L, 9, 0);
    bool bare = lua_toboolean(L, 10);
    uint16_t *band;
    int r = CANVAS_OK;

    if (level < 0 || level >= (lua_Integer)CANVAS_LEVELS) return fail(L, "no such level");

    /* Cut to the surface. */
    if (dx < 0) { x -= dx; w += dx; dx = 0; }
    if (dy < 0) { y -= dy; h += dy; dy = 0; }
    if (dx + w > (lua_Integer)sw) w = (lua_Integer)sw - dx;
    if (dy + h > (lua_Integer)sh) h = (lua_Integer)sh - dy;

    if (w <= 0 || h <= 0) {
        lua_pushboolean(L, 1);
        return 1;
    }

    band = malloc((size_t)w * BAND * 8);

    if (band == NULL) return fail(L, "no memory to compose");

    for (lua_Integer y0 = 0; y0 < h && r == CANVAS_OK; y0 += BAND) {
        unsigned n = (unsigned)(h - y0 < BAND ? h - y0 : BAND);

        r = canvas_render(d->c, (unsigned)level, (long)x, (long)(y + y0), (unsigned)w, n,
                          band, (size_t)w);

        for (unsigned k = 0; k < n && r == CANVAS_OK; k++) {
            uint32_t *o = (uint32_t *)((uint8_t *)dst + (size_t)(dy + y0 + k) * spitch) + dx;
            const uint16_t *s = band + (size_t)k * (size_t)w * 4;
            long cy = (long)(dy + y0 + k);

            for (lua_Integer i = 0; i < w; i++) {
                o[i] = bare ? straight(s + i * 4)
                            : over_checker(s + i * 4, checker((long)(dx + i), cy));
            }
        }
    }

    free(band);

    if (r != CANVAS_OK) return fail(L, said(r));

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * One plane shrunk to the surface, nearest pixel, over the checkerboard -
 * the layers panel's thumbnail. A mask is shown as grey. Reads one row of
 * level 0 for each row of the thumbnail.
 */
static int l_thumb(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    uint32_t id = check_u32(L, 2);
    unsigned sw, sh, spitch;
    uint32_t *dst = kosmos_surface_pixels(L, 3, &sw, &sh, &spitch);
    struct plane_rec *p = plane_find(d, id);
    unsigned pxb;
    uint8_t *row;

    if (p == NULL) return fail(L, "no such plane");

    pxb = px_bytes(d, p);
    row = malloc((size_t)d->w * pxb);

    if (row == NULL) return fail(L, "no memory for the thumbnail");

    for (unsigned ty = 0; ty < sh; ty++) {
        unsigned yy = (unsigned)(((uint64_t)ty * d->h + d->h / (2 * sh)) / sh);
        uint32_t *o = (uint32_t *)((uint8_t *)dst + (size_t)ty * spitch);

        if (yy >= d->h) yy = d->h - 1;

        if (canvas_get(d->c, id, 0, (long)yy, d->w, 1, row, (size_t)d->w * pxb) != CANVAS_OK) {
            free(row);
            return fail(L, "couldn't read the plane");
        }

        for (unsigned tx = 0; tx < sw; tx++) {
            unsigned xx = (unsigned)(((uint64_t)tx * d->w + d->w / (2 * sw)) / sw);
            uint16_t px[4];

            if (xx >= d->w) xx = d->w - 1;

            if (p->channels == 1) {
                uint8_t m = row[xx];

                o[tx] = 0xff000000u | (uint32_t)m << 16 | (uint32_t)m << 8 | m;
                continue;
            }

            if (d->depth == 16) memcpy(px, row + (size_t)xx * 8, 8);
            else gfx_widen8(px, row + (size_t)xx * 4, 4);

            o[tx] = over_checker(px, checker(tx, ty));
        }
    }

    free(row);
    lua_pushboolean(L, 1);
    return 1;
}

static void tile_box(const struct doc *d, unsigned tx, unsigned ty, unsigned *w, unsigned *h)
{
    unsigned x = tx * CANVAS_TILE, y = ty * CANVAS_TILE;

    *w = d->w - x < CANVAS_TILE ? d->w - x : CANVAS_TILE;
    *h = d->h - y < CANVAS_TILE ? d->h - y : CANVAS_TILE;
}

static int l_tiles(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    uint32_t id = check_u32(L, 2);
    unsigned full = 0, uniform = 0;
    unsigned tw = (d->w + CANVAS_TILE - 1) / CANVAS_TILE;
    unsigned th = (d->h + CANVAS_TILE - 1) / CANVAS_TILE;

    if (plane_find(d, id) == NULL) return fail(L, "no such plane");

    for (unsigned ty = 0; ty < th; ty++) {
        for (unsigned tx = 0; tx < tw; tx++) {
            int k = canvas_tile_kind(d->c, id, (long)tx, (long)ty);

            if (k == CANVAS_FULL) full++;
            else if (k == CANVAS_UNIFORM) uniform++;
        }
    }

    lua_pushinteger(L, full);
    lua_pushinteger(L, uniform);
    return 2;
}

/* ---- the .tiles file ----------------------------------------------------- */

static void put32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

static void put64(uint8_t *p, uint64_t v)
{
    put32(p, (uint32_t)v);
    put32(p + 4, (uint32_t)(v >> 32));
}

static uint32_t get32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static uint64_t get64(const uint8_t *p)
{
    return (uint64_t)get32(p) | (uint64_t)get32(p + 4) << 32;
}

/* Bytes to the file at `*at`, through the Storage Kit, a megabyte at a time. */
static int write_at(const char *path, uint64_t *at, const void *bytes, size_t n, int first)
{
    const uint8_t *b = bytes;

    while (n > 0) {
        size_t piece = n > (1u << 20) ? (1u << 20) : n;
        unsigned how = first ? (STORAGE_CREATE | STORAGE_CUT) : 0;
        long put = storage_write(path, *at, b, piece, how);

        if (put != (long)piece) return 0;

        first = 0;
        *at += piece;
        b += piece;
        n -= piece;
    }

    return 1;
}

static int l_write_layer(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    uint32_t id = check_u32(L, 2);
    const char *path = luaL_checkstring(L, 3);
    struct plane_rec *p = plane_find(d, id);
    unsigned tw = (d->w + CANVAS_TILE - 1) / CANVAS_TILE;
    unsigned th = (d->h + CANVAS_TILE - 1) / CANVAS_TILE;
    unsigned pxb, count = 0, i = 0;
    uint8_t *index = NULL, *raw = NULL, *packed = NULL;
    tdefl_compressor *z = NULL;
    size_t raw_n, packed_cap;
    uint64_t at = 0;
    uint8_t head[HEAD_BYTES];
    const char *why = NULL;

    if (p == NULL) return fail(L, "no such plane");

    pxb = px_bytes(d, p);

    for (unsigned ty = 0; ty < th; ty++) {
        for (unsigned tx = 0; tx < tw; tx++) {
            if (canvas_tile_kind(d->c, id, (long)tx, (long)ty) != CANVAS_ABSENT) count++;
        }
    }

    raw_n = (size_t)CANVAS_TILE * CANVAS_TILE * pxb;
    packed_cap = raw_n + raw_n / 8 + 1024;         /* stored blocks, at worst */
    index = calloc(count ? count : 1, ENTRY_BYTES);
    raw = malloc(raw_n);
    packed = malloc(packed_cap);
    z = malloc(sizeof *z);

    if (index == NULL || raw == NULL || packed == NULL || z == NULL) {
        why = "no memory to write the layer";
        goto done;
    }

    memcpy(head, MAGIC, 8);
    put32(head + 8, 1);
    put32(head + 12, d->w);
    put32(head + 16, d->h);
    put32(head + 20, p->channels == 1 ? 1 : d->depth / 8);
    put32(head + 24, p->channels);
    put32(head + 28, CANVAS_TILE);
    put32(head + 32, count);
    put32(head + 36, 0);


    /*
     * The header and an index of noughts first, which makes the file; then
     * the tiles; then the index over the noughts. A file cut short by a
     * crash has entries of kind 0, and is refused when it is read rather
     * than half-read.
     */
    if (!write_at(path, &at, head, HEAD_BYTES, 1)
        || (count > 0 && !write_at(path, &at, index, (size_t)count * ENTRY_BYTES, 0))) {
        why = "couldn't write the file";
        goto done;
    }

    for (unsigned ty = 0; ty < th && why == NULL; ty++) {
        for (unsigned tx = 0; tx < tw && why == NULL; tx++) {
            int k = canvas_tile_kind(d->c, id, (long)tx, (long)ty);
            uint8_t *e;
            unsigned bw, bh;

            if (k == CANVAS_ABSENT) continue;

            e = index + (size_t)i++ * ENTRY_BYTES;
            tile_box(d, tx, ty, &bw, &bh);
            put32(e, tx);
            put32(e + 4, ty);

            if (canvas_get(d->c, id, (long)tx * CANVAS_TILE, (long)ty * CANVAS_TILE, bw, bh,
                           raw, (size_t)bw * pxb) != CANVAS_OK) {
                why = "couldn't read the plane";
                break;
            }

            if (k == CANVAS_UNIFORM) {
                uint64_t v = 0;

                memcpy(&v, raw, pxb);
                put32(e + 8, 1);
                put32(e + 12, 0);
                put64(e + 16, v);
                continue;
            }

            {
                size_t in = (size_t)bw * bh * pxb, out = packed_cap;
                mz_uint flags = tdefl_create_comp_flags_from_zip_params(6, -MZ_DEFAULT_WINDOW_BITS,
                                                                        MZ_DEFAULT_STRATEGY);

                if (tdefl_init(z, NULL, NULL, (int)flags) != TDEFL_STATUS_OKAY
                    || tdefl_compress(z, raw, &in, packed, &out, TDEFL_FINISH) != TDEFL_STATUS_DONE) {
                    why = "couldn't deflate a tile";
                    break;
                }

                put32(e + 8, 2);
                put32(e + 12, (uint32_t)out);
                put64(e + 16, at);

                if (!write_at(path, &at, packed, out, 0)) {
                    why = "couldn't write the file";
                }
            }
        }
    }

    if (why == NULL && count > 0) {
        uint64_t h0 = HEAD_BYTES;

        if (!write_at(path, &h0, index, (size_t)count * ENTRY_BYTES, 0)) {
            why = "couldn't write the file";
        }
    }

done:
    free(index);
    free(raw);
    free(packed);
    free(z);

    if (why != NULL) return fail(L, why);

    lua_pushinteger(L, (lua_Integer)at);
    return 1;
}

/* A `.tiles` file into plane `id`, made for it; every field checked first. */
static int l_read_layer(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    uint32_t id = check_u32(L, 2);
    const char *path = luaL_checkstring(L, 3);
    size_t n = 0;
    const char *why = NULL;
    uint8_t *bytes, *raw = NULL;
    unsigned bpc, channels, count, pxb, tw, th;
    struct plane_rec rec;
    int made = 0;

    if (plane_find(d, id) != NULL) return fail(L, "the plane already exists");

    bytes = picture_file_read(path, TILES_MAX, &n, &why);

    if (bytes == NULL) return fail(L, why);

    if (n < HEAD_BYTES || memcmp(bytes, MAGIC, 8) != 0) { why = "not a layer's tiles"; goto done; }
    if (get32(bytes + 8) != 1) { why = "Kosmos can't read this version of the "
                                       "tiles"; goto done; }
    if (get32(bytes + 12) != d->w || get32(bytes + 16) != d->h) {
        why = "the tiles belong to a document of another size";
        goto done;
    }

    bpc = get32(bytes + 20);
    channels = get32(bytes + 24);
    count = get32(bytes + 32);

    if (!((channels == 4 && bpc == d->depth / 8) || (channels == 1 && bpc == 1))) {
        why = "the tiles have another depth";
        goto done;
    }

    if (get32(bytes + 28) != CANVAS_TILE || get32(bytes + 36) != 0) {
        why = "not a layer's tiles";
        goto done;
    }

    tw = (d->w + CANVAS_TILE - 1) / CANVAS_TILE;
    th = (d->h + CANVAS_TILE - 1) / CANVAS_TILE;

    if ((uint64_t)count > (uint64_t)tw * th
        || HEAD_BYTES + (uint64_t)count * ENTRY_BYTES > n) {
        why = "the index is larger than the file";
        goto done;
    }

    rec.id = id;
    rec.channels = channels;
    pxb = px_bytes(d, &rec);
    raw = malloc((size_t)CANVAS_TILE * CANVAS_TILE * pxb);

    if (raw == NULL) { why = "no memory to read the layer"; goto done; }

    if (canvas_plane_new(d->c, id, channels, channels == 1 ? 255 : 0) != CANVAS_OK) {
        why = "no memory for the plane";
        goto done;
    }

    made = 1;

    for (unsigned i = 0; i < count && why == NULL; i++) {
        const uint8_t *e = bytes + HEAD_BYTES + (size_t)i * ENTRY_BYTES;
        uint32_t tx = get32(e), ty = get32(e + 4), kind = get32(e + 8), len = get32(e + 12);
        uint64_t v = get64(e + 16);
        unsigned bw, bh;
        int r;

        if (tx >= tw || ty >= th) { why = "a tile outside the document"; break; }

        tile_box(d, tx, ty, &bw, &bh);

        if (kind == 1) {
            if (len != 0 || (pxb < 8 && (v >> (pxb * 8)) != 0)) { why = "not a tile"; break; }
            r = canvas_fill(d->c, id, (long)tx * CANVAS_TILE, (long)ty * CANVAS_TILE, bw, bh, &v);
        } else if (kind == 2) {
            size_t want = (size_t)bw * bh * pxb, got;

            if (v < HEAD_BYTES + (uint64_t)count * ENTRY_BYTES || v > n || len > n - v) {
                why = "a tile's bytes are outside the file";
                break;
            }

            got = tinfl_decompress_mem_to_mem(raw, want, bytes + v, len, 0);

            if (got != want) { why = "a tile does not inflate to its size"; break; }

            r = canvas_put(d->c, id, (long)tx * CANVAS_TILE, (long)ty * CANVAS_TILE, bw, bh,
                           raw, (size_t)bw * pxb);
        } else {
            why = "Kosmos can't read this kind of tile";
            break;
        }

        if (r != CANVAS_OK) why = said(r);
    }

    if (why == NULL && plane_remember(d, id, channels) != CANVAS_OK) why = "no memory";

done:
    if (why != NULL && made) canvas_plane_delete(d->c, id);

    free(raw);
    free(bytes);

    if (why != NULL) return fail(L, why);

    lua_pushboolean(L, 1);
    return 1;
}

static int l_stats(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    struct canvas_stats s;

    canvas_stats(d->c, &s);
    lua_createtable(L, 0, 8);
    lua_pushinteger(L, (lua_Integer)s.resident);    lua_setfield(L, -2, "resident");
    lua_pushinteger(L, (lua_Integer)s.budget);      lua_setfield(L, -2, "budget");
    lua_pushinteger(L, s.full);                     lua_setfield(L, -2, "full");
    lua_pushinteger(L, s.uniform);                  lua_setfield(L, -2, "uniform");
    lua_pushinteger(L, s.spilled);                  lua_setfield(L, -2, "spilled");
    lua_pushinteger(L, s.cache_drops);              lua_setfield(L, -2, "cache_drops");
    lua_pushinteger(L, s.below_hits);               lua_setfield(L, -2, "below_hits");
    lua_pushinteger(L, s.below_misses);             lua_setfield(L, -2, "below_misses");
    return 1;
}

static int l_blend(lua_State *L)
{
    int m = gfx_blendmode_find(luaL_checkstring(L, 1));

    if (m < 0) lua_pushnil(L);
    else lua_pushinteger(L, m);
    return 1;
}

static int l_blend_name(lua_State *L)
{
    lua_Integer m = luaL_checkinteger(L, 1);

    if (m < 0 || m >= GFX_BLEND_MODES) lua_pushnil(L);
    else lua_pushstring(L, gfx_blendmode_name((unsigned)m));
    return 1;
}

/* ---- strokes ------------------------------------------------------------- */

/*
 * A stroke being painted on one pixel layer: its tip, the walk through the
 * pointer's samples, and the paint. The document is held as the stroke's
 * user value, so it outlives the stroke.
 */
struct stroke {
    struct doc *d;
    struct brush_tip tip;
    struct brush_stroke walk;
    struct brush_paint paint;
    uint32_t step;
    int open;
    float dabs[2 * STROKE_DABS];
};

static float opt_unit(lua_State *L, const char *key, float fallback)
{
    float v;

    lua_getfield(L, 2, key);
    v = lua_isnil(L, -1) ? fallback : (float)luaL_checknumber(L, -1);
    lua_pop(L, 1);
    return v < 0.0f ? 0.0f : v > 1.0f ? 1.0f : v;
}

/* A straight 0xAARRGGBB as 16-bit premultiplied RGBA. */
static void colour16(uint32_t argb, uint16_t out[4])
{
    uint32_t a = (argb >> 24) * 257u;

    out[0] = (uint16_t)((((argb >> 16) & 255u) * 257u * a + 32767u) / 65535u);
    out[1] = (uint16_t)((((argb >> 8) & 255u) * 257u * a + 32767u) / 65535u);
    out[2] = (uint16_t)(((argb & 255u) * 257u * a + 32767u) / 65535u);
    out[3] = (uint16_t)a;
}

/*
 * `cv:stroke{ plane = id, size = px, hardness, opacity, flow, spacing,
 * colour = 0xAARRGGBB, erase = bool }`: a stroke begins, and an undo step
 * with it. Hardness, opacity and flow are 0 to 1; spacing is a fraction of
 * the size. Nil and why when the plane is not a pixel layer's.
 */
static int l_stroke(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    struct plane_rec *p;
    struct stroke *s;
    uint32_t plane;
    lua_Integer size;
    float hardness, opacity, flow, spacing;
    uint16_t colour[4];
    int erase, r;

    luaL_checktype(L, 2, LUA_TTABLE);
    lua_getfield(L, 2, "plane");
    plane = check_u32(L, -1);
    lua_getfield(L, 2, "size");
    size = luaL_checkinteger(L, -1);
    lua_getfield(L, 2, "colour");
    colour16((uint32_t)luaL_optinteger(L, -1, 0xff000000), colour);
    lua_getfield(L, 2, "erase");
    erase = lua_toboolean(L, -1);
    lua_pop(L, 4);

    hardness = opt_unit(L, "hardness", 0.8f);
    opacity = opt_unit(L, "opacity", 1.0f);
    flow = opt_unit(L, "flow", 1.0f);
    spacing = opt_unit(L, "spacing", 0.1f);

    if (size < 1 || size > 1000) return fail(L, "a brush is 1 to 1000 pixels");
    if ((p = plane_find(d, plane)) == NULL || p->channels != 4) return fail(L, "not a pixel layer's plane");

    s = lua_newuserdatauv(L, sizeof *s, 1);
    memset(s, 0, sizeof *s);
    luaL_setmetatable(L, STROKE_MT);
    lua_pushvalue(L, 1);
    lua_setiuservalue(L, -2, 1);

    if ((r = brush_tip_make(&s->tip, (unsigned)size, hardness)) != CANVAS_OK) return fail(L, said(r));

    s->d = d;
    s->step = canvas_step_begin(d->c);
    s->open = 1;
    brush_stroke_begin(&s->walk, spacing * (float)size);
    brush_paint_begin(&s->paint, d->c, plane, &s->tip, colour, (uint32_t)lroundf(opacity * 65535.0f),
                      (uint32_t)lroundf(flow * 65535.0f), erase);
    return 1;
}

static struct stroke *check_stroke(lua_State *L)
{
    struct stroke *s = luaL_checkudata(L, 1, STROKE_MT);

    if (!s->open) luaL_error(L, "canvas: this stroke is finished");
    if (s->d->c == NULL) luaL_error(L, "canvas: this document no longer exists");
    return s;
}

static int paint_dabs(lua_State *L, struct stroke *s, unsigned n)
{
    for (unsigned i = 0; i < n; i++) {
        int r = brush_paint_dab(&s->paint, s->dabs[2 * i], s->dabs[2 * i + 1]);

        if (r != CANVAS_OK) return fail(L, said(r));
    }

    lua_pushboolean(L, 1);
    return 1;
}

/* `s:to(x, y)`: the pointer's next sample, in the document's pixels. */
static int l_stroke_to(lua_State *L)
{
    struct stroke *s = check_stroke(L);
    float x = (float)luaL_checknumber(L, 2), y = (float)luaL_checknumber(L, 3);

    return paint_dabs(L, s, brush_stroke_add(&s->walk, x, y, s->dabs, STROKE_DABS));
}

static void stroke_close(struct stroke *s)
{
    brush_paint_end(&s->paint);
    brush_tip_free(&s->tip);
    canvas_step_end(s->d->c);
    s->open = 0;
}

/* `s:finish()`: the last dabs, and the stroke's undo step, as a number. */
static int l_stroke_finish(lua_State *L)
{
    struct stroke *s = check_stroke(L);
    unsigned n = brush_stroke_end(&s->walk, s->dabs, STROKE_DABS);
    int ok = 1;

    for (unsigned i = 0; i < n && ok; i++) {
        ok = brush_paint_dab(&s->paint, s->dabs[2 * i], s->dabs[2 * i + 1]) == CANVAS_OK;
    }

    stroke_close(s);
    lua_pushinteger(L, s->step);
    return 1;
}

static int l_stroke_gc(lua_State *L)
{
    struct stroke *s = luaL_checkudata(L, 1, STROKE_MT);

    if (!s->open) return 0;
    if (s->d->c != NULL) {
        stroke_close(s);
    } else {
        brush_paint_end(&s->paint);
        brush_tip_free(&s->tip);
        s->open = 0;
    }
    return 0;
}

/* `cv:undo(step)`, `cv:redo(step)` and `cv:forget(step)`: a stroke's step. */
static int l_undo(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    int r = canvas_step_undo(d->c, check_u32(L, 2));

    if (r != CANVAS_OK) return fail(L, said(r));
    lua_pushboolean(L, 1);
    return 1;
}

static int l_redo(lua_State *L)
{
    struct doc *d = check_doc(L, 1);
    int r = canvas_step_redo(d->c, check_u32(L, 2));

    if (r != CANVAS_OK) return fail(L, said(r));
    lua_pushboolean(L, 1);
    return 1;
}

static int l_forget(lua_State *L)
{
    canvas_step_forget(check_doc(L, 1)->c, check_u32(L, 2));
    return 0;
}

void kosmos_canvas_kit(lua_State *L)
{
    static const luaL_Reg methods[] = {
        { "size",         l_size },
        { "plane",        l_plane },
        { "delete_plane", l_delete_plane },
        { "place",        l_place },
        { "set",          l_set },
        { "focus",        l_focus },
        { "levels",       l_levels },
        { "render",       l_render },
        { "thumb",        l_thumb },
        { "tiles",        l_tiles },
        { "write_layer",  l_write_layer },
        { "read_layer",   l_read_layer },
        { "stats",        l_stats },
        { "stroke",       l_stroke },
        { "undo",         l_undo },
        { "redo",         l_redo },
        { "forget",       l_forget },
        { "free",         l_free },
        { NULL, NULL }
    };
    static const luaL_Reg api[] = {
        { "open",       l_open },
        { "blend",      l_blend },
        { "blend_name", l_blend_name },
        { NULL, NULL }
    };

    if (luaL_newmetatable(L, CANVAS_MT)) {
        luaL_newlib(L, methods);
        lua_setfield(L, -2, "__index");
        lua_pushcfunction(L, l_free);
        lua_setfield(L, -2, "__gc");
    }

    lua_pop(L, 1);

    if (luaL_newmetatable(L, STROKE_MT)) {
        static const luaL_Reg stroke_methods[] = {
            { "to",     l_stroke_to },
            { "finish", l_stroke_finish },
            { NULL, NULL }
        };

        luaL_newlib(L, stroke_methods);
        lua_setfield(L, -2, "__index");
        lua_pushcfunction(L, l_stroke_gc);
        lua_setfield(L, -2, "__gc");
    }

    lua_pop(L, 1);
    luaL_newlib(L, api);

    lua_pushinteger(L, CANVAS_PIXELS);       lua_setfield(L, -2, "PIXELS");
    lua_pushinteger(L, CANVAS_GROUP);        lua_setfield(L, -2, "GROUP");
    lua_pushinteger(L, CANVAS_VISIBLE);      lua_setfield(L, -2, "VISIBLE");
    lua_pushinteger(L, CANVAS_CLIP);         lua_setfield(L, -2, "CLIP");
    lua_pushinteger(L, CANVAS_MASK_ON);      lua_setfield(L, -2, "MASK_ON");
    lua_pushinteger(L, CANVAS_PASS_THROUGH); lua_setfield(L, -2, "PASS_THROUGH");
}

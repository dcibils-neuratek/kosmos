/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Picture Kit's Lua door** (`docs/photoedit.md` P2),
 * `/Kosmos/Kits/picture`: in no image but `media.elf`, so it is found only
 * in a program that runs there - Kosmos Paint first, Photo Viewer's edits
 * (`docs/photos.md` V4) after it.
 *
 *   picture.probe(path)              the facts, or nil and why
 *   picture.read(path [, how])       a picture and its facts, or nil and why
 *                                    how: { depth = 8 | 16, keep_profile,
 *                                           ignore_orientation }
 *   pic:size()   pic:depth()         w, h; 8 or 16
 *   pic:surface()                    an 8-bit gfx surface of it, for a
 *                                    preview or a thumbnail
 *   pic:digest()                     the decoded pixels' fingerprint
 *   pic:free()
 *   picture.write(path, src, how)    true, or nil and why; src a picture or
 *                                    a surface; how: { kind = "png" |
 *                                    "jpeg" | "webp", quality, depth,
 *                                    lossless, alpha }
 *   picture.kinds()                  { read = {...}, write = {...} }
 *   picture.turn(path, spare, orientation)      a PNG turned, nothing lost
 *   picture.crop(path, to, frame[, finish[, how]])   a frame of it as another
 *                                    file, and the file's bytes; `to` nil
 *                                    only counts them. frame: { orientation,
 *                                    angle, x, y, w, h }; finish: { kind,
 *                                    quality, w, h, facts = "all" |
 *                                    "no place" | "none" }; how:
 *                                    `develop.lua`'s numbers
 *   picture.look(to, from, frame, scale, outside)   that frame's picture
 *                                    drawn over a surface, for a window
 *   picture.develop(to, from, how, scale)   a surface developed into another
 *   picture.bins(from)               how many pixels have each value:
 *                                    { r = {...}, g, b, luma }, 256 of each
 *   picture.histogram(from, to)      them drawn over the surface `to`; the
 *                                    shares of its channels at 0 and at 255
 *   picture.mark(px, "low" | "high", colour)   its clipped pixels painted
 *
 * The facts are a table of plain values: kind, width, height (upright),
 * stored_width, stored_height, depth, channels, alpha, orientation,
 * profile (its name) and icc_bytes, and the camera's - make, model, taken,
 * iso, exposure, fnumber, focal - when the file carried EXIF.
 *
 * **The bytes stay in C.** A file is read through the Storage Kit into
 * memory this kit holds, decoded from there into rows it holds, and freed;
 * nothing of it becomes a Lua string (`CLAUDE.md`, *Pixels never go
 * inside a Lua table*). A file written is handed to the Storage Kit a
 * piece at a time as the encoder makes it, so it is never whole in memory.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "crop.h"
#include "develop.h"
#include "gfx_draw.h"
#include "picture.h"
#include "picture_lua.h"
#include "scopes.h"
#include "storage.h"

/* The most a picture file may be: 512 MB, which no photograph is near. */
#define FILE_MAX ((uint64_t)512 << 20)

/* A file whole, into memory the caller frees; NULL and why when it cannot
 * be (`picture_lua.h`). */
uint8_t *picture_file_read(const char *path, uint64_t max, size_t *n, const char **why)
{
    struct storage_stat st;
    uint8_t *bytes;
    uint64_t at = 0;

    if (storage_stat(path, &st) != 0 || st.kind != STORAGE_KIND_FILE) {
        *why = "no such file";
        return NULL;
    }

    if (st.size == 0 || st.size > max) {
        *why = st.size == 0 ? "the file is empty" : "the file is too large";
        return NULL;
    }

    bytes = malloc((size_t)st.size);

    if (bytes == NULL) {
        *why = "no memory to read the file";
        return NULL;
    }

    while (at < st.size) {
        size_t want = st.size - at > (1u << 20) ? (1u << 20) : (size_t)(st.size - at);
        long got = storage_read(path, at, bytes + at, want);

        if (got <= 0) {
            free(bytes);
            *why = "couldn't read the file";
            return NULL;
        }

        at += (uint64_t)got;
    }

    *n = (size_t)st.size;
    return bytes;
}

static void set_string(lua_State *L, const char *key, const char *value)
{
    if (value != NULL && value[0] != '\0') {
        lua_pushstring(L, value);
        lua_setfield(L, -2, key);
    }
}

static void set_integer(lua_State *L, const char *key, lua_Integer value)
{
    lua_pushinteger(L, value);
    lua_setfield(L, -2, key);
}

static void set_rational(lua_State *L, const char *key, struct gfx_exif_rational r)
{
    if (r.den != 0) {
        lua_pushnumber(L, (lua_Number)r.num / (lua_Number)r.den);
        lua_setfield(L, -2, key);
    }
}

static void push_facts(lua_State *L, const struct picture_facts *f)
{
    lua_createtable(L, 0, 20);
    set_string(L, "kind", picture_kind_name(f->kind));
    set_integer(L, "width", f->width);
    set_integer(L, "height", f->height);
    set_integer(L, "stored_width", f->stored_width);
    set_integer(L, "stored_height", f->stored_height);
    set_integer(L, "depth", f->depth);
    set_integer(L, "channels", f->channels);
    lua_pushboolean(L, f->alpha);
    lua_setfield(L, -2, "alpha");
    set_integer(L, "orientation", f->orientation ? f->orientation : 1);
    set_integer(L, "icc_bytes", (lua_Integer)f->icc_bytes);
    set_string(L, "profile", f->profile);

    if (f->exif == GFX_EXIF_FOUND) {
        set_string(L, "make", f->camera.make);
        set_string(L, "model", f->camera.model);
        set_string(L, "lens", f->camera.lens);
        set_string(L, "taken", f->camera.taken);
        if (f->camera.iso) {
            set_integer(L, "iso", f->camera.iso);
        }
        set_rational(L, "exposure", f->camera.exposure);
        set_rational(L, "fnumber", f->camera.fnumber);
        set_rational(L, "focal", f->camera.focal);
    }
}

static int fail(lua_State *L, const char *why)
{
    lua_pushnil(L);
    lua_pushstring(L, why ? why : "couldn't do it");
    return 2;
}

static int l_probe(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    const char *why = NULL;
    size_t n = 0;
    uint8_t *bytes = picture_file_read(path, FILE_MAX, &n, &why);
    struct picture_facts f;

    if (bytes == NULL) {
        return fail(L, why);
    }

    int r = picture_probe(bytes, n, &f, &why);

    free(bytes);

    if (r != PICTURE_OK) {
        return fail(L, why);
    }

    push_facts(L, &f);
    return 1;
}

static struct picture_held *check_picture(lua_State *L, int index)
{
    struct picture_held *p = luaL_checkudata(L, index, PICTURE_MT);

    if (p->rows == NULL) {
        luaL_error(L, "this picture no longer exists");
    }

    return p;
}

static void *held_room(void *user, unsigned w, unsigned h, unsigned depth, size_t *pitch)
{
    struct picture_held *p = user;
    size_t row = (size_t)w * (depth == 16 ? 8 : 4);

    if (h != 0 && row > SIZE_MAX / h) {
        return NULL;
    }

    p->rows = malloc(row * h);
    p->w = w;
    p->h = h;
    p->depth = depth;
    p->pitch = row;
    *pitch = row;
    return p->rows;
}

static int boolean_field(lua_State *L, int index, const char *key)
{
    int v;

    if (!lua_istable(L, index)) {
        return 0;
    }

    lua_getfield(L, index, key);
    v = lua_toboolean(L, -1);
    lua_pop(L, 1);
    return v;
}

static lua_Integer integer_field(lua_State *L, int index, const char *key, lua_Integer absent)
{
    lua_Integer v = absent;

    if (!lua_istable(L, index)) {
        return absent;
    }

    lua_getfield(L, index, key);
    if (lua_isinteger(L, -1)) {
        v = lua_tointeger(L, -1);
    }
    lua_pop(L, 1);
    return v;
}

static int l_read(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    struct picture_decode_options how = {
        integer_field(L, 2, "depth", 8) == 16 ? 16u : 8u,
        boolean_field(L, 2, "keep_profile"),
        boolean_field(L, 2, "ignore_orientation"),
    };
    const char *why = NULL;
    size_t n = 0;
    uint8_t *bytes = picture_file_read(path, FILE_MAX, &n, &why);
    struct picture_facts f;

    if (bytes == NULL) {
        return fail(L, why);
    }

    struct picture_held *p = lua_newuserdatauv(L, sizeof *p, 0);

    memset(p, 0, sizeof *p);
    luaL_setmetatable(L, PICTURE_MT);

    int r = picture_decode(bytes, n, &how, held_room, p, &f, &why);

    free(bytes);

    if (r != PICTURE_OK) {
        free(p->rows);
        p->rows = NULL;
        return fail(L, why);
    }

    push_facts(L, &f);
    return 2;
}

static int l_size(lua_State *L)
{
    struct picture_held *p = check_picture(L, 1);

    lua_pushinteger(L, p->w);
    lua_pushinteger(L, p->h);
    return 2;
}

static int l_depth(lua_State *L)
{
    lua_pushinteger(L, check_picture(L, 1)->depth);
    return 1;
}

/* An 8-bit surface of the picture: the rows copied, or narrowed from 16. */
static int l_surface(lua_State *L)
{
    struct picture_held *p = check_picture(L, 1);
    unsigned pitch = 0;
    size_t pages = 0;
    uint32_t *px = gfx_surface_map(p->w, p->h, &pitch, &pages);

    if (px == NULL) {
        return fail(L, "no memory for the surface");
    }

    for (unsigned y = 0; y < p->h; y++) {
        uint32_t *o = (uint32_t *)((uint8_t *)px + (size_t)y * pitch);
        const uint8_t *s = (const uint8_t *)p->rows + (size_t)y * p->pitch;

        if (p->depth == 8) {
            memcpy(o, s, (size_t)p->w * 4);
            continue;
        }

        for (unsigned x = 0; x < p->w; x++) {
            const uint16_t *q = (const uint16_t *)s + (size_t)x * 4;
            uint32_t c[4];

            for (int k = 0; k < 4; k++) {
                c[k] = ((uint32_t)q[k] * 255u + 32767u) / 65535u;
            }
            o[x] = c[3] << 24 | c[0] << 16 | c[1] << 8 | c[2];
        }
    }

    gfx_surface_new(L, px, p->w, p->h, pitch, pages);
    return 1;
}

static int l_free(lua_State *L)
{
    struct picture_held *p = luaL_checkudata(L, 1, PICTURE_MT);

    free(p->rows);
    p->rows = NULL;
    return 0;
}

/* The Storage Kit as the encoder's writer: each piece at its offset. */
struct file_out {
    const char *path;
    uint64_t at;
};

static int file_write(void *user, const void *bytes, size_t n)
{
    struct file_out *o = user;
    long done = storage_write(o->path, o->at, bytes, n, o->at == 0 ? STORAGE_CREATE | STORAGE_CUT : 0);

    if (done < 0 || (size_t)done != n) {
        return -1;
    }

    o->at += n;
    return 0;
}

static int kind_from(const char *name)
{
    if (name == NULL) return PICTURE_UNKNOWN;
    if (strcmp(name, "png") == 0) return PICTURE_PNG;
    if (strcmp(name, "jpeg") == 0 || strcmp(name, "jpg") == 0) return PICTURE_JPEG;
    if (strcmp(name, "webp") == 0) return PICTURE_WEBP;
    return PICTURE_UNKNOWN;
}

static int l_write(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    const void *rows;
    unsigned w, h, depth;
    size_t pitch;

    if (luaL_testudata(L, 2, PICTURE_MT) != NULL) {
        struct picture_held *p = check_picture(L, 2);

        rows = p->rows;
        w = p->w;
        h = p->h;
        depth = p->depth;
        pitch = p->pitch;
    } else {
        unsigned sp = 0;

        rows = kosmos_surface_pixels(L, 2, &w, &h, &sp);
        depth = 8;
        pitch = sp;
    }

    luaL_checktype(L, 3, LUA_TTABLE);
    lua_getfield(L, 3, "kind");
    int kind = kind_from(lua_tostring(L, -1));
    lua_pop(L, 1);

    if (kind == PICTURE_UNKNOWN) {
        return fail(L, "this kit writes png, jpeg and webp");
    }

    struct picture_encode_options how = {
        kind,
        integer_field(L, 3, "depth", 8) == 16 ? 16u : 8u,
        (int)integer_field(L, 3, "quality", 90),
        boolean_field(L, 3, "lossless"),
        boolean_field(L, 3, "alpha"),
        NULL, 0,
    };
    struct file_out o = { path, 0 };
    struct picture_io io = { &o, file_write };
    const char *why = NULL;

    if (picture_encode(rows, w, h, depth, pitch, &how, &io, &why) != PICTURE_OK) {
        return fail(L, why);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/* What an encoder writes, held in memory until it is whole. */
struct held_out {
    uint8_t *bytes;
    size_t n, room;
};

static int held_write(void *user, const void *bytes, size_t n)
{
    struct held_out *o = user;

    if (n > o->room - o->n) {
        size_t room = (o->n + n) * 3 / 2;
        uint8_t *more = realloc(o->bytes, room);

        if (more == NULL) {
            return -1;
        }
        o->bytes = more;
        o->room = room;
    }

    memcpy(o->bytes + o->n, bytes, n);
    o->n += n;
    return 0;
}

/* The whole of `o` as the file `path`; false when it was not written. */
static bool whole_file(const char *path, const struct held_out *o)
{
    long done = storage_write(path, 0, o->bytes, o->n, STORAGE_CREATE | STORAGE_CUT);

    return done >= 0 && (size_t)done == o->n;
}

/*
 * `picture.turn(path, spare, orientation)`: the PNG at `path` turned with
 * nothing lost. It is written to `spare` first and then to `path`, so there
 * is a whole copy at every moment; the caller deletes `spare`. True, or nil,
 * why, and true when `path` itself may be broken and `spare` is the picture.
 */
static int l_turn(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    const char *spare = luaL_checkstring(L, 2);
    lua_Integer orientation = luaL_checkinteger(L, 3);
    const char *why = NULL;
    size_t n = 0;
    uint8_t *bytes = picture_file_read(path, FILE_MAX, &n, &why);
    struct held_out o = { NULL, 0, 0 };
    struct picture_io io = { &o, held_write };
    bool broken = false;

    if (bytes == NULL) {
        return fail(L, why);
    }

    int r = picture_turn(bytes, n, orientation >= 1 && orientation <= 8 ? (unsigned)orientation : 0,
                         &io, &why);

    free(bytes);

    if (r == PICTURE_OK && !whole_file(spare, &o)) {
        why = "there is no room to write it";
        r = PICTURE_REFUSED;
    } else if (r == PICTURE_OK && !whole_file(path, &o)) {
        why = "couldn't write the file";
        r = PICTURE_REFUSED;
        broken = true;
    }

    free(o.bytes);

    if (r != PICTURE_OK) {
        fail(L, why);
        lua_pushboolean(L, broken);
        return 3;
    }

    lua_pushboolean(L, 1);
    return 1;
}

static double number_field(lua_State *L, int index, const char *key)
{
    lua_getfield(L, index, key);

    double v = luaL_checknumber(L, -1);

    lua_pop(L, 1);
    return v;
}

/* A frame as `cropframe.lua` says it: { orientation, angle, x, y }. */
static struct picture_frame frame_field(lua_State *L, int index)
{
    luaL_checktype(L, index, LUA_TTABLE);

    lua_Integer o = integer_field(L, index, "orientation", 1);

    return (struct picture_frame){ o >= 1 && o <= 8 ? (unsigned)o : 1, number_field(L, index, "angle"),
                                   number_field(L, index, "x"), number_field(L, index, "y") };
}

/* `develop.lua`'s numbers, a list in the order of `struct gfx_develop`. */
static struct gfx_develop develop_field(lua_State *L, int index)
{
    float v[GFX_DEVELOP_VALUES];
    struct gfx_develop d;

    luaL_checktype(L, index, LUA_TTABLE);

    for (size_t i = 0; i < GFX_DEVELOP_VALUES; i++) {
        lua_rawgeti(L, index, (lua_Integer)i + 1);

        double n = luaL_checknumber(L, -1);

        luaL_argcheck(L, n >= -10 && n <= 10, index, "a value is out of range");
        v[i] = (float)n;
        lua_pop(L, 1);
    }

    memcpy(&d, v, sizeof d);
    return d;
}

/* The file a table asks for; false for a kind this kit does not write. */
static bool finish_field(lua_State *L, int index, struct picture_finish *out)
{
    static const char *const facts[] = { "all", "no place", "none", NULL };

    luaL_checktype(L, index, LUA_TTABLE);

    lua_Integer w = integer_field(L, index, "w", 0), h = integer_field(L, index, "h", 0);
    lua_Integer quality = integer_field(L, index, "quality", 0);

    out->w = w > 0 && w <= PICTURE_MAX_SIDE ? (unsigned)w : 0;
    out->h = h > 0 && h <= PICTURE_MAX_SIDE ? (unsigned)h : 0;
    out->quality = quality > 0 && quality <= 100 ? (int)quality : 0;

    lua_getfield(L, index, "facts");
    out->facts = luaL_checkoption(L, -1, "all", facts);
    lua_getfield(L, index, "kind");
    out->kind = lua_isnil(L, -1) ? PICTURE_UNKNOWN : kind_from(luaL_checkstring(L, -1));
    bool known = lua_isnil(L, -1) || out->kind != PICTURE_UNKNOWN;
    lua_pop(L, 2);
    return known;
}

/*
 * `picture.crop(path, to, frame, kind, how)`: the frame, with its `w` and
 * `h`, cut out of the picture at `path`, developed when there is a `how`, and
 * written as the file `to`: "png", "jpeg" or "webp", or its own kind when
 * `kind` is nil. True, or nil and why.
 */
static int l_crop(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    const char *to = luaL_optstring(L, 2, NULL);
    struct picture_frame f = frame_field(L, 3);
    lua_Integer w = integer_field(L, 3, "w", 0), h = integer_field(L, 3, "h", 0);
    struct picture_finish finish = { 0 };
    bool developed = !lua_isnoneornil(L, 5);
    struct gfx_develop d;
    const char *why = NULL;

    if (developed) {
        d = develop_field(L, 5);
    }

    if (!lua_isnoneornil(L, 4) && !finish_field(L, 4, &finish)) {
        return fail(L, "this kit writes png, jpeg and webp");
    }

    size_t n = 0;
    uint8_t *bytes = picture_file_read(path, FILE_MAX, &n, &why);
    struct held_out o = { NULL, 0, 0 };
    struct picture_io io = { &o, held_write };

    if (bytes == NULL) {
        return fail(L, why);
    }

    int r = picture_crop(bytes, n, &f, w > 0 && w <= INT32_MAX ? (unsigned)w : 0,
                         h > 0 && h <= INT32_MAX ? (unsigned)h : 0, developed ? &d : NULL, &finish, &io, &why);

    free(bytes);

    if (r == PICTURE_OK && to && !whole_file(to, &o)) {
        why = "there is no room to write it";
        r = PICTURE_REFUSED;
    }

    free(o.bytes);

    if (r != PICTURE_OK) {
        return fail(L, why);
    }

    lua_pushinteger(L, (lua_Integer)o.n);
    return 1;
}

/*
 * `picture.look(to, from, frame, scale, outside)`: the surface `from` turned
 * by `frame`, drawn over the whole of the surface `to`.
 */
static int l_look(lua_State *L)
{
    unsigned w, h, pitch, sw, sh, spitch;
    uint32_t *to = kosmos_surface_pixels(L, 1, &w, &h, &pitch);
    const uint32_t *from = kosmos_surface_pixels(L, 2, &sw, &sh, &spitch);
    struct picture_frame f = frame_field(L, 3);
    double scale = luaL_checknumber(L, 4);

    luaL_argcheck(L, scale > 0, 4, "a scale is more than 0");
    picture_look(from, sw, sh, spitch, &f, scale, (uint32_t)luaL_checkinteger(L, 5), to, w, h, pitch);
    return 0;
}

/*
 * `picture.develop(to, from, how, scale, of)`: two surfaces of one size. `of`
 * is `{ x, y, w, h }` when they are a piece of a picture: the piece's corner
 * in it, and its size.
 */
static int l_develop(lua_State *L)
{
    unsigned w, h, pitch, sw, sh, spitch;
    uint32_t *to = kosmos_surface_pixels(L, 1, &w, &h, &pitch);
    const uint32_t *from = kosmos_surface_pixels(L, 2, &sw, &sh, &spitch);
    struct gfx_develop d = develop_field(L, 3);
    double scale = luaL_checknumber(L, 4);

    luaL_argcheck(L, w == sw && h == sh, 2, "the two surfaces need the same "
                                            "size");
    luaL_argcheck(L, scale > 0, 4, "a scale is more than 0");

    struct gfx_develop_part of = { 0 };
    bool piece = !lua_isnoneornil(L, 5);

    if (piece) {
        of = (struct gfx_develop_part){ (float)integer_field(L, 5, "x", 0), (float)integer_field(L, 5, "y", 0),
                                        (float)integer_field(L, 5, "w", w), (float)integer_field(L, 5, "h", h) };
    }

    if (!gfx_develop(&d, from, 8, spitch, to, pitch, w, h, scale, piece ? &of : NULL)) {
        return luaL_error(L, "no memory to develop the picture");
    }

    return 0;
}

static void count(lua_State *L, int index, struct gfx_histogram *bins)
{
    unsigned w, h, pitch;
    const uint32_t *px = kosmos_surface_pixels(L, index, &w, &h, &pitch);

    memset(bins, 0, sizeof *bins);
    gfx_histogram_argb(px, pitch / 4, w, h, bins);
}

static void push_bins(lua_State *L, const char *name, const uint32_t *bins)
{
    lua_createtable(L, 256, 0);

    for (int i = 0; i < 256; i++) {
        lua_pushinteger(L, bins[i]);
        lua_rawseti(L, -2, i + 1);
    }

    lua_setfield(L, -2, name);
}

static int l_bins(lua_State *L)
{
    struct gfx_histogram bins;

    count(L, 1, &bins);
    lua_createtable(L, 0, 4);
    push_bins(L, "r", bins.r);
    push_bins(L, "g", bins.g);
    push_bins(L, "b", bins.b);
    push_bins(L, "luma", bins.luma);
    return 1;
}

/*
 * Evens a channel's bins out over five, so the gaps a slider leaves between
 * its values are not drawn as teeth: these weights give every second and
 * every fourth value the same share. The two ends stay as they are.
 */
static void smooth(uint32_t *bins)
{
    static const uint32_t by[5] = { 1, 2, 2, 2, 1 };
    uint32_t was[256];

    memcpy(was, bins, sizeof was);

    for (int i = 1; i < 255; i++) {
        uint64_t sum = 0;
        uint32_t of = 0;

        for (int j = 0; j < 5; j++) {
            int at = i + j - 2;

            if (at >= 1 && at < 255) {
                sum += (uint64_t)by[j] * was[at];
                of += by[j];
            }
        }
        bins[i] = (uint32_t)(sum / of);
    }
}

/*
 * `picture.histogram(from, to)`: red, green and blue as bars over `to` and
 * the luma as a line, all against the tallest bin that is not at an end, so
 * clipped pixels do not flatten the rest. The two ends' shares.
 */
static int l_histogram(lua_State *L)
{
    struct gfx_histogram bins;
    unsigned w, h, pitch, was = 0;
    uint32_t *to = kosmos_surface_pixels(L, 2, &w, &h, &pitch), full = 0;

    count(L, 1, &bins);
    smooth(bins.r);
    smooth(bins.g);
    smooth(bins.b);
    smooth(bins.luma);

    for (int i = 1; i < 255; i++) {
        full = bins.r[i] > full ? bins.r[i] : full;
        full = bins.g[i] > full ? bins.g[i] : full;
        full = bins.b[i] > full ? bins.b[i] : full;
    }

    if (full == 0) {
        full = bins.luma[0] > bins.luma[255] ? bins.luma[0] : bins.luma[255];
    }

    gfx_histogram_paint(bins.r, to, pitch / 4, w, h, full, 0xbfeb5046u);
    gfx_histogram_paint(bins.g, to, pitch / 4, w, h, full, 0xb250c86eu);
    gfx_histogram_paint(bins.b, to, pitch / 4, w, h, full, 0xcc508cfau);

    for (unsigned x = 0; x < w; x++) {
        size_t bin = (size_t)x * 256 / w, end = ((size_t)x + 1) * 256 / w;
        uint32_t n = bins.luma[bin];

        while (++bin < end) n = bins.luma[bin] > n ? bins.luma[bin] : n;

        unsigned y = n == 0 ? h - 1 : n >= full ? 0 : h - 1 - (unsigned)((uint64_t)n * (h - 1) / full);
        unsigned from = x == 0 ? y : was, top = from < y ? from : y, low = from < y ? y : from;

        for (unsigned j = top; j <= low; j++) {
            to[(size_t)j * (pitch / 4) + x] = 0xfff0f4fau;
        }
        was = y;
    }

    double all = bins.count ? bins.count * 3.0 : 1;

    lua_pushnumber(L, ((double)bins.r[0] + bins.g[0] + bins.b[0]) / all);
    lua_pushnumber(L, ((double)bins.r[255] + bins.g[255] + bins.b[255]) / all);
    return 2;
}

static int l_mark(lua_State *L)
{
    static const char *const ends[] = { "low", "high", NULL };
    unsigned w, h, pitch;
    uint32_t *px = kosmos_surface_pixels(L, 1, &w, &h, &pitch);

    gfx_mark_clipped(px, pitch, w, h, luaL_checkoption(L, 2, NULL, ends), (uint32_t)luaL_checkinteger(L, 3));
    return 0;
}

/* `pic:digest()`: the decoded pixels' fingerprint, as sixteen hex digits. */
static int l_digest(lua_State *L)
{
    struct picture_held *p = check_picture(L, 1);
    uint64_t d = picture_digest(p->rows, p->w, p->h, p->depth, p->pitch);
    char hex[17];

    for (int i = 15; i >= 0; i--) {
        hex[i] = "0123456789abcdef"[d & 15];
        d >>= 4;
    }

    hex[16] = '\0';
    lua_pushstring(L, hex);
    return 1;
}

static int l_kinds(lua_State *L)
{
    static const char *const read[] = { "png", "jpeg", "webp", "avif", "tiff", "gif", "bmp" };
    static const char *const write[] = { "png", "jpeg", "webp" };

    lua_createtable(L, 0, 2);
    lua_createtable(L, 7, 0);
    for (int i = 0; i < 7; i++) {
        lua_pushstring(L, read[i]);
        lua_rawseti(L, -2, i + 1);
    }
    lua_setfield(L, -2, "read");
    lua_createtable(L, 3, 0);
    for (int i = 0; i < 3; i++) {
        lua_pushstring(L, write[i]);
        lua_rawseti(L, -2, i + 1);
    }
    lua_setfield(L, -2, "write");
    return 1;
}

void kosmos_picture_kit(lua_State *L)
{
    static const luaL_Reg methods[] = {
        { "size",    l_size },
        { "depth",   l_depth },
        { "surface", l_surface },
        { "digest",  l_digest },
        { "free",    l_free },
        { NULL, NULL }
    };
    static const luaL_Reg api[] = {
        { "probe", l_probe },
        { "read",  l_read },
        { "write", l_write },
        { "kinds", l_kinds },
        { "turn",  l_turn },
        { "crop",  l_crop },
        { "look",  l_look },
        { "develop",   l_develop },
        { "bins",      l_bins },
        { "histogram", l_histogram },
        { "mark",      l_mark },
        { NULL, NULL }
    };

    if (luaL_newmetatable(L, PICTURE_MT)) {
        luaL_newlib(L, methods);
        lua_setfield(L, -2, "__index");
        lua_pushcfunction(L, l_free);
        lua_setfield(L, -2, "__gc");
    }

    lua_pop(L, 1);
    luaL_newlib(L, api);
}

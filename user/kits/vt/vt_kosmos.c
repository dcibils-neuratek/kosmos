/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The VT Kit, for Lua (`docs/ssh.md` S7): `use("/Kosmos/Kits/vt")`.
 *
 *   local t = vt.new(rows, cols, rows_max, cols_max [, lines])
 *   t:feed(bytes)              a program's output
 *   t:resize(rows, cols)       within the bounds it was made with
 *   t:size()                   rows, cols
 *   t:cursor()                 row, col (from 0), shown
 *   t:dirty(row)               the row changed since it was last asked
 *   t:runs(row)                the row as runs of one look each, below
 *   t:text(row)                the row's characters, trailing blanks off
 *   t:reply()                  what the terminal answers the program
 *   t:key(name, mods)          the bytes a key sends, in the program's mode
 *   t:title()                  the window title, when a program set one
 *   t:scrollback()             rows kept above the screen, and rows ever kept
 *   t:clear_scrollback()       forgotten
 *   t:alternate()              whether the alternate screen is showing
 *
 * **A row below 0 is scrollback** (`docs/sshclient.md` T3): `runs` and
 * `text` take -1 for the newest line kept, down to -`scrollback()`, so a
 * view scrolled back draws them exactly as it draws the screen. `lines`,
 * the most kept, is 0 unless asked for: a terminal that keeps 2000 rows of
 * 240 columns is 7.5 MB, and only a window that shows them asks.
 *
 * **A run is `{ col =, text =, fg =, bg =, bold =, underline = }`**: the
 * cells from `col` that share a look, their characters as UTF-8. Colours
 * are 0xFFRRGGBB, or 0 for the terminal's own - which only the Terminal
 * knows, from its theme. Reverse video is already applied, and so is
 * xterm's habit of drawing bold in the bright eight. The Terminal draws a
 * run with one fill and one text call, so a row of one look is two calls
 * whatever its width; the cells stay here, in C.
 *
 * The terminal's memory is the userdata's own: one block, the struct and
 * the two grids `vt_memsize` asks for, which Lua frees with the value.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "vt.h"

#define VT_MT VT_LUA_METATABLE

/* Bounds a Terminal may ask for: a 4K screen in the smallest face. */
#define ROWS_MOST 400
#define COLS_MOST 1000
/* Scrollback a terminal may keep. */
#define LINES_MOST 100000

static struct vt *check(lua_State *L)
{
    return luaL_checkudata(L, 1, VT_MT);
}

static int l_new(lua_State *L)
{
    int rows = (int)luaL_checkinteger(L, 1);
    int cols = (int)luaL_checkinteger(L, 2);
    int rows_max = (int)luaL_optinteger(L, 3, rows);
    int cols_max = (int)luaL_optinteger(L, 4, cols);
    lua_Integer lines = luaL_optinteger(L, 5, 0);

    if (rows_max < 1 || cols_max < 1 || rows_max > ROWS_MOST || cols_max > COLS_MOST ||
        rows < 1 || cols < 1 || rows > rows_max || cols > cols_max ||
        lines < 0 || lines > LINES_MOST) {
        lua_pushnil(L);
        lua_pushliteral(L, "a terminal's size out of its bounds");
        return 2;
    }

    size_t mem = vt_memsize_lines(rows_max, cols_max, (int)lines);
    struct vt *vt = lua_newuserdatauv(L, sizeof *vt + mem, 0);

    if (vt_init_lines(vt, (uint8_t *)vt + sizeof *vt, mem, rows_max, cols_max, rows, cols,
                      (int)lines) != 0) {
        lua_pushnil(L);
        lua_pushliteral(L, "the terminal could not be made");
        return 2;
    }

    luaL_setmetatable(L, VT_MT);
    return 1;
}

static int l_feed(lua_State *L)
{
    struct vt *vt = check(L);
    size_t n = 0;
    const char *s = luaL_checklstring(L, 2, &n);

    vt_input(vt, (const uint8_t *)s, n);
    return 0;
}

static int l_resize(lua_State *L)
{
    struct vt *vt = check(L);
    int rows = (int)luaL_checkinteger(L, 2);
    int cols = (int)luaL_checkinteger(L, 3);

    if (rows > vt->rows_max) rows = vt->rows_max;
    if (cols > vt->cols_max) cols = vt->cols_max;
    if (rows < 1) rows = 1;
    if (cols < 1) cols = 1;

    lua_pushboolean(L, vt_resize(vt, rows, cols) == 0);
    return 1;
}

static int l_size(lua_State *L)
{
    struct vt *vt = check(L);

    lua_pushinteger(L, vt->rows);
    lua_pushinteger(L, vt->cols);
    return 2;
}

static int l_cursor(lua_State *L)
{
    struct vt *vt = check(L);

    lua_pushinteger(L, vt->row);
    lua_pushinteger(L, vt->col);
    lua_pushboolean(L, vt->cursor_visible);
    return 3;
}

static int row_arg(lua_State *L, const struct vt *vt)
{
    lua_Integer r = luaL_checkinteger(L, 2);

    return (r < 0 || r >= vt->rows) ? -1 : (int)r;
}

/* A row of the screen, or of the scrollback below 0; whether there is one. */
static int line_arg(lua_State *L, const struct vt *vt, int *row)
{
    lua_Integer r = luaL_checkinteger(L, 2);

    if (r >= vt->rows || r < -(lua_Integer)vt_scrollback(vt)) return 0;
    *row = (int)r;
    return 1;
}

static int l_dirty(lua_State *L)
{
    struct vt *vt = check(L);
    int r = row_arg(L, vt);

    lua_pushboolean(L, r >= 0 && vt_take_dirty(vt, r));
    return 1;
}

/* xterm's sixteen, then the 6x6x6 cube and the 24 greys. */
static uint32_t indexed(unsigned n)
{
    static const uint32_t sixteen[16] = {
        0x000000, 0xcd0000, 0x00cd00, 0xcdcd00, 0x0000ee, 0xcd00cd, 0x00cdcd, 0xe5e5e5,
        0x7f7f7f, 0xff0000, 0x00ff00, 0xffff00, 0x5c5cff, 0xff00ff, 0x00ffff, 0xffffff,
    };

    if (n < 16) return sixteen[n];
    if (n < 232) {
        static const uint8_t level[6] = { 0, 95, 135, 175, 215, 255 };
        unsigned i = n - 16;

        return (uint32_t)level[i / 36] << 16 | (uint32_t)level[(i / 6) % 6] << 8 | level[i % 6];
    }

    uint32_t g = 8 + 10 * (n - 232);

    return g << 16 | g << 8 | g;
}

/* A cell's colour as 0xFFRRGGBB, or 0 for the terminal's own. */
static uint32_t argb(uint32_t c, int bright)
{
    switch (VT_COLOR_KIND(c)) {
    case VT_COLOR_INDEX: {
        unsigned n = c & 0xff;

        if (bright && n < 8) n += 8;
        return 0xff000000u | indexed(n);
    }
    case VT_COLOR_RGB:
        return 0xff000000u | (c & 0xffffff);
    default:
        return 0;
    }
}

static size_t utf8(uint32_t cp, char *out)
{
    if (cp < 0x80) { out[0] = (char)cp; return 1; }
    if (cp < 0x800) {
        out[0] = (char)(0xc0 | cp >> 6);
        out[1] = (char)(0x80 | (cp & 0x3f));
        return 2;
    }
    if (cp < 0x10000) {
        out[0] = (char)(0xe0 | cp >> 12);
        out[1] = (char)(0x80 | ((cp >> 6) & 0x3f));
        out[2] = (char)(0x80 | (cp & 0x3f));
        return 3;
    }
    out[0] = (char)(0xf0 | cp >> 18);
    out[1] = (char)(0x80 | ((cp >> 12) & 0x3f));
    out[2] = (char)(0x80 | ((cp >> 6) & 0x3f));
    out[3] = (char)(0x80 | (cp & 0x3f));
    return 4;
}

/* What a cell looks like, reverse and bold resolved: what makes two cells
 * one run. A reversed default stays 0 on the other side, and the Terminal
 * swaps its own two - so `rev` is part of the look as well. */
struct look {
    uint32_t fg, bg;
    int bold, underline, rev;
};

static struct look look_of(const struct vt_cell *c)
{
    struct look k;
    int bold = (c->attr & VT_BOLD) != 0;

    k.fg = argb(c->fg, bold);
    k.bg = argb(c->bg, 0);
    k.bold = bold;
    k.underline = (c->attr & VT_UNDERLINE) != 0;
    k.rev = (c->attr & VT_REVERSE) != 0;
    if (c->attr & VT_INVISIBLE) k.fg = k.bg ? k.bg : 0xff000001u;
    return k;
}

static int same(const struct look *a, const struct look *b)
{
    return a->fg == b->fg && a->bg == b->bg && a->bold == b->bold &&
           a->underline == b->underline && a->rev == b->rev;
}

static void push_run(lua_State *L, int *n, int col, const char *text, size_t len,
                     const struct look *k)
{
    lua_createtable(L, 0, 7);
    lua_pushinteger(L, col);               lua_setfield(L, -2, "col");
    lua_pushlstring(L, text, len);         lua_setfield(L, -2, "text");
    lua_pushinteger(L, k->fg);             lua_setfield(L, -2, "fg");
    lua_pushinteger(L, k->bg);             lua_setfield(L, -2, "bg");
    lua_pushboolean(L, k->bold);           lua_setfield(L, -2, "bold");
    lua_pushboolean(L, k->underline);      lua_setfield(L, -2, "underline");
    lua_pushboolean(L, k->rev);            lua_setfield(L, -2, "reverse");
    lua_rawseti(L, -2, ++*n);
}

static int l_runs(lua_State *L)
{
    struct vt *vt = check(L);
    int r = 0;
    int n = 0;

    lua_newtable(L);
    if (!line_arg(L, vt, &r)) return 1;

    const struct vt_cell *row = vt_line(vt, r);
    char text[COLS_MOST * 4];
    size_t len = 0;
    struct look cur = look_of(&row[0]);
    int start = 0;

    /* A continuation cell draws nothing and belongs to its wide character. */
    for (int c = 0; c < vt->cols; c++) {
        if (row[c].attr & VT_CONT) continue;

        struct look k = look_of(&row[c]);

        if (!same(&k, &cur)) {
            push_run(L, &n, start, text, len, &cur);
            len = 0;
            cur = k;
            start = c;
        }

        len += utf8(row[c].ch ? row[c].ch : ' ', text + len);
    }

    push_run(L, &n, start, text, len, &cur);
    return 1;
}

static int l_text(lua_State *L)
{
    struct vt *vt = check(L);
    int r = 0;
    char out[COLS_MOST * 4];
    size_t len = 0, kept = 0;

    if (line_arg(L, vt, &r)) {
        const struct vt_cell *row = vt_line(vt, r);

        for (int c = 0; c < vt->cols; c++) {
            if (row[c].attr & VT_CONT) continue;

            uint32_t ch = row[c].ch ? row[c].ch : ' ';

            len += utf8(ch, out + len);
            if (ch != ' ') kept = len;
        }
    }

    lua_pushlstring(L, out, kept);
    return 1;
}

static int l_reply(lua_State *L)
{
    struct vt *vt = check(L);
    uint8_t out[VT_REPLY_MAX];
    size_t n = vt_reply(vt, out, sizeof out);

    lua_pushlstring(L, (const char *)out, n);
    return 1;
}

static int l_key(lua_State *L)
{
    static const char *const names[] = {
        "up", "down", "right", "left", "home", "end", "pageup", "pagedown",
        "insert", "delete", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8",
        "f9", "f10", "f11", "f12", "enter", "backspace", "tab", "escape", NULL,
    };
    struct vt *vt = check(L);
    const char *name = luaL_checkstring(L, 2);
    int mods = (int)luaL_optinteger(L, 3, 0);
    uint8_t out[16];
    int n = 0;

    for (int i = 0; names[i]; i++) {
        if (strcmp(names[i], name) == 0) {
            n = vt_key(vt, VT_KEY_UP + i, mods, out);
            break;
        }
    }

    if (n <= 0) {
        lua_pushnil(L);
        return 1;
    }

    lua_pushlstring(L, (const char *)out, (size_t)n);
    return 1;
}

static int l_title(lua_State *L)
{
    struct vt *vt = check(L);

    lua_pushstring(L, vt->title);
    lua_pushboolean(L, vt->title_changed);
    vt->title_changed = 0;
    return 2;
}

static int l_scrollback(lua_State *L)
{
    struct vt *vt = check(L);

    lua_pushinteger(L, vt_scrollback(vt));
    lua_pushinteger(L, (lua_Integer)vt->sb_pushed);
    return 2;
}

static int l_clear_scrollback(lua_State *L)
{
    vt_clear_scrollback(check(L));
    return 0;
}

static int l_alternate(lua_State *L)
{
    lua_pushboolean(L, check(L)->alt_active);
    return 1;
}

void kosmos_vt_kit(lua_State *L)
{
    static const luaL_Reg api[] = {
        { "new", l_new },
        { NULL, NULL }
    };
    static const luaL_Reg methods[] = {
        { "feed",   l_feed },
        { "resize", l_resize },
        { "size",   l_size },
        { "cursor", l_cursor },
        { "dirty",  l_dirty },
        { "runs",   l_runs },
        { "text",   l_text },
        { "reply",  l_reply },
        { "key",    l_key },
        { "title",  l_title },
        { "scrollback", l_scrollback },
        { "clear_scrollback", l_clear_scrollback },
        { "alternate", l_alternate },
        { NULL, NULL }
    };

    if (luaL_newmetatable(L, VT_MT)) {
        luaL_newlib(L, methods);
        lua_setfield(L, -2, "__index");
    }
    lua_pop(L, 1);

    luaL_newlib(L, api);
    lua_pushinteger(L, VT_MOD_SHIFT); lua_setfield(L, -2, "SHIFT");
    lua_pushinteger(L, VT_MOD_ALT);   lua_setfield(L, -2, "ALT");
    lua_pushinteger(L, VT_MOD_CTRL);  lua_setfield(L, -2, "CTRL");
}

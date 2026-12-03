/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The VT Kit (`docs/ssh.md`, *A terminal in the Terminal*): xterm's escape
 * sequences turned into a grid of cells. Bytes in, a grid out, and no
 * drawing - the Terminal draws the rows the kit says changed, in the font
 * it already uses, and `tools/test_vt.c` holds the kit on the Mac to what
 * `vi`, `less` and `top` really write under `TERM=xterm-256color`.
 *
 * **What it understands** is the subset that name promises and those
 * programs use: UTF-8, the C0 controls, ECMA-48's CSI with its cursor
 * motion, erasing, inserting and deleting, SGR's attributes and its 16,
 * 256 and 24-bit colours, the DEC private modes (application cursor keys,
 * origin, auto-wrap, the cursor shown, the alternate screen, bracketed
 * paste, the mouse modes recorded), a scrolling region, tab stops, the DEC
 * line-drawing set, and OSC's window title. What it does not understand it
 * swallows: the parser is Paul Williams' DEC ANSI state machine, with at
 * most `VT_PARAMS` parameters each clamped to 65535, so any byte stream at
 * all - garbage included - leaves the cursor inside the grid.
 *
 * **Memory is the caller's.** `vt_memsize` says how many bytes a terminal
 * of at most `rows_max` by `cols_max` needs - two grids, the main screen
 * and the alternate, a dirty flag a row and a tab stop a column - and
 * `vt_init` is handed them. A grid's rows are `cols_max` cells apart
 * whatever the current width, so `vt_resize` within those bounds moves
 * nothing: content stays where it was, top-left, and what is newly exposed
 * is blank. A larger window than the bounds is a new `vt_init`.
 *
 * **Scrollback** (`docs/sshclient.md` T3): a terminal made with
 * `vt_init_lines` keeps the last `lines` rows that scrolled off the top of
 * the main screen - by a line feed at the bottom, or CSI S, whenever the
 * scrolling region begins at the first row - in a ring carved from the same
 * memory, `cols_max` cells a row. The alternate screen keeps none, as
 * xterm's does: what `vi` and `less` draw is not history. `vt_line` reads
 * a row from either: 0 to rows-1 the screen, -1 the newest line kept, down
 * to -`vt_scrollback`. `ED 3` (`CSI 3 J`) forgets them, as xterm does.
 * `sb_pushed` counts every line ever kept, so a view scrolled back can stay
 * on the same lines while more arrive under it.
 *
 * **What goes back** to the program on the other side - the answers to
 * "where is the cursor" and "what are you" - is queued in the struct and
 * drained with `vt_reply`; the keys a person presses are encoded by
 * `vt_key`, in whichever cursor-key mode the program asked for.
 */
#ifndef KOSMOS_VT_H
#define KOSMOS_VT_H

#include <stddef.h>
#include <stdint.h>

/* Parameters a CSI sequence may carry; more are dropped, as Williams says. */
#define VT_PARAMS     16
/* An OSC string's bytes kept while it is read, and the title's. */
#define VT_OSC_MAX    512
#define VT_TITLE_MAX  256
/* Replies waiting for the caller to drain them. */
#define VT_REPLY_MAX  256

/* A colour: the terminal's default, one of the 256, or 24-bit. */
#define VT_COLOR_DEFAULT  0u
#define VT_COLOR_INDEX    0x01000000u
#define VT_COLOR_RGB      0x02000000u
#define VT_INDEX(n)       (VT_COLOR_INDEX | ((uint32_t)(n) & 0xff))
#define VT_RGB(r, g, b)   (VT_COLOR_RGB | ((uint32_t)(r) << 16) | \
                           ((uint32_t)(g) << 8) | (uint32_t)(b))
#define VT_COLOR_KIND(c)  ((c) & 0xff000000u)

/* A cell's attributes. WIDE is the first half of a double-width character
 * and CONT the second, whose `ch` is 0 and which draws nothing. */
enum {
    VT_BOLD      = 1 << 0,
    VT_DIM       = 1 << 1,
    VT_ITALIC    = 1 << 2,
    VT_UNDERLINE = 1 << 3,
    VT_BLINK     = 1 << 4,
    VT_REVERSE   = 1 << 5,
    VT_INVISIBLE = 1 << 6,
    VT_STRIKE    = 1 << 7,
    VT_WIDE      = 1 << 8,
    VT_CONT      = 1 << 9,
};

struct vt_cell {
    uint32_t ch;                /* a code point; ' ' when blank */
    uint32_t fg, bg;            /* VT_COLOR_* */
    uint32_t attr;              /* VT_BOLD ... VT_CONT */
};

/* The mouse modes a program asked for, in `mouse`. The kit only records
 * them: reporting is the Terminal's. */
enum {
    VT_MOUSE_CLICK  = 1 << 0,   /* ?1000 */
    VT_MOUSE_DRAG   = 1 << 1,   /* ?1002 */
    VT_MOUSE_MOTION = 1 << 2,   /* ?1003 */
    VT_MOUSE_SGR    = 1 << 3,   /* ?1006, the encoding */
};

/* What DECSC saves, one for each screen. */
struct vt_saved {
    int      row, col, pending;
    uint32_t fg, bg, attr;
    int      origin, graphics;
};

struct vt {
    int rows, cols;             /* now */
    int rows_max, cols_max;     /* what the memory was carved for */

    struct vt_cell *screen;     /* main or alt: what to draw */
    struct vt_cell *main, *alt;
    uint8_t *dirty;             /* a row changed since the caller cleared it */
    uint8_t *tabs;              /* a tab stop at this column */

    /* The cursor. `pending` is xterm's wrap-pending state: a character was
     * written in the last column, and the next one goes to the next line. */
    int row, col, pending;
    int cursor_visible;         /* ?25 */

    /* The pen: what the next character is written with. */
    uint32_t fg, bg, attr;
    uint32_t last_ch;           /* for REP */

    int top, bottom;            /* the scrolling region, rows inclusive */

    /* Modes. */
    int autowrap;               /* ?7 */
    int origin;                 /* ?6 */
    int insert;                 /* IRM, 4 */
    int newline;                /* LNM, 20: LF also returns */
    int app_cursor;             /* ?1: arrows as ESC O A */
    int app_keypad;             /* ESC = and ESC > */
    int bracketed_paste;        /* ?2004 */
    int mouse;                  /* VT_MOUSE_* */
    int alt_active;             /* the alternate screen is showing */
    int g0_graphics, g1_graphics;   /* DEC special graphics designated */

    struct vt_saved saved[2];   /* main's and alt's */

    unsigned bells;             /* BELs counted; the caller resets it */
    int      title_changed;
    char     title[VT_TITLE_MAX];   /* UTF-8, NUL-terminated */

    uint8_t  reply[VT_REPLY_MAX];
    size_t   reply_len;

    /* Scrollback: a ring of `sb_max` rows, `cols_max` cells each; `sb_head`
     * is where the next row goes, `sb_count` how many are kept. */
    struct vt_cell *sb;
    int      sb_max, sb_count, sb_head;
    unsigned long sb_pushed;    /* rows ever kept, never reset but by init */

    /* The parser. */
    int      state;
    uint32_t params[VT_PARAMS];
    uint32_t colon;             /* bit i: params[i] followed a ':' */
    int      nparam;
    uint8_t  priv;              /* '?', '>', '<', '=' or 0 */
    uint8_t  inter[2];
    int      ninter;
    uint8_t  osc[VT_OSC_MAX];
    size_t   osc_len;
    uint32_t utf_cp;            /* a UTF-8 sequence being read */
    int      utf_need, utf_len;
};

/* The keys `vt_key` encodes. */
enum {
    VT_KEY_UP = 1, VT_KEY_DOWN, VT_KEY_RIGHT, VT_KEY_LEFT,
    VT_KEY_HOME, VT_KEY_END, VT_KEY_PGUP, VT_KEY_PGDN,
    VT_KEY_INSERT, VT_KEY_DELETE,
    VT_KEY_F1, VT_KEY_F2, VT_KEY_F3, VT_KEY_F4, VT_KEY_F5, VT_KEY_F6,
    VT_KEY_F7, VT_KEY_F8, VT_KEY_F9, VT_KEY_F10, VT_KEY_F11, VT_KEY_F12,
    VT_KEY_ENTER, VT_KEY_BACKSPACE, VT_KEY_TAB, VT_KEY_ESCAPE,
};

/* Modifiers, xterm's bits: the parameter sent is one more than these. */
enum { VT_MOD_SHIFT = 1, VT_MOD_ALT = 2, VT_MOD_CTRL = 4 };

/* The metatable the Lua door gives a terminal, so another kit's door - the
 * SSH Kit's `s:bind` - can take one from Lua and feed it in C. */
#define VT_LUA_METATABLE "kosmos.vt"

/* Bytes a terminal of at most rows_max by cols_max needs. */
size_t vt_memsize(int rows_max, int cols_max);
/* The same, with room for `lines` rows of scrollback. */
size_t vt_memsize_lines(int rows_max, int cols_max, int lines);

/* Carve `mem` and reset the terminal to rows by cols, blank. -1 if the
 * memory is too small or a size is out of its bounds, 0 otherwise. */
int vt_init(struct vt *vt, void *mem, size_t bytes,
            int rows_max, int cols_max, int rows, int cols);
/* The same, keeping up to `lines` rows of scrollback (0: none). */
int vt_init_lines(struct vt *vt, void *mem, size_t bytes,
                  int rows_max, int cols_max, int rows, int cols, int lines);

/* Bytes from the program. This is the VT Kit's C door for another kit:
 * the SSH Kit hands a session's output here without a Lua string. */
void vt_input(struct vt *vt, const uint8_t *bytes, size_t n);

/* How many rows of scrollback are kept now. */
int vt_scrollback(const struct vt *vt);

/* A row, `cols` cells long: 0 to rows-1 the screen showing, -1 to
 * -vt_scrollback() the lines kept, newest first. Out of range: the
 * nearest that exists. */
const struct vt_cell *vt_line(const struct vt *vt, int row);

/* The scrollback forgotten. */
void vt_clear_scrollback(struct vt *vt);

/* A new size within the bounds: content kept top-left, the cursor clamped,
 * the scrolling region reset, every row dirty. -1 if out of bounds. */
int vt_resize(struct vt *vt, int rows, int cols);

/* A row of the screen showing, `cols` cells long. */
const struct vt_cell *vt_row(const struct vt *vt, int row);

/* Whether a row changed since it was last asked, and forget that it did. */
int vt_take_dirty(struct vt *vt, int row);

/* Move up to `max` bytes of queued replies to `out`; how many. */
size_t vt_reply(struct vt *vt, uint8_t *out, size_t max);

/* The bytes a key sends, into out; how many, 0 for a key it does not
 * know. Mods are VT_MOD_*. */
int vt_key(const struct vt *vt, int key, int mods, uint8_t out[16]);

#endif

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The VT Kit (`user/include/vt.h` says what it is and is not). The parser
 * is Paul Williams' state machine for DEC's terminals
 * (vt100.net/emu/dec_ansi_parser), cut to the states xterm's subset
 * needs: DCS, SOS, PM and APC share one state that swallows everything to
 * the string terminator, since nothing here answers any of them. What the
 * sequences then do to the grid follows xterm, the terminal `vi` and `less`
 * believe they are talking to: the wrap-pending state, erasing with the
 * pen's background (xterm-256color says `bce`), the cursor confined to the
 * region under origin mode, and DECSC saved once for each screen.
 *
 * Nothing allocates and nothing loops longer than the grid: every count
 * a sequence carries is clamped to the rows or columns it could affect
 * before it is used, which is what lets the fuzzing in the test feed it
 * millions of random bytes.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "vt.h"

enum {
    S_GROUND, S_ESC, S_ESC_INT, S_CSI_ENTRY, S_CSI_PARAM, S_CSI_INT,
    S_CSI_IGNORE, S_OSC, S_STRING,
};

#define PARAM_MAX 65535u

static int clampi(int v, int lo, int hi)
{
    return v < lo ? lo : v > hi ? hi : v;
}

static struct vt_cell *cell(struct vt *vt, int r, int c)
{
    return &vt->screen[(size_t)r * (size_t)vt->cols_max + (size_t)c];
}

/* What an erased cell is: blank, in the pen's background. */
static struct vt_cell blank(const struct vt *vt)
{
    struct vt_cell b = { ' ', VT_COLOR_DEFAULT, vt->bg, 0 };
    return b;
}

static void mark(struct vt *vt, int r) { vt->dirty[r] = 1; }

static void mark_range(struct vt *vt, int a, int b)
{
    for (int r = a; r <= b; r++)
        vt->dirty[r] = 1;
}

static void fill(struct vt *vt, int r, int c0, int c1, struct vt_cell b)
{
    for (int c = c0; c < c1; c++)
        *cell(vt, r, c) = b;
    mark(vt, r);
}

/* A half of a wide character with its other half gone is made blank, so
 * the Terminal never draws a character over a cell that is not its own. */
static void fix_row(struct vt *vt, int r)
{
    for (int c = 0; c < vt->cols; c++) {
        struct vt_cell *p = cell(vt, r, c);
        if ((p->attr & VT_CONT) &&
            (c == 0 || !(cell(vt, r, c - 1)->attr & VT_WIDE))) {
            p->ch = ' ';
            p->attr &= ~(uint32_t)VT_CONT;
        }
        if ((p->attr & VT_WIDE) &&
            (c == vt->cols - 1 || !(cell(vt, r, c + 1)->attr & VT_CONT))) {
            p->ch = ' ';
            p->attr &= ~(uint32_t)VT_WIDE;
        }
    }
}

/* ---- Widths ------------------------------------------------------------ */

struct range { uint32_t lo, hi; };

/* Marks that join the character before them: width 0. An approximation of
 * wcwidth's table, covering the scripts and the emoji modifiers common in
 * a terminal. */
static const struct range ZERO[] = {
    {0x0300, 0x036F}, {0x0483, 0x0489}, {0x0591, 0x05BD}, {0x05BF, 0x05BF},
    {0x05C1, 0x05C2}, {0x05C4, 0x05C5}, {0x05C7, 0x05C7}, {0x0610, 0x061A},
    {0x064B, 0x065F}, {0x0670, 0x0670}, {0x06D6, 0x06DC}, {0x06DF, 0x06E4},
    {0x06E7, 0x06E8}, {0x06EA, 0x06ED}, {0x0711, 0x0711}, {0x0730, 0x074A},
    {0x0900, 0x0902}, {0x093C, 0x093C}, {0x0941, 0x0948}, {0x094D, 0x094D},
    {0x0E31, 0x0E31}, {0x0E34, 0x0E3A}, {0x0E47, 0x0E4E}, {0x1AB0, 0x1AFF},
    {0x1DC0, 0x1DFF}, {0x200B, 0x200F}, {0x202A, 0x202E}, {0x2060, 0x2064},
    {0x20D0, 0x20FF}, {0xFE00, 0xFE0F}, {0xFE20, 0xFE2F}, {0xFEFF, 0xFEFF},
    {0x1F3FB, 0x1F3FF}, {0xE0001, 0xE007F}, {0xE0100, 0xE01EF},
};

/* East Asian wide and full-width characters, and emoji presented wide. */
static const struct range WIDE[] = {
    {0x1100, 0x115F}, {0x231A, 0x231B}, {0x2329, 0x232A}, {0x23E9, 0x23EC},
    {0x23F0, 0x23F0}, {0x23F3, 0x23F3}, {0x25FD, 0x25FE}, {0x2614, 0x2615},
    {0x2648, 0x2653}, {0x267F, 0x267F}, {0x2693, 0x2693}, {0x26A1, 0x26A1},
    {0x26AA, 0x26AB}, {0x26BD, 0x26BE}, {0x26C4, 0x26C5}, {0x26CE, 0x26CE},
    {0x26D4, 0x26D4}, {0x26EA, 0x26EA}, {0x26F2, 0x26F3}, {0x26F5, 0x26F5},
    {0x26FA, 0x26FA}, {0x26FD, 0x26FD}, {0x2705, 0x2705}, {0x270A, 0x270B},
    {0x2728, 0x2728}, {0x274C, 0x274C}, {0x274E, 0x274E}, {0x2753, 0x2755},
    {0x2757, 0x2757}, {0x2795, 0x2797}, {0x27B0, 0x27B0}, {0x27BF, 0x27BF},
    {0x2B1B, 0x2B1C}, {0x2B50, 0x2B50}, {0x2B55, 0x2B55}, {0x2E80, 0x303E},
    {0x3041, 0x33FF}, {0x3400, 0x4DBF}, {0x4E00, 0x9FFF}, {0xA000, 0xA4CF},
    {0xA960, 0xA97F}, {0xAC00, 0xD7A3}, {0xF900, 0xFAFF}, {0xFE10, 0xFE19},
    {0xFE30, 0xFE6F}, {0xFF00, 0xFF60}, {0xFFE0, 0xFFE6}, {0x16FE0, 0x16FE4},
    {0x17000, 0x18AFF}, {0x1B000, 0x1B2FF}, {0x1F004, 0x1F004},
    {0x1F0CF, 0x1F0CF}, {0x1F18E, 0x1F18E}, {0x1F191, 0x1F19A},
    {0x1F200, 0x1F251}, {0x1F300, 0x1F64F}, {0x1F680, 0x1F6FF},
    {0x1F7E0, 0x1F7EB}, {0x1F90C, 0x1F9FF}, {0x1FA70, 0x1FAFF},
    {0x20000, 0x2FFFD}, {0x30000, 0x3FFFD},
};

static int in(const struct range *t, size_t n, uint32_t cp)
{
    size_t lo = 0, hi = n;
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        if (cp < t[mid].lo)
            hi = mid;
        else if (cp > t[mid].hi)
            lo = mid + 1;
        else
            return 1;
    }
    return 0;
}

static int width(uint32_t cp)
{
    if (cp < 0x300)
        return cp >= 0x80 && cp < 0xA0 ? 0 : 1;   /* C1 draws nothing */
    if (in(ZERO, sizeof ZERO / sizeof ZERO[0], cp))
        return 0;
    if (in(WIDE, sizeof WIDE / sizeof WIDE[0], cp))
        return 2;
    return 1;
}

/* DEC special graphics, 0x5f to 0x7e, as Unicode. */
static const uint16_t DEC_GRAPHICS[32] = {
    0x00A0, 0x25C6, 0x2592, 0x2409, 0x240C, 0x240D, 0x240A, 0x00B0,
    0x00B1, 0x2424, 0x240B, 0x2518, 0x2510, 0x250C, 0x2514, 0x253C,
    0x23BA, 0x23BB, 0x2500, 0x23BC, 0x23BD, 0x251C, 0x2524, 0x2534,
    0x252C, 0x2502, 0x2264, 0x2265, 0x03C0, 0x2260, 0x00A3, 0x00B7,
};

/* ---- Scrolling and the cursor ------------------------------------------ */

/* A row of the main screen kept in the scrollback, as it is now: the cells
 * past the current width made blank, so a window widened later shows
 * nothing stale beside it. */
static void keep_line(struct vt *vt, int r)
{
    size_t stride = (size_t)vt->cols_max;
    struct vt_cell *to = vt->sb + (size_t)vt->sb_head * stride;
    struct vt_cell e = { ' ', VT_COLOR_DEFAULT, VT_COLOR_DEFAULT, 0 };

    memcpy(to, cell(vt, r, 0), (size_t)vt->cols * sizeof *to);
    for (int c = vt->cols; c < vt->cols_max; c++)
        to[c] = e;
    vt->sb_head = (vt->sb_head + 1) % vt->sb_max;
    if (vt->sb_count < vt->sb_max)
        vt->sb_count++;
    vt->sb_pushed++;
}

/* Rows a..b of the screen move up by n (down when n is negative); what is
 * uncovered is blank. Rows leaving the top of the main screen are kept in
 * the scrollback, when there is one. */
static void scroll(struct vt *vt, int a, int b, int n)
{
    int h = b - a + 1;
    size_t stride = (size_t)vt->cols_max;
    struct vt_cell e = blank(vt);
    if (n > h) n = h;
    if (n < -h) n = -h;
    if (n > 0 && a == 0 && vt->sb_max > 0 && vt->screen == vt->main) {
        for (int r = 0; r < n; r++)
            keep_line(vt, r);
    }
    if (n > 0) {
        memmove(cell(vt, a, 0), cell(vt, a + n, 0),
                (size_t)(h - n) * stride * sizeof(struct vt_cell));
        for (int r = b - n + 1; r <= b; r++)
            fill(vt, r, 0, vt->cols, e);
    } else if (n < 0) {
        n = -n;
        memmove(cell(vt, a + n, 0), cell(vt, a, 0),
                (size_t)(h - n) * stride * sizeof(struct vt_cell));
        for (int r = a; r < a + n; r++)
            fill(vt, r, 0, vt->cols, e);
    }
    mark_range(vt, a, b);
}

static void index_down(struct vt *vt)
{
    if (vt->row == vt->bottom)
        scroll(vt, vt->top, vt->bottom, 1);
    else if (vt->row < vt->rows - 1)
        vt->row++;
}

static void index_up(struct vt *vt)
{
    if (vt->row == vt->top)
        scroll(vt, vt->top, vt->bottom, -1);
    else if (vt->row > 0)
        vt->row--;
}

/* Move to a row given in the program's terms - inside the region under
 * origin mode - and a column. */
static void move_to(struct vt *vt, int r, int c)
{
    if (vt->origin)
        r = clampi(r + vt->top, vt->top, vt->bottom);
    else
        r = clampi(r, 0, vt->rows - 1);
    vt->row = r;
    vt->col = clampi(c, 0, vt->cols - 1);
    vt->pending = 0;
}

static void tab_forward(struct vt *vt, int n)
{
    while (n-- > 0 && vt->col < vt->cols - 1) {
        do vt->col++; while (vt->col < vt->cols - 1 && !vt->tabs[vt->col]);
    }
    vt->pending = 0;
}

static void tab_back(struct vt *vt, int n)
{
    while (n-- > 0 && vt->col > 0) {
        do vt->col--; while (vt->col > 0 && !vt->tabs[vt->col]);
    }
    vt->pending = 0;
}

static void default_tabs(struct vt *vt, int from)
{
    for (int c = from; c < vt->cols_max; c++)
        vt->tabs[c] = c > 0 && c % 8 == 0;
}

static void save_cursor(struct vt *vt)
{
    struct vt_saved *s = &vt->saved[vt->alt_active];
    s->row = vt->row; s->col = vt->col; s->pending = vt->pending;
    s->fg = vt->fg; s->bg = vt->bg; s->attr = vt->attr;
    s->origin = vt->origin; s->graphics = vt->g0_graphics;
}

static void restore_cursor(struct vt *vt)
{
    struct vt_saved *s = &vt->saved[vt->alt_active];
    vt->row = clampi(s->row, 0, vt->rows - 1);
    vt->col = clampi(s->col, 0, vt->cols - 1);
    vt->pending = s->pending && vt->col == vt->cols - 1;
    vt->fg = s->fg; vt->bg = s->bg; vt->attr = s->attr;
    vt->origin = s->origin; vt->g0_graphics = s->graphics;
}

static void clear_screen(struct vt *vt, struct vt_cell *grid)
{
    struct vt_cell *keep = vt->screen;
    vt->screen = grid;
    for (int r = 0; r < vt->rows; r++)
        fill(vt, r, 0, vt->cols, blank(vt));
    vt->screen = keep;
}

static void use_screen(struct vt *vt, int alt)
{
    if (vt->alt_active == alt)
        return;
    vt->alt_active = alt;
    vt->screen = alt ? vt->alt : vt->main;
    mark_range(vt, 0, vt->rows - 1);
}

static void reset(struct vt *vt)
{
    vt->fg = vt->bg = VT_COLOR_DEFAULT;
    vt->attr = 0;
    vt->last_ch = ' ';
    vt->row = vt->col = vt->pending = 0;
    vt->cursor_visible = 1;
    vt->top = 0;
    vt->bottom = vt->rows - 1;
    vt->autowrap = 1;
    vt->origin = vt->insert = vt->newline = 0;
    vt->app_cursor = vt->app_keypad = vt->bracketed_paste = 0;
    vt->mouse = 0;
    vt->g0_graphics = vt->g1_graphics = 0;
    vt->alt_active = 0;
    vt->screen = vt->main;
    clear_screen(vt, vt->main);
    clear_screen(vt, vt->alt);
    default_tabs(vt, 0);
    memset(vt->saved, 0, sizeof vt->saved);
    vt->title[0] = 0;
    vt->title_changed = 1;
    vt->state = S_GROUND;
    vt->utf_need = 0;
}

/* ---- Printing ---------------------------------------------------------- */

static void print(struct vt *vt, uint32_t cp)
{
    if (vt->g0_graphics && cp >= 0x5f && cp <= 0x7e)
        cp = DEC_GRAPHICS[cp - 0x5f];
    int w = width(cp);
    if (w == 0)
        return;                         /* a combining mark: dropped */
    if (w == 2 && vt->cols < 2)
        w = 1;
    vt->last_ch = cp;

    if (vt->pending && vt->autowrap) {
        vt->col = 0;
        index_down(vt);
    }
    vt->pending = 0;
    if (w == 2 && vt->col == vt->cols - 1) {
        if (vt->autowrap) {             /* it does not fit: the next line */
            fill(vt, vt->row, vt->col, vt->cols, blank(vt));
            vt->col = 0;
            index_down(vt);
        } else {
            vt->col = vt->cols - 2;
        }
    }

    int r = vt->row, c = vt->col;
    if (vt->insert) {
        struct vt_cell *p = cell(vt, r, c);
        memmove(p + w, p, (size_t)(vt->cols - c - w) * sizeof *p);
    }
    struct vt_cell *p = cell(vt, r, c);
    /* Half of a wide character overwritten leaves the other half alone. */
    int fix = vt->insert || (p->attr & VT_CONT) || (p[w - 1].attr & VT_WIDE);
    p->ch = cp;
    p->fg = vt->fg;
    p->bg = vt->bg;
    p->attr = vt->attr | (w == 2 ? VT_WIDE : 0);
    if (w == 2) {
        p[1] = *p;
        p[1].ch = 0;
        p[1].attr = vt->attr | VT_CONT;
    }
    if (fix)
        fix_row(vt, r);
    mark(vt, r);

    vt->col += w;
    if (vt->col >= vt->cols) {
        vt->col = vt->cols - 1;
        vt->pending = vt->autowrap;
    }
}

/* ---- Replies ----------------------------------------------------------- */

static void put(struct vt *vt, const char *s, size_t n)
{
    if (vt->reply_len + n > VT_REPLY_MAX)
        return;                         /* nobody is reading: dropped */
    memcpy(vt->reply + vt->reply_len, s, n);
    vt->reply_len += n;
}

static size_t fmt_uint(char *out, unsigned v)
{
    char tmp[12];
    size_t n = 0, i = 0;
    do tmp[n++] = (char)('0' + v % 10); while ((v /= 10) && n < sizeof tmp);
    while (n) out[i++] = tmp[--n];
    return i;
}

static void report_position(struct vt *vt, int private)
{
    char buf[32];
    size_t n = 0;
    int r = vt->row - (vt->origin ? vt->top : 0);
    buf[n++] = 0x1b; buf[n++] = '[';
    if (private) buf[n++] = '?';
    n += fmt_uint(buf + n, (unsigned)r + 1);
    buf[n++] = ';';
    n += fmt_uint(buf + n, (unsigned)vt->col + 1);
    buf[n++] = 'R';
    put(vt, buf, n);
}

/* ---- Controls and escapes ---------------------------------------------- */

static void execute(struct vt *vt, uint8_t b)
{
    switch (b) {
    case 0x07: vt->bells++; break;
    case 0x08:
        if (vt->col > 0) vt->col--;
        vt->pending = 0;
        break;
    case 0x09: tab_forward(vt, 1); break;
    case 0x0a: case 0x0b: case 0x0c:
        index_down(vt);
        if (vt->newline) vt->col = 0;
        vt->pending = 0;
        break;
    case 0x0d: vt->col = 0; vt->pending = 0; break;
    default: break;                     /* SO, SI and the rest: ignored */
    }
}

static void esc_dispatch(struct vt *vt, uint8_t final)
{
    if (vt->ninter > 1)
        return;
    if (vt->ninter == 1) {
        uint8_t i = vt->inter[0];
        if (i == '(' || i == ')') {
            int g = final == '0';
            if (final != '0' && final != 'B' && final != 'A' && final != 'U')
                return;
            if (i == '(') vt->g0_graphics = g; else vt->g1_graphics = g;
        } else if (i == '#' && final == '8') {   /* DECALN: the screen of Es */
            struct vt_cell e = { 'E', VT_COLOR_DEFAULT, VT_COLOR_DEFAULT, 0 };
            for (int r = 0; r < vt->rows; r++)
                fill(vt, r, 0, vt->cols, e);
        }
        return;
    }
    switch (final) {
    case '7': save_cursor(vt); break;
    case '8': restore_cursor(vt); break;
    case 'D': index_down(vt); vt->pending = 0; break;
    case 'E': vt->col = 0; index_down(vt); vt->pending = 0; break;
    case 'M': index_up(vt); vt->pending = 0; break;
    case 'H': vt->tabs[vt->col] = 1; break;
    case 'c': reset(vt); break;
    case '=': vt->app_keypad = 1; break;
    case '>': vt->app_keypad = 0; break;
    default: break;
    }
}

/* ---- CSI --------------------------------------------------------------- */

static unsigned param(const struct vt *vt, int i, unsigned def)
{
    int n = vt->nparam < VT_PARAMS ? vt->nparam : VT_PARAMS;
    return i < n && vt->params[i] ? vt->params[i] : def;
}

/* A count, at least one and no more than `max`. */
static int count(const struct vt *vt, int i, int max)
{
    unsigned v = param(vt, i, 1);
    return v > (unsigned)max ? max : (int)v;
}

static int is_colon(const struct vt *vt, int i)
{
    return i < VT_PARAMS && (vt->colon >> i) & 1;
}

/* 38, 48 and 58's colour, from parameter i (the 38) on; how many more
 * parameters it used. Both the ';' and the ':' forms. */
static int ext_color(const struct vt *vt, int i, int n, uint32_t *out)
{
    if (i + 1 < n && is_colon(vt, i + 1)) {
        int k = 0;
        while (i + 1 + k < n && is_colon(vt, i + 1 + k)) k++;
        unsigned sel = vt->params[i + 1];
        if (sel == 5 && k >= 2) {
            *out = VT_INDEX(vt->params[i + 2] > 255 ? 255 : vt->params[i + 2]);
        } else if (sel == 2 && k >= 4) {
            int at = k >= 5 ? i + 3 : i + 2;     /* a colour space id first */
            unsigned r = vt->params[at], g = vt->params[at + 1],
                     b = vt->params[at + 2];
            *out = VT_RGB(r > 255 ? 255 : r, g > 255 ? 255 : g, b > 255 ? 255 : b);
        }
        return k;
    }
    if (i + 2 < n && vt->params[i + 1] == 5) {
        *out = VT_INDEX(vt->params[i + 2] > 255 ? 255 : vt->params[i + 2]);
        return 2;
    }
    if (i + 4 < n && vt->params[i + 1] == 2) {
        unsigned r = vt->params[i + 2], g = vt->params[i + 3],
                 b = vt->params[i + 4];
        *out = VT_RGB(r > 255 ? 255 : r, g > 255 ? 255 : g, b > 255 ? 255 : b);
        return 4;
    }
    return n - i - 1;                    /* malformed: the rest is its */
}

static void sgr(struct vt *vt)
{
    int n = vt->nparam < VT_PARAMS ? vt->nparam : VT_PARAMS;
    if (n == 0) n = 1;                   /* CSI m is CSI 0 m */
    for (int i = 0; i < n; i++) {
        unsigned p = vt->params[i];
        uint32_t c, ignored;
        switch (p) {
        case 0: vt->fg = vt->bg = VT_COLOR_DEFAULT; vt->attr = 0; break;
        case 1: vt->attr |= VT_BOLD; break;
        case 2: vt->attr |= VT_DIM; break;
        case 3: vt->attr |= VT_ITALIC; break;
        case 4:
            if (i + 1 < n && is_colon(vt, i + 1) && vt->params[i + 1] == 0)
                vt->attr &= ~(uint32_t)VT_UNDERLINE;
            else
                vt->attr |= VT_UNDERLINE;
            break;
        case 5: case 6: vt->attr |= VT_BLINK; break;
        case 7: vt->attr |= VT_REVERSE; break;
        case 8: vt->attr |= VT_INVISIBLE; break;
        case 9: vt->attr |= VT_STRIKE; break;
        case 21: vt->attr |= VT_UNDERLINE; break;
        case 22: vt->attr &= ~(uint32_t)(VT_BOLD | VT_DIM); break;
        case 23: vt->attr &= ~(uint32_t)VT_ITALIC; break;
        case 24: vt->attr &= ~(uint32_t)VT_UNDERLINE; break;
        case 25: vt->attr &= ~(uint32_t)VT_BLINK; break;
        case 27: vt->attr &= ~(uint32_t)VT_REVERSE; break;
        case 28: vt->attr &= ~(uint32_t)VT_INVISIBLE; break;
        case 29: vt->attr &= ~(uint32_t)VT_STRIKE; break;
        case 38: c = vt->fg; i += ext_color(vt, i, n, &c); vt->fg = c; continue;
        case 48: c = vt->bg; i += ext_color(vt, i, n, &c); vt->bg = c; continue;
        case 58: i += ext_color(vt, i, n, &ignored); continue;
        case 39: vt->fg = VT_COLOR_DEFAULT; break;
        case 49: vt->bg = VT_COLOR_DEFAULT; break;
        default:
            if (p >= 30 && p <= 37) vt->fg = VT_INDEX(p - 30);
            else if (p >= 40 && p <= 47) vt->bg = VT_INDEX(p - 40);
            else if (p >= 90 && p <= 97) vt->fg = VT_INDEX(p - 90 + 8);
            else if (p >= 100 && p <= 107) vt->bg = VT_INDEX(p - 100 + 8);
            break;
        }
        while (i + 1 < n && is_colon(vt, i + 1))   /* 4:3 and the like */
            i++;
    }
}

static void set_private(struct vt *vt, unsigned mode, int on)
{
    switch (mode) {
    case 1: vt->app_cursor = on; break;
    case 6: vt->origin = on; move_to(vt, 0, 0); break;
    case 7: vt->autowrap = on; if (!on) vt->pending = 0; break;
    case 25: vt->cursor_visible = on; break;
    case 47: use_screen(vt, on); break;
    case 1047:
        if (on) {
            use_screen(vt, 1);
        } else if (vt->alt_active) {
            clear_screen(vt, vt->alt);
            use_screen(vt, 0);
        }
        break;
    case 1048: if (on) save_cursor(vt); else restore_cursor(vt); break;
    case 1049:
        if (on && !vt->alt_active) {
            save_cursor(vt);
            use_screen(vt, 1);
            clear_screen(vt, vt->alt);
        } else if (!on && vt->alt_active) {
            use_screen(vt, 0);
            restore_cursor(vt);
        }
        break;
    case 1000: case 1002: case 1003: case 1006: {
        int bit = mode == 1000 ? VT_MOUSE_CLICK : mode == 1002 ? VT_MOUSE_DRAG :
                  mode == 1003 ? VT_MOUSE_MOTION : VT_MOUSE_SGR;
        if (on) vt->mouse |= bit; else vt->mouse &= ~bit;
        break;
    }
    case 2004: vt->bracketed_paste = on; break;
    default: break;
    }
}

static void erase_display(struct vt *vt, unsigned how)
{
    struct vt_cell e = blank(vt);
    switch (how) {
    case 0:
        fill(vt, vt->row, vt->col, vt->cols, e);
        fix_row(vt, vt->row);
        for (int r = vt->row + 1; r < vt->rows; r++)
            fill(vt, r, 0, vt->cols, e);
        break;
    case 1:
        for (int r = 0; r < vt->row; r++)
            fill(vt, r, 0, vt->cols, e);
        fill(vt, vt->row, 0, vt->col + 1, e);
        fix_row(vt, vt->row);
        break;
    case 2:
        for (int r = 0; r < vt->rows; r++)
            fill(vt, r, 0, vt->cols, e);
        break;
    case 3:                             /* the scrollback, as xterm's */
        vt_clear_scrollback(vt);
        break;
    default: break;
    }
    vt->pending = 0;
}

static void erase_line(struct vt *vt, unsigned how)
{
    struct vt_cell e = blank(vt);
    if (how == 0) fill(vt, vt->row, vt->col, vt->cols, e);
    else if (how == 1) fill(vt, vt->row, 0, vt->col + 1, e);
    else if (how == 2) fill(vt, vt->row, 0, vt->cols, e);
    fix_row(vt, vt->row);
    vt->pending = 0;
}

static void csi_dispatch(struct vt *vt, uint8_t final)
{
    int rows = vt->rows, cols = vt->cols;
    int r = vt->row, c = vt->col;
    int n = vt->nparam < VT_PARAMS ? vt->nparam : VT_PARAMS;

    if (vt->ninter > 1)
        return;
    if (vt->ninter == 1) {
        if (vt->inter[0] == '!' && final == 'p' && !vt->priv) {   /* DECSTR */
            vt->cursor_visible = 1; vt->origin = vt->insert = 0;
            vt->autowrap = 1; vt->app_cursor = vt->app_keypad = 0;
            vt->top = 0; vt->bottom = rows - 1;
            vt->fg = vt->bg = VT_COLOR_DEFAULT; vt->attr = 0;
            vt->g0_graphics = vt->g1_graphics = 0;
            memset(&vt->saved[vt->alt_active], 0, sizeof vt->saved[0]);
        }
        return;                         /* DECSCUSR and the rest: ignored */
    }
    if (vt->priv == '?') {
        switch (final) {
        case 'h': case 'l':
            for (int i = 0; i < (n ? n : 1); i++)
                set_private(vt, vt->params[i], final == 'h');
            break;
        case 'n': if (param(vt, 0, 0) == 6) report_position(vt, 1); break;
        case 'J': erase_display(vt, param(vt, 0, 0)); break;
        case 'K': erase_line(vt, param(vt, 0, 0)); break;
        default: break;
        }
        return;
    }
    if (vt->priv == '>') {
        if (final == 'c' && param(vt, 0, 0) == 0)
            put(vt, "\033[>1;10;0c", 10);
        return;
    }
    if (vt->priv)
        return;

    switch (final) {
    case 'A': {                         /* CUU, stopping at the region's top */
        int lim = r >= vt->top ? vt->top : 0;
        vt->row = clampi(r - count(vt, 0, rows), lim, rows - 1);
        vt->pending = 0;
        break;
    }
    case 'B': case 'e': {               /* CUD, VPR */
        int lim = r <= vt->bottom ? vt->bottom : rows - 1;
        vt->row = clampi(r + count(vt, 0, rows), 0, lim);
        vt->pending = 0;
        break;
    }
    case 'C': case 'a':                 /* CUF, HPR */
        vt->col = clampi(c + count(vt, 0, cols), 0, cols - 1);
        vt->pending = 0;
        break;
    case 'D':                           /* CUB */
        vt->col = clampi(c - count(vt, 0, cols), 0, cols - 1);
        vt->pending = 0;
        break;
    case 'E': case 'F': {               /* CNL, CPL */
        if (final == 'E') {
            int lim = r <= vt->bottom ? vt->bottom : rows - 1;
            vt->row = clampi(r + count(vt, 0, rows), 0, lim);
        } else {
            int lim = r >= vt->top ? vt->top : 0;
            vt->row = clampi(r - count(vt, 0, rows), lim, rows - 1);
        }
        vt->col = 0;
        vt->pending = 0;
        break;
    }
    case 'G': case '`':                 /* CHA, HPA */
        vt->col = count(vt, 0, cols) - 1;
        vt->pending = 0;
        break;
    case 'H': case 'f':                 /* CUP, HVP */
        move_to(vt, count(vt, 0, rows) - 1, count(vt, 1, cols) - 1);
        break;
    case 'd':                           /* VPA */
        move_to(vt, count(vt, 0, rows) - 1, c);
        break;
    case 'I': tab_forward(vt, count(vt, 0, cols)); break;
    case 'Z': tab_back(vt, count(vt, 0, cols)); break;
    case 'J': erase_display(vt, param(vt, 0, 0)); break;
    case 'K': erase_line(vt, param(vt, 0, 0)); break;
    case 'L': case 'M':                 /* IL, DL: only inside the region */
        if (r >= vt->top && r <= vt->bottom) {
            int k = count(vt, 0, vt->bottom - r + 1);
            scroll(vt, r, vt->bottom, final == 'L' ? -k : k);
            vt->col = 0;
        }
        vt->pending = 0;
        break;
    case '@': case 'P': {               /* ICH, DCH */
        int k = count(vt, 0, cols - c);
        struct vt_cell *p = cell(vt, r, c);
        if (final == '@') {
            memmove(p + k, p, (size_t)(cols - c - k) * sizeof *p);
            fill(vt, r, c, c + k, blank(vt));
        } else {
            memmove(p, p + k, (size_t)(cols - c - k) * sizeof *p);
            fill(vt, r, cols - k, cols, blank(vt));
        }
        fix_row(vt, r);
        vt->pending = 0;
        break;
    }
    case 'X':                           /* ECH */
        fill(vt, r, c, c + count(vt, 0, cols - c), blank(vt));
        fix_row(vt, r);
        vt->pending = 0;
        break;
    case 'S':                           /* SU */
        scroll(vt, vt->top, vt->bottom, count(vt, 0, rows));
        break;
    case 'T':                           /* SD; with five, mouse tracking */
        if (n <= 1)
            scroll(vt, vt->top, vt->bottom, -count(vt, 0, rows));
        break;
    case 'b': {                         /* REP: at most a screenful */
        int k = count(vt, 0, rows * cols);
        while (k--) print(vt, vt->last_ch);
        break;
    }
    case 'c':
        if (param(vt, 0, 0) == 0)
            put(vt, "\033[?62;22c", 9);
        break;
    case 'g':                           /* TBC */
        if (param(vt, 0, 0) == 0) vt->tabs[c] = 0;
        else if (param(vt, 0, 0) == 3) memset(vt->tabs, 0, (size_t)vt->cols_max);
        break;
    case 'h': case 'l':                 /* SM, RM */
        for (int i = 0; i < n; i++) {
            if (vt->params[i] == 4) vt->insert = final == 'h';
            if (vt->params[i] == 20) vt->newline = final == 'h';
        }
        break;
    case 'm': sgr(vt); break;
    case 'n':
        if (param(vt, 0, 0) == 5) put(vt, "\033[0n", 4);
        else if (param(vt, 0, 0) == 6) report_position(vt, 0);
        break;
    case 'r': {                         /* DECSTBM */
        int t = (int)param(vt, 0, 1), b = (int)param(vt, 1, (unsigned)rows);
        if (b > rows) b = rows;
        if (t < b) {
            vt->top = t - 1;
            vt->bottom = b - 1;
            move_to(vt, 0, 0);
        }
        break;
    }
    case 's': save_cursor(vt); break;
    case 'u': restore_cursor(vt); break;
    default: break;
    }
}

/* ---- OSC --------------------------------------------------------------- */

static void osc_dispatch(struct vt *vt)
{
    size_t i = 0;
    unsigned code = 0;
    while (i < vt->osc_len && vt->osc[i] >= '0' && vt->osc[i] <= '9' && i < 6)
        code = code * 10 + (unsigned)(vt->osc[i++] - '0');
    if (i == 0 || i >= vt->osc_len || vt->osc[i] != ';')
        return;
    i++;
    if (code == 0 || code == 2) {
        size_t n = vt->osc_len - i;
        if (n > VT_TITLE_MAX - 1) n = VT_TITLE_MAX - 1;
        memcpy(vt->title, vt->osc + i, n);
        vt->title[n] = 0;
        vt->title_changed = 1;
    }
}

/* ---- The state machine ------------------------------------------------- */

static void clear_seq(struct vt *vt)
{
    memset(vt->params, 0, sizeof vt->params);
    vt->nparam = 0;
    vt->colon = 0;
    vt->priv = 0;
    vt->ninter = 0;
}

static void collect(struct vt *vt, uint8_t b)
{
    if (vt->ninter < 2)
        vt->inter[vt->ninter] = b;
    if (vt->ninter < 3)
        vt->ninter++;                   /* a third makes it unknown */
}

static void param_byte(struct vt *vt, uint8_t b)
{
    if (vt->nparam == 0)
        vt->nparam = 1;
    if (b == ';' || b == ':') {
        if (vt->nparam <= VT_PARAMS)
            vt->nparam++;
        if (b == ':' && vt->nparam <= VT_PARAMS)
            vt->colon |= 1u << (vt->nparam - 1);
        return;
    }
    if (vt->nparam <= VT_PARAMS) {
        uint32_t *p = &vt->params[vt->nparam - 1];
        uint32_t v = *p * 10 + (uint32_t)(b - '0');
        *p = v > PARAM_MAX ? PARAM_MAX : v;
    }
}

/* A UTF-8 sequence cut short: what was read of it is one U+FFFD. */
static void utf_abandon(struct vt *vt)
{
    if (vt->utf_need) {
        vt->utf_need = 0;
        print(vt, 0xFFFD);
    }
}

static void utf_byte(struct vt *vt, uint8_t b)
{
    if (vt->utf_need) {
        if ((b & 0xC0) == 0x80) {
            vt->utf_cp = (vt->utf_cp << 6) | (b & 0x3F);
            if (--vt->utf_need == 0) {
                uint32_t cp = vt->utf_cp;
                static const uint32_t MIN[4] = { 0, 0x80, 0x800, 0x10000 };
                if (cp < MIN[vt->utf_len - 1] || cp > 0x10FFFF ||
                    (cp >= 0xD800 && cp <= 0xDFFF))
                    cp = 0xFFFD;
                print(vt, cp);
            }
            return;
        }
        utf_abandon(vt);                /* and b starts afresh below */
    }
    if (b >= 0xC2 && b <= 0xDF) { vt->utf_cp = b & 0x1F; vt->utf_need = 1; vt->utf_len = 2; }
    else if (b >= 0xE0 && b <= 0xEF) { vt->utf_cp = b & 0x0F; vt->utf_need = 2; vt->utf_len = 3; }
    else if (b >= 0xF0 && b <= 0xF4) { vt->utf_cp = b & 0x07; vt->utf_need = 3; vt->utf_len = 4; }
    else print(vt, 0xFFFD);            /* a stray continuation, C0, C1, F5-FF */
}

static void byte(struct vt *vt, uint8_t b)
{
    /* What every state does with CAN, SUB and ESC. */
    if (b == 0x18 || b == 0x1A) {
        utf_abandon(vt);
        vt->state = S_GROUND;
        return;
    }
    if (b == 0x1B) {
        utf_abandon(vt);
        if (vt->state == S_OSC)
            osc_dispatch(vt);
        vt->state = S_ESC;
        clear_seq(vt);
        return;
    }

    switch (vt->state) {
    case S_GROUND:
        if (b >= 0x80) { utf_byte(vt, b); break; }
        utf_abandon(vt);
        if (b < 0x20) execute(vt, b);
        else if (b != 0x7f) print(vt, b);
        break;
    case S_ESC:
        if (b < 0x20) execute(vt, b);
        else if (b < 0x30) { collect(vt, b); vt->state = S_ESC_INT; }
        else if (b == '[') vt->state = S_CSI_ENTRY;
        else if (b == ']') { vt->osc_len = 0; vt->state = S_OSC; }
        else if (b == 'P' || b == 'X' || b == '^' || b == '_') vt->state = S_STRING;
        else if (b < 0x7f) { esc_dispatch(vt, b); vt->state = S_GROUND; }
        else if (b >= 0x80) vt->state = S_GROUND;
        break;
    case S_ESC_INT:
        if (b < 0x20) execute(vt, b);
        else if (b < 0x30) collect(vt, b);
        else if (b < 0x7f) { esc_dispatch(vt, b); vt->state = S_GROUND; }
        else if (b >= 0x80) vt->state = S_GROUND;
        break;
    case S_CSI_ENTRY:
    case S_CSI_PARAM:
        if (b < 0x20) execute(vt, b);
        else if (b < 0x30) { collect(vt, b); vt->state = S_CSI_INT; }
        else if (b <= ';' || b == ':' || (b >= '0' && b <= '9')) {
            param_byte(vt, b);
            vt->state = S_CSI_PARAM;
        } else if (b < 0x40) {          /* '<' to '?': only first */
            if (vt->state == S_CSI_ENTRY) { vt->priv = b; vt->state = S_CSI_PARAM; }
            else vt->state = S_CSI_IGNORE;
        } else if (b < 0x7f) { csi_dispatch(vt, b); vt->state = S_GROUND; }
        else if (b >= 0x80) vt->state = S_CSI_IGNORE;
        break;
    case S_CSI_INT:
        if (b < 0x20) execute(vt, b);
        else if (b < 0x30) collect(vt, b);
        else if (b < 0x40) vt->state = S_CSI_IGNORE;
        else if (b < 0x7f) { csi_dispatch(vt, b); vt->state = S_GROUND; }
        else if (b >= 0x80) vt->state = S_CSI_IGNORE;
        break;
    case S_CSI_IGNORE:
        if (b < 0x20) execute(vt, b);
        else if (b >= 0x40 && b < 0x7f) vt->state = S_GROUND;
        break;
    case S_OSC:
        if (b == 0x07) { osc_dispatch(vt); vt->state = S_GROUND; }
        else if (b >= 0x20 && vt->osc_len < VT_OSC_MAX) vt->osc[vt->osc_len++] = b;
        break;
    default:                            /* S_STRING: swallowed to ST */
        break;
    }
}

/* ---- The door ---------------------------------------------------------- */

static size_t grid_cells(int rows_max, int cols_max)
{
    return (size_t)rows_max * (size_t)cols_max;
}

size_t vt_memsize_lines(int rows_max, int cols_max, int lines)
{
    if (rows_max < 1 || cols_max < 1 || lines < 0)
        return 0;
    return (2 * grid_cells(rows_max, cols_max) + grid_cells(lines, cols_max)) *
           sizeof(struct vt_cell) + (size_t)rows_max + (size_t)cols_max + 16;
}

size_t vt_memsize(int rows_max, int cols_max)
{
    return vt_memsize_lines(rows_max, cols_max, 0);
}

int vt_init(struct vt *vt, void *mem, size_t bytes,
            int rows_max, int cols_max, int rows, int cols)
{
    return vt_init_lines(vt, mem, bytes, rows_max, cols_max, rows, cols, 0);
}

int vt_init_lines(struct vt *vt, void *mem, size_t bytes,
                  int rows_max, int cols_max, int rows, int cols, int lines)
{
    size_t need = vt_memsize_lines(rows_max, cols_max, lines);
    if (!need || bytes < need || rows < 1 || cols < 1 ||
        rows > rows_max || cols > cols_max)
        return -1;
    memset(vt, 0, sizeof *vt);
    uintptr_t p = ((uintptr_t)mem + 15) & ~(uintptr_t)15;
    size_t g = grid_cells(rows_max, cols_max);
    vt->main = (struct vt_cell *)p;
    vt->alt = vt->main + g;
    vt->sb = vt->alt + g;
    vt->sb_max = lines;
    vt->dirty = (uint8_t *)(vt->sb + grid_cells(lines, cols_max));
    vt->tabs = vt->dirty + rows_max;
    vt->rows_max = rows_max;
    vt->cols_max = cols_max;
    vt->rows = rows;
    vt->cols = cols;
    reset(vt);
    vt->title_changed = 0;
    return 0;
}

void vt_input(struct vt *vt, const uint8_t *bytes, size_t n)
{
    for (size_t i = 0; i < n; i++)
        byte(vt, bytes[i]);
}

int vt_resize(struct vt *vt, int rows, int cols)
{
    if (rows < 1 || cols < 1 || rows > vt->rows_max || cols > vt->cols_max)
        return -1;
    struct vt_cell e = { ' ', VT_COLOR_DEFAULT, VT_COLOR_DEFAULT, 0 };
    struct vt_cell *keep = vt->screen;
    for (int s = 0; s < 2; s++) {
        vt->screen = s ? vt->alt : vt->main;
        for (int r = 0; r < rows; r++) {
            if (r >= vt->rows)
                fill(vt, r, 0, cols, e);
            else if (cols > vt->cols)
                fill(vt, r, vt->cols, cols, e);
        }
    }
    vt->screen = keep;
    if (cols > vt->cols)
        default_tabs(vt, vt->cols);
    vt->rows = rows;
    vt->cols = cols;
    for (int s = 0; s < 2; s++) {
        vt->screen = s ? vt->alt : vt->main;
        for (int r = 0; r < rows; r++)
            fix_row(vt, r);             /* a wide character cut in two */
    }
    vt->screen = keep;
    vt->top = 0;
    vt->bottom = rows - 1;
    vt->row = clampi(vt->row, 0, rows - 1);
    vt->col = clampi(vt->col, 0, cols - 1);
    vt->pending = 0;
    for (int s = 0; s < 2; s++) {
        vt->saved[s].row = clampi(vt->saved[s].row, 0, rows - 1);
        vt->saved[s].col = clampi(vt->saved[s].col, 0, cols - 1);
    }
    mark_range(vt, 0, rows - 1);
    return 0;
}

const struct vt_cell *vt_row(const struct vt *vt, int row)
{
    return &vt->screen[(size_t)clampi(row, 0, vt->rows - 1) * (size_t)vt->cols_max];
}

int vt_scrollback(const struct vt *vt)
{
    return vt->sb_count;
}

const struct vt_cell *vt_line(const struct vt *vt, int row)
{
    if (row >= 0 || vt->sb_count == 0)
        return vt_row(vt, row < 0 ? 0 : row);
    int back = -row;                    /* 1: the newest kept */
    if (back > vt->sb_count)
        back = vt->sb_count;
    int at = (vt->sb_head - back + vt->sb_max) % vt->sb_max;
    return vt->sb + (size_t)at * (size_t)vt->cols_max;
}

void vt_clear_scrollback(struct vt *vt)
{
    vt->sb_count = 0;
    vt->sb_head = 0;
}

int vt_take_dirty(struct vt *vt, int row)
{
    if (row < 0 || row >= vt->rows)
        return 0;
    int d = vt->dirty[row];
    vt->dirty[row] = 0;
    return d;
}

size_t vt_reply(struct vt *vt, uint8_t *out, size_t max)
{
    size_t n = vt->reply_len < max ? vt->reply_len : max;
    memcpy(out, vt->reply, n);
    memmove(vt->reply, vt->reply + n, vt->reply_len - n);
    vt->reply_len -= n;
    return n;
}

int vt_key(const struct vt *vt, int key, int mods, uint8_t out[16])
{
    /* Keys sent as CSI number ~, and keys sent as a letter. */
    static const uint8_t TILDE[] = {
        [VT_KEY_INSERT] = 2, [VT_KEY_DELETE] = 3, [VT_KEY_PGUP] = 5,
        [VT_KEY_PGDN] = 6, [VT_KEY_F5] = 15, [VT_KEY_F6] = 17,
        [VT_KEY_F7] = 18, [VT_KEY_F8] = 19, [VT_KEY_F9] = 20,
        [VT_KEY_F10] = 21, [VT_KEY_F11] = 23, [VT_KEY_F12] = 24,
    };
    static const char LETTER[] = {
        [VT_KEY_UP] = 'A', [VT_KEY_DOWN] = 'B', [VT_KEY_RIGHT] = 'C',
        [VT_KEY_LEFT] = 'D', [VT_KEY_HOME] = 'H', [VT_KEY_END] = 'F',
        [VT_KEY_F1] = 'P', [VT_KEY_F2] = 'Q', [VT_KEY_F3] = 'R',
        [VT_KEY_F4] = 'S',
    };
    int m = (mods & 7) ? (mods & 7) + 1 : 0;
    int n = 0;

    switch (key) {
    case VT_KEY_ENTER: out[0] = '\r'; return 1;
    case VT_KEY_BACKSPACE: out[0] = 0x7f; return 1;
    case VT_KEY_ESCAPE: out[0] = 0x1b; return 1;
    case VT_KEY_TAB:
        if (mods & VT_MOD_SHIFT) { memcpy(out, "\033[Z", 3); return 3; }
        out[0] = '\t';
        return 1;
    default: break;
    }
    if (key <= 0 || key > VT_KEY_F12)
        return 0;
    out[n++] = 0x1b;
    if (key < (int)sizeof LETTER && LETTER[key]) {
        int ss3 = key >= VT_KEY_F1 || vt->app_cursor;
        if (m) {
            memcpy(out + n, "[1;", 3);
            n += 3;
            out[n++] = (uint8_t)('0' + m);
        } else {
            out[n++] = ss3 ? 'O' : '[';
        }
        out[n++] = (uint8_t)LETTER[key];
        return n;
    }
    out[n++] = '[';
    char num[4];
    size_t k = fmt_uint(num, TILDE[key]);
    memcpy(out + n, num, k);
    n += (int)k;
    if (m) {
        out[n++] = ';';
        out[n++] = (uint8_t)('0' + m);
    }
    out[n++] = '~';
    return n;
}

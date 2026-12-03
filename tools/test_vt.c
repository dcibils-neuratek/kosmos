/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The VT Kit's host test (`user/include/vt.h`, `docs/ssh.md` S7). Three
 * parts. Each feature, fed the sequence a program would write and held to
 * the exact text, attributes and cursor it should leave. Then sessions of
 * `vi`, `less` and `top` recorded from a pseudo-terminal on the Mac
 * (`tools/vt/record.py` made them), replayed and held to what those
 * programs drew - and replayed again a byte at a time, which must leave
 * exactly the same terminal. Then a few million random bytes, biased
 * towards escape sequences, with the invariants checked after every
 * chunk: the cursor inside the grid, the region inside the screen, every
 * wide character whole.
 *
 *   cc -std=c11 -O2 -Wall -Wextra -Werror -Iuser/include \
 *      tools/test_vt.c user/kits/vt/vt.c -o test_vt && ./test_vt
 *
 * Run from the repository's top, or give the recordings' folder as the
 * first argument. `./test_vt dump FILE` prints the screen a file leaves.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "vt.h"

#define ROWS_MAX 60
#define COLS_MAX 160

static unsigned char mem_a[ROWS_MAX * COLS_MAX * 2 * sizeof(struct vt_cell) +
                           ROWS_MAX + COLS_MAX + 16];
static unsigned char mem_b[sizeof mem_a];
static struct vt T, U;
static int failures, checks;
static const char *dir = "tools/vt";

#define CHECK(cond) check((cond), #cond, __FILE__, __LINE__)

static void check(int ok, const char *what, const char *file, int line)
{
    checks++;
    if (!ok) {
        failures++;
        printf("FAIL %s:%d: %s\n", file, line, what);
    }
}

static struct vt *fresh(void)
{
    if (vt_init(&T, mem_a, sizeof mem_a, ROWS_MAX, COLS_MAX, 24, 80) != 0) {
        printf("vt_init refused\n");
        exit(1);
    }
    return &T;
}

static void feed(struct vt *vt, const char *s)
{
    vt_input(vt, (const uint8_t *)s, strlen(s));
}

static size_t utf8(char *out, uint32_t cp)
{
    if (cp < 0x80) { out[0] = (char)cp; return 1; }
    if (cp < 0x800) {
        out[0] = (char)(0xC0 | cp >> 6); out[1] = (char)(0x80 | (cp & 0x3F));
        return 2;
    }
    if (cp < 0x10000) {
        out[0] = (char)(0xE0 | cp >> 12); out[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
        out[2] = (char)(0x80 | (cp & 0x3F));
        return 3;
    }
    out[0] = (char)(0xF0 | cp >> 18); out[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
    out[2] = (char)(0x80 | ((cp >> 6) & 0x3F)); out[3] = (char)(0x80 | (cp & 0x3F));
    return 4;
}

/* A row as UTF-8, its trailing blanks dropped and wide characters once. */
static const char *row(struct vt *vt, int r)
{
    static char buf[COLS_MAX * 4 + 1];
    const struct vt_cell *c = vt_row(vt, r);
    size_t n = 0, end = 0;
    for (int i = 0; i < vt->cols; i++) {
        if (c[i].attr & VT_CONT)
            continue;
        n += utf8(buf + n, c[i].ch);
        if (c[i].ch != ' ')
            end = n;
    }
    buf[end] = 0;
    return buf;
}

#define ROW(vt, r, want) row_is((vt), (r), (want), __FILE__, __LINE__)

static void row_is(struct vt *vt, int r, const char *want, const char *file, int line)
{
    const char *got = row(vt, r);
    checks++;
    if (strcmp(got, want) != 0) {
        failures++;
        printf("FAIL %s:%d: row %d\n  want \"%s\"\n  got  \"%s\"\n", file, line, r, want, got);
    }
}

#define AT(vt, r, c) at_is((vt), (r), (c), __FILE__, __LINE__)

static void at_is(struct vt *vt, int r, int c, const char *file, int line)
{
    checks++;
    if (vt->row != r || vt->col != c) {
        failures++;
        printf("FAIL %s:%d: cursor want (%d,%d) got (%d,%d)\n", file, line,
               r, c, vt->row, vt->col);
    }
}

#define REPLY(vt, want) reply_is((vt), (want), __FILE__, __LINE__)

static void reply_is(struct vt *vt, const char *want, const char *file, int line)
{
    uint8_t buf[VT_REPLY_MAX + 1];
    size_t n = vt_reply(vt, buf, VT_REPLY_MAX);
    buf[n] = 0;
    checks++;
    if (strcmp((char *)buf, want) != 0) {
        failures++;
        printf("FAIL %s:%d: reply want \"%s\" got \"%s\"\n", file, line, want + 1, buf + 1);
    }
}

#define KEY(vt, k, m, want) key_is((vt), (k), (m), (want), __FILE__, __LINE__)

static void key_is(struct vt *vt, int k, int m, const char *want, const char *file, int line)
{
    uint8_t out[17];
    int n = vt_key(vt, k, m, out);
    out[n] = 0;
    checks++;
    if (strcmp((char *)out, want) != 0) {
        failures++;
        printf("FAIL %s:%d: key %d mods %d want \"%s\" got \"%s\"\n", file, line,
               k, m, want + 1, out + 1);
    }
}

static const struct vt_cell *cell_at(struct vt *vt, int r, int c)
{
    return &vt_row(vt, r)[c];
}

/* Rows numbered r0, r1, ... down the screen. */
static void numbered(struct vt *vt)
{
    char s[16];
    feed(vt, "\033[H");
    for (int r = 0; r < vt->rows; r++) {
        snprintf(s, sizeof s, "\033[%d;1Hr%d", r + 1, r);
        feed(vt, s);
    }
}

/* ---- Features ---------------------------------------------------------- */

static void test_text_and_wrap(void)
{
    struct vt *vt = fresh();
    feed(vt, "hello\r\nworld");
    ROW(vt, 0, "hello");
    ROW(vt, 1, "world");
    AT(vt, 1, 5);

    /* The last column: the cursor stays there with a wrap pending, and the
     * next character goes to the next line. */
    vt = fresh();
    char line[81];
    memset(line, 'a', 80); line[80] = 0;
    feed(vt, line);
    AT(vt, 0, 79);
    CHECK(vt->pending == 1);
    feed(vt, "b");
    ROW(vt, 1, "b");
    AT(vt, 1, 1);

    /* CR LF after a full line is one line down, not two. */
    vt = fresh();
    feed(vt, line);
    feed(vt, "\r\nx");
    ROW(vt, 1, "x");
    ROW(vt, 2, "");
    /* A cursor movement cancels the pending wrap. */
    vt = fresh();
    feed(vt, line);
    feed(vt, "\033[1D" "Z");
    ROW(vt, 0, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaZa");
    ROW(vt, 1, "");
    /* SGR does not. */
    vt = fresh();
    feed(vt, line);
    feed(vt, "\033[1mQ");
    ROW(vt, 1, "Q");

    /* Without auto-wrap the last column is overwritten. */
    vt = fresh();
    feed(vt, "\033[?7l");
    memset(line, 'a', 79); line[79] = 0;
    feed(vt, line);
    feed(vt, "XYZ");
    CHECK(cell_at(vt, 0, 79)->ch == 'Z');
    CHECK(cell_at(vt, 0, 78)->ch == 'a');
    ROW(vt, 1, "");
    CHECK(vt->pending == 0);

    /* Writing on the last row scrolls the screen. */
    vt = fresh();
    numbered(vt);
    feed(vt, "\033[24;1H\nlast");
    ROW(vt, 0, "r1");
    ROW(vt, 22, "r23");
    ROW(vt, 23, "last");

    /* LNM: LF returns as well. */
    vt = fresh();
    feed(vt, "\033[20hab\ncd\033[20l\nef");
    ROW(vt, 1, "cd");
    ROW(vt, 2, "  ef");
}

static void test_cursor(void)
{
    struct vt *vt = fresh();
    feed(vt, "\033[5;10H"); AT(vt, 4, 9);
    feed(vt, "\033[2A"); AT(vt, 2, 9);
    feed(vt, "\033[A"); AT(vt, 1, 9);
    feed(vt, "\033[9A"); AT(vt, 0, 9);
    feed(vt, "\033[3B"); AT(vt, 3, 9);
    feed(vt, "\033[100C"); AT(vt, 3, 79);
    feed(vt, "\033[5D"); AT(vt, 3, 74);
    feed(vt, "\033[3G"); AT(vt, 3, 2);
    feed(vt, "\033[7d"); AT(vt, 6, 2);
    feed(vt, "\033[4`"); AT(vt, 6, 3);
    feed(vt, "\033[2E"); AT(vt, 8, 0);
    feed(vt, "\033[5C\033[3F"); AT(vt, 5, 0);
    feed(vt, "\033[10;20f"); AT(vt, 9, 19);
    feed(vt, "\033[H"); AT(vt, 0, 0);
    feed(vt, "\033[99;999H"); AT(vt, 23, 79);
    feed(vt, "\033[0;0H"); AT(vt, 0, 0);
    feed(vt, "\033[3a\033[2e"); AT(vt, 2, 3);
    feed(vt, "abc\b\b"); AT(vt, 2, 4);
    feed(vt, "\r"); AT(vt, 2, 0);
    feed(vt, "\b"); AT(vt, 2, 0);
    /* An index, a next line, a reverse index. */
    feed(vt, "\033[5;5H\033D"); AT(vt, 5, 4);
    feed(vt, "\033E"); AT(vt, 6, 0);
    feed(vt, "\033M\033M"); AT(vt, 4, 0);
    /* A huge parameter is clamped, not wrapped. */
    feed(vt, "\033[99999999999999B"); AT(vt, 23, 0);
    feed(vt, "\033[1;2;3;4;5;6;7;8;9;10;11;12;13;14;15;16;17;18;19;20H"); AT(vt, 0, 1);
}

static void test_erase(void)
{
    struct vt *vt = fresh();
    feed(vt, "\033#8");
    char es[81];
    memset(es, 'E', 80); es[80] = 0;
    ROW(vt, 0, es);
    ROW(vt, 23, es);

    feed(vt, "\033[3;6H\033[K");
    ROW(vt, 2, "EEEEE");
    feed(vt, "\033[4;6H\033[1K");
    CHECK(strcmp(row(vt, 3), "      EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE") == 0);
    feed(vt, "\033[5;1H\033[2K");
    ROW(vt, 4, "");
    feed(vt, "\033[11;11H\033[J");
    ROW(vt, 10, "EEEEEEEEEE");
    ROW(vt, 11, "");
    ROW(vt, 23, "");
    ROW(vt, 9, es);
    feed(vt, "\033[7;4H\033[1J");
    ROW(vt, 0, "");
    ROW(vt, 5, "");
    CHECK(strcmp(row(vt, 6), "    EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE") == 0);
    ROW(vt, 7, es);
    feed(vt, "\033[3J");                /* scrollback only: the screen stays */
    ROW(vt, 7, es);
    feed(vt, "\033[2J");
    for (int r = 0; r < 24; r++)
        ROW(vt, r, "");
    AT(vt, 6, 3);                       /* ED does not move the cursor */

    /* Erasing paints the pen's background. */
    feed(vt, "\033[44m\033[2J");
    CHECK(cell_at(vt, 12, 40)->bg == VT_INDEX(4));
    CHECK(cell_at(vt, 12, 40)->ch == ' ');
    feed(vt, "\033[m\033[1;1H\033[K");
    CHECK(cell_at(vt, 0, 0)->bg == VT_COLOR_DEFAULT);
    CHECK(cell_at(vt, 1, 0)->bg == VT_INDEX(4));
}

static void test_lines(void)
{
    /* IL and DL inside a region push lines out of its bottom, not the
     * screen's. */
    struct vt *vt = fresh();
    numbered(vt);
    feed(vt, "\033[5;10r");
    AT(vt, 0, 0);                       /* DECSTBM homes the cursor */
    feed(vt, "\033[6;3H\033[2L");
    AT(vt, 5, 0);
    ROW(vt, 4, "r4");
    ROW(vt, 5, "");
    ROW(vt, 6, "");
    ROW(vt, 7, "r5");
    ROW(vt, 9, "r7");
    ROW(vt, 10, "r10");
    feed(vt, "\033[3M");
    ROW(vt, 5, "r6");
    ROW(vt, 6, "r7");
    ROW(vt, 7, "");
    ROW(vt, 9, "");
    ROW(vt, 10, "r10");
    /* Outside the region IL does nothing. */
    feed(vt, "\033[2;1H\033[L");
    ROW(vt, 1, "r1");

    /* LF at the region's bottom scrolls the region only. */
    vt = fresh();
    numbered(vt);
    feed(vt, "\033[3;5r\033[5;1H\n");
    ROW(vt, 1, "r1");
    ROW(vt, 2, "r3");
    ROW(vt, 3, "r4");
    ROW(vt, 4, "");
    ROW(vt, 5, "r5");
    AT(vt, 4, 0);
    /* RI at the region's top scrolls it down. */
    feed(vt, "\033[3;1H\033M");
    ROW(vt, 2, "");
    ROW(vt, 3, "r3");
    ROW(vt, 4, "r4");
    ROW(vt, 5, "r5");
    /* Below the region, LF at the last row does not scroll. */
    feed(vt, "\033[24;1H\n");
    ROW(vt, 23, "r23");
    AT(vt, 23, 0);
    /* CUU stops at the region's top from inside it. */
    feed(vt, "\033[4;1H\033[10A");
    AT(vt, 2, 0);
    feed(vt, "\033[r");
    CHECK(vt->top == 0 && vt->bottom == 23);

    /* SU and SD. */
    vt = fresh();
    numbered(vt);
    feed(vt, "\033[2S");
    ROW(vt, 0, "r2");
    ROW(vt, 21, "r23");
    ROW(vt, 22, "");
    ROW(vt, 23, "");
    feed(vt, "\033[3T");
    ROW(vt, 0, "");
    ROW(vt, 2, "");
    ROW(vt, 3, "r2");
    feed(vt, "\033[99S");
    ROW(vt, 0, "");
    ROW(vt, 23, "");
}

static void test_chars(void)
{
    struct vt *vt = fresh();
    feed(vt, "abcdef\033[1;3H\033[2@");
    ROW(vt, 0, "ab  cdef");
    AT(vt, 0, 2);
    feed(vt, "\033[3P");
    ROW(vt, 0, "abdef");
    feed(vt, "\033[1;1H\033[2X");
    ROW(vt, 0, "  def");
    AT(vt, 0, 0);
    feed(vt, "\033[999P");
    ROW(vt, 0, "");

    /* Insert mode. */
    vt = fresh();
    feed(vt, "abc\r\033[4hXY\033[4lZ");
    ROW(vt, 0, "XYZbc");
    /* Insert pushes the row's end off. */
    vt = fresh();
    char line[81];
    memset(line, 'a', 79); line[79] = 'z'; line[80] = 0;
    feed(vt, line);
    feed(vt, "\r\033[4hQ");
    CHECK(cell_at(vt, 0, 0)->ch == 'Q');
    CHECK(cell_at(vt, 0, 79)->ch == 'a');

    /* REP repeats the last character. */
    vt = fresh();
    feed(vt, "x\033[4b");
    ROW(vt, 0, "xxxxx");
    feed(vt, "\033[2;1H\033(0q\033[3b\033(B");
    ROW(vt, 1, "────");
}

static void test_tabs(void)
{
    struct vt *vt = fresh();
    feed(vt, "a\tb\tc");
    CHECK(cell_at(vt, 0, 8)->ch == 'b');
    CHECK(cell_at(vt, 0, 16)->ch == 'c');
    feed(vt, "\033[1;79H\t"); AT(vt, 0, 79);
    feed(vt, "\033[1;1H\033[3I"); AT(vt, 0, 24);
    feed(vt, "\033[2Z"); AT(vt, 0, 8);
    feed(vt, "\033[3g\033[1;1H\t"); AT(vt, 0, 79);
    feed(vt, "\033[1;5H\033H\033[1;12H\033H\r\t"); AT(vt, 0, 4);
    feed(vt, "\t"); AT(vt, 0, 11);
    feed(vt, "\033[g\r\t"); AT(vt, 0, 4);
    feed(vt, "\t"); AT(vt, 0, 79);
}

static void test_sgr(void)
{
    struct vt *vt = fresh();
    feed(vt, "\033[1;3;4;7mX");
    const struct vt_cell *c = cell_at(vt, 0, 0);
    CHECK(c->attr == (VT_BOLD | VT_ITALIC | VT_UNDERLINE | VT_REVERSE));
    feed(vt, "\033[22;24mY");
    CHECK(cell_at(vt, 0, 1)->attr == (VT_ITALIC | VT_REVERSE));
    feed(vt, "\033[0;2;5;8;9mZ");
    CHECK(cell_at(vt, 0, 2)->attr == (VT_DIM | VT_BLINK | VT_INVISIBLE | VT_STRIKE));
    feed(vt, "\033[23;25;27;28;29m\033[21mA");
    CHECK(cell_at(vt, 0, 3)->attr == (VT_DIM | VT_UNDERLINE));
    feed(vt, "\033[m");
    CHECK(vt->attr == 0 && vt->fg == VT_COLOR_DEFAULT);

    feed(vt, "\033[31;42mB");
    CHECK(cell_at(vt, 0, 4)->fg == VT_INDEX(1) && cell_at(vt, 0, 4)->bg == VT_INDEX(2));
    feed(vt, "\033[97;100mC");
    CHECK(cell_at(vt, 0, 5)->fg == VT_INDEX(15) && cell_at(vt, 0, 5)->bg == VT_INDEX(8));
    feed(vt, "\033[38;5;196;48;2;1;2;3mD");
    CHECK(cell_at(vt, 0, 6)->fg == VT_INDEX(196));
    CHECK(cell_at(vt, 0, 6)->bg == VT_RGB(1, 2, 3));
    feed(vt, "\033[39;49mE");
    CHECK(cell_at(vt, 0, 7)->fg == VT_COLOR_DEFAULT && cell_at(vt, 0, 7)->bg == VT_COLOR_DEFAULT);
    /* The colon forms, with and without the colour space's id. */
    feed(vt, "\033[38:2::10:20:30mF");
    CHECK(cell_at(vt, 0, 8)->fg == VT_RGB(10, 20, 30));
    feed(vt, "\033[48:2:40:50:60;1mG");
    CHECK(cell_at(vt, 0, 9)->bg == VT_RGB(40, 50, 60));
    CHECK(cell_at(vt, 0, 9)->attr == VT_BOLD);
    feed(vt, "\033[0;38:5:42mH");
    CHECK(cell_at(vt, 0, 10)->fg == VT_INDEX(42));
    /* 4:3 is a curly underline, not underline then italic; 4:0 is none. */
    feed(vt, "\033[0;4:3mI");
    CHECK(cell_at(vt, 0, 11)->attr == VT_UNDERLINE);
    feed(vt, "\033[4:0mJ");
    CHECK(cell_at(vt, 0, 12)->attr == 0);
    /* Out of range values clamp, a truncated 38 changes nothing. */
    feed(vt, "\033[38;2;999;0;300mK");
    CHECK(cell_at(vt, 0, 13)->fg == VT_RGB(255, 0, 255));
    feed(vt, "\033[0;38;5m\033[1mL");
    CHECK(cell_at(vt, 0, 14)->fg == VT_COLOR_DEFAULT);
    CHECK(cell_at(vt, 0, 14)->attr == VT_BOLD);
    /* An underline colour is read and dropped. */
    feed(vt, "\033[0;58;2;1;2;3;7mM");
    CHECK(cell_at(vt, 0, 15)->attr == VT_REVERSE);
}

static void test_screens(void)
{
    struct vt *vt = fresh();
    feed(vt, "main text");
    feed(vt, "\033[?1049h");
    CHECK(vt->alt_active == 1);
    ROW(vt, 0, "");
    feed(vt, "\033[5;5Halt");
    ROW(vt, 4, "    alt");
    feed(vt, "\033[?1049l");
    CHECK(vt->alt_active == 0);
    ROW(vt, 0, "main text");
    ROW(vt, 4, "");
    AT(vt, 0, 9);
    /* 47 switches without clearing: what was left there is still there. */
    feed(vt, "\033[?47h");
    ROW(vt, 4, "    alt");
    feed(vt, "\033[?47l");
    /* 1047 clears the alternate screen as it leaves it. */
    feed(vt, "\033[?1047hmore\033[?1047l\033[?47h");
    ROW(vt, 4, "");
    ROW(vt, 0, "");
    feed(vt, "\033[?47l");
    ROW(vt, 0, "main text");
    /* 1049 entered again clears what 47 left. */
    feed(vt, "\033[?47hjunk\033[?47l\033[?1049h");
    ROW(vt, 0, "");
    feed(vt, "\033[?1049l");

    /* Saving the cursor: ESC 7 / 8, CSI s / u, 1048, with the pen. */
    vt = fresh();
    feed(vt, "\033[3;4H\033[1;31m\0337\033[m\033[10;10H\0338x");
    AT(vt, 2, 4);
    CHECK(cell_at(vt, 2, 3)->attr == VT_BOLD && cell_at(vt, 2, 3)->fg == VT_INDEX(1));
    feed(vt, "\033[m\033[7;7H\033[s\033[1;1H\033[u");
    AT(vt, 6, 6);
    feed(vt, "\033[8;8H\033[?1048h\033[H\033[?1048l");
    AT(vt, 7, 7);
}

static void test_origin(void)
{
    struct vt *vt = fresh();
    feed(vt, "\033[5;10r\033[?6h");
    AT(vt, 4, 0);
    feed(vt, "\033[1;1H"); AT(vt, 4, 0);
    feed(vt, "\033[3;7H"); AT(vt, 6, 6);
    feed(vt, "\033[20;1H"); AT(vt, 9, 0);
    feed(vt, "\033[1;1H\033[6n");
    REPLY(vt, "\033[1;1R");
    feed(vt, "\033[?6l");
    AT(vt, 0, 0);
    feed(vt, "\033[6;3H\033[6n");
    REPLY(vt, "\033[6;3R");
}

static void test_replies(void)
{
    struct vt *vt = fresh();
    feed(vt, "\033[5n");
    REPLY(vt, "\033[0n");
    feed(vt, "\033[12;34H\033[6n");
    REPLY(vt, "\033[12;34R");
    feed(vt, "\033[?6n");
    REPLY(vt, "\033[?12;34R");
    feed(vt, "\033[c");
    REPLY(vt, "\033[?62;22c");
    feed(vt, "\033[>c");
    REPLY(vt, "\033[>1;10;0c");
    /* Nobody draining: replies stop when the buffer is full, and nothing
     * overflows. */
    for (int i = 0; i < 100; i++)
        feed(vt, "\033[6n");
    CHECK(vt->reply_len <= VT_REPLY_MAX);
    uint8_t buf[VT_REPLY_MAX];
    size_t n = vt_reply(vt, buf, 5);
    CHECK(n == 5 && memcmp(buf, "\033[12;", 5) == 0);
    vt_reply(vt, buf, sizeof buf);
    CHECK(vt->reply_len == 0);
}

static void test_strings(void)
{
    struct vt *vt = fresh();
    feed(vt, "\033]0;hello\a");
    CHECK(strcmp(vt->title, "hello") == 0 && vt->title_changed);
    vt->title_changed = 0;
    feed(vt, "\033]2;w\xc3\xb6rld\033\\");
    CHECK(strcmp(vt->title, "w\xc3\xb6rld") == 0 && vt->title_changed);
    feed(vt, "\033]7;file://host/x\a\033]1;icon\a");
    CHECK(strcmp(vt->title, "w\xc3\xb6rld") == 0);
    ROW(vt, 0, "");
    /* DCS, APC, PM and SOS are swallowed to the terminator. */
    feed(vt, "\033Pq#0;2;0;0;0abc\a\033\\A\033_apc\033\\B\033^pm\033\\C\033Xsos\033\\D");
    ROW(vt, 0, "ABCD");
    /* An OSC longer than its buffer, without a crash. */
    char big[2000];
    memset(big, 'x', sizeof big - 1); big[sizeof big - 1] = 0;
    feed(vt, "\033]2;");
    feed(vt, big);
    feed(vt, "\a");
    CHECK(strlen(vt->title) == VT_TITLE_MAX - 1);
    /* CAN and SUB abandon a sequence; a C0 inside one is executed. */
    feed(vt, "\033[2;1H\033[3\030E\033[2\nCF");
    ROW(vt, 1, "E");
    ROW(vt, 2, "   F");
    /* Unknown sequences leave nothing behind. */
    feed(vt, "\033[4;1H\033[?999h\033[>4;2m\033[0%m\033[22;2t\033[2 q\033Z\033%G!");
    ROW(vt, 3, "!");
}

static void test_charset(void)
{
    struct vt *vt = fresh();
    feed(vt, "\033(0lqqk\033(B lqk");
    ROW(vt, 0, "┌──┐ lqk");
    feed(vt, "\r\n\033(0x`afgjmntuvwy{|}~\033(B");
    ROW(vt, 1, "│◆▒°±┘└┼├┤┴┬≤π≠£·");
    /* SO and SI are ignored: G1 is never invoked. */
    feed(vt, "\r\n\033)0\016q\017q");
    ROW(vt, 2, "qq");
}

static void test_utf8(void)
{
    struct vt *vt = fresh();
    feed(vt, "\xc3\xa9");
    CHECK(cell_at(vt, 0, 0)->ch == 0xE9);
    feed(vt, "\xff");
    CHECK(cell_at(vt, 0, 1)->ch == 0xFFFD);
    feed(vt, "\xe6\x97" "A");           /* cut short */
    CHECK(cell_at(vt, 0, 2)->ch == 0xFFFD && cell_at(vt, 0, 3)->ch == 'A');
    feed(vt, "\xed\xa0\x80");           /* a surrogate */
    CHECK(cell_at(vt, 0, 4)->ch == 0xFFFD && vt->col == 5);
    feed(vt, "\xe0\x80\xaf");           /* overlong */
    CHECK(cell_at(vt, 0, 5)->ch == 0xFFFD && vt->col == 6);
    feed(vt, "\xf0\x9f\x98\x80");       /* an emoji, wide */
    CHECK(cell_at(vt, 0, 6)->ch == 0x1F600 && (cell_at(vt, 0, 6)->attr & VT_WIDE));
    CHECK(vt->col == 8);
    feed(vt, "\xe6\x97\033[1mB");       /* cut by an escape */
    CHECK(cell_at(vt, 0, 8)->ch == 0xFFFD && cell_at(vt, 0, 9)->ch == 'B');
    feed(vt, "\x80\x80");               /* stray continuations */
    CHECK(cell_at(vt, 0, 10)->ch == 0xFFFD && cell_at(vt, 0, 11)->ch == 0xFFFD);
    feed(vt, "\xc2\x9b");               /* C1 as UTF-8: draws nothing */
    CHECK(vt->col == 12);
}

static void test_wide(void)
{
    struct vt *vt = fresh();
    feed(vt, "日本");
    CHECK(cell_at(vt, 0, 0)->ch == 0x65E5 && (cell_at(vt, 0, 0)->attr & VT_WIDE));
    CHECK(cell_at(vt, 0, 1)->ch == 0 && (cell_at(vt, 0, 1)->attr & VT_CONT));
    CHECK(cell_at(vt, 0, 2)->ch == 0x672C);
    AT(vt, 0, 4);
    ROW(vt, 0, "日本");
    /* Overwriting half of one leaves no half behind. */
    feed(vt, "\033[1;2Hx");
    ROW(vt, 0, " x本");
    CHECK(!(cell_at(vt, 0, 0)->attr & VT_WIDE));
    feed(vt, "\033[1;3Hy");
    ROW(vt, 0, " xy");
    /* A wide character in the last column goes to the next line. */
    feed(vt, "\033[2;80H語");
    ROW(vt, 1, "");
    ROW(vt, 2, "語");
    AT(vt, 2, 2);
    /* Filling the last two columns leaves a wrap pending. */
    feed(vt, "\033[4;79H語");
    AT(vt, 3, 79);
    CHECK(vt->pending);
    /* Combining marks are dropped: the base stays, the cursor stays. */
    feed(vt, "\033[5;1He\xcc\x81z");
    ROW(vt, 4, "ez");
    /* DCH through the middle of one. */
    feed(vt, "\033[6;1H日本語\033[6;2H\033[P");
    ROW(vt, 5, " 本語");
    /* Insert mode splits nothing. */
    feed(vt, "\033[7;1Hab日\033[7;1H\033[4h語\033[4l");
    ROW(vt, 6, "語ab日");
}

static void test_modes(void)
{
    struct vt *vt = fresh();
    CHECK(vt->cursor_visible && !vt->app_cursor && !vt->app_keypad);
    feed(vt, "\033[?25l\033[?1h\033=\033[?2004h\033[?1000;1006h\033[?1002h");
    CHECK(!vt->cursor_visible && vt->app_cursor && vt->app_keypad && vt->bracketed_paste);
    CHECK(vt->mouse == (VT_MOUSE_CLICK | VT_MOUSE_SGR | VT_MOUSE_DRAG));
    feed(vt, "\033[?1002l\033[?25h\033[?1l\033>\033[?2004l");
    CHECK(vt->mouse == (VT_MOUSE_CLICK | VT_MOUSE_SGR));
    CHECK(vt->cursor_visible && !vt->app_cursor && !vt->app_keypad && !vt->bracketed_paste);
    feed(vt, "\a\a\a");
    CHECK(vt->bells == 3);
    /* A full reset. */
    feed(vt, "\033[?1049h\033[5;10r\033[1mtext\033]2;t\a\033c");
    CHECK(!vt->alt_active && vt->top == 0 && vt->bottom == 23 && vt->attr == 0);
    CHECK(vt->title[0] == 0 && vt->mouse == 0);
    AT(vt, 0, 0);
    ROW(vt, 0, "");
    /* A soft reset. */
    feed(vt, "\033[?6h\033[?7l\033[4h\033[1m\033[3;8r\033[!p");
    CHECK(!vt->origin && vt->autowrap && !vt->insert && vt->attr == 0);
    CHECK(vt->top == 0 && vt->bottom == 23);
}

static void test_dirty(void)
{
    struct vt *vt = fresh();
    for (int r = 0; r < 24; r++)
        vt_take_dirty(vt, r);
    feed(vt, "\033[4;1Hx\033[10;5H\033[K");
    for (int r = 0; r < 24; r++)
        CHECK(vt_take_dirty(vt, r) == (r == 3 || r == 9));
    CHECK(vt_take_dirty(vt, 3) == 0);
    feed(vt, "\033[5;8r\033[8;1H\n");
    for (int r = 0; r < 24; r++)
        CHECK(vt_take_dirty(vt, r) == (r >= 4 && r <= 7));
    feed(vt, "\033[r\033[?1049h");
    int all = 1;
    for (int r = 0; r < 24; r++)
        all &= vt_take_dirty(vt, r);
    CHECK(all);
    feed(vt, "\033[H");                 /* moving draws nothing */
    int any = 0;
    for (int r = 0; r < 24; r++)
        any |= vt_take_dirty(vt, r);
    CHECK(!any);
}

static void test_resize(void)
{
    struct vt *vt = fresh();
    feed(vt, "hello\r\nworld\033[5;10r\033[11;51H");
    CHECK(vt_resize(vt, 5, 20) == 0);
    AT(vt, 4, 19);
    ROW(vt, 0, "hello");
    ROW(vt, 1, "world");
    CHECK(vt->top == 0 && vt->bottom == 4);
    feed(vt, "\033[1;18H日本");         /* 本 does not fit in 20: wraps */
    ROW(vt, 1, "本rld");
    CHECK(vt_resize(vt, 30, 100) == 0);
    ROW(vt, 0, "hello            日");
    ROW(vt, 1, "本rld");
    ROW(vt, 5, "");
    ROW(vt, 29, "");
    /* Shrinking through a wide character blanks its first half. */
    CHECK(vt_resize(vt, 30, 18) == 0);
    ROW(vt, 0, "hello");
    CHECK(vt_resize(vt, 30, 100) == 0);
    ROW(vt, 0, "hello");
    /* Tab stops appear in the new columns. */
    feed(vt, "\033[1;90H\t");
    AT(vt, 0, 96);
    CHECK(vt_resize(vt, ROWS_MAX + 1, 10) == -1);
    CHECK(vt_resize(vt, 10, COLS_MAX + 1) == -1);
    CHECK(vt_resize(vt, 0, 10) == -1);
    CHECK(vt_init(&U, mem_b, 100, 24, 80, 24, 80) == -1);
    CHECK(vt_init(&U, mem_b, sizeof mem_b, 24, 80, 25, 80) == -1);
    CHECK(vt_memsize(24, 80) <= sizeof mem_b);
    /* A one-column terminal still holds a wide character, as one cell. */
    CHECK(vt_resize(vt, 3, 1) == 0);
    feed(vt, "\033[2J\033[H日x");
    CHECK(vt->row >= 0 && vt->row < 3 && vt->col == 0);
}

static void test_keys(void)
{
    struct vt *vt = fresh();
    KEY(vt, VT_KEY_UP, 0, "\033[A");
    KEY(vt, VT_KEY_LEFT, 0, "\033[D");
    KEY(vt, VT_KEY_HOME, 0, "\033[H");
    KEY(vt, VT_KEY_END, 0, "\033[F");
    KEY(vt, VT_KEY_UP, VT_MOD_CTRL, "\033[1;5A");
    KEY(vt, VT_KEY_RIGHT, VT_MOD_SHIFT | VT_MOD_ALT, "\033[1;4C");
    KEY(vt, VT_KEY_F1, 0, "\033OP");
    KEY(vt, VT_KEY_F4, 0, "\033OS");
    KEY(vt, VT_KEY_F1, VT_MOD_CTRL, "\033[1;5P");
    KEY(vt, VT_KEY_F5, 0, "\033[15~");
    KEY(vt, VT_KEY_F5, VT_MOD_SHIFT, "\033[15;2~");
    KEY(vt, VT_KEY_F12, 0, "\033[24~");
    KEY(vt, VT_KEY_PGUP, 0, "\033[5~");
    KEY(vt, VT_KEY_PGDN, VT_MOD_CTRL, "\033[6;5~");
    KEY(vt, VT_KEY_INSERT, 0, "\033[2~");
    KEY(vt, VT_KEY_DELETE, 0, "\033[3~");
    KEY(vt, VT_KEY_ENTER, 0, "\r");
    KEY(vt, VT_KEY_BACKSPACE, 0, "\177");
    KEY(vt, VT_KEY_TAB, VT_MOD_SHIFT, "\033[Z");
    KEY(vt, 999, 0, "");
    feed(vt, "\033[?1h");
    KEY(vt, VT_KEY_UP, 0, "\033OA");
    KEY(vt, VT_KEY_HOME, 0, "\033OH");
    KEY(vt, VT_KEY_UP, VT_MOD_CTRL, "\033[1;5A");
    KEY(vt, VT_KEY_DELETE, 0, "\033[3~");
}

/* ---- Recorded sessions ------------------------------------------------- */

static size_t load(const char *name, uint8_t *buf, size_t max)
{
    char path[512];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    FILE *f = fopen(path, "rb");
    if (!f) {
        printf("FAIL cannot read %s\n", path);
        failures++;
        return 0;
    }
    size_t n = fread(buf, 1, max, f);
    fclose(f);
    return n;
}

/* Two terminals that should be identical: every cell of both screens, the
 * cursor, the pen, the modes and the queued replies. */
static int same(struct vt *a, struct vt *b)
{
    for (int s = 0; s < 2; s++)
        for (int r = 0; r < a->rows; r++) {
            const struct vt_cell *x = (s ? a->alt : a->main) + (size_t)r * COLS_MAX;
            const struct vt_cell *y = (s ? b->alt : b->main) + (size_t)r * COLS_MAX;
            if (memcmp(x, y, (size_t)a->cols * sizeof *x) != 0)
                return 0;
        }
    return a->row == b->row && a->col == b->col && a->pending == b->pending &&
           a->fg == b->fg && a->bg == b->bg && a->attr == b->attr &&
           a->alt_active == b->alt_active && a->top == b->top &&
           a->bottom == b->bottom && a->cursor_visible == b->cursor_visible &&
           a->app_cursor == b->app_cursor && a->reply_len == b->reply_len &&
           memcmp(a->reply, b->reply, a->reply_len) == 0 &&
           strcmp(a->title, b->title) == 0 && a->state == b->state;
}

/* Replay a file whole into T and a byte at a time into U. */
static void replay(const char *name)
{
    static uint8_t buf[1 << 16];
    size_t n = load(name, buf, sizeof buf);
    vt_input(&T, buf, n);
    for (size_t i = 0; i < n; i++)
        vt_input(&U, buf + i, 1);
    checks++;
    if (!same(&T, &U)) {
        failures++;
        printf("FAIL %s: a byte at a time differs from all at once\n", name);
    }
}

static void start_pair(void)
{
    fresh();
    vt_init(&U, mem_b, sizeof mem_b, ROWS_MAX, COLS_MAX, 24, 80);
}

static void test_vi(void)
{
    struct vt *vt = &T;
    start_pair();
    feed(vt, "$ vi sample.txt");
    feed(&U, "$ vi sample.txt");
    replay("vi.bin");
    CHECK(vt->alt_active);
    CHECK(vt->app_cursor && vt->app_keypad && vt->bracketed_paste);
    ROW(vt, 0, "line 001 the quick brown fox jumps over the lazy dog");
    ROW(vt, 1, "line 002 the quick brown fox jumps over the lazy dog");
    ROW(vt, 2, "afé ñandú 日本語 wide");      /* after jj and x */
    ROW(vt, 22, "line 023 the quick brown fox jumps over the lazy dog");
    ROW(vt, 23, "\"sample.txt\" 100L, 5276B");
    AT(vt, 2, 0);
    CHECK(vt->cursor_visible);
    /* vim measured the width of a character (U+25BD, one column), of a
     * DCS that drew nothing, and asked what we are. */
    REPLY(vt, "\033[2;2R\033[3;1R\033[>1;10;0c");
    REPLY(&U, "\033[2;2R\033[3;1R\033[>1;10;0c");
    replay("vi-quit.bin");
    CHECK(!vt->alt_active);
    CHECK(!vt->app_cursor && !vt->app_keypad && !vt->bracketed_paste);
    ROW(vt, 0, "$ vi sample.txt");
    ROW(vt, 2, "");
    CHECK(vt->cursor_visible);
}

static void test_less(void)
{
    struct vt *vt = &T;
    start_pair();
    feed(vt, "$ less sample.txt\r\n");
    feed(&U, "$ less sample.txt\r\n");
    replay("less.bin");
    CHECK(vt->alt_active);
    /* A page down with space: line 24 at the top, the prompt at the bottom. */
    ROW(vt, 0, "line 024 the quick brown fox jumps over the lazy dog");
    ROW(vt, 22, "line 046 the quick brown fox jumps over the lazy dog");
    ROW(vt, 23, ":");
    AT(vt, 23, 1);
    replay("less-quit.bin");
    CHECK(!vt->alt_active && !vt->app_cursor);
    ROW(vt, 0, "$ less sample.txt");
    AT(vt, 1, 0);
}

static void test_top(void)
{
    struct vt *vt = &T;
    start_pair();
    replay("top.bin");
    CHECK(vt->alt_active);
    CHECK(strncmp(row(vt, 0), "Processes: ", 11) == 0);
    CHECK(strncmp(row(vt, 1), "Load Avg: ", 10) == 0);
    CHECK(strstr(row(vt, 1), "% idle") != NULL);
    CHECK(strncmp(row(vt, 7), "Disks: ", 7) == 0);
    ROW(vt, 8, "");
    CHECK(strncmp(row(vt, 9), "PID    COMMAND      %CPU TIME", 29) == 0);
    /* The header's %CPU in reverse video, and nothing else. */
    CHECK(cell_at(vt, 9, 20)->attr == VT_REVERSE && cell_at(vt, 9, 20)->ch == '%');
    CHECK(cell_at(vt, 9, 24)->attr == 0);
    CHECK(strstr(row(vt, 10), "top") != NULL);
    /* The clock in the top right, as hh:mm:ss. */
    const char *r0 = row(vt, 0);
    CHECK(strlen(r0) == 79 && r0[73] == ':' && r0[76] == ':');
    replay("top-quit.bin");
    CHECK(!vt->alt_active);
    ROW(vt, 0, "");
}

/* ---- Fuzzing ----------------------------------------------------------- */

static uint64_t seed = 0x9E3779B97F4A7C15ull;

static uint32_t rnd(void)
{
    seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17;
    return (uint32_t)(seed >> 32);
}

static int invariants(struct vt *vt)
{
    if (vt->rows < 1 || vt->cols < 1 || vt->rows > ROWS_MAX || vt->cols > COLS_MAX) return 0;
    if (vt->row < 0 || vt->row >= vt->rows || vt->col < 0 || vt->col >= vt->cols) return 0;
    if (vt->top < 0 || vt->top >= vt->bottom || vt->bottom >= vt->rows) {
        if (!(vt->rows == 1 && vt->top == 0 && vt->bottom == 0)) return 0;
    }
    if (vt->pending && vt->col != vt->cols - 1) return 0;
    if (vt->reply_len > VT_REPLY_MAX || vt->osc_len > VT_OSC_MAX) return 0;
    if (vt->nparam > VT_PARAMS + 1) return 0;
    if (vt->screen != (vt->alt_active ? vt->alt : vt->main)) return 0;
    for (int r = 0; r < vt->rows; r++) {
        const struct vt_cell *c = vt_row(vt, r);
        for (int i = 0; i < vt->cols; i++) {
            if ((c[i].attr & VT_WIDE) && (i + 1 >= vt->cols || !(c[i + 1].attr & VT_CONT)))
                return 0;
            if ((c[i].attr & VT_CONT) && (i == 0 || !(c[i - 1].attr & VT_WIDE)))
                return 0;
            if (c[i].ch > 0x10FFFF) return 0;
        }
    }
    return 1;
}

/* Random bytes, with pieces of real sequences mixed in so the deep states
 * are reached as often as the shallow ones. */
static size_t noise(uint8_t *buf, size_t max)
{
    static const char *pieces[] = {
        "\033[", "\033]", "\033P", "\033(0", "\033(B", "\033[?", "\033[?1049h",
        "\033[?1049l", "\033[?47h", "\033[?6h", "\033[?6l", "\033[?7l", "\033[?7h",
        "\033[4h", "\033[4l", ";", ":", "38;2;", "48;5;", "\033[r", "\033[3;9r",
        "\033[2J", "\033[L", "\033[M", "\033[P", "\033[@", "\033[b", "\033M",
        "\033D", "\0337", "\0338", "\033c", "\033#8", "\033[6n", "\033\\", "\a",
        "日", "\xf0\x9f\x98\x80", "\xcc\x81", "\r\n", "\t", "\b", "99999",
        "\033[999;999H", "\033[S", "\033[T", "\033[X", "\033[!p",
    };
    size_t n = 0;
    while (n < max) {
        uint32_t k = rnd();
        if ((k & 3) == 0) {
            const char *p = pieces[(k >> 8) % (sizeof pieces / sizeof pieces[0])];
            size_t l = strlen(p);
            if (n + l > max) break;
            memcpy(buf + n, p, l);
            n += l;
        } else if ((k & 3) == 1) {
            buf[n++] = (uint8_t)('0' + (k >> 8) % 10);
        } else if ((k & 3) == 2) {
            buf[n++] = (uint8_t)(0x20 + (k >> 8) % 0x60);
        } else {
            buf[n++] = (uint8_t)(k >> 8);
        }
    }
    return n;
}

static void test_fuzz(void)
{
    /* Memory of exactly the size asked for, from malloc, so that a run
     * under libgmalloc (DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib)
     * has a guard page right after it. */
    size_t bytes = vt_memsize(ROWS_MAX, COLS_MAX);
    void *mem = malloc(bytes);
    struct vt *vt = &T;
    if (!mem || vt_init(vt, mem, bytes, ROWS_MAX, COLS_MAX, 24, 80) != 0) {
        CHECK(0);
        return;
    }
    static uint8_t buf[4096];
    size_t total = 0;
    int broken = 0;
    for (int round = 0; round < 1500 && !broken; round++) {
        size_t n = noise(buf, 1 + rnd() % sizeof buf);
        /* Sometimes whole, sometimes cut in random places. */
        if (round & 1) {
            vt_input(vt, buf, n);
        } else {
            size_t i = 0;
            while (i < n) {
                size_t k = 1 + rnd() % 64;
                if (k > n - i) k = n - i;
                vt_input(vt, buf + i, k);
                i += k;
            }
        }
        total += n;
        if (!invariants(vt)) broken = 1;
        if (rnd() % 8 == 0) {
            uint8_t drain[64];
            vt_reply(vt, drain, sizeof drain);
        }
        if (rnd() % 16 == 0)
            vt_resize(vt, 1 + (int)(rnd() % ROWS_MAX), 1 + (int)(rnd() % COLS_MAX));
        if (!invariants(vt)) broken = 1;
    }
    /* And pure noise, every byte equally likely. */
    for (int round = 0; round < 500 && !broken; round++) {
        for (size_t i = 0; i < sizeof buf; i++)
            buf[i] = (uint8_t)rnd();
        vt_input(vt, buf, sizeof buf);
        total += sizeof buf;
        if (!invariants(vt)) broken = 1;
        vt_reply(vt, buf, sizeof buf);
    }
    CHECK(!broken);
    free(mem);
    printf("fuzz: %zu bytes, invariants %s\n", total, broken ? "BROKEN" : "held");
}

/* A row of the screen or the scrollback as UTF-8, trailing blanks dropped. */
static const char *line_text(struct vt *vt, int r)
{
    static char buf[COLS_MAX * 4 + 1];
    const struct vt_cell *c = vt_line(vt, r);
    size_t n = 0, end = 0;
    for (int i = 0; i < vt->cols; i++) {
        if (c[i].attr & VT_CONT)
            continue;
        n += utf8(buf + n, c[i].ch);
        if (c[i].ch != ' ')
            end = n;
    }
    buf[end] = 0;
    return buf;
}

/*
 * Scrollback (`docs/sshclient.md` T3): the rows that leave the top of the
 * main screen, kept in a ring, newest at -1; none from the alternate
 * screen or a region that does not begin at the top; forgotten by ED 3.
 */
static void test_scrollback(void)
{
    static struct vt S;
    size_t bytes = vt_memsize_lines(ROWS_MAX, COLS_MAX, 5);
    void *mem = malloc(bytes);

    CHECK(vt_memsize_lines(ROWS_MAX, COLS_MAX, 0) == vt_memsize(ROWS_MAX, COLS_MAX));
    CHECK(bytes > vt_memsize(ROWS_MAX, COLS_MAX));
    CHECK(vt_init_lines(&S, mem, bytes - 1, ROWS_MAX, COLS_MAX, 4, 10, 5) == -1);
    CHECK(vt_init_lines(&S, mem, bytes, ROWS_MAX, COLS_MAX, 4, 10, 5) == 0);
    CHECK(vt_scrollback(&S) == 0);

    feed(&S, "1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n8\r\n9");
    CHECK(!strcmp(line_text(&S, 0), "6") && !strcmp(line_text(&S, 3), "9"));
    CHECK(vt_scrollback(&S) == 5 && S.sb_pushed == 5);
    CHECK(!strcmp(line_text(&S, -1), "5"));
    CHECK(!strcmp(line_text(&S, -5), "1"));
    CHECK(!strcmp(line_text(&S, -9), "1"));         /* past the oldest: the oldest */

    /* The ring full: the oldest go, the count stays. */
    feed(&S, "\r\nA\r\nB\r\nC");
    CHECK(vt_scrollback(&S) == 5 && S.sb_pushed == 8);
    CHECK(!strcmp(line_text(&S, -1), "8") && !strcmp(line_text(&S, -5), "4"));

    /* CSI S scrolls the whole screen up: kept too. */
    feed(&S, "\x1b[2S");
    CHECK(S.sb_pushed == 10 && !strcmp(line_text(&S, -1), "A"));

    /* The alternate screen keeps nothing. */
    feed(&S, "\x1b[?1049h\x1b[4;1Hx\r\ny\r\nz\r\n");
    CHECK(S.sb_pushed == 10);
    feed(&S, "\x1b[?1049l");

    /* A region below the top keeps nothing either. */
    feed(&S, "\x1b[2;4r\x1b[4;1Hp\r\nq\r\n\x1b[r");
    CHECK(S.sb_pushed == 10);

    /* Kept as it was when it left: wider later, blank beside it. */
    vt_resize(&S, 4, 20);
    feed(&S, "\x1b[H\x1b[2J\x1b[4;1H0123456789abcdefghij\r\n\n\n\n");
    CHECK(!strcmp(line_text(&S, -1), "0123456789abcdefghij"));
    CHECK(!strcmp(line_text(&S, -2), ""));          /* the blank rows the clear left */
    CHECK(!strcmp(line_text(&S, -5), "A"));         /* kept at 10 wide, nothing stale past it */

    /* ED 3 forgets them. */
    feed(&S, "\x1b[3J");
    CHECK(vt_scrollback(&S) == 0);
    CHECK(!strcmp(line_text(&S, -1), line_text(&S, 0)));    /* none: the screen's first */

    /* The control: a terminal made without scrollback keeps none. */
    struct vt *t = fresh();
    for (int i = 0; i < 60; i++)
        feed(t, "line\r\n");
    CHECK(vt_scrollback(t) == 0 && t->sb_pushed == 0);

    /* Noise with a ring: the screen's invariants hold, the ring's count too. */
    vt_init_lines(&S, mem, bytes, ROWS_MAX, COLS_MAX, 24, 80, 5);
    int broken = 0;
    uint8_t buf[4096];
    for (int round = 0; round < 300 && !broken; round++) {
        size_t n = noise(buf, sizeof buf);
        vt_input(&S, buf, n);
        if (rnd() % 16 == 0)
            vt_resize(&S, 1 + (int)(rnd() % ROWS_MAX), 1 + (int)(rnd() % COLS_MAX));
        if (!invariants(&S) || S.sb_count < 0 || S.sb_count > S.sb_max ||
            S.sb_head < 0 || S.sb_head >= S.sb_max)
            broken = 1;
        vt_reply(&S, buf, sizeof buf);
    }
    CHECK(!broken);
    CHECK(S.sb_pushed > 0);
    free(mem);
}

static void dump(const char *path)
{
    static uint8_t buf[1 << 16];
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); exit(1); }
    size_t n = fread(buf, 1, sizeof buf, f);
    fclose(f);
    struct vt *vt = fresh();
    vt_input(vt, buf, n);
    for (int r = 0; r < vt->rows; r++)
        printf("%2d|%s\n", r, row(vt, r));
    printf("cursor (%d,%d) alt %d\n", vt->row, vt->col, vt->alt_active);
}

int main(int argc, char **argv)
{
    if (argc == 3 && strcmp(argv[1], "dump") == 0) {
        dump(argv[2]);
        return 0;
    }
    if (argc > 1)
        dir = argv[1];

    test_text_and_wrap();
    test_cursor();
    test_erase();
    test_lines();
    test_chars();
    test_tabs();
    test_sgr();
    test_screens();
    test_origin();
    test_replies();
    test_strings();
    test_charset();
    test_utf8();
    test_wide();
    test_modes();
    test_dirty();
    test_resize();
    test_keys();
    test_vi();
    test_less();
    test_top();
    test_fuzz();
    test_scrollback();

    printf("vt: %d checks, %d failed\n", checks, failures);
    return failures ? 1 : 0;
}

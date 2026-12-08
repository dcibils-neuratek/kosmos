/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* Folds names for comparison. See fold.h. */

#include <string.h>

#include "fold.h"

#define RAW 0x110000            /* added to a byte that is not valid UTF-8 */

/* U+00C0-00FF folded. '#' is kept as is, '*' folds to two letters. */
static const char latin1[] =
    "aaaaaa*ceeeeiiiidnooooo#ouuuuy**"
    "aaaaaa*ceeeeiiiidnooooo#ouuuuy*y";

/* U+0100-017F (Latin Extended-A) folded. '*' folds to two letters. */
static const char latin_a[] =
    "aaaaaaccccccccdd" "ddeeeeeeeeeegggg" "gggghhhhiiiiiiii" "ii**jjkkklllllll"
    "lllnnnnnnnnnoooo" "oo**rrrrrrssssss" "ssttttttuuuuuuuu" "uuuuwwyyyzzzzzzs";

/* Greek letters with accents, and final sigma, folded. */
static const uint16_t greek[][2] = {
    { 0x0386, 0x03B1 }, { 0x0388, 0x03B5 }, { 0x0389, 0x03B7 }, { 0x038A, 0x03B9 },
    { 0x038C, 0x03BF }, { 0x038E, 0x03C5 }, { 0x038F, 0x03C9 }, { 0x0390, 0x03B9 },
    { 0x03AA, 0x03B9 }, { 0x03AB, 0x03C5 }, { 0x03AC, 0x03B1 }, { 0x03AD, 0x03B5 },
    { 0x03AE, 0x03B7 }, { 0x03AF, 0x03B9 }, { 0x03B0, 0x03C5 }, { 0x03C2, 0x03C3 },
    { 0x03CA, 0x03B9 }, { 0x03CB, 0x03C5 }, { 0x03CC, 0x03BF }, { 0x03CD, 0x03C5 },
    { 0x03CE, 0x03C9 },
};

/* Decodes one UTF-8 code point. Returns RAW + byte for invalid input. */
static uint32_t decode(const unsigned char **pp, const unsigned char *end)
{
    const unsigned char *p = *pp;
    uint32_t c = p[0], min;
    int extra, i;

    if (c < 0x80)      { *pp = p + 1; return c; }
    if (c >= 0xF0 && c < 0xF5) { extra = 3; c &= 0x07; min = 0x10000; }
    else if (c >= 0xE0) { extra = 2; c &= 0x0F; min = 0x800; }
    else if (c >= 0xC2) { extra = 1; c &= 0x1F; min = 0x80; }
    else               { *pp = p + 1; return RAW + p[0]; }

    if (end - p <= extra) { *pp = p + 1; return RAW + p[0]; }

    for (i = 1; i <= extra; i++) {
        if ((p[i] & 0xC0) != 0x80) { *pp = p + 1; return RAW + p[0]; }
        c = (c << 6) | (p[i] & 0x3F);
    }
    if (c < min || c > 0x10FFFF || (c >= 0xD800 && c < 0xE000)) {
        *pp = p + 1;
        return RAW + p[0];
    }
    *pp = p + 1 + extra;
    return c;
}

/* Letters that fold to two. */
static const struct { uint16_t c; char to[3]; } pairs[] = {
    { 0xC6, "ae" }, { 0xE6, "ae" }, { 0xDE, "th" }, { 0xFE, "th" }, { 0xDF, "ss" },
    { 0x132, "ij" }, { 0x133, "ij" }, { 0x152, "oe" }, { 0x153, "oe" },
};

static uint32_t pair(uint32_t c, uint32_t *second)
{
    size_t i;

    for (i = 0; i < sizeof pairs / sizeof pairs[0]; i++) {
        if (pairs[i].c == c) {
            *second = (unsigned char)pairs[i].to[1];
            return (unsigned char)pairs[i].to[0];
        }
    }
    return c;
}

/* Folds one code point. Returns 0 for a combining accent, which is skipped. */
static uint32_t fold_one(uint32_t c, uint32_t *second)
{
    size_t i;
    char f;

    *second = 0;

    if (c >= 'A' && c <= 'Z') return c + 32;
    if (c < 0xC0) return c;

    if (c <= 0x17F) {
        f = (c < 0x100) ? latin1[c - 0xC0] : latin_a[c - 0x100];
        if (f == '#') return c;
        if (f == '*') return pair(c, second);
        return (uint32_t)f;
    }

    if (c >= 0x300 && c <= 0x36F) return 0;

    if (c >= 0x391 && c <= 0x3A9) return c + 0x20;          /* Greek capitals */
    for (i = 0; i < sizeof greek / sizeof greek[0]; i++) {
        if (greek[i][0] == c) return greek[i][1];
    }

    if (c >= 0x400 && c <= 0x40F) c += 0x50;                /* Cyrillic */
    else if (c >= 0x410 && c <= 0x42F) c += 0x20;
    if (c == 0x450 || c == 0x451) return 0x435;             /* ѐ, ё -> е */
    if (c == 0x45D) return 0x438;                           /* ѝ -> и */
    return c;
}

void fold_start(struct fold_walk *w, const char *s, size_t n)
{
    w->p = (const unsigned char *)s;
    w->end = w->p + n;
    w->next = 0;
}

int32_t fold_step(struct fold_walk *w)
{
    uint32_t c, second;

    if (w->next) {
        c = w->next;
        w->next = 0;
        return (int32_t)c;
    }
    while (w->p < w->end) {
        c = fold_one(decode(&w->p, w->end), &second);
        if (c != 0) {
            w->next = second;
            return (int32_t)c;
        }
    }
    return -1;
}

static size_t encode(uint32_t c, char *out)
{
    if (c >= RAW)   { out[0] = (char)(c - RAW); return 1; }
    if (c < 0x80)   { out[0] = (char)c; return 1; }
    if (c < 0x800)  {
        out[0] = (char)(0xC0 | (c >> 6));
        out[1] = (char)(0x80 | (c & 0x3F));
        return 2;
    }
    if (c < 0x10000) {
        out[0] = (char)(0xE0 | (c >> 12));
        out[1] = (char)(0x80 | ((c >> 6) & 0x3F));
        out[2] = (char)(0x80 | (c & 0x3F));
        return 3;
    }
    out[0] = (char)(0xF0 | (c >> 18));
    out[1] = (char)(0x80 | ((c >> 12) & 0x3F));
    out[2] = (char)(0x80 | ((c >> 6) & 0x3F));
    out[3] = (char)(0x80 | (c & 0x3F));
    return 4;
}

size_t fold(const char *s, size_t n, char *out, size_t room)
{
    struct fold_walk w;
    size_t used = 0, len;
    int32_t c;
    char buf[4];

    fold_start(&w, s, n);
    while ((c = fold_step(&w)) >= 0) {
        len = encode((uint32_t)c, buf);
        if (used + len > room) break;
        memcpy(out + used, buf, len);
        used += len;
    }
    return used;
}

int fold_compare(const char *a, size_t an, const char *b, size_t bn)
{
    struct fold_walk x, y;
    int32_t c, d;
    int raw;

    fold_start(&x, a, an);
    fold_start(&y, b, bn);
    do {
        c = fold_step(&x);
        d = fold_step(&y);
        if (c != d) return (c < d) ? -1 : 1;
    } while (c >= 0);

    /* Equal when folded: compare the raw bytes so the order is stable. */
    raw = memcmp(a, b, an < bn ? an : bn);
    if (raw != 0) return raw;
    return (an > bn) - (an < bn);
}

int fold_equal(const char *a, size_t an, const char *b, size_t bn)
{
    struct fold_walk x, y;
    int32_t c;

    fold_start(&x, a, an);
    fold_start(&y, b, bn);
    do {
        c = fold_step(&x);
        if (c != fold_step(&y)) return 0;
    } while (c >= 0);
    return 1;
}

int fold_prefix(const char *s, size_t n, const char *prefix, size_t pn)
{
    struct fold_walk x, y;
    int32_t c, d;

    fold_start(&x, s, n);
    fold_start(&y, prefix, pn);
    while ((d = fold_step(&y)) >= 0) {
        c = fold_step(&x);
        if (c != d) return 0;
    }
    return 1;
}

int fold_contains(const char *s, size_t n, const char *word, size_t wn)
{
    char hay[1024], needle[256];
    size_t h = fold(s, n, hay, sizeof hay), w = fold(word, wn, needle, sizeof needle);
    size_t i;

    if (w == 0) return 1;
    for (i = 0; i + w <= h; i++) {
        if (memcmp(hay + i, needle, w) == 0) return 1;
    }
    return 0;
}

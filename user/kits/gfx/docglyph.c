/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#include "docglyph.h"

#include <setjmp.h>
#include <stdlib.h>
#include <string.h>

#include "../../include/bytes.h"

/*
 * This file has `stb_truetype` to itself. A failed assertion in it comes back
 * to `docglyph_draw` instead of ending the program, and its memory is kept in
 * a list, so that what it held then is given back.
 */
struct piece {
    struct piece *next, *before;
};

struct held {
    struct piece *first;
    jmp_buf       failed;
};

static struct held *working;

static void *piece_take(size_t bytes, void *held)
{
    struct held *h = held;
    struct piece *p = bytes < SIZE_MAX - sizeof *p ? malloc(sizeof *p + bytes) : NULL;

    if (p == NULL) return NULL;
    p->next = h->first;
    p->before = NULL;
    if (p->next != NULL) p->next->before = p;
    h->first = p;
    return p + 1;
}

static void piece_give(void *at, void *held)
{
    struct held *h = held;
    struct piece *p = at;

    if (at == NULL) return;
    p--;
    if (p->next != NULL) p->next->before = p->before;
    if (p->before != NULL) p->before->next = p->next;
    else h->first = p->next;
    free(p);
}

static void give_all(struct held *h)
{
    while (h->first != NULL) piece_give(h->first + 1, h);
}

#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wsign-compare"
#pragma GCC diagnostic ignored "-Wcast-qual"
#define STBTT_STATIC
#define STBTT_malloc(n, u) piece_take(n, u)
#define STBTT_free(p, u)   piece_give(p, u)
#define STBTT_assert(x)    ((x) ? (void)0 : longjmp(working->failed, 1))
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"
#pragma GCC diagnostic pop

#define SIDE_MOST       4096        /* a glyph's width or height in pixels */
#define PARTS_MOST      512u        /* the parts one glyph may be put together from */
#define DEEP_MOST       8u          /* parts within parts */

struct table {
    const uint8_t *at;
    size_t         size;
};

struct docglyph {
    struct held    held;
    stbtt_fontinfo info;
    struct table   loca, glyf, cff;
    float          scale;
};

/* The first table called `tag`, cut at the file's end. */
static struct table table_of(const uint8_t *bytes, size_t length, const char *tag)
{
    unsigned count = get_be16(bytes + 4);

    for (unsigned i = 0; i < count && 12 + 16 * (size_t)(i + 1) <= length; i++) {
        const uint8_t *entry = bytes + 12 + 16 * i;

        if (memcmp(entry, tag, 4) == 0) {
            uint32_t at = get_be32(entry + 8), size = get_be32(entry + 12);

            if (at == 0 || at >= length) break;
            return (struct table){ bytes + at, size < length - at ? size : length - at };
        }
    }
    return (struct table){ NULL, 0 };
}

/* ---- Outlines in a `CFF ` table. ---- */

/* An INDEX at `*at`, inside `t`: moves past it and gives its first item. */
static bool cff_index(const struct table *t, size_t *at, struct table *first)
{
    size_t p = *at, count, step, data;
    uint32_t ends[2] = { 1, 1 }, last = 0;

    if (p > t->size || t->size - p < 2) return false;
    count = get_be16(t->at + p);
    if (count == 0) {
        *at = p + 2;
        return first == NULL;
    }
    if (t->size - p < 3) return false;
    step = t->at[p + 2];
    if (step < 1 || step > 4 || (count + 1) * step > t->size - p - 3) return false;
    p += 3;
    for (size_t i = 0; i < step; i++) {
        ends[0] = i == 0 ? t->at[p] : ends[0] << 8 | t->at[p + i];
        ends[1] = i == 0 ? t->at[p + step] : ends[1] << 8 | t->at[p + step + i];
        last = last << 8 | t->at[p + count * step + i];
    }
    data = p + (count + 1) * step - 1;
    if (last < 1 || last > t->size - data) return false;
    *at = data + last;
    if (first != NULL) {
        if (ends[0] < 1 || ends[1] < ends[0] || ends[1] > last) return false;
        *first = (struct table){ t->at + data + ends[0], ends[1] - ends[0] };
    }
    return true;
}

/* A number in a DICT, or false at a real one or the end. */
static bool cff_number(const struct table *d, size_t *at, int32_t *out)
{
    size_t left = d->size - *at;
    const uint8_t *p = d->at + *at;
    unsigned used = 0;

    if (left < 1) return false;
    if (p[0] >= 32 && p[0] <= 246) *out = p[0] - 139, used = 1;
    else if (left >= 2 && p[0] >= 247 && p[0] <= 250) *out = (p[0] - 247) * 256 + p[1] + 108, used = 2;
    else if (left >= 2 && p[0] >= 251 && p[0] <= 254) *out = -(p[0] - 251) * 256 - p[1] - 108, used = 2;
    else if (left >= 3 && p[0] == 28) *out = get_be16(p + 1), used = 3;
    else if (left >= 5 && p[0] == 29) *out = (int32_t)get_be32(p + 1), used = 5;
    *at += used;
    return used != 0;
}

/*
 * The first `most` numbers before the operator `key` (0x100 and more: after
 * the escape 12). Returns how many there are, or -1 where the DICT is damaged.
 */
static int cff_get(const struct table *d, unsigned key, int32_t *out, int most)
{
    size_t at = 0;

    while (at < d->size) {
        int n = 0;
        int32_t v;

        while (at < d->size && d->at[at] >= 28) {
            if (d->at[at] == 30) {              /* a real number: to its last half byte */
                do at++; while (at < d->size && (d->at[at] & 15) != 15 && d->at[at] >> 4 != 15);
                at++;
                v = 0;
            } else if (!cff_number(d, &at, &v)) {
                return -1;
            }
            if (n < most) out[n] = v;
            n++;
        }
        if (at >= d->size) return 0;

        unsigned op = d->at[at++];

        if (op == 12) {
            if (at >= d->size) return -1;
            op = 0x100u | d->at[at++];
        }
        if (op == key) return n < most ? n : most;
    }
    return 0;
}

/* Everything the library reads of the table while it opens the font. */
static bool cff_good(const struct table *t)
{
    struct table top, private;
    size_t at;
    int32_t v[2];
    int n;

    if (t->size < 4) return false;
    at = t->at[2];
    if (!cff_index(t, &at, NULL) || !cff_index(t, &at, &top)            /* names, fonts */
        || !cff_index(t, &at, NULL) || !cff_index(t, &at, NULL)) {      /* strings, shared parts */
        return false;
    }

    if (cff_get(&top, 17, v, 1) != 1 || v[0] <= 0) return false;        /* CharStrings */
    at = (size_t)v[0];
    if (!cff_index(t, &at, NULL)) return false;

    n = cff_get(&top, 18, v, 2);                                        /* Private */
    if (n < 0) return false;
    if (n == 2 && v[0] > 0 && v[1] > 0) {
        if ((size_t)v[1] > t->size || (size_t)v[0] > t->size - (size_t)v[1]) return false;
        private = (struct table){ t->at + v[1], (size_t)v[0] };
        at = (size_t)v[1];
        n = cff_get(&private, 19, v, 1);                                /* Subrs */
        if (n < 0 || (n == 1 && v[0] < 0)) return false;
        if (n == 1 && v[0] != 0) {
            at += (size_t)v[0];
            if (!cff_index(t, &at, NULL)) return false;
        }
    }

    n = cff_get(&top, 0x100 | 36, v, 1);                                /* FDArray */
    if (n < 0 || (n == 1 && v[0] < 0)) return false;
    if (n == 1 && v[0] != 0) {
        at = (size_t)v[0];
        if (!cff_index(t, &at, NULL)) return false;
        n = cff_get(&top, 0x100 | 37, v, 1);                            /* FDSelect */
        if (n != 1 || v[0] <= 0 || (size_t)v[0] >= t->size) return false;
    }
    return true;
}

/* ---- Outlines in a `glyf` table. ---- */

/*
 * Walks one glyph as the library will, and answers whether every byte it
 * reads is in the table. A glyph with nothing to draw is a good one.
 */
static bool outline_good(const struct docglyph *f, unsigned glyph, unsigned deep, unsigned *parts)
{
    bool wide = f->info.indexToLocFormat != 0;
    size_t each = wide ? 4 : 2, at, next, size = f->glyf.size;
    const uint8_t *p = f->glyf.at;
    int contours;

    if (glyph >= (unsigned)f->info.numGlyphs) return true;
    if (deep > DEEP_MOST || ++*parts > PARTS_MOST || (glyph + 2) * each > f->loca.size) return false;

    at = wide ? get_be32(f->loca.at + glyph * 4) : get_be16(f->loca.at + glyph * 2) * 2u;
    next = wide ? get_be32(f->loca.at + glyph * 4 + 4) : get_be16(f->loca.at + glyph * 2 + 2) * 2u;
    if (at == next) return true;
    if (at > size || size - at < 10) return false;

    contours = (int16_t)get_be16(p + at);
    at += 10;

    if (contours > 0) {
        size_t points = 0, wanted = 0, last = 0;
        uint8_t flags = 0;

        if (size - at < (size_t)contours * 2 + 2) return false;
        for (int i = 0; i < contours; i++, at += 2) {
            size_t end = get_be16(p + at) + 1u;

            if (end <= points) return false;    /* each contour ends after the one before */
            last = end - points;
            points = end;
        }
        at += 2 + (size_t)get_be16(p + at);
        for (size_t seen = 0; seen < points; ) {
            size_t times = 1;

            if (at >= size) return false;
            flags = p[at++];
            if (flags & 8) {
                if (at >= size) return false;
                times += p[at++];
            }
            if (times > points - seen) times = points - seen;
            seen += times;
            wanted += times * ((flags & 2 ? 1u : flags & 16 ? 0u : 2u) + (flags & 4 ? 1u : flags & 32 ? 0u : 2u));
        }
        /* The library starts a contour off the curve from the point after it. */
        return wanted <= size - at && (last > 1 || (flags & 1) != 0);
    }

    for (bool more = contours < 0; more; ) {
        unsigned flags, part, length;

        if (size - at < 4) return false;
        flags = get_be16(p + at);
        part = get_be16(p + at + 2);
        length = 4u + (flags & 1 ? 4u : 2u) + (flags & 8 ? 2u : flags & 0x40 ? 4u : flags & 0x80 ? 8u : 0u);
        if (size - at < length || !outline_good(f, part, deep + 1, parts)) return false;
        at += length;
        more = (flags & 0x20) != 0;
    }
    return true;
}

/* ---- The font. ---- */

static bool font_good(struct docglyph *f, const uint8_t *bytes, size_t length)
{
    struct table head, cmap;

    if (length < 12 || length > INT32_MAX
        || stbtt_GetFontOffsetForIndex((unsigned char *)(uintptr_t)bytes, 0) != 0
        || 12 + 16 * (size_t)get_be16(bytes + 4) > length) {
        return false;
    }

    head = table_of(bytes, length, "head");
    cmap = table_of(bytes, length, "cmap");
    f->loca = table_of(bytes, length, "loca");
    f->glyf = table_of(bytes, length, "glyf");
    f->cff = table_of(bytes, length, "CFF ");

    /* Units an em: 16 to 16384 is what the format allows. */
    if (head.size < 54 || get_be16(head.at + 18) < 16 || get_be16(head.at + 18) > 16384
        || table_of(bytes, length, "hhea").size < 36 || table_of(bytes, length, "hmtx").size < 4
        || table_of(bytes, length, "maxp").size < 6
        || cmap.size < 4 || cmap.size < 4 + 8 * (size_t)get_be16(cmap.at + 2)) {
        return false;
    }
    return f->glyf.at != NULL ? f->loca.at != NULL : cff_good(&f->cff);
}

struct docglyph *docglyph_open(const uint8_t *bytes, size_t length, int px)
{
    struct docglyph *f = calloc(1, sizeof *f);

    if (f == NULL) return NULL;

    working = &f->held;
    if (setjmp(f->held.failed) != 0) {
        docglyph_close(f);
        return NULL;
    }
    if (!font_good(f, bytes, length) || !stbtt_InitFont(&f->info, bytes, 0)) {
        docglyph_close(f);
        return NULL;
    }

    /* The library takes a CFF table to be half a gigabyte long. */
    if (f->glyf.at == NULL) {
        f->info.cff.size = (int)f->cff.size;
        if (f->info.fdselect.data != NULL) {
            f->info.fdselect.size = (int)(f->cff.at + f->cff.size - f->info.fdselect.data);
        }
    }

    f->info.userdata = &f->held;
    /* `px` is the em, as a PDF's font size is. */
    f->scale = stbtt_ScaleForMappingEmToPixels(&f->info, (float)px);
    return f;
}

void docglyph_close(struct docglyph *f)
{
    if (f != NULL) give_all(&f->held);
    free(f);
}

void docglyph_metrics(const struct docglyph *f, int *ascent, int *descent)
{
    int a, d;

    stbtt_GetFontVMetrics(&f->info, &a, &d, NULL);
    *ascent = (int)((float)a * f->scale);
    *descent = (int)((float)d * f->scale);
}

bool docglyph_draw(struct docglyph *f, int glyph, struct docglyph_bitmap *out)
{
    unsigned parts = 0;
    int x0, y0, x1, y1;

    memset(out, 0, sizeof *out);
    give_all(&f->held);
    if (glyph < 0 || glyph >= f->info.numGlyphs) return false;
    if (f->glyf.at != NULL && !outline_good(f, (unsigned)glyph, 0, &parts)) return false;

    working = &f->held;
    if (setjmp(f->held.failed) != 0) {
        give_all(&f->held);
        memset(out, 0, sizeof *out);
        return false;
    }

    stbtt_GetGlyphBitmapBox(&f->info, glyph, f->scale, f->scale, &x0, &y0, &x1, &y1);
    if (x1 <= x0 || y1 <= y0) return true;
    if (x1 - x0 > SIDE_MOST || y1 - y0 > SIDE_MOST) return false;

    out->coverage = stbtt_GetGlyphBitmap(&f->info, f->scale, f->scale, glyph,
                                         &out->w, &out->h, &out->xoff, &out->yoff);
    return true;
}

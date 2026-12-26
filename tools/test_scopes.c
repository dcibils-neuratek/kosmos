/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The scopes (`user/kits/gfx/scopes.c`, `docs/photoedit.md` P0) held to
 * counts made another way and to pictures whose counts are known.
 *
 *   1. A picture with a known count: `v + 1` pixels of each value `v` in
 *      each channel, among transparent pixels, which are not counted. The
 *      histogram is exactly that. Run as `test_scopes with-transparent`,
 *      the expectation counts the transparent pixels too, and the run must
 *      fail (the Makefile's control) - so the picture really holds pixels
 *      the kit must leave out.
 *   2. Random pictures counted by the kit and by a plain count here, with a
 *      pitch wider than the picture, bin for bin.
 *   3. Luma, `(13933 R + 46871 G + 4732 B + 32768) >> 16`, is within one of Rec.
 *      709's in doubles for every one of the 2^24 colours, and white is 255.
 *   4. A 16-bit opaque picture of `v * 257` counts as the 8-bit one of `v`.
 *   5. The waveform, column by column, is a plain count here; every column's
 *      counts add up to the pixels under it.
 *   6. The vectorscope's Cb and Cr are within one of Rec. 709's in doubles
 *      for every colour; grey is the centre; the counts are where they say.
 *   7. Drawing: a full count is opaque, none is clear, one is still seen,
 *      and more is never fainter; the tallest bar is the full height.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "blendmode.h"
#include "scopes.h"

static unsigned failures, checks;
static int transparent_control;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("  %s\n", what);
    }
}

static uint32_t seed = 521288629u;

static uint32_t next(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

/* 1 */
static void known(void)
{
    unsigned total = 256u * 257u / 2u, holes = 1000, n = total + holes, i, v, k, bad = 0;
    uint32_t *pic = malloc(n * 4u);
    struct gfx_histogram h;
    char what[160];

    /* Value v appears v + 1 times in R, in G as 255 - v, and in B as v. */
    for (v = 0, i = 0; v < 256; v++) {
        for (k = 0; k <= v; k++) pic[i++] = 0xFF000000u | v << 16 | (255u - v) << 8 | v;
    }
    for (k = 0; k < holes; k++) pic[i++] = (next() & 0x00FFFFFFu);  /* alpha 0 */
    for (i = n - 1; i > 0; i--) {                                    /* shuffled */
        unsigned j = next() % (i + 1);
        uint32_t t = pic[i];

        pic[i] = pic[j];
        pic[j] = t;
    }

    memset(&h, 0, sizeof(h));
    gfx_histogram_argb(pic, 1000, 1000, n / 1000, &h);
    gfx_histogram_argb(pic + (n / 1000) * 1000, n % 1000, n % 1000, 1, &h);

    for (v = 0; v < 256; v++) {
        unsigned want = v + 1 + (transparent_control && v == 0 ? holes : 0);

        bad += h.r[v] != want || h.g[255 - v] != v + 1 || h.b[v] != v + 1;
    }
    snprintf(what, sizeof(what), "a known picture: %u values miscounted", bad);
    check(bad == 0, what);
    snprintf(what, sizeof(what), "a known picture: %u counted, %u have alpha", h.count, total);
    check(h.count == (transparent_control ? n : total), what);

    free(pic);
}

/* 2 and 4 */
static void random_pictures(void)
{
    unsigned w = 311, h = 97, pitch = 320, x, y, v, bad = 0;
    uint32_t *pic = malloc((size_t)pitch * h * 4u), r[256], g[256], b[256], l[256], count = 0;
    uint16_t *wide = malloc((size_t)w * h * 8u);
    uint32_t *row = malloc(w * 4u);
    struct gfx_histogram got, wide_got;
    char what[160];

    memset(r, 0, sizeof(r)); memset(g, 0, sizeof(g)); memset(b, 0, sizeof(b)); memset(l, 0, sizeof(l));
    for (y = 0; y < h; y++) {
        for (x = 0; x < pitch; x++) {
            uint32_t p = next();

            if ((next() & 7u) == 0) p &= 0x00FFFFFFu;
            if (x >= w) p = 0xFFFFFFFFu;        /* past the width: never counted */
            pic[y * pitch + x] = p;
            if (x < w && (p >> 24) != 0) {
                r[(p >> 16) & 255]++; g[(p >> 8) & 255]++; b[p & 255]++;
                l[(13933 * ((p >> 16) & 255) + 46871 * ((p >> 8) & 255) + 4732 * (p & 255) + 32768) >> 16]++;
                count++;
            }
            if (x < w) {
                wide[(y * w + x) * 4 + 0] = (uint16_t)(((p >> 16) & 255) * 257);
                wide[(y * w + x) * 4 + 1] = (uint16_t)(((p >> 8) & 255) * 257);
                wide[(y * w + x) * 4 + 2] = (uint16_t)((p & 255) * 257);
                wide[(y * w + x) * 4 + 3] = 65535;
            }
        }
    }

    memset(&got, 0, sizeof(got));
    gfx_histogram_argb(pic, pitch, w, h, &got);
    for (v = 0; v < 256; v++) bad += got.r[v] != r[v] || got.g[v] != g[v] || got.b[v] != b[v] || got.luma[v] != l[v];
    snprintf(what, sizeof(what), "random pictures: %u bins differ from a plain count", bad);
    check(bad == 0 && got.count == count, what);

    /* 4: every pixel opaque at 16 bits; count the 8-bit picture made opaque. */
    for (y = 0; y < h; y++) for (x = 0; x < w; x++) pic[y * pitch + x] |= 0xFF000000u;
    memset(&got, 0, sizeof(got));
    memset(&wide_got, 0, sizeof(wide_got));
    gfx_histogram_argb(pic, pitch, w, h, &got);
    gfx_histogram16(wide, w, w, h, &wide_got, row);
    check(memcmp(&got, &wide_got, sizeof(got)) == 0, "16 bits of v * 257 do not count as 8 of v");

    free(pic); free(wide); free(row);
}

/* 3 and 6 over every colour. */
static void every_colour(void)
{
    uint32_t c;
    unsigned luma_bad = 0, cb_bad = 0, range_bad = 0, cb, cr;
    char what[160];

    for (c = 0; c < (1u << 24); c++) {
        double R = (c >> 16) & 255, G = (c >> 8) & 255, B = c & 255;
        double L = 0.2126 * R + 0.7152 * G + 0.0722 * B;
        double U = 128 - 0.114572 * R - 0.385428 * G + 0.5 * B;
        double V = 128 + 0.5 * R - 0.454153 * G - 0.045847 * B;

        if (fabs(gfx_luma709(c | 0xFF000000u) - L) > 1.0) luma_bad++;
        gfx_cbcr709(c, &cb, &cr);
        if (cb > 255 || cr > 255) range_bad++;
        if (fabs(cb - (U > 255 ? 255 : U)) > 1.0 || fabs(cr - (V > 255 ? 255 : V)) > 1.0) cb_bad++;
    }
    snprintf(what, sizeof(what), "luma more than one from Rec. 709 for %u colours", luma_bad);
    check(luma_bad == 0, what);
    check(gfx_luma709(0xFFFFFFFFu) == 255 && gfx_luma709(0xFF000000u) == 0, "white is not 255, or black not 0");
    snprintf(what, sizeof(what), "Cb or Cr more than one from Rec. 709 for %u colours, %u out of range",
             cb_bad, range_bad);
    check(cb_bad == 0 && range_bad == 0, what);
    gfx_cbcr709(0xFF808080u, &cb, &cr);
    check(cb == 128 && cr == 128, "grey is not the vectorscope's centre");
}

/* 5 and the vectorscope's counts. */
static void waveform(void)
{
    unsigned w = 203, h = 61, pitch = 210, columns = 64, ch, x, y, bad, sum_bad;
    uint32_t *pic = malloc((size_t)pitch * h * 4u);
    uint32_t *got = calloc((size_t)columns * 256u, 4u), *want = calloc((size_t)columns * 256u, 4u);
    uint32_t *vs = calloc(65536u, 4u), *vs_want = calloc(65536u, 4u);
    char what[160];

    for (y = 0; y < h; y++) for (x = 0; x < pitch; x++) {
        uint32_t p = next();

        if ((next() & 7u) == 0) p &= 0x00FFFFFFu;
        pic[y * pitch + x] = p;
    }

    for (ch = 0; ch < 4; ch++) {
        memset(got, 0, (size_t)columns * 1024u);
        memset(want, 0, (size_t)columns * 1024u);
        gfx_waveform_argb(pic, pitch, w, h, columns, ch, got);
        for (y = 0; y < h; y++) for (x = 0; x < w; x++) {
            uint32_t p = pic[y * pitch + x], v;
            unsigned col = (unsigned)floor((double)x * columns / w);

            if ((p >> 24) == 0) continue;
            v = ch == GFX_SCOPE_R ? (p >> 16) & 255 : ch == GFX_SCOPE_G ? (p >> 8) & 255
              : ch == GFX_SCOPE_B ? p & 255 : gfx_luma709(p);
            want[col * 256 + v]++;
        }
        for (x = 0, bad = 0; x < columns * 256u; x++) bad += got[x] != want[x];
        for (x = 0, sum_bad = 0; x < columns; x++) {
            unsigned s = 0, under = 0, v, sx;

            for (v = 0; v < 256; v++) s += got[x * 256 + v];
            for (y = 0; y < h; y++) for (sx = 0; sx < w; sx++) {
                if ((size_t)sx * columns / w == x && (pic[y * pitch + sx] >> 24) != 0) under++;
            }
            sum_bad += s != under;
        }
        snprintf(what, sizeof(what), "waveform channel %u: %u counts differ, %u columns do not add up",
                 ch, bad, sum_bad);
        check(bad == 0 && sum_bad == 0, what);
    }

    gfx_vectorscope_argb(pic, pitch, w, h, vs);
    for (y = 0; y < h; y++) for (x = 0; x < w; x++) {
        unsigned cb, cr;

        if ((pic[y * pitch + x] >> 24) == 0) continue;
        gfx_cbcr709(pic[y * pitch + x], &cb, &cr);
        vs_want[(255 - cr) * 256 + cb]++;
    }
    check(memcmp(vs, vs_want, 65536u * 4u) == 0, "the vectorscope's counts are not where its pixels are");

    free(pic); free(got); free(want); free(vs); free(vs_want);
}

/* 7 */
static void painting(void)
{
    uint32_t counts[8] = { 0, 1, 2, 10, 100, 1000, 999, 1000 }, out[8], bars[64 * 20];
    uint32_t bins[256];
    unsigned i, x, y, mono = 1, tall = 0, empty = 1;

    gfx_scope_paint(counts, 8, 1, 0, 0x33CC66u, out, 8);
    check((out[0] >> 24) == 0 && (out[7] >> 24) == 255 && (out[5] >> 24) == 255,
          "none is not clear, or the most is not opaque");
    check((out[1] >> 24) >= 1, "one count is not seen");
    for (i = 1; i < 6; i++) mono &= (out[i] >> 24) >= (out[i - 1] >> 24);
    check(mono, "a larger count drawn fainter");
    check((out[3] & 0xFFFFFFu) == 0x33CC66u, "the scope's colour is not the one asked for");

    memset(bins, 0, sizeof(bins));
    bins[128] = 500; bins[10] = 100;
    for (i = 0; i < 64 * 20; i++) bars[i] = 0xFF000000u;
    gfx_histogram_paint(bins, bars, 64, 64, 20, 0, 0xFFFFFFFFu);
    for (y = 0; y < 20; y++) tall += bars[y * 64 + 32] == 0xFFFFFFFFu;
    for (x = 40; x < 64; x++) for (y = 0; y < 20; y++) if (x != 32 && bars[y * 64 + x] != 0xFF000000u) empty = 0;
    check(tall == 20, "the tallest bin's bar is not the full height");
    check(empty, "an empty bin drew a bar");

    for (i = 0; i < 64 * 20; i++) bars[i] = 0xFF000000u;
    gfx_histogram_paint(bins, bars, 64, 64, 20, 200, 0xFFFFFFFFu);
    for (tall = 0, y = 0; y < 20; y++) tall += bars[y * 64 + 2] == 0xFFFFFFFFu;
    check(tall == 10 && bars[32] == 0xFFFFFFFFu, "bars are not drawn against the count asked for");
}

int main(int argc, char **argv)
{
    transparent_control = argc > 1 && strcmp(argv[1], "with-transparent") == 0;

    known();
    random_pictures();
    every_colour();
    waveform();
    painting();

    printf("scopes: %u checks, %u failed%s\n", checks, failures,
           transparent_control ? " (the transparent control: it must fail)" : "");
    return failures != 0;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_GFX_SCOPES_H
#define KOSMOS_GFX_SCOPES_H

/*
 * **Scopes** (`docs/photoedit.md` P0): the histogram, the waveform, the RGB
 * parade and the vectorscope - Paint's histogram over the inspector and in
 * Develop, Cut's four under its viewer, and Camera's histogram. Counting
 * here and drawing here, so the window only lends a surface.
 *
 * **What is counted** is the desktop's pixel, straight `0xAARRGGBB` at 8
 * bits - what a view or a decoded frame is. A 16-bit premultiplied row
 * (`blendmode.h`) is counted through `gfx_rows16_to_argb`, the same
 * conversion the canvas's view makes, so the histogram is of what is seen.
 * A pixel whose alpha is 0 is not counted: it has no colour.
 *
 * **Luma** is Rec. 709's, `(13933 R + 46871 G + 4732 B + 32768) >> 16`
 * (0.2126, 0.7152 and 0.0722 in 65536ths, summing to 65536 so white is 255;
 * in 256ths it strays past one level for eight colours). The
 * vectorscope's Cb and Cr are Rec. 709's too, offset by 128.
 *
 * Counting is a scatter, which no vector unit does; these loops are plain,
 * and `tools/test_scopes.c` holds them to counts it makes another way and
 * to pictures whose counts are known.
 */

#include <stddef.h>
#include <stdint.h>

struct gfx_histogram {
    uint32_t r[256], g[256], b[256], luma[256];
    uint32_t count;             /* pixels counted: those with alpha */
};

enum gfx_scope_channel { GFX_SCOPE_LUMA = 0, GFX_SCOPE_R, GFX_SCOPE_G, GFX_SCOPE_B };

static inline uint32_t gfx_luma709(uint32_t argb)
{
    uint32_t r = (argb >> 16) & 0xFFu, g = (argb >> 8) & 0xFFu, b = argb & 0xFFu;

    return (13933u * r + 46871u * g + 4732u * b + 32768u) >> 16;
}

/* `h` rows of `w` pixels, rows `pitch` pixels apart, added into `out`
 * (which the caller zeroes to start a count). */
void gfx_histogram_argb(const uint32_t *src, size_t pitch, unsigned w, unsigned h,
                        struct gfx_histogram *out);
/* The same over a premultiplied 16-bit picture; `row` is `w` pixels of the
 * caller's, for the conversion. */
void gfx_histogram16(const uint16_t *src, size_t pitch, unsigned w, unsigned h,
                     struct gfx_histogram *out, uint32_t *row);

/*
 * The waveform: for each of `columns` columns, how many pixels of the part
 * of the picture under it have each value of `channel` - `counts` is
 * `columns * 256`, value-major within a column (`counts[x * 256 + v]`), and
 * is added into. Source column `sx` is counted in column `sx * columns / w`.
 * The parade is three of these, R, G and B side by side.
 */
void gfx_waveform_argb(const uint32_t *src, size_t pitch, unsigned w, unsigned h,
                       unsigned columns, unsigned channel, uint32_t *counts);

/*
 * The vectorscope: `counts` is 256 by 256, added into, row `255 - Cr` and
 * column `Cb`, so red is up and to the right as on a broadcast scope.
 */
void gfx_vectorscope_argb(const uint32_t *src, size_t pitch, unsigned w, unsigned h,
                          uint32_t *counts);
/* One pixel's Cb and Cr, as the vectorscope counts it. */
void gfx_cbcr709(uint32_t argb, unsigned *cb, unsigned *cr);

/*
 * Counts drawn: each of the `cw` by `ch` counts becomes a pixel of `colour`
 * (`0xRRGGBB`) whose alpha is `255 * sqrt(count / full)`, at most 255 - so
 * a few pixels are visible and a crowd does not burn. `full` 0 means the
 * largest count. Into `dst`, rows `pitch` pixels apart, replacing what was
 * there; the window lays it over its background.
 */
void gfx_scope_paint(const uint32_t *counts, unsigned cw, unsigned ch, uint32_t full,
                     uint32_t colour, uint32_t *dst, size_t pitch);

/*
 * One channel of a histogram drawn as bars, `w` by `h`, each bin's bar as
 * tall as its count against `full` (0: the tallest's), in `colour` (`0xAARRGGBB`) laid
 * over what is in `dst`: R, G and B drawn in turn over one another make
 * Photoshop's coloured histogram. Bins are spread across the width by
 * `bin * w / 256`.
 */
void gfx_histogram_paint(const uint32_t *bins, uint32_t *dst, size_t pitch,
                         unsigned w, unsigned h, uint32_t full, uint32_t colour);

#endif /* KOSMOS_GFX_SCOPES_H */

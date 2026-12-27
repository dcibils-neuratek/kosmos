/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_GFX_DEVELOP_H
#define KOSMOS_GFX_DEVELOP_H

/*
 * Developing a photograph: its light, colour, Look, detail and vignette in
 * one pass over its rows (`docs/photos.md`, V5). `develop.lua` declares the
 * values and their ranges.
 *
 * The colour is straight, from 0 to 1, and goes through these in order:
 *
 *     v * 2^exposure * white balance (`grade.h`'s)
 *     v * (1 + shadows (1 - L)^2 + highlights L / 4), L its luma
 *     (v - b) / (w - b), b = -blacks / 10, w = 1 - whites / 5
 *     (v - 1/2) * (1 + contrast) + 1/2, held to 0..1
 *     L + (v - L) * (1 + saturation + vibrance (1 - (max - min))), held
 *     the Look's 3 by 4 matrix, held
 *     v + (v - blurred) * (sharpness 3/2 (1 - noise k) - noise k),
 *         k = 1 - (luma of the difference / 0.06)^2, not under 0
 *     v * (1 - vignette 3/4 r^2), r from the middle to a corner, held
 */

#include <stddef.h>
#include <stdint.h>

/* Every value is -1 to 1 but exposure, in stops, and sharpness and noise,
 * 0 to 1. All 0 with `look` the identity changes nothing. */
struct gfx_develop {
    float exposure, contrast, highlights, shadows, whites, blacks;
    float temperature, tint, vibrance, saturation;
    float sharpness, noise;
    float vignette;
    float look[3][4];
};

#define GFX_DEVELOP_VALUES (sizeof(struct gfx_develop) / sizeof(float))

void gfx_develop_identity(struct gfx_develop *d);

/* Where a piece is in the picture it was taken from: its corner, and the
 * picture's size, in the piece's own pixels. */
struct gfx_develop_part {
    float x, y;
    float w, h;
};

/*
 * `src`, `w` by `h`, developed into `dst`, which may be `src`. Rows are a
 * word a pixel at a `depth` of 8 and four `uint16_t` at 16, alpha last, not
 * premultiplied, and kept. `scale` is how many of these pixels one of the
 * photograph's is, for the radius of the detail. `of` places a piece of a
 * picture, for its vignette, and is NULL for a whole one. Returns false when
 * there is no memory for its rows.
 */
_Bool gfx_develop(const struct gfx_develop *d, const void *src, unsigned depth, size_t spitch,
                  void *dst, size_t dpitch, unsigned w, unsigned h, double scale,
                  const struct gfx_develop_part *of);

/* `colour` put over every pixel of an 8-bit picture that has a channel at 0,
 * or at 255 when `high`. */
void gfx_mark_clipped(uint32_t *px, size_t pitch, unsigned w, unsigned h, int high, uint32_t colour);

#endif /* KOSMOS_GFX_DEVELOP_H */

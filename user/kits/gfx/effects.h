/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_GFX_EFFECTS_H
#define KOSMOS_GFX_EFFECTS_H

/*
 * **Filters** (`docs/photoedit.md` P0): an exact Gaussian blur, unsharp
 * mask, high pass, grain and a vignette - Paint's filters and Develop's
 * detail and effects, Cut's effect stack, Draw's effects. `blur.c`'s three
 * box passes stay what glass is frosted with; `shadow.c` stays the
 * windows' shadows. Noise reduction and motion blur are not here yet: they
 * arrive with P9 and Tier 2, which measure them.
 *
 * The pixel is `blendmode.h`'s: four `uint16_t`, RGBA, premultiplied.
 * Blurring premultiplied pixels is what keeps a transparent pixel's colour
 * out of its neighbours'.
 *
 * **Every filter takes the document coordinates of the picture's first
 * pixel** where the answer depends on where a pixel is (grain, the
 * vignette), so the Canvas Kit can run one over a tile and get the same
 * pixels as over the whole picture. A blur of radius `r` over a tile needs
 * `r` pixels of margin around it, which the caller supplies.
 *
 * `tools/test_effects.c` holds the vector loops to the scalar ones to the
 * bit and each filter to its formula.
 */

#include <stddef.h>
#include <stdint.h>

#define GFX_GAUSS_MOST 1024u          /* the largest radius */

/*
 * The Gaussian's weights for `sigma`: `2r + 1` of them, `r = ceil(3 sigma)`
 * at most `GFX_GAUSS_MOST`, each `round(32768 g(i) / sum g)` and the
 * centre given what rounding left over, so they sum to exactly 32768 and a
 * plain colour comes back exactly. Returns `r`; 0 (one weight of 32768) for
 * a sigma under 0.1. `w` holds `2 * GFX_GAUSS_MOST + 1`.
 */
unsigned gfx_gauss_weights(float sigma, uint32_t *w);

/*
 * `src`, `w` by `h`, rows `pitch` pixels apart, blurred into `dst` (the
 * same shape; it may be `src`): across into `tmp` (`w * h` pixels, rows `w`
 * apart, the caller's), then down. Each pass is `(sum w_i p_i + 16384) >>
 * 15` - exact integer arithmetic, so the order of the sum does not matter -
 * and past the picture's edge the edge pixel stands in.
 */
void gfx_gauss16(const uint16_t *src, uint16_t *dst, size_t pitch,
                 unsigned w, unsigned h, float sigma, uint16_t *tmp);
void gfx_gauss16_scalar(const uint16_t *src, uint16_t *dst, size_t pitch,
                        unsigned w, unsigned h, float sigma, uint16_t *tmp);

/*
 * Unsharp mask, in place: each colour channel moved away from `blurred`
 * (the picture through `gfx_gauss16`, the same shape) by `amount` (0 to 5,
 * in 256ths), where it differs from it by more than `threshold` levels of
 * 255, and held to 0 and the pixel's alpha. Alpha is not changed.
 */
void gfx_unsharp16(uint16_t *pixels, const uint16_t *blurred, size_t pitch,
                   unsigned w, unsigned h, float amount, unsigned threshold);
void gfx_unsharp16_scalar(uint16_t *pixels, const uint16_t *blurred, size_t pitch,
                          unsigned w, unsigned h, float amount, unsigned threshold);

/* High pass, in place: each colour channel `c - b + a / 2`, held to 0 and
 * `a` - what is left when the blur is taken away, around middle grey. */
void gfx_highpass16(uint16_t *pixels, const uint16_t *blurred, size_t pitch,
                    unsigned w, unsigned h);

/*
 * Grain, in place: each pixel moved by a noise of up to `amount` (0 to 1,
 * of full scale, triangular - two uniforms summed) scaled by its alpha, the
 * same on the three channels when `mono`, and held to 0 and alpha. The
 * noise is a hash of the document coordinates `x0 + x`, `y0 + y` and
 * `seed`, so a tile gets the picture's grain.
 */
void gfx_grain16(uint16_t *pixels, size_t pitch, unsigned w, unsigned h,
                 long x0, long y0, float amount, int mono, uint32_t seed);

/*
 * A vignette, in place, for a document `dw` by `dh` of which this picture
 * starts at `x0`, `y0`. `d` is a pixel centre's distance from the
 * document's centre in half-widths and half-heights (1 at the middle of an
 * edge); `f = smoothstep(mid, mid + feather, d)`. `amount` -1 to 1: below
 * 0 the pixel is darkened to `1 + amount f` of itself, above it is moved
 * towards white by `amount f`. Alpha is not changed.
 */
void gfx_vignette16(uint16_t *pixels, size_t pitch, unsigned w, unsigned h,
                    long x0, long y0, unsigned dw, unsigned dh,
                    float amount, float mid, float feather);

#endif /* KOSMOS_GFX_EFFECTS_H */

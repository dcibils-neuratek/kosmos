/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_GFX_GRADE_H
#define KOSMOS_GFX_GRADE_H

/*
 * **A grade** (`docs/videoedit.md`'s `grade.c`, grown by `docs/photoedit.md`
 * P0): exposure, white balance, lift, gamma and gain, contrast, curves and
 * saturation, a 3D LUT and an HSL qualifier - Cut's Colour tab, Paint's
 * Develop layer and its adjustment layers, Camera's looks.
 *
 * **Both widths, one source**: a 16-bit premultiplied row (`blendmode.h`'s
 * pixel), which Paint composites in (decision 6), and the desktop's
 * `0xAARRGGBB`, which Cut's frames are (its decision 9). Either way the
 * colour is made straight, graded in floats from 0 to 1, and put back.
 *
 * **The order** a pixel goes through, each channel on its own until the
 * last step:
 *
 *     v * 2^exposure * white balance          (gains per channel)
 *     x = v * gain + lift * (1 - v), not under 0
 *     x ^ (1 / gamma)
 *     (x - 0.5) * (1 + contrast) + 0.5, held to 0..1
 *     the master curve, then the channel's own curve
 *     saturation: each channel s v + (1 - s) L, L Rec. 709's luma, s = 1 + saturation
 *
 * The first five are one function of one channel, so `gfx_grade_prepare`
 * samples them once into a table of 4097 floats a channel and a pixel
 * costs a lookup and an interpolation; saturation is a 3 by 3 matrix after.
 * Blending happens in the document's own encoding, as Photoshop does
 * (decision 7), so these work on encoded values, not linear light; RAW
 * development (P11) works in linear light inside, on its own.
 *
 * **White balance here is a simple model** - temperature scales red up and
 * blue down by `2^(0.35 t)`, tint scales green down by `2^(0.35 t)`, each
 * from -1 to 1 - until P11 brings a camera's matrices. Highlights,
 * shadows, whites, blacks and vibrance are Develop's (P4), not this file's
 * yet.
 *
 * `tools/test_grade.c` holds every step to the same order written in
 * doubles with `pow` and a monotone cubic of its own.
 */

#include <stddef.h>
#include <stdint.h>

#define GFX_CURVE_POINTS 16u
#define GFX_GRADE_TABLE 4096u           /* steps; the table has one more */

enum { GFX_CURVE_MASTER = 0, GFX_CURVE_R, GFX_CURVE_G, GFX_CURVE_B, GFX_CURVES };

/*
 * The grade's parameters, as `params.lua` declares them and a `.look`
 * stores them by name. A curve is up to 16 points `x0, y0, x1, y1, ...`
 * from 0 to 1 with rising x; fewer than two points is no curve.
 */
struct gfx_grade {
    float exposure;                     /* stops, -5 to 5 */
    float temperature, tint;            /* -1 to 1 */
    float lift[3], gamma[3], gain[3];   /* R, G, B: 0, 1, 1 change nothing */
    float contrast;                     /* -1 to 1 */
    float saturation;                   /* -1 (grey) to 1 */
    float curve[GFX_CURVES][2 * GFX_CURVE_POINTS];
    unsigned curve_points[GFX_CURVES];
};

/* What a grade becomes once, before any pixel: built by `gfx_grade_prepare`. */
struct gfx_grade_tables {
    float table[3][GFX_GRADE_TABLE + 1];
    float matrix[3][3];
    int plain;                          /* the grade changes nothing */
};

/* A grade that changes nothing. */
void gfx_grade_identity(struct gfx_grade *g);

/*
 * A monotone cubic through a curve's points (Fritsch and Carlson's: it
 * never overshoots, so a curve the person drew rising never dips), flat
 * before the first point and after the last. `n` points, `xy` as above.
 */
float gfx_curve_eval(const float *xy, unsigned n, float x);

void gfx_grade_prepare(const struct gfx_grade *g, struct gfx_grade_tables *t);

/* `n` premultiplied 16-bit pixels graded in place; alpha is kept. */
void gfx_grade16(uint16_t *px, size_t n, const struct gfx_grade_tables *t);

/* `n` of the desktop's pixels graded in place; alpha is kept. */
void gfx_grade_argb(uint32_t *px, size_t n, const struct gfx_grade_tables *t);

/*
 * A 3D LUT, `size` points along each side (2 to 65), `size^3` triples of
 * floats from 0 to 1 with red changing fastest, as a `.cube` file lists
 * them. Applied trilinearly to the straight colour, mixed with the
 * original by `strength` (0 to 1: a Look's strength slider), in place.
 * Reading a `.cube` file's text is the Lua side's (`docs/photoedit.md`,
 * *Looks*): untrusted text is not parsed in C.
 */
void gfx_lut3d16(uint16_t *px, size_t n, unsigned size, const float *lut, float strength);

/*
 * An HSL qualifier: how much each pixel is the colour asked for, as a
 * mask from 0 to 65535 - a secondary grade's selection. Hue in turns (0 to
 * 1, red at 0), saturation and lightness HSL's, 0 to 1. Each range is full
 * inside `lo..hi` (hue: within `width / 2` of `centre`, round the circle)
 * and falls to nothing over `soft` beyond it. A pixel whose alpha is 0 is
 * not selected.
 */
struct gfx_qualifier {
    float hue_centre, hue_width, hue_soft;
    float sat_lo, sat_hi, sat_soft;
    float lum_lo, lum_hi, lum_soft;
};

void gfx_qualify16(const uint16_t *px, size_t n, const struct gfx_qualifier *q, uint16_t *mask);

#endif /* KOSMOS_GFX_GRADE_H */

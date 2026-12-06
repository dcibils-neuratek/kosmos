/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Blend modes. `blendmode.h` says what they are and what a pixel is.
 *
 * **Two loops, one arithmetic.** `blend_px` below works a channel at a time
 * in `float`; `blend_px4` works the four channels as the four lanes of one
 * vector, with the same operations in the same order, so the two agree to
 * the bit (`tools/test_blendmode.c` holds them so, and holds the scalar one
 * to the specification's formula in doubles). A choice between two answers
 * is a select on a comparison's mask in the lanes and `?:` in the scalar
 * loop; both pick one exact value, so neither rounds.
 *
 * **Straight colours** are `c / a`, 0 where `a` is 0, and at most 1 - a
 * premultiplied pixel whose colour is past its alpha is somebody's bug, and
 * clamping it here keeps it from becoming a NaN downstream.
 *
 * **Back to 16 bits**: `v * 65535 + 0.5`, clamped to 0..65535, truncated,
 * and each colour channel then held to the pixel's alpha, so what leaves
 * is premultiplied whatever the rounding did.
 *
 * **Nothing to draw is nothing done**: where the source's alpha times the
 * opacity and cover is 0 the destination is left as it was, in both loops.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "blendmode.h"

static const float INV = 1.0f / 65535.0f;

static const char *const NAMES[GFX_BLEND_MODES] = {
    "normal", "multiply", "screen", "overlay", "darken", "lighten",
    "colour-dodge", "colour-burn", "hard-light", "soft-light",
    "difference", "exclusion", "add", "linear-burn",
};

const char *gfx_blendmode_name(unsigned mode)
{
    return mode < GFX_BLEND_MODES ? NAMES[mode] : NAMES[0];
}

int gfx_blendmode_find(const char *name)
{
    unsigned i;

    if (name == NULL) return -1;
    for (i = 0; i < GFX_BLEND_MODES; i++) {
        if (strcmp(name, NAMES[i]) == 0) return (int)i;
    }

    return -1;
}

/* ---- a channel at a time ---------------------------------------------- */

static inline float mn(float a, float b) { return a < b ? a : b; }
static inline float mx(float a, float b) { return a > b ? a : b; }

/* The square root a soft light needs, the same function the lanes call. */
static inline float root(float x)
{
    return __builtin_sqrtf(x);
}

static float B(unsigned mode, float cb, float cs)
{
    switch (mode) {
    case GFX_BLEND_MULTIPLY:
        return cb * cs;
    case GFX_BLEND_SCREEN:
        return cb + cs - cb * cs;
    case GFX_BLEND_OVERLAY: {           /* hard light with the two swapped */
        float t = 2.0f * cb;

        return cb <= 0.5f ? cs * t : cs + (t - 1.0f) - cs * (t - 1.0f);
    }
    case GFX_BLEND_DARKEN:
        return mn(cb, cs);
    case GFX_BLEND_LIGHTEN:
        return mx(cb, cs);
    case GFX_BLEND_COLOUR_DODGE: {
        float q = mn(1.0f, cb / (1.0f - cs));

        return cb == 0.0f ? 0.0f : cs == 1.0f ? 1.0f : q;
    }
    case GFX_BLEND_COLOUR_BURN: {
        float q = 1.0f - mn(1.0f, (1.0f - cb) / cs);

        return cb == 1.0f ? 1.0f : cs == 0.0f ? 0.0f : q;
    }
    case GFX_BLEND_HARD_LIGHT: {
        float t = 2.0f * cs;

        return cs <= 0.5f ? cb * t : cb + (t - 1.0f) - cb * (t - 1.0f);
    }
    case GFX_BLEND_SOFT_LIGHT: {
        float d = cb <= 0.25f ? ((16.0f * cb - 12.0f) * cb + 4.0f) * cb : root(cb);
        float lo = cb - (1.0f - 2.0f * cs) * cb * (1.0f - cb);
        float hi = cb + (2.0f * cs - 1.0f) * (d - cb);

        return cs <= 0.5f ? lo : hi;
    }
    case GFX_BLEND_DIFFERENCE: {
        float d = cb - cs;

        return d < 0.0f ? -d : d;
    }
    case GFX_BLEND_EXCLUSION:
        return cb + cs - 2.0f * cb * cs;
    case GFX_BLEND_ADD:
        return mn(1.0f, cb + cs);
    case GFX_BLEND_LINEAR_BURN:
        return mx(0.0f, cb + cs - 1.0f);
    default:
        return cs;
    }
}

static inline uint16_t out16(float v)
{
    float s = v * 65535.0f + 0.5f;

    if (!(s > 0.0f)) return 0;
    if (s >= 65535.0f) return 65535;
    return (uint16_t)s;
}

/*
 * Opacity times cover, 0 to 1. Full is exactly 1, whichever way it is said:
 * 65535 times the reciprocal of 65535 need not be 1 in floats, and a cover
 * of all 65535 must be the same as no cover at all, so a mask that is full
 * in one tile and absent in the next composites alike (the Canvas Kit
 * relies on it, `tools/test_canvas.c` holds it).
 */
static inline float cover_of(uint32_t opacity, const uint16_t *cover, size_t i)
{
    float k = opacity >= 65535u ? 1.0f : (float)opacity * INV;

    if (cover == NULL || cover[i] == 65535u) return k;
    return k * ((float)cover[i] * INV);
}

static inline float straight(float c, float a)
{
    return a > 0.0f ? mn(1.0f, c / a) : 0.0f;
}

void gfx_blend16_scalar(uint16_t *dst, const uint16_t *src, size_t n, unsigned mode,
                        uint32_t opacity, const uint16_t *cover, int atop)
{
    size_t i;
    unsigned c;

    if (mode >= GFX_BLEND_MODES) mode = GFX_BLEND_NORMAL;
    if (opacity > 65535u) opacity = 65535u;

    for (i = 0; i < n; i++) {
        uint16_t *d = dst + 4 * i;
        const uint16_t *s = src + 4 * i;
        float k = cover_of(opacity, cover, i);
        float sa = (float)s[3] * INV;
        float as = sa * k;
        float ab = (float)d[3] * INV;
        float fa = atop ? ab : 1.0f;
        float out[4];
        uint16_t a16;

        if (!(as > 0.0f)) continue;

        for (c = 0; c < 3; c++) {
            float cs = (float)s[c] * INV;
            float cb = (float)d[c] * INV;
            float b = B(mode, straight(cb, ab), straight(cs, sa));
            float csk = cs * k;

            out[c] = fa * (csk * (1.0f - ab) + as * ab * b) + cb * (1.0f - as);
        }
        out[3] = fa * as + ab * (1.0f - as);

        a16 = out16(out[3]);
        for (c = 0; c < 3; c++) {
            uint16_t v = out16(out[c]);

            d[c] = v > a16 ? a16 : v;
        }
        d[3] = a16;
    }
}

void gfx_lerp16_scalar(uint16_t *dst, const uint16_t *was, size_t n,
                       uint32_t opacity, const uint16_t *cover)
{
    size_t i;
    unsigned c;

    if (opacity > 65535u) opacity = 65535u;

    for (i = 0; i < n; i++) {
        float k = cover_of(opacity, cover, i);
        float out[4];
        uint16_t a16;

        if (k >= 1.0f) continue;                    /* all of `dst`, exactly */
        if (!(k > 0.0f)) {                          /* all of `was`, exactly */
            for (c = 0; c < 4; c++) dst[4 * i + c] = was[4 * i + c];
            continue;
        }
        for (c = 0; c < 4; c++) {
            float w = (float)was[4 * i + c] * INV;
            float d = (float)dst[4 * i + c] * INV;

            out[c] = w + (d - w) * k;
        }

        a16 = out16(out[3]);
        for (c = 0; c < 3; c++) {
            uint16_t v = out16(out[c]);

            dst[4 * i + c] = v > a16 ? a16 : v;
        }
        dst[4 * i + 3] = a16;
    }
}

/* ---- four lanes ------------------------------------------------------- */

typedef float    f32x4 __attribute__((vector_size(16)));
typedef int32_t  i32x4 __attribute__((vector_size(16)));
typedef uint16_t u16x4 __attribute__((vector_size(8)));

/* `m` true: `a`; else `b` - `m` being a comparison's all-ones or zero. */
static inline f32x4 sel(i32x4 m, f32x4 a, f32x4 b)
{
    return (f32x4)((m & (i32x4)a) | (~m & (i32x4)b));
}

static inline f32x4 splat(float v)
{
    return (f32x4){ v, v, v, v };
}

static inline f32x4 vmn(f32x4 a, f32x4 b) { return sel(a < b, a, b); }
static inline f32x4 vmx(f32x4 a, f32x4 b) { return sel(a > b, a, b); }

static f32x4 B4(unsigned mode, f32x4 cb, f32x4 cs)
{
    const f32x4 one = splat(1.0f), zero = splat(0.0f), half = splat(0.5f);
    const f32x4 two = splat(2.0f);

    switch (mode) {
    case GFX_BLEND_MULTIPLY:
        return cb * cs;
    case GFX_BLEND_SCREEN:
        return cb + cs - cb * cs;
    case GFX_BLEND_OVERLAY: {
        f32x4 t = two * cb;

        return sel(cb <= half, cs * t, cs + (t - one) - cs * (t - one));
    }
    case GFX_BLEND_DARKEN:
        return vmn(cb, cs);
    case GFX_BLEND_LIGHTEN:
        return vmx(cb, cs);
    case GFX_BLEND_COLOUR_DODGE: {
        f32x4 q = vmn(one, cb / (one - cs));

        return sel(cb == zero, zero, sel(cs == one, one, q));
    }
    case GFX_BLEND_COLOUR_BURN: {
        f32x4 q = one - vmn(one, (one - cb) / cs);

        return sel(cb == one, one, sel(cs == zero, zero, q));
    }
    case GFX_BLEND_HARD_LIGHT: {
        f32x4 t = two * cs;

        return sel(cs <= half, cb * t, cb + (t - one) - cb * (t - one));
    }
    case GFX_BLEND_SOFT_LIGHT: {
        f32x4 r = { root(cb[0]), root(cb[1]), root(cb[2]), root(cb[3]) };
        f32x4 poly = ((splat(16.0f) * cb - splat(12.0f)) * cb + splat(4.0f)) * cb;
        f32x4 d = sel(cb <= splat(0.25f), poly, r);
        f32x4 lo = cb - (one - two * cs) * cb * (one - cb);
        f32x4 hi = cb + (two * cs - one) * (d - cb);

        return sel(cs <= half, lo, hi);
    }
    case GFX_BLEND_DIFFERENCE: {
        f32x4 d = cb - cs;

        return sel(d < zero, -d, d);
    }
    case GFX_BLEND_EXCLUSION:
        return cb + cs - two * cb * cs;
    case GFX_BLEND_ADD:
        return vmn(one, cb + cs);
    case GFX_BLEND_LINEAR_BURN:
        return vmx(zero, cb + cs - one);
    default:
        return cs;
    }
}

static inline f32x4 load4(const uint16_t *p)
{
    u16x4 v;

    __builtin_memcpy(&v, p, sizeof(v));
    return __builtin_convertvector(v, f32x4) * splat(INV);
}

/* Back to 16 bits, as `out16` a lane at a time, and colour held to alpha. */
static inline void store4(uint16_t *p, f32x4 v)
{
    f32x4 s = v * splat(65535.0f) + splat(0.5f);
    u16x4 o;

    s = sel(s > splat(0.0f), s, splat(0.0f));
    s = sel(s >= splat(65535.0f), splat(65535.0f), s);
    o = __builtin_convertvector(s, u16x4);
    o[0] = o[0] > o[3] ? o[3] : o[0];
    o[1] = o[1] > o[3] ? o[3] : o[1];
    o[2] = o[2] > o[3] ? o[3] : o[2];
    __builtin_memcpy(p, &o, sizeof(o));
}

static inline f32x4 straight4(f32x4 c, float a)
{
    return a > 0.0f ? vmn(splat(1.0f), c / splat(a)) : splat(0.0f);
}

static void blend4(uint16_t *dst, const uint16_t *src, size_t n, unsigned mode,
                   uint32_t opacity, const uint16_t *cover, int atop)
{
    size_t i;

    if (mode >= GFX_BLEND_MODES) mode = GFX_BLEND_NORMAL;
    if (opacity > 65535u) opacity = 65535u;

    for (i = 0; i < n; i++) {
        uint16_t *d = dst + 4 * i;
        const uint16_t *s = src + 4 * i;
        float k = cover_of(opacity, cover, i);
        f32x4 vs, vd, b, o;
        float sa, as, ab, fa;

        sa = (float)s[3] * INV;
        as = sa * k;
        if (!(as > 0.0f)) continue;

        vs = load4(s);
        vd = load4(d);
        ab = vd[3];
        fa = atop ? ab : 1.0f;

        b = B4(mode, straight4(vd, ab), straight4(vs, sa));
        o = splat(fa) * (vs * splat(k) * splat(1.0f - ab) + splat(as) * splat(ab) * b)
          + vd * splat(1.0f - as);
        o[3] = fa * as + ab * (1.0f - as);
        store4(d, o);
    }
}

void gfx_blend16(uint16_t *dst, const uint16_t *src, size_t n, unsigned mode,
                 uint32_t opacity, const uint16_t *cover)
{
    blend4(dst, src, n, mode, opacity, cover, 0);
}

void gfx_blend16_atop(uint16_t *dst, const uint16_t *src, size_t n, unsigned mode,
                      uint32_t opacity, const uint16_t *cover)
{
    blend4(dst, src, n, mode, opacity, cover, 1);
}

void gfx_lerp16(uint16_t *dst, const uint16_t *was, size_t n,
                uint32_t opacity, const uint16_t *cover)
{
    size_t i;

    if (opacity > 65535u) opacity = 65535u;

    for (i = 0; i < n; i++) {
        float k = cover_of(opacity, cover, i);
        f32x4 w, d;

        if (k >= 1.0f) continue;
        if (!(k > 0.0f)) {
            __builtin_memcpy(dst + 4 * i, was + 4 * i, 8);
            continue;
        }
        w = load4(was + 4 * i);
        d = load4(dst + 4 * i);
        store4(dst + 4 * i, w + (d - w) * splat(k));
    }
}

/* ---- depths and the desktop ------------------------------------------- */

void gfx_widen8(uint16_t *dst, const uint8_t *src, size_t n)
{
    size_t i;

    for (i = 0; i < n; i++) dst[i] = (uint16_t)(src[i] * 257u);
}

/* `round(x / 257)`: exact for every 16-bit `x` (the test tries them all). */
void gfx_narrow16(uint8_t *dst, const uint16_t *src, size_t n)
{
    size_t i;

    for (i = 0; i < n; i++) dst[i] = (uint8_t)(((uint32_t)src[i] * 255u + 32895u) >> 16);
}

void gfx_rows16_to_argb(uint32_t *dst, const uint16_t *src, size_t n)
{
    size_t i;
    unsigned c;

    for (i = 0; i < n; i++) {
        const uint16_t *s = src + 4 * i;
        uint32_t a = s[3], a8 = (a * 255u + 32895u) >> 16, v = a8 << 24;

        if (a != 0) {
            for (c = 0; c < 3; c++) {
                uint32_t ch = s[c] > a ? a : s[c];
                uint32_t q = (ch * 510u + a) / (2u * a);   /* round(ch * 255 / a) */

                v |= q << (8 * (2 - c));
            }
        }
        dst[i] = v;
    }
}

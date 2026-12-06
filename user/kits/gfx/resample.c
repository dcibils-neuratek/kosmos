/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A picture at another size. `resample.h` says what the arithmetic is.
 *
 * **The plan**: for each output column and each output row, where its taps
 * begin, how many there are, and their weights - worked out once in
 * doubles, normalised, and kept as floats in the scratch. Edge taps are
 * folded onto the edge pixel there, so the loops never test a bound.
 *
 * **Down, then across, one output row at a time**: the source rows an
 * output row needs are summed, weighted, into one row of floats the
 * source's width, and that row is filtered across into the output. So the
 * scratch is the plans and one row, never a second picture.
 *
 * **Lanes**: a pixel's four channels are a vector's four lanes, as in
 * `blendmode.c`, and the scalar loops do the same operations in the same
 * order, a channel at a time, so the two agree to the bit.
 */

#include <stddef.h>
#include <stdint.h>

#include <math.h>

#include "resample.h"

typedef float    f32x4 __attribute__((vector_size(16)));
typedef uint16_t u16x4 __attribute__((vector_size(8)));
typedef int32_t  i32x4 __attribute__((vector_size(16)));

static const double PI = 3.14159265358979323846;

static double sinc(double x)
{
    if (x == 0.0) return 1.0;
    x *= PI;
    return sin(x) / x;
}

double gfx_filter_kernel(unsigned filter, double t)
{
    double a = t < 0 ? -t : t;

    switch (filter) {
    case GFX_FILTER_BOX:      return t >= -0.5 && t < 0.5 ? 1.0 : 0.0;
    case GFX_FILTER_BILINEAR: return a < 1.0 ? 1.0 - a : 0.0;
    case GFX_FILTER_LANCZOS3: return a < 3.0 ? sinc(t) * sinc(t / 3.0) : 0.0;
    default:                  return 0.0;
    }
}

double gfx_filter_support(unsigned filter)
{
    switch (filter) {
    case GFX_FILTER_BOX:      return 0.5;
    case GFX_FILTER_BILINEAR: return 1.0;
    case GFX_FILTER_LANCZOS3: return 3.0;
    default:                  return 0.0;
    }
}

/* How many taps one output pixel can have along an axis. */
static unsigned taps_most(unsigned filter, unsigned from, unsigned to)
{
    double s = (double)from / to;
    double support = gfx_filter_support(filter) * (s > 1.0 ? s : 1.0);

    return (unsigned)ceil(2.0 * support) + 2u;
}

/*
 * One axis's plan: `to` entries of `first` and `count`, then `to * most`
 * weights. Taps past the edge are added onto the edge pixel's weight.
 */
struct plan {
    unsigned *first, *count, most;
    float *weight;
};

static size_t plan_bytes(unsigned filter, unsigned from, unsigned to)
{
    unsigned most = taps_most(filter, from, to);
    size_t b = (size_t)to * 2u * sizeof(unsigned) + (size_t)to * most * sizeof(float);

    return (b + 15u) & ~(size_t)15u;
}

static void plan_make(struct plan *p, void *at, unsigned filter, unsigned from, unsigned to)
{
    double s = (double)from / to, scale = s > 1.0 ? s : 1.0;
    double support = gfx_filter_support(filter) * scale;
    unsigned x, most = taps_most(filter, from, to);

    p->first = at;
    p->count = p->first + to;
    p->weight = (float *)(void *)(p->count + to);
    p->most = most;

    for (x = 0; x < to; x++) {
        double u = (x + 0.5) * s - 0.5, sum = 0.0, left = 0.0, right = 0.0;
        long j0 = (long)ceil(u - support), j1 = (long)floor(u + support);
        long lo, hi, j;
        float *w = p->weight + (size_t)x * most;
        unsigned n, i;

        /* The taps that land past an edge are the edge pixel's. */
        lo = j0 < 0 ? 0 : j0;
        hi = j1 > (long)from - 1 ? (long)from - 1 : j1;
        if (lo > (long)from - 1) lo = (long)from - 1;
        if (hi < lo) hi = lo;
        n = (unsigned)(hi - lo + 1);
        for (i = 0; i < most; i++) w[i] = 0.0f;

        for (j = j0; j <= j1; j++) sum += gfx_filter_kernel(filter, (j - u) / scale);
        if (sum == 0.0) {                 /* no tap reached: the nearest pixel */
            long near = (long)floor(u + 0.5);

            near = near < lo ? lo : near > hi ? hi : near;
            p->first[x] = (unsigned)near;
            p->count[x] = 1;
            w[0] = 1.0f;
            continue;
        }

        for (j = j0; j <= j1; j++) {
            double k = gfx_filter_kernel(filter, (j - u) / scale);

            if (j <= lo) left += k;
            else if (j >= hi) right += k;
            else w[j - lo] = (float)(k / sum);
        }
        if (lo == hi) {
            w[0] = (float)((left + right) / sum);
        } else {
            w[0] = (float)(left / sum);
            w[n - 1] = (float)(right / sum);
        }

        p->first[x] = (unsigned)lo;
        p->count[x] = n;
    }
}

size_t gfx_resample_room(unsigned sw, unsigned sh, unsigned dw, unsigned dh, unsigned filter)
{
    if (sw == 0 || sh == 0 || dw == 0 || dh == 0 || filter >= GFX_FILTERS) return 0;
    return plan_bytes(filter, sw, dw) + plan_bytes(filter, sh, dh) + (size_t)sw * 4u * sizeof(float);
}

static inline uint16_t out16(float v)
{
    float s = v + 0.5f;

    if (!(s > 0.0f)) return 0;
    if (s >= 65535.0f) return 65535;
    return (uint16_t)s;
}

static int prepare(unsigned sw, unsigned sh, unsigned dw, unsigned dh, unsigned filter,
                   void *scratch, struct plan *px, struct plan *py, float **row)
{
    uint8_t *at = scratch;

    if (sw == 0 || sh == 0 || dw == 0 || dh == 0 || filter >= GFX_FILTERS || scratch == NULL) {
        return 0;
    }
    plan_make(px, at, filter, sw, dw);
    at += plan_bytes(filter, sw, dw);
    plan_make(py, at, filter, sh, dh);
    at += plan_bytes(filter, sh, dh);
    *row = (float *)(void *)at;
    return 1;
}

/* ---- a channel at a time ---------------------------------------------- */

int gfx_resample16_scalar(const uint16_t *src, size_t spitch, unsigned sw, unsigned sh,
                          uint16_t *dst, size_t dpitch, unsigned dw, unsigned dh,
                          unsigned filter, void *scratch)
{
    struct plan px, py;
    float *row;
    unsigned x, y, i, c;

    if (!prepare(sw, sh, dw, dh, filter, scratch, &px, &py, &row)) return 0;

    for (y = 0; y < dh; y++) {
        const float *wy = py.weight + (size_t)y * py.most;
        uint16_t *o = dst + (size_t)y * dpitch * 4u;

        for (x = 0; x < 4u * sw; x++) row[x] = 0.0f;
        for (i = 0; i < py.count[y]; i++) {
            const uint16_t *s = src + (size_t)(py.first[y] + i) * spitch * 4u;

            for (x = 0; x < 4u * sw; x++) row[x] += wy[i] * (float)s[x];
        }

        for (x = 0; x < dw; x++) {
            const float *wx = px.weight + (size_t)x * px.most;
            const float *r = row + (size_t)px.first[x] * 4u;
            float v[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
            uint16_t a;

            for (i = 0; i < px.count[x]; i++) {
                for (c = 0; c < 4; c++) v[c] += wx[i] * r[4u * i + c];
            }
            a = out16(v[3]);
            for (c = 0; c < 3; c++) {
                uint16_t q = out16(v[c]);

                o[4u * x + c] = q > a ? a : q;
            }
            o[4u * x + 3] = a;
        }
    }

    return 1;
}

/* ---- four lanes ------------------------------------------------------- */

static inline f32x4 splat(float v)
{
    return (f32x4){ v, v, v, v };
}

int gfx_resample16(const uint16_t *src, size_t spitch, unsigned sw, unsigned sh,
                   uint16_t *dst, size_t dpitch, unsigned dw, unsigned dh,
                   unsigned filter, void *scratch)
{
    struct plan px, py;
    float *row;
    unsigned x, y, i;

    if (!prepare(sw, sh, dw, dh, filter, scratch, &px, &py, &row)) return 0;

    for (y = 0; y < dh; y++) {
        const float *wy = py.weight + (size_t)y * py.most;
        uint16_t *o = dst + (size_t)y * dpitch * 4u;

        for (x = 0; x < sw; x++) {
            f32x4 z = splat(0.0f);

            __builtin_memcpy(row + 4u * x, &z, sizeof(z));
        }
        for (i = 0; i < py.count[y]; i++) {
            const uint16_t *s = src + (size_t)(py.first[y] + i) * spitch * 4u;
            f32x4 w = splat(wy[i]);

            for (x = 0; x < sw; x++) {
                u16x4 p;
                f32x4 acc;

                __builtin_memcpy(&p, s + 4u * x, sizeof(p));
                __builtin_memcpy(&acc, row + 4u * x, sizeof(acc));
                acc += w * __builtin_convertvector(p, f32x4);
                __builtin_memcpy(row + 4u * x, &acc, sizeof(acc));
            }
        }

        for (x = 0; x < dw; x++) {
            const float *wx = px.weight + (size_t)x * px.most;
            const float *r = row + (size_t)px.first[x] * 4u;
            f32x4 v = splat(0.0f);
            u16x4 q;

            for (i = 0; i < px.count[x]; i++) {
                f32x4 p;

                __builtin_memcpy(&p, r + 4u * i, sizeof(p));
                v += splat(wx[i]) * p;
            }
            v += splat(0.5f);
            v = (f32x4)((i32x4)v & (i32x4)(v > splat(0.0f)));   /* not past 0, and NaN is 0 */
            v = (f32x4)(((i32x4)v & ~(i32x4)(v >= splat(65535.0f)))
                      | ((i32x4)splat(65535.0f) & (i32x4)(v >= splat(65535.0f))));
            q = __builtin_convertvector(v, u16x4);
            q[0] = q[0] > q[3] ? q[3] : q[0];
            q[1] = q[1] > q[3] ? q[3] : q[1];
            q[2] = q[2] > q[3] ? q[3] : q[2];
            __builtin_memcpy(o + 4u * x, &q, sizeof(q));
        }
    }

    return 1;
}

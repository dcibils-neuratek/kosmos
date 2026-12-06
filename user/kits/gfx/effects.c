/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Filters. `effects.h` says what each one is.
 *
 * **The Gaussian** is two passes of exact integer arithmetic: 16-bit
 * channels times weights summing to 32768 is at most 65535 * 32768, under
 * 2^31, so a 32-bit lane holds any sum and the order of the sum cannot
 * change the answer. Down the columns the channels of a row are one array
 * of `4w` values and eight neighbours are one vector, as `blur.c` walks
 * its columns; across a row a pixel's four channels are the lanes. The
 * scalar loops are the reference and the tails (`tools/test_effects.c`).
 *
 * **Unsharp mask** works a pixel's four channels as four lanes of signed
 * 32 bits, the alpha lane left as it was. A right shift of a negative
 * number is arithmetic in GCC and clang, which both loops rely on alike.
 *
 * **High pass, grain and the vignette** are a channel at a time for now:
 * they run once when a slider moves, and P4 measures whether that is too
 * slow at the view's size.
 */

#include <stddef.h>
#include <stdint.h>

#include <math.h>

#include "effects.h"

typedef uint32_t u32x8 __attribute__((vector_size(32)));
typedef uint16_t u16x8 __attribute__((vector_size(16)));
typedef uint32_t u32x4 __attribute__((vector_size(16)));
typedef int32_t  i32x4 __attribute__((vector_size(16)));
typedef uint16_t u16x4 __attribute__((vector_size(8)));

static inline unsigned clamp(long i, unsigned n)
{
    if (i < 0) return 0;
    if ((unsigned long)i >= n) return n - 1;
    return (unsigned)i;
}

static double gauss_at(double d, float sigma)
{
    return exp(-d * d / (2.0 * (double)sigma * sigma));
}

/* Two passes over `exp` rather than a table of doubles: no 16 KB on the
 * stack of whichever thread asks. */
unsigned gfx_gauss_weights(float sigma, uint32_t *w)
{
    double sum = 0.0;
    unsigned r, i;
    long left = 32768;

    if (!(sigma >= 0.1f)) {
        w[0] = 32768u;
        return 0;
    }
    r = (unsigned)ceil(3.0 * sigma);
    if (r > GFX_GAUSS_MOST) r = GFX_GAUSS_MOST;

    for (i = 0; i <= 2u * r; i++) sum += gauss_at((double)i - r, sigma);
    for (i = 0; i <= 2u * r; i++) {
        w[i] = (uint32_t)floor(32768.0 * gauss_at((double)i - r, sigma) / sum + 0.5);
        left -= (long)w[i];
    }
    w[r] = (uint32_t)((long)w[r] + left);
    return r;
}

/* ---- a channel at a time ---------------------------------------------- */

static void across_scalar(const uint16_t *in, uint16_t *out, unsigned w,
                          const uint32_t *k, unsigned r)
{
    unsigned x, c, i;

    for (x = 0; x < w; x++) {
        uint32_t s[4] = { 0, 0, 0, 0 };

        for (i = 0; i <= 2u * r; i++) {
            const uint16_t *p = in + 4u * clamp((long)x + (long)i - (long)r, w);

            for (c = 0; c < 4; c++) s[c] += k[i] * p[c];
        }
        for (c = 0; c < 4; c++) out[4u * x + c] = (uint16_t)((s[c] + 16384u) >> 15);
    }
}

static void down_scalar(const uint16_t *in, size_t in_pitch, uint16_t *out, unsigned w,
                        unsigned h, unsigned y, unsigned c0, const uint32_t *k, unsigned r)
{
    unsigned c, i;

    for (c = c0; c < 4u * w; c++) {
        uint32_t s = 0;

        for (i = 0; i <= 2u * r; i++) {
            s += k[i] * in[(size_t)clamp((long)y + (long)i - (long)r, h) * in_pitch * 4u + c];
        }
        out[c] = (uint16_t)((s + 16384u) >> 15);
    }
}

void gfx_gauss16_scalar(const uint16_t *src, uint16_t *dst, size_t pitch,
                        unsigned w, unsigned h, float sigma, uint16_t *tmp)
{
    uint32_t k[2 * GFX_GAUSS_MOST + 1];
    unsigned r = gfx_gauss_weights(sigma, k), y;

    for (y = 0; y < h; y++) across_scalar(src + (size_t)y * pitch * 4u, tmp + (size_t)y * w * 4u, w, k, r);
    for (y = 0; y < h; y++) down_scalar(tmp, w, dst + (size_t)y * pitch * 4u, w, h, y, 0, k, r);
}

/* ---- lanes ------------------------------------------------------------ */

static void across4(const uint16_t *in, uint16_t *out, unsigned w, const uint32_t *k, unsigned r)
{
    unsigned x, i;

    for (x = 0; x < w; x++) {
        u32x4 s = { 0, 0, 0, 0 };
        u16x4 o;

        if (x >= r && x + r < w) {             /* no edge: no clamp */
            const uint16_t *p = in + 4u * (x - r);

            for (i = 0; i <= 2u * r; i++) {
                u16x4 v;

                __builtin_memcpy(&v, p + 4u * i, sizeof(v));
                s += __builtin_convertvector(v, u32x4) * k[i];
            }
        } else {
            for (i = 0; i <= 2u * r; i++) {
                u16x4 v;

                __builtin_memcpy(&v, in + 4u * clamp((long)x + (long)i - (long)r, w), sizeof(v));
                s += __builtin_convertvector(v, u32x4) * k[i];
            }
        }
        o = __builtin_convertvector((s + 16384u) >> 15, u16x4);
        __builtin_memcpy(out + 4u * x, &o, sizeof(o));
    }
}

static void down8(const uint16_t *in, uint16_t *out, unsigned w, unsigned h, unsigned y,
                  const uint32_t *k, unsigned r)
{
    unsigned c, i, n = 4u * w;

    for (c = 0; c + 8u <= n; c += 8u) {
        u32x8 s = { 0, 0, 0, 0, 0, 0, 0, 0 };
        u16x8 o;

        for (i = 0; i <= 2u * r; i++) {
            u16x8 v;

            __builtin_memcpy(&v, in + (size_t)clamp((long)y + (long)i - (long)r, h) * n + c, sizeof(v));
            s += __builtin_convertvector(v, u32x8) * k[i];
        }
        o = __builtin_convertvector((s + 16384u) >> 15, u16x8);
        __builtin_memcpy(out + c, &o, sizeof(o));
    }
    down_scalar(in, w, out, w, h, y, c, k, r);
}

void gfx_gauss16(const uint16_t *src, uint16_t *dst, size_t pitch,
                 unsigned w, unsigned h, float sigma, uint16_t *tmp)
{
    uint32_t k[2 * GFX_GAUSS_MOST + 1];
    unsigned r = gfx_gauss_weights(sigma, k), y;

    for (y = 0; y < h; y++) across4(src + (size_t)y * pitch * 4u, tmp + (size_t)y * w * 4u, w, k, r);
    for (y = 0; y < h; y++) down8(tmp, dst + (size_t)y * pitch * 4u, w, h, y, k, r);
}

/* ---- unsharp mask and high pass --------------------------------------- */

static int32_t amount_q(float amount)
{
    if (!(amount > 0.0f)) return 0;
    if (amount > 5.0f) amount = 5.0f;
    return (int32_t)(amount * 256.0f + 0.5f);
}

void gfx_unsharp16_scalar(uint16_t *pixels, const uint16_t *blurred, size_t pitch,
                          unsigned w, unsigned h, float amount, unsigned threshold)
{
    int32_t q = amount_q(amount), t = (int32_t)(threshold > 255u ? 255u : threshold) * 257;
    unsigned x, y, c;

    for (y = 0; y < h; y++) {
        uint16_t *p = pixels + (size_t)y * pitch * 4u;
        const uint16_t *b = blurred + (size_t)y * pitch * 4u;

        for (x = 0; x < w; x++) {
            int32_t a = p[4u * x + 3];

            for (c = 0; c < 3; c++) {
                int32_t v = p[4u * x + c], d = v - b[4u * x + c];
                int32_t m = d < 0 ? -d : d;

                if (m > t) v += (d * q + 128) >> 8;
                v = v < 0 ? 0 : v > a ? a : v;
                p[4u * x + c] = (uint16_t)v;
            }
        }
    }
}

void gfx_unsharp16(uint16_t *pixels, const uint16_t *blurred, size_t pitch,
                   unsigned w, unsigned h, float amount, unsigned threshold)
{
    int32_t q = amount_q(amount), t = (int32_t)(threshold > 255u ? 255u : threshold) * 257;
    unsigned x, y;

    for (y = 0; y < h; y++) {
        uint16_t *p = pixels + (size_t)y * pitch * 4u;
        const uint16_t *b = blurred + (size_t)y * pitch * 4u;

        for (x = 0; x < w; x++) {
            u16x4 pv, bv;
            i32x4 v, d, m, a, adj;

            __builtin_memcpy(&pv, p + 4u * x, sizeof(pv));
            __builtin_memcpy(&bv, b + 4u * x, sizeof(bv));
            v = __builtin_convertvector(pv, i32x4);
            d = v - __builtin_convertvector(bv, i32x4);
            m = (d ^ (d >> 31)) - (d >> 31);                 /* |d| */
            adj = ((d * q + 128) >> 8) & (m > t);
            a = (i32x4){ v[3], v[3], v[3], v[3] };
            v += adj;
            v &= v > 0;                                       /* not under 0 */
            v = (v & (v <= a)) | (a & (v > a));               /* not past alpha */
            pv = __builtin_convertvector(v, u16x4);
            pv[3] = p[4u * x + 3];
            __builtin_memcpy(p + 4u * x, &pv, sizeof(pv));
        }
    }
}

void gfx_highpass16(uint16_t *pixels, const uint16_t *blurred, size_t pitch,
                    unsigned w, unsigned h)
{
    unsigned x, y, c;

    for (y = 0; y < h; y++) {
        uint16_t *p = pixels + (size_t)y * pitch * 4u;
        const uint16_t *b = blurred + (size_t)y * pitch * 4u;

        for (x = 0; x < w; x++) {
            int32_t a = p[4u * x + 3];

            for (c = 0; c < 3; c++) {
                int32_t v = (int32_t)p[4u * x + c] - (int32_t)b[4u * x + c] + a / 2;

                p[4u * x + c] = (uint16_t)(v < 0 ? 0 : v > a ? a : v);
            }
        }
    }
}

/* ---- grain and the vignette ------------------------------------------- */

/* Chris Wellons's lowbias32: every bit of the input reaches every bit out. */
static inline uint32_t mix(uint32_t x)
{
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}

void gfx_grain16(uint16_t *pixels, size_t pitch, unsigned w, unsigned h,
                 long x0, long y0, float amount, int mono, uint32_t seed)
{
    unsigned x, y, c;
    float k;

    if (!(amount > 0.0f)) return;
    if (amount > 1.0f) amount = 1.0f;
    k = amount * 32767.5f / 65535.0f;     /* two uniforms of +-0.5: +-1 at most */

    for (y = 0; y < h; y++) {
        uint16_t *p = pixels + (size_t)y * pitch * 4u;

        for (x = 0; x < w; x++) {
            uint32_t at = mix((uint32_t)(x0 + (long)x) * 0x9E3779B1u ^ mix((uint32_t)(y0 + (long)y) ^ seed));
            int32_t a = p[4u * x + 3];

            if (a == 0) continue;
            for (c = 0; c < 3; c++) {
                uint32_t r = mono ? at : mix(at + c * 0x632BE5ABu);
                /* Two 16-bit uniforms summed: -65535 to 65535, triangular. */
                int32_t n = (int32_t)(r & 0xFFFFu) + (int32_t)(r >> 16) - 65535;
                int32_t v = (int32_t)p[4u * x + c] + (int32_t)lroundf((float)n * k * (float)a / 65535.0f);

                p[4u * x + c] = (uint16_t)(v < 0 ? 0 : v > a ? a : v);
            }
        }
    }
}

void gfx_vignette16(uint16_t *pixels, size_t pitch, unsigned w, unsigned h,
                    long x0, long y0, unsigned dw, unsigned dh,
                    float amount, float mid, float feather)
{
    float cx = (float)dw * 0.5f, cy = (float)dh * 0.5f;
    unsigned x, y, c;

    if (amount == 0.0f || dw == 0 || dh == 0) return;
    if (amount < -1.0f) amount = -1.0f;
    if (amount > 1.0f) amount = 1.0f;
    if (!(feather > 0.0001f)) feather = 0.0001f;

    for (y = 0; y < h; y++) {
        uint16_t *p = pixels + (size_t)y * pitch * 4u;
        float dy = ((float)(y0 + (long)y) + 0.5f - cy) / cy;

        for (x = 0; x < w; x++) {
            float dx = ((float)(x0 + (long)x) + 0.5f - cx) / cx;
            float d = sqrtf(dx * dx + dy * dy), t = (d - mid) / feather, f, kf;
            int32_t a = p[4u * x + 3];

            t = t < 0.0f ? 0.0f : t > 1.0f ? 1.0f : t;
            f = t * t * (3.0f - 2.0f * t);
            kf = amount * f;
            if (kf == 0.0f) continue;

            for (c = 0; c < 3; c++) {
                float v = (float)p[4u * x + c];
                int32_t o;

                v = kf < 0.0f ? v * (1.0f + kf) : v + ((float)a - v) * kf;
                o = (int32_t)(v + 0.5f);
                p[4u * x + c] = (uint16_t)(o < 0 ? 0 : o > a ? a : o);
            }
        }
    }
}

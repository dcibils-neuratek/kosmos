/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Resampling (`user/kits/gfx/resample.c`, `docs/photoedit.md` P0) held to
 * itself and to the kernels' definitions.
 *
 *   1. Four lanes are a channel at a time, to the bit: random premultiplied
 *      pictures, every filter, larger and smaller, odd sizes, one pixel
 *      wide, rows with a pitch wider than the picture.
 *   2. Every output pixel is a direct two-dimensional sum of the kernel in
 *      doubles - `K(x) K(y)` over every source pixel it reaches, the edge
 *      standing in past the edge, normalised - within one level of 65535.
 *      The kernels are written again here, from their definitions (Lanczos:
 *      `sinc(x) sinc(x / 3)` inside 3). Run as `test_resample lanczos2`, the
 *      direct sum uses Lanczos-2 instead, and the run must fail (the
 *      Makefile's control).
 *   3. The same size through Lanczos or bilinear is the picture, to the
 *      bit; a box to half the size is each 2 by 2's average, rounded.
 *   4. A plain colour stays that colour, to the bit, at every size.
 *   5. Nothing past a row's width is written.
 *   6. Colour never exceeds alpha, though Lanczos rings past both.
 *   7. Timed: 3000 by 2000 to 1400 by 933 through Lanczos, both ways.
 *
 * Built natively (NEON) and as x86-64 under Rosetta (SSE2), with
 * `-ffp-contract=off`.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "resample.h"

static const double PI = 3.14159265358979323846;

static unsigned failures, checks;
static int lanczos2_control;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("  %s\n", what);
    }
}

static uint32_t seed = 88172645u;

static uint32_t next(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

static void picture(uint16_t *p, size_t pitch, unsigned w, unsigned h)
{
    unsigned x, y, c;

    for (y = 0; y < h; y++) {
        for (x = 0; x < w; x++) {
            uint16_t *q = p + ((size_t)y * pitch + x) * 4u;
            uint32_t a = (next() & 3u) == 0 ? 0u : (next() & 1u) ? 65535u : next() >> 16;

            for (c = 0; c < 3; c++) q[c] = a == 0 ? 0 : (uint16_t)(next() % (a + 1u));
            q[3] = (uint16_t)a;
        }
    }
}

static const char *FILTER[] = { "box", "bilinear", "lanczos3" };

/* ---- the kernels again, from their definitions ------------------------- */

static double ref_kernel(unsigned f, double t)
{
    double a = fabs(t), lobes = lanczos2_control ? 2.0 : 3.0;

    if (f == GFX_FILTER_BOX) return t >= -0.5 && t < 0.5 ? 1.0 : 0.0;
    if (f == GFX_FILTER_BILINEAR) return a < 1.0 ? 1.0 - a : 0.0;
    if (a >= lobes) return 0.0;
    if (t == 0.0) return 1.0;
    return lobes * sin(PI * t) * sin(PI * t / lobes) / (PI * PI * t * t);
}

/* The weights one output coordinate gives each source coordinate. */
static void ref_weights(unsigned f, unsigned from, unsigned to, unsigned x, double *w)
{
    double s = (double)from / to, scale = s > 1 ? s : 1, u = (x + 0.5) * s - 0.5;
    double sum = 0;
    long j, reach = (long)(4 * scale) + 4;
    unsigned i;

    for (i = 0; i < from; i++) w[i] = 0;
    for (j = (long)floor(u) - reach; j <= (long)floor(u) + reach; j++) {
        double k = ref_kernel(f, (j - u) / scale);
        long at = j < 0 ? 0 : j >= (long)from ? (long)from - 1 : j;

        w[at] += k;
        sum += k;
    }
    if (sum == 0) {
        long near = (long)floor(u + 0.5);

        near = near < 0 ? 0 : near >= (long)from ? (long)from - 1 : near;
        w[near] = 1;
        return;
    }
    for (i = 0; i < from; i++) w[i] /= sum;
}

static uint16_t ref16(double v)
{
    double s = floor(v + 0.5);

    return s < 0 ? 0 : s > 65535 ? 65535 : (uint16_t)s;
}

/* 2: every output pixel as one sum over the source, in doubles. */
static unsigned direct(const uint16_t *src, unsigned sw, unsigned sh, const uint16_t *got,
                       size_t dpitch, unsigned dw, unsigned dh, unsigned f, unsigned *worst)
{
    double *wx = malloc((size_t)dw * sw * sizeof(double));
    double *wy = malloc((size_t)dh * sh * sizeof(double));
    unsigned x, y, i, j, c, bad = 0;

    for (x = 0; x < dw; x++) ref_weights(f, sw, dw, x, wx + (size_t)x * sw);
    for (y = 0; y < dh; y++) ref_weights(f, sh, dh, y, wy + (size_t)y * sh);

    for (y = 0; y < dh; y++) {
        for (x = 0; x < dw; x++) {
            double v[4] = { 0, 0, 0, 0 };
            uint16_t a, want[4];

            for (j = 0; j < sh; j++) {
                double kj = wy[(size_t)y * sh + j];

                if (kj == 0) continue;
                for (i = 0; i < sw; i++) {
                    double k = kj * wx[(size_t)x * sw + i];

                    if (k == 0) continue;
                    for (c = 0; c < 4; c++) v[c] += k * src[((size_t)j * sw + i) * 4 + c];
                }
            }
            a = ref16(v[3]);
            for (c = 0; c < 3; c++) {
                want[c] = ref16(v[c]);
                if (want[c] > a) want[c] = a;
            }
            want[3] = a;
            for (c = 0; c < 4; c++) {
                unsigned e = (unsigned)abs((int)want[c] - (int)got[((size_t)y * dpitch + x) * 4 + c]);

                if (e > *worst) *worst = e;
                if (e > 1) bad++;
            }
        }
    }

    free(wx); free(wy);
    return bad;
}

/* 1, 2, 5, 6 for one pair of sizes and one filter. */
static void pair(unsigned sw, unsigned sh, unsigned dw, unsigned dh, unsigned f)
{
    size_t dpitch = dw + 3u, dn = dpitch * dh * 4u;
    uint16_t *src = malloc((size_t)sw * sh * 8u);
    uint16_t *a = malloc(dn * 2u), *b = malloc(dn * 2u);
    void *scratch = aligned_alloc(16, (gfx_resample_room(sw, sh, dw, dh, f) + 15u) & ~(size_t)15u);
    unsigned i, lanes = 0, spare = 0, over = 0, worst = 0, ref;
    unsigned x, y;
    char what[200];

    picture(src, sw, sw, sh);
    for (i = 0; i < dn; i++) a[i] = b[i] = 0xBEEF;

    check(gfx_resample16(src, sw, sw, sh, a, dpitch, dw, dh, f, scratch), "resample refused sizes it takes");
    gfx_resample16_scalar(src, sw, sw, sh, b, dpitch, dw, dh, f, scratch);

    for (y = 0; y < dh; y++) {
        for (x = 0; x < dpitch; x++) {
            const uint16_t *p = a + ((size_t)y * dpitch + x) * 4u;
            const uint16_t *q = b + ((size_t)y * dpitch + x) * 4u;

            if (x >= dw) {
                for (i = 0; i < 4; i++) spare += p[i] != 0xBEEF || q[i] != 0xBEEF;
                continue;
            }
            for (i = 0; i < 4; i++) lanes += p[i] != q[i];
            for (i = 0; i < 3; i++) over += p[i] > p[3];
        }
    }

    ref = direct(src, sw, sh, b, dpitch, dw, dh, f, &worst);

    snprintf(what, sizeof(what), "%s %ux%u to %ux%u: %u channels differ four lanes from one",
             FILTER[f], sw, sh, dw, dh, lanes);
    check(lanes == 0, what);
    snprintf(what, sizeof(what), "%s %ux%u to %ux%u: %u channels more than one level from the "
             "direct sum of the kernel (worst %u)", FILTER[f], sw, sh, dw, dh, ref, worst);
    check(ref == 0, what);
    snprintf(what, sizeof(what), "%s %ux%u to %ux%u: %u channels past the width written",
             FILTER[f], sw, sh, dw, dh, spare);
    check(spare == 0, what);
    snprintf(what, sizeof(what), "%s %ux%u to %ux%u: colour past alpha %u times",
             FILTER[f], sw, sh, dw, dh, over);
    check(over == 0, what);

    free(src); free(a); free(b); free(scratch);
}

/* 3 and 4. */
static void exact(void)
{
    unsigned w = 37, h = 23, f, i, bad;
    uint16_t *src = malloc((size_t)w * h * 8u), *out = malloc((size_t)w * h * 8u);
    uint16_t *half = malloc((size_t)(w / 2 + 1) * (h / 2 + 1) * 8u);
    void *scratch = aligned_alloc(16, 1u << 20);
    char what[160];

    picture(src, w, w, h);
    for (f = GFX_FILTER_BILINEAR; f <= GFX_FILTER_LANCZOS3; f++) {
        gfx_resample16(src, w, w, h, out, w, w, h, f, scratch);
        snprintf(what, sizeof(what), "%s at the same size is not the picture", FILTER[f]);
        check(memcmp(src, out, (size_t)w * h * 8u) == 0, what);
    }

    {
        unsigned hw = 18, hh = 11, x, y, c;

        gfx_resample16(src, w, 36, 22, half, hw, hw, hh, GFX_FILTER_BOX, scratch);
        for (y = 0, bad = 0; y < hh; y++) {
            for (x = 0; x < hw; x++) {
                uint16_t want[4], a;

                for (c = 0; c < 4; c++) {
                    uint32_t s = src[((2 * y) * w + 2 * x) * 4 + c] + src[((2 * y) * w + 2 * x + 1) * 4 + c]
                               + src[((2 * y + 1) * w + 2 * x) * 4 + c] + src[((2 * y + 1) * w + 2 * x + 1) * 4 + c];

                    want[c] = (uint16_t)((s + 2) >> 2);
                }
                a = want[3];
                for (c = 0; c < 3; c++) if (want[c] > a) want[c] = a;
                for (c = 0; c < 4; c++) bad += want[c] != half[(y * hw + x) * 4 + c];
            }
        }
        snprintf(what, sizeof(what), "a box to half: %u channels are not the 2x2 average", bad);
        check(bad == 0, what);
    }

    for (f = 0; f < GFX_FILTERS; f++) {
        static const unsigned sizes[][2] = { { 5, 3 }, { 100, 70 }, { 1, 1 }, { 13, 41 } };
        unsigned k;

        for (i = 0; i < w * h; i++) {
            src[4 * i] = 1234; src[4 * i + 1] = 40000; src[4 * i + 2] = 0; src[4 * i + 3] = 50000;
        }
        for (k = 0, bad = 0; k < 4; k++) {
            unsigned dw = sizes[k][0], dh = sizes[k][1];
            uint16_t *o = malloc((size_t)dw * dh * 8u);

            gfx_resample16(src, w, w, h, o, dw, dw, dh, f, scratch);
            for (i = 0; i < dw * dh; i++) {
                bad += o[4 * i] != 1234 || o[4 * i + 1] != 40000 || o[4 * i + 2] != 0 || o[4 * i + 3] != 50000;
            }
            free(o);
        }
        snprintf(what, sizeof(what), "%s: a plain colour changed in %u pixels", FILTER[f], bad);
        check(bad == 0, what);
    }

    check(gfx_resample_room(0, 1, 1, 1, 0) == 0 && gfx_resample_room(1, 1, 1, 1, 9) == 0,
          "a size of 0 or a filter that is not one was given room");
    check(!gfx_resample16(src, w, w, h, out, w, 0, h, GFX_FILTER_BOX, scratch),
          "a width of 0 was resampled");

    free(src); free(out); free(half); free(scratch);
}

static double now(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void timed(void)
{
    unsigned sw = 3000, sh = 2000, dw = 1400, dh = 933, way, k;
    uint16_t *src = malloc((size_t)sw * sh * 8u), *dst = malloc((size_t)dw * dh * 8u);
    void *scratch = aligned_alloc(16, (gfx_resample_room(sw, sh, dw, dh, GFX_FILTER_LANCZOS3) + 15u) & ~(size_t)15u);
    double best[2] = { 1e9, 1e9 };

    picture(src, sw, sw, sh);
    for (way = 0; way < 2; way++) {
        for (k = 0; k < 3; k++) {
            double t = now();

            if (way == 0) gfx_resample16(src, sw, sw, sh, dst, dw, dw, dh, GFX_FILTER_LANCZOS3, scratch);
            else gfx_resample16_scalar(src, sw, sw, sh, dst, dw, dw, dh, GFX_FILTER_LANCZOS3, scratch);
            t = now() - t;
            if (t < best[way]) best[way] = t;
        }
    }
    printf("  lanczos3 3000x2000 to 1400x933: %.1f ms four lanes, %.1f a channel at a time\n",
           best[0] * 1e3, best[1] * 1e3);
    free(src); free(dst); free(scratch);
}

int main(int argc, char **argv)
{
    static const unsigned sizes[][4] = {
        { 17, 11, 40, 29 },     /* larger */
        { 64, 48, 21, 13 },     /* smaller, not a whole factor */
        { 50, 30, 50, 30 },     /* the same */
        { 9, 7, 3, 2 },         /* much smaller */
        { 1, 5, 7, 2 },         /* one column */
        { 33, 1, 8, 4 },        /* one row */
        { 23, 19, 23, 57 },     /* wider the same, taller */
        { 120, 90, 7, 5 },      /* a thumbnail */
    };
    unsigned i, f;

    lanczos2_control = argc > 1 && strcmp(argv[1], "lanczos2") == 0;

    for (f = 0; f < GFX_FILTERS; f++) {
        for (i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
            pair(sizes[i][0], sizes[i][1], sizes[i][2], sizes[i][3], f);
        }
    }
    exact();
    if (!lanczos2_control) timed();

    printf("resample: %u checks, %u failed%s\n", checks, failures,
           lanczos2_control ? " (the Lanczos-2 control: it must fail)" : "");
    return failures != 0;
}

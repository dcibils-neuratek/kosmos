/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The filters (`user/kits/gfx/effects.c`, `docs/photoedit.md` P0) held to
 * themselves and to their formulas.
 *
 *   1. The Gaussian's weights sum to 32768, are symmetric and never
 *      negative, for every sigma from 0.1 to the largest radius, and each is
 *      within one of 32768 times the normalised Gaussian.
 *   2. The lanes are a channel at a time, to the bit: random premultiplied
 *      pictures, awkward sizes (narrower than the radius, one pixel, a tail
 *      of seven channels), several sigmas, a pitch wider than the picture,
 *      in place and not.
 *   3. The blur is the two passes written here in doubles, from the
 *      weights, rounding between them as the kit does - to the bit. Run as
 *      `test_effects unrounded`, the passes here use the Gaussian's own
 *      weights, unrounded, and the run must fail (the Makefile's control).
 *   4. A blur is close to the true Gaussian: an impulse's spread against
 *      `exp(-d^2 / 2 sigma^2)` within 1.2% of its peak and two levels - the
 *      kernel ends at 3 sigma, where it is 1.1% of its peak, and a peak of
 *      a few hundred levels rounds by one or two.
 *   5. A plain colour comes back exactly; colour never passes alpha.
 *   6. A tile blurred with `r` pixels of margin is the picture's blur there.
 *   7. Unsharp mask: lanes are the scalar loop to the bit; amount 0 changes
 *      nothing; a flat picture is unchanged; a threshold above every
 *      difference changes nothing; an edge is steepened; alpha is kept.
 *   8. High pass of a flat picture is middle grey times alpha.
 *   9. Grain: amount 0 changes nothing; the same every time; a tile gets the
 *      picture's grain; it moves a pixel by at most its amount; mono moves
 *      the three channels alike; its mean is near 0; alpha 0 is untouched.
 *  10. The vignette: the formula in doubles within one level; the centre is
 *      untouched; a tile gets the picture's; darken and lighten go the way
 *      they say.
 *  11. Timed: a 1400 by 900 view through a sigma of 8, both ways.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "effects.h"

static unsigned failures, checks;
static int unrounded_control;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("  %s\n", what);
    }
}

static uint32_t seed = 1597334677u;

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

    for (y = 0; y < h; y++) for (x = 0; x < w; x++) {
        uint16_t *q = p + ((size_t)y * pitch + x) * 4u;
        uint32_t a = (next() & 3u) == 0 ? 0u : (next() & 1u) ? 65535u : next() >> 16;

        for (c = 0; c < 3; c++) q[c] = a == 0 ? 0 : (uint16_t)(next() % (a + 1u));
        q[3] = (uint16_t)a;
    }
}

static unsigned clampu(long i, unsigned n)
{
    return i < 0 ? 0u : (unsigned long)i >= n ? n - 1u : (unsigned)i;
}

/* 1 */
static void weights(void)
{
    static uint32_t w[2 * GFX_GAUSS_MOST + 1];
    float sigmas[] = { 0.1f, 0.3f, 0.5f, 1.0f, 1.7f, 3.0f, 8.0f, 25.0f, 100.0f, 341.0f, 500.0f };
    unsigned s, i, bad = 0;
    char what[160];

    for (s = 0; s < sizeof(sigmas) / sizeof(sigmas[0]); s++) {
        unsigned r = gfx_gauss_weights(sigmas[s], w);
        double sum = 0, g;
        uint32_t total = 0;
        int ok = r <= GFX_GAUSS_MOST;

        for (i = 0; i <= 2 * r; i++) sum += exp(-((double)i - r) * ((double)i - r) / (2.0 * sigmas[s] * sigmas[s]));
        for (i = 0; i <= 2 * r; i++) {
            g = exp(-((double)i - r) * ((double)i - r) / (2.0 * sigmas[s] * sigmas[s])) / sum * 32768.0;
            total += w[i];
            if ((int32_t)w[i] < 0 || w[i] != w[2 * r - i]) ok = 0;
            if (i != r && fabs(w[i] - g) > 0.5 + 1e-9) ok = 0;
            if (i == r && fabs(w[i] - g) > r + 1.0) ok = 0;
        }
        if (total != 32768u) ok = 0;
        if (!ok) bad++;
    }
    snprintf(what, sizeof(what), "the Gaussian's weights are wrong for %u sigmas", bad);
    check(bad == 0, what);
    check(gfx_gauss_weights(0.05f, w) == 0 && w[0] == 32768u, "a tiny sigma is not one weight");
}

/* 3: the two passes in doubles, from the weights. */
static unsigned passes(const uint16_t *src, size_t pitch, unsigned w, unsigned h, float sigma,
                       const uint16_t *got)
{
    static uint32_t k[2 * GFX_GAUSS_MOST + 1];
    unsigned r = gfx_gauss_weights(sigma, k), x, y, c, i, bad = 0;
    double *kw = malloc((2 * r + 1) * sizeof(double)), *mid = malloc((size_t)w * h * 4 * sizeof(double));
    double sum = 0;

    for (i = 0; i <= 2 * r; i++) {
        double g = exp(-((double)i - r) * ((double)i - r) / (2.0 * sigma * sigma));

        kw[i] = unrounded_control ? g : k[i] / 32768.0;
        sum += g;
    }
    if (unrounded_control) for (i = 0; i <= 2 * r; i++) kw[i] /= sum;

    for (y = 0; y < h; y++) for (x = 0; x < w; x++) for (c = 0; c < 4; c++) {
        double s = 0;

        for (i = 0; i <= 2 * r; i++) s += kw[i] * src[((size_t)y * pitch + clampu((long)x + i - r, w)) * 4 + c];
        mid[((size_t)y * w + x) * 4 + c] = floor(s + 0.5);
    }
    for (y = 0; y < h; y++) for (x = 0; x < w; x++) for (c = 0; c < 4; c++) {
        double s = 0;

        for (i = 0; i <= 2 * r; i++) s += kw[i] * mid[((size_t)clampu((long)y + i - r, h) * w + x) * 4 + c];
        if (floor(s + 0.5) != got[((size_t)y * pitch + x) * 4 + c]) bad++;
    }
    free(kw); free(mid);
    return bad;
}

/* 2, 3, 5 */
static void blur_pair(unsigned w, unsigned h, float sigma, int in_place)
{
    size_t pitch = w + 3u, n = pitch * h * 4u;
    uint16_t *src = malloc(n * 2), *a = malloc(n * 2), *b = malloc(n * 2), *tmp = malloc((size_t)w * h * 8u);
    unsigned i, lanes = 0, over = 0, spare = 0, ref;
    char what[200];

    for (i = 0; i < n; i++) src[i] = a[i] = b[i] = 0x5A5A;
    picture(src, pitch, w, h);
    if (in_place) {
        memcpy(a, src, n * 2); memcpy(b, src, n * 2);
        gfx_gauss16(a, a, pitch, w, h, sigma, tmp);
        gfx_gauss16_scalar(b, b, pitch, w, h, sigma, tmp);
    } else {
        gfx_gauss16(src, a, pitch, w, h, sigma, tmp);
        gfx_gauss16_scalar(src, b, pitch, w, h, sigma, tmp);
    }
    for (i = 0; i < n; i++) {
        unsigned x = (unsigned)((i / 4) % pitch);

        if (x >= w) { spare += a[i] != (in_place ? src[i] : 0x5A5A); continue; }
        lanes += a[i] != b[i];
        if (i % 4 != 3) over += a[i] > a[i - i % 4 + 3];
    }
    ref = passes(src, pitch, w, h, sigma, b);

    snprintf(what, sizeof(what), "gauss %ux%u sigma %.1f%s: %u channels differ in lanes, %u past "
             "alpha, %u past the width", w, h, sigma, in_place ? " in place" : "", lanes, over, spare);
    check(lanes == 0 && over == 0 && spare == 0, what);
    snprintf(what, sizeof(what), "gauss %ux%u sigma %.1f: %u channels differ from the two passes "
             "in doubles", w, h, sigma, ref);
    check(ref == 0, what);
    free(src); free(a); free(b); free(tmp);
}

/* 4, 5, 6 */
static void blur_shape(void)
{
    unsigned w = 81, h = 81, x, y, i, bad;
    uint16_t *p = calloc((size_t)w * h * 4, 2), *tmp = malloc((size_t)w * h * 8);
    float sigma = 6.0f;
    double peak, worst = 0;
    char what[160];

    for (y = 0; y < h; y++) for (x = 0; x < w; x++) p[(y * w + x) * 4 + 3] = 65535;
    p[(40 * w + 40) * 4 + 0] = 65535;
    gfx_gauss16(p, p, w, w, h, sigma, tmp);
    peak = p[(40 * w + 40) * 4];
    for (y = 0; y < h; y++) for (x = 0; x < w; x++) {
        double d2 = ((double)x - 40) * ((double)x - 40) + ((double)y - 40) * ((double)y - 40);
        double e = fabs(p[(y * w + x) * 4] - peak * exp(-d2 / (2.0 * sigma * sigma)));

        if (e > worst) worst = e;
    }
    snprintf(what, sizeof(what), "an impulse is %.1f%% of its peak from the true Gaussian", worst / peak * 100);
    check(worst <= peak * 0.012 + 2.0, what);

    for (i = 0; i < w * h; i++) { p[4 * i] = 1234; p[4 * i + 1] = 30000; p[4 * i + 2] = 0; p[4 * i + 3] = 40000; }
    gfx_gauss16(p, p, w, w, h, 13.0f, tmp);
    for (i = 0, bad = 0; i < w * h; i++) bad += p[4 * i] != 1234 || p[4 * i + 1] != 30000 || p[4 * i + 2] != 0 || p[4 * i + 3] != 40000;
    snprintf(what, sizeof(what), "a plain colour changed in %u pixels", bad);
    check(bad == 0, what);

    /* 6: a tile of the picture with its margin. */
    {
        unsigned W = 200, H = 150, tx = 70, ty = 40, tw = 50, th = 60, r = 9;  /* sigma 3 */
        uint16_t *pic = malloc((size_t)W * H * 8), *whole = malloc((size_t)W * H * 8);
        uint16_t *t = malloc((size_t)(tw + 2 * r) * (th + 2 * r) * 8), *tt = malloc((size_t)(tw + 2 * r) * (th + 2 * r) * 8);
        uint16_t *big = malloc((size_t)W * H * 8);

        picture(pic, W, W, H);
        gfx_gauss16(pic, whole, W, W, H, 3.0f, big);
        for (y = 0; y < th + 2 * r; y++) memcpy(t + (size_t)y * (tw + 2 * r) * 4, pic + ((size_t)(ty - r + y) * W + tx - r) * 4, (tw + 2 * r) * 8);
        gfx_gauss16(t, t, tw + 2 * r, tw + 2 * r, th + 2 * r, 3.0f, tt);
        for (y = 0, bad = 0; y < th; y++) {
            bad += memcmp(t + ((size_t)(y + r) * (tw + 2 * r) + r) * 4, whole + ((size_t)(ty + y) * W + tx) * 4, tw * 8) != 0;
        }
        snprintf(what, sizeof(what), "a tile with its margin differs from the picture's blur in %u rows", bad);
        check(bad == 0, what);
        free(pic); free(whole); free(t); free(tt); free(big);
    }
    free(p); free(tmp);
}

/* 7 and 8 */
static void sharpen(void)
{
    unsigned w = 97, h = 33, i, bad;
    size_t n = (size_t)w * h * 4;
    uint16_t *p = malloc(n * 2), *b = malloc(n * 2), *a = malloc(n * 2), *s = malloc(n * 2), *tmp = malloc(n * 2);
    char what[160];

    picture(p, w, w, h);
    gfx_gauss16(p, b, w, w, h, 2.0f, tmp);
    memcpy(a, p, n * 2); memcpy(s, p, n * 2);
    gfx_unsharp16(a, b, w, w, h, 1.7f, 3);
    gfx_unsharp16_scalar(s, b, w, w, h, 1.7f, 3);
    for (i = 0, bad = 0; i < n; i++) bad += a[i] != s[i];
    snprintf(what, sizeof(what), "unsharp: %u channels differ in lanes from one at a time", bad);
    check(bad == 0, what);
    for (i = 0, bad = 0; i < n; i += 4) bad += a[i + 3] != p[i + 3] || a[i] > a[i + 3] || a[i + 1] > a[i + 3] || a[i + 2] > a[i + 3];
    check(bad == 0, "unsharp changed alpha or put colour past it");

    memcpy(a, p, n * 2);
    gfx_unsharp16(a, b, w, w, h, 0.0f, 0);
    check(memcmp(a, p, n * 2) == 0, "unsharp at amount 0 changed the picture");
    memcpy(a, p, n * 2);
    gfx_unsharp16(a, b, w, w, h, 3.0f, 255);
    for (i = 0, bad = 0; i < n; i++) bad += a[i] != p[i] && abs((int)p[i] - (int)b[i]) <= 255 * 257;
    check(bad == 0, "a threshold above every difference still sharpened");

    /* An edge: dark | light, opaque. Sharpened, the dark side darkens. */
    for (i = 0; i < w * h; i++) {
        uint16_t v = (i % w) < w / 2 ? 20000 : 40000;

        p[4 * i] = p[4 * i + 1] = p[4 * i + 2] = v; p[4 * i + 3] = 65535;
    }
    gfx_gauss16(p, b, w, w, h, 2.0f, tmp);
    memcpy(a, p, n * 2);
    gfx_unsharp16(a, b, w, w, h, 1.0f, 0);
    check(a[(10 * w + w / 2 - 1) * 4] < 20000 && a[(10 * w + w / 2) * 4] > 40000 && a[(10 * w + 3) * 4] == 20000,
          "unsharp did not steepen an edge, or touched the flat part");

    /* 8: high pass of flat is grey times alpha. */
    for (i = 0; i < w * h; i++) { p[4 * i] = p[4 * i + 1] = p[4 * i + 2] = 9000; p[4 * i + 3] = 50000; }
    gfx_gauss16(p, b, w, w, h, 4.0f, tmp);
    gfx_highpass16(p, b, w, w, h);
    for (i = 0, bad = 0; i < w * h; i++) bad += p[4 * i] != 25000 || p[4 * i + 3] != 50000;
    snprintf(what, sizeof(what), "high pass of a flat picture: %u pixels are not middle grey", bad);
    check(bad == 0, what);

    free(p); free(b); free(a); free(s); free(tmp);
}

/* 9 */
static void grain(void)
{
    unsigned w = 120, h = 80, i, bad, y;
    size_t n = (size_t)w * h * 4;
    uint16_t *p = malloc(n * 2), *a = malloc(n * 2), *b = malloc(n * 2);
    double mean = 0;
    char what[160];

    for (i = 0; i < w * h; i++) { p[4 * i] = 30000; p[4 * i + 1] = 31000; p[4 * i + 2] = 32000; p[4 * i + 3] = 65535; }
    p[3] = 0; p[0] = p[1] = p[2] = 0;

    memcpy(a, p, n * 2);
    gfx_grain16(a, w, w, h, 0, 0, 0.0f, 0, 7);
    check(memcmp(a, p, n * 2) == 0, "grain 0 changed the picture");

    memcpy(a, p, n * 2); memcpy(b, p, n * 2);
    gfx_grain16(a, w, w, h, 0, 0, 0.1f, 0, 7);
    gfx_grain16(b, w, w, h, 0, 0, 0.1f, 0, 7);
    check(memcmp(a, b, n * 2) == 0, "grain is not the same twice");
    check(memcmp(a, p, n * 2) != 0, "grain did nothing");
    check(a[0] == 0 && a[1] == 0 && a[2] == 0 && a[3] == 0, "grain coloured a transparent pixel");

    for (i = 1, bad = 0; i < w * h; i++) {
        int d = (int)a[4 * i] - 30000;

        bad += abs(d) > (int)(0.1 * 32767.5 + 1);
        mean += d;
    }
    mean /= w * h - 1;
    snprintf(what, sizeof(what), "grain moved %u pixels past its amount; its mean is %.1f", bad, mean);
    check(bad == 0 && fabs(mean) < 200, what);

    /* A tile: the part from (30, 20) on, given its document coordinates. */
    memcpy(b, p, n * 2);
    gfx_grain16(b + ((size_t)20 * w + 30) * 4, w, 50, 40, 30, 20, 0.1f, 0, 7);
    for (y = 20, bad = 0; y < 60; y++) bad += memcmp(b + ((size_t)y * w + 30) * 4, a + ((size_t)y * w + 30) * 4, 50 * 8) != 0;
    snprintf(what, sizeof(what), "a tile's grain differs from the picture's in %u rows", bad);
    check(bad == 0, what);

    memcpy(a, p, n * 2);
    gfx_grain16(a, w, w, h, 0, 0, 0.2f, 1, 9);
    for (i = 1, bad = 0; i < w * h; i++) {
        int d0 = (int)a[4 * i] - 30000, d1 = (int)a[4 * i + 1] - 31000, d2 = (int)a[4 * i + 2] - 32000;

        bad += d0 != d1 || d1 != d2;
    }
    snprintf(what, sizeof(what), "mono grain moved the channels apart in %u pixels", bad);
    check(bad == 0, what);

    free(p); free(a); free(b);
}

/* 10 */
static void vignette(void)
{
    unsigned W = 300, H = 200, i, x, y, bad = 0;
    size_t n = (size_t)W * H * 4;
    uint16_t *p = malloc(n * 2), *a = malloc(n * 2), *b = malloc(n * 2);
    char what[160];

    picture(p, W, W, H);
    for (i = 0; i < W * H; i++) { p[4 * i + 3] = 65535; }
    memcpy(a, p, n * 2);
    gfx_vignette16(a, W, W, H, 0, 0, W, H, -0.6f, 0.4f, 0.8f);

    for (y = 0; y < H; y++) for (x = 0; x < W; x++) {
        double dx = (x + 0.5 - W / 2.0) / (W / 2.0), dy = (y + 0.5 - H / 2.0) / (H / 2.0);
        double d = sqrt(dx * dx + dy * dy), t = (d - 0.4) / 0.8, f, k;
        unsigned c;

        t = t < 0 ? 0 : t > 1 ? 1 : t;
        f = t * t * (3 - 2 * t);
        k = -0.6 * f;
        for (c = 0; c < 3; c++) {
            double want = floor(p[(y * W + x) * 4 + c] * (1 + k) + 0.5);

            if (fabs(want - a[(y * W + x) * 4 + c]) > 1) bad++;
        }
    }
    snprintf(what, sizeof(what), "the vignette is more than a level from its formula in %u channels", bad);
    check(bad == 0, what);
    check(memcmp(a + ((size_t)100 * W + 150) * 4, p + ((size_t)100 * W + 150) * 4, 8) == 0, "the vignette touched the centre");

    memcpy(b, p, n * 2);
    gfx_vignette16(b + ((size_t)10 * W + 200) * 4, W, 90, 70, 200, 10, W, H, -0.6f, 0.4f, 0.8f);
    for (y = 10, bad = 0; y < 80; y++) bad += memcmp(b + ((size_t)y * W + 200) * 4, a + ((size_t)y * W + 200) * 4, 90 * 8) != 0;
    snprintf(what, sizeof(what), "a tile's vignette differs from the picture's in %u rows", bad);
    check(bad == 0, what);

    memcpy(b, p, n * 2);
    gfx_vignette16(b, W, W, H, 0, 0, W, H, 0.5f, 0.2f, 0.5f);
    check(b[0] >= p[0] && b[1] >= p[1] && a[0] <= p[0], "lighten did not lighten a corner, or darken darken it");

    free(p); free(a); free(b);
}

static double now(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void timed(void)
{
    unsigned w = 1400, h = 900, way, k;
    uint16_t *p = malloc((size_t)w * h * 8), *tmp = malloc((size_t)w * h * 8);
    double best[2] = { 1e9, 1e9 };

    picture(p, w, w, h);
    for (way = 0; way < 2; way++) for (k = 0; k < 3; k++) {
        double t = now();

        if (way == 0) gfx_gauss16(p, p, w, w, h, 8.0f, tmp);
        else gfx_gauss16_scalar(p, p, w, w, h, 8.0f, tmp);
        t = now() - t;
        if (t < best[way]) best[way] = t;
    }
    printf("  gauss sigma 8, 1400x900: %.1f ms in lanes, %.1f a channel at a time\n", best[0] * 1e3, best[1] * 1e3);
    free(p); free(tmp);
}

int main(int argc, char **argv)
{
    static const unsigned sizes[][2] = { { 37, 23 }, { 1, 9 }, { 9, 1 }, { 5, 40 }, { 64, 3 }, { 15, 15 } };
    static const float sigmas[] = { 0.05f, 0.7f, 2.0f, 5.5f };
    unsigned i, s;

    unrounded_control = argc > 1 && strcmp(argv[1], "unrounded") == 0;

    weights();
    for (i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
        for (s = 0; s < sizeof(sigmas) / sizeof(sigmas[0]); s++) {
            blur_pair(sizes[i][0], sizes[i][1], sigmas[s], (i + s) & 1);
        }
    }
    blur_shape();
    sharpen();
    grain();
    vignette();
    if (!unrounded_control) timed();

    printf("effects: %u checks, %u failed%s\n", checks, failures,
           unrounded_control ? " (the unrounded control: it must fail)" : "");
    return failures != 0;
}

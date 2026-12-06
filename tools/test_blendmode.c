/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The blend modes (`user/kits/gfx/blendmode.c`, `docs/photoedit.md` P0)
 * held to themselves and to the specification.
 *
 *   1. Four lanes are a channel at a time, to the bit: every mode, plain and
 *      clipped (atop), at random opacities, with and without a cover, over
 *      random premultiplied pixels and the awkward ones (alpha 0 and full,
 *      colours 0, half and full).
 *   2. A channel at a time is the W3C's formula, written here in doubles
 *      from straight colours, within one level of 65535 - for every mode.
 *   3. The formula is not symmetric: for every mode the reference with the
 *      two pixels swapped disagrees with the kit somewhere. Run as
 *      `test_blendmode swap`, the reference swaps them everywhere, and the
 *      run must fail (the Makefile's control).
 *   4. Known answers: Normal at full opacity is the source; a transparent
 *      source leaves the destination to the bit; a cover of 65535 is no
 *      cover, to the bit; a clip leaves the
 *      destination's alpha to the bit; 50% grey multiplied by itself is 25%;
 *      white screened is white; Difference of a pixel with itself is black.
 *   5. A pass-through group's lerp: the lanes are the scalar loop to the bit,
 *      opacity 0 is `was` and full is `dst`.
 *   6. Widening and narrowing: every 8-bit value widened and narrowed comes
 *      back, and every 16-bit value narrows to `round(x / 257)`.
 *   7. A premultiplied row to the desktop's `0xAARRGGBB`, against doubles.
 *   8. Names: every mode's name finds it again; a strange name is -1.
 *   9. Timed: a 1400 by 900 view's worth, Normal and Soft Light, both ways.
 *
 * Built natively (NEON) and as x86-64 under Rosetta (SSE2), with
 * `-ffp-contract=off`, as `test_dsp` is.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "blendmode.h"

static unsigned failures, checks;
static int swap_control;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("  %s\n", what);
    }
}

static uint32_t seed = 2463534242u;

static uint32_t next(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

/* A random premultiplied pixel, the awkward values often. */
static void pixel(uint16_t *p)
{
    static const uint16_t odd[] = { 0, 1, 32767, 32768, 65534, 65535 };
    uint32_t r = next();
    uint16_t a;
    unsigned c;

    a = (r & 7u) == 0 ? odd[(r >> 3) % 6u] : (uint16_t)(next() >> 16);
    if ((r & 0x30u) == 0x30u) a = 65535;
    for (c = 0; c < 3; c++) {
        uint32_t q = next();

        if ((q & 7u) == 0) p[c] = (q & 8u) ? a : 0;
        else if ((q & 7u) == 1) p[c] = a / 2u;
        else p[c] = a == 0 ? 0 : (uint16_t)((q >> 8) % ((uint32_t)a + 1u));
    }
    p[3] = a;
}

/* ---- the specification, in doubles ------------------------------------ */

static double dmin(double a, double b) { return a < b ? a : b; }
static double dmax(double a, double b) { return a > b ? a : b; }

static double hard(double cb, double cs)
{
    return cs <= 0.5 ? cb * 2.0 * cs : cb + (2.0 * cs - 1.0) - cb * (2.0 * cs - 1.0);
}

static double ref_B(unsigned mode, double cb, double cs)
{
    switch (mode) {
    case GFX_BLEND_MULTIPLY:     return cb * cs;
    case GFX_BLEND_SCREEN:       return cb + cs - cb * cs;
    case GFX_BLEND_OVERLAY:      return hard(cs, cb);
    case GFX_BLEND_DARKEN:       return dmin(cb, cs);
    case GFX_BLEND_LIGHTEN:      return dmax(cb, cs);
    case GFX_BLEND_COLOUR_DODGE:
        if (cb == 0.0) return 0.0;
        if (cs == 1.0) return 1.0;
        return dmin(1.0, cb / (1.0 - cs));
    case GFX_BLEND_COLOUR_BURN:
        if (cb == 1.0) return 1.0;
        if (cs == 0.0) return 0.0;
        return 1.0 - dmin(1.0, (1.0 - cb) / cs);
    case GFX_BLEND_HARD_LIGHT:   return hard(cb, cs);
    case GFX_BLEND_SOFT_LIGHT: {
        double d = cb <= 0.25 ? ((16.0 * cb - 12.0) * cb + 4.0) * cb : sqrt(cb);

        if (cs <= 0.5) return cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb);
        return cb + (2.0 * cs - 1.0) * (d - cb);
    }
    case GFX_BLEND_DIFFERENCE:   return fabs(cb - cs);
    case GFX_BLEND_EXCLUSION:    return cb + cs - 2.0 * cb * cs;
    case GFX_BLEND_ADD:          return dmin(1.0, cb + cs);
    case GFX_BLEND_LINEAR_BURN:  return dmax(0.0, cb + cs - 1.0);
    default:                     return cs;
    }
}

static uint16_t ref16(double v)
{
    double s = floor(v * 65535.0 + 0.5);

    return s < 0 ? 0 : s > 65535 ? 65535 : (uint16_t)s;
}

static void ref_blend(uint16_t *d, const uint16_t *s, unsigned mode, uint32_t opacity,
                      int cover, int atop)
{
    double k = opacity / 65535.0 * (cover < 0 ? 1.0 : cover / 65535.0);
    double sa = s[3] / 65535.0, as = sa * k, ab = d[3] / 65535.0;
    double fa = atop ? ab : 1.0, out[4];
    uint16_t a16;
    unsigned c;

    if (!(as > 0.0)) return;

    for (c = 0; c < 3; c++) {
        double Cs = sa > 0 ? dmin(1.0, s[c] / 65535.0 / sa) : 0.0;
        double Cb = ab > 0 ? dmin(1.0, d[c] / 65535.0 / ab) : 0.0;
        double b = ref_B(mode, Cb, Cs);

        out[c] = fa * (s[c] / 65535.0 * k * (1.0 - ab) + as * ab * b)
               + d[c] / 65535.0 * (1.0 - as);
    }
    out[3] = fa * as + ab * (1.0 - as);

    a16 = ref16(out[3]);
    for (c = 0; c < 3; c++) {
        uint16_t v = ref16(out[c]);

        d[c] = v > a16 ? a16 : v;
    }
    d[3] = a16;
}

/* ---- 1, 2 and 3 -------------------------------------------------------- */

#define N 4099u

static void modes(int atop)
{
    static uint16_t src[4 * N], dst[4 * N], a[4 * N], b[4 * N], r[4 * N], w[4 * N];
    static uint16_t cover[N];
    unsigned mode, round, i;
    char what[200];

    for (mode = 0; mode < GFX_BLEND_MODES; mode++) {
        unsigned lanes_bad = 0, ref_bad = 0, swapped_differ = 0, worst = 0;

        for (round = 0; round < 6; round++) {
            uint32_t opacity = round == 0 ? 65535u : round == 1 ? 0u : (next() >> 16);
            int use_cover = round >= 3;

            for (i = 0; i < N; i++) {
                pixel(src + 4 * i);
                pixel(dst + 4 * i);
                cover[i] = (uint16_t)(next() >> 16);
            }
            memcpy(a, dst, sizeof(dst));
            memcpy(b, dst, sizeof(dst));
            memcpy(r, dst, sizeof(dst));

            if (atop) gfx_blend16_atop(a, src, N, mode, opacity, use_cover ? cover : NULL);
            else gfx_blend16(a, src, N, mode, opacity, use_cover ? cover : NULL);
            gfx_blend16_scalar(b, src, N, mode, opacity, use_cover ? cover : NULL, atop);

            for (i = 0; i < N; i++) {
                int cv = use_cover ? cover[i] : -1;
                unsigned c;

                ref_blend(r + 4 * i, src + 4 * i, mode, opacity, cv, atop);

                /* The swapped reference: the destination laid on the source. */
                memcpy(w + 4 * i, src + 4 * i, 8);
                ref_blend(w + 4 * i, dst + 4 * i, mode, opacity, cv, atop);
                if (swap_control) memcpy(r + 4 * i, w + 4 * i, 8);

                for (c = 0; c < 4; c++) {
                    unsigned e = (unsigned)abs((int)b[4 * i + c] - (int)r[4 * i + c]);

                    if (a[4 * i + c] != b[4 * i + c]) lanes_bad++;
                    if (e > worst) worst = e;
                    if (e > 1) ref_bad++;
                    if (abs((int)b[4 * i + c] - (int)w[4 * i + c]) > 1) swapped_differ++;
                }
            }
        }

        snprintf(what, sizeof(what), "%s%s: %u channels differ four lanes from one at a time",
                 gfx_blendmode_name(mode), atop ? " (atop)" : "", lanes_bad);
        check(lanes_bad == 0, what);
        snprintf(what, sizeof(what), "%s%s: %u channels more than one level from the "
                 "specification (worst %u)", gfx_blendmode_name(mode), atop ? " (atop)" : "",
                 ref_bad, worst);
        check(ref_bad == 0, what);
        snprintf(what, sizeof(what), "%s%s: the reference with its inputs swapped agrees "
                 "with the kit everywhere - the check cannot tell them apart",
                 gfx_blendmode_name(mode), atop ? " (atop)" : "");
        check(swapped_differ > 0, what);
    }
}

/* ---- 4 ------------------------------------------------------------------ */

static void known(void)
{
    uint16_t d[4], s[4], keep[4];
    unsigned i, bad;
    char what[160];

    for (i = 0, bad = 0; i < 2000; i++) {
        pixel(d); pixel(s); s[3] = 65535;
        if (s[0] > 65535) s[0] = 65535;
        gfx_blend16(d, s, 1, GFX_BLEND_NORMAL, 65535, NULL);
        if (memcmp(d, s, 8) != 0) bad++;
    }
    snprintf(what, sizeof(what), "Normal at full opacity: %u of 2000 pixels are not the source", bad);
    check(bad == 0, what);

    for (i = 0, bad = 0; i < 2000; i++) {
        unsigned mode = i % GFX_BLEND_MODES;

        pixel(d); pixel(s); s[3] = 0; s[0] = s[1] = s[2] = 0;
        memcpy(keep, d, 8);
        gfx_blend16(d, s, 1, mode, 65535, NULL);
        if (memcmp(d, keep, 8) != 0) bad++;
        pixel(s);
        gfx_blend16(d, s, 1, mode, 0, NULL);
        if (memcmp(d, keep, 8) != 0) bad++;
    }
    snprintf(what, sizeof(what), "nothing drawn: %u destinations changed", bad);
    check(bad == 0, what);

    for (i = 0, bad = 0; i < 4000; i++) {
        unsigned mode = i % GFX_BLEND_MODES;

        pixel(d); pixel(s);
        keep[3] = d[3];
        gfx_blend16_atop(d, s, 1, mode, (next() >> 16), NULL);
        if (d[3] != keep[3]) bad++;
    }
    snprintf(what, sizeof(what), "a clip changed the destination's alpha %u times", bad);
    check(bad == 0, what);

    for (i = 0, bad = 0; i < 4000; i++) {
        unsigned mode = i % GFX_BLEND_MODES;
        uint16_t e[4], full = 65535;
        uint32_t op = (i & 1) ? 65535u : (next() >> 16);

        pixel(d); pixel(s);
        memcpy(e, d, 8);
        gfx_blend16(d, s, 1, mode, op, NULL);
        gfx_blend16(e, s, 1, mode, op, &full);
        if (memcmp(d, e, 8) != 0) bad++;
    }
    snprintf(what, sizeof(what), "a cover of 65535 differs from no cover in %u pixels", bad);
    check(bad == 0, what);

    d[0] = d[1] = d[2] = 32768; d[3] = 65535;
    s[0] = s[1] = s[2] = 32768; s[3] = 65535;
    gfx_blend16(d, s, 1, GFX_BLEND_MULTIPLY, 65535, NULL);
    snprintf(what, sizeof(what), "50%% grey multiplied by itself is %u, not 16384", d[0]);
    check(d[0] == 16384 && d[1] == 16384 && d[2] == 16384 && d[3] == 65535, what);

    d[0] = 1000; d[1] = 20000; d[2] = 65535; d[3] = 65535;
    s[0] = s[1] = s[2] = s[3] = 65535;
    gfx_blend16(d, s, 1, GFX_BLEND_SCREEN, 65535, NULL);
    check(d[0] == 65535 && d[1] == 65535 && d[2] == 65535, "white screened is not white");

    d[0] = 1000; d[1] = 20000; d[2] = 40000; d[3] = 65535;
    memcpy(s, d, 8);
    gfx_blend16(d, s, 1, GFX_BLEND_DIFFERENCE, 65535, NULL);
    check(d[0] == 0 && d[1] == 0 && d[2] == 0 && d[3] == 65535,
          "a pixel's difference with itself is not black");
}

/* ---- 5 ------------------------------------------------------------------ */

static void lerp(void)
{
    static uint16_t was[4 * N], d[4 * N], a[4 * N], b[4 * N];
    static uint16_t cover[N];
    unsigned i, bad = 0, zero_bad = 0, full_bad = 0;
    char what[160];

    for (i = 0; i < N; i++) {
        pixel(was + 4 * i); pixel(d + 4 * i);
        cover[i] = (uint16_t)(next() >> 16);
    }
    memcpy(a, d, sizeof(d)); memcpy(b, d, sizeof(d));
    gfx_lerp16(a, was, N, 40000, cover);
    gfx_lerp16_scalar(b, was, N, 40000, cover);
    for (i = 0; i < 4 * N; i++) bad += a[i] != b[i];

    memcpy(a, d, sizeof(d));
    gfx_lerp16(a, was, N, 0, NULL);
    for (i = 0; i < 4 * N; i++) zero_bad += a[i] != was[i];
    memcpy(a, d, sizeof(d));
    gfx_lerp16(a, was, N, 65535, NULL);
    for (i = 0; i < 4 * N; i++) full_bad += a[i] != d[i];

    snprintf(what, sizeof(what), "lerp: %u channels differ four lanes from one at a time", bad);
    check(bad == 0, what);
    snprintf(what, sizeof(what), "lerp at 0: %u channels are not `was`", zero_bad);
    check(zero_bad == 0, what);
    snprintf(what, sizeof(what), "lerp at full: %u channels are not the destination", full_bad);
    check(full_bad == 0, what);
}

/* ---- 6, 7, 8 ------------------------------------------------------------ */

static void depths(void)
{
    uint16_t w16[256];
    uint8_t b8[256], one;
    unsigned x, bad = 0;
    char what[160];

    for (x = 0; x < 256; x++) b8[x] = (uint8_t)x;
    gfx_widen8(w16, b8, 256);
    for (x = 0; x < 256; x++) bad += w16[x] != x * 257u;
    gfx_narrow16(b8, w16, 256);
    for (x = 0; x < 256; x++) bad += b8[x] != x;
    snprintf(what, sizeof(what), "%u of 256 bytes do not widen and narrow back", bad);
    check(bad == 0, what);

    for (x = 0, bad = 0; x < 65536; x++) {
        uint16_t v = (uint16_t)x;

        gfx_narrow16(&one, &v, 1);
        if (one != (uint8_t)floor(x / 257.0 + 0.5)) bad++;
    }
    snprintf(what, sizeof(what), "%u of 65536 values do not narrow to round(x / 257)", bad);
    check(bad == 0, what);
}

static void argb(void)
{
    uint16_t p[4];
    uint32_t got;
    unsigned i, bad = 0;
    char what[160];

    for (i = 0; i < 100000; i++) {
        uint32_t want;
        unsigned c;

        pixel(p);
        gfx_rows16_to_argb(&got, p, 1);
        want = (uint32_t)floor(p[3] / 257.0 + 0.5) << 24;
        if (p[3] != 0) {
            for (c = 0; c < 3; c++) {
                want |= (uint32_t)floor((double)p[c] * 255.0 / p[3] + 0.5) << (8 * (2 - c));
            }
        }
        if (got != want) bad++;
    }
    snprintf(what, sizeof(what), "%u of 100000 pixels differ from straight colour in doubles", bad);
    check(bad == 0, what);
}

static void names(void)
{
    unsigned m;
    int bad = 0;

    for (m = 0; m < GFX_BLEND_MODES; m++) bad += gfx_blendmode_find(gfx_blendmode_name(m)) != (int)m;
    check(bad == 0, "a mode's name does not find it again");
    check(gfx_blendmode_find("dissolve") == -1 && gfx_blendmode_find(NULL) == -1,
          "a name that is not a mode found one");
}

/* ---- 9 ------------------------------------------------------------------ */

static double now(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void timed(void)
{
    size_t n = 1400u * 900u, i;
    uint16_t *s = malloc(n * 8), *d = malloc(n * 8);
    unsigned mode, way, k;

    for (i = 0; i < n; i++) { pixel(s + 4 * i); pixel(d + 4 * i); }

    for (mode = 0; mode < 2; mode++) {
        unsigned m = mode == 0 ? GFX_BLEND_NORMAL : GFX_BLEND_SOFT_LIGHT;
        double best[2] = { 1e9, 1e9 };

        for (way = 0; way < 2; way++) {
            for (k = 0; k < 3; k++) {
                double t = now();

                if (way == 0) gfx_blend16(d, s, n, m, 50000, NULL);
                else gfx_blend16_scalar(d, s, n, m, 50000, NULL, 0);
                t = now() - t;
                if (t < best[way]) best[way] = t;
            }
        }
        printf("  %s, 1400x900: %.2f ms four lanes, %.2f a channel at a time\n",
               gfx_blendmode_name(m), best[0] * 1e3, best[1] * 1e3);
    }

    free(s); free(d);
}

int main(int argc, char **argv)
{
    swap_control = argc > 1 && strcmp(argv[1], "swap") == 0;

    modes(0);
    modes(1);
    known();
    lerp();
    depths();
    argb();
    names();
    if (!swap_control) timed();

    printf("blendmode: %u checks, %u failed%s\n", checks, failures,
           swap_control ? " (the swap control: it must fail)" : "");
    return failures != 0;
}

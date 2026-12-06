/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The grade (`user/kits/gfx/grade.c`, `docs/photoedit.md` P0) held to its
 * order of steps written here in doubles.
 *
 *   1. A grade that changes nothing is known to, and leaves every pixel to
 *      the bit, at both widths.
 *   2. Random grades - exposure, white balance, lift, gamma and gain,
 *      contrast, curves and saturation - over random premultiplied pixels,
 *      against the same order in doubles with `pow` and a monotone cubic
 *      written again here, within an eighth of an 8-bit level. Run as
 *      `test_grade order`, the doubles apply contrast before lift, gamma
 *      and gain, and the run must fail (the Makefile's control).
 *   3. Curves: through every point, never falling where the points rise,
 *      flat outside them, and a hostile curve (NaN, x going back, past the
 *      ends) is a curve with fewer points and no NaN.
 *   4. Saturation -1 is grey; grey stays grey at any saturation.
 *   5. The 3D LUT: an identity LUT changes nothing to within a level of
 *      65535; strength 0 changes nothing to the bit; random LUTs against
 *      trilinear interpolation in doubles within a level.
 *   6. The qualifier: inside its ranges full, outside nothing, halfway
 *      through the soft edge half, the hue round the circle, alpha 0 never.
 *   7. The desktop's width and the 16-bit one agree within a level of 255.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "grade.h"

static unsigned failures, checks;
static int order_control;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("  %s\n", what);
    }
}

static uint32_t seed = 3735928559u;

static uint32_t next(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

static double uni(double lo, double hi)
{
    return lo + (hi - lo) * (next() / 4294967296.0);
}

static void pixel(uint16_t *p)
{
    uint32_t a = (next() & 7u) == 0 ? 0u : (next() & 1u) ? 65535u : 1000u + (next() >> 16) % 64536u;
    unsigned c;

    for (c = 0; c < 3; c++) p[c] = a == 0 ? 0 : (uint16_t)(next() % (a + 1u));
    p[3] = (uint16_t)a;
}

/* ---- the order in doubles ---------------------------------------------- */

static double ref_curve(const float *xy, unsigned n, double x)
{
    double px[16], py[16], d[16], m[16], h, t;
    unsigned k, count = 0;

    for (k = 0; k < n && k < 16; k++) {
        double cx = xy[2 * k], cy = xy[2 * k + 1];

        if (!(cx >= 0 && cx <= 1) || !(cy >= -1 && cy <= 2)) continue;
        if (count > 0 && !(cx > px[count - 1])) continue;
        px[count] = cx; py[count] = cy; count++;
    }
    if (count == 0) return x;
    if (count == 1 || x <= px[0]) return py[0];
    if (x >= px[count - 1]) return py[count - 1];
    for (k = 0; k + 1 < count; k++) d[k] = (py[k + 1] - py[k]) / (px[k + 1] - px[k]);
    m[0] = d[0]; m[count - 1] = d[count - 2];
    for (k = 1; k + 1 < count; k++) m[k] = d[k - 1] * d[k] <= 0 ? 0 : (d[k - 1] + d[k]) / 2;
    for (k = 0; k + 1 < count; k++) {
        if (d[k] == 0) { m[k] = m[k + 1] = 0; continue; }
        {
            double a = m[k] / d[k], b = m[k + 1] / d[k];

            if (a * a + b * b > 9) {
                double tau = 3 / sqrt(a * a + b * b);

                m[k] = tau * a * d[k]; m[k + 1] = tau * b * d[k];
            }
        }
    }
    for (k = 0; k + 2 < count && x >= px[k + 1]; k++) {}
    h = px[k + 1] - px[k];
    t = (x - px[k]) / h;
    return (2 * t * t * t - 3 * t * t + 1) * py[k] + (t * t * t - 2 * t * t + t) * h * m[k]
         + (-2 * t * t * t + 3 * t * t) * py[k + 1] + (t * t * t - t * t) * h * m[k + 1];
}

static double c01(double v) { return v < 0 ? 0 : v > 1 ? 1 : v; }

static void ref_grade(const struct gfx_grade *g, double *v)
{
    double x[3], wb[3] = { pow(2, 0.35 * g->temperature), pow(2, -0.35 * g->tint), pow(2, -0.35 * g->temperature) };
    double s = 1 + g->saturation;
    unsigned c;

    for (c = 0; c < 3; c++) {
        double y = v[c] * pow(2, g->exposure) * wb[c];

        if (order_control) y = (y - 0.5) * (1 + g->contrast) + 0.5;
        y = y * g->gain[c] + g->lift[c] * (1 - y);
        if (y < 0) y = 0;
        y = pow(y, 1.0 / g->gamma[c]);
        if (!order_control) y = (y - 0.5) * (1 + g->contrast) + 0.5;
        y = c01(y);
        if (g->curve_points[0] >= 2) y = c01(ref_curve(g->curve[0], g->curve_points[0], y));
        if (g->curve_points[1 + c] >= 2) y = c01(ref_curve(g->curve[1 + c], g->curve_points[1 + c], y));
        x[c] = y;
    }
    for (c = 0; c < 3; c++) {
        double L = 0.2126 * x[0] + 0.7152 * x[1] + 0.0722 * x[2];

        v[c] = c01(s * x[c] + (1 - s) * L);
    }
}

static void random_curve(float *xy, unsigned *n)
{
    unsigned k, count = 2 + next() % 5;
    double x = 0;

    for (k = 0; k < count; k++) {
        x += uni(0.05, 1.0 / count);
        xy[2 * k] = (float)(k == 0 ? 0.0 : k == count - 1 ? 1.0 : x);
        xy[2 * k + 1] = (float)uni(0, 1);
    }
    *n = count;
}

static void random_grade(struct gfx_grade *g)
{
    unsigned c;

    gfx_grade_identity(g);
    g->exposure = (float)uni(-1.5, 1.5);
    g->temperature = (float)uni(-1, 1);
    g->tint = (float)uni(-1, 1);
    for (c = 0; c < 3; c++) {
        g->lift[c] = (float)uni(-0.2, 0.2);
        g->gamma[c] = (float)uni(0.6, 1.8);
        g->gain[c] = (float)uni(0.6, 1.4);
    }
    g->contrast = (float)uni(-0.8, 0.8);
    g->saturation = (float)uni(-1, 1);
    for (c = 0; c < GFX_CURVES; c++) if (next() & 1u) random_curve(g->curve[c], &g->curve_points[c]);
}

/* ---- 1 and 2 ------------------------------------------------------------ */

static void grades(void)
{
    static struct gfx_grade_tables t;
    struct gfx_grade g;
    uint16_t px[4 * 2000], keep[4 * 2000];
    uint32_t argb[500], argb_keep[500];
    unsigned round, i, c, bad = 0, worst = 0;
    char what[160];

    gfx_grade_identity(&g);
    gfx_grade_prepare(&g, &t);
    check(t.plain, "a grade that changes nothing does not know it");
    for (i = 0; i < 2000; i++) pixel(px + 4 * i);
    for (i = 0; i < 500; i++) argb[i] = next();
    memcpy(keep, px, sizeof(px)); memcpy(argb_keep, argb, sizeof(argb));
    gfx_grade16(px, 2000, &t);
    gfx_grade_argb(argb, 500, &t);
    check(memcmp(px, keep, sizeof(px)) == 0 && memcmp(argb, argb_keep, sizeof(argb)) == 0,
          "a grade that changes nothing changed pixels");

    for (round = 0; round < 60; round++) {
        random_grade(&g);
        gfx_grade_prepare(&g, &t);
        check(!t.plain || round > 1000, "a grade that changes things thinks it is plain");
        for (i = 0; i < 2000; i++) pixel(px + 4 * i);
        memcpy(keep, px, sizeof(px));
        gfx_grade16(px, 2000, &t);

        for (i = 0; i < 2000; i++) {
            double v[3], a = keep[4 * i + 3];

            if (a == 0) {
                bad += memcmp(px + 4 * i, keep + 4 * i, 8) != 0;
                continue;
            }
            for (c = 0; c < 3; c++) v[c] = c01(keep[4 * i + c] / a);
            ref_grade(&g, v);
            for (c = 0; c < 3; c++) {
                double want = floor(v[c] * a + 0.5);
                unsigned e = (unsigned)fabs(want - px[4 * i + c]);

                if (e > worst) worst = e;
                if (e > 32) bad++;
            }
            bad += px[4 * i + 3] != keep[4 * i + 3];
        }
    }
    snprintf(what, sizeof(what), "random grades: %u channels more than an eighth of a level of 255 from "
             "the order in doubles (worst %u of 65535)", bad, worst);
    check(bad == 0, what);
    printf("  random grades: the worst channel is %u of 65535 from the doubles\n", worst);
}

/* ---- 3 ------------------------------------------------------------------ */

static void curves(void)
{
    float xy[2 * GFX_CURVE_POINTS];
    unsigned n, round, k, bad_through = 0, bad_mono = 0, bad_flat = 0;
    char what[160];

    for (round = 0; round < 200; round++) {
        double prev = -1;
        int rising = 1;

        random_curve(xy, &n);
        xy[0] = 0.1f; xy[2 * (n - 1)] = 0.9f;
        for (k = 1; k < n; k++) if (xy[2 * k + 1] < xy[2 * k - 1]) rising = 0;
        for (k = 0; k < n; k++) bad_through += fabsf(gfx_curve_eval(xy, n, xy[2 * k]) - xy[2 * k + 1]) > 1e-5f;
        if (rising) {
            for (k = 0; k <= 1000; k++) {
                double y = gfx_curve_eval(xy, n, k / 1000.0f);

                if (y < prev - 1e-6) bad_mono++;
                prev = y;
            }
        }
        bad_flat += gfx_curve_eval(xy, n, 0.05f) != xy[1] || gfx_curve_eval(xy, n, 0.95f) != xy[2 * n - 1];
    }
    snprintf(what, sizeof(what), "curves: %u miss a point, %u fall where the points rise, %u are not flat outside",
             bad_through, bad_mono, bad_flat);
    check(bad_through == 0 && bad_mono == 0 && bad_flat == 0, what);

    {
        float hostile[] = { 0.0f, 0.0f, NAN, 0.5f, 0.5f, 0.8f, 0.4f, 0.1f, 2.0f, 0.3f, 1.0f, 1.0f };
        float clean[] = { 0.0f, 0.0f, 0.5f, 0.8f, 1.0f, 1.0f };
        int same = 1;

        for (k = 0; k <= 100; k++) {
            float a = gfx_curve_eval(hostile, 6, k / 100.0f), b = gfx_curve_eval(clean, 3, k / 100.0f);

            if (!(a == b)) same = 0;
        }
        check(same, "a hostile curve is not the curve of its good points");
    }
}

/* ---- 4 ------------------------------------------------------------------ */

static void saturation(void)
{
    static struct gfx_grade_tables t;
    struct gfx_grade g;
    uint16_t px[4 * 1000];
    unsigned i, bad = 0;

    gfx_grade_identity(&g);
    g.saturation = -1.0f;
    gfx_grade_prepare(&g, &t);
    for (i = 0; i < 1000; i++) { pixel(px + 4 * i); px[4 * i + 3] = 65535; }
    gfx_grade16(px, 1000, &t);
    for (i = 0; i < 1000; i++) bad += abs(px[4 * i] - px[4 * i + 1]) > 1 || abs(px[4 * i + 1] - px[4 * i + 2]) > 1;
    check(bad == 0, "saturation -1 is not grey");

    g.saturation = 0.9f;
    gfx_grade_prepare(&g, &t);
    for (i = 0; i < 1000; i++) {
        uint16_t v = (uint16_t)(next() >> 16);

        px[4 * i] = px[4 * i + 1] = px[4 * i + 2] = v; px[4 * i + 3] = 65535;
    }
    gfx_grade16(px, 1000, &t);
    for (i = 0, bad = 0; i < 1000; i++) bad += abs(px[4 * i] - px[4 * i + 1]) > 1 || abs(px[4 * i + 1] - px[4 * i + 2]) > 1;
    check(bad == 0, "grey did not stay grey at saturation 0.9");
}

/* ---- 5 ------------------------------------------------------------------ */

static void luts(void)
{
    unsigned size, i, c, r, g, b, bad = 0, worst = 0;
    uint16_t px[4 * 3000], keep[4 * 3000];
    char what[160];

    for (size = 2; size <= 33; size += 31) {
        float *lut = malloc((size_t)size * size * size * 3 * sizeof(float));

        for (b = 0; b < size; b++) for (g = 0; g < size; g++) for (r = 0; r < size; r++) {
            float *e = lut + (((size_t)b * size + g) * size + r) * 3;

            e[0] = (float)r / (size - 1); e[1] = (float)g / (size - 1); e[2] = (float)b / (size - 1);
        }
        for (i = 0; i < 3000; i++) pixel(px + 4 * i);
        memcpy(keep, px, sizeof(px));
        gfx_lut3d16(px, 3000, size, lut, 1.0f);
        for (i = 0; i < 4 * 3000; i++) bad += abs((int)px[i] - (int)keep[i]) > 1;
        snprintf(what, sizeof(what), "an identity LUT of %u changed %u channels by more than one", size, bad);
        check(bad == 0, what);

        memcpy(px, keep, sizeof(px));
        gfx_lut3d16(px, 3000, size, lut, 0.0f);
        check(memcmp(px, keep, sizeof(px)) == 0, "a LUT at strength 0 changed pixels");

        /* Random LUT, against trilinear in doubles. */
        for (i = 0; i < size * size * size * 3; i++) lut[i] = (float)uni(0, 1);
        memcpy(px, keep, sizeof(px));
        gfx_lut3d16(px, 3000, size, lut, 0.7f);
        for (i = 0, bad = 0; i < 3000; i++) {
            double a = keep[4 * i + 3], pos[3], f[3];
            unsigned at[3];

            if (a == 0) continue;
            for (c = 0; c < 3; c++) {
                pos[c] = c01(keep[4 * i + c] / a) * (size - 1);
                at[c] = (unsigned)pos[c];
                if (at[c] >= size - 1) at[c] = size - 2;
                f[c] = pos[c] - at[c];
            }
            for (c = 0; c < 3; c++) {
                double s = 0, want, v = pos[c] / (size - 1);
                unsigned corner, e;

                for (corner = 0; corner < 8; corner++) {
                    unsigned dr = corner & 1, dg = (corner >> 1) & 1, db = corner >> 2;
                    double wgt = (dr ? f[0] : 1 - f[0]) * (dg ? f[1] : 1 - f[1]) * (db ? f[2] : 1 - f[2]);

                    s += wgt * lut[(((size_t)(at[2] + db) * size + at[1] + dg) * size + at[0] + dr) * 3 + c];
                }
                want = floor((v + (c01(s) - v) * 0.7) * a + 0.5);
                e = (unsigned)fabs(want - px[4 * i + c]);
                if (e > worst) worst = e;
                if (e > 1) bad++;
            }
        }
        snprintf(what, sizeof(what), "a random LUT of %u: %u channels more than one from trilinear "
                 "in doubles (worst %u)", size, bad, worst);
        check(bad == 0, what);
        free(lut);
    }
}

/* ---- 6 ------------------------------------------------------------------ */

static void qualifier(void)
{
    struct gfx_qualifier q = { 0.0f, 0.1f, 0.1f, 0.3f, 1.0f, 0.0f, 0.2f, 0.8f, 0.0f };
    uint16_t px[4 * 6] = {
        65535, 0, 0, 65535,             /* red: inside */
        0, 65535, 0, 65535,             /* green: outside */
        65535, 0, 6553, 65535,          /* hue -0.0167, round the circle: inside */
        65535, 0, 32768, 0,             /* alpha 0 */
        65535, 0, 0, 32768,             /* half-transparent red, as red */
        0, 0, 0, 0,
    };
    uint16_t mask[6];

    /* A hue 0.1 off red: past `width / 2` (0.05) by 0.05, half the soft edge. */
    {
        double hh = 0.1 * 6;        /* in sixths: red to yellow, green rising */
        uint16_t gg = (uint16_t)floor(hh * 65535 + 0.5);

        px[20] = 65535; px[21] = gg; px[22] = 0; px[23] = 65535;
    }
    gfx_qualify16(px, 6, &q, mask);
    check(mask[0] == 65535, "red is not inside a qualifier of red");
    check(mask[1] == 0, "green is inside a qualifier of red");
    check(mask[2] == 65535, "a hue just under 1 is not inside a qualifier of red, round the circle");
    check(mask[3] == 0, "a transparent pixel was qualified");
    check(mask[4] == 65535, "half-transparent red is not red");
    check(abs((int)mask[5] - 32768) < 40, "halfway through the soft edge is not half");
}

/* ---- 7 ------------------------------------------------------------------ */

static void widths(void)
{
    static struct gfx_grade_tables t;
    struct gfx_grade g;
    uint32_t argb[3000];
    uint16_t px[4 * 3000];
    unsigned i, c, bad = 0;

    random_grade(&g);
    gfx_grade_prepare(&g, &t);
    for (i = 0; i < 3000; i++) {
        argb[i] = next() | 0xFF000000u;
        for (c = 0; c < 3; c++) px[4 * i + c] = (uint16_t)(((argb[i] >> (16 - 8 * c)) & 255) * 257);
        px[4 * i + 3] = 65535;
    }
    gfx_grade_argb(argb, 3000, &t);
    gfx_grade16(px, 3000, &t);
    for (i = 0; i < 3000; i++) {
        for (c = 0; c < 3; c++) bad += abs((int)((argb[i] >> (16 - 8 * c)) & 255) - (int)floor(px[4 * i + c] / 257.0 + 0.5)) > 1;
        bad += (argb[i] >> 24) != 255;
    }
    check(bad == 0, "the desktop's width and the 16-bit one disagree by more than a level");
}

int main(int argc, char **argv)
{
    order_control = argc > 1 && strcmp(argv[1], "order") == 0;

    grades();
    curves();
    saturation();
    luts();
    qualifier();
    widths();

    printf("grade: %u checks, %u failed%s\n", checks, failures,
           order_control ? " (the order control: it must fail)" : "");
    return failures != 0;
}

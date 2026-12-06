/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A grade. `grade.h` says what each step is and in which order.
 *
 * **A channel at a time, for now.** Most of a pixel's cost is three table
 * lookups, and a lookup is a gather, which neither NEON nor SSE2 has; the
 * matrix after is nine multiplies. Whether lanes pay for the rest is
 * measured at P4 and P6 on the M700, with this loop as the reference they
 * would be held to.
 */

#include <stddef.h>
#include <stdint.h>

#include <math.h>

#include "grade.h"

static const float LUMA[3] = { 0.2126f, 0.7152f, 0.0722f };

void gfx_grade_identity(struct gfx_grade *g)
{
    unsigned c, k;

    g->exposure = 0.0f;
    g->temperature = g->tint = 0.0f;
    for (c = 0; c < 3; c++) {
        g->lift[c] = 0.0f;
        g->gamma[c] = 1.0f;
        g->gain[c] = 1.0f;
    }
    g->contrast = 0.0f;
    g->saturation = 0.0f;
    for (c = 0; c < GFX_CURVES; c++) {
        g->curve_points[c] = 0;
        for (k = 0; k < 2 * GFX_CURVE_POINTS; k++) g->curve[c][k] = 0.0f;
    }
}

/* ---- curves ----------------------------------------------------------- */

/*
 * Fritsch and Carlson (1980): secants, tangents as their mean where the
 * curve keeps its direction and 0 where it turns, then each interval's two
 * tangents shrunk together until `a^2 + b^2 <= 9`, which is what keeps a
 * cubic Hermite piece monotone. Points whose x does not rise past the one
 * before are skipped, so a hostile curve is a curve with fewer points.
 */
float gfx_curve_eval(const float *xy, unsigned n, float x)
{
    float px[GFX_CURVE_POINTS], py[GFX_CURVE_POINTS], d[GFX_CURVE_POINTS], m[GFX_CURVE_POINTS];
    unsigned k, count = 0;
    float h, t, t2, t3;

    if (n > GFX_CURVE_POINTS) n = GFX_CURVE_POINTS;
    for (k = 0; k < n; k++) {
        float cx = xy[2 * k], cy = xy[2 * k + 1];

        if (!(cx >= 0.0f && cx <= 1.0f) || !(cy >= -1.0f && cy <= 2.0f)) continue;
        if (count > 0 && !(cx > px[count - 1])) continue;
        px[count] = cx;
        py[count] = cy;
        count++;
    }
    if (count == 0) return x;
    if (count == 1 || x <= px[0]) return py[0];
    if (x >= px[count - 1]) return py[count - 1];

    for (k = 0; k + 1 < count; k++) d[k] = (py[k + 1] - py[k]) / (px[k + 1] - px[k]);
    m[0] = d[0];
    m[count - 1] = d[count - 2];
    for (k = 1; k + 1 < count; k++) m[k] = d[k - 1] * d[k] <= 0.0f ? 0.0f : (d[k - 1] + d[k]) * 0.5f;
    for (k = 0; k + 1 < count; k++) {
        if (d[k] == 0.0f) {
            m[k] = m[k + 1] = 0.0f;
        } else {
            float a = m[k] / d[k], b = m[k + 1] / d[k], s = a * a + b * b;

            if (s > 9.0f) {
                float tau = 3.0f / sqrtf(s);

                m[k] = tau * a * d[k];
                m[k + 1] = tau * b * d[k];
            }
        }
    }

    for (k = 0; k + 2 < count && x >= px[k + 1]; k++) {}
    h = px[k + 1] - px[k];
    t = (x - px[k]) / h;
    t2 = t * t;
    t3 = t2 * t;
    return (2.0f * t3 - 3.0f * t2 + 1.0f) * py[k] + (t3 - 2.0f * t2 + t) * h * m[k]
         + (-2.0f * t3 + 3.0f * t2) * py[k + 1] + (t3 - t2) * h * m[k + 1];
}

/* ---- prepare ---------------------------------------------------------- */

static float clamp01(float v)
{
    return v < 0.0f ? 0.0f : v > 1.0f ? 1.0f : v;
}

static float finite_or(float v, float fallback, float lo, float hi)
{
    if (!(v >= lo && v <= hi)) return fallback;
    return v;
}

void gfx_grade_prepare(const struct gfx_grade *g, struct gfx_grade_tables *t)
{
    float exposure = finite_or(g->exposure, 0.0f, -5.0f, 5.0f);
    float temperature = finite_or(g->temperature, 0.0f, -1.0f, 1.0f);
    float tint = finite_or(g->tint, 0.0f, -1.0f, 1.0f);
    float contrast = finite_or(g->contrast, 0.0f, -1.0f, 1.0f);
    float s = 1.0f + finite_or(g->saturation, 0.0f, -1.0f, 1.0f);
    double balance[3];
    unsigned c, i, k;
    int plain = exposure == 0.0f && temperature == 0.0f && tint == 0.0f && contrast == 0.0f && s == 1.0f;

    balance[0] = pow(2.0, 0.35 * temperature);
    balance[1] = pow(2.0, -0.35 * tint);
    balance[2] = pow(2.0, -0.35 * temperature);

    for (c = 0; c < 3; c++) {
        float lift = finite_or(g->lift[c], 0.0f, -1.0f, 1.0f);
        float gamma = finite_or(g->gamma[c], 1.0f, 0.1f, 10.0f);
        float gain = finite_or(g->gain[c], 1.0f, 0.0f, 4.0f);
        unsigned master = g->curve_points[GFX_CURVE_MASTER], own = g->curve_points[GFX_CURVE_R + c];

        if (lift != 0.0f || gamma != 1.0f || gain != 1.0f || master >= 2 || own >= 2) plain = 0;

        for (i = 0; i <= GFX_GRADE_TABLE; i++) {
            double v = (double)i / GFX_GRADE_TABLE;
            float x;

            v = v * pow(2.0, exposure) * balance[c];
            v = v * gain + lift * (1.0 - v);
            if (v < 0.0) v = 0.0;
            if (gamma != 1.0f) v = pow(v, 1.0 / gamma);
            v = (v - 0.5) * (1.0 + contrast) + 0.5;
            x = clamp01((float)v);
            if (master >= 2) x = clamp01(gfx_curve_eval(g->curve[GFX_CURVE_MASTER], master, x));
            if (own >= 2) x = clamp01(gfx_curve_eval(g->curve[GFX_CURVE_R + c], own, x));
            t->table[c][i] = x;
        }
    }

    for (c = 0; c < 3; c++) {
        for (k = 0; k < 3; k++) t->matrix[c][k] = (1.0f - s) * LUMA[k] + (c == k ? s : 0.0f);
    }
    t->plain = plain;
}

/* ---- pixels ----------------------------------------------------------- */

static inline float look(const float *table, float v)
{
    float pos = v * (float)GFX_GRADE_TABLE, f;
    unsigned i;

    if (!(pos > 0.0f)) return table[0];
    i = (unsigned)pos;
    if (i >= GFX_GRADE_TABLE) i = GFX_GRADE_TABLE - 1u;
    f = pos - (float)i;
    return table[i] + (table[i + 1] - table[i]) * f;
}

/* One straight pixel, 0 to 1, through the tables and the matrix. */
static inline void grade_one(const struct gfx_grade_tables *t, float *v)
{
    float x[3];
    unsigned c;

    for (c = 0; c < 3; c++) x[c] = look(t->table[c], v[c]);
    for (c = 0; c < 3; c++) {
        v[c] = clamp01(t->matrix[c][0] * x[0] + t->matrix[c][1] * x[1] + t->matrix[c][2] * x[2]);
    }
}

void gfx_grade16(uint16_t *px, size_t n, const struct gfx_grade_tables *t)
{
    size_t i;
    unsigned c;

    if (t->plain) return;

    for (i = 0; i < n; i++) {
        uint16_t *p = px + 4 * i;
        float a = (float)p[3], v[3];

        if (p[3] == 0) continue;
        for (c = 0; c < 3; c++) v[c] = clamp01((float)p[c] / a);
        grade_one(t, v);
        for (c = 0; c < 3; c++) {
            float o = v[c] * a + 0.5f;

            p[c] = (uint16_t)(o >= a ? a : o);
        }
    }
}

void gfx_grade_argb(uint32_t *px, size_t n, const struct gfx_grade_tables *t)
{
    size_t i;
    unsigned c;

    if (t->plain) return;

    for (i = 0; i < n; i++) {
        uint32_t p = px[i], o = p & 0xFF000000u;
        float v[3];

        for (c = 0; c < 3; c++) v[c] = (float)((p >> (16 - 8 * c)) & 0xFFu) * (1.0f / 255.0f);
        grade_one(t, v);
        for (c = 0; c < 3; c++) o |= (uint32_t)(v[c] * 255.0f + 0.5f) << (16 - 8 * c);
        px[i] = o;
    }
}

/* ---- the 3D LUT ------------------------------------------------------- */

void gfx_lut3d16(uint16_t *px, size_t n, unsigned size, const float *lut, float strength)
{
    float k = clamp01(strength), side = (float)(size - 1);
    size_t i;
    unsigned c;

    if (size < 2 || size > 65 || lut == NULL || !(k > 0.0f)) return;

    for (i = 0; i < n; i++) {
        uint16_t *p = px + 4 * i;
        float a = (float)p[3], v[3], f[3], out[3];
        unsigned at[3], step[3];

        if (p[3] == 0) continue;
        for (c = 0; c < 3; c++) {
            float pos = clamp01((float)p[c] / a) * side;

            v[c] = pos / side;
            at[c] = (unsigned)pos;
            if (at[c] >= size - 1) at[c] = size - 2;
            f[c] = pos - (float)at[c];
        }
        step[0] = 3;
        step[1] = 3 * size;
        step[2] = 3 * size * size;

        for (c = 0; c < 3; c++) {
            const float *b = lut + at[0] * step[0] + at[1] * step[1] + at[2] * step[2] + c;
            float c00 = b[0] + (b[step[0]] - b[0]) * f[0];
            float c10 = b[step[1]] + (b[step[1] + step[0]] - b[step[1]]) * f[0];
            float c01 = b[step[2]] + (b[step[2] + step[0]] - b[step[2]]) * f[0];
            float c11 = b[step[2] + step[1]] + (b[step[2] + step[1] + step[0]] - b[step[2] + step[1]]) * f[0];
            float c0 = c00 + (c10 - c00) * f[1], c1 = c01 + (c11 - c01) * f[1];

            out[c] = clamp01(c0 + (c1 - c0) * f[2]);
        }
        for (c = 0; c < 3; c++) {
            float o = (v[c] + (out[c] - v[c]) * k) * a + 0.5f;

            p[c] = (uint16_t)(o >= a ? a : o);
        }
    }
}

/* ---- the HSL qualifier ------------------------------------------------ */

static float within(float v, float lo, float hi, float soft)
{
    if (v >= lo && v <= hi) return 1.0f;
    if (!(soft > 0.0f)) return 0.0f;
    return clamp01(1.0f - (v < lo ? lo - v : v - hi) / soft);
}

void gfx_qualify16(const uint16_t *px, size_t n, const struct gfx_qualifier *q, uint16_t *mask)
{
    size_t i;

    for (i = 0; i < n; i++) {
        const uint16_t *p = px + 4 * i;
        float a = (float)p[3], r, g, b, hi, lo, l, s = 0.0f, h = 0.0f, d, w;

        if (p[3] == 0) {
            mask[i] = 0;
            continue;
        }
        r = clamp01((float)p[0] / a);
        g = clamp01((float)p[1] / a);
        b = clamp01((float)p[2] / a);
        hi = r > g ? (r > b ? r : b) : (g > b ? g : b);
        lo = r < g ? (r < b ? r : b) : (g < b ? g : b);
        l = (hi + lo) * 0.5f;
        if (hi > lo) {
            float c = hi - lo;

            s = c / (1.0f - fabsf(2.0f * l - 1.0f));
            if (hi == r) h = (g - b) / c;
            else if (hi == g) h = (b - r) / c + 2.0f;
            else h = (r - g) / c + 4.0f;
            h /= 6.0f;
            if (h < 0.0f) h += 1.0f;
        }

        d = fabsf(h - q->hue_centre);
        d = d - floorf(d);
        if (d > 0.5f) d = 1.0f - d;
        w = within(d, 0.0f, q->hue_width * 0.5f, q->hue_soft);
        w *= within(clamp01(s), q->sat_lo, q->sat_hi, q->sat_soft);
        w *= within(l, q->lum_lo, q->lum_hi, q->lum_soft);
        mask[i] = (uint16_t)(w * 65535.0f + 0.5f);
    }
}

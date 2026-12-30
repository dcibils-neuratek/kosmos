/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Gradients (`gradient.h`). The stops are spread over a ramp of colours once,
 * and each pixel finds its place on the ramp.
 */

#include "gradient.h"

#include <math.h>

/* Between two colours, each channel straight, `t` from 0 to 1. */
static uint32_t between(uint32_t from, uint32_t to, float t)
{
    uint32_t out = 0;

    for (int shift = 0; shift < 32; shift += 8) {
        float a = (float)((from >> shift) & 0xffu);
        float b = (float)((to >> shift) & 0xffu);

        out |= (uint32_t)(a + (b - a) * t + 0.5f) << shift;
    }

    return out;
}

static void fill_ramp(struct gfx_gradient *g, const struct gfx_stop *stops,
                      size_t n)
{
    size_t next = 0;

    for (int i = 0; i < GFX_RAMP; i++) {
        float t = (float)i * (1.0f / (float)(GFX_RAMP - 1));

        while (next < n && stops[next].at <= t) next++;

        if (next == 0) {
            g->ramp[i] = stops[0].argb;
        } else if (next == n) {
            g->ramp[i] = stops[n - 1].argb;
        } else {
            const struct gfx_stop *s = &stops[next - 1];

            g->ramp[i] = between(s[0].argb, s[1].argb,
                                 (t - s[0].at) / (s[1].at - s[0].at));
        }
    }
}

/* The last stop's colour everywhere. */
static void plain(struct gfx_gradient *g, uint32_t argb)
{
    static const struct gfx_matrix nowhere = { 0, 0, 0, 0, 0, 0 };

    g->radial = false;
    g->spread = GFX_SPREAD_PAD;
    g->inverse = nowhere;

    for (int i = 0; i < GFX_RAMP; i++) g->ramp[i] = argb;
}

void gfx_gradient_linear(struct gfx_gradient *g, float x1, float y1, float x2,
                         float y2, const struct gfx_stop *stops, size_t n,
                         enum gfx_spread spread,
                         const struct gfx_matrix *to_pixels)
{
    float dx = x2 - x1, dy = y2 - y1;
    /* Takes the unit line along x to the gradient's line. */
    struct gfx_matrix line = { dx, dy, -dy, dx, x1, y1 };
    struct gfx_matrix whole = gfx_matrix_mul(to_pixels, &line);

    g->radial = false;
    g->spread = spread;

    if (!gfx_matrix_invert(&whole, &g->inverse)) {
        plain(g, stops[n - 1].argb);
        return;
    }

    fill_ramp(g, stops, n);
}

void gfx_gradient_radial(struct gfx_gradient *g, float cx, float cy, float r,
                         float fx, float fy, float fr,
                         const struct gfx_stop *stops, size_t n,
                         enum gfx_spread spread,
                         const struct gfx_matrix *to_pixels)
{
    struct gfx_matrix focus = { r, 0, 0, r, fx, fy };
    struct gfx_matrix whole;
    float away, most;

    if (!(r > 0.0f)) {
        plain(g, stops[n - 1].argb);
        return;
    }

    /* In units of the outer radius, with the focus at the origin. */
    g->fr = fr > 0.0f ? fr / r : 0.0f;
    if (g->fr > 0.999f) g->fr = 0.999f;
    g->dx = (cx - fx) / r;
    g->dy = (cy - fy) / r;
    away = hypotf(g->dx, g->dy);
    most = 0.999f - g->fr;

    if (away > most) {
        float k = away > 0.0f ? most / away : 0.0f;

        g->dx *= k;
        g->dy *= k;
        focus.e = cx - g->dx * r;
        focus.f = cy - g->dy * r;
    }

    g->dr = 1.0f - g->fr;
    g->a = g->dx * g->dx + g->dy * g->dy - g->dr * g->dr;
    g->radial = true;
    g->spread = spread;
    whole = gfx_matrix_mul(to_pixels, &focus);

    if (!gfx_matrix_invert(&whole, &g->inverse) || !(g->a < 0.0f)) {
        plain(g, stops[n - 1].argb);
        return;
    }

    fill_ramp(g, stops, n);
}

/* The ramp's colour at `t`. A `t` that is not a number counts as 0. */
static uint32_t ramp_at(const struct gfx_gradient *g, float t)
{
    if (g->spread == GFX_SPREAD_REPEAT) {
        t -= floorf(t);
    } else if (g->spread == GFX_SPREAD_REFLECT) {
        t = fabsf(t);
        t -= 2.0f * floorf(t * 0.5f);
        if (t > 1.0f) t = 2.0f - t;
    }

    if (!(t > 0.0f)) t = 0.0f;
    if (t > 1.0f) t = 1.0f;

    return g->ramp[(int)(t * (float)(GFX_RAMP - 1) + 0.5f)];
}

void gfx_gradient_row(const struct gfx_gradient *g, long x, long y, int n,
                      uint32_t *argb)
{
    float px, py;

    gfx_matrix_apply(&g->inverse, (float)x + 0.5f, (float)y + 0.5f, &px, &py);

    if (!g->radial) {
        for (int i = 0; i < n; i++) {
            argb[i] = ramp_at(g, px + g->inverse.a * (float)i);
        }

        return;
    }

    /*
     * The circles between the two have centre t (dx, dy) and radius
     * fr + t dr. The pixel's t is the larger root of the quadratic that puts
     * it on one. `a` is below nought because the focus is inside.
     */
    for (int i = 0; i < n; i++) {
        float qx = px + g->inverse.a * (float)i;
        float qy = py + g->inverse.b * (float)i;
        float b = qx * g->dx + qy * g->dy + g->fr * g->dr;
        float c = qx * qx + qy * qy - g->fr * g->fr;
        float under = b * b - g->a * c;

        argb[i] = ramp_at(g, (b - sqrtf(under > 0.0f ? under : 0.0f)) / g->a);
    }
}

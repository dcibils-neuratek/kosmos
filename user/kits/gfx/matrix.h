/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A two-dimensional affine transform: x' = a x + c y + e, y' = b x + d y + f.
 * Outlines, gradients and the SVG Kit share it.
 */

#ifndef KOSMOS_GFX_MATRIX_H
#define KOSMOS_GFX_MATRIX_H

#include <stdbool.h>

struct gfx_matrix {
    float a, b, c, d, e, f;
};

#define GFX_MATRIX_IDENTITY { 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f }

/* The transform that applies `n` first and then `m`. */
static inline struct gfx_matrix gfx_matrix_mul(const struct gfx_matrix *m,
                                               const struct gfx_matrix *n)
{
    struct gfx_matrix r = {
        m->a * n->a + m->c * n->b,        m->b * n->a + m->d * n->b,
        m->a * n->c + m->c * n->d,        m->b * n->c + m->d * n->d,
        m->a * n->e + m->c * n->f + m->e, m->b * n->e + m->d * n->f + m->f,
    };

    return r;
}

static inline void gfx_matrix_apply(const struct gfx_matrix *m, float x,
                                    float y, float *ox, float *oy)
{
    *ox = m->a * x + m->c * y + m->e;
    *oy = m->b * x + m->d * y + m->f;
}

/* The inverse of `m` into `out`. False when `m` has none. */
static inline bool gfx_matrix_invert(const struct gfx_matrix *m,
                                     struct gfx_matrix *out)
{
    double det = (double)m->a * m->d - (double)m->b * m->c;
    double k = det != 0.0 ? 1.0 / det : 0.0;
    struct gfx_matrix r = {
        (float)(m->d * k), (float)(-m->b * k),
        (float)(-m->c * k), (float)(m->a * k),
        (float)(((double)m->c * m->f - (double)m->d * m->e) * k),
        (float)(((double)m->b * m->e - (double)m->a * m->f) * k),
    };

    if (det == 0.0 || k - k != 0.0) return false;

    *out = r;
    return true;
}

/* The box around a box once transformed. Boxes are x0, y0, x1, y1. */
static inline void gfx_matrix_box(const struct gfx_matrix *m,
                                  const float in[4], float out[4])
{
    for (int i = 0; i < 4; i++) {
        float x, y;

        gfx_matrix_apply(m, in[(i & 1) * 2], in[(i & 2) + 1], &x, &y);

        if (i == 0) {
            out[0] = out[2] = x;
            out[1] = out[3] = y;
            continue;
        }

        if (x < out[0]) out[0] = x;
        if (y < out[1]) out[1] = y;
        if (x > out[2]) out[2] = x;
        if (y > out[3]) out[3] = y;
    }
}

#endif

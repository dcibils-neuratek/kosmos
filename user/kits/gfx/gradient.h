/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Linear and radial gradients, as the colours of a row of pixels. A path is
 * painted with one through `struct gfx_ink` (`path.h`).
 */

#ifndef KOSMOS_GFX_GRADIENT_H
#define KOSMOS_GFX_GRADIENT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "matrix.h"

/* The colour at one place along a gradient, 0 to 1. Stops are in order. */
struct gfx_stop {
    float    at;
    uint32_t argb;          /* straight 0xAARRGGBB */
};

/* What is painted before the first stop and after the last. */
enum gfx_spread { GFX_SPREAD_PAD, GFX_SPREAD_REFLECT, GFX_SPREAD_REPEAT };

#define GFX_RAMP 1024

struct gfx_gradient {
    bool              radial;
    enum gfx_spread   spread;
    struct gfx_matrix inverse;      /* from pixels to the gradient */
    float             fr, dx, dy, dr, a;    /* a radial's circles */
    uint32_t          ramp[GFX_RAMP];
};

/*
 * A gradient along the line from (x1, y1) to (x2, y2). `to_pixels` takes the
 * gradient's coordinates to pixels. `n` must be at least 1. A line of no
 * length, or a transform with no inverse, gives the last stop's colour
 * everywhere.
 */
void gfx_gradient_linear(struct gfx_gradient *g, float x1, float y1, float x2,
                         float y2, const struct gfx_stop *stops, size_t n,
                         enum gfx_spread spread,
                         const struct gfx_matrix *to_pixels);

/*
 * A gradient from the circle (fx, fy, fr) to the circle (cx, cy, r). A focus
 * outside the second circle is moved to just inside it. A radius of nought
 * gives the last stop's colour everywhere.
 */
void gfx_gradient_radial(struct gfx_gradient *g, float cx, float cy, float r,
                         float fx, float fy, float fr,
                         const struct gfx_stop *stops, size_t n,
                         enum gfx_spread spread,
                         const struct gfx_matrix *to_pixels);

/* The colours of `n` pixels from (x, y), sampled at their centres. */
void gfx_gradient_row(const struct gfx_gradient *g, long x, long y, int n,
                      uint32_t *argb);

#endif

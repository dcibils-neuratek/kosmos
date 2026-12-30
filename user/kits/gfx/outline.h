/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Outlines: lines, quadratic and cubic curves and elliptical arcs, flattened
 * to points, then filled or stroked into a path (`path.h`) through a
 * transform. Strokes have joins, caps, a miter limit and dashes.
 *
 * Pure C with no surface and no Lua, so `tools/test_path.c` builds it on
 * the Mac.
 */

#ifndef KOSMOS_GFX_OUTLINE_H
#define KOSMOS_GFX_OUTLINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "matrix.h"
#include "path.h"

/* `smooth` marks a point inside a curve, which is always joined round. */
struct gfx_point {
    float x, y;
    bool  smooth;
};

/* One sub-path: `count` points from `first`. */
struct gfx_run {
    size_t first, count;
    bool   closed;
};

struct gfx_outline {
    struct gfx_point *points;
    size_t            count, cap;
    struct gfx_run   *runs;
    size_t            run_count, run_cap;
    size_t            most;         /* points it may hold */
    float             tolerance;    /* how far a flattened curve may stray */
    int               why;          /* the first failure, or GFX_OUTLINE_OK */
    bool              open;         /* a run is being added to */
    float             x, y;         /* the current point */
    float             start_x, start_y;
    float             in_x, in_y;       /* direction the last curve ended in */
    float             out_x, out_y;     /* direction the run's curve began in */
    bool              curved, began_curved;
};

#define GFX_OUTLINE_OK      0
#define GFX_OUTLINE_MEMORY -1   /* no memory */
#define GFX_OUTLINE_LIMIT  -2   /* more points or work than was allowed */

/*
 * Begins an empty outline, keeping the memory of the one before. The first
 * use needs a zeroed struct. `tolerance` is in the outline's own units.
 */
void gfx_outline_begin(struct gfx_outline *o, float tolerance, size_t most);
void gfx_outline_free(struct gfx_outline *o);

void gfx_outline_move(struct gfx_outline *o, float x, float y);
void gfx_outline_line(struct gfx_outline *o, float x, float y);
void gfx_outline_quad(struct gfx_outline *o, float x1, float y1, float x,
                      float y);
void gfx_outline_cubic(struct gfx_outline *o, float x1, float y1, float x2,
                       float y2, float x, float y);
void gfx_outline_close(struct gfx_outline *o);

/* An arc of an ellipse from the current point, described as SVG does:
 * `turn` is the ellipse's rotation in degrees. */
void gfx_outline_arc(struct gfx_outline *o, float rx, float ry, float turn,
                     bool large, bool sweep, float x, float y);

/*
 * The same arc as cubic curves, six numbers each, at most GFX_ARC_CUBICS of
 * them. Returns how many. 0 means the arc is a straight line to (x, y).
 */
#define GFX_ARC_CUBICS 8
int gfx_arc_cubics(float x0, float y0, float rx, float ry, float turn,
                   bool large, bool sweep, float x, float y,
                   float out[GFX_ARC_CUBICS][6]);

/* The box around the outline's points once transformed, as x0, y0, x1, y1.
 * False when it has none. */
bool gfx_outline_box(const struct gfx_outline *o, const struct gfx_matrix *m,
                     float box[4]);

/* The most a transform lengthens anything. */
float gfx_matrix_scale(const struct gfx_matrix *m);

/*
 * The outline's edges added to a path that has been begun. `work`, when it
 * is not NULL, is how much may still be done, and is counted down: one for
 * each edge and one for each row of pixels it crosses.
 */
int gfx_path_fill_outline(struct gfx_path *p, const struct gfx_outline *o,
                          const struct gfx_matrix *m, uint64_t *work);

enum gfx_cap { GFX_CAP_BUTT, GFX_CAP_ROUND, GFX_CAP_SQUARE };
enum gfx_join { GFX_JOIN_MITER, GFX_JOIN_ROUND, GFX_JOIN_BEVEL };

/* Lengths are in the outline's own units. An odd number of dashes is used
 * twice over. No dashes, or dashes adding up to nought, is a solid line. */
struct gfx_stroke {
    float         width;
    enum gfx_cap  cap;
    enum gfx_join join;
    float         miter;        /* the limit, as a multiple of the width */
    const float  *dash;
    size_t        dashes;
    float         offset;
};

/* How far the stroke's ink may lie from the outline. */
float gfx_stroke_reach(const struct gfx_stroke *s);

/* The outline's stroke added to a path that has been begun. The nonzero rule
 * paints it. */
int gfx_path_stroke_outline(struct gfx_path *p, const struct gfx_outline *o,
                            const struct gfx_stroke *s,
                            const struct gfx_matrix *m, uint64_t *work);

#endif

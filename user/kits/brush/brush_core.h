/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_BRUSH_CORE_H
#define KOSMOS_BRUSH_CORE_H

/*
 * The Brush Kit's core (`docs/photoedit.md` P7a): a round tip, the dabs a
 * stroke makes, and each dab laid into a Canvas Kit plane. No Lua and no
 * threads; the canvas's Lua door calls it.
 */

#include <stddef.h>
#include <stdint.h>

struct canvas;

/*
 * A round tip `diameter` pixels across, its cover 65535 inside `hardness`
 * (0 to 1) of the radius and falling smoothly to 0 at the edge. Made once
 * for a size and a hardness and kept by the caller.
 */
struct brush_tip {
    unsigned diameter;
    float hardness;
    uint16_t *cover;                    /* diameter * diameter */
};

int brush_tip_make(struct brush_tip *t, unsigned diameter, float hardness);
void brush_tip_free(struct brush_tip *t);

/*
 * A stroke's dabs: samples in, dab centres out, `spacing` pixels apart
 * along a centripetal Catmull-Rom curve through the samples. Each call
 * writes at most `max` centres as x, y pairs into `out` and returns how
 * many; centres past `max` are dropped.
 */
struct brush_stroke {
    float x[4], y[4];                   /* the last four samples */
    unsigned n;                         /* samples taken */
    float spacing;
    float carry;                        /* distance walked since the last dab */
};

void brush_stroke_begin(struct brush_stroke *s, float spacing);
unsigned brush_stroke_add(struct brush_stroke *s, float x, float y, float *out, unsigned max);
unsigned brush_stroke_end(struct brush_stroke *s, float *out, unsigned max);

/*
 * A stroke's paint on one 4-channel plane. Each dab adds the tip's cover,
 * at `flow`, to the stroke's own cover; the plane is then the layer as it
 * was before the stroke with `colour` laid over it through that cover at
 * `opacity` (both 0 to 65535). With `erase` the layer is taken towards
 * transparent instead. So within one stroke opacity caps how strong it
 * gets, and flow is how fast it builds. `colour` is 16-bit premultiplied
 * RGBA. `scalar` lays each row through the blend's scalar reference, for
 * the host test.
 */
struct brush_tile;

struct brush_paint {
    struct canvas *c;
    uint32_t plane;
    const struct brush_tip *tip;
    uint16_t colour[4];
    uint32_t opacity, flow;
    int erase, scalar;
    struct brush_tile *tiles;           /* the tiles the stroke touched */
    unsigned ntiles, cap;
};

void brush_paint_begin(struct brush_paint *p, struct canvas *c, uint32_t plane,
                       const struct brush_tip *tip, const uint16_t colour[4],
                       uint32_t opacity, uint32_t flow, int erase);

/* One dab centred on `x`, `y`. Returns 0, or a `canvas_result`. */
int brush_paint_dab(struct brush_paint *p, float x, float y);

/* The stroke's memory freed; what it painted stays. */
void brush_paint_end(struct brush_paint *p);

#endif /* KOSMOS_BRUSH_CORE_H */

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * What the SVG Kit's three core files share: the values `svg_values.c`
 * reads, and the commands `svg_core.c` makes and `svg_draw.c` draws.
 */

#ifndef KOSMOS_SVG_INTERNAL_H
#define KOSMOS_SVG_INTERNAL_H

#include "svg_core.h"

#include "kits/gfx/gradient.h"
#include "kits/gfx/matrix.h"
#include "kits/gfx/outline.h"

/* ---- Values ---- */

/* Past spaces. */
const char *svg_space(const char *s);

/* Past spaces, one comma and more spaces. */
const char *svg_comma(const char *s);

/* A number at `*s`, held to ten million either way, and `*s` moved past it.
 * False when there is none. */
bool svg_number(const char **s, float *v);

/* A length in pixels. A percentage is of `whole`. False when it is not one. */
bool svg_length(const char *s, float whole, float *v);

/* A colour as 0xAARRGGBB. False when it is not one. */
bool svg_colour(const char *s, uint32_t *argb);

/* A list of transforms, applied after `*m`. False leaves `*m` as it was. */
bool svg_transform(const char *s, struct gfx_matrix *m);

/* Whether `s`, trimmed of spaces, is `word`. */
bool svg_is(const char *s, const char *word);

/* How a viewBox fits the box it is drawn in. */
struct svg_aspect {
    bool  stretch, slice;
    float x, y;             /* 0, 0.5 or 1: start, middle, end */
};

struct svg_aspect svg_aspect(const char *s);
struct gfx_matrix svg_fit(const float view[4], struct svg_aspect aspect,
                          float x, float y, float w, float h);

/* ---- Commands ---- */

enum svg_verb { SVG_VERB_MOVE, SVG_VERB_LINE, SVG_VERB_CUBIC, SVG_VERB_CLOSE };

struct svg_path {
    uint32_t verb, verbs;       /* into `svg.verbs` */
    uint32_t number;            /* into `svg.numbers` */
    float    box[4];            /* of the curves themselves, unstroked */
    bool     rect;              /* a plain rectangle, which is its box */
};

enum svg_paint_kind {
    SVG_PAINT_NONE,
    SVG_PAINT_COLOUR,
    SVG_PAINT_CURRENT,          /* `currentColor`, given when it is drawn */
    SVG_PAINT_GRADIENT
};

struct svg_paint {
    uint8_t  kind;
    float    alpha;
    uint32_t value;             /* a colour, or into `svg.gradients` */
};

struct svg_stop {
    float    at, alpha;
    uint32_t argb;
    bool     current;           /* `currentColor` in place of `argb` */
};

struct svg_gradient {
    bool              radial, box_units;
    enum gfx_spread   spread;
    float             v[6];     /* x1 y1 x2 y2, or cx cy r fx fy fr */
    struct gfx_matrix transform;
    uint32_t          stop, stops;
};

struct svg_stroke {
    float         width, miter, offset;
    enum gfx_cap  cap;
    enum gfx_join join;
    uint32_t      dash, dashes; /* into `svg.dashes` */
};

/*
 * SHAPE    a path, filled and stroked
 * GROUP    what follows, to END, drawn apart and laid down with `opacity`
 * CLIP     the shapes that follow, to CLIPPED, are a clip and are not drawn
 * CLIPPED  the clip is in force, to UNCLIP
 */
enum svg_kind {
    SVG_SHAPE, SVG_GROUP, SVG_END, SVG_CLIP, SVG_CLIPPED, SVG_UNCLIP
};

struct svg_command {
    uint8_t           kind;
    bool              even_odd;
    uint32_t          path, stroke_style;
    struct gfx_matrix m;            /* the shape's to the picture's */
    struct svg_paint  fill, stroke;
    float             opacity;
    float             box[4];       /* its ink, in the picture's units */
};

struct svg {
    float             width, height, view[4];
    struct svg_aspect aspect;
    uint32_t          skipped;

    struct svg_command  *commands;
    struct svg_path     *paths;
    uint8_t             *verbs;
    float               *numbers;
    struct svg_gradient *gradients;
    struct svg_stop     *stops;
    struct svg_stroke   *strokes;
    float               *dashes;

    size_t command_count, command_cap, path_count, path_cap;
    size_t verb_count, verb_cap, number_count, number_cap;
    size_t gradient_count, gradient_cap, stop_count, stop_cap;
    size_t stroke_count, stroke_cap, dash_count, dash_cap;
};

#endif

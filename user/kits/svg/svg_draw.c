/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SVG Kit's drawing (`svg_core.h`): the commands `svg_core.c` made, given
 * to the Graphics Kit's outlines and paths. There is no pixel loop here.
 */

#include "svg_internal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "kits/gfx/draw_primitives.h"

/* How far a flattened curve may stray, in pixels. */
#define TOLERANCE 0.02f

/* Points one shape may flatten to, and edges and rows a drawing may use. */
#define MAX_POINTS 1000000u
#define MAX_EDGES  200000000u

/* Pixels a drawing may paint: so many times its own size, and never less
 * than the second number. */
#define MAX_COVERS 256u
#define MIN_PIXELS 67108864u

/* A box of whole pixels, from (x0, y0) up to but not including (x1, y1). */
struct bounds {
    long x0, y0, x1, y1;
};

/* What is drawn into: the picture, or a group's own pixels. */
struct layer {
    uint32_t     *pixels;       /* NULL for a group with nothing to show */
    unsigned      pitch;
    struct bounds at;
    float         opacity;
};

/* A clip in force. With no mask, all of its box shows. */
struct clip {
    struct bounds   at;
    struct gfx_mask mask;
};

struct canvas {
    const struct svg     *svg;
    struct gfx_matrix     root;     /* the picture's units to pixels */
    uint32_t              colour;
    struct layer          layers[SVG_MAX_GROUPS + 1];
    struct clip           clips[SVG_MAX_CLIPS + 1];
    int                   layer, clip;
    struct gfx_outline    outline;
    struct gfx_path       path;
    struct gfx_gradient  *gradient;
    struct gfx_stop      *stops;
    size_t                stop_cap;
    uint64_t              edges, pixels;    /* work left */
};

static bool is_empty(const struct bounds *b)
{
    return b->x0 >= b->x1 || b->y0 >= b->y1;
}

static struct bounds meet(const struct bounds *a, const struct bounds *b)
{
    return (struct bounds){
        a->x0 > b->x0 ? a->x0 : b->x0, a->y0 > b->y0 ? a->y0 : b->y0,
        a->x1 < b->x1 ? a->x1 : b->x1, a->y1 < b->y1 ? a->y1 : b->y1,
    };
}

/* The whole pixels a box touches, within `within`. A box that is not a number
 * touches none. */
static struct bounds touched(const float box[4], const struct bounds *within)
{
    struct bounds none = { 0, 0, 0, 0 }, out;
    float x0 = fmaxf(floorf(box[0]), (float)within->x0);
    float y0 = fmaxf(floorf(box[1]), (float)within->y0);
    float x1 = fminf(ceilf(box[2]), (float)within->x1);
    float y1 = fminf(ceilf(box[3]), (float)within->y1);

    if (!(box[0] <= box[2] && box[1] <= box[3] && x0 < x1 && y0 < y1)) {
        return none;
    }

    out = (struct bounds){ (long)x0, (long)y0, (long)x1, (long)y1 };
    return out;
}

/* Where a command's ink may show. */
static struct bounds reach_of(const struct canvas *c,
                              const struct svg_command *cmd)
{
    struct bounds within = meet(&c->layers[c->layer].at,
                                &c->clips[c->clip].at);
    float box[4];

    if (is_empty(&within)) return (struct bounds){ 0, 0, 0, 0 };

    gfx_matrix_box(&c->root, cmd->box, box);
    return touched(box, &within);
}

/* Counts the pixels of a box as work. */
static bool afford(struct canvas *c, const struct bounds *b)
{
    uint64_t area = (uint64_t)(b->x1 - b->x0) * (uint64_t)(b->y1 - b->y0);

    if (area > c->pixels) return false;

    c->pixels -= area;
    return true;
}

static int answer(int outline)
{
    return outline == GFX_OUTLINE_OK ? SVG_OK
           : outline == GFX_OUTLINE_MEMORY ? SVG_MEMORY : SVG_LIMIT;
}

/* A path's curves flattened for a transform. */
static int flatten(struct canvas *c, const struct svg_path *path,
                   const struct gfx_matrix *m)
{
    const float *v = c->svg->numbers + path->number;
    struct gfx_outline *o = &c->outline;
    float scale = gfx_matrix_scale(m);

    /* A transform that flattens everything to a line draws nothing. */
    gfx_outline_begin(o, scale > 0.0f ? TOLERANCE / scale : 1.0f, MAX_POINTS);
    if (!(scale > 0.0f)) return SVG_OK;

    for (uint32_t i = 0; i < path->verbs && o->why == GFX_OUTLINE_OK; i++) {
        switch (c->svg->verbs[path->verb + i]) {
        case SVG_VERB_MOVE:
            gfx_outline_move(o, v[0], v[1]);
            v += 2;
            break;
        case SVG_VERB_LINE:
            gfx_outline_line(o, v[0], v[1]);
            v += 2;
            break;
        case SVG_VERB_CUBIC:
            gfx_outline_cubic(o, v[0], v[1], v[2], v[3], v[4], v[5]);
            v += 6;
            break;
        default: gfx_outline_close(o); break;
        }
    }

    if (c->edges < o->count) return SVG_LIMIT;

    c->edges -= o->count;
    return answer(o->why);
}

/* The gradient `index` made ready for a shape, or NULL for no memory. */
static const struct gfx_gradient *gradient_for(struct canvas *c,
                                               uint32_t index,
                                               const struct svg_path *path,
                                               const struct gfx_matrix *m)
{
    const struct svg_gradient *g = &c->svg->gradients[index];
    const struct svg_stop *from = c->svg->stops + g->stop;
    struct gfx_matrix at = *m;
    const float *v = g->v;

    if (c->gradient == NULL) c->gradient = malloc(sizeof *c->gradient);
    if (c->gradient == NULL) return NULL;

    if (g->stops > c->stop_cap) {
        struct gfx_stop *more = realloc(c->stops, g->stops * sizeof *more);

        if (more == NULL) return NULL;

        c->stops = more;
        c->stop_cap = g->stops;
    }

    for (uint32_t i = 0; i < g->stops; i++) {
        uint32_t argb = from[i].current ? c->colour : from[i].argb;
        float alpha = (float)(argb >> 24) * from[i].alpha;

        c->stops[i] = (struct gfx_stop){
            from[i].at, (uint32_t)(alpha + 0.5f) << 24 | (argb & 0xffffffu)
        };
    }

    if (g->box_units) {
        struct gfx_matrix unit = {
            path->box[2] - path->box[0], 0, 0, path->box[3] - path->box[1],
            path->box[0], path->box[1]
        };

        at = gfx_matrix_mul(&at, &unit);
    }

    at = gfx_matrix_mul(&at, &g->transform);

    if (g->radial) {
        gfx_gradient_radial(c->gradient, v[0], v[1], v[2], v[3], v[4], v[5],
                            c->stops, g->stops, g->spread, &at);
    } else {
        gfx_gradient_linear(c->gradient, v[0], v[1], v[2], v[3], c->stops,
                            g->stops, g->spread, &at);
    }

    return c->gradient;
}

/* What is in the path now, painted into the layer. */
static int paint(struct canvas *c, const struct svg_paint *p, float opacity,
                 bool even_odd, const struct svg_path *path,
                 const struct gfx_matrix *m)
{
    const struct layer *l = &c->layers[c->layer];
    const struct clip *clip = &c->clips[c->clip];
    struct gfx_ink ink = {
        .argb = p->kind == SVG_PAINT_CURRENT ? c->colour : p->value,
        .alpha = p->alpha * opacity, .even_odd = even_odd,
        .clip = clip->mask.cover != NULL ? &clip->mask : NULL,
    };
    uint8_t *row = (uint8_t *)l->pixels
                   + (size_t)(c->path.y0 - l->at.y0) * l->pitch;

    if (p->kind == SVG_PAINT_GRADIENT) {
        ink.gradient = gradient_for(c, p->value, path, m);
        if (ink.gradient == NULL) return SVG_MEMORY;
    }

    gfx_path_paint_ink(&c->path, (uint32_t *)row + (c->path.x0 - l->at.x0),
                       l->pitch, &ink);
    return SVG_OK;
}

/* A path begun over what the outline covers, widened by `reach` pixels.
 * `*any` is false when none of it shows. */
static int begin(struct canvas *c, const struct gfx_matrix *m, float reach,
                 const struct bounds *within, bool *any)
{
    struct bounds b;
    float box[4];

    *any = false;
    if (!gfx_outline_box(&c->outline, m, box)) return SVG_OK;

    box[0] -= reach, box[1] -= reach;
    box[2] += reach, box[3] += reach;
    b = touched(box, within);

    if (is_empty(&b)) return SVG_OK;
    if (!afford(c, &b)) return SVG_LIMIT;

    if (gfx_path_begin(&c->path, b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0) != 0) {
        return SVG_MEMORY;
    }

    *any = true;
    return SVG_OK;
}

static int draw_shape(struct canvas *c, const struct svg_command *cmd)
{
    const struct svg_path *path = &c->svg->paths[cmd->path];
    struct bounds within = reach_of(c, cmd);
    struct gfx_matrix m;
    bool any;
    int why;

    if (is_empty(&within)) return SVG_OK;

    m = gfx_matrix_mul(&c->root, &cmd->m);
    why = flatten(c, path, &m);

    if (why == SVG_OK && cmd->fill.kind != SVG_PAINT_NONE) {
        why = begin(c, &m, 0.0f, &within, &any);

        if (why == SVG_OK && any) {
            why = answer(gfx_path_fill_outline(&c->path, &c->outline, &m,
                                               &c->edges));
            if (why == SVG_OK) {
                why = paint(c, &cmd->fill, cmd->opacity, cmd->even_odd, path,
                            &m);
            }
        }
    }

    if (why == SVG_OK && cmd->stroke.kind != SVG_PAINT_NONE) {
        const struct svg_stroke *k = &c->svg->strokes[cmd->stroke_style];
        struct gfx_stroke s = {
            k->width, k->cap, k->join, k->miter,
            k->dashes ? c->svg->dashes + k->dash : NULL, k->dashes, k->offset
        };

        why = begin(c, &m, gfx_stroke_reach(&s) * gfx_matrix_scale(&m),
                    &within, &any);

        if (why == SVG_OK && any) {
            why = answer(gfx_path_stroke_outline(&c->path, &c->outline, &s, &m,
                                                 &c->edges));
            if (why == SVG_OK) {
                why = paint(c, &cmd->stroke, cmd->opacity, false, path, &m);
            }
        }
    }

    return why;
}

/* ---- Clips ---- */

static bool near_whole(float v)
{
    return fabsf(v - roundf(v)) < 1.0f / 256.0f;
}

/* Whether a clip is one rectangle along the pixels' edges, which needs no
 * mask. `out` is then the rectangle. */
static bool is_plain(const struct canvas *c, const struct svg_command *first,
                     const struct bounds *within, struct bounds *out)
{
    float box[4];

    if (first[1].kind != SVG_SHAPE || first[2].kind != SVG_CLIPPED
        || !c->svg->paths[first[1].path].rect || first[1].m.b != 0.0f
        || first[1].m.c != 0.0f) {
        return false;
    }

    gfx_matrix_box(&c->root, first[1].box, box);

    for (int i = 0; i < 4; i++) {
        if (!(fabsf(box[i]) < 1e6f) || !near_whole(box[i])) return false;
        box[i] = roundf(box[i]);
    }

    *out = touched(box, within);
    return true;
}

/*
 * The clip that starts at command `*i`, put in force. `*i` is left at the
 * command that ends it.
 */
static int draw_clip(struct canvas *c, size_t *i)
{
    const struct svg_command *cmd = &c->svg->commands[*i];
    struct bounds within = c->clips[c->clip].at;
    const struct clip *before = &c->clips[c->clip];
    struct clip *clip = &c->clips[c->clip + 1];
    int why = SVG_OK;
    float box[4];

    memset(clip, 0, sizeof *clip);

    if (is_plain(c, cmd, &within, &clip->at) && before->mask.cover == NULL) {
        *i += 2;
        c->clip++;
        return SVG_OK;
    }

    gfx_matrix_box(&c->root, cmd->box, box);
    clip->at = touched(box, &within);
    c->clip++;

    if (!is_empty(&clip->at)) {
        struct gfx_mask *mask = &clip->mask;

        if (!afford(c, &clip->at)) return SVG_LIMIT;

        mask->x0 = clip->at.x0, mask->y0 = clip->at.y0;
        mask->w = clip->at.x1 - clip->at.x0;
        mask->h = clip->at.y1 - clip->at.y0;
        mask->cover = calloc((size_t)mask->w, (size_t)mask->h);
        if (mask->cover == NULL) return SVG_MEMORY;
    }

    for ((*i)++; c->svg->commands[*i].kind != SVG_CLIPPED; (*i)++) {
        struct gfx_matrix m;
        bool any;

        cmd = &c->svg->commands[*i];
        if (clip->mask.cover == NULL || why != SVG_OK) continue;

        m = gfx_matrix_mul(&c->root, &cmd->m);
        why = flatten(c, &c->svg->paths[cmd->path], &m);
        if (why == SVG_OK) why = begin(c, &m, 0.0f, &clip->at, &any);
        if (why != SVG_OK || !any) continue;

        why = answer(gfx_path_fill_outline(&c->path, &c->outline, &m,
                                           &c->edges));
        gfx_path_cover(&c->path, &clip->mask, cmd->even_odd);
    }

    if (clip->mask.cover != NULL && before->mask.cover != NULL) {
        gfx_mask_multiply(&clip->mask, &before->mask);
    }

    return why;
}

/* ---- Groups ---- */

static int begin_group(struct canvas *c, const struct svg_command *cmd)
{
    struct bounds at = reach_of(c, cmd);
    struct layer *l = &c->layers[++c->layer];
    size_t w = (size_t)(at.x1 - at.x0), h = (size_t)(at.y1 - at.y0);

    *l = (struct layer){ .at = at, .opacity = cmd->opacity };
    if (is_empty(&at)) return SVG_OK;
    if (!afford(c, &at)) return SVG_LIMIT;

    l->pitch = (unsigned)(w * sizeof *l->pixels);
    l->pixels = calloc(w * h, sizeof *l->pixels);
    return l->pixels != NULL ? SVG_OK : SVG_MEMORY;
}

static void end_group(struct canvas *c)
{
    struct layer *l = &c->layers[c->layer--];
    const struct layer *under = &c->layers[c->layer];

    for (long y = l->at.y0; l->pixels != NULL && y < l->at.y1; y++) {
        uint8_t *to = (uint8_t *)under->pixels
                      + (size_t)(y - under->at.y0) * under->pitch;
        uint8_t *from = (uint8_t *)l->pixels
                        + (size_t)(y - l->at.y0) * l->pitch;

        blend_row((uint32_t *)to + (l->at.x0 - under->at.x0),
                  (uint32_t *)from, l->at.x1 - l->at.x0,
                  (uint32_t)(l->opacity * 255.0f + 0.5f));
    }

    free(l->pixels);
    l->pixels = NULL;
}

int svg_draw(const struct svg *svg, uint32_t *pixels, unsigned pitch,
             unsigned w, unsigned h, const struct svg_place *place)
{
    struct canvas *c;
    struct bounds whole = { 0, 0, (long)w, (long)h };
    float box[4] = { place->x, place->y, place->x + place->w,
                     place->y + place->h };
    int why = SVG_OK;

    if (!(place->w > 0.0f && place->h > 0.0f) || w == 0 || h == 0) {
        return SVG_OK;
    }

    c = calloc(1, sizeof *c);
    if (c == NULL) return SVG_MEMORY;

    c->svg = svg;
    c->colour = place->colour;
    c->root = svg_fit(svg->view, svg->aspect, place->x, place->y, place->w,
                      place->h);
    c->layers[0] = (struct layer){ pixels, pitch, whole, 1.0f };
    c->clips[0].at = touched(box, &whole);
    c->edges = MAX_EDGES;
    c->pixels = (uint64_t)w * h * MAX_COVERS;
    if (c->pixels < MIN_PIXELS) c->pixels = MIN_PIXELS;

    for (size_t i = 0; i < svg->command_count && why == SVG_OK; i++) {
        const struct svg_command *cmd = &svg->commands[i];

        switch (cmd->kind) {
        case SVG_SHAPE: why = draw_shape(c, cmd); break;
        case SVG_GROUP: why = begin_group(c, cmd); break;
        case SVG_END: end_group(c); break;
        case SVG_CLIP: why = draw_clip(c, &i); break;
        case SVG_UNCLIP:
            free(c->clips[c->clip].mask.cover);
            c->clips[c->clip--].mask.cover = NULL;
            break;
        default: break;
        }
    }

    /* A failure leaves groups and clips open. */
    while (c->layer > 0) free(c->layers[c->layer--].pixels);
    while (c->clip > 0) free(c->clips[c->clip--].mask.cover);

    gfx_path_free(&c->path);
    gfx_outline_free(&c->outline);
    free(c->gradient);
    free(c->stops);
    free(c);
    return why;
}

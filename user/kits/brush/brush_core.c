/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Brush Kit's core: tips, the dabs a stroke makes, and each dab laid
 * into a plane's tiles. `brush_core.h` says what each does.
 *
 * A dab is made a tile row at a time: the plane's row widened to 16 bits,
 * the tip's cover for that row, and `gfx_blend16` laying the colour through
 * it (or `gfx_lerp16` taking the row towards transparent), then narrowed
 * back if the document is 8-bit. The lanes are the blend's; the scalar dab
 * uses the blend's scalar reference, which the host test holds it to.
 */
#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "blendmode.h"
#include "brush_core.h"
#include "canvas_core.h"

int brush_tip_make(struct brush_tip *t, unsigned diameter, float hardness)
{
    float r, inner;
    unsigned x, y;

    if (diameter == 0 || diameter > 4096) return CANVAS_BAD;

    t->cover = malloc((size_t)diameter * diameter * sizeof(uint16_t));
    if (t->cover == NULL) return CANVAS_NO_MEMORY;

    t->diameter = diameter;
    t->hardness = hardness < 0.0f ? 0.0f : hardness > 1.0f ? 1.0f : hardness;
    r = diameter / 2.0f;
    inner = r * t->hardness;

    for (y = 0; y < diameter; y++) {
        for (x = 0; x < diameter; x++) {
            float dx = x + 0.5f - r, dy = y + 0.5f - r;
            float d = sqrtf(dx * dx + dy * dy);
            float c;

            if (d <= inner) {
                c = 1.0f;
            } else if (d >= r) {
                c = 0.0f;
            } else {
                float u = (d - inner) / (r - inner);

                c = 1.0f - u * u * (3.0f - 2.0f * u);       /* smoothstep, falling */
            }

            t->cover[y * diameter + x] = (uint16_t)lroundf(c * 65535.0f);
        }
    }

    return CANVAS_OK;
}

void brush_tip_free(struct brush_tip *t)
{
    free(t->cover);
    t->cover = NULL;
    t->diameter = 0;
}

/* ---- the stroke ---------------------------------------------------------- */

void brush_stroke_begin(struct brush_stroke *s, float spacing)
{
    memset(s, 0, sizeof(*s));
    s->spacing = spacing < 1.0f ? 1.0f : spacing;
}

/* The centripetal parameter step between two samples. */
static float knot(float ax, float ay, float bx, float by)
{
    float d = sqrtf(sqrtf((bx - ax) * (bx - ax) + (by - ay) * (by - ay)));

    return d < 1e-4f ? 1e-4f : d;
}

/* A point on the Catmull-Rom curve from sample 1 to sample 2, at `u` in 0..1. */
static void curve_at(const struct brush_stroke *s, float u, float *px, float *py)
{
    const float *X = s->x, *Y = s->y;
    float t0 = 0.0f;
    float t1 = t0 + knot(X[0], Y[0], X[1], Y[1]);
    float t2 = t1 + knot(X[1], Y[1], X[2], Y[2]);
    float t3 = t2 + knot(X[2], Y[2], X[3], Y[3]);
    float t = t1 + (t2 - t1) * u;
    float c[2][4] = { { X[0], X[1], X[2], X[3] }, { Y[0], Y[1], Y[2], Y[3] } };
    float out[2];
    int k;

    for (k = 0; k < 2; k++) {
        float a1 = (t1 - t) / (t1 - t0) * c[k][0] + (t - t0) / (t1 - t0) * c[k][1];
        float a2 = (t2 - t) / (t2 - t1) * c[k][1] + (t - t1) / (t2 - t1) * c[k][2];
        float a3 = (t3 - t) / (t3 - t2) * c[k][2] + (t - t2) / (t3 - t2) * c[k][3];
        float b1 = (t2 - t) / (t2 - t0) * a1 + (t - t0) / (t2 - t0) * a2;
        float b2 = (t3 - t) / (t3 - t1) * a2 + (t - t1) / (t3 - t1) * a3;

        out[k] = (t2 - t) / (t2 - t1) * b1 + (t - t1) / (t2 - t1) * b2;
    }

    *px = out[0];
    *py = out[1];
}

/* The dabs along the segment from sample 1 to sample 2, walked in small steps. */
static unsigned walk(struct brush_stroke *s, float *out, unsigned max)
{
    float len = hypotf(s->x[2] - s->x[1], s->y[2] - s->y[1]);
    unsigned steps = (unsigned)(len * 2.0f) + 1u, i, n = 0;
    float lx = s->x[1], ly = s->y[1];

    for (i = 1; i <= steps; i++) {
        float x, y;

        curve_at(s, (float)i / (float)steps, &x, &y);
        s->carry += hypotf(x - lx, y - ly);
        lx = x;
        ly = y;

        while (s->carry >= s->spacing) {
            s->carry -= s->spacing;
            if (n < max) {
                out[2 * n] = x;
                out[2 * n + 1] = y;
                n++;
            }
        }
    }

    return n;
}

/* The samples moved down one, and `x`, `y` the newest. */
static void push(struct brush_stroke *s, float x, float y)
{
    memmove(s->x, s->x + 1, 3 * sizeof(float));
    memmove(s->y, s->y + 1, 3 * sizeof(float));
    s->x[3] = x;
    s->y[3] = y;
}

unsigned brush_stroke_add(struct brush_stroke *s, float x, float y, float *out, unsigned max)
{
    unsigned i;

    if (s->n == 0) {
        for (i = 0; i < 4; i++) {
            s->x[i] = x;
            s->y[i] = y;
        }
        s->n = 1;
        if (max == 0) return 0;
        out[0] = x;
        out[1] = y;
        return 1;
    }

    if (x == s->x[3] && y == s->y[3]) return 0;

    push(s, x, y);
    s->n++;

    /* The segment that now has a sample after it: the one before the newest. */
    return s->n >= 3 ? walk(s, out, max) : 0;
}

unsigned brush_stroke_end(struct brush_stroke *s, float *out, unsigned max)
{
    if (s->n < 2) return 0;

    push(s, s->x[3], s->y[3]);
    return walk(s, out, max);
}

/* ---- painting ------------------------------------------------------------ */

/* What a stroke keeps of one tile: its pixels before the stroke, 16-bit,
 * and the stroke's cover so far. */
struct brush_tile {
    long tx, ty;
    uint16_t *was;                      /* CANVAS_TILE squared, 4 channels */
    uint16_t *cover;                    /* CANVAS_TILE squared */
};

void brush_paint_begin(struct brush_paint *p, struct canvas *c, uint32_t plane,
                       const struct brush_tip *tip, const uint16_t colour[4],
                       uint32_t opacity, uint32_t flow, int erase)
{
    memset(p, 0, sizeof(*p));
    p->c = c;
    p->plane = plane;
    p->tip = tip;
    memcpy(p->colour, colour, sizeof(p->colour));
    p->opacity = opacity > 65535 ? 65535 : opacity;
    p->flow = flow > 65535 ? 65535 : flow;
    p->erase = erase;
}

void brush_paint_end(struct brush_paint *p)
{
    unsigned i;

    for (i = 0; i < p->ntiles; i++) {
        free(p->tiles[i].was);
        free(p->tiles[i].cover);
    }
    free(p->tiles);
    p->tiles = NULL;
    p->ntiles = p->cap = 0;
}

/* The stroke's record of tile `tx`, `ty`, made the first time it is touched
 * from `px`, the tile's pixels at `bpc` bytes a channel. */
static struct brush_tile *tile_of(struct brush_paint *p, long tx, long ty, const uint8_t *px,
                                  unsigned bpc)
{
    const size_t T = CANVAS_TILE;
    struct brush_tile *t;
    unsigned i;

    for (i = p->ntiles; i-- > 0;) {
        if (p->tiles[i].tx == tx && p->tiles[i].ty == ty) return &p->tiles[i];
    }

    if (p->ntiles == p->cap) {
        unsigned cap = p->cap ? p->cap * 2 : 16;
        struct brush_tile *n = realloc(p->tiles, cap * sizeof(*n));

        if (n == NULL) return NULL;
        p->tiles = n;
        p->cap = cap;
    }

    t = &p->tiles[p->ntiles];
    t->tx = tx;
    t->ty = ty;
    t->was = malloc(T * T * 8);
    t->cover = calloc(T * T, sizeof(uint16_t));

    if (t->was == NULL || t->cover == NULL) {
        free(t->was);
        free(t->cover);
        return NULL;
    }

    if (bpc == 1) {
        gfx_widen8(t->was, px, T * T * 4);
    } else {
        memcpy(t->was, px, T * T * 8);
    }

    p->ntiles++;
    return t;
}

/* One row of a tile: the stroke's cover grown by the tip's, then the row
 * made again from what was there. */
static void paint_row(const struct brush_paint *p, uint8_t *px, unsigned bpc, uint16_t *was,
                      uint16_t *cover, const uint16_t *tip, size_t n)
{
    uint16_t row[4 * 128], src[4 * 128];
    size_t i;

    for (i = 0; i < n; i++) {
        uint32_t add = (uint32_t)(((uint64_t)tip[i] * p->flow + 32767u) / 65535u);

        cover[i] = (uint16_t)(cover[i] + ((65535u - cover[i]) * add + 32767u) / 65535u);
    }

    memcpy(row, was, 8 * n);

    if (p->erase) {
        memset(src, 0, 8 * n);
        if (p->scalar) {
            gfx_lerp16_scalar(src, row, n, p->opacity, cover);
        } else {
            gfx_lerp16(src, row, n, p->opacity, cover);
        }
        memcpy(row, src, 8 * n);
    } else {
        for (i = 0; i < n; i++) memcpy(src + 4 * i, p->colour, 8);
        if (p->scalar) {
            gfx_blend16_scalar(row, src, n, GFX_BLEND_NORMAL, p->opacity, cover, 0);
        } else {
            gfx_blend16(row, src, n, GFX_BLEND_NORMAL, p->opacity, cover);
        }
    }

    if (bpc == 1) {
        gfx_narrow16(px, row, 4 * n);
    } else {
        memcpy(px, row, 8 * n);
    }
}

int brush_paint_dab(struct brush_paint *p, float x, float y)
{
    const long T = CANVAS_TILE;
    const struct brush_tip *tip = p->tip;
    unsigned w, h, bpc;
    long ox, oy, x0, y0, x1, y1, tx, ty;

    canvas_size(p->c, &w, &h, &bpc);

#ifdef BRUSH_CONTROL_SHIFT
    /* The control (`tools/test_brush.c`): the lanes' dab a pixel to the
     * right of the reference's. It must fail. */
    if (!p->scalar) x += 1.0f;
#endif
    ox = lroundf(x - tip->diameter / 2.0f);
    oy = lroundf(y - tip->diameter / 2.0f);
    x0 = ox < 0 ? 0 : ox;
    y0 = oy < 0 ? 0 : oy;
    x1 = ox + (long)tip->diameter > (long)w ? (long)w : ox + (long)tip->diameter;
    y1 = oy + (long)tip->diameter > (long)h ? (long)h : oy + (long)tip->diameter;

    if (x0 >= x1 || y0 >= y1) return CANVAS_OK;

    for (ty = y0 / T; ty <= (y1 - 1) / T; ty++) {
        for (tx = x0 / T; tx <= (x1 - 1) / T; tx++) {
            long ax = x0 > tx * T ? x0 : tx * T, bx = x1 < (tx + 1) * T ? x1 : (tx + 1) * T;
            long ay = y0 > ty * T ? y0 : ty * T, by = y1 < (ty + 1) * T ? y1 : (ty + 1) * T;
            uint8_t *tile = canvas_tile_write(p->c, p->plane, tx, ty);
            struct brush_tile *bt;
            long py;

            if (tile == NULL) return CANVAS_NO_MEMORY;
            if ((bt = tile_of(p, tx, ty, tile, bpc)) == NULL) {
                canvas_tile_done(p->c, p->plane, tx, ty);
                return CANVAS_NO_MEMORY;
            }

            for (py = ay; py < by; py++) {
                size_t at = (size_t)(py - ty * T) * (size_t)T + (size_t)(ax - tx * T);

                paint_row(p, tile + at * 4u * bpc, bpc, bt->was + 4 * at, bt->cover + at,
                          tip->cover + (size_t)(py - oy) * tip->diameter + (size_t)(ax - ox),
                          (size_t)(bx - ax));
            }

            canvas_tile_done(p->c, p->plane, tx, ty);
        }
    }

    return CANVAS_OK;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Outlines (`outline.h`).
 *
 * A stroke is drawn as the contour around it: along one side, round the end,
 * and back along the other. Its pieces do not overlap where the line bends
 * gently, so the rasteriser, which adds up coverage, gives its edges their
 * true coverage.
 */

#include "outline.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define PI 3.14159265358979323846

void gfx_outline_begin(struct gfx_outline *o, float tolerance, size_t most)
{
    o->count = o->run_count = 0;
    o->most = most;
    o->tolerance = tolerance;
    o->why = GFX_OUTLINE_OK;
    o->open = o->curved = o->began_curved = false;
    o->x = o->y = o->start_x = o->start_y = 0.0f;
}

void gfx_outline_free(struct gfx_outline *o)
{
    free(o->points);
    free(o->runs);
    memset(o, 0, sizeof *o);
}

/* Room for one more in an array of `size` bytes each. */
static bool room(void **array, size_t *cap, size_t count, size_t size)
{
    size_t more = *cap ? *cap * 2 : 64;
    void *grown;

    if (count < *cap) return true;

    grown = realloc(*array, more * size);

    if (grown == NULL) return false;

    *array = grown;
    *cap = more;
    return true;
}

static void add_point(struct gfx_outline *o, float x, float y)
{
    struct gfx_run *run = &o->runs[o->run_count - 1];
    struct gfx_point *last = run->count ? &o->points[o->count - 1] : NULL;

    if (last != NULL && last->x == x && last->y == y) return;

    if (o->count >= o->most) {
        o->why = GFX_OUTLINE_LIMIT;
        return;
    }

    if (!room((void **)&o->points, &o->cap, o->count, sizeof *o->points)) {
        o->why = GFX_OUTLINE_MEMORY;
        return;
    }

    o->points[o->count++] = (struct gfx_point){ x, y, false };
    run->count++;
}

/* Starts the sub-path when its first segment arrives. */
static bool ensure_run(struct gfx_outline *o)
{
    if (o->why != GFX_OUTLINE_OK) return false;
    if (o->open) return true;

    if (!room((void **)&o->runs, &o->run_cap, o->run_count,
              sizeof *o->runs)) {
        o->why = GFX_OUTLINE_MEMORY;
        return false;
    }

    o->runs[o->run_count++] = (struct gfx_run){ o->count, 0, false };
    o->open = true;
    o->curved = o->began_curved = false;
    add_point(o, o->x, o->y);
    return o->why == GFX_OUTLINE_OK;
}

void gfx_outline_move(struct gfx_outline *o, float x, float y)
{
    o->open = false;
    o->x = o->start_x = x;
    o->y = o->start_y = y;
}

void gfx_outline_line(struct gfx_outline *o, float x, float y)
{
    if (!ensure_run(o)) return;

    add_point(o, x, y);
    o->x = x;
    o->y = y;
    o->curved = false;
}

/* The unit direction from a to b. False when they are one point. */
static bool direction(float ax, float ay, float bx, float by, float *dx,
                      float *dy)
{
    float x = bx - ax, y = by - ay, len = sqrtf(x * x + y * y);

    if (!(len > 0.0f)) return false;

    *dx = x / len;
    *dy = y / len;
    return true;
}

/* Whether two directions are one, to within a twentieth of a degree. */
static bool same_way(float ax, float ay, float bx, float by)
{
    float cross = ax * by - ay * bx;

    return ax * bx + ay * by > 0.0f && fabsf(cross) < 1e-3f;
}

void gfx_outline_cubic(struct gfx_outline *o, float x1, float y1, float x2,
                       float y2, float x, float y)
{
    float x0 = o->x, y0 = o->y;
    float ux = x0 - 2.0f * x1 + x2, uy = y0 - 2.0f * y1 + y2;
    float vx = x1 - 2.0f * x2 + x, vy = y1 - 2.0f * y2 + y;
    float bend = fmaxf(ux * ux + uy * uy, vx * vx + vy * vy);
    float want, dx = 0.0f, dy = 0.0f;
    bool started = o->open;
    int n = 1;

    if (!ensure_run(o)) return;

    if (direction(x0, y0, x1, y1, &dx, &dy)
        || direction(x0, y0, x2, y2, &dx, &dy)
        || direction(x0, y0, x, y, &dx, &dy)) {
        if (!started) {
            o->began_curved = true;
            o->out_x = dx;
            o->out_y = dy;
        } else if (o->curved && same_way(o->in_x, o->in_y, dx, dy)) {
            o->points[o->count - 1].smooth = true;
        }
    }

    /* Wang's bound on how many equal steps keep within the tolerance. */
    want = sqrtf(0.75f * sqrtf(bend) / o->tolerance);
    if (want > 1.0f) n = want < 1024.0f ? (int)ceilf(want) : 1024;

    for (int i = 1; i < n && o->why == GFX_OUTLINE_OK; i++) {
        float t = (float)i / (float)n, s = 1.0f - t;
        float k0 = s * s * s, k1 = 3.0f * s * s * t;
        float k2 = 3.0f * s * t * t, k3 = t * t * t;

        add_point(o, k0 * x0 + k1 * x1 + k2 * x2 + k3 * x,
                  k0 * y0 + k1 * y1 + k2 * y2 + k3 * y);
        o->points[o->count - 1].smooth = true;
    }

    add_point(o, x, y);
    o->x = x;
    o->y = y;
    o->curved = direction(x2, y2, x, y, &o->in_x, &o->in_y)
                || direction(x1, y1, x, y, &o->in_x, &o->in_y)
                || direction(x0, y0, x, y, &o->in_x, &o->in_y);
}

void gfx_outline_quad(struct gfx_outline *o, float x1, float y1, float x,
                      float y)
{
    const float k = 2.0f / 3.0f;

    gfx_outline_cubic(o, o->x + k * (x1 - o->x), o->y + k * (y1 - o->y),
                      x + k * (x1 - x), y + k * (y1 - y), x, y);
}

void gfx_outline_close(struct gfx_outline *o)
{
    struct gfx_run *run;

    if (!ensure_run(o)) return;

    run = &o->runs[o->run_count - 1];
    run->closed = true;

    /* The last point is dropped when it is the first one again. */
    if (run->count > 1 && o->x == o->start_x && o->y == o->start_y) {
        run->count--;
        o->count--;

        if (o->curved && o->began_curved
            && same_way(o->in_x, o->in_y, o->out_x, o->out_y)) {
            o->points[run->first].smooth = true;
        }
    }

    gfx_outline_move(o, o->start_x, o->start_y);
}

int gfx_arc_cubics(float x0, float y0, float rx, float ry, float turn,
                   bool large, bool sweep, float x, float y,
                   float out[GFX_ARC_CUBICS][6])
{
    double a = fabs((double)rx), b = fabs((double)ry);
    double phi = fmod((double)turn, 360.0) * PI / 180.0;
    double cp = cos(phi), sp = sin(phi);
    double hx = ((double)x0 - x) * 0.5, hy = ((double)y0 - y) * 0.5;
    double px = cp * hx + sp * hy, py = -sp * hx + cp * hy;
    double over, k, cx, cy, mx, my, from, by, step, h;
    int n;

    if (a == 0.0 || b == 0.0 || (x0 == x && y0 == y)) return 0;

    /* Radii too small to reach are made just large enough. */
    over = px * px / (a * a) + py * py / (b * b);

    if (over > 1.0) {
        a *= sqrt(over);
        b *= sqrt(over);
        k = 0.0;
    } else {
        k = sqrt((1.0 - over) / over);
        if (large == sweep) k = -k;
    }

    cx = k * a * py / b;
    cy = -k * b * px / a;
    mx = cp * cx - sp * cy + ((double)x0 + x) * 0.5;
    my = sp * cx + cp * cy + ((double)y0 + y) * 0.5;

    from = atan2((py - cy) / b, (px - cx) / a);
    by = atan2((-py - cy) / b, (-px - cx) / a) - from;
    if (sweep && by < 0.0) by += 2.0 * PI;
    if (!sweep && by > 0.0) by -= 2.0 * PI;

    if (!(fabs(by) > 0.0) || mx - mx != 0.0 || my - my != 0.0) return 0;

    n = (int)ceil(fabs(by) / (PI / 4.0) - 1e-6);
    if (n < 1) n = 1;
    if (n > GFX_ARC_CUBICS) n = GFX_ARC_CUBICS;
    step = by / n;
    h = 4.0 / 3.0 * tan(step / 4.0);

    for (int i = 0; i < n; i++) {
        double t0 = from + step * i, t1 = t0 + step;
        double c0 = cos(t0), s0 = sin(t0), c1 = cos(t1), s1 = sin(t1);
        double ux[3] = { a * (c0 - h * s0), a * (c1 + h * s1), a * c1 };
        double uy[3] = { b * (s0 + h * c0), b * (s1 - h * c1), b * s1 };

        for (int j = 0; j < 3; j++) {
            out[i][2 * j] = (float)(cp * ux[j] - sp * uy[j] + mx);
            out[i][2 * j + 1] = (float)(sp * ux[j] + cp * uy[j] + my);
        }
    }

    out[n - 1][4] = x;
    out[n - 1][5] = y;
    return n;
}

void gfx_outline_arc(struct gfx_outline *o, float rx, float ry, float turn,
                     bool large, bool sweep, float x, float y)
{
    float c[GFX_ARC_CUBICS][6];
    int n = gfx_arc_cubics(o->x, o->y, rx, ry, turn, large, sweep, x, y, c);

    if (n == 0) gfx_outline_line(o, x, y);

    for (int i = 0; i < n; i++) {
        gfx_outline_cubic(o, c[i][0], c[i][1], c[i][2], c[i][3], c[i][4],
                          c[i][5]);
    }
}

bool gfx_outline_box(const struct gfx_outline *o, const struct gfx_matrix *m,
                     float box[4])
{
    if (o->count == 0) return false;

    for (size_t i = 0; i < o->count; i++) {
        float x, y;

        gfx_matrix_apply(m, o->points[i].x, o->points[i].y, &x, &y);

        if (i == 0) {
            box[0] = box[2] = x;
            box[1] = box[3] = y;
            continue;
        }

        if (x < box[0]) box[0] = x;
        if (y < box[1]) box[1] = y;
        if (x > box[2]) box[2] = x;
        if (y > box[3]) box[3] = y;
    }

    return true;
}

float gfx_matrix_scale(const struct gfx_matrix *m)
{
    float half = 0.5f * (m->a * m->a + m->b * m->b + m->c * m->c
                         + m->d * m->d);
    float det = m->a * m->d - m->b * m->c;
    float under = half * half - det * det;

    return sqrtf(half + sqrtf(under > 0.0f ? under : 0.0f));
}

/* Draws a closed contour into a path, through a transform. */
struct pen {
    struct gfx_path         *p;
    const struct gfx_matrix *m;
    uint64_t                *work;
    int                      why;
    bool                     down;
    float                    first_x, first_y, x, y;
};

/* Counts one edge and the rows it crosses. False when no work is left. */
static bool afford(struct pen *pen, float ya, float yb)
{
    float top = (float)pen->p->y0, bottom = top + (float)pen->p->h;
    float lo = fmaxf(fminf(ya, yb), top), hi = fminf(fmaxf(ya, yb), bottom);
    uint64_t cost = 1 + (hi > lo ? (uint64_t)(hi - lo) : 0);

    if (pen->why != GFX_OUTLINE_OK) return false;
    if (pen->work == NULL) return true;

    if (*pen->work < cost) {
        *pen->work = 0;
        pen->why = GFX_OUTLINE_LIMIT;
        return false;
    }

    *pen->work -= cost;
    return true;
}

static void pen_edge(struct pen *pen, float x, float y)
{
    if (afford(pen, pen->y, y)) gfx_path_edge(pen->p, pen->x, pen->y, x, y);
}

static void pen_to(struct pen *pen, float x, float y)
{
    float px, py;

    gfx_matrix_apply(pen->m, x, y, &px, &py);

    if (pen->down) {
        pen_edge(pen, px, py);
    } else {
        pen->first_x = px;
        pen->first_y = py;
        pen->down = true;
    }

    pen->x = px;
    pen->y = py;
}

static void pen_close(struct pen *pen)
{
    if (pen->down) pen_edge(pen, pen->first_x, pen->first_y);

    pen->down = false;
}

int gfx_path_fill_outline(struct gfx_path *p, const struct gfx_outline *o,
                          const struct gfx_matrix *m, uint64_t *work)
{
    struct pen pen = { .p = p, .m = m, .work = work };

    for (size_t r = 0; r < o->run_count && pen.why == GFX_OUTLINE_OK; r++) {
        const struct gfx_run *run = &o->runs[r];

        if (run->count < 3) continue;

        for (size_t i = 0; i < run->count; i++) {
            pen_to(&pen, o->points[run->first + i].x,
                   o->points[run->first + i].y);
        }

        pen_close(&pen);
    }

    return pen.why;
}

/* A stroke being drawn. `step` is the largest angle an arc turns at once. */
struct nib {
    struct pen    pen;
    float         half;
    enum gfx_cap  cap;
    enum gfx_join join;
    float         miter;
    float         step, step_cos;
};

struct vec {
    float x, y;
};

/* The left side of a direction, on a screen whose y points down. */
static struct vec left_of(struct vec d)
{
    return (struct vec){ d.y, -d.x };
}

static void nib_to(struct nib *nib, const struct gfx_point *p, struct vec n)
{
    pen_to(&nib->pen, p->x + nib->half * n.x, p->y + nib->half * n.y);
}

/* An arc about `p` from `n` turning by `angle`, both ends drawn. */
static void nib_arc(struct nib *nib, const struct gfx_point *p, struct vec n,
                    float angle)
{
    int steps = (int)ceilf(angle / nib->step);
    double by, c, s;

    if (steps < 1) steps = 1;

    by = (double)angle / steps;
    c = cos(by);
    s = sin(by);

    nib_to(nib, p, n);

    for (int i = 0; i < steps; i++) {
        n = (struct vec){ (float)(n.x * c - n.y * s),
                          (float)(n.x * s + n.y * c) };
        nib_to(nib, p, n);
    }
}

/*
 * The left side of a corner at `p`, where direction `in` becomes `out`.
 * `space` is how much of the shorter side the inner corner may use.
 */
static void nib_corner(struct nib *nib, const struct gfx_point *p,
                       struct vec in, struct vec out, float space)
{
    float dot = in.x * out.x + in.y * out.y;
    float cross = in.x * out.y - in.y * out.x;
    struct vec n0 = left_of(in), n1 = left_of(out);
    float k = dot > -0.9999f ? 1.0f / (1.0f + dot) : 0.0f;
    struct vec tip = { (n0.x + n1.x) * k, (n0.y + n1.y) * k };
    enum gfx_join join = p->smooth ? GFX_JOIN_ROUND : nib->join;

    if (cross < 0.0f) {
        /* The inside of the turn: the two sides meet at the tip, unless the
         * line is too short for that. */
        if (k > 0.0f && -cross * k * nib->half <= space) {
            nib_to(nib, p, tip);
            return;
        }

        nib_to(nib, p, n0);
        pen_to(&nib->pen, p->x, p->y);
        nib_to(nib, p, n1);
        return;
    }

    /* A turn too slight to show is a point whatever the join. */
    if (dot >= nib->step_cos
        || (join == GFX_JOIN_MITER && k > 0.0f
            && 2.0f * k <= nib->miter * nib->miter)) {
        nib_to(nib, p, tip);
    } else if (join == GFX_JOIN_ROUND) {
        nib_arc(nib, p, n0, atan2f(cross, dot));
    } else {
        nib_to(nib, p, n0);
        nib_to(nib, p, n1);
    }
}

/* The end of a line at `p`, which arrived in direction `d`. */
static void nib_end(struct nib *nib, const struct gfx_point *p, struct vec d)
{
    struct vec n = left_of(d), back = { -n.x, -n.y };

    if (nib->cap == GFX_CAP_ROUND) {
        nib_arc(nib, p, n, (float)PI);
    } else if (nib->cap == GFX_CAP_SQUARE) {
        nib_to(nib, p, (struct vec){ n.x + d.x, n.y + d.y });
        nib_to(nib, p, (struct vec){ back.x + d.x, back.y + d.y });
    } else {
        nib_to(nib, p, n);
        nib_to(nib, p, back);
    }
}

static struct vec heading(const struct gfx_point *a, const struct gfx_point *b,
                          float *len)
{
    float dx = b->x - a->x, dy = b->y - a->y;

    *len = sqrtf(dx * dx + dy * dy);

    if (!(*len > 0.0f)) return (struct vec){ 1.0f, 0.0f };

    return (struct vec){ dx / *len, dy / *len };
}

/*
 * One side of a run, following it forwards or backwards: the left side of
 * every corner. An open run's ends are left to `nib_end`.
 */
static void nib_side(struct nib *nib, const struct gfx_point *pts, size_t n,
                     bool closed, bool backwards)
{
    size_t corners = closed ? n : n - 2;

    for (size_t k = 0; k < corners; k++) {
        size_t i = closed ? k : k + 1;
        size_t before, after;
        struct vec in, out;
        float in_len, out_len;

        if (backwards) i = n - 1 - i;

        before = i == 0 ? n - 1 : i - 1;
        after = i == n - 1 ? 0 : i + 1;

        if (backwards) {
            size_t t = before;

            before = after;
            after = t;
        }

        in = heading(&pts[before], &pts[i], &in_len);
        out = heading(&pts[i], &pts[after], &out_len);

        /* A side with a corner at each end shares its length between them. */
        if (closed || (before != 0 && before != n - 1)) in_len *= 0.5f;
        if (closed || (after != 0 && after != n - 1)) out_len *= 0.5f;

        nib_corner(nib, &pts[i], in, out, fminf(in_len, out_len));
    }
}

static void nib_run(struct nib *nib, const struct gfx_point *pts, size_t n,
                    bool closed)
{
    float len;

    if (n == 0 || nib->pen.why != GFX_OUTLINE_OK) return;

    if (n == 1) {
        /* A run of no length is a dot, for the caps that have a size. */
        if (nib->cap != GFX_CAP_BUTT) {
            nib_end(nib, pts, (struct vec){ 1.0f, 0.0f });
            nib_end(nib, pts, (struct vec){ -1.0f, 0.0f });
            pen_close(&nib->pen);
        }

        return;
    }

    nib_side(nib, pts, n, closed, false);

    if (closed) {
        pen_close(&nib->pen);
    } else {
        nib_end(nib, &pts[n - 1], heading(&pts[n - 2], &pts[n - 1], &len));
    }

    nib_side(nib, pts, n, closed, true);

    if (!closed) nib_end(nib, &pts[0], heading(&pts[1], &pts[0], &len));

    pen_close(&nib->pen);
}

/* Where in its pattern a dashed line is. */
struct dashing {
    const struct gfx_stroke *s;
    size_t                   index;
    bool                     on;
    float                    left;      /* of this dash or gap */
};

static void next_dash(struct dashing *d)
{
    d->index = d->index + 1 == d->s->dashes ? 0 : d->index + 1;
    d->on = !d->on;
    d->left = d->s->dash[d->index];
}

/*
 * A run drawn as its dashes. `piece` has room for three times the run's
 * points and eight more: the dash being made, and after it the first dash of
 * a closed run, which is joined to the last.
 */
static void nib_dashes(struct nib *nib, const struct gfx_stroke *s,
                       float total, const struct gfx_point *pts, size_t n,
                       bool closed, struct gfx_point *piece)
{
    struct dashing d = { s, 0, true, s->dash[0] };
    struct gfx_point *head = piece + 2 * n + 5;
    size_t count = 0, heads = 0, segments = closed ? n : n - 1;
    float skip = fmodf(s->offset, 2.0f * total);
    bool wrapped, first = true;

    if (skip < 0.0f) skip += 2.0f * total;

    for (size_t i = 0; i < 2 * s->dashes && skip > 0.0f && skip >= d.left;
         i++) {
        skip -= d.left;
        next_dash(&d);
    }

    d.left = fmaxf(d.left - skip, 0.0f);
    wrapped = closed && d.on;

    if (d.on) piece[count++] = pts[0];

    for (size_t i = 0; i < segments; i++) {
        const struct gfx_point *a = &pts[i], *b = &pts[i + 1 == n ? 0 : i + 1];
        float len, at = 0.0f;
        struct vec dir = heading(a, b, &len);

        while (len - at > d.left) {
            struct gfx_point p;

            if (!afford(&nib->pen, 0.0f, 0.0f)) return;

            at += d.left;
            p = (struct gfx_point){ a->x + dir.x * at, a->y + dir.y * at,
                                    false };

            if (d.on) {
                /* A dash of no length keeps its direction. */
                if (count == 1 && d.left == 0.0f) {
                    p.x += dir.x * nib->half * 1e-3f;
                    p.y += dir.y * nib->half * 1e-3f;
                }

                piece[count++] = p;

                if (first && wrapped) {
                    memcpy(head, piece, count * sizeof *head);
                    heads = count;
                } else {
                    nib_run(nib, piece, count, false);
                }

                count = 0;
            } else {
                piece[0] = p;
                count = 1;
            }

            first = false;
            next_dash(&d);
        }

        d.left -= len - at;
        if (d.on) piece[count++] = *b;
    }

    if (first && d.on) {
        nib_run(nib, pts, n, closed);
        return;
    }

    if (!d.on) count = 0;

    if (count > 0 && heads > 0) {
        memcpy(piece + count, head + 1, (heads - 1) * sizeof *piece);
        count += heads - 1;
    } else if (heads > 0) {
        nib_run(nib, head, heads, false);
    }

    nib_run(nib, piece, count, false);
}

float gfx_stroke_reach(const struct gfx_stroke *s)
{
    float times = s->cap == GFX_CAP_SQUARE ? 1.4143f : 1.0f;

    if (s->join == GFX_JOIN_MITER) times = fmaxf(times, s->miter);

    return 0.5f * s->width * times;
}

int gfx_path_stroke_outline(struct gfx_path *p, const struct gfx_outline *o,
                            const struct gfx_stroke *s,
                            const struct gfx_matrix *m, uint64_t *work)
{
    struct nib nib = { .pen = { .p = p, .m = m, .work = work },
                       .half = 0.5f * s->width, .cap = s->cap,
                       .join = s->join, .miter = s->miter };
    struct gfx_point *piece = NULL;
    size_t longest = 0;
    float total = 0.0f, stray;

    if (!(s->width > 0.0f)) return GFX_OUTLINE_OK;

    /* The angle whose chord strays from the stroke's edge by the tolerance,
     * and at most a right angle. */
    stray = fminf(o->tolerance / nib.half, 0.29f);
    nib.step = 2.0f * (float)acos(1.0 - (double)stray);
    nib.step_cos = (float)cos((double)nib.step);

    for (size_t i = 0; i < s->dashes; i++) {
        if (!(s->dash[i] >= 0.0f)) {
            total = 0.0f;
            break;
        }

        total += s->dash[i];
    }

    if (total > 0.0f && total - total == 0.0f) {
        for (size_t r = 0; r < o->run_count; r++) {
            if (o->runs[r].count > longest) longest = o->runs[r].count;
        }

        piece = malloc((3 * longest + 8) * sizeof *piece);

        if (piece == NULL) return GFX_OUTLINE_MEMORY;
    }

    for (size_t r = 0; r < o->run_count; r++) {
        const struct gfx_run *run = &o->runs[r];
        const struct gfx_point *pts = &o->points[run->first];

        if (piece != NULL && run->count > 1) {
            nib_dashes(&nib, s, total, pts, run->count, run->closed, piece);
        } else {
            nib_run(&nib, pts, run->count, run->closed);
        }
    }

    free(piece);
    return nib.pen.why;
}

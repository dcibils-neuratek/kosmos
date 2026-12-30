/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Series Kit's core** (`series_core.h`, `docs/sysmonitor.md` S1):
 * numbers kept in rings at three steps, and drawn as the columns
 * `ui.history.draw` drew.
 *
 * **Why C.** A history is a loop over columns on every sample and every
 * repaint, and data the collector should never walk: `ui.history` was a
 * Lua table a sample and a `g:fill` from Lua a column - sixty a graph for a
 * minute, six hundred for ten. Here a sample is a few doubles written into
 * a ring, and a graph is one call that hands its rectangles to gfx.
 *
 * **Not vector code, on purpose.** `CLAUDE.md` asks for the vector unit
 * where a loop over pixels or samples can use it. Neither loop here is one:
 * a column is one rectangle a series, filled by gfx's own row loop, which
 * is already vectorised (`rows.c`); and a coarser column's mean and
 * highest are a sum and a comparison over a sample's handful of series,
 * once a pace. `sysmonitor.md` says so, and the host test holds the plain
 * loop.
 *
 * **The drawing is today's, exactly.** Every number below is the one
 * `ui.history.draw` computed in Lua - its floor divisions on integers, its
 * `math.floor(... + 0.5)` on doubles - so Monitor, Disk Monitor, Network
 * Monitor, GPU Monitor and LLM Monitor draw through this unchanged, and
 * `tools/test_series.c` holds it to that Lua run by Lua.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "seriesring.h"
#include "series_core.h"

/* One coarser step's open column: which one it is, and what fell in it. */
struct open_column {
    bool     open;          /* a sample has arrived for `bucket` */
    bool     started;       /* anything has, so `next` means something */
    uint64_t bucket;        /* the open column, as now / width */
    uint64_t next;          /* the bucket the next column written stands for */
};

struct series {
    struct series_ring *ring;
    uint32_t            n;
    struct open_column  col[SERIES_STEPS];

    /* [SERIES_STEPS][n] each: the open column's sums, highest, counts. */
    double             *sum;
    double             *high;
    uint32_t           *count;
};

static double gap(void)
{
    return __builtin_nan("");
}

static bool is_gap(double v)
{
    return v != v;
}

static size_t round64(size_t n)
{
    return (n + 63u) & ~(size_t)63u;
}

/* The producer's half, before the ring. */
static size_t keeper_bytes(uint32_t n)
{
    return round64(sizeof(struct series))
           + round64((size_t)SERIES_STEPS * n * (2 * sizeof(double) + sizeof(uint32_t)));
}

size_t series_size(const struct series_config *c)
{
    uint64_t ring;

    if (c == NULL) {
        return 0;
    }

    ring = series_ring_bytes(c->series, c->columns);

    if (ring == 0 || c->columns[0] == 0) {
        return 0;
    }

    return keeper_bytes(c->series) + (size_t)ring;
}

struct series *series_make(void *memory, const struct series_config *c)
{
    size_t bytes = series_size(c);
    struct series *s = memory;
    struct series_ring *r;
    uint8_t *at;
    uint64_t offset;
    unsigned k;

    if (bytes == 0 || memory == NULL || ((uintptr_t)memory & 7u) != 0) {
        return NULL;
    }

    memset(memory, 0, bytes);

    at = (uint8_t *)memory + round64(sizeof(struct series));
    s->n = c->series;
    s->sum = (double *)(void *)at;
    s->high = s->sum + (size_t)SERIES_STEPS * s->n;
    s->count = (uint32_t *)(void *)(s->high + (size_t)SERIES_STEPS * s->n);
    s->ring = r = (struct series_ring *)(void *)((uint8_t *)memory + keeper_bytes(s->n));

    r->magic = SERIES_RING_MAGIC;
    r->series = c->series;
    r->counter_hz = c->counter_hz;
    r->pace_counter_ticks = c->pace_counter_ticks;
    r->bytes = series_ring_bytes(c->series, c->columns);

    offset = series_ring_round(sizeof(struct series_ring)
                               + (uint64_t)c->series * sizeof(struct series_label));

    for (k = 0; k < SERIES_STEPS; k++) {
        struct series_step *st = &r->step[k];

        /* A coarser step without a counter to measure ten seconds by is
         * off: the door's rings, which keep only the pace. */
        st->columns = (k == 0 || c->counter_hz != 0) ? c->columns[k] : 0;
        st->width_counter_ticks = k == 0 ? 0
                                  : c->counter_hz * (k == 1 ? SERIES_TEN_SECONDS
                                                            : SERIES_SIXTY_SECONDS);
        st->flags = c->stacked ? SERIES_STEP_STACKED : 0;
        st->offset = offset;
        offset += series_ring_step_bytes(c->series, c->columns[k]);
    }

    return s;
}

struct series_ring *series_ring_of(struct series *s)
{
    return s->ring;
}

const struct series_ring *series_ring_of_c(const struct series *s)
{
    return s->ring;
}

void series_clear(struct series *s)
{
    unsigned k;

    for (k = 0; k < SERIES_STEPS; k++) {
        series_ring_publish(s->ring, k, 0);
        memset(&s->col[k], 0, sizeof s->col[k]);
    }
}

/* ---------------------------------------------------------- the producer */

/*
 * A column into step `k`: its `at`, and a mean and a highest a series -
 * NULL for both is a gap. Written into the slot, then published.
 */
static void write_column(struct series *s, unsigned k, uint64_t at,
                         const double *mean, const double *high)
{
    struct series_ring *r = s->ring;
    uint64_t written = __atomic_load_n(&r->step[k].written, __ATOMIC_RELAXED);
    uint32_t slot = (uint32_t)(written % series_ring_slots(r->step[k].columns));
    struct series_pair *p = series_ring_pairs(r, k, slot);
    uint32_t i;

    series_ring_begin();

    *series_ring_at(r, k, slot) = at;

    for (i = 0; i < s->n; i++) {
        p[i].mean = mean != NULL ? mean[i] : gap();
        p[i].high = high != NULL ? high[i] : gap();
    }

    series_ring_publish(r, k, written + 1);
}

/* The open column of step `k` written: each series' mean and highest, or a
 * gap for a series no sample in it answered. */
static void close_column(struct series *s, unsigned k)
{
    struct open_column *c = &s->col[k];
    double *sum = s->sum + (size_t)k * s->n;
    double *high = s->high + (size_t)k * s->n;
    uint32_t *count = s->count + (size_t)k * s->n;
    uint32_t i;

    for (i = 0; i < s->n; i++) {
        if (count[i] == 0) {
            sum[i] = high[i] = gap();
        } else {
            sum[i] = sum[i] / (double)count[i];
        }
    }

    write_column(s, k, c->bucket * s->ring->step[k].width_counter_ticks, sum, high);
    c->open = false;
    c->next = c->bucket + 1;
}

/* Gaps for every column from `next` to before `bucket` - only as many as
 * the ring holds, since any more would be written over at once. */
static void gaps_until(struct series *s, unsigned k, uint64_t bucket)
{
    struct open_column *c = &s->col[k];
    uint64_t columns = s->ring->step[k].columns;
    uint64_t from = c->next;

    if (bucket <= from) {
        return;
    }

    if (bucket - from > columns) {
        from = bucket - columns;
    }

    for (; from < bucket; from++) {
        write_column(s, k, from * s->ring->step[k].width_counter_ticks, NULL, NULL);
    }

    c->next = bucket;
}

static void open_column(struct series *s, unsigned k, uint64_t bucket)
{
    struct open_column *c = &s->col[k];
    uint32_t i;

    c->open = true;
    c->started = true;
    c->bucket = bucket;

    for (i = 0; i < s->n; i++) {
        s->sum[(size_t)k * s->n + i] = 0.0;
        s->high[(size_t)k * s->n + i] = gap();
        s->count[(size_t)k * s->n + i] = 0;
    }
}

/*
 * What a sample's highests are measured on: the values themselves, or for a
 * stacked ring each series with every series below it, up to the first gap
 * - where the stacked drawing stops - and gaps from there.
 */
static const double *tops(const struct series *s, const double *values, double *out)
{
    double total = 0;
    bool stopped = false;
    uint32_t i;

    if (!(s->ring->step[0].flags & SERIES_STEP_STACKED)) {
        return values;
    }

    for (i = 0; i < s->n; i++) {
        if (stopped || is_gap(values[i])) {
            stopped = true;
            out[i] = gap();
            continue;
        }
        total += values[i];
        out[i] = total;
    }

    return out;
}

static void accumulate(struct series *s, unsigned k, const double *values,
                       const double *highs)
{
    double *sum = s->sum + (size_t)k * s->n;
    double *high = s->high + (size_t)k * s->n;
    uint32_t *count = s->count + (size_t)k * s->n;
    uint32_t i;

    for (i = 0; i < s->n; i++) {
        double v = values[i];

        if (is_gap(v)) {
            continue;
        }

        sum[i] += v;
        count[i]++;

        if (!is_gap(highs[i]) && (is_gap(high[i]) || highs[i] > high[i])) {
            high[i] = highs[i];
        }
    }
}

/* Step `k` brought to `bucket`: the open column closed if it is over, the
 * columns since it as gaps. */
static void advance(struct series *s, unsigned k, uint64_t bucket)
{
    struct open_column *c = &s->col[k];

    if (c->open && bucket > c->bucket) {
        close_column(s, k);
    }

    if (c->started && !c->open) {
        gaps_until(s, k, bucket);
    }
}

void series_push(struct series *s, const double *values, uint64_t now)
{
    double stack[SERIES_MAX];
    const double *highs = tops(s, values, stack);
    unsigned k;

    write_column(s, 0, now, values, highs);

    for (k = 1; k < SERIES_STEPS; k++) {
        uint64_t width = s->ring->step[k].width_counter_ticks;
        struct open_column *c = &s->col[k];
        uint64_t bucket;

        if (s->ring->step[k].columns == 0 || width == 0) {
            continue;
        }

        bucket = now / width;

        /* A counter that went back - a sample stamped out of order - is
         * counted in the open column rather than reopening a closed one. */
        if (c->open && bucket < c->bucket) {
            bucket = c->bucket;
        }

        advance(s, k, bucket);

        if (!c->open) {
            if (c->started && bucket < c->next) {
                bucket = c->next;
            }
            open_column(s, k, bucket);
        }

        accumulate(s, k, values, highs);
    }
}

void series_tick(struct series *s, uint64_t now)
{
    unsigned k;

    for (k = 1; k < SERIES_STEPS; k++) {
        uint64_t width = s->ring->step[k].width_counter_ticks;

        if (s->ring->step[k].columns == 0 || width == 0) {
            continue;
        }

        advance(s, k, now / width);
    }
}

/* ------------------------------------------------------------ the reader */

double series_most(const struct series *s, unsigned k, uint64_t upto, uint64_t count)
{
    struct series_pair pairs[SERIES_MAX];
    double most = 0;
    uint64_t i;

    if (k >= SERIES_STEPS) {
        return 0;
    }

    for (i = 0; i < count; i++) {
        uint32_t j;

        if (upto + i < count
            || !series_ring_copy(s->ring, k, upto - count + i, pairs, NULL)) {
            continue;
        }

        for (j = 0; j < s->n; j++) {
            if (is_gap(pairs[j].high)) {
                break;
            }
            if (pairs[j].high > most) {
                most = pairs[j].high;
            }
        }
    }

    return most;
}

/* ------------------------------------------------------------ the drawing */

/*
 * **Lua's `//` on integers**: the floor, where C's `/` truncates. A column
 * left of the box - a history longer than its `columns` - has a negative
 * slot, and the two differ exactly there.
 */
static long floor_div(long a, long b)
{
    long q = a / b;

    if ((a % b != 0) && ((a < 0) != (b < 0))) {
        q--;
    }

    return q;
}

/*
 * **`math.floor` of a double**, as a long. Without libm - the door is
 * freestanding - and clamped at 2^52, past which every rectangle is off
 * every surface anyway and a long would overflow where Lua's float did not.
 */
static long floor_d(double d)
{
    const double big = 4503599627370496.0;
    long t;

    if (d != d) {
        return 0;
    }
    if (d >= big) {
        return (long)big;
    }
    if (d <= -big) {
        return -(long)big;
    }

    t = (long)d;

    if ((double)t > d) {
        t--;
    }

    return t;
}

/* `paint.scale`'s `px`: points to pixels, to the nearest. */
static long px(long v, double pct)
{
    return floor_d((double)v * pct / 100.0 + 0.5);
}

/*
 * One rectangle, as `gc:fill` and then `paint.lua` would have drawn it:
 * clipped to the view in force, a rectangle wholly outside it not drawn at
 * all, then scaled by its two edges so neighbours still meet.
 */
static void emit(const struct series_place *p, series_fill_fn fill, void *ctx,
                 long x, long y, long w, long h, uint32_t colour)
{
    long x0 = x, y0 = y, x1 = x + w, y1 = y + h;

    if (p != NULL) {
        if (x0 < p->cx) { x0 = p->cx; }
        if (y0 < p->cy) { y0 = p->cy; }
        if (x1 > p->cx + p->cw) { x1 = p->cx + p->cw; }
        if (y1 > p->cy + p->ch) { y1 = p->cy + p->ch; }
    }

    if (x1 <= x0 || y1 <= y0) {
        return;
    }

    if (p != NULL && p->pct > 0 && p->pct != 100) {
        long sx = px(x0, p->pct), sy = px(y0, p->pct);

        fill(ctx, sx, sy, px(x1, p->pct) - sx, px(y1, p->pct) - sy, colour);
        return;
    }

    fill(ctx, x0, y0, x1 - x0, y1 - y0, colour);
}

/* A mirrored half's height for `v`, as the bars' own arithmetic has it. */
static long extent(double v, long half, double most)
{
    long e;

    if (is_gap(v) || !(most > 0)) {
        return 0;
    }

    e = floor_d((double)half * v / most + 0.5);

    return e > half ? half : (e < 0 ? 0 : e);
}

static uint32_t colour_of(const struct series_look *look, uint32_t k)
{
    /* A colour not given was `nil` to `g:fill`, and `paint.lua` paints a
     * fill with no colour opaque black. */
    return k < look->ncolours ? look->colours[k] : 0xff000000u;
}

/* A column's series added up as far as the first gap, or NaN for a gap. */
static double total_of(const struct series_pair *pairs, uint32_t n)
{
    double total = 0;
    uint32_t k;

    for (k = 0; k < n && !is_gap(pairs[k].mean); k++) {
        total += pairs[k].mean;
    }

    return k > 0 ? total : gap();
}

double series_busiest(const struct series *s, unsigned k, uint64_t from, uint64_t to,
                      uint64_t *at)
{
    struct series_pair pairs[SERIES_MAX];
    double most = gap();

    for (; from < to; from++) {
        double v;

        if (!series_ring_copy(s->ring, k, from, pairs, NULL)) {
            continue;
        }

        v = total_of(pairs, s->n);
        if (!is_gap(v) && (is_gap(most) || v >= most)) {
            most = v;
            *at = from;
        }
    }

    return most;
}

/* The box and the clip in the surface's pixels, and where to paint. */
struct canvas {
    long x0, y0, x1, y1;            /* the box */
    long cx0, cy0, cx1, cy1;        /* the clip, inside the box */
    double unit;                    /* pixels to a point */
    series_fill_fn fill;
    void *ctx;
};

static long larger(long a, long b)  { return a > b ? a : b; }
static long smaller(long a, long b) { return a < b ? a : b; }

static struct canvas canvas_of(long x, long y, long w, long h,
                               const struct series_place *p, series_fill_fn fill, void *ctx)
{
    double pct = p != NULL && p->pct > 0 ? p->pct : 100;
    struct canvas c = { px(x, pct), px(y, pct), px(x + w, pct), px(y + h, pct),
                        0, 0, 0, 0, pct / 100.0, fill, ctx };

    c.cx0 = c.x0;
    c.cy0 = c.y0;
    c.cx1 = c.x1;
    c.cy1 = c.y1;

    if (p != NULL) {
        c.cx0 = larger(c.x0, px(p->cx, pct));
        c.cy0 = larger(c.y0, px(p->cy, pct));
        c.cx1 = smaller(c.x1, px(p->cx + p->cw, pct));
        c.cy1 = smaller(c.y1, px(p->cy + p->ch, pct));
    }

    return c;
}

/* A rectangle from one corner to another, inside the canvas's clip. */
static void paint(const struct canvas *c, long x0, long y0, long x1, long y1, uint32_t colour)
{
    x0 = larger(x0, c->cx0);
    y0 = larger(y0, c->cy0);
    x1 = smaller(x1, c->cx1);
    y1 = smaller(y1, c->cy1);

    if (x1 > x0 && y1 > y0) {
        c->fill(c->ctx, x0, y0, x1 - x0, y1 - y0, colour);
    }
}

/* How much of the pixel row `row` lies between `from` and `to`, 0 to 1. */
static double covered(long row, double from, double to)
{
    double a = from > (double)row ? from : (double)row;
    double b = to < (double)row + 1 ? to : (double)row + 1;

    return b > a ? b - a : 0;
}

/* `line` and `under` over `ground` by their shares of a pixel. */
static uint32_t mixed(uint32_t ground, uint32_t line, double lines,
                      uint32_t under, double unders)
{
    double rest = 1 - lines - unders;
    uint32_t out = 0xff000000u;
    int shift;

    for (shift = 0; shift < 24; shift += 8) {
        double v = (double)((ground >> shift) & 0xff) * rest
                   + (double)((line >> shift) & 0xff) * lines
                   + (double)((under >> shift) & 0xff) * unders;
        long n = (long)(v + 0.5);

        out |= (uint32_t)(n < 0 ? 0 : n > 255 ? 255 : n) << shift;
    }

    return out;
}

#define ACROSS 4                    /* places looked at across a pixel */
#define LINE_HALF 0.75              /* half a line's width, in points */

/* One line of a filled graph: which series, and how it stands in the box. */
struct filled {
    const struct series *s;
    const struct series_look *look;
    uint32_t k;                     /* the series; `s->n` adds them all up */
    double floor, reach;            /* the floor's row, and the rows to `most` */
    int up;                         /* 1 above the floor, -1 below it */
    uint64_t held;                  /* the column `row` was last read for */
    double row[2];                  /* that column's row and the next one's */
};

/* The row of the column at `slot` from the left, or NaN for a gap. */
static double row_at(const struct filled *f, uint64_t slot)
{
    const struct series_look *look = f->look;
    struct series_pair pairs[SERIES_MAX];
    uint64_t from_end = (uint64_t)look->columns - slot;
    double v;

    if (from_end > look->count || from_end > look->upto
        || !series_ring_copy(f->s->ring, look->step, look->upto - from_end, pairs, NULL)) {
        return gap();
    }

    v = f->k < f->s->n ? pairs[f->k].mean : total_of(pairs, f->s->n);
    if (is_gap(v)) {
        return v;
    }

    v = v / look->most;
    v = v < 0 ? 0 : v > 1 ? 1 : v;
    return f->floor - f->up * v * f->reach;
}

/* The line's rows at `x` pixels into the box, a pixel's place across it. */
static bool line_at(struct filled *f, const struct canvas *c, double x,
                    double *from, double *to)
{
    double wide = (double)(c->x1 - c->x0) / (double)(f->look->columns - 1);
    double half = LINE_HALF * c->unit;
    uint64_t slot = (uint64_t)(x / wide);
    double y, rise, thick, top, bottom;

    if (slot != f->held) {
        f->held = slot;
        f->row[0] = row_at(f, slot);
        f->row[1] = row_at(f, slot + 1);
    }

    if (is_gap(f->row[0]) || is_gap(f->row[1])) {
        return false;
    }

    y = f->row[0] + (f->row[1] - f->row[0]) * (x / wide - (double)slot);
    top = f->row[0] < f->row[1] ? f->row[0] : f->row[1];
    bottom = f->row[0] < f->row[1] ? f->row[1] : f->row[0];

    /* A steep line crosses more rows; the length is close without a root. */
    rise = (bottom - top) / wide;
    thick = half * (rise > 1 ? rise + 0.4 : 1 + 0.4 * rise);

    *from = y - thick > top - half ? y - thick : top - half;
    *to = y + thick < bottom + half ? y + thick : bottom + half;
    return true;
}

/* A line and what lies between it and its floor, a pixel column at a time. */
static void draw_filled(const struct canvas *c, struct filled *f,
                        uint32_t line, uint32_t under)
{
    long x;

    f->held = (uint64_t)-1;

    for (x = c->cx0; x < c->cx1; x++) {
        double from[ACROSS], to[ACROSS];
        double high = 0, low = 0;
        long first, last, row;
        int i, n = 0;

        for (i = 0; i < ACROSS; i++) {
            double at = (double)(x - c->x0) + (i + 0.5) / ACROSS;

            if (!line_at(f, c, at, &from[n], &to[n])) {
                continue;
            }
            if (n == 0 || from[n] < high) { high = from[n]; }
            if (n == 0 || to[n] > low) { low = to[n]; }
            n++;
        }

        if (n == 0) {
            continue;
        }

        first = floor_d(high);
        last = -floor_d(-low);

        for (row = larger(first, c->cy0); row < last && row < c->cy1; row++) {
            double lines = 0, unders = 0;

            for (i = 0; i < n; i++) {
                lines += covered(row, from[i], to[i]);
                unders += f->up > 0 ? covered(row, to[i], f->floor)
                                    : covered(row, f->floor, from[i]);
            }

            paint(c, x, row, x + 1, row + 1,
                  mixed(f->look->ground, line, lines / ACROSS, under, unders / ACROSS));
        }

        if (n == ACROSS && f->up > 0) {
            paint(c, x, last, x + 1, floor_d(f->floor + 0.5), under);
        } else if (n == ACROSS) {
            paint(c, x, floor_d(f->floor + 0.5), x + 1, first, under);
        }
    }
}

static uint32_t fill_of(const struct series_look *look, uint32_t k)
{
    return look->fills != NULL && k < look->ncolours ? look->fills[k] : colour_of(look, k);
}

static void draw_area(const struct series *s, const struct canvas *c,
                      const struct series_look *look)
{
    double h = (double)(c->y1 - c->y0);
    struct filled f = { .s = s, .look = look, .k = s->n,
                        .floor = (double)c->y1, .reach = h * 0.98, .up = 1 };

    if (look->columns < 2) {
        return;
    }

    if (look->mode == SERIES_AREA) {
        draw_filled(c, &f, colour_of(look, 0), fill_of(look, 0));
        return;
    }

    f.floor = (double)c->y0 + h / 2;
    f.reach = h * 0.48;

    /* The first last, so that it is the one seen where both are nought. */
    for (f.k = s->n > 1 ? 2 : 1; f.k-- > 0;) {
        f.up = f.k == 0 ? 1 : -1;
        draw_filled(c, &f, colour_of(look, f.k), fill_of(look, f.k));
    }
}

/*
 * Bars three quarters of their place wide. The newest is in the series'
 * colour and the older ones in its fill. A bar covers the same columns for
 * as long as it is shown: column `n` is always in bar `n / per`.
 */
static void draw_histogram(const struct series *s, const struct canvas *c,
                           const struct series_look *look)
{
    uint64_t per = look->per > 0 ? look->per : 1;
    long bars = look->columns / (long)per;
    double wide, h = (double)(c->y1 - c->y0);
    uint64_t newest, start = look->upto - smaller((long)look->count, (long)look->upto);
    long bar, thick;

    if (bars < 1 || look->upto == 0 || !(look->most > look->least)) {
        return;
    }

    newest = (look->upto - 1) / per;
    wide = (double)(c->x1 - c->x0) / (double)bars;
    thick = larger(1, floor_d(wide * 0.76 + 0.5));

    for (bar = 0; bar < bars; bar++) {
        uint64_t back = (uint64_t)(bars - 1 - bar), from, to, at;
        long x = c->x0 + floor_d(((double)bar + 0.12) * wide + 0.5);
        double v;
        long tall;

        if (back > newest) {
            continue;
        }

        from = (newest - back) * per;
        to = from + per < look->upto ? from + per : look->upto;
        v = series_busiest(s, look->step, from > start ? from : start, to, &at);

        if (is_gap(v) || v <= look->least) {
            continue;
        }

        v = (v - look->least) / (look->most - look->least);
        tall = larger(1, floor_d(h * (v > 1 ? 1 : v) + 0.5));
        paint(c, x, c->y1 - tall, x + thick, c->y1,
              back == 0 ? colour_of(look, 0) : fill_of(look, 0));
    }
}

void series_draw(const struct series *s, long x, long y, long w, long h,
                 const struct series_look *look, const struct series_place *place,
                 series_fill_fn fill, void *ctx)
{
    struct series_pair pairs[SERIES_MAX];
    long inner = h - 4;
    long base = y + h - 2;
    long half = floor_div(inner, 2);
    long centre = y + 2 + half;
    long prev_row[SERIES_MAX];
    bool prev_seen[SERIES_MAX];
    uint64_t i;
    uint32_t k;

    if (look->columns <= 0 || look->step >= SERIES_STEPS || fill == NULL) {
        return;
    }

    /* `if most <= 0 then return most end`: a scale of nothing draws none. */
    if (look->mode != SERIES_STACKED && !(look->most > 0)) {
        return;
    }

    if (look->mode >= SERIES_AREA) {
        struct canvas c = canvas_of(x, y, w, h, place, fill, ctx);

        if (look->mode == SERIES_HISTOGRAM) {
            draw_histogram(s, &c, look);
        } else {
            draw_area(s, &c, look);
        }
        return;
    }

    for (k = 0; k < s->n; k++) {
        prev_seen[k] = false;
    }

    for (i = 0; i < look->count; i++) {
        long slot = look->columns - (long)look->count + (long)i;
        long x0 = x + 2 + floor_div(slot * (w - 4), look->columns);
        long x1 = x + 2 + floor_div((slot + 1) * (w - 4), look->columns);
        long cw = x1 - x0 - 1 > 1 ? x1 - x0 - 1 : 1;

        if (look->upto + i < look->count
            || !series_ring_copy(s->ring, look->step, look->upto - look->count + i,
                                 pairs, NULL)) {
            for (k = 0; k < s->n; k++) {
                prev_seen[k] = false;
            }
            continue;
        }

        if (look->mode == SERIES_MIRRORED) {
            /* `s[1] or 0`: a gap is nothing either way. */
            double in = s->n > 0 && !is_gap(pairs[0].mean) ? pairs[0].mean : 0;
            double out = s->n > 1 && !is_gap(pairs[1].mean) ? pairs[1].mean : 0;
            long up = floor_d((double)half * in / look->most + 0.5);
            long down = floor_d((double)half * out / look->most + 0.5);

            if (up > half) { up = half; }
            if (down > half) { down = half; }

            if (up > 0) {
                emit(place, fill, ctx, x0, centre - up, cw, up, colour_of(look, 0));
            }
            if (down > 0) {
                emit(place, fill, ctx, x0, centre + 1, cw, down, colour_of(look, 1));
            }

            if (look->peaks) {
                long hu = s->n > 0 ? extent(pairs[0].high, half, look->most) : 0;
                long hd = s->n > 1 ? extent(pairs[1].high, half, look->most) : 0;

                if (hu > up) {
                    emit(place, fill, ctx, x0, centre - hu, cw, hu - up < 2 ? hu - up : 2,
                         colour_of(look, 0));
                }
                if (hd > down) {
                    long t = hd - down < 2 ? hd - down : 2;

                    emit(place, fill, ctx, x0, centre + 1 + hd - t, cw, t, colour_of(look, 1));
                }
            }
        } else if (look->mode == SERIES_LINE) {
            /*
             * **A line a series**, new in S1: a point a column at its share
             * of `most`, a pixel tall across the column, and a pixel wide
             * from the last column's point to this one's, so a series reads
             * as one stepped line. A gap breaks it.
             */
            for (k = 0; k < s->n; k++) {
                double v = pairs[k].mean;
                long level, row;

                if (is_gap(v) || inner <= 0) {
                    prev_seen[k] = false;
                    continue;
                }

                level = floor_d((double)(inner - 1) * v / look->most + 0.5);
                if (level < 0) { level = 0; }
                if (level > inner - 1) { level = inner - 1; }
                row = base - 1 - level;

                emit(place, fill, ctx, x0, row, cw, 1, colour_of(look, k));

                /* The highest a pixel's dash over the mean, where it stands
                 * above it - drawn first of the column's marks after the
                 * mean, so the line's joins stay the mean's. */
                if (look->peaks && !is_gap(pairs[k].high)) {
                    long top = floor_d((double)(inner - 1) * pairs[k].high / look->most + 0.5);

                    if (top > inner - 1) { top = inner - 1; }
                    if (top > level) {
                        emit(place, fill, ctx, x0, base - 1 - top, cw, 1, colour_of(look, k));
                    }
                }

                if (prev_seen[k] && prev_row[k] != row) {
                    long top = prev_row[k] < row ? prev_row[k] : row;
                    long bottom = prev_row[k] < row ? row : prev_row[k];

                    emit(place, fill, ctx, x0, top, 1, bottom - top + 1, colour_of(look, k));
                }

                prev_row[k] = row;
                prev_seen[k] = true;
            }
        } else {
            /* Stacked: each series on the one below it, up from the floor,
             * as far as the first gap - `ipairs` stopped at the first nil. */
            long at = base;
            uint32_t top = 0;

            for (k = 0; k < s->n; k++) {
                double v = pairs[k].mean;
                long part;

                if (is_gap(v)) {
                    break;
                }

                part = floor_d((double)inner * v / 100.0);
                top = k + 1;

                if (part > 0) {
                    emit(place, fill, ctx, x0, at - part, cw, part, colour_of(look, k));
                    at = at - part;
                }
            }

            /* The stack's busiest moment over the column, in the top
             * series' colour, where it stands above the bars. */
            if (look->peaks && top > 0
                && (s->ring->step[look->step].flags & SERIES_STEP_STACKED)
                && !is_gap(pairs[top - 1].high)) {
                double hv = pairs[top - 1].high > 100.0 ? 100.0 : pairs[top - 1].high;
                long peak = base - floor_d((double)inner * hv / 100.0);

                if (peak < at) {
                    emit(place, fill, ctx, x0, peak, cw, at - peak < 2 ? at - peak : 2,
                         colour_of(look, top - 1));
                }
            }
        }
    }
}

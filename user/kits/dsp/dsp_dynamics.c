/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The DSP Kit's dynamics (`dsp.h`): a compressor and a look-ahead limiter.
 *
 * Both are three passes over a block, and only the middle one is a
 * recursion:
 *
 *   1. each frame's level, the louder side's magnitude - two frames a
 *      vector, their left sides and their right sides compared at once;
 *   2. the gain each frame is given, which depends on the frame before it,
 *      so it is a scalar loop, shared by both paths;
 *   3. the gain applied to both sides, a frame a vector.
 *
 * So the `_scalar` twins differ only in passes 1 and 3, and the host test
 * holds them to the bit.
 */
#include <math.h>
#include <string.h>

#include "dsp.h"
#include "dsp_lanes.h"

static double clamp(double v, double lo, double hi)
{
    if (!(v == v)) return lo;
    return v < lo ? lo : v > hi ? hi : v;
}

static double coefficient(double ms, uint32_t rate)
{
    return exp(-1.0 / (ms * 0.001 * (double)rate));
}

/* ------------------------------------------------------------ pass 1 */

static void levels_scalar(const double *x, double *level, unsigned n)
{
    for (unsigned i = 0; i < n; i++) {
        double al = fabs(x[2u * i]), ar = fabs(x[2u * i + 1u]);

        level[i] = al > ar ? al : ar;
    }
}

static void levels(const double *x, double *level, unsigned n)
{
    unsigned i = 0;

    for (; i + 2u <= n; i += 2u) {
        v2d f0 = lanes_abs(lanes_load(x + 2u * i));
        v2d f1 = lanes_abs(lanes_load(x + 2u * i + 2u));
        v2d left = __builtin_shufflevector(f0, f1, 0, 2);
        v2d right = __builtin_shufflevector(f0, f1, 1, 3);

        lanes_store(level + i, lanes_max(left, right));
    }

    levels_scalar(x + 2u * i, level + i, n - i);
}

/* ------------------------------------------------------------ pass 3 */

static void apply_scalar(double *x, const double *gain, unsigned n)
{
    for (unsigned i = 0; i < n; i++) {
        x[2u * i] *= gain[i];
        x[2u * i + 1u] *= gain[i];
    }
}

static void apply(double *x, const double *gain, unsigned n)
{
    for (unsigned i = 0; i < n; i++) {
        lanes_store(x + 2u * i, lanes_load(x + 2u * i) * lanes_splat(gain[i]));
    }
}

/* ------------------------------------------------------------ compressor */

void dsp_compressor_init(struct dsp_compressor *c, uint32_t rate)
{
    struct dsp_compressor_params p = {
        .threshold_db = -18, .ratio = 4, .knee_db = 6,
        .attack_ms = 5, .release_ms = 120, .makeup_db = 0,
    };

    memset(c, 0, sizeof *c);
    c->rate = rate ? rate : 48000;
    dsp_compressor_set(c, &p);
}

void dsp_compressor_set(struct dsp_compressor *c, const struct dsp_compressor_params *p)
{
    c->p.threshold_db = clamp(p->threshold_db, -60, 0);
    c->p.ratio = clamp(p->ratio, 1, 50);
    c->p.knee_db = clamp(p->knee_db, 0, 24);
    c->p.attack_ms = clamp(p->attack_ms, 0.05, 500);
    c->p.release_ms = clamp(p->release_ms, 1, 5000);
    c->p.makeup_db = clamp(p->makeup_db, -24, 36);
    c->attack = coefficient(c->p.attack_ms, c->rate);
    c->release = coefficient(c->p.release_ms, c->rate);
}

/* Giannoulis, Massberg and Reiss, equation 4: the soft knee. */
double dsp_compressor_curve(const struct dsp_compressor_params *p, double x)
{
    double t = p->threshold_db, r = p->ratio, w = p->knee_db;
    double over = x - t;

    if (2 * over < -w) return x;

    if (w > 0 && 2 * fabs(over) <= w) {
        double d = over + w / 2;

        return x + (1 / r - 1) * d * d / (2 * w);
    }

    return t + over / r;
}

/* Pass 2: `gain` holds the levels on the way in and the gains on the way out. */
static void compressor_gains(struct dsp_compressor *c, double *gain, unsigned n)
{
    double gs = c->reduction_db, att = c->attack, rel = c->release;
    double makeup = c->p.makeup_db;

    for (unsigned i = 0; i < n; i++) {
        double level = gain[i];
        double xdb = level > 1e-12 ? 20.0 * log10(level) : -240.0;
        double gc = dsp_compressor_curve(&c->p, xdb) - xdb;

        gs = gc < gs ? att * gs + (1 - att) * gc : rel * gs + (1 - rel) * gc;
        gain[i] = pow(10.0, (gs + makeup) / 20.0);
    }

    if (gs > -1e-9) gs = 0;     /* at rest is at rest, not 1e-300 dB below it */
    c->reduction_db = gs;
}

void dsp_compressor_process_scalar(struct dsp_compressor *c, double *x, unsigned frames)
{
    while (frames > 0) {
        unsigned n = frames < DSP_BLOCK ? frames : DSP_BLOCK;

        levels_scalar(x, c->gain, n);
        compressor_gains(c, c->gain, n);
        apply_scalar(x, c->gain, n);
        x += 2u * n;
        frames -= n;
    }
}

void dsp_compressor_process(struct dsp_compressor *c, double *x, unsigned frames)
{
    while (frames > 0) {
        unsigned n = frames < DSP_BLOCK ? frames : DSP_BLOCK;

        levels(x, c->gain, n);
        compressor_gains(c, c->gain, n);
        apply(x, c->gain, n);
        x += 2u * n;
        frames -= n;
    }
}

/* ------------------------------------------------------------ limiter */

#define DQ_ROOM (DSP_LIMIT_LOOK_MOST + 2u)

static void limiter_reset(struct dsp_limiter *l)
{
    memset(l->hist, 0, sizeof l->hist);
    l->dq_head = l->dq_count = 0;

    for (unsigned i = 0; i <= DSP_LIMIT_LOOK_MOST; i++) l->box[i] = 1.0;

    l->box_at = 0;
    l->held = 1.0;
    l->least = 1.0;
    l->clamped = 0;
}

void dsp_limiter_init(struct dsp_limiter *l, uint32_t rate)
{
    struct dsp_limiter_params p = { .ceiling_db = -1, .release_ms = 50, .lookahead_ms = 1.5 };

    memset(l, 0, sizeof *l);
    l->rate = rate ? rate : 48000;
    l->look = 0;
    dsp_limiter_set(l, &p);
}

/* A new look-ahead is a new window: what was held is let go, once. */
void dsp_limiter_set(struct dsp_limiter *l, const struct dsp_limiter_params *p)
{
    l->p.ceiling_db = clamp(p->ceiling_db, -24, 0);
    l->p.release_ms = clamp(p->release_ms, 1, 2000);
    l->p.lookahead_ms = clamp(p->lookahead_ms, 0.1, 5);
    l->ceiling = pow(10.0, l->p.ceiling_db / 20.0);
    l->release = coefficient(l->p.release_ms, l->rate);

    double frames = floor(l->p.lookahead_ms * 0.001 * (double)l->rate + 0.5);
    unsigned look = frames < 1 ? 1u : frames > DSP_LIMIT_LOOK_MOST ? DSP_LIMIT_LOOK_MOST
                                                                   : (unsigned)frames;

    if (look != l->look) {
        l->look = look;
        limiter_reset(l);
    }
}

unsigned dsp_limiter_latency(const struct dsp_limiter *l)
{
    return l->look;
}

/* What each frame asks for: the ceiling over its level, or unity. */
static void wants_scalar(struct dsp_limiter *l, unsigned n)
{
    double ceiling = l->ceiling;

    for (unsigned i = 0; i < n; i++) {
        double level = l->want[i];

        l->want[i] = level > ceiling ? ceiling / level : 1.0;
    }
}

static void wants(struct dsp_limiter *l, unsigned n)
{
    const v2d ceiling = lanes_splat(l->ceiling), one = lanes_splat(1.0);
    unsigned i = 0;

    for (; i + 2u <= n; i += 2u) {
        v2d level = lanes_load(l->want + i);
        v2u over = (v2u)(level > ceiling);
        v2d asks = ceiling / level;

        lanes_store(l->want + i, (v2d)(((v2u)asks & over) | ((v2u)one & ~over)));
    }

    for (; i < n; i++) {
        double level = l->want[i];

        l->want[i] = level > l->ceiling ? l->ceiling / level : 1.0;
    }
}

/*
 * Pass 2: the least that any frame in the window [k - look, k] asks for,
 * from a queue whose values rise from its head; released towards it and
 * never past it; and averaged over the last look + 1 of those.
 */
static void limiter_gains(struct dsp_limiter *l, unsigned n)
{
    unsigned look = l->look, span = look + 1u;
    double held = l->held, release = l->release, least = 1.0;
    double sum = 0;

    for (unsigned j = 0; j < span; j++) sum += l->box[j];

    for (unsigned i = 0; i < n; i++) {
        uint64_t k = l->frame++;
        double t = l->want[i];

        while (l->dq_count > 0 &&
               l->dq_value[(l->dq_head + l->dq_count - 1u) % DQ_ROOM] >= t) {
            l->dq_count--;
        }

        unsigned back = (l->dq_head + l->dq_count) % DQ_ROOM;

        l->dq_value[back] = t;
        l->dq_at[back] = k;
        l->dq_count++;

        while (l->dq_at[l->dq_head] + look < k) {
            l->dq_head = (l->dq_head + 1u) % DQ_ROOM;
            l->dq_count--;
        }

        double m = l->dq_value[l->dq_head];

        held = m < held ? m : m + (held - m) * release;

        sum -= l->box[l->box_at];
        l->box[l->box_at] = held;
        sum += held;

        if (++l->box_at >= span) l->box_at = 0;

        double g = sum / (double)span;

        l->gain[i] = g;
        if (g < least) least = g;
    }

    l->held = held;
    l->least = least;
}

/* More than a rounding over the ceiling: a millionth of a decibel. */
#define CLAMP_SLACK 1.0000001

static void limit_scalar(struct dsp_limiter *l, double *x, unsigned n)
{
    double c = l->ceiling, slack = l->ceiling * CLAMP_SLACK;
    const double *h = l->hist;
    uint64_t clamped = 0;

    for (unsigned i = 0; i < n; i++) {
        for (unsigned ch = 0; ch < 2u; ch++) {
            double y = h[2u * i + ch] * l->gain[i];

            if (fabs(y) > slack) clamped++;

            y = y < c ? y : c;
            y = y > -c ? y : -c;
            x[2u * i + ch] = y;
        }
    }

    l->clamped += clamped;
}

static void limit(struct dsp_limiter *l, double *x, unsigned n)
{
    const v2d c = lanes_splat(l->ceiling), nc = lanes_splat(-l->ceiling);
    const v2d slack = lanes_splat(l->ceiling * CLAMP_SLACK);
    v2l clamped = { 0, 0 };

    for (unsigned i = 0; i < n; i++) {
        v2d y = lanes_load(l->hist + 2u * i) * lanes_splat(l->gain[i]);

        clamped -= (v2l)(lanes_abs(y) > slack);    /* a true lane is -1 */
        y = lanes_min(y, c);
        y = lanes_max(y, nc);
        lanes_store(x + 2u * i, y);
    }

    l->clamped += (uint64_t)(clamped[0] + clamped[1]);
}

static void limiter_block(struct dsp_limiter *l, double *x, unsigned n, bool scalar)
{
    unsigned look = l->look;

    /* The block joins what is held back, and its levels are taken. */
    memcpy(l->hist + 2u * look, x, 2u * n * sizeof(double));

    if (scalar) {
        levels_scalar(x, l->want, n);
        wants_scalar(l, n);
    } else {
        levels(x, l->want, n);
        wants(l, n);
    }

    limiter_gains(l, n);

    if (scalar) limit_scalar(l, x, n);
    else limit(l, x, n);

    /* The last `look` frames are held back for the next block. */
    memmove(l->hist, l->hist + 2u * n, 2u * look * sizeof(double));
}

void dsp_limiter_process_scalar(struct dsp_limiter *l, double *x, unsigned frames)
{
    while (frames > 0) {
        unsigned n = frames < DSP_BLOCK ? frames : DSP_BLOCK;

        limiter_block(l, x, n, true);
        x += 2u * n;
        frames -= n;
    }
}

void dsp_limiter_process(struct dsp_limiter *l, double *x, unsigned frames)
{
    while (frames > 0) {
        unsigned n = frames < DSP_BLOCK ? frames : DSP_BLOCK;

        limiter_block(l, x, n, false);
        x += 2u * n;
        frames -= n;
    }
}

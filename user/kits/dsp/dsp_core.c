/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The DSP Kit's plain pieces (`dsp.h`): decibels, the mix's samples to
 * doubles and back, a mix node's sum, a gain and a meter.
 *
 * Each vector loop takes one stereo frame a lane pair, `{ left, right }`,
 * or two samples of a flat run; the `_scalar` twin beside it is the
 * reference `tools/test_dsp.c` holds it to, to the bit.
 */
#include <math.h>
#include <string.h>

#include "dsp.h"
#include "dsp_lanes.h"

/* ------------------------------------------------------------ decibels */

double dsp_db_to_gain(double db)
{
    return pow(10.0, db / 20.0);
}

double dsp_gain_to_db(double gain)
{
    return gain > 1e-12 ? 20.0 * log10(gain) : -240.0;
}

/* ------------------------------------------------------------ the mix's samples */

#define S32_SCALE   2147483648.0                /* 2^31: full scale */
#define S32_INV     (1.0 / 2147483648.0)
#define S32_HIGH    2147483647.0
#define S32_LOW     (-2147483648.0)

/*
 * Rounding to the nearest, ties to even, without a call: 1.5 * 2^52 added
 * and taken away leaves no bits below the unit, and the default rounding
 * mode decided which way. Exact for |v| < 2^51, and v is held to 2^31.
 */
#define ROUNDER     6755399441055744.0

static inline int32_t to_s32(double v)
{
    v = v * S32_SCALE;

    if (!(v == v)) v = 0;                       /* NaN: silence */
    if (v > S32_HIGH) v = S32_HIGH;
    if (v < S32_LOW) v = S32_LOW;

    v = (v + ROUNDER) - ROUNDER;
    return (int32_t)v;
}

void dsp_from_s32_scalar(double *out, const int32_t *in, unsigned samples)
{
    for (unsigned i = 0; i < samples; i++) out[i] = (double)in[i] * S32_INV;
}

void dsp_to_s32_scalar(int32_t *out, const double *in, unsigned samples)
{
    for (unsigned i = 0; i < samples; i++) out[i] = to_s32(in[i]);
}

void dsp_mix_add_scalar(double *acc, const double *x, double gain, unsigned samples)
{
    for (unsigned i = 0; i < samples; i++) acc[i] += x[i] * gain;
}

void dsp_from_s32(double *out, const int32_t *in, unsigned samples)
{
    const v2d inv = lanes_splat(S32_INV);
    unsigned i = 0;

    for (; i + 2u <= samples; i += 2u) {
        v2i s;

        __builtin_memcpy(&s, in + i, sizeof s);
        lanes_store(out + i, __builtin_convertvector(s, v2d) * inv);
    }

    for (; i < samples; i++) out[i] = (double)in[i] * S32_INV;
}

void dsp_to_s32(int32_t *out, const double *in, unsigned samples)
{
    const v2d scale = lanes_splat(S32_SCALE);
    const v2d high = lanes_splat(S32_HIGH), low = lanes_splat(S32_LOW);
    const v2d rounder = lanes_splat(ROUNDER);
    unsigned i = 0;

    for (; i + 2u <= samples; i += 2u) {
        v2d v = lanes_load(in + i) * scale;

        v = (v2d)((v2u)v & (v2u)(v == v));     /* NaN: +0, as above */
        v = lanes_min(v, high);
        v = lanes_max(v, low);
        v = (v + rounder) - rounder;

        v2i s = __builtin_convertvector(v, v2i);

        __builtin_memcpy(out + i, &s, sizeof s);
    }

    for (; i < samples; i++) out[i] = to_s32(in[i]);
}

void dsp_mix_add(double *acc, const double *x, double gain, unsigned samples)
{
    const v2d g = lanes_splat(gain);
    unsigned i = 0;

    for (; i + 2u <= samples; i += 2u) {
        lanes_store(acc + i, lanes_load(acc + i) + lanes_load(x + i) * g);
    }

    for (; i < samples; i++) acc[i] += x[i] * gain;
}

/* ------------------------------------------------------------ gain */

void dsp_gain_init(struct dsp_gain *g, double left, double right)
{
    g->now[0] = g->target[0] = left;
    g->now[1] = g->target[1] = right;
}

void dsp_gain_set(struct dsp_gain *g, double left, double right)
{
    g->target[0] = left;
    g->target[1] = right;
}

/*
 * A ramp's gain at frame `i` is `now + step * (i + 1)`, worked out afresh
 * each frame rather than added up, so the lanes and the reference make the
 * same two operations and agree; and so a long block does not drift.
 */
void dsp_gain_process_scalar(struct dsp_gain *g, double *x, unsigned frames)
{
    double nl = g->now[0], nr = g->now[1];
    double tl = g->target[0], tr = g->target[1];

    if (frames == 0) return;

    if (nl == tl && nr == tr) {
        if (nl == 1.0 && nr == 1.0) return;

        for (unsigned i = 0; i < frames; i++) {
            x[2u * i] *= nl;
            x[2u * i + 1u] *= nr;
        }

        return;
    }

    double sl = (tl - nl) / (double)frames, sr = (tr - nr) / (double)frames;

    for (unsigned i = 0; i < frames; i++) {
        double k = (double)(i + 1u);

        x[2u * i] *= nl + sl * k;
        x[2u * i + 1u] *= nr + sr * k;
    }

    g->now[0] = tl;
    g->now[1] = tr;
}

void dsp_gain_process(struct dsp_gain *g, double *x, unsigned frames)
{
    v2d now = { g->now[0], g->now[1] };
    v2d target = { g->target[0], g->target[1] };

    if (frames == 0) return;

    if (g->now[0] == g->target[0] && g->now[1] == g->target[1]) {
        if (g->now[0] == 1.0 && g->now[1] == 1.0) return;

        for (unsigned i = 0; i < frames; i++) {
            lanes_store(x + 2u * i, lanes_load(x + 2u * i) * now);
        }

        return;
    }

    v2d step = (target - now) / lanes_splat((double)frames);

    for (unsigned i = 0; i < frames; i++) {
        v2d k = lanes_splat((double)(i + 1u));

        lanes_store(x + 2u * i, lanes_load(x + 2u * i) * (now + step * k));
    }

    g->now[0] = g->target[0];
    g->now[1] = g->target[1];
}

/* ------------------------------------------------------------ meter */

void dsp_meter_init(struct dsp_meter *m)
{
    memset(m, 0, sizeof *m);
}

void dsp_meter_process_scalar(struct dsp_meter *m, const double *x, unsigned frames)
{
    double pl = m->peak[0], pr = m->peak[1];
    double ql = m->squares[0], qr = m->squares[1];

    for (unsigned i = 0; i < frames; i++) {
        double l = x[2u * i], r = x[2u * i + 1u];
        double al = fabs(l), ar = fabs(r);

        pl = pl > al ? pl : al;
        pr = pr > ar ? pr : ar;
        ql += l * l;
        qr += r * r;
    }

    m->peak[0] = pl;
    m->peak[1] = pr;
    m->squares[0] = ql;
    m->squares[1] = qr;
    m->frames += frames;
}

void dsp_meter_process(struct dsp_meter *m, const double *x, unsigned frames)
{
    v2d peak = { m->peak[0], m->peak[1] };
    v2d squares = { m->squares[0], m->squares[1] };

    for (unsigned i = 0; i < frames; i++) {
        v2d v = lanes_load(x + 2u * i);

        peak = lanes_max(peak, lanes_abs(v));
        squares += v * v;
    }

    m->peak[0] = peak[0];
    m->peak[1] = peak[1];
    m->squares[0] = squares[0];
    m->squares[1] = squares[1];
    m->frames += frames;
}

void dsp_meter_take(struct dsp_meter *m, struct dsp_level *out)
{
    out->frames = m->frames;

    for (int c = 0; c < 2; c++) {
        out->peak[c] = m->peak[c];
        out->rms[c] = m->frames ? sqrt(m->squares[c] / (double)m->frames) : 0.0;
    }

    dsp_meter_init(m);
}

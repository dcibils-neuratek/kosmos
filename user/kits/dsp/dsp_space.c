/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The DSP Kit's space (`dsp.h`): the ping-pong delay and the Freeverb
 * reverb, moved here from the Synth Kit's `synth_dsp.c` on 29 November 2026
 * (`docs/mediagraph.md`, G2) so that the graph and Groove run one copy.
 *
 * `dsp_delay_send`, `dsp_reverb_clear` and `dsp_reverb_send` are the Synth
 * Kit's functions as they were, operation for operation - they came from
 * PulseMusic's `dsp.lua` and were held to it block by block (`testing.md`
 * 18.254) - and Groove's sound is the check that nothing changed. What is
 * new is around them: a room scaled to another rate, and the two wrapped
 * as effects in a path, `dsp_delay_run` and `dsp_reverb_run`.
 *
 * Both are recursions over a ring whose length is not a vector's, read at
 * a distance a person sets, so they stay scalar; the wrappers' (de)
 * interleaving is a copy.
 */
#include <math.h>
#include <string.h>

#include "dsp.h"

/* ------------------------------------------------------------ the delay */

void dsp_delay_clear(struct dsp_delay *d)
{
    memset(d, 0, sizeof *d);
}

void dsp_delay_send(struct dsp_delay *d, const double *in, double *l, double *r,
                    int off, int n, int dsamp, double fb, double damp, double ret)
{
    int len = DSP_DELAY_FRAMES, w = d->w;
    double lpl = d->lpl, lpr = d->lpr;
    double c = 1 - damp * 0.85;

    if (dsamp >= len) dsamp = len - 1;

    for (int i = off; i < off + n; i++) {
        int rd = w - dsamp;

        if (rd < 0) rd += len;

        double dl = d->l[rd], dr = d->r[rd];

        lpl += (dl - lpl) * c;
        lpr += (dr - lpr) * c;
        d->l[w] = in[i] + lpr * fb + 1e-20;
        d->r[w] = lpl * fb;
        l[i] += dl * ret;
        r[i] += dr * ret;

        if (++w >= len) w = 0;
    }

    d->w = w;
    d->lpl = lpl;
    d->lpr = lpr;
}

static double clamp(double v, double lo, double hi)
{
    if (!(v == v)) return lo;
    return v < lo ? lo : v > hi ? hi : v;
}

void dsp_delay_run(struct dsp_delay *d, uint32_t rate, const struct dsp_delay_params *p,
                   double *x, unsigned frames)
{
    double fs = rate ? (double)rate : 48000.0;
    int dsamp = (int)floor(clamp(p->time_ms, 1, 1e6) * 0.001 * fs + 0.5);
    double fb = clamp(p->feedback, 0, 0.95), damp = clamp(p->damp, 0, 1);
    double mix = clamp(p->mix, 0, 1);

    if (dsamp < 1) dsamp = 1;

    while (frames > 0) {
        unsigned n = frames < DSP_BLOCK ? frames : DSP_BLOCK;

        for (unsigned i = 0; i < n; i++) {
            d->send[i] = (x[2u * i] + x[2u * i + 1u]) * 0.5;
            d->ret_l[i] = 0;
            d->ret_r[i] = 0;
        }

        dsp_delay_send(d, d->send, d->ret_l, d->ret_r, 0, (int)n, dsamp, fb, damp, mix);

        for (unsigned i = 0; i < n; i++) {
            x[2u * i] += d->ret_l[i];
            x[2u * i + 1u] += d->ret_r[i];
        }

        x += 2u * n;
        frames -= n;
    }
}

/* ------------------------------------------------------------ the reverb */

static const int COMB[DSP_REVERB_COMBS] = { 1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617 };
static const int AP[DSP_REVERB_APS] = { 556, 441, 341, 225 };

void dsp_reverb_clear(struct dsp_reverb *rv)
{
    memset(rv, 0, sizeof *rv);

    for (int c = 0; c < 2; c++) {
        for (int i = 0; i < DSP_REVERB_COMBS; i++) rv->combs[c][i].len = COMB[i] + c * 23;
        for (int i = 0; i < DSP_REVERB_APS; i++) rv->aps[c][i].len = AP[i] + c * 23;
    }
}

/* Freeverb's lengths are samples at 44.1 kHz; at another rate the same room
 * is the same number of milliseconds. */
static int scaled(int len, uint32_t rate, int room)
{
    double v = floor((double)len * (double)rate / 44100.0 + 0.5);

    if (v < 1) v = 1;
    if (v > room) v = room;

    return (int)v;
}

void dsp_reverb_init(struct dsp_reverb *rv, uint32_t rate)
{
    dsp_reverb_clear(rv);

    if (rate == 0 || rate == 44100) return;
    if (rate > DSP_REVERB_RATE_MOST) rate = DSP_REVERB_RATE_MOST;

    for (int c = 0; c < 2; c++) {
        for (int i = 0; i < DSP_REVERB_COMBS; i++) {
            rv->combs[c][i].len = scaled(COMB[i] + c * 23, rate,
                                         (int)(sizeof rv->combs[c][i].b / sizeof(double)));
        }

        for (int i = 0; i < DSP_REVERB_APS; i++) {
            rv->aps[c][i].len = scaled(AP[i] + c * 23, rate,
                                       (int)(sizeof rv->aps[c][i].b / sizeof(double)));
        }
    }
}

void dsp_reverb_send(struct dsp_reverb *rv, const double *in, double *l, double *r,
                     int off, int n, double size, double damp, double ret)
{
    double fb = 0.7 + size * 0.28;
    double d1 = damp * 0.4, d2 = 1 - d1;
    double *tmp = rv->tmp;

    for (int c = 0; c < 2; c++) {
        double *out = c == 0 ? l : r;

        for (int i = 0; i < n; i++) tmp[i] = 0;

        for (int j = 0; j < DSP_REVERB_COMBS; j++) {
            struct dsp_comb *cb = &rv->combs[c][j];
            int len = cb->len, idx = cb->idx;
            double st = cb->st;

            for (int i = 0; i < n; i++) {
                double o = cb->b[idx];

                st = o * d2 + st * d1;
                cb->b[idx] = in[off + i] * 0.03 + st * fb + 1e-20;

                if (++idx >= len) idx = 0;

                tmp[i] += o;
            }

            cb->idx = idx;
            cb->st = st;
        }

        for (int j = 0; j < DSP_REVERB_APS; j++) {
            struct dsp_allpass *ap = &rv->aps[c][j];
            int len = ap->len, idx = ap->idx;

            for (int i = 0; i < n; i++) {
                double bo = ap->b[idx];
                double x = tmp[i];

                ap->b[idx] = x + bo * 0.5;
                tmp[i] = bo - x;

                if (++idx >= len) idx = 0;
            }

            ap->idx = idx;
        }

        for (int i = 0; i < n; i++) out[off + i] += tmp[i] * ret;
    }
}

void dsp_reverb_run(struct dsp_reverb *rv, const struct dsp_reverb_params *p,
                    double *x, unsigned frames)
{
    double size = clamp(p->size, 0, 1), damp = clamp(p->damp, 0, 1);
    double mix = clamp(p->mix, 0, 1);

    while (frames > 0) {
        unsigned n = frames < DSP_REVERB_BLOCK ? frames : DSP_REVERB_BLOCK;

        for (unsigned i = 0; i < n; i++) {
            rv->send[i] = (x[2u * i] + x[2u * i + 1u]) * 0.5;
            rv->ret_l[i] = 0;
            rv->ret_r[i] = 0;
        }

        dsp_reverb_send(rv, rv->send, rv->ret_l, rv->ret_r, 0, (int)n, size, damp, mix);

        for (unsigned i = 0; i < n; i++) {
            x[2u * i] += rv->ret_l[i];
            x[2u * i + 1u] += rv->ret_r[i];
        }

        x += 2u * n;
        frames -= n;
    }
}

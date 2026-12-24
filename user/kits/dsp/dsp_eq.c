/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The DSP Kit's equalizer (`dsp.h`): a gain, then up to ten biquad
 * sections in a row,
 * each one of Robert Bristow-Johnson's Audio EQ Cookbook filters.
 *
 * A biquad is a recursion - each output needs the last two - so it cannot
 * be spread across time. It is spread across the two channels instead: one
 * frame, `{ left, right }`, is one vector, and each section's two memories
 * are vectors too. Transposed direct form II, which keeps the fewest
 * memories and behaves best in doubles.
 */
#include <math.h>
#include <string.h>

#include "dsp.h"
#include "dsp_lanes.h"

#define PI  3.141592653589793

static double clamp(double v, double lo, double hi)
{
    if (!(v == v)) return lo;
    return v < lo ? lo : v > hi ? hi : v;
}

void dsp_biquad_design(struct dsp_biquad *c, const struct dsp_band *b, uint32_t rate)
{
    double fs = rate ? (double)rate : 48000.0;
    double f0 = clamp(b->freq, 10.0, fs * 0.49);
    double q = clamp(b->q, 0.1, 30.0);
    double g = clamp(b->gain_db, -36.0, 36.0);
    double A = pow(10.0, g / 40.0);
    double w0 = 2.0 * PI * f0 / fs;
    double cw = cos(w0), sw = sin(w0);
    double alpha = sw / (2.0 * q);
    double sa = 2.0 * sqrt(A) * alpha;
    double b0, b1, b2, a0, a1, a2;

    switch (b->kind) {
    case DSP_BAND_PEAK:
        b0 = 1 + alpha * A;
        b1 = -2 * cw;
        b2 = 1 - alpha * A;
        a0 = 1 + alpha / A;
        a1 = -2 * cw;
        a2 = 1 - alpha / A;
        break;
    case DSP_BAND_LOW_SHELF:
        b0 = A * ((A + 1) - (A - 1) * cw + sa);
        b1 = 2 * A * ((A - 1) - (A + 1) * cw);
        b2 = A * ((A + 1) - (A - 1) * cw - sa);
        a0 = (A + 1) + (A - 1) * cw + sa;
        a1 = -2 * ((A - 1) + (A + 1) * cw);
        a2 = (A + 1) + (A - 1) * cw - sa;
        break;
    case DSP_BAND_HIGH_SHELF:
        b0 = A * ((A + 1) + (A - 1) * cw + sa);
        b1 = -2 * A * ((A - 1) + (A + 1) * cw);
        b2 = A * ((A + 1) + (A - 1) * cw - sa);
        a0 = (A + 1) - (A - 1) * cw + sa;
        a1 = 2 * ((A - 1) - (A + 1) * cw);
        a2 = (A + 1) - (A - 1) * cw - sa;
        break;
    case DSP_BAND_LOW_PASS:
        b0 = (1 - cw) / 2;
        b1 = 1 - cw;
        b2 = (1 - cw) / 2;
        a0 = 1 + alpha;
        a1 = -2 * cw;
        a2 = 1 - alpha;
        break;
    case DSP_BAND_HIGH_PASS:
        b0 = (1 + cw) / 2;
        b1 = -(1 + cw);
        b2 = (1 + cw) / 2;
        a0 = 1 + alpha;
        a1 = -2 * cw;
        a2 = 1 - alpha;
        break;
    case DSP_BAND_NOTCH:
        b0 = 1;
        b1 = -2 * cw;
        b2 = 1;
        a0 = 1 + alpha;
        a1 = -2 * cw;
        a2 = 1 - alpha;
        break;
    case DSP_BAND_BAND_PASS:
        b0 = alpha;
        b1 = 0;
        b2 = -alpha;
        a0 = 1 + alpha;
        a1 = -2 * cw;
        a2 = 1 - alpha;
        break;
    default:                    /* off: a wire */
        b0 = 1;
        b1 = b2 = a1 = a2 = 0;
        a0 = 1;
        break;
    }

    c->b0 = b0 / a0;
    c->b1 = b1 / a0;
    c->b2 = b2 / a0;
    c->a1 = a1 / a0;
    c->a2 = a2 / a0;
}

void dsp_eq_init(struct dsp_eq *eq, uint32_t rate)
{
    memset(eq, 0, sizeof *eq);
    eq->rate = rate;
    eq->preamp = 1.0;

    for (unsigned i = 0; i < DSP_EQ_BANDS; i++) {
        eq->band[i].kind = DSP_BAND_OFF;
        eq->band[i].freq = 1000.0;
        eq->band[i].q = 0.7071067811865476;
        dsp_biquad_design(&eq->coef[i], &eq->band[i], rate);
    }
}

bool dsp_eq_set(struct dsp_eq *eq, unsigned index, const struct dsp_band *band)
{
    if (index >= DSP_EQ_BANDS || band->kind >= DSP_BAND_KINDS) return false;

    eq->band[index] = *band;
    dsp_biquad_design(&eq->coef[index], band, eq->rate);

    if (band->kind == DSP_BAND_OFF) {
        eq->z1[index][0] = eq->z1[index][1] = 0;
        eq->z2[index][0] = eq->z2[index][1] = 0;
    }

    return true;
}

void dsp_eq_set_preamp(struct dsp_eq *eq, double db)
{
    eq->preamp = pow(10.0, clamp(db, -36.0, 36.0) / 20.0);
}

/*
 * A memory that has decayed below anything a 32-bit sample can say is
 * made nought, after each block, the same way on both paths: a recursion
 * left to itself goes subnormal, and an x86 core takes a hundred times as
 * long over each subnormal it meets.
 */
static void settle(double *z)
{
    if (fabs(z[0]) < 1e-30) z[0] = 0;
    if (fabs(z[1]) < 1e-30) z[1] = 0;
}

void dsp_eq_process_scalar(struct dsp_eq *eq, double *x, unsigned frames)
{
    if (eq->preamp != 1.0) {
        for (unsigned i = 0; i < 2u * frames; i++) x[i] *= eq->preamp;
    }

    for (unsigned s = 0; s < DSP_EQ_BANDS; s++) {
        if (eq->band[s].kind == DSP_BAND_OFF) continue;

        const struct dsp_biquad *c = &eq->coef[s];

        for (int ch = 0; ch < 2; ch++) {
            double z1 = eq->z1[s][ch], z2 = eq->z2[s][ch];

            for (unsigned i = 0; i < frames; i++) {
                double in = x[2u * i + (unsigned)ch];
                double y = c->b0 * in + z1;

                z1 = c->b1 * in - c->a1 * y + z2;
                z2 = c->b2 * in - c->a2 * y;
                x[2u * i + (unsigned)ch] = y;
            }

            eq->z1[s][ch] = z1;
            eq->z2[s][ch] = z2;
        }

        settle(eq->z1[s]);
        settle(eq->z2[s]);
    }
}

void dsp_eq_process(struct dsp_eq *eq, double *x, unsigned frames)
{
    if (eq->preamp != 1.0) {
        const v2d gain = lanes_splat(eq->preamp);

        for (unsigned i = 0; i < frames; i++) {
            lanes_store(x + 2u * i, lanes_load(x + 2u * i) * gain);
        }
    }

    for (unsigned s = 0; s < DSP_EQ_BANDS; s++) {
        if (eq->band[s].kind == DSP_BAND_OFF) continue;

        const struct dsp_biquad *c = &eq->coef[s];
        const v2d b0 = lanes_splat(c->b0), b1 = lanes_splat(c->b1), b2 = lanes_splat(c->b2);
        const v2d a1 = lanes_splat(c->a1), a2 = lanes_splat(c->a2);
        v2d z1 = lanes_load(eq->z1[s]), z2 = lanes_load(eq->z2[s]);

        for (unsigned i = 0; i < frames; i++) {
            v2d in = lanes_load(x + 2u * i);
            v2d y = b0 * in + z1;

            z1 = b1 * in - a1 * y + z2;
            z2 = b2 * in - a2 * y;
            lanes_store(x + 2u * i, y);
        }

        lanes_store(eq->z1[s], z1);
        lanes_store(eq->z2[s], z2);
        settle(eq->z1[s]);
        settle(eq->z2[s]);
    }
}

/* |H(e^jw)| of every section that is on, multiplied, in dB. */
double dsp_eq_response_db(const struct dsp_eq *eq, double freq)
{
    double fs = eq->rate ? (double)eq->rate : 48000.0;
    double w = 2.0 * PI * freq / fs;
    double c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);
    double db = 20.0 * log10(eq->preamp);

    for (unsigned s = 0; s < DSP_EQ_BANDS; s++) {
        if (eq->band[s].kind == DSP_BAND_OFF) continue;

        const struct dsp_biquad *c = &eq->coef[s];

        /* e^-jw = cos w - j sin w, and e^-2jw likewise. */
        double nr = c->b0 + c->b1 * c1 + c->b2 * c2;
        double ni = -(c->b1 * s1 + c->b2 * s2);
        double dr = 1 + c->a1 * c1 + c->a2 * c2;
        double di = -(c->a1 * s1 + c->a2 * s2);
        double mag2 = (nr * nr + ni * ni) / (dr * dr + di * di);

        db += mag2 > 1e-48 ? 10.0 * log10(mag2) : -480.0;
    }

    return db;
}

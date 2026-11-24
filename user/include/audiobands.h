/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_AUDIOBANDS_H
#define KOSMOS_AUDIOBANDS_H

/*
 * **A sound in 31 bands** - the spectrum's measurement, the one copy
 * (`docs/player.md` P10a, agreed 24 November 2026; Diego: "like a eq
 * viasualizar", "bars, 31 bands").
 *
 * The bands are a third of an octave apart at IEC 61260's centres, 20 Hz to
 * 20 kHz - ten to the power of k/10 for k from 13 to 43. Each is two band-
 * pass biquads in a row, a third of an octave wide (RBJ's cookbook, constant
 * 0 dB at the centre): one biquad's skirts fall only 12 dB by the band two
 * away, which a bar beside a bass drum would show as a hill; two fall 25.
 * A band past 0.45 of the rate - 20 kHz at 44.1 - is left at the floor
 * rather than measured against its own reflection.
 *
 * What goes in is the stream's mono sum, -1 to 1. What comes out, a period
 * at a time, is each band's energy over the period in hundredths of a
 * decibel - a full-scale sine at the band's centre is 0 dB - and each
 * channel's RMS and peak the same way, floored at -96 dB.
 *
 * **Four lanes of eight** for the 31 (`CLAUDE.md`: a loop over samples is
 * written for the vector unit): GCC's vector types, one source for NEON and
 * SSE. The scalar loop beside it is the reference `tools/test_audiobands.c`
 * holds it to, on the Mac. About 7 million multiplies a second at 48 kHz.
 *
 * The audio server runs one of these a stream, after its gain, and writes
 * what it says into the stream's ring (`audioring.h`, `struct
 * audio_spectrum`); anything that holds the ring reads it.
 */

#include <math.h>
#include <stdint.h>
#include <string.h>

#define AUDIO_BANDS          31u
#define AUDIO_BANDS_LANES    8u
#define AUDIO_BANDS_VECTORS  4u          /* 32 lanes, the last one unused */
#define AUDIO_BANDS_FLOOR    (-9600)     /* hundredths of a decibel */

typedef float audio_bands_v __attribute__((vector_size(32)));

struct audio_bands {
    /* b1 is nought and b2 is -b0 for a band-pass: three numbers a band. */
    audio_bands_v b0[AUDIO_BANDS_VECTORS];
    audio_bands_v a1[AUDIO_BANDS_VECTORS];
    audio_bands_v a2[AUDIO_BANDS_VECTORS];
    audio_bands_v z1[2][AUDIO_BANDS_VECTORS];   /* the two stages' state */
    audio_bands_v z2[2][AUDIO_BANDS_VECTORS];
    audio_bands_v energy[AUDIO_BANDS_VECTORS];  /* this period's, summed */
    double   square[2];                         /* each channel's */
    float    peak[2];
    uint32_t frames;                            /* in this period so far */
    uint32_t rate;                              /* 0: not prepared */
    uint32_t on;                                /* bands measured: those under 0.45 of the rate */
};

/* The k-th centre, k from 0: 20 Hz, 25, 31.6 ... 20 kHz. */
static inline double audio_band_centre(unsigned k)
{
    return pow(10.0, (13.0 + (double)k) / 10.0);
}

static inline void audio_bands_prepare(struct audio_bands *b, uint32_t rate)
{
    const double pi = 3.14159265358979323846;
    const double width = 1.0 / 3.0;              /* octaves */
    unsigned k;

    memset(b, 0, sizeof(*b));
    b->rate = rate;

    for (k = 0; k < AUDIO_BANDS_VECTORS * AUDIO_BANDS_LANES; k++) {
        unsigned v = k / AUDIO_BANDS_LANES, l = k % AUDIO_BANDS_LANES;
        double f = k < AUDIO_BANDS ? audio_band_centre(k) : 0.0;

        if (k >= AUDIO_BANDS || f > 0.45 * (double)rate) {
            continue;                             /* all nought: silent */
        }

        {
            double w0 = 2.0 * pi * f / (double)rate;
            double s = sin(w0);
            double alpha = s * sinh(log(2.0) / 2.0 * width * w0 / s);
            double a0 = 1.0 + alpha;

            b->b0[v][l] = (float)(alpha / a0);
            b->a1[v][l] = (float)(-2.0 * cos(w0) / a0);
            b->a2[v][l] = (float)((1.0 - alpha) / a0);
            b->on = k + 1;
        }
    }
}

/*
 * `frames` stereo frames, as floats -1 to 1, interleaved. The vector loop;
 * `audio_bands_run_scalar` is the same sum a lane at a time.
 */
static inline void audio_bands_run(struct audio_bands *b, const float *lr,
                                   uint32_t frames)
{
    uint32_t i;
    unsigned v;

    for (i = 0; i < frames; i++) {
        float l = lr[2 * i], r = lr[2 * i + 1];
        float al = l < 0 ? -l : l, ar = r < 0 ? -r : r;
        audio_bands_v x = (audio_bands_v){ 0 } + (l + r) * 0.5f;

        b->square[0] += (double)l * l;
        b->square[1] += (double)r * r;
        b->peak[0] = al > b->peak[0] ? al : b->peak[0];
        b->peak[1] = ar > b->peak[1] ? ar : b->peak[1];

        for (v = 0; v < AUDIO_BANDS_VECTORS; v++) {
            audio_bands_v in = x, y;
            unsigned s;

            for (s = 0; s < 2; s++) {
                /* Transposed direct form II, with b1 = 0 and b2 = -b0. */
                y = b->b0[v] * in + b->z1[s][v];
                b->z1[s][v] = b->z2[s][v] - b->a1[v] * y;
                b->z2[s][v] = -b->b0[v] * in - b->a2[v] * y;
                in = y;
            }

            b->energy[v] += in * in;
        }
    }

    b->frames += frames;
}

static inline void audio_bands_run_scalar(struct audio_bands *b, const float *lr,
                                          uint32_t frames)
{
    uint32_t i;
    unsigned k, s;

    for (i = 0; i < frames; i++) {
        float l = lr[2 * i], r = lr[2 * i + 1];
        float al = l < 0 ? -l : l, ar = r < 0 ? -r : r;
        float x = (l + r) * 0.5f;

        b->square[0] += (double)l * l;
        b->square[1] += (double)r * r;
        b->peak[0] = al > b->peak[0] ? al : b->peak[0];
        b->peak[1] = ar > b->peak[1] ? ar : b->peak[1];

        for (k = 0; k < AUDIO_BANDS_VECTORS * AUDIO_BANDS_LANES; k++) {
            unsigned v = k / AUDIO_BANDS_LANES, n = k % AUDIO_BANDS_LANES;
            float in = x, y;

            for (s = 0; s < 2; s++) {
                y = b->b0[v][n] * in + b->z1[s][v][n];
                b->z1[s][v][n] = b->z2[s][v][n] - b->a1[v][n] * y;
                b->z2[s][v][n] = -b->b0[v][n] * in - b->a2[v][n] * y;
                in = y;
            }

            b->energy[v][n] += in * in;
        }
    }

    b->frames += frames;
}

/* Mean square to hundredths of a decibel; a full-scale sine's 0.5 is 0 dB. */
static inline int16_t audio_bands_cdb(double mean_square, double scale)
{
    double db;

    if (mean_square <= 0.0) {
        return AUDIO_BANDS_FLOOR;
    }

    db = 10.0 * log10(mean_square * scale);
    db = db < -96.0 ? -96.0 : db > 20.0 ? 20.0 : db;
    return (int16_t)lround(db * 100.0);
}

/*
 * The period's numbers, and the sums begun again; the filters' state is
 * kept, since the sound goes on. Nothing measured since the last take says
 * the floor everywhere.
 */
static inline void audio_bands_take(struct audio_bands *b, int16_t bands[AUDIO_BANDS],
                                    int16_t rms[2], int16_t peak[2])
{
    unsigned k, c;
    double n = b->frames ? (double)b->frames : 1.0;

    for (k = 0; k < AUDIO_BANDS; k++) {
        float e = b->energy[k / AUDIO_BANDS_LANES][k % AUDIO_BANDS_LANES];

        bands[k] = (b->frames && k < b->on) ? audio_bands_cdb((double)e / n, 2.0)
                                           : (int16_t)AUDIO_BANDS_FLOOR;
    }

    for (c = 0; c < 2; c++) {
        rms[c] = b->frames ? audio_bands_cdb(b->square[c] / n, 2.0)
                           : (int16_t)AUDIO_BANDS_FLOOR;
        peak[c] = b->frames ? audio_bands_cdb((double)b->peak[c] * b->peak[c], 1.0)
                            : (int16_t)AUDIO_BANDS_FLOOR;
    }

    memset(b->energy, 0, sizeof(b->energy));
    b->square[0] = b->square[1] = 0.0;
    b->peak[0] = b->peak[1] = 0.0f;
    b->frames = 0;
}

#endif

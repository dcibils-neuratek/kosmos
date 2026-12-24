/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The DSP Kit: the system's sound effects, one copy of each
 * (`docs/mediagraph.md`, G2).
 *
 * An equalizer, a compressor, a limiter, a gain, a meter, a delay and a
 * reverb. The audio server runs them as nodes of its graph (G3), the Synth
 * Kit runs the delay and the reverb under Groove, and an editor written
 * later runs the same code rather than a second copy of it. That is the
 * premise in `CLAUDE.md`: an effect is not one application's.
 *
 * **What a buffer is.** Every effect works in place on **interleaved
 * stereo doubles**, `x[2 * i]` the left side of frame `i` and `x[2 * i + 1]`
 * the right, full scale at 1.0. Doubles rather than floats for two reasons
 * that both matter here:
 *
 *   - the mix is 32-bit (`audio.c`, full scale at 2^31), and a double holds
 *     every one of those values exactly, so a path through the graph with
 *     every effect at rest gives back the mix bit for bit
 *     (`dsp_from_s32` and `dsp_to_s32`) - which is G3's check. A float has
 *     24 bits and would not;
 *   - one frame is one 128-bit vector, `{ left, right }`, on NEON and SSE2
 *     alike, so a filter that runs sample after sample, which cannot be
 *     spread across time, is spread across the two channels instead.
 *
 * The delay and the reverb keep the Synth Kit's own shape, which is a send
 * (a mono input, its returns added into two planar outputs), because they
 * were moved here line for line from `synth_dsp.c` and Groove has to sound
 * the same afterwards. `dsp_delay_run` and `dsp_reverb_run` wrap them as
 * in-place stereo effects for the graph.
 *
 * **Pure**: no Lua, no `sys`, no allocation. Every effect's state is a
 * struct its caller owns, so the audio thread never waits on a heap, and
 * `tools/test_dsp.c` runs all of it on the Mac.
 *
 * **Vectorised where a loop can be** (`CLAUDE.md`, the SIMD rule), in GCC's
 * vector types, with a `_scalar` twin of each vector path kept as the
 * reference the host test holds it to, bit for bit, natively (NEON) and
 * through Rosetta (SSE2). The twins are not for callers.
 */
#ifndef KOSMOS_DSP_H
#define KOSMOS_DSP_H

#include <stdbool.h>
#include <stdint.h>

/* The most frames an effect works on at once. A call may hand it more:
 * each effect that keeps a scratch buffer walks a longer one in pieces. */
#define DSP_BLOCK       1024u

/* ------------------------------------------------------------ helpers */

double dsp_db_to_gain(double db);
double dsp_gain_to_db(double gain);        /* -240 for silence */

/*
 * The mix's 32-bit samples to doubles and back, `samples` values (twice the
 * frames, for stereo). `dsp_to_s32` rounds to the nearest, ties to even,
 * holds the value to the 32-bit range rather than wrapping it - wrapping
 * turns a peak into the opposite sign - and makes a NaN silence. A sample
 * that went in by `dsp_from_s32` comes out by `dsp_to_s32` unchanged.
 */
void dsp_from_s32(double *out, const int32_t *in, unsigned samples);
void dsp_to_s32(int32_t *out, const double *in, unsigned samples);

/* `acc += x * gain`, `samples` values: a mix node's sum. */
void dsp_mix_add(double *acc, const double *x, double gain, unsigned samples);

void dsp_from_s32_scalar(double *out, const int32_t *in, unsigned samples);
void dsp_to_s32_scalar(int32_t *out, const double *in, unsigned samples);
void dsp_mix_add_scalar(double *acc, const double *x, double gain, unsigned samples);

/* ------------------------------------------------------------ gain */

/*
 * A gain on each side. A new one is reached across the next block a line at
 * a time, so a fader moved never clicks; a block at rest is one multiply a
 * sample, and unity is no work at all.
 */
struct dsp_gain {
    double now[2];
    double target[2];
};

void dsp_gain_init(struct dsp_gain *g, double left, double right);
void dsp_gain_set(struct dsp_gain *g, double left, double right);
void dsp_gain_process(struct dsp_gain *g, double *x, unsigned frames);
void dsp_gain_process_scalar(struct dsp_gain *g, double *x, unsigned frames);

/* ------------------------------------------------------------ meter */

/*
 * What went through: the peak and the sum of squares on each side, since
 * it was last taken. It changes nothing in the buffer.
 */
struct dsp_meter {
    double   peak[2];
    double   squares[2];
    uint64_t frames;
};

struct dsp_level {
    double peak[2];             /* the largest magnitude, full scale 1 */
    double rms[2];
    uint64_t frames;
};

void dsp_meter_init(struct dsp_meter *m);
void dsp_meter_process(struct dsp_meter *m, const double *x, unsigned frames);
void dsp_meter_process_scalar(struct dsp_meter *m, const double *x, unsigned frames);
void dsp_meter_take(struct dsp_meter *m, struct dsp_level *out);   /* and starts again */

/* ------------------------------------------------------------ equalizer */

enum dsp_band_kind {
    DSP_BAND_OFF,
    DSP_BAND_PEAK,          /* a bell: `gain_db` at `freq`, `q` wide */
    DSP_BAND_LOW_SHELF,     /* `gain_db` below `freq` */
    DSP_BAND_HIGH_SHELF,    /* `gain_db` above `freq` */
    DSP_BAND_LOW_PASS,      /* 12 dB an octave above `freq`; `q` its corner */
    DSP_BAND_HIGH_PASS,
    DSP_BAND_NOTCH,         /* nothing at `freq` */
    DSP_BAND_BAND_PASS,     /* only `freq`, at 0 dB */
    DSP_BAND_KINDS
};

struct dsp_band {
    uint32_t kind;          /* enum dsp_band_kind */
    double   freq;          /* Hz; held to 10 .. 0.49 of the rate */
    double   gain_db;       /* held to -36 .. +36; peak and shelves only */
    double   q;             /* held to 0.1 .. 30 */
};

/* One section's coefficients, normalised so a0 is 1: Robert
 * Bristow-Johnson's Audio EQ Cookbook, transposed direct form II. */
struct dsp_biquad {
    double b0, b1, b2, a1, a2;
};

#define DSP_EQ_BANDS    10u

struct dsp_eq {
    uint32_t          rate;
    double            preamp;               /* a gain before the bands; 1 is none */
    struct dsp_band   band[DSP_EQ_BANDS];
    struct dsp_biquad coef[DSP_EQ_BANDS];
    double            z1[DSP_EQ_BANDS][2], z2[DSP_EQ_BANDS][2];
};

void dsp_biquad_design(struct dsp_biquad *c, const struct dsp_band *b, uint32_t rate);

/* Every band off: the buffer passes through untouched. */
void dsp_eq_init(struct dsp_eq *eq, uint32_t rate);

/* A band set, its coefficients made at once; its memory is kept, so a knob
 * turned while playing is not a click. False for a band index or a kind
 * that is not one, and nothing changes. */
bool dsp_eq_set(struct dsp_eq *eq, unsigned index, const struct dsp_band *band);

/* The gain before the bands, in dB, held to -36 .. +36. */
void dsp_eq_set_preamp(struct dsp_eq *eq, double db);

void dsp_eq_process(struct dsp_eq *eq, double *x, unsigned frames);
void dsp_eq_process_scalar(struct dsp_eq *eq, double *x, unsigned frames);

/* The whole equalizer's response at `freq`, in dB, from its coefficients:
 * what Mixer draws as the curve, and what the test holds a tone to. */
double dsp_eq_response_db(const struct dsp_eq *eq, double freq);

/* ------------------------------------------------------------ compressor */

/*
 * A feed-forward compressor, both sides linked so the image does not move:
 * the louder side's peak, in dB, through a soft-kneed curve, the gain it
 * asks for smoothed by attack and release, and the make-up after.
 * Giannoulis, Massberg and Reiss, "Digital Dynamic Range Compressor Design",
 * JAES 2012, the smooth branching detector on the gain.
 */
struct dsp_compressor_params {
    double threshold_db;    /* -60 .. 0 */
    double ratio;           /* 1 .. 50 */
    double knee_db;         /* 0 .. 24, the knee's whole width */
    double attack_ms;       /* 0.05 .. 500 */
    double release_ms;      /* 1 .. 5000 */
    double makeup_db;       /* -24 .. +36 */
};

struct dsp_compressor {
    uint32_t rate;
    struct dsp_compressor_params p;
    double   attack, release;       /* the smoothing's coefficients */
    double   reduction_db;          /* the gain asked for, smoothed: <= 0 */
    double   gain[DSP_BLOCK];       /* scratch: a block's gains */
};

void   dsp_compressor_init(struct dsp_compressor *c, uint32_t rate);
void   dsp_compressor_set(struct dsp_compressor *c, const struct dsp_compressor_params *p);
void   dsp_compressor_process(struct dsp_compressor *c, double *x, unsigned frames);
void   dsp_compressor_process_scalar(struct dsp_compressor *c, double *x, unsigned frames);

/* The static curve: what a steady level `in_db` comes out as, before the
 * make-up. */
double dsp_compressor_curve(const struct dsp_compressor_params *p, double in_db);

/* ------------------------------------------------------------ limiter */

/*
 * A look-ahead limiter: **nothing leaves it above the ceiling**. Each
 * frame's gain is the least any frame in the look-ahead asks for, released
 * slowly when that has passed, and averaged over the look-ahead so it bends
 * rather than steps - and because every gain averaged is at most what the
 * loudest frame in the window needs, the average is too. The sound comes
 * out `dsp_limiter_latency` frames late, which a path's latency counts.
 */
#define DSP_LIMIT_LOOK_MOST  1024u      /* 5.3 ms at 192 kHz, 23 at 44.1 */

struct dsp_limiter_params {
    double ceiling_db;      /* -24 .. 0 */
    double release_ms;      /* 1 .. 2000 */
    double lookahead_ms;    /* 0.1 .. 5, and DSP_LIMIT_LOOK_MOST frames at most */
};

struct dsp_limiter {
    uint32_t rate;
    struct dsp_limiter_params p;
    double   ceiling;
    double   release;
    unsigned look;                              /* frames, >= 1 */

    /* The frames held back, then the block being worked on. */
    double   hist[(DSP_LIMIT_LOOK_MOST + DSP_BLOCK) * 2u];

    /* The window's least gain: a queue of (gain, frame), rising. */
    double   dq_value[DSP_LIMIT_LOOK_MOST + 2u];
    uint64_t dq_at[DSP_LIMIT_LOOK_MOST + 2u];
    unsigned dq_head, dq_count;

    /* The released gains the average is over, and their sum. */
    double   box[DSP_LIMIT_LOOK_MOST + 1u];
    unsigned box_at;
    double   held;                              /* the last released gain */
    uint64_t frame;                             /* frames seen, ever */

    double   want[DSP_BLOCK];                   /* scratch: what each frame asks */
    double   gain[DSP_BLOCK];                   /* scratch: what each is given */
    double   least;                             /* the least gain of the last block */

    /*
     * Samples the last clamp to the ceiling cut by more than a rounding.
     * The average above is what keeps the ceiling; the clamp after it is
     * only for the last bit of a division, and this says if it ever did
     * more - which would be a fault, and which the clamp would hide.
     */
    uint64_t clamped;
};

void     dsp_limiter_init(struct dsp_limiter *l, uint32_t rate);
void     dsp_limiter_set(struct dsp_limiter *l, const struct dsp_limiter_params *p);
void     dsp_limiter_process(struct dsp_limiter *l, double *x, unsigned frames);
void     dsp_limiter_process_scalar(struct dsp_limiter *l, double *x, unsigned frames);
unsigned dsp_limiter_latency(const struct dsp_limiter *l);

/* ------------------------------------------------------------ delay */

/*
 * The Synth Kit's ping-pong delay, from `synth_dsp.c` as it was: a mono
 * send in, its two returns added into `l` and `r`, damped feedback that
 * crosses from one side to the other. Up to DSP_DELAY_FRAMES, two seconds
 * at 48 kHz.
 */
#define DSP_DELAY_FRAMES 96000

struct dsp_delay {
    double l[DSP_DELAY_FRAMES], r[DSP_DELAY_FRAMES];
    int    w;
    double lpl, lpr;
    double send[DSP_BLOCK], ret_l[DSP_BLOCK], ret_r[DSP_BLOCK];    /* dsp_delay_run's */
};

void dsp_delay_clear(struct dsp_delay *d);
void dsp_delay_send(struct dsp_delay *d, const double *in, double *l, double *r,
                    int off, int n, int dsamp, double fb, double damp, double ret);

/* As an effect in a path: both sides summed into the send, and the returns
 * added at `mix` over the dry sound. */
struct dsp_delay_params {
    double time_ms;         /* 1 .. the length */
    double feedback;        /* 0 .. 0.95 */
    double damp;            /* 0 .. 1 */
    double mix;             /* 0 .. 1 */
};

void dsp_delay_run(struct dsp_delay *d, uint32_t rate, const struct dsp_delay_params *p,
                   double *x, unsigned frames);

/* ------------------------------------------------------------ reverb */

/*
 * The Synth Kit's Freeverb, from `synth_dsp.c` as it was: eight combs and
 * four all-passes a side, the right side's 23 samples longer, a send in and
 * its returns added. `n` at most DSP_REVERB_BLOCK a call.
 *
 * `dsp_reverb_clear` is Freeverb's own room, tuned at 44.1 kHz, which is
 * the Synth Kit's; `dsp_reverb_init` scales the room to another rate, so
 * the graph's reverb is the same size at 48 kHz, up to 96.
 */
#define DSP_REVERB_COMBS     8
#define DSP_REVERB_APS       4
#define DSP_REVERB_BLOCK     1024
#define DSP_REVERB_RATE_MOST 96000

struct dsp_comb {
    double b[(1617 + 23) * DSP_REVERB_RATE_MOST / 44100 + 1];
    int    len, idx;
    double st;
};

struct dsp_allpass {
    double b[(556 + 23) * DSP_REVERB_RATE_MOST / 44100 + 1];
    int    len, idx;
};

struct dsp_reverb {
    struct dsp_comb    combs[2][DSP_REVERB_COMBS];
    struct dsp_allpass aps[2][DSP_REVERB_APS];
    double tmp[DSP_REVERB_BLOCK];
    double send[DSP_REVERB_BLOCK], ret_l[DSP_REVERB_BLOCK], ret_r[DSP_REVERB_BLOCK];
};

void dsp_reverb_clear(struct dsp_reverb *rv);
void dsp_reverb_init(struct dsp_reverb *rv, uint32_t rate);
void dsp_reverb_send(struct dsp_reverb *rv, const double *in, double *l, double *r,
                     int off, int n, double size, double damp, double ret);

struct dsp_reverb_params {
    double size;            /* 0 .. 1 */
    double damp;            /* 0 .. 1 */
    double mix;             /* 0 .. 1 */
};

void dsp_reverb_run(struct dsp_reverb *rv, const struct dsp_reverb_params *p,
                    double *x, unsigned frames);

#endif

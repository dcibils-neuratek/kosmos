/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Synth Kit's sound: a synthesiser voice and seven drums (`roadmap.md`
 * 6zh, Groove). Its delay and reverb are the DSP Kit's, below.
 *
 * Converted from PulseMusic's `dsp.lua`, Diego's LÖVE application, line for
 * line and in doubles, so the sound is the one he made: the same oscillators
 * with their polyBLEP corners, the same state-variable filter, the same
 * drum models and the same Freeverb. What changed is the language, since a
 * loop over samples on a deadline is C here (`CLAUDE.md`), and the noise:
 * one generator of the kit's own, seeded, where the original asked Lua's.
 *
 * Pure: no Lua, no `sys`, no allocation after a buffer is made - so the
 * audio thread never waits on the heap, and `tools/test_synth.c` runs all of
 * it on the Mac.
 */
#ifndef KOSMOS_SYNTH_DSP_H
#define KOSMOS_SYNTH_DSP_H

#include <stdbool.h>
#include <stdint.h>

#define SYNTH_RATE      44100
#define SYNTH_BLOCK     1024        /* frames the engine renders at a time */

/* The noise: xorshift64*, one per engine, uniform in [0, 1). */
struct synth_random {
    uint64_t state;
};

void   synth_random_seed(struct synth_random *r, uint64_t seed);
double synth_random(struct synth_random *r);

/*
 * A synthesiser's parameters, as PulseMusic names them (`presets.lua`).
 * Choices are held as their numbers - `w1` 1 to 4 for saw, square, triangle
 * and sine - and everything is a double, as it was.
 */
struct synth_params {
    double w1, w2, oct2, det, mix, uni, sub, noise, mono;
    double ftype, cut, res, env, fA, fD, fS, drive, glide;
    double aA, aD, aS, aR, lfoR, lfoC, lfoP, lvl;
};

#define SYNTH_PARAMS    26

/* The names above in their order, for a song read from Lua and automation. */
extern const char *const synth_param_names[SYNTH_PARAMS];

double *synth_param_at(struct synth_params *p, int index);

struct synth_voice {
    bool   active, gate;
    int    note;
    double vel, f, ft;
    double ph[5], rat[5], ph2, phs;
    double ae, fe, ic1, ic2;
    int    as, fs;                      /* 1 attack, 2 decay, 3 release */
    uint64_t age;
};

void synth_voice_on(struct synth_voice *v, int note, double vel, bool legato,
                    uint64_t *age, struct synth_random *rnd);
void synth_voice_off(struct synth_voice *v);
void synth_voice_render(struct synth_voice *v, const struct synth_params *p,
                        double *buf, int off, int n, double lfo_ph,
                        double lfo_inc, double bend, struct synth_random *rnd);

/* A drum of a kit, as a kit describes it: which model and its numbers. */
enum synth_drum_type {
    DRUM_KICK, DRUM_TOM, DRUM_SNARE, DRUM_CLAP, DRUM_HAT, DRUM_RIM, DRUM_PERC
};

struct synth_drum_base {
    enum synth_drum_type type;
    double f, sweep, pd, dec, drive, click, g;  /* kick, tom */
    double tdec, hp;                            /* snare, hat */
    double fm, metal;                           /* hat */
    double ratio, bp;                           /* perc */
};

/* What a person turns on a row: tune, decay, tone, level. */
struct synth_row {
    double tune, decay, tone, level;
};

struct synth_drum_voice {
    int    row;
    enum synth_drum_type type;
    double vel;
    int    t;
    double a, a2, pe, ph, ph2, lp, ic1, ic2, kg;
    bool   kill, dead;
    double phs[6];
};

void synth_drum_start(struct synth_drum_voice *v, int row,
                      const struct synth_drum_base *b, double vel);
void synth_drum_render(struct synth_drum_voice *v, const struct synth_drum_base *b,
                       const struct synth_row *u, double *buf, double *tmp,
                       int off, int n, struct synth_random *rnd);

/* The four kits PulseMusic ships, eight rows each. */
#define SYNTH_KITS  4
extern const struct synth_drum_base synth_kits[SYNTH_KITS][8];

/*
 * The delay and the reverb Groove sends to are the DSP Kit's since
 * 29 November 2026 (`user/kits/dsp/dsp.h`, `docs/mediagraph.md` G2): one
 * copy, which the audio server's graph runs too. They moved line for line,
 * and Groove sounds the same.
 */
#include "../dsp/dsp.h"

#endif

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The DSP Kit on this machine (`user/kits/dsp/`, `docs/mediagraph.md` G2).
 *
 *   build/host/test_dsp           natively: NEON on this Mac
 *   build/host/test_dsp_x86       -arch x86_64: SSE2, through Rosetta
 *
 * Each effect held to its formula, and each vector path to its scalar twin
 * to the bit, over every length from 0 to past a block so each tail and
 * each piece is taken:
 *
 *   - the mix's 32-bit samples to doubles and back: every edge value and a
 *     million others unchanged, rounding to nearest-even, out-of-range held,
 *     NaN silent;
 *   - a gain's ramp and its rest, a meter's peak and RMS on a sine;
 *   - the equalizer's response from its coefficients against the
 *     Cookbook's own promises (a bell's gain at its centre, a shelf's at DC
 *     or Nyquist, a low-pass's Q at its corner, a notch's nothing), and a
 *     tone through it measured against that response;
 *   - the compressor's curve against the formula, a steady level coming
 *     out where the curve says, and its attack's time constant;
 *   - the limiter: nothing above the ceiling, ever, through spikes and
 *     noise, and a quiet signal through it unchanged, exactly its latency
 *     late;
 *   - the delay and the reverb, moved from the Synth Kit, against hashes of
 *     what `synth_dsp.c` made before the move (0.12.154);
 *   - and the time each effect takes on a period, both ways, printed.
 *
 * Compiled with `-ffp-contract=off`, which is what GCC does by itself under
 * `-std=c11`: clang would otherwise fuse a multiply into an add in one path
 * and not the other, and the twins would differ by a rounding.
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "dsp.h"

static int failures, checks;

#define CHECK(cond, ...) do { checks++; if (!(cond)) { failures++; \
    printf("FAIL: "); printf(__VA_ARGS__); printf("\n"); } } while (0)

static uint32_t seed = 0x2F6B3A91u;

static uint32_t next(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

static double noise(void)
{
    return (double)next() / 2147483648.0 - 1.0;
}

static double now(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

#define PI 3.141592653589793

/* Two buffers of interleaved stereo, the same, for the twins. */
#define MOST 3000u
static double a[MOST * 2], b[MOST * 2];

static void fill_noise(unsigned frames, double scale)
{
    for (unsigned i = 0; i < frames * 2u; i++) a[i] = b[i] = noise() * scale;
}

static bool same(const double *x, const double *y, unsigned values)
{
    return memcmp(x, y, values * sizeof(double)) == 0;
}

/* ------------------------------------------------------------ samples */

static void check_samples(void)
{
    static const int32_t edges[] = {
        0, 1, -1, 2, -2, 255, -256, 32767, -32768, 8388607, -8388608,
        2147483647, -2147483647 - 1, 2147483646, -2147483647, 1 << 30, -(1 << 30),
    };
    static int32_t s[4096], back[4096], back_scalar[4096];
    static double d[4096], d_scalar[4096];
    unsigned n = sizeof edges / sizeof edges[0];
    bool round_trip = true, twins = true;

    for (unsigned i = 0; i < n; i++) s[i] = edges[i];

    for (int round = 0; round < 256; round++) {
        unsigned count = round == 0 ? n : 4096u;

        if (round > 0) for (unsigned i = 0; i < count; i++) s[i] = (int32_t)next();

        dsp_from_s32(d, s, count);
        dsp_from_s32_scalar(d_scalar, s, count);
        twins = twins && same(d, d_scalar, count);
        dsp_to_s32(back, d, count);
        dsp_to_s32_scalar(back_scalar, d, count);
        twins = twins && memcmp(back, back_scalar, count * 4u) == 0;
        round_trip = round_trip && memcmp(back, s, count * 4u) == 0;
    }

    CHECK(round_trip, "a 32-bit sample through doubles came back different");
    CHECK(twins, "the conversions' lanes and their scalar twins differ");

    /* Rounding, holding, and NaN, at every tail length. */
    double in[] = {
        0.5 / 2147483648.0, 1.5 / 2147483648.0, 2.5 / 2147483648.0, -0.5 / 2147483648.0,
        -1.5 / 2147483648.0, 0.49 / 2147483648.0, 1.0, 2.0, -1.0, -3.0, NAN, INFINITY,
        -INFINITY, 0.999999999, -0.999999999, (2147483646.5) / 2147483648.0,
    };
    int32_t want[] = {
        0, 2, 2, 0, -2, 0, 2147483647, 2147483647, -2147483647 - 1, -2147483647 - 1, 0,
        2147483647, -2147483647 - 1, 2147483646, -2147483646, 2147483646,
    };
    unsigned m = sizeof in / sizeof in[0];
    int32_t got[16], got_scalar[16];

    for (unsigned len = 0; len <= m; len++) {
        memset(got, 0x55, sizeof got);
        memset(got_scalar, 0x55, sizeof got_scalar);
        dsp_to_s32(got, in, len);
        dsp_to_s32_scalar(got_scalar, in, len);
        CHECK(memcmp(got, got_scalar, sizeof got) == 0,
              "to 32 bits: the lanes and the twin differ over %u values", len);
    }

    dsp_to_s32(got, in, m);

    for (unsigned i = 0; i < m; i++) {
        CHECK(got[i] == want[i], "to 32 bits: %.17g gave %d, not %d", in[i], got[i], want[i]);
    }

    /* A mix node's sum. */
    for (unsigned len = 0; len <= 41; len++) {
        double acc[41], acc_s[41], x[41];

        for (unsigned i = 0; i < len; i++) { acc[i] = acc_s[i] = noise(); x[i] = noise(); }

        dsp_mix_add(acc, x, 0.7071, len);
        dsp_mix_add_scalar(acc_s, x, 0.7071, len);
        CHECK(same(acc, acc_s, len), "a mix's sum: the lanes and the twin differ at %u", len);
    }
}

/* ------------------------------------------------------------ gain, meter */

static void check_gain(void)
{
    struct dsp_gain g1, g2;

    for (unsigned len = 0; len <= 70; len++) {
        fill_noise(len, 1.0);
        dsp_gain_init(&g1, 0.25, 1.5);
        dsp_gain_init(&g2, 0.25, 1.5);
        dsp_gain_set(&g1, 1.0, 0.0);
        dsp_gain_set(&g2, 1.0, 0.0);
        dsp_gain_process(&g1, a, len);
        dsp_gain_process_scalar(&g2, b, len);
        CHECK(same(a, b, len * 2u), "a gain's ramp: the lanes and the twin differ at %u", len);
        dsp_gain_process(&g1, a, len);
        dsp_gain_process_scalar(&g2, b, len);
        CHECK(same(a, b, len * 2u), "a gain at rest: the lanes and the twin differ at %u", len);
    }

    /* The ramp starts beside where it was and ends where it was sent. */
    for (unsigned i = 0; i < 100u * 2u; i++) a[i] = 1.0;

    dsp_gain_init(&g1, 0.0, 0.0);
    dsp_gain_set(&g1, 1.0, 0.5);
    dsp_gain_process(&g1, a, 100);
    CHECK(fabs(a[0] - 0.01) < 1e-12 && fabs(a[1] - 0.005) < 1e-12 &&
          fabs(a[198] - 1.0) < 1e-12 && fabs(a[199] - 0.5) < 1e-12,
          "a ramp from 0 to (1, 0.5) went %g %g .. %g %g", a[0], a[1], a[198], a[199]);

    /* Unity is no change at all. */
    fill_noise(64, 1.0);
    dsp_gain_init(&g1, 1.0, 1.0);
    dsp_gain_process(&g1, a, 64);
    CHECK(same(a, b, 128), "a gain at unity changed the sound");

    /* A meter on a sine at full scale on the left and half on the right. */
    struct dsp_meter m1, m2;
    struct dsp_level lv;
    unsigned n = 48000;
    static double sine[48000 * 2];

    for (unsigned i = 0; i < n; i++) {
        sine[2u * i] = sin(2 * PI * 1000.0 * i / 48000.0);
        sine[2u * i + 1u] = 0.5 * sine[2u * i];
    }

    dsp_meter_init(&m1);
    dsp_meter_init(&m2);

    for (unsigned at = 0, step = 1; at < n; at += step, step = step % 37u + 1u) {
        unsigned k = at + step > n ? n - at : step;

        dsp_meter_process(&m1, sine + 2u * at, k);
        dsp_meter_process_scalar(&m2, sine + 2u * at, k);
    }

    CHECK(memcmp(&m1, &m2, sizeof m1) == 0, "a meter: the lanes and the twin differ");
    dsp_meter_take(&m1, &lv);
    CHECK(lv.frames == n && fabs(lv.peak[0] - 1.0) < 1e-9 && fabs(lv.peak[1] - 0.5) < 1e-9,
          "a meter's peaks on a sine: %g %g", lv.peak[0], lv.peak[1]);
    CHECK(fabs(lv.rms[0] - sqrt(0.5)) < 1e-9 && fabs(lv.rms[1] - sqrt(0.5) / 2) < 1e-9,
          "a meter's RMS on a sine: %g %g, not %g %g", lv.rms[0], lv.rms[1],
          sqrt(0.5), sqrt(0.5) / 2);
    CHECK(m1.frames == 0 && m1.peak[0] == 0, "a meter taken did not start again");
}

/* ------------------------------------------------------------ the equalizer */

/* A tone's RMS through an effect, after it has settled, over whole cycles. */
static double tone_db(struct dsp_eq *eq, double freq, uint32_t rate)
{
    static double buf[96000 * 2];
    unsigned n = rate;                      /* a second */
    double sum_in = 0, sum_out = 0;

    for (unsigned i = 0; i < n; i++) {
        buf[2u * i] = buf[2u * i + 1u] = 0.25 * sin(2 * PI * freq * i / rate);
    }

    for (unsigned at = 0; at < n; at += 256) {
        dsp_eq_process(eq, buf + 2u * at, n - at < 256 ? n - at : 256);
    }

    for (unsigned i = n / 2; i < n; i++) {
        double x = 0.25 * sin(2 * PI * freq * i / rate);

        sum_in += x * x;
        sum_out += buf[2u * i] * buf[2u * i];
    }

    return 10 * log10(sum_out / sum_in);
}

static void check_eq(void)
{
    const uint32_t rate = 48000;
    struct dsp_eq e1, e2;

    /* The Cookbook's promises, from the coefficients. */
    struct { uint32_t kind; double freq, gain, q, at, want; const char *what; } promise[] = {
        { DSP_BAND_PEAK, 1000, -12, 1.0, 1000, -12, "a bell's centre" },
        { DSP_BAND_PEAK, 250, 9, 2.0, 250, 9, "a bell's centre" },
        { DSP_BAND_LOW_SHELF, 200, 6, 0.707, 1, 6, "a low shelf at DC" },
        { DSP_BAND_HIGH_SHELF, 4000, -8, 0.707, 23999, -8, "a high shelf at Nyquist" },
        { DSP_BAND_LOW_PASS, 2000, 0, 2.0, 2000, 6.0206, "a low-pass's corner, 20 log Q" },
        { DSP_BAND_HIGH_PASS, 100, 0, 0.7071067811865476, 100, -3.0103, "a high-pass's corner" },
        { DSP_BAND_BAND_PASS, 3000, 0, 1.0, 3000, 0, "a band-pass's centre" },
        { DSP_BAND_LOW_PASS, 1000, 0, 0.707, 1, 0, "a low-pass at DC" },
    };

    for (unsigned i = 0; i < sizeof promise / sizeof promise[0]; i++) {
        struct dsp_band band = { promise[i].kind, promise[i].freq, promise[i].gain, promise[i].q };
        double got;

        dsp_eq_init(&e1, rate);
        dsp_eq_set(&e1, 3, &band);
        got = dsp_eq_response_db(&e1, promise[i].at);
        CHECK(fabs(got - promise[i].want) < 0.01, "%s: %.4f dB, not %.4f", promise[i].what,
              got, promise[i].want);
    }

    struct dsp_band notch = { DSP_BAND_NOTCH, 1000, 0, 4.0 };

    dsp_eq_init(&e1, rate);
    dsp_eq_set(&e1, 0, &notch);
    CHECK(dsp_eq_response_db(&e1, 1000) < -100, "a notch let its own frequency through");

    /* A 1 kHz tone through a 12 dB cut at 1 kHz comes out 12 dB down, as
     * the design's own test says; a 100 Hz one by what the curve says. */
    struct dsp_band cut = { DSP_BAND_PEAK, 1000, -12, 1.4, };
    struct dsp_band shelf = { DSP_BAND_HIGH_SHELF, 6000, 4, 0.707 };
    double want, got;

    for (int f = 0; f < 3; f++) {
        double freq = f == 0 ? 1000 : f == 1 ? 100 : 9000;

        dsp_eq_init(&e1, rate);
        dsp_eq_set(&e1, 0, &cut);
        dsp_eq_set(&e1, 5, &shelf);
        want = dsp_eq_response_db(&e1, freq);
        got = tone_db(&e1, freq, rate);
        CHECK(fabs(got - want) < 0.05, "a %g Hz tone came out %.3f dB, the curve says %.3f",
              freq, got, want);
    }

    CHECK(fabs(dsp_eq_response_db(&e1, 1000) - (-12)) < 0.05,
          "a 12 dB cut at 1 kHz is not 12 dB down");

    /* Off is a wire, exactly. */
    fill_noise(500, 1.0);
    dsp_eq_init(&e1, rate);
    dsp_eq_process(&e1, a, 500);
    CHECK(same(a, b, 1000), "an equalizer with every band off changed the sound");

    /* A band that is not one changes nothing. */
    struct dsp_band bad = { DSP_BAND_KINDS, 1000, 0, 1 };

    CHECK(!dsp_eq_set(&e1, 0, &bad) && !dsp_eq_set(&e1, DSP_EQ_BANDS, &cut),
          "a band that is not one was taken");

    /* The twins, every band, of every kind, with a preamp, random settings, every length. */
    for (unsigned len = 0; len <= 1300; len += (len < 40 ? 1 : 97)) {
        dsp_eq_init(&e1, rate);
        dsp_eq_init(&e2, rate);

        for (unsigned k = 0; k < DSP_EQ_BANDS; k++) {
            struct dsp_band band = {
                1u + (next() % (DSP_BAND_KINDS - 1u)),
                20.0 * pow(1000.0, (next() % 1000u) / 1000.0),
                (double)(next() % 48u) - 24.0,
                0.3 + (next() % 100u) / 20.0,
            };

            dsp_eq_set(&e1, k, &band);
            dsp_eq_set(&e2, k, &band);
        }

        dsp_eq_set_preamp(&e1, -7.5);
        dsp_eq_set_preamp(&e2, -7.5);
        fill_noise(len, 0.5);
        dsp_eq_process(&e1, a, len);
        dsp_eq_process_scalar(&e2, b, len);
        dsp_eq_process(&e1, a, len);
        dsp_eq_process_scalar(&e2, b, len);
        CHECK(same(a, b, len * 2u) && memcmp(e1.z1, e2.z1, sizeof e1.z1) == 0,
              "the equalizer's lanes and its twin differ at %u frames", len);
    }
}

/* ------------------------------------------------------------ the compressor */

static void check_compressor(void)
{
    const uint32_t rate = 48000;
    struct dsp_compressor *c1 = malloc(sizeof *c1), *c2 = malloc(sizeof *c2);
    struct dsp_compressor_params p = {
        .threshold_db = -20, .ratio = 4, .knee_db = 0,
        .attack_ms = 2, .release_ms = 100, .makeup_db = 3,
    };

    /* The curve: below the threshold nothing; above it a quarter as much. */
    CHECK(dsp_compressor_curve(&p, -30) == -30, "the curve moved a level below the threshold");
    CHECK(fabs(dsp_compressor_curve(&p, -8) - (-20 + 12.0 / 4)) < 1e-12,
          "-8 dB at 4:1 over -20 came out %g", dsp_compressor_curve(&p, -8));

    /* A knee is continuous at its two edges and meets both lines. */
    struct dsp_compressor_params k = p;

    k.knee_db = 10;
    CHECK(fabs(dsp_compressor_curve(&k, -25) - (-25)) < 1e-12 &&
          fabs(dsp_compressor_curve(&k, -15) - (-20 + 5.0 / 4)) < 1e-12,
          "the knee does not meet the lines at its edges");
    CHECK(dsp_compressor_curve(&k, -20) < -20 && dsp_compressor_curve(&k, -20) > -20 - 10.0 / 4,
          "the knee's middle is not between the lines");

    /* A steady level settles where the curve says, plus the make-up. */
    static double buf[48000 * 2];
    double levels[] = { 0.5, 0.05, 0.01, 0.9 };

    for (unsigned j = 0; j < 4; j++) {
        dsp_compressor_init(c1, rate);
        dsp_compressor_set(c1, &p);

        for (unsigned i = 0; i < 48000u * 2u; i++) buf[i] = levels[j];

        dsp_compressor_process(c1, buf, 48000);

        double in_db = 20 * log10(levels[j]);
        double out_db = 20 * log10(buf[2u * 47999u]);
        double want = dsp_compressor_curve(&p, in_db) + p.makeup_db;

        CHECK(fabs(out_db - want) < 0.01, "a steady %.1f dB came out %.3f, the curve says %.3f",
              in_db, out_db, want);
    }

    /* The attack: a step from silence to -8 dB reaches 1 - 1/e of its
     * reduction, -9 dB, in the attack time. */
    dsp_compressor_init(c1, rate);
    dsp_compressor_set(c1, &p);

    unsigned att = (unsigned)(p.attack_ms * 0.001 * rate);

    for (unsigned i = 0; i < att * 2u; i++) buf[i] = dsp_db_to_gain(-8);

    dsp_compressor_process(c1, buf, att);

    double want_gs = -9.0 * (1 - exp(-1.0));

    CHECK(fabs(c1->reduction_db - want_gs) < 0.05, "after the attack time the reduction was "
          "%.3f dB, not %.3f", c1->reduction_db, want_gs);

    /* The twins, over noise that comes and goes, at every length. */
    for (unsigned len = 0; len <= 2600; len += (len < 40 ? 1 : 131)) {
        dsp_compressor_init(c1, rate);
        dsp_compressor_init(c2, rate);
        dsp_compressor_set(c1, &k);
        dsp_compressor_set(c2, &k);

        for (unsigned i = 0; i < len; i++) {
            double env = (i / 300u) % 2u ? 0.9 : 0.02;

            a[2u * i] = b[2u * i] = noise() * env;
            a[2u * i + 1u] = b[2u * i + 1u] = noise() * env * 0.7;
        }

        dsp_compressor_process(c1, a, len);
        dsp_compressor_process_scalar(c2, b, len);
        CHECK(same(a, b, len * 2u) && c1->reduction_db == c2->reduction_db,
              "the compressor's lanes and its twin differ at %u frames", len);
    }

    free(c1);
    free(c2);
}

/* ------------------------------------------------------------ the limiter */

static void check_limiter(void)
{
    const uint32_t rate = 48000;
    struct dsp_limiter *l1 = malloc(sizeof *l1), *l2 = malloc(sizeof *l2);
    struct dsp_limiter_params p = { .ceiling_db = -3, .release_ms = 40, .lookahead_ms = 2 };
    static double buf[96000 * 2], keep[96000 * 2];
    unsigned n = 96000;

    /* Noise, spikes ten times the ceiling, a square that jumps. */
    for (unsigned i = 0; i < n; i++) {
        double v = noise() * ((i / 4000u) % 3u == 0 ? 2.0 : 0.3);

        if (next() % 500u == 0) v = (next() & 1u) ? 7.0 : -7.0;
        if (i > 80000 && i < 82000) v = ((i / 50u) & 1u) ? 1.5 : -1.5;

        buf[2u * i] = v;
        buf[2u * i + 1u] = v * 0.8 + noise() * 0.1;
    }

    dsp_limiter_init(l1, rate);
    dsp_limiter_set(l1, &p);

    double ceiling = dsp_db_to_gain(-3), worst = 0;

    for (unsigned at = 0, step = 1; at < n; at += step, step = step * 3u % 1499u + 1u) {
        dsp_limiter_process(l1, buf + 2u * at, at + step > n ? n - at : step);
    }

    for (unsigned i = 0; i < n * 2u; i++) {
        if (fabs(buf[i]) > worst) worst = fabs(buf[i]);
    }

    CHECK(worst <= ceiling, "the limiter let %.9f through a ceiling of %.9f", worst, ceiling);
    CHECK(l1->clamped == 0, "the limiter's average let %llu samples past the ceiling, and only "
          "the clamp after it held them", (unsigned long long)l1->clamped);
    CHECK(worst > ceiling * 0.9, "the limiter held the loudest at %.4f, far under %.4f",
          worst, ceiling);

    /* Quiet passes untouched, exactly the latency late. */
    unsigned lat;

    dsp_limiter_init(l1, rate);
    dsp_limiter_set(l1, &p);
    lat = dsp_limiter_latency(l1);
    CHECK(lat == 96, "two milliseconds at 48 kHz are %u frames of latency, not 96", lat);

    for (unsigned i = 0; i < 4000u * 2u; i++) buf[i] = keep[i] = noise() * 0.5;

    dsp_limiter_process(l1, buf, 4000);

    bool untouched = true;

    for (unsigned i = 0; i < 4000u * 2u; i++) {
        double w = i < lat * 2u ? 0.0 : keep[i - lat * 2u];

        if (buf[i] != w) untouched = false;
    }

    CHECK(untouched, "a signal under the ceiling did not come through untouched and %u late", lat);

    /* The twins. */
    for (unsigned len = 0; len <= 2600; len += (len < 40 ? 1 : 131)) {
        dsp_limiter_init(l1, rate);
        dsp_limiter_init(l2, rate);
        dsp_limiter_set(l1, &p);
        dsp_limiter_set(l2, &p);
        fill_noise(len, 1.6);
        dsp_limiter_process(l1, a, len);
        dsp_limiter_process_scalar(l2, b, len);
        CHECK(same(a, b, len * 2u) && l1->held == l2->held && l1->clamped == l2->clamped,
              "the limiter's lanes and its twin differ at %u frames", len);
    }

    free(l1);
    free(l2);
}

/* ------------------------------------------------------------ delay and reverb */

static uint64_t fnv(const void *p, size_t n, uint64_t h)
{
    const unsigned char *bytes = p;

    for (size_t i = 0; i < n; i++) {
        h ^= bytes[i];
        h *= 0x100000001b3ull;
    }

    return h;
}

/*
 * What the Synth Kit's `synth_delay_process` and `synth_reverb_process`
 * made of this input, hashed, before they moved here: worked out once from
 * 0.12.154's `synth_dsp.c` with `-ffp-contract=off`, natively and through
 * Rosetta, which agreed.
 */
#define GOLDEN_DELAY    0x5ccd95376b3bd291ull
#define GOLDEN_REVERB   0x96e20345446c4c28ull

static void check_space(void)
{
    enum { N = 8192 };
    static struct dsp_delay d;
    static struct dsp_reverb rv;
    static double in[N], l[N], r[N];
    uint32_t saved = seed;

    seed = 0x1234567u;

    for (int i = 0; i < N; i++) in[i] = i < 2000 ? noise() * 0.5 : 0;

    seed = saved;
    dsp_delay_clear(&d);
    dsp_reverb_clear(&rv);
    memset(l, 0, sizeof l);
    memset(r, 0, sizeof r);

    for (int off = 0; off < N; off += 512) {
        dsp_delay_send(&d, in, l, r, off, 512, 3000, 0.6, 0.4, 0.8);
    }

    uint64_t h = fnv(r, sizeof r, fnv(l, sizeof l, 0xcbf29ce484222325ull));

    CHECK(h == GOLDEN_DELAY, "the delay is not the Synth Kit's: 0x%016llx",
          (unsigned long long)h);

    memset(l, 0, sizeof l);
    memset(r, 0, sizeof r);

    for (int off = 0; off < N; off += 512) {
        dsp_reverb_send(&rv, in, l, r, off, 512, 0.8, 0.5, 0.9);
    }

    h = fnv(r, sizeof r, fnv(l, sizeof l, 0xcbf29ce484222325ull));
    CHECK(h == GOLDEN_REVERB, "the reverb is not the Synth Kit's: 0x%016llx",
          (unsigned long long)h);

    /* As effects in a path: the dry sound is there, and an echo `time` later. */
    static double x[48000 * 2];
    struct dsp_delay_params dp = { .time_ms = 250, .feedback = 0, .damp = 0, .mix = 0.5 };

    memset(x, 0, sizeof x);
    x[0] = x[1] = 1.0;
    dsp_delay_clear(&d);
    dsp_delay_run(&d, 48000, &dp, x, 48000);

    double echo = fabs(x[2u * 12000u]) + fabs(x[2u * 12000u + 1u]);

    CHECK(x[0] == 1.0 && x[1] == 1.0 && echo > 0.4,
          "an impulse through a 250 ms delay: dry %g %g, echo %g", x[0], x[1], echo);

    struct dsp_reverb_params rp = { .size = 0.7, .damp = 0.5, .mix = 0.5 };
    double tail = 0;

    memset(x, 0, sizeof x);
    x[0] = x[1] = 1.0;
    dsp_reverb_init(&rv, 48000);
    CHECK(rv.combs[0][7].len == 1760 && rv.combs[1][7].len == 1785,
          "the room at 48 kHz: combs %d and %d, not 1760 and 1785",
          rv.combs[0][7].len, rv.combs[1][7].len);
    dsp_reverb_run(&rv, &rp, x, 48000);

    for (unsigned i = 4800u * 2u; i < 48000u * 2u; i++) tail += x[i] * x[i];

    CHECK(x[0] == 1.0 && tail > 1e-4, "an impulse through the reverb left no tail (%g)", tail);
}

/* ------------------------------------------------------------ time */

static void timing(void)
{
    const uint32_t rate = 48000;
    const unsigned period = 256, rounds = 20000;
    struct dsp_eq eq;
    struct dsp_compressor *c = malloc(sizeof *c);
    struct dsp_limiter *l = malloc(sizeof *l);
    struct dsp_gain g;
    double t0, vec, sca;

    dsp_eq_init(&eq, rate);

    for (unsigned k = 0; k < DSP_EQ_BANDS; k++) {
        struct dsp_band band = { DSP_BAND_PEAK, 60.0 * pow(2.0, k), 3, 1 };

        dsp_eq_set(&eq, k, &band);
    }

    dsp_compressor_init(c, rate);
    dsp_limiter_init(l, rate);
    dsp_gain_init(&g, 0.5, 0.5);
    fill_noise(period, 0.5);

#define TIME(label, call_vec, call_sca) \
    t0 = now(); for (unsigned i = 0; i < rounds; i++) { call_vec; } vec = now() - t0; \
    t0 = now(); for (unsigned i = 0; i < rounds; i++) { call_sca; } sca = now() - t0; \
    printf("  %-26s %7.2f us a period, %7.2f a sample at a time (%.1fx)\n", label, \
           vec / rounds * 1e6, sca / rounds * 1e6, sca / vec);

    printf("A %u-frame period at 48 kHz, which lasts %.0f us:\n", period, period * 1e6 / rate);
    TIME("an equalizer of 8 bells", dsp_eq_process(&eq, a, period),
         dsp_eq_process_scalar(&eq, b, period));
    TIME("a compressor", dsp_compressor_process(c, a, period),
         dsp_compressor_process_scalar(c, b, period));
    TIME("a limiter", dsp_limiter_process(l, a, period),
         dsp_limiter_process_scalar(l, b, period));
    TIME("a gain", dsp_gain_process(&g, a, period), dsp_gain_process_scalar(&g, b, period));

    static int32_t s[512];

    TIME("32 bits to doubles and back", (dsp_from_s32(a, s, 512), dsp_to_s32(s, a, 512)),
         (dsp_from_s32_scalar(b, s, 512), dsp_to_s32_scalar(s, b, 512)));

    free(c);
    free(l);
}

int main(void)
{
    check_samples();
    check_gain();
    check_eq();
    check_compressor();
    check_limiter();
    check_space();

    if (failures) {
        printf("FAIL: %d of %d checks on the DSP Kit\n", failures, checks);
        return 1;
    }

    timing();
    printf("PASS: %d checks on the DSP Kit (32 bits through doubles unchanged, a gain's "
           "ramp, a meter, the equalizer to the Cookbook and a tone through it, the "
           "compressor's curve and attack, nothing past the limiter's ceiling, the delay "
           "and reverb as the Synth Kit had them, every vector path to its scalar twin)\n",
           checks);
    return 0;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The spectrum's 31 bands against what they are meant to say
 * (`user/include/audiobands.h`, `docs/player.md` P10a).
 *
 *   - a full-scale sine at each band's centre reads 0 dB in that band, to a
 *     decibel, and at least 20 dB less two bands away either side - the
 *     whole of what makes 31 bars a picture of the sound rather than a hill
 *     (15 dB below the 20 kHz band at 48 kHz, which sits close enough to
 *     Nyquist that the bilinear map widens its lower skirt);
 *   - the RMS and the peak of a full-scale sine are 0 dB, and of half scale
 *     -6 dB;
 *   - silence, and a period with nothing in it, read the floor;
 *   - at 44.1 kHz the 20 kHz band is not measured, and says the floor;
 *   - the vector loop and the scalar one give the same numbers, to a
 *     hundredth of a decibel, over noise in periods of odd lengths;
 *   - and what a second of 48 kHz sound costs each way, printed.
 *
 * Built twice, as `test_pack` is: natively (NEON) and `-arch x86_64` (SSE
 * under Rosetta).
 */

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "audiobands.h"

static int failures, checks;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("FAIL: %s\n", what);
    }
}

static uint32_t seed = 0x6C1F2A3Bu;

static float noise(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return (float)((double)seed / 4294967295.0 * 2.0 - 1.0);
}

/* `frames` of a sine at `hz` and `amp`, both channels, from phase `*t`. */
static void sine(float *lr, uint32_t frames, double hz, double amp,
                 uint32_t rate, uint64_t *t)
{
    uint32_t i;

    for (i = 0; i < frames; i++, (*t)++) {
        float s = (float)(amp * sin(2.0 * 3.14159265358979323846 * hz * (double)*t / rate));
        lr[2 * i] = lr[2 * i + 1] = s;
    }
}

/* One second to settle the filters, then a quarter of a second measured. */
static void measure_tone(struct audio_bands *b, double hz, double amp, uint32_t rate,
                         int16_t bands[AUDIO_BANDS], int16_t rms[2], int16_t peak[2])
{
    static float lr[2 * 1024];
    uint64_t t = 0;
    uint32_t done;

    audio_bands_prepare(b, rate);
    for (done = 0; done < rate; done += 1024) {
        sine(lr, 1024, hz, amp, rate, &t);
        audio_bands_run(b, lr, 1024);
    }
    audio_bands_take(b, bands, rms, peak);
    for (done = 0; done < rate / 4; done += 1024) {
        sine(lr, 1024, hz, amp, rate, &t);
        audio_bands_run(b, lr, 1024);
    }
    audio_bands_take(b, bands, rms, peak);
}

int main(void)
{
    static struct audio_bands b, s;
    int16_t bands[AUDIO_BANDS], rms[2], peak[2];
    int16_t sb[AUDIO_BANDS], srms[2], speak[2];
    char what[160];
    unsigned k;
    int worst_centre = 0, worst_two = -9600;

    /* Each band's own tone, at 48 kHz. */
    for (k = 0; k < AUDIO_BANDS; k++) {
        int centre, away, apart;

        measure_tone(&b, audio_band_centre(k), 1.0, 48000, bands, rms, peak);
        centre = bands[k];
        away = AUDIO_BANDS_FLOOR;
        if (k >= 2 && bands[k - 2] > away) {
            away = bands[k - 2];
        }
        if (k + 2 < AUDIO_BANDS && bands[k + 2] > away) {
            away = bands[k + 2];
        }
        if (abs(centre) > abs(worst_centre)) {
            worst_centre = centre;
        }
        if (away - centre > worst_two) {
            worst_two = away - centre;
        }

        snprintf(what, sizeof(what), "%.0f Hz reads %.2f dB in its band", audio_band_centre(k),
                 centre / 100.0);
        check(centre > -100 && centre < 100, what);
        snprintf(what, sizeof(what), "%.0f Hz reads %.2f dB two bands away, %.2f below its own",
                 audio_band_centre(k), away / 100.0, (centre - away) / 100.0);
        /* Under 0.4 of the rate, 20 dB; the 20 kHz band at 48 kHz is near
         * enough to Nyquist that the bilinear map widens its lower skirt,
         * and 15 is what it can say. */
        apart = (k + 2 < AUDIO_BANDS && audio_band_centre(k + 2) > 0.4 * 48000) ? 1500 : 2000;
        check(centre - away >= apart, what);
    }
    printf("audiobands: each centre within %.2f dB of 0; two bands away at least %.1f dB down\n",
           worst_centre / 100.0, -worst_two / 100.0);

    /* RMS and peak. */
    measure_tone(&b, 1000.0, 1.0, 48000, bands, rms, peak);
    check(abs(rms[0]) <= 5 && abs(rms[1]) <= 5, "a full-scale sine's RMS is 0 dB");
    check(abs(peak[0]) <= 5 && abs(peak[1]) <= 5, "a full-scale sine's peak is 0 dB");
    measure_tone(&b, 1000.0, 0.5, 48000, bands, rms, peak);
    check(abs(rms[0] + 602) <= 5, "half scale's RMS is -6 dB");
    check(abs(peak[0] + 602) <= 5, "half scale's peak is -6 dB");
    check(abs(bands[17] + 602) <= 100, "half scale reads -6 dB in the 1 kHz band");
    printf("audiobands: 1 kHz at half scale - RMS %.2f dB, peak %.2f, band %.2f\n",
           rms[0] / 100.0, peak[0] / 100.0, bands[17] / 100.0);

    /* Silence, and a period with nothing in it. */
    {
        static float zero[2 * 512];

        audio_bands_prepare(&b, 48000);
        audio_bands_run(&b, zero, 512);
        audio_bands_take(&b, bands, rms, peak);
        check(bands[0] == AUDIO_BANDS_FLOOR && bands[20] == AUDIO_BANDS_FLOOR &&
              rms[0] == AUDIO_BANDS_FLOOR && peak[1] == AUDIO_BANDS_FLOOR,
              "silence reads the floor");
        audio_bands_take(&b, bands, rms, peak);
        check(bands[15] == AUDIO_BANDS_FLOOR && rms[1] == AUDIO_BANDS_FLOOR,
              "a period with nothing in it reads the floor");
    }

    /* 20 kHz at 44.1 kHz is past 0.45 of the rate. */
    measure_tone(&b, 16000.0, 1.0, 44100, bands, rms, peak);
    check(b.on == 30, "at 44.1 kHz thirty bands are measured");
    check(bands[30] == AUDIO_BANDS_FLOOR, "at 44.1 kHz the 20 kHz band says the floor");
    check(abs(bands[29]) < 100, "at 44.1 kHz 16 kHz still reads 0 dB");

    /* Vector against scalar, over noise in periods of odd lengths. */
    {
        static float lr[2 * 1500];
        int differ = 0, n;

        audio_bands_prepare(&b, 48000);
        audio_bands_prepare(&s, 48000);
        for (n = 0; n < 200; n++) {
            uint32_t frames = 1 + (uint32_t)(n * 37 % 1500), i;

            for (i = 0; i < 2 * frames; i++) {
                lr[i] = noise() * (n % 3 == 0 ? 0.01f : 0.7f);
            }
            audio_bands_run(&b, lr, frames);
            audio_bands_run_scalar(&s, lr, frames);
            audio_bands_take(&b, bands, rms, peak);
            audio_bands_take(&s, sb, srms, speak);
            for (k = 0; k < AUDIO_BANDS; k++) {
                int d = abs(bands[k] - sb[k]);

                differ = d > differ ? d : differ;
            }
            differ = abs(rms[0] - srms[0]) > differ ? abs(rms[0] - srms[0]) : differ;
            differ = abs(peak[1] - speak[1]) > differ ? abs(peak[1] - speak[1]) : differ;
        }
        snprintf(what, sizeof(what), "the vector loop is the scalar one (%d hundredths apart)",
                 differ);
        check(differ <= 1, what);
    }

    /* The cost of a second of sound. */
    {
        static float lr[2 * 48000];
        struct timespec a, z;
        double vec, sca;
        uint32_t i;

        for (i = 0; i < 2 * 48000; i++) {
            lr[i] = noise() * 0.5f;
        }
        audio_bands_prepare(&b, 48000);
        clock_gettime(CLOCK_MONOTONIC, &a);
        audio_bands_run(&b, lr, 48000);
        clock_gettime(CLOCK_MONOTONIC, &z);
        vec = (z.tv_sec - a.tv_sec) * 1e3 + (z.tv_nsec - a.tv_nsec) / 1e6;
        audio_bands_prepare(&s, 48000);
        clock_gettime(CLOCK_MONOTONIC, &a);
        audio_bands_run_scalar(&s, lr, 48000);
        clock_gettime(CLOCK_MONOTONIC, &z);
        sca = (z.tv_sec - a.tv_sec) * 1e3 + (z.tv_nsec - a.tv_nsec) / 1e6;
        audio_bands_take(&b, bands, rms, peak);
        printf("audiobands: a second of 48 kHz sound in %.2f ms vector, %.2f ms scalar\n",
               vec, sca);
    }

    printf("%s: %d checks on the spectrum's bands\n", failures ? "FAIL" : "PASS", checks);
    return failures ? 1 : 0;
}

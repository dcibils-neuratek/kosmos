/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "develop.h"
#include "effects.h"

typedef float f4 __attribute__((vector_size(16)));
typedef int32_t i4 __attribute__((vector_size(16)));

#define BLUR 1.2                /* the detail's radius, in the photograph's pixels */
#define LEAST_BLUR 0.6          /* and the least that shows, in the view's */
#define NOISE 0.06f             /* the largest difference taken for noise */

/* The values as the pixels use them. */
struct ready {
    f4 gain, slope, lift;
    f4 look[4];                 /* by column */
    float shadows, highlights, saturation, vibrance, sharpness, noise;
};

void gfx_develop_identity(struct gfx_develop *d)
{
    memset(d, 0, sizeof *d);
    for (int i = 0; i < 3; i++) d->look[i][i] = 1;
}

static struct ready prepare(const struct gfx_develop *d)
{
    float stops = 0.35f * d->temperature, light = powf(2, d->exposure);
    float black = -0.1f * d->blacks, slope = 1 / (1 - 0.2f * d->whites - black);
    float contrast = 1 + d->contrast;
    struct ready k = {
        .gain = { light * powf(2, stops), light * powf(2, -0.35f * d->tint), light * powf(2, -stops), 1 },
        .slope = (f4){ 0 } + slope * contrast,
        .lift = (f4){ 0 } + (-black * slope - 0.5f) * contrast + 0.5f,
        .shadows = d->shadows, .highlights = d->highlights / 4,
        .saturation = 1 + d->saturation, .vibrance = d->vibrance,
        .sharpness = 1.5f * d->sharpness, .noise = d->noise,
    };

    for (int c = 0; c < 4; c++) {
        k.look[c] = (f4){ d->look[0][c], d->look[1][c], d->look[2][c], 0 };
    }

    return k;
}

static inline f4 held(f4 v)
{
    i4 under = v > 0;

    v = (f4)((i4)v & under);

    i4 over = v > 1;

    return (f4)(((i4)v & ~over) | ((i4)((f4){ 1, 1, 1, 1 }) & over));
}

static inline float luma(f4 v)
{
    return 0.2126f * v[0] + 0.7152f * v[1] + 0.0722f * v[2];
}

static inline float least(float a, float b) { return a < b ? a : b; }
static inline float most(float a, float b) { return a > b ? a : b; }

static inline f4 grade(const struct ready *k, f4 v)
{
    float alpha = v[3], l, s;

    v *= k->gain;
    l = least(luma(v), 1);
    v = held(v * (1 + k->shadows * (1 - l) * (1 - l) + k->highlights * l) * k->slope + k->lift);

    l = luma(v);
    s = most(k->saturation + k->vibrance * (1 - most(most(v[0], v[1]), v[2]) + least(least(v[0], v[1]), v[2])), 0);
    v = held(l + (v - l) * s);
    v = held(k->look[0] * v[0] + k->look[1] * v[1] + k->look[2] * v[2] + k->look[3]);
    v[3] = alpha;
    return v;
}

static void read_row(const struct ready *k, const uint8_t *src, unsigned depth, unsigned w, f4 *out)
{
    for (unsigned x = 0; x < w; x++) {
        f4 v;

        if (depth == 16) {
            uint16_t p[4];

            __builtin_memcpy(p, src + (size_t)x * 8, sizeof p);
            v = (f4){ p[0], p[1], p[2], p[3] } * (1 / 65535.0f);
        } else {
            const uint8_t *p = src + (size_t)x * 4;

            v = (f4){ p[2], p[1], p[0], p[3] } * (1 / 255.0f);
        }

        out[x] = grade(k, v);
    }
}

/* A row with its vignette: `left` is its first pixel's distance across from the
 * middle, `down` its squared distance down, `scale` what makes a corner's 1. */
static void write_row(const f4 *in, float vignette, float left, float down, float scale, unsigned depth,
                      unsigned w, uint8_t *dst)
{
    for (unsigned x = 0; x < w; x++) {
        f4 v = in[x];

        if (vignette != 0) {
            float across = (float)x + left, alpha = v[3];

            v = held(v * (1 - 0.75f * vignette * (across * across + down) * scale));
            v[3] = alpha;
        }

        i4 q = __builtin_convertvector(v * (depth == 16 ? 65535.0f : 255.0f) + 0.5f, i4);

        if (depth == 16) {
            uint16_t p[4] = { (uint16_t)q[0], (uint16_t)q[1], (uint16_t)q[2], (uint16_t)q[3] };

            __builtin_memcpy(dst + (size_t)x * 8, p, sizeof p);
        } else {
            uint32_t p = (uint32_t)q[3] << 24 | (uint32_t)q[0] << 16 | (uint32_t)q[1] << 8 | (uint32_t)q[2];

            __builtin_memcpy(dst + (size_t)x * 4, &p, sizeof p);
        }
    }
}

/* `in` blurred along the row, its colour weighed by its alpha. */
static void blur_row(const f4 *in, unsigned w, const float *weight, long r, f4 *out)
{
    for (long x = 0; x < (long)w; x++) {
        f4 sum = { 0 };

        for (long i = -r; i <= r; i++) {
            long at = x + i < 0 ? 0 : x + i >= (long)w ? (long)w - 1 : x + i;
            f4 v = in[at];
            float alpha = v[3];

            v[3] = 1;
            sum += v * (alpha * weight[i + r]);
        }
        out[x] = sum;
    }
}

static inline f4 detail(const struct ready *k, f4 v, f4 sum)
{
    if (sum[3] <= 0) {
        return v;
    }

    f4 apart = v - sum / sum[3];
    float l = luma(apart) * (1 / NOISE);
    float noise = k->noise * most(1 - l * l, 0), alpha = v[3];

    v = held(v + apart * (k->sharpness * (1 - noise) - noise));
    v[3] = alpha;
    return v;
}

_Bool gfx_develop(const struct gfx_develop *d, const void *src, unsigned depth, size_t spitch,
                  void *dst, size_t dpitch, unsigned w, unsigned h, double scale,
                  const struct gfx_develop_part *of)
{
    struct ready k = prepare(d);
    uint32_t parts[2 * GFX_GAUSS_MOST + 1];
    struct gfx_develop_part whole = { 0, 0, (float)w, (float)h };
    const struct gfx_develop_part *part = of ? of : &whole;
    float weight[64], corner = 4 / (part->w * part->w + part->h * part->h);
    float left = 0.5f + part->x - part->w / 2;
    long r = 0, n = 1, read = 0;
    f4 *rows;

    if (k.sharpness > 0 || k.noise > 0) {
        r = (long)gfx_gauss_weights((float)fmin(fmax(BLUR * scale, LEAST_BLUR), 8), parts);
        n = 2 * r + 1;
        for (long i = 0; i < n; i++) weight[i] = (float)parts[i] / 32768.0f;
    }

    /* The last `n` rows graded, the same rows blurred, and one to finish. */
    rows = malloc(((size_t)n * 2 + 1) * w * sizeof *rows);

    if (rows == NULL) {
        return 0;
    }

    f4 *blurred = rows + (size_t)n * w, *out = blurred + (size_t)n * w;

    for (long y = 0; y < (long)h; y++) {
        float down = (float)y + 0.5f + part->y - part->h / 2;
        const f4 *done;

        for (; read < (long)h && read <= y + r; read++) {
            f4 *row = rows + (size_t)(read % n) * w;

            read_row(&k, (const uint8_t *)src + (size_t)read * spitch, depth, w, row);
            if (r > 0) blur_row(row, w, weight, r, blurred + (size_t)(read % n) * w);
        }

        done = rows + (size_t)(y % n) * w;

        if (r > 0) {
            memset(out, 0, w * sizeof *out);

            for (long j = -r; j <= r; j++) {
                long at = y + j < 0 ? 0 : y + j >= (long)h ? (long)h - 1 : y + j;
                const f4 *row = blurred + (size_t)(at % n) * w;
                f4 by = (f4){ 0 } + weight[j + r];

                for (unsigned x = 0; x < w; x++) out[x] += row[x] * by;
            }

            for (unsigned x = 0; x < w; x++) out[x] = detail(&k, done[x], out[x]);
            done = out;
        }

        write_row(done, d->vignette, left, down * down, corner, depth, w, (uint8_t *)dst + (size_t)y * dpitch);
    }

    free(rows);
    return 1;
}

void gfx_mark_clipped(uint32_t *px, size_t pitch, unsigned w, unsigned h, int high, uint32_t colour)
{
    for (unsigned y = 0; y < h; y++) {
        uint32_t *row = (uint32_t *)((uint8_t *)px + (size_t)y * pitch);

        for (unsigned x = 0; x < w; x++) {
            uint32_t p = high ? ~row[x] : row[x];

            if ((p & 0xff0000) == 0 || (p & 0xff00) == 0 || (p & 0xff) == 0) row[x] = colour;
        }
    }
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Developing a photograph (`user/kits/gfx/develop.c`) held to the steps in
 * `develop.h`, written here again in doubles over the whole picture at once.
 *
 * `test_develop order` puts contrast before the highlights and the shadows
 * here, and must fail.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "develop.h"

static unsigned checks, failures;
static int order;
static uint32_t seed = 2463534242u;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("FAIL: %s\n", what);
    }
}

static uint32_t next(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

static double uni(double lo, double hi) { return lo + (hi - lo) * (next() / 4294967295.0); }
static double held(double v) { return v < 0 ? 0 : v > 1 ? 1 : v; }
static double luma(const double *v) { return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]; }

static void colour(const struct gfx_develop *d, double *v)
{
    double gain[3] = { pow(2, 0.35 * d->temperature), pow(2, -0.35 * d->tint), pow(2, -0.35 * d->temperature) };
    double b = -d->blacks / 10.0, w = 1 - d->whites / 5.0, l, k, hi, lo, was[3];
    int c, j;

    for (c = 0; c < 3; c++) v[c] *= pow(2, d->exposure) * gain[c];
    if (order) for (c = 0; c < 3; c++) v[c] = (v[c] - 0.5) * (1 + d->contrast) + 0.5;
    l = fmin(luma(v), 1);
    k = 1 + d->shadows * (1 - l) * (1 - l) + d->highlights * l / 4;
    for (c = 0; c < 3; c++) {
        v[c] = (v[c] * k - b) / (w - b);
        if (!order) v[c] = (v[c] - 0.5) * (1 + d->contrast) + 0.5;
        v[c] = held(v[c]);
    }
    l = luma(v);
    hi = fmax(fmax(v[0], v[1]), v[2]);
    lo = fmin(fmin(v[0], v[1]), v[2]);
    k = fmax(1 + d->saturation + d->vibrance * (1 - (hi - lo)), 0);
    for (c = 0; c < 3; c++) was[c] = held(l + (v[c] - l) * k);
    for (c = 0; c < 3; c++) {
        v[c] = d->look[c][3];
        for (j = 0; j < 3; j++) v[c] += d->look[c][j] * was[j];
        v[c] = held(v[c]);
    }
}

/* The whole of `in` developed, w * h pixels of four doubles. */
static void reference(const struct gfx_develop *d, const double *in, unsigned w, unsigned h, double scale,
                      double *out)
{
    double *g = malloc((size_t)w * h * 4 * sizeof *g);
    double sigma = fmax(1.2 * scale, 0.6);
    int r = (int)ceil(3 * sigma), x, y, i, j, c;

    memcpy(g, in, (size_t)w * h * 4 * sizeof *g);
    for (i = 0; i < (int)(w * h); i++) colour(d, g + 4 * i);
    memcpy(out, g, (size_t)w * h * 4 * sizeof *g);

    for (y = 0; y < (int)h; y++) for (x = 0; x < (int)w; x++) {
        double *o = out + 4 * (y * (int)w + x), dx = x + 0.5 - w / 2.0, dy = y + 0.5 - h / 2.0;
        double far = (dx * dx + dy * dy) / (w * w / 4.0 + h * h / 4.0);

        if (d->sharpness > 0 || d->noise > 0) {
            double sum[4] = { 0 }, apart[3], l, k;

            for (j = -r; j <= r; j++) for (i = -r; i <= r; i++) {
                int px = x + i < 0 ? 0 : x + i >= (int)w ? (int)w - 1 : x + i;
                int py = y + j < 0 ? 0 : y + j >= (int)h ? (int)h - 1 : y + j;
                const double *p = g + 4 * (py * (int)w + px);
                double by = exp(-(i * i + j * j) / (2 * sigma * sigma)) * p[3];

                for (c = 0; c < 3; c++) sum[c] += by * p[c];
                sum[3] += by;
            }
            if (sum[3] > 0) {
                for (c = 0; c < 3; c++) apart[c] = o[c] - sum[c] / sum[3];
                l = luma(apart) / 0.06;
                k = d->noise * fmax(1 - l * l, 0);
                for (c = 0; c < 3; c++) o[c] = held(o[c] + apart[c] * (d->sharpness * 1.5 * (1 - k) - k));
            }
        }
        for (c = 0; c < 3; c++) o[c] = held(o[c] * (1 - 0.75 * d->vignette * far));
    }
    free(g);
}

static struct gfx_develop any(int detail)
{
    struct gfx_develop d;
    int c, j;

    gfx_develop_identity(&d);
    d.exposure = (float)uni(-3, 3);
    d.contrast = (float)uni(-1, 1);
    d.highlights = (float)uni(-1, 1);
    d.shadows = (float)uni(-1, 1);
    d.whites = (float)uni(-1, 1);
    d.blacks = (float)uni(-1, 1);
    d.temperature = (float)uni(-1, 1);
    d.tint = (float)uni(-1, 1);
    d.vibrance = (float)uni(-1, 1);
    d.saturation = (float)uni(-1, 1);
    d.vignette = (float)uni(-1, 1);
    if (detail) {
        d.sharpness = (float)uni(0, 1);
        d.noise = (float)uni(0, 1);
    }
    for (c = 0; c < 3; c++) for (j = 0; j < 4; j++) d.look[c][j] += (float)uni(-0.2, 0.2);
    return d;
}

enum { W = 23, H = 17 };

/* The largest difference from the reference, in levels of the depth. */
static double apart(const struct gfx_develop *d, unsigned depth, double scale, int clear, int in_place)
{
    static uint16_t wide[H][W + 3][4], wide_out[H][W + 3][4];
    static uint32_t words[H][W + 3], words_out[H][W + 3];
    static double in[W * H * 4], want[W * H * 4];
    double levels = depth == 16 ? 65535 : 255, worst = 0;
    unsigned smooth = next() & 1;

    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
        uint32_t v[4];

        for (int c = 0; c < 4; c++) {
            v[c] = smooth && c < 3 ? (uint32_t)((x * 8 + y * 3 + c * 10) / 255.0 * levels) : next() % (uint32_t)(levels + 1);
        }
        if (!clear) v[3] = (uint32_t)levels;
        else if (next() % 3 == 0) v[3] = 0;
        for (int c = 0; c < 4; c++) {
            wide[y][x][c] = (uint16_t)v[c];
            in[(y * W + x) * 4 + c] = v[c] / levels;
        }
        words[y][x] = v[3] << 24 | v[0] << 16 | v[1] << 8 | v[2];
    }

    reference(d, in, W, H, scale, want);
    if (depth == 16) {
        void *to = in_place ? (void *)wide : (void *)wide_out;
        gfx_develop(d, wide, 16, sizeof wide[0], to, sizeof wide[0], W, H, scale, NULL);
        if (in_place) memcpy(wide_out, wide, sizeof wide);
    } else {
        void *to = in_place ? (void *)words : (void *)words_out;
        gfx_develop(d, words, 8, sizeof words[0], to, sizeof words[0], W, H, scale, NULL);
        if (in_place) memcpy(words_out, words, sizeof words);
    }

    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) for (int c = 0; c < 4; c++) {
        uint32_t p = words_out[y][x], got = depth == 16 ? wide_out[y][x][c]
                   : c == 3 ? p >> 24 : (p >> (16 - 8 * c)) & 255;
        double off = fabs(got - want[(y * W + x) * 4 + c] * levels);

        if (off > worst) worst = off;
    }
    return worst;
}

static uint32_t one(struct gfx_develop d, uint32_t p)
{
    gfx_develop(&d, &p, 8, 4, &p, 4, 1, 1, 1, NULL);
    return p;
}

/* How far a piece developed by itself is from the same pixels of the whole
 * picture; `placed` says where the piece is. */
static int piece_apart(int placed)
{
    enum { PX = 11, PY = 6, PW = 12, PH = 9 };
    static uint32_t px[H][W], all[H][W], piece[PH][PW];
    struct gfx_develop d;
    int worst = 0;

    gfx_develop_identity(&d);
    d.vignette = 0.8f;
    d.exposure = 0.3f;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) px[y][x] = next() | 0xff000000u;
    gfx_develop(&d, px, 8, sizeof px[0], all, sizeof all[0], W, H, 1, NULL);
    gfx_develop(&d, &px[PY][PX], 8, sizeof px[0], piece, sizeof piece[0], PW, PH, 1,
                placed ? &(struct gfx_develop_part){ PX, PY, W, H } : NULL);

    for (int y = 0; y < PH; y++) for (int x = 0; x < PW; x++) for (int c = 0; c < 24; c += 8) {
        int off = abs((int)(piece[y][x] >> c & 255) - (int)(all[PY + y][PX + x] >> c & 255));

        if (off > worst) worst = off;
    }
    return worst;
}

int main(int argc, char **argv)
{
    struct gfx_develop d;
    double worst8 = 0, worst16 = 0;
    char said[160];

    order = argc > 1 && strcmp(argv[1], "order") == 0;
    check(GFX_DEVELOP_VALUES == 25, "a develop is 13 values and a Look's 12");

    gfx_develop_identity(&d);
    check(apart(&d, 8, 1, 1, 0) < 1e-6 && apart(&d, 16, 1, 1, 0) < 1e-6, "nothing asked, and a pixel changed");

    for (int i = 0; i < 400; i++) {
        d = any(i & 1);
        double scale = i % 3 == 0 ? 0.2 : 1;
        worst8 = fmax(worst8, apart(&d, 8, scale, i & 2, i & 4));
        worst16 = fmax(worst16, apart(&d, 16, scale, i & 2, i & 4));
    }
    snprintf(said, sizeof said, "random developments are %.3f levels of 255 and %.1f of 65535 away", worst8, worst16);
    check(worst8 <= 0.6 && worst16 < 40, said);

    /* What each slider is for. */
    gfx_develop_identity(&d);
    d.exposure = 1;
    check(one(d, 0xff402010u) == 0xff804020u, "a stop does not double a dark colour");
    gfx_develop_identity(&d);
    d.shadows = 1;
    check((one(d, 0xff202020u) & 255) > 0x34 && one(d, 0xff000000u) == 0xff000000u
          && one(d, 0xffffffffu) == 0xffffffffu, "shadows move black, or white, or leave the dark");
    gfx_develop_identity(&d);
    d.highlights = -1;
    check((one(d, 0xfff0f0f0u) & 255) < 0xc0 && (one(d, 0xff202020u) & 255) > 0x1d, "highlights leave the light, or move the dark");
    gfx_develop_identity(&d);
    d.saturation = -1;
    check((one(d, 0xffff0000u) & 255) == (one(d, 0xffff0000u) >> 16 & 255), "no saturation is not grey");
    gfx_develop_identity(&d);
    d.vibrance = 1;
    check(one(d, 0xffff0000u) == 0xffff0000u && one(d, 0xff808080u) == 0xff808080u, "vibrance moves a full colour, or grey");

    check(piece_apart(1) == 0, "a piece's vignette is not its picture's");
    check(piece_apart(0) > 10, "a piece placed nowhere is its picture's: the check does not bite");

    uint32_t marks[4] = { 0xff000000u, 0xff804020u, 0xffff8040u, 0xffffffffu }, low[4], high[4];
    memcpy(low, marks, sizeof low);
    memcpy(high, marks, sizeof high);
    gfx_mark_clipped(low, 16, 4, 1, 0, 0xff0000ffu);
    gfx_mark_clipped(high, 16, 4, 1, 1, 0xffff0001u);
    check(low[0] == 0xff0000ffu && low[1] == marks[1] && low[2] == marks[2] && low[3] == marks[3]
          && high[0] == marks[0] && high[1] == marks[1] && high[2] == 0xffff0001u && high[3] == 0xffff0001u,
          "the clipped pixels marked are not the clipped ones");

    if (argc > 1 && strcmp(argv[1], "time") == 0) {
        enum { TW = 1080, TH = 720 };
        uint32_t *px = malloc(TW * TH * 4), *to = malloc(TW * TH * 4);

        for (int i = 0; i < TW * TH; i++) px[i] = next() | 0xff000000u;
        for (int detail = 0; detail < 2; detail++) {
            clock_t t = clock();

            d = any(detail);
            for (int i = 0; i < 20; i++) gfx_develop(&d, px, 8, TW * 4, to, TW * 4, TW, TH, 0.25, NULL);
            printf("  %d x %d%s: %.1f ms\n", TW, TH, detail ? " with detail" : "",
                   (double)(clock() - t) / CLOCKS_PER_SEC * 1000 / 20);
        }
    }

    printf("develop: %u checks, %u failed%s\n", checks, failures, order ? " (the order control: it must fail)" : "");
    return failures != 0;
}

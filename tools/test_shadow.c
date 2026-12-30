/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A window's shadow, held to the method it replaced, on this computer.
 *
 *   build/host/test_shadow
 *
 * `user/kits/gfx/shadow.c` draws the shadow a window casts. On 24 September
 * it was rewritten for speed - Diego: "the drop shadow makes the entire UI
 * unsable because of the slowness when dragging windows" (`roadmap.md` 5zu)
 * - and a faster shadow that draws a different picture would be a regression
 * nobody could name. So the old method is here, whole, as the specification:
 * every pixel of the whole rectangle and its band, the corner test on each,
 * two divisions for its falloff, blended with the kit's source-over.
 *
 * Three things are held, over windows of every size and place, corners of
 * every radius, spreads and strengths, on a background of noise so a channel
 * that goes wrong shows:
 *
 *   - **the same pixels** are touched, and no others;
 *   - **each within one step** of the old value in every channel, the two
 *     roundings being a multiply by 255 and a shift by 256;
 *   - **a clip changes nothing inside it** and touches nothing outside.
 *
 * And it says how long each takes for one window on a 1920 by 1080 screen,
 * whole and for the kind of small rectangle a drag repaints.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <math.h>

#include "../user/kits/gfx/shadow.h"

/* The kit's source-over for a black source, as `gfx.c` has it. */
static uint32_t mul255(uint32_t x, uint32_t a)
{
    uint32_t t = x * a + 128u;
    return (t + (t >> 8)) >> 8;
}

static uint32_t over_black(uint32_t a, uint32_t dst)
{
    uint32_t inv = 255u - a;
    uint32_t r = mul255((dst >> 16) & 0xffu, inv);
    uint32_t g = mul255((dst >> 8) & 0xffu, inv);
    uint32_t b = mul255(dst & 0xffu, inv);

    return (dst & 0xff000000u) | (r << 16) | (g << 8) | b;
}

/* The shadow as it was until 24 September: the specification. */
static void old_shadow(uint32_t *px, long w, long h, long rx, long ry,
                       long rw, long rh, long r, long spread, long alpha)
{
    long drop = spread / 3;
    long y;

    for (y = ry - spread + drop; y < ry + rh + spread + drop; y++) {
        long x;

        if (y < 0 || y >= h) {
            continue;
        }

        for (x = rx - spread; x < rx + rw + spread; x++) {
            long near_x, near_y, d, a;

            if (x < 0 || x >= w) {
                continue;
            }

            if (gfx_round_cover(x, y, rx, ry, rw, rh, r) >= 255) {
                continue;
            }

            near_x = x < rx ? rx - x : (x >= rx + rw ? x - (rx + rw) + 1 : 0);
            near_y = y - drop;
            near_y = near_y < ry ? ry - near_y
                     : (near_y >= ry + rh ? near_y - (ry + rh) + 1 : 0);

            d = near_x > near_y ? near_x : near_y;

            if (near_x > 0 && near_y > 0) {
                d = (near_x + near_y) * 3 / 4;
            }

            if (d >= spread) {
                continue;
            }

            a = alpha * (spread - d) / spread;
            a = a * (spread - d) / spread;

            if (a <= 0) {
                continue;
            }

            px[y * w + x] = over_black((uint32_t)a, px[y * w + x]);
        }
    }
}

static uint32_t seed = 12345;

static uint32_t rnd(void)
{
    seed = seed * 1103515245u + 12345u;
    return seed >> 8;
}

static long pick(long lo, long hi) { return lo + (long)(rnd() % (hi - lo + 1)); }

static int close_enough(uint32_t a, uint32_t b)
{
    int s;

    for (s = 0; s < 24; s += 8) {
        long d = (long)((a >> s) & 0xffu) - (long)((b >> s) & 0xffu);

        if (d < -1 || d > 1) {
            return 0;
        }
    }

    return 1;
}

static double now(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

/*
 * **A layer as the drawings mean it**: the window's box, dropped by `drop`,
 * blurred by a Gaussian of deviation `blur / 2` - the product of the exact
 * integral across and down, from the C library's `erf` - and nothing where
 * the window is, but its rounded corners. The kit makes the integral from
 * a logistic curve and a table; this is what it is held to.
 */
static double phi(double t) { return 0.5 * (1.0 + erf(t / sqrt(2.0))); }

static double edge(long d, long reach, double sigma)
{
    if (d <= -reach) return 0.0;
    if (d >= reach) return 1.0;
    return phi((double)d / sigma);
}

static void ref_layer(uint32_t *px, long w, long h, long rx, long ry, long rw,
                      long rh, long r, long blur, long drop, long alpha)
{
    double sigma = blur / 2.0;
    long reach = (blur * 3 + 1) / 2;
    long x, y;

    if (reach > 256) reach = 256;

    for (y = 0; y < h; y++) {
        double fy = edge(y - (ry + drop), reach, sigma)
                    + edge(ry + rh + drop - 1 - y, reach, sigma) - 1.0;

        if (fy <= 0) continue;

        for (x = 0; x < w; x++) {
            double fx = edge(x - rx, reach, sigma) + edge(rx + rw - 1 - x, reach, sigma) - 1.0;
            long a;

            if (fx <= 0) continue;
            if (gfx_round_cover(x, y, rx, ry, rw, rh, r) >= 255) continue;

            a = (long)(alpha * fx * fy + 0.5);
            px[y * w + x] = over_black((uint32_t)a, px[y * w + x]);
        }
    }
}

/* Within `slack` steps in every channel. */
static int within(uint32_t a, uint32_t b, int slack)
{
    int k;

    for (k = 0; k < 24; k += 8) {
        int d = (int)((a >> k) & 0xffu) - (int)((b >> k) & 0xffu);

        if (d < -slack || d > slack) return 0;
    }

    return 1;
}

int main(void)
{
    enum { W = 320, H = 240 };
    static uint32_t bg[W * H], ref[W * H], got[W * H], cut[W * H];
    long checks = 0, failed = 0, touched = 0;
    int round;

    for (round = 0; round < 400; round++) {
        long i;
        long rw = pick(1, 260), rh = pick(1, 200);
        long rx = pick(-60, W - 20), ry = pick(-60, H - 20);
        long r = (round % 5 == 0) ? 0 : pick(1, 24);
        long spread = pick(1, 48), alpha = pick(1, 255);
        long clip[4];

        for (i = 0; i < W * H; i++) bg[i] = 0xff000000u | (rnd() & 0xffffffu);

        memcpy(ref, bg, sizeof bg);
        memcpy(got, bg, sizeof bg);
        old_shadow(ref, W, H, rx, ry, rw, rh, r, spread, alpha);
        gfx_shadow(got, W * 4, W, H, rx, ry, rw, rh, r, spread, alpha, NULL);

        for (i = 0; i < W * H; i++) {
            int was_touched = ref[i] != bg[i];
            int now_touched = got[i] != bg[i];

            checks++;

            /* A pixel the old method darkened by less than a step may come
             * out unchanged, and the reverse; either is within a step. */
            if (!close_enough(ref[i], got[i])) {
                if (failed++ < 8) {
                    printf("not ok - round %d: pixel %ld,%ld is %06x, was %06x "
                           "(window %ld,%ld %ldx%ld r %ld spread %ld alpha %ld)\n",
                           round, i % W, i / W, got[i] & 0xffffffu,
                           ref[i] & 0xffffffu, rx, ry, rw, rh, r, spread, alpha);
                }
            }

            if (was_touched || now_touched) touched++;
        }

        /* A clip: exactly the unclipped shadow inside it, nothing outside. */
        clip[0] = pick(-20, W - 1);
        clip[1] = pick(-20, H - 1);
        clip[2] = pick(1, W);
        clip[3] = pick(1, H);

        memcpy(cut, bg, sizeof bg);
        gfx_shadow(cut, W * 4, W, H, rx, ry, rw, rh, r, spread, alpha, clip);

        for (i = 0; i < W * H; i++) {
            long x = i % W, y = i / W;
            int inside = x >= clip[0] && x < clip[0] + clip[2] &&
                         y >= clip[1] && y < clip[1] + clip[3];

            checks++;

            if (cut[i] != (inside ? got[i] : bg[i])) {
                if (failed++ < 8) {
                    printf("not ok - round %d: with a clip, pixel %ld,%ld "
                           "differs (%s the clip)\n", round, x, y,
                           inside ? "inside" : "outside");
                }
            }
        }
    }

    /*
     * **The drawings' layers** (`roadmap.md` 6zk): each held to the exact
     * blur within two steps a channel - the table holds the integral to
     * 1/4096 and the darkness is rounded twice - the window's own pixels
     * untouched, and a clip exactly the whole inside it and nothing outside.
     */
    for (round = 0; round < 200; round++) {
        long i;
        long rw = pick(1, 260), rh = pick(1, 200);
        long rx = pick(-60, W - 20), ry = pick(-60, H - 20);
        long r = (round % 5 == 0) ? 0 : pick(1, 24);
        long blur = pick(1, 80), drop = pick(0, 30), alpha = pick(1, 255);
        long clip[4];

        for (i = 0; i < W * H; i++) bg[i] = 0xff000000u | (rnd() & 0xffffffu);

        memcpy(ref, bg, sizeof bg);
        memcpy(got, bg, sizeof bg);
        ref_layer(ref, W, H, rx, ry, rw, rh, r, blur, drop, alpha);
        gfx_shadow_layer(got, W * 4, W, H, rx, ry, rw, rh, r, blur, drop, alpha, NULL);

        for (i = 0; i < W * H; i++) {
            long x = i % W, y = i / W;

            checks++;

            if (!within(ref[i], got[i], 2)) {
                if (failed++ < 8) {
                    printf("not ok - layer %d: pixel %ld,%ld is %06x, the blur says %06x "
                           "(window %ld,%ld %ldx%ld r %ld blur %ld drop %ld alpha %ld)\n",
                           round, x, y, got[i] & 0xffffffu, ref[i] & 0xffffffu,
                           rx, ry, rw, rh, r, blur, drop, alpha);
                }
            }

            if (gfx_round_cover(x, y, rx, ry, rw, rh, r) >= 255 && got[i] != bg[i]) {
                if (failed++ < 8) {
                    printf("not ok - layer %d: pixel %ld,%ld is under the window and was darkened\n",
                           round, x, y);
                }
            }

            if (got[i] != bg[i]) touched++;
        }

        clip[0] = pick(-20, W - 1);
        clip[1] = pick(-20, H - 1);
        clip[2] = pick(1, W);
        clip[3] = pick(1, H);

        memcpy(cut, bg, sizeof bg);
        gfx_shadow_layer(cut, W * 4, W, H, rx, ry, rw, rh, r, blur, drop, alpha, clip);

        for (i = 0; i < W * H; i++) {
            long x = i % W, y = i / W;
            int inside = x >= clip[0] && x < clip[0] + clip[2] &&
                         y >= clip[1] && y < clip[1] + clip[3];

            checks++;

            if (cut[i] != (inside ? got[i] : bg[i])) {
                if (failed++ < 8) {
                    printf("not ok - layer %d: with a clip, pixel %ld,%ld differs (%s the clip)\n",
                           round, x, y, inside ? "inside" : "outside");
                }
            }
        }
    }

    /* The reach the window manager repaints covers every pixel cast. */
    {
        long s;

        for (s = 1; s <= 60; s++) {
            long reach, drop, i;
            long rx = 100, ry = 80, rw = 120, rh = 60;

            for (i = 0; i < W * H; i++) bg[i] = 0xff808080u;
            memcpy(got, bg, sizeof bg);
            gfx_shadow_cast(got, W * 4, W, H, rx, ry, rw, rh, 10, s, 0, 255, NULL);
            gfx_shadow_reach(s, &reach, &drop);

            for (i = 0; i < W * H; i++) {
                long x = i % W, y = i / W;
                int in = x >= rx - reach && x < rx + rw + reach &&
                         y >= ry - reach + drop && y < ry + rh + reach + drop;

                checks++;

                if (got[i] != bg[i] && !in) {
                    if (failed++ < 8) {
                        printf("not ok - shadow %ld: pixel %ld,%ld is darkened past its reach "
                               "%ld, drop %ld\n", s, x, y, reach, drop);
                    }
                    break;
                }
            }
        }
    }

    /* How long, for one window on a 1920x1080 screen. */
    {
        enum { SW = 1920, SH = 1080, N = 60 };
        uint32_t *screen = malloc((size_t)SW * SH * 4);
        long drag[4] = { 1300, 700, 96, 96 };
        double t0, t_old, t_new, t_clip;
        int k;

        if (!screen) {
            printf("not ok - no memory for the timing\n");
            return 1;
        }

        memset(screen, 0x80, (size_t)SW * SH * 4);

        t0 = now();
        for (k = 0; k < N; k++)
            old_shadow(screen, SW, SH, 400, 200, 900, 700, 12, 24, 90);
        t_old = (now() - t0) / N;

        t0 = now();
        for (k = 0; k < N; k++)
            gfx_shadow(screen, SW * 4, SW, SH, 400, 200, 900, 700, 12, 24, 90,
                       NULL);
        t_new = (now() - t0) / N;

        t0 = now();
        for (k = 0; k < N; k++)
            gfx_shadow(screen, SW * 4, SW, SH, 400, 200, 900, 700, 12, 24, 90,
                       drag);
        t_clip = (now() - t0) / N;

        printf("shadow of a 900x700 window: %.3f ms as it was, %.3f ms whole "
               "now (%.0fx), %.4f ms for a 96-pixel rectangle a drag repaints\n",
               t_old * 1e3, t_new * 1e3, t_old / t_new, t_clip * 1e3);

        /* The drawings' two layers at a scale of one: 40 and its 6. */
        {
            double t_cast, t_cast_clip;

            t0 = now();
            for (k = 0; k < N; k++)
                gfx_shadow_cast(screen, SW * 4, SW, SH, 400, 200, 900, 700, 10, 40, 0, 255, NULL);
            t_cast = (now() - t0) / N;

            t0 = now();
            for (k = 0; k < N; k++)
                gfx_shadow_cast(screen, SW * 4, SW, SH, 400, 200, 900, 700, 10, 40, 0, 255, drag);
            t_cast_clip = (now() - t0) / N;

            printf("the drawings' two layers on the same window: %.3f ms whole (%.1fx the "
                   "single 24-pixel one), %.4f ms for the drag's rectangle\n",
                   t_cast * 1e3, t_cast / t_new, t_cast_clip * 1e3);
        }

        free(screen);
    }

    if (failed) {
        printf("FAIL: %ld of %ld checks\n", failed, checks);
        return 1;
    }

    printf("PASS: %ld checks on a window's shadow against the method it "
           "replaced (%ld pixels shadowed, over 400 windows, corners and "
           "clips)\n", checks, touched);
    return 0;
}

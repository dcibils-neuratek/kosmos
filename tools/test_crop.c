/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/*
 * `picture_cut` and `picture_look` on this Mac (`docs/photos.md` V6): a frame
 * at angle 0 is the picture's own pixels, for all eight ways up and both
 * depths; a straightened smooth picture is held to the formula it was made
 * from; an opaque one stays opaque, and a clear pixel's colour never shows.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "crop.h"

static int checks, failures;

#define CHECK(ok, ...) do { checks++; if (!(ok)) { failures++; printf("FAIL: " __VA_ARGS__); puts(""); } } while (0)

enum { W = 61, H = 40 };

/* Where the upright pixel X, Y is stored, by EXIF's table. */
static void from(unsigned o, int X, int Y, int *x, int *y)
{
    int r = W - 1, b = H - 1;
    int t[9][2] = { { 0, 0 }, { X, Y }, { r - X, Y }, { r - X, b - Y }, { X, b - Y },
                    { Y, X }, { Y, b - X }, { r - Y, b - X }, { r - Y, X } };

    *x = t[o][0];
    *y = t[o][1];
}

/* A smooth colour, 0 to 1, at a point of a picture. */
static double smooth(double x, double y, int c)
{
    return 0.5 + 0.4 * sin(x * (0.11 + 0.02 * c)) * cos(y * (0.09 + 0.03 * c));
}

int main(int argc, char **argv)
{
    int control = argc > 1 && strcmp(argv[1], "other-way") == 0;
    static uint32_t s8[H][W + 3];
    static uint16_t s16[H][W + 3][4];
    static uint32_t d8[64][80];
    static uint16_t d16[64][80][4];

    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            s8[y][x] = 0xff000000u | (unsigned)(x * 4) << 16 | (unsigned)(y * 6) << 8 | (unsigned)(x ^ y);
            for (int c = 0; c < 4; c++) s16[y][x][c] = (uint16_t)(x * 977 + y * 1301 * (c + 1));
        }
    }

    /* Angle 0: the pixels themselves, a frame of 21 by 12 at 5, 9. */
    for (unsigned o = 1; o <= 8; o++) {
        int uw = o >= 5 ? H : W, uh = o >= 5 ? W : H, wrong = 0;
        struct picture_frame f = { o, 0, 5 + 21 / 2.0 - uw / 2.0, 9 + 12 / 2.0 - uh / 2.0 };

        picture_cut(s8, W, H, 8, sizeof s8[0], &f, d8, 21, 12, sizeof d8[0]);
        picture_cut(s16, W, H, 16, sizeof s16[0], &f, d16, 21, 12, sizeof d16[0]);
        for (int y = 0; y < 12; y++) {
            for (int x = 0; x < 21; x++) {
                int sx, sy;

                from(o, x + 5, y + 9, &sx, &sy);
                wrong += d8[y][x] != s8[sy][sx] || memcmp(d16[y][x], s16[sy][sx], 8) != 0;
            }
        }
        CHECK(wrong == 0, "orientation %u: %d pixels of the frame are not the picture's", o, wrong);

        picture_look(s8, W, H, sizeof s8[0], &f, 1, 0, d8[0], 21, 12, sizeof d8[0]);
        for (int y = 0; y < 12; y++) {
            for (int x = 0; x < 21; x++) {
                int sx, sy;

                from(o, x + 5, y + 9, &sx, &sy);
                wrong += d8[y][x] != s8[sy][sx];
            }
        }
        CHECK(wrong == 0, "orientation %u: the view at 100%% is not the picture", o);
    }

    /* Straightened: a smooth picture, 400 by 300, held to its formula. */
    enum { BW = 400, BH = 300, FW = 200, FH = 150 };
    uint16_t *big = malloc(BW * BH * 8), *cut = malloc(FW * FH * 8);
    uint32_t *big8 = malloc(BW * BH * 4), *look = malloc(FW * FH * 4);

    for (int y = 0; y < BH; y++) {
        for (int x = 0; x < BW; x++) {
            uint32_t w8 = 0xff000000u;

            for (int c = 0; c < 3; c++) {
                big[(y * BW + x) * 4 + c] = (uint16_t)lround(65535 * smooth(x, y, c));
                w8 |= (uint32_t)lround(255 * smooth(x, y, c)) << (8 * c);
            }
            big[(y * BW + x) * 4 + 3] = 65535;
            big8[y * BW + x] = w8;
        }
    }

    static const double angles[] = { -45, -17.3, -2.4, 0.1, 9, 45 };
    for (int k = 0; k < 6; k++) {
        double a = angles[k] * M_PI / 180, worst = 0, worst8 = 0;
        struct picture_frame f = { 1, angles[k], 12.25, -7.5 };

        picture_cut(big, BW, BH, 16, BW * 8, &f, cut, FW, FH, FW * 8);
        picture_look(big8, BW, BH, BW * 4, &f, 1, 0, look, FW, FH, FW * 4);
        if (control) a = -a;
        for (int y = 0; y < FH; y++) {
            for (int x = 0; x < FW; x++) {
                double u = 12.25 + x + 0.5 - FW / 2.0, v = -7.5 + y + 0.5 - FH / 2.0;
                double sx = BW / 2.0 + cos(a) * u + sin(a) * v - 0.5;
                double sy = BH / 2.0 - sin(a) * u + cos(a) * v - 0.5;

                for (int c = 0; c < 3; c++) {
                    double e = fabs(cut[(y * FW + x) * 4 + c] / 65535.0 - smooth(sx, sy, c));
                    double e8 = fabs((look[y * FW + x] >> (8 * c) & 255) / 255.0 - smooth(sx, sy, c));

                    worst = e > worst ? e : worst;
                    worst8 = e8 > worst8 ? e8 : worst8;
                }
                if (cut[(y * FW + x) * 4 + 3] != 65535 || look[y * FW + x] >> 24 != 255) worst = 9;
            }
        }
        CHECK(worst < 0.0005, "%.1f degrees: %.5f from the formula at worst", angles[k], worst);
        CHECK(worst8 < 0.006, "%.1f degrees: the view is %.5f from the formula", angles[k], worst8);
    }

    /* White beside clear green: no green at the edge. */
    static uint32_t edge[H][W];
    int green = 0;
    struct picture_frame f = { 1, 7, 0, 0 };

    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) edge[y][x] = x < W / 2 ? 0xffffffff : 0x0000ff00;
    picture_cut(edge, W, H, 8, sizeof edge[0], &f, d8, 40, 24, sizeof d8[0]);
    for (int y = 0; y < 24; y++) {
        for (int x = 0; x < 40; x++) {
            uint32_t p = d8[y][x];
            green += p >> 24 && ((p >> 8 & 255) > (p & 255) + 1);
        }
    }
    CHECK(green == 0, "%d pixels show a clear pixel's colour", green);

    /* Outside the picture is outside's colour. */
    f = (struct picture_frame){ 1, 0, 0, 0 };
    picture_look(s8, W, H, sizeof s8[0], &f, 1, 0x12345678, d8[0], 80, 64, sizeof d8[0]);
    CHECK(d8[0][0] == 0x12345678 && d8[63][79] == 0x12345678 && d8[32][40] != 0x12345678, "outside the picture");

    /* How long: 24 megapixels cut, and a window's view, on this Mac. */
    if (argc > 1 && strcmp(argv[1], "time") == 0) {
        uint32_t *p = calloc(6000 * 4000, 4), *q = malloc(5400 * 3600 * 4);
        clock_t t = clock();

        f = (struct picture_frame){ 1, 2.4, 0, 0 };
        picture_cut(p, 6000, 4000, 8, 24000, &f, q, 5400, 3600, 21600);
        printf("cut 5400x3600: %.0f ms\n", (clock() - t) * 1000.0 / CLOCKS_PER_SEC);
        t = clock();
        picture_look(p, 1080, 720, 24000, &f, 1, 0, q, 1080, 720, 21600);
        printf("view 1080x720: %.1f ms\n", (clock() - t) * 1000.0 / CLOCKS_PER_SEC);
    }

    printf("test_crop: %d checks, %d failed%s\n", checks, failures, control ? " (the control)" : "");
    return failures != 0;
}

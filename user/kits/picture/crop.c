/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

#include <math.h>
#include <string.h>

#include "crop.h"

typedef float f4 __attribute__((vector_size(16)));
typedef int32_t i4 __attribute__((vector_size(16)));

/* Where a view's pixel is in the stored picture: `at` for the first, and how
 * far one step across and one step down go. Pixel centres are whole numbers. */
struct walk {
    double x, y;
    double ax, ay;
    double dx, dy;
};

/* The point X, Y of the upright picture in the stored one. */
static void stored(unsigned orientation, double sw, double sh, double X, double Y,
                   double *x, double *y)
{
    switch (orientation) {
    default: *x = X;      *y = Y;      break;
    case 2:  *x = sw - X; *y = Y;      break;
    case 3:  *x = sw - X; *y = sh - Y; break;
    case 4:  *x = X;      *y = sh - Y; break;
    case 5:  *x = Y;      *y = X;      break;
    case 6:  *x = Y;      *y = sh - X; break;
    case 7:  *x = sw - Y; *y = sh - X; break;
    case 8:  *x = sw - Y; *y = X;      break;
    }
}

static struct walk walk_of(const struct picture_frame *f, unsigned sw, unsigned sh,
                           unsigned w, unsigned h, double scale)
{
    double turn = f->angle * (3.14159265358979323846 / 180);
    double c = f->angle == 0 ? 1 : cos(turn), s = f->angle == 0 ? 0 : sin(turn);
    double uw = f->orientation >= 5 ? sh : sw, uh = f->orientation >= 5 ? sw : sh;
    double p[3][2];

    for (int k = 0; k < 3; k++) {
        double u = f->x + ((k == 1) + 0.5 - w / 2.0) / scale;
        double v = f->y + ((k == 2) + 0.5 - h / 2.0) / scale;

        stored(f->orientation, sw, sh, uw / 2 + c * u + s * v, uh / 2 - s * u + c * v,
               &p[k][0], &p[k][1]);
    }

    return (struct walk){ p[0][0] - 0.5, p[0][1] - 0.5, p[1][0] - p[0][0], p[1][1] - p[0][1],
                          p[2][0] - p[0][0], p[2][1] - p[0][1] };
}

static inline long held(long v, unsigned n)
{
    return v < 0 ? 0 : v >= (long)n ? (long)n - 1 : v;
}

static inline f4 load8(const uint8_t *p)
{
    return __builtin_convertvector(((i4){ p[0], p[1], p[2], p[3] }), f4);
}

static inline f4 load16(const uint8_t *p)
{
    uint16_t v[4];

    __builtin_memcpy(v, p, sizeof v);
    return __builtin_convertvector(((i4){ v[0], v[1], v[2], v[3] }), f4);
}

/* Catmull-Rom's four weights for a point `t` past the second of them. */
static inline void cubic(float t, float k[4])
{
    k[0] = ((2 - t) * t - 1) * t * 0.5f;
    k[1] = ((3 * t - 5) * t * t + 2) * 0.5f;
    k[2] = ((4 - 3 * t) * t + 1) * t * 0.5f;
    k[3] = (t - 1) * t * t * 0.5f;
}

/* The colour at x, y, each pixel weighed by its alpha as well, so a clear
 * pixel's colour does not show at an edge. */
static inline f4 sample(const uint8_t *src, unsigned sw, unsigned sh, size_t spitch, int wide,
                        double x, double y)
{
    long x0 = (long)floor(x), y0 = (long)floor(y);
    float kx[4], ky[4];
    f4 sum = { 0 };

    cubic((float)(x - x0), kx);
    cubic((float)(y - y0), ky);

    for (int j = 0; j < 4; j++) {
        const uint8_t *row = src + (size_t)held(y0 - 1 + j, sh) * spitch;
        f4 line = { 0 };

        for (int i = 0; i < 4; i++) {
            size_t at = (size_t)held(x0 - 1 + i, sw);
            f4 p = wide ? load16(row + at * 8) : load8(row + at * 4);
            float a = p[3];

            p[3] = 1;
            line += p * (a * kx[i]);
        }
        sum += line * ky[j];
    }

    float a = sum[3], most = wide ? 65535.0f : 255.0f;

    if (a <= 0) {
        return (f4){ 0 };
    }

    sum /= a;
    sum[3] = a;
    for (int i = 0; i < 4; i++) {
        sum[i] = sum[i] < 0 ? 0 : sum[i] > most ? most : sum[i];
    }
    return sum + 0.5f;
}

void picture_cut(const void *src, unsigned sw, unsigned sh, unsigned depth, size_t spitch,
                 const struct picture_frame *f, void *dst, unsigned w, unsigned h, size_t dpitch)
{
    struct walk k = walk_of(f, sw, sh, w, h, 1);
    int wide = depth == 16;
    size_t px = wide ? 8 : 4;

    for (unsigned j = 0; j < h; j++) {
        uint8_t *out = (uint8_t *)dst + (size_t)j * dpitch;
        double x = k.x + j * k.dx, y = k.y + j * k.dy;

        for (unsigned i = 0; i < w; i++, out += px) {
            double u = x + i * k.ax, v = y + i * k.ay;

            if (f->angle == 0) {
                memcpy(out, (const uint8_t *)src + (size_t)held(lround(v), sh) * spitch
                            + (size_t)held(lround(u), sw) * px, px);
                continue;
            }

            i4 q = __builtin_convertvector(sample(src, sw, sh, spitch, wide, u, v), i4);

            if (wide) {
                uint16_t t[4] = { (uint16_t)q[0], (uint16_t)q[1], (uint16_t)q[2], (uint16_t)q[3] };
                __builtin_memcpy(out, t, sizeof t);
            } else {
                for (int c = 0; c < 4; c++) out[c] = (uint8_t)q[c];
            }
        }
    }
}

void picture_look(const void *src, unsigned sw, unsigned sh, size_t spitch,
                  const struct picture_frame *f, double scale, uint32_t outside,
                  uint32_t *dst, unsigned w, unsigned h, size_t dpitch)
{
    struct walk k = walk_of(f, sw, sh, w, h, scale);

    for (unsigned j = 0; j < h; j++) {
        uint32_t *out = (uint32_t *)((uint8_t *)dst + (size_t)j * dpitch);
        double x = k.x + j * k.dx, y = k.y + j * k.dy;

        for (unsigned i = 0; i < w; i++) {
            double u = x + i * k.ax, v = y + i * k.ay;

            if (u < -0.5 || v < -0.5 || u > sw - 0.5 || v > sh - 0.5) {
                out[i] = outside;
                continue;
            }

            long x0 = (long)floor(u), y0 = (long)floor(v);
            float fx = (float)(u - x0), fy = (float)(v - y0);
            const uint8_t *a = (const uint8_t *)src + (size_t)held(y0, sh) * spitch;
            const uint8_t *b = (const uint8_t *)src + (size_t)held(y0 + 1, sh) * spitch;
            size_t l = (size_t)held(x0, sw) * 4, r = (size_t)held(x0 + 1, sw) * 4;
            f4 top = load8(a + l) * (1 - fx) + load8(a + r) * fx;
            f4 low = load8(b + l) * (1 - fx) + load8(b + r) * fx;
            i4 q = __builtin_convertvector(top * (1 - fy) + low * fy + 0.5f, i4);

            out[i] = (uint32_t)q[0] | (uint32_t)q[1] << 8 | (uint32_t)q[2] << 16
                   | (uint32_t)q[3] << 24;
        }
    }
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Scopes: counting and drawing. `scopes.h` says what each one counts.
 */

#include <stddef.h>
#include <stdint.h>

#include <math.h>

#include "blendmode.h"
#include "scopes.h"

void gfx_histogram_argb(const uint32_t *src, size_t pitch, unsigned w, unsigned h,
                        struct gfx_histogram *out)
{
    unsigned x, y;

    for (y = 0; y < h; y++) {
        const uint32_t *row = src + (size_t)y * pitch;

        for (x = 0; x < w; x++) {
            uint32_t p = row[x];

            if ((p >> 24) == 0) continue;
            out->r[(p >> 16) & 0xFFu]++;
            out->g[(p >> 8) & 0xFFu]++;
            out->b[p & 0xFFu]++;
            out->luma[gfx_luma709(p)]++;
            out->count++;
        }
    }
}

void gfx_histogram16(const uint16_t *src, size_t pitch, unsigned w, unsigned h,
                     struct gfx_histogram *out, uint32_t *row)
{
    unsigned y;

    for (y = 0; y < h; y++) {
        gfx_rows16_to_argb(row, src + (size_t)y * pitch * 4u, w);
        gfx_histogram_argb(row, w, w, 1, out);
    }
}

static inline uint32_t value_of(uint32_t p, unsigned channel)
{
    switch (channel) {
    case GFX_SCOPE_R: return (p >> 16) & 0xFFu;
    case GFX_SCOPE_G: return (p >> 8) & 0xFFu;
    case GFX_SCOPE_B: return p & 0xFFu;
    default:          return gfx_luma709(p);
    }
}

void gfx_waveform_argb(const uint32_t *src, size_t pitch, unsigned w, unsigned h,
                       unsigned columns, unsigned channel, uint32_t *counts)
{
    unsigned x, y;

    if (w == 0 || columns == 0) return;

    for (y = 0; y < h; y++) {
        const uint32_t *row = src + (size_t)y * pitch;

        for (x = 0; x < w; x++) {
            uint32_t p = row[x];
            size_t column = (size_t)x * columns / w;

            if ((p >> 24) == 0) continue;
            counts[column * 256u + value_of(p, channel)]++;
        }
    }
}

/*
 * Rec. 709's Cb and Cr from R, G and B at 8 bits, in 65536ths:
 * Cb = -0.114572 R - 0.385428 G + 0.5 B, Cr = 0.5 R - 0.454153 G - 0.045847 B,
 * each plus 128 and rounded. Only the top can leave 0..255: pure blue's
 * Cb and pure red's Cr are 255.5, and are 255.
 */
void gfx_cbcr709(uint32_t argb, unsigned *cb, unsigned *cr)
{
    int32_t r = (int32_t)((argb >> 16) & 0xFFu), g = (int32_t)((argb >> 8) & 0xFFu);
    int32_t b = (int32_t)(argb & 0xFFu);
    int32_t u = -7509 * r - 25259 * g + 32768 * b;
    int32_t v = 32768 * r - 29763 * g - 3005 * b;

    unsigned b8 = (unsigned)((u + (128 << 16) + 32768) >> 16);
    unsigned r8 = (unsigned)((v + (128 << 16) + 32768) >> 16);

    *cb = b8 > 255u ? 255u : b8;
    *cr = r8 > 255u ? 255u : r8;
}

void gfx_vectorscope_argb(const uint32_t *src, size_t pitch, unsigned w, unsigned h,
                          uint32_t *counts)
{
    unsigned x, y, cb, cr;

    for (y = 0; y < h; y++) {
        const uint32_t *row = src + (size_t)y * pitch;

        for (x = 0; x < w; x++) {
            if ((row[x] >> 24) == 0) continue;
            gfx_cbcr709(row[x], &cb, &cr);
            counts[(size_t)(255u - cr) * 256u + cb]++;
        }
    }
}

void gfx_scope_paint(const uint32_t *counts, unsigned cw, unsigned ch, uint32_t full,
                     uint32_t colour, uint32_t *dst, size_t pitch)
{
    size_t i, n = (size_t)cw * ch;
    unsigned x, y;
    float inv;

    if (full == 0) {
        for (i = 0; i < n; i++) if (counts[i] > full) full = counts[i];
    }
    inv = full != 0 ? 1.0f / (float)full : 0.0f;

    for (y = 0; y < ch; y++) {
        for (x = 0; x < cw; x++) {
            uint32_t c = counts[(size_t)y * cw + x], a = 0;

            if (c != 0) {
                float f = (float)c * inv;

                a = f >= 1.0f ? 255u : (uint32_t)(255.0f * sqrtf(f) + 0.5f);
                if (a == 0) a = 1;          /* one pixel is still seen */
            }
            dst[(size_t)y * pitch + x] = (a << 24) | (colour & 0xFFFFFFu);
        }
    }
}

void gfx_histogram_paint(const uint32_t *bins, uint32_t *dst, size_t pitch,
                         unsigned w, unsigned h, uint32_t full, uint32_t colour)
{
    uint32_t most = full, ca = colour >> 24;
    unsigned x, y, bin;

    for (bin = 0; bin < 256 && full == 0; bin++) if (bins[bin] > most) most = bins[bin];
    if (most == 0 || w == 0 || ca == 0) return;

    for (x = 0; x < w; x++) {
        unsigned b0 = (unsigned)((size_t)x * 256u / w), b1 = (unsigned)((size_t)(x + 1) * 256u / w);
        uint32_t c = 0;
        unsigned top;

        if (b1 <= b0) b1 = b0 + 1;
        for (bin = b0; bin < b1 && bin < 256; bin++) if (bins[bin] > c) c = bins[bin];
        if (c > most) c = most;
        top = (unsigned)(((uint64_t)c * h + most / 2) / most);

        for (y = h - top; y < h; y++) {
            uint32_t *p = dst + (size_t)y * pitch + x, d = *p, o = 0;
            unsigned s;

            /* `colour` over the pixel, straight alpha, as `gfx.c`'s blend. */
            for (s = 0; s < 32; s += 8) {
                uint32_t dc = (d >> s) & 0xFFu, sc = s == 24 ? 255u : (colour >> s) & 0xFFu;
                uint32_t v = s == 24 ? ca + dc * (255u - ca) / 255u
                                     : (sc * ca + dc * (255u - ca) + 127u) / 255u;

                o |= v << s;
            }
            *p = o;
        }
    }
}

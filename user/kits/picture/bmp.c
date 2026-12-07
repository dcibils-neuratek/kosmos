/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **BMP, read** (`docs/photoedit.md` P2): the one BMP reader in the tree.
 * Microsoft's bitmap as its headers describe it - the 12-byte core header
 * of OS/2 and the 40-, 52-, 56-, 108- and 124-byte info headers after it -
 * at 1, 4, 8, 16, 24 and 32 bits a pixel, uncompressed, with bit fields,
 * or run-length encoded at 4 and 8 bits.
 *
 * **The bytes are not trusted.** Every offset, size and count is checked
 * against the bytes given before it is followed; a row that would run past
 * the end refuses the picture rather than reading what is beyond it, and a
 * run-length stream that writes past its rows is cut where it ends.
 *
 * What is left out, and says so: BI_JPEG and BI_PNG (a JPEG or a PNG in a
 * bitmap's envelope, which nothing writes but printers) and the 64-bit
 * form. 32-bit BI_RGB is opaque, as every viewer draws it - its fourth byte
 * is zero in most files that have it - and an alpha mask in a V3 or later
 * header is honoured.
 */

#include <stdlib.h>
#include <string.h>

#include "picture_internal.h"

static unsigned u16(const uint8_t *p) { return (unsigned)p[0] | (unsigned)p[1] << 8; }
static uint32_t u32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

/* A mask's shift and its largest value, for a channel in bit fields. */
struct field {
    uint32_t mask;
    unsigned shift;
    uint32_t max;
};

static void field_of(struct field *f, uint32_t mask)
{
    f->mask = mask;
    f->shift = 0;
    f->max = 0;

    if (mask == 0) {
        return;
    }

    while (!(mask & 1u)) {
        mask >>= 1;
        f->shift++;
    }

    f->max = mask;
}

static uint8_t field_value(const struct field *f, uint32_t pixel, uint8_t absent)
{
    if (f->mask == 0) {
        return absent;
    }

    uint32_t v = (pixel & f->mask) >> f->shift;

    /* Contiguous masks only: anything wider than its maximum is cut. */
    if (v > f->max) {
        v = f->max;
    }

    return (uint8_t)((v * 255u + f->max / 2) / f->max);
}

enum { BI_RGB = 0, BI_RLE8 = 1, BI_RLE4 = 2, BI_BITFIELDS = 3, BI_JPEG = 4, BI_PNG = 5,
       BI_ALPHABITFIELDS = 6 };

/*
 * The run-length forms, into one index a pixel, bottom row first as the
 * file has them. A pixel the stream never reaches is index 0, as the
 * specification leaves it and every reader paints it.
 */
static int rle_expand(const uint8_t *p, size_t n, unsigned w, unsigned h, int four,
                      uint8_t *idx)
{
    size_t at = 0;
    unsigned x = 0, y = 0;

    while (at + 1 < n) {
        unsigned count = p[at], value = p[at + 1];

        at += 2;

        if (count > 0) {
            for (unsigned k = 0; k < count; k++, x++) {
                if (x < w && y < h) {
                    idx[(size_t)y * w + x] = four ? (uint8_t)((k & 1) ? (value & 15) : (value >> 4))
                                                  : (uint8_t)value;
                }
            }
            continue;
        }

        if (value == 0) {                       /* end of line */
            x = 0;
            y++;
        } else if (value == 1) {                /* end of picture */
            return 0;
        } else if (value == 2) {                /* a move */
            if (at + 1 >= n) {
                return -1;
            }
            x += p[at];
            y += p[at + 1];
            at += 2;
        } else {                                /* `value` pixels as they are */
            size_t bytes = four ? (value + 1) / 2 : value;

            if (at + bytes > n) {
                return -1;
            }

            for (unsigned k = 0; k < value; k++, x++) {
                uint8_t v = four ? (uint8_t)((k & 1) ? (p[at + k / 2] & 15) : (p[at + k / 2] >> 4))
                                 : p[at + k];

                if (x < w && y < h) {
                    idx[(size_t)y * w + x] = v;
                }
            }

            at += (bytes + 1) & ~(size_t)1;     /* to an even byte */
        }

        if (y >= h) {
            return 0;
        }
    }

    return 0;
}

int picture_bmp(const uint8_t *bytes, size_t n, struct picture_facts *facts,
                struct picture_sink *sink, const char **why)
{
    const char *said = NULL;

    if (why == NULL) {
        why = &said;
    }

    if (n < 26 || bytes[0] != 'B' || bytes[1] != 'M') {
        *why = "not a BMP";
        return PICTURE_NOT_MINE;
    }

    uint32_t data_at = u32(bytes + 10);
    uint32_t hsize = u32(bytes + 14);
    long w, h;
    unsigned bpp, compression = BI_RGB, colours = 0;
    size_t palette_at, entry;
    struct field fr, fg, fb, fa;
    int top_down = 0;

    if (hsize == 12) {
        w = (long)u16(bytes + 18);
        h = (long)u16(bytes + 20);
        bpp = u16(bytes + 24);
        entry = 3;
    } else if (hsize >= 40 && hsize <= 124 && 14 + (size_t)hsize <= n) {
        w = (long)(int32_t)u32(bytes + 18);
        h = (long)(int32_t)u32(bytes + 22);
        bpp = u16(bytes + 28);
        compression = u32(bytes + 30);
        colours = u32(bytes + 46);
        entry = 4;
    } else {
        *why = "a bitmap header this reader does not know";
        return PICTURE_BROKEN;
    }

    if (h < 0) {
        top_down = 1;
        h = -h;
    }

    if (w <= 0 || h <= 0) {
        *why = "a bitmap with no pixels";
        return PICTURE_BROKEN;
    }

    if ((unsigned long)w > PICTURE_MAX_SIDE || (unsigned long)h > PICTURE_MAX_SIDE) {
        *why = "a bitmap larger than this kit reads";
        return PICTURE_TOO_LARGE;
    }

    if (compression == BI_JPEG || compression == BI_PNG) {
        *why = "a JPEG or PNG inside a bitmap, which this reader leaves out";
        return PICTURE_BROKEN;
    }

    if (compression != BI_RGB && compression != BI_RLE8 && compression != BI_RLE4
        && compression != BI_BITFIELDS && compression != BI_ALPHABITFIELDS) {
        *why = "a bitmap compression this reader does not know";
        return PICTURE_BROKEN;
    }

    if ((compression == BI_RLE8 && bpp != 8) || (compression == BI_RLE4 && bpp != 4)
        || ((compression == BI_BITFIELDS || compression == BI_ALPHABITFIELDS)
            && bpp != 16 && bpp != 32)
        || (bpp != 1 && bpp != 4 && bpp != 8 && bpp != 16 && bpp != 24 && bpp != 32)) {
        *why = "a bitmap depth this reader does not know";
        return PICTURE_BROKEN;
    }

    if (top_down && (compression == BI_RLE8 || compression == BI_RLE4)) {
        *why = "a run-length bitmap stored top down, which the format forbids";
        return PICTURE_BROKEN;
    }

    /* The masks: in the header from V2 on, or just after a 40-byte one. */
    palette_at = 14 + hsize;
    field_of(&fa, 0);

    if (compression == BI_BITFIELDS || compression == BI_ALPHABITFIELDS) {
        const uint8_t *m;

        if (hsize == 40) {
            unsigned count = compression == BI_ALPHABITFIELDS ? 4 : 3;

            if (palette_at + 4 * count > n) {
                *why = "a bitmap cut short in its masks";
                return PICTURE_BROKEN;
            }
            m = bytes + palette_at;
            palette_at += 4 * count;
            if (count == 4) {
                field_of(&fa, u32(m + 12));
            }
        } else {
            m = bytes + 14 + 40;
            if (hsize >= 56) {
                field_of(&fa, u32(m + 12));
            }
        }

        field_of(&fr, u32(m));
        field_of(&fg, u32(m + 4));
        field_of(&fb, u32(m + 8));
    } else if (bpp == 16) {
        field_of(&fr, 0x7c00);
        field_of(&fg, 0x03e0);
        field_of(&fb, 0x001f);
    } else {
        field_of(&fr, 0x00ff0000);
        field_of(&fg, 0x0000ff00);
        field_of(&fb, 0x000000ff);
        if (bpp == 32 && hsize >= 56 && compression != BI_RGB) {
            field_of(&fa, u32(bytes + 14 + 52));
        }
    }

    /* The palette. */
    uint8_t palette[256][4];
    unsigned palette_n = 0;

    /* An index past the palette is black, as every reader paints it. */
    memset(palette, 0, sizeof palette);
    for (unsigned i = 0; i < 256; i++) {
        palette[i][3] = 255;
    }

    if (bpp <= 8) {
        palette_n = colours ? colours : 1u << bpp;

        if (palette_n > 256) {
            palette_n = 256;
        }

        if (palette_at + palette_n * entry > n) {
            *why = "a bitmap cut short in its palette";
            return PICTURE_BROKEN;
        }

        for (unsigned i = 0; i < palette_n; i++) {
            const uint8_t *e = bytes + palette_at + i * entry;

            palette[i][0] = e[2];
            palette[i][1] = e[1];
            palette[i][2] = e[0];
            palette[i][3] = 255;
        }
    }

    if (data_at >= n) {
        *why = "a bitmap whose pixels lie past its end";
        return PICTURE_BROKEN;
    }

    size_t stride = (((size_t)w * bpp + 31) / 32) * 4;

    if (compression != BI_RLE8 && compression != BI_RLE4
        && data_at + stride * (size_t)(h - 1) + ((size_t)w * bpp + 7) / 8 > n) {
        *why = "a bitmap cut short in its pixels";
        return PICTURE_BROKEN;
    }

    if (facts != NULL) {
        facts->kind = PICTURE_BMP;
        facts->stored_width = facts->width = (unsigned)w;
        facts->stored_height = facts->height = (unsigned)h;
        facts->depth = bpp >= 24 ? 8 : bpp <= 8 ? bpp : 5;
        facts->channels = fa.mask ? 4 : 3;
        facts->alpha = fa.mask != 0;
        facts->orientation = 1;
    }

    if (sink == NULL) {
        return PICTURE_OK;
    }

    sink->orient = 1;
    int r = picture_sink_begin(sink, (unsigned)w, (unsigned)h);

    if (r != PICTURE_OK) {
        *why = r == PICTURE_TOO_LARGE ? "too large" : "no room for the picture";
        return r;
    }

    uint8_t *row = malloc((size_t)w * 4);
    uint8_t *idx = NULL;

    if (row == NULL) {
        *why = "no memory for a row";
        return PICTURE_NO_MEMORY;
    }

    if (compression == BI_RLE8 || compression == BI_RLE4) {
        idx = calloc((size_t)w, (size_t)h);

        if (idx == NULL) {
            free(row);
            *why = "no memory for the bitmap's runs";
            return PICTURE_NO_MEMORY;
        }

        if (rle_expand(bytes + data_at, n - data_at, (unsigned)w, (unsigned)h,
                       compression == BI_RLE4, idx) != 0) {
            free(idx);
            free(row);
            *why = "a run-length bitmap cut short";
            return PICTURE_BROKEN;
        }
    }

    for (long i = 0; i < h; i++) {
        /* The file's row `i`: the bottom one first unless it says otherwise. */
        unsigned y = top_down ? (unsigned)i : (unsigned)(h - 1 - i);
        const uint8_t *src = idx ? idx + (size_t)i * (size_t)w : bytes + data_at + (size_t)i * stride;

        for (long x = 0; x < w; x++) {
            uint8_t *o = row + x * 4;

            if (idx != NULL || bpp == 8) {
                memcpy(o, palette[src[x]], 4);
            } else if (bpp == 4) {
                unsigned v = (x & 1) ? (src[x / 2] & 15u) : (unsigned)(src[x / 2] >> 4);
                memcpy(o, palette[v], 4);
            } else if (bpp == 1) {
                unsigned v = (src[x / 8] >> (7 - (x & 7))) & 1u;
                memcpy(o, palette[v], 4);
            } else if (bpp == 24) {
                o[0] = src[x * 3 + 2];
                o[1] = src[x * 3 + 1];
                o[2] = src[x * 3];
                o[3] = 255;
            } else {
                uint32_t px = bpp == 16 ? (uint32_t)u16(src + x * 2) : u32(src + x * 4);

                o[0] = field_value(&fr, px, 0);
                o[1] = field_value(&fg, px, 0);
                o[2] = field_value(&fb, px, 0);
                o[3] = field_value(&fa, px, 255);
            }
        }

        picture_sink_row8(sink, y, row);
    }

    free(idx);
    free(row);
    return PICTURE_OK;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/*
 * A picture's file in, and the frame cut out of it as another file
 * (`docs/photos.md`, V6 and V7).
 */

#include <stdlib.h>
#include <string.h>

#include "crop.h"
#include "develop.h"
#include "exif.h"
#include "picture.h"
#include "resample.h"

/* A copy is written once, so its quality is kept high. */
enum { COPY_QUALITY = 95 };

struct held {
    void *rows;
    unsigned w, h, depth;
    size_t pitch;
};

static void *room(void *user, unsigned w, unsigned h, unsigned depth, size_t *pitch)
{
    struct held *p = user;

    p->w = w;
    p->h = h;
    p->depth = depth;
    p->pitch = *pitch = (size_t)w * (depth == 16 ? 8 : 4);
    p->rows = p->pitch > SIZE_MAX / h ? NULL : malloc(p->pitch * h);
    return p->rows;
}

int picture_crop_kind(int kind)
{
    return kind == PICTURE_JPEG || kind == PICTURE_WEBP ? kind : PICTURE_PNG;
}

/* A picture with alpha laid on white, for a kind that has none. */
static void on_white(uint32_t *rows, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        uint32_t p = rows[i], a = p >> 24, out = 0xff000000u;

        for (int shift = 0; shift <= 16; shift += 8) {
            uint32_t c = (p >> shift & 255) * a + 255 * (255 - a);

            out |= (c + 127) / 255 << shift;
        }

        rows[i] = out;
    }
}

/*
 * The held picture made `w` by `h`, by Lanczos-3 over premultiplied colour
 * (`resample.h`). False when there is no memory for it.
 */
static int resize(struct held *p, unsigned w, unsigned h)
{
    size_t n = (size_t)p->w * p->h, out = (size_t)w * h;
    size_t need = gfx_resample_room(p->w, p->h, w, h, GFX_FILTER_LANCZOS3);
    uint16_t *big = p->depth == 16 ? p->rows : malloc(n * 8);
    void *scratch = malloc(need), *rows = malloc(out * 8);
    int ok = big && scratch && rows;

    if (ok) {
        const uint32_t *words = p->rows;

        for (size_t i = 0; i < n; i++) {
            uint16_t *q = big + 4 * i;

            if (p->depth == 8) {
                for (int c = 0; c < 3; c++) q[c] = (uint16_t)((words[i] >> (16 - 8 * c) & 255) * 257);
                q[3] = (uint16_t)((words[i] >> 24) * 257);
            }
            for (int c = 0; q[3] != 65535 && c < 3; c++) q[c] = (uint16_t)(((uint32_t)q[c] * q[3] + 32767) / 65535);
        }

        ok = gfx_resample16(big, p->w, p->w, p->h, rows, w, w, h, GFX_FILTER_LANCZOS3, scratch);
    }

    if (big != p->rows) free(big);
    free(scratch);

    if (!ok) {
        free(rows);
        return 0;
    }

    free(p->rows);
    p->rows = rows;

    /* Back to straight colour, and to a word a pixel in the same rows. */
    for (size_t i = 0; i < out; i++) {
        uint16_t *q = (uint16_t *)rows + 4 * i;
        uint32_t a = q[3], word = 0;

        for (int c = 0; a != 0 && a != 65535 && c < 3; c++) {
            uint32_t v = (uint32_t)(((uint64_t)q[c] * 65535 + a / 2) / a);

            q[c] = (uint16_t)(v > 65535 ? 65535 : v);
        }

        if (p->depth == 8) {
            for (int c = 0; c < 4; c++) word |= (q[c] + 128u) / 257 << (c == 3 ? 24 : 16 - 8 * c);
            memcpy((uint8_t *)rows + 4 * i, &word, 4);
        }
    }

    p->w = w;
    p->h = h;
    p->pitch = (size_t)w * (p->depth / 2);
    return 1;
}

int picture_crop(const uint8_t *bytes, size_t n, const struct picture_frame *f,
                 unsigned w, unsigned h, const struct gfx_develop *d,
                 const struct picture_finish *finish, const struct picture_io *io, const char **why)
{
    struct picture_facts facts;
    int r = picture_probe(bytes, n, &facts, why);

    if (r != PICTURE_OK) {
        return r;
    }

    const int kind = picture_crop_kind(finish->kind ? finish->kind : facts.kind);

    struct picture_decode_options read = {
        kind == PICTURE_PNG && facts.depth > 8 ? 16u : 8u, 0, 0
    };
    struct picture_encode_options how = {
        kind, read.depth, finish->quality ? finish->quality : COPY_QUALITY,
        kind == PICTURE_WEBP && finish->quality == 0 && facts.kind == PICTURE_WEBP && n >= 16 && memcmp(bytes + 12, "VP8L", 4) == 0,
        facts.alpha && kind != PICTURE_JPEG, NULL, 0
    };
    struct held src = { NULL, 0, 0, 0, 0 }, cut = { NULL, 0, 0, 0, 0 };
    uint8_t *exif = NULL;
    size_t pitch, exif_n = 0;

    r = picture_decode(bytes, n, &read, room, &src, &facts, why);

    if (r == PICTURE_OK) {
        unsigned uw = f->orientation >= 5 ? src.h : src.w;
        unsigned uh = f->orientation >= 5 ? src.w : src.h;

        if (w == 0 || h == 0 || w > uw || h > uh) {
            *why = "the frame is larger than the picture";
            r = PICTURE_REFUSED;
        } else if (room(&cut, w, h, src.depth, &pitch) == NULL) {
            *why = "no memory for the picture";
            r = PICTURE_NO_MEMORY;
        }
    }

    if (r == PICTURE_OK) {
        picture_cut(src.rows, src.w, src.h, src.depth, src.pitch, f, cut.rows, w, h, cut.pitch);
        free(src.rows);
        src.rows = NULL;

        if (d && !gfx_develop(d, cut.rows, cut.depth, cut.pitch, cut.rows, cut.pitch, w, h, 1, NULL)) {
            *why = "no memory for the picture";
            r = PICTURE_NO_MEMORY;
        }
    }

    if (r == PICTURE_OK && finish->w && finish->h && (finish->w != w || finish->h != h)) {
        if (resize(&cut, finish->w, finish->h)) {
            w = finish->w;
            h = finish->h;
        } else {
            *why = "no memory for the picture";
            r = PICTURE_NO_MEMORY;
        }
    }

    if (r == PICTURE_OK) {
        size_t at = finish->facts == PICTURE_FACTS_NONE ? 0 : gfx_exif_find(bytes, n, &exif_n);

        if (facts.alpha && kind == PICTURE_JPEG) {
            on_white(cut.rows, (size_t)w * h);
        }

        /* The camera's facts go with it, and an EXIF that is broken does not. */
        exif = at ? malloc(exif_n) : NULL;

        if (exif) {
            memcpy(exif, bytes + at, exif_n);

            if (gfx_exif_for_copy(exif, exif_n, w, h) == 0
                && (finish->facts != PICTURE_FACTS_NO_PLACE || gfx_exif_drop_place(exif, exif_n) == 0)) {
                how.exif = exif;
                how.exif_n = exif_n;
            }
        }

        r = picture_encode(cut.rows, w, h, cut.depth, cut.pitch, &how, io, why);
    }

    free(exif);
    free(src.rows);
    free(cut.rows);
    return r;
}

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

int picture_crop(const uint8_t *bytes, size_t n, const struct picture_frame *f,
                 unsigned w, unsigned h, const struct gfx_develop *d, int kind,
                 const struct picture_io *io, const char **why)
{
    struct picture_facts facts;
    int r = picture_probe(bytes, n, &facts, why);

    if (r != PICTURE_OK) {
        return r;
    }

    kind = picture_crop_kind(kind ? kind : facts.kind);

    struct picture_decode_options read = {
        kind == PICTURE_PNG && facts.depth > 8 ? 16u : 8u, 0, 0
    };
    struct picture_encode_options how = {
        kind, read.depth, COPY_QUALITY,
        kind == PICTURE_WEBP && facts.kind == PICTURE_WEBP && n >= 16 && memcmp(bytes + 12, "VP8L", 4) == 0,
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

        if (d && !gfx_develop(d, cut.rows, cut.depth, cut.pitch, cut.rows, cut.pitch, w, h, 1)) {
            *why = "no memory for the picture";
            r = PICTURE_NO_MEMORY;
        }
    }

    if (r == PICTURE_OK) {
        size_t at = gfx_exif_find(bytes, n, &exif_n);

        if (facts.alpha && kind == PICTURE_JPEG) {
            on_white(cut.rows, (size_t)w * h);
        }

        /* The camera's facts go with it, and an EXIF that is broken does not. */
        exif = at ? malloc(exif_n) : NULL;

        if (exif) {
            memcpy(exif, bytes + at, exif_n);

            if (gfx_exif_for_copy(exif, exif_n, w, h) == 0) {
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

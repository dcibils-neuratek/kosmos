/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_PICTURE_INTERNAL_H
#define KOSMOS_PICTURE_INTERNAL_H

/*
 * **What the Picture Kit's readers share** (`picture.c`, `bmp.c`): the
 * sink every reader hands its rows to, one stored row at a time, at 8 or 16
 * bits, RGBA. The sink converts the row to sRGB when the picture carried a
 * profile, and lands each pixel where the orientation puts it, at the depth
 * the caller asked for - so a picture is decoded once and copied once, into
 * rows the caller owns, and never held twice by this kit.
 */

#include <stddef.h>
#include <stdint.h>

#include "picture.h"

struct picture_sink {
    picture_room room;
    void *user;
    uint8_t *dst;                   /* the caller's rows, once asked for */
    size_t pitch;
    unsigned sw, sh;                /* the picture as stored */
    unsigned uw, uh;                /* and upright */
    unsigned orient;                /* 1 to 8 */
    unsigned depth;                 /* what the caller's rows are: 8 or 16 */
    void *profile;                  /* a parsed source profile, or NULL: sRGB */
    int keep_profile;               /* 1: leave the pixels in the file's colour */
};

/*
 * Sizes the sink and asks the caller for its rows. PICTURE_TOO_LARGE past
 * PICTURE_MAX_SIDE, PICTURE_NO_MEMORY when `room` says no.
 */
int picture_sink_begin(struct picture_sink *s, unsigned stored_w, unsigned stored_h);

/* One stored row `y`, `sw` pixels, RGBA: converted in place, then landed. */
void picture_sink_row8(struct picture_sink *s, unsigned y, uint8_t *rgba);
void picture_sink_row16(struct picture_sink *s, unsigned y, uint16_t *rgba);

/*
 * **BMP** (`bmp.c`): Windows' bitmap, the forms anything writes - 1, 4, 8,
 * 16, 24 and 32 bits, uncompressed or with bit fields, RLE4 and RLE8, top
 * down or bottom up. The facts' size and depth, then each row into the
 * sink when `sink` is not NULL.
 */
int picture_bmp(const uint8_t *bytes, size_t n, struct picture_facts *facts,
                struct picture_sink *sink, const char **why);

#endif /* KOSMOS_PICTURE_INTERNAL_H */

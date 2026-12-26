/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_PICTURE_CROP_H
#define KOSMOS_PICTURE_CROP_H

/*
 * A frame cut out of a picture that is turned, flipped and straightened, in
 * one pass over its pixels (`docs/photos.md`, V6). Rows are `picture.h`'s: a
 * word a pixel at 8 bits, four `uint16_t` at 16, alpha last and not
 * premultiplied.
 */

#include <stddef.h>
#include <stdint.h>

/*
 * `orientation`, 1 to 8, is applied first and gives the upright picture.
 * That is turned `angle` degrees clockwise about its middle, and `x`, `y` is
 * the frame's middle from there, in the picture's pixels.
 */
struct picture_frame {
    unsigned orientation;
    double angle;
    double x, y;
};

/*
 * The frame `w` by `h`, a pixel to a pixel, into `dst`. With an angle of 0
 * pixels are copied as they are; otherwise each is worked out from the
 * sixteen around it (Catmull-Rom). Past the picture its edge stands in.
 */
void picture_cut(const void *src, unsigned sw, unsigned sh, unsigned depth, size_t spitch,
                 const struct picture_frame *f, void *dst, unsigned w, unsigned h, size_t dpitch);

/*
 * The same picture drawn into a `w` by `h` view, 8 bits, `scale` view pixels
 * to a picture's, `outside` where there is no picture. From the four pixels
 * around each, for a window to show while the frame and the angle move.
 */
void picture_look(const void *src, unsigned sw, unsigned sh, size_t spitch,
                  const struct picture_frame *f, double scale, uint32_t outside,
                  uint32_t *dst, unsigned w, unsigned h, size_t dpitch);

/* The kind of file a crop of a picture of `kind` is: its own, or PNG when
 * the kit does not write its own. */
int picture_crop_kind(int kind);

/*
 * What the file is: a `kind`, or 0 for the picture's own; a `quality` of 1 to
 * 100 for a JPEG or a WebP, or 0 for a copy's; its size, or 0 for the
 * frame's; and which of the camera's facts go with it.
 */
enum { PICTURE_FACTS_ALL, PICTURE_FACTS_NO_PLACE, PICTURE_FACTS_NONE };

struct picture_finish {
    int kind;
    int quality;
    unsigned w, h;
    int facts;
};

/*
 * The frame `w` by `h` out of the file in `bytes`, written to `io` as `how`
 * says, of a kind `picture_crop_kind` gives. A JPEG of a picture with alpha
 * has white behind it. `f->orientation` is on top of the file's own. A PNG
 * keeps its depth, and the camera's thumbnail never goes along. `d`, when it
 * is not NULL, is how the frame is developed (`develop.h`), before it is made
 * another size.
 */
struct picture_io;
struct gfx_develop;
int picture_crop(const uint8_t *bytes, size_t n, const struct picture_frame *f,
                 unsigned w, unsigned h, const struct gfx_develop *d,
                 const struct picture_finish *how, const struct picture_io *io, const char **why);

#endif /* KOSMOS_PICTURE_CROP_H */

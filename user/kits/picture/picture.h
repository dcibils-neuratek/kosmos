/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_PICTURE_H
#define KOSMOS_PICTURE_H

/*
 * **The Picture Kit's door** (`docs/photoedit.md` §4 and P2): every picture
 * format the media family reads and writes, behind one door. Kosmos Paint
 * opens its pictures here, and Photo Viewer's edits (`docs/photos.md` V4)
 * will save through here; whatever else wants a picture at 16 bits, with
 * its colour profile honoured, or wants to write one, asks here rather than
 * growing a reader of its own.
 *
 * - **Read**: PNG (libpng, 8 and 16 bits), JPEG (libjpeg-turbo), WebP
 *   (libwebp), AVIF (libavif on dav1d), TIFF (libtiff), GIF (the Graphics
 *   Kit's own, `gfx_gif_decode_into`, so this adds no second GIF reader)
 *   and BMP (`bmp.c`, the one BMP reader in the tree).
 * - **Write**: PNG, JPEG and WebP, through a `struct picture_io` that
 *   takes the file a piece at a time, so a large picture is never held
 *   twice.
 * - **Upright**: a JPEG's, a PNG's (`eXIf`), a WebP's and a TIFF's
 *   orientation, applied in the pass that lands each row - EXIF read by
 *   the system's one reader, `exif.c`.
 * - **Colour**: an embedded ICC profile is read and the picture converted
 *   to sRGB through skcms (decision 8), in the same pass. A picture with
 *   no profile is taken to be sRGB, as every browser takes it.
 *
 * **Plain C with no Lua and no state**, as `picture_decode.h`'s decoders
 * are, and safe on any thread: `picture_kosmos.c` is its Lua door,
 * `/Kosmos/Kits/picture`, and `tools/test_picture.c` holds it on the Mac to
 * each library called directly and to macOS's own decoders.
 *
 * **Pixels come out in rows the caller owns**, as `picture_decode.h`'s do,
 * through `room`: at 8 bits a word a pixel, 0xAARRGGBB as every surface
 * holds it; at 16 bits four `uint16_t`, R, G, B, A. Neither is
 * premultiplied. The pitch is the caller's, in bytes.
 */

#include <stddef.h>
#include <stdint.h>

#include "exif.h"

enum picture_result {
    PICTURE_OK = 0,
    PICTURE_NOT_MINE = -1,      /* not a format this kit reads */
    PICTURE_BROKEN = -2,        /* the format's, and broken: `why` says how */
    PICTURE_TOO_LARGE = -3,     /* past PICTURE_MAX_SIDE or the room asked for */
    PICTURE_NO_MEMORY = -4,     /* `room` said no, or a library could not allocate */
    PICTURE_REFUSED = -5,       /* a writer asked for what it cannot write */
};

/* The longest side read or written: 32768, a 1-gigapixel picture. */
#define PICTURE_MAX_SIDE 32768u

enum picture_kind {
    PICTURE_UNKNOWN = 0,
    PICTURE_PNG, PICTURE_JPEG, PICTURE_WEBP, PICTURE_AVIF,
    PICTURE_TIFF, PICTURE_GIF, PICTURE_BMP,
};

/*
 * **What a picture says about itself**, without its pixels decoded.
 * `width` and `height` are the upright picture's - a phone's portrait
 * photograph stored on its side is taller than it is wide here - and
 * `stored_width`, `stored_height` as the file holds them.
 */
struct picture_facts {
    int kind;                       /* enum picture_kind */
    unsigned width, height;
    unsigned stored_width, stored_height;
    unsigned depth;                 /* bits a channel in the file: 1 to 16 */
    unsigned channels;              /* 1 grey, 2 grey and alpha, 3, 4 */
    int alpha;                      /* 1 when the file can say transparent */
    unsigned orientation;           /* 1 to 8, 1 when it says nothing */
    size_t icc_bytes;               /* 0 when there is no profile */
    char profile[64];               /* the profile's own description, or "" */
    int exif;                       /* enum GFX_EXIF_*: whether `camera` is filled */
    struct gfx_exif camera;
};

/* "png", "jpeg", ... - or NULL for PICTURE_UNKNOWN. */
const char *picture_kind_name(int kind);

/* The kind, from the first bytes and never from a name. */
int picture_kind_of(const uint8_t *bytes, size_t n);

/* The facts, from the bytes whole. `*why` (may be NULL) a constant. */
int picture_probe(const uint8_t *bytes, size_t n, struct picture_facts *out,
                  const char **why);

/*
 * Rows to land a `w` by `h` picture in, at `depth` bits (8 or 16), and
 * their pitch in bytes; NULL refuses, and nothing is written. Asked once,
 * with the upright size, before any pixel is decoded.
 */
typedef void *(*picture_room)(void *user, unsigned w, unsigned h, unsigned depth,
                              size_t *pitch);

/*
 * How to decode. `depth` is what the rows are: 8 or 16 - an 8-bit file
 * read at 16 has each value widened (v * 257), a 16-bit file read at 8
 * rounded. `keep_profile` 1 leaves the pixels in the file's own colour,
 * for a document that keeps its profile (P10); 0 converts to sRGB.
 * `ignore_orientation` 1 lands the rows as stored: a control the suites
 * use, and nothing a person is offered.
 */
struct picture_decode_options {
    unsigned depth;
    int keep_profile;
    int ignore_orientation;
};

int picture_decode(const uint8_t *bytes, size_t n, const struct picture_decode_options *how,
                   picture_room room, void *user, struct picture_facts *facts,
                   const char **why);

/*
 * **Writing**: the encoder hands the file to `write` a piece at a time, in
 * order; a non-zero answer stops it, and the encode says
 * PICTURE_NO_MEMORY. Nothing is held whole but what the format's library
 * holds itself (WebP's encoder keeps its output until the end, and says
 * so).
 */
struct picture_io {
    void *user;
    int (*write)(void *user, const void *bytes, size_t n);
};

/*
 * What to write. `kind` PNG, JPEG or WebP. `quality` 1 to 100 for JPEG and
 * lossy WebP (90 when 0); `lossless` 1 for WebP lossless. `depth` 16 is
 * PNG only; JPEG and WebP write eight bits. `alpha` 0 writes no alpha
 * channel (JPEG has none whatever this says).
 */
struct picture_encode_options {
    int kind;
    unsigned depth;
    int quality;
    int lossless;
    int alpha;
    const uint8_t *exif;            /* a TIFF block for PNG or JPEG to carry, or NULL */
    size_t exif_n;
};

/*
 * `rows` as `picture_decode` lands them: at `depth` 8 a word a pixel
 * 0xAARRGGBB, at 16 four `uint16_t` RGBA; `pitch` in bytes. The written
 * picture is sRGB and says so (PNG's `sRGB` chunk), and carries no facts but
 * `exif`.
 */
int picture_encode(const void *rows, unsigned w, unsigned h, unsigned depth, size_t pitch,
                   const struct picture_encode_options *how, const struct picture_io *io,
                   const char **why);

/*
 * A PNG written again as `orientation`, 1 to 8, would show it, with its
 * samples as the file has them: the same depth, palette and profile, and its
 * other chunks kept. An orientation it carried becomes 1. An animated PNG is
 * refused.
 */
int picture_turn(const uint8_t *bytes, size_t n, unsigned orientation,
                 const struct picture_io *io, const char **why);

/*
 * **Colour**, by skcms. A profile read from ICC bytes, and rows at `depth`
 * converted in place from it to sRGB. `picture_profile_ok` says whether
 * skcms could make sense of the bytes at all; a profile it cannot use
 * leaves `picture_decode` with the pixels as the file had them, and the
 * facts' `profile` says "(not understood)".
 */
int picture_profile_ok(const uint8_t *icc, size_t n);
int picture_to_srgb(const uint8_t *icc, size_t n, void *rows, unsigned w, unsigned h,
                    unsigned depth, size_t pitch);

/*
 * **A decoded picture's fingerprint**: FNV-1a, 64 bits, over each row's
 * pixels and none of its padding - what `test_picture` writes beside its
 * pictures on the Mac and `pic:digest()` says inside Kosmos, so the two
 * decodes are held to each other picture by picture (`run_picture.py`).
 */
uint64_t picture_digest(const void *rows, unsigned w, unsigned h, unsigned depth, size_t pitch);

#endif /* KOSMOS_PICTURE_H */

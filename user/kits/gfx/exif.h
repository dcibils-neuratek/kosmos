/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **EXIF, read once, by one reader** (`docs/photos.md`, decision 4 and V2):
 * what a camera or a phone wrote into a photograph about itself - which way
 * up it is, the camera and the lens, the exposure, when, where - and where
 * its own small thumbnail is. Photo Viewer's Info, a JPEG decoded upright
 * by `picture_decode.c`, and later the Library kit's `photo:` facts and the
 * Picture Kit's `picture_probe`, all ask here, so there is one reader of
 * these bytes in the system rather than one per caller.
 *
 * **Plain C with no Lua and no state**, as the decoders are
 * (`picture_decode.h`): safe on any thread, held on the Mac by
 * `tools/test_exif.c`. `formats.c` is its Lua door, `gfx.exif`.
 *
 * **The bytes are not trusted.** An IFD is twelve bytes an entry and a
 * count anybody can write, and every offset in it points wherever its
 * writer liked. So an IFD that starts or ends past the bytes given, or one
 * that is reached twice (a loop), refuses the whole read; a single value
 * whose offset is past the end is left out and counted in `bad_tags`, and
 * the rest is still read. Nothing is allocated and nothing is followed more
 * than once: IFD0, IFD1 after it, and the Exif and GPS IFDs IFD0 points
 * to, and no others.
 */

#ifndef KOSMOS_EXIF_H
#define KOSMOS_EXIF_H

#include <stddef.h>
#include <stdint.h>

/* What a read came to. */
enum {
    GFX_EXIF_FOUND   =  1,      /* EXIF there, and read                     */
    GFX_EXIF_NONE    =  0,      /* a picture with no EXIF, which is common  */
    GFX_EXIF_REFUSED = -1       /* EXIF there and broken: `why` says how    */
};

/* A TIFF rational: `num` over `den`, `den` 0 when absent or meaningless. */
struct gfx_exif_rational {
    uint32_t num, den;
};

struct gfx_exif {
    /*
     * **Which way up**, 1 to 8 as the tag numbers them (1 is upright, 6 is
     * a phone held upright, 3 upside down), or 0 when the picture says
     * nothing - which is upright. `orientation_at` is the offset, in the
     * bytes given, of the tag's two-byte value, and `big_endian` its byte
     * order, so the value can be rewritten in place without re-encoding
     * (`photos.md` decision 3); 0 when there is no tag to rewrite.
     */
    unsigned orientation;
    size_t orientation_at;
    int big_endian;

    /* Strings, cut to fit and ended; empty when absent. */
    char make[48];
    char model[64];
    char lens[64];
    char software[48];

    /* "YYYY:MM:DD HH:MM:SS": when it was taken (DateTimeOriginal), or else
     * when it was last written (DateTime). */
    char taken[20];

    struct gfx_exif_rational exposure;     /* seconds: 1/250 is 1 over 250 */
    struct gfx_exif_rational fnumber;      /* f/5.6 is 56 over 10          */
    struct gfx_exif_rational focal;        /* millimetres                  */
    unsigned iso;                          /* 0 when absent                */
    int flash;                             /* the tag's bits, or -1        */
    unsigned colour_space;                 /* 1 sRGB, 65535 uncalibrated, 0 */
    unsigned width, height;                /* PixelX/YDimension, or 0      */

    /*
     * **Where**: three rationals each, degrees, minutes and seconds, with
     * the reference letter beside them ('N' or 'S', 'E' or 'W').
     */
    int has_place;
    struct gfx_exif_rational lat[3], lon[3];
    char lat_ref, lon_ref;
    int has_altitude;
    struct gfx_exif_rational altitude;     /* metres                       */
    unsigned altitude_ref;                 /* 1: below sea level           */

    /* The camera's own JPEG thumbnail, as offset and length in the bytes
     * given; both 0 when there is none, or it lies past them. */
    size_t thumb_at, thumb_bytes;

    /* Values left out because their offsets lay past the end. */
    unsigned bad_tags;
};

/*
 * A JPEG's EXIF, from its first bytes: the file whole, or as much of its
 * start as was read - the APP1 segment comes before the picture, so 128 KB
 * holds it in every file a camera writes. `*why` (may be NULL) is a string
 * constant on GFX_EXIF_REFUSED.
 */
int gfx_exif_read(const uint8_t *bytes, size_t n, struct gfx_exif *out,
                  const char **why);

/*
 * The same from a TIFF block - "II*\0" or "MM\0*" and what follows - the
 * form PNG's eXIf and WebP's EXIF chunk carry it in. `base` is where the
 * block starts in whatever the caller will rewrite or slice, and is added
 * to every offset handed back.
 */
int gfx_exif_read_tiff(const uint8_t *tiff, size_t n, size_t base,
                       struct gfx_exif *out, const char **why);

/*
 * Just which way up, for a decoder: 1 to 8, or 1 when the bytes say
 * nothing or say it wrongly. Reads only the segments before the picture.
 */
unsigned gfx_exif_orientation(const uint8_t *bytes, size_t n);

/* A change to a file: `remove` bytes at `at` replaced by `insert` others. */
struct gfx_exif_change {
    size_t at, remove, insert;
};

#define GFX_EXIF_CHANGE_MOST (2 + 65535)

/*
 * The change that makes a JPEG say `orientation`, 1 to 8, with its picture
 * and every other fact untouched. `bytes` is the file's start, as for
 * `gfx_exif_read`, and `out` has room for GFX_EXIF_CHANGE_MOST bytes, the
 * ones to insert. A tag that is there has its two bytes rewritten; an EXIF
 * without one is given it; a file with no EXIF is given a small one.
 * Returns 0, or -1 and why.
 */
int gfx_exif_turn(const uint8_t *bytes, size_t n, unsigned orientation,
                  struct gfx_exif_change *change, uint8_t *out, const char **why);

/*
 * Where the TIFF block of a whole JPEG's, PNG's or WebP's EXIF starts, and
 * its length in `*len`; 0 when there is none.
 */
size_t gfx_exif_find(const uint8_t *bytes, size_t n, size_t *len);

/*
 * A TIFF block changed for a copy of its picture that is upright and `w` by
 * `h`: the orientation becomes 1, the size is the copy's, and the camera's
 * thumbnail is cleared and no longer reached. Returns 0, or -1 when the
 * block cannot be read and must be left out.
 */
int gfx_exif_for_copy(uint8_t *tiff, size_t n, unsigned w, unsigned h);

/*
 * Where the picture was taken removed from a TIFF block: the GPS facts and
 * their bytes, and the camera's own notes, which some cameras write a place
 * into. Returns 0, or -1 when a place may still be in it and the block must
 * be left out.
 */
int gfx_exif_drop_place(uint8_t *tiff, size_t n);

#endif

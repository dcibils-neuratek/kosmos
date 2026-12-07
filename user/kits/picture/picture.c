/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Picture Kit** (`picture.h`, `docs/photoedit.md` P2): every format
 * the media family reads and writes, each by the library that is its
 * reference - libpng, libjpeg-turbo, libwebp, libavif on dav1d, libtiff,
 * all W5's builds (`tools/w5_build.py`) - and GIF by the Graphics Kit's own
 * reader and BMP by `bmp.c`, so the tree gains no second reader of either.
 *
 * **One pass, one copy.** A reader hands each stored row to the sink
 * (`picture_internal.h`), which converts it from the picture's profile to
 * sRGB through skcms and lands every pixel where the orientation says, at
 * the depth the caller asked - so the pixels are written once, into the
 * caller's rows. Three readers cannot hand rows over one at a time and hold
 * the picture once more while they decode: an interlaced PNG (its passes
 * fill the rows out of order), a WebP (libwebp decodes whole; straight into
 * the caller's rows when nothing has to move) and an AVIF (libavif converts
 * the whole frame from YUV).
 *
 * **Nothing here trusts a file.** Each library is told where its bytes end
 * and how large a picture may be, every size is held to PICTURE_MAX_SIDE
 * before memory is asked for it, and libpng's and libjpeg's errors come
 * back through `setjmp` with their sentence rather than ending the process.
 */

#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <png.h>
#include <jpeglib.h>
#include <jerror.h>
#include <webp/decode.h>
#include <webp/encode.h>
#include <webp/demux.h>
#include <avif/avif.h>
#include <tiffio.h>

#include "skcms.h"

#include "exif.h"
#include "picture_decode.h"
#include "picture_internal.h"

/* ------------------------------------------------------------------ */
/* Kinds                                                               */
/* ------------------------------------------------------------------ */

const char *picture_kind_name(int kind)
{
    static const char *const names[] = {
        NULL, "png", "jpeg", "webp", "avif", "tiff", "gif", "bmp",
    };

    return kind > 0 && kind <= PICTURE_BMP ? names[kind] : NULL;
}

/* An AVIF's `ftyp`: its major brand, or any compatible one, `avif` or `avis`. */
static int is_avif(const uint8_t *b, size_t n)
{
    if (n < 16 || memcmp(b + 4, "ftyp", 4) != 0) {
        return 0;
    }

    size_t box = (size_t)b[0] << 24 | (size_t)b[1] << 16 | (size_t)b[2] << 8 | b[3];

    if (box < 16 || box > n) {
        box = n < 64 ? n : 64;
    }

    for (size_t at = 8; at + 4 <= box; at += 4) {
        if (at == 12) {
            continue;                           /* the minor version */
        }
        if (memcmp(b + at, "avif", 4) == 0 || memcmp(b + at, "avis", 4) == 0) {
            return 1;
        }
    }

    return 0;
}

int picture_kind_of(const uint8_t *b, size_t n)
{
    if (n >= 8 && memcmp(b, "\x89PNG\r\n\x1a\n", 8) == 0) return PICTURE_PNG;
    if (n >= 3 && b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) return PICTURE_JPEG;
    if (n >= 12 && memcmp(b, "RIFF", 4) == 0 && memcmp(b + 8, "WEBP", 4) == 0) return PICTURE_WEBP;
    if (is_avif(b, n)) return PICTURE_AVIF;
    if (n >= 4 && (memcmp(b, "II*\0", 4) == 0 || memcmp(b, "MM\0*", 4) == 0)) return PICTURE_TIFF;
    if (n >= 6 && (memcmp(b, "GIF87a", 6) == 0 || memcmp(b, "GIF89a", 6) == 0)) return PICTURE_GIF;
    if (n >= 2 && b[0] == 'B' && b[1] == 'M') return PICTURE_BMP;
    return PICTURE_UNKNOWN;
}

/* ------------------------------------------------------------------ */
/* Colour                                                              */
/* ------------------------------------------------------------------ */

/*
 * A profile skcms understands, made ready to convert from: NULL when it is
 * not RGB (a grey or CMYK profile - the pixels are left as they are, which
 * for grey is right to within its curve), when skcms cannot read it, or
 * when it already is sRGB, to within skcms's own measure.
 */
static skcms_ICCProfile *profile_from(const uint8_t *icc, size_t n)
{
    skcms_ICCProfile *p;

    if (icc == NULL || n < 132) {
        return NULL;
    }

    p = malloc(sizeof *p);

    if (p == NULL) {
        return NULL;
    }

    if (!skcms_Parse(icc, n, p) || p->data_color_space != skcms_Signature_RGB
        || skcms_ApproximatelyEqualProfiles(p, skcms_sRGB_profile())) {
        free(p);
        return NULL;
    }

    return p;
}

/* The profile a decode converts from: none when the caller keeps the file's colour. */
static skcms_ICCProfile *sink_profile(const struct picture_sink *s, const void *icc, size_t n)
{
    return s->keep_profile ? NULL : profile_from(icc, n);
}

int picture_profile_ok(const uint8_t *icc, size_t n)
{
    skcms_ICCProfile p;

    return icc != NULL && n >= 132 && skcms_Parse(icc, n, &p);
}

static void convert_row(const skcms_ICCProfile *p, void *row, unsigned w, unsigned depth,
                        int argb)
{
    skcms_PixelFormat f = depth == 16 ? skcms_PixelFormat_RGBA_16161616LE
                        : argb ? skcms_PixelFormat_BGRA_8888 : skcms_PixelFormat_RGBA_8888;

    skcms_Transform(row, f, skcms_AlphaFormat_Unpremul, p,
                    row, f, skcms_AlphaFormat_Unpremul, skcms_sRGB_profile(), w);
}

int picture_to_srgb(const uint8_t *icc, size_t n, void *rows, unsigned w, unsigned h,
                    unsigned depth, size_t pitch)
{
    skcms_ICCProfile *p = profile_from(icc, n);

    if (p == NULL) {
        return picture_profile_ok(icc, n) ? PICTURE_OK : PICTURE_BROKEN;
    }

    for (unsigned y = 0; y < h; y++) {
        convert_row(p, (uint8_t *)rows + (size_t)y * pitch, w, depth, 1);
    }

    free(p);
    return PICTURE_OK;
}

static uint32_t be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

/*
 * **The profile's own name**, from its `desc` tag: a v2 profile's ASCII
 * text, or a v4 profile's first `mluc` record, UTF-16 cut to its ASCII.
 * skcms does not read it; a person choosing a working space (P10) does.
 */
static void profile_name(const uint8_t *icc, size_t n, char *out, size_t room)
{
    out[0] = '\0';

    if (icc == NULL || n < 132 || room < 2) {
        return;
    }

    uint32_t count = be32(icc + 128);

    for (uint32_t i = 0; i < count && 132 + (size_t)(i + 1) * 12 <= n; i++) {
        const uint8_t *e = icc + 132 + (size_t)i * 12;
        uint32_t at = be32(e + 4), size = be32(e + 8);

        if (memcmp(e, "desc", 4) != 0 || at > n || size > n - at || size < 12) {
            continue;
        }

        const uint8_t *t = icc + at;
        size_t k = 0;

        if (memcmp(t, "desc", 4) == 0) {
            uint32_t len = be32(t + 8);

            for (uint32_t j = 0; j < len && 12 + j < size && k + 1 < room; j++) {
                if (t[12 + j] == 0) break;
                out[k++] = (char)(t[12 + j] < 32 || t[12 + j] > 126 ? '?' : t[12 + j]);
            }
        } else if (memcmp(t, "mluc", 4) == 0 && size >= 28) {
            uint32_t len = be32(t + 20), off = be32(t + 24);

            for (uint32_t j = 0; j + 1 < len && (size_t)off + j + 1 < size && k + 1 < room; j += 2) {
                unsigned c = (unsigned)t[off + j] << 8 | t[off + j + 1];

                if (c == 0) break;
                out[k++] = (char)(c < 32 || c > 126 ? '?' : c);
            }
        }

        out[k] = '\0';
        return;
    }
}

static void note_profile(struct picture_facts *f, const uint8_t *icc, size_t n)
{
    f->icc_bytes = icc ? n : 0;
    f->profile[0] = '\0';

    if (icc == NULL || n == 0) {
        return;
    }

    if (!picture_profile_ok(icc, n)) {
        strncpy(f->profile, "(not understood)", sizeof f->profile - 1);
        return;
    }

    profile_name(icc, n, f->profile, sizeof f->profile);
}

/* ------------------------------------------------------------------ */
/* The sink                                                            */
/* ------------------------------------------------------------------ */

int picture_sink_begin(struct picture_sink *s, unsigned sw, unsigned sh)
{
    if (sw == 0 || sh == 0 || sw > PICTURE_MAX_SIDE || sh > PICTURE_MAX_SIDE) {
        return PICTURE_TOO_LARGE;
    }

    if (s->orient < 1 || s->orient > 8) {
        s->orient = 1;
    }

    s->sw = sw;
    s->sh = sh;
    s->uw = s->orient >= 5 ? sh : sw;
    s->uh = s->orient >= 5 ? sw : sh;
    s->dst = s->room(s->user, s->uw, s->uh, s->depth, &s->pitch);

    return s->dst != NULL ? PICTURE_OK : PICTURE_NO_MEMORY;
}

/* Where stored pixel (x, y) lands upright (`picture_decode.c`'s table). */
static inline void land(const struct picture_sink *s, unsigned x, unsigned y,
                        unsigned *tx, unsigned *ty)
{
    unsigned w = s->sw, h = s->sh;

    switch (s->orient) {
    case 2: *tx = w - 1 - x; *ty = y; break;
    case 3: *tx = w - 1 - x; *ty = h - 1 - y; break;
    case 4: *tx = x; *ty = h - 1 - y; break;
    case 5: *tx = y; *ty = x; break;
    case 6: *tx = h - 1 - y; *ty = x; break;
    case 7: *tx = h - 1 - y; *ty = w - 1 - x; break;
    case 8: *tx = y; *ty = w - 1 - x; break;
    default: *tx = x; *ty = y; break;
    }
}

void picture_sink_row8(struct picture_sink *s, unsigned y, uint8_t *rgba)
{
    if (y >= s->sh) {
        return;
    }

    if (s->profile != NULL) {
        convert_row(s->profile, rgba, s->sw, 8, 0);
    }

    if (s->orient == 1 && s->depth == 8) {
        uint32_t *o = (uint32_t *)(s->dst + (size_t)y * s->pitch);

        for (unsigned x = 0; x < s->sw; x++) {
            const uint8_t *p = rgba + x * 4;

            o[x] = (uint32_t)p[3] << 24 | (uint32_t)p[0] << 16 | (uint32_t)p[1] << 8 | p[2];
        }
        return;
    }

    for (unsigned x = 0; x < s->sw; x++) {
        const uint8_t *p = rgba + x * 4;
        unsigned tx, ty;

        land(s, x, y, &tx, &ty);

        if (s->depth == 8) {
            ((uint32_t *)(s->dst + (size_t)ty * s->pitch))[tx] =
                (uint32_t)p[3] << 24 | (uint32_t)p[0] << 16 | (uint32_t)p[1] << 8 | p[2];
        } else {
            uint16_t *o = (uint16_t *)(s->dst + (size_t)ty * s->pitch) + (size_t)tx * 4;

            o[0] = (uint16_t)(p[0] * 257u);
            o[1] = (uint16_t)(p[1] * 257u);
            o[2] = (uint16_t)(p[2] * 257u);
            o[3] = (uint16_t)(p[3] * 257u);
        }
    }
}

/* 16 bits to 8, rounded: (v * 255 + 32767) / 65535, exactly. */
static inline uint32_t narrow(uint32_t v)
{
    return (v * 255u + 32767u) / 65535u;
}

void picture_sink_row16(struct picture_sink *s, unsigned y, uint16_t *rgba)
{
    if (y >= s->sh) {
        return;
    }

    if (s->profile != NULL) {
        convert_row(s->profile, rgba, s->sw, 16, 0);
    }

    for (unsigned x = 0; x < s->sw; x++) {
        const uint16_t *p = rgba + (size_t)x * 4;
        unsigned tx, ty;

        land(s, x, y, &tx, &ty);

        if (s->depth == 8) {
            ((uint32_t *)(s->dst + (size_t)ty * s->pitch))[tx] =
                narrow(p[3]) << 24 | narrow(p[0]) << 16 | narrow(p[1]) << 8 | narrow(p[2]);
        } else {
            memcpy((uint16_t *)(s->dst + (size_t)ty * s->pitch) + (size_t)tx * 4, p, 8);
        }
    }
}

/* ------------------------------------------------------------------ */
/* PNG                                                                 */
/* ------------------------------------------------------------------ */

struct png_job {
    const uint8_t *bytes;
    size_t n, at;
    jmp_buf jump;
    char why[160];
};

static void png_read_fn(png_structp png, png_bytep out, png_size_t want)
{
    struct png_job *j = png_get_io_ptr(png);

    if (want > j->n - j->at) {
        png_error(png, "the file ends early");
    }

    memcpy(out, j->bytes + j->at, want);
    j->at += want;
}

static void png_failed(png_structp png, png_const_charp message)
{
    struct png_job *j = png_get_error_ptr(png);

    strncpy(j->why, message, sizeof j->why - 1);
    longjmp(j->jump, 1);
}

static void png_quiet(png_structp png, png_const_charp message)
{
    (void)png;
    (void)message;
}

static int decode_png(const uint8_t *bytes, size_t n, struct picture_facts *f,
                      struct picture_sink *sink, int upright, const char **why)
{
    static __thread char said[160];
    struct png_job j = { bytes, n, 0, { 0 }, "" };
    png_structp png = png_create_read_struct(PNG_LIBPNG_VER_STRING, &j, png_failed, png_quiet);
    png_infop info = png ? png_create_info_struct(png) : NULL;
    uint8_t *volatile row = NULL;
    uint8_t *volatile whole = NULL;
    skcms_ICCProfile *volatile profile = NULL;
    int volatile result = PICTURE_BROKEN;

    if (info == NULL) {
        png_destroy_read_struct(&png, NULL, NULL);
        *why = "no memory for libpng";
        return PICTURE_NO_MEMORY;
    }

    if (setjmp(j.jump)) {
        strncpy(said, j.why, sizeof said - 1);
        *why = said;
        goto done;
    }

    png_set_read_fn(png, &j, png_read_fn);
    png_set_user_limits(png, PICTURE_MAX_SIDE, PICTURE_MAX_SIDE);
    png_read_info(png, info);

    png_uint_32 w, h;
    int depth, colour, interlace;

    png_get_IHDR(png, info, &w, &h, &depth, &colour, &interlace, NULL, NULL);

    f->kind = PICTURE_PNG;
    f->stored_width = (unsigned)w;
    f->stored_height = (unsigned)h;
    f->depth = (unsigned)depth;
    f->alpha = (colour & PNG_COLOR_MASK_ALPHA) || png_get_valid(png, info, PNG_INFO_tRNS);
    f->channels = colour == PNG_COLOR_TYPE_GRAY ? 1 : colour == PNG_COLOR_TYPE_GRAY_ALPHA ? 2
                : colour == PNG_COLOR_TYPE_RGB_ALPHA ? 4 : 3;
    if (colour == PNG_COLOR_TYPE_PALETTE && f->alpha) {
        f->channels = 4;
    }

    /* The profile, and the eXIf chunk's orientation. */
    png_charp icc_name;
    int icc_compression;
    png_bytep icc = NULL;
    png_uint_32 icc_n = 0;

    if (png_get_valid(png, info, PNG_INFO_iCCP)) {
        png_get_iCCP(png, info, &icc_name, &icc_compression, &icc, &icc_n);
    }

    note_profile(f, icc, icc_n);

    png_bytep exif = NULL;
    png_uint_32 exif_n = 0;

    f->orientation = 1;
    if (png_get_eXIf_1(png, info, &exif_n, &exif) != 0 && exif != NULL) {
        const char *ignored;

        f->exif = gfx_exif_read_tiff(exif, exif_n, 0, &f->camera, &ignored);
        if (f->exif == GFX_EXIF_FOUND && f->camera.orientation >= 1 && f->camera.orientation <= 8) {
            f->orientation = f->camera.orientation;
        }
    }

    f->width = f->orientation >= 5 ? f->stored_height : f->stored_width;
    f->height = f->orientation >= 5 ? f->stored_width : f->stored_height;

    if (sink == NULL) {
        result = PICTURE_OK;
        goto done;
    }

    /* Everything to RGBA, at 16 bits when the file has them and the rows want them. */
    int wide = depth == 16 && sink->depth == 16;

    png_set_expand(png);
    if (depth == 16 && !wide) {
        png_set_scale_16(png);
    }
    if (wide) {
        png_set_swap(png);                      /* to this processor's order */
    }
    if (colour == PNG_COLOR_TYPE_GRAY || colour == PNG_COLOR_TYPE_GRAY_ALPHA) {
        png_set_gray_to_rgb(png);
    }
    if (!(colour & PNG_COLOR_MASK_ALPHA)) {
        png_set_add_alpha(png, wide ? 0xffff : 0xff, PNG_FILLER_AFTER);
    }

    int passes = png_set_interlace_handling(png);

    png_read_update_info(png, info);

    profile = sink_profile(sink, icc, icc_n);
    sink->profile = profile;
    sink->orient = upright ? f->orientation : 1;

    if (picture_sink_begin(sink, (unsigned)w, (unsigned)h) != PICTURE_OK) {
        *why = "no room for the picture";
        result = PICTURE_NO_MEMORY;
        goto done;
    }

    size_t stride = (size_t)w * (wide ? 8 : 4);

    if (passes > 1) {
        whole = malloc(stride * h);
        if (whole == NULL) {
            *why = "no memory for an interlaced picture";
            result = PICTURE_NO_MEMORY;
            goto done;
        }
        for (int p = 0; p < passes; p++) {
            for (png_uint_32 y = 0; y < h; y++) {
                png_read_row(png, whole + y * stride, NULL);
            }
        }
        for (png_uint_32 y = 0; y < h; y++) {
            if (wide) {
                picture_sink_row16(sink, y, (uint16_t *)(whole + y * stride));
            } else {
                picture_sink_row8(sink, y, whole + y * stride);
            }
        }
    } else {
        row = malloc(stride);
        if (row == NULL) {
            *why = "no memory for a row";
            result = PICTURE_NO_MEMORY;
            goto done;
        }
        for (png_uint_32 y = 0; y < h; y++) {
            png_read_row(png, row, NULL);
            if (wide) {
                picture_sink_row16(sink, y, (uint16_t *)row);
            } else {
                picture_sink_row8(sink, y, row);
            }
        }
    }

    result = PICTURE_OK;

done:
    if (sink != NULL && sink->profile == profile) {
        sink->profile = NULL;
    }
    free(profile);
    free(row);
    free(whole);
    png_destroy_read_struct(&png, &info, NULL);
    return result;
}

/* ------------------------------------------------------------------ */
/* JPEG                                                                */
/* ------------------------------------------------------------------ */

struct jpeg_job {
    struct jpeg_error_mgr mgr;
    jmp_buf jump;
    char why[JMSG_LENGTH_MAX];
};

static void jpeg_failed(j_common_ptr c)
{
    struct jpeg_job *j = (struct jpeg_job *)c->err;

    c->err->format_message(c, j->why);
    longjmp(j->jump, 1);
}

static void jpeg_quiet(j_common_ptr c, int level)
{
    (void)c;
    (void)level;
}

static int decode_jpeg(const uint8_t *bytes, size_t n, struct picture_facts *f,
                       struct picture_sink *sink, int upright, const char **why)
{
    static __thread char said[JMSG_LENGTH_MAX];
    struct jpeg_decompress_struct c;
    struct jpeg_job j;
    uint8_t *volatile row = NULL;
    JOCTET *volatile icc = NULL;
    skcms_ICCProfile *volatile profile = NULL;
    int volatile result = PICTURE_BROKEN;

    memset(&c, 0, sizeof c);
    c.err = jpeg_std_error(&j.mgr);
    j.mgr.error_exit = jpeg_failed;
    j.mgr.emit_message = jpeg_quiet;

    if (setjmp(j.jump)) {
        strncpy(said, j.why, sizeof said - 1);
        *why = said;
        goto done;
    }

    jpeg_create_decompress(&c);
    jpeg_mem_src(&c, bytes, (unsigned long)n);
    jpeg_save_markers(&c, JPEG_APP0 + 2, 0xffff);
    jpeg_read_header(&c, TRUE);

    f->kind = PICTURE_JPEG;
    f->stored_width = c.image_width;
    f->stored_height = c.image_height;
    f->depth = (unsigned)c.data_precision;
    f->channels = (unsigned)c.num_components == 1 ? 1 : 3;
    f->alpha = 0;

    unsigned icc_n = 0;
    JOCTET *icc_got = NULL;

    if (jpeg_read_icc_profile(&c, &icc_got, &icc_n)) {
        icc = icc_got;
    }
    note_profile(f, icc, icc_n);

    const char *ignored;

    f->exif = gfx_exif_read(bytes, n, &f->camera, &ignored);
    f->orientation = 1;
    if (f->exif == GFX_EXIF_FOUND && f->camera.orientation >= 1 && f->camera.orientation <= 8) {
        f->orientation = f->camera.orientation;
    }
    f->width = f->orientation >= 5 ? f->stored_height : f->stored_width;
    f->height = f->orientation >= 5 ? f->stored_width : f->stored_height;

    if (c.image_width > PICTURE_MAX_SIDE || c.image_height > PICTURE_MAX_SIDE) {
        *why = "a JPEG larger than this kit reads";
        result = PICTURE_TOO_LARGE;
        goto done;
    }

    if (sink == NULL) {
        result = PICTURE_OK;
        goto done;
    }

    int is_cmyk = c.jpeg_color_space == JCS_CMYK || c.jpeg_color_space == JCS_YCCK;

    c.out_color_space = is_cmyk ? JCS_CMYK : JCS_EXT_RGBA;
    c.dct_method = JDCT_ISLOW;
    jpeg_start_decompress(&c);

    if (!is_cmyk) {
        profile = sink_profile(sink, icc, icc_n);
        sink->profile = profile;
    }

    sink->orient = upright ? f->orientation : 1;
    if (picture_sink_begin(sink, c.output_width, c.output_height) != PICTURE_OK) {
        *why = "no room for the picture";
        result = PICTURE_NO_MEMORY;
        jpeg_abort_decompress(&c);
        goto done;
    }

    row = malloc((size_t)c.output_width * 4);
    if (row == NULL) {
        *why = "no memory for a row";
        result = PICTURE_NO_MEMORY;
        jpeg_abort_decompress(&c);
        goto done;
    }

    /*
     * CMYK as Photoshop writes it - inverted, with an Adobe marker - or as
     * the specification has it, to RGB by multiplying each ink by black:
     * no profile, the conversion every viewer that is not colour managed
     * makes. A CMYK document is P10's.
     */
    while (c.output_scanline < c.output_height) {
        unsigned y = c.output_scanline;
        JSAMPROW r = row;

        jpeg_read_scanlines(&c, &r, 1);

        if (is_cmyk) {
            for (unsigned x = 0; x < c.output_width; x++) {
                uint8_t *p = row + x * 4;
                unsigned C = p[0], M = p[1], Y = p[2], K = p[3];

                if (!c.saw_Adobe_marker) {
                    C = 255 - C; M = 255 - M; Y = 255 - Y; K = 255 - K;
                }
                p[0] = (uint8_t)((C * K + 127) / 255);
                p[1] = (uint8_t)((M * K + 127) / 255);
                p[2] = (uint8_t)((Y * K + 127) / 255);
                p[3] = 255;
            }
        }

        picture_sink_row8(sink, y, row);
    }

    jpeg_finish_decompress(&c);
    result = PICTURE_OK;

done:
    if (sink != NULL && sink->profile == profile) {
        sink->profile = NULL;
    }
    free(profile);
    free(row);
    free(icc);
    jpeg_destroy_decompress(&c);
    return result;
}

/* ------------------------------------------------------------------ */
/* WebP                                                                */
/* ------------------------------------------------------------------ */

/* A GIF's or an animated WebP's first frame, through the Graphics Kit, whose
 * `room` takes a pitch in bytes too. */
struct words_room {
    uint32_t *pixels;
    unsigned pitch;
};

static uint32_t *words_room(void *user, unsigned w, unsigned h, unsigned *pitch)
{
    struct words_room *r = user;

    if (w == 0 || h == 0 || w > PICTURE_MAX_SIDE || h > PICTURE_MAX_SIDE) {
        return NULL;
    }

    r->pixels = malloc((size_t)w * h * 4);
    r->pitch = w * 4;
    *pitch = r->pitch;
    return r->pixels;
}

/* Words 0xAARRGGBB, as the Graphics Kit decodes, through the sink. */
static int sink_words(struct picture_sink *sink, const uint32_t *px, unsigned w, unsigned h,
                      size_t pitch)
{
    uint8_t *row = malloc((size_t)w * 4);

    if (row == NULL) {
        return PICTURE_NO_MEMORY;
    }

    int r = picture_sink_begin(sink, w, h);

    if (r != PICTURE_OK) {
        free(row);
        return r;
    }

    for (unsigned y = 0; y < h; y++) {
        const uint32_t *s = (const uint32_t *)((const uint8_t *)px + (size_t)y * pitch);

        for (unsigned x = 0; x < w; x++) {
            row[x * 4] = (uint8_t)(s[x] >> 16);
            row[x * 4 + 1] = (uint8_t)(s[x] >> 8);
            row[x * 4 + 2] = (uint8_t)s[x];
            row[x * 4 + 3] = (uint8_t)(s[x] >> 24);
        }
        picture_sink_row8(sink, y, row);
    }

    free(row);
    return PICTURE_OK;
}

static int decode_webp(const uint8_t *bytes, size_t n, struct picture_facts *f,
                       struct picture_sink *sink, int upright, const char **why)
{
    WebPBitstreamFeatures feat;
    WebPData data = { bytes, n };
    WebPDemuxer *dmux;
    WebPChunkIterator chunk;
    const uint8_t *icc = NULL;
    size_t icc_n = 0;
    int result;

    if (WebPGetFeatures(bytes, n, &feat) != VP8_STATUS_OK) {
        *why = "a WebP that libwebp cannot read";
        return PICTURE_BROKEN;
    }

    f->kind = PICTURE_WEBP;
    f->depth = 8;
    f->alpha = feat.has_alpha;
    f->channels = feat.has_alpha ? 4 : 3;
    f->orientation = 1;

    dmux = WebPDemux(&data);
    if (dmux != NULL) {
        f->stored_width = WebPDemuxGetI(dmux, WEBP_FF_CANVAS_WIDTH);
        f->stored_height = WebPDemuxGetI(dmux, WEBP_FF_CANVAS_HEIGHT);

        if (WebPDemuxGetChunk(dmux, "ICCP", 1, &chunk)) {
            icc = chunk.chunk.bytes;
            icc_n = chunk.chunk.size;
            WebPDemuxReleaseChunkIterator(&chunk);
        }
        if (WebPDemuxGetChunk(dmux, "EXIF", 1, &chunk)) {
            const uint8_t *e = chunk.chunk.bytes;
            size_t en = chunk.chunk.size;
            const char *ignored;

            /* Some writers keep JPEG's "Exif\0\0" in front of the TIFF block. */
            if (en >= 6 && memcmp(e, "Exif\0\0", 6) == 0) {
                e += 6;
                en -= 6;
            }
            f->exif = gfx_exif_read_tiff(e, en, (size_t)(e - bytes), &f->camera, &ignored);
            if (f->exif == GFX_EXIF_FOUND && f->camera.orientation >= 1
                && f->camera.orientation <= 8) {
                f->orientation = f->camera.orientation;
            }
            WebPDemuxReleaseChunkIterator(&chunk);
        }
    } else {
        f->stored_width = (unsigned)feat.width;
        f->stored_height = (unsigned)feat.height;
    }

    note_profile(f, icc, icc_n);
    f->width = f->orientation >= 5 ? f->stored_height : f->stored_width;
    f->height = f->orientation >= 5 ? f->stored_width : f->stored_height;

    if (f->stored_width > PICTURE_MAX_SIDE || f->stored_height > PICTURE_MAX_SIDE) {
        WebPDemuxDelete(dmux);
        *why = "a WebP larger than this kit reads";
        return PICTURE_TOO_LARGE;
    }

    if (sink == NULL) {
        WebPDemuxDelete(dmux);
        return PICTURE_OK;
    }

    skcms_ICCProfile *profile = sink_profile(sink, icc, icc_n);

    sink->profile = profile;
    sink->orient = upright ? f->orientation : 1;

    if (feat.has_animation) {
        /* The first frame composed on its canvas: the Graphics Kit's. */
        struct words_room r = { NULL, 0 };
        unsigned w = 0, h = 0;

        result = gfx_webp_decode_into(bytes, n, words_room, &r, &w, &h, why);
        result = result == 0 && r.pixels ? sink_words(sink, r.pixels, w, h, r.pitch)
                                         : PICTURE_BROKEN;
        free(r.pixels);
    } else if (sink->orient == 1 && sink->depth == 8) {
        /* Nothing moves: libwebp decodes straight into the caller's rows,
         * as BGRA bytes, which is a little-endian word 0xAARRGGBB. */
        result = picture_sink_begin(sink, (unsigned)feat.width, (unsigned)feat.height);
        if (result == PICTURE_OK
            && WebPDecodeBGRAInto(bytes, n, sink->dst, sink->pitch * sink->uh,
                                  (int)sink->pitch) == NULL) {
            *why = "a WebP that libwebp could not decode";
            result = PICTURE_BROKEN;
        }
        if (result == PICTURE_OK && profile != NULL) {
            for (unsigned y = 0; y < sink->uh; y++) {
                convert_row(profile, sink->dst + (size_t)y * sink->pitch, sink->uw, 8, 1);
            }
        }
    } else {
        int w, h;
        uint8_t *rgba = WebPDecodeRGBA(bytes, n, &w, &h);

        if (rgba == NULL) {
            *why = "a WebP that libwebp could not decode";
            result = PICTURE_BROKEN;
        } else {
            result = picture_sink_begin(sink, (unsigned)w, (unsigned)h);
            for (int y = 0; result == PICTURE_OK && y < h; y++) {
                picture_sink_row8(sink, (unsigned)y, rgba + (size_t)y * (size_t)w * 4);
            }
            WebPFree(rgba);
        }
    }

    sink->profile = NULL;
    free(profile);
    WebPDemuxDelete(dmux);
    return result;
}

/* ------------------------------------------------------------------ */
/* AVIF                                                                */
/* ------------------------------------------------------------------ */

/* An AVIF's `irot` and `imir` as the one EXIF number they come to (worked
 * out in `docs/photoedit.md`'s P2 notes: rotation first, then mirror). */
static unsigned avif_orientation(const avifImage *im)
{
    static const unsigned table[4][3] = {
        /* no mirror, top-bottom (axis 0), left-right (axis 1) */
        { 1, 4, 2 },        /* no turn */
        { 8, 5, 7 },        /* a quarter anti-clockwise */
        { 3, 2, 4 },        /* a half */
        { 6, 7, 5 },        /* three quarters anti-clockwise: one clockwise */
    };
    unsigned turn = (im->transformFlags & AVIF_TRANSFORM_IROT) ? (im->irot.angle & 3u) : 0;
    unsigned mirror = (im->transformFlags & AVIF_TRANSFORM_IMIR) ? 1u + (im->imir.axis & 1u) : 0;

    return table[turn][mirror];
}

static int decode_avif(const uint8_t *bytes, size_t n, struct picture_facts *f,
                       struct picture_sink *sink, int upright, const char **why)
{
    avifDecoder *d = avifDecoderCreate();
    int result = PICTURE_BROKEN;

    if (d == NULL) {
        *why = "no memory for libavif";
        return PICTURE_NO_MEMORY;
    }

    static __thread char said[96];
    avifResult ar;

    d->imageDimensionLimit = PICTURE_MAX_SIDE;
    d->maxThreads = 1;

    ar = avifDecoderSetIOMemory(d, bytes, n);
    if (ar == AVIF_RESULT_OK) {
        ar = avifDecoderParse(d);
    }
    if (ar != AVIF_RESULT_OK) {
        snprintf(said, sizeof said, "libavif: %s", avifResultToString(ar));
        *why = said;
        avifDecoderDestroy(d);
        return PICTURE_BROKEN;
    }

    avifImage *im = d->image;

    f->kind = PICTURE_AVIF;
    f->stored_width = im->width;
    f->stored_height = im->height;
    f->depth = im->depth;
    f->alpha = d->alphaPresent;
    f->channels = (im->yuvFormat == AVIF_PIXEL_FORMAT_YUV400 ? 1 : 3) + (d->alphaPresent ? 1 : 0);
    f->orientation = avif_orientation(im);
    note_profile(f, im->icc.size ? im->icc.data : NULL, im->icc.size);
    if (im->exif.size > 0) {
        const char *ignored;
        const uint8_t *e = im->exif.data;
        size_t en = im->exif.size;

        /* ISO/IEC 23008-12's Exif item: four bytes of offset to the TIFF block. */
        if (en > 4) {
            size_t skip = 4 + be32(e);
            if (skip < en) {
                f->exif = gfx_exif_read_tiff(e + skip, en - skip, 0, &f->camera, &ignored);
            }
        }
    }
    f->width = f->orientation >= 5 ? f->stored_height : f->stored_width;
    f->height = f->orientation >= 5 ? f->stored_width : f->stored_height;

    if (sink == NULL) {
        avifDecoderDestroy(d);
        return PICTURE_OK;
    }

    if (avifDecoderNextImage(d) != AVIF_RESULT_OK) {
        *why = "an AVIF whose picture libavif could not decode";
        avifDecoderDestroy(d);
        return PICTURE_BROKEN;
    }

    im = d->image;

    avifRGBImage rgb;
    int wide = im->depth > 8 && sink->depth == 16;

    avifRGBImageSetDefaults(&rgb, im);
    rgb.format = AVIF_RGB_FORMAT_RGBA;
    rgb.depth = wide ? 16 : 8;

    if (avifRGBImageAllocatePixels(&rgb) != AVIF_RESULT_OK) {
        *why = "no memory for the AVIF's picture";
        avifDecoderDestroy(d);
        return PICTURE_NO_MEMORY;
    }

    if (avifImageYUVToRGB(im, &rgb) != AVIF_RESULT_OK) {
        *why = "an AVIF whose colours libavif could not convert";
        result = PICTURE_BROKEN;
    } else {
        skcms_ICCProfile *profile = sink_profile(sink, im->icc.size ? im->icc.data : NULL,
                                                 im->icc.size);

        sink->profile = profile;
        sink->orient = upright ? f->orientation : 1;
        result = picture_sink_begin(sink, rgb.width, rgb.height);

        for (unsigned y = 0; result == PICTURE_OK && y < rgb.height; y++) {
            uint8_t *r = rgb.pixels + (size_t)y * rgb.rowBytes;

            if (wide) {
                picture_sink_row16(sink, y, (uint16_t *)r);
            } else {
                picture_sink_row8(sink, y, r);
            }
        }

        sink->profile = NULL;
        free(profile);
    }

    avifRGBImageFreePixels(&rgb);
    avifDecoderDestroy(d);
    return result;
}

/* ------------------------------------------------------------------ */
/* TIFF                                                                */
/* ------------------------------------------------------------------ */

struct tiff_mem {
    const uint8_t *bytes;
    toff_t n, at;
};

static tmsize_t tiff_read(thandle_t h, void *buf, tmsize_t size)
{
    struct tiff_mem *m = h;
    toff_t left = m->at < m->n ? m->n - m->at : 0;
    toff_t want = (toff_t)size < left ? (toff_t)size : left;

    memcpy(buf, m->bytes + m->at, (size_t)want);
    m->at += want;
    return (tmsize_t)want;
}

static tmsize_t tiff_write(thandle_t h, void *buf, tmsize_t size)
{
    (void)h;
    (void)buf;
    (void)size;
    return 0;
}

static toff_t tiff_seek(thandle_t h, toff_t off, int whence)
{
    struct tiff_mem *m = h;
    toff_t to = whence == SEEK_SET ? off : whence == SEEK_CUR ? m->at + off : m->n + off;

    m->at = to;
    return to;
}

static int tiff_close(thandle_t h) { (void)h; return 0; }
static toff_t tiff_size(thandle_t h) { return ((struct tiff_mem *)h)->n; }

static int tiff_map(thandle_t h, void **base, toff_t *size)
{
    struct tiff_mem *m = h;

    *base = (void *)m->bytes;
    *size = m->n;
    return 1;
}

static void tiff_unmap(thandle_t h, void *base, toff_t size)
{
    (void)h;
    (void)base;
    (void)size;
}

/* libtiff's warnings and errors go nowhere; a failure is its result. */
static int tiff_quiet(TIFF *tif, void *user, const char *module, const char *fmt, va_list ap)
{
    (void)tif;
    (void)user;
    (void)module;
    (void)fmt;
    (void)ap;
    return 1;
}

static int decode_tiff(const uint8_t *bytes, size_t n, struct picture_facts *f,
                       struct picture_sink *sink, int upright, const char **why)
{
    struct tiff_mem m = { bytes, n, 0 };
    TIFFOpenOptions *opts = TIFFOpenOptionsAlloc();
    TIFF *tif;
    int result = PICTURE_BROKEN;

    if (opts == NULL) {
        *why = "no memory for libtiff";
        return PICTURE_NO_MEMORY;
    }

    TIFFOpenOptionsSetErrorHandlerExtR(opts, tiff_quiet, NULL);
    TIFFOpenOptionsSetWarningHandlerExtR(opts, tiff_quiet, NULL);
    TIFFOpenOptionsSetMaxSingleMemAlloc(opts, (tmsize_t)256 << 20);
    tif = TIFFClientOpenExt("picture", "rm", &m, tiff_read, tiff_write, tiff_seek, tiff_close,
                            tiff_size, tiff_map, tiff_unmap, opts);
    TIFFOpenOptionsFree(opts);

    if (tif == NULL) {
        *why = "a TIFF that libtiff cannot open";
        return PICTURE_BROKEN;
    }

    uint32_t w = 0, h = 0, icc_n = 0;
    uint16_t bits = 8, samples = 1, photometric = PHOTOMETRIC_RGB, planar = PLANARCONFIG_CONTIG;
    uint16_t orientation = ORIENTATION_TOPLEFT, extras_n = 0, sampleformat = SAMPLEFORMAT_UINT;
    uint16_t *extras = NULL;
    void *icc = NULL;

    TIFFGetField(tif, TIFFTAG_IMAGEWIDTH, &w);
    TIFFGetField(tif, TIFFTAG_IMAGELENGTH, &h);
    TIFFGetFieldDefaulted(tif, TIFFTAG_BITSPERSAMPLE, &bits);
    TIFFGetFieldDefaulted(tif, TIFFTAG_SAMPLESPERPIXEL, &samples);
    TIFFGetFieldDefaulted(tif, TIFFTAG_PLANARCONFIG, &planar);
    TIFFGetFieldDefaulted(tif, TIFFTAG_ORIENTATION, &orientation);
    TIFFGetFieldDefaulted(tif, TIFFTAG_EXTRASAMPLES, &extras_n, &extras);
    TIFFGetFieldDefaulted(tif, TIFFTAG_SAMPLEFORMAT, &sampleformat);
    if (!TIFFGetField(tif, TIFFTAG_PHOTOMETRIC, &photometric)) {
        photometric = samples >= 3 ? PHOTOMETRIC_RGB : PHOTOMETRIC_MINISBLACK;
    }
    if (!TIFFGetField(tif, TIFFTAG_ICCPROFILE, &icc_n, &icc)) {
        icc = NULL;
        icc_n = 0;
    }

    f->kind = PICTURE_TIFF;
    f->stored_width = w;
    f->stored_height = h;
    f->depth = bits;
    f->channels = samples > 4 ? 4 : samples;
    f->alpha = extras_n > 0;
    f->orientation = orientation >= 1 && orientation <= 8 ? orientation : 1;
    f->width = f->orientation >= 5 ? h : w;
    f->height = f->orientation >= 5 ? w : h;
    note_profile(f, icc, icc_n);

    if (w == 0 || h == 0 || w > PICTURE_MAX_SIDE || h > PICTURE_MAX_SIDE) {
        *why = w == 0 || h == 0 ? "a TIFF with no pixels" : "a TIFF larger than this kit reads";
        TIFFClose(tif);
        return w == 0 || h == 0 ? PICTURE_BROKEN : PICTURE_TOO_LARGE;
    }

    if (sink == NULL) {
        TIFFClose(tif);
        return PICTURE_OK;
    }

    skcms_ICCProfile *profile = photometric == PHOTOMETRIC_RGB ? sink_profile(sink, icc, icc_n)
                                                               : NULL;

    sink->profile = profile;
    sink->orient = upright ? f->orientation : 1;

    /*
     * **Strips of grey or RGB, 8 or 16 bits, in one plane**: read a row at
     * a time, at their own depth - what a scanner, a camera's export and
     * every photo editor write. Anything else - tiles, palettes, YCbCr,
     * separate planes, 1-bit faxes - through libtiff's RGBA reader, which
     * knows every form and gives eight bits: the stored rows, asked for in
     * the file's own orientation so libtiff moves nothing and the sink
     * turns them like any other picture.
     */
    int simple = !TIFFIsTiled(tif) && planar == PLANARCONFIG_CONTIG
                 && sampleformat == SAMPLEFORMAT_UINT && (bits == 8 || bits == 16)
                 && ((photometric == PHOTOMETRIC_RGB && samples >= 3 && samples <= 4)
                     || (photometric == PHOTOMETRIC_MINISBLACK && samples >= 1 && samples <= 2));

    if (simple) {
        tmsize_t line = TIFFScanlineSize(tif);
        uint8_t *in = line > 0 ? malloc((size_t)line) : NULL;
        uint8_t *out = malloc((size_t)w * 8);
        int wide = bits == 16;
        int has_alpha = samples == 4 || samples == 2;
        int premultiplied = has_alpha && extras_n > 0 && extras[0] == EXTRASAMPLE_ASSOCALPHA;

        result = in && out ? picture_sink_begin(sink, w, h) : PICTURE_NO_MEMORY;

        for (uint32_t y = 0; result == PICTURE_OK && y < h; y++) {
            if (TIFFReadScanline(tif, in, y, 0) < 0) {
                *why = "a TIFF whose rows libtiff could not read";
                result = PICTURE_BROKEN;
                break;
            }

            for (uint32_t x = 0; x < w; x++) {
                uint32_t v[4];

                for (unsigned c = 0; c < 4; c++) {
                    unsigned s = samples >= 3 ? (c < 3 ? c : 3) : (c < 3 ? 0 : 1);

                    if (c == 3 && !has_alpha) {
                        v[c] = wide ? 65535 : 255;
                    } else if (wide) {
                        v[c] = ((uint16_t *)in)[(size_t)x * samples + s];
                    } else {
                        v[c] = in[(size_t)x * samples + s];
                    }
                }

                if (premultiplied && v[3] != 0) {
                    uint32_t top = wide ? 65535 : 255;

                    for (unsigned c = 0; c < 3; c++) {
                        uint32_t u = (v[c] * top + v[3] / 2) / v[3];
                        v[c] = u > top ? top : u;
                    }
                }

                if (wide) {
                    uint16_t *o = (uint16_t *)out + (size_t)x * 4;
                    o[0] = (uint16_t)v[0]; o[1] = (uint16_t)v[1];
                    o[2] = (uint16_t)v[2]; o[3] = (uint16_t)v[3];
                } else {
                    uint8_t *o = out + (size_t)x * 4;
                    o[0] = (uint8_t)v[0]; o[1] = (uint8_t)v[1];
                    o[2] = (uint8_t)v[2]; o[3] = (uint8_t)v[3];
                }
            }

            if (wide) {
                picture_sink_row16(sink, y, (uint16_t *)out);
            } else {
                picture_sink_row8(sink, y, out);
            }
        }

        free(in);
        free(out);
    } else {
        uint32_t *raster = malloc((size_t)w * h * 4);
        uint8_t *row = malloc((size_t)w * 4);

        if (raster == NULL || row == NULL) {
            *why = "no memory for the TIFF's picture";
            result = PICTURE_NO_MEMORY;
        } else if (!TIFFReadRGBAImageOriented(tif, w, h, raster, f->orientation, 0)) {
            *why = "a TIFF that libtiff could not decode";
            result = PICTURE_BROKEN;
        } else {
            result = picture_sink_begin(sink, w, h);
            for (uint32_t y = 0; result == PICTURE_OK && y < h; y++) {
                for (uint32_t x = 0; x < w; x++) {
                    uint32_t p = raster[(size_t)y * w + x];
                    unsigned a = TIFFGetA(p);
                    uint8_t *o = row + x * 4;

                    /* libtiff's RGBA is premultiplied when the file's was. */
                    o[0] = (uint8_t)TIFFGetR(p);
                    o[1] = (uint8_t)TIFFGetG(p);
                    o[2] = (uint8_t)TIFFGetB(p);
                    o[3] = (uint8_t)a;
                    if (a != 0 && a != 255 && extras_n > 0 && extras[0] == EXTRASAMPLE_ASSOCALPHA) {
                        for (unsigned c = 0; c < 3; c++) {
                            unsigned u = (o[c] * 255u + a / 2) / a;
                            o[c] = (uint8_t)(u > 255 ? 255 : u);
                        }
                    }
                }
                picture_sink_row8(sink, y, row);
            }
        }

        free(raster);
        free(row);
    }

    sink->profile = NULL;
    free(profile);
    TIFFClose(tif);
    return result;
}

/* ------------------------------------------------------------------ */
/* GIF                                                                 */
/* ------------------------------------------------------------------ */

static int decode_gif(const uint8_t *bytes, size_t n, struct picture_facts *f,
                      struct picture_sink *sink, const char **why)
{
    struct words_room r = { NULL, 0 };
    unsigned w = 0, h = 0;

    f->kind = PICTURE_GIF;
    f->depth = 8;
    f->channels = 4;
    f->alpha = 1;
    f->orientation = 1;

    /* The logical screen's size, from the header, without decoding. */
    if (n >= 10) {
        f->stored_width = f->width = (unsigned)bytes[6] | (unsigned)bytes[7] << 8;
        f->stored_height = f->height = (unsigned)bytes[8] | (unsigned)bytes[9] << 8;
    }

    if (sink == NULL) {
        return PICTURE_OK;
    }

    int got = gfx_gif_decode_into(bytes, n, words_room, &r, &w, &h, why);

    if (got != 0 || r.pixels == NULL) {
        free(r.pixels);
        if (*why == NULL) {
            *why = "a GIF that could not be decoded";
        }
        return PICTURE_BROKEN;
    }

    f->stored_width = f->width = w;
    f->stored_height = f->height = h;
    sink->orient = 1;
    got = sink_words(sink, r.pixels, w, h, r.pitch);
    free(r.pixels);
    return got;
}

/* ------------------------------------------------------------------ */
/* The door                                                            */
/* ------------------------------------------------------------------ */

static int dispatch(const uint8_t *bytes, size_t n, struct picture_facts *f,
                    struct picture_sink *sink, int upright, const char **why)
{
    int kind = picture_kind_of(bytes, n);

    switch (kind) {
    case PICTURE_PNG:  return decode_png(bytes, n, f, sink, upright, why);
    case PICTURE_JPEG: return decode_jpeg(bytes, n, f, sink, upright, why);
    case PICTURE_WEBP: return decode_webp(bytes, n, f, sink, upright, why);
    case PICTURE_AVIF: return decode_avif(bytes, n, f, sink, upright, why);
    case PICTURE_TIFF: return decode_tiff(bytes, n, f, sink, upright, why);
    case PICTURE_GIF:  return decode_gif(bytes, n, f, sink, why);
    case PICTURE_BMP:  return picture_bmp(bytes, n, f, sink, why);
    default:
        *why = "not a picture this kit reads";
        return PICTURE_NOT_MINE;
    }
}

int picture_probe(const uint8_t *bytes, size_t n, struct picture_facts *out, const char **why)
{
    const char *said = NULL;

    memset(out, 0, sizeof *out);
    return dispatch(bytes, n, out, NULL, 1, why ? why : &said);
}

int picture_decode(const uint8_t *bytes, size_t n, const struct picture_decode_options *how,
                   picture_room room, void *user, struct picture_facts *facts,
                   const char **why)
{
    struct picture_facts mine;
    struct picture_sink sink;
    const char *said = NULL;
    unsigned depth = how && how->depth == 16 ? 16 : 8;

    if (facts == NULL) {
        facts = &mine;
    }
    if (why == NULL) {
        why = &said;
    }

    memset(facts, 0, sizeof *facts);
    memset(&sink, 0, sizeof sink);
    sink.room = room;
    sink.user = user;
    sink.depth = depth;
    sink.orient = 1;
    sink.keep_profile = how && how->keep_profile;

    int r = dispatch(bytes, n, facts, &sink, !(how && how->ignore_orientation), why);

    if (r == PICTURE_OK && sink.dst == NULL) {
        *why = "a picture with no pixels";
        return PICTURE_BROKEN;
    }

    if (r == PICTURE_OK) {
        facts->width = sink.uw;
        facts->height = sink.uh;
        facts->orientation = how && how->ignore_orientation ? 1 : facts->orientation;
    }

    return r;
}

uint64_t picture_digest(const void *rows, unsigned w, unsigned h, unsigned depth, size_t pitch)
{
    uint64_t d = 0xcbf29ce484222325ull;
    size_t row = (size_t)w * (depth == 16 ? 8u : 4u);

    for (unsigned y = 0; y < h; y++) {
        const uint8_t *p = (const uint8_t *)rows + (size_t)y * pitch;

        for (size_t i = 0; i < row; i++) {
            d ^= p[i];
            d *= 0x100000001b3ull;
        }
    }

    return d;
}

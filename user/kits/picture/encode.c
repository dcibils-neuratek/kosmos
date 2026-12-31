/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Picture Kit's writers** (`picture.h`, `docs/photoedit.md` P2): PNG
 * by libpng, at 8 or 16 bits; JPEG by libjpeg-turbo; WebP by libwebp, lossy
 * or lossless. Each takes the caller's rows - words 0xAARRGGBB, or four
 * `uint16_t` RGBA - a row at a time where its library can, and hands the
 * file to `struct picture_io` a piece at a time, so the picture is held
 * once and the file never whole.
 *
 * What a written file says about itself: that it is sRGB (PNG's `sRGB`
 * chunk; a JPEG and a WebP with no profile are sRGB by every reader's
 * reckoning), and nothing else. The camera's facts and location are P5's,
 * with the Export sheet that asks whether to keep them.
 */

#include <setjmp.h>
#include <stdlib.h>
#include <string.h>

#include <png.h>
#include <jpeglib.h>
#include <jerror.h>
#include <webp/encode.h>

#include "picture.h"

/* A row as RGBA bytes, from either kind of rows. */
static void row_rgba8(const void *rows, size_t pitch, unsigned depth, unsigned w, unsigned y,
                      uint8_t *out)
{
    const uint8_t *r = (const uint8_t *)rows + (size_t)y * pitch;

    for (unsigned x = 0; x < w; x++) {
        if (depth == 16) {
            const uint16_t *p = (const uint16_t *)r + (size_t)x * 4;

            for (unsigned c = 0; c < 4; c++) {
                out[x * 4 + c] = (uint8_t)((p[c] * 255u + 32767u) / 65535u);
            }
        } else {
            uint32_t p = ((const uint32_t *)r)[x];

            out[x * 4] = (uint8_t)(p >> 16);
            out[x * 4 + 1] = (uint8_t)(p >> 8);
            out[x * 4 + 2] = (uint8_t)p;
            out[x * 4 + 3] = (uint8_t)(p >> 24);
        }
    }
}

/* ------------------------------------------------------------------ */
/* PNG                                                                 */
/* ------------------------------------------------------------------ */

struct png_out {
    const struct picture_io *io;
    int failed;
    jmp_buf jump;
    char why[160];
};

static void png_out_write(png_structp png, png_bytep bytes, png_size_t n)
{
    struct png_out *o = png_get_io_ptr(png);

    if (!o->failed && o->io->write(o->io->user, bytes, n) != 0) {
        o->failed = 1;
        png_error(png, "couldn't write the file");
    }
}

static void png_out_flush(png_structp png) { (void)png; }

static void png_out_failed(png_structp png, png_const_charp message)
{
    struct png_out *o = png_get_error_ptr(png);

    strncpy(o->why, message, sizeof o->why - 1);
    longjmp(o->jump, 1);
}

static void png_out_quiet(png_structp png, png_const_charp message)
{
    (void)png;
    (void)message;
}

static int encode_png(const void *rows, unsigned w, unsigned h, unsigned depth, size_t pitch,
                      const struct picture_encode_options *how, const struct picture_io *io,
                      const char **why)
{
    static __thread char said[160];
    struct png_out o = { io, 0, { 0 }, "" };
    png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, &o, png_out_failed,
                                              png_out_quiet);
    png_infop info = png ? png_create_info_struct(png) : NULL;
    uint8_t *volatile row = NULL;
    int volatile result = PICTURE_BROKEN;
    int wide = depth == 16 && how->depth == 16;
    int alpha = how->alpha;

    if (info == NULL) {
        png_destroy_write_struct(&png, NULL);
        *why = "no memory for libpng";
        return PICTURE_NO_MEMORY;
    }

    if (setjmp(o.jump)) {
        strncpy(said, o.why, sizeof said - 1);
        *why = said;
        result = o.failed ? PICTURE_NO_MEMORY : PICTURE_BROKEN;
        goto done;
    }

    png_set_write_fn(png, &o, png_out_write, png_out_flush);
    png_set_IHDR(png, info, w, h, wide ? 16 : 8, alpha ? PNG_COLOR_TYPE_RGB_ALPHA : PNG_COLOR_TYPE_RGB,
                 PNG_INTERLACE_NONE, PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    png_set_sRGB_gAMA_and_cHRM(png, info, PNG_sRGB_INTENT_PERCEPTUAL);
    if (how->exif) {
        png_set_eXIf_1(png, info, (png_uint_32)how->exif_n, (png_bytep)how->exif);
    }
    png_write_info(png, info);
    if (wide) {
        png_set_swap(png);                      /* from this processor's order */
    }

    size_t channels = alpha ? 4 : 3;

    row = malloc((size_t)w * (wide ? 8 : 4));
    if (row == NULL) {
        *why = "no memory for a row";
        result = PICTURE_NO_MEMORY;
        goto done;
    }

    for (unsigned y = 0; y < h; y++) {
        const uint8_t *r = (const uint8_t *)rows + (size_t)y * pitch;

        if (wide) {
            uint16_t *o16 = (uint16_t *)row;

            for (unsigned x = 0; x < w; x++) {
                const uint16_t *p = (const uint16_t *)r + (size_t)x * 4;

                for (size_t c = 0; c < channels; c++) {
                    o16[x * channels + c] = p[c];
                }
            }
        } else {
            row_rgba8(rows, pitch, depth, w, y, row);
            if (!alpha) {
                for (unsigned x = 0; x < w; x++) {
                    memmove(row + x * 3, row + x * 4, 3);
                }
            }
        }

        png_write_row(png, row);
    }

    png_write_end(png, info);
    result = PICTURE_OK;

done:
    free(row);
    png_destroy_write_struct(&png, &info);
    return result;
}

/* ------------------------------------------------------------------ */
/* JPEG                                                                */
/* ------------------------------------------------------------------ */

#define JPEG_PIECE 65536

struct jpeg_out {
    struct jpeg_destination_mgr dest;
    struct jpeg_error_mgr mgr;
    const struct picture_io *io;
    int failed;
    jmp_buf jump;
    char why[JMSG_LENGTH_MAX];
    JOCTET piece[JPEG_PIECE];
};

static void jpeg_out_init(j_compress_ptr c)
{
    struct jpeg_out *o = (struct jpeg_out *)c->dest;

    o->dest.next_output_byte = o->piece;
    o->dest.free_in_buffer = JPEG_PIECE;
}

static boolean jpeg_out_empty(j_compress_ptr c)
{
    struct jpeg_out *o = (struct jpeg_out *)c->dest;

    if (o->io->write(o->io->user, o->piece, JPEG_PIECE) != 0) {
        o->failed = 1;
        ERREXIT(c, JERR_FILE_WRITE);
    }

    o->dest.next_output_byte = o->piece;
    o->dest.free_in_buffer = JPEG_PIECE;
    return TRUE;
}

static void jpeg_out_term(j_compress_ptr c)
{
    struct jpeg_out *o = (struct jpeg_out *)c->dest;
    size_t n = JPEG_PIECE - o->dest.free_in_buffer;

    if (n > 0 && o->io->write(o->io->user, o->piece, n) != 0) {
        o->failed = 1;
        ERREXIT(c, JERR_FILE_WRITE);
    }
}

static void jpeg_out_failed(j_common_ptr c)
{
    /* The error manager is inside `struct jpeg_out`, after `dest`. */
    struct jpeg_out *o = (struct jpeg_out *)((uint8_t *)c->err - offsetof(struct jpeg_out, mgr));

    c->err->format_message(c, o->why);
    longjmp(o->jump, 1);
}

static void jpeg_out_quiet(j_common_ptr c, int level)
{
    (void)c;
    (void)level;
}

static int encode_jpeg(const void *rows, unsigned w, unsigned h, unsigned depth, size_t pitch,
                       const struct picture_encode_options *how, const struct picture_io *io,
                       const char **why)
{
    static __thread char said[JMSG_LENGTH_MAX];
    struct jpeg_compress_struct c;
    struct jpeg_out *o = calloc(1, sizeof *o);
    uint8_t *volatile row = NULL;
    int volatile result = PICTURE_BROKEN;

    if (o == NULL) {
        *why = "no memory for the JPEG's writer";
        return PICTURE_NO_MEMORY;
    }

    memset(&c, 0, sizeof c);
    o->io = io;
    c.err = jpeg_std_error(&o->mgr);
    o->mgr.error_exit = jpeg_out_failed;
    o->mgr.emit_message = jpeg_out_quiet;

    if (setjmp(o->jump)) {
        strncpy(said, o->why, sizeof said - 1);
        *why = said;
        result = o->failed ? PICTURE_NO_MEMORY : PICTURE_BROKEN;
        goto done;
    }

    jpeg_create_compress(&c);
    o->dest.init_destination = jpeg_out_init;
    o->dest.empty_output_buffer = jpeg_out_empty;
    o->dest.term_destination = jpeg_out_term;
    c.dest = &o->dest;

    c.image_width = w;
    c.image_height = h;
    /* A word 0xAARRGGBB is B, G, R, A in memory: libjpeg-turbo takes that
     * as it lies, and the fourth byte is ignored. */
    c.input_components = 4;
    c.in_color_space = depth == 8 ? JCS_EXT_BGRA : JCS_EXT_RGBA;
    jpeg_set_defaults(&c);
    jpeg_set_quality(&c, how->quality > 0 && how->quality <= 100 ? how->quality : 90, TRUE);
    c.optimize_coding = TRUE;
    c.dct_method = JDCT_ISLOW;
    jpeg_start_compress(&c, TRUE);

    if (how->exif && how->exif_n <= 65533 - 6) {
        static const uint8_t head[6] = { 'E', 'x', 'i', 'f', 0, 0 };

        jpeg_write_m_header(&c, JPEG_APP0 + 1, (unsigned)(how->exif_n + sizeof head));
        for (size_t i = 0; i < sizeof head; i++) jpeg_write_m_byte(&c, head[i]);
        for (size_t i = 0; i < how->exif_n; i++) jpeg_write_m_byte(&c, how->exif[i]);
    }

    if (depth == 16) {
        row = malloc((size_t)w * 4);
        if (row == NULL) {
            *why = "no memory for a row";
            result = PICTURE_NO_MEMORY;
            jpeg_abort_compress(&c);
            goto done;
        }
    }

    while (c.next_scanline < h) {
        JSAMPROW r;

        if (depth == 16) {
            row_rgba8(rows, pitch, 16, w, c.next_scanline, row);
            r = row;
        } else {
            r = (JSAMPROW)((const uint8_t *)rows + (size_t)c.next_scanline * pitch);
        }
        jpeg_write_scanlines(&c, &r, 1);
    }

    jpeg_finish_compress(&c);
    result = PICTURE_OK;

done:
    free(row);
    jpeg_destroy_compress(&c);
    free(o);
    return result;
}

/* ------------------------------------------------------------------ */
/* WebP                                                                */
/* ------------------------------------------------------------------ */

struct webp_out {
    const struct picture_io *io;
    int failed;
    uint8_t *held;                  /* the file, when `holding`: it is given EXIF after */
    size_t n, room;
    int holding;
};

static int webp_hold(struct webp_out *o, const uint8_t *data, size_t n)
{
    if (n > o->room - o->n) {
        size_t room = o->room + n + o->room / 2 + 65536;
        uint8_t *more = realloc(o->held, room);

        if (more == NULL) return -1;
        o->held = more;
        o->room = room;
    }

    memcpy(o->held + o->n, data, n);
    o->n += n;
    return 0;
}

static void le(uint8_t *b, size_t v, int bytes)
{
    for (int i = 0; i < bytes; i++) b[i] = (uint8_t)(v >> 8 * i);
}

/*
 * The WebP `b` written out with an EXIF chunk after its picture, which needs
 * the extended header: libwebp has written one, or it is made here.
 */
static int webp_with_exif(const uint8_t *b, size_t n, unsigned w, unsigned h, int alpha,
                          const uint8_t *exif, size_t exif_n, const struct picture_io *io)
{
    uint8_t head[30] = "RIFF....WEBPVP8X", chunk[8] = "EXIF";
    size_t from = 12;

    if (memcmp(b + 12, "VP8X", 4) == 0) {
        memcpy(head + 12, b + 12, 18);
        from = 30;
    } else {
        le(head + 16, 10, 4);
        head[20] = alpha ? 0x10 : 0;
        le(head + 24, w - 1, 3);
        le(head + 27, h - 1, 3);
    }

    head[20] |= 0x08;
    le(head + 4, sizeof head - 8 + (n - from) + sizeof chunk + exif_n + (exif_n & 1), 4);
    le(chunk + 4, exif_n, 4);

    return io->write(io->user, head, sizeof head) == 0
        && io->write(io->user, b + from, n - from) == 0
        && io->write(io->user, chunk, sizeof chunk) == 0
        && io->write(io->user, exif, exif_n) == 0
        && ((exif_n & 1) == 0 || io->write(io->user, "", 1) == 0) ? 0 : -1;
}

static int webp_out_write(const uint8_t *data, size_t n, const WebPPicture *picture)
{
    struct webp_out *o = picture->custom_ptr;

    if (o->failed || (o->holding ? webp_hold(o, data, n) : o->io->write(o->io->user, data, n)) != 0) {
        o->failed = 1;
        return 0;
    }

    return 1;
}

static int encode_webp(const void *rows, unsigned w, unsigned h, unsigned depth, size_t pitch,
                       const struct picture_encode_options *how, const struct picture_io *io,
                       const char **why)
{
    WebPConfig config;
    WebPPicture pic;
    struct webp_out o = { .io = io, .holding = how->exif && how->exif_n };
    uint8_t *flat = NULL;
    int ok;

    if (w > WEBP_MAX_DIMENSION || h > WEBP_MAX_DIMENSION) {
        *why = "WebP pictures can be up to 16383 pixels a side";
        return PICTURE_REFUSED;
    }

    if (!WebPConfigInit(&config) || !WebPPictureInit(&pic)) {
        *why = "this is the wrong version of libwebp";
        return PICTURE_BROKEN;
    }

    config.lossless = how->lossless ? 1 : 0;
    config.quality = how->lossless ? 75.0f
                   : (float)(how->quality > 0 && how->quality <= 100 ? how->quality : 90);
    config.method = 4;
    config.exact = how->alpha ? 0 : 1;

    pic.width = (int)w;
    pic.height = (int)h;
    pic.use_argb = 1;
    pic.writer = webp_out_write;
    pic.custom_ptr = &o;

    if (depth == 8) {
        ok = how->alpha ? WebPPictureImportBGRA(&pic, rows, (int)pitch)
                        : WebPPictureImportBGRX(&pic, rows, (int)pitch);
    } else {
        flat = malloc((size_t)w * h * 4);
        if (flat == NULL) {
            *why = "no memory to narrow the picture";
            return PICTURE_NO_MEMORY;
        }
        for (unsigned y = 0; y < h; y++) {
            row_rgba8(rows, pitch, 16, w, y, flat + (size_t)y * w * 4);
        }
        ok = how->alpha ? WebPPictureImportRGBA(&pic, flat, (int)w * 4)
                        : WebPPictureImportRGBX(&pic, flat, (int)w * 4);
    }

    if (!ok) {
        free(flat);
        WebPPictureFree(&pic);
        *why = "no memory for the WebP's picture";
        return PICTURE_NO_MEMORY;
    }

    ok = WebPEncode(&config, &pic);
    free(flat);
    WebPPictureFree(&pic);

    if (ok && o.holding && (o.n < 30 || webp_with_exif(o.held, o.n, w, h, how->alpha, how->exif, how->exif_n, io) != 0)) {
        o.failed = 1;
        ok = 0;
    }

    free(o.held);

    if (!ok) {
        *why = o.failed ? "couldn't write the file" : "libwebp couldn't encode "
                                                            "it";
        return o.failed ? PICTURE_NO_MEMORY : PICTURE_BROKEN;
    }

    return PICTURE_OK;
}

int picture_encode(const void *rows, unsigned w, unsigned h, unsigned depth, size_t pitch,
                   const struct picture_encode_options *how, const struct picture_io *io,
                   const char **why)
{
    const char *said = NULL;

    if (why == NULL) {
        why = &said;
    }

    if (rows == NULL || how == NULL || io == NULL || io->write == NULL
        || w == 0 || h == 0 || w > PICTURE_MAX_SIDE || h > PICTURE_MAX_SIDE
        || (depth != 8 && depth != 16)) {
        *why = "nothing to write";
        return PICTURE_REFUSED;
    }

    switch (how->kind) {
    case PICTURE_PNG:  return encode_png(rows, w, h, depth, pitch, how, io, why);
    case PICTURE_JPEG: return encode_jpeg(rows, w, h, depth, pitch, how, io, why);
    case PICTURE_WEBP: return encode_webp(rows, w, h, depth, pitch, how, io, why);
    default:
        *why = "this kit writes PNG, JPEG and WebP";
        return PICTURE_REFUSED;
    }
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/*
 * A PNG turned or flipped with nothing lost (`picture.h`, `picture_turn`).
 * Its samples are moved as the file stores them, so 16 bits, a palette and a
 * colour profile stay as they are, and its other chunks are written back.
 */

#include <setjmp.h>
#include <stdlib.h>
#include <string.h>

#include <png.h>

#include "picture.h"

struct turn_job {
    const uint8_t *bytes;
    size_t n, at;
    const struct picture_io *io;
    jmp_buf jump;
    char why[96];
};

static void turn_read(png_structp png, png_bytep out, png_size_t want)
{
    struct turn_job *j = png_get_io_ptr(png);

    if (want > j->n - j->at) {
        png_error(png, "the file ends early");
    }

    memcpy(out, j->bytes + j->at, want);
    j->at += want;
}

static void turn_write(png_structp png, png_bytep bytes, png_size_t n)
{
    struct turn_job *j = png_get_io_ptr(png);

    if (j->io->write(j->io->user, bytes, n) != 0) {
        png_error(png, "the file could not be written");
    }
}

static void turn_flush(png_structp png) { (void)png; }

static void turn_failed(png_structp png, png_const_charp message)
{
    struct turn_job *j = png_get_error_ptr(png);

    strncpy(j->why, message, sizeof j->why - 1);
    longjmp(j->jump, 1);
}

static void turn_quiet(png_structp png, png_const_charp message)
{
    (void)png;
    (void)message;
}

/*
 * Row `y` of the turned picture into `out`. Its first pixel is at `x0`, `y0`
 * of the stored one, and each next pixel is `step` bytes further.
 */
static void turned_row(uint8_t *out, const uint8_t *rows, size_t stride, unsigned w, unsigned h,
                       unsigned px, unsigned orientation, unsigned y)
{
    unsigned across = orientation >= 5 ? h : w;
    ptrdiff_t step;
    size_t x0, y0;

    if (orientation < 5) {
        int back = orientation == 2 || orientation == 3;

        x0 = back ? w - 1 : 0;
        y0 = orientation >= 3 ? h - 1 - y : y;
        step = back ? -(ptrdiff_t)px : (ptrdiff_t)px;
    } else {
        int up = orientation == 6 || orientation == 7;

        x0 = orientation >= 7 ? w - 1 - y : y;
        y0 = up ? h - 1 : 0;
        step = up ? -(ptrdiff_t)stride : (ptrdiff_t)stride;
    }

    const uint8_t *from = rows + y0 * stride + x0 * px;

    if (step == (ptrdiff_t)px) {
        memcpy(out, from, (size_t)across * px);
        return;
    }

    for (unsigned x = 0; x < across; x++, out += px) {
        memcpy(out, from + (ptrdiff_t)x * step, px);
    }
}

/* The chunks that go with the picture's sides and its way up, made to agree
 * with the turned one. */
static void turn_facts(png_structp png, png_infop info, unsigned orientation)
{
    png_uint_32 x, y, n = 0;
    png_bytep exif = NULL;
    int unit;

    if (orientation >= 5 && png_get_pHYs(png, info, &x, &y, &unit)) {
        png_set_pHYs(png, info, y, x, unit);
    }

    if (png_get_eXIf_1(png, info, &n, &exif) && exif != NULL) {
        struct gfx_exif e;
        const char *ignored;

        if (gfx_exif_read_tiff(exif, n, 0, &e, &ignored) == GFX_EXIF_FOUND && e.orientation_at) {
            exif[e.orientation_at] = e.big_endian ? 0 : 1;
            exif[e.orientation_at + 1] = e.big_endian ? 1 : 0;
        }
    }
}

int picture_turn(const uint8_t *bytes, size_t n, unsigned orientation,
                 const struct picture_io *io, const char **why)
{
    static __thread char said[96];
    struct turn_job j = { .bytes = bytes, .n = n, .io = io };
    png_structp in = NULL, out = NULL;
    png_infop info = NULL;
    uint8_t *volatile rows = NULL;
    uint8_t *volatile row = NULL;
    png_bytep *volatile index = NULL;
    int volatile result = PICTURE_BROKEN;

    if (picture_kind_of(bytes, n) != PICTURE_PNG || orientation < 1 || orientation > 8) {
        *why = "only a PNG can be turned here";
        return PICTURE_REFUSED;
    }

    in = png_create_read_struct(PNG_LIBPNG_VER_STRING, &j, turn_failed, turn_quiet);
    out = png_create_write_struct(PNG_LIBPNG_VER_STRING, &j, turn_failed, turn_quiet);
    info = in ? png_create_info_struct(in) : NULL;

    if (info == NULL || out == NULL) {
        *why = "no memory for libpng";
        result = PICTURE_NO_MEMORY;
        goto done;
    }

    if (setjmp(j.jump)) {
        memcpy(said, j.why, sizeof said);
        *why = said;
        goto done;
    }

    png_set_read_fn(in, &j, turn_read);
    png_set_user_limits(in, PICTURE_MAX_SIDE, PICTURE_MAX_SIDE);
    png_set_user_limits(out, PICTURE_MAX_SIDE, PICTURE_MAX_SIDE);
    png_set_keep_unknown_chunks(in, PNG_HANDLE_CHUNK_ALWAYS, NULL, 0);
    png_set_keep_unknown_chunks(out, PNG_HANDLE_CHUNK_ALWAYS, NULL, 0);
    png_read_info(in, info);

    png_unknown_chunkp extra;
    int extras = png_get_unknown_chunks(in, info, &extra);

    for (int i = 0; i < extras; i++) {
        if (memcmp(extra[i].name, "acTL", 4) == 0) {
            *why = "it is an animated PNG";
            result = PICTURE_REFUSED;
            goto done;
        }
    }

    png_uint_32 w, h;
    int depth, colour;

    png_get_IHDR(in, info, &w, &h, &depth, &colour, NULL, NULL, NULL);

    /* A byte a sample at the least; libpng packs them again as it writes. */
    unsigned px = png_get_channels(in, info) * (depth == 16 ? 2u : 1u);
    size_t stride = (size_t)w * px;

    png_set_packing(in);
    png_set_interlace_handling(in);
    png_start_read_image(in);

    rows = malloc(stride * h);
    row = malloc((size_t)(orientation >= 5 ? h : w) * px);
    index = malloc(h * sizeof *index);

    if (rows == NULL || row == NULL || index == NULL) {
        *why = "no memory for the picture";
        result = PICTURE_NO_MEMORY;
        goto done;
    }

    for (png_uint_32 y = 0; y < h; y++) {
        index[y] = rows + y * stride;
    }

    png_read_image(in, index);
    png_read_end(in, info);

    png_uint_32 across = orientation >= 5 ? h : w, down = orientation >= 5 ? w : h;

    png_set_IHDR(in, info, across, down, depth, colour, PNG_INTERLACE_NONE,
                 PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    turn_facts(in, info, orientation);

    png_set_write_fn(out, &j, turn_write, turn_flush);
    png_write_info(out, info);
    png_set_packing(out);

    for (png_uint_32 y = 0; y < down; y++) {
        turned_row(row, rows, stride, w, h, px, orientation, y);
        png_write_row(out, row);
    }

    png_write_end(out, info);
    result = PICTURE_OK;

done:
    free(index);
    free(row);
    free(rows);
    png_destroy_write_struct(&out, NULL);
    png_destroy_read_struct(&in, &info, NULL);
    return result;
}

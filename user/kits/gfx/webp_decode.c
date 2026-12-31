/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * WebP into 0xAARRGGBB pixels, by libwebp, with no Lua in it
 * (`picture_decode.h`; `webp.c` is the Lua door, `gfx.webp`).
 *
 *--------------------------------------------------------------------------
 * Why libwebp, and why this one.
 *
 * WebP is VP8's intra frames, an arithmetic coder, a lossless format of its
 * own with four transforms and a colour cache, and alpha in either - which
 * is the JPEG argument in `picture_decode.c` again, and more so. And the
 * tree already holds the decoder: libwebp 1.6.0, W5a's, fetched and held to
 * its tag's commit (`docs/w5.md`), which WebKit and Skia decode with. A
 * second WebP decoder beside it would be the copy `CLAUDE.md` calls a
 * defect, so this is the same release's decoder, and the system's image
 * and JetSki's read a WebP with the same source.
 *
 * **It is the same source built a second way.** W5a's `libwebp.a` is built
 * by its own CMake against the POSIX layer, with threads, for images that
 * link that layer; the system's image may not (the Makefile checks
 * `init.elf` has no `pthread_create`). The decoder needs nothing of POSIX
 * but `malloc`, `calloc`, `free`, `memcpy`, `memmove`, `memset` and `qsort`,
 * which the image's own libc has, and its threads only when
 * `WEBP_USE_THREAD` is defined - so its decoding files are compiled into
 * the gfx kit with the userland's own flags and without that, unmodified
 * (`docs/pictures.md`, *For the main session*). Its vector code is on as
 * W5a's is: NEON on AArch64, SSE2 on x86-64, and SSE4.1 and AVX2 where the
 * processor says it has them, chosen at run time by its own `cpuid`.
 *
 *--------------------------------------------------------------------------
 * What comes out.
 *
 * A still WebP - lossy, lossless, with alpha or without - whole. An
 * animated one's first frame, composed on its canvas as the file says,
 * by libwebp's own `WebPAnimDecoder`, so a first frame smaller than the
 * canvas is placed where it belongs rather than drawn at the corner.
 * Alpha is straight, as every gfx surface's is: libwebp's `MODE_BGRA` and
 * `MODE_ARGB` are its unpremultiplied modes.
 *
 * **Nothing fails once `room` has answered**, which `picture_decode.h`
 * promises. A WebP can be found broken halfway down - a truncated file
 * decodes its top and then stops - so libwebp decodes into memory of its
 * own first and only a whole picture is copied into the caller's. The copy
 * is a `memcpy` a row where the machine's byte order lets libwebp write the
 * words directly, which is every machine this system runs on.
 *
 *--------------------------------------------------------------------------
 * **One WebP at a time in a process**, and why.
 *
 * libwebp fills its tables of vector routines the first time each is
 * wanted, and guards that with a `pthread_mutex_t` only when it is built
 * with threads. Without them the guard is a flag written after the
 * routines are - which on AArch64, whose stores another core may see in
 * another order, lets a second thread read the flag set and a routine's
 * pointer not yet. So every decode here takes one lock, the process's
 * `kosmos_lock` (a futex; free when nobody else is decoding a WebP). The
 * lock covers only libwebp's work: the copy into the caller's memory, and
 * `room` itself, happen after it is let go.
 *
 * What it costs: two threads decoding WebPs at once take turns. Nothing
 * here does that today - Flight's terrain is PNG and JPEG, and a window
 * decodes on its one Lua thread - and a PNG or a JPEG never waits for it.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "picture_decode.h"

#include "webp/decode.h"
#include "webp/demux.h"

/*
 * The lock, in the system as the process's futex lock and on the host -
 * where `tools/test_picture_formats.c` decodes with eight threads at once -
 * as a pthread mutex.
 */
#if defined(KOSMOS_USER)
#include "kosmos.h"

static kosmos_lock_t webp_lock = KOSMOS_LOCK_INIT;

static void lock_webp(void)   { kosmos_lock(&webp_lock); }
static void unlock_webp(void) { kosmos_unlock(&webp_lock); }
#else
#include <pthread.h>

static pthread_mutex_t webp_lock = PTHREAD_MUTEX_INITIALIZER;

static void lock_webp(void)   { (void)pthread_mutex_lock(&webp_lock); }
static void unlock_webp(void) { (void)pthread_mutex_unlock(&webp_lock); }
#endif

/*
 * The mode whose bytes in memory are a 0xAARRGGBB word: B, G, R, A on a
 * little-endian machine and A, R, G, B on a big-endian one. Asked of the
 * compiler rather than assumed, as `picture_decode.c`'s copy is written a
 * component at a time for the same reason.
 */
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
#define WORD_MODE MODE_ARGB
#else
#define WORD_MODE MODE_BGRA
#endif

/* libwebp's status, as the sentence a person is shown. */
static const char *status_why(VP8StatusCode status)
{
    switch (status) {
    case VP8_STATUS_OUT_OF_MEMORY:       return "no memory to decode it";
    case VP8_STATUS_INVALID_PARAM:       return "malformed";
    case VP8_STATUS_BITSTREAM_ERROR:     return "malformed";
    case VP8_STATUS_UNSUPPORTED_FEATURE: return "it uses a part of WebP that "
                                                "Kosmos can't decode";
    case VP8_STATUS_SUSPENDED:           return "the file stops before the picture does";
    case VP8_STATUS_NOT_ENOUGH_DATA:     return "the file stops before the picture does";
    case VP8_STATUS_USER_ABORT:          return "stopped";
    case VP8_STATUS_OK:                  break;
    }

    return "malformed";
}

/*
 * Rows of libwebp's, `w * 4` bytes apart in `mode`, into the caller's
 * rows at their pitch. `mode` is WORD_MODE for a still and MODE_BGRA or
 * MODE_RGBA from the animation decoder, which has no ARGB - so on a
 * big-endian machine the animated path composes the words a component at
 * a time, and everywhere else every path is a row's `memcpy`.
 */
static void rows_into(uint32_t *pixels, unsigned pitch, const uint8_t *src,
                      unsigned w, unsigned h, WEBP_CSP_MODE mode)
{
    unsigned y, x;

    for (y = 0; y < h; y++) {
        const uint8_t *row = src + (size_t)y * w * 4;
        uint32_t *dst = (uint32_t *)((unsigned char *)pixels
                                     + (size_t)y * pitch);

        if (mode == WORD_MODE) {
            memcpy(dst, row, (size_t)w * 4);
            continue;
        }

        for (x = 0; x < w; x++) {
            const uint8_t *p = row + (size_t)x * 4;

            dst[x] = ((uint32_t)p[3] << 24) | ((uint32_t)p[0] << 16)
                   | ((uint32_t)p[1] << 8)  | (uint32_t)p[2];
        }
    }
}

/*
 * An animated WebP's first frame, on its canvas. The decoder composes each
 * frame where the file places it, with its blending and its disposal, on a
 * transparent canvas - libwebp's own choice, and the one a viewer wants,
 * since the file's background colour is "a hint" in the format's words.
 */
static int first_frame_into(const uint8_t *data, size_t length,
                            gfx_picture_room room, void *user,
                            unsigned *w_out, unsigned *h_out,
                            const char **why_out)
{
    WebPAnimDecoderOptions options;
    WebPAnimDecoder *decoder;
    WebPAnimInfo info;
    WebPData whole;
    uint8_t *canvas = NULL;
    int timestamp = 0;
    uint32_t *pixels;
    unsigned pitch = 0;
    WEBP_CSP_MODE mode = (WORD_MODE == MODE_BGRA) ? MODE_BGRA : MODE_RGBA;

    if (!WebPAnimDecoderOptionsInit(&options)) {
        *why_out = "this is the wrong version of the WebP decoder";
        return GFX_PICTURE_BAD;
    }

    options.color_mode = mode;
    options.use_threads = 0;

    whole.bytes = data;
    whole.size = length;

    lock_webp();
    decoder = WebPAnimDecoderNew(&whole, &options);

    if (decoder == NULL) {
        unlock_webp();
        *why_out = "malformed";
        return GFX_PICTURE_BAD;
    }

    if (!WebPAnimDecoderGetInfo(decoder, &info)
        || info.canvas_width == 0 || info.canvas_height == 0
        || info.canvas_width > GFX_PICTURE_MAX
        || info.canvas_height > GFX_PICTURE_MAX) {
        unlock_webp();
        WebPAnimDecoderDelete(decoder);
        *why_out = "the picture is larger than Kosmos can decode";
        return GFX_PICTURE_BAD;
    }

    if (!WebPAnimDecoderGetNext(decoder, &canvas, &timestamp)
        || canvas == NULL) {
        unlock_webp();
        WebPAnimDecoderDelete(decoder);
        *why_out = "couldn't decode its first frame";
        return GFX_PICTURE_BAD;
    }

    /* The canvas is the decoder's own memory now, and stays until it is
     * deleted; nothing below touches libwebp's tables. */
    unlock_webp();

    pixels = room(user, info.canvas_width, info.canvas_height, &pitch);

    if (pixels == NULL) {
        WebPAnimDecoderDelete(decoder);
        *why_out = "no room for the picture";
        return GFX_PICTURE_BAD;
    }

    rows_into(pixels, pitch, canvas, info.canvas_width, info.canvas_height,
              mode);
    WebPAnimDecoderDelete(decoder);

    *w_out = info.canvas_width;
    *h_out = info.canvas_height;
    return GFX_PICTURE_OK;
}

int gfx_webp_decode_into(const uint8_t *data, size_t length,
                         gfx_picture_room room, void *user,
                         unsigned *w_out, unsigned *h_out, const char **why_out)
{
    WebPDecoderConfig config;
    VP8StatusCode status;
    uint32_t *pixels;
    unsigned pitch = 0, w, h;

    /* RIFF, a length, WEBP: the container's own twelve bytes. */
    if (data == NULL || length < 12 || memcmp(data, "RIFF", 4) != 0
        || memcmp(data + 8, "WEBP", 4) != 0) {
        *why_out = "not a WebP";
        return GFX_PICTURE_NOT_MINE;
    }

    if (!WebPInitDecoderConfig(&config)) {
        *why_out = "this is the wrong version of the WebP decoder";
        return GFX_PICTURE_BAD;
    }

    /* The header alone: the size is refused before anything is allocated. */
    status = WebPGetFeatures(data, length, &config.input);

    if (status != VP8_STATUS_OK) {
        *why_out = status_why(status);
        return GFX_PICTURE_BAD;
    }

    if (config.input.width <= 0 || config.input.height <= 0
        || (unsigned)config.input.width > GFX_PICTURE_MAX
        || (unsigned)config.input.height > GFX_PICTURE_MAX) {
        *why_out = "the picture is larger than Kosmos can decode";
        return GFX_PICTURE_BAD;
    }

    if (config.input.has_animation) {
        return first_frame_into(data, length, room, user, w_out, h_out,
                                why_out);
    }

    /* Into libwebp's own memory first, so a picture found broken halfway
     * down never reaches the caller's (above). */
    config.output.colorspace = WORD_MODE;
    config.options.use_threads = 0;

    lock_webp();
    status = WebPDecode(data, length, &config);
    unlock_webp();

    if (status != VP8_STATUS_OK) {
        WebPFreeDecBuffer(&config.output);
        *why_out = status_why(status);
        return GFX_PICTURE_BAD;
    }

    w = (unsigned)config.output.width;
    h = (unsigned)config.output.height;

    /* The buffer libwebp made is `w * 4` a row; `rows_into` relies on it. */
    if (config.output.u.RGBA.stride != (int)(w * 4)) {
        WebPFreeDecBuffer(&config.output);
        *why_out = "malformed";
        return GFX_PICTURE_BAD;
    }

    pixels = room(user, w, h, &pitch);

    if (pixels == NULL) {
        WebPFreeDecBuffer(&config.output);
        *why_out = "no room for the picture";
        return GFX_PICTURE_BAD;
    }

    rows_into(pixels, pitch, config.output.u.RGBA.rgba, w, h, WORD_MODE);
    WebPFreeDecBuffer(&config.output);

    *w_out = w;
    *h_out = h;
    return GFX_PICTURE_OK;
}

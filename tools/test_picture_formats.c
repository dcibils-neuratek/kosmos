/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * gfx's GIF and WebP decoders (`user/kits/gfx/picture_decode.c`,
 * `webp_decode.c`; `docs/pictures.md`), called as plain C - the way a
 * thread with no Lua state calls them.
 *
 * **One file, two programs**, because the pictures and their references
 * need libwebp's encoder and W5a's whole libwebp, and the decoder under
 * test is the same release's decoding files compiled the system's way -
 * and the two cannot be linked into one program, since they define the
 * same names.
 *
 *   - Built with PICTURE_FORMATS_MAKER, against W5a's host `libwebp.a`,
 *     `libwebpmux.a` and macOS's ImageIO, it makes the pictures into a
 *     directory, and beside each what it must decode to:
 *       `.known` - the pixels the file was made from, where the format
 *                  keeps them exactly (every GIF, lossless WebP);
 *       `.lib`   - W5a's libwebp, built by its own CMake with threads,
 *                  decoding the same file (every WebP);
 *       `.mac`   - macOS's own decoder, a second opinion written by
 *                  somebody else entirely.
 *     The GIFs are written by an encoder of this file's own, which shares
 *     nothing with stb's decoder.
 *   - Built without it, against `picture_decode.c`, `webp_decode.c`, stb
 *     with `STBI_ONLY_GIF` and libwebp's decoding files with no
 *     `WEBP_USE_THREAD`, it decodes every picture and holds it:
 *       - to `.known` and `.lib` to the word, and to `.mac` to the word
 *         for a GIF and within a step or two for a lossy WebP, whose
 *         conversion from YUV differs between decoders;
 *       - into rows with a pitch wider than the picture, the padding left
 *         as it was;
 *       - each refusal with its code and its words, and no memory asked;
 *       - by `gfx_picture_kind` and `gfx_picture_decode_into`, each file's
 *         format told by its first bytes;
 *       - and eight threads decoding everything at once, twenty rounds,
 *         every answer the same as one thread's.
 *
 * Control: KOSMOS_PICTURE_FORMATS_BREAK=1 turns one word of every
 * reference over before it is compared, and the run must fail on each.
 *
 *   cc -DPICTURE_FORMATS_MAKER ... -o maker; ./maker DIR
 *   cc ... -o test; ./test DIR
 *
 * The commands, exactly, are in `docs/pictures.md`.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef PICTURE_FORMATS_MAKER
/* The pattern every picture is made of: deterministic, every channel
 * moving, and alpha in all of its ranges when asked for. */
static uint32_t pattern(unsigned x, unsigned y, unsigned seed, int alpha)
{
    uint32_t h = (x * 73856093u) ^ (y * 19349663u) ^ (seed * 83492791u);
    uint32_t r = (x * 7 + seed * 31) & 0xff;
    uint32_t g = (y * 5 + (h >> 8)) & 0xff;
    uint32_t b = ((x ^ y) * 3 + seed) & 0xff;
    uint32_t a = alpha ? ((x * 11 + y * 13) % 5 == 0 ? 0 : (h >> 16) & 0xff)
                       : 0xff;

    return (a << 24) | (r << 16) | (g << 8) | b;
}

/* Words on disk: width, height, then the pixels, each little-endian. */
static void put32(FILE *f, uint32_t v)
{
    unsigned char b[4] = { (unsigned char)v, (unsigned char)(v >> 8),
                           (unsigned char)(v >> 16), (unsigned char)(v >> 24) };

    fwrite(b, 1, 4, f);
}
#endif

static uint32_t get32(const unsigned char *b)
{
    return (uint32_t)b[0] | (uint32_t)b[1] << 8 | (uint32_t)b[2] << 16
         | (uint32_t)b[3] << 24;
}

#ifdef PICTURE_FORMATS_MAKER
/*======================================================================
 * The maker.
 *====================================================================*/

#include <ApplicationServices/ApplicationServices.h>
#include <ImageIO/ImageIO.h>

#include "webp/decode.h"
#include "webp/encode.h"
#include "webp/mux.h"

static const char *dir;

static void write_file(const char *name, const void *bytes, size_t n)
{
    char path[1024];
    FILE *f;

    snprintf(path, sizeof path, "%s/%s", dir, name);
    f = fopen(path, "wb");
    if (f == NULL || fwrite(bytes, 1, n, f) != n) {
        fprintf(stderr, "maker: cannot write %s\n", path);
        exit(1);
    }
    fclose(f);
}

static void write_words(const char *name, const char *suffix,
                        const uint32_t *px, unsigned w, unsigned h)
{
    char path[1024];
    FILE *f;
    size_t i;

    snprintf(path, sizeof path, "%s/%s%s", dir, name, suffix);
    f = fopen(path, "wb");
    if (f == NULL) {
        fprintf(stderr, "maker: cannot write %s\n", path);
        exit(1);
    }
    put32(f, w);
    put32(f, h);
    for (i = 0; i < (size_t)w * h; i++) {
        put32(f, px[i]);
    }
    fclose(f);
}

/*
 * macOS's decode, as straight-alpha words. ImageIO draws premultiplied,
 * so a pixel neither opaque nor clear is written with alpha 1 and its
 * colour unknown, which the test reads as "do not compare"; opaque and
 * clear pixels come out exactly.
 */
static void write_mac(const char *name, const void *bytes, size_t n)
{
    CFDataRef data = CFDataCreate(NULL, bytes, (CFIndex)n);
    CGImageSourceRef src = CGImageSourceCreateWithData(data, NULL);
    CGImageRef image;
    CGColorSpaceRef space;
    CGContextRef cx;
    unsigned w, h, i;
    unsigned char *rgba;
    uint32_t *px;

    if (src == NULL || (image = CGImageSourceCreateImageAtIndex(src, 0, NULL)) == NULL) {
        fprintf(stderr, "maker: macOS will not read %s\n", name);
        exit(1);
    }

    w = (unsigned)CGImageGetWidth(image);
    h = (unsigned)CGImageGetHeight(image);
    rgba = calloc((size_t)w * h, 4);
    px = malloc((size_t)w * h * 4);
    space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    cx = CGBitmapContextCreate(rgba, w, h, 8, w * 4, space,
                               kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextSetBlendMode(cx, kCGBlendModeCopy);
    CGContextDrawImage(cx, CGRectMake(0, 0, w, h), image);

    for (i = 0; i < w * h; i++) {
        const unsigned char *p = rgba + (size_t)i * 4;

        if (p[3] == 255) {
            px[i] = 0xff000000u | (uint32_t)p[0] << 16 | (uint32_t)p[1] << 8 | p[2];
        } else if (p[3] == 0) {
            px[i] = 0;
        } else {
            px[i] = 0x01000000u;
        }
    }

    write_words(name, ".mac", px, w, h);
    CGContextRelease(cx);
    CGColorSpaceRelease(space);
    CGImageRelease(image);
    CFRelease(src);
    CFRelease(data);
    free(rgba);
    free(px);
}

/*--------------------------------------------------------------------
 * A GIF encoder, this file's own: LZW with only the nine-bit codes - a
 * clear code before the table would need ten - which every decoder must
 * read, and which shares no line with the decoder under test.
 *------------------------------------------------------------------*/

struct buf {
    unsigned char *b;
    size_t n, cap;
};

static void put(struct buf *o, const void *p, size_t n)
{
    if (o->n + n > o->cap) {
        o->cap = (o->n + n) * 2 + 256;
        o->b = realloc(o->b, o->cap);
    }
    memcpy(o->b + o->n, p, n);
    o->n += n;
}

static void put8(struct buf *o, unsigned v)
{
    unsigned char c = (unsigned char)v;

    put(o, &c, 1);
}

static void put16(struct buf *o, unsigned v)
{
    put8(o, v & 0xff);
    put8(o, v >> 8);
}

struct bits {
    unsigned char block[255];
    unsigned n;
    uint32_t acc;
    unsigned have;
    struct buf *o;
};

static void flush_block(struct bits *s)
{
    if (s->n) {
        put8(s->o, s->n);
        put(s->o, s->block, s->n);
        s->n = 0;
    }
}

static void put_code(struct bits *s, unsigned code)
{
    s->acc |= (uint32_t)code << s->have;
    s->have += 9;
    while (s->have >= 8) {
        s->block[s->n++] = (unsigned char)s->acc;
        s->acc >>= 8;
        s->have -= 8;
        if (s->n == 255) {
            flush_block(s);
        }
    }
}

static void lzw(struct buf *o, const unsigned char *idx, size_t count)
{
    struct bits s = { .o = o };
    size_t i;
    unsigned run = 0;

    put8(o, 8);              /* the minimum code size */
    put_code(&s, 256);       /* clear */
    for (i = 0; i < count; i++) {
        if (run == 250) {    /* before the table reaches 512 entries */
            put_code(&s, 256);
            run = 0;
        }
        put_code(&s, idx[i]);
        run++;
    }
    put_code(&s, 257);       /* end of information */
    if (s.have) {
        s.block[s.n++] = (unsigned char)s.acc;
    }
    flush_block(&s);
    put8(o, 0);              /* the block terminator */
}

struct frame {
    unsigned x, y, w, h;
    const uint32_t *palette; /* local, or NULL for the global one */
    unsigned colours;
    int transparent;         /* an index, or -1 */
    int interlaced;
    unsigned seed;
};

static void palette_out(struct buf *o, const uint32_t *pal, unsigned colours)
{
    unsigned i, size = 2;

    while (size < colours) {
        size *= 2;
    }
    for (i = 0; i < size; i++) {
        uint32_t c = i < colours ? pal[i] : 0;

        put8(o, (c >> 16) & 0xff);
        put8(o, (c >> 8) & 0xff);
        put8(o, c & 0xff);
    }
}

static unsigned size_bits(unsigned colours)
{
    unsigned bits = 0, size = 2;

    while (size < colours) {
        size *= 2;
        bits++;
    }
    return bits;
}

/* A frame's index at (x, y) within it. */
static unsigned frame_index(const struct frame *f, unsigned x, unsigned y,
                            unsigned colours)
{
    return (x * 3 + y * 7 + f->seed * 11 + (x * y) % 13) % colours;
}

/*
 * The GIF, and the pixels its first frame must give on the canvas: a
 * pixel the frame does not cover, or covers with its transparent index,
 * is 0x00000000.
 */
static void make_gif(const char *name, unsigned cw, unsigned ch,
                     const uint32_t *global, unsigned gcolours,
                     const struct frame *frames, unsigned nframes)
{
    struct buf o = { 0 };
    uint32_t *known = calloc((size_t)cw * ch, 4);
    unsigned i, x, y, pass;
    char file[256];

    put(&o, "GIF89a", 6);
    put16(&o, cw);
    put16(&o, ch);
    put8(&o, global ? (0x80 | 0x70 | size_bits(gcolours)) : 0x70);
    put8(&o, 0);             /* background index */
    put8(&o, 0);             /* aspect */
    if (global) {
        palette_out(&o, global, gcolours);
    }
    if (nframes > 1) {       /* NETSCAPE2.0: loop forever */
        put8(&o, 0x21); put8(&o, 0xff); put8(&o, 11);
        put(&o, "NETSCAPE2.0", 11);
        put8(&o, 3); put8(&o, 1); put16(&o, 0); put8(&o, 0);
    }

    for (i = 0; i < nframes; i++) {
        const struct frame *f = &frames[i];
        const uint32_t *pal = f->palette ? f->palette : global;
        unsigned colours = f->palette ? f->colours : gcolours;
        unsigned char *idx = malloc((size_t)f->w * f->h);
        size_t at = 0;
        static const unsigned start[4] = { 0, 4, 2, 1 }, step[4] = { 8, 8, 4, 2 };

        /* Graphic control: delay 10, disposal "leave", transparency. */
        put8(&o, 0x21); put8(&o, 0xf9); put8(&o, 4);
        put8(&o, (1u << 2) | (f->transparent >= 0 ? 1u : 0u));
        put16(&o, 10);
        put8(&o, f->transparent >= 0 ? (unsigned)f->transparent : 0);
        put8(&o, 0);

        put8(&o, 0x2c);
        put16(&o, f->x); put16(&o, f->y); put16(&o, f->w); put16(&o, f->h);
        put8(&o, (f->palette ? (0x80 | size_bits(f->colours)) : 0)
                 | (f->interlaced ? 0x40 : 0));
        if (f->palette) {
            palette_out(&o, f->palette, f->colours);
        }

        /* The rows in the order the file stores them. */
        for (pass = 0; pass < (f->interlaced ? 4u : 1u); pass++) {
            unsigned y0 = f->interlaced ? start[pass] : 0;
            unsigned dy = f->interlaced ? step[pass] : 1;

            for (y = y0; y < f->h; y += dy) {
                for (x = 0; x < f->w; x++) {
                    idx[at++] = (unsigned char)frame_index(f, x, y, colours);
                }
            }
        }
        lzw(&o, idx, at);
        free(idx);

        if (i == 0) {
            for (y = 0; y < f->h; y++) {
                for (x = 0; x < f->w; x++) {
                    unsigned k = frame_index(f, x, y, colours);

                    if ((int)k != f->transparent) {
                        known[(size_t)(f->y + y) * cw + f->x + x] =
                            0xff000000u | (pal[k] & 0xffffff);
                    }
                }
            }
        }
    }
    put8(&o, 0x3b);

    snprintf(file, sizeof file, "%s.gif", name);
    write_file(file, o.b, o.n);
    write_words(name, ".known", known, cw, ch);
    write_mac(name, o.b, o.n);
    free(known);
    free(o.b);
}

static uint32_t *pixels_of(unsigned w, unsigned h, unsigned seed, int alpha)
{
    uint32_t *px = malloc((size_t)w * h * 4);
    unsigned x, y;

    for (y = 0; y < h; y++) {
        for (x = 0; x < w; x++) {
            px[(size_t)y * w + x] = pattern(x, y, seed, alpha);
        }
    }
    return px;
}

/* Words to the RGBA bytes libwebp's encoder takes. */
static unsigned char *rgba_of(const uint32_t *px, unsigned w, unsigned h)
{
    unsigned char *b = malloc((size_t)w * h * 4);
    size_t i;

    for (i = 0; i < (size_t)w * h; i++) {
        b[i * 4 + 0] = (unsigned char)(px[i] >> 16);
        b[i * 4 + 1] = (unsigned char)(px[i] >> 8);
        b[i * 4 + 2] = (unsigned char)px[i];
        b[i * 4 + 3] = (unsigned char)(px[i] >> 24);
    }
    return b;
}

/* W5a's libwebp decoding the file, as words: `.lib`. */
static void write_lib(const char *name, const uint8_t *bytes, size_t n)
{
    WebPBitstreamFeatures f;
    int w = 0, h = 0, i;
    uint8_t *bgra;
    uint32_t *px;

    if (WebPGetFeatures(bytes, n, &f) != VP8_STATUS_OK) {
        fprintf(stderr, "maker: libwebp will not read %s\n", name);
        exit(1);
    }

    if (f.has_animation) {
        /* The first frame, through the mux: what an animation's first
         * frame is on its canvas is the test's `.known` instead. */
        return;
    }

    bgra = WebPDecodeBGRA(bytes, n, &w, &h);
    if (bgra == NULL) {
        fprintf(stderr, "maker: libwebp will not decode %s\n", name);
        exit(1);
    }
    px = malloc((size_t)w * h * 4);
    for (i = 0; i < w * h; i++) {
        px[i] = get32(bgra + (size_t)i * 4);   /* B, G, R, A is the word */
    }
    write_words(name, ".lib", px, (unsigned)w, (unsigned)h);
    WebPFree(bgra);
    free(px);
}

static void make_webp(const char *name, unsigned w, unsigned h, unsigned seed,
                      int alpha, int lossless, float quality, int known)
{
    WebPConfig config;
    WebPPicture pic;
    WebPMemoryWriter out;
    uint32_t *px = pixels_of(w, h, seed, alpha);
    unsigned char *rgba = rgba_of(px, w, h);
    char file[256];

    if (!WebPConfigInit(&config) || !WebPPictureInit(&pic)) {
        fprintf(stderr, "maker: libwebp is not the version it was built against\n");
        exit(1);
    }
    config.lossless = lossless;
    config.quality = quality;
    config.exact = 1;        /* keep the colour under a clear pixel */
    pic.use_argb = lossless;
    pic.width = (int)w;
    pic.height = (int)h;
    WebPPictureImportRGBA(&pic, rgba, (int)w * 4);
    WebPMemoryWriterInit(&out);
    pic.writer = WebPMemoryWrite;
    pic.custom_ptr = &out;
    if (!WebPEncode(&config, &pic)) {
        fprintf(stderr, "maker: libwebp will not encode %s (%d)\n", name, pic.error_code);
        exit(1);
    }

    snprintf(file, sizeof file, "%s.webp", name);
    write_file(file, out.mem, out.size);
    if (known) {
        write_words(name, ".known", px, w, h);
    }
    write_lib(name, out.mem, out.size);
    if (w <= 4096) {
        write_mac(name, out.mem, out.size);
    }

    WebPPictureFree(&pic);
    WebPMemoryWriterClear(&out);
    free(px);
    free(rgba);
}

/* An animated WebP, lossless, whose first frame is the `.known`. */
static void make_anim(const char *name, unsigned w, unsigned h, unsigned frames)
{
    WebPAnimEncoderOptions options;
    WebPAnimEncoder *enc;
    WebPConfig config;
    WebPData data;
    unsigned i;
    uint32_t *first = NULL;
    char file[256];

    WebPAnimEncoderOptionsInit(&options);
    enc = WebPAnimEncoderNew((int)w, (int)h, &options);
    WebPConfigInit(&config);
    config.lossless = 1;
    config.exact = 1;

    for (i = 0; i < frames; i++) {
        WebPPicture pic;
        uint32_t *px = pixels_of(w, h, 100 + i, i == 0);
        unsigned char *rgba = rgba_of(px, w, h);
        unsigned k;

        /* Frame 0 has alpha; clear pixels on a fresh canvas are 0. */
        if (i == 0) {
            for (k = 0; k < w * h; k++) {
                if ((px[k] >> 24) == 0) {
                    px[k] = 0;
                }
            }
        }
        WebPPictureInit(&pic);
        pic.use_argb = 1;
        pic.width = (int)w;
        pic.height = (int)h;
        WebPPictureImportRGBA(&pic, rgba, (int)w * 4);
        if (!WebPAnimEncoderAdd(enc, &pic, (int)(i * 100), &config)) {
            fprintf(stderr, "maker: libwebp will not animate %s\n", name);
            exit(1);
        }
        WebPPictureFree(&pic);
        free(rgba);
        if (i == 0) {
            first = px;
        } else {
            free(px);
        }
    }
    WebPAnimEncoderAdd(enc, NULL, (int)(frames * 100), NULL);
    WebPDataInit(&data);
    if (!WebPAnimEncoderAssemble(enc, &data)) {
        fprintf(stderr, "maker: libwebp will not assemble %s\n", name);
        exit(1);
    }

    snprintf(file, sizeof file, "%s.webp", name);
    write_file(file, data.bytes, data.size);
    write_words(name, ".known", first, w, h);
    WebPDataClear(&data);
    WebPAnimEncoderDelete(enc);
    free(first);
}

int main(int argc, char **argv)
{
    uint32_t pal200[256], pal16[16], pal4[4];
    unsigned i;

    if (argc != 2) {
        fprintf(stderr, "usage: maker DIR\n");
        return 2;
    }
    dir = argv[1];

    for (i = 0; i < 256; i++) {
        pal200[i] = pattern(i, i * 3, 7, 0);
    }
    for (i = 0; i < 16; i++) {
        pal16[i] = pattern(i * 5, i, 9, 0);
    }
    pal4[0] = 0xff0000; pal4[1] = 0x00ff00; pal4[2] = 0x0000ff; pal4[3] = 0xffffff;

    {
        struct frame f = { 0, 0, 64, 40, NULL, 0, -1, 0, 1 };
        make_gif("g-plain", 64, 40, pal200, 200, &f, 1);
    }
    {
        struct frame f = { 0, 0, 33, 17, NULL, 0, 5, 0, 2 };
        make_gif("g-transparent", 33, 17, pal16, 16, &f, 1);
    }
    {
        struct frame f = { 0, 0, 50, 37, NULL, 0, -1, 1, 3 };
        make_gif("g-interlaced", 50, 37, pal200, 200, &f, 1);
    }
    {
        struct frame f = { 0, 0, 21, 30, pal16, 16, -1, 0, 4 };
        make_gif("g-local", 21, 30, NULL, 0, &f, 1);
    }
    {
        struct frame f[3] = {
            { 0, 0, 40, 24, NULL, 0, -1, 0, 5 },
            { 4, 4, 20, 10, pal4, 4, -1, 0, 6 },
            { 0, 0, 40, 24, NULL, 0, 3, 1, 7 },
        };
        make_gif("g-animated", 40, 24, pal200, 200, f, 3);
    }
    {
        struct frame f = { 10, 5, 20, 10, NULL, 0, -1, 0, 8 };
        make_gif("g-offset", 40, 30, pal16, 16, &f, 1);
    }
    {
        struct frame f = { 0, 0, 1, 1, NULL, 0, -1, 0, 9 };
        make_gif("g-one", 1, 1, pal4, 4, &f, 1);
    }
    {
        struct frame f = { 0, 0, 300, 200, NULL, 0, -1, 0, 10 };
        make_gif("g-large", 300, 200, pal200, 256, &f, 1);
    }

    make_webp("w-lossless", 61, 45, 1, 1, 1, 100, 1);
    make_webp("w-lossless-opaque", 128, 77, 2, 0, 1, 50, 1);
    make_webp("w-lossy", 128, 96, 3, 0, 0, 80, 0);
    make_webp("w-lossy-alpha", 77, 51, 4, 1, 0, 70, 0);
    make_webp("w-one", 1, 1, 5, 0, 1, 100, 1);
    make_webp("w-odd", 17, 9, 6, 0, 0, 90, 0);
    make_webp("w-photo", 1920, 1080, 7, 0, 0, 80, 0);
    make_webp("w-wide", 9000, 2, 8, 0, 1, 0, 1);
    make_anim("w-animated", 48, 32, 3);

    printf("maker: pictures in %s\n", dir);
    return 0;
}

#else
/*======================================================================
 * The test.
 *====================================================================*/

#include <pthread.h>
#include <time.h>

#include "picture_decode.h"

static int failures, checks;
static const char *dir;
static int breaking;

#define CHECK(cond, ...)                                                    \
    do {                                                                    \
        checks++;                                                           \
        if (!(cond)) {                                                      \
            failures++;                                                     \
            printf("FAIL: ");                                               \
            printf(__VA_ARGS__);                                            \
            printf("\n");                                                   \
        }                                                                   \
    } while (0)

static double now(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

static uint8_t *slurp(const char *path, size_t *n)
{
    FILE *f = fopen(path, "rb");
    uint8_t *bytes;
    long size;

    if (f == NULL) {
        return NULL;
    }
    fseek(f, 0, SEEK_END);
    size = ftell(f);
    fseek(f, 0, SEEK_SET);
    bytes = malloc((size_t)size + 1);
    if (bytes == NULL || fread(bytes, 1, (size_t)size, f) != (size_t)size) {
        printf("FAIL: cannot read %s\n", path);
        exit(1);
    }
    fclose(f);
    *n = (size_t)size;
    return bytes;
}

static uint8_t *file_of(const char *name, size_t *n)
{
    char path[1024];
    uint8_t *b;

    snprintf(path, sizeof path, "%s/%s", dir, name);
    b = slurp(path, n);
    if (b == NULL) {
        printf("FAIL: cannot open %s\n", path);
        exit(1);
    }
    return b;
}

struct ref {
    unsigned w, h;
    uint32_t *px;
};

/* A reference, or `px` NULL when the maker wrote none of that kind. */
static struct ref ref_of(const char *name, const char *suffix)
{
    char path[1024];
    struct ref r = { 0, 0, NULL };
    size_t n, i;
    uint8_t *b;

    snprintf(path, sizeof path, "%s/%s%s", dir, name, suffix);
    b = slurp(path, &n);
    if (b == NULL) {
        return r;
    }
    r.w = get32(b);
    r.h = get32(b + 4);
    r.px = malloc((size_t)r.w * r.h * 4);
    for (i = 0; i < (size_t)r.w * r.h; i++) {
        r.px[i] = get32(b + 8 + i * 4);
    }
    free(b);
    if (breaking && r.w * r.h > 0) {
        r.px[(r.w * r.h) / 2] ^= 0x80800000u;
    }
    return r;
}

#define PADDING 0xdeadbeefu

struct padded {
    uint32_t *words;
    unsigned  pitch;
    unsigned  w, h;
    int       asked;
    int       refuse;
};

static uint32_t *padded_room(void *user, unsigned w, unsigned h,
                             unsigned *pitch)
{
    struct padded *p = user;
    size_t i, total;

    p->asked++;
    if (p->refuse) {
        return NULL;
    }
    p->pitch = ((w * 4u + 63u) & ~63u) + 64u;
    total = (size_t)p->pitch / 4u * h;
    p->words = malloc(total * 4u);
    for (i = 0; i < total; i++) {
        p->words[i] = PADDING;
    }
    p->w = w;
    p->h = h;
    *pitch = p->pitch;
    return p->words;
}

static uint32_t at_pitch(const struct padded *p, unsigned x, unsigned y)
{
    return p->words[(size_t)y * (p->pitch / 4u) + x];
}

static int padding_kept(const struct padded *p)
{
    unsigned x, y;

    for (y = 0; y < p->h; y++) {
        for (x = p->w; x < p->pitch / 4u; x++) {
            if (at_pitch(p, x, y) != PADDING) {
                return 0;
            }
        }
    }
    return 1;
}

typedef int (*decoder_into)(const uint8_t *, size_t, gfx_picture_room, void *,
                            unsigned *, unsigned *, const char **);

/*
 * How many words differ from `r`, and the largest difference of a channel
 * among those `r` says to compare - a `.mac` pixel with alpha 1 is one
 * macOS drew premultiplied, and is passed over.
 */
static size_t differ(const uint32_t *got, const struct ref *r, unsigned *worst)
{
    size_t i, n = 0;

    *worst = 0;
    for (i = 0; i < (size_t)r->w * r->h; i++) {
        uint32_t a = got[i], b = r->px[i];
        unsigned c, d;

        if (b == 0x01000000u) {
            continue;
        }
        /* A clear pixel's colour is the encoder's business, not ours. */
        if ((a >> 24) == 0 && (b >> 24) == 0) {
            continue;
        }
        if (a == b) {
            continue;
        }
        n++;
        for (c = 0; c < 32; c += 8) {
            d = (unsigned)abs((int)((a >> c) & 0xff) - (int)((b >> c) & 0xff));
            if (d > *worst) {
                *worst = d;
            }
        }
    }
    return n;
}

/* One picture: decoded both ways, held to every reference beside it. */
static void hold(const char *name, const char *ext, decoder_into into,
                 int (*plain)(const uint8_t *, size_t, uint32_t **, unsigned *,
                              unsigned *, const char **),
                 unsigned mac_tolerance)
{
    char file[256];
    size_t n;
    uint8_t *bytes;
    uint32_t *px = NULL, *tight;
    unsigned w = 0, h = 0, worst, x, y;
    const char *why = NULL;
    struct padded p = { 0 };
    struct ref known = ref_of(name, ".known");
    struct ref lib = ref_of(name, ".lib");
    struct ref mac = ref_of(name, ".mac");
    int rc;
    size_t bad;

    snprintf(file, sizeof file, "%s.%s", name, ext);
    bytes = file_of(file, &n);

    rc = plain(bytes, n, &px, &w, &h, &why);
    CHECK(rc == GFX_PICTURE_OK, "%s: refused (%s)", file, why ? why : "?");
    if (rc != GFX_PICTURE_OK) {
        return;
    }

    if (known.px) {
        CHECK(known.w == w && known.h == h, "%s: %ux%u, made %ux%u", file, w, h, known.w, known.h);
        if (known.w == w && known.h == h) {
            bad = differ(px, &known, &worst);
            CHECK(bad == 0, "%s: %zu words differ from what it was made of (worst %u)",
                  file, bad, worst);
        }
    }
    if (lib.px) {
        CHECK(lib.w == w && lib.h == h, "%s: %ux%u, W5a's libwebp %ux%u", file, w, h, lib.w, lib.h);
        if (lib.w == w && lib.h == h) {
            bad = differ(px, &lib, &worst);
            CHECK(bad == 0, "%s: %zu words differ from W5a's libwebp (worst %u)",
                  file, bad, worst);
        }
    }
    if (mac.px) {
        CHECK(mac.w == w && mac.h == h, "%s: %ux%u, macOS %ux%u", file, w, h, mac.w, mac.h);
        if (mac.w == w && mac.h == h) {
            bad = differ(px, &mac, &worst);
            CHECK(worst <= mac_tolerance,
                  "%s: %zu words differ from macOS's, by up to %u (allowed %u)",
                  file, bad, worst, mac_tolerance);
            printf("  %-24s %5ux%-5u macOS: %zu differ, by up to %u\n",
                   file, w, h, bad, worst);
        }
    } else {
        printf("  %-24s %5ux%-5u\n", file, w, h);
    }

    /* Into a padded pitch: the same words, the padding untouched. */
    rc = into(bytes, n, padded_room, &p, &w, &h, &why);
    CHECK(rc == GFX_PICTURE_OK && p.asked == 1, "%s: into a pitch, %d", file, rc);
    if (rc == GFX_PICTURE_OK) {
        tight = malloc((size_t)w * h * 4);
        for (y = 0; y < h; y++) {
            for (x = 0; x < w; x++) {
                tight[(size_t)y * w + x] = at_pitch(&p, x, y);
            }
        }
        CHECK(memcmp(tight, px, (size_t)w * h * 4) == 0, "%s: a pitch changed the pixels", file);
        CHECK(padding_kept(&p), "%s: the padding was written", file);
        free(tight);
    }

    /* And by its first bytes. */
    {
        const char *kind = NULL;
        struct padded q = { 0 };

        rc = gfx_picture_decode_into(bytes, n, padded_room, &q, &w, &h, &why, &kind);
        CHECK(rc == GFX_PICTURE_OK && kind != NULL
              && strncmp(kind, ext[0] == 'g' ? "gif" : "webp", 3) == 0,
              "%s: by its bytes, %d %s", file, rc, kind ? kind : "(none)");
        free(q.words);
    }

    free(p.words);
    gfx_picture_free(px);
    free(bytes);
    free(known.px);
    free(lib.px);
    free(mac.px);
}

/* A refusal: the code, the words, and no memory asked for. */
static void refuse(const char *what, decoder_into into, const uint8_t *bytes,
                   size_t n, int code, const char *words)
{
    struct padded p = { 0 };
    unsigned w = 0, h = 0;
    const char *why = NULL;
    int rc = into(bytes, n, padded_room, &p, &w, &h, &why);

    CHECK(rc == code, "%s: answered %d, not %d (%s)", what, rc, code, why ? why : "");
    CHECK(p.asked == 0, "%s: asked for memory it then refused", what);
    CHECK(why != NULL && (words == NULL || strstr(why, words) != NULL),
          "%s: said \"%s\", not \"%s\"", what, why ? why : "", words ? words : "");
    printf("  refused: %-34s %s\n", what, why ? why : "");
    free(p.words);
}

static const char *GIFS[] = {
    "g-plain", "g-transparent", "g-interlaced", "g-local", "g-animated",
    "g-offset", "g-one", "g-large",
};
static const char *WEBPS[] = {
    "w-lossless", "w-lossless-opaque", "w-lossy", "w-lossy-alpha", "w-one",
    "w-odd", "w-photo", "w-animated",
};

/*
 * Eight threads, every picture twenty times, each answer held to the
 * first: a decoder that kept anything between calls, or libwebp's tables
 * filled by two threads at once, would tear here and nowhere else.
 */
struct sample {
    uint8_t *bytes;
    size_t n;
    uint32_t sum;
};

static struct sample samples[16];
static unsigned nsamples;

static uint32_t sum_of(const uint32_t *px, size_t count)
{
    uint32_t h = 2166136261u;
    size_t i;

    for (i = 0; i < count; i++) {
        h = (h ^ px[i]) * 16777619u;
    }
    return h;
}

static uint32_t decode_sum(const struct sample *s)
{
    uint32_t *px = NULL, sum;
    unsigned w = 0, h = 0;
    const char *why;
    const char *kind = gfx_picture_kind(s->bytes, s->n);
    int rc = kind[0] == 'g' ? gfx_gif_decode(s->bytes, s->n, &px, &w, &h, &why)
                            : gfx_webp_decode(s->bytes, s->n, &px, &w, &h, &why);

    if (rc != GFX_PICTURE_OK) {
        return 0;
    }
    sum = sum_of(px, (size_t)w * h);
    gfx_picture_free(px);
    return sum;
}

static int torn;

static void *worker(void *arg)
{
    unsigned round, i, offset = (unsigned)(uintptr_t)arg;

    for (round = 0; round < 20; round++) {
        for (i = 0; i < nsamples; i++) {
            const struct sample *s = &samples[(i + offset) % nsamples];

            if (decode_sum(s) != s->sum) {
                __atomic_add_fetch(&torn, 1, __ATOMIC_RELAXED);
            }
        }
    }
    return NULL;
}

int main(int argc, char **argv)
{
    unsigned i;
    size_t n;
    uint8_t *b;

    if (argc != 2) {
        fprintf(stderr, "usage: test_picture_formats DIR\n");
        return 2;
    }
    dir = argv[1];
    breaking = getenv("KOSMOS_PICTURE_FORMATS_BREAK") != NULL;

    printf("GIF, stb_image's first frame:\n");
    for (i = 0; i < sizeof GIFS / sizeof GIFS[0]; i++) {
        hold(GIFS[i], "gif", gfx_gif_decode_into, gfx_gif_decode, 0);
    }

    printf("WebP, libwebp 1.6.0's decoding files without threads:\n");
    for (i = 0; i < sizeof WEBPS / sizeof WEBPS[0]; i++) {
        hold(WEBPS[i], "webp", gfx_webp_decode_into, gfx_webp_decode, 3);
    }

    /* libwebp's own picture, read where W5a fetched it, never copied. */
    {
        char path[1024];
        uint8_t *own;
        uint32_t *px = NULL;
        unsigned w = 0, h = 0;
        const char *why = NULL;

        snprintf(path, sizeof path, "%s", "build/upstream/libwebp/examples/test.webp");
        own = slurp(path, &n);
        if (own != NULL) {
            int rc = gfx_webp_decode(own, n, &px, &w, &h, &why);

            CHECK(rc == GFX_PICTURE_OK && w == 128 && h == 128,
                  "libwebp's test.webp: %d %ux%u (%s)", rc, w, h, why ? why : "");
            printf("  %-24s %5ux%-5u (libwebp's own)\n", "test.webp", w, h);
            gfx_picture_free(px);
            free(own);
        } else {
            printf("  libwebp's test.webp is not fetched; not read\n");
        }
    }

    printf("Refusals:\n");
    b = file_of("g-plain.gif", &n);
    refuse("a GIF cut short at its header", gfx_gif_decode_into, b, 20, GFX_PICTURE_BAD, NULL);
    refuse("a GIF cut to its first sixth", gfx_gif_decode_into, b, n / 6, GFX_PICTURE_BAD, NULL);
    refuse("a GIF to the JPEG decoder", gfx_jpeg_decode_into, b, n, GFX_PICTURE_NOT_MINE, "not a JPEG");
    refuse("a GIF to the WebP decoder", gfx_webp_decode_into, b, n, GFX_PICTURE_NOT_MINE, "not a WebP");
    {
        /* A canvas of 9000 by 40: refused from its header. */
        uint8_t *big = malloc(n);

        memcpy(big, b, n);
        big[6] = 9000 & 0xff;
        big[7] = 9000 >> 8;
        refuse("a GIF 9000 wide", gfx_gif_decode_into, big, n, GFX_PICTURE_BAD, "larger");
        free(big);
    }
    {
        struct padded p = { .refuse = 1 };
        unsigned w, h;
        const char *why = NULL;
        int rc = gfx_gif_decode_into(b, n, padded_room, &p, &w, &h, &why);

        CHECK(rc == GFX_PICTURE_BAD && why && strstr(why, "no room"),
              "a GIF with no room: %d %s", rc, why ? why : "");
    }
    free(b);

    b = file_of("w-lossy.webp", &n);
    refuse("a WebP cut in half", gfx_webp_decode_into, b, n / 2, GFX_PICTURE_BAD, "stops");
    refuse("a WebP cut at its header", gfx_webp_decode_into, b, 16, GFX_PICTURE_BAD, NULL);
    refuse("a WebP to the GIF decoder", gfx_gif_decode_into, b, n, GFX_PICTURE_NOT_MINE, "not a GIF");
    {
        uint8_t *riff = malloc(n);

        memcpy(riff, b, n);
        memcpy(riff + 8, "WAVE", 4);
        refuse("a RIFF that is a WAVE", gfx_webp_decode_into, riff, n, GFX_PICTURE_NOT_MINE, "not a WebP");
        refuse("four bytes of RIFF", gfx_webp_decode_into, riff, 4,
               GFX_PICTURE_NOT_MINE, "not a WebP");
        free(riff);
    }
    {
        struct padded p = { .refuse = 1 };
        unsigned w, h;
        const char *why = NULL;
        int rc = gfx_webp_decode_into(b, n, padded_room, &p, &w, &h, &why);

        CHECK(rc == GFX_PICTURE_BAD && why && strstr(why, "no room"),
              "a WebP with no room: %d %s", rc, why ? why : "");
    }
    free(b);
    b = file_of("w-wide.webp", &n);
    refuse("a WebP 9000 wide", gfx_webp_decode_into, b, n, GFX_PICTURE_BAD, "larger");
    free(b);
    b = file_of("w-animated.webp", &n);
    refuse("an animated WebP cut in half", gfx_webp_decode_into, b, n / 2, GFX_PICTURE_BAD, NULL);
    free(b);

    /* The kinds, by the first bytes alone. */
    {
        static const uint8_t png[8] = { 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };
        static const uint8_t jpg[3] = { 0xff, 0xd8, 0xff };
        const char *k;
        struct padded p = { 0 };
        unsigned w, h;
        const char *why = NULL;
        int rc;

        k = gfx_picture_kind(png, 8);
        CHECK(k && strcmp(k, "png") == 0, "a PNG's bytes are %s", k ? k : "nothing");
        k = gfx_picture_kind(jpg, 3);
        CHECK(k && strcmp(k, "jpeg") == 0, "a JPEG's bytes are %s", k ? k : "nothing");
        k = gfx_picture_kind((const uint8_t *)"GIF87a", 6);
        CHECK(k && strcmp(k, "gif") == 0, "GIF87a is %s", k ? k : "nothing");
        k = gfx_picture_kind((const uint8_t *)"RIFF\0\0\0\0WEBPVP8 ", 16);
        CHECK(k && strcmp(k, "webp") == 0, "RIFF WEBP is %s", k ? k : "nothing");
        k = gfx_picture_kind((const uint8_t *)"BM", 2);
        CHECK(k == NULL, "a BMP's bytes are %s", k ? k : "nothing");
        rc = gfx_picture_decode_into((const uint8_t *)"BM\0\0\0\0", 6, padded_room, &p,
                                     &w, &h, &why, &k);
        CHECK(rc == GFX_PICTURE_NOT_MINE && k == NULL && p.asked == 0,
              "a BMP by its bytes: %d", rc);
    }

    /* Eight threads at once. */
    {
        static const char *mix[] = {
            "g-plain.gif", "g-interlaced.gif", "g-animated.gif", "g-large.gif",
            "w-lossless.webp", "w-lossy.webp", "w-lossy-alpha.webp", "w-animated.webp",
            "w-odd.webp",
        };
        pthread_t t[8];
        double t0;

        for (i = 0; i < sizeof mix / sizeof mix[0]; i++) {
            samples[i].bytes = file_of(mix[i], &samples[i].n);
            samples[i].sum = decode_sum(&samples[i]);
            CHECK(samples[i].sum != 0, "%s: no answer to hold the threads to", mix[i]);
        }
        nsamples = i;
        t0 = now();
        for (i = 0; i < 8; i++) {
            pthread_create(&t[i], NULL, worker, (void *)(uintptr_t)i);
        }
        for (i = 0; i < 8; i++) {
            pthread_join(t[i], NULL);
        }
        CHECK(torn == 0, "%d decodes on eight threads differed from one thread's", torn);
        printf("Threads: 8 x 20 rounds x %u pictures, %d differed, %.0f ms\n",
               nsamples, torn, (now() - t0) * 1000);
        for (i = 0; i < nsamples; i++) {
            free(samples[i].bytes);
        }
    }

    /* How long a photograph takes, here: the number, not a claim. */
    {
        uint32_t *px = NULL;
        unsigned w, h, k;
        const char *why;
        double t0, best = 1e9;

        b = file_of("w-photo.webp", &n);
        for (k = 0; k < 5; k++) {
            t0 = now();
            gfx_webp_decode(b, n, &px, &w, &h, &why);
            if (now() - t0 < best) {
                best = now() - t0;
            }
            gfx_picture_free(px);
        }
        printf("Time: w-photo.webp, %ux%u lossy, %zu bytes: %.2f ms (best of 5)\n",
               w, h, n, best * 1000);
        free(b);
        b = file_of("g-large.gif", &n);
        best = 1e9;
        for (k = 0; k < 5; k++) {
            t0 = now();
            gfx_gif_decode(b, n, &px, &w, &h, &why);
            if (now() - t0 < best) {
                best = now() - t0;
            }
            gfx_picture_free(px);
        }
        printf("Time: g-large.gif, %ux%u, %zu bytes: %.2f ms (best of 5)\n",
               w, h, n, best * 1000);
        free(b);
    }

    printf("%d checks, %d failed%s\n", checks, failures,
           breaking ? " (references broken on purpose)" : "");
    return failures ? 1 : 0;
}

#endif

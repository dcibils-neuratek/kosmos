/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Picture Kit on the Mac** (`user/kits/picture/`, `docs/photoedit.md`
 * P2), against the libraries called directly and against macOS's own
 * ImageIO for a second opinion that shares no code with either.
 *
 *     test_picture DIR [ignore-orientation]
 *
 * DIR is made here and filled with pictures whose every pixel is known:
 * written by ImageIO from a known gradient - PNG at 8 and 16 bits, with and
 * without alpha, JPEG, TIFF at 8 and 16 bits, BMP and GIF - and by this
 * file's own bytes for the BMP forms ImageIO does not write (1, 4 and 8
 * bits, RLE8, 16-bit bit fields, top down).
 *
 * - **Lossless, to the word**: every PNG, TIFF, BMP and GIF decoded at 8
 *   bits and, where the file has them, 16, held to the gradient.
 * - **JPEG**: to the word against libjpeg-turbo called directly, and within
 *   a step or two of ImageIO's decode, whose IDCT is not libjpeg's.
 * - **Upright**: the same gradient written as a camera turned a quarter
 *   right stores it, with Orientation 6, decoded upright and held to the
 *   gradient turned; and TIFF's orientation tag the same way.
 * - **Colour**: the gradient written in Display P3 with its profile, decoded
 *   to sRGB, held to skcms called directly on the same profile and within a
 *   step or two of ImageIO's own conversion.
 * - **AVIF**: libavif's own test pictures (W5f's release), held to libavif
 *   called directly and close to ImageIO.
 * - **Writers**: PNG at 8 and 16 bits, JPEG and WebP written by the kit and
 *   read back by ImageIO: PNG to the word, JPEG and lossy WebP close, WebP
 *   lossless to the word.
 * - **Turned**: PNGs of every depth and colour, turned all eight ways and
 *   held to libpng's own reading sample by sample, their chunks kept; an
 *   animated one refused.
 * - **Hostile**: every file cut at every 97th byte and with bytes flipped,
 *   decoded without a crash, and refused or decoded within its size.
 *
 * Its control, `ignore-orientation`, decodes as stored: the upright checks
 * must fail.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <ApplicationServices/ApplicationServices.h>
#include <ImageIO/ImageIO.h>

#include <png.h>
#include <jpeglib.h>
#include <avif/avif.h>

#include "skcms.h"
#include "crop.h"
#include "develop.h"
#include "resample.h"
#include "exif.h"
#include "picture.h"

static int failures, checks;
static const char *dir;
static int control_ignore;

#define CHECK(cond, ...)                                                    \
    do {                                                                    \
        checks++;                                                           \
        if (!(cond)) {                                                      \
            failures++;                                                     \
            if (failures < 60) {                                            \
                printf("FAIL: ");                                           \
                printf(__VA_ARGS__);                                        \
                printf("\n");                                               \
            }                                                               \
        }                                                                   \
    } while (0)

enum { W = 67, H = 45 };

/* The gradient: every channel moves, none repeats along a row. */
static void known(unsigned x, unsigned y, int alpha, unsigned out[4])
{
    out[0] = x * 3 + 10;
    out[1] = y * 3 + 20;
    out[2] = (x + y) * 2;
    out[3] = alpha ? (x * 255 / (W - 1) + y) & 255 : 255;
    if (alpha && out[3] == 0) out[3] = 1;
}

static void known16(unsigned x, unsigned y, int alpha, unsigned out[4])
{
    out[0] = (x * 977 + 31) & 65535;
    out[1] = (y * 1301 + 7) & 65535;
    out[2] = ((x + y) * 523) & 65535;
    out[3] = alpha ? 40000 + x * 300 + y : 65535;
}

static char *path_of(const char *name)
{
    static char p[2][1024];
    static int k;

    k ^= 1;
    snprintf(p[k], sizeof p[k], "%s/%s", dir, name);
    return p[k];
}

static uint8_t *slurp(const char *path, size_t *n)
{
    FILE *f = fopen(path, "rb");
    uint8_t *b;
    long size;

    if (f == NULL) {
        printf("FAIL: cannot open %s\n", path);
        exit(1);
    }
    fseek(f, 0, SEEK_END);
    size = ftell(f);
    fseek(f, 0, SEEK_SET);
    b = malloc((size_t)size + 1);
    if (fread(b, 1, (size_t)size, f) != (size_t)size) {
        printf("FAIL: cannot read %s\n", path);
        exit(1);
    }
    fclose(f);
    *n = (size_t)size;
    return b;
}

static void spill(const char *path, const void *b, size_t n)
{
    FILE *f = fopen(path, "wb");

    if (f == NULL || fwrite(b, 1, n, f) != n) {
        printf("FAIL: cannot write %s\n", path);
        exit(1);
    }
    fclose(f);
}

/* ---- the rows the kit decodes into ---- */

struct rows {
    uint8_t *p;
    unsigned w, h, depth;
    size_t pitch;
};

static void *room(void *user, unsigned w, unsigned h, unsigned depth, size_t *pitch)
{
    struct rows *r = user;

    /* A pitch wider than the picture, as a surface's often is. */
    r->pitch = (size_t)w * (depth == 16 ? 8 : 4) + 24;
    *pitch = r->pitch;
    r->p = malloc(r->pitch * h);
    r->w = w;
    r->h = h;
    r->depth = depth;
    return r->p;
}

static int decode(const char *name, unsigned depth, struct rows *r, struct picture_facts *f)
{
    size_t n;
    uint8_t *b = slurp(path_of(name), &n);
    struct picture_decode_options how = { depth, 0, control_ignore };
    const char *why = NULL;
    int got;

    memset(r, 0, sizeof *r);
    got = picture_decode(b, n, &how, room, r, f, &why);
    if (got != PICTURE_OK) {
        printf("  %s: %s\n", name, why ? why : "?");
    }
    free(b);
    return got;
}

static void px8(const struct rows *r, unsigned x, unsigned y, unsigned out[4])
{
    uint32_t v = ((const uint32_t *)(r->p + (size_t)y * r->pitch))[x];

    out[0] = (v >> 16) & 255;
    out[1] = (v >> 8) & 255;
    out[2] = v & 255;
    out[3] = v >> 24;
}

static void px16(const struct rows *r, unsigned x, unsigned y, unsigned out[4])
{
    const uint16_t *p = (const uint16_t *)(r->p + (size_t)y * r->pitch) + (size_t)x * 4;

    for (int c = 0; c < 4; c++) out[c] = p[c];
}

/* ---- ImageIO: writing the fixtures, and the second opinion ---- */

static CGImageRef image8(int alpha, CGColorSpaceRef space)
{
    uint8_t *b = malloc((size_t)W * H * 4);

    for (unsigned y = 0; y < H; y++) {
        for (unsigned x = 0; x < W; x++) {
            unsigned v[4];
            known(x, y, alpha, v);
            for (int c = 0; c < 4; c++) b[((size_t)y * W + x) * 4 + c] = (uint8_t)v[c];
        }
    }

    CFDataRef data = CFDataCreate(NULL, b, (CFIndex)W * H * 4);
    CGDataProviderRef dp = CGDataProviderCreateWithCFData(data);
    CGImageRef im = CGImageCreate(W, H, 8, 32, W * 4, space,
                                  (alpha ? kCGImageAlphaLast : kCGImageAlphaNoneSkipLast)
                                  | kCGBitmapByteOrderDefault, dp, NULL, false,
                                  kCGRenderingIntentDefault);

    CGDataProviderRelease(dp);
    CFRelease(data);
    free(b);
    return im;
}

static CGImageRef image16(int alpha)
{
    uint16_t *b = malloc((size_t)W * H * 8);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);

    for (unsigned y = 0; y < H; y++) {
        for (unsigned x = 0; x < W; x++) {
            unsigned v[4];
            known16(x, y, alpha, v);
            for (int c = 0; c < 4; c++) b[((size_t)y * W + x) * 4 + c] = (uint16_t)v[c];
        }
    }

    CFDataRef data = CFDataCreate(NULL, (const UInt8 *)b, (CFIndex)W * H * 8);
    CGDataProviderRef dp = CGDataProviderCreateWithCFData(data);
    CGImageRef im = CGImageCreate(W, H, 16, 64, W * 8, space,
                                  (alpha ? kCGImageAlphaLast : kCGImageAlphaNoneSkipLast)
                                  | kCGBitmapByteOrder16Little, dp, NULL, false,
                                  kCGRenderingIntentDefault);

    CGDataProviderRelease(dp);
    CFRelease(data);
    CGColorSpaceRelease(space);
    free(b);
    return im;
}

static void write_image(CGImageRef im, const char *name, CFStringRef type, int orientation)
{
    CFStringRef p = CFStringCreateWithCString(NULL, path_of(name), kCFStringEncodingUTF8);
    CFURLRef url = CFURLCreateWithFileSystemPath(NULL, p, kCFURLPOSIXPathStyle, false);
    CGImageDestinationRef d = CGImageDestinationCreateWithURL(url, type, 1, NULL);
    CFMutableDictionaryRef props = CFDictionaryCreateMutable(NULL, 0,
                                                             &kCFTypeDictionaryKeyCallBacks,
                                                             &kCFTypeDictionaryValueCallBacks);

    if (orientation) {
        CFNumberRef o = CFNumberCreate(NULL, kCFNumberIntType, &orientation);
        CFDictionarySetValue(props, kCGImagePropertyOrientation, o);
        CFRelease(o);
    }
    if (CFStringCompare(type, CFSTR("public.jpeg"), 0) == kCFCompareEqualTo) {
        float q = 0.95f;
        CFNumberRef qn = CFNumberCreate(NULL, kCFNumberFloatType, &q);
        CFDictionarySetValue(props, kCGImageDestinationLossyCompressionQuality, qn);
        CFRelease(qn);
    }

    if (d == NULL) {
        printf("FAIL: ImageIO cannot write %s\n", name);
        exit(1);
    }
    CGImageDestinationAddImage(d, im, props);
    if (!CGImageDestinationFinalize(d)) {
        printf("FAIL: ImageIO did not write %s\n", name);
        exit(1);
    }
    CFRelease(props);
    CFRelease(d);
    CFRelease(url);
    CFRelease(p);
}

/*
 * ImageIO's reading of a file, upright and in sRGB, as RGBA bytes
 * premultiplied (every file it is asked about here is opaque).
 */
static uint8_t *imageio_rgba(const char *path, unsigned *w, unsigned *h)
{
    CFStringRef p = CFStringCreateWithCString(NULL, path, kCFStringEncodingUTF8);
    CFURLRef url = CFURLCreateWithFileSystemPath(NULL, p, kCFURLPOSIXPathStyle, false);
    CGImageSourceRef src = CGImageSourceCreateWithURL(url, NULL);
    CGImageRef im = NULL;

    CFRelease(url);
    CFRelease(p);
    if (src == NULL) return NULL;

    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
    int orient = 1;
    if (props) {
        CFNumberRef o = CFDictionaryGetValue(props, kCGImagePropertyOrientation);
        if (o) CFNumberGetValue(o, kCFNumberIntType, &orient);
        CFRelease(props);
    }

    im = CGImageSourceCreateImageAtIndex(src, 0, NULL);
    CFRelease(src);
    if (im == NULL) return NULL;

    unsigned sw = (unsigned)CGImageGetWidth(im), sh = (unsigned)CGImageGetHeight(im);
    uint8_t *stored = calloc((size_t)sw * sh, 4);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(stored, sw, sh, 8, sw * 4, srgb,
                                            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault);

    CGContextSetBlendMode(cx, kCGBlendModeCopy);
    CGContextDrawImage(cx, CGRectMake(0, 0, sw, sh), im);
    CGContextRelease(cx);
    CGColorSpaceRelease(srgb);
    CGImageRelease(im);

    /* Turned upright by the same table the kit uses, written out again
     * here so the second opinion is not the kit's own code. */
    unsigned uw = orient >= 5 ? sh : sw, uh = orient >= 5 ? sw : sh;
    uint8_t *up = malloc((size_t)uw * uh * 4);

    for (unsigned y = 0; y < sh; y++) {
        for (unsigned x = 0; x < sw; x++) {
            unsigned tx = x, ty = y;
            switch (orient) {
            case 2: tx = sw - 1 - x; break;
            case 3: tx = sw - 1 - x; ty = sh - 1 - y; break;
            case 4: ty = sh - 1 - y; break;
            case 5: tx = y; ty = x; break;
            case 6: tx = sh - 1 - y; ty = x; break;
            case 7: tx = sh - 1 - y; ty = sw - 1 - x; break;
            case 8: tx = y; ty = sw - 1 - x; break;
            }
            memcpy(up + ((size_t)ty * uw + tx) * 4, stored + ((size_t)y * sw + x) * 4, 4);
        }
    }

    free(stored);
    *w = uw;
    *h = uh;
    return up;
}

/* ---- the checks ---- */

/* A decode held to the gradient: `turn` 6 means stored a quarter turned. */
static void lossless(const char *name, unsigned depth, int alpha, int wide, int turn)
{
    struct rows r;
    struct picture_facts f;
    int bad = 0;

    if (decode(name, depth, &r, &f) != PICTURE_OK) {
        CHECK(0, "%s at %u bits did not decode", name, depth);
        return;
    }

    unsigned want_w = W, want_h = H;

    CHECK(r.w == want_w && r.h == want_h, "%s: %ux%u, not %ux%u", name, r.w, r.h, want_w, want_h);
    if (r.w != want_w || r.h != want_h) { free(r.p); return; }

    for (unsigned y = 0; y < r.h && !bad; y++) {
        for (unsigned x = 0; x < r.w && !bad; x++) {
            /* Upright (x, y) is stored (sx, sy) under orientation 6. */
            unsigned sx = turn == 6 ? y : x, sy = turn == 6 ? W - 1 - x : y;
            unsigned want[4], got[4];

            if (wide) {
                known16(sx, sy, alpha, want);
                if (depth == 8) {
                    for (int c = 0; c < 4; c++) want[c] = (want[c] * 255 + 32767) / 65535;
                }
            } else {
                known(sx, sy, alpha, want);
                if (depth == 16) {
                    for (int c = 0; c < 4; c++) want[c] *= 257;
                }
            }
            if (depth == 16) px16(&r, x, y, got); else px8(&r, x, y, got);

            if (memcmp(want, got, sizeof want) != 0) {
                bad = 1;
                CHECK(0, "%s at %u bits: pixel %u,%u is %u,%u,%u,%u, not %u,%u,%u,%u", name, depth,
                      x, y, got[0], got[1], got[2], got[3], want[0], want[1], want[2], want[3]);
            }
        }
    }
    if (!bad) CHECK(1, "");
    free(r.p);
}

/* Two pictures within `tol` of each other on every channel; the worst is said. */
static int close_to(const char *what, const uint8_t *a, const struct rows *r, unsigned tol)
{
    unsigned worst = 0, wx = 0, wy = 0;

    for (unsigned y = 0; y < r->h; y++) {
        for (unsigned x = 0; x < r->w; x++) {
            unsigned got[4];
            px8(r, x, y, got);
            for (int c = 0; c < 3; c++) {
                unsigned d = (unsigned)abs((int)got[c] - (int)a[((size_t)y * r->w + x) * 4 + c]);
                if (d > worst) { worst = d; wx = x; wy = y; }
            }
        }
    }

    CHECK(worst <= tol, "%s: %u steps from macOS's at %u,%u, more than %u", what, worst, wx, wy, tol);
    return (int)worst;
}

/* libjpeg-turbo called directly: the file's pixels, stored, as RGBA. */
static uint8_t *libjpeg_rgba(const uint8_t *b, size_t n, unsigned *w, unsigned *h)
{
    struct jpeg_decompress_struct c;
    struct jpeg_error_mgr e;

    c.err = jpeg_std_error(&e);
    jpeg_create_decompress(&c);
    jpeg_mem_src(&c, b, (unsigned long)n);
    jpeg_read_header(&c, TRUE);
    c.out_color_space = JCS_EXT_RGBA;
    c.dct_method = JDCT_ISLOW;
    jpeg_start_decompress(&c);
    *w = c.output_width;
    *h = c.output_height;
    uint8_t *out = malloc((size_t)*w * *h * 4);
    while (c.output_scanline < c.output_height) {
        JSAMPROW row = out + (size_t)c.output_scanline * *w * 4;
        jpeg_read_scanlines(&c, &row, 1);
    }
    jpeg_finish_decompress(&c);
    jpeg_destroy_decompress(&c);
    return out;
}

static void jpeg_checks(void)
{
    size_t n;
    uint8_t *b = slurp(path_of("plain.jpg"), &n);
    unsigned w, h;
    uint8_t *ref = libjpeg_rgba(b, n, &w, &h);
    struct rows r;
    struct picture_facts f;
    int bad = 0;

    free(b);
    if (decode("plain.jpg", 8, &r, &f) != PICTURE_OK) {
        CHECK(0, "plain.jpg did not decode");
        free(ref);
        return;
    }
    CHECK(f.kind == PICTURE_JPEG && r.w == w && r.h == h, "plain.jpg: kind %d %ux%u", f.kind, r.w, r.h);
    for (unsigned y = 0; y < h && !bad; y++) {
        for (unsigned x = 0; x < w && !bad; x++) {
            unsigned got[4];
            px8(&r, x, y, got);
            const uint8_t *q = ref + ((size_t)y * w + x) * 4;
            if (got[0] != q[0] || got[1] != q[1] || got[2] != q[2] || got[3] != 255) {
                bad = 1;
                CHECK(0, "plain.jpg: %u,%u differs from libjpeg-turbo called directly", x, y);
            }
        }
    }
    if (!bad) CHECK(1, "");

    unsigned iw, ih;
    uint8_t *io = imageio_rgba(path_of("plain.jpg"), &iw, &ih);
    if (io && iw == r.w && ih == r.h) {
        int worst = close_to("plain.jpg", io, &r, 3);
        printf("  plain.jpg: libjpeg-turbo to the word, %d steps at most from macOS's\n", worst);
    } else {
        CHECK(0, "ImageIO could not read plain.jpg");
    }
    free(io);
    free(ref);
    free(r.p);

    /* Upright: stored a quarter turned, Orientation 6, opaque gradient. */
    if (decode("turned.jpg", 8, &r, &f) == PICTURE_OK) {
        CHECK(f.orientation == 6 || control_ignore, "turned.jpg says orientation %u", f.orientation);
        CHECK(r.w == W && r.h == H, "turned.jpg: %ux%u, not upright %ux%u", r.w, r.h, W, H);
        io = imageio_rgba(path_of("turned.jpg"), &iw, &ih);
        if (io && iw == r.w && ih == r.h) {
            close_to("turned.jpg, upright", io, &r, 3);
        } else {
            CHECK(0, "turned.jpg: ImageIO's upright picture is %ux%u, the kit's %ux%u",
                  iw, ih, r.w, r.h);
        }
        free(io);
        free(r.p);
    } else {
        CHECK(0, "turned.jpg did not decode");
    }
}

/* The P3 PNG: to sRGB, held to skcms on the same profile, and to macOS. */
static void colour_checks(void)
{
    size_t n;
    uint8_t *b = slurp(path_of("p3.png"), &n);
    png_image im;
    struct rows r;
    struct picture_facts f;

    /* The profile, as libpng reads it. */
    png_structp png = png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    png_infop info = png_create_info_struct(png);
    FILE *fp = fopen(path_of("p3.png"), "rb");
    png_charp name;
    int comp;
    png_bytep icc = NULL;
    png_uint_32 icc_n = 0;

    png_init_io(png, fp);
    png_read_info(png, info);
    png_get_iCCP(png, info, &name, &comp, &icc, &icc_n);
    CHECK(icc_n > 0, "p3.png has no profile; ImageIO did not write one");

    if (decode("p3.png", 8, &r, &f) != PICTURE_OK || icc_n == 0) {
        CHECK(0, "p3.png did not decode");
        fclose(fp);
        png_destroy_read_struct(&png, &info, NULL);
        free(b);
        return;
    }

    CHECK(f.icc_bytes == icc_n, "p3.png: the kit read %zu bytes of profile, libpng %u",
          f.icc_bytes, (unsigned)icc_n);
    printf("  p3.png: profile \"%s\", %zu bytes\n", f.profile, f.icc_bytes);
    CHECK(strstr(f.profile, "P3") != NULL, "p3.png's profile is named \"%s\"", f.profile);

    /* skcms called directly, on the gradient as written, in RGBA bytes. */
    skcms_ICCProfile prof;
    uint8_t *ref = malloc((size_t)W * H * 4);
    int bad = 0;

    CHECK(skcms_Parse(icc, icc_n, &prof), "skcms cannot read the profile libpng read");
    for (unsigned y = 0; y < H; y++) {
        for (unsigned x = 0; x < W; x++) {
            unsigned v[4];
            known(x, y, 0, v);
            for (int c = 0; c < 4; c++) ref[((size_t)y * W + x) * 4 + c] = (uint8_t)v[c];
        }
    }
    skcms_Transform(ref, skcms_PixelFormat_RGBA_8888, skcms_AlphaFormat_Unpremul, &prof,
                    ref, skcms_PixelFormat_RGBA_8888, skcms_AlphaFormat_Unpremul,
                    skcms_sRGB_profile(), (size_t)W * H);

    int differs = 0;
    for (unsigned y = 0; y < H && !bad; y++) {
        for (unsigned x = 0; x < W && !bad; x++) {
            unsigned got[4], v[4];
            px8(&r, x, y, got);
            known(x, y, 0, v);
            if (got[0] != v[0] || got[1] != v[1] || got[2] != v[2]) differs = 1;
            const uint8_t *q = ref + ((size_t)y * W + x) * 4;
            if (got[0] != q[0] || got[1] != q[1] || got[2] != q[2]) {
                bad = 1;
                CHECK(0, "p3.png: %u,%u is %u,%u,%u; skcms says %u,%u,%u", x, y,
                      got[0], got[1], got[2], q[0], q[1], q[2]);
            }
        }
    }
    if (!bad) CHECK(1, "");
    CHECK(differs, "p3.png came out unconverted: the profile was not applied");

    unsigned iw, ih;
    uint8_t *io = imageio_rgba(path_of("p3.png"), &iw, &ih);
    if (io && iw == r.w && ih == r.h) {
        int worst = close_to("p3.png, to sRGB", io, &r, 2);
        printf("  p3.png: skcms to the word, %d steps at most from macOS's conversion\n", worst);
    }

    free(io);
    free(ref);
    free(r.p);
    fclose(fp);
    png_destroy_read_struct(&png, &info, NULL);
    free(b);
    (void)im;
}

/* libavif's own test pictures, against libavif called directly. */
static void avif_checks(const char *avif_dir)
{
    static const char *const names[] = {
        "colors_sdr_srgb.avif", "white_1x1.avif", "abc_color_irot_alpha_NOirot.avif",
        "colors_text_sdr_srgb.avif", NULL,
    };

    for (int i = 0; names[i]; i++) {
        char path[1024];
        size_t n;
        snprintf(path, sizeof path, "%s/%s", avif_dir, names[i]);
        FILE *probe = fopen(path, "rb");
        if (probe == NULL) {
            printf("  %s: not in libavif's test data, left out\n", names[i]);
            continue;
        }
        fclose(probe);
        uint8_t *b = slurp(path, &n);
        struct rows r;
        struct picture_decode_options how = { 8, 0, 0 };
        struct picture_facts f;
        const char *why = NULL;

        memset(&r, 0, sizeof r);
        if (picture_decode(b, n, &how, room, &r, &f, &why) != PICTURE_OK) {
            CHECK(0, "%s: %s", names[i], why ? why : "?");
            free(b);
            continue;
        }

        avifDecoder *d = avifDecoderCreate();
        avifRGBImage rgb;
        int lib_ok = avifDecoderSetIOMemory(d, b, n) == AVIF_RESULT_OK
                     && avifDecoderParse(d) == AVIF_RESULT_OK
                     && avifDecoderNextImage(d) == AVIF_RESULT_OK;
        if (lib_ok) {
            avifRGBImageSetDefaults(&rgb, d->image);
            rgb.format = AVIF_RGB_FORMAT_RGBA;
            rgb.depth = 8;
            lib_ok = avifRGBImageAllocatePixels(&rgb) == AVIF_RESULT_OK
                     && avifImageYUVToRGB(d->image, &rgb) == AVIF_RESULT_OK;
        }
        CHECK(lib_ok, "%s: libavif called directly could not decode it", names[i]);
        if (!lib_ok) {
            avifDecoderDestroy(d);
            free(r.p);
            free(b);
            continue;
        }

        int bad = 0;
        int has_profile = f.icc_bytes > 0;
        unsigned o = f.orientation, sw = rgb.width, sh = rgb.height;
        unsigned uw = o >= 5 ? sh : sw, uh = o >= 5 ? sw : sh;

        /* libavif hands the picture as stored; its `irot` and `imir` turn
         * it, by the table this file writes out again in `imageio_rgba`. */
        CHECK(r.w == uw && r.h == uh, "%s: %ux%u, libavif's turned by %u is %ux%u", names[i],
              r.w, r.h, o, uw, uh);
        if (o != 1) printf("  %s: orientation %u from its irot and imir\n", names[i], o);
        for (unsigned y = 0; y < sh && r.w == uw && !bad && !has_profile; y++) {
            for (unsigned x = 0; x < sw && !bad; x++) {
                unsigned got[4], tx = x, ty = y;
                switch (o) {
                case 2: tx = sw - 1 - x; break;
                case 3: tx = sw - 1 - x; ty = sh - 1 - y; break;
                case 4: ty = sh - 1 - y; break;
                case 5: tx = y; ty = x; break;
                case 6: tx = sh - 1 - y; ty = x; break;
                case 7: tx = sh - 1 - y; ty = sw - 1 - x; break;
                case 8: tx = y; ty = sw - 1 - x; break;
                }
                px8(&r, tx, ty, got);
                const uint8_t *q = rgb.pixels + (size_t)y * rgb.rowBytes + x * 4;
                if (got[0] != q[0] || got[1] != q[1] || got[2] != q[2] || got[3] != q[3]) {
                    bad = 1;
                    CHECK(0, "%s: %u,%u differs from libavif called directly", names[i], x, y);
                }
            }
        }
        if (!bad) CHECK(1, "");

        unsigned iw, ih;
        uint8_t *io = imageio_rgba(path, &iw, &ih);
        if (io && iw == r.w && ih == r.h && f.alpha == 0) {
            int worst = close_to(names[i], io, &r, 4);
            printf("  %s: libavif to the word, %d steps at most from macOS's\n", names[i], worst);
        } else {
            printf("  %s: %ux%u, libavif to the word\n", names[i], r.w, r.h);
        }
        free(io);
        avifRGBImageFreePixels(&rgb);
        avifDecoderDestroy(d);
        free(r.p);
        free(b);
    }
}

/* ---- hand-made BMPs: the forms ImageIO does not write ---- */

static void le16(uint8_t *p, unsigned v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void le32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

/* A palette of 256 known colours: index i is (i, 255 - i, i * 3). */
static void pal(unsigned i, unsigned out[4])
{
    out[0] = i & 255; out[1] = (255 - i) & 255; out[2] = (i * 3) & 255; out[3] = 255;
}

/* The index each form stores at (x, y). */
static unsigned index_at(unsigned bpp, unsigned x, unsigned y)
{
    return ((x * 7 + y * 3) % (1u << (bpp < 8 ? bpp : 8)));
}

static void write_bmp(const char *name, unsigned bpp, int rle, int top_down, int fields)
{
    size_t stride = (((size_t)W * bpp + 31) / 32) * 4;
    unsigned colours = bpp <= 8 ? (1u << bpp) : 0;
    size_t header = 14 + 40 + (fields ? 12 : 0) + colours * 4;
    size_t cap = header + stride * H * 3 + 64;
    uint8_t *b = calloc(1, cap);
    size_t at = header;

    if (rle) {
        for (unsigned i = 0; i < H; i++) {
            unsigned y = H - 1 - i;
            unsigned x = 0;
            while (x < W) {
                unsigned v = index_at(8, x, y), run = 1;
                /* Runs of equal pixels, as an encoder makes them. */
                while (x + run < W && run < 255 && index_at(8, x + run, y) == v) run++;
                if (run >= 2 || x + 3 > W) {
                    b[at++] = (uint8_t)run;
                    b[at++] = (uint8_t)v;
                    x += run;
                } else {
                    unsigned lit = 3;
                    b[at++] = 0;
                    b[at++] = (uint8_t)lit;
                    for (unsigned k = 0; k < lit; k++) b[at++] = (uint8_t)index_at(8, x + k, y);
                    if (lit & 1) b[at++] = 0;
                    x += lit;
                }
            }
            b[at++] = 0; b[at++] = 0;          /* end of line */
        }
        b[at++] = 0; b[at++] = 1;              /* end of picture */
    } else {
        for (unsigned i = 0; i < H; i++) {
            unsigned y = top_down ? i : H - 1 - i;
            uint8_t *row = b + header + (size_t)i * stride;
            for (unsigned x = 0; x < W; x++) {
                if (bpp == 16) {
                    unsigned v[4];
                    known(x, y, 0, v);
                    /* 5-6-5, and back to eight bits as the kit scales: v * 255 / max. */
                    unsigned px = (v[0] >> 3) << 11 | (v[1] >> 2) << 5 | (v[2] >> 3);
                    le16(row + x * 2, px);
                } else if (bpp == 8) {
                    row[x] = (uint8_t)index_at(8, x, y);
                } else if (bpp == 4) {
                    row[x / 2] |= (uint8_t)(index_at(4, x, y) << ((x & 1) ? 0 : 4));
                } else if (bpp == 1) {
                    row[x / 8] |= (uint8_t)(index_at(1, x, y) << (7 - (x & 7)));
                }
            }
        }
        at = header + stride * H;
    }

    b[0] = 'B'; b[1] = 'M';
    le32(b + 2, (uint32_t)at);
    le32(b + 10, (uint32_t)header);
    le32(b + 14, 40);
    le32(b + 18, W);
    le32(b + 22, top_down ? (uint32_t)-(int32_t)H : H);
    le16(b + 26, 1);
    le16(b + 28, bpp);
    le32(b + 30, rle ? 1 : fields ? 3 : 0);
    le32(b + 46, colours);
    if (fields) {
        le32(b + 54, 0xf800);
        le32(b + 58, 0x07e0);
        le32(b + 62, 0x001f);
    }
    for (unsigned i = 0; i < colours; i++) {
        unsigned v[4];
        pal(i, v);
        uint8_t *e = b + 14 + 40 + (fields ? 12 : 0) + i * 4;
        e[0] = (uint8_t)v[2]; e[1] = (uint8_t)v[1]; e[2] = (uint8_t)v[0];
    }

    spill(path_of(name), b, at);
    free(b);
}

static void bmp_checks(void)
{
    static const struct { const char *name; unsigned bpp; int rle, top, fields; } forms[] = {
        { "one.bmp", 1, 0, 0, 0 }, { "four.bmp", 4, 0, 0, 0 }, { "eight.bmp", 8, 0, 0, 0 },
        { "eight-top.bmp", 8, 0, 1, 0 }, { "rle8.bmp", 8, 1, 0, 0 },
        { "sixteen.bmp", 16, 0, 0, 1 },
    };

    for (size_t i = 0; i < sizeof forms / sizeof forms[0]; i++) {
        struct rows r;
        struct picture_facts f;
        int bad = 0;

        write_bmp(forms[i].name, forms[i].bpp, forms[i].rle, forms[i].top, forms[i].fields);
        if (decode(forms[i].name, 8, &r, &f) != PICTURE_OK) {
            CHECK(0, "%s did not decode", forms[i].name);
            continue;
        }
        for (unsigned y = 0; y < H && !bad; y++) {
            for (unsigned x = 0; x < W && !bad; x++) {
                unsigned want[4], got[4];
                if (forms[i].bpp == 16) {
                    unsigned v[4];
                    known(x, y, 0, v);
                    want[0] = ((v[0] >> 3) * 255 + 15) / 31;
                    want[1] = ((v[1] >> 2) * 255 + 31) / 63;
                    want[2] = ((v[2] >> 3) * 255 + 15) / 31;
                    want[3] = 255;
                } else {
                    pal(index_at(forms[i].bpp, x, y), want);
                }
                px8(&r, x, y, got);
                if (memcmp(want, got, sizeof want) != 0) {
                    bad = 1;
                    CHECK(0, "%s: %u,%u is %u,%u,%u, not %u,%u,%u", forms[i].name, x, y,
                          got[0], got[1], got[2], want[0], want[1], want[2]);
                }
            }
        }
        if (!bad) CHECK(1, "");
        free(r.p);
    }
}

/* ---- writers, read back by ImageIO ---- */

struct sink_file { FILE *f; size_t pieces; };

static int to_file(void *user, const void *bytes, size_t n)
{
    struct sink_file *s = user;
    s->pieces++;
    return fwrite(bytes, 1, n, s->f) == n ? 0 : -1;
}

static void writer_checks(void)
{
    /* The gradient as the kit's own rows: 8 bits opaque, and 16 with alpha. */
    size_t pitch8 = W * 4, pitch16 = W * 8;
    uint32_t *rows8 = malloc(pitch8 * H);
    uint16_t *rows16 = malloc(pitch16 * H);

    for (unsigned y = 0; y < H; y++) {
        for (unsigned x = 0; x < W; x++) {
            unsigned v[4], w16[4];
            known(x, y, 0, v);
            known16(x, y, 1, w16);
            rows8[y * W + x] = 0xffu << 24 | v[0] << 16 | v[1] << 8 | v[2];
            for (int c = 0; c < 4; c++) rows16[((size_t)y * W + x) * 4 + c] = (uint16_t)w16[c];
        }
    }

    static const struct { const char *name; int kind, depth, quality, lossless, alpha; unsigned tol; } w[] = {
        { "out8.png", PICTURE_PNG, 8, 0, 0, 0, 0 },
        { "out16.png", PICTURE_PNG, 16, 0, 0, 1, 0 },
        { "out.jpg", PICTURE_JPEG, 8, 95, 0, 0, 6 },
        { "out.webp", PICTURE_WEBP, 8, 0, 1, 0, 0 },
        { "outlossy.webp", PICTURE_WEBP, 8, 90, 0, 0, 12 },
    };

    for (size_t i = 0; i < sizeof w / sizeof w[0]; i++) {
        struct sink_file s = { fopen(path_of(w[i].name), "wb"), 0 };
        struct picture_encode_options how = { w[i].kind, (unsigned)w[i].depth, w[i].quality,
                                              w[i].lossless, w[i].alpha, NULL, 0 };
        const char *why = NULL;
        int got = w[i].depth == 16
                ? picture_encode(rows16, W, H, 16, pitch16, &how, &(struct picture_io){ &s, to_file }, &why)
                : picture_encode(rows8, W, H, 8, pitch8, &how, &(struct picture_io){ &s, to_file }, &why);

        fclose(s.f);
        CHECK(got == PICTURE_OK, "%s was not written: %s", w[i].name, why ? why : "?");
        if (got != PICTURE_OK) continue;

        if (w[i].depth == 16) {
            /* 16 bits: read back by the kit to the word, and by ImageIO's
             * opinion of its size and that it is 16 bits. */
            lossless(w[i].name, 16, 1, 1, 0);
            CGImageSourceRef src = CGImageSourceCreateWithURL(
                CFURLCreateWithFileSystemPath(NULL, CFStringCreateWithCString(NULL, path_of(w[i].name),
                    kCFStringEncodingUTF8), kCFURLPOSIXPathStyle, false), NULL);
            CGImageRef im = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
            CHECK(im && CGImageGetBitsPerComponent(im) == 16 && CGImageGetWidth(im) == W,
                  "%s: ImageIO does not read it as a 16-bit picture %u wide", w[i].name, W);
            if (im) CGImageRelease(im);
            if (src) CFRelease(src);
            continue;
        }

        unsigned iw, ih;
        uint8_t *io = imageio_rgba(path_of(w[i].name), &iw, &ih);
        struct rows r = { (uint8_t *)rows8, W, H, 8, pitch8 };

        CHECK(io != NULL && iw == W && ih == H, "%s: ImageIO cannot read it back", w[i].name);
        if (io && iw == W && ih == H) {
            int worst = close_to(w[i].name, io, &r, w[i].tol);
            printf("  %s: written in %zu pieces, ImageIO reads it back %d steps at most away\n",
                   w[i].name, s.pieces, worst);
        }
        free(io);
    }

    free(rows8);
    free(rows16);
}

/* ---- PNGs turned ---- */

/* A PNG as libpng holds it, its samples a byte each at the least. */
struct raw {
    png_structp png;
    png_infop info;
    png_uint_32 w, h;
    int depth, colour;
    unsigned px;
    uint8_t *p;
};

static struct raw raw_png(const char *name)
{
    struct raw r = { 0 };
    FILE *f = fopen(path_of(name), "rb");

    r.png = png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    r.info = png_create_info_struct(r.png);
    if (f == NULL || setjmp(png_jmpbuf(r.png))) {
        printf("FAIL: libpng cannot read %s\n", name);
        exit(1);
    }
    png_init_io(r.png, f);
    png_set_keep_unknown_chunks(r.png, PNG_HANDLE_CHUNK_ALWAYS, NULL, 0);
    png_set_packing(r.png);
    png_read_png(r.png, r.info, PNG_TRANSFORM_PACKING, NULL);
    fclose(f);
    png_get_IHDR(r.png, r.info, &r.w, &r.h, &r.depth, &r.colour, NULL, NULL, NULL);
    r.px = png_get_channels(r.png, r.info) * (r.depth == 16 ? 2u : 1u);
    r.p = malloc((size_t)r.w * r.h * r.px);
    for (png_uint_32 y = 0; y < r.h; y++) {
        memcpy(r.p + (size_t)y * r.w * r.px, png_get_rows(r.png, r.info)[y], (size_t)r.w * r.px);
    }
    return r;
}

static void raw_free(struct raw *r)
{
    free(r->p);
    png_destroy_read_struct(&r->png, &r->info, NULL);
}

static int turn_file(const char *from, const char *to, unsigned orientation, const char **why)
{
    size_t n;
    uint8_t *b = slurp(path_of(from), &n);
    struct sink_file s = { fopen(path_of(to), "wb"), 0 };
    int got = picture_turn(b, n, orientation, &(struct picture_io){ &s, to_file }, why);

    fclose(s.f);
    free(b);
    return got;
}

/* Samples of `b` that are not where EXIF's table for `orientation` puts `a`'s. */
static unsigned misplaced(const struct raw *a, const struct raw *b, unsigned orientation)
{
    unsigned wrong = 0;

    for (unsigned y = 0; y < a->h; y++) {
        for (unsigned x = 0; x < a->w; x++) {
            unsigned r = a->w - 1 - x, d = a->h - 1 - y;
            unsigned to[9][2] = { { 0, 0 }, { x, y }, { r, y }, { r, d }, { x, d },
                                  { y, x }, { d, x }, { d, r }, { y, r } };
            const uint8_t *q = b->p + ((size_t)to[orientation][1] * b->w + to[orientation][0]) * b->px;

            wrong += memcmp(a->p + ((size_t)y * a->w + x) * a->px, q, a->px) != 0;
        }
    }
    return wrong;
}

/* A PNG with what a camera or a person can leave in one: a palette or grey at
 * `depth` bits, interlaced, sizes, text, and a chunk nobody knows. */
static void odd_png(const char *name, int colour, int depth, const char *chunk)
{
    FILE *f = fopen(path_of(name), "wb");
    png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    png_infop info = png_create_info_struct(png);
    png_color palette[16];
    png_byte clear[3] = { 0, 90, 200 };
    png_text text = { .compression = PNG_TEXT_COMPRESSION_NONE, .key = "Title", .text = "The harbour" };
    png_unknown_chunk extra = { .data = (png_byte *)"12345678", .size = 8, .location = PNG_HAVE_IHDR };
    png_byte row[W];

    if (setjmp(png_jmpbuf(png))) {
        printf("FAIL: libpng cannot write %s\n", name);
        exit(1);
    }
    for (int i = 0; i < 16; i++) palette[i] = (png_color){ (png_byte)(i * 16), (png_byte)(255 - i * 9), 77 };
    memcpy(extra.name, chunk, 5);
    png_init_io(png, f);
    png_set_IHDR(png, info, W, H, depth, colour, PNG_INTERLACE_ADAM7, 0, 0);
    if (colour == PNG_COLOR_TYPE_PALETTE) {
        png_set_PLTE(png, info, palette, 1 << depth);
        png_set_tRNS(png, info, clear, 3, NULL);
    }
    png_set_pHYs(png, info, 3000, 2000, PNG_RESOLUTION_METER);
    png_set_text(png, info, &text, 1);
    png_set_keep_unknown_chunks(png, PNG_HANDLE_CHUNK_ALWAYS, NULL, 0);
    png_set_unknown_chunks(png, info, &extra, 1);
    png_write_info(png, info);
    png_set_packing(png);
    for (int pass = png_set_interlace_handling(png); pass > 0; pass--) {
        for (int y = 0; y < H; y++) {
            for (int x = 0; x < W; x++) row[x] = (png_byte)((x * 5 + y * 3 + x * y) & ((1 << depth) - 1));
            png_write_row(png, row);
        }
    }
    png_write_end(png, info);
    png_destroy_write_struct(&png, &info);
    fclose(f);
}

/* The kind `crop_file` asks for, 0 the file's own, and how it develops. */
static struct picture_finish crop_as;
static const struct gfx_develop *crop_develop;

/* `from` cropped to `t` by the kit. */
static int crop_file(const char *from, const char *to, const struct picture_frame *f, unsigned w, unsigned h,
                     const char **why)
{
    size_t n;
    uint8_t *b = slurp(path_of(from), &n);
    struct sink_file s = { fopen(path_of(to), "wb"), 0 };
    int got = picture_crop(b, n, f, w, h, crop_develop, &crop_as, &(struct picture_io){ &s, to_file }, why);

    fclose(s.f);
    free(b);
    return got;
}

/*
 * A frame 31 by 22 at 13, 9 of each kind of picture, turned each of the
 * eight ways: its pixels are the picture's, to the bit where the kind loses
 * nothing. Read from one column along, they must not be.
 */
static void crop_checks(void)
{
    static const struct { const char *name; unsigned depth, tol; int kind; } from[] = {
        { "plain.png", 8, 0, PICTURE_PNG }, { "alpha.png", 8, 0, PICTURE_PNG },
        { "wide.png", 16, 0, PICTURE_PNG }, { "wide-alpha.png", 16, 0, PICTURE_PNG },
        { "turned.png", 8, 0, PICTURE_PNG }, { "plain.gif", 8, 0, PICTURE_PNG },
        { "out.webp", 8, 0, PICTURE_WEBP }, { "plain.jpg", 8, 9, PICTURE_JPEG },
        { "turned.jpg", 8, 9, PICTURE_JPEG },
    };
    const char *why = NULL;

    for (size_t i = 0; i < sizeof from / sizeof from[0]; i++) {
        struct rows a, b;
        struct picture_facts fa, fb;

        if (decode(from[i].name, from[i].depth, &a, &fa) != PICTURE_OK) {
            CHECK(0, "%s did not decode", from[i].name);
            continue;
        }

        for (unsigned o = 1; o <= 8; o++) {
            double uw = o >= 5 ? H : W, uh = o >= 5 ? W : H;
            struct picture_frame f = { o, 0, 13 + 31 / 2.0 - uw / 2, 9 + 22 / 2.0 - uh / 2 };
            int got = crop_file(from[i].name, "crop.out", &f, 31, 22, &why);

            CHECK(got == PICTURE_OK, "%s was not cropped: %s", from[i].name, why ? why : "?");
            if (got != PICTURE_OK || decode("crop.out", from[i].depth, &b, &fb) != PICTURE_OK) continue;
            CHECK(b.w == 31 && b.h == 22 && fb.kind == from[i].kind && fb.orientation == 1
                  && (from[i].depth == 8 || fb.depth == 16) && fb.alpha == (fa.alpha && fb.kind != PICTURE_JPEG),
                  "%s cropped is %ux%u, kind %d, orientation %u, %u bits", from[i].name, b.w, b.h, fb.kind,
                  fb.orientation, fb.depth);

            unsigned worst = 0, beside = 0;

            for (unsigned y = 0; y < 22 && b.w == 31 && b.h == 22; y++) {
                for (unsigned x = 0; x < 31; x++) {
                    int R = W - 1, B = H - 1, X = (int)x + 13, Y = (int)y + 9;
                    int at[9][2] = { { 0, 0 }, { X, Y }, { R - X, Y }, { R - X, B - Y }, { X, B - Y },
                                     { Y, X }, { Y, B - X }, { R - Y, B - X }, { R - Y, X } };
                    unsigned want[4], next[4], is[4];

                    if (from[i].depth == 16) {
                        px16(&a, (unsigned)at[o][0], (unsigned)at[o][1], want);
                        px16(&a, (unsigned)at[o][0] - 1, (unsigned)at[o][1], next);
                        px16(&b, x, y, is);
                    } else {
                        px8(&a, (unsigned)at[o][0], (unsigned)at[o][1], want);
                        px8(&a, (unsigned)at[o][0] - 1, (unsigned)at[o][1], next);
                        px8(&b, x, y, is);
                    }
                    for (int c = 0; c < 4; c++) {
                        unsigned d = (unsigned)abs((int)is[c] - (int)want[c]);
                        unsigned e = (unsigned)abs((int)is[c] - (int)next[c]);

                        worst = d > worst ? d : worst;
                        beside = e > beside ? e : beside;
                    }
                }
            }
            CHECK(worst <= from[i].tol, "%s turned to %u and cropped: %u steps out", from[i].name, o, worst);
            CHECK(from[i].tol || beside > 0, "control: %s one column along passed", from[i].name);
            free(b.p);
        }
        free(a.p);
    }

    struct picture_frame f = { 1, 3, 0, 0 };

    CHECK(crop_file("plain.png", "crop.out", &f, W + 1, 5, &why) == PICTURE_REFUSED,
          "a frame wider than its picture was cut");
    CHECK(crop_file("plain.png", "crop.out", &f, 0, 5, &why) == PICTURE_REFUSED, "a frame of nothing was cut");

    /* As another kind, with white behind what a JPEG cannot show through. */
    static const int kinds[] = { PICTURE_PNG, PICTURE_WEBP, PICTURE_JPEG };
    struct picture_frame whole = { 1, 0, 0, 0 };
    struct rows a, b;
    struct picture_facts fa, fb;

    CHECK(decode("alpha.png", 8, &a, &fa) == PICTURE_OK, "alpha.png did not decode");

    for (int k = 0; k < 3; k++) {
        crop_as.kind = kinds[k];
        CHECK(crop_file("alpha.png", "crop.out", &whole, W, H, &why) == PICTURE_OK
              && decode("crop.out", 8, &b, &fb) == PICTURE_OK, "alpha.png as kind %d: %s", kinds[k], why);
        CHECK(fb.kind == kinds[k] && fb.alpha == (kinds[k] != PICTURE_JPEG), "it is kind %d, alpha %d", fb.kind,
              fb.alpha);

        double off = 0;

        for (unsigned y = 0; y < H; y++) {
            for (unsigned x = 0; x < W; x++) {
                unsigned p[4], q[4];

                px8(&a, x, y, p);
                px8(&b, x, y, q);
                for (int c = 0; c < 3; c++) {
                    double want = p[c] * p[3] / 255.0 + 255 - p[3], is = q[c] * q[3] / 255.0 + 255 - q[3];

                    off += fabs(want - is);
                }
            }
        }
        off /= 3.0 * W * H;
        CHECK(off < 6, "alpha.png as kind %d is %.2f steps out on white", kinds[k], off);
        free(b.p);
    }
    crop_as.kind = 0;
    free(a.p);
}

/* A frame developed as it is cut is the cut developed afterwards. */
static void develop_checks(void)
{
    static const struct { const char *name; unsigned depth, tol; } from[] = {
        { "plain.png", 8, 0 }, { "alpha.png", 8, 0 }, { "wide-alpha.png", 16, 0 }, { "plain.jpg", 8, 9 },
    };
    struct picture_frame f = { 6, 0, 0, 0 };
    struct gfx_develop d;

    gfx_develop_identity(&d);
    d.exposure = 0.4f;
    d.saturation = -0.3f;
    d.sharpness = 0.5f;
    d.vignette = 0.6f;

    for (int i = 0; i < 4; i++) {
        struct rows a, b;
        struct picture_facts fa, fb;
        const char *why = NULL;
        unsigned worst = 0, moved = 0;

        crop_develop = NULL;
        int got = crop_file(from[i].name, "crop.out", &f, 30, 20, &why);

        got = got ? got : decode("crop.out", from[i].depth, &a, &fa);
        crop_develop = &d;
        got = got ? got : crop_file(from[i].name, "crop.out", &f, 30, 20, &why);
        got = got ? got : decode("crop.out", from[i].depth, &b, &fb);
        CHECK(got == PICTURE_OK, "%s was not developed: %s", from[i].name, why ? why : "?");
        if (got) continue;

        size_t bytes = a.pitch * a.h, row = (size_t)a.w * a.depth / 2;
        uint8_t *was = malloc(bytes);

        memcpy(was, a.p, bytes);
        gfx_develop(&d, a.p, a.depth, a.pitch, a.p, a.pitch, a.w, a.h, 1, NULL);

        for (size_t k = 0; k < bytes; k += a.depth / 8) {
            if (k % a.pitch >= row) continue;

            int x = a.depth == 16 ? *(uint16_t *)((uint8_t *)a.p + k) : ((uint8_t *)a.p)[k];
            int y = b.depth == 16 ? *(uint16_t *)((uint8_t *)b.p + k) : ((uint8_t *)b.p)[k];

            worst = (unsigned)abs(x - y) > worst ? (unsigned)abs(x - y) : worst;
            moved += was[k] != ((uint8_t *)b.p)[k];
        }
        CHECK(worst <= from[i].tol && moved > bytes / 8, "%s developed: %u steps out, %u bytes moved",
              from[i].name, worst, moved);
        free(was);
        free(a.p);
        free(b.p);
    }
    crop_develop = NULL;
}

/* The camera's facts in a cropped file, and the new size with them. */
static void crop_facts(const char *from)
{
    size_t n, m;
    uint8_t *b = slurp(from, &n);
    struct sink_file s = { fopen(path_of("crop.jpg"), "wb"), 0 };
    struct picture_frame f = { 1, 0, 0, 0 };
    const char *why = NULL;
    int got = picture_crop(b, n, &f, 20, 10, NULL, &(struct picture_finish){ 0 }, &(struct picture_io){ &s, to_file }, &why);

    fclose(s.f);
    CHECK(got == PICTURE_OK, "%s was not cropped: %s", from, why ? why : "?");

    uint8_t *c = slurp(path_of("crop.jpg"), &m);
    struct gfx_exif was, is;
    int ra = gfx_exif_read(b, n, &was, NULL), rb = gfx_exif_read(c, m, &is, NULL);

    CHECK(ra == GFX_EXIF_FOUND && rb == GFX_EXIF_FOUND && strcmp(was.model, is.model) == 0
          && was.model[0] && strcmp(was.taken, is.taken) == 0 && was.iso == is.iso, "%s: its facts did not go with it",
          from);
    CHECK(is.orientation <= 1 && is.thumb_bytes == 0 && (is.width == 0 || (is.width == 20 && is.height == 10)),
          "%s: orientation %u, a thumbnail of %zu, %ux%u", from, is.orientation, is.thumb_bytes, is.width, is.height);
    if (was.thumb_bytes > 8) {
        CHECK(memmem(c, m, b + was.thumb_at, was.thumb_bytes) == NULL, "%s: the camera's thumbnail is still in it", from);
    }
    free(b);
    free(c);
}

/* The kit's filter summed directly, over premultiplied colour, for one pixel of `a` made `w` by `h`. */
static void scaled(const struct rows *a, unsigned depth, unsigned w, unsigned h, unsigned x, unsigned y, double out[4])
{
    double sx = (double)a->w / w, sy = (double)a->h / h, u = (x + 0.5) * sx - 0.5, v = (y + 0.5) * sy - 0.5;
    double kx = sx > 1 ? sx : 1, ky = sy > 1 ? sy : 1, sum = 0, most = depth == 16 ? 65535 : 255;

    for (int c = 0; c < 4; c++) out[c] = 0;
    for (int j = (int)floor(v - 3 * ky); j <= (int)ceil(v + 3 * ky); j++) {
        for (int i = (int)floor(u - 3 * kx); i <= (int)ceil(u + 3 * kx); i++) {
            double weight = gfx_filter_kernel(GFX_FILTER_LANCZOS3, (i - u) / kx)
                          * gfx_filter_kernel(GFX_FILTER_LANCZOS3, (j - v) / ky);
            unsigned px = i < 0 ? 0 : i >= (int)a->w ? a->w - 1 : (unsigned)i;
            unsigned py = j < 0 ? 0 : j >= (int)a->h ? a->h - 1 : (unsigned)j, p[4];

            if (depth == 16) px16(a, px, py, p); else px8(a, px, py, p);
            for (int c = 0; c < 3; c++) out[c] += weight * p[c] * p[3] / most;
            out[3] += weight * p[3];
            sum += weight;
        }
    }

    out[3] = fmin(most, fmax(0, out[3] / sum));
    for (int c = 0; c < 3; c++) {
        out[c] = out[3] > 0 ? fmin(out[3], fmax(0, out[c] / sum)) * most / out[3] : 0;
    }
}

/* A whole picture written smaller, and the sizes and qualities of its files. */
static void finish_checks(void)
{
    static const struct { const char *name; unsigned depth; } from[] = {
        { "plain.png", 8 }, { "alpha.png", 8 }, { "wide.png", 16 }, { "wide-alpha.png", 16 },
    };
    struct picture_frame f = { 1, 0, 0, 0 };
    const char *why = NULL;

    for (size_t i = 0; i < sizeof from / sizeof from[0]; i++) {
        struct rows a, b;
        struct picture_facts fa, fb;
        unsigned w = W * 2 / 5, h = H * 2 / 5;
        double worst = 0, beside = 0;

        crop_as = (struct picture_finish){ .w = w, .h = h };
        int got = crop_file(from[i].name, "small.out", &f, W, H, &why);

        CHECK(got == PICTURE_OK, "%s was not made smaller: %s", from[i].name, why ? why : "?");
        if (got != PICTURE_OK || decode(from[i].name, from[i].depth, &a, &fa) != PICTURE_OK
            || decode("small.out", from[i].depth, &b, &fb) != PICTURE_OK) continue;
        CHECK(b.w == w && b.h == h && fb.alpha == fa.alpha && fb.kind == fa.kind, "%s made %ux%u is %ux%u",
              from[i].name, w, h, b.w, b.h);

        for (unsigned y = 0; y < h && b.w == w && b.h == h; y++) {
            for (unsigned x = 0; x < w; x++) {
                double want[4], next[4], most = from[i].depth == 16 ? 65535 : 255;
                unsigned is[4];

                scaled(&a, from[i].depth, w, h, x, y, want);
                scaled(&a, from[i].depth, w, h, x ? x - 1 : 1, y, next);
                if (from[i].depth == 16) px16(&b, x, y, is); else px8(&b, x, y, is);
                for (int c = 0; c < 4; c++) {
                    /* A colour counts for as much as can be seen of it. */
                    double seen = c == 3 ? 1 : want[3] / most;

                    worst = fmax(worst, fabs(is[c] - want[c]) * seen * 255 / most);
                    beside = fmax(beside, fabs(is[c] - next[c]) * seen * 255 / most);
                }
            }
        }
        CHECK(worst <= 1.0, "%s made smaller: %.2f levels out", from[i].name, worst);
        CHECK(beside > 4, "control: %s one pixel along was only %.2f levels out", from[i].name, beside);
        free(a.p);
        free(b.p);
    }

    for (int k = 0; k < 2; k++) {
        size_t n[3];

        for (int q = 0; q < 3; q++) {
            crop_as = (struct picture_finish){ .kind = k ? PICTURE_WEBP : PICTURE_JPEG, .quality = 60 + 17 * q };
            CHECK(crop_file("plain.png", "small.out", &f, W, H, &why) == PICTURE_OK, "quality %d was not written", q);
            free(slurp(path_of("small.out"), &n[q]));
        }
        CHECK(n[0] < n[1] && n[1] < n[2], "qualities 60, 77 and 94 made %zu, %zu and %zu bytes", n[0], n[1], n[2]);
    }
    crop_as = (struct picture_finish){ 0 };
}

/*
 * A photograph with every fact written as each kind, with all of them,
 * without the place and with none, and read back by ImageIO.
 */
static void facts_checks(const char *from, int big)
{
    static const int kinds[] = { PICTURE_JPEG, PICTURE_PNG, PICTURE_WEBP };
    size_t n, exif_n, m;
    uint8_t *b = slurp(from, &n);
    size_t exif = gfx_exif_find(b, n, &exif_n);
    struct gfx_exif was;

    gfx_exif_read(b, n, &was, NULL);
    CHECK(exif && was.has_place, "%s has no place to leave out", from);

    /* The latitude's three rationals, as they lie in the file. */
    uint8_t lat[24];

    for (int i = 0; i < 6; i++) {
        uint32_t v = i & 1 ? was.lat[i / 2].den : was.lat[i / 2].num;

        for (int k = 0; k < 4; k++) lat[4 * i + k] = (uint8_t)(v >> 8 * (big ? 3 - k : k));
    }
    CHECK(memmem(b, n, lat, sizeof lat) != NULL, "%s: the latitude's bytes were not found", from);

    for (int i = 0; i < 9; i++) {
        struct picture_frame f = { 1, 0, 0, 0 };
        struct picture_finish how = { .kind = kinds[i / 3], .facts = i % 3 };
        struct sink_file s = { fopen(path_of("facts.out"), "wb"), 0 };
        const char *why = NULL;
        int got = picture_crop(b, n, &f, 20, 10, NULL, &how, &(struct picture_io){ &s, to_file }, &why);

        fclose(s.f);
        CHECK(got == PICTURE_OK, "%s as kind %d: %s", from, how.kind, why ? why : "?");

        uint8_t *c = slurp(path_of("facts.out"), &m);
        CFDataRef data = CFDataCreate(NULL, c, (CFIndex)m);
        CGImageSourceRef source = CGImageSourceCreateWithData(data, NULL);
        CFDictionaryRef said = source ? CGImageSourceCopyPropertiesAtIndex(source, 0, NULL) : NULL;
        CFDictionaryRef tiff = said ? CFDictionaryGetValue(said, kCGImagePropertyTIFFDictionary) : NULL;
        int camera = tiff && CFDictionaryContainsKey(tiff, kCGImagePropertyTIFFModel);
        int place = said && CFDictionaryContainsKey(said, kCGImagePropertyGPSDictionary);
        struct picture_facts back;

        CHECK(said != NULL, "%s as kind %d: ImageIO cannot read it", from, how.kind);
        CHECK(camera == (how.facts != PICTURE_FACTS_NONE) && place == (how.facts == PICTURE_FACTS_ALL),
              "%s as kind %d, facts %d: ImageIO found camera %d, place %d", from, how.kind, how.facts, camera, place);
        CHECK((memmem(c, m, lat, sizeof lat) != NULL) == (how.facts == PICTURE_FACTS_ALL),
              "%s as kind %d, facts %d: the latitude's bytes", from, how.kind, how.facts);
        CHECK(picture_probe(c, m, &back, NULL) == PICTURE_OK && back.width == 20 && back.height == 10
              && (back.camera.model[0] != 0) == (how.facts != PICTURE_FACTS_NONE),
              "%s as kind %d, facts %d: the kit reads %ux%u, \"%s\"", from, how.kind, how.facts, back.width,
              back.height, back.camera.model);
        if (said) CFRelease(said);
        if (source) CFRelease(source);
        CFRelease(data);
        free(c);
    }
    free(b);
}

static void turn_checks(void)
{
    static const char *const names[] = { "plain.png", "alpha.png", "wide.png", "wide-alpha.png", "p3.png",
                                         "turned.png", "palette.png", "grey1.png", NULL };
    static const unsigned back[9] = { 0, 1, 2, 3, 4, 5, 8, 7, 6 };
    const char *why = NULL;

    odd_png("palette.png", PNG_COLOR_TYPE_PALETTE, 4, "koSm");
    odd_png("grey1.png", PNG_COLOR_TYPE_GRAY, 1, "koSm");
    odd_png("moving.png", PNG_COLOR_TYPE_PALETTE, 4, "acTL");

    for (int i = 0; names[i]; i++) {
        struct raw a = raw_png(names[i]);

        for (unsigned o = 1; o <= 8; o++) {
            if (turn_file(names[i], "t.png", o, &why) != PICTURE_OK) {
                CHECK(0, "%s was not turned to %u: %s", names[i], o, why ? why : "?");
                continue;
            }

            struct raw b = raw_png("t.png");

            CHECK(b.w == (o >= 5 ? a.h : a.w) && b.h == (o >= 5 ? a.w : a.h) && b.depth == a.depth
                  && b.colour == a.colour, "%s turned to %u is %ux%u, %d bits, colour %d", names[i], o,
                  (unsigned)b.w, (unsigned)b.h, b.depth, b.colour);
            if (b.w == (o >= 5 ? a.h : a.w) && b.px == a.px) {
                CHECK(misplaced(&a, &b, o) == 0, "%s turned to %u: %u samples out of place", names[i], o,
                      misplaced(&a, &b, o));
                if (o == 6 && i == 0) {
                    CHECK(misplaced(&a, &b, 8) > 1000, "control: a turn the other way passed");
                }
            }

            /* Everything else it said. */
            png_uint_32 kinds = PNG_INFO_PLTE | PNG_INFO_tRNS | PNG_INFO_iCCP | PNG_INFO_sRGB
                              | PNG_INFO_gAMA | PNG_INFO_pHYs | PNG_INFO_eXIf | PNG_INFO_sBIT;

            CHECK(png_get_valid(a.png, a.info, kinds) == png_get_valid(b.png, b.info, kinds),
                  "%s turned to %u: its chunks are %x, from %x", names[i], o,
                  (unsigned)png_get_valid(b.png, b.info, kinds), (unsigned)png_get_valid(a.png, a.info, kinds));

            png_charp nm;
            int comp, unit, texts;
            png_bytep ia = NULL, ib = NULL;
            png_uint_32 na = 0, nb = 0, ax = 0, ay = 0, bx = 0, by = 0;
            png_textp t;
            png_unknown_chunkp u;

            png_get_iCCP(a.png, a.info, &nm, &comp, &ia, &na);
            png_get_iCCP(b.png, b.info, &nm, &comp, &ib, &nb);
            CHECK(na == nb && (na == 0 || memcmp(ia, ib, na) == 0), "%s: the profile changed", names[i]);
            png_get_pHYs(a.png, a.info, &ax, &ay, &unit);
            png_get_pHYs(b.png, b.info, &bx, &by, &unit);
            CHECK(o >= 5 ? (ax == by && ay == bx) : (ax == bx && ay == by), "%s to %u: pHYs", names[i], o);

            if (names[i][0] == 'g' || names[i][1] == 'a') {
                CHECK(png_get_text(b.png, b.info, &t, &texts) == 1 && strcmp(t->text, "The harbour") == 0,
                      "%s: its text is lost", names[i]);
                CHECK(png_get_unknown_chunks(b.png, b.info, &u) == 1 && memcmp(u->data, "12345678", 8) == 0,
                      "%s: a chunk nobody knows is lost", names[i]);
            }

            size_t n;
            uint8_t *bytes = slurp(path_of("t.png"), &n);
            struct picture_facts f;

            CHECK(picture_probe(bytes, n, &f, NULL) == PICTURE_OK && f.orientation == 1,
                  "%s turned to %u still says orientation %u", names[i], o, f.orientation);
            free(bytes);
            raw_free(&b);

            if (turn_file("t.png", "tt.png", back[o], &why) == PICTURE_OK) {
                struct raw c = raw_png("tt.png");

                CHECK(c.w == a.w && c.px == a.px && misplaced(&a, &c, 1) == 0,
                      "%s turned to %u and back is not what it was", names[i], o);
                raw_free(&c);
            } else {
                CHECK(0, "%s was not turned back from %u", names[i], o);
            }
        }
        raw_free(&a);
    }

    CHECK(turn_file("moving.png", "t.png", 6, &why) == PICTURE_REFUSED, "an animated PNG was turned");
    CHECK(turn_file("plain.jpg", "t.png", 6, &why) == PICTURE_REFUSED, "a JPEG was turned as a PNG");

    /* Cut short or damaged: refused or turned, and never past its rows. */
    size_t n;
    uint8_t *b = slurp(path_of("palette.png"), &n), *copy = malloc(n);
    struct sink_file s = { fopen("/dev/null", "wb"), 0 };
    struct picture_io io = { &s, to_file };

    for (size_t cut = 0; cut < n; cut += 7) {
        memcpy(copy, b, n);
        CHECK(cut + 12 >= n || picture_turn(copy, cut, 6, &io, &why) != PICTURE_OK, "cut at %zu, turned", cut);
        copy[cut] ^= 0xa5;
        picture_turn(copy, n, 6, &io, &why);
    }
    fclose(s.f);
    free(copy);
    free(b);
}

/* ---- hostile files ---- */

static void hostile(const char *name)
{
    size_t n;
    uint8_t *b = slurp(path_of(name), &n);
    uint8_t *copy = malloc(n);
    int crashed_not = 1;

    for (size_t cut = 0; cut < n; cut += 97) {
        struct rows r;
        struct picture_decode_options how = { 8, 0, 0 };
        const char *why = NULL;

        memset(&r, 0, sizeof r);
        int got = picture_decode(b, cut, &how, room, &r, NULL, &why);
        if (got == PICTURE_OK && (r.w > 4 * W || r.h > 4 * W)) crashed_not = 0;
        free(r.p);
    }

    for (size_t at = 0; at < n; at += 13) {
        struct rows r;
        struct picture_decode_options how = { 8, 0, 0 };
        const char *why = NULL;

        memcpy(copy, b, n);
        copy[at] ^= 0xa5;
        memset(&r, 0, sizeof r);
        int got = picture_decode(copy, n, &how, room, &r, NULL, &why);
        if (got == PICTURE_OK && (r.w > 65536 || r.h > 65536)) crashed_not = 0;
        free(r.p);
    }

    CHECK(crashed_not, "%s: a damaged copy decoded to a size it never had", name);
    free(copy);
    free(b);
}

/*
 * **What the guest is held to** (`tools/run_picture.py`): `digests.txt`
 * beside the pictures, a line each - name, width, height, depth and the
 * decoded pixels' `picture_digest` - for the same files decoded inside
 * Kosmos by `pic:digest()`. One AVIF of libavif's is copied in beside them.
 */
static void digests(const char *avif_dir)
{
    static const struct { const char *name; unsigned depth; } list[] = {
        { "plain.png", 8 }, { "alpha.png", 8 }, { "wide.png", 16 }, { "wide-alpha.png", 16 },
        { "p3.png", 8 }, { "plain.jpg", 8 }, { "turned.jpg", 8 }, { "turned.png", 8 },
        { "plain.tif", 8 }, { "wide.tif", 16 }, { "turned.tif", 8 }, { "plain.bmp", 8 },
        { "one.bmp", 8 }, { "rle8.bmp", 8 }, { "sixteen.bmp", 8 }, { "plain.gif", 8 },
        { "out.webp", 8 }, { "outlossy.webp", 8 }, { "out.jpg", 8 }, { "colors.avif", 8 },
        { NULL, 0 },
    };
    char from[1024];
    size_t n;
    uint8_t *b;
    FILE *out = fopen(path_of("digests.txt"), "w");

    snprintf(from, sizeof from, "%s/colors_sdr_srgb.avif", avif_dir);
    if (access(from, R_OK) == 0) {
        b = slurp(from, &n);
        spill(path_of("colors.avif"), b, n);
        free(b);
    }

    CHECK(out != NULL, "digests.txt could not be written");
    if (out == NULL) return;

    for (int i = 0; list[i].name; i++) {
        struct rows r;
        struct picture_facts f;

        if (access(path_of(list[i].name), R_OK) != 0) continue;
        if (decode(list[i].name, list[i].depth, &r, &f) != PICTURE_OK) {
            CHECK(0, "%s: no digest, it did not decode", list[i].name);
            continue;
        }

        fprintf(out, "%s %u %u %u %016llx\n", list[i].name, r.w, r.h, r.depth,
                (unsigned long long)picture_digest(r.p, r.w, r.h, r.depth, r.pitch));
        free(r.p);
    }

    fclose(out);
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "usage: test_picture DIR [ignore-orientation] [AVIF-DIR]\n");
        return 2;
    }

    dir = argv[1];
    mkdir(dir, 0755);
    const char *avif_dir = "build/upstream/libavif/tests/data";
    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "ignore-orientation") == 0) control_ignore = 1;
        else avif_dir = argv[i];
    }

    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    CGImageRef opaque = image8(0, srgb), alpha = image8(1, srgb), inp3 = image8(0, p3);
    CGImageRef wide = image16(0), wide_alpha = image16(1);

    write_image(opaque, "plain.png", CFSTR("public.png"), 0);
    write_image(alpha, "alpha.png", CFSTR("public.png"), 0);
    write_image(wide, "wide.png", CFSTR("public.png"), 0);
    write_image(wide_alpha, "wide-alpha.png", CFSTR("public.png"), 0);
    write_image(inp3, "p3.png", CFSTR("public.png"), 0);
    write_image(opaque, "plain.jpg", CFSTR("public.jpeg"), 0);
    write_image(opaque, "plain.tif", CFSTR("public.tiff"), 0);
    write_image(wide, "wide.tif", CFSTR("public.tiff"), 0);
    write_image(opaque, "plain.bmp", CFSTR("com.microsoft.bmp"), 0);
    write_image(opaque, "plain.gif", CFSTR("com.compuserve.gif"), 0);

    /* A quarter turned: the gradient stored as a camera held upright on its
     * side stores it - the picture turned anticlockwise - with Orientation 6. */
    {
        uint8_t *b = malloc((size_t)W * H * 4);
        /* Stored H wide and W tall, pixel (sx, sy) the gradient's own
         * (sx, sy); upright (x, y) is then stored (y, W - 1 - x), which is
         * what lossless() holds a turn of 6 to. */
        for (unsigned sy = 0; sy < W; sy++) {
            for (unsigned sx = 0; sx < H; sx++) {
                unsigned v[4];

                known(sx, sy, 0, v);
                for (int c = 0; c < 4; c++) b[((size_t)sy * H + sx) * 4 + c] = (uint8_t)v[c];
            }
        }
        CFDataRef data = CFDataCreate(NULL, b, (CFIndex)W * H * 4);
        CGDataProviderRef dp = CGDataProviderCreateWithCFData(data);
        CGImageRef turned = CGImageCreate(H, W, 8, 32, H * 4, srgb,
                                          kCGImageAlphaNoneSkipLast, dp, NULL, false,
                                          kCGRenderingIntentDefault);
        write_image(turned, "turned.jpg", CFSTR("public.jpeg"), 6);
        write_image(turned, "turned.tif", CFSTR("public.tiff"), 6);
        write_image(turned, "turned.png", CFSTR("public.png"), 6);
        CGImageRelease(turned);
        CGDataProviderRelease(dp);
        CFRelease(data);
        free(b);
    }

    /* Lossless, to the word. */
    lossless("plain.png", 8, 0, 0, 0);
    lossless("plain.png", 16, 0, 0, 0);
    lossless("alpha.png", 8, 1, 0, 0);
    lossless("wide.png", 16, 0, 1, 0);
    lossless("wide.png", 8, 0, 1, 0);
    lossless("wide-alpha.png", 16, 1, 1, 0);
    lossless("plain.tif", 8, 0, 0, 0);
    lossless("wide.tif", 16, 0, 1, 0);
    lossless("plain.bmp", 8, 0, 0, 0);
    /* A GIF holds 256 colours, so ImageIO wrote the gradient dithered: the
     * kit's decode is held to ImageIO's decode of the same file, which
     * must agree to the step - a palette leaves no room for an opinion. */
    {
        struct rows r;
        struct picture_facts f;
        unsigned iw, ih;
        uint8_t *io = imageio_rgba(path_of("plain.gif"), &iw, &ih);

        if (decode("plain.gif", 8, &r, &f) == PICTURE_OK && io && iw == r.w && ih == r.h) {
            close_to("plain.gif", io, &r, 0);
            free(r.p);
        } else {
            CHECK(0, "plain.gif did not decode, or ImageIO could not read it");
        }
        free(io);
    }

    /* Upright, by EXIF (PNG's eXIf) and by TIFF's own tag. */
    lossless("turned.tif", 8, 0, 0, control_ignore ? 0 : 6);
    {
        struct rows r;
        struct picture_facts f;
        if (decode("turned.png", 8, &r, &f) == PICTURE_OK) {
            /* ImageIO writes a PNG's orientation only in its eXIf chunk -
             * when it writes it at all; whichever it did, the kit agrees. */
            if (f.orientation == 6 || control_ignore) {
                free(r.p);
                lossless("turned.png", 8, 0, 0, control_ignore ? 0 : 6);
            } else {
                printf("  turned.png: ImageIO wrote no orientation; left out\n");
                free(r.p);
            }
        }
    }

    bmp_checks();
    jpeg_checks();
    colour_checks();
    avif_checks(avif_dir);
    writer_checks();
    turn_checks();
    crop_checks();
    develop_checks();
    crop_facts("build/host/exif/full-ii.jpg");
    crop_facts("build/host/exif/full-mm.jpg");
    finish_checks();
    facts_checks("build/host/exif/full-ii.jpg", 0);
    facts_checks("build/host/exif/full-mm.jpg", 1);

    /* The WebPs written above, read back by the kit. */
    lossless("out.webp", 8, 0, 0, 0);

    /* Probing says what decoding says, without the pixels. */
    {
        size_t n;
        uint8_t *b = slurp(path_of("turned.jpg"), &n);
        struct picture_facts f;
        CHECK(picture_probe(b, n, &f, NULL) == PICTURE_OK && f.kind == PICTURE_JPEG
              && f.width == W && f.height == H && f.orientation == 6,
              "turned.jpg probed as kind %d, %ux%u, orientation %u", f.kind, f.width, f.height,
              f.orientation);
        free(b);
    }

    static const char *const damaged[] = {
        "plain.png", "wide.png", "plain.jpg", "plain.tif", "plain.bmp", "rle8.bmp",
        "plain.gif", "out.webp", "outlossy.webp", NULL,
    };
    for (int i = 0; damaged[i]; i++) hostile(damaged[i]);

    if (!control_ignore) digests(avif_dir);

    CGImageRelease(opaque);
    CGImageRelease(alpha);
    CGImageRelease(inp3);
    CGImageRelease(wide);
    CGImageRelease(wide_alpha);
    CGColorSpaceRelease(srgb);
    CGColorSpaceRelease(p3);

    printf("test_picture: %d checks, %d failed%s\n", checks, failures,
           control_ignore ? " (orientation ignored: the control)" : "");
    return failures ? 1 : 0;
}

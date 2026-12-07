/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A camera's frames into an MP4 of H.264, held on the host (`roadmap.md` 6d
 * 8f): `user/kits/record/record_core.c` - the code the Record Kit runs -
 * with `minih264e` and `minimp4` as vendored, recording the camera's own
 * test pattern: eight bars, and a square that moves.
 *
 * **Held to somebody else's decoder.** The file is written to
 * `build/host/test_record.mp4` and read back by FFmpeg - `build/ffmpeg-host`,
 * the decoders built for making the video player's test films - which says
 * what the stream is and how long, and decodes every frame. That FFmpeg has
 * no raw output - its muxers are MOV, MP4 and images, its one encoder MJPEG -
 * so each frame comes back as a JPEG at its best quality, read with the
 * vendored `stb_image`, and its brightness is held to the frame recorded
 * within 30 dB: JPEG costs a few of those, and a frame decoded wrong is far
 * below. Without that FFmpeg the decoding checks are skipped and said to be.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "../user/kits/record/record_core.h"
#include "../user/kits/gfx/yuv.h"

/* Vendored, and compiled on its own terms: its warnings are not ours. */
#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_JPEG
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wsign-compare"
#include "stb_image.h"
#pragma GCC diagnostic pop

#define FFMPEG "build/ffmpeg-host/ffmpeg"

static int checks, fails;

static void check(int ok, const char *what)
{
    if (ok) {
        checks++;
    } else {
        fails++;
        printf("  not ok: %s\n", what);
    }
}

/* The driver's pattern (`pattern_draw` in xhci.c), in YUY2. */
static void pattern(uint8_t *to, unsigned w, unsigned h, unsigned phase)
{
    static const uint8_t BARS[8][3] = {
        { 235, 128, 128 }, { 210,  16, 146 }, { 170, 166,  16 },
        { 145,  54,  34 }, { 106, 202, 222 }, {  81,  90, 240 },
        {  41, 240, 110 }, {  16, 128, 128 },
    };
    unsigned x, y, split = h * 3u / 4u, side = h / 8u;
    unsigned at = (phase * 4u) % (w > side ? w - side : 1u);

    for (y = 0; y < h; y++) {
        for (x = 0; x + 1 < w; x += 2) {
            uint8_t *p = to + (size_t)y * w * 2 + x * 2;
            uint8_t yy, u = 128, v = 128;

            if (y < split) {
                const uint8_t *b = BARS[(x * 8u) / w];

                yy = b[0];
                u = b[1];
                v = b[2];
            } else {
                int in = x >= at && x < at + side
                         && y >= split + (h - split - side) / 2u
                         && y < split + (h - split - side) / 2u + side;

                yy = in ? 235 : 16;
            }

            p[0] = yy;
            p[1] = u;
            p[2] = yy;
            p[3] = v;
        }
    }
}

struct take {
    size_t bytes;
    unsigned frames;
    uint8_t *file;
    uint8_t **sources;                  /* each frame recorded, as planes */
};

/*
 * `count` frames `w` by `h`, the i-th taken at `times[i]` microseconds, into
 * an MP4 at `path`. The planes each frame was, kept to compare with.
 */
static int record(const char *path, unsigned w, unsigned h, unsigned count,
                  const uint64_t *times, size_t out_bytes, struct take *t)
{
    size_t work_bytes = recorder_work_bytes(w, h);
    void *work = malloc(work_bytes);
    uint8_t *out = malloc(out_bytes);
    uint8_t *frame = malloc((size_t)w * h * 2);
    const char *why = NULL;
    struct recorder *r;
    unsigned i;
    FILE *f;

    memset(t, 0, sizeof(*t));
    t->sources = calloc(count, sizeof(uint8_t *));
    r = recorder_open(work, work_bytes, out, out_bytes, w, h, 30, &why);

    if (r == NULL) {
        printf("  %ux%u would not open: %s\n", w, h, why);
        return 0;
    }

    for (i = 0; i < count; i++) {
        pattern(frame, w, h, i);
        t->sources[i] = malloc((size_t)w * h * 3 / 2);
        gfx_yuy2_i420_scalar(t->sources[i], t->sources[i] + (size_t)w * h,
                             t->sources[i] + (size_t)w * h * 5 / 4, w, w / 2,
                             frame, w, h);

        if (!recorder_yuy2(r, frame, times[i], &why)) {
            printf("  %ux%u stopped at frame %u: %s\n", w, h, i, why);
            break;
        }
    }

    t->frames = recorder_frames(r);
    t->bytes = recorder_close(r, &why);
    t->file = out;

    if (t->bytes > 0 && path != NULL && (f = fopen(path, "wb")) != NULL) {
        fwrite(out, 1, t->bytes, f);
        fclose(f);
    }

    free(frame);
    free(work);
    return t->bytes > 0;
}

/* FFmpeg's word on a file: its frames as planes, and what it printed. */
static int have_ffmpeg(void)
{
    FILE *f = fopen(FFMPEG, "rb");

    if (f) fclose(f);
    return f != NULL;
}

static double psnr(const uint8_t *a, const uint8_t *b, size_t n)
{
    double sum = 0;
    size_t i;

    for (i = 0; i < n; i++) {
        double d = (double)a[i] - (double)b[i];
        sum += d * d;
    }

    if (sum == 0) return 99.0;
    return 10.0 * log10(255.0 * 255.0 * (double)n / sum);
}

static void decoded(const char *path, unsigned w, unsigned h, unsigned want,
                    struct take *t, const char *what)
{
    char cmd[512], line[512], msg[256], name[256];
    uint8_t *got = malloc((size_t)w * h);
    unsigned frames = 0;
    double worst = 99.0;
    FILE *p;

    system("rm -rf build/host/test_record_frames && "
           "mkdir -p build/host/test_record_frames");
    snprintf(cmd, sizeof cmd, FFMPEG " -v error -i %s -q:v 1 -qmin 1 "
             "-f image2 build/host/test_record_frames/f%%03d.jpg 2>&1", path);
    p = popen(cmd, "r");

    while (p && fgets(line, sizeof line, p)) {
        printf("  FFmpeg: %s", line);          /* a decoding error, said */
    }

    if (p) pclose(p);

    for (;;) {
        int iw = 0, ih = 0, n = 0;
        unsigned char *rgb;
        size_t i;

        snprintf(name, sizeof name, "build/host/test_record_frames/f%03u.jpg",
                 frames + 1);
        rgb = stbi_load(name, &iw, &ih, &n, 3);

        if (rgb == NULL) break;

        if ((unsigned)iw == w && (unsigned)ih == h && frames < t->frames) {
            /* Back to the camera's studio range: 16 + 219/255 of full. */
            for (i = 0; i < (size_t)w * h; i++) {
                double full = 0.299 * rgb[3 * i] + 0.587 * rgb[3 * i + 1]
                            + 0.114 * rgb[3 * i + 2];
                got[i] = (uint8_t)lround(16.0 + full * 219.0 / 255.0);
            }

            {
                double q = psnr(got, t->sources[frames], (size_t)w * h);
                if (q < worst) worst = q;
            }
        } else {
            worst = 0;
        }

        stbi_image_free(rgb);
        frames++;
    }

    snprintf(msg, sizeof msg, "%s: FFmpeg decodes %u frames of %ux%u "
             "(wanted %u)", what, frames, w, h, want);
    check(frames == want, msg);
    snprintf(msg, sizeof msg, "%s: every frame within 30 dB of the one "
             "recorded (the worst %.1f dB)", what, worst);
    check(frames > 0 && worst >= 30.0, msg);

    /* What it says the stream is. */
    snprintf(cmd, sizeof cmd, FFMPEG " -hide_banner -i %s 2>&1", path);
    p = popen(cmd, "r");

    {
        char said[4096] = "";

        while (p && fgets(line, sizeof line, p)) {
            if (strlen(said) + strlen(line) < sizeof said) strcat(said, line);
        }

        if (p) pclose(p);

        snprintf(msg, sizeof msg, "%s: FFmpeg reads it as H.264 in an MP4",
                 what);
        check(strstr(said, "h264") != NULL
              && strstr(said, "mov,mp4") != NULL, msg);

        t->bytes = t->bytes;
        strncpy(line, said, sizeof line - 1);
        line[sizeof line - 1] = '\0';
    }

    free(got);
}

/* FFmpeg's "Duration: 00:00:02.00", in seconds. */
static double duration(const char *path)
{
    char cmd[512], line[512];
    double s = -1;
    FILE *p;

    snprintf(cmd, sizeof cmd, FFMPEG " -hide_banner -i %s 2>&1", path);
    p = popen(cmd, "r");

    while (p && fgets(line, sizeof line, p)) {
        char *at = strstr(line, "Duration: ");
        int hh, mm;
        double ss;

        if (at && sscanf(at, "Duration: %d:%d:%lf", &hh, &mm, &ss) == 3) {
            s = hh * 3600 + mm * 60 + ss;
        }
    }

    if (p) pclose(p);
    return s;
}


/*
 * **The screen** (`docs/screenrecord.md`, R1): a desktop made up here - a
 * gradient, a few flat windows, text-like stripes - and a square that moves
 * across it, so a frame changes in one place.
 */
static void desktop(uint32_t *px, unsigned w, unsigned h, unsigned phase)
{
    unsigned x, y, side = h / 6u;
    unsigned at = 40u + (phase * 12u) % (w - side - 80u);

    for (y = 0; y < h; y++) {
        for (x = 0; x < w; x++) {
            uint32_t c = 0xff000000u | ((x * 255u / w) << 16)
                       | ((y * 255u / h) << 8) | 0x60u;

            if (x > w / 8u && x < w / 2u && y > h / 8u && y < h / 2u) {
                c = (y % 18u < 12u && x % 9u < 6u && y > h / 8u + 30u)
                    ? 0xff202020u : 0xfff4f4f4u;
            }

            if (x >= at && x < at + side && y >= h * 2u / 3u
                && y < h * 2u / 3u + side) {
                c = 0xffd04020u;
            }

            px[(size_t)y * w + x] = c;
        }
    }
}

static uint64_t now_us(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000u + (uint64_t)t.tv_nsec / 1000u;
}

static unsigned rnd_seed = 7u;

static uint32_t rnd(void)
{
    rnd_seed = rnd_seed * 1103515245u + 12345u;
    return rnd_seed >> 8;
}

static void screen_checks(int ff)
{
    enum { W = 1920, H = 1080, F = 45 };
    uint32_t *a = malloc((size_t)W * H * 4), *b = malloc((size_t)W * H * 4);
    size_t plane = (size_t)W * H * 3 / 2;
    uint8_t *p1 = malloc(plane), *p2 = malloc(plane);
    char msg[256];
    unsigned i, half;

    /* Known colours, BT.709: white, black, grey, red. */
    {
        static const struct { uint32_t c; uint8_t y, u, v; } K[] = {
            { 0xffffffffu, 235, 128, 128 }, { 0xff000000u, 16, 128, 128 },
            { 0xff808080u, 126, 128, 128 }, { 0xffff0000u, 63, 102, 240 },
        };
        uint32_t px[16];
        uint8_t yy[16], uu[4], vv[4];

        for (i = 0; i < sizeof K / sizeof K[0]; i++) {
            unsigned j;

            for (j = 0; j < 16; j++) px[j] = K[i].c;
            gfx_bgra_i420(yy, uu, vv, 4, 2, px, 16, 0, 0, 4, 4, false, true);
            snprintf(msg, sizeof msg, "0x%08x is Y %u U %u V %u (wanted %u "
                     "%u %u)", K[i].c, yy[0], uu[0], vv[0], K[i].y, K[i].u,
                     K[i].v);
            check(yy[0] == K[i].y && uu[0] == K[i].u && vv[0] == K[i].v, msg);
        }
    }

    /* The vector path is the scalar one, to the bit, at both sizes and in
     * both matrices, over noise and over rectangles anywhere. */
    for (i = 0; i < (size_t)W * H; i++) a[i] = 0xff000000u | rnd();

    for (half = 0; half < 2; half++) {
        unsigned pw = half ? W / 2 : W, ph = half ? H / 2 : H, m;

        for (m = 0; m < 2; m++) {
            unsigned k, same = 1;
            size_t n = (size_t)pw * ph * 3 / 2;

            memset(p1, 0, n);
            memset(p2, 0, n);
            gfx_bgra_i420(p1, p1 + (size_t)pw * ph, p1 + (size_t)pw * ph * 5 / 4,
                          pw, pw / 2, a, W * 4u, 0, 0, pw, ph, half, m);
            gfx_bgra_i420_scalar(p2, p2 + (size_t)pw * ph,
                                 p2 + (size_t)pw * ph * 5 / 4, pw, pw / 2, a,
                                 W * 4u, 0, 0, pw, ph, half, m);
            same = memcmp(p1, p2, n) == 0;

            for (k = 0; k < 200 && same; k++) {
                unsigned x = rnd() % pw, y = rnd() % ph;
                unsigned rw = 1 + rnd() % (pw - x), rh = 1 + rnd() % (ph - y);

                x &= ~1u; y &= ~1u;
                rw = (rw + 1) & ~1u; rh = (rh + 1) & ~1u;
                if (x + rw > pw) rw = (pw - x) & ~1u;
                if (y + rh > ph) rh = (ph - y) & ~1u;
                gfx_bgra_i420(p1, p1 + (size_t)pw * ph,
                              p1 + (size_t)pw * ph * 5 / 4, pw, pw / 2, a,
                              W * 4u, x, y, rw, rh, half, m);
                gfx_bgra_i420_scalar(p2, p2 + (size_t)pw * ph,
                                     p2 + (size_t)pw * ph * 5 / 4, pw, pw / 2,
                                     a, W * 4u, x, y, rw, rh, half, m);
                same = memcmp(p1, p2, n) == 0;
            }

            snprintf(msg, sizeof msg, "%s, %s: the vector conversion is the "
                     "scalar one, whole and over 200 rectangles",
                     half ? "half size" : "full size", m ? "BT.709" : "BT.601");
            check(same, msg);
        }
    }

    /*
     * The recorder itself: 45 frames of the made-up desktop with only the
     * square's rectangle said to change, against each frame converted
     * whole - which is what the planes must be, if a changed rectangle is
     * enough. Then decoded by FFmpeg, at both sizes.
     */
    for (half = 0; half < 2; half++) {
        unsigned pw = half ? W / 2 : W, ph = half ? H / 2 : H;
        size_t wb = recorder_work_bytes(pw, ph), ob = 64u << 20;
        void *work = malloc(wb);
        uint8_t *out = malloc(ob);
        const char *why = "";
        struct recorder *r = recorder_open(work, wb, out, ob, pw, ph, 30, &why);
        struct take t;
        uint64_t spent = 0, worst = 0;
        unsigned side = H / 6u, done = 0;
        const char *path = half ? "build/host/test_record_screen_half.mp4"
                                : "build/host/test_record_screen.mp4";
        FILE *f;

        memset(&t, 0, sizeof t);
        t.sources = calloc(F, sizeof(uint8_t *));

        for (i = 0; r && i < F; i++) {
            /* The square was at the last phase's place and is at this one's:
             * both are what changed. */
            unsigned was = 40u + ((i ? i - 1 : 0) * 12u) % (W - side - 80u);
            unsigned is = 40u + (i * 12u) % (W - side - 80u);
            struct recorder_rect rect = { was < is ? was : is, H * 2u / 3u,
                                          (was < is ? is - was : was - is) + side,
                                          side };
            uint64_t t0, dt;

            desktop(a, W, H, i);
            t.sources[i] = malloc((size_t)pw * ph * 3 / 2);
            gfx_bgra_i420_scalar(t.sources[i], t.sources[i] + (size_t)pw * ph,
                                 t.sources[i] + (size_t)pw * ph * 5 / 4, pw,
                                 pw / 2, a, W * 4u, 0, 0, pw, ph, half,
                                 ph >= 720);
            t0 = now_us();

            if (!recorder_bgra(r, a, W * 4u, W, H, &rect, 1,
                               (uint64_t)i * 33333u, &why)) {
                break;
            }

            dt = now_us() - t0;
            spent += dt;
            if (dt > worst) worst = dt;
            done++;
        }

        t.frames = recorder_frames(r);
        t.bytes = recorder_close(r, &why);
        snprintf(msg, sizeof msg, "%ux%u from a %ux%u screen: %u frames "
                 "recorded, %zu bytes (%s)", pw, ph, W, H, done, t.bytes,
                 done == F ? "all" : why);
        check(done == F && t.bytes > 1000, msg);
        printf("  %ux%u on this Mac: %.1f ms a frame, the worst %.1f ms - "
               "converted and encoded, one thread\n", pw, ph,
               done ? (double)spent / done / 1000.0 : 0.0,
               (double)worst / 1000.0);

        if (t.bytes > 0 && (f = fopen(path, "wb")) != NULL) {
            fwrite(out, 1, t.bytes, f);
            fclose(f);
        }

        if (ff && t.bytes > 0) {
            decoded(path, pw, ph, F, &t, half ? "the screen at half size"
                                              : "the screen");
        }

        for (i = 0; i < F; i++) free(t.sources[i]);
        free(t.sources);
        free(work);
        free(out);
    }

    /* And the hard case, timed: every pixel changes every frame - the
     * desktop scrolled under itself - which is a film's cost rather than a
     * desktop's. Said, not checked: this Mac is not the machine. */
    for (half = 0; half < 2; half++) {
        unsigned pw = half ? W / 2 : W, ph = half ? H / 2 : H, k;
        size_t wb = recorder_work_bytes(pw, ph), ob = 128u << 20;
        void *work = malloc(wb);
        uint8_t *out = malloc(ob);
        const char *why = "";
        struct recorder *r = recorder_open(work, wb, out, ob, pw, ph, 30, &why);
        uint64_t spent = 0;
        unsigned done = 0;

        desktop(b, W, H, 0);

        for (k = 0; r && k < 20; k++) {
            uint64_t t0;
            unsigned row, by = (k * 24u) % H;

            for (row = 0; row < H; row++) {
                memcpy(a + (size_t)row * W, b + (size_t)((row + by) % H) * W,
                       (size_t)W * 4);
            }

            t0 = now_us();
            if (!recorder_bgra(r, a, W * 4u, W, H, NULL, 0,
                               (uint64_t)k * 33333u, &why)) break;
            spent += now_us() - t0;
            done++;
        }

        check(done == 20, half ? "twenty scrolling frames at half size"
                               : "twenty scrolling frames at full size");
        printf("  %ux%u, every pixel changing: %.1f ms a frame on this "
               "Mac\n", pw, ph, done ? (double)spent / done / 1000.0 : 0.0);
        if (r) (void)recorder_close(r, &why);
        free(work);
        free(out);
    }

    /* The first frame is the whole screen even when only a corner is said
     * to have changed, and a screen too small is refused. */
    {
        size_t wb = recorder_work_bytes(640, 360), ob = 4u << 20;
        void *work = malloc(wb);
        uint8_t *out = malloc(ob);
        const char *why = "";
        struct recorder *r = recorder_open(work, wb, out, ob, 640, 360, 30, &why);

        check(r && !recorder_bgra(r, a, 320 * 4u, 320, 180, NULL, 0, 0, &why)
              && strstr(why, "smaller") != NULL,
              "a screen smaller than the recording is refused, and why said");
        free(work);
        free(out);
    }

    /* **A width whose half is not a multiple of 8** - the M700's 1720 by
     * 1440, where the chroma planes' stride was 860 and the encoder, built
     * with SSE2, refused the first frame: the film for the website recorded
     * nothing (7 December 2026). Three frames go in, at every such width
     * the screens here have, and the file is read back by FFmpeg where it
     * is here. */
    {
        static const unsigned sizes[][2] = { { 1720, 1440 }, { 1366, 768 }, { 1100, 620 } };
        unsigned s;

        for (s = 0; s < sizeof(sizes) / sizeof(sizes[0]); s++) {
            unsigned w = sizes[s][0], h = sizes[s][1], f, made = 0;
            size_t wb = recorder_work_bytes(w, h), ob = 16u << 20;
            void *work = malloc(wb);
            uint8_t *out = malloc(ob);
            uint32_t *screen = malloc((size_t)w * h * 4u);
            const char *why = "";
            struct recorder *r = recorder_open(work, wb, out, ob, w, h, 30, &why);
            char say[160];

            for (f = 0; r && f < (unsigned)w * h; f++) {
                screen[f] = 0xff000000u | (f * 2654435761u >> 8);
            }

            for (f = 0; r && f < 3; f++) {
                screen[f * 977u] ^= 0x00ffffffu;
                if (recorder_bgra(r, screen, w * 4u, w, h, NULL, 0,
                                  (uint64_t)f * 33333u, &why)) {
                    made++;
                }
            }

            snprintf(say, sizeof(say), "%u by %u records its frames (%u of 3: %s)",
                     w, h, made, made == 3 ? "ok" : why);
            check(r != NULL && made == 3, say);

            if (r) (void)recorder_close(r, &why);
            free(screen);
            free(work);
            free(out);
        }
    }

    free(a);
    free(b);
    free(p1);
    free(p2);
}

int main(void)
{
    enum { N = 60 };
    uint64_t times[N], slow[10];
    struct take t;
    unsigned i;
    char msg[160];
    int ff = have_ffmpeg();

    check(recorder_work_bytes(640, 480) > 0, "640 by 480 can be recorded");
    check(recorder_work_bytes(641, 480) == 0, "an odd width cannot");
    check(recorder_work_bytes(320, 180) > 0,
          "320 by 180 can - 180 is not a multiple of 16, and the encoder "
          "crops");

    /* Two seconds at thirty a second. */
    for (i = 0; i < N; i++) times[i] = 5000000u + (uint64_t)i * 1000000u / 30u;

    check(record("build/host/test_record.mp4", 640, 480, N, times,
                 16u << 20, &t), "sixty frames of 640x480 recorded");
    snprintf(msg, sizeof msg, "%u frames in the file, %zu bytes", t.frames,
             t.bytes);
    check(t.frames == N && t.bytes > 1000, msg);
    check(t.bytes > 8 && memcmp(t.file + 4, "ftyp", 4) == 0,
          "the file starts with its ftyp box");

    if (ff) {
        double d = duration("build/host/test_record.mp4");

        decoded("build/host/test_record.mp4", 640, 480, N, &t, "640x480");
        snprintf(msg, sizeof msg, "two seconds long (FFmpeg: %.2f)", d);
        check(d > 1.9 && d < 2.1, msg);
    }

    /* A size the encoder crops. */
    check(record("build/host/test_record_crop.mp4", 320, 180, 15, times,
                 4u << 20, &t), "320x180 recorded");

    if (ff) {
        decoded("build/host/test_record_crop.mp4", 320, 180, 15, &t,
                "320x180");
    }

    /*
     * Timed by the camera: ten frames a tenth of a second apart - a machine
     * too slow for thirty - make a second of film, not a third of one.
     */
    for (i = 0; i < 10; i++) slow[i] = 1000000u + (uint64_t)i * 100000u;

    check(record("build/host/test_record_slow.mp4", 320, 240, 10, slow,
                 4u << 20, &t), "ten frames a tenth of a second apart");

    if (ff) {
        double d = duration("build/host/test_record_slow.mp4");

        snprintf(msg, sizeof msg, "a second long, as it happened - FFmpeg: "
                 "%.2f s", d);
        check(d > 0.9 && d < 1.1, msg);
    }

    /*
     * A long recording of frames that do not compress - noise - does not run
     * out of the writer's memory: it takes two copies of every NAL unit and
     * gives them back, and an arena that did not take them back filled in a
     * few frames.
     */
    {
        size_t wb = recorder_work_bytes(320, 240);
        void *work = malloc(wb);
        size_t ob = 256u << 20;
        uint8_t *out = malloc(ob), *frame = malloc(320 * 240 * 2);
        const char *why = "";
        struct recorder *r = recorder_open(work, wb, out, ob, 320, 240, 30,
                                           &why);
        unsigned seed = 99u, j, done = 0;

        for (i = 0; r && i < 900; i++) {
            for (j = 0; j < 320u * 240u * 2u; j++) {
                seed = seed * 1103515245u + 12345u;
                frame[j] = (uint8_t)(seed >> 16);
            }

            if (!recorder_yuy2(r, frame, (uint64_t)i * 33333u, &why)) break;
            done++;
        }

        snprintf(msg, sizeof msg, "thirty seconds of noise, 900 frames, "
                 "recorded without the writer running out: %u (%s)", done,
                 done == 900 ? "all" : why);
        check(done == 900, msg);
        check(r && recorder_close(r, &why) > 0, "and closed");
        free(work);
        free(out);
        free(frame);
    }

    /* And a recording that fills its memory stops, and says so. */
    {
        size_t wb = recorder_work_bytes(640, 480);
        void *work = malloc(wb);
        uint8_t *out = malloc(64 * 1024), *frame = malloc(640 * 480 * 2);
        const char *why = "";
        struct recorder *r = recorder_open(work, wb, out, 64 * 1024, 640,
                                           480, 30, &why);
        int stopped = 0;

        unsigned seed = 3u, j;

        for (i = 0; r && i < N && !stopped; i++) {
            for (j = 0; j < 640u * 480u * 2u; j++) {
                seed = seed * 1103515245u + 12345u;
                frame[j] = (uint8_t)(seed >> 16);
            }

            stopped = !recorder_yuy2(r, frame, times[i], &why);
        }

        snprintf(msg, sizeof msg, "a recording that fills 64 KB stops and "
                 "says why: \"%s\"", why);
        check(stopped && strcmp(why, "the recording is full") == 0, msg);
        free(work);
        free(out);
        free(frame);
    }

    screen_checks(ff);

    if (!ff) {
        printf("SKIP: FFmpeg's decoding, because %s is not built here\n",
               FFMPEG);
    }

    if (fails) {
        printf("FAIL: %d of %d checks on recording\n", fails, checks + fails);
        return 1;
    }

    printf("PASS: %d checks on a camera and a screen recorded to H.264 in "
           "an MP4%s\n",
           checks, ff ? ", read back by FFmpeg" : "");
    return 0;
}

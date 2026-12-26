/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The one EXIF reader (`user/kits/gfx/exif.c`, `docs/photos.md` V2), and a
 * JPEG decoded upright by it (`picture_decode.c`).
 *
 * The pictures come from `tools/exif_fixtures.py`, run first into the
 * directory this is handed; each line of its `manifest.txt` names a file
 * and what must be found in it. So:
 *
 *   - every tag the viewer shows, in both byte orders, held to the tags
 *     the fixture wrote, and the make and model to what `sips` read back
 *     (macOS's ImageIO, a second reader) where it read them;
 *   - the camera written by `sips` itself, the Mac's own writer;
 *   - the thumbnail in IFD1 found where it was put, and decodable;
 *   - refusals: an IFD past the end, one that loops, a count that runs
 *     past the block, a segment cut off; and a value past the end, and a
 *     count of four thousand million rationals, left out and counted with
 *     the rest still read;
 *   - every orientation, 1 to 8, decoded by `gfx_jpeg_decode` to a picture
 *     64 by 32 with red, green, blue and yellow in their corners;
 *   - **and its control**: each of 2 to 8 again with the tag's two bytes
 *     rewritten to 1 where the reader said they are - which must put the
 *     colours in the wrong corners, or the check above proves nothing;
 *   - every file cut short at every length, and with every byte of its
 *     EXIF changed in turn, read without a crash (the bytes are not
 *     trusted).
 *
 * Built natively and for x86-64 through Rosetta, as the decoder's tests are.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "exif.h"
#include "picture_decode.h"

static int failures, checks;
static const char *dir;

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

/*
 * WebP is not under test here and its decoder is libwebp's, which this
 * test does not build: `picture_decode.c` reaches it only for a file that
 * starts "RIFF....WEBP", and none of these does.
 */
int gfx_webp_decode_into(const uint8_t *bytes, size_t n, gfx_picture_room room, void *user,
                         unsigned *w, unsigned *h, const char **why)
{
    (void)bytes; (void)n; (void)room; (void)user; (void)w; (void)h;
    *why = "not built into this test";
    return GFX_PICTURE_NOT_MINE;
}

static uint8_t *slurp(const char *name, size_t *n)
{
    char path[1024];
    FILE *f;
    uint8_t *bytes;
    long size;

    snprintf(path, sizeof path, "%s/%s", dir, name);
    f = fopen(path, "rb");

    if (f == NULL) {
        printf("FAIL: cannot open %s\n", path);
        exit(1);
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

/* A manifest line's value for `key`, into `out`; 0 when it has none. */
static int field(const char *line, const char *key, char *out, size_t room)
{
    size_t k = strlen(key);
    const char *p = line;

    while ((p = strchr(p, '|')) != NULL) {
        p++;

        if (strncmp(p, key, k) == 0 && p[k] == '=') {
            const char *v = p + k + 1;
            size_t len = strcspn(v, "|\n");

            if (len >= room) len = room - 1;
            memcpy(out, v, len);
            out[len] = 0;
            return 1;
        }
    }

    return 0;
}

static void rational_text(const struct gfx_exif_rational *r, char *out, size_t room)
{
    snprintf(out, room, "%u/%u", r->num, r->den);
}

static void three_text(const struct gfx_exif_rational r[3], char *out, size_t room)
{
    snprintf(out, room, "%u/%u %u/%u %u/%u", r[0].num, r[0].den, r[1].num, r[1].den,
             r[2].num, r[2].den);
}

/* Each expected key against what the reader found. */
static void hold(const char *name, const char *line, const uint8_t *bytes,
                 const struct gfx_exif *x)
{
    char want[256], got[256];

#define TEXT(key, value)                                                     \
    if (field(line, key, want, sizeof want)) {                              \
        CHECK(strcmp(want, value) == 0, "%s: %s is \"%s\", wrote \"%s\"",  \
              name, key, value, want);                                      \
    }
#define NUMBER(key, value)                                                   \
    if (field(line, key, want, sizeof want)) {                              \
        snprintf(got, sizeof got, "%ld", (long)(value));                    \
        CHECK(strcmp(want, got) == 0, "%s: %s is %s, wrote %s",            \
              name, key, got, want);                                        \
    }

    NUMBER("orientation", x->orientation);
    NUMBER("big", x->big_endian);
    NUMBER("iso", x->iso);
    NUMBER("flash", x->flash);
    NUMBER("colour", x->colour_space);
    NUMBER("width", x->width);
    NUMBER("height", x->height);
    NUMBER("bad", x->bad_tags);
    NUMBER("altref", x->altitude_ref);
    TEXT("make", x->make);
    TEXT("model", x->model);
    TEXT("lens", x->lens);
    TEXT("software", x->software);
    TEXT("taken", x->taken);

    /* The second opinion: what macOS's ImageIO read from the same bytes. */
    TEXT("sips_make", x->make);
    TEXT("sips_model", x->model);

    rational_text(&x->exposure, got, sizeof got);
    TEXT("exposure", got);
    rational_text(&x->fnumber, got, sizeof got);
    TEXT("fnumber", got);
    rational_text(&x->focal, got, sizeof got);
    TEXT("focal", got);
    rational_text(&x->altitude, got, sizeof got);
    TEXT("alt", got);

    if (field(line, "lat", want, sizeof want)) {
        CHECK(x->has_place, "%s: no place found", name);
        three_text(x->lat, got, sizeof got);
        TEXT("lat", got);
        three_text(x->lon, got, sizeof got);
        TEXT("lon", got);
        got[0] = x->lat_ref; got[1] = 0;
        TEXT("latref", got);
        got[0] = x->lon_ref; got[1] = 0;
        TEXT("lonref", got);
    }

    /* Where the orientation's two bytes are, and that they say it. */
    if (field(line, "orientation_at", want, sizeof want)) {
        size_t at = (size_t)atol(want);
        unsigned v = x->big_endian ? (unsigned)(bytes[at] << 8 | bytes[at + 1])
                                   : (unsigned)(bytes[at + 1] << 8 | bytes[at]);

        CHECK(x->orientation_at == at, "%s: the orientation at %zu, written at %zu",
              name, x->orientation_at, at);
        CHECK(v == x->orientation, "%s: the bytes at the orientation say %u", name, v);
    }

    /* The thumbnail: where IFD1 said, its length, and a JPEG that decodes. */
    if (field(line, "thumb", want, sizeof want)) {
        uint32_t *px = NULL;
        unsigned w = 0, h = 0;
        const char *why = NULL;

        CHECK(x->thumb_bytes == (size_t)atol(want), "%s: thumbnail of %zu bytes, wrote %s",
              name, x->thumb_bytes, want);
        CHECK(x->thumb_bytes >= 2 && bytes[x->thumb_at] == 0xff && bytes[x->thumb_at + 1] == 0xd8,
              "%s: the thumbnail does not start a JPEG", name);
        CHECK(gfx_jpeg_decode(bytes + x->thumb_at, x->thumb_bytes, &px, &w, &h, &why)
                  == GFX_PICTURE_OK && w == 16 && h == 8,
              "%s: the thumbnail decoded %ux%u (%s)", name, w, h, why ? why : "");
        gfx_picture_free(px);
    }
#undef TEXT
#undef NUMBER
}

/* Near enough, for a JPEG's solid colour away from an edge. */
static int near(uint32_t p, unsigned r, unsigned g, unsigned b)
{
    int dr = (int)((p >> 16) & 255) - (int)r;
    int dg = (int)((p >> 8) & 255) - (int)g;
    int db = (int)(p & 255) - (int)b;

    return dr * dr + dg * dg + db * db < 40 * 40;
}

/* The four quarters' middles: red, green, blue and yellow, upright. */
static int upright(const uint32_t *px, unsigned w, unsigned h)
{
    if (w != 64 || h != 32) return 0;

    return near(px[8 * w + 16], 255, 0, 0) && near(px[8 * w + 48], 0, 255, 0)
        && near(px[24 * w + 16], 0, 0, 255) && near(px[24 * w + 48], 255, 255, 0);
}

static void decode_upright(const char *name, const uint8_t *bytes, size_t n,
                           const struct gfx_exif *x)
{
    uint32_t *px = NULL;
    unsigned w = 0, h = 0;
    const char *why = NULL;
    int r = gfx_jpeg_decode(bytes, n, &px, &w, &h, &why);

    CHECK(r == GFX_PICTURE_OK, "%s: did not decode: %s", name, why ? why : "");

    if (r != GFX_PICTURE_OK) return;

    CHECK(upright(px, w, h), "%s: decoded %ux%u, not upright with its colours in their corners",
          name, w, h);
    gfx_picture_free(px);

    /*
     * **The control**: the tag rewritten to 1 in a copy, at the place the
     * reader said it is. Every orientation but 1 must then come out wrong -
     * otherwise the check above would pass for a decoder that ignores the
     * tag, and these fixtures would not be turned at all.
     */
    if (x->orientation >= 2 && x->orientation_at + 2 <= n) {
        uint8_t *copy = malloc(n);

        memcpy(copy, bytes, n);
        copy[x->orientation_at] = x->big_endian ? 0 : 1;
        copy[x->orientation_at + 1] = x->big_endian ? 1 : 0;

        px = NULL;
        r = gfx_jpeg_decode(copy, n, &px, &w, &h, &why);
        CHECK(r == GFX_PICTURE_OK && !upright(px, w, h),
              "control: %s with its orientation rewritten to 1 still came out upright", name);
        gfx_picture_free(px);
        free(copy);
    }
}

/*
 * The file told to stand each of the eight ways: the change is made to a
 * copy, which must then say so, keep its camera and its thumbnail, and have
 * the picture's own bytes unchanged. Told 1, a fixture stored upright
 * decodes upright; told 6 it must not.
 */
static void turned_every_way(const char *name, const uint8_t *bytes, size_t n,
                             const struct gfx_exif *was)
{
    static uint8_t insert[GFX_EXIF_CHANGE_MOST];
    unsigned to;

    for (to = 1; to <= 8; to++) {
        struct gfx_exif_change c;
        struct gfx_exif x;
        const char *why = NULL;
        size_t rest, m;
        uint8_t *copy;

        if (gfx_exif_turn(bytes, n, to, &c, insert, &why) < 0) {
            CHECK(0, "%s: could not be turned to %u: %s", name, to, why ? why : "-");
            return;
        }

        rest = c.at + c.remove;
        CHECK(rest <= n, "%s: a change past its end", name);
        m = n - c.remove + c.insert;
        copy = malloc(m);
        memcpy(copy, bytes, c.at);
        memcpy(copy + c.at, insert, c.insert);
        memcpy(copy + c.at + c.insert, bytes + rest, n - rest);

        CHECK(gfx_exif_read(copy, m, &x, &why) == GFX_EXIF_FOUND && x.orientation == to,
              "%s: turned to %u and reads %u (%s)", name, to, x.orientation, why ? why : "-");
        CHECK(strcmp(x.make, was->make) == 0 && strcmp(x.model, was->model) == 0
              && strcmp(x.taken, was->taken) == 0 && x.iso == was->iso
              && x.thumb_bytes == was->thumb_bytes && x.has_place == was->has_place
              && memcmp(x.lat, was->lat, sizeof x.lat) == 0,
              "%s: turning it to %u changed another fact", name, to);
        CHECK(was->thumb_bytes == 0
              || memcmp(copy + x.thumb_at, bytes + was->thumb_at, was->thumb_bytes) == 0,
              "%s: turning it to %u changed its thumbnail", name, to);
        CHECK(!was->orientation_at || (c.remove == 2 && c.insert == 2),
              "%s: a tag that is there was not rewritten in place", name);

        if (was->orientation <= 1 && (to == 1 || to == 6)) {
            uint32_t *px = NULL;
            unsigned w = 0, h = 0;
            int r = gfx_jpeg_decode(copy, m, &px, &w, &h, &why);

            CHECK(r == GFX_PICTURE_OK && upright(px, w, h) == (to == 1),
                  "%s: turned to %u it decodes %ux%u, %s", name, to, w, h,
                  to == 1 ? "not upright" : "still upright");
            gfx_picture_free(px);
        }

        free(copy);
    }

    CHECK(gfx_exif_turn(bytes, n, 9, &(struct gfx_exif_change){ 0, 0, 0 }, insert, NULL) < 0,
          "%s: turned to 9, which is no way up", name);
}

/* Every prefix, and every byte of the EXIF changed: never a crash, and
 * every offset handed back inside what was given. */
/*
 * A block with its place dropped, in room of just its size with marks at both
 * ends: nothing outside it is written, and no place is left in it.
 */
static int dropped(const uint8_t *tiff, size_t n, uint8_t *room)
{
    struct gfx_exif x;

    memset(room, 0x5a, n + 32);
    memcpy(room + 16, tiff, n);

    int kept = gfx_exif_for_copy(room + 16, n, 10, 10) == 0 && gfx_exif_drop_place(room + 16, n) == 0;

    for (size_t i = 0; i < 16; i++) {
        if (room[i] != 0x5a || room[16 + n + i] != 0x5a) return 0;
    }

    return !kept || (gfx_exif_read_tiff(room + 16, n, 0, &x, NULL) == GFX_EXIF_FOUND && !x.has_place && !x.has_altitude);
}

static void shaken_place(const char *name, const uint8_t *bytes, size_t n)
{
    size_t len = 0, at = gfx_exif_find(bytes, n, &len);

    if (at == 0) return;
    if (len > 4096) len = 4096;

    uint8_t *copy = malloc(len), *room = malloc(len + 32);
    int good = 1;

    for (size_t cut = 0; cut <= len; cut++) good &= dropped(bytes + at, cut, room);
    memcpy(copy, bytes + at, len);
    for (size_t i = 0; i < len; i++) {
        static const uint8_t with[] = { 0x01, 0x80, 0xa5, 0xff };

        for (size_t k = 0; k < sizeof with; k++) {
            copy[i] ^= with[k];
            good &= dropped(copy, len, room);
            copy[i] ^= with[k];
        }
    }

    free(copy);
    free(room);
    CHECK(good, "%s: damaged, its place was not dropped cleanly", name);
}

static void shaken(const char *name, const uint8_t *bytes, size_t n)
{
    struct gfx_exif x;
    size_t cut, i, limit = n < 4096 ? n : 4096;
    uint8_t *copy = malloc(n);
    int inside = 1;

    for (cut = 0; cut <= limit; cut++) {
        gfx_exif_read(bytes, cut, &x, NULL);

        if (x.orientation_at + (x.orientation_at ? 2 : 0) > cut
            || x.thumb_at + x.thumb_bytes > cut) inside = 0;
    }

    memcpy(copy, bytes, n);

    for (i = 2; i < limit; i++) {
        uint8_t was = copy[i];

        copy[i] = (uint8_t)(was ^ 0xa5);
        gfx_exif_read(copy, n, &x, NULL);

        if (x.orientation_at + (x.orientation_at ? 2 : 0) > n
            || x.thumb_at + x.thumb_bytes > n) inside = 0;

        copy[i] = was;
    }

    free(copy);
    CHECK(inside, "%s: an offset was handed back past the bytes given", name);
}

int main(int argc, char **argv)
{
    char path[1024], line[2048];
    FILE *list;
    unsigned files = 0, turned = 0, in_place = 0, given = 0, none = 0;

    if (argc != 2) {
        printf("usage: test_exif FIXTURES\n");
        return 2;
    }

    dir = argv[1];
    snprintf(path, sizeof path, "%s/manifest.txt", dir);
    list = fopen(path, "r");

    if (list == NULL) {
        printf("FAIL: no %s - run tools/exif_fixtures.py first\n", path);
        return 1;
    }

    while (fgets(line, sizeof line, list)) {
        char name[256], want[64];
        size_t n, len = strcspn(line, "|");
        uint8_t *bytes;
        struct gfx_exif x;
        const char *why = NULL;
        int r, expect;

        if (len == 0 || len >= sizeof name) continue;

        memcpy(name, line, len);
        name[len] = 0;
        bytes = slurp(name, &n);
        files++;

        field(line, "result", want, sizeof want);
        expect = strcmp(want, "found") == 0 ? GFX_EXIF_FOUND
               : strcmp(want, "none") == 0 ? GFX_EXIF_NONE : GFX_EXIF_REFUSED;

        r = gfx_exif_read(bytes, n, &x, &why);
        CHECK(r == expect, "%s: read as %d (%s), expected %s", name, r, why ? why : "-", want);

        if (r == GFX_EXIF_REFUSED) {
            CHECK(why != NULL && x.orientation == 0 && x.make[0] == 0,
                  "%s: refused, but said nothing or kept what it read", name);
        }

        if (r == expect && r == GFX_EXIF_FOUND) hold(name, line, bytes, &x);

        /* Every picture that is whole decodes upright; a refused EXIF is
         * upright as stored, which is these fixtures' upright. */
        if (field(line, "upright", want, sizeof want)) {
            decode_upright(name, bytes, n, &x);
            if (x.orientation >= 2) turned++;
            if (r != GFX_EXIF_REFUSED) {
                turned_every_way(name, bytes, n, &x);
                if (x.orientation_at) in_place++;
                else if (r == GFX_EXIF_FOUND) given++;
                else none++;
            }
        }

        shaken(name, bytes, n);
        shaken_place(name, bytes, n);
        free(bytes);
    }

    fclose(list);

    CHECK(files >= 30, "only %u pictures in the manifest", files);
    CHECK(turned == 14, "%u turned pictures checked, not 14", turned);
    CHECK(in_place && given && none, "turned %u in place, %u given a tag, %u given an EXIF: "
          "one kind was never tried", in_place, given, none);

    if (failures) {
        printf("FAIL: %d of %d checks on EXIF\n", failures, checks);
        return 1;
    }

    printf("PASS: %d checks on EXIF over %u pictures: every tag in both byte orders, "
           "the Mac's writer and reader agreeing, refusals, every orientation upright "
           "and its control turned wrong\n", checks, files);
    return 0;
}

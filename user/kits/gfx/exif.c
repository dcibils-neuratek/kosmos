/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * EXIF, read from a JPEG's APP1 segment or from a bare TIFF block
 * (`exif.h` says what and why). CIPA DC-008, "Exif 2.32", is the
 * specification; TIFF 6.0 is the container it is written in.
 *
 * **The shape of the bytes.** After the six bytes "Exif\0\0" comes a TIFF
 * header: "II" (little-endian) or "MM" (big-endian), 42, and the offset of
 * IFD0. An IFD is a two-byte count, that many twelve-byte entries - tag,
 * type, count, and a value that is the value itself when it fits in four
 * bytes and otherwise its offset - and the offset of the next IFD. Every
 * offset counts from the start of the TIFF header.
 */

#include "exif.h"

/* The tags this reads, by where they live. */
enum {
    TAG_MAKE = 0x010f, TAG_MODEL = 0x0110, TAG_ORIENTATION = 0x0112,
    TAG_SOFTWARE = 0x0131, TAG_DATETIME = 0x0132,
    TAG_THUMB_AT = 0x0201, TAG_THUMB_BYTES = 0x0202,
    TAG_EXIF_IFD = 0x8769, TAG_GPS_IFD = 0x8825,

    TAG_EXPOSURE = 0x829a, TAG_FNUMBER = 0x829d, TAG_ISO = 0x8827,
    TAG_TAKEN = 0x9003, TAG_FLASH = 0x9209, TAG_FOCAL = 0x920a,
    TAG_COLOUR = 0xa001, TAG_WIDTH = 0xa002, TAG_HEIGHT = 0xa003,
    TAG_LENS = 0xa434, TAG_MAKER_NOTE = 0x927c,

    GPS_LAT_REF = 1, GPS_LAT = 2, GPS_LON_REF = 3, GPS_LON = 4,
    GPS_ALT_REF = 5, GPS_ALT = 6
};

/* TIFF's types, and how many bytes one of each is. */
enum { T_BYTE = 1, T_ASCII = 2, T_SHORT = 3, T_LONG = 4, T_RATIONAL = 5,
       T_UNDEFINED = 7, T_SLONG = 9, T_SRATIONAL = 10 };

static unsigned type_size(unsigned type)
{
    switch (type) {
    case T_BYTE: case T_ASCII: case T_UNDEFINED: return 1;
    case T_SHORT: return 2;
    case T_LONG: case T_SLONG: return 4;
    case T_RATIONAL: case T_SRATIONAL: return 8;
    default: return 0;
    }
}

/* The TIFF block being read, and in which byte order. */
struct tiff {
    const uint8_t *p;
    size_t n;
    size_t base;            /* added to an offset handed back */
    int big;
};

static unsigned u16(const struct tiff *t, size_t at)
{
    const uint8_t *b = t->p + at;

    return t->big ? ((unsigned)b[0] << 8 | b[1]) : ((unsigned)b[1] << 8 | b[0]);
}

static uint32_t u32(const struct tiff *t, size_t at)
{
    const uint8_t *b = t->p + at;

    return t->big ? ((uint32_t)b[0] << 24 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 8 | b[3])
                  : ((uint32_t)b[3] << 24 | (uint32_t)b[2] << 16 | (uint32_t)b[1] << 8 | b[0]);
}

/* One entry, with where its value is: inline or at its offset. */
struct entry {
    unsigned tag, type;
    uint32_t count;
    size_t value;           /* where the value's bytes start in the block */
    int ok;                 /* the whole value lies inside the block      */
};

static struct entry entry_at(const struct tiff *t, size_t at)
{
    struct entry e;
    uint64_t bytes;

    e.tag = u16(t, at);
    e.type = u16(t, at + 2);
    e.count = u32(t, at + 4);
    e.value = at + 8;
    e.ok = 0;

    /* Counted in 64 bits: a count of four thousand million rationals is a
     * number a writer can put here, and it must not wrap into a small one. */
    bytes = (uint64_t)type_size(e.type) * e.count;

    if (type_size(e.type) == 0 || e.count == 0) return e;

    if (bytes > 4) {
        e.value = u32(t, at + 8);

        if ((uint64_t)e.value + bytes > t->n) return e;
    }

    e.ok = 1;
    return e;
}

/* A SHORT or a LONG, whichever the writer chose: ISO and the dimensions
 * are written both ways in the wild. */
static int number(const struct tiff *t, const struct entry *e, uint32_t *out)
{
    if (!e->ok) return 0;
    if (e->type == T_SHORT) { *out = u16(t, e->value); return 1; }
    if (e->type == T_LONG) { *out = u32(t, e->value); return 1; }
    if (e->type == T_BYTE) { *out = t->p[e->value]; return 1; }
    return 0;
}

static int rational(const struct tiff *t, const struct entry *e, unsigned i,
                    struct gfx_exif_rational *out)
{
    if (!e->ok || (e->type != T_RATIONAL && e->type != T_SRATIONAL) || i >= e->count) return 0;

    out->num = u32(t, e->value + 8 * (size_t)i);
    out->den = u32(t, e->value + 8 * (size_t)i + 4);
    return 1;
}

/*
 * An ASCII value into `out`, ended and cut to fit. A byte outside printable
 * ASCII becomes '?', since these are shown to a person and a camera's
 * maker is never a control character; trailing spaces go, which several
 * makers pad with.
 */
static void text(const struct tiff *t, const struct entry *e, char *out, size_t room)
{
    size_t i, len = 0;

    if (!e->ok || (e->type != T_ASCII && e->type != T_UNDEFINED && e->type != T_BYTE)) return;

    for (i = 0; i < e->count && len + 1 < room; i++) {
        uint8_t c = t->p[e->value + i];

        if (c == 0) break;
        out[len++] = (c >= 32 && c < 127) ? (char)c : '?';
    }

    while (len > 0 && out[len - 1] == ' ') len--;
    out[len] = 0;
}

/* The IFDs read so far, so one reached twice is a loop and refused. */
struct seen {
    size_t at[4];
    unsigned n;
};

/*
 * Where an IFD is, checked: inside the block, its count of entries and the
 * next offset after them too, and not one already read. Returns the count,
 * or -1.
 */
static long ifd_check(const struct tiff *t, size_t at, struct seen *seen, const char **why)
{
    unsigned i, count;

    if (at < 8 || at + 2 > t->n) {
        *why = "an IFD past the end";
        return -1;
    }

    for (i = 0; i < seen->n; i++) {
        if (seen->at[i] == at) {
            *why = "an IFD that loops";
            return -1;
        }
    }

    count = u16(t, at);

    if ((uint64_t)at + 2 + 12ull * count + 4 > t->n) {
        *why = "an IFD past the end";
        return -1;
    }

    if (seen->n < 4) seen->at[seen->n++] = at;

    return (long)count;
}

static void put_entry(const struct tiff *t, const struct entry *e, int ifd,
                      struct gfx_exif *x, uint32_t *exif_ifd, uint32_t *gps_ifd,
                      uint32_t *thumb_at, uint32_t *thumb_bytes)
{
    uint32_t v;

    if (!e->ok) {
        if (type_size(e->type) != 0 && e->count != 0) x->bad_tags++;
        return;
    }

    if (ifd == 0) {
        switch (e->tag) {
        case TAG_MAKE: text(t, e, x->make, sizeof x->make); break;
        case TAG_MODEL: text(t, e, x->model, sizeof x->model); break;
        case TAG_SOFTWARE: text(t, e, x->software, sizeof x->software); break;
        case TAG_DATETIME:
            if (x->taken[0] == 0) text(t, e, x->taken, sizeof x->taken);
            break;
        case TAG_ORIENTATION:
            if (e->type == T_SHORT && number(t, e, &v)) {
                x->orientation = (v >= 1 && v <= 8) ? v : 0;
                x->orientation_at = t->base + e->value;
                x->big_endian = t->big;
            }
            break;
        case TAG_EXIF_IFD: if (number(t, e, &v)) *exif_ifd = v; break;
        case TAG_GPS_IFD: if (number(t, e, &v)) *gps_ifd = v; break;
        default: break;
        }
    } else if (ifd == 1) {
        if (e->tag == TAG_THUMB_AT && number(t, e, &v)) *thumb_at = v;
        if (e->tag == TAG_THUMB_BYTES && number(t, e, &v)) *thumb_bytes = v;
    } else if (ifd == 2) {
        switch (e->tag) {
        case TAG_EXPOSURE: rational(t, e, 0, &x->exposure); break;
        case TAG_FNUMBER: rational(t, e, 0, &x->fnumber); break;
        case TAG_FOCAL: rational(t, e, 0, &x->focal); break;
        case TAG_ISO: if (number(t, e, &v)) x->iso = v; break;
        case TAG_FLASH: if (number(t, e, &v)) x->flash = (int)(v & 0xffff); break;
        case TAG_COLOUR: if (number(t, e, &v)) x->colour_space = v; break;
        case TAG_WIDTH: if (number(t, e, &v)) x->width = v; break;
        case TAG_HEIGHT: if (number(t, e, &v)) x->height = v; break;
        case TAG_LENS: text(t, e, x->lens, sizeof x->lens); break;
        /* The moment it was taken wins over the moment it was written. */
        case TAG_TAKEN: x->taken[0] = 0; text(t, e, x->taken, sizeof x->taken); break;
        default: break;
        }
    } else if (ifd == 3) {
        char ref[2] = { 0, 0 };

        switch (e->tag) {
        case GPS_LAT_REF: text(t, e, ref, sizeof ref); x->lat_ref = ref[0]; break;
        case GPS_LON_REF: text(t, e, ref, sizeof ref); x->lon_ref = ref[0]; break;
        case GPS_LAT:
            if (e->count >= 3 && rational(t, e, 0, &x->lat[0]) && rational(t, e, 1, &x->lat[1])
                && rational(t, e, 2, &x->lat[2])) x->has_place |= 1;
            break;
        case GPS_LON:
            if (e->count >= 3 && rational(t, e, 0, &x->lon[0]) && rational(t, e, 1, &x->lon[1])
                && rational(t, e, 2, &x->lon[2])) x->has_place |= 2;
            break;
        case GPS_ALT_REF: if (number(t, e, &v)) x->altitude_ref = v; break;
        case GPS_ALT: if (rational(t, e, 0, &x->altitude)) x->has_altitude = 1; break;
        default: break;
        }
    }
}

static void clear(struct gfx_exif *x)
{
    uint8_t *b = (uint8_t *)x;
    size_t i;

    for (i = 0; i < sizeof *x; i++) b[i] = 0;
    x->flash = -1;
}

static int read_ifd(const struct tiff *t, size_t at, int which, struct seen *seen,
                    struct gfx_exif *x, uint32_t *exif_ifd, uint32_t *gps_ifd,
                    uint32_t *thumb_at, uint32_t *thumb_bytes, uint32_t *next,
                    const char **why)
{
    long count = ifd_check(t, at, seen, why);
    long i;

    if (count < 0) return -1;

    for (i = 0; i < count; i++) {
        struct entry e = entry_at(t, at + 2 + 12 * (size_t)i);

        put_entry(t, &e, which, x, exif_ifd, gps_ifd, thumb_at, thumb_bytes);
    }

    if (next) *next = u32(t, at + 2 + 12 * (size_t)count);
    return 0;
}

int gfx_exif_read_tiff(const uint8_t *tiff, size_t n, size_t base,
                       struct gfx_exif *out, const char **why_out)
{
    struct tiff t;
    struct seen seen;
    const char *why = "malformed";
    uint32_t ifd0, ifd1 = 0, exif_ifd = 0, gps_ifd = 0, thumb_at = 0, thumb_bytes = 0;

    clear(out);
    seen.n = 0;

    if (why_out) *why_out = NULL;

    if (tiff == NULL || n < 8) {
        if (why_out) *why_out = "too short for a TIFF header";
        return GFX_EXIF_REFUSED;
    }

    if (tiff[0] == 'I' && tiff[1] == 'I') t.big = 0;
    else if (tiff[0] == 'M' && tiff[1] == 'M') t.big = 1;
    else {
        if (why_out) *why_out = "not a TIFF byte order";
        return GFX_EXIF_REFUSED;
    }

    t.p = tiff;
    t.n = n;
    t.base = base;

    if (u16(&t, 2) != 42) {
        if (why_out) *why_out = "not a TIFF header";
        return GFX_EXIF_REFUSED;
    }

    ifd0 = u32(&t, 4);

    if (read_ifd(&t, ifd0, 0, &seen, out, &exif_ifd, &gps_ifd, &thumb_at, &thumb_bytes,
                 &ifd1, &why) < 0)
        goto refused;

    /* IFD1, the thumbnail's, when there is one; its own next is not read. */
    if (ifd1 != 0
        && read_ifd(&t, ifd1, 1, &seen, out, &exif_ifd, &gps_ifd, &thumb_at, &thumb_bytes,
                    NULL, &why) < 0)
        goto refused;

    if (exif_ifd != 0
        && read_ifd(&t, exif_ifd, 2, &seen, out, &exif_ifd, &gps_ifd, &thumb_at, &thumb_bytes,
                    NULL, &why) < 0)
        goto refused;

    if (gps_ifd != 0
        && read_ifd(&t, gps_ifd, 3, &seen, out, &exif_ifd, &gps_ifd, &thumb_at, &thumb_bytes,
                    NULL, &why) < 0)
        goto refused;

    out->has_place = (out->has_place == 3);

    if (thumb_bytes > 0 && (uint64_t)thumb_at + thumb_bytes <= n) {
        out->thumb_at = base + thumb_at;
        out->thumb_bytes = thumb_bytes;
    }

    return GFX_EXIF_FOUND;

refused:
    clear(out);
    if (why_out) *why_out = why;
    return GFX_EXIF_REFUSED;
}

/*
 * The JPEG's APP1 "Exif" segment, found by walking the markers before the
 * picture: SOI, then each segment's marker and two-byte length, until the
 * scan starts (SOS) or the bytes end. Returns where its TIFF block starts
 * and how long it is, or 0.
 */
static size_t find_app1(const uint8_t *b, size_t n, size_t *len)
{
    size_t at = 2;

    if (n < 4 || b[0] != 0xff || b[1] != 0xd8) return 0;

    while (at + 4 <= n) {
        unsigned marker, seglen;

        if (b[at] != 0xff) return 0;

        marker = b[at + 1];

        /* Fill bytes before a marker are allowed. */
        if (marker == 0xff) { at++; continue; }

        /* The picture starts, or the file ends: no EXIF before it. */
        if (marker == 0xda || marker == 0xd9) return 0;

        /* Markers with no length. */
        if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) { at += 2; continue; }

        seglen = (unsigned)b[at + 2] << 8 | b[at + 3];

        if (seglen < 2) return 0;

        if (marker == 0xe1 && seglen >= 8 && at + 10 <= n
            && b[at + 4] == 'E' && b[at + 5] == 'x' && b[at + 6] == 'i' && b[at + 7] == 'f'
            && b[at + 8] == 0 && b[at + 9] == 0) {
            size_t start = at + 10;
            size_t end = at + 2 + seglen;

            /* As much of the segment as was read. */
            if (end > n) end = n;
            if (end <= start) return 0;

            *len = end - start;
            return start;
        }

        at += 2 + (size_t)seglen;
    }

    return 0;
}

int gfx_exif_read(const uint8_t *bytes, size_t n, struct gfx_exif *out, const char **why)
{
    size_t len = 0;
    size_t start;

    if (why) *why = NULL;

    start = (bytes != NULL) ? find_app1(bytes, n, &len) : 0;

    if (start == 0) {
        clear(out);
        return GFX_EXIF_NONE;
    }

    return gfx_exif_read_tiff(bytes + start, len, start, out, why);
}

unsigned gfx_exif_orientation(const uint8_t *bytes, size_t n)
{
    struct gfx_exif x;

    if (gfx_exif_read(bytes, n, &x, NULL) != GFX_EXIF_FOUND || x.orientation == 0) return 1;

    return x.orientation;
}

static void put16(uint8_t *b, int big, unsigned v)
{
    b[big ? 0 : 1] = (uint8_t)(v >> 8);
    b[big ? 1 : 0] = (uint8_t)v;
}

static void put32(uint8_t *b, int big, uint32_t v)
{
    put16(b + (big ? 0 : 2), big, v >> 16);
    put16(b + (big ? 2 : 0), big, v & 0xffff);
}

static void put_orientation(uint8_t *entry, int big, unsigned orientation)
{
    put16(entry, big, TAG_ORIENTATION);
    put16(entry + 2, big, T_SHORT);
    put32(entry + 4, big, 1);
    put32(entry + 8, big, 0);
    put16(entry + 8, big, orientation);
}

/* An APP1 segment holding a TIFF header and an IFD of the one tag. */
static size_t new_segment(uint8_t *out, unsigned orientation)
{
    static const uint8_t head[] = {
        0xff, 0xe1, 0, 34, 'E', 'x', 'i', 'f', 0, 0, 'M', 'M', 0, 42, 0, 0, 0, 8, 0, 1
    };

    __builtin_memcpy(out, head, sizeof head);
    put_orientation(out + sizeof head, 1, orientation);
    put32(out + sizeof head + 12, 1, 0);
    return sizeof head + 16;
}

/*
 * The APP1 segment again with the tag added: IFD0 is copied to the end of
 * the TIFF block with one more entry, in the order of the tags, and the
 * header points there. Every other offset stays as it was.
 */
static size_t longer_segment(const uint8_t *tiff, size_t n, int big, unsigned orientation,
                             uint8_t *out, const char **why)
{
    struct tiff t = { tiff, n, 0, big };
    size_t ifd0 = u32(&t, 4);
    unsigned count = u16(&t, ifd0), before = 0;
    size_t at = (n + 1) & ~(size_t)1;
    size_t total = at + 2 + 12 * ((size_t)count + 1) + 4;
    uint8_t *block = out + 10;
    const uint8_t *entries = tiff + ifd0 + 2;

    if (total + 8 > 65535) {
        *why = "no room left in its EXIF";
        return 0;
    }

    while (before < count && u16(&t, ifd0 + 2 + 12 * (size_t)before) < TAG_ORIENTATION) before++;

    __builtin_memcpy(out, "\xff\xe1\0\0Exif\0\0", 10);
    put16(out + 2, 1, (unsigned)(total + 8));
    __builtin_memcpy(block, tiff, n);
    if (at > n) block[n] = 0;
    put32(block + 4, big, (uint32_t)at);
    put16(block + at, big, count + 1);
    at += 2;
    __builtin_memcpy(block + at, entries, 12 * (size_t)before);
    at += 12 * (size_t)before;
    put_orientation(block + at, big, orientation);
    at += 12;
    /* The entries after it, and the offset of the next IFD. */
    __builtin_memcpy(block + at, entries + 12 * (size_t)before, 12 * (size_t)(count - before) + 4);
    return total + 10;
}

int gfx_exif_turn(const uint8_t *bytes, size_t n, unsigned orientation,
                  struct gfx_exif_change *change, uint8_t *out, const char **why_out)
{
    struct gfx_exif x;
    const char *why = NULL;
    size_t len = 0, start, whole;
    int found;

    *change = (struct gfx_exif_change){ 0, 0, 0 };

    if (n < 4 || bytes[0] != 0xff || bytes[1] != 0xd8) why = "not a JPEG";
    else if (orientation < 1 || orientation > 8) why = "not a way up";

    if (why == NULL) {
        found = gfx_exif_read(bytes, n, &x, &why);

        if (found == GFX_EXIF_NONE) {
            /* After JFIF's own segment when the file starts with one. */
            size_t jfif = (bytes[2] == 0xff && bytes[3] == 0xe0 && n >= 6)
                        ? 2 + ((size_t)bytes[4] << 8 | bytes[5]) : 0;

            change->at = 2 + jfif;
            change->insert = new_segment(out, orientation);
        } else if (found == GFX_EXIF_FOUND && x.orientation_at) {
            change->at = x.orientation_at;
            change->remove = change->insert = 2;
            put16(out, x.big_endian, orientation);
        } else if (found == GFX_EXIF_FOUND) {
            start = find_app1(bytes, n, &len);
            whole = ((size_t)bytes[start - 8] << 8 | bytes[start - 7]) - 8;

            if (whole != len) {
                why = "its EXIF ends too early";
            } else {
                change->at = start - 10;
                change->remove = len + 10;
                change->insert = longer_segment(bytes + start, len, bytes[start] == 'M',
                                                orientation, out, &why);
            }
        }
    }

    if (why_out) *why_out = why;
    return why ? -1 : 0;
}

/* A WebP's EXIF chunk, past the "Exif" some writers put before the block. */
static size_t find_riff(const uint8_t *b, size_t n, size_t *len)
{
    const struct tiff t = { b, n, 0, 0 };
    size_t at = 12;

    while (n - at >= 8) {
        size_t body = u32(&t, at + 4);

        if (body > n - at - 8) return 0;

        if (__builtin_memcmp(b + at, "EXIF", 4) == 0) {
            size_t skip = body >= 6 && __builtin_memcmp(b + at + 8, "Exif\0", 6) == 0 ? 6 : 0;

            *len = body - skip;
            return *len ? at + 8 + skip : 0;
        }

        body += body & 1;
        if (body > n - at - 8) return 0;
        at += 8 + body;
    }

    return 0;
}

size_t gfx_exif_find(const uint8_t *bytes, size_t n, size_t *len)
{
    static const uint8_t png[8] = { 0x89, 'P', 'N', 'G', 13, 10, 26, 10 };
    size_t at = 8;

    if (n >= 12 && __builtin_memcmp(bytes, "RIFF", 4) == 0 && __builtin_memcmp(bytes + 8, "WEBP", 4) == 0) {
        return find_riff(bytes, n, len);
    }

    if (n < 8 || __builtin_memcmp(bytes, png, 8) != 0) {
        return find_app1(bytes, n, len);
    }

    while (n - at >= 12) {
        struct tiff t = { bytes, n, 0, 1 };
        size_t body = u32(&t, at);

        if (body > n - at - 12) return 0;

        if (__builtin_memcmp(bytes + at + 4, "eXIf", 4) == 0) {
            *len = body;
            return body ? at + 8 : 0;
        }

        at += 12 + body;
    }

    return 0;
}

/* The tag's one number in the IFD at `at` set to `v`, when it is there. */
static void set_number(uint8_t *tiff, const struct tiff *t, size_t at, unsigned tag, uint32_t v)
{
    unsigned count = u16(t, at);

    for (unsigned i = 0; i < count; i++) {
        struct entry e = entry_at(t, at + 2 + 12 * (size_t)i);

        if (e.tag != tag || !e.ok || e.count != 1) continue;
        if (e.type == T_SHORT) put16(tiff + e.value, t->big, v);
        if (e.type == T_LONG) put32(tiff + e.value, t->big, v);
    }
}

int gfx_exif_for_copy(uint8_t *tiff, size_t n, unsigned w, unsigned h)
{
    struct gfx_exif x;

    if (gfx_exif_read_tiff(tiff, n, 0, &x, NULL) != GFX_EXIF_FOUND) return -1;

    /* `x.big_endian` is said only of an orientation tag that is there. */
    int big = tiff[0] == 'M';
    struct tiff t = { tiff, n, 0, big };
    size_t ifd0 = u32(&t, 4), exif = 0;
    unsigned count = u16(&t, ifd0);

    for (unsigned i = 0; i < count; i++) {
        struct entry e = entry_at(&t, ifd0 + 2 + 12 * (size_t)i);
        uint32_t v;

        if (e.tag == TAG_EXIF_IFD && number(&t, &e, &v)) exif = v;
    }

    if (x.orientation_at) put16(tiff + x.orientation_at, big, 1);

    /* The reader has checked the IFDs it followed, this one among them. */
    if (exif) {
        set_number(tiff, &t, exif, TAG_WIDTH, w);
        set_number(tiff, &t, exif, TAG_HEIGHT, h);
    }

    if (x.thumb_bytes) __builtin_memset(tiff + x.thumb_at, 0, x.thumb_bytes);
    put32(tiff + ifd0 + 2 + 12 * (size_t)count, big, 0);
    return 0;
}

/* The values an IFD's entries point at cleared: all of them, or one tag's. */
static void wipe_values(uint8_t *tiff, const struct tiff *t, size_t ifd, unsigned tag)
{
    if (ifd < 8 || ifd + 2 > t->n) return;

    unsigned count = u16(t, ifd);

    if ((uint64_t)ifd + 2 + 12ull * count > t->n) return;

    for (unsigned i = 0; i < count; i++) {
        size_t at = ifd + 2 + 12 * (size_t)i;
        struct entry e = entry_at(t, at);

        if ((tag == 0 || e.tag == tag) && e.ok) {
            __builtin_memset(tiff + e.value, 0, (size_t)type_size(e.type) * e.count);
        }
    }
}

int gfx_exif_drop_place(uint8_t *tiff, size_t n)
{
    struct gfx_exif x;

    if (gfx_exif_read_tiff(tiff, n, 0, &x, NULL) != GFX_EXIF_FOUND) return -1;

    struct tiff t = { tiff, n, 0, tiff[0] == 'M' };
    size_t ifd0 = u32(&t, 4);
    unsigned count = u16(&t, ifd0);

    for (unsigned i = 0; i < count; ) {
        size_t at = ifd0 + 2 + 12 * (size_t)i;
        struct entry e = entry_at(&t, at);
        uint32_t v;

        if (e.tag == TAG_EXIF_IFD && number(&t, &e, &v)) wipe_values(tiff, &t, v, TAG_MAKER_NOTE);

        if (e.tag != TAG_GPS_IFD) {
            i++;
            continue;
        }

        if (number(&t, &e, &v)) wipe_values(tiff, &t, v, 0);

        /* The entries after it, and where the next IFD is, move down over it. */
        size_t after = 12 * (size_t)(count - i - 1) + 4;

        __builtin_memmove(tiff + at, tiff + at + 12, after);
        __builtin_memset(tiff + at + after, 0, 12);
        put16(tiff + ifd0, t.big, --count);

        /* Clearing a value can have changed the directory itself. */
        if (u16(&t, ifd0) != count) return -1;
    }

    return gfx_exif_read_tiff(tiff, n, 0, &x, NULL) == GFX_EXIF_FOUND && !x.has_place && !x.has_altitude ? 0 : -1;
}

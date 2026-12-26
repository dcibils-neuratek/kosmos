/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A FAT folder's entries written: a name's long pieces and its short entry. The
 * sections named are Microsoft's FAT32 File System Specification 1.03's.
 */

#include <string.h>

#include "fat_entries.h"
#include "../include/bytes.h"

struct wanted {
    uint16_t units[255];
    unsigned length;                /* UTF-16 units */
    uint8_t  basis[11];             /* the short name before its `~n` */
    unsigned base;                  /* characters of it before the extension */
    bool     exact;                 /* the short name says all of it */
};

/* The characters a short name may hold besides letters and digits - FAT
 * Directory Structure. */
static bool short_character(uint32_t c)
{
    return (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
        || (c != 0u && c < 0x80u && strchr("$%'-_@~`!(){}^#&", (int)c) != NULL);
}

/*
 * `name` as UTF-16 and as the start of a short name (The Basis-Name Generation
 * Algorithm). Returns false for a name FAT cannot hold.
 */
static bool name_want(const char *name, struct wanted *out)
{
    unsigned extension = 0u, dot;

    memset(out, 0, sizeof *out);
    memset(out->basis, ' ', sizeof out->basis);
    out->exact = true;
    out->length = dot = fat_name_units(name, out->units);

    /* The extension's dot is the last, unless it begins the name. */
    for (unsigned i = 1; i < out->length; i++) {
        dot = out->units[i] == '.' ? i : dot;
    }

    for (unsigned i = 0; i < out->length; i++) {
        uint16_t c = out->units[i], up = c >= 'a' && c <= 'z' ? c - 'a' + 'A' : c;
        uint8_t put = short_character(up) ? (uint8_t)up : '_';

        if (i == dot) {
            continue;
        }

        if (up != c || !short_character(c)) {
            out->exact = false;
        }

        if (up == ' ' || up == '.' || (c >= 0xDC00u && c < 0xE000u)) {
            continue;
        }

        if (i > dot && extension < 3u) {
            out->basis[8u + extension++] = put;
        } else if (i < dot && out->base < 8u) {
            out->basis[out->base++] = put;
        } else {
            out->exact = false;
        }
    }

    if (out->base == 0u) {
        out->basis[out->base++] = '_';
        out->exact = false;
    }

    return out->length > 0u;
}

/* `basis` with the tail `~number`, in `to` (The Numeric-Tail Generation
 * Algorithm). */
static void name_numbered(const struct wanted *want, uint32_t number, uint8_t *to)
{
    char digits[8];
    unsigned n = 0u, base;

    memcpy(to, want->basis, 11u);

    do {
        digits[n++] = (char)('0' + number % 10u);
        number /= 10u;
    } while (number != 0u);

    base = want->base < 7u - n ? want->base : 7u - n;
    to[base++] = '~';

    while (n > 0u) {
        to[base++] = (uint8_t)digits[--n];
    }

    while (base < 8u) {
        to[base++] = ' ';
    }
}

/* The number `n` for which `name_numbered` would make the short name `e`, or
 * 0. */
static uint32_t name_number(const struct wanted *want, const uint8_t *e)
{
    uint32_t number = 0u;
    uint8_t made[11];

    for (unsigned i = 0; i < 8u; i++) {
        if (e[i] == '~') {
            number = 0u;
            for (i++; i < 8u && e[i] >= '0' && e[i] <= '9'; i++) {
                number = number * 10u + (e[i] - '0');
            }
            i--;
        }
    }

    if (number == 0u || number >= FAT_DIR_ENTRIES) {
        return 0u;
    }

    name_numbered(want, number, made);
    return memcmp(made, e, 11u) == 0 ? number : 0u;
}

static enum fat_wrote look(struct fat_writer *w, const struct fat_chain *dir,
                           struct fat_look *l)
{
    const struct wanted *want = l->want;
    struct fat_names names;
    uint32_t set = 0u, index;
    bool ended = false;

    fat_names_clear(&names);

    if (want != NULL) {
        memset(w->numbers, 0, sizeof w->numbers);
    }

    for (index = 0u; !ended; index++) {
        struct fat_dirent e;
        enum fat_step step;
        uint8_t *at;

        TRY(fat_dir_at(w, dir, index, &at));

        if (at == NULL) {
            fat_look_count(l, index, true, true);
            break;
        }

        step = fat_dirent_step(w->v, at, &names, &e);
        ended = step == FAT_STEP_END;
        fat_look_count(l, index, ended || at[0] == 0xE5u, ended);

        if (step == FAT_STEP_PIECE && (at[0] & 0x40u) != 0u) {
            set = index;
        }

        if (step != FAT_STEP_ENTRY) {
            continue;
        }

        l->entries++;

        if (want != NULL) {
            uint32_t number = name_number(want, at);

            w->numbers[number / 8u] |= (uint8_t)(1u << number % 8u);
            l->short_taken = l->short_taken || memcmp(at, want->basis, 11u) == 0;
        }

        if (l->name != NULL && !l->found
            && (fat_name_matches(l->name, e.name) || fat_name_matches(l->name, e.short_name))) {
            l->found = true;
            l->entry = e;
            l->place.dir = *dir;
            l->place.first = e.long_name ? set : index;
            l->place.count = index - l->place.first + 1u;
        }
    }

    return FAT_WROTE;
}

/* Piece `ordinal` of a long name, from 1, in `e` - FAT Long Directory Entries. */
static void long_piece(const struct wanted *want, unsigned ordinal, unsigned pieces,
                       uint8_t checksum, uint8_t *e)
{
    static const uint8_t at[13] = { 1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30 };

    memset(e, 0, ENTRY);
    e[0] = (uint8_t)(ordinal | (ordinal == pieces ? 0x40u : 0u));
    e[11] = FAT_ATTR_LONG_NAME;
    e[13] = checksum;

    for (unsigned i = 0; i < 13u; i++) {
        unsigned unit = (ordinal - 1u) * 13u + i;

        put_le16(e + at[i], unit < want->length ? want->units[unit]
                            : unit == want->length ? 0u : 0xFFFFu);
    }
}

/* The short entry `at` pointing where `e` does, stamped with the time. */
static void short_point(const struct fat_writer *w, uint8_t *at, const struct fat_dirent *e)
{
    put_le16(at + 26, (uint16_t)e->first_cluster);
    put_le16(at + 20, w->v->kind == FAT_32 ? (uint16_t)(e->first_cluster >> 16) : 0u);
    put_le32(at + 28, e->directory ? 0u : (uint32_t)e->size);
}

static void short_stamp(const struct fat_writer *w, uint8_t *at)
{
    put_le16(at + 18, w->date);         /* DIR_LstAccDate */
    put_le16(at + 22, w->time);         /* DIR_WrtTime */
    put_le16(at + 24, w->date);         /* DIR_WrtDate */
}

static enum fat_wrote add(struct fat_writer *w, struct fat_folder *dir, const char *name,
                          const struct fat_dirent *e, const uint8_t *main,
                          const struct fat_place *same, struct fat_place *place)
{
    struct wanted want;
    struct fat_look l = { .name = name, .want = &want };
    uint8_t body[ENTRY] = { 0 };
    unsigned pieces, count;

    if (!name_want(name, &want)) {
        return FAT_WROTE_NAME;
    }

    pieces = (want.length + 12u) / 13u;
    l.room = pieces + 1u;
    TRY(look(w, &dir->at, &l));

    if (l.found && !(same != NULL && same->dir.first == dir->at.first
                     && same->first == l.place.first)) {
        return FAT_WROTE_EXISTS;
    }

    if (main != NULL) {
        memcpy(body, main, ENTRY);
        body[12] = 0u;                  /* DIR_NTRes: the old name's case */
    } else {
        body[11] = e->attributes;
        put_le16(body + 14, w->time);   /* DIR_CrtTime, DIR_CrtDate */
        put_le16(body + 16, w->date);
        short_stamp(w, body);
    }
    short_point(w, body, e);

    if (want.exact && !l.short_taken) {
        memcpy(body, want.basis, 11u);
        pieces = 0u;
    } else {
        uint32_t number = 1u;

        while (number < FAT_DIR_ENTRIES
               && (w->numbers[number / 8u] >> number % 8u & 1u) != 0u) {
            number++;
        }

        if (number == FAT_DIR_ENTRIES) {
            return FAT_WROTE_FULL;
        }
        name_numbered(&want, number, body);
    }

    count = pieces + 1u;
    TRY(fat_dir_ready(w, dir, &l, count));

    for (unsigned i = 0; i < count; i++) {
        uint8_t *at;

        TRY(fat_dir_at(w, &dir->at, l.free_at + i, &at));

        if (at == NULL) {
            return FAT_WROTE_DAMAGED;
        }

        if (i < pieces) {
            long_piece(&want, pieces - i, pieces, fat_short_checksum(body), at);
        } else {
            memcpy(at, body, ENTRY);
        }

        /* One write a sector: most sets land whole or not at all. */
        if (i + 1u == count || fat_dir_sector_ends(w, l.free_at + i)) {
            TRY(fat_dir_put(w));
        }
    }

    *place = (struct fat_place){ dir->at, l.free_at, count };
    return FAT_WROTE;
}

static enum fat_wrote update(struct fat_writer *w, const struct fat_place *place,
                             const struct fat_dirent *e)
{
    uint8_t *at;

    TRY(fat_dir_at(w, &place->dir, place->first + place->count - 1u, &at));

    if (at == NULL) {
        return FAT_WROTE_DAMAGED;
    }

    short_point(w, at, e);
    short_stamp(w, at);
    at[11] |= FAT_ATTR_ARCHIVE;
    return fat_dir_put(w);
}

static uint32_t main_entry(uint32_t count)
{
    return count - 1u;
}

const struct fat_entries fat_entries_fat = {
    FAT_DIR_ENTRIES, look, add, update, main_entry,
};

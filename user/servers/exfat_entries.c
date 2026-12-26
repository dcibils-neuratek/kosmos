/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * An exFAT folder's entries written: a set of a File entry, its Stream Extension
 * and its File Names, tied by a checksum. The sections named are Microsoft's
 * exFAT file system specification's.
 */

#include <string.h>

#include "exfat_decode.h"
#include "fat_entries.h"
#include "../include/bytes.h"

#define NAME_UNITS 15u                  /* in one File Name entry, 7.7.3 */
#define SET_MAX    (2u + (EXFAT_NAME_UNITS + NAME_UNITS - 1u) / NAME_UNITS)

struct wanted {
    uint16_t units[EXFAT_NAME_UNITS];
    unsigned length;
};

/* Whether `name` is the name wanted, by the volume's own up-case table. */
static bool same_name(const struct fat_writer *w, const struct wanted *want, const char *name)
{
    uint16_t units[EXFAT_NAME_UNITS];

    if (fat_name_units(name, units) != want->length) {
        return false;
    }

    for (unsigned i = 0; i < want->length; i++) {
        if (w->upper[units[i]] != w->upper[want->units[i]]) {
            return false;
        }
    }

    return true;
}

static enum fat_wrote look(struct fat_writer *w, const struct fat_chain *dir,
                           struct fat_look *l)
{
    struct exfat_set set;
    struct wanted want = { .length = 0u };
    uint32_t first = 0u;
    bool ended = false;

    exfat_set_clear(&set);

    if (l->name != NULL) {
        want.length = fat_name_units(l->name, want.units);
    }

    for (uint32_t index = 0u; !ended; index++) {
        struct fat_dirent e;
        enum fat_step step;
        uint8_t *at;

        TRY(fat_dir_at(w, dir, index, &at));

        if (at == NULL) {
            fat_look_count(l, index, true, true);
            break;
        }

        step = exfat_dirent_step(w->v, at, &set, &e);
        ended = step == FAT_STEP_END;

        /* A set's first two entries change together, so they go in one sector:
         * room does not begin at a sector's last. */
        if (l->run == 0u && !l->roomy && !ended && fat_dir_sector_ends(w, index)) {
            fat_look_count(l, index, false, false);
        } else {
            fat_look_count(l, index, (at[0] & 0x80u) == 0u, ended);
        }

        if (at[0] == 0x85u) {
            first = index;
        }

        if (step != FAT_STEP_ENTRY) {
            continue;
        }

        l->entries++;

        if (want.length > 0u && !l->found && same_name(w, &want, e.name)) {
            l->found = true;
            l->entry = e;
            l->place = (struct fat_place){ *dir, first, index - first + 1u };
        }
    }

    return FAT_WROTE;
}

/* NameHash, 7.6.4: of the name in capitals, a byte at a time. */
static uint16_t name_hash(const struct fat_writer *w, const struct wanted *want)
{
    uint16_t hash = 0u;

    for (unsigned i = 0; i < want->length * 2u; i++) {
        uint16_t unit = w->upper[want->units[i / 2u]];

        hash = (uint16_t)((hash << 15 | hash >> 1) + (i % 2u == 0u ? unit & 0xFFu : unit >> 8));
    }

    return hash;
}

/* The File and Stream entries pointing where `e` does. */
static void point(uint8_t *stream, const struct fat_dirent *e)
{
    /* GeneralSecondaryFlags, 6.4.2: AllocationPossible, and NoFatChain. */
    stream[1] = e->contiguous ? 0x03u : 0x01u;
    put_le64(stream + 8, e->valid_size);
    put_le32(stream + 20, e->first_cluster);
    put_le64(stream + 24, e->size);
}

static void stamp(const struct fat_writer *w, uint8_t *file)
{
    uint32_t now = (uint32_t)w->date << 16 | w->time;

    put_le32(file + 12, now);           /* LastModifiedTimestamp */
    put_le32(file + 16, now);           /* LastAccessedTimestamp */
    file[21] = file[23] = file[24] = 0u;    /* its 10 ms, and no known UTC offset */
}

/* SetChecksum, 6.3.3, over the `count` entries at `set`. */
static void checksum(uint8_t *set, uint32_t count)
{
    uint16_t sum = 0u;

    for (uint32_t i = 0; i < count; i++) {
        sum = exfat_entry_checksum(sum, set + i * ENTRY, i == 0u);
    }

    put_le16(set + 2, sum);
}

/* The first `count` entries of the set at `place` written. */
static enum fat_wrote set_put(struct fat_writer *w, const struct fat_place *place,
                              const uint8_t *set, uint32_t count)
{
    for (uint32_t i = 0; i < count; i++) {
        uint8_t *at;

        TRY(fat_dir_at(w, &place->dir, place->first + i, &at));

        if (at == NULL) {
            return FAT_WROTE_DAMAGED;
        }
        memcpy(at, set + i * ENTRY, ENTRY);

        if (i + 1u == count || fat_dir_sector_ends(w, place->first + i)) {
            TRY(fat_dir_put(w));
        }
    }

    return FAT_WROTE;
}

static enum fat_wrote add(struct fat_writer *w, struct fat_folder *dir, const char *name,
                          const struct fat_dirent *e, const uint8_t *main,
                          const struct fat_place *same, struct fat_place *place)
{
    struct wanted want;
    struct fat_look l = { .name = name };
    uint8_t set[SET_MAX * ENTRY] = { 0 };
    uint8_t *stream = set + ENTRY;
    uint32_t count;

    want.length = fat_name_units(name, want.units);

    if (want.length == 0u) {
        return FAT_WROTE_NAME;
    }

    count = 2u + (want.length + NAME_UNITS - 1u) / NAME_UNITS;
    l.room = count;
    TRY(look(w, &dir->at, &l));

    if (l.found && !(same != NULL && same->dir.first == dir->at.first
                     && same->first == l.place.first)) {
        return FAT_WROTE_EXISTS;
    }

    if (main != NULL) {
        memcpy(set, main, ENTRY);
    } else {
        set[0] = 0x85u;
        put_le16(set + 4, e->attributes);
        put_le32(set + 8, (uint32_t)w->date << 16 | w->time);   /* CreateTimestamp */
        stamp(w, set);
    }
    set[1] = (uint8_t)(count - 1u);     /* SecondaryCount */

    stream[0] = 0xC0u;
    stream[3] = (uint8_t)want.length;
    put_le16(stream + 4, name_hash(w, &want));
    point(stream, e);

    for (unsigned i = 0; i < want.length; i++) {
        put_le16(set + (2u + i / NAME_UNITS) * ENTRY + 2u + i % NAME_UNITS * 2u, want.units[i]);
    }

    for (uint32_t i = 2; i < count; i++) {
        set[i * ENTRY] = 0xC1u;
    }

    checksum(set, count);
    TRY(fat_dir_ready(w, dir, &l, count));
    *place = (struct fat_place){ dir->at, l.free_at, count };
    return set_put(w, place, set, count);
}

static enum fat_wrote update(struct fat_writer *w, const struct fat_place *place,
                             const struct fat_dirent *e)
{
    uint8_t set[SET_MAX * ENTRY];

    if (place->count > SET_MAX) {
        return FAT_WROTE_DAMAGED;
    }

    for (uint32_t i = 0; i < place->count; i++) {
        uint8_t *at;

        TRY(fat_dir_at(w, &place->dir, place->first + i, &at));

        if (at == NULL) {
            return FAT_WROTE_DAMAGED;
        }
        memcpy(set + i * ENTRY, at, ENTRY);
    }

    if (!e->directory) {
        set[4] |= FAT_ATTR_ARCHIVE;
    }
    stamp(w, set);
    point(set + ENTRY, e);
    checksum(set, place->count);
    return set_put(w, place, set, 2u);
}

static uint32_t main_entry(uint32_t count)
{
    (void)count;
    return 0u;
}

const struct fat_entries fat_entries_exfat = {
    EXFAT_DIR_ENTRIES, look, add, update, main_entry,
};

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#include <stdlib.h>
#include <string.h>

#include "drives_change.h"
#include "../include/kosmos.h"

#define SECTOR 512u

static const struct change_drive *drive;
static struct change *changes;

void change_begin(const struct change_drive *d)
{
    drive = d;
}

struct change *change_found(uint32_t unit, uint64_t first, const struct fat_volume *fat,
                            uint32_t free)
{
    uint32_t sector, offset;
    uint8_t at[SECTOR], bit;
    struct change *c;

    for (c = changes; c != NULL; c = c->next) {
        if (c->unit == unit && c->first == first) {
            c->seen = true;
            return c;
        }
    }

    c = calloc(1, sizeof *c);

    if (c == NULL) {
        return NULL;
    }

    c->unit = unit;
    c->first = first;
    c->fat = *fat;
    c->free = free;
    c->seen = true;

    fat_mark_place(fat, &sector, &offset, &bit);
    c->was_pulled = drive->read(unit, first + (uint64_t)sector * (fat->bytes_per_sector / SECTOR),
                                1u, at)
                 && !fat_mark_clean(fat, at[offset]);

    c->next = changes;
    changes = c;
    return c;
}

void change_forget(void)
{
    for (struct change **at = &changes; *at != NULL; ) {
        struct change *c = *at;

        if (c->seen) {
            c->seen = false;
            at = &c->next;
        } else {
            *at = c->next;
            free(c->writer);
            free(c);
        }
    }
}

uint32_t change_free(const struct change *c)
{
    return c->free == 0xFFFFFFFFu || c->writer == NULL
         ? c->free : (uint32_t)(c->free - c->writer->taken);
}

/* The writer's sectors are the volume's, and the drive's are 512 bytes. */
static uint64_t sector_at(const struct change *c, uint64_t sector)
{
    return c->first + sector * (c->fat.bytes_per_sector / SECTOR);
}

static bool volume_read(void *ctx, uint64_t sector, uint32_t count, uint8_t *to)
{
    const struct change *c = ctx;

    return drive->read(c->unit, sector_at(c, sector),
                       count * (c->fat.bytes_per_sector / SECTOR), to);
}

static bool volume_write(void *ctx, uint64_t sector, uint32_t count, const uint8_t *from)
{
    const struct change *c = ctx;

    return sector + count <= c->fat.total_sectors
        && drive->write(c->unit, sector_at(c, sector),
                        count * (c->fat.bytes_per_sector / SECTOR), from);
}

static uint32_t code_of(enum fat_wrote r)
{
    switch (r) {
    case FAT_WROTE:           return DRIVES_OK;
    case FAT_WROTE_FULL:      return DRIVES_ERR_FULL;
    case FAT_WROTE_EXISTS:    return DRIVES_ERR_EXISTS;
    case FAT_WROTE_NAME:      return DRIVES_ERR_NAME;
    case FAT_WROTE_TOO_BIG:   return DRIVES_ERR_TOO_BIG;
    case FAT_WROTE_NOT_EMPTY: return DRIVES_ERR_NOT_EMPTY;
    case FAT_WROTE_PLACE:     return DRIVES_ERR_NO_PATH;
    case FAT_WROTE_DEVICE:    return DRIVES_ERR_WRITE;
    case FAT_WROTE_DAMAGED:   break;
    }
    return DRIVES_ERR_DAMAGED;
}

/* DOS's date and time (FAT Directory Structure), in UTC. */
static void stamp(struct fat_writer *w)
{
    uint64_t now = drive->epoch();
    uint32_t days = (uint32_t)(now / 86400u), left = (uint32_t)(now % 86400u);
    uint32_t era, of_era, year_of_era, of_year, month, year;

    /* The first day a FAT date can say, when there is no clock. */
    if (now < 315532800u) {
        w->date = 1u << 5 | 1u;
        w->time = 0u;
        return;
    }

    /* Days since 1 March of year 0, in eras of 400 years. */
    days += 719468u;
    era = days / 146097u;
    of_era = days % 146097u;
    year_of_era = (of_era - of_era / 1460u + of_era / 36524u - of_era / 146096u) / 365u;
    of_year = of_era - (365u * year_of_era + year_of_era / 4u - year_of_era / 100u);
    month = (5u * of_year + 2u) / 153u;
    days = of_year - (153u * month + 2u) / 5u + 1u;
    month = month < 10u ? month + 3u : month - 9u;
    year = era * 400u + year_of_era + (month <= 2u ? 1u : 0u);

    w->date = (uint16_t)((year - 1980u) << 9 | month << 5 | days);
    w->time = (uint16_t)(left / 3600u << 11 | left / 60u % 60u << 5 | left % 60u / 2u);
}

/* The writer ready, and the volume marked as in use before it is changed. */
static uint32_t change_ready(struct change *c)
{
    struct fat_disk disk = { c, volume_read, volume_write };
    enum fat_wrote r;

    if (c->writer == NULL) {
        c->writer = malloc(sizeof *c->writer);

        if (c->writer == NULL) {
            return DRIVES_ERR_MEMORY;
        }

        r = fat_writer_begin(c->writer, &c->fat, &disk);

        if (r != FAT_WROTE) {
            free(c->writer);
            c->writer = NULL;
            return code_of(r);
        }
    }

    if (!c->marked) {
        r = fat_write_mark(c->writer, false, 0u);

        if (r != FAT_WROTE) {
            return code_of(r);
        }
        c->marked = true;
    }

    stamp(c->writer);
    return DRIVES_OK;
}

/*
 * The folder `path` is in, and the name at its end, which is empty when `path`
 * is the volume itself. A path through the folder whose first cluster is `not`
 * is refused, unless `not` is 0.
 */
static uint32_t folder_find(struct change *c, char *path, uint32_t not,
                            struct fat_folder *dir, char **name)
{
    memset(dir, 0, sizeof *dir);

    for (;;) {
        struct fat_place place;
        struct fat_dirent e;
        enum fat_wrote r;
        char *slash;

        while (*path == '/') {
            path++;
        }

        slash = strchr(path, '/');
        *name = path;

        if (slash == NULL) {
            return DRIVES_OK;
        }

        *slash = '\0';
        path = slash + 1;

        if (path[strspn(path, "/")] == '\0') {
            return DRIVES_OK;           /* only slashes after the name */
        }

        r = fat_write_find(c->writer, dir, *name, &place, &e);

        if (r != FAT_WROTE) {
            return code_of(r);
        }

        if (!e.directory) {
            return DRIVES_ERR_NOT_DIR;
        }

        if (not != 0u && e.first_cluster == not) {
            return DRIVES_ERR_INSIDE;
        }

        *dir = fat_folder_of(&c->fat, &place, &e);
    }
}

static uint32_t file_write(struct change *c, struct fat_folder *dir, const char *name,
                           const struct drives_request *req, const uint8_t *bytes)
{
    struct fat_place place;
    struct fat_dirent e;
    enum fat_wrote r = fat_write_find(c->writer, dir, name, &place, &e);

    if (r == FAT_WROTE && e.directory) {
        return DRIVES_ERR_IS_DIR;
    }

    if (r == FAT_WROTE && (req->flags & DRIVES_EMPTY) != 0u) {
        return code_of(fat_write_replace(c->writer, &place, &e, bytes, req->length));
    }

    if (r == FAT_WROTE_PLACE && (req->flags & DRIVES_CREATE) != 0u) {
        r = fat_write_make(c->writer, dir, name, false, &place, &e);
    }

    if (r == FAT_WROTE) {
        r = fat_write_bytes(c->writer, &place, &e, req->at, bytes, req->length);
        return r == FAT_WROTE_PLACE ? DRIVES_ERR_PLACE : code_of(r);
    }

    return code_of(r);
}

static uint32_t entry_rename(struct change *c, struct fat_folder *dir, const char *name,
                             char *to)
{
    struct fat_folder there = *dir;
    struct fat_place place;
    struct fat_dirent e;
    enum fat_wrote r = fat_write_find(c->writer, dir, name, &place, &e);
    uint32_t code;

    if (r != FAT_WROTE) {
        return code_of(r);
    }

    if (strchr(to, '/') != NULL) {
        code = folder_find(c, to, e.directory ? e.first_cluster : 0u, &there, &to);

        if (code != DRIVES_OK) {
            return code;
        }
    }

    if (strlen(to) >= DRIVES_NAME_BYTES) {
        return DRIVES_ERR_NAME;
    }

    return code_of(fat_write_rename(c->writer, &place, &e, &there, to));
}

uint32_t change_make(struct change *c, const struct drives_request *req, char *path,
                     const uint8_t *bytes, char *to)
{
    uint32_t code = change_ready(c);
    struct fat_folder dir;
    struct fat_place place;
    struct fat_dirent e;
    enum fat_wrote r;
    char *name;

    if (code == DRIVES_OK) {
        code = folder_find(c, path, 0u, &dir, &name);
    }

    c->busy = c->marked;
    c->wrote_at = kosmos_ticks();

    if (code != DRIVES_OK) {
        return code;
    }

    if (*name == '\0') {
        return DRIVES_ERR_IS_DIR;
    }

    /* A listing shows no more of a name than this. */
    if (strlen(name) >= DRIVES_NAME_BYTES) {
        return DRIVES_ERR_NAME;
    }

    switch (req->op) {
    case DRIVES_OP_WRITE:
        code = file_write(c, &dir, name, req, bytes);
        break;
    case DRIVES_OP_MKDIR:
        code = code_of(fat_write_make(c->writer, &dir, name, true, &place, &e));
        break;
    case DRIVES_OP_REMOVE:
        r = fat_write_find(c->writer, &dir, name, &place, &e);
        code = code_of(r == FAT_WROTE ? fat_write_remove(c->writer, &place, &e) : r);
        break;
    case DRIVES_OP_RENAME:
        code = entry_rename(c, &dir, name, to);
        break;
    default:
        code = DRIVES_ERR_BAD_OP;
    }

    c->wrote_at = kosmos_ticks();
    return code;
}

uint32_t change_put_away(struct change *c, bool ejected)
{
    bool cleans = ejected || !c->was_pulled;
    uint32_t code;

    if (!c->busy && !(ejected && c->was_pulled)) {
        return DRIVES_OK;
    }

    c->busy = false;

    /* Everything else has to be on the stick before the mark says so. */
    if (!drive->flush(c->unit)) {
        return DRIVES_ERR_WRITE;
    }

    if (!cleans) {
        return DRIVES_OK;
    }

    code = change_ready(c);

    if (code != DRIVES_OK) {
        return code;
    }

    c->marked = false;

    if (fat_write_mark(c->writer, true, change_free(c)) != FAT_WROTE
        || !drive->flush(c->unit)) {
        return DRIVES_ERR_WRITE;
    }

    c->was_pulled = false;
    return DRIVES_OK;
}

bool change_rest(uint64_t quiet)
{
    bool more = false;

    for (struct change *c = changes; c != NULL; c = c->next) {
        if (c->busy && kosmos_ticks() - c->wrote_at >= quiet) {
            (void)change_put_away(c, false);
        }
        more = more || c->busy;
    }

    return more;
}

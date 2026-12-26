/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_DRIVES_CHANGE_H
#define KOSMOS_SERVERS_DRIVES_CHANGE_H

/*
 * What the drive server writes on a stick (`docs/drivewrite.md`): the changes a
 * program asks for, made with `fat_write.c`, and what is remembered about each
 * volume from one scan of the drives to the next. `drives.c` finds the volumes
 * and moves the sectors.
 */

#include "fat_write.h"
#include "../include/drivesproto.h"

/* Sectors of 512 bytes moved between memory and the drive `unit`. */
struct change_drive {
    bool (*read)(uint32_t unit, uint64_t lba, uint32_t count, uint8_t *to);
    bool (*write)(uint32_t unit, uint64_t lba, uint32_t count, const uint8_t *from);
    bool (*flush)(uint32_t unit);
    uint64_t (*epoch)(void);        /* seconds since 1970, or 0 for no clock */
};

/* A volume that can be written, kept while its stick is in. */
struct change {
    struct change *next;
    uint32_t unit;                  /* the USB driver never gives one twice */
    uint64_t first;                 /* its first sector on the stick */
    struct fat_volume fat;
    uint32_t free;                  /* clusters, 0xFFFFFFFF for not known */
    bool     was_pulled;            /* it was not put away when it came */
    bool     told;                  /* and a person has been told */
    bool     seen;                  /* the last scan found it */
    bool     marked;                /* the volume says it is in use */
    bool     busy;                  /* changed since it was last put away */
    uint64_t wrote_at;              /* the counter at the last change */
    struct fat_writer *writer;      /* NULL before the first change */
};

void change_begin(const struct change_drive *drive);

/* The volume at `first` of `unit`, found by a scan: remembered from before, or
 * new. NULL for no memory. */
struct change *change_found(uint32_t unit, uint64_t first, const struct fat_volume *fat,
                            uint32_t free);

/* Forgets the volumes that no `change_found` named since the last call. */
void change_forget(void);

/* The clusters free now, or 0xFFFFFFFF. */
uint32_t change_free(const struct change *c);

/* The change `req` asks for, on `path` inside the volume. `bytes` are a write's.
 * `to` is a rename's: a name, or a path inside the same volume. Returns
 * DRIVES_OK or a DRIVES_ERR_*. Both paths are cut up as they are read. */
uint32_t change_make(struct change *c, const struct drives_request *req, char *path,
                     const uint8_t *bytes, char *to);

/* The volume put away: written out, and marked so with its free space counted.
 * One that came without being put away keeps saying so until it is ejected, so
 * that another computer can still offer to check it. */
uint32_t change_put_away(struct change *c, bool ejected);

/* Puts away every volume with no change for `quiet` of the counter's ticks.
 * True while there are others to come back for. */
bool change_rest(uint64_t quiet);

#endif /* KOSMOS_SERVERS_DRIVES_CHANGE_H */

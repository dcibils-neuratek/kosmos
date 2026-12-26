/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_FAT_ENTRIES_H
#define KOSMOS_SERVERS_FAT_ENTRIES_H

/*
 * Between the files that write a FAT volume: `fat_write.c` has the clusters and
 * the operations, `fat_entries.c` and `exfat_entries.c` a folder's entries as
 * each kind keeps them.
 */

#include "fat_write.h"

#define TRY(call) do { enum fat_wrote r_ = (call); if (r_ != FAT_WROTE) return r_; } while (0)

#define ENTRY FAT_DIRENT_BYTES

/* What one pass over a folder looks for. */
struct fat_look {
    const char *name;               /* an entry called this, or NULL */
    unsigned room;                  /* how many free entries together, or 0 */
    const void *want;               /* the entries' own: the name being added */

    bool found;
    struct fat_place place;
    struct fat_dirent entry;

    uint32_t free_at;               /* where the room begins */
    uint32_t end;                   /* the first entry never used */
    uint32_t entries;               /* files and folders seen */
    bool     short_taken;           /* FAT: the exact short name is there */
    uint32_t run;                   /* free entries together, up to this one */
    bool     roomy;
};

struct fat_entries {
    uint32_t most;                  /* entries a folder may have */

    enum fat_wrote (*look)(struct fat_writer *w, const struct fat_chain *dir,
                           struct fat_look *l);

    /* A set for `name` pointing where `e` does. `main` is the old set's main
     * entry when one is renamed, or NULL. `same` is where that set is. */
    enum fat_wrote (*add)(struct fat_writer *w, struct fat_folder *dir, const char *name,
                          const struct fat_dirent *e, const uint8_t *main,
                          const struct fat_place *same, struct fat_place *place);

    /* The set's cluster and size, brought up to date with `e`. */
    enum fat_wrote (*update)(struct fat_writer *w, const struct fat_place *place,
                             const struct fat_dirent *e);

    /* Which of a set's `count` entries is its main one, which goes last on FAT
     * and first on exFAT. */
    uint32_t (*main)(uint32_t count);
};

extern const struct fat_entries fat_entries_fat, fat_entries_exfat;

/* The entry `index` of `dir`, its sector read in. `*at` is NULL past its end. */
enum fat_wrote fat_dir_at(struct fat_writer *w, const struct fat_chain *dir,
                          uint32_t index, uint8_t **at);

/* The sector `fat_dir_at` last read, written back. */
enum fat_wrote fat_dir_put(struct fat_writer *w);

/* Whether entry `index` is the last in its sector. */
bool fat_dir_sector_ends(const struct fat_writer *w, uint32_t index);

/* Entry `index` counted in `l`: free or not, and whether it ends the folder. */
void fat_look_count(struct fat_look *l, uint32_t index, bool free, bool end);

/* The room `l` found made ready for its `count` entries, the folder grown when
 * it has to be. */
enum fat_wrote fat_dir_ready(struct fat_writer *w, struct fat_folder *dir,
                             const struct fat_look *l, uint32_t count);

/* `name` as UTF-16. Returns its units, at most 255, or 0 for a name that FAT
 * and exFAT cannot hold. */
unsigned fat_name_units(const char *name, uint16_t *units);

#endif /* KOSMOS_SERVERS_FAT_ENTRIES_H */

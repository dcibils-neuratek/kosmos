/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_FAT_WRITE_H
#define KOSMOS_SERVERS_FAT_WRITE_H

/*
 * FAT16, FAT32 and exFAT written (`docs/drivewrite.md`): files and folders made,
 * filled, renamed and removed. Pure, as `fat_decode.c` is: the caller gives a
 * way to read and write sectors, so `tools/test_fatwrite.py` runs this on
 * volumes the Mac made and has the Mac's fsck check them after.
 *
 * Every operation writes in the order that keeps the other files whole when a
 * stick is pulled out: a file's bytes, then the table, then the entry naming
 * it. A removal goes the other way. What can be left behind is clusters that
 * no entry names.
 */

#include "fat_decode.h"

/* The table's sectors held in memory at once. */
#define FAT_TABLE_WINDOW  65536u

/* The most entries a folder may have: 2 MB of 32 bytes, and exFAT's 256 MB. */
#define FAT_DIR_ENTRIES   65536u
#define EXFAT_DIR_ENTRIES 8388608u

enum fat_wrote {
    FAT_WROTE,
    FAT_WROTE_FULL,             /* no free clusters, or no room in the folder */
    FAT_WROTE_EXISTS,           /* the folder has that name already */
    FAT_WROTE_NAME,             /* a name FAT cannot hold */
    FAT_WROTE_TOO_BIG,          /* a file of 4 GB or more */
    FAT_WROTE_NOT_EMPTY,        /* a folder with something in it */
    FAT_WROTE_PLACE,            /* a write that starts past the file's end */
    FAT_WROTE_DEVICE,           /* the drive refused a read or a write */
    FAT_WROTE_DAMAGED,          /* a chain that leads nowhere */
};

/* The drive. Sectors are the volume's, of `bytes_per_sector`. */
struct fat_disk {
    void *ctx;
    bool (*read)(void *ctx, uint64_t sector, uint32_t count, uint8_t *to);
    bool (*write)(void *ctx, uint64_t sector, uint32_t count, const uint8_t *from);
};

/* A chain of clusters: its first, 0 for the root folder's, and how many follow
 * each other in a row with nothing in the table (exFAT's NoFatChain), or 0 when
 * the table links them. */
struct fat_chain {
    uint32_t first;
    uint32_t run;
};

/* Where an entry is: its folder, which of the folder's 32-byte entries its set
 * begins at, and how many it has. */
struct fat_place {
    struct fat_chain dir;
    uint32_t first;
    uint32_t count;
};

/* A folder: its clusters, their bytes, and where its own entry is. The root is
 * all zeros. exFAT keeps a folder's size in its entry. */
struct fat_folder {
    struct fat_chain at;
    uint64_t size;
    struct fat_place place;
};

/* The cluster last reached in a chain, so that going on from it does not begin
 * at the chain's start. */
struct fat_walk {
    uint32_t first, index, cluster;
};

struct fat_entries;                     /* how the volume writes its entries */

struct fat_writer {
    const struct fat_volume *v;
    const struct fat_entries *entries;
    struct fat_disk disk;
    uint16_t date, time;            /* stamped on what is written, as DIR_WrtDate */
    int64_t  taken;                 /* clusters taken less those given back */
    uint32_t next_free;             /* where to look for a free cluster */

    struct fat_walk file_walk, dir_walk, bits_walk;

    uint32_t window;                /* the table's sector `table` begins at */
    uint32_t window_sectors;        /* 0 while it holds nothing */
    uint32_t dirty_from, dirty_to;  /* changed sectors of it, `to` excluded */
    uint8_t  table[FAT_TABLE_WINDOW];

    uint64_t dir_sector;            /* which sector `dir` holds, 0 for none */
    uint8_t  dir[4096];
    uint8_t  numbers[FAT_DIR_ENTRIES / 8u];     /* `~n` tails taken */

    struct fat_chain bits;          /* exFAT's allocation bitmap */
    uint64_t bits_sector;           /* which sector of it `bitmap` holds, 0 for none */
    bool     bits_dirty;
    uint8_t  bitmap[4096];
    uint16_t upper[65536];          /* exFAT's up-case table */
};

/* Ready to write the volume `v`. Reads what an exFAT volume keeps in its root. */
enum fat_wrote fat_writer_begin(struct fat_writer *w, const struct fat_volume *v,
                                const struct fat_disk *disk);

/* The folder that the entry `e` at `place` names. */
struct fat_folder fat_folder_of(const struct fat_volume *v, const struct fat_place *place,
                                const struct fat_dirent *e);

/* The entry called `name` in the folder `dir`, which is brought up to date by
 * what is written in it. FAT_WROTE_PLACE when there
 * is none. */
enum fat_wrote fat_write_find(struct fat_writer *w, struct fat_folder *dir,
                              const char *name,
                              struct fat_place *place, struct fat_dirent *out);

/* A new empty file, or an empty folder, called `name` in `dir`. */
enum fat_wrote fat_write_make(struct fat_writer *w, struct fat_folder *dir,
                              const char *name,
                              bool directory, struct fat_place *place,
                              struct fat_dirent *out);

/* `length` bytes at `at` of the file `e`, which grows when they pass its end.
 * `at` is at most its size. `e` is brought up to date. */
enum fat_wrote fat_write_bytes(struct fat_writer *w, const struct fat_place *place,
                               struct fat_dirent *e, uint64_t at,
                               const uint8_t *bytes, uint32_t length);

/* The file `e` with these bytes in place of its own. The old ones stay on the
 * volume until the new are, so there has to be room for both. `e` is of no use
 * after a failure. */
enum fat_wrote fat_write_replace(struct fat_writer *w, const struct fat_place *place,
                                 struct fat_dirent *e, const uint8_t *bytes,
                                 uint32_t length);

/* The entry at `place` under another name, in the same folder or another.
 * The caller makes sure a folder is not moved inside itself. */
enum fat_wrote fat_write_rename(struct fat_writer *w, const struct fat_place *place,
                                const struct fat_dirent *e, struct fat_folder *to,
                                const char *name);

/* A file, or an empty folder, removed. */
enum fat_wrote fat_write_remove(struct fat_writer *w, const struct fat_place *place,
                                const struct fat_dirent *e);

/* The volume marked in use before the first write, or put away. When it is put
 * away its count of free clusters is written: `free`, or 0xFFFFFFFF for not
 * known. */
enum fat_wrote fat_write_mark(struct fat_writer *w, bool clean, uint32_t free);

#endif /* KOSMOS_SERVERS_FAT_WRITE_H */

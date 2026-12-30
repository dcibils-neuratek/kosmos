/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The two places for a Kosmos on a stick's start-up partition, written
 * (`docs/selfupdate.md`). The loader reads them; `updated` is the only
 * process that uses this.
 *
 * The files are found through the partition table and the FAT, and written
 * over their own blocks, so the filesystem never changes. No system calls:
 * the host test uses the same code on a stick's image.
 */
#ifndef KOSMOS_SERVERS_BOOTPLACE_H
#define KOSMOS_SERVERS_BOOTPLACE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "choice.h"

#define BOOTPLACE_BLOCK 512u

/* A disk of 512-byte blocks. `flush` returns once what was written is kept. */
struct bootplace_disk {
    void *with;
    uint64_t blocks;
    bool (*read)(void *with, uint64_t lba, uint32_t count, uint8_t *to);
    bool (*write)(void *with, uint64_t lba, uint32_t count, const uint8_t *from);
    bool (*flush)(void *with);
};

/* A file in one piece: its first block on the disk, and its bytes. */
struct bootplace_file {
    uint64_t lba;
    uint64_t bytes;
};

struct bootplace {
    struct bootplace_file kernel[2];
    struct bootplace_file sums[2];
    struct bootplace_file choice;
    struct choice now;
};

enum bootplace_error {
    BOOTPLACE_OK,
    BOOTPLACE_NONE,         /* no start-up partition with two places here */
    BOOTPLACE_READ,         /* the disk could not be read */
    BOOTPLACE_WRITE,        /* the disk could not be written */
    BOOTPLACE_DIFFERS,      /* what was read back is not what was written */
    BOOTPLACE_ROOM,         /* the Kosmos is larger than a place */
};

/* The least `work_bytes` the calls below take. More makes them faster. */
#define BOOTPLACE_WORK  65536u

/*
 * Finds the places on `disk`. `beside`, when not NULL, is the unique GUID of
 * a partition the same disk must hold, written out in capitals.
 */
enum bootplace_error bootplace_find(const struct bootplace_disk *disk,
                                    const char *beside, struct bootplace *out,
                                    uint8_t *work, size_t work_bytes);

/*
 * Writes a Kosmos to the place that is not the good one, reads it back, and
 * only then records it as the next to try. Whatever stops it, the good one
 * still starts.
 */
enum bootplace_error bootplace_put(const struct bootplace_disk *disk, struct bootplace *p,
                                   const uint8_t *kernel, uint64_t bytes,
                                   uint8_t *work, size_t work_bytes);

/* Whether `place`, 1 or 2, holds a Kosmos that is what its sums say. */
enum bootplace_error bootplace_whole(const struct bootplace_disk *disk,
                                     const struct bootplace *p, unsigned place,
                                     uint8_t *work, size_t work_bytes);

/* Records that this start finished. */
enum bootplace_error bootplace_finished(const struct bootplace_disk *disk, struct bootplace *p);

/* Records the Kosmos in `place`, 1 or 2, as the good one. */
enum bootplace_error bootplace_keep(const struct bootplace_disk *disk, struct bootplace *p,
                                    unsigned place);

#endif

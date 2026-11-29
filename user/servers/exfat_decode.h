/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_EXFAT_DECODE_H
#define KOSMOS_SERVERS_EXFAT_DECODE_H

/*
 * What the bytes of an exFAT volume mean, for the drive server (USB step 6f,
 * `docs/drives.html`): its main boot sector, and a directory's entry sets -
 * a File entry, its Stream Extension, its File Name entries, and the
 * checksum that ties them together - with the volume's label and its
 * allocation bitmap, which live in the root directory as entries too.
 *
 * **Every rule is Microsoft's**: the exFAT file system specification
 * Microsoft published in 2019, and the section each comes from is named
 * beside it in `exfat_decode.c`. Pure, for `fat_decode.c`'s reason:
 * `tools/test_exfatdecode.c` asks it the awkward questions a byte at a time,
 * and `tools/test_exfat.py` holds it to volumes this Mac's own exFAT made.
 *
 * **The table is FAT's.** A volume read here is a `struct fat_volume` of
 * kind FAT_EX, and a cluster's sector and its link in the table are asked
 * of `fat_decode.c`, which knows exFAT's 32-bit entries. What is new is a
 * file whose clusters follow each other with nothing in the table about
 * them (NoFatChain, `fat_dirent.contiguous`), sizes past four gigabytes,
 * and bytes past a file's ValidDataLength, which read as zeros.
 *
 * **Read only**, as FAT is: nothing here writes.
 */

#include <stdbool.h>
#include <stdint.h>

#include "fat_decode.h"

/* The longest name an entry set can carry: NameLength is "255 or less". */
#define EXFAT_NAME_UNITS        255u

/*
 * The volume a main boot sector describes, held to what the specification
 * says one must be. False, with `why`, for anything that is not - and for a
 * sector that is FAT's or nobody's. Sectors are counted from the volume's
 * own first sector, as `fat_volume_from`'s are.
 */
bool exfat_volume_from(const uint8_t *sector, unsigned size,
                       struct fat_volume *out, const char **why);

/* An entry set's pieces, gathered from its File entry to its last secondary. */
struct exfat_set {
    uint16_t units[EXFAT_NAME_UNITS];
    uint16_t checksum;          /* summed so far */
    uint16_t expect;            /* SetChecksum, from the File entry */
    uint8_t  left;              /* secondary entries still to come */
    uint8_t  name_length;       /* NameLength, from the Stream Extension */
    uint8_t  name_got;          /* units copied so far */
    uint8_t  flags;             /* GeneralSecondaryFlags of the stream */
    bool     active;            /* a File entry began a set */
    bool     stream;            /* its Stream Extension came, first */
    uint16_t attributes;        /* FileAttributes */
    uint32_t modified;          /* LastModifiedTimestamp */
    uint32_t first_cluster;
    uint64_t data_length;
    uint64_t valid_length;
};

void exfat_set_clear(struct exfat_set *set);

/*
 * One 32-byte entry, in the order a directory stores them. `set` carries an
 * entry set from its File entry to its last name, and is the caller's to
 * clear when a directory starts. Answers as `fat_dirent_step` does: END,
 * SKIP, PIECE for an entry held in `set`, ENTRY once a set is whole and its
 * checksum holds, LABEL with the volume's label in `out->name`, and BITMAP
 * for the allocation bitmap's place.
 */
enum fat_step exfat_dirent_step(const struct fat_volume *v, const uint8_t *entry,
                                struct exfat_set *set, struct fat_dirent *out);

/* EntrySetChecksum's step, over one entry: the File entry skips its own
 * SetChecksum field. */
uint16_t exfat_entry_checksum(uint16_t sum, const uint8_t *entry, bool primary);

/* How many of `bits` clusters a run of the allocation bitmap says are in use. */
uint32_t exfat_bitmap_used(const uint8_t *bytes, uint32_t bits);

#endif /* KOSMOS_SERVERS_EXFAT_DECODE_H */

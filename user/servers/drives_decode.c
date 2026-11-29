/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Where the volumes on a drive are, and what to call them (USB step 6b).
 *
 * `drives_decode.h` says what each of these is for. Nothing here touches
 * hardware or makes a system call: it is handed bytes and answers about them,
 * so `tools/test_drivesdecode.c` can ask the awkward questions on the Mac.
 *
 * Two tables, and they are not the same kind of thing. An MBR is four fixed
 * entries in the drive's first sector, written before anyone expected a drive
 * over 2 TB. A GPT is a header naming an array somewhere else, with a CRC
 * over both. `storage_decode.c` already holds a GPT header to the UEFI
 * specification's checks; this reads the array it points at.
 */

#include <string.h>
#include <strings.h>

#include "drives_decode.h"
#include "drivers/usb/storage_decode.h"

/* `user/include/bytes.h`, by its path from here, which the host test's
 * include path reaches as well as the image's. */
#include "../include/bytes.h"

/*
 * The MBR's signature, which is the same two bytes a FAT boot sector ends
 * with - so this says "there is a table here", never "this is not a FAT
 * volume". A volume with no partition table at all has 0x55 0xAA too, and
 * `tools/test_fat.py` builds exactly that case.
 */
static bool mbr_signed(const uint8_t *sector, unsigned size)
{
    return size >= 512u && sector[510] == 0x55u && sector[511] == 0xAAu;
}

bool mbr_is_protective(const uint8_t *sector, unsigned size)
{
    unsigned i, live = 0, protective = 0;

    if (!mbr_signed(sector, size)) {
        return false;
    }

    for (i = 0; i < MBR_ENTRIES; i++) {
        const uint8_t *e = sector + MBR_TABLE_AT + i * MBR_ENTRY_BYTES;

        if (get_le32(e + 12) == 0u) {
            continue;           /* no sectors: an empty slot */
        }

        live++;

        if (e[4] == MBR_TYPE_GPT_PROTECTIVE) {
            protective++;
        }
    }

    return live > 0 && live == protective;
}

unsigned mbr_partitions(const uint8_t *sector, unsigned size,
                        struct drives_part *out, unsigned most)
{
    unsigned i, found = 0;

    if (!mbr_signed(sector, size) || out == NULL || most == 0) {
        return 0;
    }

    /*
     * A protective MBR names the whole drive as one 0xEE partition so that a
     * tool which does not know about GPT sees the space as taken. Offering it
     * as a volume would put the entire drive in `/Drives` beside the real
     * partitions on it.
     */
    if (mbr_is_protective(sector, size)) {
        return 0;
    }

    for (i = 0; i < MBR_ENTRIES && found < most; i++) {
        const uint8_t *e = sector + MBR_TABLE_AT + i * MBR_ENTRY_BYTES;
        uint32_t first = get_le32(e + 8);
        uint32_t sectors = get_le32(e + 12);

        /* An entry of no sectors is an empty slot however its other fields
         * read, which is the one thing every partition table agrees on. */
        if (sectors == 0u) {
            continue;
        }

        out[found].first = first;
        out[found].sectors = sectors;
        out[found].type = e[4];
        out[found].gpt = false;
        out[found].has_guid = false;

        for (unsigned b = 0; b < 16u; b++) {
            out[found].guid[b] = 0u;
            out[found].type_guid[b] = 0u;
        }
        found++;
    }

    return found;
}

void drives_guid_text(const uint8_t guid[16], char out[37])
{
    static const char hex[] = "0123456789ABCDEF";
    static const unsigned order[16] = { 3, 2, 1, 0, 5, 4, 7, 6,
                                        8, 9, 10, 11, 12, 13, 14, 15 };
    unsigned i, at = 0;

    for (i = 0; i < 16u; i++) {
        if (i == 4u || i == 6u || i == 8u || i == 10u) {
            out[at++] = '-';
        }

        out[at++] = hex[guid[order[i]] >> 4];
        out[at++] = hex[guid[order[i]] & 15u];
    }

    out[at] = '\0';
}

bool drives_part_is_data(const struct drives_part *p)
{
    /* EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, as a GPT keeps it: the first
     * three fields little-endian, the last two as written. */
    static const uint8_t basic_data[16] = {
        0xA2, 0xA0, 0xD0, 0xEB, 0xE5, 0xB9, 0x33, 0x44,
        0x87, 0xC0, 0x68, 0xB6, 0xB7, 0x26, 0x99, 0xC7,
    };

    if (p == NULL) {
        return false;
    }

    if (p->gpt) {
        return memcmp(p->type_guid, basic_data, 16) == 0;
    }

    switch (p->type) {
    case 0x01: case 0x04: case 0x06: case 0x07:
    case 0x0B: case 0x0C: case 0x0E:
        return true;
    default:
        return false;
    }
}

bool gpt_entry_array(const uint8_t *header, unsigned size, unsigned most_bytes,
                     uint64_t *at, unsigned *entry_size, unsigned *count)
{
    uint64_t where;
    uint32_t entries, each;

    if (header == NULL || size < GPT_HEADER_LEAST) {
        return false;
    }

    /* PartitionEntryLBA at 72, NumberOfPartitionEntries at 80,
     * SizeOfPartitionEntry at 84 - the same fields the Lua walk in
     * `user/bin/programs/sticks.lua` reads at 73, 81 and 85, one-based. */
    where = get_le64(header + 72);
    entries = get_le32(header + 80);
    each = get_le32(header + 84);

    /*
     * Held to something sane before it becomes a length to read. A header is
     * bytes from a drive somebody else formatted, and every one of these is
     * used to size a read: 128 is the specification's minimum entry, and an
     * array larger than the caller will read in one go is refused rather than
     * half-read, because half an array is a drive with partitions missing and
     * nothing to say so.
     */
    if (where == 0u || entries == 0u || each < 128u || each > 4096u) {
        return false;
    }

    if ((uint64_t)entries * (uint64_t)each > (uint64_t)most_bytes) {
        return false;
    }

    if (at != NULL) {
        *at = where;
    }

    if (entry_size != NULL) {
        *entry_size = each;
    }

    if (count != NULL) {
        *count = entries;
    }

    return true;
}

/* An entry whose type GUID is sixteen zero bytes is unused (UEFI 5.3.3). */
static bool gpt_entry_used(const uint8_t *e)
{
    unsigned i;

    for (i = 0; i < 16u; i++) {
        if (e[i] != 0u) {
            return true;
        }
    }

    return false;
}

unsigned gpt_partitions(const uint8_t *entries, unsigned bytes,
                        unsigned entry_size, unsigned count,
                        struct drives_part *out, unsigned most)
{
    unsigned i, found = 0;

    if (entries == NULL || out == NULL || most == 0
        || entry_size < 128u || count == 0u) {
        return 0;
    }

    for (i = 0; i < count && found < most; i++) {
        const uint8_t *e = entries + (uint64_t)i * entry_size;
        uint64_t first, last;

        /* Only as far as the bytes really given, whatever the header claimed
         * the array holds. */
        if ((uint64_t)(i + 1u) * entry_size > (uint64_t)bytes) {
            break;
        }

        if (!gpt_entry_used(e)) {
            continue;
        }

        /* StartingLBA at 32, EndingLBA at 40, and the end is inclusive. */
        first = get_le64(e + 32);
        last = get_le64(e + 40);

        if (last < first) {
            continue;           /* a backwards partition is not one */
        }

        out[found].first = first;
        out[found].sectors = last - first + 1u;
        out[found].type = 0u;
        out[found].gpt = true;

        /* PartitionTypeGUID at 0 and UniquePartitionGUID at 16 (UEFI
         * 5.3.3). */
        for (unsigned b = 0; b < 16u; b++) {
            out[found].type_guid[b] = e[b];
            out[found].guid[b] = e[16 + b];
        }

        out[found].has_guid = true;
        found++;
    }

    return found;
}

uint32_t fat_fsinfo_sector(const uint8_t *boot, unsigned size,
                           const struct fat_volume *v)
{
    /* BPB_FSInfo is a FAT32 field and sits at byte 48; FAT16's boot sector
     * has other things there, so the kind decides whether to look. */
    if (boot == NULL || size < 512u || v == NULL || v->kind != FAT_32) {
        return 0u;
    }

    return get_le16(boot + 48);
}

bool fat_fsinfo_from(const uint8_t *sector, unsigned size,
                     struct fat_fsinfo *out)
{
    uint32_t free_count;

    if (sector == NULL || size < 512u) {
        return false;
    }

    /* All three signatures, because two of them sit in a sector that is
     * otherwise reserved and zero - so one alone would match a blank. */
    if (get_le32(sector) != FAT_FSINFO_LEAD
        || get_le32(sector + 484) != FAT_FSINFO_STRUCT
        || get_le32(sector + 508) != FAT_FSINFO_TRAIL) {
        return false;
    }

    free_count = get_le32(sector + 488);

    if (out != NULL) {
        out->free_clusters = free_count;
        out->next_free = get_le32(sector + 492);
        out->free_known = free_count != FAT_FSINFO_UNKNOWN;
    }

    return true;
}

/*
 * A label as a name. Printable ASCII only, and no `/`.
 *
 * FAT stores a label as eleven bytes in whatever code page wrote it, and
 * which one that was is not recorded - the same reason `fat_decode.c` shows a
 * short name's non-ASCII bytes as `_`. A name is also a path component here,
 * so a `/` in one would silently become a directory nobody can reach.
 */
void drives_label_name(char *out, unsigned bytes, const char *label)
{
    unsigned at = 0;

    if (out == NULL || bytes == 0) {
        return;
    }

    if (label != NULL) {
        unsigned i;

        for (i = 0; label[i] != '\0' && at + 1u < bytes; i++) {
            unsigned char c = (unsigned char)label[i];

            if (c == '/' || c < 0x20u || c > 0x7Eu) {
                c = '_';
            }

            out[at++] = (char)c;
        }

        /* Trailing spaces are padding rather than a name: FAT pads a label
         * with them, and `Untitled` is what a label of nothing but padding
         * means. */
        while (at > 0 && out[at - 1u] == ' ') {
            at--;
        }
    }

    if (at == 0) {
        const char *none = "Untitled";
        unsigned i;

        for (i = 0; none[i] != '\0' && i + 1u < bytes; i++) {
            out[i] = none[i];
        }

        at = i;
    }

    out[at] = '\0';
}

/* Without regard to case, as FAT compares names - so two drives differing
 * only in case are one name and get numbered apart. */
static bool same_name(const char *a, const char *b) { return strcasecmp(a, b) == 0; }

static bool already_taken(const char *name, const char *const *taken,
                          unsigned count)
{
    unsigned i;

    for (i = 0; i < count; i++) {
        if (taken[i] != NULL && same_name(name, taken[i])) {
            return true;
        }
    }

    return false;
}

void drives_unique_name(char *name, unsigned bytes,
                        const char *const *taken, unsigned count)
{
    char base[DRIVES_NAME_BYTES];
    unsigned n, at;

    if (name == NULL || bytes == 0 || taken == NULL) {
        return;
    }

    if (!already_taken(name, taken, count)) {
        return;
    }

    for (at = 0; at + 1u < bytes && at + 1u < sizeof(base)
                 && name[at] != '\0'; at++) {
        base[at] = name[at];
    }

    base[at] = '\0';

    /*
     * From two, because the first one to arrive keeps the bare name. The
     * ceiling is the number of volumes that can exist, and it is here so that
     * a caller passing a `taken` list which somehow holds every number does
     * not spin: the last one wins the name rather than the loop never ending.
     */
    for (n = 2u; n < 1000u; n++) {
        unsigned i = 0, d;
        char digits[4];
        unsigned k = 0;
        uint32_t left = n;

        while (left > 0u && k < sizeof(digits)) {
            digits[k++] = (char)('0' + (left % 10u));
            left /= 10u;
        }

        for (i = 0; base[i] != '\0' && i + 1u < bytes; i++) {
            name[i] = base[i];
        }

        if (i + 2u < bytes) {
            name[i++] = ' ';

            for (d = k; d > 0u && i + 1u < bytes; d--) {
                name[i++] = digits[d - 1u];
            }
        }

        name[i] = '\0';

        if (!already_taken(name, taken, count)) {
            return;
        }
    }
}

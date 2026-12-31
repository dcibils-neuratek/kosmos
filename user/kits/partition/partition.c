/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Partition Kit (`docs/installer.md` I1). `partition.h` says what each
 * function is for and which table of the UEFI specification, 2.10, chapter
 * 5, each field comes from.
 *
 * Every length that comes off a disk is held to the bytes really given
 * before it is used to index anything: a table is bytes somebody else
 * wrote, and `tools/test_partition.c` cuts and flips every one of them
 * against a guard page to hold that.
 */

#include <string.h>

#include "partition.h"

/* `user/include/bytes.h`, by its path from here, which the host test's
 * include path reaches as well as the image's. */
#include "../../include/bytes.h"
#include "miniz.h"

const uint8_t PART_TYPE_ESP[16] = {
    0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11,
    0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B,
};
const uint8_t PART_TYPE_KOSMOS[16] = {
    0xA8, 0xC8, 0x9D, 0x8A, 0xCF, 0x83, 0x7F, 0x4F,
    0x96, 0x2B, 0x43, 0x15, 0x7A, 0x68, 0xF1, 0x4A,
};
const uint8_t PART_TYPE_BASIC_DATA[16] = {
    0xA2, 0xA0, 0xD0, 0xEB, 0xE5, 0xB9, 0x33, 0x44,
    0x87, 0xC0, 0x68, 0xB6, 0xB7, 0x26, 0x99, 0xC7,
};
const uint8_t PART_TYPE_MS_RESERVED[16] = {
    0x16, 0xE3, 0xC9, 0xE3, 0x5C, 0x0B, 0xB8, 0x4D,
    0x81, 0x7D, 0xF9, 0x2D, 0xF0, 0x02, 0x15, 0xAE,
};
const uint8_t PART_TYPE_WIN_RECOVERY[16] = {
    0xA4, 0xBB, 0x94, 0xDE, 0xD1, 0x06, 0x40, 0x4D,
    0xA1, 0x6A, 0xBF, 0xD5, 0x01, 0x79, 0xD6, 0xAC,
};

/* Table 5.5's offsets. */
#define H_SIGNATURE     0u
#define H_REVISION      8u
#define H_SIZE          12u
#define H_CRC           16u
#define H_RESERVED      20u
#define H_MY_LBA        24u
#define H_ALTERNATE     32u
#define H_FIRST_USABLE  40u
#define H_LAST_USABLE   48u
#define H_DISK_GUID     56u
#define H_ARRAY_LBA     72u
#define H_SLOTS         80u
#define H_ENTRY_SIZE    84u
#define H_ARRAY_CRC     88u

/* Table 5.6's. */
#define E_TYPE          0u
#define E_GUID          16u
#define E_FIRST         32u
#define E_LAST          40u
#define E_ATTRIBUTES    48u
#define E_NAME          56u

uint32_t part_crc32(uint32_t crc, const uint8_t *bytes, size_t n)
{
    return (uint32_t)mz_crc32(crc, bytes, n);
}

const char *part_error_text(int error)
{
    switch (error) {
    case PART_OK:                return "the table holds";
    case PART_ERR_ARGS:          return "the request makes no sense";
    case PART_ERR_DISK:          return "a disk of a block size or size no table fits";
    case PART_ERR_READ:          return "couldn't read the disk";
    case PART_ERR_NO_TABLE:      return "no GUID partition table";
    case PART_ERR_HEADER_SIZE:   return "a table header of an impossible size";
    case PART_ERR_HEADER_CRC:    return "a table header with a wrong checksum";
    case PART_ERR_MY_LBA:        return "a table header that is not where it says it is";
    case PART_ERR_ALTERNATE:     return "a table whose second copy is not at the disk's end";
    case PART_ERR_USABLE:        return "a table whose usable space is out of order or off the disk";
    case PART_ERR_ENTRY_SIZE:    return "a table whose entries are of an impossible size";
    case PART_ERR_ARRAY:         return "a table whose entries are where they cannot be";
    case PART_ERR_ARRAY_CRC:     return "a table whose entries have a wrong "
                                        "checksum";
    case PART_ERR_ENTRY:         return "a partition that ends before it starts or lies outside the usable space";
    case PART_ERR_OVERLAP:       return "two partitions share space";
    case PART_ERR_TOO_MANY:      return "more partitions than Kosmos can handle";
    case PART_ERR_DISAGREE:      return "the table's two copies disagree";
    case PART_ERR_NOT_PROTECTIVE:return "a GUID partition table behind an MBR that does not protect it";
    case PART_ERR_HYBRID:        return "a hybrid MBR beside the GUID partition table";
    case PART_ERR_ODD:           return "a table header of a revision or shape "
                                        "Kosmos can't write";
    case PART_ERR_SPACE:         return "the partitions do not fit there";
    case PART_ERR_SLOTS:         return "the table has no room for another partition";
    case PART_ERR_ALIGN:         return "a new partition that does not start on a megabyte";
    case PART_ERR_KEPT:          return "this would change a partition you want "
                                        "to keep";
    case PART_ERR_GUID:          return "a GUID that is zero or already in use";
    case PART_ERR_TYPE:          return "a new partition with no type";
    case PART_ERR_NAME:          return "a partition name that is too long or not plain text";
    default:                     return "an unknown error";
    }
}

void part_guid_text(const uint8_t guid[16], char out[37])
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

static bool all_zero(const uint8_t *p, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        if (p[i] != 0u) {
            return false;
        }
    }

    return true;
}

static bool power_of_two(uint64_t v)
{
    return v != 0u && (v & (v - 1u)) == 0u;
}

static bool block_ok(uint32_t block)
{
    return block >= 512u && block <= 4096u && power_of_two(block);
}

static uint64_t ceil_div(uint64_t a, uint64_t b)
{
    return a / b + (a % b != 0u);
}

static uint64_t align_up(uint64_t v, uint64_t a)
{
    return ceil_div(v, a) * a;
}

/* ------------------------------------------------------------------ */
/* The MBR: 5.2.1 and 5.2.3                                            */
/* ------------------------------------------------------------------ */

int part_mbr_read(const uint8_t *lba0, size_t size, struct part_mbr *out)
{
    struct part_mbr m;
    unsigned protective = 0;

    memset(&m, 0, sizeof m);
    m.kind = PART_MBR_NONE;

    /* Table 5.1: Signature, 0xAA55, at 510 - little-endian, so 55 AA. */
    if (lba0 != NULL && size >= PART_MBR_BYTES
        && lba0[510] == 0x55u && lba0[511] == 0xAAu) {
        for (unsigned i = 0; i < PART_MBR_RECORDS; i++) {
            /* Table 5.2: BootIndicator at 0, OSType at 4, StartingLBA at
             * 8, SizeInLBA at 12. */
            const uint8_t *e = lba0 + PART_MBR_TABLE_AT + i * PART_MBR_RECORD_BYTES;

            m.record[i].boot = e[0];
            m.record[i].type = e[4];
            m.record[i].first = get_le32(e + 8);
            m.record[i].blocks = get_le32(e + 12);

            /* A record of no blocks is an empty one, however its other
             * bytes read - the one thing every table agrees on. */
            if (m.record[i].blocks == 0u) {
                continue;
            }

            m.live++;

            if (m.record[i].type == PART_MBR_TYPE_PROTECTIVE) {
                protective++;
            }
        }

        if (m.live == 0u) {
            m.kind = PART_MBR_EMPTY;
        } else if (protective == m.live) {
            m.kind = PART_MBR_PROTECTIVE;
        } else if (protective > 0u) {
            m.kind = PART_MBR_HYBRID;
        } else {
            m.kind = PART_MBR_LEGACY;
        }
    }

    if (out != NULL) {
        *out = m;
    }

    return m.kind;
}

void part_protective_mbr(const struct part_table *t, uint8_t *lba0)
{
    uint8_t *e = lba0 + PART_MBR_TABLE_AT;
    uint64_t last = t->blocks - 1u;
    uint64_t cylinder = last / (255u * 63u);

    /* Table 5.3: boot code and UniqueMBRDiskSignature zero, one record as
     * Table 5.4 and three of zeroes, and past 512 bytes on a larger block,
     * zeroes. */
    memset(lba0, 0, t->block);

    /* Table 5.4. BootIndicator 0; StartingCHS 0x000200 - head 0, sector
     * 2, cylinder 0, which is LBA 1. */
    e[0] = 0x00u;
    e[1] = 0x00u;
    e[2] = 0x02u;
    e[3] = 0x00u;
    e[4] = PART_MBR_TYPE_PROTECTIVE;

    /* EndingCHS: the last block's, or 0xFFFFFF where CHS cannot say it.
     * CHS has no geometry of its own; 255 heads of 63 sectors is the one
     * every tool since the 1990s assumes. */
    if (cylinder > 1023u) {
        e[5] = 0xFFu;
        e[6] = 0xFFu;
        e[7] = 0xFFu;
    } else {
        uint64_t head = (last / 63u) % 255u;
        uint64_t sector = last % 63u + 1u;

        e[5] = (uint8_t)head;
        e[6] = (uint8_t)(sector | ((cylinder >> 2) & 0xC0u));
        e[7] = (uint8_t)cylinder;
    }

    /* StartingLBA 1; SizeInLBA the disk less LBA 0, or 0xFFFFFFFF when
     * that does not fit. */
    put_le32(e + 8, 1u);
    put_le32(e + 12, last > 0xFFFFFFFFu ? 0xFFFFFFFFu : (uint32_t)last);

    lba0[510] = 0x55u;
    lba0[511] = 0xAAu;
}

/* ------------------------------------------------------------------ */
/* The header: 5.3.2                                                   */
/* ------------------------------------------------------------------ */

int part_header_check(const uint8_t *block, size_t size, uint64_t lba,
                      uint64_t blocks, struct part_header *out)
{
    static const uint8_t zero[4];
    struct part_header h;
    uint32_t crc;
    uint64_t array_blocks;

    if (block == NULL || size == 0u) {
        return PART_ERR_ARGS;
    }

    if (size < 8u || memcmp(block + H_SIGNATURE, PART_GPT_SIGNATURE, 8u) != 0) {
        return PART_ERR_NO_TABLE;
    }

    if (size < PART_GPT_HEADER_BYTES) {
        return PART_ERR_HEADER_SIZE;
    }

    memset(&h, 0, sizeof h);
    h.revision = get_le32(block + H_REVISION);
    h.header_size = get_le32(block + H_SIZE);

    /* "HeaderSize must be greater than or equal to 92 and must be less than
     * or equal to the logical block size." */
    if (h.header_size < PART_GPT_HEADER_BYTES || h.header_size > size) {
        return PART_ERR_HEADER_SIZE;
    }

    /* HeaderCRC32 over HeaderSize bytes, with the field itself counted as
     * zero - carried across it rather than written into a block that is
     * the caller's. */
    crc = part_crc32(0u, block, H_CRC);
    crc = part_crc32(crc, zero, 4u);
    crc = part_crc32(crc, block + H_RESERVED, h.header_size - H_RESERVED);

    if (crc != get_le32(block + H_CRC)) {
        return PART_ERR_HEADER_CRC;
    }

    h.my_lba = get_le64(block + H_MY_LBA);

    if (h.my_lba != lba) {
        return PART_ERR_MY_LBA;
    }

    h.alternate_lba = get_le64(block + H_ALTERNATE);
    h.first_usable = get_le64(block + H_FIRST_USABLE);
    h.last_usable = get_le64(block + H_LAST_USABLE);
    memcpy(h.disk_guid, block + H_DISK_GUID, 16u);
    h.array_lba = get_le64(block + H_ARRAY_LBA);
    h.slots = get_le32(block + H_SLOTS);
    h.entry_size = get_le32(block + H_ENTRY_SIZE);
    h.array_crc = get_le32(block + H_ARRAY_CRC);

    /* SizeOfPartitionEntry "shall be set to a value of 128 x 2^n" - which
     * is a power of two from 128 - with our bound above it. */
    if (h.entry_size < PART_ENTRY_LEAST || h.entry_size > PART_ENTRY_MOST
        || !power_of_two(h.entry_size)) {
        return PART_ERR_ENTRY_SIZE;
    }

    if (h.slots == 0u) {
        return PART_ERR_ARRAY;
    }

    if (h.first_usable > h.last_usable) {
        return PART_ERR_USABLE;
    }

    array_blocks = ceil_div((uint64_t)h.slots * h.entry_size, size);

    if (h.array_lba > UINT64_MAX - array_blocks) {
        return PART_ERR_ARRAY;
    }

    /*
     * 5.3.1: the primary header at LBA 1, its array after it and ending
     * before FirstUsableLBA; the backup's array after LastUsableLBA and
     * ending before the backup header, whose AlternateLBA is the primary.
     * Neither array may lie in the usable space, which is what lets a
     * partition's bytes never be a table's.
     */
    if (lba == 1u) {
        if (h.array_lba < 2u || h.array_lba + array_blocks > h.first_usable) {
            return PART_ERR_ARRAY;
        }

        if (h.alternate_lba <= h.last_usable) {
            return PART_ERR_ALTERNATE;
        }
    } else {
        if (h.alternate_lba != 1u) {
            return PART_ERR_ALTERNATE;
        }

        if (lba <= h.last_usable || h.array_lba <= h.last_usable
            || h.array_lba + array_blocks > lba) {
            return PART_ERR_ARRAY;
        }
    }

    /* Nothing the header names may be past the disk's end. */
    if (blocks != 0u) {
        if (h.last_usable >= blocks || h.alternate_lba >= blocks
            || h.array_lba + array_blocks > blocks) {
            return PART_ERR_USABLE;
        }
    }

    /* Revision 1.0, 92 bytes, Reserved zero, and the rest of the block
     * zero (Table 5.5): what the kit would write. A header that is valid
     * and not that is read, and not kept by a plan. */
    h.odd = h.revision != PART_GPT_REVISION
            || h.header_size != PART_GPT_HEADER_BYTES
            || get_le32(block + H_RESERVED) != 0u
            || !all_zero(block + PART_GPT_HEADER_BYTES, size - PART_GPT_HEADER_BYTES);

    if (out != NULL) {
        *out = h;
    }

    return PART_OK;
}

uint64_t part_array_bytes(const struct part_header *h)
{
    return h == NULL ? 0u : (uint64_t)h->slots * h->entry_size;
}

int part_array_check(const struct part_header *h, const uint8_t *array,
                     size_t bytes)
{
    uint64_t need = part_array_bytes(h);

    if (h == NULL || array == NULL) {
        return PART_ERR_ARGS;
    }

    if (need == 0u || need > bytes) {
        return PART_ERR_ARRAY;
    }

    return part_crc32(0u, array, (size_t)need) == h->array_crc
           ? PART_OK : PART_ERR_ARRAY_CRC;
}

/* ------------------------------------------------------------------ */
/* Entries: 5.3.3                                                      */
/* ------------------------------------------------------------------ */

enum { SLOT_PAST, SLOT_UNUSED, SLOT_USED, SLOT_BACKWARDS };

static int slot_read(const uint8_t *array, size_t bytes, uint32_t entry_size,
                     uint32_t index, struct part_entry *out)
{
    uint64_t at = (uint64_t)index * entry_size;
    const uint8_t *e;

    if (array == NULL || entry_size < PART_ENTRY_LEAST
        || at > bytes || entry_size > bytes - at) {
        return SLOT_PAST;
    }

    e = array + at;

    /* "A value of zero defines that this partition entry is not being
     * used." */
    if (all_zero(e + E_TYPE, 16u)) {
        return SLOT_UNUSED;
    }

    if (out != NULL) {
        memset(out, 0, sizeof *out);
        out->index = index;
        memcpy(out->type, e + E_TYPE, 16u);
        memcpy(out->guid, e + E_GUID, 16u);
        out->first = get_le64(e + E_FIRST);
        out->last = get_le64(e + E_LAST);
        out->attributes = get_le64(e + E_ATTRIBUTES);

        for (unsigned i = 0; i < PART_NAME_UNITS; i++) {
            out->name[i] = get_le16(e + E_NAME + 2u * i);
        }
    }

    /* EndingLBA is inclusive, so a one-block partition ends where it
     * starts; one that ends before is not a partition. */
    return get_le64(e + E_LAST) < get_le64(e + E_FIRST) ? SLOT_BACKWARDS : SLOT_USED;
}

bool part_entry_decode(const uint8_t *array, size_t bytes, uint32_t entry_size,
                       uint32_t index, struct part_entry *out)
{
    struct part_entry e;

    if (slot_read(array, bytes, entry_size, index, &e) != SLOT_USED) {
        return false;
    }

    if (out != NULL) {
        *out = e;
    }

    return true;
}

static void entry_write(uint8_t *slot, uint32_t entry_size,
                        const struct part_entry *e)
{
    /* The whole slot zeroed first: Table 5.6's bytes past 128 are
     * reserved, and an unused slot may have held anything. */
    memset(slot, 0, entry_size);
    memcpy(slot + E_TYPE, e->type, 16u);
    memcpy(slot + E_GUID, e->guid, 16u);
    put_le64(slot + E_FIRST, e->first);
    put_le64(slot + E_LAST, e->last);
    put_le64(slot + E_ATTRIBUTES, e->attributes);

    for (unsigned i = 0; i < PART_NAME_UNITS; i++) {
        put_le16(slot + E_NAME + 2u * i, e->name[i]);
    }
}

static bool same_entry(const struct part_entry *a, const struct part_entry *b)
{
    return a->index == b->index && a->first == b->first && a->last == b->last
           && a->attributes == b->attributes
           && memcmp(a->type, b->type, 16u) == 0
           && memcmp(a->guid, b->guid, 16u) == 0
           && memcmp(a->name, b->name, sizeof a->name) == 0;
}

static bool overlapping(const struct part_table *t)
{
    for (unsigned i = 0; i < t->count; i++) {
        for (unsigned j = i + 1u; j < t->count; j++) {
            if (t->entry[i].first <= t->entry[j].last
                && t->entry[j].first <= t->entry[i].last) {
                return true;
            }
        }
    }

    return false;
}

/* ------------------------------------------------------------------ */
/* A whole table                                                       */
/* ------------------------------------------------------------------ */

size_t part_scratch_bytes(uint32_t block, uint64_t array_bytes)
{
    if (!block_ok(block)) {
        return 0u;
    }

    return (size_t)block + 2u * (size_t)(ceil_div(array_bytes, block) * block);
}

/* One copy: its header at `lba`, its array into `array`. */
static int read_copy(const struct part_disk *d, uint8_t *head, uint64_t lba,
                     uint8_t *array, size_t room, struct part_header *h)
{
    uint64_t bytes, count;
    int err;

    if (lba >= d->blocks || !d->read(d->ctx, lba, 1u, head)) {
        return PART_ERR_READ;
    }

    err = part_header_check(head, d->block, lba, d->blocks, h);

    if (err != PART_OK) {
        return err;
    }

    bytes = part_array_bytes(h);
    count = ceil_div(bytes, d->block);

    /* Too large for the room the caller gave is refused whole, never half
     * read: half an array is a disk with partitions missing. */
    if (count * d->block > room || count > UINT32_MAX) {
        return PART_ERR_ARRAY;
    }

    if (!d->read(d->ctx, h->array_lba, (uint32_t)count, array)) {
        return PART_ERR_READ;
    }

    return part_array_check(h, array, (size_t)bytes);
}

static void not_sound(struct part_table *t, int why)
{
    if (t->sound) {
        t->sound = false;
        t->why = why;
    }
}

int part_read(const struct part_disk *disk, uint8_t *scratch,
              size_t scratch_bytes, struct part_table *out)
{
    struct part_header h[2];
    uint8_t *array[2];
    size_t room;
    uint64_t backup_lba;
    int src, entries_why = PART_OK;

    if (disk == NULL || disk->read == NULL || scratch == NULL || out == NULL) {
        return PART_ERR_ARGS;
    }

    memset(out, 0, sizeof *out);
    memset(h, 0, sizeof h);
    out->copy[0] = out->copy[1] = PART_ERR_NO_TABLE;
    out->why = PART_ERR_NO_TABLE;

    /* LBA 0, the two headers and two arrays of a block each is the least a
     * GPT can be. */
    if (!block_ok(disk->block) || disk->blocks < 6u) {
        out->why = PART_ERR_DISK;
        return PART_ERR_DISK;
    }

    if (scratch_bytes < 3u * (size_t)disk->block) {
        return PART_ERR_ARGS;
    }

    out->block = disk->block;
    out->blocks = disk->blocks;

    room = (scratch_bytes - disk->block) / 2u / disk->block * disk->block;
    array[0] = scratch + disk->block;
    array[1] = array[0] + room;

    if (!disk->read(disk->ctx, 0u, 1u, scratch)) {
        out->why = PART_ERR_READ;
        return PART_ERR_READ;
    }

    part_mbr_read(scratch, disk->block, &out->mbr);

    out->copy[0] = read_copy(disk, scratch, 1u, array[0], room, &h[0]);

    /* 5.3.2: the backup is where the primary says; with no primary, at the
     * last block, which is where the specification puts it. */
    backup_lba = out->copy[0] == PART_OK ? h[0].alternate_lba : disk->blocks - 1u;
    out->copy[1] = read_copy(disk, scratch, backup_lba, array[1], room, &h[1]);

    src = out->copy[0] == PART_OK ? 0 : out->copy[1] == PART_OK ? 1 : -1;

    if (src < 0) {
        int err = out->copy[0] != PART_ERR_NO_TABLE ? out->copy[0] : out->copy[1];

        out->why = err;
        return err;
    }

    memcpy(out->disk_guid, h[src].disk_guid, 16u);
    out->first_usable = h[src].first_usable;
    out->last_usable = h[src].last_usable;
    out->slots = h[src].slots;
    out->entry_size = h[src].entry_size;
    out->array_lba[0] = out->copy[0] == PART_OK ? h[0].array_lba : 0u;
    out->array_lba[1] = out->copy[1] == PART_OK ? h[1].array_lba : 0u;
    out->raw = array[src];
    out->odd = h[src].odd || (out->copy[1 - src] == PART_OK && h[1 - src].odd);

    for (uint32_t i = 0; i < h[src].slots; i++) {
        struct part_entry e;
        int state = slot_read(array[src], (size_t)part_array_bytes(&h[src]),
                              h[src].entry_size, i, &e);

        if (state == SLOT_UNUSED) {
            continue;
        }

        if (state != SLOT_USED) {
            if (entries_why == PART_OK) {
                entries_why = PART_ERR_ENTRY;
            }
            continue;
        }

        if (out->count == PART_MOST) {
            out->why = PART_ERR_TOO_MANY;
            return PART_ERR_TOO_MANY;
        }

        /* 5.3.3: a partition lies within FirstUsableLBA to LastUsableLBA.
         * One that does not is listed - it is there - and the table is not
         * sound. */
        if ((e.first < out->first_usable || e.last > out->last_usable)
            && entries_why == PART_OK) {
            entries_why = PART_ERR_ENTRY;
        }

        out->entry[out->count++] = e;
    }

    if (entries_why == PART_OK && overlapping(out)) {
        entries_why = PART_ERR_OVERLAP;
    }

    out->agree = out->copy[0] == PART_OK && out->copy[1] == PART_OK
                 && h[0].first_usable == h[1].first_usable
                 && h[0].last_usable == h[1].last_usable
                 && h[0].slots == h[1].slots
                 && h[0].entry_size == h[1].entry_size
                 && h[0].array_crc == h[1].array_crc
                 && memcmp(h[0].disk_guid, h[1].disk_guid, 16u) == 0
                 && memcmp(array[0], array[1], (size_t)part_array_bytes(&h[0])) == 0;

    /* Sound, or the first reason not, in the order a person would want to
     * be told. */
    out->sound = true;
    out->why = PART_OK;

    if (out->mbr.kind == PART_MBR_HYBRID) {
        not_sound(out, PART_ERR_HYBRID);
    } else if (out->mbr.kind != PART_MBR_PROTECTIVE) {
        not_sound(out, PART_ERR_NOT_PROTECTIVE);
    }

    if (out->copy[0] != PART_OK) {
        not_sound(out, out->copy[0]);
    }

    if (out->copy[1] != PART_OK) {
        not_sound(out, out->copy[1]);
    }

    /* 5.3.2: the backup header is at the last block. A stick image written
     * to a larger stick is read, and not planned on. */
    if (out->copy[0] == PART_OK && h[0].alternate_lba != disk->blocks - 1u) {
        not_sound(out, PART_ERR_ALTERNATE);
    }

    if (!out->agree) {
        not_sound(out, PART_ERR_DISAGREE);
    }

    if (entries_why != PART_OK) {
        not_sound(out, entries_why);
    }

    if (out->odd) {
        not_sound(out, PART_ERR_ODD);
    }

    return PART_OK;
}

/* ------------------------------------------------------------------ */
/* Free space and plans                                                */
/* ------------------------------------------------------------------ */

uint64_t part_align_blocks(uint32_t block)
{
    return block_ok(block) ? PART_ALIGN_BYTES / block : 0u;
}

uint64_t part_array_blocks(const struct part_table *t)
{
    if (t == NULL || !block_ok(t->block)) {
        return 0u;
    }

    return ceil_div((uint64_t)t->slots * t->entry_size, t->block);
}

unsigned part_free(const struct part_table *t, uint64_t least,
                   struct part_span *out, unsigned most)
{
    unsigned order[PART_MOST], found = 0, n;
    uint64_t cursor, align;

    if (t == NULL || out == NULL || most == 0u || t->count > PART_MOST) {
        return 0u;
    }

    align = part_align_blocks(t->block);

    if (align == 0u) {
        return 0u;
    }

    if (least == 0u) {
        least = 1u;
    }

    /* The entries by where they start: insertion, over 128 at most. */
    n = t->count;

    for (unsigned i = 0; i < n; i++) {
        unsigned j = i;

        while (j > 0u && t->entry[order[j - 1u]].first > t->entry[i].first) {
            order[j] = order[j - 1u];
            j--;
        }

        order[j] = i;
    }

    cursor = t->first_usable;

    for (unsigned k = 0; k <= n && found < most; k++) {
        uint64_t end = k < n ? t->entry[order[k]].first : t->last_usable + 1u;

        if (end > t->last_usable + 1u) {
            end = t->last_usable + 1u;
        }

        if (end > cursor) {
            uint64_t start = align_up(cursor, align);

            if (start < end && end - start >= least) {
                out[found].first = start;
                out[found].last = end - 1u;
                found++;
            }
        }

        if (k < n && t->entry[order[k]].last + 1u > cursor) {
            cursor = t->entry[order[k]].last + 1u;
        }
    }

    return found;
}

void part_guid_v4(uint8_t guid[16])
{
    /* time_hi_and_version is the third field, little-endian here, so its
     * high byte - the version's - is byte 7; clock_seq_hi_and_reserved,
     * the variant's, is byte 8 and kept as written. */
    guid[7] = (uint8_t)((guid[7] & 0x0Fu) | 0x40u);
    guid[8] = (uint8_t)((guid[8] & 0x3Fu) | 0x80u);
}

void part_kosmos_layout(struct part_new out[2], const uint8_t boot_guid[16],
                        const uint8_t home_guid[16], uint64_t home_bytes)
{
    memset(out, 0, 2u * sizeof *out);

    memcpy(out[0].type, PART_TYPE_ESP, 16u);
    memcpy(out[0].guid, boot_guid, 16u);
    out[0].bytes = PART_BOOT_BYTES;
    out[0].name = "KOSMOS BOOT";

    memcpy(out[1].type, PART_TYPE_KOSMOS, 16u);
    memcpy(out[1].guid, home_guid, 16u);
    out[1].bytes = home_bytes;
    out[1].name = "KOSMOS HOME";
}

static int name_encode(const char *name, uint16_t out[PART_NAME_UNITS])
{
    unsigned i = 0;

    memset(out, 0, PART_NAME_UNITS * sizeof out[0]);

    if (name == NULL) {
        return PART_OK;
    }

    for (; name[i] != '\0'; i++) {
        unsigned char c = (unsigned char)name[i];

        if (i == PART_NAME_UNITS || c < 0x20u || c > 0x7Eu) {
            return PART_ERR_NAME;
        }

        out[i] = c;
    }

    return PART_OK;
}

static bool slot_taken(const struct part_table *t, uint32_t slot)
{
    for (unsigned i = 0; i < t->count; i++) {
        if (t->entry[i].index == slot) {
            return true;
        }
    }

    /* A slot the array as read has used is never given away, whether or
     * not its entry was listed. */
    return t->raw != NULL
           && slot_read(t->raw, (size_t)((uint64_t)t->slots * t->entry_size),
                        t->entry_size, slot, NULL) != SLOT_UNUSED;
}

/* `news` into `first`..`last` from the next megabyte on, each in the
 * lowest free slot, the entries kept in slot order. */
static int place(struct part_table *t, uint64_t first, uint64_t last,
                 const struct part_new *news, unsigned count)
{
    uint64_t align = part_align_blocks(t->block);
    uint64_t cursor = align_up(first, align);

    if (news == NULL || count == 0u) {
        return PART_ERR_ARGS;
    }

    for (unsigned n = 0; n < count; n++) {
        struct part_entry e;
        uint64_t size;
        uint32_t slot = 0;
        unsigned at;
        int err;

        if (t->count == PART_MOST) {
            return PART_ERR_TOO_MANY;
        }

        while (slot < t->slots && slot_taken(t, slot)) {
            slot++;
        }

        if (slot == t->slots) {
            return PART_ERR_SLOTS;
        }

        if (cursor > last) {
            return PART_ERR_SPACE;
        }

        if (news[n].bytes == 0u) {
            if (n + 1u != count) {
                return PART_ERR_SPACE;
            }
            size = last - cursor + 1u;
        } else {
            if (news[n].bytes % t->block != 0u) {
                return PART_ERR_SPACE;
            }
            size = news[n].bytes / t->block;
        }

        if (size == 0u || size - 1u > last - cursor) {
            return PART_ERR_SPACE;
        }

        memset(&e, 0, sizeof e);
        e.index = slot;
        e.fresh = true;
        memcpy(e.type, news[n].type, 16u);
        memcpy(e.guid, news[n].guid, 16u);
        e.first = cursor;
        e.last = cursor + size - 1u;
        e.attributes = news[n].attributes;

        err = name_encode(news[n].name, e.name);

        if (err != PART_OK) {
            return err;
        }

        at = t->count;

        while (at > 0u && t->entry[at - 1u].index > slot) {
            t->entry[at] = t->entry[at - 1u];
            at--;
        }

        t->entry[at] = e;
        t->count++;

        if (e.last == UINT64_MAX) {
            return PART_ERR_SPACE;
        }

        cursor = align_up(e.last + 1u, align);
    }

    return PART_OK;
}

int part_plan_whole(uint32_t block, uint64_t blocks, const uint8_t disk_guid[16],
                    const struct part_new *news, unsigned count,
                    struct part_table *out)
{
    uint64_t array_blocks;
    int err;

    if (out == NULL || disk_guid == NULL) {
        return PART_ERR_ARGS;
    }

    memset(out, 0, sizeof *out);

    if (!block_ok(block)) {
        return PART_ERR_DISK;
    }

    /* 128 slots of 128 bytes: 5.3.1's 16,384 bytes. */
    array_blocks = PART_ARRAY_LEAST / block;

    if (blocks < 2u * array_blocks + 4u) {
        return PART_ERR_DISK;
    }

    out->block = block;
    out->blocks = blocks;
    memcpy(out->disk_guid, disk_guid, 16u);
    out->slots = PART_NEW_SLOTS;
    out->entry_size = PART_ENTRY_LEAST;
    out->array_lba[0] = 2u;
    out->first_usable = 2u + array_blocks;
    out->array_lba[1] = blocks - 1u - array_blocks;
    out->last_usable = out->array_lba[1] - 1u;
    out->raw = NULL;
    out->new_mbr = true;

    /* What it will be once written. */
    out->mbr.kind = PART_MBR_PROTECTIVE;
    out->copy[0] = out->copy[1] = PART_OK;
    out->agree = true;
    out->sound = true;
    out->why = PART_OK;

    err = place(out, out->first_usable, out->last_usable, news, count);

    return err != PART_OK ? err : part_plan_check(NULL, out);
}

int part_plan_beside(const struct part_table *now, uint64_t first, uint64_t last,
                     const struct part_new *news, unsigned count,
                     struct part_table *out)
{
    int err;

    if (now == NULL || out == NULL) {
        return PART_ERR_ARGS;
    }

    if (!now->sound) {
        return now->why != PART_OK ? now->why : PART_ERR_KEPT;
    }

    if (first > last || first < now->first_usable || last > now->last_usable) {
        return PART_ERR_SPACE;
    }

    *out = *now;
    out->new_mbr = false;

    for (unsigned i = 0; i < out->count; i++) {
        out->entry[i].fresh = false;
    }

    err = place(out, first, last, news, count);

    return err != PART_OK ? err : part_plan_check(now, out);
}

int part_plan_check(const struct part_table *before,
                    const struct part_table *after)
{
    uint64_t array_blocks, align;

    if (after == NULL) {
        return PART_ERR_ARGS;
    }

    if (!block_ok(after->block)) {
        return PART_ERR_DISK;
    }

    if (after->entry_size < PART_ENTRY_LEAST || after->entry_size > PART_ENTRY_MOST
        || !power_of_two(after->entry_size)) {
        return PART_ERR_ENTRY_SIZE;
    }

    if (after->slots == 0u) {
        return PART_ERR_ARRAY;
    }

    array_blocks = part_array_blocks(after);
    align = part_align_blocks(after->block);

    /* The geometry 5.3.1 asks for, with the backup header at the last
     * block. */
    if (after->blocks < 2u * array_blocks + 4u) {
        return PART_ERR_DISK;
    }

    if (after->array_lba[0] < 2u || after->first_usable < array_blocks
        || after->array_lba[0] > after->first_usable - array_blocks) {
        return PART_ERR_ARRAY;
    }

    if (after->first_usable > after->last_usable) {
        return PART_ERR_USABLE;
    }

    if (after->array_lba[1] <= after->last_usable
        || after->array_lba[1] > after->blocks - 1u - array_blocks) {
        return PART_ERR_ARRAY;
    }

    if (all_zero(after->disk_guid, 16u)) {
        return PART_ERR_GUID;
    }

    if (after->count > PART_MOST) {
        return PART_ERR_TOO_MANY;
    }

    for (unsigned i = 0; i < after->count; i++) {
        if (after->entry[i].index >= after->slots
            || (i > 0u && after->entry[i].index <= after->entry[i - 1u].index)) {
            return PART_ERR_SLOTS;
        }
    }

    if (before != NULL) {
        size_t bytes = (size_t)((uint64_t)before->slots * before->entry_size);

        if (!before->sound) {
            return before->why != PART_OK ? before->why : PART_ERR_KEPT;
        }

        /* The disk, its geometry and its array as read: all kept. */
        if (before->block != after->block || before->blocks != after->blocks
            || before->first_usable != after->first_usable
            || before->last_usable != after->last_usable
            || before->array_lba[0] != after->array_lba[0]
            || before->array_lba[1] != after->array_lba[1]
            || before->slots != after->slots
            || before->entry_size != after->entry_size
            || memcmp(before->disk_guid, after->disk_guid, 16u) != 0
            || before->raw == NULL || after->raw == NULL
            || (before->raw != after->raw
                && memcmp(before->raw, after->raw, bytes) != 0)) {
            return PART_ERR_KEPT;
        }

        /* Every partition it had, at its index, unchanged. */
        for (unsigned i = 0; i < before->count; i++) {
            bool kept = false;

            for (unsigned j = 0; j < after->count; j++) {
                if (!after->entry[j].fresh
                    && same_entry(&before->entry[i], &after->entry[j])) {
                    kept = true;
                    break;
                }
            }

            if (!kept) {
                return PART_ERR_KEPT;
            }
        }

        /* And nothing kept that it did not have; a new partition only in a
         * slot the array as read leaves unused. */
        for (unsigned j = 0; j < after->count; j++) {
            const struct part_entry *e = &after->entry[j];

            if (!e->fresh) {
                bool had = false;

                for (unsigned i = 0; i < before->count; i++) {
                    had = had || same_entry(&before->entry[i], e);
                }

                if (!had) {
                    return PART_ERR_KEPT;
                }
            } else if (slot_read(after->raw, bytes, after->entry_size,
                                 e->index, NULL) != SLOT_UNUSED) {
                return PART_ERR_KEPT;
            }
        }
    } else {
        if (after->raw != NULL) {
            return PART_ERR_KEPT;
        }

        for (unsigned j = 0; j < after->count; j++) {
            if (!after->entry[j].fresh) {
                return PART_ERR_KEPT;
            }
        }
    }

    for (unsigned j = 0; j < after->count; j++) {
        const struct part_entry *e = &after->entry[j];

        if (!e->fresh) {
            continue;
        }

        if (all_zero(e->type, 16u)) {
            return PART_ERR_TYPE;
        }

        if (all_zero(e->guid, 16u) || memcmp(e->guid, after->disk_guid, 16u) == 0) {
            return PART_ERR_GUID;
        }

        for (unsigned k = 0; k < after->count; k++) {
            if (k != j && memcmp(e->guid, after->entry[k].guid, 16u) == 0) {
                return PART_ERR_GUID;
            }
        }

        if (e->first % align != 0u) {
            return PART_ERR_ALIGN;
        }

        if (e->last < e->first || e->first < after->first_usable
            || e->last > after->last_usable) {
            return PART_ERR_SPACE;
        }
    }

    if (overlapping(after)) {
        return PART_ERR_OVERLAP;
    }

    return PART_OK;
}

/* ------------------------------------------------------------------ */
/* Bytes                                                               */
/* ------------------------------------------------------------------ */

static void header_write(const struct part_table *t, uint8_t *block,
                         uint64_t my, uint64_t alternate, uint64_t array_lba,
                         uint32_t array_crc)
{
    memset(block, 0, t->block);
    memcpy(block + H_SIGNATURE, PART_GPT_SIGNATURE, 8u);
    put_le32(block + H_REVISION, PART_GPT_REVISION);
    put_le32(block + H_SIZE, PART_GPT_HEADER_BYTES);
    put_le64(block + H_MY_LBA, my);
    put_le64(block + H_ALTERNATE, alternate);
    put_le64(block + H_FIRST_USABLE, t->first_usable);
    put_le64(block + H_LAST_USABLE, t->last_usable);
    memcpy(block + H_DISK_GUID, t->disk_guid, 16u);
    put_le64(block + H_ARRAY_LBA, array_lba);
    put_le32(block + H_SLOTS, t->slots);
    put_le32(block + H_ENTRY_SIZE, t->entry_size);
    put_le32(block + H_ARRAY_CRC, array_crc);

    /* Over HeaderSize with the field zero, which it is until now. */
    put_le32(block + H_CRC, part_crc32(0u, block, PART_GPT_HEADER_BYTES));
}

int part_build(const struct part_table *t, uint8_t *array, size_t array_bytes,
               uint8_t *primary, uint8_t *backup)
{
    uint64_t blocks, bytes;
    uint32_t crc;

    if (t == NULL || array == NULL || primary == NULL || backup == NULL
        || !block_ok(t->block) || t->entry_size < PART_ENTRY_LEAST
        || t->slots == 0u || t->count > PART_MOST) {
        return PART_ERR_ARGS;
    }

    blocks = part_array_blocks(t);
    bytes = (uint64_t)t->slots * t->entry_size;

    if (blocks * t->block > array_bytes) {
        return PART_ERR_ARGS;
    }

    memset(array, 0, (size_t)(blocks * t->block));

    if (t->raw != NULL) {
        memcpy(array, t->raw, (size_t)bytes);
    }

    for (unsigned i = 0; i < t->count; i++) {
        const struct part_entry *e = &t->entry[i];

        if (e->index >= t->slots) {
            return PART_ERR_SLOTS;
        }

        if (e->fresh) {
            entry_write(array + (size_t)e->index * t->entry_size, t->entry_size, e);
        } else if (t->raw == NULL) {
            return PART_ERR_KEPT;     /* a kept entry with nothing to keep it from */
        }
    }

    crc = part_crc32(0u, array, (size_t)bytes);

    header_write(t, primary, 1u, t->blocks - 1u, t->array_lba[0], crc);
    header_write(t, backup, t->blocks - 1u, 1u, t->array_lba[1], crc);

    return PART_OK;
}

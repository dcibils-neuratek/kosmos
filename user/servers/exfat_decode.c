/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * exFAT's boot sector and directory entries, read (`exfat_decode.h`).
 *
 * Every rule below names the section of Microsoft's exFAT file system
 * specification it comes from. Where the specification asks for something
 * this reader does not do, the place says so.
 */

#include <stddef.h>
#include <string.h>

#include "exfat_decode.h"

static uint16_t get_le16(const uint8_t *p)
{
    return (uint16_t)(p[0] | (p[1] << 8));
}

static uint32_t get_le32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16)
           | ((uint32_t)p[3] << 24);
}

static uint64_t get_le64(const uint8_t *p)
{
    return (uint64_t)get_le32(p) | ((uint64_t)get_le32(p + 4) << 32);
}

static bool refused(const char **why, const char *what)
{
    if (why != NULL) {
        *why = what;
    }

    return false;
}

bool exfat_volume_from(const uint8_t *s, unsigned size, struct fat_volume *out,
                       const char **why)
{
    unsigned bps_shift, spc_shift, i;
    uint64_t length, heap_end;
    uint32_t fat_offset, fat_length, heap, count, active;

    memset(out, 0, sizeof(*out));

    if (size < 512u) {
        return refused(why, "a sector shorter than a main boot sector");
    }

    /* JumpBoot and FileSystemName - Main Boot Sector, 3.1.1 and 3.1.2. */
    if (s[0] != 0xEBu || s[1] != 0x76u || s[2] != 0x90u
        || memcmp(s + 3, "EXFAT   ", 8) != 0) {
        return refused(why, "not an exFAT main boot sector");
    }

    /* MustBeZero, 3.1.3: "the range of the packed BIOS parameter block on
     * FAT12/16/32 volumes" - what keeps a FAT reader from taking this for one. */
    for (i = 11; i < 64u; i++) {
        if (s[i] != 0u) {
            return refused(why, "MustBeZero is not zero");
        }
    }

    /* BootSignature, 3.1.21. */
    if (s[510] != 0x55u || s[511] != 0xAAu) {
        return refused(why, "no boot signature");
    }

    /* FileSystemRevision, 3.1.12: this specification is revision 1.00, and
     * "implementations of this specification should not attempt to mount any
     * exFAT volume which describes a major revision number other than 1". */
    if (s[105] != 1u) {
        return refused(why, "an exFAT major revision other than 1");
    }

    /* BytesPerSectorShift, 3.1.14: 9 to 12. SectorsPerClusterShift, 3.1.15:
     * "at most 25 - BytesPerSectorShift", a cluster of 32 MB at most. */
    bps_shift = s[108];
    spc_shift = s[109];

    if (bps_shift < 9u || bps_shift > 12u) {
        return refused(why, "BytesPerSectorShift outside 9 to 12");
    }

    if (spc_shift > 25u - bps_shift) {
        return refused(why, "a cluster larger than 32 MB");
    }

    /* NumberOfFats, 3.1.16: 1, or 2 for TexFAT. */
    if (s[110] != 1u && s[110] != 2u) {
        return refused(why, "NumberOfFats is neither 1 nor 2");
    }

    length = get_le64(s + 72);
    fat_offset = get_le32(s + 80);
    fat_length = get_le32(s + 84);
    heap = get_le32(s + 88);
    count = get_le32(s + 92);

    /* VolumeLength, 3.1.5: "at least 2^20 / 2^BytesPerSectorShift", a megabyte. */
    if (length < ((uint64_t)1u << (20u - bps_shift))) {
        return refused(why, "a volume smaller than a megabyte");
    }

    /* FatOffset, 3.1.6: at least 24, past the main and backup boot regions. */
    if (fat_offset < 24u) {
        return refused(why, "FatOffset inside the boot regions");
    }

    /* ClusterHeapOffset, 3.1.8: at least FatOffset + FatLength * NumberOfFats. */
    if ((uint64_t)heap < (uint64_t)fat_offset + (uint64_t)fat_length * s[110]) {
        return refused(why, "a cluster heap that begins inside the FAT");
    }

    /* ClusterCount, 3.1.9: no more than the heap holds, nor 2^32 - 11. */
    heap_end = (uint64_t)heap + ((uint64_t)count << spc_shift);

    if (count == 0u || count > 0xFFFFFFF5u || heap_end > length) {
        return refused(why, "a ClusterCount the volume cannot hold");
    }

    /* FatLength, 3.1.7: room for ClusterCount + 2 entries of four bytes. */
    if (((uint64_t)fat_length << bps_shift) < ((uint64_t)count + 2u) * 4u) {
        return refused(why, "a FAT too small for the volume's clusters");
    }

    /* VolumeFlags' ActiveFat, 3.1.13.1: which FAT is in use, and 1 only when
     * there are two. */
    active = get_le16(s + 106) & 1u;

    if (active != 0u && s[110] < 2u) {
        return refused(why, "ActiveFat names a second FAT there is not");
    }

    out->kind = FAT_EX;
    out->bytes_per_sector = 1u << bps_shift;
    out->sectors_per_cluster = 1u << spc_shift;
    out->cluster_bytes = 1u << (bps_shift + spc_shift);
    out->reserved_sectors = fat_offset + active * fat_length;
    out->fats = s[110];
    out->fat_sectors = fat_length;
    out->total_sectors = length;
    out->first_data_sector = heap;
    out->clusters = count;

    /* FirstClusterOfRootDirectory, 3.1.10. */
    out->root_cluster = get_le32(s + 96);

    if (out->root_cluster < 2u || out->root_cluster > count + 1u) {
        return refused(why, "the root directory is not one of the volume's clusters");
    }

    /* VolumeSerialNumber, 3.1.11. */
    out->serial = get_le32(s + 100);
    out->has_serial = true;

    return true;
}

void exfat_set_clear(struct exfat_set *set)
{
    memset(set, 0, sizeof(*set));
}

uint16_t exfat_entry_checksum(uint16_t sum, const uint8_t *e, bool primary)
{
    /* EntrySetChecksum, 6.3.3: rotate right and add, skipping SetChecksum's
     * own two bytes in the first entry. */
    for (unsigned i = 0; i < 32u; i++) {
        if (primary && (i == 2u || i == 3u)) {
            continue;
        }

        sum = (uint16_t)(((sum & 1u) ? 0x8000u : 0u) + (sum >> 1) + e[i]);
    }

    return sum;
}

uint32_t exfat_bitmap_used(const uint8_t *bytes, uint32_t bits)
{
    uint32_t used = 0;

    /* BitmapEntry, 7.1.5: bit N of the bitmap is cluster N + 2, 1 in use. */
    for (uint32_t i = 0; i < bits / 8u; i++) {
        used += (uint32_t)__builtin_popcount(bytes[i]);
    }

    if (bits % 8u) {
        used += (uint32_t)__builtin_popcount(bytes[bits / 8u] & ((1u << (bits % 8u)) - 1u));
    }

    return used;
}

/* The set, made into an entry, once its last secondary has come. */
static enum fat_step finish(struct exfat_set *set, struct fat_dirent *out)
{
    bool good = set->stream && set->name_length > 0u
                && set->name_got >= set->name_length
                && set->checksum == set->expect;

    if (!good) {
        exfat_set_clear(set);
        return FAT_STEP_SKIP;
    }

    memset(out, 0, sizeof(*out));
    fat_utf16_name(set->units, set->name_length, out->name, sizeof(out->name));

    /* FileAttributes, 7.4.4: the same bits as FAT's DIR_Attr. */
    out->attributes = (uint8_t)set->attributes;
    out->directory = (set->attributes & FAT_ATTR_DIRECTORY) != 0u;
    out->long_name = true;

    /* LastModifiedTimestamp, 7.4.8 and 7.4.8's Timestamp Fields: DOS's time
     * in the low half and its date in the high. */
    out->write_time = (uint16_t)set->modified;
    out->write_date = (uint16_t)(set->modified >> 16);

    /*
     * GeneralSecondaryFlags, 6.4.2.1: AllocationPossible clear means
     * FirstCluster and DataLength "are undefined", which is a file of no
     * clusters; NoFatChain means "the associated allocation is one
     * contiguous series of clusters" and the FAT entries for it are not
     * to be read.
     */
    if (set->flags & 1u) {
        out->first_cluster = set->first_cluster;
        out->size = set->data_length;
        out->valid_size = set->valid_length;
        out->contiguous = (set->flags & 2u) != 0u;
    }

    exfat_set_clear(set);

    if (out->first_cluster == 0u && out->size != 0u) {
        return FAT_STEP_SKIP;           /* bytes, and nowhere for them to be */
    }

    return FAT_STEP_ENTRY;
}

enum fat_step exfat_dirent_step(const struct fat_volume *v, const uint8_t *e,
                                struct exfat_set *set, struct fat_dirent *out)
{
    uint8_t type = e[0];

    (void)v;

    /* EntryType, 6.2.1: 0x00 is the end of the directory; InUse clear is an
     * unused entry, which "shall not" be part of a set. */
    if (type == 0x00u) {
        exfat_set_clear(set);
        return FAT_STEP_END;
    }

    if ((type & 0x80u) == 0u) {
        exfat_set_clear(set);
        return FAT_STEP_SKIP;
    }

    /* TypeCategory, 6.2.1.2: bit 6 set is a secondary entry. */
    if (type & 0x40u) {
        if (!set->active) {
            return FAT_STEP_SKIP;       /* of a set this reader does not keep */
        }

        set->checksum = exfat_entry_checksum(set->checksum, e, false);

        if (type == 0xC0u) {
            /* Stream Extension, 7.6: "immediately follow the File
             * directory entry". */
            if (set->stream || set->name_got != 0u) {
                set->active = false;
            } else {
                set->stream = true;
                set->flags = e[1];
                set->name_length = e[3];
                set->valid_length = get_le64(e + 8);
                set->first_cluster = get_le32(e + 20);
                set->data_length = get_le64(e + 24);

                /* ValidDataLength, 7.6.5: "between 0 and DataLength". */
                if (set->valid_length > set->data_length) {
                    set->active = false;
                }
            }
        } else if (type == 0xC1u) {
            /* File Name, 7.7: fifteen units each, after the stream. */
            if (!set->stream) {
                set->active = false;
            } else {
                for (unsigned i = 0; i < 15u && set->name_got < set->name_length; i++) {
                    set->units[set->name_got++] = get_le16(e + 2u + 2u * i);
                }
            }
        }

        /* Any other secondary is benign (6.4): counted, and its contents not
         * read. */

        if (!set->active) {
            exfat_set_clear(set);
            return FAT_STEP_SKIP;
        }

        if (--set->left == 0u) {
            return finish(set, out);
        }

        return FAT_STEP_PIECE;
    }

    /* A primary entry, so any set before it ended short. */
    exfat_set_clear(set);

    if (type == 0x85u) {
        /* File, 7.4: SecondaryCount "at least 2 and at most 18". */
        if (e[1] < 2u || e[1] > 18u) {
            return FAT_STEP_SKIP;
        }

        set->active = true;
        set->left = e[1];
        set->expect = get_le16(e + 2);
        set->attributes = get_le16(e + 4);
        set->modified = get_le32(e + 12);
        set->checksum = exfat_entry_checksum(0u, e, true);
        return FAT_STEP_PIECE;
    }

    if (type == 0x83u) {
        /* Volume Label, 7.3: CharacterCount "11 or less". */
        uint16_t units[11];
        unsigned n = e[1];

        if (n > 11u) {
            return FAT_STEP_SKIP;
        }

        for (unsigned i = 0; i < n; i++) {
            units[i] = get_le16(e + 2u + 2u * i);
        }

        memset(out, 0, sizeof(*out));
        fat_utf16_name(units, n, out->name, sizeof(out->name));
        return FAT_STEP_LABEL;
    }

    if (type == 0x81u) {
        /* Allocation Bitmap, 7.1: BitmapFlags' bit 0 says which of the two. */
        memset(out, 0, sizeof(*out));
        out->attributes = e[1] & 1u;
        out->first_cluster = get_le32(e + 20);
        out->size = get_le64(e + 24);
        return FAT_STEP_BITMAP;
    }

    /* The Up-case Table (0x82), a Volume GUID (0xA0) and anything a later
     * revision adds: nothing a listing shows. Names are compared without
     * regard to ASCII case only (`fat_name_matches`), so the up-case table
     * is not read, and NameHash is not checked against it. */
    return FAT_STEP_SKIP;
}

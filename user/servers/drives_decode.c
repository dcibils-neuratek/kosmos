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
 * over both. Both are read by the Partition Kit (`kits/partition/`), the
 * one reader of either in the system; this turns what it found into the
 * drive server's partitions.
 */

#include <string.h>
#include <strings.h>

#include "drives_decode.h"

/* `user/include/bytes.h`, by its path from here, which the host test's
 * include path reaches as well as the image's. */
#include "../include/bytes.h"

bool mbr_is_protective(const uint8_t *sector, unsigned size)
{
    return part_mbr_read(sector, size, NULL) == PART_MBR_PROTECTIVE;
}

unsigned mbr_partitions(const uint8_t *sector, unsigned size,
                        struct drives_part *out, unsigned most)
{
    struct part_mbr mbr;
    unsigned i, found = 0;
    int kind = part_mbr_read(sector, size, &mbr);

    if (out == NULL || most == 0) {
        return 0;
    }

    /*
     * A protective MBR names the whole drive as one 0xEE partition so that a
     * tool which does not know about GPT sees the space as taken. Offering it
     * as a volume would put the entire drive in `/Drives` beside the real
     * partitions on it.
     */
    if (kind == PART_MBR_NONE || kind == PART_MBR_PROTECTIVE) {
        return 0;
    }

    for (i = 0; i < MBR_ENTRIES && found < most; i++) {
        const struct part_mbr_record *r = &mbr.record[i];

        if (r->blocks == 0u) {
            continue;           /* an empty slot */
        }

        out[found].first = r->first;
        out[found].sectors = r->blocks;
        out[found].type = r->type;
        out[found].gpt = false;
        out[found].has_guid = false;
        memset(out[found].guid, 0, 16u);
        memset(out[found].type_guid, 0, 16u);
        found++;
    }

    return found;
}

bool drives_part_is_data(const struct drives_part *p)
{
    if (p == NULL) {
        return false;
    }

    if (p->gpt) {
        return memcmp(p->type_guid, PART_TYPE_BASIC_DATA, 16) == 0;
    }

    switch (p->type) {
    case 0x01: case 0x04: case 0x06: case 0x07:
    case 0x0B: case 0x0C: case 0x0E:
        return true;
    default:
        return false;
    }
}

/* Whether boot word `word` names the GUID `text`, whatever its case. */
static bool word_names(const char *word, const char *text)
{
    return word != NULL && strlen(word) == 36u && strcasecmp(word, text) == 0;
}

enum drives_role drives_part_role(const struct drives_part *p, bool internal, bool kfs,
                                  bool guarded, const char *home, const char *sandboxes,
                                  const char *models)
{
    if (p == NULL) {
        return ROLE_KIND_NONE;
    }

    if (p->has_guid) {
        char text[37];

        part_guid_text(p->guid, text);

        if (word_names(home, text)) {
            return ROLE_KIND_HOME;
        }

        if (word_names(sandboxes, text)) {
            return ROLE_KIND_SANDBOXES;
        }

        if (word_names(models, text)) {
            return ROLE_KIND_MODELS;
        }
    }

    if (guarded) {
        return ROLE_KIND_HELD;
    }

    if (kfs) {
        return ROLE_KIND_KOSMOS;
    }

    if (!internal) {
        return ROLE_KIND_NONE;
    }

    if (p->gpt ? memcmp(p->type_guid, PART_TYPE_ESP, 16) == 0 : p->type == 0xEFu) {
        return ROLE_KIND_FIRMWARE;
    }

    return drives_part_is_data(p) ? ROLE_KIND_NONE : ROLE_KIND_MACHINE;
}

const char *drives_role_name(enum drives_role role, const struct drives_part *p)
{
    switch (role) {
    case ROLE_KIND_HOME:        return "Kosmos Home";
    case ROLE_KIND_SANDBOXES:   return "Kosmos Sandboxes";
    case ROLE_KIND_MODELS:      return "Kosmos Models";
    case ROLE_KIND_HELD:        return "Kosmos in use";
    case ROLE_KIND_KOSMOS:      return "Kosmos disk";
    case ROLE_KIND_FIRMWARE:    return "EFI system";
    case ROLE_KIND_MACHINE:
        if (p != NULL && p->gpt && memcmp(p->type_guid, PART_TYPE_MS_RESERVED, 16) == 0) {
            return "Microsoft reserved";
        }

        if (p != NULL && (p->gpt ? memcmp(p->type_guid, PART_TYPE_WIN_RECOVERY, 16) == 0
                                 : p->type == 0x27u)) {
            return "Windows recovery";
        }

        return NULL;
    default:
        return NULL;
    }
}

unsigned gpt_partitions(const uint8_t *entries, unsigned bytes,
                        unsigned entry_size, unsigned count,
                        struct drives_part *out, unsigned most)
{
    unsigned i, found = 0;

    if (entries == NULL || out == NULL || most == 0) {
        return 0;
    }

    for (i = 0; i < count && found < most; i++) {
        struct part_entry e;

        if (!part_entry_decode(entries, bytes, entry_size, i, &e)) {
            continue;
        }

        out[found].first = e.first;
        out[found].sectors = e.last - e.first + 1u;
        out[found].type = 0u;
        out[found].gpt = true;
        memcpy(out[found].type_guid, e.type, 16u);
        memcpy(out[found].guid, e.guid, 16u);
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

/* Sectors of a partition the probe wants: 0, 1024 bytes in, the end of
 * the first 4 KB page, the first four 2048-byte descriptors after 32 KB, and
 * 64 KB in. */
const uint32_t drives_probe_at[DRIVES_PROBE_COUNT] = { 0, 2, 7, 64, 68, 72, 76, 128 };

static uint32_t be16(const uint8_t *p) { return (uint32_t)p[0] << 8 | p[1]; }
static uint32_t be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}
static uint32_t le16(const uint8_t *p) { return (uint32_t)p[1] << 8 | p[0]; }
static uint32_t le32(const uint8_t *p)
{
    return (uint32_t)p[3] << 24 | (uint32_t)p[2] << 16 | (uint32_t)p[1] << 8 | p[0];
}

void drives_label_copy(char *out, unsigned size, const uint8_t *from,
                       unsigned bytes)
{
    unsigned i, n = 0, keep = 0;

    if (out == NULL || size == 0u) {
        return;
    }

    for (i = 0; i < bytes && from != NULL && n + 1u < size; i++) {
        uint8_t c = from[i];

        if (c == 0u) {
            break;
        }

        out[n++] = (c >= 0x20u && c < 0x7Fu && c != '/') ? (char)c : '_';

        if (c != ' ') {
            keep = n;
        }
    }

    out[keep] = '\0';           /* trailing spaces are padding */
}

static void say(struct drives_facts *f, const char *text)
{
    unsigned n = 0;

    while (text[n] != '\0' && n + 1u < sizeof(f->detail)) {
        f->detail[n] = text[n];
        n++;
    }

    f->detail[n] = '\0';
}

/* "Version 4" and its like, without a printf in a freestanding server. */
static void say_number(struct drives_facts *f, const char *before, uint32_t number,
                       const char *after)
{
    char digits[11], text[DRIVES_DETAIL_BYTES];
    unsigned n = 0, d = 0, i;

    do {
        digits[d++] = (char)('0' + number % 10u);
        number /= 10u;
    } while (number != 0u && d < sizeof(digits));

    for (i = 0; before[i] != '\0' && n + 1u < sizeof(text); i++) text[n++] = before[i];
    while (d > 0u && n + 1u < sizeof(text)) text[n++] = digits[--d];
    for (i = 0; after[i] != '\0' && n + 1u < sizeof(text); i++) text[n++] = after[i];

    text[n] = '\0';
    say(f, text);
}

static void take_uuid(struct drives_facts *f, const uint8_t *from)
{
    unsigned i, any = 0;

    for (i = 0; i < 16u; i++) {
        f->uuid[i] = from[i];
        any |= from[i];
    }

    f->has_uuid = any != 0u;
}

/* A block size a superblock gave, kept only if it is one: a power of two
 * from 512 bytes to 64 KB. */
static uint32_t block_or_zero(uint64_t bytes)
{
    return (bytes >= 512u && bytes <= 65536u && (bytes & (bytes - 1u)) == 0u)
           ? (uint32_t)bytes : 0u;
}

/* The ext family: one superblock, and which of the three it is told by the
 * features it asks a reader to understand (the ext4 disk layout). */
static bool probe_ext(const uint8_t *s, struct drives_facts *f)
{
    uint32_t compat, incompat, ro;

    if (le16(s + 56) != 0xEF53u) {
        return false;
    }

    compat = le32(s + 92);      /* s_feature_compat */
    incompat = le32(s + 96);    /* s_feature_incompat */
    ro = le32(s + 100);         /* s_feature_ro_compat */

    /* EXTENTS 0x40, 64BIT 0x80, FLEX_BG 0x200; HUGE_FILE 0x8, DIR_NLINK
     * 0x20, EXTRA_ISIZE 0x40, GDT_CSUM 0x10 and METADATA_CSUM 0x400 among the read-only
     * ones - what ext3 never wrote. */
    if ((incompat & 0x2C0u) != 0u || (ro & 0x478u) != 0u) {
        f->fs = FS_KIND_EXT4;

        if ((incompat & 0x80u) && (compat & 0x4u)) say(f, "journalled, extents, 64-bit");
        else if (incompat & 0x80u)                 say(f, "extents, 64-bit");
        else if (compat & 0x4u)                    say(f, "journalled, extents");
        else                                       say(f, "extents, no journal");
    } else if (compat & 0x4u) {                    /* HAS_JOURNAL */
        f->fs = FS_KIND_EXT3;
        say(f, "journalled");
    } else {
        f->fs = FS_KIND_EXT2;
    }

    if (le32(s + 24) <= 6u) {   /* s_log_block_size: 1024 << it */
        f->block_size = block_or_zero(1024ull << le32(s + 24));
    }

    drives_label_copy(f->label, sizeof(f->label), s + 120, 16);  /* s_volume_name */
    take_uuid(f, s + 104);                                       /* s_uuid */
    return true;
}

bool drives_probe(const uint8_t *const sectors[DRIVES_PROBE_COUNT],
                  struct drives_facts *out)
{
    const uint8_t *s0 = sectors[0], *s2 = sectors[1], *s7 = sectors[2];
    const uint8_t *s64 = sectors[3], *s128 = sectors[7];
    unsigned i;

    memset(out, 0, sizeof(*out));
    out->fs = FS_KIND_OTHER;

    if (s0 != NULL) {
        if (memcmp(s0, "LUKS\xBA\xBE", 6) == 0) {
            out->fs = FS_KIND_LUKS;

            if (be16(s0 + 6) == 2u) {
                say(out, "LUKS2, encrypted");
                drives_label_copy(out->label, sizeof(out->label), s0 + 24, 48);
            } else {
                say_number(out, "LUKS", be16(s0 + 6), ", encrypted");
            }

            return true;
        }

        if (memcmp(s0, "XFSB", 4) == 0) {
            out->fs = FS_KIND_XFS;
            out->block_size = block_or_zero(be32(s0 + 4));   /* sb_blocksize */
            say_number(out, "version ", be16(s0 + 100) & 0xFu, "");
            drives_label_copy(out->label, sizeof(out->label), s0 + 108, 12);
            take_uuid(out, s0 + 32);                         /* sb_uuid */
            return true;
        }

        if (memcmp(s0 + 3, "ReFS\0\0\0\0", 8) == 0) {
            out->fs = FS_KIND_REFS;
            return true;
        }

        if (memcmp(s0 + 32, "NXSB", 4) == 0) {
            out->fs = FS_KIND_APFS;
            out->block_size = block_or_zero(le32(s0 + 36));  /* nx_block_size */
            say(out, "a container of volumes");
            take_uuid(out, s0 + 72);                         /* nx_uuid */
            return true;
        }
    }

    if (s7 != NULL && (memcmp(s7 + 502, "SWAPSPACE2", 10) == 0
                       || memcmp(s7 + 502, "SWAP-SPACE", 10) == 0)) {
        out->fs = FS_KIND_SWAP;
        out->block_size = 4096u;

        if (s7[502 + 4] == 'S' && s2 != NULL) {             /* SWAPSPACE2 */
            say_number(out, "version ", le32(s2), "");
            drives_label_copy(out->label, sizeof(out->label), s2 + 28, 16);
            take_uuid(out, s2 + 12);
        }

        return true;
    }

    if (s2 != NULL) {
        if (probe_ext(s2, out)) {
            return true;
        }

        if (s2[0] == 'H' && (s2[1] == '+' || s2[1] == 'X')) {
            out->fs = FS_KIND_HFSPLUS;
            out->block_size = block_or_zero(be32(s2 + 40));  /* blockSize */

            /* attributes bit 13, kHFSVolumeJournaledBit; HX is HFSX, whose
             * names are compared with case. */
            if (s2[1] == 'X') {
                say(out, (be32(s2 + 4) & 0x2000u) ? "case-sensitive, journalled"
                                                   : "case-sensitive");
            } else if (be32(s2 + 4) & 0x2000u) {
                say(out, "journalled");
            }

            return true;
        }

        if (s2[0] == 'B' && s2[1] == 'D') {
            /* The Master Directory Block. drVN at 36 is a Pascal string of
             * up to 27 characters; drEmbedSigWord at 0x7C is "H+" when this
             * is only the wrapper round an HFS+ volume, as Macs wrote until
             * 2000 - and the wrapper's name is the volume's. */
            unsigned length = s2[36] > 27u ? 27u : s2[36];

            drives_label_copy(out->label, sizeof(out->label), s2 + 37, length);

            if (s2[0x7C] == 'H' && s2[0x7D] == '+') {
                out->fs = FS_KIND_HFSPLUS;
                say(out, "inside an HFS wrapper");
            } else {
                out->fs = FS_KIND_HFS;
                out->block_size = be32(s2 + 20);                 /* drAlBlkSiz */
            }

            return true;
        }

        if (le32(s2) == 0xF2F52010u) {
            out->fs = FS_KIND_F2FS;

            if (le32(s2 + 16) <= 16u) {                         /* log_blocksize */
                out->block_size = block_or_zero(1ull << le32(s2 + 16));
            }

            {
                char text[DRIVES_DETAIL_BYTES];
                struct drives_facts tmp;

                memset(&tmp, 0, sizeof(tmp));
                say_number(&tmp, "version ", le16(s2 + 4), ".");
                memcpy(text, tmp.detail, sizeof(text));
                say_number(&tmp, text, le16(s2 + 6), "");
                say(out, tmp.detail);
            }

            return true;
        }
    }

    if (s64 != NULL && memcmp(s64, "JFS1", 4) == 0) {
        out->fs = FS_KIND_JFS;
        return true;
    }

    /* UDF before ISO 9660: a disc that is both carries both, and UDF is
     * what its files are kept in. */
    for (i = 3; i < 7u; i++) {
        const uint8_t *d = sectors[i];

        if (d != NULL && (memcmp(d + 1, "NSR02", 5) == 0 || memcmp(d + 1, "NSR03", 5) == 0)) {
            out->fs = FS_KIND_UDF;
            say(out, d[5] == '3' ? "UDF 2.00 or later" : "UDF 1.02 to 1.50");
            return true;
        }
    }

    if (s64 != NULL && s64[0] == 1u && memcmp(s64 + 1, "CD001", 5) == 0) {
        out->fs = FS_KIND_ISO9660;
        out->block_size = block_or_zero(le16(s64 + 128));       /* logical block size */
        drives_label_copy(out->label, sizeof(out->label), s64 + 40, 32);  /* volume id */
        return true;
    }

    if (s128 != NULL && memcmp(s128 + 64, "_BHRfS_M", 8) == 0) {
        out->fs = FS_KIND_BTRFS;
        out->block_size = block_or_zero(le32(s128 + 0x90));     /* sectorsize */
        drives_label_copy(out->label, sizeof(out->label), s128 + 0x12B, 40);
        take_uuid(out, s128 + 32);                              /* fsid */
        return true;
    }

    return false;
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

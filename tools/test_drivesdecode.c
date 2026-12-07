/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `drives_decode.c` on this machine: where the volumes on a drive are, and
 * what they are called (USB step 6b).
 *
 * The bytes are built here, from what each table's specification says one
 * looks like, so the awkward cases can be asked about a byte at a time -
 * `fat_decode.c`'s arrangement and `storage_decode.c`'s before it.
 *
 * **What this is watching for is the cases a real drive rarely shows.** A
 * table read correctly on Diego's Kingston says nothing about a protective
 * MBR, an entry whose type byte is set and whose sector count is zero, a GPT
 * entry that ends before it starts, or a label of nothing but padding. Those
 * are where a reader either refuses or quietly offers a volume that is not
 * there.
 */

#include <stdio.h>
#include <string.h>

#include "../user/servers/drives_decode.h"
#include "../user/servers/kfs.h"

/*
 * A kfs volume `mkfs` really wrote, made by the Makefile rule beside this
 * test with `tools/kfs.lua` - on `user/servers/kfs.c`, which places every
 * byte as the machine's `kfs.lua` does (`tools/test_kfs_cross.lua`).
 */
#ifndef KFS_FIXTURE
#define KFS_FIXTURE "build/host/kfs-fixture.img"
#endif

static int checks;
static int failures;

static void check(int ok, const char *what)
{
    if (ok) {
        checks++;
    } else {
        failures++;
        printf("  FAIL: %s\n", what);
    }
}

static void put32(unsigned char *p, uint32_t v)
{
    p[0] = (unsigned char)(v & 0xFFu);
    p[1] = (unsigned char)((v >> 8) & 0xFFu);
    p[2] = (unsigned char)((v >> 16) & 0xFFu);
    p[3] = (unsigned char)((v >> 24) & 0xFFu);
}

static void put64(unsigned char *p, uint64_t v)
{
    put32(p, (uint32_t)(v & 0xFFFFFFFFu));
    put32(p + 4, (uint32_t)(v >> 32));
}

/* One MBR entry: its type at +4, first sector at +8, count at +12 - the
 * layout `tools/test_fat.py` already writes to. */
static void mbr_entry(unsigned char *sector, unsigned slot, unsigned char type,
                      uint32_t first, uint32_t sectors)
{
    unsigned char *e = sector + MBR_TABLE_AT + slot * MBR_ENTRY_BYTES;

    e[4] = type;
    put32(e + 8, first);
    put32(e + 12, sectors);
}

static void mbr_sign(unsigned char *sector)
{
    sector[510] = 0x55u;
    sector[511] = 0xAAu;
}

static void test_mbr(void)
{
    unsigned char s[512];
    struct drives_part parts[DRIVES_PARTS_MAX];
    unsigned n;

    memset(s, 0, sizeof(s));
    mbr_sign(s);
    mbr_entry(s, 0, MBR_TYPE_FAT32_LBA, 2048u, 100000u);
    mbr_entry(s, 1, MBR_TYPE_FAT16_LBA, 200000u, 50000u);

    n = mbr_partitions(s, sizeof(s), parts, DRIVES_PARTS_MAX);
    check(n == 2, "two MBR partitions are found");
    check(n == 2 && parts[0].first == 2048u && parts[0].sectors == 100000u,
          "the first partition's place is read");
    check(n == 2 && !parts[0].has_guid && !parts[1].has_guid,
          "an MBR partition has no GUID to be remembered by");
    check(n == 2 && parts[0].type == MBR_TYPE_FAT32_LBA && !parts[0].gpt,
          "its type byte is kept and it is not marked GPT");
    check(n == 2 && parts[1].first == 200000u,
          "the second partition is read past the first");

    /* No signature: not a table at all. */
    memset(s, 0, sizeof(s));
    mbr_entry(s, 0, MBR_TYPE_FAT32_LBA, 2048u, 100000u);
    check(mbr_partitions(s, sizeof(s), parts, DRIVES_PARTS_MAX) == 0,
          "a sector with no 0x55 0xAA holds no partitions");

    /*
     * A type byte with no sectors is an empty slot. Formatting tools leave
     * these behind, and a reader that trusted the type would offer a volume
     * at sector zero of length zero.
     */
    memset(s, 0, sizeof(s));
    mbr_sign(s);
    mbr_entry(s, 0, MBR_TYPE_FAT32_LBA, 0u, 0u);
    mbr_entry(s, 2, MBR_TYPE_FAT16_LBA, 4096u, 1000u);
    n = mbr_partitions(s, sizeof(s), parts, DRIVES_PARTS_MAX);
    check(n == 1 && parts[0].first == 4096u,
          "an entry of no sectors is an empty slot however its type reads");

    /* A protective MBR is the whole drive as 0xEE, and is not a volume. */
    memset(s, 0, sizeof(s));
    mbr_sign(s);
    mbr_entry(s, 0, MBR_TYPE_GPT_PROTECTIVE, 1u, 0xFFFFFFFFu);
    check(mbr_is_protective(s, sizeof(s)),
          "a lone 0xEE entry is a protective MBR");
    check(mbr_partitions(s, sizeof(s), parts, DRIVES_PARTS_MAX) == 0,
          "a protective MBR offers no partitions of its own");

    /* 0xEE beside a real partition is not protective - that is a drive
     * somebody has half-converted, and the real one still counts. */
    mbr_entry(s, 1, MBR_TYPE_FAT32_LBA, 2048u, 1000u);
    check(!mbr_is_protective(s, sizeof(s)),
          "0xEE beside a real partition is not a protective MBR");
    check(mbr_partitions(s, sizeof(s), parts, DRIVES_PARTS_MAX) == 2,
          "and both of its entries are offered");

    /* An empty table is signed and holds nothing. */
    memset(s, 0, sizeof(s));
    mbr_sign(s);
    check(mbr_partitions(s, sizeof(s), parts, DRIVES_PARTS_MAX) == 0,
          "a signed but empty table holds no partitions");
    check(!mbr_is_protective(s, sizeof(s)),
          "an empty table is not protective either");
}

static const unsigned char unique_guid[16] = {
    0x95, 0x1D, 0x23, 0xBA, 0x76, 0x95, 0x49, 0x43,
    0xA3, 0x59, 0x1D, 0x3F, 0xD2, 0xB0, 0x45, 0xD8,
};

/* Kosmos's own partition type as a GPT keeps it - `8A9DC8A8-83CF-4F7F-962B-
 * 43157A68F14A`, the first three fields little-endian - which is what
 * `diskfs` looks for on a stick (`tools/mkusb_image.py`). */
static const unsigned char kosmos_type[16] = {
    0xA8, 0xC8, 0x9D, 0x8A, 0xCF, 0x83, 0x7F, 0x4F,
    0x96, 0x2B, 0x43, 0x15, 0x7A, 0x68, 0xF1, 0x4A,
};

static void test_gpt(void)
{
    unsigned char entries[512];
    struct drives_part parts[DRIVES_PARTS_MAX];
    unsigned n;
    char text[37];

    /* Where the header says the array is, and the header's own checks, are
     * the Partition Kit's: `tools/test_partition.c`. */

    memset(entries, 0, sizeof(entries));

    /* Entry 0: used, sectors 2048 to 4095 inclusive, and a unique GUID of
     * sixteen different bytes, so one read from the wrong offset cannot
     * match it by coincidence. */
    memcpy(entries, kosmos_type, sizeof(kosmos_type));
    memcpy(entries + 16, unique_guid, sizeof(unique_guid));
    put64(entries + 32, 2048u);
    put64(entries + 40, 4095u);

    /* Entry 1: unused - an all-zero type GUID - but with a plausible range,
     * which is what an entry array full of blanks looks like. */
    put64(entries + 128 + 32, 9000u);
    put64(entries + 128 + 40, 9999u);

    /* Entry 2: used, and ending before it starts. */
    entries[256] = 0xA2u;
    put64(entries + 256 + 32, 5000u);
    put64(entries + 256 + 40, 4000u);

    /* Entry 3: used, one sector long - the smallest a partition can be. */
    entries[384] = 0xA2u;
    put64(entries + 384 + 32, 7000u);
    put64(entries + 384 + 40, 7000u);

    n = gpt_partitions(entries, sizeof(entries), 128u, 4u, parts,
                       DRIVES_PARTS_MAX);
    check(n == 2, "an unused entry and a backwards one are both skipped");
    check(n == 2 && parts[0].first == 2048u && parts[0].sectors == 2048u,
          "a GPT partition's length counts its last sector");
    check(n == 2 && parts[0].gpt && parts[0].type == 0u,
          "a GPT partition is marked as one and carries no MBR type");
    check(n == 2 && parts[1].first == 7000u && parts[1].sectors == 1u,
          "a partition of one sector is one sector long");
    check(n == 2 && parts[0].has_guid
          && memcmp(parts[0].guid, unique_guid, 16) == 0,
          "a GPT partition carries its UniquePartitionGUID, bytes 16 to 31");
    check(n == 2 && memcmp(parts[0].type_guid, kosmos_type, 16) == 0
          && parts[1].type_guid[0] == 0xA2u,
          "a GPT partition carries its PartitionTypeGUID, bytes 0 to 15");

    /* Written out as a person and `diskfs` read one: the first three
     * fields turned round, upper-case, the dashes where they go. */
    part_guid_text(parts[0].type_guid, text);
    check(strcmp(text, "8A9DC8A8-83CF-4F7F-962B-43157A68F14A") == 0,
          "a type GUID is written out as the specification spells it");
    part_guid_text(unique_guid, text);
    check(strcmp(text, "BA231D95-9576-4349-A359-1D3FD2B045D8") == 0,
          "a unique GUID is written out the same way");

    /* The header may claim more entries than the bytes really given. */
    n = gpt_partitions(entries, 256u, 128u, 4u, parts, DRIVES_PARTS_MAX);
    check(n == 1,
          "only the entries the bytes actually hold are read, whatever the "
          "header claimed");
}

static void test_kfs(void)
{
    unsigned char block[4096];
    struct kfs_super sb;
    unsigned char bitmap[8];

    /*
     * **A superblock `mkfs` really wrote**, not one built here.
     *
     * This test first hand-assembled one from the constants in
     * `drives_decode.h`, and it passed while agreeing with nothing: a 32 MB
     * volume's real `inode_count` is 512, its journal starts at 18 and its
     * data at 274, where the invented numbers were 64, 40 and 64. That header
     * was a second copy of a layout written down first in `kfs.lua`, and
     * since `docs/diskfs.md` step 4 there is no second copy: the drive
     * server reads a volume with `kfs.c`'s own `kfs_super_decode` and
     * `kfs_bitmap_free`, and these checks are of those.
     *
     * `build/host/kfs-fixture.img` is made by the Makefile rule beside this
     * test, with `tools/kfs.lua` on the same core.
     */
    {
        FILE *f = fopen(KFS_FIXTURE, "rb");
        size_t got = 0;

        if (f != NULL) {
            got = fread(block, 1u, sizeof(block), f);
            fclose(f);
        }

        check(got == sizeof(block),
              "the kfs fixture volume was there to read");
    }

    check(kfs_super_decode(block, sizeof(block), &sb) == KFS_OK,
          "a superblock mkfs wrote is recognised");
    check(sb.block_size == KFS_BLOCK && sb.version == KFS_VERSION
          && sb.inode_count == 512u && sb.journal_at == 18u && sb.data_at == 274u,
          "and read as mkfs made a 32 MB volume: 512 inodes, the journal at "
          "18, the data at 274");

    put32(block, 0x12345678u);
    check(kfs_super_decode(block, sizeof(block), &sb) == KFS_E_NOT_KFS,
          "a block with the wrong magic is refused, and says so");
    put32(block, KFS_MAGIC);

    put32(block + 4, 99u);
    check(kfs_super_decode(block, sizeof(block), &sb) == KFS_E_VERSION,
          "a version this does not understand is refused");
    put32(block + 4, KFS_VERSION);

    /* Regions out of order: the check that stops a plausible wrong number
     * being used as an offset. */
    put32(block + 36, 1u);              /* data_at below inodes_at */
    check(kfs_super_decode(block, sizeof(block), &sb) == KFS_E_LAYOUT,
          "a superblock whose regions are out of order is refused");

    put32(block + 36, 9000u);           /* data_at past the volume's end */
    check(kfs_super_decode(block, sizeof(block), &sb) == KFS_E_LAYOUT,
          "a superblock whose data starts past its end is refused");
    put32(block + 36, 274u);

    check(kfs_super_decode(block, sizeof(block), &sb) == KFS_OK,
          "and put back, it is a superblock again");
    check(kfs_super_decode(block, 8u, &sb) != KFS_OK,
          "a short superblock is refused rather than read past");

    /* Free blocks: a zero bit is free, and only as many bits as the volume
     * has blocks are counted - the padding at the end of a bitmap block is
     * not space that exists. */
    memset(bitmap, 0, sizeof(bitmap));
    check(kfs_bitmap_free(bitmap, 64u) == 64u,
          "an empty bitmap counts every bit free");

    memset(bitmap, 0xFFu, sizeof(bitmap));
    check(kfs_bitmap_free(bitmap, 64u) == 0u, "a full bitmap counts none free");

    memset(bitmap, 0, sizeof(bitmap));
    bitmap[0] = 0x0Fu;                  /* four used, four free, in byte 0 */
    check(kfs_bitmap_free(bitmap, 8u) == 4u,
          "a part-used byte counts only its zero bits");

    memset(bitmap, 0, sizeof(bitmap));
    check(kfs_bitmap_free(bitmap, 10u) == 10u,
          "the count stops at the blocks the volume really has");

    memset(bitmap, 0xFFu, sizeof(bitmap));
    bitmap[1] = 0xF0u;                  /* bits 8-11 free, 12-15 used */
    check(kfs_bitmap_free(bitmap, 10u) == 2u,
          "a count that stops part way through a byte counts only up to it");
}

static void test_fsinfo(void)
{
    unsigned char sector[512];
    struct fat_fsinfo info;

    memset(sector, 0, sizeof(sector));
    put32(sector, FAT_FSINFO_LEAD);
    put32(sector + 484, FAT_FSINFO_STRUCT);
    put32(sector + 508, FAT_FSINFO_TRAIL);
    put32(sector + 488, 12345u);
    put32(sector + 492, 2u);

    check(fat_fsinfo_from(sector, sizeof(sector), &info),
          "an FSInfo sector is recognised by all three signatures");
    check(info.free_clusters == 12345u && info.free_known,
          "its free count is read and known");
    check(info.next_free == 2u, "and where to look next");

    /* 0xFFFFFFFF is the specification's "unknown", and a reader must not
     * show four billion free clusters. */
    put32(sector + 488, FAT_FSINFO_UNKNOWN);
    check(fat_fsinfo_from(sector, sizeof(sector), &info) && !info.free_known,
          "a free count of 0xFFFFFFFF is unknown rather than enormous");

    /* One signature alone would match a reserved sector of zeroes. */
    memset(sector, 0, sizeof(sector));
    put32(sector, FAT_FSINFO_LEAD);
    check(!fat_fsinfo_from(sector, sizeof(sector), &info),
          "a lead signature alone is not an FSInfo sector");
}

static void test_names(void)
{
    char name[DRIVES_NAME_BYTES];
    const char *taken[4];

    drives_label_name(name, sizeof(name), "PHOTOS 2024");
    check(strcmp(name, "PHOTOS 2024") == 0, "a label is the name");

    drives_label_name(name, sizeof(name), "");
    check(strcmp(name, "Untitled") == 0, "no label at all is Untitled");

    drives_label_name(name, sizeof(name), NULL);
    check(strcmp(name, "Untitled") == 0, "and so is no label given");

    /* FAT pads a label with spaces, so a label of padding is no label. */
    drives_label_name(name, sizeof(name), "    ");
    check(strcmp(name, "Untitled") == 0,
          "a label of nothing but padding is Untitled");

    drives_label_name(name, sizeof(name), "HOLIDAY    ");
    check(strcmp(name, "HOLIDAY") == 0, "a label's trailing padding is cut");

    /* A `/` would make a second path component out of one volume. */
    drives_label_name(name, sizeof(name), "A/B");
    check(strcmp(name, "A_B") == 0, "a slash in a label cannot make a path");

    drives_label_name(name, sizeof(name), "CAF\xc9");
    check(strcmp(name, "CAF_") == 0,
          "a byte outside printable ASCII is shown as _, its code page "
          "being unrecorded");

    /* The numbering Diego chose: the first keeps the bare name. */
    taken[0] = "PHOTOS";
    strcpy(name, "PHOTOS");
    drives_unique_name(name, sizeof(name), taken, 1);
    check(strcmp(name, "PHOTOS 2") == 0, "a repeated label becomes PHOTOS 2");

    taken[1] = "PHOTOS 2";
    strcpy(name, "PHOTOS");
    drives_unique_name(name, sizeof(name), taken, 2);
    check(strcmp(name, "PHOTOS 3") == 0, "and the next PHOTOS 3");

    /* The same rule settles the unlabelled collision. */
    taken[0] = "Untitled";
    strcpy(name, "Untitled");
    drives_unique_name(name, sizeof(name), taken, 1);
    check(strcmp(name, "Untitled 2") == 0,
          "two blank sticks are Untitled and Untitled 2");

    /* Compared without regard to case, because FAT finds names that way and
     * two paths differing only in case cannot be told apart. */
    taken[0] = "photos";
    strcpy(name, "PHOTOS");
    drives_unique_name(name, sizeof(name), taken, 1);
    check(strcmp(name, "PHOTOS 2") == 0,
          "a name taken in another case is still taken");

    /* A name nobody holds is left exactly as it is. */
    taken[0] = "KOSMOS";
    strcpy(name, "PHOTOS");
    drives_unique_name(name, sizeof(name), taken, 1);
    check(strcmp(name, "PHOTOS") == 0, "an unused name is not numbered");
}

/*
 * **An internal disk's partitions, the M700's as Windows and Kosmos left it**
 * (`drives_part_is_data`): only Windows' own volume is a person's, and the
 * rest - the firmware's, Microsoft's reserved, recovery, Kosmos's `/Home` -
 * are the machine's. The type GUIDs as the specification spells them, put
 * into a GPT's byte order here by reading them back with `part_guid_text`.
 */
static void put_type(struct drives_part *p, const char *text)
{
    static const unsigned order[16] = { 3, 2, 1, 0, 5, 4, 7, 6,
                                        8, 9, 10, 11, 12, 13, 14, 15 };
    unsigned i, at = 0;
    char back[37];

    for (i = 0; i < 16u; i++) {
        unsigned v;

        if (text[at] == '-') {
            at++;
        }

        sscanf(text + at, "%2x", &v);
        p->type_guid[order[i]] = (uint8_t)v;
        at += 2;
    }

    part_guid_text(p->type_guid, back);
    check(strcmp(back, text) == 0, "a type GUID put in the GPT's byte order reads back");
}

static void test_data_partitions(void)
{
    struct drives_part p;

    memset(&p, 0, sizeof(p));
    p.gpt = true;

    put_type(&p, "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7");
    check(drives_part_is_data(&p), "Windows' basic data partition is a person's");
    put_type(&p, "C12A7328-F81F-11D2-BA4B-00A0C93EC93B");
    check(!drives_part_is_data(&p), "the EFI system partition is the machine's");
    put_type(&p, "E3C9E316-0B5C-4DB8-817D-F92DF00215AE");
    check(!drives_part_is_data(&p), "Microsoft's reserved partition is the machine's");
    put_type(&p, "DE94BBA4-06D1-4D40-A16A-BFD50179D6AC");
    check(!drives_part_is_data(&p), "Windows' recovery partition is the machine's");
    put_type(&p, "8A9DC8A8-83CF-4F7F-962B-43157A68F14A");
    check(!drives_part_is_data(&p), "Kosmos's own partition is the machine's");
    put_type(&p, "0FC63DAF-8483-4772-8E79-3D69D8477DE4");
    check(!drives_part_is_data(&p), "a Linux filesystem is not listed");

    memset(&p, 0, sizeof(p));
    p.type = 0x07;
    check(drives_part_is_data(&p), "an MBR partition of type 0x07 - NTFS, exFAT - is a person's");
    p.type = 0x0C;
    check(drives_part_is_data(&p), "an MBR FAT32 partition is a person's");
    p.type = 0x27;
    check(!drives_part_is_data(&p), "an MBR Windows recovery partition (0x27) is not");
    p.type = 0x83;
    check(!drives_part_is_data(&p), "an MBR Linux partition is not");
    check(!drives_part_is_data(NULL), "no partition is nobody's");
}

/*
 * **What each partition of the M700's disk is to Kosmos** (`drives_part_role`;
 * Diego, 6 December 2026: "the drives app still dont recognize my kfs
 * partition"): the firmware's, Windows' reserved one, Windows' own, `/Home`
 * and `/Sandboxes` by the GUIDs the boot words name, in either case - and a
 * kfs partition nothing names, and one the driver guards that nothing
 * names. On a stick only Kosmos's own are anything but a person's.
 */
static void put_guid(struct drives_part *p, const char *text)
{
    struct drives_part t;

    memset(&t, 0, sizeof(t));
    t.gpt = true;
    put_type(&t, text);
    memcpy(p->guid, t.type_guid, 16);
    p->has_guid = true;
}

static void test_part_roles(void)
{
    static const char home[] = "b28f1c44-2262-41e7-86a9-e0222ed2ec4e";
    static const char sandboxes[] = "4f8760c3-d77c-48be-ada3-7b67318b25f3";
    struct drives_part p;

    memset(&p, 0, sizeof(p));
    p.gpt = true;

    put_type(&p, "C12A7328-F81F-11D2-BA4B-00A0C93EC93B");
    put_guid(&p, "11111111-2222-3333-4444-555555555555");
    check(drives_part_role(&p, true, false, false, home, sandboxes, NULL) == ROLE_KIND_FIRMWARE,
          "the EFI system partition on a computer's own disk is the firmware's");
    check(strcmp(drives_role_name(ROLE_KIND_FIRMWARE, &p), "EFI system") == 0,
          "the firmware's partition is called EFI system");
    check(drives_part_role(&p, false, false, false, home, sandboxes, NULL) == ROLE_KIND_NONE,
          "an EFI system partition on a stick is a person's volume like any other");

    put_type(&p, "E3C9E316-0B5C-4DB8-817D-F92DF00215AE");
    check(drives_part_role(&p, true, false, false, home, sandboxes, NULL) == ROLE_KIND_MACHINE,
          "Microsoft's reserved partition is the machine's");
    check(strcmp(drives_role_name(ROLE_KIND_MACHINE, &p), "Microsoft reserved") == 0,
          "and is called Microsoft reserved");
    put_type(&p, "DE94BBA4-06D1-4D40-A16A-BFD50179D6AC");
    check(strcmp(drives_role_name(ROLE_KIND_MACHINE, &p), "Windows recovery") == 0,
          "Windows' recovery partition is called so");
    put_type(&p, "0FC63DAF-8483-4772-8E79-3D69D8477DE4");
    check(drives_role_name(ROLE_KIND_MACHINE, &p) == NULL,
          "a Linux partition of the machine's keeps its own label");

    put_type(&p, "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7");
    check(drives_part_role(&p, true, false, false, home, sandboxes, NULL) == ROLE_KIND_NONE,
          "Windows' basic data partition is a person's");

    /* Windows made the Kosmos partitions too, as basic data. */
    put_guid(&p, "B28F1C44-2262-41E7-86A9-E0222ED2EC4E");
    check(drives_part_role(&p, true, true, true, home, sandboxes, NULL) == ROLE_KIND_HOME,
          "the partition opt/kosmos/home names, written in small letters, is /Home");
    check(drives_part_role(&p, true, false, false, home, sandboxes, NULL) == ROLE_KIND_HOME,
          "and is /Home before its disk server has guarded or formatted it");
    check(strcmp(drives_role_name(ROLE_KIND_HOME, &p), "Kosmos Home") == 0,
          "and is called Kosmos Home");
    put_guid(&p, "4F8760C3-D77C-48BE-ADA3-7B67318B25F3");
    check(drives_part_role(&p, true, true, true, home, sandboxes, NULL) == ROLE_KIND_SANDBOXES,
          "the partition opt/kosmos/sandboxes names is /Sandboxes, whatever the case");
    check(drives_part_role(&p, false, true, true, home, sandboxes, NULL) == ROLE_KIND_SANDBOXES,
          "on a stick as well");
    check(drives_part_role(&p, true, true, true, home, NULL, sandboxes) == ROLE_KIND_MODELS,
          "and the one opt/kosmos/models names is /Models");

    put_guid(&p, "99999999-8888-7777-6666-555555555555");
    check(drives_part_role(&p, true, true, true, home, sandboxes, NULL) == ROLE_KIND_HELD,
          "a guarded partition no word names is a disk server's all the same");
    check(drives_part_role(&p, true, true, false, home, sandboxes, NULL) == ROLE_KIND_KOSMOS,
          "a kfs partition nothing serves is a Kosmos disk");
    check(drives_part_role(&p, false, true, false, NULL, NULL, NULL) == ROLE_KIND_KOSMOS,
          "on a stick as well, with no words at all");
    check(drives_part_role(&p, true, false, false, "usb", "", NULL) == ROLE_KIND_NONE,
          "a word that is not a GUID names nothing");

    memset(&p, 0, sizeof(p));
    p.type = 0xEF;
    check(drives_part_role(&p, true, false, false, home, sandboxes, NULL) == ROLE_KIND_FIRMWARE,
          "an MBR's EFI system partition (0xEF) is the firmware's");
    p.type = 0x27;
    check(drives_part_role(&p, true, false, false, home, sandboxes, NULL) == ROLE_KIND_MACHINE
          && strcmp(drives_role_name(ROLE_KIND_MACHINE, &p), "Windows recovery") == 0,
          "an MBR Windows recovery partition (0x27) is the machine's, by name");
    p.type = 0x07;
    check(drives_part_role(&p, true, false, false, home, sandboxes, NULL) == ROLE_KIND_NONE,
          "an MBR NTFS partition is a person's");
    check(drives_part_role(NULL, true, true, true, home, sandboxes, NULL) == ROLE_KIND_NONE,
          "no partition is nothing");
}

/*
 * **Every format the probe names**, each from a superblock written the way
 * its document says (`drives_decode.h` lists them) - and the M700's own
 * HFS+ drive of 6 December, whose volume header is copied here byte for
 * byte as far as the probe reads it.
 */
static uint8_t sec[DRIVES_PROBE_COUNT][512];

static bool probe_now(struct drives_facts *f)
{
    const uint8_t *at[DRIVES_PROBE_COUNT];
    unsigned i;

    for (i = 0; i < DRIVES_PROBE_COUNT; i++) {
        at[i] = sec[i];
    }

    return drives_probe(at, f);
}

static void put16le(uint8_t *p, unsigned v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void put32le(uint8_t *p, uint32_t v) { put16le(p, v & 0xffff); put16le(p + 2, v >> 16); }
static void put16be(uint8_t *p, unsigned v) { p[0] = (uint8_t)(v >> 8); p[1] = (uint8_t)v; }
static void put32be(uint8_t *p, uint32_t v) { put16be(p, v >> 16); put16be(p + 2, v & 0xffff); }

static void test_probe(void)
{
    static const uint8_t m700[48] = {
        0x48, 0x2b, 0x00, 0x04, 0x80, 0x00, 0x20, 0x00, 0x48, 0x46, 0x53, 0x4a,
        0x00, 0x00, 0x0e, 0x90, 0xe6, 0xbc, 0xea, 0xd3, 0xe6, 0xbd, 0x16, 0x70,
        0x00, 0x00, 0x00, 0x00, 0xe6, 0xbd, 0x15, 0x03, 0x00, 0x00, 0x00, 0x4b,
        0x00, 0x00, 0x00, 0x11, 0x00, 0x00, 0x10, 0x00, 0x07, 0x47, 0x0a, 0x00,
    };
    struct drives_facts f;
    const uint8_t *none[DRIVES_PROBE_COUNT] = { 0 };

    memset(sec, 0, sizeof(sec));
    check(!probe_now(&f) && f.fs == FS_KIND_OTHER, "sectors of zeros are nothing it knows");
    check(!drives_probe(none, &f), "no sectors at all are nothing either");

    /* HFS+, the M700's drive: H+, journalled, 4 KB blocks. */
    memcpy(sec[1], m700, sizeof(m700));
    check(probe_now(&f) && f.fs == FS_KIND_HFSPLUS, "the M700's drive is HFS+");
    check(f.block_size == 4096u, "its blocks are 4 KB");
    check(strcmp(f.detail, "journalled") == 0, "and it is journalled");
    sec[1][1] = 'X';
    check(probe_now(&f) && f.fs == FS_KIND_HFSPLUS
          && strcmp(f.detail, "case-sensitive, journalled") == 0, "HX is case-sensitive HFS+");

    /* HFS, and HFS+ in its wrapper. */
    memset(sec, 0, sizeof(sec));
    memcpy(sec[1], "BD", 2);
    put32be(sec[1] + 20, 1536u);
    sec[1][36] = 8;
    memcpy(sec[1] + 37, "Old Disk", 8);
    check(probe_now(&f) && f.fs == FS_KIND_HFS && strcmp(f.label, "Old Disk") == 0
          && f.block_size == 1536u, "HFS, its name from the MDB");
    memcpy(sec[1] + 0x7C, "H+", 2);
    check(probe_now(&f) && f.fs == FS_KIND_HFSPLUS && strcmp(f.label, "Old Disk") == 0,
          "an HFS wrapper round HFS+ is HFS+, named by the wrapper");

    /* ext2, ext3, ext4. */
    memset(sec, 0, sizeof(sec));
    put16le(sec[1] + 56, 0xEF53u);
    put32le(sec[1] + 24, 2u);
    memcpy(sec[1] + 120, "linuxroot\0\0\0\0\0\0\0", 16);
    sec[1][104] = 0xAB;
    check(probe_now(&f) && f.fs == FS_KIND_EXT2 && f.block_size == 4096u
          && strcmp(f.label, "linuxroot") == 0 && f.has_uuid && f.uuid[0] == 0xAB,
          "ext2: its label, its block and its UUID");
    put32le(sec[1] + 92, 0x4u);
    check(probe_now(&f) && f.fs == FS_KIND_EXT3 && strcmp(f.detail, "journalled") == 0,
          "a journal makes it ext3");
    put32le(sec[1] + 96, 0x2C2u);
    check(probe_now(&f) && f.fs == FS_KIND_EXT4
          && strcmp(f.detail, "journalled, extents, 64-bit") == 0, "extents make it ext4");
    put32le(sec[1] + 96, 0x2u);
    put32le(sec[1] + 100, 0x400u);
    check(probe_now(&f) && f.fs == FS_KIND_EXT4, "and so does metadata_csum alone");

    /* XFS. */
    memset(sec, 0, sizeof(sec));
    memcpy(sec[0], "XFSB", 4);
    put32be(sec[0] + 4, 4096u);
    put16be(sec[0] + 100, 0xB4A5u);
    memcpy(sec[0] + 108, "data", 4);
    check(probe_now(&f) && f.fs == FS_KIND_XFS && f.block_size == 4096u
          && strcmp(f.label, "data") == 0 && strcmp(f.detail, "version 5") == 0, "XFS v5");

    /* LUKS 1 and 2. */
    memset(sec, 0, sizeof(sec));
    memcpy(sec[0], "LUKS\xBA\xBE", 6);
    put16be(sec[0] + 6, 1u);
    check(probe_now(&f) && f.fs == FS_KIND_LUKS && strcmp(f.detail, "LUKS1, encrypted") == 0,
          "LUKS1");
    put16be(sec[0] + 6, 2u);
    memcpy(sec[0] + 24, "vault", 5);
    check(probe_now(&f) && strcmp(f.detail, "LUKS2, encrypted") == 0
          && strcmp(f.label, "vault") == 0, "LUKS2 and its label");

    /* ReFS and APFS. */
    memset(sec, 0, sizeof(sec));
    memcpy(sec[0] + 3, "ReFS\0\0\0\0", 8);
    check(probe_now(&f) && f.fs == FS_KIND_REFS, "ReFS");
    memset(sec, 0, sizeof(sec));
    memcpy(sec[0] + 32, "NXSB", 4);
    put32le(sec[0] + 36, 4096u);
    check(probe_now(&f) && f.fs == FS_KIND_APFS && f.block_size == 4096u, "APFS");
    memset(sec[0], 0, 512);
    memcpy(sec[0], "NXSB", 4);
    check(!probe_now(&f), "NXSB at byte 0 is not where APFS keeps it");

    /* swap. */
    memset(sec, 0, sizeof(sec));
    memcpy(sec[2] + 502, "SWAPSPACE2", 10);
    put32le(sec[1], 1u);
    memcpy(sec[1] + 28, "swap0", 5);
    check(probe_now(&f) && f.fs == FS_KIND_SWAP && strcmp(f.label, "swap0") == 0
          && strcmp(f.detail, "version 1") == 0, "Linux swap");

    /* F2FS. */
    memset(sec, 0, sizeof(sec));
    put32le(sec[1], 0xF2F52010u);
    put16le(sec[1] + 4, 1u);
    put16le(sec[1] + 6, 16u);
    put32le(sec[1] + 16, 12u);
    check(probe_now(&f) && f.fs == FS_KIND_F2FS && f.block_size == 4096u
          && strcmp(f.detail, "version 1.16") == 0, "F2FS");

    /* JFS, ISO 9660, UDF. */
    memset(sec, 0, sizeof(sec));
    memcpy(sec[3], "JFS1", 4);
    check(probe_now(&f) && f.fs == FS_KIND_JFS, "JFS");
    memset(sec, 0, sizeof(sec));
    sec[3][0] = 1;
    memcpy(sec[3] + 1, "CD001", 5);
    memcpy(sec[3] + 40, "UBUNTU_24_04                    ", 32);
    put16le(sec[3] + 128, 2048u);
    check(probe_now(&f) && f.fs == FS_KIND_ISO9660 && strcmp(f.label, "UBUNTU_24_04") == 0
          && f.block_size == 2048u, "ISO 9660, its volume id without the padding");
    memcpy(sec[5] + 1, "NSR03", 5);
    check(probe_now(&f) && f.fs == FS_KIND_UDF && strcmp(f.detail, "UDF 2.00 or later") == 0,
          "a disc that is UDF and ISO 9660 is UDF");

    /* Btrfs. */
    memset(sec, 0, sizeof(sec));
    memcpy(sec[7] + 64, "_BHRfS_M", 8);
    put32le(sec[7] + 0x90, 4096u);
    memcpy(sec[7] + 0x12B, "pool", 4);
    check(probe_now(&f) && f.fs == FS_KIND_BTRFS && strcmp(f.label, "pool") == 0
          && f.block_size == 4096u, "Btrfs");

    {
        char out[12];
        drives_label_copy(out, sizeof(out), (const uint8_t *)"a/b\x01" "cd   ", 9);
        check(strcmp(out, "a_b_cd") == 0, "a label loses its padding and its unsafe bytes");
        drives_label_copy(out, 4, (const uint8_t *)"abcdef", 6);
        check(strcmp(out, "abc") == 0, "and is cut to the field");
    }
}

int main(void)
{
    test_mbr();
    test_gpt();
    test_kfs();
    test_fsinfo();
    test_names();
    test_data_partitions();
    test_part_roles();
    test_probe();

    if (failures > 0) {
        printf("FAIL: %d of %d checks on where a drive's volumes are\n",
               failures, checks + failures);
        return 1;
    }

    printf("PASS: %d checks on where a drive's volumes are and what they are "
           "called, on this machine (MBR and GPT tables, a protective MBR, "
           "kfs's superblock and its free blocks, FAT32's FSInfo hint, every format the probe names - HFS+, HFS, APFS, ext2-4, XFS, Btrfs, F2FS, LUKS, swap, JFS, ISO 9660, UDF, ReFS - and "
           "Untitled with the numbering a repeated label gets).\n", checks);
    return 0;
}

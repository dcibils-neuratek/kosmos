/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * exFAT's boot sector, table and directory entries, asked the awkward
 * questions on the host (USB step 6f, `docs/drives.html`).
 *
 * Every volume and entry here is built a byte at a time from Microsoft's
 * exFAT file system specification: a main boot sector with each field it is
 * held to made wrong in turn; table entries at the ends of their range; and
 * entry sets whole, with a name over two File Name entries, with their
 * checksum wrong, cut short by an unused entry or by another File entry, with
 * the Stream Extension out of place, and with NoFatChain and ValidDataLength
 * said.
 *
 * What this cannot check is its own reading of the format - a wrong offset
 * built here and read there agrees with itself. `tools/test_fat.py` holds the
 * same code to volumes this Mac's own exFAT made, which is somebody else's.
 */

#include <stdio.h>
#include <string.h>

#include "../user/servers/exfat_decode.h"

static int checks;
static int fails;

static void check(int ok, const char *what)
{
    if (ok) {
        checks++;
    } else {
        fails++;
        printf("  %s\n", what);
    }
}

static void put16(uint8_t *at, uint32_t value)
{
    at[0] = (uint8_t)value;
    at[1] = (uint8_t)(value >> 8);
}

static void put32(uint8_t *at, uint32_t value)
{
    put16(at, value);
    put16(at + 2, value >> 16);
}

static void put64(uint8_t *at, uint64_t value)
{
    put32(at, (uint32_t)value);
    put32(at + 4, (uint32_t)(value >> 32));
}

/*
 * A main boot sector as Table 3 lays it out: 512-byte sectors, 4 KB
 * clusters, a FAT at sector 2048 and the cluster heap after it - a 64 MB
 * volume, as `hdiutil` makes one.
 */
static void boot(uint8_t *s)
{
    memset(s, 0, 512);
    s[0] = 0xEB;
    s[1] = 0x76;
    s[2] = 0x90;
    memcpy(s + 3, "EXFAT   ", 8);
    put64(s + 72, 131072);              /* VolumeLength */
    put32(s + 80, 2048);                /* FatOffset */
    put32(s + 84, 128);                 /* FatLength: 65536 bytes, room for 16384 entries */
    put32(s + 88, 4096);                /* ClusterHeapOffset */
    put32(s + 92, 15000);               /* ClusterCount: 120000 of the heap's 127000 sectors */
    put32(s + 96, 5);                   /* FirstClusterOfRootDirectory */
    put32(s + 100, 0x6B0B7918);         /* VolumeSerialNumber */
    s[104] = 0;                         /* FileSystemRevision 1.00 */
    s[105] = 1;
    s[108] = 9;                         /* BytesPerSectorShift */
    s[109] = 3;                         /* SectorsPerClusterShift */
    s[110] = 1;                         /* NumberOfFats */
    s[510] = 0x55;
    s[511] = 0xAA;
}

static int refuses(uint8_t *s, const char *what)
{
    struct fat_volume v;
    const char *why = NULL;
    int refused = !exfat_volume_from(s, 512, &v, &why) && why != NULL;

    if (!refused) {
        printf("  not refused: %s\n", what);
    }

    boot(s);
    return refused;
}

static void volumes(void)
{
    uint8_t s[512];
    struct fat_volume v;
    const char *why = NULL;

    boot(s);
    check(exfat_volume_from(s, 512, &v, &why), "a main boot sector built from Table 3 is read");
    check(v.kind == FAT_EX && v.bytes_per_sector == 512 && v.sectors_per_cluster == 8
          && v.cluster_bytes == 4096, "its sector and cluster sizes are the shifts'");
    check(v.reserved_sectors == 2048 && v.fat_sectors == 128 && v.fats == 1,
          "the FAT in use begins at FatOffset");
    check(v.first_data_sector == 4096 && v.clusters == 15000 && v.root_cluster == 5,
          "the heap, the cluster count and the root are where it says");
    check(v.total_sectors == 131072 && v.has_serial && v.serial == 0x6B0B7918,
          "VolumeLength and VolumeSerialNumber");
    check(v.label[0] == '\0', "the label is not in the boot sector");
    check(fat_cluster_sector(&v, 2) == 4096 && fat_cluster_sector(&v, 5) == 4096 + 24,
          "cluster 2 is the heap's first, as FAT's is");
    check(strcmp(fat_kind_name(v.kind), "exFAT") == 0, "its kind is called exFAT");

    /* A FAT boot sector is not exFAT's, and exFAT's is not FAT's. */
    check(!fat_volume_from(s, 512, &v, &why), "fat_volume_from refuses exFAT's boot sector");
    boot(s);

    s[3] = 'M';
    check(refuses(s, "another FileSystemName"), "a FileSystemName other than EXFAT is refused");
    s[40] = 1;
    check(refuses(s, "MustBeZero"), "a byte in MustBeZero is refused (where FAT's BPB would be)");
    s[511] = 0;
    check(refuses(s, "no signature"), "no BootSignature is refused");
    s[105] = 2;
    check(refuses(s, "revision 2"), "a major revision other than 1 is refused");
    s[108] = 13;
    check(refuses(s, "BytesPerSectorShift 13"), "BytesPerSectorShift 13 is refused");
    s[109] = 17;
    check(refuses(s, "a 32 MB cluster and more"), "SectorsPerClusterShift past 25 - BytesPerSectorShift is refused");
    s[110] = 3;
    check(refuses(s, "three FATs"), "NumberOfFats 3 is refused");
    put64(s + 72, 1000);
    check(refuses(s, "a volume under a megabyte"), "a volume under a megabyte is refused");
    put32(s + 80, 23);
    check(refuses(s, "FatOffset 23"), "a FAT inside the boot regions is refused");
    put32(s + 88, 2100);
    check(refuses(s, "a heap inside the FAT"), "a cluster heap inside the FAT is refused");
    put32(s + 92, 20000);
    check(refuses(s, "more clusters than the heap"), "more clusters than the volume holds are refused");
    put32(s + 84, 60);
    check(refuses(s, "a short FAT"), "a FAT with no room for every cluster is refused");
    put32(s + 96, 15002);
    check(refuses(s, "a root past the heap"), "a root directory that is not a cluster is refused");
    put16(s + 106, 1);
    check(refuses(s, "ActiveFat 1 of one FAT"), "ActiveFat naming a second FAT there is not is refused");

    /* TexFAT's two FATs, the second in use: its table is the one read. */
    s[110] = 2;
    put32(s + 88, 4096);
    put16(s + 106, 1);
    check(exfat_volume_from(s, 512, &v, &why) && v.reserved_sectors == 2048 + 128,
          "with ActiveFat 1 the second FAT is the one read");
}

static void tables(void)
{
    uint8_t s[512], e[4];
    struct fat_volume v;
    uint32_t sector = 0, offset = 0, next = 0;
    const char *why = NULL;

    boot(s);
    exfat_volume_from(s, 512, &v, &why);

    check(fat_entry_place(&v, 2, &sector, &offset) && sector == 2048 && offset == 8,
          "cluster 2's entry is the FAT's third, four bytes each");
    check(fat_entry_place(&v, 200, &sector, &offset) && sector == 2049 && offset == 800 - 512,
          "cluster 200's entry is in the FAT's second sector");
    check(!fat_entry_place(&v, 15002, &sector, &offset), "a cluster past ClusterCount + 1 has no entry");

    put32(e, 0xFFFFFFFF);
    check(fat_link_at(&v, e, &next) == FAT_LINK_END, "FFFFFFFF ends a chain");
    put32(e, 0xFFFFFFF7);
    check(fat_link_at(&v, e, &next) == FAT_LINK_BAD, "FFFFFFF7 is a bad cluster");
    put32(e, 0xFFFFFFF8);
    check(fat_link_at(&v, e, &next) == FAT_LINK_BROKEN, "FFFFFFF8, a media descriptor, is no link");
    put32(e, 0x10000007);
    check(fat_link_at(&v, e, &next) == FAT_LINK_BROKEN,
          "exFAT reads all 32 bits: a high nibble FAT32 would ignore is a cluster past the volume");
    put32(e, 15001);
    check(fat_link_at(&v, e, &next) == FAT_LINK_NEXT && next == 15001, "the last cluster is a link");
    put32(e, 0);
    check(fat_link_at(&v, e, &next) == FAT_LINK_FREE, "0 is free");

    {
        uint8_t bits[3] = { 0xFF, 0x01, 0xF0 };

        check(exfat_bitmap_used(bits, 9) == 9, "nine bits of the bitmap, nine in use");
        check(exfat_bitmap_used(bits, 20) == 9, "the next byte's low half is free");
        check(exfat_bitmap_used(bits, 24) == 13, "and its high half is not");
    }
}

/*
 * An entry set: a File entry, its Stream Extension and as many File Name
 * entries as the name needs, the checksum written in. `out` holds 19 entries.
 */
static unsigned set_of(uint8_t *out, const uint16_t *name, unsigned length,
                       uint16_t attributes, uint8_t flags, uint32_t first,
                       uint64_t data, uint64_t valid)
{
    unsigned names = (length + 14u) / 15u, n = 2u + names;
    uint16_t sum = 0;

    memset(out, 0, 32u * n);
    out[0] = 0x85;
    out[1] = (uint8_t)(n - 1u);
    put16(out + 4, attributes);
    put32(out + 12, (uint32_t)(0x5B7C << 16) | 0x6000);   /* 28 November 2025, 12:00 */

    out[32] = 0xC0;
    out[33] = flags;
    out[35] = (uint8_t)length;
    put64(out + 40, valid);
    put32(out + 52, first);
    put64(out + 56, data);

    for (unsigned i = 0; i < names; i++) {
        uint8_t *e = out + 64u + 32u * i;

        e[0] = 0xC1;

        for (unsigned k = 0; k < 15u && i * 15u + k < length; k++) {
            put16(e + 2u + 2u * k, name[i * 15u + k]);
        }
    }

    for (unsigned i = 0; i < n; i++) {
        sum = exfat_entry_checksum(sum, out + 32u * i, i == 0);
    }

    put16(out + 2, sum);
    return n;
}

static void ascii(uint16_t *to, const char *from)
{
    while (*from) {
        *to++ = (uint8_t)*from++;
    }
}

/* Every entry of a set stepped through; the last step's answer. */
static enum fat_step walk(const struct fat_volume *v, const uint8_t *entries, unsigned n,
                          struct fat_dirent *d)
{
    struct exfat_set set;
    enum fat_step step = FAT_STEP_SKIP;

    exfat_set_clear(&set);

    for (unsigned i = 0; i < n; i++) {
        step = exfat_dirent_step(v, entries + 32u * i, &set, d);

        if (i + 1u < n && step != FAT_STEP_PIECE) {
            return FAT_STEP_END;        /* a set that ended early: never an answer here */
        }
    }

    return step;
}

static void entries(void)
{
    uint8_t s[512], e[32 * 20];
    struct fat_volume v;
    struct fat_dirent d;
    struct exfat_set set;
    uint16_t name[255];
    const char *why = NULL;
    unsigned n;

    boot(s);
    exfat_volume_from(s, 512, &v, &why);

    ascii(name, "hello.txt");
    n = set_of(e, name, 9, 0x20, 0x01, 9, 6, 6);
    check(walk(&v, e, n, &d) == FAT_STEP_ENTRY && strcmp(d.name, "hello.txt") == 0
          && d.first_cluster == 9 && d.size == 6 && d.valid_size == 6
          && !d.directory && !d.contiguous, "a file's set: its name, cluster and size");
    check(d.write_date == 0x5B7C && d.write_time == 0x6000,
          "LastModifiedTimestamp as DOS's date and time");

    ascii(name, "Photos 2024 from Italy and Rome");
    n = set_of(e, name, 31, 0x10, 0x03, 12, 8192, 8192);
    check(n == 5 && walk(&v, e, n, &d) == FAT_STEP_ENTRY
          && strcmp(d.name, "Photos 2024 from Italy and Rome") == 0,
          "a name of 31 over three File Name entries");
    check(d.directory && d.contiguous && d.size == 8192,
          "a directory whose clusters NoFatChain says follow each other");

    /* A name in UTF-16: café, and an emoji as a surrogate pair. */
    {
        uint16_t u[] = { 'c', 'a', 'f', 0xE9, ' ', 0xD83D, 0xDCF7 };

        n = set_of(e, u, 7, 0x20, 0x01, 20, 1, 1);
        check(walk(&v, e, n, &d) == FAT_STEP_ENTRY
              && strcmp(d.name, "caf\xc3\xa9 \xf0\x9f\x93\xb7") == 0,
              "a name in UTF-16, a surrogate pair among it, as UTF-8");
    }

    /* Four gigabytes and more, written only as far as ValidDataLength. */
    ascii(name, "film.mkv");
    n = set_of(e, name, 8, 0x20, 0x03, 30, 5000000000ull, 4096);
    check(walk(&v, e, n, &d) == FAT_STEP_ENTRY && d.size == 5000000000ull
          && d.valid_size == 4096 && d.contiguous,
          "a file past four gigabytes, with ValidDataLength under its size");

    /* AllocationPossible clear: an empty file with nowhere to be. */
    ascii(name, "empty");
    n = set_of(e, name, 5, 0x20, 0x00, 77, 0, 0);
    check(walk(&v, e, n, &d) == FAT_STEP_ENTRY && d.first_cluster == 0 && d.size == 0,
          "with AllocationPossible clear, FirstCluster and DataLength are not read");

    /* What is not an entry. */
    ascii(name, "hello.txt");
    n = set_of(e, name, 9, 0x20, 0x01, 9, 6, 6);
    e[70] ^= 1;
    check(walk(&v, e, n, &d) == FAT_STEP_SKIP, "a set whose checksum does not hold is not an entry");

    n = set_of(e, name, 9, 0x20, 0x01, 9, 6, 6);
    exfat_set_clear(&set);
    exfat_dirent_step(&v, e, &set, &d);
    exfat_dirent_step(&v, e + 32, &set, &d);
    {
        uint8_t unused[32] = { 0x41 };      /* a File Name entry with InUse clear */

        check(exfat_dirent_step(&v, unused, &set, &d) == FAT_STEP_SKIP && !set.active,
              "an unused entry inside a set ends it");
    }
    check(exfat_dirent_step(&v, e + 64, &set, &d) == FAT_STEP_SKIP,
          "and the rest of that set is not an entry");

    exfat_set_clear(&set);
    exfat_dirent_step(&v, e, &set, &d);
    check(exfat_dirent_step(&v, e, &set, &d) == FAT_STEP_PIECE && set.left == 2,
          "a File entry inside a set begins a set of its own");

    n = set_of(e, name, 9, 0x20, 0x01, 9, 6, 6);
    {
        uint8_t swapped[32 * 3];

        memcpy(swapped, e, 32);
        memcpy(swapped + 32, e + 64, 32);
        memcpy(swapped + 64, e + 32, 32);
        check(walk(&v, swapped, 3, &d) != FAT_STEP_ENTRY,
              "a File Name entry before the Stream Extension is not a set");
    }

    n = set_of(e, name, 9, 0x20, 0x01, 9, 100, 200);
    check(walk(&v, e, n, &d) != FAT_STEP_ENTRY, "ValidDataLength past DataLength is not a set");

    n = set_of(e, name, 9, 0x20, 0x01, 9, 6, 6);
    e[1] = 1;
    check(exfat_dirent_step(&v, e, &set, &d) == FAT_STEP_SKIP,
          "SecondaryCount 1 is under the two a File entry needs");

    {
        uint8_t end[32] = { 0 }, label[32] = { 0x83, 6 }, bitmap[32] = { 0x81, 0 };

        check(exfat_dirent_step(&v, end, &set, &d) == FAT_STEP_END, "0x00 ends the directory");

        ascii((uint16_t *)name, "KOSMOS");
        for (unsigned i = 0; i < 6; i++) {
            put16(label + 2 + 2 * i, name[i]);
        }
        check(exfat_dirent_step(&v, label, &set, &d) == FAT_STEP_LABEL
              && strcmp(d.name, "KOSMOS") == 0, "the Volume Label entry gives the label");
        label[1] = 12;
        check(exfat_dirent_step(&v, label, &set, &d) == FAT_STEP_SKIP,
              "a label of twelve characters is not one");

        put32(bitmap + 20, 2);
        put64(bitmap + 24, 2000);
        check(exfat_dirent_step(&v, bitmap, &set, &d) == FAT_STEP_BITMAP
              && d.first_cluster == 2 && d.size == 2000 && d.attributes == 0,
              "the Allocation Bitmap entry gives its place and length");
    }
}

int main(void)
{
    volumes();
    tables();
    entries();

    if (fails) {
        printf("FAIL: %d of %d checks on exFAT's boot sector, table and directory entries.\n",
               fails, fails + checks);
        return 1;
    }

    printf("PASS: %d checks on exFAT's boot sector, table and directory entries "
           "(each field a main boot sector is held to, TexFAT's second FAT, all 32 "
           "bits of a link, the bitmap, and entry sets whole, over three names, in "
           "UTF-16 surrogates, past four gigabytes, cut short or out of order).\n", checks);
    return 0;
}

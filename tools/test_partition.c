/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Partition Kit on this Mac (`docs/installer.md` I1): a disk's table
 * read and checked, new tables planned and written, and every awkward case
 * asked a byte at a time.
 *
 * With no arguments it runs its own checks:
 *
 * - CRC-32 against its check value, and two headers Python's `zlib` and
 *   `struct` wrote as `tools/mkusb_image.py` writes them - so the CRC they
 *   carry is not this kit's;
 * - LBA 0 in each of its kinds: nothing, empty, a classic MBR, protective,
 *   and Boot Camp's hybrid;
 * - a header, an MBR and an entry array cut to every length against a
 *   guard page, so a read past the bytes given is a crash rather than a
 *   coincidence;
 * - every byte of both headers and both arrays of a table flipped, one at a
 *   time: the copy it lands in is refused and the other one read;
 * - hostile headers, each with its CRC made good so that the check under
 *   test is the one that refuses it;
 * - plans for a whole disk at 512 and 4096 bytes a block, and beside a
 *   Windows-like layout, written, read back, and every kept entry compared
 *   byte for byte; and the plans `partd` must refuse.
 *
 * With arguments it is the tool `tools/test_partition.py` drives, which
 * holds it to tables macOS's own `diskutil` and `gpt` made and has macOS
 * read the tables it writes:
 *
 *   test_partition read IMAGE [BLOCK]       what the kit finds, a line each
 *   test_partition whole IMAGE [BLOCK]      Kosmos's layout over the whole disk
 *   test_partition beside IMAGE [BLOCK]     Kosmos's layout in the largest free space
 *
 * **Control**: PARTTEST_BROKEN=1 flips one bit of every header block the
 * test's disk hands the kit (byte 40, FirstUsableLBA) without making its
 * CRC good again. Every check that expects a sound table must then fail,
 * and the run with it - which it would not if the kit took a header
 * without holding it to its CRC.
 */

#define _DARWIN_C_SOURCE
#define _DEFAULT_SOURCE

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "../user/kits/partition/partition.h"

static int checks;
static int failures;
static bool broken;

static void check(bool ok, const char *what)
{
    checks++;

    if (!ok) {
        failures++;
        printf("  FAIL: %s\n", what);
    }
}

static void put32(uint8_t *p, uint32_t v)
{
    for (unsigned i = 0; i < 4u; i++) {
        p[i] = (uint8_t)(v >> (8u * i));
    }
}

static void put64(uint8_t *p, uint64_t v)
{
    put32(p, (uint32_t)v);
    put32(p + 4, (uint32_t)(v >> 32));
}

static uint32_t get32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16
           | (uint32_t)p[3] << 24;
}

/* ------------------------------------------------------------------ */
/* A disk in memory                                                    */
/* ------------------------------------------------------------------ */

struct memdisk {
    uint8_t  *bytes;
    uint32_t  block;
    uint64_t  blocks;
};

static bool header_block(const struct memdisk *m, uint64_t lba)
{
    return lba == 1u || lba == m->blocks - 1u;
}

static bool mem_read(void *ctx, uint64_t lba, uint32_t count, uint8_t *into)
{
    struct memdisk *m = ctx;

    if (count == 0u || lba >= m->blocks || count > m->blocks - lba) {
        return false;
    }

    memcpy(into, m->bytes + lba * m->block, (size_t)count * m->block);

    /* The control: a header handed over with a bit changed and its CRC
     * left as it was. */
    if (broken) {
        for (uint32_t i = 0; i < count; i++) {
            if (header_block(m, lba + i)
                && memcmp(into + (size_t)i * m->block, "EFI PART", 8u) == 0) {
                into[(size_t)i * m->block + 40u] ^= 0x01u;
            }
        }
    }

    return true;
}

static struct part_disk disk_of(struct memdisk *m)
{
    struct part_disk d = { m->block, m->blocks, mem_read, m };

    return d;
}

static uint8_t scratch[2u * 1024u * 1024u];

static int read_table(struct memdisk *m, struct part_table *t)
{
    struct part_disk d = disk_of(m);

    return part_read(&d, scratch, sizeof scratch, t);
}

/* A table's bytes onto a disk in memory: what `partd` will do with blocks. */
static int write_table(struct memdisk *m, const struct part_table *t)
{
    static uint8_t array[65536];
    uint8_t primary[4096], backup[4096];
    uint64_t ab = part_array_blocks(t);
    int err = part_build(t, array, sizeof array, primary, backup);

    if (err != PART_OK) {
        return err;
    }

    memcpy(m->bytes + t->array_lba[1] * m->block, array, (size_t)(ab * m->block));
    memcpy(m->bytes + (m->blocks - 1u) * m->block, backup, m->block);
    memcpy(m->bytes + t->array_lba[0] * m->block, array, (size_t)(ab * m->block));
    memcpy(m->bytes + m->block, primary, m->block);

    if (t->new_mbr) {
        part_protective_mbr(t, m->bytes);
    }

    return PART_OK;
}

static struct memdisk memdisk_new(uint32_t block, uint64_t blocks)
{
    struct memdisk m = { calloc((size_t)blocks, block), block, blocks };

    if (m.bytes == NULL) {
        printf("out of memory\n");
        exit(2);
    }

    return m;
}

/* Bytes that end where a page nobody may read begins. */
struct guarded {
    uint8_t *map;
    size_t   page;
};

static struct guarded guard_new(void)
{
    struct guarded g;

    g.page = (size_t)getpagesize();
    g.map = mmap(NULL, 2u * g.page, PROT_READ | PROT_WRITE,
                 MAP_PRIVATE | MAP_ANON, -1, 0);

    if (g.map == MAP_FAILED || mprotect(g.map + g.page, g.page, PROT_NONE) != 0) {
        printf("no guard page\n");
        exit(2);
    }

    return g;
}

static uint8_t *guard_put(struct guarded *g, const uint8_t *bytes, size_t n)
{
    uint8_t *at = g->map + g->page - n;

    memcpy(at, bytes, n);
    return at;
}

static void random_guid(uint8_t guid[16])
{
    arc4random_buf(guid, 16);
    part_guid_v4(guid);
}

/* ------------------------------------------------------------------ */
/* CRC and the headers zlib wrote                                      */
/* ------------------------------------------------------------------ */

/* A primary header at block 1 of a 32768-block disk, its backup at 32767:
 * first usable 34, last usable 32734, a disk GUID of 00h to 0Fh, and 128
 * empty entries of 128 bytes - written by Python's `zlib` and `struct`. */
static const uint8_t gpt_primary[92] = {
    0x45, 0x46, 0x49, 0x20, 0x50, 0x41, 0x52, 0x54, 0x00, 0x00, 0x01, 0x00,
    0x5c, 0x00, 0x00, 0x00, 0xe7, 0xdc, 0x4b, 0xb8, 0x00, 0x00, 0x00, 0x00,
    0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0x7f, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0xde, 0x7f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02, 0x03,
    0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f,
    0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00,
    0x80, 0x00, 0x00, 0x00, 0x86, 0xd2, 0x54, 0xab,
};

static const uint8_t gpt_backup[92] = {
    0x45, 0x46, 0x49, 0x20, 0x50, 0x41, 0x52, 0x54, 0x00, 0x00, 0x01, 0x00,
    0x5c, 0x00, 0x00, 0x00, 0x59, 0x8d, 0xbd, 0x41, 0x00, 0x00, 0x00, 0x00,
    0xff, 0x7f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0xde, 0x7f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02, 0x03,
    0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f,
    0xdf, 0x7f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00,
    0x80, 0x00, 0x00, 0x00, 0x86, 0xd2, 0x54, 0xab,
};

/* A header's size set, and its CRC made good again with the field zero -
 * so a check on something else is not also a check on the CRC. */
static void reseal(uint8_t *block, uint32_t length)
{
    put32(block + 12, length);
    put32(block + 16, 0);
    put32(block + 16, part_crc32(0, block, length));
}

static void test_crc_and_zlib(void)
{
    uint8_t block[512];
    struct part_header h;

    check(part_crc32(0, (const uint8_t *)"123456789", 9) == 0xCBF43926u,
          "CRC-32 of \"123456789\" is CBF43926h, its check value");
    check(part_crc32(part_crc32(0, (const uint8_t *)"1234", 4),
                     (const uint8_t *)"56789", 5) == 0xCBF43926u,
          "CRC-32 carried across two calls is the CRC of both");

    memset(block, 0, sizeof block);
    memcpy(block, gpt_primary, sizeof gpt_primary);
    check(part_header_check(block, 512, 1, 32768, &h) == PART_OK && !h.odd,
          "the primary header zlib wrote is a header at block 1");
    check(h.first_usable == 34u && h.last_usable == 32734u && h.array_lba == 2u
          && h.slots == 128u && h.entry_size == 128u && h.alternate_lba == 32767u
          && h.disk_guid[15] == 0x0Fu && h.array_crc == 0xAB54D286u,
          "Table 5.5's fields are read from their offsets");
    check(part_header_check(block, 512, 32767, 32768, NULL) == PART_ERR_MY_LBA,
          "the primary header is not taken for the one at block 32767: MyLBA");
    check(part_header_check(block, 512, 1, 32000, NULL) == PART_ERR_USABLE,
          "a header naming blocks past the disk's end is refused");
    check(part_header_check(block, 512, 1, 0, NULL) == PART_OK,
          "a disk of unknown size skips only the check that needs it");

    memset(block, 0, sizeof block);
    memcpy(block, gpt_backup, sizeof gpt_backup);
    check(part_header_check(block, 512, 32767, 32768, NULL) == PART_OK
          && part_header_check(block, 512, 1, 32768, NULL) != PART_OK,
          "the backup header is a header at block 32767, and only there");

    block[40] ^= 1;
    check(part_header_check(block, 512, 32767, 32768, NULL) == PART_ERR_HEADER_CRC,
          "a header with its first usable block changed fails its CRC");

    memset(block, 0, sizeof block);
    memcpy(block, gpt_primary, sizeof gpt_primary);
    reseal(block, 512);
    check(part_header_check(block, 512, 1, 32768, &h) == PART_OK && h.odd,
          "a header whose size is the whole block is a header, and odd");

    reseal(block, 91);
    check(part_header_check(block, 512, 1, 32768, NULL) == PART_ERR_HEADER_SIZE,
          "a header of 91 bytes is refused, with a CRC over those 91");

    put32(block + 12, 513);
    check(part_header_check(block, 512, 1, 32768, NULL) == PART_ERR_HEADER_SIZE,
          "a header larger than its block is refused");

    reseal(block, 92);
    block[0] = 'e';
    reseal(block, 92);
    check(part_header_check(block, 512, 1, 32768, NULL) == PART_ERR_NO_TABLE,
          "\"eFI PART\" is not the signature");

    memset(block, 0, sizeof block);
    check(part_header_check(block, 512, 0, 0, NULL) == PART_ERR_NO_TABLE
          && part_header_check(block, 91, 1, 0, NULL) == PART_ERR_NO_TABLE,
          "an empty block, or 91 bytes of one, is no header");
}

/* ------------------------------------------------------------------ */
/* LBA 0                                                               */
/* ------------------------------------------------------------------ */

static void record(uint8_t *s, unsigned i, uint8_t type, uint32_t first, uint32_t n)
{
    uint8_t *e = s + PART_MBR_TABLE_AT + i * PART_MBR_RECORD_BYTES;

    e[4] = type;
    put32(e + 8, first);
    put32(e + 12, n);
}

static void test_mbr(void)
{
    uint8_t s[512];
    struct part_mbr m;
    struct guarded g = guard_new();
    bool safe = true;

    memset(s, 0, sizeof s);
    check(part_mbr_read(s, 512, &m) == PART_MBR_NONE, "no 0xAA55 is no MBR");

    s[510] = 0x55;
    s[511] = 0xAA;
    check(part_mbr_read(s, 512, &m) == PART_MBR_EMPTY, "a signed, empty MBR is empty");

    record(s, 0, 0xEE, 1, 0xFFFFFFFFu);
    check(part_mbr_read(s, 512, &m) == PART_MBR_PROTECTIVE && m.live == 1
          && m.record[0].first == 1u && m.record[0].blocks == 0xFFFFFFFFu,
          "one 0xEE record is a protective MBR, its fields at 4, 8 and 12");

    record(s, 2, 0xEE, 0, 0);
    check(part_mbr_read(s, 512, NULL) == PART_MBR_PROTECTIVE,
          "a record of no blocks is empty, whatever its type says");

    record(s, 1, 0xAF, 409640, 1000000);
    check(part_mbr_read(s, 512, NULL) == PART_MBR_HYBRID,
          "0xEE beside an HFS+ record is Boot Camp's hybrid");

    record(s, 0, 0x07, 2048, 1000000);
    check(part_mbr_read(s, 512, NULL) == PART_MBR_LEGACY,
          "records with no 0xEE among them are a classic MBR");

    /* Cut to every length: never past what was given, and nothing under a
     * whole sector is an MBR. */
    for (size_t n = 0; n <= 512u; n++) {
        int kind = part_mbr_read(guard_put(&g, s, n), n, &m);

        safe = safe && (n == 512u ? kind == PART_MBR_LEGACY : kind == PART_MBR_NONE);
    }

    check(safe, "LBA 0 cut to every length is read only as far as it goes");
}

/* ------------------------------------------------------------------ */
/* Plans and the tables they write                                     */
/* ------------------------------------------------------------------ */

static bool same_slot(const uint8_t *a, const uint8_t *b, uint32_t entry_size,
                      uint32_t index)
{
    return memcmp(a + (size_t)index * entry_size, b + (size_t)index * entry_size,
                  entry_size) == 0;
}

static void test_whole(uint32_t block)
{
    uint64_t mib = (1u << 20) / block;
    uint64_t blocks = 2048u * mib;          /* 2 GiB */
    struct memdisk m = memdisk_new(block, blocks);
    struct part_new news[2];
    struct part_table plan, back;
    uint8_t disk[16], boot[16], home[16];
    char what[160];
    int err;

    random_guid(disk);
    random_guid(boot);
    random_guid(home);
    part_kosmos_layout(news, boot, home, 0);

    err = part_plan_whole(block, blocks, disk, news, 2, &plan);
    snprintf(what, sizeof what, "a whole %u-byte-block disk is planned (%s)",
             block, part_error_text(err));
    check(err == PART_OK, what);

    check(plan.first_usable == 2u + 16384u / block
          && plan.last_usable == blocks - 2u - 16384u / block
          && plan.array_lba[1] == blocks - 1u - 16384u / block,
          "a new table has 16,384 bytes of entries at both ends (5.3.1)");
    check(plan.count == 2 && plan.entry[0].first == mib
          && plan.entry[0].last == mib + (512u * mib) - 1u
          && plan.entry[1].first == 513u * mib
          && plan.entry[1].last == plan.last_usable,
          "KOSMOS BOOT is 512 MB from the first megabyte, KOSMOS HOME the rest");
    check(memcmp(plan.entry[0].type, PART_TYPE_ESP, 16) == 0
          && memcmp(plan.entry[1].type, PART_TYPE_KOSMOS, 16) == 0
          && plan.entry[0].name[0] == 'K' && plan.entry[1].name[10] == 'E'
          && plan.entry[1].name[11] == 0,
          "the two partitions carry their types and names");

    check(write_table(&m, &plan) == PART_OK, "the plan is built");
    err = read_table(&m, &back);
    check(err == PART_OK && back.sound && back.mbr.kind == PART_MBR_PROTECTIVE,
          "the table written reads back sound, behind a protective MBR");
    check(back.count == 2 && back.entry[1].first == plan.entry[1].first
          && back.entry[1].last == plan.entry[1].last
          && memcmp(back.entry[1].guid, home, 16) == 0
          && memcmp(back.disk_guid, disk, 16) == 0,
          "what was planned is what is read");

    /* Table 5.4, field by field. */
    {
        const uint8_t *e = m.bytes + PART_MBR_TABLE_AT;
        uint64_t last = blocks - 1u;

        check(e[0] == 0 && e[1] == 0 && e[2] == 2 && e[3] == 0 && e[4] == 0xEE
              && get32(e + 8) == 1u
              && get32(e + 12) == (last > 0xFFFFFFFFu ? 0xFFFFFFFFu : (uint32_t)last)
              && m.bytes[510] == 0x55 && m.bytes[511] == 0xAA
              && e[16] == 0 && e[16 + 12] == 0 && get32(m.bytes + 440) == 0,
              "the protective MBR is Table 5.4's, its other records zero");
        /* 4194303 is cylinder 261, head 21, sector 16 at 255 heads of 63
         * sectors, worked by hand: 261's top two bits ride in sector's. */
        if (block == 512u) {
            check(e[5] == 21 && e[6] == (16 | 0x40) && e[7] == 5,
                  "the EndingCHS of a 2 GiB disk is its last block's");
        }
    }

    /* A disk past what CHS can say: 0xFFFFFF, and SizeInLBA capped. */
    {
        struct part_table big = { .block = 512, .blocks = 20000000000ull };
        uint8_t lba0[512];

        part_protective_mbr(&big, lba0);
        check(lba0[PART_MBR_TABLE_AT + 5] == 0xFF && lba0[PART_MBR_TABLE_AT + 6] == 0xFF
              && lba0[PART_MBR_TABLE_AT + 7] == 0xFF
              && get32(lba0 + PART_MBR_TABLE_AT + 12) == 0xFFFFFFFFu,
              "a 10 TB disk's end has no CHS address and no 32-bit size: all ones");
    }

    /* Too small for a table and its partitions. */
    check(part_plan_whole(block, 10, disk, news, 2, &plan) == PART_ERR_DISK
          && part_plan_whole(block, 500u * mib, disk, news, 2, &plan) == PART_ERR_SPACE,
          "a disk too small for a table, or for the partitions, is refused");

    news[0].name = "A NAME OF THIRTY-SEVEN CHARACTERS....";
    check(part_plan_whole(block, blocks, disk, news, 2, &plan) == PART_ERR_NAME,
          "a name of 37 characters is refused");
    news[0].name = "KOSMOS BOOT";

    memcpy(news[1].guid, boot, 16);
    check(part_plan_whole(block, blocks, disk, news, 2, &plan) == PART_ERR_GUID,
          "two partitions of one GUID are refused");
    memset(news[1].guid, 0, 16);
    check(part_plan_whole(block, blocks, disk, news, 2, &plan) == PART_ERR_GUID,
          "a GUID of zeroes is refused");

    free(m.bytes);
}

/* Windows' layout as the M700 has it, made by the kit: an ESP, Microsoft
 * reserved, Windows, recovery, and free space after - with a kept entry
 * carrying bytes no plan should touch. */
static struct memdisk windows_disk(uint32_t block, struct part_table *t)
{
    uint64_t mib = (1u << 20) / block;
    uint64_t blocks = 3072u * mib;          /* 3 GiB, of which 1.3 free */
    struct memdisk m = memdisk_new(block, blocks);
    struct part_new news[4];
    uint8_t disk[16];
    uint8_t *slot;
    uint32_t crc;

    memset(news, 0, sizeof news);
    random_guid(disk);
    memcpy(news[0].type, PART_TYPE_ESP, 16);
    news[0].bytes = 100ull << 20;
    news[0].name = "EFI system partition";
    memcpy(news[1].type, PART_TYPE_MS_RESERVED, 16);
    news[1].bytes = 16ull << 20;
    news[1].name = "Microsoft reserved partition";
    memcpy(news[2].type, PART_TYPE_BASIC_DATA, 16);
    news[2].bytes = 1000ull << 20;
    news[2].name = "Basic data partition";
    memcpy(news[3].type, PART_TYPE_WIN_RECOVERY, 16);
    news[3].bytes = 600ull << 20;
    news[3].name = "";

    for (unsigned i = 0; i < 4; i++) {
        random_guid(news[i].guid);
    }

    if (part_plan_whole(block, blocks, disk, news, 4, t) != PART_OK
        || write_table(&m, t) != PART_OK) {
        printf("  FAIL: the Windows-like disk could not be made\n");
        exit(1);
    }

    /* Windows' own attribute bits on its recovery partition (Table 5.8's
     * 63 and 0, hidden and required), a name in UTF-16 no ASCII has, and
     * then the CRCs made good: the plan must keep all of it. */
    for (unsigned copy = 0; copy < 2; copy++) {
        uint64_t at = copy == 0 ? t->array_lba[0] : t->array_lba[1];
        uint8_t *head = m.bytes + (copy == 0 ? 1u : blocks - 1u) * block;

        slot = m.bytes + at * block + 3u * 128u;
        put64(slot + 48, 0x8000000000000001ull);
        slot[56] = 0xC9;            /* U+00C9 */
        slot[57] = 0x00;
        slot[58] = 0x3A;            /* U+263A */
        slot[59] = 0x26;
        crc = part_crc32(0, m.bytes + at * block, 16384);
        put32(head + 88, crc);
        reseal(head, 92);
    }

    return m;
}

static void test_beside(uint32_t block)
{
    uint64_t mib = (1u << 20) / block;
    struct part_table win, now, plan, back, bad;
    struct memdisk m = windows_disk(block, &win);
    struct part_span spans[8];
    struct part_new news[2];
    uint8_t boot[16], home[16], before[16384];
    unsigned n;
    int err;

    err = read_table(&m, &now);
    check(err == PART_OK && now.sound && now.count == 4,
          "the Windows-like disk reads sound, four partitions");

    if (err != PART_OK || now.raw == NULL || now.count != 4) {
        free(m.bytes);
        return;                 /* nothing below means anything without it */
    }
    check(now.entry[3].attributes == 0x8000000000000001ull
          && now.entry[3].name[0] == 0x00C9 && now.entry[3].name[1] == 0x263A,
          "Table 5.8's attribute bits and a UTF-16 name are read as written");
    /* The array as read lives in the scratch the next read reuses; the
     * plans below keep it from here. */
    memcpy(before, now.raw, sizeof before);
    now.raw = before;

    n = part_free(&now, 1, spans, 8);
    check(n == 1 && spans[0].first % mib == 0u
          && spans[0].first == now.entry[3].last + 1u
          && spans[0].last == now.last_usable,
          "the free space is the stretch after recovery, from its megabyte");
    check(part_free(&now, spans[0].last - spans[0].first + 2u, spans + 1, 1) == 0,
          "free space shorter than asked is not offered");

    random_guid(boot);
    random_guid(home);
    part_kosmos_layout(news, boot, home, 0);
    err = part_plan_beside(&now, spans[0].first, spans[0].last, news, 2, &plan);
    check(err == PART_OK && plan.count == 6 && !plan.new_mbr,
          "Kosmos's two partitions are planned in the free space");
    check(plan.entry[4].index == 4u && plan.entry[5].index == 5u
          && plan.entry[4].first == spans[0].first
          && plan.entry[5].last == spans[0].last,
          "in the lowest unused slots, from the start of the free space to its end");

    check(write_table(&m, &plan) == PART_OK, "the plan beside Windows is built");
    err = read_table(&m, &back);
    check(err == PART_OK && back.sound && back.count == 6,
          "the table written beside Windows reads back sound");

    {
        bool kept = true;

        for (uint32_t i = 0; i < 4; i++) {
            kept = kept && same_slot(back.raw, before, 128, i)
                   && same_slot(m.bytes + back.array_lba[1] * block, before, 128, i);
        }

        check(kept, "every kept entry is byte for byte what it was, in both copies");
    }

    check(memcmp(back.disk_guid, now.disk_guid, 16) == 0
          && back.first_usable == now.first_usable && back.last_usable == now.last_usable,
          "the disk's GUID and its geometry are kept");

    /* What `partd` must refuse of a plan a caller sends. */
    bad = plan;
    bad.entry[4].first = now.entry[2].last - mib + 1u;
    bad.entry[4].first -= bad.entry[4].first % mib;
    check(part_plan_check(&now, &bad) == PART_ERR_OVERLAP,
          "a new partition overlapping Windows is refused");

    bad = plan;
    bad.entry[2].last -= mib;
    check(part_plan_check(&now, &bad) == PART_ERR_KEPT,
          "a plan that shrinks Windows is refused");

    bad = plan;
    memcpy(bad.entry[2].type, PART_TYPE_KOSMOS, 16);
    check(part_plan_check(&now, &bad) == PART_ERR_KEPT,
          "a plan that retypes a kept partition is refused");

    bad = plan;
    bad.entry[3] = bad.entry[4];
    bad.entry[4] = bad.entry[5];
    bad.count = 5;
    check(part_plan_check(&now, &bad) == PART_ERR_KEPT,
          "a plan that drops a kept partition is refused");

    bad = plan;
    bad.entry[4].first += 1u;
    check(part_plan_check(&now, &bad) == PART_ERR_ALIGN,
          "a new partition off its megabyte is refused");

    bad = plan;
    bad.entry[5].last = now.last_usable + 1u;
    check(part_plan_check(&now, &bad) == PART_ERR_SPACE,
          "a new partition past the last usable block is refused");

    bad = plan;
    bad.entry[4].index = 3u;
    bad.entry[3].index = 2u;
    check(part_plan_check(&now, &bad) != PART_OK,
          "a new partition in a kept partition's slot is refused");

    bad = plan;
    memset(bad.entry[5].type, 0, 16);
    check(part_plan_check(&now, &bad) == PART_ERR_TYPE,
          "a new partition with no type is refused");

    bad = plan;
    memcpy(bad.entry[5].guid, now.entry[0].guid, 16);
    check(part_plan_check(&now, &bad) == PART_ERR_GUID,
          "a new partition with Windows' ESP's GUID is refused");

    bad = plan;
    bad.disk_guid[0] ^= 1;
    check(part_plan_check(&now, &bad) == PART_ERR_KEPT,
          "a plan that changes the disk's GUID is refused");

    check(part_plan_beside(&now, now.entry[2].first, now.entry[2].last, news, 2,
                           &bad) == PART_ERR_OVERLAP,
          "a plan into Windows' own partition is refused");
    check(part_plan_beside(&now, spans[0].first, spans[0].first + 100u * mib,
                           news, 2, &bad) == PART_ERR_SPACE,
          "a plan into too little space is refused");

    /* A table read unsound is never planned on. */
    {
        struct part_table hybrid = now;

        hybrid.sound = false;
        hybrid.why = PART_ERR_HYBRID;
        check(part_plan_beside(&hybrid, spans[0].first, spans[0].last, news, 2,
                               &bad) == PART_ERR_HYBRID
              && part_plan_check(&hybrid, &plan) == PART_ERR_HYBRID,
              "nothing is planned beside a table that is not sound");
    }

    free(m.bytes);
}

static void test_slots_full(void)
{
    uint32_t block = 512;
    uint64_t mib = 2048;
    struct memdisk m = memdisk_new(block, 64u * mib);
    struct part_table t, now, plan;
    struct part_new news[1];
    uint8_t disk[16];
    uint8_t *head = m.bytes + 512;

    memset(news, 0, sizeof news);
    random_guid(disk);
    memcpy(news[0].type, PART_TYPE_BASIC_DATA, 16);
    news[0].bytes = 1u << 20;
    random_guid(news[0].guid);

    if (part_plan_whole(block, 64u * mib, disk, news, 1, &t) != PART_OK
        || write_table(&m, &t) != PART_OK) {
        check(false, "a one-partition disk is made");
        return;
    }

    /* The same table with one slot in it, which some tools make: the
     * header says one entry, and its CRC is over that one. */
    for (unsigned copy = 0; copy < 2; copy++) {
        uint8_t *h = copy == 0 ? head : m.bytes + (64u * mib - 1u) * block;

        put32(h + 80, 1);
        put32(h + 88, part_crc32(0, m.bytes + t.array_lba[copy] * block, 128));
        reseal(h, 92);
    }

    check(read_table(&m, &now) == PART_OK && now.sound && now.slots == 1u,
          "a table of one slot is read");
    random_guid(news[0].guid);
    check(part_plan_beside(&now, 2u * mib, 4u * mib, news, 1, &plan) == PART_ERR_SLOTS,
          "a table with no unused slot takes no new partition");

    free(m.bytes);
}

/* ------------------------------------------------------------------ */
/* Every byte flipped, every length cut, and hostile headers           */
/* ------------------------------------------------------------------ */

static void test_flips(void)
{
    uint32_t block = 512;
    struct part_table plan, t;
    struct memdisk m = windows_disk(block, &plan);
    uint64_t last = m.blocks - 1u;
    struct { uint64_t lba; size_t bytes; int copy; bool header; } parts[4] = {
        { 1, 512, 0, true }, { 0, 16384, 0, false },
        { 0, 512, 1, true }, { 0, 16384, 1, false },
    };
    bool fell_back = true, odd_seen = true, mbr_safe = true, both = true;

    parts[1].lba = plan.array_lba[0];
    parts[2].lba = last;
    parts[3].lba = plan.array_lba[1];

    for (unsigned p = 0; p < 4; p++) {
        uint8_t *at = m.bytes + parts[p].lba * block;

        for (size_t i = 0; i < parts[p].bytes; i++) {
            int err;

            at[i] ^= 0x10u;
            err = read_table(&m, &t);

            if (parts[p].header && i >= PART_GPT_HEADER_BYTES) {
                /* Reserved bytes past HeaderSize: not under the CRC, and
                 * not what the kit would write. */
                odd_seen = odd_seen && err == PART_OK && t.copy[parts[p].copy] == PART_OK
                           && !t.sound && t.why == PART_ERR_ODD;
            } else {
                fell_back = fell_back && err == PART_OK
                            && t.copy[parts[p].copy] != PART_OK
                            && t.copy[1 - parts[p].copy] == PART_OK
                            && !t.sound && t.count == 4
                            && t.entry[2].last == plan.entry[2].last;
            }

            at[i] ^= 0x10u;
        }
    }

    check(fell_back, "a bit flipped anywhere in a header or an array refuses that "
                     "copy, and the other copy is read");
    check(odd_seen, "a bit flipped in a header's reserved bytes is read, and odd");

    for (size_t i = 0; i < 512; i++) {
        int err;

        m.bytes[i] ^= 0x01u;
        err = read_table(&m, &t);
        mbr_safe = mbr_safe && err == PART_OK
                   && (t.sound == (t.mbr.kind == PART_MBR_PROTECTIVE));
        m.bytes[i] ^= 0x01u;
    }

    check(mbr_safe, "a bit flipped in LBA 0 changes only what the MBR is called");

    /* Both copies damaged: nothing to read. */
    for (size_t i = 0; i < 92; i += 7) {
        m.bytes[block + i] ^= 0x04u;
        m.bytes[last * block + i] ^= 0x04u;
        both = both && read_table(&m, &t) != PART_OK;
        m.bytes[block + i] ^= 0x04u;
        m.bytes[last * block + i] ^= 0x04u;
    }

    check(both, "a table both of whose copies are damaged is refused");
    check(read_table(&m, &t) == PART_OK && t.sound, "the disk is whole again");

    free(m.bytes);
}

static void test_cuts(void)
{
    uint32_t block = 512;
    struct part_table plan, t;
    struct memdisk m = windows_disk(block, &plan);
    struct guarded g = guard_new();
    const uint8_t *head = m.bytes + block;
    const uint8_t *array = m.bytes + plan.array_lba[0] * block;
    bool safe = true;

    /* A header cut short is never read past its end, and is a header only
     * when it is all there - at 92 bytes and over, the CRC holds, and what
     * decides is whether the array still fits before FirstUsableLBA counted
     * in blocks of that size. */
    for (size_t n = 0; n <= 512u; n++) {
        int err = part_header_check(guard_put(&g, head, n), n, 1, m.blocks, NULL);

        safe = safe && (n >= 92u || err != PART_OK) && (n != 512u || err == PART_OK);
    }

    check(safe, "a header cut to every length is read only as far as it goes");

    /* An entry array cut short: a slot is decoded only when all of it is
     * there. */
    safe = true;

    for (size_t n = 0; n <= 5u * 128u; n++) {
        const uint8_t *at = guard_put(&g, array, n);

        for (uint32_t i = 0; i < 5; i++) {
            struct part_entry e;
            bool used = part_entry_decode(at, n, 128, i, &e);

            safe = safe && used == ((i + 1u) * 128u <= n && i < 4u);
        }
    }

    check(safe, "an entry array cut to every length decodes only whole slots");

    /* The disk itself cut short, as a stick image is on a smaller stick: a
     * table that says it is longer than the disk is never read past it. */
    safe = true;

    for (uint64_t blocks = 0; blocks <= 64u; blocks++) {
        struct memdisk cut = m;

        cut.blocks = blocks;
        safe = safe && read_table(&cut, &t) != PART_OK;
    }

    {
        struct memdisk cut = m;

        cut.blocks = m.blocks / 2u;
        safe = safe && read_table(&cut, &t) != PART_OK;
    }

    check(safe, "a disk shorter than its table is refused, never read past");

    /* A stick image written to a larger stick: read, and not sound. */
    {
        struct memdisk big = memdisk_new(block, m.blocks + 4096u);
        size_t front = (size_t)plan.first_usable * block;
        size_t back = (size_t)(m.blocks - plan.array_lba[1]) * block;

        /* The table's blocks are all an image's GPT is: copied, and the
         * partitions' untouched zeroes left as they are. */
        memcpy(big.bytes, m.bytes, front);
        memcpy(big.bytes + plan.array_lba[1] * block,
               m.bytes + plan.array_lba[1] * block, back);
        check(read_table(&big, &t) == PART_OK && t.count == 4 && !t.sound
              && t.why == PART_ERR_ALTERNATE && t.copy[1] == PART_OK,
              "an image on a larger disk is read, its backup where the image "
              "ended, and is not planned on");
        free(big.bytes);
    }

    free(m.bytes);
}

/* A header and its array with one field changed, the CRCs made good. */
static int with_field(struct memdisk *m, const struct part_table *plan,
                      unsigned at, unsigned width, uint64_t value,
                      struct part_table *t)
{
    uint8_t *head = m->bytes + m->block;
    uint8_t keep[512];
    int err;

    memcpy(keep, head, sizeof keep);

    if (width == 4u) {
        put32(head + at, (uint32_t)value);
    } else {
        put64(head + at, value);
    }

    reseal(head, get32(head + 12));
    err = part_read(&(struct part_disk){ m->block, m->blocks, mem_read, m },
                    scratch, sizeof scratch, t);
    (void)plan;
    memcpy(head, keep, sizeof keep);
    return err;
}

static void test_hostile(void)
{
    uint32_t block = 512;
    struct part_table plan, t;
    struct memdisk m = windows_disk(block, &plan);
    uint64_t last = m.blocks - 1u;
    uint8_t head[512];
    struct part_header h;

    memcpy(head, m.bytes + block, sizeof head);

#define FIELD(offset, width, value, expect, what)                              \
    do {                                                                       \
        uint8_t b[512];                                                        \
        memcpy(b, head, sizeof b);                                             \
        if ((width) == 4u) put32(b + (offset), (uint32_t)(value));             \
        else put64(b + (offset), (value));                                     \
        reseal(b, get32(b + 12));                                              \
        check(part_header_check(b, 512, 1, m.blocks, &h) == (expect), what);   \
    } while (0)

    FIELD(84, 4u, 129u, PART_ERR_ENTRY_SIZE, "an entry of 129 bytes is refused");
    FIELD(84, 4u, 192u, PART_ERR_ENTRY_SIZE, "an entry of 192 bytes is not 128 x 2^n");
    FIELD(84, 4u, 64u, PART_ERR_ENTRY_SIZE, "an entry of 64 bytes is refused");
    FIELD(84, 4u, 8192u, PART_ERR_ENTRY_SIZE, "an entry of 8192 bytes is refused");
    FIELD(80, 4u, 0u, PART_ERR_ARRAY, "an array of no entries is refused");
    FIELD(80, 4u, 0xFFFFFFFFu, PART_ERR_ARRAY,
          "an array of four billion entries is refused before it is a length");
    FIELD(72, 8u, 1u, PART_ERR_ARRAY, "an array over the primary header is refused");
    FIELD(72, 8u, 3u, PART_ERR_ARRAY, "an array running into the usable space is refused");
    FIELD(72, 8u, UINT64_MAX - 1u, PART_ERR_ARRAY, "an array at the end of 64 bits is refused");
    FIELD(40, 8u, 33u, PART_ERR_ARRAY, "a first usable block inside the array is refused");
    FIELD(40, 8u, last, PART_ERR_USABLE, "a first usable block after the last is refused");
    FIELD(48, 8u, last, PART_ERR_ALTERNATE, "a usable range running over the backup is refused");
    FIELD(48, 8u, last + 100u, PART_ERR_ALTERNATE, "a last usable block past the disk is refused");
    FIELD(32, 8u, last + 1u, PART_ERR_USABLE, "an AlternateLBA past the disk is refused");
    FIELD(32, 8u, 1u, PART_ERR_ALTERNATE, "a primary whose AlternateLBA is itself is refused");
    FIELD(24, 8u, 2u, PART_ERR_MY_LBA, "a MyLBA that is not block 1 is refused");
    FIELD(8, 4u, 0x00020000u, PART_OK, "a revision 2.0 header is read...");
    check(h.odd, "...and is odd");
    FIELD(20, 4u, 0xDEADBEEFu, PART_OK, "a header with Reserved set is read...");
    check(h.odd, "...and is odd");

#undef FIELD

    /* Entries that break the table's own rules, the CRCs made good. */
    {
        uint8_t *array = m.bytes + plan.array_lba[0] * block;
        uint8_t *backup_array = m.bytes + plan.array_lba[1] * block;
        uint8_t keep[16384];
        int err;

        memcpy(keep, array, sizeof keep);

        /* Windows' partition made to run into recovery's. */
        put64(array + 2u * 128u + 40u, plan.entry[3].first);
        err = with_field(&m, &plan, 88, 4u, part_crc32(0, array, 16384), &t);
        check(err == PART_OK && !t.sound && t.why == PART_ERR_DISAGREE,
              "a primary array changed and resealed disagrees with the backup");

        memcpy(backup_array, array, sizeof keep);
        put32(m.bytes + last * block + 88, part_crc32(0, array, 16384));
        reseal(m.bytes + last * block, 92);
        err = with_field(&m, &plan, 88, 4u, part_crc32(0, array, 16384), &t);
        check(err == PART_OK && !t.sound && t.why == PART_ERR_OVERLAP && t.count == 4,
              "two partitions sharing a block are listed, and the table is not sound");

        memcpy(array, keep, sizeof keep);
        put64(array + 2u * 128u + 32u, plan.entry[2].last + 1u);   /* backwards */
        memcpy(backup_array, array, sizeof keep);
        put32(m.bytes + last * block + 88, part_crc32(0, array, 16384));
        reseal(m.bytes + last * block, 92);
        err = with_field(&m, &plan, 88, 4u, part_crc32(0, array, 16384), &t);
        check(err == PART_OK && !t.sound && t.why == PART_ERR_ENTRY && t.count == 3,
              "a partition ending before it starts is not listed, and the table "
              "is not sound");

        memcpy(array, keep, sizeof keep);
        put64(array + 3u * 128u + 40u, plan.last_usable + 1u);   /* past usable */
        memcpy(backup_array, array, sizeof keep);
        put32(m.bytes + last * block + 88, part_crc32(0, array, 16384));
        reseal(m.bytes + last * block, 92);
        err = with_field(&m, &plan, 88, 4u, part_crc32(0, array, 16384), &t);
        check(err == PART_OK && !t.sound && t.why == PART_ERR_ENTRY && t.count == 4,
              "a partition past the last usable block is listed, and the table "
              "is not sound");

        /* Every slot used: more than the kit holds. */
        for (unsigned i = 0; i < 128; i++) {
            memcpy(array + i * 128u, PART_TYPE_BASIC_DATA, 16);
            put64(array + i * 128u + 32u, 2048u + i * 2u);
            put64(array + i * 128u + 40u, 2048u + i * 2u);
        }

        memcpy(backup_array, array, sizeof keep);
        put32(m.bytes + last * block + 88, part_crc32(0, array, 16384));
        reseal(m.bytes + last * block, 92);
        err = with_field(&m, &plan, 88, 4u, part_crc32(0, array, 16384), &t);
        check(err == PART_OK && t.count == 128, "128 partitions, the most, are read");

        /* And with a 256-slot array of 129 used it is refused whole -
         * exercised by a smaller entry count than slots in a larger disk. */
        memcpy(array, keep, sizeof keep);
        memcpy(backup_array, keep, sizeof keep);
        put32(m.bytes + last * block + 88, part_crc32(0, keep, 16384));
        reseal(m.bytes + last * block, 92);
        check(read_table(&m, &t) == PART_OK && t.sound, "the disk is whole again");
    }

    /* A hybrid MBR in front of a good GPT: read, and not sound. */
    {
        uint8_t keep[512];

        memcpy(keep, m.bytes, sizeof keep);
        record(m.bytes, 1, 0x07, (uint32_t)plan.entry[2].first,
               (uint32_t)(plan.entry[2].last - plan.entry[2].first + 1u));
        check(read_table(&m, &t) == PART_OK && !t.sound && t.why == PART_ERR_HYBRID
              && t.count == 4,
              "a GPT behind a hybrid MBR is read, and not planned on");
        memset(m.bytes, 0, 512);
        check(read_table(&m, &t) == PART_OK && !t.sound
              && t.why == PART_ERR_NOT_PROTECTIVE,
              "a GPT with no MBR in front of it is read, and not planned on");
        memcpy(m.bytes, keep, sizeof keep);
    }

    free(m.bytes);
}

static void test_too_many(void)
{
    uint32_t block = 512;
    uint64_t blocks = 64u * 2048u;
    struct memdisk m = memdisk_new(block, blocks);
    struct part_table t;
    uint8_t array[256u * 128u], head[512];
    uint64_t ab = sizeof array / block;

    memset(array, 0, sizeof array);

    for (unsigned i = 0; i < 129; i++) {
        memcpy(array + i * 128u, PART_TYPE_BASIC_DATA, 16);
        put64(array + i * 128u + 32u, 2048u + i);
        put64(array + i * 128u + 40u, 2048u + i);
    }

    for (unsigned copy = 0; copy < 2; copy++) {
        uint64_t my = copy == 0 ? 1u : blocks - 1u;
        uint64_t at = copy == 0 ? 2u : blocks - 1u - ab;

        memset(head, 0, sizeof head);
        memcpy(head, "EFI PART", 8);
        put32(head + 8, PART_GPT_REVISION);
        put64(head + 24, my);
        put64(head + 32, copy == 0 ? blocks - 1u : 1u);
        put64(head + 40, 2u + ab);
        put64(head + 48, blocks - 2u - ab);
        head[56] = 1;
        put64(head + 72, at);
        put32(head + 80, 256);
        put32(head + 84, 128);
        put32(head + 88, part_crc32(0, array, sizeof array));
        reseal(head, 92);
        memcpy(m.bytes + my * block, head, block);
        memcpy(m.bytes + at * block, array, sizeof array);
    }

    part_protective_mbr(&(struct part_table){ .block = block, .blocks = blocks },
                        m.bytes);
    check(read_table(&m, &t) == PART_ERR_TOO_MANY,
          "129 used entries in 256 slots are refused whole, never listed in part");
    free(m.bytes);
}

static void test_names(void)
{
    char text[37];

    part_guid_text(PART_TYPE_ESP, text);
    check(strcmp(text, "C12A7328-F81F-11D2-BA4B-00A0C93EC93B") == 0, "the ESP's type");
    part_guid_text(PART_TYPE_KOSMOS, text);
    check(strcmp(text, "8A9DC8A8-83CF-4F7F-962B-43157A68F14A") == 0, "Kosmos's type");
    part_guid_text(PART_TYPE_BASIC_DATA, text);
    check(strcmp(text, "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7") == 0, "basic data's type");
    part_guid_text(PART_TYPE_MS_RESERVED, text);
    check(strcmp(text, "E3C9E316-0B5C-4DB8-817D-F92DF00215AE") == 0, "Microsoft reserved's type");
    part_guid_text(PART_TYPE_WIN_RECOVERY, text);
    check(strcmp(text, "DE94BBA4-06D1-4D40-A16A-BFD50179D6AC") == 0, "Windows recovery's type");

    {
        uint8_t g[16];

        memset(g, 0xFF, sizeof g);
        part_guid_v4(g);
        part_guid_text(g, text);
        check(text[14] == '4' && (text[19] == '8' || text[19] == '9'
                                  || text[19] == 'A' || text[19] == 'B'),
              "a random GUID is stamped version 4, variant 10 (RFC 4122)");
    }

    for (int e = PART_OK; e <= PART_ERR_NAME; e++) {
        check(strcmp(part_error_text(e), "an unknown error") != 0,
              "every error has its sentence");
    }
}

/* ------------------------------------------------------------------ */
/* The tool tools/test_partition.py drives                             */
/* ------------------------------------------------------------------ */

struct filedisk {
    FILE    *f;
    uint32_t block;
};

static bool file_read(void *ctx, uint64_t lba, uint32_t count, uint8_t *into)
{
    struct filedisk *d = ctx;

    if (fseeko(d->f, (off_t)(lba * d->block), SEEK_SET) != 0
        || fread(into, d->block, count, d->f) != count) {
        return false;
    }

    if (broken) {
        for (uint32_t i = 0; i < count; i++) {
            if (memcmp(into + (size_t)i * d->block, "EFI PART", 8u) == 0) {
                into[(size_t)i * d->block + 40u] ^= 0x01u;
            }
        }
    }

    return true;
}

static bool file_write(struct filedisk *d, uint64_t lba, const uint8_t *bytes,
                       uint64_t count)
{
    return fseeko(d->f, (off_t)(lba * d->block), SEEK_SET) == 0
           && fwrite(bytes, d->block, (size_t)count, d->f) == count;
}

static void print_table(const struct part_table *t, int err)
{
    char guid[37];

    printf("result %d %s\n", err, part_error_text(err));
    printf("mbr %d\n", t->mbr.kind);
    printf("copies %d %d\n", t->copy[0], t->copy[1]);
    printf("sound %d %d %s\n", t->sound, t->why, part_error_text(t->why));

    if (err != PART_OK) {
        return;
    }

    part_guid_text(t->disk_guid, guid);
    printf("disk %s %llu %llu %u %u\n", guid, (unsigned long long)t->first_usable,
           (unsigned long long)t->last_usable, t->slots, t->entry_size);

    for (unsigned i = 0; i < t->count; i++) {
        const struct part_entry *e = &t->entry[i];
        char type[37];

        part_guid_text(e->type, type);
        part_guid_text(e->guid, guid);
        printf("part %u %llu %llu %s %s ", e->index + 1u,
               (unsigned long long)e->first, (unsigned long long)e->last,
               type, guid);

        for (unsigned c = 0; c < PART_NAME_UNITS && e->name[c] != 0; c++) {
            putchar(e->name[c] >= 0x20 && e->name[c] < 0x7F ? (int)e->name[c] : '?');
        }

        putchar('\n');
    }
}

static int tool(int argc, char **argv)
{
    static uint8_t big[4u * 1024u * 1024u];
    static uint8_t array[65536];
    const char *mode = argv[1];
    struct filedisk fd;
    struct part_disk d;
    struct part_table now, plan;
    struct part_new news[2];
    uint8_t disk[16], boot[16], home[16], primary[4096], backup[4096];
    uint8_t lba0[4096];
    off_t size;
    int err;

    fd.block = argc > 3 ? (uint32_t)strtoul(argv[3], NULL, 0) : 512u;
    fd.f = fopen(argv[2], strcmp(mode, "read") == 0 ? "rb" : "r+b");

    if (fd.f == NULL || fseeko(fd.f, 0, SEEK_END) != 0) {
        fprintf(stderr, "test_partition: cannot open %s\n", argv[2]);
        return 2;
    }

    size = ftello(fd.f);
    d.block = fd.block;
    d.blocks = (uint64_t)size / fd.block;
    d.read = file_read;
    d.ctx = &fd;

    err = part_read(&d, big, sizeof big, &now);

    if (strcmp(mode, "read") == 0) {
        print_table(&now, err);
        fclose(fd.f);
        return 0;
    }

    random_guid(boot);
    random_guid(home);
    part_kosmos_layout(news, boot, home, 0);

    if (strcmp(mode, "whole") == 0) {
        random_guid(disk);
        err = part_plan_whole(d.block, d.blocks, disk, news, 2, &plan);
    } else if (strcmp(mode, "beside") == 0) {
        struct part_span spans[PART_MOST + 1u];
        unsigned n, best = 0;

        if (err != PART_OK || !now.sound) {
            fprintf(stderr, "test_partition: the table is not sound: %s\n",
                    part_error_text(err != PART_OK ? err : now.why));
            return 1;
        }

        n = part_free(&now, 1, spans, PART_MOST + 1u);

        for (unsigned i = 1; i < n; i++) {
            if (spans[i].last - spans[i].first > spans[best].last - spans[best].first) {
                best = i;
            }
        }

        err = n == 0 ? PART_ERR_SPACE
                     : part_plan_beside(&now, spans[best].first, spans[best].last,
                                        news, 2, &plan);
    } else {
        fprintf(stderr, "test_partition: no mode %s\n", mode);
        return 2;
    }

    if (err == PART_OK) {
        err = part_build(&plan, array, sizeof array, primary, backup);
    }

    if (err != PART_OK) {
        fprintf(stderr, "test_partition: %s\n", part_error_text(err));
        return 1;
    }

    /* The order `partd` keeps: the backup first, the primary last, and LBA 0
     * once the table it protects is there. */
    if (!file_write(&fd, plan.array_lba[1], array, part_array_blocks(&plan))
        || !file_write(&fd, d.blocks - 1u, backup, 1)
        || !file_write(&fd, plan.array_lba[0], array, part_array_blocks(&plan))
        || !file_write(&fd, 1, primary, 1)) {
        fprintf(stderr, "test_partition: the image could not be written\n");
        return 1;
    }

    if (plan.new_mbr) {
        part_protective_mbr(&plan, lba0);

        if (!file_write(&fd, 0, lba0, 1)) {
            return 1;
        }
    }

    fclose(fd.f);
    print_table(&plan, PART_OK);
    return 0;
}

int main(int argc, char **argv)
{
    broken = getenv("PARTTEST_BROKEN") != NULL;

    if (argc >= 3) {
        return tool(argc, argv);
    }

    if (argc != 1) {
        fprintf(stderr, "usage: test_partition [read|whole|beside IMAGE [BLOCK]]\n");
        return 2;
    }

    test_crc_and_zlib();
    test_mbr();
    test_names();
    test_whole(512);
    test_whole(4096);
    test_beside(512);
    test_beside(4096);
    test_slots_full();
    test_flips();
    test_cuts();
    test_hostile();
    test_too_many();

    if (failures == 0) {
        printf("PASS: %d checks on the Partition Kit (CRC-32 and zlib's headers, "
               "every kind of LBA 0, plans for a whole disk at 512 and 4096 "
               "bytes a block and beside Windows, every kept entry byte for byte, "
               "every byte of a table flipped and every length cut against a "
               "guard page, hostile headers and the plans partd must refuse)%s.\n",
               checks, broken ? " - BROKEN, and this should have failed" : "");
        return 0;
    }

    printf("FAIL: %d of %d checks on the Partition Kit%s\n", failures, checks,
           broken ? " (PARTTEST_BROKEN: as it should)" : "");
    return 1;
}

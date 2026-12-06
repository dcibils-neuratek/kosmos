/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_KITS_PARTITION_H
#define KOSMOS_KITS_PARTITION_H

/*
 * The Partition Kit: a disk's partition table read, checked, planned and
 * written out as bytes (`docs/installer.md`, step I1).
 *
 * **One reader and one writer of GPT in the system.** It was read in three
 * places - `drives_decode.c`, the USB driver's `storage_decode.c` and
 * `gpt.lua` - and written by nothing on Kosmos. The drive server, `diskfs`
 * and the USB driver now read through this; `partd` (I4) will write
 * through it, and Drives' *Format...* after it if Diego agrees (D10).
 *
 * **Pure C, no hardware and no system calls**: it is handed bytes, or a
 * function that reads blocks, and answers about them, so
 * `tools/test_partition.c` asks every awkward question on the Mac and
 * `tools/test_partition.py` holds it to tables macOS's own tools made and
 * has macOS read the tables it writes.
 *
 * **The layout is the UEFI specification's, version 2.10, chapter 5**, and
 * every field below names the table it comes from. The specification's own
 * pages sit behind a browser check that a script cannot pass, so the
 * offsets were read from EDK II's `MdePkg/Include/Uefi/UefiGpt.h` and
 * `IndustryStandard/Mbr.h` - the reference implementation, written by the
 * specification's authors - and then held to what macOS's `gpt`, `diskutil`
 * and `hdiutil` write and accept, which is somebody else's reading of the
 * same chapter:
 *
 *   5.2.1  Legacy MBR                Table 5.1, and 5.2 for one record
 *   5.2.3  Protective MBR            Tables 5.3 and 5.4
 *   5.3.1  GPT overview              where the headers and arrays lie
 *   5.3.2  GPT Header                Table 5.5, and the checks a reader makes
 *   5.3.3  GPT Partition Entry Array Table 5.6, the types in 5.7, the
 *                                    attributes in 5.8
 *
 * **What is the kit's and what is not.** It knows the format, the checks,
 * where free space is, how new partitions are placed (on 1 MiB, as Windows
 * and Linux place them - a practice, not the specification's), and the
 * bytes of a new table. Which disk, whether the person agreed, and the order
 * the blocks reach the disk are `partd`'s; the GUIDs it is handed come from
 * `SYS_ENTROPY`, by way of whoever calls.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* ------------------------------------------------------------------ */
/* The format                                                          */
/* ------------------------------------------------------------------ */

/* Table 5.1: the four partition records at byte 446, sixteen bytes each,
 * and the signature 0xAA55 at 510. */
#define PART_MBR_TABLE_AT        446u
#define PART_MBR_RECORD_BYTES    16u
#define PART_MBR_RECORDS         4u
#define PART_MBR_BYTES           512u

/* Table 5.2's OSType: 0xEE is the protective record (5.2.3), 0xEF an EFI
 * system partition named in a legacy MBR. */
#define PART_MBR_TYPE_PROTECTIVE 0xEEu

/* Table 5.5: the header's signature, its revision 1.0, and its size - 92
 * bytes, the rest of the block reserved and zero. */
#define PART_GPT_SIGNATURE       "EFI PART"
#define PART_GPT_REVISION        0x00010000u
#define PART_GPT_HEADER_BYTES    92u

/* Table 5.6: an entry is 128 bytes at least, and SizeOfPartitionEntry is
 * 128 x 2^n (Table 5.5). The name is 36 UTF-16 code units. */
#define PART_ENTRY_LEAST         128u
#define PART_ENTRY_MOST          4096u  /* ours: no table has needed more than 128 */
#define PART_NAME_UNITS          36u

/* 5.3.1: at least 16,384 bytes are reserved for the entry array - 128
 * entries of 128 bytes, which is what every tool writes, and what a new
 * table here has. */
#define PART_ARRAY_LEAST         16384u
#define PART_NEW_SLOTS           128u

/* Used entries the kit holds for one table. A disk with more is refused
 * whole rather than listed in part; a slot count above it is fine, so long
 * as the slots past it are empty. */
#define PART_MOST                128u

/* New partitions start on a 1 MiB boundary, whatever the block size. */
#define PART_ALIGN_BYTES         (1u << 20)

/* Kosmos's boot partition: 512 MB (`installer.md`, D5). */
#define PART_BOOT_BYTES          (512ull << 20)

/* The partition types this system names (Table 5.7 for the ESP; the others
 * are their owners'), as a GPT keeps a GUID: the first three fields
 * little-endian, the last two as written. */
extern const uint8_t PART_TYPE_ESP[16];          /* C12A7328-F81F-11D2-BA4B-00A0C93EC93B */
extern const uint8_t PART_TYPE_KOSMOS[16];       /* 8A9DC8A8-83CF-4F7F-962B-43157A68F14A */
extern const uint8_t PART_TYPE_BASIC_DATA[16];   /* EBD0A0A2-B9E5-4433-87C0-68B6B72699C7 */
extern const uint8_t PART_TYPE_MS_RESERVED[16];  /* E3C9E316-0B5C-4DB8-817D-F92DF00215AE */
extern const uint8_t PART_TYPE_WIN_RECOVERY[16]; /* DE94BBA4-06D1-4D40-A16A-BFD50179D6AC */

/* ------------------------------------------------------------------ */
/* What can go wrong                                                   */
/* ------------------------------------------------------------------ */

enum part_error {
    PART_OK = 0,
    PART_ERR_ARGS,          /* a null pointer, a size of nothing */
    PART_ERR_DISK,          /* a block size that is not 512 to 4096, a disk too small */
    PART_ERR_READ,          /* the reader said no */
    PART_ERR_NO_TABLE,      /* no "EFI PART" where a header goes */
    PART_ERR_HEADER_SIZE,   /* HeaderSize under 92 or past the block */
    PART_ERR_HEADER_CRC,    /* HeaderCRC32 does not hold */
    PART_ERR_MY_LBA,        /* MyLBA is not the block it was read from */
    PART_ERR_ALTERNATE,     /* AlternateLBA is not the other end of the disk */
    PART_ERR_USABLE,        /* FirstUsableLBA / LastUsableLBA out of order or off the disk */
    PART_ERR_ENTRY_SIZE,    /* SizeOfPartitionEntry not 128 x 2^n */
    PART_ERR_ARRAY,         /* the entry array in a place 5.3.1 forbids, or larger than given */
    PART_ERR_ARRAY_CRC,     /* PartitionEntryArrayCRC32 does not hold */
    PART_ERR_ENTRY,         /* a used entry backwards or outside the usable blocks */
    PART_ERR_OVERLAP,       /* two partitions share a block */
    PART_ERR_TOO_MANY,      /* more used entries than PART_MOST */
    PART_ERR_DISAGREE,      /* the two copies say different things */
    PART_ERR_NOT_PROTECTIVE,/* a GPT behind an MBR that does not protect it */
    PART_ERR_HYBRID,        /* a protective record beside real ones: Boot Camp's hybrid */
    PART_ERR_ODD,           /* a revision, reserved bytes or header size the kit does not write */
    PART_ERR_SPACE,         /* the new partitions do not fit where they were asked to go */
    PART_ERR_SLOTS,         /* no unused entry left for a new partition */
    PART_ERR_ALIGN,         /* a new partition not on 1 MiB */
    PART_ERR_KEPT,          /* a partition the plan keeps was moved, changed or dropped */
    PART_ERR_GUID,          /* a new GUID of zeroes, or one already on the disk */
    PART_ERR_TYPE,          /* a new partition with no type */
    PART_ERR_NAME,          /* a name longer than 36 units, or not ASCII */
};

/* A sentence a person can read, for the reply that says why. */
const char *part_error_text(int error);

/* ------------------------------------------------------------------ */
/* Reading, a piece at a time                                          */
/* ------------------------------------------------------------------ */

/* What LBA 0 says about the disk. */
enum part_mbr_kind {
    PART_MBR_NONE,          /* no 0xAA55: nothing, or a table nobody wrote */
    PART_MBR_EMPTY,         /* signed, and every record empty */
    PART_MBR_LEGACY,        /* a classic MBR, no protective record */
    PART_MBR_PROTECTIVE,    /* every live record is 0xEE: the disk's table is the GPT */
    PART_MBR_HYBRID,        /* 0xEE beside real records */
};

struct part_mbr_record {
    uint8_t  boot;          /* BootIndicator, 0x80 or 0 */
    uint8_t  type;          /* OSType */
    uint32_t first;         /* StartingLBA */
    uint32_t blocks;        /* SizeInLBA */
};

struct part_mbr {
    int      kind;                              /* enum part_mbr_kind */
    unsigned live;                              /* records of a size above zero */
    struct part_mbr_record record[PART_MBR_RECORDS];
};

/* LBA 0, `size` bytes of it, as Table 5.1 lays it out. Never reads past
 * `size`; under 512 bytes is PART_MBR_NONE. Returns the kind. */
int part_mbr_read(const uint8_t *lba0, size_t size, struct part_mbr *out);

/* A GPT header's fields, Table 5.5. */
struct part_header {
    uint32_t revision;
    uint32_t header_size;
    uint64_t my_lba;
    uint64_t alternate_lba;
    uint64_t first_usable;
    uint64_t last_usable;
    uint8_t  disk_guid[16];
    uint64_t array_lba;
    uint32_t slots;             /* NumberOfPartitionEntries */
    uint32_t entry_size;        /* SizeOfPartitionEntry */
    uint32_t array_crc;         /* PartitionEntryArrayCRC32 */
    bool     odd;               /* a revision, size or reserved byte the kit would not write */
};

/*
 * Whether `size` bytes read from block `lba` are a GPT header by 5.3.2's
 * checks - signature, a HeaderSize from 92 to the block, HeaderCRC32 over
 * HeaderSize with the field taken as zero, MyLBA the block it came from -
 * and the layout checks of 5.3.1 that need nothing but the header: the
 * usable range in order, SizeOfPartitionEntry 128 x 2^n, the entry array
 * between the primary header and FirstUsableLBA (or LastUsableLBA and the
 * backup header).
 *
 * `blocks`, the disk's size, adds the check that needs it - nothing the
 * header names past the disk's end - and may be 0 where the caller does
 * not know it. **Whether the backup is at the disk's very end is not asked
 * here**: a stick image written to a larger stick keeps its backup where
 * the image ended, and the stick must still be read; `part_read` counts it
 * against the table's soundness instead. `size` is the block's size, and
 * the entry array's length in blocks is counted in it. The entry array's CRC is `part_array_check`'s, since the array
 * is not in this block. `out` may be NULL.
 */
int part_header_check(const uint8_t *block, size_t size, uint64_t lba,
                      uint64_t blocks, struct part_header *out);

/* The bytes a header's entry array occupies: slots x entry size. */
uint64_t part_array_bytes(const struct part_header *h);

/* Whether `bytes` of entry array hold all of it and its CRC is the
 * header's (Table 5.5, PartitionEntryArrayCRC32). */
int part_array_check(const struct part_header *h, const uint8_t *array,
                     size_t bytes);

/* One partition entry, Table 5.6. */
struct part_entry {
    uint32_t index;             /* its slot in the array, from 0 */
    bool     fresh;             /* made by a plan; false: read, and kept byte for byte */
    uint8_t  type[16];          /* PartitionTypeGUID */
    uint8_t  guid[16];          /* UniquePartitionGUID */
    uint64_t first;             /* StartingLBA */
    uint64_t last;              /* EndingLBA, inclusive */
    uint64_t attributes;        /* Table 5.8 */
    uint16_t name[PART_NAME_UNITS];
};

/*
 * Slot `index` of an entry array of `bytes`, each `entry_size` long. True
 * for a used entry (a type GUID that is not zero, 5.3.3) that ends where it
 * starts or after; false for an unused slot, a backwards one, or a slot
 * past the bytes given - which is never read.
 */
bool part_entry_decode(const uint8_t *array, size_t bytes, uint32_t entry_size,
                       uint32_t index, struct part_entry *out);

/* ------------------------------------------------------------------ */
/* Reading a whole table                                               */
/* ------------------------------------------------------------------ */

/* Blocks from the disk: `count` of them from `lba` into `into`. */
typedef bool (*part_read_fn)(void *ctx, uint64_t lba, uint32_t count,
                             uint8_t *into);

struct part_disk {
    uint32_t     block;         /* bytes a block: 512 or 4096, a power of two in between */
    uint64_t     blocks;        /* the disk's last block, plus one */
    part_read_fn read;
    void        *ctx;
};

/*
 * A table: its geometry, its used entries in slot order, and how sound it
 * is. Read by `part_read`, made by a plan, written by `part_build`.
 */
struct part_table {
    uint32_t block;
    uint64_t blocks;
    uint8_t  disk_guid[16];
    uint64_t first_usable;
    uint64_t last_usable;
    uint64_t array_lba[2];      /* the primary's array, and the backup's */
    uint32_t slots;
    uint32_t entry_size;

    /*
     * The entry array as read - slots x entry size, inside the scratch the
     * reader was given - which is what keeps a kept entry byte for byte,
     * reserved bytes and attribute bits nobody here knows included. NULL
     * for a table a plan made from nothing.
     */
    const uint8_t *raw;

    unsigned count;
    struct part_entry entry[PART_MOST];

    /* How it was found. */
    struct part_mbr mbr;
    int      copy[2];           /* PART_OK, or why the primary / backup failed */
    bool     agree;             /* both copies valid and saying the same */
    bool     odd;               /* a header the kit would not write itself */

    /*
     * Sound: a protective MBR, both copies valid and agreeing, every entry
     * inside the usable blocks and none overlapping, and nothing odd. A
     * plan keeps partitions only on a sound table; `why` is the first
     * reason a table is not.
     */
    bool     sound;
    int      why;

    /* For a plan: LBA 0 is to be written as a protective MBR too. */
    bool     new_mbr;
};

/*
 * The scratch `part_read` wants for a disk whose arrays are at most
 * `array_bytes`: one block, and room for both arrays.
 */
size_t part_scratch_bytes(uint32_t block, uint64_t array_bytes);

/*
 * A disk's table, both copies read and held to each other (5.3.2: when the
 * primary is damaged the backup at the last block is read, and the entries
 * come from whichever copy holds). `scratch` holds what is read, and
 * `out->raw` points into it, so it lives as long as the table is used.
 *
 * PART_OK when one copy holds and its entries are sane - enough to list the
 * partitions - with `out->sound` saying whether a plan may keep them.
 * PART_ERR_NO_TABLE for a disk with no GPT at all, `out->mbr` saying what
 * LBA 0 holds; another error for a GPT neither copy of which holds.
 */
int part_read(const struct part_disk *disk, uint8_t *scratch,
              size_t scratch_bytes, struct part_table *out);

/* ------------------------------------------------------------------ */
/* Free space and plans                                                */
/* ------------------------------------------------------------------ */

struct part_span {
    uint64_t first;             /* on 1 MiB */
    uint64_t last;              /* inclusive */
};

/* The blocks a megabyte is on this disk. */
uint64_t part_align_blocks(uint32_t block);

/*
 * The unpartitioned stretches of a table's usable blocks, each starting on
 * 1 MiB and at least `least` blocks long, in disk order. Returns how many,
 * up to `most`.
 */
unsigned part_free(const struct part_table *t, uint64_t least,
                   struct part_span *out, unsigned most);

/* A partition a plan is to make. */
struct part_new {
    uint8_t     type[16];
    uint8_t     guid[16];       /* its own: random bytes through `part_guid_v4` */
    uint64_t    bytes;          /* its size, whole blocks; 0 is the rest, last only */
    uint64_t    attributes;
    const char *name;           /* ASCII, 36 characters at most */
};

/* Sixteen random bytes made a version 4 GUID (RFC 4122 4.4), in a GPT's
 * byte order: the version in byte 7's high nibble, the variant in byte 8. */
void part_guid_v4(uint8_t guid[16]);

/*
 * Kosmos's two partitions (`installer.md`, *The layout on the disk*):
 * `KOSMOS BOOT`, an ESP of 512 MB, and `KOSMOS HOME`, of Kosmos's type,
 * `home_bytes` long or, at 0, the rest.
 */
void part_kosmos_layout(struct part_new out[2], const uint8_t boot_guid[16],
                        const uint8_t home_guid[16], uint64_t home_bytes);

/*
 * A new table for a whole disk: a protective MBR, 128 slots of 128 bytes at
 * both ends, the partitions from the first megabyte in order. Everything
 * the disk held is gone in this plan, which is what *Erase the whole disk*
 * says.
 */
int part_plan_whole(uint32_t block, uint64_t blocks, const uint8_t disk_guid[16],
                    const struct part_new *news, unsigned count,
                    struct part_table *out);

/*
 * The table `now` with new partitions placed in `first` to `last`, each
 * from the next megabyte, in the lowest unused slots. Every partition `now`
 * has is kept where it is, at its index, byte for byte; the geometry and
 * the disk's GUID are kept; LBA 0 is not rewritten. `now` must be sound.
 */
int part_plan_beside(const struct part_table *now, uint64_t first, uint64_t last,
                     const struct part_new *news, unsigned count,
                     struct part_table *out);

/*
 * Whether `after` is a table the kit would write, and - with `before`, a
 * sound table read from the disk - one that keeps everything `before` had.
 * The plans end with it, and `partd` asks it of a plan a caller sent,
 * because a plan is a caller's word. `before` NULL is a whole-disk plan.
 */
int part_plan_check(const struct part_table *before,
                    const struct part_table *after);

/* ------------------------------------------------------------------ */
/* Bytes                                                               */
/* ------------------------------------------------------------------ */

/* The blocks one entry array takes on this table's disk. */
uint64_t part_array_blocks(const struct part_table *t);

/*
 * A table's bytes: the entry array (`array_bytes` at least
 * `part_array_blocks` x block, written whole, padding zeroed), the primary
 * header block and the backup's (a block each). Kept entries come from
 * `t->raw` as they were read; new ones are written into zeroed slots.
 *
 * The array goes at `t->array_lba[0]` and `[1]` alike, the primary header
 * at 1, the backup at the last block. `partd` writes them backup first and
 * the primary last (`installer.md`, *The order of writes*).
 */
int part_build(const struct part_table *t, uint8_t *array, size_t array_bytes,
               uint8_t *primary, uint8_t *backup);

/* LBA 0 as a protective MBR for this table's disk (Tables 5.3 and 5.4),
 * `t->block` bytes of it, the boot code left zero. */
void part_protective_mbr(const struct part_table *t, uint8_t *lba0);

/* CRC-32 as the specification asks for it - zlib's - carried on from `crc`,
 * 0 to start. */
uint32_t part_crc32(uint32_t crc, const uint8_t *bytes, size_t n);

/* A GUID written out, `8A9DC8A8-83CF-4F7F-962B-43157A68F14A`, from its
 * bytes as a GPT keeps them. `out` holds 36 characters and a terminator. */
void part_guid_text(const uint8_t guid[16], char out[37]);

#endif /* KOSMOS_KITS_PARTITION_H */

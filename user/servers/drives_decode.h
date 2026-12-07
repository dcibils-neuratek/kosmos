/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SERVERS_DRIVES_DECODE_H
#define KOSMOS_SERVERS_DRIVES_DECODE_H

/*
 * What a drive's sectors say about the volumes on it, for the drive server
 * (USB step 6b, `docs/drives.html`): where the partitions are, which
 * filesystem each one holds, and what to call it.
 *
 * Its own file, with no hardware and no system calls in it, for
 * `fat_decode.c`'s reason and `storage_decode.c`'s before it: the awkward
 * cases are all about bytes, and `tools/test_drivesdecode.c` can ask about
 * them on the Mac, a byte at a time, without a machine to boot.
 *
 * **It decides nothing about reading a file.** `fat_decode.h` is what knows
 * what a FAT volume's bytes mean; this is what finds the volumes and names
 * them, which is the part that has to happen before any of that.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "fat_decode.h"
#include "kits/partition/partition.h"

/*
 * A shown name: 63 bytes and a terminator.
 *
 * A FAT label is eleven characters and kfs keeps none at all, so this is not
 * about what a volume can be called - it is room for the numbering below to
 * work in, and for exFAT's eleven UTF-16 characters, as UTF-8.
 */
#define DRIVES_NAME_BYTES       64u

/* Partitions considered on one drive. Four is MBR's whole table and 128 is
 * what a GPT conventionally has room for; anything past this is not shown
 * rather than being a reason to refuse the drive. */
#define DRIVES_PARTS_MAX        32u

/* MBR: the table's first entry and each entry's length - the Partition
 * Kit's, which reads the table (`kits/partition/partition.h`). */
#define MBR_TABLE_AT            PART_MBR_TABLE_AT
#define MBR_ENTRY_BYTES         PART_MBR_RECORD_BYTES
#define MBR_ENTRIES             PART_MBR_RECORDS

/*
 * The partition types that hold a FAT this reads. Microsoft's list; the two
 * `_LBA` ones are what anything modern writes, and `tools/test_fat.py`
 * already builds its MBR volumes with 0x0C and 0x0E.
 *
 * A type is a *hint* and never the answer: the boot sector decides, because
 * `fat_volume_from` holds it to the specification and a type byte is one
 * byte somebody may have written by hand. A type not in this list is still
 * offered to the boot sector, so a FAT volume under an unexpected type is
 * found; the list exists to skip the obvious non-FAT ones cheaply.
 */
#define MBR_TYPE_FAT16          0x06u
#define MBR_TYPE_FAT32          0x0Bu
#define MBR_TYPE_FAT32_LBA      0x0Cu
#define MBR_TYPE_FAT16_LBA      0x0Eu
#define MBR_TYPE_EXTENDED       0x05u
#define MBR_TYPE_EXTENDED_LBA   0x0Fu
#define MBR_TYPE_GPT_PROTECTIVE PART_MBR_TYPE_PROTECTIVE

/* Which filesystem a volume holds, as far as this can tell from its first
 * sectors. `FS_KIND_OTHER` is a partition that exists and holds something
 * this does not read - ext4, HFS+ - which is shown rather
 * than hidden, because a drive with one partition missing looks broken. */
/*
 * **Named `FS_KIND_*` rather than `DRIVES_FS_*`, and the collision is worth
 * recording.** `drivesproto.h` carries the same five values as *macros*,
 * because they travel on the wire and a client has no business including
 * this file. A server includes both, and the preprocessor rewrote this
 * enum's declaration into bare numbers - so the two must not share a
 * spelling. `drives.c` asserts they still agree.
 */
enum drives_fs {
    FS_KIND_NONE,             /* no partition there at all */
    FS_KIND_FAT16,
    FS_KIND_FAT32,
    FS_KIND_KFS,
    FS_KIND_OTHER,
    FS_KIND_EXFAT,            /* USB step 6f, `exfat_decode.c` */
    FS_KIND_NTFS,             /* read by the NTFS server, `ntfsproto.h` */
    FS_KIND_BITLOCKER,        /* listed, never opened: its contents are ciphertext */
    /*
     * **Recognised, named, and not opened yet** - each listed with what its
     * own superblock says (`drives_probe`), so a drive says which format it
     * holds and a reader can be added one format at a time.
     */
    FS_KIND_HFSPLUS,          /* a Mac's, 1998 to 2017: Mac OS Extended */
    FS_KIND_APFS,             /* a Mac's since 2017 */
    FS_KIND_FAT12,            /* a floppy's; `fat_decode.c` names and refuses it */
    FS_KIND_EXT2,
    FS_KIND_EXT3,
    FS_KIND_EXT4,
    FS_KIND_HFS,              /* the Mac's before HFS+: Mac OS Standard */
    FS_KIND_XFS,
    FS_KIND_BTRFS,
    FS_KIND_REFS,             /* Windows Server's Resilient File System */
    FS_KIND_F2FS,             /* Android's and flash's */
    FS_KIND_ISO9660,          /* a CD's, and an installer stick's */
    FS_KIND_UDF,              /* a DVD's and a Blu-ray's */
    FS_KIND_LUKS,             /* Linux's encrypted volume */
    FS_KIND_SWAP,             /* Linux's swap */
    FS_KIND_JFS,
};

#define DRIVES_LABEL_BYTES  40u
#define DRIVES_DETAIL_BYTES 48u

/*
 * One partition, in the drive's own sectors.
 *
 * `first` and `sectors` are what the table said. Whether they fit the drive
 * is the caller's to check, because only the caller has asked the device how
 * big it is - the same division `fat_volume_from` draws for the same reason.
 */
struct drives_part {
    uint64_t first;             /* its first sector, from the drive's zero */
    uint64_t sectors;           /* how many it says it has */
    uint8_t  type;              /* MBR's type byte; 0 for a GPT partition */
    bool     gpt;               /* which table it came out of */
    bool     has_guid;          /* only a GPT partition has one */
    uint8_t  guid[16];          /* UniquePartitionGUID, as on disk */
    uint8_t  type_guid[16];     /* PartitionTypeGUID, as on disk; GPT only */
};

/*
 * The partitions an MBR names: `sector` is the drive's first, `size` bytes of
 * it. Entries of no sectors are skipped. Returns how many were written.
 *
 * **A protective MBR is not a partition**, and this returns none for a table
 * whose only entry is type 0xEE - the caller reads the GPT instead. That is
 * what a GPT drive looks like from here, and treating the protective entry as
 * a volume would offer the whole drive as one.
 *
 * Extended partitions are named and not followed: `type` keeps 0x05 or 0x0F
 * and `identify` in `drives.c` calls them `FS_KIND_OTHER`, as it does any
 * volume it cannot read. Following the chain is more sectors to
 * read and no drive Diego owns needs it.
 *
 * The table is read by the Partition Kit's `part_mbr_read`; this turns its
 * records into the drive server's partitions.
 */
unsigned mbr_partitions(const uint8_t *sector, unsigned size,
                        struct drives_part *out, unsigned most);

/* Whether an MBR's table is only a protective entry, which means the drive's
 * real table is the GPT: `part_mbr_read`'s PART_MBR_PROTECTIVE. */
bool mbr_is_protective(const uint8_t *sector, unsigned size);

/*
 * The partitions a GPT's entry array names. `entries` is `bytes` of it,
 * `entry_size` and `count` from the header, which `part_header_check` has
 * held to the specification. Each slot is the Partition Kit's
 * `part_entry_decode`: an unused or backwards entry is skipped, and no slot
 * past `bytes` is read. The others carry both GUIDs, so a caller looking
 * for one kind of partition - `diskfs` for Kosmos's own - reads the table
 * here rather than a second time.
 */
unsigned gpt_partitions(const uint8_t *entries, unsigned bytes,
                        unsigned entry_size, unsigned count,
                        struct drives_part *out, unsigned most);

/* A GUID as it is written out is the Partition Kit's `part_guid_text`. */

/*
 * **Whether a partition on a computer's own disk is where a person keeps
 * files** (`docs/drives.md`, *Internal disks*): what Windows gives a drive
 * letter. A GPT partition of the type Microsoft calls basic data
 * (EBD0A0A2-B9E5-4433-87C0-68B6B72699C7), which is what Windows, a FAT
 * volume and an exFAT volume are made as; or an MBR partition of the types
 * those three are: 0x07, and FAT's 0x01, 0x04, 0x06, 0x0B, 0x0C and 0x0E.
 *
 * Everything else a disk like that carries is the machine's and not the
 * person's - the EFI system partition the firmware boots from, Microsoft's
 * reserved one, Windows' recovery, Kosmos's own `/Home` and `/Sandboxes`,
 * Linux's - and `/Drives` lists a stick's partitions whatever they are but
 * an internal disk's only when this says yes.
 */
bool drives_part_is_data(const struct drives_part *p);

/*
 * **What a partition is to Kosmos** (`drivesproto.h`'s DRIVES_ROLE_*, in
 * the same order; `drives.c` asserts they have not drifted). The partition
 * `p`, on a computer's own disk when `internal`; whether its first block is
 * a kfs superblock (`kfs`), and whether the block driver refused to read it
 * as a disk server's (`guarded`). `home`, `sandboxes` and `models` are the
 * boot words of those names as the machine was started with them - a GUID
 * as text, in either case - or NULL.
 *
 * A word that names the partition's GUID wins: it is the word the disk
 * server read to choose what it serves, so this and it agree by
 * construction, and before the server has guarded the partition as much as
 * after. Then a guard nothing names, then a kfs nobody serves. Only on a
 * computer's own disk does the type decide the rest: the EFI system
 * partition is the firmware's, and anything `drives_part_is_data` says no
 * to is the machine's.
 */
enum drives_role {
    ROLE_KIND_NONE,
    ROLE_KIND_FIRMWARE,
    ROLE_KIND_MACHINE,
    ROLE_KIND_HOME,
    ROLE_KIND_SANDBOXES,
    ROLE_KIND_MODELS,
    ROLE_KIND_HELD,
    ROLE_KIND_KOSMOS,
};

enum drives_role drives_part_role(const struct drives_part *p, bool internal, bool kfs,
                                  bool guarded, const char *home, const char *sandboxes,
                                  const char *models);

/* What a partition of each role is called when its filesystem has no label
 * of its own, or NULL to leave it to the label: "Kosmos Home", "EFI
 * system", "Microsoft reserved". `p` says which of the machine's it is. */
const char *drives_role_name(enum drives_role role, const struct drives_part *p);

/*
 * Where a GPT header says its entry array is, and how it is shaped, is the
 * Partition Kit's: `part_header_check` fills a `struct part_header` and
 * `part_array_bytes` says how large the array is.
 */

/*
 * A Kosmos volume is read with `kfs.c`'s own `kfs_super_decode` and
 * `kfs_bitmap_free` (`kfs.h`). This file read the superblock and the bitmap
 * itself, with a layout and checks written down a second time beside
 * `kfs.lua`'s - which `docs/diskfs.md` step 4 retired with `kfs.lua`.
 */

/*
 * FAT32's FSInfo sector: a *hint* at how many clusters are free.
 *
 * **A hint, and this is why it is used anyway.** Counting FAT32's free
 * clusters properly means reading the whole table - 8 MB on a 64 GB volume,
 * which is about 10 ms under QEMU and four seconds on the ThinkPad's stick at
 * the 2.1 MB/s `diskbench` measured. A sidebar cannot wait four seconds, and
 * a number that is occasionally stale is better there than a spinner.
 *
 * So the hint is read when it is there and believed when it is possible, and
 * `measure_free` in `drives.c` says which it gave, in `free_exact`.
 * `FSI_LeadSig` and the sector's place in
 * `BPB_FSInfo` are the fields `tools/test_fat.py` already reads to find
 * mtools's own FSInfo; 0xFFFFFFFF is the specification's "unknown".
 */
#define FAT_FSINFO_LEAD         0x41615252u
#define FAT_FSINFO_STRUCT       0x61417272u
#define FAT_FSINFO_TRAIL        0xAA550000u
#define FAT_FSINFO_UNKNOWN      0xFFFFFFFFu

struct fat_fsinfo {
    uint32_t free_clusters;     /* FSI_Free_Count */
    uint32_t next_free;         /* FSI_Nxt_Free */
    bool     free_known;        /* it was there and was not 0xFFFFFFFF */
};

/* Which sector of the volume holds the FSInfo, out of BPB_FSInfo. 0 when the
 * boot sector names none, which is every FAT16 volume. */
uint32_t fat_fsinfo_sector(const uint8_t *boot, unsigned size,
                           const struct fat_volume *v);

/* The FSInfo sector's three signatures and its two counts. False for a sector
 * that is not one. */
bool fat_fsinfo_from(const uint8_t *sector, unsigned size,
                     struct fat_fsinfo *out);

/*
 * The name a volume is shown under.
 *
 * Diego's answers, 16 September, to the two questions `drives.html` left
 * open. A volume with no label is `Untitled` - Finder's word, and the one a
 * person already recognises. `label` is trusted for nothing: anything outside
 * printable ASCII becomes `_`, and `/` would make a second path component so
 * it goes too.
 */
void drives_label_name(char *out, unsigned bytes, const char *label);

/*
 * **What a partition holds, by its own superblock**, for every format this
 * system can name and does not read itself: so a drive formatted on a Mac, a
 * Linux machine or a disc says which format it is, its label where the
 * superblock keeps one, its block size and what kind of that format it is -
 * rather than "unknown" (Diego, 6 December 2026: "add recognizers for all
 * common filesystems", "the Drives app can give as much info as possible").
 *
 * The probe reads the partition's sectors `drives_probe_at` names - each
 * format keeps its signature at a fixed byte - and `sectors[i]` is the 512
 * bytes of `drives_probe_at[i]`, or NULL where the partition is too small
 * or the read failed. Pure, so `tools/test_drivesdecode.c` holds every
 * format to a superblock.
 *
 * Where each signature is, and the document it is from:
 *
 *   LUKS     0      "LUKS\xBA\xBE"   cryptsetup's LUKS1 and LUKS2 on-disk formats
 *   XFS      0      "XFSB"           XFS Filesystem Structure, the superblock
 *   ReFS     3      "ReFS"           its boot sector's FileSystem field
 *   APFS     32     "NXSB"           Apple File System Reference, nx_superblock_t
 *   ext2-4   1080   0xEF53           the ext4 disk layout, s_magic
 *   HFS+     1024   "H+" or "HX"     Apple TN1150, the volume header
 *   HFS      1024   "BD"             Inside Macintosh: Files, the MDB
 *   F2FS     1024   0xF2F52010       f2fs_super_block
 *   swap     4086   "SWAPSPACE2"     Linux's swap header, a 4 KB page
 *   JFS      32768  "JFS1"           its superblock
 *   ISO 9660 32769  "CD001"          ECMA-119, the primary volume descriptor
 *   UDF      34816+ "NSR02", "NSR03" ECMA-167, the volume recognition sequence
 *   Btrfs    65600  "_BHRfS_M"       btrfs_super_block
 *
 * FAT, exFAT, NTFS, BitLocker and kfs are not here: `identify` in
 * `drives.c` reads those itself, because it opens them.
 */
#define DRIVES_PROBE_COUNT 8u

extern const uint32_t drives_probe_at[DRIVES_PROBE_COUNT];

struct drives_facts {
    enum drives_fs fs;
    char     label[DRIVES_LABEL_BYTES];   /* the volume's own name, "" for none */
    char     detail[DRIVES_DETAIL_BYTES]; /* "journalled, extents", "LUKS2" */
    uint32_t block_size;                  /* the filesystem's block, 0 unknown */
    bool     has_uuid;
    uint8_t  uuid[16];                    /* as the superblock keeps it */
};

bool drives_probe(const uint8_t *const sectors[DRIVES_PROBE_COUNT],
                  struct drives_facts *out);

/* A label as a superblock keeps it - `bytes` of it, padded with NULs or
 * spaces - made into words a person can be shown: printable ASCII, the
 * padding gone, anything else `_`. */
void drives_label_copy(char *out, unsigned size, const uint8_t *from,
                       unsigned bytes);

/*
 * Make `name` one that `taken` does not already hold: `PHOTOS`, then
 * `PHOTOS 2`, then `PHOTOS 3`. Compared without regard to case, because FAT
 * finds names that way and two drives differing only in case would be two
 * paths a person cannot tell apart.
 *
 * The same rule settles the unlabelled collision, so two blank sticks are
 * `Untitled` and `Untitled 2`.
 *
 * **What this costs, and Diego took it deliberately**: the number depends on
 * the order drives arrived, so pulling the first `PHOTOS` and plugging it
 * back can make it `PHOTOS 2`. A path is therefore not stable across a
 * replug, and anything wanting a stable handle uses the unit and partition.
 */
void drives_unique_name(char *name, unsigned bytes,
                        const char *const *taken, unsigned count);

#endif /* KOSMOS_SERVERS_DRIVES_DECODE_H */

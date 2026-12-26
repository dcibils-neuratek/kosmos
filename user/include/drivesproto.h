/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVESPROTO_H
#define KOSMOS_DRIVESPROTO_H

#include <stdint.h>

#include "deviceproto.h"

/*
 * /Drives: every volume on every drive (USB step 6b, `docs/drives.html`).
 *
 * `audioproto.h`'s shape for `audioproto.h`'s reason - fixed fields, fixed
 * sizes, an error as a number - and `ramproto.h`'s conventions where the two
 * are doing the same job, because a listing that pages and a read that takes
 * an offset are solved problems and a second answer to either would be a
 * second thing to get right.
 *
 * **Its own protocol rather than ramfs's, and the reason is honesty.** A
 * read-only drive server would implement three of `ramproto.h`'s eleven
 * operations and refuse eight, and `ramproto.h` says in its own comment that
 * it is a filesystem *and* an attribute store *and* a query engine. Sharing
 * it would mean two servers speaking a protocol named after one of them,
 * where the second only pretends to most of it.
 *
 * **One server owns the whole prefix**, rather than a mount per volume.
 * `drives.html` says `/Drives` is "one folder every program has from the
 * moment it starts", with drives appearing and disappearing inside it while
 * programs run - and a mount is an entry in a process's own namespace, made
 * when that process is built. A volume appearing later would mean editing
 * the namespace of every running program, which nothing can do. A server
 * behind one prefix needs none of that: the matcher routes
 * `/Drives/PHOTOS 2024/Italy` to it with the rest of the path intact,
 * exactly as `/Home` is routed today.
 *
 * **NTFS is asked of another server** (`ntfsproto.h`): the same requests,
 * passed on, and the same replies handed back.
 *
 * FAT16, FAT32 and exFAT volumes on a stick can be changed
 * (`docs/drivewrite.md`). Every other filesystem, and every volume on a
 * computer's own disk, is read only.
 */

#define DRIVES_OP_VOLUMES   1u  /* what is plugged in, with sizes */
#define DRIVES_OP_LIST      2u  /* a directory, a page at a time */
#define DRIVES_OP_READ      3u  /* bytes of a file, from an offset */
#define DRIVES_OP_GETATTR   4u  /* one entry: its size, and whether it is a
                                 * directory */
#define DRIVES_OP_DEVICE    5u  /* a volume's reading so far, `.device`:
                                 * a `struct disk_device` in `u.data` */
#define DRIVES_OP_PROGRAMS  6u  /* which programs read a volume, `.programs`:
                                 * `struct disk_program` rows from `offset` */
#define DRIVES_OP_ATTACH    7u  /* init's alone: the NTFS server's endpoint,
                                 * travelling with the message (`drives.c`) */

/* The changes. WRITE and RENAME are sent as a `struct drives_change`. */
#define DRIVES_OP_WRITE     8u  /* `length` bytes at `at` of a file, from the
                                 * message or, with DRIVES_REGION, a region */
#define DRIVES_OP_MKDIR     9u
#define DRIVES_OP_REMOVE   10u  /* a file, or a folder with nothing in it */
#define DRIVES_OP_RENAME   11u  /* to the name in `data`, or the path under
                                 * `/Drives` on the same volume */
#define DRIVES_OP_EJECT    12u  /* the volume's whole stick put away and no
                                 * longer listed until it is plugged in again */

#define DRIVES_OK              0u
#define DRIVES_ERR_NO_PATH     1u  /* no such volume, directory or file */
#define DRIVES_ERR_NOT_DIR     2u  /* a path component that is not a directory */
#define DRIVES_ERR_BAD_OP      3u  /* no such operation, or the wrong size */
#define DRIVES_ERR_DEVICE      4u  /* the drive would not read */
#define DRIVES_ERR_UNREADABLE  5u  /* a volume whose filesystem this cannot
                                    * read: ext4, BitLocker, NTFS where there is
                                    * no NTFS server - and
                                    * kfs, which this lists and leaves to
                                    * `/Home` */
#define DRIVES_ERR_DAMAGED     6u  /* a chain that leads nowhere, or a
                                    * directory that does not end */
#define DRIVES_ERR_REGION      7u  /* a read into a region with no region
                                    * with it, or one that would not map */
#define DRIVES_ERR_READ_ONLY   8u  /* a volume that is only read here */
#define DRIVES_ERR_EXISTS      9u
#define DRIVES_ERR_FULL       10u
#define DRIVES_ERR_NAME       11u  /* a name the filesystem cannot hold */
#define DRIVES_ERR_TOO_BIG    12u  /* past 4 GB, on FAT */
#define DRIVES_ERR_NOT_EMPTY  13u
#define DRIVES_ERR_IS_DIR     14u
#define DRIVES_ERR_PLACE      15u  /* a write that starts past the end */
#define DRIVES_ERR_INSIDE     16u  /* a folder moved into itself */
#define DRIVES_ERR_WRITE      17u  /* the drive would not write */
#define DRIVES_ERR_MEMORY     18u
#define DRIVES_ERR_ELSEWHERE  19u  /* a rename to another volume */
#define DRIVES_ERR_HELD       20u  /* an eject of the stick /Home is on */

/*
 * **A read into the caller's region** (`flags`), as `/Home`'s
 * `DISK_REGION`: the request carries a region's capability, the file's bytes
 * from `at` are written at its start, as many as `length` asks and the
 * region holds, and `length` in the reply says how many arrived. A film on a
 * stick was a round trip a kilobyte (`roadmap.md`, *every cap that costs
 * speed*); this is a round trip a region.
 */
#define DRIVES_REGION          1u
#define DRIVES_CREATE          2u   /* write: make the file if it is not there */
#define DRIVES_EMPTY           4u   /* write: these bytes in place of the file's */

/*
 * A path is 256 bytes and a name 64, which are `ramproto.h`'s numbers and
 * are its reasoning too: a name has to hold sixty-four characters, and a
 * whole path two directories down has to hold a name of that size.
 *
 * `DRIVES_NAME_BYTES` is repeated from `drives_decode.h` rather than
 * included from it, because this header is compiled by clients that have no
 * business knowing how a partition table is read. The `_Static_assert` near
 * the top of `drives.c` holds the two together.
 */
#define DRIVES_PATH_MAX      256u
#define DRIVES_NAME_BYTES     64u
/*
 * Twelve, because the union has room for them and a round trip does not.
 *
 * It was four - `ramproto.h`'s number, where an entry is a whole 256-byte
 * path. Here an entry is a 64-byte name and a size, so twelve fit in the
 * same 1024 bytes. At four, a directory of a thousand files is 250
 * exchanges, each of which re-walks the directory from its first cluster to
 * reach the page it was asked for.
 */
#define DRIVES_ENTRIES_MAX    12u   /* names in one page of a listing */
#define DRIVES_DATA_MAX     1024u   /* bytes of a file in one message */
#define DRIVES_VOLUMES_MAX     4u   /* volumes in one page of a listing */

/* Which filesystem a volume holds. The same order as `enum drives_fs` in
 * `drives_decode.h`, and `drives.c` asserts they have not drifted. */
#define DRIVES_FS_NONE     0u
#define DRIVES_FS_FAT16    1u
#define DRIVES_FS_FAT32    2u
#define DRIVES_FS_KFS      3u
#define DRIVES_FS_OTHER    4u
#define DRIVES_FS_EXFAT    5u     /* after OTHER, so no number already sent moves */
#define DRIVES_FS_NTFS     6u     /* through the NTFS server, `ntfsproto.h` */
#define DRIVES_FS_BITLOCKER 7u    /* listed, never opened */
/* Recognised by `drives_probe`, listed with what their superblocks say,
 * and not opened yet. */
#define DRIVES_FS_HFSPLUS  8u
#define DRIVES_FS_APFS     9u
#define DRIVES_FS_FAT12   10u
#define DRIVES_FS_EXT2    11u
#define DRIVES_FS_EXT3    12u
#define DRIVES_FS_EXT4    13u
#define DRIVES_FS_HFS     14u
#define DRIVES_FS_XFS     15u
#define DRIVES_FS_BTRFS   16u
#define DRIVES_FS_REFS    17u
#define DRIVES_FS_F2FS    18u
#define DRIVES_FS_ISO9660 19u
#define DRIVES_FS_UDF     20u
#define DRIVES_FS_LUKS    21u
#define DRIVES_FS_SWAP    22u
#define DRIVES_FS_JFS     23u

/* What a volume was found in. */
#define DRIVES_TABLE_NONE  0u     /* the whole drive, with no table */
#define DRIVES_TABLE_MBR   1u
#define DRIVES_TABLE_GPT   2u

/*
 * One volume, as the Drives list shows it (`drives.html`).
 *
 * `free_bytes` is worth a note, because two of the three filesystems answer
 * it differently and the difference is visible to a person. kfs keeps no free
 * count, so it is added up out of the allocation bitmap - one block to read
 * on a 32 MB volume, and exact. FAT32 keeps a *hint* in its FSInfo sector,
 * and counting properly means reading the whole table: 8 MB on a 64 GB
 * volume, about four seconds on the ThinkPad's stick at the 2.1 MB/s
 * `diskbench` measured. A sidebar cannot wait four seconds, so the hint is
 * used when it is there and `free_exact` says which was given. FAT16's table
 * is small enough to count outright.
 *
 * **`id` is the stable handle, and `unit` and `partition` are not.** This
 * comment used to say they were. A *name* depends on the order drives
 * arrived - Diego took that cost deliberately on 16 September - and so does
 * a unit: `xhci.c` hands one out with `units_named++`, "the next never given
 * out", so the same stick replugged into the same port comes back with a new
 * number. Anything that must still mean the same volume after a replug - a
 * shortcut in Tracker's Places - keys on `id`, which is read off the volume
 * itself and travels with it across a replug, a port and a machine.
 *
 * `id_kind` says what the sixteen bytes are. A FAT volume's own serial
 * number wins, because it belongs to the filesystem; a GPT partition's
 * unique GUID is used for anything without one, such as kfs; and a volume on
 * an MBR drive whose filesystem carries no serial has `DRIVES_ID_NONE`.
 */
/*
 * **A volume on a computer's own disk** (`docs/drives.md`, *Internal
 * disks*): its `unit` is the SATA driver's number for the disk, with this
 * bit set - `/Devices/disks`' units and `/Devices/blocks`' both start at 0,
 * and a volume has to say which it is on. The NTFS server is told the same
 * way (`ntfsproto.h`).
 */
#define DRIVES_UNIT_DISK 0x80000000u

#define DRIVES_ID_NONE   0u
#define DRIVES_ID_FAT    1u     /* id[0..3]: BS_VolID, little-endian */
#define DRIVES_ID_GPT    2u     /* id[0..15]: UniquePartitionGUID, as on disk */
#define DRIVES_ID_NTFS   3u     /* id[0..7]: the NTFS serial, little-endian */
#define DRIVES_ID_UUID   4u     /* id[0..15]: the filesystem's UUID, as its
                                 * superblock keeps it - ext, XFS, Btrfs,
                                 * APFS, swap */

/*
 * **What a partition is to Kosmos** (`role`; `docs/drives.md`, *Internal
 * disks*, 6 December 2026). A computer's own disk carries the firmware's
 * partition, Windows' reserved one and Kosmos's own `/Home` and
 * `/Sandboxes` beside a person's volumes, and the Drives window names every
 * one of them for what it is - so the server says, in a number, rather than
 * leaving each program to work it out from a type GUID and the boot words.
 *
 * HOME, SANDBOXES and MODELS are the partitions the boot words
 * `opt/kosmos/home`, `opt/kosmos/sandboxes` and `opt/kosmos/models` name by
 * their GUID - the same words the disk servers read to choose the partition
 * they serve, so the two agree by construction. HELD is a partition the
 * block driver refused as a disk server's that no word names. KOSMOS is a
 * kfs partition nobody serves. None of those five is ever opened here:
 * kfs is `diskfs`'s alone, and two writers on one would destroy it.
 *
 * FIRMWARE and MACHINE are said only on a computer's own disk, where a
 * partition that is not one Windows would give a drive letter is the
 * machine's (`drives_part_is_data`); on a stick everything is a person's.
 */
#define DRIVES_ROLE_NONE       0u     /* a person's, or nothing more to say */
#define DRIVES_ROLE_FIRMWARE   1u     /* the EFI system partition */
#define DRIVES_ROLE_MACHINE    2u     /* Microsoft reserved, recovery, ... */
#define DRIVES_ROLE_HOME       3u     /* served as /Home */
#define DRIVES_ROLE_SANDBOXES  4u     /* served as /Sandboxes */
#define DRIVES_ROLE_MODELS     5u     /* served as /Models */
#define DRIVES_ROLE_HELD       6u     /* a disk server's, no word names it */
#define DRIVES_ROLE_KOSMOS     7u     /* kfs, and nobody serves it */

struct drives_volume {
    char     name[DRIVES_NAME_BYTES];   /* `PHOTOS 2024`, `Untitled 2` */
    uint32_t fs;                        /* DRIVES_FS_* */
    uint32_t free_exact;                /* 1 counted, 0 FAT32's hint */
    uint64_t bytes;                     /* the volume's size */
    uint64_t free_bytes;
    uint32_t unit;                      /* which drive, as the USB driver
                                         * numbers them - or, with
                                         * DRIVES_UNIT_DISK set, as the
                                         * SATA driver does */
    uint32_t partition;                 /* which partition on it, from 0 */
    uint32_t readable;                  /* whether this server can open it */
    uint32_t id_kind;                   /* DRIVES_ID_*: what `id` holds */
    uint8_t  id[16];                    /* the volume's own identity */

    /* Everything else the Drives window shows of it (6 December 2026). */
    uint64_t first;                     /* its first sector on the drive */
    uint64_t sectors;                   /* of 512 bytes */
    uint32_t table;                     /* DRIVES_TABLE_* */
    uint32_t part_type;                 /* MBR's type byte; 0 on GPT */
    uint8_t  type_guid[16];             /* GPT's PartitionTypeGUID, as on disk */
    uint32_t block_size;                /* the filesystem's block, 0 unknown */
    uint16_t role;                      /* DRIVES_ROLE_*: what it is to Kosmos */
    uint16_t reserved;
    char     label[40];                 /* the filesystem's own label */
    char     detail[48];                /* "journalled, extents", "LUKS2" */
};

/*
 * One entry in a directory listing.
 *
 * A name rather than a whole path, because the caller knows which directory
 * it asked about - and four whole paths would be the entire message where
 * four names leave room for the sizes beside them, which is what a Tracker
 * column needs and what a second request per entry would otherwise cost.
 */
struct drives_entry {
    char     name[DRIVES_NAME_BYTES];
    uint64_t size;                      /* bytes; 0 for a directory */
    uint32_t directory;
    uint32_t reserved;
};

struct drives_request {
    uint32_t op;
    uint32_t offset;            /* which page of a listing */
    uint64_t at;                /* which byte of a read */
    uint32_t length;            /* bytes wanted: up to DRIVES_DATA_MAX in
                                 * the reply, or the region's size */
    uint32_t flags;             /* DRIVES_REGION */

    /* The path under `/Drives`, as the namespace hands it over: the volume's
     * name first, then whatever is inside it. Empty, or `/`, is the list of
     * volumes itself. */
    char     path[DRIVES_PATH_MAX];
};

/* A write or a rename: the request, then the bytes or the new name. */
struct drives_change {
    struct drives_request req;
    char     data[DRIVES_DATA_MAX];
};

struct drives_reply {
    uint32_t error;             /* DRIVES_OK, or why not */
    uint32_t more;              /* another page follows this one */
    uint32_t count;             /* entries or volumes in `u` */
    uint32_t length;            /* bytes of `u.data`, or of the region */

    /* For getattr, and for a read: what the whole thing is. */
    uint64_t size;
    uint32_t directory;
    uint32_t reserved;

    union {
        char                 data[DRIVES_DATA_MAX];
        struct drives_entry  entries[DRIVES_ENTRIES_MAX];
        struct drives_volume volumes[DRIVES_VOLUMES_MAX];
    } u;
};

/*
 * Both must fit in one message, and `MSG_BYTES` is 2048.
 *
 * Checked rather than assumed, for `audioproto.h`'s reason: the counts above
 * are what somebody raises without thinking, and the failure would be a reply
 * silently truncated rather than a build that stops.
 */
/*
 * The volume record's own size, because the namespace steps through a page of
 * them by it (`DRIVES_VOLUME_BYTES` in `init.lua`). That stride was a bare
 * `104` until `id` arrived, and a stride that disagrees with the record is
 * the fault `testing.md` 18.87 is about. And the union stays the size of its
 * data, so eight larger volume records still do not grow the reply.
 */
_Static_assert(sizeof(struct drives_volume) == 256,
               "drives_volume is 256 bytes, and init.lua steps by it");
_Static_assert(sizeof(((struct drives_reply *)0)->u) == DRIVES_DATA_MAX,
               "a page of volumes has to fit inside the reply's data");

_Static_assert(sizeof(struct drives_request) <= 2048,
               "a /Drives request must fit in one message");
_Static_assert(sizeof(struct drives_change) <= 2048,
               "a /Drives change must fit in one message");
_Static_assert(sizeof(struct drives_reply) <= 2048,
               "a /Drives reply must fit in one message - lower "
               "DRIVES_VOLUMES_MAX or DRIVES_ENTRIES_MAX");

#endif /* KOSMOS_DRIVESPROTO_H */

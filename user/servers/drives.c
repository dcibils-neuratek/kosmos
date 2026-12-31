/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * /Drives: every volume on every drive, read only (USB step 6b,
 * `docs/drives.html`).
 *
 * **One server owns the whole prefix.** `drives.html` says `/Drives` is "one
 * folder every program has from the moment it starts", with drives appearing
 * and disappearing inside it while programs run. A mount is an entry in a
 * process's own namespace, made when that process is built, so a volume
 * appearing later would mean editing the namespace of every running program -
 * which nothing can do. A server behind one prefix needs none of that: the
 * matcher routes `/Drives/PHOTOS 2024/Italy` here with the rest of the path
 * intact, exactly as `/Home` is routed to the disk server today.
 *
 * **It writes nothing, and that is structural rather than promised.** init
 * gives this process the USB driver's *read* endpoint and never the write
 * one, so a write is not something this server declines - it is something it
 * cannot express. `drivesproto.h` has no operation for one either.
 *
 * **What it knows about bytes it does not know itself.** `fat_decode.c` says
 * what a FAT volume's sectors mean and `drives_decode.c` says where the
 * volumes are and what they are called; both are pure and are tested on the
 * Mac. What is here is the part that cannot be: asking the USB driver for
 * sectors, and answering messages.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <strings.h>

#include "kosmos.h"
#include "blockproto.h"
#include "drivesproto.h"
#include "drives_decode.h"
#include "fat_decode.h"
#include "exfat_decode.h"
#include "drives_change.h"
#include "clock_epoch.h"
#include "notifyproto.h"
#include "hfsplus_decode.h"
#include "ntfsproto.h"
#include "kfs.h"
#include "progcount.h"
#include "kits/partition/partition.h"
#include "init/say.h"

/* The two halves of the volume list must agree about how long a name is, and
 * they are written down twice because a client has no business including the
 * partition-table reader. */
_Static_assert((unsigned)DRIVES_NAME_BYTES == (unsigned)64u,
               "drivesproto.h and drives_decode.h disagree about a name");

/*
 * `enum drives_fs` travels as a number, so the two orders must match.
 *
 * Written twice on purpose - a client reads `drivesproto.h` and has no
 * business including the partition-table reader - and therefore checked,
 * because a value that drifts would put every volume under the wrong
 * filesystem name with nothing failing to say so.
 */
_Static_assert((unsigned)DRIVES_FS_NONE  == (unsigned)FS_KIND_NONE
               && (unsigned)DRIVES_FS_FAT16 == (unsigned)FS_KIND_FAT16
               && (unsigned)DRIVES_FS_FAT32 == (unsigned)FS_KIND_FAT32
               && (unsigned)DRIVES_FS_KFS   == (unsigned)FS_KIND_KFS
               && (unsigned)DRIVES_FS_OTHER == (unsigned)FS_KIND_OTHER
               && (unsigned)DRIVES_FS_EXFAT == (unsigned)FS_KIND_EXFAT
               && (unsigned)DRIVES_FS_NTFS  == (unsigned)FS_KIND_NTFS
               && (unsigned)DRIVES_FS_BITLOCKER == (unsigned)FS_KIND_BITLOCKER
               && (unsigned)DRIVES_FS_HFSPLUS == (unsigned)FS_KIND_HFSPLUS
               && (unsigned)DRIVES_FS_APFS == (unsigned)FS_KIND_APFS
               && (unsigned)DRIVES_FS_FAT12 == (unsigned)FS_KIND_FAT12
               && (unsigned)DRIVES_FS_EXT2 == (unsigned)FS_KIND_EXT2
               && (unsigned)DRIVES_FS_EXT3 == (unsigned)FS_KIND_EXT3
               && (unsigned)DRIVES_FS_EXT4 == (unsigned)FS_KIND_EXT4
               && (unsigned)DRIVES_FS_HFS == (unsigned)FS_KIND_HFS
               && (unsigned)DRIVES_FS_XFS == (unsigned)FS_KIND_XFS
               && (unsigned)DRIVES_FS_BTRFS == (unsigned)FS_KIND_BTRFS
               && (unsigned)DRIVES_FS_REFS == (unsigned)FS_KIND_REFS
               && (unsigned)DRIVES_FS_F2FS == (unsigned)FS_KIND_F2FS
               && (unsigned)DRIVES_FS_ISO9660 == (unsigned)FS_KIND_ISO9660
               && (unsigned)DRIVES_FS_UDF == (unsigned)FS_KIND_UDF
               && (unsigned)DRIVES_FS_LUKS == (unsigned)FS_KIND_LUKS
               && (unsigned)DRIVES_FS_SWAP == (unsigned)FS_KIND_SWAP
               && (unsigned)DRIVES_FS_JFS == (unsigned)FS_KIND_JFS
               && DRIVES_LABEL_BYTES == sizeof(((struct drives_volume *)0)->label)
               && DRIVES_DETAIL_BYTES == sizeof(((struct drives_volume *)0)->detail),
               "drivesproto.h and drives_decode.h disagree about a "
               "filesystem's number");

/* What a partition is to Kosmos travels as a number too (`role`). */
_Static_assert((unsigned)DRIVES_ROLE_NONE == (unsigned)ROLE_KIND_NONE
               && (unsigned)DRIVES_ROLE_FIRMWARE == (unsigned)ROLE_KIND_FIRMWARE
               && (unsigned)DRIVES_ROLE_MACHINE == (unsigned)ROLE_KIND_MACHINE
               && (unsigned)DRIVES_ROLE_HOME == (unsigned)ROLE_KIND_HOME
               && (unsigned)DRIVES_ROLE_SANDBOXES == (unsigned)ROLE_KIND_SANDBOXES
               && (unsigned)DRIVES_ROLE_MODELS == (unsigned)ROLE_KIND_MODELS
               && (unsigned)DRIVES_ROLE_HELD == (unsigned)ROLE_KIND_HELD
               && (unsigned)DRIVES_ROLE_KOSMOS == (unsigned)ROLE_KIND_KOSMOS,
               "drivesproto.h and drives_decode.h disagree about a role");

#define SECTOR              512u
/* Volumes whose free space and programs are remembered between scans; a
 * volume past these is counted afresh when asked. The list of volumes
 * itself has no limit and grows (`room_for`). */
#define VOLUMES_MOST        16u
#define REGION_PAGES        (BLOCK_TRANSFER_MOST / 4096u)
#define REGION_SECTORS      (BLOCK_TRANSFER_MOST / SECTOR)

/*
 * How long a scan's answer is kept before the drives are looked at again.
 *
 * A listing that rescanned every drive on every message would read a
 * partition table to answer "what is in this directory", and Tracker asks
 * that on every keystroke of a search. A scan that never repeated would never
 * see a stick plugged in. Two seconds is under the time it takes a person to
 * plug something in and look, and over the time a window takes to draw
 * itself.
 */
#define QUIET_SECONDS       2u              /* before a changed stick is put away */
#define NOTHING_CAME        (-7)            /* `kosmos_receive`, at its timeout */
#define RESCAN_TICKS        (2u * 250u)     /* TICK_HZ is 250 */

struct volume {
    char     name[DRIVES_NAME_BYTES];
    enum drives_fs fs;
    uint32_t unit;
    uint32_t partition;
    uint64_t first;             /* its first sector, on the drive */
    uint64_t sectors;
    uint64_t bytes;
    uint64_t free_bytes;
    bool     free_exact;
    bool     readable;          /* whether this server can open it */
    struct fat_volume fat;      /* when `fs` is FAT16, FAT32 or exFAT */
    uint32_t bitmap_cluster;    /* exFAT: its allocation bitmap, from the root */
    uint64_t bitmap_bytes;
    uint32_t id_kind;           /* DRIVES_ID_*, `drivesproto.h` says why */
    uint8_t  id[16];

    /* What the Drives window shows of it beyond its name (6 December). */
    uint32_t table;             /* DRIVES_TABLE_*: what it was found in */
    uint32_t part_type;         /* MBR's type byte */
    uint8_t  type_guid[16];     /* GPT's PartitionTypeGUID, as on disk */
    uint32_t block_size;        /* the filesystem's block or cluster */
    char     label[DRIVES_LABEL_BYTES];     /* the filesystem's own, as written */
    char     detail[DRIVES_DETAIL_BYTES];   /* which kind of its format */
    bool     guarded;           /* refused by the driver as a disk server's */
    enum drives_role role;      /* what it is to Kosmos, `drives_part_role` */
    struct change *change;      /* NULL when it is only read */
};

static long blocks = -1;        /* the USB driver's read endpoint */

/*
 * **The SATA driver's read endpoint**, `/Devices/disks` (`docs/drives.md`,
 * *Internal disks*): the computer's own disks, in the same protocol as a
 * stick's. A unit with DRIVES_UNIT_DISK set is one of these. It refuses a
 * read of any range a disk server guarded - `/Home`'s partition and
 * `/Sandboxes`' - so what Kosmos keeps for itself is not readable here
 * whatever this code does. Every partition is listed, each with its role
 * (`place_role`): the firmware's, Windows' reserved one and Kosmos's own
 * beside a person's (6 December 2026, Diego on the M700: "the drives app
 * still dont recognize my kfs partition"); only a person's opens.
 *
 * Each driver copies into a region of its own, handed it with
 * BLOCK_OP_OPEN, so `region` is whichever the last read used.
 */
static long disks = -1;
static uint8_t *stick_region, *disk_region;
static uint32_t disk_handle;
static long console = -1;
static long writes = -1;        /* the USB driver's write endpoint */
static long notify = -1;
static long devices = -1;       /* for the clock */

/*
 * **The NTFS server, once init has said it is there** (`ntfsproto.h`).
 *
 * Its endpoint arrives in a message rather than at birth, because the
 * server is started from `/Home/System/NTFS/ntfs.elf`, which can be read
 * only once `/Home` is - long after this server is answering. A call blocks
 * until somebody receives, so an endpoint nobody served would stop every
 * program that asked about an NTFS volume; holding none until the server is
 * running is what keeps that from happening. **Taken only from init** -
 * this process's parent, by the kernel's word (`SYS_SENDER`) - because the
 * one who holds this endpoint is the one whose answers every program reads
 * as the stick's.
 */
static long ntfs = -1;
static uint32_t parent_id;      /* init's id, from the process table */
static long region_cap = -1;
static uint8_t *region;         /* where the driver's bytes arrive */
static uint32_t handle;         /* what BLOCK_OP_OPEN answered */

/*
 * **Every volume, in a list that grows** a few at a time and is never
 * given back (6 December 2026). It was sixteen compiled in, and a test
 * stick of sixteen partitions beside a second stick showed the seventeenth
 * volume simply not there - a drive that looks like it lost a partition.
 */
static struct volume *volumes;
static const char **taken_names;  /* the names before the one being named */
static unsigned volume_room;

static bool room_for(unsigned count)
{
    if (count <= volume_room) {
        return true;
    }

    unsigned want = volume_room ? volume_room * 2u : 16u;

    while (want < count) {
        want *= 2u;
    }

    struct volume *more = realloc(volumes, (size_t)want * sizeof(*more));

    if (more == NULL) {
        return false;
    }

    volumes = more;

    const char **names = realloc(taken_names, (size_t)want * sizeof(*names));

    if (names == NULL) {
        return false;
    }

    taken_names = names;
    volume_room = want;
    return true;
}

/*
 * **What each volume has been read** (`.device`, `deviceproto.h`; Disk
 * Monitor's D1). Kept apart from `volumes`, by name, because a rescan
 * (`fresh`) rebuilds that array: a stick that is still there keeps its
 * totals, and one plugged in again under the same name goes on from them.
 * A volume this table has no room for is not counted - it is still read.
 */
static struct {
    char               name[DRIVES_NAME_BYTES];
    struct disk_device d;
    struct progcount   programs;    /* which read it (`.programs`, D2) */
} counted[VOLUMES_MOST];
static unsigned volume_count;
static unsigned long scanned_at;        /* ticks, 0 for never */

static void *zero(void *p, unsigned long n)
{
    uint8_t *b = (uint8_t *)p;

    while (n-- > 0u) {
        *b++ = 0u;
    }

    return p;
}

static void copy(void *to, const void *from, unsigned long n)
{
    uint8_t *d = (uint8_t *)to;
    const uint8_t *s = (const uint8_t *)from;

    while (n-- > 0u) {
        *d++ = *s++;
    }
}

/* A string into a field of `size`, cut to it and always ended. */
static void text_copy(char *to, const char *from, unsigned long size)
{
    unsigned long n = 0;

    while (from != NULL && from[n] != '\0' && n + 1u < size) {
        to[n] = from[n];
        n++;
    }

    to[n] = '\0';
}

static unsigned len_of(const char *s)
{
    unsigned n = 0;

    while (s[n] != '\0') {
        n++;
    }

    return n;
}

/*
 * One request to the USB driver.
 *
 * `pass` is a capability travelling with it, which only `BLOCK_OP_OPEN` uses:
 * the region is created here, sent once, and the driver copies sectors into
 * it. **Control by message, data by shared memory** - a read says which
 * blocks and the bytes arrive in the region, never in the reply.
 */
static bool blocks_ask(long to, uint32_t op, uint32_t unit, uint64_t lba,
                       uint32_t count, long pass, struct block_reply *out)
{
    struct message msg, rep;
    struct block_request *req = (struct block_request *)msg.data;
    const bool disk = (unit & DRIVES_UNIT_DISK) != 0u;

    if (to < 0) {
        return false;
    }

    zero(&msg, sizeof(msg));
    msg.length = sizeof(*req);
    msg.cap_plus_one = (pass >= 0) ? (uint32_t)(pass + 1) : 0u;

    req->op = op;
    req->unit = unit & ~DRIVES_UNIT_DISK;
    req->lba = lba;
    req->count = count;
    req->handle = disk ? disk_handle : handle;

    if (kosmos_call(to, &msg, &rep) != 0) {
        return false;
    }

    if (rep.length < sizeof(struct block_reply)) {
        return false;
    }

    copy(out, rep.data, sizeof(*out));

    return out->error == BLOCK_OK;
}

/* The same, on the endpoint that reads the unit. */
static bool blocks_call(uint32_t op, uint32_t unit, uint64_t lba,
                        uint32_t count, long pass, struct block_reply *out)
{
    return blocks_ask((unit & DRIVES_UNIT_DISK) != 0u ? disks : blocks,
                      op, unit, lba, count, pass, out);
}

/* How many unit numbers a driver has given out - the USB driver's, or with
 * `base` DRIVES_UNIT_DISK the SATA driver's. A walk goes up to this and
 * steps over the gaps sticks that have left make (`blockproto.h`). */
static unsigned units(uint32_t base)
{
    struct block_reply rep;

    zero(&rep, sizeof(rep));

    /*
     * **The answer is read whether or not the call succeeded, and that is
     * why `rep` is cleared first.** An INFO about unit 0 fails on a machine
     * whose first stick has been pulled, and `count` is still the number of
     * units given out - `blockproto.h` says so. Both branches therefore read
     * the field, and the first version of this returned it from a `rep` that
     * a failed call had never filled: stack garbage as a unit count, which
     * scans nothing or loops over billions, and compiles perfectly.
     */
    (void)blocks_call(BLOCK_OP_INFO, base, 0u, 0u, -1, &rep);

    return rep.count;
}

/* `count` sectors from `lba` of `unit`, into the region. */
/* Whether the last read was refused as `/Home`'s (keyring K7). */
static bool last_guarded;

static bool read_sectors(uint32_t unit, uint64_t lba, uint32_t count)
{
    struct block_reply rep;
    bool ok;

    last_guarded = false;
    region = (unit & DRIVES_UNIT_DISK) ? disk_region : stick_region;

    if (region == NULL || count == 0u || count > REGION_SECTORS) {
        return false;
    }

    zero(&rep, sizeof(rep));
    ok = blocks_call(BLOCK_OP_READ, unit, lba, count, -1, &rep);
    last_guarded = !ok && rep.error == BLOCK_ERR_GUARDED;
    return ok;
}

/* `struct change_drive`'s four: how `drives_change.c` reaches a stick. */
static bool drive_read(uint32_t unit, uint64_t lba, uint32_t count, uint8_t *to)
{
    while (count > 0u) {
        uint32_t n = count < REGION_SECTORS ? count : REGION_SECTORS;

        if (!read_sectors(unit, lba, n)) {
            return false;
        }

        memcpy(to, region, (size_t)n * SECTOR);
        to += (size_t)n * SECTOR;
        lba += n;
        count -= n;
    }

    return true;
}

static bool drive_write(uint32_t unit, uint64_t lba, uint32_t count, const uint8_t *from)
{
    if ((unit & DRIVES_UNIT_DISK) != 0u) {
        return false;
    }

    while (count > 0u) {
        uint32_t n = count < REGION_SECTORS ? count : REGION_SECTORS;
        struct block_reply rep;

        memcpy(stick_region, from, (size_t)n * SECTOR);

        if (!blocks_ask(writes, BLOCK_OP_WRITE, unit, lba, n, -1, &rep)) {
            return false;
        }

        from += (size_t)n * SECTOR;
        lba += n;
        count -= n;
    }

    return true;
}

/* A stick that has no command for it has nothing held back. */
static bool drive_flush(uint32_t unit)
{
    struct block_reply rep;

    zero(&rep, sizeof(rep));
    return blocks_ask(writes, BLOCK_OP_FLUSH, unit, 0u, 0u, -1, &rep)
        || rep.error == BLOCK_ERR_NO_FLUSH;
}

static uint64_t drive_epoch(void)
{
    return clock_epoch(devices);
}

static const struct change_drive change_drive = {
    drive_read, drive_write, drive_flush, drive_epoch,
};

/*
 * **A question for the NTFS server** (`ntfsproto.h`): `req` about the
 * volume `v`, its path already the volume's own, with `pass` - a caller's
 * region, or -1 - granted along with it. The reply is the server's, whole,
 * into `out`. False when there is no server or it has gone, which forgets
 * it: an NTFS volume is then listed and not opened, as with no server at
 * all, until init attaches another.
 */
static bool ntfs_ask(const struct volume *v, const struct drives_request *req,
                     long pass, struct message *out)
{
    struct message msg;
    struct ntfs_request *r = (struct ntfs_request *)msg.data;

    if (ntfs < 0) {
        return false;
    }

    zero(&msg, sizeof(msg));
    msg.length = sizeof(*r);
    msg.cap_plus_one = (pass >= 0) ? (uint32_t)(pass + 1) : 0u;
    r->unit = v->unit;
    r->first = v->first;
    r->sectors = v->sectors;
    copy(&r->req, req, sizeof(*req));

    if (kosmos_call(ntfs, &msg, out) != 0 || out->length < sizeof(struct drives_reply)) {
        say(console, "drives: the NTFS server stopped; NTFS volumes show but "
                     "don't open\n");
        (void)kosmos_cap_drop(ntfs);
        ntfs = -1;
        scanned_at = 0u;
        return false;
    }

    return true;
}

/* An NTFS volume's label and free space, which only the filesystem knows:
 * true when the NTFS server could open it. */
static bool ntfs_facts(struct volume *v)
{
    struct drives_request req;
    struct message rep;
    struct drives_reply *r = (struct drives_reply *)rep.data;
    struct ntfs_facts facts;

    zero(&req, sizeof(req));
    req.op = NTFS_OP_FACTS;

    if (!ntfs_ask(v, &req, -1, &rep) || r->error != DRIVES_OK
        || r->length < sizeof(facts)) {
        return false;
    }

    copy(&facts, r->u.data, sizeof(facts));
    facts.label[DRIVES_NAME_BYTES - 1u] = '\0';
    drives_label_name(v->name, sizeof(v->name), facts.label);
    text_copy(v->label, facts.label, sizeof(v->label));
    v->free_bytes = facts.free_bytes;
    v->free_exact = true;
    return true;
}

/*
 * The partitions on one drive, from whichever table it has.
 *
 * GPT first, because a GPT drive also carries an MBR - the protective one -
 * and reading that as the real table would offer the whole drive as a single
 * volume beside its actual partitions. `drives_decode.c` refuses that, and
 * this is the other half of the same care.
 */
static unsigned partitions_of(uint32_t unit, uint64_t drive_blocks,
                              struct drives_part *out, unsigned most)
{
    unsigned found = 0;

    if (!read_sectors(unit, 0u, 1u)) {
        return 0;
    }

    if (mbr_is_protective(region, SECTOR)) {
        struct part_header h;
        uint64_t bytes;
        unsigned need;

        /*
         * The header held to the specification by the Partition Kit. The
         * drive's size is not handed to it: a stick image written to a
         * larger stick keeps its backup where the image ended, and is read.
         * An array larger than one transfer is refused whole rather than
         * half read.
         */
        if (!read_sectors(unit, 1u, 1u)
            || part_header_check(region, SECTOR, 1u, 0u, &h) != PART_OK) {
            return 0;
        }

        bytes = part_array_bytes(&h);

        if (bytes > BLOCK_TRANSFER_MOST) {
            return 0;
        }

        need = (unsigned)((bytes + SECTOR - 1u) / SECTOR);

        if (need == 0u || need > REGION_SECTORS
            || !read_sectors(unit, h.array_lba, need)) {
            return 0;
        }

        found = gpt_partitions(region, need * SECTOR, h.entry_size, h.slots,
                               out, most);
    } else {
        found = mbr_partitions(region, SECTOR, out, most);
    }

    /*
     * A partition the drive is not big enough to hold is not one.
     *
     * `fat_decode.h` draws this line deliberately - "whether `total_sectors`
     * fits the partition it was found in is the caller's to check, since only
     * the caller knows the partition" - and the same applies one level up:
     * only here is the drive's size known.
     */
    {
        unsigned i, kept = 0;

        for (i = 0; i < found; i++) {
            if (out[i].first < drive_blocks
                && out[i].sectors <= drive_blocks - out[i].first) {
                out[kept++] = out[i];
            }
        }

        found = kept;
    }

    return found;
}

/* How many clusters a FAT volume has free, counted out of its table. FAT16
 * only: FAT32's table is megabytes and its hint is used instead. */
static bool fat16_free(struct volume *v, uint32_t *out)
{
    uint32_t counted = 0, cluster = 2u;
    uint32_t last = v->fat.clusters + 1u;

    while (cluster <= last) {
        uint32_t sector, offset, run, i;

        if (!fat_entry_place(&v->fat, cluster, &sector, &offset)) {
            return false;
        }

        /* Whole sectors at a time, from wherever this cluster's entry is. */
        run = REGION_SECTORS;

        if (!read_sectors(v->unit, v->first + sector, run)) {
            run = 1u;

            if (!read_sectors(v->unit, v->first + sector, run)) {
                return false;
            }
        }

        for (i = offset; i + 1u < run * SECTOR && cluster <= last; i += 2u) {
            uint32_t next = 0;

            if (fat_link_at(&v->fat, region + i, &next) == FAT_LINK_FREE) {
                counted++;
            }

            cluster++;
        }
    }

    *out = counted;
    return true;
}

static bool exfat_used(struct volume *v, uint32_t *out);

/* What a volume's free space is, by whichever route its filesystem allows. */
/*
 * **HFS+, read here** (`docs/hfsplus.md`, `hfsplus_decode.h`): one volume
 * mounted at a time - the last one asked about - over a reader that turns
 * the decoder's byte ranges into sector reads through the region. Mounting
 * is three small reads, so another volume's request costs little.
 *
 * Its pieces below 64 KB - B-tree nodes, the header - go through 16 blocks
 * of 64 KB kept here, least recent out, as the NTFS server keeps its own
 * (`docs/drives.md`, *The device*): a path's walk reads the same few
 * catalog nodes over and over. A file's bytes in longer runs go straight
 * from the region to where they are wanted.
 */
#define HFS_BLOCK           65536u
#define HFS_BLOCKS          16u

struct hfs_block {
    uint32_t unit;
    uint64_t first;             /* the block's first sector, on the drive */
    unsigned long used;         /* when last used, for least recent out */
    bool     held;
    uint8_t  bytes[HFS_BLOCK];
};

/*
 * The blocks and the two node buffers are mapped at the first HFS+ volume,
 * never static: every application's image links this server's code, so a
 * megabyte of arrays here was a megabyte more in each of them - and Super
 * Nintendo's image stopped fitting (`testing.md` 18.1188).
 */
static struct hfs_block *hfs_blocks;

static unsigned long hfs_clock;
static struct hfsplus_mount hfs_m;
static struct volume *hfs_on;   /* which volume `hfs_m` is, or NULL */
static uint32_t hfs_on_unit;
static uint64_t hfs_on_first;
static uint8_t *hfs_cat_node, *hfs_ext_node;

/* Bytes straight from the drive, `offset` from the volume's first sector. */
static bool hfs_read_direct(const struct volume *v, uint64_t offset, unsigned bytes,
                            uint8_t *to)
{
    while (bytes > 0u) {
        uint64_t lba = v->first + offset / SECTOR;
        unsigned inside = (unsigned)(offset % SECTOR);
        uint64_t sectors = ((uint64_t)inside + bytes + SECTOR - 1u) / SECTOR;
        unsigned chunk;

        if (sectors > REGION_SECTORS) {
            sectors = REGION_SECTORS;
        }

        chunk = (unsigned)(sectors * SECTOR) - inside;

        if (chunk > bytes) {
            chunk = bytes;
        }

        if (!read_sectors(v->unit, lba, (uint32_t)sectors)) {
            return false;
        }

        copy(to, region + inside, chunk);
        to += chunk;
        offset += chunk;
        bytes -= chunk;
    }

    return true;
}

static struct disk_device *counts_for(const struct volume *v);

static bool hfs_read(void *ctx, uint64_t offset, unsigned bytes, uint8_t *to)
{
    const struct volume *v = ctx;

    if (offset + bytes > v->sectors * SECTOR) {
        return false;                   /* past the partition's end */
    }

    if (bytes >= HFS_BLOCK) {
        struct disk_device *d = counts_for(v);

        if (d != NULL) {
            d->reads++;
        }

        return hfs_read_direct(v, offset, bytes, to);
    }

    while (bytes > 0u) {
        uint64_t base = offset - offset % HFS_BLOCK;
        uint64_t first = v->first + base / SECTOR;
        unsigned inside = (unsigned)(offset - base), chunk = HFS_BLOCK - inside, i, pick = 0;

        if (chunk > bytes) {
            chunk = bytes;
        }

        for (i = 0; i < HFS_BLOCKS; i++) {
            if (hfs_blocks[i].held && hfs_blocks[i].unit == v->unit
                && hfs_blocks[i].first == first) {
                break;
            }

            if (!hfs_blocks[i].held || hfs_blocks[i].used < hfs_blocks[pick].used) {
                pick = i;
            }
        }

        if (i == HFS_BLOCKS) {
            /* The last block of a partition may be short of 64 KB. */
            uint64_t left = v->sectors * SECTOR - base;
            unsigned want = left < HFS_BLOCK ? (unsigned)left : HFS_BLOCK;

            i = pick;
            hfs_blocks[i].held = false;

            if (!hfs_read_direct(v, base, want, hfs_blocks[i].bytes)) {
                return false;
            }

            hfs_blocks[i].held = true;
            hfs_blocks[i].unit = v->unit;
            hfs_blocks[i].first = first;
        }

        hfs_blocks[i].used = ++hfs_clock;
        copy(to, hfs_blocks[i].bytes + inside, chunk);
        to += chunk;
        offset += chunk;
        bytes -= chunk;
    }

    return true;
}

/* The volume mounted, or false when it is not HFS+ this can read. */
static bool hfs_mount(struct volume *v)
{
    const char *why = NULL;

    if (hfs_on == v && hfs_on_unit == v->unit && hfs_on_first == v->first) {
        return true;
    }

    hfs_on = NULL;

    if (hfs_blocks == NULL) {
        unsigned long bytes = sizeof(struct hfs_block) * HFS_BLOCKS
                            + 2ul * HFSPLUS_NODE_MOST;
        long cap = kosmos_mem_create((bytes + 4095ul) / 4096ul);
        long at = cap < 0 ? -1 : kosmos_mem_map(cap);

        if (at < 0) {
            say(console, "drives: HFS+ not mounted: no memory for its blocks\n");
            return false;
        }

        hfs_blocks = (struct hfs_block *)(uintptr_t)at;
        hfs_cat_node = (uint8_t *)(hfs_blocks + HFS_BLOCKS);
        hfs_ext_node = hfs_cat_node + HFSPLUS_NODE_MOST;
    }

    if (!hfsplus_mount(&hfs_m, hfs_read, v, hfs_cat_node, hfs_ext_node, &why)) {
        char line[160];
        unsigned n;

        text_copy(line, "drives: HFS+ not mounted: ", sizeof(line));
        n = (unsigned)strlen(line);
        text_copy(line + n, why ? why : "?", sizeof(line) - n - 2u);
        n = (unsigned)strlen(line);
        line[n] = '\n';
        line[n + 1u] = '\0';
        say(console, line);
        return false;
    }

    hfs_on = v;
    hfs_on_unit = v->unit;
    hfs_on_first = v->first;
    return true;
}

static void measure_free(struct volume *v)
{
    /* NTFS's was counted by the NTFS server, from $Bitmap, when it was
     * asked the volume's facts (`ntfs_facts`). */
    if (v->fs == FS_KIND_NTFS) {
        return;
    }

    v->free_bytes = 0;
    v->free_exact = false;

    /* HFS+ counts its own free blocks in the volume header. */
    if (v->fs == FS_KIND_HFSPLUS && v->readable && hfs_mount(v)) {
        v->free_bytes = (uint64_t)hfs_m.vol.free_blocks * hfs_m.vol.block_size;
        v->free_exact = true;
        return;
    }

    if (v->fs == FS_KIND_KFS) {
        const uint64_t per = (uint64_t)KFS_BLOCK * 8u;   /* blocks a bitmap block maps */
        struct kfs_super sb;
        uint64_t free = 0;
        uint32_t block;

        /* kfs's block is 4096 and a sector is 512, so block N is sector 8N.
         * The superblock and the bitmap read as `kfs.c` reads them, which is
         * the format's one reading (`docs/diskfs.md` step 4). */
        if (!read_sectors(v->unit, v->first, KFS_BLOCK / SECTOR)
            || kfs_super_decode(region, KFS_BLOCK, &sb) != KFS_OK) {
            return;
        }

        for (block = 0; block < sb.bitmap_blocks
                        && (uint64_t)block * per < sb.blocks; block++) {
            uint64_t left = sb.blocks - (uint64_t)block * per;

            if (!read_sectors(v->unit,
                              v->first + (uint64_t)(sb.bitmap_at + block)
                              * (KFS_BLOCK / SECTOR),
                              KFS_BLOCK / SECTOR)) {
                return;
            }

            free += kfs_bitmap_free(region, left < per ? left : per);
        }

        v->free_bytes = free * KFS_BLOCK;
        v->free_exact = true;
        return;
    }

    if (v->fs == FS_KIND_FAT32) {
        struct fat_fsinfo info;
        uint32_t where;

        if (!read_sectors(v->unit, v->first, 1u)) {
            return;
        }

        where = fat_fsinfo_sector(region, SECTOR, &v->fat);

        if (where != 0u && read_sectors(v->unit, v->first + where, 1u)
            && fat_fsinfo_from(region, SECTOR, &info) && info.free_known
            && info.free_clusters <= v->fat.clusters) {
            v->free_bytes = (uint64_t)info.free_clusters * v->fat.cluster_bytes;
            v->free_exact = false;      /* a hint, and it says so */
        }

        return;
    }

    if (v->fs == FS_KIND_EXFAT) {
        uint32_t used = 0;

        if (exfat_used(v, &used)) {
            v->free_bytes = (uint64_t)(v->fat.clusters - used) * v->fat.cluster_bytes;
            v->free_exact = true;
        }

        return;
    }

    if (v->fs == FS_KIND_FAT16) {
        uint32_t free = 0;

        if (fat16_free(v, &free)) {
            v->free_bytes = (uint64_t)free * v->fat.cluster_bytes;
            v->free_exact = true;
        }
    }
}

static bool exfat_root_facts(struct volume *v, char *label);
static bool ntfs_facts(struct volume *v);

/* What filesystem a partition holds, and its label if it has one. */
static bool identify(struct volume *v)
{
    struct fat_volume fat;
    struct kfs_super sb;
    const char *why = NULL;

    if (!read_sectors(v->unit, v->first, 1u)) {
        /*
         * **Refused as `/Home`'s** (keyring K7): the partition the disk
         * server keeps from every program, so a Kosmos volume, listed and
         * not opened here - its GUID says which, and `drivelist` calls it
         * Home - rather than dropped, which read as a drive with a
         * partition missing.
         */
        if (last_guarded) {
            v->fs = FS_KIND_KFS;
            v->readable = false;
            v->guarded = true;
            drives_label_name(v->name, sizeof(v->name), "");
            return true;
        }

        return false;
    }

    if (!fat_volume_from(region, SECTOR, &fat, &why) && fat.kind == FAT_12) {
        /* FAT12, which `fat_decode.c` names and refuses: a floppy's. Its
         * label is BS_VolLab at 43, where FAT16 keeps it. */
        v->fs = FS_KIND_FAT12;
        v->readable = false;
        v->block_size = fat.cluster_bytes;

        if (region[38] == 0x29u) {
            drives_label_copy(v->label, sizeof(v->label), region + 43, 11);
        }

        drives_label_name(v->name, sizeof(v->name), v->label);
        return true;
    }

    if (fat_volume_from(region, SECTOR, &fat, &why)) {
        if (fat.kind == FAT_16 || fat.kind == FAT_32) {
            v->fat = fat;
            v->fs = (fat.kind == FAT_16) ? FS_KIND_FAT16 : FS_KIND_FAT32;
            v->readable = true;

            if (fat.has_serial) {
                unsigned b;

                v->id_kind = DRIVES_ID_FAT;

                for (b = 0; b < 16u; b++) {
                    v->id[b] = 0u;
                }

                v->id[0] = (uint8_t)(fat.serial);
                v->id[1] = (uint8_t)(fat.serial >> 8);
                v->id[2] = (uint8_t)(fat.serial >> 16);
                v->id[3] = (uint8_t)(fat.serial >> 24);
            }

            v->block_size = fat.cluster_bytes;
            text_copy(v->label, fat.label, sizeof(v->label));
            drives_label_name(v->name, sizeof(v->name), fat.label);
            return true;
        }
    }

    /*
     * **exFAT** (USB step 6f, `exfat_decode.c`): its main boot sector, then
     * its root directory for what FAT keeps in the boot sector - the label -
     * and what FAT keeps in the table - where the free clusters are.
     */
    if (exfat_volume_from(region, SECTOR, &fat, &why)) {
        char label[DRIVES_NAME_BYTES];

        v->fs = FS_KIND_EXFAT;
        v->fat = fat;

        /* A sector of 4096 on a drive of 512 is a volume copied from another
         * drive, and every offset here would be eight times wrong. */
        v->readable = fat.bytes_per_sector == SECTOR && exfat_root_facts(v, label);

        if (!v->readable) {
            label[0] = '\0';
        }

        v->id_kind = DRIVES_ID_FAT;

        for (unsigned b = 0; b < 16u; b++) {
            v->id[b] = 0u;
        }

        v->id[0] = (uint8_t)(fat.serial);
        v->id[1] = (uint8_t)(fat.serial >> 8);
        v->id[2] = (uint8_t)(fat.serial >> 16);
        v->id[3] = (uint8_t)(fat.serial >> 24);

        v->block_size = fat.cluster_bytes;
        text_copy(v->label, label, sizeof(v->label));
        drives_label_name(v->name, sizeof(v->name), label);
        return true;
    }

    /*
     * **NTFS** (`ntfsproto.h`): its boot sector says so at byte 3, and its
     * 64-bit serial is at 0x48. Everything else - its label, how full it is
     * - is in the filesystem's own files, so the NTFS server is asked, if
     * there is one. Without it the volume is listed as NTFS and not opened,
     * as it was before there was a server to ask.
     *
     * **BitLocker** writes "-FVE-FS-" where NTFS writes its name, over a
     * volume whose contents are ciphertext: listed, so the drive does not
     * look like it is missing a partition, and never opened.
     */
    if (memcmp(region + 3, "NTFS    ", 8) == 0) {
        unsigned b;

        v->fs = FS_KIND_NTFS;
        v->id_kind = DRIVES_ID_NTFS;

        /* BPB_BytsPerSec at 11 and BPB_SecPerClus at 13, as FAT has them;
         * a byte above 0x80 there is a negative power of two, for clusters
         * over 64 KB, which this leaves unsaid. */
        if (region[13] != 0u && region[13] <= 0x80u) {
            v->block_size = (uint32_t)(region[11] | region[12] << 8) * region[13];
        }

        for (b = 0; b < 16u; b++) {
            v->id[b] = b < 8u ? region[0x48 + b] : 0u;
        }

        v->readable = ntfs_facts(v);

        if (!v->readable) {
            drives_label_name(v->name, sizeof(v->name), "");
        }

        return true;
    }

    if (memcmp(region + 3, "-FVE-FS-", 8) == 0) {
        v->fs = FS_KIND_BITLOCKER;
        v->readable = false;
        text_copy(v->detail, "encrypted", sizeof(v->detail));
        drives_label_name(v->name, sizeof(v->name), "");
        return true;
    }

    /* kfs keeps its superblock in block 0, which is eight sectors. */
    if (read_sectors(v->unit, v->first, KFS_BLOCK / SECTOR)
        && kfs_super_decode(region, KFS_BLOCK, &sb) == KFS_OK) {
        v->fs = FS_KIND_KFS;
        v->block_size = sb.block_size;

        /*
         * **Listed, and not yet opened.** Its contents come through `/Home`,
         * where they already are, from the disk server - which reads them
         * with `kfs.c` too, now that the format is C (`docs/diskfs.md`).
         * Opening another Kosmos volume here is a piece of work of its own.
         */
        v->readable = false;
        drives_label_name(v->name, sizeof(v->name), "");
        return true;
    }

    /*
     * **Every other common format** (`drives_probe`): named, with its label,
     * its block size and which kind of its format it is, and not opened -
     * the readers come one format at a time.
     */
    {
        static uint8_t probe[DRIVES_PROBE_COUNT][SECTOR];
        const uint8_t *at[DRIVES_PROBE_COUNT];
        struct drives_facts facts;
        unsigned i;

        for (i = 0; i < DRIVES_PROBE_COUNT; i++) {
            at[i] = NULL;

            if (drives_probe_at[i] < v->sectors
                && read_sectors(v->unit, v->first + drives_probe_at[i], 1u)) {
                copy((char *)probe[i], (const char *)region, SECTOR);
                at[i] = probe[i];
            }
        }

        if (drives_probe(at, &facts)) {
            v->fs = facts.fs;
            v->readable = false;

            /* HFS+ is read here (`docs/hfsplus.md`); the rest are named. */
            if (facts.fs == FS_KIND_HFSPLUS) {
                unsigned b;

                /* A slot, or a unit, may have been reused by another drive. */
                hfs_on = NULL;

                for (b = 0; hfs_blocks != NULL && b < HFS_BLOCKS; b++) {
                    if (hfs_blocks[b].unit == v->unit) {
                        hfs_blocks[b].held = false;
                    }
                }

                v->readable = hfs_mount(v);

                /* Its name is the root folder's, in the catalog: the
                 * volume header has none to probe. */
                if (v->readable) {
                    char name[DRIVES_LABEL_BYTES];

                    if (hfsplus_volume_name(&hfs_m, name, sizeof(name)) && name[0] != '\0') {
                        text_copy(facts.label, name, sizeof(facts.label));
                    }
                }

                if (v->readable && !hfs_m.vol.clean) {
                    text_copy(facts.detail, "not ejected cleanly", sizeof(facts.detail));
                }
            }
            v->block_size = facts.block_size;
            text_copy(v->label, facts.label, sizeof(v->label));
            text_copy(v->detail, facts.detail, sizeof(v->detail));

            if (facts.has_uuid) {
                v->id_kind = DRIVES_ID_UUID;

                for (i = 0; i < 16u; i++) {
                    v->id[i] = facts.uuid[i];
                }
            }

            drives_label_name(v->name, sizeof(v->name), facts.label);
            return true;
        }
    }

    /* Something is there and nothing here knows it. Shown rather
     * than hidden - a drive with a partition missing looks
     * broken, and "unknown" is a fact about this system rather than the
     * drive. */
    v->fs = FS_KIND_OTHER;
    v->readable = false;
    drives_label_name(v->name, sizeof(v->name), "");

    return true;
}

/*
 * **The boot words that name Kosmos's own partitions**, read once: the
 * same `opt/kosmos/home`, `opt/kosmos/sandboxes` and `opt/kosmos/models`
 * each disk server reads to choose the partition it serves (`diskfs.c`).
 *
 * Read here, rather than asked of the disk servers, for two reasons. This
 * process would need an endpoint to `/Home` and `/Sandboxes` to ask - the
 * authority to read every file there - for a fact the machine was started
 * with. And the word is the disk server's own reason for serving what it
 * serves, so the two cannot disagree; the guard (`last_guarded`) says the
 * same thing once the server has started, and is kept as the fact that
 * nothing here can read the partition whatever this code believes.
 */
static char word_home[40], word_sandboxes[40], word_models[40];

static void read_word(const char *name, char *out, unsigned long size)
{
    long n = kosmos_boot_option(name, out, size - 1u);

    out[(n > 0 && n < (long)size) ? n : 0] = '\0';
}

static void read_words(void)
{
    read_word("opt/kosmos/home", word_home, sizeof(word_home));
    read_word("opt/kosmos/sandboxes", word_sandboxes, sizeof(word_sandboxes));
    read_word("opt/kosmos/models", word_models, sizeof(word_models));
}

/*
 * **What a volume is to Kosmos, and its name when it has none of its own**
 * (`drivesproto.h`, DRIVES_ROLE_*). A kfs partition is named for what it is
 * whatever its label - "Kosmos Home", "Kosmos disk" - and never readable: it
 * is `diskfs`'s, and a second reader beside a writer would read a volume
 * changing under it. The firmware's and Windows' reserved partition take a
 * name only when their filesystem has none, so Windows' own volume keeps
 * "Untitled" rather than moving to "Untitled 3" behind them.
 */
static void place_role(struct volume *v, const struct drives_part *p, bool internal)
{
    const bool kfs = v->fs == FS_KIND_KFS;
    const char *name;

    v->role = drives_part_role(p, internal, kfs, v->guarded, word_home,
                               word_sandboxes, word_models);
    name = drives_role_name(v->role, p);

    if (kfs || v->role == ROLE_KIND_HOME || v->role == ROLE_KIND_SANDBOXES
        || v->role == ROLE_KIND_MODELS || v->role == ROLE_KIND_HELD) {
        v->readable = false;
    }

    if (name != NULL && (kfs || v->label[0] == '\0')) {
        drives_label_name(v->name, sizeof(v->name), name);
    }
}

/* Every volume on every drive, named. */
/* The sticks a person ejected, by unit. A stick plugged in again is a new
 * unit, so none of these comes back. */
static uint32_t *ejected;
static unsigned ejected_count;

static bool is_ejected(uint32_t unit)
{
    for (unsigned i = 0; i < ejected_count; i++) {
        if (ejected[i] == unit) {
            return true;
        }
    }

    return false;
}

/* Tells a person that `v` came without having been ejected. */
static void tell_pulled(const struct volume *v)
{
    struct message out, back;
    struct notify_request *req = (struct notify_request *)(void *)out.data;

    if (notify < 0) {
        return;
    }

    zero(&out, sizeof(out));
    out.length = (uint32_t)sizeof(*req);
    req->op = NOTIFY_OP_POST;
    text_copy(req->title, v->name, sizeof(req->title) - 27u);
    strcat(req->title, " unplugged without Eject");
    text_copy(req->body, "The last file you copied to it may be incomplete. The "
                         "other files did not change.", sizeof(req->body));
    (void)kosmos_call(notify, &out, &back);
}

static void show_free(struct volume *v)
{
    uint32_t free = change_free(v->change);

    if (free != 0xFFFFFFFFu) {
        v->free_bytes = (uint64_t)free * v->fat.cluster_bytes;
    }
}

/* Gives a FAT or exFAT volume on a stick what it takes to be changed. */
static void make_writable(struct volume *v)
{
    const bool known = v->free_exact || v->free_bytes != 0u;

    if ((v->unit & DRIVES_UNIT_DISK) != 0u || writes < 0 || v->guarded || !v->readable
        || v->role != ROLE_KIND_NONE
        || (v->fs != FS_KIND_FAT16 && v->fs != FS_KIND_FAT32 && v->fs != FS_KIND_EXFAT)) {
        return;
    }

    v->change = change_found(v->unit, v->first, &v->fat,
                             known ? (uint32_t)(v->free_bytes / v->fat.cluster_bytes)
                                   : 0xFFFFFFFFu);

    if (v->change == NULL) {
        return;
    }

    show_free(v);

    if (v->change->was_pulled && !v->change->told) {
        v->change->told = true;
        tell_pulled(v);
    }
}

static void scan_source(uint32_t base)
{
    const bool internal = base == DRIVES_UNIT_DISK;
    unsigned u, total = units(base);

    for (u = base; u < base + total; u++) {
        struct block_reply info;
        struct drives_part parts[DRIVES_PARTS_MAX];
        unsigned n, i;

        if (is_ejected(u) || !blocks_call(BLOCK_OP_INFO, u, 0u, 0u, -1, &info)) {
            continue;           /* a unit that has left */
        }

        if (info.block_size != SECTOR) {
            continue;
        }

        n = partitions_of(u, info.blocks, parts, DRIVES_PARTS_MAX);

        /*
         * A drive with no partition table at all can still be a volume -
         * mtools makes them and `tools/test_fat.py` tests them, and a stick
         * formatted by a camera often is one.
         */
        if (n == 0u && internal) {
            continue;           /* a computer's own disk with no table is nobody's files */
        }

        const uint32_t table = (n == 0u) ? DRIVES_TABLE_NONE
                             : parts[0].gpt ? DRIVES_TABLE_GPT : DRIVES_TABLE_MBR;

        if (n == 0u) {
            parts[0].first = 0u;
            parts[0].sectors = info.blocks;
            parts[0].type = 0u;
            parts[0].gpt = false;
            parts[0].has_guid = false;
            n = 1u;
        }

        for (i = 0; i < n && room_for(volume_count + 1u); i++) {
            struct volume *v = &volumes[volume_count];
            const char **taken = taken_names;
            unsigned k;

            zero(v, sizeof(*v));
            v->unit = u;
            v->partition = i;
            v->first = parts[i].first;
            v->sectors = parts[i].sectors;
            v->bytes = parts[i].sectors * SECTOR;
            v->table = table;
            v->part_type = parts[i].type;

            for (k = 0; k < 16u; k++) {
                v->type_guid[k] = parts[i].gpt ? parts[i].type_guid[k] : 0u;
            }

            /* The partition's GUID first; a FAT serial replaces it in
             * `identify`, because that one belongs to the filesystem. */
            if (parts[i].has_guid) {
                v->id_kind = DRIVES_ID_GPT;

                for (k = 0; k < 16u; k++) {
                    v->id[k] = parts[i].guid[k];
                }
            }

            if (!identify(v)) {
                continue;
            }

            place_role(v, &parts[i], internal);

            /* Numbered against what is already listed, in arrival order -
             * Diego's answer of 16 September. */
            for (k = 0; k < volume_count; k++) {
                taken[k] = volumes[k].name;
            }

            drives_unique_name(v->name, sizeof(v->name), taken, volume_count);
            measure_free(v);
            make_writable(v);
            volume_count++;
        }
    }
}

/* Every volume on every drive, named: the sticks first, then the computer's
 * own disks, so a stick keeps the name it had before there were any. */
static void scan(void)
{
    volume_count = 0;
    scan_source(0u);
    scan_source(DRIVES_UNIT_DISK);
    change_forget();
    scanned_at = kosmos_ticks();
}

/* Scanned again when the answer is old enough to be worth doubting. */
static void fresh(void)
{
    unsigned long now = kosmos_ticks();

    if (scanned_at == 0u || now - scanned_at > RESCAN_TICKS) {
        scan();
    }
}

static void reply_with(uint64_t to, const struct drives_reply *rep)
{
    struct message out;

    zero(&out, sizeof(out));
    out.length = sizeof(*rep);
    copy(out.data, rep, sizeof(*rep));

    (void)kosmos_reply(to, &out);
}

static void fail(uint64_t to, uint32_t code)
{
    struct drives_reply rep;

    zero(&rep, sizeof(rep));
    rep.error = code;
    reply_with(to, &rep);
}

/*
 * The volume a path names, and what is left of the path after it.
 *
 * `/PHOTOS 2024/Italy/x.jpg` is the volume `PHOTOS 2024` and `Italy/x.jpg`.
 *
 * **`named` is what tells the two kinds of NULL apart**, and leaving it out
 * was a real bug: `/Drives/nonesuch` also ends with `rest` empty, so a path
 * naming a volume that is not there was answered with the list of volumes,
 * as though the caller had asked for `/Drives`. `n` is the difference and
 * this function is the only place that has it - zero means the root was
 * asked for, anything else means a name was given and did not match.
 */
static struct volume *volume_for(const char *path, const char **rest,
                                 bool *named)
{
    unsigned i, n = 0;
    const char *at = path;

    while (*at == '/') {
        at++;
    }

    while (at[n] != '\0' && at[n] != '/') {
        n++;
    }

    *rest = at + n;

    while (**rest == '/') {
        (*rest)++;
    }

    if (named != NULL) {
        *named = n > 0u;
    }

    if (n == 0u) {
        return NULL;
    }

    /* Whatever its case (`roadmap.md` 6s), as the names inside a FAT
     * volume already are - and as `drives_unique_name` numbers two drives
     * that differ only in case apart, so one cannot hide the other. */
    for (i = 0; i < volume_count; i++) {
        if (len_of(volumes[i].name) == n
            && strncasecmp(volumes[i].name, at, n) == 0) {
            return &volumes[i];
        }
    }

    return NULL;
}

static struct disk_device *counts_for(const struct volume *v);

/* A volume's programs: the row beside its totals. */
static struct progcount *programs_for(const struct volume *v)
{
    struct disk_device *d = counts_for(v);

    for (unsigned i = 0; d != NULL && i < VOLUMES_MOST; i++) {
        if (&counted[i].d == d) {
            return &counted[i].programs;
        }
    }

    return NULL;
}

/* A volume's totals, its row made the first time it is read. */
static struct disk_device *counts_for(const struct volume *v)
{
    unsigned i;

    for (i = 0; i < VOLUMES_MOST; i++) {
        if (counted[i].name[0] != '\0' && strcasecmp(counted[i].name, v->name) == 0) {
            return &counted[i].d;
        }
    }

    for (i = 0; i < VOLUMES_MOST; i++) {
        if (counted[i].name[0] == '\0') {
            copy(counted[i].name, v->name, DRIVES_NAME_BYTES);
            counted[i].name[DRIVES_NAME_BYTES - 1u] = '\0';
            return &counted[i].d;
        }
    }

    return NULL;
}

/* The volumes themselves, a page at a time. */
static void answer_volumes(uint64_t sender, const struct drives_request *req)
{
    struct drives_reply rep;
    unsigned at = req->offset, i;

    zero(&rep, sizeof(rep));

    for (i = 0; i < DRIVES_VOLUMES_MAX && at + i < volume_count; i++) {
        const struct volume *v = &volumes[at + i];
        struct drives_volume *out = &rep.u.volumes[i];

        copy(out->name, v->name, sizeof(out->name));
        out->fs = (uint32_t)v->fs;
        out->free_exact = v->free_exact ? 1u : 0u;
        out->bytes = v->bytes;
        out->free_bytes = v->free_bytes;
        out->unit = v->unit;
        out->partition = v->partition;
        out->readable = v->readable ? 1u : 0u;
        out->id_kind = v->id_kind;

        for (unsigned b = 0; b < 16u; b++) {
            out->id[b] = v->id[b];
            out->type_guid[b] = v->type_guid[b];
        }

        out->first = v->first;
        out->sectors = v->sectors;
        out->table = v->table;
        out->part_type = v->part_type;
        out->block_size = v->block_size;
        out->role = (uint16_t)v->role;
        text_copy(out->label, v->label, sizeof(out->label));
        text_copy(out->detail, v->detail, sizeof(out->detail));
    }

    rep.count = i;
    rep.more = (at + i < volume_count) ? 1u : 0u;
    rep.directory = 1u;

    reply_with(sender, &rep);
}

/*
 * Walking a directory, one sector at a time.
 *
 * **The region is one buffer, and that decides the shape of all of this.**
 * Every `read_sectors` overwrites it, and following a cluster chain *is* a
 * read - of the FAT - so the table lookup has to happen before the caller
 * reads the next directory sector, never during. Anything that must outlive
 * a step is copied out first; `fat_dirent_step` already copies a long name's
 * pieces into `fat_names`, which is why a name spanning two sectors survives
 * the FAT read between them.
 *
 * FAT16's root is not a chain at all - it is a fixed run of sectors after
 * the tables - so it is walked as one, and `root16` is which of the two this
 * is. FAT32 has no such area and its root is a chain like any other.
 */
struct dirwalk {
    const struct volume *v;
    bool     root16;
    uint32_t cluster;           /* the chain's current cluster */
    uint32_t in_cluster;        /* sectors already given out of it */
    uint32_t sector;            /* root16: the next sector */
    uint32_t left;              /* root16: how many are left */
    bool     contiguous;        /* exFAT's NoFatChain: clusters end to end */
    uint64_t clusters_left;     /* contiguous: this one and those after it */
    bool     done;
    bool     damaged;
    bool     unread;            /* the drive would not read a sector */
};

/*
 * A bound on how far a chain is followed.
 *
 * A cluster that points at itself is a directory that never ends, and a
 * server that spins is worse than one that answers wrongly - it takes the
 * process with it and every caller waits for ever. The volume cannot have
 * more clusters than it says it has, so that is the bound, and reaching it
 * means the chain is damaged rather than long.
 */
static bool chain_step(struct dirwalk *w)
{
    uint32_t sector, offset, next = 0;
    enum fat_link link;

    /* A directory the table says nothing about: the next cluster is the
     * next one, for as many as its DataLength covers. */
    if (w->contiguous) {
        if (w->clusters_left <= 1u || w->cluster + 1u > w->v->fat.clusters + 1u) {
            w->done = true;
            return false;
        }

        w->cluster++;
        w->clusters_left--;
        w->in_cluster = 0;
        return true;
    }

    if (!fat_entry_place(&w->v->fat, w->cluster, &sector, &offset)) {
        w->damaged = true;
        return false;
    }

    /* The FAT read, deliberately before the caller's next directory read. */
    if (!read_sectors(w->v->unit, w->v->first + sector, 1u)) {
        w->unread = true;
        return false;
    }

    link = fat_link_at(&w->v->fat, region + offset, &next);

    if (link == FAT_LINK_NEXT) {
        w->cluster = next;
        w->in_cluster = 0;
        return true;
    }

    if (link != FAT_LINK_END) {
        /* FREE, BAD or a number the volume does not have: all of them mean
         * the chain does not lead anywhere, which is a damaged volume rather
         * than the end of a directory. */
        w->damaged = true;
    }

    w->done = true;
    return false;
}

/* `dir` is the directory's own entry, or NULL for the volume's root. */
static void walk_start(struct dirwalk *w, const struct volume *v,
                       const struct fat_dirent *dir)
{
    const bool root = dir == NULL;

    zero(w, sizeof(*w));
    w->v = v;

    if (root && v->fs == FS_KIND_FAT16) {
        w->root16 = true;
        w->sector = fat_root_sector(&v->fat);
        w->left = v->fat.root_sectors;
        return;
    }

    w->cluster = root ? v->fat.root_cluster : dir->first_cluster;

    if (!root && dir->contiguous) {
        w->contiguous = true;
        w->clusters_left = (dir->size + v->fat.cluster_bytes - 1u) / v->fat.cluster_bytes;

        if (w->clusters_left == 0u) {
            w->done = true;
        }
    }

    /* A directory whose first cluster is 0 has nothing in it. `..` pointing
     * at the root is written that way on purpose, and a file of no bytes is
     * the same shape. */
    if (w->cluster < 2u) {
        w->done = true;
    }
}

/* The next sector of the directory, read into the region. False at the end,
 * and `walk_error` says whether that end was an orderly one. */
static bool walk_next(struct dirwalk *w, unsigned long *steps)
{
    const struct volume *v = w->v;

    if (w->done || w->damaged || w->unread) {
        return false;
    }

    if (*steps > (unsigned long)v->fat.clusters + 2ul) {
        w->damaged = true;
        return false;
    }

    (*steps)++;

    if (w->root16) {
        if (w->left == 0u) {
            w->done = true;
            return false;
        }

        if (!read_sectors(v->unit, v->first + w->sector, 1u)) {
            w->unread = true;
            return false;
        }

        w->sector++;
        w->left--;
        return true;
    }

    if (w->in_cluster >= v->fat.sectors_per_cluster) {
        if (!chain_step(w)) {
            return false;
        }
    }

    if (!read_sectors(v->unit,
                      v->first + fat_cluster_sector(&v->fat, w->cluster)
                      + w->in_cluster, 1u)) {
        w->unread = true;
        return false;
    }

    w->in_cluster++;
    return true;
}

/*
 * Why a walk stopped, when it was not the directory's own end.
 *
 * **A drive that would not read is not a damaged volume**, and this said it
 * was: every failed read set `damaged`, so a stick pulled out half way
 * through a listing reported its filesystem broken. The two are different
 * things to do something about - plug it back in, or repair it.
 */
static uint32_t walk_error(const struct dirwalk *w)
{
    if (w->unread) {
        return DRIVES_ERR_DEVICE;
    }

    return w->damaged ? DRIVES_ERR_DAMAGED : DRIVES_OK;
}

/* A directory's entries are FAT's or exFAT's, and the state each carries
 * from one 32-byte entry to the next is its own. */
struct entries {
    struct fat_names names;
    struct exfat_set set;
};

static void entries_clear(struct entries *st)
{
    fat_names_clear(&st->names);
    exfat_set_clear(&st->set);
}

static enum fat_step entry_step(const struct volume *v, const uint8_t *at,
                                struct entries *st, struct fat_dirent *out)
{
    if (v->fs == FS_KIND_EXFAT) {
        return exfat_dirent_step(&v->fat, at, &st->set, out);
    }

    return fat_dirent_step(&v->fat, at, &st->names, out);
}

/*
 * The entry called `name` in a directory, if it is there.
 *
 * Compared as FAT compares names - without regard to case - because that is
 * how the volume's own filesystem finds them, and a path that worked on the
 * machine that wrote it must work here.
 */
static bool dir_find(const struct volume *v, const struct fat_dirent *dir,
                     const char *name, unsigned name_len,
                     struct fat_dirent *out, uint32_t *why)
{
    struct dirwalk w;
    struct entries names;
    unsigned long steps = 0;
    char want[DRIVES_NAME_BYTES];
    unsigned i;

    if (name_len >= sizeof(want)) {
        return false;           /* longer than any name a volume can hold */
    }

    for (i = 0; i < name_len; i++) {
        want[i] = name[i];
    }

    want[name_len] = '\0';

    entries_clear(&names);
    walk_start(&w, v, dir);

    while (walk_next(&w, &steps)) {
        unsigned at;

        for (at = 0; at + FAT_DIRENT_BYTES <= SECTOR; at += FAT_DIRENT_BYTES) {
            struct fat_dirent e;
            enum fat_step step = entry_step(v, region + at, &names, &e);

            if (step == FAT_STEP_END) {
                *why = walk_error(&w);
                return false;
            }

            if (step != FAT_STEP_ENTRY) {
                continue;
            }

            if (fat_name_matches(want, e.name)
                || fat_name_matches(want, e.short_name)) {
                *out = e;       /* copied before the region is touched again */
                *why = DRIVES_OK;
                return true;
            }
        }
    }

    *why = walk_error(&w);
    return false;
}

/*
 * What a path inside a volume names.
 *
 * `rest` is `Italy/2024/x.jpg` - the volume's name has already been taken
 * off. Empty means the volume's own root, which has no directory entry of
 * its own and is reported as one anyway.
 */
static bool resolve_in(const struct volume *v, const char *rest,
                       struct fat_dirent *out, bool *is_root, uint32_t *code)
{
    struct fat_dirent dir;
    bool root = true;

    *is_root = true;
    *code = DRIVES_ERR_NO_PATH;

    while (*rest != '\0') {
        unsigned n = 0;
        struct fat_dirent e;
        uint32_t why = DRIVES_OK;

        while (rest[n] != '\0' && rest[n] != '/') {
            n++;
        }

        if (n == 0u) {
            rest++;             /* a doubled slash names nothing */
            continue;
        }

        if (!dir_find(v, root ? NULL : &dir, rest, n, &e, &why)) {
            *code = (why != DRIVES_OK) ? why : DRIVES_ERR_NO_PATH;
            return false;
        }

        rest += n;

        while (*rest == '/') {
            rest++;
        }

        /* Something left to walk means this one has to be a directory. */
        if (*rest != '\0' && !e.directory) {
            *code = DRIVES_ERR_NOT_DIR;
            return false;
        }

        dir = e;
        root = false;
        *out = e;
        *is_root = false;
    }

    return true;
}

/*
 * The volumes, as a directory's entries.
 *
 * **A listing is a listing at every path, and that is the whole of the fix.**
 * This used to call `answer_volumes` for a listing of the root, which fills
 * `u.volumes` with 104-byte records - and the namespace decodes a listing as
 * 80-byte entries. The first name came out right, because a name is the
 * first 64 bytes of both, and the second read 24 bytes into the middle of
 * the first record. A fixture with one volume is the one case that cannot
 * tell the two apart, which is why a green test did not catch it.
 *
 * `DRIVES_OP_VOLUMES` still answers with the rich records, for a sidebar
 * that wants a filesystem's name and how full it is.
 */
static void answer_volume_entries(uint64_t sender, uint32_t offset)
{
    struct drives_reply rep;
    unsigned taken = 0, i;

    zero(&rep, sizeof(rep));
    rep.directory = 1u;

    for (i = offset; i < volume_count && taken < DRIVES_ENTRIES_MAX; i++) {
        unsigned k;

        for (k = 0; k + 1u < DRIVES_NAME_BYTES
                    && volumes[i].name[k] != '\0'; k++) {
            rep.u.entries[taken].name[k] = volumes[i].name[k];
        }

        /* Every volume is a directory, whether or not this server can open
         * one: a kfs volume is still a folder in `/Drives`, and asking for
         * its contents is what says otherwise. */
        rep.u.entries[taken].directory = 1u;
        rep.u.entries[taken].size = 0u;
        taken++;
    }

    rep.count = taken;
    rep.more = (offset + taken < volume_count) ? 1u : 0u;
    reply_with(sender, &rep);
}

/* A directory's entries, from `offset`, up to a page of them. */
static void answer_list(uint64_t sender, const struct volume *v,
                        const struct fat_dirent *dir, uint32_t offset)
{
    struct drives_reply rep;
    struct dirwalk w;
    struct entries names;
    unsigned long steps = 0;
    unsigned seen = 0, taken = 0;
    bool ended = false;

    zero(&rep, sizeof(rep));
    rep.directory = 1u;

    entries_clear(&names);
    walk_start(&w, v, dir);

    while (!ended && walk_next(&w, &steps)) {
        unsigned at;

        for (at = 0; at + FAT_DIRENT_BYTES <= SECTOR; at += FAT_DIRENT_BYTES) {
            struct fat_dirent e;
            enum fat_step step = entry_step(v, region + at, &names, &e);
            unsigned i;

            if (step == FAT_STEP_END) {
                ended = true;
                break;
            }

            if (step != FAT_STEP_ENTRY) {
                continue;
            }

            /* Skipped rather than stored: a page is asked for by number and
             * the walk is the only way to reach it. */
            if (seen++ < offset) {
                continue;
            }

            if (taken >= DRIVES_ENTRIES_MAX) {
                rep.more = 1u;
                ended = true;
                break;
            }

            for (i = 0; i + 1u < DRIVES_NAME_BYTES && e.name[i] != '\0'; i++) {
                rep.u.entries[taken].name[i] = e.name[i];
            }

            rep.u.entries[taken].size = e.directory ? 0u : e.size;
            rep.u.entries[taken].directory = e.directory ? 1u : 0u;
            taken++;
        }
    }

    if (walk_error(&w) != DRIVES_OK) {
        fail(sender, walk_error(&w));
        return;
    }

    rep.count = taken;
    reply_with(sender, &rep);
}

/*
 * **A file's chain, followed by the FAT alone.**
 *
 * A read used to walk to `at` through `walk_next`, which reads every sector
 * it passes - so the kilobyte at byte N cost N bytes read from the stick
 * again, one transfer a sector, and reading a file through cost the square
 * of its size. Reaching a cluster needs only the table: one FAT sector holds
 * 128 links on FAT32 and 256 on FAT16, and the one last read is kept here,
 * copied out of the region because the next data read writes over it.
 *
 * Kept across requests, keyed by the unit and the sector, until a volume is
 * changed. A stick plugged in again is a new unit (`blockproto.h`).
 */
static uint8_t  fat_held[SECTOR];
static uint64_t fat_held_lba = ~(uint64_t)0;
static uint32_t fat_held_unit;

enum chain_step { CHAIN_NEXT, CHAIN_END, CHAIN_DAMAGED, CHAIN_UNREAD };

static enum chain_step chain_next(const struct volume *v, uint32_t cluster,
                                  uint32_t *next)
{
    uint32_t sector, offset;
    uint64_t lba;
    enum fat_link link;

    if (!fat_entry_place(&v->fat, cluster, &sector, &offset)) {
        return CHAIN_DAMAGED;
    }

    lba = v->first + sector;

    if (lba != fat_held_lba || v->unit != fat_held_unit) {
        if (!read_sectors(v->unit, lba, 1u)) {
            fat_held_lba = ~(uint64_t)0;
            return CHAIN_UNREAD;
        }

        memcpy(fat_held, region, SECTOR);
        fat_held_lba = lba;
        fat_held_unit = v->unit;
    }

    link = fat_link_at(&v->fat, fat_held + offset, next);

    if (link == FAT_LINK_NEXT) {
        return CHAIN_NEXT;
    }

    return (link == FAT_LINK_END) ? CHAIN_END : CHAIN_DAMAGED;
}

/* A file's next cluster: from the table, or for exFAT's NoFatChain file the
 * one after, since its clusters are laid end to end. */
static enum chain_step file_next(const struct volume *v, const struct fat_dirent *e,
                                 uint32_t cluster, uint32_t *next)
{
    if (e->contiguous) {
        if (cluster + 1u > v->fat.clusters + 1u) {
            return CHAIN_DAMAGED;
        }

        *next = cluster + 1u;
        return CHAIN_NEXT;
    }

    return chain_next(v, cluster, next);
}

/*
 * **Where the last read stopped**: a file's chain, the index of a cluster
 * in it and that cluster. A file read through asks for the bytes after the
 * last ones, and this lets the next request start there rather than at the
 * file's first cluster. Same key and same reason as `fat_held`.
 */
static struct {
    uint32_t unit;
    uint64_t volume_first;
    uint32_t first_cluster;
    uint64_t index;
    uint32_t cluster;
    bool     held;
} last_read;

/* Bytes of a file, from `at`, into `to` - the reply's data or the caller's
 * region - as many as `want`. DRIVES_OK and `*took`, or why not. */
static uint32_t read_file(const struct volume *v, const struct fat_dirent *e,
                          uint64_t at, uint64_t want, uint8_t *to,
                          uint64_t *took_out)
{
    const uint64_t spc = v->fat.sectors_per_cluster;
    const uint64_t cluster_bytes = spc * SECTOR;
    const unsigned long bound = (unsigned long)v->fat.clusters + 2ul;
    unsigned long steps = 0;
    uint64_t index, i, off, took = 0;
    uint32_t cluster;

    *took_out = 0;

    if (spc == 0u || e->first_cluster < 2u) {
        return DRIVES_ERR_DAMAGED;      /* a file with bytes and no chain */
    }

    index = at / cluster_bytes;
    off = at % cluster_bytes;

    if (last_read.held && last_read.unit == v->unit
        && last_read.volume_first == v->first
        && last_read.first_cluster == e->first_cluster
        && last_read.index <= index) {
        i = last_read.index;
        cluster = last_read.cluster;
    } else {
        i = 0;
        cluster = e->first_cluster;
    }

    /* To the cluster `at` is in, by the table alone. */
    while (i < index) {
        uint32_t next = 0;
        enum chain_step step;

        if (++steps > bound) {
            return DRIVES_ERR_DAMAGED;
        }

        step = file_next(v, e, cluster, &next);

        if (step != CHAIN_NEXT) {
            /* An end before the size says is a chain that leads nowhere. */
            return (step == CHAIN_UNREAD) ? DRIVES_ERR_DEVICE : DRIVES_ERR_DAMAGED;
        }

        cluster = next;
        i++;
    }

    /*
     * Then a run at a time: the clusters that follow each other on the
     * stick, read in one transfer of up to `REGION_SECTORS`, which is what
     * a file a filesystem wrote in one go mostly is.
     */
    while (took < want) {
        const uint64_t skip = off / SECTOR;     /* sectors into `cluster` */
        const uint64_t need = (off % SECTOR + (want - took) + SECTOR - 1u) / SECTOR;
        uint64_t run = 1, sectors, n, avail, done;
        uint32_t last = cluster, next = 0;
        enum chain_step step = CHAIN_END;

        /* As many clusters as the bytes wanted cover and one transfer holds. */
        while (run * spc - skip < need && (run + 1u) * spc - skip <= REGION_SECTORS) {
            if (++steps > bound) {
                return DRIVES_ERR_DAMAGED;
            }

            step = file_next(v, e, last, &next);

            if (step == CHAIN_UNREAD) {
                return DRIVES_ERR_DEVICE;
            }

            if (step != CHAIN_NEXT || next != last + 1u) {
                break;
            }

            last = next;
            run++;
        }

        sectors = run * spc - skip;

        if (sectors > need) {
            sectors = need;
        }

        if (sectors > REGION_SECTORS) {
            sectors = REGION_SECTORS;
        }

        if (!read_sectors(v->unit,
                          v->first + fat_cluster_sector(&v->fat, cluster) + skip,
                          (uint32_t)sectors)) {
            return DRIVES_ERR_DEVICE;
        }

        avail = sectors * SECTOR - off % SECTOR;
        n = want - took;

        if (n > avail) {
            n = avail;
        }

        memcpy(to + took, region + off % SECTOR, (size_t)n);
        took += n;

        last_read.unit = v->unit;
        last_read.volume_first = v->first;
        last_read.first_cluster = e->first_cluster;
        last_read.index = i + (off + n - 1u) / cluster_bytes;
        last_read.cluster = cluster + (uint32_t)((off + n - 1u) / cluster_bytes);
        last_read.held = true;

        if (took >= want) {
            break;
        }

        /* Every cluster of the run used: on along the chain from its last. */
        done = (off + n) / cluster_bytes;
        off = (off + n) % cluster_bytes;

        if (done < run) {
            cluster += (uint32_t)done;          /* adjacent, so arithmetic */
            i += done;
            continue;
        }

        if (++steps > bound) {
            return DRIVES_ERR_DAMAGED;
        }

        step = file_next(v, e, last, &next);

        if (step != CHAIN_NEXT) {
            return (step == CHAIN_UNREAD) ? DRIVES_ERR_DEVICE : DRIVES_ERR_DAMAGED;
        }

        cluster = next;
        i += run;
    }

    *took_out = took;
    return DRIVES_OK;
}

/*
 * **What exFAT keeps in its root directory** (`exfat_decode.h`): the label,
 * which FAT keeps in the boot sector, and the allocation bitmap, which says
 * what FAT's table says about free clusters. Read once, as the volume is
 * identified; false when the root could not be walked to its end.
 */
static bool exfat_root_facts(struct volume *v, char *label)
{
    struct dirwalk w;
    struct entries names;
    unsigned long steps = 0;
    bool ended = false;

    label[0] = '\0';
    entries_clear(&names);
    walk_start(&w, v, NULL);

    while (!ended && walk_next(&w, &steps)) {
        for (unsigned at = 0; at + FAT_DIRENT_BYTES <= SECTOR; at += FAT_DIRENT_BYTES) {
            struct fat_dirent e;
            enum fat_step step = entry_step(v, region + at, &names, &e);

            if (step == FAT_STEP_END) {
                ended = true;
                break;
            }

            if (step == FAT_STEP_LABEL) {
                unsigned k;

                for (k = 0; k + 1u < DRIVES_NAME_BYTES && e.name[k] != '\0'; k++) {
                    label[k] = e.name[k];
                }

                label[k] = '\0';
            }

            /* The first bitmap, or with TexFAT's two the one ActiveFat says
             * is in use - the second when the FAT in use is the second. */
            if (step == FAT_STEP_BITMAP
                && (v->bitmap_cluster == 0u
                    || (e.attributes == 1u && v->fat.fats == 2u
                        && v->fat.reserved_sectors > v->fat.fat_sectors))) {
                v->bitmap_cluster = e.first_cluster;
                v->bitmap_bytes = e.size;
            }
        }
    }

    return walk_error(&w) == DRIVES_OK;
}

/*
 * How many of an exFAT volume's clusters are in use, counted out of its
 * allocation bitmap - one bit a cluster, so a 128 GB stick of 32 KB clusters
 * is half a megabyte of bitmap. Kept by the volume's place, since a volume
 * here is only read and a stick plugged in again is a new unit; a rescan
 * every two seconds would otherwise read it again each time.
 */
static struct {
    uint32_t unit;
    uint64_t first;
    uint32_t used;
    bool     held;
} exfat_counted[VOLUMES_MOST];

static bool exfat_used(struct volume *v, uint32_t *out)
{
    const uint32_t bits = v->fat.clusters;
    const uint32_t spc = v->fat.sectors_per_cluster;
    const unsigned long bound = (unsigned long)v->fat.clusters + 2ul;
    uint32_t cluster = v->bitmap_cluster, counted = 0, used = 0;
    unsigned long steps = 0;
    unsigned slot;

    for (slot = 0; slot < VOLUMES_MOST; slot++) {
        if (exfat_counted[slot].held && exfat_counted[slot].unit == v->unit
            && exfat_counted[slot].first == v->first) {
            *out = exfat_counted[slot].used;
            return true;
        }
    }

    /* DataLength, 7.1.6: "at least ClusterCount / 8, rounded up". */
    if (cluster < 2u || v->bitmap_bytes < ((uint64_t)bits + 7u) / 8u) {
        return false;
    }

    while (counted < bits) {
        uint32_t next = 0;

        for (uint32_t in = 0; in < spc && counted < bits; ) {
            uint32_t take = spc - in;
            uint32_t span;

            if (take > REGION_SECTORS) {
                take = REGION_SECTORS;
            }

            if (!read_sectors(v->unit,
                              v->first + fat_cluster_sector(&v->fat, cluster) + in, take)) {
                return false;
            }

            span = take * SECTOR * 8u;

            if (span > bits - counted) {
                span = bits - counted;
            }

            used += exfat_bitmap_used(region, span);
            counted += span;
            in += take;
        }

        if (counted >= bits) {
            break;
        }

        if (++steps > bound || chain_next(v, cluster, &next) != CHAIN_NEXT) {
            return false;
        }

        cluster = next;
    }

    for (slot = 0; slot < VOLUMES_MOST; slot++) {
        if (!exfat_counted[slot].held) {
            exfat_counted[slot].unit = v->unit;
            exfat_counted[slot].first = v->first;
            exfat_counted[slot].used = used;
            exfat_counted[slot].held = true;
            break;
        }
    }

    *out = used;
    return true;
}

/* Bytes of a file, from `at`: in the reply, or into the region that came
 * with the request (`DRIVES_REGION`). */
static void answer_read(uint64_t sender, const struct volume *v,
                        const struct fat_dirent *e, uint64_t at,
                        uint64_t want, long cap, bool into)
{
    struct drives_reply rep;
    uint64_t started, took = 0, room = 0;
    uint8_t *to;
    long pages = 0, mapped = -1;
    uint32_t err;
    struct disk_device *d;

    zero(&rep, sizeof(rep));
    rep.size = e->size;

    if (into) {
        if (cap < 0 || (pages = kosmos_mem_size(cap)) <= 0
            || (mapped = kosmos_mem_map(cap)) < 0) {
            fail(sender, DRIVES_ERR_REGION);
            return;
        }

        to = (uint8_t *)(uintptr_t)mapped;
        room = (uint64_t)pages * 4096u;
    } else {
        to = (uint8_t *)rep.u.data;
        room = DRIVES_DATA_MAX;
    }

    if (want > room) {
        want = room;
    }

    if (at >= e->size) {
        want = 0;                       /* past the end is no bytes, not an error */
    } else if (want > e->size - at) {
        want = e->size - at;
    }

    started = kosmos_ticks();

    /*
     * exFAT's ValidDataLength (`exfat_decode.h`): bytes past it were never
     * written, and "shall" read as zeros - so only those before it are read
     * and the rest are made here. FAT's is the size.
     */
    {
        uint64_t real = want;

        if (at >= e->valid_size) {
            real = 0;
        } else if (want > e->valid_size - at) {
            real = e->valid_size - at;
        }

        err = (real > 0u) ? read_file(v, e, at, real, to, &took) : DRIVES_OK;

        if (err == DRIVES_OK && took == real && real < want) {
            memset(to + real, 0, (size_t)(want - real));
            took = want;
        }
    }

    if (into) {
        kosmos_share_unmap((unsigned long)mapped, (unsigned long)pages);
    }

    if (err != DRIVES_OK) {
        fail(sender, err);
        return;
    }

    rep.length = (uint32_t)took;
    rep.more = (at + took < e->size) ? 1u : 0u;

    /* Counted as it is answered: one request, its bytes, and how long the
     * walk and the drive took (the counter's ticks). */
    d = counts_for(v);

    if (d != NULL && took > 0u) {
        d->reads++;
        d->read_bytes += took;
        d->read_counter_ticks += kosmos_ticks() - started;
    }

    reply_with(sender, &rep);
}

/* --- HFS+'s requests ------------------------------------------------------ */

static uint32_t hfs_error(enum hfsplus_result r)
{
    switch (r) {
    case HFSPLUS_OK:            return DRIVES_OK;
    case HFSPLUS_NOT_FOUND:     return DRIVES_ERR_NO_PATH;
    case HFSPLUS_NOT_FOLDER:    return DRIVES_ERR_NOT_DIR;
    case HFSPLUS_UNREAD:        return DRIVES_ERR_DEVICE;
    case HFSPLUS_UNSUPPORTED:   return DRIVES_ERR_UNREADABLE;
    case HFSPLUS_DAMAGED:       return DRIVES_ERR_DAMAGED;
    }

    return DRIVES_ERR_DAMAGED;
}

struct hfs_page {
    struct drives_reply *rep;
};

/* A name into an entry, cut at a character's edge when it is longer than
 * an entry holds - as NTFS's are, and the cut name does not open. */
static void hfs_entry_name(char *to, const char *from)
{
    unsigned n = 0, keep;

    while (from[n] != '\0' && n + 1u < DRIVES_NAME_BYTES) {
        n++;
    }

    keep = n;

    if (from[n] != '\0') {
        while (keep > 0u && ((uint8_t)from[keep] & 0xC0u) == 0x80u) {
            keep--;
        }
    }

    copy(to, from, keep);
    to[keep] = '\0';
}

static bool hfs_take(void *ctx, const struct hfsplus_found *f)
{
    struct hfs_page *p = ctx;
    struct drives_entry *e;

    if (p->rep->count >= DRIVES_ENTRIES_MAX) {
        return false;
    }

    e = &p->rep->u.entries[p->rep->count++];
    hfs_entry_name(e->name, f->name);
    e->directory = f->e.type == HFSPLUS_FOLDER ? 1u : 0u;
    e->size = e->directory ? 0u : f->e.data.size;
    return true;
}

static void hfs_answer(uint64_t sender, struct volume *v, const struct drives_request *req,
                       const char *rest, long cap)
{
    struct drives_reply rep;
    struct hfsplus_found f;
    enum hfsplus_result r;
    unsigned long started = kosmos_ticks();

    if (!v->readable || !hfs_mount(v)) {
        fail(sender, DRIVES_ERR_UNREADABLE);
        return;
    }

    r = hfsplus_resolve(&hfs_m, rest, &f);

    if (r != HFSPLUS_OK) {
        fail(sender, hfs_error(r));
        return;
    }

    zero(&rep, sizeof(rep));
    rep.directory = f.e.type == HFSPLUS_FOLDER ? 1u : 0u;
    rep.size = rep.directory ? 0u : f.e.data.size;

    if (req->op == DRIVES_OP_GETATTR) {
        reply_with(sender, &rep);
        return;
    }

    if (req->op == DRIVES_OP_LIST) {
        struct hfs_page page = { &rep };
        bool more = false;

        if (!rep.directory) {
            fail(sender, DRIVES_ERR_NOT_DIR);
            return;
        }

        r = hfsplus_list(&hfs_m, f.e.id, req->offset, hfs_take, &page, &more);

        if (r != HFSPLUS_OK) {
            fail(sender, hfs_error(r));
            return;
        }

        rep.more = more ? 1u : 0u;
        reply_with(sender, &rep);
        return;
    }

    /* A read: into the caller's region, or into the reply. */
    {
        const bool into = (req->flags & DRIVES_REGION) != 0u;
        uint64_t want = req->length, took = 0, room;
        long pages = 0, mapped = -1;
        uint8_t *to;
        struct disk_device *d;
        struct progcount *p;
        struct sender_info who;

        if (rep.directory) {
            fail(sender, DRIVES_ERR_NOT_DIR);
            return;
        }

        if (into) {
            if (cap < 0 || (pages = kosmos_mem_size(cap)) <= 0
                || (mapped = kosmos_mem_map(cap)) < 0) {
                fail(sender, DRIVES_ERR_REGION);
                return;
            }

            to = (uint8_t *)(uintptr_t)mapped;
            room = (uint64_t)pages * 4096u;
        } else {
            to = (uint8_t *)rep.u.data;
            room = DRIVES_DATA_MAX;
        }

        if (want > room) {
            want = room;
        }

        r = hfsplus_read(&hfs_m, &f.e, req->at, want, to, &took);

        if (into) {
            kosmos_share_unmap((unsigned long)mapped, (unsigned long)pages);
        }

        if (r != HFSPLUS_OK) {
            fail(sender, hfs_error(r));
            return;
        }

        rep.length = (uint32_t)took;
        rep.more = (req->at + took < f.e.data.size) ? 1u : 0u;

        d = counts_for(v);
        p = programs_for(v);

        if (d != NULL && took > 0u) {
            d->reads++;
            d->read_bytes += took;
            d->read_counter_ticks += kosmos_ticks() - started;
        }

        if (p != NULL && took > 0u && kosmos_sender(&who) == 0) {
            progcount_note(p, who.id, false, took, rest);
        }

        reply_with(sender, &rep);
    }
}

/* Whether a program is asking for something to be changed. */
static bool is_change(uint32_t op)
{
    return op == DRIVES_OP_WRITE || op == DRIVES_OP_MKDIR || op == DRIVES_OP_REMOVE
        || op == DRIVES_OP_RENAME;
}

/* A file written, a folder made, or a name changed or taken away. `path` is
 * inside the volume. */
static void answer_change(const struct message *msg, uint64_t sender, long cap,
                          struct volume *v, const struct drives_request *req, char *path)
{
    const struct drives_change *with = (const struct drives_change *)(const void *)msg->data;
    const bool into = (req->flags & DRIVES_REGION) != 0u;
    const uint8_t *bytes = NULL;
    char to[DRIVES_PATH_MAX + 1u] = "/";
    char *name = to + 1;
    long pages = 0, mapped = -1;
    uint64_t started = kosmos_ticks();
    struct disk_device *d;
    struct progcount *p;
    struct sender_info who;
    struct drives_reply rep;
    uint32_t code;

    if (v->change == NULL) {
        fail(sender, DRIVES_ERR_READ_ONLY);
        return;
    }

    if ((req->op == DRIVES_OP_RENAME || (req->op == DRIVES_OP_WRITE && !into))
        && msg->length < sizeof(*with)) {
        fail(sender, DRIVES_ERR_BAD_OP);
        return;
    }

    if (req->op == DRIVES_OP_RENAME) {
        text_copy(to + 1, with->data, DRIVES_PATH_MAX);

        if (strchr(name, '/') != NULL) {
            const char *rest;

            if (volume_for(name, &rest, NULL) != v) {
                fail(sender, DRIVES_ERR_ELSEWHERE);
                return;
            }

            /* With its slash, so that a name at the top is still a path. */
            memmove(to + 1, rest, strlen(rest) + 1u);
            name = to;
        }
    }

    if (req->op == DRIVES_OP_WRITE && into) {
        if (cap < 0 || (pages = kosmos_mem_size(cap)) <= 0
            || req->length > (uint64_t)pages * 4096u
            || (mapped = kosmos_mem_map(cap)) < 0) {
            fail(sender, DRIVES_ERR_REGION);
            return;
        }
        bytes = (const uint8_t *)(uintptr_t)mapped;
    } else if (req->op == DRIVES_OP_WRITE) {
        bytes = (const uint8_t *)with->data;
    }

    code = change_make(v->change, req, path, bytes, name);
    fat_held_lba = ~(uint64_t)0;

    if (mapped >= 0) {
        kosmos_share_unmap((unsigned long)mapped, (unsigned long)pages);
    }

    show_free(v);

    if (code != DRIVES_OK) {
        fail(sender, code);
        return;
    }

    d = counts_for(v);
    p = programs_for(v);

    if (d != NULL && req->op == DRIVES_OP_WRITE) {
        d->writes++;
        d->write_bytes += req->length;
        d->write_counter_ticks += kosmos_ticks() - started;
    }

    if (p != NULL && req->op == DRIVES_OP_WRITE && kosmos_sender(&who) == 0) {
        progcount_note(p, who.id, true, req->length, req->path);
    }

    zero(&rep, sizeof(rep));
    rep.length = req->op == DRIVES_OP_WRITE ? req->length : 0u;
    reply_with(sender, &rep);
}

/* The stick `v` is on put away, every volume of it, and listed no longer. */
static void answer_eject(uint64_t sender, const struct volume *v)
{
    const uint32_t unit = v->unit;
    struct drives_reply rep;
    uint32_t *more;
    unsigned i;

    if ((unit & DRIVES_UNIT_DISK) != 0u) {
        fail(sender, DRIVES_ERR_READ_ONLY);
        return;
    }

    for (i = 0; i < volume_count; i++) {
        if (volumes[i].unit == unit && volumes[i].guarded) {
            fail(sender, DRIVES_ERR_HELD);
            return;
        }
    }

    more = realloc(ejected, (ejected_count + 1u) * sizeof(*more));

    if (more == NULL) {
        fail(sender, DRIVES_ERR_MEMORY);
        return;
    }

    ejected = more;

    for (i = 0; i < volume_count; i++) {
        if (volumes[i].unit == unit && volumes[i].change != NULL) {
            uint32_t code = change_put_away(volumes[i].change, true);

            if (code != DRIVES_OK) {
                fail(sender, code);
                return;
            }
        }
    }

    ejected[ejected_count++] = unit;
    scanned_at = 0u;
    zero(&rep, sizeof(rep));
    reply_with(sender, &rep);
}

static void answer(const struct message *msg, uint64_t sender, long cap, bool *kept)
{
    struct drives_request req;
    struct drives_reply rep;
    const char *rest = NULL;
    bool named = false;
    struct volume *v;

    if (msg->length < sizeof(req)) {
        fail(sender, DRIVES_ERR_BAD_OP);
        return;
    }

    copy(&req, msg->data, sizeof(req));

    /* Whatever arrived, terminated: 256 bytes from another process, and
     * nothing promises there is a zero in them. */
    req.path[DRIVES_PATH_MAX - 1u] = '\0';

    /* A read into a region is bounded by the region; any other answer by
     * the reply it travels in. */
    if (!((req.op == DRIVES_OP_READ || req.op == DRIVES_OP_WRITE)
          && (req.flags & DRIVES_REGION))
        && req.length > DRIVES_DATA_MAX) {
        req.length = DRIVES_DATA_MAX;
    }

    /*
     * **The NTFS server's endpoint, from init** (`ntfs` above says why it
     * comes this way and from whom). Kept, which the loop below is told by
     * `cap` coming back as -1, and a scan made at the next request, so the
     * NTFS volumes already listed are opened.
     */
    if (req.op == DRIVES_OP_ATTACH) {
        struct sender_info who;

        if (cap < 0 || kosmos_sender(&who) != 0 || parent_id == 0u
            || who.id != parent_id) {
            fail(sender, DRIVES_ERR_BAD_OP);
            return;
        }

        if (ntfs >= 0) {
            (void)kosmos_cap_drop(ntfs);
        }

        ntfs = cap;
        *kept = true;
        scanned_at = 0u;
        say(console, "drives: the NTFS server reads NTFS volumes\n");
        zero(&rep, sizeof(rep));
        reply_with(sender, &rep);
        return;
    }

    fresh();

    if (req.op == DRIVES_OP_VOLUMES) {
        answer_volumes(sender, &req);
        return;
    }

    if (req.op != DRIVES_OP_LIST && req.op != DRIVES_OP_READ
        && req.op != DRIVES_OP_GETATTR && req.op != DRIVES_OP_DEVICE
        && req.op != DRIVES_OP_PROGRAMS && req.op != DRIVES_OP_EJECT
        && !is_change(req.op)) {
        fail(sender, DRIVES_ERR_BAD_OP);
        return;
    }

    v = volume_for(req.path, &rest, &named);

    /* The root of `/Drives` is the volumes, listed as a directory is - but
     * only when no volume was named. A name that matched nothing is a path
     * that is not there. */
    if (v == NULL) {
        if (!named && (is_change(req.op) || req.op == DRIVES_OP_EJECT)) {
            fail(sender, DRIVES_ERR_READ_ONLY);
            return;
        }

        if (!named && req.op != DRIVES_OP_READ) {
            if (req.op == DRIVES_OP_GETATTR) {
                zero(&rep, sizeof(rep));
                rep.directory = 1u;
                reply_with(sender, &rep);
                return;
            }

            answer_volume_entries(sender, req.offset);
            return;
        }

        fail(sender, DRIVES_ERR_NO_PATH);
        return;
    }

    /* `.device`: what this volume has been read so far - readable or not,
     * since a volume nothing could read has read nothing, which is true. */
    if (req.op == DRIVES_OP_PROGRAMS) {
        struct progcount *p = programs_for(v);

        zero(&rep, sizeof(rep));

        if (p != NULL) {
            rep.count = progcount_page(p, req.offset,
                                       (struct disk_program *)(void *)rep.u.data,
                                       DEVICE_PROGRAMS_PAGE, &rep.more);
        }

        rep.length = rep.count * (uint32_t)sizeof(struct disk_program);
        reply_with(sender, &rep);
        return;
    }

    if (req.op == DRIVES_OP_DEVICE) {
        struct disk_device *d = counts_for(v);

        zero(&rep, sizeof(rep));

        if (d != NULL) {
            copy(rep.u.data, d, sizeof(*d));
        }

        rep.length = (uint32_t)sizeof(struct disk_device);
        reply_with(sender, &rep);
        return;
    }

    if (req.op == DRIVES_OP_EJECT) {
        answer_eject(sender, v);
        return;
    }

    if (is_change(req.op)) {
        char path[DRIVES_PATH_MAX];

        text_copy(path, rest, sizeof(path));
        answer_change(msg, sender, cap, v, &req, path);
        return;
    }

    if (!v->readable) {
        /* A volume this server can name and cannot open. The error says
         * which, so a person is told "kfs, and its reader is elsewhere"
         * rather than "no such path". */
        fail(sender, DRIVES_ERR_UNREADABLE);
        return;
    }

    /*
     * **An NTFS volume's question goes to the NTFS server**, with the path
     * made the volume's own and the caller's region granted along, and the
     * answer comes back to the caller as it came. Counted here as FAT's
     * reads are, so `.device` and `.programs` say the same for both.
     */
    if (v->fs == FS_KIND_NTFS) {
        struct message out;
        const struct drives_reply *r = (const struct drives_reply *)out.data;
        unsigned long started = kosmos_ticks();
        unsigned i;

        for (i = 0; rest[i] != '\0' && i + 1u < DRIVES_PATH_MAX; i++) {
            req.path[i] = rest[i];
        }

        req.path[i] = '\0';

        if (!ntfs_ask(v, &req, (req.op == DRIVES_OP_READ) ? cap : -1, &out)) {
            fail(sender, DRIVES_ERR_UNREADABLE);
            return;
        }

        if (req.op == DRIVES_OP_READ && r->error == DRIVES_OK && r->length > 0u) {
            struct disk_device *d = counts_for(v);
            struct progcount *p = programs_for(v);
            struct sender_info who;

            if (d != NULL) {
                d->reads++;
                d->read_bytes += r->length;
                d->read_counter_ticks += kosmos_ticks() - started;
            }

            if (p != NULL && kosmos_sender(&who) == 0) {
                progcount_note(p, who.id, false, r->length, rest);
            }
        }

        (void)kosmos_reply(sender, &out);
        return;
    }

    if (v->fs == FS_KIND_HFSPLUS) {
        hfs_answer(sender, v, &req, rest, cap);
        return;
    }

    /* A volume with nothing after it is a directory: its root. */
    if (*rest == '\0' && req.op == DRIVES_OP_GETATTR) {
        zero(&rep, sizeof(rep));
        rep.directory = 1u;
        reply_with(sender, &rep);
        return;
    }

    {
        struct fat_dirent e;
        bool is_root = false;
        uint32_t code = DRIVES_ERR_NO_PATH;

        zero(&e, sizeof(e));

        if (!resolve_in(v, rest, &e, &is_root, &code)) {
            fail(sender, code);
            return;
        }

        if (req.op == DRIVES_OP_GETATTR) {
            zero(&rep, sizeof(rep));
            rep.directory = (is_root || e.directory) ? 1u : 0u;
            rep.size = (is_root || e.directory) ? 0u : e.size;
            reply_with(sender, &rep);
            return;
        }

        if (req.op == DRIVES_OP_LIST) {
            if (!is_root && !e.directory) {
                fail(sender, DRIVES_ERR_NOT_DIR);
                return;
            }

            answer_list(sender, v, is_root ? NULL : &e, req.offset);
            return;
        }

        /* A read. A directory has no bytes to give. */
        if (is_root || e.directory) {
            fail(sender, DRIVES_ERR_NOT_DIR);
            return;
        }

        {
            /* And put to the program that read it (`.programs`): the bytes
             * the read counted, so a program's is exactly what it got. */
            struct disk_device *d = counts_for(v);
            struct progcount *p = programs_for(v);
            uint64_t before = d ? d->read_bytes : 0;
            struct sender_info who;

            answer_read(sender, v, &e, req.at, req.length, cap,
                        (req.flags & DRIVES_REGION) != 0u);

            if (d != NULL && p != NULL && kosmos_sender(&who) == 0) {
                progcount_note(p, who.id, false, d->read_bytes - before, req.path);
            }
        }
    }
}

/* `caps`: its own endpoint, the USB driver's that reads, the console, the SATA
 * driver's that reads, the USB driver's that writes, the notification server
 * and the devices server. */
void drives_server(const long caps[7])
{
    const long endpoint = caps[0];
    struct sysinfo machine;
    unsigned long second = 0;
    uint64_t counter_second = 0;
    bool resting = true;
    long at;

    blocks = caps[1];
    console = caps[2];
    disks = caps[3];
    writes = caps[4];
    notify = caps[5];
    devices = caps[6];
    change_begin(&change_drive);

    if (kosmos_sysinfo(&machine) == 0) {
        second = machine.tick_hz;
        counter_second = machine.counter_hz;
    }

    /*
     * The region the driver copies sectors into, made once.
     *
     * Made here rather than per read because `BLOCK_OP_OPEN` is what gives
     * the driver a place to write, and a region per read would be a capability
     * created, sent, mapped and dropped on every partition table - which is
     * the shape of the bug that emptied the capability table on the sixteenth
     * read (`state.md`).
     */
    region_cap = kosmos_mem_create(REGION_PAGES);

    if (region_cap < 0) {
        say(console, "drives: no memory for its buffer\n");
        return;
    }

    at = kosmos_mem_map(region_cap);

    if (at < 0) {
        say(console, "drives: couldn't map its buffer\n");
        return;
    }

    region = stick_region = (uint8_t *)(uintptr_t)at;

    {
        struct block_reply rep;

        if (!blocks_call(BLOCK_OP_OPEN, 0u, 0u, 0u, region_cap, &rep)) {
            /*
             * A machine with no USB driver is a supported way to run, and is
             * how every display test runs. The server stays: it answers with
             * no volumes, which is what an empty `/Drives` should say, rather
             * than failing to start and taking the namespace's mount with it.
             */
            say(console, "drives: the USB driver refused its buffer; no USB "
                         "drives will show\n");
        } else {
            handle = rep.handle;
        }
    }

    /*
     * **And a region for the SATA driver**, the same way. A machine with no
     * SATA controller has a driver that answers no disks, so this asks and
     * is told; a refusal leaves `disks` unused and only the sticks listed.
     */
    if (disks >= 0) {
        struct block_reply rep;
        long disk_cap = kosmos_mem_create(REGION_PAGES);
        long disk_at = disk_cap < 0 ? -1 : kosmos_mem_map(disk_cap);

        if (disk_at < 0) {
            say(console, "drives: no memory for the disks' buffer; their "
                         "volumes won't show\n");
            disks = -1;
        } else {
            disk_region = (uint8_t *)(uintptr_t)disk_at;

            if (!blocks_call(BLOCK_OP_OPEN, DRIVES_UNIT_DISK, 0u, 0u, disk_cap, &rep)) {
                say(console, "drives: the SATA driver refused its buffer; this "
                             "computer's disks won't show\n");
                disks = -1;
            } else {
                disk_handle = rep.handle;
            }
        }
    }

    /*
     * **It says it is here**, once, before it serves.
     *
     * Three probes could not tell "the server answered with nothing" from
     * "no server was reached and the namespace made an empty answer up" -
     * `ns.list` returns the mount points below a path when nothing answers,
     * and returns them *successfully*. One line at startup settles that from
     * outside, the way every other server here says what it is.
     */
    /*
     * **Who init is**, read once while the process table is short: the
     * one process whose `DRIVES_OP_ATTACH` is taken. A table that does not
     * hold this process leaves it 0, and no attach is ever taken - NTFS
     * listed and not opened, rather than opened on anyone's say.
     */
    {
        static struct proc_info table[256];
        long n = kosmos_proctable(table, sizeof(table) / sizeof(table[0]));
        long self = kosmos_self();
        long i;

        for (i = 0; i < n; i++) {
            if ((long)table[i].id == self) {
                parent_id = table[i].parent;
                break;
            }
        }
    }

    read_words();
    say(console, "drives: serving /Drives\n");

    for (;;) {
        struct message msg;
        uint64_t sender = 0;
        bool kept;
        long cap, got;

        got = kosmos_receive(endpoint, &msg, &sender, 0, resting ? 0 : second);

        /* A stick left alone for a while is put away, so that one pulled out
         * then has lost nothing and says so. */
        if (got == NOTHING_CAME) {
            resting = !change_rest(QUIET_SECONDS * counter_second);
            continue;
        }

        if (got != 0) {
            return;
        }

        /* A capability that came with a message is this server's until it
         * lets it go - a region with a read, or anything a caller sent with
         * anything else - so every one is dropped once answered. */
        cap = msg.cap_plus_one ? (long)msg.cap_plus_one - 1 : -1;
        kept = false;
        answer(&msg, sender, cap, &kept);

        if (cap >= 0 && !kept) {
            (void)kosmos_cap_drop(cap);
        }

        resting = !change_rest(QUIET_SECONDS * counter_second);
    }
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DISKPROTO_H
#define KOSMOS_DISKPROTO_H

#include <stdint.h>

#include "deviceproto.h"

/*
 * The disk: `/Home`, a kfs volume, served by `user/servers/diskfs.c`
 * (`docs/diskfs.md` step 3).
 *
 * `ramproto.h`'s conventions, for `drivesproto.h`'s reason turned round: a
 * listing a page at a time from an offset, a read of bytes from an offset
 * with `more`, an error as a number the namespace puts into words. **A
 * protocol of its own** rather than `/Temporary`'s, because `/Temporary`
 * has `watch`, which the disk does not, and the disk has three things
 * `/Temporary` does not:
 *
 *   - **regions**: a read into a region handed with the request, and a
 *     write from one - a file's bytes never travel in a message
 *     (`CLAUDE.md`, control by message, data by shared memory), except the
 *     kilobyte a small read or write fits in;
 *   - **the disk itself** - `.super`, what it is and how full, `.device`,
 *     what it has cost, and `.format` - as structures of their own;
 *   - **attributes of any length**: a launcher's program and arguments do
 *     not fit `/Temporary`'s forty-eight characters, so attributes cross as
 *     the bytes `sys.pack` makes, which is also how they are stored.
 *
 * **Values are the namespace's.** `fs.write(path, table)` stores the table
 * packed, with a mark in front, and a read gives it back; the server stores
 * and returns bytes and never knows.
 */

#define DISK_OP_LIST      1u    /* a directory's names, in order, a page from
                                 * `offset`, or after the name in `u.data`:
                                 * a file removed between two pages then
                                 * hides no other */
#define DISK_OP_READ      2u    /* bytes from `offset`: into the region, or a page */
#define DISK_OP_WRITE     3u    /* a file replaced: from the region, or `u.data` */
#define DISK_OP_DELETE    4u
#define DISK_OP_RENAME    5u    /* to `u.to`: a name, or a path on this disk */
#define DISK_OP_MKDIR     6u
#define DISK_OP_GETATTR   7u    /* `node`, and the attributes a page from `offset` */
#define DISK_OP_SETATTR   8u    /* `u.data`: the changes, packed; "" removes */
#define DISK_OP_QUERY     9u    /* `u.data`: the terms, packed; paths a page at a time */
#define DISK_OP_SUPER    10u    /* `u.super` */
#define DISK_OP_DEVICE   11u    /* `u.device` */
#define DISK_OP_FORMAT   12u    /* `u.data`: the words that say it may */
#define DISK_OP_PROGRAMS 13u    /* `.programs`: `struct disk_program` rows from `offset` */

/*
 * **A folder that tells** (`docs/pulses.md` P4): `path` the folder, `offset`
 * the code, and the capability to pulse passed with the request. Every
 * later change of a name in it - written, made, deleted, renamed - pulses
 * that capability with the code. UNWATCH, the same code, takes it back;
 * each is the asker's own (`folderwatch.c`).
 */
#define DISK_OP_WATCH    14u
#define DISK_OP_UNWATCH  15u

/*
 * **A range of a file written** (`docs/diskfs.md`, *Writing at an offset*):
 * `bytes` from the region (or `length` of `u.data`) at `offset`, the file
 * grown when they end past it. With DISK_CREATE, made when it is not there.
 * Each piece is one transaction: a power cut leaves the file as it was
 * before that piece, or with it.
 */
#define DISK_OP_WRITE_AT 16u

/*
 * **What the disk was given, kept** (`docs/linux.md` L1b): a stick asked to
 * write out the cache it holds writes in - a sandbox's guest flushing its
 * disk. A commit already does this for the filesystem's own journal.
 */
#define DISK_OP_FLUSH    17u

/*
 * **How much room there is** (16 November 2026, for `statvfs`): the
 * filesystem's bytes in `size` and its free bytes in `bytes` - nothing
 * else, so any door may ask it, where SUPER, which names the device, is the
 * whole disk's only. WebKit sizes its disk cache from the free space, and
 * without an answer gave it none (`roadmap.md`, W4c's follow-ups).
 */
#define DISK_OP_ROOM     18u

/* A folder's rows from `offset`, written into the request's region as
 * `rowsproto.h` lays them out. `count` and `more` say how many and whether
 * another page follows from `offset`. */
#define DISK_OP_ROWS     19u

/*
 * A lock on `bytes` of a file from `offset`, 0 being all that follow, for
 * the process that asks (`docs/diskfs.md`, *Locks*): DISK_SHARED,
 * DISK_EXCLUSIVE, or neither to release it. DISK_ERR_LOCKED when another
 * process holds one in the way, and `offset`, `bytes`, `count` (the
 * process) and `more` (1: exclusive) then describe it. With DISK_ASK
 * nothing is taken. A lock ends with its process, or with the file.
 */
#define DISK_OP_LOCK     20u

/*
 * **A capability to part of the disk** (`docs/confine.md` C2). `u.data` holds
 * the paths, each "r" or "w", the path and a zero byte: folders or files the
 * new capability may read, or change as well. It comes with the reply, and
 * whoever holds it reaches nothing else, wherever it is passed. Every path
 * must be one the asker reaches itself, or DISK_ERR_DENIED.
 */
#define DISK_OP_NARROW   21u

/* Sent through such a capability by the process that asked for it: it is
 * process `offset`'s from now on, and ends with it instead of with the asker. */
#define DISK_OP_NARROW_FOR 22u

/* The paths process `offset` was given that way, as DISK_OP_NARROW takes
 * them, `length` bytes: none when it was given no part. `more` when there are
 * others, asked for with `flags` as the reply's `offset`. Answered only to
 * who reaches the whole disk. */
#define DISK_OP_HELD     23u

/* `path`, and everything in it, taken from process `offset` at once: `count`
 * says how many of the paths it was given went. For who reaches the whole disk. */
#define DISK_OP_TAKE     24u

/* The badges init puts on `/Home`'s capability itself, for the servers
 * whose folders `diskfs` knows: the keyring's `/Keyring`, the map tiles'
 * `/Home/Cache/Maps`, and the LLM server's `/Home/Models`. */
#define DISK_DOOR_KEYRING 1u
#define DISK_DOOR_MAPS    2u
#define DISK_DOOR_MODELS  3u
#define DISK_DOOR_PERMITS 4u    /* /Permissions, `permitd`'s */
#define DISK_DOOR_ANSWERS 5u    /* /Answers, the desktop's */

/* The request's region is the bytes: read into it, or written from it. */
#define DISK_REGION       1u
/* WRITE_AT: the file made when it is not there. */
#define DISK_CREATE       2u
/* WRITE_AT: the file ends where the bytes do - shorter or longer. */
#define DISK_CUT          4u
/*
 * WRITE_AT: **in place** (`docs/linux.md` L1b) - the bytes laid over the
 * blocks the file has, none taken, its size, extents and time unchanged,
 * and refused past its end. A sandbox's disk, which its guest writes over
 * a block at a time: written anew each time it would end in a piece a
 * write. Not a transaction - the guest's own filesystem keeps its journal,
 * as a disk's does - and not told to a folder's watchers, since nothing a
 * folder lists has changed.
 */
#define DISK_IN_PLACE     8u
/*
 * WRITE_AT: **over the file, when inside it** (Diego, 15 November 2026) -
 * a range that lies inside the file's size laid over the blocks it has,
 * as `DISK_IN_PLACE`, and its time set; past its end, or with
 * `DISK_CREATE` and no file, or with `DISK_CUT`, written anew as any
 * WRITE_AT is. A ported program's writes: a database rewrites its pages
 * where they are, and written anew each time inside a group of commits
 * they ended in hundreds of pieces (`testing.md` 18.836). A crash can tear
 * what such a write was laying down, which the program's own journal is
 * there for; that journal is kept by `fsync`, which commits the group.
 */
#define DISK_OVER        16u
/* LOCK's three. */
#define DISK_SHARED      32u
#define DISK_EXCLUSIVE   64u
#define DISK_ASK        128u

#define DISK_OK                 0u
#define DISK_ERR_BAD_OP         1u  /* no such operation, the wrong size, a path with no end */
#define DISK_ERR_NO_FS          2u  /* no filesystem this server can read */
#define DISK_ERR_RESERVED       3u  /* `.super`, `.device` or `.format` */
#define DISK_ERR_THE_DIRECTORY  4u  /* a read of a directory's own path */
#define DISK_ERR_DERIVED        5u  /* setattr of what a node *is*; its name in `u.data` */
#define DISK_ERR_NOT_FLAT       6u  /* attributes or terms that are not a flat table */
#define DISK_ERR_REGION         7u  /* no region with it, or one too small */
#define DISK_ERR_WORDS          8u  /* a format that did not say "yes, erase it" */
#define DISK_ERR_NO_DISK        9u  /* no disk; why in `u.data` */
#define DISK_ERR_ATTRS_BIG     10u  /* more attributes than a node holds */
#define DISK_ERR_SEARCH        11u  /* more folders than one query holds */
#define DISK_ERR_ANSWERS       12u  /* more answers than one query keeps */

/*
 * **A share's four** (`docs/sharing.md`, *A share is a disk*; the fourth
 * step N4's): a server that is not `/Home` says why in `u.data`, `length` bytes, and the
 * namespace shows those words - a mount's name in its own sentences, where
 * `/Home`'s numbers are put into words by the namespace.
 */
#define DISK_ERR_READ_ONLY     13u  /* "diego-mac's Projects is open read only" */
#define DISK_ERR_AWAY          14u  /* "diego-mac is not answering" */
#define DISK_ERR_DENIED        15u  /* the server refused this file to this account */
#define DISK_ERR_ALTERED       16u  /* an answer changed on the way: its signature or seal did not hold */

#define DISK_ERR_LOCKED        17u  /* another process holds a lock in the way */
#define DISK_ERR_NO_ROOM       18u  /* no more narrowings for this program */

/*
 * And the filesystem's own refusals, as `DISK_ERR_KFS` plus `-KFS_E_*`
 * (`user/servers/kfs.h`): "no such file", "that name is taken", "the disk
 * is full" and the rest, one number each.
 */
#define DISK_ERR_KFS           32u

#define DISK_KIND_FILE    1u    /* kfs's own numbers */
#define DISK_KIND_DIR     2u
#define DISK_KIND_DEVICE  3u    /* `.super` and its siblings, and the root */

/*
 * **A path is 512 bytes**, twice `/Temporary`'s: a disk holds folders deep
 * enough for a whole path of names of sixty-four characters to pass 256.
 * Ends with a zero byte inside the field, or the request is refused.
 */
#define DISK_PATH_MAX   512u
#define DISK_DATA_MAX  1024u

/*
 * How a stick's `/Home` was found, a count of looks that stopped at each
 * step - the steps the namespace names (`STEPS` beside `disk_request`).
 */
#define DISK_STICK_STEPS 11u

struct disk_request {
    uint32_t op;
    uint32_t flags;             /* DISK_REGION */
    uint64_t offset;            /* a page's first entry; a read's first byte */
    uint64_t bytes;             /* into or from the region: how many */
    uint32_t length;            /* bytes of `u` in use */
    uint32_t reserved;
    char     path[DISK_PATH_MAX];

    union {
        char data[DISK_DATA_MAX];
        char to[DISK_PATH_MAX];
    } u;
};

/* What a node is: `getattr`'s facts, read out of the inode. */
struct disk_node {
    uint32_t kind;              /* DISK_KIND_* */
    uint32_t extents;
    uint64_t size;
    uint64_t mtime;             /* the stamp */
    uint64_t modified;          /* seconds since 1970, when `dated` */
    uint32_t dated;
    uint32_t created;           /* seconds since 1970 it was made, or 0: not known (kfs 2) */
};

/* `.super`: the disk and the filesystem on it. */
struct disk_super {
    uint64_t sectors;
    uint64_t bytes;
    uint32_t sector_size;
    uint32_t present;           /* there is a disk */
    uint32_t formatted;         /* with a filesystem this server reads */
    uint32_t free_known;        /* `free_blocks` was counted; else `free_why` */
    uint64_t free_blocks;

    /* The superblock, when `formatted`. */
    uint32_t magic, version, block_size, blocks;
    uint32_t bitmap_at, bitmap_blocks, inodes_at, inode_count;
    uint32_t journal_at, data_at;
    uint64_t created;

    /* A stick's `/Home`: whether one was looked for, and how that went. */
    uint32_t searched;
    uint32_t looks;
    uint32_t stops[DISK_STICK_STEPS];
    uint32_t reserved;
    uint64_t first, found;      /* counter ticks: the first look, and the one that found it */

    char why[128];              /* not present, or not formatted: why */
    char where[128];            /* which partition, on which stick */
    char flush_why[96];         /* the stick's refusal of a flush */
    char free_why[96];
};

/*
 * `.device`: what the device has cost this server so far.
 *
 * A share's (smbfs): `reads` and `read_bytes` are SMB READs and what they
 * brought, `read_counter_ticks` the time callers waited on them;
 * `cache_hits` the questions about names answered from memory and
 * `cache_misses` the folders asked of the server; and the last four are
 * the network's - every SMB request sent, the folder listings asked for,
 * the requests those took and the time they took.
 */
/* `struct disk_device` is in `deviceproto.h`: every drive's server answers
 * `.device` in it, whatever its own protocol (`docs/diskmonitor.md`). */

struct disk_reply {
    uint32_t error;
    uint32_t more;              /* another page follows, from `offset` */
    uint32_t count;             /* names in the page */
    uint32_t length;            /* bytes of `u.data` */
    uint64_t offset;            /* where the next page starts */
    uint64_t bytes;             /* read into, or written from, the region */
    uint64_t size;              /* the file's size, on a read */
    struct disk_node node;      /* getattr */

    /*
     * A read's bytes; getattr's attributes, packed, a page; a page of names
     * or paths, each ending in a zero byte; a refused name; or the disk.
     */
    union {
        char data[DISK_DATA_MAX];
        struct disk_super super;
        struct disk_device device;
    } u;

    /*
     * **Whether the answer is as it was last heard** (`docs/sharing.md`
     * step N3): a listing or a node's facts from a share's server that did
     * not answer within its bound, given from memory - and how long ago
     * that server last answered anything, in milliseconds, so no clock's
     * ticks cross. `/Home` always answers fresh and sets neither. After
     * `u`, so a reader of the fields before it reads them where it did.
     */
    uint32_t heard;             /* 1: from memory, the server silent */
    uint32_t reserved2;
    uint64_t heard_ms;          /* how long since the server last answered */
};

_Static_assert(sizeof(struct disk_node) == 40, "disk_node has no padding");
_Static_assert(sizeof(struct disk_super) <= DISK_DATA_MAX,
               "disk_super fits where a page of bytes does");
_Static_assert(sizeof(struct disk_request) <= 2048,
               "a disk request must fit in one message");
_Static_assert(sizeof(struct disk_reply) == 1120,
               "a disk reply is the size the namespace unpacks");
_Static_assert(sizeof(struct disk_reply) <= 2048,
               "a disk reply must fit in one message");

#endif /* KOSMOS_DISKPROTO_H */

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_NTFSPROTO_H
#define KOSMOS_NTFSPROTO_H

#include <stdint.h>

#include "drivesproto.h"

/*
 * **The NTFS server, as the drive server asks it** (`docs/drives.md`,
 * *NTFS*; daily driver 8, piece 3).
 *
 * `/Drives` is one server's prefix (`drivesproto.h` says why), and it stays
 * so: a program asks the drive server about a volume on a stick whatever
 * the stick's filesystem is. For an NTFS volume the drive server passes the
 * question on - **the same `drives_request`**, its path made the volume's
 * own, with where the volume is beside it - and the answer comes back as
 * the same `drives_reply`, which the drive server hands to the program as
 * it came. So NTFS adds no operation a program can see; it adds a server
 * the drive server can ask.
 *
 * **Why a server of its own, rather than a library in the drive server.**
 * `libntfs-3g` is twenty-five thousand lines of somebody else's C that
 * reads a filesystem off a stick a stranger may have handed over, and it
 * is ported code that stands on the POSIX layer, which Kosmos's own servers
 * never link (CLAUDE.md). As a process of its own, in an image of its own
 * (`ntfs.elf`), it holds the USB driver's read endpoint and nothing else: a
 * volume made to break it breaks a process that can read sticks and do
 * nothing more.
 *
 * **Read only, three ways over.** This process is given the read endpoint
 * and never the write one; the library is mounted `NTFS_MNT_RDONLY`; and its
 * device has no way to send a write (`kosmos_volume.c`).
 */

/*
 * `DRIVES_OP_LIST`, `_GETATTR` and `_READ` with a region pass through as
 * they are. `NTFS_OP_FACTS` is the drive server's own question, asked when
 * it scans: the volume's label and how full it is, which NTFS keeps in
 * files (`$Volume`, `$Bitmap`) rather than in its boot sector, so only
 * something that reads the filesystem can say.
 */
#define NTFS_OP_FACTS   100u

/*
 * Where the volume is: `unit` as the USB driver numbers drives - or, with
 * DRIVES_UNIT_DISK set (`drivesproto.h`), as the SATA driver numbers the
 * computer's own disks, which the server reads through the endpoint init
 * gave it fourth - and its first sector and length on that drive. A unit is never given out twice
 * (`blockproto.h`), so `unit` and `first` together name one volume for as
 * long as it is plugged in - and the server keeps it mounted by them.
 */
struct ntfs_request {
    uint32_t unit;
    uint32_t reserved;
    uint64_t first;
    uint64_t sectors;
    struct drives_request req;
};

/* `NTFS_OP_FACTS`'s answer, in `drives_reply.u.data`. */
struct ntfs_facts {
    char     label[DRIVES_NAME_BYTES];  /* UTF-8; empty if it has none */
    uint64_t bytes;
    uint64_t free_bytes;                /* counted from $Bitmap: exact */
};

_Static_assert(sizeof(struct ntfs_request) <= 2048,
               "an NTFS request must fit in one message");
_Static_assert(sizeof(struct ntfs_facts) <= DRIVES_DATA_MAX,
               "an NTFS volume's facts must fit in a reply's data");

#endif /* KOSMOS_NTFSPROTO_H */

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_NTFS_VOLUME_H
#define KOSMOS_NTFS_VOLUME_H

/*
 * **An NTFS volume, read through `libntfs-3g`** - the seam between the two
 * halves of the NTFS server (`docs/drives.md`, *NTFS*).
 *
 * `kosmos_volume.c` is ported code's side: it includes the library and the
 * POSIX layer it was written for. `user/servers/ntfs.c` is Kosmos's: it takes
 * the messages, and includes neither (CLAUDE.md, *the POSIX names are
 * allowed inside a process, for ported code*). Everything that crosses is in
 * this header, and is plain C - so the same seam is compiled on the Mac
 * against an image file (`tools/test_ntfsvolume.c`) and on Kosmos against a
 * stick.
 *
 * **Read only, by construction as well as by flag.** The volume is mounted
 * `NTFS_MNT_RDONLY`, and the device under it has no way to write: a
 * `kntfs_source` can only read sectors, and the device's write operations
 * refuse with EROFS before anything could be sent.
 */

#include <stdbool.h>
#include <stdint.h>

/* Sectors as a volume's device reads them: 512 bytes, as the USB driver's. */
#define KNTFS_SECTOR        512u

/* A name as `/Drives` carries one, its terminator included
 * (`DRIVES_NAME_BYTES`): longer names are cut, as FAT's are. */
#define KNTFS_NAME_BYTES     64u

/*
 * Where a volume's sectors come from: `read` puts `count` sectors from
 * `lba` - counted from the volume's first, not the drive's - at `into`, and
 * says whether they arrived. `count` is never more than `most`.
 */
struct kntfs_source {
    bool   (*read)(void *ctx, uint64_t lba, uint32_t count, void *into);
    void    *ctx;
    uint64_t sectors;           /* the volume's length */
    uint32_t most;              /* sectors in one `read`, at most */
};

/* What went wrong, as `/Drives` says it (`DRIVES_ERR_*` in `ntfs.c`). */
enum kntfs_error {
    KNTFS_OK = 0,
    KNTFS_NO_PATH,              /* no such directory or file */
    KNTFS_NOT_DIR,              /* a listing of something that is not one */
    KNTFS_DEVICE,               /* the stick would not read */
    KNTFS_DAMAGED,              /* the library found the volume wrong */
    KNTFS_UNREADABLE,           /* a file the library will not read: EFS */
};

struct kntfs_facts {
    char     label[KNTFS_NAME_BYTES];   /* $Volume's name, UTF-8; "" if none */
    uint64_t bytes;                     /* clusters times their size */
    uint64_t free_bytes;                /* counted from $Bitmap */
};

struct kntfs_entry {
    char     name[KNTFS_NAME_BYTES];    /* UTF-8, cut to fit */
    uint64_t size;                      /* bytes; 0 for a directory */
    bool     directory;
};

struct kntfs_volume;

/* The library's own lines, when it has one to say - its errors, which a
 * person looking at the log should see. Nothing is said until this is set. */
void kntfs_say_with(void (*say)(const char *line));

/* The volume `source` holds, mounted read only, or NULL and why. */
struct kntfs_volume *kntfs_mount(const struct kntfs_source *source,
                                 enum kntfs_error *why);
void kntfs_unmount(struct kntfs_volume *v);

/* Its name and how full it is. Free space is counted once, at the mount. */
void kntfs_facts(const struct kntfs_volume *v, struct kntfs_facts *out);

/*
 * `path` is inside the volume, `Italy/roma.txt`, without a leading slash;
 * empty is the root. Its components are UTF-8 and are matched as Windows
 * matches them, without regard to case.
 */
enum kntfs_error kntfs_stat(struct kntfs_volume *v, const char *path,
                            uint64_t *size, bool *directory);

/*
 * A page of the directory `path`: the entries after the first `skip`, up to
 * `most` of them, into `out`. `*more` says whether another follows. `.` and
 * `..` are not entries, nor are NTFS's own files in the root (`$MFT` and
 * the rest), nor the short DOS name Windows keeps beside a long one.
 */
enum kntfs_error kntfs_list(struct kntfs_volume *v, const char *path,
                            uint32_t skip, struct kntfs_entry *out,
                            uint32_t most, uint32_t *count, bool *more);

/* Up to `length` bytes of the file `path` from `at`, into `into`; `*got` is
 * how many, and `*size` the file's whole length. */
enum kntfs_error kntfs_read(struct kntfs_volume *v, const char *path,
                            uint64_t at, void *into, uint32_t length,
                            uint32_t *got, uint64_t *size);

#endif /* KOSMOS_NTFS_VOLUME_H */

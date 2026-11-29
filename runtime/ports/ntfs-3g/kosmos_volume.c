/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **An NTFS volume, read through `libntfs-3g`** - ported code's half of the
 * NTFS server (`kosmos_volume.h` says why there are two).
 *
 * `libntfs-3g` reads a device through a table of operations
 * (`struct ntfs_device_operations`), and that table is all of what Kosmos
 * has to supply: Linux's is `unix_io.c` over a file descriptor, and this
 * one is over a `kntfs_source`, which on Kosmos is the USB driver's READ
 * (`user/servers/ntfs.c`) and on the Mac an image file (`tools/ntfsls.c`).
 * The library is vendored untouched (`runtime/upstream/ntfs-3g/`); nothing
 * here reaches into it past its headers.
 *
 * **Two kinds of read, and two ways to answer them.** The library reads
 * the filesystem's own structures in pieces far smaller than a transfer -
 * a 1 KB MFT record, a 4 KB index block - over and over as it walks a path,
 * and a file's data in whole runs. So a small read is answered from blocks
 * of 64 KB kept by least recent use (`BLOCK_SECTORS`, `BLOCKS`): the MFT's
 * records sit together and an index's blocks near each other, and a walk
 * down a path is then a handful of transfers rather than one a step. A read
 * of a block or more that begins on a sector goes straight to the caller
 * in transfers of `most` - a film is not copied twice, and does not push
 * the MFT out. The blocks are small rather than a transfer each because a
 * cold read of metadata is what a person waits for: 64 KB from a USB 2
 * stick is about two milliseconds, and a megabyte thirty.
 */

#include "config.h"

#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>

#include "types.h"
#include "attrib.h"
#include "device.h"
#include "dir.h"
#include "inode.h"
#include "layout.h"
#include "logging.h"
#include "unistr.h"
#include "volume.h"

#include "kosmos_volume.h"

#define BLOCK_SECTORS   128u                    /* 64 KB */
#define BLOCK_BYTES     (BLOCK_SECTORS * KNTFS_SECTOR)
#define BLOCKS          32u                     /* 2 MB kept, a volume */

struct block {
    uint64_t      first;        /* its first sector; meaningless while `count` is 0 */
    uint32_t      count;        /* sectors in it, fewer at the volume's end */
    unsigned long used;         /* when it was last read from */
    uint8_t      *bytes;
};

struct kntfs_volume {
    struct kntfs_source source;
    struct ntfs_device *dev;
    ntfs_volume        *vol;
    s64                 position;   /* the device's, for `read` and `seek` */

    struct block        blocks[BLOCKS];
    uint8_t            *held;       /* every block's bytes, in one */
    unsigned long       clock;

    uint64_t            free_bytes;
};

/* ---- The device: sectors from the source ---- */

static s64 volume_bytes(const struct kntfs_volume *v)
{
    return (s64)(v->source.sectors * KNTFS_SECTOR);
}

/* The block holding sector `lba`, read if it is not kept: NULL if the
 * stick would not read it. */
static struct block *block_of(struct kntfs_volume *v, uint64_t lba)
{
    uint64_t first = lba - lba % BLOCK_SECTORS;
    struct block *b = &v->blocks[0];
    uint64_t want;
    unsigned i;

    for (i = 0; i < BLOCKS; i++) {
        if (v->blocks[i].count != 0u && v->blocks[i].first == first) {
            v->blocks[i].used = ++v->clock;
            return &v->blocks[i];
        }

        if (v->blocks[i].used < b->used) {
            b = &v->blocks[i];
        }
    }

    want = v->source.sectors - first;

    if (want > BLOCK_SECTORS) {
        want = BLOCK_SECTORS;
    }

    b->count = 0u;

    if (!v->source.read(v->source.ctx, first, (uint32_t)want, b->bytes)) {
        return NULL;
    }

    b->first = first;
    b->count = (uint32_t)want;
    b->used = ++v->clock;
    return b;
}

/* `count` bytes from `offset`. A read that runs past the volume's end stops
 * there, as a file's does. */
static s64 dev_pread(struct ntfs_device *dev, void *buf, s64 count, s64 offset)
{
    struct kntfs_volume *v = dev->d_private;
    uint8_t *to = buf;
    s64 done = 0;

    if (offset < 0 || count < 0) {
        errno = EINVAL;
        return -1;
    }

    if (offset >= volume_bytes(v)) {
        return 0;
    }

    if (count > volume_bytes(v) - offset) {
        count = volume_bytes(v) - offset;
    }

    while (done < count) {
        uint64_t at = (uint64_t)(offset + done);
        uint64_t lba = at / KNTFS_SECTOR;
        uint64_t left = (uint64_t)(count - done);
        uint64_t n;

        /* A block or more, on a sector: straight to the caller. */
        if (at % KNTFS_SECTOR == 0u && left >= BLOCK_BYTES) {
            uint64_t sectors = left / KNTFS_SECTOR;

            if (sectors > v->source.most) {
                sectors = v->source.most;
            }

            if (!v->source.read(v->source.ctx, lba, (uint32_t)sectors, to + done)) {
                errno = EIO;
                return done > 0 ? done : -1;
            }

            done += (s64)(sectors * KNTFS_SECTOR);
            continue;
        }

        {
            struct block *b = block_of(v, lba);
            uint64_t from, in_block;

            if (b == NULL) {
                errno = EIO;
                return done > 0 ? done : -1;
            }

            from = at - b->first * KNTFS_SECTOR;
            in_block = (uint64_t)b->count * KNTFS_SECTOR - from;
            n = left < in_block ? left : in_block;
            memcpy(to + done, b->bytes + from, (size_t)n);
        }

        done += (s64)n;
    }

    return done;
}

static int dev_open(struct ntfs_device *dev, int flags)
{
    (void)flags;

    /* Read only whatever the library asked for: the source cannot write. */
    NDevSetReadOnly(dev);
    NDevSetOpen(dev);
    return 0;
}

static int dev_close(struct ntfs_device *dev)
{
    NDevClearOpen(dev);
    return 0;
}

static s64 dev_seek(struct ntfs_device *dev, s64 offset, int whence)
{
    struct kntfs_volume *v = dev->d_private;
    s64 to;

    switch (whence) {
    case SEEK_SET: to = offset; break;
    case SEEK_CUR: to = v->position + offset; break;
    case SEEK_END: to = volume_bytes(v) + offset; break;
    default:
        errno = EINVAL;
        return -1;
    }

    if (to < 0) {
        errno = EINVAL;
        return -1;
    }

    v->position = to;
    return to;
}

static s64 dev_read(struct ntfs_device *dev, void *buf, s64 count)
{
    struct kntfs_volume *v = dev->d_private;
    s64 got = dev_pread(dev, buf, count, v->position);

    if (got > 0) {
        v->position += got;
    }

    return got;
}

/* There is no way to write: refused before anything could be sent. */
static s64 dev_write(struct ntfs_device *dev, const void *buf, s64 count)
{
    (void)dev; (void)buf; (void)count;
    errno = EROFS;
    return -1;
}

static s64 dev_pwrite(struct ntfs_device *dev, const void *buf, s64 count,
                      s64 offset)
{
    (void)dev; (void)buf; (void)count; (void)offset;
    errno = EROFS;
    return -1;
}

static int dev_sync(struct ntfs_device *dev)
{
    (void)dev;
    return 0;
}

static int dev_stat(struct ntfs_device *dev, struct stat *buf)
{
    struct kntfs_volume *v = dev->d_private;

    memset(buf, 0, sizeof(*buf));
    buf->st_mode = S_IFBLK;
    buf->st_size = volume_bytes(v);
    return 0;
}

/* No ioctls: the library asks one for a size or a geometry and, refused,
 * reads them off the boot sector. */
static int dev_ioctl(struct ntfs_device *dev, unsigned long request, void *argp)
{
    (void)dev; (void)request; (void)argp;
    errno = ENOTTY;
    return -1;
}

static struct ntfs_device_operations kosmos_io_ops = {
    .open   = dev_open,
    .close  = dev_close,
    .seek   = dev_seek,
    .read   = dev_read,
    .write  = dev_write,
    .pread  = dev_pread,
    .pwrite = dev_pwrite,
    .sync   = dev_sync,
    .stat   = dev_stat,
    .ioctl  = dev_ioctl,
};

/*
 * `volume.c`'s `ntfs_mount` opens a device by name through Unix's table,
 * and is the one reference to it. Kosmos mounts with `ntfs_device_mount`
 * and its own table, so this name is only kept for the link - and is this
 * table, so a path through `ntfs_mount` would still be read only.
 */
struct ntfs_device_operations ntfs_device_unix_io_ops = {
    .open   = dev_open,
    .close  = dev_close,
    .seek   = dev_seek,
    .read   = dev_read,
    .write  = dev_write,
    .pread  = dev_pread,
    .pwrite = dev_pwrite,
    .sync   = dev_sync,
    .stat   = dev_stat,
    .ioctl  = dev_ioctl,
};

/* ---- What the library says ---- */

static void (*say_line)(const char *line);

static int say_handler(const char *function, const char *file, int line,
                       u32 level, void *data, const char *format, va_list args)
{
    char text[200];
    int n;

    (void)function; (void)file; (void)line; (void)level; (void)data;

    if (say_line == NULL) {
        return 0;
    }

    n = snprintf(text, sizeof(text), "ntfs: ");

    if (n < 0 || (size_t)n >= sizeof(text)) {
        return 0;
    }

    (void)vsnprintf(text + n, sizeof(text) - (size_t)n, format, args);
    say_line(text);
    return 0;
}

void kntfs_say_with(void (*say)(const char *line))
{
    say_line = say;
    ntfs_log_set_handler(say ? say_handler : ntfs_log_handler_null);
    ntfs_log_clear_levels(~0u);
    ntfs_log_set_levels(NTFS_LOG_LEVEL_CRITICAL | NTFS_LOG_LEVEL_ERROR
                        | NTFS_LOG_LEVEL_PERROR);
}

/* ---- The volume ---- */

static enum kntfs_error from_errno(int e)
{
    switch (e) {
    case ENOENT:    return KNTFS_NO_PATH;
    case ENOTDIR:   return KNTFS_NOT_DIR;
    case EIO:       return KNTFS_DEVICE;
    case EACCES:
    case EOPNOTSUPP: return KNTFS_UNREADABLE;
    default:        return KNTFS_DAMAGED;
    }
}

struct kntfs_volume *kntfs_mount(const struct kntfs_source *source,
                                 enum kntfs_error *why)
{
    struct kntfs_volume *v;

    *why = KNTFS_DAMAGED;

    if (source == NULL || source->read == NULL || source->most == 0u
        || source->sectors == 0u) {
        return NULL;
    }

    v = calloc(1, sizeof(*v));

    if (v == NULL) {
        return NULL;
    }

    v->source = *source;
    v->held = malloc((size_t)BLOCKS * BLOCK_BYTES);

    if (v->held == NULL) {
        free(v);
        return NULL;
    }

    for (unsigned i = 0; i < BLOCKS; i++) {
        v->blocks[i].bytes = v->held + (size_t)i * BLOCK_BYTES;
    }

    v->dev = ntfs_device_alloc("kosmos", 0, &kosmos_io_ops, v);

    if (v->dev == NULL) {
        free(v->held);
        free(v);
        return NULL;
    }

    errno = 0;
    v->vol = ntfs_device_mount(v->dev, NTFS_MNT_RDONLY);

    if (v->vol == NULL) {
        *why = errno == EIO ? KNTFS_DEVICE : KNTFS_DAMAGED;
        ntfs_device_free(v->dev);
        free(v->held);
        free(v);
        return NULL;
    }

    /*
     * **As Windows matches names, and as the volume spells them.** The
     * library has one switch for both: told to ignore case, it matches
     * `Hello.TXT` to `hello.txt` - and lowers every name it lists. So the
     * table it needs is built here, once, and the volume is left
     * case-sensitive, and made blind to case only while a path is looked up
     * (`open_path`). One request at a time reaches it, so nothing sees the
     * switch half way.
     */
    if (ntfs_set_ignore_case(v->vol) == 0) {
        NVolSetCaseSensitive(v->vol);
    }

    if (ntfs_volume_get_free_space(v->vol) == 0 && v->vol->free_clusters >= 0) {
        v->free_bytes = (uint64_t)v->vol->free_clusters * v->vol->cluster_size;
    }

    *why = KNTFS_OK;
    return v;
}

void kntfs_unmount(struct kntfs_volume *v)
{
    if (v == NULL) {
        return;
    }

    /* `ntfs_umount` frees the device with the volume. */
    (void)ntfs_umount(v->vol, TRUE);
    free(v->held);
    free(v);
}

/* `from` as UTF-8, cut to fit `to` at a character's edge. */
static void name_into(char *to, const char *from)
{
    size_t n = strlen(from);

    if (n >= KNTFS_NAME_BYTES) {
        n = KNTFS_NAME_BYTES - 1u;

        while (n > 0u && ((unsigned char)from[n] & 0xC0u) == 0x80u) {
            n--;
        }
    }

    memcpy(to, from, n);
    to[n] = '\0';
}

void kntfs_facts(const struct kntfs_volume *v, struct kntfs_facts *out)
{
    memset(out, 0, sizeof(*out));
    name_into(out->label, v->vol->vol_name ? v->vol->vol_name : "");
    out->bytes = (uint64_t)v->vol->nr_clusters * v->vol->cluster_size;
    out->free_bytes = v->free_bytes;
}

static ntfs_inode *open_path(struct kntfs_volume *v, const char *path,
                             enum kntfs_error *why)
{
    ntfs_inode *ni;

    errno = 0;

    if (v->vol->locase != NULL) {
        NVolClearCaseSensitive(v->vol);
    }

    ni = ntfs_pathname_to_inode(v->vol, NULL, path);
    NVolSetCaseSensitive(v->vol);

    if (ni == NULL) {
        *why = errno ? from_errno(errno) : KNTFS_NO_PATH;
    }

    return ni;
}

static bool is_directory(const ntfs_inode *ni)
{
    return (ni->mrec->flags & MFT_RECORD_IS_DIRECTORY) != 0;
}

enum kntfs_error kntfs_stat(struct kntfs_volume *v, const char *path,
                            uint64_t *size, bool *directory)
{
    enum kntfs_error why = KNTFS_OK;
    ntfs_inode *ni = open_path(v, path, &why);

    if (ni == NULL) {
        return why;
    }

    *directory = is_directory(ni);
    *size = *directory ? 0u : (uint64_t)ni->data_size;
    (void)ntfs_inode_close(ni);
    return KNTFS_OK;
}

/* One page of a listing, as `ntfs_readdir` hands entries over. */
struct page {
    bool                root;
    uint32_t            skip;
    uint32_t            seen;
    uint32_t            most;
    uint32_t            count;
    bool                more;
    struct kntfs_entry *out;
    MFT_REF             mref[64];
};

static int fill(void *dirent, const ntfschar *name, const int name_len,
                const int name_type, const s64 pos, const MFT_REF mref,
                const unsigned dt_type)
{
    struct page *p = dirent;
    char *utf8 = NULL;

    (void)pos;

    /* The short name Windows keeps beside a long one is the same file. */
    if (name_type == FILE_NAME_DOS) {
        return 0;
    }

    /* NTFS's own files, `$MFT` to `$Extend`, are the volume's, not the
     * person's - and the first sixteen records are reserved to them. */
    if (p->root && MREF(mref) < FILE_first_user) {
        return 0;
    }

    if (ntfs_ucstombs(name, name_len, &utf8, 0) < 0 || utf8 == NULL) {
        return 0;
    }

    if (strcmp(utf8, ".") == 0 || strcmp(utf8, "..") == 0) {
        free(utf8);
        return 0;
    }

    if (p->seen++ < p->skip) {
        free(utf8);
        return 0;
    }

    if (p->count >= p->most) {
        free(utf8);
        p->more = true;
        return 1;               /* stops the walk */
    }

    name_into(p->out[p->count].name, utf8);
    p->out[p->count].directory = dt_type == NTFS_DT_DIR;
    p->out[p->count].size = 0u;
    p->mref[p->count] = mref;
    p->count++;
    free(utf8);
    return 0;
}

enum kntfs_error kntfs_list(struct kntfs_volume *v, const char *path,
                            uint32_t skip, struct kntfs_entry *out,
                            uint32_t most, uint32_t *count, bool *more)
{
    enum kntfs_error why = KNTFS_OK;
    struct page page;
    ntfs_inode *dir = open_path(v, path, &why);
    s64 pos = 0;
    uint32_t i;

    *count = 0u;
    *more = false;

    if (dir == NULL) {
        return why;
    }

    if (!is_directory(dir)) {
        (void)ntfs_inode_close(dir);
        return KNTFS_NOT_DIR;
    }

    memset(&page, 0, sizeof(page));
    page.root = dir->mft_no == FILE_root;
    page.skip = skip;
    page.most = most < 64u ? most : 64u;
    page.out = out;

    errno = 0;

    if (ntfs_readdir(dir, &pos, &page, fill) != 0 && !page.more) {
        why = from_errno(errno);
        (void)ntfs_inode_close(dir);
        return why;
    }

    (void)ntfs_inode_close(dir);

    /* Sizes after the walk, which holds the directory's index while it
     * runs: a file's length is its $DATA's, and opening its record is how
     * to reach it. */
    for (i = 0; i < page.count; i++) {
        if (!out[i].directory) {
            ntfs_inode *ni = ntfs_inode_open(v->vol, page.mref[i]);

            if (ni != NULL) {
                out[i].size = (uint64_t)ni->data_size;
                (void)ntfs_inode_close(ni);
            }
        }
    }

    *count = page.count;
    *more = page.more;
    return KNTFS_OK;
}

enum kntfs_error kntfs_read(struct kntfs_volume *v, const char *path,
                            uint64_t at, void *into, uint32_t length,
                            uint32_t *got, uint64_t *size)
{
    enum kntfs_error why = KNTFS_OK;
    ntfs_inode *ni = open_path(v, path, &why);
    ntfs_attr *na;
    s64 n;

    *got = 0u;
    *size = 0u;

    if (ni == NULL) {
        return why;
    }

    /* A directory has no bytes to give, as on FAT. */
    if (is_directory(ni)) {
        (void)ntfs_inode_close(ni);
        return KNTFS_NOT_DIR;
    }

    errno = 0;
    na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);

    if (na == NULL) {
        why = from_errno(errno);
        (void)ntfs_inode_close(ni);
        return why;
    }

    *size = (uint64_t)na->data_size;

    if (at < *size) {
        uint64_t want = *size - at;

        if (want > length) {
            want = length;
        }

        /* Sparse runs and compressed ones are the library's to expand. */
        errno = 0;
        n = ntfs_attr_pread(na, (s64)at, (s64)want, into);

        if (n < 0) {
            why = from_errno(errno);
        } else {
            *got = (uint32_t)n;
        }
    }

    ntfs_attr_close(na);
    (void)ntfs_inode_close(ni);
    return why;
}

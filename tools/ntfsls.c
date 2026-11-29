/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * An NTFS volume inside an image file, read on this Mac through the same
 * seam the NTFS server reads a stick through (`runtime/ports/ntfs-3g/
 * kosmos_volume.c`, over `libntfs-3g` built for the host), so
 * `tools/test_ntfs.py` can hold it to the files `ntfscp` put there.
 *
 *   ntfsls IMAGE SECTOR               the label, the size, the free space,
 *                                     then every directory and file: sizes
 *                                     and a 64-bit FNV-1a of each file
 *   ntfsls IMAGE SECTOR --find PATH   one entry, found as Windows finds a
 *                                     name - without regard to case
 *   ntfsls IMAGE SECTOR --page PATH SKIP MOST
 *                                     one page of a listing, as `/Drives`
 *                                     asks for one
 *
 * SECTOR is where the volume begins, counted in 512-byte sectors. Reads go
 * through a `kntfs_source` of `MOST` sectors at a time, the USB driver's
 * transfer, and every one is counted - so the test can see the transfer the
 * seam keeps doing its job.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "../runtime/ports/ntfs-3g/kosmos_volume.h"

#define MOST 2048u              /* BLOCK_TRANSFER_MOST / 512 */

static FILE *image;
static long long base;
static unsigned long reads;

static void die(const char *what, const char *why)
{
    fprintf(stderr, "ntfsls: %s: %s\n", what, why);
    exit(1);
}

static bool read_image(void *ctx, uint64_t lba, uint32_t count, void *into)
{
    (void)ctx;

    if (count == 0u || count > MOST) {
        die("a read", "asked for more than one transfer");
    }

    reads++;
    return fseeko(image, (off_t)(base + (long long)lba * KNTFS_SECTOR), SEEK_SET) == 0
        && fread(into, KNTFS_SECTOR, count, image) == count;
}

static void say(const char *line)
{
    fprintf(stderr, "%s", line);
}

static const char *error_name(enum kntfs_error e)
{
    switch (e) {
    case KNTFS_OK:         return "ok";
    case KNTFS_NO_PATH:    return "no such path";
    case KNTFS_NOT_DIR:    return "not a directory";
    case KNTFS_DEVICE:     return "the device would not read";
    case KNTFS_DAMAGED:    return "damaged";
    case KNTFS_UNREADABLE: return "unreadable";
    }
    return "?";
}

/* The file's bytes, in pieces the size a region read takes, hashed. */
static uint64_t hash_of(struct kntfs_volume *v, const char *path, uint64_t size,
                        unsigned long *pieces)
{
    static uint8_t buf[1u << 20];
    uint64_t h = 0xcbf29ce484222325ull, at = 0;

    *pieces = 0;

    while (at < size) {
        uint32_t got = 0;
        uint64_t whole = 0;
        enum kntfs_error e = kntfs_read(v, path, at, buf, sizeof(buf), &got, &whole);
        uint32_t i;

        if (e != KNTFS_OK) {
            die(path, error_name(e));
        }

        if (whole != size || got == 0u) {
            die(path, "read short");
        }

        for (i = 0; i < got; i++) {
            h = (h ^ buf[i]) * 0x100000001b3ull;
        }

        at += got;
        (*pieces)++;
    }

    return h;
}

static void walk(struct kntfs_volume *v, const char *path)
{
    struct kntfs_entry page[12];
    uint32_t skip = 0;

    for (;;) {
        uint32_t count = 0, i;
        bool more = false;
        enum kntfs_error e = kntfs_list(v, path, skip, page, 12u, &count, &more);

        if (e != KNTFS_OK) {
            die(path, error_name(e));
        }

        for (i = 0; i < count; i++) {
            char child[1024];

            snprintf(child, sizeof(child), "%s%s%s", path, path[0] ? "/" : "",
                     page[i].name);

            if (page[i].directory) {
                printf("dir  %s\n", child);
                walk(v, child);
            } else {
                unsigned long pieces;
                uint64_t h = hash_of(v, child, page[i].size, &pieces);

                printf("file %s %llu %016llx\n", child,
                       (unsigned long long)page[i].size, (unsigned long long)h);
            }
        }

        if (!more) {
            break;
        }

        skip += count;
    }
}

int main(int argc, char **argv)
{
    struct kntfs_source source;
    struct kntfs_volume *v;
    struct kntfs_facts facts;
    enum kntfs_error why;
    struct stat st;

    if (argc < 3) {
        fprintf(stderr, "usage: ntfsls IMAGE SECTOR [--find PATH | --page PATH SKIP MOST]\n");
        return 2;
    }

    image = fopen(argv[1], "rb");

    if (image == NULL || fstat(fileno(image), &st) != 0) {
        die(argv[1], "will not open");
    }

    base = atoll(argv[2]) * (long long)KNTFS_SECTOR;

    if (base >= st.st_size) {
        die(argv[1], "the volume begins past the image's end");
    }

    kntfs_say_with(say);

    memset(&source, 0, sizeof(source));
    source.read = read_image;
    source.sectors = (uint64_t)(st.st_size - base) / KNTFS_SECTOR;
    source.most = MOST;

    v = kntfs_mount(&source, &why);

    if (v == NULL) {
        printf("mount %s\n", error_name(why));
        return 1;
    }

    if (argc >= 5 && strcmp(argv[3], "--find") == 0) {
        uint64_t size = 0;
        bool directory = false;

        why = kntfs_stat(v, argv[4], &size, &directory);

        if (why != KNTFS_OK) {
            printf("find %s\n", error_name(why));
        } else if (directory) {
            printf("dir\n");
        } else {
            unsigned long pieces;
            uint64_t h = hash_of(v, argv[4], size, &pieces);

            printf("file %llu %016llx\n", (unsigned long long)size,
                   (unsigned long long)h);
        }
    } else if (argc >= 7 && strcmp(argv[3], "--page") == 0) {
        struct kntfs_entry page[64];
        uint32_t count = 0, i, most = (uint32_t)atoi(argv[6]);
        bool more = false;

        if (most > 64u) {
            most = 64u;
        }

        why = kntfs_list(v, argv[4], (uint32_t)atoi(argv[5]), page, most, &count, &more);

        if (why != KNTFS_OK) {
            printf("page %s\n", error_name(why));
        } else {
            for (i = 0; i < count; i++) {
                printf("%s %s\n", page[i].directory ? "dir " : "file", page[i].name);
            }
            printf("more %d\n", more ? 1 : 0);
        }
    } else {
        kntfs_facts(v, &facts);
        printf("label %s\n", facts.label);
        printf("bytes %llu\n", (unsigned long long)facts.bytes);
        printf("free %llu\n", (unsigned long long)facts.free_bytes);
        walk(v, "");
    }

    kntfs_unmount(v);
    printf("reads %lu\n", reads);
    fclose(image);
    return 0;
}

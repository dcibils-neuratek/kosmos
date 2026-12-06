/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * An HFS+ volume's folders and files, read on this Mac by the drive
 * server's own reader (`user/servers/hfsplus_decode.c`), for
 * `tools/test_hfsplus.py`:
 *
 *   hfsls IMAGE facts         block size, blocks, free, files, folders, case
 *   hfsls IMAGE ls PATH       a line a thing: d or f, size, name
 *   hfsls IMAGE cat PATH      the file's bytes, to standard output
 *   hfsls IMAGE pieces PATH   whether the file needs the extents overflow
 *                             file: "overflow" when all eight of its own
 *                             pieces are used, else "inline N"
 *
 * IMAGE is the volume itself - a partition's bytes, as hdiutil's
 * `-layout NONE` writes one - read through the same callback shape the
 * server uses, in pieces no longer than its region holds.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../user/servers/hfsplus_decode.h"

static FILE *image;
static unsigned long reads;

static int read_at(void *ctx, unsigned long long offset, unsigned bytes, unsigned char *to);

static bool reader(void *ctx, uint64_t offset, unsigned bytes, uint8_t *to)
{
    return read_at(ctx, offset, bytes, to) == 0;
}

static int read_at(void *ctx, unsigned long long offset, unsigned bytes, unsigned char *to)
{
    (void)ctx;
    reads++;

    if (fseeko(image, (off_t)offset, SEEK_SET) != 0) {
        return -1;
    }

    return fread(to, 1, bytes, image) == bytes ? 0 : -1;
}

static bool print_one(void *ctx, const struct hfsplus_found *f)
{
    (void)ctx;
    printf("%c %llu %s\n", f->e.type == HFSPLUS_FOLDER ? 'd' : 'f',
           f->e.type == HFSPLUS_FOLDER ? 0ull : (unsigned long long)f->e.data.size, f->name);
    return true;
}

static const char *said(enum hfsplus_result r)
{
    switch (r) {
    case HFSPLUS_OK: return "ok";
    case HFSPLUS_NOT_FOUND: return "not found";
    case HFSPLUS_NOT_FOLDER: return "not a folder";
    case HFSPLUS_DAMAGED: return "damaged";
    case HFSPLUS_UNREAD: return "unread";
    case HFSPLUS_UNSUPPORTED: return "unsupported";
    }

    return "?";
}

int main(int argc, char **argv)
{
    static uint8_t cat[HFSPLUS_NODE_MOST], ext[HFSPLUS_NODE_MOST];
    struct hfsplus_mount m;
    struct hfsplus_found f;
    const char *why = NULL;
    enum hfsplus_result r;

    if (argc < 3 || (image = fopen(argv[1], "rb")) == NULL) {
        fprintf(stderr, "usage: hfsls IMAGE facts | ls PATH | cat PATH\n");
        return 2;
    }

    if (!hfsplus_mount(&m, reader, NULL, cat, ext, &why)) {
        fprintf(stderr, "hfsls: not mounted: %s\n", why ? why : "?");
        return 1;
    }

    if (strcmp(argv[2], "facts") == 0) {
        char name[HFSPLUS_NAME_BYTES];

        if (hfsplus_volume_name(&m, name, sizeof(name))) {
            printf("name %s\n", name);
        }

        printf("block %u blocks %u free %u files %u folders %u fold %d journaled %d clean %d "
               "base %llu node %u depth %u\n",
               m.vol.block_size, m.vol.total_blocks, m.vol.free_blocks, m.vol.files,
               m.vol.folders, m.fold ? 1 : 0, m.vol.journaled ? 1 : 0, m.vol.clean ? 1 : 0,
               (unsigned long long)m.base, m.cat.node_size, m.cat.depth);
        return 0;
    }

    if (argc < 4) {
        return 2;
    }

    r = hfsplus_resolve(&m, argv[3], &f);

    if (r != HFSPLUS_OK) {
        fprintf(stderr, "hfsls: %s: %s\n", argv[3], said(r));
        return 1;
    }

    if (strcmp(argv[2], "ls") == 0) {
        bool more = false;

        if (f.e.type != HFSPLUS_FOLDER) {
            fprintf(stderr, "hfsls: %s: not a folder\n", argv[3]);
            return 1;
        }

        r = hfsplus_list(&m, f.e.id, 0, print_one, NULL, &more);

        if (r != HFSPLUS_OK) {
            fprintf(stderr, "hfsls: list: %s\n", said(r));
            return 1;
        }

        return 0;
    }

    if (strcmp(argv[2], "pieces") == 0) {
        unsigned i, used = 0;
        uint64_t covered = 0;

        for (i = 0; i < HFSPLUS_EXTENTS && f.e.data.extent[i].count != 0u; i++) {
            used++;
            covered += f.e.data.extent[i].count;
        }

        if (used == HFSPLUS_EXTENTS && covered < f.e.data.blocks) {
            printf("overflow\n");
        } else {
            printf("inline %u\n", used);
        }

        return 0;
    }

    if (strcmp(argv[2], "cat") == 0) {
        /* In pieces of a megabyte, the most the server's region carries, and
         * from odd places, so a read that starts mid-block is tried. */
        static uint8_t buf[1 << 20];
        uint64_t at = 0, took = 0;
        unsigned piece = 1000003u % sizeof(buf);

        while (at < f.e.data.size) {
            r = hfsplus_read(&m, &f.e, at, piece, buf, &took);

            if (r != HFSPLUS_OK || took == 0u) {
                fprintf(stderr, "hfsls: read at %llu: %s\n", (unsigned long long)at, said(r));
                return 1;
            }

            fwrite(buf, 1, (size_t)took, stdout);
            at += took;
        }

        fprintf(stderr, "hfsls: %llu bytes in %lu reads\n", (unsigned long long)at, reads);
        return 0;
    }

    return 2;
}

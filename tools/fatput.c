/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The FAT writer on an image file, driven a line at a time by
 * `test_fatwrite.py`: mkdir P | put P HOSTFILE CHUNK | append P HOSTFILE CHUNK |
 * rm P | mv P Q | clean, the arguments separated by tabs. Prints each
 * operation's answer as a number, `enum fat_wrote`'s. After `stop` writes, given
 * as the second argument, every read and write fails, as a stick pulled out
 * would.
 */

#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "../user/servers/exfat_decode.h"
#include "../user/servers/fat_write.h"

static long stop = -1, writes;
static struct fat_volume volume;
static struct fat_writer writer;
static int image;

static bool disk_read(void *ctx, uint64_t sector, uint32_t count, uint8_t *to)
{
    size_t n = (size_t)count * volume.bytes_per_sector;

    (void)ctx;
    return !(stop >= 0 && writes >= stop) && sector + count <= volume.total_sectors
        && pread(image, to, n, (off_t)(sector * volume.bytes_per_sector)) == (ssize_t)n;
}

static bool disk_write(void *ctx, uint64_t sector, uint32_t count, const uint8_t *from)
{
    size_t n = (size_t)count * volume.bytes_per_sector;

    (void)ctx;
    if ((stop >= 0 && writes >= stop) || sector + count > volume.total_sectors) {
        return false;
    }
    writes++;
    return pwrite(image, from, n, (off_t)(sector * volume.bytes_per_sector)) == (ssize_t)n;
}

/* The folder `path` is in, and its last name. */
static enum fat_wrote folder_of(char *path, struct fat_folder *dir, char **name)
{
    memset(dir, 0, sizeof *dir);

    for (;;) {
        char *slash = strchr(path, '/');
        struct fat_place place;
        struct fat_dirent e;
        enum fat_wrote r;

        if (slash == NULL) {
            *name = path;
            return FAT_WROTE;
        }
        *slash = '\0';
        r = fat_write_find(&writer, dir, path, &place, &e);
        if (r != FAT_WROTE) return r;
        if (!e.directory) return FAT_WROTE_PLACE;
        *dir = fat_folder_of(&volume, &place, &e);
        path = slash + 1;
    }
}

static enum fat_wrote fill(char *path, const char *host, uint32_t chunk, bool append)
{
    struct fat_place place;
    struct fat_dirent e;
    struct fat_folder dir;
    char *name;
    enum fat_wrote r = folder_of(path, &dir, &name);
    FILE *f = fopen(host, "rb");
    uint8_t *bytes = malloc(chunk);
    size_t n;

    if (r == FAT_WROTE) {
        r = fat_write_find(&writer, &dir, name, &place, &e);
        if (r == FAT_WROTE_PLACE) {
            r = fat_write_make(&writer, &dir, name, false, &place, &e);
        } else if (r == FAT_WROTE && !append) {
            /* The first piece takes the old bytes' place, and the rest follow. */
            n = fread(bytes, 1, chunk, f);
            r = fat_write_replace(&writer, &place, &e, bytes, (uint32_t)n);
        }
    }

    while (r == FAT_WROTE && (n = fread(bytes, 1, chunk, f)) > 0) {
        r = fat_write_bytes(&writer, &place, &e, e.size, bytes, (uint32_t)n);
    }
    fclose(f);
    free(bytes);
    return r;
}

static enum fat_wrote one(char *line)
{
    char *op = strtok(line, "\t\n"), *a = strtok(NULL, "\t\n"), *b = strtok(NULL, "\t\n"),
         *c = strtok(NULL, "\t\n"), *name;
    struct fat_place place;
    struct fat_dirent e;
    struct fat_folder dir;
    enum fat_wrote r;

    if (strcmp(op, "clean") == 0) return fat_write_mark(&writer, true, 0xFFFFFFFFu);
    if (strcmp(op, "put") == 0) return fill(a, b, (uint32_t)atoi(c), false);
    if (strcmp(op, "append") == 0) return fill(a, b, (uint32_t)atoi(c), true);

    if ((r = folder_of(a, &dir, &name)) != FAT_WROTE) return r;
    if (strcmp(op, "mkdir") == 0) return fat_write_make(&writer, &dir, name, true, &place, &e);
    if ((r = fat_write_find(&writer, &dir, name, &place, &e)) != FAT_WROTE) return r;
    if (strcmp(op, "rm") == 0) return fat_write_remove(&writer, &place, &e);
    if (strcmp(op, "mv") == 0) {
        if ((r = folder_of(b, &dir, &name)) != FAT_WROTE) return r;
        return fat_write_rename(&writer, &place, &e, &dir, name);
    }
    if (strcmp(op, "poke") == 0) {          /* one byte in the middle: poke P AT CHAR */
        return fat_write_bytes(&writer, &place, &e, (uint64_t)atol(b), (const uint8_t *)c, 1u);
    }
    return FAT_WROTE_DAMAGED;
}

int main(int argc, char **argv)
{
    struct fat_disk disk = { NULL, disk_read, disk_write };
    const char *why = "";
    uint8_t boot[512];
    char line[2048];

    if (argc < 2 || (image = open(argv[1], O_RDWR)) < 0
        || pread(image, boot, 512, 0) != 512 || !(fat_volume_from(boot, 512, &volume, &why)
                                               || exfat_volume_from(boot, 512, &volume, &why))) {
        fprintf(stderr, "fatput: %s\n", why);
        return 2;
    }
    if (argc > 2) stop = atol(argv[2]);

    {
        enum fat_wrote began = fat_writer_begin(&writer, &volume, &disk);

        writer.date = 46u << 9 | 12u << 5 | 26u;
        printf("%s began %d mark %d\n", fat_kind_name(volume.kind), began,
               fat_write_mark(&writer, false, 0u));
    }

    while (fgets(line, sizeof line, stdin) != NULL) {
        printf("%d\n", one(line));
    }
    printf("writes %ld taken %lld\n", writes, (long long)writer.taken);
    return 0;
}

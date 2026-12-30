/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The two places on a stick, found and written (`user/servers/bootplace.c`),
 * on an image `mkusb_image.py` made. The image is held in memory, and what
 * would be on it after each write is held to what the loader would start.
 *
 * Usage: test_bootplace stick.img kosmos.bin
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "bootplace.h"
#include "kits/partition/partition.h"
#include "sums.h"

static uint8_t *image, *clean, *kernel, *old;
static size_t image_bytes, kernel_bytes;
static uint8_t work[1 << 20];
static unsigned checks, failed;
static long writes, stop_at, spoil_at;
static uint64_t lowest, highest;

#define CHECK(ok, ...) do { checks++; if (!(ok)) { failed++; \
    printf("  FAIL  "); printf(__VA_ARGS__); printf("\n"); } } while (0)

static bool disk_read(void *with, uint64_t lba, uint32_t count, uint8_t *to)
{
    (void)with;

    if ((lba + count) * 512u > image_bytes) {
        return false;
    }

    memcpy(to, image + lba * 512u, count * 512ul);
    return true;
}

/* The write numbered `stop_at` puts half its bytes down, and nothing after. */
static bool disk_write(void *with, uint64_t lba, uint32_t count, const uint8_t *from)
{
    size_t bytes = count * 512ul;
    long n = ++writes;

    (void)with;

    if ((lba + count) * 512u > image_bytes || (stop_at > 0 && n > stop_at)) {
        return false;
    }

    if (n == stop_at) {
        memcpy(image + lba * 512u, from, bytes / 2);
        return false;
    }

    memcpy(image + lba * 512u, from, bytes);

    if (n == spoil_at) {
        image[lba * 512u + (bytes > 512 ? bytes / 3 : 0)] ^= 0x10;    /* past a last block's own bytes nobody reads */
    }

    lowest = lba < lowest ? lba : lowest;
    highest = lba + count > highest ? lba + count : highest;
    return true;
}

static bool disk_flush(void *with)
{
    (void)with;
    return stop_at == 0 || writes < stop_at;
}

static struct bootplace_disk disk = { NULL, 0, disk_read, disk_write, disk_flush };

static uint8_t *slurp(const char *path, size_t *bytes)
{
    FILE *f = fopen(path, "rb");
    uint8_t *data;

    if (f == NULL) {
        perror(path);
        exit(2);
    }

    fseek(f, 0, SEEK_END);
    *bytes = (size_t)ftell(f);
    rewind(f);
    data = malloc(*bytes);

    if (data == NULL || fread(data, 1, *bytes, f) != *bytes) {
        exit(2);
    }

    fclose(f);
    return data;
}

/* What the loader would start: the place, or 0 for one it would refuse. */
static unsigned starts(const struct bootplace *p, const uint8_t **what, uint64_t *bytes)
{
    struct choice c;
    struct sums_result r;
    bool changed = false;
    unsigned place = 1;

    *bytes = kernel_bytes;

    if (choice_read(image + p->choice.lba * 512u, CHOICE_BYTES, &c)) {
        place = choice_start(&c, &changed);
        *bytes = c.size[place - 1];
    }

    *what = image + p->kernel[place - 1].lba * 512u;
    sums_check(*what, *bytes, image + p->sums[place - 1].lba * 512u,
               SUMS_HEADER + (*bytes + SUMS_PAGE - 1) / SUMS_PAGE * 8u, &r);
    return r.verdict == SUMS_SAME ? place : 0;
}

static void again(void)
{
    memcpy(image, clean, image_bytes);
    writes = stop_at = spoil_at = 0;
    lowest = UINT64_MAX;
    highest = 0;
}

int main(int argc, char **argv)
{
    struct bootplace p, q;
    const uint8_t *what;
    uint64_t bytes;
    size_t old_bytes;
    char own[37];
    long whole;

    if (argc != 3) {
        return 2;
    }

    clean = slurp(argv[1], &image_bytes);
    old = slurp(argv[2], &old_bytes);
    kernel_bytes = old_bytes;
    image = malloc(image_bytes);
    kernel = malloc(kernel_bytes);

    if (image == NULL || kernel == NULL) {
        return 2;
    }

    /* The new Kosmos is the old one with every word turned over, and shorter. */
    for (size_t i = 0; i < kernel_bytes; i++) {
        kernel[i] = (uint8_t)~old[i];
    }

    size_t fresh = kernel_bytes - 1234;

    disk.blocks = image_bytes / 512u;
    again();

    CHECK(bootplace_find(&disk, NULL, &p, work, sizeof(work)) == BOOTPLACE_OK, "the places were not found");

    if (failed) {
        return 1;
    }

    CHECK(memcmp(image + p.kernel[0].lba * 512u, old, old_bytes) == 0, "the first place is not the build");
    CHECK(p.now.good == 1 && p.now.trying == 0 && p.now.size[0] == old_bytes, "the record is not the build's");
    CHECK(bootplace_find(&disk, "8605B115-0000-0000-0000-E9C0054B8B81", &q, work, sizeof(work)) == BOOTPLACE_NONE,
          "places were found beside a partition the disk does not hold");
    part_guid_text(image + 1024 + 16, own);
    CHECK(bootplace_find(&disk, own, &q, work, sizeof(work)) == BOOTPLACE_OK,
          "places were not found beside a partition the disk holds");
    CHECK(bootplace_put(&disk, &p, kernel, p.kernel[1].bytes + 1, work, sizeof(work)) == BOOTPLACE_ROOM
          && writes == 0, "a Kosmos larger than its place was written");

    CHECK(bootplace_whole(&disk, &p, 1, work, sizeof(work)) == BOOTPLACE_OK, "the first place is not whole");
    CHECK(bootplace_whole(&disk, &p, 2, work, sizeof(work)) == BOOTPLACE_DIFFERS, "an empty place is whole");

    /* An update, whole. */
    CHECK(bootplace_put(&disk, &p, kernel, fresh, work, sizeof(work)) == BOOTPLACE_OK, "an update was refused");
    whole = writes;
    CHECK(starts(&p, &what, &bytes) == 2 && bytes == fresh && memcmp(what, kernel, fresh) == 0,
          "the update is not what starts next");
    CHECK(memcmp(image + p.kernel[0].lba * 512u, old, old_bytes) == 0, "the good one was written over");

    uint64_t from = p.kernel[1].lba < p.choice.lba ? p.kernel[1].lba : p.choice.lba;

    CHECK(lowest >= from && highest <= p.choice.lba + 2, "blocks outside the files were written");

    /* Kept, and then another over the first place. */
    CHECK(bootplace_keep(&disk, &p, 2) == BOOTPLACE_OK && starts(&p, &what, &bytes) == 2, "the update was not kept");
    CHECK(bootplace_put(&disk, &p, old, old_bytes, work, sizeof(work)) == BOOTPLACE_OK
          && starts(&p, &what, &bytes) == 1 && memcmp(what, old, old_bytes) == 0,
          "a second update did not go to the first place");
    CHECK(bootplace_whole(&disk, &p, 2, work, sizeof(work)) == BOOTPLACE_OK, "the one before is not whole");
    image[p.kernel[1].lba * 512u + fresh - 1] ^= 1;
    CHECK(bootplace_whole(&disk, &p, 2, work, sizeof(work)) == BOOTPLACE_DIFFERS,
          "a wrong bit in the last byte was not noticed");

    /* The power going at each write: the old one starts, or the whole new one. */
    for (long at = 1; at <= whole; at++) {
        again();
        (void)bootplace_find(&disk, NULL, &p, work, sizeof(work));
        stop_at = at;
        CHECK(bootplace_put(&disk, &p, kernel, fresh, work, sizeof(work)) == BOOTPLACE_WRITE,
              "write %ld failed and nobody said so", at);
        stop_at = 0;
        CHECK(bootplace_find(&disk, NULL, &q, work, sizeof(work)) == BOOTPLACE_OK,
              "the places were lost at write %ld", at);

        unsigned place = starts(&q, &what, &bytes);

        CHECK((place == 1 && memcmp(what, old, old_bytes) == 0)
              || (place == 2 && bytes == fresh && memcmp(what, kernel, fresh) == 0),
              "with the power gone at write %ld nothing whole starts", at);
    }

    /* A stick that keeps a wrong bit: never recorded as one to try. */
    for (long at = 1; at < whole; at++) {
        again();
        (void)bootplace_find(&disk, NULL, &p, work, sizeof(work));
        spoil_at = at;

        enum bootplace_error error = bootplace_put(&disk, &p, kernel, fresh, work, sizeof(work));

        CHECK(error == BOOTPLACE_DIFFERS && starts(&p, &what, &bytes) == 1,
              "a wrong bit in write %ld was not noticed", at);
    }

    if (failed) {
        printf("FAIL: %u of %u checks on writing an update to a stick\n", failed, checks);
        return 1;
    }

    printf("PASS: %u checks on writing an update to a stick: %ld writes, the power gone at each "
           "and a wrong bit in each\n", checks, whole);
    return 0;
}

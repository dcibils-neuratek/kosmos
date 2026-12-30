/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* The two places for a Kosmos on a stick. See `bootplace.h`. */
#include "bootplace.h"

#include <string.h>

#include "fat_decode.h"
#include "kits/partition/partition.h"
#include "sums.h"

static struct part_table table;
static struct fat_volume volume;
static struct fat_names names;

struct reader {
    const struct bootplace_disk *disk;
    uint8_t *work;
    uint32_t work_blocks;
    uint64_t part;              /* the partition's first block */
    uint64_t held;              /* the block `work` starts at */
    uint32_t held_blocks;       /* 0: nothing is held */
};

static uint64_t blocks_of(uint64_t bytes)
{
    return (bytes + BOOTPLACE_BLOCK - 1) / BOOTPLACE_BLOCK;
}

/* A sector of the partition, read with those after it. NULL if it cannot be. */
static const uint8_t *sector(struct reader *r, uint64_t at)
{
    uint64_t lba = r->part + at;

    if (r->held_blocks == 0 || lba < r->held || lba - r->held >= r->held_blocks) {
        uint32_t n = r->work_blocks;

        if (lba >= r->disk->blocks) {
            return NULL;
        }

        if (n > r->disk->blocks - lba) {
            n = (uint32_t)(r->disk->blocks - lba);
        }

        r->held_blocks = 0;

        if (!r->disk->read(r->disk->with, lba, n, r->work)) {
            return NULL;
        }

        r->held = lba;
        r->held_blocks = n;
    }

    return r->work + (lba - r->held) * BOOTPLACE_BLOCK;
}

/* The cluster after `cluster`. */
static enum fat_link after(struct reader *r, uint32_t cluster, uint32_t *next)
{
    uint32_t at, offset;
    const uint8_t *bytes;

    if (!fat_entry_place(&volume, cluster, &at, &offset)
        || (bytes = sector(r, at)) == NULL) {
        return FAT_LINK_BROKEN;
    }

    return fat_link_at(&volume, bytes + offset, next);
}

/* The entry called `want` in the directory that starts at `cluster`. */
static bool entry_in(struct reader *r, uint32_t cluster, const char *want,
                     struct fat_dirent *out)
{
    uint32_t left = volume.clusters;

    fat_names_clear(&names);

    while (left-- > 0) {
        uint32_t first = fat_cluster_sector(&volume, cluster), next = 0;

        for (uint32_t s = 0; s < volume.sectors_per_cluster; s++) {
            for (uint32_t at = 0; at < BOOTPLACE_BLOCK; at += 32u) {
                const uint8_t *bytes = sector(r, first + s);
                enum fat_step step;

                if (bytes == NULL) {
                    return false;
                }

                step = fat_dirent_step(&volume, bytes + at, &names, out);

                if (step == FAT_STEP_END) {
                    return false;
                }

                if (step == FAT_STEP_ENTRY && fat_name_matches(want, out->name)) {
                    return true;
                }
            }
        }

        if (after(r, cluster, &next) != FAT_LINK_NEXT) {
            return false;
        }

        cluster = next;
    }

    return false;
}

/* A file of the directory at `boot`, whose clusters follow each other. */
static bool file_in(struct reader *r, uint32_t boot, const char *name,
                    struct bootplace_file *out)
{
    struct fat_dirent e;
    uint64_t clusters;
    uint32_t at, first_sector, offset;

    if (!entry_in(r, boot, name, &e) || e.directory || e.size == 0
        || !fat_entry_place(&volume, e.first_cluster, &first_sector, &offset)) {
        return false;
    }

    clusters = (e.size + volume.cluster_bytes - 1) / volume.cluster_bytes;
    at = e.first_cluster;

    for (uint64_t i = 1; i < clusters; i++, at++) {
        uint32_t next = 0;

        if (after(r, at, &next) != FAT_LINK_NEXT || next != at + 1) {
            return false;
        }
    }

    out->lba = r->part + fat_cluster_sector(&volume, e.first_cluster);
    out->bytes = e.size;
    return true;
}

static uint64_t sums_bytes(uint64_t kernel)
{
    return SUMS_HEADER + (kernel + SUMS_PAGE - 1) / SUMS_PAGE * 8u;
}

/* The places in the partition `r` reads. */
static enum bootplace_error places_in(struct reader *r, uint64_t blocks,
                                      struct bootplace *out)
{
    static const char *const kernel[2] = { "kosmos.bin", "second.bin" };
    static const char *const sums[2] = { "kosmos.sums", "second.sums" };
    const uint8_t *bytes = sector(r, 0);
    struct fat_dirent boot;
    const char *why = NULL;

    if (bytes == NULL) {
        return BOOTPLACE_READ;
    }

    if (!fat_volume_from(bytes, BOOTPLACE_BLOCK, &volume, &why) || volume.kind != FAT_32
        || volume.bytes_per_sector != BOOTPLACE_BLOCK || volume.total_sectors > blocks
        || !entry_in(r, volume.root_cluster, "boot", &boot) || !boot.directory) {
        return BOOTPLACE_NONE;
    }

    for (unsigned i = 0; i < 2; i++) {
        if (!file_in(r, boot.first_cluster, kernel[i], &out->kernel[i])
            || !file_in(r, boot.first_cluster, sums[i], &out->sums[i])
            || out->sums[i].bytes < sums_bytes(out->kernel[i].bytes)) {
            return BOOTPLACE_NONE;
        }
    }

    if (!file_in(r, boot.first_cluster, "choice", &out->choice)
        || out->choice.bytes != CHOICE_BYTES) {
        return BOOTPLACE_NONE;
    }

    bytes = sector(r, out->choice.lba - r->part);

    if (bytes == NULL) {
        return BOOTPLACE_READ;
    }

    /* The two sectors may straddle what one read holds. */
    uint8_t file[CHOICE_BYTES];

    memcpy(file, bytes, CHOICE_SECTOR);
    bytes = sector(r, out->choice.lba - r->part + 1);

    if (bytes == NULL) {
        return BOOTPLACE_READ;
    }

    memcpy(file + CHOICE_SECTOR, bytes, CHOICE_SECTOR);

    /* The loader starts the first place when no record is whole. */
    if (!choice_read(file, sizeof(file), &out->now)) {
        memset(&out->now, 0, sizeof(out->now));
        out->now.good = 1;
        bytes = sector(r, out->sums[0].lba - r->part);

        if (bytes == NULL) {
            return BOOTPLACE_READ;
        }

        memcpy(&out->now.size[0], bytes + 8, 8);
    }

    return BOOTPLACE_OK;
}

enum bootplace_error bootplace_find(const struct bootplace_disk *disk,
                                    const char *beside, struct bootplace *out,
                                    uint8_t *work, size_t work_bytes)
{
    struct part_disk whole = { BOOTPLACE_BLOCK, disk->blocks, disk->read, disk->with };
    struct reader r = { .disk = disk, .work = work,
                        .work_blocks = (uint32_t)(work_bytes / BOOTPLACE_BLOCK) };
    enum bootplace_error said = BOOTPLACE_NONE;
    bool here = beside == NULL;
    int error;

    memset(out, 0, sizeof(*out));

    if (work_bytes < BOOTPLACE_WORK) {
        return BOOTPLACE_ROOM;
    }

    error = part_read(&whole, work, work_bytes, &table);

    if (error != PART_OK) {
        return error == PART_ERR_READ ? BOOTPLACE_READ : BOOTPLACE_NONE;
    }

    for (unsigned i = 0; !here && i < table.count; i++) {
        char own[37];

        part_guid_text(table.entry[i].guid, own);
        here = strcmp(own, beside) == 0;
    }

    for (unsigned i = 0; here && said != BOOTPLACE_OK && i < table.count; i++) {
        const struct part_entry *e = &table.entry[i];

        if (memcmp(e->type, PART_TYPE_ESP, 16) == 0) {
            r.part = e->first;
            r.held_blocks = 0;
            said = places_in(&r, e->last - e->first + 1, out);
        }
    }

    return said;
}

/* Writes `bytes` of `from` at `lba`, the last block filled up with zeros. */
static bool put(const struct bootplace_disk *disk, uint64_t lba, const uint8_t *from,
                uint64_t bytes, uint32_t most)
{
    uint64_t whole = bytes / BOOTPLACE_BLOCK;

    for (uint64_t at = 0; at < whole;) {
        uint32_t n = whole - at < most ? (uint32_t)(whole - at) : most;

        if (!disk->write(disk->with, lba + at, n, from + at * BOOTPLACE_BLOCK)) {
            return false;
        }

        at += n;
    }

    if (bytes % BOOTPLACE_BLOCK != 0) {
        uint8_t last[BOOTPLACE_BLOCK] = { 0 };

        memcpy(last, from + whole * BOOTPLACE_BLOCK, bytes % BOOTPLACE_BLOCK);
        return disk->write(disk->with, lba + whole, 1, last);
    }

    return true;
}

/* The record of `c`, written over the older one and kept. */
static enum bootplace_error record(const struct bootplace_disk *disk, struct bootplace *p,
                                   const struct choice *c)
{
    struct choice next = *c;
    uint8_t bytes[CHOICE_SECTOR];
    unsigned at = choice_write(&next, bytes);

    if (!disk->write(disk->with, p->choice.lba + at, 1, bytes) || !disk->flush(disk->with)) {
        return BOOTPLACE_WRITE;
    }

    p->now = next;
    return BOOTPLACE_OK;
}

enum bootplace_error bootplace_keep(const struct bootplace_disk *disk, struct bootplace *p,
                                    unsigned place)
{
    struct choice c = p->now;

    if (c.good == place && c.trying == 0) {
        return BOOTPLACE_OK;
    }

    choice_keep(&c, place);
    return record(disk, p, &c);
}

enum bootplace_error bootplace_finished(const struct bootplace_disk *disk, struct bootplace *p)
{
    struct choice c = p->now;

    return choice_finished(&c) ? record(disk, p, &c) : BOOTPLACE_OK;
}

/* Writes the sums of `kernel`, a work buffer at a time. */
static bool put_sums(const struct bootplace_disk *disk, uint64_t lba, const uint8_t *kernel,
                     uint64_t bytes, uint8_t *work, size_t room)
{
    const uint64_t head[3] = { SUMS_MAGIC, bytes, SUMS_PAGE };
    size_t used = sizeof(head);

    room -= room % BOOTPLACE_BLOCK;
    memcpy(work, head, sizeof(head));

    for (uint64_t at = 0; at < bytes; at += SUMS_PAGE) {
        uint64_t sum = sums_fnv(kernel + at, bytes - at < SUMS_PAGE ? bytes - at : SUMS_PAGE);

        memcpy(work + used, &sum, sizeof(sum));
        used += sizeof(sum);

        if (used == room) {
            if (!put(disk, lba, work, used, (uint32_t)(room / BOOTPLACE_BLOCK))) {
                return false;
            }

            lba += used / BOOTPLACE_BLOCK;
            used = 0;
        }
    }

    return put(disk, lba, work, used, (uint32_t)(room / BOOTPLACE_BLOCK));
}

/* Whether the place holds `kernel` and sums that say so, read from the disk. */
static enum bootplace_error holds(const struct bootplace_disk *disk,
                                  const struct bootplace_file *file,
                                  const struct bootplace_file *sums,
                                  const uint8_t *kernel, uint64_t bytes,
                                  uint8_t *work, uint32_t most)
{
    uint64_t need = sums_bytes(bytes);

    for (uint64_t at = 0; at < bytes;) {
        uint64_t left = bytes - at, take = (uint64_t)most * BOOTPLACE_BLOCK;
        uint32_t n = left < take ? (uint32_t)blocks_of(left) : most;

        take = left < take ? left : take;

        if (!disk->read(disk->with, file->lba + at / BOOTPLACE_BLOCK, n, work)) {
            return BOOTPLACE_READ;
        }

        if (memcmp(work, kernel + at, take) != 0) {
            return BOOTPLACE_DIFFERS;
        }

        at += take;
    }

    for (uint64_t at = 0; at < need;) {
        uint64_t left = need - at, take = (uint64_t)most * BOOTPLACE_BLOCK;

        take = left < take ? left : take;

        if (!disk->read(disk->with, sums->lba + at / BOOTPLACE_BLOCK,
                        (uint32_t)blocks_of(take), work)) {
            return BOOTPLACE_READ;
        }

        for (uint64_t i = 0; i < take; i += 8u) {
            uint64_t word = at + i, said, want;

            memcpy(&said, work + i, 8);

            if (word < SUMS_HEADER) {
                want = word == 0 ? SUMS_MAGIC : word == 8 ? bytes : SUMS_PAGE;
            } else {
                uint64_t page = (word - SUMS_HEADER) / 8u * SUMS_PAGE;

                want = sums_fnv(kernel + page,
                                bytes - page < SUMS_PAGE ? bytes - page : SUMS_PAGE);
            }

            if (said != want) {
                return BOOTPLACE_DIFFERS;
            }
        }

        at += take;
    }

    return BOOTPLACE_OK;
}

enum bootplace_error bootplace_whole(const struct bootplace_disk *disk,
                                     const struct bootplace *p, unsigned place,
                                     uint8_t *work, size_t work_bytes)
{
    const uint64_t bytes = p->now.size[place - 1];
    const uint32_t most = (uint32_t)(work_bytes / 2u / SUMS_PAGE) * (SUMS_PAGE / BOOTPLACE_BLOCK);
    uint8_t *const sums = work + (uint64_t)most * BOOTPLACE_BLOCK;
    uint64_t held = UINT64_MAX;     /* the block of sums that is in `sums` */
    uint64_t head[3];

    if (work_bytes < BOOTPLACE_WORK) {
        return BOOTPLACE_ROOM;
    }

    if (bytes == 0 || bytes > p->kernel[place - 1].bytes) {
        return BOOTPLACE_DIFFERS;
    }

    if (!disk->read(disk->with, p->sums[place - 1].lba, 1, sums)) {
        return BOOTPLACE_READ;
    }

    memcpy(head, sums, sizeof(head));

    if (head[0] != SUMS_MAGIC || head[1] != bytes || head[2] != SUMS_PAGE) {
        return BOOTPLACE_DIFFERS;
    }

    for (uint64_t at = 0; at < bytes; at += SUMS_PAGE) {
        uint64_t in = at % ((uint64_t)most * BOOTPLACE_BLOCK);
        uint64_t left = bytes - at;
        uint64_t word = SUMS_HEADER + at / SUMS_PAGE * 8u, want;

        if (in == 0) {
            uint64_t n = blocks_of(left);

            if (!disk->read(disk->with, p->kernel[place - 1].lba + at / BOOTPLACE_BLOCK,
                            n < most ? (uint32_t)n : most, work)) {
                return BOOTPLACE_READ;
            }
        }

        if (word / BOOTPLACE_BLOCK != held) {
            held = word / BOOTPLACE_BLOCK;

            if (!disk->read(disk->with, p->sums[place - 1].lba + held, 1, sums)) {
                return BOOTPLACE_READ;
            }
        }

        memcpy(&want, sums + word % BOOTPLACE_BLOCK, sizeof(want));

        if (sums_fnv(work + in, left < SUMS_PAGE ? left : SUMS_PAGE) != want) {
            return BOOTPLACE_DIFFERS;
        }
    }

    return BOOTPLACE_OK;
}

enum bootplace_error bootplace_put(const struct bootplace_disk *disk, struct bootplace *p,
                                   const uint8_t *kernel, uint64_t bytes,
                                   uint8_t *work, size_t work_bytes)
{
    unsigned spare = choice_spare(&p->now) - 1;
    uint32_t most = (uint32_t)(work_bytes / BOOTPLACE_BLOCK);
    enum bootplace_error error;
    struct choice c;

    if (work_bytes < BOOTPLACE_WORK || bytes == 0 || bytes > p->kernel[spare].bytes) {
        return BOOTPLACE_ROOM;
    }

    /* What is in the spare place is no longer to be tried. */
    error = bootplace_keep(disk, p, p->now.good);

    if (error != BOOTPLACE_OK) {
        return error;
    }

    if (!put(disk, p->kernel[spare].lba, kernel, bytes, most)
        || !put_sums(disk, p->sums[spare].lba, kernel, bytes, work, work_bytes)
        || !disk->flush(disk->with)) {
        return BOOTPLACE_WRITE;
    }

    error = holds(disk, &p->kernel[spare], &p->sums[spare], kernel, bytes, work, most);

    if (error != BOOTPLACE_OK) {
        return error;
    }

    c = p->now;
    choice_offer(&c, bytes);
    return record(disk, p, &c);
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Which folders each badged capability to a disk server reaches
 * (`docs/confine.md` C2, `narrowing.c`).
 */

#ifndef KOSMOS_NARROWING_H
#define KOSMOS_NARROWING_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "diskproto.h"

/* How many one program may have made at a time, unless it reaches the whole
 * disk: each takes memory of the disk server's. */
#define NARROWING_EACH 256u

struct narrowing {
    char    *paths;             /* "wHome/Music", "rHome/Photos", each with its
                                 * zero byte; NULL when the entry is free */
    uint32_t bytes;
    uint32_t generation;        /* the badge's upper half, so an old badge
                                 * does not name what took its place */
    uint32_t maker, owner;      /* processes: who asked, and whose it is */
};

struct narrowings {
    struct narrowing *list;
    size_t room;
    bool (*ended)(uint32_t process);
};

enum narrowing_answer {
    NARROWING_YES,
    NARROWING_NOT_THERE,        /* outside its folders */
    NARROWING_READ_ONLY,
    NARROWING_NOT_ITS,          /* the disk itself, or no such narrowing */
};

/* Badge `index + 1` for a folder the server knows by itself: made at its
 * start, in order, and never let go. */
bool narrowing_fixed(struct narrowings *all, size_t index, const char *root);

/*
 * A narrowing to `paths` - `bytes` of them, each "r" or "w", the path and a
 * zero byte - asked for by `maker` through `badge`, and its new badge in
 * `made`. A DISK_* error when a path is neither in what `badge` reaches,
 * which for 0 is `root`, nor in one another program gave `maker`.
 */
uint32_t narrowing_make(struct narrowings *all, const char *root, uint64_t badge,
                        const char *paths, uint32_t bytes, uint32_t maker, uint64_t *made);

/* `badge` is `owner`'s from now on, and ends with that process. Only its
 * maker may say so, and once. */
bool narrowing_give(struct narrowings *all, uint64_t badge, uint32_t maker, uint32_t owner);

/*
 * The paths `process` was given by the one that started it, into `out`, as
 * `narrowing_make` takes them, starting at entry `*from`. Leaves in `*from`
 * where to go on, or 0 after the last. Returns the bytes, 0 when it was given
 * none, or -1 when one does not fit in `room`.
 */
long narrowing_held(const struct narrowings *all, uint32_t process, size_t *from,
                    char *out, size_t room);

/*
 * Takes `path` and everything inside it away from `process`, and from what it
 * handed on. Returns how many of its folders and files that was.
 */
unsigned narrowing_take(struct narrowings *all, uint32_t process, const char *path);

/* Whether a request that came with `badge`, which is not 0, may be answered. */
enum narrowing_answer narrowing_allows(const struct narrowings *all, uint64_t badge,
                                       const struct disk_request *rq);

#endif

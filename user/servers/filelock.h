/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Locks on ranges of a file's bytes, kept by the file's server for the
 * processes that ask (`docs/diskfs.md`, *Locks*). A lock is shared or
 * exclusive, and ends when its process does.
 *
 * Nothing watches for processes ending. `ended` is asked about a lock's
 * owner when that lock is in somebody's way, or when the list has to grow.
 */

#ifndef KOSMOS_FILELOCK_H
#define KOSMOS_FILELOCK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum filelock_kind { FILELOCK_NONE, FILELOCK_SHARED, FILELOCK_EXCLUSIVE };

/* The bytes from `start` up to `end`, which is not one of them. */
struct filelock {
    uint64_t start, end;
    uint32_t file;
    uint32_t owner;
    enum filelock_kind kind;
};

struct filelocks {
    struct filelock *list;
    size_t used, room;

    bool (*ended)(uint32_t owner);
    void *(*grow)(void *old, size_t bytes);     /* realloc */
};

enum filelock_answer { FILELOCK_OK, FILELOCK_HELD, FILELOCK_NO_MEMORY };

/*
 * Gives `want->owner` the range as `want->kind`, in place of whatever it
 * held there; FILELOCK_NONE releases it. FILELOCK_HELD changes nothing, and
 * copies the lock in the way to `held`.
 */
enum filelock_answer filelock_set(struct filelocks *fl, const struct filelock *want,
                                  struct filelock *held);

/* Whether `filelock_set` would find a lock in the way. Takes nothing. */
bool filelock_blocked(struct filelocks *fl, const struct filelock *want, struct filelock *held);

/* Every lock on a file dropped, when the file is deleted. */
void filelock_forget(struct filelocks *fl, uint32_t file);

#endif

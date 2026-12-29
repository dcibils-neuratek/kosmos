/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* Locks on ranges of a file's bytes (`filelock.h`). */

#include "filelock.h"

/* The order of the list means nothing, so the last lock fills the gap. */
static void drop(struct filelocks *fl, size_t i)
{
    fl->list[i] = fl->list[--fl->used];
}

static void drop_owner(struct filelocks *fl, uint32_t owner)
{
    for (size_t i = 0; i < fl->used;) {
        if (fl->list[i].owner == owner) {
            drop(fl, i);
        } else {
            i++;
        }
    }
}

static bool meets(const struct filelock *a, const struct filelock *b)
{
    return a->file == b->file && a->start < b->end && b->start < a->end;
}

/* Another process's lock that `want` cannot be held beside. */
static const struct filelock *in_the_way(const struct filelocks *fl, const struct filelock *want)
{
    for (size_t i = 0; i < fl->used; i++) {
        const struct filelock *l = &fl->list[i];

        if (l->owner != want->owner && meets(l, want)
            && (l->kind == FILELOCK_EXCLUSIVE || want->kind == FILELOCK_EXCLUSIVE)) {
            return l;
        }
    }

    return NULL;
}

bool filelock_blocked(struct filelocks *fl, const struct filelock *want, struct filelock *held)
{
    const struct filelock *l;

    if (want->kind == FILELOCK_NONE) {
        return false;
    }

    while ((l = in_the_way(fl, want)) != NULL) {
        if (!fl->ended(l->owner)) {
            *held = *l;
            return true;
        }

        drop_owner(fl, l->owner);
    }

    return false;
}

/* Room for `more` locks, the ones of ended processes dropped first. */
static bool make_room(struct filelocks *fl, size_t more)
{
    size_t room;
    void *grown;

    if (fl->used + more <= fl->room) {
        return true;
    }

    for (size_t i = 0; i < fl->used;) {
        uint32_t owner = fl->list[i].owner;

        if (fl->ended(owner)) {
            drop_owner(fl, owner);
            i = 0;
        } else {
            i++;
        }
    }

    if (fl->used + more <= fl->room) {
        return true;
    }

    room = fl->room == 0 ? 16 : fl->room * 2;
    grown = fl->grow(fl->list, room * sizeof *fl->list);

    if (grown == NULL) {
        return false;
    }

    fl->list = grown;
    fl->room = room;
    return true;
}

/* Takes `want`'s range out of its owner's locks. One lock around the range
 * becomes two, so there is to be room for one more. */
static void clear(struct filelocks *fl, const struct filelock *want)
{
    for (size_t i = 0; i < fl->used;) {
        struct filelock *l = &fl->list[i];

        if (l->owner != want->owner || !meets(l, want)) {
            i++;
        } else if (l->start < want->start) {
            if (l->end > want->end) {
                fl->list[fl->used] = *l;
                fl->list[fl->used++].start = want->end;
            }

            l->end = want->start;
            i++;
        } else if (l->end > want->end) {
            l->start = want->end;
            i++;
        } else {
            drop(fl, i);
        }
    }
}

enum filelock_answer filelock_set(struct filelocks *fl, const struct filelock *want,
                                  struct filelock *held)
{
    if (filelock_blocked(fl, want, held)) {
        return FILELOCK_HELD;
    }

    if (!make_room(fl, 2)) {
        return FILELOCK_NO_MEMORY;
    }

    clear(fl, want);

    if (want->kind != FILELOCK_NONE) {
        fl->list[fl->used++] = *want;
    }

    return FILELOCK_OK;
}

void filelock_forget(struct filelocks *fl, uint32_t file)
{
    for (size_t i = 0; i < fl->used;) {
        if (fl->list[i].file == file) {
            drop(fl, i);
        } else {
            i++;
        }
    }
}

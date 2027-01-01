/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Narrowings: which folders each badged capability to a disk server reaches,
 * and whether it may change them (`docs/confine.md` C2). One can be made only
 * out of what its maker reaches. Apart from the server so the Mac can hold it
 * to its cases (`tools/test_narrowing.c`).
 */

#include <stdlib.h>
#include <string.h>

#include "diskdoor.h"
#include "narrowing.h"

#define FIRST_ROOM 64u

static uint64_t badge_of(const struct narrowings *all, size_t i)
{
    return (uint64_t)all->list[i].generation << 32 | (uint64_t)(i + 1);
}

static struct narrowing *named(const struct narrowings *all, uint64_t badge)
{
    size_t i = (size_t)(uint32_t)badge;

    if (i == 0 || i > all->room || all->list[i - 1].paths == NULL
        || badge_of(all, i - 1) != badge) {
        return NULL;
    }

    return &all->list[i - 1];
}

/* Whether `path` is in one of its folders - one it may change, for `write`. */
static bool reaches(const struct narrowing *n, const char *path, size_t len, bool write)
{
    for (uint32_t at = 0; at < n->bytes; at += (uint32_t)strlen(n->paths + at) + 1) {
        if ((!write || n->paths[at] == 'w') && disk_door_inside(n->paths + at + 1, path, len)) {
            return true;
        }
    }

    return false;
}

/* Whether another program gave `process` a narrowing that reaches `path`. */
static bool holds(const struct narrowings *all, uint32_t process, const char *path, size_t len, bool write)
{
    for (size_t i = 0; i < all->room; i++) {
        const struct narrowing *n = &all->list[i];

        if (n->paths != NULL && process != 0 && n->owner == process
            && n->maker != process && reaches(n, path, len, write)) {
            return true;
        }
    }

    return false;
}

static bool grow(struct narrowings *all, size_t room)
{
    struct narrowing *list = realloc(all->list, room * sizeof *list);

    if (list == NULL) {
        return false;
    }

    memset(list + all->room, 0, (room - all->room) * sizeof *list);
    all->list = list;
    all->room = room;
    return true;
}

static bool free_entry(const struct narrowings *all, size_t *found)
{
    for (size_t i = 0; i < all->room; i++) {
        if (all->list[i].paths == NULL) {
            *found = i;
            return true;
        }
    }

    return false;
}

/* A free entry: one that is, one whose process has ended, or a new one. */
static bool find_entry(struct narrowings *all, size_t *found)
{
    if (free_entry(all, found)) {
        return true;
    }

    for (size_t i = 0; i < all->room; i++) {
        if (all->list[i].owner != 0 && all->ended(all->list[i].owner)) {
            free(all->list[i].paths);
            all->list[i].paths = NULL;
        }
    }

    return free_entry(all, found)
           || (grow(all, all->room ? all->room * 2 : FIRST_ROOM) && free_entry(all, found));
}

bool narrowing_fixed(struct narrowings *all, size_t index, const char *root)
{
    size_t len = strlen(root);
    char *paths = malloc(len + 2);

    if (paths == NULL || (index >= all->room && !grow(all, FIRST_ROOM))) {
        free(paths);
        return false;
    }

    paths[0] = 'w';
    memcpy(paths + 1, root, len + 1);
    all->list[index] = (struct narrowing){ .paths = paths, .bytes = (uint32_t)len + 2 };
    return true;
}

/* `paths` as `disk_door_inside` takes a root: one slash between names, and
 * none before or after. Returns the bytes written, never more than read. */
static uint32_t tidy(char *to, const char *paths, uint32_t bytes)
{
    uint32_t used = 0;

    for (uint32_t at = 0; at < bytes; at++) {
        const char *path = paths + at + 1;
        uint32_t first = used + 1;

        to[used++] = paths[at];

        for (; *path != '\0'; path++) {
            bool last = path[1] == '/' || path[1] == '\0';

            if (*path != '/' || (used > first && !last)) {
                to[used++] = *path;
            }
        }

        to[used++] = '\0';
        at = (uint32_t)(path - paths);
    }

    return used;
}

uint32_t narrowing_make(struct narrowings *all, const char *root, uint64_t badge,
                        const char *paths, uint32_t bytes, uint32_t maker, uint64_t *made)
{
    struct narrowing *from = badge != 0 ? named(all, badge) : NULL;
    unsigned mine = 0;
    size_t i;
    char *kept;

    if ((badge != 0 && from == NULL) || bytes == 0 || bytes > DISK_DATA_MAX
        || paths[bytes - 1] != '\0') {
        return DISK_ERR_BAD_OP;
    }

    for (uint32_t at = 0; at < bytes;) {
        size_t len = strlen(paths + at);
        const char *path = paths + at + 1;

        if (len < 2 || len > DISK_PATH_MAX || (paths[at] != 'r' && paths[at] != 'w')) {
            return DISK_ERR_BAD_OP;
        }

        /* `disk_door_inside` refuses "." and ".." as well. */
        if (from != NULL ? !reaches(from, path, len - 1, paths[at] == 'w')
                           && !holds(all, maker, path, len - 1, paths[at] == 'w')
                         : !disk_door_inside(root, path, len - 1)) {
            return DISK_ERR_DENIED;
        }

        at += (uint32_t)len + 1;
    }

    for (i = 0; from != NULL && i < all->room; i++) {
        mine += all->list[i].paths != NULL && all->list[i].maker == maker;
    }

    kept = mine < NARROWING_EACH ? malloc(bytes) : NULL;

    if (kept == NULL || !find_entry(all, &i)) {
        free(kept);
        return DISK_ERR_NO_ROOM;
    }

    all->list[i].paths = kept;
    all->list[i].bytes = tidy(kept, paths, bytes);
    all->list[i].maker = all->list[i].owner = maker;
    all->list[i].generation++;
    *made = badge_of(all, i);
    return DISK_OK;
}

bool narrowing_give(struct narrowings *all, uint64_t badge, uint32_t maker, uint32_t owner)
{
    struct narrowing *n = named(all, badge);

    if (n == NULL || n->maker == 0 || n->maker != maker || n->owner != maker || owner == 0) {
        return false;
    }

    n->owner = owner;
    return true;
}

long narrowing_held(const struct narrowings *all, uint32_t process, size_t *from,
                    char *out, size_t room)
{
    size_t used = 0;

    for (size_t i = *from; i < all->room; i++) {
        const struct narrowing *n = &all->list[i];

        if (n->paths == NULL || process == 0 || n->owner != process || n->maker == process) {
            continue;
        }

        if (used + n->bytes > room) {
            *from = i;
            return used > 0 ? (long)used : -1;
        }

        memcpy(out + used, n->paths, n->bytes);
        used += n->bytes;
    }

    *from = 0;
    return (long)used;
}

unsigned narrowing_take(struct narrowings *all, uint32_t process, const char *path)
{
    char asked[DISK_PATH_MAX + 2], root[DISK_PATH_MAX + 2];
    size_t len = strlen(path);
    unsigned taken = 0;

    if (process == 0 || len == 0 || len >= DISK_PATH_MAX) {
        return 0;
    }

    asked[0] = 'r';
    memcpy(asked + 1, path, len + 1);
    (void)tidy(root, asked, (uint32_t)len + 2);

    for (size_t i = 0; i < all->room; i++) {
        struct narrowing *n = &all->list[i];
        uint32_t kept = 0;

        if (n->paths == NULL || (n->owner != process && n->maker != process)) {
            continue;
        }

        for (uint32_t at = 0; at < n->bytes;) {
            uint32_t bytes = (uint32_t)strlen(n->paths + at) + 1;

            if (disk_door_inside(root + 1, n->paths + at + 1, bytes - 2)) {
                taken++;
            } else {
                memmove(n->paths + kept, n->paths + at, bytes);
                kept += bytes;
            }

            at += bytes;
        }

        n->bytes = kept;
    }

    return taken;
}

/* Whether a rename ends in one of its folders. A name alone stays in the
 * folder it was in, so a narrowing's own folder cannot be renamed. */
static bool renames_inside(const struct narrowing *n, const struct disk_request *rq)
{
    char to[DISK_PATH_MAX * 2];
    size_t len = strlen(rq->path), name = rq->length;

    if (name == 0 || name >= DISK_PATH_MAX) {
        return false;
    }

    if (memchr(rq->u.to, '/', name) != NULL) {
        return reaches(n, rq->u.to, name, true);
    }

    while (len > 0 && rq->path[len - 1] == '/') {
        len--;
    }

    while (len > 0 && rq->path[len - 1] != '/') {
        len--;
    }

    memcpy(to, rq->path, len);
    memcpy(to + len, rq->u.to, name);
    return reaches(n, to, len + name, true);
}

/* A folder above one it may change, which may be made so that its own can be. */
static bool above(const struct narrowing *n, const char *path)
{
    for (uint32_t at = 0; at < n->bytes; at += (uint32_t)strlen(n->paths + at) + 1) {
        if (n->paths[at] == 'w' && disk_door_above(n->paths + at + 1, path)) {
            return true;
        }
    }

    return false;
}

enum narrowing_answer narrowing_allows(const struct narrowings *all, uint64_t badge,
                                       const struct disk_request *rq)
{
    const struct narrowing *n = named(all, badge);
    bool write = false;

    if (n == NULL) {
        return NARROWING_NOT_ITS;
    }

    /* Every operation is named, so a new one is refused until it is. */
    switch (rq->op) {
    case DISK_OP_ROOM:
    case DISK_OP_SUPER:                     /* how big and how full: no names */
    case DISK_OP_FLUSH:
    case DISK_OP_UNWATCH:
    case DISK_OP_NARROW:                    /* `narrowing_make` looks at its paths */
    case DISK_OP_NARROW_FOR:
        return NARROWING_YES;
    case DISK_OP_LIST:
    case DISK_OP_ROWS:
    case DISK_OP_READ:
    case DISK_OP_GETATTR:
    case DISK_OP_QUERY:
    case DISK_OP_WATCH:
        break;
    case DISK_OP_LOCK:
        write = (rq->flags & (DISK_EXCLUSIVE | DISK_ASK)) == DISK_EXCLUSIVE;
        break;
    case DISK_OP_MKDIR:
        if (above(n, rq->path)) {
            return NARROWING_YES;
        }
        write = true;
        break;
    case DISK_OP_WRITE:
    case DISK_OP_WRITE_AT:
    case DISK_OP_DELETE:
    case DISK_OP_RENAME:
    case DISK_OP_SETATTR:
        write = true;
        break;
    default:
        return NARROWING_NOT_ITS;
    }

    if (!reaches(n, rq->path, DISK_PATH_MAX, false)) {
        return NARROWING_NOT_THERE;
    }

    if (write && !reaches(n, rq->path, DISK_PATH_MAX, true)) {
        return NARROWING_READ_ONLY;
    }

    return rq->op != DISK_OP_RENAME || renames_inside(n, rq) ? NARROWING_YES
                                                             : NARROWING_NOT_THERE;
}

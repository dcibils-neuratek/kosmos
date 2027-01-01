/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Keeps what a person allowed each application, for its exact files
 * (`docs/security.md` D7). The record is `/Permissions/apps`, outside /Home,
 * on a door of the disk server that only this process holds.
 *
 * It reads an application's files itself, so whoever asks can only name one.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "crypto.h"
#include "diskask.h"
#include "kosmos.h"
#include "permitproto.h"
#include "permits.h"
#include "init/say.h"
#include "clock_epoch.h"

void permitd_server(long door, long record_disk, long home_disk, long console_cap, long device_cap);

#define FOLDER   "/Permissions"
#define RECORD   FOLDER "/apps"
#define BROKEN   FOLDER "/apps.unread"

#define READ_AT_ONCE (1024u * 1024u)
#define TEXT_MOST    (16u * 1024u * 1024u)
#define FILES_MOST   4096u      /* of one application */
#define DEEP_MOST    8u

static struct diskask record = { .ep = -1 };
static struct diskask home = { .ep = -1 };
static long console = -1, devices = -1;
static struct permits all;
static bool kept;               /* the disk keeps the record */
static long region = -1;
static uint8_t *bytes_at;

static void note(const char *what, const char *which)
{
    struct say_line line;

    say_begin(&line);
    say_text(&line, "permits: ");
    say_text(&line, what);
    say_text(&line, which);
    say_send(console, &line);
}

/* A file whole, which the caller frees, or NULL. */
static char *file_read(struct diskask *disk, const char *path, size_t *length)
{
    uint64_t size, had = 0;
    char *text;

    if (diskask(disk, DISK_OP_GETATTR, path, 0, 0, 0, -1, NULL, 0) != DISK_OK
        || diskask_said(disk)->node.kind != DISK_KIND_FILE || diskask_said(disk)->node.size > TEXT_MOST) {
        return NULL;
    }

    size = diskask_said(disk)->node.size;
    text = malloc((size_t)size + 1u);

    while (text != NULL && had < size) {
        uint64_t want = size - had < READ_AT_ONCE ? size - had : READ_AT_ONCE;

        if (diskask(disk, DISK_OP_READ, path, DISK_REGION, had, want, region, NULL, 0) != DISK_OK
            || diskask_said(disk)->bytes != want) {
            free(text);
            return NULL;
        }

        memcpy(text + had, bytes_at, (size_t)want);
        had += want;
    }

    if (text != NULL) {
        text[size] = '\0';
        *length = (size_t)size;
    }

    return text;
}

static bool save(void)
{
    size_t length = 0;
    char *text;
    long cap = -1;
    uint8_t *at = NULL;
    bool good = false;

    if (!kept) {
        return true;
    }

    text = permits_text(&all, &length);

    if (text != NULL && diskask_region(&cap, &at, length)) {
        memcpy(at, text, length);
        good = diskask(&record, DISK_OP_WRITE, RECORD, DISK_REGION, 0, length, cap, NULL, 0) == DISK_OK;
        (void)kosmos_share_unmap((unsigned long)(uintptr_t)at, (length + 4095u) / 4096u);
        diskask_drop(&cap);
    }

    free(text);

    if (!good) {
        note("couldn't save your answers", "");
    }

    return good;
}

/*
 * ------------------------------------------------------------------------
 * An application's files.
 * ------------------------------------------------------------------------
 */

static bool look(void *with, const char *path, uint64_t *size, uint64_t *stamp)
{
    const struct disk_node *node;

    (void)with;

    if (diskask(&home, DISK_OP_GETATTR, path, 0, 0, 0, -1, NULL, 0) != DISK_OK) {
        return false;
    }

    node = &diskask_said(&home)->node;
    *size = node->size;
    *stamp = node->mtime;
    return node->kind == DISK_KIND_FILE;
}

static bool sum_of(void *with, const char *path, uint8_t sum[32])
{
    struct sha256 s;
    uint64_t at = 0;

    (void)with;
    sha256_init(&s);

    for (;;) {
        uint64_t got;

        if (diskask(&home, DISK_OP_READ, path, DISK_REGION, at, READ_AT_ONCE, region, NULL, 0) != DISK_OK) {
            return false;
        }

        got = diskask_said(&home)->bytes;

        if (got == 0 || got > READ_AT_ONCE) {
            sha256_final(&s, sum);
            return got == 0;
        }

        sha256_update(&s, bytes_at, (size_t)got);
        at += got;
    }
}

static const struct permit_disk disk = { NULL, look, sum_of };

static bool file_noted(struct permit *p, const char *path)
{
    uint64_t size, stamp;
    uint8_t sum[32];

    return p->file_count < FILES_MOST && look(NULL, path, &size, &stamp) && sum_of(NULL, path, sum)
        && permit_file_add(p, path, size, stamp, sum);
}

static bool runs(const char *name)
{
    size_t n = strlen(name);

    return n > 4u && (strcmp(name + n - 4u, ".lua") == 0 || strcmp(name + n - 4u, ".elf") == 0);
}

/* The names in `folder`, each with its zero byte, which the caller frees. */
static char *folder_list(const char *folder, size_t *length)
{
    char *names = NULL;
    uint64_t offset = 0;
    bool more = true;

    *length = 0;

    while (more) {
        const struct disk_reply *rp = diskask_said(&home);
        char *bigger = diskask_list(&home, folder, offset, names, *length) == DISK_OK
                     ? realloc(names, *length + rp->length + 1u) : NULL;

        if (bigger == NULL) {
            free(names);
            return NULL;
        }

        names = bigger;
        memcpy(names + *length, rp->u.data, rp->length);
        *length += rp->length;
        offset = rp->offset;
        more = rp->more != 0;
    }

    return names;
}

static bool joined(char out[PERMIT_PATH], const char *folder, const char *name)
{
    size_t n = strlen(folder), m = strlen(name);

    if (n + m + 2u > PERMIT_PATH) {
        return false;
    }

    memcpy(out, folder, n);
    out[n] = '/';
    memcpy(out + n + 1u, name, m + 1u);
    return true;
}

/* The programs in `folder` and below it. */
static bool folder_noted(struct permit *p, const char *folder, unsigned deep)
{
    size_t length = 0;
    char *names = deep < DEEP_MOST ? folder_list(folder, &length) : NULL;
    bool good = names != NULL;

    for (size_t at = 0; good && at < length; at += strlen(names + at) + 1u) {
        char path[PERMIT_PATH];

        good = joined(path, folder, names + at)
            && diskask(&home, DISK_OP_GETATTR, path, 0, 0, 0, -1, NULL, 0) == DISK_OK;

        if (good && diskask_said(&home)->node.kind == DISK_KIND_DIR) {
            good = folder_noted(p, path, deep + 1u);
        } else if (good && runs(names + at)) {
            good = file_noted(p, path);
        }
    }

    free(names);
    return good;
}

/* `p`'s files as they are now. On a failure it has none, so it fits nothing. */
static bool noted(struct permit *p)
{
    bool good;

    permit_files_clear(p);

    if (diskask(&home, DISK_OP_GETATTR, p->unit, 0, 0, 0, -1, NULL, 0) != DISK_OK) {
        return false;
    }

    good = diskask_said(&home)->node.kind == DISK_KIND_DIR ? folder_noted(p, p->unit, 0)
                                                           : file_noted(p, p->unit);

    if (!good) {
        permit_files_clear(p);
    }

    return good && p->file_count > 0;
}

/* A record for the package in `unit`, from its manifest. `checked` when its
 * files were held to that manifest a moment ago, so their stamps are kept. */
static uint32_t installed(const char *unit, const char *text, size_t length, bool checked)
{
    struct permit *p = permits_make(&all, unit);

    if (p == NULL) {
        return PERMIT_ERR_MEMORY;
    }

    permit_files_clear(p);
    permit_yes_clear(p);
    p->packaged = true;

    if (!permit_manifest(p, text, length)) {
        permits_drop(&all, unit);
        return PERMIT_ERR_READ;
    }

    for (size_t i = 0; checked && i < p->file_count; i++) {
        uint64_t size;

        if (!look(NULL, p->files[i].path, &size, &p->files[i].stamp)) {
            p->files[i].stamp = 0;
        }
    }

    return PERMIT_OK;
}

/*
 * ------------------------------------------------------------------------
 * The doors.
 * ------------------------------------------------------------------------
 */

static uint32_t check(const struct permit_request *rq, const char *unit, struct permit_reply *rp)
{
    struct permit *p = permits_find(&all, unit);
    bool changed = false;

    if (permit_built_in(unit)) {
        rp->state = PERMIT_SAME;
    } else if (p != NULL) {
        rp->packaged = p->packaged;
        rp->state = permit_same(p, &disk, &changed) ? PERMIT_SAME : PERMIT_CHANGED;

        if (rp->state == PERMIT_CHANGED && !p->told) {
            p->told = true;
            changed = permit_note(&all, clock_epoch(devices), 'c', unit, "");
        }
    }

    for (uint32_t at = 0; at < rq->bytes; at += (uint32_t)strlen(rq->data + at) + 1u) {
        const char *what = rq->data + at;
        int said = p != NULL && rp->state == PERMIT_SAME ? permit_answered(p, what) : -1;

        if (said < 0 && permit_built_in(unit)) {
            said = 1;
        }

        /* What a package declares was shown before a person installed it. */
        if (said < 0 && p != NULL && p->packaged && rp->state == PERMIT_SAME) {
            said = 1;
            changed = permit_answer(p, what, true) || changed;
        }

        rp->data[rp->bytes++] = said < 0 ? '?' : said ? 'y' : 'n';
    }

    if (changed) {
        (void)save();
    }

    return PERMIT_OK;
}

static uint32_t list(const struct permit_request *rq, struct permit_reply *rp)
{
    const struct permit *p = NULL;
    size_t count = all.count;

    if (rq->path[0] != '\0') {
        char unit[PERMIT_PATH];

        p = permit_unit(rq->path, unit) ? permits_find(&all, unit) : permits_find(&all, rq->path);

        if (p == NULL) {
            return PERMIT_ERR_NONE;
        }

        count = p->answer_count;
    }

    for (size_t i = rq->from; i < count; i++) {
        const char *s = p != NULL ? p->answers[i].what : all.list[i].unit;
        size_t n = strlen(s) + 1u;

        if (rp->bytes + n + 1u > sizeof(rp->data)) {
            rp->next = (uint32_t)i;
            break;
        }

        rp->data[rp->bytes] = p != NULL ? (p->answers[i].yes ? 'y' : 'n') : all.list[i].packaged ? 'P' : 'H';
        memcpy(rp->data + rp->bytes + 1u, s, n);
        rp->bytes += (uint32_t)n + 1u;
    }

    return PERMIT_OK;
}

static uint32_t events(const struct permit_request *rq, struct permit_reply *rp)
{
    for (size_t i = rq->from; i < all.event_count; i++) {
        const struct permit_event *e = &all.events[all.event_count - 1u - i];
        int n = snprintf(rp->data + rp->bytes, sizeof(rp->data) - rp->bytes, "%llu %c %s",
                         (unsigned long long)e->when, e->kind, e->text);

        if (n < 0 || (size_t)n >= sizeof(rp->data) - rp->bytes) {
            rp->next = (uint32_t)i;
            break;
        }

        rp->bytes += (uint32_t)n + 1u;
    }

    return PERMIT_OK;
}

static uint32_t manage(const struct permit_request *rq, const char *unit)
{
    struct permit *p = permits_find(&all, unit);
    uint32_t error = PERMIT_OK;
    bool changed = false;

    switch (rq->op) {
    case PERMIT_OP_ANSWER:
        if (p == NULL) {
            p = permits_make(&all, unit);

            if (p == NULL) {
                return PERMIT_ERR_MEMORY;
            }

            if (!permit_built_in(unit) && !noted(p)) {
                permits_drop(&all, unit);
                return PERMIT_ERR_READ;
            }
        } else if (!permit_built_in(unit) && !permit_same(p, &disk, &changed)) {
            return PERMIT_ERR_CHANGED;
        }

        if (rq->bytes == 0 || !permit_answer(p, rq->data, rq->yes != 0)) {
            return PERMIT_ERR_BAD_OP;
        }

        (void)permit_note(&all, clock_epoch(devices), rq->yes != 0 ? 'y' : 'n', unit, rq->data);
        break;

    case PERMIT_OP_KEEP:
        if (p == NULL) {
            return PERMIT_ERR_NONE;
        }

        if (permit_same(p, &disk, &changed)) {
            break;
        }

        p->packaged = false;
        p->told = false;
        (void)permit_note(&all, clock_epoch(devices), 'k', unit, "");
        error = noted(p) ? PERMIT_OK : PERMIT_ERR_READ;
        break;

    case PERMIT_OP_INSTALL: {
        char path[PERMIT_PATH + 16];
        size_t length = 0, n = strlen(rq->path);
        char *text;

        memcpy(path, rq->path, n);
        memcpy(path + n, "/package.txt", sizeof("/package.txt"));
        text = file_read(&home, path, &length);
        error = text != NULL ? installed(unit, text, length, true) : PERMIT_ERR_READ;
        free(text);
        break;
    }

    case PERMIT_OP_FORGET:
        if (p == NULL) {
            return PERMIT_ERR_NONE;
        }

        permits_drop(&all, unit);
        break;

    default:
        return PERMIT_ERR_BAD_OP;
    }

    return !save() && error == PERMIT_OK ? PERMIT_ERR_SAVE : error;
}

/* Whether the path ends, and `data` is strings each with its end. */
static bool whole(const struct permit_request *rq)
{
    return memchr(rq->path, '\0', sizeof(rq->path)) != NULL && rq->bytes <= sizeof(rq->data)
        && (rq->bytes == 0 || rq->data[rq->bytes - 1u] == '\0');
}

static void answer(const struct message *msg, uint64_t sender, bool manages)
{
    static struct permit_request rq;
    static struct message out;
    struct permit_reply *rp = (struct permit_reply *)(void *)out.data;
    char unit[PERMIT_PATH];

    memset(&out, 0, sizeof(out));
    out.length = sizeof(*rp);
    rp->error = PERMIT_ERR_BAD_OP;

    if (msg->length == sizeof(rq)) {
        memcpy(&rq, msg->data, sizeof(rq));

        if (!whole(&rq)) {
            rp->error = PERMIT_ERR_BAD_OP;
        } else if (rq.op == PERMIT_OP_LIST) {
            rp->error = manages ? list(&rq, rp) : PERMIT_ERR_BAD_OP;
        } else if (rq.op == PERMIT_OP_EVENTS) {
            rp->error = manages ? events(&rq, rp) : PERMIT_ERR_BAD_OP;
        } else if (rq.op == PERMIT_OP_CLEAR && manages) {
            while (all.event_count > 0) {
                free(all.events[--all.event_count].text);
            }

            rp->error = save() ? PERMIT_OK : PERMIT_ERR_SAVE;
        } else if (rq.op == PERMIT_OP_INSTALL && manages && strncmp(rq.path, "/Home/", 6) == 0
                   && strlen(rq.path) + 2u < sizeof(unit)) {
            /* A folder is named by itself: any file in it says its unit. */
            char inside[PERMIT_PATH];
            size_t n = strlen(rq.path);

            memcpy(inside, rq.path, n);
            memcpy(inside + n, "/x", 3);
            rp->error = permit_unit(inside, unit) && strlen(unit) == n ? manage(&rq, unit) : PERMIT_ERR_PATH;
        } else if (!permit_unit(rq.path, unit)) {
            rp->error = PERMIT_ERR_PATH;
        } else if (rq.op == PERMIT_OP_CHECK) {
            rp->error = check(&rq, unit, rp);
        } else if (manages) {
            rp->error = manage(&rq, unit);
        }
    }

    (void)kosmos_reply(sender, &out);
}

/*
 * ------------------------------------------------------------------------
 * The start.
 * ------------------------------------------------------------------------
 */

/* The packages in `folder`, each by the manifest in its own folder. */
static void adopt(const char *folder)
{
    size_t length = 0;
    char *names = folder_list(folder, &length);

    for (size_t at = 0; names != NULL && at < length; at += strlen(names + at) + 1u) {
        char unit[PERMIT_PATH], path[PERMIT_PATH + 16], *text;
        size_t bytes = 0;

        if (!joined(unit, folder, names + at)) {
            continue;
        }

        memcpy(path, unit, strlen(unit));
        memcpy(path + strlen(unit), "/package.txt", sizeof("/package.txt"));
        text = file_read(&home, path, &bytes);

        if (text != NULL) {
            (void)installed(unit, text, bytes, false);
        }

        free(text);
    }

    free(names);
}

static void load(void)
{
    size_t length = 0;
    char *text;
    uint32_t e = diskask(&record, DISK_OP_MKDIR, FOLDER, 0, 0, 0, -1, NULL, 0);

    kept = e == DISK_OK || (diskask(&record, DISK_OP_GETATTR, FOLDER, 0, 0, 0, -1, NULL, 0) == DISK_OK
                            && diskask_said(&record)->node.kind == DISK_KIND_DIR);

    if (!kept) {
        note("there is no disk; what a person allows lasts until the computer turns off", "");
        return;
    }

    if (diskask(&record, DISK_OP_GETATTR, RECORD, 0, 0, 0, -1, NULL, 0) != DISK_OK) {
        /* The first start with a record takes what is installed already. */
        adopt("/Home/Apps");
        adopt("/Home/System/Apps");
        adopt("/Home/System");
        (void)save();
        return;
    }

    text = file_read(&record, RECORD, &length);

    /* An unread record allows nothing. It is never taken for a first start. */
    if (text == NULL || !permits_read(&all, text, length)) {
        note("couldn't read your answers; the file is now ", BROKEN);
        (void)diskask(&record, DISK_OP_DELETE, BROKEN, 0, 0, 0, -1, NULL, 0);
        (void)diskask(&record, DISK_OP_RENAME, RECORD, 0, 0, 0, -1, BROKEN, sizeof(BROKEN) - 1u);
        (void)save();
    }

    free(text);
}

void permitd_server(long door, long record_disk, long home_disk, long console_cap, long device_cap)
{
    static struct message msg;

    console = console_cap;
    devices = device_cap;
    record.ep = record_disk;
    home.ep = home_disk;

    if (!diskask_region(&region, &bytes_at, READ_AT_ONCE)) {
        note("no memory to start with", "");
        return;
    }

    load();

    for (;;) {
        uint64_t sender = 0;

        if (kosmos_receive(door, &msg, &sender, 0, 0) != 0) {
            return;
        }

        (void)kosmos_cap_refuse(&msg);
        answer(&msg, sender, msg.badge == PERMIT_DOOR_MANAGE);
    }
}

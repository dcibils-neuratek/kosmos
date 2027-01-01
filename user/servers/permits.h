/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * What a person allowed each application, kept for its exact files
 * (`docs/security.md` D7). `permitd` keeps one of these on the disk.
 */

#ifndef KOSMOS_PERMITS_H
#define KOSMOS_PERMITS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define PERMIT_PATH 512u

/* A file larger than this is read again only when its stamp changes. */
#define PERMIT_BY_STAMP (1024u * 1024u)

struct permit_file {
    char    *path;              /* from the top of the disk */
    uint64_t size;
    uint64_t stamp;             /* when it was last read; 0 for never */
    uint8_t  sum[32];
};

struct permit_answer {
    char *what;                 /* "camera", "r/Home/Photos", "w/Home/Music" */
    bool  yes;
};

struct permit {
    char *unit;                 /* an application's folder, or one file */
    bool  packaged;             /* Packages installed it */
    bool  told;                 /* its change is among the events; not kept */
    struct permit_file *files;
    size_t file_count;
    struct permit_answer *answers;
    size_t answer_count;
};

/* How many things that happened are kept, the oldest forgotten first. */
#define PERMIT_EVENTS 200u

/* Something that happened: `y` and `n` an answer, `c` the files changed, `k`
 * allowed again as they are, `i` installed. */
struct permit_event {
    uint64_t when;              /* seconds since 1970, or 0 */
    char     kind;
    char    *text;              /* the unit, a tab and what was asked for */
};

struct permits {
    struct permit *list;
    size_t count;
    struct permit_event *events;
    size_t event_count;
};

/* How a file is looked at on the disk. Each returns false without the file. */
struct permit_disk {
    void *with;
    bool (*look)(void *with, const char *path, uint64_t *size, uint64_t *stamp);
    bool (*sum)(void *with, const char *path, uint8_t sum[32]);
};

/*
 * What `path` belongs to: its folder in /Home/Apps or /Home/System/Apps, the
 * latter also seen as /Kosmos/Apps, or itself. False for a path outside /Home
 * and Kosmos's own programs, or one with a part that is empty or made of dots.
 */
bool permit_unit(const char *path, char out[PERMIT_PATH]);

/* Whether a unit is a program of Kosmos's own image, which has no files here
 * and has what it asks for unless a person said no. */
bool permit_built_in(const char *unit);

bool permit_note(struct permits *all, uint64_t when, char kind, const char *unit, const char *what);

/* The record of a unit, or NULL. The disk tells no capitals apart. */
struct permit *permits_find(const struct permits *all, const char *unit);

/* The same, made empty when there is none. NULL without memory. */
struct permit *permits_make(struct permits *all, const char *unit);

void permits_drop(struct permits *all, const char *unit);
void permits_free(struct permits *all);

bool permit_file_add(struct permit *p, const char *path, uint64_t size, uint64_t stamp,
                     const uint8_t sum[32]);
void permit_files_clear(struct permit *p);

/* 1 for yes, 0 for no, -1 when nobody answered. A yes to change a folder is a
 * yes to read it, and a no to read one is a no to change it. */
int permit_answered(const struct permit *p, const char *what);
bool permit_answer(struct permit *p, const char *what, bool yes);

/* Takes back every yes. What a person refused stays refused. */
void permit_yes_clear(struct permit *p);

/* Whether each of its files is as it was. Notes the new stamp of one it read,
 * and says so in `noted`. */
bool permit_same(struct permit *p, const struct permit_disk *disk, bool *noted);

/* The list as text, which the caller frees, and back. Reading fails whole. */
char *permits_text(const struct permits *all, size_t *bytes);
bool permits_read(struct permits *all, const char *text, size_t bytes);

/*
 * A package's manifest: each file it names added under the record's unit,
 * with a stamp of 0. False when it names none or is not a manifest.
 */
bool permit_manifest(struct permit *p, const char *text, size_t bytes);

#endif

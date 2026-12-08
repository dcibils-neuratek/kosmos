/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Folder Kit's core: a folder's rows, sorted and filtered, in C so
 * that 10,000 rows never become 10,000 Lua tables.
 */
#ifndef KOSMOS_FOLDER_H
#define KOSMOS_FOLDER_H

#include <stddef.h>
#include <stdint.h>

#include "rowsproto.h"

enum folder_key { FOLDER_NAME, FOLDER_SIZE, FOLDER_KIND, FOLDER_MODIFIED, FOLDER_CREATED };

struct folder {
    char *bytes;                        /* our copy of the region */
    size_t size;
    const struct rows_row *rows;
    uint32_t count;
    int more;
    uint64_t next;

    uint32_t *order;                    /* the rows shown, as indices into `rows` */
    uint32_t shown;

    enum folder_key key;
    int reversed;
    int folders_only;
    char *words;                        /* every word must be in the name */
    char *exts;                         /* "jpg png": files must end in one */
};

/* Copies and checks a region of rows. Returns NULL, or why it was refused. */
const char *folder_load(struct folder *f, const void *region, size_t bytes);
void folder_free(struct folder *f);

/* Returns the key a name stands for, or -1. */
int folder_key_named(const char *name);

/* Sets what is shown and in what order, then recomputes `order`. */
void folder_sort(struct folder *f, enum folder_key key, int reversed);
const char *folder_filter(struct folder *f, const char *words, const char *exts,
                          int folders_only);

const char *folder_name(const struct folder *f, uint32_t row, size_t *len);
const char *folder_type(const struct folder *f, uint32_t row, size_t *len);

/* Positions in `order`: the first from `from` whose name starts with
 * `prefix`, wrapping round, or the row with exactly this name. -1 if none. */
long folder_find(const struct folder *f, const char *prefix, size_t len, uint32_t from);
long folder_index(const struct folder *f, const char *name, size_t len);

#endif

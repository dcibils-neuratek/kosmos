/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* The Folder Kit's core. See folder.h. */

#include <stdlib.h>
#include <string.h>

#include "../fold/fold.h"
#include "folder.h"

static const char *const key_names[] = { "name", "size", "kind", "modified", "created" };

static int in_region(size_t size, uint32_t at, uint32_t len)
{
    return (size_t)at <= size && len <= size - at;
}

const char *folder_load(struct folder *f, const void *region, size_t bytes)
{
    const struct rows_head *head = region;
    uint32_t i;

    memset(f, 0, sizeof *f);

    if (bytes < sizeof *head || head->magic != ROWS_MAGIC) return "not a region of rows";
    if (head->count > (bytes - sizeof *head) / sizeof(struct rows_row)) {
        return "more rows than the region holds";
    }

    f->bytes = malloc(bytes);
    f->order = malloc(((size_t)head->count + 1) * sizeof *f->order);
    if (f->bytes == NULL || f->order == NULL) {
        folder_free(f);
        return "no memory for the rows";
    }

    /* The server still holds the region, so check our own copy. */
    memcpy(f->bytes, region, bytes);
    head = (const struct rows_head *)f->bytes;
    f->size = bytes;
    f->rows = (const struct rows_row *)(head + 1);
    f->count = head->count;
    f->more = head->more != 0;
    f->next = head->next;

    for (i = 0; i < f->count; i++) {
        const struct rows_row *r = &f->rows[i];

        if (r->name_len == 0 || !in_region(bytes, r->name_at, r->name_len) ||
            !in_region(bytes, r->type_at, r->type_len) ||
            (r->kind != ROWS_FILE && r->kind != ROWS_FOLDER)) {
            folder_free(f);
            return "a row that does not make sense";
        }
    }

    folder_sort(f, FOLDER_NAME, 0);
    return NULL;
}

void folder_free(struct folder *f)
{
    free(f->bytes);
    free(f->order);
    free(f->words);
    free(f->exts);
    memset(f, 0, sizeof *f);
}

int folder_key_named(const char *name)
{
    int i;

    for (i = 0; i < (int)(sizeof key_names / sizeof key_names[0]); i++) {
        if (strcmp(name, key_names[i]) == 0) return i;
    }
    return -1;
}

const char *folder_name(const struct folder *f, uint32_t row, size_t *len)
{
    *len = f->rows[row].name_len;
    return f->bytes + f->rows[row].name_at;
}

const char *folder_type(const struct folder *f, uint32_t row, size_t *len)
{
    *len = f->rows[row].type_len;
    return f->bytes + f->rows[row].type_at;
}

/* The extension of a file's name, after its last dot; empty for a folder. */
static const char *extension(const struct folder *f, uint32_t row, size_t *len)
{
    size_t n;
    const char *name = folder_name(f, row, &n), *dot = NULL, *p;

    for (p = name; p < name + n; p++) {
        if (*p == '.') dot = p;
    }
    if (f->rows[row].kind == ROWS_FOLDER || dot == NULL || dot == name) {
        *len = 0;
        return name;
    }
    *len = (size_t)(name + n - dot - 1);
    return dot + 1;
}

static int by_number(uint64_t a, uint64_t b)
{
    return (a > b) - (a < b);
}

/* When a row was made: its created date, else its modified one, else 0. */
static uint64_t made(const struct rows_row *r)
{
    if (r->created != 0) return r->created;
    return (r->flags & ROWS_DATED) ? r->modified : 0;
}

static int compare(const struct folder *f, uint32_t a, uint32_t b)
{
    const struct rows_row *x = &f->rows[a], *y = &f->rows[b];
    const char *s, *t;
    size_t sn, tn;
    int c = 0;

    if (x->kind != y->kind) return (x->kind == ROWS_FOLDER) ? -1 : 1;

    switch (f->key) {
    case FOLDER_SIZE:     c = by_number(x->size, y->size); break;
    case FOLDER_MODIFIED: c = by_number(x->modified, y->modified); break;
    case FOLDER_CREATED:  c = by_number(made(x), made(y)); break;
    case FOLDER_KIND:
        s = x->type_len ? folder_type(f, a, &sn) : extension(f, a, &sn);
        t = y->type_len ? folder_type(f, b, &tn) : extension(f, b, &tn);
        c = fold_compare(s, sn, t, tn);
        break;
    case FOLDER_NAME:
        break;
    }
    if (c == 0) {
        s = folder_name(f, a, &sn);
        t = folder_name(f, b, &tn);
        c = fold_compare(s, sn, t, tn);
    }
    return f->reversed ? -c : c;
}

/* A stable merge sort of `order`, using `tmp` of the same length. */
static void merge_sort(const struct folder *f, uint32_t *v, uint32_t *tmp, uint32_t n)
{
    uint32_t half = n / 2, i = 0, j = half, k = 0;

    if (n < 2) return;
    merge_sort(f, v, tmp, half);
    merge_sort(f, v + half, tmp, n - half);

    while (i < half && j < n) {
        tmp[k++] = (compare(f, v[j], v[i]) < 0) ? v[j++] : v[i++];
    }
    while (i < half) tmp[k++] = v[i++];
    while (j < n) tmp[k++] = v[j++];
    memcpy(v, tmp, n * sizeof *v);
}

/* Steps to the next space-separated word in `*p`. Returns 0 at the end. */
static int next_word(const char **p, const char **word, size_t *len)
{
    const char *w = *p, *end;

    while (*w == ' ') w++;
    if (*w == '\0') return 0;
    for (end = w; *end && *end != ' '; end++) {}
    *word = w;
    *len = (size_t)(end - w);
    *p = end;
    return 1;
}

static int has_all_words(const char *list, const char *name, size_t n)
{
    const char *w;
    size_t len;

    while (next_word(&list, &w, &len)) {
        if (!fold_contains(name, n, w, len)) return 0;
    }
    return 1;
}

static int has_extension(const char *list, const char *name, size_t n)
{
    const char *w;
    size_t len;

    while (next_word(&list, &w, &len)) {
        if (len < n && name[n - len - 1] == '.' && fold_equal(name + n - len, len, w, len)) {
            return 1;
        }
    }
    return 0;
}

static int shown(const struct folder *f, uint32_t row)
{
    size_t n;
    const char *name = folder_name(f, row, &n);
    int folder = f->rows[row].kind == ROWS_FOLDER;

    if (f->folders_only && !folder) return 0;
    if (f->words && !has_all_words(f->words, name, n)) return 0;
    if (f->exts && !folder && !has_extension(f->exts, name, n)) return 0;
    return 1;
}

static void update(struct folder *f)
{
    uint32_t i, *tmp;

    f->shown = 0;
    for (i = 0; i < f->count; i++) {
        if (shown(f, i)) f->order[f->shown++] = i;
    }

    tmp = malloc(((size_t)f->shown + 1) * sizeof *tmp);
    if (tmp == NULL) return;            /* left in folder order */
    merge_sort(f, f->order, tmp, f->shown);
    free(tmp);
}

void folder_sort(struct folder *f, enum folder_key key, int reversed)
{
    f->key = key;
    f->reversed = reversed;
    update(f);
}

static char *copy(const char *s)
{
    char *c;

    if (s == NULL || *s == '\0') return NULL;
    c = malloc(strlen(s) + 1);
    if (c != NULL) strcpy(c, s);
    return c;
}

const char *folder_filter(struct folder *f, const char *words, const char *exts,
                          int folders_only)
{
    free(f->words);
    free(f->exts);
    f->words = copy(words);
    f->exts = copy(exts);
    f->folders_only = folders_only;
    if ((words && *words && !f->words) || (exts && *exts && !f->exts)) {
        return "no memory for the filter";
    }
    update(f);
    return NULL;
}

long folder_find(const struct folder *f, const char *prefix, size_t len, uint32_t from)
{
    uint32_t i, at;
    size_t n;
    const char *name;

    for (i = 0; i < f->shown; i++) {
        at = (from + i) % f->shown;
        name = folder_name(f, f->order[at], &n);
        if (fold_prefix(name, n, prefix, len)) return (long)at;
    }
    return -1;
}

long folder_index(const struct folder *f, const char *name, size_t len)
{
    uint32_t i;
    size_t n;
    const char *s;

    for (i = 0; i < f->shown; i++) {
        s = folder_name(f, f->order[i], &n);
        if (n == len && memcmp(s, name, n) == 0) return (long)i;
    }
    return -1;
}

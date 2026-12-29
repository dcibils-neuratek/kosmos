/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Which pages are free: a bit a page, and above it an index.
 *
 * Each level has a bit for every word of the level below it, set when that
 * word is not zero. Finding a free page looks at a word or two a level,
 * however many pages are in use.
 */
#ifndef KOSMOS_KERNEL_FREEMAP_H
#define KOSMOS_KERNEL_FREEMAP_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define FREEMAP_LEVELS  4u
#define FREEMAP_NONE    ((size_t)-1)

struct freemap {
    size_t    pages;
    uint64_t *level[FREEMAP_LEVELS];    /* level[0] is the pages themselves */
    size_t    words[FREEMAP_LEVELS];
};

/* How many 64-bit words a map of `pages` needs, all its levels together. */
size_t freemap_words(size_t pages);

/* Sets up a map in `memory`, with every page used. */
void freemap_init(struct freemap *map, uint64_t *memory, size_t pages);

bool freemap_is_free(const struct freemap *map, size_t page);
void freemap_set_free(struct freemap *map, size_t page);
void freemap_set_used(struct freemap *map, size_t page);

/* The first free page at or after `from`, or FREEMAP_NONE. */
size_t freemap_next(const struct freemap *map, size_t from);

/* The first of `count` free pages in a row, or FREEMAP_NONE. */
size_t freemap_run(const struct freemap *map, size_t count);

#endif

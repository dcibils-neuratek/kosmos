/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* The map of free pages. No lock here: the caller holds one. */

#include "freemap.h"

static size_t words_for(size_t bits)
{
    return (bits + 63) / 64;
}

size_t freemap_words(size_t pages)
{
    size_t bits = pages, all = 0;
    unsigned l;

    for (l = 0; l < FREEMAP_LEVELS; l++) {
        bits = words_for(bits);
        all += bits;
    }

    return all;
}

void freemap_init(struct freemap *map, uint64_t *memory, size_t pages)
{
    size_t bits = pages, i;
    unsigned l;

    map->pages = pages;

    for (l = 0; l < FREEMAP_LEVELS; l++) {
        bits = words_for(bits);
        map->level[l] = memory;
        map->words[l] = bits;

        for (i = 0; i < bits; i++) {
            memory[i] = 0;
        }

        memory += bits;
    }
}

bool freemap_is_free(const struct freemap *map, size_t page)
{
    return (map->level[0][page / 64] >> (page % 64)) & 1;
}

void freemap_set_free(struct freemap *map, size_t page)
{
    size_t at = page;
    unsigned l;

    for (l = 0; l < FREEMAP_LEVELS; l++) {
        uint64_t *word = &map->level[l][at / 64];
        bool had_some = *word != 0;

        *word |= (uint64_t)1 << (at % 64);

        if (had_some) {
            return;                     /* the levels above say so already */
        }

        at /= 64;
    }
}

void freemap_set_used(struct freemap *map, size_t page)
{
    size_t at = page;
    unsigned l;

    for (l = 0; l < FREEMAP_LEVELS; l++) {
        uint64_t *word = &map->level[l][at / 64];

        *word &= ~((uint64_t)1 << (at % 64));

        if (*word != 0) {
            return;
        }

        at /= 64;
    }
}

size_t freemap_next(const struct freemap *map, size_t from)
{
    size_t at = from;
    unsigned l;

    /* Up, until a level has something at or after `at`. */
    for (l = 0; l < FREEMAP_LEVELS; l++) {
        size_t w = at / 64;
        uint64_t left;

        if (w >= map->words[l]) {
            return FREEMAP_NONE;
        }

        left = map->level[l][w] & (~(uint64_t)0 << (at % 64));

        /* The top level is not indexed, and is a word for 64 GB. */
        while (left == 0 && l == FREEMAP_LEVELS - 1 && ++w < map->words[l]) {
            left = map->level[l][w];
        }

        if (left != 0) {
            at = w * 64 + (size_t)__builtin_ctzll(left);
            break;
        }

        at = w + 1;
    }

    if (l == FREEMAP_LEVELS) {
        return FREEMAP_NONE;
    }

    /* And down again, to the page. */
    while (l > 0) {
        l--;
        at = at * 64 + (size_t)__builtin_ctzll(map->level[l][at]);
    }

    return at;
}

size_t freemap_run(const struct freemap *map, size_t count)
{
    size_t start = freemap_next(map, 0);

    while (start != FREEMAP_NONE && count <= map->pages - start) {
        size_t i = 1;

        while (i < count && freemap_is_free(map, start + i)) {
            i++;
        }

        if (i >= count) {
            return start;
        }

        start = freemap_next(map, start + i);
    }

    return FREEMAP_NONE;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The map of free pages against a byte a page: random changes over maps of
 * awkward sizes, every answer compared. And the case it was written for,
 * a page low down given back and taken again with the rest of the memory in
 * use, timed beside a plain search.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "../kernel/freemap.h"

static int checks, failures;

static void check(bool ok, const char *what, size_t pages)
{
    checks++;

    if (!ok) {
        failures++;
        printf("FAIL: %s, in a map of %zu pages\n", what, pages);
    }
}

static size_t plain_run(const unsigned char *is_free, size_t pages, size_t from, size_t count)
{
    size_t start, i;

    for (start = from; start + count <= pages; start++) {
        for (i = 0; i < count && is_free[start + i]; i++) {
        }

        if (i == count) {
            return start;
        }
    }

    return FREEMAP_NONE;
}

static bool index_true(const struct freemap *m)
{
    unsigned l;
    size_t w;

    for (l = 1; l < FREEMAP_LEVELS; l++) {
        for (w = 0; w < m->words[l - 1]; w++) {
            bool said = (m->level[l][w / 64] >> (w % 64)) & 1;

            if (said != (m->level[l - 1][w] != 0)) {
                return false;
            }
        }
    }

    return true;
}

static void compare(size_t pages, unsigned steps)
{
    size_t words = freemap_words(pages), i;
    uint64_t *memory = malloc((words + 1) * 8);
    unsigned char *is_free = calloc(pages, 1);
    struct freemap m;
    bool same = true, runs = true;
    unsigned s;

    memset(memory, 0xa5, (words + 1) * 8);
    freemap_init(&m, memory, pages);
    check(freemap_next(&m, 0) == FREEMAP_NONE, "a new map had a free page", pages);

    for (s = 0; s < steps; s++) {
        size_t page = (size_t)rand() % pages;
        size_t many = 1 + (size_t)rand() % (rand() % 8 == 0 ? 300 : 3);
        bool give = rand() % 100 < (s < steps / 2 ? 65 : 35);

        for (i = page; i < page + many && i < pages; i++) {
            if (is_free[i] != give) {
                is_free[i] = give;

                if (give) {
                    freemap_set_free(&m, i);
                } else {
                    freemap_set_used(&m, i);
                }
            }
        }

        i = (size_t)rand() % pages;
        same = same && freemap_is_free(&m, i) == (is_free[i] != 0)
               && freemap_next(&m, i) == plain_run(is_free, pages, i, 1)
               && freemap_next(&m, 0) == plain_run(is_free, pages, 0, 1);
        many = 1 + (size_t)rand() % 40;
        runs = runs && freemap_run(&m, many) == plain_run(is_free, pages, 0, many);
    }

    check(same, "a free page was not the one a plain search finds", pages);
    check(runs, "a run was not the one a plain search finds", pages);
    check(index_true(&m), "the index does not say what the pages do", pages);
    check(freemap_run(&m, pages + 1) == FREEMAP_NONE, "a run longer than the map", pages);
    check(memory[words] == 0xa5a5a5a5a5a5a5a5ULL, "it wrote past its memory", pages);
    free(memory);
    free(is_free);
}

static double seconds(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

/* Eight gigabytes with the lower six in use. */
static void full_memory(void)
{
    size_t pages = 2u * 1024 * 1024, used = pages / 4 * 3, i, sum = 0;
    unsigned rounds = 20000, r;
    struct freemap m;
    double began, indexed, plain;

    freemap_init(&m, malloc(freemap_words(pages) * 8), pages);

    for (i = used; i < pages; i++) {
        freemap_set_free(&m, i);
    }

    began = seconds();

    for (r = 0; r < rounds; r++) {
        freemap_set_free(&m, 5);
        freemap_set_used(&m, freemap_next(&m, 0));
        i = freemap_next(&m, 0);
        freemap_set_used(&m, i);
        sum += i;
        sum += freemap_run(&m, 4);
    }

    indexed = seconds() - began;
    began = seconds();

    for (r = 0; r < rounds; r++) {
        for (i = 0; m.level[0][i] == 0; i++) {
            __asm__ volatile("" ::: "memory");
        }

        sum += i;
    }

    plain = seconds() - began;
    check(indexed * 20 < plain, "a page took as long as a plain search", pages);
    printf("  a page with six gigabytes of eight in use: %.0f ns, and %.0f by a plain search (%zu)\n",
           indexed / rounds / 3 * 1e9, plain / rounds * 1e9, sum % 10);
}

int main(void)
{
    static const size_t sizes[] = { 1, 2, 63, 64, 65, 127, 4095, 4096, 4097,
                                    64 * 64 * 64 - 1, 64 * 64 * 64 + 1 };
    size_t i;

    srand(505);

    for (i = 0; i < sizeof sizes / sizeof sizes[0]; i++) {
        compare(sizes[i], sizes[i] > 100000 ? 300 : 4000);
    }

    full_memory();

    if (failures) {
        printf("FAIL: %d of %d checks on the map of free pages\n", failures, checks);
        return 1;
    }

    printf("PASS: %d checks on the map of free pages\n", checks);
    return 0;
}

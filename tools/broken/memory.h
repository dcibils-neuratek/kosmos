/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Forced in front of every reader's source: its memory comes from
 * `tools/test_broken.c`, which ends each piece at an unreadable page, refuses
 * what Kosmos would refuse and counts what is never given back.
 */
#ifndef KOSMOS_BROKEN_MEMORY_H
#define KOSMOS_BROKEN_MEMORY_H

#include <stdlib.h>
#include <string.h>

void *broken_malloc(size_t bytes);
void *broken_calloc(size_t count, size_t bytes);
void *broken_realloc(void *p, size_t bytes);
void  broken_free(void *p);

#define malloc  broken_malloc
#define calloc  broken_calloc
#define realloc broken_realloc
#define free    broken_free

#endif

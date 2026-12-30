/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The system calls the readers under test make: memory that ends at a page
 * nobody may read, and a clock and random numbers that are the same each time.
 */
#ifndef BROKEN_KOSMOS_H
#define BROKEN_KOSMOS_H

#include <string.h>

#include "../broken.h"

struct sysinfo {
    uint64_t epoch;
};

/* What `kosmos_entropy` fills with, one value a side of a conversation. */
extern uint8_t broken_entropy;

static inline long kosmos_sysinfo(struct sysinfo *info)
{
    info->epoch = 1798675200u;
    return 0;
}

static inline long kosmos_entropy(void *buf, size_t n)
{
    memset(buf, broken_entropy, n);
    return (long)n;
}

static inline void *kosmos_map_bytes(size_t bytes, size_t *pages)
{
    *pages = 1;
    return broken_malloc(bytes);
}

static inline void kosmos_unmap(uintptr_t at, size_t pages)
{
    (void)pages;
    broken_free((void *)at);
}

#endif

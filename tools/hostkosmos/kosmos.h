/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* The two system calls the TLS core makes, for a test on the Mac. */
#ifndef HOST_KOSMOS_H
#define HOST_KOSMOS_H

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>

struct sysinfo {
    uint64_t epoch;
};

static inline long kosmos_sysinfo(struct sysinfo *info)
{
    info->epoch = (uint64_t)time(NULL);
    return 0;
}

static inline long kosmos_entropy(void *buf, size_t n)
{
    arc4random_buf(buf, n);
    return (long)n;
}

#endif

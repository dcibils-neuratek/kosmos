/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_WATCHERS_H
#define KOSMOS_WATCHERS_H

/*
 * The kernel's half of `folderwatch.h`, for every server that keeps
 * watchers: `diskfs` and `ramfs` for their folders, and the sound server
 * for its speakers.
 */

#include <stdlib.h>

#include "ended.h"
#include "folderwatch.h"
#include "kosmos.h"

static inline long watchers_pulse(long cap, uint32_t code, uint64_t value)
{
    return kosmos_pulse(cap, code, value);
}

static inline void watchers_drop(long cap)
{
    (void)kosmos_cap_drop(cap);
}

/* A watch is dead once its endpoint or the program that asked has gone. */
static inline bool watchers_gone(long cap, uint32_t owner)
{
    return kosmos_cap_check(cap) != 0 || kosmos_process_ended(owner);
}

#define WATCHERS { .pulse = watchers_pulse, .drop = watchers_drop, \
                   .gone = watchers_gone, .grow = realloc }

/*
 * Adds a watch, and lets the dead ones go, a second apart at most. Returns
 * false for a capability that is not an endpoint, or with no memory; the
 * capability is then still the caller's to drop.
 */
static inline bool watchers_add(struct folderwatch *fw, const char *dir, long cap,
                                uint32_t code, uint32_t owner)
{
    static uint64_t looked, second;
    uint64_t now = kosmos_ticks();

    if (cap < 0 || kosmos_cap_check(cap) != 0 || kosmos_mem_size(cap) > 0) {
        return false;
    }

    if (second == 0) {
        struct sysinfo info;

        memset(&info, 0, sizeof(info));
        second = kosmos_sysinfo(&info) == 0 && info.counter_hz ? info.counter_hz : 1u;
    }

    if (now - looked >= second) {
        looked = now;
        folderwatch_tidy(fw);
    }

    return folderwatch_add(fw, dir, cap, code, owner);
}

#endif

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The wall clock: a moment since 1970 and the counter's value at it. It is
 * seeded from the RTC once a boot and moved by `SYS_CLOCK_SET`, and every
 * read works the time out from the counter, so every process sees the time
 * `timed` set (`docs/timesync.md`, decision 1).
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "cpu.h"
#include "hal.h"
#include "spinlock.h"
#include "thread.h"
#include "wallclock.h"

#define NS_PER_SECOND 1000000000ull

static struct spinlock wallclock_lock = SPINLOCK("wallclock");
static uint64_t base_seconds;
static uint32_t base_ns;
static uint64_t base_counter;

void wallclock_seed(void)
{
    wallclock_set((uint64_t)hal_rtc_seconds(), 0);
}

void wallclock_set(uint64_t seconds, uint32_t ns)
{
    unsigned long flags = spin_lock(&wallclock_lock);

    base_seconds = seconds;
    base_ns = ns;
    base_counter = cpu_cycles();
    spin_unlock(&wallclock_lock, flags);
}

void wallclock_now(uint64_t *seconds, uint32_t *ns)
{
    uint64_t hz = thread_counter_hz();
    unsigned long flags = spin_lock(&wallclock_lock);
    uint64_t elapsed = cpu_cycles() - base_counter;
    uint64_t s = base_seconds, n = base_ns;

    spin_unlock(&wallclock_lock, flags);

    /* Whole seconds first, so the product below stays inside 64 bits for
     * any counter under 18 GHz. */
    if (hz != 0) {
        s += elapsed / hz;
        n += (elapsed % hz) * NS_PER_SECOND / hz;
    }

    *seconds = s + n / NS_PER_SECOND;
    if (ns != NULL) {
        *ns = (uint32_t)(n % NS_PER_SECOND);
    }
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KERNEL_WALLCLOCK_H
#define KERNEL_WALLCLOCK_H

#include <stdint.h>

/* Seeds the wall clock from the RTC. Called once at boot, after the timer. */
void wallclock_seed(void);

/* The time now, in seconds since 1970 and the nanoseconds past them. */
void wallclock_now(uint64_t *seconds, uint32_t *ns);

/* Sets the time now to `seconds` and `ns` (`SYS_CLOCK_SET`). */
void wallclock_set(uint64_t seconds, uint32_t ns);

#endif

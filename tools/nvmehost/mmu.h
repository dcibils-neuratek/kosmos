/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/* Addresses as `tools/test_nvme.c` has them: the simulated controller reads
 * this process's own memory. */
#ifndef NVMEHOST_MMU_H
#define NVMEHOST_MMU_H

#include <stdint.h>

static inline uintptr_t mmu_map_device(uintptr_t at, uintptr_t bytes)
{
    (void)bytes;
    return at;
}

static inline uintptr_t virt_to_phys(const void *at)
{
    return (uintptr_t)at;
}

#endif

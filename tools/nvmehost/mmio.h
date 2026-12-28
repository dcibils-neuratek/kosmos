/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/* The registers `hal/pc/nvme.c` reaches in `tools/test_nvme.c`: a simulated
 * controller's. */
#ifndef NVMEHOST_MMIO_H
#define NVMEHOST_MMIO_H

#include <stdint.h>

uint32_t mmio_read32(uintptr_t at);
void     mmio_write32(uintptr_t at, uint32_t value);

#endif

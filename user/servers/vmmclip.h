/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef USER_SERVERS_VMMCLIP_H
#define USER_SERVERS_VMMCLIP_H

/*
 * A sandbox's clipboard line (`docs/clipboard.md` C10): a virtio-console
 * with one port, `/dev/hvc0` in the guest. Its bytes go to and from the
 * two rings in the screen region (`vmmscreen.h`), which the window that
 * shows the guest writes and reads. The monitor does not look at them.
 */

#include <stdbool.h>
#include <stdint.h>

/* Starts the device on the screen region of `bytes` bytes at `page`.
 * Returns false if its header names no room for the rings. */
bool vmmclip_start(void *page, uint64_t bytes);

/* Gives the guest what the window wrote, as far as it has buffers. */
void vmmclip_pump(void);

bool vmmclip_on(void);
bool vmmclip_mmio(uint64_t off, unsigned size, bool write, uint64_t *value);
bool vmmclip_raised(void);

#endif /* USER_SERVERS_VMMCLIP_H */

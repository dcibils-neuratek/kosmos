/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_FIRMWARE_H
#define KOSMOS_DRIVERS_FIRMWARE_H

/*
 * **A chip's firmware, for its driver** (`docs/wifi.md` W1): the file by
 * linux-firmware's own path - "rtlwifi/rtl8192fufw.bin" - out of the
 * image, where the build put it from `assets/firmware/`.
 *
 * In the image rather than on the disk because the first chip that needs
 * it is a Wi-Fi dongle, and a machine whose only network is that dongle has
 * nothing to fetch firmware with until the firmware is sent. A driver is a
 * role of the image, so the file is read-only data already mapped into its
 * process: no server to ask, no namespace to be handed, nothing to wait on.
 *
 * NULL, with `*length` 0, for a file the image does not carry - which the
 * driver says in a line naming the file, so a person knows what is missing.
 */

#include <stddef.h>
#include <stdint.h>

#include "assets.h"

const uint8_t *firmware_find(const char *path, size_t *length);

/* The same in a table of the caller's: what `firmware_find` does with the
 * image's, and what the host test does with one of its own. */
const uint8_t *firmware_find_in(const struct kosmos_asset *table,
                                const char *path, size_t *length);

#endif /* KOSMOS_DRIVERS_FIRMWARE_H */

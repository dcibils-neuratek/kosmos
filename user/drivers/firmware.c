/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A chip's firmware out of the image's assets (`firmware.h`). The table is
 * `tools/assets2c.py`'s, where every firmware file is named
 * `firmware/<linux-firmware's path>`; a look is a walk down a few hundred
 * names, once, as a driver starts its chip.
 */

#include <stddef.h>
#include <stdint.h>

#include "assets.h"
#include "firmware.h"

#define PREFIX "firmware/"

/* `firmware/` + `path`, compared without building the joined name. */
static int named(const char *name, const char *path)
{
    const char *p = PREFIX;

    while (*p != '\0') {
        if (*name++ != *p++) {
            return 0;
        }
    }

    while (*path != '\0') {
        if (*name++ != *path++) {
            return 0;
        }
    }

    return *name == '\0';
}

const uint8_t *firmware_find(const char *path, size_t *length)
{
    return firmware_find_in(assets_table, path, length);
}

const uint8_t *firmware_find_in(const struct kosmos_asset *table,
                                const char *path, size_t *length)
{
    size_t i;

    if (length != NULL) {
        *length = 0;
    }

    if (path == NULL || path[0] == '\0') {
        return NULL;
    }

    for (i = 0; table[i].name != NULL; i++) {
        if (named(table[i].name, path)) {
            if (length != NULL) {
                *length = table[i].length;
            }

            return (const uint8_t *)table[i].bytes;
        }
    }

    return NULL;
}

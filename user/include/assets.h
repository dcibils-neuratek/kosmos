/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_ASSETS_H
#define KOSMOS_ASSETS_H

/*
 * **A file carried inside the image**, as `tools/assets2c.py` writes its
 * tables: a name, its bytes and their length, and a row with no name to
 * end the table. Read-only data, mapped into every process from one copy,
 * so a reader costs nothing but the look.
 *
 * One shape for every reader: `sys.asset` (`user/init/sys_user.c`), the
 * image's files in `/Kosmos` (`user/servers/binfs.c`) and a driver's
 * firmware (`user/drivers/firmware.c`). It was written out in the first two
 * separately until the third arrived.
 */

#include <stddef.h>

struct kosmos_asset {
    const char          *name;
    const unsigned char *bytes;
    size_t               length;
};

extern const struct kosmos_asset assets_table[];

#endif /* KOSMOS_ASSETS_H */

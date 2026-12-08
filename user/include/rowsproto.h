/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A folder's rows in a region (`docs/openpanel.md` 2.5). DISK_OP_ROWS and
 * the namespace write them; the Folder Kit reads them.
 *
 * The region starts with a `rows_head`, then `count` rows. Names and types
 * are stored elsewhere in the region, at the offsets each row gives.
 */
#ifndef KOSMOS_ROWSPROTO_H
#define KOSMOS_ROWSPROTO_H

#include <stdint.h>

#define ROWS_MAGIC     0x53574F52u      /* "ROWS" */

#define ROWS_FILE      1u               /* kinds, as DISK_KIND_* */
#define ROWS_FOLDER    2u

#define ROWS_DATED     1u               /* `modified` is known */

struct rows_head {
    uint32_t magic;
    uint32_t count;
    uint32_t more;                      /* the folder has more rows, from `next` */
    uint32_t reserved;
    uint64_t next;
};

struct rows_row {
    uint64_t inode;
    uint64_t size;
    uint64_t modified;                  /* seconds since 1970 */
    uint64_t created;                   /* seconds since 1970, or 0 */
    uint32_t kind;                      /* ROWS_FILE or ROWS_FOLDER */
    uint32_t flags;                     /* ROWS_* */
    uint32_t name_at, type_at;          /* offsets from the region's start */
    uint16_t name_len, type_len;
    uint32_t reserved[3];
};

_Static_assert(sizeof(struct rows_head) == 24, "rows_head has no padding");
_Static_assert(sizeof(struct rows_row) == 64, "rows_row is 64 bytes");

#endif

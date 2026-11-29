/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_NTFS_GRP_H
#define KOSMOS_NTFS_GRP_H

/* **No groups**, for `pwd.h`'s reason beside it. */

#include <sys/types.h>

struct group {
    char   *gr_name;
    char   *gr_passwd;
    gid_t   gr_gid;
    char  **gr_mem;
};

static inline struct group *getgrgid(gid_t gid) { (void)gid; return 0; }
static inline struct group *getgrnam(const char *name) { (void)name; return 0; }

#endif

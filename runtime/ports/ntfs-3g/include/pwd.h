/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_NTFS_PWD_H
#define KOSMOS_NTFS_PWD_H

/*
 * **No users** - on `libntfs-3g`'s include path alone, not the POSIX
 * layer's. The library maps a Windows owner to a Unix one only when a volume
 * carries a user mapping file and the mount asks for it, and Kosmos's
 * read-only mount never does (`user/servers/ntfs.c`). Kosmos has no user
 * database, so the honest answer to every lookup is "no such user", which is
 * what the library already handles.
 */

#include <sys/types.h>

struct passwd {
    char  *pw_name;
    char  *pw_passwd;
    uid_t  pw_uid;
    gid_t  pw_gid;
    char  *pw_gecos;
    char  *pw_dir;
    char  *pw_shell;
};

static inline struct passwd *getpwuid(uid_t uid) { (void)uid; return 0; }
static inline struct passwd *getpwnam(const char *name) { (void)name; return 0; }

#endif

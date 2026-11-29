/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Forced in front of every `libntfs-3g` file (`-include`), as
 * `lua/kosmos/kosmos_lua.h` is in front of Lua's: what the library expects a
 * Unix to have and the POSIX layer does not, answered here so the vendored
 * code stays exactly as Tuxera released it (`runtime/upstream/ntfs-3g/`).
 *
 * - **A device number** (`major`, `minor`, `makedev`): NTFS keeps one for a
 *   file Interix made a device node, and the library reports it. Kosmos has
 *   no device nodes, so the number is only carried, as Linux's macros do.
 * - **`ffs`**, which `compat.c` supplies (no `HAVE_FFS`) and `logfile.c`
 *   uses without including `compat.h`.
 * - **Multibyte conversion in a locale** (`wctomb`, `mbtowc`, `mbstowcs`):
 *   the library uses them only when told a locale other than UTF-8
 *   (`ntfs_set_char_encoding`), and Kosmos never tells it one - names are
 *   UTF-16 on the disk and UTF-8 everywhere above it, converted by the
 *   library's own code. They refuse, so a path that did reach them would
 *   fail to convert a name rather than convert it wrongly.
 * - **The set-id and sticky mode bits, and the old names of the owner's**, which the library translates to
 *   and from a Windows security descriptor, and the POSIX layer's
 *   `sys/stat.h` has no use for: Kosmos runs nothing as another user.
 * - **`random`**, which seeds the GUIDs of security descriptors the library
 *   would write - never, on a read-only mount - and is `rand` here.
 */
#ifndef KOSMOS_NTFS_H
#define KOSMOS_NTFS_H

#include <stddef.h>
#include <errno.h>

#define major(dev)       ((unsigned int)(((dev) >> 8) & 0xfffu))
#define minor(dev)       ((unsigned int)(((dev) & 0xffu) | (((dev) >> 12) & 0xfff00u)))
#define makedev(ma, mi)  ((((ma) & 0xfffu) << 8) | ((mi) & 0xffu) | (((mi) & 0xfff00u) << 12))

int ffs(int i);

#ifndef S_ISUID
#define S_ISUID  0004000
#endif
#ifndef S_ISGID
#define S_ISGID  0002000
#endif
#ifndef S_ISVTX
#define S_ISVTX  0001000
#endif
#ifndef S_IEXEC
#define S_IEXEC  0000100
#endif
#ifndef S_IWRITE
#define S_IWRITE 0000200
#endif
#ifndef S_IREAD
#define S_IREAD  0000400
#endif

#include <stdlib.h>

static inline long random(void) { return (long)rand(); }
static inline void srandom(unsigned int seed) { srand(seed); }

#ifndef __cplusplus
typedef int kosmos_ntfs_wchar;

static inline int wctomb(char *s, kosmos_ntfs_wchar wc)
{
    (void)s; (void)wc;
    errno = EILSEQ;
    return -1;
}

static inline int mbtowc(kosmos_ntfs_wchar *pwc, const char *s, size_t n)
{
    (void)pwc; (void)n;
    if (s == NULL) return 0;
    errno = EILSEQ;
    return -1;
}

static inline size_t mbstowcs(kosmos_ntfs_wchar *dest, const char *src, size_t n)
{
    (void)dest; (void)src; (void)n;
    errno = EILSEQ;
    return (size_t)-1;
}
#endif

#endif /* KOSMOS_NTFS_H */

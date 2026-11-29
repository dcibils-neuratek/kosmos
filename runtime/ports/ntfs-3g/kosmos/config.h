/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * ntfs-3g's configuration for Kosmos, written by hand: the release tag
 * carries no configure script, and what the POSIX layer (`runtime/posix/`)
 * offers is short and known. `libntfs-3g` reads through a table of device
 * operations, and Kosmos's is `kosmos_io.c` over `blockproto.h` - so none of
 * the device headers a configure script would look for is here, and nor is
 * `unix_io.c`, which is not built (`docs/drives.md`, *NTFS*).
 */
#define PACKAGE_NAME "ntfs-3g"
#define PACKAGE_VERSION "2022.10.3"
#define VERSION "2022.10.3"
#define PACKAGE_STRING "ntfs-3g 2022.10.3"
#define STDC_HEADERS 1
#define HAVE_CTYPE_H 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIMITS_H 1
#define HAVE_STDARG_H 1
#define HAVE_STDDEF_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDIO_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
#define HAVE_STRINGS_H 1
#define HAVE_SYS_PARAM_H 1
#define HAVE_SYS_STAT_H 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_TIME_H 1
#define HAVE_UNISTD_H 1
#define HAVE_ENDIAN_H 1
#define HAVE_GETTIMEOFDAY 1
#define HAVE_STRUCT_STAT_ST_BLOCKS 1
#define HAVE_LOCALE_H 1
#define HAVE_DAEMON 1

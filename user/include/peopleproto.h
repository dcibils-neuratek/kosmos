/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_PEOPLEPROTO_H
#define KOSMOS_PEOPLEPROTO_H

#include <stdint.h>

/*
 * The people of this machine, `/Keyring/people` (`docs/multiuser.md`, *The
 * people*; `docs/login.md` D16). Written whole by the keyring alone, under
 * the disk's journal as the keyring's own file is, so a power cut leaves
 * the old list or the new one.
 *
 * **One person today**, given on the first-password sheet: a full name, what
 * the lock shows, and a user name, the folder their home will live in -
 * `/Users/<user>` once `multiuser.md` U2 has moved `/Home` there. U3 adds
 * the others, their pictures, and a keyring each.
 *
 * Nothing here is secret: anybody with the disk can read the names, as they
 * can read the hint. The kind is authority, and that is why the file is in
 * `/Keyring`, where only the keyring writes.
 */

#define PEOPLE_MAGIC        "KOSPEOP1"
#define PEOPLE_VERSION      1u
#define PEOPLE_MOST         64u     /* people a file may list */

#define PEOPLE_SHORT_MAX    32u     /* lower-case a-z, 0-9 and '-', not first */
#define PEOPLE_FULL_MAX     64u     /* UTF-8, no control characters */
#define PEOPLE_PICTURE_MAX  32u

#define PEOPLE_ADMIN        1u
#define PEOPLE_STANDARD     2u

#define PEOPLE_NO_PASSWORD  0x1u    /* flags */
#define PEOPLE_AT_BOOT      0x2u    /* signed in at boot (multiuser.md D10) */

struct people_head {
    char     magic[8];
    uint32_t version;
    uint32_t count;
};

struct person {
    char     short_name[PEOPLE_SHORT_MAX];   /* NUL-padded */
    char     full_name[PEOPLE_FULL_MAX];     /* NUL-padded */
    char     picture[PEOPLE_PICTURE_MAX];    /* NUL-padded; "" none yet */
    uint32_t kind;
    uint32_t flags;
    uint64_t made_at;                        /* seconds, the epoch clock */
};

_Static_assert(sizeof(struct people_head) == 16, "people_head has no padding");
_Static_assert(sizeof(struct person) == 144, "person has no padding");

#endif /* KOSMOS_PEOPLEPROTO_H */

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * What a new Kosmos says of itself, and whether to believe it
 * (`docs/selfupdate.md`). It comes with a statement of a few lines, signed
 * with the packages' key:
 *
 *     kosmos-system 1
 *     arch x86_64
 *     version 0.12.527
 *     bytes 51758392
 *     sha256 <64 hexadecimal digits>
 *
 * The lines are in this order, each ended by a newline, with nothing after.
 */
#ifndef KOSMOS_SERVERS_UPDATESIGN_H
#define KOSMOS_SERVERS_UPDATESIGN_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define UPDATE_STATEMENT_MOST 512u

enum update_verdict {
    UPDATE_GOOD,
    UPDATE_UNSIGNED,        /* the signature is not the key's */
    UPDATE_MALFORMED,       /* signed, and not a statement this reads */
    UPDATE_OTHER_ARCH,      /* for another kind of processor */
    UPDATE_OLDER,           /* older than the one running */
    UPDATE_WRONG_BYTES,     /* the bytes are not the ones it names */
};

struct update_version {
    uint32_t part[3];
};

/* "0.12.527", and nothing before or after it. */
bool update_version_from(const char *text, size_t length, struct update_version *out);

/* Below, at or above zero as `a` is older than, the same as or newer than `b`. */
int update_version_order(const struct update_version *a, const struct update_version *b);

/*
 * Holds a statement to its signature, and `kernel` to the statement. Nothing
 * is read from a statement whose signature does not hold. The same version
 * as the one running is taken, since a build may be made again.
 */
enum update_verdict update_check(const char *statement, size_t length,
                                 const uint8_t signature[64], const uint8_t key[32],
                                 const char *arch, const struct update_version *running,
                                 const uint8_t *kernel, uint64_t bytes,
                                 struct update_version *offered);

#endif

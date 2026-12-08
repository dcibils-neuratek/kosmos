/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Folds names for comparison: case, and accents on Latin, Greek and
 * Cyrillic letters, so "cancion" matches "Canción". Invalid UTF-8 bytes
 * compare as themselves.
 */
#ifndef KOSMOS_FOLD_H
#define KOSMOS_FOLD_H

#include <stddef.h>
#include <stdint.h>

/* Steps through a string's folded code points. */
struct fold_walk {
    const unsigned char *p, *end;
    uint32_t next;              /* second letter of a pair, as in ß -> ss */
};

void    fold_start(struct fold_walk *w, const char *s, size_t n);
int32_t fold_step(struct fold_walk *w);     /* -1 at the end */

/* Writes the folded string to `out`, at most `room` bytes. Returns its length. */
size_t fold(const char *s, size_t n, char *out, size_t room);

/* Compares two names folded. Returns <0, 0 or >0, like strcmp. */
int fold_compare(const char *a, size_t an, const char *b, size_t bn);

/* Returns 1 if `a` and `b` are the same, folded. */
int fold_equal(const char *a, size_t an, const char *b, size_t bn);

/* Returns 1 if `s` starts with `prefix`, or contains `word`, folded. */
int fold_prefix(const char *s, size_t n, const char *prefix, size_t pn);
int fold_contains(const char *s, size_t n, const char *word, size_t wn);

#endif

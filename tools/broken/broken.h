/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * What a reader under test is given (`docs/security.md` X3): its input ending
 * at a page nobody may read, and memory of its own that ends the same way.
 */
#ifndef KOSMOS_BROKEN_H
#define KOSMOS_BROKEN_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct broken_reader {
    const char *name;                               /* the function, and its folder of inputs */
    void      (*read)(const uint8_t *in, size_t n);
};

extern const struct broken_reader broken_readers[];
extern const unsigned broken_reader_count;

/* `bytes` bytes that end at an unreadable page, the same ones again next round. */
void *broken_room(size_t bytes);

/* Looks at every byte of `p`, so a length a reader gave out is really there. */
void broken_look(const void *p, size_t bytes);

/*
 * Streams a reader takes in pieces are kept as one input: each piece after its
 * length in two bytes. Returns the next piece, or NULL at the end.
 */
const uint8_t *broken_piece(const uint8_t *in, size_t n, size_t *at, size_t *length);


/* Writes the good inputs `worlds.c` makes, one folder a reader. */
void broken_make(const char *folder);

void *broken_malloc(size_t bytes);
void  broken_free(void *p);

#endif

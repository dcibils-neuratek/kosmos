/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The arithmetic of a password while it is typed (`secret.h`): appended,
 * taken back a character at a time, counted, and zeroed. Small on purpose -
 * the point of it is where the bytes are, not what is done to them.
 */

#include <string.h>

#include "secret.h"

/* A byte that continues a UTF-8 sequence: 10xxxxxx. */
static int continues(uint8_t c)
{
    return (c & 0xc0u) == 0x80u;
}

int crypto_secret_add(struct crypto_secret *s, const void *text, size_t bytes)
{
    if (bytes > sizeof s->b - s->bytes) {
        return -1;
    }

    memcpy(s->b + s->bytes, text, bytes);
    s->bytes += (uint32_t)bytes;
    return 0;
}

void crypto_secret_back(struct crypto_secret *s)
{
    while (s->bytes > 0) {
        uint8_t c = s->b[--s->bytes];

        s->b[s->bytes] = 0;
        if (!continues(c)) {
            break;
        }
    }
}

void crypto_secret_clear(struct crypto_secret *s)
{
    /* Through a volatile pointer, so that a clear just before the buffer
     * goes is not a store the compiler may decide nobody reads. */
    volatile uint8_t *p = s->b;
    size_t i;

    for (i = 0; i < sizeof s->b; i++) {
        p[i] = 0;
    }
    s->bytes = 0;
}

size_t crypto_secret_length(const struct crypto_secret *s)
{
    size_t n = 0, i;

    for (i = 0; i < s->bytes; i++) {
        if (!continues(s->b[i])) {
            n++;
        }
    }

    return n;
}

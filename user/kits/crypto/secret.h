/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_CRYPTO_SECRET_H
#define KOSMOS_CRYPTO_SECRET_H

#include <stddef.h>
#include <stdint.h>

#include "lockproto.h"

/*
 * **A password while it is typed** (`docs/login.md`, *The mode*): fixed
 * bytes that are zeroed, never a Lua string - which cannot be zeroed, and
 * which every string made from it would copy. `crypto.secret()` is a Lua
 * userdata over one of these (`crypto_kosmos.c`); this is its arithmetic,
 * apart from Lua and the kernel so that `tools/test_crypto.c` holds it on
 * the Mac.
 *
 * The bytes are UTF-8 as the keys gave them. A character is added whole or
 * not at all, taken back whole, and counted as one: the field draws one dot
 * for each.
 */
struct crypto_secret {
    uint32_t bytes;
    uint8_t  b[LOCK_SECRET_MAX];
};

/* `text`, `bytes` long, appended; 0, or -1 with nothing added when it would
 * not fit. */
int    crypto_secret_add(struct crypto_secret *s, const void *text, size_t bytes);

/* The last character taken back, its bytes zeroed. */
void   crypto_secret_back(struct crypto_secret *s);

/* Every byte zeroed. */
void   crypto_secret_clear(struct crypto_secret *s);

/* How many characters: the bytes that do not continue a UTF-8 sequence. */
size_t crypto_secret_length(const struct crypto_secret *s);

#endif /* KOSMOS_CRYPTO_SECRET_H */

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_CRYPTO_ARGON2_H
#define KOSMOS_CRYPTO_ARGON2_H

#include <stddef.h>
#include <stdint.h>

/*
 * The Crypto Kit's slow hash (`docs/login.md`, L1): BLAKE2b (RFC 7693) and
 * Argon2 (RFC 9106) on it, which make the login password the key that
 * seals the keyring's. Held to both RFCs' vectors, and each vector loop to
 * its scalar reference, by `tools/test_crypto.c`.
 *
 * A header of its own beside the kit's files rather than in `crypto.h`,
 * for now: written by a lane that was not to touch `user/include/`, and
 * `docs/login.md`'s *For the main session* asks for it to be folded in.
 */

/* BLAKE2b, keyed or not, 1 to 64 bytes out. `init` and `blake2b` answer
 * -1, and make nothing, for an output outside 1 to 64 or a key over 64. */
struct blake2b {
    uint64_t h[8];
    uint64_t t[2];                  /* bytes hashed, 128 bits */
    uint8_t  buffer[128];
    size_t   held;
    size_t   out_bytes;
};

int  blake2b_init(struct blake2b *s, size_t out_bytes,
                  const void *key, size_t key_bytes);
void blake2b_update(struct blake2b *s, const void *data, size_t bytes);
void blake2b_final(struct blake2b *s, uint8_t *out);
int  blake2b(uint8_t *out, size_t out_bytes, const void *key, size_t key_bytes,
             const void *data, size_t bytes);

/* RFC 7693 3.2's F, both ways: the lanes `blake2b_update` runs, and the
 * word-at-a-time reference the test holds them to. */
void blake2b_compress(uint64_t h[8], const uint8_t block[128],
                      uint64_t t0, uint64_t t1, int last);
void blake2b_compress_scalar(uint64_t h[8], const uint8_t block[128],
                             uint64_t t0, uint64_t t1, int last);

/* H', Argon2's hash of any length (RFC 9106 3.3), over `a` then `b`. */
void blake2b_long(uint8_t *out, size_t out_bytes,
                  const void *a, size_t a_bytes, const void *b, size_t b_bytes);

/* Argon2. A string with no bytes may be NULL. */
#define ARGON2_D   0u
#define ARGON2_I   1u
#define ARGON2_ID  2u               /* the login's */

struct argon2 {
    uint32_t    type;               /* ARGON2_* */
    uint32_t    passes;             /* t, from 1 */
    uint32_t    memory_kib;         /* m, at least 8 a lane */
    uint32_t    lanes;              /* p, 1 to 2^24 - 1 */
    const void *password; size_t password_bytes;
    const void *salt;     size_t salt_bytes;
    const void *secret;   size_t secret_bytes;    /* K, optional */
    const void *ad;       size_t ad_bytes;        /* X, optional */
};

/* The bytes of memory a run of `memory_kib` and `lanes` fills: m' blocks of
 * 1024, m rounded down to a multiple of 4p. 0 for a shape RFC 9106 3.1
 * does not allow. */
size_t argon2_memory(uint32_t memory_kib, uint32_t lanes);

/* The tag, `out_bytes` of it (4 or more), into `out`; `memory` is the
 * caller's, at least `argon2_memory` bytes and 8-aligned, and is zeroed
 * before this returns. 0, or -1 for a shape it does not take. `_scalar` is
 * the same on the reference G, for the test. */
int argon2_hash(const struct argon2 *a, uint8_t *out, size_t out_bytes,
                void *memory, size_t memory_bytes);
int argon2_hash_scalar(const struct argon2 *a, uint8_t *out, size_t out_bytes,
                       void *memory, size_t memory_bytes);

/* G (RFC 9106 3.5) over two blocks of 128 words, both ways; `out` may be `x`
 * or `y`, and with `xor_into` its old words are XORed into the result. */
void argon2_g(const uint64_t x[128], const uint64_t y[128], uint64_t out[128], int xor_into);
void argon2_g_scalar(const uint64_t x[128], const uint64_t y[128], uint64_t out[128],
                     int xor_into);

#endif /* KOSMOS_CRYPTO_ARGON2_H */

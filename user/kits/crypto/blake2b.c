/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * BLAKE2b (RFC 7693): the hash under Argon2 (`argon2.c`, RFC 9106), which
 * seals the keyring under the login password (`docs/login.md`, L1).
 *
 * **What it is**: BLAKE2s's shape (`blake2s.c`) on 64-bit words - the same
 * quarter-round G, a message permuted by the same schedule, a counter of
 * bytes hashed and a flag on the last block - with 128-byte blocks, twelve
 * rounds rather than ten, and the rotations 32, 24, 16 and 63. SHA-512's
 * initial values are its own, as SHA-256's are BLAKE2s's. A key is hashed
 * as a first block of its own, which is BLAKE2's MAC.
 *
 * **The compression function is written twice** (`CLAUDE.md`, the SIMD
 * rule). `compress_scalar` is RFC 7693 3.2 word for word, kept as the
 * reference. `compress_lanes` is the same arithmetic two words at a time,
 * in GCC's vector types, which the compiler turns into NEON and SSE2 from
 * this one source: the sixteen words of the state are four rows of four,
 * each row two vectors of two lanes, so the four column G's of a round are
 * two G's two wide, and the diagonal G's the same after each row is turned
 * by its own distance - the lanes moved, never the words. `tools/test_crypto.c`
 * holds the two to each other on random blocks, and both to RFC 7693's
 * vectors. Argon2's own permutation, where its time goes, is built the same
 * way in `argon2.c`.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "bytes.h"
#include "crypto.h"
#include "argon2.h"

/* SHA-512's initial values, which BLAKE2b takes as its own (RFC 7693 2.6). */
static const uint64_t IV[8] = {
    0x6a09e667f3bcc908ull, 0xbb67ae8584caa73bull,
    0x3c6ef372fe94f82bull, 0xa54ff53a5f1d36f1ull,
    0x510e527fade682d1ull, 0x9b05688c2b3e6c1full,
    0x1f83d9abfb41bd6bull, 0x5be0cd19137e2179ull,
};

/* The message schedule (RFC 7693 2.7): rounds 10 and 11 read rows 0 and 1
 * again. */
static const uint8_t SIGMA[12][16] = {
    {  0,  1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14, 15 },
    { 14, 10,  4,  8,  9, 15, 13,  6,  1, 12,  0,  2, 11,  7,  5,  3 },
    { 11,  8, 12,  0,  5,  2, 15, 13, 10, 14,  3,  6,  7,  1,  9,  4 },
    {  7,  9,  3,  1, 13, 12, 11, 14,  2,  6,  5, 10,  4,  0, 15,  8 },
    {  9,  0,  5,  7,  2,  4, 10, 15, 14,  1, 11, 12,  6,  8,  3, 13 },
    {  2, 12,  6, 10,  0, 11,  8,  3,  4, 13,  7,  5, 15, 14,  1,  9 },
    { 12,  5,  1, 15, 14, 13,  4, 10,  0,  7,  6,  3,  9,  2,  8, 11 },
    { 13, 11,  7, 14, 12,  1,  3,  9,  5,  0, 15,  4,  8,  6,  2, 10 },
    {  6, 15, 14,  9, 11,  3,  0,  8, 12,  2, 13,  7,  1,  4, 10,  5 },
    { 10,  2,  8,  4,  7,  6,  1,  5, 15, 11,  9, 14,  3, 12, 13,  0 },
    {  0,  1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14, 15 },
    { 14, 10,  4,  8,  9, 15, 13,  6,  1, 12,  0,  2, 11,  7,  5,  3 },
};

static uint64_t ror64(uint64_t x, unsigned n)
{
    return (x >> n) | (x << (64u - n));
}

/* RFC 7693 3.1, G, with BLAKE2b's rotations: 32, 24, 16, 63. */
#define G(a, b, c, d, x, y)                                      \
    do {                                                         \
        v[a] = v[a] + v[b] + (x); v[d] = ror64(v[d] ^ v[a], 32); \
        v[c] = v[c] + v[d];       v[b] = ror64(v[b] ^ v[c], 24); \
        v[a] = v[a] + v[b] + (y); v[d] = ror64(v[d] ^ v[a], 16); \
        v[c] = v[c] + v[d];       v[b] = ror64(v[b] ^ v[c], 63); \
    } while (0)

/* RFC 7693 3.2, F: one block into the state, a word at a time. */
void blake2b_compress_scalar(uint64_t h[8], const uint8_t block[128],
                             uint64_t t0, uint64_t t1, int last)
{
    uint64_t m[16], v[16];
    unsigned i, r;

    for (i = 0; i < 16; i++) {
        m[i] = get_le64(block + i * 8);
    }

    for (i = 0; i < 8; i++) {
        v[i] = h[i];
        v[8 + i] = IV[i];
    }

    v[12] ^= t0;
    v[13] ^= t1;

    if (last) {
        v[14] = ~v[14];
    }

    for (r = 0; r < 12; r++) {
        const uint8_t *z = SIGMA[r];

        G(0, 4,  8, 12, m[z[0]],  m[z[1]]);
        G(1, 5,  9, 13, m[z[2]],  m[z[3]]);
        G(2, 6, 10, 14, m[z[4]],  m[z[5]]);
        G(3, 7, 11, 15, m[z[6]],  m[z[7]]);
        G(0, 5, 10, 15, m[z[8]],  m[z[9]]);
        G(1, 6, 11, 12, m[z[10]], m[z[11]]);
        G(2, 7,  8, 13, m[z[12]], m[z[13]]);
        G(3, 4,  9, 14, m[z[14]], m[z[15]]);
    }

    for (i = 0; i < 8; i++) {
        h[i] ^= v[i] ^ v[8 + i];
    }

    memset(m, 0, sizeof m);
    memset(v, 0, sizeof v);
}

/*
 * **The same, two lanes wide.** Row a is (v0 v1)(v2 v3), b (v4 v5)(v6 v7),
 * c (v8 v9)(v10 v11), d (v12 v13)(v14 v15): `a0` holds v0 and v1, `a1` v2 and
 * v3, and so on. A column round is then G on (a0 b0 c0 d0) and (a1 b1 c1 d1),
 * each doing two of the RFC's four G's at once. For the diagonal round, row
 * b is turned left by one word, c by two and d by three, which puts
 * (v0 v5 v10 v15) and its three neighbours into columns; the same two G's
 * run, and the rows are turned back.
 */
typedef uint64_t u64x2 __attribute__((vector_size(16)));

#define ROR2(v, n) (((v) >> (n)) | ((v) << (64 - (n))))

#define G2(a, b, c, d, x, y)                                     \
    do {                                                         \
        a = a + b + (x); d = ROR2(d ^ a, 32);                    \
        c = c + d;       b = ROR2(b ^ c, 24);                    \
        a = a + b + (y); d = ROR2(d ^ a, 16);                    \
        c = c + d;       b = ROR2(b ^ c, 63);                    \
    } while (0)

/* Turn rows b, c and d so that the diagonals are columns, and back. */
#define DIAGONALS(b0, b1, c0, c1, d0, d1)                        \
    do {                                                         \
        u64x2 t_;                                                \
        t_ = b0; b0 = (u64x2){b0[1], b1[0]}; b1 = (u64x2){b1[1], t_[0]}; \
        t_ = c0; c0 = c1; c1 = t_;                               \
        t_ = d0; d0 = (u64x2){d1[1], d0[0]}; d1 = (u64x2){t_[1], d1[0]}; \
    } while (0)

#define COLUMNS(b0, b1, c0, c1, d0, d1)                          \
    do {                                                         \
        u64x2 t_;                                                \
        t_ = b0; b0 = (u64x2){b1[1], b0[0]}; b1 = (u64x2){t_[1], b1[0]}; \
        t_ = c0; c0 = c1; c1 = t_;                               \
        t_ = d0; d0 = (u64x2){d0[1], d1[0]}; d1 = (u64x2){d1[1], t_[0]}; \
    } while (0)

void blake2b_compress(uint64_t h[8], const uint8_t block[128],
                      uint64_t t0, uint64_t t1, int last)
{
    uint64_t m[16];
    u64x2 a0, a1, b0, b1, c0, c1, d0, d1;
    unsigned i, r;

    /* Every machine Kosmos runs on is little-endian, so the block's bytes
     * are its words; `__builtin_memcpy`, since a freestanding `memcpy` is
     * a call. */
    __builtin_memcpy(m, block, 128);

    __builtin_memcpy(&a0, h, 16);
    __builtin_memcpy(&a1, h + 2, 16);
    __builtin_memcpy(&b0, h + 4, 16);
    __builtin_memcpy(&b1, h + 6, 16);
    c0 = (u64x2){IV[0], IV[1]};
    c1 = (u64x2){IV[2], IV[3]};
    d0 = (u64x2){IV[4] ^ t0, IV[5] ^ t1};
    d1 = (u64x2){last ? ~IV[6] : IV[6], IV[7]};

    for (r = 0; r < 12; r++) {
        const uint8_t *z = SIGMA[r];

        G2(a0, b0, c0, d0, ((u64x2){m[z[0]], m[z[2]]}), ((u64x2){m[z[1]], m[z[3]]}));
        G2(a1, b1, c1, d1, ((u64x2){m[z[4]], m[z[6]]}), ((u64x2){m[z[5]], m[z[7]]}));

        DIAGONALS(b0, b1, c0, c1, d0, d1);
        G2(a0, b0, c0, d0, ((u64x2){m[z[8]], m[z[10]]}), ((u64x2){m[z[9]], m[z[11]]}));
        G2(a1, b1, c1, d1, ((u64x2){m[z[12]], m[z[14]]}), ((u64x2){m[z[13]], m[z[15]]}));
        COLUMNS(b0, b1, c0, c1, d0, d1);
    }

    a0 ^= c0 ^ (u64x2){h[0], h[1]};
    a1 ^= c1 ^ (u64x2){h[2], h[3]};
    b0 ^= d0 ^ (u64x2){h[4], h[5]};
    b1 ^= d1 ^ (u64x2){h[6], h[7]};

    for (i = 0; i < 2; i++) {
        h[i] = a0[i];
        h[2 + i] = a1[i];
        h[4 + i] = b0[i];
        h[6 + i] = b1[i];
    }

    memset(m, 0, sizeof m);
}

/*
 * The parameter block folded into the first word (RFC 7693 2.5): the
 * output's length, the key's, and a fan-out and depth of one - sequential
 * hashing, which is all Argon2 asks of it. The rest of the block is zero.
 * Answers -1, and makes nothing, for an output outside 1 to 64 bytes or a
 * key over 64.
 */
int blake2b_init(struct blake2b *s, size_t out_bytes,
                 const void *key, size_t key_bytes)
{
    unsigned i;

    if (out_bytes == 0 || out_bytes > 64 || key_bytes > 64) {
        return -1;
    }

    for (i = 0; i < 8; i++) {
        s->h[i] = IV[i];
    }

    s->h[0] ^= 0x01010000u ^ ((uint64_t)key_bytes << 8) ^ (uint64_t)out_bytes;
    s->t[0] = 0;
    s->t[1] = 0;
    s->held = 0;
    s->out_bytes = out_bytes;

    if (key_bytes > 0) {
        memset(s->buffer, 0, sizeof s->buffer);
        memcpy(s->buffer, key, key_bytes);
        s->held = 128;
    }

    return 0;
}

/* The counter is 128 bits; the carry into the high word is the RFC's. */
static void count(struct blake2b *s, size_t bytes)
{
    s->t[0] += bytes;
    if (s->t[0] < bytes) {
        s->t[1]++;
    }
}

/*
 * A full buffer is compressed only when more arrives, because the last
 * block must be compressed with the flag set and it cannot be known to be
 * the last until `final`.
 */
void blake2b_update(struct blake2b *s, const void *data, size_t bytes)
{
    const uint8_t *in = data;

    while (bytes > 0) {
        size_t take;

        if (s->held == 128) {
            count(s, 128);
            blake2b_compress(s->h, s->buffer, s->t[0], s->t[1], 0);
            s->held = 0;
        }

        take = 128 - s->held;

        if (take > bytes) {
            take = bytes;
        }

        memcpy(s->buffer + s->held, in, take);
        s->held += take;
        in += take;
        bytes -= take;
    }
}

void blake2b_final(struct blake2b *s, uint8_t *out)
{
    uint8_t whole[64];
    unsigned i;

    count(s, s->held);
    memset(s->buffer + s->held, 0, 128 - s->held);
    blake2b_compress(s->h, s->buffer, s->t[0], s->t[1], 1);

    for (i = 0; i < 8; i++) {
        put_le64(whole + i * 8, s->h[i]);
    }

    memcpy(out, whole, s->out_bytes);
    memset(whole, 0, sizeof whole);
    memset(s, 0, sizeof *s);
}

int blake2b(uint8_t *out, size_t out_bytes, const void *key, size_t key_bytes,
            const void *data, size_t bytes)
{
    struct blake2b s;

    if (blake2b_init(&s, out_bytes, key, key_bytes) != 0) {
        return -1;
    }

    blake2b_update(&s, data, bytes);
    blake2b_final(&s, out);
    return 0;
}

/*
 * **H'**, Argon2's hash of any length (RFC 9106 3.3), over two parts of
 * input so that Argon2's "H_0 || LE32(0) || LE32(i)" is never joined into
 * a buffer. Up to 64 bytes it is BLAKE2b of the length and the input; past
 * that, a chain of 64-byte hashes, each giving its first 32 bytes, and the
 * last giving all of what is left.
 */
void blake2b_long(uint8_t *out, size_t out_bytes,
                  const void *a, size_t a_bytes, const void *b, size_t b_bytes)
{
    struct blake2b s;
    uint8_t length[4], v[64], next[64];
    size_t left;

    if (out_bytes == 0 || out_bytes > UINT32_MAX) {
        return;
    }

    put_le32(length, (uint32_t)out_bytes);

    (void)blake2b_init(&s, out_bytes < 64 ? out_bytes : 64, NULL, 0);
    blake2b_update(&s, length, 4);
    blake2b_update(&s, a, a_bytes);
    blake2b_update(&s, b, b_bytes);

    if (out_bytes <= 64) {
        blake2b_final(&s, out);
        return;
    }

    blake2b_final(&s, v);
    memcpy(out, v, 32);
    out += 32;
    left = out_bytes - 32;

    while (left > 64) {
        (void)blake2b(next, 64, NULL, 0, v, 64);
        memcpy(v, next, 64);
        memcpy(out, v, 32);
        out += 32;
        left -= 32;
    }

    (void)blake2b(next, left, NULL, 0, v, 64);
    memcpy(out, next, left);

    memset(v, 0, sizeof v);
    memset(next, 0, sizeof next);
}

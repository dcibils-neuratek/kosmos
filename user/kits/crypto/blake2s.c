/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * BLAKE2s (RFC 7693), and HMAC and HKDF over it: WireGuard's hash, its MAC
 * and its key derivation (`docs/vpn.md` V1). BLAKE2s rather than BLAKE2b
 * because it is built from 32-bit words, which every core this system runs
 * on does in one instruction, and its 32-byte output is exactly a key.
 *
 * **What it is**: a compression function in the ChaCha family - the same
 * quarter-round, ten rounds, a message permuted by a fixed schedule - run
 * over 64-byte blocks, with a counter of bytes hashed and a flag on the
 * last block so that no message is a prefix of another's state. A key, when
 * there is one, is hashed as a first block of its own: that is BLAKE2's own
 * MAC, and WireGuard uses it (`MAC1`) beside the HMAC it uses for its KDF.
 *
 * **Why HMAC as well as the keyed hash**: Noise, which WireGuard follows,
 * defines its KDF as HKDF, and HKDF is defined over HMAC. WireGuard keeps
 * that rather than substituting keyed BLAKE2s, so the derivation here is
 * RFC 2104 and RFC 5869 over BLAKE2s exactly, with BLAKE2s's 64-byte block.
 *
 * Plain C: a handshake hashes a few hundred bytes, and transport packets
 * are not hashed at all. Held to Python's `hashlib.blake2s` - the reference
 * implementation's code - and RFC 7693's own vector (`tools/test_crypto.c`).
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "bytes.h"
#include "crypto.h"

/* SHA-256's initial values, which BLAKE2s takes as its own. */
static const uint32_t IV[8] = {
    0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
    0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u,
};

/* The message schedule: round r reads the block's words in this order. */
static const uint8_t SIGMA[10][16] = {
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
};

static uint32_t ror(uint32_t x, unsigned n)
{
    return (x >> n) | (x << (32u - n));
}

/* RFC 7693 3.1, G, with BLAKE2s's rotations: 16, 12, 8, 7. */
#define G(a, b, c, d, x, y)                         \
    do {                                            \
        v[a] = v[a] + v[b] + (x); v[d] = ror(v[d] ^ v[a], 16); \
        v[c] = v[c] + v[d];       v[b] = ror(v[b] ^ v[c], 12); \
        v[a] = v[a] + v[b] + (y); v[d] = ror(v[d] ^ v[a], 8);  \
        v[c] = v[c] + v[d];       v[b] = ror(v[b] ^ v[c], 7);  \
    } while (0)

/* RFC 7693 3.2, F: one block into the state. */
static void compress(struct blake2s *s, const uint8_t block[64], int last)
{
    uint32_t m[16], v[16];
    unsigned i, r;

    for (i = 0; i < 16; i++) {
        m[i] = get_le32(block + i * 4);
    }

    for (i = 0; i < 8; i++) {
        v[i] = s->h[i];
        v[8 + i] = IV[i];
    }

    v[12] ^= (uint32_t)s->t;
    v[13] ^= (uint32_t)(s->t >> 32);

    if (last) {
        v[14] = ~v[14];
    }

    for (r = 0; r < 10; r++) {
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
        s->h[i] ^= v[i] ^ v[8 + i];
    }
}

/*
 * The parameter block is folded into the first word: the output's length,
 * the key's, and a fan-out and depth of one - sequential hashing, which is
 * all anything here does. The rest of it is zero.
 */
void blake2s_init(struct blake2s *s, size_t out_bytes,
                  const void *key, size_t key_bytes)
{
    unsigned i;

    if (out_bytes == 0 || out_bytes > 32) {
        out_bytes = 32;
    }

    if (key_bytes > 32) {
        key_bytes = 32;
    }

    for (i = 0; i < 8; i++) {
        s->h[i] = IV[i];
    }

    s->h[0] ^= 0x01010000u ^ ((uint32_t)key_bytes << 8) ^ (uint32_t)out_bytes;
    s->t = 0;
    s->held = 0;
    s->out_bytes = out_bytes;

    if (key_bytes > 0) {
        memset(s->buffer, 0, sizeof(s->buffer));
        memcpy(s->buffer, key, key_bytes);
        s->held = 64;
    }
}

/*
 * A full buffer is compressed only when more arrives, because the last
 * block must be compressed with the flag set and it cannot be known to be
 * the last until `final`.
 */
void blake2s_update(struct blake2s *s, const void *data, size_t bytes)
{
    const uint8_t *in = data;

    while (bytes > 0) {
        size_t take;

        if (s->held == 64) {
            s->t += 64;
            compress(s, s->buffer, 0);
            s->held = 0;
        }

        take = 64 - s->held;

        if (take > bytes) {
            take = bytes;
        }

        memcpy(s->buffer + s->held, in, take);
        s->held += take;
        in += take;
        bytes -= take;
    }
}

void blake2s_final(struct blake2s *s, uint8_t *out)
{
    uint8_t whole[32];
    unsigned i;

    s->t += s->held;
    memset(s->buffer + s->held, 0, 64 - s->held);
    compress(s, s->buffer, 1);

    for (i = 0; i < 8; i++) {
        put_le32(whole + i * 4, s->h[i]);
    }

    memcpy(out, whole, s->out_bytes);
    memset(whole, 0, sizeof(whole));
    memset(s, 0, sizeof(*s));
}

void blake2s(uint8_t *out, size_t out_bytes, const void *key, size_t key_bytes,
             const void *data, size_t bytes)
{
    struct blake2s s;

    blake2s_init(&s, out_bytes, key, key_bytes);
    blake2s_update(&s, data, bytes);
    blake2s_final(&s, out);
}

/*
 * RFC 2104 over BLAKE2s: its block is 64 bytes, so a key is padded to 64,
 * or hashed to 32 first if it is longer. Two parts of data rather than one,
 * because WireGuard's HKDF expands with "the previous output, then a byte",
 * and joining them into a buffer here would be a copy for nothing.
 */
static void hmac2(const void *key, size_t key_bytes,
                  const void *a, size_t a_bytes, const void *b, size_t b_bytes,
                  uint8_t out[32])
{
    uint8_t k[64], pad[64], inner[32];
    struct blake2s s;
    unsigned i;

    memset(k, 0, sizeof(k));

    if (key_bytes > 64) {
        blake2s(k, 32, NULL, 0, key, key_bytes);
    } else {
        memcpy(k, key, key_bytes);
    }

    for (i = 0; i < 64; i++) {
        pad[i] = k[i] ^ 0x36u;
    }

    blake2s_init(&s, 32, NULL, 0);
    blake2s_update(&s, pad, 64);
    blake2s_update(&s, a, a_bytes);
    blake2s_update(&s, b, b_bytes);
    blake2s_final(&s, inner);

    for (i = 0; i < 64; i++) {
        pad[i] = k[i] ^ 0x5cu;
    }

    blake2s_init(&s, 32, NULL, 0);
    blake2s_update(&s, pad, 64);
    blake2s_update(&s, inner, 32);
    blake2s_final(&s, out);

    memset(k, 0, sizeof(k));
    memset(pad, 0, sizeof(pad));
    memset(inner, 0, sizeof(inner));
}

void hmac_blake2s(const void *key, size_t key_bytes,
                  const void *data, size_t bytes, uint8_t out[32])
{
    hmac2(key, key_bytes, data, bytes, NULL, 0, out);
}

/*
 * RFC 5869 over HMAC-BLAKE2s: the salt and the input keyed into a
 * pseudorandom key, then blocks of 32 - each the HMAC of the one before,
 * the info and a counter from one - until `out_bytes` are made. WireGuard's
 * KDF1, KDF2 and KDF3 are this with an empty info, taking 32, 64 or 96.
 * At most 255 blocks, as the RFC says; more is refused by making nothing.
 */
void hkdf_blake2s(const void *salt, size_t salt_bytes,
                  const void *ikm, size_t ikm_bytes,
                  const void *info, size_t info_bytes,
                  uint8_t *out, size_t out_bytes)
{
    uint8_t prk[32], t[1];
    uint8_t block[32];
    size_t made = 0;
    unsigned n = 0;

    if (out_bytes > 255u * 32u) {
        return;
    }

    hmac2(salt, salt_bytes, ikm, ikm_bytes, NULL, 0, prk);

    while (made < out_bytes) {
        struct blake2s inner;
        uint8_t k[64], pad[64], mid[32];
        size_t take;
        unsigned i;

        n++;
        t[0] = (uint8_t)n;

        /* HMAC(prk, previous || info || n), the three parts fed in turn. */
        memset(k, 0, sizeof(k));
        memcpy(k, prk, 32);

        for (i = 0; i < 64; i++) {
            pad[i] = k[i] ^ 0x36u;
        }

        blake2s_init(&inner, 32, NULL, 0);
        blake2s_update(&inner, pad, 64);
        if (n > 1) {
            blake2s_update(&inner, block, 32);
        }
        blake2s_update(&inner, info, info_bytes);
        blake2s_update(&inner, t, 1);
        blake2s_final(&inner, mid);

        for (i = 0; i < 64; i++) {
            pad[i] = k[i] ^ 0x5cu;
        }

        blake2s_init(&inner, 32, NULL, 0);
        blake2s_update(&inner, pad, 64);
        blake2s_update(&inner, mid, 32);
        blake2s_final(&inner, block);

        take = out_bytes - made < 32 ? out_bytes - made : 32;
        memcpy(out + made, block, take);
        made += take;

        memset(k, 0, sizeof(k));
        memset(pad, 0, sizeof(pad));
        memset(mid, 0, sizeof(mid));
    }

    memset(prk, 0, sizeof(prk));
    memset(block, 0, sizeof(block));
}

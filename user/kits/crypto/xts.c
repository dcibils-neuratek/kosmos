/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * AES-256-XTS (IEEE 1619), a disk's cipher (`docs/encryption.md`).
 *
 * The AES is BearSSL's: its key schedules everywhere, its constant-time
 * `aes_ct64` on a processor with no AES instructions, and those instructions
 * where there are some. Eight blocks go through at once. A unit is whole
 * blocks of 16 bytes; nothing here steals ciphertext for a shorter one.
 */

#include <string.h>

#define BR_ENABLE_INTRINSICS 1
#include "../../../runtime/upstream/bearssl/src/inner.h"
#include "crypto.h"

#define WIDE 8                  /* blocks at once */
#define ALL_WIDE _Pragma("GCC unroll 8")
#define ROUNDS 14               /* AES-256's */

enum { SEAL, OPEN, TWEAK };     /* the three key schedules */

/* A block, as one vector: read, written and combined 16 bytes at a time. */
typedef uint64_t block __attribute__((vector_size(16)));

#if BR_AES_X86NI
BR_TARGETS_X86_UP

/* `n` blocks through the processor's own AES. */
BR_TARGET("sse2,aes")
static inline void ni_blocks(const void *round, block *b, unsigned n, int open)
{
    const uint8_t *keys = round;
    __m128i k = _mm_loadu_si128((const __m128i *)keys);
    unsigned i, r;

    ALL_WIDE for (i = 0; i < n; i++)
        b[i] ^= (block)k;

    for (r = 1; r < ROUNDS; r++) {
        k = _mm_loadu_si128((const __m128i *)(keys + 16 * r));

        ALL_WIDE for (i = 0; i < n; i++)
            b[i] = (block)(open ? _mm_aesdec_si128((__m128i)b[i], k)
                                : _mm_aesenc_si128((__m128i)b[i], k));
    }

    k = _mm_loadu_si128((const __m128i *)(keys + 16 * ROUNDS));

    ALL_WIDE for (i = 0; i < n; i++)
        b[i] = (block)(open ? _mm_aesdeclast_si128((__m128i)b[i], k)
                            : _mm_aesenclast_si128((__m128i)b[i], k));
}

/* The two that run for every page, each with its count and its way fixed, so
 * the compiler keeps eight blocks in eight registers. */
BR_TARGET("sse2,aes")
static void ni_seal(const void *round, block *b)
{
    block x[WIDE];
    unsigned i;

    ALL_WIDE for (i = 0; i < WIDE; i++)
        x[i] = b[i];

    ni_blocks(round, x, WIDE, 0);

    ALL_WIDE for (i = 0; i < WIDE; i++)
        b[i] = x[i];
}

BR_TARGET("sse2,aes")
static void ni_open(const void *round, block *b)
{
    block x[WIDE];
    unsigned i;

    ALL_WIDE for (i = 0; i < WIDE; i++)
        x[i] = b[i];

    ni_blocks(round, x, WIDE, 1);

    ALL_WIDE for (i = 0; i < WIDE; i++)
        b[i] = x[i];
}

BR_TARGET("sse2,aes")
static void ni_few(const void *round, block *b, unsigned n, int open)
{
    ni_blocks(round, b, n, open);
}

BR_TARGETS_X86_DOWN

static int has_ni(void) { return br_aes_x86ni_supported(); }
#else
static int has_ni(void) { return 0; }
#endif

/* `n` blocks through `aes_ct64`, four at a time. */
static void ct_blocks(const uint64_t *round, block *b, unsigned n, int open)
{
    unsigned at, i;

    for (at = 0; at < n; at += 4) {
        unsigned bytes = (n - at < 4 ? n - at : 4) * 16;
        uint8_t raw[64] = { 0 };
        uint32_t w[16];
        uint64_t q[8];

        memcpy(raw, &b[at], bytes);
        br_range_dec32le(w, 16, raw);

        for (i = 0; i < 4; i++)
            br_aes_ct64_interleave_in(&q[i], &q[i + 4], w + 4 * i);

        br_aes_ct64_ortho(q);

        if (open)
            br_aes_ct64_bitslice_decrypt(ROUNDS, round, q);
        else
            br_aes_ct64_bitslice_encrypt(ROUNDS, round, q);

        br_aes_ct64_ortho(q);

        for (i = 0; i < 4; i++)
            br_aes_ct64_interleave_out(w + 4 * i, q[i], q[i + 4]);

        br_range_enc32le(raw, w, 16);
        memcpy(&b[at], raw, bytes);
    }
}

static void blocks(const struct crypto_xts *x, int which, block *b, unsigned n)
{
#if BR_AES_X86NI
    if (x->instructions) {
        if (n == WIDE && which == OPEN)
            ni_open(x->round[which], b);
        else if (n == WIDE)
            ni_seal(x->round[which], b);
        else
            ni_few(x->round[which], b, n, which == OPEN);
        return;
    }
#endif
    ct_blocks(x->round[which], b, n, which == OPEN);
}

void crypto_xts_wipe(void *at, size_t bytes)
{
    volatile uint8_t *p = at;

    while (bytes-- > 0)
        *p++ = 0;
}

static void ct_schedule(uint64_t *round, const uint8_t *key)
{
    uint64_t packed[30];

    br_aes_ct64_skey_expand(round, br_aes_ct64_keysched(packed, key, 32), packed);
    crypto_xts_wipe(packed, sizeof packed);
}

int crypto_xts_init(struct crypto_xts *x, const uint8_t key[CRYPTO_XTS_KEY], int instructions)
{
    if (memcmp(key, key + 32, 32) == 0)
        return -1;

    memset(x, 0, sizeof *x);
    x->instructions = instructions && has_ni();

#if BR_AES_X86NI
    if (x->instructions) {
        br_aes_x86ni_keysched_enc((unsigned char *)x->round[SEAL], key, 32);
        br_aes_x86ni_keysched_dec((unsigned char *)x->round[OPEN], key, 32);
        br_aes_x86ni_keysched_enc((unsigned char *)x->round[TWEAK], key + 32, 32);
        return 0;
    }
#endif

    ct_schedule(x->round[SEAL], key);
    memcpy(x->round[OPEN], x->round[SEAL], sizeof x->round[OPEN]);
    ct_schedule(x->round[TWEAK], key + 32);
    return 0;
}

/* The next block's tweak: times x in GF(2^128), little-endian. */
static block next_tweak(block t)
{
    uint64_t low = t[0], high = t[1];

    return (block){ low << 1 ^ (-(high >> 63) & 0x87), high << 1 | low >> 63 };
}

static void run(const struct crypto_xts *x, int which, uint64_t unit,
                const uint8_t *from, uint8_t *to, size_t bytes)
{
    block t = { unit, 0 };

    blocks(x, TWEAK, &t, 1);

    while (bytes >= 16) {
        unsigned n = bytes / 16 < WIDE ? (unsigned)(bytes / 16) : WIDE, i;
        block tweak[WIDE], b[WIDE];

        memcpy(b, from, 16 * n);

        for (i = 0; i < n; i++) {
            tweak[i] = t;
            b[i] ^= t;
            t = next_tweak(t);
        }

        blocks(x, which, b, n);

        for (i = 0; i < n; i++)
            b[i] ^= tweak[i];

        memcpy(to, b, 16 * n);
        from += 16 * n;
        to += 16 * n;
        bytes -= 16 * n;
    }
}

void crypto_xts_seal(const struct crypto_xts *x, uint64_t unit,
                     const void *from, void *to, size_t bytes)
{
    run(x, SEAL, unit, from, to, bytes);
}

void crypto_xts_open(const struct crypto_xts *x, uint64_t unit,
                     const void *from, void *to, size_t bytes)
{
    run(x, OPEN, unit, from, to, bytes);
}

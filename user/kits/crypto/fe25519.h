/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Arithmetic in the field of 2^255 - 19, which X25519 (`crypto.c`) and
 * Ed25519 (`ed25519.c`) both work in: one copy, included by both, as
 * `static inline` so a file that uses part of it is not warned about the
 * rest. It was in `crypto.c` until Ed25519 arrived (`docs/ssh.md`, S1),
 * and `crypto.c` says why it is written the way it is.
 *
 * Ten limbs of 25 and 26 bits alternately, so that products fit in 64 bits
 * with room for carries. `2^255 - 19` is the field, and the 19 is why a
 * carry out of the top comes back in at the bottom multiplied by nineteen.
 * A sum or a difference of two carried values may go into `fe_mul` as it
 * is; two in a row may not - the bound the ladder keeps, and Ed25519 too.
 */
#ifndef KOSMOS_FE25519_H
#define KOSMOS_FE25519_H

#include <stdint.h>
#include <string.h>

typedef int64_t fe[10];

static inline void fe_0(fe h)  { memset(h, 0, sizeof(fe)); }
static inline void fe_1(fe h)  { fe_0(h); h[0] = 1; }
static inline void fe_copy(fe h, const fe f) { memcpy(h, f, sizeof(fe)); }

static inline void fe_add(fe h, const fe f, const fe g)
{
    unsigned i;

    for (i = 0; i < 10; i++) {
        h[i] = f[i] + g[i];
    }
}

static inline void fe_sub(fe h, const fe f, const fe g)
{
    unsigned i;

    for (i = 0; i < 10; i++) {
        h[i] = f[i] - g[i];
    }
}

/*
 * Swap `f` and `g` when `b` is one, in constant time.
 *
 * The mask is 0 or all-ones and the exchange is three exclusive-ors, so the
 * same instructions run either way. An `if` here would be the leak the
 * ladder exists to avoid, in the one place it is most obvious.
 */
static inline void fe_cswap(fe f, fe g, unsigned b)
{
    int64_t mask = -(int64_t)b;
    unsigned i;

    for (i = 0; i < 10; i++) {
        int64_t x = (f[i] ^ g[i]) & mask;

        f[i] ^= x;
        g[i] ^= x;
    }
}

static inline void fe_carry(fe h)
{
    int64_t c;
    unsigned i;

    /* Two passes: the first spreads the carries, the second catches what
     * the reduction of the top limb put back into the bottom. One pass is
     * the mistake that shows only on values near the prime. */
    for (i = 0; i < 2; i++) {
        c = (h[0] + (1 << 25)) >> 26; h[1] += c; h[0] -= c * (1 << 26);
        c = (h[1] + (1 << 24)) >> 25; h[2] += c; h[1] -= c * (1 << 25);
        c = (h[2] + (1 << 25)) >> 26; h[3] += c; h[2] -= c * (1 << 26);
        c = (h[3] + (1 << 24)) >> 25; h[4] += c; h[3] -= c * (1 << 25);
        c = (h[4] + (1 << 25)) >> 26; h[5] += c; h[4] -= c * (1 << 26);
        c = (h[5] + (1 << 24)) >> 25; h[6] += c; h[5] -= c * (1 << 25);
        c = (h[6] + (1 << 25)) >> 26; h[7] += c; h[6] -= c * (1 << 26);
        c = (h[7] + (1 << 24)) >> 25; h[8] += c; h[7] -= c * (1 << 25);
        c = (h[8] + (1 << 25)) >> 26; h[9] += c; h[8] -= c * (1 << 26);
        c = (h[9] + (1 << 24)) >> 25; h[0] += c * 19; h[9] -= c * (1 << 25);
    }
}

static inline void fe_mul(fe h, const fe f, const fe g)
{
    int64_t t[19];
    unsigned i, j;

    for (i = 0; i < 19; i++) {
        t[i] = 0;
    }

    for (i = 0; i < 10; i++) {
        for (j = 0; j < 10; j++) {
            /* The odd-indexed limbs are 25 bits, so a product of two of them
             * is short by one bit and is doubled to line up. That single
             * factor of two is the part of this that is easy to get wrong
             * and impossible to notice without a vector. */
            int64_t v = f[i] * g[j];

            if ((i & 1) != 0 && (j & 1) != 0) {
                v *= 2;
            }

            t[i + j] += v;
        }
    }

    for (i = 0; i < 9; i++) {
        h[i] = t[i] + 19 * t[i + 10];
    }

    h[9] = t[9];

    fe_carry(h);
}

static inline void fe_sq(fe h, const fe f)
{
    fe_mul(h, f, f);
}

static inline void fe_mul121666(fe h, const fe f)
{
    unsigned i;

    for (i = 0; i < 10; i++) {
        h[i] = f[i] * 121666;
    }

    fe_carry(h);
}

/*
 * The inverse, by Fermat: x^(p-2) is x^-1 in a field of order p.
 *
 * Two hundred and fifty-four squarings and a handful of multiplications,
 * driven by the bit pattern of p-2 - which for 2^255-19 is all ones except
 * for a gap. Written as the standard addition chain rather than a loop over
 * the bits, because the chain is what every implementation uses and is what
 * a reader can compare against one.
 */
static inline void fe_invert(fe out, const fe z)
{
    fe t0, t1, t2, t3;
    int i;

    fe_sq(t0, z);
    fe_sq(t1, t0); fe_sq(t1, t1);
    fe_mul(t1, z, t1);
    fe_mul(t0, t0, t1);
    fe_sq(t2, t0);
    fe_mul(t1, t1, t2);
    fe_sq(t2, t1);
    for (i = 1; i < 5; i++) { fe_sq(t2, t2); }
    fe_mul(t1, t2, t1);
    fe_sq(t2, t1);
    for (i = 1; i < 10; i++) { fe_sq(t2, t2); }
    fe_mul(t2, t2, t1);
    fe_sq(t3, t2);
    for (i = 1; i < 20; i++) { fe_sq(t3, t3); }
    fe_mul(t2, t3, t2);
    fe_sq(t2, t2);
    for (i = 1; i < 10; i++) { fe_sq(t2, t2); }
    fe_mul(t1, t2, t1);
    fe_sq(t2, t1);
    for (i = 1; i < 50; i++) { fe_sq(t2, t2); }
    fe_mul(t2, t2, t1);
    fe_sq(t3, t2);
    for (i = 1; i < 100; i++) { fe_sq(t3, t3); }
    fe_mul(t2, t3, t2);
    fe_sq(t2, t2);
    for (i = 1; i < 50; i++) { fe_sq(t2, t2); }
    fe_mul(t1, t2, t1);
    fe_sq(t1, t1);
    for (i = 1; i < 5; i++) { fe_sq(t1, t1); }
    fe_mul(out, t1, t0);
}

/*
 * Bytes to limbs, and back.
 *
 * Written as a bit loop rather than as hand-rolled word shifts. The shifts
 * are what every reference implementation uses and they are faster; the
 * first version here got one of them wrong in a way the compiler warned
 * about and a reader would not have caught, which is the whole argument for
 * the slow obvious form in a file where a bug is silent. This runs once per
 * key exchange.
 */
static inline void fe_from_bytes(fe h, const uint8_t in[32])
{
    uint8_t t[32];
    unsigned i, bitpos = 0;

    memcpy(t, in, 32);

    /* The top bit is ignored, which RFC 7748 requires: a peer that sets it
     * is sending a value with two representations, and masking is what
     * every implementation agrees to do about it. */
    t[31] &= 127u;

    for (i = 0; i < 10; i++) {
        unsigned bits = (i & 1u) ? 25u : 26u;
        int64_t v = 0;
        unsigned k;

        for (k = 0; k < bits; k++) {
            unsigned bit = bitpos + k;

            if (((t[bit / 8] >> (bit % 8)) & 1u) != 0) {
                v |= (int64_t)1 << k;
            }
        }

        h[i] = v;
        bitpos += bits;
    }
}

static inline void fe_to_bytes(uint8_t out[32], const fe f)
{
    /* 2^255 - 19, little endian. */
    static const uint8_t P[32] = {
        0xed, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f
    };

    fe t;
    uint8_t buf[32];
    uint8_t less[32];
    unsigned i, pass, bitpos = 0;
    int borrow = 0;
    uint8_t mask;

    fe_copy(t, f);

    for (i = 0; i < 3; i++) {
        fe_carry(t);
    }

    /*
     * Every limb non-negative. `fe_carry` centres them, so some may be
     * negative; borrowing from the next one up - and from limb 0 with a
     * factor of nineteen when it is the top - is what makes them positive
     * without changing the value. Twice, because a borrow into limb 0 can
     * make *it* negative.
     */
    for (pass = 0; pass < 3; pass++) {
        for (i = 0; i < 10; i++) {
            unsigned bits = (i & 1u) ? 25u : 26u;

            while (t[i] < 0) {
                t[i] += (int64_t)1 << bits;

                if (i == 9) {
                    t[0] -= 19;
                } else {
                    t[i + 1] -= 1;
                }
            }
        }
    }

    memset(buf, 0, sizeof(buf));

    for (i = 0; i < 10; i++) {
        unsigned bits = (i & 1u) ? 25u : 26u;
        uint64_t v = (uint64_t)t[i];
        unsigned k;

        for (k = 0; k < bits; k++) {
            if (((v >> k) & 1u) != 0) {
                unsigned bit = bitpos + k;

                buf[bit / 8] |= (uint8_t)(1u << (bit % 8));
            }
        }

        bitpos += bits;
    }

    /*
     * The value may still be at or above the prime, so subtract it - and
     * choose whether to keep the result with a mask rather than a branch,
     * because whether it was above is derived from the secret.
     */
    for (i = 0; i < 32; i++) {
        int v = (int)buf[i] - (int)P[i] - borrow;

        borrow = (v < 0) ? 1 : 0;
        less[i] = (uint8_t)(v & 0xff);
    }

    /* No borrow means the subtraction was legitimate: take it. */
    mask = (uint8_t)(borrow - 1);

    for (i = 0; i < 32; i++) {
        out[i] = (uint8_t)((less[i] & mask) | (buf[i] & (uint8_t)~mask));
    }
}

#endif

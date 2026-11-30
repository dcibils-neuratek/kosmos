/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Ed25519 signatures. RFC 8032, section 5.1.
 *
 * What SSH proves a machine is this one with (`docs/ssh.md`, S1): the host
 * key signs the key exchange's hash, and the other side checks it against
 * the key it remembers. A signature is 64 bytes, a public key 32, and the
 * private key is a 32-byte seed from which everything else is derived.
 *
 * **It stands on two things already here.** The field arithmetic is
 * X25519's, `fe25519.h`, one copy for both: Ed25519's curve is X25519's in
 * another shape (twisted Edwards rather than Montgomery), over the same
 * field. And SHA-512 is BearSSL's, `br_sha512_*`, which SMB's 3.1.1 hashes
 * with already and which every image carries for TLS - the Crypto Kit's
 * header lists it among what is called directly rather than wrapped.
 *
 * **Constant time where a secret is in play.** Signing multiplies the base
 * point by the secret scalar and by the per-message nonce; both go through
 * `scalarmult`, a ladder of conditional swaps, so the time it takes does not
 * depend on the bits - the same reason X25519 is written as a ladder.
 * Verifying handles only public values, and uses the same ladder because
 * one way of doing it is one thing to get right.
 *
 * **Strict as RFC 8032 has it**: a public key or an `R` whose y is not
 * below the prime is refused, as is an `S` not below the group's order, and
 * the check compares encodings - so a signature has one form, and a
 * changed one does not pass.
 *
 * The constants - `d`, `2d`, the square root of -1 and the base point - are
 * computed from their definitions at each call rather than typed in as
 * limbs. A typo in a 40-digit constant would be silent; computing them is a
 * few hundred field multiplications against the several thousand a
 * signature costs.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <bearssl.h>

#include "crypto.h"
#include "fe25519.h"

/* A point in extended coordinates: x = X/Z, y = Y/Z, xy = T/Z. */
struct ge {
    fe X, Y, Z, T;
};

struct consts {
    fe d, d2, sqrtm1;
    struct ge B;
};

/* z to the power `e`, a 32-byte little-endian exponent; only ever a public
 * constant here, so square-and-multiply may look at its bits. */
static void fe_pow(fe out, const fe z, const uint8_t e[32])
{
    fe r;
    int i;

    fe_1(r);

    for (i = 255; i >= 0; i--) {
        fe_sq(r, r);

        if (((e[i / 8] >> (i & 7)) & 1u) != 0) {
            fe_mul(r, r, z);
        }
    }

    fe_copy(out, r);
}

static void fe_small(fe h, int64_t v)
{
    fe_0(h);
    h[0] = v;
}

static void fe_neg(fe h, const fe f)
{
    fe zero;

    fe_0(zero);
    fe_sub(h, zero, f);
    fe_carry(h);
}

static int fe_equal(const fe f, const fe g)
{
    uint8_t a[32], b[32];

    fe_to_bytes(a, f);
    fe_to_bytes(b, g);
    return memcmp(a, b, 32) == 0;
}

static unsigned fe_parity(const fe f)
{
    uint8_t a[32];

    fe_to_bytes(a, f);
    return a[0] & 1u;
}

/*------------------------------------------------------------------------
 * Points.
 *----------------------------------------------------------------------*/

static void ge_identity(struct ge *p)
{
    fe_0(p->X);
    fe_1(p->Y);
    fe_1(p->Z);
    fe_0(p->T);
}

/*
 * r = p + q, the unified addition for a = -1 ("add-2008-hwcd-3"). Complete
 * on this curve - it doubles as well as adds, and needs no case for the
 * identity - which is what lets the ladder below run the same steps for
 * every bit. Each operand of a multiplication is at most one sum or
 * difference of carried values, the bound `fe25519.h` asks for.
 */
static void ge_add(struct ge *r, const struct ge *p, const struct ge *q,
                   const struct consts *k)
{
    fe a, b, c, d, e, f, g, h, t0, t1;

    fe_sub(t0, p->Y, p->X);
    fe_sub(t1, q->Y, q->X);
    fe_mul(a, t0, t1);
    fe_add(t0, p->Y, p->X);
    fe_add(t1, q->Y, q->X);
    fe_mul(b, t0, t1);
    fe_mul(c, p->T, k->d2);
    fe_mul(c, c, q->T);
    fe_add(t0, p->Z, p->Z);
    fe_mul(d, t0, q->Z);
    fe_sub(e, b, a);
    fe_sub(f, d, c);
    fe_add(g, d, c);
    fe_add(h, b, a);
    fe_mul(r->X, e, f);
    fe_mul(r->Y, g, h);
    fe_mul(r->T, e, h);
    fe_mul(r->Z, f, g);
}

static void ge_cswap(struct ge *p, struct ge *q, unsigned b)
{
    fe_cswap(p->X, q->X, b);
    fe_cswap(p->Y, q->Y, b);
    fe_cswap(p->Z, q->Z, b);
    fe_cswap(p->T, q->T, b);
}

/* r = s * p, 256 bits of `s` from the top, the same steps for every bit. */
static void scalarmult(struct ge *r, const struct ge *p, const uint8_t s[32],
                       const struct consts *k)
{
    struct ge q = *p;
    int i;

    ge_identity(r);

    for (i = 255; i >= 0; i--) {
        unsigned b = (unsigned)((s[i / 8] >> (i & 7)) & 1u);

        ge_cswap(r, &q, b);
        ge_add(&q, &q, r, k);
        ge_add(r, r, r, k);
        ge_cswap(r, &q, b);
    }
}

/* y, with the parity of x in the top bit. */
static void ge_encode(uint8_t out[32], const struct ge *p)
{
    fe zi, x, y;

    fe_invert(zi, p->Z);
    fe_mul(x, p->X, zi);
    fe_mul(y, p->Y, zi);
    fe_to_bytes(out, y);
    out[31] ^= (uint8_t)(fe_parity(x) << 7);
}

/*
 * The other way: x recovered from y, as RFC 8032 5.1.3 has it. Refused - a
 * nonzero return - for a y not below the prime, for a y on no point, and
 * for "negative zero", an x of nought with the sign bit set.
 */
static int ge_decode(struct ge *p, const uint8_t in[32], const struct consts *k)
{
    /* (p - 5) / 8 = 2^252 - 3, little endian. */
    static const uint8_t E58[32] = {
        0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x0f
    };
    uint8_t check[32];
    unsigned sign = in[31] >> 7;
    fe y, yy, u, v, v3, v7, x, t, vxx, nu, one;

    fe_from_bytes(y, in);               /* the top bit masked off */
    fe_to_bytes(check, y);

    {
        uint8_t want[32];

        memcpy(want, in, 32);
        want[31] &= 127u;

        if (memcmp(check, want, 32) != 0) {
            return -1;                  /* y at or above the prime */
        }
    }

    fe_1(one);
    fe_sq(yy, y);
    fe_sub(u, yy, one);
    fe_carry(u);
    fe_mul(v, k->d, yy);
    fe_add(v, v, one);
    fe_carry(v);

    fe_sq(v3, v);
    fe_mul(v3, v3, v);                  /* v^3 */
    fe_sq(v7, v3);
    fe_mul(v7, v7, v);                  /* v^7 */
    fe_mul(t, u, v7);
    fe_pow(t, t, E58);
    fe_mul(x, u, v3);
    fe_mul(x, x, t);                    /* u v^3 (u v^7)^((p-5)/8) */

    fe_sq(vxx, x);
    fe_mul(vxx, vxx, v);
    fe_neg(nu, u);

    if (fe_equal(vxx, u)) {
        /* x is a root. */
    } else if (fe_equal(vxx, nu)) {
        fe_mul(x, x, k->sqrtm1);
    } else {
        return -1;                      /* no point has this y */
    }

    {
        fe zero;

        fe_0(zero);

        if (sign && fe_equal(x, zero)) {
            return -1;
        }
    }

    if (fe_parity(x) != sign) {
        fe_neg(x, x);
    }

    fe_copy(p->X, x);
    fe_copy(p->Y, y);
    fe_1(p->Z);
    fe_mul(p->T, x, y);
    return 0;
}

static void consts_make(struct consts *k)
{
    /* (p - 1) / 4 = 2^253 - 5, little endian: 2 to it is a root of -1. */
    static const uint8_t E14[32] = {
        0xfb, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x1f
    };
    /* The base point's encoding: y = 4/5, and x the even root. */
    uint8_t base[32];
    fe a, b, two;
    int r;

    fe_small(a, 121665);
    fe_neg(a, a);
    fe_small(b, 121666);
    fe_invert(b, b);
    fe_mul(k->d, a, b);                 /* d = -121665 / 121666 */
    fe_add(k->d2, k->d, k->d);
    fe_carry(k->d2);

    fe_small(two, 2);
    fe_pow(k->sqrtm1, two, E14);

    base[0] = 0x58;
    memset(base + 1, 0x66, 31);
    r = ge_decode(&k->B, base, k);
    (void)r;                            /* a constant; held by the test */
}

/*------------------------------------------------------------------------
 * Scalars, modulo the group's order
 *   L = 2^252 + 27742317777372353535851937790883648493.
 *
 * TweetNaCl's `modL`, in signed 64-bit limbs of a byte each: the limbs
 * above the 32nd are folded down by L's low half, sixteen times the top
 * limb at a time (2^256 = 16 * 2^252), then the 32nd's top nibble the same
 * way, and the carries propagated. Every limb stays far inside 64 bits.
 *----------------------------------------------------------------------*/

static const int64_t L[32] = {
    0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
    0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10
};

static void mod_l(uint8_t r[32], int64_t x[64])
{
    int64_t carry;
    int i, j;

    for (i = 63; i >= 32; i--) {
        carry = 0;

        for (j = i - 32; j < i - 12; j++) {
            x[j] += carry - 16 * x[i] * L[j - (i - 32)];
            carry = (x[j] + 128) >> 8;
            x[j] -= carry * 256;
        }

        x[j] += carry;
        x[i] = 0;
    }

    carry = 0;

    for (j = 0; j < 32; j++) {
        x[j] += carry - (x[31] >> 4) * L[j];
        carry = x[j] >> 8;
        x[j] &= 255;
    }

    for (j = 0; j < 32; j++) {
        x[j] -= carry * L[j];
    }

    for (i = 0; i < 32; i++) {
        x[i + 1] += x[i] >> 8;
        r[i] = (uint8_t)(x[i] & 255);
    }
}

/* 64 bytes, a SHA-512, to a scalar below L. */
static void reduce64(uint8_t out[32], const uint8_t in[64])
{
    int64_t x[64];
    int i;

    for (i = 0; i < 64; i++) {
        x[i] = in[i];
    }

    mod_l(out, x);
}

/* Whether a 32-byte scalar is below L, as a signature's S must be. */
static int below_l(const uint8_t s[32])
{
    int i;

    for (i = 31; i >= 0; i--) {
        if (s[i] < L[i]) return 1;
        if (s[i] > L[i]) return 0;
    }

    return 0;                           /* equal to L */
}

/*------------------------------------------------------------------------
 * The three operations.
 *----------------------------------------------------------------------*/

/* The seed's hash: the clamped scalar `a` and the prefix nonces come from. */
static void expand(const uint8_t seed[32], uint8_t a[32], uint8_t prefix[32])
{
    uint8_t h[64];
    br_sha512_context c;

    br_sha512_init(&c);
    br_sha512_update(&c, seed, 32);
    br_sha512_out(&c, h);

    memcpy(a, h, 32);
    a[0] &= 248;
    a[31] &= 127;
    a[31] |= 64;
    memcpy(prefix, h + 32, 32);
    memset(h, 0, sizeof(h));
}

void ed25519_public(uint8_t pub[32], const uint8_t seed[32])
{
    struct consts k;
    struct ge A;
    uint8_t a[32], prefix[32];

    consts_make(&k);
    expand(seed, a, prefix);
    scalarmult(&A, &k.B, a, &k);
    ge_encode(pub, &A);
    memset(a, 0, sizeof(a));
    memset(prefix, 0, sizeof(prefix));
}

void ed25519_sign(uint8_t sig[64], const void *msg, size_t bytes,
                  const uint8_t seed[32], const uint8_t pub[32])
{
    struct consts k;
    struct ge R;
    br_sha512_context c;
    uint8_t a[32], prefix[32], h[64], r[32], hk[32];
    int64_t x[64];
    int i, j;

    consts_make(&k);
    expand(seed, a, prefix);

    /* r = SHA-512(prefix || M), the nonce - derived, never drawn, so a
     * weak generator cannot give the key away as it did on consoles. */
    br_sha512_init(&c);
    br_sha512_update(&c, prefix, 32);
    br_sha512_update(&c, msg, bytes);
    br_sha512_out(&c, h);
    reduce64(r, h);

    scalarmult(&R, &k.B, r, &k);
    ge_encode(sig, &R);

    /* k = SHA-512(R || A || M) */
    br_sha512_init(&c);
    br_sha512_update(&c, sig, 32);
    br_sha512_update(&c, pub, 32);
    br_sha512_update(&c, msg, bytes);
    br_sha512_out(&c, h);
    reduce64(hk, h);

    /* S = r + k a  (mod L) */
    for (i = 0; i < 64; i++) {
        x[i] = 0;
    }

    for (i = 0; i < 32; i++) {
        x[i] = r[i];
    }

    for (i = 0; i < 32; i++) {
        for (j = 0; j < 32; j++) {
            x[i + j] += (int64_t)hk[i] * a[j];
        }
    }

    mod_l(sig + 32, x);

    memset(a, 0, sizeof(a));
    memset(prefix, 0, sizeof(prefix));
    memset(r, 0, sizeof(r));
    memset(h, 0, sizeof(h));
    memset(x, 0, sizeof(x));
}

int ed25519_verify(const uint8_t sig[64], const void *msg, size_t bytes,
                   const uint8_t pub[32])
{
    struct consts k;
    struct ge A, sB, kA, sum;
    br_sha512_context c;
    uint8_t h[64], hk[32], check[32];
    struct ge R;

    if (!below_l(sig + 32)) {
        return -1;
    }

    consts_make(&k);

    if (ge_decode(&A, pub, &k) != 0 || ge_decode(&R, sig, &k) != 0) {
        return -1;
    }

    br_sha512_init(&c);
    br_sha512_update(&c, sig, 32);
    br_sha512_update(&c, pub, 32);
    br_sha512_update(&c, msg, bytes);
    br_sha512_out(&c, h);
    reduce64(hk, h);

    /* S B - k A, compared with R by encoding. */
    fe_neg(A.X, A.X);
    fe_neg(A.T, A.T);
    scalarmult(&sB, &k.B, sig + 32, &k);
    scalarmult(&kA, &A, hk, &k);
    ge_add(&sum, &sB, &kA, &k);
    ge_encode(check, &sum);

    return memcmp(check, sig, 32) == 0 ? 0 : -1;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * LE Secure Connections' cryptography. `smp_crypto.h` says what; the
 * section numbers are the Core specification's, Volume 3 Part H.
 */

#include "smp_crypto.h"

#include <bearssl.h>
#include <string.h>

#include "crypto.h"

/* The salt and key ID of f5 (2.2.7). */
static const uint8_t f5_salt[16] = {
    0x6C, 0x88, 0x83, 0x91, 0xAA, 0xF5, 0xA5, 0x38,
    0x60, 0x37, 0x0B, 0xDB, 0x5A, 0x60, 0x83, 0xBE,
};
static const uint8_t f5_key_id[4] = { 0x62, 0x74, 0x6C, 0x65 };  /* "btle" */

void smp_public_key(uint8_t priv[32], uint8_t pub[64])
{
    uint8_t point[65];

    /* Below 2^255, so below the curve's order, and never zero. */
    priv[0] &= 0x7F;
    priv[31] |= 0x01;
    br_ec_p256_m31.mulgen(point, priv, 32, BR_EC_secp256r1);
    memcpy(pub, point + 1, 64);
}

bool smp_dhkey(const uint8_t priv[32], const uint8_t peer[64],
               uint8_t dhkey[32])
{
    uint8_t point[65];

    point[0] = 0x04;                        /* uncompressed */
    memcpy(point + 1, peer, 64);
    if (!br_ec_p256_m31.mul(point, sizeof point, priv, 32, BR_EC_secp256r1)) {
        return false;
    }
    memcpy(dhkey, point + 1, 32);
    return true;
}

void smp_f4(const uint8_t u[32], const uint8_t v[32], const uint8_t x[16],
            uint8_t z, uint8_t out[16])
{
    uint8_t m[65];

    memcpy(m, u, 32);
    memcpy(m + 32, v, 32);
    m[64] = z;
    crypto_aes_cmac(x, 16, m, sizeof m, out);
}

/* One of f5's two keys: Counter, key ID, N1, N2, A1, A2 and Length 256. */
static void f5_key(const uint8_t t[16], uint8_t counter, const uint8_t n1[16],
                   const uint8_t n2[16], const uint8_t a1[7],
                   const uint8_t a2[7], uint8_t out[16])
{
    uint8_t m[53];

    m[0] = counter;
    memcpy(m + 1, f5_key_id, 4);
    memcpy(m + 5, n1, 16);
    memcpy(m + 21, n2, 16);
    memcpy(m + 37, a1, 7);
    memcpy(m + 44, a2, 7);
    m[51] = 0x01;
    m[52] = 0x00;
    crypto_aes_cmac(t, 16, m, sizeof m, out);
}

void smp_f5(const uint8_t w[32], const uint8_t n1[16], const uint8_t n2[16],
            const uint8_t a1[7], const uint8_t a2[7], uint8_t mackey[16],
            uint8_t ltk[16])
{
    uint8_t t[16];

    crypto_aes_cmac(f5_salt, 16, w, 32, t);
    f5_key(t, 0, n1, n2, a1, a2, mackey);
    f5_key(t, 1, n1, n2, a1, a2, ltk);
    memset(t, 0, sizeof t);
}

void smp_f6(const uint8_t w[16], const uint8_t n1[16], const uint8_t n2[16],
            const uint8_t r[16], const uint8_t io[3], const uint8_t a1[7],
            const uint8_t a2[7], uint8_t out[16])
{
    uint8_t m[65];

    memcpy(m, n1, 16);
    memcpy(m + 16, n2, 16);
    memcpy(m + 32, r, 16);
    memcpy(m + 48, io, 3);
    memcpy(m + 51, a1, 7);
    memcpy(m + 58, a2, 7);
    crypto_aes_cmac(w, 16, m, sizeof m, out);
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_SMP_CRYPTO_H
#define KOSMOS_DRIVERS_BLUETOOTH_SMP_CRYPTO_H

/*
 * The cryptography of LE Secure Connections (`bluetooth.md` B6): P-256
 * keys and their shared secret, and the functions f4, f5 and f6 of the
 * Core specification, Volume 3 Part H 2.2.
 *
 * Every value here is in the specification's order, most significant byte
 * first, as Appendix D prints its sample data. SMP's PDUs carry them the
 * other way round, and `smp.c` turns them.
 *
 * AES-CMAC is the Crypto Kit's (`crypto_aes_cmac`) and P-256 is BearSSL's.
 * `tools/test_btsmp.c` holds all of it to Appendix D's sample data.
 */

#include <stdbool.h>
#include <stdint.h>

#define SMP_KEY_BYTES 32u       /* a private key, a coordinate, a DHKey */

/* Makes `priv`, 32 random bytes, a valid private key in place, and writes
 * its public key, X then Y. */
void smp_public_key(uint8_t priv[32], uint8_t pub[64]);

/* The DHKey of `priv` and a peer's public key. False when the peer's key
 * is not a point on the curve. */
bool smp_dhkey(const uint8_t priv[32], const uint8_t peer[64],
               uint8_t dhkey[32]);

/* f4, a confirm value: AES-CMAC with key `x` over U, V and Z. */
void smp_f4(const uint8_t u[32], const uint8_t v[32], const uint8_t x[16],
            uint8_t z, uint8_t out[16]);

/* f5, the MacKey and the LTK from the DHKey `w`, both nonces and both
 * addresses (the type byte first). */
void smp_f5(const uint8_t w[32], const uint8_t n1[16], const uint8_t n2[16],
            const uint8_t a1[7], const uint8_t a2[7], uint8_t mackey[16],
            uint8_t ltk[16]);

/* f6, a DHKey check: AES-CMAC with the MacKey `w` over both nonces, `r`,
 * the IO capabilities and both addresses. */
void smp_f6(const uint8_t w[16], const uint8_t n1[16], const uint8_t n2[16],
            const uint8_t r[16], const uint8_t io[3], const uint8_t a1[7],
            const uint8_t a2[7], uint8_t out[16]);

#endif

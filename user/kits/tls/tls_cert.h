/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A key and a certificate a server makes for itself (`docs/irc.md`, S1).
 */

#ifndef KOSMOS_TLS_CERT_H
#define KOSMOS_TLS_CERT_H

#include <stddef.h>
#include <stdint.h>

#define TLS_KEY_BYTES  32       /* a P-256 private key */
#define TLS_CERT_MAX  1024
#define TLS_NAME_MAX    64      /* X.509's own limit for a common name */

/* Makes a P-256 key from 32 random bytes. Returns 0, or -1 if it failed. */
int tls_cert_key(unsigned char key[TLS_KEY_BYTES], const unsigned char seed[32]);

/*
 * Writes a self-signed certificate in DER for `key`, naming `name`, good
 * from `from` to `until` (seconds since 1970). `serial` is 16 random bytes.
 * Returns its length, or 0 if the name or the dates will not do.
 */
size_t tls_cert_make(unsigned char out[TLS_CERT_MAX], const unsigned char key[TLS_KEY_BYTES],
                     const char *name, uint64_t from, uint64_t until,
                     const unsigned char serial[16]);

#endif

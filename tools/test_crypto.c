/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Crypto Kit's primitives against the vectors in their own
 * specifications (`user/kits/crypto/crypto.c`).
 *
 * **`crypto.c` said this test existed from the day it arrived, and it did
 * not.** Its opening comment named a `cryptotest` in `make test` on 5
 * September; nothing by that name was ever written, and the file sat in
 * every image with no caller and no check (`testing.md` 18.291). Written
 * when DES joined it for VNC, and it is the discipline that file asks for:
 * a cipher with a wrong counter keeps working and is not secure, so running
 * proves nothing and only the vectors do.
 *
 * Where each comes from, cut out of the RFC's text by a script rather than
 * retyped, and each also checked against an implementation that is not
 * this one - Python's `hashlib` and `hmac`, OpenSSL's ChaCha20, Poly1305
 * and DES - the day it was written:
 *
 *   SHA-256       FIPS 180-4's examples: "abc", the two-block message, a
 *                 million "a" fed in pieces of seven, and nothing at all
 *   HMAC-SHA-256  RFC 4231 test cases 1, 2 and 6 (a key longer than a block)
 *   ChaCha20      RFC 8439 2.4.2, the sunscreen text over two blocks
 *   Poly1305      RFC 8439 2.5.2
 *   X25519        RFC 7748 5.2's two, and 6.1's exchange between Alice and Bob
 *   DES           FIPS 46's worked example (key 133457799BBCDFF1), a VNC
 *                 challenge answered under "Kosmos" as OpenSSL answers it,
 *                 and 1,024 blocks under four keys, as OpenSSL ciphers them
 *
 * And what SMB 2/3 needs (`docs/sharing.md`, N1), the kit's and BearSSL's:
 *
 *   MD4           RFC 1320 A.5, all seven
 *   NTLM          MS-NLMP 4.2.2.1.2's NTOWFv1 and 4.2.4.1.1's NTOWFv2, and
 *                 the NT hash and NTOWFv2 of the sign-in in Microsoft's
 *                 "the anatomy of signing and cryptographic keys"
 *   HMAC-MD5      RFC 2202 cases 1 and 2 (BearSSL's)
 *   AES-CMAC      RFC 4493 section 4's four examples
 *   SP 800-108    that blog's SMB 3.0 and 3.1.1 key derivations, both
 *                 channels, and two blocks against the kit's own HMAC
 *   AES-128-CCM   RFC 3610 packet vector 1 (BearSSL's), on each AES
 *
 * And the one AES-CCM door, `crypto_aes_ccm_seal`/`_open` - SMB 3's sealing
 * and the keyring's file (`docs/keyring.md`, K1):
 *
 *   AES-CCM       every one of Wycheproof's 552 (`tools/vectors/wycheproof/`,
 *                 made a header by `tools/wycheproof2c.py`): each valid one
 *                 with a 16- or 32-byte key sealed to its ciphertext and tag
 *                 and opened back; each invalid one refused, with what it
 *                 decrypted zeroed; and each the door does not take - a
 *                 24-byte key, a nonce outside 7 to 13 bytes, a tag outside
 *                 4 to 16 or odd - refused by seal and open alike
 *
 * And the login's slow hash (`docs/login.md`, L1):
 *
 *   BLAKE2b       RFC 7693 appendix A ("abc"), and appendix E's self-test -
 *                 the hash of 48 hashes, keyed and not, of six lengths and
 *                 four sizes; seven more against Python's `hashlib`, which
 *                 is the reference implementation's code; each fed a byte at
 *                 a time as well; and the compression's lanes held to its
 *                 scalar reference on 2,000 random blocks
 *   Argon2        RFC 9106 5.1 to 5.3, Argon2d, Argon2i and Argon2id, each
 *                 tag and its pre-hashing digest, on the lanes and on the
 *                 scalar G alike; G's lanes held to the scalar G on random
 *                 blocks, writing and XORing, in place and not; and the
 *                 login's own shape, one lane, held lanes to scalar
 *   the secret    `crypto.secret()`'s buffer: UTF-8 characters added,
 *                 counted, taken back whole and zeroed
 */

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include <bearssl.h>

#include "crypto.h"
#include "aes_ccm_vectors.h"
#include "chacha20_poly1305_vectors.h"
#include "xchacha20_poly1305_vectors.h"
#include "blake2s_vectors.h"
#include "../user/kits/crypto/argon2.h"
#include "../user/kits/crypto/secret.h"

static int failures, checks;

static void same(const char *what, const uint8_t *got, const uint8_t *want,
                 size_t bytes)
{
    checks++;

    if (memcmp(got, want, bytes) != 0) {
        size_t i;

        failures++;
        printf("FAIL: %s\n  got  ", what);
        for (i = 0; i < bytes; i++) printf("%02x", got[i]);
        printf("\n  want ");
        for (i = 0; i < bytes; i++) printf("%02x", want[i]);
        printf("\n");
    }
}

static void unhex(const char *hex, uint8_t *out)
{
    while (hex[0] && hex[1]) {
        unsigned v;

        sscanf(hex, "%2x", &v);
        *out++ = (uint8_t)v;
        hex += 2;
    }
}

/*------------------------------------------------------------------------
 * The vectors, from the RFCs' own text.
 *----------------------------------------------------------------------*/

static const uint8_t chacha_key[32] = {
    0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b,
    0x0c, 0x0d, 0x0e, 0x0f, 0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17,
    0x18, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f,
};

static const uint8_t chacha_nonce[12] = {
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x4a, 0x00, 0x00, 0x00, 0x00,
};

static const uint8_t chacha_plain[114] = {
    0x4c, 0x61, 0x64, 0x69, 0x65, 0x73, 0x20, 0x61, 0x6e, 0x64, 0x20, 0x47,
    0x65, 0x6e, 0x74, 0x6c, 0x65, 0x6d, 0x65, 0x6e, 0x20, 0x6f, 0x66, 0x20,
    0x74, 0x68, 0x65, 0x20, 0x63, 0x6c, 0x61, 0x73, 0x73, 0x20, 0x6f, 0x66,
    0x20, 0x27, 0x39, 0x39, 0x3a, 0x20, 0x49, 0x66, 0x20, 0x49, 0x20, 0x63,
    0x6f, 0x75, 0x6c, 0x64, 0x20, 0x6f, 0x66, 0x66, 0x65, 0x72, 0x20, 0x79,
    0x6f, 0x75, 0x20, 0x6f, 0x6e, 0x6c, 0x79, 0x20, 0x6f, 0x6e, 0x65, 0x20,
    0x74, 0x69, 0x70, 0x20, 0x66, 0x6f, 0x72, 0x20, 0x74, 0x68, 0x65, 0x20,
    0x66, 0x75, 0x74, 0x75, 0x72, 0x65, 0x2c, 0x20, 0x73, 0x75, 0x6e, 0x73,
    0x63, 0x72, 0x65, 0x65, 0x6e, 0x20, 0x77, 0x6f, 0x75, 0x6c, 0x64, 0x20,
    0x62, 0x65, 0x20, 0x69, 0x74, 0x2e,
};

static const uint8_t chacha_cipher[114] = {
    0x6e, 0x2e, 0x35, 0x9a, 0x25, 0x68, 0xf9, 0x80, 0x41, 0xba, 0x07, 0x28,
    0xdd, 0x0d, 0x69, 0x81, 0xe9, 0x7e, 0x7a, 0xec, 0x1d, 0x43, 0x60, 0xc2,
    0x0a, 0x27, 0xaf, 0xcc, 0xfd, 0x9f, 0xae, 0x0b, 0xf9, 0x1b, 0x65, 0xc5,
    0x52, 0x47, 0x33, 0xab, 0x8f, 0x59, 0x3d, 0xab, 0xcd, 0x62, 0xb3, 0x57,
    0x16, 0x39, 0xd6, 0x24, 0xe6, 0x51, 0x52, 0xab, 0x8f, 0x53, 0x0c, 0x35,
    0x9f, 0x08, 0x61, 0xd8, 0x07, 0xca, 0x0d, 0xbf, 0x50, 0x0d, 0x6a, 0x61,
    0x56, 0xa3, 0x8e, 0x08, 0x8a, 0x22, 0xb6, 0x5e, 0x52, 0xbc, 0x51, 0x4d,
    0x16, 0xcc, 0xf8, 0x06, 0x81, 0x8c, 0xe9, 0x1a, 0xb7, 0x79, 0x37, 0x36,
    0x5a, 0xf9, 0x0b, 0xbf, 0x74, 0xa3, 0x5b, 0xe6, 0xb4, 0x0b, 0x8e, 0xed,
    0xf2, 0x78, 0x5e, 0x42, 0x87, 0x4d,
};

static const uint8_t poly_key[32] = {
    0x85, 0xd6, 0xbe, 0x78, 0x57, 0x55, 0x6d, 0x33, 0x7f, 0x44, 0x52, 0xfe,
    0x42, 0xd5, 0x06, 0xa8, 0x01, 0x03, 0x80, 0x8a, 0xfb, 0x0d, 0xb2, 0xfd,
    0x4a, 0xbf, 0xf6, 0xaf, 0x41, 0x49, 0xf5, 0x1b,
};

static const uint8_t poly_msg[34] = {
    0x43, 0x72, 0x79, 0x70, 0x74, 0x6f, 0x67, 0x72, 0x61, 0x70, 0x68, 0x69,
    0x63, 0x20, 0x46, 0x6f, 0x72, 0x75, 0x6d, 0x20, 0x52, 0x65, 0x73, 0x65,
    0x61, 0x72, 0x63, 0x68, 0x20, 0x47, 0x72, 0x6f, 0x75, 0x70,
};

static const uint8_t poly_tag[16] = {
    0xa8, 0x06, 0x1d, 0xc1, 0x30, 0x51, 0x36, 0xc6, 0xc2, 0x2b, 0x8b, 0xaf,
    0x0c, 0x01, 0x27, 0xa9,
};

static const uint8_t x_scalar0[32] = {
    0xa5, 0x46, 0xe3, 0x6b, 0xf0, 0x52, 0x7c, 0x9d, 0x3b, 0x16, 0x15, 0x4b,
    0x82, 0x46, 0x5e, 0xdd, 0x62, 0x14, 0x4c, 0x0a, 0xc1, 0xfc, 0x5a, 0x18,
    0x50, 0x6a, 0x22, 0x44, 0xba, 0x44, 0x9a, 0xc4,
};

static const uint8_t x_u0[32] = {
    0xe6, 0xdb, 0x68, 0x67, 0x58, 0x30, 0x30, 0xdb, 0x35, 0x94, 0xc1, 0xa4,
    0x24, 0xb1, 0x5f, 0x7c, 0x72, 0x66, 0x24, 0xec, 0x26, 0xb3, 0x35, 0x3b,
    0x10, 0xa9, 0x03, 0xa6, 0xd0, 0xab, 0x1c, 0x4c,
};

static const uint8_t x_out0[32] = {
    0xc3, 0xda, 0x55, 0x37, 0x9d, 0xe9, 0xc6, 0x90, 0x8e, 0x94, 0xea, 0x4d,
    0xf2, 0x8d, 0x08, 0x4f, 0x32, 0xec, 0xcf, 0x03, 0x49, 0x1c, 0x71, 0xf7,
    0x54, 0xb4, 0x07, 0x55, 0x77, 0xa2, 0x85, 0x52,
};

static const uint8_t x_scalar1[32] = {
    0x4b, 0x66, 0xe9, 0xd4, 0xd1, 0xb4, 0x67, 0x3c, 0x5a, 0xd2, 0x26, 0x91,
    0x95, 0x7d, 0x6a, 0xf5, 0xc1, 0x1b, 0x64, 0x21, 0xe0, 0xea, 0x01, 0xd4,
    0x2c, 0xa4, 0x16, 0x9e, 0x79, 0x18, 0xba, 0x0d,
};

static const uint8_t x_u1[32] = {
    0xe5, 0x21, 0x0f, 0x12, 0x78, 0x68, 0x11, 0xd3, 0xf4, 0xb7, 0x95, 0x9d,
    0x05, 0x38, 0xae, 0x2c, 0x31, 0xdb, 0xe7, 0x10, 0x6f, 0xc0, 0x3c, 0x3e,
    0xfc, 0x4c, 0xd5, 0x49, 0xc7, 0x15, 0xa4, 0x93,
};

static const uint8_t x_out1[32] = {
    0x95, 0xcb, 0xde, 0x94, 0x76, 0xe8, 0x90, 0x7d, 0x7a, 0xad, 0xe4, 0x5c,
    0xb4, 0xb8, 0x73, 0xf8, 0x8b, 0x59, 0x5a, 0x68, 0x79, 0x9f, 0xa1, 0x52,
    0xe6, 0xf8, 0xf7, 0x64, 0x7a, 0xac, 0x79, 0x57,
};

static const uint8_t alice_private[32] = {
    0x77, 0x07, 0x6d, 0x0a, 0x73, 0x18, 0xa5, 0x7d, 0x3c, 0x16, 0xc1, 0x72,
    0x51, 0xb2, 0x66, 0x45, 0xdf, 0x4c, 0x2f, 0x87, 0xeb, 0xc0, 0x99, 0x2a,
    0xb1, 0x77, 0xfb, 0xa5, 0x1d, 0xb9, 0x2c, 0x2a,
};

static const uint8_t alice_public[32] = {
    0x85, 0x20, 0xf0, 0x09, 0x89, 0x30, 0xa7, 0x54, 0x74, 0x8b, 0x7d, 0xdc,
    0xb4, 0x3e, 0xf7, 0x5a, 0x0d, 0xbf, 0x3a, 0x0d, 0x26, 0x38, 0x1a, 0xf4,
    0xeb, 0xa4, 0xa9, 0x8e, 0xaa, 0x9b, 0x4e, 0x6a,
};

static const uint8_t bob_private[32] = {
    0x5d, 0xab, 0x08, 0x7e, 0x62, 0x4a, 0x8a, 0x4b, 0x79, 0xe1, 0x7f, 0x8b,
    0x83, 0x80, 0x0e, 0xe6, 0x6f, 0x3b, 0xb1, 0x29, 0x26, 0x18, 0xb6, 0xfd,
    0x1c, 0x2f, 0x8b, 0x27, 0xff, 0x88, 0xe0, 0xeb,
};

static const uint8_t bob_public[32] = {
    0xde, 0x9e, 0xdb, 0x7d, 0x7b, 0x7d, 0xc1, 0xb4, 0xd3, 0x5b, 0x61, 0xc2,
    0xec, 0xe4, 0x35, 0x37, 0x3f, 0x83, 0x43, 0xc8, 0x5b, 0x78, 0x67, 0x4d,
    0xad, 0xfc, 0x7e, 0x14, 0x6f, 0x88, 0x2b, 0x4f,
};

static const uint8_t shared[32] = {
    0x4a, 0x5d, 0x9d, 0x5b, 0xa4, 0xce, 0x2d, 0xe1, 0x72, 0x8e, 0x3b, 0xf4,
    0x80, 0x35, 0x0f, 0x25, 0xe0, 0x7e, 0x21, 0xc9, 0x47, 0xd1, 0x9e, 0x33,
    0x76, 0xf0, 0x9b, 0x3c, 0x1e, 0x16, 0x17, 0x42,
};

static const uint8_t hmac1_key[20] = {
    0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b,
    0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b, 0x0b,
};

static const uint8_t hmac1_data[8] = {
    0x48, 0x69, 0x20, 0x54, 0x68, 0x65, 0x72, 0x65,
};

static const uint8_t hmac1_mac[32] = {
    0xb0, 0x34, 0x4c, 0x61, 0xd8, 0xdb, 0x38, 0x53, 0x5c, 0xa8, 0xaf, 0xce,
    0xaf, 0x0b, 0xf1, 0x2b, 0x88, 0x1d, 0xc2, 0x00, 0xc9, 0x83, 0x3d, 0xa7,
    0x26, 0xe9, 0x37, 0x6c, 0x2e, 0x32, 0xcf, 0xf7,
};

static const uint8_t hmac2_key[4] = {
    0x4a, 0x65, 0x66, 0x65,
};

static const uint8_t hmac2_data[28] = {
    0x77, 0x68, 0x61, 0x74, 0x20, 0x64, 0x6f, 0x20, 0x79, 0x61, 0x20, 0x77,
    0x61, 0x6e, 0x74, 0x20, 0x66, 0x6f, 0x72, 0x20, 0x6e, 0x6f, 0x74, 0x68,
    0x69, 0x6e, 0x67, 0x3f,
};

static const uint8_t hmac2_mac[32] = {
    0x5b, 0xdc, 0xc1, 0x46, 0xbf, 0x60, 0x75, 0x4e, 0x6a, 0x04, 0x24, 0x26,
    0x08, 0x95, 0x75, 0xc7, 0x5a, 0x00, 0x3f, 0x08, 0x9d, 0x27, 0x39, 0x83,
    0x9d, 0xec, 0x58, 0xb9, 0x64, 0xec, 0x38, 0x43,
};

static const uint8_t hmac6_key[131] = {
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
    0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa,
};

static const uint8_t hmac6_data[54] = {
    0x54, 0x65, 0x73, 0x74, 0x20, 0x55, 0x73, 0x69, 0x6e, 0x67, 0x20, 0x4c,
    0x61, 0x72, 0x67, 0x65, 0x72, 0x20, 0x54, 0x68, 0x61, 0x6e, 0x20, 0x42,
    0x6c, 0x6f, 0x63, 0x6b, 0x2d, 0x53, 0x69, 0x7a, 0x65, 0x20, 0x4b, 0x65,
    0x79, 0x20, 0x2d, 0x20, 0x48, 0x61, 0x73, 0x68, 0x20, 0x4b, 0x65, 0x79,
    0x20, 0x46, 0x69, 0x72, 0x73, 0x74,
};

static const uint8_t hmac6_mac[32] = {
    0x60, 0xe4, 0x31, 0x59, 0x1e, 0xe0, 0xb6, 0x7f, 0x0d, 0x8a, 0x26, 0xaa,
    0xcb, 0xf5, 0xb7, 0x7f, 0x8e, 0x0b, 0xc6, 0x21, 0x37, 0x28, 0xc5, 0x14,
    0x05, 0x46, 0x04, 0x0f, 0x0e, 0xe3, 0x7f, 0x54,
};

/*------------------------------------------------------------------------
 * The checks.
 *----------------------------------------------------------------------*/

static void check_sha256(void)
{
    static const struct { const char *text, *digest; } fips[] = {
        { "abc",
          "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
        { "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
          "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1" },
        { "",
          "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" },
    };
    uint8_t got[32], want[32];
    struct sha256 s;
    static uint8_t chunk[7];
    unsigned i, fed;

    for (i = 0; i < sizeof(fips) / sizeof(fips[0]); i++) {
        sha256(fips[i].text, strlen(fips[i].text), got);
        unhex(fips[i].digest, want);
        same(fips[i].text[0] ? fips[i].text : "sha256 of nothing", got, want, 32);
    }

    /* A million "a", seven bytes at a time: every way a piece can straddle
     * a 64-byte block is taken somewhere along it. */
    memset(chunk, 'a', sizeof(chunk));
    sha256_init(&s);

    for (fed = 0; fed + 7 <= 1000000; fed += 7) {
        sha256_update(&s, chunk, 7);
    }

    sha256_update(&s, chunk, 1000000 - fed);
    sha256_final(&s, got);
    unhex("cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0", want);
    same("sha256 of a million a, in pieces of seven", got, want, 32);
}

static void check_hmac(void)
{
    uint8_t got[32];

    hmac_sha256(hmac1_key, sizeof(hmac1_key), hmac1_data, sizeof(hmac1_data), got);
    same("hmac-sha256, RFC 4231 case 1", got, hmac1_mac, 32);
    hmac_sha256(hmac2_key, sizeof(hmac2_key), hmac2_data, sizeof(hmac2_data), got);
    same("hmac-sha256, RFC 4231 case 2", got, hmac2_mac, 32);
    hmac_sha256(hmac6_key, sizeof(hmac6_key), hmac6_data, sizeof(hmac6_data), got);
    same("hmac-sha256, RFC 4231 case 6 (a key longer than a block)", got, hmac6_mac, 32);
}

static void check_chacha_poly(void)
{
    uint8_t got[sizeof(chacha_plain)];
    uint8_t tag[16];

    chacha20(chacha_key, 1, chacha_nonce, chacha_plain, got, sizeof(chacha_plain));
    same("chacha20, RFC 8439 2.4.2", got, chacha_cipher, sizeof(chacha_cipher));

    poly1305(poly_key, poly_msg, sizeof(poly_msg), tag);
    same("poly1305, RFC 8439 2.5.2", tag, poly_tag, 16);
}

static void check_x25519(void)
{
    uint8_t got[32];

    x25519(got, x_scalar0, x_u0);
    same("x25519, RFC 7748 5.2 first", got, x_out0, 32);
    x25519(got, x_scalar1, x_u1);
    same("x25519, RFC 7748 5.2 second", got, x_out1, 32);

    x25519_base(got, alice_private);
    same("x25519 base, Alice's public key (RFC 7748 6.1)", got, alice_public, 32);
    x25519_base(got, bob_private);
    same("x25519 base, Bob's public key", got, bob_public, 32);
    x25519(got, alice_private, bob_public);
    same("x25519, the secret as Alice has it", got, shared, 32);
    x25519(got, bob_private, alice_public);
    same("x25519, the secret as Bob has it", got, shared, 32);
}

static void check_des(void)
{
    static const uint8_t key[8] = { 0x13, 0x34, 0x57, 0x79, 0x9b, 0xbc, 0xdf, 0xf1 };
    static const uint8_t plain[8] = { 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef };
    static const uint8_t cipher[8] = { 0x85, 0xe8, 0x13, 0x54, 0x0f, 0x0a, 0xb4, 0x05 };
    /* "Kosmos", each byte's bits reversed as VNC reverses them. */
    static const uint8_t vnc_key[8] = { 0xd2, 0xf6, 0xce, 0xb6, 0xf6, 0xce, 0x00, 0x00 };
    static const uint8_t vnc_answer[16] = {
        0x1f, 0x7e, 0xba, 0x60, 0xf2, 0x20, 0xa3, 0x11,
        0x43, 0x99, 0xf8, 0x6f, 0x38, 0xd2, 0xf6, 0xc1,
    };
    uint8_t got[16], challenge[16];
    unsigned i;

    des_encrypt(key, plain, got);
    same("des, FIPS 46's example", got, cipher, 8);

    for (i = 0; i < 16; i++) challenge[i] = (uint8_t)i;

    des_encrypt(vnc_key, challenge, got);
    des_encrypt(vnc_key, challenge + 8, got + 8);
    same("des, a VNC challenge answered under \"Kosmos\"", got, vnc_answer, 16);

    /*
     * **And every entry of every table.** The two above use a sliver of
     * the S-boxes - an entry is read only when its six bits come round -
     * and a wrong digit in one passed both of them. Four keys, 256 blocks
     * each, and the SHA-256 of all 8 KB of what came out, as OpenSSL's DES
     * gives it: some sixteen thousand lookups a box, so no entry is missed,
     * and a key schedule that is wrong for one key of four shows too.
     */
    {
        struct sha256 all;
        uint8_t k[8], b[8], c[8], digest[32], want[32];
        unsigned n, j;

        sha256_init(&all);

        for (n = 0; n < 4; n++) {
            for (j = 0; j < 8; j++) k[j] = (uint8_t)(n * 37 + j * 11 + 1);

            for (j = 0; j < 256; j++) {
                uint64_t v = (uint64_t)j * 0x9E3779B97F4A7C15ull + n;
                unsigned at;

                for (at = 0; at < 8; at++) b[at] = (uint8_t)(v >> (56 - 8 * at));

                des_encrypt(k, b, c);
                sha256_update(&all, c, 8);
            }
        }

        sha256_final(&all, digest);
        unhex("a3d4b10928dddc341e31b06db3c2907f8408c5d93467f08124b88d049b01afd8", want);
        same("des, four keys by 256 blocks, as OpenSSL ciphers them", digest, want, 32);
    }
}

/*
 * The generator: from a seed of 0..31, 64 bytes and then 16, as OpenSSL's
 * ChaCha20 keystream has them - the first request is keystream bytes 32 to
 * 96 under the seed, and the second, bytes 32 to 48 under the key the first
 * left, which was that keystream's first 32.
 */
static void check_drbg(void)
{
    uint8_t seed[32], got[64], want[64];
    struct drbg d;
    unsigned i;

    for (i = 0; i < 32; i++) seed[i] = (uint8_t)i;

    drbg_seed(&d, seed);
    drbg_generate(&d, got, 64);
    unhex("2b23cce7a26023ab3f0eef693ac87f64258235eab1f7a32dc22762a0485b410c"
          "18b84231ade6a6d113615c61af434e27f8b1f3f5e1ad5b5cecf8fc122a35755c", want);
    same("the generator's first 64 bytes, as OpenSSL's keystream", got, want, 64);

    drbg_generate(&d, got, 16);
    unhex("2d41a59c90e41a8e7a4dccaa1c460699", want);
    same("its next 16, under the key the first left", got, want, 16);
}

/*------------------------------------------------------------------------
 * What SMB 2/3 needs (`docs/sharing.md`, N1): MD4, AES-CMAC and the
 * SP 800-108 KDF written in the kit, and the BearSSL pieces SMB's sign-in
 * and sealing stand on, composed as SMB composes them. Each vector below
 * was cut out of its source's text by a script, not retyped.
 *----------------------------------------------------------------------*/

static void hmac_md5(const void *key, size_t key_bytes,
                     const void *data, size_t bytes, uint8_t out[16])
{
    br_hmac_key_context kc;
    br_hmac_context hc;

    br_hmac_key_init(&kc, &br_md5_vtable, key, key_bytes);
    br_hmac_init(&hc, &kc, 0);
    br_hmac_update(&hc, data, bytes);
    br_hmac_out(&hc, out);
}

/* ASCII to UTF-16LE, as NTLM wants every string it hashes. */
static size_t utf16(const char *s, uint8_t *out)
{
    size_t n = 0;

    while (*s) {
        out[n++] = (uint8_t)*s++;
        out[n++] = 0;
    }
    return n;
}

/* RFC 1320 A.5, all seven. */
static void check_md4(void)
{
    static const char *const in[7] = {
        "", "a", "abc", "message digest", "abcdefghijklmnopqrstuvwxyz",
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789",
        ("1234567890123456789012345678901234567890"
         "1234567890123456789012345678901234567890"),
    };
    static const char *const want_hex[7] = {
        "31d6cfe0d16ae931b73c59d7e0c089c0",
        "bde52cb31de33e46245e05fbdbd6fb24",
        "a448017aaf21d8525fc10ae87aa6729d",
        "d9130a8164549fe818874806e1c7014b",
        "d79e1c308aa5bbcdeea8ed63df412da9",
        "043f8582f241db351ce627e153e7f0e4",
        "e33b4ddc9c38f2199c3e7b164fcc0536",
    };
    uint8_t got[16], want[16];
    char what[64];
    unsigned i;

    for (i = 0; i < 7; i++) {
        crypto_md4(in[i], strlen(in[i]), got);
        unhex(want_hex[i], want);
        snprintf(what, sizeof what, "md4, RFC 1320 A.5 vector %u", i + 1);
        same(what, got, want, 16);
    }
}

/*
 * NTLM's sign-in, as far as it is this kit's: the NT hash is MD4 of the
 * password in UTF-16 (NTOWFv1), and NTOWFv2 is HMAC-MD5 under it of the
 * user's name upper-cased and the domain, in UTF-16 - MD4 written here,
 * HMAC and MD5 BearSSL's. The rest of NTLMv2 is libsmb2's.
 *
 *   MS-NLMP 4.2.2.1.2 and 4.2.4.1.1, user "User", domain "Domain",
 *   password "Password":
 *     NTOWFv1 a4 f4 9c 40 65 10 bd ca b6 82 4e e7 c3 0f d8 52
 *     NTOWFv2 0c 86 8a 40 3b fd 7a 93 a3 00 1e f2 2e f0 2e 3f
 *   Microsoft's Open Specifications blog, "SMB 2 and SMB 3 security in
 *   Windows 10: the anatomy of signing and cryptographic keys", the NTLMv2
 *   SessionKey example: "Password01!", ADMINISTRATOR, SUT311:
 *     NtHash 7C4FE5EADA682714A036E39378362BAB
 *     NTOWFv2 AEE3959B44A815F1EB28C9511B4F533B
 */
static void check_ntlm(void)
{
    uint8_t pass[64], who[64], nt[16], got[16], want[16];
    size_t p, w;

    p = utf16("Password", pass);
    crypto_md4(pass, p, nt);
    unhex("a4f49c406510bdcab6824ee7c30fd852", want);
    same("NTOWFv1, MS-NLMP 4.2.2.1.2", nt, want, 16);

    w = utf16("USERDomain", who);
    hmac_md5(nt, 16, who, w, got);
    unhex("0c868a403bfd7a93a3001ef22ef02e3f", want);
    same("NTOWFv2, MS-NLMP 4.2.4.1.1 (MD4, then BearSSL's HMAC-MD5)", got, want, 16);

    p = utf16("Password01!", pass);
    crypto_md4(pass, p, nt);
    unhex("7C4FE5EADA682714A036E39378362BAB", want);
    same("the NT hash of Microsoft's SMB 3.1.1 sign-in", nt, want, 16);

    w = utf16("ADMINISTRATORSUT311", who);
    hmac_md5(nt, 16, who, w, got);
    unhex("AEE3959B44A815F1EB28C9511B4F533B", want);
    same("its NTOWFv2", got, want, 16);
}

/* RFC 2202's first two, so a broken HMAC-MD5 is named as that rather than
 * as NTLM. */
static void check_hmac_md5(void)
{
    uint8_t key[16], got[16], want[16];

    memset(key, 0x0b, 16);
    hmac_md5(key, 16, "Hi There", 8, got);
    unhex("9294727a3638bb1c13f48ef8158bfc9d", want);
    same("hmac-md5 (BearSSL's), RFC 2202 case 1", got, want, 16);

    hmac_md5("Jefe", 4, "what do ya want for nothing?", 28, got);
    unhex("750c783e6ab0b503eaa86e310a5db738", want);
    same("hmac-md5 (BearSSL's), RFC 2202 case 2", got, want, 16);
}

/* RFC 4493 4, all four: an empty message, one whole block, a partial last
 * block, and four whole blocks. The subkeys are not exposed, so a wrong K1
 * fails examples 2 and 4 and a wrong K2 fails 1 and 3. */
static void check_cmac(void)
{
    static const char msg_hex[] =
        "6bc1bee22e409f96e93d7e117393172a"
        "ae2d8a571e03ac9c9eb76fac45af8e51"
        "30c81c46a35ce411e5fbc1191a0a52ef"
        "f69f2445df4f9b17ad2b417be66c3710";
    static const struct { size_t len; const char *mac; } ex[4] = {
        {  0, "bb1d6929e95937287fa37d129b756746" },
        { 16, "070a16b46b4d4144f79bdd9dd04a287c" },
        { 40, "dfa66747de9ae63030ca32611497c827" },
        { 64, "51f0bebf7e3b9d92fc49741779363cfe" },
    };
    uint8_t key[16], msg[64], got[16], want[16];
    char what[64];
    unsigned i;

    unhex("2b7e151628aed2a6abf7158809cf4f3c", key);
    unhex(msg_hex, msg);

    for (i = 0; i < 4; i++) {
        crypto_aes_cmac(key, 16, msg, ex[i].len, got);
        unhex(ex[i].mac, want);
        snprintf(what, sizeof what, "aes-cmac, RFC 4493 example %u (len %u)",
                 i + 1, (unsigned)ex[i].len);
        same(what, got, want, 16);
    }

    /*
     * And in pieces (step N4), as an SMB reply arrives: each example cut at
     * every place it can be cut in two, and the longest also fed a byte at
     * a time and in pieces of 15, 16 and 17 - the boundaries where holding
     * back the block that may be last is right or wrong.
     */
    for (i = 0; i < 4; i++) {
        size_t cut;
        int wrong = 0;

        unhex(ex[i].mac, want);

        for (cut = 0; cut <= ex[i].len; cut++) {
            struct crypto_cmac c;

            crypto_cmac_init(&c, key, 16);
            crypto_cmac_update(&c, msg, cut);
            crypto_cmac_update(&c, msg + cut, ex[i].len - cut);
            crypto_cmac_final(&c, got);
            wrong += memcmp(got, want, 16) != 0;
        }

        checks++;
        if (wrong) {
            failures++;
            printf("FAIL: aes-cmac in two pieces, RFC 4493 example %u: %d of "
                   "%u cuts wrong\n", i + 1, wrong, (unsigned)ex[i].len + 1);
        }
    }

    {
        static const size_t steps[] = { 1, 15, 16, 17 };

        unhex(ex[3].mac, want);

        for (i = 0; i < 4; i++) {
            struct crypto_cmac c;
            size_t at;

            crypto_cmac_init(&c, key, 16);
            for (at = 0; at < 64; at += steps[i])
                crypto_cmac_update(&c, msg + at, 64 - at < steps[i] ? 64 - at : steps[i]);
            crypto_cmac_final(&c, got);
            snprintf(what, sizeof what, "aes-cmac in pieces of %u, RFC 4493 example 4",
                     (unsigned)steps[i]);
            same(what, got, want, 16);
        }
    }
}

/*
 * SMB 3's keys, from Microsoft's Open Specifications blog, "SMB 2 and SMB 3
 * security in Windows 10: the anatomy of signing and cryptographic keys",
 * Appendix: Key derivation examples - both channels of each, so two
 * session keys under each set of labels. Labels and contexts as MS-SMB2
 * 3.2.5.3.1 gives them, terminating NULs included.
 *
 *   3.0, first channel, SessionKey 0x7CD451825D0450D235424E44BA6E78CC:
 *     SigningKey     0x0B7E9C5CAC36C0F6EA9AB275298CEDCE
 *     EncryptionKey  0xFAD27796665B313EBB578F388632B4F7
 *     DecryptionKey  0xB0F0427F7CEB416D1D9DCC0CD4F99447
 *     ApplicationKey 0xBB23A4575AA26C721AF525AF15A87B4F
 *   3.0, second channel, SessionKey 0x4E01A2B313BCF660CC250BEF021AEDE6:
 *     SigningKey     0xBA1A17DBBFEC349BCA105563D598952F
 *   3.1.1, first channel, SessionKey 0x270E1BA896585EEB7AF3472D3B4C75A7,
 *   preauthIntegrityHashValue 0DD13628...BCE3C6C01:
 *     SigningKey     0x73FE7A9A77BEF0BDE49C650D8CCB5F76
 *     EncryptionKey  0x629BCBC54422A0F572B97F45989B6073
 *     DecryptionKey  0xE2AF0DCEFAC68DA71A0DFBD0D1350D74
 *     ApplicationKey 0x6D7AD7954E9EC61E907B4D473DC178FF
 *   3.1.1, second channel, SessionKey 0x84B9DBB730116A8FA6E9889555C265F9,
 *   preauthIntegrityHashValue EA3BF912...389026F6C:
 *     SigningKey     0xC962BCA1A9DD1697B030644199705431
 *
 * "EncryptionKey" there is the client's: the 3.0 one is "ServerIn " and
 * the 3.1.1 one "SMBC2SCipherKey".
 */
static void kdf_check(const char *what, const char *session_hex,
                      const char *label, size_t label_bytes,
                      const void *context, size_t context_bytes,
                      const char *want_hex)
{
    uint8_t ki[16], got[16], want[16];

    unhex(session_hex, ki);
    unhex(want_hex, want);
    crypto_kdf_ctr_hmac_sha256(ki, 16, label, label_bytes,
                               context, context_bytes, got, 16);
    same(what, got, want, 16);
}

#define LIT(s) s, sizeof(s)            /* the bytes and the NUL */

static void check_kdf(void)
{
    static const char s30a[] = "7CD451825D0450D235424E44BA6E78CC";
    static const char s30b[] = "4E01A2B313BCF660CC250BEF021AEDE6";
    static const char s311a[] = "270E1BA896585EEB7AF3472D3B4C75A7";
    static const char s311b[] = "84B9DBB730116A8FA6E9889555C265F9";
    uint8_t ha[64], hb[64], big[48];

    unhex("0DD13628CC3ED218EF9DF9772D436D0887AB9814BFAE63A80AA845F36909DB79"
          "28622DDDAD522D9751640A459762C5A9D6BB084CBB3CE6BDADEF5D5BCE3C6C01", ha);
    unhex("EA3BF912B11CBFEC5B1889E8209614218687F82FA5294521AD3063425E49E88A"
          "10BD022124CE25123BC9111F52D9566BA88BF46344E6063DC5E3FF0389026F6C", hb);

    kdf_check("smb 3.0 SigningKey", s30a, LIT("SMB2AESCMAC"), LIT("SmbSign"),
              "0B7E9C5CAC36C0F6EA9AB275298CEDCE");
    kdf_check("smb 3.0 EncryptionKey (client)", s30a, LIT("SMB2AESCCM"),
              LIT("ServerIn "), "FAD27796665B313EBB578F388632B4F7");
    kdf_check("smb 3.0 DecryptionKey (client)", s30a, LIT("SMB2AESCCM"),
              LIT("ServerOut"), "B0F0427F7CEB416D1D9DCC0CD4F99447");
    kdf_check("smb 3.0 ApplicationKey", s30a, LIT("SMB2APP"), LIT("SmbRpc"),
              "BB23A4575AA26C721AF525AF15A87B4F");
    kdf_check("smb 3.0 SigningKey, second channel", s30b, LIT("SMB2AESCMAC"),
              LIT("SmbSign"), "BA1A17DBBFEC349BCA105563D598952F");

    kdf_check("smb 3.1.1 SigningKey", s311a, LIT("SMBSigningKey"), ha, 64,
              "73FE7A9A77BEF0BDE49C650D8CCB5F76");
    kdf_check("smb 3.1.1 EncryptionKey (client)", s311a, LIT("SMBC2SCipherKey"),
              ha, 64, "629BCBC54422A0F572B97F45989B6073");
    kdf_check("smb 3.1.1 DecryptionKey (client)", s311a, LIT("SMBS2CCipherKey"),
              ha, 64, "E2AF0DCEFAC68DA71A0DFBD0D1350D74");
    kdf_check("smb 3.1.1 ApplicationKey", s311a, LIT("SMBAppKey"), ha, 64,
              "6D7AD7954E9EC61E907B4D473DC178FF");
    kdf_check("smb 3.1.1 SigningKey, second channel", s311b, LIT("SMBSigningKey"),
              hb, 64, "C962BCA1A9DD1697B030644199705431");

    /*
     * More than one block, which no SMB vector asks for: 48 bytes are
     * HMAC(Ki, [1] || Label || 0 || Context || [384]) and the first 16 of
     * the same with [2] - held to the kit's own HMAC-SHA256 in `crypto.c`,
     * which is not BearSSL's, so neither can agree with a mistake of the
     * other's.
     */
    {
        static const uint8_t tail[] = "SMB2AESCMAC\0\0SmbSign\0\0\0\x01\x80";
        uint8_t ki[16], in[4 + sizeof(tail) - 1], want[64];

        unhex(s30a, ki);
        crypto_kdf_ctr_hmac_sha256(ki, 16, LIT("SMB2AESCMAC"), LIT("SmbSign"), big, 48);

        memcpy(in + 4, tail, sizeof(tail) - 1);
        in[0] = in[1] = in[2] = 0;
        in[3] = 1;
        hmac_sha256(ki, 16, in, sizeof in, want);
        in[3] = 2;
        hmac_sha256(ki, 16, in, sizeof in, want + 32);
        same("the KDF over two blocks, L = 384, against the kit's own HMAC",
             big, want, 48);
    }
}

/*
 * AES-128-CCM, BearSSL's, over the kit's choice of AES: RFC 3610's packet
 * vector 1 (13-byte nonce, 8 bytes of header, an 8-byte tag), sealed,
 * opened, and refused with one bit of it changed - through `aes_ct64`,
 * and through AES-NI as well where the processor has it.
 */
static void ccm_with(const char *name, const br_block_ctrcbc_class *vt)
{
    br_aes_gen_ctrcbc_keys aes;
    br_ccm_context cc;
    uint8_t key[16], nonce[13], packet[31], want[39], tag[8];
    char what[96];
    int bad;

    unhex("C0C1C2C3C4C5C6C7C8C9CACBCCCDCECF", key);
    unhex("00000003020100A0A1A2A3A4A5", nonce);
    unhex("000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E", packet);
    unhex("0001020304050607588C979A61C663D2F066D0C2C0F989806D5F6B61DAC38417"
          "E8D12CFDF926E0", want);

    vt->init(&aes.vtable, key, 16);
    br_ccm_init(&cc, &aes.vtable);
    br_ccm_reset(&cc, nonce, 13, 8, 23, 8);
    br_ccm_aad_inject(&cc, packet, 8);
    br_ccm_flip(&cc);
    br_ccm_run(&cc, 1, packet + 8, 23);
    br_ccm_get_tag(&cc, tag);
    snprintf(what, sizeof what, "aes-128-ccm sealed, RFC 3610 vector 1 (%s)", name);
    same(what, packet + 8, want + 8, 23);
    snprintf(what, sizeof what, "aes-128-ccm tag, RFC 3610 vector 1 (%s)", name);
    same(what, tag, want + 31, 8);

    br_ccm_reset(&cc, nonce, 13, 8, 23, 8);
    br_ccm_aad_inject(&cc, want, 8);
    br_ccm_flip(&cc);
    br_ccm_run(&cc, 0, packet + 8, 23);
    checks++;
    if (!br_ccm_check_tag(&cc, want + 31)) {
        failures++;
        printf("FAIL: aes-128-ccm refused its own vector (%s)\n", name);
    }
    unhex("000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E", want);
    snprintf(what, sizeof what, "aes-128-ccm opened (%s)", name);
    same(what, packet + 8, want + 8, 23);

    /* One bit of the header changed: the tag must not check. */
    unhex("0001020304050607588C979A61C663D2F066D0C2C0F989806D5F6B61DAC38417"
          "E8D12CFDF926E0", want);
    want[3] ^= 0x10;
    br_ccm_reset(&cc, nonce, 13, 8, 23, 8);
    br_ccm_aad_inject(&cc, want, 8);
    br_ccm_flip(&cc);
    br_ccm_run(&cc, 0, want + 8, 23);
    bad = br_ccm_check_tag(&cc, want + 31);
    checks++;
    if (bad) {
        failures++;
        printf("FAIL: aes-128-ccm accepted a changed header (%s)\n", name);
    }
}

/*
 * The door, against Wycheproof. What decides which question a vector is
 * asked is written here rather than in the generator: whether the door
 * takes its sizes at all.
 */
static int ccm_takes(const struct aead_vector *v)
{
    return (v->key_bytes == 16 || v->key_bytes == 32)
        && v->nonce_bytes >= 7 && v->nonce_bytes <= 13
        && v->tag_bytes >= 4 && v->tag_bytes <= 16 && v->tag_bytes % 2 == 0;
}

static int ccm_sealed_256, ccm_refused, ccm_outside;

static void check_ccm_door(void)
{
    static uint8_t data[4096], tag[16];
    size_t i;

    for (i = 0; i < sizeof aes_ccm_vectors / sizeof aes_ccm_vectors[0]; i++) {
        const struct aead_vector *v = &aes_ccm_vectors[i];
        char what[96];
        size_t bytes = v->msg_bytes > v->ct_bytes ? v->msg_bytes : v->ct_bytes;
        int sealed, opened;

        if (bytes > sizeof data) {
            checks++, failures++;
            printf("FAIL: aes-ccm vector %d is longer than the test's buffer\n", v->id);
            continue;
        }

        if (!ccm_takes(v)) {
            /* Outside the door: refused both ways, and nothing written. */
            memset(data, 0xa5, sizeof data);
            sealed = crypto_aes_ccm_seal(v->key, v->key_bytes, v->nonce, v->nonce_bytes,
                                         v->aad, v->aad_bytes, data, v->msg_bytes,
                                         tag, v->tag_bytes);
            opened = crypto_aes_ccm_open(v->key, v->key_bytes, v->nonce, v->nonce_bytes,
                                         v->aad, v->aad_bytes, data, v->ct_bytes,
                                         v->tag, v->tag_bytes);
            checks++;
            if (sealed != -1 || opened != -1 || data[0] != 0xa5) {
                failures++;
                printf("FAIL: aes-ccm vector %d (key %zu, nonce %zu, tag %zu) was "
                       "taken by a door that does not take its sizes\n", v->id,
                       v->key_bytes, v->nonce_bytes, v->tag_bytes);
            }
            ccm_outside++;
            continue;
        }

        if (v->valid) {
            memcpy(data, v->msg, v->msg_bytes);
            sealed = crypto_aes_ccm_seal(v->key, v->key_bytes, v->nonce, v->nonce_bytes,
                                         v->aad, v->aad_bytes, data, v->msg_bytes,
                                         tag, v->tag_bytes);
            checks++;
            if (sealed != 0) {
                failures++;
                printf("FAIL: aes-ccm vector %d refused by seal\n", v->id);
            }
            snprintf(what, sizeof what, "aes-ccm sealed, Wycheproof %d", v->id);
            same(what, data, v->ct, v->ct_bytes);
            snprintf(what, sizeof what, "aes-ccm tag, Wycheproof %d", v->id);
            same(what, tag, v->tag, v->tag_bytes);
            ccm_sealed_256 += v->key_bytes == 32;
        }

        memcpy(data, v->ct, v->ct_bytes);
        opened = crypto_aes_ccm_open(v->key, v->key_bytes, v->nonce, v->nonce_bytes,
                                     v->aad, v->aad_bytes, data, v->ct_bytes,
                                     v->tag, v->tag_bytes);
        checks++;

        if (v->valid) {
            if (opened != 0) {
                failures++;
                printf("FAIL: aes-ccm vector %d refused by open\n", v->id);
            }
            snprintf(what, sizeof what, "aes-ccm opened, Wycheproof %d", v->id);
            same(what, data, v->msg, v->msg_bytes);
        } else {
            size_t j, left = 0;

            for (j = 0; j < v->ct_bytes; j++)
                left |= data[j];

            if (opened != -1 || left != 0) {
                failures++;
                printf("FAIL: aes-ccm vector %d, which must be refused, was %s\n",
                       v->id, opened != -1 ? "opened" : "refused with its bytes left");
            }
            ccm_refused++;
        }
    }
}

/*
 * ChaCha20's four-wide path (`docs/vpn.md` V2) against the scalar block
 * it replaces: every length either side of 256, where the vector path
 * starts and ends, a full packet and more; counters that wrap past 2^32
 * inside a group of four; in place and not.
 */
static void check_chacha_lanes(void)
{
    static const size_t lengths[] = {0, 1, 63, 64, 65, 255, 256, 257, 511, 512, 513,
                                     767, 1023, 1024, 1420, 1500, 4096};
    static const uint32_t counters[] = {0, 1, 0xfffffffdu, 0xffffffffu};
    static uint8_t in[4096], got[4096], want[4096], block[64];
    uint8_t key[32], nonce[12];
    size_t l, c, i;
    char what[96];

    for (i = 0; i < sizeof in; i++) in[i] = (uint8_t)(i * 31 + 7);
    for (i = 0; i < 32; i++) key[i] = (uint8_t)(i * 3 + 1);
    for (i = 0; i < 12; i++) nonce[i] = (uint8_t)(0xa0 + i);

    for (l = 0; l < sizeof lengths / sizeof lengths[0]; l++) {
        for (c = 0; c < sizeof counters / sizeof counters[0]; c++) {
            size_t n = lengths[l], at;
            uint32_t ctr = counters[c];

            for (at = 0; at < n; at += 64, ctr++) {
                chacha20_block(key, ctr, nonce, block);
                for (i = 0; i < 64 && at + i < n; i++) want[at + i] = in[at + i] ^ block[i];
            }

            chacha20(key, counters[c], nonce, in, got, n);
            snprintf(what, sizeof what, "chacha20 four-wide, %zu bytes from counter %08x",
                     n, counters[c]);
            same(what, got, want, n);

            memcpy(got, in, n);
            chacha20(key, counters[c], nonce, got, got, n);
            snprintf(what, sizeof what, "chacha20 four-wide in place, %zu bytes from %08x",
                     n, counters[c]);
            same(what, got, want, n);
        }
    }
}

/*
 * WireGuard's AEADs (`docs/vpn.md` V1), against Wycheproof: ChaCha20-
 * Poly1305 with its 12-byte nonce, and XChaCha20-Poly1305 with its 24.
 * A valid vector is sealed in place and must give Wycheproof's ciphertext
 * and tag, then opened in place and give the message back; an invalid one
 * - a changed tag, ciphertext or aad - must be refused with not a byte of
 * the buffer written. Vectors whose nonce is another length are outside
 * the door: the nonce is an array of the type's size, so there is no call
 * that could pass one, and they are counted rather than asked.
 */
static int aead_sealed, aead_refused, aead_outside;

static void aead_door(const char *name, const struct aead_vector *vs, size_t count,
                      size_t nonce_bytes,
                      void (*seal)(const uint8_t *, const uint8_t *, const void *, size_t,
                                   const void *, uint8_t *, size_t, uint8_t *),
                      int (*open)(const uint8_t *, const uint8_t *, const void *, size_t,
                                  const void *, uint8_t *, size_t, const uint8_t *))
{
    static uint8_t data[4096], copy[4096], tag[16];
    size_t i;

    for (i = 0; i < count; i++) {
        const struct aead_vector *v = &vs[i];
        char what[96];

        if (v->nonce_bytes != nonce_bytes || v->tag_bytes != 16 || v->key_bytes != 32) {
            aead_outside++;
            continue;
        }

        if (v->msg_bytes > sizeof data || v->ct_bytes > sizeof data) {
            checks++, failures++;
            printf("FAIL: %s vector %d is longer than the test's buffer\n", name, v->id);
            continue;
        }

        if (v->valid) {
            memcpy(data, v->msg, v->msg_bytes);
            seal(v->key, v->nonce, v->aad, v->aad_bytes, data, data, v->msg_bytes, tag);
            snprintf(what, sizeof what, "%s sealed, Wycheproof %d", name, v->id);
            same(what, data, v->ct, v->ct_bytes);
            snprintf(what, sizeof what, "%s tag, Wycheproof %d", name, v->id);
            same(what, tag, v->tag, 16);

            checks++;
            if (open(v->key, v->nonce, v->aad, v->aad_bytes, data, data, v->ct_bytes, v->tag) != 0) {
                failures++;
                printf("FAIL: %s refused its own valid vector %d\n", name, v->id);
            }
            snprintf(what, sizeof what, "%s opened, Wycheproof %d", name, v->id);
            same(what, data, v->msg, v->msg_bytes);
            aead_sealed++;
        } else {
            memcpy(data, v->ct, v->ct_bytes);
            memcpy(copy, v->ct, v->ct_bytes);
            checks++;
            if (open(v->key, v->nonce, v->aad, v->aad_bytes, data, data, v->ct_bytes, v->tag) != -1) {
                failures++;
                printf("FAIL: %s opened Wycheproof's forgery %d\n", name, v->id);
            }
            snprintf(what, sizeof what, "%s left a forgery's bytes alone, Wycheproof %d",
                     name, v->id);
            same(what, data, copy, v->ct_bytes);
            aead_refused++;
        }
    }
}

static void seal12(const uint8_t *k, const uint8_t *n, const void *a, size_t ab,
                   const void *in, uint8_t *out, size_t b, uint8_t *t)
{
    chacha20poly1305_seal(k, n, a, ab, in, out, b, t);
}

static int open12(const uint8_t *k, const uint8_t *n, const void *a, size_t ab,
                  const void *in, uint8_t *out, size_t b, const uint8_t *t)
{
    return chacha20poly1305_open(k, n, a, ab, in, out, b, t);
}

static void seal24(const uint8_t *k, const uint8_t *n, const void *a, size_t ab,
                   const void *in, uint8_t *out, size_t b, uint8_t *t)
{
    xchacha20poly1305_seal(k, n, a, ab, in, out, b, t);
}

static int open24(const uint8_t *k, const uint8_t *n, const void *a, size_t ab,
                  const void *in, uint8_t *out, size_t b, const uint8_t *t)
{
    return xchacha20poly1305_open(k, n, a, ab, in, out, b, t);
}

static void check_aead_door(void)
{
    uint8_t key[32], nonce[16], out[32], want[32];
    unsigned i;

    aead_door("chacha20-poly1305", chacha20_poly1305_vectors,
              sizeof chacha20_poly1305_vectors / sizeof chacha20_poly1305_vectors[0],
              12, seal12, open12);
    aead_door("xchacha20-poly1305", xchacha20_poly1305_vectors,
              sizeof xchacha20_poly1305_vectors / sizeof xchacha20_poly1305_vectors[0],
              24, seal24, open24);

    /* HChaCha20 alone: draft-irtf-cfrg-xchacha-03, 2.2.1. */
    for (i = 0; i < 32; i++) key[i] = (uint8_t)i;
    unhex("000000090000004a0000000031415927", nonce);
    unhex("82413b4227b27bfed30e42508a877d73a0f9e4d58a74a853c12ec41326d3ecdc", want);
    hchacha20(key, nonce, out);
    same("hchacha20, draft-irtf-cfrg-xchacha 2.2.1", out, want, 32);
}

/*
 * BLAKE2s, its HMAC and its HKDF, against Python's hashlib (the reference
 * code) and hmac; RFC 7693's appendix B on its own; and the first value a
 * WireGuard handshake computes, its initial chaining key - the hash of the
 * protocol's name, which every implementation carries as a constant.
 */
static void check_blake2s(void)
{
    uint8_t out[128], want[32];
    struct blake2s s;
    size_t i, j;
    char what[96];

    for (i = 0; i < sizeof blake2s_vectors / sizeof blake2s_vectors[0]; i++) {
        const struct blake2s_vector *v = &blake2s_vectors[i];

        blake2s(out, v->hash_bytes, v->key, v->key_bytes, v->msg, v->msg_bytes);
        snprintf(what, sizeof what, "blake2s, %zu bytes, key %zu, out %zu",
                 v->msg_bytes, v->key_bytes, v->hash_bytes);
        same(what, out, v->hash, v->hash_bytes);

        /* The same, fed a byte at a time: the buffer's edge, every byte. */
        blake2s_init(&s, v->hash_bytes, v->key, v->key_bytes);
        for (j = 0; j < v->msg_bytes; j++) blake2s_update(&s, v->msg + j, 1);
        blake2s_final(&s, out);
        snprintf(what, sizeof what, "blake2s byte by byte, %zu bytes, key %zu, out %zu",
                 v->msg_bytes, v->key_bytes, v->hash_bytes);
        same(what, out, v->hash, v->hash_bytes);
    }

    for (i = 0; i < sizeof hmac_blake2s_vectors / sizeof hmac_blake2s_vectors[0]; i++) {
        const struct hmac_vector *v = &hmac_blake2s_vectors[i];

        hmac_blake2s(v->key, v->key_bytes, v->msg, v->msg_bytes, out);
        snprintf(what, sizeof what, "hmac-blake2s, key %zu, %zu bytes",
                 v->key_bytes, v->msg_bytes);
        same(what, out, v->mac, 32);
    }

    for (i = 0; i < sizeof hkdf_blake2s_vectors / sizeof hkdf_blake2s_vectors[0]; i++) {
        const struct hkdf_vector *v = &hkdf_blake2s_vectors[i];

        memset(out, 0, sizeof out);
        hkdf_blake2s(v->salt, v->salt_bytes, v->ikm, v->ikm_bytes, v->info, v->info_bytes,
                     out, v->okm_bytes);
        snprintf(what, sizeof what, "hkdf-blake2s, salt %zu, ikm %zu, info %zu, out %zu",
                 v->salt_bytes, v->ikm_bytes, v->info_bytes, v->okm_bytes);
        same(what, out, v->okm, v->okm_bytes);
    }

    /* RFC 7693, appendix B: BLAKE2s-256("abc"). */
    unhex("508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982", want);
    blake2s(out, 32, NULL, 0, "abc", 3);
    same("blake2s-256(\"abc\"), RFC 7693 appendix B", out, want, 32);

    unhex("60e26daef327efc02ec335e2a025d2d016eb4206f87277f52d38d1988b78cd36", want);
    blake2s(out, 32, NULL, 0, "Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s", 37);
    same("WireGuard's initial chaining key", out, want, 32);
}

/*
 * BLAKE2b (RFC 7693) and Argon2 (RFC 9106), the login's slow hash
 * (`docs/login.md`, L1).
 */

/* RFC 7693 appendix E's generator: a Fibonacci sequence's top bytes. */
static void selftest_seq(uint8_t *out, size_t len, uint32_t seed)
{
    uint32_t t, a = 0xDEAD4BADu * seed, b = 1;
    size_t i;

    for (i = 0; i < len; i++) {
        t = a + b;
        a = b;
        b = t;
        out[i] = (uint8_t)(t >> 24);
    }
}

static uint64_t xorshift = 0x9E3779B97F4A7C15ull;

static uint64_t next64(void)
{
    xorshift ^= xorshift << 13;
    xorshift ^= xorshift >> 7;
    xorshift ^= xorshift << 17;
    return xorshift;
}

/* Python's `hashlib.blake2b` over appendix E's sequence, seeded by the
 * length plus 7 for the message and plus 3 for the key. */
static const struct {
    size_t in, key, out;
    const char *hex;
} hashlib_b2b[] = {
    { 0, 0, 64, "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419"
                "d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce" },
    { 1, 0, 1, "e8" },
    { 127, 0, 64, "75b6b079984e9397b5feae9cd7e1e59fe2c52661a8b8e59619b2c66195234aef"
                  "5577ee009f4c7cfc75cfe67d4212f6ae94a0a627847ece846b197a060f937abe" },
    { 128, 64, 64, "139efb9461b01795c2011ea51e0e20a073c57a498815f74e7b2a8e07769e7888"
                   "04bcf481c6f3e789f6fc49631a6f26c58a24dd00d61e1dee6daee94cd5c194b0" },
    { 129, 1, 33, "ab5515f57b0dd2a9c93e2603b937de62c6c48c3e8eb4f09cfca162389130005777" },
    { 1000, 64, 64, "dead290ad02d92a3f65f1984535f8a9b4a02b1c5a156f886fe937cf5f47b2930"
                    "e9798c1c6a7a66209ad9224e40c4f5604653a49c81b64a425b7e57c7ceb25156" },
    { 4097, 17, 48, "2103b3a4f6fe5687c0e5bd5a652e477f860f452b11bad8b768ba7139a032983d"
                    "536c8ac95a7090cfba80820b61872198" },
};

static void check_blake2b(void)
{
    static const size_t md_len[4] = { 20, 32, 48, 64 };
    static const size_t in_len[6] = { 0, 3, 128, 129, 255, 1024 };
    static uint8_t in[4097];
    uint8_t md[64], key[64], want[64], again[64];
    struct blake2b grand, s;
    char what[96];
    size_t i, j, k;

    /* Appendix A: BLAKE2b-512("abc"). */
    unhex("ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d1"
          "7d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923", want);
    (void)blake2b(md, 64, NULL, 0, "abc", 3);
    same("blake2b-512(\"abc\"), RFC 7693 appendix A", md, want, 64);

    /* Appendix E: the grand hash, and each part again a byte at a time. */
    (void)blake2b_init(&grand, 32, NULL, 0);
    for (i = 0; i < 4; i++) {
        size_t outlen = md_len[i];

        for (j = 0; j < 6; j++) {
            size_t inlen = in_len[j];

            selftest_seq(in, inlen, (uint32_t)inlen);
            (void)blake2b(md, outlen, NULL, 0, in, inlen);
            blake2b_update(&grand, md, outlen);

            (void)blake2b_init(&s, outlen, NULL, 0);
            for (k = 0; k < inlen; k++) blake2b_update(&s, in + k, 1);
            blake2b_final(&s, again);
            snprintf(what, sizeof what, "blake2b byte by byte, %zu bytes, out %zu", inlen, outlen);
            same(what, again, md, outlen);

            selftest_seq(key, outlen, (uint32_t)outlen);
            (void)blake2b(md, outlen, key, outlen, in, inlen);
            blake2b_update(&grand, md, outlen);
        }
    }
    blake2b_final(&grand, md);
    unhex("c23a7800d98123bd10f506c61e29da5603d763b8bbad2e737f5e765a7bccd475", want);
    same("blake2b, RFC 7693 appendix E's self-test", md, want, 32);

    for (i = 0; i < sizeof hashlib_b2b / sizeof hashlib_b2b[0]; i++) {
        selftest_seq(in, hashlib_b2b[i].in, (uint32_t)(hashlib_b2b[i].in + 7));
        selftest_seq(key, hashlib_b2b[i].key, (uint32_t)(hashlib_b2b[i].key + 3));
        unhex(hashlib_b2b[i].hex, want);
        (void)blake2b(md, hashlib_b2b[i].out, key, hashlib_b2b[i].key, in, hashlib_b2b[i].in);
        snprintf(what, sizeof what, "blake2b against hashlib, %zu bytes, key %zu, out %zu",
                 hashlib_b2b[i].in, hashlib_b2b[i].key, hashlib_b2b[i].out);
        same(what, md, want, hashlib_b2b[i].out);
    }

    /* What the door refuses, it refuses whole. */
    checks++;
    if (blake2b(md, 0, NULL, 0, "", 0) != -1 || blake2b(md, 65, NULL, 0, "", 0) != -1
        || blake2b(md, 32, key, 65, "", 0) != -1) {
        failures++;
        printf("FAIL: blake2b took an output of 0 or 65 bytes, or a key of 65\n");
    }

    /* The lanes against the reference, on random states and blocks, with
     * counters that carry and both values of the last flag. */
    for (i = 0; i < 2000; i++) {
        uint64_t h1[8], h2[8], t0 = next64(), t1 = i % 3 ? 0 : next64();
        uint8_t block[128];
        int last = (int)(i & 1);

        for (k = 0; k < 8; k++) h1[k] = h2[k] = next64();
        for (k = 0; k < 128; k++) block[k] = (uint8_t)next64();

        blake2b_compress(h1, block, t0, t1, last);
        blake2b_compress_scalar(h2, block, t0, t1, last);
        snprintf(what, sizeof what, "blake2b compression, lanes against scalar, block %zu", i);
        same(what, (const uint8_t *)h1, (const uint8_t *)h2, sizeof h1);
    }
}

/* RFC 9106 5.1 to 5.3: the same inputs under each type. */
static const struct {
    uint32_t type;
    const char *name, *h0, *tag;
} rfc9106[] = {
    { ARGON2_D, "Argon2d",
      "b8819791a0359660bb7709c85fa48f04d5d82c05c5f215ccdb885491717cf757"
      "082c28b951be381410b5fc2eb7274033b9fdc7ae672bcaac5d179097a4af3109",
      "512b391b6f1162975371d30919734294f868e3be3984f3c1a13a4db9fabe4acb" },
    { ARGON2_I, "Argon2i",
      "c46065815276a0b3e731731c902f1fd80cf776907fbb7b6a5ca72e7b56011fee"
      "ca446c86dd75b9469a5e6879dec4b72d0863fb939b982e5f397cc7d164fddaa9",
      "c814d9d1dc7f37aa13f0d77f2494bda1c8de6b016dd388d29952a4c4672b6ce8" },
    { ARGON2_ID, "Argon2id",
      "2889de487eb42ae500c0007ed9252f1069eadec40d5765b485de6dc2437a67b8"
      "546a2f0acc1a0882db8fcf74714b472e94df421a5da1112ffa11434370a1e997",
      "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659" },
};

/* H_0 as Figure 1 makes it, here rather than through the kit: a second
 * reading of the field order, held to the RFC's pre-hashing digests. */
static void rfc9106_h0(uint32_t type, const uint8_t *pwd, const uint8_t *salt,
                       const uint8_t *secret, const uint8_t *ad, uint8_t out[64])
{
    const uint32_t fields[] = { 4, 32, 32, 3, 0x13, type };
    struct blake2b s;
    uint8_t w[4];
    size_t i;

    (void)blake2b_init(&s, 64, NULL, 0);
    for (i = 0; i < 6; i++) {
        w[0] = (uint8_t)fields[i]; w[1] = (uint8_t)(fields[i] >> 8);
        w[2] = (uint8_t)(fields[i] >> 16); w[3] = (uint8_t)(fields[i] >> 24);
        blake2b_update(&s, w, 4);
    }
    w[1] = w[2] = w[3] = 0;
    w[0] = 32; blake2b_update(&s, w, 4); blake2b_update(&s, pwd, 32);
    w[0] = 16; blake2b_update(&s, w, 4); blake2b_update(&s, salt, 16);
    w[0] = 8;  blake2b_update(&s, w, 4); blake2b_update(&s, secret, 8);
    w[0] = 12; blake2b_update(&s, w, 4); blake2b_update(&s, ad, 12);
    blake2b_final(&s, out);
}

static void check_argon2(void)
{
    static uint64_t memory[64 * 1024 / 8];      /* 64 KiB: the vectors want 32 */
    static uint64_t x[128], y[128], a[128], b[128];
    uint8_t pwd[32], salt[16], secret[8], ad[12], tag[32], again[32], want[64], h0[64];
    struct argon2 in;
    char what[96];
    size_t i, k;

    memset(pwd, 1, sizeof pwd);
    memset(salt, 2, sizeof salt);
    memset(secret, 3, sizeof secret);
    memset(ad, 4, sizeof ad);

    for (i = 0; i < sizeof rfc9106 / sizeof rfc9106[0]; i++) {
        unhex(rfc9106[i].h0, want);
        rfc9106_h0(rfc9106[i].type, pwd, salt, secret, ad, h0);
        snprintf(what, sizeof what, "%s's pre-hashing digest, RFC 9106 5", rfc9106[i].name);
        same(what, h0, want, 64);

        memset(&in, 0, sizeof in);
        in.type = rfc9106[i].type;
        in.passes = 3;
        in.memory_kib = 32;
        in.lanes = 4;
        in.password = pwd;   in.password_bytes = sizeof pwd;
        in.salt = salt;      in.salt_bytes = sizeof salt;
        in.secret = secret;  in.secret_bytes = sizeof secret;
        in.ad = ad;          in.ad_bytes = sizeof ad;

        unhex(rfc9106[i].tag, want);

        checks++;
        if (argon2_hash(&in, tag, sizeof tag, memory, sizeof memory) != 0) {
            failures++;
            printf("FAIL: %s refused RFC 9106's own shape\n", rfc9106[i].name);
        }
        snprintf(what, sizeof what, "%s's tag, RFC 9106 5, on the lanes", rfc9106[i].name);
        same(what, tag, want, 32);

        memset(again, 0, sizeof again);
        (void)argon2_hash_scalar(&in, again, sizeof again, memory, sizeof memory);
        snprintf(what, sizeof what, "%s's tag, RFC 9106 5, on the scalar G", rfc9106[i].name);
        same(what, again, want, 32);

        checks++;
        for (k = 0; k < sizeof memory / sizeof memory[0] && memory[k] == 0; k++) {
        }
        if (k != sizeof memory / sizeof memory[0]) {
            failures++;
            printf("FAIL: %s left its memory unwiped\n", rfc9106[i].name);
        }
    }

    /* G, lanes against scalar: writing, XORing into what is there, and in
     * place over its second input as Argon2i's addresses are made. */
    for (i = 0; i < 400; i++) {
        int xor_into = (int)(i & 1);

        for (k = 0; k < 128; k++) {
            x[k] = next64();
            y[k] = next64();
            a[k] = b[k] = next64();
        }

        argon2_g(x, y, a, xor_into);
        argon2_g_scalar(x, y, b, xor_into);
        snprintf(what, sizeof what, "argon2's G, lanes against scalar, %s, block %zu",
                 xor_into ? "XORed in" : "written", i);
        same(what, (const uint8_t *)a, (const uint8_t *)b, sizeof a);

        memcpy(a, y, sizeof a);
        memcpy(b, y, sizeof b);
        argon2_g(x, a, a, 0);
        argon2_g_scalar(x, b, b, 0);
        snprintf(what, sizeof what, "argon2's G in place, lanes against scalar, block %zu", i);
        same(what, (const uint8_t *)a, (const uint8_t *)b, sizeof a);
    }

    /* The login's shape (`docs/login.md`, *The parameters*): Argon2id, one
     * lane, a 16-byte salt and a 32-byte key - smaller memory, which changes
     * nothing in the paths taken but the count of blocks - lanes to scalar. */
    for (i = 0; i < 3; i++) {
        static const uint32_t passes[] = { 1, 2, 4 };

        memset(&in, 0, sizeof in);
        in.type = ARGON2_ID;
        in.passes = passes[i];
        in.memory_kib = 64;
        in.lanes = 1;
        in.password = "correct horse battery staple";
        in.password_bytes = 28;
        in.salt = salt;
        in.salt_bytes = sizeof salt;

        (void)argon2_hash(&in, tag, sizeof tag, memory, sizeof memory);
        (void)argon2_hash_scalar(&in, again, sizeof again, memory, sizeof memory);
        snprintf(what, sizeof what, "argon2id, one lane, %u passes, lanes against scalar",
                 (unsigned)passes[i]);
        same(what, tag, again, sizeof tag);
    }

    /* A shape RFC 9106 3.1 does not allow is refused, not run. */
    checks++;
    in.memory_kib = 7;
    if (argon2_hash(&in, tag, sizeof tag, memory, sizeof memory) != -1
        || argon2_memory(7, 1) != 0 || argon2_memory(65536, 1) != 64u * 1024u * 1024u) {
        failures++;
        printf("FAIL: argon2 took 7 KiB for a lane, or sized 64 MiB wrong\n");
    }
}

/*
 * `crypto.secret()`'s arithmetic (`secret.c`): characters of one to four
 * bytes added, counted as one each and taken back whole, the bytes taken
 * back zeroed; a byte past the room refused with nothing added; and a clear
 * leaving every byte zero.
 */
static void check_secret(void)
{
    static const uint8_t zero[LOCK_SECRET_MAX];
    struct crypto_secret s;
    size_t i;
    int ok = 1;

    memset(&s, 0, sizeof s);
    ok &= crypto_secret_add(&s, "a", 1) == 0;
    ok &= crypto_secret_add(&s, "\xc3\xb1", 2) == 0;             /* n with a tilde */
    ok &= crypto_secret_add(&s, "\xe2\x82\xac", 3) == 0;         /* the euro sign */
    ok &= crypto_secret_add(&s, "\xf0\x9f\x98\x80", 4) == 0;     /* a face */
    ok &= crypto_secret_length(&s) == 4 && s.bytes == 10;

    crypto_secret_back(&s);
    ok &= crypto_secret_length(&s) == 3 && s.bytes == 6
       && memcmp(s.b + 6, zero, 4) == 0;
    crypto_secret_back(&s);
    crypto_secret_back(&s);
    ok &= crypto_secret_length(&s) == 1 && s.bytes == 1 && s.b[0] == 'a';
    crypto_secret_back(&s);
    crypto_secret_back(&s);                                       /* nothing left */
    ok &= s.bytes == 0 && memcmp(s.b, zero, sizeof zero) == 0;

    for (i = 0; i < LOCK_SECRET_MAX; i++) {
        ok &= crypto_secret_add(&s, "x", 1) == 0;
    }
    ok &= crypto_secret_add(&s, "y", 1) == -1 && s.bytes == LOCK_SECRET_MAX;
    crypto_secret_clear(&s);
    ok &= s.bytes == 0 && memcmp(s.b, zero, sizeof zero) == 0;

    ok &= crypto_secret_add(&s, "abc", 3) == 0 && crypto_secret_add(&s, zero, LOCK_SECRET_MAX) == -1
       && s.bytes == 3;

    checks++;
    if (!ok) {
        failures++;
        printf("FAIL: crypto.secret()'s buffer: a character added, counted, taken back or "
               "cleared wrong\n");
    }
}

static const char *aes_used;

static void check_ccm(void)
{
    const br_block_ctrcbc_class *ni = br_aes_x86ni_ctrcbc_get_vtable();

    ccm_with("aes_ct64", &br_aes_ct64_ctrcbc_vtable);
    if (ni != NULL) ccm_with("aes_x86ni", ni);

    aes_used = crypto_aes_ctrcbc() == ni ? "AES-NI" : "aes_ct64";
}

/*
 * Ed25519 (`docs/ssh.md`, S1): RFC 8032's first three vectors, from 7.1,
 * and a fourth whose 300-byte message spans SHA-512's blocks - signed by
 * OpenSSL 4.1, a second implementation, which also agreed with the RFC's
 * three. The public key derived, the signature to the byte (Ed25519 is
 * deterministic), and the signature verified. Then what must be refused:
 * a message changed by a bit, a signature changed by a bit in R and in S,
 * an S with L added - the same point, the form RFC 8032 forbids - and a
 * public key whose y is the prime itself.
 */
static void check_ed25519(void)
{
    static const struct { const char *seed, *pub, *msg, *sig; } rfc[] = {
        { "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
          "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
          "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
          "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b" },
        { "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
          "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
          "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
          "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00" },
        { "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
          "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82",
          "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac"
          "18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a" },
        { "0b30557a9fc4e90e33587da2c7ec11365b80a5caef14395e83a8cdf2173c6186",
          "24c3a494fa2299626644b965a9132da79cfe67151fdc42de600cf09097db8247", NULL,
          "434878559ddbb3c94fb40e231ec76381fcdc1da27fde83fc72b4902b12c9f304"
          "90a967df238e4c6e2181b55d7725dfbd826384a6732dd5eed3a30c68b9bb7502" },
    };
    /* L, the group's order, little endian. */
    static const uint8_t L[32] = {
        0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
        0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10
    };
    uint8_t seed[32], pub[32], want_pub[32], msg[300], sig[64], want_sig[64];
    uint8_t bad[64], badmsg[300], badpub[32];
    size_t bytes;
    unsigned i, j, carry;
    char what[64];

    for (i = 0; i < sizeof(rfc) / sizeof(rfc[0]); i++) {
        unhex(rfc[i].seed, seed);
        unhex(rfc[i].pub, want_pub);
        unhex(rfc[i].sig, want_sig);

        if (rfc[i].msg != NULL) {
            bytes = strlen(rfc[i].msg) / 2;
            unhex(rfc[i].msg, msg);
        } else {
            bytes = 300;
            for (j = 0; j < 300; j++) msg[j] = (uint8_t)(j * 7 + 3);
        }

        ed25519_public(pub, seed);
        snprintf(what, sizeof(what), "ed25519 vector %u's public key", i + 1);
        same(what, pub, want_pub, 32);

        ed25519_sign(sig, msg, bytes, seed, pub);
        snprintf(what, sizeof(what), "ed25519 vector %u's signature", i + 1);
        same(what, sig, want_sig, 64);

        checks++;
        if (ed25519_verify(want_sig, msg, bytes, want_pub) != 0) {
            failures++;
            printf("FAIL: ed25519 vector %u's signature did not verify\n", i + 1);
        }
    }

    /* What must be refused, on the fourth vector. */
    unhex(rfc[3].seed, seed);
    unhex(rfc[3].pub, pub);
    unhex(rfc[3].sig, sig);
    for (j = 0; j < 300; j++) msg[j] = (uint8_t)(j * 7 + 3);

    memcpy(badmsg, msg, 300);
    badmsg[150] ^= 1;
    checks++;
    if (ed25519_verify(sig, badmsg, 300, pub) == 0) {
        failures++;
        printf("FAIL: ed25519 took a message changed by a bit\n");
    }

    memcpy(bad, sig, 64);
    bad[5] ^= 0x10;
    checks++;
    if (ed25519_verify(bad, msg, 300, pub) == 0) {
        failures++;
        printf("FAIL: ed25519 took a signature whose R was changed\n");
    }

    memcpy(bad, sig, 64);
    bad[40] ^= 0x01;
    checks++;
    if (ed25519_verify(bad, msg, 300, pub) == 0) {
        failures++;
        printf("FAIL: ed25519 took a signature whose S was changed\n");
    }

    /* S + L: the same scalar modulo L, so a lax verifier would take it. */
    memcpy(bad, sig, 64);
    carry = 0;
    for (j = 0; j < 32; j++) {
        unsigned v = bad[32 + j] + L[j] + carry;

        bad[32 + j] = (uint8_t)v;
        carry = v >> 8;
    }
    checks++;
    if (carry == 0 && ed25519_verify(bad, msg, 300, pub) == 0) {
        failures++;
        printf("FAIL: ed25519 took S + L, which RFC 8032 refuses\n");
    }

    /* A public key whose y is 2^255 - 19, the prime: not canonical. */
    memset(badpub, 0xff, 32);
    badpub[0] = 0xed;
    badpub[31] = 0x7f;
    checks++;
    if (ed25519_verify(sig, msg, 300, badpub) == 0) {
        failures++;
        printf("FAIL: ed25519 took a public key at the prime\n");
    }

    /* And a key of our own: signed, and verified. */
    for (j = 0; j < 32; j++) seed[j] = (uint8_t)(200 - j);
    ed25519_public(pub, seed);
    ed25519_sign(sig, "the exchange hash", 17, seed, pub);
    checks++;
    if (ed25519_verify(sig, "the exchange hash", 17, pub) != 0) {
        failures++;
        printf("FAIL: ed25519 did not verify a signature of its own\n");
    }
}

/* AES-256-XTS: IEEE 1619's vectors 10 and 14 and a page, the whole of each by
 * its SHA-256 as OpenSSL sealed it, with the processor's AES and without. */
static void check_xts(void)
{
    static const struct { uint64_t unit; size_t bytes; const char *first, *sum; } v[] = {
        { 0xff, 512, "1c3b3a102f770386e4836c99e370cf9b",
          "e97e974fa393af794f7a4684395814cf820de60a01eaec677d87b452e316b364" },
        { 0xffffffffffull, 512, "64497e5a831e4a932c09be3e5393376d",
          "afba71abc4e95b186d89a63a5437c1bafcfd1a18ca273970c534aba4f8d05282" },
        { 0x123456789aull, 4096, "318001681603f8f2309ccf997ad762ed",
          "1097c00059353aadee6417f27c8a10ce5ecc7073ef0b29d2c4b0e536376ef1de" },
    };
    uint8_t key[64], plain[4096], out[4096], back[4096], first[16], sum[32], got[32];
    struct crypto_xts x;
    int how;
    size_t i, n;

    unhex("2718281828459045235360287471352662497757247093699959574966967627"
          "3141592653589793238462643383279502884197169399375105820974944592", key);

    for (how = 0; how < 2; how++) {
        same("xts takes a key", (uint8_t[]){ crypto_xts_init(&x, key, how) == 0 }, (uint8_t[]){ 1 }, 1);

        for (i = 0; i < sizeof v / sizeof *v; i++) {
            for (n = 0; n < v[i].bytes; n++)
                plain[n] = (uint8_t)(v[i].bytes == 512 ? n : n * 7 + (n >> 8) * 13);

            unhex(v[i].first, first);
            unhex(v[i].sum, sum);
            crypto_xts_seal(&x, v[i].unit, plain, out, v[i].bytes);
            sha256(out, v[i].bytes, got);
            same("xts sealed, its first block", out, first, 16);
            same("xts sealed, all of it", got, sum, 32);
            crypto_xts_open(&x, v[i].unit, out, back, v[i].bytes);
            same("xts opened", back, plain, v[i].bytes);
            crypto_xts_open(&x, v[i].unit, out, out, v[i].bytes);
            same("xts opened in place", out, plain, v[i].bytes);
        }

        /* Lengths that leave the last run short of eight blocks. */
        for (n = 16; n <= 256; n += 16) {
            crypto_xts_seal(&x, 5, plain, out, 256);
            crypto_xts_seal(&x, 5, plain, back, n);
            same("xts of a shorter unit", back, out, n);
            crypto_xts_open(&x, 5, back, back, n);
            same("xts of a shorter unit opened", back, plain, n);
        }

        crypto_xts_seal(&x, 5, plain, out, 4096);
        crypto_xts_seal(&x, 6, plain, back, 4096);
        same("xts differs by the unit", (uint8_t[]){ memcmp(out, back, 4096) != 0 }, (uint8_t[]){ 1 }, 1);
    }

    memcpy(key + 32, key, 32);
    same("xts refuses one key twice", (uint8_t[]){ crypto_xts_init(&x, key, 1) != 0 }, (uint8_t[]){ 1 }, 1);
}

int main(void)
{
    check_xts();
    check_sha256();
    check_hmac();
    check_chacha_poly();
    check_x25519();
    check_ed25519();
    check_des();
    check_drbg();
    check_md4();
    check_hmac_md5();
    check_ntlm();
    check_cmac();
    check_kdf();
    check_ccm();
    check_ccm_door();
    check_chacha_lanes();
    check_aead_door();
    check_blake2s();
    check_blake2b();
    check_argon2();
    check_secret();

    if (failures) {
        printf("FAIL: %d of %d checks on the Crypto Kit's primitives\n",
               failures, checks);
        return 1;
    }

    printf("PASS: %d checks on the Crypto Kit's primitives against their "
           "specifications' vectors (SHA-256, HMAC-SHA-256, ChaCha20, "
           "Poly1305, X25519, Ed25519 against RFC 8032 and OpenSSL with five forgeries refused, DES, the generator, and SMB's MD4, NTLM, "
           "HMAC-MD5, AES-CMAC, SP 800-108 KDF and AES-CCM; the AES-CCM "
           "door against Wycheproof: %d sealed with 256-bit keys, %d forgeries "
           "refused and zeroed, %d of sizes it does not take refused - AES "
           "by %s; and WireGuard's: ChaCha20-Poly1305 and XChaCha20-Poly1305 "
           "against Wycheproof, %d sealed and opened, %d forgeries refused "
           "untouched, %d nonces of another length outside the door; "
           "HChaCha20, BLAKE2s, HMAC-BLAKE2s and HKDF-BLAKE2s; ChaCha20 four-wide "
           "held to its scalar block; and the login's: BLAKE2b, and Argon2d, "
           "Argon2i and Argon2id against RFC 9106, each lane loop held to its "
           "scalar one; and crypto.secret()'s buffer)\n",
           checks, ccm_sealed_256, ccm_refused, ccm_outside, aes_used,
           aead_sealed, aead_refused, aead_outside);
    return 0;
}

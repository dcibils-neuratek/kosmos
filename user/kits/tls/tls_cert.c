/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Writes a self-signed X.509 certificate (`tls_cert.h`). BearSSL reads
 * certificates and signs, but does not write them.
 *
 * DER puts each length before its contents, so the certificate is written
 * from its end backwards: a value is closed once its length is known.
 */

#include "tls_cert.h"

#include <string.h>

#include "bearssl.h"

struct der {
    unsigned char *buf;
    size_t         at;          /* the first byte written */
    int            full;
};

static void put(struct der *d, const void *p, size_t n)
{
    if (d->full || n > d->at) {
        d->full = 1;
        return;
    }

    d->at -= n;
    memcpy(d->buf + d->at, p, n);
}

static void put_byte(struct der *d, unsigned b)
{
    unsigned char c = (unsigned char)b;

    put(d, &c, 1);
}

/* Puts a tag and a length before everything written since `end`. */
static void close_tag(struct der *d, unsigned tag, size_t end)
{
    size_t n = end - d->at;

    if (n < 0x80) {
        put_byte(d, (unsigned)n);
    } else {
        put_byte(d, n & 0xff);

        if (n > 0xff) {
            put_byte(d, n >> 8);
            put_byte(d, 0x82);
        } else {
            put_byte(d, 0x81);
        }
    }

    put_byte(d, tag);
}

static void put_tagged(struct der *d, unsigned tag, const void *p, size_t n)
{
    size_t end = d->at;

    put(d, p, n);
    close_tag(d, tag, end);
}

/* The day and the month from a count of days since 1970. */
static void date_of(uint64_t days, unsigned *year, unsigned *month, unsigned *day)
{
    static const unsigned char lengths[12] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    unsigned y = 1970, m = 0;

    for (;;) {
        unsigned leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;

        if (days < 365 + leap) {
            for (;; m++) {
                unsigned n = lengths[m] + (m == 1 ? leap : 0);

                if (days < n) break;
                days -= n;
            }
            break;
        }

        days -= 365 + leap;
        y++;
    }

    *year = y;
    *month = m + 1;
    *day = (unsigned)days + 1;
}

static void two(char *p, unsigned v)
{
    p[0] = (char)('0' + v / 10 % 10);
    p[1] = (char)('0' + v % 10);
}

/* A time: UTCTime up to 2049 and GeneralizedTime after, as RFC 5280 asks. */
static void put_time(struct der *d, uint64_t t)
{
    char s[15];
    unsigned y, m, day, second = (unsigned)(t % 86400);

    date_of(t / 86400, &y, &m, &day);
    two(s, y / 100);
    two(s + 2, y);
    two(s + 4, m);
    two(s + 6, day);
    two(s + 8, second / 3600);
    two(s + 10, second / 60 % 60);
    two(s + 12, second % 60);
    s[14] = 'Z';

    if (y < 2050) {
        put_tagged(d, 0x17, s + 2, 13);
    } else {
        put_tagged(d, 0x18, s, 15);
    }
}

/* A name of one part, its common name. */
static void put_name(struct der *d, const char *name)
{
    static const unsigned char common_name[] = { 0x06, 3, 0x55, 0x04, 0x03 };
    size_t end = d->at;

    put_tagged(d, 0x0c, name, strlen(name));
    put(d, common_name, sizeof(common_name));
    close_tag(d, 0x30, end);
    close_tag(d, 0x31, end);
    close_tag(d, 0x30, end);
}

/* ecdsa-with-SHA256. */
static const unsigned char SIGNED_WITH[] = {
    0x30, 10, 0x06, 8, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02
};

/* An EC public key on P-256. */
static const unsigned char KEY_KIND[] = {
    0x30, 19, 0x06, 7, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
    0x06, 8, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07
};

int tls_cert_key(unsigned char key[TLS_KEY_BYTES], const unsigned char seed[32])
{
    br_hmac_drbg_context rng;
    br_ec_private_key sk;
    size_t n;

    br_hmac_drbg_init(&rng, &br_sha256_vtable, seed, 32);
    n = br_ec_keygen(&rng.vtable, br_ec_get_default(), &sk, key, BR_EC_secp256r1);
    memset(&rng, 0, sizeof(rng));

    return n == TLS_KEY_BYTES ? 0 : -1;
}

size_t tls_cert_make(unsigned char out[TLS_CERT_MAX], const unsigned char key[TLS_KEY_BYTES],
                     const char *name, uint64_t from, uint64_t until,
                     const unsigned char serial[16])
{
    static const unsigned char alt_name[] = { 0x06, 3, 0x55, 0x1d, 0x11 };
    static const unsigned char version_3[] = { 0xa0, 3, 0x02, 1, 2 };
    unsigned char body[TLS_CERT_MAX], public[BR_EC_KBUF_PUB_MAX_SIZE], number[16];
    unsigned char hash[32], sig[80];
    unsigned char scratch[TLS_KEY_BYTES];
    br_ec_private_key sk = { BR_EC_secp256r1, scratch, TLS_KEY_BYTES };
    br_ec_public_key pk;
    br_sha256_context sha;
    struct der d = { body, sizeof(body), 0 };
    size_t end, names, n, len = strlen(name);

    if (len == 0 || len > TLS_NAME_MAX || until <= from) {
        return 0;
    }

    memcpy(scratch, key, sizeof(scratch));

    if (br_ec_compute_pub(br_ec_get_default(), &pk, public, &sk) == 0) {
        return 0;
    }

    /* What is signed, from its last part to its first: the extensions. */
    end = d.at;
    put_tagged(&d, 0x82, name, len);        /* a DNS name */
    close_tag(&d, 0x30, end);
    close_tag(&d, 0x04, end);
    put(&d, alt_name, sizeof(alt_name));
    close_tag(&d, 0x30, end);
    close_tag(&d, 0x30, end);
    close_tag(&d, 0xa3, end);

    names = d.at;                           /* the public key */
    put(&d, pk.q, pk.qlen);
    put_byte(&d, 0);
    close_tag(&d, 0x03, names);
    put(&d, KEY_KIND, sizeof(KEY_KIND));
    close_tag(&d, 0x30, names);

    put_name(&d, name);                     /* the subject */

    names = d.at;                           /* the dates */
    put_time(&d, until);
    put_time(&d, from);
    close_tag(&d, 0x30, names);

    put_name(&d, name);                     /* the issuer, itself */
    put(&d, SIGNED_WITH, sizeof(SIGNED_WITH));

    /* A positive number whose first byte is not nought, as DER asks. */
    memcpy(number, serial, sizeof(number));
    number[0] = (unsigned char)((number[0] & 0x3f) | 0x40);
    put_tagged(&d, 0x02, number, sizeof(number));
    put(&d, version_3, sizeof(version_3));
    close_tag(&d, 0x30, end);

    if (d.full) {
        return 0;
    }

    n = end - d.at;
    br_sha256_init(&sha);
    br_sha256_update(&sha, body + d.at, n);
    br_sha256_out(&sha, hash);

    len = br_ecdsa_sign_asn1_get_default()(br_ec_get_default(), &br_sha256_vtable,
                                          hash, &sk, sig);
    memset(scratch, 0, sizeof(scratch));

    if (len == 0) {
        return 0;
    }

    /* The whole: what was signed, how, and the signature. */
    {
        struct der w = { out, TLS_CERT_MAX, 0 };

        put(&w, sig, len);
        put_byte(&w, 0);
        close_tag(&w, 0x03, TLS_CERT_MAX);
        put(&w, SIGNED_WITH, sizeof(SIGNED_WITH));
        put(&w, body + d.at, n);
        close_tag(&w, 0x30, TLS_CERT_MAX);

        if (w.full) {
            return 0;
        }

        n = TLS_CERT_MAX - w.at;
        memmove(out, out + w.at, n);
    }

    return n;
}

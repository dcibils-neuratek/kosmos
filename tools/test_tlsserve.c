/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The TLS core as a server (`docs/irc.md`, S1), talking to itself as a
 * client through two buffers: the handshake, bytes both ways, the
 * certificate's fingerprint, an old version refused, and the certificate's
 * own fields read back by BearSSL.
 */

#include <stdio.h>
#include <string.h>

#include "kosmos.h"
#include "tls_core.h"

static int checks, failed;

static void check(int good, const char *what)
{
    checks++;

    if (!good) {
        failed++;
        printf("FAIL: %s\n", what);
    }
}

/* One direction of the wire. */
struct pipe {
    unsigned char b[65536];
    size_t        len;
};

struct end {
    struct pipe *in, *out;
};

static size_t pipe_write(void *user, const unsigned char *p, size_t n)
{
    struct pipe *to = ((struct end *)user)->out;

    n = n < sizeof(to->b) - to->len ? n : sizeof(to->b) - to->len;
    memcpy(to->b + to->len, p, n);
    to->len += n;
    return n;
}

static size_t pipe_read(void *user, unsigned char *p, size_t max)
{
    struct pipe *from = ((struct end *)user)->in;
    size_t n = from->len < max ? from->len : max;

    memcpy(p, from->b, n);
    from->len -= n;
    memmove(from->b, from->b + n, from->len);
    return n;
}

static struct tls_conn server, client;
static struct tls_server who;
static struct pipe up, down;
static struct end at_server = { &up, &down }, at_client = { &down, &up };
static const struct tls_io server_io = { &at_server, pipe_write, pipe_read };
static const struct tls_io client_io = { &at_client, pipe_write, pipe_read };

/* Both ends turned until neither has more to say. Returns the server's state. */
static int settle(void)
{
    int state = TLS_HANDSHAKE;

    for (int i = 0; i < 20; i++) {
        (void)tls_core_state(&client, NULL, NULL, NULL);
        state = tls_core_state(&server, NULL, NULL, NULL);
    }

    return state;
}

static void begin(int insecure)
{
    const char *why = NULL;

    up.len = down.len = 0;
    check(tls_core_accept(&server, &who, server_io, &why) == 0, "a connection is answered");
    check(tls_core_open(&client, "kosmos", NULL, NULL, 0, insecure, client_io, &why) == 0,
          "a client opens");
}

static void talks(const unsigned char *cert, size_t cert_len)
{
    unsigned char got[64], print[32], want[32];
    br_sha256_context sha;
    const char *why = NULL;

    begin(1);
    check(settle() == TLS_OPEN, "the server is open");
    check(tls_core_state(&client, NULL, NULL, NULL) == TLS_OPEN, "the client is open");
    check(br_ssl_engine_get_version(&server.sc.eng) == BR_TLS12, "it is TLS 1.2");

    tls_core_write(&client, "NICK ana\r\n", 10);
    tls_core_flush(&client);
    check(tls_core_read(&server, got, sizeof(got)) == 10 && memcmp(got, "NICK ana\r\n", 10) == 0,
          "the server reads what was written");

    tls_core_write(&server, "PING :1\r\n", 9);
    tls_core_flush(&server);
    check(tls_core_read(&client, got, sizeof(got)) == 9 && memcmp(got, "PING :1\r\n", 9) == 0,
          "and the client the server's");

    br_sha256_init(&sha);
    br_sha256_update(&sha, cert, cert_len);
    br_sha256_out(&sha, want);
    check(tls_core_fingerprint(&client, print) == 0 && memcmp(print, want, 32) == 0,
          "the fingerprint is the certificate's");
    check(tls_core_fingerprint(&server, print) != 0, "a server has none to give");
    check(tls_core_trusted(&client, &why) == 0, "nobody signed it, and the client knows");
    tls_core_free(&client);
}

/* A client that checks certificates goes no further. */
static void refused_unknown(void)
{
    int certificate = 0;

    begin(0);
    settle();
    check(tls_core_state(&client, NULL, NULL, &certificate) == TLS_CLOSED && certificate,
          "a client that was not told to go on refuses the certificate");
    tls_core_free(&client);
}

static void refused_old(void)
{
    begin(1);
    up.len = down.len = 0;
    br_ssl_engine_set_versions(&client.sc.eng, BR_TLS10, BR_TLS11);
    br_ssl_client_reset(&client.sc, "kosmos", 0);
    check(settle() == TLS_CLOSED, "TLS 1.1 is refused");
    tls_core_free(&client);
}

/* The dates BearSSL reads back: nought when `now` falls inside them. */
static unsigned dated(const unsigned char *cert, size_t len, uint64_t now, const char *name)
{
    br_x509_minimal_context xc;
    br_x509_decoder_context dc;
    br_x509_trust_anchor ta;
    unsigned verdict;

    br_x509_decoder_init(&dc, NULL, NULL);
    br_x509_decoder_push(&dc, cert, len);
    memset(&ta, 0, sizeof(ta));
    ta.pkey = *br_x509_decoder_get_pkey(&dc);       /* trusted as itself */

    br_x509_minimal_init_full(&xc, &ta, 1);
    br_x509_minimal_set_time(&xc, (uint32_t)(now / 86400 + 719528), (uint32_t)(now % 86400));
    xc.vtable->start_chain(&xc.vtable, name);
    xc.vtable->start_cert(&xc.vtable, (uint32_t)len);
    xc.vtable->append(&xc.vtable, cert, len);
    xc.vtable->end_cert(&xc.vtable);
    verdict = xc.vtable->end_chain(&xc.vtable);
    return verdict;
}

static void fields(const unsigned char *key, const unsigned char *serial)
{
    /* A leap day at its last second, and a year past 2049, when the date is
     * written another way. */
    const uint64_t from = 951868799, until = 2600000000u;
    unsigned char cert[TLS_CERT_MAX];
    char longest[TLS_NAME_MAX + 2];
    size_t n = tls_cert_make(cert, key, "kosmos-m700", from, until, serial);

    check(n > 0, "a certificate is made");
    check(dated(cert, n, from - 1, "kosmos-m700") == BR_ERR_X509_EXPIRED, "not good before");
    check(dated(cert, n, from, "kosmos-m700") != BR_ERR_X509_EXPIRED, "good from its first second");
    check(dated(cert, n, until, "kosmos-m700") != BR_ERR_X509_EXPIRED, "to its last");
    check(dated(cert, n, until + 1, "kosmos-m700") == BR_ERR_X509_EXPIRED, "and not after");
    check(dated(cert, n, from, "another") == BR_ERR_X509_BAD_SERVER_NAME, "its name is its own");

    memset(longest, 'n', sizeof(longest));
    longest[TLS_NAME_MAX] = '\0';
    check(tls_cert_make(cert, key, longest, from, until, serial) > 0, "a name of 64 bytes");
    longest[TLS_NAME_MAX] = 'n';
    longest[TLS_NAME_MAX + 1] = '\0';
    check(tls_cert_make(cert, key, longest, from, until, serial) == 0, "and none of 65");
    check(tls_cert_make(cert, key, "", from, until, serial) == 0, "nor an empty one");
    check(tls_cert_make(cert, key, "a", until, from, serial) == 0, "nor dates the wrong way round");
}

int main(void)
{
    unsigned char seed[32], serial[16], key[TLS_KEY_BYTES], cert[TLS_CERT_MAX];
    uint64_t now = (uint64_t)time(NULL);
    size_t n;

    arc4random_buf(seed, sizeof(seed));
    arc4random_buf(serial, sizeof(serial));
    check(tls_cert_key(key, seed) == 0, "a key is made");
    n = tls_cert_make(cert, key, "kosmos", now - 86400, now + 86400, serial);
    check(tls_core_identity(&who, cert, n, key, sizeof(key)) == 0, "and taken");
    check(tls_core_identity(&who, cert, n, key, 31) != 0, "a key of the wrong length is not");
    check(tls_core_identity(&who, cert, n, key, sizeof(key)) == 0, "and the right one again");

    talks(cert, n);
    refused_unknown();
    refused_old();
    fields(key, serial);

    printf("%s: %d checks on a TLS server and the certificate it makes, %d failed\n",
           failed ? "FAIL" : "PASS", checks, failed);
    return failed != 0;
}

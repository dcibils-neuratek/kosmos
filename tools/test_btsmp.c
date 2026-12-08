/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * LE Secure Connections' cryptography on the host (`bluetooth.md` B6):
 * `smp_crypto.c` held to the Core specification's sample data, Volume 3
 * Part H, Appendix D (f4, f5, f6) and 2.3.5.6.1 (the P-256 sample keys
 * and their DHKey). Every value is printed as the specification prints
 * it, most significant byte first.
 */

#include <stdio.h>
#include <string.h>

#include "../user/drivers/bluetooth/smp_crypto.h"

static int checks;
static int fails;

static void check(int ok, const char *what)
{
    if (ok) {
        checks++;
    } else {
        fails++;
        printf("  not ok: %s\n", what);
    }
}

/* Hex digits, spaces ignored, into `out`: the count of bytes. */
static unsigned hex(const char *s, uint8_t *out)
{
    unsigned n = 0;

    while (*s != '\0') {
        unsigned v;

        if (*s == ' ') {
            s++;
            continue;
        }
        sscanf(s, "%2x", &v);
        out[n++] = (uint8_t)v;
        s += 2;
    }
    return n;
}

static int same(const uint8_t *got, const char *want)
{
    uint8_t w[64];
    unsigned n = hex(want, w);

    return memcmp(got, w, n) == 0;
}

/* 2.3.5.6.1: the debug key pair (A) and the second sample pair (B). */
#define PRIV_A  "3f49f6d4 a3c55f38 74c9b3e3 d2103f50 4aff607b eb40b799 5899b8a6 cd3c1abd"
#define PUB_A_X "20b003d2 f297be2c 5e2c83a7 e9f9a5b9 eff49111 acf4fddb cc030148 0e359de6"
#define PUB_A_Y "dc809c49 652aeb6d 63329abf 5a52155c 766345c2 8fed3024 741c8ed0 1589d28b"
#define PRIV_B  "55188b3d 32f6bb9a 900afcfb eed4e72a 59cb9ac2 f19d7cfb 6b4fdd49 f47fc5fd"
#define PUB_B_X "1ea1f0f0 1faf1d96 09592284 f19e4c00 47b58afd 8615a69f 559077b2 2faaa190"
#define PUB_B_Y "4c55f33e 429dad37 7356703a 9ab85160 472d1130 e28e3676 5f89aff9 15b1214a"
#define DHKEY   "ec0234a3 57c8ad05 341010a6 0a397d9b 99796b13 b4f866f1 868d34f3 73bfa698"

/* Appendix D. */
#define N1      "d5cb8454 d177733e ffffb2ec 712baeab"
#define N2      "a6e8e7cc 25a75f6e 216583f7 ff3dc4cf"
#define A1      "00561237 37bfce"
#define A2      "00a71370 2dcfc1"

static void test_keys(void)
{
    uint8_t priv_a[32], priv_b[32], pub_a[64], pub_b[64], dh[32];

    hex(PRIV_A, priv_a);
    hex(PRIV_B, priv_b);
    smp_public_key(priv_a, pub_a);
    smp_public_key(priv_b, pub_b);
    check(same(priv_a, PRIV_A), "a sample private key is valid as it is");
    check(same(pub_a, PUB_A_X) && same(pub_a + 32, PUB_A_Y),
          "the debug private key gives the debug public key");
    check(same(pub_b, PUB_B_X) && same(pub_b + 32, PUB_B_Y),
          "the second sample pair agrees");

    check(smp_dhkey(priv_a, pub_b, dh) && same(dh, DHKEY),
          "A's private key and B's public key make the sample DHKey");
    memset(dh, 0, sizeof dh);
    check(smp_dhkey(priv_b, pub_a, dh) && same(dh, DHKEY),
          "and B's private key and A's public key the same");

    pub_b[63] ^= 0x01;
    check(!smp_dhkey(priv_a, pub_b, dh), "a public key off the curve is refused");
}

static void test_private_key(void)
{
    uint8_t priv[32], pub[64];

    memset(priv, 0xFF, sizeof priv);
    smp_public_key(priv, pub);
    check(priv[0] == 0x7F && priv[31] == 0xFF,
          "a random key at or past the order is brought below 2^255");

    memset(priv, 0, sizeof priv);
    smp_public_key(priv, pub);
    check(priv[31] == 0x01, "a key of nought is made one");
}

static void test_functions(void)
{
    uint8_t u[32], v[32], x[16], w[32], n1[16], n2[16], a1[7], a2[7];
    uint8_t r[16], io[3], mackey[16], ltk[16], out[16];

    hex(PUB_A_X, u);
    hex(PRIV_B, v);                 /* Appendix D's V, as printed there */
    hex(N1, x);
    smp_f4(u, v, x, 0x00, out);
    check(same(out, "f2c916f1 07a9bd1c f1eda1be a974872d"), "f4, D.2");

    hex(DHKEY, w);
    hex(N1, n1);
    hex(N2, n2);
    hex(A1, a1);
    hex(A2, a2);
    smp_f5(w, n1, n2, a1, a2, mackey, ltk);
    check(same(mackey, "2965f176 a1084a02 fd3f6a20 ce636e20"), "f5's MacKey, D.3");
    check(same(ltk, "69867911 69d7cd23 980522b5 94750a38"), "f5's LTK, D.3");

    hex("12a3343b b453bb54 08da42d2 0c2d0fc8", r);
    hex("010102", io);
    smp_f6(mackey, n1, n2, r, io, a1, a2, out);
    check(same(out, "e3c47398 9cd0e8c5 d26c0b09 da958f61"), "f6, D.4");
}

int main(void)
{
    test_keys();
    test_private_key();
    test_functions();
    printf("btsmp: %d checks, %d failed\n", checks, fails);
    return fails != 0;
}

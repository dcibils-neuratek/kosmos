/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* A new Kosmos's signed statement (`user/servers/updatesign.c`). */
#include <stdio.h>
#include <string.h>

#include "crypto.h"
#include "packageskey.h"
#include "updatesign.h"

static unsigned checks, failed;
static uint8_t seed[32] = { 7, 1, 2 }, key[32], kernel[5000];
static struct update_version running = { { 0, 12, 527 } };

static void hold(enum update_verdict got, enum update_verdict want, const char *what)
{
    checks++;

    if (got != want) {
        failed++;
        printf("  FAIL  %s: %d, not %d\n", what, (int)got, (int)want);
    }
}

/* `text`, signed with the key, and checked. */
static enum update_verdict signed_text(const char *text, size_t n)
{
    struct update_version offered;
    uint8_t sig[64];

    ed25519_sign(sig, text, n, seed, key);
    return update_check(text, n, sig, key, "x86_64", &running, kernel, sizeof(kernel), &offered);
}

static size_t statement(char *out, const char *arch, const char *version, const char *bytes)
{
    uint8_t s[32];
    int n;

    sha256(kernel, sizeof(kernel), s);
    n = sprintf(out, "kosmos-system 1\narch %s\nversion %s\nbytes %s\nsha256 ", arch, version, bytes);

    for (unsigned i = 0; i < 32; i++) {
        n += sprintf(out + n, "%02x", s[i]);
    }

    return (size_t)(n + sprintf(out + n, "\n"));
}

/* The key in C is `packages.KEY` in the library at `path`. */
static void same_key(const char *path)
{
    FILE *f = fopen(path, "r");
    char line[256];
    bool found = false;

    while (f != NULL && fgets(line, sizeof(line), f) != NULL) {
        found = found || strcmp(line, "packages.KEY = \"" PACKAGES_KEY "\"\n") == 0;
    }

    if (f != NULL) {
        fclose(f);
    }

    checks++;

    if (!found) {
        failed++;
        printf("  FAIL  packageskey.h and %s hold different keys\n", path);
    }
}

int main(int argc, char **argv)
{
    static const char *const bad[] = { "0.12", "0.12.527.1", "0.012.527", "0.12.527 ", "0.12.x",
                                       "", "0.12.99999999999999999999", "-1.0.0" };
    struct update_version v, offered;
    char good[1024], text[1024];
    uint8_t sig[64], other[32] = { 9 };
    size_t n;

    for (unsigned i = 0; i < sizeof(kernel); i++) {
        kernel[i] = (uint8_t)(i * 31u);
    }

    ed25519_public(key, seed);
    n = statement(good, "x86_64", "0.12.528", "5000");
    hold(signed_text(good, n), UPDATE_GOOD, "a newer one");
    hold(signed_text(text, statement(text, "x86_64", "0.12.527", "5000")), UPDATE_GOOD, "the same version");
    hold(signed_text(text, statement(text, "x86_64", "0.13.0", "5000")), UPDATE_GOOD, "a new minor");
    hold(signed_text(text, statement(text, "x86_64", "0.12.99", "5000")), UPDATE_OLDER, "an older one");
    hold(signed_text(text, statement(text, "aarch64", "0.12.528", "5000")), UPDATE_OTHER_ARCH, "another processor's");
    hold(signed_text(text, statement(text, "x86_64", "0.12.528", "4999")), UPDATE_WRONG_BYTES, "another size");
    hold(signed_text(text, statement(text, "x86_64", "0.12.528", "05000")), UPDATE_MALFORMED, "a size with a zero");

    for (unsigned i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
        hold(signed_text(text, statement(text, "x86_64", bad[i], "5000")), UPDATE_MALFORMED, bad[i]);
        checks++;
        failed += update_version_from(bad[i], strlen(bad[i]), &v);
    }

    /* Every length short of the whole, and one byte more. */
    for (size_t at = 0; at < n; at++) {
        hold(signed_text(good, at), UPDATE_MALFORMED, "a statement cut short");
    }

    memcpy(text, good, n);
    text[n] = 'x';
    hold(signed_text(text, n + 1), UPDATE_MALFORMED, "a statement with more after it");

    /* Every bit of the signature, and every byte of the statement. */
    ed25519_sign(sig, good, n, seed, key);

    for (unsigned bit = 0; bit < 512; bit++) {
        sig[bit / 8] ^= (uint8_t)(1u << (bit % 8));
        hold(update_check(good, n, sig, key, "x86_64", &running, kernel, sizeof(kernel), &offered),
             UPDATE_UNSIGNED, "a signature with a bit changed");
        sig[bit / 8] ^= (uint8_t)(1u << (bit % 8));
    }

    for (size_t at = 0; at < n; at++) {
        good[at] ^= 1;
        hold(update_check(good, n, sig, key, "x86_64", &running, kernel, sizeof(kernel), &offered),
             UPDATE_UNSIGNED, "a statement with a byte changed");
        good[at] ^= 1;
    }

    hold(update_check(good, n, sig, other, "x86_64", &running, kernel, sizeof(kernel), &offered),
         UPDATE_UNSIGNED, "another key");
    kernel[4321] ^= 4;
    hold(update_check(good, n, sig, key, "x86_64", &running, kernel, sizeof(kernel), &offered),
         UPDATE_WRONG_BYTES, "a wrong bit in the Kosmos");

    if (argc == 2) {
        same_key(argv[1]);
    }

    if (failed) {
        printf("FAIL: %u of %u checks on a new Kosmos's statement\n", failed, checks);
        return 1;
    }

    printf("PASS: %u checks on a new Kosmos's statement: its signature, its version, its processor "
           "and its bytes\n", checks);
    return 0;
}

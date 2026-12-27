/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Signs a file with an Ed25519 key, by the Crypto Kit's own code.
 *
 *     signfile public KEY         prints the key's public half
 *     signfile sign KEY FILE      prints the signature of FILE
 *
 * KEY is a file of 64 hexadecimal digits, the 32-byte seed. Both print
 * hexadecimal. `tools/packages_release.py` runs it.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "crypto.h"

static void print_hex(const uint8_t *bytes, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        printf("%02x", bytes[i]);
    }
    printf("\n");
}

/* Reads the seed. Returns 0, or -1 when the file does not hold one. */
static int read_seed(const char *path, uint8_t seed[32])
{
    FILE *f = fopen(path, "r");

    if (f == NULL) {
        return -1;
    }
    for (int i = 0; i < 32; i++) {
        unsigned byte;

        if (fscanf(f, "%2x", &byte) != 1) {
            fclose(f);
            return -1;
        }
        seed[i] = (uint8_t)byte;
    }
    fclose(f);
    return 0;
}

/* Reads a whole file. Returns its bytes, which the caller frees, or NULL. */
static uint8_t *read_all(const char *path, size_t *size)
{
    FILE *f = fopen(path, "rb");
    uint8_t *data = NULL;
    long n;

    if (f == NULL) {
        return NULL;
    }
    if (fseek(f, 0, SEEK_END) == 0 && (n = ftell(f)) >= 0) {
        rewind(f);
        data = malloc((size_t)n + 1);
        if (data != NULL && fread(data, 1, (size_t)n, f) != (size_t)n) {
            free(data);
            data = NULL;
        }
        *size = (size_t)n;
    }
    fclose(f);
    return data;
}

int main(int argc, char **argv)
{
    uint8_t seed[32], pub[32], sig[64];

    if (argc < 3 || read_seed(argv[2], seed) != 0) {
        fprintf(stderr, "usage: signfile public KEY | sign KEY FILE\n");
        return 2;
    }
    ed25519_public(pub, seed);

    if (strcmp(argv[1], "public") == 0) {
        print_hex(pub, sizeof pub);
        return 0;
    }
    if (strcmp(argv[1], "sign") == 0 && argc == 4) {
        size_t size = 0;
        uint8_t *data = read_all(argv[3], &size);

        if (data == NULL) {
            fprintf(stderr, "signfile: %s could not be read\n", argv[3]);
            return 1;
        }
        ed25519_sign(sig, data, size, seed, pub);
        free(data);
        print_hex(sig, sizeof sig);
        return 0;
    }
    return 2;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* A new Kosmos's signed statement. See `updatesign.h`. */
#include "updatesign.h"

#include <string.h>

#include "crypto.h"

struct text {
    const char *at;
    size_t left;
};

/* A number of up to nineteen digits, with no sign and no needless zero. */
static bool number(struct text *t, uint64_t *out)
{
    size_t n = 0;

    *out = 0;

    while (n < t->left && t->at[n] >= '0' && t->at[n] <= '9') {
        if (n == 19) {
            return false;
        }

        *out = *out * 10u + (uint64_t)(t->at[n++] - '0');
    }

    if (n == 0 || (n > 1 && t->at[0] == '0')) {
        return false;
    }

    t->at += n;
    t->left -= n;
    return true;
}

static bool character(struct text *t, char c)
{
    if (t->left == 0 || *t->at != c) {
        return false;
    }

    t->at++;
    t->left--;
    return true;
}

/* The next line's value, when the line begins with `name` and a space. */
static bool line(struct text *t, const char *name, struct text *value)
{
    size_t n = strlen(name);
    const char *end;

    if (t->left < n || memcmp(t->at, name, n) != 0) {
        return false;
    }

    t->at += n;
    t->left -= n;

    if (!character(t, ' ') || (end = memchr(t->at, '\n', t->left)) == NULL) {
        return false;
    }

    value->at = t->at;
    value->left = (size_t)(end - t->at);
    t->left -= value->left + 1;
    t->at = end + 1;
    return true;
}

static bool is(const struct text *t, const char *word)
{
    return t->left == strlen(word) && memcmp(t->at, word, t->left) == 0;
}

static bool sum(const struct text *t, uint8_t out[32])
{
    if (t->left != 64) {
        return false;
    }

    for (unsigned i = 0; i < 64; i++) {
        char c = t->at[i];
        unsigned v;

        if (c >= '0' && c <= '9') {
            v = (unsigned)(c - '0');
        } else if (c >= 'a' && c <= 'f') {
            v = (unsigned)(c - 'a') + 10u;
        } else {
            return false;
        }

        out[i / 2] = (uint8_t)(i % 2 == 0 ? v << 4 : out[i / 2] | v);
    }

    return true;
}

bool update_version_from(const char *text, size_t length, struct update_version *out)
{
    struct text t = { text, length };

    for (unsigned i = 0; i < 3; i++) {
        uint64_t v;

        if ((i > 0 && !character(&t, '.')) || !number(&t, &v) || v > UINT32_MAX) {
            return false;
        }

        out->part[i] = (uint32_t)v;
    }

    return t.left == 0;
}

int update_version_order(const struct update_version *a, const struct update_version *b)
{
    for (unsigned i = 0; i < 3; i++) {
        if (a->part[i] != b->part[i]) {
            return a->part[i] < b->part[i] ? -1 : 1;
        }
    }

    return 0;
}

enum update_verdict update_check(const char *statement, size_t length,
                                 const uint8_t signature[64], const uint8_t key[32],
                                 const char *arch, const struct update_version *running,
                                 const uint8_t *kernel, uint64_t bytes,
                                 struct update_version *offered)
{
    struct text t = { statement, length }, value, size;
    uint8_t want[32], got[32];
    uint64_t said;

    if (length > UPDATE_STATEMENT_MOST
        || ed25519_verify(signature, statement, length, key) != 0) {
        return UPDATE_UNSIGNED;
    }

    if (!line(&t, "kosmos-system", &value) || !is(&value, "1")
        || !line(&t, "arch", &value)) {
        return UPDATE_MALFORMED;
    }

    if (!is(&value, arch)) {
        return UPDATE_OTHER_ARCH;
    }

    if (!line(&t, "version", &value) || !update_version_from(value.at, value.left, offered)
        || !line(&t, "bytes", &size) || !number(&size, &said) || size.left != 0
        || !line(&t, "sha256", &value) || !sum(&value, want) || t.left != 0) {
        return UPDATE_MALFORMED;
    }

    if (update_version_order(offered, running) < 0) {
        return UPDATE_OLDER;
    }

    if (said != bytes) {
        return UPDATE_WRONG_BYTES;
    }

    sha256(kernel, (size_t)bytes, got);
    return memcmp(want, got, sizeof(want)) == 0 ? UPDATE_GOOD : UPDATE_WRONG_BYTES;
}

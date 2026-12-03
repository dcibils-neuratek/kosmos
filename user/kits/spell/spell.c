/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Spelling Kit** (`docs/office.md` O3): a word looked up in a word
 * graph, a paragraph's misspelled words found, and suggestions found by
 * walking the graph with two edits to spend. `spell.h` has the file and
 * the rules; this is the code over them.
 *
 * Freestanding and allocation-free: everything it holds is in the caller's
 * structures or on its stack, so it runs inside any process and on the Mac
 * in `tools/test_spell.c` alike. `spell_kosmos.c` is its Lua door.
 */

#include "spell.h"

#define E_SYMBOL    0xffu
#define E_LAST      (1u << 8)
#define E_END       (1u << 9)
#define E_NOSUGGEST (1u << 10)
#define E_SHIFT     11u

#define BAD_CP      0xffffffffu

/* ------------------------------------------------------------------ */
/* Bytes                                                              */
/* ------------------------------------------------------------------ */

static uint32_t le32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 |
           (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static uint32_t edge_at(const struct spell_dict *d, uint32_t i)
{
    return le32(d->edges + 4u * i);
}

static uint32_t alpha_at(const struct spell_dict *d, uint32_t i)
{
    return le32(d->alphabet + 4u * i);
}

/* One character of UTF-8 at `s[i]`: its code point in *cp, BAD_CP when the
 * bytes there are not a well-formed character, and how many bytes it took
 * (one, for a malformed one, so a reader always moves on). */
static size_t utf8_at(const uint8_t *s, size_t len, size_t i, uint32_t *cp)
{
    uint32_t c = s[i], min;
    size_t n, k;

    if (c < 0x80) {
        *cp = c;
        return 1;
    }
    if (c >= 0xc2 && c <= 0xdf) {
        n = 2; c &= 0x1f; min = 0x80;
    } else if (c >= 0xe0 && c <= 0xef) {
        n = 3; c &= 0x0f; min = 0x800;
    } else if (c >= 0xf0 && c <= 0xf4) {
        n = 4; c &= 0x07; min = 0x10000;
    } else {
        *cp = BAD_CP;
        return 1;
    }
    if (len - i < n) {
        *cp = BAD_CP;
        return 1;
    }
    for (k = 1; k < n; k++) {
        if ((s[i + k] & 0xc0) != 0x80) {
            *cp = BAD_CP;
            return 1;
        }
        c = c << 6 | (s[i + k] & 0x3f);
    }
    if (c < min || c > 0x10ffff || (c >= 0xd800 && c <= 0xdfff)) {
        *cp = BAD_CP;
        return 1;
    }
    *cp = c;
    return n;
}

static size_t utf8_put(char *out, uint32_t c)
{
    if (c < 0x80) {
        out[0] = (char)c;
        return 1;
    }
    if (c < 0x800) {
        out[0] = (char)(0xc0 | c >> 6);
        out[1] = (char)(0x80 | (c & 0x3f));
        return 2;
    }
    if (c < 0x10000) {
        out[0] = (char)(0xe0 | c >> 12);
        out[1] = (char)(0x80 | (c >> 6 & 0x3f));
        out[2] = (char)(0x80 | (c & 0x3f));
        return 3;
    }
    out[0] = (char)(0xf0 | c >> 18);
    out[1] = (char)(0x80 | (c >> 12 & 0x3f));
    out[2] = (char)(0x80 | (c >> 6 & 0x3f));
    out[3] = (char)(0x80 | (c & 0x3f));
    return 4;
}

/* ------------------------------------------------------------------ */
/* Characters                                                         */
/* ------------------------------------------------------------------ */

static int is_digit(uint32_t c)
{
    return c >= '0' && c <= '9';
}

static int is_letter(uint32_t c)
{
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
        return 1;
    }
    if (c == 0xaa || c == 0xb5 || c == 0xba) {
        return 1;
    }
    if (c >= 0xc0 && c <= 0x24f) {
        return c != 0xd7 && c != 0xf7;
    }
    if (c >= 0x300 && c <= 0x36f) {
        return 1;                /* combining accents stay inside a word */
    }
    if (c >= 0x370 && c <= 0x3ff) {
        return c != 0x37e && c != 0x387;   /* Greek, but its punctuation */
    }
    return c >= 0x400 && c <= 0x52f;       /* Cyrillic */
}

static int is_apostrophe(uint32_t c)
{
    return c == '\'' || c == 0x2019;
}

static int is_hyphen(uint32_t c)
{
    return c == '-' || c == 0x2010;
}

static uint32_t to_lower(uint32_t c)
{
    if (c >= 'A' && c <= 'Z') {
        return c + 32;
    }
    if (c < 0xc0) {
        return c;
    }
    if (c <= 0xde) {
        return c == 0xd7 ? c : c + 32;
    }
    if (c >= 0x100 && c <= 0x137) {
        return c | 1;
    }
    if (c >= 0x139 && c <= 0x148) {
        return (c & 1) ? c + 1 : c;
    }
    if (c >= 0x14a && c <= 0x177) {
        return c | 1;
    }
    if (c == 0x178) {
        return 0xff;
    }
    if (c >= 0x179 && c <= 0x17e) {
        return (c & 1) ? c + 1 : c;
    }
    if (c >= 0x391 && c <= 0x3a9 && c != 0x3a2) {
        return c + 32;
    }
    if (c >= 0x410 && c <= 0x42f) {
        return c + 32;
    }
    if (c >= 0x400 && c <= 0x40f) {
        return c + 80;
    }
    return c;
}

static uint32_t to_upper(uint32_t c)
{
    if (c >= 'a' && c <= 'z') {
        return c - 32;
    }
    if (c < 0xe0) {
        return c;
    }
    if (c <= 0xfe) {
        return c == 0xf7 ? c : c - 32;
    }
    if (c == 0xff) {
        return 0x178;
    }
    if (c >= 0x100 && c <= 0x137) {
        return c & ~1u;
    }
    if (c >= 0x139 && c <= 0x148) {
        return (c & 1) ? c : c - 1;
    }
    if (c >= 0x14a && c <= 0x177) {
        return c & ~1u;
    }
    if (c >= 0x179 && c <= 0x17e) {
        return (c & 1) ? c : c - 1;
    }
    if (c >= 0x3b1 && c <= 0x3c9 && c != 0x3c2) {
        return c - 32;
    }
    if (c >= 0x430 && c <= 0x44f) {
        return c - 32;
    }
    if (c >= 0x450 && c <= 0x45f) {
        return c - 80;
    }
    return c;
}

static int is_upper(uint32_t c)
{
    return to_lower(c) != c;
}

/* A lower-case letter without its accent: what "a missing accent" means. */
static uint32_t bare(uint32_t c)
{
    static const char latin1[] =   /* U+00E0 to U+00FF, lower case */
        "aaaaaaaceeeeiiii" "dnooooo/ouuuuyty";

    c = to_lower(c);
    if (c >= 0xe0 && c <= 0xff) {
        return (uint32_t)(unsigned char)latin1[c - 0xe0];
    }
    return c;
}

/* Where a key is on a QWERTY board, with Ñ beside L as Spanish boards put
 * it: row and column, or -1. */
static int key_place(uint32_t c, int *row, int *col)
{
    static const char *const rows[3] = { "qwertyuiop", "asdfghjkl", "zxcvbnm" };
    int r, k;

    c = to_lower(c);
    if (c == 0xf1) {
        *row = 1;
        *col = 9;
        return 0;
    }
    for (r = 0; r < 3; r++) {
        for (k = 0; rows[r][k]; k++) {
            if ((uint32_t)(unsigned char)rows[r][k] == c) {
                *row = r;
                *col = k;
                return 0;
            }
        }
    }
    return -1;
}

static int keys_touch(uint32_t a, uint32_t b)
{
    int ra, ca, rb, cb;

    if (key_place(a, &ra, &ca) < 0 || key_place(b, &rb, &cb) < 0) {
        return 0;
    }
    if (ra == rb) {
        return ca - cb == 1 || cb - ca == 1;
    }
    /* A key touches the two above it: the one over it and the one to the
     * right of that. */
    if (rb == ra + 1) {
        return cb == ca || cb == ca - 1;
    }
    if (ra == rb + 1) {
        return ca == cb || ca == cb - 1;
    }
    return 0;
}

/* What changing typed letter `a` for the dictionary's `b` costs. A
 * capital typed where the dictionary has a small letter costs nothing,
 * since that is how a sentence starts; a small letter typed where the
 * dictionary has a capital costs a slip, so "brwon" is nearer to "brown"
 * than to "Brown", and "paris" still finds "Paris". */
static unsigned change_cost(uint32_t a, uint32_t b)
{
    if (a == b || to_lower(a) == b) {
        return 0;
    }
    if (bare(a) == bare(b) || keys_touch(a, b)) {
        return 1;
    }
    return 2;
}

/* ------------------------------------------------------------------ */
/* The graph                                                          */
/* ------------------------------------------------------------------ */

int spell_open(struct spell_dict *d, const void *bytes, size_t length)
{
    const uint8_t *p = bytes;
    uint64_t need;
    uint32_t i, prev = 0;

    if (length < 32) {
        return SPELL_ESHORT;
    }
    if (p[0] != 'K' || p[1] != 'D' || p[2] != '0' || p[3] != '1') {
        return SPELL_EMAGIC;
    }
    d->nedges = le32(p + 4);
    d->root = le32(p + 8);
    d->words = le32(p + 12);
    d->nalpha = le32(p + 16);
    if (d->nalpha == 0 || d->nalpha > 255 || d->nedges == 0) {
        return SPELL_EMAGIC;
    }
    need = 32u + 4u * (uint64_t)d->nalpha + 4u * (uint64_t)d->nedges;
    if (need > length) {
        return SPELL_ESHORT;
    }
    for (i = 0; i < SPELL_TAG_MAX && p[20 + i]; i++) {
        d->tag[i] = (char)p[20 + i];
    }
    d->tag[i] = '\0';
    d->alphabet = p + 32;
    d->edges = d->alphabet + 4u * d->nalpha;

    for (i = 0; i < d->nalpha; i++) {
        uint32_t c = alpha_at(d, i);

        if ((i > 0 && c <= prev) || c > 0x10ffff) {
            return SPELL_EBROKEN;
        }
        prev = c;
    }
    if (d->root >= d->nedges) {
        return SPELL_EBROKEN;
    }
    /* Every edge's symbol in the alphabet and its target inside, and the
     * last edge a node's last: then no walk can leave the array. */
    for (i = 1; i < d->nedges; i++) {
        uint32_t e = edge_at(d, i);

        if ((e & E_SYMBOL) == 0 || (e & E_SYMBOL) > d->nalpha ||
            (e >> E_SHIFT) >= d->nedges) {
            return SPELL_EBROKEN;
        }
    }
    if (d->nedges > 1 && !(edge_at(d, d->nedges - 1) & E_LAST)) {
        return SPELL_EBROKEN;
    }
    return SPELL_OK;
}

/* The symbol for code point `c`, or 0 when no word holds it. */
static uint32_t symbol_of(const struct spell_dict *d, uint32_t c)
{
    uint32_t lo = 0, hi = d->nalpha;

    while (lo < hi) {
        uint32_t mid = (lo + hi) / 2, m = alpha_at(d, mid);

        if (m == c) {
            return mid + 1;
        }
        if (m < c) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return 0;
}

/* Whether the graph holds exactly these characters. */
static int lookup(const struct spell_dict *d, const uint32_t *w, size_t n)
{
    uint32_t node = d->root, e = 0;
    size_t i;

    if (n == 0 || node == 0) {
        return 0;
    }
    for (i = 0; i < n; i++) {
        uint32_t want = symbol_of(d, w[i]), at;

        if (want == 0 || node == 0) {
            return 0;
        }
        for (at = node;; at++) {
            uint32_t s;

            e = edge_at(d, at);
            s = e & E_SYMBOL;
            if (s == want) {
                break;
            }
            if (s > want || (e & E_LAST)) {
                return 0;
            }
        }
        node = e >> E_SHIFT;
    }
    return (e & E_END) != 0;
}

/* ------------------------------------------------------------------ */
/* Checking                                                           */
/* ------------------------------------------------------------------ */

enum { CASE_AS_IS, CASE_CAPITAL, CASE_CAPITALS };

static int case_of(const uint32_t *w, size_t n)
{
    size_t i, letters = 0, upper = 0;
    int first = 0;

    for (i = 0; i < n; i++) {
        if (is_letter(w[i]) && to_lower(w[i]) != to_upper(w[i])) {
            letters++;
            if (is_upper(w[i])) {
                upper++;
                if (letters == 1) {
                    first = 1;
                }
            }
        }
    }
    if (upper == 0) {
        return CASE_AS_IS;
    }
    if (first && upper == 1) {
        return CASE_CAPITAL;
    }
    if (upper == letters) {
        return CASE_CAPITALS;
    }
    return CASE_AS_IS;
}

/* A word's characters, with U+2019 read as an apostrophe (Hunspell's
 * ICONV). Returns how many, or SPELL_MAX_WORD + 1 when there are more;
 * *digit says whether one was a digit. */
static size_t decode_word(const char *word, size_t len, uint32_t *w, int *digit)
{
    const uint8_t *s = (const uint8_t *)word;
    size_t i = 0, n = 0;

    *digit = 0;
    while (i < len) {
        uint32_t c;

        i += utf8_at(s, len, i, &c);
        if (n == SPELL_MAX_WORD) {
            return SPELL_MAX_WORD + 1;
        }
        if (c == 0x2019) {
            c = '\'';
        }
        if (is_digit(c)) {
            *digit = 1;
        }
        w[n++] = c;
    }
    return n;
}

static int check_chars(const struct spell_dict *d, uint32_t *w, size_t n)
{
    int kind = case_of(w, n);
    size_t i;

    if (lookup(d, w, n)) {
        return 1;
    }
    if (kind == CASE_AS_IS) {
        return 0;
    }
    /* All lower case: "Walked" as "walked", "WALKED" too. */
    for (i = 0; i < n; i++) {
        w[i] = to_lower(w[i]);
    }
    if (lookup(d, w, n)) {
        return 1;
    }
    if (kind == CASE_CAPITALS) {
        /* Capitalised: "PARIS" as "Paris". */
        for (i = 0; i < n; i++) {
            if (is_letter(w[i])) {
                w[i] = to_upper(w[i]);
                break;
            }
        }
        return lookup(d, w, n);
    }
    return 0;
}

int spell_check(const struct spell_dict *d, const char *word, size_t len)
{
    uint32_t w[SPELL_MAX_WORD];
    int digit;
    size_t n = decode_word(word, len, w, &digit);

    if (digit) {
        return 1;
    }
    if (n > SPELL_MAX_WORD || n == 0) {
        return 0;
    }
    return check_chars(d, w, n);
}

/* The character at `i` and the one after it, without moving. */
static uint32_t peek(const uint8_t *s, size_t len, size_t i, size_t *next)
{
    uint32_t c;

    if (i >= len) {
        *next = len;
        return BAD_CP;
    }
    *next = i + utf8_at(s, len, i, &c);
    return c;
}

static int word_char(uint32_t c)
{
    return c != BAD_CP && (is_letter(c) || is_digit(c));
}

size_t spell_words(const struct spell_dict *d, const char *text, size_t len,
                   spell_found_fn found, void *ctx)
{
    const uint8_t *s = (const uint8_t *)text;
    size_t i = 0, count = 0;

    while (i < len) {
        size_t start, end, next, after;
        int hyphens = 0, digit = 0;
        uint32_t c = peek(s, len, i, &next);

        if (!word_char(c)) {
            i = next;
            continue;
        }
        /* A word: letters and digits, and an apostrophe or a hyphen with
         * one of those on both sides. */
        start = i;
        end = next;
        if (is_digit(c)) {
            digit = 1;
        }
        for (;;) {
            c = peek(s, len, end, &next);
            if (word_char(c)) {
                digit |= is_digit(c);
                end = next;
                continue;
            }
            if ((is_apostrophe(c) || is_hyphen(c)) &&
                word_char(peek(s, len, next, &after))) {
                hyphens += is_hyphen(c);
                end = next;
                continue;
            }
            break;
        }
        i = end;
        if (digit) {
            continue;
        }

        if (!spell_check(d, text + start, end - start)) {
            if (hyphens == 0) {
                struct spell_span sp = { start, end - start };

                found(ctx, &sp);
                count++;
            } else {
                /* A compound the graph does not have: its parts. */
                size_t a = start, k = start;

                while (k <= end) {
                    c = k < end ? peek(s, len, k, &next) : BAD_CP;
                    if (k == end || is_hyphen(c)) {
                        if (!spell_check(d, text + a, k - a)) {
                            struct spell_span sp = { a, k - a };

                            found(ctx, &sp);
                            count++;
                        }
                        if (k == end) {
                            break;
                        }
                        a = next;
                    }
                    k = next;
                }
            }
        }
    }
    return count;
}

/* ------------------------------------------------------------------ */
/* Suggestions                                                        */
/* ------------------------------------------------------------------ */

#define BUDGET      4u           /* two edits, or more cheap ones */
#define EDIT        2u
#define SWAP        1u           /* two neighbours swapped: one slip */
#define DEPTH_MAX   (SPELL_MAX_WORD + BUDGET / EDIT)

struct walk {
    const struct spell_dict *d;
    uint32_t                 in[SPELL_MAX_WORD];
    size_t                   n;
    int                      kind;
    uint32_t                 path[DEPTH_MAX];
    uint8_t                  rows[DEPTH_MAX + 1][SPELL_MAX_WORD + 1];
    struct spell_suggestion *out;
    size_t                   max, have;
    unsigned                 rank[SPELL_MAX_SUGGEST];
};

static unsigned gap(size_t a, size_t b)
{
    return (unsigned)(a > b ? a - b : b - a);
}

/* `path[0..depth)` as UTF-8 in the case the typed word was in. */
static size_t spell_out(const struct walk *w, size_t depth, char *buf)
{
    size_t i, at = 0;
    int first = 1;

    for (i = 0; i < depth; i++) {
        uint32_t c = w->path[i];

        if (w->kind == CASE_CAPITALS || (w->kind == CASE_CAPITAL && first)) {
            c = to_upper(c);
        }
        if (is_letter(c)) {
            first = 0;
        }
        at += utf8_put(buf + at, c);
    }
    buf[at] = '\0';
    return at;
}

static int same_text(const char *a, const char *b)
{
    while (*a && *a == *b) {
        a++;
        b++;
    }
    return *a == *b;
}

/* Whether the candidate is the typed word's letters, in another order or
 * with other accents. */
static unsigned same_letters(const struct walk *w, size_t depth)
{
    uint8_t used[SPELL_MAX_WORD] = { 0 };
    size_t i, j;

    if (depth != w->n) {
        return 0;
    }
    for (i = 0; i < depth; i++) {
        for (j = 0; j < w->n; j++) {
            if (!used[j] && bare(w->in[j]) == bare(w->path[i])) {
                used[j] = 1;
                break;
            }
        }
        if (j == w->n) {
            return 0;
        }
    }
    return 1;
}

/*
 * A candidate's rank, lower first: its cost; then whether it is the typed
 * letters rearranged or accented ("teh": "the" before "ten"; "exito":
 * "éxito" before "edito"); then how far its length is from the typed
 * word's; then whether it starts with the same letter, accents aside.
 * Equals keep the order they were found in, which is the alphabet's.
 */
static unsigned rank_of(const struct walk *w, size_t depth, unsigned cost)
{
    unsigned lgap = gap(depth, w->n);

    return cost << 12 | (same_letters(w, depth) ? 0u : 1u) << 11 |
           (lgap > 63 ? 63u : lgap) << 1 | (bare(w->path[0]) != bare(w->in[0]));
}

static void offer(struct walk *w, size_t depth, unsigned cost)
{
    char text[SPELL_MAX_WORD * 4 + 1];
    unsigned rank = rank_of(w, depth, cost);
    size_t i, at;

    spell_out(w, depth, text);

    /* Recased, two words can read the same ("paris", "Paris"): one. */
    for (i = 0; i < w->have; i++) {
        if (same_text(w->out[i].word, text)) {
            if (w->rank[i] <= rank) {
                return;
            }
            for (; i + 1 < w->have; i++) {
                w->out[i] = w->out[i + 1];
                w->rank[i] = w->rank[i + 1];
            }
            w->have--;
            break;
        }
    }

    for (at = w->have; at > 0 && w->rank[at - 1] > rank; at--) {
    }
    if (at >= w->max) {
        return;
    }
    if (w->have == w->max) {
        w->have--;
    }
    for (i = w->have; i > at; i--) {
        w->out[i] = w->out[i - 1];
        w->rank[i] = w->rank[i - 1];
    }
    for (i = 0; text[i]; i++) {
        w->out[at].word[i] = text[i];
    }
    w->out[at].word[i] = '\0';
    w->out[at].cost = cost;
    w->rank[at] = rank;
    w->have++;
}

/* Whether the candidate is the word as typed (in the case it was read in). */
static int typed(const struct walk *w, size_t depth)
{
    size_t i;

    if (depth != w->n) {
        return 0;
    }
    for (i = 0; i < depth; i++) {
        if (w->path[i] != w->in[i]) {
            return 0;
        }
    }
    return 1;
}

/* The worst a candidate can do before it is no longer worth following. */
static unsigned cap8(unsigned v)
{
    return v > 255 ? 255 : v;
}

static void walk_node(struct walk *w, uint32_t node, size_t depth)
{
    const uint8_t *up = w->rows[depth];
    uint32_t at;

    if (node == 0 || depth >= DEPTH_MAX) {
        return;
    }
    for (at = node;; at++) {
        uint32_t e = edge_at(w->d, at);
        uint32_t c = alpha_at(w->d, (e & E_SYMBOL) - 1);
        uint8_t *row = w->rows[depth + 1];
        unsigned best;
        size_t j;

        w->path[depth] = c;
        /* One more letter of the candidate against every prefix of the
         * typed word: Damerau-Levenshtein, one row at a time. */
        /* A letter the typist left out is one slip, as a neighbouring key
         * is: "brwn" offers "brown" beside "bran", where at two it fell
         * below six words one key away (x86-writeapp, 3 December 2026). It
         * costs walking more of the graph - suggestions for "definately"
         * from 1.5 to 6.5 ms on the Mac, and they are asked for only on a
         * press. A doubled letter dropped is one slip too (ocurred). */
        unsigned add = SWAP;

        row[0] = (uint8_t)cap8(up[0] + add);
        best = row[0];
        for (j = 1; j <= w->n; j++) {
            unsigned v = up[j] + add;                   /* a letter added */
            unsigned drop = j > 1 &&
                            to_lower(w->in[j - 1]) == to_lower(w->in[j - 2]) ? SWAP : EDIT;

            if (row[j - 1] + drop < v) {
                v = row[j - 1] + drop;                  /* a letter dropped */
            }
            if (up[j - 1] + change_cost(w->in[j - 1], c) < v) {
                v = up[j - 1] + change_cost(w->in[j - 1], c);
            }
            if (depth > 0 && j > 1 &&
                to_lower(w->in[j - 1]) == to_lower(w->path[depth - 1]) &&
                to_lower(w->in[j - 2]) == to_lower(c) &&
                to_lower(w->in[j - 1]) != to_lower(c) &&
                w->rows[depth - 1][j - 2] + SWAP < v) {
                v = w->rows[depth - 1][j - 2] + SWAP;   /* two swapped */
            }
            row[j] = (uint8_t)cap8(v);
            if (row[j] < best) {
                best = row[j];
            }
        }
        if ((e & E_END) && !(e & E_NOSUGGEST) && row[w->n] <= BUDGET &&
            !typed(w, depth + 1)) {
            offer(w, depth + 1, row[w->n]);
        }
        if (best <= BUDGET) {
            walk_node(w, e >> E_SHIFT, depth + 1);
        }
        if (e & E_LAST) {
            break;
        }
    }
}

size_t spell_suggest(const struct spell_dict *d, const char *word, size_t len,
                     struct spell_suggestion *out, size_t max)
{
    struct walk w;
    int digit;
    size_t j;

    if (max > SPELL_MAX_SUGGEST) {
        max = SPELL_MAX_SUGGEST;
    }
    w.n = decode_word(word, len, w.in, &digit);
    if (max == 0 || w.n == 0 || w.n > SPELL_MAX_WORD || d->root == 0) {
        return 0;
    }
    w.d = d;
    w.out = out;
    w.max = max;
    w.have = 0;
    w.kind = case_of(w.in, w.n);
    for (j = 0; j <= w.n; j++) {
        w.rows[0][j] = (uint8_t)cap8((unsigned)j * EDIT);
    }
    walk_node(&w, d->root, 0);
    return w.have;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Spelling Kit, held on the Mac** (`user/kits/spell/`,
 * `docs/office.md` O3): the graphs `tools/dic2kd.py` made of LibreOffice's
 * en_US and es_ES dictionaries, read as the kit reads them in the system.
 *
 *   test_spell <en-US.kd> <es.kd> [en:<words> | es:<words>]...
 *
 * Words made for it, the forms each kind of affix rule makes, the rules of
 * case, apostrophes and hyphens, a paragraph's misspelled words found at
 * their bytes - the last with no space after it - suggestions worked by
 * hand, and damaged graphs refused. Each further argument is a word list,
 * one a line (`dic2kd.py --words`), every one of which must be found: run
 * by hand when a dictionary changes, since 660,000 lookups are slower than
 * the rest of the test together.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "spell.h"

static int failures;

#define CHECK(cond, ...) do { \
    if (!(cond)) { \
        failures++; \
        printf("FAIL %s:%d: ", __FILE__, __LINE__); \
        printf(__VA_ARGS__); \
        printf("\n"); \
    } \
} while (0)

static uint8_t *slurp(const char *path, size_t *len)
{
    FILE *f = fopen(path, "rb");
    uint8_t *buf;
    long n;

    if (f == NULL) {
        perror(path);
        exit(2);
    }
    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    buf = malloc((size_t)n + 1);
    if (buf == NULL || fread(buf, 1, (size_t)n, f) != (size_t)n) {
        perror(path);
        exit(2);
    }
    fclose(f);
    *len = (size_t)n;
    return buf;
}

static double now(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

static int known(const struct spell_dict *d, const char *w)
{
    return spell_check(d, w, strlen(w));
}

static void all_known(const struct spell_dict *d, const char *const *words)
{
    for (; *words; words++) {
        CHECK(known(d, *words), "%s: \"%s\" should be right", d->tag, *words);
    }
}

static void all_wrong(const struct spell_dict *d, const char *const *words)
{
    for (; *words; words++) {
        CHECK(!known(d, *words), "%s: \"%s\" should be wrong", d->tag, *words);
    }
}

/* The misspelled words of `text`, as "word|word|". */
struct spans {
    const char *text;
    char        out[512];
};

static void collect(void *ctx, const struct spell_span *sp)
{
    struct spans *s = ctx;
    size_t n = strlen(s->out);

    if (n + sp->len + 2 < sizeof s->out) {
        memcpy(s->out + n, s->text + sp->at, sp->len);
        s->out[n + sp->len] = '|';
        s->out[n + sp->len + 1] = '\0';
    }
}

static void paragraph(const struct spell_dict *d, const char *text,
                      const char *want)
{
    struct spans s;

    s.text = text;
    s.out[0] = '\0';
    spell_words(d, text, strlen(text), collect, &s);
    CHECK(strcmp(s.out, want) == 0, "%s: in \"%s\" found \"%s\", wanted \"%s\"",
          d->tag, text, s.out, want);
}

/* Whether `want` is among the first `within` suggestions for `typed`. */
static void suggests(const struct spell_dict *d, const char *typed,
                     const char *want, size_t within)
{
    struct spell_suggestion out[SPELL_MAX_SUGGEST];
    size_t n = spell_suggest(d, typed, strlen(typed), out, 6), i;
    char got[512] = "";

    for (i = 0; i < n; i++) {
        if (strcmp(out[i].word, want) == 0 && i < within) {
            return;
        }
        strcat(got, out[i].word);
        strcat(got, " ");
    }
    CHECK(0, "%s: \"%s\" should suggest \"%s\" in the first %zu, got: %s",
          d->tag, typed, want, within, got);
}

static void refused(void)
{
    uint8_t *bad;
    struct spell_dict d;
    /* A real little graph: "a", "ab", from dic2kd's layout by hand. Root
     * at edge 1: 'a' END, last, -> edge 2: 'b' END, last, no node. */
    static const uint8_t tiny[] = {
        'K', 'D', '0', '1',  3, 0, 0, 0,  1, 0, 0, 0,  2, 0, 0, 0,
        2, 0, 0, 0,  't', 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        'a', 0, 0, 0,  'b', 0, 0, 0,
        0, 0, 0, 0,                                   /* edge 0 */
        1, 0x13, 0, 0,                                /* 'a' LAST END -> 2 */
        2, 3, 0, 0,                                   /* 'b' LAST END */
    };

    CHECK(spell_open(&d, tiny, sizeof tiny) == SPELL_OK, "the tiny graph opens");
    CHECK(known(&d, "a") && known(&d, "ab") && !known(&d, "b") &&
          !known(&d, "abb") && !known(&d, ""), "the tiny graph's words");

    bad = malloc(sizeof tiny);
    memcpy(bad, tiny, sizeof tiny);
    bad[0] = 'X';
    CHECK(spell_open(&d, bad, sizeof tiny) == SPELL_EMAGIC, "bad magic refused");
    CHECK(spell_open(&d, tiny, sizeof tiny - 1) == SPELL_ESHORT, "short refused");
    CHECK(spell_open(&d, tiny, 10) == SPELL_ESHORT, "a header cut short refused");
    memcpy(bad, tiny, sizeof tiny);
    bad[sizeof tiny - 2] = 0x40;                  /* 'b' points past the end */
    CHECK(spell_open(&d, bad, sizeof tiny) == SPELL_EBROKEN, "edge outside refused");
    memcpy(bad, tiny, sizeof tiny);
    bad[sizeof tiny - 4] = 9;                     /* a symbol not in the alphabet */
    CHECK(spell_open(&d, bad, sizeof tiny) == SPELL_EBROKEN, "bad symbol refused");
    memcpy(bad, tiny, sizeof tiny);
    bad[sizeof tiny - 3] = 2;                     /* the last node never ends */
    CHECK(spell_open(&d, bad, sizeof tiny) == SPELL_EBROKEN, "endless node refused");
    free(bad);
}

static void english(const struct spell_dict *d)
{
    static const char *const right[] = {
        /* stems */
        "walk", "the", "receive", "definitely", "color", "children", "dog",
        /* suffixes: D, G, S, N, ... */
        "walked", "walking", "walks", "happily", "happiness", "creation",
        /* prefixes: A re-, U un-, I in- */
        "rework", "unhappy", "inactive",
        /* the cross product: a prefix and a suffix */
        "reworked", "unhappiness", "reworking",
        /* apostrophes, straight and typographic (ICONV) */
        "Aaron's", "I'd", "don't", "cat's", "don\xe2\x80\x99t",
        /* case */
        "Walked", "WALKED", "Paris", "PARIS", "I", "THE",
        /* digits are not checked */
        "1st", "MP3", "2026",
        NULL,
    };
    static const char *const wrong[] = {
        "teh", "recieve", "definately", "wlak", "walkd", "colour",
        "paris", "wAlked", "WaLkEd", "unwalk", "dont", "",
        NULL,
    };

    all_known(d, right);
    all_wrong(d, wrong);

    paragraph(d, "The quick brwon fox jumpd over teh lazy dog.",
              "brwon|jumpd|teh|");
    paragraph(d, "It\xe2\x80\x99s Aaron's cat's toy, 'quoted', and the dogs' bowls.", "");
    paragraph(d, "A well-known well-knwon mother-in-law.", "knwon|");
    paragraph(d, "MP3 players from 2026 came 1st and 22nd.", "");
    paragraph(d, "I like the colr", "colr|");
    paragraph(d, "colr", "colr|");
    paragraph(d, "", "");
    paragraph(d, "--- ... '' -", "");
    paragraph(d, "caf\xff\xfe word \xc3 wrod", "caf|wrod|");
    paragraph(d, "WALKED Walked wAlked", "wAlked|");

    suggests(d, "teh", "the", 1);
    suggests(d, "recieve", "receive", 1);
    suggests(d, "wlak", "walk", 1);
    suggests(d, "definately", "definitely", 3);
    suggests(d, "jumpd", "jumped", 6);
    suggests(d, "Teh", "The", 1);
    suggests(d, "TEH", "THE", 1);
    suggests(d, "brwon", "brown", 1);
    /* A letter left out, among words one key away (bran, brawn): within
     * three, where at two edits it fell out of the six (x86-writeapp). */
    suggests(d, "brwn", "brown", 3);
    suggests(d, "ocurred", "occurred", 1);
    suggests(d, "paris", "Paris", 1);
    suggests(d, "wAlked", "walked", 1);
    suggests(d, "untill", "until", 1);
}

static void spanish(const struct spell_dict *d)
{
    static const char *const right[] = {
        /* stems */
        "caminar", "perro", "canción", "niño", "rápido",
        /* verbs: every tense a flag makes */
        "caminando", "caminábamos", "camináramos", "caminaré", "estuviéramos",
        "fuimos", "yendo",
        /* plurals, feminines, adverbs */
        "canciones", "niños", "niñas", "rápidamente", "perros", "perrito",
        /* twofold suffixes (SFX A r ción/S): a noun of a verb, then its plural */
        "organización", "organizaciones",
        /* prefixes, and a prefix on a suffixed form */
        "reacción", "reacciones",
        /* enclitics */
        "dámelo", "diciéndoselo", "comiéndolo", "cantárselo", "escribiéndole",
        /* case */
        "Canción", "CANCIÓN", "Adrián", "ADRIÁN", "NIÑOS",
        NULL,
    };
    static const char *const wrong[] = {
        "cancion", "caminadno", "niinos", "rapida", "adrián", "accion",
        "caminándolo",
        NULL,
    };

    all_known(d, right);
    all_wrong(d, wrong);

    /* Byte offsets with accents before the word: collect() copies by them. */
    paragraph(d, "La canción de los niños es rapida y la cancion también",
              "rapida|cancion|");
    paragraph(d, "¿Dónde está el perro? ¡Allí, caminadno!", "caminadno|");
    paragraph(d, "Él lo dijo", "");

    suggests(d, "cancion", "canción", 1);
    suggests(d, "caminadno", "caminando", 1);
    suggests(d, "rapida", "rápida", 1);
    suggests(d, "Cancion", "Canción", 1);
    suggests(d, "CANCION", "CANCIÓN", 1);
    suggests(d, "nino", "niño", 1);
    suggests(d, "accion", "acción", 1);
    suggests(d, "exito", "éxito", 1);
    suggests(d, "lamar", "llamar", 3);
    suggests(d, "Mexico", "México", 1);
    suggests(d, "adrián", "Adrián", 1);
}

/* Every word of a list, one a line, must be found. */
static void word_list(const struct spell_dict *d, const char *path)
{
    size_t len, i = 0, n = 0, missed = 0;
    uint8_t *buf = slurp(path, &len);
    double t0 = now();

    while (i < len) {
        size_t a = i;

        while (i < len && buf[i] != '\n') {
            i++;
        }
        if (i > a) {
            n++;
            if (!spell_check(d, (const char *)buf + a, i - a)) {
                if (missed++ < 10) {
                    printf("  %s: not found: %.*s\n", d->tag, (int)(i - a), buf + a);
                }
            }
        }
        i++;
    }
    CHECK(missed == 0, "%s: %zu of %zu words in %s not found", d->tag, missed, n, path);
    printf("  %s: %zu words of %s, each found, %.0f ns a word\n", d->tag, n, path,
           (now() - t0) * 1e9 / (double)(n ? n : 1));
    free(buf);
}

static void measure(const struct spell_dict *d, const char *word,
                    const char *text, const char *typo)
{
    struct spell_suggestion out[SPELL_MAX_SUGGEST];
    volatile size_t sink = 0;
    double t0;
    int i;

    t0 = now();
    for (i = 0; i < 100000; i++) {
        sink += (size_t)spell_check(d, word, strlen(word));
    }
    printf("  %s: a word checked in %.0f ns", d->tag, (now() - t0) * 1e9 / 100000);

    t0 = now();
    for (i = 0; i < 2000; i++) {
        struct spans s = { text, "" };

        sink += spell_words(d, text, strlen(text), collect, &s);
    }
    printf(", a paragraph of %zu bytes in %.1f us", strlen(text),
           (now() - t0) * 1e6 / 2000);

    t0 = now();
    for (i = 0; i < 20; i++) {
        sink += spell_suggest(d, typo, strlen(typo), out, 6);
    }
    printf(", suggestions for \"%s\" in %.2f ms\n", typo, (now() - t0) * 1e3 / 20);
    (void)sink;
}

int main(int argc, char **argv)
{
    struct spell_dict en, es;
    size_t enlen, eslen;
    uint8_t *enb, *esb;
    double t0 = now();
    int i;

    if (argc < 3) {
        fprintf(stderr, "usage: test_spell <en-US.kd> <es.kd> [words...]\n");
        return 2;
    }
    enb = slurp(argv[1], &enlen);
    esb = slurp(argv[2], &eslen);
    CHECK(spell_open(&en, enb, enlen) == SPELL_OK, "%s opens", argv[1]);
    CHECK(spell_open(&es, esb, eslen) == SPELL_OK, "%s opens", argv[2]);
    if (failures) {
        return 1;
    }
    CHECK(strcmp(en.tag, "en-US") == 0, "en's tag is %s", en.tag);
    CHECK(strcmp(es.tag, "es") == 0, "es's tag is %s", es.tag);

    refused();
    english(&en);
    spanish(&es);

    printf("test_spell: en-US %zu bytes, %u forms; es %zu bytes, %u forms\n",
           enlen, en.words, eslen, es.words);
    measure(&en, "unhappiness",
            "The quick brwon fox jumpd over teh lazy dog, and then it walked "
            "home slowly, thinking about everything it had seen that day.",
            "definately");
    measure(&es, "camináramos",
            "La canción de los niños es rapida y la cancion también, pero "
            "nadie sabía dónde estaba el perro que caminaba por la plaza.",
            "caminadno");

    for (i = 3; i < argc; i++) {
        /* "es:<path>" is a Spanish list, "en:<path>" an English one. */
        if (strncmp(argv[i], "es:", 3) == 0 || strncmp(argv[i], "en:", 3) == 0) {
            word_list(argv[i][1] == 's' ? &es : &en, argv[i] + 3);
        } else {
            fprintf(stderr, "test_spell: a list is en:<path> or es:<path>\n");
            return 2;
        }
    }

    printf("test_spell: %s in %.0f ms\n", failures ? "FAILED" : "passed",
           (now() - t0) * 1e3);
    free(enb);
    free(esb);
    return failures ? 1 : 0;
}

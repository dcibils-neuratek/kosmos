/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Folder Kit and fold.c on the host (`docs/openpanel.md` O3): folding,
 * sorting by every key, filters, type-ahead, and regions that are wrong.
 *
 *   build/host/test_folderkit
 */

#include <stdio.h>
#include <string.h>

#include "fold.h"
#include "folder.h"

static int checks, failed;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failed++;
        printf("not ok - %s\n", what);
    }
}

/* A region of rows, built as a server would: rows at the front, names at the back. */
static unsigned char region[16384];

struct entry { const char *name; uint32_t kind; uint64_t size, modified; const char *type; };

static size_t build(const struct entry *e, uint32_t n, uint32_t more)
{
    struct rows_head *head = (struct rows_head *)region;
    struct rows_row *rows = (struct rows_row *)(head + 1);
    size_t end = sizeof region, len;
    uint32_t i;

    memset(region, 0, sizeof region);
    head->magic = ROWS_MAGIC;
    head->count = n;
    head->more = more;
    head->next = more ? n : 0;

    for (i = 0; i < n; i++) {
        len = strlen(e[i].name);
        end -= len;
        memcpy(region + end, e[i].name, len);
        rows[i] = (struct rows_row){ .inode = i + 1, .kind = e[i].kind, .size = e[i].size,
                                     .modified = e[i].modified, .flags = ROWS_DATED,
                                     .name_at = (uint32_t)end,
                                     .name_len = (uint16_t)len, .type_at = (uint32_t)end };
        if (e[i].type) {
            len = strlen(e[i].type);
            end -= len;
            memcpy(region + end, e[i].type, len);
            rows[i].type_at = (uint32_t)end;
            rows[i].type_len = (uint16_t)len;
        }
    }
    return sizeof region;
}

/* The names shown, space-separated. */
static const char *names(const struct folder *f)
{
    static char out[1024];
    size_t used = 0, n;
    uint32_t i;
    const char *s;

    out[0] = '\0';
    for (i = 0; i < f->shown; i++) {
        s = folder_name(f, f->order[i], &n);
        used += (size_t)snprintf(out + used, sizeof out - used, "%s%.*s", i ? " " : "",
                                 (int)n, s);
    }
    return out;
}

static void expect(const struct folder *f, const char *want, const char *what)
{
    char line[1200];

    snprintf(line, sizeof line, "%s: got \"%s\"", what, names(f));
    check(strcmp(names(f), want) == 0, line);
}

static int folds_to(const char *s, const char *want)
{
    char out[256];
    size_t n = fold(s, strlen(s), out, sizeof out);

    return n == strlen(want) && memcmp(out, want, n) == 0;
}

static void test_fold(void)
{
    check(folds_to("Canción", "cancion"), "Spanish: Canción");
    check(folds_to("Niño Ñandú", "nino nandu"), "Spanish: ñ is n");
    check(folds_to("Straße", "strasse"), "German: ß is ss");
    check(folds_to("Über Öl", "uber ol"), "German: umlauts");
    check(folds_to("Œuvre Ærø", "oeuvre aero"), "ligatures");
    check(folds_to("Ώρα Ελλάς", "ωρα ελλασ"), "Greek: case, tonos and final sigma");
    check(folds_to("ЁЛКА", "елка"), "Cyrillic: case and ё");
    check(folds_to("Cancio\xcc\x81n", "cancion"), "a combining accent, as a Mac writes it");
    check(folds_to("a\xff" "b", "a\xff" "b"), "a byte that is not UTF-8 is kept");
    check(folds_to("\xe2\x82", "\xe2\x82"), "a sequence cut short is kept");

    check(fold_compare("canción", 8, "Cancion", 7) != 0, "equal folded, different bytes: not 0");
    check(fold_compare("Árbol", 6, "barco", 5) < 0, "Árbol sorts before barco");
    check(fold_equal("JPG", 3, "jpg", 3), "fold_equal ignores case");
    check(fold_prefix("Canción.txt", 12, "CANC", 4), "a prefix, folded");
    check(!fold_prefix("Can", 3, "Canción", 8), "a prefix longer than the name");
    check(fold_contains("Mi Canción favorita", 20, "cancion", 7), "a word inside, folded");
    check(!fold_contains("Mi Canción", 11, "tango", 5), "a word not inside");
}

static const struct entry folder_of_eight[] = {
    { "zeta.txt",     ROWS_FILE,   300, 30, NULL },
    { "Árbol.jpg",    ROWS_FILE,  9000, 10, NULL },
    { "Música",       ROWS_FOLDER,   0, 50, NULL },
    { "banco.PNG",    ROWS_FILE,    10, 20, NULL },
    { "Ögon.jpg",     ROWS_FILE,   500, 40, NULL },
    { "apuntes",      ROWS_FOLDER,   0, 60, NULL },
    { "README",       ROWS_FILE,    20, 70, "text/plain" },
    { "canción.mp3",  ROWS_FILE,   700, 80, NULL },
};

static void test_sort(void)
{
    struct folder f;
    size_t bytes = build(folder_of_eight, 8, 0);

    check(folder_load(&f, region, bytes) == NULL, "a good region loads");
    expect(&f, "apuntes Música Árbol.jpg banco.PNG canción.mp3 Ögon.jpg README zeta.txt",
           "by name, folded, folders first");

    folder_sort(&f, FOLDER_NAME, 1);
    expect(&f, "Música apuntes zeta.txt README Ögon.jpg canción.mp3 banco.PNG Árbol.jpg",
           "by name reversed, folders still first");

    folder_sort(&f, FOLDER_SIZE, 0);
    expect(&f, "apuntes Música banco.PNG README zeta.txt Ögon.jpg canción.mp3 Árbol.jpg",
           "by size");

    folder_sort(&f, FOLDER_MODIFIED, 0);
    expect(&f, "Música apuntes Árbol.jpg banco.PNG zeta.txt Ögon.jpg README canción.mp3",
           "by modified");

    folder_sort(&f, FOLDER_KIND, 0);
    expect(&f, "apuntes Música Árbol.jpg Ögon.jpg canción.mp3 banco.PNG README zeta.txt",
           "by kind: extension, or the type when there is one");

    folder_free(&f);

    /* Created, with zeta.txt's the only one kept: the rest go by modified. */
    ((struct rows_row *)((struct rows_head *)region + 1))[0].created = 5;
    check(folder_load(&f, region, bytes) == NULL, "the region loads again");
    folder_sort(&f, FOLDER_CREATED, 0);
    expect(&f, "Música apuntes zeta.txt Árbol.jpg banco.PNG Ögon.jpg README canción.mp3",
           "by created, else modified");

    check(folder_key_named("modified") == FOLDER_MODIFIED && folder_key_named("colour") == -1,
          "keys by name");
    folder_free(&f);
}

static void test_filter(void)
{
    struct folder f;

    folder_load(&f, region, build(folder_of_eight, 8, 0));

    folder_filter(&f, "CANCION", NULL, 0);
    expect(&f, "canción.mp3", "a word filters, folded");

    folder_filter(&f, "a o", NULL, 0);
    expect(&f, "Árbol.jpg banco.PNG canción.mp3", "every word must be there");

    folder_filter(&f, NULL, "jpg png", 0);
    expect(&f, "apuntes Música Árbol.jpg banco.PNG Ögon.jpg",
           "extensions, any case; folders stay");

    folder_filter(&f, NULL, NULL, 1);
    expect(&f, "apuntes Música", "folders only");

    folder_filter(&f, NULL, NULL, 0);
    check(f.shown == 8, "no filter shows all eight");

    folder_sort(&f, FOLDER_SIZE, 0);
    folder_filter(&f, NULL, "jpg", 0);
    expect(&f, "apuntes Música Ögon.jpg Árbol.jpg", "a filter keeps the sort");
    folder_free(&f);
}

static void test_find(void)
{
    struct folder f;

    folder_load(&f, region, build(folder_of_eight, 8, 0));

    check(folder_find(&f, "arb", 3, 0) == 2, "type-ahead finds Árbol by arb");
    check(folder_find(&f, "MU", 2, 0) == 1, "type-ahead finds Música by MU");
    check(folder_find(&f, "a", 1, 1) == 2, "type-ahead from row 1 finds the next a");
    check(folder_find(&f, "a", 1, 3) == 0, "and wraps round to the first");
    check(folder_find(&f, "xyz", 3, 0) == -1, "a prefix nothing has");
    check(folder_index(&f, "README", 6) == 6, "a row by its exact name");
    check(folder_index(&f, "readme", 6) == -1, "exact means exact");
    folder_free(&f);
}

static void test_edges(void)
{
    struct folder f;
    struct rows_head *head = (struct rows_head *)region;
    struct rows_row *rows = (struct rows_row *)(head + 1);
    size_t bytes;

    bytes = build(folder_of_eight, 8, 1);
    check(folder_load(&f, region, bytes) == NULL && f.more && f.next == 8,
          "a folder too large for the region says more, and where to go on");
    folder_free(&f);

    check(folder_load(&f, region, 0) != NULL, "an empty region is refused");
    check(folder_load(&f, region, sizeof *head - 1) != NULL, "a region shorter than its head");

    build(folder_of_eight, 0, 0);
    check(folder_load(&f, region, sizeof *head) == NULL && f.shown == 0,
          "an empty folder loads, with nothing shown");
    check(folder_find(&f, "a", 1, 0) == -1, "type-ahead in an empty folder");
    folder_free(&f);

    bytes = build(folder_of_eight, 8, 0);
    head->magic = 0;
    check(folder_load(&f, region, bytes) != NULL, "a wrong magic is refused");

    build(folder_of_eight, 8, 0);
    head->count = 1000;
    check(folder_load(&f, region, bytes) != NULL, "more rows than the region holds");

    build(folder_of_eight, 8, 0);
    rows[3].name_at = (uint32_t)bytes - 2;
    check(folder_load(&f, region, bytes) != NULL, "a name running past the end");

    build(folder_of_eight, 8, 0);
    rows[3].type_at = 0xFFFFFFFFu;
    rows[3].type_len = 4;
    check(folder_load(&f, region, bytes) != NULL, "a type at an offset that wraps");

    build(folder_of_eight, 8, 0);
    rows[0].name_len = 0;
    check(folder_load(&f, region, bytes) != NULL, "an empty name");

    build(folder_of_eight, 8, 0);
    rows[0].kind = 7;
    check(folder_load(&f, region, bytes) != NULL, "a kind that is neither file nor folder");
}

int main(void)
{
    test_fold();
    test_sort();
    test_filter();
    test_find();
    test_edges();

    printf("folderkit: %d checks, %d failed\n", checks, failed);
    return failed != 0;
}

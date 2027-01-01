/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* What a person allowed each application (`user/servers/permits.c`). */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "permits.h"

static unsigned ran, failed;

#define CHECK(x) do { ran++; if (!(x)) { failed++; printf("FAIL: line %d: %s\n", __LINE__, #x); } } while (0)

static const char *unit_of(const char *path)
{
    static char out[PERMIT_PATH];

    return permit_unit(path, out) ? out : "refused";
}

/* A disk of three files. */
static struct { const char *path; uint64_t size, stamp; uint8_t fill; unsigned reads; } files[] = {
    { "/Home/Apps/Sky/sky.lua", 100, 5, 1, 0 },
    { "/Home/Apps/Sky/sky.elf", 2u << 20, 5, 2, 0 },
    { "/Home/one.lua", 10, 5, 3, 0 },
};

static bool look(void *with, const char *path, uint64_t *size, uint64_t *stamp)
{
    (void)with;

    for (size_t i = 0; i < 3; i++) {
        if (files[i].size != 0 && strcmp(files[i].path, path) == 0) {
            *size = files[i].size;
            *stamp = files[i].stamp;
            return true;
        }
    }

    return false;
}

static bool sum_of(void *with, const char *path, uint8_t sum[32])
{
    (void)with;

    for (size_t i = 0; i < 3; i++) {
        if (strcmp(files[i].path, path) == 0) {
            files[i].reads++;
            memset(sum, files[i].fill, 32);
            return true;
        }
    }

    return false;
}

static const struct permit_disk disk = { NULL, look, sum_of };

static void add(struct permit *p, size_t i)
{
    uint8_t sum[32];

    memset(sum, files[i].fill, sizeof(sum));
    CHECK(permit_file_add(p, files[i].path, files[i].size, files[i].stamp, sum));
}

static void units(void)
{
    char longest[700];

    CHECK(strcmp(unit_of("/Home/Apps/Sky/sky.lua"), "/Home/Apps/Sky") == 0);
    CHECK(strcmp(unit_of("/home/apps/Sky/lib/a.lua"), "/Home/Apps/Sky") == 0);
    CHECK(strcmp(unit_of("/Kosmos/Apps/JetSki/jetski.lua"), "/Home/System/Apps/JetSki") == 0);
    CHECK(strcmp(unit_of("/Home/System/Apps/JetSki/jetski.lua"), "/Home/System/Apps/JetSki") == 0);
    CHECK(strcmp(unit_of("/Home/System/WebKit/webkit.elf"), "/Home/System/WebKit") == 0);
    CHECK(strcmp(unit_of("/Home/System/Apps/x.lua"), "/Home/System/Apps/x.lua") == 0);
    CHECK(strcmp(unit_of("/Home/Apps/one.lua"), "/Home/Apps/one.lua") == 0);
    CHECK(strcmp(unit_of("/Home/my programs/x.lua"), "/Home/my programs/x.lua") == 0);
    CHECK(strcmp(unit_of("/Kosmos/Apps/mail.lua"), "/Kosmos/Apps/mail.lua") == 0);
    CHECK(permit_built_in("/Kosmos/Apps/mail.lua") && !permit_built_in("/Home/System/Apps/JetSki"));
    CHECK(strcmp(unit_of("/Kosmos/Libraries/ui.lua"), "refused") == 0);
    CHECK(strcmp(unit_of("/Temporary/x.lua"), "refused") == 0);
    CHECK(strcmp(unit_of("/Home/Apps/../x.lua"), "refused") == 0);
    CHECK(strcmp(unit_of("/Home//x.lua"), "refused") == 0);
    CHECK(strcmp(unit_of("/Home/./x.lua"), "refused") == 0);
    CHECK(strcmp(unit_of("/Home/x.lua/"), "refused") == 0);
    CHECK(strcmp(unit_of("/Home/a\nb.lua"), "refused") == 0);
    CHECK(strcmp(unit_of("Home/x.lua"), "refused") == 0);
    CHECK(strcmp(unit_of(""), "refused") == 0);

    memset(longest, 'a', sizeof(longest));
    memcpy(longest, "/Home/", 6);
    longest[sizeof(longest) - 1] = '\0';
    CHECK(strcmp(unit_of(longest), "refused") == 0);
}

static void answers(void)
{
    struct permits all = { 0 };
    struct permit *p = permits_make(&all, "/Home/Apps/Sky");

    CHECK(permit_answered(p, "camera") == -1);
    CHECK(permit_answer(p, "camera", true) && permit_answered(p, "camera") == 1);
    CHECK(permit_answer(p, "camera", false) && permit_answered(p, "camera") == 0);
    CHECK(p->answer_count == 1);

    CHECK(permit_answer(p, "r/Home/Photos", true));
    CHECK(permit_answered(p, "r/home/photos") == 1);
    CHECK(permit_answered(p, "w/Home/Photos") == -1);
    CHECK(permit_answer(p, "w/Home/Music", true) && permit_answered(p, "r/Home/Music") == 1);
    CHECK(permit_answer(p, "r/Home/Mail", false) && permit_answered(p, "w/Home/Mail") == 0);
    CHECK(permit_answer(p, "w/Home/Maps", false) && permit_answered(p, "r/Home/Maps") == -1);
    CHECK(permit_answered(p, "r/Home/Mus") == -1);
    CHECK(!permit_answer(p, "", true) && !permit_answer(p, "a\nyes gpu", true));

    permit_yes_clear(p);
    CHECK(permit_answered(p, "w/Home/Music") == -1 && permit_answered(p, "camera") == 0);

    permits_make(&all, "/Home/x.lua");
    CHECK(all.count == 2 && permits_make(&all, "/home/X.lua") == permits_find(&all, "/Home/x.lua"));
    permits_drop(&all, "/Home/Apps/sky");
    CHECK(all.count == 1 && permits_find(&all, "/Home/Apps/Sky") == NULL);
    permits_free(&all);
}

static void changes(void)
{
    struct permits all = { 0 };
    struct permit *p = permits_make(&all, "/Home/Apps/Sky");
    bool noted;

    CHECK(!permit_same(p, &disk, &noted));      /* a record with no files fits nothing */
    add(p, 0);
    add(p, 1);
    CHECK(permit_same(p, &disk, &noted) && !noted);
    CHECK(files[0].reads == 1 && files[1].reads == 0);

    /* The same size and stamp, other bytes: a small file is read each time. */
    files[0].fill = 9;
    CHECK(!permit_same(p, &disk, &noted));
    files[0].fill = 1;

    /* A large one is read when its stamp changes, and its new stamp kept. */
    files[1].stamp = 6;
    CHECK(permit_same(p, &disk, &noted) && noted && files[1].reads == 1);
    CHECK(permit_same(p, &disk, &noted) && !noted && files[1].reads == 1);
    files[1].stamp = 7;
    files[1].fill = 9;
    CHECK(!permit_same(p, &disk, &noted));
    files[1].fill = 2;

    /* With no clock every stamp is 0, so it is always read. */
    files[1].stamp = 0;
    CHECK(permit_same(p, &disk, &noted));
    CHECK(permit_same(p, &disk, &noted) && files[1].reads == 4);
    files[1].stamp = 5;

    files[0].size = 101;
    CHECK(!permit_same(p, &disk, &noted));
    files[0].size = 0;
    CHECK(!permit_same(p, &disk, &noted));      /* gone */
    files[0].size = 100;
    permits_free(&all);
}

static void text(void)
{
    struct permits all = { 0 }, back = { 0 };
    struct permit *p = permits_make(&all, "/Home/Apps/My Sky");
    size_t bytes, again;
    char *first, *second;

    p->packaged = true;
    add(p, 0);
    add(p, 1);
    permit_answer(p, "r/Home/My Photos", true);
    permit_answer(p, "camera", false);
    add(permits_make(&all, "/Home/one.lua"), 2);

    CHECK(permit_note(&all, 1798754400, 'y', "/Home/one.lua", "r/Home/My Photos"));

    for (unsigned i = 0; i < PERMIT_EVENTS; i++) {
        CHECK(permit_note(&all, i, 'n', "/Home/one.lua", ""));
    }

    CHECK(all.event_count == PERMIT_EVENTS && all.events[0].kind == 'n' && all.events[0].when == 0);

    while (all.event_count > 3) {
        free(all.events[--all.event_count].text);
    }

    first = permits_text(&all, &bytes);
    CHECK(first != NULL && permits_read(&back, first, bytes));
    second = permits_text(&back, &again);
    CHECK(second != NULL && again == bytes && memcmp(first, second, bytes) == 0);
    CHECK(back.event_count == 3 && strcmp(back.events[2].text, "/Home/one.lua\t") == 0);
    CHECK(back.count == 2 && back.list[0].packaged && !back.list[1].packaged);
    CHECK(permit_answered(&back.list[0], "r/Home/My Photos") == 1);

    /* Any cut short at a line's middle is refused, and none reads past it. */
    for (size_t n = 0; n < bytes; n++) {
        bool whole = n > 0 && first[n - 1] == '\n';

        CHECK(permits_read(&back, first, n) == whole);
    }

    /* A byte changed is read or refused, and is written back the same. */
    for (size_t n = 0; n < bytes; n++) {
        char was = first[n];

        for (unsigned v = 0; v < 256; v += 5) {
            first[n] = (char)v;

            if (permits_read(&back, first, bytes)) {
                size_t size;
                char *t = permits_text(&back, &size);

                CHECK(t != NULL && permits_read(&back, t, size));
                free(t);
            }
        }

        first[n] = was;
    }

    free(first);
    free(second);
    permits_free(&all);
    permits_free(&back);
}

static void manifest(void)
{
    static const char GOOD[] = "name sky\nversion 1\nneeds camera\n"
        "file 100 0101010101010101010101010101010101010101010101010101010101010101 sky.lua\n"
        "file 2097152 0202020202020202020202020202020202020202020202020202020202020202 sky.elf";
    struct permits all = { 0 };
    struct permit *p = permits_make(&all, "/Home/Apps/Sky");
    bool noted;

    CHECK(permit_manifest(p, GOOD, sizeof(GOOD) - 1) && p->file_count == 2);
    files[1].stamp = 5;
    CHECK(permit_same(p, &disk, &noted) && noted && p->files[1].stamp == 5);
    permit_files_clear(p);
    CHECK(!permit_manifest(p, "name sky\n", 9));
    CHECK(!permit_manifest(p, "file 1 zz sky.lua\n", 18));
    CHECK(!permit_manifest(p, "file 100 0101010101010101010101010101010101010101010101010101010101010101 ../x\n", 78));
    permits_free(&all);
}

int main(void)
{
    units();
    answers();
    changes();
    text();
    manifest();
    printf("permits: %u checks, %u failed\n", ran, failed);
    return failed != 0;
}

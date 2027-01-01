/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* What a person allowed each application (`permits.h`). */

#include <stdlib.h>
#include <string.h>

#include "permits.h"

static char lower(char c)
{
    return c >= 'A' && c <= 'Z' ? (char)(c - 'A' + 'a') : c;
}

static bool alike(const char *a, const char *b)
{
    while (*a != '\0' && lower(*a) == lower(*b)) {
        a++;
        b++;
    }

    return lower(*a) == lower(*b);
}

/* What follows `head` in `path`, or NULL when it does not start with it. */
static const char *after(const char *path, const char *head)
{
    while (*head != '\0') {
        if (lower(*path++) != lower(*head++)) {
            return NULL;
        }
    }

    return path;
}

static char *copy_of(const char *s, size_t bytes)
{
    char *out = malloc(bytes + 1u);

    if (out != NULL) {
        memcpy(out, s, bytes);
        out[bytes] = '\0';
    }

    return out;
}

/* Every part has a name, none is made of dots, and no character would break a
 * line of the text. */
static bool plain(const char *path)
{
    const char *part = path + 1;

    if (path[0] != '/') {
        return false;
    }

    for (const char *c = part;; c++) {
        if ((unsigned char)*c < 32u && *c != '\0') {
            return false;
        }

        if (*c == '/' || *c == '\0') {
            size_t n = (size_t)(c - part);

            if (n == 0 || (n == 1 && part[0] == '.') || (n == 2 && part[0] == '.' && part[1] == '.')) {
                return false;
            }

            if (*c == '\0') {
                return true;
            }

            part = c + 1;
        }
    }
}

bool permit_built_in(const char *unit)
{
    const char *name = after(unit, "/Kosmos/Apps/");

    name = name != NULL ? name : after(unit, "/Kosmos/Programs/");
    return name != NULL && strchr(name, '/') == NULL;
}

bool permit_unit(const char *path, char out[PERMIT_PATH])
{
    static const char *const FOLDERS[] = { "/Home/System/Apps/", "/Kosmos/Apps/", "/Home/Apps/",
                                           "/Home/System/" };
    size_t bytes = strlen(path);

    if (bytes + sizeof("/Home/System/Apps/") >= PERMIT_PATH || !plain(path)) {
        return false;
    }

    for (size_t i = 0; i < sizeof FOLDERS / sizeof FOLDERS[0]; i++) {
        const char *rest = after(path, FOLDERS[i]);
        const char *end = rest != NULL ? strchr(rest, '/') : NULL;

        if (end != NULL && !(i == 3 && after(rest, "Apps/") != NULL)) {
            const char *head = i == 1 ? FOLDERS[0] : FOLDERS[i];
            size_t n = strlen(head);

            memcpy(out, head, n);
            memcpy(out + n, rest, (size_t)(end - rest));
            out[n + (size_t)(end - rest)] = '\0';
            return true;
        }
    }

    if (after(path, "/Home/") == NULL && !permit_built_in(path)) {
        return false;
    }

    memcpy(out, path, bytes + 1u);
    return true;
}

struct permit *permits_find(const struct permits *all, const char *unit)
{
    for (size_t i = 0; i < all->count; i++) {
        if (alike(all->list[i].unit, unit)) {
            return &all->list[i];
        }
    }

    return NULL;
}

struct permit *permits_make(struct permits *all, const char *unit)
{
    struct permit *p = permits_find(all, unit), *list;
    char *name;

    if (p != NULL) {
        return p;
    }

    name = copy_of(unit, strlen(unit));
    list = name != NULL ? realloc(all->list, (all->count + 1u) * sizeof(*list)) : NULL;

    if (list == NULL) {
        free(name);
        return NULL;
    }

    all->list = list;
    p = &list[all->count++];
    memset(p, 0, sizeof(*p));
    p->unit = name;
    return p;
}

void permit_files_clear(struct permit *p)
{
    for (size_t i = 0; i < p->file_count; i++) {
        free(p->files[i].path);
    }

    free(p->files);
    p->files = NULL;
    p->file_count = 0;
}

static void answers_clear(struct permit *p)
{
    for (size_t i = 0; i < p->answer_count; i++) {
        free(p->answers[i].what);
    }

    free(p->answers);
    p->answers = NULL;
    p->answer_count = 0;
}

static void emptied(struct permit *p)
{
    permit_files_clear(p);
    answers_clear(p);
    free(p->unit);
}

void permits_drop(struct permits *all, const char *unit)
{
    struct permit *p = permits_find(all, unit);

    if (p != NULL) {
        emptied(p);
        *p = all->list[--all->count];
    }
}

void permits_free(struct permits *all)
{
    for (size_t i = 0; i < all->count; i++) {
        emptied(&all->list[i]);
    }

    for (size_t i = 0; i < all->event_count; i++) {
        free(all->events[i].text);
    }

    free(all->list);
    free(all->events);
    memset(all, 0, sizeof(*all));
}

static bool note_text(struct permits *all, uint64_t when, char kind, char *text)
{
    struct permit_event *events = all->events;

    if (text != NULL && events == NULL) {
        events = all->events = malloc(PERMIT_EVENTS * sizeof(*events));
    }

    if (text == NULL || events == NULL) {
        free(text);
        return false;
    }

    if (all->event_count == PERMIT_EVENTS) {
        free(events[0].text);
        memmove(events, events + 1, --all->event_count * sizeof(*events));
    }

    events[all->event_count++] = (struct permit_event){ when, kind, text };
    return true;
}

bool permit_note(struct permits *all, uint64_t when, char kind, const char *unit, const char *what)
{
    size_t n = strlen(unit), m = strlen(what);
    char *text = malloc(n + m + 2u);

    if (text != NULL) {
        memcpy(text, unit, n);
        text[n] = '\t';
        memcpy(text + n + 1u, what, m + 1u);
    }

    return note_text(all, when, kind, text);
}

bool permit_file_add(struct permit *p, const char *path, uint64_t size, uint64_t stamp,
                     const uint8_t sum[32])
{
    char *name = plain(path) ? copy_of(path, strlen(path)) : NULL;
    struct permit_file *files = name != NULL
                              ? realloc(p->files, (p->file_count + 1u) * sizeof(*files)) : NULL;

    if (files == NULL) {
        free(name);
        return false;
    }

    p->files = files;
    files += p->file_count++;
    files->path = name;
    files->size = size;
    files->stamp = stamp;
    memcpy(files->sum, sum, sizeof(files->sum));
    return true;
}

int permit_answered(const struct permit *p, const char *what)
{
    int found = -1;

    for (size_t i = 0; i < p->answer_count; i++) {
        const struct permit_answer *a = &p->answers[i];

        if (alike(a->what, what)) {
            return a->yes;
        }

        if (what[0] != '\0' && what[1] == '/' && a->what[1] == '/' && alike(a->what + 1, what + 1)
            && a->yes == (what[0] == 'r')) {
            found = a->yes;
        }
    }

    return found;
}

bool permit_answer(struct permit *p, const char *what, bool yes)
{
    struct permit_answer *answers;
    char *name;

    for (const char *c = what; *c != '\0'; c++) {
        if ((unsigned char)*c < 32u) {
            return false;
        }
    }

    for (size_t i = 0; i < p->answer_count; i++) {
        if (alike(p->answers[i].what, what)) {
            p->answers[i].yes = yes;
            return true;
        }
    }

    name = what[0] != '\0' ? copy_of(what, strlen(what)) : NULL;
    answers = name != NULL ? realloc(p->answers, (p->answer_count + 1u) * sizeof(*answers)) : NULL;

    if (answers == NULL) {
        free(name);
        return false;
    }

    p->answers = answers;
    answers[p->answer_count].what = name;
    answers[p->answer_count++].yes = yes;
    return true;
}

void permit_yes_clear(struct permit *p)
{
    size_t kept = 0;

    for (size_t i = 0; i < p->answer_count; i++) {
        if (p->answers[i].yes) {
            free(p->answers[i].what);
        } else {
            p->answers[kept++] = p->answers[i];
        }
    }

    p->answer_count = kept;
}

bool permit_same(struct permit *p, const struct permit_disk *disk, bool *noted)
{
    *noted = false;

    for (size_t i = 0; i < p->file_count; i++) {
        struct permit_file *f = &p->files[i];
        uint64_t size = 0, stamp = 0;
        uint8_t sum[32];

        if (!disk->look(disk->with, f->path, &size, &stamp) || size != f->size) {
            return false;
        }

        if (size > PERMIT_BY_STAMP && stamp != 0 && stamp == f->stamp) {
            continue;
        }

        if (!disk->sum(disk->with, f->path, sum) || memcmp(sum, f->sum, sizeof(sum)) != 0) {
            return false;
        }

        if (stamp != f->stamp) {
            f->stamp = stamp;
            *noted = true;
        }
    }

    return p->file_count > 0;
}

/*
 * The text, a line each, its parts apart by a space and a path last:
 *
 *   kosmos-permits 1
 *   app packaged /Home/Apps/Doom
 *   file 1234 99 <64 hexadecimal digits> /Home/Apps/Doom/doom.lua
 *   yes camera
 *   no r/Home/Photos
 *   did 1798754400 y /Home/Apps/Doom<tab>camera
 */
static const char HEAD[] = "kosmos-permits 1";

struct out {
    char *at;
    size_t bytes, room;
    bool failed;
};

static void put(struct out *o, const char *s, size_t n)
{
    if (!o->failed && o->bytes + n > o->room) {
        size_t room = (o->room + n) * 2u;
        char *at = realloc(o->at, room);

        o->failed = at == NULL;
        o->at = at != NULL ? at : o->at;
        o->room = at != NULL ? room : o->room;
    }

    if (!o->failed) {
        memcpy(o->at + o->bytes, s, n);
        o->bytes += n;
    }
}

static void say(struct out *o, const char *s)
{
    put(o, s, strlen(s));
}

static void number(struct out *o, uint64_t n)
{
    char digits[20];
    size_t i = sizeof(digits);

    do {
        digits[--i] = (char)('0' + n % 10u);
        n /= 10u;
    } while (n != 0);

    put(o, digits + i, sizeof(digits) - i);
    say(o, " ");
}

char *permits_text(const struct permits *all, size_t *bytes)
{
    struct out o = { 0 };

    say(&o, HEAD);
    say(&o, "\n");

    for (size_t i = 0; i < all->count; i++) {
        const struct permit *p = &all->list[i];

        say(&o, p->packaged ? "app packaged " : "app person ");
        say(&o, p->unit);
        say(&o, "\n");

        for (size_t k = 0; k < p->file_count; k++) {
            say(&o, "file ");
            number(&o, p->files[k].size);
            number(&o, p->files[k].stamp);

            for (size_t b = 0; b < 32u; b++) {
                static const char HEX[] = "0123456789abcdef";

                put(&o, &HEX[p->files[k].sum[b] >> 4], 1);
                put(&o, &HEX[p->files[k].sum[b] & 15u], 1);
            }

            say(&o, " ");
            say(&o, p->files[k].path);
            say(&o, "\n");
        }

        for (size_t k = 0; k < p->answer_count; k++) {
            say(&o, p->answers[k].yes ? "yes " : "no ");
            say(&o, p->answers[k].what);
            say(&o, "\n");
        }
    }

    for (size_t i = 0; i < all->event_count; i++) {
        say(&o, "did ");
        number(&o, all->events[i].when);
        put(&o, &all->events[i].kind, 1);
        say(&o, " ");
        say(&o, all->events[i].text);
        say(&o, "\n");
    }

    put(&o, "", 1);

    if (o.failed) {
        free(o.at);
        return NULL;
    }

    *bytes = o.bytes - 1u;
    return o.at;
}

/* A number and the space after it. */
static bool take_number(const char **s, uint64_t *n)
{
    const char *c = *s;

    *n = 0;

    while (*c >= '0' && *c <= '9') {
        uint64_t digit = (uint64_t)(*c++ - '0');

        if (*n > (UINT64_MAX - digit) / 10u) {
            return false;
        }

        *n = *n * 10u + digit;
    }

    if (c == *s || *c != ' ') {
        return false;
    }

    *s = c + 1;
    return true;
}

static bool take_sum(const char **s, uint8_t sum[32])
{
    const char *c = *s;

    for (size_t i = 0; i < 64u; i++) {
        char d = lower(c[i]);
        int v = d >= '0' && d <= '9' ? d - '0' : d >= 'a' && d <= 'f' ? d - 'a' + 10 : -1;

        if (v < 0) {
            return false;
        }

        sum[i / 2u] = (uint8_t)(i % 2u == 0 ? v << 4 : sum[i / 2u] | v);
    }

    if (c[64] != ' ') {
        return false;
    }

    *s = c + 65;
    return true;
}

static bool read_line(struct permits *all, struct permit **at, const char *s)
{
    const char *rest;
    uint64_t size, stamp;
    uint8_t sum[32];
    bool packaged = (rest = after(s, "app packaged ")) != NULL;

    if (packaged || (rest = after(s, "app person ")) != NULL) {
        *at = plain(rest) && permits_find(all, rest) == NULL ? permits_make(all, rest) : NULL;

        if (*at != NULL) {
            (*at)->packaged = packaged;
        }

        return *at != NULL;
    }

    if ((rest = after(s, "did ")) != NULL) {
        return take_number(&rest, &size) && rest[0] > ' ' && rest[1] == ' ' && strchr(rest, '\t') != NULL
            && note_text(all, size, rest[0], copy_of(rest + 2, strlen(rest + 2)));
    }

    if (*at == NULL) {
        return false;
    }

    if ((rest = after(s, "file ")) != NULL) {
        return take_number(&rest, &size) && take_number(&rest, &stamp) && take_sum(&rest, sum)
            && permit_file_add(*at, rest, size, stamp, sum);
    }

    if ((rest = after(s, "yes ")) != NULL) {
        return permit_answer(*at, rest, true);
    }

    return (rest = after(s, "no ")) != NULL && permit_answer(*at, rest, false);
}

bool permits_read(struct permits *all, const char *text, size_t bytes)
{
    char *copy = copy_of(text, bytes), *line = copy;
    struct permit *at = NULL;
    bool first = true, good = copy != NULL && memchr(text, '\0', bytes) == NULL;

    permits_free(all);

    while (good && *line != '\0') {
        char *end = strchr(line, '\n');

        if (end == NULL) {
            good = false;
            break;
        }

        *end = '\0';
        good = first ? strcmp(line, HEAD) == 0 : read_line(all, &at, line);
        first = false;
        line = end + 1;
    }

    free(copy);

    if (!good || first) {
        permits_free(all);
        return false;
    }

    return true;
}

bool permit_manifest(struct permit *p, const char *text, size_t bytes)
{
    char *copy = copy_of(text, bytes), *line = copy;
    bool good = copy != NULL;
    size_t before = p->file_count;

    while (good && *line != '\0') {
        char *end = strchr(line, '\n');
        const char *rest;
        uint64_t size;
        uint8_t sum[32];

        if (end != NULL) {
            *end = '\0';
        }

        if ((rest = after(line, "file ")) != NULL) {
            char path[PERMIT_PATH];
            size_t unit = strlen(p->unit);

            good = take_number(&rest, &size) && take_sum(&rest, sum)
                && unit + 1u + strlen(rest) < sizeof(path);

            if (good) {
                memcpy(path, p->unit, unit);
                path[unit] = '/';
                memcpy(path + unit + 1u, rest, strlen(rest) + 1u);
                good = permit_file_add(p, path, size, 0, sum);
            }
        }

        if (end == NULL) {
            break;
        }

        line = end + 1;
    }

    free(copy);
    return good && p->file_count > before;
}

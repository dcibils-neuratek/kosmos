/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * What a badged capability to the disk reaches, on the Mac
 * (`user/servers/narrowing.c`, `docs/confine.md` C2): its folders and no
 * other, whatever the operation; a folder it may only read; a narrowing of a
 * narrowing, never wider; badges that name nothing any more; and the entries
 * of processes that ended used again.
 */

#include <stdio.h>
#include <string.h>

#include "narrowing.h"

static int checks, fails;

static void check(int ok, const char *what)
{
    checks++;

    if (!ok) {
        fails++;
        printf("  %s\n", what);
    }
}

static unsigned ended_below;

static bool ended(uint32_t process)
{
    return process < ended_below;
}

static struct narrowings all = { .ended = ended };

static uint64_t make(uint64_t from, const char *paths, uint32_t bytes, uint32_t maker, uint32_t *error)
{
    uint64_t badge = 0;
    uint32_t e = narrowing_make(&all, "Home", from, paths, bytes, maker, &badge);

    if (error != NULL) {
        *error = e;
    }

    return e == DISK_OK ? badge : 0;
}

#define MAKE(from, paths, error) make(from, paths, sizeof(paths), 9, error)

static enum narrowing_answer asks(uint64_t badge, uint32_t op, const char *path, const char *to)
{
    static struct disk_request rq;

    memset(&rq, 0, sizeof rq);
    rq.op = op;
    snprintf(rq.path, sizeof rq.path, "%s", path);

    if (op == DISK_OP_LOCK) {
        rq.flags = DISK_EXCLUSIVE;
    }

    if (to != NULL) {
        rq.length = (uint32_t)strlen(to);
        memcpy(rq.u.to, to, rq.length);
    }

    return narrowing_allows(&all, badge, &rq);
}

int main(void)
{
    static const uint32_t reads[] = { DISK_OP_LIST, DISK_OP_ROWS, DISK_OP_READ, DISK_OP_GETATTR,
                                      DISK_OP_QUERY, DISK_OP_WATCH };
    static const uint32_t writes[] = { DISK_OP_WRITE, DISK_OP_WRITE_AT, DISK_OP_DELETE, DISK_OP_MKDIR,
                                       DISK_OP_SETATTR, DISK_OP_LOCK };
    static const char *outside[] = {
        "/Home", "/", "", "/Home/Documents/a", "/Home/Music2/a", "/Home/Musi", "/Keyring/k",
        "/Home/Music/../Documents/a", "/Home/Music/./a", "/Home/Library", "/Home/Library/Other",
    };
    uint64_t music, inner, one, last = 0;
    uint32_t error;
    char said[200];
    unsigned i, k;

    check(narrowing_fixed(&all, 0, "Keyring") && narrowing_fixed(&all, 1, "Home/Cache/Maps"), "the fixed doors");

    /* A folder to change and one to read. */
    music = MAKE(0, "w/Home/Library/Music\0r/Home/Music", &error);
    check(music != 0 && error == DISK_OK && music > 0xffffffffull, "a narrowing made");

    for (i = 0; i < sizeof reads / sizeof *reads; i++) {
        check(asks(music, reads[i], "/Home/Music/a", NULL) == NARROWING_YES
              && asks(music, reads[i], "/home/library/music", NULL) == NARROWING_YES, "a read inside");
    }

    for (i = 0; i < sizeof writes / sizeof *writes; i++) {
        check(asks(music, writes[i], "/Home/Library/Music/a", NULL) == NARROWING_YES, "a change inside");
        check(asks(music, writes[i], "/Home/Music/a", NULL) == NARROWING_READ_ONLY, "a change where it only reads");
    }

    for (k = 0; k < sizeof outside / sizeof *outside; k++) {
        for (i = 0; i < sizeof reads / sizeof *reads; i++) {
            snprintf(said, sizeof said, "operation %u reached \"%s\"", reads[i], outside[k]);
            check(asks(music, reads[i], outside[k], NULL) == NARROWING_NOT_THERE, said);
        }

        for (i = 0; i < sizeof writes / sizeof *writes; i++) {
            bool made = writes[i] == DISK_OP_MKDIR
                        && (strcmp(outside[k], "/Home") == 0 || strcmp(outside[k], "/Home/Library") == 0);

            snprintf(said, sizeof said, "operation %u reached \"%s\"", writes[i], outside[k]);
            check(asks(music, writes[i], outside[k], NULL) == (made ? NARROWING_YES : NARROWING_NOT_THERE), said);
        }
    }

    /* One made out of two that came to process 30 apart, which only it can. */
    {
        uint64_t first = MAKE(0, "w/Home/Two/A", NULL), second = MAKE(0, "r/Home/Two/B", NULL), both;

        check(narrowing_give(&all, first, 9, 30) && narrowing_give(&all, second, 9, 30), "two given");
        both = make(first, "w/Home/Two/A/in\0r/Home/Two/B", sizeof "w/Home/Two/A/in\0r/Home/Two/B", 30, &error);
        check(both != 0 && error == DISK_OK, "one of both");
        check(asks(both, DISK_OP_WRITE, "/Home/Two/A/in/a", NULL) == NARROWING_YES
              && asks(both, DISK_OP_READ, "/Home/Two/B/a", NULL) == NARROWING_YES, "both reached");
        check(asks(both, DISK_OP_READ, "/Home/Two/A/a", NULL) == NARROWING_NOT_THERE, "no more of the first");
        check(make(first, "w/Home/Two/B", sizeof "w/Home/Two/B", 30, &error) == 0
              && error == DISK_ERR_DENIED, "one it reads, to change");
        check(make(first, "r/Home/Two/B", sizeof "r/Home/Two/B", 31, &error) == 0
              && error == DISK_ERR_DENIED, "another process's");
    }

    /* The disk itself, and whatever this does not know. */
    for (i = 0; i < 64; i++) {
        bool known = i >= DISK_OP_LIST && i <= DISK_OP_NARROW_FOR && i != DISK_OP_DEVICE
                     && i != DISK_OP_FORMAT && i != DISK_OP_PROGRAMS;

        snprintf(said, sizeof said, "operation %u", i);
        check((asks(music, i, "/Home/Library/Music/a", "b") != NARROWING_NOT_ITS) == known, said);
    }

    /* A rename stays inside, by a name or by a path. */
    check(asks(music, DISK_OP_RENAME, "/Home/Library/Music/a", "b") == NARROWING_YES, "a name");
    check(asks(music, DISK_OP_RENAME, "/Home/Library/Music/a/", "/Home/Library/Music/x/b") == NARROWING_YES, "a path inside");
    check(asks(music, DISK_OP_RENAME, "/Home/Library/Music/a", "/Home/Documents/b") == NARROWING_NOT_THERE, "a path outside");
    check(asks(music, DISK_OP_RENAME, "/Home/Library/Music/a", "/Home/Music/b") == NARROWING_NOT_THERE, "into what it only reads");
    check(asks(music, DISK_OP_RENAME, "/Home/Library/Music/a", "..") == NARROWING_NOT_THERE, "up");
    check(asks(music, DISK_OP_RENAME, "/Home/Library/Music", "Mail") == NARROWING_NOT_THERE, "its own folder");
    check(asks(music, DISK_OP_RENAME, "/Home/Library/Music/", "Mail") == NARROWING_NOT_THERE, "its own folder, with a slash");
    check(asks(music, DISK_OP_RENAME, "/Home/Library/Music/a", "") == NARROWING_NOT_THERE, "to nothing");
    check(asks(music, DISK_OP_RENAME, "/Home/Music/a", "/Home/Library/Music/a") == NARROWING_READ_ONLY, "out of what it only reads");

    /* Narrower, and never wider. */
    inner = MAKE(music, "r/Home/Music/Album", &error);
    check(inner != 0 && asks(inner, DISK_OP_READ, "/Home/Music/Album/1", NULL) == NARROWING_YES
          && asks(inner, DISK_OP_READ, "/Home/Music/2", NULL) == NARROWING_NOT_THERE, "a narrower one");
    check(MAKE(music, "w/Home/Music/Album", &error) == 0 && error == DISK_ERR_DENIED, "to change what it reads");
    check(MAKE(music, "r/Home/Documents", &error) == 0 && error == DISK_ERR_DENIED, "to a folder it has not");
    check(MAKE(music, "r/Home/Music\0r/Home", &error) == 0 && error == DISK_ERR_DENIED, "one of two");
    check(MAKE(inner, "r/Home/Music", &error) == 0 && error == DISK_ERR_DENIED, "back to the wider");
    check(MAKE(0, "r/Keyring", &error) == 0 && error == DISK_ERR_DENIED, "/Keyring through /Home");
    check(MAKE(0, "w/Home/Music/..", &error) == 0 && error == DISK_ERR_DENIED, "through ..");
    check(MAKE(0, "x/Home/Music", &error) == 0 && error == DISK_ERR_BAD_OP, "neither r nor w");
    check(MAKE(0, "", &error) == 0 && error == DISK_ERR_BAD_OP, "nothing");
    check(make(0, "r/Home/Music", 12, 9, &error) == 0 && error == DISK_ERR_BAD_OP, "a path with no end");
    check(make(0, "r/Home/Music", 0, 9, &error) == 0 && error == DISK_ERR_BAD_OP, "no bytes");

    inner = MAKE(0, "w//Home///Music//", &error);
    check(asks(inner, DISK_OP_WRITE, "/Home/Music/a", NULL) == NARROWING_YES
          && asks(inner, DISK_OP_WRITE, "/Home/Mus", NULL) == NARROWING_NOT_THERE, "more slashes than it needs");
    check(MAKE(0, "w/", &error) == 0 && MAKE(music, "r//", &error) == 0, "a path of only slashes");

    /* The fixed doors, and badges that name nothing. */
    check(asks(1, DISK_OP_READ, "/Keyring/k", NULL) == NARROWING_YES
          && asks(1, DISK_OP_READ, "/Home/a", NULL) == NARROWING_NOT_THERE
          && asks(2, DISK_OP_MKDIR, "/Home/Cache", NULL) == NARROWING_YES, "the keyring's and the maps'");
    check(asks(3, DISK_OP_READ, "/Home/a", NULL) == NARROWING_NOT_ITS
          && asks(77, DISK_OP_READ, "/Home/a", NULL) == NARROWING_NOT_ITS
          && asks(music + (1ull << 32), DISK_OP_READ, "/Home/Music", NULL) == NARROWING_NOT_ITS
          && asks(music & 0xffffffffull, DISK_OP_READ, "/Home/Music", NULL) == NARROWING_NOT_ITS, "badges of nothing");
    check(MAKE(77, "r/Home/Music", &error) == 0 && error == DISK_ERR_BAD_OP, "out of nothing");

    /* Given to a process, by who made it and once; used again when it ended. */
    check(!narrowing_give(&all, music, 8, 20) && !narrowing_give(&all, 1, 0, 20), "given by a stranger");
    check(narrowing_give(&all, music, 9, 20) && !narrowing_give(&all, music, 9, 21), "given once");

    /* What a process was given, and nothing for one that made it itself. */
    {
        char held[64], small[8];
        size_t from = 0;
        long n = narrowing_held(&all, 20, &from, held, sizeof held);

        check(n == 32 && memcmp(held, "wHome/Library/Music\0rHome/Music", 31) == 0, "what it holds");
        check(narrowing_held(&all, 9, &from, held, sizeof held) == 0
              && narrowing_held(&all, 0, &from, held, sizeof held) == 0,
              "what its maker holds");
        check(narrowing_held(&all, 20, &from, small, sizeof small) == -1, "what does not fit");

        /* A second one, as for a file a person chose: a page each. */
        last = make(0, "w/Home/Private/a.txt", 21, 9, NULL);
        check(last != 0 && narrowing_give(&all, last, 9, 20), "a second one given");
        from = 0;
        check(narrowing_held(&all, 20, &from, held, 40) == 32 && from != 0, "a page of what it holds");
        n = narrowing_held(&all, 20, &from, held, 40);
        check(n == 20 && from == 0 && memcmp(held, "wHome/Private/a.txt", 20) == 0, "the page after it");
    }

    {
        uint64_t two = make(0, "w/Home/Music\0r/Home/Photos\0w/Home/Photos/a.jpg", 47, 9, NULL), sub;

        check(two != 0 && narrowing_give(&all, two, 9, 40), "two folders and a file given");
        sub = make(two, "r/Home/Photos/b.jpg", 20, 40, NULL);
        check(sub != 0 && asks(sub, DISK_OP_READ, "/Home/Photos/b.jpg", NULL) == NARROWING_YES, "one handed on");
        check(narrowing_take(&all, 40, "/Home/Phot") == 0 && narrowing_take(&all, 41, "/Home/Photos") == 0
              && narrowing_take(&all, 0, "/Home/Photos") == 0, "nothing taken by part of a name, or from another");
        check(narrowing_take(&all, 40, "/home/photos/") == 3, "a folder taken, with what is in it");
        check(asks(two, DISK_OP_READ, "/Home/Photos/a.jpg", NULL) == NARROWING_NOT_THERE
              && asks(sub, DISK_OP_READ, "/Home/Photos/b.jpg", NULL) == NARROWING_NOT_THERE, "gone at once");
        check(asks(two, DISK_OP_WRITE, "/Home/Music/a", NULL) == NARROWING_YES, "the other still its own");
        check(narrowing_take(&all, 40, "/Home/Music") == 1
              && asks(two, DISK_OP_READ, "/Home/Music/a", NULL) == NARROWING_NOT_THERE, "the last one taken");
        check(asks(music, DISK_OP_READ, "/Home/Music/a", NULL) == NARROWING_YES, "nobody else's");
    }

    one = music;
    for (i = 0; i < 1000; i++) {
        last = make(0, "r/Home/Music", 13, 30, NULL);
        check(last != 0, "a thousand by who holds all of /Home");
    }

    check(asks(one, DISK_OP_READ, "/Home/Music/a", NULL) == NARROWING_YES, "still its own");

    {
        size_t room = all.room;

        ended_below = 100;
        for (i = 0; i < 3000; i++) {
            check(make(0, "r/Home/Photos", 14, 200, NULL) != 0 || i >= room, "made in the room of the ended");
            if (all.room != room) {
                break;
            }
        }
        check(i + 3 >= room, "their entries used before more are made");
    }

    check(asks(one, DISK_OP_READ, "/Home/Music/a", NULL) == NARROWING_NOT_ITS
          && asks(last, DISK_OP_READ, "/Home/Music/a", NULL) == NARROWING_NOT_ITS, "an ended process's badge");
    check(asks(1, DISK_OP_READ, "/Keyring/k", NULL) == NARROWING_YES, "a fixed door is never let go");

    /* A program with only part of the disk has a limit. */
    one = make(0, "w/Home/Music", 13, 300, NULL);
    for (i = 0; make(one, "r/Home/Music/a", 15, 301, &error) != 0; i++) {
    }
    check(i == NARROWING_EACH && error == DISK_ERR_NO_ROOM, "too many for one program");
    check(make(one, "r/Home/Music/a", 15, 302, NULL) != 0, "and another still may");

    if (fails > 0) {
        printf("FAIL: %d of %d checks on what a capability to the disk reaches\n", fails, checks);
        return 1;
    }

    printf("PASS: %d checks on what a capability to the disk reaches\n", checks);
    return 0;
}

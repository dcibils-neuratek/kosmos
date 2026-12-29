/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `user/servers/filelock.c` on the Mac: who is let in and who is refused,
 * a process's own locks replaced and split, a lock ended with its process,
 * a deleted file's locks dropped, and random requests held to a table with
 * one entry a byte.
 */

#include "filelock.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define S FILELOCK_SHARED
#define X FILELOCK_EXCLUSIVE
#define N FILELOCK_NONE

static int checks, fails;
static bool dead[8];
static bool no_memory;
static int asked;

static void check(int ok, const char *what)
{
    checks++;

    if (!ok) {
        fails++;
        printf("not ok - %s\n", what);
    }
}

static bool ended(uint32_t owner)
{
    asked++;
    return dead[owner];
}

static void *grow(void *old, size_t bytes)
{
    return no_memory ? NULL : realloc(old, bytes);
}

static struct filelocks fl = { .ended = ended, .grow = grow };
static struct filelock held;

static enum filelock_answer set(uint32_t owner, uint32_t file, uint64_t start, uint64_t end,
                                enum filelock_kind kind)
{
    struct filelock want = { start, end, file, owner, kind };

    return filelock_set(&fl, &want, &held);
}

static void random_steps(void)
{
    enum { BYTES = 24, OWNERS = 4 };
    static enum filelock_kind model[OWNERS][BYTES];
    int wrong = 0;

    fl.used = 0;
    srand(1);

    for (int step = 0; step < 200000 && !wrong; step++) {
        uint32_t who = (uint32_t)(rand() % OWNERS);
        int a = rand() % BYTES, b = a + 1 + rand() % (BYTES - a);
        enum filelock_kind kind = (enum filelock_kind)(rand() % 3);
        bool blocked = false;

        for (int o = 0; o < OWNERS; o++) {
            for (int i = a; i < b && o != (int)who && kind != N; i++) {
                blocked |= model[o][i] == X || (kind == X && model[o][i] == S);
            }
        }

        wrong |= (set(who, 1, (uint64_t)a, (uint64_t)b, kind) == FILELOCK_HELD) != blocked;

        for (int i = a; i < b && !blocked; i++) {
            model[who][i] = kind;
        }

        for (int o = 0; o < OWNERS; o++) {
            for (int i = 0; i < BYTES; i++) {
                enum filelock_kind is = N;
                int found = 0;

                for (size_t l = 0; l < fl.used; l++) {
                    if (fl.list[l].owner == (uint32_t)o && fl.list[l].start <= (uint64_t)i
                        && fl.list[l].end > (uint64_t)i) {
                        is = fl.list[l].kind;
                        found++;
                    }
                }

                wrong |= is != model[o][i] || found > 1;
            }
        }
    }

    check(!wrong, "200,000 random requests agree with a table of bytes");
}

int main(void)
{
    check(set(1, 7, 0, 10, S) == FILELOCK_OK && set(2, 7, 5, 15, S) == FILELOCK_OK,
          "two processes share a range");
    check(set(3, 7, 12, 13, X) == FILELOCK_HELD && held.owner == 2 && held.kind == S,
          "an exclusive lock is refused over a shared one, and says whose");
    check(set(3, 7, 15, 20, X) == FILELOCK_OK, "the bytes after it are free");
    check(set(1, 7, 19, 30, S) == FILELOCK_HELD && held.owner == 3 && held.kind == X,
          "a shared lock is refused over an exclusive one");
    check(set(3, 8, 0, 10, X) == FILELOCK_OK, "another file is another matter");

    set(2, 7, 0, 100, N);
    check(set(1, 7, 0, 10, X) == FILELOCK_OK, "a process's shared lock becomes exclusive");
    check(set(1, 7, 4, 6, N) == FILELOCK_OK && set(2, 7, 4, 6, X) == FILELOCK_OK
          && set(2, 7, 3, 4, S) == FILELOCK_HELD && set(2, 7, 6, 7, S) == FILELOCK_HELD,
          "the middle released, both ends still held");

    asked = 0;
    set(1, 9, 0, UINT64_MAX, X);
    check(asked == 0, "no process is asked about while no lock is in the way");
    check(set(2, 9, 1000, 1001, S) == FILELOCK_HELD, "a lock to the end of the file");
    dead[1] = true;
    check(set(2, 9, 1000, 1001, S) == FILELOCK_OK, "a process that ended holds nothing");
    check(set(2, 7, 0, 4, X) == FILELOCK_OK, "nor any other of its locks");

    filelock_forget(&fl, 9);
    check(set(3, 9, 0, 5000, X) == FILELOCK_OK, "a deleted file's locks are gone");
    check(set(3, 7, 0, 1, X) == FILELOCK_HELD, "and another file's are not");

    dead[1] = false;
    fl.used = 0;
    for (uint64_t i = 0; i < 1000; i++) set(1, 5, i * 2, i * 2 + 1, X);
    check(fl.used == 1000, "a thousand locks are kept");
    size_t room = fl.room;
    dead[1] = true;
    for (uint64_t i = 0; i < room / 2; i++) set(2, 6, i * 2, i * 2 + 1, X);
    check(fl.room == room, "an ended process's locks make room before the list grows");
    no_memory = true;
    while (fl.used + 2 <= fl.room) set(2, 6, 100000 + fl.used * 2, 100001 + fl.used * 2, X);
    size_t used = fl.used;
    check(set(2, 6, 900000, 900001, X) == FILELOCK_NO_MEMORY && fl.used == used,
          "no memory is said, and nothing is changed");
    no_memory = false;
    dead[1] = false;

    random_steps();
    free(fl.list);
    printf("%s: %d checks on file locks, %d failed\n", fails ? "FAIL" : "PASS", checks, fails);
    return fails != 0;
}

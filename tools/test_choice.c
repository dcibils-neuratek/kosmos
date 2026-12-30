/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/* The record of which Kosmos to start, `boot/efi/choice.c`, held on the host. */
#include <stdio.h>
#include <string.h>

#include "choice.h"

static int checks, failed;

static void check(bool ok, const char *what)
{
    checks++;
    if (!ok) {
        failed++;
        printf("  %s\n", what);
    }
}

static uint8_t file[CHOICE_BYTES];

static void store(struct choice *c)
{
    uint8_t sector[CHOICE_SECTOR];
    unsigned at = choice_write(c, sector);

    memcpy(file + at * CHOICE_SECTOR, sector, CHOICE_SECTOR);
}

/* What the loader does: the place started, the record kept first. */
static unsigned start(void)
{
    struct choice c;
    bool changed;
    unsigned place;

    if (!choice_read(file, sizeof(file), &c)) {
        return 0;
    }
    place = choice_start(&c, &changed);
    if (changed) {
        store(&c);
    }
    return place;
}

static struct choice now(void)
{
    struct choice c;

    memset(&c, 0, sizeof(c));
    check(choice_read(file, sizeof(file), &c), "the record could not be read");
    return c;
}

int main(void)
{
    struct choice c = { .good = 1, .size = { 50, 0 } };
    uint8_t before[CHOICE_BYTES], after[CHOICE_BYTES];
    unsigned cut, at;

    check(start() == 0, "a file of zeros was taken for a record");
    store(&c);
    check(start() == 1 && start() == 1, "the only one was not started");

    /* A new one that reaches the desktop. */
    c = now();
    check(choice_spare(&c) == 2, "the spare place was not the second");
    choice_offer(&c, 60);
    store(&c);
    check(start() == 2, "the new one was not tried");
    c = now();
    choice_keep(&c, 2);
    store(&c);
    check(start() == 2 && start() == 2, "the one that worked was not kept");
    check(now().size[1] == 60, "its size was lost");

    /* One that never does: once, then the good one for ever. */
    c = now();
    choice_offer(&c, 70);
    store(&c);
    check(start() == 1, "the second new one was not tried");
    check(start() == 2 && start() == 2, "one that never got there was started again");
    check(now().trying == 1 && now().tried, "that it failed was forgotten");

    /* A person going back, and an update over the one that failed. */
    c = now();
    choice_keep(&c, 1);
    store(&c);
    check(start() == 1, "going back did not go back");
    c = now();
    choice_offer(&c, 80);
    store(&c);
    check(start() == 2, "an update after going back was not tried");
    c = now();
    choice_keep(&c, 2);
    store(&c);

    /* A write cut anywhere: the record from before, or the new one whole. */
    memcpy(before, file, sizeof(file));
    c = now();
    choice_offer(&c, 90);
    store(&c);
    memcpy(after, file, sizeof(file));
    at = memcmp(before, after, CHOICE_SECTOR) != 0 ? 0 : CHOICE_SECTOR;

    for (cut = 0; cut <= CHOICE_SECTOR; cut++) {
        struct choice got;

        memcpy(file, before, sizeof(file));
        memcpy(file + at, after + at, cut);
        check(choice_read(file, sizeof(file), &got) && got.good == 2
              && got.trying == (cut >= 40 ? 1 : 0),
              "a write cut short lost the record");
    }

    /* Every byte of a record matters. */
    for (cut = 0; cut < 40; cut++) {
        memcpy(file, after, sizeof(file));
        file[at + cut] ^= 0x10;
        check(now().trying == 0, "a damaged record was believed");
    }

    /* The count wrapping round. */
    memset(file, 0, sizeof(file));
    c = (struct choice){ .sequence = 0xfffffffeu, .good = 1, .size = { 50, 60 } };
    store(&c);
    choice_keep(&c, 2);
    store(&c);
    check(now().good == 2, "the newer record was lost when the count wrapped");
    check(!choice_read(file, CHOICE_BYTES - 1, &c), "half a file was read");

    /* A start that does not finish: the next is careful, once. */
    {
        static const bool expected[] = { false, true, false, false, false };
        bool careful;
        unsigned i;

        memset(file, 0, sizeof(file));
        c = (struct choice){ .good = 1, .size = { 50, 60 } };
        store(&c);

        for (i = 0; i < 5; i++) {
            c = now();
            check(choice_begin(&c, 1, &careful) == (i < 3) && careful == expected[i],
                  "the starts after one that did not finish were wrong");
            store(&c);
        }

        c = now();
        check(choice_finished(&c) && !choice_finished(&c), "a start could not finish");
        store(&c);
        c = now();
        check(choice_begin(&c, 1, &careful) && !careful, "a finished start was not forgotten");
        store(&c);
        c = now();
        check(choice_begin(&c, 2, &careful) && !careful, "another Kosmos was started carefully");
        store(&c);
        check(now().good == 1 && now().size[1] == 60, "the rest of the record was lost");
    }

    if (failed) {
        printf("FAIL: %d of %d checks on which Kosmos to start\n", failed, checks);
        return 1;
    }

    printf("PASS: %d checks on which Kosmos to start: a new one once, kept when it works, "
           "passed over when it does not, and a write cut at every byte\n", checks);
    return 0;
}

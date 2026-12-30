/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Which of the two Kosmoses on a stick to start (`docs/selfupdate.md`).
 *
 * The start-up partition has two places for one: `\boot\kosmos.bin` and
 * `\boot\second.bin`. `\boot\choice` is two sectors, each a whole record.
 * A new record goes over the older one, so a write that is cut short leaves
 * the other to be read.
 *
 * No firmware and no system calls in here: the loader, the server that
 * installs an update and the host test all use it.
 */
#ifndef KOSMOS_BOOT_EFI_CHOICE_H
#define KOSMOS_BOOT_EFI_CHOICE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define CHOICE_SECTOR   512u
#define CHOICE_BYTES    (2u * CHOICE_SECTOR)

struct choice {
    uint32_t sequence;      /* one more with every record written */
    uint8_t good;           /* the place that last reached the desktop, 1 or 2 */
    uint8_t trying;         /* the place of a new one, or 0 */
    bool tried;             /* the new one has been started */
    uint8_t begun;          /* the place of a start not known to have finished, or 0 */
    uint8_t begins;         /* how many in a row did not, 3 at most */
    uint64_t size[2];       /* the bytes of the Kosmos in each place */
};

/* The newer whole record of the file's two. False when neither is whole. */
bool choice_read(const uint8_t *file, size_t bytes, struct choice *out);

/* The next record of `c`, and which sector of the file it goes in. */
unsigned choice_write(struct choice *c, uint8_t sector[CHOICE_SECTOR]);

/*
 * The place to start from. True in `*changed` when the record says something
 * new and must be written before the place is loaded: a new Kosmos is
 * started once, and one that was started and never kept is passed over.
 */
unsigned choice_start(struct choice *c, bool *changed);

/*
 * A start of `place` begins, and is written down until it finishes. True in
 * `*careful` when the one before it did not: the drivers the desktop can do
 * without are then left out. After a careful one that did not finish either,
 * leaving them out is no help, and starts are whole again until one finishes.
 * Returns whether the record changed.
 */
bool choice_begin(struct choice *c, unsigned place, bool *careful);

/* The start reached the desktop. Returns whether the record changed. */
bool choice_finished(struct choice *c);

/* The place an update is written to: the one that is not the good one. */
unsigned choice_spare(const struct choice *c);

/* A new Kosmos of `size` bytes is whole in the spare place. */
void choice_offer(struct choice *c, uint64_t size);

/* The Kosmos in `place` reached the desktop, or a person went back to it. */
void choice_keep(struct choice *c, unsigned place);

#endif

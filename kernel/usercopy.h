/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_USERCOPY_H
#define KOSMOS_USERCOPY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct process;

/*
 * The only way Nebula reads or writes a process's memory. A page may go
 * between the check and the copy, since another thread of the process can
 * unmap it, so the copy itself answers false for a page that is not there.
 */
bool user_read(const struct process *p, void *to, uintptr_t from, size_t n);
bool user_write(const struct process *p, uintptr_t to, const void *from, size_t n);

/* The copy, with no check of the address (`arch/<cpu>/usercopy.S`). For an
 * address `process_may_read` or `process_may_write` has already passed. */
bool user_copy(void *to, const void *from, size_t n);

/* Whether a kernel fault at `pc` was the copy's, and where it goes on. */
extern const char user_copy_failed[];

static inline bool user_copy_faulted(uintptr_t pc)
{
    return pc >= (uintptr_t)&user_copy && pc < (uintptr_t)user_copy_failed;
}

#endif

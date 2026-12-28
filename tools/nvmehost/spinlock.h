/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */

/* `tools/test_nvme.c` runs one thread, so its locks do nothing. */
#ifndef NVMEHOST_SPINLOCK_H
#define NVMEHOST_SPINLOCK_H

struct spinlock { const char *name; };

#define SPINLOCK(n) { n }

static inline unsigned long spin_lock(struct spinlock *l) { (void)l; return 0; }
static inline void spin_unlock(struct spinlock *l, unsigned long f) { (void)l; (void)f; }

#endif

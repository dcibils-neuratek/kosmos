/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_ENDED_H
#define KOSMOS_ENDED_H

/*
 * **Whether a process has ended**, for a server holding something on
 * behalf of a process that may have died without telling it
 * (`docs/restart.md`, step 4): the stack's port bound by an `mdnsd` that
 * is gone, a card driver's ring attached by a stack that is gone.
 *
 * Asked only when it matters - when somebody else wants the thing - so
 * nothing watches for deaths. Process ids are never reused, so an id the
 * process table does not list has ended, and one it lists as exited has
 * too. A table too big to read whole, or memory not to be had, says
 * nothing: the answer is "not ended", and the thing stays held.
 *
 * The one copy (`CLAUDE.md`, *Kits, servers and drivers supply*): the
 * stack's was the first, and the card driver wanted the same.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>

#include "kosmos.h"

static inline bool kosmos_process_ended(uint32_t id)
{
    unsigned long room = 128;

    if (id == 0) {
        return false;
    }

    for (;;) {
        struct proc_info *table = malloc(room * sizeof *table);
        long n, i;

        if (table == NULL) {
            return false;
        }

        n = kosmos_proctable(table, room);

        if (n >= 0 && (unsigned long)n < room) {
            bool ended = true;

            for (i = 0; i < n; i++) {
                if (table[i].id == id) {
                    ended = table[i].exited != 0;
                    break;
                }
            }

            free(table);
            return ended;
        }

        free(table);

        if (n < 0 || room >= 65536) {
            return false;
        }

        room *= 2;
    }
}

#endif

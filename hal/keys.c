/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The keys processes press, for every board (`hal_key_push`).
 *
 * **What a key types is not decided in Nebula any more** (`docs/keys.md`,
 * K2, 0.12.276). This file used to hold the US layout as two 128-byte
 * tables and the four functions that turned a key into characters and
 * escape sequences - `hal_key_char`, `hal_key_sequence`, `hal_key_super`
 * and `hal_key_chord` - with the keypad's characters and a held USB key's
 * repeat. Every keyboard driver called them, and kept Shift, Control, Alt,
 * Caps Lock and Super itself, three times over. All of that is the Keymap
 * Kit's now (`user/kits/keymap/`), run by the console server, which reads
 * which key went down or up and decides the rest: the layout, dead keys,
 * repeat the same on every keyboard.
 *
 * What stays is what the hardware said, from a keyboard whose driver is a
 * process - a USB keyboard, a game pad, a Bluetooth keyboard: a queue of
 * transitions in evdev's numbering, merged by each board's `hal_key_event`
 * with its own keyboard's.
 */

#include <stdbool.h>
#include <stddef.h>

#include "hal.h"
#include "kernel.h"
#include "keys.h"
#include "spinlock.h"

/*
 * **The keys processes press** (`hal_key_push`): a queue, and which codes are
 * down, so a driver that ends holding one can have it let go. Pushed by a
 * syscall on any core and taken by the console server's on any other, so
 * under a lock - which masks interrupts, as every lock here does.
 *
 * Two hundred and fifty-six: a USB keyboard's keys are only events now,
 * and the console server reads them as it wakes, so the queue holds what
 * a fast typist sends while it is busy. One that is full refuses the
 * press rather than dropping one already queued, and a release is never
 * refused while there is room for one - the order of the checks below is
 * so a key cannot be held for ever by a full queue.
 */
#define PUSHED 256u

static struct spinlock pushed_lock = SPINLOCK("pushed keys");
static struct { uint16_t code; uint8_t down; } pushed[PUSHED];
static unsigned pushed_head, pushed_tail;
static uint32_t pushed_held[(KEY_PUSH_MOST + 1u) / 32u];

static bool pushed_put(unsigned code, bool down)
{
    unsigned next = (pushed_head + 1u) % PUSHED;

    if (next == pushed_tail) {
        return false;
    }

    pushed[pushed_head].code = (uint16_t)code;
    pushed[pushed_head].down = down ? 1u : 0u;
    pushed_head = next;

    if (down) {
        pushed_held[code / 32u] |= 1u << (code % 32u);
    } else {
        pushed_held[code / 32u] &= ~(1u << (code % 32u));
    }

    return true;
}

bool hal_key_push(unsigned code, bool down)
{
    unsigned long flags;
    bool took;

    if (code > KEY_PUSH_MOST) {
        return false;
    }

    flags = spin_lock(&pushed_lock);
    took = pushed_put(code, down);
    spin_unlock(&pushed_lock, flags);

    return took;
}

bool hal_key_release_all(void)
{
    unsigned long flags = spin_lock(&pushed_lock);
    bool any = false;
    unsigned code;

    for (code = 0; code <= KEY_PUSH_MOST; code++) {
        if ((pushed_held[code / 32u] & (1u << (code % 32u))) != 0) {
            any = true;

            /* A full queue loses the release; the bit goes either way, so
             * the next driver's press of the same key is not a no-op. */
            if (!pushed_put(code, false)) {
                pushed_held[code / 32u] &= ~(1u << (code % 32u));
            }
        }
    }

    spin_unlock(&pushed_lock, flags);
    return any;
}

bool keys_pushed_event(unsigned *code, bool *down)
{
    unsigned long flags = spin_lock(&pushed_lock);
    bool got = pushed_head != pushed_tail;

    if (got) {
        *code = pushed[pushed_tail].code;
        *down = pushed[pushed_tail].down != 0;
        pushed_tail = (pushed_tail + 1u) % PUSHED;
    }

    spin_unlock(&pushed_lock, flags);
    return got;
}

bool keys_pushed_pending(void)
{
    return pushed_head != pushed_tail;      /* a hint; the lock decides above */
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Keymap Kit: a key's place and whether it went down or up, in; what it
 * typed, out (docs/keys.md, *The architecture*).
 *
 * A layout is a `.keys` file, made from xkeyboard-config's files by
 * tools/xkb2keys.py. `keymap_parse` reads one into a `struct keymap` - a
 * fixed shape, so it can be handed to another process in a region and
 * checked there by its bounds rather than parsed again. The parser runs in
 * the caller, where a fault is the caller's.
 *
 * `keymap_key` is the key path: one transition in, one event out, in the
 * same call, with no allocation and nothing waited on. The state - which
 * modifiers are held, Caps Lock, a dead key waiting, the key repeating - is
 * the caller's, in a `struct keymap_state`, and time is handed in, so the
 * kit can be driven by a test as exactly as by a keyboard.
 *
 * Keys are numbered as Linux's evdev numbers them (KEY_A is 30), which is
 * xkb's keycode less 8 - a key's place on the keyboard, not what it types.
 *
 * Freestanding: no libc, so the console server can carry it as well as a
 * host test.
 */
#ifndef KOSMOS_KEYMAP_H
#define KOSMOS_KEYMAP_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define KEYMAP_KEYS     256     /* evdev numbers 0-255                  */
#define KEYMAP_LEVELS   4       /* alone, Shift, AltGr, AltGr Shift     */
#define KEYMAP_DEADS    32      /* dead keys one layout may use         */
#define KEYMAP_COMBOS   1024    /* dead key + character combinations    */
#define KEYMAP_NAME     64
#define KEYMAP_DEADNAME 24

#define KEYMAP_MAGIC    0x4b4d4150u     /* "KMAP" */
#define KEYMAP_VERSION  1

/* A level is a code point, or a dead key: KEYMAP_DEAD | its index. 0 is
 * nothing. */
#define KEYMAP_DEAD     0x80000000u

/* What Caps Lock does to a key: shifts levels 1 and 2, or all four. */
#define KEYMAP_CAPS12   1
#define KEYMAP_CAPS34   2

struct keymap_combo {
    uint16_t dead;              /* the dead key's index                 */
    uint16_t reserved;
    uint32_t base;              /* the character typed after it         */
    uint32_t result;            /* what the two make                    */
};

struct keymap {
    uint32_t magic;             /* KEYMAP_MAGIC                          */
    uint32_t version;           /* KEYMAP_VERSION                        */
    char     name[KEYMAP_NAME]; /* "Spanish (Latin American)", NUL-ended */
    uint32_t level3;            /* the key that is AltGr, 0 for none     */
    uint32_t ndead;
    uint32_t ncombo;
    uint32_t sym[KEYMAP_KEYS][KEYMAP_LEVELS];
    uint8_t  caps[KEYMAP_KEYS];
    uint32_t dead_alone[KEYMAP_DEADS];  /* what a dead key types alone   */
    char     dead_name[KEYMAP_DEADS][KEYMAP_DEADNAME];
    struct keymap_combo combo[KEYMAP_COMBOS];   /* by dead, then base    */
};

struct keymap_error {
    unsigned line;              /* 1-based; 0 when it is the whole file  */
    char     message[64];
};

/* An event, as `struct con_key` will carry it (docs/keys.md): 16 bytes. */
#define KEYMAP_DOWN     0x01    /* pressed; absent, released            */
#define KEYMAP_REPEAT   0x02    /* made by repeat, not by the keyboard  */
#define KEYMAP_DEADWAIT 0x04    /* a dead key is waiting for the next   */

#define KEYMAP_SHIFT    0x01
#define KEYMAP_CONTROL  0x02
#define KEYMAP_ALT      0x04
#define KEYMAP_SUPER    0x08
#define KEYMAP_ALTGR    0x10
#define KEYMAP_CAPS     0x20

struct keymap_event {
    uint16_t code;              /* evdev's number                        */
    uint8_t  flags;             /* KEYMAP_DOWN, _REPEAT, _DEADWAIT       */
    uint8_t  mods;              /* KEYMAP_SHIFT ... KEYMAP_CAPS          */
    uint32_t base;              /* what the key types alone              */
    char     text[8];           /* what it typed, UTF-8, NUL-padded      */
};

struct keymap_state {
    uint16_t held;              /* modifier keys held, a bit each        */
    uint8_t  caps;              /* Caps Lock on                          */
    uint8_t  dead;              /* a dead key waiting: its index + 1     */
    uint16_t repeat_code;       /* the key repeating, 0 for none         */
    uint16_t reserved;
    uint32_t delay_ms;          /* before the first repeat               */
    uint32_t interval_ms;       /* between repeats                       */
    uint64_t repeat_at;         /* when the next repeat is due           */
};

/* Read a `.keys` file of `len` bytes, which need not end in NUL. 0, or -1
 * with `err` saying which line and why; `out` is then not a layout. */
int keymap_parse(const char *text, size_t len, struct keymap *out,
                 struct keymap_error *err);

/* A layout handed over whole, held to its bounds: 0 if it can be used. */
int keymap_check(const struct keymap *km);

/* Nothing held, Caps Lock off, nothing waiting; repeat at 500 ms then
 * every 33 ms. */
void keymap_reset(struct keymap_state *st);
void keymap_set_repeat(struct keymap_state *st, uint32_t delay_ms,
                       uint32_t interval_ms);

/* A key went down or up at `now_ms`. Always makes one event. */
void keymap_key(struct keymap_state *st, const struct keymap *km,
                unsigned code, bool down, uint64_t now_ms,
                struct keymap_event *out);

/* 1 and an event if the held key is due to repeat at `now_ms`, else 0. A
 * caller that comes late gets one repeat, not the ones it missed. */
int keymap_repeat(struct keymap_state *st, const struct keymap *km,
                  uint64_t now_ms, struct keymap_event *out);

/* A click elsewhere, or focus moving: a waiting dead key is dropped. */
void keymap_cancel(struct keymap_state *st);

/* What `code` types with `mods` (KEYMAP_SHIFT, _ALTGR and _CAPS count; the
 * rest are ignored), before dead keys: a code point, KEYMAP_DEAD | a dead
 * key's index, or 0 for nothing. */
uint32_t keymap_typed(const struct keymap *km, unsigned code, uint8_t mods);

/*
 * **An event as the bytes a terminal would have sent** (docs/keys.md, K2):
 * what the kernel's `hal/keys.c` made of a key until 0.12.276, made here
 * from the event instead, so the shell, the line editor and every window
 * that reads `key` see what they saw before - the text in UTF-8, and
 * xterm's sequences for the rest: an arrow `ESC [ A`, with modifiers
 * `ESC [ 1 ; m A`; Control with a letter its control character, with any
 * other key `ESC [ c ; m u`; a character with Super, or with Control and
 * Alt, `ESC [ 27 ; m ; c ~`; and Super tapped alone, on its release,
 * `ESC [ 1 ; 9 ~`. Return is byte 10, as it always was here.
 *
 * Writes at most KEYMAP_BYTES_MAX bytes into `out` and answers how many;
 * 0 for an event that types nothing. `st` is whether Super is held and
 * whether anything was pressed while it was - the caller's, zeroed to
 * begin.
 */
#define KEYMAP_BYTES_MAX 16

struct keymap_bytes_state {
    uint8_t super_used;         /* a key went down while Super was held  */
    uint8_t reserved[3];
};

size_t keymap_bytes(struct keymap_bytes_state *st, const struct keymap *km,
                    const struct keymap_event *ev,
                    char out[KEYMAP_BYTES_MAX]);

/* xkb's name for a key ("AD01") and its evdev number, both ways: -1, or
 * NULL, for a key the kit has no name for. */
int keymap_code(const char *name, size_t len);
const char *keymap_key_name(unsigned code);

#endif

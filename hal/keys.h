/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * What a key means. See `hal/keys.c` for why one table serves both the
 * virtio keyboard and the i8042 on a real PC.
 */
#ifndef KOSMOS_HAL_KEYS_H
#define KOSMOS_HAL_KEYS_H

#include <stdbool.h>

/*
 * The keys that are not characters.
 *
 * A keymap has one byte per keycode, and an arrow is not one byte: over a
 * serial line it arrives as escape, '[', and a letter, because that is what
 * a terminal sends. On a real keyboard it is a single keycode with no
 * character at all - so with a keymap alone, `keymap_plain[108]` is zero,
 * the key produces nothing, and arrows work over the cable and do nothing
 * in the window.
 *
 * That is exactly what happened, and it hid for a while: every automated
 * check types over the serial line, where arrows had always worked.
 */
#define KEY_HOME        102
#define KEY_UP          103
#define KEY_PAGEUP      104
#define KEY_LEFT        105
#define KEY_RIGHT       106
#define KEY_END         107
#define KEY_DOWN        108
#define KEY_PAGEDOWN    109
#define KEY_INSERT      110
#define KEY_DELETE      111

/* The function keys and Tab, which a sequence carries once a modifier is
 * held (`hal_key_sequence`). F1 to F10 run on from 59; F11 and F12 were
 * added to the PC keyboard later and are numbered after the keypad. */
#define KEY_TAB         15
#define KEY_F1          59
#define KEY_F10         68
#define KEY_F11         87
#define KEY_F12         88

#define KEY_LEFTCTRL    29
#define KEY_LEFTSHIFT   42
#define KEY_RIGHTSHIFT  54
#define KEY_LEFTALT     56
#define KEY_CAPSLOCK    58
#define KEY_RIGHTCTRL   97
#define KEY_RIGHTALT    100

/*
 * **The key with three names and one meaning.**
 *
 * Windows on a PC keyboard, Command on an Apple one, Super on most of the
 * free desktops - and one usage as far as the hardware is concerned: HID
 * 0xE3 and 0xE7, which scancode set 1 delivers as `E0 5B` and `E0 5C`.
 *
 * Named for what it *does* rather than for whose logo is printed on it,
 * because that is the only name that stays true across the keyboards this
 * system will meet. A PC keyboard maps Windows to it, an Apple keyboard
 * maps Command, and nothing above the HAL learns the difference - which is
 * the `arch/` versus `hal/` line applied to a key instead of a chip.
 *
 * 125 and 126 are evdev's numbers, so the virtio driver needs no table
 * entry at all: it is handed these already. See the note at the top of
 * `keys.c` about why the two drivers can share one language.
 */
#define KEY_LEFTMETA    125
#define KEY_RIGHTMETA   126

/* The volume keys, evdev's numbers like every code here. Above the typing
 * block, so `hal_key_char` answers -1 for them and they travel only as raw
 * events, which is where the window manager takes them. */
#define KEY_MUTE           113
#define KEY_VOLUMEDOWN     114
#define KEY_VOLUMEUP       115

/* And the media keys beside them, raw events only for the same reason. The
 * window manager sends them to whatever is making sound (`usb.md` 9d). */
#define KEY_NEXTSONG       163
#define KEY_PLAYPAUSE      164
#define KEY_PREVIOUSSONG   165
#define KEY_STOPCD         166

/* Print Screen, evdev's SysRq - a screenshot (`user/bin/programs/wm.lua`).
 * A raw event only, like the volume keys. */
#define KEY_SYSRQ           99

/* And the keys a laptop's firmware reports rather than its keyboard: the
 * power button, a fixed ACPI event, and brightness down and up, which the
 * ThinkPad's embedded controller raises as queries 15h and 14h
 * (`hal/pc/ec.c`). Evdev's numbers again, and raw events only. */
#define KEY_POWER          116
#define KEY_BRIGHTNESSDOWN 224
#define KEY_BRIGHTNESSUP   225

/*
 * The keys processes pressed (`hal_key_push`), for a board's
 * `hal_key_event` and `hal_input_pending` to merge with its own.
 */
bool keys_pushed_event(unsigned *code, bool *down);
bool keys_pushed_pending(void);

/*
 * And what those keys *typed*: a character, or -1 when there is none.
 *
 * A key is two things and both have to reach somebody. The event goes to
 * the window manager; the character goes to the console server, the shell
 * and every program reading a line, which know nothing about keyboards.
 * A board's `hal_getchar` reads this beside its own keyboard's.
 */
int keys_pushed_char(void);
bool keys_pushed_char_pending(void);

/*
 * Room for the longest sequence a key can make, and its terminator:
 * `ESC [ 126 ; 6 u` is eight bytes. A driver's queue and the buffer handed
 * to the two functions below are this size, so no sequence is cut short -
 * the queues were eight, and cut `ESC [ 126 ; 6 u` to nothing but its
 * start without a word.
 */
#define KEY_SEQUENCE_MAX 16

/*
 * **The modifiers held**, as xterm counts them: its modifier number less
 * one. A sequence carries them as that number - 1 plus these - so Super with
 * Right is `ESC [ 1 ; 9 C` and Super with Alt and Right `ESC [ 1 ; 11 C`.
 */
#define KEY_MOD_SHIFT   1u
#define KEY_MOD_ALT     2u
#define KEY_MOD_CTRL    4u
#define KEY_MOD_SUPER   8u

/*
 * The escape sequence a terminal would have sent for a key, with the
 * modifiers that were held, or NULL for a key that is a character.
 * Written into `out`, which the caller owns, so that two keyboards on two
 * cores cannot write one buffer; `keys.c` has the shapes and why they are
 * xterm's.
 */
const char *hal_key_sequence(unsigned code, unsigned mods,
                             char out[KEY_SEQUENCE_MAX]);

/* The character a key produces, or -1 for a key that says nothing. */
int hal_key_char(unsigned code, bool shift, bool ctrl, bool caps);

/*
 * A character typed with Super held as one escape sequence - Alt, when
 * `mods` has it, inside it too - or Super tapped alone when `c` is not
 * positive, written into `out`. `keys.c` has the shapes and why they are
 * xterm's.
 */
const char *hal_key_super(int c, unsigned mods, char out[KEY_SEQUENCE_MAX]);

/*
 * A character held with Control and Alt, or with Super, as
 * `ESC [ 27 ; m ; c ~` - `c` the character without Control.
 */
const char *hal_key_chord(int c, unsigned mods, char out[KEY_SEQUENCE_MAX]);

#endif

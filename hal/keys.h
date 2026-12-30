/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Keys by evdev's numbers, which every keyboard driver hands on - the i8042
 * turns scancode set 1 into them, virtio and USB arrive with them. What a
 * key *types* is the console server's Keymap Kit's (`docs/keys.md`, K2);
 * `hal/keys.c` keeps only the keys processes press.
 *
 * evdev's codes were taken from the XT scancodes, so through the whole
 * typing block the two are the same number - `KEY_A` is 30 because the
 * original PC keyboard sent 0x1E for A - and only the extended keys need a
 * table (`i8042.c`, `extended_code`).
 */
#ifndef KOSMOS_HAL_KEYS_H
#define KOSMOS_HAL_KEYS_H

#include <stdbool.h>

/* The keys that are not characters: the arrows and the block above them. */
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

/* The function keys and Tab. F1 to F10 run on from 59; F11 and F12 were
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

/* The volume keys, evdev's numbers like every code here. They type
 * nothing, and the window manager takes them from the events. */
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

/* A laptop's lid, held down while it is shut. Evdev has a switch for it
 * rather than a key, so the number is one evdev leaves free. */
#define KEY_LID            250

/*
 * The keys processes pressed (`hal_key_push`), for a board's
 * `hal_key_event` and `hal_input_pending` to merge with its own.
 */
bool keys_pushed_event(unsigned *code, bool *down);
bool keys_pushed_pending(void);

#endif

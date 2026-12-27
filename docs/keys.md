# Keys

The first item of the daily-driver list (`roadmap.md`, *A daily driver*,
the order agreed on 18 November 2026; `state.md`, item 3): "keys -
Control-W given back, the desktop's keys on Super, press and release
delivered, layouts and dead keys out of Nebula, Latin American first".
Diego, 18 November, choosing the first layout: "Latin".

This document is the feature set, what the code does today, the
architecture, the steps and the decisions. `keys.html` is Preferences'
Keyboard page and the Super keys as they would look, and
`keys-architecture.png` is the picture of what it stands on. Written on 29
November 2026; agreed 30 November 2026, every decision as recommended but
the keyboard question (decision 3), asked again. K1 built on 5 December
2026 (`testing.md` 18.1180), K2 and K3 the same day (18.1181, 18.1182); K4 onward to be.

The review before 0.12.0 named the cause (`review.md`, *Rethink*, *How a
key reaches an application*): one decision, a key turned into a character
inside the kernel through one US table, is behind four gaps - no layouts,
no dead keys, no key releases for a web page, and a prefix key that had to
be invented because there was no modifier to spare. This design undoes that
decision and closes the four together.

## What a person can do

- **Type Spanish on a Latin American keyboard**: ñ and Ñ on their own key;
  á é í ó ú by the dead acute key to the right of P, ü by Shift on the same
  key; ¿ and ¡ on the key left of Backspace; < and > on the key beside the
  left Shift; @ on AltGr Q; the euro sign on AltGr E; { } [ ] where the
  keyboard prints them.
- **Choose the layout** in Preferences, Keyboard: Latin American, Spanish,
  US, and US International, with a picture of the keyboard as the layout
  has it and a field to try it in. The choice holds for the desktop, the
  Terminal, the shell at the machine's own prompt, the lock screen and
  every application.
- **Know what a dead key does**: the page lists each dead key of the chosen
  layout and what it makes, and says the rule - the accent, then the
  letter; the accent, then Space for the accent alone.
- **Hold a key and have it repeat**, on every keyboard the same way, with
  the delay and the rate set on the same page.
- **Control-W in every application**: it closes a tab in JetSki, deletes a
  word at the shell's prompt and in the Terminal, and closes a window
  elsewhere. Nothing waits for a second key after it.
- **Every key the desktop keeps is a Super chord**, and Shortcuts lists
  them all, drawn with the caps the chosen layout prints. The commands
  that were behind Control-W move to Super.
- **Control-C in the Terminal stops the program**, as on every other
  system, because the keys reach the application that has the keyboard.
- **A web page sees a key go down and come up**: a game in JetSki that
  moves while a key is held works, and `KeyboardEvent.key` says `ñ`.
- **A game, the Linux sandbox and a remote screen get the same keys** a
  text field gets, from the same layout.

## What exists, read from the code

### From the key to the window

Three keyboards reach the machine, and all three end in the kernel:

| Keyboard | Driver | What it hands on |
|---|---|---|
| PS/2, the T14's and QEMU's | `hal/pc/i8042.c`, in the kernel | scancode set 1, extended codes through `extended_code`, as evdev numbers |
| virtio-input, QEMU's on both boards | `hal/virtio/input.c`, in the kernel | evdev numbers, as the device sends them |
| USB, the M700's only keyboard | `user/drivers/usb/xhci.c`, a process | HID usages turned into evdev numbers by `usb_decode_key` (`usb_decode.c`), then `kosmos_key_push` |

Each of the three then does the same two things in the kernel:

1. **It records a transition**: the code and whether it went down
   (`keyq_put` in `input.c`, `key_transition` in `i8042.c`, `pushed_put` in
   `hal/keys.c`). `hal_key_event` hands these out, and `SYS_KEY_EVENT`
   gives them to the one process that owns the console.
2. **It makes characters**: it keeps Shift, Control, Alt, Caps Lock and
   Super itself, and calls `hal_key_char`, `hal_key_sequence`,
   `hal_key_super` and `hal_key_chord` in `hal/keys.c`, then queues the
   bytes. `hal_getchar` merges those with the serial line, and
   `SYS_GETCHAR` hands them out.

So the modifier state machine is written three times, once per driver, and
the keymap once:

- **`keymap_plain` and `keymap_shift`**: 128 bytes each, the US layout, in
  `hal/keys.c`. There is no third level. The comment "the right is AltGr,
  which types" appears in all three drivers, and nothing implements it:
  Right Alt is dropped.
- **Code 86, the key beside the left Shift**, is zero in both tables. USB
  maps HID 0x64 to it correctly (`usb_decode.c`, "the key beside the left
  shift"), and the kernel then types nothing for it. On a Latin American or
  Spanish keyboard that is the < > key, so **< and > cannot be typed from
  their own key today**.
- **Characters are bytes.** The tables hold ASCII only, and the byte
  stream has no way to carry a character past 255. `keys.lua` numbers a
  character 0 to 255 (`keys.parts`), and the kit's text field inserts
  `string.char(c)` only for 32 to 126 (`ui.lua`, around line 2884). A
  pasted é arrives whole; a typed one cannot exist.
- **Key repeat is the kernel's for USB** (`REPEAT_AFTER`, `REPEAT_EVERY`
  in `hal/keys.c`, Diego's backspace of 3 October), and the keyboard's own
  for PS/2 and virtio. Three behaviours, one of them unsettable.
- **Super is turned into escape sequences** in the kernel: tapped alone
  `ESC [ 1 ; 9 ~`, with a character `ESC [ 27 ; 9 ; c ~`, with an arrow
  `ESC [ 1 ; 9 C`. The "tapped with nothing between" rule is written in
  all three drivers.

**That is the keymap work Nebula does now**, and "out of Nebula" means
taking all of it out: the two tables, the four functions that turn a key
into bytes, the keypad's characters, the repeat, and the three copies of
the modifier state. What stays in the kernel is what the hardware said:
which key, in evdev's numbering, went down or up. Turning a PS/2 scancode
into that number stays in `i8042.c`, because it is a fact about the device
and not about the person's language.

### The console server

`user/servers/console.c` owns `SYS_GETCHAR` and `SYS_KEY_EVENT`. It runs the
line editor for the shell at the machine's prompt, keeps what was typed
ahead (`typed[]`), and answers the window manager's `wait` with both
streams side by side: up to 64 bytes in `keys[]` and up to 32 transitions in
`events[]` (`conproto.h`, `struct con_reply`, 1612 bytes of a 2048-byte
message).

### The window manager

`wm.lua` reads both streams each pass (around line 8220):

- **The bytes** go through `key` in `user/lib/wm/keys.lua`, a state machine
  that collects escape sequences to find Super's chords (`super_chord`),
  takes Alt+Tab, takes **Control-W as a prefix** (`KEY_PREFIX = 23`), turns
  Control-A, C, X and V into the intents `selectall`, `copy`, `cut` and
  `paste` (`EDIT_KEYS`), and posts what is left to the focused window as
  `key` events, one per byte.
- **The transitions** go through the volume and brightness keys, the
  screenshot keys (Print Screen, Control Alt 1) and the switcher, and the
  rest to the focused window as `rawkey`, always - "a key's release goes
  where its press went" (`raw_to_focused`).

**Where Control-W is taken from applications**: `wm/keys.lua`, `key`,
`if c == KEY_PREFIX then prefix = true`. After it, `prefixed` reads Tab
(next window), Q (end the desktop), C (a literal Control-C), Control-W (a
literal Control-W) and an arrow (move the window 16 pixels). So:

- JetSki closes a tab only on Super-W or a "real" Control-W, which is
  Control-W pressed twice (`jetski.lua`, `close_key`).
- The shell's line editor binds Control-W to the word behind
  (`user/lib/shell/lineedit.lua`), which works at the machine's prompt and
  not in the Terminal, where the window manager has it.
- **Control-C never reaches the Terminal as a key**: the window manager
  turns it into the `copy` intent, the Terminal has no `on_edit`, and its
  `c == 3` interrupt is reached only through Control-W C.

### Who reads what

- **Applications on the kit** (`ui.lua`) read `key` and decode it with
  `keys.decoder`; they ignore `rawkey`.
- **Games and C programs** read `rawkey`: Doom, Quake, the Super
  Nintendo, Flight, Cafesa3D, Camera, the Linux sandbox, and the Window
  Kit's `KW_RAWKEY` (`WM_EV_RAWKEY` in `wmproto.h`, Quake III's Q1).
- **JetSki** hands WebKit a character and makes up its press and release
  together (`user/kits/webkit/webkit.cpp`, `keyInto` and `send`): a
  `KeyDown` and a `KeyUp` back to back, the DOM's `code` guessed from a US
  punctuation table. A page never learns how long a key was held.
- **The Linux sandbox** sends evdev codes to the guest, which applies its
  own layout, US by default.

### One more thing found

`Super+º` (Shortcuts over everything) is bound to code 96 in our numbering,
the key left of 1. On a Spanish keyboard that key prints º; on a Latin
American one it prints | ° ¬. The label was written from one keyboard, and
with layouts the label comes from the layout (decision 3 asks which
keyboard Diego's are).

## The architecture

### Where a key becomes a character

```
  keyboard        PS/2 · virtio · USB · Bluetooth, later
     |
  Nebula          which key, down or up, in evdev's numbering    (C)
     |            hal_key_event, SYS_KEY_EVENT - nothing else
  console server  the Keymap Kit: layout, modifiers, AltGr,     (C)
     |            dead keys, repeat -> a key event with its text
     +--> its own line editor, for the shell at the prompt
     |
  window manager  Super's chords, Alt+Tab, the machine's keys   (Lua)
     |            matched on the event; the rest to the window
  window          text from `key`, or press and release from
                  `keydown` and `keyup` for a window that asks
```

**Nebula reports keys.** `hal_key_event` is the keyboard's only door, as
`hal/hal.h` already describes it, and `hal_getchar` goes back to being the
serial line alone. The serial line keeps its characters: a terminal at the
far end of a cable has applied its own layout already, and what arrives
there is text.

**The console server applies the layout**, with a new **Keymap Kit**,
`user/kits/keymap/`, in C. The console is the one process that reads input
(`owns_console`), it serves the machine's prompt when there is no desktop,
and the key path's timing depends on it - which is the layer rule for C. It
calls nobody while it does this: a key in, an event out, in the same pass.

For each transition the kit produces one event, a declared shape in
`conproto.h` that replaces both `keys[]` and today's `struct con_key`:

```c
struct con_key {               /* 16 bytes; 32 a reply, as now */
    uint16_t code;             /* evdev's number: the key's place */
    uint8_t  flags;            /* CON_KEY_DOWN, _REPEAT, _DEAD */
    uint8_t  mods;             /* Shift, Alt, Control, Super, AltGr, Caps */
    uint32_t base;             /* what the key types alone, as a code point */
    char     text[8];          /* what it typed, UTF-8; empty for none */
};
```

A reply grows from 1612 to 1804 bytes and still fits one message. `base` is
what the window manager matches a chord on, so Super+Q is the key that
types q whatever else is held. `text` is empty for a modifier, a release,
a dead key waiting, and a key held with Control, Alt or Super.

**The window manager stops parsing escape sequences to find its own
keys.** `wm/keys.lua`'s `held_seq` and `super_chord` go: a Super chord is
an event with Super in `mods`. For a window that reads characters, the
window manager makes the same bytes as today from each event, UTF-8 for
text and xterm's sequences for the rest (`keys.bytes`, in `keys.lua`, Lua,
pure, held by `test_keys.lua`), so nothing that reads `key` has to change
for K2.

### Layouts as files

A layout is a file in `/Kosmos/Keyboards/`: `latam.keys`, `es.keys`,
`us.keys`, `us-intl.keys`. One line a key, the key by xkb's name, four
levels - alone, Shift, AltGr, AltGr Shift:

```
# Spanish (Latin American), from xkeyboard-config's symbols/latam "basic"
TLDE  |      °            ¬           ¬
AE01  1      !            |           ¡
AE02  2      "            @
AE12  ¿      ¡            dead_cedilla
AD01  q      Q            @
AD03  e      E            €
AD11  dead_acute  dead_diaeresis  dead_diaeresis  dead_abovering
AC10  ñ      Ñ            ~
AC11  {      [            dead_circumflex
BKSL  }      ]            dead_grave
LSGT  <      >            \           |
```

xkb's key names (`AD11`, `LSGT`) are positions, and they map to evdev's
numbers by one table in the kit (xkb's own `evdev` keycodes file is that
table, less 8). **The files are made by a build step from xkeyboard-config's
own `symbols/` files, vendored unmodified** under `assets/xkb/` with its
licence, as `assets/fonts/` holds BDF and `tools/bdf2c.py` converts it:
`tools/xkb2keys.py` resolves `include`s and writes the four levels out.
What is in the tree is what xkeyboard-config released, and what Kosmos
reads is a file a person can open and check.

**The dead keys' table is made the same way**, from libX11's
`nls/en_US.UTF-8/Compose.pre`, vendored: for each dead key a layout uses,
every letter it combines with. `dead_acute` then `e` is é, `dead_diaeresis`
then `u` is ü, `dead_circumflex` then `a` is â.

**Who reads a file, and who gets the result**: the window manager reads
the chosen file when the setting changes, never in the key path, and the
kit parses it into a fixed `struct keymap` - 256 keys by four levels of
code points, and the dead keys' combinations - in a region it hands the
console server with `CON_OP_LAYOUT`. The console checks the struct's bounds
and takes it. A server receives a declared shape (*Principles*), so the
parser runs in the caller, where a fault is the caller's. At boot, before
the window manager, init does the same from `/Home/Preferences/keyboard`,
so the machine's own prompt types the same layout.

### Dead keys

The rules, which the kit holds and the tests check, as Windows and X both
do them:

- a dead key then a letter it combines with: the combined letter (´ e → é);
- a dead key then Space: the accent by itself (´ Space → ´) - what
  Compose.pre gives for the dead key twice, since for Space it gives an
  apostrophe after dead_acute and a quotation mark after dead_diaeresis,
  where Windows types ´ and ¨;
- a dead key twice: the accent by itself (´ ´ → ´);
- a dead key then a letter it does not combine with: the accent, then the
  letter (´ x → ´x);
- a dead key then Escape, Backspace, an arrow or a click elsewhere: nothing,
  and the key that ended it does what it does.

The event that made a dead key wait carries `CON_KEY_DEAD` and no text, so
the Keyboard page's test field can show "´ waiting". Showing the pending
accent in every field is an input method's business, and later (*Not
here*).

A Compose key - a key that starts a sequence of two characters, `o` `c` for
© - is the same table read differently, and is decision 8.

### Latin American first, with US and Spanish beside it

Read from xkeyboard-config's `symbols/latam`, variant `basic` ("Modified
for a real Latin American keyboard by Fabian Mandelbaum", its first line), which
includes `latin(type4)` and `level3(ralt_switch)`, so Right Alt is AltGr.
The keys that differ from US, levels one to three:

| Key | Alone | Shift | AltGr |
|---|---|---|---|
| TLDE, left of 1 | \| | ° | ¬ |
| AE01 | 1 | ! | \| |
| AE02 | 2 | " | @ |
| AE03 | 3 | # | · |
| AE04 | 4 | $ | ~ |
| AE06 | 6 | & | ¬ |
| AE07 | 7 | / | { |
| AE08 | 8 | ( | [ |
| AE09 | 9 | ) | ] |
| AE10 | 0 | = | } |
| AE11 | ' | ? | \\ |
| AE12, left of Backspace | ¿ | ¡ | dead cedilla |
| AD01 | q | Q | @ |
| AD03 | e | E | € |
| AD11, right of P | dead acute ´ | dead diaeresis ¨ | dead diaeresis |
| AD12 | + | * | ~ |
| AC10 | ñ | Ñ | ~ |
| AC11 | { | [ | dead circumflex ^ |
| BKSL | } | ] | dead grave ` |
| LSGT, beside left Shift | < | > | \\ |
| AB08 | , | ; | • |
| AB09 | . | : | · |
| AB10 | - | _ | dead belowdot |

**Its dead keys**, then: acute and diaeresis on AD11 (the two Spanish
needs: á é í ó ú ý, ü), circumflex on AltGr AC11 and grave on AltGr BKSL
(for French and Portuguese words, and for a literal ^ and ` with Space),
cedilla on AltGr AE12; and at level four the ring, the ogonek, the macron,
the double acute and the dot above. The tilde is not dead in this variant:
~ is AltGr 4, AltGr +, or AltGr ñ. xkeyboard-config's `latam(deadtilde)`
makes AltGr + a dead tilde; decision 4.

Windows ships a Latin American layout of its own (`KBDLA`). This page
read xkeyboard-config's file and did not check Windows' key by key; K3 ends
with Diego typing a test line on his own keyboard, which is the check that
counts.

**Spanish (`es`)** beside it differs where Spain's keyboards differ: º ª \
left of 1, the grave and circumflex dead on the key right of P, the acute
and diaeresis dead on the key right of Ñ, ç on its own key, ' ? and ¡ ¿ on
the two keys left of Backspace. **US** is today's table, with AltGr doing
nothing. **US International** (`us(intl)`) is US with ' " ` ~ ^ dead, for
someone typing Spanish on a US keyboard.

### Super as the desktop's modifier

Every key the desktop keeps becomes a Super chord, except the keys a
keyboard prints for the machine (volume, brightness, Print Screen) and two
that every desktop shares and no application wants (Alt+Tab, Alt+Shift+Tab).
Control Alt 1, Diego's screenshot key of 22 September, stays beside
Super+Shift+3.

The prefix's five commands:

| Was | Becomes |
|---|---|
| Control-W Q, end the desktop | **Super+Control+Q** (decision 5) |
| Control-W and an arrow, move the window 16 points | **Super+Control+arrow**, beside Super+Control+Drag |
| Control-W Tab, the next window | gone: Alt+Tab does it |
| Control-W C, a literal Control-C | gone: Control-C reaches the window |
| Control-W Control-W, a literal Control-W | gone: Control-W reaches the window |

Super+L is kept free for the lock (`login.md`). A chord is matched on
`base` and `mods`, so Super+º becomes "Super and the key left of 1",
drawn with that key's cap in the chosen layout: Super+| on Latin American,
Super+º on Spanish.

### Control-W and the other keys given back

- **The prefix is deleted**: `KEY_PREFIX`, `prefixed`, `pending_escape`,
  and the five Shortcuts rows.
- **Text editing's keys move into the kit.** The window manager stops
  turning Control-A, C, X and V into intents. `ui.lua` does it: a Control-C
  that the focused widget answers with `edit` is a copy, and one nobody
  answers goes to the window's `on_key`. The Terminal then gets Control-C
  as a key and stops its program; its own copy goes on Control+Shift+C,
  with its other Control Shift keys. An application that is not on the
  kit gets the keys themselves, which is what a game and the Linux
  sandbox want (decision 6).
- **Control-W in the kit closes the window** when the application has no
  key of its own for it (decision 7). JetSki's Control-W closes the tab, the
  Terminal sends it to the program, and an editor holding several files
  may close one.
- `shortcuts.md`'s *What Control is not free for* loses its first item.

### Press and release, to every window that asks

A window says at creation that it wants keys as presses and releases
(`keys = "events"`, beside the window's other wishes in `wmproto.h`'s
create). It then gets `keydown` and `keyup` - the code, `base`, `text`,
`mods`, and whether it was a repeat - and still gets `key` for its text, so
a text field inside a game's window works. A window that does not ask gets
`key` alone, and `rawkey` stops being posted to windows that never read it.
A release still goes where its press went.

- **The kit**: a widget may have `keydown` and `keyup`; `on_keydown` and
  `on_keyup` on the window.
- **The Window Kit** (C): `KW_RAWKEY` gains `text`, `base` and `mods`, so
  Quake III's console types ñ from the same layout.
- **JetSki**: `webkit_key` takes the event, and WebKit is told `KeyDown`
  when the key goes down and `KeyUp` when it comes up, with `key` the text
  (or the key's name), `code` the DOM's name for the place (`KeyQ`,
  `Semicolon` for the ñ key, `IntlBackslash` for <), from one table by
  evdev number. `webkit.cpp`'s punctuation table and `shiftedDigits` go.
- **The games** read what they read today, with `mods` beside it.

### What is C and what is Lua

- **C**: the Keymap Kit (the parser, the state machine, the dead keys,
  repeat), the console server, the Window Kit's event, WebKit's events.
  The kit is pure and compiles on the Mac, held by `tools/test_keymap.c`.
- **Lua**: the window manager's routing and bindings, `keys.lua` (the
  number of a key, now any code point, and `keys.bytes`), the kit's
  dispatch, Preferences' page, Shortcuts' caps.
- **Python, at build time**: `tools/xkb2keys.py`.

### Who else uses the Keymap Kit

The question the premise asks (*Kits supply, apps orchestrate*):

- the **console server**, its first user;
- the **window manager**, to parse a layout file and to draw a key's caps
  for Shortcuts and Preferences (`use("/Kosmos/Kits/keymap")`);
- the **VNC server**, which is sent X keysyms by a client and must find
  the key that makes one in the chosen layout;
- **Remote Screen** (`screens.md`), which sends keysyms, and takes them
  from the event's text;
- the **Linux sandbox**, told the layout's xkb name so `cage` sets the same
  one (`XKB_DEFAULT_LAYOUT=latam`).

Nothing else in the tree turns a key into a character after this, and
nothing should.

### The busiest path

A key pressed in JetSki's address field. The kernel queues a transition and
wakes the console (unchanged). The console's pass: the kit looks up four
levels and maybe a dead table - a few hundred nanoseconds of C, no
allocation. The reply carries 16 bytes more a key than today. The window
manager matches `base` and `mods` against its bindings, a table lookup,
and posts the event - one fewer state machine than today. Where the time
goes is where it went before: the window's own drawing. Nothing on the path
waits on a call, and changing the layout is a message from the settings
watch, outside it.

## Steps

Each leaves a permanent test, and each suite names its subjects in
`tools/suite_subjects.py`.

- **K1 - The Keymap Kit, on the Mac. Built** (5 December 2026, `testing.md`
  18.1180): `test_keymap`, 3191 checks, in the `host` suite. What building
  it found: xkb's rules put `pc(pc105)` under every layout, and that is
  where Escape, Tab, Backspace, Return, Delete, Space and the Spanish
  keyboard's `<` key come from, so `symbols/pc` is vendored too and its
  character keys read; a key with one level types it with any modifier
  (xkb's ONE_LEVEL); two keysyms can be one character in Compose.pre
  (`plus` and `KP_Add`), and the first is kept. AddressSanitizer hangs on
  this Mac, so the fuzzed files end where an unmapped page begins.
  The step as agreed: `user/kits/keymap/`: the `.keys`
  parser, `struct keymap`, the state (Shift, Caps Lock, AltGr, Control,
  Alt, Super), the dead keys, repeat as a function of time handed in.
  `tools/xkb2keys.py` and `assets/xkb/` (xkeyboard-config's `symbols/latam`,
  `es`, `us`, `latin`, `level3`, `keycodes/evdev`, and libX11's
  `Compose.pre`, each with its licence in `LICENSE`). *Test*, `host`:
  `tools/test_keymap.c` types every key of the four layouts at four levels
  and holds each to a table `xkb2keys.py` did not make - Python reading the
  same xkb files on its own; every dead-key combination Latin American and
  Spanish make; the five dead-key rules above; and a fuzzed `.keys` file
  never makes the parser read past its input.
- **K2 - Out of Nebula.** The kernel's three drivers keep transitions only;
  `hal_getchar` is the serial line; `keymap_plain`, `keymap_shift`,
  `hal_key_char`, `hal_key_sequence`, `hal_key_super`, `hal_key_chord`,
  the keypad's characters, `pushed_chars` and the repeat go. The console
  server applies the kit with the US layout, makes repeat for every
  keyboard, and its line editor reads events. `struct con_key` becomes the
  16 bytes above; the window manager makes `key`'s bytes from it with
  `keys.bytes`, so every window sees what it saw before. Super tapped alone
  is the window manager's to see, from the events. *Test*, `x86-keys`, new:
  QEMU's `sendkey` on the PS/2 keyboard, on `virtio-keyboard` and on
  `usb-kbd`, at the machine's prompt and in a desktop text field, types
  the same line; a held key repeats at the set rate on all three; Super
  tapped opens the menu; `make size` shows the kernel smaller.

  **Built** (5 December 2026, 0.12.276, `testing.md` 18.1181). Nebula's
  keyboards report transitions and nothing else: `hal/keys.c` keeps the
  queue a process's keyboard pushes into, and the US tables, the
  modifiers, the repeat and every character function are gone from it, from
  the i8042 driver and from virtio-input - 1153 lines out of `hal/` and 101
  in. `make size` reads 14256 before and 14233 after, because it counts
  `hal/qemu-virt/` and not the PC's driver or the shared files, where most
  of it was. The console server runs the Keymap Kit with the US layout
  linked into it (`layout_us.c`, the `.keys` file by `.incbin`), makes
  repeat on the counter for every keyboard, and drops the keyboard's own
  repeat. `test_keymap` grew to 3257 checks.

  Where it departs from the step as written above:

  - **`keys[]`, the bytes, stays in the reply, and the console makes them.**
    The kit grew `keymap_bytes`, which turns an event into exactly the bytes
    the kernel used to make - xterm's sequences, Control-letter as the
    control character, `CSI u` for the chords that have no control
    character, `ESC[27;m;c~` for Super chords, `ESC[1;9~` for Super tapped
    alone - with every case the kernel had ported into `test_keymap`. One
    door, in C, made the window manager's `keys.bytes` in Lua a second copy
    of it, so the window manager is unchanged and `wm/keys.lua` keeps
    reading escape sequences until K5 gives it the events to read.
  - **So Control-I is still Tab in a window.** The event says Control and
    `i`; the bytes say Tab, and the window manager reads the bytes. It
    comes back with K5. *Mended in 0.12.429*: Control and `i` is sent as
    `ESC [ 105 ; 5 u`, as Control and Tab already was, and the Terminal and
    Remote Terminal hand it on as the Tab byte a terminal expects.
  - **Repeat reaches the window manager as a down event with `repeat` set**,
    and a Super chord or a Control-Alt chord makes no repeat bytes, as
    before.
  - **No `virtio-keyboard` test on x86-64**: the PC binds no virtio
    keyboard, so `x86-keys` types on PS/2 - a line with Shift, the `<` key,
    `~`, `|` and Control-C, and x held 1.2 s repeating - and USB is held by
    `x86-usb-2`'s `usb_keyboard`, which already typed and repeated through
    the new path. Super tapped opening the menu is not in it yet.
  - **Keys typed in the first second after the banner were lost** on the
    first run, "sa" of "say". Not understood; the test types after e1000's
    five-second report, which also keeps that line out of the echo.
- **K3 - Latin American, and every character.** `keys.lua`'s number takes
  any code point (`keys.parts` and `keys.with` widened; `test_keys.lua`);
  the kit's text field, text area and the IDE's editor insert UTF-8; the
  console's line editor steps a character at a time; the window manager
  reads `/Home/Preferences/keyboard`'s `layout`, hands it to the console
  with `CON_OP_LAYOUT`, and init does the same at boot. *Test*, `x86-keys`:
  on `latam`, the keys for "¿Qué año? ¡Pingüino! <a@b.com> {x}" typed by
  scancode give that text in Text Editor, the Terminal and at the prompt;
  ´ Space gives ´, ´ x gives ´x; the same keys on `us` give the US text. On
  the M700, Diego types the line on his keyboard and it matches.

  **Built** (5 December 2026, 0.12.277, `testing.md` 18.1182). The layouts
  are carried in the image as `/Kosmos/Keyboards/*.keys`. `keyboard.lua`
  is the one door: it reads the file, the console kit's `con.layout`
  parses it with the Keymap Kit in the caller's process into a region,
  and `CON_OP_LAYOUT` hands that to the console, which holds the region
  to its size, copies the struct out and checks it before it types with
  it. `keyboard latam` at the prompt chooses one and keeps it in
  `/Home/Preferences/keyboard`; init hands the console the kept one at
  boot. A character is its code point in `keys.lua` - modifiers step by
  2^21, past every code point - and each window's decoder gathers UTF-8
  into one; the kit's field and text area, Write, the find fields of
  JetSki and the PDF viewer, Flight's sheet and WebKit's door take any
  character; the Terminal sends UTF-8 to its program; the shell's line
  editor and the console's own step and erase a character at a time.

  What building it found: **the PS/2 driver had no entry for Right
  Alt** (`e0 38`), so AltGr was said once and dropped - on the T14's own
  keyboard too - and AltGr Q typed q. It is `KEY_RIGHTALT` now.

  Where it departs from the step: **the window manager does not read the
  layout yet**. Init hands it over at boot and `keyboard` at the prompt,
  and the console keeps it while a desktop comes and goes, so nothing in
  K3 needed it; Preferences' page (K4) is what will ask the window manager
  to change it. And the line was typed at the prompt only, not in Text
  Editor or the Terminal's window: the window manager forwards the bytes
  and the kit's decoder and fields are held by `test_keys.lua` and
  `test_shell.lua` on the Mac. Diego typing it on the M700 is still to do.
- **K4 - Preferences' Keyboard page.** The layout chosen, the keyboard
  drawn from the layout's file with the dead keys marked, a field to try
  it in with a dead key shown waiting, the dead keys' list, repeat's delay
  and rate, and Super alone as it is today (`settings.lua`'s rows).
  `keys.html` is the page. *Test*, `x86-mouse`, which drives the Mouse page, drives this one too:
  Spanish chosen on
  the page, `sendkey` of AC11 then `a` gives á in the test field, the file
  says `layout = "es"`.

  **Built** (14 December 2026, 0.12.380, `testing.md` 18.1279). The page
  has the layout as four segments, the keyboard drawn from the layout's
  file - what a key types alone at its foot, with Shift above it, AltGr at
  its right in the accent and a dead key in amber - a field to try it, the
  dead keys with what each makes, repeat's delay and rate, and the Super
  rows as they were. The Keymap Kit's `struct keymap` reaches Lua through
  `con.layout_keys`, read in Preferences' own process. A layout and a
  repeat are asked of the window manager (`{ type = "keyboard" }`), which
  hands them to the console as init does at boot; repeat is a request of
  its own, `CON_OP_REPEAT`, held to 150-2000 ms before the first and
  10-500 ms between, and kept in `/Home/Preferences/keyboard` as
  `repeat_delay_ms` and `repeat_interval_ms`. `x86-mouse` drives it: the
  rate's fast end gives 500 and 20 ms, Spanish chosen reaches the console,
  AC11 then `a` types á in the field, and the next boot finds both kept.

  Where it departs from the step: **the field does not show a dead key
  waiting.** A window is handed the bytes a key typed, and a dead key
  types none, so nothing tells the field one is waiting; that arrives with
  K6, when a window can ask for the events themselves.
- **K5 - Control-W given back, and the desktop on Super.** The prefix
  deleted; Super+Control+Q and Super+Control+arrows; text editing's keys
  in the kit; Control-W's default in the kit; JetSki's `close_key` on
  Control-W; Shortcuts' rows and caps from the layout; `shortcuts.md`,
  `ui.md` 16 and the Control-W lines in `wm.lua`, `log.lua`,
  `sandbox.lua` and `tracker.lua` corrected. *Test*, `x86-keys` and
  `x86-shortcuts`: Control-W in the Terminal deletes the word behind;
  Control-C there stops `sleep 30`; Control-W in JetSki closes a tab;
  Control-W in Text Editor closes its window; Super+Control+Right moves a
  window; Super+Control+Q ends the desktop; Shortcuts has no Ctrl+W row.
  (`sandbox.lua`'s console keeps Control-W D, which is a program at the
  prompt and has no window manager in front of it.)

  **Built** (14 December 2026, 0.12.382, `testing.md` 18.1280). The prefix
  is out of `wm/keys.lua`. The window manager hands Control-A, C, X and V
  on as keys and notes them for the clipboard's second; the kit's
  `window:key_in` offers each to the focused widget's `edit`, then the
  window's `on_edit`, then `on_key`, then shows the notice. A Control-W
  nothing takes closes the window through `try_close`, so a window with
  changes asks first. Super+Control+Q (17, the control character Q makes)
  and Super+Control and an arrow are bindings like the others, and
  Super with the key left of 1 is sent as the grave accent whatever the
  layout prints there, which Shortcuts draws with the layout's own cap.

  Where it departs from the step: **Shortcuts has a Ctrl+W row**, Close
  Window, among the windows' keys, since the key does that now; the rows
  that went are the prefix's five. **A window with its own loop on the
  kit** (`direct_event`) gets the four as edits, as it got the intents;
  Control-W is its application's to read. And the Linux and Windows
  screens and the Super Nintendo, whose keys are all their own, say
  `win.takes_keys`, which the kit could not tell from their headers.
- **K6 - Press and release to every window that asks.** `keys =
  "events"`; `keydown` and `keyup` in the kit; `KW_RAWKEY`'s new fields;
  WebKit's events as the key goes down and comes up. *Test*, `x86-jetski`:
  a page with `keydown` and `keyup` listeners logs `ñ` down, then up 300 ms
  later, with `code` `Semicolon`; `x86-quake3` and `x86-flight` pass
  unchanged. **Built 26 December** (0.12.449, `testing.md` 18.1349), tested
  by `x86-webkeys`. Where it departs from the step: `rawkey` carries the new
  fields and still goes to every window, so there is no `keys = "events"` to
  ask with; the kit turns it into `keydown` and `keyup`. `KW_RAWKEY` is
  unchanged, since nothing in C reads the new fields yet.
  The Keyboard page says "´ waiting: type a letter, or Space", shorter than
  the drawing's line to fit under its field.
- **K7 - The keys beyond the window.** The VNC server finds a keysym's key
  through the kit; Remote Screen sends keysyms from the event's text; the
  Linux sandbox is told the layout. *Test*: `x86-servers` types "ñandú" by
  keysym over VNC into a text field; `arm-sandbox-linuxwin` types it into
  `foot`. **Built 27 December** (0.12.488, `testing.md` 18.1389); Linux's half
  is in `arm-sandbox-linuxsetup`, which is the suite that runs `foot`.

`docs/state.md`, `docs/decisions.md`, `design.md`, `hal.md`,
`CLAUDE.md`'s HAL section and `hal/hal.h`'s comment on `hal_key_event` are
corrected in the step that makes each untrue: K2 changes *There is
deliberately no `hal_keyboard_getchar`*, since a keyboard stops being a
source of characters at all.

## Decided (30 November 2026)

Diego, 30 November 2026: "Go ahead with your recommendations". Every
question below was decided as recommended, but for the third, which is a
fact about his keyboard and is asked again.

1. **The layout is applied in the console server, with a C Keymap Kit.**
   It is the one reader of input, it serves the prompt without a desktop,
   and it is on the key path. In the window manager, in Lua, the prompt
   would have stayed in US and a collector would have sat on every key.
2. **Layouts are made from xkeyboard-config**: its `symbols/` files are
   vendored and `.keys` files made from them at build time, as fonts are
   made from BDF; a person's own layout in `/Home/Keyboards/` comes later.
   Writing each `.keys` file by hand is how a wrong key gets in unnoticed.
3. **Diego's keyboards. Open: asked again, which his key prints.** Which
   caps does the key left of 1 print, | ° ¬ (Latin American) or º ª \
   (Spanish)? "Latin" chose Latin American, and `Super+º` in the code was
   written from a Spanish keyboard. Both layouts are built either way; the
   answer decides the default on his machines and the cap Shortcuts draws.
4. **The Latin American variant is `latam` basic**: the acute and
   diaeresis dead and the tilde not, which is all Spanish needs.
   `latam(deadtilde)` stays available for AltGr + a dead tilde, for ã and
   õ.
5. **Ending the desktop is Super+Control+Q.** It is three keys on purpose,
   as the prefix's two presses were. Super+Shift+Q answers as Super+Q today
   (close the window), and a slipped Shift must not end the desktop.
6. **Text editing's keys move into the kit.** The window manager stops
   making `copy` from Control-C, and the Terminal, the Linux sandbox and
   every game get Control-C as a key. An application written without the
   kit loses copy and paste by Control until it reads the keys, and none
   does today.
7. **Control-W closes the window when the application has no use for
   it**, as Control-W closes a document on Windows and Linux and Command-W
   does on the Mac.
8. **A Compose key comes later.** Right Alt stays AltGr, which Latin
   American needs; a Compose key would take the Menu key, and the dead keys
   cover Spanish.
9. **One layout at a time in K, and switching later.** Super+Space, which
   Linux uses for it, is the launcher pad here.
10. **A new machine starts in US until a layout is chosen**, with the
    installer (`installer.md`) and the first boot asking. A USB keyboard's
    country code is almost always zero, so the hardware does not say.

## Not here

- **Input methods**: Chinese, Japanese and Korean, a candidate window, an
  accent shown while it waits in every field, and long-press for accents.
  The event's `CON_KEY_DEAD` is where one will start.
- **Accessibility**: sticky keys, slow and bounce keys, the keyboard as a
  pointer, a screen reader.
- **An on-screen keyboard**, and layouts per person (`multiuser.md`).
- **Caps Lock's light** on the keyboard, which needs the console to tell
  each driver.
- **Remapping a key** - Caps Lock as Control - which is one line in a
  `.keys` file of a person's own, after decision 2's later half.

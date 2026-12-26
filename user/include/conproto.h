/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_CONPROTO_H
#define KOSMOS_CONPROTO_H

#include <stdint.h>

/*
 * What you may ask the console, written down.
 *
 * The fifth protocol here to be a definition, and the first with an
 * operation that **does not answer when it is asked**. `read` waits for a
 * line, and a line takes as long as somebody takes to type it.
 *
 * The Lua console solved that by blocking inside the handler and pumping its
 * own mailbox from in there - serving other callers while one waited - which
 * works and costs a re-entrant server and a yield-spin, because there is no
 * UART interrupt to park on. The C one holds the sender instead and replies
 * when the line is finished. Nothing re-enters, nothing spins, and the loop
 * that polls the keyboard is the same loop that answers messages.
 *
 * **One reader at a time**, and that is a rule rather than a limitation:
 * there is one keyboard, two readers would split a line between them, and a
 * second client asking for one is a bug in that client.
 */

#define CON_OP_WRITE    1u
#define CON_OP_READ     2u
#define CON_OP_KEYS     3u
#define CON_OP_WAIT     4u
#define CON_OP_POINTER  5u
#define CON_OP_POLL     6u

/*
 * **Watch the endpoint sent with this request while `CON_OP_WAIT` sleeps.**
 *
 * The capability travels with the message, out of band, and the console
 * keeps its own copy of it. From then on a caller arriving on that endpoint
 * ends a `CON_OP_WAIT` sleep as a key would, so the process that sleeps here
 * and serves requests afterwards - the window manager - answers them when
 * they arrive rather than when the sleep runs out. One endpoint at a time: a
 * second `WATCH` replaces the first.
 */
#define CON_OP_WATCH    8u

/*
 * **The keys as typed, for a line editor of the caller's own**
 * (`docs/shell.md`, S4). Held like `CON_OP_READ` until at least one byte is
 * waiting, then answered with every byte there is in `keys`/`nkeys` -
 * unechoed, unedited, Tab, Control and escape sequences included. The
 * caller draws the line itself, with `\b` for a cursor moved left, which
 * both of the console's sinks already understand.
 *
 * A second way to read rather than a mode of the first, so a program that
 * reads a line in the middle of it - `read` in a shell script - still gets
 * the console's own editing, and nothing has to be switched back. It shares
 * READ's rule: one reader at a time, whichever of the two it is.
 */
#define CON_OP_RAW      9u

/*
 * **A terminal's size, and a grid** (`docs/ssh.md` S7). SIZE answers how
 * many rows and columns the console shows, in the reply's `rows` and
 * `cols`. GRID with `ticks` 1 asks for xterm's escape sequences to be
 * drawn as a terminal draws them - a grid of cells, a cursor that moves,
 * the alternate screen - until GRID with 0, or until the program ends; it
 * answers the size as SIZE does. A Terminal window answers both. The
 * machine's own console is lines and answers `CON_ERR_BAD_OP`, which a
 * program takes as "lines, here".
 *
 * **And RAW waits as long as `ticks` says**, when it is not 0: answered
 * then with no keys if nobody typed, so a program that also waits on
 * something else - `ssh`, on the network - comes back to it. A RAW is
 * also answered at once, with no keys and `resized` set, when a grid's
 * window changes size; the reply's `rows` and `cols` are the new size.
 * That is the pulse the design named: a program on a console waits in
 * RAW, so RAW coming back is how it hears, and it needs no second
 * endpoint to wait on.
 */
#define CON_OP_SIZE     10u
#define CON_OP_GRID     11u

/*
 * **The keyboard's layout** (`docs/keys.md` K3). A region travels with the
 * message, and `length` says how many of its bytes are a `struct keymap` -
 * which the caller made with the Keymap Kit from a `.keys` file, so the
 * parser runs where a fault is the caller's. The console copies the struct
 * out before it looks at it, holds the copy to its bounds (`keymap_check`),
 * and types with it from the next key; one that fails is refused with
 * `CON_ERR_LAYOUT` and the layout before it stays. The caller keeps its
 * region and the console drops its own name for it.
 */
#define CON_OP_LAYOUT   12u

/* **How a held key repeats** (`docs/keys.md` K4): after `delay_ms`, then
 * every `interval_ms`, for every keyboard. Out of range is
 * `CON_ERR_BAD_OP`, and the repeat before it stays. */
#define CON_OP_REPEAT   13u

#define CON_REPEAT_DELAY_MIN      150u
#define CON_REPEAT_DELAY_MAX     2000u
#define CON_REPEAT_INTERVAL_MIN    10u
#define CON_REPEAT_INTERVAL_MAX   500u

#define CON_OK              0u
#define CON_ERR_BUSY        1u   /* the console already has a reader */
#define CON_ERR_NO_POINTER  2u
#define CON_ERR_BAD_OP      3u
/*
 * Nothing here reads a line.
 *
 * A terminal's answer, and the reason this protocol has an error for it at
 * all: a terminal window mounts itself as its child's `/Devices/console`, so it
 * must answer every operation the real console answers - including the one
 * it cannot do. It used to reply with the sentence "this terminal cannot be
 * read from yet", which was a string invented by one of the two things that
 * implement this protocol. A number, and whoever shows it to a person picks
 * the words.
 */
#define CON_ERR_NO_READER   4u

/*
 * **There was input, and it has all been read** (`docs/shell.md`, decided
 * 3): the shell feeding a program what a pipe or a `<` gave it answers a
 * READ past the last line with this. Not `CON_ERR_NO_READER`, which says
 * nobody will ever type here: a program may want to tell "nothing to read"
 * from "read all of it".
 */
#define CON_ERR_END         5u

/* `CON_OP_LAYOUT` came with no region, a short one, or a struct that is not
 * a layout. */
#define CON_ERR_LAYOUT      6u

/*
 * A write is capped rather than chunked here.
 *
 * The whole of a message is 2048 bytes and a reply has to fit beside the
 * request's shape, so 1024 is what is left with room to spare. The caller
 * splits anything longer - `ns.write` does, and it already had to: the Lua
 * console took its text as a serialised string and a four-kilobyte listing
 * did not fit in a message either. What changes is that the limit is now
 * written down instead of being discovered.
 */
#define CON_TEXT_MAX    1024u
#define CON_KEYS_MAX      64u   /* bytes typed since anyone last asked */
#define CON_EVENTS_MAX    32u   /* key events, for the window manager */
#define CON_CLICKS_MAX    16u   /* button transitions, for the same reason */

/*
 * **One key going down, up or repeating, and what it typed** (`docs/keys.md`,
 * K2): the Keymap Kit's event as the console made it, the same 16 bytes as
 * `struct keymap_event`. `code` is evdev's number - the key's place, not its
 * letter; `base` what the key types alone, which a chord is matched on, or
 * the accent itself for a dead key waiting; and `text` what it typed, UTF-8 and NUL-padded, empty for a modifier, a
 * release, a dead key waiting and a key held with Control, Alt or Super.
 * It was a code and a boolean while Nebula made the characters.
 */
#define CON_KEY_DOWN      0x01u   /* pressed; absent, released            */
#define CON_KEY_REPEAT    0x02u   /* made by repeat, not by the keyboard  */
#define CON_KEY_DEAD      0x04u   /* a dead key is waiting for the next   */

#define CON_MOD_SHIFT     0x01u
#define CON_MOD_CONTROL   0x02u
#define CON_MOD_ALT       0x04u
#define CON_MOD_SUPER     0x08u
#define CON_MOD_ALTGR     0x10u
#define CON_MOD_CAPS      0x20u

struct con_key {
    uint16_t code;
    uint8_t  flags;             /* CON_KEY_DOWN, _REPEAT, _DEAD          */
    uint8_t  mods;              /* CON_MOD_SHIFT ... CON_MOD_CAPS        */
    uint32_t base;              /* what the key types alone, a code point */
    char     text[8];           /* what it typed, UTF-8, NUL-padded       */
};

_Static_assert(sizeof(struct con_key) == 16, "a key event is 16 bytes");

/*
 * One button transition, and where the pointer was when it happened.
 *
 * **The pointer's position is a state and its buttons are events**, and
 * the fields below carry the state. They cannot carry a click that began
 * and ended between two `wait`s: `buttons` reads the same at both ends and
 * the click never existed. The comment above `fill_pointer` in
 * `console.c` has worked that out since the first time a button stopped
 * responding; `hal/pointer_edges.c` is where it was finally fixed, and
 * this is how the answer reaches the window manager.
 *
 * Sixteen for the same reason `CON_EVENTS_MAX` is thirty-two: more than
 * anybody can produce between two passes, small enough that the reply
 * still fits in one message.
 */
struct con_click {
    uint32_t x, y;
    uint32_t buttons;           /* the merged state *after* this transition */
};

struct con_request {
    uint32_t op;
    uint32_t ticks;             /* how long `wait` may sleep */
    uint32_t length;            /* bytes of `text`, for write */

    /*
     * What colour to write it in, as 0xAARRGGBB. Zero means the console's
     * own, which is what every caller that has no opinion sends without
     * having to know this field is here.
     *
     * **A field rather than an escape code in the text, and that decision
     * was already taken once.** `kernel/console.c` keeps the boot log's
     * colours as a run list beside the bytes, and says why: the alternative
     * was "an escape language inside a boot log", and it was right to refuse
     * it. A server should not have to parse its payload to find out what the
     * payload means, which is the same argument as every other declared
     * shape here.
     *
     * **And a field rather than a mode**, because the console has more than
     * one writer. Set-colour-then-write is two operations that another
     * process can get between, so one program's colour ends up on another's
     * line. Attached to the bytes it applies to, that cannot happen.
     *
     * A line in several colours is therefore several writes, not a run list
     * in this struct. `emit` on the far side appends until a newline
     * arrives, so the pieces join up on their own - and a run list here
     * would be a second way to say something the protocol can already say.
     */
    uint32_t colour;

    uint32_t delay_ms;          /* repeat: before the first      */
    uint32_t interval_ms;       /* repeat: between the rest      */

    char     text[CON_TEXT_MAX];
};

struct con_reply {
    uint32_t error;

    uint32_t seen;              /* poll: a Control-C went past */
    uint32_t length;            /* read: bytes of `line` */
    uint32_t nkeys;
    uint32_t nevents;

    /*
     * Where the pointer is, in its own units, **and the range those units
     * run over**.
     *
     * The range is not optional and leaving it out is how this protocol was
     * wrong on its first run: `CLAUDE.md` is explicit that the HAL reports
     * in the device's own units with the range beside them and does not
     * scale, because only the window manager knows how big the screen is.
     * QEMU's absolute pointer reports 0..32767; a reply carrying just `x`
     * and `y` says a number with no unit attached to it.
     */
    uint32_t x, y;
    uint32_t min_x, max_x;
    uint32_t min_y, max_y;
    uint32_t buttons, moved;

    /*
     * The wheel's notches since the last `wait`, positive away from you.
     * An event rather than a state, like the clicks below it: the kernel
     * hands each notch out once, so a reply that left this out lost them -
     * which is how the wheel reached the kernel and never a window.
     */
    int32_t  wheel;

    /* How far a relative device moved since the last `wait`, in the
     * pointer's units and unclamped at the screen's edges: what a window
     * that holds the pointer looks about with (`docs/quake3e.md`, Q1). */
    int32_t  dx, dy;

    /* What the buttons did since the last `wait`, in order, and how many
     * did not fit anywhere along the way. */
    uint32_t nclicks, clicks_lost;

    /* SIZE, GRID and RAW: the console's rows and columns, and whether a
     * RAW came back because they changed (`CON_OP_SIZE`, above). */
    uint32_t rows, cols, resized;

    uint8_t          keys[CON_KEYS_MAX];
    struct con_key   events[CON_EVENTS_MAX];
    struct con_click clicks[CON_CLICKS_MAX];
    char             line[CON_TEXT_MAX];
};

_Static_assert(sizeof(struct con_request) <= 2048,
               "a console request must fit in one message");
_Static_assert(sizeof(struct con_reply) <= 2048,
               "a console reply must fit in one message - lower CON_TEXT_MAX");

#endif /* KOSMOS_CONPROTO_H */

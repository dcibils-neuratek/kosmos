/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The console: the one process that may touch the keyboard and the wire.
 *
 * `kosmos_write`, `kosmos_getchar`, `kosmos_key_event`, `kosmos_pointer`
 * and `kosmos_wait_input` are refused to every other process, and that is what
 * makes this a server rather than a convention - a client cannot decide to
 * print directly, because the machine will not let it. Everything the system
 * says and everything a person types crosses this loop.
 *
 * **`read` does not answer when it is asked**, and that is the one real
 * difference between this and the four servers converted before it. A line
 * takes as long as somebody takes to type it.
 *
 * The Lua console blocked inside the handler and pumped its own mailbox from
 * in there - serving other callers while one waited. It worked, and it cost
 * a re-entrant server and a `sys.yield` spin, because there is no UART
 * interrupt to park on: a process waiting for a line was a runnable thread
 * going round a loop.
 *
 * This one holds the sender instead. `read` records who asked and returns to
 * the loop; the loop polls the keyboard and answers messages in the same
 * pass, and when the line is finished it replies to whoever has been
 * waiting. Nothing re-enters, and the wait costs a receive with a deadline
 * rather than a spin.
 *
 * **One reader at a time**, which is a rule and not a limitation: there is
 * one keyboard, two readers would split a line between them, and a second
 * client asking for one is a bug in that client rather than a queue to
 * manage.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "conproto.h"
#include "keymap.h"

/*
 * How long the loop may sleep in `receive` while a line is half-typed.
 *
 * One tick, which at 250 Hz is 4 ms. It is a poll rather than a wait because
 * there is no interrupt for the serial line - `hal_getchar` asks the device
 * - so somebody has to look. A tick is far below the interval at which a
 * person produces characters and far above the cost of looking.
 *
 * It applies only while a `read` is outstanding. With nobody waiting for a
 * line the loop blocks with no deadline at all, so an idle machine is idle.
 */
#define READ_POLL_TICKS   1UL

/*
 * What has been typed but not yet asked for.
 *
 * `poll` is the reason it exists. A program that runs for a while asks
 * whether Control-C was pressed, which means reading the keyboard, which
 * means everything else typed in the same breath would be thrown away if it
 * were not kept. The shell's next `read` starts with these.
 */
static uint8_t typed[CON_KEYS_MAX];
static unsigned n_typed;

/*
 * How many more loops to assume somebody still wants key events.
 *
 * Set whenever a client asks for them and counted down otherwise, so
 * "nobody is collecting these" is a question about the recent past rather
 * than about this instant - the window manager asks every pass, and a gap
 * of one pass is not it going away.
 */
static unsigned events_wanted;

/* Whether a window manager has ever asked, and what was dropped since. */
static bool desktop_waited;
static unsigned long dropped_events, dropped_times;

/*
 * **What a key types is decided here** (`docs/keys.md`, K2). Nebula hands
 * this process which key went down or up, in evdev's numbering, and
 * nothing else: the layout, Shift and AltGr and Caps Lock, dead keys and
 * repeat are the Keymap Kit's, run in this loop. Until 0.12.276 the three
 * keyboard drivers each did that inside the kernel, through one US table.
 *
 * The layout is US, carried in the image as the `.keys` file
 * `tools/xkb2keys.py` made, and parsed once at start. A layout that will
 * not parse is said, and leaves only the keypad typing - a fault in the
 * build, never a reason for the console not to serve.
 */
extern const char keymap_builtin_us[], keymap_builtin_us_end[];

static struct keymap layout;
static struct keymap_state keys;
static struct keymap_bytes_state key_bytes;

/*
 * Which keys are down, so a keyboard's own repeat - a PS/2 keyboard and
 * QEMU's send the press again while a key is held - is not taken for a
 * second press. Repeat is this loop's, the same for every keyboard, made
 * by `keymap_repeat` on the clock.
 */
static uint8_t key_down[KEYMAP_KEYS / 8];

/* Counter ticks a millisecond, from `sysinfo`, for the kit's clock. */
static unsigned long counter_per_ms;

/*
 * The bytes the keys typed, waiting for a reader (`keymap_bytes`): the
 * text, and xterm's sequences for the rest, as Nebula made them before.
 * Typed ahead while nobody reads, as the kernel's ring held them before;
 * full, the newest is refused, as `typed` refuses.
 */
#define KEY_BYTES 512u

static uint8_t kb[KEY_BYTES];
static unsigned kb_head, kb_tail;

/*
 * And the events, for the window manager's `wait` - kept only while it is
 * asking (`events_wanted`). Full, the oldest goes: a lost release is a key
 * held for ever.
 */
#define KEY_EVENTS 128u

static struct con_key evq[KEY_EVENTS];
static unsigned evq_head, evq_tail;

/* Scheduler ticks a second, which every timeout here is counted in. */
#define CON_TICK_HZ 250u

static uint64_t now_ms(void)
{
    return kosmos_ticks() / counter_per_ms;
}

static void keyboard_start(void)
{
    struct sysinfo info;
    struct keymap_error err;

    memset(&info, 0, sizeof(info));
    (void)kosmos_sysinfo(&info);
    counter_per_ms = info.counter_hz / 1000u;

    if (counter_per_ms == 0) {
        counter_per_ms = 62500u;            /* 62.5 MHz, QEMU's virt */
    }

    keymap_reset(&keys);

    if (keymap_parse(keymap_builtin_us,
                     (size_t)(keymap_builtin_us_end - keymap_builtin_us),
                     &layout, &err) != 0) {
        static const char said[] = "console: the US layout did not parse; "
                                   "only the keypad types\n";

        memset(&layout, 0, sizeof(layout));
        kosmos_write(said, sizeof(said) - 1);
    }
}

static void queue_event(const struct con_key *k)
{
    unsigned next = (evq_head + 1u) % KEY_EVENTS;

    if (next == evq_tail) {
        evq_tail = (evq_tail + 1u) % KEY_EVENTS;
    }

    evq[evq_head] = *k;
    evq_head = next;
}

/* One event of the kit's: its bytes for the readers, itself for the
 * window manager. */
static void emit(const struct keymap_event *ev)
{
    char out[KEYMAP_BYTES_MAX];
    size_t n = keymap_bytes(&key_bytes, &layout, ev, out);
    struct con_key k;
    size_t i;

    for (i = 0; i < n; i++) {
        unsigned next = (kb_head + 1u) % KEY_BYTES;

        if (next == kb_tail) {
            break;
        }

        kb[kb_head] = (uint8_t)out[i];
        kb_head = next;
    }

    _Static_assert(sizeof(k) == sizeof(*ev), "con_key is the kit's event");
    memcpy(&k, ev, sizeof(k));
    queue_event(&k);
}

/*
 * Everything Nebula has, through the kit, and a held key's repeat when it
 * is due. Called before anything here looks at what was typed.
 */
static void pump_keys(void)
{
    struct keymap_event ev;
    unsigned code, down;

    while (kosmos_key_event(&code, &down) == 0) {
        if (code >= KEYMAP_KEYS) {
            /* A game pad's button: an event, never a character. */
            struct con_key k;

            memset(&k, 0, sizeof(k));
            k.code = (uint16_t)code;
            k.flags = down ? CON_KEY_DOWN : 0u;
            queue_event(&k);
            continue;
        }

        if (down && (key_down[code / 8u] & (1u << (code % 8u))) != 0) {
            continue;                       /* the keyboard's own repeat */
        }

        if (down) {
            key_down[code / 8u] |= (uint8_t)(1u << (code % 8u));
        } else {
            key_down[code / 8u] &= (uint8_t)~(1u << (code % 8u));
        }

        keymap_key(&keys, &layout, code, down != 0, now_ms(), &ev);
        emit(&ev);
    }

    if (keymap_repeat(&keys, &layout, now_ms(), &ev)) {
        emit(&ev);
    }
}

/*
 * How long a wait may sleep with a key held: until its next repeat is due,
 * in scheduler ticks and at least one, or `ticks` if that is sooner.
 */
static unsigned long until_repeat(unsigned long ticks)
{
    uint64_t now, wait_ms;
    unsigned long t;

    if (keys.repeat_code == 0 || ticks == 0) {
        return ticks;
    }

    now = now_ms();
    wait_ms = (keys.repeat_at > now) ? keys.repeat_at - now : 0;
    t = (unsigned long)(wait_ms * CON_TICK_HZ / 1000u) + 1u;

    return (t < ticks) ? t : ticks;
}

/* A byte the keyboard typed, or from the serial line, or -1. */
static int device_byte(void)
{
    long c;

    if (kb_head == kb_tail) {
        pump_keys();
    }

    if (kb_head != kb_tail) {
        int out = kb[kb_tail];

        kb_tail = (kb_tail + 1u) % KEY_BYTES;
        return out;
    }

    c = kosmos_getchar();
    return (c < 0) ? -1 : (int)(c & 0xff);
}

/* The line being edited, and who is waiting for it. */
static char     line[CON_TEXT_MAX];
static unsigned line_len;
static bool     reading;
static uint64_t reader;

/*
 * Who is waiting for raw keys (`CON_OP_RAW`), held as `reader` is: a caller
 * with a line editor of its own, answered as soon as one byte is waiting.
 * `reading` and this are never both true - one keyboard, one reader.
 */
static bool     reading_raw;
static uint64_t raw_reader;

/*
 * **A RAW's time limit** (`CON_OP_SIZE` in `conproto.h`, `docs/ssh.md`
 * S7): scheduler ticks left before it is answered with no keys, or 0 for
 * none. Counted down by the receives that time out while it waits - each
 * is `READ_POLL_TICKS` - so a message arriving meanwhile lengthens it a
 * little, and it is never shorter than asked.
 */
static unsigned long raw_left;


/*
 * `colour` is 0xAARRGGBB and zero is the console's own, which is what every
 * write that has no opinion sends. Handed straight to the kernel rather than
 * interpreted here: this server owns the console, it does not own a palette,
 * and deciding what "red" is belongs to whoever is showing it to a person.
 */
static void put(const char *s, size_t n, unsigned long colour)
{
    (void)kosmos_write_colour(s, n, colour);
}

/*------------------------------------------------------------------------
 * What was typed before.
 *
 * A prompt without this is one you can demonstrate and not one you can work
 * at: every other verb on the machine saves you a workaround once, and this
 * saves you retyping everything you have already run.
 *
 * **A ring of whole lines, and no file.** Thirty-two of them at
 * `CON_TEXT_MAX` is 32 KB in a server that already refuses to allocate, and
 * it goes when the machine does - which is the right lifetime for it, since
 * a history that outlived the boot would be state this server has nowhere
 * to keep and no business owning.
 *
 * `recall` is where the up-arrow has walked to: 0 is the line being typed,
 * 1 is the most recent, and it is reset by anything that ends a line. That
 * is what makes up-up-down land where a person expects rather than where a
 * cursor happens to be.
 *
 * Both sources already speak the same language, which is why this is one
 * implementation rather than two: a serial terminal sends ESC [ A, and
 * `hal/virtio/input.c` maps the keyboard's own up-arrow to the same three
 * bytes on the way in.
 *----------------------------------------------------------------------*/

#define HISTORY  32u

static char     past[HISTORY][CON_TEXT_MAX];
static unsigned past_len[HISTORY];
static unsigned past_n;            /* how many are kept, up to HISTORY */
static unsigned past_next;         /* where the next one goes */
static unsigned recall;            /* 0 is the line being typed */

/*
 * The `k`th line back, newest first. NULL past the end.
 */
static const char *nth_past(unsigned k, unsigned *len)
{
    unsigned at;

    if (k == 0 || k > past_n) {
        return NULL;
    }

    at = (past_next + HISTORY - k) % HISTORY;
    *len = past_len[at];

    return past[at];
}

/*
 * Keep a line, unless it is empty or the one before it.
 *
 * Consecutive duplicates are dropped because the up-arrow is for finding
 * something, and a history of `ls` eleven times is a history you have to
 * walk past rather than one that helps.
 */
static void remember(const char *text, unsigned len)
{
    unsigned last_len = 0;
    const char *last;

    if (len == 0) {
        return;
    }

    last = nth_past(1, &last_len);

    if (last != NULL && last_len == len && memcmp(last, text, len) == 0) {
        return;
    }

    memcpy(past[past_next], text, len);
    past_len[past_next] = len;

    past_next = (past_next + 1) % HISTORY;

    if (past_n < HISTORY) {
        past_n++;
    }
}

/*
 * Put a remembered line on the screen in place of whatever is there.
 *
 * Erasing is `\b \b` per character, the same three bytes backspace already
 * uses, because that is the only way to unprint on a terminal that has no
 * idea it is one - and it is what makes this work identically on the serial
 * line and on a framebuffer that has never heard of a cursor address.
 */
/*
 * Characters in `len` bytes of UTF-8: a continuation byte is not one
 * (`docs/keys.md` K3). The cells a line takes, so erasing it is a `\b \b`
 * a character, not a byte - ñ is two bytes and one cell.
 */
static unsigned cells_in(const char *text, unsigned len)
{
    unsigned i, n = 0;

    for (i = 0; i < len; i++) {
        if (((uint8_t)text[i] & 0xc0u) != 0x80u) {
            n++;
        }
    }

    return n;
}

static void recall_to(unsigned k)
{
    const char *text;
    unsigned len = 0, i;

    if (k > past_n) {
        return;                    /* already at the oldest; stay there */
    }

    text = nth_past(k, &len);

    for (i = cells_in(line, line_len); i > 0; i--) {
        put("\b \b", 3, 0);
    }

    line_len = 0;
    recall = k;

    if (text == NULL) {
        return;                    /* k is 0: back to an empty line */
    }

    memcpy(line, text, len);
    line_len = len;
    put(line, len, 0);
}

static void stash(uint8_t c)
{
    if (n_typed < CON_KEYS_MAX) {
        typed[n_typed++] = c;
    }
}

/*
 * The next byte from anywhere, or -1.
 *
 * The stash first, in the order it was typed, and only then the device.
 * The other way round would deliver what somebody typed during a benchmark
 * *after* what they typed at the prompt afterwards.
 */
static int next_byte(void)
{
    if (n_typed > 0) {
        int out = typed[0];

        memmove(typed, typed + 1, n_typed - 1);
        n_typed--;
        return out;
    }

    return device_byte();
}

/* Puts back the byte `next_byte` just gave, to be the next again. */
static void unread_byte(uint8_t c)
{
    memmove(typed + 1, typed, n_typed);
    typed[0] = c;
    n_typed++;
}

static void reply_with(uint64_t to, const struct con_reply *rep)
{
    struct message out;

    memset(&out, 0, sizeof(out));
    out.length = sizeof(*rep);
    memcpy(out.data, rep, sizeof(*rep));

    (void)kosmos_reply(to, &out);
}

static void fail(uint64_t to, uint32_t code)
{
    struct con_reply rep;

    memset(&rep, 0, sizeof(rep));
    rep.error = code;
    reply_with(to, &rep);
}

/*
 * Finish the line and hand it to whoever asked.
 */
static void deliver(void)
{
    struct con_reply rep;

    memset(&rep, 0, sizeof(rep));
    rep.length = line_len;
    memcpy(rep.line, line, line_len);

    remember(line, line_len);

    reading  = false;
    line_len = 0;
    recall   = 0;

    reply_with(reader, &rep);
}

/*
 * One pass of the line editor, run from the loop rather than from a handler.
 *
 * Returns having consumed everything waiting: a paste arrives as a burst,
 * and taking one byte per tick would draw it at 250 characters a second.
 */
static void edit(void)
{
    /*
     * Where an escape sequence has got to. Its bytes arrive one at a time
     * through `next_byte`, so the sequence is a state rather than a peek:
     * ESC, then `[` or `O` - terminals disagree about which - then, after
     * `[`, any number of parameter bytes, and one final byte that ends it.
     *
     * **Read whole, however long.** This took a sequence to be three bytes,
     * so Page Up's `ESC [ 5 ~` lost its `5` and put its `~` in the line, and
     * Shift+Up's `ESC [ 1 ; 2 A` put `;2A` there (`roadmap.md` 6n, step 0).
     * Only an unmodified Up or Down means anything here; every other
     * sequence is taken and dropped. Anything that is not part of one
     * abandons it, which is what makes a lone ESC harmless instead of
     * swallowing the character after it.
     */
    enum { PLAIN, ESCAPED, CSI, SS3 };
    static unsigned esc = PLAIN;
    static unsigned params;
    /* Its first parameter, as a number, and whether a `;` has ended it:
     * `ESC [ 13 ; 2 u` is Shift-Return (`hal/keys.c`), and Control-Return
     * `ESC [ 13 ; 5 u`, each of which ends the line as Return does. */
    static unsigned first;
    static bool first_done;

    for (;;) {
        int c = next_byte();

        if (c < 0) {
            return;
        }

        if (esc == ESCAPED) {
            esc = (c == '[') ? CSI : (c == 'O') ? SS3 : PLAIN;
            params = 0;
            first = 0;
            first_done = false;
            continue;
        }

        if (esc == CSI && c >= 0x20 && c <= 0x3f) {
            params++;                   /* a parameter or intermediate byte */
            if (c >= '0' && c <= '9' && !first_done && first < 100000u) {
                first = first * 10u + (unsigned)(c - '0');
            } else {
                first_done = true;
            }
            continue;
        }

        if (esc == CSI || esc == SS3) {
            bool plain = (params == 0);

            esc = PLAIN;

            if (c < 0x40 || c > 0x7e) {
                /* Cut short by a byte that ends no sequence: that byte is
                 * a key of its own, handled below. */
            } else {
                if (c == 'u' && first == 13) {
                    /* Return with Shift or Control: the line, as Return. */
                    put("\n", 1, 0);
                    deliver();
                    return;
                }

                if (plain && c == 'A') {
                    recall_to(recall + 1);
                } else if (plain && c == 'B') {
                    recall_to(recall > 0 ? recall - 1 : 0);
                }

                /* Left and right arrive here too and are ignored: this
                 * editor has no cursor to move, and a line that jumped
                 * when you pressed one would be worse than one that did
                 * nothing. */
                continue;
            }
        }

        if (c == 27) {
            esc = ESCAPED;
            continue;
        }

        if (c == '\n' || c == '\r') {
            put("\n", 1, 0);
            deliver();
            return;
        }

        if (c == 3) {
            /* Control-C ends the line as an empty one. The caller sees a
             * blank line rather than an error, which is what a shell wants:
             * print a fresh prompt and carry on. */
            put("^C\n", 3, 0);
            line_len = 0;
            recall = 0;
            deliver();
            return;
        }

        if (c == 8 || c == 127) {
            if (line_len > 0) {
                /* A character, whatever it is in bytes: its continuation
                 * bytes, then the one it starts with (`docs/keys.md` K3). */
                while (line_len > 1
                       && ((uint8_t)line[line_len - 1] & 0xc0u) == 0x80u) {
                    line_len--;
                }

                line_len--;
                /* Back over it, paint a space, back again: the only way to
                 * unprint a character on a terminal that has no idea it is
                 * one. */
                put("\b \b", 3, 0);
            }

            continue;
        }

        /* Printable only, and a character past ASCII as its UTF-8 bytes,
         * which both sinks draw as one (`kernel/console.c` decodes it). A
         * stray control byte used to be echoed and put in the line, where it
         * was invisible in the picture and present in the string. */
        if (((c >= 32 && c < 127) || (c >= 0x80 && c <= 0xf4))
            && line_len < CON_TEXT_MAX) {
            char ch = (char)c;

            line[line_len++] = ch;
            put(&ch, 1, 0);
        }
    }
}

/*
 * Everything typed since anyone last asked, as bytes.
 *
 * The stash goes with them: a character typed just before the window manager
 * started would otherwise be delivered to the shell afterwards.
 *
 * A key of several bytes is never split between two replies: with less room
 * left than the longest takes, one is kept for the next.
 */
static void drain_keys(struct con_reply *rep)
{
    for (;;) {
        int c;

        if (rep->nkeys >= CON_KEYS_MAX) {
            return;
        }

        c = next_byte();

        if (c < 0) {
            return;
        }

        if ((c == 0x1b || c >= 0xc0)
            && rep->nkeys > CON_KEYS_MAX - KEYMAP_BYTES_MAX) {
            unread_byte((uint8_t)c);
            return;
        }

        rep->keys[rep->nkeys++] = (uint8_t)c;
    }
}

/*
 * Answer a raw reader, if anything is waiting for it.
 *
 * Nothing echoed and nothing edited: the bytes go as they came, and the
 * caller's editor decides what each one means and what to draw. Nothing
 * waiting means the reader stays held, and the loop looks again next pass.
 */
static void give_raw(void)
{
    struct con_reply rep;

    memset(&rep, 0, sizeof(rep));
    drain_keys(&rep);

    if (rep.nkeys == 0) {
        return;
    }

    reading_raw = false;
    reply_with(raw_reader, &rep);
}

/*
 * Whatever key transitions the device has, up to what the reply holds.
 *
 * Its own function because `wait` calls it twice - once before deciding
 * whether to sleep, and once after being woken. It follows `drain_keys`, which
 * has read the device: reading it again here would send a key before the
 * character it typed.
 */
static void drain_key_events(struct con_reply *rep)
{
    while (rep->nevents < CON_EVENTS_MAX && evq_tail != evq_head) {
        rep->events[rep->nevents++] = evq[evq_tail];
        evq_tail = (evq_tail + 1u) % KEY_EVENTS;
    }
}

/*
 * The button transitions, kept here until whoever asked for them reads them.
 *
 * **A stash rather than a straight copy, because reading takes them.**
 * `SYS_POINTER` drains the board's ring, and this server calls it from two
 * places: the `wait` a window manager sits in, and the plain `pointer`
 * question any program may ask. Without somewhere to put them, a program
 * asking where the pointer is would take the transitions and throw them
 * away, and the manager's clicks would go missing *because something else
 * looked* - which is a far nastier version of the bug this whole path
 * exists to fix.
 *
 * So every call keeps what it drained, and only a reply that carries
 * clicks empties it. Twice what one reply holds, because two syscalls can
 * land between two `wait`s and neither should lose anything.
 */
#define CLICK_STASH (CON_CLICKS_MAX * 2u)

static struct con_click clicks[CLICK_STASH];
static unsigned stashed;
static unsigned stash_lost;

/* The wheel's notches, kept for the same reason and by the same rule: a
 * notch is handed out once, and only the `wait` that reports it spends it. */
static int32_t stash_wheel;

/* And the movement past the edges (`pointer_info`'s `dx`, `dy`), by the
 * same rule: added up until a `wait` hands it on. */
static int64_t stash_dx, stash_dy;

static void keep_clicks(const struct pointer_info *where)
{
    unsigned i;

    for (i = 0; i < where->nedges && i < POINTER_EDGES_MAX; i++) {
        if (stashed == CLICK_STASH) {
            unsigned k;

            /* The oldest goes: a press whose release was dropped would be
             * a button held down for ever, and that is worse. */
            for (k = 1; k < CLICK_STASH; k++) {
                clicks[k - 1] = clicks[k];
            }

            stashed--;
            stash_lost++;
        }

        clicks[stashed].x = where->edges[i].x;
        clicks[stashed].y = where->edges[i].y;
        clicks[stashed].buttons = where->edges[i].buttons;
        stashed++;
    }

    stash_lost += where->dropped;
    stash_wheel += where->wheel;
    stash_dx += where->dx;
    stash_dy += where->dy;
}

static void drain_clicks(struct con_reply *rep)
{
    unsigned n = (stashed < CON_CLICKS_MAX) ? stashed : CON_CLICKS_MAX;
    unsigned i;

    for (i = 0; i < n; i++) {
        rep->clicks[i] = clicks[i];
    }

    for (i = n; i < stashed; i++) {
        clicks[i - n] = clicks[i];
    }

    stashed -= n;
    rep->nclicks = n;
    rep->clicks_lost = stash_lost;
    stash_lost = 0;
    rep->wheel = stash_wheel;
    stash_wheel = 0;
    rep->dx = (int32_t)(stash_dx > INT32_MAX ? INT32_MAX : stash_dx < -INT32_MAX ? -INT32_MAX : stash_dx);
    rep->dy = (int32_t)(stash_dy > INT32_MAX ? INT32_MAX : stash_dy < -INT32_MAX ? -INT32_MAX : stash_dy);
    stash_dx = stash_dy = 0;
}

static void fill_pointer(struct con_reply *rep)
{
    struct pointer_info where;

    if (kosmos_pointer(&where) == 0) {
        keep_clicks(&where);
        drain_clicks(rep);

        rep->x       = where.x;
        rep->y       = where.y;
        rep->min_x   = where.min_x;
        rep->max_x   = where.max_x;
        rep->min_y   = where.min_y;
        rep->max_y   = where.max_y;
        rep->buttons = where.buttons;
        rep->moved   = where.moved;
    }
}

static size_t add_text(char *line, size_t size, size_t at, const char *text)
{
    while (*text != '\0' && at + 1 < size) {
        line[at++] = *text++;
    }

    return at;
}

static size_t add_dec(char *line, size_t size, size_t at, unsigned long n)
{
    char digits[24];
    int k = 0;

    do {
        digits[k++] = (char)('0' + n % 10);
        n /= 10;
    } while (n > 0);

    while (k > 0 && at + 1 < size) {
        line[at++] = digits[--k];
    }

    return at;
}

/*
 * The endpoint `CON_OP_WATCH` asked for, in this process's table, or -1.
 *
 * Kept until it goes stale - the window manager ended, and its endpoint with
 * it - which the wait below finds out by being refused. Then it is dropped,
 * so the slot does not stay taken by something that no longer exists.
 */
static long watched = -1;

/*
 * A layout handed over with `CON_OP_LAYOUT` (`docs/keys.md` K3): copied out
 * of the caller's region first, so nothing the caller writes afterwards can
 * change what was checked, then held to its bounds. True if it is the
 * layout now. The region is the caller's; this process's name for it is
 * dropped either way.
 */
static bool take_layout(const struct message *msg, uint32_t length)
{
    static struct keymap incoming;
    unsigned long pages = (sizeof(incoming) + 4095u) / 4096u;
    long cap, at, size;
    bool ok = false;

    if (msg->cap_plus_one == 0) {
        return false;
    }

    cap = (long)msg->cap_plus_one - 1;
    size = kosmos_mem_size(cap);

    /* The region held to its size before a byte is read: one page sent
     * with the length of five would fault this process on the second. */
    if (length == sizeof(incoming) && size >= (long)pages) {
        at = kosmos_mem_map(cap);

        if (at >= 0) {
            memcpy(&incoming, (const void *)(uintptr_t)at, sizeof(incoming));
            (void)kosmos_share_unmap((unsigned long)at, (unsigned long)size);
            ok = keymap_check(&incoming) == 0;
        }
    }

    (void)kosmos_cap_drop(cap);

    if (ok) {
        layout = incoming;
        keymap_cancel(&keys);
    }

    return ok;
}

static void answer(const struct message *msg, uint64_t sender)
{
    struct con_request req;
    struct con_reply rep;

    if (msg->length < sizeof(req)) {
        fail(sender, CON_ERR_BAD_OP);
        return;
    }

    memcpy(&req, msg->data, sizeof(req));
    memset(&rep, 0, sizeof(rep));

    switch (req.op) {
    case CON_OP_WRITE: {
        uint32_t n = (req.length > CON_TEXT_MAX) ? CON_TEXT_MAX : req.length;

        put(req.text, n, req.colour);
        break;
    }

    case CON_OP_READ:
        if (reading || reading_raw) {
            fail(sender, CON_ERR_BUSY);
            return;
        }

        /*
         * The one operation that does not answer here.
         *
         * `sender` is kept and the loop replies when the line is done. There
         * is deliberately no reply on this path - a reply now would be an
         * empty line, and the caller is blocked in `call` waiting for a real
         * one.
         */
        reading  = true;
        reader   = sender;
        line_len = 0;

        /* Whatever was typed ahead may already be a whole line, in which
         * case this answers immediately and never reaches the loop. */
        edit();
        return;

    case CON_OP_RAW:
        if (reading || reading_raw) {
            fail(sender, CON_ERR_BUSY);
            return;
        }

        /*
         * Held as READ is, and answered by the loop - or here, when
         * something was typed ahead. No reply on the held path for the
         * same reason as READ's: an empty one would be a burst of nothing,
         * and the caller would only ask again.
         */
        reading_raw = true;
        raw_reader  = sender;
        raw_left    = req.ticks;
        give_raw();
        return;

    case CON_OP_KEYS:
        events_wanted = 64;
        desktop_waited = true;
        drain_keys(&rep);
        break;

    case CON_OP_WAIT: {
        events_wanted = 64;
        desktop_waited = true;

        drain_keys(&rep);
        drain_key_events(&rep);

        /*
         * Sleep only when there was nothing, and only here.
         *
         * The window manager used to ask for keys, ask for the pointer, get
         * nothing, yield, and go round again - a thread that is always
         * runnable, which is a core at a hundred per cent on an idle
         * desktop. An input interrupt cuts this short, so a key is noticed
         * at interrupt speed and an idle machine is idle.
         *
         * The cost is that the console answers nobody while it sleeps,
         * bounded by what the caller asked for. That is why it is its own
         * operation rather than something `keys` started doing.
         */
        if (rep.nkeys == 0 && rep.nevents == 0) {
            /*
             * **And a caller on the watched endpoint wakes it too.** The
             * process waiting on this reply is the window manager, and its
             * applications' requests are on its endpoint; without this, one
             * arriving now waited for the sleep to end - 11.5 ms on an idle
             * desktop. With it, the reply goes as soon as they call.
             */
            /* A key held is a repeat due, which no interrupt announces:
             * the sleep ends when it is (`until_repeat`). */
            unsigned long sleep = until_repeat(req.ticks);

            if (watched >= 0
                && kosmos_wait_input_or_call(sleep, watched) != 0) {
                (void)kosmos_cap_drop(watched);
                watched = -1;
                (void)kosmos_wait_input(sleep);
            } else if (watched < 0) {
                (void)kosmos_wait_input(sleep);
            }

            /*
             * And again, because whatever woke this is the answer.
             *
             * Filling the reply before the sleep and not after meant a key
             * that arrived during it was left for the *next* call: the
             * caller got an empty reply, came straight back, and read it
             * then. One pass late, and invisible, because the wake itself
             * is what makes the next pass happen immediately.
             */
            drain_keys(&rep);
            drain_key_events(&rep);
        }

        /*
         * The pointer last, and this is the bug that made a button stop
         * working.
         *
         * **A key is an event and a position is a state.** Keys queue, so
         * reading them a pass late loses nothing - they are all still
         * there. The pointer does not queue: `kosmos_pointer` answers where
         * it is *now*, and the window manager samples it once per pass. So
         * a reply carrying the state from before the sleep meant every
         * sample was one wake stale, and a press and its release could fall
         * entirely between two samples - the button went down on screen and
         * never came up, `on_click` never fired, and the window looked
         * frozen because nothing else made the manager take another sample.
         *
         * It survived for as long as it did because a wake makes the next
         * pass happen at once, so one stale sample was usually corrected a
         * millisecond later. What broke it was a window whose repaint takes
         * a dozen messages: the release then arrives while the manager is
         * draining those, and the next sample is the one after the pointer
         * has already stopped generating events.
         *
         * Sampled once, here, after the wait, which is the state the caller
         * asked about when it said "wait".
         */
        fill_pointer(&rep);

        break;
    }

    case CON_OP_POINTER: {
        struct pointer_info where;

        if (kosmos_pointer(&where) != 0) {
            fail(sender, CON_ERR_NO_POINTER);
            return;
        }

        /*
         * Kept, not reported: this op answers "where is it", and a caller
         * asking that has not asked for the transitions. Keeping them
         * anyway is what stops this call stealing them from the `wait`
         * that is collecting them (see the stash above).
         */
        keep_clicks(&where);

        rep.x       = where.x;
        rep.y       = where.y;
        rep.min_x   = where.min_x;
        rep.max_x   = where.max_x;
        rep.min_y   = where.min_y;
        rep.max_y   = where.max_y;
        rep.buttons = where.buttons;
        rep.moved   = where.moved;
        break;
    }

    case CON_OP_POLL:
        /*
         * Was Control-C pressed - and keep everything else.
         *
         * The only question a long-running program can ask, because this is
         * the only process that may look. Anything else typed goes to the
         * stash so the next `read` begins with it.
         *
         * **From the device, not from `next_byte`, and that is the whole of
         * this operation's history.** `next_byte` empties the stash before
         * it asks the hardware - which is right for `read`, where the stash
         * is input that arrived early. Here it is a loop that takes a byte
         * out of the stash and puts it straight back: one character typed
         * ahead and this never ends.
         *
         * It spun the console server for ever, so nothing on the machine
         * could print or read again, and it looked like whichever program
         * had called `interrupted` had hung. Nothing found it for months
         * because the callers were shaped so it could not happen: a status
         * bar asks between screens with the keyboard drained, and `httpd`
         * asked once per request after `accept` had blocked - so the test
         * that fetched one page and stopped never reached the second ask.
         * An event loop asking ten times a second hit it on the first pass.
         */
        for (;;) {
            int c = device_byte();

            if (c < 0) {
                break;
            }

            if (c == 3) {
                rep.seen = 1;
            } else {
                stash((uint8_t)c);
            }
        }

        break;

    case CON_OP_LAYOUT:
        if (!take_layout(msg, req.length)) {
            fail(sender, CON_ERR_LAYOUT);
            return;
        }

        break;

    case CON_OP_REPEAT:
        if (req.delay_ms < CON_REPEAT_DELAY_MIN || req.delay_ms > CON_REPEAT_DELAY_MAX ||
            req.interval_ms < CON_REPEAT_INTERVAL_MIN ||
            req.interval_ms > CON_REPEAT_INTERVAL_MAX) {
            fail(sender, CON_ERR_BAD_OP);
            return;
        }

        keymap_set_repeat(&keys, req.delay_ms, req.interval_ms);
        break;

    case CON_OP_WATCH:
        if (msg->cap_plus_one == 0) {
            fail(sender, CON_ERR_BAD_OP);   /* no endpoint came with it */
            return;
        }

        if (watched >= 0) {
            (void)kosmos_cap_drop(watched);
        }

        watched = (long)msg->cap_plus_one - 1;
        break;

    default:
        fail(sender, CON_ERR_BAD_OP);
        return;
    }

    reply_with(sender, &rep);
}

void console_server(long endpoint)
{
    keyboard_start();

    for (;;) {
        struct message msg;
        uint64_t sender = 0;
        long got;

        /*
         * A deadline only while somebody is waiting for a line or for keys.
         *
         * With no reader there is nothing this loop does on its own, so it
         * blocks until a message arrives and the process is off the
         * runqueue entirely. With a reader it must come back to look at the
         * keyboard, because no interrupt will tell it.
         */
        got = kosmos_receive(endpoint, &msg, &sender, 0,
                             (reading || reading_raw) ? READ_POLL_TICKS : 0);

        if (got == 0) {
            answer(&msg, sender);
        } else if (reading_raw && raw_left > 0) {
            raw_left = (raw_left > READ_POLL_TICKS) ? raw_left - READ_POLL_TICKS : 0;

            if (raw_left == 0) {
                struct con_reply none;

                memset(&none, 0, sizeof(none));
                reading_raw = false;
                reply_with(raw_reader, &none);
            }
        }

        /*
         * **Key events nobody is collecting are thrown away here.**
         *
         * The board queues a transition for every key up and down so the
         * desktop can have them. Nothing collects them at a shell prompt -
         * the shell reads *characters* - so the queue filled on the first
         * keystroke and stayed full, and `hal_input_pending` answered yes
         * for ever: measured on the first real machine, `keys=1` on every
         * check, four milliseconds apart. The core at 100% measured beside
         * it, with this process taking 94%, was a different fault that
         * looked like this one - a serial port that was not there, read as
         * a byte waiting for ever. `hal/pc/uart.c` has it.
         *
         * The window manager takes the screen and asks for events with
         * `CON_OP_WAIT`; while it does, `events_wanted` is set and this
         * leaves them alone. When it is not - which is every moment the
         * machine is at a prompt - they are drained and dropped, because an
         * event with nobody to give it to is not input.
         */
        pump_keys();

        if (events_wanted > 0) {
            events_wanted--;
        } else {
            unsigned long n = (evq_head + KEY_EVENTS - evq_tail) % KEY_EVENTS;

            evq_tail = evq_head;

            /*
             * **Said, once a desktop has asked for them** (`testing.md`
             * 18.657): at a prompt nobody collects events and dropping
             * them is right, but a key thrown away while a window manager
             * runs is one a window - Linux's, which reads only events -
             * never sees. The first five, then at each power of ten.
             */
            if (n > 0 && desktop_waited) {
                dropped_events += n;
                dropped_times++;

                if (dropped_times <= 5 || dropped_times == 100 || dropped_times == 1000
                    || dropped_times == 10000) {
                    char line[96];
                    size_t at = 0;

                    at = add_text(line, sizeof line, at, "console: ");
                    at = add_dec(line, sizeof line, at, n);
                    at = add_text(line, sizeof line, at,
                                  " key events dropped, nobody waiting for them; ");
                    at = add_dec(line, sizeof line, at, dropped_events);
                    at = add_text(line, sizeof line, at, " so far\n");
                    put(line, at, 0);
                }
            }
        }

        /* Whether or not a message came, the half-typed line gets a look.
         * A `receive` that timed out is exactly the case this is for. */
        if (reading) {
            edit();
        } else if (reading_raw) {
            give_raw();
        }
    }
}

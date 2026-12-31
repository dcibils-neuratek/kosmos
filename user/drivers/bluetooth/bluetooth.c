/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The Bluetooth host stack** (`bluetooth.md` B2, B4): a driver process of
 * its own, which speaks HCI to whatever controller its transport carries -
 * a USB adapter through `xhci.c`, or `btsim` in its place - and knows
 * nothing of how the packets travel.
 *
 * - **Setup**, as Linux's `hci_core.c` begins it: Reset, then Read Local
 *   Version, Read BD_ADDR, Read Local Supported Features and Read Buffer
 *   Size, and one line in the log saying what the adapter is. An Intel
 *   adapter is first sent its firmware and booted, if it is still in its
 *   bootloader (B3, `intelfw.c`), as `btintel.c` does.
 *   Then the configuration discovery needs: the event mask, with Low
 *   Energy's events in it, and the inquiry mode that brings names.
 * - **What is nearby** (B4): Classic's inquiry and Low Energy's scan,
 *   together, for as long as a program holds a lease on them; each device
 *   heard kept in a table, and a Classic one that gave no name asked for
 *   it after each inquiry.
 * - **A Classic keyboard or mouse** (B5): paired by Secure Simple Pairing,
 *   its HID channels opened over L2CAP, its keys handed to the system with
 *   `kosmos_key_push` and its movement with `kosmos_pointer_move`, as the
 *   USB drivers hand theirs. Every decision is `classic.c`'s, a pure module
 *   the host test walks against `btsim`'s K380; this file carries its
 *   commands and ACL data to the ring and its keys to the kernel.
 * - **An LE keyboard or mouse** (B6): paired by LE Secure Connections,
 *   encrypted, and read through HID over GATT, its reports going the same
 *   way. The decisions are `le.c`'s, beside `classic.c`'s and in its shape;
 *   a kept device comes back by itself, through the filter accept list.
 * - **`/Devices/bluetooth`**, this process's own endpoint, answered from
 *   that table in `btproto.h`'s shape.
 *
 * **One command at a time.** HCI lets a host send only as many commands as
 * the controller says it can take, and every controller here says one, so
 * the commands wait in a queue and the next goes when the last is answered
 * - by Command Complete, or by Command Status for the ones whose result
 * comes later as an event of its own (an inquiry, a name).
 *
 * **It never waits on the controller.** A command goes into the ring and
 * the transport is told; the answer comes when it comes, as a pulse, on
 * the same receive that hears every request - so a program asking what is
 * nearby is answered at once from what has been heard. A command not
 * answered in two seconds is said in the log and given up.
 *
 * `bt_` names are this file's; `hci_` and `gap_` names are the decoders'.
 */

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "init/say.h"
#include "btproto.h"
#include "hciproto.h"
#include "hciring.h"
#include "hci_decode.h"
#include "gap_decode.h"
#include "classic.h"
#include "le.h"
#include "intelfw.h"
#include "drivers/firmware.h"
#include "keyproto.h"
#include "lockproto.h"

/* How long a command may go unanswered before it is given up on: Reset is
 * the slowest, at a quarter of a second on some chips. */
#define ANSWER_MS        2000u

/* Commands beyond the setup (Volume 4 Part E 7). */
#define CMD_INQUIRY             0x0401u
#define CMD_INQUIRY_CANCEL      0x0402u
#define CMD_REMOTE_NAME         0x0419u
#define CMD_SET_EVENT_MASK      0x0C01u
#define CMD_WRITE_INQUIRY_MODE  0x0C45u
#define CMD_LE_SCAN_PARAMETERS  0x200Bu
#define CMD_LE_SCAN_ENABLE      0x200Cu

/* How long a connection made for an LE pairing may wait: the device
 * advertises within it, or it is given up (`le_give_up`). */
#define LE_CONNECT_MS           15000u

/* Features that decide the inquiry mode (Volume 2 Part C 3.3). */
#define FEATURE_RSSI_INQUIRY    17u
#define FEATURE_EIR             48u

/* An inquiry of 4 x 1.28 s, then another while a lease lasts: long enough
 * to hear what answers slowly, short enough that names are asked often. */
#define INQUIRY_LENGTH          4u

/* Intel's vendor ID on USB: its chips are asked what they are first, as
 * Linux's `btintel.c` asks, because one still in its bootloader may not be
 * a controller at all until its firmware is sent (`bluetooth.md` B3). */
#define USB_VENDOR_INTEL 0x8087u

/*
 * **What has been heard**, at most this many at once: a cache of what is
 * near rather than a limit on it, since the one heard longest ago gives
 * way to a new one. A crowded room has more than this in range; nobody
 * pairs with the sixty-fifth.
 */
#define DEVICES_KEPT     64u

#define QUEUE            32u        /* commands waiting their turn */

struct pending {
    uint16_t opcode;
    uint8_t  length;
    uint8_t  params[CLASSIC_COMMAND_PARAMS];    /* a link key reply's 22 */
};

struct heard {
    bool          used;
    struct gap_found found;
    unsigned long heard;            /* the counter when last heard */
    bool          name_asked;
};

static long console = -1;
static long transport = -1;
static long keyring = -1;                   /* its `bluetooth` door, or -1 */
static unsigned tick_hz = 250;              /* scheduler ticks, for waiting */
static unsigned long counter_hz = 1000000;  /* the counter's, for measuring */

static struct {
    struct hci_ring *ring;
    long             region;
    bool             attached;

    /* The adapter, while there is one. */
    bool             present;
    uint32_t         generation;
    struct hci_reply about;         /* what the transport said of it */

    /* Commands: the queue, and the one sent and not yet answered. */
    struct pending   queue[QUEUE];
    unsigned         head, count;
    bool             outstanding;
    uint16_t         sent_opcode;
    unsigned long    sent_counter;
    bool             failed;        /* a setup command failed: not used */
    bool             intel;         /* Intel's firmware setup is under way */
    struct intelfw   ifw;

    struct hci_version version;
    uint8_t          address[6];
    uint8_t          features[8];
    struct hci_buffers buffers;
    bool             ready;

    /* Looking: until when, and what is in progress. */
    bool             scanning;
    unsigned long    scan_until;    /* the counter, while `scanning` */
    bool             inquiring;
    bool             naming;        /* a Remote Name Request is out */

    struct heard     heard[DEVICES_KEPT];

    /* Classic's links, pairing and keys (B5), and LE's (B6). */
    struct classic   classic;
    struct le        le;
    bool             pair_le;       /* the pairing shown is LE's */
    unsigned long    le_pair_since; /* the counter, when LE's began */
    bool             keys_loaded;   /* the keyring's keys are in `classic` */
    unsigned long    keys_tried;    /* the counter, at the last try */
    bool             keys_asking;   /* the keeper has the question */
    unsigned         keeps_out;     /* keys handed to the keeper, unsaid */
    bool             off;           /* turned off with POWER (B7) */

    /* A paired device's name and kind, kept beside its key so My devices
     * can name a keyboard that is not near: from what was heard when it
     * paired, and from the keyring's title after a restart. */
    struct {
        bool    used;
        uint8_t address[6];
        uint8_t kind;
        char    name[BT_NAME_BYTES];
    }                named[CLASSIC_KEYS_KEPT];
    unsigned long    keys_pushed;   /* key changes the kernel took */
    unsigned long    keys_refused;  /* ... and refused */
    unsigned long    moves;         /* movements the kernel took */
    bool             move_refused;  /* a movement refused, said once */

    unsigned long    events;        /* events read from `up`, all told */
    unsigned long    unasked;       /* events nothing here waited for */
} bt;

static unsigned ticks_for(unsigned long ms)
{
    return (unsigned)((ms * tick_hz + 999u) / 1000u);
}

static unsigned long counter_ms(unsigned long counted)
{
    return (unsigned long)((uint64_t)counted * 1000u / counter_hz);
}

static bool can_le(void)
{
    return hci_feature(bt.features, HCI_FEATURE_LE);
}

static bool can_classic(void)
{
    return !hci_feature(bt.features, HCI_FEATURE_BREDR_NOT_SUPPORTED);
}

/*------------------------------------------------------------- the transport */

/* One request to the transport; the reply in `out`. */
static bool ask_value(uint32_t op, uint32_t value, long cap,
                      struct hci_reply *out)
{
    struct hci_request req;
    struct message msg, rep;

    memset(&req, 0, sizeof(req));
    req.op = op;
    req.value = value;

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(req);
    msg.cap_plus_one = cap < 0 ? 0 : (uint32_t)(cap + 1);
    memcpy(msg.data, &req, sizeof(req));
    memset(&rep, 0, sizeof(rep));

    if (kosmos_call(transport, &msg, &rep) != 0
        || rep.length < sizeof(*out)) {
        return false;
    }

    memcpy(out, rep.data, sizeof(*out));
    return true;
}

static bool ask(uint32_t op, long cap, struct hci_reply *out)
{
    return ask_value(op, 0, cap, out);
}

/* The ring made and handed over: once, for the life of the process. */
static bool attach(struct say_line *line)
{
    struct hci_reply rep;
    long at;

    bt.region = kosmos_mem_create((HCI_RING_REGION + 4095u) / 4096u);
    at = bt.region < 0 ? bt.region : kosmos_mem_map(bt.region);

    if (at < 0) {
        say_text(line, "bluetooth: no memory for the ring; not started");
        say_send(console, line);
        return false;
    }

    bt.ring = (struct hci_ring *)(uintptr_t)at;
    memset(bt.ring, 0, sizeof(*bt.ring));
    bt.ring->magic = HCI_RING_MAGIC;
    bt.ring->slots = HCI_RING_SLOTS;
    bt.ring->slot_bytes = HCI_RING_SLOT;

    memset(&rep, 0, sizeof(rep));

    if (!ask(HCI_OP_ATTACH, bt.region, &rep) || rep.error != HCI_OK) {
        say_text(line, "bluetooth: the transport refused the ring (");
        say_dec(line, rep.error);
        say_text(line, "); not started");
        say_send(console, line);
        return false;
    }

    bt.attached = true;

    if (rep.present) {
        bt.about = rep;
    }

    return rep.present != 0;
}

/*-------------------------------------------------------------- commands */

static bool enqueue(uint16_t opcode, const uint8_t *params, unsigned length)
{
    struct pending *p;

    if (bt.count == QUEUE || length > sizeof(p->params)) {
        return false;
    }

    p = &bt.queue[(bt.head + bt.count) % QUEUE];
    p->opcode = opcode;
    p->length = (uint8_t)length;

    if (length != 0) {
        memcpy(p->params, params, length);
    }

    bt.count++;
    return true;
}

/* The next command into `down`, and the transport told - if none is out. */
static void pump(void)
{
    struct pending *p;
    struct hci_reply rep;
    uint32_t write, read;
    uint8_t *slot;
    unsigned n;

    if (bt.outstanding || bt.count == 0 || !bt.present) {
        return;
    }

    write = bt.ring->down_write;
    read = hci_ring_acquire(&bt.ring->down_read);

    if (hci_ring_space(write, read) == 0) {
        return;
    }

    p = &bt.queue[bt.head];
    slot = hci_ring_down(bt.ring, write);
    slot[0] = HCI_PACKET_COMMAND;
    n = hci_command(slot + 1, HCI_RING_SLOT - 1u, p->opcode, p->params,
                    p->length);

    bt.head = (bt.head + 1u) % QUEUE;
    bt.count--;

    if (n == 0) {
        return;
    }

    bt.ring->down_length[write % HCI_RING_SLOTS] = 1u + n;
    hci_ring_publish(&bt.ring->down_write, write + 1u);

    bt.outstanding = true;
    bt.sent_opcode = p->opcode;
    bt.sent_counter = kosmos_ticks();

    (void)ask(HCI_OP_SEND, -1, &rep);
}

static void forget_commands(void)
{
    bt.count = 0;
    bt.outstanding = false;
}

/*
 * **One command now**, past the queue: Intel's firmware setup, whose
 * Secure Sends are 253 bytes and come one after another's answer. Intel
 * Reset is answered by nothing (`btusb_send_frame_intel` makes one up), so
 * it is not waited for.
 */
static void send_now(uint16_t opcode, const uint8_t *params, unsigned length,
                     bool no_answer)
{
    struct hci_reply rep;
    uint32_t write, read;
    uint8_t *slot;
    unsigned n;

    if (!bt.present) {
        return;
    }

    write = bt.ring->down_write;
    read = hci_ring_acquire(&bt.ring->down_read);

    if (hci_ring_space(write, read) == 0) {
        return;
    }

    slot = hci_ring_down(bt.ring, write);
    slot[0] = HCI_PACKET_COMMAND;
    n = hci_command(slot + 1, HCI_RING_SLOT - 1u, opcode, params, length);

    if (n == 0) {
        return;
    }

    bt.ring->down_length[write % HCI_RING_SLOTS] = 1u + n;
    hci_ring_publish(&bt.ring->down_write, write + 1u);

    bt.outstanding = !no_answer;
    bt.sent_opcode = opcode;
    bt.sent_counter = kosmos_ticks();

    (void)ask(HCI_OP_SEND, -1, &rep);
}

/*
 * **Classic's and LE's ACL into `down`** (B5, B6): as many packets as the
 * controller has buffers for - `classic_next_acl` and `le_next_acl` count
 * them - and the ring has slots, and the transport told once. What does
 * not fit waits for Number Of Completed Packets or the next drain.
 */
static void pump_acl(void)
{
    struct hci_reply rep;
    uint32_t write, read;
    bool any = false;

    if (!bt.present || !bt.ready) {
        return;
    }

    write = bt.ring->down_write;
    read = hci_ring_acquire(&bt.ring->down_read);

    while (hci_ring_space(write, read) != 0) {
        uint8_t *slot = hci_ring_down(bt.ring, write);
        unsigned n = classic_next_acl(&bt.classic, slot + 1,
                                      HCI_RING_SLOT - 1u);

        if (n == 0) {
            n = le_next_acl(&bt.le, slot + 1, HCI_RING_SLOT - 1u);
        }
        if (n == 0) {
            break;
        }

        slot[0] = HCI_PACKET_ACL;
        bt.ring->down_length[write % HCI_RING_SLOTS] = 1u + n;
        write++;
        hci_ring_publish(&bt.ring->down_write, write);
        any = true;
    }

    if (any) {
        (void)ask(HCI_OP_SEND, -1, &rep);
    }
}

/*------------------------------------------------------------- Classic */

static void say_address(struct say_line *line, const uint8_t address[6])
{
    char text[18];

    hci_format_address(address, text);
    say_text(line, text);
}

/* The pairing a reply and the log speak of: LE's or Classic's. */
static const struct classic_pair *pairing_shown(void)
{
    return bt.pair_le ? &bt.le.pair : &bt.classic.pair;
}

static const char *why_name(uint8_t why)
{
    if (bt.pair_le && why == CLASSIC_WHY_CHANNELS) {
        return "couldn't read its HID service";
    }
    if (bt.pair_le && why == CLASSIC_WHY_HID) {
        return "it has no HID service Kosmos can read";
    }
    switch (why) {
    case CLASSIC_WHY_NO_ANSWER:      return "it did not answer";
    case CLASSIC_WHY_REFUSED:        return "it refused the connection";
    case CLASSIC_WHY_PASSKEY:        return "the passkey was wrong";
    case CLASSIC_WHY_AUTHENTICATION: return "authentication failed";
    case CLASSIC_WHY_LEGACY:         return "it asked for a PIN, which Kosmos "
                                            "doesn't support";
    case CLASSIC_WHY_ENCRYPTION:     return "encryption failed";
    case CLASSIC_WHY_CHANNELS:       return "its HID channels did not open";
    case CLASSIC_WHY_HID:            return "it refused boot protocol";
    case CLASSIC_WHY_GONE:           return "it went away";
    case CLASSIC_WHY_NO_ROOM:        return "every connection is in use";
    default:                         return "no reason given";
    }
}

/*
 * **What Classic did, in a line each**: a connection, the passkey to type,
 * a pairing that made a key - which is never printed - a keyboard that
 * types, a failure and why, a link that went. Keypresses during the
 * passkey are counted in the pairing's state rather than said, a line a
 * digit being noise.
 */
static void key_keep(const uint8_t address[6], struct say_line *line);
static unsigned device_kind(const uint8_t address[6]);

/* What a device whose input is on is, in words. */
static const char *input_words(const struct bthid *h, const uint8_t address[6])
{
    const struct bthid_layout *l = &h->layout;
    bool mouse = l->report ? l->mouse.ok && !l->keyboard.ok
                           : device_kind(address) == GAP_KIND_MOUSE;

    if (mouse) {
        return l->report ? " is pointing: a mouse in report protocol"
                         : " is pointing: a mouse in boot protocol";
    }
    return l->report ? " is typing: a keyboard in report protocol"
                     : " is typing: a keyboard in boot protocol";
}

static void say_news(const struct classic_out *out, struct say_line *line)
{
    const struct classic_pair *p = pairing_shown();

    if (out->news & CLASSIC_NEWS_CONNECTED) {
        say_text(line, "bluetooth: connected to ");
        say_address(line, out->address);
        say_send(console, line);
    }
    if (out->news & CLASSIC_NEWS_PASSKEY) {
        char digits[7];
        uint32_t k = p->passkey;
        int i;

        for (i = 5; i >= 0; i--) {
            digits[i] = (char)('0' + k % 10u);
            k /= 10u;
        }
        digits[6] = '\0';
        say_text(line, "bluetooth: pairing with ");
        say_address(line, out->address);
        say_text(line, ": type ");
        say_text(line, digits);
        say_text(line, " on the keyboard, then Return");
        say_send(console, line);
    }
    if (out->news & CLASSIC_NEWS_PAIRED) {
        say_text(line, "bluetooth: paired with ");
        say_address(line, out->address);
        if (out->key_type & LE_KEY_MARK) {
            say_text(line, out->key_type & LE_KEY_AUTHENTICATED
                           ? ": an authenticated LE key"
                           : ": an unauthenticated LE key");
        } else {
            say_text(line, out->key_type == 0x05u || out->key_type == 0x08u
                           ? ": an authenticated link key"
                           : ": an unauthenticated link key");
        }
        say_send(console, line);
        key_keep(out->address, line);
    }
    if (out->news & CLASSIC_NEWS_KEYBOARD) {
        const struct classic_link *k = classic_link_to(&bt.classic,
                                                       out->address);
        const struct le_link *e = le_link_to(&bt.le, out->address);

        if (k != NULL || e != NULL) {
            say_text(line, "bluetooth: ");
            say_address(line, out->address);
            say_text(line, input_words(k != NULL ? &k->hid : &e->hid,
                                       out->address));
            say_text(line, e != NULL ? " over LE" : "");
            say_send(console, line);
        }
    }
    if (out->news & CLASSIC_NEWS_FAILED) {
        say_text(line, "bluetooth: pairing with ");
        say_address(line, p->address);
        say_text(line, " failed: ");
        say_text(line, why_name(p->why));
        if (p->status != 0) {
            say_text(line, " (status ");
            say_dec(line, p->status);
            say_text(line, ")");
        }
        say_send(console, line);
    }
    if (out->news & CLASSIC_NEWS_DISCONNECTED) {
        say_text(line, "bluetooth: ");
        say_address(line, out->address);
        say_text(line, " disconnected (reason ");
        say_dec(line, out->status);
        say_text(line, ")");
        say_send(console, line);
    }
    if (out->news & CLASSIC_NEWS_REJECTED) {
        say_text(line, "bluetooth: ");
        say_address(line, out->address);
        say_text(line, " asked to connect but is not paired: refused");
        say_send(console, line);
    }
}

/*
 * A movement and every Bluetooth mouse's buttons, to the pointer, as the
 * USB driver hands its own (`xhci.c`, `to_pointer`). The first is said, for
 * the log; a refusal is said once.
 */
static void point(int32_t dx, int32_t dy, int32_t wheel,
                  struct say_line *line)
{
    uint32_t buttons = classic_buttons(&bt.classic) | le_buttons(&bt.le);
    long r = kosmos_pointer_move(dx, dy, buttons, wheel);

    if (r == 0) {
        if (bt.moves++ == 0) {
            say_text(line, "bluetooth: a mouse's first movement: buttons ");
            say_dec(line, buttons);
            say_text(line, ", moved ");
            say_text(line, dx < 0 ? "-" : "");
            say_dec(line, (unsigned long)(dx < 0 ? -dx : dx));
            say_text(line, dy < 0 ? ",-" : ",");
            say_dec(line, (unsigned long)(dy < 0 ? -dy : dy));
            say_send(console, line);
        }
        return;
    }
    if (!bt.move_refused) {
        bt.move_refused = true;
        say_text(line, r == SYS_ERR_NO_DEVICE
                       ? "bluetooth: this machine's pointer is absolute, so "
                         "mouse movement can't change it"
                       : "bluetooth: the kernel refused a mouse's movement");
        say_send(console, line);
    }
}

/*
 * **What `classic.c` asked for, done**: its commands queued behind the
 * rest, its keys handed to the kernel exactly as the USB keyboard hands
 * its own (`xhci.c`, `keyboard_report`), its movement to the pointer, what
 * happened said, and the ring fed. A key is refused when the kernel's
 * queue is full, or when this process was not given device authority; the
 * first refusal says which.
 */
static void apply(const struct classic_out *out, struct say_line *line)
{
    struct say_line own;
    unsigned i;

    if (line == NULL) {
        say_begin(&own);
        line = &own;
    }

    for (i = 0; i < out->commands; i++) {
        if (!enqueue(out->cmd[i].opcode, out->cmd[i].params,
                     out->cmd[i].length)) {
            say_text(line, "bluetooth: no room to send ");
            say_hex(line, out->cmd[i].opcode, 4);
            say_send(console, line);
        }
    }

    for (i = 0; i < out->key_count; i++) {
        long r = kosmos_key_push(out->keys[i].code, out->keys[i].down);

        if (r == 0) {
            bt.keys_pushed++;
            continue;
        }

        bt.keys_refused++;
        if (bt.keys_refused == 1 || bt.keys_refused == 100) {
            say_text(line, "bluetooth: the kernel refused a key (");
            say_dec(line, (unsigned long)-r);
            say_text(line, r == SYS_ERR_DENIED
                           ? "): this process has no device authority"
                           : "): its queue of keys is full");
            say_send(console, line);
        }
    }

    if (out->moved) {
        point(out->dx, out->dy, out->wheel, line);
    }

    say_news(out, line);
    pump();
    pump_acl();
}

/*------------------------------------------------------------ the keyring */

/*
 * **A paired device's link key, kept** (`docs/bluetooth.md` B7): in the
 * keyring, through its `bluetooth` door, which sees this kind and no other.
 * One entry a device - service "bluetooth", account its address as a person
 * reads it, title its name - and the secret eighteen bytes: the key's type
 * (7.7.24), the key, and the device's kind. An LE device's key is its LTK,
 * and its type has the top bit set (`le.h`, LE_KEY_MARK). Sealed beside every other secret, so a keyboard paired once is
 * let back in after Kosmos starts again, and Passwords can forget it.
 *
 * Asked of the keyring at start and kept here: a controller's Link Key
 * Request is answered from memory, never by waiting on a server. A keyring
 * still locked - the password not yet typed - is asked again every few
 * seconds until it opens.
 *
 * **And the stack never waits on the keyring either.** Its calls are made
 * by a thread of its own, the keeper: the loop posts "load" or "keep this
 * key" and goes on, and picks up what came of it on its next pass. The
 * first version asked from the loop, before page scan went on, and under
 * the gate a keyring held up behind the disk server held the whole stack -
 * no adapter named for thirty seconds (`testing.md` 18.1098).
 */
#define KEY_SECRET_BT   (1u + CLASSIC_LINK_KEY + 1u)   /* type, key, kind */
_Static_assert(LE_LTK == CLASSIC_LINK_KEY, "an LTK and a link key share one "
                                           "place");
#define KEYS_RETRY_MS   5000u
#define KEEPER_LOOK_MS  50u             /* while the keeper has a question */

static struct message kmsg, kout;      /* the keeper's, and nobody else's */

struct kept_key {
    uint8_t address[6];
    uint8_t type;
    uint8_t key[CLASSIC_LINK_KEY];
    uint8_t kind;                       /* gap_decode.h's GAP_KIND_* */
    char    name[BT_NAME_BYTES];        /* "" when none was heard */
    bool    forget;                     /* the keep queue: drop it instead */
};

#define KEEPS_MAX 4u

/* What the loop and the keeper share, under `lock`; `posted` is the word
 * the keeper sleeps on. */
static struct {
    kosmos_lock_t     lock;
    volatile uint32_t posted;
    bool              running;              /* the thread started */
    bool              want_load;            /* the loop asks */
    bool              load_done;            /* the keeper answers */
    bool              load_ok;
    unsigned          load_count;
    struct kept_key   loaded[CLASSIC_KEYS_KEPT];
    unsigned          keeps;                /* waiting to be put */
    struct kept_key   keep[KEEPS_MAX];
    unsigned          said;                 /* put, and how it went */
    uint8_t           said_address[KEEPS_MAX][6];
    uint32_t          said_error[KEEPS_MAX];
    bool              said_forget[KEEPS_MAX];
} keeper = { .lock = KOSMOS_LOCK_INIT };

static void address_text(char out[18], const uint8_t address[6])
{
    static const char hex[] = "0123456789ABCDEF";
    unsigned i;

    for (i = 0; i < 6; i++) {
        uint8_t b = address[5 - i];             /* most significant first */

        out[i * 3] = hex[b >> 4];
        out[i * 3 + 1] = hex[b & 15];
        out[i * 3 + 2] = i < 5 ? ':' : '\0';
    }
}

static int nibble(char c)
{
    return c >= '0' && c <= '9' ? c - '0'
         : c >= 'A' && c <= 'F' ? c - 'A' + 10
         : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

/* "02:4B:53:00:03:80" back into least significant first; false for
 * anything else. */
static bool address_read(const char *text, uint8_t out[6])
{
    unsigned i;

    for (i = 0; i < 6; i++) {
        int hi = nibble(text[i * 3]), lo = nibble(text[i * 3 + 1]);

        if (hi < 0 || lo < 0 || (i < 5 && text[i * 3 + 2] != ':')) {
            return false;
        }

        out[5 - i] = (uint8_t)(hi << 4 | lo);
    }

    return text[17] == '\0';
}

/* One question of the door. KEY_ERR_SEALED when there is no door or no
 * answer; the reply is in `kout`. */
static uint32_t key_ask(uint32_t op, uint32_t after, const char *account,
                        const uint8_t *secret, const char *title)
{
    struct key_request *rq = (struct key_request *)kmsg.data;
    const struct key_reply *rp = (const struct key_reply *)kout.data;

    if (keyring < 0) {
        return KEY_ERR_SEALED;
    }

    memset(&kmsg, 0, sizeof(kmsg));
    memset(&kout, 0, sizeof(kout));
    kmsg.length = sizeof(*rq);
    rq->op = op;
    rq->entry.id = after;
    rq->entry.kind = KEY_KIND_BLUETOOTH;
    memcpy(rq->entry.service, "bluetooth", sizeof("bluetooth"));

    if (account != NULL) {
        memcpy(rq->entry.account, account, strlen(account) + 1);
    }
    if (title != NULL) {
        size_t n = strlen(title);

        memcpy(rq->entry.title, title, n < KEY_TITLE_MAX - 1 ? n : KEY_TITLE_MAX - 1);
    }
    if (secret != NULL) {
        memcpy(rq->secret, secret, KEY_SECRET_BT);
        rq->secret_bytes = KEY_SECRET_BT;
    }

    if (kosmos_call(keyring, &kmsg, &kout) != 0 || kout.length < sizeof(*rp)) {
        memset(kmsg.data, 0, sizeof(kmsg.data));
        return KEY_ERR_SEALED;
    }

    memset(kmsg.data, 0, sizeof(kmsg.data));
    return rp->error;
}

/*
 * Every key the keyring keeps for this kind, into `out` - on the keeper.
 * True once the keyring has answered - with keys, with none, or with no
 * disk to keep any on - and false while it is locked or not there yet, to
 * be asked again.
 */
static bool keys_fetch(struct kept_key *out, unsigned *count)
{
    const struct key_reply *rp = (const struct key_reply *)kout.data;
    uint32_t after = 0;

    *count = 0;

    for (;;) {
        char account[KEY_ACCOUNT_MAX];
        uint8_t address[6];
        uint32_t error = key_ask(KEY_OP_LIST, after, NULL, NULL, NULL);

        if (error == KEY_ERR_NONE) {
            break;                              /* the last one was the last */
        }
        if (error != 0) {
            return false;                       /* locked, sealed, not there */
        }

        after = rp->entry.id;
        memcpy(account, rp->entry.account, sizeof(account));
        account[sizeof(account) - 1] = '\0';

        if (rp->entry.kind != KEY_KIND_BLUETOOTH || !address_read(account, address)
            || key_ask(KEY_OP_GET, 0, account, NULL, NULL) != 0
            || rp->secret_bytes < KEY_SECRET_BT - 1u) {
            continue;
        }

        if (*count < CLASSIC_KEYS_KEPT) {
            struct kept_key *k = &out[*count];
            size_t n = strnlen(rp->entry.title, KEY_TITLE_MAX);

            memset(k, 0, sizeof(*k));
            memcpy(k->address, address, 6);
            k->type = rp->secret[0];
            memcpy(k->key, rp->secret + 1, CLASSIC_LINK_KEY);
            k->kind = rp->secret_bytes >= KEY_SECRET_BT ? rp->secret[1 + CLASSIC_LINK_KEY] : 0;

            /* The title is the name, unless it is the "Bluetooth ADDRESS"
             * kept for a device that never said one. */
            if (!(n == 10 + 17 && memcmp(rp->entry.title, "Bluetooth ", 10) == 0)) {
                memcpy(k->name, rp->entry.title, n < BT_NAME_BYTES - 1 ? n : BT_NAME_BYTES - 1);
            }
            (*count)++;
        }

        memset(kout.data, 0, sizeof(kout.data));
    }

    return true;
}

/* One key into the keyring - on the keeper. */
static uint32_t key_put(const struct kept_key *k)
{
    uint8_t secret[KEY_SECRET_BT];
    char account[18];
    char title[KEY_TITLE_MAX];
    uint32_t error;

    address_text(account, k->address);
    if (k->name[0] != '\0') {
        size_t n = strnlen(k->name, sizeof(k->name));

        memset(title, 0, sizeof(title));
        memcpy(title, k->name, n < sizeof(title) - 1 ? n : sizeof(title) - 1);
    } else {
        memcpy(title, "Bluetooth ", 10);
        memcpy(title + 10, account, 18);
    }
    secret[0] = k->type;
    memcpy(secret + 1, k->key, CLASSIC_LINK_KEY);
    secret[1 + CLASSIC_LINK_KEY] = k->kind;
    error = key_ask(KEY_OP_PUT, 0, account, secret, title);
    memset(secret, 0, sizeof(secret));
    return error;
}

/* One device's key out of the keyring - on the keeper. Its entry is found
 * by its account, the address, and forgotten by its number; none kept is
 * as good as forgotten. */
static uint32_t key_drop(const struct kept_key *k)
{
    const struct key_reply *rp = (const struct key_reply *)kout.data;
    char account[18];
    uint32_t after = 0;

    address_text(account, k->address);

    for (;;) {
        uint32_t error = key_ask(KEY_OP_LIST, after, NULL, NULL, NULL);

        if (error == KEY_ERR_NONE) {
            return 0;                           /* it was not there */
        }
        if (error != 0) {
            return error;
        }

        after = rp->entry.id;

        if (rp->entry.kind == KEY_KIND_BLUETOOTH
            && strncmp(rp->entry.account, account, sizeof(account)) == 0) {
            struct key_request *rq = (struct key_request *)kmsg.data;

            memset(&kmsg, 0, sizeof(kmsg));
            memset(&kout, 0, sizeof(kout));
            kmsg.length = sizeof(*rq);
            rq->op = KEY_OP_FORGET;
            rq->entry.id = after;
            rq->entry.kind = KEY_KIND_BLUETOOTH;

            if (kosmos_call(keyring, &kmsg, &kout) != 0 || kout.length < sizeof(*rp)) {
                return KEY_ERR_SEALED;
            }
            return rp->error;
        }
    }
}

/* The keeper: asleep until the loop posts, then every call the loop asked
 * for, one after another, each answer left under the lock. */
static void keeper_main(unsigned long unused)
{
    static struct kept_key got[CLASSIC_KEYS_KEPT];

    (void)unused;

    for (;;) {
        bool load;

        while (__atomic_load_n(&keeper.posted, __ATOMIC_ACQUIRE) == 0) {
            (void)kosmos_futex_wait(&keeper.posted, 0, 0);
        }
        __atomic_store_n(&keeper.posted, 0, __ATOMIC_RELEASE);

        kosmos_lock(&keeper.lock);
        load = keeper.want_load;
        keeper.want_load = false;
        kosmos_unlock(&keeper.lock);

        if (load) {
            unsigned count = 0;
            bool ok = keys_fetch(got, &count);

            kosmos_lock(&keeper.lock);
            memcpy(keeper.loaded, got, count * sizeof(got[0]));
            keeper.load_count = count;
            keeper.load_ok = ok;
            keeper.load_done = true;
            kosmos_unlock(&keeper.lock);
            memset(got, 0, sizeof(got));
        }

        for (;;) {
            struct kept_key k;
            uint32_t error;

            kosmos_lock(&keeper.lock);
            if (keeper.keeps == 0) {
                kosmos_unlock(&keeper.lock);
                break;
            }
            k = keeper.keep[0];
            memmove(&keeper.keep[0], &keeper.keep[1],
                    (keeper.keeps - 1u) * sizeof(keeper.keep[0]));
            keeper.keeps--;
            memset(&keeper.keep[keeper.keeps], 0, sizeof(keeper.keep[0]));
            kosmos_unlock(&keeper.lock);

            error = k.forget ? key_drop(&k) : key_put(&k);

            kosmos_lock(&keeper.lock);
            if (keeper.said < KEEPS_MAX) {
                memcpy(keeper.said_address[keeper.said], k.address, 6);
                keeper.said_error[keeper.said] = error;
                keeper.said_forget[keeper.said] = k.forget;
                keeper.said++;
            }
            kosmos_unlock(&keeper.lock);
            memset(&k, 0, sizeof(k));
        }
    }
}

static void keeper_post(void)
{
    __atomic_store_n(&keeper.posted, 1, __ATOMIC_RELEASE);
    (void)kosmos_futex_wake(&keeper.posted, 1);
}

/* The loop's side: the keys asked for, and a key to keep. */
static void keys_ask(void)
{
    if (!keeper.running) {
        return;
    }

    bt.keys_tried = kosmos_ticks();
    bt.keys_asking = true;
    kosmos_lock(&keeper.lock);
    keeper.want_load = true;
    kosmos_unlock(&keeper.lock);
    keeper_post();
}

static void key_said(const uint8_t address[6], uint32_t error, bool forget,
                     struct say_line *line)
{
    char account[18];

    address_text(account, address);
    say_text(line, "bluetooth: ");
    say_text(line, account);

    if (forget) {
        say_text(line, error == 0 ? ": removed its key from the keyring"
                       : ": couldn't remove its key (keyring ");
        if (error != 0) {
            say_dec(line, error);
            say_text(line, "); remove it in Passwords");
        }
        say_send(console, line);
        return;
    }

    say_text(line, error == 0 ? ": saved its key in the keyring"
                   : ": couldn't save its key, so pairing lasts until Kosmos "
                     "stops (keyring ");
    if (error != 0) {
        say_dec(line, error);
        say_text(line, ")");
    }
    say_send(console, line);
}

/* A paired device's name and kind: its place, made when `make`. */
static int named_at(const uint8_t address[6], bool make)
{
    unsigned i;
    int free_at = -1;

    for (i = 0; i < CLASSIC_KEYS_KEPT; i++) {
        if (bt.named[i].used && memcmp(bt.named[i].address, address, 6) == 0) {
            return (int)i;
        }
        if (!bt.named[i].used && free_at < 0) {
            free_at = (int)i;
        }
    }

    if (!make || free_at < 0) {
        return -1;
    }

    memset(&bt.named[free_at], 0, sizeof(bt.named[free_at]));
    bt.named[free_at].used = true;
    memcpy(bt.named[free_at].address, address, 6);
    return free_at;
}

static void named_set(const uint8_t address[6], uint8_t kind, const char *name)
{
    int at = named_at(address, true);
    size_t n = strnlen(name, BT_NAME_BYTES - 1);

    if (at < 0) {
        return;
    }
    if (kind != 0) {
        bt.named[at].kind = kind;
    }
    if (n > 0) {
        memset(bt.named[at].name, 0, sizeof(bt.named[at].name));
        memcpy(bt.named[at].name, name, n);
    }
}

/* What was heard of a device on Classic, or on LE: its name and kind, or
 * none. */
static const struct heard *heard_on(const uint8_t address[6], bool le)
{
    unsigned i;

    for (i = 0; i < DEVICES_KEPT; i++) {
        if (bt.heard[i].used
            && (bt.heard[i].found.transport != GAP_CLASSIC) == le
            && memcmp(bt.heard[i].found.address, address, 6) == 0) {
            return &bt.heard[i];
        }
    }
    return NULL;
}

static const struct heard *heard_classic(const uint8_t address[6])
{
    return heard_on(address, false);
}

/* What a device is: as heard, or as kept beside its key. */
static unsigned device_kind(const uint8_t address[6])
{
    const struct heard *h = heard_classic(address);

    if (h == NULL) {
        h = heard_on(address, true);
    }
    int at = named_at(address, false);

    return h != NULL ? gap_kind(&h->found) : at >= 0 ? bt.named[at].kind : 0;
}

/* A key the stack was just given, handed to the keeper - or said, if it
 * cannot be kept, so a person knows the pairing lasts only until a
 * restart. */
static void key_keep(const uint8_t address[6], struct say_line *line)
{
    const struct classic_key *k = classic_key_for(&bt.classic, address);
    const struct le_key *e = le_key_for(&bt.le, address);
    const struct heard *h = heard_on(address, k == NULL);
    bool queued = false;

    if (k == NULL && e == NULL) {
        return;
    }

    if (h != NULL) {
        named_set(address, (uint8_t)gap_kind(&h->found), h->found.name);
    } else {
        (void)named_at(address, true);
    }

    if (keeper.running) {
        kosmos_lock(&keeper.lock);
        if (keeper.keeps < KEEPS_MAX) {
            struct kept_key *to = &keeper.keep[keeper.keeps++];

            memcpy(to->address, address, 6);
            to->type = k != NULL ? k->type : e->type;
            memcpy(to->key, k != NULL ? k->key : e->ltk, CLASSIC_LINK_KEY);
            to->forget = false;
            {
                int at = named_at(address, false);

                to->kind = at >= 0 ? bt.named[at].kind : 0;
                memset(to->name, 0, sizeof(to->name));
                if (at >= 0) {
                    memcpy(to->name, bt.named[at].name, sizeof(to->name) - 1);
                }
            }
            queued = true;
        }
        kosmos_unlock(&keeper.lock);
    }

    if (queued) {
        bt.keeps_out++;
        keeper_post();
    } else {
        key_said(address, KEY_ERR_SEALED, false, line);
    }
}

/* A device forgotten: its entry handed to the keeper to drop. */
static void key_forget(const uint8_t address[6], struct say_line *line)
{
    bool queued = false;

    if (!keeper.running) {
        return;
    }

    kosmos_lock(&keeper.lock);
    if (keeper.keeps < KEEPS_MAX) {
        struct kept_key *to = &keeper.keep[keeper.keeps++];

        memset(to, 0, sizeof(*to));
        memcpy(to->address, address, 6);
        to->forget = true;
        queued = true;
    }
    kosmos_unlock(&keeper.lock);

    if (queued) {
        bt.keeps_out++;
        keeper_post();
    } else {
        key_said(address, KEY_ERR_SEALED, true, line);
    }
}

/*
 * What the keeper has answered since the last pass: keys into the stack -
 * and page scan set again, so a keyboard turned away before they arrived
 * calls back - and each key kept, said.
 */
static void keeper_collect(struct say_line *line)
{
    static struct kept_key got[CLASSIC_KEYS_KEPT];
    uint8_t said_address[KEEPS_MAX][6];
    uint32_t said_error[KEEPS_MAX];
    bool said_forget[KEEPS_MAX];
    unsigned said, count = 0, added = 0, i;
    bool done, ok = false;

    if (!keeper.running) {
        return;
    }

    kosmos_lock(&keeper.lock);
    done = keeper.load_done;
    if (done) {
        ok = keeper.load_ok;
        count = keeper.load_count;
        memcpy(got, keeper.loaded, count * sizeof(got[0]));
        memset(keeper.loaded, 0, sizeof(keeper.loaded));
        keeper.load_done = false;
    }
    said = keeper.said;
    memcpy(said_address, keeper.said_address, sizeof(said_address));
    memcpy(said_error, keeper.said_error, sizeof(said_error));
    memcpy(said_forget, keeper.said_forget, sizeof(said_forget));
    keeper.said = 0;
    kosmos_unlock(&keeper.lock);

    for (i = 0; i < said; i++) {
        key_said(said_address[i], said_error[i], said_forget[i], line);
    }
    bt.keeps_out = bt.keeps_out > said ? bt.keeps_out - said : 0;

    if (!done) {
        return;
    }

    bt.keys_asking = false;

    if (!ok) {
        return;                                 /* asked again in a while */
    }

    for (i = 0; i < count; i++) {
        struct classic_out out;
        bool taken;

        classic_out_clear(&out);
        taken = got[i].type & LE_KEY_MARK
                ? le_key_add(&bt.le, got[i].address, got[i].key, got[i].type, &out)
                : classic_key_add(&bt.classic, got[i].address, got[i].key, got[i].type);
        if (taken) {
            named_set(got[i].address, got[i].kind, got[i].name);
            added++;
        }
        apply(&out, line);
    }
    memset(got, 0, sizeof(got));
    bt.keys_loaded = true;

    if (added == 0) {
        return;                                 /* nothing paired: quiet */
    }

    say_text(line, "bluetooth: ");
    say_dec(line, added);
    say_text(line, added == 1 ? " paired device's key" : " paired devices' keys");
    say_text(line, " from the keyring");
    say_send(console, line);

    if (bt.ready && !bt.off) {
        struct classic_out out;

        classic_out_clear(&out);
        classic_setup(&out);
        apply(&out, line);
    }
}

/*-------------------------------------------------------------- the setup */

/* The ordinary setup, queued: every adapter's, and an Intel one's once
 * its firmware runs. */
static void setup(void)
{
    (void)enqueue(HCI_RESET, 0, 0);
    (void)enqueue(HCI_READ_LOCAL_VERSION, 0, 0);
    (void)enqueue(HCI_READ_BD_ADDR, 0, 0);
    (void)enqueue(HCI_READ_LOCAL_FEATURES, 0, 0);
    (void)enqueue(HCI_READ_BUFFER_SIZE, 0, 0);
    pump();
}

/* What `intelfw` said to do: its line, the transport's mode, its command;
 * and when it is done, the ordinary setup, or the adapter left unused. */
static void intel_apply(const struct intelfw_out *out, struct say_line *line)
{
    struct hci_reply rep;

    if (out->say[0] != '\0') {
        say_text(line, "bluetooth: ");
        say_text(line, out->say);
        say_send(console, line);
    }

    if (out->bootloader >= 0) {
        (void)ask_value(HCI_OP_BOOTLOADER, (uint32_t)out->bootloader, -1,
                        &rep);
    }

    if (out->command) {
        send_now(out->opcode, out->params, out->length, out->no_answer);
    }

    if (bt.ifw.state == INTELFW_DONE) {
        bt.intel = false;
        setup();
    } else if (bt.ifw.state == INTELFW_FAILED) {
        bt.intel = false;
        bt.failed = true;
        forget_commands();
    }
}

/* The counter as milliseconds, for `intelfw`'s waits: divided rather
 * than `counter_ms`'s multiplied, which an absolute count would overflow. */
static unsigned long now_ms(void)
{
    unsigned long per_ms = counter_hz >= 1000u ? counter_hz / 1000u : 1u;

    return kosmos_ticks() / per_ms;
}

/* An adapter, from the start: what the transport said, and its setup
 * queued - an Intel one's firmware first. */
static void begin(const struct hci_reply *about, struct say_line *line)
{
    bt.present = true;
    bt.generation = about->generation;
    bt.about = *about;
    bt.ready = false;
    bt.failed = false;
    bt.scanning = bt.inquiring = bt.naming = false;
    forget_commands();
    classic_reset(&bt.classic);
    le_reset(&bt.le);

    bt.intel = false;

    if (about->vendor == USB_VENDOR_INTEL) {
        struct intelfw_out out;

        bt.intel = true;
        intelfw_start(&bt.ifw, firmware_find, &out);
        intel_apply(&out, line);
        return;
    }

    setup();
}

/*
 * **What the adapter is, in one line**, which is all a person needs and
 * what a boot screen has room for: "bluetooth: USB port 10, Bluetooth 5.1
 * from Intel, 8C:90:2D:4A:17:E3: Classic and Low Energy, SSP, 8 ACL
 * buffers of 1021 bytes". Within the console's 160 characters for every
 * name in the tables.
 */
static void say_adapter(struct say_line *line)
{
    const char *name;
    char address[18];

    say_text(line, "bluetooth: ");
    if (bt.about.bus == HCI_BUS_SIMULATED) {
        say_text(line, "simulated");
    } else {
        say_text(line, "USB port ");
        say_dec(line, bt.about.port);
    }

    say_text(line, ", Bluetooth ");
    name = hci_version_name(bt.version.hci_version);
    if (name != NULL) {
        say_text(line, name);
    } else {
        say_text(line, "version ");
        say_dec(line, bt.version.hci_version);
    }

    say_text(line, " from ");
    name = hci_manufacturer_name(bt.version.manufacturer);
    if (name != NULL) {
        say_text(line, name);
    } else {
        say_text(line, "company ");
        say_dec(line, bt.version.manufacturer);
    }

    say_text(line, ", ");
    hci_format_address(bt.address, address);
    say_text(line, address);
    say_text(line, !can_classic() ? ": Low Energy only"
                   : can_le() ? ": Classic and Low Energy" : ": Classic only");
    if (hci_feature(bt.features, HCI_FEATURE_SSP)) {
        say_text(line, ", SSP");
    }
    say_text(line, ", ");
    say_dec(line, bt.buffers.acl_packets);
    say_text(line, " ACL buffers of ");
    say_dec(line, bt.buffers.acl_length);
    say_text(line, " bytes");
    say_send(console, line);
}

/* The configuration discovery needs, once the adapter is known. */
static void configure(void)
{
    uint8_t mask[8];
    uint8_t mode;

    /*
     * The default event mask, with LE Meta (bit 61) added - without it a
     * controller keeps every advertising report to itself (7.3.1).
     */
    /*
     * And the events past the default's 45 that discovery and pairing
     * need, as Linux's `hci_setup_event_mask` adds them: Extended Inquiry
     * Result (bit 46) - without it a controller keeps every result with a
     * name to itself - and Secure Simple Pairing's: IO Capability Request
     * and Response, User Confirmation and Passkey Request, Remote OOB
     * Data Request, Simple Pairing Complete (48 to 53), User Passkey
     * Notification and Keypress Notification (58, 59).
     */
    mask[0] = mask[1] = mask[2] = mask[3] = mask[4] = 0xFF;
    mask[5] = 0x5F;
    mask[6] = 0x3F;
    mask[7] = 0x2C;
    (void)enqueue(CMD_SET_EVENT_MASK, mask, 8);

    /* Results with RSSI and the device's own EIR - its name - when the
     * controller can give them (7.3.50). */
    if (can_classic()) {
        mode = hci_feature(bt.features, FEATURE_EIR) ? 2u
             : hci_feature(bt.features, FEATURE_RSSI_INQUIRY) ? 1u : 0u;

        if (mode != 0) {
            (void)enqueue(CMD_WRITE_INQUIRY_MODE, &mode, 1);
        }
    }

    /* Secure Simple Pairing on, and page scan, so a keyboard can pair and
     * call back (B5). A controller without SSP pairs nothing here. */
    if (can_classic() && hci_feature(bt.features, HCI_FEATURE_SSP)) {
        struct classic_out out;

        classic_out_clear(&out);
        if (bt.off) {
            classic_quiet(&bt.classic, &out);   /* turned off: nobody calls */
        } else {
            classic_setup(&out);
        }
        apply(&out, NULL);
    }
}

/*------------------------------------------------------------ what is near */

static bool same(const struct gap_found *a, const struct gap_found *b)
{
    return memcmp(a->address, b->address, 6) == 0
        && (a->transport == GAP_CLASSIC) == (b->transport == GAP_CLASSIC);
}

/* A device heard: its place, a new one taking the oldest's when full. */
static struct heard *place_for(const struct gap_found *f)
{
    struct heard *oldest = NULL;
    unsigned i;

    for (i = 0; i < DEVICES_KEPT; i++) {
        if (bt.heard[i].used && same(&bt.heard[i].found, f)) {
            return &bt.heard[i];
        }
    }

    for (i = 0; i < DEVICES_KEPT; i++) {
        if (!bt.heard[i].used) {
            return &bt.heard[i];
        }

        if (oldest == NULL || bt.heard[i].heard < oldest->heard) {
            oldest = &bt.heard[i];
        }
    }

    return oldest;
}

/* What it said this time, over what it said before: a name, a class or an
 * appearance once said is kept until said otherwise. */
static void heard(void *ctx, const struct gap_found *f)
{
    struct heard *h = place_for(f);
    struct gap_found *k = &h->found;

    (void)ctx;

    if (!h->used || !same(k, f)) {
        memset(h, 0, sizeof(*h));
        *k = *f;
        h->used = true;
    } else {
        k->transport = f->transport;
        k->connectable = k->connectable || f->connectable;
        k->hid = k->hid || f->hid;

        if (f->has_rssi) {
            k->rssi = f->rssi;
            k->has_rssi = true;
        }
        if (f->cod != 0) {
            k->cod = f->cod;
        }
        if (f->has_appearance) {
            k->appearance = f->appearance;
            k->has_appearance = true;
        }
        if (f->name[0] != '\0' && (f->name_complete || !k->name_complete)) {
            memcpy(k->name, f->name, sizeof(k->name));
            k->name_complete = f->name_complete;
        }
    }

    h->heard = kosmos_ticks();
}

/* The next Classic device with no name, asked for it; false when none. */
static bool ask_a_name(void)
{
    unsigned i;

    for (i = 0; i < DEVICES_KEPT; i++) {
        struct heard *h = &bt.heard[i];
        uint8_t p[10];

        if (!h->used || h->name_asked || h->found.transport != GAP_CLASSIC
            || h->found.name[0] != '\0') {
            continue;
        }

        /* Its address, Page_Scan_Repetition_Mode R1 - what every
         * inquiry result here has said - a reserved byte, no clock offset
         * (7.1.19). */
        memcpy(p, h->found.address, 6);
        p[6] = 1;
        p[7] = 0;
        p[8] = p[9] = 0;
        h->name_asked = true;

        if (enqueue(CMD_REMOTE_NAME, p, 10)) {
            bt.naming = true;
            return true;
        }
    }

    return false;
}

static void inquire(void)
{
    /* The General Inquiry Access Code, 9E8B33, least significant first;
     * the length; no limit on responses (7.1.1). */
    static const uint8_t p[5] = { 0x33, 0x8B, 0x9E, INQUIRY_LENGTH, 0 };

    if (enqueue(CMD_INQUIRY, p, 5)) {
        bt.inquiring = true;
    }
}

static void scan_start(void)
{
    /* Active scanning, so a device's scan response - where many keep
     * their name - is asked for; every 60 ms for 30 of them; a public
     * address of its own; every advertiser (7.8.10). */
    static const uint8_t parameters[7] = { 1, 0x60, 0x00, 0x30, 0x00, 0, 0 };
    /* On, and each advertiser said once rather than every time (7.8.11). */
    static const uint8_t on[2] = { 1, 1 };

    bt.scanning = true;

    if (can_le()) {
        (void)enqueue(CMD_LE_SCAN_PARAMETERS, parameters, 7);
        (void)enqueue(CMD_LE_SCAN_ENABLE, on, 2);
    }

    if (can_classic() && !bt.inquiring && !bt.naming) {
        inquire();
    }

    pump();
}

static void scan_stop(void)
{
    static const uint8_t off[2] = { 0, 0 };

    if (!bt.scanning) {
        return;
    }

    bt.scanning = false;

    if (can_le()) {
        (void)enqueue(CMD_LE_SCAN_ENABLE, off, 2);
    }

    if (bt.inquiring) {
        (void)enqueue(CMD_INQUIRY_CANCEL, 0, 0);
    }

    pump();
}

/* An inquiry over: names asked for, one at a time, then another inquiry
 * while the lease lasts. */
static void after_inquiry(void)
{
    bt.inquiring = false;

    if (ask_a_name()) {
        return;
    }

    if (bt.scanning && can_classic()) {
        inquire();
    }
}

/*------------------------------------------------------------ the answers */

/* A setup command answered: read, and the setup goes on or ends. */
static void setup_answered(uint16_t opcode, const struct hci_answer *a,
                           struct say_line *line)
{
    bool ok = a->complete && a->status == 0;

    if (ok) {
        switch (opcode) {
        case HCI_READ_LOCAL_VERSION:
            ok = hci_decode_version(a, &bt.version);
            break;
        case HCI_READ_BD_ADDR:
            ok = hci_decode_address(a, bt.address);
            break;
        case HCI_READ_LOCAL_FEATURES:
            ok = hci_decode_features(a, bt.features);
            break;
        case HCI_READ_BUFFER_SIZE:
            ok = hci_decode_buffers(a, &bt.buffers);
            break;
        default:
            break;
        }
    }

    if (!ok) {
        say_text(line, "bluetooth: the adapter answered ");
        say_hex(line, opcode, 4);
        say_text(line, " with status ");
        say_dec(line, a->status);
        say_text(line, "; Kosmos won't use it");
        say_send(console, line);
        bt.failed = true;
        forget_commands();
        return;
    }

    if (opcode == HCI_READ_BUFFER_SIZE) {
        bt.ready = true;
        classic_start(&bt.classic, bt.buffers.acl_length,
                      bt.buffers.acl_packets);
        say_adapter(line);

        /* Asked of the keeper, not waited for: page scan goes on now, and
         * is set again once the keys are here (`keeper_collect`). */
        if (!bt.keys_loaded && !bt.keys_asking) {
            keys_ask();
        }
        configure();

        /* LE's own buffers, or none: then it shares these (4.1.1). */
        if (can_le()) {
            (void)enqueue(HCI_LE_READ_BUFFER_SIZE, 0, 0);
        }
    }
}

/* LE started, once its buffers are known: its generator seeded from the
 * machine's entropy, and a kept device waited for unless Bluetooth is
 * off. */
static void le_begin(uint16_t length, uint8_t packets, struct say_line *line)
{
    struct classic_out out;
    uint8_t seed[32];

    if (kosmos_entropy(seed, sizeof seed) != (long)sizeof seed) {
        say_text(line, "bluetooth: no entropy for LE pairing; not using LE");
        say_send(console, line);
        return;
    }
    le_start(&bt.le, bt.address, length, packets, &bt.classic, seed);
    memset(seed, 0, sizeof seed);

    classic_out_clear(&out);
    if (!bt.off) {
        le_setup(&bt.le, &out);
    }
    apply(&out, line);
}

/* Any other command answered: said if refused, and what it changes. */
static void answered(uint16_t opcode, const struct hci_answer *a,
                     struct say_line *line)
{
    bool ok = a->status == 0;

    switch (opcode) {
    case HCI_RESET:
    case HCI_READ_LOCAL_VERSION:
    case HCI_READ_BD_ADDR:
    case HCI_READ_LOCAL_FEATURES:
    case HCI_READ_BUFFER_SIZE:
        setup_answered(opcode, a, line);
        return;

    case CMD_INQUIRY:
        if (!ok) {
            bt.inquiring = false;
        }
        break;

    case CMD_REMOTE_NAME:
        if (!ok) {
            bt.naming = false;
            after_inquiry();
        }
        break;

    case HCI_LE_READ_BUFFER_SIZE:
        if (ok && a->complete && a->ret_length >= 3u) {
            le_begin((uint16_t)(a->ret[0] | a->ret[1] << 8), a->ret[2], line);
        }
        break;

    default:
        {
            struct classic_out out;

            classic_out_clear(&out);
            if (le_answered(&bt.le, a, &out)
                || classic_answered(&bt.classic, a, &out)) {
                apply(&out, line);
            }
        }
        break;
    }

    if (!ok) {
        say_text(line, "bluetooth: the adapter refused ");
        say_hex(line, opcode, 4);
        say_text(line, " (status ");
        say_dec(line, a->status);
        say_text(line, ")");
        say_send(console, line);
    }
}

/* One whole event from `up`. */
static void take(const struct hci_event *e, struct say_line *line)
{
    struct hci_answer a;
    uint8_t address[6];
    char name[GAP_NAME_BYTES];
    uint8_t status;

    bt.events++;

    if (bt.intel) {
        struct intelfw_out out;

        if (hci_decode_answer(e, &a)) {
            if (bt.outstanding && a.opcode == bt.sent_opcode) {
                bt.outstanding = false;
                if (intelfw_answered(&bt.ifw, &a, now_ms(), &out)) {
                    intel_apply(&out, line);
                }
            } else {
                bt.unasked++;
            }
            return;
        }

        if (intelfw_event(&bt.ifw, e, now_ms(), &out)) {
            intel_apply(&out, line);
            return;
        }
    }

    if (hci_decode_answer(e, &a)) {
        if (bt.outstanding && a.opcode == bt.sent_opcode) {
            bt.outstanding = false;
            answered(a.opcode, &a, line);
        } else {
            bt.unasked++;
        }
        return;
    }

    if (gap_decode_inquiry(e, heard, NULL) != 0
        || gap_decode_advertising(e, heard, NULL) != 0) {
        return;
    }

    if (gap_decode_inquiry_complete(e, &status)) {
        after_inquiry();
        return;
    }

    if (e->code == HCI_EVENT_REMOTE_NAME) {
        if (gap_decode_remote_name(e, address, name)) {
            struct gap_found f;

            memset(&f, 0, sizeof(f));
            memcpy(f.address, address, 6);
            f.transport = GAP_CLASSIC;
            memcpy(f.name, name, sizeof(f.name));
            f.name_complete = true;
            heard(NULL, &f);
        }

        bt.naming = false;
        after_inquiry();
        return;
    }

    {
        struct classic_out out;

        classic_out_clear(&out);
        if (le_event(&bt.le, e, &out) || classic_event(&bt.classic, e, &out)) {
            apply(&out, line);
            return;
        }
    }

    bt.unasked++;
}

/* Everything in `up`, read: events, and ACL data for Classic's links. */
static void drain(struct say_line *line)
{
    uint32_t read = bt.ring->up_read;
    uint32_t write = hci_ring_acquire(&bt.ring->up_write);

    while (read != write) {
        const uint8_t *slot = hci_ring_up(bt.ring, read);
        uint32_t length = bt.ring->up_length[read % HCI_RING_SLOTS];
        struct hci_event e;

        if (hci_ring_length_ok(length) && slot[0] == HCI_PACKET_EVENT
            && hci_decode_event(slot + 1, length - 1u, &e)) {
            take(&e, line);
        } else if (hci_ring_length_ok(length) && slot[0] == HCI_PACKET_ACL
                   && bt.ready) {
            struct classic_out out;

            classic_out_clear(&out);
            if (!le_acl(&bt.le, slot + 1, length - 1u, &out)) {
                classic_acl(&bt.classic, slot + 1, length - 1u, &out);
            }
            apply(&out, line);
        }

        read++;
        hci_ring_publish(&bt.ring->up_read, read);
    }

    pump();
    pump_acl();
}

/*------------------------------------------------------ /Devices/bluetooth */

_Static_assert((int)BT_PAIR_FAILED == (int)CLASSIC_PAIR_FAILED
               && (int)BT_PAIR_PASSKEY == (int)CLASSIC_PAIR_PASSKEY
               && (int)BT_PAIR_DONE == (int)CLASSIC_PAIR_DONE
               && (int)BT_WHY_NO_ROOM == (int)CLASSIC_WHY_NO_ROOM
               && (int)BT_WHY_PASSKEY == (int)CLASSIC_WHY_PASSKEY,
               "btproto.h numbers a pairing as classic.h does");

/* The order a LIST gives: nearest first, those that gave no RSSI last. */
static int nearness(const struct heard *h)
{
    return h->found.has_rssi ? h->found.rssi : -1000;
}

static void fill_device(struct bt_device *d, const struct heard *h,
                        unsigned long now)
{
    const struct gap_found *f = &h->found;

    memset(d, 0, sizeof(*d));
    memcpy(d->address, f->address, 6);
    d->transport = f->transport;
    d->kind = (uint8_t)gap_kind(f);
    d->rssi = f->has_rssi ? f->rssi : 127;
    d->appearance = f->has_appearance ? f->appearance : 0;
    d->cod = f->cod;
    d->heard_ms = (uint32_t)counter_ms(now - h->heard);
    if (f->transport == GAP_CLASSIC) {
        const struct classic_link *k = classic_link_to(&bt.classic,
                                                       f->address);

        d->flags = (uint8_t)((classic_paired(&bt.classic, f->address)
                              ? BT_DEVICE_PAIRED : 0u)
                             | (k != NULL ? BT_DEVICE_CONNECTED : 0u)
                             | (k != NULL && k->hid_up ? BT_DEVICE_TYPING
                                                       : 0u));
    } else {
        const struct le_link *k = le_link_to(&bt.le, f->address);

        d->flags = (uint8_t)((le_key_for(&bt.le, f->address) != NULL
                              ? BT_DEVICE_PAIRED : 0u)
                             | (k != NULL ? BT_DEVICE_CONNECTED : 0u)
                             | (k != NULL && k->hid_up ? BT_DEVICE_TYPING
                                                       : 0u));
    }
    gap_copy_name(d->name, sizeof(d->name), (const uint8_t *)f->name,
                  (unsigned)strlen(f->name));
}

/* A paired device not heard lately: what was kept beside its key. */
static void fill_paired(struct bt_device *d, const uint8_t address[6])
{
    const struct classic_link *k = classic_link_to(&bt.classic, address);
    const struct le_key *key = le_key_for(&bt.le, address);
    const struct le_link *e = le_link_to(&bt.le, address);
    bool up = k != NULL || e != NULL;
    bool typing = (k != NULL && k->hid_up) || (e != NULL && e->hid_up);
    int at = named_at(address, false);

    memset(d, 0, sizeof(*d));
    memcpy(d->address, address, 6);
    d->transport = key == NULL ? GAP_CLASSIC
                 : key->type & LE_KEY_RANDOM ? GAP_LE_RANDOM : GAP_LE_PUBLIC;
    d->kind = at >= 0 ? bt.named[at].kind : 0;
    d->rssi = 127;
    d->heard_ms = BT_NEVER_HEARD;
    d->flags = (uint8_t)(BT_DEVICE_PAIRED
                         | (up ? BT_DEVICE_CONNECTED : 0u)
                         | (typing ? BT_DEVICE_TYPING : 0u));
    if (at >= 0) {
        memcpy(d->name, bt.named[at].name, sizeof(d->name) - 1);
    }
}

static void fill_list(struct bt_reply *rep, uint32_t first)
{
    const struct heard *order[DEVICES_KEPT];
    unsigned long now = kosmos_ticks();
    unsigned n = 0, i, j;

    for (i = 0; i < DEVICES_KEPT; i++) {
        if (bt.heard[i].used) {
            order[n++] = &bt.heard[i];
        }
    }

    /* Sixty-four at most: an insertion sort is the whole of it. */
    for (i = 1; i < n; i++) {
        const struct heard *h = order[i];

        for (j = i; j > 0 && nearness(order[j - 1]) < nearness(h); j--) {
            order[j] = order[j - 1];
        }
        order[j] = h;
    }

    /* Then every paired device not heard: My devices names it from what
     * was kept beside its key. */
    {
        const uint8_t *quiet[CLASSIC_KEYS_KEPT + LE_KEYS_KEPT];
        unsigned q = 0;

        for (i = 0; i < CLASSIC_KEYS_KEPT; i++) {
            if (bt.classic.keys[i].used && heard_classic(bt.classic.keys[i].address) == NULL) {
                quiet[q++] = bt.classic.keys[i].address;
            }
        }
        for (i = 0; i < LE_KEYS_KEPT; i++) {
            if (bt.le.keys[i].used && heard_on(bt.le.keys[i].address, true) == NULL) {
                quiet[q++] = bt.le.keys[i].address;
            }
        }

        rep->devices = n + q;
        rep->first = first;

        for (i = first; i < n + q && rep->count < BT_LIST_PAGE; i++) {
            if (i < n) {
                fill_device(&rep->list[rep->count++], order[i], now);
            } else {
                fill_paired(&rep->list[rep->count++], quiet[i - n]);
            }
        }
    }
}

static void fill_state(struct bt_reply *rep)
{
    const char *maker;
    unsigned i;

    rep->present = bt.present && bt.ready ? 1u : 0u;
    rep->bus = (uint8_t)bt.about.bus;
    rep->port = bt.about.port;
    rep->scanning = bt.scanning ? 1u : 0u;
    rep->devices = 0;

    for (i = 0; i < DEVICES_KEPT; i++) {
        rep->devices += bt.heard[i].used ? 1u : 0u;
    }

    /* Where a pairing is, for the app's passkey sheet (B5, B7). */
    {
        const struct classic_pair *p = pairing_shown();

        memcpy(rep->pair_address, p->address, 6);
        rep->pairing = p->state;
        rep->pair_why = p->why;
        rep->pair_status = p->status;
        rep->passkey = p->passkey;
        rep->typed = p->typed;
    }
    rep->off = bt.off ? 1u : 0u;
    rep->paired = 0;

    for (i = 0; i < CLASSIC_KEYS_KEPT; i++) {
        rep->paired += bt.classic.keys[i].used ? 1u : 0u;
    }
    for (i = 0; i < LE_KEYS_KEPT; i++) {
        rep->paired += bt.le.keys[i].used ? 1u : 0u;
    }

    if (!rep->present) {
        return;
    }

    rep->flags = (uint8_t)((can_classic() ? BT_CAN_CLASSIC : 0u)
                         | (can_le() ? BT_CAN_LE : 0u)
                         | (hci_feature(bt.features, HCI_FEATURE_SSP)
                            ? BT_CAN_SSP : 0u));
    rep->version = bt.version.hci_version;
    rep->manufacturer = bt.version.manufacturer;
    rep->acl_length = bt.buffers.acl_length;
    rep->acl_packets = bt.buffers.acl_packets;
    memcpy(rep->address, bt.address, 6);

    maker = hci_manufacturer_name(bt.version.manufacturer);
    if (maker != NULL) {
        gap_copy_name(rep->maker, sizeof(rep->maker), (const uint8_t *)maker,
                      (unsigned)strlen(maker));
    }
}

/* Whether a pairing is under way, on either. */
static bool pairing_busy(void)
{
    const struct classic_pair *p[2] = { &bt.classic.pair, &bt.le.pair };
    unsigned i;

    for (i = 0; i < 2; i++) {
        if (p[i]->state != CLASSIC_PAIR_NONE && p[i]->state != CLASSIC_PAIR_DONE
            && p[i]->state != CLASSIC_PAIR_FAILED) {
            return true;
        }
    }
    return false;
}

/* One request on `/Devices/bluetooth`, answered from what is kept. */
static void serve(const struct message *msg, uint64_t sender)
{
    static struct bt_reply rep;
    struct bt_request req;
    struct message out;

    memset(&rep, 0, sizeof(rep));
    memset(&req, 0, sizeof(req));

    if (msg->length >= sizeof(req)) {
        memcpy(&req, msg->data, sizeof(req));
    } else {
        req.op = 0;
    }

    fill_state(&rep);

    switch (req.op) {
    case BT_OP_STATE:
        break;

    case BT_OP_SCAN:
        if (!bt.present) {
            rep.error = BT_ERR_NONE;
        } else if (!bt.ready) {
            rep.error = BT_ERR_NOT_READY;
        } else if (bt.off) {
            rep.error = BT_ERR_OFF;
        } else {
            unsigned long ms = req.arg < BT_SCAN_MOST ? req.arg : BT_SCAN_MOST;
            unsigned long until = kosmos_ticks()
                                + (unsigned long)((uint64_t)ms * counter_hz
                                                  / 1000u);

            if (!bt.scanning) {
                bt.scan_until = until;
                scan_start();
            } else if ((long)(until - bt.scan_until) > 0) {
                bt.scan_until = until;
            }
            rep.scanning = 1;
        }
        break;

    case BT_OP_STOP:
        scan_stop();
        rep.scanning = 0;
        break;

    case BT_OP_LIST:
        fill_list(&rep, req.arg);
        break;

    /* Pair with a device: on LE when it was heard only there, on Classic
     * otherwise. Begun, and answered at once; where it has got to is in
     * every reply's pairing fields after. */
    case BT_OP_PAIR: {
        const struct heard *le = heard_on(req.address, true);
        bool on_le = le != NULL && heard_classic(req.address) == NULL;

        if (!bt.present) {
            rep.error = BT_ERR_NONE;
        } else if (!bt.ready
                   || (on_le ? !bt.le.started
                             : !can_classic()
                               || !hci_feature(bt.features, HCI_FEATURE_SSP))) {
            rep.error = BT_ERR_NOT_READY;
        } else if (bt.off) {
            rep.error = BT_ERR_OFF;
        } else if (pairing_busy()) {
            rep.error = BT_ERR_BUSY;
        } else {
            struct classic_out out;
            struct say_line line;

            classic_out_clear(&out);
            say_begin(&line);
            bt.pair_le = on_le;
            if (on_le) {
                bt.le_pair_since = kosmos_ticks();
                (void)le_pair(&bt.le, req.address,
                              le->found.transport == GAP_LE_RANDOM, &out);
            } else {
                (void)classic_pair(&bt.classic, req.address, &out);
            }
            apply(&out, &line);
            fill_state(&rep);
        }
        break;
    }

    case BT_OP_FORGET: {
        struct classic_out out;
        struct say_line line;
        char text[18];

        classic_out_clear(&out);
        say_begin(&line);

        bool on_classic = classic_forget(&bt.classic, req.address, &out);
        bool on_le = le_forget(&bt.le, req.address, &out);

        if (!on_classic && !on_le) {
            rep.error = BT_ERR_UNKNOWN;
        } else {
            address_text(text, req.address);
            say_text(&line, "bluetooth: ");
            say_text(&line, text);
            say_text(&line, " forgotten");
            say_send(console, &line);
            apply(&out, &line);
            key_forget(req.address, &line);
            {
                int at = named_at(req.address, false);

                if (at >= 0) {
                    memset(&bt.named[at], 0, sizeof(bt.named[at]));
                }
            }
        }
        fill_state(&rep);
        break;
    }

    case BT_OP_POWER: {
        struct classic_out out;
        struct say_line line;
        bool off = req.arg == 0;

        say_begin(&line);
        classic_out_clear(&out);

        if (off != bt.off) {
            bt.off = off;
            if (off) {
                scan_stop();
            }
            if (bt.ready && can_classic() && hci_feature(bt.features, HCI_FEATURE_SSP)) {
                if (off) {
                    classic_quiet(&bt.classic, &out);
                } else {
                    classic_setup(&out);
                }
            }
            if (bt.le.started) {
                if (off) {
                    le_quiet(&bt.le, &out);
                } else {
                    le_setup(&bt.le, &out);
                }
            }
            apply(&out, &line);
            say_text(&line, off ? "bluetooth: turned off; every link ended"
                                : "bluetooth: turned on");
            say_send(console, &line);
        }
        fill_state(&rep);
        break;
    }

    case BT_OP_DISCONNECT: {
        struct classic_out out;
        struct say_line line;

        say_begin(&line);
        classic_out_clear(&out);

        if (!classic_disconnect(&bt.classic, req.address, &out)
            && !le_disconnect(&bt.le, req.address, &out)) {
            rep.error = BT_ERR_UNKNOWN;
        } else {
            apply(&out, &line);
        }
        fill_state(&rep);
        break;
    }

    default:
        rep.error = BT_ERR_REQUEST;
        break;
    }

    memset(&out, 0, sizeof(out));
    out.tag = msg->tag;
    out.length = sizeof(rep);
    memcpy(out.data, &rep, sizeof(rep));
    (void)kosmos_reply(sender, &out);
}

/*---------------------------------------------------------------- the loop */

/* Until the next thing this must do by itself: a command's deadline, or
 * the end of a lease. 0 is "until something comes". */
static unsigned long next_wait(void)
{
    unsigned long now = kosmos_ticks(), wait = 0;

    if (bt.outstanding) {
        unsigned long passed = counter_ms(now - bt.sent_counter);

        wait = passed >= ANSWER_MS ? 1u : ticks_for(ANSWER_MS - passed);
    }

    /* Intel's waits for the bootloader, looked at ten times a second. */
    if (bt.intel && (wait == 0 || ticks_for(100) < wait)) {
        wait = ticks_for(100) != 0 ? ticks_for(100) : 1u;
    }

    if (bt.scanning) {
        unsigned long left = (long)(bt.scan_until - now) > 0
                           ? ticks_for(counter_ms(bt.scan_until - now)) : 1u;

        if (left == 0) {
            left = 1;
        }
        if (wait == 0 || left < wait) {
            wait = left;
        }
    }

    if (bt.le.pair.state == CLASSIC_PAIR_CONNECTING) {
        unsigned long passed = counter_ms(now - bt.le_pair_since);
        unsigned long left = passed >= LE_CONNECT_MS
                             ? 1u : ticks_for(LE_CONNECT_MS - passed);

        if (left == 0) {
            left = 1;
        }
        if (wait == 0 || left < wait) {
            wait = left;
        }
    }

    /* The keeper looked at often while it has a question, and a locked
     * keyring asked again in a few seconds. */
    if (keeper.running && (bt.keys_asking || bt.keeps_out > 0)) {
        unsigned long left = ticks_for(KEEPER_LOOK_MS);

        if (left == 0) {
            left = 1;
        }
        if (wait == 0 || left < wait) {
            wait = left;
        }
    } else if (bt.ready && !bt.keys_loaded && keeper.running) {
        unsigned long left = ticks_for(KEYS_RETRY_MS);

        if (wait == 0 || left < wait) {
            wait = left;
        }
    }

    return wait;
}

/* What is due: a command given up on, a lease run out. */
static void due(struct say_line *line)
{
    unsigned long now = kosmos_ticks();

    if (bt.outstanding && counter_ms(now - bt.sent_counter) >= ANSWER_MS) {
        say_text(line, "bluetooth: the adapter did not answer ");
        say_hex(line, bt.sent_opcode, 4);
        say_text(line, " in two seconds");
        say_text(line, bt.ready ? "" : "; Kosmos won't use it");
        say_send(console, line);

        bt.outstanding = false;

        if (bt.intel) {
            struct hci_reply rep;

            bt.intel = false;
            (void)ask_value(HCI_OP_BOOTLOADER, 0, -1, &rep);
        }

        if (!bt.ready) {
            bt.failed = true;
            forget_commands();
        } else if (bt.sent_opcode == CMD_INQUIRY) {
            bt.inquiring = false;
        } else if (bt.sent_opcode == CMD_REMOTE_NAME) {
            bt.naming = false;
        }
        pump();
    }

    if (bt.intel) {
        struct intelfw_out out;

        intelfw_tick(&bt.ifw, now_ms(), &out);
        if (out.say[0] != '\0' || out.command || out.bootloader >= 0) {
            intel_apply(&out, line);
        }
    }

    if (bt.scanning && (long)(now - bt.scan_until) >= 0) {
        scan_stop();
    }

    /* An LE device being paired that never advertised: given up. */
    if (bt.le.pair.state == CLASSIC_PAIR_CONNECTING
        && counter_ms(now - bt.le_pair_since) >= LE_CONNECT_MS) {
        struct classic_out out;

        classic_out_clear(&out);
        le_give_up(&bt.le, &out);
        apply(&out, line);
    }

    /* What the keeper answered; a keyring that was locked, asked again. */
    keeper_collect(line);

    if (bt.ready && !bt.keys_loaded && !bt.keys_asking && keeper.running
        && counter_ms(now - bt.keys_tried) >= KEYS_RETRY_MS) {
        keys_ask();
    }
}

void bluetooth_server(long console_cap, long endpoint, long transport_cap,
                      long keyring_cap)
{
    struct sysinfo info = { 0 };
    struct say_line line;

    console = console_cap;
    transport = transport_cap;
    keyring = keyring_cap;
    say_begin(&line);

    /* The keeper, only where there is a keyring to ask. */
    keeper.running = keyring >= 0 && kosmos_thread_start(keeper_main, 0) >= 0;
    if (keyring >= 0 && !keeper.running) {
        say_text(&line, "bluetooth: couldn't start the keeper; pairings last "
                        "until Kosmos stops");
        say_send(console, &line);
    }

    if (kosmos_sysinfo(&info) == 0) {
        tick_hz = info.tick_hz != 0 ? info.tick_hz : tick_hz;
        counter_hz = info.counter_hz != 0 ? (unsigned long)info.counter_hz
                                          : counter_hz;
    }

    if (attach(&line)) {
        begin(&bt.about, &line);
    }

    if (!bt.attached) {
        return;
    }

    for (;;) {
        struct message msg;
        uint64_t sender = 0;
        long got = kosmos_receive(endpoint, &msg, &sender, 0, next_wait());

        if (got == 0) {
            kosmos_cap_refuse(&msg);
        }

        if (got == 0 && msg.tag == KOSMOS_PULSE_TAG) {
            struct kosmos_pulse p;

            memcpy(&p, msg.data, sizeof(p));

            if (p.code == HCI_PULSE_ADAPTER
                && !(bt.present && p.value == bt.generation)) {
                struct hci_reply rep;

                /* Asked about, for its bus and port. */
                memset(&rep, 0, sizeof(rep));
                if (ask(HCI_OP_ABOUT, -1, &rep) && rep.present) {
                    begin(&rep, &line);
                }
            } else if (p.code == HCI_PULSE_MORE) {
                drain(&line);
            } else if (p.code == HCI_PULSE_GONE && bt.present
                       && p.value == bt.generation) {
                say_text(&line, "bluetooth: the adapter left");
                say_send(console, &line);
                memset(&bt.version, 0, sizeof(bt.version));
                memset(bt.heard, 0, sizeof(bt.heard));
                bt.present = bt.ready = bt.intel = false;
                bt.scanning = bt.inquiring = bt.naming = false;
                forget_commands();
                classic_reset(&bt.classic);
            }
        } else if (got == 0) {
            serve(&msg, sender);
        }

        due(&line);
    }
}

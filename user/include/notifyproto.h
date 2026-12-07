/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_NOTIFYPROTO_H
#define KOSMOS_NOTIFYPROTO_H

#include <stdint.h>

/*
 * What you may ask the notification server, at `/Notifications`
 * (`roadmap.md`, *Notifications*; the drawing is `docs/notifications.html`).
 *
 * A ledger. An application posts - a render finished, a stick arrived - and
 * the server keeps it, numbered, with **who sent it said by the kernel**
 * rather than by the post: `SYS_SENDER` names the process the message came
 * from, and the file it runs is said once, before its first line, so a
 * program cannot post as another. Whatever shows notifications - the
 * Deskbar's banners and its history - asks what came after the last number
 * it saw, one at a time, and applies the person's rules (Do Not Disturb, an
 * application turned off) itself: the server has no namespace to read a
 * setting from, and keeps everything it is told.
 *
 * **One notification a reply**, because one is about 800 bytes and a
 * message is 2048: `next` answers the oldest kept after a number, and a
 * reader walks the history by asking again with the number it got. They
 * are rare - somebody's render, a stick - so a walk of two hundred is two
 * hundred round trips of a few microseconds, and nothing recurs on a clock.
 *
 * **`at_counter` is the counter**, `kosmos_ticks`, when the post arrived -
 * not a date, since the server has no clock to read one from. A reader
 * turns it into a time with the counter's frequency from `/Devices/cpu`, in
 * one function (`notify.lua`'s `when`), as `CLAUDE.md`'s two clocks ask of
 * every number that crosses a boundary.
 */

#define NOTIFY_OP_POST     1u   /* title, body, open, flags -> id */
#define NOTIFY_OP_NEXT     2u   /* the oldest kept with an id after `id` */
#define NOTIFY_OP_REMOVE   3u   /* one, by id */
#define NOTIFY_OP_CLEAR    4u   /* every one */
#define NOTIFY_OP_KEEP     5u   /* keep at most `count`; 0: as many as it can */
#define NOTIFY_OP_UPDATE   6u   /* `id`'s words, actions and progress replaced */

#define NOTIFY_OK              0u
#define NOTIFY_ERR_BAD_OP      1u
#define NOTIFY_ERR_NO_TITLE    2u   /* a post says something, or is refused */
#define NOTIFY_ERR_NO_SENDER   3u   /* the kernel could not say who posted */
#define NOTIFY_ERR_NO_MEMORY   4u   /* no room for the history to grow */
#define NOTIFY_ERR_GONE        5u   /* update: no such one kept */
#define NOTIFY_ERR_NOT_YOURS   6u   /* update: another process posted it */

/* A post that stays until it is closed - a program that stopped, a timer -
 * rather than a banner that goes by itself. */
#define NOTIFY_ALERT       1u

/* **A notification that is something under way** (`docs/updating.md`):
 * the request's `count` is how far, in thousandths, and the entry carries
 * it back in `progress`. It stays while it is under way, and its poster
 * changes it in place with `NOTIFY_OP_UPDATE` - the words, the actions,
 * the bar - and removes it when it is over. */
#define NOTIFY_PROGRESS    2u

/* **Shown under Do Not Disturb as well**: something a person has to act
 * on before what they asked for will work - an update that failed, so an
 * application will not open (`docs/updating.md`, question 4). */
#define NOTIFY_URGENT      4u

#define NOTIFY_FLAGS       (NOTIFY_ALERT | NOTIFY_PROGRESS | NOTIFY_URGENT)

#define NOTIFY_TITLE_MAX   64u
#define NOTIFY_BODY_MAX   256u
#define NOTIFY_OPEN_MAX   128u
#define NOTIFY_NAME_MAX    16u
#define NOTIFY_FROM_MAX   128u
#define NOTIFY_LABEL_MAX   16u
#define NOTIFY_START_MAX   48u
#define NOTIFY_UNDER_MAX   32u
#define NOTIFY_ACTIONS      2u

/*
 * **A button on a banner** (`docs/updating.md`, question 6): its word, and
 * what a press on it starts - a program by its name and its words, as at
 * the prompt (`systemapps`, `packages updates`), launched by the window
 * manager. Two at most, the first drawn as the one to press; an empty
 * label is no button. `open`, the press on the card itself, stays a path
 * opened as Tracker would open it.
 */
struct notify_action {
    char     label[NOTIFY_LABEL_MAX];
    char     start[NOTIFY_START_MAX];
};

struct notify_request {
    uint32_t op;
    uint32_t flags;                     /* post: NOTIFY_ALERT */
    uint32_t id;                        /* next: after it; remove, update: it */
    uint32_t count;                     /* keep; post, update: progress in 1/1000 */
    char     title[NOTIFY_TITLE_MAX];
    char     body[NOTIFY_BODY_MAX];     /* a line feed starts a new line */
    char     open[NOTIFY_OPEN_MAX];     /* what a press opens: a path */
    struct notify_action act[NOTIFY_ACTIONS];
    char     under[2][NOTIFY_UNDER_MAX];/* under a bar: its left, its right */
};

struct notify_entry {
    uint32_t id;                        /* from 1, never reused */
    uint32_t flags;
    uint64_t at_counter;                /* kosmos_ticks when it arrived */
    uint32_t sender;                    /* the process that posted */
    uint32_t progress;                  /* NOTIFY_PROGRESS: 0 to 1000 */
    char     name[NOTIFY_NAME_MAX];     /* what that process called itself */
    char     from[NOTIFY_FROM_MAX];     /* the file it runs; empty: built in */
    char     title[NOTIFY_TITLE_MAX];
    char     body[NOTIFY_BODY_MAX];
    char     open[NOTIFY_OPEN_MAX];
    struct notify_action act[NOTIFY_ACTIONS];
    char     under[2][NOTIFY_UNDER_MAX];
};

struct notify_reply {
    uint32_t error;
    uint32_t count;                     /* next: 1 with `entry`, 0 none */
    uint32_t newest;                    /* the last id given, kept or not */
    uint32_t held;                      /* how many are kept */
    struct notify_entry entry;          /* post: the id given, in entry.id */
};

_Static_assert(sizeof(struct notify_action) == 64, "an action is a label and a start");
_Static_assert(sizeof(struct notify_request) == 656,
               "the notify request is four words, three texts, two actions "
               "and the words under a bar, and notify.lua packs it as "
               "\"<I4I4I4I4c64c256c128c16c48c16c48c32c32\"");
_Static_assert(sizeof(struct notify_entry) == 808,
               "a notification is notify.lua's ENTRY");
_Static_assert(sizeof(struct notify_reply) == 824,
               "the notify reply is four words and an entry");
_Static_assert(sizeof(struct notify_reply) <= 2048,
               "a notify reply must fit in one message");

/*
 * **The numbering, kept past the server** (`docs/restart.md`, step 4). init
 * makes one page and hands it to the notification server as its third
 * capability, holding it while the server comes and goes. The server writes
 * the number its next post gets, and the person's `keep`, before it answers
 * any request that changed them; one started again numbers on from there,
 * so the Deskbar - which asks for what came after the last number it saw -
 * shows the next banner. The history is not kept: it is lost, and said so.
 */
#define NOTIFY_KEPT_MAGIC  0x4b544f4eu      /* `NOTK` */

struct notify_kept {                        /* 16 bytes, in one page */
    uint32_t magic;
    uint32_t next_id;                       /* the one the next post gets */
    uint32_t keep;                          /* the person's; 0 is the ceiling */
    uint32_t pad;
};

_Static_assert(sizeof(struct notify_kept) == 16, "the notify page's shape is 16 bytes");

#endif /* KOSMOS_NOTIFYPROTO_H */

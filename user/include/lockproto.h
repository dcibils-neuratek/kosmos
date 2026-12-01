/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_LOCKPROTO_H
#define KOSMOS_LOCKPROTO_H

#include <stdint.h>

/*
 * What the keyring is asked about the login password (`docs/login.md`, *The
 * doors*; step L2, keyring.md's K9). Two doors, each an endpoint of the
 * keyring's handed to the programs init's rules name:
 *
 *   - **`lock`**, to the window manager alone: the state, UNLOCK, SET,
 *     CHANGE, REMOVE, FORGOT and MEASURE;
 *   - **`login`**, to `telnetd` and `vncd`: the state, and CHECK - which
 *     answers yes or no and **unseals nothing**: the network can confirm
 *     who someone is, but it cannot open the keyring.
 *
 * **Nothing on the desktop waits for the hash.** UNLOCK, SET, CHANGE,
 * REMOVE, FORGOT and MEASURE are answered at once - "taken", or why not -
 * and the hash runs on the keyring's worker thread. When it is done the
 * keyring pulses the endpoint the window manager handed it with the request
 * (`docs/pulses.md`): code `LOCK_PULSE_DONE`, the value the number of checks
 * finished. The window manager then asks STATE, which says the verdict at
 * once. **CHECK is held instead**: the reply comes when the hash is done, so
 * `telnetd`'s and `vncd`'s connection waits and nothing else does.
 *
 * **The password is never stored.** It seals the keyring's key, through
 * Argon2id, in `/Keyring/lock` (`keyfile.h`), and a wrong password and a
 * damaged file give the one answer: the seal does not hold.
 *
 * **Wrong tries are counted here, in the keyring**, so a caller that
 * restarts does not reset them: one count for the keyboard, one for each
 * network address, and one for the network as a whole, which never share.
 * Three free, then 5 s, 15 s, 30 s, a minute, and five minutes from then on;
 * never an erase (D10).
 */

#define LOCK_OP_STATE    1u  /* both: how it stands - and, on `lock`, the verdict */
#define LOCK_OP_UNLOCK   2u  /* lock: `secret`; taken, then a pulse */
#define LOCK_OP_SET      3u  /* lock: `fresh` and `hint`, on a machine with no password;
                              * with `name` and `full`, the first person too (D16) */
#define LOCK_OP_CHANGE   4u  /* lock: `secret` the password now, `fresh` and `hint` the new */
#define LOCK_OP_REMOVE   5u  /* lock: `secret`; the machine key goes back on the disk */
#define LOCK_OP_FORGOT   6u  /* lock: `fresh` and `hint`; the keyring set aside, an empty one
                              * sealed under them - only in a boot whose line says
                              * `opt/kosmos/lock=forgot`, and only while sealed */
#define LOCK_OP_MEASURE  7u  /* lock: what a check costs here; `check_ms` once pulsed */
#define LOCK_OP_CHECK    8u  /* login: `secret` from `from_ipv4`; held until it is known */
#define LOCK_OP_AT_BOOT  9u  /* lock: `secret`, and `flags` LOCK_FLAG_AT_BOOT on or off:
                              * the one person signed in at boot without the password (D18) */

/* `lock_request.flags`. */
#define LOCK_FLAG_AT_BOOT  0x1u  /* SET and AT_BOOT: sign the person in at boot (D18) */

/* How the machine stands. */
#define LOCK_NONE        0u  /* no password: the machine as it was before the lock */
#define LOCK_SEALED      1u  /* a password, and the keyring not yet opened by it */
#define LOCK_OPEN        2u  /* a password, and the keyring open */

/* What the last check said, on `lock`. */
#define LOCK_VERDICT_NONE      0u
#define LOCK_VERDICT_CHECKING  1u
#define LOCK_VERDICT_RIGHT     2u  /* and what was asked is done */
#define LOCK_VERDICT_WRONG     3u
#define LOCK_VERDICT_FAILED    4u  /* the password was right, or not asked, and it could
                                    * not be done: no memory for the hash, or the disk
                                    * refused; nothing changed */

/* Errors are numbers; the sentence is the window manager's to compose. */
#define LOCK_ERR_BAD_OP        1u
#define LOCK_ERR_NOT_THIS_DOOR 2u
#define LOCK_ERR_NO_PASSWORD   3u  /* asked of a machine that has none */
#define LOCK_ERR_HAS_PASSWORD  4u  /* SET on a machine that has one */
#define LOCK_ERR_WAIT          5u  /* too many wrong tries: `wait_seconds` more */
#define LOCK_ERR_BUSY          6u  /* a hash is running; asked again after its pulse */
#define LOCK_ERR_TOO_LONG      7u  /* a password over LOCK_SECRET_MAX, a hint over LOCK_HINT_MAX */
#define LOCK_ERR_TOO_SHORT     8u  /* a new password under LOCK_SECRET_LEAST characters */
#define LOCK_ERR_NO_DISK       9u  /* nothing can be kept, so no password can be set */
#define LOCK_ERR_NOT_FORGOT   10u  /* FORGOT without the boot word, or with the keyring open */
#define LOCK_ERR_WRONG        11u  /* CHECK: not the password */
#define LOCK_ERR_BAD_NAME     12u  /* SET: a user name that is not lower-case letters,
                                    * digits and '-', or a full name with a control
                                    * character */
#define LOCK_ERR_NO_PERSON    13u  /* AT_BOOT on a machine with no person, or with more
                                    * than one: it is for one person's own machine */

#define LOCK_SECRET_MAX   128u  /* bytes of UTF-8 */
#define LOCK_SECRET_LEAST   4u  /* characters a new one has at least; past that, what
                                 * makes a good one is said by the sheet, not enforced */
#define LOCK_HINT_MAX     120u  /* bytes of UTF-8, kept in the clear */
#define LOCK_NAME_MAX      64u  /* bytes of UTF-8: a name typed at the lock, or a full name */
#define LOCK_PICTURE_MAX   32u  /* a picture's name: "planet", "cat" (D17) */

/* The code of the pulse that says a hash is done. */
#define LOCK_PULSE_DONE  0x4c4f434bu    /* "LOCK" */

/*
 * A request. `secret` is the password being checked - UNLOCK, CHANGE's old
 * one, REMOVE, CHECK; `fresh` the one being set - SET, CHANGE, FORGOT. Each
 * is zeroed in the keyring's buffers once it has been hashed. A capability
 * travelling with a `lock` request is the endpoint to pulse; the last one
 * handed is kept.
 *
 * **`name`** (D16): on UNLOCK, the name typed at the lock - the person's
 * full name or user name, in any case; on SET, the user name to make the
 * first person with, and `full` their full name. On a machine with a person,
 * an UNLOCK whose name is not theirs is answered as a wrong password, after
 * the same hash, so neither the verdict nor the time says which was wrong.
 *
 * **`flags`** (D18): LOCK_FLAG_AT_BOOT on SET signs the first person in at
 * boot from then on; on AT_BOOT, with the password, it turns that on, and
 * without the flag off. On, the keyring's key is kept beside the lock on the
 * disk, as it is on a machine with no password - so the keyring opens at
 * boot with nothing typed, and whoever holds the disk can read it. Super+L,
 * the idle lock and the network still ask the password.
 *
 * **`picture`** (D17): on SET, the name of the picture the person chose on
 * the sheet - one of `tools/avatars.py`'s, `a-z` and '-' only - or empty.
 */
struct lock_request {
    uint32_t op;
    uint32_t from_ipv4;         /* CHECK: the address, for its own count */
    uint32_t secret_bytes;
    uint32_t fresh_bytes;
    uint32_t hint_bytes;
    uint32_t name_bytes;
    uint32_t full_bytes;
    uint32_t flags;             /* LOCK_FLAG_*: SET and AT_BOOT */
    uint8_t  secret[LOCK_SECRET_MAX];
    uint8_t  fresh[LOCK_SECRET_MAX];
    char     hint[LOCK_HINT_MAX];
    char     name[LOCK_NAME_MAX];
    char     full[LOCK_NAME_MAX];
    char     picture[LOCK_PICTURE_MAX];
};

/*
 * A reply. `hint` is said on `lock` alone, and only after three wrong
 * tries at the keyboard; `wait_seconds` is the wait before the next try at
 * this door - the keyboard's, or the address's or the network's, whichever
 * is longer. `picture` is the person's picture's name, NUL-padded, when
 * `named` - what the lock shows above its fields (D17).
 */
struct lock_reply {
    uint32_t error;             /* LOCK_ERR_*, 0 when it was done or taken */
    uint32_t state;             /* LOCK_NONE, LOCK_SEALED, LOCK_OPEN */
    uint32_t verdict;           /* LOCK_VERDICT_*, of the last check on `lock` */
    uint32_t checks;            /* checks finished: the pulse's value */
    uint32_t wait_seconds;
    uint32_t tries;             /* wrong tries in a row, at this door */
    uint32_t passes;            /* the lock file's Argon2id parameters */
    uint32_t memory_kib;
    uint32_t check_ms;          /* the last MEASURE: a check's cost here, 0 before one */
    uint32_t forgot;            /* 1: this boot's line says lock=forgot */
    uint32_t hint_bytes;
    uint32_t named;             /* 1: the machine has a person, so the lock asks a name */
    uint32_t at_boot;           /* 1: that person is signed in at boot (D18) */
    uint32_t reserved;          /* 0 */
    char     hint[LOCK_HINT_MAX];
    char     picture[LOCK_PICTURE_MAX];
    char     name[LOCK_NAME_MAX];   /* the person's user name, NUL-padded: the lock
                                       fills its field in, there being one person */
};

/*
 * **What the keyring's other doors answer while it is sealed** - `smb`,
 * `mail`, `sharing`, `vpn` and `manage` (`keyproto.h`). A request on any
 * of them before the password has been typed is `KEY_ERR_LOCKED`; a GET
 * whose `entry.flags` has `KEY_WAIT_OPEN` is held instead, and answered
 * when the keyring opens - smbfs's at-start sign-ins, "a held reply, never
 * a blocked server" (keyring.md K9). Here because the lock is what made
 * them; `keyproto.h`'s errors end at 7.
 */
#define KEY_ERR_LOCKED    8u
#define KEY_WAIT_OPEN     0x0100u

_Static_assert(sizeof(struct lock_request) == 568, "lock_request has no padding");
_Static_assert(sizeof(struct lock_reply) == 272, "lock_reply has no padding");
_Static_assert(sizeof(struct lock_request) <= 2048, "a request fits in one message");

#endif /* KOSMOS_LOCKPROTO_H */

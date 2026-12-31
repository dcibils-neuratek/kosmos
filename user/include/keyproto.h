/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_KEYPROTO_H
#define KOSMOS_KEYPROTO_H

#include <stdint.h>

/*
 * What the keyring is asked, and what it keeps (`docs/keyring.md`,
 * *`keyproto.h`, a declared shape*; step K2).
 *
 * **The keyring decides by door, never by name.** Each door is an endpoint
 * of its own, handed to one process: `smb` to smbfs, which may list, get,
 * put and forget entries of kind SMB and no other; `manage` to Passwords,
 * which sees every entry without its secret, forgets and edits any, and
 * may `REVEAL` one - the Show button, Diego's decision 5. An operation a
 * door does not allow is `KEY_ERR_NOT_THIS_DOOR`, and a kind it does not
 * see answers as though nothing were kept.
 *
 * **The secret is the password itself**, sealed (decision 4: "i need to know
 * the password at some point"). smbfs is handed it at a sign-in, works out
 * the NT hash, and keeps that only while connected, as it does today.
 *
 * **One entry a reply**, walked by asking for the one after the last id -
 * `notifyproto.h`'s way, for the same reason: they are rare.
 */

#define KEY_OP_LIST     1u  /* the entry after `id`, of the kinds this door sees */
#define KEY_OP_GET      2u  /* a kind's own door: the secret kept for (service, account) */
#define KEY_OP_PUT      3u  /* a kind's own door: a secret for (service, account), new or replacing;
                               * none: the entry there kept, its shares and title changed */
#define KEY_OP_FORGET   4u  /* by id: manage, any; a kind's own door, its own kind */
#define KEY_OP_EDIT     5u  /* manage: a title, notes, the at-start switch */
#define KEY_OP_STATE    6u  /* manage: how many, and how the file opened */
#define KEY_OP_REVEAL   7u  /* manage: the secret of `id`, for Show */

#define KEY_KIND_SMB    1u  /* a share's password */
#define KEY_KIND_WIFI   2u  /* a network Wi-Fi joined, through the `wifi` door -
                             * the Network window's and the Deskbar's
                             * (`docs/wifi.md` W9a): service the network's
                             * name, account its security ("WPA2", or "open"
                             * with no secret), KEY_AT_START its "Join when
                             * Kosmos starts" */
#define KEY_KIND_WEB    3u  /* later */
#define KEY_KIND_MAIL   4u  /* a mail account's password, through the `mail` door */
#define KEY_KIND_SHARING 5u /* this machine's own account, the one a visitor signs
                             * in to smbd with: its NT hash, never the password
                             * (`docs/sharing.md` N12c) */
#define KEY_KIND_VPN    6u  /* a WireGuard interface's private key, through the
                             * `vpn` door, wgd's (`docs/vpn.md` V4) */
#define KEY_KIND_BLUETOOTH 7u /* a paired device's link key, 16 bytes, through
                               * the `bluetooth` door, the Bluetooth stack's
                               * (`docs/bluetooth.md` B7) */

#define KEY_KIND_SSH    8u  /* a password for signing in to another machine by
                             * SSH, through the `sshclient` door, Remote
                             * Terminal's (`docs/sshclient.md` T4): service
                             * "ssh://address:port", account the user */
#define KEY_KIND_SSH_ID 9u  /* this computer's own Ed25519 key, its 32-byte seed:
                             * made by the keyring the first time it is asked
                             * for and never handed out - the `sshclient` door
                             * has it sign (`sshkeyproto.h`, SSHID_*), and
                             * `manage` lists and forgets it but never REVEALs
                             * it (`docs/transfer.md` T2) */
#define KEY_KIND_IRC   10u  /* an IRC account's password, for SASL, through the
                             * `irc` door, Chat's (`docs/irc.md` C2): service
                             * "irc://host:port", account the account's name */

#define KEY_KIND_MODEL 11u  /* a language model service's API key, through the
                             * `models` door, Xavier's (`docs/xavierclient.md`
                             * L3): service "model://anthropic", account "API key" */

/* The last kind: what the file's reader holds an entry to (`keyfile.c`). A
 * kind added above moves this, or every keyring holding one is set aside at
 * the next boot as "not a keyring this reads" - which is what KEY_KIND_SHARING
 * did on the M700, 11 October 2026, before this existed. */
#define KEY_KIND_LAST    KEY_KIND_MODEL

#define KEY_AT_START    1u  /* smb: connect its shares when Kosmos starts;
                             * wifi: join it when Kosmos starts (W9b) */

#define KEY_SERVICE_MAX 128u    /* "smb://192.168.1.38:445", as smbfs spells it */
#define KEY_ACCOUNT_MAX  64u
#define KEY_TITLE_MAX    64u
#define KEY_NOTES_MAX   256u
#define KEY_SHARES_MAX  128u    /* smb: "Projects\0Music\0" */
#define KEY_SECRET_MAX  128u    /* a Wi-Fi key is 63; a password, whatever it is */
#define KEY_NAME_MAX     16u

/* What LIST answers: never the secret. Every time is seconds from `time()`,
 * named `_unix` (`CLAUDE.md`, *Two clocks*). */
struct key_entry {
    uint32_t id;                /* from 1, never reused */
    uint16_t kind, flags;       /* KEY_KIND_*, KEY_AT_START */
    uint64_t created_unix, modified_unix, used_unix;
    uint32_t uses;
    uint32_t used_by;           /* the process, as SYS_SENDER said */
    char     used_by_name[KEY_NAME_MAX];
    char     service[KEY_SERVICE_MAX];
    char     account[KEY_ACCOUNT_MAX];
    char     title[KEY_TITLE_MAX];
    char     notes[KEY_NOTES_MAX];
    char     shares[KEY_SHARES_MAX];
};

/* A request: `entry` carries what the operation names - `id`, or `kind`,
 * `service` and `account`, or the fields to set - and `secret` is read for
 * PUT alone. */
struct key_request {
    uint32_t op;
    uint32_t secret_bytes;
    struct key_entry entry;
    uint8_t  secret[KEY_SECRET_MAX];
};

/* How the keyring's file opened, for STATE. */
#define KEY_FILE_NEW        0u  /* there was none: an empty keyring */
#define KEY_FILE_OPENED     1u
#define KEY_FILE_SET_ASIDE  2u  /* it did not open; kept aside, an empty one begun */
#define KEY_FILE_NO_DISK    3u  /* no disk to keep it on: nothing kept, nothing can be */

/* A reply: `entry` for LIST, GET and REVEAL; `secret` for GET and REVEAL
 * alone; for STATE, `count` and `file`. */
struct key_reply {
    uint32_t error;             /* KEY_ERR_*, 0 when it was done */
    uint32_t secret_bytes;
    uint32_t count;
    uint32_t file;              /* KEY_FILE_* */
    struct key_entry entry;
    uint8_t  secret[KEY_SECRET_MAX];
};

/*
 * **A long secret: the same operations in a shape of their own**
 * (`docs/mailrework.md` R6). A refresh token is a secret like a password,
 * and Microsoft's are longer than `KEY_SECRET_MAX` - near a kilobyte, and
 * not promised to stay there - so a door may keep one of up to
 * `KEY_LONG_SECRET_MAX` bytes by sending GET, PUT or REVEAL in these
 * structs instead of the ones above. The keyring tells the two apart by a
 * message's length, as the `sshclient` door tells its key's requests from
 * its passwords'.
 *
 * **The shapes above do not change**, so smbfs, wgd, the Bluetooth stack
 * and every program built against them speak as before. A secret kept long
 * is refused to them rather than cut: a GET or REVEAL in the short shape
 * of an entry holding more than `KEY_SECRET_MAX` bytes is
 * `KEY_ERR_TOO_LONG`, and says to ask again in the long one.
 *
 * Narrower than `key_request` on purpose: what a GET or a PUT names - the
 * kind is the door's, never the caller's - and none of LIST's dates, so a
 * secret of a kilobyte and a half and its names fit one message both ways.
 */
#define KEY_LONG_SECRET_MAX 1536u

struct key_long_request {
    uint32_t op;                /* KEY_OP_GET, _PUT or _REVEAL; any other is BAD_OP */
    uint32_t secret_bytes;      /* PUT: 1 to KEY_LONG_SECRET_MAX */
    uint32_t id;                /* REVEAL: which entry */
    uint16_t flags;             /* PUT: KEY_AT_START */
    uint16_t reserved;          /* 0 */
    char     service[KEY_SERVICE_MAX];
    char     account[KEY_ACCOUNT_MAX];
    char     title[KEY_TITLE_MAX];   /* PUT: empty keeps the one there */
    uint8_t  secret[KEY_LONG_SECRET_MAX];
};

struct key_long_reply {
    uint32_t error;             /* KEY_ERR_*, 0 when it was done */
    uint32_t secret_bytes;      /* GET, REVEAL */
    uint32_t id;                /* the entry it was: GET, PUT, REVEAL */
    uint32_t file;              /* KEY_FILE_* */
    uint8_t  secret[KEY_LONG_SECRET_MAX];
};

/* Errors are numbers; the sentence is Passwords' to compose. */
#define KEY_ERR_BAD_OP        1u
#define KEY_ERR_NOT_THIS_DOOR 2u    /* an operation, or a kind, this door is not for */
#define KEY_ERR_NONE          3u    /* nothing kept for that */
#define KEY_ERR_FULL          4u
#define KEY_ERR_DISK          5u    /* the file could not be written; nothing changed */
#define KEY_ERR_SEALED        6u    /* the file did not open */
#define KEY_ERR_TOO_LONG      7u    /* a secret over the shape's most: KEY_SECRET_MAX,
                                     * or KEY_LONG_SECRET_MAX in the long one */

_Static_assert(sizeof(struct key_entry) == 696, "key_entry has no padding");
_Static_assert(sizeof(struct key_request) == 832, "key_request has no padding");
_Static_assert(sizeof(struct key_reply) == 840, "key_reply has no padding");
_Static_assert(sizeof(struct key_reply) <= 2048, "a reply fits in one message");
_Static_assert(sizeof(struct key_long_request) == 1808, "key_long_request has no padding");
_Static_assert(sizeof(struct key_long_reply) == 1552, "key_long_reply has no padding");
_Static_assert(sizeof(struct key_long_request) <= 2048, "a long request fits in one message");
_Static_assert(sizeof(struct key_long_request) != sizeof(struct key_request),
               "a different length tells the two shapes apart");

#endif /* KOSMOS_KEYPROTO_H */

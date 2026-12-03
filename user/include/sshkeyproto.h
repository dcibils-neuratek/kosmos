/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SSHKEYPROTO_H
#define KOSMOS_SSHKEYPROTO_H

#include <stdint.h>

/*
 * What the keyring is asked on its `ssh` door (`docs/ssh.md`, *The keyring*;
 * step S3): this machine's SSH host key, and the keys let in.
 *
 * **The host key never leaves the keyring.** It is an Ed25519 seed in
 * `/Keyring/ssh-host-key`, made on the first ask, and what comes out is its
 * public half and its signatures - of exactly 32 bytes, an exchange hash,
 * since nothing else in SSH is signed with a host key. It is kept **outside
 * the password's seal** (decision 4), so a machine answers SSH from its
 * first second: `/Keyring` is reached through diskfs's second door, which
 * only the keyring holds, and whoever has the disk can read it, as with
 * OpenSSH's `/etc/ssh`.
 *
 * **The keys let in** are Ed25519 public keys, each with a name, in
 * `/Keyring/ssh-keys` - public, so beside the seal too, and a sealed machine
 * still lets its keys in. ALLOWED says whether one is among them; LIST walks
 * them by index; ADD and REMOVE change them.
 *
 * The door is `sshd`'s, `ssh-keys`'s and the window manager's (the Lock
 * page and the Servers window, S6) - `ssh_grant` in init.
 */

#define SSHKEY_OP_HOST     1u  /* the host key's public half; made on the first ask */
#define SSHKEY_OP_SIGN     2u  /* the host key's signature of `data`, 32 bytes */
#define SSHKEY_OP_ALLOWED  3u  /* whether `key` is let in for the user name in `name`:
                               * `count` 1 or 0, and the key's own name back */
#define SSHKEY_OP_LIST     4u  /* the key at `index`, its name, and `count` of them */
#define SSHKEY_OP_ADD      5u  /* `key` let in as `name`; a key already in is renamed */
#define SSHKEY_OP_REMOVE   6u  /* `key` no longer let in */
#define SSHKEY_OP_REKEY    7u  /* a new host key made, the old one gone; the new
                               * public half in `key` (the Servers window's
                               * *Make a new key*, `docs/servers-rework.html`) */
#define SSHKEY_OP_USED     8u  /* `key` has just signed somebody in: its `used`
                               * date kept. `sshd`'s kit says so after the
                               * signature, never on a key merely offered */

#define SSHKEY_NAME_MAX   64u

struct sshkey_request {
    uint32_t op;
    uint32_t index;                 /* LIST */
    uint8_t  key[32];               /* ALLOWED, ADD, REMOVE */
    char     name[SSHKEY_NAME_MAX]; /* ADD, NUL ended */
    uint8_t  data[32];              /* SIGN */
};

struct sshkey_reply {
    uint32_t error;                 /* SSHKEY_ERR_*, 0 when it was done */
    uint32_t count;                 /* LIST: how many; ALLOWED: 1 or 0 */
    uint8_t  key[32];               /* HOST: the public half; LIST: the key */
    char     name[SSHKEY_NAME_MAX]; /* LIST, ALLOWED */
    uint8_t  sig[64];               /* SIGN */
    uint64_t added;                 /* LIST: when it was let in, seconds since 1970;
                                     * 0 for a key let in before dates were kept */
    uint64_t used;                  /* LIST: when it last signed somebody in; 0: never */
};

#define SSHKEY_ERR_BAD_OP   1u
#define SSHKEY_ERR_NO_DISK  2u      /* nowhere to keep a key */
#define SSHKEY_ERR_NONE     3u      /* LIST past the end, REMOVE of a key not in */
#define SSHKEY_ERR_DISK     4u      /* it could not be written; nothing changed */

_Static_assert(sizeof(struct sshkey_request) == 136, "sshkey_request has no padding");
_Static_assert(sizeof(struct sshkey_reply) == 184, "sshkey_reply has no padding");

/*
 * **This computer's key, on the `sshclient` door** (`docs/sshclient.md` T4,
 * `docs/transfer.md` T2): the key Kosmos signs in to other machines with -
 * one Ed25519 key, `KEY_KIND_SSH_ID` in the sealed keyring, made on the
 * first ask. **The keyring is the agent**, as PuTTY's Pageant is: what
 * comes out is the public half and signatures, and the seed never leaves.
 * Unlike the host key above it is inside the password's seal, since it is
 * a power over other machines: a sealed keyring answers SSHID_ERR_LOCKED.
 *
 * The same door speaks `keyproto.h` for the passwords Remote Terminal keeps,
 * `KEY_KIND_SSH`: a request is one or the other by its size and its first
 * word, which for these is at least SSHID_OP_FIRST.
 *
 * SIGN is over what RFC 4252 7 says a `publickey` sign-in signs: the
 * session id, the user, the service, the key - 32 to 512 bytes. The keyring
 * does not read it: a signature over anything else would be a signature a
 * server never asks for.
 */
#define SSHID_OP_FIRST   0x100u
#define SSHID_OP_PUBLIC  0x101u    /* the public half; made if there is none */
#define SSHID_OP_SIGN    0x102u    /* the signature of `data`, `bytes` long */

#define SSHID_DATA_MAX   512u

struct sshid_request {
    uint32_t op;
    uint32_t bytes;                 /* SIGN: how much of `data` */
    uint8_t  data[SSHID_DATA_MAX];
};

struct sshid_reply {
    uint32_t error;                 /* SSHID_ERR_*, 0 when it was done */
    uint32_t made;                  /* PUBLIC: 1 when the key was made by this ask */
    uint8_t  key[32];               /* PUBLIC, SIGN: the public half */
    uint8_t  sig[64];               /* SIGN */
};

#define SSHID_ERR_BAD_OP  1u
#define SSHID_ERR_LOCKED  2u        /* sealed until the password is typed */
#define SSHID_ERR_NO_DISK 3u        /* nowhere to keep a key, so none is made */
#define SSHID_ERR_DISK    4u        /* it could not be written; nothing changed */

_Static_assert(sizeof(struct sshid_request) == 520, "sshid_request has no padding");
_Static_assert(sizeof(struct sshid_reply) == 104, "sshid_reply has no padding");

#endif /* KOSMOS_SSHKEYPROTO_H */

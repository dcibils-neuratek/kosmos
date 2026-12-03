/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_KEYFILE_H
#define KOSMOS_KEYFILE_H

#include <stddef.h>
#include <stdint.h>

#include "keyproto.h"
#include "lockproto.h"

/*
 * The keyring's file, sealed whole (`docs/keyring.md`, *Where the secrets
 * live*; step K2). Pure functions over bytes: no disk, no process, no
 * clock - the keyring server reads and writes the file, and this says what
 * is in it. Compiled on the Mac as `kfs.c` is, and held there by
 * `tools/test_keyfile.c`.
 */

#define KEYFILE_KEY_BYTES    32u    /* AES-256 */
#define KEYFILE_NONCE_BYTES  12u
#define KEYFILE_TAG_BYTES    16u
#define KEYFILE_VERSION       1u    /* every secret at most KEY_SECRET_MAX */
#define KEYFILE_VERSION_LONG  2u    /* a record room for KEY_LONG_SECRET_MAX */
#define KEYFILE_PLACE_FILE    0u    /* the key in /Keyring/machine-key */
#define KEYFILE_PLACE_PASSWORD 2u   /* the key sealed under the password, in /Keyring/lock
                                     * (`docs/login.md`, L2); 1 is K8's, the firmware's */

/*
 * One entry: what LIST shows, and the secret, room for a long one
 * (`keyproto.h`, `KEY_LONG_SECRET_MAX`).
 *
 * **In the file, a record is one of two sizes**, and the version says which.
 * Version 1's is this struct's first `KEYFILE_RECORD_V1_BYTES` - the entry,
 * the two words and 128 bytes of secret - which is every record there was
 * before a refresh token needed more. Version 2's is the whole struct. A
 * keyring is written as version 1 while every secret in it fits, so a
 * machine that never keeps a long one keeps a file every build before this
 * one reads; the first long secret makes it version 2.
 */
struct key_record {
    struct key_entry entry;
    uint32_t secret_bytes;
    uint32_t reserved;          /* 0 */
    uint8_t  secret[KEY_LONG_SECRET_MAX];
};

#define KEYFILE_RECORD_V1_BYTES  (sizeof(struct key_entry) + 8u + KEY_SECRET_MAX)

/* What the file is before the records: the header - all of it the sealing's
 * associated data - then, sealed, how many and the next id. */
#define KEYFILE_HEADER_BYTES   44u  /* magic 8, version 4, place 4, key id 16, nonce 12 */
#define KEYFILE_COUNTS_BYTES    8u  /* count 4, next id 4 */

/* What opening answers. Every one but OK has zeroed what it was handed to
 * fill, and the plaintext it decrypted. */
#define KEYFILE_OK          0
#define KEYFILE_NOT_OURS   -1   /* not a keyring file, or not this version */
#define KEYFILE_OTHER_KEY  -2   /* sealed by another key than this one */
#define KEYFILE_ALTERED    -3   /* the tag does not hold: changed, or damaged */
#define KEYFILE_MALFORMED  -4   /* it opened, and what is inside is not entries */
#define KEYFILE_TOO_SMALL  -5   /* the caller's room is not enough */

/* The bytes a version 1 file of `count` entries takes: every secret short. */
size_t keyfile_bytes(size_t count);

/* The bytes `keyfile_seal` will write for these records: version 1's
 * size, or version 2's when a secret is longer than KEY_SECRET_MAX. */
size_t keyfile_bytes_for(const struct key_record *records, size_t count);

/* How many entries a version 1 file of `bytes` holds, or -1 if none is
 * that size. */
long keyfile_count(size_t bytes);

/* How many entries `file`, `bytes` long, holds, read from its header's
 * version and its size; -1 when it is not a keyring this reads. Read before
 * opening, to size what `keyfile_open` fills. */
long keyfile_holds(const uint8_t *file, size_t bytes);

/* Which key this is, as the header says it: 16 bytes of a SHA-256 over a
 * label and the key - names the key, gives nothing of it. */
void keyfile_key_id(const uint8_t key[KEYFILE_KEY_BYTES], uint8_t id[16]);

/* Seal `count` entries into `out`, which has `room` bytes; the nonce must be
 * new for every write - the keyring draws it from the generator. Answers the
 * file's size, or KEYFILE_TOO_SMALL. `keyfile_seal` says the key is in the
 * machine-key file; `keyfile_seal_at` says where it is, KEYFILE_PLACE_*. */
long keyfile_seal(const uint8_t key[KEYFILE_KEY_BYTES],
                  const uint8_t nonce[KEYFILE_NONCE_BYTES],
                  const struct key_record *records, size_t count,
                  uint32_t next_id, uint8_t *out, size_t room);
long keyfile_seal_at(const uint8_t key[KEYFILE_KEY_BYTES],
                     const uint8_t nonce[KEYFILE_NONCE_BYTES],
                     const struct key_record *records, size_t count,
                     uint32_t next_id, uint32_t place, uint8_t *out, size_t room);

/* Where a file says its key is - KEYFILE_PLACE_FILE or _PASSWORD - read from
 * the header alone, which is in the clear; -1 when it is not a keyring this
 * reads. The header is the seal's associated data, so a place changed on
 * the disk is refused when the file is opened. */
long keyfile_place(const uint8_t *file, size_t bytes);

/* Open `file`, `bytes` long, into `records` - room for `room` of them - and
 * say how many and the next id. Decrypts in place, so `file` is the
 * caller's to throw away after; on any failure, `records` and `file`'s
 * sealed part are zeroed. */
int keyfile_open(const uint8_t key[KEYFILE_KEY_BYTES], uint8_t *file, size_t bytes,
                 struct key_record *records, size_t room,
                 size_t *count, uint32_t *next_id);

_Static_assert(sizeof(struct key_record) == 2240, "key_record has no padding");
_Static_assert(KEYFILE_RECORD_V1_BYTES == 832, "version 1's record is the one there always was");

/*
 * **The lock file** (`docs/login.md`, *How the keyring opens*), at
 * `/Keyring/lock`: the keyring file's key, sealed under a key Argon2id makes
 * from the password. Rewritten whole, as the keyring is, so a power cut
 * leaves the old one or the new one.
 *
 *   "KOSLOCK1"     8   magic
 *   version        4   1
 *   kdf            4   1, Argon2id
 *   memory_kib     4   65536
 *   passes         4   measured when it is set, at least 2
 *   lanes          4   1
 *   salt          16   random, new at every set or change
 *   set_at         8   seconds, the epoch clock
 *   hint_bytes     2   0 to LOCK_HINT_MAX
 *   hint           n   UTF-8, in the clear
 *   nonce         12   random, new at every write
 *   sealed key    32   AES-256-CCM
 *   tag           16
 *
 * **Everything before the nonce is the seal's associated data**, so a
 * changed parameter, salt or hint is refused as surely as a wrong password.
 * **And a wrong password and a damaged file give the one answer** - the tag
 * does not hold - so nothing about the password is kept but this.
 */
#define LOCKFILE_VERSION        1u
#define LOCKFILE_KDF_ARGON2ID   1u
#define LOCKFILE_SALT_BYTES    16u
#define LOCKFILE_FIXED_BYTES  114u  /* all of it but the hint */
#define LOCKFILE_MOST        (LOCKFILE_FIXED_BYTES + LOCK_HINT_MAX)

struct lockfile {
    uint32_t kdf;               /* LOCKFILE_KDF_* */
    uint32_t memory_kib, passes, lanes;
    uint8_t  salt[LOCKFILE_SALT_BYTES];
    uint64_t set_unix;
    uint32_t hint_bytes;
    char     hint[LOCK_HINT_MAX];
};

size_t lockfile_bytes(uint32_t hint_bytes);

/* `l` and the file key, sealed under `derived` - what Argon2id made of the
 * password with `l`'s parameters and salt. The file's size, or
 * KEYFILE_TOO_SMALL (also for a hint over LOCK_HINT_MAX). */
long lockfile_seal(const struct lockfile *l, const uint8_t derived[KEYFILE_KEY_BYTES],
                   const uint8_t nonce[KEYFILE_NONCE_BYTES],
                   const uint8_t file_key[KEYFILE_KEY_BYTES], uint8_t *out, size_t room);

/* The header, which is in the clear: what to hash the password with, and
 * the hint. KEYFILE_OK, KEYFILE_NOT_OURS (not a lock file, or not this
 * version), or KEYFILE_MALFORMED (parameters no lock is made with). */
int lockfile_read(const uint8_t *file, size_t bytes, struct lockfile *out);

/* The file key, opened with `derived`: KEYFILE_OK, or KEYFILE_ALTERED - the
 * wrong password, or a changed file, which are one answer - with
 * `file_key` zeroed. `file` is not written. */
int lockfile_open(const uint8_t derived[KEYFILE_KEY_BYTES], const uint8_t *file,
                  size_t bytes, uint8_t file_key[KEYFILE_KEY_BYTES]);

/*
 * **Wrong tries, kept** at `/Keyring/lock.tries`, so a restart does not
 * reset them (`docs/login.md`, *Wrong tries*): the keyboard's count and the
 * moment of its last wrong try, and the network's as a whole. An address's
 * own count is kept in memory only.
 *
 *   "KOSTRIES" 8, version 4, keyboard 4, keyboard_unix 8, network 4,
 *   network_unix 8
 */
#define LOCKTRIES_BYTES  36u

struct locktries {
    uint32_t keyboard;
    uint64_t keyboard_unix;
    uint32_t network;
    uint64_t network_unix;
};

void locktries_put(const struct locktries *t, uint8_t out[LOCKTRIES_BYTES]);
int  locktries_get(const uint8_t *file, size_t bytes, struct locktries *out);

/* The wait after `tries` wrong ones in a row, in seconds (D10): three free,
 * then 5, 15, 30, 60, and 300 from then on. `free_tries` is three for the
 * keyboard and an address, more for the network as a whole. */
uint32_t lock_wait_seconds(uint32_t tries, uint32_t free_tries);

#endif /* KOSMOS_KEYFILE_H */

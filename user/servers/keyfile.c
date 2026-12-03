/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The keyring's file (`docs/keyring.md`; step K2): every entry, sealed
 * whole with AES-256-CCM through the Crypto Kit's one door.
 *
 *   "KOSKEYR1"   8   magic
 *   version      4   1, or 2 when a secret is longer than 128 bytes
 *   key place    4   0: the key is /Keyring/machine-key; 2: it is sealed
 *                    under the password, in /Keyring/lock (`docs/login.md`)
 *   key id      16   which key sealed this, in the clear
 *   nonce       12   random, new at every write
 *   -- sealed --
 *   count        4
 *   next id      4   ids are never reused
 *   records      n   each the entry and its secret: 832 bytes in version
 *                    1, a whole `struct key_record` in version 2
 *   -- --
 *   tag         16
 *
 * **The header is the associated data**, so a changed version, place, key id
 * or nonce is refused as surely as a changed byte of an entry. **Sealed
 * whole, not each secret**: titles and addresses say which servers this
 * machine signs into, and a file sealed whole says nothing but its size.
 *
 * **The key id** lets the keyring tell "another machine's key" from
 * "damaged" - two different sentences for a person, and only the second is
 * worth worrying about. It is a hash of the key under a label of its own,
 * so it says nothing that would help find the key.
 *
 * Integers are little-endian, written byte by byte rather than as a cast
 * struct, so the file is the same from every machine Kosmos runs on. The
 * records are `struct key_record` as they lie, which `keyproto.h`'s and
 * `keyfile.h`'s asserts hold to one layout without padding; every machine
 * Kosmos runs on is little-endian and 64-bit, which `CLAUDE.md` decides.
 *
 * **And the lock** (`docs/login.md`, L2): `/Keyring/lock`, the file key
 * sealed under the password, and `/Keyring/lock.tries`, the wrong tries kept
 * across a restart - `keyfile.h` draws both.
 */

#include <string.h>

#include "crypto.h"
#include "keyfile.h"
#include "../include/bytes.h"

static const char MAGIC[8] = { 'K', 'O', 'S', 'K', 'E', 'Y', 'R', '1' };

/* A record's size in a file of `version`. */
static size_t record_bytes(uint32_t version)
{
    return version == KEYFILE_VERSION_LONG ? sizeof(struct key_record) : KEYFILE_RECORD_V1_BYTES;
}

/* The version these records are written as: 1 while every secret fits it. */
static uint32_t version_for(const struct key_record *records, size_t count)
{
    size_t i;

    for (i = 0; i < count; i++)
        if (records[i].secret_bytes > KEY_SECRET_MAX)
            return KEYFILE_VERSION_LONG;

    return KEYFILE_VERSION;
}

static size_t bytes_at(uint32_t version, size_t count)
{
    return KEYFILE_HEADER_BYTES + KEYFILE_COUNTS_BYTES
         + count * record_bytes(version) + KEYFILE_TAG_BYTES;
}

size_t keyfile_bytes(size_t count)
{
    return bytes_at(KEYFILE_VERSION, count);
}

size_t keyfile_bytes_for(const struct key_record *records, size_t count)
{
    return bytes_at(version_for(records, count), count);
}

static long count_at(uint32_t version, size_t bytes)
{
    size_t fixed = bytes_at(version, 0);

    if (bytes < fixed || (bytes - fixed) % record_bytes(version) != 0)
        return -1;

    return (long)((bytes - fixed) / record_bytes(version));
}

long keyfile_count(size_t bytes)
{
    return count_at(KEYFILE_VERSION, bytes);
}

void keyfile_key_id(const uint8_t key[KEYFILE_KEY_BYTES], uint8_t id[16])
{
    static const char label[] = "Kosmos keyring: which key";
    struct sha256 s;
    uint8_t out[32];

    sha256_init(&s);
    sha256_update(&s, label, sizeof label);
    sha256_update(&s, key, KEYFILE_KEY_BYTES);
    sha256_final(&s, out);
    memcpy(id, out, 16);
}

long keyfile_seal(const uint8_t key[KEYFILE_KEY_BYTES],
                  const uint8_t nonce[KEYFILE_NONCE_BYTES],
                  const struct key_record *records, size_t count,
                  uint32_t next_id, uint8_t *out, size_t room)
{
    return keyfile_seal_at(key, nonce, records, count, next_id, KEYFILE_PLACE_FILE, out, room);
}

/* The two places this reads: K8's firmware variable is not built. */
static int place_known(uint32_t place)
{
    return place == KEYFILE_PLACE_FILE || place == KEYFILE_PLACE_PASSWORD;
}

static int version_known(uint32_t version)
{
    return version == KEYFILE_VERSION || version == KEYFILE_VERSION_LONG;
}

long keyfile_holds(const uint8_t *file, size_t bytes)
{
    if (bytes < KEYFILE_HEADER_BYTES || memcmp(file, MAGIC, 8) != 0
        || !version_known(get_le32(file + 8)))
        return -1;

    return count_at(get_le32(file + 8), bytes);
}

long keyfile_place(const uint8_t *file, size_t bytes)
{
    if (keyfile_holds(file, bytes) < 0 || !place_known(get_le32(file + 12)))
        return -1;

    return (long)get_le32(file + 12);
}

long keyfile_seal_at(const uint8_t key[KEYFILE_KEY_BYTES],
                     const uint8_t nonce[KEYFILE_NONCE_BYTES],
                     const struct key_record *records, size_t count,
                     uint32_t next_id, uint32_t place, uint8_t *out, size_t room)
{
    uint32_t version = version_for(records, count);
    size_t each = record_bytes(version);
    size_t bytes = bytes_at(version, count);
    size_t sealed = KEYFILE_COUNTS_BYTES + count * each;
    uint8_t *body = out + KEYFILE_HEADER_BYTES;
    size_t i;

    if (room < bytes || count > UINT32_MAX || !place_known(place))
        return KEYFILE_TOO_SMALL;

    memcpy(out, MAGIC, 8);
    put_le32(out + 8, version);
    put_le32(out + 12, place);
    keyfile_key_id(key, out + 16);
    memcpy(out + 32, nonce, KEYFILE_NONCE_BYTES);

    put_le32(body, (uint32_t)count);
    put_le32(body + 4, next_id);
    /* A version 1 record is a record's first 832 bytes, which is the
     * secret's first 128: every secret is that short, or this is version 2. */
    for (i = 0; i < count; i++)
        memcpy(body + KEYFILE_COUNTS_BYTES + i * each, &records[i], each);

    if (crypto_aes_ccm_seal(key, KEYFILE_KEY_BYTES, nonce, KEYFILE_NONCE_BYTES,
                            out, KEYFILE_HEADER_BYTES, body, sealed,
                            body + sealed, KEYFILE_TAG_BYTES) != 0) {
        memset(out, 0, bytes);
        return KEYFILE_TOO_SMALL;   /* a size CCM's 12-byte nonce cannot count */
    }

    return (long)bytes;
}

/* Whether a string field ends inside itself. */
static int ended(const char *s, size_t room)
{
    return memchr(s, 0, room) != NULL;
}

/* What is inside, held to what an entry can be: a key that sealed garbage
 * of the right size is not a keyring either. */
static int well_formed(const struct key_record *r, size_t count, uint32_t next_id,
                       uint32_t version)
{
    uint32_t most = version == KEYFILE_VERSION_LONG ? KEY_LONG_SECRET_MAX : KEY_SECRET_MAX;
    size_t i, j;

    for (i = 0; i < count; i++) {
        const struct key_entry *e = &r[i].entry;

        if (e->id == 0 || e->id >= next_id
            || e->kind < KEY_KIND_SMB || e->kind > KEY_KIND_LAST
            || r[i].secret_bytes > most || r[i].reserved != 0
            || !ended(e->used_by_name, sizeof e->used_by_name)
            || !ended(e->service, sizeof e->service)
            || !ended(e->account, sizeof e->account)
            || !ended(e->title, sizeof e->title)
            || !ended(e->notes, sizeof e->notes)
            || !ended(e->shares, sizeof e->shares))
            return 0;

        for (j = 0; j < i; j++)
            if (r[j].entry.id == e->id)
                return 0;
    }

    return 1;
}

int keyfile_open(const uint8_t key[KEYFILE_KEY_BYTES], uint8_t *file, size_t bytes,
                 struct key_record *records, size_t room,
                 size_t *count, uint32_t *next_id)
{
    long holds = keyfile_holds(file, bytes);
    uint32_t version = holds < 0 ? 0 : get_le32(file + 8);
    size_t each = record_bytes(version);
    uint8_t id[16];
    uint8_t *body = file + KEYFILE_HEADER_BYTES;
    size_t sealed, i;
    int answer = KEYFILE_OK;

    *count = 0;
    *next_id = 0;

    if (holds < 0 || !place_known(get_le32(file + 12))) {
        answer = KEYFILE_NOT_OURS;
        goto refused;
    }

    keyfile_key_id(key, id);
    if (memcmp(file + 16, id, 16) != 0) {
        answer = KEYFILE_OTHER_KEY;
        goto refused;
    }

    if ((size_t)holds > room) {
        answer = KEYFILE_TOO_SMALL;
        goto refused;
    }

    sealed = KEYFILE_COUNTS_BYTES + (size_t)holds * each;

    /* The door zeroes `body` itself when the tag does not hold. */
    if (crypto_aes_ccm_open(key, KEYFILE_KEY_BYTES, file + 32, KEYFILE_NONCE_BYTES,
                            file, KEYFILE_HEADER_BYTES, body, sealed,
                            body + sealed, KEYFILE_TAG_BYTES) != 0) {
        answer = KEYFILE_ALTERED;
        goto refused;
    }

    if (get_le32(body) != (uint32_t)holds) {
        answer = KEYFILE_MALFORMED;
        goto refused;
    }

    /* Each into a whole record: a version 1 one's secret room past 128
     * bytes is zeros, as it would be had it been kept long and short. */
    for (i = 0; i < (size_t)holds; i++) {
        memset(&records[i], 0, sizeof records[i]);
        memcpy(&records[i], body + KEYFILE_COUNTS_BYTES + i * each, each);
    }
    *next_id = get_le32(body + 4);
    memset(body, 0, sealed);

    if (!well_formed(records, (size_t)holds, *next_id, version)) {
        answer = KEYFILE_MALFORMED;
        goto refused;
    }

    *count = (size_t)holds;
    return KEYFILE_OK;

refused:
    if (bytes > KEYFILE_HEADER_BYTES)
        memset(body, 0, bytes - KEYFILE_HEADER_BYTES);
    memset(records, 0, room * sizeof(struct key_record));
    *count = 0;
    *next_id = 0;
    return answer;
}

/*
 * ------------------------------------------------------------------------
 * The lock: the file key sealed under the password.
 * ------------------------------------------------------------------------
 */

static const char LOCK_MAGIC[8] = { 'K', 'O', 'S', 'L', 'O', 'C', 'K', '1' };

#define LOCK_AAD(hint)  (LOCKFILE_FIXED_BYTES - KEYFILE_NONCE_BYTES - KEYFILE_KEY_BYTES \
                         - KEYFILE_TAG_BYTES + (hint))

size_t lockfile_bytes(uint32_t hint_bytes)
{
    return LOCKFILE_FIXED_BYTES + hint_bytes;
}

long lockfile_seal(const struct lockfile *l, const uint8_t derived[KEYFILE_KEY_BYTES],
                   const uint8_t nonce[KEYFILE_NONCE_BYTES],
                   const uint8_t file_key[KEYFILE_KEY_BYTES], uint8_t *out, size_t room)
{
    size_t aad, bytes;
    uint8_t *sealed;

    if (l->hint_bytes > LOCK_HINT_MAX || room < lockfile_bytes(l->hint_bytes))
        return KEYFILE_TOO_SMALL;

    aad = LOCK_AAD(l->hint_bytes);
    bytes = lockfile_bytes(l->hint_bytes);

    memcpy(out, LOCK_MAGIC, 8);
    put_le32(out + 8, LOCKFILE_VERSION);
    put_le32(out + 12, l->kdf);
    put_le32(out + 16, l->memory_kib);
    put_le32(out + 20, l->passes);
    put_le32(out + 24, l->lanes);
    memcpy(out + 28, l->salt, LOCKFILE_SALT_BYTES);
    put_le64(out + 44, l->set_unix);
    put_le16(out + 52, (uint16_t)l->hint_bytes);
    if (l->hint_bytes > 0)
        memcpy(out + 54, l->hint, l->hint_bytes);

    memcpy(out + aad, nonce, KEYFILE_NONCE_BYTES);
    sealed = out + aad + KEYFILE_NONCE_BYTES;
    memcpy(sealed, file_key, KEYFILE_KEY_BYTES);

    if (crypto_aes_ccm_seal(derived, KEYFILE_KEY_BYTES, nonce, KEYFILE_NONCE_BYTES,
                            out, aad, sealed, KEYFILE_KEY_BYTES,
                            sealed + KEYFILE_KEY_BYTES, KEYFILE_TAG_BYTES) != 0) {
        memset(out, 0, bytes);
        return KEYFILE_TOO_SMALL;
    }

    return (long)bytes;
}

int lockfile_read(const uint8_t *file, size_t bytes, struct lockfile *out)
{
    uint32_t hint;

    memset(out, 0, sizeof *out);

    if (bytes < LOCKFILE_FIXED_BYTES || memcmp(file, LOCK_MAGIC, 8) != 0
        || get_le32(file + 8) != LOCKFILE_VERSION)
        return KEYFILE_NOT_OURS;

    hint = get_le16(file + 52);
    if (hint > LOCK_HINT_MAX || bytes != lockfile_bytes(hint))
        return KEYFILE_NOT_OURS;

    out->kdf = get_le32(file + 12);
    out->memory_kib = get_le32(file + 16);
    out->passes = get_le32(file + 20);
    out->lanes = get_le32(file + 24);
    memcpy(out->salt, file + 28, LOCKFILE_SALT_BYTES);
    out->set_unix = get_le64(file + 44);
    out->hint_bytes = hint;
    memcpy(out->hint, file + 54, hint);

    /* What a lock is made with, held loosely: a file that asks for more
     * memory or time than any lock would is not one, whoever wrote it. */
    if (out->kdf != LOCKFILE_KDF_ARGON2ID || out->lanes != 1
        || out->memory_kib < 8u || out->memory_kib > (1u << 22)
        || out->passes == 0 || out->passes > (1u << 16)) {
        memset(out, 0, sizeof *out);
        return KEYFILE_MALFORMED;
    }

    return KEYFILE_OK;
}

int lockfile_open(const uint8_t derived[KEYFILE_KEY_BYTES], const uint8_t *file,
                  size_t bytes, uint8_t file_key[KEYFILE_KEY_BYTES])
{
    struct lockfile l;
    size_t aad;

    memset(file_key, 0, KEYFILE_KEY_BYTES);

    if (lockfile_read(file, bytes, &l) != KEYFILE_OK)
        return KEYFILE_ALTERED;

    aad = LOCK_AAD(l.hint_bytes);
    memcpy(file_key, file + aad + KEYFILE_NONCE_BYTES, KEYFILE_KEY_BYTES);

    /* CCM zeroes `file_key` itself when the tag does not hold. */
    if (crypto_aes_ccm_open(derived, KEYFILE_KEY_BYTES, file + aad, KEYFILE_NONCE_BYTES,
                            file, aad, file_key, KEYFILE_KEY_BYTES,
                            file + aad + KEYFILE_NONCE_BYTES + KEYFILE_KEY_BYTES,
                            KEYFILE_TAG_BYTES) != 0) {
        memset(file_key, 0, KEYFILE_KEY_BYTES);
        return KEYFILE_ALTERED;
    }

    return KEYFILE_OK;
}

/*
 * ------------------------------------------------------------------------
 * Wrong tries, kept.
 * ------------------------------------------------------------------------
 */

static const char TRIES_MAGIC[8] = { 'K', 'O', 'S', 'T', 'R', 'I', 'E', 'S' };

void locktries_put(const struct locktries *t, uint8_t out[LOCKTRIES_BYTES])
{
    memcpy(out, TRIES_MAGIC, 8);
    put_le32(out + 8, 1u);
    put_le32(out + 12, t->keyboard);
    put_le64(out + 16, t->keyboard_unix);
    put_le32(out + 24, t->network);
    put_le64(out + 28, t->network_unix);
}

int locktries_get(const uint8_t *file, size_t bytes, struct locktries *out)
{
    memset(out, 0, sizeof *out);

    if (bytes != LOCKTRIES_BYTES || memcmp(file, TRIES_MAGIC, 8) != 0
        || get_le32(file + 8) != 1u)
        return KEYFILE_NOT_OURS;

    out->keyboard = get_le32(file + 12);
    out->keyboard_unix = get_le64(file + 16);
    out->network = get_le32(file + 24);
    out->network_unix = get_le64(file + 28);
    return KEYFILE_OK;
}

uint32_t lock_wait_seconds(uint32_t tries, uint32_t free_tries)
{
    static const uint32_t steps[] = { 5, 15, 30, 60, 300 };
    uint32_t past;

    if (tries < free_tries)
        return 0;

    past = tries - free_tries;
    return steps[past < 4 ? past : 4];
}

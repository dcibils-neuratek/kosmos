/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The Crypto Kit, as Lua sees it: `use("/Kosmos/Kits/crypto")`.
 *
 * **Encryption is C, all of it** - Diego, 29 September: "shouldnt we write
 * all encryption in c ... it should be super fast". A cipher is a loop over
 * bits and bytes, which is the shape `CLAUDE.md` puts in C, and it is the
 * one kind of code where a mistake is silent: so the primitives live in
 * `crypto.c`, each held to its specification's vectors by `test_crypto`,
 * and a program in Lua is handed the operation and never the arithmetic.
 *
 * Four functions so far, each because a program asks for it: `des` for
 * `vncd`'s password check, `random` for whatever needs randomness - VNC's
 * challenge first, TLS next - and `sha256`, for a file checked whole
 * without its bytes becoming a Lua string (sharing's step N3 checks a 64 MB
 * file read from a share with it). The rest of `crypto.c` joins this table
 * when a program needs it, not before.
 *
 * And `secret`, for the login (`docs/login.md`, L1): a password while it is
 * typed, in C bytes that are zeroed, handed to the keyring's `lock` or
 * `login` door without ever being a Lua string.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "argon2.h"
#include "crypto.h"
#include "kosmos.h"
#include "lockproto.h"
#include "secret.h"

/*
 * `crypto.xts_run(pages, open, instructions)`: that many 4 KB pages through
 * AES-256-XTS under a random key, for `cryptobench` to time. Returns the
 * counter ticks they took, and whether the processor's own AES did it.
 */
static int l_xts_run(lua_State *L)
{
    static uint8_t page[2][4096];
    lua_Integer pages = luaL_checkinteger(L, 1), i;
    int open = lua_toboolean(L, 2);
    uint8_t key[CRYPTO_XTS_KEY];
    struct crypto_xts x;
    uint64_t began;

    luaL_argcheck(L, pages > 0 && pages <= 1 << 20, 1, "1 to 1048576 pages");

    if (kosmos_entropy(key, sizeof key) != (long)sizeof key
        || crypto_xts_init(&x, key, lua_toboolean(L, 3)) != 0) {
        return luaL_error(L, "crypto.xts_run: no random bytes for a key");
    }

    began = kosmos_ticks();

    for (i = 0; i < pages; i++) {
        (open ? crypto_xts_open : crypto_xts_seal)(&x, (uint64_t)i, page[i & 1],
                                                   page[~i & 1], sizeof page[0]);
    }

    lua_pushinteger(L, (lua_Integer)(kosmos_ticks() - began));
    lua_pushboolean(L, x.instructions);
    crypto_xts_wipe(&x, sizeof x);
    crypto_xts_wipe(key, sizeof key);
    return 2;
}

/*
 * `crypto.des(key, data)` - `data` under DES, eight bytes at a time, each
 * block alone (ECB), which is what VNC Authentication asks of it: sixteen
 * bytes of challenge under an eight-byte key. The key is exactly eight
 * bytes and the data a whole number of blocks, or it is an error rather
 * than something padded silently.
 */
static int l_des(lua_State *L)
{
    size_t key_bytes, bytes, at;
    const char *key = luaL_checklstring(L, 1, &key_bytes);
    const char *data = luaL_checklstring(L, 2, &bytes);
    luaL_Buffer b;
    char *out;

    if (key_bytes != 8) {
        return luaL_error(L, "crypto.des: a key is eight bytes, not %d",
                          (int)key_bytes);
    }

    if (bytes == 0 || bytes % 8 != 0 || bytes > 4096) {
        return luaL_error(L, "crypto.des: whole blocks of eight bytes, up to "
                          "4096, and this is %d", (int)bytes);
    }

    out = luaL_buffinitsize(L, &b, bytes);

    for (at = 0; at < bytes; at += 8) {
        des_encrypt((const uint8_t *)key, (const uint8_t *)data + at,
                    (uint8_t *)out + at);
    }

    luaL_pushresultsize(&b, bytes);
    return 1;
}

/*
 * `crypto.random(n)` - `n` random bytes, 1 to 65536, from this process's
 * generator (`crypto.c`), seeded from the hardware the first time it is
 * asked and mixed with fresh bytes from it after each megabyte. An error,
 * never weaker bytes, on a machine with no source: randomness that is
 * quietly not random is the one failure that looks like success.
 */
static struct drbg generator;
static int seeded;
static size_t since_seed;

static int reseed(void)
{
    uint8_t fresh[32];

    if (kosmos_entropy(fresh, sizeof(fresh)) != (long)sizeof(fresh)) {
        return 0;
    }

    if (seeded) {
        drbg_reseed(&generator, fresh);
    } else {
        drbg_seed(&generator, fresh);
        seeded = 1;
    }

    memset(fresh, 0, sizeof(fresh));
    since_seed = 0;
    return 1;
}

static int l_random(lua_State *L)
{
    lua_Integer n = luaL_checkinteger(L, 1);
    luaL_Buffer b;
    char *out;

    if (n < 1 || n > 65536) {
        return luaL_error(L, "crypto.random: 1 to 65536 bytes, not %d", (int)n);
    }

    if ((!seeded || since_seed >= (1u << 20)) && !reseed()) {
        return luaL_error(L, "crypto.random: this machine has no source of "
                          "randomness the kernel will hand out");
    }

    out = luaL_buffinitsize(L, &b, (size_t)n);
    drbg_generate(&generator, (uint8_t *)out, (size_t)n);
    since_seed += (size_t)n;
    luaL_pushresultsize(&b, (size_t)n);
    return 1;
}

/*
 * `crypto.sha256(data)` or `crypto.sha256(at, bytes)` - SHA-256 (FIPS
 * 180-4) as 64 hexadecimal digits: of a string, or of `bytes` bytes at `at`
 * in a region this process has mapped (`regions.make`'s `at`), as
 * `compress.crc32` takes one. The second is the one that matters: a file
 * read into a region is checked where it lies, and a file of megabytes
 * never passes through the heap to be hashed.
 */
/* Reads `n` bytes of hexadecimal at argument `arg`. Returns false when it is anything else. */
static bool hex_arg(lua_State *L, int arg, uint8_t *out, size_t n)
{
    size_t length;
    const char *text = luaL_checklstring(L, arg, &length);

    if (length != 2 * n) {
        return false;
    }
    for (size_t i = 0; i < length; i++) {
        char c = text[i];
        int digit = c >= '0' && c <= '9' ? c - '0'
                  : c >= 'a' && c <= 'f' ? c - 'a' + 10
                  : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;

        if (digit < 0) {
            return false;
        }
        out[i / 2] = (uint8_t)((i & 1) ? (out[i / 2] | digit) : (digit << 4));
    }
    return true;
}

/*
 * `crypto.signed(text, signature, key)`: whether `signature` is `key`'s
 * Ed25519 signature of `text`. The signature and the public key are
 * hexadecimal, and a malformed one is false.
 */
static int l_signed(lua_State *L)
{
    size_t bytes;
    const char *text = luaL_checklstring(L, 1, &bytes);
    uint8_t sig[64], pub[32];
    bool good = hex_arg(L, 2, sig, sizeof(sig)) && hex_arg(L, 3, pub, sizeof(pub));

    lua_pushboolean(L, good && ed25519_verify(sig, text, bytes, pub) == 0);
    return 1;
}

static int l_sha256(lua_State *L)
{
    static const char hex[] = "0123456789abcdef";
    uint8_t digest[32];
    char out[64];
    unsigned i;

    if (lua_type(L, 1) == LUA_TSTRING) {
        size_t bytes;
        const char *data = lua_tolstring(L, 1, &bytes);

        sha256(data, bytes, digest);
    } else {
        uintptr_t at = (uintptr_t)luaL_checkinteger(L, 1);
        lua_Integer bytes = luaL_checkinteger(L, 2);

        if (bytes < 0 || (at == 0 && bytes > 0)) {
            return luaL_error(L, "crypto.sha256: a string, or a mapped region "
                              "and how many of its bytes");
        }

        sha256((const void *)at, (size_t)bytes, digest);
    }

    for (i = 0; i < 32; i++) {
        out[2 * i]     = hex[digest[i] >> 4];
        out[2 * i + 1] = hex[digest[i] & 15];
    }

    lua_pushlstring(L, out, sizeof(out));
    return 1;
}

/*
 * **A SHA-256 over many pieces** (`docs/xavier.md`, *Models*): a model is
 * 1.6 GB, checked against the sum Hugging Face lists as it arrives, a region
 * at a time - and, when a download is resumed, over what is already on the
 * disk first. `crypto.sha256_begin()` makes one; `h:update(at, bytes)` adds
 * bytes where they lie in a mapped region, or `h:update(text)`; `h:hex()`
 * says the sum of everything added, and may be asked more than once.
 */
#define SHA_MT "kosmos.sha256"

static void hex_of(const uint8_t digest[32], char out[64])
{
    static const char hex[] = "0123456789abcdef";

    for (unsigned i = 0; i < 32; i++) {
        out[2 * i]     = hex[digest[i] >> 4];
        out[2 * i + 1] = hex[digest[i] & 15];
    }
}

static int l_sha256_begin(lua_State *L)
{
    struct sha256 *s = lua_newuserdatauv(L, sizeof(*s), 0);

    sha256_init(s);
    luaL_setmetatable(L, SHA_MT);
    return 1;
}

static int l_sha_update(lua_State *L)
{
    struct sha256 *s = luaL_checkudata(L, 1, SHA_MT);

    if (lua_type(L, 2) == LUA_TSTRING) {
        size_t bytes;
        const char *data = lua_tolstring(L, 2, &bytes);

        sha256_update(s, data, bytes);
    } else {
        uintptr_t at = (uintptr_t)luaL_checkinteger(L, 2);
        lua_Integer bytes = luaL_checkinteger(L, 3);

        if (bytes < 0 || (at == 0 && bytes > 0)) {
            return luaL_error(L, "sha256:update: a string, or a mapped region and how many of "
                              "its bytes");
        }

        sha256_update(s, (const void *)at, (size_t)bytes);
    }

    lua_settop(L, 1);
    return 1;
}

/* The sum so far, from a copy: the running one goes on. */
static int l_sha_hex(lua_State *L)
{
    struct sha256 *s = luaL_checkudata(L, 1, SHA_MT);
    struct sha256 copy = *s;
    uint8_t digest[32];
    char out[64];

    sha256_final(&copy, digest);
    hex_of(digest, out);
    lua_pushlstring(L, out, sizeof(out));
    return 1;
}

/*
 * **`crypto.secret()`** (`docs/login.md`, *The mode*): a password while it
 * is typed. A userdata over `struct crypto_secret` - fixed bytes, zeroed
 * when it is cleared, sent or collected - with
 *
 *   s:add(text)       appends; false, and nothing added, when it is full
 *   s:back()          takes back the last character
 *   s:clear()         zeroes it
 *   s:length()        how many characters: what the field draws as dots
 *   s:send(door, op, with)
 *
 * `send` asks the keyring's `lock` or `login` door (`lockproto.h`): `op` is
 * a `LOCK_OP_*` number, and `with` an optional table of `fresh` - a second
 * secret, the new password - `hint`, a string, `from`, an IPv4 address as
 * a number, and `notify`, a capability to the endpoint the keyring pulses
 * when the hash is done. The bytes go straight from this buffer into the
 * request, and both secrets are zeroed whatever the answer. It answers a
 * table of the reply's fields, or nil and a sentence when the door could not
 * be asked.
 *
 * A secret never says what is in it: `tostring` gives its length alone.
 */
#define SECRET_MT "kosmos.secret"

static int l_secret(lua_State *L)
{
    struct crypto_secret *s = lua_newuserdatauv(L, sizeof *s, 0);

    memset(s, 0, sizeof *s);
    luaL_setmetatable(L, SECRET_MT);
    return 1;
}

static struct crypto_secret *secret_at(lua_State *L, int at)
{
    return luaL_checkudata(L, at, SECRET_MT);
}

static int l_secret_add(lua_State *L)
{
    struct crypto_secret *s = secret_at(L, 1);
    size_t bytes;
    const char *text = luaL_checklstring(L, 2, &bytes);

    lua_pushboolean(L, crypto_secret_add(s, text, bytes) == 0);
    return 1;
}

static int l_secret_back(lua_State *L)
{
    crypto_secret_back(secret_at(L, 1));
    return 0;
}

static int l_secret_clear(lua_State *L)
{
    crypto_secret_clear(secret_at(L, 1));
    return 0;
}

static int l_secret_length(lua_State *L)
{
    lua_pushinteger(L, (lua_Integer)crypto_secret_length(secret_at(L, 1)));
    return 1;
}

/*
 * `s:same(other)` - whether two secrets hold the same bytes: the
 * first-password sheet's "typed twice" (`docs/login.md` L3), without either
 * becoming a Lua string. Every byte is looked at whatever the first
 * difference, so how long it takes says nothing of where they part.
 */
static int l_secret_same(lua_State *L)
{
    const struct crypto_secret *a = secret_at(L, 1);
    const struct crypto_secret *b = secret_at(L, 2);
    uint8_t differ = (uint8_t)(a->bytes != b->bytes);
    size_t i;

    for (i = 0; i < sizeof a->b; i++) {
        differ |= (uint8_t)(a->b[i] ^ b->b[i]);
    }

    lua_pushboolean(L, differ == 0);
    return 1;
}

static int l_secret_tostring(lua_State *L)
{
    lua_pushfstring(L, "secret (%d characters)",
                    (int)crypto_secret_length(secret_at(L, 1)));
    return 1;
}

/* The request and the reply are this process's, and zeroed after every
 * send: they are the one other place the password's bytes are. */
static struct message lock_out, lock_back;

static void field(lua_State *L, const char *name, uint32_t value)
{
    lua_pushinteger(L, (lua_Integer)value);
    lua_setfield(L, -2, name);
}

/*
 * The request a `send` makes, filled in `out` from the secret at 1, the
 * door at 2, the op at 3 and the options at 4. The secret and a fresh one
 * are cleared once their bytes are in it, whatever follows.
 */
static void fill_request(lua_State *L, struct message *out)
{
    struct crypto_secret *s = secret_at(L, 1);
    lua_Integer op = luaL_checkinteger(L, 3);
    struct lock_request *rq = (struct lock_request *)out->data;
    struct crypto_secret *fresh = NULL;
    const char *hint = NULL, *name = NULL, *full = NULL, *picture = NULL;
    size_t hint_bytes = 0, name_bytes = 0, full_bytes = 0, picture_bytes = 0;
    lua_Integer from = 0, notify = -1;
    int at_boot = 0;

    (void)luaL_checkinteger(L, 2);

    if (!lua_isnoneornil(L, 4)) {
        luaL_checktype(L, 4, LUA_TTABLE);

        lua_getfield(L, 4, "fresh");
        if (!lua_isnil(L, -1)) fresh = secret_at(L, -1);
        lua_pop(L, 1);

        lua_getfield(L, 4, "hint");
        if (!lua_isnil(L, -1)) hint = luaL_checklstring(L, -1, &hint_bytes);
        lua_pop(L, 1);          /* the string stays alive in the table */

        lua_getfield(L, 4, "name");
        if (!lua_isnil(L, -1)) name = luaL_checklstring(L, -1, &name_bytes);
        lua_pop(L, 1);

        lua_getfield(L, 4, "full");
        if (!lua_isnil(L, -1)) full = luaL_checklstring(L, -1, &full_bytes);
        lua_pop(L, 1);

        lua_getfield(L, 4, "at_boot");
        at_boot = lua_toboolean(L, -1);
        lua_pop(L, 1);

        lua_getfield(L, 4, "picture");
        if (!lua_isnil(L, -1)) picture = luaL_checklstring(L, -1, &picture_bytes);
        lua_pop(L, 1);

        lua_getfield(L, 4, "from");
        if (!lua_isnil(L, -1)) from = luaL_checkinteger(L, -1);
        lua_pop(L, 1);

        lua_getfield(L, 4, "notify");
        if (!lua_isnil(L, -1)) notify = luaL_checkinteger(L, -1);
        lua_pop(L, 1);
    }

    if (hint_bytes > LOCK_HINT_MAX || name_bytes > LOCK_NAME_MAX || full_bytes > LOCK_NAME_MAX
        || picture_bytes >= LOCK_PICTURE_MAX) {
        crypto_secret_clear(s);
        if (fresh != NULL) crypto_secret_clear(fresh);
        luaL_error(L, "secret:send: a hint is at most %d bytes, a name %d, a picture's name %d",
                   (int)LOCK_HINT_MAX, (int)LOCK_NAME_MAX, (int)LOCK_PICTURE_MAX - 1);
        return;
    }

    memset(out, 0, sizeof *out);
    out->length = sizeof *rq;
    if (notify >= 0) {
        out->cap_plus_one = (uint32_t)notify + 1u;
    }

    rq->op = (uint32_t)op;
    rq->from_ipv4 = (uint32_t)from;
    rq->flags = at_boot ? LOCK_FLAG_AT_BOOT : 0u;
    rq->secret_bytes = s->bytes;
    memcpy(rq->secret, s->b, s->bytes);
    if (fresh != NULL) {
        rq->fresh_bytes = fresh->bytes;
        memcpy(rq->fresh, fresh->b, fresh->bytes);
    }
    if (hint != NULL) {
        rq->hint_bytes = (uint32_t)hint_bytes;
        memcpy(rq->hint, hint, hint_bytes);
    }
    if (name != NULL) {
        rq->name_bytes = (uint32_t)name_bytes;
        memcpy(rq->name, name, name_bytes);
    }
    if (full != NULL) {
        rq->full_bytes = (uint32_t)full_bytes;
        memcpy(rq->full, full, full_bytes);
    }
    if (picture != NULL) {
        memcpy(rq->picture, picture, picture_bytes);
    }

    crypto_secret_clear(s);
    if (fresh != NULL) crypto_secret_clear(fresh);
}

/* The keyring's answer, as a table; `back` is zeroed after. */
static int push_reply(lua_State *L, long called, struct message *back)
{
    const struct lock_reply *rp = (const struct lock_reply *)back->data;

    if (called != 0 || back->length < sizeof *rp) {
        memset(back, 0, sizeof *back);
        lua_pushnil(L);
        lua_pushstring(L, "the keyring's door did not answer");
        return 2;
    }

    lua_createtable(L, 0, 12);
    field(L, "error", rp->error);
    field(L, "state", rp->state);
    field(L, "verdict", rp->verdict);
    field(L, "checks", rp->checks);
    field(L, "wait", rp->wait_seconds);
    field(L, "tries", rp->tries);
    field(L, "passes", rp->passes);
    field(L, "memory_kib", rp->memory_kib);
    field(L, "check_ms", rp->check_ms);
    lua_pushboolean(L, rp->forgot != 0);
    lua_setfield(L, -2, "forgot");
    lua_pushboolean(L, rp->named != 0);
    lua_setfield(L, -2, "named");
    lua_pushboolean(L, rp->at_boot != 0);
    lua_setfield(L, -2, "at_boot");
    lua_pushlstring(L, rp->picture, strnlen(rp->picture, sizeof rp->picture));
    lua_setfield(L, -2, "picture");
    lua_pushlstring(L, rp->name, strnlen(rp->name, sizeof rp->name));
    lua_setfield(L, -2, "name");
    lua_pushlstring(L, rp->hint, rp->hint_bytes <= LOCK_HINT_MAX ? rp->hint_bytes : 0);
    lua_setfield(L, -2, "hint");

    memset(back, 0, sizeof *back);
    return 1;
}

static int l_secret_send(lua_State *L)
{
    lua_Integer door = luaL_checkinteger(L, 2);
    long called;

    fill_request(L, &lock_out);
    called = kosmos_call((long)door, &lock_out, &lock_back);
    memset(&lock_out, 0, sizeof lock_out);
    return push_reply(L, called, &lock_back);
}

/*
 * **A send whose answer is collected later** (`docs/login.md` L5): the call
 * made on a thread of this kit's, and `call:result()` nil until the keyring
 * has answered. For a door that holds its reply - `login`'s CHECK, which
 * runs Argon2id first - from a program that serves others in one loop:
 * `telnetd` asks for a connection's password and goes on answering every
 * other session, so only the connection that asked waits, as the design
 * says it should.
 *
 * The thread runs only C - the call, then a flag - and never touches Lua.
 * The call's buffers are its own, in the userdata, which is anchored in
 * the registry while the thread may still write to it: a call dropped
 * before its answer is kept until the answer arrives, and freed after the
 * next `result()` of any call finds it done.
 */
#define CALL_MT "kosmos.crypto.call"

struct crypto_call {
    struct message out, back;
    long door;
    long called;
    long thread;
    int done;                   /* written by the thread, read here */
    int collected;              /* the reply given, and the thread waited for */
    int anchor;                 /* LUA_NOREF once the registry lets it go */
};

static void call_worker(unsigned long arg)
{
    struct crypto_call *c = (struct crypto_call *)(uintptr_t)arg;
    long called = kosmos_call(c->door, &c->out, &c->back);

    memset(&c->out, 0, sizeof c->out);
    c->called = called;
    __atomic_store_n(&c->done, 1, __ATOMIC_RELEASE);
    kosmos_thread_exit(0);
}

static int l_secret_send_later(lua_State *L)
{
    lua_Integer door = luaL_checkinteger(L, 2);
    struct crypto_call *c = lua_newuserdatauv(L, sizeof *c, 0);

    memset(c, 0, sizeof *c);
    c->anchor = LUA_NOREF;
    luaL_setmetatable(L, CALL_MT);

    /* The request reads the arguments at 1 to 4; the call is above them. */
    fill_request(L, &c->out);
    c->door = (long)door;

    /* Anchored before the thread exists, so it is never collected under it. */
    lua_pushvalue(L, -1);
    c->anchor = luaL_ref(L, LUA_REGISTRYINDEX);

    c->thread = kosmos_thread_start(call_worker, (unsigned long)(uintptr_t)c);
    if (c->thread < 0) {
        memset(&c->out, 0, sizeof c->out);
        luaL_unref(L, LUA_REGISTRYINDEX, c->anchor);
        c->anchor = LUA_NOREF;
        c->collected = 1;
        lua_pushnil(L);
        lua_pushstring(L, "no thread for the call");
        return 2;
    }

    return 1;
}

static int l_call_result(lua_State *L)
{
    struct crypto_call *c = luaL_checkudata(L, 1, CALL_MT);

    if (c->collected) {
        lua_pushnil(L);
        lua_pushstring(L, "already collected");
        return 2;
    }

    if (!__atomic_load_n(&c->done, __ATOMIC_ACQUIRE)) {
        lua_pushnil(L);
        return 1;
    }

    (void)kosmos_thread_wait((unsigned long)c->thread);
    c->collected = 1;
    if (c->anchor != LUA_NOREF) {
        luaL_unref(L, LUA_REGISTRYINDEX, c->anchor);
        c->anchor = LUA_NOREF;
    }

    return push_reply(L, c->called, &c->back);
}

static int l_secret_gc(lua_State *L)
{
    crypto_secret_clear(secret_at(L, 1));
    return 0;
}

/*
 * `crypto.stretch(password, salt)` - what a server keeps in place of a
 * person's password: Argon2id (RFC 9106) over 19 MiB in two passes, as 64
 * hexadecimal digits. `salt` is 8 to 64 random bytes, new for each password.
 * Slow on purpose, so a kept file is slow to guess from. Nil and why when
 * there is no memory for it.
 */
static int l_stretch(lua_State *L)
{
    static const char digits[] = "0123456789abcdef";
    size_t password_bytes, salt_bytes, memory = argon2_memory(19 * 1024, 1);
    const char *password = luaL_checklstring(L, 1, &password_bytes);
    const char *salt = luaL_checklstring(L, 2, &salt_bytes);
    unsigned long pages = (unsigned long)((memory + 4095u) / 4096u);
    struct argon2 a;
    uint8_t tag[32];
    char hex[64];
    long at;
    int made;

    luaL_argcheck(L, salt_bytes >= 8 && salt_bytes <= 64, 2, "8 to 64 bytes");

    at = kosmos_map(pages);
    if (at < 0) {
        lua_pushnil(L);
        lua_pushliteral(L, "no memory to check a password with");
        return 2;
    }

    memset(&a, 0, sizeof a);
    a.type = ARGON2_ID;
    a.passes = 2;
    a.memory_kib = 19 * 1024;
    a.lanes = 1;
    a.password = password;
    a.password_bytes = password_bytes;
    a.salt = salt;
    a.salt_bytes = salt_bytes;

    made = argon2_hash(&a, tag, sizeof tag, (void *)(uintptr_t)at, pages * 4096u);
    (void)kosmos_unmap((unsigned long)at, pages);

    if (made != 0) {
        return luaL_error(L, "crypto.stretch: a password that long is not taken");
    }

    for (int i = 0; i < 32; i++) {
        hex[2 * i] = digits[tag[i] >> 4];
        hex[2 * i + 1] = digits[tag[i] & 15];
    }

    lua_pushlstring(L, hex, sizeof hex);
    return 1;
}

void kosmos_crypto_kit(lua_State *L)
{
    static const luaL_Reg api[] = {
        { "des",    l_des },
        { "random", l_random },
        { "sha256", l_sha256 },
        { "sha256_begin", l_sha256_begin },
        { "signed", l_signed },
        { "xts_run", l_xts_run },
        { "stretch", l_stretch },
        { "secret", l_secret },
        { NULL, NULL }
    };
    static const luaL_Reg methods[] = {
        { "update", l_sha_update },
        { "hex",    l_sha_hex },
        { NULL, NULL }
    };
    static const luaL_Reg secret_methods[] = {
        { "add",        l_secret_add },
        { "back",       l_secret_back },
        { "clear",      l_secret_clear },
        { "length",     l_secret_length },
        { "same",       l_secret_same },
        { "send",       l_secret_send },
        { "send_later", l_secret_send_later },
        { "__tostring", l_secret_tostring },
        { "__gc",       l_secret_gc },
        { "__close",    l_secret_gc },
        { NULL, NULL }
    };

    luaL_newmetatable(L, SHA_MT);
    lua_pushvalue(L, -1);
    lua_setfield(L, -2, "__index");
    luaL_setfuncs(L, methods, 0);
    lua_pop(L, 1);

    static const luaL_Reg call_methods[] = {
        { "result", l_call_result },
        { NULL, NULL }
    };

    luaL_newmetatable(L, CALL_MT);
    lua_pushvalue(L, -1);
    lua_setfield(L, -2, "__index");
    luaL_setfuncs(L, call_methods, 0);
    lua_pop(L, 1);

    luaL_newmetatable(L, SECRET_MT);
    lua_pushvalue(L, -1);
    lua_setfield(L, -2, "__index");
    luaL_setfuncs(L, secret_methods, 0);
    lua_pop(L, 1);

    luaL_newlib(L, api);
}

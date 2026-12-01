/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SSH Kit's Lua door: `use("/Kosmos/Kits/ssh")` (`docs/ssh.md`, S4).
 *
 *   local s = ssh.server(conn, ssh_door)  -- a Network Kit connection, and
 *                                         -- the keyring's `ssh` door
 *   local events = s:pump()               -- bytes moved both ways; what
 *                                         -- happened, as a list, or nil
 *   s:auth(true)                          -- a password's verdict
 *   s:write(chan, text [, stderr])        -- how much the channel took
 *   s:exit(chan, code)  s:eof(chan)  s:close(chan)
 *   s:waiting()                           -- bytes still for the connection
 *   s:ended()                             -- nil, or why it is over
 *   ssh.host(ssh_door)                    -- this machine's fingerprint
 *   ssh.keys(ssh_door)                    -- the keys let in
 *   ssh.allow(ssh_door, name, line)       -- an OpenSSH public key line let in
 *   ssh.forbid(ssh_door, name)            -- by name or fingerprint, taken out
 *
 * **The connection's bytes never reach the program.** The kit calls the
 * connection's own `read` and `write`, as the TLS Kit does, so what is
 * encrypted goes from the Network Kit to the SSH Kit inside C, and the
 * program sees a channel's text and nothing under it.
 *
 * **What a server answers at once is answered here**, and the program
 * hears that it happened: a shell or a command is given, a subsystem is
 * refused until SFTP (S5), and a key is let in or not by the keyring's
 * ALLOWED - for the user name it came with, which is decision 8's check
 * made where the keys are kept. The host key's signature is the keyring's
 * SIGN; the seed never leaves it.
 *
 * **A password goes to the program**, in the `password` event, and on to
 * the keyring's `login` door through `crypto.secret():send_later` - the
 * same CHECK, the same waits per address and the same thread telnetd uses
 * (`docs/login.md`, *One place where Lua does hold the password*). Its
 * answer comes back through `s:auth`.
 *
 * Nothing here waits on anything but the keyring, whose HOST, SIGN and
 * ALLOWED are a hash and a table: a few tenths of a millisecond.
 */

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "crypto.h"
#include "kosmos.h"
#include "ssh.h"
#include "sshkeyproto.h"

#define SSH_MT "kosmos.ssh"

/* Past this much waiting for the connection, a channel takes no more:
 * what a slow client has not read is not piled up here without end. */
#define PENDING_MOST (256u * 1024u)

struct lssh {
    struct ssh_conn c;
    lua_State *L;           /* the state of the call under way */
    int conn;               /* the connection, in the registry */
    int events;             /* the list being filled, on L's stack; 0 none */
    long door;              /* the keyring's `ssh` door */
    uint8_t *pending;       /* bytes the connection has not taken yet */
    size_t pending_n, pending_cap;
    int ended;
    char why[128];
    struct drbg gen;        /* this connection's randomness, seeded from the hardware */
    int by_key;             /* the sign-in that succeeded was a key's */
    char key_name[SSHKEY_NAME_MAX];
};

static struct message key_out, key_back;

/* One question to the keyring's `ssh` door; 0 and the reply, or -1. */
static int ask_keyring(long door, const struct sshkey_request *rq, struct sshkey_reply *rp)
{
    memset(&key_out, 0, sizeof key_out);
    memcpy(key_out.data, rq, sizeof *rq);
    key_out.length = sizeof *rq;
    long called = kosmos_call(door, &key_out, &key_back);
    memset(&key_out, 0, sizeof key_out);
    if (called != 0 || key_back.length < sizeof *rp)
        return -1;
    memcpy(rp, key_back.data, sizeof *rp);
    memset(&key_back, 0, sizeof key_back);
    return rp->error ? -1 : 0;
}

/* `conn:write(bytes)`: how many it took. */
static size_t conn_write(struct lssh *s, const uint8_t *p, size_t n)
{
    lua_State *L = s->L;
    lua_Integer wrote;
    lua_rawgeti(L, LUA_REGISTRYINDEX, s->conn);
    lua_getfield(L, -1, "write");
    lua_pushvalue(L, -2);
    lua_pushlstring(L, (const char *)p, n);
    lua_call(L, 2, 1);
    wrote = lua_isinteger(L, -1) ? lua_tointeger(L, -1) : 0;
    lua_pop(L, 2);
    return wrote > 0 ? ((size_t)wrote > n ? n : (size_t)wrote) : 0;
}

/* What waits, to the connection, as much as it takes now. */
static void flush(struct lssh *s)
{
    size_t at = 0;
    while (at < s->pending_n) {
        size_t took = conn_write(s, s->pending + at, s->pending_n - at);
        if (took == 0)
            break;
        at += took;
    }
    memmove(s->pending, s->pending + at, s->pending_n - at);
    s->pending_n -= at;
}

static void on_send(void *ctx, const uint8_t *bytes, size_t n)
{
    struct lssh *s = ctx;
    if (s->pending_cap - s->pending_n < n) {
        size_t cap = (s->pending_n + n) * 2;
        uint8_t *p = realloc(s->pending, cap);
        if (!p) {
            /* Nowhere to keep it: the stream would have a hole, so it ends. */
            s->ended = 1;
            strcpy(s->why, "no memory for what was to be sent");
            return;
        }
        s->pending = p;
        s->pending_cap = cap;
    }
    memcpy(s->pending + s->pending_n, bytes, n);
    s->pending_n += n;
}

static void on_random(void *ctx, void *out, size_t n)
{
    struct lssh *s = ctx;
    drbg_generate(&s->gen, out, n);
}

static int on_sign(void *ctx, const uint8_t *data, size_t n, uint8_t sig[64])
{
    struct lssh *s = ctx;
    struct sshkey_request rq = { 0 };
    struct sshkey_reply rp;
    if (n != sizeof rq.data)
        return -1;
    rq.op = SSHKEY_OP_SIGN;
    memcpy(rq.data, data, n);
    if (ask_keyring(s->door, &rq, &rp))
        return -1;
    memcpy(sig, rp.sig, 64);
    return 0;
}

static int on_host_key(void *ctx, const uint8_t pub[32])
{
    (void)ctx;
    (void)pub;
    return -1;                  /* a server is never asked; the client is S8's */
}

static void on_closed(void *ctx, unsigned reason, const char *why)
{
    struct lssh *s = ctx;
    (void)reason;
    s->ended = 1;
    strncpy(s->why, why ? why : "closed", sizeof s->why - 1);
}

static const char *const EVENT_NAME[] = {
    [SSH_EV_AUTH_OK] = "signed_in",   [SSH_EV_AUTH_FAILED] = "refused",
    [SSH_EV_PASSWORD] = "password",   [SSH_EV_KEY] = "key",
    [SSH_EV_OPEN] = "open",           [SSH_EV_PTY] = "terminal",
    [SSH_EV_WINDOW] = "resized",      [SSH_EV_SHELL] = "shell",
    [SSH_EV_EXEC] = "command",        [SSH_EV_SUBSYSTEM] = "subsystem",
    [SSH_EV_DATA] = "data",           [SSH_EV_EOF] = "eof",
    [SSH_EV_CLOSE] = "close",         [SSH_EV_EXIT] = "exit",
    [SSH_EV_WRITABLE] = "writable",   [SSH_EV_SIGNAL] = "signal",
};

static void set_str(lua_State *L, const char *k, const void *p, size_t n)
{
    lua_pushlstring(L, (const char *)p, n);
    lua_setfield(L, -2, k);
}

static void set_int(lua_State *L, const char *k, lua_Integer v)
{
    lua_pushinteger(L, v);
    lua_setfield(L, -2, k);
}

/* What happened, appended to the list `pump` returns. */
static void record(struct lssh *s, const struct ssh_event *ev)
{
    lua_State *L = s->L;
    if (!s->events || (size_t)ev->type >= sizeof EVENT_NAME / sizeof EVENT_NAME[0] ||
        !EVENT_NAME[ev->type])
        return;
    lua_createtable(L, 0, 6);
    lua_pushstring(L, EVENT_NAME[ev->type]);
    lua_setfield(L, -2, "type");
    set_int(L, "chan", ev->chan);
    switch (ev->type) {
    case SSH_EV_AUTH_OK:
        set_str(L, "user", ev->user, ev->user_n);
        lua_pushstring(L, s->by_key ? "key" : "password");
        lua_setfield(L, -2, "how");
        if (s->by_key)
            lua_pushstring(L, s->key_name), lua_setfield(L, -2, "key");
        break;
    case SSH_EV_PASSWORD:
        set_str(L, "user", ev->user, ev->user_n);
        set_str(L, "password", ev->data, ev->n);
        break;
    case SSH_EV_PTY:
        set_str(L, "term", ev->term, ev->term_n);
        /* fall through */
    case SSH_EV_WINDOW:
        set_int(L, "cols", ev->cols);
        set_int(L, "rows", ev->rows);
        break;
    case SSH_EV_EXEC:
    case SSH_EV_SUBSYSTEM:
    case SSH_EV_SIGNAL:
        set_str(L, "text", ev->data, ev->n);
        break;
    case SSH_EV_DATA:
        set_str(L, "text", ev->data, ev->n);
        set_int(L, "ext", ev->ext);
        break;
    case SSH_EV_EXIT:
        set_int(L, "code", ev->code);
        break;
    default:
        break;
    }
    lua_rawseti(L, s->events, (lua_Integer)lua_rawlen(L, s->events) + 1);
}

static int on_event(void *ctx, const struct ssh_event *ev)
{
    struct lssh *s = ctx;
    switch (ev->type) {
    case SSH_EV_KEY: {
        struct sshkey_request rq = { 0 };
        struct sshkey_reply rp;
        rq.op = SSHKEY_OP_ALLOWED;
        memcpy(rq.key, ev->key, 32);
        memcpy(rq.name, ev->user, ev->user_n < SSHKEY_NAME_MAX - 1 ? ev->user_n : SSHKEY_NAME_MAX - 1);
        if (ev->user_n >= SSHKEY_NAME_MAX || ask_keyring(s->door, &rq, &rp) || rp.count != 1)
            return 0;
        s->by_key = 1;
        memcpy(s->key_name, rp.name, SSHKEY_NAME_MAX);
        s->key_name[SSHKEY_NAME_MAX - 1] = 0;
        return 1;
    }
    case SSH_EV_PASSWORD:
        s->by_key = 0;
        record(s, ev);
        return 0;
    case SSH_EV_SHELL:
    case SSH_EV_EXEC:
        record(s, ev);
        return 1;
    case SSH_EV_SUBSYSTEM:
        return 0;               /* `sftp` is S5's */
    default:
        record(s, ev);
        return 0;
    }
}

static struct lssh *check_ssh(lua_State *L)
{
    return luaL_checkudata(L, 1, SSH_MT);
}

/* The keyring's answer for this machine's host key: its public half. */
static int host_public(long door, uint8_t pub[32])
{
    struct sshkey_request rq = { 0 };
    struct sshkey_reply rp;
    rq.op = SSHKEY_OP_HOST;
    if (ask_keyring(door, &rq, &rp))
        return -1;
    memcpy(pub, rp.key, 32);
    return 0;
}

static int l_server(lua_State *L)
{
    luaL_checkany(L, 1);
    lua_Integer door = luaL_checkinteger(L, 2);
    uint8_t pub[32];
    if (host_public((long)door, pub)) {
        lua_pushnil(L);
        lua_pushstring(L, "the keyring gave no host key");
        return 2;
    }
    uint8_t seed[32];
    if (kosmos_entropy(seed, sizeof seed) != (long)sizeof seed) {
        lua_pushnil(L);
        lua_pushstring(L, "this machine has no source of randomness");
        return 2;
    }
    struct lssh *s = lua_newuserdatauv(L, sizeof *s, 0);
    memset(s, 0, sizeof *s);
    drbg_seed(&s->gen, seed);
    memset(seed, 0, sizeof seed);
    s->conn = LUA_NOREF;
    luaL_setmetatable(L, SSH_MT);
    s->door = (long)door;
    lua_pushvalue(L, 1);
    s->conn = luaL_ref(L, LUA_REGISTRYINDEX);
    s->L = L;
    struct ssh_io io = { s, on_send, on_random, on_sign, on_host_key, NULL, on_closed };
    ssh_conn_init(&s->c, SSH_SERVER, &io, pub, on_event, s);
    flush(s);
    return 1;
}

/* Bytes moved both ways, and what happened, as a list; nil when nothing. */
static int l_pump(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    static uint8_t buf[65536];
    lua_settop(L, 1);
    lua_newtable(L);
    s->L = L;
    s->events = 2;
    flush(s);
    while (!s->ended) {
        size_t n = 0;
        lua_rawgeti(L, LUA_REGISTRYINDEX, s->conn);
        lua_getfield(L, -1, "read");
        lua_pushvalue(L, -2);
        lua_pushinteger(L, (lua_Integer)sizeof buf);
        lua_call(L, 2, 1);
        const char *p = lua_tolstring(L, -1, &n);
        if (!p || n == 0) {
            lua_pop(L, 2);
            break;
        }
        if (n > sizeof buf)
            n = sizeof buf;
        memcpy(buf, p, n);
        lua_pop(L, 2);
        ssh_conn_input(&s->c, buf, n);
        flush(s);
    }
    s->events = 0;
    if (lua_rawlen(L, 2) == 0)
        lua_pushnil(L);
    return 1;
}

static int l_auth(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    s->L = L;
    ssh_conn_auth(&s->c, lua_toboolean(L, 2));
    flush(s);
    return 0;
}

static int l_write(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    lua_Integer chan = luaL_checkinteger(L, 2);
    size_t n;
    const char *text = luaL_checklstring(L, 3, &n);
    int ext = lua_toboolean(L, 4);
    long took = 0;
    s->L = L;
    if (chan >= 0 && chan < SSH_CHANNELS && s->pending_n < PENDING_MOST)
        took = ssh_conn_write(&s->c, (uint32_t)chan, (const uint8_t *)text, n, ext);
    flush(s);
    lua_pushinteger(L, took > 0 ? took : 0);
    return 1;
}

static int l_room(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    lua_Integer chan = luaL_checkinteger(L, 2);
    size_t room = chan >= 0 && chan < SSH_CHANNELS && s->pending_n < PENDING_MOST
                  ? ssh_conn_room(&s->c, (uint32_t)chan) : 0;
    lua_pushinteger(L, (lua_Integer)room);
    return 1;
}

static int chan_arg(lua_State *L)
{
    lua_Integer chan = luaL_checkinteger(L, 2);
    luaL_argcheck(L, chan >= 0 && chan < SSH_CHANNELS, 2, "no such channel");
    return (int)chan;
}

static int l_exit(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = chan_arg(L);
    s->L = L;
    ssh_conn_exit(&s->c, (uint32_t)chan, (uint32_t)luaL_optinteger(L, 3, 0));
    flush(s);
    return 0;
}

static int l_eof(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = chan_arg(L);
    s->L = L;
    ssh_conn_eof(&s->c, (uint32_t)chan);
    flush(s);
    return 0;
}

static int l_close(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = chan_arg(L);
    s->L = L;
    ssh_conn_close(&s->c, (uint32_t)chan);
    flush(s);
    return 0;
}

static int l_disconnect(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    s->L = L;
    ssh_disconnect(&s->c.s, SSH_DISCONNECT_BY_APPLICATION, luaL_optstring(L, 2, "goodbye"));
    flush(s);
    return 0;
}

static int l_waiting(lua_State *L)
{
    lua_pushboolean(L, check_ssh(L)->pending_n > 0);
    return 1;
}

static int l_ended(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    if (!s->ended)
        return 0;
    lua_pushstring(L, s->why);
    return 1;
}

static int l_exchanges(lua_State *L)
{
    lua_pushinteger(L, check_ssh(L)->c.s.exchanges);
    return 1;
}

static int l_gc(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    if (s->conn != LUA_NOREF) {
        luaL_unref(L, LUA_REGISTRYINDEX, s->conn);
        s->conn = LUA_NOREF;
    }
    free(s->pending);
    s->pending = NULL;
    memset(&s->c, 0, sizeof s->c);      /* the session's keys with it */
    return 0;
}

/* `ssh.host(door)`: this machine's fingerprint, "SHA256:...", made on the
 * first ask. */
static int l_host(lua_State *L)
{
    uint8_t pub[32];
    char text[52];
    if (host_public((long)luaL_checkinteger(L, 1), pub)) {
        lua_pushnil(L);
        lua_pushstring(L, "the keyring gave no host key");
        return 2;
    }
    ssh_fingerprint_text(pub, text);
    lua_pushstring(L, text);
    return 1;
}


/* One base64 character's value, or -1. */
static int b64_value(int ch)
{
    if (ch >= 'A' && ch <= 'Z') return ch - 'A';
    if (ch >= 'a' && ch <= 'z') return ch - 'a' + 26;
    if (ch >= '0' && ch <= '9') return ch - '0' + 52;
    if (ch == '+') return 62;
    if (ch == '/') return 63;
    return -1;
}

/*
 * An OpenSSH public key line - `ssh-ed25519 AAAAC3Nz... comment` - to the
 * 32 bytes of its key; 0, or -1 when it is not an Ed25519 key's. The blob
 * is checked whole: its type string, and a key of exactly 32 bytes.
 */
static int parse_key_line(const char *line, size_t n, uint8_t key[32])
{
    static const char type[] = "ssh-ed25519";
    size_t at = 0;
    uint8_t blob[64];
    size_t blob_n = 0;
    uint32_t acc = 0;
    int bits = 0;
    while (at < n && (line[at] == ' ' || line[at] == '\t'))
        at++;
    if (n - at < sizeof type || memcmp(line + at, type, sizeof type - 1) ||
        (line[at + sizeof type - 1] != ' ' && line[at + sizeof type - 1] != '\t'))
        return -1;
    at += sizeof type - 1;
    while (at < n && (line[at] == ' ' || line[at] == '\t'))
        at++;
    for (; at < n && line[at] != ' ' && line[at] != '\t' && line[at] != '\n'; at++) {
        if (line[at] == '=')
            continue;
        int v = b64_value((unsigned char)line[at]);
        if (v < 0)
            return -1;
        acc = acc << 6 | (uint32_t)v;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            if (blob_n == sizeof blob)
                return -1;
            blob[blob_n++] = (uint8_t)(acc >> bits);
        }
    }
    uint8_t want[51];
    if (blob_n != 51)
        return -1;
    memcpy(key, blob + 19, 32);
    if (ssh_ed25519_blob(key, want) != 51 || memcmp(want, blob, 51))
        return -1;
    return 0;
}

/* `ssh.keys(door)`: the keys let in, as { name, fingerprint } each. */
static int l_keys(lua_State *L)
{
    long door = (long)luaL_checkinteger(L, 1);
    struct sshkey_request rq = { 0 };
    struct sshkey_reply rp;
    lua_newtable(L);
    for (uint32_t i = 0;; i++) {
        char text[52];
        rq.op = SSHKEY_OP_LIST;
        rq.index = i;
        if (ask_keyring(door, &rq, &rp))
            break;
        ssh_fingerprint_text(rp.key, text);
        lua_createtable(L, 0, 2);
        lua_pushlstring(L, rp.name, strnlen(rp.name, sizeof rp.name));
        lua_setfield(L, -2, "name");
        lua_pushstring(L, text);
        lua_setfield(L, -2, "fingerprint");
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }
    return 1;
}

/* `ssh.allow(door, name, line)`: the key in an OpenSSH public key line
 * let in, under `name`; its fingerprint, or nil and why. */
static int l_allow(lua_State *L)
{
    long door = (long)luaL_checkinteger(L, 1);
    size_t name_n, line_n;
    const char *name = luaL_checklstring(L, 2, &name_n);
    const char *line = luaL_checklstring(L, 3, &line_n);
    struct sshkey_request rq = { 0 };
    struct sshkey_reply rp;
    char text[52];
    if (name_n == 0 || name_n >= SSHKEY_NAME_MAX) {
        lua_pushnil(L);
        lua_pushfstring(L, "a key's name is 1 to %d characters", (int)SSHKEY_NAME_MAX - 1);
        return 2;
    }
    if (parse_key_line(line, line_n, rq.key)) {
        lua_pushnil(L);
        lua_pushstring(L, "not an ssh-ed25519 public key line");
        return 2;
    }
    rq.op = SSHKEY_OP_ADD;
    memcpy(rq.name, name, name_n);
    if (ask_keyring(door, &rq, &rp)) {
        lua_pushnil(L);
        lua_pushstring(L, "the keyring could not keep it");
        return 2;
    }
    ssh_fingerprint_text(rq.key, text);
    lua_pushstring(L, text);
    return 1;
}

/* `ssh.forbid(door, which)`: the key named `which`, or whose fingerprint
 * it is, no longer let in; its name, or nil and why. */
static int l_forbid(lua_State *L)
{
    long door = (long)luaL_checkinteger(L, 1);
    const char *which = luaL_checkstring(L, 2);
    struct sshkey_request rq = { 0 };
    struct sshkey_reply rp;
    for (uint32_t i = 0;; i++) {
        char text[52];
        rq.op = SSHKEY_OP_LIST;
        rq.index = i;
        if (ask_keyring(door, &rq, &rp))
            break;
        ssh_fingerprint_text(rp.key, text);
        rp.name[SSHKEY_NAME_MAX - 1] = 0;
        if (strcmp(which, rp.name) && strcmp(which, text))
            continue;
        struct sshkey_request del = { 0 };
        struct sshkey_reply got;
        del.op = SSHKEY_OP_REMOVE;
        memcpy(del.key, rp.key, 32);
        if (ask_keyring(door, &del, &got)) {
            lua_pushnil(L);
            lua_pushstring(L, "the keyring could not remove it");
            return 2;
        }
        lua_pushstring(L, rp.name);
        return 1;
    }
    lua_pushnil(L);
    lua_pushfstring(L, "no key named %s", which);
    return 2;
}

void kosmos_ssh_kit(lua_State *L)
{
    static const luaL_Reg api[] = {
        { "server", l_server },
        { "host",   l_host },
        { "keys",   l_keys },
        { "allow",  l_allow },
        { "forbid", l_forbid },
        { NULL, NULL }
    };
    static const luaL_Reg methods[] = {
        { "pump",       l_pump },
        { "auth",       l_auth },
        { "write",      l_write },
        { "room",       l_room },
        { "exit",       l_exit },
        { "eof",        l_eof },
        { "close",      l_close },
        { "disconnect", l_disconnect },
        { "waiting",    l_waiting },
        { "ended",      l_ended },
        { "exchanges",  l_exchanges },
        { NULL, NULL }
    };
    if (luaL_newmetatable(L, SSH_MT)) {
        luaL_newlib(L, methods);
        lua_setfield(L, -2, "__index");
        lua_pushcfunction(L, l_gc);
        lua_setfield(L, -2, "__gc");
    }
    lua_pop(L, 1);
    luaL_newlib(L, api);
}

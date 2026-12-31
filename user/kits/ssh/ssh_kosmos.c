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
 *   ssh.rekey(ssh_door)                   -- a new host key; its fingerprint
 *   ssh.keypair(comment)                  -- a new key pair for another machine:
 *                                         -- its private file, its public line,
 *                                         -- its fingerprint
 *
 * **And a client** (S8): `ssh.client(conn [, known])`, where `known` is the
 * server's key as 64 hex digits when this machine has met it. A key never
 * met is taken, and the `host` event says so with its fingerprint and its
 * hex - the program asks the person before it signs in, and remembers it;
 * a key that differs from `known` ends the connection, with `host_changed`.
 *
 *   s:password(user, password)            -- sign in; `signed_in` or `refused`
 *   s:sign_in_key(user, door)             -- sign in with this computer's key,
 *                                         -- the keyring's `sshclient` door
 *                                         -- signing; true, or nil and why
 *   s:open(term, cols, rows [, command])  -- a session; its channel
 *   s:resize(chan, cols, rows)            -- the window changed
 *   s:keepalive()                         -- one sent; how many before it are
 *                                         -- still unanswered
 *   s:bind(chan, vt)                      -- the channel's output to a VT Kit
 *                                         -- terminal, in C; s:bind(chan) undoes
 *   s:log(chan, at, size)                 -- and to the region at `at` too, for a
 *                                         -- log; s:log(chan) stops
 *
 * **A session's output never becomes a Lua string once bound**
 * (`docs/sshclient.md`, *The busiest path*): the decrypted bytes go to
 * `vt_input` here, the terminal's answers ("where is the cursor") go back
 * to the channel here, and what the program hears is one `output` event a
 * pump for each channel that had any - `chan`, `n` the bytes fed, `log` the
 * bytes laid in its log region from offset 0, which the program writes out
 * with `fs.write_from_at` before it pumps again, and `lost` what did not
 * fit (none while the region has room: the pump stops reading first).
 *
 * **This computer's key and Remote Terminal's passwords**, on the
 * keyring's `sshclient` door (`sshkeyproto.h`, `keyproto.h`):
 *
 *   ssh.identity(door)                    -- { line, fingerprint, made }; the
 *                                         -- key made on the first ask
 *   ssh.password(door, service, user)     -- the password kept, or nil and why
 *   ssh.keep_password(door, service, user, password [, title])
 *   ssh.forget_password(door, service, user)
 *
 * **SFTP from the client** (`docs/transfer.md` T1), on `sftp_client.c`:
 * every request answers an id at once, and its `sftp_reply` event - `id`,
 * `op`, `ok`, and `error` when it is not - comes from a later `s:pump()`.
 * A file's bytes go between the server and the region `s:sftp_region`
 * gave, never through a string.
 *
 *   s:sftp()                              -- a channel; `sftp_ready` once usable
 *   s:sftp_realpath(chan, path)           -- { path }
 *   s:sftp_stat(chan, path [, nofollow])  -- { size, kind, permissions, mtime }
 *   s:sftp_list(chan, path)               -- { entries = { {name, size, ...} } }
 *   s:sftp_mkdir / sftp_rmdir / sftp_remove (chan, path)
 *   s:sftp_rename(chan, from, to [, replace])
 *   s:sftp_setdate(chan, path, mtime)
 *   s:sftp_fopen(chan, path, "r"|"w"|"rw") -- { handle }
 *   s:sftp_read(chan, handle, offset, at, n)   -- into the region; { n }
 *   s:sftp_write(chan, handle, offset, at, n)  -- from the region; { n }
 *   s:sftp_fclose(chan, handle)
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
#include "keyproto.h"
#include "lockproto.h"
#include "ssh.h"
#include "sshkeyproto.h"
#include "vt.h"
#include "sftp.h"
#include "sftp_client.h"

#define SSH_MT "kosmos.ssh"

/* Past this much waiting for the connection, a channel takes no more:
 * what a slow client has not read is not piled up here without end. */
#define PENDING_MOST (256u * 1024u)

/*
 * **SFTP's bytes in the program's region** (S5): the first READ_AREA of it
 * is where a READ's file lands (`fs.read_into`), and after it each WRITE's
 * data is laid down, one after the other through a pump, for the program
 * to write out (`fs.write_from_at`). A file's bytes never become a string.
 */
#define READ_AREA  (256u * 1024u)
#define WRITE_ROOM (512u * 1024u)   /* free past the cursor before a read */

struct sftp_chan {
    struct sftp_in in;
    uint8_t *out;                   /* replies the window has not taken */
    size_t out_n, out_cap;
};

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
    int let_in;             /* somebody signed in during this pump, to this server */
    uint8_t *region;        /* SFTP's: where file bytes go, the program's */
    size_t region_size;
    size_t write_at;        /* the next WRITE's place in it, this pump */
    struct sftp_chan *sftp[SSH_CHANNELS];
    struct csftp *csftp[SSH_CHANNELS];  /* a client's SFTP channels (T1) */
    char key_name[SSHKEY_NAME_MAX];
    uint8_t key[32];        /* the key that was let in, told USED once it signs in */
    /* A client's: the server's key as this machine knows it, if it does. */
    int has_known;
    uint8_t known[32];
    /* A client's key sign-in: the keyring's `sshclient` door signs. */
    long id_door;
    int client_key;
    /* Channels bound to a VT Kit terminal, their output fed in C, and the
     * region a log is laid in. */
    struct vt *vt[SSH_CHANNELS];
    int vt_ref[SSH_CHANNELS];
    size_t fed[SSH_CHANNELS];
    uint8_t *log_at[SSH_CHANNELS];
    size_t log_size[SSH_CHANNELS], log_n[SSH_CHANNELS], log_lost[SSH_CHANNELS];
};

/* Past this little room left in a log region, the pump reads no more. */
#define LOG_ROOM 65536u

static struct message key_out, key_back;

/* One question in any of the keyring's shapes; 0 and the reply, or -1
 * when it was not answered. The reply's own error is the caller's. */
static int ask_door(long door, const void *rq, size_t rq_n, void *rp, size_t rp_n)
{
    memset(&key_out, 0, sizeof key_out);
    memcpy(key_out.data, rq, rq_n);
    key_out.length = (uint32_t)rq_n;
    long called = kosmos_call(door, &key_out, &key_back);
    memset(&key_out, 0, sizeof key_out);
    if (called != 0 || key_back.length < rp_n) {
        memset(&key_back, 0, sizeof key_back);
        return -1;
    }
    memcpy(rp, key_back.data, rp_n);
    memset(&key_back, 0, sizeof key_back);
    return 0;
}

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
            strcpy(s->why, "no memory for the data to send");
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

/* A client's key sign-in: RFC 4252's part, signed by the keyring's
 * `sshclient` door with this computer's key, which never comes here. */
static int on_client_sign(void *ctx, const uint8_t *data, size_t n, uint8_t sig[64])
{
    struct lssh *s = ctx;
    static struct sshid_request rq;
    struct sshid_reply rp;
    if (n < 32 || n > SSHID_DATA_MAX)
        return -1;
    memset(&rq, 0, sizeof rq);
    rq.op = SSHID_OP_SIGN;
    rq.bytes = (uint32_t)n;
    memcpy(rq.data, data, n);
    int asked = ask_door(s->id_door, &rq, sizeof rq, &rp, sizeof rp);
    memset(&rq, 0, sizeof rq);
    if (asked || rp.error || memcmp(rp.key, s->c.key_pub, 32) != 0)
        return -1;
    memcpy(sig, rp.sig, 64);
    return 0;
}

/* The server's key, as an event: its fingerprint and its hex. */
static void host_event(struct lssh *s, const char *type, const uint8_t pub[32])
{
    static const char HEX[] = "0123456789abcdef";
    lua_State *L = s->L;
    char text[52], hex[65];

    if (!s->events)
        return;
    ssh_fingerprint_text(pub, text);
    for (int i = 0; i < 32; i++) {
        hex[2 * i] = HEX[pub[i] >> 4];
        hex[2 * i + 1] = HEX[pub[i] & 15];
    }
    hex[64] = 0;
    lua_createtable(L, 0, 3);
    lua_pushstring(L, type);
    lua_setfield(L, -2, "type");
    lua_pushstring(L, text);
    lua_setfield(L, -2, "fingerprint");
    lua_pushstring(L, hex);
    lua_setfield(L, -2, "key");
    lua_rawseti(L, s->events, (lua_Integer)lua_rawlen(L, s->events) + 1);
}

/* A client's: the server proved it holds `pub`. Known and the same, on
 * and said as "host_known" - the moment a program may ask for a password,
 * which before it could go to whoever answered; never met, on and said;
 * known and different, refused and said. */
static int on_host_key(void *ctx, const uint8_t pub[32])
{
    struct lssh *s = ctx;

    if (s->c.role != SSH_CLIENT)
        return -1;
    if (s->has_known) {
        if (memcmp(pub, s->known, 32) == 0) {
            host_event(s, "host_known", pub);
            return 0;
        }
        host_event(s, "host_changed", pub);
        return -1;
    }
    host_event(s, "host", pub);
    return 0;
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
        s->let_in = s->c.role == SSH_SERVER;
        set_str(L, "user", ev->user, ev->user_n);
        lua_pushstring(L, s->by_key || s->client_key ? "key" : "password");
        lua_setfield(L, -2, "how");
        if (s->by_key && s->c.role == SSH_SERVER) {
            /* Proved now, by its signature - not merely offered, which
             * is what ALLOWED was asked about - so its date is kept. */
            struct sshkey_request rq = { 0 };
            struct sshkey_reply rp;
            rq.op = SSHKEY_OP_USED;
            memcpy(rq.key, s->key, 32);
            (void)ask_keyring(s->door, &rq, &rp);
            lua_pushstring(L, s->key_name), lua_setfield(L, -2, "key");
        }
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


/* ---- SFTP's channels ----------------------------------------------------- */

static void sftp_flush(struct lssh *s, uint32_t chan)
{
    struct sftp_chan *f = s->sftp[chan];
    size_t at = 0;
    if (!f)
        return;
    while (at < f->out_n && s->pending_n < PENDING_MOST) {
        long took = ssh_conn_write(&s->c, chan, f->out + at, f->out_n - at, 0);
        if (took <= 0)
            break;
        at += (size_t)took;
    }
    memmove(f->out, f->out + at, f->out_n - at);
    f->out_n -= at;
}

/* Room for a reply of `n` at the end of a channel's queue, or NULL. */
static uint8_t *sftp_room(struct lssh *s, uint32_t chan, size_t n)
{
    struct sftp_chan *f = s->sftp[chan];
    if (!f)
        return NULL;
    if (f->out_cap - f->out_n < n) {
        size_t cap = (f->out_n + n) * 2;
        uint8_t *p = realloc(f->out, cap);
        if (!p)
            return NULL;
        f->out = p;
        f->out_cap = cap;
    }
    return f->out + f->out_n;
}

static void sftp_sent(struct lssh *s, uint32_t chan, size_t n)
{
    s->sftp[chan]->out_n += n;
    sftp_flush(s, chan);
}

static void sftp_say_status(struct lssh *s, uint32_t chan, uint32_t id, uint32_t code,
                            const char *why)
{
    size_t most = 64 + (why ? strlen(why) : 0);
    uint8_t *p = sftp_room(s, chan, most);
    if (p)
        sftp_sent(s, chan, sftp_status(p, most, id, code, why));
}

static void sftp_free(struct lssh *s, uint32_t chan)
{
    struct sftp_chan *f = s->sftp[chan];
    if (!f)
        return;
    free(f->in.buf);
    free(f->out);
    free(f);
    s->sftp[chan] = NULL;
}

static const char *const SFTP_OP[] = {
    [SFTP_OPEN] = "open",       [SFTP_CLOSE] = "close",     [SFTP_READ] = "read",
    [SFTP_WRITE] = "write",     [SFTP_LSTAT] = "stat",      [SFTP_FSTAT] = "fstat",
    [SFTP_SETSTAT] = "setstat", [SFTP_FSETSTAT] = "setstat", [SFTP_OPENDIR] = "opendir",
    [SFTP_READDIR] = "readdir", [SFTP_REMOVE] = "remove",   [SFTP_MKDIR] = "mkdir",
    [SFTP_RMDIR] = "rmdir",     [SFTP_REALPATH] = "realpath", [SFTP_STAT] = "stat",
    [SFTP_RENAME] = "rename",
};

struct sftp_got {
    struct lssh *s;
    uint32_t chan;
};

static void sftp_request(void *ctx, const struct sftp_req *q)
{
    struct sftp_got *g = ctx;
    struct lssh *s = g->s;
    lua_State *L = s->L;
    if (q->type == SFTP_INIT) {
        uint8_t *p = sftp_room(s, g->chan, 16);
        if (p)
            sftp_sent(s, g->chan, sftp_version(p, 16));
        return;
    }
    if (q->type == 0) {
        sftp_say_status(s, g->chan, q->id, SFTP_BAD_MESSAGE, "a request cut short");
        return;
    }
    if (q->type >= sizeof SFTP_OP / sizeof SFTP_OP[0] || !SFTP_OP[q->type]) {
        sftp_say_status(s, g->chan, q->id, SFTP_OP_UNSUPPORTED, "not here");
        return;
    }
    if (!s->events)
        return;
    lua_createtable(L, 0, 10);
    lua_pushstring(L, "sftp");
    lua_setfield(L, -2, "type");
    set_int(L, "chan", g->chan);
    lua_pushstring(L, SFTP_OP[q->type]);
    lua_setfield(L, -2, "op");
    set_int(L, "id", q->id);
    if (q->path)
        set_str(L, "path", q->path, q->path_n);
    if (q->path2)
        set_str(L, "path2", q->path2, q->path2_n);
    if (q->handle)
        set_str(L, "handle", q->handle, q->handle_n);
    if (q->type == SFTP_OPEN) {
        set_int(L, "pflags", q->pflags);
    }
    if (q->type == SFTP_READ) {
        set_int(L, "offset", (lua_Integer)q->offset);
        set_int(L, "len", q->len < READ_AREA ? q->len : READ_AREA);
    }
    if (q->type == SFTP_WRITE) {
        /* The data laid down in the region, for the program to write out. */
        if (q->data_n > READ_AREA || s->region_size - s->write_at < q->data_n) {
            lua_pop(L, 1);
            sftp_say_status(s, g->chan, q->id, SFTP_FAILURE, "no room for the write");
            return;
        }
        memcpy(s->region + s->write_at, q->data, q->data_n);
        set_int(L, "offset", (lua_Integer)q->offset);
        set_int(L, "at", (lua_Integer)s->write_at);
        set_int(L, "n", (lua_Integer)q->data_n);
        s->write_at += q->data_n;
    }
    lua_rawseti(L, s->events, (lua_Integer)lua_rawlen(L, s->events) + 1);
}

/* ---- SFTP's client (T1) -------------------------------------------------- */

/*
 * One per channel the program opened with `s:sftp()`. A request from Lua
 * is an operation (`struct cop`), which may be several SFTP requests in a
 * row - a listing is OPENDIR, READDIRs until EOF, and CLOSE - and is
 * answered once, as a `sftp_reply` event from `s:pump()`. Reads land in
 * the program's region and writes are sent from it (`sftpc_fetch`,
 * `sftpc_put`), so a file's bytes never become a Lua string.
 */
static struct lssh *check_ssh(lua_State *L);

enum { COP_SIMPLE, COP_OPEN, COP_LIST, COP_JOB };

struct cop {
    int used;
    int kind;
    const char *op;             /* the event's `op` */
    lua_Integer lid;            /* the id the program was handed */
    int list;                   /* COP_LIST: the entries, in the registry */
    int listing;                /* COP_LIST: past OPENDIR, the handle is open */
    int closing;                /* COP_LIST: CLOSE sent */
    int err;                    /* COP_LIST: what went wrong before CLOSE */
    uint8_t h[SFTPC_HANDLE_MAX];
    size_t hn;
    struct sftpc_job job;
};

struct csftp {
    struct sftpc c;
    struct lssh *s;
    uint32_t chan;
    uint8_t *buf;               /* SFTPC_BUF_MIN, for replies other than DATA */
    uint8_t *q;                 /* what the channel's window has not taken */
    size_t q_n, q_cap;
    int lost;                   /* a queue that could not grow: the end */
    lua_Integer next_lid;
    struct cop op[SFTPC_SLOTS];
};

static void csftp_flush(struct csftp *f)
{
    size_t at = 0;
    while (at < f->q_n && f->s->pending_n < PENDING_MOST) {
        long took = ssh_conn_write(&f->s->c, f->chan, f->q + at, f->q_n - at, 0);
        if (took <= 0)
            break;
        at += (size_t)took;
    }
    memmove(f->q, f->q + at, f->q_n - at);
    f->q_n -= at;
}

static void csftp_send(void *ctx, const uint8_t *b, size_t n)
{
    struct csftp *f = ctx;
    if (f->lost)
        return;
    if (!f->q_n && f->s->pending_n < PENDING_MOST) {
        long took = ssh_conn_write(&f->s->c, f->chan, b, n, 0);
        if (took > 0) {
            b += took;
            n -= (size_t)took;
        }
    }
    if (!n)
        return;
    if (f->q_cap - f->q_n < n) {
        size_t cap = (f->q_n + n) * 2;
        uint8_t *p = realloc(f->q, cap);
        if (!p) {
            /* A hole in the stream would be read as other requests. */
            f->lost = 1;
            ssh_conn_close(&f->s->c, f->chan);
            return;
        }
        f->q = p;
        f->q_cap = cap;
    }
    memcpy(f->q + f->q_n, b, n);
    f->q_n += n;
}

static size_t csftp_room(void *ctx)
{
    struct csftp *f = ctx;
    if (f->q_n || f->s->pending_n >= PENDING_MOST)
        return 0;
    return ssh_conn_room(&f->s->c, f->chan);
}

static const char *kind_of(uint32_t permissions)
{
    switch (permissions & 0170000) {
    case 0100000: return "file";
    case 0040000: return "directory";
    case 0120000: return "link";
    default:      return "other";
    }
}

/* Attributes into the table on top of the stack, the names `attrs_of`
 * reads on the server's side. */
static void set_attrs(lua_State *L, const struct sftpc_attrs *a)
{
    if (a->flags & SFTPC_ATTR_SIZE)
        set_int(L, "size", (lua_Integer)a->size);
    if (a->flags & SFTPC_ATTR_PERMISSIONS) {
        set_int(L, "permissions", a->permissions & 07777);
        lua_pushstring(L, kind_of(a->permissions));
        lua_setfield(L, -2, "kind");
    }
    if (a->flags & SFTPC_ATTR_ACMODTIME) {
        set_int(L, "mtime", a->mtime);
        set_int(L, "atime", a->atime);
    }
}

static void cop_free(struct csftp *f, struct cop *o)
{
    if (o->list != LUA_NOREF && o->list != 0)
        luaL_unref(f->s->L, LUA_REGISTRYINDEX, o->list);
    memset(o, 0, sizeof *o);
}

/* The event for a finished operation, on top of the stack when there is a
 * list to put it in; NULL when there is not (the program is not pumping). */
static int cop_event(struct csftp *f, struct cop *o, int err, const char *msg, size_t msg_n)
{
    struct lssh *s = f->s;
    lua_State *L = s->L;
    if (!s->events)
        return 0;
    lua_createtable(L, 0, 8);
    lua_pushstring(L, "sftp_reply");
    lua_setfield(L, -2, "type");
    set_int(L, "chan", f->chan);
    set_int(L, "id", o->lid);
    lua_pushstring(L, o->op);
    lua_setfield(L, -2, "op");
    lua_pushboolean(L, err == SFTPC_OK);
    lua_setfield(L, -2, "ok");
    if (err != SFTPC_OK) {
        lua_pushstring(L, sftpc_error_text(err));
        lua_setfield(L, -2, "error");
        set_int(L, "code", err);
        if (msg && msg_n)
            set_str(L, "says", msg, msg_n);     /* the server's own line */
    }
    return 1;
}

static void cop_push(struct csftp *f)
{
    lua_State *L = f->s->L;
    lua_rawseti(L, f->s->events, (lua_Integer)lua_rawlen(L, f->s->events) + 1);
}

/* A listing's next step, after its handle is open: READDIR, or CLOSE once
 * the names are all in or something failed. */
static void list_next(struct csftp *f, struct cop *o)
{
    long id;
    if (!o->err && !o->closing)
        id = sftpc_readdir(&f->c, o->h, o->hn, o);
    else {
        o->closing = 1;
        id = sftpc_close(&f->c, o->h, o->hn, o);
    }
    if (id < 0) {
        /* Not even asked: the conversation is over. */
        if (cop_event(f, o, (int)id, NULL, 0))
            cop_push(f);
        cop_free(f, o);
    }
}

static void list_names(struct csftp *f, struct cop *o, const struct sftpc_reply *r)
{
    lua_State *L = f->s->L;
    struct sftpc_names it = r->names;
    struct sftpc_entry e;
    lua_rawgeti(L, LUA_REGISTRYINDEX, o->list);
    while (sftpc_names_next(&it, &e)) {
        if ((e.name_n == 1 && e.name[0] == '.') ||
            (e.name_n == 2 && e.name[0] == '.' && e.name[1] == '.'))
            continue;
        lua_createtable(L, 0, 6);
        set_str(L, "name", e.name, e.name_n);
        set_attrs(L, &e.attrs);
        lua_rawseti(L, -2, (lua_Integer)lua_rawlen(L, -2) + 1);
    }
    lua_pop(L, 1);
}

static void csftp_reply(void *ctx, const struct sftpc_reply *r)
{
    struct csftp *f = ctx;
    struct lssh *s = f->s;
    lua_State *L = s->L;
    struct cop *o = r->tag;

    if (r->req == SFTP_VERSION) {
        if (!s->events)
            return;
        lua_createtable(L, 0, 6);
        lua_pushstring(L, "sftp_ready");
        lua_setfield(L, -2, "type");
        set_int(L, "chan", f->chan);
        set_int(L, "read", f->c.io_read);
        set_int(L, "write", f->c.io_write);
        lua_pushboolean(L, (f->c.ext & SFTPC_EXT_POSIX_RENAME) != 0);
        lua_setfield(L, -2, "replaces");
        cop_push(f);
        return;
    }
    if (r->req == 0) {
        if (!s->events)
            return;
        lua_createtable(L, 0, 3);
        lua_pushstring(L, "sftp_ended");
        lua_setfield(L, -2, "type");
        set_int(L, "chan", f->chan);
        lua_pushstring(L, sftpc_error_text(r->err));
        lua_setfield(L, -2, "error");
        cop_push(f);
        return;
    }
    if (!o || !o->used)
        return;

    if (o->kind == COP_LIST) {
        if (!o->listing) {                      /* OPENDIR answered */
            if (r->err) {
                if (cop_event(f, o, r->err, r->msg, r->msg_n))
                    cop_push(f);
                cop_free(f, o);
                return;
            }
            memcpy(o->h, r->handle, r->handle_n);
            o->hn = r->handle_n;
            o->listing = 1;
            lua_createtable(L, 0, 0);
            o->list = luaL_ref(L, LUA_REGISTRYINDEX);
            list_next(f, o);
            return;
        }
        if (!o->closing) {                      /* READDIR answered */
            if (r->err == SFTPC_OK)
                list_names(f, o, r);
            else if (r->err != SFTPC_EOF)
                o->err = r->err;
            else
                o->closing = 1;
            if (r->err)
                o->closing = 1;
            list_next(f, o);
            return;
        }
        /* CLOSE answered: the listing, or what stopped it. */
        int err = o->err ? o->err : r->err;
        if (cop_event(f, o, err, r->msg, r->msg_n)) {
            if (err == SFTPC_OK) {
                lua_rawgeti(L, LUA_REGISTRYINDEX, o->list);
                lua_setfield(L, -2, "entries");
            }
            cop_push(f);
        }
        cop_free(f, o);
        return;
    }

    if (cop_event(f, o, r->err, r->msg, r->msg_n)) {
        if (r->err == SFTPC_OK) {
            if (o->kind == COP_OPEN)
                set_str(L, "handle", r->handle, r->handle_n);
            else if (o->kind == COP_JOB)
                set_int(L, "n", (lua_Integer)r->data_n);
            else if (r->req == SFTP_STAT || r->req == SFTP_LSTAT || r->req == SFTP_FSTAT)
                set_attrs(L, &r->attrs);
            else if (r->req == SFTP_REALPATH) {
                struct sftpc_names it = r->names;
                struct sftpc_entry e;
                if (sftpc_names_next(&it, &e))
                    set_str(L, "path", e.name, e.name_n);
            }
        }
        cop_push(f);
    }
    cop_free(f, o);
}

static void csftp_free(struct lssh *s, uint32_t chan)
{
    struct csftp *f = s->csftp[chan];
    if (!f)
        return;
    for (int i = 0; i < SFTPC_SLOTS; i++)
        if (f->op[i].used)
            cop_free(f, &f->op[i]);
    free(f->buf);
    free(f->q);
    free(f);
    s->csftp[chan] = NULL;
}

/* `s:sftp()`: a session asking for the `sftp` subsystem; its channel. The
 * `sftp_ready` event says when requests may be made. */
static int l_sftp(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    struct csftp *f;
    if (s->c.role != SSH_CLIENT)
        return luaL_error(L, "SFTP's client is a client's");
    f = calloc(1, sizeof *f);
    if (!f || !(f->buf = malloc(SFTPC_BUF_MIN))) {
        free(f);
        lua_pushnil(L);
        lua_pushstring(L, "no memory for SFTP");
        return 2;
    }
    s->L = L;
    int chan = ssh_conn_open_subsystem(&s->c, "sftp");
    flush(s);
    if (chan < 0) {
        free(f->buf);
        free(f);
        lua_pushnil(L);
        lua_pushstring(L, "no channel free");
        return 2;
    }
    f->s = s;
    f->chan = (uint32_t)chan;
    s->csftp[chan] = f;
    lua_pushinteger(L, chan);
    return 1;
}

static struct csftp *csftp_arg(lua_State *L, struct lssh *s)
{
    lua_Integer chan = luaL_checkinteger(L, 2);
    luaL_argcheck(L, chan >= 0 && chan < SSH_CHANNELS && s->csftp[chan], 2,
                  "no SFTP client on that channel");
    s->L = L;
    return s->csftp[chan];
}

static struct cop *cop_new(struct csftp *f, int kind, const char *op)
{
    for (int i = 0; i < SFTPC_SLOTS; i++)
        if (!f->op[i].used) {
            struct cop *o = &f->op[i];
            memset(o, 0, sizeof *o);
            o->used = 1;
            o->kind = kind;
            o->op = op;
            o->list = LUA_NOREF;
            o->lid = ++f->next_lid;
            return o;
        }
    return NULL;
}

/* A request made: the operation's id, or nil and why. */
static int cop_asked(lua_State *L, struct csftp *f, struct cop *o, long id)
{
    flush(f->s);
    if (id < 0) {
        cop_free(f, o);
        lua_pushnil(L);
        lua_pushstring(L, sftpc_error_text((int)id));
        return 2;
    }
    lua_pushinteger(L, o->lid);
    return 1;
}

static int no_op(lua_State *L)
{
    lua_pushnil(L);
    lua_pushstring(L, sftpc_error_text(SFTPC_BUSY));
    return 2;
}

/* The path at `at`, refused past what SFTP is sent. */
static const char *path_arg(lua_State *L, int at, size_t *n)
{
    const char *p = luaL_checklstring(L, at, n);
    luaL_argcheck(L, *n <= SFTPC_PATH_MAX, at, "a path of 4096 bytes at most");
    return p;
}

static const uint8_t *handle_arg(lua_State *L, int at, size_t *n)
{
    const char *h = luaL_checklstring(L, at, n);
    luaL_argcheck(L, *n > 0 && *n <= SFTPC_HANDLE_MAX, at, "not a handle");
    return (const uint8_t *)h;
}

/* realpath, stat, lstat, mkdir, rmdir, remove: one path each. */
static int path_op(lua_State *L, const char *op)
{
    struct lssh *s = check_ssh(L);
    struct csftp *f = csftp_arg(L, s);
    size_t n;
    const char *path = path_arg(L, 3, &n);
    struct cop *o = cop_new(f, COP_SIMPLE, op);
    long id;
    if (!o)
        return no_op(L);
    if (!strcmp(op, "realpath"))
        id = sftpc_realpath(&f->c, path, n, o);
    else if (!strcmp(op, "stat"))
        id = sftpc_stat(&f->c, path, n, lua_toboolean(L, 4), o);
    else if (!strcmp(op, "mkdir")) {
        struct sftpc_attrs a = { SFTPC_ATTR_PERMISSIONS, 0, 0, 0, 0755, 0, 0 };
        id = sftpc_mkdir(&f->c, path, n, &a, o);
    } else if (!strcmp(op, "rmdir"))
        id = sftpc_rmdir(&f->c, path, n, o);
    else
        id = sftpc_remove(&f->c, path, n, o);
    return cop_asked(L, f, o, id);
}

/* `s:sftp_realpath(chan, path)`: { path = } */
static int l_sftp_realpath(lua_State *L) { return path_op(L, "realpath"); }
/* `s:sftp_stat(chan, path [, nofollow])`: { size, kind, permissions, mtime, atime } */
static int l_sftp_stat(lua_State *L)     { return path_op(L, "stat"); }
static int l_sftp_mkdir(lua_State *L)    { return path_op(L, "mkdir"); }
static int l_sftp_rmdir(lua_State *L)    { return path_op(L, "rmdir"); }
static int l_sftp_remove(lua_State *L)   { return path_op(L, "remove"); }

/* `s:sftp_rename(chan, from, to [, replace])`: `replace` asks for
 * posix-rename@openssh.com, which replaces what is at `to`. */
static int l_sftp_rename(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    struct csftp *f = csftp_arg(L, s);
    size_t fn, tn;
    const char *from = path_arg(L, 3, &fn), *to = path_arg(L, 4, &tn);
    struct cop *o = cop_new(f, COP_SIMPLE, "rename");
    if (!o)
        return no_op(L);
    return cop_asked(L, f, o, sftpc_rename(&f->c, from, fn, to, tn, lua_toboolean(L, 5), o));
}

/* `s:sftp_setdate(chan, path, mtime)`: the file's date, its access the same. */
static int l_sftp_setdate(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    struct csftp *f = csftp_arg(L, s);
    size_t n;
    const char *path = path_arg(L, 3, &n);
    lua_Integer t = luaL_checkinteger(L, 4);
    luaL_argcheck(L, t >= 0 && t <= 0xffffffffll, 4, "a date SFTP v3 cannot hold");
    struct sftpc_attrs a = { SFTPC_ATTR_ACMODTIME, 0, 0, 0, 0, (uint32_t)t, (uint32_t)t };
    struct cop *o = cop_new(f, COP_SIMPLE, "setdate");
    if (!o)
        return no_op(L);
    return cop_asked(L, f, o, sftpc_setstat(&f->c, path, n, &a, o));
}

/* `s:sftp_list(chan, path)`: { entries = { { name, size, kind, mtime, ... } } },
 * without "." and "..". */
static int l_sftp_list(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    struct csftp *f = csftp_arg(L, s);
    size_t n;
    const char *path = path_arg(L, 3, &n);
    struct cop *o = cop_new(f, COP_LIST, "list");
    if (!o)
        return no_op(L);
    return cop_asked(L, f, o, sftpc_opendir(&f->c, path, n, o));
}

/* `s:sftp_fopen(chan, path, mode)`: "r"; "w", made or emptied; "rw", made
 * when missing and kept when not, for a copy taken up again. { handle = } */
static int l_sftp_fopen(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    struct csftp *f = csftp_arg(L, s);
    size_t n;
    const char *path = path_arg(L, 3, &n);
    const char *mode = luaL_optstring(L, 4, "r");
    uint32_t flags;
    struct sftpc_attrs a = { SFTPC_ATTR_PERMISSIONS, 0, 0, 0, 0644, 0, 0 };
    if (!strcmp(mode, "r"))
        flags = SFTP_FXF_READ;
    else if (!strcmp(mode, "w"))
        flags = SFTP_FXF_WRITE | SFTP_FXF_CREAT | SFTP_FXF_TRUNC;
    else if (!strcmp(mode, "rw"))
        flags = SFTP_FXF_READ | SFTP_FXF_WRITE | SFTP_FXF_CREAT;
    else
        return luaL_argerror(L, 4, "\"r\", \"w\" or \"rw\"");
    struct cop *o = cop_new(f, COP_OPEN, "fopen");
    if (!o)
        return no_op(L);
    return cop_asked(L, f, o, sftpc_open(&f->c, path, n, flags,
                                         flags & SFTP_FXF_CREAT ? &a : NULL, o));
}

static int l_sftp_fclose(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    struct csftp *f = csftp_arg(L, s);
    size_t hn;
    const uint8_t *h = handle_arg(L, 3, &hn);
    struct cop *o = cop_new(f, COP_SIMPLE, "fclose");
    if (!o)
        return no_op(L);
    return cop_asked(L, f, o, sftpc_close(&f->c, h, hn, o));
}

/* `s:sftp_read(chan, handle, offset, at, n)`: the file from `offset` into
 * the region at `at`, `n` bytes, many READs in flight; { n = } is what
 * landed, fewer at the file's end. `s:sftp_write` the same the other way. */
static int job_op(lua_State *L, int put)
{
    struct lssh *s = check_ssh(L);
    struct csftp *f = csftp_arg(L, s);
    size_t hn;
    const uint8_t *h = handle_arg(L, 3, &hn);
    lua_Integer offset = luaL_checkinteger(L, 4);
    lua_Integer at = luaL_checkinteger(L, 5), n = luaL_checkinteger(L, 6);
    luaL_argcheck(L, offset >= 0, 4, "an offset in the file");
    luaL_argcheck(L, s->region, 5, "no region: s:sftp_region first");
    luaL_argcheck(L, at >= 0 && n > 0 && (lua_Unsigned)at <= s->region_size &&
                  (lua_Unsigned)n <= s->region_size - (size_t)at, 6, "outside the region");
    struct cop *o = cop_new(f, COP_JOB, put ? "write" : "read");
    if (!o)
        return no_op(L);
    int e = put ? sftpc_put(&f->c, &o->job, h, hn, (uint64_t)offset, s->region + at,
                            (size_t)n, o)
                : sftpc_fetch(&f->c, &o->job, h, hn, (uint64_t)offset, s->region + at,
                              (size_t)n, o);
    return cop_asked(L, f, o, e ? e : 0);
}

static int l_sftp_read(lua_State *L)  { return job_op(L, 0); }
static int l_sftp_write(lua_State *L) { return job_op(L, 1); }

/*
 * A bound channel's bytes, to its terminal and its log, in C; and what the
 * terminal answers - a cursor position, what it is - to the channel at
 * once, as a terminal on the wire would.
 */
static void fed(struct lssh *s, uint32_t chan, const uint8_t *data, size_t n)
{
    uint8_t answer[VT_REPLY_MAX];
    size_t k;

    vt_input(s->vt[chan], data, n);
    s->fed[chan] += n;
    if (s->log_at[chan]) {
        size_t room = s->log_size[chan] - s->log_n[chan];
        size_t take = n < room ? n : room;
        memcpy(s->log_at[chan] + s->log_n[chan], data, take);
        s->log_n[chan] += take;
        s->log_lost[chan] += n - take;
    }
    while ((k = vt_reply(s->vt[chan], answer, sizeof answer)) > 0)
        (void)ssh_conn_write(&s->c, chan, answer, k, 0);
}

/* An `output` event for a bound channel that had any since the pump began. */
static void record_output_of(struct lssh *s, uint32_t id)
{
    lua_State *L = s->L;
    {
        if (!s->events || !s->vt[id] || (!s->fed[id] && !s->log_lost[id]))
            return;
        lua_createtable(L, 0, 5);
        lua_pushliteral(L, "output");
        lua_setfield(L, -2, "type");
        set_int(L, "chan", id);
        set_int(L, "n", (lua_Integer)s->fed[id]);
        set_int(L, "log", (lua_Integer)s->log_n[id]);
        set_int(L, "lost", (lua_Integer)s->log_lost[id]);
        lua_rawseti(L, s->events, (lua_Integer)lua_rawlen(L, s->events) + 1);
    }
}

/* After a pump: one `output` event for each bound channel that had any. */
static void record_output(struct lssh *s)
{
    for (uint32_t id = 0; id < SSH_CHANNELS; id++)
        record_output_of(s, id);
}

/* A log region near full: the pump leaves the rest in the connection. */
static int logs_full(const struct lssh *s)
{
    for (uint32_t id = 0; id < SSH_CHANNELS; id++)
        if (s->log_at[id] && s->log_size[id] - s->log_n[id] < LOG_ROOM)
            return 1;
    return 0;
}

static void unbind(lua_State *L, struct lssh *s, uint32_t chan)
{
    if (s->vt[chan]) {
        luaL_unref(L, LUA_REGISTRYINDEX, s->vt_ref[chan]);
        s->vt[chan] = NULL;
        s->vt_ref[chan] = LUA_NOREF;
    }
    s->log_at[chan] = NULL;
    s->log_size[chan] = s->log_n[chan] = s->log_lost[chan] = 0;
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
        memcpy(s->key, ev->key, 32);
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
    case SSH_EV_SUBSYSTEM: {
        /* SFTP, once the program has given it a region for file bytes. */
        struct sftp_chan *f;
        if (ev->n != 4 || memcmp(ev->data, "sftp", 4) || !s->region || s->sftp[ev->chan])
            return 0;
        f = calloc(1, sizeof *f);
        if (!f || !(f->in.buf = malloc(SFTP_PACKET_MAX + 4))) {
            free(f);
            return 0;
        }
        s->sftp[ev->chan] = f;
        record(s, ev);
        return 1;
    }
    case SSH_EV_OPEN:
        record(s, ev);
        if (s->csftp[ev->chan]) {
            struct csftp *f = s->csftp[ev->chan];
            sftpc_init(&f->c, f->buf, SFTPC_BUF_MIN, csftp_send, csftp_room, csftp_reply, f);
        }
        return 0;
    case SSH_EV_DATA:
        if (s->csftp[ev->chan] && !ev->ext) {
            sftpc_input(&s->csftp[ev->chan]->c, ev->data, ev->n);
            return 0;
        }
        if (s->sftp[ev->chan]) {
            struct sftp_got g = { s, ev->chan };
            if (sftp_take(&s->sftp[ev->chan]->in, ev->data, ev->n, sftp_request, &g))
                ssh_conn_close(&s->c, ev->chan);
            return 0;
        }
        if (s->vt[ev->chan]) {
            fed(s, ev->chan, ev->data, ev->n);
            return 0;
        }
        record(s, ev);
        return 0;
    case SSH_EV_WRITABLE:
        if (s->csftp[ev->chan]) {
            csftp_flush(s->csftp[ev->chan]);
            sftpc_resume(&s->csftp[ev->chan]->c);
            return 0;
        }
        if (s->sftp[ev->chan]) {
            sftp_flush(s, ev->chan);
            return 0;
        }
        record(s, ev);
        return 0;
    case SSH_EV_CLOSE:
        /* What came before the close, said first; then the terminal is
         * let go, so the end of the pump does not say it again. */
        record_output_of(s, ev->chan);
        if (s->vt[ev->chan]) {
            s->fed[ev->chan] = 0;
            unbind(s->L, s, ev->chan);
        }
        sftp_free(s, ev->chan);
        if (s->csftp[ev->chan]) {
            sftpc_end(&s->csftp[ev->chan]->c, "the channel closed");
            csftp_free(s, ev->chan);
        }
        record(s, ev);
        return 0;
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

static int hexval(int c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/* `ssh.client(conn [, known])`: the client's side, on a connection. */
static int l_client(lua_State *L)
{
    luaL_checkany(L, 1);
    size_t kn = 0;
    const char *known = luaL_optlstring(L, 2, NULL, &kn);
    uint8_t seed[32];
    uint8_t none[32] = { 0 };

    if (known && kn != 64) {
        lua_pushnil(L);
        lua_pushstring(L, "a known key is 64 hex digits");
        return 2;
    }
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
    if (known) {
        for (int i = 0; i < 32; i++) {
            int hi = hexval(known[2 * i]), lo = hexval(known[2 * i + 1]);
            if (hi < 0 || lo < 0) {
                lua_pushnil(L);
                lua_pushstring(L, "a known key is 64 hex digits");
                return 2;
            }
            s->known[i] = (uint8_t)(hi << 4 | lo);
        }
        s->has_known = 1;
    }
    s->door = -1;
    s->id_door = -1;
    lua_pushvalue(L, 1);
    s->conn = luaL_ref(L, LUA_REGISTRYINDEX);
    s->L = L;
    struct ssh_io io = { s, on_send, on_random, on_sign, on_host_key, NULL, on_closed };
    ssh_conn_init(&s->c, SSH_CLIENT, &io, none, on_event, s);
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
    s->write_at = READ_AREA;
    s->let_in = 0;
    for (uint32_t id = 0; id < SSH_CHANNELS; id++)
        s->fed[id] = s->log_n[id] = s->log_lost[id] = 0;
    flush(s);
    for (uint32_t id = 0; id < SSH_CHANNELS; id++) {
        sftp_flush(s, id);
        if (s->csftp[id]) {
            /* A client's writes held back for room go on, now there may be. */
            csftp_flush(s->csftp[id]);
            sftpc_resume(&s->csftp[id]->c);
        }
    }
    flush(s);
    /* A sign-in is the program's to hear before what they ask for next. */
    while (!s->ended && !s->let_in) {
        size_t n = 0;
        /* WRITEs' data lies in the region until the program has written
         * it: past what it holds, the rest waits in the connection. */
        if (s->region && s->region_size - s->write_at < WRITE_ROOM)
            break;
        if (logs_full(s))
            break;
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
    record_output(s);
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

/* `s:password(user, password)`: the client signs in; the kit keeps the
 * bytes only until they are sent, then zeroes them. */
static int l_password(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    const char *user = luaL_checkstring(L, 2);
    size_t n = 0;
    const char *pw = luaL_checklstring(L, 3, &n);

    s->L = L;
    ssh_conn_auth_password(&s->c, user, (const uint8_t *)pw, n);
    flush(s);
    return 0;
}

/* This computer's key's public half, from the `sshclient` door; made there
 * on the first ask. 0, or the keyring's error (-1: not answered). */
static long id_public(long door, uint8_t pub[32], int *made)
{
    static struct sshid_request rq;
    struct sshid_reply rp;
    memset(&rq, 0, sizeof rq);
    rq.op = SSHID_OP_PUBLIC;
    if (ask_door(door, &rq, sizeof rq, &rp, sizeof rp))
        return -1;
    if (rp.error)
        return (long)rp.error;
    memcpy(pub, rp.key, 32);
    if (made)
        *made = (int)rp.made;
    return 0;
}

static const char *id_why(long e)
{
    switch (e) {
    case SSHID_ERR_LOCKED:  return "the keyring is locked: type the password "
                                   "first";
    case SSHID_ERR_NO_DISK: return "there is no disk to save a key on";
    case SSHID_ERR_DISK:    return "the keyring couldn't save a key";
    case -1:                return "the keyring did not answer";
    default:                return "the keyring has no key for this computer";
    }
}

/* `s:sign_in_key(user, door)`: the client signs in with this computer's
 * key. The kit asks the door for the public half now and for the signature
 * once the transport is ready; true, or nil and why. */
static int l_sign_in_key(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    const char *user = luaL_checkstring(L, 2);
    long door = (long)luaL_checkinteger(L, 3);
    uint8_t pub[32];
    long e = id_public(door, pub, NULL);

    if (e) {
        lua_pushnil(L);
        lua_pushstring(L, id_why(e));
        return 2;
    }
    s->L = L;
    s->id_door = door;
    s->client_key = 1;
    ssh_conn_auth_signer(&s->c, user, pub, on_client_sign, s);
    flush(s);
    lua_pushboolean(L, 1);
    return 1;
}

/* `s:keepalive()`: one sent, once signed in; the ones before it unanswered. */
static int l_keepalive(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    s->L = L;
    unsigned before = ssh_conn_keepalive(&s->c);
    flush(s);
    lua_pushinteger(L, (lua_Integer)before);
    return 1;
}

/* `s:bind(chan, vt)`: the channel's output to a VT Kit terminal, in C, and
 * its answers back; `s:bind(chan)` undoes it. */
static int l_bind(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = chan_arg(L);
    unbind(L, s, (uint32_t)chan);
    if (lua_isnoneornil(L, 3))
        return 0;
    struct vt *vt = luaL_checkudata(L, 3, VT_LUA_METATABLE);
    lua_pushvalue(L, 3);
    s->vt_ref[chan] = luaL_ref(L, LUA_REGISTRYINDEX);
    s->vt[chan] = vt;
    return 0;
}

/* `s:log(chan, at, size)`: a bound channel's output laid in the region at
 * `at` as well, from offset 0 each pump; `s:log(chan)` stops. */
static int l_log(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = chan_arg(L);
    if (lua_isnoneornil(L, 3)) {
        s->log_at[chan] = NULL;
        s->log_size[chan] = s->log_n[chan] = s->log_lost[chan] = 0;
        return 0;
    }
    lua_Integer at = luaL_checkinteger(L, 3);
    lua_Integer size = luaL_checkinteger(L, 4);
    luaL_argcheck(L, s->vt[chan] != NULL, 2, "a channel bound to a terminal");
    luaL_argcheck(L, at != 0 && size >= (lua_Integer)(2 * LOG_ROOM), 4,
                  "a region of at least 128 KB");
    s->log_at[chan] = (uint8_t *)(uintptr_t)at;
    s->log_size[chan] = (size_t)size;
    s->log_n[chan] = s->log_lost[chan] = 0;
    return 0;
}

/* `s:open(term, cols, rows [, command])`: a session, with a terminal when
 * `term` is a string, running `command` or a shell; its channel or nil. */
static int l_open(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    const char *term = lua_isstring(L, 2) ? lua_tostring(L, 2) : NULL;
    lua_Integer cols = luaL_optinteger(L, 3, 80), rows = luaL_optinteger(L, 4, 24);
    const char *command = luaL_optstring(L, 5, NULL);

    s->L = L;
    int chan = ssh_conn_open(&s->c, term, (uint32_t)cols, (uint32_t)rows, command);
    flush(s);
    if (chan < 0)
        return 0;
    lua_pushinteger(L, chan);
    return 1;
}

static int l_resize(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = chan_arg(L);

    s->L = L;
    ssh_conn_resize(&s->c, (uint32_t)chan, (uint32_t)luaL_checkinteger(L, 3),
                    (uint32_t)luaL_checkinteger(L, 4));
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
    s->L = L;
    s->events = 0;
    for (uint32_t id = 0; id < SSH_CHANNELS; id++) {
        sftp_free(s, id);
        csftp_free(s, id);
        unbind(L, s, id);
    }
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



/* `s:sftp_region(at, size)`: the program's region, mapped at `at`, for the
 * bytes of files; SFTP is refused until it is given. */
static int l_sftp_region(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    lua_Integer at = luaL_checkinteger(L, 2);
    lua_Integer size = luaL_checkinteger(L, 3);
    luaL_argcheck(L, at != 0 && size >= (lua_Integer)(READ_AREA + WRITE_ROOM), 3,
                  "a region of at least 768 KB");
    s->region = (uint8_t *)(uintptr_t)at;
    s->region_size = (size_t)size;
    return 0;
}

static int sftp_chan_arg(lua_State *L, struct lssh *s)
{
    lua_Integer chan = luaL_checkinteger(L, 2);
    luaL_argcheck(L, chan >= 0 && chan < SSH_CHANNELS && s->sftp[chan], 2, "no SFTP channel");
    return (int)chan;
}

static int l_sftp_status(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = sftp_chan_arg(L, s);
    s->L = L;
    sftp_say_status(s, (uint32_t)chan, (uint32_t)luaL_checkinteger(L, 3),
                    (uint32_t)luaL_checkinteger(L, 4), luaL_optstring(L, 5, ""));
    flush(s);
    return 0;
}

static int l_sftp_handle(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = sftp_chan_arg(L, s);
    size_t n;
    const char *h = luaL_checklstring(L, 4, &n);
    uint8_t *p;
    s->L = L;
    luaL_argcheck(L, n <= 256, 4, "a handle is 256 bytes at most");
    if ((p = sftp_room(s, (uint32_t)chan, n + 32)))
        sftp_sent(s, (uint32_t)chan,
                  sftp_handle(p, n + 32, (uint32_t)luaL_checkinteger(L, 3), h, n));
    flush(s);
    return 0;
}

/* `s:sftp_data(chan, id, n)`: the first `n` bytes of the region, where
 * `fs.read_into` put them. */
static int l_sftp_data(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = sftp_chan_arg(L, s);
    lua_Integer n = luaL_checkinteger(L, 4);
    uint8_t *p;
    s->L = L;
    luaL_argcheck(L, n >= 0 && n <= (lua_Integer)READ_AREA, 4, "more than a read holds");
    if ((p = sftp_room(s, (uint32_t)chan, (size_t)n + 32)))
        sftp_sent(s, (uint32_t)chan, sftp_data(p, (size_t)n + 32,
                  (uint32_t)luaL_checkinteger(L, 3), s->region, (size_t)n));
    flush(s);
    return 0;
}

/* A table's `size`, `kind` and `mtime` as SFTP's attributes. */
static void attrs_of(lua_State *L, int at, struct sftp_attrs *a)
{
    memset(a, 0, sizeof *a);
    lua_getfield(L, at, "size");
    if (lua_isinteger(L, -1)) {
        a->has_size = 1;
        a->size = (uint64_t)lua_tointeger(L, -1);
    }
    lua_pop(L, 1);
    lua_getfield(L, at, "kind");
    a->permissions = lua_isstring(L, -1) && !strcmp(lua_tostring(L, -1), "directory")
                     ? 040755u : 0100644u;
    lua_pop(L, 1);
    lua_getfield(L, at, "mtime");
    if (lua_isinteger(L, -1) && lua_tointeger(L, -1) > 0) {
        a->has_time = 1;
        a->mtime = (uint32_t)lua_tointeger(L, -1);
    }
    lua_pop(L, 1);
}

static int l_sftp_attrs(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = sftp_chan_arg(L, s);
    struct sftp_attrs a;
    uint8_t *p;
    luaL_checktype(L, 4, LUA_TTABLE);
    attrs_of(L, 4, &a);
    s->L = L;
    if ((p = sftp_room(s, (uint32_t)chan, 64)))
        sftp_sent(s, (uint32_t)chan, sftp_attrs_reply(p, 64, (uint32_t)luaL_checkinteger(L, 3), &a));
    flush(s);
    return 0;
}

/* An entry's string field, or `or_else`; its length in `n`. */
static const char *field_str(lua_State *L, int at, const char *k, const char *or_else, size_t *n)
{
    const char *v;
    lua_getfield(L, at, k);
    v = lua_type(L, -1) == LUA_TSTRING ? lua_tolstring(L, -1, n) : NULL;
    lua_pop(L, 1);                      /* the string stays in the entry */
    if (!v) {
        v = or_else;
        *n = or_else ? strlen(or_else) : 0;
    }
    return v;
}

/* `s:sftp_name(chan, id, entries)`: each { name, long, size, kind, mtime }. */
static int l_sftp_name(lua_State *L)
{
    struct lssh *s = check_ssh(L);
    int chan = sftp_chan_arg(L, s);
    uint32_t id = (uint32_t)luaL_checkinteger(L, 3);
    size_t count, most = 64;
    struct sftp_name nm;
    uint8_t *p;
    luaL_checktype(L, 4, LUA_TTABLE);
    count = lua_rawlen(L, 4);
    for (size_t i = 1; i <= count; i++) {
        size_t a, b;
        lua_rawgeti(L, 4, (lua_Integer)i);
        luaL_checktype(L, -1, LUA_TTABLE);
        const char *name = field_str(L, -1, "name", "", &a);
        field_str(L, -1, "long", name, &b);
        most += a + b + 64;
        lua_pop(L, 1);
    }
    s->L = L;
    if (!(p = sftp_room(s, (uint32_t)chan, most)))
        return 0;
    sftp_name_begin(&nm, p, most, id);
    for (size_t i = 1; i <= count; i++) {
        size_t a, b;
        struct sftp_attrs at;
        lua_rawgeti(L, 4, (lua_Integer)i);
        int e = lua_gettop(L);
        const char *name = field_str(L, e, "name", "", &a);
        const char *lng = field_str(L, e, "long", name, &b);
        attrs_of(L, e, &at);
        sftp_name_add(&nm, name, a, lng, b, &at);
        lua_settop(L, 4);
    }
    sftp_sent(s, (uint32_t)chan, sftp_name_end(&nm));
    flush(s);
    return 0;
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

/* `ssh.rekey(door)`: a new host key, the old one gone; its fingerprint,
 * or nil and why. */
static int l_rekey(lua_State *L)
{
    struct sshkey_request rq = { 0 };
    struct sshkey_reply rp;
    char text[52];
    rq.op = SSHKEY_OP_REKEY;
    if (ask_keyring((long)luaL_checkinteger(L, 1), &rq, &rp)) {
        lua_pushnil(L);
        lua_pushstring(L, "the keyring couldn't make a new key");
        return 2;
    }
    ssh_fingerprint_text(rp.key, text);
    lua_pushstring(L, text);
    return 1;
}

/* `ssh.keypair(comment)`: a new Ed25519 key pair for another machine - the
 * private key as OpenSSH's file, the public as an `id_ed25519.pub` line,
 * and its fingerprint. Made from the hardware's randomness here, in the
 * caller's own process: the private half is handed back once and never
 * kept by anything else (`docs/servers-rework.html`). */
static int l_keypair(lua_State *L)
{
    size_t cn;
    const char *comment = luaL_checklstring(L, 1, &cn);
    uint8_t seed[32], pub[32], word[4];
    char file[1200], line[400], text[52];
    if (cn > 255 || memchr(comment, '\n', cn)) {
        lua_pushnil(L);
        lua_pushstring(L, "a key's comment is one line of 255 characters at most");
        return 2;
    }
    if (kosmos_entropy(seed, sizeof seed) != (long)sizeof seed
        || kosmos_entropy(word, sizeof word) != (long)sizeof word) {
        lua_pushnil(L);
        lua_pushstring(L, "this machine has no source of randomness");
        return 2;
    }
    ed25519_public(pub, seed);
    size_t fn = ssh_private_file(seed, pub, comment,
                                 (uint32_t)word[0] << 24 | (uint32_t)word[1] << 16 |
                                 (uint32_t)word[2] << 8 | word[3], file, sizeof file);
    memset(seed, 0, sizeof seed);
    size_t ln = ssh_public_line(pub, comment, line, sizeof line);
    if (!fn || !ln) {
        memset(file, 0, sizeof file);
        lua_pushnil(L);
        lua_pushstring(L, "couldn't write the key");
        return 2;
    }
    ssh_fingerprint_text(pub, text);
    lua_pushlstring(L, file, fn);
    memset(file, 0, sizeof file);
    lua_pushlstring(L, line, ln);
    lua_pushstring(L, text);
    return 3;
}

/* `ssh.identity(door)`: this computer's key - its OpenSSH public line, to
 * paste into another machine's `authorized_keys`, its fingerprint, and
 * whether this ask made it. */
static int l_identity(lua_State *L)
{
    long door = (long)luaL_checkinteger(L, 1);
    uint8_t pub[32];
    char line[400], text[52];
    int made = 0;
    long e = id_public(door, pub, &made);

    if (e) {
        lua_pushnil(L);
        lua_pushstring(L, id_why(e));
        return 2;
    }
    size_t ln = ssh_public_line(pub, "kosmos", line, sizeof line);
    ssh_fingerprint_text(pub, text);
    lua_createtable(L, 0, 3);
    lua_pushlstring(L, line, ln);
    lua_setfield(L, -2, "line");
    lua_pushstring(L, text);
    lua_setfield(L, -2, "fingerprint");
    lua_pushboolean(L, made);
    lua_setfield(L, -2, "made");
    return 1;
}

/* The passwords on the `sshclient` door: `keyproto.h`, kind SSH. */
static const char *const KEY_WHY[] = {
    [KEY_ERR_BAD_OP] = "the keyring did not understand",
    [KEY_ERR_NOT_THIS_DOOR] = "this program may not ask for that",
    [KEY_ERR_NONE] = "the keyring has nothing for that",
    [KEY_ERR_FULL] = "the keyring is full",
    [KEY_ERR_DISK] = "the keyring couldn't write its file",
    [KEY_ERR_SEALED] = "the keyring did not open",
    [KEY_ERR_TOO_LONG] = "that password is too long to save",
    [KEY_ERR_LOCKED] = "the keyring is locked: type the password first",
};

static int key_ask(lua_State *L, long door, struct key_request *rq, struct key_reply *rp)
{
    int asked = ask_door(door, rq, sizeof *rq, rp, sizeof *rp);
    memset(rq, 0, sizeof *rq);
    if (asked || rp->error) {
        uint32_t e = asked ? KEY_ERR_BAD_OP : rp->error;
        memset(rp, 0, sizeof *rp);
        lua_pushnil(L);
        lua_pushstring(L, e < sizeof KEY_WHY / sizeof KEY_WHY[0] && KEY_WHY[e]
                          ? KEY_WHY[e] : "the keyring refused");
        return 2;
    }
    return 0;
}

static void key_names(lua_State *L, struct key_request *rq, int at)
{
    size_t sn, an;
    const char *service = luaL_checklstring(L, at, &sn);
    const char *account = luaL_checklstring(L, at + 1, &an);
    luaL_argcheck(L, sn > 0 && sn < KEY_SERVICE_MAX, at, "a service of 1 to 127 bytes");
    luaL_argcheck(L, an > 0 && an < KEY_ACCOUNT_MAX, at + 1, "a user of 1 to 63 bytes");
    memset(rq, 0, sizeof *rq);
    rq->entry.kind = KEY_KIND_SSH;
    memcpy(rq->entry.service, service, sn);
    memcpy(rq->entry.account, account, an);
}

static int l_password_get(lua_State *L)
{
    long door = (long)luaL_checkinteger(L, 1);
    static struct key_request rq;
    static struct key_reply rp;
    key_names(L, &rq, 2);
    rq.op = KEY_OP_GET;
    if (key_ask(L, door, &rq, &rp))
        return 2;
    lua_pushlstring(L, (const char *)rp.secret,
                    rp.secret_bytes <= KEY_SECRET_MAX ? rp.secret_bytes : 0);
    memset(&rp, 0, sizeof rp);
    return 1;
}

static int l_password_keep(lua_State *L)
{
    long door = (long)luaL_checkinteger(L, 1);
    static struct key_request rq;
    static struct key_reply rp;
    size_t pn, tn = 0;
    key_names(L, &rq, 2);
    const char *pw = luaL_checklstring(L, 4, &pn);
    const char *title = luaL_optlstring(L, 5, "", &tn);
    if (pn == 0 || pn > KEY_SECRET_MAX) {
        memset(&rq, 0, sizeof rq);
        lua_pushnil(L);
        lua_pushstring(L, KEY_WHY[pn ? KEY_ERR_TOO_LONG : KEY_ERR_BAD_OP]);
        return 2;
    }
    rq.op = KEY_OP_PUT;
    rq.secret_bytes = (uint32_t)pn;
    memcpy(rq.secret, pw, pn);
    memcpy(rq.entry.title, title, tn < KEY_TITLE_MAX ? tn : KEY_TITLE_MAX - 1);
    if (key_ask(L, door, &rq, &rp))
        return 2;
    memset(&rp, 0, sizeof rp);
    lua_pushboolean(L, 1);
    return 1;
}

/* Forgotten by its id, found by walking the door's own entries. */
static int l_password_forget(lua_State *L)
{
    long door = (long)luaL_checkinteger(L, 1);
    static struct key_request rq, want;
    static struct key_reply rp;
    uint32_t after = 0;
    key_names(L, &want, 2);
    for (;;) {
        memset(&rq, 0, sizeof rq);
        rq.op = KEY_OP_LIST;
        rq.entry.id = after;
        if (ask_door(door, &rq, sizeof rq, &rp, sizeof rp) || rp.error)
            break;
        after = rp.entry.id;
        if (rp.entry.kind == KEY_KIND_SSH && !strcmp(rp.entry.service, want.entry.service)
            && !strcmp(rp.entry.account, want.entry.account)) {
            memset(&rq, 0, sizeof rq);
            rq.op = KEY_OP_FORGET;
            rq.entry.id = rp.entry.id;
            if (key_ask(L, door, &rq, &rp))
                return 2;
            lua_pushboolean(L, 1);
            return 1;
        }
    }
    memset(&rp, 0, sizeof rp);
    lua_pushnil(L);
    lua_pushstring(L, KEY_WHY[KEY_ERR_NONE]);
    return 2;
}

/* `ssh.keys(door)`: the keys let in, as { name, fingerprint, added, used }
 * each, the dates in seconds since 1970 and 0 when not known. */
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
        lua_createtable(L, 0, 4);
        lua_pushlstring(L, rp.name, strnlen(rp.name, sizeof rp.name));
        lua_setfield(L, -2, "name");
        lua_pushstring(L, text);
        lua_setfield(L, -2, "fingerprint");
        lua_pushinteger(L, (lua_Integer)rp.added);
        lua_setfield(L, -2, "added");
        lua_pushinteger(L, (lua_Integer)rp.used);
        lua_setfield(L, -2, "used");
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
        lua_pushstring(L, "the keyring couldn't save it");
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
            lua_pushstring(L, "the keyring couldn't remove it");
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
        { "client", l_client },
        { "host",   l_host },
        { "keys",   l_keys },
        { "allow",  l_allow },
        { "forbid", l_forbid },
        { "rekey",  l_rekey },
        { "keypair", l_keypair },
        { "identity", l_identity },
        { "password", l_password_get },
        { "keep_password", l_password_keep },
        { "forget_password", l_password_forget },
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
        { "password",   l_password },
        { "sign_in_key", l_sign_in_key },
        { "keepalive",  l_keepalive },
        { "bind",       l_bind },
        { "log",        l_log },
        { "open",       l_open },
        { "resize",     l_resize },
        { "waiting",    l_waiting },
        { "ended",      l_ended },
        { "exchanges",  l_exchanges },
        { "sftp_region", l_sftp_region },
        { "sftp_status", l_sftp_status },
        { "sftp_handle", l_sftp_handle },
        { "sftp_data",   l_sftp_data },
        { "sftp_attrs",  l_sftp_attrs },
        { "sftp_name",   l_sftp_name },
        { "sftp",          l_sftp },
        { "sftp_realpath", l_sftp_realpath },
        { "sftp_stat",     l_sftp_stat },
        { "sftp_list",     l_sftp_list },
        { "sftp_mkdir",    l_sftp_mkdir },
        { "sftp_rmdir",    l_sftp_rmdir },
        { "sftp_remove",   l_sftp_remove },
        { "sftp_rename",   l_sftp_rename },
        { "sftp_setdate",  l_sftp_setdate },
        { "sftp_fopen",    l_sftp_fopen },
        { "sftp_fclose",   l_sftp_fclose },
        { "sftp_read",     l_sftp_read },
        { "sftp_write",    l_sftp_write },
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

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SSH Kit above the transport (`user/include/ssh.h`, `docs/ssh.md`
 * S4): user authentication (RFC 4252) and session channels (RFC 4254), for
 * a server and for a client, in one file because most of a channel is the
 * same from either end.
 *
 * Everything that decides who is let in is the caller's: a key is asked
 * about with `SSH_EV_KEY` and a password handed over with
 * `SSH_EV_PASSWORD`, because the keyring knows both and this kit knows
 * neither. What this file checks itself is what only bytes can say: that a
 * `publickey` signature is the key's, over exactly what RFC 4252 7 says is
 * signed - this session's id first, so a signature from another session
 * cannot be replayed into this one.
 */

#include <ssh.h>
#include <crypto.h>
#include "sftp_client.h"
#include <stddef.h>
#include <string.h>

static const char METHODS[] = "publickey,password";

static void wipe(void *p, size_t n)
{
    volatile uint8_t *v = p;
    while (n--)
        *v++ = 0;
}

static int emit(struct ssh_conn *c, struct ssh_event *e)
{
    return c->event ? c->event(c->ctx, e) : 0;
}

static void send_wr(struct ssh_conn *c, struct ssh_wr *w)
{
    if (!w->over)
        (void)ssh_send(&c->s, w->p, w->n);
}

static struct ssh_chan *chan_at(struct ssh_conn *c, uint32_t id)
{
    if (id >= SSH_CHANNELS || !c->chan[id].used)
        return NULL;
    return &c->chan[id];
}

static void protocol_error(struct ssh_conn *c, const char *why)
{
    ssh_disconnect(&c->s, SSH_DISCONNECT_PROTOCOL_ERROR, why);
}

/* ---- user authentication: the server ---------------------------------- */

static void auth_failure(struct ssh_conn *c, int counts)
{
    uint8_t p[64];
    struct ssh_wr w;
    if (counts && ++c->failures >= SSH_AUTH_TRIES) {
        ssh_disconnect(&c->s, SSH_DISCONNECT_NO_MORE_AUTH_METHODS,
                       "too many tries to sign in");
        return;
    }
    ssh_wr_init(&w, p, sizeof p);
    ssh_put_u8(&w, SSH_MSG_USERAUTH_FAILURE);
    ssh_put_cstr(&w, METHODS);
    ssh_put_bool(&w, 0);
    send_wr(c, &w);
}

static void auth_success(struct ssh_conn *c)
{
    uint8_t p = SSH_MSG_USERAUTH_SUCCESS;
    struct ssh_event e = { 0 };
    c->authed = 1;
    (void)ssh_send(&c->s, &p, 1);
    e.type = SSH_EV_AUTH_OK;
    e.user = c->user;
    e.user_n = strlen(c->user);
    emit(c, &e);
}

/* What a `publickey` signature covers (RFC 4252 7), into `w`. */
static void signed_part(const struct ssh_conn *c, struct ssh_wr *w,
                        const char *user, size_t user_n, const uint8_t *blob, size_t blob_n)
{
    ssh_put_str(w, c->s.session_id, 32);
    ssh_put_u8(w, SSH_MSG_USERAUTH_REQUEST);
    ssh_put_str(w, user, user_n);
    ssh_put_cstr(w, "ssh-connection");
    ssh_put_cstr(w, "publickey");
    ssh_put_bool(w, 1);
    ssh_put_cstr(w, "ssh-ed25519");
    ssh_put_str(w, blob, blob_n);
}

static void got_auth_request(struct ssh_conn *c, const uint8_t *p, size_t n)
{
    struct ssh_rd r;
    const uint8_t *user, *service, *method;
    uint32_t user_n, service_n, method_n;

    if (c->authed)
        return;                 /* RFC 4252 5.1: ignored once signed in */
    if (c->auth_pending) {
        protocol_error(c, "a request during the password check");
        return;
    }
    ssh_rd_init(&r, p, n);
    r.at = 1;
    if (ssh_get_str(&r, &user, &user_n) || ssh_get_str(&r, &service, &service_n) ||
        ssh_get_str(&r, &method, &method_n)) {
        protocol_error(c, "a USERAUTH_REQUEST cut short");
        return;
    }
    if (user_n == 0 || user_n >= sizeof c->user || memchr(user, 0, user_n) ||
        service_n != 14 || memcmp(service, "ssh-connection", 14) != 0) {
        auth_failure(c, 1);
        return;
    }
    memcpy(c->user, user, user_n);
    c->user[user_n] = 0;

    struct ssh_event e = { 0 };
    e.user = c->user;
    e.user_n = user_n;

    if (method_n == 8 && memcmp(method, "password", 8) == 0) {
        int change;
        const uint8_t *pw;
        uint32_t pw_n;
        if (ssh_get_bool(&r, &change) || ssh_get_str(&r, &pw, &pw_n) || change) {
            auth_failure(c, 1);
            return;
        }
        c->auth_pending = 1;
        e.type = SSH_EV_PASSWORD;
        e.data = pw;
        e.n = pw_n;
        emit(c, &e);
        /* The password is in the transport's packet, which is wiped by
         * whoever called us once dispatch returns; and here too. */
        wipe((void *)pw, pw_n);
        return;
    }

    if (method_n == 9 && memcmp(method, "publickey", 9) == 0) {
        int has_sig;
        const uint8_t *alg, *blob, *sigblob, *pub, *sig;
        uint32_t alg_n, blob_n, sigblob_n, pub_n, sig_n;
        struct ssh_rd kr;
        if (ssh_get_bool(&r, &has_sig) || ssh_get_str(&r, &alg, &alg_n) ||
            ssh_get_str(&r, &blob, &blob_n)) {
            auth_failure(c, 1);
            return;
        }
        ssh_rd_init(&kr, blob, blob_n);
        if (alg_n != 11 || memcmp(alg, "ssh-ed25519", 11) != 0 ||
            ssh_get_is(&kr, "ssh-ed25519") != 1 || ssh_get_str(&kr, &pub, &pub_n) ||
            pub_n != 32 || kr.at != blob_n) {
            auth_failure(c, 0);     /* a type we do not take: not a wrong try */
            return;
        }
        e.type = SSH_EV_KEY;
        e.key = pub;
        if (!has_sig) {
            /* Only asked whether this key would do (RFC 4252 7). */
            if (emit(c, &e) == 1) {
                uint8_t q[128];
                struct ssh_wr w;
                ssh_wr_init(&w, q, sizeof q);
                ssh_put_u8(&w, SSH_MSG_USERAUTH_PK_OK);
                ssh_put_str(&w, alg, alg_n);
                ssh_put_str(&w, blob, blob_n);
                send_wr(c, &w);
            } else {
                auth_failure(c, 0);
            }
            return;
        }
        struct ssh_rd sr;
        if (ssh_get_str(&r, &sigblob, &sigblob_n)) {
            auth_failure(c, 1);
            return;
        }
        ssh_rd_init(&sr, sigblob, sigblob_n);
        if (ssh_get_is(&sr, "ssh-ed25519") != 1 || ssh_get_str(&sr, &sig, &sig_n) ||
            sig_n != 64) {
            auth_failure(c, 1);
            return;
        }
        uint8_t m[512];
        struct ssh_wr w;
        ssh_wr_init(&w, m, sizeof m);
        signed_part(c, &w, c->user, user_n, blob, blob_n);
        if (w.over || ed25519_verify(sig, m, w.n, pub) != 0 || emit(c, &e) != 1) {
            auth_failure(c, 1);
            return;
        }
        auth_success(c);
        return;
    }

    /* "none", "keyboard-interactive" and the rest: say what is offered. */
    auth_failure(c, method_n == 4 && memcmp(method, "none", 4) == 0 ? 0 : 1);
}

void ssh_conn_auth(struct ssh_conn *c, int ok)
{
    if (!c->auth_pending || c->s.closed)
        return;
    c->auth_pending = 0;
    if (ok)
        auth_success(c);
    else
        auth_failure(c, 1);
}

/* ---- user authentication: the client ---------------------------------- */

static void send_auth(struct ssh_conn *c)
{
    uint8_t q[600];
    struct ssh_wr w;
    size_t un = strlen(c->user);
    ssh_wr_init(&w, q, sizeof q);
    ssh_put_u8(&w, SSH_MSG_USERAUTH_REQUEST);
    ssh_put_str(&w, c->user, un);
    ssh_put_cstr(&w, "ssh-connection");
    if (c->want_auth == 1 || c->want_auth == 3) {
        uint8_t blob[51], m[512], sig[64];
        struct ssh_wr mw, sw;
        uint8_t sigblob[96];
        size_t blob_n = ssh_ed25519_blob(c->key_pub, blob);
        ssh_wr_init(&mw, m, sizeof m);
        signed_part(c, &mw, c->user, un, blob, blob_n);
        if (c->want_auth == 1) {
            ed25519_sign(sig, m, mw.n, c->key_seed, c->key_pub);
        } else if (mw.over || !c->signer || c->signer(c->signer_ctx, m, mw.n, sig) != 0) {
            /* No signature: nothing sent, and the caller told it was refused. */
            struct ssh_event e = { 0 };
            wipe(q, sizeof q);
            c->want_auth = 0;
            e.type = SSH_EV_AUTH_FAILED;
            emit(c, &e);
            return;
        }
        ssh_wr_init(&sw, sigblob, sizeof sigblob);
        ssh_put_cstr(&sw, "ssh-ed25519");
        ssh_put_str(&sw, sig, 64);
        ssh_put_cstr(&w, "publickey");
        ssh_put_bool(&w, 1);
        ssh_put_cstr(&w, "ssh-ed25519");
        ssh_put_str(&w, blob, blob_n);
        ssh_put_str(&w, sigblob, sw.n);
        wipe(c->key_seed, sizeof c->key_seed);
    } else {
        ssh_put_cstr(&w, "password");
        ssh_put_bool(&w, 0);
        ssh_put_str(&w, c->password, c->password_n);
        wipe(c->password, sizeof c->password);
        c->password_n = 0;
    }
    send_wr(c, &w);
    wipe(q, sizeof q);
    c->want_auth = 0;
}

static void begin_auth(struct ssh_conn *c)
{
    if (c->role == SSH_CLIENT && c->service_ok && c->want_auth && !c->authed)
        send_auth(c);
}

void ssh_conn_auth_key(struct ssh_conn *c, const char *user,
                       const uint8_t seed[32], const uint8_t pub[32])
{
    size_t n = strlen(user);
    if (n >= sizeof c->user)
        n = sizeof c->user - 1;
    memcpy(c->user, user, n);
    c->user[n] = 0;
    memcpy(c->key_seed, seed, 32);
    memcpy(c->key_pub, pub, 32);
    c->want_auth = 1;
    begin_auth(c);
}

void ssh_conn_auth_signer(struct ssh_conn *c, const char *user, const uint8_t pub[32],
                          int (*sign)(void *ctx, const uint8_t *data, size_t n,
                                      uint8_t sig[64]),
                          void *ctx)
{
    size_t n = strlen(user);
    if (n >= sizeof c->user)
        n = sizeof c->user - 1;
    memcpy(c->user, user, n);
    c->user[n] = 0;
    memcpy(c->key_pub, pub, 32);
    c->signer = sign;
    c->signer_ctx = ctx;
    c->want_auth = 3;
    begin_auth(c);
}

unsigned ssh_conn_keepalive(struct ssh_conn *c)
{
    unsigned before = c->keepalive_out;
    uint8_t q[40];
    struct ssh_wr w;
    if (c->role != SSH_CLIENT || !c->authed || c->s.closed)
        return before;
    ssh_wr_init(&w, q, sizeof q);
    ssh_put_u8(&w, SSH_MSG_GLOBAL_REQUEST);
    ssh_put_cstr(&w, "keepalive@openssh.com");
    ssh_put_bool(&w, 1);
    if (!w.over && ssh_send(&c->s, w.p, w.n) == SSH_OK)
        c->keepalive_out++;
    return before;
}

void ssh_conn_auth_password(struct ssh_conn *c, const char *user,
                            const uint8_t *password, size_t n)
{
    size_t un = strlen(user);
    if (un >= sizeof c->user)
        un = sizeof c->user - 1;
    memcpy(c->user, user, un);
    c->user[un] = 0;
    if (n > sizeof c->password)
        n = sizeof c->password;
    memcpy(c->password, password, n);
    c->password_n = n;
    c->want_auth = 2;
    begin_auth(c);
}

/* ---- channels ---------------------------------------------------------- */

static void chan_request(struct ssh_conn *c, struct ssh_chan *ch, const char *name, int reply,
                         struct ssh_wr *w)
{
    ssh_put_u8(w, SSH_MSG_CHANNEL_REQUEST);
    ssh_put_u32(w, ch->peer);
    ssh_put_cstr(w, name);
    ssh_put_bool(w, reply);
    (void)c;
}

static void free_if_done(struct ssh_conn *c, uint32_t id)
{
    struct ssh_chan *ch = &c->chan[id];
    if (ch->used && ch->close_sent && ch->close_got) {
        struct ssh_event e = { 0 };
        memset(ch, 0, sizeof *ch);
        e.type = SSH_EV_CLOSE;
        e.chan = id;
        emit(c, &e);
    }
}

void ssh_conn_close(struct ssh_conn *c, uint32_t id)
{
    struct ssh_chan *ch = chan_at(c, id);
    uint8_t p[16];
    struct ssh_wr w;
    if (!ch || ch->close_sent)
        return;
    ssh_wr_init(&w, p, sizeof p);
    ssh_put_u8(&w, SSH_MSG_CHANNEL_CLOSE);
    ssh_put_u32(&w, ch->peer);
    send_wr(c, &w);
    ch->close_sent = 1;
    free_if_done(c, id);
}

void ssh_conn_eof(struct ssh_conn *c, uint32_t id)
{
    struct ssh_chan *ch = chan_at(c, id);
    uint8_t p[16];
    struct ssh_wr w;
    if (!ch || ch->eof_sent || ch->close_sent)
        return;
    ssh_wr_init(&w, p, sizeof p);
    ssh_put_u8(&w, SSH_MSG_CHANNEL_EOF);
    ssh_put_u32(&w, ch->peer);
    send_wr(c, &w);
    ch->eof_sent = 1;
}

void ssh_conn_exit(struct ssh_conn *c, uint32_t id, uint32_t code)
{
    struct ssh_chan *ch = chan_at(c, id);
    uint8_t p[64];
    struct ssh_wr w;
    if (!ch || ch->close_sent)
        return;
    ssh_wr_init(&w, p, sizeof p);
    chan_request(c, ch, "exit-status", 0, &w);
    ssh_put_u32(&w, code);
    send_wr(c, &w);
    ssh_conn_eof(c, id);
    ssh_conn_close(c, id);
}

size_t ssh_conn_room(const struct ssh_conn *c, uint32_t id)
{
    if (id >= SSH_CHANNELS || !c->chan[id].used || !c->chan[id].open ||
        c->chan[id].eof_sent || c->chan[id].close_sent || c->s.closed)
        return 0;
    return c->chan[id].peer_window;
}

long ssh_conn_write(struct ssh_conn *c, uint32_t id, const uint8_t *data, size_t n, int ext)
{
    struct ssh_chan *ch = chan_at(c, id);
    size_t done = 0;
    if (!ch || !ch->open || ch->eof_sent || ch->close_sent || c->s.closed)
        return -1;
    while (done < n && ch->peer_window > 0) {
        size_t take = n - done;
        size_t most = ch->peer_max < SSH_MAX_PACKET ? ch->peer_max : SSH_MAX_PACKET;
        if (take > most)
            take = most;
        if (take > ch->peer_window)
            take = ch->peer_window;
        struct ssh_wr w;
        ssh_wr_init(&w, c->pk, sizeof c->pk);
        ssh_put_u8(&w, ext ? SSH_MSG_CHANNEL_EXTENDED_DATA : SSH_MSG_CHANNEL_DATA);
        ssh_put_u32(&w, ch->peer);
        if (ext)
            ssh_put_u32(&w, 1);
        ssh_put_str(&w, data + done, take);
        if (w.over)
            break;
        int sent = ssh_send(&c->s, w.p, w.n);
        if (sent == SSH_AGAIN)
            c->blocked = 1;     /* told WRITABLE when the exchange ends */
        if (sent != SSH_OK)
            break;
        ch->peer_window -= (uint32_t)take;
        done += take;
    }
    return (long)done;
}

static int new_chan(struct ssh_conn *c)
{
    for (int i = 0; i < SSH_CHANNELS; i++)
        if (!c->chan[i].used) {
            memset(&c->chan[i], 0, sizeof c->chan[i]);
            c->chan[i].used = 1;
            c->chan[i].window = SSH_WINDOW;
            return i;
        }
    return -1;
}

int ssh_conn_open(struct ssh_conn *c, const char *term, uint32_t cols, uint32_t rows,
                  const char *command)
{
    int id = new_chan(c);
    uint8_t p[64];
    struct ssh_wr w;
    if (id < 0)
        return -1;
    c->open_term[0] = 0;
    if (term) {
        size_t n = strlen(term);
        if (n >= sizeof c->open_term)
            n = sizeof c->open_term - 1;
        memcpy(c->open_term, term, n);
        c->open_term[n] = 0;
    }
    c->open_cols = cols;
    c->open_rows = rows;
    c->open_has_cmd = command != NULL;
    if (command) {
        size_t n = strlen(command);
        if (n >= sizeof c->open_cmd)
            n = sizeof c->open_cmd - 1;
        memcpy(c->open_cmd, command, n);
        c->open_cmd[n] = 0;
    }
    ssh_wr_init(&w, p, sizeof p);
    ssh_put_u8(&w, SSH_MSG_CHANNEL_OPEN);
    ssh_put_cstr(&w, "session");
    ssh_put_u32(&w, (uint32_t)id);
    ssh_put_u32(&w, SSH_WINDOW);
    ssh_put_u32(&w, SSH_MAX_PACKET);
    send_wr(c, &w);
    return id;
}

/* Client: a session asking for a subsystem - "sftp" - rather than a
 * shell or a command (`sftp_client.h`): no terminal, and the name where a
 * command would be, `open_has_cmd` 2 saying which it is. */
int ssh_conn_open_subsystem(struct ssh_conn *c, const char *name)
{
    if (!name || strlen(name) >= sizeof c->open_cmd)
        return -1;
    int id = ssh_conn_open(c, NULL, 0, 0, name);
    if (id >= 0)
        c->open_has_cmd = 2;
    return id;
}

void ssh_conn_resize(struct ssh_conn *c, uint32_t id, uint32_t cols, uint32_t rows)
{
    struct ssh_chan *ch = chan_at(c, id);
    uint8_t p[64];
    struct ssh_wr w;
    if (!ch || !ch->open)
        return;
    ssh_wr_init(&w, p, sizeof p);
    chan_request(c, ch, "window-change", 0, &w);
    ssh_put_u32(&w, cols);
    ssh_put_u32(&w, rows);
    ssh_put_u32(&w, 0);
    ssh_put_u32(&w, 0);
    send_wr(c, &w);
}

static void got_open(struct ssh_conn *c, const uint8_t *p, size_t n)
{
    struct ssh_rd r;
    const uint8_t *type;
    uint32_t type_n, peer, window, max;
    uint8_t q[128];
    struct ssh_wr w;
    ssh_rd_init(&r, p, n);
    r.at = 1;
    if (ssh_get_str(&r, &type, &type_n) || ssh_get_u32(&r, &peer) ||
        ssh_get_u32(&r, &window) || ssh_get_u32(&r, &max)) {
        protocol_error(c, "a CHANNEL_OPEN cut short");
        return;
    }
    int id = -1;
    uint32_t reason = 1;            /* administratively prohibited */
    if (c->role == SSH_SERVER && type_n == 7 && memcmp(type, "session", 7) == 0) {
        id = new_chan(c);
        if (id < 0)
            reason = 4;             /* resource shortage */
    }
    ssh_wr_init(&w, q, sizeof q);
    if (id < 0) {
        ssh_put_u8(&w, SSH_MSG_CHANNEL_OPEN_FAILURE);
        ssh_put_u32(&w, peer);
        ssh_put_u32(&w, reason);
        ssh_put_cstr(&w, reason == 4 ? "too many sessions" : "this server offers only "
                                                             "sessions");
        ssh_put_cstr(&w, "");
        send_wr(c, &w);
        return;
    }
    struct ssh_chan *ch = &c->chan[id];
    ch->peer = peer;
    ch->peer_window = window;
    ch->peer_max = max ? max : 1;
    ch->open = 1;
    ssh_put_u8(&w, SSH_MSG_CHANNEL_OPEN_CONFIRMATION);
    ssh_put_u32(&w, peer);
    ssh_put_u32(&w, (uint32_t)id);
    ssh_put_u32(&w, SSH_WINDOW);
    ssh_put_u32(&w, SSH_MAX_PACKET);
    send_wr(c, &w);
    struct ssh_event e = { 0 };
    e.type = SSH_EV_OPEN;
    e.chan = (uint32_t)id;
    emit(c, &e);
}

static void got_open_reply(struct ssh_conn *c, const uint8_t *p, size_t n, int ok)
{
    struct ssh_rd r;
    uint32_t id, peer, window, max;
    ssh_rd_init(&r, p, n);
    r.at = 1;
    if (ssh_get_u32(&r, &id) || !chan_at(c, id) || c->chan[id].open) {
        protocol_error(c, "an answer to an unknown channel");
        return;
    }
    struct ssh_chan *ch = &c->chan[id];
    struct ssh_event e = { 0 };
    e.chan = id;
    if (!ok || ssh_get_u32(&r, &peer) || ssh_get_u32(&r, &window) || ssh_get_u32(&r, &max)) {
        memset(ch, 0, sizeof *ch);
        e.type = SSH_EV_CLOSE;
        emit(c, &e);
        return;
    }
    ch->peer = peer;
    ch->peer_window = window;
    ch->peer_max = max ? max : 1;
    ch->open = 1;

    uint8_t q[2200];
    struct ssh_wr w;
    if (c->open_term[0]) {
        ssh_wr_init(&w, q, sizeof q);
        chan_request(c, ch, "pty-req", 1, &w);
        ssh_put_cstr(&w, c->open_term);
        ssh_put_u32(&w, c->open_cols);
        ssh_put_u32(&w, c->open_rows);
        ssh_put_u32(&w, 0);
        ssh_put_u32(&w, 0);
        ssh_put_str(&w, "", 1);     /* the modes: TTY_OP_END alone */
        send_wr(c, &w);
        ch->want_reply++;
    }
    ssh_wr_init(&w, q, sizeof q);
    if (c->open_has_cmd == 2) {
        chan_request(c, ch, "subsystem", 1, &w);
        ssh_put_cstr(&w, c->open_cmd);
    } else if (c->open_has_cmd) {
        chan_request(c, ch, "exec", 1, &w);
        ssh_put_cstr(&w, c->open_cmd);
    } else {
        chan_request(c, ch, "shell", 1, &w);
    }
    send_wr(c, &w);
    ch->want_reply++;
    e.type = SSH_EV_OPEN;
    emit(c, &e);
}

static void got_chan_request(struct ssh_conn *c, const uint8_t *p, size_t n)
{
    struct ssh_rd r;
    uint32_t id, name_n;
    const uint8_t *name;
    int reply;
    ssh_rd_init(&r, p, n);
    r.at = 1;
    if (ssh_get_u32(&r, &id) || ssh_get_str(&r, &name, &name_n) || ssh_get_bool(&r, &reply)) {
        protocol_error(c, "a CHANNEL_REQUEST cut short");
        return;
    }
    struct ssh_chan *ch = chan_at(c, id);
    if (!ch)
        return;
    struct ssh_event e = { 0 };
    e.chan = id;
    int ok = 0;
#define IS(s) (name_n == sizeof(s) - 1 && memcmp(name, s, name_n) == 0)
    if (c->role == SSH_SERVER && IS("pty-req")) {
        const uint8_t *term;
        uint32_t term_n, cols, rows, pw, ph;
        if (!ssh_get_str(&r, &term, &term_n) && !ssh_get_u32(&r, &cols) &&
            !ssh_get_u32(&r, &rows) && !ssh_get_u32(&r, &pw) && !ssh_get_u32(&r, &ph)) {
            e.type = SSH_EV_PTY;
            e.term = (const char *)term;
            e.term_n = term_n;
            e.cols = cols;
            e.rows = rows;
            emit(c, &e);
            ok = 1;
        }
    } else if (c->role == SSH_SERVER && IS("window-change")) {
        uint32_t cols, rows;
        if (!ssh_get_u32(&r, &cols) && !ssh_get_u32(&r, &rows)) {
            e.type = SSH_EV_WINDOW;
            e.cols = cols;
            e.rows = rows;
            emit(c, &e);
            ok = 1;
        }
    } else if (c->role == SSH_SERVER && IS("shell")) {
        e.type = SSH_EV_SHELL;
        ok = emit(c, &e) == 1;
    } else if (c->role == SSH_SERVER && (IS("exec") || IS("subsystem"))) {
        const uint8_t *what;
        uint32_t what_n;
        if (!ssh_get_str(&r, &what, &what_n)) {
            e.type = IS("exec") ? SSH_EV_EXEC : SSH_EV_SUBSYSTEM;
            e.data = what;
            e.n = what_n;
            ok = emit(c, &e) == 1;
        }
    } else if (c->role == SSH_SERVER && IS("signal")) {
        const uint8_t *sig;
        uint32_t sig_n;
        if (!ssh_get_str(&r, &sig, &sig_n)) {
            e.type = SSH_EV_SIGNAL;
            e.data = sig;
            e.n = sig_n;
            emit(c, &e);
            ok = 1;
        }
    } else if (c->role == SSH_CLIENT && (IS("exit-status") || IS("exit-signal"))) {
        uint32_t code = 255;
        if (IS("exit-status"))
            (void)ssh_get_u32(&r, &code);
        e.type = SSH_EV_EXIT;
        e.code = code;
        emit(c, &e);
        ok = 1;
    }
    /* env, x11-req, auth-agent-req@openssh.com, keepalive and the rest:
     * refused, which is what RFC 4254 says to do with what is not known. */
#undef IS
    if (reply) {
        uint8_t q[16];
        struct ssh_wr w;
        ssh_wr_init(&w, q, sizeof q);
        ssh_put_u8(&w, ok ? SSH_MSG_CHANNEL_SUCCESS : SSH_MSG_CHANNEL_FAILURE);
        ssh_put_u32(&w, ch->peer);
        send_wr(c, &w);
    }
}

static void got_data(struct ssh_conn *c, const uint8_t *p, size_t n, int ext)
{
    struct ssh_rd r;
    uint32_t id, code = 0;
    const uint8_t *d;
    uint32_t dn;
    ssh_rd_init(&r, p, n);
    r.at = 1;
    if (ssh_get_u32(&r, &id) || (ext && ssh_get_u32(&r, &code)) || ssh_get_str(&r, &d, &dn)) {
        protocol_error(c, "a CHANNEL_DATA cut short");
        return;
    }
    struct ssh_chan *ch = chan_at(c, id);
    if (!ch || ch->eof_got)
        return;
    if (dn > ch->window) {
        protocol_error(c, "more data than the window allowed");
        return;
    }
    ch->window -= dn;
    ch->consumed += dn;
    struct ssh_event e = { 0 };
    e.type = SSH_EV_DATA;
    e.chan = id;
    e.data = d;
    e.n = dn;
    e.ext = ext;
    emit(c, &e);
    ch = chan_at(c, id);
    if (ch && ch->consumed >= SSH_WINDOW / 2 && !ch->close_sent) {
        uint8_t q[16];
        struct ssh_wr w;
        ssh_wr_init(&w, q, sizeof q);
        ssh_put_u8(&w, SSH_MSG_CHANNEL_WINDOW_ADJUST);
        ssh_put_u32(&w, ch->peer);
        ssh_put_u32(&w, ch->consumed);
        send_wr(c, &w);
        ch->window += ch->consumed;
        ch->consumed = 0;
    }
}

/* ---- the connection ---------------------------------------------------- */

static void on_packet(void *ctx, const uint8_t *p, size_t n)
{
    struct ssh_conn *c = ctx;
    uint8_t t = p[0];
    struct ssh_rd r;
    uint32_t id, add;
    struct ssh_chan *ch;
    struct ssh_event e = { 0 };

    if (t == SSH_MSG_SERVICE_REQUEST && c->role == SSH_SERVER) {
        ssh_rd_init(&r, p, n);
        r.at = 1;
        if (ssh_get_is(&r, "ssh-userauth") != 1) {
            ssh_disconnect(&c->s, SSH_DISCONNECT_SERVICE_NOT_AVAILABLE, "only ssh-userauth");
            return;
        }
        uint8_t q[32];
        struct ssh_wr w;
        ssh_wr_init(&w, q, sizeof q);
        ssh_put_u8(&w, SSH_MSG_SERVICE_ACCEPT);
        ssh_put_cstr(&w, "ssh-userauth");
        send_wr(c, &w);
        c->service_ok = 1;
        return;
    }
    if (t == SSH_MSG_SERVICE_ACCEPT && c->role == SSH_CLIENT) {
        c->service_ok = 1;
        begin_auth(c);
        return;
    }
    if (t == SSH_MSG_EXT_INFO)
        return;
    if (t >= 50 && t <= 79) {
        if (c->role == SSH_SERVER) {
            if (t == SSH_MSG_USERAUTH_REQUEST && c->service_ok)
                got_auth_request(c, p, n);
            else if (!c->authed)
                protocol_error(c, "not a user authentication request");
            return;
        }
        if (t == SSH_MSG_USERAUTH_SUCCESS) {
            c->authed = 1;
            e.type = SSH_EV_AUTH_OK;
            emit(c, &e);
        } else if (t == SSH_MSG_USERAUTH_FAILURE) {
            const uint8_t *m;
            uint32_t mn = 0;
            ssh_rd_init(&r, p, n);
            r.at = 1;
            (void)ssh_get_str(&r, &m, &mn);
            e.type = SSH_EV_AUTH_FAILED;
            e.data = mn ? m : NULL;
            e.n = mn;
            emit(c, &e);
        }
        /* BANNER and the rest: nothing to do. */
        return;
    }
    if (!c->authed) {
        protocol_error(c, "a connection message before signing in");
        return;
    }
    ssh_rd_init(&r, p, n);
    r.at = 1;
    switch (t) {
    case SSH_MSG_GLOBAL_REQUEST: {
        const uint8_t *name;
        uint32_t name_n;
        int reply;
        if (!ssh_get_str(&r, &name, &name_n) && !ssh_get_bool(&r, &reply) && reply) {
            uint8_t q = SSH_MSG_REQUEST_FAILURE;
            (void)ssh_send(&c->s, &q, 1);
        }
        return;
    }
    case SSH_MSG_REQUEST_SUCCESS:
    case SSH_MSG_REQUEST_FAILURE:
        /* The only global request a client here sends is a keepalive, and
         * replies come in the order asked (RFC 4254 4). */
        if (c->keepalive_out)
            c->keepalive_out--;
        return;
    case SSH_MSG_CHANNEL_OPEN:
        got_open(c, p, n);
        return;
    case SSH_MSG_CHANNEL_OPEN_CONFIRMATION:
        got_open_reply(c, p, n, 1);
        return;
    case SSH_MSG_CHANNEL_OPEN_FAILURE:
        got_open_reply(c, p, n, 0);
        return;
    case SSH_MSG_CHANNEL_REQUEST:
        got_chan_request(c, p, n);
        return;
    case SSH_MSG_CHANNEL_DATA:
        got_data(c, p, n, 0);
        return;
    case SSH_MSG_CHANNEL_EXTENDED_DATA:
        got_data(c, p, n, 1);
        return;
    }
    if (ssh_get_u32(&r, &id)) {
        protocol_error(c, "a channel message cut short");
        return;
    }
    ch = chan_at(c, id);
    if (!ch)
        return;
    e.chan = id;
    switch (t) {
    case SSH_MSG_CHANNEL_WINDOW_ADJUST:
        if (!ssh_get_u32(&r, &add)) {
            uint64_t w = (uint64_t)ch->peer_window + add;
            ch->peer_window = w > 0xffffffffu ? 0xffffffffu : (uint32_t)w;
            e.type = SSH_EV_WRITABLE;
            emit(c, &e);
        }
        return;
    case SSH_MSG_CHANNEL_EOF:
        ch->eof_got = 1;
        e.type = SSH_EV_EOF;
        emit(c, &e);
        return;
    case SSH_MSG_CHANNEL_CLOSE:
        ch->close_got = 1;
        ssh_conn_close(c, id);      /* answered, when we had not closed it */
        free_if_done(c, id);        /* and freed, whichever side closed first */
        return;
    case SSH_MSG_CHANNEL_SUCCESS:
    case SSH_MSG_CHANNEL_FAILURE:
        if (ch->want_reply)
            ch->want_reply--;
        if (t == SSH_MSG_CHANNEL_FAILURE && c->role == SSH_CLIENT) {
            e.type = SSH_EV_EXIT;
            e.code = 255;
            emit(c, &e);
            ssh_conn_close(c, id);
        }
        return;
    }
    /* Anything else: RFC 4253 11.4 says to answer UNIMPLEMENTED. */
    uint8_t q[8];
    struct ssh_wr w;
    ssh_wr_init(&w, q, sizeof q);
    ssh_put_u8(&w, SSH_MSG_UNIMPLEMENTED);
    ssh_put_u32(&w, c->s.rx.seq - 1);
    send_wr(c, &w);
}

void ssh_conn_init(struct ssh_conn *c, int role, const struct ssh_io *io,
                   const uint8_t host_pub[32],
                   int (*event)(void *ctx, const struct ssh_event *e), void *ctx)
{
    struct ssh_io mine = *io;
    memset(c, 0, sizeof *c);
    c->role = role;
    c->event = event;
    c->ctx = ctx;
    /* Packets come here; everything else the transport asks goes to the
     * caller's own context, as it was handed. */
    mine.packet = on_packet;
    ssh_init(&c->s, role, &mine, host_pub);
    c->s.packet_ctx = c;
    if (role == SSH_CLIENT) {
        uint8_t q[32];
        struct ssh_wr w;
        ssh_wr_init(&w, q, sizeof q);
        ssh_put_u8(&w, SSH_MSG_SERVICE_REQUEST);
        ssh_put_cstr(&w, "ssh-userauth");
        send_wr(c, &w);
    }
}

void ssh_conn_input(struct ssh_conn *c, const uint8_t *bytes, size_t n)
{
    ssh_input(&c->s, bytes, n);
    /* A writer refused while a key exchange held the sender back is told
     * to go on once it has ended: nothing else would wake it, since the
     * peer's window did not change. */
    if (c->blocked && ssh_writable(&c->s)) {
        c->blocked = 0;
        for (uint32_t id = 0; id < SSH_CHANNELS && !c->s.closed; id++) {
            struct ssh_chan *ch = &c->chan[id];
            if (ch->used && ch->open && !ch->eof_sent && !ch->close_sent && ch->peer_window) {
                struct ssh_event e = { 0 };
                e.type = SSH_EV_WRITABLE;
                e.chan = id;
                emit(c, &e);
            }
        }
    }
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SSH Kit (`docs/ssh.md`): SSH's bytes, and nothing that reaches a
 * socket. It is handed what arrived and hands back what to send, through
 * the functions in `struct ssh_io`, so `sshd` and `ssh` run it on the
 * Network Kit and `tools/test_ssh.c` runs it on the Mac, against itself in
 * memory and against OpenSSH over a socket - the same code.
 *
 * **The transport** (RFC 4253), and only the modern subset OpenSSH picks
 * first, so nothing needs configuring on either side:
 *
 *   key exchange   curve25519-sha256 (RFC 8731), and its older name
 *                  curve25519-sha256@libssh.org
 *   host key       ssh-ed25519 (RFC 8709)
 *   cipher         chacha20-poly1305@openssh.com - an AEAD, so the MAC
 *                  lists are sent and ignored, as OpenSSH ignores them
 *   compression    none
 *
 * and OpenSSH's strict key exchange (`kex-strict-*-v00@openssh.com`), the
 * answer to Terrapin (CVE-2023-48795): when both sides offer it, nothing
 * but key exchange may arrive before the first NEWKEYS, and each side's
 * sequence numbers start again at NEWKEYS, so a packet dropped or added by
 * somebody in the middle breaks the next tag.
 *
 * **What the caller sees** after the exchange is packets: a payload whose
 * first byte is its message number, from SERVICE_REQUEST (5) up. The
 * transport's own messages - IGNORE, DEBUG, UNIMPLEMENTED, a rekey - are
 * answered here and never reach the caller; DISCONNECT ends the
 * connection and says why. User authentication and channels are
 * `ssh_auth.c` and `ssh_chan.c`, above this, in the same kit.
 *
 * **The host key never comes in.** A server is handed its public key, and
 * asks `sign` for a signature of the exchange hash - the keyring makes it
 * (`docs/ssh.md`, the keyring's `ssh` door) - so the private half stays
 * where it is kept. A client checks the signature itself and then asks
 * `host_key` whether this key is the machine it meant to reach.
 */
#ifndef KOSMOS_SSH_H
#define KOSMOS_SSH_H

#include <stddef.h>
#include <stdint.h>

/* The largest packet either side may send, as RFC 4253 6.1 requires every
 * implementation to take: 35000 bytes, the length field included. A
 * channel's packets are kept below it by the maximum packet size the
 * channel layer offers. */
#define SSH_PACKET_MAX      35000
#define SSH_PAYLOAD_MAX     (SSH_PACKET_MAX - 4 - 1 - 255 - 16)

/* What is queued while a key exchange is under way and the caller goes on
 * sending: RFC 4253 7.1 lets a side send nothing but key exchange between
 * its KEXINIT and its NEWKEYS, so the packets wait here. */
#define SSH_QUEUE_BYTES     (96 * 1024)

/* Rekeyed after this many bytes in either direction, as OpenSSH does for
 * a cipher with a 64-bit block counter's margin; a caller rekeys on time
 * itself, with `ssh_rekey`. */
#define SSH_REKEY_BYTES     ((uint64_t)1 << 30)

/* The message numbers. */
enum {
    SSH_MSG_DISCONNECT = 1,
    SSH_MSG_IGNORE = 2,
    SSH_MSG_UNIMPLEMENTED = 3,
    SSH_MSG_DEBUG = 4,
    SSH_MSG_SERVICE_REQUEST = 5,
    SSH_MSG_SERVICE_ACCEPT = 6,
    SSH_MSG_EXT_INFO = 7,
    SSH_MSG_KEXINIT = 20,
    SSH_MSG_NEWKEYS = 21,
    SSH_MSG_KEX_ECDH_INIT = 30,
    SSH_MSG_KEX_ECDH_REPLY = 31,
    SSH_MSG_USERAUTH_REQUEST = 50,
    SSH_MSG_USERAUTH_FAILURE = 51,
    SSH_MSG_USERAUTH_SUCCESS = 52,
    SSH_MSG_USERAUTH_BANNER = 53,
    SSH_MSG_USERAUTH_PK_OK = 60,
    SSH_MSG_GLOBAL_REQUEST = 80,
    SSH_MSG_REQUEST_SUCCESS = 81,
    SSH_MSG_REQUEST_FAILURE = 82,
    SSH_MSG_CHANNEL_OPEN = 90,
    SSH_MSG_CHANNEL_OPEN_CONFIRMATION = 91,
    SSH_MSG_CHANNEL_OPEN_FAILURE = 92,
    SSH_MSG_CHANNEL_WINDOW_ADJUST = 93,
    SSH_MSG_CHANNEL_DATA = 94,
    SSH_MSG_CHANNEL_EXTENDED_DATA = 95,
    SSH_MSG_CHANNEL_EOF = 96,
    SSH_MSG_CHANNEL_CLOSE = 97,
    SSH_MSG_CHANNEL_REQUEST = 98,
    SSH_MSG_CHANNEL_SUCCESS = 99,
    SSH_MSG_CHANNEL_FAILURE = 100,
};

/* DISCONNECT's reason codes, RFC 4253 11.1, the ones this kit sends. */
enum {
    SSH_DISCONNECT_PROTOCOL_ERROR = 2,
    SSH_DISCONNECT_KEY_EXCHANGE_FAILED = 3,
    SSH_DISCONNECT_MAC_ERROR = 5,
    SSH_DISCONNECT_SERVICE_NOT_AVAILABLE = 7,
    SSH_DISCONNECT_HOST_KEY_NOT_VERIFIABLE = 9,
    SSH_DISCONNECT_BY_APPLICATION = 11,
    SSH_DISCONNECT_NO_MORE_AUTH_METHODS = 14,
};

/* What the functions answer. */
enum {
    SSH_OK = 0,
    SSH_AGAIN = -1,         /* queued space is full: send again later */
    SSH_CLOSED = -2,        /* the connection has ended */
    SSH_TOO_BIG = -3,       /* a payload larger than SSH_PAYLOAD_MAX */
};

enum { SSH_CLIENT = 0, SSH_SERVER = 1 };

struct ssh_io {
    void *ctx;
    /* Bytes for the peer, in order. */
    void (*send)(void *ctx, const uint8_t *bytes, size_t n);
    /* Bytes from a generator fit for keys. */
    void (*random)(void *ctx, void *out, size_t n);
    /* A server's: the host key's signature of `data` (the exchange hash).
     * 0, or -1 when there is none to give, which ends the exchange. */
    int  (*sign)(void *ctx, const uint8_t *data, size_t n, uint8_t sig[64]);
    /* A client's: the server proved it holds this key. 0 to go on, -1 to
     * refuse it - unknown and refused, or changed. */
    int  (*host_key)(void *ctx, const uint8_t pub[32]);
    /* A packet for the layer above: user authentication and channels. */
    void (*packet)(void *ctx, const uint8_t *payload, size_t n);
    /* The connection is over: `reason` is a DISCONNECT code, `why` a line
     * for a person. Called once. */
    void (*closed)(void *ctx, unsigned reason, const char *why);
};

/* One direction's keys and counter. */
struct ssh_dir {
    int      keyed;             /* NEWKEYS has passed this way */
    uint8_t  key[64];           /* chacha20-poly1305: K_2 then K_1 */
    uint32_t seq;
    uint64_t bytes;             /* since the last exchange */
};

struct ssh {
    struct ssh_io io;
    void    *packet_ctx;        /* `packet`'s context when not io.ctx: the connection's */
    int      role;              /* SSH_CLIENT or SSH_SERVER */
    int      state;             /* see ssh.c */
    int      closed;

    uint8_t  host_pub[32];      /* a server's own; the one a client was shown */

    /* The version lines, without their CR LF, for the exchange hash. */
    char     v_mine[64];
    char     v_peer[256];
    unsigned v_peer_n;

    /* This exchange's KEXINITs, kept whole for the exchange hash. */
    uint8_t  i_mine[512];
    size_t   i_mine_n;
    uint8_t  i_peer[2048];
    size_t   i_peer_n;
    int      kexinit_sent;      /* ours sent for the exchange under way */
    int      kexinit_got;
    int      skip_guess;        /* the peer guessed wrong: drop its next */
    int      strict;            /* both sides offered strict kex */
    int      first_done;        /* the first exchange is complete */
    int      newkeys_sent, newkeys_got;

    uint8_t  e_priv[32], e_pub[32];     /* our ephemeral X25519 pair */
    uint8_t  k_mpint[37];       /* the shared secret as an mpint, encoded */
    size_t   k_mpint_n;
    uint8_t  h[32];             /* this exchange's hash */
    uint8_t  session_id[32];    /* the first exchange's hash, kept */
    uint8_t  next_tx[64], next_rx[64];  /* keys waiting for NEWKEYS */

    struct ssh_dir tx, rx;

    /* What has arrived and is not yet a whole packet. */
    uint8_t  in[SSH_PACKET_MAX + 64];
    size_t   in_n;
    uint32_t in_len;            /* the packet length once read, or 0 */

    /* A packet being built, and the packets waiting for a key exchange. */
    uint8_t  out[SSH_PACKET_MAX + 64];
    uint8_t  queue[SSH_QUEUE_BYTES];
    size_t   queue_n;

    /* For a person, and for the tests. */
    unsigned exchanges;         /* key exchanges completed */
    char     why[128];          /* the reason it ended, when it has */
};

/* Begin: the version line is sent at once (a client also sends its first
 * KEXINIT, as OpenSSH does, without waiting for the server's line). A
 * server's `host_pub` is its key's public half; a client's is ignored. */
void ssh_init(struct ssh *s, int role, const struct ssh_io *io,
              const uint8_t host_pub[32]);

/* Bytes that arrived. Everything they complete is acted on before this
 * returns: packets handed to `packet`, a key exchange answered. */
void ssh_input(struct ssh *s, const uint8_t *bytes, size_t n);

/* A payload for the peer, its first byte the message number. Encrypted and
 * sent, or queued while a key exchange is under way. SSH_OK, SSH_AGAIN,
 * SSH_CLOSED or SSH_TOO_BIG. */
int  ssh_send(struct ssh *s, const uint8_t *payload, size_t n);

/* Whether the first key exchange is done, so the layer above may begin. */
int  ssh_ready(const struct ssh *s);
/* Whether a packet given now goes out now: no key exchange is holding the
 * sender back. While one is, ssh_send queues, and refuses with SSH_AGAIN
 * past SSH_QUEUE_BYTES. */
int  ssh_writable(const struct ssh *s);

/* Begin a new key exchange now - an hour has passed, say. */
void ssh_rekey(struct ssh *s);

/* End it: DISCONNECT sent with this reason and line, and `closed` called. */
void ssh_disconnect(struct ssh *s, unsigned reason, const char *why);

/* SHA-256 of an ssh-ed25519 key's blob, as OpenSSH prints a fingerprint
 * ("SHA256:" and these 32 bytes in unpadded base64). */
void ssh_fingerprint(const uint8_t pub[32], uint8_t out[32]);
/* The same, as text: "SHA256:" and 43 characters, NUL ended. */
void ssh_fingerprint_text(const uint8_t pub[32], char out[52]);

/*
 * Reading and writing SSH's types (RFC 4251 5) - for this kit's layers and
 * for anyone handed a payload. A reader is a cursor that stops at the end:
 * every getter answers -1 and leaves the cursor where it was when what it
 * asks for is not all there.
 */
struct ssh_rd {
    const uint8_t *p;
    size_t n, at;
};
struct ssh_wr {
    uint8_t *p;
    size_t cap, n;
    int over;                   /* something did not fit */
};

void ssh_rd_init(struct ssh_rd *r, const uint8_t *p, size_t n);
int  ssh_get_u8(struct ssh_rd *r, uint8_t *v);
int  ssh_get_u32(struct ssh_rd *r, uint32_t *v);
int  ssh_get_u64(struct ssh_rd *r, uint64_t *v);
int  ssh_get_bool(struct ssh_rd *r, int *v);
/* A string: a pointer into the payload and its length. */
int  ssh_get_str(struct ssh_rd *r, const uint8_t **s, uint32_t *len);
/* A string compared with `want`: 1 equal, 0 different, -1 short. */
int  ssh_get_is(struct ssh_rd *r, const char *want);

void ssh_wr_init(struct ssh_wr *w, uint8_t *p, size_t cap);
void ssh_put_u8(struct ssh_wr *w, uint8_t v);
void ssh_put_u32(struct ssh_wr *w, uint32_t v);
void ssh_put_u64(struct ssh_wr *w, uint64_t v);
void ssh_put_bool(struct ssh_wr *w, int v);
void ssh_put_raw(struct ssh_wr *w, const void *p, size_t n);
void ssh_put_str(struct ssh_wr *w, const void *p, size_t n);
void ssh_put_cstr(struct ssh_wr *w, const char *s);
/* An unsigned big-endian integer as an mpint: leading zeros dropped, and a
 * zero byte put in front when the top bit would make it negative. */
void ssh_put_mpint(struct ssh_wr *w, const uint8_t *be, size_t n);

/* The blob for an ssh-ed25519 key: string "ssh-ed25519", string key. */
size_t ssh_ed25519_blob(const uint8_t pub[32], uint8_t out[51]);

/*
 * A key pair as OpenSSH keeps it, for another machine to sign in with
 * (`docs/servers-rework.html`, *Make a key for another machine*).
 *
 * `ssh_public_line`: "ssh-ed25519 <base64 blob> <comment>\n", what an
 * `id_ed25519.pub` holds. `ssh_private_file`: the private key in
 * OpenSSH's own format, "openssh-key-v1" unencrypted (PROTOCOL.key in
 * OpenSSH's source), in its PEM armour, what `ssh -i` and `ssh-keygen -y`
 * read. `check` is the two check words' value, which OpenSSH makes random;
 * `seed` is the Ed25519 private seed. Each returns the length written, NUL
 * not counted, or 0 when `cap` is short or `comment` too long (255).
 */
size_t ssh_public_line(const uint8_t pub[32], const char *comment, char *out, size_t cap);
size_t ssh_private_file(const uint8_t seed[32], const uint8_t pub[32], const char *comment,
                        uint32_t check, char *out, size_t cap);

/* Whether a name list holds a name: 1 or 0. */
int  ssh_namelist_has(const uint8_t *list, size_t n, const char *name);

/*
 * ---- User authentication and channels (RFC 4252, 4254): `ssh_conn.c` ----
 *
 * A connection is the transport with both protocols above it, for either
 * side. **A server** offers `publickey` and `password`: a key is asked of
 * the caller (`SSH_EV_KEY`, answered at once - the keyring's ALLOWED), a
 * password is handed to it and answered later (`SSH_EV_PASSWORD`, then
 * `ssh_conn_auth`), since checking one runs Argon2id. Then `session`
 * channels: a pseudo-terminal noted, a shell, a command or the `sftp`
 * subsystem asked for, data both ways, the exit status, EOF and close. No
 * forwarding of any kind, no agent, no X11: each is refused.
 *
 * **A client** signs in with a key (`ssh_conn_auth_key`), with a key it
 * never holds - a signer asked for the signature, the keyring's
 * `sshclient` door in Kosmos (`ssh_conn_auth_signer`, `docs/sshclient.md`
 * T2) - or a password (`ssh_conn_auth_password`), and opens sessions
 * (`ssh_conn_open`). It can ask the server whether it is still there
 * (`ssh_conn_keepalive`), so a router does not drop a quiet session.
 *
 * **Flow control** is the peer's window: `ssh_conn_write` takes what the
 * window and the packet size allow now and says how much; the rest is the
 * caller's to send after `SSH_EV_WRITABLE`. What arrives is handed over at
 * once, and our window is opened again as it is.
 */

#define SSH_CHANNELS        16          /* sessions on one connection */
#define SSH_WINDOW          (1u << 21)  /* what we let the peer send ahead: 2 MiB */
#define SSH_MAX_PACKET      32768u      /* the most data in one of our channel packets */
#define SSH_AUTH_TRIES      6           /* failures before the connection ends */

enum {
    SSH_EV_AUTH_OK = 1,     /* signed in (server: `user`; client: done) */
    SSH_EV_AUTH_FAILED,     /* client: refused; `data` the methods that can go on */
    SSH_EV_PASSWORD,        /* server: `user` and the password in `data`; answer with
                             * ssh_conn_auth. The bytes are gone once this returns. */
    SSH_EV_KEY,             /* server: may `key` sign in as `user`? return 1 or 0 */
    SSH_EV_OPEN,            /* a session opened (client: the server confirmed it) */
    SSH_EV_PTY,             /* server: a terminal, `term`, `cols` x `rows` */
    SSH_EV_WINDOW,          /* server: its size changed, `cols` x `rows` */
    SSH_EV_SHELL,           /* server: a shell asked for; return 1 to give it */
    SSH_EV_EXEC,            /* server: the command in `data`; return 1 to run it */
    SSH_EV_SUBSYSTEM,       /* server: the subsystem named in `data`; return 1 */
    SSH_EV_DATA,            /* data on `chan`; `ext` 1 for the client's stderr */
    SSH_EV_EOF,             /* the peer will send no more on `chan` */
    SSH_EV_CLOSE,           /* `chan` is closed, both ways */
    SSH_EV_EXIT,            /* client: the command's exit status, `code` */
    SSH_EV_WRITABLE,        /* the peer opened its window on `chan` again */
    SSH_EV_SIGNAL,          /* server: a signal for `chan`, named in `data` ("INT") */
};

struct ssh_event {
    int            type;
    uint32_t       chan;
    const char    *user;
    size_t         user_n;
    const uint8_t *data;
    size_t         n;
    const uint8_t *key;     /* SSH_EV_KEY: an Ed25519 public key */
    const char    *term;
    size_t         term_n;
    uint32_t       cols, rows;
    uint32_t       code;
    int            ext;
};

struct ssh_chan {
    int      used;
    int      open;              /* confirmed both ways */
    uint32_t peer;              /* the peer's number for it */
    uint32_t peer_window, peer_max;
    uint32_t window;            /* what the peer may still send us */
    uint32_t consumed;          /* handed over since we last opened the window */
    int      eof_sent, eof_got, close_sent, close_got;
    int      want_reply;        /* client: replies outstanding for requests */
};

struct ssh_conn {
    struct ssh s;
    int  role;
    int  (*event)(void *ctx, const struct ssh_event *e);
    void *ctx;
    int  blocked;               /* a write was refused by a key exchange */

    /* Authentication. */
    int      service_ok;        /* ssh-userauth accepted */
    int      authed;
    int      auth_pending;      /* server: a password being checked */
    int      failures;
    char     user[64];

    /* Client: what it will ask once the transport is ready. */
    int      want_auth;         /* 1 key, 2 password, 3 a key through a signer */
    uint8_t  key_seed[32], key_pub[32];
    int    (*signer)(void *ctx, const uint8_t *data, size_t n, uint8_t sig[64]);
    void    *signer_ctx;

    /* Client: keepalives sent and not yet answered. */
    unsigned keepalive_out;
    uint8_t  password[256];
    size_t   password_n;

    struct ssh_chan chan[SSH_CHANNELS];

    /* Client: the session being opened, asked for once it is confirmed. */
    char     open_term[32];
    uint32_t open_cols, open_rows;
    char     open_cmd[2048];
    int      open_has_cmd;

    /* A packet being made. */
    uint8_t  pk[SSH_MAX_PACKET + 256];
};

/* Begin a connection. `io.packet` is the connection's own and is ignored;
 * `event` hears everything above the transport. */
void ssh_conn_init(struct ssh_conn *c, int role, const struct ssh_io *io,
                   const uint8_t host_pub[32],
                   int (*event)(void *ctx, const struct ssh_event *e), void *ctx);

/* Bytes that arrived. */
void ssh_conn_input(struct ssh_conn *c, const uint8_t *bytes, size_t n);

/* Server: the password check came back. */
void ssh_conn_auth(struct ssh_conn *c, int ok);

/* Client: sign in as `user` with this Ed25519 key, or with this password -
 * kept only until it is sent, then zeroed. Either may be asked before the
 * transport is ready; it goes when it is. */
void ssh_conn_auth_key(struct ssh_conn *c, const char *user,
                       const uint8_t seed[32], const uint8_t pub[32]);
void ssh_conn_auth_password(struct ssh_conn *c, const char *user,
                            const uint8_t *password, size_t n);
/* Client: sign in as `user` with the Ed25519 key whose public half is
 * `pub`, the signature over RFC 4252's part asked of `sign` when the
 * transport is ready - so the private half never has to be here. `sign`
 * answers 0 and the 64 bytes, or not 0, and the sign-in is then refused
 * here (`SSH_EV_AUTH_FAILED`, with no methods) without anything sent. */
void ssh_conn_auth_signer(struct ssh_conn *c, const char *user, const uint8_t pub[32],
                          int (*sign)(void *ctx, const uint8_t *data, size_t n,
                                      uint8_t sig[64]),
                          void *ctx);
/* Client: `keepalive@openssh.com`, a global request wanting a reply, sent
 * once signed in. Any reply, success or failure, says the server is there.
 * Answers how many sent before this one are still unanswered: a caller that
 * sends one every 30 seconds and hears 3 back knows the far side has been
 * silent for a minute and a half. */
unsigned ssh_conn_keepalive(struct ssh_conn *c);

/* Client: a session, with a terminal when `term` is not NULL, running
 * `command`, or a shell when that is NULL. The channel's number, or -1. */
int  ssh_conn_open(struct ssh_conn *c, const char *term, uint32_t cols, uint32_t rows,
                   const char *command);
/* Client: the window's size changed. */
void ssh_conn_resize(struct ssh_conn *c, uint32_t chan, uint32_t cols, uint32_t rows);

/* Data on `chan` (`ext` 1: stderr). How many bytes were taken - fewer
 * than `n` when the peer's window is short; -1 when the channel is gone. */
long ssh_conn_write(struct ssh_conn *c, uint32_t chan, const uint8_t *data, size_t n, int ext);
/* How many bytes `ssh_conn_write` would take now. */
size_t ssh_conn_room(const struct ssh_conn *c, uint32_t chan);
/* Server: the command's exit status, then EOF and CLOSE. */
void ssh_conn_exit(struct ssh_conn *c, uint32_t chan, uint32_t code);
void ssh_conn_eof(struct ssh_conn *c, uint32_t chan);
void ssh_conn_close(struct ssh_conn *c, uint32_t chan);

#endif /* KOSMOS_SSH_H */

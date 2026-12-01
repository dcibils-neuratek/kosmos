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

/* Whether a name list holds a name: 1 or 0. */
int  ssh_namelist_has(const uint8_t *list, size_t n, const char *name);

#endif /* KOSMOS_SSH_H */

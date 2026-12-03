/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * SFTP under `/Network`: the protocol half (`sftpfs.c`, `docs/transfer.md`
 * T3 and T4).
 *
 * The `/Network` file server (`smbfs.c`) holds callers, keeps folders in
 * memory, waits on the network through a waiter thread, says what each
 * server is doing and tries a server again when it comes back. None of that
 * is about the protocol it speaks. This is the part that is: one SFTP
 * connection - the SSH Kit's transport and sign-in, the `sftp` subsystem,
 * and the SSH Kit's SFTP client (`sftp_client.h`) - turned into the
 * operations a disk answers: a folder's names, a file's facts, a read into
 * the caller's bytes, a write from them, a delete, a rename, a new folder.
 *
 * **Sans-wait, as the kits under it are.** It never blocks: the bytes go
 * out through `wire.write` and come in through `wire.read`, both answered
 * at once, and `sftpfs_pump` is called when the waiter says something
 * arrived or room appeared. In the file server the wire is the Network
 * Kit's ring (`netclient.h`); on the Mac, in `tools/test_netfs.c`, it is a
 * socket to OpenSSH's `sshd` and to `tools/test_netfs_peer.c` - the same
 * code.
 *
 * **It decides; the caller acts after.** An operation's answer comes to
 * `done` from inside `sftpfs_pump`, and `done` only records it - the file
 * server's libsmb2 callbacks work the same way. How the connection is going
 * (`sftpfs_phase`) is read by the caller after each pump, never told to it
 * from inside one, so nothing here is freed under its own feet.
 *
 * **A file's bytes land where the caller keeps them**: a read's in the
 * caller's region, at its offset, straight from the channel; a write's are
 * sent from the region. Only names, handles and facts pass through this
 * file's own memory.
 */

#ifndef KOSMOS_SFTPFS_H
#define KOSMOS_SFTPFS_H

#include <stddef.h>
#include <stdint.h>

struct sftpfs;

/* The connection under it: bytes out, bytes in, both answered at once. */
struct sftpfs_wire {
    void *ctx;
    /* How many it took (0 when full), or -1 when the connection is over. */
    long (*write)(void *ctx, const uint8_t *bytes, size_t n);
    /* How many arrived, up to `n` (0: none yet), or -1: over, nothing left. */
    long (*read)(void *ctx, uint8_t *bytes, size_t n);
};

/* What a name is. */
#define SFTPFS_FILE   1u
#define SFTPFS_DIR    2u
#define SFTPFS_OTHER  3u        /* a link the server did not follow, a device */

struct sftpfs_entry {
    char    *name;
    uint32_t kind;              /* SFTPFS_* */
    uint64_t size;
    uint64_t mtime;             /* seconds since 1970; 0: not said */
};

/* An operation answered. Pointers are good only during the call. */
struct sftpfs_result {
    int         err;            /* SFTPC_OK, or an SFTPC_* error */
    const char *says;           /* the server's own line, when it gave one */
    uint64_t    n;              /* a read's or a write's bytes */
    uint32_t    kind;           /* stat, open: SFTPFS_* */
    uint64_t    size, mtime;    /* stat, open */
    int         handle;         /* open: what `sftpfs_read` is given */
    const struct sftpfs_entry *entries;  /* list: sorted by name */
    unsigned    count;
};

struct sftpfs_hooks {
    void *ctx;
    void (*done)(void *ctx, void *cookie, const struct sftpfs_result *r);
};

/* How the connection is going. */
enum {
    SFTPFS_STARTING = 0,        /* the key exchange under way */
    SFTPFS_PROVED,              /* the server proved its key: `sftpfs_host_key` */
    SFTPFS_READY,               /* signed in, the subsystem open, home known */
    SFTPFS_ENDED,               /* over: `sftpfs_ending`, `sftpfs_why` */
};

/* Why it ended. */
enum {
    SFTPFS_GONE = 1,            /* nobody answered, or the connection closed */
    SFTPFS_REFUSED,             /* the account or its password was refused */
    SFTPFS_CHANGED,             /* the server's key is not the one expected */
    SFTPFS_NO_SFTP,             /* signed in, and the server offers no SFTP */
    SFTPFS_LEFT,                /* `sftpfs_free` asked it to end */
};

/* Flags of `sftpfs_write`. */
#define SFTPFS_CREATE  1u       /* made when it is not there */
#define SFTPFS_TRUNC   2u       /* emptied first: the file is replaced whole */
#define SFTPFS_CUT     4u       /* it ends where the bytes do */

/*
 * A connection's state, given 32 bytes fit for keys. The transport starts
 * at `sftpfs_begin`; NULL when there is no memory.
 */
struct sftpfs *sftpfs_new(const struct sftpfs_hooks *hooks, const struct sftpfs_wire *wire,
                          const uint8_t seed[32]);

/*
 * The conversation begun: the version line and the first key exchange
 * sent. `probe`: only until the server proves its key, then over. Otherwise
 * signed in as `user`, by `key_seed` (Ed25519) when it is given and by the
 * password when it is not - which is copied into the SSH Kit and zeroed
 * there once sent. `expect`: the key the server must prove, or NULL to take
 * whatever it proves and say what it was (`sftpfs_host_key`).
 */
void sftpfs_begin(struct sftpfs *fs, const char *user, const char *password, size_t password_n,
                  const uint8_t key_seed[32], const uint8_t expect[32], int probe);

/* What arrived read and acted on, what is due sent: after the waiter says
 * the connection has something, or room, and after any request. */
void sftpfs_pump(struct sftpfs *fs);

/* Whether bytes are waiting for room on the wire. */
int  sftpfs_wants_out(const struct sftpfs *fs);

int         sftpfs_phase(const struct sftpfs *fs);
int         sftpfs_ending(const struct sftpfs *fs);     /* SFTPFS_GONE... once ENDED */
const char *sftpfs_why(const struct sftpfs *fs);
/* The key the server proved, or NULL before it has: 32 bytes of Ed25519. */
const uint8_t *sftpfs_host_key(const struct sftpfs *fs);
/* Where the server says this account starts (REALPATH "."), once READY. */
const char *sftpfs_home(const struct sftpfs *fs);
uint64_t    sftpfs_received(const struct sftpfs *fs);   /* bytes off the wire */
uint64_t    sftpfs_requests(const struct sftpfs *fs);   /* SFTP requests made */
uint32_t    sftpfs_read_size(const struct sftpfs *fs);  /* one READ's most */

/* Ended, a DISCONNECT sent if there is still a connection, and freed. No
 * `done` is called for what was in flight: the caller fails its own. */
void sftpfs_free(struct sftpfs *fs);

/*
 * Operations, each answered once through `done` with its `cookie` - from a
 * later `sftpfs_pump`, never before the call returns. 0 when begun, or an
 * SFTPC_* error now (no `done` then). Paths are the server's, absolute.
 */
int  sftpfs_list(struct sftpfs *fs, const char *path, void *cookie);
int  sftpfs_stat(struct sftpfs *fs, const char *path, void *cookie);
/* A file opened to be read: `handle` and its `size` in the result. */
int  sftpfs_open_read(struct sftpfs *fs, const char *path, void *cookie);
/* `n` bytes from `offset` into `dst`, as many requests in flight as the
 * server takes; `n` in the result is how many landed - fewer at the end. */
int  sftpfs_read(struct sftpfs *fs, int handle, uint64_t offset, uint8_t *dst, size_t n,
                 void *cookie);
void sftpfs_close(struct sftpfs *fs, int handle);
/* `n` bytes from `src` at `offset` (SFTPFS_* flags); with `n` 0 and
 * SFTPFS_CUT, the file's size set to `offset`. */
int  sftpfs_write(struct sftpfs *fs, const char *path, uint32_t flags, uint64_t offset,
                  const uint8_t *src, size_t n, void *cookie);
int  sftpfs_remove(struct sftpfs *fs, const char *path, int folder, void *cookie);
int  sftpfs_mkdir(struct sftpfs *fs, const char *path, void *cookie);
/* `replace`: what is at `to` is replaced, when the server offers that. */
int  sftpfs_rename(struct sftpfs *fs, const char *from, const char *to, int replace,
                   void *cookie);
/* A question with no other purpose than to be answered (REALPATH "."). */
int  sftpfs_echo(struct sftpfs *fs, void *cookie);

/* A key as OpenSSH prints it: "SHA256:" and 43 characters of base64. */
void sftpfs_fingerprint(const uint8_t key[32], char out[52]);

/* An SFTPC_* error as a sentence for a person. */
const char *sftpfs_error_text(int err);

#endif /* KOSMOS_SFTPFS_H */

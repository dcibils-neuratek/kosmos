/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * FTP and FTPS under `/Network`: the protocol half (`ftpfs.c`,
 * `docs/transfer.md` T7), beside SFTP's (`sftpfs.h`).
 *
 * **The same shape as `sftpfs`**, so the `/Network` file server (`smbfs.c`)
 * steps either through one seam: the same answers (`struct sftpfs_result`,
 * `sftpfs_entry`, `sftpfs_hooks`), the same phases and endings, the same
 * flags for a write, and the SSH Kit's SFTPC_* numbers for what went wrong.
 * What a person sees of a server - a folder's names, a file's facts, a read
 * into their bytes, a write from them - does not depend on which protocol
 * is under it.
 *
 * **What FTP needs that SFTP does not**: a second connection. Every
 * listing and every file crosses on a data connection of its own, opened by
 * this side to the port the server names in its answer to `EPSV` (or
 * `PASV`), always to the control connection's address and never to the
 * one `PASV` says - which behind a router is often wrong, and which a
 * hostile server could point anywhere. So the wire has two slots, the
 * control connection the caller opened and a data connection opened when
 * asked (`ftpfs_net.open`).
 *
 * **Passive only.** Active mode would need the server to connect in, past
 * whatever router is in between (`transfer.md`, *Passive mode only*).
 *
 * **TLS**, on the TLS Kit's core: `ftps://` on port 990 speaks TLS from the
 * first byte (implicit); `ftps://` on any other port asks `AUTH TLS` and
 * goes no further without it (explicit); `ftp://` asks `AUTH TLS` as well,
 * and goes on in the clear only if the server refuses it - which the probe
 * says (`ftpfs_encrypted`), so the window says so before a password is
 * typed (decision 5). Once encrypted, `PBSZ 0` and `PROT P` make every data
 * connection TLS too, and each one must show the same key as the control
 * connection did.
 *
 * **Whose key it is.** The certificate is checked against the image's
 * authorities, and is pinned whatever that check says, as an SSH server's
 * key is: the key it carries, hashed with SHA-256 (`ftpfs_host_key`), shown
 * by the window the first time and given back as the key to expect after.
 * A server showing another is refused, never tried again.
 *
 * **Sans-wait, as `sftpfs` is.** Nothing here blocks: every operation is
 * begun and answered from a later `ftpfs_pump`, called when the waiter says
 * a connection has bytes or room. FTP's control connection does one thing
 * at a time, so operations queue here and run in order.
 *
 * **What FTP cannot do, said rather than pretended**: a write at an offset
 * is `REST` and `STOR` - a server refusing `REST` for a store is offered
 * `APPE`, which is right only for the copy job's writes, each starting
 * where the last ended; setting a file's size other than to nothing is not
 * offered at all. A read at an offset is `REST` and `RETR`, a new data
 * connection, so a file read straight through keeps one `RETR` open and
 * asks again only when a read is not where the last one ended.
 */

#ifndef KOSMOS_FTPFS_H
#define KOSMOS_FTPFS_H

#include <stddef.h>
#include <stdint.h>

#include "sftpfs.h"

struct ftpfs;

/* The two connections. */
#define FTPFS_CONTROL  0
#define FTPFS_DATA     1

struct ftpfs_net {
    void *ctx;
    /* Bytes out on a slot: how many it took (0 when full), -1 when over. */
    long (*write)(void *ctx, int slot, const uint8_t *bytes, size_t n);
    /* Bytes in from a slot: how many (0: none yet), -1 when over and empty. */
    long (*read)(void *ctx, int slot, uint8_t *bytes, size_t n);
    /* A data connection begun, to the control connection's address at
     * `port`: 0, or -1 when it could not be. */
    int  (*open)(void *ctx, uint16_t port);
    /* The data connection: this end done sending, the far end still read. */
    void (*shutdown)(void *ctx);
    /* The data connection let go of. */
    void (*close)(void *ctx);
    /* Seconds since 1970, or 0 when the machine has no clock: a `LIST`
     * line's date without a year is read against it. May be NULL. */
    uint64_t (*now)(void *ctx);
};

/* How the conversation is made secure. */
#define FTPFS_TLS_IF_OFFERED  0     /* ftp://: TLS when offered, plain when refused */
#define FTPFS_TLS_EXPLICIT    1     /* ftps:// not on 990: AUTH TLS, or nothing */
#define FTPFS_TLS_IMPLICIT    2     /* ftps:// on 990: TLS from the first byte */

/*
 * A connection's state, for the server named `host` (sent in TLS's SNI and
 * the name a certificate is checked for). NULL when there is no memory.
 */
struct ftpfs *ftpfs_new(const struct sftpfs_hooks *hooks, const struct ftpfs_net *net,
                        const char *host, int tls);

/*
 * The conversation begun on a control connection already open. `probe`:
 * only until the server has said who it is - its greeting, and its key once
 * TLS is up, or that it refused TLS - then over. Otherwise signed in as
 * `user` with `password`, copied here and wiped once sent; `anonymous` with
 * no password sends `anonymous@`, as a browser does. `expect`: the key the
 * server's certificate must carry, or NULL to take the one it shows.
 */
void ftpfs_begin(struct ftpfs *fs, const char *user, const char *password, size_t password_n,
                 const uint8_t expect[32], int probe);

void ftpfs_pump(struct ftpfs *fs);
int  ftpfs_wants_out(const struct ftpfs *fs);

int         ftpfs_phase(const struct ftpfs *fs);       /* SFTPFS_STARTING... */
int         ftpfs_ending(const struct ftpfs *fs);      /* SFTPFS_GONE... once ENDED */
const char *ftpfs_why(const struct ftpfs *fs);
/* The certificate's key, hashed, once TLS is up; NULL in the clear. */
const uint8_t *ftpfs_host_key(const struct ftpfs *fs);
/* 1 once TLS is up on the control connection; 0 in the clear. */
int         ftpfs_encrypted(const struct ftpfs *fs);
/* 1 once the server is known to have refused TLS (ftp:// only). */
int         ftpfs_refused_tls(const struct ftpfs *fs);
const char *ftpfs_home(const struct ftpfs *fs);
uint64_t    ftpfs_received(const struct ftpfs *fs);
uint64_t    ftpfs_requests(const struct ftpfs *fs);
/*
 * What the waiter should watch the data connection for. **Only while
 * something is reading or writing it**: a read's stream kept open between
 * reads leaves bytes in the ring on purpose, and a waiter told to wait for
 * bytes there would be woken at once, every time, for nothing.
 */
int         ftpfs_data_open(const struct ftpfs *fs);
int         ftpfs_data_wants_in(const struct ftpfs *fs);
int         ftpfs_data_wants_out(const struct ftpfs *fs);

/* QUIT sent if it can be, both connections let go of, and freed. No `done`
 * for what was in flight. */
void ftpfs_free(struct ftpfs *fs);

/* Operations: as `sftpfs`'s, answered through `done` from a later pump. */
int  ftpfs_list(struct ftpfs *fs, const char *path, void *cookie);
int  ftpfs_stat(struct ftpfs *fs, const char *path, void *cookie);
int  ftpfs_open_read(struct ftpfs *fs, const char *path, void *cookie);
int  ftpfs_read(struct ftpfs *fs, int handle, uint64_t offset, uint8_t *dst, size_t n,
                void *cookie);
void ftpfs_close(struct ftpfs *fs, int handle);
int  ftpfs_write(struct ftpfs *fs, const char *path, uint32_t flags, uint64_t offset,
                 const uint8_t *src, size_t n, void *cookie);
int  ftpfs_remove(struct ftpfs *fs, const char *path, int folder, void *cookie);
int  ftpfs_mkdir(struct ftpfs *fs, const char *path, void *cookie);
int  ftpfs_rename(struct ftpfs *fs, const char *from, const char *to, int replace,
                  void *cookie);
int  ftpfs_echo(struct ftpfs *fs, void *cookie);

/* A key as the window shows it: "SHA256:" and 43 characters of base64. */
void ftpfs_fingerprint(const uint8_t key[32], char out[52]);

#endif /* KOSMOS_FTPFS_H */

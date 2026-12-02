/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SFTP_CLIENT_H
#define KOSMOS_SFTP_CLIENT_H

/*
 * SFTP's client half (`docs/transfer.md` T1), version 3
 * (draft-ietf-secsh-filexfer-02, what OpenSSH speaks), beside the server
 * half in `sftp.c`. Sans-IO, as the rest of the SSH Kit: it is handed the
 * bytes a channel carried and hands back the bytes to send, so the
 * `/Network` file server runs it in its loop, the Lua door runs it in
 * `s:pump()`, and `tools/test_ssh.c` runs it against the Mac's own
 * `sftp-server` over two pipes - the same code.
 *
 * Two layers:
 *
 * - **Requests built and replies read, as pure functions over bytes**
 *   (`sftpc_req_*`, `sftpc_get_attrs`, `sftpc_names_next`).
 * - **A conversation** (`struct sftpc`): INIT and VERSION, the extensions
 *   the server offers, `limits@openssh.com` asked when it is offered,
 *   request ids, and every reply matched to the request it answers. Many
 *   requests are in flight at once, which is what makes SFTP fast: one
 *   round trip is paid for a whole window of reads.
 *
 * **A file's bytes are never copied into a buffer of this kit's.** A READ
 * is given the place its bytes are to land - the caller's region - and a
 * DATA reply's bytes are copied there straight from the channel's, as they
 * arrive, whatever way the channel cut them; a WRITE's bytes are handed to
 * `send` from where the caller keeps them, after a header built here. What
 * passes through the kit's own buffer is everything else: handles, names,
 * attributes, a status line.
 */

#include <stddef.h>
#include <stdint.h>

#include "sftp.h"
#include "ssh.h"

/* Requests in flight at once on one conversation. */
#define SFTPC_SLOTS          64
/* Bytes asked for by READs and WRITEs in flight, together: the window this
 * kit's channel opens to the peer (SSH_WINDOW, 2 MiB), so the server is
 * never asked for more than it may send without waiting for us. 64 reads
 * of 32 KB without `limits@openssh.com`; 8 of 256 KB with OpenSSH's. */
#define SFTPC_INFLIGHT_BYTES (2u << 20)
/* A READ's or a WRITE's size when the server does not state its limits:
 * what every SFTP server takes (OpenSSH's own client uses it). */
#define SFTPC_IO_DEFAULT     32768u
/* The most asked in one READ or WRITE whatever the server says it takes. */
#define SFTPC_IO_MOST        (256u * 1024u)
/* Paths and handles as they may be sent. A handle's limit is the draft's. */
#define SFTPC_PATH_MAX       4096u
#define SFTPC_HANDLE_MAX     256u
/* The buffer the caller hands `sftpc_init`: a reply as large as OpenSSH's
 * sftp-server sends (256 KB) and its header. DATA never goes through it. */
#define SFTPC_BUF_MIN        SFTP_PACKET_MAX
/* Jobs (`sftpc_fetch`, `sftpc_put`) running at once on one conversation. */
#define SFTPC_JOBS           16

/* What a request or a reply comes to. SFTP's status codes, as this kit
 * names them; a sentence for a person is `sftpc_error_text`'s. */
enum {
    SFTPC_OK          = 0,
    SFTPC_EOF         = -1,     /* SSH_FX_EOF: past the end, or no more names */
    SFTPC_NOT_FOUND   = -2,     /* SSH_FX_NO_SUCH_FILE */
    SFTPC_DENIED      = -3,     /* SSH_FX_PERMISSION_DENIED */
    SFTPC_FAILED      = -4,     /* SSH_FX_FAILURE, and any code not in v3 */
    SFTPC_BAD_MESSAGE = -5,     /* SSH_FX_BAD_MESSAGE: the server read ours as malformed */
    SFTPC_UNSUPPORTED = -6,     /* SSH_FX_OP_UNSUPPORTED, or an extension not offered */
    SFTPC_ENDED       = -7,     /* SSH_FX_NO_CONNECTION, _CONNECTION_LOST, or the
                                 * conversation is over */
    SFTPC_PROTOCOL    = -8,     /* the server's reply made no sense: the end */
    SFTPC_BUSY        = -9,     /* no slot, or the bytes in flight at their most */
    SFTPC_TOO_LONG    = -10,    /* a path, a handle or a size past what is sent */
    SFTPC_NOT_READY   = -11,    /* before VERSION (and `limits`) came back */
};

/* SSH_FX_* the server may send that `sftp.h` does not name. */
enum { SFTP_NO_CONNECTION = 6, SFTP_CONNECTION_LOST = 7 };

/* ATTRS' flags, draft-02 5. */
#define SFTPC_ATTR_SIZE        0x00000001u
#define SFTPC_ATTR_UIDGID      0x00000002u
#define SFTPC_ATTR_PERMISSIONS 0x00000004u
#define SFTPC_ATTR_ACMODTIME   0x00000008u
#define SFTPC_ATTR_EXTENDED    0x80000000u

/* What a file is, as v3 says it: only the fields `flags` names are meant. */
struct sftpc_attrs {
    uint32_t flags;
    uint64_t size;
    uint32_t uid, gid;
    uint32_t permissions;       /* with the type bits: 0100644 a file, 040755 a folder */
    uint32_t atime, mtime;      /* seconds since 1970 */
};

/* Extensions the server offered in VERSION, as `sftpc.ext` bits. */
#define SFTPC_EXT_POSIX_RENAME 0x01u     /* posix-rename@openssh.com */
#define SFTPC_EXT_LIMITS       0x02u     /* limits@openssh.com */
#define SFTPC_EXT_FSYNC        0x04u     /* fsync@openssh.com */
#define SFTPC_EXT_STATVFS      0x08u     /* statvfs@openssh.com */
#define SFTPC_EXT_HARDLINK     0x10u     /* hardlink@openssh.com */

/* ---- requests, built: the packet's length, or 0 when it does not fit ---- */

size_t sftpc_req_init(uint8_t *out, size_t cap);
/* STAT, LSTAT, OPENDIR, REMOVE, RMDIR, REALPATH, READLINK: a path. */
size_t sftpc_req_path(uint8_t *out, size_t cap, uint8_t type, uint32_t id,
                      const char *path, size_t n);
/* CLOSE, FSTAT, READDIR: a handle. */
size_t sftpc_req_handle(uint8_t *out, size_t cap, uint8_t type, uint32_t id,
                        const uint8_t *h, size_t hn);
/* OPEN (pflags SFTP_FXF_*), MKDIR, SETSTAT: a path and attributes; FSETSTAT:
 * a handle and attributes. `a` NULL sends none. */
size_t sftpc_req_open(uint8_t *out, size_t cap, uint32_t id, const char *path, size_t n,
                      uint32_t pflags, const struct sftpc_attrs *a);
size_t sftpc_req_path_attrs(uint8_t *out, size_t cap, uint8_t type, uint32_t id,
                            const char *path, size_t n, const struct sftpc_attrs *a);
size_t sftpc_req_fsetstat(uint8_t *out, size_t cap, uint32_t id, const uint8_t *h, size_t hn,
                          const struct sftpc_attrs *a);
size_t sftpc_req_read(uint8_t *out, size_t cap, uint32_t id, const uint8_t *h, size_t hn,
                      uint64_t offset, uint32_t len);
/* WRITE's header alone, its data's length counted in the packet's: the
 * `n` bytes of data are sent after it, from wherever they are. */
size_t sftpc_req_write_head(uint8_t *out, size_t cap, uint32_t id, const uint8_t *h, size_t hn,
                            uint64_t offset, uint32_t n);
/* RENAME, or the extension `posix-rename@openssh.com`, which replaces. */
size_t sftpc_req_rename(uint8_t *out, size_t cap, uint32_t id, int posix,
                        const char *from, size_t fn, const char *to, size_t tn);
/* EXTENDED with a name and nothing after it (`limits@openssh.com`). */
size_t sftpc_req_extended(uint8_t *out, size_t cap, uint32_t id, const char *name);

/* ---- replies, read ------------------------------------------------------- */

/* ATTRS at the cursor: 0, or -1 when cut short or flagged with what v3
 * does not have (its length could not be known). */
int sftpc_get_attrs(struct ssh_rd *r, struct sftpc_attrs *a);

/* A NAME reply's entries, one at a time. The reply was checked whole
 * before it was handed over, so `sftpc_names_next` meets no surprises: 1
 * and an entry, or 0 at the end. The pointers are into the reply. */
struct sftpc_names {
    struct ssh_rd r;
    uint32_t left;
};
struct sftpc_entry {
    const char *name;   size_t name_n;
    const char *longname; size_t long_n;   /* `ls -l`'s line, OpenSSH's */
    struct sftpc_attrs attrs;
};
int sftpc_names_next(struct sftpc_names *it, struct sftpc_entry *e);

/* An SSH_FX_* code as this kit's error, and a sentence for a person. */
int         sftpc_error(uint32_t code);
const char *sftpc_error_text(int err);

/* ---- a conversation ------------------------------------------------------ */

struct sftpc;
struct sftpc_job;

/* A request answered: handed to `reply` once, the slot already free, so a
 * new request may be made from inside it. Pointers are good only during
 * the call. */
struct sftpc_reply {
    uint8_t  req;           /* the request it answers (SFTP_OPEN...); SFTP_VERSION
                             * once the conversation is ready; 0 when it ended */
    uint32_t id;
    void    *tag;           /* what the request was given */
    int      err;           /* SFTPC_OK or an error */
    const char *msg;        /* STATUS's line, when there was one */
    size_t   msg_n;
    const uint8_t *handle;  /* OPEN, OPENDIR */
    size_t   handle_n;
    struct sftpc_attrs attrs;   /* STAT, LSTAT, FSTAT */
    struct sftpc_names names;   /* READDIR, REALPATH: its entries */
    uint32_t count;
    size_t   data_n;        /* READ: bytes that landed at its `dst`; a job: its bytes */
    struct sftpc_job *job;  /* a job finished */
};

/* A READ or a WRITE's slot. */
struct sftpc_slot {
    int      used;
    uint32_t id;
    uint8_t  req;
    void    *tag;
    struct sftpc_job *job;
    uint8_t *dst;           /* READ: where its bytes land */
    uint32_t want;          /* READ, WRITE: how many */
    uint64_t rel;           /* a job's: where in its buffer */
};

/*
 * **A job**: a run of a file read into one buffer, or written from one,
 * with as many READs or WRITEs in flight as the slots and the byte budget
 * allow, each as large as the server takes. A READ the server answers
 * short - it may, and not only at the end - is asked again for what is
 * missing; EOF ends the run where it was met. One `reply` when it is all
 * done, with `job` set and `data_n` the bytes read or written.
 *
 * The caller keeps the job and its buffer until that reply. The file's
 * handle is copied into the job.
 */
struct sftpc_job {
    uint8_t  handle[SFTPC_HANDLE_MAX];
    size_t   handle_n;
    uint64_t offset;        /* the file's offset of buf[0] */
    uint8_t *buf;
    size_t   n;
    void    *tag;
    int      put;           /* 1: written from buf */
    size_t   next;          /* buf asked for up to here */
    size_t   end;           /* fetch: where EOF was met, or n */
    size_t   moved;         /* bytes landed or acknowledged */
    unsigned inflight;
    int      err;
    int      active;
};

enum { SFTPC_S_INIT, SFTPC_S_LIMITS, SFTPC_S_READY, SFTPC_S_ENDED };

struct sftpc {
    /* Bytes for the server, in order, all of them. */
    void   (*send)(void *ctx, const uint8_t *bytes, size_t n);
    /* How many bytes `send` would pass on now without keeping a copy; NULL
     * for no limit. A job issues a WRITE only when it fits, and goes on
     * when the caller says so with `sftpc_resume`. */
    size_t (*room)(void *ctx);
    void   (*reply)(void *ctx, const struct sftpc_reply *r);
    void    *ctx;

    int      state;
    uint32_t version;
    uint32_t ext;           /* SFTPC_EXT_* */
    /* limits@openssh.com, 0 where not stated. */
    uint64_t lim_packet, lim_read, lim_write, lim_handles;
    uint32_t io_read, io_write;     /* what one READ, one WRITE asks */
    const char *why;        /* why it ended */

    uint32_t next_id;
    struct sftpc_slot slot[SFTPC_SLOTS];
    unsigned busy;
    size_t   inflight;      /* READ and WRITE bytes in flight */
    struct sftpc_job *jobs[SFTPC_JOBS];

    /* What has arrived of the reply being read. */
    uint8_t  head[13];      /* length, type, id, and DATA's length */
    size_t   head_n;
    uint8_t *buf;           /* the caller's, at least SFTPC_BUF_MIN */
    size_t   cap;
    size_t   body_n, body_want;
    struct sftpc_slot data; /* a DATA reply's slot, while its bytes stream in */
    uint32_t data_left, data_got;
    int      in_body;

    uint8_t  out[2 * SFTPC_PATH_MAX + 128];
};

/* Begin: INIT is sent at once. Once VERSION is back - and the limits, when
 * offered - `reply` hears `req` SFTP_VERSION, and requests may be made.
 * `buf` is the caller's, at least SFTPC_BUF_MIN bytes. */
void sftpc_init(struct sftpc *c, uint8_t *buf, size_t cap,
                void (*send)(void *ctx, const uint8_t *bytes, size_t n),
                size_t (*room)(void *ctx),
                void (*reply)(void *ctx, const struct sftpc_reply *r), void *ctx);

/* Bytes from the channel, cut anyhow. Every reply they complete is handed
 * to `reply` before this returns. -1 once the conversation has ended. */
int  sftpc_input(struct sftpc *c, const uint8_t *bytes, size_t n);

/* The channel is gone: every request in flight answered SFTPC_ENDED. */
void sftpc_end(struct sftpc *c, const char *why);

/* Jobs held back by `room`: go on. */
void sftpc_resume(struct sftpc *c);

/* Requests. Each answers its id (0 or more), or an error; `tag` comes back
 * in the reply. Paths are bytes as the server knows them, `n` long. */
long sftpc_open(struct sftpc *c, const char *path, size_t n, uint32_t pflags,
                const struct sftpc_attrs *a, void *tag);
long sftpc_close(struct sftpc *c, const uint8_t *h, size_t hn, void *tag);
long sftpc_opendir(struct sftpc *c, const char *path, size_t n, void *tag);
long sftpc_readdir(struct sftpc *c, const uint8_t *h, size_t hn, void *tag);
long sftpc_stat(struct sftpc *c, const char *path, size_t n, int lstat, void *tag);
long sftpc_fstat(struct sftpc *c, const uint8_t *h, size_t hn, void *tag);
long sftpc_setstat(struct sftpc *c, const char *path, size_t n, const struct sftpc_attrs *a,
                   void *tag);
long sftpc_fsetstat(struct sftpc *c, const uint8_t *h, size_t hn, const struct sftpc_attrs *a,
                    void *tag);
long sftpc_remove(struct sftpc *c, const char *path, size_t n, void *tag);
long sftpc_mkdir(struct sftpc *c, const char *path, size_t n, const struct sftpc_attrs *a,
                 void *tag);
long sftpc_rmdir(struct sftpc *c, const char *path, size_t n, void *tag);
long sftpc_realpath(struct sftpc *c, const char *path, size_t n, void *tag);
/* `replace` 1: posix-rename@openssh.com, which replaces what is at `to`;
 * SFTPC_UNSUPPORTED when the server did not offer it. 0: v3's RENAME,
 * which OpenSSH refuses when `to` exists. */
long sftpc_rename(struct sftpc *c, const char *from, size_t fn, const char *to, size_t tn,
                  int replace, void *tag);
/* One READ of `len` (at most `io_read`) into `dst`; its reply's `data_n`
 * says how much landed - fewer when the server answered short. */
long sftpc_read(struct sftpc *c, const uint8_t *h, size_t hn, uint64_t offset,
                uint8_t *dst, uint32_t len, void *tag);
/* One WRITE of `len` (at most `io_write`) from `src`, sent from there. */
long sftpc_write(struct sftpc *c, const uint8_t *h, size_t hn, uint64_t offset,
                 const uint8_t *src, uint32_t len, void *tag);

/* Jobs: `buf` filled from the file at `offset` (`n` bytes, fewer at its
 * end), or written to it from `buf`. SFTPC_OK once begun, or an error. */
int  sftpc_fetch(struct sftpc *c, struct sftpc_job *j, const uint8_t *h, size_t hn,
                 uint64_t offset, uint8_t *buf, size_t n, void *tag);
int  sftpc_put(struct sftpc *c, struct sftpc_job *j, const uint8_t *h, size_t hn,
               uint64_t offset, const uint8_t *buf, size_t n, void *tag);

/* ---- the channel it runs on -------------------------------------------- */

/* Client: a session channel asking for the subsystem `name` ("sftp") once
 * it is open: its number, or -1. SSH_EV_OPEN says the request went; a
 * refusal comes as SSH_EV_EXIT 255 and the channel's close, as a refused
 * command's does. In `ssh_conn.c`; declared here until `ssh.h` takes it. */
int  ssh_conn_open_subsystem(struct ssh_conn *c, const char *name);

#endif /* KOSMOS_SFTP_CLIENT_H */

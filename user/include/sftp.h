/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_SFTP_H
#define KOSMOS_SFTP_H

#include <stddef.h>
#include <stdint.h>

/*
 * SFTP, version 3 (draft-ietf-secsh-filexfer-02, what OpenSSH speaks): its
 * packets, and nothing of what they mean (`docs/ssh.md`, S5). A request is
 * parsed into `struct sftp_req` and handed to whoever answers it - `sshd`,
 * through the namespace - and a reply is built into a buffer here. The
 * bytes of a file are never copied by this code but once: a WRITE's data
 * is pointed at where it lies in the packet, and a DATA reply's is copied
 * in from wherever the caller keeps it.
 *
 * Sans-IO, as the rest of the SSH Kit: `sftp_take` is given a channel's
 * bytes as they come, and calls back once a packet a request.
 */

enum {
    SFTP_INIT = 1, SFTP_VERSION = 2, SFTP_OPEN = 3, SFTP_CLOSE = 4,
    SFTP_READ = 5, SFTP_WRITE = 6, SFTP_LSTAT = 7, SFTP_FSTAT = 8,
    SFTP_SETSTAT = 9, SFTP_FSETSTAT = 10, SFTP_OPENDIR = 11,
    SFTP_READDIR = 12, SFTP_REMOVE = 13, SFTP_MKDIR = 14, SFTP_RMDIR = 15,
    SFTP_REALPATH = 16, SFTP_STAT = 17, SFTP_RENAME = 18,
    SFTP_READLINK = 19, SFTP_SYMLINK = 20,
    SFTP_STATUS = 101, SFTP_HANDLE = 102, SFTP_DATA = 103, SFTP_NAME = 104,
    SFTP_ATTRS = 105, SFTP_EXTENDED = 200, SFTP_EXTENDED_REPLY = 201,
};

enum {
    SFTP_OK = 0, SFTP_EOF = 1, SFTP_NO_SUCH_FILE = 2,
    SFTP_PERMISSION_DENIED = 3, SFTP_FAILURE = 4, SFTP_BAD_MESSAGE = 5,
    SFTP_OP_UNSUPPORTED = 8,
};

/* OPEN's pflags. */
#define SFTP_FXF_READ   0x01u
#define SFTP_FXF_WRITE  0x02u
#define SFTP_FXF_APPEND 0x04u
#define SFTP_FXF_CREAT  0x08u
#define SFTP_FXF_TRUNC  0x10u
#define SFTP_FXF_EXCL   0x20u

/* The largest packet taken: a WRITE of 255 KB and its header. OpenSSH's
 * client writes 32 KB at a time, and asks the server's limit only through
 * an extension this does not offer. */
#define SFTP_PACKET_MAX (256u * 1024u + 1024u)

struct sftp_req {
    uint8_t  type;
    uint32_t id;
    const char *path;  size_t path_n;   /* OPEN, *STAT, OPENDIR, REMOVE, MKDIR,
                                         * RMDIR, REALPATH, RENAME's old */
    const char *path2; size_t path2_n;  /* RENAME's new */
    const char *handle; size_t handle_n;
    uint64_t offset;                    /* READ, WRITE */
    uint32_t len;                       /* READ: how much is asked */
    uint32_t pflags;                    /* OPEN */
    const uint8_t *data; size_t data_n; /* WRITE */
};

struct sftp_in {
    uint8_t *buf;                       /* SFTP_PACKET_MAX + 4, the caller's */
    size_t n;
    int bad;                            /* a packet past the limit: the end */
};

/* Bytes from the channel; `got` for each whole request, in order. A packet
 * that cannot be parsed is answered by the caller as BAD_MESSAGE when its
 * id could be read (`req.type` 0), and a packet past the limit ends it:
 * -1, and nothing more is taken. */
int sftp_take(struct sftp_in *in, const uint8_t *bytes, size_t n,
              void (*got)(void *ctx, const struct sftp_req *req), void *ctx);

/* What a file or a folder is, for NAME and ATTRS. */
struct sftp_attrs {
    int      has_size;
    uint64_t size;
    uint32_t permissions;               /* 0100644, 040755; 0 for none */
    int      has_time;
    uint32_t mtime;                     /* seconds since 1970 */
};

/* A reply, built into `out` (at least `cap`): its length, or 0 when it
 * does not fit. */
size_t sftp_version(uint8_t *out, size_t cap);
size_t sftp_status(uint8_t *out, size_t cap, uint32_t id, uint32_t code, const char *why);
size_t sftp_handle(uint8_t *out, size_t cap, uint32_t id, const char *h, size_t n);
size_t sftp_data(uint8_t *out, size_t cap, uint32_t id, const uint8_t *data, size_t n);
size_t sftp_attrs_reply(uint8_t *out, size_t cap, uint32_t id, const struct sftp_attrs *a);

/* NAME: begun, an entry added at a time, and ended with its count. */
struct sftp_name {
    uint8_t *out;
    size_t cap, n;
    uint32_t count;
    int over;
};
void   sftp_name_begin(struct sftp_name *nm, uint8_t *out, size_t cap, uint32_t id);
void   sftp_name_add(struct sftp_name *nm, const char *name, size_t name_n,
                     const char *longname, size_t long_n, const struct sftp_attrs *a);
size_t sftp_name_end(struct sftp_name *nm);

#endif /* KOSMOS_SFTP_H */

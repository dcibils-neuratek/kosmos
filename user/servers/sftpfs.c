/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * SFTP under `/Network`: the protocol half (`sftpfs.h`, `docs/transfer.md`
 * T3 and T4). One connection: the SSH Kit's client transport, signed in by
 * a password or a key, one session channel asking for the `sftp`
 * subsystem, and the SSH Kit's SFTP client on it. Above that, the
 * operations a disk answers, each a short run of SFTP requests:
 *
 *   list        OPENDIR, READDIR until EOF, CLOSE - the names sorted once
 *   stat        STAT
 *   open_read   OPEN, FSTAT - the handle kept, as the file server keeps a
 *               share's open for a film read a megabyte at a time
 *   read        a job (`sftpc_fetch`): as many READs in flight as the
 *               server's limits and the channel's window allow
 *   write       OPEN (CREAT, TRUNC as asked), a job (`sftpc_put`), FSETSTAT
 *               for the size when the file is to end there, CLOSE
 *   remove      REMOVE, or RMDIR for a folder
 *   mkdir       MKDIR
 *   rename      RENAME, or posix-rename@openssh.com to replace
 *   echo        REALPATH "."
 *
 * **Two queues on the way out**, as the SSH Kit's own Lua door has them
 * (`ssh_kosmos.c`): what the channel's window has not taken yet, and what
 * the wire has not taken yet. A job's WRITEs are offered only as far as the
 * channel takes them now (`sftpc.room`), so a large write never piles up
 * here; the window opening again (SSH_EV_WRITABLE) and the wire draining
 * (the waiter's NET_WANT_WRITE) are what move them on.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "crypto.h"
#include "ssh.h"
#include "sftp.h"
#include "kits/ssh/sftp_client.h"
#include "sftpfs.h"

/* What may wait for the wire before the channel is given no more. */
#define PENDING_MOST   (512u * 1024u)
/* Bytes read off the wire at once. */
#define READ_CHUNK     65536u

enum {
    OP_LIST = 1, OP_STAT, OP_OPEN_READ, OP_READ, OP_WRITE, OP_REMOVE, OP_MKDIR,
    OP_RENAME, OP_ECHO, OP_HOME, OP_CLOSE,
};

/* An operation's steps. */
enum {
    S_OPEN = 1, S_READDIR, S_CLOSE, S_FSTAT, S_JOB, S_SIZE, S_ONE,
};

struct op {
    int      kind, step;
    void    *cookie;
    char    *path, *to;
    uint8_t  h[SFTPC_HANDLE_MAX];
    size_t   hn;
    uint32_t flags;
    uint64_t offset;
    const uint8_t *src;
    uint8_t *dst;
    size_t   n;
    int      folder, replace;
    int      err;
    char     says[160];
    uint64_t moved;
    struct sftpc_job job;
    /* A listing's names, or a stat's facts. */
    struct sftpfs_entry *e;
    unsigned count, room;
    uint32_t kind_of;
    uint64_t size, mtime;
};

/* A file open to be read. */
struct rhandle {
    int     used;
    uint8_t h[SFTPC_HANDLE_MAX];
    size_t  hn;
};

struct sftpfs {
    struct sftpfs_hooks hooks;
    struct sftpfs_wire  wire;
    struct drbg gen;

    struct ssh_conn c;
    struct sftpc    sc;
    uint8_t *buf;                   /* SFTPC_BUF_MIN, the client's replies */
    int      chan;                  /* the sftp channel, or -1 */
    int      sc_on;                 /* sftpc_init has run */

    int      phase, ending;
    char     why[160];
    int      probe;
    int      has_expect;
    uint8_t  expect[32];
    int      proved;
    uint8_t  key[32];
    char     home[SFTPC_PATH_MAX + 1];
    uint64_t received;

    /* Out: the wire's, and the channel's. */
    uint8_t *pend;
    size_t   pend_n, pend_cap;
    uint8_t *q;
    size_t   q_n, q_cap;
    int      lost;                  /* a queue that could not grow: the end */
    int      in_pump;

    struct rhandle *rh;
    int      rh_room;
};

static const char *const ERROR_TEXT[] = {
    [0] = "done",
    [1] = "past the end",
    [2] = "no such file",
    [3] = "the server does not allow it",
    [4] = "the server could not do it",
    [5] = "the server could not read the request",
    [6] = "the server does not do that",
    [7] = "the connection has ended",
    [8] = "the server's answer made no sense",
    [9] = "too many requests at once",
    [10] = "a name or a size too long to send",
    [11] = "not signed in yet",
};

const char *sftpfs_error_text(int err)
{
    int i = -err;

    if (i < 0 || i >= (int)(sizeof ERROR_TEXT / sizeof ERROR_TEXT[0]) || !ERROR_TEXT[i]) {
        return "something went wrong";
    }

    return ERROR_TEXT[i];
}

void sftpfs_fingerprint(const uint8_t key[32], char out[52])
{
    ssh_fingerprint_text(key, out);
}

static void end(struct sftpfs *fs, int why_kind, const char *why)
{
    if (fs->phase == SFTPFS_ENDED) {
        return;
    }

    fs->phase = SFTPFS_ENDED;
    fs->ending = why_kind;
    snprintf(fs->why, sizeof fs->why, "%s", why != NULL ? why : "it ended");

    if (fs->sc_on) {
        sftpc_end(&fs->sc, fs->why);
    }
}

/*------------------------------------------------------------------------
 * The way out.
 *----------------------------------------------------------------------*/

/* What waits for the wire, as much as it takes now. */
static void wire_flush(struct sftpfs *fs)
{
    size_t at = 0;

    while (at < fs->pend_n) {
        long took = fs->wire.write(fs->wire.ctx, fs->pend + at, fs->pend_n - at);

        if (took <= 0) {
            break;
        }

        at += (size_t)took;
    }

    memmove(fs->pend, fs->pend + at, fs->pend_n - at);
    fs->pend_n -= at;
}

static bool keep(uint8_t **buf, size_t *n, size_t *cap, const uint8_t *bytes, size_t more)
{
    if (*cap - *n < more) {
        size_t grown = (*n + more) * 2;
        uint8_t *p = realloc(*buf, grown);

        if (p == NULL) {
            return false;
        }

        *buf = p;
        *cap = grown;
    }

    memcpy(*buf + *n, bytes, more);
    *n += more;
    return true;
}

/* The transport's bytes: to the wire now if nothing waits, else after. */
static void io_send(void *ctx, const uint8_t *bytes, size_t n)
{
    struct sftpfs *fs = ctx;

    if (fs->lost) {
        return;
    }

    if (fs->pend_n == 0) {
        long took = fs->wire.write(fs->wire.ctx, bytes, n);

        if (took > 0) {
            bytes += took;
            n -= (size_t)took;
        }
    }

    if (n != 0 && !keep(&fs->pend, &fs->pend_n, &fs->pend_cap, bytes, n)) {
        /* A hole in the stream would be read as other packets. */
        fs->lost = 1;
    }
}

static void io_random(void *ctx, void *out, size_t n)
{
    struct sftpfs *fs = ctx;

    drbg_generate(&fs->gen, out, n);
}

static int io_sign(void *ctx, const uint8_t *data, size_t n, uint8_t sig[64])
{
    (void)ctx; (void)data; (void)n; (void)sig;
    return -1;                      /* a client signs nothing in the exchange */
}

/* The server proved it holds `pub`: the one expected, or - with none
 * expected - taken and said. A key that differs ends it, and the caller
 * says so as that, never as "not answering". */
static int io_host_key(void *ctx, const uint8_t pub[32])
{
    struct sftpfs *fs = ctx;

    memcpy(fs->key, pub, 32);
    fs->proved = 1;

    if (fs->has_expect && memcmp(pub, fs->expect, 32) != 0) {
        char was[52], is[52], why[160];

        ssh_fingerprint_text(fs->expect, was);
        ssh_fingerprint_text(pub, is);
        snprintf(why, sizeof why, "its key is %s; this computer expected %s", is, was);
        end(fs, SFTPFS_CHANGED, why);
        return -1;
    }

    if (fs->phase == SFTPFS_STARTING) {
        fs->phase = SFTPFS_PROVED;
    }

    return 0;
}

static void io_closed(void *ctx, unsigned reason, const char *why)
{
    struct sftpfs *fs = ctx;

    (void)reason;
    end(fs, SFTPFS_GONE, why != NULL ? why : "it closed the connection");
}

/* The channel's: SFTP's bytes, through the window as far as it is open. */
static void q_flush(struct sftpfs *fs)
{
    size_t at = 0;

    if (fs->chan < 0) {
        return;
    }

    while (at < fs->q_n && fs->pend_n < PENDING_MOST) {
        long took = ssh_conn_write(&fs->c, (uint32_t)fs->chan, fs->q + at, fs->q_n - at, 0);

        if (took <= 0) {
            break;
        }

        at += (size_t)took;
    }

    memmove(fs->q, fs->q + at, fs->q_n - at);
    fs->q_n -= at;
}

static void sc_send(void *ctx, const uint8_t *bytes, size_t n)
{
    struct sftpfs *fs = ctx;

    if (fs->lost || fs->chan < 0) {
        return;
    }

    if (fs->q_n == 0 && fs->pend_n < PENDING_MOST) {
        long took = ssh_conn_write(&fs->c, (uint32_t)fs->chan, bytes, n, 0);

        if (took > 0) {
            bytes += took;
            n -= (size_t)took;
        }
    }

    if (n != 0 && !keep(&fs->q, &fs->q_n, &fs->q_cap, bytes, n)) {
        fs->lost = 1;
    }
}

static size_t sc_room(void *ctx)
{
    struct sftpfs *fs = ctx;

    if (fs->q_n != 0 || fs->pend_n >= PENDING_MOST || fs->chan < 0) {
        return 0;
    }

    return ssh_conn_room(&fs->c, (uint32_t)fs->chan);
}

/*------------------------------------------------------------------------
 * Operations.
 *----------------------------------------------------------------------*/

static struct op *op_new(int kind, void *cookie, const char *path)
{
    struct op *o = calloc(1, sizeof *o);

    if (o == NULL) {
        return NULL;
    }

    o->kind = kind;
    o->cookie = cookie;

    if (path != NULL && (o->path = strdup(path)) == NULL) {
        free(o);
        return NULL;
    }

    return o;
}

static void op_free(struct op *o)
{
    unsigned i;

    for (i = 0; i < o->count; i++) {
        free(o->e[i].name);
    }

    free(o->e);
    free(o->path);
    free(o->to);
    memset(o, 0, sizeof *o);
    free(o);
}

static uint32_t kind_of(const struct sftpc_attrs *a)
{
    if (!(a->flags & SFTPC_ATTR_PERMISSIONS)) {
        return SFTPFS_FILE;
    }

    switch (a->permissions & 0170000u) {
    case 0040000u: return SFTPFS_DIR;
    case 0100000u: return SFTPFS_FILE;
    default:       return SFTPFS_OTHER;
    }
}

static int by_name(const void *a, const void *b)
{
    return strcmp(((const struct sftpfs_entry *)a)->name,
                  ((const struct sftpfs_entry *)b)->name);
}

/* The answer, to the caller, and the operation let go of. */
static void finish(struct sftpfs *fs, struct op *o, int err)
{
    struct sftpfs_result r;

    memset(&r, 0, sizeof r);
    r.err = err;
    r.says = o->says[0] != '\0' ? o->says : NULL;
    r.n = o->moved;
    r.kind = o->kind_of;
    r.size = o->size;
    r.mtime = o->mtime;
    r.handle = -1;

    if (o->kind == OP_LIST && err == SFTPC_OK) {
        if (o->count > 1) {
            qsort(o->e, o->count, sizeof o->e[0], by_name);
        }

        r.entries = o->e;
        r.count = o->count;
    }

    if (o->kind == OP_OPEN_READ && err == SFTPC_OK) {
        int i;

        for (i = 0; i < fs->rh_room && fs->rh[i].used; i++) {
        }

        if (i == fs->rh_room) {
            int more = fs->rh_room == 0 ? 8 : fs->rh_room * 2;
            struct rhandle *grown = realloc(fs->rh, (size_t)more * sizeof *grown);

            if (grown == NULL) {
                (void)sftpc_close(&fs->sc, o->h, o->hn, NULL);
                r.err = SFTPC_BUSY;
                goto told;
            }

            memset(grown + fs->rh_room, 0, (size_t)(more - fs->rh_room) * sizeof *grown);
            fs->rh = grown;
            fs->rh_room = more;
        }

        fs->rh[i].used = 1;
        memcpy(fs->rh[i].h, o->h, o->hn);
        fs->rh[i].hn = o->hn;
        r.handle = i;
    }

told:
    if (o->kind != OP_HOME && o->kind != OP_CLOSE && fs->hooks.done != NULL) {
        fs->hooks.done(fs->hooks.ctx, o->cookie, &r);
    }

    op_free(o);
}

static void says_of(struct op *o, const struct sftpc_reply *r)
{
    if (r->msg != NULL && r->msg_n != 0 && o->says[0] == '\0') {
        size_t n = r->msg_n < sizeof o->says - 1 ? r->msg_n : sizeof o->says - 1;

        memcpy(o->says, r->msg, n);
        o->says[n] = '\0';
    }
}

/* A request made, or the operation answered now with why not. Returns
 * false when it was answered (and freed). */
static bool asked(struct sftpfs *fs, struct op *o, long id)
{
    if (id >= 0) {
        return true;
    }

    finish(fs, o, (int)id);
    return false;
}

/* A listing's next step: READDIR, or CLOSE once the names are in. */
static void list_next(struct sftpfs *fs, struct op *o)
{
    if (o->step == S_READDIR && o->err == 0) {
        (void)asked(fs, o, sftpc_readdir(&fs->sc, o->h, o->hn, o));
        return;
    }

    o->step = S_CLOSE;
    (void)asked(fs, o, sftpc_close(&fs->sc, o->h, o->hn, o));
}

static void list_names(struct op *o, const struct sftpc_reply *r)
{
    struct sftpc_names it = r->names;
    struct sftpc_entry e;

    while (sftpc_names_next(&it, &e)) {
        struct sftpfs_entry *at;

        if ((e.name_n == 1 && e.name[0] == '.')
            || (e.name_n == 2 && e.name[0] == '.' && e.name[1] == '.')
            || memchr(e.name, '/', e.name_n) != NULL
            || memchr(e.name, '\0', e.name_n) != NULL) {
            continue;               /* not a name a path can hold */
        }

        if (o->count == o->room) {
            unsigned more = o->room == 0 ? 64u : o->room * 2u;
            struct sftpfs_entry *grown = realloc(o->e, more * sizeof *grown);

            if (grown == NULL) {
                o->err = SFTPC_BUSY;
                return;
            }

            o->e = grown;
            o->room = more;
        }

        at = &o->e[o->count];
        at->name = malloc(e.name_n + 1);

        if (at->name == NULL) {
            o->err = SFTPC_BUSY;
            return;
        }

        memcpy(at->name, e.name, e.name_n);
        at->name[e.name_n] = '\0';
        at->kind = kind_of(&e.attrs);
        at->size = (e.attrs.flags & SFTPC_ATTR_SIZE) && at->kind != SFTPFS_DIR ? e.attrs.size : 0;
        at->mtime = (e.attrs.flags & SFTPC_ATTR_ACMODTIME) ? e.attrs.mtime : 0;
        o->count++;
    }
}

/* A write's next step after its bytes, or after a failure on the way:
 * the size set when it is to end there, then CLOSE. */
static void write_after(struct sftpfs *fs, struct op *o)
{
    if (o->step == S_JOB && o->err == 0 && (o->flags & SFTPFS_CUT)) {
        struct sftpc_attrs a;

        memset(&a, 0, sizeof a);
        a.flags = SFTPC_ATTR_SIZE;
        a.size = o->offset + o->n;
        o->step = S_SIZE;
        (void)asked(fs, o, sftpc_fsetstat(&fs->sc, o->h, o->hn, &a, o));
        return;
    }

    o->step = S_CLOSE;
    (void)asked(fs, o, sftpc_close(&fs->sc, o->h, o->hn, o));
}

static void home_known(struct sftpfs *fs, const struct sftpc_reply *r)
{
    struct sftpc_names it = r->names;
    struct sftpc_entry e;

    if (r->err == SFTPC_OK && sftpc_names_next(&it, &e) && e.name_n < sizeof fs->home
        && e.name_n > 0 && e.name[0] == '/') {
        memcpy(fs->home, e.name, e.name_n);
        fs->home[e.name_n] = '\0';
    } else {
        strcpy(fs->home, "/");
    }

    if (fs->phase != SFTPFS_ENDED) {
        fs->phase = SFTPFS_READY;
    }
}

static void sc_reply(void *ctx, const struct sftpc_reply *r)
{
    struct sftpfs *fs = ctx;
    struct op *o = r->tag;

    if (r->req == SFTP_VERSION) {
        /* Ready: where this account starts, and then READY. */
        struct op *h = op_new(OP_HOME, NULL, NULL);

        if (h == NULL || sftpc_realpath(&fs->sc, ".", 1, h) < 0) {
            free(h);
            strcpy(fs->home, "/");
            fs->phase = SFTPFS_READY;
        }

        return;
    }

    if (r->req == 0) {
        /* The conversation is over; every operation was answered first. */
        if (fs->phase != SFTPFS_ENDED) {
            end(fs, SFTPFS_GONE, r->msg != NULL ? r->msg : "the SFTP channel ended");
        }

        return;
    }

    if (o == NULL) {
        return;                     /* a CLOSE nobody waits for */
    }

    says_of(o, r);

    switch (o->kind) {
    case OP_HOME:
        home_known(fs, r);
        op_free(o);
        return;

    case OP_LIST:
        if (o->step == S_OPEN) {
            if (r->err != SFTPC_OK) {
                finish(fs, o, r->err);
                return;
            }

            memcpy(o->h, r->handle, r->handle_n);
            o->hn = r->handle_n;
            o->step = S_READDIR;
            list_next(fs, o);
            return;
        }

        if (o->step == S_READDIR) {
            if (r->err == SFTPC_OK) {
                list_names(o, r);
            } else if (r->err != SFTPC_EOF) {
                o->err = r->err;
            } else {
                o->step = S_CLOSE;
            }

            list_next(fs, o);
            return;
        }

        finish(fs, o, o->err);      /* CLOSE answered: what stopped it, if anything */
        return;

    case OP_STAT:
    case OP_ECHO:
        if (r->err == SFTPC_OK && o->kind == OP_STAT) {
            o->kind_of = kind_of(&r->attrs);
            o->size = (r->attrs.flags & SFTPC_ATTR_SIZE) ? r->attrs.size : 0;
            o->mtime = (r->attrs.flags & SFTPC_ATTR_ACMODTIME) ? r->attrs.mtime : 0;
        }

        finish(fs, o, r->err);
        return;

    case OP_OPEN_READ:
        if (o->step == S_OPEN) {
            if (r->err != SFTPC_OK) {
                finish(fs, o, r->err);
                return;
            }

            memcpy(o->h, r->handle, r->handle_n);
            o->hn = r->handle_n;
            o->step = S_FSTAT;

            if (sftpc_fstat(&fs->sc, o->h, o->hn, o) < 0) {
                (void)sftpc_close(&fs->sc, o->h, o->hn, NULL);
                finish(fs, o, SFTPC_ENDED);
            }

            return;
        }

        if (r->err != SFTPC_OK) {
            (void)sftpc_close(&fs->sc, o->h, o->hn, NULL);
            finish(fs, o, r->err);
            return;
        }

        o->kind_of = kind_of(&r->attrs);
        o->size = (r->attrs.flags & SFTPC_ATTR_SIZE) ? r->attrs.size : 0;
        o->mtime = (r->attrs.flags & SFTPC_ATTR_ACMODTIME) ? r->attrs.mtime : 0;

        if (o->kind_of == SFTPFS_DIR) {
            (void)sftpc_close(&fs->sc, o->h, o->hn, NULL);
            finish(fs, o, SFTPC_FAILED);
            return;
        }

        finish(fs, o, SFTPC_OK);
        return;

    case OP_READ:
        o->moved = r->data_n;
        finish(fs, o, r->err == SFTPC_EOF ? SFTPC_OK : r->err);
        return;

    case OP_WRITE:
        if (o->step == S_OPEN) {
            int e;

            if (r->err != SFTPC_OK) {
                finish(fs, o, r->err);
                return;
            }

            memcpy(o->h, r->handle, r->handle_n);
            o->hn = r->handle_n;
            o->step = S_JOB;

            if (o->n == 0) {
                write_after(fs, o);
                return;
            }

            e = sftpc_put(&fs->sc, &o->job, o->h, o->hn, o->offset, o->src, o->n, o);

            if (e != SFTPC_OK) {
                o->err = e;
                write_after(fs, o);
            }

            return;
        }

        if (o->step == S_JOB) {
            o->moved = r->data_n;

            if (r->err != SFTPC_OK) {
                o->err = r->err;
            }

            write_after(fs, o);
            return;
        }

        if (o->step == S_SIZE) {
            if (r->err != SFTPC_OK) {
                o->err = r->err;
            }

            write_after(fs, o);
            return;
        }

        /* CLOSE answered: a write is whole once the server has closed it. */
        finish(fs, o, o->err != 0 ? o->err : r->err);
        return;

    default:
        finish(fs, o, r->err);
        return;
    }
}

/*------------------------------------------------------------------------
 * The connection.
 *----------------------------------------------------------------------*/

static int conn_event(void *ctx, const struct ssh_event *ev)
{
    struct sftpfs *fs = ctx;

    switch (ev->type) {
    case SSH_EV_AUTH_OK:
        fs->chan = ssh_conn_open_subsystem(&fs->c, "sftp");

        if (fs->chan < 0) {
            end(fs, SFTPFS_NO_SFTP, "couldn't open a channel for SFTP");
        }

        return 0;

    case SSH_EV_AUTH_FAILED:
        end(fs, SFTPFS_REFUSED, "it refused the account: the name or the password is wrong");
        return 0;

    case SSH_EV_OPEN:
        if ((int)ev->chan == fs->chan && !fs->sc_on) {
            fs->sc_on = 1;
            sftpc_init(&fs->sc, fs->buf, SFTPC_BUF_MIN, sc_send, sc_room, sc_reply, fs);
        }

        return 0;

    case SSH_EV_DATA:
        if ((int)ev->chan == fs->chan && !ev->ext && fs->sc_on) {
            if (sftpc_input(&fs->sc, ev->data, ev->n) < 0 && fs->phase != SFTPFS_ENDED) {
                end(fs, SFTPFS_GONE, fs->sc.why != NULL ? fs->sc.why
                                                        : "its SFTP made no sense");
            }
        }

        return 0;

    case SSH_EV_WRITABLE:
        if ((int)ev->chan == fs->chan) {
            q_flush(fs);

            if (fs->sc_on) {
                sftpc_resume(&fs->sc);
            }
        }

        return 0;

    case SSH_EV_EXIT:
    case SSH_EV_CLOSE:
        if ((int)ev->chan == fs->chan) {
            if (fs->phase != SFTPFS_READY) {
                end(fs, SFTPFS_NO_SFTP, "it accepts this account but offers no "
                                        "SFTP");
            } else {
                end(fs, SFTPFS_GONE, "it closed the SFTP channel");
            }
        }

        return 0;

    default:
        return 0;                   /* a client is asked nothing else */
    }
}

struct sftpfs *sftpfs_new(const struct sftpfs_hooks *hooks, const struct sftpfs_wire *wire,
                          const uint8_t seed[32])
{
    struct sftpfs *fs = calloc(1, sizeof *fs);

    if (fs == NULL) {
        return NULL;
    }

    fs->buf = malloc(SFTPC_BUF_MIN);

    if (fs->buf == NULL) {
        free(fs);
        return NULL;
    }

    fs->hooks = *hooks;
    fs->wire = *wire;
    fs->chan = -1;
    drbg_seed(&fs->gen, seed);
    return fs;
}

void sftpfs_begin(struct sftpfs *fs, const char *user, const char *password, size_t password_n,
                  const uint8_t key_seed[32], const uint8_t expect[32], int probe)
{
    static const uint8_t none[32];
    struct ssh_io io = { fs, io_send, io_random, io_sign, io_host_key, NULL, io_closed };

    fs->probe = probe;

    if (expect != NULL) {
        memcpy(fs->expect, expect, 32);
        fs->has_expect = 1;
    }

    ssh_conn_init(&fs->c, SSH_CLIENT, &io, none, conn_event, fs);

    if (!probe) {
        if (key_seed != NULL) {
            uint8_t pub[32];

            ed25519_public(pub, key_seed);
            ssh_conn_auth_key(&fs->c, user, key_seed, pub);
            memset(pub, 0, sizeof pub);
        } else {
            ssh_conn_auth_password(&fs->c, user, (const uint8_t *)password, password_n);
        }
    }

    wire_flush(fs);
}

void sftpfs_pump(struct sftpfs *fs)
{
    static uint8_t chunk[READ_CHUNK];

    if (fs->in_pump) {
        return;
    }

    fs->in_pump = 1;
    wire_flush(fs);

    while (fs->phase != SFTPFS_ENDED && !fs->lost) {
        long got = fs->wire.read(fs->wire.ctx, chunk, sizeof chunk);

        if (got == 0) {
            break;
        }

        if (got < 0) {
            end(fs, SFTPFS_GONE, fs->received == 0 ? "nothing answered at that "
                                                     "address"
                                                   : "it closed the connection");
            break;
        }

        fs->received += (uint64_t)got;
        ssh_conn_input(&fs->c, chunk, (size_t)got);
        wire_flush(fs);

        /* A probe is over once the server has proved its key. */
        if (fs->probe && fs->proved && fs->phase != SFTPFS_ENDED) {
            fs->phase = SFTPFS_PROVED;
            break;
        }
    }

    if (fs->phase != SFTPFS_ENDED) {
        q_flush(fs);

        if (fs->sc_on) {
            sftpc_resume(&fs->sc);
        }

        wire_flush(fs);
    }

    if (fs->lost && fs->phase != SFTPFS_ENDED) {
        end(fs, SFTPFS_GONE, "no memory for the data to send");
    }

    fs->in_pump = 0;
}

int sftpfs_wants_out(const struct sftpfs *fs)
{
    return fs->pend_n != 0;
}

int sftpfs_phase(const struct sftpfs *fs)            { return fs->phase; }
int sftpfs_ending(const struct sftpfs *fs)           { return fs->ending; }
const char *sftpfs_why(const struct sftpfs *fs)      { return fs->why; }
const char *sftpfs_home(const struct sftpfs *fs)     { return fs->home; }
uint64_t sftpfs_received(const struct sftpfs *fs)    { return fs->received; }
uint64_t sftpfs_requests(const struct sftpfs *fs)    { return fs->sc_on ? fs->sc.next_id : 0; }

const uint8_t *sftpfs_host_key(const struct sftpfs *fs)
{
    return fs->proved ? fs->key : NULL;
}

uint32_t sftpfs_read_size(const struct sftpfs *fs)
{
    return fs->sc_on && fs->sc.io_read != 0 ? fs->sc.io_read : SFTPC_IO_DEFAULT;
}

void sftpfs_free(struct sftpfs *fs)
{
    if (fs == NULL) {
        return;
    }

    /* Nobody hears what was in flight: the caller fails its own. */
    fs->hooks.done = NULL;

    if (fs->phase != SFTPFS_ENDED) {
        ssh_disconnect(&fs->c.s, SSH_DISCONNECT_BY_APPLICATION, "disconnected");
        wire_flush(fs);
        end(fs, SFTPFS_LEFT, "disconnected");
    }

    /* `end` answered every request, which freed every operation but those
     * the answers do not reach: a CLOSE's op is freed when its tag comes
     * back, and an ended conversation answers every slot. */
    free(fs->rh);
    free(fs->pend);
    free(fs->q);
    memset(fs->buf, 0, SFTPC_BUF_MIN);
    free(fs->buf);
    memset(fs, 0, sizeof *fs);
    free(fs);
}

/*------------------------------------------------------------------------
 * The operations' doors.
 *----------------------------------------------------------------------*/

static int ready(const struct sftpfs *fs)
{
    if (fs->phase == SFTPFS_ENDED) {
        return SFTPC_ENDED;
    }

    return fs->phase == SFTPFS_READY ? SFTPC_OK : SFTPC_NOT_READY;
}

/* One request made for a new operation: 0, or the error with nothing left
 * behind. */
static int first(struct op *o, long id)
{
    if (id >= 0) {
        return SFTPC_OK;
    }

    op_free(o);
    return (int)id;
}

int sftpfs_list(struct sftpfs *fs, const char *path, void *cookie)
{
    struct op *o;
    int e = ready(fs);

    if (e) {
        return e;
    }

    if ((o = op_new(OP_LIST, cookie, path)) == NULL) {
        return SFTPC_BUSY;
    }

    o->step = S_OPEN;
    return first(o, sftpc_opendir(&fs->sc, o->path, strlen(o->path), o));
}

int sftpfs_stat(struct sftpfs *fs, const char *path, void *cookie)
{
    struct op *o;
    int e = ready(fs);

    if (e) {
        return e;
    }

    if ((o = op_new(OP_STAT, cookie, path)) == NULL) {
        return SFTPC_BUSY;
    }

    return first(o, sftpc_stat(&fs->sc, o->path, strlen(o->path), 0, o));
}

int sftpfs_open_read(struct sftpfs *fs, const char *path, void *cookie)
{
    struct op *o;
    int e = ready(fs);

    if (e) {
        return e;
    }

    if ((o = op_new(OP_OPEN_READ, cookie, path)) == NULL) {
        return SFTPC_BUSY;
    }

    o->step = S_OPEN;
    return first(o, sftpc_open(&fs->sc, o->path, strlen(o->path), SFTP_FXF_READ, NULL, o));
}

int sftpfs_read(struct sftpfs *fs, int handle, uint64_t offset, uint8_t *dst, size_t n,
                void *cookie)
{
    struct op *o;
    int e = ready(fs);

    if (e) {
        return e;
    }

    if (handle < 0 || handle >= fs->rh_room || !fs->rh[handle].used) {
        return SFTPC_FAILED;
    }

    if ((o = op_new(OP_READ, cookie, NULL)) == NULL) {
        return SFTPC_BUSY;
    }

    o->step = S_JOB;
    e = sftpc_fetch(&fs->sc, &o->job, fs->rh[handle].h, fs->rh[handle].hn, offset, dst, n, o);

    if (e != SFTPC_OK) {
        op_free(o);
    }

    return e;
}

void sftpfs_close(struct sftpfs *fs, int handle)
{
    if (handle < 0 || handle >= fs->rh_room || !fs->rh[handle].used) {
        return;
    }

    if (fs->phase == SFTPFS_READY) {
        (void)sftpc_close(&fs->sc, fs->rh[handle].h, fs->rh[handle].hn, NULL);
    }

    memset(&fs->rh[handle], 0, sizeof fs->rh[handle]);
}

int sftpfs_write(struct sftpfs *fs, const char *path, uint32_t flags, uint64_t offset,
                 const uint8_t *src, size_t n, void *cookie)
{
    struct op *o;
    uint32_t pflags = SFTP_FXF_WRITE;
    int e = ready(fs);

    if (e) {
        return e;
    }

    if ((o = op_new(OP_WRITE, cookie, path)) == NULL) {
        return SFTPC_BUSY;
    }

    if (flags & SFTPFS_CREATE) pflags |= SFTP_FXF_CREAT;
    if (flags & SFTPFS_TRUNC)  pflags |= SFTP_FXF_TRUNC;

    o->step = S_OPEN;
    o->flags = flags;
    o->offset = offset;
    o->src = src;
    o->n = n;
    return first(o, sftpc_open(&fs->sc, o->path, strlen(o->path), pflags, NULL, o));
}

int sftpfs_remove(struct sftpfs *fs, const char *path, int folder, void *cookie)
{
    struct op *o;
    int e = ready(fs);

    if (e) {
        return e;
    }

    if ((o = op_new(OP_REMOVE, cookie, path)) == NULL) {
        return SFTPC_BUSY;
    }

    o->folder = folder;
    return first(o, folder ? sftpc_rmdir(&fs->sc, o->path, strlen(o->path), o)
                           : sftpc_remove(&fs->sc, o->path, strlen(o->path), o));
}

int sftpfs_mkdir(struct sftpfs *fs, const char *path, void *cookie)
{
    struct op *o;
    int e = ready(fs);

    if (e) {
        return e;
    }

    if ((o = op_new(OP_MKDIR, cookie, path)) == NULL) {
        return SFTPC_BUSY;
    }

    return first(o, sftpc_mkdir(&fs->sc, o->path, strlen(o->path), NULL, o));
}

int sftpfs_rename(struct sftpfs *fs, const char *from, const char *to, int replace,
                  void *cookie)
{
    struct op *o;
    int e = ready(fs);

    if (e) {
        return e;
    }

    if ((o = op_new(OP_RENAME, cookie, from)) == NULL || (o->to = strdup(to)) == NULL) {
        if (o != NULL) {
            op_free(o);
        }

        return SFTPC_BUSY;
    }

    o->replace = replace && (fs->sc.ext & SFTPC_EXT_POSIX_RENAME) != 0;
    return first(o, sftpc_rename(&fs->sc, o->path, strlen(o->path), o->to, strlen(o->to),
                                 o->replace, o));
}

int sftpfs_echo(struct sftpfs *fs, void *cookie)
{
    struct op *o;
    int e = ready(fs);

    if (e) {
        return e;
    }

    if ((o = op_new(OP_ECHO, cookie, NULL)) == NULL) {
        return SFTPC_BUSY;
    }

    return first(o, sftpc_realpath(&fs->sc, ".", 1, o));
}

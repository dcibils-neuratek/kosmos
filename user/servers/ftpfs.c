/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * FTP and FTPS under `/Network`: the protocol half (`ftpfs.h`,
 * `docs/transfer.md` T7). One control connection, signed in once, and a
 * data connection opened for each listing and each file. Above that, the
 * operations a disk answers, each a short run of commands:
 *
 *   list        EPSV (or PASV), MLSD - or LIST, read as `ls -l` writes it,
 *               where a server has no MLSD - the names sorted once
 *   stat        MLST; or SIZE and MDTM, and CWD to tell a folder
 *   open_read   stat, and a handle kept that names the file and its size
 *   read        EPSV, REST when not from the start, RETR - and the stream
 *               kept open for the next read, if it starts where this ended
 *   write       EPSV, REST when not at the start, STOR (APPE where REST is
 *               refused), the bytes, the data connection ended
 *   remove      DELE, or RMD for a folder
 *   mkdir       MKD
 *   rename      RNFR, RNTO
 *   echo        NOOP
 *
 * **One at a time.** The control connection answers in order and does one
 * thing at a time, so operations wait in a queue and the first is the one
 * under way. A read's stream kept open between reads is ended - its data
 * connection let go of and the server's reply to it taken and passed over -
 * before anything else is asked.
 *
 * **The FTP Kit reads and writes the words** (`user/kits/ftp/`); the TLS
 * Kit's core makes both connections secure. Nothing here blocks: bytes go
 * out and come in through `ftpfs_net`, answered at once.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "bearssl.h"
#include "kits/ftp/ftp.h"
#include "kits/ssh/sftp_client.h"
#include "kits/tls/tls_core.h"
#include "ftpfs.h"

#define READ_CHUNK     16384u
#define LISTING_MOST   (32u << 20)  /* a folder's listing, at most */
#define COMMAND_MOST   (FTP_ARG_MAX + 16u)

enum {
    OP_LIST = 1, OP_STAT, OP_OPEN_READ, OP_READ, OP_WRITE, OP_REMOVE, OP_MKDIR,
    OP_RENAME, OP_ECHO,
};

/* An operation's steps: which reply is awaited. */
enum {
    S_NEW = 0, S_PASV, S_PASV_OLD, S_REST, S_XFER, S_MLST, S_SIZE, S_MDTM, S_CWD,
    S_ONE, S_RNFR, S_RNTO,
};

/* Signing in: which reply is awaited. */
enum {
    L_GREET = 1, L_AUTH, L_TLS, L_USER, L_PASS, L_PBSZ, L_PROT, L_TYPE, L_PWD, L_DONE,
};

struct op {
    struct op *next;
    int      kind, step, started;
    void    *cookie;
    char    *path, *to;
    int      handle, folder;
    uint64_t offset;
    uint8_t *dst;
    const uint8_t *src;
    size_t   n, moved;
    uint32_t flags;
    /* A transfer: its preliminary reply seen, its last one, the data over. */
    int      xfer_replied, xfer_done, data_ended, shut, use_list, append;
    int      err;
    char     says[160];
    /* A listing's bytes. */
    char    *buf;
    size_t   buf_n, buf_cap;
    /* A stat's answer. */
    uint32_t kind_of;
    uint64_t size, mtime;
};

struct fhandle {
    int      used;
    char    *path;
    uint64_t size;
};

struct ftpfs {
    struct sftpfs_hooks hooks;
    struct ftpfs_net    net;
    char     host[256];
    int      tls_mode;

    int      phase, ending;
    char     why[160];
    int      probe, has_expect, keyed, refused_tls;
    uint8_t  expect[32], key[32];
    char     user[128];
    char    *pass;
    size_t   pass_n;
    char     home[1024];
    int      login;

    struct ftp_reader rd;

    /* The control connection: TLS on it once begun, bytes the reader left
     * after `234` that are TLS's, and what waits to be sent. */
    struct tls_conn *ctl_tls;
    int      ctl_tls_on, ctl_secure, ctl_over;
    uint8_t  ctl_left[READ_CHUNK];
    size_t   ctl_left_at, ctl_left_n;
    uint8_t *cout;
    size_t   cout_n, cout_cap;

    /* The data connection. */
    struct tls_conn *data_tls;
    int      data_open, data_over, data_tls_on, data_secure, prot_p;

    /* What the server has shown it does not do. */
    int      no_epsv, no_mlsd, no_mlst, no_rest_stor;

    /* A RETR kept open between reads. */
    int      stream_open, stream_handle, stream_done;
    uint64_t stream_at;
    int      swallow;               /* replies to pass over: streams let go of */

    struct fhandle *fh;
    int      fh_room;

    struct op *ops;                 /* the first is the one under way */
    uint64_t received, requests;
    int      in_pump;
};

/*------------------------------------------------------------------------
 * Small things.
 *----------------------------------------------------------------------*/

static void copy_text(char *out, size_t room, const char *s, size_t n)
{
    if (room == 0) {
        return;
    }

    if (n >= room) {
        n = room - 1;
    }

    memcpy(out, s, n);
    out[n] = '\0';
}

/* The first line of a reply's text, for a person. */
static void first_line(char *out, size_t room, const char *text, size_t n)
{
    const char *nl = memchr(text, '\n', n);

    copy_text(out, room, text, nl != NULL ? (size_t)(nl - text) : n);
}

static void wipe(void *p, size_t n)
{
    volatile uint8_t *b = p;

    while (n-- > 0) {
        *b++ = 0;
    }
}

static char *dup_text(const char *s)
{
    size_t n = strlen(s);
    char *d = malloc(n + 1);

    if (d != NULL) {
        memcpy(d, s, n + 1);
    }

    return d;
}

static bool grow(uint8_t **buf, size_t *n, size_t *cap, const uint8_t *bytes, size_t more)
{
    if (*n + more > *cap) {
        size_t want = *cap ? *cap : 1024;
        uint8_t *bigger;

        while (want < *n + more) {
            want *= 2;
        }

        bigger = realloc(*buf, want);

        if (bigger == NULL) {
            return false;
        }

        *buf = bigger;
        *cap = want;
    }

    memcpy(*buf + *n, bytes, more);
    *n += more;
    return true;
}

static void end(struct ftpfs *fs, int kind, const char *why)
{
    if (fs->phase == SFTPFS_ENDED) {
        return;
    }

    fs->phase = SFTPFS_ENDED;
    fs->ending = kind;
    copy_text(fs->why, sizeof(fs->why), why, strlen(why));

    if (fs->pass != NULL) {
        wipe(fs->pass, fs->pass_n);
        free(fs->pass);
        fs->pass = NULL;
    }
}

void ftpfs_fingerprint(const uint8_t key[32], char out[52])
{
    static const char B64[] =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t i, o = 7;

    memcpy(out, "SHA256:", 7);

    for (i = 0; i < 32; i += 3) {
        uint32_t v = (uint32_t)key[i] << 16;

        if (i + 1 < 32) v |= (uint32_t)key[i + 1] << 8;
        if (i + 2 < 32) v |= key[i + 2];

        out[o++] = B64[(v >> 18) & 63];
        out[o++] = B64[(v >> 12) & 63];
        if (i + 1 < 32) out[o++] = B64[(v >> 6) & 63];
        if (i + 2 < 32) out[o++] = B64[v & 63];
    }

    out[o] = '\0';
}

/* The key a TLS connection's certificate carries, hashed: 1, or 0 when it
 * has shown none. RSA's modulus and exponent, or an EC point and curve. */
static int key_of(struct tls_conn *t, uint8_t out[32])
{
    const br_x509_pkey *pk = br_x509_decoder_get_pkey(&t->anyway.leaf);
    br_sha256_context c;
    uint8_t tag;

    if (pk == NULL) {
        return 0;
    }

    br_sha256_init(&c);

    if (pk->key_type == BR_KEYTYPE_RSA) {
        tag = 'R';
        br_sha256_update(&c, &tag, 1);
        br_sha256_update(&c, pk->key.rsa.n, pk->key.rsa.nlen);
        br_sha256_update(&c, pk->key.rsa.e, pk->key.rsa.elen);
    } else if (pk->key_type == BR_KEYTYPE_EC) {
        tag = 'E';
        br_sha256_update(&c, &tag, 1);
        tag = (uint8_t)pk->key.ec.curve;
        br_sha256_update(&c, &tag, 1);
        br_sha256_update(&c, pk->key.ec.q, pk->key.ec.qlen);
    } else {
        return 0;
    }

    br_sha256_out(&c, out);
    return 1;
}

/*------------------------------------------------------------------------
 * The two connections, under TLS or not.
 *----------------------------------------------------------------------*/

static size_t ctl_io_write(void *user, const unsigned char *p, size_t n)
{
    struct ftpfs *fs = user;
    long w = fs->net.write(fs->net.ctx, FTPFS_CONTROL, p, n);

    if (w < 0) {
        fs->ctl_over = 1;
        return 0;
    }

    return (size_t)w;
}

static size_t ctl_io_read(void *user, unsigned char *buf, size_t max)
{
    struct ftpfs *fs = user;
    long r;

    if (fs->ctl_left_n > 0) {
        size_t take = fs->ctl_left_n < max ? fs->ctl_left_n : max;

        memcpy(buf, fs->ctl_left + fs->ctl_left_at, take);
        fs->ctl_left_at += take;
        fs->ctl_left_n -= take;
        fs->received += take;
        return take;
    }

    r = fs->net.read(fs->net.ctx, FTPFS_CONTROL, buf, max);

    if (r < 0) {
        fs->ctl_over = 1;
        return 0;
    }

    fs->received += (uint64_t)r;
    return (size_t)r;
}

static size_t data_io_write(void *user, const unsigned char *p, size_t n)
{
    struct ftpfs *fs = user;
    long w = fs->net.write(fs->net.ctx, FTPFS_DATA, p, n);

    if (w < 0) {
        fs->data_over = 1;
        return 0;
    }

    return (size_t)w;
}

static size_t data_io_read(void *user, unsigned char *buf, size_t max)
{
    struct ftpfs *fs = user;
    long r = fs->net.read(fs->net.ctx, FTPFS_DATA, buf, max);

    if (r < 0) {
        fs->data_over = 1;
        return 0;
    }

    fs->received += (uint64_t)r;
    return (size_t)r;
}

/* TLS begun on a connection: 0, or -1 with the why said. */
static int tls_begin(struct ftpfs *fs, struct tls_conn **tp, int data)
{
    struct tls_io io = { fs, data ? data_io_write : ctl_io_write,
                         data ? data_io_read : ctl_io_read };
    const char *why = "couldn't start TLS";

    if (*tp == NULL) {
        *tp = calloc(1, sizeof(**tp));

        if (*tp == NULL) {
            end(fs, SFTPFS_GONE, "no memory for TLS");
            return -1;
        }
    } else {
        memset(*tp, 0, sizeof(**tp));
    }

    /* Checked against the image's authorities, and gone on with whatever
     * that says: the key is what is pinned (`ftpfs.h`). */
    if (tls_core_open(*tp, fs->host, NULL, NULL, 0, 1, io, &why) != 0) {
        char text[160];

        snprintf(text, sizeof(text), "couldn't start TLS: %s", why);
        end(fs, SFTPFS_GONE, text);
        return -1;
    }

    return 0;
}

static void data_close(struct ftpfs *fs)
{
    if (!fs->data_open) {
        return;
    }

    if (fs->data_tls_on) {
        tls_core_free(fs->data_tls);
        fs->data_tls_on = 0;
    }

    fs->net.close(fs->net.ctx);
    fs->data_open = 0;
    fs->data_over = 0;
    fs->data_secure = 0;
}

static int data_begin(struct ftpfs *fs, uint16_t port)
{
    data_close(fs);

    if (fs->net.open(fs->net.ctx, port) != 0) {
        return -1;
    }

    fs->data_open = 1;
    fs->data_over = 0;
    fs->data_secure = 0;

    if (fs->prot_p) {
        if (tls_begin(fs, &fs->data_tls, 1) != 0) {
            fs->net.close(fs->net.ctx);
            fs->data_open = 0;
            return -1;
        }

        fs->data_tls_on = 1;
    }

    return 0;
}

/* Whether TLS is up on the data connection: 1, 0 not yet, -1 failed - its
 * key held to the control connection's. */
static int data_secured(struct ftpfs *fs)
{
    uint8_t k[32];

    if (fs->data_secure) {
        return 1;
    }

    switch (tls_core_state(fs->data_tls, NULL, NULL, NULL)) {
    case TLS_OPEN:
        if (!key_of(fs->data_tls, k) || memcmp(k, fs->key, 32) != 0) {
            return -1;
        }

        fs->data_secure = 1;
        return 1;

    case TLS_CLOSED:
        return -1;

    default:
        return fs->data_over ? -1 : 0;
    }
}

/*
 * Bytes from the data connection: how many, 0 none yet, -1 when it is over
 * and nothing is left. Under TLS, the handshake first - and the key it
 * shows held to the control connection's.
 */
static long data_read(struct ftpfs *fs, uint8_t *dst, size_t n, struct op *o)
{
    if (!fs->data_open) {
        return -1;
    }

    if (!fs->prot_p) {
        long r = fs->net.read(fs->net.ctx, FTPFS_DATA, dst, n);

        if (r > 0) {
            fs->received += (uint64_t)r;
        }

        return r;
    }

    {
        const char *why = NULL;
        int state = tls_core_state(fs->data_tls, &why, NULL, NULL);
        size_t got;

        if (!fs->data_secure) {
            if (state == TLS_OPEN) {
                uint8_t k[32];

                if (!key_of(fs->data_tls, k) || memcmp(k, fs->key, 32) != 0) {
                    o->err = SFTPC_DENIED;
                    copy_text(o->says, sizeof(o->says), "the data connection showed "
                              "another key than the server's", 49);
                    return -1;
                }

                fs->data_secure = 1;
            } else if (state == TLS_CLOSED || fs->data_over) {
                if (o->err == 0) {
                    o->err = SFTPC_FAILED;
                    snprintf(o->says, sizeof(o->says), "TLS on the data connection "
                             "failed: %s", why != NULL ? why : "it closed");
                }
                return -1;
            } else {
                return 0;
            }
        }

        got = tls_core_read(fs->data_tls, dst, n);

        if (got > 0) {
            return (long)got;
        }

        state = tls_core_state(fs->data_tls, NULL, NULL, NULL);
        return (state == TLS_CLOSED || fs->data_over) ? -1 : 0;
    }
}

/* Bytes to the data connection: how many it took. */
static long data_write(struct ftpfs *fs, const uint8_t *src, size_t n)
{
    if (!fs->prot_p) {
        long w = fs->net.write(fs->net.ctx, FTPFS_DATA, src, n);

        return w < 0 ? -1 : w;
    }

    switch (data_secured(fs)) {
    case 1:  break;
    case 0:  return 0;
    default: return -1;
    }

    {
        size_t took = tls_core_write(fs->data_tls, src, n);

        if (took > 0) {
            tls_core_flush(fs->data_tls);
        }

        return fs->data_over ? -1 : (long)took;
    }
}

/* The data connection ended from this side: under TLS a close_notify first,
 * the FIN once every record has gone. True once it has. */
static bool data_shut(struct ftpfs *fs)
{
    if (fs->prot_p) {
        unsigned state;

        if (data_secured(fs) != 1) {
            return false;
        }

        tls_core_flush(fs->data_tls);
        state = br_ssl_engine_current_state(&fs->data_tls->sc.eng);

        if ((state & BR_SSL_CLOSED) == 0) {
            br_ssl_engine_close(&fs->data_tls->sc.eng);
            (void)tls_core_state(fs->data_tls, NULL, NULL, NULL);
            state = br_ssl_engine_current_state(&fs->data_tls->sc.eng);
        }

        if (state & BR_SSL_SENDREC) {
            return false;
        }
    }

    fs->net.shutdown(fs->net.ctx);
    return true;
}

/*------------------------------------------------------------------------
 * Commands out.
 *----------------------------------------------------------------------*/

static int cmd(struct ftpfs *fs, const char *verb, const char *arg)
{
    char line[COMMAND_MOST];
    long n = ftp_command(line, sizeof(line), verb, arg);

    if (n < 0) {
        return SFTPC_TOO_LONG;
    }

    if (!grow(&fs->cout, &fs->cout_n, &fs->cout_cap, (const uint8_t *)line, (size_t)n)) {
        end(fs, SFTPFS_GONE, "no memory for a command");
        return SFTPC_ENDED;
    }

    wipe(line, (size_t)n);
    fs->requests++;
    return SFTPC_OK;
}

static void ctl_flush(struct ftpfs *fs)
{
    size_t took;

    if (fs->cout_n == 0 || fs->phase == SFTPFS_ENDED) {
        return;
    }

    if (fs->ctl_tls_on) {
        if (!fs->ctl_secure) {
            return;                 /* nothing in the clear once TLS is asked for */
        }

        took = tls_core_write(fs->ctl_tls, fs->cout, fs->cout_n);
        tls_core_flush(fs->ctl_tls);
    } else {
        long w = fs->net.write(fs->net.ctx, FTPFS_CONTROL, fs->cout, fs->cout_n);

        if (w < 0) {
            fs->ctl_over = 1;
            return;
        }

        took = (size_t)w;
    }

    if (took > 0) {
        wipe(fs->cout, took);
        memmove(fs->cout, fs->cout + took, fs->cout_n - took);
        fs->cout_n -= took;
    }
}

/*------------------------------------------------------------------------
 * Signing in.
 *----------------------------------------------------------------------*/

/* The server has shown who it is - its key, or that it speaks in the
 * clear. A probe stops here; otherwise USER. */
static void proved(struct ftpfs *fs)
{
    if (fs->phase == SFTPFS_STARTING) {
        fs->phase = SFTPFS_PROVED;
    }

    if (fs->probe) {
        return;                     /* the caller reads PROVED and lets go */
    }

    fs->login = L_USER;
    (void)cmd(fs, "USER", fs->user);
}

/* TLS up on the control connection: the key read, held to the expected. */
static void ctl_secured(struct ftpfs *fs)
{
    char text[160], seen[52];

    fs->ctl_secure = 1;

    if (!key_of(fs->ctl_tls, fs->key)) {
        end(fs, SFTPFS_GONE, "Kosmos can't read the key in the server's "
                             "certificate");
        return;
    }

    fs->keyed = 1;

    if (fs->has_expect && memcmp(fs->expect, fs->key, 32) != 0) {
        ftpfs_fingerprint(fs->key, seen);
        snprintf(text, sizeof(text), "its certificate's key is now %s; this "
                                     "computer knew another", seen);
        end(fs, SFTPFS_CHANGED, text);
        return;
    }

    /* Explicit: proved now. Implicit: once its greeting has come too. */
    if (fs->login == L_TLS) {
        proved(fs);
    }
}

static void signed_in(struct ftpfs *fs)
{
    if (fs->pass != NULL) {
        wipe(fs->pass, fs->pass_n);
        free(fs->pass);
        fs->pass = NULL;
    }

    if (fs->ctl_secure) {
        fs->login = L_PBSZ;
        (void)cmd(fs, "PBSZ", "0");
    } else {
        fs->login = L_TYPE;
        (void)cmd(fs, "TYPE", "I");
    }
}

static void login_reply(struct ftpfs *fs, int code, const char *text, size_t n)
{
    char line[160], why[200];

    first_line(line, sizeof(line), text, n);

    switch (fs->login) {
    case L_GREET:
        if (ftp_class(code) == 1) {
            return;                 /* 120: ready in a moment */
        }

        if (code != 220) {
            snprintf(why, sizeof(why), "it refused to talk: %d %s", code, line);
            end(fs, SFTPFS_GONE, why);
            return;
        }

        if (fs->tls_mode == FTPFS_TLS_IMPLICIT) {
            proved(fs);             /* read through TLS: its key is known */
            return;
        }

        fs->login = L_AUTH;
        (void)cmd(fs, "AUTH", "TLS");
        return;

    case L_AUTH:
        if (code == 234) {
            fs->login = L_TLS;

            if (tls_begin(fs, &fs->ctl_tls, 0) == 0) {
                fs->ctl_tls_on = 1;
            }
            return;
        }

        if (fs->tls_mode == FTPFS_TLS_EXPLICIT) {
            snprintf(why, sizeof(why), "it offers no TLS (%d %s), and ftps:// "
                                       "needs it", code, line);
            end(fs, SFTPFS_REFUSED, why);
            return;
        }

        /* ftp://: in the clear, which the probe has said. */
        fs->refused_tls = 1;
        proved(fs);
        return;

    case L_USER:
        if (code == 331 || code == 332) {
            const char *p = fs->pass != NULL ? fs->pass : "";
            char *with = NULL;

            if (code == 332) {
                end(fs, SFTPFS_REFUSED, "it also wants an FTP account, which "
                                        "Kosmos doesn't send");
                return;
            }

            if (fs->pass_n == 0 && strcmp(fs->user, "anonymous") == 0) {
                p = "anonymous@";
            }

            fs->login = L_PASS;
            with = dup_text(p);

            if (with == NULL) {
                end(fs, SFTPFS_GONE, "no memory");
                return;
            }

            (void)cmd(fs, "PASS", with);
            wipe(with, strlen(with));
            free(with);
            return;
        }

        if (code == 230) {
            signed_in(fs);
            return;
        }

        snprintf(why, sizeof(why), "%d %s", code, line);
        end(fs, ftp_class(code) == 5 ? SFTPFS_REFUSED : SFTPFS_GONE, why);
        return;

    case L_PASS:
        if (code == 230 || code == 202) {
            signed_in(fs);
            return;
        }

        snprintf(why, sizeof(why), "%d %s", code, line);
        end(fs, ftp_class(code) == 5 ? SFTPFS_REFUSED : SFTPFS_GONE, why);
        return;

    case L_PBSZ:
        /* Whatever it says to PBSZ, PROT P is what matters. */
        fs->login = L_PROT;
        (void)cmd(fs, "PROT", "P");
        return;

    case L_PROT:
        if (ftp_class(code) != 2) {
            snprintf(why, sizeof(why), "it refused to encrypt the files: %d %s",
                     code, line);
            end(fs, SFTPFS_REFUSED, why);
            return;
        }

        fs->prot_p = 1;
        fs->login = L_TYPE;
        (void)cmd(fs, "TYPE", "I");
        return;

    case L_TYPE:
        if (ftp_class(code) != 2) {
            snprintf(why, sizeof(why), "it refused to send files unchanged: %d "
                                       "%s",
                     code, line);
            end(fs, SFTPFS_GONE, why);
            return;
        }

        fs->login = L_PWD;
        (void)cmd(fs, "PWD", NULL);
        return;

    case L_PWD:
        if (code != 257 || ftp_parse_pwd(text, n, fs->home, sizeof(fs->home)) != FTP_OK
            || fs->home[0] != '/') {
            copy_text(fs->home, sizeof(fs->home), "/", 1);
        }

        fs->login = L_DONE;
        fs->phase = SFTPFS_READY;
        return;

    default:
        return;
    }
}

/*------------------------------------------------------------------------
 * Operations.
 *----------------------------------------------------------------------*/

static void op_free(struct op *o)
{
    free(o->path);
    free(o->to);
    free(o->buf);
    free(o);
}

/* What a refusal means, by its code and what was asked. */
static int err_of(int code, int kind)
{
    switch (code) {
    case 421: case 426:
        return SFTPC_ENDED;
    case 500: case 501: case 502: case 504:
        return SFTPC_UNSUPPORTED;
    case 530: case 532: case 553:
        return SFTPC_DENIED;
    case 550: case 450:
        return (kind == OP_WRITE || kind == OP_MKDIR) ? SFTPC_DENIED : SFTPC_NOT_FOUND;
    default:
        return SFTPC_FAILED;
    }
}

static int by_name(const void *a, const void *b)
{
    const struct sftpfs_entry *x = a, *y = b;

    return strcmp(x->name, y->name);
}

static uint32_t sftpfs_kind(uint32_t k)
{
    return k == FTP_KIND_FILE ? SFTPFS_FILE : k == FTP_KIND_DIR ? SFTPFS_DIR : SFTPFS_OTHER;
}

/* A listing's bytes read into names. */
static int list_names(struct ftpfs *fs, struct op *o, struct sftpfs_entry **out,
                      unsigned *count)
{
    struct sftpfs_entry *e = NULL;
    unsigned n = 0, room = 0;
    size_t at = 0;
    const char *line;
    size_t line_n;
    uint64_t now = fs->net.now != NULL ? fs->net.now(fs->net.ctx) : 0;

    while (ftp_next_line(o->buf, o->buf_n, &at, &line, &line_n, 1)) {
        struct ftp_fact f;
        int ok = o->use_list ? ftp_parse_list(line, line_n, now, &f)
                             : ftp_parse_mlsx(line, line_n, &f);

        if (ok != FTP_OK || f.kind == FTP_KIND_SKIP || f.name_n == 0
            || memchr(f.name, '/', f.name_n) != NULL || memchr(f.name, '\0', f.name_n)) {
            continue;
        }

        if (n == room) {
            unsigned want = room ? room * 2 : 32;
            struct sftpfs_entry *bigger = realloc(e, want * sizeof(*e));

            if (bigger == NULL) {
                break;
            }

            e = bigger;
            room = want;
        }

        e[n].name = malloc(f.name_n + 1);

        if (e[n].name == NULL) {
            break;
        }

        memcpy(e[n].name, f.name, f.name_n);
        e[n].name[f.name_n] = '\0';
        e[n].kind = sftpfs_kind(f.kind);
        e[n].size = f.kind == FTP_KIND_FILE ? f.size : 0;
        e[n].mtime = f.mtime;
        n++;
    }

    if (n > 1) {
        qsort(e, n, sizeof(*e), by_name);
    }

    *out = e;
    *count = n;
    return 0;
}

static int handle_new(struct ftpfs *fs, const char *path, uint64_t size)
{
    int i;

    for (i = 0; i < fs->fh_room; i++) {
        if (!fs->fh[i].used) {
            break;
        }
    }

    if (i == fs->fh_room) {
        int want = fs->fh_room ? fs->fh_room * 2 : 8;
        struct fhandle *bigger = realloc(fs->fh, (size_t)want * sizeof(*bigger));

        if (bigger == NULL) {
            return -1;
        }

        memset(bigger + fs->fh_room, 0, (size_t)(want - fs->fh_room) * sizeof(*bigger));
        fs->fh = bigger;
        fs->fh_room = want;
    }

    fs->fh[i].path = dup_text(path);

    if (fs->fh[i].path == NULL) {
        return -1;
    }

    fs->fh[i].used = 1;
    fs->fh[i].size = size;
    return i;
}

/* An operation answered, and taken off the queue. */
static void finish(struct ftpfs *fs, struct op *o, int err)
{
    struct sftpfs_result r;
    struct sftpfs_entry *e = NULL;
    unsigned count = 0, i;

    memset(&r, 0, sizeof(r));
    r.err = err != 0 ? err : o->err;
    r.says = o->says[0] != '\0' ? o->says : NULL;
    r.handle = -1;

    if (r.err == SFTPC_OK) {
        switch (o->kind) {
        case OP_LIST:
            list_names(fs, o, &e, &count);
            r.entries = e;
            r.count = count;
            break;

        case OP_STAT:
            r.kind = o->kind_of;
            r.size = o->size;
            r.mtime = o->mtime;
            break;

        case OP_OPEN_READ:
            r.kind = o->kind_of;
            r.size = o->size;
            r.mtime = o->mtime;

            if (o->kind_of == SFTPFS_DIR) {
                r.err = SFTPC_FAILED;
                r.says = "that is a folder";
            } else {
                r.handle = handle_new(fs, o->path, o->size);

                if (r.handle < 0) {
                    r.err = SFTPC_BUSY;
                }
            }
            break;

        case OP_READ:
        case OP_WRITE:
            r.n = o->moved;
            break;

        default:
            break;
        }
    } else if (o->kind == OP_OPEN_READ || o->kind == OP_STAT) {
        r.kind = o->kind_of;
    }

    if (fs->ops == o) {
        fs->ops = o->next;
    }

    if (fs->hooks.done != NULL) {
        fs->hooks.done(fs->hooks.ctx, o->cookie, &r);
    }

    for (i = 0; i < count; i++) {
        free(e[i].name);
    }

    free(e);
    op_free(o);
}

/* A refusal: the operation answered with what the server said. */
static void refused(struct ftpfs *fs, struct op *o, int code, const char *text, size_t n)
{
    char line[150];

    first_line(line, sizeof(line), text, n);
    snprintf(o->says, sizeof(o->says), "%d %s", code, line);

    if (o->step == S_XFER || o->step == S_REST || o->step == S_PASV
        || o->step == S_PASV_OLD) {
        if (o->kind == OP_READ) {
            fs->stream_open = 0;
        }
        data_close(fs);
    }

    finish(fs, o, err_of(code, o->kind));
}

/* A RETR kept open, let go of: its data connection closed, and the reply
 * it still owes passed over when it comes. */
static void stream_end(struct ftpfs *fs)
{
    if (!fs->stream_open) {
        return;
    }

    data_close(fs);
    fs->stream_open = 0;

    if (!fs->stream_done) {
        fs->swallow++;
    }

    fs->stream_done = 0;
}

static void pasv(struct ftpfs *fs, struct op *o)
{
    if (fs->no_epsv) {
        o->step = S_PASV_OLD;
        (void)cmd(fs, "PASV", NULL);
    } else {
        o->step = S_PASV;
        (void)cmd(fs, "EPSV", NULL);
    }
}

/* The data connection is open: the transfer asked for. */
static void transfer(struct ftpfs *fs, struct op *o)
{
    char at[24];

    o->xfer_replied = o->xfer_done = o->data_ended = 0;

    switch (o->kind) {
    case OP_LIST:
        o->step = S_XFER;
        (void)cmd(fs, o->use_list ? "LIST" : "MLSD", o->path);
        return;

    case OP_READ:
        if (o->offset > 0 && o->step != S_REST) {
            snprintf(at, sizeof(at), "%llu", (unsigned long long)o->offset);
            o->step = S_REST;
            (void)cmd(fs, "REST", at);
            return;
        }

        o->step = S_XFER;
        fs->stream_done = 0;
        (void)cmd(fs, "RETR", o->path);
        return;

    case OP_WRITE:
        if (o->offset > 0 && o->step != S_REST && !fs->no_rest_stor) {
            snprintf(at, sizeof(at), "%llu", (unsigned long long)o->offset);
            o->step = S_REST;
            (void)cmd(fs, "REST", at);
            return;
        }

        if (o->offset > 0 && fs->no_rest_stor) {
            o->append = 1;
        }

        o->step = S_XFER;
        (void)cmd(fs, o->append ? "APPE" : "STOR", o->path);
        return;

    default:
        return;
    }
}

/* Where a stat goes when MLST is not to be had. */
static void stat_without_mlst(struct ftpfs *fs, struct op *o)
{
    o->step = S_SIZE;
    (void)cmd(fs, "SIZE", o->path);
}

static void start(struct ftpfs *fs, struct op *o)
{
    o->started = 1;

    switch (o->kind) {
    case OP_LIST:
    case OP_WRITE:
        pasv(fs, o);
        return;

    case OP_READ:
        if (fs->stream_open && fs->stream_handle == o->handle && fs->stream_at == o->offset) {
            o->step = S_XFER;       /* where the last read ended: go on */
            o->xfer_replied = 1;
            return;
        }

        stream_end(fs);
        pasv(fs, o);
        return;

    case OP_STAT:
    case OP_OPEN_READ:
        if (fs->no_mlst) {
            stat_without_mlst(fs, o);
        } else {
            o->step = S_MLST;
            (void)cmd(fs, "MLST", o->path);
        }
        return;

    case OP_REMOVE:
        o->step = S_ONE;
        (void)cmd(fs, o->folder ? "RMD" : "DELE", o->path);
        return;

    case OP_MKDIR:
        o->step = S_ONE;
        (void)cmd(fs, "MKD", o->path);
        return;

    case OP_RENAME:
        o->step = S_RNFR;
        (void)cmd(fs, "RNFR", o->path);
        return;

    case OP_ECHO:
        o->step = S_ONE;
        (void)cmd(fs, "NOOP", NULL);
        return;

    default:
        finish(fs, o, SFTPC_UNSUPPORTED);
        return;
    }
}

/* MLST's fact line, from among a reply's lines: 1 and the facts, or 0. */
static int mlst_facts(const char *text, size_t n, struct ftp_fact *f)
{
    size_t at = 0;
    const char *line;
    size_t line_n;

    while (ftp_next_line(text, n, &at, &line, &line_n, 1)) {
        if (line_n > 1 && line[0] == ' ' && ftp_parse_mlsx(line, line_n, f) == FTP_OK) {
            return 1;
        }
    }

    return 0;
}

static void op_reply(struct ftpfs *fs, struct op *o, int code, const char *text, size_t n)
{
    int cls = ftp_class(code);

    switch (o->step) {
    case S_PASV:
    case S_PASV_OLD: {
        uint16_t port = 0;
        uint8_t ignored[4];
        int ok;

        if (o->step == S_PASV && (code == 500 || code == 501 || code == 502 || code == 504)) {
            fs->no_epsv = 1;
            pasv(fs, o);
            return;
        }

        ok = o->step == S_PASV ? (code == 229 && ftp_parse_epsv(text, n, &port) == FTP_OK)
                               : (code == 227 && ftp_parse_pasv(text, n, ignored, &port)
                                  == FTP_OK);

        if (!ok) {
            refused(fs, o, code, text, n);
            return;
        }

        if (data_begin(fs, port) != 0) {
            snprintf(o->says, sizeof(o->says), "couldn't open a data connection "
                                               "to port %u", (unsigned)port);
            finish(fs, o, SFTPC_FAILED);
            return;
        }

        transfer(fs, o);
        return;
    }

    case S_REST:
        if (code == 350) {
            transfer(fs, o);
            return;
        }

        if (o->kind == OP_WRITE) {
            fs->no_rest_stor = 1;   /* APPE from here: the copy job's writes go on */
            o->step = S_NEW;
            transfer(fs, o);
            return;
        }

        refused(fs, o, code, text, n);
        return;

    case S_XFER:
        if (cls == 1) {
            o->xfer_replied = 1;
            return;
        }

        if (cls == 2) {
            o->xfer_done = 1;

            if (o->kind == OP_READ) {
                fs->stream_done = 1;
            }
            return;
        }

        /* A store at an offset refused after REST was taken: APPE, from here
         * on, which goes on from the file's end - where the copy job's next
         * piece starts. */
        if (o->kind == OP_WRITE && o->offset > 0 && !o->append
            && (code == 554 || code == 500 || code == 501 || code == 502 || code == 504)) {
            fs->no_rest_stor = 1;
            data_close(fs);
            o->append = 1;
            pasv(fs, o);
            return;
        }

        /* A listing refused as not understood: LIST, as `ls -l` writes it. */
        if (o->kind == OP_LIST && !o->use_list
            && (code == 500 || code == 501 || code == 502 || code == 504)) {
            fs->no_mlsd = 1;
            o->use_list = 1;
            data_close(fs);
            o->buf_n = 0;
            pasv(fs, o);
            return;
        }

        refused(fs, o, code, text, n);
        return;

    case S_MLST: {
        struct ftp_fact f;

        if (code == 250 && mlst_facts(text, n, &f) && f.kind != FTP_KIND_SKIP) {
            o->kind_of = sftpfs_kind(f.kind);
            o->size = f.kind == FTP_KIND_FILE ? f.size : 0;
            o->mtime = f.mtime;
            finish(fs, o, SFTPC_OK);
            return;
        }

        if (code == 250 || code == 500 || code == 501 || code == 502 || code == 504) {
            fs->no_mlst = 1;
            stat_without_mlst(fs, o);
            return;
        }

        refused(fs, o, code, text, n);
        return;
    }

    case S_SIZE:
        if (code == 213) {
            size_t i = 0;
            uint64_t v = 0;

            while (i < n && text[i] == ' ') i++;
            while (i < n && text[i] >= '0' && text[i] <= '9') {
                v = v * 10 + (uint64_t)(text[i] - '0');
                i++;
            }

            o->kind_of = SFTPFS_FILE;
            o->size = v;
            o->step = S_MDTM;
            (void)cmd(fs, "MDTM", o->path);
            return;
        }

        o->step = S_CWD;
        (void)cmd(fs, "CWD", o->path);
        return;

    case S_MDTM:
        if (code == 213) {
            size_t i = 0;

            while (i < n && text[i] == ' ') i++;
            (void)ftp_parse_time(text + i, n - i, &o->mtime);
        }

        finish(fs, o, SFTPC_OK);
        return;

    case S_CWD:
        if (cls == 2) {
            o->kind_of = SFTPFS_DIR;
            o->size = 0;
            finish(fs, o, SFTPC_OK);
            return;
        }

        refused(fs, o, code == 550 ? 550 : code, text, n);
        return;

    case S_ONE:
        if (cls == 2) {
            finish(fs, o, SFTPC_OK);
            return;
        }

        refused(fs, o, code, text, n);
        return;

    case S_RNFR:
        if (code == 350) {
            o->step = S_RNTO;
            (void)cmd(fs, "RNTO", o->to);
            return;
        }

        refused(fs, o, code, text, n);
        return;

    case S_RNTO:
        if (cls == 2) {
            finish(fs, o, SFTPC_OK);
            return;
        }

        refused(fs, o, code, text, n);
        return;

    default:
        return;
    }
}

static void on_reply(struct ftpfs *fs, int code, const char *text, size_t n)
{
    struct op *o = fs->ops;
    char why[200], line[160];

    if (code == 421) {
        first_line(line, sizeof(line), text, n);
        snprintf(why, sizeof(why), "it closed the connection: %s", line);
        end(fs, SFTPFS_GONE, why);
        return;
    }

    if (fs->login != L_DONE) {
        login_reply(fs, code, text, n);
        return;
    }

    if (fs->swallow > 0) {
        fs->swallow--;              /* a stream let go of, answered */
        return;
    }

    if (o == NULL || !o->started) {
        /* A kept stream's last reply, arriving while nothing is asked. */
        if (fs->stream_open && !fs->stream_done && ftp_class(code) != 1) {
            fs->stream_done = 1;
        }
        return;
    }

    op_reply(fs, o, code, text, n);
}

/*------------------------------------------------------------------------
 * The pump.
 *----------------------------------------------------------------------*/

/* What arrived on the control connection, read into replies and acted on. */
static bool ctl_read(struct ftpfs *fs)
{
    uint8_t buf[READ_CHUNK];
    bool moved = false;
    int rounds;

    for (rounds = 0; rounds < 8 && fs->phase != SFTPFS_ENDED; rounds++) {
        long got;
        size_t at = 0;

        if (fs->ctl_tls_on) {
            if (!fs->ctl_secure) {
                const char *why = NULL;
                int state = tls_core_state(fs->ctl_tls, &why, NULL, NULL);

                if (state == TLS_OPEN) {
                    ctl_secured(fs);
                    moved = true;
                    continue;
                }

                if (state == TLS_CLOSED || fs->ctl_over) {
                    char text[160];

                    snprintf(text, sizeof(text), "TLS failed: %s",
                             why != NULL ? why : "the server closed the connection");
                    end(fs, SFTPFS_GONE, text);
                }

                return moved;
            }

            got = (long)tls_core_read(fs->ctl_tls, buf, sizeof(buf));

            if (got == 0) {
                if (tls_core_state(fs->ctl_tls, NULL, NULL, NULL) == TLS_CLOSED
                    || fs->ctl_over) {
                    end(fs, SFTPFS_GONE, "the server closed the connection");
                }
                return moved;
            }
        } else {
            got = fs->net.read(fs->net.ctx, FTPFS_CONTROL, buf, sizeof(buf));

            if (got < 0) {
                end(fs, SFTPFS_GONE, "the server closed the connection");
                return moved;
            }

            if (got == 0) {
                return moved;
            }

            fs->received += (uint64_t)got;
        }

        moved = true;

        while (at < (size_t)got && fs->phase != SFTPFS_ENDED) {
            struct ftp_reply r;
            int have;
            long used = ftp_reader_feed(&fs->rd, buf + at, (size_t)got - at, &r, &have);

            if (used < 0) {
                end(fs, SFTPFS_GONE, "the server's answer made no sense");
                return moved;
            }

            at += (size_t)used;

            if (have) {
                int was_clear = !fs->ctl_tls_on;

                on_reply(fs, r.code, r.text, r.text_n);

                /* TLS begun by that reply: what follows it is TLS's. */
                if (was_clear && fs->ctl_tls_on && at < (size_t)got) {
                    size_t rest = (size_t)got - at;

                    memcpy(fs->ctl_left, buf + at, rest);
                    fs->ctl_left_at = 0;
                    fs->ctl_left_n = rest;
                    at = (size_t)got;
                }
            }
        }
    }

    return moved;
}

/* The operation under way's bytes moved on the data connection. */
static bool data_step(struct ftpfs *fs)
{
    struct op *o = fs->ops;
    bool moved = false;

    /* A handshake on the data connection goes on whatever is awaited: a
     * server sends 150 to a store only once it has finished its half. */
    if (fs->data_open && fs->data_tls_on && !fs->data_secure) {
        (void)tls_core_state(fs->data_tls, NULL, NULL, NULL);
    }

    if (o == NULL || !o->started || o->step != S_XFER || !fs->data_open) {
        return false;
    }

    if (o->kind == OP_LIST) {
        uint8_t buf[READ_CHUNK];

        while (!o->data_ended) {
            long got = data_read(fs, buf, sizeof(buf), o);

            if (got < 0) {
                o->data_ended = 1;
                moved = true;
                break;
            }

            if (got == 0) {
                break;
            }

            if (o->buf_n + (size_t)got > LISTING_MOST
                || !grow((uint8_t **)&o->buf, &o->buf_n, &o->buf_cap, buf, (size_t)got)) {
                o->err = SFTPC_TOO_LONG;
                o->data_ended = 1;
                break;
            }

            moved = true;
        }
    } else if (o->kind == OP_READ) {
        while (o->moved < o->n && !o->data_ended) {
            long got = data_read(fs, o->dst + o->moved, o->n - o->moved, o);

            if (got < 0) {
                o->data_ended = 1;
                moved = true;
                break;
            }

            if (got == 0) {
                break;
            }

            o->moved += (size_t)got;
            moved = true;
        }
    } else if (o->kind == OP_WRITE && o->xfer_replied) {
        while (o->moved < o->n) {
            long took = data_write(fs, o->src + o->moved, o->n - o->moved);

            if (took < 0) {
                o->err = SFTPC_ENDED;
                copy_text(o->says, sizeof(o->says), "the data connection closed", 26);
                o->moved = o->n;
                break;
            }

            if (took == 0) {
                break;
            }

            o->moved += (size_t)took;
            moved = true;
        }

        if (o->moved == o->n && !o->shut && data_shut(fs)) {
            o->shut = 1;
            moved = true;
        }
    }

    return moved;
}

/* Operations that have all they need, answered; the next one begun. */
static bool advance(struct ftpfs *fs)
{
    struct op *o = fs->ops;

    if (fs->phase != SFTPFS_READY || o == NULL) {
        return false;
    }

    if (!o->started) {
        if (o->kind != OP_READ) {
            stream_end(fs);
        }

        start(fs, o);
        return true;
    }

    if (o->step != S_XFER) {
        return false;
    }

    switch (o->kind) {
    case OP_LIST:
        if (o->err != 0 && o->data_ended) {
            data_close(fs);
            if (!o->xfer_done) fs->swallow++;
            finish(fs, o, o->err);
            return true;
        }

        if (o->xfer_done && o->data_ended) {
            data_close(fs);
            finish(fs, o, SFTPC_OK);
            return true;
        }
        break;

    case OP_READ:
        if (o->err != 0) {
            fs->stream_open = 0;
            data_close(fs);
            if (!fs->stream_done) fs->swallow++;
            finish(fs, o, o->err);
            return true;
        }

        if (o->moved == o->n) {
            /* Kept open for a next read that starts here. */
            fs->stream_open = 1;
            fs->stream_handle = o->handle;
            fs->stream_at = o->offset + o->n;
            finish(fs, o, SFTPC_OK);
            return true;
        }

        if (o->data_ended && fs->stream_done) {
            fs->stream_open = 0;
            data_close(fs);
            finish(fs, o, SFTPC_OK);
            return true;
        }
        break;

    case OP_WRITE:
        if (o->xfer_done && (o->shut || o->err != 0)) {
            data_close(fs);
            finish(fs, o, o->err);
            return true;
        }
        break;

    default:
        break;
    }

    return false;
}

void ftpfs_pump(struct ftpfs *fs)
{
    int round;

    if (fs == NULL || fs->in_pump || fs->phase == SFTPFS_ENDED) {
        return;
    }

    fs->in_pump = 1;

    for (round = 0; round < 32 && fs->phase != SFTPFS_ENDED; round++) {
        bool moved = false;

        ctl_flush(fs);
        moved |= ctl_read(fs);

        if (fs->phase == SFTPFS_ENDED) {
            break;
        }

        /* A probe that has its answer stops here. */
        if (fs->probe && fs->phase == SFTPFS_PROVED) {
            break;
        }

        moved |= data_step(fs);
        moved |= advance(fs);
        ctl_flush(fs);

        if (fs->ctl_over && fs->phase != SFTPFS_ENDED) {
            end(fs, SFTPFS_GONE, "the server closed the connection");
            break;
        }

        if (!moved) {
            break;
        }
    }

    fs->in_pump = 0;
}

/*------------------------------------------------------------------------
 * The door.
 *----------------------------------------------------------------------*/

struct ftpfs *ftpfs_new(const struct sftpfs_hooks *hooks, const struct ftpfs_net *net,
                        const char *host, int tls)
{
    struct ftpfs *fs = calloc(1, sizeof(*fs));

    if (fs == NULL) {
        return NULL;
    }

    fs->hooks = *hooks;
    fs->net = *net;
    fs->tls_mode = tls;
    copy_text(fs->host, sizeof(fs->host), host, strlen(host));
    ftp_reader_init(&fs->rd);
    return fs;
}

void ftpfs_begin(struct ftpfs *fs, const char *user, const char *password, size_t password_n,
                 const uint8_t expect[32], int probe)
{
    fs->probe = probe;
    fs->phase = SFTPFS_STARTING;
    fs->login = L_GREET;

    if (expect != NULL) {
        fs->has_expect = 1;
        memcpy(fs->expect, expect, 32);
    }

    if (!probe) {
        copy_text(fs->user, sizeof(fs->user), user != NULL ? user : "",
                  user != NULL ? strlen(user) : 0);
        fs->pass = malloc(password_n + 1);

        if (fs->pass == NULL) {
            end(fs, SFTPFS_GONE, "no memory");
            return;
        }

        memcpy(fs->pass, password, password_n);
        fs->pass[password_n] = '\0';
        fs->pass_n = password_n;

        if (memchr(fs->pass, '\r', password_n) || memchr(fs->pass, '\n', password_n)
            || strpbrk(fs->user, "\r\n") != NULL) {
            end(fs, SFTPFS_REFUSED, "the name or password contains a line break");
            return;
        }
    }

    /* Implicit: TLS from the first byte, the greeting read through it. */
    if (fs->tls_mode == FTPFS_TLS_IMPLICIT && tls_begin(fs, &fs->ctl_tls, 0) == 0) {
        fs->ctl_tls_on = 1;
    }
}

int ftpfs_wants_out(const struct ftpfs *fs)
{
    return fs->cout_n > 0;
}

int ftpfs_data_open(const struct ftpfs *fs)       { return fs->data_open; }

int ftpfs_data_wants_in(const struct ftpfs *fs)
{
    const struct op *o = fs->ops;

    if (!fs->data_open || fs->data_over) {
        return 0;
    }

    if (fs->data_tls_on && !fs->data_secure) {
        return 1;                   /* the handshake */
    }

    return o != NULL && o->started && o->step == S_XFER
           && ((o->kind == OP_LIST && !o->data_ended)
               || (o->kind == OP_READ && !o->data_ended && o->moved < o->n));
}

int ftpfs_data_wants_out(const struct ftpfs *fs)
{
    const struct op *o = fs->ops;

    return fs->data_open && o != NULL && o->kind == OP_WRITE && o->step == S_XFER
           && !o->shut;
}

int ftpfs_phase(const struct ftpfs *fs)            { return fs->phase; }
int ftpfs_ending(const struct ftpfs *fs)           { return fs->ending; }
const char *ftpfs_why(const struct ftpfs *fs)      { return fs->why; }
const char *ftpfs_home(const struct ftpfs *fs)     { return fs->home; }
uint64_t ftpfs_received(const struct ftpfs *fs)    { return fs->received; }
uint64_t ftpfs_requests(const struct ftpfs *fs)    { return fs->requests; }
int ftpfs_encrypted(const struct ftpfs *fs)        { return fs->ctl_secure; }
int ftpfs_refused_tls(const struct ftpfs *fs)      { return fs->refused_tls; }

const uint8_t *ftpfs_host_key(const struct ftpfs *fs)
{
    return fs->keyed ? fs->key : NULL;
}

void ftpfs_free(struct ftpfs *fs)
{
    struct op *o, *next;
    int i;

    if (fs == NULL) {
        return;
    }

    /* QUIT, if it can go now: a courtesy, nothing waits for its answer. */
    if (fs->phase == SFTPFS_READY && !fs->ctl_over) {
        fs->cout_n = 0;

        if (cmd(fs, "QUIT", NULL) == SFTPC_OK) {
            ctl_flush(fs);
        }
    }

    data_close(fs);

    if (fs->ctl_tls_on) {
        tls_core_free(fs->ctl_tls);
    }

    free(fs->ctl_tls);
    free(fs->data_tls);

    for (o = fs->ops; o != NULL; o = next) {
        next = o->next;
        op_free(o);
    }

    for (i = 0; i < fs->fh_room; i++) {
        free(fs->fh[i].path);
    }

    free(fs->fh);

    if (fs->pass != NULL) {
        wipe(fs->pass, fs->pass_n);
        free(fs->pass);
    }

    if (fs->cout != NULL) {
        wipe(fs->cout, fs->cout_cap);
        free(fs->cout);
    }

    wipe(fs, sizeof(*fs));
    free(fs);
}

/* An operation queued, to begin from the next pump. */
static struct op *queue(struct ftpfs *fs, int kind, void *cookie, const char *path, int *err)
{
    struct op *o, **link;

    if (fs->phase != SFTPFS_READY) {
        *err = fs->phase == SFTPFS_ENDED ? SFTPC_ENDED : SFTPC_NOT_READY;
        return NULL;
    }

    if (path != NULL && (strlen(path) > FTP_ARG_MAX || strpbrk(path, "\r\n") != NULL)) {
        *err = SFTPC_TOO_LONG;
        return NULL;
    }

    o = calloc(1, sizeof(*o));

    if (o == NULL) {
        *err = SFTPC_BUSY;
        return NULL;
    }

    o->kind = kind;
    o->cookie = cookie;
    o->handle = -1;

    if (path != NULL && (o->path = dup_text(path)) == NULL) {
        free(o);
        *err = SFTPC_BUSY;
        return NULL;
    }

    for (link = &fs->ops; *link != NULL; link = &(*link)->next) {
    }

    *link = o;
    *err = SFTPC_OK;
    return o;
}

int ftpfs_list(struct ftpfs *fs, const char *path, void *cookie)
{
    int err;

    (void)queue(fs, OP_LIST, cookie, path, &err);
    return err;
}

int ftpfs_stat(struct ftpfs *fs, const char *path, void *cookie)
{
    int err;

    (void)queue(fs, OP_STAT, cookie, path, &err);
    return err;
}

int ftpfs_open_read(struct ftpfs *fs, const char *path, void *cookie)
{
    int err;

    (void)queue(fs, OP_OPEN_READ, cookie, path, &err);
    return err;
}

int ftpfs_read(struct ftpfs *fs, int handle, uint64_t offset, uint8_t *dst, size_t n,
               void *cookie)
{
    struct op *o;
    int err;

    if (handle < 0 || handle >= fs->fh_room || !fs->fh[handle].used) {
        return SFTPC_FAILED;
    }

    o = queue(fs, OP_READ, cookie, fs->fh[handle].path, &err);

    if (o != NULL) {
        o->handle = handle;
        o->offset = offset;
        o->dst = dst;
        o->n = n;
    }

    return err;
}

void ftpfs_close(struct ftpfs *fs, int handle)
{
    struct op *o = fs->ops;

    if (handle < 0 || handle >= fs->fh_room || !fs->fh[handle].used) {
        return;
    }

    free(fs->fh[handle].path);
    fs->fh[handle].path = NULL;
    fs->fh[handle].used = 0;

    /* Its stream let go of now, unless a read of it is under way. */
    if (fs->stream_open && fs->stream_handle == handle) {
        if (o != NULL && o->started && o->kind == OP_READ && o->handle == handle) {
            fs->stream_handle = -1;
        } else {
            stream_end(fs);
        }
    }
}

int ftpfs_write(struct ftpfs *fs, const char *path, uint32_t flags, uint64_t offset,
                const uint8_t *src, size_t n, void *cookie)
{
    struct op *o;
    int err;

    /* A size set anywhere but nothing: FTP has no way to. */
    if (n == 0 && offset > 0) {
        return SFTPC_UNSUPPORTED;
    }

    o = queue(fs, OP_WRITE, cookie, path, &err);

    if (o != NULL) {
        o->flags = flags;
        o->offset = offset;
        o->src = src;
        o->n = n;
    }

    return err;
}

int ftpfs_remove(struct ftpfs *fs, const char *path, int folder, void *cookie)
{
    struct op *o;
    int err;

    o = queue(fs, OP_REMOVE, cookie, path, &err);

    if (o != NULL) {
        o->folder = folder;
    }

    return err;
}

int ftpfs_mkdir(struct ftpfs *fs, const char *path, void *cookie)
{
    int err;

    (void)queue(fs, OP_MKDIR, cookie, path, &err);
    return err;
}

int ftpfs_rename(struct ftpfs *fs, const char *from, const char *to, int replace,
                 void *cookie)
{
    struct op *o;
    int err;

    (void)replace;                  /* RNTO replaces where the server lets it */

    if (strlen(to) > FTP_ARG_MAX || strpbrk(to, "\r\n") != NULL) {
        return SFTPC_TOO_LONG;
    }

    o = queue(fs, OP_RENAME, cookie, from, &err);

    if (o != NULL && (o->to = dup_text(to)) == NULL) {
        struct op **link;

        for (link = &fs->ops; *link != NULL; link = &(*link)->next) {
            if (*link == o) {
                *link = o->next;
                break;
            }
        }

        op_free(o);
        return SFTPC_BUSY;
    }

    return err;
}

int ftpfs_echo(struct ftpfs *fs, void *cookie)
{
    int err;

    (void)queue(fs, OP_ECHO, cookie, NULL, &err);
    return err;
}

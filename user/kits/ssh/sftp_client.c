/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * SFTP's client half (`sftp_client.h`, `docs/transfer.md` T1): requests
 * built, replies read and matched to what they answer, and runs of a file
 * read or written with many requests in flight. No I/O and no allocation:
 * the bytes arrive through `sftpc_input`, leave through the caller's
 * `send`, and land in buffers the caller hands over.
 *
 * Every length the server sends is checked before it is used: a reply is
 * framed against the caller's buffer, a DATA reply against the READ it
 * answers, a NAME reply walked whole before its entries are handed out. A
 * reply that cannot be read ends the conversation, since the stream after
 * it cannot be trusted to be framed where it seems to be.
 */

#include <string.h>

#include "sftp_client.h"

static uint32_t rd32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

/* ---- requests, built ----------------------------------------------------- */

/* A packet's frame: its length put last, once known. */
static void begin(struct ssh_wr *w, uint8_t *out, size_t cap, uint8_t type, uint32_t id)
{
    ssh_wr_init(w, out, cap);
    ssh_put_u32(w, 0);
    ssh_put_u8(w, type);
    ssh_put_u32(w, id);
}

/* The packet's length is its bytes after the length field, plus `more`
 * that follow it from elsewhere (a WRITE's data). */
static size_t end_more(struct ssh_wr *w, size_t more)
{
    if (w->over || w->n - 4 + more > 0xffffffffu)
        return 0;
    uint32_t len = (uint32_t)(w->n - 4 + more);
    w->p[0] = (uint8_t)(len >> 24);
    w->p[1] = (uint8_t)(len >> 16);
    w->p[2] = (uint8_t)(len >> 8);
    w->p[3] = (uint8_t)len;
    return w->n;
}

static size_t end(struct ssh_wr *w)
{
    return end_more(w, 0);
}

static void put_attrs(struct ssh_wr *w, const struct sftpc_attrs *a)
{
    uint32_t flags = a ? a->flags & (SFTPC_ATTR_SIZE | SFTPC_ATTR_UIDGID |
                                     SFTPC_ATTR_PERMISSIONS | SFTPC_ATTR_ACMODTIME) : 0;
    ssh_put_u32(w, flags);
    if (flags & SFTPC_ATTR_SIZE)
        ssh_put_u64(w, a->size);
    if (flags & SFTPC_ATTR_UIDGID) {
        ssh_put_u32(w, a->uid);
        ssh_put_u32(w, a->gid);
    }
    if (flags & SFTPC_ATTR_PERMISSIONS)
        ssh_put_u32(w, a->permissions);
    if (flags & SFTPC_ATTR_ACMODTIME) {
        ssh_put_u32(w, a->atime);
        ssh_put_u32(w, a->mtime);
    }
}

size_t sftpc_req_init(uint8_t *out, size_t cap)
{
    struct ssh_wr w;
    begin(&w, out, cap, SFTP_INIT, 3);     /* the version, where an id would be */
    return end(&w);
}

size_t sftpc_req_path(uint8_t *out, size_t cap, uint8_t type, uint32_t id,
                      const char *path, size_t n)
{
    struct ssh_wr w;
    begin(&w, out, cap, type, id);
    ssh_put_str(&w, path, n);
    return end(&w);
}

size_t sftpc_req_handle(uint8_t *out, size_t cap, uint8_t type, uint32_t id,
                        const uint8_t *h, size_t hn)
{
    struct ssh_wr w;
    begin(&w, out, cap, type, id);
    ssh_put_str(&w, h, hn);
    return end(&w);
}

size_t sftpc_req_open(uint8_t *out, size_t cap, uint32_t id, const char *path, size_t n,
                      uint32_t pflags, const struct sftpc_attrs *a)
{
    struct ssh_wr w;
    begin(&w, out, cap, SFTP_OPEN, id);
    ssh_put_str(&w, path, n);
    ssh_put_u32(&w, pflags);
    put_attrs(&w, a);
    return end(&w);
}

size_t sftpc_req_path_attrs(uint8_t *out, size_t cap, uint8_t type, uint32_t id,
                            const char *path, size_t n, const struct sftpc_attrs *a)
{
    struct ssh_wr w;
    begin(&w, out, cap, type, id);
    ssh_put_str(&w, path, n);
    put_attrs(&w, a);
    return end(&w);
}

size_t sftpc_req_fsetstat(uint8_t *out, size_t cap, uint32_t id, const uint8_t *h, size_t hn,
                          const struct sftpc_attrs *a)
{
    struct ssh_wr w;
    begin(&w, out, cap, SFTP_FSETSTAT, id);
    ssh_put_str(&w, h, hn);
    put_attrs(&w, a);
    return end(&w);
}

size_t sftpc_req_read(uint8_t *out, size_t cap, uint32_t id, const uint8_t *h, size_t hn,
                      uint64_t offset, uint32_t len)
{
    struct ssh_wr w;
    begin(&w, out, cap, SFTP_READ, id);
    ssh_put_str(&w, h, hn);
    ssh_put_u64(&w, offset);
    ssh_put_u32(&w, len);
    return end(&w);
}

size_t sftpc_req_write_head(uint8_t *out, size_t cap, uint32_t id, const uint8_t *h, size_t hn,
                            uint64_t offset, uint32_t n)
{
    struct ssh_wr w;
    begin(&w, out, cap, SFTP_WRITE, id);
    ssh_put_str(&w, h, hn);
    ssh_put_u64(&w, offset);
    ssh_put_u32(&w, n);                 /* the data string's length; its bytes follow */
    return end_more(&w, n);
}

size_t sftpc_req_rename(uint8_t *out, size_t cap, uint32_t id, int posix,
                        const char *from, size_t fn, const char *to, size_t tn)
{
    struct ssh_wr w;
    begin(&w, out, cap, posix ? SFTP_EXTENDED : SFTP_RENAME, id);
    if (posix)
        ssh_put_cstr(&w, "posix-rename@openssh.com");
    ssh_put_str(&w, from, fn);
    ssh_put_str(&w, to, tn);
    return end(&w);
}

size_t sftpc_req_extended(uint8_t *out, size_t cap, uint32_t id, const char *name)
{
    struct ssh_wr w;
    begin(&w, out, cap, SFTP_EXTENDED, id);
    ssh_put_cstr(&w, name);
    return end(&w);
}

/* ---- replies, read ------------------------------------------------------- */

int sftpc_get_attrs(struct ssh_rd *r, struct sftpc_attrs *a)
{
    size_t at = r->at;
    memset(a, 0, sizeof *a);
    if (ssh_get_u32(r, &a->flags))
        goto short_;
    /* Anything v3 does not define has a length nobody can know. */
    if (a->flags & ~(SFTPC_ATTR_SIZE | SFTPC_ATTR_UIDGID | SFTPC_ATTR_PERMISSIONS |
                     SFTPC_ATTR_ACMODTIME | SFTPC_ATTR_EXTENDED))
        goto short_;
    if ((a->flags & SFTPC_ATTR_SIZE) && ssh_get_u64(r, &a->size))
        goto short_;
    if ((a->flags & SFTPC_ATTR_UIDGID) && (ssh_get_u32(r, &a->uid) || ssh_get_u32(r, &a->gid)))
        goto short_;
    if ((a->flags & SFTPC_ATTR_PERMISSIONS) && ssh_get_u32(r, &a->permissions))
        goto short_;
    if ((a->flags & SFTPC_ATTR_ACMODTIME) && (ssh_get_u32(r, &a->atime) ||
                                              ssh_get_u32(r, &a->mtime)))
        goto short_;
    if (a->flags & SFTPC_ATTR_EXTENDED) {
        uint32_t count;
        if (ssh_get_u32(r, &count))
            goto short_;
        /* Each pair is at least eight bytes: a count past what is left
         * is refused before it is walked. */
        if (count > (r->n - r->at) / 8)
            goto short_;
        for (uint32_t i = 0; i < count; i++) {
            const uint8_t *s;
            uint32_t sn;
            if (ssh_get_str(r, &s, &sn) || ssh_get_str(r, &s, &sn))
                goto short_;
        }
        a->flags &= ~SFTPC_ATTR_EXTENDED;
    }
    return 0;
short_:
    r->at = at;
    return -1;
}

static int get_entry(struct ssh_rd *r, struct sftpc_entry *e)
{
    const uint8_t *a, *b;
    uint32_t an, bn;
    if (ssh_get_str(r, &a, &an) || ssh_get_str(r, &b, &bn) || sftpc_get_attrs(r, &e->attrs))
        return -1;
    e->name = (const char *)a;
    e->name_n = an;
    e->longname = (const char *)b;
    e->long_n = bn;
    return 0;
}

int sftpc_names_next(struct sftpc_names *it, struct sftpc_entry *e)
{
    if (!it->left || get_entry(&it->r, e))
        return 0;
    it->left--;
    return 1;
}

int sftpc_error(uint32_t code)
{
    switch (code) {
    case SFTP_OK:                return SFTPC_OK;
    case SFTP_EOF:               return SFTPC_EOF;
    case SFTP_NO_SUCH_FILE:      return SFTPC_NOT_FOUND;
    case SFTP_PERMISSION_DENIED: return SFTPC_DENIED;
    case SFTP_BAD_MESSAGE:       return SFTPC_BAD_MESSAGE;
    case SFTP_NO_CONNECTION:
    case SFTP_CONNECTION_LOST:   return SFTPC_ENDED;
    case SFTP_OP_UNSUPPORTED:    return SFTPC_UNSUPPORTED;
    default:                     return SFTPC_FAILED;
    }
}

const char *sftpc_error_text(int err)
{
    switch (err) {
    case SFTPC_OK:          return "done";
    case SFTPC_EOF:         return "the end of the file";
    case SFTPC_NOT_FOUND:   return "there is nothing by that name";
    case SFTPC_DENIED:      return "the server refused it to this account";
    case SFTPC_FAILED:      return "the server could not do it";
    case SFTPC_BAD_MESSAGE: return "the server could not read the request";
    case SFTPC_UNSUPPORTED: return "the server does not do that";
    case SFTPC_ENDED:       return "the connection has ended";
    case SFTPC_PROTOCOL:    return "the server answered something that cannot be read";
    case SFTPC_BUSY:        return "too many requests are waiting";
    case SFTPC_TOO_LONG:    return "too long to send";
    case SFTPC_NOT_READY:   return "the server has not answered yet";
    default:                return "an unknown error";
    }
}

/* ---- a conversation ------------------------------------------------------ */

/* The internal request for the limits: its slot's tag. */
static char LIMITS_TAG;

static void job_pump(struct sftpc *c, struct sftpc_job *j);
static void pump_jobs(struct sftpc *c);

static void say(struct sftpc *c, const struct sftpc_reply *r)
{
    if (c->reply)
        c->reply(c->ctx, r);
}

/* A free slot with a fresh id, or NULL. */
static struct sftpc_slot *take_slot(struct sftpc *c, uint8_t req, void *tag)
{
    struct sftpc_slot *s = NULL;
    if (c->busy >= SFTPC_SLOTS)
        return NULL;
    for (int i = 0; i < SFTPC_SLOTS; i++)
        if (!c->slot[i].used) {
            s = &c->slot[i];
            break;
        }
    if (!s)
        return NULL;
    /* An id still waiting for its answer is never given again. */
    for (;;) {
        uint32_t id = c->next_id++;
        int clash = 0;
        for (int i = 0; i < SFTPC_SLOTS; i++)
            if (c->slot[i].used && c->slot[i].id == id)
                clash = 1;
        if (!clash) {
            memset(s, 0, sizeof *s);
            s->used = 1;
            s->id = id;
            s->req = req;
            s->tag = tag;
            c->busy++;
            return s;
        }
    }
}

/* A slot answered: freed, and its bytes out of the budget. */
static struct sftpc_slot give_slot(struct sftpc *c, struct sftpc_slot *s)
{
    struct sftpc_slot copy = *s;
    s->used = 0;
    c->busy--;
    if (copy.req == SFTP_READ || copy.req == SFTP_WRITE)
        c->inflight -= copy.want;
    return copy;
}

static struct sftpc_slot *find_slot(struct sftpc *c, uint32_t id)
{
    for (int i = 0; i < SFTPC_SLOTS; i++)
        if (c->slot[i].used && c->slot[i].id == id)
            return &c->slot[i];
    return NULL;
}

/* Whether a job's run is over: nothing in flight and nothing left to ask. */
static int job_over(const struct sftpc_job *j)
{
    return j->inflight == 0 && (j->err || j->next >= (j->put ? j->n : j->end));
}

static void job_finish(struct sftpc *c, struct sftpc_job *j)
{
    struct sftpc_reply r;
    if (!j->active)
        return;
    j->active = 0;
    for (int i = 0; i < SFTPC_JOBS; i++)
        if (c->jobs[i] == j)
            c->jobs[i] = NULL;
    memset(&r, 0, sizeof r);
    r.req = j->put ? SFTP_WRITE : SFTP_READ;
    r.tag = j->tag;
    r.job = j;
    r.err = j->err;
    r.data_n = j->put ? j->moved : (j->err ? j->moved : j->end);
    say(c, &r);
}

/* The conversation is over: everything in flight answered, and the caller
 * told once, with `req` 0. */
static void end_with(struct sftpc *c, int err, const char *why)
{
    struct sftpc_reply r;
    if (c->state == SFTPC_S_ENDED)
        return;
    c->state = SFTPC_S_ENDED;
    c->why = why;
    for (int i = 0; i < SFTPC_SLOTS; i++) {
        if (!c->slot[i].used)
            continue;
        struct sftpc_slot s = give_slot(c, &c->slot[i]);
        if (s.tag == &LIMITS_TAG)
            continue;
        if (s.job) {
            s.job->inflight--;
            if (!s.job->err)
                s.job->err = SFTPC_ENDED;
            continue;
        }
        memset(&r, 0, sizeof r);
        r.req = s.req;
        r.id = s.id;
        r.tag = s.tag;
        r.err = SFTPC_ENDED;
        say(c, &r);
    }
    for (int i = 0; i < SFTPC_JOBS; i++) {
        struct sftpc_job *j = c->jobs[i];
        if (j) {
            if (!j->err)
                j->err = SFTPC_ENDED;
            j->inflight = 0;
            job_finish(c, j);
        }
    }
    memset(&r, 0, sizeof r);
    r.err = err;
    r.msg = why;
    r.msg_n = why ? strlen(why) : 0;
    say(c, &r);
}

void sftpc_end(struct sftpc *c, const char *why)
{
    end_with(c, SFTPC_ENDED, why ? why : "the channel closed");
}

static void protocol(struct sftpc *c, const char *why)
{
    end_with(c, SFTPC_PROTOCOL, why);
}

void sftpc_init(struct sftpc *c, uint8_t *buf, size_t cap,
                void (*send)(void *ctx, const uint8_t *bytes, size_t n),
                size_t (*room)(void *ctx),
                void (*reply)(void *ctx, const struct sftpc_reply *r), void *ctx)
{
    memset(c, 0, sizeof *c);
    c->send = send;
    c->room = room;
    c->reply = reply;
    c->ctx = ctx;
    c->buf = buf;
    c->cap = cap;
    c->next_id = 1;
    c->io_read = c->io_write = SFTPC_IO_DEFAULT;
    c->state = SFTPC_S_INIT;
    if (!buf || cap < SFTPC_BUF_MIN) {
        protocol(c, "no buffer for the server's replies");
        return;
    }
    size_t n = sftpc_req_init(c->out, sizeof c->out);
    c->send(c->ctx, c->out, n);
}

static void ready(struct sftpc *c)
{
    struct sftpc_reply r;
    uint64_t rd = SFTPC_IO_DEFAULT, wr = SFTPC_IO_DEFAULT;
    if (c->lim_read)
        rd = c->lim_read;
    if (c->lim_write)
        wr = c->lim_write;
    /* A whole packet, its header and a handle, inside what it says it takes. */
    if (c->lim_packet > 1024) {
        if (rd > c->lim_packet - 512)
            rd = c->lim_packet - 512;
        if (wr > c->lim_packet - 512)
            wr = c->lim_packet - 512;
    }
    c->io_read = (uint32_t)(rd < SFTPC_IO_MOST ? rd : SFTPC_IO_MOST);
    c->io_write = (uint32_t)(wr < SFTPC_IO_MOST ? wr : SFTPC_IO_MOST);
    c->state = SFTPC_S_READY;
    memset(&r, 0, sizeof r);
    r.req = SFTP_VERSION;
    say(c, &r);
}

/* VERSION: the version, and the extensions offered, name and data. */
static void got_version(struct sftpc *c, uint32_t version, const uint8_t *p, size_t n)
{
    struct ssh_rd r;
    if (c->state != SFTPC_S_INIT) {
        protocol(c, "a second VERSION");
        return;
    }
    if (version != 3) {
        protocol(c, "the server does not speak SFTP version 3");
        return;
    }
    c->version = version;
    ssh_rd_init(&r, p, n);
    while (r.at < r.n) {
        const uint8_t *name, *data;
        uint32_t nn, dn;
        if (ssh_get_str(&r, &name, &nn) || ssh_get_str(&r, &data, &dn)) {
            protocol(c, "a VERSION cut short");
            return;
        }
#define IS(s) (nn == sizeof(s) - 1 && memcmp(name, s, nn) == 0)
        if (IS("posix-rename@openssh.com"))
            c->ext |= SFTPC_EXT_POSIX_RENAME;
        else if (IS("limits@openssh.com"))
            c->ext |= SFTPC_EXT_LIMITS;
        else if (IS("fsync@openssh.com"))
            c->ext |= SFTPC_EXT_FSYNC;
        else if (IS("statvfs@openssh.com"))
            c->ext |= SFTPC_EXT_STATVFS;
        else if (IS("hardlink@openssh.com"))
            c->ext |= SFTPC_EXT_HARDLINK;
#undef IS
    }
    if (c->ext & SFTPC_EXT_LIMITS) {
        struct sftpc_slot *s = take_slot(c, SFTP_EXTENDED, &LIMITS_TAG);
        size_t len;
        if (!s) {
            ready(c);
            return;
        }
        len = sftpc_req_extended(c->out, sizeof c->out, s->id, "limits@openssh.com");
        c->state = SFTPC_S_LIMITS;
        c->send(c->ctx, c->out, len);
        return;
    }
    ready(c);
}

/* What a request is answered with when it succeeds. */
static uint8_t expected(uint8_t req)
{
    switch (req) {
    case SFTP_OPEN:
    case SFTP_OPENDIR:  return SFTP_HANDLE;
    case SFTP_READ:     return SFTP_DATA;
    case SFTP_READDIR:
    case SFTP_REALPATH:
    case SFTP_READLINK: return SFTP_NAME;
    case SFTP_STAT:
    case SFTP_LSTAT:
    case SFTP_FSTAT:    return SFTP_ATTRS;
    default:            return SFTP_STATUS;
    }
}

/* A job's request answered: what it moved counted, what is missing asked
 * again, and the job pumped on or finished. */
static void job_piece(struct sftpc *c, const struct sftpc_slot *s, int err, size_t got)
{
    struct sftpc_job *j = s->job;
    j->inflight--;
    if (!j->put) {
        if (err == SFTPC_EOF || (err == SFTPC_OK && got == 0)) {
            if (s->rel < j->end)
                j->end = (size_t)s->rel;
        } else if (err) {
            if (!j->err)
                j->err = err;
        } else {
            j->moved += got;
            if (got < s->want && !j->err && s->rel + got < j->end) {
                /* Answered short: the rest asked again at once, in the
                 * slot and the budget this answer has just given back. */
                struct sftpc_slot *t = take_slot(c, SFTP_READ, j->tag);
                uint32_t want = s->want - (uint32_t)got;
                if (!t) {
                    j->err = SFTPC_BUSY;
                } else {
                    size_t len;
                    t->job = j;
                    t->rel = s->rel + got;
                    t->want = want;
                    t->dst = j->buf + t->rel;
                    c->inflight += want;
                    j->inflight++;
                    len = sftpc_req_read(c->out, sizeof c->out, t->id, j->handle, j->handle_n,
                                         j->offset + t->rel, want);
                    c->send(c->ctx, c->out, len);
                }
            }
        }
    } else {
        if (err) {
            if (!j->err)
                j->err = err;
        } else {
            j->moved += s->want;
        }
    }
    if (job_over(j))
        job_finish(c, j);
}

/* One whole reply other than DATA, in c->buf: type, id, the rest. */
static void got_packet(struct sftpc *c, const uint8_t *p, size_t n)
{
    uint8_t type = p[0];
    uint32_t id = rd32(p + 1);
    struct ssh_rd r;
    struct sftpc_reply rp;

    if (type == SFTP_VERSION) {
        got_version(c, id, p + 5, n - 5);
        return;
    }
    if (c->state == SFTPC_S_INIT) {
        protocol(c, "a reply before VERSION");
        return;
    }
    struct sftpc_slot *at = find_slot(c, id);
    if (!at) {
        protocol(c, "an answer to nothing that was asked");
        return;
    }
    struct sftpc_slot s = give_slot(c, at);
    memset(&rp, 0, sizeof rp);
    rp.req = s.req;
    rp.id = id;
    rp.tag = s.tag;
    ssh_rd_init(&r, p + 5, n - 5);

    switch (type) {
    case SFTP_STATUS: {
        uint32_t code;
        const uint8_t *msg = NULL, *lang;
        uint32_t msg_n = 0, lang_n;
        if (ssh_get_u32(&r, &code)) {
            protocol(c, "a STATUS cut short");
            return;
        }
        /* The line and its language: draft-02 has both, and a server
         * older than it neither, so they are read when they are there. */
        if (r.at < r.n && (ssh_get_str(&r, &msg, &msg_n) || ssh_get_str(&r, &lang, &lang_n))) {
            protocol(c, "a STATUS cut short");
            return;
        }
        rp.err = sftpc_error(code);
        /* "OK" where something else was due says nothing usable. */
        if (rp.err == SFTPC_OK && expected(s.req) != SFTP_STATUS && s.tag != &LIMITS_TAG)
            rp.err = SFTPC_FAILED;
        rp.msg = (const char *)msg;
        rp.msg_n = msg_n;
        break;
    }
    case SFTP_HANDLE: {
        const uint8_t *h;
        uint32_t hn;
        if (expected(s.req) != SFTP_HANDLE || ssh_get_str(&r, &h, &hn) ||
            hn == 0 || hn > SFTPC_HANDLE_MAX) {
            protocol(c, "a HANDLE that cannot be used");
            return;
        }
        rp.handle = h;
        rp.handle_n = hn;
        break;
    }
    case SFTP_NAME: {
        uint32_t count;
        struct ssh_rd walk;
        struct sftpc_entry e;
        if (expected(s.req) != SFTP_NAME || ssh_get_u32(&r, &count) ||
            count > (r.n - r.at) / 12) {        /* two strings and flags each */
            protocol(c, "a NAME that cannot be read");
            return;
        }
        walk = r;
        for (uint32_t i = 0; i < count; i++)
            if (get_entry(&walk, &e)) {
                protocol(c, "a NAME cut short");
                return;
            }
        if (s.req == SFTP_REALPATH && count != 1) {
            protocol(c, "a REALPATH answered with other than one name");
            return;
        }
        rp.names.r = r;
        rp.names.left = count;
        rp.count = count;
        break;
    }
    case SFTP_ATTRS:
        if (expected(s.req) != SFTP_ATTRS || sftpc_get_attrs(&r, &rp.attrs)) {
            protocol(c, "an ATTRS that cannot be read");
            return;
        }
        break;
    case SFTP_EXTENDED_REPLY:
        if (s.tag != &LIMITS_TAG) {
            protocol(c, "an EXTENDED_REPLY to nothing that asked for one");
            return;
        }
        if (ssh_get_u64(&r, &c->lim_packet) || ssh_get_u64(&r, &c->lim_read) ||
            ssh_get_u64(&r, &c->lim_write) || ssh_get_u64(&r, &c->lim_handles)) {
            protocol(c, "limits@openssh.com cut short");
            return;
        }
        ready(c);
        return;
    default:
        protocol(c, "a reply of a kind SFTP v3 does not have");
        return;
    }

    if (s.tag == &LIMITS_TAG) {
        /* Refused: the defaults, which every server takes. */
        ready(c);
        return;
    }
    if (s.job) {
        job_piece(c, &s, rp.err, 0);
        pump_jobs(c);
        return;
    }
    say(c, &rp);
    pump_jobs(c);
}

/* A DATA reply's bytes have all landed. */
static void got_data(struct sftpc *c)
{
    struct sftpc_slot *at = find_slot(c, c->data.id);
    struct sftpc_slot s;
    struct sftpc_reply rp;
    if (!at)
        return;                         /* ended while it streamed */
    s = give_slot(c, at);
    if (s.job) {
        job_piece(c, &s, SFTPC_OK, c->data_got);
        pump_jobs(c);
        return;
    }
    memset(&rp, 0, sizeof rp);
    rp.req = SFTP_READ;
    rp.id = s.id;
    rp.tag = s.tag;
    rp.data_n = c->data_got;
    say(c, &rp);
    pump_jobs(c);
}

int sftpc_input(struct sftpc *c, const uint8_t *bytes, size_t n)
{
    while (n && c->state != SFTPC_S_ENDED) {
        if (c->in_body == 1) {
            /* A reply other than DATA, into the buffer. */
            size_t take = c->body_want - c->body_n;
            if (take > n)
                take = n;
            memcpy(c->buf + c->body_n, bytes, take);
            c->body_n += take;
            bytes += take;
            n -= take;
            if (c->body_n == c->body_want) {
                c->in_body = 0;
                c->head_n = 0;
                got_packet(c, c->buf, c->body_n);
            }
            continue;
        }
        if (c->in_body == 2) {
            /* DATA: straight to where its READ said, and nowhere else. */
            size_t take = c->data_left;
            if (take > n)
                take = n;
            memcpy(c->data.dst + c->data_got, bytes, take);
            c->data_got += (uint32_t)take;
            c->data_left -= (uint32_t)take;
            bytes += take;
            n -= take;
            if (!c->data_left) {
                c->in_body = 0;
                c->head_n = 0;
                got_data(c);
            }
            continue;
        }

        /* The header: length, type and id; and DATA's own length. */
        size_t want = c->head_n < 9 ? 9 : 13;
        size_t take = want - c->head_n;
        if (take > n)
            take = n;
        memcpy(c->head + c->head_n, bytes, take);
        c->head_n += take;
        bytes += take;
        n -= take;
        if (c->head_n < want)
            continue;
        uint32_t len = rd32(c->head);
        uint8_t type = c->head[4];
        if (len < 5) {
            protocol(c, "a reply shorter than its header");
            break;
        }
        if (type != SFTP_DATA) {
            if (len > c->cap) {
                protocol(c, "a reply larger than this client takes");
                break;
            }
            memcpy(c->buf, c->head + 4, 5);
            c->body_n = 5;
            c->body_want = len;
            c->in_body = 1;
            if (c->body_n == c->body_want) {
                c->in_body = 0;
                c->head_n = 0;
                got_packet(c, c->buf, c->body_n);
            }
            continue;
        }
        if (c->head_n < 13)
            continue;                   /* DATA's length is next */
        uint32_t id = rd32(c->head + 5), dn = rd32(c->head + 9);
        struct sftpc_slot *s = find_slot(c, id);
        if (!s || s->req != SFTP_READ) {
            protocol(c, "DATA for nothing that was read");
            break;
        }
        if (dn > s->want || len != 9u + dn) {
            protocol(c, "DATA longer than its READ asked");
            break;
        }
        c->data = *s;
        c->data_left = dn;
        c->data_got = 0;
        c->in_body = 2;
        if (!dn) {
            c->in_body = 0;
            c->head_n = 0;
            got_data(c);
        }
    }
    return c->state == SFTPC_S_ENDED ? -1 : 0;
}

/* ---- requests ------------------------------------------------------------ */

static int can_ask(const struct sftpc *c)
{
    if (c->state == SFTPC_S_ENDED)
        return SFTPC_ENDED;
    if (c->state != SFTPC_S_READY)
        return SFTPC_NOT_READY;
    return SFTPC_OK;
}

/* A request built into `out`, sent; its slot given back when it did not fit. */
static long ask(struct sftpc *c, struct sftpc_slot *s, size_t len)
{
    if (!len) {
        give_slot(c, s);
        return SFTPC_TOO_LONG;
    }
    c->send(c->ctx, c->out, len);
    return (long)s->id;
}

static long ask_path(struct sftpc *c, uint8_t type, const char *path, size_t n, void *tag)
{
    int e = can_ask(c);
    struct sftpc_slot *s;
    if (e)
        return e;
    if (n > SFTPC_PATH_MAX)
        return SFTPC_TOO_LONG;
    if (!(s = take_slot(c, type, tag)))
        return SFTPC_BUSY;
    return ask(c, s, sftpc_req_path(c->out, sizeof c->out, type, s->id, path, n));
}

static long ask_handle(struct sftpc *c, uint8_t type, const uint8_t *h, size_t hn, void *tag)
{
    int e = can_ask(c);
    struct sftpc_slot *s;
    if (e)
        return e;
    if (hn > SFTPC_HANDLE_MAX)
        return SFTPC_TOO_LONG;
    if (!(s = take_slot(c, type, tag)))
        return SFTPC_BUSY;
    return ask(c, s, sftpc_req_handle(c->out, sizeof c->out, type, s->id, h, hn));
}

static long ask_path_attrs(struct sftpc *c, uint8_t type, const char *path, size_t n,
                           const struct sftpc_attrs *a, void *tag)
{
    int e = can_ask(c);
    struct sftpc_slot *s;
    if (e)
        return e;
    if (n > SFTPC_PATH_MAX)
        return SFTPC_TOO_LONG;
    if (!(s = take_slot(c, type, tag)))
        return SFTPC_BUSY;
    return ask(c, s, sftpc_req_path_attrs(c->out, sizeof c->out, type, s->id, path, n, a));
}

long sftpc_open(struct sftpc *c, const char *path, size_t n, uint32_t pflags,
                const struct sftpc_attrs *a, void *tag)
{
    int e = can_ask(c);
    struct sftpc_slot *s;
    if (e)
        return e;
    if (n > SFTPC_PATH_MAX)
        return SFTPC_TOO_LONG;
    if (!(s = take_slot(c, SFTP_OPEN, tag)))
        return SFTPC_BUSY;
    return ask(c, s, sftpc_req_open(c->out, sizeof c->out, s->id, path, n, pflags, a));
}

long sftpc_close(struct sftpc *c, const uint8_t *h, size_t hn, void *tag)
{
    return ask_handle(c, SFTP_CLOSE, h, hn, tag);
}

long sftpc_opendir(struct sftpc *c, const char *path, size_t n, void *tag)
{
    return ask_path(c, SFTP_OPENDIR, path, n, tag);
}

long sftpc_readdir(struct sftpc *c, const uint8_t *h, size_t hn, void *tag)
{
    return ask_handle(c, SFTP_READDIR, h, hn, tag);
}

long sftpc_stat(struct sftpc *c, const char *path, size_t n, int lstat, void *tag)
{
    return ask_path(c, lstat ? SFTP_LSTAT : SFTP_STAT, path, n, tag);
}

long sftpc_fstat(struct sftpc *c, const uint8_t *h, size_t hn, void *tag)
{
    return ask_handle(c, SFTP_FSTAT, h, hn, tag);
}

long sftpc_setstat(struct sftpc *c, const char *path, size_t n, const struct sftpc_attrs *a,
                   void *tag)
{
    return ask_path_attrs(c, SFTP_SETSTAT, path, n, a, tag);
}

long sftpc_fsetstat(struct sftpc *c, const uint8_t *h, size_t hn, const struct sftpc_attrs *a,
                    void *tag)
{
    int e = can_ask(c);
    struct sftpc_slot *s;
    if (e)
        return e;
    if (hn > SFTPC_HANDLE_MAX)
        return SFTPC_TOO_LONG;
    if (!(s = take_slot(c, SFTP_FSETSTAT, tag)))
        return SFTPC_BUSY;
    return ask(c, s, sftpc_req_fsetstat(c->out, sizeof c->out, s->id, h, hn, a));
}

long sftpc_remove(struct sftpc *c, const char *path, size_t n, void *tag)
{
    return ask_path(c, SFTP_REMOVE, path, n, tag);
}

long sftpc_mkdir(struct sftpc *c, const char *path, size_t n, const struct sftpc_attrs *a,
                 void *tag)
{
    return ask_path_attrs(c, SFTP_MKDIR, path, n, a, tag);
}

long sftpc_rmdir(struct sftpc *c, const char *path, size_t n, void *tag)
{
    return ask_path(c, SFTP_RMDIR, path, n, tag);
}

long sftpc_realpath(struct sftpc *c, const char *path, size_t n, void *tag)
{
    return ask_path(c, SFTP_REALPATH, path, n, tag);
}

long sftpc_rename(struct sftpc *c, const char *from, size_t fn, const char *to, size_t tn,
                  int replace, void *tag)
{
    int e = can_ask(c);
    struct sftpc_slot *s;
    if (e)
        return e;
    if (replace && !(c->ext & SFTPC_EXT_POSIX_RENAME))
        return SFTPC_UNSUPPORTED;
    if (fn > SFTPC_PATH_MAX || tn > SFTPC_PATH_MAX)
        return SFTPC_TOO_LONG;
    if (!(s = take_slot(c, replace ? SFTP_EXTENDED : SFTP_RENAME, tag)))
        return SFTPC_BUSY;
    return ask(c, s, sftpc_req_rename(c->out, sizeof c->out, s->id, replace, from, fn, to, tn));
}

/* Room in the budget for `n` more bytes in flight: always for the first. */
static int budget(const struct sftpc *c, size_t n)
{
    return c->inflight == 0 || c->inflight + n <= SFTPC_INFLIGHT_BYTES;
}

long sftpc_read(struct sftpc *c, const uint8_t *h, size_t hn, uint64_t offset,
                uint8_t *dst, uint32_t len, void *tag)
{
    int e = can_ask(c);
    struct sftpc_slot *s;
    if (e)
        return e;
    if (hn > SFTPC_HANDLE_MAX || len > c->io_read)
        return SFTPC_TOO_LONG;
    if (!budget(c, len) || !(s = take_slot(c, SFTP_READ, tag)))
        return SFTPC_BUSY;
    s->dst = dst;
    s->want = len;
    c->inflight += len;
    return ask(c, s, sftpc_req_read(c->out, sizeof c->out, s->id, h, hn, offset, len));
}

long sftpc_write(struct sftpc *c, const uint8_t *h, size_t hn, uint64_t offset,
                 const uint8_t *src, uint32_t len, void *tag)
{
    int e = can_ask(c);
    struct sftpc_slot *s;
    size_t head;
    if (e)
        return e;
    if (hn > SFTPC_HANDLE_MAX || len > c->io_write)
        return SFTPC_TOO_LONG;
    if (!budget(c, len) || !(s = take_slot(c, SFTP_WRITE, tag)))
        return SFTPC_BUSY;
    s->want = len;
    c->inflight += len;
    head = sftpc_req_write_head(c->out, sizeof c->out, s->id, h, hn, offset, len);
    if (!head) {
        give_slot(c, s);
        return SFTPC_TOO_LONG;
    }
    c->send(c->ctx, c->out, head);
    if (len)
        c->send(c->ctx, src, len);
    return (long)s->id;
}

/* ---- jobs ---------------------------------------------------------------- */

/* As many of a job's requests in flight as the slots, the budget and the
 * channel's room allow. */
static void job_pump(struct sftpc *c, struct sftpc_job *j)
{
    while (c->state == SFTPC_S_READY && !j->err) {
        size_t limit = j->put ? j->n : j->end;
        if (j->next >= limit)
            break;
        size_t left = limit - j->next;
        uint32_t chunk = (uint32_t)(left < (j->put ? c->io_write : c->io_read)
                                    ? left : (j->put ? c->io_write : c->io_read));
        if (j->put && c->room) {
            /* As much as the channel takes now, so a window smaller than
             * one WRITE still moves; but not in slivers: below 8 KB (or
             * what is left), wait for sftpc_resume. */
            size_t head = 25 + j->handle_n, room = c->room(c->ctx);
            size_t least = chunk < 8192 ? chunk : 8192;
            if (room < head + least)
                break;
            if (room - head < chunk)
                chunk = (uint32_t)(room - head);
        }
        if (!budget(c, chunk) || c->busy >= SFTPC_SLOTS)
            break;
        struct sftpc_slot *s = take_slot(c, j->put ? SFTP_WRITE : SFTP_READ, j->tag);
        size_t len;
        s->job = j;
        s->rel = j->next;
        s->want = chunk;
        c->inflight += chunk;
        j->inflight++;
        j->next += chunk;
        if (j->put) {
            len = sftpc_req_write_head(c->out, sizeof c->out, s->id, j->handle, j->handle_n,
                                       j->offset + s->rel, chunk);
            c->send(c->ctx, c->out, len);
            c->send(c->ctx, j->buf + s->rel, chunk);
        } else {
            s->dst = j->buf + s->rel;
            len = sftpc_req_read(c->out, sizeof c->out, s->id, j->handle, j->handle_n,
                                 j->offset + s->rel, chunk);
            c->send(c->ctx, c->out, len);
        }
    }
}

static void pump_jobs(struct sftpc *c)
{
    for (int i = 0; i < SFTPC_JOBS && c->state == SFTPC_S_READY; i++) {
        struct sftpc_job *j = c->jobs[i];
        if (!j)
            continue;
        job_pump(c, j);
        if (job_over(j))
            job_finish(c, j);
    }
}

void sftpc_resume(struct sftpc *c)
{
    pump_jobs(c);
}

static int job_begin(struct sftpc *c, struct sftpc_job *j, const uint8_t *h, size_t hn,
                     uint64_t offset, uint8_t *buf, size_t n, void *tag, int put)
{
    int e = can_ask(c), at = -1;
    if (e)
        return e;
    if (!hn || hn > SFTPC_HANDLE_MAX)
        return SFTPC_TOO_LONG;
    for (int i = 0; i < SFTPC_JOBS && at < 0; i++)
        if (!c->jobs[i])
            at = i;
    if (at < 0)
        return SFTPC_BUSY;
    memset(j, 0, sizeof *j);
    memcpy(j->handle, h, hn);
    j->handle_n = hn;
    j->offset = offset;
    j->buf = buf;
    j->n = n;
    j->end = n;
    j->tag = tag;
    j->put = put;
    j->active = 1;
    c->jobs[at] = j;
    job_pump(c, j);
    if (job_over(j))
        job_finish(c, j);
    return SFTPC_OK;
}

int sftpc_fetch(struct sftpc *c, struct sftpc_job *j, const uint8_t *h, size_t hn,
                uint64_t offset, uint8_t *buf, size_t n, void *tag)
{
    return job_begin(c, j, h, hn, offset, buf, n, tag, 0);
}

int sftpc_put(struct sftpc *c, struct sftpc_job *j, const uint8_t *h, size_t hn,
              uint64_t offset, const uint8_t *buf, size_t n, void *tag)
{
    /* Only read from: the cast is the price of one struct for both ways. */
    return job_begin(c, j, h, hn, offset, (uint8_t *)(uintptr_t)buf, n, tag, 1);
}

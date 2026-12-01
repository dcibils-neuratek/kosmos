/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * SFTP version 3's packets (`sftp.h`, `docs/ssh.md` S5): framed out of a
 * channel's bytes, parsed, and replies built. What a request means is the
 * caller's.
 */

#include <string.h>

#include "sftp.h"

static uint32_t rd32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static void wr32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

struct rd {
    const uint8_t *p;
    size_t n, at;
    int bad;
};

static uint32_t get32(struct rd *r)
{
    if (r->n - r->at < 4) {
        r->bad = 1;
        return 0;
    }
    uint32_t v = rd32(r->p + r->at);
    r->at += 4;
    return v;
}

static uint64_t get64(struct rd *r)
{
    uint64_t hi = get32(r);
    return hi << 32 | get32(r);
}

static const uint8_t *getstr(struct rd *r, size_t *len)
{
    uint32_t n = get32(r);
    if (r->bad || r->n - r->at < n) {
        r->bad = 1;
        *len = 0;
        return NULL;
    }
    const uint8_t *s = r->p + r->at;
    r->at += n;
    *len = n;
    return s;
}

/* One packet - its type at 0, the rest after - parsed into `q`. */
static int parse(const uint8_t *p, size_t n, struct sftp_req *q)
{
    struct rd r = { p, n, 1, 0 };
    memset(q, 0, sizeof *q);
    q->type = p[0];
    if (q->type == SFTP_INIT) {
        q->id = get32(&r);              /* the version, where a request's id is */
        return r.bad ? -1 : 0;
    }
    q->id = get32(&r);
    if (r.bad)
        return -1;
    switch (q->type) {
    case SFTP_OPEN:
        q->path = (const char *)getstr(&r, &q->path_n);
        q->pflags = get32(&r);
        break;                          /* its ATTRS are not read */
    case SFTP_CLOSE:
    case SFTP_FSTAT:
    case SFTP_READDIR:
    case SFTP_FSETSTAT:
        q->handle = (const char *)getstr(&r, &q->handle_n);
        break;
    case SFTP_READ:
        q->handle = (const char *)getstr(&r, &q->handle_n);
        q->offset = get64(&r);
        q->len = get32(&r);
        break;
    case SFTP_WRITE:
        q->handle = (const char *)getstr(&r, &q->handle_n);
        q->offset = get64(&r);
        q->data = getstr(&r, &q->data_n);
        break;
    case SFTP_LSTAT:
    case SFTP_STAT:
    case SFTP_SETSTAT:
    case SFTP_OPENDIR:
    case SFTP_REMOVE:
    case SFTP_MKDIR:
    case SFTP_RMDIR:
    case SFTP_REALPATH:
    case SFTP_READLINK:
        q->path = (const char *)getstr(&r, &q->path_n);
        break;
    case SFTP_RENAME:
    case SFTP_SYMLINK:
        q->path = (const char *)getstr(&r, &q->path_n);
        q->path2 = (const char *)getstr(&r, &q->path2_n);
        break;
    default:
        break;                          /* the caller says it is not supported */
    }
    if (r.bad) {
        q->type = 0;                    /* answered BAD_MESSAGE, by its id */
    }
    return 0;
}

int sftp_take(struct sftp_in *in, const uint8_t *bytes, size_t n,
              void (*got)(void *ctx, const struct sftp_req *req), void *ctx)
{
    if (in->bad)
        return -1;
    while (n) {
        /* The length first, then as much of the packet as it says. */
        size_t want = in->n < 4 ? 4 : 4 + (size_t)rd32(in->buf);
        size_t take = want - in->n;
        if (take > n)
            take = n;
        memcpy(in->buf + in->n, bytes, take);
        in->n += take;
        bytes += take;
        n -= take;
        if (in->n == 4) {
            uint32_t len = rd32(in->buf);
            if (len < 1 || len > SFTP_PACKET_MAX) {
                in->bad = 1;
                return -1;
            }
        }
        if (in->n >= 4 && in->n == 4 + (size_t)rd32(in->buf)) {
            struct sftp_req q;
            if (parse(in->buf + 4, in->n - 4, &q) == 0)
                got(ctx, &q);
            in->n = 0;
        }
    }
    return 0;
}

/* A reply's frame: its length written last, once known. */
struct wr {
    uint8_t *p;
    size_t cap, n;
    int over;
};

static void put(struct wr *w, const void *s, size_t n)
{
    if (w->over || w->cap - w->n < n) {
        w->over = 1;
        return;
    }
    memcpy(w->p + w->n, s, n);
    w->n += n;
}

static void put32(struct wr *w, uint32_t v)
{
    uint8_t b[4];
    wr32(b, v);
    put(w, b, 4);
}

static void putstr(struct wr *w, const void *s, size_t n)
{
    put32(w, (uint32_t)n);
    put(w, s, n);
}

static void begin(struct wr *w, uint8_t *out, size_t cap, uint8_t type)
{
    w->p = out;
    w->cap = cap;
    w->n = 0;
    w->over = 0;
    put32(w, 0);
    put(w, &type, 1);
}

static size_t end(struct wr *w)
{
    if (w->over)
        return 0;
    wr32(w->p, (uint32_t)(w->n - 4));
    return w->n;
}

static void put_attrs(struct wr *w, const struct sftp_attrs *a)
{
    uint32_t flags = (a->has_size ? 1u : 0) | (a->permissions ? 4u : 0) | (a->has_time ? 8u : 0);
    put32(w, flags);
    if (a->has_size) {
        put32(w, (uint32_t)(a->size >> 32));
        put32(w, (uint32_t)a->size);
    }
    if (a->permissions)
        put32(w, a->permissions);
    if (a->has_time) {
        put32(w, a->mtime);             /* atime: the same */
        put32(w, a->mtime);
    }
}

size_t sftp_version(uint8_t *out, size_t cap)
{
    struct wr w;
    begin(&w, out, cap, SFTP_VERSION);
    put32(&w, 3);
    return end(&w);
}

size_t sftp_status(uint8_t *out, size_t cap, uint32_t id, uint32_t code, const char *why)
{
    struct wr w;
    begin(&w, out, cap, SFTP_STATUS);
    put32(&w, id);
    put32(&w, code);
    putstr(&w, why ? why : "", why ? strlen(why) : 0);
    putstr(&w, "en", 2);
    return end(&w);
}

size_t sftp_handle(uint8_t *out, size_t cap, uint32_t id, const char *h, size_t n)
{
    struct wr w;
    begin(&w, out, cap, SFTP_HANDLE);
    put32(&w, id);
    putstr(&w, h, n);
    return end(&w);
}

size_t sftp_data(uint8_t *out, size_t cap, uint32_t id, const uint8_t *data, size_t n)
{
    struct wr w;
    begin(&w, out, cap, SFTP_DATA);
    put32(&w, id);
    putstr(&w, data, n);
    return end(&w);
}

size_t sftp_attrs_reply(uint8_t *out, size_t cap, uint32_t id, const struct sftp_attrs *a)
{
    struct wr w;
    begin(&w, out, cap, SFTP_ATTRS);
    put32(&w, id);
    put_attrs(&w, a);
    return end(&w);
}

void sftp_name_begin(struct sftp_name *nm, uint8_t *out, size_t cap, uint32_t id)
{
    struct wr w;
    begin(&w, out, cap, SFTP_NAME);
    put32(&w, id);
    put32(&w, 0);                       /* the count, written at the end */
    nm->out = out;
    nm->cap = cap;
    nm->n = w.n;
    nm->count = 0;
    nm->over = w.over;
}

void sftp_name_add(struct sftp_name *nm, const char *name, size_t name_n,
                   const char *longname, size_t long_n, const struct sftp_attrs *a)
{
    struct wr w = { nm->out, nm->cap, nm->n, nm->over };
    putstr(&w, name, name_n);
    putstr(&w, longname, long_n);
    put_attrs(&w, a);
    nm->n = w.n;
    nm->over = w.over;
    nm->count++;
}

size_t sftp_name_end(struct sftp_name *nm)
{
    if (nm->over)
        return 0;
    wr32(nm->out, (uint32_t)(nm->n - 4));
    wr32(nm->out + 9, nm->count);       /* after length, type and id */
    return nm->n;
}

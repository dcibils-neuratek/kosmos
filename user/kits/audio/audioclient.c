/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * A sound stream, from C (`audioclient.h`). The wire is `audioproto.h`'s,
 * as `audio.lua` sends it: the client makes the ring and hands the server a
 * capability to it with `open`, and the server can reach that ring and
 * nothing else in this process.
 */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "kosmos.h"
#include "audioproto.h"
#include "audioclient.h"

static long audio = -1;

void audio_client_start(long audio_cap)
{
    audio = audio_cap;
}

long audio_client_cap(void)
{
    return audio;
}

void audio_format_of(struct audio_format *out)
{
    struct sysinfo info;

    memset(out, 0, sizeof *out);

    if (kosmos_sysinfo(&info) < 0) {
        return;
    }

    out->rate = info.audio_rate;
    out->channels = info.audio_channels;
    out->period = info.audio_period;
    out->periods = info.audio_periods;
}

static unsigned ring_pages(const struct audio_ring *r)
{
    return (AUDIO_RING_DATA + r->periods * r->period_bytes + 4095u) / 4096u;
}

struct audio_ring *audio_ring_create(unsigned period_bytes, unsigned periods, long *cap)
{
    struct audio_ring *r;
    long at;

    if (period_bytes == 0 || period_bytes > HAL_SND_PERIOD_BYTES_MAX) {
        *cap = SYS_ERR_NO_DEVICE;
        return NULL;
    }

    if (periods == 0 || periods > 64) {
        periods = AUDIO_RING_PERIODS;
    }

    *cap = kosmos_mem_create((AUDIO_RING_DATA + periods * period_bytes + 4095u) / 4096u);

    if (*cap < 0) {
        return NULL;
    }

    at = kosmos_mem_map(*cap);

    if (at < 0) {
        (void)kosmos_cap_drop(*cap);
        *cap = at;
        return NULL;
    }

    r = (struct audio_ring *)(uintptr_t)at;
    memset(r, 0, AUDIO_RING_DATA);
    r->periods = periods;
    r->period_bytes = period_bytes;
    r->write = 0;
    r->read = 0;

    /* Last, so that a server which maps this while it is being built cannot
     * mistake a half-made ring for one. */
    audio_ring_publish(r, 0);
    r->magic = AUDIO_RING_MAGIC;
    return r;
}

static long ask(struct audio_request *req, long pass, struct audio_reply *out)
{
    struct message msg, reply;
    long status;

    memset(&msg, 0, sizeof msg);
    memcpy(msg.data, req, sizeof *req);
    msg.length = sizeof *req;
    msg.cap_plus_one = pass >= 0 ? (uint32_t)(pass + 1) : 0u;

    status = kosmos_call(audio, &msg, &reply);

    if (status < 0) {
        return status;
    }

    memset(out, 0, sizeof *out);
    memcpy(out, reply.data, reply.length < sizeof *out ? reply.length : sizeof *out);
    return out->error;
}

/*--------------------------------------------------------- the tending */

/*
 * **Every stream this process opened, looked after** (`audioclient.h`).
 * A table of its own rather than pointers into the callers', so a caller's
 * `struct audio_stream` - or a Lua table - can go wherever it likes; the
 * number a stream has now is asked of it with `audio_stream_untend`, and
 * `audio_stream_set` reads it here.
 *
 * Eight a process at most, because the server holds eight in all
 * (`STREAM_MAX`): a ninth could not have been opened.
 *
 * The lock is a word and a yield. Held only to read or write an entry, and
 * never across a call to the server, which may be waiting for init to start
 * it again; `busy` marks the entry the tender is asking about, and `untend`
 * waits for it to be done before the ring may go.
 */
#define TENDED_MAX  AUDIO_LIST_MAX

struct tended {
    bool              used, busy;
    bool              closing;          /* untended while it was being asked about */
    long              cap;
    struct audio_ring *ring;
    uint32_t          id;
    uint32_t          rate, bits, channels;
    uint32_t          seen_read;        /* `read` at the last look */
    unsigned          still;            /* looks it has not moved, with periods waiting */
    char              name[AUDIO_NAME_MAX];
};

static struct tended tended[TENDED_MAX];
static int           tended_lock;
static int           tender_started;

static void lock(void)
{
    while (__atomic_exchange_n(&tended_lock, 1, __ATOMIC_ACQUIRE) != 0) {
        kosmos_yield();
    }
}

static void unlock(void)
{
    __atomic_store_n(&tended_lock, 0, __ATOMIC_RELEASE);
}

long audio_stream_open(struct audio_stream *out, const char *name, unsigned periods)
{
    return audio_stream_open_format(out, name, periods, 0, 0, 0);
}

long audio_stream_open_format(struct audio_stream *out, const char *name, unsigned periods,
                              unsigned rate, unsigned bits, unsigned channels)
{
    struct audio_request req;
    struct audio_reply rep;
    long r;

    memset(out, 0, sizeof *out);
    out->cap = -1;
    audio_format_of(&out->format);

    if (audio < 0 || out->format.period == 0) {
        return AUDIO_ERR_NO_DEVICE;
    }

    /* A format of its own: the period as long as the machine's, in this
     * stream's frames - the one sum, audioproto.h's. */
    if (rate != 0 || bits != 0 || channels != 0) {
        uint32_t mix_frames = out->format.period / (2u * (out->format.channels ? out->format.channels : 2u));

        if (!audio_format_valid(rate, bits, channels)) {
            return AUDIO_ERR_FORMAT;
        }

        out->format.period = audio_period_frames(mix_frames, out->format.rate, rate)
                             * channels * (bits / 8u);
        out->format.rate = rate;
        out->format.channels = channels;
    }

    out->ring = audio_ring_create(out->format.period, periods, &out->cap);

    if (out->ring == NULL) {
        return out->cap;
    }

    memset(&req, 0, sizeof req);
    req.op = AUDIO_OP_OPEN;
    req.gain = -1;
    req.balance = -101;
    req.muted = -1;
    req.master = -1;
    req.master_muted = -1;
    strncpy(req.name, name != NULL ? name : "sound", AUDIO_NAME_MAX - 1);
    req.rate = rate;
    req.bits = bits;
    req.channels = channels;

    r = ask(&req, out->cap, &rep);

    if (r != AUDIO_OK) {
        audio_stream_close(out);
        return r;
    }

    out->id = rep.stream;
    audio_stream_tend(out->cap, out->ring, out->id, req.name, rate, bits, channels);
    return 0;
}

void audio_stream_close(struct audio_stream *s)
{
    if (s->cap >= 0) {
        uint32_t now = audio_stream_untend(s->cap);

        if (now != 0) {
            s->id = now;
        }
    }

    if (s->id != 0 && audio >= 0) {
        struct audio_request req;
        struct audio_reply rep;

        memset(&req, 0, sizeof req);
        req.op = AUDIO_OP_CLOSE;
        req.stream = s->id;
        req.gain = -1;
        req.balance = -101;
        req.muted = -1;
        req.master = -1;
        req.master_muted = -1;
        (void)ask(&req, -1, &rep);
    }

    if (s->ring != NULL) {
        (void)kosmos_share_unmap((unsigned long)(uintptr_t)s->ring, ring_pages(s->ring));
    }

    if (s->cap >= 0) {
        (void)kosmos_cap_drop(s->cap);
    }

    memset(s, 0, sizeof *s);
    s->cap = -1;
}

long audio_stream_set(const struct audio_stream *s, int gain, int muted)
{
    struct audio_request req;
    struct audio_reply rep;

    uint32_t id = s->id;
    unsigned i;

    if (s->id == 0 || audio < 0) {
        return AUDIO_ERR_NO_STREAM;
    }

    /* The number it has now, which a server started again may have given
     * it anew. */
    lock();

    for (i = 0; i < TENDED_MAX; i++) {
        if (tended[i].used && !tended[i].closing && tended[i].cap == s->cap) {
            id = tended[i].id;
        }
    }

    unlock();

    memset(&req, 0, sizeof req);
    req.op = AUDIO_OP_SET;
    req.stream = id;
    req.gain = gain;
    req.balance = -101;
    req.muted = muted;
    req.master = -1;
    req.master_muted = -1;
    return ask(&req, -1, &rep);
}

static void request_blank(struct audio_request *req, uint32_t op, uint32_t stream)
{
    memset(req, 0, sizeof *req);
    req->op = op;
    req->stream = stream;
    req->gain = -1;
    req->balance = -101;
    req->muted = -1;
    req->master = -1;
    req->master_muted = -1;
}

/*
 * One ring that has stopped being taken: asked after, and opened again
 * under its number when the server does not know it. A server that does,
 * and is only behind, is left alone - asking costs it one message.
 */
static void ask_after(struct tended *t)
{
    struct audio_request req;
    struct audio_reply rep;
    long r;

    request_blank(&req, AUDIO_OP_SET, t->id);
    r = ask(&req, -1, &rep);

    if (r != AUDIO_ERR_NO_STREAM) {
        return;                         /* known, or no server to ask yet */
    }

    request_blank(&req, AUDIO_OP_OPEN, t->id);
    memcpy(req.name, t->name, AUDIO_NAME_MAX);
    req.rate = t->rate;
    req.bits = t->bits;
    req.channels = t->channels;

    if (ask(&req, t->cap, &rep) == AUDIO_OK && rep.stream != 0) {
        t->id = rep.stream;
        t->still = 0;
    }
}

static void tender(unsigned long arg)
{
    struct sysinfo info;
    unsigned long tick_hz = 250;

    (void)arg;

    if (kosmos_sysinfo(&info) == 0 && info.tick_hz > 0) {
        tick_hz = info.tick_hz;
    }

    for (;;) {
        unsigned i;

        kosmos_sleep(tick_hz / 4 ? tick_hz / 4 : 1);

        for (i = 0; i < TENDED_MAX; i++) {
            struct tended *t = &tended[i];
            bool stalled = false;

            lock();

            if (t->used && !t->busy && !t->closing) {
                uint32_t read = audio_ring_acquire(&t->ring->read);

                if (read != t->seen_read || t->ring->write == read) {
                    t->seen_read = read;
                    t->still = 0;
                } else if (++t->still >= 2) {
                    t->busy = true;
                    stalled = true;
                }
            }

            unlock();

            if (stalled) {
                ask_after(t);

                lock();
                t->still = 0;
                t->busy = false;

                if (t->closing) {
                    memset(t, 0, sizeof *t);
                }

                unlock();
            }
        }
    }
}

void audio_stream_tend(long cap, struct audio_ring *ring, uint32_t id, const char *name,
                       uint32_t rate, uint32_t bits, uint32_t channels)
{
    unsigned i;
    bool start = false;

    if (audio < 0 || cap < 0 || ring == NULL || id == 0) {
        return;
    }

    lock();

    for (i = 0; i < TENDED_MAX; i++) {
        if (!tended[i].used) {
            struct tended *t = &tended[i];

            memset(t, 0, sizeof *t);
            t->used = true;
            t->cap = cap;
            t->ring = ring;
            t->id = id;
            t->rate = rate;
            t->bits = bits;
            t->channels = channels;
            t->seen_read = ring->read;
            strncpy(t->name, name != NULL ? name : "sound", AUDIO_NAME_MAX - 1);
            break;
        }
    }

    if (i < TENDED_MAX && !tender_started) {
        tender_started = 1;
        start = true;
    }

    unlock();

    if (start && kosmos_thread_start(tender, 0) < 0) {
        tender_started = 0;             /* no thread: untended, as before */
    }
}

/*
 * Never waits for the tender: it may be in a call to a server that is not
 * coming back, and a `close` that waited on it would hang its program. An
 * entry being asked about is marked, and the tender lets it go after.
 */
uint32_t audio_stream_untend(long cap)
{
    uint32_t id = 0;
    unsigned i;

    lock();

    for (i = 0; i < TENDED_MAX; i++) {
        struct tended *t = &tended[i];

        if (t->used && !t->closing && t->cap == cap) {
            id = t->id;

            if (t->busy) {
                t->closing = true;
            } else {
                memset(t, 0, sizeof *t);
            }

            break;
        }
    }

    unlock();
    return id;
}

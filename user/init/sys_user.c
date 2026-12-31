/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `sys`, from inside a process.
 *
 * The only one there is. The kernel had a copy of this table once, over
 * direct calls rather than syscalls, and servers were kernel threads; both
 * are gone, and the names that survived the move are the ones that could be
 * expressed as a syscall. That the two were interchangeable for a milestone
 * is what let the servers walk out one at a time instead of all at once.
 *
 * The inspection half did not survive, and deliberately. `sys.threads` and
 * `sys.memory` read kernel state, and a process has no business reading it
 * directly: at M5 that is `/proc`, reached through the namespace like any
 * other resource, and reached only by a process that was handed it.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#include "kosmos.h"
#include "elfimage.h"
#include "audioring.h"
#include "audioproto.h"
#include "kits/audio/audioclient.h"
#include "pcmconvert.h"
#include "serialize.h"
#include "storage.h"
#include "diskask.h"
#include "ramask.h"
#include "kits/network/netclient.h"

/* The two definitions of struct message are one contract written twice, so
 * the agreement is checked rather than assumed. A silent disagreement would
 * be read as a disagreement about the contents. */
_Static_assert(sizeof(struct message) == 8 + 8 + 4 + MSG_BYTES + 4,
               "struct message must match kernel/ipc.h");
_Static_assert(sizeof(struct kosmos_pulse) == 16, "struct kosmos_pulse must match kernel/ipc.h");

static const char *ipc_error(long status)
{
    switch (status) {
    case -1:   return "no such capability";
    case -8:   return "its ring of pulses is full";
    case -2:   return "the endpoint no longer exists";
    case -3:   return "that thread is not waiting for a reply";
    case -4:   return "out of endpoints or capability slots";
    case SYS_ERR_FAULT:    return "a pointer this process may not use";
    case SYS_ERR_DENIED:   return "this process does not hold that device";
    case SYS_ERR_NO_CHILD: return "there is nothing to wait for";
    case SYS_ERR_NO_ROOM:  return "the machine is out of memory or processes";
    case SYS_ERR_NO_CAPS:  return "this process holds too many capabilities";
    /* The rest of `syscall.h`'s list, which this had fallen behind: a
     * machine with no source of randomness said "unknown error" when it was
     * the first to be asked why (`testing.md` 18.293). */
    case SYS_ERR_BADCALL:   return "the kernel has no such call";
    case SYS_ERR_NO_DEVICE: return "this machine has nothing of that kind";
    case SYS_ERR_NOT_IMAGE: return "those bytes are not a program image";
    case SYS_ERR_BUSY:      return "one at a time, and another has it";
    case SYS_ERR_RANGE:     return "a value outside what the call takes";
    default:   return "unknown error";
    }
}

static int fail(lua_State *L, long status)
{
    lua_pushnil(L);
    lua_pushstring(L, ipc_error(status));
    return 2;
}

/*
 * A message carries a Lua value, and this is the only place that knows how.
 *
 * `design.md` §1: the protocol between servers *is* the data model of the
 * userland language. A caller passes a table and a server receives a table;
 * neither writes marshalling, because there is none to write.
 */
static void push_message(lua_State *L, const struct message *m)
{
    int rc = serialize_unpack(L, m);

    if (rc != SERIALIZE_OK) {
        /* Malformed bytes are an error rather than a half-built table. The
         * unpacker leaves the stack as it found it, so raising here is
         * safe. */
        luaL_error(L, "%s", serialize_error(rc));
    }
}

/*
 * A capability travels alongside the value, never inside it. See the kernel's
 * copy: an index means something only in the table it came from.
 */
static void take_message(lua_State *L, int index, struct message *m,
                         int cap_arg)
{
    int rc;
    long c = (long)luaL_optinteger(L, cap_arg, -1);

    m->tag = 0;
    m->length = 0;
    m->cap_plus_one = (c >= 0) ? (uint32_t)(c + 1) : 0u;

    /* A tag, if the value is a table with one. `design.md` §14 wants every
     * message to say what it is; the kernel only insists the field exists,
     * and what goes in it is between the two ends. */
    if (lua_istable(L, index)) {
        lua_getfield(L, index, "tag");
        m->tag = (uint64_t)luaL_optinteger(L, -1, 0);
        lua_pop(L, 1);
    }

    rc = serialize_pack(L, index, m);

    if (rc != SERIALIZE_OK) {
        luaL_error(L, "%s", serialize_error(rc));
    }
}

static int l_write(lua_State *L)
{
    size_t len;
    const char *s = luaL_checklstring(L, 1, &len);

    lua_pushinteger(L, (lua_Integer)kosmos_write(s, len));
    return 1;
}

/*
 * `sys.net()` - what card this machine has, or nil.
 *
 * A table with `mac` as a string of six bytes and `mtu` as a number. The
 * MAC is bytes rather than the usual colon-separated text for the reason
 * `hal_pointer_poll` reports device units: what it *means* is the caller's
 * business, and a driver that formatted it would be deciding how somebody
 * else prints it.
 */
static int l_net(lua_State *L)
{
    struct netinfo info;
    long status = kosmos_net_info(&info);

    /*
     * **Nil rather than an error when this process was not granted the
     * card**, which is `sys.screen`'s answer to the same question.
     *
     * The difference is what the caller is doing. Asking *whether I have a
     * card* is a question every program may ask, and for one that was not
     * granted one the honest answer is no - it cannot use the network, and
     * why is not its business. Trying to *send* without holding it is a
     * different thing: that is a program doing something it cannot do, and
     * `net_send` says so.
     *
     * Raising here made a machine with no card fail differently from a
     * program with no grant, and they are the same fact from inside the
     * program.
     */
    if (status == SYS_ERR_DENIED || status != 0 || info.present == 0) {
        lua_pushnil(L);
        return 1;
    }

    lua_createtable(L, 0, 2);
    lua_pushlstring(L, (const char *)info.mac, sizeof(info.mac));
    lua_setfield(L, -2, "mac");
    lua_pushinteger(L, (lua_Integer)info.mtu);
    lua_setfield(L, -2, "mtu");

    return 1;
}

/*
 * `sys.net_send(frame)` - one Ethernet frame, header included.
 *
 * True when the card took it, false when its ring is full - which is a fact
 * about a busy card rather than an error, the same distinction
 * `sys.ring_put` draws.
 */
static int l_net_send(lua_State *L)
{
    size_t len;
    const char *frame = luaL_checklstring(L, 1, &len);
    long status;

    if (len == 0 || len > NET_FRAME_MAX) {
        return luaL_error(L, "%d bytes is not a frame", (int)len);
    }

    status = kosmos_net_send(frame, (unsigned long)len);

    if (status == SYS_ERR_DENIED) {
        return luaL_error(L, "this process does not hold the network card");
    }

    lua_pushboolean(L, status == 0);

    return 1;
}

/*
 * `sys.net_recv()` - the next frame, or nil when none is waiting.
 *
 * Nil is the ordinary answer and not an error. A string rather than a
 * buffer because a frame is at most 1514 bytes and one-shot: this is the
 * case `CLAUDE.md`'s rule about streams explicitly allows, and the ring
 * that a *stream* of them needs is between the stack and its clients rather
 * than here.
 */
static int l_net_recv(lua_State *L)
{
    char frame[NET_FRAME_MAX];
    long got = kosmos_net_recv(frame, sizeof(frame));

    if (got == SYS_ERR_DENIED) {
        return luaL_error(L, "this process does not hold the network card");
    }

    if (got <= 0) {
        lua_pushnil(L);
        return 1;
    }

    lua_pushlstring(L, frame, (size_t)got);

    return 1;
}

/*--------------------------------------------------------------------------
 * Audio rings: a stream of samples in memory two processes share.
 *
 * `audioring.h` holds the layout and the reasoning. What lives here is the
 * Lua side of it, and the rule it obeys is the one `gfx` already obeys:
 * **nothing in Lua computes an offset into the ring.** Lua says which
 * streams exist and what gain each has; every byte of address arithmetic is
 * below this line.
 *------------------------------------------------------------------------*/

static struct audio_ring *ring_at(lua_State *L, int arg)
{
    struct audio_ring *r =
        (struct audio_ring *)(uintptr_t)luaL_checkinteger(L, arg);

    if (!audio_ring_valid(r)) {
        return NULL;
    }

    return r;
}

/*
 * `sys.ring_create(period_bytes, periods)` -> capability, address
 *
 * The *client* owns the ring and hands the server a capability to it, which
 * is the same way a window hands the compositor its surface. The server maps
 * what it is given and can reach nothing else.
 *
 * The period size is asked for rather than compiled in, because it is the
 * board's and userland does not see `hal.h`. The caller reads it from
 * `sys.info().audio_period`, which is where every other audio fact comes
 * from - and a ring built to a number this file believed instead would be
 * the same "two copies of one fact" that has cost this system a week.
 */
static int l_ring_create(lua_State *L)
{
    unsigned period_bytes = (unsigned)luaL_checkinteger(L, 1);
    unsigned periods = (unsigned)luaL_optinteger(L, 2, AUDIO_RING_PERIODS);
    long cap;
    struct audio_ring *r = audio_ring_create(period_bytes, periods, &cap);

    if (r == NULL && cap == SYS_ERR_NO_DEVICE) {
        lua_pushnil(L);
        lua_pushstring(L, "a period that size is not one this machine has");
        return 2;
    }

    if (r == NULL) {
        return fail(L, cap);
    }

    lua_pushinteger(L, (lua_Integer)cap);
    lua_pushinteger(L, (lua_Integer)(uintptr_t)r);
    return 2;
}

/*
 * `sys.audio_tend(cap, ring, id, name, rate, bits, channels)` - a stream
 * `audio.lua` opened, tended as `audio_stream_open`'s are (`audioclient.h`):
 * given its ring again, under its number, by a server started again after a
 * death. `sys.audio_untend(cap)` ends that and answers the number it has
 * now, for the `close` that follows - 0 when it was not tended.
 */
static int l_audio_tend(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct audio_ring *r = ring_at(L, 2);

    if (r != NULL) {
        audio_stream_tend(cap, r, (uint32_t)luaL_checkinteger(L, 3),
                          luaL_optstring(L, 4, "sound"),
                          (uint32_t)luaL_optinteger(L, 5, 0),
                          (uint32_t)luaL_optinteger(L, 6, 0),
                          (uint32_t)luaL_optinteger(L, 7, 0));
    }

    return 0;
}

static int l_audio_untend(lua_State *L)
{
    lua_pushinteger(L, (lua_Integer)audio_stream_untend((long)luaL_checkinteger(L, 1)));
    return 1;
}

/*
 * `sys.audio_clock(address)` -> frames, rate, playing, outputs, epoch, age
 *
 * Media time now, from the clock page `audio.clock` mapped
 * (`audioproto.h`, `struct audio_clock`): read by sequence - the number
 * taken before and after the fields, and the reading done again while it
 * is odd or has moved - and carried on to this instant by the counter.
 * `age` is how long ago, in counter ticks, the server wrote the pair: a
 * page nobody writes any more still reads as a clock, and this is how to
 * tell.
 * Nothing at all for an address that is not the page.
 */
static int l_audio_clock(lua_State *L)
{
    const struct audio_clock *c =
        (const struct audio_clock *)(uintptr_t)luaL_checkinteger(L, 1);
    uint64_t frames, at, hz, epoch, now, since;
    uint32_t rate, playing, outputs, before, after;
    unsigned tries = 0;

    if (c == NULL || c->magic != AUDIO_CLOCK_MAGIC) {
        return 0;
    }

    do {
        if (tries++ > 1000u) {
            return 0;                   /* the writer stopped halfway: dead */
        }

        before = __atomic_load_n(&c->sequence, __ATOMIC_ACQUIRE);
        frames = c->frames;
        at = c->at_counter;
        hz = c->counter_hz;
        rate = c->rate;
        playing = c->playing;
        outputs = c->outputs;
        epoch = c->epoch_frames;
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        after = __atomic_load_n(&c->sequence, __ATOMIC_RELAXED);
    } while ((before & 1u) != 0 || before != after);

    now = kosmos_ticks();
    since = now > at ? now - at : 0;

    if (hz != 0) {
        frames += (since / hz) * rate + (since % hz) * rate / hz;
    }

    lua_pushinteger(L, (lua_Integer)frames);
    lua_pushinteger(L, (lua_Integer)rate);
    lua_pushboolean(L, playing != 0);
    lua_pushinteger(L, (lua_Integer)outputs);
    lua_pushinteger(L, (lua_Integer)epoch);
    lua_pushinteger(L, (lua_Integer)since);
    return 6;
}

/* How many periods are waiting, and how many slots are free. */
static int l_ring_ready(lua_State *L)
{
    struct audio_ring *r = ring_at(L, 1);

    lua_pushinteger(L, r ? (lua_Integer)audio_ring_ready(r) : 0);
    return 1;
}

static int l_ring_space(lua_State *L)
{
    struct audio_ring *r = ring_at(L, 1);

    lua_pushinteger(L, r ? (lua_Integer)audio_ring_space(r) : 0);
    return 1;
}

/*
 * `sys.ring_position(ring)` -> frames heard, periods written
 *
 * Two numbers from one call because they are read together and a caller
 * that took them separately could pair a `frames_played` with a `write` from
 * either side of a period boundary. That is a small error and it is the
 * kind that shows up as a latency that occasionally reads negative.
 *
 * Periods rather than frames for the second, because this side does not
 * know how many frames a period holds - `audio.format()` does, and the
 * multiplication belongs where the channel count already is rather than
 * behind a constant repeated here.
 */
static int l_ring_position(lua_State *L)
{
    struct audio_ring *r = ring_at(L, 1);

    lua_pushinteger(L, r ? (lua_Integer)audio_ring_played(r) : 0);
    lua_pushinteger(L, r ? (lua_Integer)r->write : 0);
    return 2;
}

/*
 * `sys.ring_spectrum(ring, t)` -> its number, or 0 when there is none new
 *
 * The spectrum being heard (`audio_ring_spectrum`, `docs/player.md` P10a),
 * into the caller's own table: `t[1]` to `t[31]` the bands from 20 Hz to
 * 20 kHz, and `t.rms_l`, `t.rms_r`, `t.peak_l`, `t.peak_r`, all in decibels
 * below full scale, -96 the floor. The same table every frame, so a window
 * drawing it sixty times a second makes no garbage; the number says
 * whether it is a spectrum the caller has not drawn yet.
 */
static int l_ring_spectrum(lua_State *L)
{
    struct audio_ring *r = ring_at(L, 1);
    struct audio_spectrum sp;
    uint32_t n;
    int k;

    luaL_checktype(L, 2, LUA_TTABLE);

    if (r == NULL) {
        lua_pushinteger(L, 0);
        return 1;
    }

    n = audio_ring_spectrum(r, audio_ring_played(r), &sp);

    if (n != 0) {
        for (k = 0; k < 31; k++) {
            lua_pushnumber(L, (lua_Number)sp.band_cdb[k] / 100.0);
            lua_rawseti(L, 2, k + 1);
        }

        lua_pushnumber(L, (lua_Number)sp.rms_cdb[0] / 100.0);
        lua_setfield(L, 2, "rms_l");
        lua_pushnumber(L, (lua_Number)sp.rms_cdb[1] / 100.0);
        lua_setfield(L, 2, "rms_r");
        lua_pushnumber(L, (lua_Number)sp.peak_cdb[0] / 100.0);
        lua_setfield(L, 2, "peak_l");
        lua_pushnumber(L, (lua_Number)sp.peak_cdb[1] / 100.0);
        lua_setfield(L, 2, "peak_r");
    }

    lua_pushinteger(L, (lua_Integer)n);
    return 1;
}

/*
 * `sys.ring_put(at, bytes)` -> true, or false when the ring is full.
 *
 * One period from a Lua string, which is how every source in Lua hands its
 * samples over: a test tone or a beep made in Lua, and a file's or a film's
 * once `sys.pcm` has put them in this machine's format (`media.lua`,
 * `video.lua`). That is a string a period on the client's side; the server
 * reads the ring and allocates nothing.
 */
static int l_ring_put(lua_State *L)
{
    struct audio_ring *r = ring_at(L, 1);
    size_t len = 0;
    const char *pcm = luaL_checklstring(L, 2, &len);

    if (r == NULL || pcm == NULL) {
        lua_pushboolean(L, 0);
        return 1;
    }

    if (audio_ring_space(r) == 0) {
        lua_pushboolean(L, 0);
        return 1;
    }

    if (len > r->period_bytes) {
        len = r->period_bytes;
    }

    {
        uint8_t *slot = audio_ring_slot(r, r->write);

        memcpy(slot, pcm, len);

        /* A short period is silence for the rest of it rather than whatever
         * the last user of this slot left there. */
        if (len < r->period_bytes) {
            memset(slot + len, 0, r->period_bytes - len);
        }

        audio_ring_publish(r, r->write + 1);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * `sys.pcm(bytes, rate, channels, bits, phase, max_out, last)` - somebody
 * else's samples, in this machine's format.
 *
 * Returns the converted bytes, how many input bytes were used, and the
 * fractional phase to hand back on the next call.
 *
 * `last` says these bytes are the end of the input. Every frame but the
 * final one is interpolated towards the frame after it, so without this the
 * final frame is held back for a next piece that never comes - and the last
 * sample of every song and every film was never played. `run_film.py`
 * found it: x86's recording carried on past the end of a film's sound, and
 * the film's final sample was a zero there. With `last`, the final frame is
 * its own neighbour, comes out as it is, and is counted as used.
 *
 *--------------------------------------------------------------------------
 * Why it takes a phase, and why that is not an implementation detail.
 *
 * A file is converted a piece at a time, because a three-minute song is
 * thirty megabytes at 44100 stereo and a process has forty-eight. Resampling
 * one piece at a time means the position between input frames does not
 * finish on a whole number - and starting the next piece at zero puts a
 * discontinuity at every boundary, which is a click several times a second.
 * So the caller carries it. There is nowhere else to put it: this function
 * has no idea which stream it is working on.
 *
 *--------------------------------------------------------------------------
 * What it does and does not do.
 *
 * 8-bit unsigned and 16-bit signed in; mono or stereo; any rate. Out is
 * always the board's format, because there is exactly one device and
 * `hal.h` fixes what it takes.
 *
 * The resampling is linear interpolation between neighbouring frames. Not
 * nearest-neighbour, which is free and audibly wrong on anything with high
 * frequencies in it; not a windowed sinc, which is what you would want for
 * a serious resampler and is a great deal more arithmetic for a difference
 * most people cannot hear on a laptop speaker. Saying which one it is
 * matters more than which one it is.
 */
static int l_pcm(lua_State *L)
{
    size_t len, consumed;
    const unsigned char *in = (const unsigned char *)
                              luaL_checklstring(L, 1, &len);
    long rate = (long)luaL_checkinteger(L, 2);
    long channels = (long)luaL_checkinteger(L, 3);
    long bits = (long)luaL_checkinteger(L, 4);
    double phase = (double)luaL_optnumber(L, 5, 0.0);
    long max_out = (long)luaL_optinteger(L, 6, HAL_SND_PERIOD_BYTES_MAX);
    int last = lua_toboolean(L, 7);
    long frames;

    static int16_t out[HAL_SND_PERIOD_BYTES_MAX / 2];

    if (!pcm_format_ok(rate, channels, bits)) {
        return luaL_error(L, "pcm: %d Hz, %d channels, %d bits is not a "
                             "format this understands", (int)rate,
                          (int)channels, (int)bits);
    }

    if (max_out > (long)sizeof(out)) {
        max_out = (long)sizeof(out);
    }

    /* The one copy, which the Playback Kit's thread calls too. */
    frames = pcm_convert(in, len, rate, channels, bits, last, &phase, out,
                         max_out, &consumed);

    lua_pushlstring(L, (const char *)out, (size_t)frames * 4);
    lua_pushinteger(L, (lua_Integer)consumed);
    lua_pushnumber(L, (lua_Number)phase);
    return 3;
}

/*
 * `sys.power("off")` or `sys.power("restart")`.
 *
 * Words rather than numbers, because these are the two things in this
 * system that cannot be undone by trying again, and `sys.power(1)` is one
 * typo away from `sys.power(0)`.
 */
static int l_power(lua_State *L)
{
    const char *what = luaL_checkstring(L, 1);
    unsigned long which;

    if (strcmp(what, "off") == 0) {
        which = 0;
    } else if (strcmp(what, "restart") == 0) {
        which = 1;
    } else {
        return luaL_error(L, "power: \"off\" or \"restart\", not %s", what);
    }

    /* Only reached if the firmware refused; otherwise the machine is gone. */
    lua_pushnil(L);
    lua_pushstring(L, (kosmos_power(which) == SYS_ERR_DENIED)
                      ? "this process may not power the machine"
                      : "the firmware would not");

    return 2;
}

/*
 * The capabilities a child is handed, from the table at `index` - in the
 * order it will see them - as the array the kernel reads: in a userdata on
 * the stack, collected with the rest, so a list is as long as it is and the
 * kernel's own bound (`captable_limit`) is the only one.
 *
 * **It was sixteen ints on the stack, and refused a seventeenth** with
 * "too many capabilities" - which a caller then reported as "could not start
 * a process for it". Fifteen are what every program is handed since smbfs
 * joined them (`docs/sharing.md` N2), so the first program to declare both
 * the camera and MIDI - the window manager - could not start, and with it
 * the desktop (5 October 2026). `CLAUDE.md`: no compiled-in limits.
 */
static int *spawn_caps(lua_State *L, int index, unsigned long *n)
{
    lua_Integer count;
    int *caps;
    lua_Integer i;

    *n = 0;

    if (lua_isnoneornil(L, index)) {
        return NULL;
    }

    luaL_checktype(L, index, LUA_TTABLE);
    count = (lua_Integer)lua_rawlen(L, index);

    if (count <= 0) {
        return NULL;
    }

    caps = lua_newuserdatauv(L, (size_t)count * sizeof(int), 0);

    for (i = 0; i < count; i++) {
        lua_rawgeti(L, index, i + 1);
        caps[i] = (int)luaL_checkinteger(L, -1);
        lua_pop(L, 1);
    }

    *n = (unsigned long)count;
    return caps;
}

static int l_spawn(lua_State *L)
{
    unsigned long arg = (unsigned long)luaL_checkinteger(L, 1);
    unsigned long flags = (unsigned long)luaL_optinteger(L, 3, 0);
    unsigned long n = 0;
    int *caps = spawn_caps(L, 2, &n);
    long id;

    id = kosmos_spawn(arg, caps, n, flags);

    if (id < 0) {
        lua_pushnil(L);

        if (id == SYS_ERR_DENIED) {
            lua_pushstring(L, "this process does not hold that device");
        } else {
            lua_pushfstring(L, "could not spawn (%d)", (int)id);
        }

        return 2;
    }

    lua_pushinteger(L, (lua_Integer)id);
    return 1;
}

/* The id and exit code of a child that has ended - any code, a killed
 * child's -1 included, which read as "no children" until 27 September -
 * and, for one a fault ended, how: a table of what Nebula recorded
 * (`struct process_death`), so a supervisor can say why. */
static int l_wait(lua_State *L)
{
    struct wait_result got;
    int nonblocking = lua_toboolean(L, 1);
    long status;

    memset(&got, 0, sizeof got);
    status = kosmos_wait(&got, nonblocking);

    if (status == SYS_NO_CHILD_READY) {
        lua_pushnil(L);
        lua_pushstring(L, "no child ready");
        return 2;
    }

    if (status < 0) {
        lua_pushnil(L);
        lua_pushstring(L, "no children");
        return 2;
    }

    lua_pushinteger(L, (lua_Integer)got.id);
    lua_pushinteger(L, (lua_Integer)got.code);

    if (!got.death.faulted) {
        return 2;
    }

    got.death.name[sizeof got.death.name - 1] = '\0';
    lua_createtable(L, 0, 6);
    lua_pushstring(L, got.death.name);
    lua_setfield(L, -2, "fault");
    lua_pushinteger(L, (lua_Integer)got.death.kind);
    lua_setfield(L, -2, "kind");
    lua_pushinteger(L, (lua_Integer)got.death.thread);
    lua_setfield(L, -2, "thread");
    lua_pushinteger(L, (lua_Integer)got.death.pc);
    lua_setfield(L, -2, "pc");
    lua_pushinteger(L, (lua_Integer)got.death.addr);
    lua_setfield(L, -2, "addr");
    lua_pushinteger(L, (lua_Integer)got.death.sp);
    lua_setfield(L, -2, "sp");
    lua_pushinteger(L, (lua_Integer)got.death.detail);
    lua_setfield(L, -2, "detail");
    return 3;
}

/* `sys.traceback()` - the functions this program is in, innermost first, as
 * text. Asked by an error's handler, it says where the error was. */
static int l_traceback(lua_State *L)
{
    luaL_traceback(L, L, NULL, 2);
    return 1;
}

static int l_exit(lua_State *L)
{
    kosmos_exit((int)luaL_optinteger(L, 1, 0));
    return 0;
}

/*
 * **A budget of instructions for a coroutine**: `sys.budget(co, n)`, after
 * which the coroutine stops with an error its `resume` reports. Cafesa3D
 * runs a scene's script in one (`roadmap.md` 4l, 6n step 6), so a loop
 * that never ends is stopped with nothing it made kept, rather than taking
 * the application with it - a script is counted as it runs rather than
 * trusted to finish.
 *
 * Lua's count hook, set on that coroutine's own thread and no other: the
 * caller's instructions are not counted, and the hook goes when the
 * coroutine does. The first time it fires is the end of the budget.
 */
static void budget_spent(lua_State *L, lua_Debug *ar)
{
    (void)ar;
    /* From here every instruction is one too many, so a pcall in the
       script cannot carry on past this. */
    lua_sethook(L, budget_spent, LUA_MASKCOUNT, 1);
    luaL_error(L, "it ran too long, so Kosmos stopped it");
}

static int l_budget(lua_State *L)
{
    lua_State *co = lua_tothread(L, 1);
    lua_Integer n = luaL_checkinteger(L, 2);

    luaL_argcheck(L, co != NULL, 1, "a coroutine");
    luaL_argcheck(L, n > 0 && n <= 0x7fffffff, 2, "a number of instructions");

    lua_sethook(co, budget_spent, LUA_MASKCOUNT, (int)n);
    return 0;
}

static int l_yield(lua_State *L)
{
    (void)L;
    kosmos_yield();
    return 0;
}

/*
 * Stop running for a while.
 *
 * In scheduler ticks rather than in milliseconds, which would suggest a
 * precision this does not have. A sleep of one tick is "wake me at the next
 * tick", so it lasts anywhere from nothing to a whole one depending on
 * where in the tick it was asked. That is fine for what wants it and worth
 * being honest about.
 *
 * A tick is four milliseconds at `TICK_HZ` 250. This used to say a
 * hundredth of a second, which it was when the rate was 100 - and a caller
 * that wants the figure should ask `sys.info().tick_hz` rather than trust a
 * comment, for exactly the reason this one went stale.
 *
 * `sys.yield` and `sys.sleep(0)` are the same call. The difference that
 * matters is `sys.yield` in a loop, which is a spin dressed as a wait.
 */
static int l_sleep(lua_State *L)
{
    lua_Integer ticks = luaL_optinteger(L, 1, 1);

    if (ticks < 0) {
        ticks = 0;
    }

    kosmos_sleep((unsigned long)ticks);
    return 0;
}

/*
 * How long something took, in counter ticks.
 *
 * A Lua integer is 64 bits, so the counter fits without losing a bit, and
 * the difference between two of these is the only thing anybody should use
 * it for. It is not a date: `design.md` §4.4 makes that a capability.
 */
static int l_ticks(lua_State *L)
{
    lua_pushinteger(L, (lua_Integer)kosmos_ticks());
    return 1;
}

static int l_endpoint(lua_State *L)
{
    long cap = kosmos_endpoint();

    if (cap < 0) {
        return fail(L, cap);
    }

    lua_pushinteger(L, (lua_Integer)cap);
    return 1;
}

/* sys.serve(cap): `cap` as a list for `sys.spawn` takes it, for a child that
 * is to answer on it. */
static int l_serve(lua_State *L)
{
    lua_Integer cap = luaL_checkinteger(L, 1);

    lua_pushinteger(L, cap >= 0 ? (cap | CAP_SERVE) : cap);
    return 1;
}

static int l_destroy(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    long status = kosmos_endpoint_destroy(cap);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

static int l_call(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct message msg;
    struct message reply;
    long status;

    take_message(L, 2, &msg, 3);

    status = kosmos_call(cap, &msg, &reply);
    if (status != 0) {
        return fail(L, status);
    }

    push_message(L, &reply);
    lua_pushinteger(L, (lua_Integer)((reply.cap_plus_one == 0)
                                     ? -1 : (long)reply.cap_plus_one - 1));
    return 2;
}

/*
 * `sys.call_raw(cap, bytes [, pass [, tag]])` -> bytes
 *
 * A call whose payload is bytes rather than a serialised Lua value.
 *
 * **This is what a C server needs.** Every other message here is a Lua
 * table packed by `serialize_pack`, which walks it through a `lua_State` -
 * so a server that wants to read one has to be Lua, or carry Lua, or grow a
 * second implementation of the format. `CLAUDE.md` says the layer decides
 * the language and a server is C, so the message has to be something C can
 * read without decoding: a struct, sent verbatim.
 *
 * The bytes are opaque here on purpose. What shape they are is between the
 * client library and the server, written down in a header they share -
 * `audioproto.h` is the first of them.
 */
static int l_call_raw(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    size_t len = 0;
    const char *bytes = luaL_checklstring(L, 2, &len);
    long pass = (long)luaL_optinteger(L, 3, -1);
    struct message msg;
    struct message reply;
    long status;

    if (len > MSG_BYTES) {
        lua_pushnil(L);
        lua_pushstring(L, "that does not fit in one message");
        return 2;
    }

    memset(&msg, 0, sizeof(msg));
    /* The tag, when the protocol says what its messages are by one - the
     * window manager's frame path (`wmproto.h`). */
    msg.tag = (uint64_t)luaL_optinteger(L, 4, 0);
    msg.length = (uint32_t)len;
    msg.cap_plus_one = (pass >= 0) ? (uint32_t)(pass + 1) : 0u;
    memcpy(msg.data, bytes, len);

    status = kosmos_call(cap, &msg, &reply);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushlstring(L, (const char *)reply.data,
                    (reply.length > MSG_BYTES) ? MSG_BYTES : reply.length);

    /*
     * And whatever capability came back beside them.
     *
     * `/Running`'s whole purpose is answering `lookup` with an endpoint, and a
     * raw call that dropped it would make the registry unable to do the one
     * thing it exists for. Second return value, as `sys.call` has always
     * done, and -1 when there was none.
     */
    lua_pushinteger(L, (lua_Integer)((reply.cap_plus_one == 0)
                                     ? -1 : (long)reply.cap_plus_one - 1));
    return 2;
}

static int l_receive(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct message msg;
    uint64_t sender = 0;
    int nonblocking = lua_toboolean(L, 2);
    /* Scheduler ticks, and absent means wait for ever - which is what every
     * caller written before this argument existed meant. */
    unsigned long timeout = (unsigned long)luaL_optinteger(L, 3, 0);
    /*
     * **A tag whose messages are bytes, not a table** - the window
     * manager's frame path (`wmproto.h`), which arrives on the endpoint its
     * tables do because that is the one whose arrival wakes it. Such a
     * message comes back as its bytes and a fourth answer, true.
     */
    int raw_tag = !lua_isnoneornil(L, 4);
    uint64_t raw = raw_tag ? (uint64_t)luaL_checkinteger(L, 4) : 0;
    long status = kosmos_receive(cap, &msg, &sender, nonblocking, timeout);

    if (status != 0) {
        return fail(L, status);
    }

    if (raw_tag && msg.tag == raw) {
        lua_pushlstring(L, (const char *)msg.data,
                        (msg.length > MSG_BYTES) ? MSG_BYTES : msg.length);
        lua_pushinteger(L, (lua_Integer)sender);
        lua_pushinteger(L, (lua_Integer)((msg.cap_plus_one == 0)
                                         ? -1 : (long)msg.cap_plus_one - 1));
        lua_pushboolean(L, 1);
        return 4;
    }

    /*
     * **A pulse** (`docs/pulses.md`): news, from nobody to answer - a table
     * that says so, and no sender. Read by its tag, before the payload is
     * taken for a serialised table, which it is not.
     */
    if (msg.tag == KOSMOS_PULSE_TAG && msg.length >= sizeof(struct kosmos_pulse)) {
        struct kosmos_pulse pl;

        memcpy(&pl, msg.data, sizeof(pl));
        lua_createtable(L, 0, 4);
        lua_pushboolean(L, 1);
        lua_setfield(L, -2, "pulse");
        lua_pushinteger(L, (lua_Integer)pl.code);
        lua_setfield(L, -2, "code");
        lua_pushinteger(L, (lua_Integer)pl.count);
        lua_setfield(L, -2, "count");
        lua_pushinteger(L, (lua_Integer)pl.value);
        lua_setfield(L, -2, "value");
        return 1;
    }

    push_message(L, &msg);

    /*
     * The sender comes back as a Lua integer here rather than as light
     * userdata, because that is what the kernel handed over: a raw pointer.
     * The kernel's own copy could hide it behind userdata; across the
     * boundary there is nothing to hide it in.
     *
     * That is the leak already recorded against sys_receive: a process
     * learns where a struct thread lives. It becomes a capability index at
     * M5, and then this is an index like any other.
     */
    lua_pushinteger(L, (lua_Integer)sender);
    lua_pushinteger(L, (lua_Integer)((msg.cap_plus_one == 0)
                                     ? -1 : (long)msg.cap_plus_one - 1));
    return 3;
}

/*
 * `sys.pulse(cap, code, value)`: news to an endpoint, never a wait
 * (`docs/pulses.md`). True, or nil and why - "its ring of pulses is full"
 * when its code is new and 32 others wait.
 */
static int l_pulse(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    lua_Integer code = luaL_checkinteger(L, 2);
    lua_Integer value = luaL_optinteger(L, 3, 0);
    long status;

    if (code < 0 || code > (lua_Integer)UINT32_MAX) {
        return luaL_argerror(L, 2, "a pulse's code is 0 to 4294967295");
    }

    status = kosmos_pulse(cap, (uint32_t)code, (uint64_t)value);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/* `sys.server_asked(ep)`: 0 while its server waits for a message, else how
 * many times this was asked since it last collected one. */
static int l_server_asked(lua_State *L)
{
    long asked = kosmos_server_asked((long)luaL_checkinteger(L, 1));

    if (asked < 0) {
        return fail(L, asked);
    }

    lua_pushinteger(L, asked);
    return 1;
}

/* `sys.cap_badge(cap, badge)`: a second capability to an endpoint, whose
 * requests arrive with `badge` and which cannot serve (`SYS_CAP_BADGE`). */
static int l_cap_badge(lua_State *L)
{
    long cap = kosmos_cap_badge((long)luaL_checkinteger(L, 1), (uint64_t)luaL_checkinteger(L, 2));

    if (cap < 0) {
        return fail(L, cap);
    }

    lua_pushinteger(L, cap);
    return 1;
}

/* `sys.server_left(ep, left)`: whether calls there are refused, its server
 * having ended for good. */
static int l_server_left(lua_State *L)
{
    long status = kosmos_server_left((long)luaL_checkinteger(L, 1), lua_toboolean(L, 2));

    if (status < 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/* `sys.child_pulse(ep, code)`: every child's end pulsed to `ep` with `code`
 * and its id (`docs/restart.md`, step 3); `sys.child_pulse(-1)` stops it. */
static int l_child_pulse(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    lua_Integer code = luaL_optinteger(L, 2, 0);
    long status;

    if (code < 0 || code > (lua_Integer)UINT32_MAX) {
        return luaL_argerror(L, 2, "a pulse's code is 0 to 4294967295");
    }

    status = kosmos_child_pulse(cap, (uint32_t)code);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * The other half of `call_raw`: receiving and answering bytes.
 *
 * `receive` and `reply` deserialise a Lua table, which is exactly right for
 * a Lua server talking to Lua clients and exactly wrong for one implementing
 * a declared protocol. These two hand over the payload as it arrived.
 *
 * They exist because `/Devices/console` has two implementations - the server in
 * `user/servers/console.c` and any terminal window, which mounts itself as
 * its child's console. A C server gets these for free by being C; a terminal
 * needed a way to answer the same struct, and inventing a second wire format
 * for it would have made the same path mean two different things depending
 * on who happened to be behind it.
 */
static int l_receive_raw(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    struct message msg;
    uint64_t sender = 0;
    int nonblocking = lua_toboolean(L, 2);
    unsigned long timeout = (unsigned long)luaL_optinteger(L, 3, 0);
    long status = kosmos_receive(cap, &msg, &sender, nonblocking, timeout);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushlstring(L, (const char *)msg.data,
                    (msg.length > MSG_BYTES) ? MSG_BYTES : msg.length);
    lua_pushinteger(L, (lua_Integer)sender);
    lua_pushinteger(L, (lua_Integer)((msg.cap_plus_one == 0)
                                     ? -1 : (long)msg.cap_plus_one - 1));
    return 3;
}

static int l_reply_raw(lua_State *L)
{
    uint64_t sender = (uint64_t)luaL_checkinteger(L, 1);
    size_t len = 0;
    const char *bytes = luaL_checklstring(L, 2, &len);
    long pass = (long)luaL_optinteger(L, 3, -1);
    struct message msg;
    long status;

    if (len > MSG_BYTES) {
        lua_pushnil(L);
        lua_pushstring(L, "that does not fit in one message");
        return 2;
    }

    memset(&msg, 0, sizeof(msg));
    msg.length = (uint32_t)len;
    msg.cap_plus_one = (pass >= 0) ? (uint32_t)(pass + 1) : 0u;
    memcpy(msg.data, bytes, len);

    status = kosmos_reply(sender, &msg);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

static int l_reply(lua_State *L)
{
    uint64_t sender = (uint64_t)luaL_checkinteger(L, 1);
    struct message msg;
    long status;

    take_message(L, 2, &msg, 3);

    status = kosmos_reply(sender, &msg);
    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * A value, as bytes, without sending it anywhere.
 *
 * The same serialiser a message uses, on its own. Two reasons it is exposed
 * rather than staying an internal detail of `sys.call`:
 *
 *   - a value has to be storable and not only sendable. At M8 `fs.write`
 *     with a table is this operation with a different destination, and it
 *     should not have to invent a second encoding to get there.
 *   - it is what a benchmark can hold still. The cost of the serialiser is
 *     `design.md` §1's thesis priced in ticks, and pricing it through a
 *     round trip would be measuring the IPC path instead.
 *
 * **Not bounded by a message any more, and it was.** A message was the
 * buffer it wrote into, so a table larger than 2048 bytes could not be kept
 * anywhere, though a write to `/Temporary` or the disk goes in pieces and was
 * never limited by one: the Clock's replicant, its own source beside a little
 * state, passed the line on the day `/dev/cpu` became `/Devices/cpu`, and the
 * Clock stopped starting. So a message first, which is nearly every value,
 * and past it a buffer of PACK_MOST on the Lua heap, for as long as the call.
 * Larger than that is refused rather than truncated.
 */
#define PACK_MOST (64u * 1024u)

static int l_pack(lua_State *L)
{
    struct message m;
    unsigned char *big;
    size_t len = 0;
    int rc;

    luaL_checkany(L, 1);

    m.tag = 0;
    m.cap_plus_one = 0;
    m.length = 0;

    rc = serialize_pack(L, 1, &m);

    if (rc == SERIALIZE_OK) {
        lua_pushlstring(L, (const char *)m.data, m.length);
        return 1;
    }

    if (rc == SERIALIZE_ERR_TOO_BIG) {
        big = lua_newuserdatauv(L, PACK_MOST, 0);
        rc = serialize_pack_into(L, 1, big, PACK_MOST, &len);

        if (rc == SERIALIZE_OK) {
            lua_pushlstring(L, (const char *)big, len);
            return 1;
        }
    }

    lua_pushnil(L);
    lua_pushstring(L, rc == SERIALIZE_ERR_TOO_BIG ? "value is larger than sys.pack keeps"
                                                  : serialize_error(rc));
    return 2;
}

/*
 * How many bytes a value is on the wire, or nil and why it would not go.
 *
 * `sys.pack` without the string. A process that builds a reply from a queue
 * has to know when the next item would not fit, and the only honest answer
 * is the serialiser's own: an estimate in Lua would drift from the encoding
 * the first time a table grew a field. The window manager's poll reply is
 * why - it capped events by *count*, twelve, on the assumption that an
 * event is small, and a theme event carries a whole palette and five
 * faces, so three of them in one reply were `value does not fit in a
 * message` on the ThinkPad on 22 September, and a window lost its events.
 *
 * No string is made, which is the difference that matters: this is asked
 * once per event on the window manager's frame path.
 */
static int l_fits(lua_State *L)
{
    struct message m;
    int rc;

    luaL_checkany(L, 1);

    m.tag = 0;
    m.cap_plus_one = 0;
    m.length = 0;

    rc = serialize_pack(L, 1, &m);

    if (rc != SERIALIZE_OK) {
        lua_pushnil(L);
        lua_pushstring(L, serialize_error(rc));
        return 2;
    }

    lua_pushinteger(L, (lua_Integer)m.length);
    return 1;
}

static int l_unpack(lua_State *L)
{
    size_t len;
    const char *s = luaL_checklstring(L, 1, &len);
    int rc;

    if (len > PACK_MOST) {
        lua_pushnil(L);
        lua_pushstring(L, "longer than sys.pack makes");
        return 2;
    }

    /*
     * Read in place: the string is the value's bytes, as `sys.pack` made
     * them, and a message was only ever the buffer, not the format.
     */
    rc = serialize_unpack_from(L, (const unsigned char *)s, len);

    if (rc != SERIALIZE_OK) {
        lua_pushnil(L);
        lua_pushstring(L, serialize_error(rc));
        return 2;
    }

    return 1;
}

/*
 * The machine, as a table.
 *
 * Straight out of the syscall with no interpretation: raw ID registers, pool
 * counts, device geometry. What any of it *means* is decided in Lua, in
 * `init.lua`'s device server, because decoding a MIDR is a table lookup and
 * tables belong up here - a processor this kernel has never heard of gets
 * described properly without the kernel changing.
 */
/*
 * A fixed-size string field of a kernel struct, as a Lua string: bounded by
 * the field rather than trusted to end, and left out when it is empty, so
 * `info.machine_vendor or ...` reads the way it looks.
 */
static void set_text(lua_State *L, const char *name, const char *field,
                     size_t size)
{
    size_t n = 0;

    while (n < size && field[n] != '\0') {
        n++;
    }

    if (n == 0) {
        return;
    }

    lua_pushlstring(L, field, n);
    lua_setfield(L, -2, name);
}

static int l_info(lua_State *L)
{
    struct sysinfo info;

    if (kosmos_sysinfo(&info) < 0) {
        lua_pushnil(L);
        lua_pushstring(L, "the kernel refused to describe itself");
        return 2;
    }

    lua_createtable(L, 0, 24);

#define SET(name, value) \
    do { lua_pushinteger(L, (lua_Integer)(value)); \
         lua_setfield(L, -2, name); } while (0)

    /*
     * The processor's identifying words, undecoded, with the architecture
     * that says what they are. `sys.info().cpu_raw[1]` is MIDR_EL1 on an
     * ARM and something else entirely elsewhere - which is exactly what the
     * kernel means by handing them over raw, and why `cpu_arch` travels
     * with them. One-based, because this is a Lua table.
     */
    SET("cpu_arch",         info.cpu_arch);
    SET("counter_hz",       info.counter_hz);
    /* The counter at the log's zero, so a moment is said in its seconds. */
    SET("log_origin",       info.log_origin);

    lua_createtable(L, (int)info.cpu_words, 0);

    for (unsigned w = 0; w < info.cpu_words; w++) {
        lua_pushinteger(L, (lua_Integer)info.cpu_raw[w]);
        lua_rawseti(L, -2, (int)w + 1);
    }

    lua_setfield(L, -2, "cpu_raw");

    SET("ram_base",         info.ram_base);
    SET("ram_size",         info.ram_size);
    SET("pages_total",      info.pages_total);
    SET("pages_free",       info.pages_free);
    SET("pages_kernel",     info.pages_kernel);
    SET("page_size",        info.page_size);

    SET("threads_used",     info.threads_used);
    SET("threads_total",    info.threads_total);
    SET("processes_used",   info.processes_used);
    SET("processes_held",   info.processes_held);
    SET("processes_total",  info.processes_total);
    SET("endpoints_used",   info.endpoints_used);
    SET("endpoints_total",  info.endpoints_total);
    SET("regions_used",     info.regions_used);
    SET("regions_total",    info.regions_total);
    SET("spaces_used",      info.spaces_used);
    SET("spaces_total",     info.spaces_total);

    SET("screen_width",     info.screen_width);
    SET("screen_height",    info.screen_height);
    SET("screen_pitch",     info.screen_pitch);
    SET("has_keyboard",     info.has_keyboard);

    SET("idle_ticks",       info.idle_ticks);
    SET("busy_ticks",       info.busy_ticks);
    SET("epoch",            info.epoch);

    /* What one period is, so a caller can size its buffer without carrying
     * a copy of a number the board owns. Zero when there is no device. */
    SET("audio_rate",       info.audio_rate);
    SET("audio_channels",   info.audio_channels);
    SET("audio_period",     info.audio_period);
    SET("audio_periods",    info.audio_periods);
    SET("net_mtu",          info.net_mtu);
    /* The two that say whether it is *on time*, rather than how much of it
     * there was. See `hal_snd_dry`. */
    SET("audio_dry",        info.audio_dry);
    SET("audio_floor",      info.audio_floor);
    SET("audio_wakes",      info.audio_wakes);
    SET("cpus",             info.cpus);
    SET("cpus_online",      info.cpus_online);
    SET("cpus_present",     info.cpus_present);
    SET("tick_hz",          info.tick_hz);
    SET("current_el",       info.current_el);

    if (info.battery_known) {
        SET("battery_present",     info.battery_present);
        SET("battery_charging",    info.battery_charging);
        SET("battery_discharging", info.battery_discharging);
        SET("battery_on_ac",       info.battery_on_ac);
        SET("battery_critical",    info.battery_critical);
        SET("battery_percent",     info.battery_percent);
    }

    /* The package's heat and power: the temperature only where it has its
     * own sensor, `held_hot` and `held_power` as it is held now. */
    if (info.heat_known) {
        if (info.package_c != HEAT_NONE) {
            SET("package_c",   info.package_c);
        }
        SET("limit_c",         info.limit_c);
        SET("held_hot",        (info.held & HELD_HOT) ? 1 : 0);
        SET("held_power",      (info.held & HELD_POWER) ? 1 : 0);
        SET("power_limit_mw",  info.power_limit_mw);
        SET("power_burst_mw",  info.power_burst_mw);
        SET("power_window_ms", info.power_window_ms);
        SET("energy_uj",       info.energy_uj);

        /* The GPU's share, where RAPL has a graphics plane: microjoules,
         * wrapping at 32 bits (`kernel/syscall.h`). */
        if (info.heat_known & HEAT_GPU_ENERGY) {
            SET("gpu_energy_uj", info.gpu_energy_uj);
        }
    }

    /* Whether a guest can run here: a sandbox's (`vm.h`). */
    SET("guests", info.guests);
    SET("virt", info.virt);

    /* The firmware's chassis type, 0 when it gave none (`hardware.kind`). */
    SET("machine_chassis", info.machine_chassis);

    /*
     * What the firmware says the machine is. `machine_source` is always
     * there: where the three names were read, or why there are none.
     */
    set_text(L, "machine_vendor", info.machine_vendor,
             sizeof(info.machine_vendor));
    set_text(L, "machine_product", info.machine_product,
             sizeof(info.machine_product));
    set_text(L, "machine_version", info.machine_version,
             sizeof(info.machine_version));
    set_text(L, "machine_source", info.machine_source,
             sizeof(info.machine_source));
    set_text(L, "screen_source", info.screen_source,
             sizeof(info.screen_source));

#undef SET

    return 1;
}

/*
 * `sys.sender()`: who sent the message this process last received - a table
 * of `id`, `parent`, `name` and `from` (the file it runs, empty for one
 * built into the image) - or nil when that has ended or nothing has come.
 * The kernel's answer (`SYS_SENDER`), so a server can know who asked
 * without taking the message's word for it.
 */
static int l_sender(lua_State *L)
{
    struct sender_info info;

    if (kosmos_sender(&info) != 0) {
        lua_pushnil(L);
        return 1;
    }

    lua_createtable(L, 0, 4);
    lua_pushinteger(L, (lua_Integer)info.id);
    lua_setfield(L, -2, "id");
    lua_pushinteger(L, (lua_Integer)info.parent);
    lua_setfield(L, -2, "parent");
    lua_pushstring(L, info.name);
    lua_setfield(L, -2, "name");
    lua_pushstring(L, info.from);
    lua_setfield(L, -2, "from");
    return 1;
}

static int l_setname(lua_State *L)
{
    size_t len, from_len = 0;
    const char *name = luaL_checklstring(L, 1, &len);
    const char *from = luaL_optlstring(L, 2, NULL, &from_len);

    /* `sys.name(name, file)`: the file is what Processes shows beside the
     * name, and a runner is the one process that knows it. */
    if (from != NULL && from_len > 0) {
        lua_pushboolean(L, kosmos_setname_from(name, len, from, from_len) == 0);
    } else {
        lua_pushboolean(L, kosmos_setname(name, len) == 0);
    }

    return 1;
}

/*
 * Every process, as a list of tables.
 *
 * Raw again: an id, a name the process chose, a state number, ticks that
 * only rise. What a name means and which layer it belongs to is decided by
 * whoever asked - the kernel has no opinion about whether something is a
 * server or an app, and should not acquire one.
 */
static int l_processes(lua_State *L)
{
    /*
     * **Into a buffer that grows until the list fits.** It was thirty-two
     * entries on this stack, which was the kernel's pool; the pool grows now
     * (`threads.md` step 1b), and a buffer that stayed at thirty-two would
     * have stopped listing processes past it without a word. So: sixty-four,
     * and twice as many whenever the kernel fills it, since a full buffer is
     * the one answer that might be short.
     */
    struct proc_info *table;
    unsigned long room = 64;
    long n, i;

    for (;;) {
        table = lua_newuserdatauv(L, room * sizeof *table, 0);
        n = kosmos_proctable(table, room);

        if (n < 0 || (unsigned long)n < room || room >= 65536) {
            break;
        }

        lua_pop(L, 1);
        room *= 2;
    }

    if (n < 0) {
        lua_pop(L, 1);
        lua_pushnil(L);
        lua_pushstring(L, "the kernel would not say");
        return 2;
    }

    lua_createtable(L, (int)n, 0);

    for (i = 0; i < n; i++) {
        lua_createtable(L, 0, 16);

#define SETI(k, v) do { lua_pushinteger(L, (lua_Integer)(v)); \
                        lua_setfield(L, -2, k); } while (0)
        SETI("id",        table[i].id);
        SETI("state",     table[i].state);
        SETI("exit_code", table[i].exit_code);
        SETI("ticks",     table[i].ticks);
        SETI("pages",     table[i].pages);
        SETI("held",      table[i].held);
        SETI("caps",      table[i].caps);
        SETI("owns",      table[i].owns);
        SETI("priority",  table[i].priority);
        SETI("parent",    table[i].parent);
        SETI("threads",   table[i].threads);

        /*
         * Which processor, counted from zero, and absent rather than wrong
         * when the process has no thread. `NR_CPUS` is the kernel's "no
         * thread" answer and there is no reason to make Lua know that
         * number: a missing field is the same statement and reads better at
         * the call site.
         */
        if (table[i].cpu != PROC_CPU_NONE) {
            SETI("cpu", table[i].cpu);
        }
#undef SETI

        lua_pushboolean(L, table[i].exited != 0);
        lua_setfield(L, -2, "exited");

        lua_pushstring(L, table[i].name);
        lua_setfield(L, -2, "name");

        /* Absent for a process built into the image, which runs no file:
         * the same "missing rather than wrong" as `cpu` above. */
        if (table[i].from[0] != '\0') {
            lua_pushstring(L, table[i].from);
            lua_setfield(L, -2, "from");
        }

        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }

    lua_remove(L, -2);                  /* the buffer, under the list */
    return 1;
}

/*
 * The programs carried in this image, as Lua source for a chunk that
 * returns a table of name to source.
 *
 * **Not a syscall.** It is data in the image, reached through this table
 * because that is where a process looks for things it did not bring with
 * it. Only the /bin server calls it, which is deliberate: the string is a
 * few kilobytes and every state that asked for it would keep a copy.
 *
 * There is no disk. Until M8 this is where a program lives.
 */
#include "assets.h"

extern const struct kosmos_asset assets_table[];
extern const struct kosmos_asset wallpapers_table[];

/* Both tables, in the order they are asked: the small files, then the
 * desktop's pictures, which are empty in an image without them. */
static const struct kosmos_asset *const asset_tables[] = {
    assets_table, wallpapers_table,
};

extern const char kosmos_name[];
extern const char kernel_name[];
extern const char kosmos_version[];
extern const char kosmos_build[];
extern const char kosmos_date[];
extern const char kosmos_platform[];

extern const char programs_lua[];
extern const char libraries_lua[];

/*
 * `sys.asset("name.png")` - a file carried inside the image.
 *
 * Only small ones. This was going to be how every picture arrived and it is
 * not: a photograph compiled into the kernel is one the page tables have to
 * be arranged around, and this system found that out by panicking in
 * `mmu_init` when a megabyte of JPEG-sized PNG showed up and pushed the
 * stack guards out of the page-mapped region.
 *
 * That was before the image was mapped where it lies and shared read-only
 * by every process; since then it has carried the icons, the fonts and, in
 * a `FULL=1` image, the desktop's wallpapers - `wallpaper/<file>`, nine
 * megabytes of JPEG in a table of their own - and a picture here costs the
 * image its size and nothing per process.
 */
static int l_asset(lua_State *L)
{
    const char *want = luaL_optstring(L, 1, NULL);
    size_t t;
    int i, n = 0;

    if (want == NULL) {
        lua_newtable(L);

        for (t = 0; t < sizeof(asset_tables) / sizeof(asset_tables[0]); t++) {
            for (i = 0; asset_tables[t][i].name != NULL; i++) {
                lua_pushstring(L, asset_tables[t][i].name);
                lua_rawseti(L, -2, ++n);
            }
        }

        return 1;
    }

    for (t = 0; t < sizeof(asset_tables) / sizeof(asset_tables[0]); t++) {
        for (i = 0; asset_tables[t][i].name != NULL; i++) {
            if (strcmp(asset_tables[t][i].name, want) == 0) {
                lua_pushlstring(L, (const char *)asset_tables[t][i].bytes,
                                asset_tables[t][i].length);
                return 1;
            }
        }
    }

    lua_pushnil(L);
    lua_pushfstring(L, "no asset called %s", want);
    return 2;
}

/*
 * `sys.disk()` - what block device there is, if any.
 *
 * Only the question. The bytes are the disk server's, which is C and reads
 * them with the syscalls directly (`user/servers/diskfs.c`); what a Lua
 * caller wants to know is whether there is a disk to ask for and how big.
 */
static int l_disk(lua_State *L)
{
    struct diskinfo info;

    if (kosmos_disk_info(&info) != 0 || info.sectors == 0) {
        lua_pushnil(L);
        lua_pushstring(L, "there is no disk");
        return 2;
    }

    lua_newtable(L);

    lua_pushinteger(L, (lua_Integer)info.sectors);
    lua_setfield(L, -2, "sectors");
    lua_pushinteger(L, (lua_Integer)info.sector_size);
    lua_setfield(L, -2, "sector_size");
    lua_pushinteger(L, (lua_Integer)(info.sectors * info.sector_size));
    lua_setfield(L, -2, "bytes");

    lua_pushinteger(L, (lua_Integer)(info.most != 0 ? info.most : 4096));
    lua_setfield(L, -2, "most");

    return 1;
}

/*
 * `sys.memory(pages)` - a region two processes can share.
 * `sys.memory_map(cap)` - it, in this process's address space.
 * `sys.memory_size(cap)` - how many pages it is.
 *
 * The capability is an ordinary one: `sys.call(ep, msg, cap)` sends it and
 * the far side receives its own index for the same pages. What it maps to
 * is an address, which is deliberately not something Lua can do anything
 * with - `gfx.wrap` turns it into a surface, and every pixel that touches
 * it does so from C.
 */
static bool region_of(long cap, uintptr_t *at, size_t *bytes);
static const char *region_fail;

/*
 * `sys.memory(pages)` - a region of zeroed pages; `sys.memory(pages, "on
 * touch")` one whose pages are given the first time something touches them
 * (`MEM_ON_TOUCH`), which is what a sandbox's memory is.
 */
static int l_memory(lua_State *L)
{
    const char *how = luaL_optstring(L, 2, "");
    long cap;

    if (how[0] != '\0' && strcmp(how, "on touch") != 0) {
        return luaL_error(L, "sys.memory: the only option is \"on touch\"");
    }

    cap = kosmos_mem_create_flags((unsigned long)luaL_checkinteger(L, 1),
                                  how[0] != '\0' ? MEM_ON_TOUCH : 0);

    if (cap < 0) {
        return fail(L, cap);
    }

    lua_pushinteger(L, (lua_Integer)cap);
    return 1;
}

/*
 * A second capability to a region that may only read it
 * (`kosmos_mem_readonly`): init hands the game controllers' page to the
 * USB driver as it is and to the window manager this way (`padring.h`).
 */
static int l_memory_readonly(lua_State *L)
{
    long cap = kosmos_mem_readonly((long)luaL_checkinteger(L, 1));

    if (cap < 0) {
        return fail(L, cap);
    }

    lua_pushinteger(L, (lua_Integer)cap);
    return 1;
}

/*
 * Through `region_of`, so the mapping is remembered with every other one and
 * `sys.release` takes it down. **It called the kernel itself until 5 October
 * 2026**, and nothing recorded the address: a mapping holds its region
 * (`sharemap.h`), so a region mapped here and released kept its pages and its
 * addresses until the process ended - the window manager's, for every
 * picture, wallpaper and window surface it was ever handed. Found by the
 * review of second copies, moving every hand-made region onto `regions.lua`,
 * whose `free` said it gave the pages back and did not. Asked twice, it
 * answers the same address, where it used to map the region a second time.
 */
static int l_memory_map(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    uintptr_t at;
    size_t bytes;

    if (!region_of(cap, &at, &bytes)) {
        lua_pushnil(L);
        lua_pushfstring(L, "could not map that region: %s", region_fail);
        return 2;
    }

    lua_pushinteger(L, (lua_Integer)at);
    return 1;
}

/*
 * Moving bytes in and out of a shared region.
 *
 * This is the buffer half of `read(fd, buf, n)`, and it exists because a
 * server cannot do what a Unix kernel does. `read` on Unix copies into the
 * caller's buffer because the kernel can reach into the caller's address
 * space. A server here is another process at EL0 and cannot, so the buffer
 * is shared pages both sides hold a capability to, and these two functions
 * are how bytes cross between such a region and a Lua string.
 *
 * The mapping is remembered rather than repeated. `sys.memory_map` bumps
 * the process's share window every time it is called - it does not hand
 * back the same address twice - so mapping a region on each access would
 * walk through four gigabytes of address space and then stop working.
 * Mapped once here, on first use, and kept.
 *
 * **As many as the process maps**: the table was 256 and fixed, and a
 * window manager holds two surfaces a window and a picture a wallpaper, so
 * it grows by doubling - from the process's own heap, never given back,
 * as the kernel's pools grow.
 */
struct mapping {
    long      cap;
    uintptr_t at;
    size_t    bytes;
};

static struct mapping *mapped;
static unsigned mapped_count, mapped_room;

static const char *region_fail = "?";

/*
 * **Under a lock, because a process may have two Lua states** (the thread
 * kit's workers, `docs/nowait.md` N2): a worker reading a file into a region
 * and its window mapping a surface would grow and search this table at
 * once. The table is the process's, as the capabilities it is keyed by are.
 */
static kosmos_lock_t mapped_lock = KOSMOS_LOCK_INIT;

static bool region_of_locked(long cap, uintptr_t *at, size_t *bytes);

static bool region_of(long cap, uintptr_t *at, size_t *bytes)
{
    bool ok;

    kosmos_lock(&mapped_lock);
    ok = region_of_locked(cap, at, bytes);
    kosmos_unlock(&mapped_lock);
    return ok;
}

static bool region_of_locked(long cap, uintptr_t *at, size_t *bytes)
{
    unsigned i;
    long pages;
    long address;

    for (i = 0; i < mapped_count; i++) {
        if (mapped[i].cap == cap) {
            *at = mapped[i].at;
            *bytes = mapped[i].bytes;
            return true;
        }
    }

    if (mapped_count == mapped_room) {
        unsigned want = (mapped_room == 0) ? 64u : mapped_room * 2u;
        struct mapping *grown = (want > mapped_room)
            ? realloc(mapped, (size_t)want * sizeof(*mapped)) : NULL;

        if (grown == NULL) {
            region_fail = "no memory to remember another mapping";
            return false;
        }

        mapped = grown;
        mapped_room = want;
    }

    pages = kosmos_mem_size(cap);

    if (pages <= 0) {
        region_fail = "the kernel would not size it";
        return false;
    }

    address = kosmos_mem_map(cap);

    if (address < 0) {
        region_fail = "the kernel would not map it";
        return false;
    }

    mapped[mapped_count].cap = cap;
    mapped[mapped_count].at = (uintptr_t)address;
    mapped[mapped_count].bytes = (size_t)pages * 4096u;

    *at = mapped[mapped_count].at;
    *bytes = mapped[mapped_count].bytes;
    mapped_count++;

    return true;
}

/*
 * `sys.release(cap)` - a capability this process holds, given back.
 *
 * A server that is handed a buffer calls this when it has filled it. Not
 * doing so is not a leak that grows slowly: the table is sixteen deep, so
 * it is sixteen requests and then nothing works.
 */
/*
 * `sys.scheduler()` - how the machine is scheduled right now.
 *
 * Returns a table: which policy is installed, what else there is, the
 * quantum in ticks and in milliseconds, and how many priority bands exist.
 * The millisecond figure is computed here from the tick rate the kernel
 * reports rather than assumed, because a quantum is a whole number of ticks
 * and how long one of those is is a kernel decision - 4 ms today, 10 ms
 * when this comment first claimed otherwise.
 */
static int l_scheduler(lua_State *L)
{
    struct schedinfo info;
    long status = kosmos_sched_info(&info);
    unsigned i;

    if (status != 0) {
        return fail(L, status);
    }

    lua_newtable(L);

    lua_pushinteger(L, (lua_Integer)info.policy + 1);   /* Lua counts from 1 */
    lua_setfield(L, -2, "policy");

    lua_pushinteger(L, (lua_Integer)info.quantum);
    lua_setfield(L, -2, "quantum");

    lua_pushnumber(L, (lua_Number)info.quantum * 1000.0 / (lua_Number)info.tick_hz);
    lua_setfield(L, -2, "quantum_ms");

    lua_pushinteger(L, (lua_Integer)info.tick_hz);
    lua_setfield(L, -2, "tick_hz");

    lua_pushinteger(L, (lua_Integer)info.priorities);
    lua_setfield(L, -2, "bands");

    lua_newtable(L);

    for (i = 0; i < info.policies && i < SCHED_POLICY_MAX; i++) {
        lua_pushstring(L, info.name[i]);
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    lua_setfield(L, -2, "policies");

    /* Each band's name by its number, from 0 - the kernel's numbering, said
     * by the kernel, so nothing above keeps a list of its own. */
    lua_newtable(L);

    for (i = 0; i < 8; i++) {
        if (info.band[i][0] != '\0') {
            lua_pushstring(L, info.band[i]);
            lua_rawseti(L, -2, (lua_Integer)i);
        }
    }

    lua_setfield(L, -2, "band_names");

    return 1;
}

/*
 * `sys.sched_lane(cpu)` - what processor `cpu` ran (cores counted from 1, as
 * Lua counts): `{ ticks, switches, waits = { a band each, in counter ticks },
 * bands = a string of SCHED_LANE_TICKS bytes, the band at each tick, 255
 * for idle, the oldest at ticks % SCHED_LANE_TICKS + 1 }`. Nil for a core
 * that is not there. The Scheduler's "who ran" (`docs/scheduler.md` G2).
 */
static int l_sched_lane(lua_State *L)
{
    static struct sched_lane lane;      /* 600 bytes: not on a Lua stack's C frame */
    long cpu = (long)luaL_checkinteger(L, 1) - 1;
    long status = kosmos_sched_lane(cpu, &lane);
    int i;

    if (status != 0) {
        return fail(L, status);
    }

    lua_createtable(L, 0, 4);
    lua_pushinteger(L, (lua_Integer)lane.ticks);
    lua_setfield(L, -2, "ticks");
    lua_pushinteger(L, (lua_Integer)lane.switches);
    lua_setfield(L, -2, "switches");

    lua_createtable(L, 8, 0);

    for (i = 0; i < 8; i++) {
        lua_pushinteger(L, (lua_Integer)lane.wait_counter_max[i]);
        lua_rawseti(L, -2, i + 1);
    }

    lua_setfield(L, -2, "waits");
    lua_pushlstring(L, (const char *)lane.band, SCHED_LANE_TICKS);
    lua_setfield(L, -2, "bands");
    return 1;
}

/*
 * `sys.set_game(id, on)` - game mode for a child of this process, given or
 * taken back (`SCHED_SET_GAME`): its normal threads run in the game band
 * from their next turn. Refused for a process that is not this one's child;
 * the window manager is the parent of what it opens (`docs/scheduler.md` G3).
 */
static int l_set_game(lua_State *L)
{
    long id = (long)luaL_checkinteger(L, 1);
    long status = kosmos_sched_set(lua_toboolean(L, 2) ? SCHED_SET_GAME : SCHED_UNSET_GAME, id);

    if (status < 0) {
        return fail(L, status);
    }

    /* And the core it was given, counted from 1 as Monitor shows them, or
     * nothing when none was. */
    lua_pushboolean(L, 1);

    if (status > 0) {
        lua_pushinteger(L, (lua_Integer)status);
        return 2;
    }

    return 1;
}

/* `sys.set_quantum(ticks)` - how long a turn lasts. */
static int l_set_quantum(lua_State *L)
{
    long ticks = (long)luaL_checkinteger(L, 1);
    long status = kosmos_sched_set(SCHED_SET_QUANTUM, ticks);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * `sys.step_down(band)` - give up scheduling band, and never take one.
 *
 * Named for what it does rather than for the field it writes, because the
 * one thing a caller must understand is that it only goes one way. Asking
 * for a band at or above the current one is refused.
 *
 * `sys.scheduler().bands` says how many there are, and `band_names` what
 * each number is called - NORMAL is 2, GAME 3 and the compositor's DISPLAY
 * 4. `/Kosmos/Programs/spin.lua` is the caller this exists for.
 */
static int l_step_down(lua_State *L)
{
    long band = (long)luaL_checkinteger(L, 1);
    long status = kosmos_sched_set(SCHED_SET_MY_BAND, band);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * `sys.set_policy(n)` - which scheduler runs the machine, changed underneath
 * it. The runnable threads are moved across rather than dropped; see
 * `sched_switch_to`.
 */
static int l_set_policy(lua_State *L)
{
    long which = (long)luaL_checkinteger(L, 1) - 1;   /* Lua counts from 1 */
    long status = kosmos_sched_set(SCHED_SET_POLICY, which);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * What this process remembered about a capability it is dropping: the
 * mapping, taken down and forgotten. Called by `kosmos_cap_drop` itself
 * (`kosmos.h`), so a kit in this process that drops a region - the C Kit's
 * image, the Network Kit's buffers - forgets it here as `sys.release` does.
 */
void kosmos_cap_dropping(long cap)
{
    unsigned i;

    kosmos_lock(&mapped_lock);

    for (i = 0; i < mapped_count; i++) {
        if (mapped[i].cap == cap) {
            kosmos_share_unmap(mapped[i].at, mapped[i].bytes / 4096u);

            mapped[i] = mapped[mapped_count - 1];
            mapped_count--;
            break;
        }
    }

    kosmos_unlock(&mapped_lock);
}

static int l_release(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    long status;

    /*
     * The mapping goes first, and forgetting it is not optional - which is
     * why `kosmos_cap_drop` does it, through `kosmos_cap_dropping`, for
     * every caller in this process and not only this one.
     *
     * `region_of` caches by capability *index*, which was safe for exactly
     * as long as an index was never reused - which was until this function
     * existed. The moment a server gives a slot back, the next region to
     * arrive takes that number, and a cache that still holds the old
     * address hands the caller a different region entirely. The server then
     * writes its data into somebody else's pages, reads it back, and
     * reports success; the process that actually owned the buffer sees
     * zeroes. That cost an evening.
     *
     * Unmapped before the capability is dropped, because after the drop
     * this process may have no right to name those pages at all - and
     * because dropping first would leave a window where the pages could be
     * freed underneath a mapping this process still has.
     */
    status = kosmos_cap_drop(cap);

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/* `sys.region_write(cap, offset, data)` - bytes into the region. */
/*
 * **`sys.ring_push(cap, at, item)`: one item onto a ring in a region**, as
 * the other side's C reads it - `head`, `tail`, `count`, `item` bytes,
 * then the items (`vmmscreen.h`'s input ring is one). The item is written
 * before `head` is moved past it, with the barrier between, which Lua
 * cannot say; true, or false when the ring is full and nothing was written.
 */
static int l_ring_push(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    lua_Integer offset = luaL_checkinteger(L, 2);
    size_t len;
    const char *data = luaL_checklstring(L, 3, &len);
    uintptr_t at;
    size_t bytes;
    volatile uint32_t *r;
    uint32_t head, tail, count, item;

    if (!region_of(cap, &at, &bytes)) {
        lua_pushnil(L);
        lua_pushfstring(L, "that is not a region this process can map: %s", region_fail);
        return 2;
    }

    if (offset < 0 || offset % 4 != 0 || (size_t)offset + 16 > bytes) {
        return luaL_error(L, "ring_push: no ring at %d", (int)offset);
    }

    r = (volatile uint32_t *)(at + (uintptr_t)offset);
    count = r[2];
    item = r[3];

    if (count == 0 || item == 0 || len != item
        || (size_t)offset + 16 + (size_t)count * item > bytes) {
        return luaL_error(L, "ring_push: not a ring this item fits");
    }

    head = r[0];
    tail = __atomic_load_n(&r[1], __ATOMIC_ACQUIRE);

    if (head - tail >= count) {
        lua_pushboolean(L, 0);
        return 1;
    }

    memcpy((void *)(at + (uintptr_t)offset + 16 + (size_t)(head % count) * item), data, len);
    __atomic_store_n(&r[0], head + 1, __ATOMIC_RELEASE);
    lua_pushboolean(L, 1);
    return 1;
}

/*
 * `sys.ring_take(cap, at)`: the next item off a ring of the shape
 * `ring_push` writes, as a string. Returns false when the ring is empty.
 */
static int l_ring_take(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    lua_Integer offset = luaL_checkinteger(L, 2);
    uintptr_t at;
    size_t bytes;
    volatile uint32_t *r;
    uint32_t head, tail, count, item;

    if (!region_of(cap, &at, &bytes)) {
        lua_pushnil(L);
        lua_pushfstring(L, "that is not a region this process can map: %s", region_fail);
        return 2;
    }

    if (offset < 0 || offset % 4 != 0 || (size_t)offset + 16 > bytes) {
        return luaL_error(L, "ring_take: no ring at %d", (int)offset);
    }

    r = (volatile uint32_t *)(at + (uintptr_t)offset);
    count = r[2];
    item = r[3];
    tail = r[1];
    head = __atomic_load_n(&r[0], __ATOMIC_ACQUIRE);

    if (head == tail) {
        lua_pushboolean(L, 0);
        return 1;
    }

    if (count == 0 || item == 0 || (size_t)offset + 16 + (size_t)count * item > bytes) {
        return luaL_error(L, "ring_take: not a ring");
    }

    lua_pushlstring(L, (const char *)(at + (uintptr_t)offset + 16 + (size_t)(tail % count) * item),
                    item);
    __atomic_store_n(&r[1], tail + 1, __ATOMIC_RELEASE);
    return 1;
}

static int l_region_write(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    lua_Integer offset = luaL_checkinteger(L, 2);
    size_t len;
    const char *data = luaL_checklstring(L, 3, &len);
    uintptr_t at;
    size_t bytes;

    if (!region_of(cap, &at, &bytes)) {
        lua_pushnil(L);
        lua_pushfstring(L, "that is not a region this process can map: %s", region_fail);
        return 2;
    }

    /* Bounds first, and against the region's real size rather than against
     * what the caller believes it is. This is the one place a mistake
     * writes over memory another process is reading. */
    if (offset < 0 || (size_t)offset > bytes || len > bytes - (size_t)offset) {
        lua_pushnil(L);
        lua_pushstring(L, "that would write past the end of the region");
        return 2;
    }

    memcpy((void *)(at + (uintptr_t)offset), data, len);

    lua_pushinteger(L, (lua_Integer)len);
    return 1;
}

/*
 * `sys.profile(op, ...)` - where every processor is, a tick at a time
 * (`kernel/profile.c`), for a process spawned with `SPAWN_PROFILE`.
 *
 *   sys.profile("start")               -> true, or nil and why
 *   sys.profile("read", region, at)    -> samples drained into the region
 *                                         from byte `at`, as many as fit
 *   sys.profile("lost")                -> samples a full ring dropped
 *   sys.profile("syscalls")            -> { [number] = { calls, ticks } }
 *                                         for each syscall made so far
 *   sys.profile("stop")                -> true
 *
 * **Into a region and never into Lua**: a sample is sixteen bytes and a
 * profile of eight processors is two thousand of them a second, which as
 * strings or tables would put the collector in the thing measuring it. The
 * region is written to a file whole, and read on the Mac.
 */
static int profile_refused(lua_State *L, long r)
{
    lua_pushnil(L);

    switch (r) {
    case SYS_ERR_DENIED:
        lua_pushstring(L, "this program may not profile: its header says "
                          "`kosmos: needs profile`, and whoever started it "
                          "has to hold that too");
        break;
    case SYS_ERR_BUSY:
        lua_pushstring(L, "another program is profiling");
        break;
    case SYS_ERR_NO_ROOM:
        lua_pushstring(L, "no memory for the processors' rings");
        break;
    default:
        lua_pushfstring(L, "the kernel refused, error %d", (int)r);
        break;
    }

    return 2;
}

/*
 * `sys.entropy(n)` - `n` bytes of the hardware's randomness, 1 to 256, as a
 * string; nil and why when the machine has no source or the kernel retired
 * it. For diagnosis and the test: a program that wants random bytes wants
 * `crypto.random`, a generator seeded from this, in C.
 */
static int l_entropy(lua_State *L)
{
    lua_Integer n = luaL_checkinteger(L, 1);
    char bytes[256];
    long r;

    if (n < 1 || n > (lua_Integer)sizeof(bytes)) {
        return luaL_error(L, "sys.entropy: 1 to 256 bytes, not %d", (int)n);
    }

    r = kosmos_entropy(bytes, (unsigned long)n);

    if (r != (long)n) {
        return fail(L, r < 0 ? r : SYS_ERR_NO_DEVICE);
    }

    lua_pushlstring(L, bytes, (size_t)n);
    memset(bytes, 0, sizeof(bytes));
    return 1;
}

/* sys.clock_set(seconds, ns): sets the wall clock. True, or nil and why. */
static int l_clock_set(lua_State *L)
{
    lua_Integer s = luaL_checkinteger(L, 1);
    lua_Integer ns = luaL_optinteger(L, 2, 0);
    long r;

    if (s < 0 || ns < 0) {
        return fail(L, SYS_ERR_RANGE);
    }

    r = kosmos_clock_set((unsigned long)s, (unsigned long)ns);

    if (r != 0) {
        return fail(L, r);
    }

    lua_pushboolean(L, 1);
    return 1;
}

static int l_profile(lua_State *L)
{
    static const char *const ops[] = { "start", "read", "lost", "stop",
                                       "syscalls", NULL };
    static const unsigned long codes[] = { PROFILE_START, PROFILE_READ,
                                           PROFILE_LOST, PROFILE_STOP,
                                           PROFILE_SYSCALLS };
    int which = luaL_checkoption(L, 1, NULL, ops);
    struct profile_sample *out = NULL;
    unsigned long room = 0;
    long r;

    /* Sixty-odd small numbers, once, after the samples: a table is right. */
    if (codes[which] == PROFILE_SYSCALLS) {
        struct profile_syscall costs[SYS_MAX];
        long n = kosmos_profile(PROFILE_SYSCALLS, costs, SYS_MAX);

        if (n < 0) {
            return profile_refused(L, n);
        }

        lua_createtable(L, 0, 16);

        for (long k = 0; k < n; k++) {
            if (costs[k].calls == 0) {
                continue;
            }

            lua_createtable(L, 0, 2);
            lua_pushinteger(L, (lua_Integer)costs[k].calls);
            lua_setfield(L, -2, "calls");
            lua_pushinteger(L, (lua_Integer)costs[k].counter_ticks);
            lua_setfield(L, -2, "ticks");
            lua_rawseti(L, -2, (lua_Integer)k);
        }

        return 1;
    }

    if (codes[which] == PROFILE_READ) {
        long cap = (long)luaL_checkinteger(L, 2);
        lua_Integer at = luaL_optinteger(L, 3, 0);
        uintptr_t base;
        size_t bytes;

        if (!region_of(cap, &base, &bytes)) {
            lua_pushnil(L);
            lua_pushfstring(L, "that is not a region this process can map: %s",
                            region_fail);
            return 2;
        }

        if (at < 0 || (size_t)at > bytes || at % (lua_Integer)sizeof *out != 0) {
            lua_pushnil(L);
            lua_pushstring(L, "a sample starts inside the region, on a "
                              "multiple of sixteen bytes");
            return 2;
        }

        out = (struct profile_sample *)(base + (uintptr_t)at);
        room = (bytes - (size_t)at) / sizeof *out;
    }

    r = kosmos_profile(codes[which], out, room);

    if (r < 0) {
        return profile_refused(L, r);
    }

    if (codes[which] == PROFILE_START || codes[which] == PROFILE_STOP) {
        lua_pushboolean(L, 1);
    } else {
        lua_pushinteger(L, (lua_Integer)r);
    }

    return 1;
}

/* `sys.region_read(cap, offset, bytes)` - and back out again. */
static int l_region_read(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    lua_Integer offset = luaL_checkinteger(L, 2);
    lua_Integer want = luaL_checkinteger(L, 3);
    uintptr_t at;
    size_t bytes;

    if (!region_of(cap, &at, &bytes)) {
        lua_pushnil(L);
        lua_pushfstring(L, "that is not a region this process can map: %s", region_fail);
        return 2;
    }

    if (offset < 0 || want < 0 || (size_t)offset > bytes
        || (size_t)want > bytes - (size_t)offset) {
        lua_pushnil(L);
        lua_pushstring(L, "that would read past the end of the region");
        return 2;
    }

    lua_pushlstring(L, (const char *)(at + (uintptr_t)offset), (size_t)want);
    return 1;
}

/*
 * `sys.region_load32(cap, offset)` - one 32-bit word of a region, little-
 * endian and aligned, read with acquire (`roadmap.md` 6zg).
 *
 * For a ring another process writes: it fills a slot and then publishes
 * its index with release, and a reader that loads the index with acquire
 * sees the slot whole. `region_read` is a plain copy and orders nothing, so
 * on a machine whose cores reorder loads - an ARM one - a reader that took
 * the index with it could read a slot from before the writer filled it.
 */
static int l_region_load32(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    lua_Integer offset = luaL_checkinteger(L, 2);
    uintptr_t at;
    size_t bytes;

    if (!region_of(cap, &at, &bytes)) {
        lua_pushnil(L);
        lua_pushfstring(L, "that is not a region this process can map: %s", region_fail);
        return 2;
    }

    if (offset < 0 || (offset & 3) != 0 || (size_t)offset > bytes - 4) {
        lua_pushnil(L);
        lua_pushstring(L, "that is not an aligned word inside the region");
        return 2;
    }

    lua_pushinteger(L, (lua_Integer)__atomic_load_n(
        (const uint32_t *)(at + (uintptr_t)offset), __ATOMIC_ACQUIRE));
    return 1;
}

/*
 * **A program's image, from a file** (`docs/elf.md` step 4).
 *
 * `sys.elf_plan(first, file_len [, head])` - what a program's ELF says, from
 * its first bytes: `{ length, head, segments = { { offset, at, size } } }`,
 * or nil and the rule it broke (`elfimage.c`). Given the sixteen bytes at
 * `head` as well, Kosmos's header is checked too, and the plan is final.
 *
 * `sys.region_copy(to, to_at, from, from_at, bytes)` - bytes from one
 * region to another, both mapped once and kept, so a launcher moves a
 * program's image a window at a time without a byte of it passing through
 * Lua.
 *
 * `sys.spawn_image(region, length, role, caps, flags)` - `sys.spawn`, from
 * the image in that region rather than this process's own.
 */
static const struct elfimage_want *this_machine(void)
{
    static const struct elfimage_want want = {
#if defined(__aarch64__)
        ELFIMAGE_AARCH64,
#else
        ELFIMAGE_X86_64,
#endif
        (uint64_t)USER_TEXT, (uint64_t)(USER_HEAP - USER_TEXT)
    };

    return &want;
}

static int l_elf_plan(lua_State *L)
{
    size_t n, hn = 0;
    const unsigned char *first = (const unsigned char *)luaL_checklstring(L, 1, &n);
    lua_Integer file_len = luaL_checkinteger(L, 2);
    const unsigned char *head = (const unsigned char *)luaL_optlstring(L, 3, NULL, &hn);
    struct elfimage_plan plan;
    const char *why;
    unsigned i;

    if (file_len < 0) {
        lua_pushnil(L);
        lua_pushstring(L, "a file shorter than nothing");
        return 2;
    }

    why = elfimage_plan(first, n, (uint64_t)file_len, this_machine(), &plan);

    if (why == NULL && head != NULL) {
        why = (hn < 16) ? "no Kosmos header at its start" : elfimage_head(head, &plan);
    }

    if (why != NULL) {
        lua_pushnil(L);
        lua_pushstring(L, why);
        return 2;
    }

    lua_createtable(L, 0, 3);
    lua_pushinteger(L, (lua_Integer)plan.length);
    lua_setfield(L, -2, "length");
    lua_pushinteger(L, (lua_Integer)plan.head);
    lua_setfield(L, -2, "head");
    lua_createtable(L, (int)plan.count, 0);

    for (i = 0; i < plan.count; i++) {
        lua_createtable(L, 0, 3);
        lua_pushinteger(L, (lua_Integer)plan.segment[i].offset);
        lua_setfield(L, -2, "offset");
        lua_pushinteger(L, (lua_Integer)plan.segment[i].at);
        lua_setfield(L, -2, "at");
        lua_pushinteger(L, (lua_Integer)plan.segment[i].size);
        lua_setfield(L, -2, "size");
        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    lua_setfield(L, -2, "segments");
    return 1;
}

static int l_region_copy(lua_State *L)
{
    long to = (long)luaL_checkinteger(L, 1);
    lua_Integer to_at = luaL_checkinteger(L, 2);
    long from = (long)luaL_checkinteger(L, 3);
    lua_Integer from_at = luaL_checkinteger(L, 4);
    lua_Integer bytes = luaL_checkinteger(L, 5);
    uintptr_t to_base, from_base;
    size_t to_bytes, from_bytes;

    if (!region_of(to, &to_base, &to_bytes) || !region_of(from, &from_base, &from_bytes)) {
        lua_pushnil(L);
        lua_pushfstring(L, "that is not a region this process can map: %s", region_fail);
        return 2;
    }

    /* Both ends against the regions' real sizes, as `region_write` is. */
    if (bytes < 0 || to_at < 0 || from_at < 0
        || (size_t)to_at > to_bytes || (size_t)bytes > to_bytes - (size_t)to_at
        || (size_t)from_at > from_bytes || (size_t)bytes > from_bytes - (size_t)from_at) {
        lua_pushnil(L);
        lua_pushstring(L, "that would copy past the end of a region");
        return 2;
    }

    memmove((void *)(to_base + (uintptr_t)to_at),
            (const void *)(from_base + (uintptr_t)from_at), (size_t)bytes);
    lua_pushinteger(L, bytes);
    return 1;
}

static int l_spawn_image(lua_State *L)
{
    struct spawn_image req;
    unsigned long n = 0;
    int *caps;
    long id;

    memset(&req, 0, sizeof req);
    req.region = (int64_t)luaL_checkinteger(L, 1);
    req.length = (uint64_t)luaL_checkinteger(L, 2);
    req.arg = (uint64_t)luaL_checkinteger(L, 3);
    req.flags = (uint64_t)luaL_optinteger(L, 5, 0);

    /* Capabilities as an array, in the order the child will see them, as
     * `sys.spawn` takes them. */
    caps = spawn_caps(L, 4, &n);

    req.caps = (uint64_t)(uintptr_t)caps;
    req.ncaps = n;
    id = kosmos_spawn_image(&req);

    if (id < 0) {
        lua_pushnil(L);
        lua_pushstring(L, id == SYS_ERR_NOT_IMAGE ? "not an image the kernel accepts"
                          : id == SYS_ERR_DENIED ? "this process does not hold that"
                          : "no room to start it");
        return 2;
    }

    lua_pushinteger(L, (lua_Integer)id);
    return 1;
}

static int l_memory_size(lua_State *L)
{
    long pages = kosmos_mem_size((long)luaL_checkinteger(L, 1));

    if (pages < 0) {
        return fail(L, pages);
    }

    lua_pushinteger(L, (lua_Integer)pages);
    return 1;
}

/*
 * `sys.boot(name)` - a string the machine was started with, or nil.
 *
 *   qemu ... -fw_cfg name=opt/kosmos/boot,string=wm
 *   sys.boot("opt/kosmos/boot")   -->  "wm"
 *
 * How a machine is told what to do without being rebuilt.
 */
static int l_boot_option(lua_State *L)
{
    const char *name = luaL_checkstring(L, 1);
    char value[128];
    long n = kosmos_boot_option(name, value, sizeof(value));

    if (n <= 0) {
        lua_pushnil(L);
        return 1;
    }

    lua_pushlstring(L, value, (size_t)n);
    return 1;
}

/*
 * `sys.pointer_speed([units])` - how far the pointer moves per count.
 *
 * With no argument it asks; with one it sets and answers what it set. Zero
 * comes back on a board whose pointer is absolute, where there is nothing
 * for a gain to multiply.
 *
 * A device setting rather than an input operation, which is why it is not
 * behind the console the way `sys.pointer` is: a program run from a shell
 * has no console of its own and should still be able to say the TrackPoint
 * is too slow.
 */
static int l_pointer_speed(lua_State *L)
{
    long units = (long)luaL_optinteger(L, 1, 0);

    if (units < 0) { units = 0; }

    lua_pushinteger(L, kosmos_pointer_speed((unsigned)units));
    return 1;
}

/*
 * `sys.firmware(n)` - the n-th of the firmware's AML tables, from 1, as one
 * string whose first four bytes say which it is: "DSDT" or "SSDT". nil past
 * the last, which on a board with no ACPI is every n.
 *
 * A page at a time, so a table of more than one page is read across the
 * seams between reads - which `run_x86.py`'s table is sized to cross.
 */
static int l_firmware(lua_State *L)
{
    lua_Integer n = luaL_checkinteger(L, 1);
    unsigned long at = 0;
    luaL_Buffer b;

    if (n < 1) {
        lua_pushnil(L);
        return 1;
    }

    luaL_buffinit(L, &b);

    for (;;) {
        char *space = luaL_prepbuffsize(&b, 4096);
        long got = kosmos_firmware((unsigned long)(n - 1), at, space, 4096);

        if (got == SYS_ERR_NO_DEVICE) {
            lua_pushnil(L);
            return 1;
        }

        if (got < 0) {
            return fail(L, got);
        }

        if (got == 0) {
            break;
        }

        luaL_addsize(&b, (size_t)got);
        at += (unsigned long)got;
    }

    luaL_pushresult(&b);
    return 1;
}

/*
 * `sys.log([bytes])` - what this machine has printed, most recent last.
 *
 * The kernel keeps a ring of everything that went through `kputc`, which is
 * its own output *and* every process's, because a process prints by asking
 * the console server and the console server calls `sys.write`. One place,
 * in order, which is what the serial line has and the screen does not.
 */
static int l_log(lua_State *L)
{
    luaL_Buffer b;
    long want = (long)luaL_optinteger(L, 1, 8192);
    char *space;
    long n;

    /* The whole ring, at most. `CONSOLE_LOG_BYTES` is the kernel's number
     * and this is the userland copy of it; the syscall caps against the
     * real one, so a mismatch here costs a short read rather than a fault. */
    if (want > 262144) { want = 262144; }
    if (want < 0)     { want = 0; }

    /*
     * The Lua heap, not a static buffer.
     *
     * A `static char[8192]` here lives in the image, and the image is not
     * writable as far as the kernel is concerned - `process_may_write`
     * refuses it - so the syscall returned a fault, `sys.log` raised, and
     * the application died leaving its window behind, which the compositor
     * owns and kept drawing. A window with nothing in it and no error
     * anywhere.
     *
     * `luaL_Buffer` puts it on the heap, which is writable and which the
     * collector already accounts for.
     */
    space = luaL_buffinitsize(L, &b, (size_t)want);
    n = kosmos_log(space, (unsigned long)want);

    if (n < 0) {
        luaL_pushresultsize(&b, 0);
        lua_pop(L, 1);
        return fail(L, n);
    }

    luaL_pushresultsize(&b, (size_t)n);
    return 1;
}

static int l_build(lua_State *L)
{
    lua_createtable(L, 0, 5);

#define PUTS(k, v) do { lua_pushstring(L, (v)); \
                        lua_setfield(L, -2, (k)); } while (0)

    PUTS("name", kosmos_name);

    /* The kernel's own name, separately. Kosmos is the operating system -
     * servers, a desktop, a userland - and Nebula is the microkernel under
     * it. They were one name for a long time, which made "the kernel does
     * not know what a file is" harder to say than it needed to be. */
    PUTS("kernel", kernel_name);
    PUTS("version", kosmos_version);
    PUTS("build", kosmos_build);
    PUTS("date", kosmos_date);
    PUTS("platform", kosmos_platform);

#undef PUTS

    return 1;
}

/*
 * `sys.wait_input(ticks)` - scheduler ticks, not the counter.
 *
 * The one place in this binding where the unit is not the one `sys.ticks()`
 * hands out, because it is the only clock that can interrupt a sleep.
 */
static int l_wait_input(lua_State *L)
{
    long status = kosmos_wait_input((unsigned long)luaL_checkinteger(L, 1));

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

static int l_kill(lua_State *L)
{
    long status = kosmos_kill((unsigned long)luaL_checkinteger(L, 1));

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

/*
 * `sys.screen()` - is there a screen, and how big.
 *
 * The counterpart of `sys.disk()`, and it exists for the same reason: init
 * has to decide whether to ask for a grant, and asking for one the machine
 * cannot give is refused - which killed the whole boot the first time it
 * happened with the disk. A machine with no display is a supported way to
 * run, so this is how a caller finds out before asking.
 *
 * It answers about *this* process, because that is the only thing the
 * kernel will tell anyone: the screen is held, not observed.
 */
static int l_screen_info(lua_State *L)
{
    struct screen_info info;

    if (kosmos_screen(&info) < 0) {
        lua_pushnil(L);
        lua_pushstring(L, "there is no screen");
        return 2;
    }

    lua_newtable(L);

    lua_pushinteger(L, (lua_Integer)info.width);
    lua_setfield(L, -2, "width");
    lua_pushinteger(L, (lua_Integer)info.height);
    lua_setfield(L, -2, "height");

    return 1;
}

static int l_screen_take(lua_State *L)
{
    long status = kosmos_screen_take(lua_toboolean(L, 1));

    if (status != 0) {
        return fail(L, status);
    }

    lua_pushboolean(L, 1);
    return 1;
}

static int l_pointer(lua_State *L)
{
    struct pointer_info info;
    long status = kosmos_pointer(&info);

    if (status != 0) {
        return fail(L, status);
    }

#define PUT(name, value) do {                       \
        lua_pushinteger(L, (lua_Integer)(value));   \
        lua_setfield(L, -2, (name));                \
    } while (0)

    lua_createtable(L, 0, 9);
    PUT("x", info.x);
    PUT("y", info.y);
    PUT("min_x", info.min_x);
    PUT("max_x", info.max_x);
    PUT("min_y", info.min_y);
    PUT("max_y", info.max_y);
    PUT("buttons", info.buttons);
    PUT("wheel", info.wheel);
    PUT("dx", info.dx);
    PUT("dy", info.dy);

#undef PUT

    lua_pushboolean(L, info.moved != 0);
    lua_setfield(L, -2, "moved");

    return 1;
}

/*
 * What the board found on its bus, and which of it has a driver.
 *
 * A list rather than a count, because the interesting row is the one with
 * `claimed` false: a device that is physically there and that nothing in
 * this system drives. Every other device question here answers presence,
 * and presence alone reads a machine with an unclaimed card exactly like a
 * machine with no card - which is how `machine` came to print "no card"
 * beside a boot log that had found one.
 *
 * The numbers go out as the bus reported them and this function decodes
 * none of them, which is `cpu_raw`'s division applied to a different set:
 * turning 0x1af4:0x1041 into "virtio-net" is a table, and a table belongs
 * where somebody can read it.
 */
/*
 * `sys.cpuload()` - what each processor has been doing, since boot.
 *
 * Not `sys.cpus`, which would sit confusingly beside `sys.info().cpus` -
 * that is the *count* and this is the detail.
 *
 * An array of `{ index, idle, busy, user_counter, kernel_counter,
 * held_off_counter, clock_actual, clock_reference, speed_leaning, temp_c }`,
 * one per core - the last two only where they are known: `idle` and `busy` in scheduler ticks,
 * and busy split into a thread's own time and the kernel's in the counter's
 * units (`sys.info()`'s `counter_hz`), which the names say because the two
 * clocks differ; and how long the core's ticks were held off, in the same
 * units - the machine stopping, never the scheduler (`roadmap.md` 4i-f).
 * **Not a
 * percentage**, for the reason every other counter here is not one: a
 * percentage is the difference between two readings, and only the caller
 * knows how far apart it wants them.
 *
 * The machine's *total* is still `/Devices/kernel`'s `idle_ticks` and
 * `busy_ticks`, and four programs read it. This is the split, and it exists
 * because a total cannot answer the question SMP raises: one core pinned
 * and three asleep sums to the same number as four cores at a quarter each,
 * and those are opposite machines.
 *
 * Straight from `sysinfo` rather than through `/Devices/kernel`, exactly as
 * `sys.bus` is and for the same reason - it is an array, and the table
 * protocol a device node speaks is for flat facts.
 */
static int l_cpuload(lua_State *L)
{
    struct sysinfo info;
    unsigned i;

    if (kosmos_sysinfo(&info) != 0) {
        lua_pushnil(L);
        return 1;
    }

    lua_createtable(L, (int)info.cpus, 0);

    for (i = 0; i < info.cpus && i < CPUS_MAX; i++) {
        lua_createtable(L, 0, 11);

        lua_pushinteger(L, (lua_Integer)i);
        lua_setfield(L, -2, "index");

        lua_pushinteger(L, (lua_Integer)info.cpu[i].idle_ticks);
        lua_setfield(L, -2, "idle");

        lua_pushinteger(L, (lua_Integer)info.cpu[i].busy_ticks);
        lua_setfield(L, -2, "busy");

        lua_pushinteger(L, (lua_Integer)info.cpu[i].user_counter);
        lua_setfield(L, -2, "user_counter");

        lua_pushinteger(L, (lua_Integer)info.cpu[i].kernel_counter);
        lua_setfield(L, -2, "kernel_counter");

        lua_pushinteger(L, (lua_Integer)info.cpu[i].held_off_counter);
        lua_setfield(L, -2, "held_off_counter");

        lua_pushinteger(L, (lua_Integer)info.cpu[i].clock_actual);
        lua_setfield(L, -2, "clock_actual");

        lua_pushinteger(L, (lua_Integer)info.cpu[i].clock_reference);
        lua_setfield(L, -2, "clock_reference");

        if (info.cpu[i].speed_leaning >= 0) {
            lua_pushinteger(L, (lua_Integer)info.cpu[i].speed_leaning);
            lua_setfield(L, -2, "speed_leaning");
        }

        if (info.cpu[i].temp_c != HEAT_NONE) {
            lua_pushinteger(L, (lua_Integer)info.cpu[i].temp_c);
            lua_setfield(L, -2, "temp_c");
        }

        lua_rawseti(L, -2, (lua_Integer)i + 1);
    }

    return 1;
}

static int l_bus(lua_State *L)
{
    struct sysinfo info;
    unsigned i;

    if (kosmos_sysinfo(&info) != 0) {
        lua_pushnil(L);
        return 1;
    }

    lua_createtable(L, (int)info.bus_count, 0);

    for (i = 0; i < info.bus_count && i < BUS_DEVICES_MAX; i++) {
        lua_createtable(L, 0, 5);

        lua_pushinteger(L, (lua_Integer)(info.bus[i].id >> 16));
        lua_setfield(L, -2, "vendor");
        lua_pushinteger(L, (lua_Integer)(info.bus[i].id & 0xFFFF));
        lua_setfield(L, -2, "device");
        lua_pushinteger(L, (lua_Integer)info.bus[i].class_code);
        lua_setfield(L, -2, "class");
        lua_pushinteger(L, (lua_Integer)info.bus[i].where);
        lua_setfield(L, -2, "where");
        lua_pushboolean(L, info.bus[i].claimed != 0);
        lua_setfield(L, -2, "claimed");

        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }

    /* And how many the board found, which is more than the list holds on a
     * machine with more devices than `BUS_DEVICES_MAX`. */
    lua_pushinteger(L, (lua_Integer)info.bus_found);
    return 2;
}

static int l_programs(lua_State *L)
{
    lua_pushstring(L, programs_lua);
    return 1;
}

static int l_libraries(lua_State *L)
{
    lua_pushstring(L, libraries_lua);
    return 1;
}

/*
 * The kits, each in its own file, each building its own table.
 *
 * `sys.kit(name)` is the door and it is deliberately dull: `use` turns
 * `/Kosmos/Kits/pdf` into a call to it, so a kit is reached the way a library is,
 * through the namespace, and nothing has to know which of the two it got.
 *
 * **A kit is never also a global.** Doom's, Quake's and the Super
 * Nintendo's were, set by `gfx.c` in every Lua state, and a global named
 * after a program hides that program from the prompt - `snes --scale 3`
 * printed a table. So a build function leaves its table on the stack and
 * does nothing else: `make test` searches the C for `lua_setglobal`, and
 * the display harness walks `/bin` against the shell's environment and
 * checks that every kit listed here comes back a table (`testing.md`
 * §18.40).
 */
void kosmos_compress_kit(lua_State *L);
/* Lua states on threads of this process (`docs/nowait.md` N2). Weak, so an
 * image that does not link `user/kits/thread/` says there is no such kit. */
void kosmos_thread_kit(lua_State *L) __attribute__((weak));
void kosmos_debug_kit(lua_State *L);
void kosmos_pdf_kit(lua_State *L);
void kosmos_gl_kit(lua_State *L);
void kosmos_console_kit(lua_State *L);
void kosmos_mp3_kit(lua_State *L);
void kosmos_record_kit(lua_State *L);
void kosmos_game_kit(lua_State *L);
void kosmos_3d_kit(lua_State *L);
void kosmos_synth_kit(lua_State *L);
void kosmos_playback_kit(lua_State *L);
void kosmos_net_kit(lua_State *L);
void kosmos_crypto_kit(lua_State *L);
void kosmos_ssh_kit(lua_State *L);
void kosmos_vt_kit(lua_State *L);
void kosmos_compute_kit(lua_State *L);
void kosmos_fractal_kit(lua_State *L);
void kosmos_window_kit(lua_State *L);
/* The C Kit, TinyCC, in the full image alone (`docs/tinycc.md`, C3). */
void kosmos_tcc_kit(lua_State *L) __attribute__((weak));

/*
 * **A project's own C** (`docs/tinycc.md`, C6): what `KOSMOS_KIT(name)` in
 * `kosmos_kit.h` defines, in an image the C Kit built - its name and its
 * kit, reached as `use("name.elf")` as Doom's is. Weak, so every other
 * image is unchanged by it. A test's image names its kit the same way
 * (`user/kits/formattest/`), so a new one does not edit this file.
 */
void kosmos_project_kit(lua_State *L) __attribute__((weak));
extern const char kosmos_project_name[] __attribute__((weak));
void kosmos_tls_kit(lua_State *L);
/*
 * **The kits a program brings in an image of its own** (`docs/elf.md`):
 * declared weak, so an image that does not link one has a null here and
 * `sys.kit` says there is no such kit - and this file is compiled once for
 * every image, the system's and each program's, rather than once a set of
 * kits. Linked in, they are what they always were.
 */
void kosmos_map_kit(lua_State *L);
void kosmos_series_kit(lua_State *L);
void kosmos_mail_kit(lua_State *L);
void kosmos_irc_kit(lua_State *L);
void kosmos_spell_kit(lua_State *L);
void kosmos_folder_kit(lua_State *L);
void kosmos_xml_kit(lua_State *L);
void kosmos_svg_kit(lua_State *L);
void kosmos_doom_kit(lua_State *L) __attribute__((weak));
void kosmos_quake_kit(lua_State *L) __attribute__((weak));
void kosmos_quake3_kit(lua_State *L) __attribute__((weak));
void kosmos_snes_kit(lua_State *L) __attribute__((weak));
void kosmos_apptest_kit(lua_State *L) __attribute__((weak));
void kosmos_syscalltest_kit(lua_State *L) __attribute__((weak));
void kosmos_cxxtest_kit(lua_State *L) __attribute__((weak));
void kosmos_posixtest_kit(lua_State *L) __attribute__((weak));
void kosmos_icutest_kit(lua_State *L) __attribute__((weak));
void kosmos_wtftest_kit(lua_State *L) __attribute__((weak));
void kosmos_llvmtest_kit(lua_State *L) __attribute__((weak));
void kosmos_mesatest_kit(lua_State *L) __attribute__((weak));
void kosmos_vulkantest_kit(lua_State *L) __attribute__((weak));
void kosmos_k3dvk_kit(lua_State *L) __attribute__((weak));
void kosmos_anvtest_kit(lua_State *L) __attribute__((weak));
void kosmos_vkcts_kit(lua_State *L) __attribute__((weak));
void kosmos_jsc_kit(lua_State *L) __attribute__((weak));
void kosmos_picturetest_kit(lua_State *L) __attribute__((weak));
void kosmos_texttest_kit(lua_State *L) __attribute__((weak));
void kosmos_sqltest_kit(lua_State *L) __attribute__((weak));
void kosmos_xmltest_kit(lua_State *L) __attribute__((weak));
void kosmos_ssltest_kit(lua_State *L) __attribute__((weak));
void kosmos_curltest_kit(lua_State *L) __attribute__((weak));
void kosmos_skiatest_kit(lua_State *L) __attribute__((weak));
void kosmos_webcoretest_kit(lua_State *L) __attribute__((weak));
void kosmos_webkit2test_kit(lua_State *L) __attribute__((weak));
void kosmos_webkit_kit(lua_State *L) __attribute__((weak));
void kosmos_media_kit(lua_State *L) __attribute__((weak));
void kosmos_picture_kit(lua_State *L) __attribute__((weak));
void kosmos_canvas_kit(lua_State *L) __attribute__((weak));

/*
 * `own`: **an application's own C, in its own image** (`docs/elf.md` step
 * 5), reached as `use("doom.elf")` and never as `/Kosmos/Kits/doom` -
 * "/Kosmos/Kits holds only what Kosmos ships". Doom, Quake and the Super
 * Nintendo are all of that shape now: applications installed in
 * `/Home/Apps`, each with an image of its own that `make apps` links.
 */
static const struct {
    const char *name;
    void      (*build)(lua_State *L);
    int         own;
} kits[] = {
    { "compress", kosmos_compress_kit, 0 },
    /* A Lua state on a thread of its own, and `window:ask` on it
     * (`docs/nowait.md` N2, N3). */
    { "thread",   kosmos_thread_kit, 0 },
    /* A function's name from an address (`docs/debug.md`). */
    { "debug",    kosmos_debug_kit, 0 },
    { "pdf",      kosmos_pdf_kit, 0 },
    { "gl",       kosmos_gl_kit, 0 },
    { "console",  kosmos_console_kit, 0 },
    { "mp3",      kosmos_mp3_kit, 0 },
    { "record",   kosmos_record_kit, 0 },
    { "game",     kosmos_game_kit, 0 },
    { "3d",       kosmos_3d_kit, 0 },
    /* Groove's sound: PulseMusic's engine in C, on a thread (6zh). */
    { "synth",    kosmos_synth_kit, 0 },
    /* A song's or a film's sound, on a thread in the audio band
     * (`docs/playback.md`). */
    { "playback", kosmos_playback_kit, 0 },
    { "network",  kosmos_net_kit, 0 },
    /* Encryption, in C and nowhere else: VNC's DES first (`crypto.c`). */
    { "crypto",   kosmos_crypto_kit, 0 },
    /* TLS, BearSSL's, on a Network Kit connection (`user/kits/tls/`). */
    { "tls",      kosmos_tls_kit, 0 },
    /* SSH, a server's and a client's, on a Network Kit connection
     * (`docs/ssh.md`). */
    { "ssh",      kosmos_ssh_kit, 0 },
    /* xterm's escape sequences into a grid, for the Terminal (S7). */
    { "vt",       kosmos_vt_kit, 0 },
    /* Programs of their own on the GPU's execution units (`docs/compute.md`). */
    { "compute",  kosmos_compute_kit, 0 },
    /* GPU Fractal's processor half, beside the GPU's (`docs/compute.md` C4). */
    { "fractal",  kosmos_fractal_kit, 0 },
    /* A window from C: its door is `kosmos_window.h` (`docs/windowkit.md`). */
    { "window",   kosmos_window_kit, 0 },
    /* C, compiled inside Kosmos into a program file (`docs/tinycc.md`). */
    { "tcc",      kosmos_tcc_kit, 0 },
    /* Maps' regions and tiles, drawn through gfx's paths (`docs/maps.md`). */
    { "map",      kosmos_map_kit, 0 },
    /* A history of numbers kept and drawn in C (`docs/sysmonitor.md` S1). */
    { "series",   kosmos_series_kit, 0 },
    /* A message read: MIME, its encodings and charsets (`docs/mail.md`). */
    { "mail",     kosmos_mail_kit, 0 },
    { "irc",      kosmos_irc_kit, 0 },
    /* Spelling: a language's word graph, read where it lies (`docs/office.md` O3). */
    { "spell",    kosmos_spell_kit, 0 },
    /* A folder's rows sorted and filtered (`docs/openpanel.md` O3). */
    { "folder",   kosmos_folder_kit, 0 },
    /* XML read as events, names in the caller's prefixes: expat
     * (`docs/office.md` O7), what opens Word's files. */
    { "xml",      kosmos_xml_kit, 0 },
    /* An SVG file read once and drawn at any size (`roadmap.md` SV1). */
    { "svg",      kosmos_svg_kit, 0 },
    /* Each in its own image - `doom.elf`, `quake.elf`, `snes.elf` - and in
     * none of the system's. runtime/upstream/doom's README says what Doom
     * makes of an image's licence. */
    { "doom",     kosmos_doom_kit, 1 },
    { "quake",    kosmos_quake_kit, 1 },
    /* Quake III Arena, Quake3e on Vulkan (`docs/quake3e.md`). */
    { "quake3",   kosmos_quake3_kit, 1 },
    { "snes",     kosmos_snes_kit, 1 },
    /* In no image but its own: the loader's test (`docs/elf.md`). */
    { "apptest",  kosmos_apptest_kit, 1 },
    /* Random input for every system call (`docs/security.md` X1). */
    { "syscalltest", kosmos_syscalltest_kit, 1 },
    /* C++ on Kosmos, in no image but its own (`docs/webkit.md` W1d). */
    { "cxxtest",  kosmos_cxxtest_kit, 1 },
    /* The POSIX layer, in no image but its own (`docs/w3.md`). */
    { "posixtest", kosmos_posixtest_kit, 1 },
    /* ICU, in no image but its own (`docs/w4.md` W4b). */
    { "icutest",  kosmos_icutest_kit, 1 },
    /* WTF, WebKit's foundation, in no image but its own (`docs/w4.md` W4c). */
    { "wtftest",  kosmos_wtftest_kit, 1 },
    /* LLVM - its back ends and the ORC JIT - in no image but its test's
     * (`docs/gpu3d.md` G1). */
    { "llvmtest", kosmos_llvmtest_kit, 1 },
    { "mesatest", kosmos_mesatest_kit, 1 },
    { "vulkantest", kosmos_vulkantest_kit, 1 },
    /* The 3D Kit on Vulkan, for Flight (`docs/flight.md` F4c). */
    { "k3dvk",    kosmos_k3dvk_kit, 1 },
    /* Intel's Vulkan driver and compiler (`docs/gpu3d.md` G7a). */
    { "anvtest", kosmos_anvtest_kit, 1 },
    /* Khronos's Vulkan conformance suite, dEQP-VK's info and api groups
     * (`docs/gpu3d.md` G2). */
    { "vkcts",    kosmos_vkcts_kit, 1 },
    /* JavaScriptCore, installed in /Home/Apps/JSC (`docs/w4.md` W4d). */
    { "jsc",      kosmos_jsc_kit, 1 },
    /* zlib, libpng, libjpeg-turbo and libwebp, in no image but their
     * test's (`docs/w5.md` W5a). */
    { "picturetest", kosmos_picturetest_kit, 1 },
    { "texttest", kosmos_texttest_kit, 1 },
    { "sqltest", kosmos_sqltest_kit, 1 },
    { "xmltest", kosmos_xmltest_kit, 1 },
    { "ssltest", kosmos_ssltest_kit, 1 },
    { "curltest", kosmos_curltest_kit, 1 },
    /* Skia, in no image but its test's (`docs/w5.md` W5e). */
    { "skiatest", kosmos_skiatest_kit, 1 },
    /* Brotli, woff2, libavif and dav1d (`docs/w5.md` W5f) have no row:
     * `formattest` is the project kit of their test's image
     * (`kosmos_project_kit`, below). */
    /* WebCore, in no image but its test's (`docs/w6.md` W6b). */
    { "webcoretest", kosmos_webcoretest_kit, 1 },
    /* WebKit2, its three processes, in no image but its test's
     * (`docs/w7.md` W7a). */
    { "webkit2test", kosmos_webkit2test_kit, 1 },
    /* The WebKit Kit, views (`docs/mailweb.md` W2): in no image but Kosmos's
     * WebKit, `webkit.elf` in /Kosmos/WebKit, so `use("/Kosmos/Kits/webkit")`
     * finds it only in a program that runs there - JetSki, and Mail. */
    { "webkit",   kosmos_webkit_kit, 0 },
    /* The Media Kit (`docs/media.md` M6): in no image but `media.elf` in
     * /Kosmos/Media, so `use("/Kosmos/Kits/media")` finds it only in a
     * program that runs there - Video, `listen`, the media family. */
    { "media",    kosmos_media_kit, 0 },
    /* The Picture Kit and the Canvas Kit (`docs/photoedit.md` P2, P3):
     * every picture format read and written, and a stack of layers composed
     * - in no image but `media.elf` too, for Paint, Photo Viewer and Cut. */
    { "picture",  kosmos_picture_kit, 0 },
    { "canvas",   kosmos_canvas_kit, 0 },
    { NULL, NULL, 0 }
};

/*
 * `sys.kit(name[, own])`: a kit Kosmos ships, or - with `own` - the one an
 * application's own image carries, which `use("doom.elf")` asks for. Each
 * is only the one it is asked as.
 */
static int l_kit(lua_State *L)
{
    const char *want = luaL_checkstring(L, 1);
    int own = lua_toboolean(L, 2);
    unsigned i;

    for (i = 0; kits[i].name != NULL; i++) {
        /* A weak kit this image did not link is not here at all. */
        if (kits[i].build != NULL && kits[i].own == own
            && strcmp(kits[i].name, want) == 0) {
            kits[i].build(L);
            return 1;
        }
    }

    /* A project's, in the image the C Kit built for it. */
    if (own && kosmos_project_kit != NULL && kosmos_project_name != NULL
        && strcmp(kosmos_project_name, want) == 0) {
        kosmos_project_kit(L);
        return 1;
    }

    lua_pushnil(L);
    lua_pushfstring(L, own ? "this program is not running in %s.elf"
                           : "there is no kit called %s", want);
    return 2;
}

/* Every kit's name, so `kits` can list what a machine has. */
static int l_kit_names(lua_State *L)
{
    unsigned i;

    lua_Integer n = 0;

    lua_newtable(L);

    for (i = 0; kits[i].name != NULL; i++) {
        /* An application's own is not one of Kosmos's kits. */
        if (kits[i].build != NULL && !kits[i].own) {
            lua_pushstring(L, kits[i].name);
            lua_rawseti(L, -2, ++n);
        }
    }

    return 1;
}

/*
 * **The file servers' wire, from Lua, in one place** (`docs/w3.md` W3d4).
 * The namespace packed `diskproto.h`'s and `ramproto.h`'s requests itself
 * with `string.pack`, a second copy of each layout; these ask through
 * `diskask` and `ramask`, the one C client of each, and hand back the
 * reply's fields.
 *
 * `sys.disk_call(cap, op, path, offset, bytes, flags, data, pass)`: nil and
 * why when the call itself failed, or the reply's fields in `disk_reply`'s
 * order - error, more, count, length, offset, bytes, size, the node's kind,
 * extents, size, mtime, modified, dated and created, the 1024 bytes of `u`,
 * heard, and heard_ms.
 */
static int l_disk_call(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    uint32_t op = (uint32_t)luaL_checkinteger(L, 2);
    const char *path = luaL_optstring(L, 3, "/");
    uint64_t offset = (uint64_t)luaL_optinteger(L, 4, 0);
    uint64_t bytes = (uint64_t)luaL_optinteger(L, 5, 0);
    uint32_t flags = (uint32_t)luaL_optinteger(L, 6, 0);
    size_t length = 0;
    const char *data = luaL_optlstring(L, 7, "", &length);
    long pass = (long)luaL_optinteger(L, 8, -1);
    struct diskask *d = malloc(sizeof(*d));
    const struct disk_reply *rp;
    uint32_t e;

    if (d == NULL) {
        lua_pushnil(L);
        lua_pushstring(L, "out of memory");
        return 2;
    }

    d->ep = cap;
    e = diskask(d, op, path, flags, offset, bytes, pass, length > 0 ? data : NULL,
                (uint32_t)length);

    if (e == DISK_ERR_NO_DISK && d->status != 0) {
        long status = d->status;

        free(d);
        return fail(L, status);
    }

    if (e == DISK_ERR_BAD_OP && length > DISK_DATA_MAX) {
        free(d);
        lua_pushnil(L);
        lua_pushstring(L, "more than one request to the disk carries");
        return 2;
    }

    rp = diskask_said(d);
    lua_pushinteger(L, e);
    lua_pushinteger(L, rp->more);
    lua_pushinteger(L, rp->count);
    lua_pushinteger(L, rp->length);
    lua_pushinteger(L, (lua_Integer)rp->offset);
    lua_pushinteger(L, (lua_Integer)rp->bytes);
    lua_pushinteger(L, (lua_Integer)rp->size);
    lua_pushinteger(L, rp->node.kind);
    lua_pushinteger(L, rp->node.extents);
    lua_pushinteger(L, (lua_Integer)rp->node.size);
    lua_pushinteger(L, (lua_Integer)rp->node.mtime);
    lua_pushinteger(L, (lua_Integer)rp->node.modified);
    lua_pushinteger(L, rp->node.dated);
    lua_pushinteger(L, rp->node.created);
    lua_pushlstring(L, rp->u.data, sizeof(rp->u.data));
    lua_pushinteger(L, rp->heard);
    lua_pushinteger(L, (lua_Integer)rp->heard_ms);
    free(d);
    return 17;
}

/*
 * `sys.ram_call(cap, pass, op, path, offset, length, count, attrs, data,
 * packed, flags)`: nil and why when the call failed, or error, more, count,
 * length, packed, size and the 1024 bytes of the reply's union. `attrs` is
 * a table of name to value, at most eight, a number travelling as its text
 * with the kind that says so (`ramproto.h`); `data` fills the union.
 */
static int l_ram_call(lua_State *L)
{
    long cap = (long)luaL_checkinteger(L, 1);
    long pass = (long)luaL_optinteger(L, 2, -1);
    uint32_t op = (uint32_t)luaL_checkinteger(L, 3);
    const char *path = luaL_optstring(L, 4, "/");
    uint32_t offset = (uint32_t)luaL_optinteger(L, 5, 0);
    uint32_t length = (uint32_t)luaL_optinteger(L, 6, 0);
    uint32_t count = (uint32_t)luaL_optinteger(L, 7, 0);
    size_t data_length = 0;
    const char *data = luaL_optlstring(L, 9, "", &data_length);
    uint32_t packed = (uint32_t)luaL_optinteger(L, 10, 0);
    uint32_t flags = (uint32_t)luaL_optinteger(L, 11, 0);
    struct ram_attr attrs[RAM_ATTRS_MAX];
    uint32_t nattrs = 0;
    struct ramask *r;
    const struct ram_reply *rp;
    uint32_t e;

    memset(attrs, 0, sizeof(attrs));

    if (lua_istable(L, 8)) {
        lua_pushnil(L);

        while (lua_next(L, 8) != 0) {
            if (nattrs < RAM_ATTRS_MAX && lua_type(L, -2) == LUA_TSTRING) {
                size_t nl = 0, vl = 0;
                const char *name = lua_tolstring(L, -2, &nl);
                const char *value;

                attrs[nattrs].kind = lua_type(L, -1) == LUA_TNUMBER ? RAM_ATTR_NUMBER
                                                                   : RAM_ATTR_TEXT;
                lua_pushvalue(L, -1);           /* tolstring changes a number */
                value = luaL_tolstring(L, -1, &vl);
                memcpy(attrs[nattrs].name, name, nl < RAM_NAME_MAX ? nl : RAM_NAME_MAX);
                memcpy(attrs[nattrs].value, value, vl < RAM_VALUE_MAX ? vl : RAM_VALUE_MAX);
                lua_pop(L, 2);
                nattrs++;
            }

            lua_pop(L, 1);
        }
    }

    if (data_length > RAM_DATA_MAX) {
        data_length = RAM_DATA_MAX;     /* the union's size, as `c1024` cut it */
    }

    if ((r = malloc(sizeof(*r))) == NULL) {
        lua_pushnil(L);
        lua_pushstring(L, "out of memory");
        return 2;
    }

    r->ep = cap;

    /* The path cut to the field, as the Lua packing did. */
    {
        char cut[RAM_PATH_MAX];

        snprintf(cut, sizeof(cut), "%s", path);
        e = ramask(r, op, cut, offset, length, count, packed, flags, attrs,
                   data_length > 0 ? data : NULL,
                   (uint32_t)data_length, pass);
    }

    if (e == RAMASK_NO_ANSWER) {
        long status = r->status;

        free(r);

        if (status != 0) {
            return fail(L, status);
        }

        lua_pushnil(L);
        lua_pushstring(L, "a /Temporary reply of the wrong size");
        return 2;
    }

    rp = ramask_said(r);
    lua_pushinteger(L, e);
    lua_pushinteger(L, rp->more);
    lua_pushinteger(L, rp->count);
    lua_pushinteger(L, rp->length);
    lua_pushinteger(L, rp->packed);
    lua_pushinteger(L, (lua_Integer)rp->size);
    lua_pushlstring(L, rp->u.data, sizeof(rp->u.data));
    free(r);
    return 7;
}

/*
 * `sys.storage_start(mounts, cwd)`: the Storage Kit's mount table
 * (`storage.h`, `docs/w3.md` W3d), handed over once by the runner before the
 * program runs - `{ {prefix, cap, root, proto}, ... }` with `proto` one of
 * "disk", "ram" or "bin", and everything else left out. True, or nil and
 * the kit's error: a second call is refused, so what a program hands it
 * later reaches nothing.
 *
 * `/Network`, proto "net", travels in the same table and goes to the
 * network kit instead (`net_client_start`): it is what a ported library's
 * `socket` reaches (W3e), and only the first call hands it over.
 * `/Devices/audio`, proto "audio", goes to the audio client
 * (`audioclient.h`) the same way: what a film's sound plays through from C
 * (`docs/media.md` M4).
 */
static int storage_started;

static int l_storage_start(lua_State *L)
{
    struct storage_mount m[STORAGE_MOUNTS_MAX];
    unsigned count = 0;
    lua_Integer i, n;
    int r;

    luaL_checktype(L, 1, LUA_TTABLE);
    n = (lua_Integer)lua_rawlen(L, 1);
    memset(m, 0, sizeof(m));

    for (i = 1; i <= n && count < STORAGE_MOUNTS_MAX; i++) {
        const char *prefix, *root, *proto;
        size_t plen, rlen;
        lua_Integer cap;

        lua_rawgeti(L, 1, i);

        if (!lua_istable(L, -1)) {
            lua_pop(L, 1);
            continue;
        }

        lua_getfield(L, -1, "prefix");
        lua_getfield(L, -2, "root");
        lua_getfield(L, -3, "proto");
        lua_getfield(L, -4, "cap");
        prefix = lua_tolstring(L, -4, &plen);
        root = lua_isstring(L, -3) ? lua_tolstring(L, -3, &rlen) : (rlen = 0, "");
        proto = lua_tostring(L, -2);
        cap = lua_isinteger(L, -1) ? lua_tointeger(L, -1) : -1;

        if (prefix != NULL && plen > 0 && plen < STORAGE_PREFIX_MAX
            && rlen < STORAGE_ROOT_MAX && proto != NULL && cap >= 0) {
            uint32_t kind;

            if (strcmp(proto, "net") == 0) {
                if (!storage_started && strcmp(prefix, "/Network") == 0) {
                    net_client_start((long)cap);
                }

                lua_pop(L, 5);
                continue;
            }

            if (strcmp(proto, "audio") == 0) {
                if (!storage_started && strcmp(prefix, "/Devices/audio") == 0) {
                    audio_client_start((long)cap);
                }

                lua_pop(L, 5);
                continue;
            }

            kind = strcmp(proto, "disk") == 0 ? STORAGE_DISK
                          : strcmp(proto, "ram") == 0 ? STORAGE_RAM
                          : strcmp(proto, "bin") == 0 ? STORAGE_BIN : 0;

            if (kind != 0) {
                memcpy(m[count].prefix, prefix, plen);
                memcpy(m[count].root, root, rlen);
                m[count].cap = (long)cap;
                m[count].proto = kind;
                count++;
            }
        }

        lua_pop(L, 5);
    }

    r = storage_start(m, count, luaL_optstring(L, 2, "/"));
    storage_started = 1;

    if (r != STORAGE_OK) {
        lua_pushnil(L);
        lua_pushinteger(L, r);
        return 2;
    }

    lua_pushboolean(L, 1);
    return 1;
}

/* `sys.storage_give(path, cap)`: a file or folder of `/Home` for the Storage
 * Kit (`storage_give`). True, or nil and the kit's error. */
static int l_storage_give(lua_State *L)
{
    int r = storage_give(luaL_checkstring(L, 1), (long)luaL_checkinteger(L, 2));

    if (r != STORAGE_OK) {
        lua_pushnil(L);
        lua_pushinteger(L, r);
        return 2;
    }

    lua_pushboolean(L, 1);
    return 1;
}

static const luaL_Reg sys_functions[] = {
    { "write",    l_write },
    { "power",       l_power },
    { "pcm",         l_pcm },
    { "spawn",    l_spawn },
    { "spawn_image", l_spawn_image },
    { "elf_plan", l_elf_plan },
    { "region_copy", l_region_copy },
    { "wait",     l_wait },
    { "exit",     l_exit },
    { "yield",    l_yield },
    { "budget",   l_budget },
    { "ring_create", l_ring_create },
    { "audio_tend", l_audio_tend },
    { "audio_untend", l_audio_untend },
    { "audio_clock", l_audio_clock },
    { "ring_ready",  l_ring_ready },
    { "ring_space",  l_ring_space },
    { "ring_position", l_ring_position },
    { "ring_spectrum", l_ring_spectrum },
    { "ring_put",    l_ring_put },
    { "sleep",    l_sleep },
    { "ticks",    l_ticks },
    { "info",     l_info },
    { "name",     l_setname },
    { "sender",   l_sender },
    { "processes", l_processes },
    { "entropy",     l_entropy },
    { "clock_set",   l_clock_set },
    { "profile",  l_profile },
    { "pointer",  l_pointer },
    { "bus",      l_bus },
    { "cpuload",  l_cpuload },
    { "asset",    l_asset },
    { "memory",      l_memory },
    { "memory_map",  l_memory_map },
    { "memory_readonly", l_memory_readonly },
    { "memory_size", l_memory_size },
    { "region_write", l_region_write },
    { "ring_push",    l_ring_push },
    { "ring_take",    l_ring_take },
    { "region_read",  l_region_read },
    { "region_load32", l_region_load32 },
    { "disk",        l_disk },
    { "net",         l_net },
    { "net_send",    l_net_send },
    { "net_recv",    l_net_recv },
    { "boot",     l_boot_option },
    { "log",      l_log },
    { "firmware", l_firmware },
    { "pointer_speed", l_pointer_speed },
    { "build",    l_build },
    { "wait_input", l_wait_input },
    { "kill",     l_kill },
    { "traceback", l_traceback },
    { "screen",      l_screen_info },
    { "screen_take", l_screen_take },
    { "programs", l_programs },
    { "libraries", l_libraries },
    { "endpoint", l_endpoint },
    { "destroy",  l_destroy },
    { "serve",    l_serve },
    { "release",  l_release },
    { "scheduler",   l_scheduler },
    { "sched_lane",  l_sched_lane },
    { "set_game",    l_set_game },
    { "set_quantum", l_set_quantum },
    { "set_policy",  l_set_policy },
    { "step_down",   l_step_down },
    { "kit",       l_kit },
    { "kit_names", l_kit_names },
    { "call",     l_call },
    { "call_raw", l_call_raw },
    { "storage_start", l_storage_start },
    { "storage_give", l_storage_give },
    { "disk_call", l_disk_call },
    { "ram_call", l_ram_call },
    { "receive",  l_receive },
    { "receive_raw", l_receive_raw },
    { "pulse",    l_pulse },
    { "child_pulse", l_child_pulse },
    { "server_asked", l_server_asked },
    { "server_left", l_server_left },
    { "cap_badge", l_cap_badge },
    { "reply",    l_reply },
    { "reply_raw", l_reply_raw },
    { "pack",     l_pack },
    { "fits",     l_fits },
    { "unpack",   l_unpack },
    { NULL, NULL }
};

/* Which protocols this image speaks (`tools/protostamp.py`). */
extern const char kosmos_protostamp[];

int luaopen_sys(lua_State *L)
{
    luaL_newlib(L, sys_functions);

    /*
     * `sys.protostamp`: the stamp without its marker. The launcher puts it in
     * the request that starts a program, and the runner of an image built
     * for other protocols refuses with a sentence (`init.lua`).
     */
    lua_pushstring(L, kosmos_protostamp + sizeof("KOSMOS-PROTOSTAMP:") - 1);
    lua_setfield(L, -2, "protostamp");
    return 1;
}

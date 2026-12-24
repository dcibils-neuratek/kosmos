/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_AUDIOPROTO_H
#define KOSMOS_AUDIOPROTO_H

#include <stddef.h>
#include <stdint.h>

/*
 * What you may ask the audio server, written down.
 *
 * **The first protocol in Kosmos that is a definition rather than a
 * convention.** When it was written every other server took a serialised
 * Lua table: any shape of message was accepted, nothing declared what the
 * shapes were, and the only account of an operation was the code that
 * happened to read it. That was comfortable to write and it meant a server
 * could not be written in anything but Lua, because reading the message
 * needed a `lua_State` to unpack into. Every system server speaks a header
 * like this one now, `/Home` the last of them.
 *
 * `CLAUDE.md` now says the layer decides the language and a server is C. So
 * the message has to be something C can read, and this is it: fixed fields,
 * fixed sizes, no decoding step at all. The server casts the bytes and
 * reads them.
 *
 * **What this costs, honestly.** Adding a field means editing this file and
 * recompiling both sides, where a Lua table would have carried it with
 * nobody told. And an error is a number here rather than a sentence, so the
 * message a person eventually reads is composed by whoever renders it
 * rather than by whoever detected it. Both of those are the price of the
 * interface existing at all, and both are worth it: the shapes are now
 * somewhere a reader can find them.
 *
 * The layout is what C gives it and nothing here is packed - every field is
 * naturally aligned on purpose, so that both sides agree without a pragma
 * that one of them might forget. `_Static_assert` on the sizes keeps that
 * honest.
 */

#define AUDIO_OP_OPEN     1u    /* a ring capability travels with this one */
#define AUDIO_OP_CLOSE    2u
#define AUDIO_OP_SET      3u
#define AUDIO_OP_STREAMS  4u

/*
 * **Which device plays** (`docs/usbaudio.md` U4). DEVICES fills `devices`
 * with every output there is, the one playing marked, and `chosen` with
 * the name chosen, "" for the newest. CHOOSE takes `device`: that device
 * whenever it is present, the machine's own otherwise; "" for the newest -
 * a speaker while one is plugged in. WATCH passes a capability, with the
 * code in `stream`, and the server pulses it with that code whenever the
 * list or the one playing changes; UNWATCH, the same code, takes it back.
 * A folder's watch is the same shape (`diskproto.h`, DISK_OP_WATCH).
 */
#define AUDIO_OP_DEVICES  5u
#define AUDIO_OP_CHOOSE   6u
#define AUDIO_OP_WATCH    7u    /* a capability travels with this one too */
#define AUDIO_OP_UNWATCH  8u
#define AUDIO_OP_CLOCK    9u    /* answered with a capability: the clock page, read only */

/*
 * **The graph** (`docs/mediagraph.md`, G3). Sound passes through nodes:
 * each program's stream, the mix, the output, and effects the DSP Kit runs
 * inside this server, on its own thread, a period at a time. A machine
 * where nobody has touched the graph has every stream wired to the mix and
 * the mix to the output, and is mixed exactly as before.
 *
 *   NODES       the graph, `node_count` nodes from the `node`-th, in
 *               `graph.nodes`; `node_total` says how many there are
 *   NODE_ADD    an effect of `params.kind`, set to `params`, wired to
 *               nothing; answered with its number in `node`. With `stream`
 *               named it belongs to that stream and goes when it closes
 *   NODE_SET    `node`'s parameters, from the next period
 *   NODE_GET    `node`'s parameters, in `graph.params`
 *   NODE_REMOVE `node` taken out, and its wires with it
 *   CONNECT     a wire from `node` to `to`: what `node` fed before, and
 *               what fed `to` before, are let go - a port has one wire
 *   DISCONNECT  `node`'s outgoing wire. A stream wired to nothing is not
 *               heard; a mix wired to nothing is silence
 *
 * A path is heard when it reaches the mix (from a stream) or the output
 * (from the mix). A wire that would make a loop is refused.
 */
#define AUDIO_OP_NODES        10u
#define AUDIO_OP_NODE_ADD     11u
#define AUDIO_OP_NODE_SET     12u
#define AUDIO_OP_NODE_GET     13u
#define AUDIO_OP_NODE_REMOVE  14u
#define AUDIO_OP_CONNECT      15u
#define AUDIO_OP_DISCONNECT   16u

/* Errors are numbers. The words belong to whoever shows them to a person. */
#define AUDIO_OK              0u
#define AUDIO_ERR_NO_DEVICE   1u
#define AUDIO_ERR_NO_STREAM   2u
#define AUDIO_ERR_NO_RING     3u
#define AUDIO_ERR_FULL        4u
#define AUDIO_ERR_BAD_OP      5u
#define AUDIO_ERR_FORMAT      6u    /* open: a format, or a ring, it cannot take */
#define AUDIO_ERR_NO_NODE     7u    /* a node or a stream that is not there */
#define AUDIO_ERR_WIRE        8u    /* a wire the graph cannot have: a loop, a wrong end */
#define AUDIO_ERR_PARAMS      9u    /* a kind that is not one, or a node of another kind */
#define AUDIO_ERR_NO_MEMORY  10u

#define AUDIO_NAME_MAX   24u
#define AUDIO_LIST_MAX    8u    /* streams one `streams` reply can carry */

#define AUDIO_DEVICE_NAME_MAX  32u
#define AUDIO_DEVICES_MAX       4u    /* outputs one `devices` reply carries */
#define AUDIO_RATES_MAX         6u

#define AUDIO_DEVICE_MACHINE    1u    /* the kernel's: HD Audio, virtio-sound */
#define AUDIO_DEVICE_USB        2u    /* a speaker, through `usbaudioring.h` */

/* Sample sizes as a bit set. */
#define AUDIO_BITS_16           0x1u
#define AUDIO_BITS_24           0x2u
#define AUDIO_BITS_32           0x4u

/* The machine's own device, by the name a choice keeps. */
#define AUDIO_MACHINE_NAME      "Built-in"


/*
 * **A node's number.** The mix and the output have their own; a stream is
 * its stream number with AUDIO_NODE_STREAM set; an effect's number is
 * given by NODE_ADD, from AUDIO_NODE_FIRST up, and never used twice.
 */
#define AUDIO_NODE_NONE         0u
#define AUDIO_NODE_MIX          1u
#define AUDIO_NODE_OUTPUT       2u
#define AUDIO_NODE_FIRST       16u
#define AUDIO_NODE_STREAM      0x80000000u

/* What a node is. The effects are the DSP Kit's (`user/kits/dsp/dsp.h`). */
#define AUDIO_KIND_STREAM       1u
#define AUDIO_KIND_MIX          2u
#define AUDIO_KIND_OUTPUT       3u
#define AUDIO_KIND_EQ          16u
#define AUDIO_KIND_COMPRESSOR  17u
#define AUDIO_KIND_LIMITER     18u
#define AUDIO_KIND_GAIN        19u
#define AUDIO_KIND_DELAY       20u
#define AUDIO_KIND_REVERB      21u
#define AUDIO_KIND_METER       22u

#define AUDIO_EQ_BANDS         10u

/* An equalizer's band: `kind` is the DSP Kit's `enum dsp_band_kind`,
 * 0 for off, 1 a bell, 2 and 3 the shelves, 4 and 5 low- and high-pass,
 * 6 a notch, 7 a band-pass. */
struct audio_band {
    uint32_t kind;
    uint32_t reserved;
    double   freq;              /* Hz */
    double   gain_db;
    double   q;
};

/*
 * **An effect's settings**: which kind, whether it is bypassed - in the
 * path and doing nothing, so the wires stay - and the kind's own numbers,
 * which the server holds to their ranges (`dsp.h` lists them). Doubles,
 * because the kit's are; a fixed shape, because this crosses into the
 * system.
 */
struct audio_node_params {
    uint32_t kind;              /* AUDIO_KIND_* */
    uint32_t bypass;            /* 1: passed through untouched */
    union {
        struct { double preamp_db; struct audio_band band[AUDIO_EQ_BANDS]; } eq;
        struct {
            double threshold_db, ratio, knee_db, attack_ms, release_ms, makeup_db;
        } compressor;
        struct { double ceiling_db, release_ms, lookahead_ms; } limiter;
        struct { double left_db, right_db; } gain;
        struct { double time_ms, feedback, damp, mix; } delay;
        struct { double size, damp, mix; } reverb;
    } u;
};

/*
 * **A node, as NODES lists it**: where its wires go, how late it makes the
 * sound, and what came out of it since the last NODES - its peak and its
 * RMS on each side, in thousandths of a dB below full scale (-240000 for
 * silence), so a meter moves without a float in the reply.
 */
struct audio_node_info {
    uint32_t id;
    uint32_t kind;
    uint32_t input;             /* what feeds it; the mix's is many, and 0 */
    uint32_t output;            /* where it goes; 0 for nowhere */
    uint32_t bypass;
    uint32_t latency;           /* frames it holds the sound back */
    int32_t  peak_mdb[2];
    int32_t  rms_mdb[2];
};

#define AUDIO_NODES_MAX  12u    /* nodes one `nodes` reply carries */

/*
 * `gain`, `balance` and `muted` are signed so that -1 can mean "leave this
 * one alone". A `set` that had to send every field would make the Mixer
 * read the server's state back before changing one fader, and two things
 * that must agree is how this system keeps hurting itself.
 */
struct audio_request {
    uint32_t op;
    uint32_t stream;            /* which stream, for close and set; for open,
                                 * the number this ring had - 0 for a new one */
    int32_t  gain;              /* 0..256, 256 is unity; -1 leaves it */
    int32_t  balance;           /* -100 left .. +100 right; -101 leaves it */
    int32_t  muted;             /* 0 or 1; -1 leaves it */
    int32_t  master;            /* 0..256; -1 leaves it */
    int32_t  master_muted;      /* 0 or 1; -1 leaves it */
    char     name[AUDIO_NAME_MAX];
    char     device[AUDIO_DEVICE_NAME_MAX];     /* choose: whose */

    /*
     * **open: the stream's own format** (`docs/usbaudio.md` U10c) - its
     * rate, 16, 24 or 32 bits, and 1 or 2 channels. All three nought is
     * format 0, the mix's own: its rate, 16 bits, stereo, which is what
     * every stream was before these fields existed and is mixed exactly
     * as it was. Any other is converted into the mix by the server, with
     * the sinc `pcmconvert.h` has, so a program hands over what its file
     * holds and never resamples it itself.
     */
    uint32_t rate;
    uint32_t bits;
    uint32_t channels;

    /*
     * **The graph's fields, after everything else** (G3): a request that
     * ends at `channels` is still whole for every operation before
     * AUDIO_OP_NODES, so a program built before the graph - an installed
     * application carries its own runtime - goes on being answered.
     */
    uint32_t node;              /* nodes: the first; the others: which */
    uint32_t to;                /* connect: where the wire goes */
    struct audio_node_params params;
};

/* How much of a request every operation before the graph's needs. */
#define AUDIO_REQUEST_BEFORE_GRAPH  offsetof(struct audio_request, node)

struct audio_stream_info {
    uint32_t stream;
    uint32_t gain;
    int32_t  balance;
    uint32_t muted;
    uint32_t peak;              /* before gain: who is making a noise */
    uint32_t queued;            /* periods waiting in its ring */
    uint32_t rate;              /* its own format: format 0's is the */
    uint32_t bits;              /* machine's rate, 16 bits, 2 channels */
    uint32_t channels;
    uint32_t inexact;           /* AUDIO_INEXACT_*; 0: heard bit for bit */
    char     name[AUDIO_NAME_MAX];
};

/*
 * **Whether a stream reaches the output bit for bit, and if not why**
 * (`docs/usbaudio.md` U10e), for a player's badge. Each is a thing done to
 * its samples on the way, and any one of them is enough:
 *
 *   RATE      it is resampled - its rate is not the output's;
 *   VOLUME    its gain, its balance or the master is not unity, or it is
 *             muted;
 *   MIXED     another stream was heard with it in the last period;
 *   NARROWED  it has more bits than the output takes;
 *   EFFECTS   its path through the graph, or the mix's, has an effect in
 *             it (G3) - at rest an effect gives the samples back exactly,
 *             but the badge says what is in the way rather than guessing.
 *
 * Widening is exact, and so is a mono stream copied to both channels. Read
 * from the last period mixed, so it can say MIXED for a beep that has just
 * ended until the next.
 */
#define AUDIO_INEXACT_RATE      1u
#define AUDIO_INEXACT_VOLUME    2u
#define AUDIO_INEXACT_MIXED     4u
#define AUDIO_INEXACT_NARROWED  8u
#define AUDIO_INEXACT_EFFECTS  16u     /* its path, or the mix's, has effects in it */

struct audio_device_info {
    uint32_t id;                /* AUDIO_DEVICE_* */
    uint32_t playing;           /* 1 for the one the mix goes to */
    uint32_t rate;              /* what it runs at now */
    uint32_t bits;              /* 16, 24 or 32 */
    uint32_t channels;
    uint32_t bits_offered;      /* AUDIO_BITS_*, every setting's */
    uint32_t vendor, product;   /* USB's numbers; 0 for the machine's */
    uint32_t rates[AUDIO_RATES_MAX];    /* offered, 0 past the last */
    char     name[AUDIO_DEVICE_NAME_MAX];
};

struct audio_reply {
    uint32_t error;             /* AUDIO_OK, or why not */

    /* open */
    uint32_t stream;
    uint32_t period;            /* bytes in one period */
    uint32_t periods;           /* how many the device holds */

    /* streams */
    uint32_t master;
    uint32_t master_muted;      /* silent, with `master` kept for unmuting */
    uint32_t mixes;             /* periods mixed, ever */
    uint32_t starved;           /* device had room, every ring was empty */
    uint32_t late;              /* worst gap between turns, microseconds */
    uint32_t kept;              /* periods kept in the device now (4i e) */
    uint32_t device_dry;        /* looks that found the device empty */
    uint32_t speaker_short;     /* gaps a USB speaker had mid-sound */
    uint32_t speaker_keep;      /* how far ahead it is kept now, microseconds */
    uint32_t count;             /* how many entries in `list` are filled */

    struct audio_stream_info list[AUDIO_LIST_MAX];

    /* devices */
    uint32_t devices_count;
    char     chosen[AUDIO_DEVICE_NAME_MAX];
    struct audio_device_info devices[AUDIO_DEVICES_MAX];

    /* the graph: add answers the node it made; nodes, how many there are
     * and how many this page holds; get fills `params` */
    uint32_t node;
    uint32_t node_total;
    uint32_t node_count;
    uint32_t reserved;
    union {
        struct audio_node_info   nodes[AUDIO_NODES_MAX];
        struct audio_node_params params;
    } graph;
};

/*
 * A reply has to fit in a message, and `MSG_BYTES` is 2048.
 *
 * Checked rather than assumed: `AUDIO_LIST_MAX` is the field somebody will
 * raise without thinking, and the failure would be a reply silently
 * truncated rather than a build that stops.
 */
/*
 * **A stream's period, in its own frames**: as long as the mix's, rounded
 * to a whole frame. Both sides compute it here - the client to make its
 * ring, the server to hold the ring to it - so there is one sum and not
 * two that might disagree. 256 frames of the mix at 44.1 kHz are 557 at
 * 96 kHz; the few microseconds that rounding leaves are the converter's,
 * which carries its phase from one period to the next.
 */
static inline uint32_t audio_period_frames(uint32_t mix_frames, uint32_t mix_rate,
                                           uint32_t rate)
{
    if (mix_rate == 0) {
        return 0;
    }

    return (uint32_t)(((uint64_t)mix_frames * rate + mix_rate / 2u) / mix_rate);
}

/* What a format may be: 8 to 192 kHz, 16, 24 or 32 bits, 1 or 2 channels. */
#define AUDIO_RATE_MIN     8000u
#define AUDIO_RATE_MAX   192000u

static inline int audio_format_valid(uint32_t rate, uint32_t bits, uint32_t channels)
{
    return rate >= AUDIO_RATE_MIN && rate <= AUDIO_RATE_MAX
           && (bits == 16 || bits == 24 || bits == 32)
           && (channels == 1 || channels == 2);
}

/*
 * **What outlives the audio server** (`docs/restart.md`, step 4): a page
 * init makes, hands it as its third capability and holds while it comes and
 * goes. The server writes it as it changes and a fresh server reads it back,
 * every field held to what a request may say:
 *
 *   next_id       stream numbers keep rising, so a stale number never names
 *                 a stranger's stream;
 *   master, master_muted, chosen   the volume, its mute and the output;
 *   entry         each open stream's number and its fader.
 *
 * A client whose stream a fresh server does not know opens it again with
 * the same ring and `stream` set to the number it had (`audioclient.c`); a
 * number this page lists comes back with its fader, and the ring's
 * position and queued periods carry on where they were.
 */
#define AUDIO_KEPT_MAGIC  0x4b445541u       /* "AUDK" */

struct audio_kept_entry {
    uint32_t id;                /* 0: unused */
    int32_t  gain;
    int32_t  balance;
    uint32_t muted;
};

struct audio_kept {
    uint32_t magic;
    uint32_t next_id;
    int32_t  master;
    uint32_t master_muted;
    char     chosen[AUDIO_DEVICE_NAME_MAX];
    struct audio_kept_entry entry[AUDIO_LIST_MAX];
};

_Static_assert(sizeof(struct audio_kept) <= 4096, "the audio server's page is one page");

/*
 * **The media clock** (`docs/mediagraph.md`, *The clock*, step G1): one
 * page, written by the audio server alone, which every process may map read
 * only - `AUDIO_OP_CLOCK` answers with a capability to it. It holds a pair
 * taken at one instant: media time in `frames`, at `rate` frames a second,
 * and the counter when that was true. Media time now is
 *
 *     frames + (counter_now - at_counter) * rate / counter_hz
 *
 * so it runs while nothing plays, and while something does the server sets
 * the pair from what the output has played, every turn.
 *
 * **It never jumps.** When the output changes rate, or starts after a
 * silence, the server carries media time on from where it stood; only the
 * rate it advances at changes. `epoch_frames` is where it stood when this
 * output began, and `outputs` counts the changes.
 *
 * Read by sequence: take `sequence`, read the rest, take it again. Odd, or
 * changed, and the reading is thrown away and done again. No lock, no
 * message. init makes the page and holds it, so media time carries on
 * across a restart of the server, as its streams do.
 */
#define AUDIO_CLOCK_MAGIC  0x4b4c4341u      /* "ACLK" */

struct audio_clock {
    uint32_t sequence;          /* odd while being written */
    uint32_t magic;
    uint32_t rate;              /* media time's frames a second, now */
    uint32_t outputs;           /* how many times the output has changed */
    uint64_t frames;            /* media time, in frames at `rate` */
    uint64_t at_counter;        /* the counter when `frames` was true */
    uint64_t counter_hz;
    uint64_t epoch_frames;      /* media time when this output began */
    uint32_t playing;           /* 1 while the output is being fed */
    uint32_t reserved;
};

_Static_assert(sizeof(struct audio_clock) <= 4096, "the clock is one page");

_Static_assert(sizeof(struct audio_request) <= 2048,
               "an audio request must fit in one message");
_Static_assert(sizeof(struct audio_reply) <= 2048,
               "an audio reply must fit in one message - lower AUDIO_LIST_MAX");

#endif /* KOSMOS_AUDIOPROTO_H */

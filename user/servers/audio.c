/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * /Devices/audio: the one process that may make a noise, so that several can.
 *
 * **The first server in C**, and the reason is the deadline. The device
 * wants a period every 5.8 milliseconds; a garbage collector in this
 * process would arrive whenever it chose, and `gc_pause_max` is 1.25 ms.
 * A collector and a deadline cannot share a process, and the Lua version of
 * this server met its deadline only because a refactor happened to have
 * removed every allocation from the loop - with nothing to stop the next
 * `print` or table literal putting them back, silently.
 *
 * `SPAWN_AUDIO` grants the device to exactly one process, which is what
 * makes per-application volume possible rather than coincidental: if every
 * program could write to the device, the last writer would win and there
 * would be nothing to turn down.
 *
 * **Samples do not arrive here.** Each client creates a ring in its own
 * memory and hands over a capability at `open`; after that it writes
 * periods and says nothing at all. `audioring.h` has the reasoning, and
 * `CLAUDE.md` has the rule: control by message, data by shared memory.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "kosmos.h"
#include "audioring.h"
#include "audioproto.h"
#include "audiobands.h"
#include "audiograph.h"
#include "pcmconvert.h"
#include "syscall.h"
#include "usbaudioring.h"

#define STREAM_MAX  8u          /* AUDIO_LIST_MAX, so `streams` shows them all */

/* The most frames a period of the mix may be: what `acc`, `conv.out` and
 * the device's buffers are sized for. 256 frames at 44.1 kHz are 1115 at
 * 192, so any rate a speaker offers today fits. */
#define MIX_FRAMES_MOST  (HAL_SND_PERIOD_BYTES_MAX / 4u)

struct stream {
    bool               open;
    uint32_t           id;
    long               cap;             /* the client's ring, as we name it */
    struct audio_ring *ring;
    int32_t            gain;            /* 0..256, 256 unity */
    int32_t            balance;         /* -100 .. +100 */
    bool               muted;
    uint32_t           peak;            /* from the last mix, before gain */
    bool               loud;            /* heard in the last mix: U10e's MIXED */
    uint64_t           consumed;        /* frames taken from this ring, ever */
    uint64_t           said;            /* the position published last: never less */
    char               name[AUDIO_NAME_MAX];

    /*
     * **Its own format, when it is not the mix's** (`docs/usbaudio.md`
     * U10c). `convert` is false for format 0 and for a format that is the
     * mix's exactly, which are mixed sample for sample as they always
     * were; true for any other, whose periods go through `conv`.
     */
    bool               convert;
    uint32_t           rate, bits, channels;
    struct conv       *conv;
};

/*
 * **A converting stream's working state**: the ring's periods not yet
 * converted, with the taps the filter keeps behind its phase; the mix's
 * frames converted and not yet mixed, because a pass takes exactly one
 * mix period and a ring period's worth of input does not land on one; and
 * the filter, made once for the stream's rate. Kept beside the streams
 * rather than in them so a format-0 stream - nearly every stream - costs
 * nothing: the filter alone is 66 KB.
 */
struct conv {
    unsigned char carry[HAL_SND_PERIOD_BYTES_MAX * 2u + (2u * PCM_SINC_HALF + 2u) * 8u];
    size_t        have;                 /* bytes in `carry` */
    double        phase;
    int32_t       out[HAL_SND_PERIOD_BYTES_MAX / 2];   /* the mix's, 32-bit stereo */
    unsigned      got;                  /* frames in `out` */
    struct pcm_sinc sinc;               /* when the rate is not the mix's */
};

static struct stream streams[STREAM_MAX];
static struct conv   convs[STREAM_MAX];

static uint32_t      next_id = 1;
static int32_t       master  = 256;

/* The page that outlives this server (`audioproto.h`, `struct audio_kept`),
 * or NULL when init gave none. */
static struct audio_kept *kept;

/*
 * **The media clock** (`audioproto.h`, `struct audio_clock`; G1). Media
 * time while the output is fed is what it has played: `clock_base`, where
 * media time stood when this run began, plus the mix frames handed to the
 * output since (`clock_fed`), less what the output still holds. That
 * figure is where the clock is steered, a quarter of the way each turn and
 * never backwards, rather than where it is put: so a run that starts with
 * the device's latency ahead of it slows media time for a moment instead of
 * stepping it, and a stall is caught up rather than jumped over. Between
 * runs it goes on at its rate from the last pair, which every reader works
 * out for itself.
 */
static struct audio_clock *clock_page;
static long          clock_ro = -1;     /* the capability `AUDIO_OP_CLOCK` hands out */
static bool          clock_running;
static uint64_t      clock_base;
static uint64_t      clock_fed;

static void clock_feed(unsigned frames);
static void clock_rate(uint32_t from, uint32_t to);
static void keep(void);

/*
 * **What the last server had and nobody has claimed yet**: the page's
 * entries as this server found them, each until its client opens the ring
 * again. Carried into every page written meanwhile - a page rewritten from
 * the open streams alone, on the first `set` after a start, lost them all
 * before any client had come back to ask.
 */
static struct audio_kept_entry unclaimed[AUDIO_LIST_MAX];

/*
 * **Muted is not a level.** The volume keys' mute silences everything and
 * keeps `master` as it was, so unmuting comes back to it - and so everything
 * that reads the level, the Mixer's master and the level bar, still reads
 * the level rather than a zero that means two things.
 */
static bool          master_muted = false;

static unsigned      period_bytes;
static unsigned      period_frames;     /* that period, in the position's unit */
static unsigned      device_depth;      /* what the device will hold */

/*
 * **All of it is kept in it, and how often it was found empty is counted.**
 * 4i step e tried the Synth Kit's rule here too (`depth.h`): start full, one
 * period fewer on evidence, one more for good on a dry run. Finding a
 * queue's floor that way costs a gap the first time it is taken faster than
 * a quiet window showed - on the kit's ring that is Groove's own sound, and
 * on the device it is every program's. Under QEMU's HD Audio it was two
 * films in three with a gap in them however steady the evidence asked for,
 * and none in five held at four (`testing.md` 18.276). So the device stays
 * at what its driver holds; `device_dry` - looks, once a stream has filled
 * it, that found it empty - is what `groove --report` says, and what the
 * M700 will be read by.
 */
static bool          device_primed;
static uint32_t      device_dry;
static unsigned long counter_hz;

/* Diagnostics, reported with `streams`. `starved` is the device having room
 * and every ring being empty - the clients are behind. `late` is the worst
 * gap between two turns of this loop - this server is behind. They are the
 * two halves of a missed deadline and nothing used to measure either. */
static uint32_t      mixes, starved, late;

/*
 * **A USB speaker, the other place the mix can go** (`docs/usbaudio.md`
 * U3, `usbaudioring.h`). init hands this server and the USB driver one
 * region; while a speaker is present in it, and it is the one chosen
 * (`chosen`, below), each period mixed here is narrowed to the speaker's
 * size and channels and written into the ring rather than to the machine's
 * own device. **The mix runs at the speaker's rate** (U10d), so what reaches
 * it in that rate is not resampled at all; a rate the mix cannot run at is
 * mixed at the machine's and converted at the door, as it was before. The speaker's clock drains
 * it; the driver's pulse says when there is room. When the speaker goes,
 * the next period goes to the machine's own device again.
 */
static struct usb_audio_ring *usb;
static bool          usb_active;
static uint32_t      usb_generation;
static uint32_t      usb_keep;          /* frames of the speaker's to hold */
static uint32_t      usb_short;         /* gaps heard mid-sound, this speaker */
static uint32_t      usb_short_seen;    /* xhci's `starved` when last looked */
static bool          usb_was_fresh;     /* the last period written had sound */
static uint32_t      device_rate;       /* the machine's own, 44.1 kHz: format 0's */
static uint32_t      mix_rate;          /* the mix's: the device's, or the speaker's */
static unsigned      mix_frames;        /* a period of the mix, in its frames */
static bool          usb_quiet;         /* the speaker's setting is changing */

/*
 * **The master, where the speaker carries it** (`docs/usbaudio.md` U10g).
 * The master is told to `xhci` through the ring, which sets the speaker's
 * own volume to it and says so with `master_hw`; while the mix goes to that
 * speaker it is mixed at unity, and a stream alone at its own full gain is
 * heard bit for bit at any level. Muted, or at nought, the mix is silence
 * all the same: a speaker whose control cannot silence it is not trusted
 * to, and the samples in the ring and in the controller's TDs - 40 ms -
 * stop at once rather than when the request lands.
 */
static bool master_on_speaker(void)
{
    return usb_active && usb != NULL && usb->master_hw != 0;
}

static int32_t master_in_mix(void)
{
    if (master_on_speaker()) {
        return (master_muted || master == 0) ? 0 : 256;
    }

    return master_muted ? 0 : master;
}

/* The master into the ring, then its count: `xhci` reads the pair after
 * the count, so it never sets half of a change. */
static void usb_tell_master(void)
{
    if (usb == NULL) {
        return;
    }

    usb->master = (uint32_t)master;
    usb->master_muted = master_muted ? 1u : 0u;
    RING_BARRIER();
    usb->master_set++;
}
static double        usb_phase;
/* The mix not yet converted, 32-bit stereo: a period, and the frames the
 * filter keeps behind its phase as taps. */
static unsigned char usb_carry[(HAL_SND_PERIOD_BYTES_MAX / 4u + 2u * PCM_SINC_HALF + 2u) * 8u];
static size_t        usb_have;          /* bytes of the mix not yet converted */
static struct pcm_sinc usb_sinc;        /* mix_rate to the speaker's, made once */
static uint32_t      usb_periods;       /* written into the ring, ever */

/*
 * **Which device plays** (`docs/usbaudio.md` U4): a name, "" for the
 * newest - a speaker while one is plugged in, the machine's own otherwise.
 * A name is that device whenever it is present and the machine's while it
 * is not, so a chosen speaker plugged in again has the sound back by
 * itself (decision 3). `opt/kosmos/audio=machine` starts with the
 * machine's; the person's choice is kept by `audio.lua` and sent again by
 * the Deskbar, since this server has no namespace to keep it in.
 */
static char          chosen[AUDIO_DEVICE_NAME_MAX];

/*
 * **Who is told when that changes** (AUDIO_OP_WATCH): a capability and the
 * code to pulse it with, as a folder's watch is. Grown as asked; a door
 * whose pulse fails is let go.
 */
struct watcher {
    long     cap;
    uint32_t code;
};

static struct watcher *watchers;
static unsigned      watchers_count, watchers_room;
static bool          tell_pending;
static uint32_t      told_generation;
static int           told_present = -1, told_active = -1;

static struct stream *find(uint32_t id)
{
    unsigned i;

    for (i = 0; i < STREAM_MAX; i++) {
        if (streams[i].open && streams[i].id == id) {
            return &streams[i];
        }
    }

    return NULL;
}

/*
 * One period out of the device, summed from whatever the rings hold.
 *
 * A stream whose ring is empty is skipped rather than waited for: one
 * client falling behind must not take the others down with it. Returns
 * false when nothing was mixed, and the caller must believe it - the Lua
 * version returned "worked" from a count that included empty streams, so it
 * never blocked, span at the top priority band, and took the desktop with
 * it.
 */
/*
 * One period summed from whatever the rings hold, into `out`, as 32-bit
 * stereo at the mix's rate - full scale at 2^31 - `period_bytes / 2`
 * samples of it. False when no ring had anything. Wherever it is going -
 * the machine's own device or a USB speaker - this is the one mix.
 *
 * **In 32 bits, summed in 64** (`docs/usbaudio.md` U10b). A stream's
 * sample is placed at the top of 32 bits and scaled there, so a gain below
 * unity keeps what it would have thrown away in 16, and the device that
 * takes 24 bits gets 24 of them. At unity a 16-bit sample is itself with
 * sixteen noughts under it, so narrowing back to 16 gives it back exactly.
 */
/*
 * A converting stream's next period of the mix, in `s->conv->out`: the
 * ring's periods taken into the carry and converted until `frames` of the
 * mix are there, or until the ring is dry - when what the filter held is
 * converted to its end and the rest of the period is silence. False only
 * when there was nothing at all.
 */
static bool converted(struct stream *s, unsigned frames)
{
    struct conv *c = s->conv;
    unsigned period = s->ring->period_bytes;

    for (;;) {
        size_t used = 0;
        long n;

        n = pcm_convert_wide(c->carry, c->have, (long)s->rate, (long)s->channels,
                                  (long)s->bits, 0, &c->phase, c->out + 2u * c->got,
                                  (long)(frames - c->got), &used, (long)mix_rate, &c->sinc);

        memmove(c->carry, c->carry + used, c->have - used);
        c->have -= used;
        c->got += (unsigned)n;

        if (c->got >= frames) {
            return true;
        }

        /*
         * The ring is dry with part of a period converted: that part is
         * mixed now, silence after it. Waiting for a whole period would
         * keep a stream's last few milliseconds - the end of the sound -
         * in here until it opened something else, and a client that is
         * merely late gets silence either way, as a format-0 one does.
         */
        if (audio_ring_acquire(&s->ring->write) - s->ring->read == 0) {
            /* What the filter was holding back for taps, converted to its
             * end with silence past it - so the sound ends where it was
             * written to, not a filter's length early and mid-cycle. */
            if (c->have > 0) {
                n = pcm_convert_wide(c->carry, c->have, (long)s->rate, (long)s->channels,
                                     (long)s->bits, 1, &c->phase, c->out + 2u * c->got,
                                     (long)(frames - c->got), &used, (long)mix_rate, &c->sinc);
                c->got += (unsigned)n;

                if (c->got >= frames) {
                    memmove(c->carry, c->carry + used, c->have - used);
                    c->have -= used;
                    return true;        /* more to come out next pass */
                }

                c->have = 0;            /* all of it out: the next starts afresh */
                c->phase = 0;
            }

            if (c->got == 0) {
                return false;
            }

            memset(c->out + 2u * c->got, 0, (frames - c->got) * 2u * sizeof(c->out[0]));
            c->got = frames;
            return true;
        }

        if (c->have + period > sizeof(c->carry)) {
            c->have = 0;                /* cannot happen: the filter keeps 33 */
        }

        memcpy(c->carry + c->have, audio_ring_slot(s->ring, s->ring->read), period);
        c->have += period;
        audio_ring_consumed(s->ring, s->ring->read + 1);
    }
}

/*
 * **Each stream's spectrum** (`docs/player.md` P10a): its 31 bands, run
 * over what it put into the mix - after its gain and the master's, so the
 * bars are what is heard - at the mix's rate, a period at a time, and
 * written into its own ring with the frame it ends on. `bands_in` is that
 * period as floats, made in the same loop that sums it.
 */
static struct audio_bands bands[STREAM_MAX];
static float bands_in[HAL_SND_PERIOD_BYTES_MAX / 2];

static void spectrum_out(unsigned i, unsigned samples)
{
    struct stream *s = &streams[i];
    struct audio_spectrum sp;

    if (bands[i].rate != mix_rate) {
        audio_bands_prepare(&bands[i], mix_rate);
    }

    audio_bands_run(&bands[i], bands_in, samples / 2u);
    audio_bands_take(&bands[i], sp.band_cdb, sp.rms_cdb, sp.peak_cdb);
    sp.pad = 0;

    /* In the stream's frames, as `frames_played` is: the frame this
     * period ends on, which the speaker reaches a device's depth later. */
    sp.at = s->convert ? s->consumed * s->rate / mix_rate : s->consumed;
    audio_ring_put_spectrum(s->ring, &sp);
}

static bool mix(int32_t *out)
{
    static int64_t acc[HAL_SND_PERIOD_BYTES_MAX / 2];

    unsigned samples = mix_frames * 2u;
    unsigned mixed = 0;
    unsigned i, k;

    if (samples > sizeof(acc) / sizeof(acc[0])) {
        samples = (unsigned)(sizeof(acc) / sizeof(acc[0]));
    }

    memset(acc, 0, samples * sizeof(acc[0]));

    for (i = 0; i < STREAM_MAX; i++) {
        struct stream *s = &streams[i];
        const int16_t *in;
        int32_t g, left, right, peak = 0;

        if (!s->open || !audio_ring_valid(s->ring)) {
            continue;
        }

        s->loud = false;

        /* Acquire: having seen this index, the samples behind it are there.
         * A converting stream may have a period in hand with its ring
         * empty, and `converted` is what knows. */
        if (!s->convert && audio_ring_acquire(&s->ring->write) - s->ring->read == 0) {
            s->peak = 0;
            continue;
        }

        /*
         * Balance is a pan applied to the gain rather than beside it: left
         * of centre attenuates the right channel and vice versa. That is
         * what a balance control does and is not what a *pan* law does - a
         * real pan holds the total power constant and needs a square root.
         * This is the simple one, and saying so beats implying the other.
         */
        g = s->muted ? 0 : ((s->gain * master_in_mix()) / 256);
        left = right = g;

        if (s->balance > 0) {
            left = (g * (100 - s->balance)) / 100;
        } else if (s->balance < 0) {
            right = (g * (100 + s->balance)) / 100;
        }

        /*
         * **A stream with a path of its own** (`audiograph.c`, G3): its
         * period at the mix's scale, through its effects, and summed as a
         * converted one is - which is the same sum, since a 16-bit sample
         * at the top of 32 bits is what the plain loop below multiplies.
         * A path that reaches no mix is taken and not heard, as a muted
         * stream's is.
         */
        if (!ag_stream_plain(s->id)) {
            static int32_t routed[HAL_SND_PERIOD_BYTES_MAX / 2];

            if (s->convert) {
                if (!converted(s, samples / 2u)) {
                    s->peak = 0;
                    continue;
                }

                memcpy(routed, s->conv->out, samples * sizeof(routed[0]));
                s->conv->got = 0;
            } else {
                in = (const int16_t *)(const void *)audio_ring_slot(s->ring, s->ring->read);

                for (k = 0; k < samples; k++) {
                    routed[k] = (int32_t)((uint32_t)(int32_t)in[k] << 16);
                }

                audio_ring_consumed(s->ring, s->ring->read + 1);
            }

            s->consumed += mix_frames;

            /* Not heard, and still counted as mixed: the device is fed
             * silence at its own pace, as it is for a muted stream, so the
             * ring is taken at the rate it plays and the clock goes on. */
            if (!ag_stream_run(s->id, routed, samples)) {
                s->peak = 0;
                mixed++;
                continue;
            }

            for (k = 0; k < samples; k++) {
                int32_t mag = (int32_t)((routed[k] < 0 ? -(int64_t)routed[k]
                                                       : (int64_t)routed[k]) >> 16);
                int32_t side = (k & 1u) ? right : left;

                if (mag > peak) {
                    peak = mag;
                }

                acc[k] += ((int64_t)routed[k] * side) / 256;
                bands_in[k] = (float)routed[k] * ((float)side / (256.0f * 2147483648.0f));
            }

            s->peak = (uint32_t)peak;
            s->loud = peak > 0 && (left > 0 || right > 0);
            spectrum_out(i, samples);
            mixed++;
            continue;
        }

        if (s->convert) {
            const int32_t *w;

            if (!converted(s, samples / 2u)) {
                s->peak = 0;
                continue;               /* not a whole period yet */
            }

            w = s->conv->out;

            for (k = 0; k < samples; k++) {
                int32_t mag = (int32_t)((w[k] < 0 ? -(int64_t)w[k] : (int64_t)w[k]) >> 16);
                int32_t side = (k & 1u) ? right : left;

                if (mag > peak) {
                    peak = mag;
                }

                acc[k] += ((int64_t)w[k] * side) / 256;
                bands_in[k] = (float)w[k] * ((float)side / (256.0f * 2147483648.0f));
            }

            s->peak = (uint32_t)peak;
            s->loud = peak > 0 && (left > 0 || right > 0);
            s->conv->got = 0;
            s->consumed += mix_frames;
            spectrum_out(i, samples);
            mixed++;
            continue;
        }

        in = (const int16_t *)(const void *)audio_ring_slot(s->ring,
                                                            s->ring->read);

        for (k = 0; k < samples; k++) {
            int32_t v = in[k];
            int32_t mag = (v < 0) ? -v : v;
            int32_t side = (k & 1u) ? right : left;

            if (mag > peak) {
                peak = mag;
            }

            /* Even samples are the left channel, odd the right: that is what
             * interleaved stereo means and the only place a balance fits. */
            acc[k] += ((int64_t)v * 65536 * side) / 256;
            bands_in[k] = (float)v * ((float)side / (256.0f * 32768.0f));
        }

        s->peak = (uint32_t)peak;
        s->loud = peak > 0 && (left > 0 || right > 0);
        audio_ring_consumed(s->ring, s->ring->read + 1);

        /* Taken, which is not yet heard: the device is holding some of what
         * was taken before this. `publish_positions` is where the two are
         * subtracted, and it is the only place that knows both. */
        s->consumed += mix_frames;
        spectrum_out(i, samples);
        mixed++;
    }

    if (mixed == 0) {
        return false;
    }

    /*
     * **The mix's own path** (G3): a limiter there is handed the sum before
     * any clip, so it holds the overs rather than meeting them cut.
     */
    if (!ag_master_plain()) {
        ag_master_run(acc, out, samples);
        mixes++;
        return true;
    }

    /*
     * Clipped rather than wrapped. Two streams at full scale sum past what
     * the mix holds, and wrapping turns a peak into the opposite sign - the
     * worst noise a mixer can make.
     */
    for (k = 0; k < samples; k++) {
        int64_t v = acc[k];

        if (v > INT32_MAX) { v = INT32_MAX; }
        if (v < INT32_MIN) { v = INT32_MIN; }

        out[k] = (int32_t)v;
    }

    mixes++;
    return true;
}

/* Narrowing to the device's size: `pcm_narrow` in `pcmconvert.h`, exact
 * when it can be and dithered when not (U10 point 4), with this server's
 * one seed. */
static uint32_t dither_seed = 0x2545f491u;

static int32_t narrowed(int32_t v, unsigned bits)
{
    return pcm_narrow(v, bits, &dither_seed);
}

static bool refill(void)
{
    static int32_t wide[HAL_SND_PERIOD_BYTES_MAX / 2];
    static int16_t out[HAL_SND_PERIOD_BYTES_MAX / 2];
    unsigned queued, k;

    if (period_bytes == 0) {
        return false;
    }

    queued = (unsigned)kosmos_snd_queued();

    /* Filled once before it counts: a stream starts with an empty device,
     * and that is not the device running dry. */
    if (device_primed) {
        if (queued == 0) {
            device_dry++;
        }
    } else if (queued >= device_depth) {
        device_primed = true;
    }

    if (queued >= device_depth) {
        return false;                   /* the device has all it is to hold */
    }

    if (!mix(wide)) {
        return false;
    }

    /* The machine's device takes sixteen bits. */
    for (k = 0; k < period_bytes / 2; k++) {
        out[k] = (int16_t)narrowed(wide[k], 16);
    }

    kosmos_snd_write(out, (unsigned long)period_bytes);
    clock_feed(mix_frames);
    return true;
}

/*
 * A stream made ready for the mix as it now runs: mixed sample for sample
 * when it is the mix's own format - its rate, 16 bits, two channels, so its
 * ring's period is a mix period exactly - and through its converter when it
 * is anything else, the filter made for its rate to the mix's.
 */
static void tune(unsigned i)
{
    struct stream *s = &streams[i];
    struct conv *c = &convs[i];

    s->convert = !(s->rate == mix_rate && s->bits == 16 && s->channels == 2);
    s->conv = NULL;

    if (s->convert) {
        c->have = 0;
        c->phase = 0;
        c->got = 0;

        if (s->rate != mix_rate && (c->sinc.in_rate != (long)s->rate
                                    || c->sinc.out_rate != (long)mix_rate)) {
            pcm_sinc_prepare(&c->sinc, (long)s->rate, (long)mix_rate);
        }

        s->conv = c;
    }
}

/*
 * **The mix moved to another rate** (`docs/usbaudio.md` U10d): the
 * speaker's, when it plays one the mix can run at, and the machine's again
 * when it goes. A period of the mix stays as long as the machine's - its
 * frames are that time at the new rate - so every ring, made once at the
 * machine's, still lands on it. Each open stream is tuned again: a format-0
 * stream into a 96 kHz mix is converted from then on, and a 96 kHz stream
 * stops being. What a stream has been taken of is kept, in the new rate's
 * frames, so its position does not jump.
 *
 * What a converter held when the rate changed is let go: the speaker has
 * just been quiet for the switch anyway, and the held part is under a
 * period.
 */
static void set_mix_rate(uint32_t rate)
{
    unsigned i;

    if (rate == mix_rate || rate == 0 || period_frames == 0) {
        return;
    }

    for (i = 0; i < STREAM_MAX; i++) {
        if (streams[i].open) {
            streams[i].consumed = streams[i].consumed * rate / mix_rate;
        }
    }

    clock_rate(mix_rate, rate);
    mix_rate = rate;
    mix_frames = audio_period_frames(period_frames, device_rate, rate);
    ag_rate(rate);

    for (i = 0; i < STREAM_MAX; i++) {
        if (streams[i].open) {
            tune(i);
        }
    }
}

/* The fastest rate the mix can run at: a period of it fills what `mix`
 * and a converter hold. */
static uint32_t mix_rate_most(void)
{
    return period_frames == 0 ? 0
         : (uint32_t)((uint64_t)MIX_FRAMES_MOST * device_rate / period_frames);
}

/*
 * Whether the mix goes to a USB speaker now, and the ring taken up afresh
 * when it is a speaker not seen before: the conversion's phase and what it
 * carried belong to the last one.
 */
static bool usb_present(void)
{
    /* Switching counts as there: `xhci` clears and sets `present` again
     * inside a switch, and the sound is not the machine's meanwhile. */
    bool here = usb != NULL && usb->magic == USB_AUDIO_MAGIC
                && (usb->switching != 0 || usb->present != 0);

    RING_BARRIER();
    return here;
}

static bool machine_present(void)
{
    return period_bytes != 0;
}

static bool chosen_is(const char *name)
{
    return strncmp(chosen, name, AUDIO_DEVICE_NAME_MAX) == 0;
}

/* The speaker plays when it is chosen, when nothing is, or when there is
 * no other device to play on. */
static bool usb_wanted(void)
{
    if (!usb_present()) {
        return false;
    }

    return chosen[0] == 0 || !machine_present() || chosen_is(usb->name);
}

/*
 * **What the speaker is asked for** (U10d): the best of the streams open -
 * the highest rate any has, and the most bits - written for `xhci`, which
 * holds it to what the speaker offers. Format 0 is the machine's 44.1/16.
 * With nothing open it is left as it was, so a speaker is not switched back
 * and forth by silence; the next stream asks again.
 */
static void usb_ask(void)
{
    uint32_t rate = 0, bits = 0, most = mix_rate_most();
    unsigned i;

    for (i = 0; i < STREAM_MAX; i++) {
        if (streams[i].open) {
            rate = streams[i].rate > rate ? streams[i].rate : rate;
            bits = streams[i].bits > bits ? streams[i].bits : bits;
        }
    }

    if (rate == 0) {
        return;
    }

    rate = rate > most ? most : rate;

    if (usb->want_rate != rate || usb->want_bits != bits) {
        usb->want_bits = bits;
        RING_BARRIER();
        usb->want_rate = rate;
    }
}

static void usb_check(void)
{
    bool here = usb_wanted();
    uint32_t generation;

    RING_BARRIER();

    if (!here) {
        usb_active = false;
        usb_quiet = false;
        set_mix_rate(device_rate);
        return;
    }

    /*
     * **Quiet while its setting changes**: nothing mixed, nothing written,
     * and the streams' rings hold what they are given until it is done.
     * The new format comes with a new generation, below.
     */
    if (usb->switching != 0) {
        usb_quiet = true;
        return;
    }

    usb_quiet = false;
    generation = usb->generation;

    if (!usb_active || generation != usb_generation) {
        usb_generation = generation;
        usb_phase = 0;
        usb_have = 0;

        /* The mix at the speaker's rate, where it fits; at the machine's
         * otherwise, converted at the door as before U10d. */
        set_mix_rate(usb->rate != 0 && usb->rate <= mix_rate_most()
                     ? usb->rate : device_rate);

        if (usb->rate != 0 && usb->rate != mix_rate
            && (usb_sinc.in_rate != (long)mix_rate
                || usb_sinc.out_rate != (long)usb->rate)) {
            pcm_sinc_prepare(&usb_sinc, (long)mix_rate, (long)usb->rate);
        }
        usb_keep = usb->rate / 1000u * USB_AUDIO_KEEP_MS;
        usb_short = 0;
        usb_short_seen = usb->starved;
        usb_was_fresh = false;

        if (usb_keep > usb->frames / 2u) {
            usb_keep = usb->frames / 2u;
        }
    }

    usb_active = usb->rate != 0 && usb->frames != 0
                 && usb->subframe >= 2 && usb->subframe <= 4
                 && usb->channels != 0;
}

/*
 * One period into the USB speaker's ring, converted, while it holds less
 * than `usb_keep` of the speaker's time. False when it has enough or there
 * was nothing to mix - as `refill`, so the loop sleeps.
 */
static bool refill_usb(void)
{
    static int32_t wide[HAL_SND_PERIOD_BYTES_MAX / 2];
    /* Converted: up to 96 kHz from 44.1, so three periods' frames. */
    static int32_t converted[(HAL_SND_PERIOD_BYTES_MAX / 4) * 3 * 2];
    uint64_t write = usb->write;
    uint64_t waiting = write - usb_audio_load(&usb->read);
    unsigned bytes = mix_frames * 8u;           /* the mix, 32-bit stereo */
    unsigned bits = usb->subframe * 8u;
    size_t used = 0;
    bool fresh;
    long n, i;

    if (waiting >= usb_keep || period_bytes == 0) {
        return false;
    }

    /*
     * **Nothing mixed, and the filter still holding the end of the
     * sound**: converted to its end, silence past it, and the carry
     * emptied. Without this the last 33 frames of every sound played on a
     * speaker waited here for the next one, and the sound was cut a
     * filter's length early, mid-cycle, where the sinc rings (`testing.md`
     * 18.1010).
     */
    fresh = mix(wide);

    /*
     * **A gap heard in the middle of the sound, and the margin it buys**
     * (24 November 2026). `xhci` counts every interval it found the ring
     * short and filled with silence - which is also every interval of a
     * pause, so only what it counted between two periods that both had
     * sound is a gap somebody heard: on the M700 the M60 crackled and
     * pumped while this server went up to 37 ms between turns against
     * 23 ms kept. Each such gap keeps 5 ms more, up to half the ring, so a
     * busy machine pays latency rather than clicks and a quiet one keeps
     * the 23 ms Groove wants. It starts again with each speaker.
     */
    {
        uint32_t counted = usb->starved;

        if (fresh && usb_was_fresh && counted != usb_short_seen) {
            usb_short += counted - usb_short_seen;
            usb_keep += usb->rate / 1000u * USB_AUDIO_KEEP_STEP_MS;

            if (usb_keep > usb->frames / 2u) {
                usb_keep = usb->frames / 2u;
            }
        }

        usb_short_seen = counted;
        usb_was_fresh = fresh;
    }

    if (!fresh && usb_have == 0) {
        return false;
    }

    if (fresh) {
        if (usb_have + bytes > sizeof(usb_carry)) {
            usb_have = 0;               /* cannot happen: the filter keeps 31 */
        }

        memcpy(usb_carry + usb_have, wide, bytes);
        usb_have += bytes;
    }

    n = pcm_convert_wide(usb_carry, usb_have, (long)mix_rate, 2, 32, !fresh,
                         &usb_phase, converted,
                         (long)(sizeof(converted) / sizeof(converted[0]) / 2), &used,
                         (long)usb->rate, &usb_sinc);

    if (fresh) {
        memmove(usb_carry, usb_carry + used, usb_have - used);
        usb_have -= used;
    } else {
        usb_have = 0;                   /* all of it out: the next starts afresh */
        usb_phase = 0;
    }

    for (i = 0; i < n && waiting + (uint64_t)i < usb->frames; i++) {
        uint8_t *at = usb_audio_at(usb, write + (uint64_t)i);
        int32_t l = narrowed(converted[2 * i], bits);
        int32_t r = narrowed(converted[2 * i + 1], bits);
        unsigned ch, b;

        /* As `usb_audio_put`, at the speaker's own size rather than 16. */
        for (ch = 0; ch < usb->channels; ch++) {
            int32_t v = usb->channels == 1 ? (int32_t)(((int64_t)l + r) / 2)
                      : ch == 0 ? l : ch == 1 ? r : 0;

            for (b = 0; b < usb->subframe; b++) {
                *at++ = (uint8_t)((uint32_t)v >> (8u * b));
            }
        }
    }

    usb_audio_store(&usb->write, write + (uint64_t)i);
    usb_periods++;

    if (fresh) {
        clock_feed(mix_frames);         /* what went into the converter */
    }

    return true;
}

/*
 * Tell each client where its stream has actually got to.
 *
 * **The device queue is the whole difficulty**, and it is why this cannot
 * live on the client's side of the region. A client knows what it wrote and
 * the ring says what was taken, but between "taken" and "heard" sit up to
 * `device_depth` periods that only this process can see. Without this, a
 * position is wrong by the depth of the device - about 23 ms - which is
 * small enough to look right and large enough to be useless for the two
 * things a position is for.
 *
 * Every open stream, every turn of the loop. Eight streams and two stores
 * each against a mixing pass that touches a thousand samples: this is not
 * where the time goes, and a position that is fresh only when somebody asks
 * for it would need somebody to ask.
 */
/* What the output holds and has not yet played, in the mix's frames. A
 * USB speaker: what is in its ring and on the controller's, back in the
 * mix's frames, and what waits to be converted. */
static unsigned output_held(void)
{
    if (usb_active) {
        uint64_t ahead = usb->write - usb_audio_load(&usb->played);

        return (unsigned)(ahead * mix_rate / usb->rate) + (unsigned)(usb_have / 8u);
    }

    return (unsigned)kosmos_snd_queued() * period_frames;
}

/*
 * The pair written, by sequence: odd while the fields change, even again
 * after. The release fence keeps the odd number ahead of the fields and the
 * releasing store keeps the fields ahead of the even one, which is all a
 * reader's two loads of `sequence` need - one writer, so no lock.
 */
static void clock_write(uint64_t frames, uint64_t at, uint32_t rate)
{
    uint32_t seq = clock_page->sequence;

    __atomic_store_n(&clock_page->sequence, seq + 1u, __ATOMIC_RELAXED);
    __atomic_thread_fence(__ATOMIC_RELEASE);
    clock_page->frames = frames;
    clock_page->at_counter = at;
    clock_page->rate = rate;
    clock_page->counter_hz = counter_hz;
    clock_page->playing = clock_running ? 1u : 0u;
    __atomic_store_n(&clock_page->sequence, seq + 2u, __ATOMIC_RELEASE);
}

/* Media time at `now` by the last pair, as a reader works it out. */
static uint64_t clock_now(uint64_t now)
{
    uint64_t since = now - clock_page->at_counter;

    if (clock_page->rate == 0 || counter_hz == 0) {
        return clock_page->frames;
    }

    /* In two halves, so a long silence cannot overflow the product. */
    return clock_page->frames + (since / counter_hz) * clock_page->rate
           + (since % counter_hz) * clock_page->rate / counter_hz;
}

/* A period went to the output: the first of a run starts it where media
 * time stands. */
static void clock_feed(unsigned frames)
{
    if (clock_page == NULL) {
        return;
    }

    if (!clock_running) {
        clock_base = clock_now(kosmos_ticks());
        clock_fed = 0;
        clock_running = true;
    }

    clock_fed += frames;
}

/* The output's rate changed: media time is carried over into the new
 * rate's frames, and so is the run's account of itself. */
static void clock_rate(uint32_t from, uint32_t to)
{
    uint64_t now;

    if (clock_page == NULL || from == 0 || to == 0 || from == to) {
        return;
    }

    now = kosmos_ticks();
    clock_base = clock_base * to / from;
    clock_fed = clock_fed * to / from;
    clock_page->epoch_frames = clock_now(now) * to / from;
    clock_page->outputs++;
    clock_write(clock_page->epoch_frames, now, to);
}

/* Every turn: the clock steered toward what the output has played. */
static void clock_turn(unsigned held)
{
    uint64_t now, was, played;
    int64_t err, step, floor;

    if (clock_page == NULL || !clock_running) {
        return;
    }

    now = kosmos_ticks();
    was = clock_now(now);
    played = clock_base + (clock_fed > held ? clock_fed - held : 0);
    err = (int64_t)(played - was);
    step = err / 4;
    floor = -(int64_t)(was - clock_page->frames) / 2;

    if (step < floor) {
        step = floor;                   /* slowed, never sent back */
    }

    if (held == 0) {
        clock_running = false;          /* played out: on by the counter */
    }

    clock_write(was + (uint64_t)step, now, mix_rate);
}

static void publish_positions(void)
{
    unsigned held = output_held();
    unsigned i;

    clock_turn(held);

    for (i = 0; i < STREAM_MAX; i++) {
        struct stream *s = &streams[i];
        uint64_t at;

        if (!s->open || !audio_ring_valid(s->ring)) {
            continue;
        }

        /* In the stream's own frames: a converting stream's position is
         * the mix's, at its rate. */
        at = s->convert
             ? audio_frames_played(s->consumed, (uint64_t)held) * s->rate / mix_rate
             : audio_frames_played(s->consumed, (uint64_t)held);

        /*
         * **A position never goes back.** `held` is the whole device's,
         * and it keeps moving after this stream has stopped writing - the
         * device fed by others, or its queue read off a buffer that goes
         * round - so a paused stream's position swung back and forth across
         * its last few periods. Its reader took each swing for a spectrum
         * not yet drawn, and Music's bars stood at the last level for as
         * long as the song was paused (`testing.md` 18.1187).
         */
        if (at < s->said) {
            at = s->said;
        }

        s->said = at;
        audio_ring_position(s->ring, at);
    }
}

static void do_open(const struct audio_request *req, long cap,
                    struct audio_reply *rep)
{
    unsigned i;
    long at;

    if (period_bytes == 0) {
        rep->error = AUDIO_ERR_NO_DEVICE;
        return;
    }

    if (cap < 0) {
        rep->error = AUDIO_ERR_NO_RING;      /* control, but no data path */
        return;
    }

    for (i = 0; i < STREAM_MAX; i++) {
        if (!streams[i].open) {
            break;
        }
    }

    if (i == STREAM_MAX) {
        rep->error = AUDIO_ERR_FULL;
        return;
    }

    {
        uint32_t rate = req->rate, bits = req->bits, channels = req->channels;
        bool zero = rate == 0 && bits == 0 && channels == 0;

        if (zero) {
            rate = device_rate;
            bits = 16;
            channels = 2;
        }

        if (!audio_format_valid(rate, bits, channels)) {
            kosmos_cap_drop(cap);       /* the ring is the client's; our name for it goes */
            rep->error = AUDIO_ERR_FORMAT;
            return;
        }

        at = kosmos_mem_map(cap);

        if (at < 0 || !audio_ring_valid((struct audio_ring *)(uintptr_t)at)) {
            rep->error = AUDIO_ERR_NO_RING;
            return;
        }

        /*
         * The ring is held to the format: a period as long as the
         * machine's, in the stream's frames - the machine's whatever the mix
         * is running at, since the mix follows a speaker and a ring is made
         * once. One that is not would be converted at
         * the wrong length, and the sound would drift from its pictures by
         * the difference, quietly, for as long as it played.
         */
        if (((struct audio_ring *)(uintptr_t)at)->period_bytes
            != audio_period_frames(period_frames, device_rate, rate) * channels * (bits / 8u)) {
            (void)kosmos_share_unmap((unsigned long)at,
                                     (AUDIO_RING_DATA
                                      + ((struct audio_ring *)(uintptr_t)at)->periods
                                        * ((struct audio_ring *)(uintptr_t)at)->period_bytes
                                      + 4095u) / 4096u);
            kosmos_cap_drop(cap);
            rep->error = AUDIO_ERR_FORMAT;
            return;
        }

        streams[i].rate = rate;
        streams[i].bits = bits;
        streams[i].channels = channels;
        tune(i);
    }

    streams[i].open = true;
    streams[i].id = next_id++;
    streams[i].cap = cap;
    streams[i].ring = (struct audio_ring *)(uintptr_t)at;
    streams[i].gain = 256;
    streams[i].balance = 0;
    streams[i].muted = false;
    streams[i].peak = 0;
    streams[i].loud = false;
    streams[i].consumed = 0;
    streams[i].said = 0;

    /*
     * **A ring this machine had before, opened again** (`docs/restart.md`,
     * step 4): the client of a server that died, asking a fresh one for the
     * number it had. Given it, and its fader, when the page lists it and no
     * open stream has it; and its position goes on from where the ring
     * says it had got to, so a film's pictures keep their clock. Anything
     * else is a new stream with a new number.
     */
    if (req->stream != 0 && find(req->stream) == NULL) {
        unsigned k;

        for (k = 0; k < AUDIO_LIST_MAX; k++) {
            struct audio_kept_entry *e = &unclaimed[k];

            if (e->id != 0 && e->id == req->stream) {
                next_id--;
                streams[i].id = e->id;
                streams[i].gain = (e->gain >= 0 && e->gain <= 256) ? e->gain : 256;
                streams[i].balance = (e->balance >= -100 && e->balance <= 100)
                                     ? e->balance : 0;
                streams[i].muted = e->muted == 1;
                streams[i].consumed = audio_ring_played(streams[i].ring);
                streams[i].said = streams[i].consumed;
                memset(e, 0, sizeof(*e));
                break;
            }
        }
    }

    if (streams[i].consumed == 0) {
        /* Zeroed here as well as in the client's `ring_create`, because a
         * slot that has been used before is carrying the last stream's
         * position and the client would read it before the first period
         * was ever mixed. */
        audio_ring_position(streams[i].ring, 0);
        streams[i].ring->spectra = 0;   /* and its spectra, for the same reason */
    }

    audio_bands_prepare(&bands[i], mix_rate);

    /* The name is the client's own and nothing checks it: two copies of one
     * program get two streams called the same thing, which is right - they
     * are two things making a noise and each wants its own fader. */
    memcpy(streams[i].name, req->name, AUDIO_NAME_MAX);
    streams[i].name[AUDIO_NAME_MAX - 1] = '\0';

    keep();
    rep->error = AUDIO_OK;
    rep->stream = streams[i].id;
    rep->period = streams[i].ring->period_bytes;
    rep->periods = device_depth;
}

static void do_close(const struct audio_request *req, struct audio_reply *rep)
{
    struct stream *s = find(req->stream);

    if (s == NULL) {
        rep->error = AUDIO_ERR_NO_STREAM;
        return;
    }

    /*
     * The ring was the client's memory and this process only borrowed a view
     * of it. Unmapped before the capability is dropped, because after the
     * drop this process may have no right to name those pages - and dropping
     * first would leave a window where they could be freed underneath a
     * mapping still held here.
     */
    if (s->ring != NULL) {
        unsigned long bytes = AUDIO_RING_DATA
                              + (unsigned long)s->ring->periods
                                * s->ring->period_bytes;

        kosmos_share_unmap((unsigned long)(uintptr_t)s->ring,
                           (bytes + 4095UL) / 4096UL);
    }

    kosmos_cap_drop(s->cap);
    ag_stream_closed(s->id);
    memset(s, 0, sizeof(*s));
    keep();
    rep->error = AUDIO_OK;
}

static void do_set(const struct audio_request *req, struct audio_reply *rep)
{
    struct stream *s;

    /* Master first, and on its own: a request that only moves the master
     * names no stream and must not be refused for it. */
    if (req->master_muted >= 0) {
        master_muted = (req->master_muted != 0);
    }

    if (req->master >= 0) {
        master = (req->master > 256) ? 256 : req->master;
    }

    if (req->master_muted >= 0 || req->master >= 0) {
        usb_tell_master();              /* the speaker's own, U10g */
    }

    if (req->stream == 0) {
        keep();
        rep->error = AUDIO_OK;
        return;
    }

    s = find(req->stream);

    if (s == NULL) {
        keep();
        rep->error = AUDIO_ERR_NO_STREAM;
        return;
    }

    if (req->gain >= 0)    { s->gain = (req->gain > 256) ? 256 : req->gain; }
    if (req->balance >= -100 && req->balance <= 100) { s->balance = req->balance; }
    if (req->muted >= 0)   { s->muted = (req->muted != 0); }

    keep();
    rep->error = AUDIO_OK;
}

/*
 * **What a fresh server will need, written down** (`struct audio_kept`):
 * after every open, close, set and choice. The entries are written first
 * and the numbering last, so a server that dies halfway leaves a page
 * whose every entry is still one this server had.
 */
static void keep(void)
{
    unsigned i, k = 0;

    if (kept == NULL) {
        return;
    }

    for (i = 0; i < STREAM_MAX && k < AUDIO_LIST_MAX; i++) {
        if (streams[i].open) {
            kept->entry[k].id = streams[i].id;
            kept->entry[k].gain = streams[i].gain;
            kept->entry[k].balance = streams[i].balance;
            kept->entry[k].muted = streams[i].muted ? 1u : 0u;
            k++;
        }
    }

    for (i = 0; i < AUDIO_LIST_MAX && k < AUDIO_LIST_MAX; i++) {
        if (unclaimed[i].id != 0) {
            kept->entry[k++] = unclaimed[i];
        }
    }

    for (; k < AUDIO_LIST_MAX; k++) {
        memset(&kept->entry[k], 0, sizeof(kept->entry[k]));
    }

    kept->master = master;
    kept->master_muted = master_muted ? 1u : 0u;
    memcpy(kept->chosen, chosen, sizeof(kept->chosen));
    kept->next_id = next_id;
    kept->magic = AUDIO_KEPT_MAGIC;
}

/*
 * **What is done to a stream on its way out** (U10e), as
 * `AUDIO_INEXACT_*`: the output is the speaker while one plays and the
 * machine's device, at sixteen bits, otherwise. A stream's samples reach it
 * unchanged only at its own rate, at unity, alone, and no wider than it.
 */
static uint32_t inexact(const struct stream *s)
{
    uint32_t out_rate = usb_active ? usb->rate : device_rate;
    uint32_t out_bits = usb_active ? usb->subframe * 8u : 16u;
    uint32_t why = 0;
    unsigned i;

    if (s->rate != out_rate) {
        why |= AUDIO_INEXACT_RATE;
    }

    /* The master is not a stream's volume where the speaker carries it
     * (U10g) - only nought, or muted, which the mix still makes silence. */
    if (s->gain != 256 || s->balance != 0 || s->muted || master_muted
        || (master_on_speaker() ? master == 0 : master != 256)) {
        why |= AUDIO_INEXACT_VOLUME;
    }

    for (i = 0; i < STREAM_MAX; i++) {
        if (&streams[i] != s && streams[i].open && streams[i].loud) {
            why |= AUDIO_INEXACT_MIXED;
            break;
        }
    }

    if (s->bits > out_bits) {
        why |= AUDIO_INEXACT_NARROWED;
    }

    if (!ag_stream_plain(s->id) || !ag_master_plain()) {
        why |= AUDIO_INEXACT_EFFECTS;
    }

    return why;
}

static void do_streams(struct audio_reply *rep)
{
    unsigned i;

    rep->error = AUDIO_OK;
    rep->master = (uint32_t)master;
    rep->master_muted = master_muted ? 1u : 0u;
    rep->period = period_bytes;
    rep->periods = device_depth;
    rep->mixes = mixes;
    rep->starved = starved;
    rep->late = late;
    rep->kept = device_depth;
    rep->device_dry = device_dry;
    rep->speaker_short = usb_active ? usb_short : 0;
    rep->speaker_keep = usb_active && usb->rate != 0
                        ? (uint32_t)((uint64_t)usb_keep * 1000000u / usb->rate) : 0;
    rep->count = 0;

    for (i = 0; i < STREAM_MAX && rep->count < AUDIO_LIST_MAX; i++) {
        struct stream *s = &streams[i];
        struct audio_stream_info *o;

        if (!s->open) {
            continue;
        }

        o = &rep->list[rep->count++];
        o->stream = s->id;
        o->gain = (uint32_t)s->gain;
        o->balance = s->balance;
        o->muted = s->muted ? 1u : 0u;
        o->peak = s->peak;
        o->queued = audio_ring_valid(s->ring) ? audio_ring_ready(s->ring) : 0u;
        o->rate = s->rate;
        o->bits = s->bits;
        o->channels = s->channels;
        o->inexact = inexact(s);
        memcpy(o->name, s->name, AUDIO_NAME_MAX);
    }
}

/*
 * **Every output, and the one playing** (U4): the machine's own first, as
 * Mixer lists it, then a speaker in the ring.
 */
static void do_devices(struct audio_reply *rep)
{
    struct audio_device_info *d;

    rep->error = AUDIO_OK;
    rep->devices_count = 0;
    memcpy(rep->chosen, chosen, sizeof(rep->chosen));

    if (machine_present()) {
        d = &rep->devices[rep->devices_count++];
        d->id = AUDIO_DEVICE_MACHINE;
        d->playing = usb_active ? 0u : 1u;
        d->rate = device_rate;
        d->bits = 16;
        d->channels = period_frames != 0 ? period_bytes / (2u * period_frames) : 2u;
        d->bits_offered = AUDIO_BITS_16;
        d->rates[0] = device_rate;
        memcpy(d->name, AUDIO_MACHINE_NAME, sizeof(AUDIO_MACHINE_NAME));
    }

    if (usb_present()) {
        unsigned i;

        d = &rep->devices[rep->devices_count++];
        d->id = AUDIO_DEVICE_USB;
        d->playing = usb_active ? 1u : 0u;
        d->rate = usb->rate;
        d->bits = usb->subframe * 8u;
        d->channels = usb->channels;
        d->bits_offered = usb->bits_offered;
        d->vendor = usb->vendor;
        d->product = usb->product;

        for (i = 0; i < AUDIO_RATES_MAX && i < USB_AUDIO_RATES; i++) {
            d->rates[i] = usb->rates[i];
        }

        memcpy(d->name, usb->name, sizeof(d->name));
        d->name[sizeof(d->name) - 1] = 0;
    }
}

static void do_choose(const struct audio_request *req, struct audio_reply *rep)
{
    memcpy(chosen, req->device, sizeof(chosen));
    chosen[sizeof(chosen) - 1] = 0;
    tell_pending = true;
    keep();
    do_devices(rep);
}

static void do_watch(const struct audio_request *req, long cap,
                     struct audio_reply *rep)
{
    if (cap < 0) {
        rep->error = AUDIO_ERR_BAD_OP;
        return;
    }

    if (watchers_count == watchers_room) {
        unsigned room = watchers_room ? watchers_room * 2u : 8u;
        struct watcher *more = realloc(watchers, room * sizeof(*more));

        if (more == NULL) {
            (void)kosmos_cap_drop(cap);
            rep->error = AUDIO_ERR_FULL;
            return;
        }

        watchers = more;
        watchers_room = room;
    }

    watchers[watchers_count].cap = cap;
    watchers[watchers_count].code = req->stream;
    watchers_count++;
    rep->error = AUDIO_OK;
}

static void unwatch_at(unsigned i)
{
    (void)kosmos_cap_drop(watchers[i].cap);
    watchers[i] = watchers[--watchers_count];
}

static void do_unwatch(const struct audio_request *req, struct audio_reply *rep)
{
    unsigned i;

    for (i = 0; i < watchers_count; i++) {
        if (watchers[i].code == req->stream) {
            unwatch_at(i);
            break;
        }
    }

    rep->error = AUDIO_OK;
}

/* Every watcher pulsed when a speaker came or went, or the one playing
 * changed, or a choice was made. */
static void tell(void)
{
    int present = usb_present() ? 1 : 0;
    int active = usb_active ? 1 : 0;
    uint32_t generation = present ? usb->generation : told_generation;
    unsigned i = 0;

    if (!tell_pending && present == told_present && active == told_active
        && generation == told_generation) {
        return;
    }

    tell_pending = false;
    told_present = present;
    told_active = active;
    told_generation = generation;

    while (i < watchers_count) {
        if (kosmos_pulse(watchers[i].cap, watchers[i].code, 0) < 0) {
            unwatch_at(i);
        } else {
            i++;
        }
    }
}

/* ---------------------------------------------------------- the graph */

static bool stream_is_open(uint32_t id)
{
    return find(id) != NULL;
}

static void do_nodes(const struct audio_request *req, struct audio_reply *rep)
{
    uint32_t open[STREAM_MAX];
    unsigned i, count = 0;

    for (i = 0; i < STREAM_MAX; i++) {
        if (streams[i].open) {
            open[count++] = streams[i].id;
        }
    }

    ag_nodes(req->node, open, count, rep);
    rep->error = AUDIO_OK;
}

/*
 * A graph request. Each is a change made between two periods - this is the
 * thread that mixes - so a knob turned is heard from the next period whole,
 * never from the middle of one.
 */
static void do_graph(const struct audio_request *req, struct audio_reply *rep)
{
    switch (req->op) {
    case AUDIO_OP_NODES:
        do_nodes(req, rep);
        break;
    case AUDIO_OP_NODE_ADD:
        if (req->stream != 0 && !stream_is_open(req->stream)) {
            rep->error = AUDIO_ERR_NO_STREAM;
        } else {
            rep->error = ag_add(&req->params, req->stream, &rep->node);
        }
        break;
    case AUDIO_OP_NODE_SET:
        rep->error = ag_set(req->node, &req->params);
        break;
    case AUDIO_OP_NODE_GET:
        rep->error = ag_get(req->node, &rep->graph.params);
        break;
    case AUDIO_OP_NODE_REMOVE:
        rep->error = ag_remove(req->node);
        break;
    case AUDIO_OP_CONNECT:
        rep->error = ag_connect(req->node, req->to, stream_is_open);
        break;
    case AUDIO_OP_DISCONNECT:
        rep->error = ag_disconnect(req->node, stream_is_open);
        break;
    default:
        rep->error = AUDIO_ERR_BAD_OP;
        break;
    }
}

static void answer(const struct message *in, uint64_t sender, long cap)
{
    /* A pulse - the USB driver's "look at the ring", or anybody's - has
     * nobody to answer, and the loop looks at the ring on every turn. */
    if (in->tag == KOSMOS_PULSE_TAG) {
        return;
    }

    struct message out;
    struct audio_reply *rep = (struct audio_reply *)(void *)out.data;
    const struct audio_request *req =
        (const struct audio_request *)(const void *)in->data;

    memset(&out, 0, sizeof(out));
    out.tag = in->tag;
    out.length = (uint32_t)sizeof(*rep);
    out.cap_plus_one = 0;

    /*
     * Whole, for what it asks: everything before the graph ends at
     * `channels`, which is all a program built before G3 sends; the graph's
     * operations need the rest.
     */
    if (in->length < AUDIO_REQUEST_BEFORE_GRAPH
        || (req->op >= AUDIO_OP_NODES && in->length < sizeof(*req))) {
        rep->error = AUDIO_ERR_BAD_OP;
        (void)kosmos_reply(sender, &out);
        return;
    }

    switch (req->op) {
    case AUDIO_OP_OPEN:    do_open(req, cap, rep); break;
    case AUDIO_OP_CLOSE:   do_close(req, rep);     break;
    case AUDIO_OP_SET:     do_set(req, rep);       break;
    case AUDIO_OP_STREAMS: do_streams(rep);        break;
    case AUDIO_OP_DEVICES: do_devices(rep);        break;
    case AUDIO_OP_CHOOSE:  do_choose(req, rep);    break;
    case AUDIO_OP_WATCH:   do_watch(req, cap, rep); break;
    case AUDIO_OP_UNWATCH: do_unwatch(req, rep);   break;
    case AUDIO_OP_NODES:
    case AUDIO_OP_NODE_ADD:
    case AUDIO_OP_NODE_SET:
    case AUDIO_OP_NODE_GET:
    case AUDIO_OP_NODE_REMOVE:
    case AUDIO_OP_CONNECT:
    case AUDIO_OP_DISCONNECT: do_graph(req, rep); break;
    case AUDIO_OP_CLOCK:
        if (clock_ro < 0) {
            rep->error = AUDIO_ERR_NO_DEVICE;
        } else {
            out.cap_plus_one = (uint32_t)clock_ro + 1u;
        }
        break;
    default:               rep->error = AUDIO_ERR_BAD_OP; break;
    }

    (void)kosmos_reply(sender, &out);
}

static bool anyone_open(void)
{
    unsigned i;

    for (i = 0; i < STREAM_MAX; i++) {
        if (streams[i].open) {
            return true;
        }
    }

    return false;
}

/*
 * The loop. Never returns.
 *
 * Its shape is the one thing here that took a whole day to get right, so it
 * is worth stating plainly:
 *
 *   - Mix while the device has room and any ring has samples.
 *   - Otherwise wait for a message *or* a tick, whichever comes first.
 *   - Wait for a message alone only when no stream is open at all.
 *
 * The last line is the one that is not obvious. A client with a ring
 * announces nothing - it writes into shared memory and sends no message -
 * so "no ring has samples right now" is true for a moment just after `open`
 * and means nothing. Blocking on that slept through every stream that never
 * spoke. Nothing can begin playing without an `open` first, and that *is* a
 * message, so an idle machine still blocks and an idle desktop is idle.
 */
void audio_server(long endpoint, long usb_ring, long kept_cap, long clock_cap)
{
    struct sysinfo info;
    unsigned long last_turn = 0;
    unsigned long us;
    unsigned channels;

    /*
     * **In the audio band from its first instruction** (`kernel/sched.h`):
     * init spawns it with the device and the band, and a child given both
     * is started there (`spawn_finish`). It used to ask here, in its first
     * line, which a thread at NORMAL on a busy core may never reach - the
     * Synth Kit's thread did not, under load (`testing.md` 18.268).
     */
    memset(streams, 0, sizeof(streams));
    memset(&info, 0, sizeof(info));
    (void)kosmos_sysinfo(&info);

    period_bytes = info.audio_period;
    device_depth = info.audio_periods;

    /*
     * Sixteen bits a sample is what the device takes and what `refill`
     * assumes two lines into its loop, so the 2 here is that fact rather
     * than a magic number - and the channel count is asked for because
     * `sysinfo` reports it and a constant would be a second answer to a
     * question the machine already answers.
     */
    channels = info.audio_channels ? info.audio_channels : 2u;
    period_frames = period_bytes / (2u * channels);
    counter_hz = info.counter_hz ? info.counter_hz : 62500000UL;
    us = counter_hz / 1000000UL;

    if (us == 0) {
        us = 1;
    }

    device_rate = info.audio_rate ? info.audio_rate : PCM_DEVICE_RATE;
    mix_rate = device_rate;
    mix_frames = period_frames;
    ag_init(mix_rate);

    {
        char option[8] = { 0 };
        long at = usb_ring < 0 ? -1 : kosmos_mem_map(usb_ring);

        usb = at < 0 ? NULL : (struct usb_audio_ring *)(uintptr_t)at;
        usb_tell_master();              /* the level a speaker starts at */

        /* The machine's own from the start, where the boot says so. */
        if (kosmos_boot_option("opt/kosmos/audio", option, sizeof(option)) == 7
            && memcmp(option, "machine", 7) == 0) {
            memcpy(chosen, AUDIO_MACHINE_NAME, sizeof(AUDIO_MACHINE_NAME));
        }
    }

    /*
     * **Started again, from what the last one wrote down** (`struct
     * audio_kept`): the numbering, the master and its mute, and the output
     * chosen, each held to what a request could have said. The streams'
     * entries stay for their clients to claim when they open again.
     */
    {
        long at = kept_cap < 0 ? -1 : kosmos_mem_map(kept_cap);

        kept = at < 0 ? NULL : (struct audio_kept *)(uintptr_t)at;

        if (kept != NULL && kept->magic == AUDIO_KEPT_MAGIC
            && kept->next_id > 1 && kept->next_id < 0xffff0000u) {
            next_id = kept->next_id;

            if (kept->master >= 0 && kept->master <= 256) {
                master = kept->master;
            }

            master_muted = kept->master_muted == 1;

            {
                unsigned k;

                for (k = 0; k < AUDIO_LIST_MAX; k++) {
                    if (kept->entry[k].id != 0 && kept->entry[k].id < next_id) {
                        unclaimed[k] = kept->entry[k];
                    }
                }
            }

            kept->chosen[sizeof(kept->chosen) - 1] = 0;
            memcpy(chosen, kept->chosen, sizeof(chosen));
            usb_tell_master();
        } else if (kept != NULL) {
            memset(kept, 0, sizeof(*kept));
            keep();
        }
    }


    /*
     * **The clock**: init's page, so media time outlives this process; one
     * of its own when it was started without one. A page from before is
     * carried on from where it stands, in this mix's frames.
     */
    {
        long cap = clock_cap >= 0 ? clock_cap : kosmos_mem_create(1);
        long at = cap < 0 ? -1 : kosmos_mem_map(cap);

        clock_page = at < 0 ? NULL : (struct audio_clock *)(uintptr_t)at;
        clock_ro = clock_page == NULL ? -1 : kosmos_mem_readonly(cap);

        if (clock_page != NULL) {
            uint64_t now = kosmos_ticks();
            uint64_t was = 0;

            /* An odd sequence is a server ended in the middle of a write:
             * the pair is a few stores from whole, and carrying it on is
             * nearer the truth than media time sent back to nought. */
            if ((clock_page->sequence & 1u) != 0) {
                clock_page->sequence++;
            }

            if (clock_page->magic == AUDIO_CLOCK_MAGIC && clock_page->rate != 0) {
                was = clock_now(now) * mix_rate / clock_page->rate;
            } else {
                memset(clock_page, 0, sizeof(*clock_page));
                clock_page->magic = AUDIO_CLOCK_MAGIC;
            }

            clock_page->epoch_frames = was;
            clock_page->outputs++;
            clock_write(was, now, mix_rate);
        }
    }

    for (;;) {
        struct message msg;
        uint64_t sender = 0;
        long status;
        unsigned long turn = kosmos_ticks();

        /*
         * Only while something is playing. Otherwise the first turn after a
         * stream opens carries the whole idle wait before it - this server
         * blocks until somebody calls `open`, so that gap is however long
         * the machine took to play something, and it read 367 ms for a
         * server that was perfectly healthy.
         */
        if (anyone_open()) {
            if (last_turn != 0) {
                unsigned long gap = (turn - last_turn) / us;

                if (gap > late) {
                    late = (uint32_t)gap;
                }
            }

            last_turn = turn;
        } else {
            last_turn = 0;
            device_primed = false;      /* the next stream fills it again */
        }

        usb_check();

        if (usb_active) {
            usb_ask();
        }

        tell();
        publish_positions();

        if (!usb_quiet && (usb_active ? refill_usb() : refill())) {
            continue;                   /* there may be room for another */
        }

        if (!usb_quiet && (usb_active ? usb->write - usb->read < usb_keep
                                      : (unsigned)kosmos_snd_queued() < device_depth)) {
            starved++;                  /* room, and nothing to put in it */
        }

        /*
         * A deadline on the receive, not a sleep.
         *
         * A server that sleeps on a timer answers nobody while it sleeps, so
         * every caller pays a tick - which cost the Music window 45 ms per
         * pass for twelve round trips that should have been microseconds.
         * This waits for whichever comes first, and the sound interrupt
         * wakes it early through `process_wake_audio`.
         */
        status = kosmos_receive(endpoint, &msg, &sender, 0,
                               (anyone_open() || kosmos_snd_queued() > 0)
                               ? 1UL : 0UL);

        if (status == 0) {
            long cap = (msg.cap_plus_one > 0)
                       ? (long)msg.cap_plus_one - 1 : -1;

            answer(&msg, sender, cap);
        }
    }
}

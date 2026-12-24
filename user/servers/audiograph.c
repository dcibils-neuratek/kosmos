/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The audio server's graph (`audiograph.h`, `docs/mediagraph.md` G3).
 *
 * **What the graph is, in this step.** Paths, each a line of effects: a
 * stream's path runs from the stream to the mix, and the mix's from the mix
 * to the output. Every port has one wire, so a path never forks and a node
 * is in at most one of them. That is the whole of what G3 promised -
 * "nodes, wires and the per-period walk, with effects from G2" - and what
 * the rest stands on: inputs (G4) are more sources, a recording is a path
 * that ends at a program's ring, and several outputs at once is the one
 * place a wire forks, which comes when there is a second output to fork to.
 *
 * **Every node's number is the one the protocol uses** - a stream's is its
 * stream number with AUDIO_NODE_STREAM set - so nothing here translates.
 *
 * **The period's walk** converts the 32-bit samples to doubles once, runs
 * each effect on them in place, and converts back once (`dsp_from_s32`,
 * `dsp_to_s32`): a path of effects at rest gives the samples back exactly.
 */
#include <stdlib.h>
#include <string.h>

#include "audiograph.h"
#include "kits/dsp/dsp.h"

struct node {
    uint32_t id;
    uint32_t kind;                      /* AUDIO_KIND_*, an effect's */
    uint32_t owner;                     /* the stream it closes with; 0 for none */
    uint32_t input;                     /* what feeds it, or AUDIO_NODE_NONE */
    uint32_t output;                    /* where it goes, or AUDIO_NODE_NONE */
    struct audio_node_params p;         /* as last set, for NODE_GET */
    struct dsp_meter meter;             /* what came out, since NODES */

    union {
        void                  *any;
        struct dsp_eq         *eq;
        struct dsp_compressor *compressor;
        struct dsp_limiter    *limiter;
        struct dsp_gain       *gain;
        struct dsp_delay      *delay;
        struct dsp_reverb     *reverb;
    } s;
};

/* A stream whose wire goes somewhere other than the mix. Most have none. */
struct wire {
    uint32_t stream;                    /* AUDIO_NODE_STREAM | its number */
    uint32_t to;
};

static struct node **nodes;
static unsigned      nodes_count, nodes_room;
static uint32_t      next_node = AUDIO_NODE_FIRST;

static struct wire  *wires;
static unsigned      wires_count, wires_room;

static uint32_t      mix_out = AUDIO_NODE_OUTPUT;   /* the mix's wire */
static uint32_t      output_in = AUDIO_NODE_MIX;    /* the output's */
static uint32_t      rate = 48000;

static double        buf[AG_SAMPLES_MOST];

void ag_init(uint32_t r)
{
    rate = r ? r : 48000;
}

static bool is_stream(uint32_t id)
{
    return (id & AUDIO_NODE_STREAM) != 0;
}

static struct node *find(uint32_t id)
{
    for (unsigned i = 0; i < nodes_count; i++) {
        if (nodes[i]->id == id) return nodes[i];
    }

    return NULL;
}

static struct wire *wire_of(uint32_t stream)
{
    for (unsigned i = 0; i < wires_count; i++) {
        if (wires[i].stream == stream) return &wires[i];
    }

    return NULL;
}

static uint32_t stream_out(uint32_t stream)
{
    struct wire *w = wire_of(stream);

    return w ? w->to : AUDIO_NODE_MIX;
}

/* Room for `more` streams' wires beyond those there are. */
static bool wire_reserve(unsigned more)
{
    if (wires_count + more <= wires_room) return true;

    unsigned room = wires_room ? wires_room : 8u;

    while (room < wires_count + more) room *= 2u;

    struct wire *grown = realloc(wires, room * sizeof *grown);

    if (grown == NULL) return false;

    wires = grown;
    wires_room = room;
    return true;
}

/* A stream's wire set: straight to the mix is no entry at all. False when
 * there was no room for one. */
static bool set_stream_out(uint32_t stream, uint32_t to)
{
    struct wire *w = wire_of(stream);

    if (to == AUDIO_NODE_MIX) {
        if (w != NULL) *w = wires[--wires_count];
        return true;
    }

    if (w != NULL) {
        w->to = to;
        return true;
    }

    if (!wire_reserve(1)) return false;

    wires[wires_count].stream = stream;
    wires[wires_count].to = to;
    wires_count++;
    return true;
}

/* Where a node's wire goes. */
static uint32_t out_of(uint32_t id)
{
    if (is_stream(id)) return stream_out(id);
    if (id == AUDIO_NODE_MIX) return mix_out;
    if (id == AUDIO_NODE_OUTPUT) return AUDIO_NODE_NONE;

    struct node *n = find(id);

    return n ? n->output : AUDIO_NODE_NONE;
}

static bool set_out(uint32_t id, uint32_t to)
{
    if (is_stream(id)) return set_stream_out(id, to);

    if (id == AUDIO_NODE_MIX) {
        mix_out = to;
        return true;
    }

    struct node *n = find(id);

    if (n != NULL) n->output = to;

    return true;
}

/* `to` is fed by nothing now. */
static void unfeed(uint32_t to)
{
    if (to == AUDIO_NODE_OUTPUT) {
        output_in = AUDIO_NODE_NONE;
        return;
    }

    struct node *n = find(to);

    if (n != NULL) n->input = AUDIO_NODE_NONE;
}

/* What feeds `to`; the mix has many and answers none. */
static uint32_t feeder_of(uint32_t to)
{
    if (to == AUDIO_NODE_OUTPUT) return output_in;

    struct node *n = find(to);

    return n ? n->input : AUDIO_NODE_NONE;
}

static void feed(uint32_t to, uint32_t from)
{
    if (to == AUDIO_NODE_OUTPUT) {
        output_in = from;
        return;
    }

    struct node *n = find(to);

    if (n != NULL) n->input = from;
}

/* Following the wires from `at`, through effects only, whether `goal` is
 * where they end. Bounded: there are only so many effects to pass. */
static bool reaches(uint32_t at, uint32_t goal)
{
    for (unsigned steps = 0; steps <= nodes_count; steps++) {
        if (at == goal) return true;

        struct node *n = find(at);

        if (n == NULL) return false;

        at = n->output;
    }

    return false;
}

/* ---------------------------------------------------------- effects */

static double clampd(double v, double lo, double hi)
{
    if (!(v == v)) return lo;
    return v < lo ? lo : v > hi ? hi : v;
}

static double fader(double db)
{
    return db <= -96.0 ? 0.0 : dsp_db_to_gain(clampd(db, -96.0, 24.0));
}

static size_t state_size(uint32_t kind)
{
    switch (kind) {
    case AUDIO_KIND_EQ:         return sizeof(struct dsp_eq);
    case AUDIO_KIND_COMPRESSOR: return sizeof(struct dsp_compressor);
    case AUDIO_KIND_LIMITER:    return sizeof(struct dsp_limiter);
    case AUDIO_KIND_GAIN:       return sizeof(struct dsp_gain);
    case AUDIO_KIND_DELAY:      return sizeof(struct dsp_delay);
    case AUDIO_KIND_REVERB:     return sizeof(struct dsp_reverb);
    case AUDIO_KIND_METER:      return 1;
    default:                    return 0;
    }
}

/* The node's settings into its effect. Each effect holds its own numbers to
 * their ranges; this only carries them. */
static void apply(struct node *n)
{
    const struct audio_node_params *p = &n->p;

    switch (n->kind) {
    case AUDIO_KIND_EQ:
        dsp_eq_set_preamp(n->s.eq, p->u.eq.preamp_db);

        for (unsigned b = 0; b < AUDIO_EQ_BANDS && b < DSP_EQ_BANDS; b++) {
            struct dsp_band band = {
                p->u.eq.band[b].kind < DSP_BAND_KINDS ? p->u.eq.band[b].kind : DSP_BAND_OFF,
                p->u.eq.band[b].freq, p->u.eq.band[b].gain_db, p->u.eq.band[b].q,
            };

            dsp_eq_set(n->s.eq, b, &band);
        }
        break;
    case AUDIO_KIND_COMPRESSOR: {
        struct dsp_compressor_params c = {
            p->u.compressor.threshold_db, p->u.compressor.ratio, p->u.compressor.knee_db,
            p->u.compressor.attack_ms, p->u.compressor.release_ms, p->u.compressor.makeup_db,
        };

        dsp_compressor_set(n->s.compressor, &c);
        break;
    }
    case AUDIO_KIND_LIMITER: {
        struct dsp_limiter_params l = {
            p->u.limiter.ceiling_db, p->u.limiter.release_ms, p->u.limiter.lookahead_ms,
        };

        dsp_limiter_set(n->s.limiter, &l);
        break;
    }
    case AUDIO_KIND_GAIN:
        dsp_gain_set(n->s.gain, fader(p->u.gain.left_db), fader(p->u.gain.right_db));
        break;
    default:                    /* the delay and the reverb read theirs each period */
        break;
    }
}

/* An effect made for `rate`, from nothing. */
static void make(struct node *n)
{
    switch (n->kind) {
    case AUDIO_KIND_EQ:         dsp_eq_init(n->s.eq, rate); break;
    case AUDIO_KIND_COMPRESSOR: dsp_compressor_init(n->s.compressor, rate); break;
    case AUDIO_KIND_LIMITER:    dsp_limiter_init(n->s.limiter, rate); break;
    case AUDIO_KIND_GAIN:       dsp_gain_init(n->s.gain, fader(n->p.u.gain.left_db),
                                              fader(n->p.u.gain.right_db)); break;
    case AUDIO_KIND_DELAY:      dsp_delay_clear(n->s.delay); break;
    case AUDIO_KIND_REVERB:     dsp_reverb_init(n->s.reverb, rate); break;
    default:                    break;
    }

    dsp_meter_init(&n->meter);
    apply(n);
}

void ag_rate(uint32_t r)
{
    if (r == 0 || r == rate) return;

    rate = r;

    for (unsigned i = 0; i < nodes_count; i++) {
        struct node *n = nodes[i];

        switch (n->kind) {
        case AUDIO_KIND_EQ:         n->s.eq->rate = r; break;
        case AUDIO_KIND_COMPRESSOR: n->s.compressor->rate = r; break;
        case AUDIO_KIND_LIMITER:    n->s.limiter->rate = r; break;
        case AUDIO_KIND_REVERB:     dsp_reverb_init(n->s.reverb, r); break;
        default:                    break;
        }

        apply(n);
    }
}

static void run(struct node *n, double *x, unsigned frames)
{
    if (!n->p.bypass) {
        switch (n->kind) {
        case AUDIO_KIND_EQ:         dsp_eq_process(n->s.eq, x, frames); break;
        case AUDIO_KIND_COMPRESSOR: dsp_compressor_process(n->s.compressor, x, frames); break;
        case AUDIO_KIND_LIMITER:    dsp_limiter_process(n->s.limiter, x, frames); break;
        case AUDIO_KIND_GAIN:       dsp_gain_process(n->s.gain, x, frames); break;
        case AUDIO_KIND_DELAY: {
            struct dsp_delay_params d = {
                n->p.u.delay.time_ms, n->p.u.delay.feedback, n->p.u.delay.damp, n->p.u.delay.mix,
            };

            dsp_delay_run(n->s.delay, rate, &d, x, frames);
            break;
        }
        case AUDIO_KIND_REVERB: {
            struct dsp_reverb_params v = {
                n->p.u.reverb.size, n->p.u.reverb.damp, n->p.u.reverb.mix,
            };

            dsp_reverb_run(n->s.reverb, &v, x, frames);
            break;
        }
        default:
            break;
        }
    }

    dsp_meter_process(&n->meter, x, frames);
}

/* From `at` to `goal`, every effect on the way run on `buf`. */
static void walk(uint32_t at, uint32_t goal, unsigned frames)
{
    for (unsigned steps = 0; at != goal && steps <= nodes_count; steps++) {
        struct node *n = find(at);

        if (n == NULL) return;

        run(n, buf, frames);
        at = n->output;
    }
}

static unsigned latency_from(uint32_t at, uint32_t goal)
{
    unsigned frames = 0;

    for (unsigned steps = 0; at != goal && steps <= nodes_count; steps++) {
        struct node *n = find(at);

        if (n == NULL) break;

        if (n->kind == AUDIO_KIND_LIMITER && !n->p.bypass) {
            frames += dsp_limiter_latency(n->s.limiter);
        }

        at = n->output;
    }

    return frames;
}

/* ---------------------------------------------------------- the period */

bool ag_stream_plain(uint32_t stream)
{
    return wires_count == 0 || stream_out(AUDIO_NODE_STREAM | stream) == AUDIO_NODE_MIX;
}

bool ag_stream_run(uint32_t stream, int32_t *w, unsigned samples)
{
    uint32_t first = stream_out(AUDIO_NODE_STREAM | stream);

    if (samples > AG_SAMPLES_MOST) samples = AG_SAMPLES_MOST;
    if (!reaches(first, AUDIO_NODE_MIX)) return false;

    dsp_from_s32(buf, w, samples);
    walk(first, AUDIO_NODE_MIX, samples / 2u);
    dsp_to_s32(w, buf, samples);
    return true;
}

bool ag_master_plain(void)
{
    return mix_out == AUDIO_NODE_OUTPUT;
}

void ag_master_run(const int64_t *acc, int32_t *out, unsigned samples)
{
    if (samples > AG_SAMPLES_MOST) samples = AG_SAMPLES_MOST;

    if (!reaches(mix_out, AUDIO_NODE_OUTPUT)) {
        memset(out, 0, samples * sizeof(*out));
        return;
    }

    /* The sum before its clip: every value a double holds exactly. */
    for (unsigned k = 0; k < samples; k++) buf[k] = (double)acc[k] * (1.0 / 2147483648.0);

    walk(mix_out, AUDIO_NODE_OUTPUT, samples / 2u);
    dsp_to_s32(out, buf, samples);
}

unsigned ag_stream_latency(uint32_t stream)
{
    return latency_from(stream_out(AUDIO_NODE_STREAM | stream), AUDIO_NODE_MIX);
}

unsigned ag_master_latency(void)
{
    return latency_from(mix_out, AUDIO_NODE_OUTPUT);
}

void ag_stream_closed(uint32_t stream)
{
    uint32_t id = AUDIO_NODE_STREAM | stream;
    uint32_t to = stream_out(id);

    if (to != AUDIO_NODE_MIX && to != AUDIO_NODE_NONE) unfeed(to);

    (void)set_stream_out(id, AUDIO_NODE_MIX);

    /* `ag_remove` puts the last node in the place of the one it takes. */
    for (unsigned i = 0; i < nodes_count;) {
        if (nodes[i]->owner == stream) (void)ag_remove(nodes[i]->id);
        else i++;
    }
}

/* ---------------------------------------------------------- requests */

uint32_t ag_add(const struct audio_node_params *p, uint32_t owner, uint32_t *id)
{
    size_t size = state_size(p->kind);
    struct node *n;

    if (size == 0) return AUDIO_ERR_PARAMS;

    if (nodes_count == nodes_room) {
        unsigned room = nodes_room ? nodes_room * 2u : 8u;
        struct node **more = realloc(nodes, room * sizeof *more);

        if (more == NULL) return AUDIO_ERR_NO_MEMORY;

        nodes = more;
        nodes_room = room;
    }

    n = calloc(1, sizeof *n);

    if (n == NULL) return AUDIO_ERR_NO_MEMORY;

    n->s.any = calloc(1, size);

    if (n->s.any == NULL) {
        free(n);
        return AUDIO_ERR_NO_MEMORY;
    }

    n->id = next_node++;
    n->kind = p->kind;
    n->owner = owner;
    n->p = *p;
    n->p.bypass = p->bypass ? 1u : 0u;
    make(n);
    nodes[nodes_count++] = n;
    *id = n->id;
    return AUDIO_OK;
}

uint32_t ag_set(uint32_t id, const struct audio_node_params *p)
{
    struct node *n = find(id);

    if (n == NULL) return AUDIO_ERR_NO_NODE;
    if (p->kind != n->kind) return AUDIO_ERR_PARAMS;

    n->p = *p;
    n->p.bypass = p->bypass ? 1u : 0u;
    apply(n);
    return AUDIO_OK;
}

uint32_t ag_get(uint32_t id, struct audio_node_params *out)
{
    struct node *n = find(id);

    if (n == NULL) return AUDIO_ERR_NO_NODE;

    *out = n->p;
    return AUDIO_OK;
}

/*
 * An effect taken out of its path closes the path behind it: what fed it
 * goes where it went. That is what taking an equalizer off a program
 * means - the program is heard again, as it was.
 */
uint32_t ag_remove(uint32_t id)
{
    struct node *n = find(id);

    if (n == NULL) return AUDIO_ERR_NO_NODE;

    uint32_t from = n->input, to = n->output;

    if (from != AUDIO_NODE_NONE) (void)set_out(from, to);

    if (to != AUDIO_NODE_NONE) {
        if (from != AUDIO_NODE_NONE) feed(to, from);
        else unfeed(to);
    }

    for (unsigned i = 0; i < nodes_count; i++) {
        if (nodes[i] == n) {
            nodes[i] = nodes[--nodes_count];
            break;
        }
    }

    free(n->s.any);
    free(n);
    return AUDIO_OK;
}

static bool is_node(uint32_t id, bool (*stream_open)(uint32_t))
{
    if (is_stream(id)) return stream_open != NULL && stream_open(id & ~AUDIO_NODE_STREAM);

    return id == AUDIO_NODE_MIX || id == AUDIO_NODE_OUTPUT || find(id) != NULL;
}

uint32_t ag_connect(uint32_t from, uint32_t to, bool (*stream_open)(uint32_t))
{
    if (!is_node(from, stream_open) || !is_node(to, stream_open)) return AUDIO_ERR_NO_NODE;

    /* Ends that are not ends: the output feeds nothing, a stream is fed by
     * its program, a stream goes through the mix, and nothing is its own. */
    if (from == AUDIO_NODE_OUTPUT || is_stream(to) || from == to) return AUDIO_ERR_WIRE;
    if (is_stream(from) && to == AUDIO_NODE_OUTPUT) return AUDIO_ERR_WIRE;

    /* A loop: from `to`, the wires lead back to `from`. Through the mix
     * too - a path from the mix that comes back into it. */
    {
        uint32_t at = to;

        for (unsigned steps = 0; steps <= nodes_count + 2u; steps++) {
            if (at == from) return AUDIO_ERR_WIRE;
            if (at == AUDIO_NODE_NONE || at == AUDIO_NODE_OUTPUT || is_stream(at)) break;

            at = out_of(at);
        }
    }

    /* Room first, so a refusal leaves the graph as it was: the stream's own
     * wire, and one for a stream that fed `to` and is cut below. */
    if (!wire_reserve(2)) return AUDIO_ERR_NO_MEMORY;

    uint32_t old = out_of(from);

    if (old != AUDIO_NODE_NONE && old != AUDIO_NODE_MIX) unfeed(old);

    if (to != AUDIO_NODE_MIX) {
        uint32_t before = feeder_of(to);

        if (before != AUDIO_NODE_NONE && before != from) (void)set_out(before, AUDIO_NODE_NONE);

        feed(to, from);
    }

    (void)set_out(from, to);
    return AUDIO_OK;
}

uint32_t ag_disconnect(uint32_t from, bool (*stream_open)(uint32_t))
{
    if (!is_node(from, stream_open)) return AUDIO_ERR_NO_NODE;
    if (from == AUDIO_NODE_OUTPUT) return AUDIO_ERR_WIRE;

    uint32_t old = out_of(from);

    if (!wire_reserve(1)) return AUDIO_ERR_NO_MEMORY;
    if (old != AUDIO_NODE_NONE && old != AUDIO_NODE_MIX) unfeed(old);

    (void)set_out(from, AUDIO_NODE_NONE);
    return AUDIO_OK;
}

static int32_t mdb(double v)
{
    double db = dsp_gain_to_db(v) * 1000.0;

    return db < -240000.0 ? -240000 : db > 60000.0 ? 60000 : (int32_t)db;
}

void ag_nodes(uint32_t first, const uint32_t *streams, unsigned count,
              struct audio_reply *rep)
{
    unsigned total = 2u + count + nodes_count;
    unsigned filled = 0;

    rep->node_total = total;

    for (unsigned at = first; at < total && filled < AUDIO_NODES_MAX; at++, filled++) {
        struct audio_node_info *info = &rep->graph.nodes[filled];

        memset(info, 0, sizeof *info);
        info->peak_mdb[0] = info->peak_mdb[1] = -240000;
        info->rms_mdb[0] = info->rms_mdb[1] = -240000;

        if (at == 0) {
            info->id = AUDIO_NODE_MIX;
            info->kind = AUDIO_KIND_MIX;
            info->output = mix_out;
            info->latency = ag_master_latency();
        } else if (at == 1) {
            info->id = AUDIO_NODE_OUTPUT;
            info->kind = AUDIO_KIND_OUTPUT;
            info->input = output_in;
        } else if (at < 2u + count) {
            uint32_t id = AUDIO_NODE_STREAM | streams[at - 2u];

            info->id = id;
            info->kind = AUDIO_KIND_STREAM;
            info->output = stream_out(id);
            info->latency = ag_stream_latency(streams[at - 2u]);
        } else {
            struct node *n = nodes[at - 2u - count];
            struct dsp_level level;

            info->id = n->id;
            info->kind = n->kind;
            info->input = n->input;
            info->output = n->output;
            info->bypass = n->p.bypass;
            info->latency = n->kind == AUDIO_KIND_LIMITER && !n->p.bypass
                            ? dsp_limiter_latency(n->s.limiter) : 0;
            dsp_meter_take(&n->meter, &level);

            for (int c = 0; c < 2; c++) {
                info->peak_mdb[c] = mdb(level.peak[c]);
                info->rms_mdb[c] = mdb(level.rms[c]);
            }
        }
    }

    rep->node_count = filled;
}

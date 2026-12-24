/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The audio server's graph on this machine (`user/servers/audiograph.c`,
 * `docs/mediagraph.md` G3): the walk a period takes, and the wiring rules,
 * without a server or a device.
 *
 *   build/host/test_audiograph
 *
 *   - a graph nobody touched is plain: every stream and the mix untouched;
 *   - a stream through an equalizer with every band off comes out bit for
 *     bit, and with a 12 dB cut at 1 kHz a 1 kHz tone comes out 12 dB down
 *     - the design's own check - and the same after the mix moves to 96 kHz;
 *   - its wire to the mix removed, it is not heard: the design's control;
 *   - a limiter on the mix holds three times full scale to its ceiling,
 *     its latency counted, and taken out the mix is plain again;
 *   - loops, a stream wired past the mix, a node that is not there, a kind
 *     that is not one: refused, and the graph as it was;
 *   - one effect fed by two streams cuts the first, a stream closed lets
 *     its effect go, and NODES lists what there is.
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "audiograph.h"

static int failures, checks;

#define CHECK(cond, ...) do { checks++; if (!(cond)) { failures++; \
    printf("FAIL: "); printf(__VA_ARGS__); printf("\n"); } } while (0)

#define PI 3.141592653589793
#define S(id) (AUDIO_NODE_STREAM | (id))

static uint32_t open_streams[8] = { 5, 6 };
static unsigned open_count = 2;

static bool is_open(uint32_t id)
{
    for (unsigned i = 0; i < open_count; i++) {
        if (open_streams[i] == id) return true;
    }

    return false;
}

static uint32_t seed = 0x1badb002u;

static uint32_t next(void)
{
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

static uint32_t add(uint32_t kind)
{
    struct audio_node_params p;
    uint32_t id = 0;

    memset(&p, 0, sizeof p);
    p.kind = kind;

    if (kind == AUDIO_KIND_LIMITER) {
        p.u.limiter.ceiling_db = -1;
        p.u.limiter.release_ms = 50;
        p.u.limiter.lookahead_ms = 1;
    }

    CHECK(ag_add(&p, 0, &id) == AUDIO_OK && id >= AUDIO_NODE_FIRST, "an effect of kind %u was "
          "not made", kind);
    return id;
}

/* A tone's level through stream 5's path, in dB against what went in. */
static double tone_db(double freq, uint32_t rate, unsigned frames_a_period)
{
    static int32_t w[4096];
    double in = 0, out = 0;
    unsigned periods = rate / frames_a_period;          /* a second */

    for (unsigned p = 0; p < periods; p++) {
        for (unsigned i = 0; i < frames_a_period; i++) {
            unsigned t = p * frames_a_period + i;
            double v = 0.25 * sin(2 * PI * freq * t / rate);

            w[2u * i] = w[2u * i + 1u] = (int32_t)(v * 2147483648.0);

            if (p >= periods / 2) in += v * v;
        }

        ag_stream_run(5, w, frames_a_period * 2u);

        if (p >= periods / 2) {
            for (unsigned i = 0; i < frames_a_period; i++) {
                double v = w[2u * i] / 2147483648.0;

                out += v * v;
            }
        }
    }

    return 10 * log10(out / in);
}

int main(void)
{
    static int32_t w[512], keep[512];
    static int64_t acc[512];
    static int32_t out[512];

    ag_init(48000);

    /* Plain. */
    CHECK(ag_stream_plain(5) && ag_stream_plain(6) && ag_master_plain(),
          "a graph nobody touched is not plain");

    /* An equalizer in stream 5's path, every band off. */
    uint32_t eq = add(AUDIO_KIND_EQ);

    CHECK(ag_connect(S(5), eq, is_open) == AUDIO_OK, "stream 5 could not be wired to the EQ");
    CHECK(!ag_stream_run(5, w, 512), "a path that ends at an EQ wired to nothing was heard");
    CHECK(ag_connect(eq, AUDIO_NODE_MIX, is_open) == AUDIO_OK, "the EQ could not go to the mix");
    CHECK(!ag_stream_plain(5) && ag_stream_plain(6), "only stream 5 has a path");

    for (unsigned i = 0; i < 512; i++) w[i] = keep[i] = (int32_t)next();

    CHECK(ag_stream_run(5, w, 512) && memcmp(w, keep, sizeof w) == 0,
          "a stream through an EQ at rest did not come out bit for bit");

    /* A 12 dB cut at 1 kHz. */
    struct audio_node_params p;

    memset(&p, 0, sizeof p);
    p.kind = AUDIO_KIND_EQ;
    p.u.eq.band[0].kind = 1;                    /* a bell */
    p.u.eq.band[0].freq = 1000;
    p.u.eq.band[0].gain_db = -12;
    p.u.eq.band[0].q = 1.4;
    CHECK(ag_set(eq, &p) == AUDIO_OK, "the EQ's band was not set");

    double at1k = tone_db(1000, 48000, 256), at100 = tone_db(100, 48000, 256);

    CHECK(fabs(at1k + 12) < 0.1, "a 1 kHz tone through a 12 dB cut came out %.2f dB", at1k);
    CHECK(at100 > -0.5, "a 100 Hz tone through a cut at 1 kHz came out %.2f dB", at100);

    /* The mix at 96 kHz: the cut stays at 1 kHz. */
    ag_rate(96000);
    at1k = tone_db(1000, 96000, 557);
    CHECK(fabs(at1k + 12) < 0.1, "at 96 kHz the cut is not at 1 kHz: %.2f dB there", at1k);
    ag_rate(48000);

    /* The EQ bypassed: whole again, and bit for bit. */
    p.bypass = 1;
    ag_set(eq, &p);

    for (unsigned i = 0; i < 512; i++) w[i] = keep[i] = (int32_t)next();

    CHECK(ag_stream_run(5, w, 512) && memcmp(w, keep, sizeof w) == 0,
          "a bypassed EQ changed the sound");
    p.bypass = 0;
    ag_set(eq, &p);

    /* The control: its wire to the mix removed, the stream is not heard. */
    CHECK(ag_disconnect(eq, is_open) == AUDIO_OK, "the EQ's wire could not be removed");
    CHECK(!ag_stream_run(5, w, 512), "a stream whose path reaches no mix was heard");
    CHECK(ag_connect(eq, AUDIO_NODE_MIX, is_open) == AUDIO_OK, "the wire did not come back");

    /* Refusals, each leaving the graph as it was. */
    uint32_t lim = add(AUDIO_KIND_LIMITER);

    CHECK(ag_connect(eq, eq, is_open) == AUDIO_ERR_WIRE, "an EQ wired to itself was taken");
    CHECK(ag_connect(S(6), AUDIO_NODE_OUTPUT, is_open) == AUDIO_ERR_WIRE,
          "a stream wired past the mix was taken");
    CHECK(ag_connect(AUDIO_NODE_OUTPUT, lim, is_open) == AUDIO_ERR_WIRE,
          "the output was given a wire out");
    CHECK(ag_connect(lim, S(6), is_open) == AUDIO_ERR_WIRE, "a wire into a stream was taken");
    CHECK(ag_connect(S(9), lim, is_open) == AUDIO_ERR_NO_NODE, "a stream that is not open was wired");
    CHECK(ag_connect(999, lim, is_open) == AUDIO_ERR_NO_NODE, "a node that is not there was wired");
    CHECK(ag_connect(AUDIO_NODE_MIX, eq, is_open) == AUDIO_ERR_WIRE,
          "a loop through the mix was taken: mix, EQ, mix");
    CHECK(!ag_stream_plain(5) && ag_master_plain(), "a refusal changed the graph");

    /* A limiter on the mix: three times full scale held to its ceiling. */
    CHECK(ag_connect(AUDIO_NODE_MIX, lim, is_open) == AUDIO_OK &&
          ag_connect(lim, AUDIO_NODE_OUTPUT, is_open) == AUDIO_OK, "the limiter is not on the mix");
    CHECK(ag_connect(lim, AUDIO_NODE_MIX, is_open) == AUDIO_ERR_WIRE,
          "a loop from the mix back into it was taken");
    CHECK(!ag_master_plain() && ag_master_latency() == 48,
          "the mix's path: plain %d, latency %u, not 48", ag_master_plain(), ag_master_latency());

    double ceiling = pow(10.0, -1.0 / 20) * 2147483648.0, worst = 0;

    for (int round = 0; round < 40; round++) {
        for (unsigned i = 0; i < 512; i++) acc[i] = (int64_t)(int32_t)next() * 3;

        ag_master_run(acc, out, 512);

        for (unsigned i = 0; i < 512; i++) {
            if (fabs((double)out[i]) > worst) worst = fabs((double)out[i]);
        }
    }

    CHECK(worst <= ceiling + 1 && worst > ceiling * 0.9,
          "three times full scale through the limiter peaked at %.0f, the ceiling %.0f",
          worst, ceiling);

    /* NODES: the mix, the output, two streams, two effects. */
    struct audio_reply *rep = calloc(1, sizeof *rep);

    ag_nodes(0, open_streams, open_count, rep);
    CHECK(rep->node_total == 6 && rep->node_count == 6, "NODES counted %u of %u, not 6",
          rep->node_count, rep->node_total);
    CHECK(rep->graph.nodes[0].id == AUDIO_NODE_MIX && rep->graph.nodes[0].output == lim &&
          rep->graph.nodes[1].input == lim && rep->graph.nodes[2].output == eq &&
          rep->graph.nodes[3].output == AUDIO_NODE_MIX, "NODES drew the wires wrong");

    int limiter_at = rep->graph.nodes[4].id == lim ? 4 : 5;

    CHECK(rep->graph.nodes[limiter_at].latency == 48 &&
          rep->graph.nodes[limiter_at].peak_mdb[0] > -2000 &&
          rep->graph.nodes[limiter_at].peak_mdb[0] <= -999,
          "the limiter's own line: latency %u, peak %d mdB", rep->graph.nodes[limiter_at].latency,
          rep->graph.nodes[limiter_at].peak_mdb[0]);
    ag_nodes(5, open_streams, open_count, rep);
    CHECK(rep->node_count == 1, "NODES from the sixth gave %u", rep->node_count);

    /* A kind that is not one, and a kind changed under a node. */
    struct audio_node_params bad;
    uint32_t id;

    memset(&bad, 0, sizeof bad);
    bad.kind = 99;
    CHECK(ag_add(&bad, 0, &id) == AUDIO_ERR_PARAMS, "an effect of no kind was made");
    bad.kind = AUDIO_KIND_REVERB;
    CHECK(ag_set(eq, &bad) == AUDIO_ERR_PARAMS, "an EQ was set as a reverb");
    CHECK(ag_get(eq, &bad) == AUDIO_OK && bad.kind == AUDIO_KIND_EQ &&
          bad.u.eq.band[0].gain_db == -12, "NODE_GET did not give the EQ's settings back");

    /* The limiter taken out: the mix's path closes behind it. */
    CHECK(ag_remove(lim) == AUDIO_OK && ag_master_plain(), "the mix is not plain without its limiter");
    CHECK(ag_remove(lim) == AUDIO_ERR_NO_NODE, "a node removed twice");

    /* Two streams into one EQ: the second cuts the first. */
    CHECK(ag_connect(S(6), eq, is_open) == AUDIO_OK, "stream 6 could not take the EQ");
    CHECK(!ag_stream_run(5, w, 512) && ag_stream_run(6, w, 512),
          "an EQ fed by two streams: 5 heard %d, 6 heard %d", ag_stream_run(5, w, 512),
          ag_stream_run(6, w, 512));
    CHECK(ag_connect(S(5), AUDIO_NODE_MIX, is_open) == AUDIO_OK && ag_stream_plain(5),
          "stream 5 did not go back to the mix");

    /* Stream 6 closed: its EQ is fed by nothing, and nothing else changed. */
    open_count = 1;
    ag_stream_closed(6);
    ag_nodes(0, open_streams, open_count, rep);
    CHECK(rep->node_total == 4 && rep->graph.nodes[3].id == eq &&
          rep->graph.nodes[3].input == AUDIO_NODE_NONE && ag_stream_plain(6),
          "a stream closed left its wire behind");

    /* An EQ taken out of a path closes it: 5 -> EQ -> mix, then 5 -> mix. */
    CHECK(ag_connect(S(5), eq, is_open) == AUDIO_OK && !ag_stream_plain(5) &&
          ag_remove(eq) == AUDIO_OK && ag_stream_plain(5),
          "an EQ removed did not leave its stream wired to the mix");

    /* Two EQs of stream 5's go when it closes, and one of nobody's stays. */
    {
        struct audio_node_params p;
        uint32_t first = 0, second = 0, stays = 0;

        memset(&p, 0, sizeof p);
        p.kind = AUDIO_KIND_EQ;
        p.u.eq.preamp_db = -6;
        CHECK(ag_add(&p, 5, &first) == AUDIO_OK && ag_add(&p, 0, &stays) == AUDIO_OK &&
              ag_add(&p, 5, &second) == AUDIO_OK, "an EQ with an owner was not made");
        CHECK(ag_connect(S(5), first, is_open) == AUDIO_OK &&
              ag_connect(first, AUDIO_NODE_MIX, is_open) == AUDIO_OK, "it was not wired");

        double at1k = tone_db(1000, 48000, 512);

        CHECK(fabs(at1k + 6) < 0.1, "a preamp of -6 dB gave %.2f dB", at1k);
        ag_stream_closed(5);
        CHECK(ag_get(first, &p) == AUDIO_ERR_NO_NODE && ag_get(second, &p) == AUDIO_ERR_NO_NODE &&
              ag_get(stays, &p) == AUDIO_OK && ag_stream_plain(5),
              "a stream closed kept its own effects, or took another's");
        (void)ag_remove(stays);
    }

    free(rep);

    if (failures) {
        printf("FAIL: %d of %d checks on the audio graph\n", failures, checks);
        return 1;
    }

    printf("PASS: %d checks on the audio graph (plain untouched, an EQ at rest bit for bit, "
           "a 12 dB cut at 1 kHz at 48 and 96 kHz, a wire removed is silence, a limiter on "
           "the mix holds its ceiling, loops and wrong ends refused, NODES, a path closed "
           "behind what is taken out, a preamp, a stream's own effects gone with it)\n", checks);
    return 0;
}

/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The audio server's graph (`docs/mediagraph.md` G3, `audioproto.h`): its
 * nodes, its wires, and the walk a period takes through them.
 *
 * A file of its own, with no system call in it, so `tools/test_audiograph.c`
 * holds the walk and the wiring to their rules on the Mac. `audio.c` asks
 * it three things a period - is this stream's path plain, run it, run the
 * mix's - and hands it the graph's requests.
 *
 * **Plain costs nothing.** A stream whose wire goes straight to the mix,
 * and a mix whose wire goes straight to the output, are not touched here at
 * all: `audio.c` mixes them as it always did, so a machine where nobody has
 * made a graph is the machine before it bit for bit.
 *
 * **Memory is taken when a node is made, never in a period.** An effect's
 * state is the DSP Kit's struct, allocated by NODE_ADD and freed by
 * NODE_REMOVE, both requests; the walk allocates nothing.
 */
#ifndef KOSMOS_AUDIOGRAPH_H
#define KOSMOS_AUDIOGRAPH_H

#include <stdbool.h>
#include <stdint.h>

#include "audioproto.h"

/* The most samples (frames times two) a period hands the walk. */
#define AG_SAMPLES_MOST  4096u

void ag_init(uint32_t rate);

/* The mix moved to another rate: every effect made again for it. A reverb's
 * and a delay's memory is let go; the rest carry on. */
void ag_rate(uint32_t rate);

/* ---------------------------------------------------------- the period */

/* True when the stream goes straight to the mix, which is every stream
 * until somebody wires one elsewhere. */
bool ag_stream_plain(uint32_t stream);

/*
 * The stream's period, 32-bit stereo at the mix's scale, through its path,
 * in place. False when the path reaches no mix: the stream is not heard,
 * and the caller takes its period as it would a muted one's.
 */
bool ag_stream_run(uint32_t stream, int32_t *w, unsigned samples);

/* True when the mix goes straight to the output. */
bool ag_master_plain(void);

/*
 * The mix's sum, before it is clipped, through the mix's path and into
 * `out`, held to 32 bits - so a limiter there sees the overs the clip would
 * have cut. A path that reaches no output is silence.
 */
void ag_master_run(const int64_t *acc, int32_t *out, unsigned samples);

/* The frames the stream's path and the mix's hold the sound back. */
unsigned ag_stream_latency(uint32_t stream);
unsigned ag_master_latency(void);

/* A stream closed: its wire goes, and an effect it fed is fed by nothing. */
void ag_stream_closed(uint32_t stream);

/* ---------------------------------------------------------- requests */

/*
 * Each answers AUDIO_OK or an AUDIO_ERR_*. `stream_open` says whether a
 * stream number is one that is open now, which only `audio.c` knows.
 */
/* `owner` is the stream the node goes with when that closes; 0 for none. */
uint32_t ag_add(const struct audio_node_params *p, uint32_t owner, uint32_t *id);
uint32_t ag_set(uint32_t id, const struct audio_node_params *p);
uint32_t ag_get(uint32_t id, struct audio_node_params *out);
uint32_t ag_remove(uint32_t id);
uint32_t ag_connect(uint32_t from, uint32_t to, bool (*stream_open)(uint32_t));
uint32_t ag_disconnect(uint32_t from, bool (*stream_open)(uint32_t));

/*
 * The graph from its `first`-th node, into `rep`: the mix, the output,
 * then `streams` (the open streams' numbers, `count` of them), then the
 * effects. Each node's meter is read and started again.
 */
void ag_nodes(uint32_t first, const uint32_t *streams, unsigned count,
              struct audio_reply *rep);

#endif

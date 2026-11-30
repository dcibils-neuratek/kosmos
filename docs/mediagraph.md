# Recording, a media clock and a media graph

*Designed on 29 November 2026, and agreed the same day with every
decision as proposed (Diego: "Agreed on all six, go with your
proposals"). G1 to G3 are built; G4 to G8 are not. The steps are G1 to G8. The windows are `docs/mediagraph.html`; what it stands on is
`docs/mediagraph-architecture.png`, drawn from
`docs/mediagraph-architecture.html`.*

Diego, asked where BeOS's audio is ahead of Kosmos's: "Yes, design it:
recording, media clock, node graph". BeOS's Media Kit was three things at
once. It was a **graph** of nodes that any program could add to and wire
together. Every node agreed on **one timeline**. And sound went **in** as
well as out. Kosmos's audio server is a very good mixer: one process in C,
in a scheduling band of its own, fed through shared rings, with a fader per
program. But a mixer is a single node with every program wired straight
into it. This is the design that makes it the rest.

It is written against the premise in `CLAUDE.md`: kits, servers and
drivers supply; applications orchestrate. Each piece below names what
already supplies it, and the new pieces are kits because more than one
program wants them.

---

## What a person can do with it (the feature set)

**Recording**

- **Record from a microphone, a headset or line in** with Recorder, a small
  application of its own: a level meter, Record, Pause and Stop, and a
  file in `/Home/Recordings` named by the date. WAV first; FLAC once the
  Media Kit carries its encoder.
- **Choose the input** in Mixer, beside the output chooser that is already
  drawn in `docs/usbaudio.html`. It shows each input's name, its rate,
  bits and channels, and a meter that moves, which is the first proof it
  works.
- **See when anything is listening.** A microphone mark in the Deskbar
  while any program has an input open, with the program's name on hover.
  Nothing records unseen.
- **Allow it per program.** A program asks for the microphone with
  `kosmos: needs microphone`, as the camera's `needs camera` is asked for,
  and the first time it is asked a person says yes or no.
- **Record what the machine plays.** The mix itself is an input, so a
  screen recording, or a podcast with music under it, records the sound
  the person hears, with no cable and no second program.
- **Record a camera with its sound.** The Record Kit already writes a
  camera's pictures into MP4 (`roadmap.md` 6d). The microphone's sound
  joins it as AAC in the same file, on the same clock.

**A media clock**

- **One timeline for sound, pictures and MIDI.** A film's pictures, a
  song's position, a note played on a keyboard and a recording's first
  sample are all stamped on one clock. That clock is the output device's
  own samples, read from a page every process maps, without a message.
- **Latency known, and said.** Every path through the graph knows how long
  it takes, from a program's ring to the speaker and from the microphone to
  a recording. Mixer shows it, in milliseconds, beside each path.
- **Recording in time with playback.** Overdubbing in Groove, or later an
  editor, lines the new take up with what was heard, because both are
  stamped on the clock and the path's latency is known. This is the
  feature an audio editor stands on.
- **A note at its own sample.** A MIDI key's time is already stamped
  (`roadmap.md` 4i a). On the clock, the Synth Kit places the note at the
  sample it was played, not at the next period's start. That was the piece
  of 4i d that was left.

**A media graph**

- **See where sound goes.** A Routing page in Mixer draws the graph:
  every program's stream, every input, every effect and every output, with
  wires between them.
- **Put an effect in a path.** For example, an equalizer on one program,
  a compressor on the microphone, or a limiter before the speakers. They
  are dragged in from a list of the system's own effects, and each has its
  controls in the page.
- **Send one program to another.** A wire from a program's stream to
  another program's input: Groove into Recorder, a game into a stream, the
  mix into a screen recording.
- **Several outputs at once.** The same sound to the speakers and to a
  USB headset, or each program to an output of its own (music to the
  speakers, a call to the headset).
- **Kept.** The graph a person made is kept in `/Home/Settings/Audio` and
  restored at the next boot, and also after the audio server comes back
  from a crash, as its streams already are (`docs/restart.md`, step 4).

---

## What it stands on, and what is new

| Piece | Supplied by | New? |
|---|---|---|
| Output devices, the mix, per-program faders | the audio server, `user/servers/audio.c` | grows |
| HD Audio's output | the kernel, `hal/pc/hda.c` | there |
| **HD Audio's capture** | the same driver: input stream descriptors come first, and they are counted today and never programmed | new |
| USB speakers | `xhci.c` and `uac_decode.c`, `usbaudioring.h` | there |
| **USB microphones and headsets** | the same driver: an isochronous IN endpoint, the camera's direction, already built for UVC | new |
| **The clock page** | the audio server writes it, and every process maps it read-only | new |
| **Effects: EQ, compressor, limiter, gain, delay, reverb, meter** | **the DSP Kit**, `user/kits/dsp/`. The Synth Kit's delay and reverb (`synth_dsp.c`) move into it, so there is one copy, and both the server and the Synth Kit link it | new kit |
| A recording's file: WAV | **the Record Kit** grows a sound door; `wav.lua` already reads the header | grows |
| A recording's file: FLAC, AAC | the Media Kit's FFmpeg, with its encoders built | grows |
| A camera with its sound | the Record Kit, H.264 and AAC in MP4 | grows |
| Recorder | a new application, in Lua, orchestrating the above | new app |
| Routing and Input in Mixer | Mixer, `user/bin/apps/mixer.lua`, and `audio.lua` | grows |
| The microphone mark | the Deskbar's indicators (`indicators.lua`), asking on their own clock | grows |
| Consent | `needs microphone`, granted as `needs camera` is | new grant |

**Nothing here is a second copy.** The equalizer the graph uses is the one
an editor would use, and the reverb is the one Groove already has.
Recording's file is written by the kit that already writes the camera's.

---

## The architecture

### Nodes, ports and wires

A **node** is anything sound passes through. It has input and output
**ports**, each with a format (rate, bits, channels). There are four kinds:

- **a program's stream**: what exists today, one output port fed by the
  program's ring;
- **a device**: an output, with one input port, or an input (a microphone
  or line in), with one output port;
- **an effect**: a DSP Kit processor with one input and one output, run by
  the server;
- **a program's input**: one input port, read by a program through a ring
  the server writes. This is a recording, Recorder's, or another program
  being sent sound.

The mix stays a node: the one that sums its inputs into an output, with
the faders it has now. **A machine where nobody has touched the graph is
today's machine exactly**: every stream wired to the mix, and the mix
wired to the chosen output. The graph costs nothing until it is used.

### Where a node runs: in the server, except a program's own

**Effects run inside the audio server, on its thread, in the audio band.**
Each period the server walks the graph in order: sources, effects, the
mix, outputs. Each node is a DSP Kit call on a buffer that the server owns.
No message travels, no ring is crossed, and no other process can make the
mix late. This is the part BeOS did differently: there, a node ran in its
own program's thread, so a slow node made everyone late. The audio band's
budget (`CLAUDE.md`, *Sound is above every program*) would allow program
nodes, but it cannot make a program finish in time.

**Program nodes**, an effect a program writes itself, are designed for
and not built first (*For Diego to decide*, D1). The server would write
the program's input ring and read its output ring a period later, so each
such hop costs one period, 5.8 ms, in latency. It is bounded: a program
that misses its period is bypassed for that period rather than waited for.

### Data and control

`CLAUDE.md`'s law holds throughout: **control by message, data by shared
memory**.

- **Messages**, declared shapes in `audioproto.h`:
  - `AUDIO_OP_NODES`, the graph, a page at a time;
  - `AUDIO_OP_NODE_ADD`, an effect of a kind, with its parameters;
  - `AUDIO_OP_NODE_SET`, a parameter changed;
  - `AUDIO_OP_CONNECT` and `AUDIO_OP_DISCONNECT`, a wire;
  - `AUDIO_OP_OPEN` with a direction, a stream that reads, for a recording;
  - `AUDIO_OP_CLOCK`, the clock page's capability.

  Each is one-shot: it happens because somebody asked.
- **Regions**: every program stream's ring, as now; a recording's ring,
  the same `audioring.h` shape written by the server and read by the
  program; and the clock page.

A parameter change is a message, and the server applies it at the next
period's start, so a knob never tears a period in half.

### The clock

One page, written by the audio server alone and mapped read-only by every
process that asks for it (`AUDIO_OP_CLOCK`). It holds a pair taken at
the same instant, the output's **frames played** and the **counter** when
they were. It also holds the rate and `counter_hz`, so the page converts
both ways by itself. The names say which clock a number is
(`CLAUDE.md`, *Two clocks*):

```
struct audio_clock {
    uint32_t sequence;          /* odd while being written */
    uint32_t rate;              /* the output's frames a second */
    uint64_t frames;            /* media time, in the output's frames */
    uint64_t at_counter;        /* the counter when `frames` was true */
    uint64_t counter_hz;
    uint64_t epoch_frames;      /* where media time stood when this output began */
};
```

A reader takes the sequence, reads the fields, and reads the sequence
again. Even and unchanged means a consistent pair, with no lock and no
message. **Media time never jumps**: when the output changes (a USB speaker
plugged in, whose crystal is not the machine's), `epoch_frames` carries it
on from where it was, and only the rate it advances at changes. Each
stream's own position (`frames_played` in its ring) is placed on this
timeline by the server, and a path's latency is the sum of what each node
on it holds.

That gives three things:

- **a film** shows a picture when media time reaches its time, as it does
  now from its own stream's position, but on a clock any other program can
  share;
- **a MIDI note** carries the counter when its key went down. The Synth
  Kit turns that into a media frame, and starts the note at that sample;
- **a recording's** first frame is stamped in media time, so an overdub is
  placed exactly where it was heard, less the input path's latency, which
  the graph knows.

### Recording, its busiest path

The microphone's period arrives every 5.8 ms, as an output period leaves:

1. **The device.** An HD Audio input stream or a USB isochronous IN
   transfer fills a DMA buffer, and the driver wakes the audio server, as
   the output side already does (`process_wake_audio`).
2. **The input node.** The server takes the period and converts it to the
   graph's format with `pcmconvert.h`, which already resamples output
   streams.
3. **Effects** on the input's path, if any: DSP Kit calls, microseconds
   for an equalizer on 256 frames.
4. **The program's ring.** The period is written into each reader's ring.
   Recorder's thread takes it and hands it to the Record Kit, which
   writes WAV directly into a region for the disk. **No sample is a Lua
   string**: Lua says Record and Stop, and C moves the bytes.
5. **The disk.** A recording is written in large pieces from a ring of its
   own, by the window's loop, never by a thread in the audio band, which
   waits on no server (`CLAUDE.md`, *Nothing waits on hardware*). That is
   the Playback Kit's two-ring shape, the other way round.

Where the time goes: step 2's conversion and step 3's effects are the only
loops over samples, both C, both vectorised, and both inside the server's
period. Step 4's copy is a period's bytes. The rest is the device's own
time, measured on the T14 and M700, never under QEMU.

### Consent and privacy

A microphone is the most sensitive device a machine has, so:

- **The grant is asked for by name.** A program asks with
  `kosmos: needs microphone`, and a program that did not ask cannot open
  an input. The server holds the grant check, as the kernel holds the
  device's.
- **It is seen.** The Deskbar's mark shows while any input is open, and
  says by whom.
- **It is said.** Each open and close goes into the log.

---

## How it is tested

- **In QEMU, the graph and the clock.** `hda-duplex` gives the machine a
  line in, and QEMU's `none` audio source fills it with silence on time,
  which is enough to hold the capture path's periods to the clock. A
  **loopback**, the mix wired to an input, makes a known tone go round:
  played, recorded, written to WAV, and read back at its pitch. A graph
  with an equalizer cutting 1 kHz must take a 1 kHz tone down by the cut.
  Controls: the wire removed (silence recorded), the EQ bypassed (the tone
  whole).
- **On the Mac, the DSP Kit.** `tools/test_dsp.c` holds each effect to its
  formula: an EQ's response at chosen frequencies, a compressor's gain
  curve and a limiter's ceiling. The vector loop is held to the scalar
  one, natively and through Rosetta, as `test_pack.c` does.
- **On the T14 and the M700, the microphone.** Recorded by ear, the
  latency measured with a click played and heard back through a cable,
  and `groove --report`'s counts for gaps.

---

## As built

**G1, the clock page - 0.12.143, 29 November 2026** (`testing.md`
18.1060). `struct audio_clock` in `audioproto.h`, `AUDIO_OP_CLOCK`
answered with a read-only capability; the audio server writes it by
sequence every turn, from frames handed to the output less what the output
holds, steered a quarter of the way and never back; init makes and holds
the page, so media time outlives the server. `sys.audio_clock` reads it in
C and says how long ago it was written; `audio.clock()` gives a program
`frames`, `seconds`, `rate` and `playing`. One change from the design:
the struct has `magic`, `outputs` and `playing` beside the fields drawn
above. Video does not move to it yet: it keeps its own stream's position,
which is exact for a film alone, until there is a second thing it has to
keep time with - a recording's overdub (G7) is the first.

**G2, the DSP Kit - 29 November 2026.** `user/kits/dsp/`, one header,
`dsp.h`, for every effect: a gain that ramps across a block, a meter
(peak and RMS a side), an equalizer of up to eight Audio EQ Cookbook
biquads, a soft-kneed feed-forward compressor, a look-ahead limiter, and
the Synth Kit's delay and reverb. Every effect works in place on
interleaved stereo doubles. A double holds every 32-bit sample of the mix
exactly, so a path of effects at rest gives the mix back bit for bit, and
one stereo frame is one 128-bit vector on NEON and SSE2. A biquad cannot
be spread across time, so it is spread across the two channels.

The delay and the reverb moved out of `synth_dsp.c` operation for
operation (`dsp_delay_send`, `dsp_reverb_send`), and `synth_engine.c` calls
them there now. Groove sounds the same: a song with both sends up, rendered
for eight seconds before and after the move, came out byte for byte the
same, and `tools/test_dsp.c` keeps that as two hashes of what 0.12.154's
`synth_dsp.c` made. Two small differences from the Synth Kit's copy. The
delay's line is 96000 frames, two seconds at 48 kHz, where it was 88200:
the sound only differs for a delay longer than two seconds at 44.1 kHz,
which used to be held at two. And the reverb's arrays are sized for a room
scaled up to 96 kHz (`dsp_reverb_init`); `dsp_reverb_clear` is still
Freeverb's own 44.1 kHz room, which is what Groove gets. A Synth Kit engine
is about 0.45 MB bigger for it.

`tools/test_dsp.c` holds each effect to its formula and each vector path
to its `_scalar` twin to the bit, at every length from 0 to past a block,
natively and through Rosetta: 432 checks. The limiter counts the samples
its last clamp cut by more than a rounding (`clamped`), because the clamp
hid a broken look-ahead in the first negative control; the test holds that
count to nought, and the control now fails as it should. A period of 256
frames at 48 kHz, which lasts 5333 us, on this Mac: an equalizer of eight
bells 5.1 us (1.7x the scalar loop), a compressor 1.0, a limiter 0.9, a
gain 0.07. The compressor and the limiter gain little from the lanes, since
their middle pass is a recursion with a logarithm in it; clang also
vectorises the scalar twins of the plain loops by itself, so those read
1.0x here.

Both the test and the guest build need `-ffp-contract=off`, which GCC gives
under `-std=c11` by itself. With clang's default, a multiply fused into an
add changes the delay's and reverb's hashes, and the twins only agree
because clang fuses both the same way.

**G3, the graph in the server - 29 November 2026.** `user/servers/audiograph.c`,
with no system call in it, holds the nodes, the wires and the walk;
`audio.c` asks it three things a period and hands it the graph's requests.
In this step the graph is paths: a stream's path runs from the stream to
the mix, the mix's from the mix to the output, every port has one wire,
and a path never forks. Effects run on the server's own thread, in the
audio band, on a buffer the server owns. An effect's memory is taken by
NODE_ADD and given back by NODE_REMOVE, so the period allocates nothing.

- **The messages** are in `audioproto.h`: NODES (a page of twelve),
  NODE_ADD, NODE_SET, NODE_GET, NODE_REMOVE, CONNECT and DISCONNECT. Two
  more than the design drew: GET, so Mixer can read back a node's
  settings, and REMOVE. The settings are `struct audio_node_params`, a
  kind and a union of each kind's numbers, which the kit holds to their
  ranges.
- **Older programs keep working.** The graph's fields come after
  `channels`, and the server takes a request of 96 bytes for every
  operation before the graph's. `audio.lua` sends exactly 96, and an
  installed application carries the runtime it was built with.
- **Plain costs nothing.** A stream wired to the mix and a mix wired to
  the output are mixed by the code that was there, untouched. A stream
  through an effect at rest is the same sum to the bit, because a 16-bit
  sample at the top of 32 bits is what the plain loop multiplies.
- **The mix's path gets the sum before its clip**, so a limiter there
  holds the overs instead of meeting them already cut.
- **A path that reaches no mix is not heard**, and is counted as mixed
  silence, as a muted stream is: the device is fed at its own pace and
  the clock goes on.
- **Taking an effect out closes the path behind it**: what fed it goes
  where it went, so a program is heard again as it was.
- **A loop is refused**, through the mix too, and so are a stream wired
  past the mix, a wire into a stream and a wire out of the output.
- **The badge says so.** `AUDIO_INEXACT_EFFECTS` (16) is set for a stream
  whose path, or the mix's, has an effect in it.
- **NODES meters every effect** - peak and RMS a side since the last
  NODES, in thousandths of a dB - and gives the frames each holds back,
  which today is only the limiter's look-ahead.

`tools/test_audiograph.c` (42 checks, natively and through Rosetta) holds
the walk and the wiring to their rules: an EQ at rest bit for bit, a 12 dB
cut at 1 kHz taking a 1 kHz tone down 12 dB at 48 and at 96 kHz, a wire
removed being silence, a limiter on the mix holding three times full scale
to its ceiling, the refusals, and NODES. With the loop check taken out, its
five loop and wiring checks fail. `tools/run_mediagraph.py` does the same
on a booted x86-64 machine with a note playing, reading the nodes' own
meters (`user/bin/programs/mediagraph.lua`). It has not been run yet: the
lane that wrote it does not boot the machine.

What G3 leaves for later:

- A stream's wires are kept by its stream number, which a program gets
  again each time it opens a stream. A player that opens a new stream for
  each song loses its equalizer at each song. Keeping a path by the
  program's name belongs with G6's *Kept*, when the graph is written to
  `/Home/Settings/Audio`.
- The graph is not on the page that outlives the server, so a restart
  comes back plain.
- When every ring is dry the mix is not run, so a delay's or a reverb's
  tail is cut when the music stops.
- `audio.lua` has no door to the graph yet. `mediagraph.lua` packs the
  messages by hand; they belong in `audio.lua` once, with Mixer's Routing
  page (G6).
- A delay is 1.5 MB and a reverb 0.5 MB of the server's heap each.

## For the main session (folded in, 0.12.159)

What the lane that built G2 and G3 could not do itself:

- **`Makefile`, the image.** Add to `USER_SRCS`, beside `user/servers/audio.c`:
  `user/servers/audiograph.c`, `user/kits/dsp/dsp_core.c`,
  `user/kits/dsp/dsp_eq.c`, `user/kits/dsp/dsp_dynamics.c` and
  `user/kits/dsp/dsp_space.c`. They are in one image, so the Synth Kit and
  the server share them. Without them the link fails: `synth_engine.c`
  now calls `dsp_delay_send` and `dsp_reverb_send`.
- **`Makefile`, the Synth Kit's host test.** `SYNTH_PURE` needs the four
  `dsp_*.c` files.
- **`Makefile`, two host tests**, each built natively and `-arch x86_64`
  as `test_pack` is, and added to `host-check`:

  ```
  DSP_SRCS := user/kits/dsp/dsp_core.c user/kits/dsp/dsp_eq.c \
              user/kits/dsp/dsp_dynamics.c user/kits/dsp/dsp_space.c

  $(HOSTDIR)/test_dsp: tools/test_dsp.c $(DSP_SRCS) $(wildcard user/kits/dsp/*.h)
  	@mkdir -p $(dir $@)
  	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -ffp-contract=off \
  	        -Iuser/kits/dsp -o $@ tools/test_dsp.c $(DSP_SRCS) -lm

  $(HOSTDIR)/test_audiograph: tools/test_audiograph.c user/servers/audiograph.c \
                              user/servers/audiograph.h user/include/audioproto.h \
                              $(DSP_SRCS) $(wildcard user/kits/dsp/*.h)
  	@mkdir -p $(dir $@)
  	$(HOST_CC) -std=c11 -Wall -Wextra -Werror -O2 -ffp-contract=off \
  	        -Iuser -Iuser/include -Iuser/servers -o $@ \
  	        tools/test_audiograph.c user/servers/audiograph.c $(DSP_SRCS) -lm
  ```

  with `_x86` twins of both, and run all four in `host-check`.
- **`tools/gate.py` and `tools/suite_subjects.py`**: a suite `x86-mediagraph`,
  `python3 tools/run_mediagraph.py X86`, whose subjects are the audio
  server (`AUDIO_X86`), `kit:dsp`, `kit:synth` and `program:mediagraph`;
  and `kit:dsp` among the subjects of `host` and of the suite that runs
  `test_synth`.
- **`testing.md`, `roadmap.md`, `state.md`**: the entries for G2 and G3.
- **G4 needs a decision made in init before it is built.** An input, the
  loopback included, may only be opened by a program granted
  `needs microphone` (D6), and the server has to be able to tell. That is
  a grant init makes and hands the server, as it hands the audio band, and
  init is not the lane's to edit. Until it exists G4 would be a recording
  path with no consent in front of it, so it was not started.

## Steps

Each is small enough to check by itself:

- **G1, the clock page.** The server writes it and `audio.lua` reads it.
  Video moves to it, and its own position stays its fallback. This is
  first because everything else is stamped on it.
- **G2, the DSP Kit.** The Synth Kit's delay and reverb move into it,
  and it gains EQ, compressor, limiter, gain and meter, with a host test.
  Groove sounds the same afterwards, which is the check.
- **G3, the graph in the server.** Nodes, wires and the per-period walk,
  with effects from G2 and the messages above. Today's machine has to come
  out bit for bit the same with no graph made: the bit-perfect badge is
  the check.
- **G4, inputs.** The loopback first, because QEMU can check it; then
  HD Audio's capture; then USB microphones and headsets. Also
  `needs microphone`, and the Deskbar's mark.
- **G5, Recorder and the Record Kit's sound door**: WAV, then a camera
  with its sound.
- **G6, Mixer's Routing and Input pages**, drawn here first.
- **G7, latency compensation and notes at their sample**: the overdub,
  and 4i d's last piece.
- **G8, program nodes**, if D1 says so.

---

## Decided (29 November 2026: every one as proposed)

- **D1, where effects run.** (a) In the server only, from the DSP Kit:
  safe, and no latency added. (b) Program nodes as well, an effect a
  program writes, at one period's latency a hop, bypassed when late.
  *Proposed: (a) now, and (b) as G8 once there is a program that wants
  it.*
- **D2, where the graph is shown.** A Routing page in Mixer, or a Patchbay
  application of its own. *Proposed: Mixer. It is the window about where
  sound goes.*
- **D3, Recorder.** A small application of its own, or a mode of Music.
  *Proposed: its own, as BeOS's SoundRecorder was. It is a different
  thing to do.*
- **D4, the first file format.** WAV now, FLAC when the Media Kit's
  encoders are built. *Proposed: WAV.*
- **D5, the first microphone.** A USB microphone or headset, whose path is
  the camera's and whose format the decoder already reads; HD Audio's line
  in; or the T14's own microphone. The T14's internal microphone may be a
  digital microphone behind Intel's audio DSP rather than on the HD Audio
  codec. That has to be read from the machine before it is promised, and
  if so it is a driver of its own. *Proposed: the loopback, then USB, then
  HD Audio.*
- **D6, consent.** `needs microphone`, plus asking the person the first
  time, plus the Deskbar's mark. *Proposed: all three.*

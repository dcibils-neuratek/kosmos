#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The media graph in the audio server, on a note that plays (G3).

`docs/mediagraph.md` step G3: nodes, wires and the per-period walk, with
the DSP Kit's effects run inside `/Devices/audio`. The machine boots with an
Intel HDA controller whose output QEMU drains at real time into nothing, and
`mediagraph` is typed at the prompt. It plays a held note and, reading each
node's own meter, which says what came out of the node:

  - a request in the 96-byte shape every program built before the graph
    sends is still answered (`audio.streams`);
  - a stream nobody wired is plain: no AUDIO_INEXACT_EFFECTS;
  - an equalizer with every band off, wired into the note's path, has the
    note come out of it, and the stream's badge says EFFECTS;
  - two high-passes at 9 kHz on a 110 Hz note take it down by more than
    20 dB, measured at the node;
  - the control: its wire to the mix cut, nothing comes out of it at all;
  - taken out, the path closes behind it and the stream is plain again;
  - a limiter on the mix at -20 dB holds the note's peak at -20 dB, with
    its look-ahead counted as latency;
  - a loop - the limiter back into the mix that feeds it - is refused.

What it does not prove, and the host tests do (`tools/test_dsp.c`,
`tools/test_audiograph.c`): each effect against its formula, the vector
paths against their scalar twins, and a stream through effects at rest
bit for bit.

Usage: run_mediagraph.py X86_IMAGE
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_x86 as X  # noqa: E402

AUDIO_INEXACT_EFFECTS = 16
AUDIO_ERR_WIRE = 8

LINE = re.compile(
    r"mediagraph: old (\w+); plain bits (-?\d+); wired (\d+) (\d+) (\d+) through rms "
    r"(-?\d+) bits (-?\d+); cut rms (-?\d+); unwired (\d+) rms (-?\d+); removed (\d+) "
    r"bits (-?\d+); limiter (\d+) (\d+) (\d+) peak (-?\d+) latency (\d+); loop (\d+); "
    r"effects left (\d+)")


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    fails = []
    checks = 0

    def check(ok, complaint):
        nonlocal checks

        if ok:
            checks += 1
        else:
            fails.append(complaint)

    out = X.boot(image, None, 120.0, typed=["mediagraph"], extra=(
        "-device", "ich9-intel-hda",
        "-device", "hda-output,audiodev=a0",
        "-audiodev", "none,id=a0",
    ))

    if out is None:
        print("FAIL: the machine would not boot with an HDA controller")
        return 1

    said = LINE.search(out)
    told = "\n    ".join(l for l in out.splitlines()
                         if "mediagraph" in l or l.startswith("init: the audio"))

    if said is None:
        print("FAIL: the graph was not used through:\n    " + told)
        return 1

    g = [said.group(i) for i in range(0, 20)]
    old, plain_bits = g[1], int(g[2])
    added, wired_in, wired_out = int(g[3]), int(g[4]), int(g[5])
    through_rms, effect_bits, cut_rms = int(g[6]), int(g[7]), int(g[8])
    unwired_err, unwired_rms = int(g[9]), int(g[10])
    removed_err, after_bits = int(g[11]), int(g[12])
    lim_added, lim_in, lim_out = int(g[13]), int(g[14]), int(g[15])
    lim_peak, lim_latency, loop, count = int(g[16]), int(g[17]), int(g[18]), int(g[19])

    print("mediagraph: through the EQ %.1f dB RMS, high-passed %.1f, limited peak %.2f dB, "
          "%d frames of look-ahead" % (through_rms / 1000.0, cut_rms / 1000.0,
                                       lim_peak / 1000.0, lim_latency))

    check(old == "true", "a request in the old 96-byte shape was not answered")
    check(plain_bits >= 0 and plain_bits & AUDIO_INEXACT_EFFECTS == 0,
          "a stream nobody wired says EFFECTS (bits %d)" % plain_bits)
    check(added == 0 and wired_in == 0 and wired_out == 0,
          "the equalizer was not made and wired: %d %d %d" % (added, wired_in, wired_out))
    check(-40000 < through_rms < 0,
          "the note through the equalizer was metered at %d mdB RMS" % through_rms)
    check(effect_bits >= 0 and effect_bits & AUDIO_INEXACT_EFFECTS,
          "a stream through an equalizer does not say EFFECTS (bits %d)" % effect_bits)
    check(cut_rms < through_rms - 20000,
          "two high-passes at 9 kHz took a 110 Hz note from %d to only %d mdB"
          % (through_rms, cut_rms))
    check(unwired_err == 0 and unwired_rms == -240000,
          "an equalizer wired to nothing still gave out sound (%d mdB, error %d)"
          % (unwired_rms, unwired_err))
    check(removed_err == 0 and after_bits >= 0 and after_bits & AUDIO_INEXACT_EFFECTS == 0,
          "the equalizer taken out left the stream unplain (error %d, bits %d)"
          % (removed_err, after_bits))
    check(lim_added == 0 and lim_in == 0 and lim_out == 0,
          "the limiter was not put on the mix: %d %d %d" % (lim_added, lim_in, lim_out))
    check(-26000 < lim_peak <= -19990,
          "the limiter at -20 dB let the note peak at %d mdB" % lim_peak)
    check(lim_latency in (44, 48),
          "a millisecond of look-ahead is %d frames, not 44 or 48" % lim_latency)
    check(loop == AUDIO_ERR_WIRE, "a loop back into the mix was answered %d" % loop)
    check(count == 0, "after both were removed the graph still had %d effects" % count)

    if fails:
        for f in fails:
            print("FAIL: " + f)
        print("    " + told)
        return 1

    print("PASS: %d checks on the media graph (the old shape answered, an equalizer in a "
          "program's path metered and cutting, its wire removed is silence, taken out "
          "the path closes, a limiter on the mix at its ceiling, a loop refused)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

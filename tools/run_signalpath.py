#!/usr/bin/env python3
# Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's signal path: opened from the song's format, it says bit-perfect
for a song nothing changes, and names the volume, the speaker's rate and bits,
and the equaliser as each is met.

    python3 tools/run_signalpath.py <image> <apps folder> [--shots <folder>]
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_player as P                                      # noqa: E402
import run_playlists as L                                   # noqa: E402

SONGS = (("Alder", 44100, "s16"), ("Birch", 48000, "s32"))
VOLUME_X, VOLUME_W = 340 + 130, 100         # from the window's right side
EQ_SWITCH = (130, 26)                       # in the equaliser's panel


def make_songs(work):
    out = []
    for i, (name, rate, form) in enumerate(SONGS, 1):
        path = os.path.join(work, name + ".flac")
        P.ff("-f", "lavfi", "-i", "sine=f=440:r=%d:d=120" % rate, "-ac", "2", "-c:a", "flac",
             "-sample_fmt", form, "-metadata", "title=" + name, "-metadata", "artist=The Trees",
             "-metadata", "album=Orchard", "-metadata", "track=%d/2" % i, path)
        out.append("%s:/Home/Music/Orchard/%02d-%s.flac" % (path, i, name))
    return out


def act(guest, hand, check):
    def tells(words, complaint, at):
        check(hand.says("music: path " + words, at), "%s: %r" % (
            complaint, [l.split("music: ")[1] for l in guest.seen[at:].splitlines()
                        if "music: path" in l][-8:]))

    wide, tall = hand.place[2], hand.place[3]
    strip = tall - P.NOW_H

    hand.click(400, L.TOP + L.HEAD_ROW + L.ROW // 2)
    hand.step("music: badge FLAC 44.1 kHz / 16-bit \u00b7 bit-perfect", lambda: hand.keys("\r"),
              "Return on a song")

    # The format's own words, wherever the names before them end.
    at = len(guest.seen)
    for x in range(230, 560, 40):
        hand.click(x, strip + 24)
        if hand.says("music: signal path at", at, 1):
            break
    tells("Bit-perfect.", "a song nothing changes", at)
    tells("The file: 01-Alder.flac in /Home/Music/Orchard, FLAC 44.1 kHz / 16-bit", "its file", at)
    hand.shot("exact")

    at = len(guest.seen)
    hand.click(wide - VOLUME_X + VOLUME_W // 2, strip + 68)
    tells("Volume: Music at ", "the volume halfway", at)
    tells("What changes it: the volume.", "the volume halfway", at)

    # The next song, at a rate and a size the machine's sound does not take.
    at = len(guest.seen)
    hand.click(98 + 110 + 10, strip + 68)
    tells("Converted: the speaker takes 44.1 kHz, to 44.1 kHz *", "a 48 kHz song", at)
    tells("Shortened: from ", "a 24-bit song", at)

    # The equaliser takes the panel's place, and Escape closes either.
    at = len(guest.seen)
    hand.step("music: equaliser shown at", lambda: hand.keys("\x05"), "Control E")
    m = re.search(r"equaliser shown at (\d+),(\d+)", guest.seen[at:])
    check("music: signal path hidden" in guest.seen[at:], "the equaliser opened over the signal path")
    hand.click(int(m.group(1)) + EQ_SWITCH[0], int(m.group(2)) + EQ_SWITCH[1])
    hand.keys("\x1b")
    time.sleep(0.5)

    at = len(guest.seen)
    hand.click(wide - 104, 22)
    hand.item("Signal Path", at)
    tells("Equaliser: ", "the equaliser on", at)
    tells("What changes it: the equaliser, the volume, the speaker's rate and the speaker's bits.", "the equaliser on", at)
    hand.shot("changed")
    hand.step("music: signal path hidden", lambda: hand.keys("\x1b"), "Escape")


if __name__ == "__main__":
    sys.exit(L.on_music("signalpath", make_songs, len(SONGS), act,
                        "Music's signal path: bit-perfect, then the volume and the equaliser named"))

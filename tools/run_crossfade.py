#!/usr/bin/env python3
# Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's Crossfade, heard: three songs, each a tone of its own, played with
four seconds chosen. The first two are an album in its order and are joined;
the third is from another and is faded over the second.

    python3 tools/run_crossfade.py <image> <apps folder> [--shots <folder>]
"""

import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_equaliser as E                                   # noqa: E402
import run_player as P                                      # noqa: E402
import run_playlists as L                                   # noqa: E402

# Title, album, track, tone. Each at -12 dB, for LENGTH seconds.
SONGS = (("Alder", "Orchard", 1, 250), ("Birch", "Orchard", 2, 1000), ("Cedar", "Wood", 1, 4000))
LENGTH, FADE = 9, 4
DOTS = (976, 22)
WINDOW = P.RATE // 50                                       # 20 ms: whole cycles of each


def make_songs(work):
    out = []
    for name, album, track, hz in SONGS:
        path = os.path.join(work, name + ".flac")
        P.ff("-f", "lavfi", "-i", "aevalsrc=0.25*sin(2*PI*%d*t)|0.25*sin(2*PI*%d*t):s=%d:d=%d"
             % (hz, hz, P.RATE, LENGTH), "-c:a", "flac", "-sample_fmt", "s16",
             "-metadata", "title=" + name, "-metadata", "artist=The Trees",
             "-metadata", "album=" + album, "-metadata", "track=%d" % track, path)
        out.append("%s:/Home/Music/%s/%02d-%s.flac" % (path, album, track, name))
    return out


def act(guest, hand, check):
    at = len(guest.seen)
    hand.click(*DOTS)
    hand.item("Crossfade", at)
    hand.shot("menu")
    hand.item("%d Seconds" % FADE, at)
    check(hand.says("music: fade %d" % FADE, at), "%d Seconds was not chosen" % FADE)

    mark, at = os.path.getsize(guest.wav), len(guest.seen)
    hand.click(400, L.TOP + L.HEAD_ROW + L.ROW // 2)
    hand.step("music: playing 1 of 3, Alder", lambda: hand.keys("\r"), "Return on a song")
    check(hand.says("music: the queue ended", at, 60), "the three songs never ended")

    heard = P.samples(guest.wav, mark)
    levels = [[E.level(heard[i:i + WINDOW], hz) for *_, hz in SONGS]
              for i in range(0, len(heard) - WINDOW, WINDOW)]

    def both(a, b):
        """Seconds in which two songs are heard, each within 30 dB of its own level."""
        return sum(w[a] > -42 and w[b] > -42 for w in levels) * WINDOW / P.RATE

    sounding = sum(max(w) > -42 for w in levels) * WINDOW / P.RATE

    check(both(0, 1) <= 0.05, "an album's songs were faded for %.2f s" % both(0, 1))
    # Each is more than 30 dB down, and not counted, at its end of the fade.
    counted = FADE * (1 - 4 / math.pi * math.asin(10 ** (-30 / 20)))
    check(abs(both(1, 2) - counted) <= 0.06, "the third song was faded over %.2f s, wanted %.2f"
          % (both(1, 2), counted))
    check(abs(sounding - (3 * LENGTH - FADE)) <= 0.1, "%.2f s of sound, wanted %d"
          % (sounding, 3 * LENGTH - FADE))

    # Halfway, each is 3 dB below its own level.
    over = [w for w in levels if w[1] > -42 and w[2] > -42]
    middle = over[len(over) // 2] if over else (0, 0, 0)
    want = 20 * math.log10(0.25) - 3.01
    check(all(abs(v - want) <= 0.3 for v in middle[1:]),
          "halfway the two are at %.1f and %.1f dB, wanted %.1f" % (middle[1], middle[2], want))


if __name__ == "__main__":
    sys.exit(L.on_music("crossfade", make_songs, len(SONGS), act,
                        "Music's Crossfade: an album's songs joined, and another's faded over "
                        "four seconds at equal power", wav="heard.wav"))

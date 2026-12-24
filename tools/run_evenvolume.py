#!/usr/bin/env python3
# Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's Even Volume, heard: two songs with ReplayGain tags are played with
it off, by song and by album, and their tones measured in what the sound card
was given.

    python3 tools/run_evenvolume.py <image> <apps folder> [--shots <folder>]
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_equaliser as E                                   # noqa: E402
import run_player as P                                      # noqa: E402
import run_playlists as L                                   # noqa: E402

# Each song's gain by itself; the second's peak leaves it 6 dB of its 9.
SONGS = (("Alder", "-6.54 dB", "0.95"), ("Birch", "+9.00 dB", "0.501187"))
ALBUM = "-3.00 dB"
DOTS = (976, 22)


def make_songs(work):
    out = []
    for i, (name, gain, peak) in enumerate(SONGS, 1):
        path = os.path.join(work, name + ".flac")
        tones = "0.1*sin(2*PI*250*t)+0.1*sin(2*PI*1000*t)"
        P.ff("-f", "lavfi", "-i", "aevalsrc=%s|%s:s=44100:d=150" % (tones, tones),
             "-c:a", "flac", "-sample_fmt", "s16", "-metadata", "title=" + name,
             "-metadata", "artist=The Trees", "-metadata", "album=Orchard",
             "-metadata", "track=%d/2" % i,
             "-metadata", "REPLAYGAIN_TRACK_GAIN=" + gain,
             "-metadata", "REPLAYGAIN_TRACK_PEAK=" + peak,
             "-metadata", "REPLAYGAIN_ALBUM_GAIN=" + ALBUM,
             "-metadata", "REPLAYGAIN_ALBUM_PEAK=0.95", path)
        out.append("%s:/Home/Music/Orchard/%02d-%s.flac" % (path, i, name))
    return out


def act(guest, hand, check):
    def near(want, what):
        got = E.heard(guest)
        check(all(abs(g - want) <= 0.1 for g in got),
              "%s: %.2f and %.2f dB, wanted %.2f" % ((what,) + got + (want,)))

    def choose(words, says):
        at = len(guest.seen)
        hand.click(*DOTS)
        hand.item("Even Volume", at)
        hand.shot("menu")
        hand.item(words, at)
        check(hand.says("music: even volume " + says, at), "%s was not chosen" % words)

    def next_song(name):
        hand.step("music: heard " + name,
                  lambda: hand.click(98 + 120, hand.place[3] - P.NOW_H + 68), "Next")

    hand.click(400, L.TOP + L.HEAD_ROW + L.ROW // 2)
    hand.step("music: playing 1 of 2, Alder", lambda: hand.keys("\r"), "Return on a song")
    near(-20, "Even Volume off")
    check(hand.says("bit-perfect", 0), "the tags changed a song with Even Volume off")

    choose("By Song", "song")
    near(-26.54, "the first song by itself")
    check(hand.says("evened by -6.5 dB", 0), "the badge does not say so: %r"
          % re.findall(r"badge .*", guest.seen)[-2:])
    next_song("Birch")
    near(-14, "the second song, held to its peak")

    choose("By Album", "album")
    near(-23, "the second song by its album")

    choose("Off", "off")
    near(-20, "Even Volume off again")


if __name__ == "__main__":
    sys.exit(L.on_music("evenvolume", make_songs, len(SONGS), act,
                        "Music's Even Volume: off, by song - one turned down, one turned up as "
                        "far as its peak - by album, and off again", wav="heard.wav"))

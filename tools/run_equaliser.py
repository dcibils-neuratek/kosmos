#!/usr/bin/env python3
# Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's equaliser, heard: two songs of a 250 Hz and a 1 kHz tone are
played, and each tone is measured in what the sound card was given, with the
1 kHz band set and the equaliser off, on, on over the next song, and off.

    python3 tools/run_equaliser.py <image> <apps folder> [--shots <folder>]
"""

import math
import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_player as P                                      # noqa: E402
import run_playlists as L                                   # noqa: E402

RATE = P.RATE                   # the recording's
SONGS = (("Alder", 48000), ("Birch", 44100))
SWITCH = (130, 26)              # in the panel, as equaliser.lua places them
PRESET = (384, 26)
PREAMP, BAND_1K, BAND_32 = 47, 335, 105
BOTTOM, MIDDLE = 220, 149       # a slider's -12 dB and 0


def make_songs(work):
    out = []
    for i, (name, rate) in enumerate(SONGS, 1):
        path = os.path.join(work, name + ".flac")
        tones = "0.1*sin(2*PI*250*t)+0.1*sin(2*PI*1000*t)"
        P.ff("-f", "lavfi", "-i", "aevalsrc=%s|%s:s=%d:d=150" % (tones, tones, rate),
             "-c:a", "flac", "-sample_fmt", "s16", "-metadata", "title=" + name,
             "-metadata", "artist=The Trees", "-metadata", "album=Orchard",
             "-metadata", "track=%d/2" % i, path)
        out.append("%s:/Home/Music/Orchard/%02d-%s.flac" % (path, i, name))
    return out


def level(x, freq):
    """The level of `freq` in the samples `x`, in dB of a full-scale sine."""
    w = 2 * math.pi * freq / RATE
    re_ = sum(v * math.cos(w * i) for i, v in enumerate(x))
    im = sum(v * math.sin(w * i) for i, v in enumerate(x))
    return 20 * math.log10(max(2 * math.hypot(re_, im) / len(x) / 32768, 1e-9))


def heard(guest):
    """The two tones' levels over half a second, a second from now."""
    time.sleep(1.5)
    end = os.path.getsize(guest.wav)
    x = P.samples(guest.wav, end - 4 * RATE, end)[-RATE // 2:]
    return level(x, 250), level(x, 1000)


def act(guest, hand, check):
    def tones():
        return heard(guest)

    def near(got, want, what, by=0.3):
        check(all(abs(g - w) <= by for g, w in zip(got, want)),
              "%s: 250 Hz at %.2f dB and 1 kHz at %.2f, wanted %.2f and %.2f"
              % ((what,) + tuple(got) + tuple(want)))

    hand.click(400, L.TOP + L.HEAD_ROW + L.ROW // 2)
    hand.step("music: playing 1 of 2, Alder", lambda: hand.keys("\r"), "Return on a song")
    plain = tones()
    near(plain, (-20, -20), "the song as it is")

    at = len(guest.seen)
    hand.step("music: equaliser shown at", lambda: hand.keys("\x05"), "Control E")
    m = re.search(r"equaliser shown at (\d+),(\d+)", guest.seen[at:])
    left, top = (int(v) for v in m.groups())

    def press(x, y):
        hand.click(left + x, top + y)

    def says(words, x, y, complaint):
        at = len(guest.seen)
        press(x, y)
        check(hand.says(words, at), "%s: never said %r" % (complaint, words))

    # A band set and not switched on changes nothing.
    says("equaliser: 1k \u221212", BAND_1K, BOTTOM, "the 1 kHz slider")
    near(tones(), plain, "the band set with the equaliser off", 0.05)

    says("equaliser: on", *SWITCH, "the switch")
    cut = tones()
    near(cut, (plain[0], plain[1] - 12), "1 kHz cut by 12 dB", 0.6)
    check(hand.says("converted (rate, effects)", 0), "the badge never said the sound is changed")
    hand.shot("1-on")

    says("equaliser: Preamp \u221212", PREAMP, BOTTOM, "the preamp")
    near(tones(), (cut[0] - 12, cut[1] - 12), "the preamp at -12 dB", 0.1)

    # A second press puts a slider back to 0.
    says("equaliser: Preamp 0", PREAMP, MIDDLE, "the preamp put back")
    near(tones(), cut, "the preamp back at 0", 0.1)

    # The next song has another rate, so it plays on another stream.
    at = len(guest.seen)
    hand.step("music: heard Birch", lambda: hand.click(98 + 120, hand.place[3] - P.NOW_H + 68),
              "Next")
    near(tones(), cut, "the next song", 0.6)
    check("equaliser: no" not in guest.seen, "an effect was refused: %r"
          % re.findall(r"equaliser: .*", guest.seen)[-3:])

    says("equaliser: off", *SWITCH, "the switch, off")
    near(tones(), plain, "the equaliser off again")

    # A preset, whose preamp makes room for its highest band, and one saved.
    def preset(row, words, complaint):
        at = len(guest.seen)
        press(*PRESET)
        hand.first_menu(row, at)
        check(hand.says(words, at), "%s: never said %r" % (complaint, words))

    preset(2, "equaliser: Bass, preamp -6", "Bass chosen")
    says("equaliser: 32 0", BAND_32, MIDDLE, "a band of Bass moved")
    hand.shot("2-custom")
    preset(10, "", "Save")
    time.sleep(0.5)
    hand.step("equaliser: saved as Mine", lambda: hand.keys("Mine\r"), "a name typed")
    preset(1, "equaliser: Flat, preamp 0", "Flat chosen")
    preset(9, "equaliser: Mine, preamp -5", "the saved one chosen")
    hand.shot("3-mine")

    hand.step("music: equaliser hidden", lambda: hand.keys("\x05"), "Control E again")
    hand.shot("4-off")


if __name__ == "__main__":
    sys.exit(L.on_music("equaliser", make_songs, len(SONGS), act,
                        "Music's equaliser: a band set while it is off leaves the sound, on it "
                        "cuts 1 kHz by 12 dB and says so, the preamp, a slider back to 0, the "
                        "next song at another rate, and off again as it was; a preset, and one of its own", wav="heard.wav"))

#!/usr/bin/env python3
# Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Where Music plays, chosen in Music: a USB speaker is plugged in and a song
plays on it; the speaker's name in the band opens a menu that moves the song
to the machine's own sound, and the three dots move it back. What each one
played is recorded and measured.

    python3 tools/run_outputs.py <image> <apps folder> [--shots <folder>]
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_player as P                                      # noqa: E402
import run_playlists as L                                   # noqa: E402
import scratch                                              # noqa: E402

DOTS = (976, 22)
NAME = "outputs"
SPEAKER = os.path.join(scratch.directory(NAME), "speaker.wav")


def make_songs(work):
    path = os.path.join(work, "Alder.flac")
    P.ff("-f", "lavfi", "-i", "aevalsrc=0.25*sin(2*PI*500*t)|0.25*sin(2*PI*500*t):s=48000:d=180",
         "-c:a", "flac", "-sample_fmt", "s16", "-metadata", "title=Alder",
         "-metadata", "artist=The Trees", path)
    return [path + ":/Home/Music/Alder.flac"]


def act(guest, hand, check):
    def loud(wav):
        """The part of the last second recorded in `wav` that has sound."""
        start = os.path.getsize(wav)
        time.sleep(1.5)
        x = P.samples(wav, start - start % 4)
        return sum(abs(v) > 200 for v in x) / len(x) if x else 0

    def plays_on(usb, what):
        time.sleep(1)
        there, here = loud(SPEAKER), loud(guest.wav)
        check((there if usb else here) > 0.8 and (here if usb else there) < 0.05,
              "%s: the speaker sounded for %.2f of the time and the machine for %.2f"
              % (what, there, here))

    def output():
        return (re.findall(r"music: output (.*), (\d) there", guest.seen) or [("", "0")])[-1]

    name, count = output()
    check("USB" in name and count == "2", "the outputs at the start: %r, %s" % (name, count))
    speaker = name.split(" \u00b7")[0]

    hand.click(400, L.TOP + L.HEAD_ROW + L.ROW // 2)
    hand.step("music: playing 1 of 1, Alder", lambda: hand.keys("\r"), "Return on a song")
    plays_on(True, "the song started")

    at = len(guest.seen)
    hand.click(hand.place[2] - 340 - 60, hand.place[3] - P.NOW_H + 46)
    time.sleep(0.5)
    hand.shot("band")
    hand.first_menu(1, at)
    check(hand.says("music: output Built-in, 2 there", at), "Built-in was not chosen in the band")
    plays_on(False, "Built-in chosen")

    at = len(guest.seen)
    hand.click(*DOTS)
    hand.item("Output", at)
    time.sleep(0.5)
    hand.shot("dots")
    hand.item(speaker, at)
    check(hand.says("music: output " + speaker, at), "the speaker was not chosen in the dots")
    plays_on(True, "the speaker chosen again")


if __name__ == "__main__":
    sys.exit(L.on_music(NAME, make_songs, 1, act,
                        "where Music plays: a USB speaker, the machine's own chosen in the band, "
                        "and the speaker again in the dots", wav="heard.wav",
                        extra=("-device", "qemu-xhci,id=usb9",
                               "-audiodev", "wav,id=spk0,path=%s,out.frequency=48000,"
                               "out.channels=2,out.format=s16" % SPEAKER,
                               "-device", "usb-audio,bus=usb9.0,audiodev=spk0")))

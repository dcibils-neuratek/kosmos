#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's Up Next, used with a pointer (`docs/player.md` P8).

Five songs on a made disk, each longer than the queue decodes ahead, so what
comes next can still be changed. One plays; others are put next and later
from their right click, dragged into another order, taken out and cleared.
What is heard is then read from Music: the song put next plays when Next is
pressed, the one after it when a song reaches its end by itself, and one put
next after the queue ended when Play is pressed.

Control: after Clear the same song goes on, and at its end nothing follows.

Usage: run_upnext.py IMAGE APPS [--shots FOLDER]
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

NAMES = ("Alder", "Birch", "Cedar", "Damson", "Elm")
SECONDS = 70                    # more than the kit's ring holds
WIDE = 330                      # the panel's width
BAR = (332, 84)                 # the time bar: where it starts, how long
HEAD, HEADING, QROW = 38, 28, 44


def make_songs(work):
    out = []
    for i, name in enumerate(NAMES, 1):
        path = os.path.join(work, name + ".flac")
        P.ff("-f", "lavfi", "-i", "sine=frequency=%d:sample_rate=48000:duration=%d"
             % (200 + 60 * i, SECONDS), "-ac", "2", "-c:a", "flac",
             "-metadata", "title=" + name, "-metadata", "artist=The Trees",
             "-metadata", "album=Orchard", "-metadata", "track=%d/5" % i, path)
        out.append("%s:/Home/Music/Orchard/%02d-%s.flac" % (path, i, name))
    return out


def main():
    image = sys.argv[1]
    shots = sys.argv[sys.argv.index("--shots") + 1] if "--shots" in sys.argv else None
    work = scratch.directory("upnext")
    disk = os.path.join(work, "disk.img")
    checks, fails = 0, []

    def check(ok, complaint):
        nonlocal checks
        if ok:
            checks += 1
        else:
            fails.append(complaint)

    if not P.make_disk(image, disk, make_songs(work)):
        return 1

    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                              # noqa: E402

    R.extra_args(image, ["-audiodev", "none,id=snd0", "-device", "ich9-intel-hda",
                         "-device", "hda-output,audiodev=snd0"])
    guest = R.Guest(image, 180)

    try:
        guest.wait_for("kosmos>", "a shell prompt")
        mark = len(guest.seen)
        guest.type("wm music")
        place = P.window_of(guest, mark)

        if place is None:
            raise R.Failure("Music's window never opened")

        guest.wait_for_line("music: library 5 songs", "Music to read its library", mark)
        time.sleep(1)
        hand = L.hands(R, guest, place, check, shots)
        left = place[2] - WIDE

        def row(n):
            return L.TOP + L.HEAD_ROW + (n - 1) * L.ROW + L.ROW // 2

        def coming(n, headings=1):
            """Song `n` of the panel, under `headings` headings."""
            return L.TOP + HEAD + headings * HEADING + (n - 1) * QROW + QROW // 2

        def heard():
            return re.findall(r"music: heard (\w+)", guest.seen)

        # The first plays, and the panel opens beside a list that still fits.
        hand.click(400, row(1))
        time.sleep(0.05)
        hand.step("music: playing 1 of 5, Alder", lambda: hand.keys("\r"), "Return on a song")
        hand.step("music: up next shown", lambda: hand.keys("\x15"), "Control U")
        hand.shot("1-open")

        # From a song's right click: Play next is its second row, later its third.
        def ask(n, item):
            at = len(guest.seen)
            hand.click(300, row(n), "right")
            hand.first_menu(item, at)

        hand.step("music: Elm plays next", lambda: ask(5, 2), "Play next")
        hand.step("music: Damson plays later", lambda: ask(4, 3), "Play later")
        hand.shot("2-added")

        # Damson dragged above Elm, and the first of the list taken out.
        hand.step("music: up next moved",
                  lambda: hand.drag(left + 120, coming(2), left + 120, coming(1) - 16, "3-drag"),
                  "a song dragged up")
        hand.shot("4-moved")

        def remove():
            at = len(guest.seen)
            hand.click(left + 120, coming(3, 2), "right")
            hand.first_menu(2, at)

        hand.step("music: up next lost Birch", remove, "Remove")

        # Next plays what was put first.
        at = len(guest.seen)
        band = place[3] - 96
        hand.click(218, band + 68)
        check(hand.says("music: heard Damson", at, 15),
              "Next did not go to Damson, but %r" % heard()[-3:])
        hand.shot("5-next")

        # Near its end, the song after it follows by itself.
        def near_the_end(words, complaint):
            at = len(guest.seen)
            hand.click(BAR[0] + BAR[1] * 95 // 100, band + 68)
            check(hand.says(words, at, 25), "%s, but %r" % (complaint, heard()[-3:]))

        near_the_end("music: heard Elm", "Elm did not follow Damson")

        # And Clear leaves the song playing.
        hand.step("music: up next cleared of", lambda: hand.click(place[2] - 30, L.TOP + 18),
                  "Clear")
        hand.shot("6-cleared")
        near_the_end("music: the queue ended", "with nothing after it, Elm did not end the queue")

        # Something put next after the end is what Play goes on to.
        hand.step("music: Cedar plays next", lambda: ask(3, 2), "Play next after the end")
        at = len(guest.seen)
        hand.keys(" ")
        check(hand.says("music: heard Cedar", at, 15), "Play did not go on to Cedar")
        hand.step("music: up next hidden", lambda: hand.keys("\x15"), "Control U again")
        check("Traceback" not in guest.seen and "stopped:" not in guest.seen[mark:],
              "Music stopped")
    except R.Failure as e:
        fails.append(str(e))
    finally:
        if shots:
            with open(os.path.join(shots, "guest.log"), "w") as f:
                f.write(guest.seen)
        guest.close()

    for f in fails:
        print("FAIL: " + f)
    if fails:
        return 1

    print("PASS: %d checks on Music's Up Next: opened, filled, ordered, emptied and heard" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

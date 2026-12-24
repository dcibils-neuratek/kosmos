#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's mini player and the Deskbar's buttons (`docs/player.md` P9).

Five songs on a made disk. Nothing plays, and the Deskbar shows nothing. One
is played, and the Deskbar's next, pause and song's name are pressed. The
window is folded, its own buttons and bar are pressed, it is moved by an
empty place, kept on top of another window and opened again at its old size.
A keyboard's media key reaches it folded.

Control: with Keep on top off, the same press lands on the window in front.

Usage: run_miniplayer.py IMAGE APPS [--shots FOLDER]
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_playlists as L                                   # noqa: E402
import run_upnext as U                                      # noqa: E402

MINI = (380, 118)
PREV, PLAY, NEXT = (99, 66), (134, 66), (169, 66)    # the buttons' middles
BAR = (54, 97, 272)                                  # the time bar: x, y, width
STEP = 26                                            # between the Deskbar's buttons


def act(guest, hand, check):
    whole = hand.place

    def find(pattern, mark, seconds=10):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            guest._read_available()
            m = re.findall(pattern, guest.seen[mark:])
            if m:
                return m[-1]
            time.sleep(0.1)
        return None

    def bar(n):
        """Presses the Deskbar's piece `n`: a button, or 3 for the words."""
        m = re.findall(r"deskbar: [^\r\n]*(?:playing|paused) at (\d+)", guest.seen)
        if not m:
            raise RuntimeError("the Deskbar never showed what plays")
        hand.click(int(m[-1]) + n * STEP + 9 - hand.place[0], 14 - hand.place[1])

    def heard(name, what, complaint):
        at = len(guest.seen)
        what()
        check(hand.says("music: heard " + name, at, 15), complaint)

    check(not re.search(r"deskbar: .* (playing|paused) at", guest.seen),
          "the Deskbar showed a song with nothing playing")

    # Played, and worked from the Deskbar.
    at = len(guest.seen)
    hand.click(400, L.TOP + L.HEAD_ROW + L.ROW // 2)
    hand.keys("\r")
    check(find(r"deskbar: Alder \S+ The Trees, playing at \d+", at), "the Deskbar did not show Alder")
    heard("Birch", lambda: bar(2), "the Deskbar's next did not play Birch")
    at = len(guest.seen)
    bar(1)
    check(find(r"deskbar: Birch [^\r\n]*, paused at \d+", at), "the Deskbar's pause did not pause")
    at = len(guest.seen)
    bar(1)
    check(find(r"deskbar: Birch [^\r\n]*, playing at \d+", at), "the Deskbar's play did not play")
    hand.shot("1-bar")

    # Folded, from its pill in the strip.
    def fold():
        hand.click(whole[2] - 340 - 30 - 20, whole[3] - 96 + 20)

    hand.step("music: the mini player", fold, "Mini")
    time.sleep(1)
    hand.shot("2-mini")
    heard("Cedar", lambda: hand.click(*NEXT), "the mini player's next did not play Cedar")
    at = len(guest.seen)
    hand.click(*PLAY)
    check(find(r"deskbar: Cedar [^\r\n]*, paused at \d+", at), "its pause did not pause")
    hand.click(*PLAY)
    heard("Damson", lambda: hand.click(BAR[0] + BAR[2] * 97 // 100, BAR[1]),
          "its bar did not go near the song's end")
    at = len(guest.seen)
    press(guest, "audionext")
    check(find(r"music: heard (Elm)", at), "a media key did not reach the mini player")

    # Moved by a place with nothing on it.
    hand.drag(210, 66, 210 + 300, 66 + 260)
    hand.place = (whole[0] + 300, whole[1] + 260) + MINI
    hand.shot("3-moved")

    # Kept on top: another window is opened over it and brought to the front.
    def menu(n):
        at = len(guest.seen)
        hand.click(210, 66, "right")
        hand.first_menu(n, at)

    hand.step("wm: Music kept above the others", lambda: menu(2), "Keep on top")
    at = len(guest.seen)
    press(guest, "meta_l", "slash")
    over = find(r"wm: window Shortcuts at (\d+),(\d+) (\d+)x(\d+)", at, 20)
    check(over, "Shortcuts did not open")
    time.sleep(1.5)
    hand.shot("4-on-top")

    def back():                             # the first press starts the song again
        hand.click(*PREV)
        hand.click(*PREV)

    heard("Damson", back,
          "a press on the mini player over Shortcuts did not reach it")
    hand.step("wm: Music no longer above the others", lambda: menu(2), "Keep on top again")

    # Control: behind the window in front, the same press reaches nothing.
    x, y = (int(v) for v in over[:2])
    hand.click(x + 550 - hand.place[0], y + 22 - hand.place[1])
    at = len(guest.seen)
    hand.click(*NEXT)
    check(not hand.says("music: heard", at, 3), "control: a press on Shortcuts reached Music")
    hand.shot("5-behind")

    # Opened again, as it was.
    bar(3)
    time.sleep(0.5)
    hand.step("music: the whole player", lambda: hand.click(PREV[0] + 10, 22), "the song's name")
    time.sleep(1)
    hand.shot("6-whole")


def press(guest, *names):
    """Keys pressed together, by QEMU's names for them."""
    for down, order in ((True, names), (False, reversed(names))):
        for name in order:
            guest._qmp("input-send-event", {"events": [
                {"type": "key", "data": {"down": down,
                                         "key": {"type": "qcode", "data": name}}}]})
            time.sleep(0.1)


if __name__ == "__main__":
    sys.exit(L.on_music("miniplayer", U.make_songs, 5, act,
                        "Music's mini player and the Deskbar's buttons",
                        "wm deskbar:--bar top,music"))

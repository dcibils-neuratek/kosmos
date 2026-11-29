#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Astra's desktop folder: its arrangement, and the Drive opened from it.

Astra, with nothing on its Startup page:

  - the desktop in its own arrangement, the Drive and the Trash at the left
    edge;
  - the Drive, double-clicked on the desktop, opens a Tracker window.

This was the Astra half of `run_spatial.py`, which held Pewter's desktop
and its spatial folders beside it until Pewter was removed on 29 November
2026 (`docs/pewter.md`).

The control is the double click: a desktop that took one press for an open,
or none, opens no window here or opens one too early in `run_tracker.py`.

Usage: run_deskdrive.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

CHECKS = 4

DESK = r"tracker: the desktop (\d+)x(\d+), (?:.*?)Trash at (\d+),(\d+)"
DRIVE = r"tracker: the desktop (\d+)x(\d+), (?:.*?)Drive at (\d+),(\d+)"
WINDOW = r"wm: window %s at (-?\d+),(-?\d+) (\d+)x(\d+)"

CELL_W = 112          # a desktop icon's cell, `CELL_W` in tracker.lua


def line(guest, pattern, mark, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        guest._read_available()
        # Only whole lines: one still arriving can match short
        # (testing.md 18.939).
        text = guest.seen[mark:]
        m = re.search(pattern, text[:text.rfind("\n") + 1])
        if m:
            return m
        time.sleep(0.2)
    return None


def boot(timeout=150):
    image = "build/x86_64/kosmos.elf" if len(sys.argv) < 2 else sys.argv[1]
    guest = R.Guest(image, timeout)
    guest.wait_for_line("kosmos> ", "the prompt")
    mark = len(guest.seen)
    guest.type('print("STARTUP", fs.write("/Home/Preferences/startup", { items = { } }))')
    guest.wait_for_line("STARTUP", "the Startup setting", mark)
    guest.type("wm")
    return guest


def double_click(guest, x, y, sw, sh):
    guest.mouse_to(*R._to_tablet(x, y, sw, sh))
    time.sleep(0.4)
    for _ in range(2):
        guest.mouse_button(True)
        time.sleep(0.05)
        guest.mouse_button(False)
        time.sleep(0.08)
    time.sleep(0.2)


def nums(m, n=4):
    return tuple(int(m.group(k)) for k in range(1, n + 1))


def last(guest, pattern):
    """The last line of a kind: the desktop says its size again whenever a
    strip above it changes it."""
    guest._read_available()
    found = list(re.finditer(pattern, guest.seen))
    return found[-1] if found else None


def astra(fails):
    guest = boot()
    try:
        line(guest, r"wm: desktop Astra loaded", 0, 150)
        screen = line(guest, r"wm: the window server answers, the screen (\d+)x(\d+)", 0, 5)
        line(guest, DESK, 0, 30)
        time.sleep(3)
        trash, drive = last(guest, DESK), last(guest, DRIVE)

        if not (screen and trash and drive):
            fails.append("Astra's desktop never said where its Trash and Drive are")
            return guest.seen

        _, dh, tx, ty = nums(trash)
        _, _, vx, vy = nums(drive)
        ox, oy = 0, int(screen.group(2)) - dh

        if not (vx <= 4 and tx <= 4):
            fails.append("Astra's desktop is not in its own arrangement: Drive at %d,%d, "
                         "Trash at %d,%d" % (vx, vy, tx, ty))

        mark = len(guest.seen)
        double_click(guest, ox + vx + CELL_W // 2, oy + vy + 30, *nums(screen, 2))
        win = line(guest, WINDOW % "Tracker", mark, 30)
        guest._read_available()

        if not win:
            fails.append("the Drive, double-clicked, did not open a Tracker window")

        return guest.seen
    finally:
        guest.close()


def main():
    fails = []

    try:
        seen = astra(fails)
    except Exception as e:                        # noqa: BLE001
        fails.append("astra: %s" % e)
        seen = ""

    if seen and " died: " in seen:
        fails.append("something died: %s" % seen[seen.find(" died: ") - 80:][:300])

    if fails:
        print("FAIL: %d of %d checks on Astra's desktop folder:" % (len(fails), CHECKS))
        for f in fails:
            print("  " + f)
        for l in (seen or "").splitlines():
            if re.search(r"tracker:|wm: (window|desktop)|died", l):
                print("  | " + l.strip()[:200])
        return 1

    print("PASS: %d checks on Astra's desktop folder (the Drive and the Trash at the left "
          "edge, the Drive opened by a double click in a Tracker window)" % CHECKS)
    return 0


if __name__ == "__main__":
    sys.exit(main())

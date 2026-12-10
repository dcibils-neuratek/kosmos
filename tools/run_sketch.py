#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Sketch draws (`docs/photoedit.md`, decision 12 changed).

Sketch is opened with `wm sketch`, and the pointer is dragged across its
canvas through QEMU's tablet, as a person's hand would: the board, the
window manager, the window's events. The screen is read before and after.
A stroke 340 pixels long in black, five pixels thick, has to be on the
screen after the drag on a row where there was none before.

Control, `--no-press`: the same pointer path with the button up must leave
no stroke, so the check fails.

Usage: run_sketch.py IMAGE [--no-press]
"""

import re
import sys
import time

sys.path.insert(0, __import__("os").path.dirname(__import__("os").path.abspath(__file__)))

import run_screenshot as R                                  # noqa: E402

PALETTE_W = 96                  # sketch.lua's PAL_W
LENGTH = 340


def dark_runs(at, x0, x1, y0, y1):
    """The row in y0..y1 with the most dark pixels between x0 and x1, and how many."""
    best = (y0, 0)
    for y in range(y0, y1):
        n = sum(1 for x in range(x0, x1) if max(at(x, y)) < 60)
        if n > best[1]:
            best = (y, n)
    return best


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    press = "--no-press" not in sys.argv
    guest = R.Guest(image, 240)

    try:
        guest.wait_for("kosmos> ", "the prompt")
        start = len(guest.seen)
        guest.type("wm sketch")
        end = time.monotonic() + 90
        rx = re.compile(r"^wm: window Sketch at (\d+),(\d+) (\d+)x(\d+)", re.M)
        m = None
        while time.monotonic() < end and not m:
            guest._read_available()
            m = rx.search(guest.seen, start)
            time.sleep(0.2)
        if not m:
            raise R.Failure("Sketch's window never opened:\n" + guest.seen[-1200:])
        wx, wy, ww, wh = (int(g) for g in m.groups())
        time.sleep(2)

        width, height, at = R.pixel_reader(guest.screendump())

        # Across the canvas, a third of the way down the window.
        x0, x1 = wx + PALETTE_W + 40, wx + PALETTE_W + 40 + LENGTH
        y = wy + wh // 3
        before = dark_runs(at, x0, x1, y - 30, y + 30)

        def to(x, yy):
            guest.mouse_to(*R._to_tablet(x, yy, width, height))

        to(x0, y)
        time.sleep(0.4)
        if press:
            guest.mouse_button(True)
            time.sleep(0.3)
        for k in range(1, 11):
            to(x0 + LENGTH * k // 10, y)
            time.sleep(0.15)
        if press:
            guest.mouse_button(False)
        time.sleep(1.5)

        _, _, at = R.pixel_reader(guest.screendump())
        after = dark_runs(at, x0, x1, y - 30, y + 30)
    finally:
        guest.close()

    fails = []
    if before[1] > 40:
        fails.append("the canvas was not blank where the stroke goes: %d dark pixels on row %d"
                     % (before[1], before[0]))
    if after[1] < LENGTH * 3 // 4:
        fails.append("a drag across the canvas drew no stroke: at most %d dark pixels on a row, "
                     "%d wanted (row %d, window at %d,%d %dx%d)"
                     % (after[1], LENGTH * 3 // 4, after[0], wx, wy, ww, wh))

    if fails:
        for f in fails:
            print("sketch: FAIL: " + f)
        print("FAIL: %d of 2 checks on Sketch" % len(fails))
        return 1

    print("PASS: 2 checks on Sketch: a blank canvas, and a drag through the tablet drew a "
          "stroke %d pixels long on it" % after[1])
    return 0


if __name__ == "__main__":
    sys.exit(main())

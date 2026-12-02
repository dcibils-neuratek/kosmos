#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Tracker's rows opened by a double click, and only by one.

Diego, on the M700, 11 October 2026: "if i double click to open a folder,
and in the next instant, i single click one of its inner folders or files it
counts it as a double click opening the folder or file". A row opened on any
click on the row already chosen, however long after, and a folder just
opened has one chosen. A desktop, `/Home/Outer` holding `Inner` holding
`Deep`, Tracker opened on Outer, and the pointer:

  - a double click on Inner opens it;
  - one click on Deep straight after only chooses it;
  - a second click more than the double-click span later does not open it;
  - a double click on Deep opens it.

And its sidebar scrolls (Diego, on the M700 at 3440x1440, 1 December
2026: "scrolling on tracker sidebar does not work"). The kit's sidebar had
no scroll at all, so rows past its foot could not be reached. The window
made 260 tall, too short for the places, and:

  - the sidebar's rows taller than it, the Trash's row below its foot;
  - a notch of the wheel down over it scrolls it;
  - turned on, the Trash's row comes into view;
  - a press there chooses the Trash - the row under the pointer, not the
    one that was there before the scroll;
  - a notch up scrolls it back;
  - the window made tall again holds the scroll inside it: back to 0.

Tracker says where its sidebar is and how far it has scrolled
(`tracker: sidebar at ...`); with the kit as it was, the wheel moves
nothing and the Trash stays below the foot, so the second and third fail.

Usage: run_tracker.py IMAGE
"""

import os
import random
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

CHECKS = 10

SHORT, TALL = 260, 520                      # the window's heights, the second its own
TRASH = "/Home/Desktop/Trash"               # `files.TRASH`, the last of the places
SIDEBAR = (r"tracker: sidebar at (\d+),(\d+), (\d+)x(\d+), scrolled (\d+) of (-?\d+), "
           r"Trash at (-?\d+), chosen (\S+)")

MAKE = ('local files = use("/Kosmos/Libraries/files.lua")\n'
        'print("MADE", files.make_folder("/Home/Outer"), files.make_folder("/Home/Outer/Inner"),\n'
        '      files.make_folder("/Home/Outer/Inner/Deep"))\n'
        'local r = fs.send("/Running/wm", { type = "launch", program = "tracker", args = "/Home/Outer" })\n'
        'print("LAUNCH " .. tostring(r and r.ok))\n')

# Tracker's window - not the desktop, which is Tracker too - made `args`
# ("W H") in size by the window manager.
RESIZE = ('local wmproto = use("/Kosmos/Libraries/wmproto.lua")\n'
          'local w, h = args:match("^(%d+) (%d+)$")\n'
          'for _, win in ipairs((wmproto.windows() or {}).windows or {}) do\n'
          '  if win.title == "Tracker" and not win.backdrop then\n'
          '    local r, why = fs.send("/Running/wm", { type = "resize", window = win.handle,\n'
          '                                            w = tonumber(w), h = tonumber(h) })\n'
          '    print("RESIZE " .. tostring(r and r.ok) .. " " .. tostring(why or (r and r.error)))\n'
          '  end\n'
          'end\n')


def sidebar_wheel(guest, session, line, press, mark, fails):
    """The sidebar of a window too short for its rows, turned by the wheel."""

    def said(since, seconds=10):
        """The last of Tracker's sidebar lines since `since`, as numbers."""
        line(SIDEBAR, since, seconds)
        text = guest.seen[since:]
        found = list(re.finditer(SIDEBAR, text[:text.rfind("\n") + 1]))
        if not found:
            return None
        g = found[-1].groups()
        return {"x": int(g[0]), "y": int(g[1]), "w": int(g[2]), "h": int(g[3]),
                "scroll": int(g[4]), "total": int(g[5]), "trash": int(g[6]), "chosen": g[7]}

    def in_view(s):
        return s["y"] <= s["trash"] < s["y"] + s["h"]

    width, height, _ = R.parse_ppm(guest.screendump())

    def notch(s, button):
        guest.mouse_to(*R._to_tablet(s["x"] + s["w"] // 2, s["y"] + s["h"] // 2, width, height))
        time.sleep(0.1)
        guest.mouse_button(True, button)
        time.sleep(0.05)
        guest.mouse_button(False, button)

    if not said(mark, 5):
        fails.append("Tracker never said where its sidebar is")
        return

    # Too short for its rows: the Trash below the sidebar's foot.
    since = len(guest.seen)
    out = session.run("/Temporary/resize.lua 1060 %d" % SHORT).decode(errors="replace")
    short = said(since)
    if not short or "RESIZE true" not in out:
        fails.append("the window was not made %d tall: %r" % (SHORT, out.strip()[-120:]))
        return
    # (`of -1` is a sidebar that cannot say how tall its rows are - the
    # kit before it scrolled - and the Trash out of view says it for it.)
    fits = 0 <= short["total"] <= short["h"]
    if fits or in_view(short):
        fails.append("in a window %d tall the sidebar still fits, or the Trash is in view: %r"
                     % (SHORT, short))
        return

    # A notch down over it: it scrolls.
    since = len(guest.seen)
    notch(short, "wheel-down")
    now = said(since, 5)
    if not now or now["scroll"] <= 0:
        fails.append("a notch of the wheel down over the sidebar did not scroll it: %r" % (now,))
        return

    # Turned on until the Trash is in view - a few notches at the most.
    for _ in range(6):
        if in_view(now):
            break
        since = len(guest.seen)
        notch(now, "wheel-down")
        now = said(since, 5) or now
    if not in_view(now):
        fails.append("the wheel never brought the Trash's row into view: %r" % (now,))
        return

    # A press on it: the row under the pointer is the one chosen.
    press(now["x"] + 60, now["trash"])
    time.sleep(1.5)

    # A notch up: back towards the top, and the Trash still the chosen row.
    since = len(guest.seen)
    was = now["scroll"]
    notch(now, "wheel-up")
    up = said(since, 5)
    if not up or up["chosen"] != TRASH:
        fails.append("a press on the Trash's row, scrolled into view, did not choose it: %r" % (up,))
    if not up or up["scroll"] >= was:
        fails.append("a notch of the wheel up did not scroll the sidebar back: %r" % (up,))
        return

    # Scrolled down again, and the window made tall: held back to the top.
    since = len(guest.seen)
    notch(up, "wheel-down")
    said(since, 5)
    since = len(guest.seen)
    session.run("/Temporary/resize.lua 1060 %d" % TALL)
    tall = said(since)
    if not tall or tall["h"] <= short["h"] or tall["scroll"] != max(0, tall["total"] - tall["h"]):
        fails.append("the window made %d tall did not hold the sidebar's scroll inside it: %r"
                     % (TALL, tall))


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)
    fails = []

    def line(pattern, mark, seconds=15):
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            # Only whole lines: one still arriving can match short
            # (testing.md 18.939).
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.1)
        return None

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(MAKE.encode(), "/Temporary/make.lua")
        session.put(RESIZE.encode(), "/Temporary/resize.lua")
        time.sleep(2)
        mark = len(guest.seen)
        session.run("/Temporary/make.lua")
        outer = line(r"tracker: rows of /Home/Outer at (\d+),(\d+), (\d+) apart", mark, 30)
        if not outer:
            raise RuntimeError("Tracker never showed /Home/Outer")
        time.sleep(1.5)
        width, height, _ = R.parse_ppm(guest.screendump())

        def press(x, y):
            guest.mouse_to(*R._to_tablet(x, y, width, height))
            time.sleep(0.05)
            guest.mouse_button(True)
            time.sleep(0.05)
            guest.mouse_button(False)

        def double(x, y):
            press(x, y)
            time.sleep(0.12)
            press(x, y)

        x, y = int(outer.group(1)), int(outer.group(2))
        sidebar_from = mark

        # A double click on Inner: it opens.
        mark = len(guest.seen)
        double(x, y)
        inner = line(r"tracker: rows of /Home/Outer/Inner at (\d+),(\d+)", mark)
        if not inner:
            fails.append("a double click on Inner did not open it")
            raise RuntimeError("nothing to go on with")
        x, y = int(inner.group(1)), int(inner.group(2))

        # One click on Deep at once: chosen, not opened.
        mark = len(guest.seen)
        press(x, y)
        said = line(r"tracker: (click|double click) on row 1", mark)
        time.sleep(2)
        guest._read_available()
        if not said or said.group(1) != "click" or "/Home/Outer/Inner/Deep" in guest.seen[mark:]:
            fails.append("one click in a folder just opened opened its row: %r"
                         % (said and said.group(0)))

        # Another, well past the span: still not a double click.
        mark = len(guest.seen)
        press(x, y)
        time.sleep(2)
        guest._read_available()
        if "/Home/Outer/Inner/Deep" in guest.seen[mark:]:
            fails.append("two clicks two seconds apart opened the row")

        # And a double click on Deep: it opens.
        time.sleep(1.2)
        mark = len(guest.seen)
        double(x, y)
        if not line(r"tracker: rows of /Home/Outer/Inner/Deep at", mark):
            fails.append("a double click on Deep did not open it")
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the machine stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))

    # The sidebar's wheel, on the same Tracker - only if it came up at all.
    try:
        if "tracker: rows of /Home/Outer at" in guest.seen:
            sidebar_wheel(guest, session, line, press, sidebar_from, fails)
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the sidebar's checks stopped: %s: %s"
                     % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    if fails:
        print("FAIL: %d of %d checks on Tracker's double click and its sidebar's wheel:" % (len(fails), CHECKS))
        for f in fails:
            print("  " + f)
        for l in seen.splitlines():
            if (l.startswith("tracker: rows") or l.startswith("tracker: sidebar at")
                    or "click on row" in l or l.startswith("RESIZE")):
                print("  | " + l.strip()[:160])
        return 1

    print("PASS: %d checks on Tracker's double click (Inner opened by one; one click in it "
          "straight after only choosing Deep; two clicks two seconds apart not opening it; "
          "a double click on Deep opening it; the sidebar of a window too short for it "
          "scrolled by the wheel down to the Trash, the Trash chosen by a press there, "
          "scrolled back up, and held at the top when the window was made tall again)" % CHECKS)
    return 0


if __name__ == "__main__":
    sys.exit(main())

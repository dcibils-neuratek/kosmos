#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Screenshot S4 (`docs/screenshot.md`): the capture bar and its keys.

QEMU x86-64. Super+Shift+5 opens the bar; Screen chosen in it is still
chosen when Super+Shift+S opens it again; Return takes the screen, and the
bar is in no part of the picture. `screenshot --timer 3` counts for at
least three seconds by the counter, and the count is not in the picture.
Super+Shift+4 opens the region chooser. Record Screen and Return start
`record-screen`, and Super+Shift+5 stops it and keeps the film.

Controls, in the same run: a screendump with the bar open differs from
the picture where the bar is, and one during the count differs where the
count is.

Usage: run_capture_bar.py IMAGE
"""

import os
import random
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_paint as P                                       # noqa: E402
import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import run_lock as K                                        # noqa: E402
from run_screenshot_app import read_png                     # noqa: E402

SAVED = re.compile(r"screenshot: (/Home/\w+/\S+), (\d+)x(\d+), \d+ bytes")
OPEN = re.compile(r"capture: open at (\d+),(\d+) (\d+)x(\d+), (\w+)")
AT = re.compile(r"capture: at Region (\d+),(\d+), Window \d+,\d+, Screen (\d+),(\d+), "
                r"Record (\d+),(\d+), Capture (\d+),(\d+)")


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    if R.machine(image) != "x86_64":
        print("FAIL: run_capture_bar.py runs on x86-64 only for now")
        return 1

    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)

    def wait(pattern, since, what, seconds=40):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            guest._read_available()
            m = pattern.search(guest.seen[since:])
            if m:
                return m
            time.sleep(0.05)
        raise R.Failure("the guest never said %s within %ds" % (what, seconds))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        s = S.connect(telnet)
        s.run("rendering 0")
        time.sleep(1.0)
        width, height, _ = R.pixel_reader(guest.screendump())

        def to(x, y):
            guest.mouse_to(*R._to_tablet(x, y, width, height))
            time.sleep(0.15)

        def press(x, y):
            to(x, y)
            guest.mouse_button(True)
            time.sleep(0.12)
            guest.mouse_button(False)
            time.sleep(0.3)

        def bar(*keys):
            mark = len(guest.seen)
            K.chord(guest, *keys)
            o = wait(OPEN, mark, "the bar open")
            return mark, o, wait(AT, mark, "the bar's controls")

        to(40, height - 200)

        # Super+Shift+5 opens it; Screen is chosen, and kept.
        mark, o, at = bar("meta_l", "shift", "5")
        press(int(at.group(3)), int(at.group(4)))
        wait(re.compile(r"capture: mode screen"), mark, "Screen chosen")
        guest.sendkey("esc")
        time.sleep(0.8)
        to(40, height - 200)
        time.sleep(0.5)

        # Super+Shift+S opens it again on Screen; Return takes the screen.
        _, _, before = R.pixel_reader(guest.screendump())
        mark, o, at = bar("meta_l", "shift", "s")
        check(o.group(5) == "screen", "the bar opened again on %s, not the Screen chosen" % o.group(5))
        bx, by, bw, bh = (int(o.group(i)) for i in range(1, 5))
        time.sleep(0.5)
        dump = guest.screendump()
        os.makedirs("build/capture-bar", exist_ok=True)
        with open("build/capture-bar/bar.ppm", "wb") as f:
            f.write(dump)
        _, _, opened = R.pixel_reader(dump)
        guest.sendkey("ret")
        m = wait(SAVED, mark, "the screen saved")
        pw, ph, pic = read_png(s.get(m.group(1)))
        check((pw, ph) == (width, height), "the bar's Screen saved %dx%d" % (pw, ph))
        inside = [(x, y) for y in range(by - 4, by + bh + 4, 2) for x in range(bx - 4, bx + bw + 4, 3)]
        n = sum(1 for x, y in inside if pic(x, y) != before(x, y))
        seen = sum(1 for x, y in inside if opened(x, y) != before(x, y))
        said["bar_differ"], said["bar_seen"] = n, seen
        check(n <= 4, "the picture differs from the screen before the bar, where the bar was, at %d points" % n)
        check(seen > 200, "the bar open does not differ from the screen without it (%d points)" % seen)

        # The timer: at least three seconds by the counter, and the count
        # not in the picture.
        cx, cy = width // 2, height // 2
        _, _, before = R.pixel_reader(guest.screendump())
        mark = len(guest.seen)
        s.put(P.LAUNCH.format(program="screenshot", args="--timer 3").encode(), "/Temporary/shot.lua")
        s.run("/Temporary/shot.lua")
        wait(re.compile(r"screenshot: counting 3"), mark, "the count begun")
        time.sleep(1.0)
        _, _, counting = R.pixel_reader(guest.screendump())
        m = wait(SAVED, mark, "the timed picture saved")
        stages = wait(re.compile(r"screenshot: (counted ([\d.]+) ms[^\n]*)"), mark, "the stages")
        said["timer_ms"] = float(stages.group(2))
        check(float(stages.group(2)) >= 3000, "the count took %s ms, under three seconds" % stages.group(2))
        _, _, pic = read_png(s.get(m.group(1)))
        middle = [(x, y) for y in range(cy - 70, cy + 70, 4) for x in range(cx - 70, cx + 70, 4)]
        n = sum(1 for x, y in middle if pic(x, y) != before(x, y))
        seen = sum(1 for x, y in middle if counting(x, y) != before(x, y))
        said["count_differ"], said["count_seen"] = n, seen
        check(n <= 4, "the timed picture differs where the count was at %d points" % n)
        check(seen > 100, "the count does not show on the screen (%d points)" % seen)

        # Super+Shift+4: the region chooser.
        mark = len(guest.seen)
        K.chord(guest, "meta_l", "shift", "4")
        wait(re.compile(r"wm: chooser shown, region"), mark, "Super+Shift+4's chooser")
        guest.sendkey("esc")
        wait(re.compile(r"screenshot: nothing taken"), mark, "the chooser put away")

        # Record Screen, then Super+Shift+5 stops it.
        mark, o, at = bar("meta_l", "shift", "5")
        press(int(at.group(5)), int(at.group(6)))
        wait(re.compile(r"capture: mode record"), mark, "Record Screen chosen")
        guest.sendkey("ret")
        wait(re.compile(r"record-screen: recording \d+x\d+"), mark, "the recording begun", 60)
        time.sleep(2.0)
        mark = len(guest.seen)
        K.chord(guest, "meta_l", "shift", "5")
        wait(re.compile(r"capture: the recording stopped"), mark, "the keys stopping it")
        film = wait(re.compile(r"record-screen: (/Home/Captures/\S+\.mp4), (\d+) frames"), mark,
                    "the film kept", 60)
        said["frames"] = int(film.group(2))
        check(int(film.group(2)) > 0, "the film has no frames")
    except R.Failure as e:
        fails.append(str(e))
    finally:
        guest.close()

    print("capture-bar: %r" % said)
    if fails:
        for f in fails:
            print("FAIL: capture-bar - " + f)
        return 1

    print("PASS: capture-bar - Super+Shift+5 and S open the bar, Screen chosen is kept, Return "
          "takes the screen without the bar, a three-second timer counted by the counter and "
          "left out of the picture, Super+Shift+4 opens the region chooser, and Record Screen "
          "stopped by Super+Shift+5 keeps a film")
    return 0


if __name__ == "__main__":
    sys.exit(main())

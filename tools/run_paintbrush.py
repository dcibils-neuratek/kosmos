#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos Paint's brush and eraser, P7b (`docs/photoedit.md`).

`run_paint.py`'s disk and base picture, opened at 100%. B chooses the
brush, and a drag through the tablet across the canvas paints with the
default brush: Ink, 24 pixels, full opacity. The stroke's middle row is
held to Ink and a row well below it to the base, untouched. Ctrl+Z gives
the row back as the base, Ctrl+Y paints it again, and E with a
second drag takes the picture away from a row, so the checkerboard shows.

**Control**, `--no-tool`: the drags are made with the Move tool, which
only pans, so the stroke check must fail.

Usage: run_paintbrush.py IMAGE [APPS] [--no-tool]
"""

import os
import random
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_paint as P                                       # noqa: E402
import scratch                                              # noqa: E402

INK = (0x1b, 0x23, 0x30)
ROW, ERASE_ROW, CLEAN_ROW = 100, 220, 300
X0, X1 = 80, 400


def near(a, b, by):
    return all(abs(p - q) <= by for p, q in zip(a, b))


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = "--no-tool" in sys.argv
    disk = os.path.join(scratch.directory("paintbrush"), "disk.img")
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    if not P.make_disk(image, disk):
        return 1

    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                                  # noqa: E402
    import run_servers as S                                     # noqa: E402

    if R.machine(image) != "x86_64":
        print("FAIL: run_paintbrush.py runs on x86-64 only for now")
        return 1

    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)

    def wait(text, since, what, seconds=30):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()
            if text in guest.seen[since:]:
                return
            time.sleep(0.05)

        raise R.Failure("the guest never said %s within %ds" % (what, seconds))

    def row(at, cx, cy, y):
        return [tuple(at(cx + x, cy + y)) for x in range(X0 + 30, X1 - 30)]

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.run("mkdir " + P.DIR)
        session.put(P.base_png(), P.DIR + "/base.png")

        mark = len(guest.seen)
        session.put(P.LAUNCH.format(program=P.PROGRAM, args=P.DIR + "/base.png").encode(),
                    "/Temporary/paintlaunch.lua")
        session.run("/Temporary/paintlaunch.lua")
        wait("paint: opened %s/base.png" % P.DIR, mark, "the picture opened", 60)
        time.sleep(1.5)
        m = P.AT.findall(guest.seen[mark:])[-1]
        cx, cy, w, h, level, pct = (int(v) for v in m)
        check(level == 0 and pct == 100, "the canvas is at level %d, %d%%, not 100%%" % (level, pct))
        said["canvas"] = (cx, cy, w, h)

        width, height, _ = R.pixel_reader(guest.screendump())

        def drag(y):
            def to(x):
                guest.mouse_to(*R._to_tablet(cx + x, cy + y, width, height))

            to(X0)
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            for k in range(1, 11):
                to(X0 + (X1 - X0) * k // 10)
                time.sleep(0.12)
            guest.mouse_button(False)

        def key(k, what):
            m = len(guest.seen)
            guest.sendkey(k)
            wait(what, m, repr(what))

        if not control:
            key("b", "paint: tool brush")
        m2 = len(guest.seen)
        drag(ROW)
        if not control:
            wait("paint: brush stroke on layer", m2, "the stroke ended")
        time.sleep(1.0)

        _, _, at = R.pixel_reader(guest.screendump())
        painted = row(at, cx, cy, ROW)
        inked = sum(1 for p in painted if near(p, INK, 3))
        said["inked"] = inked
        check(inked >= len(painted) * 9 // 10,
              "the stroke's row is Ink in %d of %d pixels" % (inked, len(painted)))
        clean = row(at, cx, cy, CLEAN_ROW)
        check(all(near(p, P.base_at(X0 + 30 + i, CLEAN_ROW), 2) for i, p in enumerate(clean)),
              "a row the stroke did not reach changed")

        if not control:
            key("ctrl-z", "paint: undid Brush")
            time.sleep(1.0)
            _, _, at = R.pixel_reader(guest.screendump())
            back = row(at, cx, cy, ROW)
            check(all(near(p, P.base_at(X0 + 30 + i, ROW), 2) for i, p in enumerate(back)),
                  "undo did not give the stroke's row back as the base")

            key("ctrl-y", "paint: redid Brush")
            time.sleep(1.0)
            _, _, at = R.pixel_reader(guest.screendump())
            again = row(at, cx, cy, ROW)
            check(sum(1 for p in again if near(p, INK, 3)) == inked, "redo did not paint the stroke again")

            key("e", "paint: tool eraser")
            m3 = len(guest.seen)
            drag(ERASE_ROW)
            wait("paint: eraser stroke on layer", m3, "the eraser's stroke ended")
            time.sleep(1.0)
            _, _, at = R.pixel_reader(guest.screendump())
            erased = row(at, cx, cy, ERASE_ROW)
            gone = sum(1 for i, p in enumerate(erased)
                       if not near(p, P.base_at(X0 + 30 + i, ERASE_ROW), 12))
            said["erased"] = gone
            check(gone >= len(erased) * 9 // 10,
                  "the eraser left the picture in %d of %d pixels" % (len(erased) - gone, len(erased)))
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    print("paintbrush: %r" % said)

    if control:
        if fails:
            print("paintbrush: control --no-tool failed as it must: %s" % fails[0])
            return 0
        print("paintbrush: control --no-tool passed, and a control must fail")
        return 1

    if fails:
        for f in fails:
            print("FAIL: " + f)
        print("--- paint's lines ---")
        print("\n".join(l for l in seen.splitlines() if "paint" in l)[-3000:])
        return 1

    print("PASS: paintbrush - a brush stroke painted in Ink, undone and redone, and the eraser "
          "taking the picture away")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Screenshot, S1 (`docs/screenshot.md`): the pointer in the picture or not.

QEMU, with the desktop drawn the plain way (`rendering 0`), so the window
manager draws the arrow into the frame. The pointer is parked in the middle
of the screen and `screenshot` is started: the picture's pixels round the
arrow equal a screendump taken after the pointer is moved away. With
`--pointer` they differ there. Each run prints its stages' times.

Control, `--arrow-in`: the first picture is taken with `--pointer` too, so
the comparison with the pointer away must fail.

Usage: run_screenshot_app.py IMAGE [--arrow-in]
"""

import os
import re
import struct
import sys
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch  # noqa: E402
import run_paint as P                                       # noqa: E402

PROGRAM = "screenshot"
SAVED = re.compile(r"screenshot: (/Home/Captures/\S+), (\d+)x(\d+), \d+ bytes")
STAGES = re.compile(r"screenshot: (started [^\n]*)")
BOX = 24                                    # the arrow's square, round its tip


def read_png(data):
    """An 8-bit RGB or RGBA PNG as (width, height, at(x, y) -> (r, g, b))."""
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    at, idat, width = 8, b"", 0
    while at < len(data):
        n, kind = struct.unpack(">I4s", data[at:at + 8])
        body = data[at + 8:at + 8 + n]
        if kind == b"IHDR":
            width, height, depth, colour = struct.unpack(">IIBB", body[:10])
            assert depth == 8 and colour in (2, 6), "an 8-bit RGB PNG is expected"
            bpp = 3 if colour == 2 else 4
        elif kind == b"IDAT":
            idat += body
        at += 12 + n
    raw, stride = zlib.decompress(idat), width * bpp
    rows, prev = [], bytearray(stride)
    for y in range(height):
        f, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b, c = prev[i], prev[i - bpp] if i >= bpp else 0
            if f == 1:
                line[i] = (line[i] + a) & 255
            elif f == 2:
                line[i] = (line[i] + b) & 255
            elif f == 3:
                line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(bytes(line))
        prev = line

    def pixel(x, y):
        o = x * bpp
        return tuple(rows[y][o:o + 3])

    pixel.alpha = lambda x, y: rows[y][x * bpp + 3] if bpp == 4 else 255
    return width, height, pixel


def clear_of_others(seen, w, h, pointer):
    """A place inside Tracker's window where `w` by `h` is under no other
    window that opens at login, nor under the pointer, from the places the
    window manager printed."""
    at = {}
    for m in re.finditer(r"wm: window (Tracker|Log|System Monitor) at (\d+),(\d+) (\d+)x(\d+), its header", seen):
        at[m.group(1)] = tuple(int(m.group(i)) for i in range(2, 6))
    if "Tracker" not in at:
        raise R.Failure("the guest never said where Tracker's window is")
    tx, ty, tw, th = at.pop("Tracker")
    at["the pointer"] = (pointer[0] - 4, pointer[1] - 4, 40, 40)
    for y in range(ty + 50, ty + th - h - 10, 4):
        for x in range(tx + 10, tx + tw - w - 10, 4):
            if all(x + w <= ox or ox + ow <= x or y + h <= oy or oy + oh <= y for ox, oy, ow, oh in at.values()):
                return x, y
    raise R.Failure("no %dx%d of Tracker is clear of %r" % (w, h, at))


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = "--arrow-in" in sys.argv
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    import run_screenshot as R                                  # noqa: E402
    import run_servers as S                                     # noqa: E402

    if R.machine(image) != "x86_64":
        print("FAIL: run_screenshot_app.py runs on x86-64 only for now")
        return 1

    telnet, web = scratch.port(), scratch.port()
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

    def shoot(session, args):
        mark = len(guest.seen)
        session.put(P.LAUNCH.format(program=PROGRAM, args=args).encode(), "/Temporary/shot.lua")
        session.run("/Temporary/shot.lua")
        m = wait(SAVED, mark, "the picture saved")
        said.setdefault("stages", []).append(wait(STAGES, mark, "the stages").group(1))
        return read_png(session.get(m.group(1)))

    def same_box(at_a, at_b, cx, cy):
        return all(at_a(x, y) == at_b(x, y)
                   for y in range(cy - 2, cy + BOX) for x in range(cx - 2, cx + BOX))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        s = S.connect(telnet)
        s.run("rendering 0")
        time.sleep(1.0)

        width, height, _ = R.pixel_reader(guest.screendump())
        cx, cy = width // 2, height // 2 + 40
        guest.mouse_to(*R._to_tablet(cx, cy, width, height))
        time.sleep(0.8)
        _, _, with_arrow = R.pixel_reader(guest.screendump())

        w1, h1, plain = shoot(s, "--pointer" if control else "")
        _, _, pointed = shoot(s, "--pointer")

        guest.mouse_to(*R._to_tablet(40, height - 200, width, height))
        time.sleep(0.8)
        _, _, away = R.pixel_reader(guest.screendump())

        check((w1, h1) == (width, height), "the picture is %dx%d, not %dx%d" % (w1, h1, width, height))
        check(not same_box(with_arrow, away, cx, cy),
              "the screen shows no arrow at %d,%d, so nothing here can see one" % (cx, cy))
        check(same_box(plain, away, cx, cy),
              "the picture taken without the pointer has the arrow at %d,%d" % (cx, cy))
        check(not same_box(pointed, away, cx, cy),
              "the picture taken with --pointer has no arrow at %d,%d" % (cx, cy))

        # S2: a region in numbers, then one dragged, then a window, then Escape.
        def crop_equal(at_pic, at_screen, x0, y0, w, h, step=3, skip=()):
            return sum(1 for y in range(0, h, step) for x in range(0, w, step)
                       if at_pic(x, y) != at_screen(x0 + x, y0 + y)
                       and not any(abs(x - hx) <= 4 and abs(y - hy) <= 4 for hx, hy in skip))

        # Inside Tracker, which stays still: Log scrolls as the capture is
        # launched and System Monitor redraws, so a region over either can
        # differ from the screen a moment before. The three open in any order,
        # so the region is found from where each of them is.
        gx0, gy0 = clear_of_others(guest.seen, 640, 400, (40, height - 200))
        _, _, before = R.pixel_reader(guest.screendump())
        rw, rh, given = shoot(s, "region %d %d 640 400" % (gx0, gy0))
        check((rw, rh) == (640, 400), "region %d %d 640 400 saved %dx%d" % (gx0, gy0, rw, rh))
        if (rw, rh) == (640, 400):
            n = crop_equal(given, before, gx0, gy0, rw, rh)
            said["given_differ"] = n
            where = [(gx0 + x, gy0 + y) for y in range(0, rh, 3) for x in range(0, rw, 3)
                     if given(x, y) != before(gx0 + x, gy0 + y)][:8]
            check(n == 0, "the given region differs from the screen there at %d points, the first %r" % (n, where))

        def start(args):
            mark = len(guest.seen)
            s.put(P.LAUNCH.format(program=PROGRAM, args=args).encode(), "/Temporary/shot.lua")
            s.run("/Temporary/shot.lua")
            wait(re.compile(r"wm: chooser shown"), mark, "the chooser shown")
            return mark

        def to(x, y):
            guest.mouse_to(*R._to_tablet(x, y, width, height))
            time.sleep(0.15)

        mark = start("region")
        to(300, 200)
        guest.mouse_button(True)
        to(600, 400)
        to(940, 560)
        guest.mouse_button(False)
        got = wait(re.compile(r"wm: chooser region (\d+),(\d+) 640x360"), mark, "the region dragged, 640x360")
        gx, gy = int(got.group(1)), int(got.group(2))
        to(40, height - 200)
        time.sleep(0.5)
        dump = guest.screendump()
        os.makedirs("build/screenshot-app", exist_ok=True)
        open("build/screenshot-app/chooser.ppm", "wb").write(dump)
        _, _, choosing = R.pixel_reader(dump)
        # The crosshair at the pointer: a dark line nine pixels long down
        # its upper arm, which no arrow has.
        px, py = 40, height - 200
        cross = any(all(choosing(x, y) == (17, 17, 17) for y in range(yy - 11, yy - 2))
                    for x in range(px - 3, px + 4) for yy in range(py - 3, py + 4))
        check(cross, "no crosshair at the pointer while a region is chosen")
        guest.sendkey("right")
        wait(re.compile(r"wm: chooser region %d,%d 640x360" % (gx + 1, gy)), mark, "the region moved by a pixel")
        guest.sendkey("left")
        wait(re.compile(r"wm: chooser region %d,%d 640x360\s*\n[^\n]*\n?[^\n]*%d,%d" % (gx + 1, gy, gx, gy)),
             mark, "the region moved back")
        guest.sendkey("ret")
        m = wait(SAVED, mark, "the dragged region saved")
        dw, dh, dragged = read_png(s.get(m.group(1)))
        check((dw, dh) == (640, 360), "the dragged region saved %dx%d, not 640x360" % (dw, dh))
        if (dw, dh) == (640, 360):
            # The chooser shows the frozen screen clear inside the rectangle:
            # the picture is exactly that, with no darkening and no frame.
            # The chooser's eight handles sit half inside it, on its screen.
            handles = [(hx, hy) for hx in (0, dw // 2, dw) for hy in (0, dh // 2, dh)]
            n = crop_equal(dragged, choosing, gx, gy, dw, dh, 1, handles)
            said["dragged_differ"] = n
            check(n == 0, "the dragged region differs from the screen it was chosen from at %d points" % n)
            # The comparison's own control: with the chooser showing, its frame
            # and darkening are round the same rectangle, and must be seen.
            seen = crop_equal(lambda x, y: dragged(min(x, dw - 1), min(y, dh - 1)) if x < dw and y < dh
                              else (-1, -1, -1), choosing, gx - 2, gy - 2, dw + 4, dh + 4, 1)
            said["chooser_seen"] = seen
            check(seen > 1000, "the chooser's frame and darkening were not seen (%d points)" % seen)

        mark = len(guest.seen)
        s.put(b'local wm = use("/Kosmos/Libraries/wmproto.lua")\n'
              b'for _, w in ipairs((wm.windows() or {}).windows or {}) do\n'
              b'  print("FRAME " .. tostring(w.title) .. " " .. tostring(w.w) .. "x" .. tostring(w.h))\n'
              b'end\n', "/Temporary/frames.lua")
        frames = s.run("/Temporary/frames.lua").decode(errors="replace")
        # S3: a covered window, stepped to by Tab, taken whole: raised first,
        # its corners clear and the rest opaque. The pointer rests on System
        # Monitor, so the window taken is the one Tab chose and not the one
        # under the pointer.
        to(1500, 700)
        _, _, under = R.pixel_reader(guest.screendump())
        mark = start("window")
        lit = wait(re.compile(r"wm: chooser lit ([^\n]*), (covered|clear)"), mark, "a window lit")
        for _ in range(8):
            if lit.group(2) == "covered":
                break
            at_ = len(guest.seen)
            guest.sendkey("tab")
            lit = wait(re.compile(r"wm: chooser lit ([^\n]*), (covered|clear)"), at_, "the next window lit")
        said["covered"] = lit.group(1)
        check(lit.group(2) == "covered", "Tab found no covered window to take")
        guest.sendkey("ret")
        took = wait(re.compile(r"wm: chooser took window (\d+),(\d+) (\d+)x(\d+)"), mark, "a window taken")
        m = wait(SAVED, mark, "the window saved")
        ww, wh, win_at = read_png(s.get(m.group(1)))
        tx, ty = int(took.group(1)), int(took.group(2))
        said["window"] = (ww, wh)
        check((ww, wh) == (int(took.group(3)), int(took.group(4))) and ("%dx%d" % (ww, wh)) in frames,
              "the window saved is %dx%d, and no window has that frame: %r" % (ww, wh, frames[-300:]))
        check(win_at.alpha(0, 0) == 0 and win_at.alpha(ww - 1, wh - 1) == 0,
              "the window's corner pixels are not clear: %d, %d" % (win_at.alpha(0, 0), win_at.alpha(ww - 1, wh - 1)))
        check(win_at.alpha(ww // 2, wh // 2) == 255, "the window's middle is not opaque")
        time.sleep(0.5)
        _, _, raised = R.pixel_reader(guest.screendump())
        inside = [(x, y) for y in range(16, wh - 16, 5) for x in range(16, ww - 16, 5)]
        n = sum(1 for x, y in inside if win_at(x, y) != raised(tx + x, ty + y))
        hidden = sum(1 for x, y in inside if win_at(x, y) != under(tx + x, ty + y))
        said["window_differ"], said["window_was_covered"] = n, hidden
        check(n <= 6, "the window saved differs from it raised at %d points" % n)
        # The control: the same comparison with the screen before, when it
        # was covered, sees what covered it.
        check(hidden > 50, "the window was covered, yet its picture equals the screen before (%d points)" % hidden)

        # The region taken last is offered again, and Capture takes it.
        mark = start("region")
        offer = wait(re.compile(r"wm: chooser offers (\d+),(\d+) (\d+)x(\d+), Capture at (\d+),(\d+)"),
                     mark, "the last region offered")
        check((int(offer.group(1)), int(offer.group(2)), int(offer.group(3)), int(offer.group(4)))
              == (gx, gy, 640, 360), "the region offered again is %s, not the last one" % offer.group(0))
        to(int(offer.group(5)), int(offer.group(6)))
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        m = wait(SAVED, mark, "Capture pressed")
        check((int(m.group(2)), int(m.group(3))) == (640, 360), "Capture saved %sx%s" % (m.group(2), m.group(3)))
        to(40, height - 200)

        count = len(s.run("ls /Home/Captures").decode(errors="replace").split())
        mark = start("region")
        guest.sendkey("esc")
        wait(re.compile(r"screenshot: nothing taken, put away"), mark, "Escape putting it away")
        after = len(s.run("ls /Home/Captures").decode(errors="replace").split())
        check(after == count, "Escape saved something: %d files, then %d" % (count, after))
        s.close()
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))

    finally:
        guest.close()

    print("screenshot-app: %r" % said)

    if control:
        if fails:
            print("screenshot-app: control --arrow-in failed as it must: %s" % fails[0])
            return 0
        print("screenshot-app: control --arrow-in passed, and a control must fail")
        return 1

    if fails:
        for f in fails:
            print("FAIL: " + f)
        return 1

    print("PASS: screenshot-app - the arrow left out of a screenshot and put in with --pointer, "
          "where the window manager draws it, and each stage timed; a region in numbers and one "
          "dragged equal to the screen before the key, the chooser's frame seen round it, the "
          "arrows moving it a pixel, the last region offered again and taken by Capture, a covered "
          "window raised and taken whole at its frame with its corners clear, and Escape saving "
          "nothing")
    return 0


if __name__ == "__main__":
    sys.exit(main())

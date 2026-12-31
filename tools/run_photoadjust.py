#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Photo Viewer's Adjust (`docs/photos.md` V5).

One boot, with the media image on its disk and two PNGs made here:

  - a picture of 600 by 400, every pixel its own: Exposure and Contrast are
    set by name, and what is on the screen is the picture as the steps in
    `develop.h` make it, worked out here in doubles. `\\` shows the picture
    before and after, undo and redo go through it, and C then A take the same
    edit to the crop and back;
  - a Look with them, and Ctrl S: the copy holds the pixels worked out here
    and keeps what was done as an attribute;
  - the copy, adjusted again, begins from the original with its sliders where
    they were; a double click puts one back, and Save writes it;
  - half black and half white: the histogram's two ends are as tall as each
    other, both are said to be clipped, and their triangles, held, mark them;
  - Auto lightens a dark picture, and Before, held, shows it as it was.

  - zoomed to 200% and moved, the part in sight has the picture's own
    vignette.

Controls: `--unlit` works the pixels out without the Exposure, `--uneven`
makes three quarters of the second picture black, and `--corner` places every
pixel in a corner of the vignette; each must fail.

Usage: run_photoadjust.py IMAGE APPS [control]
"""

import importlib
import os
import re
import struct
import subprocess
import sys
import time
import zlib

import run_screenshot as R
import run_servers as S
import scratch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import installed                    # noqa: E402
from run_controls import FIND, WRITE            # noqa: E402
from run_photos import CLOSE, LAUNCH, LUA, chunk, rgb   # noqa: E402

W, H = 600, 400
SCENE, COPY = "/Home/Photos/scene.png", "/Home/Photos/scene (edited).png"
HALVES = "/Home/Photos/halves.png"
AT = re.compile(r"adjustview: picture (-?\d+),(-?\d+) (\d+)x(\d+), panel (-?\d+),(-?\d+)")
LOW, HIGH = (0x6a, 0xa8, 0xff), (0xff, 0x7a, 0x6a)     # the marks of clipped pixels
HIST = (24, 22, 252, 96)            # the histogram, from the panel's corner


def pixel(x, y):
    return bytes((40 + x // 6, 30 + y // 4, 60 + (x + y) // 10))


def developed(p, exposure=0.0, contrast=0.0, saturation=1.0):
    """A pixel by `develop.h`: a gain, the contrast about the middle, and a Look's saturation."""
    v = [min(1, max(0, (c / 255 * 2 ** exposure - 0.5) * (1 + contrast) + 0.5)) for c in p]
    luma = 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
    return [min(1, max(0, luma + (c - luma) * saturation)) * 255 for c in v]


def vignetted(p, x, y, amount):
    """A developed pixel darkened as `develop.c` does, by its distance from the picture's middle."""
    across, down = x + 0.5 - W / 2, y + 0.5 - H / 2
    return [c * (1 - 0.75 * amount * (across ** 2 + down ** 2) * 4 / (W ** 2 + H ** 2)) for c in p]


def apart(got, want):
    return max(abs(a - b) for a, b in zip(got, want))


def png(w, h, of):
    rows = b"".join(b"\0" + b"".join(of(x, y) for x in range(w)) for y in range(h))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def main():
    image, apps = sys.argv[1], sys.argv[2]
    control = next((a for a in sys.argv[3:] if a.startswith("--")), None)
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    disk = os.path.join(scratch.directory("photoadjust"), "disk.img")
    pairs = [p for p in installed.player_pairs("x86_64" if "x86_64" in image else "aarch64", apps)
             if "/Media/" in p]
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "256"] + pairs, check=True,
                   capture_output=True, cwd=os.path.dirname(HERE))
    os.environ["KOSMOS_DISK"] = disk
    importlib.reload(R)
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web)

    def wait(pattern, since, what, seconds=40):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            m = re.search(pattern, guest.seen[since:])

            if m and "\n" in guest.seen[since + m.end():]:
                return m
            time.sleep(0.05)

        raise R.Failure("the guest never said %s within %ds" % (what, seconds))

    def script(source, args=""):
        session.put(source.encode() + b"\n", "/Temporary/adjust_ask.lua")
        return session.run("/Temporary/adjust_ask.lua " + args).decode(errors="replace")

    def adjust(path, again=None):
        """The picture opened and Adjust pressed: where the picture and the panel are, and the window's name."""
        session.put(LAUNCH.format(args='"%s"' % path if " " in path else path).encode(), "/Temporary/photolaunch.lua")
        mark = len(guest.seen)
        session.run("/Temporary/photolaunch.lua")
        wait(r"photo: picture at", mark, "%s shown" % path)
        mark = len(guest.seen)
        guest.sendkey("a")
        wait(r"photo: adjusting %s" % re.escape(again or path), mark, "the picture adjusted")
        at = [int(v) for v in wait(AT.pattern, mark, "the picture drawn").groups()]
        name = re.search(r"NAME (\S.*?)\r?\n", script(FIND, "Photo"))

        check(name is not None, "no window called Photo under /Running")
        return at, name and name.group(1)

    def set_to(name, address, value):
        out = script(WRITE, "%s|%s|%s" % (name, address, value))

        check("WRITE %s ok" % address in out, "%s was not set: %r" % (address, out[-200:]))

    def close():
        mark = len(guest.seen)
        script(CLOSE)
        wait(r"wm: closed Photo", mark, "the window closed")

    def press(x, y, times=1):
        guest.mouse_to(*R._to_tablet(x, y, width, height))
        time.sleep(0.12)
        for _ in range(times):
            guest.mouse_button(True)
            time.sleep(0.05)
            guest.mouse_button(False)
            time.sleep(0.05)

    def shot(name):
        if os.environ.get("ADJUST_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["ADJUST_SHOT"], name), "wb") as f:
                f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

    def shows(at, want, what, tol=1.01):
        """The screen's picture against `want`, waited for."""
        places = [(x, y) for x in range(5, W, 59) for y in range(5, H, 43)]
        deadline, worst = time.monotonic() + 10, None

        while time.monotonic() < deadline:
            _, _, px = R.pixel_reader(guest.screendump())
            worst = max((apart(px(at[0] + x, at[1] + y), want(pixel(x, y))), x, y) for x, y in places)
            if worst[0] <= tol:
                return
            time.sleep(0.2)

        check(False, "%s: %.1f levels out at %d,%d" % ((what,) + worst))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        width, height, _ = R.parse_ppm(guest.screendump())
        scene = png(W, H, pixel)
        session.put(scene, SCENE)
        black = W * 3 // 4 if control == "--uneven" else W // 2
        session.put(png(W, H, lambda x, y: b"\0\0\0" if x < black else b"\xff\xff\xff"), HALVES)

        # ---- The sliders, on the screen --------------------------------------
        at, name = adjust(SCENE)
        said["at"] = at
        check(at[2:4] == [W, H], "the picture is shown at %dx%d" % tuple(at[2:4]))
        shows(at, lambda p: p, "nothing adjusted")
        shot("began")
        set_to(name, "slider/Exposure", 1)
        set_to(name, "slider/Contrast", 25)
        lit = 0 if control == "--unlit" else 1
        both = lambda p: developed(p, lit, 0.25)                        # noqa: E731
        shows(at, both, "Exposure +1 and Contrast +25")
        shot("lit")
        guest.sendkey("backslash")
        shows(at, lambda p: p, "before")
        guest.sendkey("backslash")
        shows(at, both, "after")
        guest.sendkey("ctrl-z")
        shows(at, lambda p: developed(p, 1), "Contrast taken back")
        guest.sendkey("ctrl-shift-z")
        shows(at, both, "Contrast again")

        # ---- Zoomed ----------------------------------------------------------
        # At 200% two of the screen's pixels are one of the picture's, and the
        # vignette is the whole picture's, whichever part is in sight.
        set_to(name, "slider/Vignette", 60)
        mark = len(guest.seen)
        for key in ("ctrl-0", "ctrl-equal", "ctrl-equal"):
            guest.sendkey(key)
        wait(r"photo: zoom 200%", mark, "a zoom of 200%")
        # Taller than 150% makes it, so it is the last frame's.
        near = [int(v) for v in wait(r"adjustview: picture (-?\d+),(-?\d+) (\d+)x(6[1-9]\d|[78]\d\d), panel",
                                     mark, "the picture drawn at 200%").groups()]
        said["near"] = near

        def zoomed(what, dx, dy):
            """The part in sight, moved `dx`, `dy` of the screen's pixels from the middle."""
            deadline, worst = time.monotonic() + 10, (9, 0, 0)

            while worst[0] > 3.5 and time.monotonic() < deadline:
                worst = furthest(dx, dy)

            said[what] = round(worst[0], 1)
            check(worst[0] <= 3.5, "%s: %.1f levels out at %d,%d" % ((what,) + worst))

        def furthest(dx, dy):
            _, _, px = R.pixel_reader(guest.screendump())
            worst = (0, 0, 0)

            for sx in range(9, near[2] - 9, 83):
                for sy in range(9, near[3] - 9, 61):
                    x = W / 2 + (sx + 0.5 - near[2] / 2 + dx) / 2 - 0.5
                    y = H / 2 + (sy + 0.5 - near[3] / 2 + dy) / 2 - 0.5
                    of = (0, 0) if control == "--corner" else (x, y)
                    want = (40 + x / 6 - 0.5, 30 + y / 4 - 0.5, 60 + (x + y) / 10 - 0.5)
                    want = vignetted(both(want), *of, 0.6)
                    worst = max(worst, (apart(px(near[0] + sx, near[1] + sy), want), sx, sy))

            return worst

        zoomed("zoomed", 0, 0)
        shot("zoomed")
        guest.mouse_to(*R._to_tablet(near[0] + 300, near[1] + 200, width, height))
        time.sleep(0.12)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_to(*R._to_tablet(near[0] + 220, near[1] + 200, width, height))
        time.sleep(0.4)
        guest.mouse_button(False)
        time.sleep(0.5)
        zoomed("zoomed and moved", 80, 0)
        guest.sendkey("ctrl-9")
        guest.sendkey("ctrl-z")
        shows(at, both, "Zoom to Fit, and the vignette taken back")

        mark = len(guest.seen)
        guest.sendkey("c")
        wait(r"cropview: frame", mark, "the crop")
        shot("cropped")
        mark = len(guest.seen)
        guest.sendkey("a")
        wait(AT.pattern, mark, "Adjust again")
        shows(at, both, "after the crop")

        # ---- A Look, and the copy --------------------------------------------
        set_to(name, "list/Look", "Vivid")
        set_to(name, "slider/Strength", 100)
        all_of = lambda p: developed(p, 1, 0.25, 1.35)                  # noqa: E731
        shows(at, all_of, "Vivid")
        shot("vivid")
        mark = len(guest.seen)
        guest.sendkey("ctrl-s")
        wait(r"photo: saved %s" % re.escape(COPY), mark, "the copy saved")
        wait(r"photo: showing %s, " % re.escape(COPY), mark, "the copy shown")
        copy = session.get("\"%s\"" % COPY)
        check(struct.unpack(">II", copy[16:24]) == (W, H), "the copy is of another size")
        got = rgb(copy)
        worst = max(apart(got[3 * (y * W + x):][:3], all_of(pixel(x, y))) for y in range(0, H, 3) for x in range(W))
        said["copy"] = round(worst, 2)
        check(worst <= 1.01, "the copy is %.1f levels out" % worst)
        check(session.get(SCENE) == scene, "the original changed")
        kept = "local a = fs.getattr('%s') print('KEPT', a['photo:original'], a['photo:develop'])" % COPY
        check(re.search(r"KEPT\s+scene\.png\s+exposure=1\.00 contrast=0\.25 look=Vivid strength=1\.00", script(kept)),
              "its attributes: %r" % script(kept))
        close()

        # ---- The copy again --------------------------------------------------
        at, name = adjust(COPY, again=SCENE + " again, for " + COPY)
        shows(at, all_of, "the copy adjusted again")
        set_to(name, "list/Look", "None")
        shows(at, lambda p: developed(p, 1, 0.25), "the Look taken off")
        slider = re.search(r"adjustview: Exposure at (\d+),(\d+)", guest.seen[mark:])
        check(slider is not None, "the Exposure slider's place was not said")
        if slider:
            press(int(slider.group(1)) + 40, int(slider.group(2)) + 10)
            time.sleep(1)
            press(int(slider.group(1)) + 40, int(slider.group(2)) + 10, 2)
            shows(at, lambda p: developed(p, 0, 0.25), "Exposure put back by a double click")
        mark = len(guest.seen)
        guest.sendkey("ctrl-s")
        wait(r"photo: saved %s" % re.escape(COPY), mark, "the copy saved again")
        check(re.search(r"KEPT\s+scene\.png\s+contrast=0\.25\s", script(kept)), "saved again: %r" % script(kept))
        wait(r"photo: picture at", mark, "the copy shown again")
        close()

        # ---- The histogram -----------------------------------------------------
        at, name = adjust(HALVES)
        time.sleep(0.5)
        _, _, px = R.pixel_reader(guest.screendump())
        hx, hy = at[4] + HIST[0], at[5] + HIST[1]
        ground = px(hx + HIST[2] // 2, hy + 4)
        tall = [sum(px(hx + x, hy + y) != ground for y in range(HIST[3] - 14)) for x in (0, HIST[2] - 1)]
        said["ends"] = tall
        shot("halves")
        check(tall[0] > 60 and abs(tall[0] - tall[1]) <= 2, "half black, half white: its ends are %r tall" % (tall,))
        clipped = re.findall(r"adjustview: ([\d.]+)% low, ([\d.]+)% high", guest.seen)
        said["clipped"] = clipped and clipped[-1]
        check(clipped and clipped[-1] == ("50.0", "50.0"), "clipped: %r" % (clipped[-1:],))

        def held(x, y, places, what):
            """Those places of the picture while the pointer is held at x, y; then as they were."""
            was = [px(at[0] + a, at[1] + b) for a, b in places]
            guest.mouse_to(*R._to_tablet(x, y, width, height))
            time.sleep(0.12)
            guest.mouse_button(True)
            time.sleep(0.6)
            _, _, now = R.pixel_reader(guest.screendump())
            got = [tuple(now(at[0] + a, at[1] + b)) for a, b in places]
            guest.mouse_button(False)
            for _ in range(10):
                time.sleep(0.5)
                _, _, now = R.pixel_reader(guest.screendump())
                back = [now(at[0] + a, at[1] + b) for a, b in places] == was
                if back:
                    break
            check(back, what + " stayed when it was let go")
            return got

        sides = [(10, 200), (W - 10, 200)]
        marked = held(hx + 4, hy + HIST[3] - 2, sides, "the marks of the clipped shadows")
        check(marked == [LOW, (255, 255, 255)], "the clipped shadows are marked %r" % (marked,))
        marked = held(hx + HIST[2] - 4, hy + HIST[3] - 2, sides, "the marks of the clipped highlights")
        check(marked == [(0, 0, 0), HIGH], "the clipped highlights are marked %r" % (marked,))
        close()

        # ---- Auto, and Before held ---------------------------------------------
        at, name = adjust(SCENE)
        press(at[4] + 80, at[5] + 166)
        time.sleep(1)
        _, _, px = R.pixel_reader(guest.screendump())
        middle = (W // 2, H // 2)
        lighter = px(at[0] + middle[0], at[1] + middle[1])
        said["auto"] = tuple(lighter)
        check(sum(lighter) > sum(pixel(*middle)) + 30, "Auto made a dark picture's middle %r" % (tuple(lighter),))
        before = held(at[4] + 220, at[5] + 166, [middle], "the picture before")
        check(apart(before[0], pixel(*middle)) <= 1, "Before, held, shows %r" % (before,))
        guest.sendkey("ctrl-z")
        shows(at, lambda p: p, "Auto taken back")
    except (R.Failure, TimeoutError) as why:
        fails.append(str(why))
        shot("stopped")
    finally:
        seen = guest.seen
        guest.close()

    print("photoadjust: %r" % said)

    if control:
        print("photoadjust: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                              else "PASSED: the checks do not bite"))
        return 0 if fails else 1

    if fails:
        print("\n".join("FAIL: " + f for f in fails))
        print("\n".join(l for l in seen.splitlines() if "photo" in l or "adjust" in l or "rror" in l)[-3000:])
        return 1

    print("PASS: photoadjust - Exposure, Contrast and a Look on the screen and in the copy as worked out here, "
          "before and after, undo, the crop and back, the copy adjusted again, the histogram's two ends and their marks, Auto, Before")
    return 0


if __name__ == "__main__":
    sys.exit(main())

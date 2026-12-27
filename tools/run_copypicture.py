#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Copy in the windows that show a picture (`docs/clipboard.md` C6): Camera's
frame, Video's frame and Cafesa3D's finished render. Then a picture pasted into Kosmos Write, and a
sum into the Calculator, whose answer is copied.

Each window opens on the desktop, Ctrl C is pressed, and a script says what
the clipboard holds: the picture's size and a grid of its pixels. Camera's
and the render's are held to the same pixels on the screen; Video's, a film
of eight still bars, to the bars' colours.

`on_the_clipboard` and `held_to_screen` are Maps' suite's too
(`tools/run_maps.py`), which has a map to copy.

**Control**, `--no-copy`: the key is not pressed, so nothing is copied.

Usage: run_copypicture.py IMAGE [APPS] [--no-copy]
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")
COLS, ROWS = 12, 8

FILM = (320, 240)
BARS = [(255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0),
        (255, 0, 255), (255, 0, 0), (0, 0, 255), (0, 0, 0)]

GET = """local got = use("/Kosmos/Libraries/wmproto.lua").paste_into("picture")
if not got then print("CLIPNONE") return end
print("CLIPSIZE " .. got.w .. " " .. got.h)
for row = 0, %d do
  local out = {}
  for col = 0, %d do
    local x, y = (2 * col + 1) * got.w // %d, (2 * row + 1) * got.h // %d
    out[#out + 1] = ("%%06x"):format(string.unpack("<I4", sys.region_read(got.region.cap, (y * got.w + x) * 4, 4)) & 0xffffff)
  end
  print("CLIPROW " .. row .. " " .. table.concat(out, " "))
end
""" % (ROWS - 1, COLS - 1, 2 * COLS, 2 * ROWS)


def on_the_clipboard(session):
    """The picture copied: its width, height and grid of colours, or None."""
    session.put(GET.encode(), "/Temporary/clipget.lua")
    out = session.run("/Temporary/clipget.lua").decode(errors="replace")
    size = re.search(r"CLIPSIZE (\d+) (\d+)", out)
    rows = re.findall(r"CLIPROW \d+ ([0-9a-f ]+)", out)

    if not size or len(rows) != ROWS:
        return None

    grid = [[tuple(bytes.fromhex(c)) for c in r.split()] for r in rows]
    return int(size.group(1)), int(size.group(2)), grid


def held_to_screen(got, px, x, y, rows=ROWS, tolerance=2):
    """How many of the first `rows` rows of the grid's pixels differ from the screen's, the picture's
    corner at `x`, `y`, and how many colours the grid has."""
    w, h, grid = got
    off = 0

    for row in range(rows):
        for col in range(COLS):
            seen = px(x + (2 * col + 1) * w // (2 * COLS), y + (2 * row + 1) * h // (2 * ROWS))
            off += any(abs(a - b) > tolerance for a, b in zip(seen, grid[row][col]))

    return off, len({c for r in grid for c in r})


def film(work):
    """A second of eight still bars in H.264, the frame's own size."""
    out = os.path.join(work, "bars.mp4")
    w, h = FILM
    raw = b"".join(bytes(BARS[x * 8 // w]) for x in range(w)) * h
    ffmpeg = "/opt/homebrew/bin/ffmpeg"
    subprocess.run([ffmpeg if os.path.exists(ffmpeg) else "ffmpeg", "-y", "-loglevel", "error",
                    "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "%dx%d" % FILM, "-r", "10",
                    "-i", "-", "-c:v", "libx264", "-qp", "4", "-pix_fmt", "yuv420p", out],
                   input=raw * 10, check=True)
    return out


def main():
    import installed

    image = sys.argv[1]
    words = [w for w in sys.argv[2:] if not w.startswith("--")]
    apps = words[0] if words else os.path.join(ROOT, "build", "user-x86_64-test", "apps")
    press = "--no-copy" not in sys.argv
    work = scratch.directory("copypicture")
    disk = os.path.join(work, "disk.img")
    pairs = installed.film_pairs("x86_64", apps)

    if not any(p.endswith("/media.elf") for p in pairs):
        print("FAIL: no media.elf in %s - `make apps` builds it" % apps)
        return 1

    size = sum(os.path.getsize(p.split(":", 1)[0]) for p in pairs) // (1024 * 1024)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, str(size + 64),
                    film(work) + ":/Home/bars.mp4"] + pairs,
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R
    import run_servers as S

    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web, extra=["-fw_cfg", "name=opt/kosmos/cliptest,string=1"])
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    def launch(program, args=""):
        mark = len(guest.seen)
        session.put(('fs.send("/Running/wm", { type = "launch", program = %s, args = %s })'
                     % ('"%s"' % program, '"%s"' % args)).encode(), "/Temporary/launch.lua")
        session.run("/Temporary/launch.lua")
        return mark

    def copy(name, what):
        """Ctrl C, and the picture it left; the clipboard emptied before."""
        session.put(b'use("/Kosmos/Libraries/wmproto.lua").copy("nothing")', "/Temporary/empty.lua")
        session.run("/Temporary/empty.lua")
        mark = len(guest.seen)

        if press:
            guest.sendkey("ctrl-c")
            line = guest.wait_for_line("%s: copied " % name, "%s copied" % what, mark)
            check(line.strip().endswith("done"), "%s: %r" % (name, line))

        got = on_the_clipboard(session)
        check(got is not None, "%s: no picture on the clipboard" % name)
        return got

    def against_screen(name, got, x, y, rows=ROWS):
        _, _, px = R.pixel_reader(guest.screendump())
        off, colours = held_to_screen(got, px, x, y, rows)
        said[name] = "%d x %d, %d of %d off, %d colours" % (got[0], got[1], off, COLS * rows, colours)
        check(off == 0, "%s: %d of %d pixels differ from the screen" % (name, off, COLS * rows))
        check(colours >= 3, "%s: the picture has %d colours" % (name, colours))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        # ---- Camera ---------------------------------------------------------
        mark = launch("/Kosmos/Apps/camera.lua")
        line = guest.wait_for_line("camera: Test pattern at ", "the camera", mark)
        inset = [int(v) for v in re.search(r"picture at (\d+),(\d+)", line).groups()]
        at = guest.wait_for_line("wm: window Camera at ", "Camera's window", mark)
        ox, oy = (int(v) for v in re.search(r"(\d+),(\d+)", at).groups())
        time.sleep(2)
        got = copy("camera", "the frame")

        if got:
            # Centred 20 pixels in; the pattern's last quarter moves.
            against_screen("camera", got, ox + inset[0] + 20, oy + inset[1] + 20, ROWS * 3 // 4)

        # ---- Video ----------------------------------------------------------
        mark = launch("/Kosmos/Apps/Video/video.lua", "/Home/bars.mp4")
        guest.wait_for_line("video: bars.mp4, ", "the film", mark)
        time.sleep(1)
        got = copy("video", "the frame")

        if got:
            w, h, grid = got
            want = [BARS[(2 * c + 1) * 8 // (2 * COLS)] for c in range(COLS)]
            off = sum(any(abs(a - b) > 8 for a, b in zip(have, wanted))
                      for r in grid for have, wanted in zip(r, want))
            said["video"] = "%d x %d, %d of %d off" % (w, h, off, COLS * ROWS)
            check((w, h) == FILM, "video: the frame is %d x %d" % (w, h))
            check(off == 0, "video: %d pixels are not the bars': %r" % (off, grid[0]))

        # ---- Cafesa3D's render ----------------------------------------------
        mark = launch("/Kosmos/Apps/cafesa3d.lua")
        guest.wait_for_line("wm: window Cafesa3D at ", "Cafesa3D", mark)
        time.sleep(3)
        guest.sendkey("f12")
        at = guest.wait_for_line("cafesa3d: render window at ", "the Render window", mark)
        ox, oy = (int(v) for v in re.search(r"(\d+),(\d+)", at).groups())
        guest.wait_for_line("cafesa3d: the render's first pass in ", "a pass", mark)
        guest.sendkey("esc")
        time.sleep(2)
        got = copy("cafesa3d", "the render")

        if got:
            against_screen("cafesa3d", got, ox, oy + inset[1])

        # ---- pasted into Write ----------------------------------------------
        if press:
            session.put(b"""local s = gfx.surface{ w = 96, h = 48 }
s:fill(0, 0, 96, 48, 0xff0ac83c)
use("/Kosmos/Libraries/wmproto.lua").copy_kinds{ picture = s }""", "/Temporary/put.lua")
            session.run("/Temporary/put.lua")
            mark = launch("/Kosmos/Apps/writer.lua")
            guest.wait_for("wm: window ", "Write's window", mark)
            time.sleep(4)
            guest.sendkey("ctrl-v")
            line = guest.wait_for_line("writer: picture ", "the picture put in", mark)
            check("96x48 px" in line, "Write took %r" % line)
            time.sleep(1)
            sw, sh, px = R.pixel_reader(guest.screendump())
            green = sum(tuple(px(x, y)) == (0x0a, 0xc8, 0x3c)
                        for y in range(0, sh, 8) for x in range(0, sw, 8))
            said["write"] = "%s, %d samples green" % (line.strip(), green)
            check(green >= 40, "the picture pasted into Write is not on the page: %d samples" % green)

        # ---- the Calculator -------------------------------------------------
        if press:
            session.put(b'use("/Kosmos/Libraries/wmproto.lua").copy("1,200 + 34.5 =")', "/Temporary/put.lua")
            session.run("/Temporary/put.lua")
            mark = launch("/Kosmos/Apps/calc.lua")
            guest.wait_for("wm: window Calculator at ", "the Calculator", mark)
            time.sleep(1)
            guest.sendkey("ctrl-v")
            line = guest.wait_for_line("calc: pasted, showing ", "the sum pasted", mark)
            mark = len(guest.seen)
            guest.sendkey("ctrl-c")
            guest.wait_for("ui: edit copy in Calculator: done", "the number copied", mark)
            session.put(b'print("CLIPTEXT [" .. use("/Kosmos/Libraries/wmproto.lua").paste() .. "]")',
                        "/Temporary/text.lua")
            out = session.run("/Temporary/text.lua").decode(errors="replace")
            said["calculator"] = line.strip()
            check(line.strip() == "1234.5" and "CLIPTEXT [1234.5]" in out,
                  "the Calculator shows %r after the paste, and copied %r" % (line, out[-80:]))
    except Exception as problem:                                # noqa: BLE001
        fails.append("the boot stopped: %s" % problem)
        out = os.path.join(work, "stopped.ppm")

        try:
            with open(out, "wb") as f:
                f.write(guest.screendump())
        except Exception:                                       # noqa: BLE001
            pass
    finally:
        guest.close()

    print("copypicture: %r" % said)

    if not press:
        print("copypicture: control --no-copy %s" % ("failed as it must: %s" % fails[0] if fails
                                                     else "PASSED, and it must not"))
        return 0 if fails else 1

    if fails:
        print("FAIL: " + "; ".join(fails))
        return 1

    print("PASS: copypicture - Camera's frame, Video's frame and Cafesa3D's render, each copied with "
          "Ctrl C and read back from the clipboard, and a picture pasted into Kosmos Write "
          "and a sum into the Calculator")
    return 0


if __name__ == "__main__":
    sys.exit(main())

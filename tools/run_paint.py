#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos Paint, P3 (`docs/photoedit.md` 7): a picture opened as a layer,
a second laid over it in Multiply, the canvas on the screen held to the
composite worked out here, the document saved as a `.paint` and opened
again to the same pixels.

One boot, on a disk with the Paint app in /Home/System/Apps/Paint and
`media.elf` in /Home/System/Media, as the install puts them
(`installed.paint_pairs`), from the test userland's APPS. The pictures are
made here from known pixels and put in `/Temporary/paint` over Telnet:

  - **the base**, a PNG 512 by 384: red the column and green the row, both
    modulo 256, blue 128 - opaque;
  - **the layer**, a PNG of the same size, one colour, (200, 100, 50).

Kosmos Paint opens the base, places the layer over it with `--layer` and
sets it to Multiply with `--blend multiply`, and saves the document with
`--save-as`. Its lines say where the canvas landed ("paint: canvas at X,Y
WxH, level L, N%") and, at 100% and level 0, every screen pixel probed
there is held to `round(layer * base / 255)` per channel, within 2 - the
16-bit compositing's rounding, an 8-bit document narrowed once.

Then the saved `.paint` is opened in a second window, its layers read back
from their `.tiles` files, and the same pixels are held to the same
composite: the document round-trips through `document.json` and the
Canvas Kit's files.

**Control**, `--normal`: the layer placed without `--blend`, so it is
Normal and covers the base - the multiply check must fail.

Usage: run_paint.py IMAGE [APPS] [--normal]
"""

import os
import re
import struct
import subprocess
import sys
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")

PW, PH = 512, 384
BLUE = 128
LAYER = (200, 100, 50)
DIR = "/Temporary/paint"
SAVED = DIR + "/Harbour.paint"
PROGRAM = "/Kosmos/Apps/Paint/paint.lua"
PROBES = [(5, 7), (100, 20), (255, 255), (300, 120), (511, 383), (17, 300), (400, 50)]
TOLERANCE = 2


def chunk(tag, body):
    return (struct.pack(">I", len(body)) + tag + body
            + struct.pack(">I", zlib.crc32(tag + body) & 0xffffffff))


def png(rows):
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", PW, PH, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def base_png():
    """Red the column, green the row, modulo 256, blue 128: each row Sub
    filtered, its first pixel and then one more red, PW - 1 times."""
    step = b"\x01\x00\x00" * (PW - 1)
    return png(b"".join(b"\x01" + bytes([0, y % 256, BLUE]) + step for y in range(PH)))


def layer_png():
    row = b"\x00" + bytes(LAYER) * PW
    return png(row * PH)


def base_at(x, y):
    return (x % 256, y % 256, BLUE)


def multiply(x, y):
    b = base_at(x, y)
    return tuple((s * c + 127) // 255 for s, c in zip(LAYER, b))


LAUNCH = ('local r = fs.send("/Running/wm", {{ type = "launch", program = {program!r}, '
          'args = {args!r} }})\nprint("PAINTLAUNCH " .. tostring(r and r.ok) .. " " .. '
          'tostring(r and r.error))\n')

CLOSE = ('local wm = use("/Kosmos/Libraries/wmproto.lua")\n'
         'for _, w in ipairs((wm.windows() or {}).windows or {}) do\n'
         '  if tostring(w.title):match("^Kosmos Paint") then\n'
         '    fs.send("/Running/wm", { type = "close", window = w.handle })\n'
         '  end\n'
         'end\n'
         'print("PAINTCLOSED")\n')

CLOSED = "wm: closed Kosmos Paint"
WINDOW = r"wm: window Kosmos Paint.*? at (\d+),(\d+)"
CLIP_W, CLIP_H = 64, 48

# A picture copied: all of one colour, then its right half of another.
PUT = """local s = gfx.surface{ w = %d, h = %d }
local w, h = s:size()
s:fill(0, 0, w, h, 0x%08x)
s:fill(%d, 0, w, h, 0x%08x)
print("PAINTPUT", use("/Kosmos/Libraries/wmproto.lua").copy_kinds{ picture = s })
"""

# What the clipboard holds: its size, and a pixel of each half.
GET = """local got = use("/Kosmos/Libraries/wmproto.lua").paste_into("picture")
if not got then print("PAINTGET none none none none") return end
local function at(x) return ("%08x"):format(string.unpack("<I4", sys.region_read(got.region.cap, (20 * got.w + x) * 4, 4))) end
print("PAINTGET " .. got.w .. " " .. got.h .. " " .. at(5) .. " " .. at(60))
"""

AT = re.compile(r"paint: canvas at (-?\d+),(-?\d+) (\d+)x(\d+), level (\d+), (\d+)%")


def make_disk(image, disk):
    """The suite's /Home: the Paint app and `media.elf`. False, said, when
    `make apps` has not linked the image."""
    import installed

    arch = "x86_64" if "x86_64" in image else "aarch64"
    words = [w for w in sys.argv[2:] if not w.startswith("--")]
    apps = words[0] if words else os.path.join(
        ROOT, "build", "user-x86_64-test" if arch == "x86_64" else "user-test", "apps")
    pairs = installed.paint_pairs(arch, apps)

    if not any(p.endswith("/media.elf") for p in pairs):
        print("FAIL: no media.elf in %s - `make apps` builds it" % apps)
        return False

    size = sum(os.path.getsize(p.split(":", 1)[0]) for p in pairs) // (1024 * 1024)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, str(size + 64)] + pairs,
                   check=True, capture_output=True, cwd=ROOT)
    return True


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = next((a for a in sys.argv[1:] if a.startswith("--")), None)
    work = scratch.directory("paint")
    disk = os.path.join(work, "disk.img")
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    if not make_disk(image, disk):
        return 1

    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                                  # noqa: E402
    import run_servers as S                                     # noqa: E402

    if R.machine(image) != "x86_64":
        print("FAIL: run_paint.py runs on x86-64 only for now")
        return 1

    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web, extra=["-fw_cfg", "name=opt/kosmos/cliptest,string=1"])

    def wait(pattern, since, what, seconds=60):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            m = re.search(pattern, guest.seen[since:])

            if m and "\n" in guest.seen[since + m.end():]:
                return m

            time.sleep(0.05)

        raise R.Failure("the guest never said %s within %ds.\n%s"
                        % (what, seconds, guest.seen[since:][-2000:]))

    def settled_at(since, what):
        """The last canvas line, once half a second passes with no other."""
        wait(AT.pattern, since, what)
        quiet, last = time.monotonic(), AT.findall(guest.seen[since:])[-1]

        while time.monotonic() - quiet < 0.5:
            time.sleep(0.05)
            now = AT.findall(guest.seen[since:])[-1]

            if now != last:
                last, quiet = now, time.monotonic()

        return tuple(int(v) for v in last)

    def launch(args):
        mark = len(guest.seen)
        session.put(LAUNCH.format(program=PROGRAM, args=args).encode(), "/Temporary/paintlaunch.lua")
        session.run("/Temporary/paintlaunch.lua")
        return mark

    def script(called, text):
        session.put(text.encode(), "/Temporary/%s.lua" % called)
        return session.run("/Temporary/%s.lua" % called)

    def close():
        """Takes the window away at once, whatever is in it."""
        mark = len(guest.seen)
        session.put(CLOSE.encode(), "/Temporary/paintclose.lua")
        session.run("/Temporary/paintclose.lua")
        wait(CLOSED, mark, "Paint closed", 15)

    def press_close():
        """Super Q, as a person closes it."""
        time.sleep(0.8)
        mark = len(guest.seen)

        for down, names in ((True, ("meta_l", "q")), (False, ("q", "meta_l"))):
            guest._qmp("input-send-event", {"events": [
                {"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": n}}}
                for n in names]})
            time.sleep(0.25)

        return mark

    def answer(mark, which):
        """Presses a button of the sheet that asks about unsaved changes."""
        m = wait(r"ui: asking to save .*; save (\d+),(\d+) cancel (\d+),(\d+) don't (\d+),(\d+)",
                 mark, "the question about the changes", 15)
        at = [int(v) for v in m.groups()]
        x, y = {"save": at[0:2], "cancel": at[2:4], "drop": at[4:6]}[which]
        wx, wy = [int(v) for v in re.findall(WINDOW, guest.seen)[-1]]
        sw, sh, _ = R.pixel_reader(guest.screendump())
        guest.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)

    def probe(at, name):
        x, y, w, h, level, pct = at
        check(level == 0 and pct == 100 and (w, h) == (PW, PH),
              "%s: the canvas is at level %d, %d%%, %dx%d - not 100%% of %dx%d"
              % (name, level, pct, w, h, PW, PH))
        _, _, px = R.pixel_reader(guest.screendump())
        got = []

        for (u, v) in PROBES:
            have, want = tuple(px(x + u, y + v)), multiply(u, v)
            got.append((u, v, have, want))

            if any(abs(a - b) > TOLERANCE for a, b in zip(have, want)):
                check(False, "%s: the canvas at %d,%d is %r, the multiply %r (the base %r)"
                      % (name, u, v, have, want, base_at(u, v)))
                break

        return got

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        session.run("mkdir " + DIR)
        session.put(base_png(), DIR + "/base.png")
        session.put(layer_png(), DIR + "/layer.png")

        blend = "" if control == "--normal" else " --blend multiply"
        mark = launch("%s/base.png --layer %s/layer.png%s --save-as %s" % (DIR, DIR, blend, SAVED))
        m = wait(r"paint: opened %s/base\.png, (\d+) × (\d+), (\d+)-bit, (\d+) layers" % re.escape(DIR),
                 mark, "the picture opened")
        said["opened"] = m.groups()
        check(m.group(1, 2, 3) == (str(PW), str(PH), "8"),
              "the base opened as %s x %s at %s bits, not %d x %d at 8" % (m.group(1), m.group(2),
                                                                         m.group(3), PW, PH))
        wait(r"paint: placed %s/layer\.png as layer (\d+)" % re.escape(DIR), mark, "the layer placed")

        if control != "--normal":
            wait(r"paint: layer \d+ layer\.png, multiply 100%", mark, "the layer in Multiply")

        m = wait(r"paint: saved %s, (\d+) layer files" % re.escape(SAVED), mark, "the document saved")
        said["saved files"] = int(m.group(1))
        check(said["saved files"] == 2, "the save wrote %d layer files, not 2" % said["saved files"])

        at = settled_at(mark, "where the canvas landed")
        said["canvas"] = at
        said["pixels"] = probe(at, "the document as composed")

        listing = session.run("ls %s/Layers" % SAVED).decode(errors="replace")
        said["tiles files"] = sorted(set(re.findall(r"\d+\.tiles", listing)))
        check(len(said["tiles files"]) == 2, "Layers holds %r, not two .tiles files" % said["tiles files"])
        close()

        # ---- the .paint, opened again ---------------------------------------
        mark = launch(SAVED)
        m = wait(r"paint: opened %s, (\d+) × (\d+), (\d+)-bit, (\d+) layers" % re.escape(SAVED),
                 mark, "the .paint opened")
        said["reopened"] = m.groups()
        check(m.group(4) == "2", "the .paint opened with %s layers, not 2" % m.group(4))

        if control != "--normal":
            wait(r"paint: layer \d+ layer\.png, multiply 100%", mark, "the layer still in Multiply")

        at = settled_at(mark, "where the reopened canvas landed")
        said["reopened pixels"] = probe(at, "the document reopened")

        # ---- a picture pasted over it ---------------------------------------
        script("paintput", PUT % (CLIP_W, CLIP_H, 0xff0ac83c, CLIP_W // 2, 0xff0ac83c))
        mark = len(guest.seen)
        guest.sendkey("ctrl-v")
        wait(r"paint: placed the clipboard as layer (\d+)", mark, "the picture pasted")
        x, y, w, h, _, _ = at
        deadline = time.monotonic() + 10

        while True:
            _, _, px = R.pixel_reader(guest.screendump())
            got = tuple(px(x + w // 2, y + h // 2))

            if got == (0x0a, 0xc8, 0x3c) or time.monotonic() > deadline:
                break

            time.sleep(0.2)

        check(got == (0x0a, 0xc8, 0x3c), "the pasted picture shows %r in the middle" % (got,))
        beside = tuple(px(x + PROBES[0][0], y + PROBES[0][1]))
        check(all(abs(a - b) <= TOLERANCE for a, b in zip(beside, multiply(*PROBES[0]))),
              "beside the pasted picture the canvas is %r" % (beside,))

        # ---- the changes asked about, before opening another and before closing
        guest.sendkey("ctrl-o")
        time.sleep(2)
        mark = len(guest.seen)
        guest.sendkey("ret")
        answer(mark, "save")
        m = wait(r"paint: saved %s, (\d+) layer files" % re.escape(SAVED), mark, "saved when asked")
        check(m.group(1) == "1", "Save wrote %s layer files, not the pasted one" % m.group(1))
        m = wait(r"paint: opened (\S+),", mark, "the other picture opened after Save")
        check(m.group(1) == SAVED, "the Open window's first row opened %s, not %s"
              % (m.group(1), SAVED))
        script("paintput", PUT % (CLIP_W, CLIP_H, 0xff0ac83c, CLIP_W // 2, 0xff0ac83c))
        mark = len(guest.seen)
        guest.sendkey("ctrl-v")
        wait(r"paint: placed the clipboard", mark, "the picture pasted again")
        mark = press_close()
        answer(mark, "cancel")
        time.sleep(1)
        check(CLOSED not in guest.seen[mark:], "Cancel closed Paint")
        mark = press_close()
        answer(mark, "drop")
        wait(CLOSED, mark, "Paint closed by Don't Save", 15)
        check("paint: saved" not in guest.seen[mark:], "Don't Save saved")

        # ---- pasted with nothing open, and copied out as it went in ---------
        script("paintput", PUT % (CLIP_W, CLIP_H, 0x80402010, CLIP_W // 2, 0xff0ac83c))
        mark = launch("")
        wait(r"wm: window Kosmos Paint", mark, "Paint's window")
        time.sleep(1)
        guest.sendkey("ctrl-v")
        wait(r"paint: placed the clipboard as layer 1", mark, "the picture pasted into a new one")
        script("paintput", 'use("/Kosmos/Libraries/wmproto.lua").copy("nothing")\nprint("PAINTPUT")')
        guest.sendkey("ctrl-c")
        wait(r"paint: copied the picture, done", mark, "the picture copied")
        out = script("paintget", GET).decode(errors="replace")
        m = re.search(r"PAINTGET (\S+) (\S+) (\S+) (\S+)", out)
        said["copied out"] = m and m.groups()
        check(m and m.groups() == (str(CLIP_W), str(CLIP_H), "80402010", "ff0ac83c"),
              "a picture pasted and copied out came back as %r" % (m and m.groups(),))
        mark = press_close()
        answer(mark, "drop")
        wait(CLOSED, mark, "a new picture closed by Don't Save", 15)

        # ---- an SVG file, drawn as a picture to paint on -------------------
        session.put(b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 20" width="40" height="20">'
                    b'<path d="M0 0h20v20h-20z" fill="#0ac83c"/></svg>', DIR + "/drawing.svg")
        mark = launch(DIR + "/drawing.svg")
        wait("paint: opened %s/drawing\\.svg, 2048 \u00d7 1024, 8-bit, 1 layers" % re.escape(DIR), mark,
             "the drawing opened")
        close()
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    print("paint: %r" % said)

    if control:
        if fails:
            print("paint: control %s failed as it must: %s" % (control, fails[0]))
            return 0

        print("paint: control %s passed, and a control must fail" % control)
        return 1

    if fails:
        for f in fails:
            print("FAIL: " + f)

        print("--- paint's lines ---")
        print("\n".join(l for l in seen.splitlines() if "paint" in l)[-3000:])
        return 1

    print("PASS: paint - a picture and a Multiply layer composed as the host works it out, "
          "saved as a .paint and opened again to the same pixels; a picture pasted over it, and one "
          "pasted with nothing open copied out again with its transparency; unsaved changes "
          "asked about before another picture opens and before closing")
    return 0


if __name__ == "__main__":
    sys.exit(main())

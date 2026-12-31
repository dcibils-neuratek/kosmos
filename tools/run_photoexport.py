#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Photo Viewer's Export sheet (`docs/photos.md` 23).

One boot, with the media image on its disk:

  - a PNG of 600 by 400 exported at 50%: the file is 300 by 200, its pixels
    the picture's in between, and of the size the sheet said before;
  - the same picture adjusted, and exported from the edit, which stays open;
  - a photograph that names its camera and its place, exported as a WebP: the
    camera is in it and the place is not, until Location is ticked;
  - a picture of 16 bits a channel keeps them as a PNG and not as a JPEG;
  - a name that is taken is refused, and Escape puts the sheet away.

Controls: `--whole` leaves the size as it is, and `--place` ticks Location
from the start; each must fail.

Usage: run_photoexport.py IMAGE APPS [control]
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

import exif_fixtures as E           # noqa: E402
import installed                    # noqa: E402
from run_controls import ASK, FIND, WRITE            # noqa: E402
from run_photoadjust import H, W, apart, developed, pixel, png     # noqa: E402
from run_photos import CLOSE, LAUNCH, LUA, chunk, rgb       # noqa: E402

WIDE = "/Home/Photos/wide.png"
SCENE, PHOTO = "/Home/Photos/scene.png", "/Home/Photos/harbour.jpg"
PLACE = struct.pack("<6I", 48, 1, 25, 1, 1596, 100)        # the latitude `exif_fixtures` writes


def main():
    image, apps = sys.argv[1], sys.argv[2]
    control = next((a for a in sys.argv[3:] if a.startswith("--")), None)
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    work = scratch.directory("exportjpeg")
    os.makedirs(work, exist_ok=True)
    photo = E.with_app1(E.sips_jpeg(work, "photo", png(W, H, pixel)), E.full_tiff(False, b""))

    disk = os.path.join(scratch.directory("photoexport"), "disk.img")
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
        session.put(source.encode() + b"\n", "/Temporary/export_ask.lua")
        return session.run("/Temporary/export_ask.lua " + args).decode(errors="replace")

    def launch(path):
        session.put(LAUNCH.format(args=path).encode(), "/Temporary/photolaunch.lua")
        mark = len(guest.seen)
        session.run("/Temporary/photolaunch.lua")
        wait(r"photo: picture at", mark, "%s shown" % path)
        name = re.search(r"NAME (\S.*?)\r?\n", script(FIND, "Photo"))
        check(name is not None, "no window called Photo under /Running")
        return name.group(1)

    def press(name, *addresses):
        out = script(ASK, "%s|press|%s" % (name, "|".join(addresses)))
        for a in addresses:
            check("ASK press %s ok" % a in out, "%s was not pressed: %r" % (a, out[-300:]))

    def set_to(name, address, value):
        out = script(WRITE, "%s|%s|%s" % (name, address, value))
        check("WRITE %s ok" % address in out, "%s was not set: %r" % (address, out[-200:]))

    def sheet():
        mark = len(guest.seen)
        guest.sendkey("ctrl-shift-e")
        wait(r"exportsheet: open for ", mark, "the sheet opened")
        wait(r"exportsheet: \d+ bytes as", mark, "the file counted")

    def export(name, path):
        """Export pressed: the file, and the size the sheet gave it."""
        time.sleep(1.5)
        told = int(re.findall(r"exportsheet: (\d+) bytes as", guest.seen)[-1])
        mark = len(guest.seen)
        press(name, "button/Export")
        wait(r"photo: Exported %s, " % re.escape(os.path.basename(path)), mark, "%s exported" % path)
        got = session.get(path)
        check(len(got) == told, "%s is %d bytes, and the sheet said %d" % (path, len(got), told))
        return got

    def shot(name):
        if os.environ.get("EXPORT_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["EXPORT_SHOT"], name), "wb") as f:
                f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

    def close():
        mark = len(guest.seen)
        script(CLOSE)
        wait(r"wm: closed Photo", mark, "the window closed")

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        scene = png(W, H, pixel)
        session.put(scene, SCENE)
        session.put(photo, PHOTO)
        rows = b"".join(b"\0" + struct.pack(">90H", *(v * 701 + y for v in range(90))) for y in range(20))
        session.put(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 30, 20, 16, 2, 0, 0, 0))
                    + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""), WIDE)

        # ---- Half its size -----------------------------------------------------
        name = launch(SCENE)
        sheet()
        press(name, "segment/PNG")
        if control != "--whole":
            press(name, "segment/50%")
        set_to(name, "field/Name", "small")
        shot("sheet")
        got = export(name, "/Home/Photos/small.png")
        size = struct.unpack(">II", got[16:24])
        said["small"] = size
        check(size == (W // 2, H // 2), "50%% of the picture is %dx%d" % size)
        if size == (W // 2, H // 2):
            px, worst = rgb(got), 0
            for y in range(3, H // 2 - 3, 7):
                for x in range(3, W // 2 - 3, 7):
                    four = [pixel(2 * x + i, 2 * y + j) for i in (0, 1) for j in (0, 1)]
                    want = [sum(p[c] for p in four) / 4 for c in range(3)]
                    worst = max(worst, apart(px[3 * (y * (W // 2) + x):][:3], want))
            said["small worst"] = round(worst, 2)
            check(worst <= 1.5, "50%% of the picture is %.1f levels out" % worst)

        # ---- A name that is taken, and Escape ------------------------------------
        sheet()
        press(name, "segment/PNG", "segment/Full size")
        set_to(name, "field/Name", "small")
        press(name, "button/Export")
        time.sleep(1)
        shot("taken")
        out = script(ASK, "%s|read|field/Name" % name)
        check("ok small" in out, "the sheet did not stay for a name that is taken: %r" % out[-200:])
        check(session.get("/Home/Photos/small.png") == got, "a file that was there was written over")
        guest.sendkey("esc")
        time.sleep(1)
        out = script(ASK, "%s|read|field/Name" % name)
        check("refused" in out, "Escape left the sheet: %r" % out[-200:])

        # ---- From an edit ----------------------------------------------------------
        mark = len(guest.seen)
        guest.sendkey("a")
        wait(r"photo: adjusting", mark, "Adjust")
        set_to(name, "slider/Exposure", 1)
        sheet()
        press(name, "segment/PNG", "segment/Full size")
        set_to(name, "field/Name", "lit")
        shot("edit")
        px = rgb(export(name, "/Home/Photos/lit.png"))
        worst = max(apart(px[3 * (y * W + x):][:3], developed(pixel(x, y), 1))
                    for y in range(0, H, 5) for x in range(0, W, 3)) if len(px) == 3 * W * H else 999
        said["lit"] = round(worst, 2)
        check(worst <= 1.01, "the edit exported is %.1f levels out" % worst)
        check("photo: edit closed" not in guest.seen[mark:], "exporting closed the edit")
        check(session.get(SCENE) == scene, "the original changed")
        close()

        # ---- The camera's facts and the place ------------------------------------
        name = launch(PHOTO)
        for file, ticked in (("plain", control == "--place"), ("placed", True)):
            sheet()
            press(name, "segment/WebP")
            set_to(name, "field/Name", file)
            set_to(name, "checkbox/Location", "on" if ticked else "off")
            if not ticked:
                shot("photo")
            got = export(name, "/Home/Photos/%s.webp" % file)
            check(got[:4] == b"RIFF" and got[8:12] == b"WEBP", "%s is no WebP" % file)
            check(b"X-T5" in got, "%s.webp does not name its camera" % file)
            check((PLACE in got) == (file == "placed"), "%s.webp: the place is %s" %
                  (file, "in it" if PLACE in got else "missing"))
        close()

        # ---- A WebP turned ------------------------------------------------------------
        # It is not turned where it is, since writing it again loses a little.
        def sides(webp):
            """Its width and height, from the VP8X chunk a WebP with facts begins with."""
            check(webp[12:16] == b"VP8X", "the WebP has no VP8X chunk")
            return tuple(1 + int.from_bytes(webp[at:at + 3], "little") for at in (24, 27))

        name = launch("/Home/Photos/placed.webp")
        mark = len(guest.seen)
        guest.sendkey("ctrl-bracket_right")
        wait(r"photo: cropping /Home/Photos/placed\.webp", mark, "the turn as an edit")
        guest.sendkey("ctrl-s")
        wait(r"photo: saved /Home/Photos/placed \(edited\)\.webp", mark, "the turned copy saved")
        turned = session.get('"/Home/Photos/placed (edited).webp"')
        said["turned"] = (sides(got), sides(turned))
        check(sides(turned) == sides(got)[::-1], "turned, %r became %r" % said["turned"])
        check(session.get("/Home/Photos/placed.webp") == got, "the WebP itself was written over")
        close()

        # ---- Sixteen bits ------------------------------------------------------------
        name = launch(WIDE)
        for kind, bits in (("PNG", 16), ("JPEG", 8)):
            sheet()
            press(name, "segment/" + kind)
            time.sleep(1.5)
            last = re.findall(r"exportsheet: \d+ bytes as (\w+), (\d+)-bit", guest.seen)[-1]
            check(last == (kind.lower(), str(bits)), "a 16-bit picture as %s is said to be %r" % (kind, last))
            guest.sendkey("esc")
            time.sleep(1)
    except (R.Failure, TimeoutError) as why:
        fails.append(str(why))
        shot("stopped")
    finally:
        seen = guest.seen
        guest.close()

    print("photoexport: %r" % said)

    if control:
        print("photoexport: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                              else "PASSED: the checks do not bite"))
        return 0 if fails else 1

    if fails:
        print("\n".join("FAIL: " + f for f in fails))
        print("\n".join(l for l in seen.splitlines() if "photo" in l or "export" in l or "rror" in l)[-3000:])
        return 1

    print("PASS: photoexport - half a picture's size, an edit exported while it stays open, a name that is taken, "
          "Escape, a WebP that names its camera and says where only when asked, and one turned as a copy")
    return 0


if __name__ == "__main__":
    sys.exit(main())

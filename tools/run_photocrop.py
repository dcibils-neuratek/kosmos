#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Photo Viewer's crop, straighten and Save Copy (`docs/photos.md` V6, V7).

One boot, with the media image on its disk and two pictures made here:

  - a PNG of 600 by 400, every pixel its own: two corners of the frame are
    dragged, a third drag is undone, and Ctrl S writes "scene (edited).png",
    which holds exactly the frame's pixels. The picture inside the frame is
    on the screen as it is in the file. The original's bytes stay, and the
    copy's attributes say what it came from;
  - Square, pressed, makes the frame one;
  - Escape with a frame drawn asks before it is lost, and Discard writes
    nothing;
  - a JPEG with a camera's EXIF, turned and straightened: the copy is inside
    the picture, keeps the camera's name and is upright.

Controls: `--beside` looks for the frame one column along, and `--no-undo`
leaves the third drag in; each must fail.

Usage: run_photocrop.py IMAGE APPS [control]
"""

import importlib
import os
import random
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
from run_photos import CLOSE, LAUNCH, LUA, chunk, rgb   # noqa: E402

W, H = 600, 400
SCENE, COPY = "/Home/scene.png", "/Home/scene (edited).png"
CAMERA, CAMERA_COPY = "/Home/camera.jpg", "/Home/camera (edited).jpg"
FRAME = re.compile(r"cropview: frame (-?\d+),(-?\d+) (\d+)x(\d+)")


def pixel(x, y):
    return bytes((x & 255, y & 255, (x >> 8) * 80 + (y >> 8) * 10))


def main():
    image, apps = sys.argv[1], sys.argv[2]
    control = next((a for a in sys.argv[3:] if a.startswith("--")), None)
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    disk = os.path.join(scratch.directory("photocrop"), "disk.img")
    pairs = [p for p in installed.player_pairs("x86_64" if "x86_64" in image else "aarch64", apps)
             if "/Media/" in p]
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "256"] + pairs, check=True,
                   capture_output=True, cwd=os.path.dirname(HERE))
    os.environ["KOSMOS_DISK"] = disk
    importlib.reload(R)
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)

    def wait(pattern, since, what, seconds=40):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            m = re.search(pattern, guest.seen[since:])

            if m and "\n" in guest.seen[since + m.end():]:
                return m
            time.sleep(0.05)

        raise R.Failure("the guest never said %s within %ds" % (what, seconds))

    def frame(since, what):
        """The last frame drawn, once a third of a second brings no other."""
        wait(FRAME.pattern, since, what)
        last, quiet = None, time.monotonic()

        while time.monotonic() - quiet < 0.35:
            now = FRAME.findall(guest.seen[since:])[-1]

            if now != last:
                last, quiet = now, time.monotonic()
            time.sleep(0.05)

        return tuple(int(v) for v in last)

    def script(source):
        session.put(source.encode() + b"\n", "/Temporary/crop_ask.lua")
        return session.run("/Temporary/crop_ask.lua").decode(errors="replace")

    def crop(path):
        session.put(LAUNCH.format(args=path).encode(), "/Temporary/photolaunch.lua")
        mark = len(guest.seen)
        session.run("/Temporary/photolaunch.lua")
        wait(r"photo: picture at", mark, "%s shown" % path)
        mark = len(guest.seen)
        guest.sendkey("c")
        wait(r"photo: cropping", mark, "the crop")
        return frame(mark, "the frame")

    def close():
        mark = len(guest.seen)
        session.put(CLOSE.encode(), "/Temporary/photoclose.lua")
        session.run("/Temporary/photoclose.lua")
        wait(r"wm: closed Photo", mark, "the window closed")

    def drag(x0, y0, x1, y1):
        mark = len(guest.seen)

        for x, y, button in ((x0, y0, None), (x0, y0, True), ((x0 + x1) // 2, (y0 + y1) // 2, None),
                             (x1, y1, None), (x1, y1, False)):
            guest.mouse_to(*R._to_tablet(x, y, width, height))
            time.sleep(0.12)
            if button is not None:
                guest.mouse_button(button)
                time.sleep(0.12)

        return frame(mark, "the frame dragged")

    def press(x, y):
        guest.mouse_to(*R._to_tablet(x, y, width, height))
        time.sleep(0.12)
        guest.mouse_button(True)
        time.sleep(0.12)
        guest.mouse_button(False)

    def shot(name):
        if os.environ.get("CROP_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["CROP_SHOT"], name), "wb") as f:
                f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        width, height, _ = R.parse_ppm(guest.screendump())

        rows = b"".join(b"\0" + b"".join(pixel(x, y) for x in range(W)) for y in range(H))
        scene = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0))
                 + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))
        session.put(scene, SCENE)

        # ---- The frame, by its corners ---------------------------------------
        x, y, w, h = crop(SCENE)
        said["whole"] = (x, y, w, h)
        check((w, h) == (W, H), "the frame begins as %dx%d, not the whole picture" % (w, h))
        drag(x + w, y + h, x + w - 100, y + h - 60)
        fx, fy, fw, fh = drag(x, y, x + 40, y + 30)
        said["dragged"] = (fx - x, fy - y, fw, fh)
        left, top = fx - x, fy - y
        check(abs(left - 40) <= 3 and abs(top - 30) <= 3 and abs(fw - 460) <= 6 and abs(fh - 310) <= 6,
              "two corners dragged made %r" % (said["dragged"],))

        _, _, px = R.pixel_reader(guest.screendump())
        for dx, dy in ((60, 50), (200, 150), (fw - 50, fh - 40)):
            check(bytes(px(fx + dx, fy + dy)) == pixel(left + dx, top + dy),
                  "the picture in the frame at %d,%d is %r" % (dx, dy, tuple(px(fx + dx, fy + dy))))
        shot("frame")

        drag(fx + fw, fy + fh // 2, fx + fw - 90, fy + fh // 2)

        if control != "--no-undo":
            mark = len(guest.seen)
            guest.sendkey("ctrl-z")
            check(frame(mark, "the frame before") == (fx, fy, fw, fh), "Ctrl Z did not bring the frame back")
            mark = len(guest.seen)
            guest.sendkey("ctrl-shift-z")
            check(frame(mark, "the frame again") != (fx, fy, fw, fh), "Shift Ctrl Z did nothing")
            mark = len(guest.seen)
            guest.sendkey("ctrl-z")
            check(frame(mark, "the frame before, again") == (fx, fy, fw, fh), "a second Ctrl Z")

        mark = len(guest.seen)
        guest.sendkey("ctrl-s")
        wait(r"photo: saved %s" % re.escape(COPY), mark, "the copy saved")
        wait(r"photo: showing %s, " % re.escape(COPY), mark, "the copy shown")
        copy = session.get("\"%s\"" % COPY)
        size = struct.unpack(">II", copy[16:24])
        said["copy"] = size
        off = 1 if control == "--beside" else 0
        want = b"".join(pixel(left + off + i, top + j) for j in range(fh) for i in range(fw))
        check(size == (fw, fh) and rgb(copy) == want,
              "the copy is %r, or not the frame's pixels at %d,%d" % (size, left, top))
        check(session.get(SCENE) == scene, "the original changed")
        kept = script("local a = fs.getattr('%s') print('KEPT', a['photo:original'], a['photo:crop'], "
                      "a['photo:angle'])" % COPY)
        check(re.search(r"KEPT\s+scene\.png\s+\S+ \S+ %d %d\s+0\.0" % (fw, fh), kept), "its attributes: %r" % kept)
        shot("saved")
        close()

        # ---- Escape asks -------------------------------------------------------
        x, y, w, h = crop(SCENE)
        drag(x + w, y + h, x + w - 100, y + h - 60)
        # Square, the third row of the panel, in a window opened at 110, 70.
        mark = len(guest.seen)
        press(1140, 240)
        square = frame(mark, "the square frame")
        said["square"] = square[2:]
        check(square[2] == square[3] and square[2] > 300, "Square made %r" % (square,))
        mark = len(guest.seen)
        guest.sendkey("esc")
        wait(r"photo: asking before the crop is lost", mark, "the question")
        time.sleep(0.5)
        shot("asking")
        guest.sendkey("esc")
        time.sleep(0.5)
        check("photo: crop closed" not in guest.seen[mark:], "Cancel lost the frame")
        mark = len(guest.seen)
        guest.sendkey("esc")
        wait(r"photo: asking before the crop is lost", mark, "the question again")
        time.sleep(0.5)
        press(855, 410)
        wait(r"photo: crop closed", mark, "the crop left by Discard")
        close()
        listing = script("for _, e in ipairs(use('/Kosmos/Libraries/files.lua').entries('/Home')) do "
                         "print('HAS', e.name) end")
        check(listing.count("(edited)") == 1, "what is in /Home after Escape: %r" % listing[-300:])

        # ---- A photograph, turned and straightened -----------------------------
        work = scratch.directory("cropjpeg")
        os.makedirs(work, exist_ok=True)
        thumb = E.sips_jpeg(work, "thumb", E.png(16, 8, lambda i, j: E.GREEN))
        tiff = E.full_tiff(False, thumb)
        tiff = tiff[0] if isinstance(tiff, tuple) else tiff
        body = E.sips_jpeg(work, "camera", E.png(960, 640, lambda i, j: (i * 255 // 960, j * 255 // 640, 90)))
        session.put(E.with_app1(E.without_app1(body), tiff), CAMERA)
        crop(CAMERA)
        mark = len(guest.seen)
        guest.sendkey("ctrl-bracket_right")
        turned = frame(mark, "the picture turned")
        check(turned[2] < turned[3], "turned, the frame is %r" % (turned,))

        for _ in range(24):
            guest.sendkey("right")

        time.sleep(1)
        tilted = frame(mark, "the picture straightened")
        said["tilted"] = tilted[2:]
        shot("tilted")
        mark = len(guest.seen)
        guest.sendkey("ctrl-s")
        wait(r"photo: saved %s" % re.escape(CAMERA_COPY), mark, "the photograph's copy")
        wait(r"photo: showing %s, " % re.escape(CAMERA_COPY), mark, "the photograph's copy shown")
        copy = session.get("\"%s\"" % CAMERA_COPY)
        kept = script("local a = fs.getattr('%s') print('KEPT', a['photo:angle'], a['photo:orientation'], "
                      "a['photo:crop'])\nlocal f = use('/Kosmos/Libraries/pictures.lua').facts('%s') "
                      "print('FACTS', f.model, f.orientation)" % (CAMERA_COPY, CAMERA_COPY))
        m = re.search(r"KEPT\s+2\.4\s+6\s+\S+ \S+ (\d+) (\d+)", kept)
        check(m is not None, "the photograph's attributes: %r" % kept)
        check(re.search(r"FACTS\s+X-T5\s+1", kept), "the camera's facts in the copy: %r" % kept)

        if m:
            w, h = int(m.group(1)), int(m.group(2))
            px = rgb(copy) if copy[:2] != b"\xff\xd8" else subprocess.run(
                ["ffmpeg", "-loglevel", "error", "-f", "jpeg_pipe", "-i", "-", "-f", "rawvideo",
                 "-pix_fmt", "rgb24", "-"], input=copy, check=True, capture_output=True).stdout
            said["photograph"] = (w, h)
            check(len(px) == w * h * 3 and 560 < w < 640 and 900 < h < 960 and h > w,
                  "the photograph's copy is %dx%d in %d bytes" % (w, h, len(px)))
            # Turned a quarter to the right, red runs down and green to the left.
            a, b = px[(h // 8 * w + w // 2) * 3:][:3], px[(h * 7 // 8 * w + w // 2) * 3:][:3]
            c, d = px[(h // 2 * w + w // 8) * 3:][:3], px[(h // 2 * w + w * 7 // 8) * 3:][:3]
            check(b[0] - a[0] > 150 and c[1] - d[1] > 150 and all(abs(p[2] - 90) < 12 for p in (a, b, c, d)),
                  "its colours are %r" % ([tuple(p) for p in (a, b, c, d)],))
        close()
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    print("photocrop: %r" % said)

    if control:
        print("photocrop: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                            else "passed, and a control must fail"))
        return 0 if fails else 1

    for f in fails:
        print("FAIL: " + f)

    if fails:
        print("\n".join(l for l in seen.splitlines() if "photo" in l or "crop" in l)[-3000:])
        return 1

    print("PASS: photocrop - the frame dragged and taken back, the copy's pixels, Escape, a photograph "
          "turned and straightened")
    return 0


if __name__ == "__main__":
    sys.exit(main())

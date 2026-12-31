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
  - the copy, cropped again, begins from the original and its own frame: Save
    writes over it, a lossless turn turns its frame, Reset and Save give the
    whole original, Save As Copy writes a JPEG, and Replace Original puts the
    result under the original's name with the original in the Trash;
  - a JPEG with a camera's EXIF, turned and straightened: the copy is inside
    the picture, keeps the camera's name, is upright, and opens again.

Controls: `--beside` looks for the frame one column along, and `--no-undo`
leaves the third drag in; each must fail.

Usage: run_photocrop.py IMAGE APPS [control]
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
from run_photos import CLOSE, LAUNCH, LUA, chunk, rgb   # noqa: E402

W, H = 600, 400
SCENE, COPY = "/Home/Photos/scene.png", "/Home/Photos/scene (edited).png"
CAMERA, CAMERA_COPY = "/Home/Photos/camera.jpg", "/Home/Photos/camera (edited).jpg"
MENU_REPLACE = (985, 232)      # its row, in the window's menu
PICTURE = re.compile(r"photo: picture at (\d+),(\d+) (\d+)x(\d+) from 0,0")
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
        """Presses the place that is x, y when the window opened at 110, 70.
        A picture is centred 590, 351 into the window, wherever that is."""
        px, py, pw, ph = (int(v) for v in PICTURE.findall(guest.seen)[-1])
        x += px + pw // 2 - 590 - 110
        y += py + ph // 2 - 351 - 70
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
        # Square, the third row of the panel.
        mark = len(guest.seen)
        press(1140, 240)
        square = frame(mark, "the square frame")
        said["square"] = square[2:]
        check(square[2] == square[3] and square[2] > 300, "Square made %r" % (square,))
        mark = len(guest.seen)
        guest.sendkey("esc")
        wait(r"photo: asking before losing the edit", mark, "the question")
        time.sleep(0.5)
        shot("asking")
        guest.sendkey("esc")
        time.sleep(0.5)
        check("photo: edit closed" not in guest.seen[mark:], "Cancel lost the frame")
        mark = len(guest.seen)
        guest.sendkey("esc")
        wait(r"photo: asking before losing the edit", mark, "the question again")
        time.sleep(0.5)
        press(855, 410)
        wait(r"photo: edit closed", mark, "the crop left by Discard")
        close()
        listing = script("for _, e in ipairs(use('/Kosmos/Libraries/files.lua').entries('/Home/Photos')) do "
                         "print('HAS', e.name) end")
        check(listing.count("(edited)") == 1, "what is in /Home after Escape: %r" % listing[-300:])

        # ---- The copy again, by its original --------------------------------------
        def again(what):
            mark = len(guest.seen)
            guest.sendkey("c")
            wait(r"photo: cropping %s again, for %s" % (re.escape(SCENE), re.escape(COPY)), mark, what)
            return frame(mark, what)

        def saved(what, to=COPY, key="ctrl-s"):
            mark = len(guest.seen)
            guest.sendkey(key)
            wait(r"photo: saved %s" % re.escape(to), mark, what)
            wait(r"photo: picture at", mark, what + ", shown")

        def cut(l, t, w, h):
            return b"".join(pixel(l + i, t + j) for j in range(h) for i in range(w))

        def copy_is(want, size, what):
            data = session.get("\"%s\"" % COPY)
            got = struct.unpack(">II", data[16:24])
            check(got == size and rgb(data) == want, "%s: the copy is %r, not %r, or not its pixels" % (what, got, size))

        session.put(LAUNCH.format(args='"%s"' % COPY).encode(), "/Temporary/photolaunch.lua")
        mark = len(guest.seen)
        session.run("/Temporary/photolaunch.lua")
        wait(r"photo: picture at", mark, "the copy opened")
        check(again("the copy cropped again")[2:] == (fw, fh), "the frame did not come back")
        x, y, w, h = frame(mark, "the frame again")
        check((x, y) == (fx, fy), "the frame came back at %d,%d, not %d,%d" % (x, y, fx, fy))
        _, _, px = R.pixel_reader(guest.screendump())
        check(bytes(px(x + 60, y + 50)) == pixel(left + 60, top + 50), "the original is not under the frame")
        shot("again")
        nx, ny, nw, nh = drag(x + w, y + h // 2, x + w - 100, y + h // 2)
        check((nx, ny, nh) == (x, y, h) and nw < w - 80, "the side dragged made %r" % ((nx, ny, nw, nh),))
        saved("the copy saved over")
        copy_is(cut(left, top, nw, nh), (nw, nh), "Save")

        # Turned with nothing lost, and its frame with it.
        mark = len(guest.seen)
        guest.sendkey("ctrl-bracket_right")
        wait(r"photo: turned %s right" % re.escape(COPY), mark, "the copy turned")
        time.sleep(0.5)
        _, _, w, h = again("the turned copy cropped again")
        # The view shows it smaller, so its shape and not its size.
        check(abs(w / h - nh / nw) < 0.01, "the frame did not turn with the copy: %dx%d" % (w, h))

        # Reset in the panel is the whole original again.
        press(1140, 603)
        time.sleep(0.5)
        shot("reverted")
        saved("the copy saved whole")
        copy_is(cut(0, 0, W, H), (W, H), "Revert and Save")

        # Save As Copy, as a JPEG.
        x, y, w, h = again("the copy cropped a third time")
        drag(x + w, y + h, x + w - 100, y + h - 60)
        mark = len(guest.seen)
        guest.sendkey("ctrl-shift-s")
        wait(r"wm: window Save at ", mark, "the Save window")
        time.sleep(0.5)
        shot("saveas")
        guest.sendkey("ctrl-a")
        for key in ("o", "t", "h", "e", "r", "dot", "j", "p", "g"):
            guest.sendkey(key)
            time.sleep(0.05)
        mark = len(guest.seen)
        guest.sendkey("ret")
        wait(r"photo: saved /Home/Photos/other\.jpg", mark, "the other copy")
        wait(r"photo: showing /Home/Photos/other\.jpg, ", mark, "the other copy shown")
        check(session.get("/Home/Photos/other.jpg")[:2] == b"\xff\xd8", "other.jpg is no JPEG")

        # Replace Original, from its own copy.
        script("fs.setattr('%s', { ['user:note'] = 'kept' })" % SCENE)
        mark = len(guest.seen)
        guest.sendkey("c")
        wait(r"photo: cropping %s again, for /Home/Photos/other\.jpg" % re.escape(SCENE), mark, "other.jpg cropped")
        x, y, w, h = frame(mark, "its frame")
        press(1186, 92)
        time.sleep(0.8)
        shot("menu")
        mark = len(guest.seen)
        press(*MENU_REPLACE)
        wait(r"photo: replaced %s" % re.escape(SCENE), mark, "the original replaced")
        data = session.get(SCENE)
        check(rgb(data) == cut(0, 0, w, h) and struct.unpack(">II", data[16:24]) == (w, h),
              "the replaced original is not the frame's pixels")
        check(session.get("/Home/Desktop/Trash/scene.png") == scene, "the original is not in the Trash, whole")
        after = script("local a = fs.getattr('%s') print('NOTE', a['user:note'], a['photo:original'], "
                       "fs.getattr('/Home/Photos/other.jpg') == nil)\n"
                       "for _, e in ipairs(use('/Kosmos/Libraries/files.lua').entries('/Home/Photos')) do "
                       "print('HAS', e.name) end" % SCENE)
        check(re.search(r"NOTE\s+kept\s+nil\s+true", after), "after Replace Original: %r" % after[-400:])
        check(".saving" not in after, "a file was left behind: %r" % after[-400:])

        # The copy's original is another picture now, so the copy is cropped itself.
        session.put(LAUNCH.format(args='"%s"' % COPY).encode(), "/Temporary/photolaunch.lua")
        close()
        mark = len(guest.seen)
        session.run("/Temporary/photolaunch.lua")
        wait(r"photo: picture at", mark, "the copy opened again")
        guest.sendkey("c")
        wait(r"photo: cropping %s\r?\n" % re.escape(COPY), mark, "the copy cropped as itself")
        close()

        # ---- A picture in /Home itself: only it, by a path
        # longer than 63 characters, and where a copy goes is asked
        root = "/Home/root-of-a-path-that-is-longer-than-sixty-three-characters-in-all.png"
        session.put(scene, root)
        mark = len(guest.seen)
        x, y, w, h = crop(root)
        guest.sendkey("esc")
        wait(r"photo: edit closed", mark, "the edit left")
        guest.sendkey("ctrl-bracket_right")
        wait(r"photo: turned /Home/root-of-a-path-that-is-longer-than-sixty-three-characters-in-all\.png right", mark, "it turned")
        time.sleep(1)
        guest.sendkey("ctrl-bracket_left")
        wait(r"photo: turned /Home/root-of-a-path-that-is-longer-than-sixty-three-characters-in-all\.png left", mark, "it turned back")
        time.sleep(1)
        mark = len(guest.seen)
        guest.sendkey("c")
        x, y, w, h = frame(mark, "its frame")
        drag(x + w, y + h, x + w - 100, y + h - 60)
        guest.sendkey("ctrl-s")
        wait(r"panel: save at ", mark, "the Save window for its copy")
        time.sleep(1)
        guest.sendkey("ret")
        wait(r"photo: saved /Home/root-of-a-path-that-is-longer-than-sixty-three-characters-in-all \(edited\)\.png", mark, "its copy saved")
        time.sleep(1.5)
        mark = len(guest.seen)
        guest.sendkey("c")
        wait(r"photo: cropping /Home/root-of-a-path-that-is-longer-than-sixty-three-characters-in-all\.png again, for /Home/root-of-a-path-that-is-longer-than-sixty-three-characters-in-all \(edited\)\.png", mark, "its copy cropped")
        frame(mark, "the copy's frame")
        press(1186, 92)
        time.sleep(0.8)
        mark = len(guest.seen)
        press(*MENU_REPLACE)
        wait(r"photo: replaced /Home/root-of-a-path-that-is-longer-than-sixty-three-characters-in-all\.png", mark, "the one in /Home replaced")
        left = script("for _, at in ipairs({ '/Home', '/Home/Library/photo' }) do "
                      "print('LEFT', table.concat(fs.list(at) or {}, ' ')) end")
        check("root-of-a-path-that-is-longer-than-sixty-three-characters-in-all.png" in left and "(edited)" not in left and ".saving" not in left and ".turning" not in left,
              "after replacing it: %r" % left[-300:])
        close()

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

        # Two letters and four arrows at once: fourteen bytes, and an answer
        # holds twelve events, so an arrow lies across its end. Cut there,
        # its first byte was read as Escape.
        typed = len(guest.seen)
        script('fs.send("/Running/wm", { type = "launch", program = "keys", args = "--together zz%s" })'
               % ("\\\\>\\\\<" * 2))
        wait(r"keys: 14 bytes together, taken", typed, "the arrows typed at once")
        time.sleep(2)
        check("photo: asking" not in guest.seen[mark:], "a burst of arrows was read as Escape")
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

        mark = len(guest.seen)
        guest.sendkey("c")
        wait(r"photo: cropping %s again, for %s" % (re.escape(CAMERA), re.escape(CAMERA_COPY)), mark,
             "the photograph's copy cropped again")
        check(frame(mark, "its frame")[2:] == tilted[2:], "the photograph's frame did not come back")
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

    print("PASS: photocrop - the frame dragged and taken back, the copy's pixels, Escape, the copy "
          "edited again, reverted, saved as and put in the original's place, a photograph "
          "turned and straightened")
    return 0


if __name__ == "__main__":
    sys.exit(main())

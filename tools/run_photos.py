#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Photo Viewer, V1 to V3 (`docs/photos.md` 6): a folder browsed, zoomed and
moved, a photograph upright, full screen and the slideshow.

One boot. The pictures are made here, from known pixels, and put in
`/Temporary` over Telnet; none of anybody's photographs is used.

  - **The folder**: five PNGs, 1600 by 1200, each a gradient - red is the
    column, green the row, both modulo 256 - over a blue of its own, 40 for
    the first and 200 for the fifth. Photo Viewer opens the first and Right
    steps through them; each is held to its blue at the picture's middle,
    which a picture shrunk to fit keeps whatever it averages.
  - **Actual Size** (Ctrl 0): one pixel held exactly, from where the window
    says the picture landed ("photo: picture at X,Y WxH from SX,SY").
  - **A drag of 10 pixels** moves the picture, and the same screen point
    then shows the column 10 along.
  - **Delete**: four pictures left in the folder, the fifth in the Trash.
  - **Upright**: a JPEG stored as a camera turned a quarter right stores
    it, with Orientation 6 (`tools/exif_fixtures.py`); its top left is red.
  - **Full screen** covers the screen; **the slideshow** shows three
    pictures in order, waited for by the "photo: showing" lines; **paused**,
    it does not move on in the same wait.

  - **A PNG turned** on the disk, its size swapped, every pixel where a
    quarter turn puts it, its text and its attribute kept, and no spare file
    left. Without APPS there is no media image: Photo Viewer still opens and
    turns a JPEG, and leaves the PNG alone.

Controls, each of which must fail its check:

  --reverse              the folder written so its order by name is the
                         reverse of its blues: the order check fails
  --no-pan               the drag left out: the pan check fails
  --ignore-orientation   the JPEG's tag rewritten to 1: the upright check
                         fails
  --no-pause             Space left out: the paused check fails
  --wrong-way            the PNG turned left: its pixels are not where a
                         turn to the right puts them

Usage: run_photos.py IMAGE [APPS] [control]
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
import scratch
import run_servers as S

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import exif_fixtures as E           # noqa: E402 - the JPEG fixtures' writer

PW, PH = 1600, 1200
BLUES = [40, 80, 120, 160, 200]
DIR = "/Temporary/photos"
TURNED = "/Temporary/turned/turned.jpg"
TAGGED = "/Home/Photos/tagged.jpg"
PLAIN = "/Home/Photos/plain.jpg"
PICTURE = "/Home/Photos/picture.png"
SLIDE = 3                           # seconds a slide


def chunk(tag, body):
    return (struct.pack(">I", len(body)) + tag + body
            + struct.pack(">I", zlib.crc32(tag + body) & 0xffffffff))


def gradient_png(blue):
    """PW by PH: red the column, green the row, modulo 256, over `blue`.

    Every row with PNG's Sub filter, so each is its first pixel and then
    the same step - one more red - PW - 1 times: a few kilobytes to put over
    Telnet, where the plain rows were 700."""
    step = b"\x01\x00\x00" * (PW - 1)
    rows = b"".join(b"\x01" + bytes([0, y % 256, blue]) + step for y in range(PH))

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", PW, PH, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def turned_jpeg(ignore):
    """The 64 by 32 picture stored turned (Orientation 6); with `ignore`, the
    same bytes with the tag saying 1."""
    work = scratch.directory("turned")
    w, h, pixel = E.stored(6)
    body = E.sips_jpeg(work, "turned", E.png(w, h, pixel))

    tiff, _ = E.orientation_tiff(False, 1 if ignore else 6)
    return E.with_app1(body, tiff)


HERE = os.path.dirname(os.path.abspath(__file__))
LUA = os.path.join(os.path.dirname(HERE), "build", "host", "lua")

LAUNCH = ('local r = fs.send("/Running/wm", {{ type = "launch", program = "photo", '
          'args = {args!r} }})\nprint("PHOTOLAUNCH " .. tostring(r and r.ok))\n')

CLOSE = ('local wm = use("/Kosmos/Libraries/wmproto.lua")\n'
         'for _, w in ipairs((wm.windows() or {}).windows or {}) do\n'
         '  if tostring(w.title):match("^Photo") then\n'
         '    fs.send("/Running/wm", { type = "close", window = w.handle })\n'
         '  end\n'
         'end\n'
         'print("PHOTOCLOSED")\n')

AT = re.compile(r"photo: picture at (-?\d+),(-?\d+) (\d+)x(\d+) from (\d+),(\d+), (\d+)%")


def rgb(png):
    """The PNG's pixels as ffmpeg reads them, three bytes each."""
    return subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "png_pipe", "-i", "-", "-f",
                           "rawvideo", "-pix_fmt", "rgb24", "-"], input=png, check=True,
                          capture_output=True).stdout


def lua_quote(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = next((a for a in sys.argv[1:] if a.startswith("--")), None)
    fails, said = [], {}
    telnet, web = scratch.port(), scratch.port()

    def check(ok, what):
        if not ok:
            fails.append(what)

    # A disk, since a file there is turned in place and one in memory is not.
    disk = os.path.join(scratch.directory("photos"), "disk.img")
    apps = next((a for a in sys.argv[2:] if not a.startswith("--")), None)
    pairs = []

    if apps:
        import installed

        pairs = [p for p in installed.player_pairs("x86_64" if "x86_64" in image else "aarch64", apps)
                 if "/Media/" in p]
        if not any(p.endswith("/media.elf") for p in pairs):
            print("FAIL: no media.elf in %s - `make apps` builds it" % apps)
            return 1

    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "256"] + pairs, check=True,
                   capture_output=True, cwd=os.path.dirname(HERE))
    os.environ["KOSMOS_DISK"] = disk
    importlib.reload(R)
    guest = S.boot(image, telnet, web)

    def wait(pattern, since, what, seconds=40):
        """The first match of `pattern` in what the guest said after `since`."""
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            m = re.search(pattern, guest.seen[since:])

            if m and "\n" in guest.seen[since + m.end():]:
                return m

            time.sleep(0.05)

        raise R.Failure("the guest never said %s within %ds.\n%s"
                        % (what, seconds, guest.seen[since:][-1500:]))

    def last_at(since):
        found = AT.findall(guest.seen[since:])
        return tuple(int(v) for v in found[-1]) if found else None

    def wait_at(since, what, seconds=30):
        wait(AT.pattern, since, what, seconds)
        # The last of them, once a quarter of a second passes with no other.
        quiet, last = time.monotonic(), last_at(since)

        while time.monotonic() - quiet < 0.25:
            time.sleep(0.05)
            now = last_at(since)

            if now != last:
                last, quiet = now, time.monotonic()

        return last

    def screen():
        return R.pixel_reader(guest.screendump())

    def launch(args):
        mark = len(guest.seen)
        session.put(LAUNCH.format(args=args).encode(), "/Temporary/photolaunch.lua")
        session.run("/Temporary/photolaunch.lua")
        return mark

    def close():
        mark = len(guest.seen)
        session.put(CLOSE.encode(), "/Temporary/photoclose.lua")
        session.run("/Temporary/photoclose.lua")
        deadline = time.monotonic() + 15

        while "wm: closed Photo" not in guest.seen[mark:] and time.monotonic() < deadline:
            time.sleep(0.1)

    def script(source):
        """What a line of Lua prints, run in the guest."""
        session.put(source.encode() + b"\n", "/Temporary/photo_ask.lua")
        return session.run("/Temporary/photo_ask.lua")

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        session.run("mkdir " + DIR)
        session.run("mkdir /Temporary/turned")

        # The folder: p1 to p5, each with its blue - or, the control, the
        # names the other way round.
        for i, blue in enumerate(BLUES):
            n = (len(BLUES) - i) if control == "--reverse" else (i + 1)
            session.put(gradient_png(blue), "%s/p%d.png" % (DIR, n))

        session.put(b"not a picture\n", DIR + "/notes.txt")
        session.put(turned_jpeg(control == "--ignore-orientation"), TURNED)

        # ---- V1: the folder, in order -------------------------------------
        mark = launch(DIR + "/p1.png")
        wait(r"photo: folder %s, (\d+) pictures, 1 of \d+" % re.escape(DIR), mark,
             "the folder read")
        found = re.search(r"photo: folder [^,]+, (\d+) pictures", guest.seen[mark:])
        said["pictures"] = int(found.group(1))
        check(said["pictures"] == 5, "the folder holds %r pictures, not 5 (notes.txt "
              "must be left out)" % said["pictures"])

        at = wait_at(mark, "where the first picture landed")
        width, height, _ = R.parse_ppm(guest.screendump())
        said["screen"] = (width, height)
        order = []

        for i in range(len(BLUES)):
            x, y, w, h = at[0], at[1], at[2], at[3]
            until = time.monotonic() + 5

            # The app says where a picture goes before the screen shows it.
            while True:
                _, _, px = screen()
                blue = px(x + w // 2, y + h // 2)[2]

                if abs(blue - BLUES[i]) <= 3 or time.monotonic() > until:
                    break

                time.sleep(0.2)

            order.append(blue)

            if i + 1 < len(BLUES):
                mark = len(guest.seen)
                guest.sendkey("right")
                wait(r"photo: showing %s/p%d\.png" % (re.escape(DIR), i + 2), mark,
                     "picture %d shown" % (i + 2))
                at = wait_at(mark, "where picture %d landed" % (i + 2))

        said["blues"] = order
        check(all(abs(b - want) <= 3 for b, want in zip(order, BLUES)),
              "the pictures' blues in Right's order are %r, not %r" % (order, BLUES))

        # ---- Actual Size: one pixel exactly -------------------------------
        mark = len(guest.seen)
        guest.sendkey("ctrl-0")
        wait(r"photo: zoom 100%", mark, "Actual Size")
        at = wait_at(mark, "the picture at 100%")
        x, y, w, h, sx, sy, pct = at
        said["actual"] = at
        check(pct == 100, "Ctrl 0 left the picture at %d%%" % pct)

        _, _, px = screen()
        probe = (x + w // 2, y + h // 2)
        want = ((sx + w // 2) % 256, (sy + h // 2) % 256, BLUES[-1])
        got = px(*probe)
        said["pixel at 100%"] = (got, want)
        check(tuple(got) == want, "at Actual Size the screen at %r is %r, not %r"
              % (probe, tuple(got), want))

        # ---- A drag of 10 pixels moves it ----------------------------------
        if control != "--no-pan":
            mark = len(guest.seen)
            ax, ay = R._to_tablet(probe[0], probe[1], width, height)
            bx, by = R._to_tablet(probe[0] + 10, probe[1], width, height)
            guest.mouse_to(ax, ay)
            time.sleep(0.2)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_to(bx, by)
            time.sleep(0.3)
            guest.mouse_button(False)
            time.sleep(0.3)
            wait_at(mark, "where the dragged picture landed")

        time.sleep(0.5)
        _, _, px = screen()
        moved = px(*probe)
        said["pixel after the drag"] = tuple(moved)
        check(moved[0] == (got[0] - 10) % 256 and moved[1] == got[1],
              "a drag of 10 to the right should show the column 10 before: %r then %r"
              % (tuple(got), tuple(moved)))

        # ---- Delete: four left, the fifth in the Trash ---------------------
        mark = len(guest.seen)
        guest.sendkey("delete")
        m = wait(r"photo: moved (\S+) to the Trash as (.+)", mark, "the picture trashed")
        trashed_as = m.group(2).strip()
        listing = session.run("ls " + DIR).decode(errors="replace")
        left = sorted(set(re.findall(r"p\d\.png", listing)))
        said["left"] = left
        check(len(left) == 4, "the folder holds %r after Delete, not four pictures" % left)

        # ---- A picture still being written has its thumbnail once it is whole --
        late, whole = DIR + "/p9.png", gradient_png(90)
        mark = len(guest.seen)
        session.put(whole[:len(whole) // 2], late)
        wait(r"photo: folder changed, 5 pictures", mark, "half a picture noticed")
        time.sleep(1)
        check("thumbnail 88x60 of " + late not in guest.seen[mark:], "half a picture had a thumbnail")
        mark = len(guest.seen)
        session.put(whole, late)
        wait(r"ui: thumbnail 88x60 of %s, " % re.escape(late), mark, "the whole picture's thumbnail")
        mark = len(guest.seen)
        session.run("rm " + late)
        wait(r"photo: folder changed, 4 pictures", mark, "the late picture gone")
        trash = session.run("ls /Home/Desktop/Trash").decode(errors="replace")
        check(os.path.basename(trashed_as) in trash,
              "%s is not in the Trash: %r" % (trashed_as, trash[-300:]))

        close()

        # ---- A picture elsewhere in /Home: a person lets it change that folder ------
        session.run("mkdir /Home/Downloads")
        session.put(gradient_png(60), "/Home/Downloads/one.png")
        mark = launch("/Home/Downloads/one.png")
        wait(r"photo: showing /Home/Downloads/one\.png", mark, "the downloaded picture shown")
        wait_at(mark, "where it landed")
        session.put(gradient_png(70), "/Home/Downloads/two.png")
        wait(r"photo: folder changed, 2 pictures", mark, "the second one noticed")
        guest.sendkey("right")
        wait(r"photo: showing /Home/Downloads/two\.png", mark, "the second one shown")

        for button in (0, 1):
            time.sleep(1)
            mark = len(guest.seen)
            guest.sendkey("delete")
            m = wait(r"filepanel: asks at (\d+),(\d+) and (\d+),(\d+)", mark, "the question")
            wx, wy = [(int(a), int(b)) for a, b in
                      re.findall(r"wm: window Photo Viewer at (\d+),(\d+) ", guest.seen)][-1]
            time.sleep(1)
            with open(os.path.join("build", "x86_64", "kosmos-photos-allow.ppm"), "wb") as f:
                f.write(guest.screendump())
            guest.mouse_to(*R._to_tablet(wx + int(m.group(1 + 2 * button)), wy + 46 + int(m.group(2 + 2 * button)),
                                         width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.1)
            guest.mouse_button(False)

            if button == 0:
                time.sleep(1)
                check("photo: moved" not in guest.seen[mark:]
                      and "two.png" in session.run("ls /Home/Downloads").decode(errors="replace"),
                      "it deleted a picture a person did not let it change")

        wait(r"photo: moved /Home/Downloads/two\.png to the Trash as ", mark, "the picture trashed")
        close()

        # ---- V2: upright ------------------------------------------------------
        mark = launch(TURNED)
        m = wait(r"photo: showing %s, (\d+) × (\d+)" % re.escape(TURNED), mark, "the JPEG")
        said["turned size"] = (int(m.group(1)), int(m.group(2)))
        at = wait_at(mark, "where the JPEG landed")
        _, _, px = screen()
        x, y = at[0], at[1]
        corners = [tuple(px(x + 16, y + 8)), tuple(px(x + 48, y + 8))]
        said["turned corners"] = corners

        def near(c, want):
            return all(abs(a - b) <= 40 for a, b in zip(c, want))

        check(said["turned size"] == (64, 32) and near(corners[0], (255, 0, 0))
              and near(corners[1], (0, 255, 0)),
              "the turned JPEG is %r with %r at its top corners, not 64 x 32 with red "
              "and green" % (said["turned size"], corners))

        # ---- Turned: Ctrl ], its tag rewritten and nothing else ---------------
        before = session.get(TURNED)
        mark = len(guest.seen)
        guest.sendkey("ctrl-bracket_right")
        m = wait(r"photo: showing %s, (\d+) × (\d+)" % re.escape(TURNED), mark, "the JPEG turned")
        said["right"] = (int(m.group(1)), int(m.group(2)))
        at = wait_at(mark, "where the turned JPEG landed")
        _, _, px = screen()
        x, y = at[0], at[1]
        # A quarter to the right: blue, which was bottom left, is top left,
        # and red top right.
        corners = [tuple(px(x + 8, y + 16)), tuple(px(x + 24, y + 16))]
        said["right corners"] = corners
        check(said["right"] == (32, 64) and near(corners[0], (0, 0, 255))
              and near(corners[1], (255, 0, 0)),
              "Ctrl ] left the JPEG %r with %r at its top corners, not 32 x 64 with blue "
              "and red" % (said["right"], corners))
        after = session.get(TURNED)
        changed = [i for i, (a, b) in enumerate(zip(before, after)) if a != b]
        said["bytes changed"] = len(changed)
        check(len(before) == len(after) and len(changed) == 1,
              "turning the JPEG changed %d bytes of %d, and its length to %d - not its "
              "orientation alone" % (len(changed), len(before), len(after)))
        close()

        # On the disk: one with its tag, turned in place, and one with no
        # EXIF, which is given one in front of the same picture.
        plain = E.without_app1(before)

        for path, was, key in ((TAGGED, before, "ctrl-bracket_left"),
                               (PLAIN, plain, "ctrl-bracket_right")):
            session.put(was, path)
            mark = launch(path)
            wait_at(mark, "where %s landed" % path)
            mark = len(guest.seen)
            guest.sendkey(key)
            m = wait(r"photo: turned (\S+) \w+, orientation (\d)", mark, "%s turned" % path)
            now = session.get(path)
            said[os.path.basename(path)] = (m.group(2), len(now) - len(was))

            if was is before:
                check(m.group(2) == "1" and len(now) == len(was)
                      and sum(a != b for a, b in zip(was, now)) == 1,
                      "%s on the disk: orientation %s, %d bytes from %d"
                      % (path, m.group(2), len(now), len(was)))
            else:
                extra = len(now) - len(was)
                at = next((i for i, (a, b) in enumerate(zip(was, now)) if a != b), 0)
                check(m.group(2) == "6" and extra == 36 and now.endswith(was[at:])
                      and b"Exif" in now[:at + 40],
                      "%s was not given an EXIF of 36 bytes in front of its picture: %d more"
                      % (path, extra))

            wait_at(mark, "where %s landed, turned" % path)

            if os.environ.get("PHOTO_SHOT"):
                import run_gallery

                with open(os.environ["PHOTO_SHOT"], "wb") as f:
                    f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

            close()

        # A PNG: 48 by 20, every pixel its own, with a line of text in it.
        w, h = 48, 20
        rows = b"".join(b"\0" + b"".join(bytes((x * 5, y * 12, x ^ y)) for x in range(w))
                        for y in range(h))
        png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
               + chunk(b"tEXt", b"Title\0The harbour") + chunk(b"IDAT", zlib.compress(rows))
               + chunk(b"IEND", b""))
        session.put(png, PICTURE)
        script("fs.setattr('%s', { ['test:kept'] = 'yes' })" % PICTURE)
        mark = launch(PICTURE)
        wait_at(mark, "where the PNG landed")
        mark = len(guest.seen)
        guest.sendkey("ctrl-bracket_left" if control == "--wrong-way" else "ctrl-bracket_right")

        if apps:
            wait(r"photo: turned (\S+) \w+, orientation (\d)", mark, "the PNG turned")
            now = session.get(PICTURE)
            size = struct.unpack(">II", now[16:24])
            want = b"".join(bytes((y * 5, (h - 1 - x) * 12, y ^ (h - 1 - x)))
                            for y in range(w) for x in range(h))
            said["png"] = size
            check(size == (h, w) and rgb(now) == want, "the turned PNG is %r, or its pixels moved" % (size,))
            check(b"The harbour" in now, "the turned PNG lost its text")
            wait_at(mark, "where the turned PNG landed")
            left = script("print('KEPT', (fs.getattr('%s') or {})['test:kept'], "
                          "fs.getattr('%s.turning') == nil)" % (PICTURE, PICTURE))
            check(re.search(rb"KEPT\s+yes\s+true", left), "its attribute or the spare file: %r" % left)
        else:
            time.sleep(2)
            check("photo: turned" not in guest.seen[mark:] and session.get(PICTURE) == png,
                  "a PNG was changed with no Picture Kit to turn it")

        close()

        # ---- V3: full screen --------------------------------------------------
        mark = launch("--full " + DIR + "/p1.png")
        m = wait(r"photo: full screen (\d+)x(\d+)", mark, "full screen")
        said["full"] = (int(m.group(1)), int(m.group(2)))
        check(said["full"] == (width, height),
              "full screen is %r, the screen %r" % (said["full"], (width, height)))
        at = wait_at(mark, "where the full-screen picture landed")

        # It says so before the desktop has drawn the frame.
        drawn = time.monotonic() + 5

        while True:
            _, _, px = screen()

            if px(2, 2) == (0, 0, 0) or at[0] == 0 or time.monotonic() > drawn:
                break

            time.sleep(0.2)

        check(px(2, 2) == (0, 0, 0) or at[0] == 0,
              "full screen is not on black at its corner: %r" % (tuple(px(2, 2)),))
        back = len(guest.seen)
        guest.sendkey("esc")
        wait(r"photo: showing %s/p1\.png" % re.escape(DIR), back,
             "the window again after Escape")
        close()

        # ---- the slideshow, in order, then paused ---------------------------
        mark = launch("--full --play %d %s/p1.png" % (SLIDE, DIR))
        wait(r"photo: slideshow playing", mark, "the slideshow")
        shown = []
        deadline = time.monotonic() + 4 * SLIDE + 20

        while len(shown) < 3 and time.monotonic() < deadline:
            shown = re.findall(r"photo: showing %s/(p\d)\.png" % re.escape(DIR), guest.seen[mark:])
            time.sleep(0.1)

        said["slides"] = shown[:3]
        check(shown[:3] == ["p1", "p2", "p3"],
              "the slideshow showed %r, not p1, p2, p3" % shown[:3])

        if control != "--no-pause":
            pause = len(guest.seen)
            guest.sendkey("spc")
            wait(r"photo: slideshow paused", pause, "the slideshow paused")

        quiet = len(guest.seen)
        time.sleep(2 * SLIDE + 1)
        more = re.findall(r"photo: showing", guest.seen[quiet:])
        said["after pausing"] = len(more)
        check(not more, "paused, the slideshow still showed %d more" % len(more))
        guest.sendkey("esc")
        close()
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    print("photos: %r" % said)

    if control:
        if fails:
            print("photos: control %s failed as it must: %s" % (control, fails[0]))
            return 0

        print("photos: control %s passed, and a control must fail" % control)
        return 1

    if fails:
        for f in fails:
            print("FAIL: " + f)

        print("--- photo's lines ---")
        print("\n".join(l for l in seen.splitlines() if "photo" in l)[-3000:])
        return 1

    print("PASS: photos - folder order, actual size, a drag, Delete, upright, "
          "full screen, the slideshow and its pause")
    return 0


if __name__ == "__main__":
    sys.exit(main())

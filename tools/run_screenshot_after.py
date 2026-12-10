#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Screenshot S5 (`docs/screenshot.md`): what comes after the picture.

QEMU x86-64. A screenshot shows its thumbnail in the bottom right corner;
the pointer on it shows its buttons; Copy puts the picture and the file
on the clipboard, the picture at its own size; Move to Trash moves the
file into the Trash; a drag of the picture onto a Tracker window puts the
file there; a press opens Photo Viewer; left alone it goes after six
seconds. With Show Thumbnail off, the banner is posted and no thumbnail
opens.

Control, in the same run: a second capture while a thumbnail shows has no
thumbnail in it, where a screendump taken then does.

Usage: run_screenshot_after.py IMAGE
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
from run_screenshot_app import read_png                     # noqa: E402

SAVED = re.compile(r"screenshot: (/Home/Captures/\S+), (\d+)x(\d+), \d+ bytes")
THUMB = re.compile(r"screenshot: thumbnail at (\d+),(\d+) (\d+)x(\d+), Copy at (\d+),(\d+), "
                   r"Add to Backlog at (\d+),(\d+), Show in Tracker at (\d+),(\d+), "
                   r"Move to Trash at (\d+),(\d+)")
CLIP = 'local k = use("/Kosmos/Libraries/wmproto.lua").clip_kinds() or {}\n' \
       'local s = k.sizes or {}\n' \
       'print(("CLIP %s %s %s"):format(tostring(k.kinds), tostring(s.picture), tostring(s.files)))\n'
NO_THUMB = 'use("/Kosmos/Libraries/prefs.lua").open("screenshot", {}):set("thumbnail", false)\n' \
           'print("THUMBNAIL OFF")\n'


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    if R.machine(image) != "x86_64":
        print("FAIL: run_screenshot_after.py runs on x86-64 only for now")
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
        trackers = re.findall(r"wm: window Tracker at (\d+),(\d+) (\d+)x(\d+)", guest.seen)
        tracker = trackers[-1] if trackers else None

        def to(x, y):
            guest.mouse_to(*R._to_tablet(x, y, width, height))
            time.sleep(0.2)

        def press(x, y):
            to(x, y)
            guest.mouse_button(True)
            time.sleep(0.12)
            guest.mouse_button(False)
            time.sleep(0.3)

        def shoot(args=""):
            mark = len(guest.seen)
            s.put(P.LAUNCH.format(program="screenshot", args=args).encode(), "/Temporary/shot.lua")
            s.run("/Temporary/shot.lua")
            return mark, wait(SAVED, mark, "the picture saved")

        def lua(text):
            s.put(text.encode(), "/Temporary/ask.lua")
            return s.run("/Temporary/ask.lua").decode(errors="replace")

        to(40, 300)

        # The thumbnail, and its buttons while the pointer is on it.
        mark, saved = shoot()
        t = wait(THUMB, mark, "the thumbnail shown")
        tx, ty, tw, th = (int(t.group(i)) for i in range(1, 5))
        check(tx + tw <= width and ty + th <= height and tx > width // 2 and ty > height // 2,
              "the thumbnail is not in the bottom right: %d,%d %dx%d" % (tx, ty, tw, th))
        to(tx + tw // 2, ty + 40)
        wait(re.compile(r"screenshot: the pointer on the thumbnail"), mark, "the pointer on it")

        # Control: a second capture while it shows has no thumbnail in it.
        time.sleep(0.4)
        dump = guest.screendump()
        os.makedirs("build/screenshot-after", exist_ok=True)
        with open("build/screenshot-after/thumb.ppm", "wb") as f:
            f.write(dump)
        _, _, shown = R.pixel_reader(dump)
        to(40, 300)
        mark2, saved2 = shoot()
        wait(re.compile(r"screenshot: the thumbnail before put away"), mark2, "the first put away")
        _, _, second = read_png(s.get(saved2.group(1)))
        box = [(x, y) for y in range(ty + 4, ty + th - 4, 4) for x in range(tx + 4, tx + tw - 4, 4)]
        seen = sum(1 for x, y in box if shown(x, y) != second(x, y))
        said["thumb_seen"] = seen
        check(seen > 300, "the thumbnail on the screen and the capture without it agree (%d points)"
              % seen)
        _, _, before = R.pixel_reader(guest.screendump())

        # Copy: the picture and the file on the clipboard.
        t = wait(THUMB, mark2, "the second thumbnail")
        to(int(t.group(5)), int(t.group(6)))
        wait(re.compile(r"screenshot: the pointer on the thumbnail"), mark2, "the pointer on it")
        press(int(t.group(5)), int(t.group(6)))
        wait(re.compile(r"screenshot: copied, the picture and the file"), mark2, "Copy")
        clip = re.search(r"CLIP (\S+ ?\S*) (\d+|nil) (\d+|nil)", lua(CLIP))
        said["clip"] = clip.group(0) if clip else None
        check(clip and "picture" in clip.group(1) and "files" in clip.group(1)
              and clip.group(2) == str(width * height * 4)
              and clip.group(3) == str(len(saved2.group(1))),
              "the clipboard does not hold the %dx%d picture and the file: %r"
              % (width, height, said["clip"]))

        # Move to Trash.
        to(40, 300)
        mark, saved = shoot()
        t = wait(THUMB, mark, "a thumbnail for Move to Trash")
        to(int(t.group(11)), int(t.group(12)))
        wait(re.compile(r"screenshot: the pointer on the thumbnail"), mark, "the pointer on it")
        press(int(t.group(11)), int(t.group(12)))
        trashed = wait(re.compile(r"screenshot: moved to the Trash, (\S+)"), mark, "Move to Trash")
        name = os.path.basename(saved.group(1))
        listing = s.run("ls /Home/Captures").decode(errors="replace")
        check(name not in listing, "the file is still in Captures after Move to Trash")
        check(s.run("ls " + trashed.group(1)).decode(errors="replace").find("No such") < 0
              and "/Trash" in trashed.group(1), "the file is not in the Trash: %s" % trashed.group(1))

        # A drag onto a Tracker window puts the file there.
        if tracker:
            to(40, 300)
            mark, saved = shoot()
            t = wait(THUMB, mark, "a thumbnail to drag")
            name = os.path.basename(saved.group(1))
            ax, ay = int(t.group(1)) + 60, int(t.group(2)) + 60
            to(ax, ay)
            guest.mouse_button(True)
            time.sleep(0.15)
            for i in range(1, 9):
                to(ax + (int(tracker[0]) + int(tracker[2]) * 2 // 3 - ax) * i // 8,
                   ay + (int(tracker[1]) + int(tracker[3]) // 2 - ay) * i // 8)
            time.sleep(0.3)
            guest.mouse_button(False)
            wait(re.compile(r"screenshot: the file dragged"), mark, "the drag begun")
            got = wait(re.compile(r"screenshot: (the file dropped, (\d+) taken|the drop refused: [^\n]*)"),
                       mark, "the drop answered")
            said["dropped"] = got.group(1)
            check(got.group(2) == "1", "the drop onto Tracker: %s" % got.group(1))
            check(name not in s.run("ls /Home/Captures").decode(errors="replace"),
                  "Tracker took the dropped file and it is still in Captures")
            for folder in ("/Home", "/Home/Desktop", "/Home/Documents", "/Home/Photos"):
                if name in s.run("ls " + folder).decode(errors="replace"):
                    said["dropped_into"] = folder
            check("dropped_into" in said, "the dropped file is in none of the folders Tracker opens on")
        else:
            fails.append("no Tracker window at boot to drop onto")

        # A press on the picture opens Photo Viewer.
        to(40, 300)
        mark, saved = shoot()
        t = wait(THUMB, mark, "a thumbnail to press")
        press(int(t.group(1)) + 60, int(t.group(2)) + 60)
        wait(re.compile(r"screenshot: the picture opened"), mark, "the press on the picture")
        opened = wait(re.compile(r"screenshot: the picture opened with (\S+)"), mark, "the opener")
        said["opener"] = opened.group(1)
        wait(re.compile(r"wm: launched %s -> true" % re.escape(opened.group(1))), mark, "the opener started")
        check(not re.search(r"Did Not Start", guest.seen[mark:]), "the picture's opener did not start")

        # Add to Backlog and Show in Tracker start what they name.
        for group, program, said_ in ((7, "backlog", "added to Backlog"), (9, "tracker", "shown in Tracker")):
            to(40, 300)
            mark, saved = shoot()
            t = wait(THUMB, mark, "a thumbnail for " + said_)
            to(int(t.group(group)), int(t.group(group + 1)))
            wait(re.compile(r"screenshot: the pointer on the thumbnail"), mark, "the pointer on it")
            press(int(t.group(group)), int(t.group(group + 1)))
            wait(re.compile(r"screenshot: " + said_), mark, said_)
            wait(re.compile(r"wm: launched %s -> true" % program), mark, program + " started")
            if program == "backlog":
                wait(re.compile(r"wm: window Backlog at "), mark, "Backlog's window", 60)
            time.sleep(1.0)

        # Left alone, it goes after six seconds.
        to(40, 300)
        mark, saved = shoot()
        t0 = time.monotonic()
        wait(THUMB, mark, "a thumbnail to leave")
        wait(re.compile(r"screenshot: the thumbnail went"), mark, "the thumbnail going", 30)
        said["stayed_s"] = round(time.monotonic() - t0, 1)
        check(time.monotonic() - t0 >= 5.5, "the thumbnail went after %.1f s" % (time.monotonic() - t0))

        # With Show Thumbnail off: the banner, and no thumbnail.
        check("THUMBNAIL OFF" in lua(NO_THUMB), "Show Thumbnail was not turned off")
        mark, saved = shoot()
        wait(re.compile(r"screenshot: the banner posted"), mark, "the banner")
        time.sleep(1.0)
        check(not THUMB.search(guest.seen[mark:]), "a thumbnail opened with Show Thumbnail off")
        del before
    except R.Failure as e:
        fails.append(str(e))
    finally:
        guest.close()

    print("screenshot-after: %r" % said)
    if fails:
        for f in fails:
            print("FAIL: screenshot-after - " + f)
        return 1

    print("PASS: screenshot-after - the thumbnail in the bottom right with its buttons under the "
          "pointer, out of the next capture, Copy holding the picture and the file, Move to Trash, "
          "a drag onto Tracker, a press opening Photo Viewer, Add to Backlog and Show in Tracker, six seconds left alone, and the "
          "banner with Show Thumbnail off")
    return 0


if __name__ == "__main__":
    sys.exit(main())

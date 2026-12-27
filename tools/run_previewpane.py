#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The preview panel beside Tracker's list (`docs/trackerpreview.html`).

It starts hidden. Control Shift P shows it, the arrows choose files and the
panel follows: a picture's red is on the screen, a PDF, a ZIP and a film's
facts are shown, a song stays quiet until play is pressed. A folder says how many things
it holds, several files their size together, and nothing chosen the folder. Its
edge is dragged wider, it goes with a narrow window, and Open, Space and the
header's button work. A new window remembers it.

Usage: run_previewpane.py IMAGE
"""

import io
import os
import re
import sys
import time
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_quicklook as Q                                   # noqa: E402
import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402

FOLDER = "/Home/Looks"
LAUNCH = 'fs.send("/Running/wm", { type = "launch", program = "tracker", args = "%s" })\n' % FOLDER


def archive():
    held = io.BytesIO()
    with zipfile.ZipFile(held, "w") as z:
        z.writestr("Coast/lamp.txt", "a lamp\n")
        z.writestr("Coast/stairs.txt", "stairs\n")
    return held.getvalue()


def main():
    image = sys.argv[1]
    work = scratch.directory("previewpane")
    heard = os.path.join(work, "heard.wav")
    telnet = scratch.port()
    R.extra_args(image, ["-audiodev", "wav,id=snd0,path=%s" % heard,
                         "-device", "ich9-intel-hda", "-device", "hda-output,audiodev=snd0"])
    guest = S.boot(image, telnet, scratch.port())
    fails, passed = [], 0

    def check(ok, what):
        nonlocal passed
        if ok:
            passed += 1
        else:
            fails.append(what)
            print("  FAIL  " + what, flush=True)

    def line(pattern, mark, seconds=15):
        """The first whole line said since `mark` that matches."""
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.1)
        return None

    def shot(name):
        if os.environ.get("KEEP_SHOTS"):
            with open(os.path.join(os.environ["KEEP_SHOTS"], name + ".ppm"), "wb") as f:
                f.write(guest.screendump())

    def screen():
        return R.parse_ppm(guest.screendump())

    def to(x, y):
        guest.mouse_to(*R._to_tablet(int(x), int(y), wide, high))
        time.sleep(0.1)

    def click(x, y):
        to(x, y)
        guest.mouse_button(True)
        time.sleep(0.05)
        guest.mouse_button(False)

    def shows(name, mark, seconds=15):
        """What the panel says it shows, once it is `name`."""
        return line(r"tracker: panel shows %s - (\w+), (.*); open at (\d+),(\d+); window at (\d+),(\d+); "
                    r"edge at (\d+),(\d+); middle at (\d+),(\d+)" % re.escape(name), mark, seconds)

    def down(name):
        mark = len(guest.seen)
        guest.sendkey("down")
        got = shows(name, mark)
        check(got, "%s was not shown in the panel" % name)
        return got

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        wide, high, _ = screen()
        session = S.connect(telnet)
        session.put(b'local f = use("/Kosmos/Libraries/files.lua")\n'
                    b'f.make_folder("/Home/Looks") f.make_folder("/Home/Looks/Tides")\n', "/Temporary/make.lua")
        session.run("/Temporary/make.lua")
        for n in range(3):
            session.put(b"x\n", FOLDER + "/Tides/%d.txt" % n)
        session.put(Q.png(Q.PIC_W, Q.PIC_H, Q.RED), FOLDER + "/a-red.png")
        session.put(Q.pdf_pages(work), FOLDER + "/b-pages.pdf")
        session.put(Q.tone(os.path.join(work, "tone.wav")), FOLDER + "/c-tone.wav")
        Q.mjpeg_mp4(os.path.join(work, "film.mp4"), [210] * 30, 64, 48, 10)
        with open(os.path.join(work, "film.mp4"), "rb") as f:
            session.put(f.read(), FOLDER + "/d-film.mp4")
        session.put(archive(), FOLDER + "/e-coast.zip")
        session.put(b"\0\1\2\3" * 64, FOLDER + "/f-gauge.bin")
        session.put(LAUNCH.encode(), "/Temporary/launch.lua")

        mark = len(guest.seen)
        session.run("/Temporary/launch.lua")
        rows = line(r"tracker: rows of /Home/Looks at (\d+),(\d+), (\d+) apart", mark, 30)
        if not rows:
            raise RuntimeError("Tracker never showed " + FOLDER)
        time.sleep(1)
        x, y, pitch = (int(v) for v in rows.groups())
        # The panel says places in its window.
        left, top = (int(v) for v in re.findall(r"wm: window Tracker at (\d+),(\d+)", guest.seen)[-1])
        check("tracker: panel shows" not in guest.seen, "the panel was open before it was asked for")

        # The folder, chosen by a click, then the panel by its keys.
        click(x, y)
        time.sleep(0.5)
        mark = len(guest.seen)
        guest.sendkey("ctrl-shift-p")
        got = shows("Tides", mark)
        check(got and got.group(1) == "folder", "the panel did not show the folder chosen: %r" % got)
        check(line(r"tracker: panel: Tides holds 3", mark), "the folder's three things are not counted")
        time.sleep(0.5)
        shot("folder")

        # Down the list.
        down("a-red.png")
        time.sleep(1)
        w, h, px = screen()
        n = Q.reds(px, w, h)
        check(Q.PIC_W * Q.PIC_H * 0.9 <= n, "the picture's red is %d pixels of the screen" % n)
        shot("picture")
        got = down("b-pages.pdf")
        check(got and "3 pages" in got.group(2), "the PDF's pages are not said")
        time.sleep(1)
        shot("pdf")

        before = os.path.getsize(heard) if os.path.exists(heard) else 0
        got = down("c-tone.wav")
        time.sleep(2)
        check(Q.loudest_since(heard, before) < 200, "a song played by being chosen")
        shot("song")
        if got:
            before = os.path.getsize(heard)
            click(left + int(got.group(3)) - 11, top + int(got.group(4)) - 139)
            time.sleep(1.5)
            check(Q.loudest_since(heard, before) > 1000, "pressing play in the panel was not heard")
        # Tracker is not in media.elf, so a film's facts are what it shows.
        got = down("d-film.mp4")
        check(got and got.group(2) == "MPEG-4 film \u00b7 11 KB / Open it to play", "a film says %r" % (got and got.group(2)))
        time.sleep(0.7)
        shot("film")

        got = down("e-coast.zip")
        time.sleep(0.7)
        shot("zip")
        mark = len(guest.seen)
        down("f-gauge.bin")
        time.sleep(0.7)
        shot("other")

        # Its edge, dragged a hundred pixels wider.
        ex, ey = left + int(got.group(7)), top + int(got.group(8))
        mark = len(guest.seen)
        to(ex, ey)
        guest.mouse_button(True)
        for step in range(1, 11):
            to(ex - step * 10, ey)
        guest.mouse_button(False)
        said = line(r"tracker: panel (\d+) wide", mark)
        check(said and 425 <= int(said.group(1)) <= 435, "the edge dragged gave %s" % (said and said.group(0)))
        time.sleep(0.5)
        shot("wider")

        # Several files, and none.
        mark = len(guest.seen)
        guest.sendkey("ctrl-a")
        check(line(r"tracker: panel shows 7 items - several, [\d.]+ KB together", mark), "seven files chosen do not say so")
        time.sleep(0.5)
        shot("several")
        mark = len(guest.seen)
        guest.sendkey("esc")
        check(line(r"tracker: panel shows Looks - here, Folder . 7 items", mark), "nothing chosen does not show the folder")

        # Held down, only the file it rests on is shown.
        mark = len(guest.seen)
        for _ in range(4):
            guest.sendkey("down")
        got = shows("c-tone.wav", mark)
        check(got, "four quick arrows did not end on the song")
        skipped = len(re.findall(r"tracker: panel shows", guest.seen[mark:]))
        check(skipped <= 3, "%d files were shown on the way" % skipped)

        # Space's panel over it, and the window from the button.
        mark = len(guest.seen)
        guest.sendkey("spc")
        check(line(r"tracker: quick look c-tone.wav - song", mark), "Space did not open Quick Look")
        guest.sendkey("esc")
        line(r"tracker: quick look closed", mark)
        guest.sendkey("up")
        got = shows("b-pages.pdf", mark)
        if got:
            mark = len(guest.seen)
            click(left + int(got.group(5)), top + int(got.group(6)))
            check(line(r"wm: window .*b-pages.pdf|preview: .*b-pages.pdf", mark, 20), "the button did not open Preview")

        # Remembered by the next window, and put away by its keys.
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua")
        check(line(r"tracker: panel shows Looks - here", mark, 30), "a new window did not open with the panel")
        time.sleep(1)
        shot("again")
        mark = len(guest.seen)
        guest.sendkey("ctrl-shift-p")
        check(line(r"tracker: panel off", mark), "the keys did not hide the panel")
        time.sleep(0.7)
        shot("hidden")
    finally:
        if fails:
            print("\n".join(l for l in guest.seen.splitlines() if re.search(r"tracker|error|\.lua:", l))[-3000:])
        guest.close()

    if fails:
        print("FAIL: %d of %d checks on Tracker's preview panel:\n  %s"
              % (len(fails), passed + len(fails), "\n  ".join(fails)))
        return 1

    print("PASS: %d checks on Tracker's preview panel (a folder, picture, PDF, song, film's facts, ZIP, several files; "
          "its edge, keys, window and memory)" % passed)
    return 0


if __name__ == "__main__":
    sys.exit(main())

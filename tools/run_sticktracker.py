#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""USB sticks in Tracker and in Drives (`docs/drivewrite.md`).

Tracker is driven by its controls' names and by the pointer, on a FAT32 stick
that takes 0.6 MB a second and an exFAT one that takes 1 MB. /Home is held in
memory, which takes a file only whole.

  - A copy onto a stick shows its progress. The file being written is shown by
    its own name, and the Deskbar shows no button for the copy.
  - Eject during a copy waits for it, says so, and then says the stick can be
    removed. The window goes to Home, and the stick is back when plugged in.
  - Delete asks first. Cancel keeps the file.
  - Cut and Paste moves a file. A drag copies one, and a drag to the Trash asks.
  - Stop ends a copy after the file it is on, and leaves no part of a file.
  - Drives ejects a stick and says so.
  - The Mac's check finds both sticks whole, and the Mac reads every file.

Usage: run_sticktracker.py IMAGE
"""

import os
import random
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402
import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
from fatmac import fresh, fsck, tree                        # noqa: E402

STICKS = [("TRAVEL", 32, 64, 1), ("PHOTOS", 64, 64, 8)]
# `cp` writes a megabyte at a time and a listing waits for each write, so a
# photo is three of them: a listing then falls inside a file.
PHOTO = random.Random(4).randbytes(2500 * 1000)
PHOTOS = 6
T = "Tracker3"                  # the window this opens, after the desktop's own two

FILES = r'''
fs.send("/Home/Trip", { type = "mkdir" })
local photo = fs.read("/Temporary/p.jpg")
for i = 1, %d do assert(fs.write(("/Home/Trip/IMG_%%d.JPG"):format(i), photo)) end
fs.write("/Home/Documents/note.txt", "to move\n")
fs.send("/Running/wm", { type = "launch", program = "tracker", args = "/Home/Trip" })
''' % PHOTOS


class Desk:
    """The guest, its Telnet session, and what has been said since a mark."""

    def __init__(self, guest, session):
        self.guest, self.session, self.at = guest, session, len(guest.seen)

    def do(self, *words):
        line = " ".join('"%s"' % w if " " in w else w for w in words)
        return self.session.run("automate " + line).decode(errors="replace")

    def press(self, name, window=T):
        said = self.do("press", window, name)
        if "automate:" in said:
            raise AssertionError("%s in %s: %s" % (name, window, said.strip()[-200:]))

    def heard(self, pattern, seconds=60):
        """Waits for a line in the log after the last one heard."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            self.guest._read_available()
            m = re.compile(pattern, re.M).search(self.guest.seen, self.at)
            if m:
                self.at = m.end()
                return m
            time.sleep(0.1)
        raise AssertionError("not said in %d s: %s\n%s" % (seconds, pattern,
                                                           self.guest.seen[self.at:][-1500:]))

    def go(self, name, path):
        self.press("words/" + name)
        self.heard(r"tracker: listed %s, " % re.escape(path))

    def run(self, name, code):
        self.session.put(code.encode(), "/Temporary/%s.lua" % name)
        return self.session.run("/Temporary/%s.lua" % name).decode(errors="replace")

    def names(self, path):
        said = self.run("names", 'print("n: " .. table.concat(fs.list("%s"), ","))' % path)
        m = re.search(r"^n: (.*?)\s*$", said, re.M)
        return set(m.group(1).split(",")) if m else said

    def monitor(self, line):
        self.guest._connect_monitor()
        self.guest.monitor.sendall((line + "\n").encode())
        time.sleep(0.3)

    def drag(self, a, b):
        def to(x, y):
            self.guest.mouse_to(*R._to_tablet(x, y, *self.size))
        to(*a)
        time.sleep(0.4)
        self.guest.mouse_button(True)
        time.sleep(0.3)
        for k in range(1, 7):
            to(a[0] + (b[0] - a[0]) * k // 6, a[1] + (b[1] - a[1]) * k // 6)
            time.sleep(0.2)
        self.guest.mouse_button(False)


def main():
    image = sys.argv[1]
    work = scratch.directory("sticktracker")
    telnet = scratch.port()
    fails, extra, paths = [], ["-device", "qemu-xhci,id=usb0"], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    for name, kind, megabytes, cluster in STICKS:
        paths[name] = os.path.join(work, name + ".img")
        fresh(paths[name], kind, megabytes, cluster, label=name)
        tree(paths[name], {"a.txt": b"a\n", "b.txt": b"b\n", "c.txt": b"c\n"}, work=work)
        extra += ["-drive", "if=none,id=%s,format=raw,throttling.bps-write=%d,file=%s"
                  % (name, 600000 if name == "TRAVEL" else 1000000, paths[name]),
                  "-device", "usb-storage,bus=usb0.0,id=stick%s,drive=%s" % (name, name)]

    guest = S.boot(image, telnet, telnet + 600, extra=extra)
    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        d = Desk(guest, S.connect(telnet))
        d.size = R.pixel_reader(guest.screendump())[:2]
        d.session.put(PHOTO, "/Temporary/p.jpg")
        d.run("files", FILES)
        d.heard(r"tracker: listed /Home/Trip, %d items" % PHOTOS)
        d.heard(r"tracker: drives TRAVEL/\d+/\d+\|PHOTOS/")

        # A copy, and Eject in the middle of it.
        d.press("words/IMG_1.JPG")
        d.do("key", T, "ctrl+a")
        d.press("menu/more/Copy")
        d.go("TRAVEL", "/Drives/TRAVEL")
        copying = len(guest.seen)
        d.press("menu/more/Paste")
        d.heard(r"tracker: copy into /Drives/TRAVEL")
        d.heard(r"tracker: listed /Drives/TRAVEL")
        # A listing can fall between two files, with none being written.
        looks = []
        for _ in range(6):
            looks.append(d.do("controls", T))
            if "words/copying" in looks[-1] or "button/Stop" not in looks[-1]:
                break
        shown = looks[-1]
        check("button/Stop" in shown and "words/copying" in shown and not any(".part" in l for l in looks),
              "the file being written is not shown by its name: " + shown)
        d.press("icon/TRAVEL/eject")
        d.heard(r"tracker: copy done")
        d.heard(r"tracker: eject TRAVEL: done")
        d.heard(r"tracker: showing /Home,")
        check("Cp is starting" not in guest.seen[copying:], "the Deskbar shows a button for cp")
        said = d.session.run("notify --list").decode(errors="replace")
        check("Finishing TRAVEL first" in said and "You can remove TRAVEL" in said,
              "Eject did not say what it did: " + said)
        check("TRAVEL" not in d.names("/Drives"), "TRAVEL is still listed after Eject")

        # Out, and in again with the window open.
        d.monitor("device_del stickTRAVEL")
        time.sleep(2)
        d.monitor("drive_add 0 if=none,id=again,format=raw,file=" + paths["TRAVEL"])
        d.monitor("device_add usb-storage,bus=usb0.0,id=again1,drive=again")
        d.heard(r"tracker: drives .*TRAVEL/")

        # A move onto the other stick, and the question before a delete.
        d.go("Documents#2", "/Home/Documents")
        d.press("words/note.txt")
        d.press("menu/more/Cut")
        d.go("PHOTOS", "/Drives/PHOTOS")
        d.press("menu/more/Paste")
        d.heard(r"tracker: copy done")
        d.heard(r"tracker: listed /Drives/PHOTOS, \d+ items")
        time.sleep(1)
        check("note.txt" in d.names("/Drives/PHOTOS") and "note.txt" not in d.names("/Home/Documents"),
              "a cut and paste did not move the file")

        d.press("words/a.txt")
        d.press("menu/more/Delete…")
        shown = d.do("controls", T)
        check("Delete a.txt from PHOTOS?" in shown, "Delete did not ask: " + shown[-800:])
        d.press("button/Cancel")
        check("a.txt" in d.names("/Drives/PHOTOS"), "Cancel deleted the file")
        d.press("words/a.txt")
        d.press("menu/more/Delete…")
        d.press("button/Delete")
        d.heard(r"tracker: deleted 1 of 1 from a stick")
        check("a.txt" not in d.names("/Drives/PHOTOS"), "Delete kept the file")

        # Drags: to the window on Home, which copies, and to the Trash, which asks.
        d.go("Home", "/Home")
        d.go("PHOTOS", "/Drives/PHOTOS")
        x, y, pitch = [int(n) for n in re.findall(
            r"tracker: rows of /Drives/PHOTOS at (\d+),(\d+), (\d+) apart", guest.seen)[-1]]
        listed = sorted(d.names("/Drives/PHOTOS"))
        # The desktop's own window on Home, whose place depends on which
        # window opened first.
        hx, hy = [int(n) for n in re.findall(
            r"wm: window Tracker at (\d+),(\d+) 1060x520", guest.seen)[0]]
        d.drag((x, y + pitch * listed.index("b.txt")), (hx + 496, hy + 481))
        d.heard(r"tracker: copy done")
        check("b.txt" in d.names("/Home") and "b.txt" in d.names("/Drives/PHOTOS"),
              "a drag off the stick did not copy")
        time.sleep(3)
        d.drag((x, y + pitch * listed.index("c.txt")), (55, 60))
        time.sleep(2)
        shown = d.do("controls", T)
        check("Delete c.txt from PHOTOS?" in shown, "a drag to the Trash did not ask: " + shown[-800:])
        d.press("button/Delete")
        d.heard(r"tracker: deleted 1 of 1 from a stick")

        # Stop.
        d.go("Home", "/Home")
        d.press("words/Trip")
        d.press("menu/more/Copy")
        d.go("PHOTOS", "/Drives/PHOTOS")
        d.press("menu/more/Paste")
        d.heard(r"tracker: copy into /Drives/PHOTOS")
        time.sleep(1.5)
        d.press("button/Stop")
        d.heard(r"tracker: copy stopped")
        copied = d.names("/Drives/PHOTOS/Trip")
        check(0 < len(copied) < PHOTOS and all(n.endswith(".JPG") for n in copied),
              "after Stop the folder holds: %s" % sorted(copied))

        # Drives.
        d.run("drives", 'fs.send("/Running/wm", { type = "launch", program = "drives" })')
        d.heard(r"drives: showing ")
        shown = d.do("controls", "Drives")
        rows = re.findall(r"^words/(USB.*?)\s{2,}", shown, re.M)
        which = 1 + next((i for i, w in enumerate(rows) if "exFAT" in w), 0)
        d.press("words/QEMU QEMU HARDDISK" + ("#%d" % which if which > 1 else ""), "Drives")
        d.press("button/Eject", "Drives")
        d.heard(r"tracker: drives TRAVEL/\d+/\d+\s*$")
        time.sleep(1)
        shown = d.do("controls", "Drives")
        check("Ejected: you can take it out" in shown, "Drives does not say it ejected: " + shown[-800:])
        time.sleep(4)                       # TRAVEL, left alone, is put away
    except AssertionError as why:
        fails.append(str(why))
    finally:
        guest.close()

    want = {"TRAVEL": {"a.txt": b"a\n", "b.txt": b"b\n", "c.txt": b"c\n",
                       **{"IMG_%d.JPG" % i: PHOTO for i in range(1, PHOTOS + 1)}}}
    for name, kind, *_ in STICKS:
        code, said = fsck(paths[name], kind)
        check(code == 0, "%s: the Mac's check says %s" % (name, said[-300:]))
    if not fails:
        check(tree(paths["TRAVEL"], work=work) == want["TRAVEL"], "TRAVEL holds the wrong files")
        found = tree(paths["PHOTOS"], work=work)
        photos = {p: b for p, b in found.items() if p.startswith("Trip/")}
        check(set(found) - set(photos) == {"b.txt", "note.txt", "Trip"}
              and found["note.txt"] == b"to move\n" and all(b == PHOTO for b in photos.values())
              and len(photos) == len(copied), "PHOTOS holds: %s" % sorted(found))

    for f in fails:
        print("  FAIL  " + f)
    print("FAIL" if fails else "PASS: sticks copied to, moved to, deleted from and ejected in Tracker and Drives")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())

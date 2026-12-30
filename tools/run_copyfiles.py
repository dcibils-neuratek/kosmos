#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Files on the desktop's clipboard (`docs/clipboard.md` C5).

The keys go through QEMU's keyboard, and no process may read the clipboard
without a person's paste.

  - Control-C in a Tracker window and Control-V in another copies the files.
  - Control-X and Control-V moves them, and a second Control-V copies them.
  - Control-V on the desktop puts the files there, and what the desktop copies
    pastes in a window.
  - Control-V in the Text Editor types the files' paths.
  - Text alone is nothing for Tracker to paste, and it says so.

Usage: run_copyfiles.py IMAGE
"""

import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch  # noqa: E402
import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
from run_sticktracker import Desk                           # noqa: E402

FILES = r'''
fs.send("/Home/From", { type = "mkdir" })
fs.send("/Home/To", { type = "mkdir" })
for _, n in ipairs{ "one", "two", "three" } do fs.write("/Home/From/" .. n .. ".txt", n .. "\n") end
'''
OPEN = 'fs.send("/Running/wm", { type = "launch", program = "%s", args = "%s" })'


def main():
    image = sys.argv[1]
    telnet = scratch.port()
    fails = []

    def check(ok, what):
        if not ok:
            fails.append(what)

    guest = S.boot(image, telnet, telnet + 600)
    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        d = Desk(guest, S.connect(telnet))
        d.size = R.pixel_reader(guest.screendump())[:2]
        d.run("files", FILES)
        d.run("open", OPEN % ("tracker", "/Home/From"))
        d.heard(r"tracker: listed /Home/From, 3 items")

        def key(name, said=None):
            time.sleep(0.5)
            guest.sendkey(name)
            if said:
                d.heard(said)

        def desktop():
            """Presses the desktop where no window is: a patch of its blue."""
            width, height, at = R.pixel_reader(guest.screendump())
            free = [(x, y) for x in range(200, width - 40, 40) for y in range(60, height - 20, 40)
                    if len({at(x + i, y + j) for i in (-15, 0, 15) for j in (-15, 0, 15)}) == 1
                    and at(x, y)[2] - at(x, y)[0] > 100]
            if not free:
                raise RuntimeError("no desktop to press between the windows")
            guest.mouse_to(*R._to_tablet(*free[-1], *d.size))
            guest.mouse_button(True)
            guest.mouse_button(False)

        # Every file copied in one folder and pasted in another.
        key("ctrl-a")
        key("ctrl-c", r"wm: the clipboard holds text files, ")
        d.go("Home", "/Home")
        d.run("window", OPEN % ("tracker", "/Home/To"))
        d.heard(r"tracker: listed /Home/To, 0 items")
        key("ctrl-v", r"tracker: pasted 3 into /Home/To")
        check(d.names("/Home/To") == {"one.txt", "two.txt", "three.txt"},
              "pasted in another window: %s" % d.names("/Home/To"))
        check(len(d.names("/Home/From")) == 3, "a copy took the originals")

        # Cut, onto the desktop, and pasted there again.
        d.press("words/one.txt", "Tracker4")
        key("ctrl-x", r"wm: the clipboard holds text files, ")
        desktop()
        key("ctrl-v", r"tracker: moved 1 into /Home/Desktop")
        check("one.txt" in d.names("/Home/Desktop") and "one.txt" not in d.names("/Home/To"),
              "cut and pasted on the desktop: %s" % d.names("/Home/Desktop"))
        key("ctrl-v", r"tracker: pasted 1 into /Home/Desktop")
        check({"one.txt", "one 2.txt"} <= d.names("/Home/Desktop"),
              "pasted twice after a cut: %s" % d.names("/Home/Desktop"))

        # The paths, in a text.
        d.run("editor", OPEN % ("texteditor", ""))
        d.heard(r"wm: .*[Tt]ext ?[Ee]ditor")
        time.sleep(3)
        key("ctrl-v", r"ui: edit paste in .*: done")
        key("ctrl-a")
        key("ctrl-c", r"wm: the clipboard holds text, 21 bytes")

        # Text alone is nothing for Tracker to paste.
        desktop()
        key("ctrl-v", r"ui: edit paste in .*: notice Nothing here takes what was copied")
    except (AssertionError, R.Failure) as why:
        fails.append(str(why))
    finally:
        if len(sys.argv) > 2:
            R.write_png(sys.argv[2], guest.screendump())
        guest.close()

    for f in fails:
        print("  FAIL  " + f)
    print("FAIL" if fails else "PASS: files copied, cut and pasted between windows, the desktop and a text")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Linux in a Kosmos window: its screen (`docs/linux.md` L2).

The ARM machine at EL2 with Alpine installed as an image, and the Linux
window opened - `wm linux:--tell`. Alpine boots with a screen of 640 by 480
through virtio-gpu, the sandbox's monitor lays what it flushes into a region
(`vmmscreen.h`), and the window draws that region. Held to:

  * **a picture**: the window saying where its picture is once the first
    frame arrived;
  * **Linux's console in it**: QEMU's own screen, read at that place - the
    console's black, with light text on it (the line the window's shell
    prints, and its prompt), rather than one flat colour;
  * **the window's own part**: its header above the picture, which is not
    Linux's black;
  * **the pointer** (L3): clicks and moves over the picture reaching the
    guest's virtio-input tablet - its interrupts counted by the guest, said
    on its serial line, which the window passes on with `--tell`;
  * **the keyboard** (L3): `poweroff -f` typed on QEMU's keyboard, into the
    window, run by Linux's shell on its screen - the sandbox ending, and
    the window saying so.

The screen is kept in `build/gate/arm-sandbox-linuxwin.ppm`.

Usage: run_linuxwin.py <image>
"""

import os
import re
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_screenshot as R                                   # noqa: E402
import scratch                                               # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))


LETTERS = "qwertyuiopasdfghjklzxcvbnm" * 2

# The tablet's interrupt line, as `vmmproto.h` lays them out: the folders
# from 48, eight of them, then the network, the disk, the screen, and the
# keyboard and the tablet.
TABLET_LINE = 48 + 8 + 3 + 1

def main():
    image = sys.argv[1]
    folder = scratch.path("linuxwin-home")
    disk = scratch.path("linuxwin-home.img")
    alpine = os.path.join(folder, "Sandboxes", "Images", "alpine")

    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(alpine)

    with open(os.path.join(alpine, "package.txt"), "w") as f:
        f.write("name        alpine\ntitle       Alpine Linux\nkind        sandbox\n")

    for step in ([sys.executable, os.path.join(HERE, "alpine.py"), alpine],
                 [sys.executable, os.path.join(HERE, "homeimage.py"), folder, disk, "128"]):
        made = subprocess.run(step, capture_output=True, text=True)

        if made.returncode != 0:
            print("FAIL: %s would not run:\n%s%s" % (os.path.basename(step[1]), made.stdout, made.stderr))
            return 1

    R.virtualize("1G")
    R.extra_args(image, ["-drive", "file=%s,format=raw,if=none,id=home" % disk,
                         "-device", R.device(image, "blk") + ",drive=home"])
    guest = R.Guest(image, 120)
    failed, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def until(pattern, since, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            found = re.search(pattern, guest.seen[since:].replace("\r", ""))
            if found:
                return found
            time.sleep(0.3)
            guest._read_available()
        return None

    try:
        guest.wait_for("kosmos> ", "reached a prompt")

        # A second Linux asked for once the first's window is there, by a
        # program the desktop starts beside it: the serial line is the
        # desktop's once it runs, so nothing can be typed at a prompt then.
        again = ('local w = use(\\"/Kosmos/Libraries/wmproto.lua\\") '
                 'for _ = 1, 600 do local o = w.windows() or {} '
                 'for _, x in ipairs(o.windows or {}) do if x.title == \\"Linux\\" then '
                 'sys.sleep(200) fs.send(\\"/Running/wm\\", { type = \\"launch\\", program = \\"linux\\", '
                 'args = \\"--tell --console 640x480 --memory 256\\" }) '
                 # And `keys`, by `launch`: the desktop lends its keyboard only
                 # to a program it launches, not to its start-up list.
                 'fs.send(\\"/Running/wm\\", { type = \\"launch\\", program = \\"keys\\", '
                 'args = \\"--to Linux --after 25000 echo %s >/dev/ttyAMA0\\\\\\\\n\\" }) '
                 'return end end sys.sleep(50) end' % LETTERS)
        guest.type('fs.write("/Temporary/again.lua", "%s")' % again)
        time.sleep(1)

        at = len(guest.seen)
        guest.type("wm linux:--tell --console 640x480 --memory 256,/Temporary/again.lua")
        shown = until(r"linux: picture at (\d+),(\d+), (\d+)x(\d+); frames (\d+)", at, 240)
        check(shown is not None, "the Linux window never said its first frame had arrived: %r"
              % guest.seen[-1500:])

        if shown:
            px, py, pw, ph = (int(v) for v in shown.groups()[:4])

            # The shell's line and prompt are drawn by Linux's console a
            # moment after the screen's first frame: looked for until seen.
            light, dark, header = 0, 0, None
            deadline = time.monotonic() + 60

            while time.monotonic() < deadline:
                width, height, pixel = R.pixel_reader(guest.screendump())
                light = dark = 0

                for y in range(py, min(py + 64, py + ph, height), 2):
                    for x in range(px, min(px + pw, width), 2):
                        r, g, b = pixel(x, y)

                        if r + g + b > 300:
                            light += 1
                        elif r + g + b < 30:
                            dark += 1

                header = pixel(px + pw // 2, py - 10) if py >= 10 else None

                if light >= 40:
                    break

                time.sleep(2)

            check(light >= 40 and dark > light * 4,
                  "the window's picture was not Linux's console - light text on black - "
                  "at %d,%d: %d light and %d dark pixels in its first 64 rows"
                  % (px, py, light, dark))
            check(header is not None and sum(header) >= 120,
                  "the window's header above the picture was not drawn: %r" % (header,))

        # **One Linux**: opened again, the window already there is brought
        # forward and no second sandbox starts (the M700, 15 October 2026,
        # three of them at once).
        if shown:
            mark = at
            again = until(r"linux: already open; brought forward", mark, 60)
            time.sleep(3)
            guest._read_available()
            later = guest.seen[at:].replace("\r", "")
            check(again is not None and later.count("linux: picture at") == 1
                  and "Linux didn't start" not in later,
                  "Linux opened a second time did not bring the first forward and "
                  "go: %r" % later[-800:])

        if shown:
            width, height, _ = R.pixel_reader(guest.screendump())

            def to(x, y):
                guest.mouse_to(*R._to_tablet(x, y, width, height))
                time.sleep(0.2)

            def click(x, y):
                to(x, y)
                guest.mouse_button(True)
                time.sleep(0.12)
                guest.mouse_button(False)
                time.sleep(0.2)

            # The tablet's interrupts, as the guest says them a second at a
            # time: its line is `TABLET_LINE` on the GIC (`VMM_INPUT_IRQ` + 1) -
            # named rather than taken as the highest-numbered device, which a
            # read that had not yet reached its line took to be the screen's.
            def tablet_count(since):
                counts = re.findall(r"linux: serial: [^\n]*?(\d+) GICv3 %d Edge" % TABLET_LINE + r" virtio\d+",
                                    guest.seen[since:])
                return int(counts[-1]) if counts else None

            until(r"linux: serial: [^\n]*GICv3 %d Edge" % TABLET_LINE, 0, 30)
            before = tablet_count(0) or 0
            at = len(guest.seen)

            for i in range(4):
                click(px + 40 + 60 * i, py + 120 + 30 * i)

            until(r"linux: serial: [^\n]*GICv3 %d Edge" % TABLET_LINE, at, 10)
            time.sleep(2.5)
            guest._read_available()
            after = tablet_count(at)
            check(after is not None and after > before,
                  "clicks over the picture did not reach the guest's tablet: its "
                  "interrupts %r before, %r after" % (before, after))

            # **A burst of keys, none lost** (`testing.md` 18.655): `keys`,
            # started beside Linux, typed an echo of 52 letters to Linux's
            # serial line through the window manager's remote door - as
            # VNC sends a viewer's keys - every press and release at once,
            # once Linux's shell is reading: some 300 events, more than the
            # window's ring to Linux holds. Sent the moment the window
            # opened, they reached a Linux not yet reading its keyboard,
            # under the gate's load, and were lost there - not here.
            # Typed by VNC at full speed on the M700, an address arrived as
            # one letter and Shift stayed held.
            burst = until(r"linux: serial: " + LETTERS, 0, 90)
            check(burst is not None,
                  "a burst of keys lost some on the way to Linux: %r"
                  % re.findall(r"linux: serial: [^\n]*(?:echo|qwer)[^\n]*", guest.seen)[-3:])

            # Keys: the shell on Linux's screen has them, since the window
            # was clicked into.
            at = len(guest.seen)

            # `-f`: straight off - the sandbox's /init is a script, which a
            # plain `poweroff` asks and it does not answer.
            for k in ("p", "o", "w", "e", "r", "o", "f", "f", "spc", "minus", "f", "ret"):
                guest.sendkey(k)

            check(until(r"linux: stopped", at, 60) is not None,
                  "poweroff typed into the window did not end Linux: %r" % guest.seen[-800:])

            # **The meter** (`docs/linux.md` L6a): each second, the frames
            # Linux handed over and each key's time to its next frame - the
            # keys just typed among them.
            timed = re.findall(r"linux: meter fps=\d+ gap=\d+ keys=(\d[\d,]*)", guest.seen[at:])
            check(len(timed) > 0 and re.search(r"linux: meter fps=[1-9]", guest.seen) is not None,
                  "the window's meter did not time the keys typed, or count frames: %r"
                  % re.findall(r"linux: meter [^\n]*", guest.seen)[-4:])

        os.makedirs(os.path.join("build", "gate"), exist_ok=True)

        with open(os.path.join("build", "gate", "arm-sandbox-linuxwin.ppm"), "wb") as f:
            f.write(guest.screendump())
    finally:
        transcript = guest.seen
        guest.close()

    # The whole of what it said, kept: a failure prints only the tail.
    os.makedirs(os.path.join("build", "gate"), exist_ok=True)

    with open(os.path.join("build", "gate", "arm-sandbox-linuxwin.serial"), "w",
              errors="replace") as f:
        f.write(transcript)

    if failed:
        print("FAIL: %d of %d checks on the Linux window:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        print("--- the guest said ---\n" + transcript[-4000:])
        return 1

    print("PASS: %d checks on the Linux window (Alpine's screen through virtio-gpu, "
          "its console drawn where the window said its picture is, the header above it)"
          % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

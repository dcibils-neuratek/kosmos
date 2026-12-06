#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Every application answers Control-A, C, X and V (`docs/clipboard.md` C2,
check 1).

Each application in the image is opened in turn by a startup script, which
says `CLIP ready <name>` when its window is up. The four keys are then
pressed through QEMU's keyboard, so they take the path a person's do: the
board, the console, the window manager's `EDIT_KEYS`. And each one has to be
answered, in the log:

  - the window manager says what it did with it - `wm: edit copy -> Clock:
    nothing` for a window whose header says `copies nothing`, which it
    answers itself with the kit's notice; `a key` for `copies keys`; `sent`
    for the rest;
  - and a window it was sent to says what it made of it - `ui: edit copy in
    Calculator: notice ...`, the kit; or PDF Viewer's and Mail's own lines,
    which take some of the four themselves; or `wm: edit notice`, the
    plate a window with its own loop asked the window manager to draw.

Silence fails: an intent sent and nothing said back is the window that
never answers, which is what C2 is there to end. The applications installed
on the disk rather than carried in the image - Doom, Quake, JetSki and the
rest - are not booted here; `tools/clipcheck.py` holds their headers.

The applications are in four parts, run side by side by the gate
(`x86-clipboard-1` to `-4`), so no part runs much past five minutes.

Usage: run_clipboard.py PART IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

#
# Every application in `user/bin/apps`, by the program name that starts it,
# but for these - each with why it is not opened here.
#
LEFT_OUT = {
    "deskbar": "the strip, open already and never given the focus",
    "desktop": "the backdrop, open already; Tracker is opened as itself",
    "book": "opens the Book in JetSki, which is installed on the disk",
    "loading": "the window the window manager opens for a slow start",
    "launchfail": "says why a program did not start, and needs that program",
    "info": "Get Info needs a file to tell about",
    "stuck": "the window that never answers, on purpose (`run_nowait.py`)",
    "linux": "needs Alpine's disk, which this image does not carry",
    "sysbench": "runs a benchmark for a minute, holding every core",
    "quick": "the popup under the strip, gone when the focus leaves it",
    "power": "Shut Down, whose window is the one that turns the machine off",
}


def applications():
    """The program names to open, from the tree: every `kosmos: application`."""
    root = os.path.join(HERE, "..", "user", "bin", "apps")
    names = []

    for dirpath, _, files in os.walk(root):
        for f in sorted(files):
            if not f.endswith(".lua"):
                continue
            path = os.path.join(dirpath, f)
            head = []
            for line in open(path, encoding="utf-8"):
                if line.strip() and not line.startswith("--"):
                    break
                head.append(line)
            if not any(re.match(r"--\s*kosmos:\s*application\s*$", l) for l in head):
                continue
            name = f[:-4]
            if name not in LEFT_OUT:
                names.append(name)

    return sorted(names)


PARTS = 4
KINDS = [("ctrl-a", "selectall"), ("ctrl-c", "copy"), ("ctrl-x", "cut"), ("ctrl-v", "paste")]

SCRIPT = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local APPS = { %s }
for _, name in ipairs(APPS) do
  local a, why = auto.open(name, { patience = 6 })
  sys.sleep(250)
  print("CLIP ready " .. name .. " " .. tostring(a and a.name or why))
  sys.sleep(1500)
end
print("CLIP done")
'''

# The window manager's line for an intent, and the answers a window gives.
WM_LINE = re.compile(r"^wm: edit (\w+) -> (.*?): (nothing|a key|sent|no window)", re.M)
ANSWER = re.compile(r"^(ui: edit (\w+) in .*?: (done|notice)"
                    r"|wm: edit notice -> "
                    r"|pdfview: (copied|copy: nothing|selected)"
                    r"|mail: edit (\w+))", re.M)


def check_app(guest, name, mark, fails):
    """The four keys pressed in `name`'s window, and each answered."""
    said = 0
    target = None

    for key, kind in KINDS:
        start = len(guest.seen)
        guest.sendkey(key)

        deadline = time.monotonic() + 12
        wm_said = None
        answered = None

        while time.monotonic() < deadline:
            guest._read_available()
            seen = guest.seen[start:]
            wm_said = wm_said or next((m for m in WM_LINE.finditer(seen) if m.group(1) == kind),
                                      None)
            # The window manager's own window for a slow start is in front
            # until the application's arrives: the key is pressed again
            # rather than counted as the application's.
            if wm_said and wm_said.group(2) == "Loading":
                time.sleep(1)
                start = len(guest.seen)
                guest.sendkey(key)
                wm_said = None
                continue
            if wm_said and wm_said.group(3) != "sent":
                break
            if wm_said:
                answered = ANSWER.search(seen, wm_said.end())
                if answered:
                    break
            time.sleep(0.2)

        if not wm_said:
            fails.append(f"{name}: {key} - the window manager said nothing")
            continue

        if wm_said.group(3) == "no window":
            fails.append(f"{name}: {key} - no window had the focus")
            continue

        if wm_said.group(2) in ("Desktop", "Deskbar"):
            fails.append(f"{name}: {key} went to {wm_said.group(2)}, not the window opened")
            continue

        # All four go to one window: a key that reached another means the
        # next application was opened under this one's checks.
        target = target or wm_said.group(2)
        if wm_said.group(2) != target:
            fails.append(f"{name}: {key} went to {wm_said.group(2)!r}, the others to {target!r}")
            continue

        if wm_said.group(3) == "sent" and not answered:
            fails.append(f"{name}: {key} sent to {wm_said.group(2)!r}, and nothing answered")
            continue

        said += 1
        time.sleep(0.3)

    return said


def main():
    part = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    image = sys.argv[2] if len(sys.argv) > 2 else "build/x86_64/kosmos.elf"
    every = applications()
    mine = every[part - 1::PARTS]
    apps = ", ".join('"%s"' % n for n in mine)
    script = " ".join(line.strip() for line in (SCRIPT % apps).splitlines() if line.strip())

    guest = R.Guest(image, 300)
    fails = []
    passed = 0
    seen_apps = 0

    try:
        guest.wait_for_line("kosmos> ", "the prompt")
        guest.type('D = ""')
        for at in range(0, len(script), 400):
            guest.type('D = D .. [=[%s]=]' % script[at:at + 400])
            time.sleep(0.2)
        mark = len(guest.seen)
        guest.type('print("WROTE", #D, fs.write("/Home/clip.lua", D))')
        wrote = guest.wait_for_line("WROTE\t", "the script written", mark)
        if "true" not in wrote or str(len(script)) not in wrote:
            fails.append("the script was not written whole: %r" % wrote)
        mark = len(guest.seen)
        guest.type('print("STARTUP", fs.write("/Home/Preferences/startup", '
                   '{ items = { "/Home/clip.lua" } }))')
        guest.wait_for_line("STARTUP", "the Startup setting", mark)
        guest.type("wm")

        ready = re.compile(r"^CLIP ready (\S+) ([^\r\n]*)", re.M)
        done = re.compile(r"^CLIP done\r?$", re.M)
        at = len(guest.seen)
        # The guest gives each application 17.5 s (the two sleeps above) plus
        # however long it takes to open, so the limit is counted from the part.
        end = time.monotonic() + 60 + 25 * len(mine)

        while time.monotonic() < end:
            guest._read_available()
            m = ready.search(guest.seen, at)
            if m:
                at = m.end()
                seen_apps += 1
                passed += check_app(guest, m.group(1), at, fails)
                continue
            if done.search(guest.seen, at):
                break
            time.sleep(0.3)

        if seen_apps < len(mine):
            fails.append("only %d of %d applications were opened: %s"
                         % (seen_apps, len(mine), ", ".join(mine)))
        if " died: " in guest.seen:
            i = guest.seen.find(" died: ")
            fails.append("something died: %s" % guest.seen[i - 120:][:400])
    finally:
        guest.close()

    checks = 4 * len(mine)

    if fails or passed < checks:
        print("FAIL: %d of %d checks on Control-A, C, X and V in part %d of the applications:"
              % (checks - passed, checks, part))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Control-A, C, X and V answered in %d applications (part %d of %d: %s)"
          % (passed, len(mine), part, PARTS, ", ".join(mine)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

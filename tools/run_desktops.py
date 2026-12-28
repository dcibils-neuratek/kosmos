#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The desktop at boot (`docs/pewter.md` P1, *At every boot*): Astra, its
loading screen, and the Startup page's items.

A desktop is a file in `/Kosmos/Desktops`, and since 29 November 2026 there
is one, Astra's: Pewter and Starlight were removed that day, and the
chooser with them (`docs/pewter.md`). `wm` named nothing starts the loading
screen, which asks for Astra at once. Through the prompt, a Startup page
that ticks Tracker and a program that does not exist; then `wm`, and:

  - Astra starts with nothing pressed: the window manager starts what its
    file names and then the startup items, and the loading screen is
    posted a row for each: the shell's pieces ready, Tracker ready, and the
    program that does not exist did not start, counted as failed rather
    than ready, with the desktop opened anyway;
  - Astra wears its own style: flat, no title bars, a shadow of 40;
  - the loading screen goes once everything has settled, and the Deskbar
    is up;
  - the desktop asked for again, once it is up, is refused.

The control is the failure: a row that could not start is told as one,
which a loading screen that took every arrival for success would not.

Usage: run_desktops.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

CHECKS = 15

# The Startup page's setting, as `startup.lua` reads it, written at the
# prompt - where there is no `use`, so straight to its file.
STARTUP = ('print("STARTUP", fs.write("/Home/Preferences/startup", '
           '{ items = { "tracker", "nosuchprogram", "/Home/again.lua" } }))')

# A program with a window that asks for the desktop once more, ten seconds
# after it opened. A program with none would hold the loading open.
AGAIN = ('print("AGAIN", fs.write("/Home/again.lua", [['
         'local ui = use("/Kosmos/Libraries/ui.lua") local win = ui.window{ title = "Again", w = 200, h = 100 } '
         'local n, words = 0, ui.label{ x = 8, y = 40, text = "Again" } function words:tick() '
         'n = n + 1 if n ~= 10 then return end '
         'local r, e = fs.send("/Running/wm", { type = "desktop", name = "Astra" }) '
         'print("again: " .. tostring(r and r.ok) .. " " .. tostring(r and r.error or e)) '
         'end win:add(words) win:run()]]))')


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    guest = R.Guest(image, 120)
    fails = []

    def line(pattern, mark, seconds=60):
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            # Only whole lines: one still arriving can match short
            # (testing.md 18.939).
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.2)
        return None

    try:
        guest.wait_for("kosmos> ", "the prompt")
        mark = len(guest.seen)
        guest.type(STARTUP)
        written = line(r"STARTUP\s+(\S+)", mark, 20)

        if not (written and written.group(1) == "true"):
            fails.append("the Startup setting was not written: %r"
                         % (written and written.group(0)))

        mark = len(guest.seen)
        guest.type(AGAIN)
        line(r"AGAIN\s+(\S+)", mark, 20)

        # ---- a boot: Astra, as the setting says, and its loader ----
        mark = len(guest.seen)
        guest.type("wm")
        starting = line(r"loading: starting (\w+)", mark)
        # Drawn, or - its first frame later than half a second, which a busy
        # host makes likely - shown anyway by the window manager's rule
        # (`win.drawn`): either is the loading screen on the screen, and its
        # own lines below say it ran. Four gates from 0.11.453 to 0.11.491
        # failed here on the second, each passing alone.
        drawn = line(r"wm: Loading (drawn, shown after \d+ ms|shown before it had drawn)", mark)
        if drawn:
            print("desktops: the loading screen %s" % drawn.group(1))

        if not (starting and starting.group(1) == "Astra"):
            fails.append("a bare wm did not start Astra without asking: %r"
                         % (starting and starting.group(0)))
        if not drawn:
            fails.append("the loading screen was never drawn")

        started = line(r"wm: desktop Astra started", mark)
        loaded = line(r"wm: desktop Astra loaded, (\d+) started, (\d+) failed", mark, 90)
        up = line(r"loading: Astra is up", mark, 30)
        seen = guest.seen[mark:]

        if not started:
            fails.append("Astra was not started")
        # Its style is its own, whatever look is chosen (Diego, 18 November
        # 2026: "the theme is colors and transparency").
        if not line(r"wm: style flat yes, title bars no, shadow 40", mark, 5):
            fails.append("Astra did not wear its own style: "
                         + str(re.findall(r"wm: style [^\n]*", guest.seen[mark:])))
        for piece in ("Notifications", "Deskbar", "Tracker \\(desktop\\)", "Tracker"):
            if not re.search(r"loading: heard %s (ready|ended)" % piece, seen):
                fails.append("the loading screen never heard %s arrive" % piece.replace("\\", ""))
        if not re.search(r"loading: heard nosuchprogram failed", seen):
            fails.append("the program that does not exist was not told as failed")
        if not (loaded and int(loaded.group(2)) == 1 and int(loaded.group(1)) >= 5):
            fails.append("the loading did not end with one failed and the rest started: %r"
                         % (loaded and loaded.group(0)))
        if not up:
            fails.append("the loading screen did not go once everything had settled")
        if not re.search(r"wm: window Deskbar at 0,0 ", seen):
            fails.append("Astra's Deskbar never came up")

        again = line(r"again: (.*)", mark, 60)

        if not (again and "the desktop is already started" in again.group(1)):
            fails.append("the desktop asked for again was not refused: %r"
                         % (again and again.group(0)))
    finally:
        seen = guest.seen
        guest.close()

    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    if fails:
        print("FAIL: %d of %d checks on the desktops:" % (len(fails), CHECKS))
        for f in fails:
            print("  " + f)
        for l in seen.splitlines():
            if re.search(r"wm: (desktop|loading|style|window Deskbar)"
                         r"|loading:|lua|error|died", l):
                print("  | " + l.strip()[:200])
        return 1

    print("PASS: %d checks on the desktop at boot (a bare wm starting Astra in its own "
          "style, the loading screen hearing each piece and Tracker arrive and a program "
          "that does not exist told as failed, the desktop opened anyway and the loading "
          "screen gone)" % CHECKS)
    return 0


if __name__ == "__main__":
    sys.exit(main())

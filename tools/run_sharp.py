#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Windows that draw their own pixels, sharp at 125% (`docs/ui.md` 16.18).

The desktop is put at 125% and each application in `APPS` opened with
something to show. Its window must not be a picture made at 100% and
stretched, which `stretched.py` tells from the columns it repeats.

Two windows made here say that the check can tell: the same words drawn by a
window that is not `sharp`, which must be found stretched, and by one that
is, which must not.

Usage: run_sharp.py IMAGE [application ...]
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import run_pdfview as P                                     # noqa: E402
import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402
from stretched import stretched, unpainted                             # noqa: E402

SCALE = 'fs.send("/Running/wm", { type = "scale", pct = math.tointeger(tonumber(args)) })\n'
OPEN = ('local name, words = args:match("^(%S+) ?(.*)$")\n'
        'fs.send("/Running/wm", { type = "launch", wait = false, args = words, program = name })\n')
KILL = 'for _, p in ipairs(sys.processes()) do if p.name == args then sys.kill(p.id) end end\n'

# A window that draws its own words, `sharp` or not, by its argument.
WORDS = ('local ui = use("/Kosmos/Libraries/ui.lua")\n'
         'local sharp = args == "sharp"\n'
         'local w = ui.window{ title = "Words", w = 500, h = 300, direct = true, header = true, sharp = sharp }\n'
         'local s = sharp and w:canvas() or w:surface()\n'
         's:fill(0, 0, 500, 300, 0xffffffff)\n'
         'for i = 0, 11 do s:text(12, 12 + i * 22, "Sphinx of black quartz, judge my vow " .. i, 0xff202020, nil, "ui") end\n'
         'if sharp then w:paint_canvas(s) end\n'
         'w:commit()\n'
         'while true do sys.sleep(1000) end\n')

# An application, what it is opened with, and its process's name.
APPS = {
    "pdfview": ("pdfview /Temporary/doc.pdf", "pdfview"),
    "writer": ("writer /Temporary/words.txt", "writer"),
    "maps": ("maps", "maps"),
    "groove": ("groove --size 1400x860", "groove"),
    "screens": ("screens", "screens"),
}

# What one says once it has drawn, where that can take longer than the window
# manager waits before showing a window.
SAYS = {"maps": ("maps: at ",)}


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    wanted = sys.argv[2:] or list(APPS)
    pdf = P.fixture(scratch.directory("sharp"))
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web, extra=("-fw_cfg", "name=opt/kosmos/fb,string=1920x1200"))
    fails, checks = [], 0

    def opened(since, drawn):
        """The last window opened since, once it is drawn and still: its
        place, and the screen."""
        end = time.monotonic() + 40
        while time.monotonic() < end:
            guest._read_available()
            where = re.findall(r"wm: window (?!Deskbar)([^\r\n]*?) at (-?\d+),(-?\d+) (\d+)x(\d+)",
                               guest.seen[since:])
            if where and re.search(drawn, guest.seen[since:]):
                break
            time.sleep(0.2)
        else:
            return None
        before = None
        for _ in range(20):
            time.sleep(0.7)
            dump = guest.screendump()
            if dump == before:
                break
            before = dump
        return [int(v) for v in where[-1][1:]], dump

    def look(name, since, want, drawn=" drawn, shown after"):
        nonlocal checks
        checks += 1
        got = opened(since, drawn)
        if not got:
            fails.append("%s: no window opened" % name)
            return
        (x, y, w, h), dump = got
        width, height, px = R.parse_ppm(dump)
        with open(os.path.join(ROOT, "build", "x86_64", "kosmos-sharp-%s.ppm" % name), "wb") as f:
            f.write(dump)
        # Less its corners, and the right end where the window manager's own
        # three buttons are over it, which are sharp whatever the window is.
        box = (max(0, x) + 16, max(0, y) + 16, min(w, width - x) - 160, min(h, height - y) - 32)
        gap = unpainted(px, width, box)
        if gap is not None:
            fails.append("%s: nothing drawn %d pixels down" % (name, gap + 16))
        is_so = stretched(px, width, box)
        if is_so is not want:
            fails.append("%s at %s: %s" % (name, box, {
                True: "a picture made at 100% and stretched", False: "not stretched, as it should be",
                None: "too little drawn to tell"}[is_so]))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        for name, text in (("scale", SCALE), ("open", OPEN), ("kill", KILL), ("words", WORDS)):
            session.put(text.encode(), "/Temporary/%s.lua" % name)
        session.put(pdf, "/Temporary/doc.pdf")
        session.put(("Sphinx of black quartz, judge my vow. " * 60).encode(), "/Temporary/words.txt")
        session.run("/Temporary/scale.lua 125")
        time.sleep(1)

        for how, want in (("plain", True), ("sharp", False)):
            mark = len(guest.seen)
            session.run("/Temporary/open.lua /Temporary/words.lua " + how)
            look("words-" + how, mark, want)
            session.run("/Temporary/kill.lua words")

        for app in wanted:
            line, process = APPS[app]
            mark = len(guest.seen)
            session.run("/Temporary/open.lua " + line)
            look(app, mark, False, *SAYS.get(app, ()))
            session.run("/Temporary/kill.lua " + process)
    except Exception as e:                                  # noqa: BLE001 - said below
        fails.append("the machine did not get there: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()

    if fails:
        print("FAIL: windows at 125%:\n  " + "\n  ".join(fails))
        return 1

    print("PASS: %d checks on windows that draw their own pixels, at 125%%: a stretched one told "
          "from a sharp one, and %s sharp." % (checks, ", ".join(wanted)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

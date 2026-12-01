#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A terminal in the Terminal (`docs/ssh.md` S7), with a program that asks.

One boot. A probe opens in a Terminal of its own and asks for a grid
(`CON_OP_GRID`); the Terminal says its size, and the probe writes xterm's
escape sequences into it:

  - the screen cleared, its size on the first row;
  - HELLO with the cursor moved to row 5, column 10;
  - INVERSE in reverse video, then six cells on a red background, which
    the screendump is looked at for while the probe waits;
  - `ESC [ 6 n`, and the Terminal's answer read back as keys - where the
    cursor was, by the VT Kit;
  - a key and the Up arrow typed into the window, read by RAW as a
    terminal sends them;
  - a RAW that waits no longer than it was told, and comes back empty.

Then it asks for lines again, and the Terminal says in the log what the
grid showed; each row is compared with what was written.

Its control is `--lines`: the probe never asks for a grid, so what it
writes is the line view's, and the comparison fails.

Usage: run_vt.py IMAGE [--lines]
"""

import os
import random
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

PROBE = r'''
local C = "/Devices/console"
local ASK = %s
local rows, cols = 0, 0

if ASK then rows, cols = fs.console_grid(C, true) end

local function out(s) fs.write(C, s) end

out("\27[2J\27[H")
out(("size %%dx%%d\r\n"):format(rows or 0, cols or 0))
out("\27[5;10HHELLO")
out("\27[7;1H\27[7mINVERSE\27[0m \27[41m      \27[0m")
out("\27[6n")

local report = ""

for _ = 1, 50 do
  report = report .. (fs.raw_keys(C, 10) or "")
  if report:find("R", 1, true) then break end
end

out(("\27[9;1Hreport %%s"):format((report:gsub("\27", "ESC"))))
out("\27[10;1Hwaiting for a key")
print("VTPROBE waiting")

local got = ""

for _ = 1, 200 do
  got = got .. (fs.raw_keys(C, 10) or "")
  if got:find("\27[A", 1, true) then break end
end

out(("\27[11;1Hgot %%s"):format((got:gsub("\27", "ESC"))))

local was = sys.ticks()
local none = fs.raw_keys(C, 20)
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 1

out(("\27[12;1Htimed %%s after %%d ms of %%d"):format(none == "" and "empty" or "keys",
    (sys.ticks() - was) * 1000 // hz, 20 * 1000 // ((sys.info() or {}).tick_hz or 100)))

if ASK then fs.console_grid(C, false) end
'''

WANT = [
    (4, "         HELLO"),
    (6, "INVERSE"),
    (8, "report ESC[7;15R"),
    (10, "got qESC[A"),
]


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = "--lines" in sys.argv
    fails, checks = [], 0

    def check(ok, what, said=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + (("\n" + said[-1500:]) if said else ""))

    import run_screenshot as R
    import run_servers as S
    import run_lock as K

    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)
    rows = {}

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put((PROBE % ("false" if control else "true")).encode(), "/Temporary/vt.lua")
        session.put(b'local r = fs.send("/Running/wm", { type = "launch", '
                    b'program = "/Kosmos/Apps/terminal.lua", args = "/Temporary/vt.lua" })\n'
                    b'print("TERM " .. tostring(r and r.ok))\n', "/Temporary/open.lua")

        mark = len(guest.seen)
        session.run("/Temporary/open.lua")
        win = K.wait_line(guest, r"wm: window Terminal at (\d+),(\d+) (\d+)x(\d+)", mark, 30)
        check(win is not None, "the Terminal did not open", guest.seen[mark:])
        if win is None:
            raise RuntimeError("no Terminal")

        size = K.wait_line(guest, r"terminal: a grid, (\d+) by (\d+)", mark, 30)
        check(size is not None or control, "the Terminal did not make a grid", guest.seen[mark:])

        # The red cells, while the probe waits for its key: xterm's red is
        # 0xcd0000, and nothing else in a Terminal is.
        time.sleep(4)
        width, height, px = R.parse_ppm(guest.screendump())
        x0, y0, w0, h0 = (int(win.group(i)) for i in range(1, 5))
        red = 0

        for y in range(y0, min(height, y0 + h0)):
            row = px[(y * width + x0) * 3:(y * width + min(width, x0 + w0)) * 3]
            red += row.count(b"\xcd\x00\x00")

        check(red > 100, "no red cells drawn in the Terminal (%d pixels)" % red)

        mark2 = len(guest.seen)
        guest.sendkey("q")
        time.sleep(0.3)
        guest.sendkey("up")
        done = K.wait_line(guest, r"terminal: lines again, after a grid of (\d+) by (\d+)",
                           mark2, 30)
        check(done is not None, "the Terminal did not go back to lines", guest.seen[mark:])
        time.sleep(1)
        guest._read_available()

        for m in re.finditer(r"terminal grid (\d+): (.*?)\r?\n", guest.seen[mark2:]):
            rows[int(m.group(1))] = m.group(2)

        if size:
            check(rows.get(0) == "size %sx%s" % (size.group(1), size.group(2)),
                  "the first row was not the size the Terminal said: %r" % rows.get(0))

        for r, want in WANT:
            check(rows.get(r, "").startswith(want),
                  "row %d was %r, not %r" % (r, rows.get(r), want))

        # Twenty scheduler ticks, in milliseconds by the guest's own tick rate.
        timed = re.match(r"timed empty after (\d+) ms of (\d+)", rows.get(11, ""))
        check(timed is not None
              and int(timed.group(2)) * 0.8 <= int(timed.group(1)) < int(timed.group(2)) + 1000,
              "a RAW of 20 ticks did not come back empty after about 20 ticks: %r"
              % rows.get(11))
    finally:
        guest.close()

    if fails:
        print("FAIL: %d of %d checks on the Terminal's grid" % (len(fails), checks))
        for f in fails:
            print("  - " + f)
        return 1

    print("PASS: %d checks on the Terminal's grid (a grid asked for and its size said; the "
          "cursor moved, reverse video, a red background seen on the screen; the cursor's "
          "place asked and answered as keys; a key and Up read as a terminal sends them; a "
          "RAW's wait kept; lines again after)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

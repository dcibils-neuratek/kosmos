#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Free memory given back to the machine, not only free arenas
(`roadmap.md`, *A daily driver* 5, piece 1; `runtime/libc/malloc.c`).

At the prompt, in the shell's own process: 400 strings of 128 KB made -
about 50 MB - and nine in ten of them let go, every tenth kept, so no
arena is ever left wholly free (which `free` gave back before this). What
the kernel says the process holds (`sys.processes()`, `held`) is read
before, at the most and after: the pages the freed strings had must have
gone back, at least four fifths of them.

Usage: run_heapback.py IMAGE
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

PROBE = (
    'local me for _, p in ipairs(sys.processes()) do if p.name == "shell" then me = p.id end end '
    'local function held() for _, p in ipairs(sys.processes()) do if p.id == me then '
    'return p.held end end end '
    'collectgarbage() local h0 = held() local t = {} '
    'for i = 1, 400 do t[i] = string.rep(string.char(i % 250 + 1), 131072) end '
    'local h1 = held() '
    'for i = 1, 400 do if i % 10 ~= 0 then t[i] = nil end end '
    'collectgarbage() collectgarbage() local h2 = held() '
    'print("HEAP" .. "BACK", h0, h1, h2)'
)

FREED_PAGES = 360 * 32          # the strings let go, 128 KB each


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    guest = R.Guest(image, 120)

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        at = len(guest.seen)
        guest.type(PROBE)
        line = guest.wait_for_line("HEAPBACK", "the probe's answer", since=at)
    finally:
        guest.close()

    got = re.match(r"\s*(\d+)\s+(\d+)\s+(\d+)", line)

    if not got:
        print("FAIL: the probe said " + line)
        return 1

    h0, h1, h2 = (int(x) for x in got.groups())
    back = h1 - h2
    fails = []

    if h1 - h0 < FREED_PAGES:
        fails.append("the strings were not made: %d pages more, for %d" % (h1 - h0, FREED_PAGES))
    if back < FREED_PAGES * 4 // 5:
        fails.append("only %d pages of %d freed went back to the machine" % (back, FREED_PAGES))

    if fails:
        print("FAIL: %d checks on memory given back (%d pages held, %d at the most, %d after):"
              % (len(fails), h0, h1, h2))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: 2 checks on memory given back: 50 MB of strings made and nine in ten let go, "
          "none of their arenas wholly free - %d pages held at the most, %d after, %d of the "
          "%d freed back to the machine" % (h1, h2, back, FREED_PAGES))
    return 0


if __name__ == "__main__":
    sys.exit(main())

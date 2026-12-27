#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A text that can only be read is selected by a drag and copied
(`docs/clipboard.md` C3).

Two windows, each with the pointer moved through QEMU's tablet, so the
drag takes the path a person's does: the board, the window manager's grab,
the kit's `ui.selection`.

  - **Preview**, on a file of one paragraph long enough to wrap into
    several lines. A drag from before its first word to below its last,
    then Control-C, has to put the paragraph on the clipboard as it was
    written: its wrapped lines joined with a space again, and nothing else.
  - **The Log Viewer**, after the guest has printed a line longer than a
    row. A drag over every row shown, then Control-C, has to put that line
    on the clipboard whole: the rows it was cut into joined with nothing.

The guest checks what the clipboard holds, since it knows the words; this
side moves the pointer and presses the keys. Where each window is comes
from the window manager's own line, `wm: window Preview at x,y wxh`.

Usage: run_select.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

PARA = ("Kosmos selects every text a person can read. This paragraph is "
        "long enough to be wrapped into several lines by Preview, and copied "
        "back it has to come out as one line again, every word in its "
        "place and a single space between each pair of them, which is how "
        "it was written in the file.")

MARK = "SELECTMARK " + " ".join("w%02d" % i for i in range(60))

SCRIPT = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local ui = use("/Kosmos/Libraries/ui.lua")
local PARA = [=[%s]=]
local MARK = [=[%s]=]
local function wait_copy(what)
  for _ = 1, 400 do
    local got = wmproto.paste()
    if got and got ~= "" and got ~= "before" then return got end
    sys.sleep(150)
  end
  return nil
end
local function show(s) return (tostring(s):sub(1, 300):gsub("\n", "|")) end
fs.write("/Home/select.md", PARA .. "\n")
print("SEL layout " .. ui.layout.head .. " " .. ui.layout.page_top .. " " .. gfx.font.h)
wmproto.copy("before")
auto.open("Preview", { file = "/Home/select.md", patience = 8 })
sys.sleep(1500)
print("SEL ready preview")
local got = wait_copy()
if got == PARA then print("SEL preview ok") else print("SEL preview got " .. show(got)) end
wmproto.copy("before")
print(MARK)
auto.open("logview", { patience = 8 })
sys.sleep(2000)
print("SEL ready logview")
got = wait_copy()
if got and got:find(MARK, 1, true) then print("SEL logview ok " .. #got)
else print("SEL logview got " .. show(got)) end
print("SEL done")
'''


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    script = " ".join(line.strip() for line in (SCRIPT % (PARA, MARK)).splitlines()
                      if line.strip())

    # The clipboard read from the script beside the windows, which only a
    # person's paste may do otherwise (`wm.lua`, *The clipboard.*).
    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, saved + ["-fw_cfg", "name=opt/kosmos/cliptest,string=1"])
    try:
        guest = R.Guest(image, 300)
    finally:
        setattr(R, board, saved)
    fails = []
    passed = 0

    def said(pattern, since, what, limit=90):
        end = time.monotonic() + limit
        rx = re.compile(pattern, re.M)
        while time.monotonic() < end:
            guest._read_available()
            m = rx.search(guest.seen, since)
            if m:
                return m
            time.sleep(0.2)
        raise R.Failure(f"waited {limit} s for {what}")

    try:
        guest.wait_for("kosmos> ", "the prompt")
        guest.type('D = ""')
        for at in range(0, len(script), 400):
            guest.type('D = D .. [==[%s]==]' % script[at:at + 400])
            time.sleep(0.2)
        mark = len(guest.seen)
        guest.type('print("WROTE", #D, fs.write("/Home/select.lua", D))')
        wrote = guest.wait_for_line("WROTE\t", "the script written", mark)
        if "true" not in wrote or str(len(script)) not in wrote:
            raise R.Failure("the script was not written whole: %r" % wrote)
        mark = len(guest.seen)
        guest.type('print("STARTUP", fs.write("/Home/Preferences/startup", '
                   '{ items = { "/Home/select.lua" } }))')
        guest.wait_for_line("STARTUP", "the Startup setting", mark)
        start = len(guest.seen)
        guest.type("wm")

        # The screen: the strip's width, and the backdrop's foot under it.
        desk = said(r"^wm: window Tracker at 0,(\d+) (\d+)x(\d+)", start, "the desktop")
        width, height = int(desk.group(2)), int(desk.group(1)) + int(desk.group(3))
        lay = said(r"^SEL layout (\d+) (\d+) (\d+)", start, "the layout")
        head, page_top, gh = (int(g) for g in lay.groups())

        def to(x, y):
            guest.mouse_to(*R._to_tablet(x, y, width, height))

        def drag(a, b):
            to(*a)
            time.sleep(0.4)
            guest.mouse_button(True)
            time.sleep(0.3)
            for k in range(1, 6):
                to(a[0] + (b[0] - a[0]) * k // 5, a[1] + (b[1] - a[1]) * k // 5)
                time.sleep(0.2)
            guest.mouse_button(False)
            time.sleep(0.6)

        def window(title, since):
            m = said(r"^wm: window %s at (\d+),(\d+) (\d+)x(\d+)" % title, since,
                     f"the window manager's line for {title}")
            return tuple(int(g) for g in m.groups())

        # Preview: from the margin left of the first line to below the last.
        ready = said(r"^SEL ready preview", start, "Preview opened")
        wx, wy, ww, wh = window("Preview", start)
        first = (wx + 6, wy + head + page_top - 4 + gh // 2)
        drag(first, (wx + ww - 30, wy + wh - 20))
        guest.sendkey("ctrl-c")
        m = said(r"^SEL preview (ok|got [^\r\n]*)", ready.end(), "Preview's copy")
        if m.group(1) == "ok":
            passed += 1
        else:
            fails.append("Preview: the paragraph was not copied by a drag: " + m.group(1))

        # The Log Viewer: every row shown, from the first to below the last.
        ready = said(r"^SEL ready logview", m.end(), "the Log Viewer opened")
        lx, ly, lw, lh = window("Log", m.end())
        drag((lx + 4, ly + head + 9 + 2), (lx + lw - 40, ly + lh + 30))
        guest.sendkey("ctrl-c")
        m = said(r"^SEL logview (ok \d+|got [^\r\n]*)", ready.end(), "the Log Viewer's copy")
        if m.group(1).startswith("ok"):
            passed += 1
        else:
            fails.append("Log Viewer: the long line was not copied whole by a drag: "
                         + m.group(1))

        said(r"^SEL done", m.end(), "the end of the script", 30)
        if " died: " in guest.seen:
            i = guest.seen.find(" died: ")
            fails.append("something died: %s" % guest.seen[i - 120:][:400])
    except R.Failure as e:
        fails.append(str(e))
        lines = [l for l in guest.seen.splitlines() if l.startswith(("wm: window", "SEL ", "ui: edit", "wm: edit"))]
        fails.extend("  said: " + l for l in lines[-12:])
    finally:
        guest.close()

    if fails or passed < 2:
        print("FAIL: %d of 2 selections copied by a drag:" % passed)
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: a paragraph in Preview and a Log Viewer line selected by a drag and copied "
          "whole (clipboard C3)")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The three dots in twelve windows (`docs/dots.html`, `hig.md` 17), and LLM
Monitor's, whose pages became segments beside them.

The windows that had one header row and no menu each have ⋮ now. Their
rows are published as `menu/more/<row>` (`window:controls`), so an
automation reads them as it reads any control, and this does:

  - each window opens, and its dots hold a row of its own - Passwords'
    sorts, Scheduler's turns, Servers' Start with the Machine - and
    Shortcuts at the foot (Shortcuts' own window has none: it would open
    itself);
  - a row pressed does what the window's button does: This Machine's Full
    Report, then read back ticked.

The script runs in the guest as a startup item, through
`/Kosmos/Libraries/automate.lua`, and says DOTS ok or DOTS FAIL a line.

Usage: run_dots.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

# The window's name, how to open it, and a row of its own its dots hold -
# the start of the row's words, ASCII so the serial line carries them.
APPS = [
    ("Passwords", "", "Last changed"),
    ("Shortcuts", "", "Add a Shortcut"),
    ("Bluetooth", "", "Turn Bluetooth"),
    ("Launcher Editor", "/Kosmos/Deskbar/Games/blocks", "Revert"),
    ("This Machine", "", "Full Report"),
    ("Sound Mixer", "", "Test Tone"),
    ("Scheduler", "", "12 ms"),
    ("Sandboxes", "", "New Sandbox"),
    ("Preferences", "", "Appearance"),
    ("Servers", "", "Start with the Machine"),
    ("GPU Fractal", "", "On the Processor"),
    ("LLM Monitor", "", "Follow the Model"),
    ("Preview", "", "Open"),                 # last: its dots are pressed, and stay open
]

SCRIPT = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local APPS = { %s }
local function say(ok, what) print((ok and "DOTS ok " or "DOTS FAIL ") .. what) end
local function rows(a)
  local out = {}
  for _, c in ipairs(a:controls() or {}) do
    local row = c.address:match("^menu/more/(.*)$")
    if row then out[#out + 1] = row end
  end
  return out
end
local function has(list, start)
  for _, r in ipairs(list) do if r:sub(1, #start) == start then return r end end
end
for _, t in ipairs(APPS) do
  local name, file, own = t[1], t[2], t[3]
  local a, why = auto.open(name, { file = (file ~= "") and file or nil })
  if not a then
    say(false, name .. " did not open: " .. tostring(why))
  else
    local list = {}
    for _ = 1, 40 do
      list = rows(a)
      if #list > 0 then break end
      sys.sleep(5)
    end
    say(has(list, own) ~= nil, name .. "'s dots hold " .. own .. ": " .. table.concat(list, " | "))
    if name ~= "Shortcuts" then
      say(has(list, "Shortcuts") ~= nil, name .. "'s dots end in Shortcuts")
    end
    if name == "Preview" then
      local ok, no = a:press("button/more")
      sys.sleep(25)
      say(ok ~= nil, "Preview's dots pressed: " .. tostring(no))
    end
    if name == "This Machine" then
      local ok, no = a:press("menu/more/Full Report")
      sys.sleep(25)
      say(ok and a:read("menu/more/Full Report") == "on",
          "This Machine's Full Report from the dots, read back " ..
          tostring(a:read("menu/more/Full Report")) .. " " .. tostring(no))
    end
  end
end
print("DOTS done")
'''

CHECKS = 2 * len(APPS) + 2              # its own row and Shortcuts, less one, two presses, the menu


def main():
    image = "build/x86_64/kosmos.elf" if len(sys.argv) < 2 else sys.argv[1]
    apps = ", ".join('{ "%s", "%s", "%s" }' % a for a in APPS)
    script = " ".join(line.strip() for line in (SCRIPT % apps).splitlines() if line.strip())

    guest = R.Guest(image, 240)
    fails = []

    try:
        guest.wait_for("kosmos> ", "the prompt")
        # In pieces: a line at the prompt is shorter than the script.
        guest.type('D = ""')
        for at in range(0, len(script), 400):
            guest.type('D = D .. [=[%s]=]' % script[at:at + 400])
            time.sleep(0.2)
        mark = len(guest.seen)
        guest.type('print("WROTE", #D, fs.write("/Home/dots.lua", D))')
        wrote = guest.wait_for_line("WROTE\t", "the script written", mark)
        if "true" not in wrote or str(len(script)) not in wrote:
            fails.append("the script was not written whole: %r, %d wanted" % (wrote, len(script)))
        mark = len(guest.seen)
        guest.type('print("STARTUP", fs.write("/Home/Preferences/startup", '
                   '{ items = { "/Home/dots.lua" } }))')
        guest.wait_for_line("STARTUP", "the Startup setting", mark)
        guest.type("wm")

        # Lines the script printed, not the typed script echoed back.
        done = re.compile(r"^DOTS done\r?$", re.M)
        end = time.time() + 200
        while time.time() < end and not done.search(guest.seen):
            guest._read_available()
            time.sleep(0.5)

        said = re.findall(r"^DOTS (ok|FAIL) ([^\r\n]*)", guest.seen, re.M)
        if not done.search(guest.seen):
            lines = [l for l in guest.seen.splitlines()
                     if re.search(r"DOTS|dots\.lua|wm: launch|error|died", l)]
            fails.append("the script did not finish: %d lines said; the last of it:\n    %s"
                         % (len(said), "\n    ".join(lines[-12:])))
        fails += [what for verdict, what in said if verdict == "FAIL"]
        # The dots pressed open the menu: the kit says where its rows are.
        # Pressed by name only, they had done nothing in a header since
        # 0.12.233 (`testing.md` 18.1140).
        if re.search(r"ui: Preview's menu item Open", guest.seen):
            said.append(("ok", "Preview's dots opened its menu"))
        else:
            fails.append("Preview's dots, pressed, opened no menu")
        if " died: " in guest.seen:
            at = guest.seen.find(" died: ")
            fails.append("something died: %s" % guest.seen[at - 80:][:300])
        passed = sum(1 for verdict, _ in said if verdict == "ok")
    finally:
        guest.close()

    if fails or passed < CHECKS:
        print("FAIL: %d of %d checks on the three dots in twelve windows:"
              % (len(fails) or CHECKS - passed, CHECKS))
        for f in fails:
            print("  " + f)
        for verdict, what in said:
            print("  | DOTS %s %s" % (verdict, what))
        return 1

    print("PASS: %d checks on the three dots in twelve windows (each one's own row and "
          "Shortcuts at the foot, and This Machine's Full Report pressed from them)" % passed)
    return 0


if __name__ == "__main__":
    sys.exit(main())

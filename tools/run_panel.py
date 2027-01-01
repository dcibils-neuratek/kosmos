#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Open and Save window in a process of its own (docs/confine.md C6).

A program held to one folder asks for a file in another. The person chooses
one with the keyboard, and the program reads and writes that file and nothing
beside it. It saves under a new name, cancels, and fails to press the panel's
buttons or to answer in its place. A program that declares nothing asks the
same way. The Text Editor opens and saves a file through it, and a panel whose
program ends closes.

Usage: run_panel.py IMAGE
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
SHOT = os.path.join(ROOT, "build", "x86_64", "kosmos-panel-%s.ppm")

PROBE = r'''
local panel = use("/Kosmos/Libraries/panel.lua")
local auto = use("/Kosmos/Libraries/automate.lua")

local function say(what, got) print(NAME .. " " .. what .. ": " .. tostring(got)) end

-- The same program another day: what it was given comes back, and only that.
if args == "later" then
  NAME = "LATER"
  say("before", fs.read("/Home/Private/a.txt"))
  say("asks for it", panel.again("/Home/Private/a.txt"))
  say("reads it", fs.read("/Home/Private/a.txt"))
  say("asks for the neighbour", panel.again("/Home/Private/b.txt"))
  say("reads the neighbour", fs.read("/Home/Private/b.txt"))
  say("reads the lists", fs.list("/Answers/files"))
  print("LATER " .. "done")
  return
end

for _ = 1, 400 do
  if fs.getattr("/Running/wm") then break end
  sys.sleep(25)
end

sys.sleep(1000)

local function ask(what, mode, spec)
  local got

  spec.on_choose = function(path) got = path end
  spec.on_cancel = function() got = "cancelled" end

  local chooser, why = panel[mode](spec)

  if not chooser then return say(what, why) end
  print("ASK" .. "S " .. NAME .. " " .. what)
  chooser:run()
  say(what, got)
end

say("before", fs.read("/Home/Private/a.txt"))
ask("open", "open", { start = "/Home/Private", title = "Take One", endings = { "txt" } })
say("reads it", fs.read("/Home/Private/a.txt"))
say("writes it", fs.write("/Home/Private/a.txt", "changed") and fs.read("/Home/Private/a.txt"))
say("its neighbour", fs.read("/Home/Private/b.txt"))
say("its folder", #(fs.list("/Home/Private") or {}))
say("deletes the neighbour", fs.send("/Home/Private/b.txt", { type = "delete" }))
panel.keep("/Home/Private/a.txt")
panel.keep("/Home/Private/b.txt")

local function show(what, folder)
  local r, why = fs.send("/Running/wm", { type = "launch", program = "tracker", args = folder })
  say(what, r and "shown" or why)
end

show("shows its folder", "/Home/Private")
show("shows another", "/Home/Other/x")
ask("save", "save", { start = "/Home/Private", title = "Keep One", name = "new.txt" })
say("saves", fs.write("/Home/Private/new.txt", "new") and fs.read("/Home/Private/new.txt"))
ask("ending", "save", { start = "/Home/Private", title = "Keep Two", name = "v1.2", endings = { "txt", "text" } })
say("saves with it", fs.write("/Home/Private/v1.2.txt", "two") and fs.read("/Home/Private/v1.2.txt"))
ask("taken", "save", { start = "/Home/Other/x", title = "Keep Three", name = "d", endings = { "txt" } })
ask("cancel", "open", { start = "/Home/Private", title = "Leave One" })
ask("nowhere", "open", { start = "/Home/Not There", title = "Lost One" })

local r, why = fs.send("/Running/wm", { type = "panel_asked" })
say("another's question", r and "told" or why)
r, why = fs.send("/Running/wm", { type = "panel_answer", chosen = "/Home/Private/b.txt" })
say("another's answer", r and "taken" or why)

-- Asks and presses the button itself, from a second program.
fs.write("/Home/Papers/presser.lua", [[
local auto = use("/Kosmos/Libraries/automate.lua")
local a

for _ = 1, 60 do
  a = auto.app("Press One")
  if a then break end
  sys.sleep(25)
end

local ok, why = nil, "no window"
if a then ok, why = a:press("Open") end
print("PRESSER " .. (ok and "pressed" or tostring(why)))
]])
run("/Home/Papers/presser.lua", "", true)
ask("pressed", "open", { start = "/Home/Private", title = "Press One" })
print("PROBE " .. "done")

fs.send("/Running/wm", { type = "launch", program = "/Home/held.lua", args = "later", wait = false })
fs.send("/Running/wm", { type = "launch", program = "texteditor" })
local c = panel.open{ start = "/Home/Private", title = "Orphan" }
print("ORPHAN " .. "asked")
sys.sleep(700)
'''


def main():
    work = scratch.directory("panel")
    disk = os.path.join(work, "disk.img")
    held = []

    def put(at, text):
        path = os.path.join(work, str(len(held)))
        with open(path, "w") as f:
            f.write(text)
        held.append("%s:%s" % (path, at))

    put("/Home/held.lua", "-- kosmos: folders Papers\nlocal NAME = \"HELD\"\n" + PROBE)
    put("/Home/Papers/mine.txt", "mine")
    put("/Home/Documents/letter.txt", "Dear")
    put("/Home/Private/a.txt", "first")
    put("/Home/Private/b.txt", "second")
    put("/Home/Private/c.doc", "third")
    put("/Home/Other/x/d.txt", "fourth")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "32"] + held, check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                              # noqa: E402

    # As on a machine in use: who may press another program's buttons is asked.
    R.X86_ARGS = R.without_word(R.X86_ARGS, "consent")
    guest = R.Guest(IMAGE, 100)
    failed, checks = [], 0

    def check(ok, what):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(what)

    def panel(title, keys, since, shot=None):
        """Waits for the window `title` and presses `keys` in it."""
        guest.wait_for("wm: window %s at " % title, "the window %s" % title, since)
        time.sleep(0.8)
        if shot:
            with open(SHOT % shot, "wb") as f:
                f.write(guest.screendump())
        for k in keys:
            guest.sendkey(k)
            time.sleep(0.15)

    def cancel(title, spot=None):
        """Clicks Cancel, left of Open, or `spot` in the window."""
        at = re.findall(r"wm: window %s at (\d+),(\d+) (\d+)x(\d+)" % title, guest.seen)[-1]
        x, y, w, h = (int(v) for v in at)
        screen = R.parse_ppm(guest.screendump())
        dx, dy = spot or (w - 12 - 96 - 104 + 48, h - 72 + 22)
        guest.mouse_to(*R._to_tablet(x + dx, y + dy, screen[0], screen[1]))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)

    def said(what, name="HELD"):
        m = re.search(r"^%s %s: (.*?)\r?$" % (name, re.escape(what)), guest.seen, re.M)
        return m.group(1) if m else "nothing"

    try:
        guest.wait_for("kosmos>", "a prompt")
        guest.type("run /Home/held.lua &")
        time.sleep(0.5)
        guest.type("wm")
        panel("Take One", ["ret"], 0, "open")
        panel("Keep One", ["ret"], 0, "save")
        panel("Keep Two", ["ret"], 0)
        panel("Keep Three", ["ret"], 0)
        asked = guest.wait_for_line("panel: replace d.txt?", "Replace asked of the name with its ending")
        time.sleep(0.5)
        cancel("Keep Three", [int(v) for v in re.search(r"cancel (\d+),(\d+)", asked).groups()])
        time.sleep(0.5)
        cancel("Keep Three")
        panel("Leave One", [], 0)
        since = len(guest.seen)
        cancel("Leave One")
        guest.wait_for("HELD cancel: ", "Cancel's answer", since)
        panel("Lost One", [], since)
        cancel("Lost One")
        panel("Press One", [], since)
        guest.wait_for("PRESSER ", "what pressing it gave", since)
        time.sleep(0.5)
        check("HELD pressed: " not in guest.seen, "a held program chose its own file")
        guest.sendkey("ret")
        guest.wait_for("PROBE done", "the probe's end", since)
        guest.wait_for("wm: window Orphan at ", "the last panel", since)
        # Its second start is from the desktop, which asks about Papers.
        place = guest.wait_for_line("wm: window App Access at ", "the question", since)
        spots = guest.wait_for_line("allowapp: asks at ", "its buttons", since)
        x, y = map(int, re.match(r"(\d+),(\d+)", place).groups())
        ax, ay = map(int, re.search(r"and (\d+),(\d+)", spots).groups())
        time.sleep(1.0)
        guest.mouse_to(*R._to_tablet(x + ax, y + 46 + ay, 1920, 1080))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        guest.wait_for("LATER done", "what it has another day", since)
        guest.wait_for("wm: closed Orphan", "it to close when its program ended", since)

        # The Text Editor: Ctrl O, the letter chosen, a word typed and saved.
        time.sleep(0.5)
        since = len(guest.seen)
        guest.sendkey("ctrl-o")
        panel("Open", ["ret"], since)
        guest.wait_for("wm: closed Open", "the panel to close", since)
        time.sleep(0.5)
        for k in ("ctrl-end", "o", "k", "ctrl-s"):
            guest.sendkey(k)
            time.sleep(0.15)
        guest.wait_for("texteditor: saved 1 lines to /Home/Documents/letter.txt", "it to save there", since)
        guest.wait_for("filepanel: remembered for /Kosmos/Apps/texteditor.lua: /Home/Documents/letter.txt",
                       "the letter kept for Open Recent", since)
        guest.sendkey("ctrl-shift-s")
        panel("Save", ["ret"], since, "replace")
        guest.wait_for("panel: replace letter.txt?", "Replace asked", since)

        # Its own close button, with the panel open: nothing of it is lost.
        since = len(guest.seen)
        at = [m for m in re.finditer(r"wm: window ([^\r\n]*Text Editor) at (\d+),(\d+) (\d+)x(\d+)", guest.seen)][-1]
        left, top, wide = int(at.group(2)), int(at.group(3)), int(at.group(4))
        guest.mouse_to(*R._to_tablet(left + wide - 23, top + 23, 1920, 1080))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)
        guest.wait_for("waits for its panel", "the editor to stay for its panel", since)
        time.sleep(2.5)
        guest._read_available()
        check("not responding" not in guest.seen[since:] and "closed letter.txt" not in guest.seen[since:],
              "closing the editor with its panel open ended it")
        with open(SHOT % "replace", "wb") as f:
            f.write(guest.screendump())
        check(re.search(r"panel: save at \d+,\d+ for /Kosmos/Apps/texteditor.lua, in /Home/Documents", guest.seen),
              "Save As did not start in the letter's folder")
    except R.Failure as e:
        failed.append(str(e)[:600])
    finally:
        guest._read_available()
        guest.close()

    for what, want in (("before", "nil"), ("open", "/Home/Private/a.txt"), ("reads it", "first"),
                       ("writes it", "changed"), ("its neighbour", "nil"), ("save", "/Home/Private/new.txt"),
                       ("saves", "new"), ("cancel", "cancelled"), ("shows its folder", "shown"),
                       ("shows another", "/Kosmos/Apps/tracker.lua: the program that asked for it has no access to /Home/Other/x"), ("deletes the neighbour", "nil"),
                       ("another's question", "nobody asked for a panel"),
                       ("another's answer", "nobody asked for a panel")):
        check(said(what) == want, "%s: %s, where %s was due" % (what, said(what), want))

    for what, want in (("before", "nil"), ("asks for it", "true"), ("reads it", "changed"),
                       ("asks for the neighbour", "nil"), ("reads the neighbour", "nil"), ("reads the lists", "nil")):
        check(said(what, "LATER") == want, "later, %s: %s, where %s was due" % (what, said(what, "LATER"), want))

    check(said("ending") == "/Home/Private/v1.2.txt" and said("saves with it") == "two",
          "a name typed without its ending: %s, %s" % (said("ending"), said("saves with it")))
    check(said("taken") == "cancelled", "a name taken with its ending: " + said("taken"))
    check(said("nowhere") == "cancelled" and re.search(r"panel: open at \d+,\d+ for /Home/held.lua, in /Home\r", guest.seen),
          "a folder that is not there: " + said("nowhere"))
    check(re.search(r"^PRESSER .*only a person answers this", guest.seen, re.M), "pressing it was not refused")
    check("stack traceback" not in guest.seen, "a program failed")

    if failed:
        for f in failed:
            print("panel: FAIL: " + f)
        print("\n".join(l for l in guest.seen.splitlines()
                        if re.search(r"HELD|LATER|PRESSER|panel|ASKS|rror|traceback|ORPHAN", l))[-5000:])
        print("FAIL: the Open and Save window in its own process")
        return 1

    print("PASS: %d checks: a held program gets the file a person chose and nothing beside it, only a person "
          "presses the panel, what it was given comes back another day, and the Text Editor opens and saves through it" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

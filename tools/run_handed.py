#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Files dropped on a program held to its folders, and pasted into it
(`docs/confine.md` C5).

Three windows. `Taker` is held to no folder. `Giver` reaches all of /Home,
and `Sly` is held to /Home/Papers. With the mouse, each of the last two drags
two files onto Taker and copies two more, which Taker pastes. Taker has to
read and write what Giver gave, and of what Sly gave only the file Sly
reaches itself.

`Steps` steps through folders: the panel gives it the file a person chose, and
the folder of that file to read.

Usage: run_handed.py IMAGE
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

IMAGE = sys.argv[1]

WINDOW = r'''
for _ = 1, 400 do
  if fs.getattr("/Running/wm") then break end
  sys.sleep(25)
end

sys.sleep(1000)

local ui = use("/Kosmos/Libraries/ui.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local win = ui.window{ title = NAME, w = 260, h = 160, x = X, y = 500, drops = true }
local root = ui.view{ x = 0, y = 0, w = 260, h = 160 }
local from

local function took(how, text)
  for path in tostring(text):gmatch("[^\n]+") do
    print(("TOOK %s %s: %s, %s"):format(how, path, tostring(fs.read(path)),
          fs.write(path, how) and "changed" or "not changed"))
  end
  print("TOOK " .. how .. " all")
end

function root:mouse(action, x, y)
  if action == "press" then
    from = { x = x, y = y }
    if DRAGS then
      print(NAME .. " copied " .. tostring((wmproto.copy_kinds{ files = COPIES })))
    else
      took("paste", (wmproto.paste_into("files")))
    end
  elseif action == "move" and from and DRAGS and math.abs(x - from.x) > 4 then
    from = nil
    ui.drag(win, "files", table.concat(DRAGS, "\n"), "files")
    print(NAME .. " drags")
  elseif action == "release" then
    from = nil
  end

  return true
end

function root:drop(kind, payload)
  took("drop", payload)
  ui.dropped(win, true, 1, nil)
  return true
end

win:add(root)
win:run()
'''

# A program whose line says `neighbours`: a press opens the panel.
STEPS = r'''-- kosmos: folders neighbours
-- kosmos: application
for _ = 1, 400 do
  if fs.getattr("/Running/wm") then break end
  sys.sleep(25)
end

sys.sleep(1000)

local ui = use("/Kosmos/Libraries/ui.lua")
local win = ui.window{ title = "Steps", w = 260, h = 160, x = 1300, y = 500 }
local root = ui.view{ x = 0, y = 0, w = 260, h = 160 }

function root:mouse(action)
  if action ~= "press" then return false end

  local READ = [[ return tostring(fs.read(...)) ]]

  win:ask(READ, "/Home/Private/a 1.txt", function(before)
  use("/Kosmos/Libraries/panel.lua").open{ start = "/Home/Private", title = "Step", on_choose = function(path)
    print("STEPS " .. path .. ", beside it " .. tostring(fs.read("/Home/Private/a2.txt")) .. ", "
          .. (fs.write("/Home/Private/a2.txt", "x") and "changed" or "not changed") .. ", elsewhere "
          .. tostring(fs.read("/Home/Papers/mine1.txt")))
    win:ask(READ, path, function(after) print("STEPS worker " .. before .. ", then " .. after) end)
  end }:run()
  end)
  return true
end

win:add(root)
win:run()
'''

FILES = {
    "/Home/steps.lua": STEPS,
    "/Home/taker.lua": ("-- kosmos: folders none\n-- kosmos: application\n"
                        "local NAME, X, DRAGS, COPIES = 'Taker', 900\n" + WINDOW),
    "/Home/giver.lua": ("-- kosmos: folders Private\n-- kosmos: application\nlocal NAME, X = 'Giver', 100\n"
                        "local DRAGS = { '/Home/Private/a 1.txt', '/Home/Private/a2.txt' }\n"
                        "local COPIES = { '/Home/Private/b1.txt', '/Home/Private/b2.txt' }\n" + WINDOW),
    "/Home/sly.lua": ("-- kosmos: folders Papers\n-- kosmos: application\nlocal NAME, X = 'Sly', 500\n"
                      "local DRAGS = { '/Home/Papers/mine1.txt', '/Home/Private/c1.txt' }\n"
                      "local COPIES = { '/Home/Papers/mine2.txt', '/Home/Private/c2.txt' }\n" + WINDOW),
}

for _name in ("Private/a 1", "Private/a2", "Private/b1", "Private/b2", "Private/c1", "Private/c2",
              "Papers/mine1", "Papers/mine2"):
    FILES["/Home/%s.txt" % _name] = "in " + _name

# What Taker says of each file.
CAN, CANNOT = "in %s, changed", "nil, not changed"
WANT = (("drop", "Private/a 1", CAN), ("drop", "Private/a2", CAN), ("paste", "Private/b1", CAN),
        ("paste", "Private/b2", CAN), ("drop", "Papers/mine1", CAN), ("drop", "Private/c1", CANNOT),
        ("paste", "Papers/mine2", CAN), ("paste", "Private/c2", CANNOT))


def main():
    work = scratch.directory("handed")
    disk = os.path.join(work, "disk.img")
    held = []

    for at, text in FILES.items():
        path = os.path.join(work, str(len(held)))
        with open(path, "w") as f:
            f.write(text)
        held.append("%s:%s" % (path, at))

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "32"] + held, check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                              # noqa: E402

    R.X86_ARGS = R.without_word(R.X86_ARGS, "cliptest")
    guest = R.Guest(IMAGE, 60)
    failed = []

    def place(title):
        x, y, w, h = (int(v) for v in re.findall(r"wm: window %s at (\d+),(\d+) (\d+)x(\d+)" % title,
                                                 guest.seen)[-1])
        return x + w // 2, y + h - 40

    def move(x, y):
        guest.mouse_to(*R._to_tablet(x, y, 1920, 1080))
        time.sleep(0.2)

    def press(title):
        move(*place(title))
        guest.mouse_button(True)
        time.sleep(0.3)

    try:
        guest.wait_for("kosmos>", "a prompt")
        for name in ("taker", "giver", "sly", "steps"):
            guest.type("run /Home/%s.lua &" % name)
            time.sleep(0.3)
        guest.type("wm")
        for title in ("Taker", "Giver", "Sly", "Steps"):
            guest.wait_for("wm: window %s at " % title, "the window %s" % title)
        time.sleep(2)

        for title in ("Giver", "Sly"):
            since = len(guest.seen)
            press(title)
            guest.wait_for("%s copied " % title, "its copy", since)
            x, y = place(title)
            for step in (10, 30, 60):
                move(x + step, y)
            guest.wait_for("%s drags" % title, "its drag", since)
            move(*place("Taker"))
            guest.mouse_button(False)
            guest.wait_for("TOOK drop all", "the drop", since)
            time.sleep(0.5)
            press("Taker")
            guest.mouse_button(False)
            guest.wait_for("TOOK paste all", "the paste", since)
            time.sleep(0.5)

        since = len(guest.seen)
        press("Steps")
        guest.mouse_button(False)
        guest.wait_for("panel: open at ", "the panel", since)
        time.sleep(1)
        guest.sendkey("ret")
        guest.wait_for("STEPS worker ", "what its worker reads", since)
        time.sleep(0.5)
        guest._read_available()
        if "STEPS /Home/Private/a 1.txt, beside it drop, not changed, elsewhere nil" not in guest.seen:
            failed.append("a program that steps through folders: " + guest.wait_for_line("STEPS ", "its line", since))
        if "STEPS worker nil, then drop" not in guest.seen:
            failed.append("its worker: " + guest.wait_for_line("STEPS worker ", "its line", since))
    except R.Failure as e:
        failed.append(str(e)[:600])
    finally:
        guest._read_available()
        guest.close()

    for how, name, want in WANT:
        want = want % name if "%" in want else want
        m = re.search(r"TOOK %s /Home/%s\.txt: (.*?)\r?\n" % (how, name), guest.seen)
        got = m.group(1) if m else "nothing said"
        if got != want:
            failed.append("%s of %s: %s, where %s was due" % (how, name, got, want))

    if failed:
        for f in failed:
            print("handed: FAIL: " + f)
        print("\n".join(l for l in guest.seen.splitlines()
                        if re.search(r"TOOK|STEPS|Giver|Sly|Taker|panel|rror|traceback", l))[-4000:])
        print("FAIL: files dropped on a held program and pasted into it")
        return 1

    print("PASS: %d files dropped on a held program or pasted into it: it reads and changes them, but for "
          "those their source does not reach; one that steps through folders reads beside the file chosen" % len(WANT))
    return 0


if __name__ == "__main__":
    sys.exit(main())

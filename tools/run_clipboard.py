#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Every application answers Control-A, C, X and V (`docs/clipboard.md` C2,
check 1).

Each application in the image is opened in turn by a startup script, which
says `CLIP ready <name> <title>` once a window of that program is the one
the keys go to - asked of the window manager, never guessed from a name in
/Running - and opens the next only after the window manager has routed the
last of the four keys to it (`wm: edit paste -> <title>:` in `sys.log`).
Every key has to reach the window the line names. The four keys are then
pressed through QEMU's keyboard, so they take the path a person's do: the
board, the console, the window manager, and the kit in the window, which
makes edits of them (`keys.md` K5). And each one has to be answered, in the
log:

  - the window manager says what it did with it - `wm: edit copy -> Clock:
    nothing` for a window whose header says `copies nothing`, which it
    answers itself with the kit's notice; `a key` for `copies keys`; `sent`
    for the rest, which get the key;
  - and a window it was sent to says what it made of it - `ui: edit copy in
    Calculator: notice ...`, the kit; or PDF Viewer's and Mail's own lines,
    which take some of the four themselves; or `wm: edit notice`, the
    plate a window with its own loop asked the window manager to draw.

Silence fails: a key sent and nothing said back is the window that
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
    "filepanel": "shows what another program asked for, and needs that program",
    "allowdrive": "asks a question only the window manager can put to it",
    "allowapp": "asks a question only the window manager can put to it",
    "info": "Get Info needs a file to tell about",
    "stuck": "the window that never answers, on purpose (`run_nowait.py`)",
    "linux": "needs Alpine's disk, which this image does not carry",
    "sysbench": "runs a benchmark for a minute, holding every core",
    "quick": "the popup under the strip, gone when the focus leaves it",
    "power": "Shut Down, whose window is the one that turns the machine off",
    "wmlatency": "times two hundred round trips in a window it closes itself a "
                 "second later (`run_screenshot.py` runs it)",
}

# What an application is opened with, when it opens no window without it.
ARGS = {
    "notifications": "panel",          # the banners have no window while quiet
    "launcheredit": "/Kosmos/Deskbar/Work/calc",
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

#
# Opened through the window manager's own `launch` with `front`, so a program
# that has a window already - Tracker, whose name the desktop's backdrop holds
# in /Running - has it raised rather than another name found for it; then
# waited for until the window the keys go to is that program's. A window that
# never comes to the front is said as `-`, and the suite fails it rather than
# pressing keys into whatever was there before.
#
# **Its title is waited for until it stops changing**, three polls the
# same: Photo is "Photo" until its picture is read and then "Photo -
# test-pattern.png", and keys pressed in between were said to go to two
# windows.
#
# And the next application is opened only once the window manager has said
# where the paste went - the last of the four keys - and the window has
# answered it, so a key can never land in a window opened after it was
# pressed. Both waits are for the thing, with a limit only for when it never
# comes.
#
# **Then the application is ended**, as `end_process` does for the Deskbar,
# and only then is the next one opened. Every application started here is
# in the compositor's band (`init.lua`, *The screen to everything*), and on
# the one processor the x86-64 harness boots, a demo left drawing flat out -
# Solar System, Camera - starved the network stack and `mdnsd`, which sit
# in the normal band, for as long as it ran. Tracker, opened after Solar
# System, then waited on `/Discovery` in its first pass and answered none of
# the four keys; Window Latency and Kosmos Write opened too slowly for the
# script's old six seconds, and their keys went to Solar System. One
# application at a time is also what the check means: each answers on its
# own, with nothing of the last one's still running.
#
# The script is typed over the serial line, which does not keep a backslash,
# so nothing in it is written with an escape: a `\n` arrived as `n`, the
# answers were never found, and every application waited out its minute.
#
SCRIPT = r'''
local APPS = { %s }
local ARGS = { %s }
local ANSWERS = { "ui: edit paste in ", "wm: edit notice -> ", "pdfview: copied", "pdfview: copy: nothing", "pdfview: selected", "mail: edit " }
local tick_hz = (sys.info() or {}).tick_hz or 250
local function front()
  local from = 1
  while from do
    local ok, r = pcall(fs.send, "/Running/wm", { type = "windows", from = from })
    if not ok or type(r) ~= "table" or type(r.windows) ~= "table" then return nil end
    for _, w in ipairs(r.windows) do
      if w.focused then return w end
    end
    from = r.more
  end
end
local function stem(p)
  return type(p) == "string" and p:match("([^/]+)%%.lua$") or nil
end
local function last(text, mark)
  local at, from = nil, 1
  while true do
    local i = text:find(mark, from, true)
    if not i then return at end
    at, from = i, i + 1
  end
end
for _, name in ipairs(APPS) do
  pcall(fs.send, "/Running/wm", { type = "launch", program = name, args = ARGS[name], quiet = true, front = true })
  local title, pid
  for _ = 1, 300 do
    local w = front()
    if w and stem(w.program) == name and type(w.title) == "string" and not w.title:find("%%c") then
      title, pid = w.title, w.pid
      break
    end
    sys.sleep(math.max(1, tick_hz // 10))
  end
  local same = 0
  for _ = 1, 40 do
    if not title or same >= 3 then break end
    sys.sleep(math.max(1, tick_hz // 10))
    local w = front()
    if w and w.pid == pid and w.title ~= title and type(w.title) == "string" then
      title, same = w.title, 0
    else
      same = same + 1
    end
  end
  local mark = "CLIP ready " .. name .. " " .. (title or "-")
  print(mark)
  if title then
    local paste = "wm: edit paste -> " .. title .. ": "
    for _ = 1, 240 do
      local log = sys.log(65536) or ""
      local at = last(log, mark)
      local p = at and log:find(paste, at, true)
      if p then
        local said = log:sub(p + #paste, p + #paste + 3)
        if said ~= "sent" then break end
        local answered = false
        for _, a in ipairs(ANSWERS) do
          if log:find(a, p, true) then answered = true end
        end
        if answered then break end
      end
      sys.sleep(math.max(1, tick_hz // 4))
    end
    if pid then
      pcall(fs.send, "/Running/wm", { type = "end_process", pid = pid })
    end
  end
end
print("CLIP done")
'''

# The window manager's line for an intent, and the answers a window gives.
WM_LINE = re.compile(r"^wm: edit (\w+) -> (.*?): (nothing|a key|sent|no window)", re.M)
ANSWER = re.compile(r"^(ui: edit (\w+) in .*?: (done|notice)"
                    r"|wm: edit notice -> "
                    r"|pdfview: (copied|copy: nothing|selected)"
                    r"|mail: edit (\w+))", re.M)


def check_app(guest, name, title, fails):
    """The four keys pressed in `name`'s window, called `title`, and each
    answered."""
    said = 0
    target = title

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

        # All four go to the window that was in front when they were
        # pressed: a key that reached another went to a window that was not
        # the application's, or that opened after it was pressed.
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
    args = ", ".join('["%s"] = "%s"' % (n, ARGS[n]) for n in mine if n in ARGS)
    script = " ".join(line.strip() for line in (SCRIPT % (apps, args)).splitlines()
                      if line.strip())

    guest = R.Guest(image, 300)
    fails = []
    passed = 0
    seen_apps = 0

    try:
        guest.wait_for("kosmos> ", "the prompt")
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
        # The guest waits up to 30 s for each window to come to the front and
        # moves on as soon as its keys are routed, so the limit, counted from
        # the part, only matters when something never comes.
        end = time.monotonic() + 60 + 45 * len(mine)

        while time.monotonic() < end:
            guest._read_available()
            m = ready.search(guest.seen, at)
            if m:
                at = m.end()
                seen_apps += 1
                if m.group(2).strip() == "-":
                    fails.append(f"{m.group(1)}: its window never came to the front")
                    continue
                passed += check_app(guest, m.group(1), m.group(2).strip(), fails)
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

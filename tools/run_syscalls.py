#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Random input for every system call (`docs/security.md` X1).

A program with nothing granted to it (`user/kits/syscalltest`) calls the
kernel with random numbers and arguments, from one thread or four, a seed
each. Many are started, a few at a time, and may end in any way they like.
What is held:

  * Nebula never stops, and says nothing of a fault of its own;
  * no server is ended, and nothing it started is past ending;
  * its pools - processes, threads, endpoints, regions, address spaces -
    come back to where they were, and its memory nearly;
  * the prompt still answers.

Usage: run_syscalls.py IMAGE APPS [--seeds N] [--first N] [--ms N]
"""

import argparse
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                               # noqa: E402

ROOT = os.path.dirname(HERE)
AT_ONCE = 4
LOG = os.path.join(ROOT, "build", "gate", "syscalls-serial.log")
WARM = 12           # seeds run before the pools are first counted

ATTACK = """-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Random system calls from one seed (`tools/run_syscalls.py`).
-- kosmos: image syscalltest.elf
local seed, threads, ms = args:match("(%d+) (%d+) (%d+)")
local calls, accepted, done = use("syscalltest.elf").attack(math.tointeger(seed), math.tointeger(threads), math.tointeger(ms))
fs.write("/Temporary/attack." .. seed, ("%d %d %d"):format(calls, accepted, done))
"""

SIEGE = """-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Runs `attack.lua` for many seeds and counts Nebula's pools around them.
local first, seeds, warm, at_once, ms = args:match("(%d+) (%d+) (%d+) (%d+) (%d+)")
first, seeds, warm, at_once, ms = math.tointeger(first), math.tointeger(seeds), math.tointeger(warm),
                                  math.tointeger(at_once), math.tointeger(ms)
local HZ = sys.info().tick_hz
local COUNTED = { "processes_held", "threads_used", "endpoints_used", "regions_used", "spaces_used", "pages_free" }

local ours = {}
for _, p in ipairs(sys.processes()) do ours[p.id] = true end

-- What the attacks started and is still running: themselves and, when `all`,
-- the processes they started.
local function attackers(all)
  local ids, names = {}, {}
  for _, p in ipairs(sys.processes()) do
    if not ours[p.id] and not p.exited and (all or p.name:find("attack")) then
      ids[#ids + 1], names[#names + 1] = p.id, p.name
    end
  end
  return ids, names
end

local function count()
  sys.sleep(HZ)
  local info, said = sys.info(), {}
  for _, k in ipairs(COUNTED) do said[#said + 1] = k .. "=" .. tostring(info[k]) end
  local held = 0
  for _, p in ipairs(sys.processes()) do held = held + p.held end
  said[#said + 1] = "held_by_processes=" .. held
  return table.concat(said, " ")
end

local told, calls, accepted, stuck = 0, 0, 0, {}

local function round(from, to)
  for seed = from, to, at_once do
    for s = seed, math.min(seed + at_once - 1, to) do
      run("/Home/attack/attack.lua", ("%d %d %d"):format(s, s % 2 == 0 and 4 or 1, ms), true)
    end
    for _ = 1, 40 do
      sys.sleep(HZ // 10)
      if #attackers() == 0 then break end
    end
    -- What still waits in the kernel is ended, as a person would end it.
    local left, names = attackers(true)
    if #left > 0 then print("siege: ending " .. table.concat(names, " ")) end
    for _, id in ipairs(left) do
      if not sys.kill(id) then run("/Kosmos/Programs/kill.lua", tostring(id)) end
    end
    for _ = 1, 30 do
      if #attackers(true) == 0 then break end
      sys.sleep(HZ // 10)
    end
    for _, id in ipairs(attackers(true)) do
      if not stuck[id] then
        stuck[id] = true
        local ok, why = sys.kill(id)
        for _, p in ipairs(sys.processes()) do
          if p.id == id then
            local said = {}
            for k, v in pairs(p) do if k ~= "name" then said[#said + 1] = k .. "=" .. tostring(v) end end
            table.sort(said)
            print("siege: still there, " .. tostring(why or ok) .. ": " .. table.concat(said, " "))
          end
        end
      end
    end
    while sys.wait(true) do end
    for s = seed, math.min(seed + at_once - 1, to) do
      local got = fs.read("/Temporary/attack." .. s)
      if got then
        local c, a = got:match("(%d+) (%d+)")
        told, calls, accepted = told + 1, calls + math.tointeger(c), accepted + math.tointeger(a)
      end
    end
  end
end

round(first, first + warm - 1)
print("siege: before " .. count())
round(first + warm, first + warm + seeds - 1)
print("siege: after " .. count())
print(("siege: %d told, %d calls, %d accepted"):format(told, calls, accepted))
"""


def main():
    ask = argparse.ArgumentParser()
    ask.add_argument("image")
    ask.add_argument("apps")
    ask.add_argument("--seeds", type=int, default=48)
    ask.add_argument("--first", type=int, default=1)
    ask.add_argument("--ms", type=int, default=700)
    o = ask.parse_args()
    x86 = "x86_64" in o.image
    work = scratch.directory("syscalls")
    disk = os.path.join(work, "home.img")
    elf = os.path.join(work, "syscalltest.elf")

    subprocess.run([("x86_64" if x86 else "aarch64") + "-elf-objcopy", "--strip-debug",
                    os.path.join(o.apps, "syscalltest.elf"), elf], check=True)

    for name, text in (("attack.lua", ATTACK), ("siege.lua", SIEGE)):
        with open(os.path.join(work, name), "w") as f:
            f.write(text)

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "128"]
                   + ["%s:/Home/attack/%s" % (os.path.join(work, n), n)
                      for n in ("attack.lua", "siege.lua", "syscalltest.elf")],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R
    R.extra_args(o.image, ["-m", "1024M", "-smp", "4"])
    guest = R.Guest(o.image, 120)
    failed = []

    def until(pattern, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            guest._read_available()
            found = re.search(pattern, guest.seen)
            if found or re.search(r"(?i)panic|init: the shell exited", guest.seen):
                return found
            time.sleep(0.2)
        return None

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        guest.type("run /Home/attack/siege.lua %d %d %d %d %d"
                   % (o.first, o.seeds, WARM, AT_ONCE, o.ms))
        told = until(r"siege: (\d+) told, (\d+) calls, (\d+) accepted", 60 + (o.seeds + WARM) * 3)
        time.sleep(1)
        guest._read_available()
        counts = {}

        for when in ("before", "after"):
            line = re.search(r"siege: %s ([^\r\n]*)" % when, guest.seen)
            counts[when] = dict((k, int(v)) for k, v in re.findall(r"(\w+)=(\d+)", line.group(1))) if line else {}

        if re.search(r"(?i)panic", guest.seen):
            failed.append("Nebula stopped")

        for name in re.findall(r"process \d+ \((console|devices|ramfs|binfs|libfs|appfs|diskfs|keyring|net|audio)\) ended", guest.seen):
            failed.append("the %s server was ended" % name)

        if "has not left after five seconds" in guest.seen:
            failed.append("a process that was ended stayed")

        if told is None:
            failed.append("the siege did not end")
        else:
            if int(told.group(2)) < 5000:
                failed.append("only %s calls were made" % told.group(2))

            for k in counts["before"]:
                if k == "held_by_processes":
                    continue                            # said, to tell a leak from what is held

                moved = counts["after"].get(k, 0) - counts["before"][k]
                room = 512 if k == "pages_free" else 0

                if (moved < -room) if k == "pages_free" else (moved > room):
                    failed.append("%s went from %d to %d" % (k, counts["before"][k], counts["after"].get(k, 0)))

            at = len(guest.seen)
            guest.type("echo still $((40+2))")
            end = time.monotonic() + 20

            while "still 42" not in guest.seen[at:] and time.monotonic() < end:
                time.sleep(0.2)
                guest._read_available()

            if "still 42" not in guest.seen[at:]:
                failed.append("the prompt no longer answered")
    finally:
        with open(LOG, "w") as f:
            f.write(guest.seen)
        guest.close()

    if failed:
        print("FAIL: random system calls (seeds from %d): %s" % (o.first, "; ".join(failed)))
        print("the serial line: " + LOG)
        print(guest.seen[-3000:])
        return 1

    print("PASS: %s random system calls from %d seeds, %s accepted; Nebula up, its pools where they were (%s)"
          % (told.group(2), o.seeds + WARM, told.group(3),
             ", ".join("%s %d" % (k, v) for k, v in counts["after"].items())))
    return 0


sys.exit(main())

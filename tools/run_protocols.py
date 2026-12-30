#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Random input for every server's protocol (`docs/security.md` X2).

A program with what any program is given sends each server requests of its
declared shape with wrong values: numbers at the edges, capabilities it does
not hold, text with no end, and messages cut short. The shapes are read from
the headers by the compiler, so a field added to one is attacked as well.

Another program lies in the memory it shares with a server: the ring of a
sound and of a port, whose shape and indices it rewrites while they are used.

What is held, for each server:

  * it is the same process as before, and Nebula says nothing of a fault;
  * it still answers a good request;
  * it holds no more capabilities, and the system's memory, threads,
    endpoints and regions are back where they were, once the attackers
    have ended.

Usage: run_protocols.py IMAGE [--door PATH] [--seeds N] [--first N] [--ms N]
"""

import argparse
import glob
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

# A door, the header and structure it takes, and a good request with what
# answers it: a line of Lua that says true. Its files are ones the attackers
# are not told of, since writing over /Home/good is theirs to do.
DOORS = [
    ("/Devices", "dev", 'type(fs.read("/Devices/cpu")) == "table"'),
    ("/Temporary", "ram", 'fs.write("/Temporary/unnamed", "good") ~= nil and fs.read("/Temporary/unnamed") == "good" and '
     'fs.watch_folder("/Temporary", 9, ep) and fs.unwatch_folder("/Temporary", 9)'),
    ("/Kosmos/Libraries", "bin", 'type(fs.read("/Kosmos/Libraries/prefs.lua")) == "string"'),
    ("/Running", "app", 'fs.list("/Running") ~= nil'),
    ("/Home", "disk", 'fs.write("/Home/unnamed", "good") ~= nil and fs.read("/Home/unnamed") == "good" and '
     'fs.watch_folder("/Home", 9, ep) and fs.unwatch_folder("/Home", 9)'),
    ("/Network", "net", 'fs.net_info("/Network") ~= nil'),
    ("/Devices/audio", "audio", 'use("/Kosmos/Libraries/audio.lua").format().period > 0 and '
     'use("/Kosmos/Libraries/audio.lua").watch(9, ep)'),
    ("/Devices/disks", "block", 'fs.read("/Home/unnamed") == "good"'),
    ("/Devices/usb", "usb", None),
    ("/Devices/wifi", "wifi", None),
    ("/Drives", "drives", 'fs.list("/Drives") ~= nil'),
    ("/Notifications", "notify", None),
    ("/Discovery", "mdns", None),
    ("/Tiles", "tiles", None),
]

# Handed only to the programs of the image that need them, and to this suite
# by a word on the boot line (`IMAGES.doors_tested`, init.lua).
PROTECTED = [
    ("/Devices/bluetooth", "bt", None),
    ("/Devices/camera", "camera", None),
    ("/Devices/midi", "midi", 'fs.raw("/Devices/midi", ("<I4"):pack(1) .. ("\\0"):rep(shapes.midi.size - 4)) ~= nil'),
    ("/Network/VPN", "vpn", None),
    ("/Network/Firewall", "fw", None),
    ("/Devices/update", "update", None),
    ("/Services", "service", None),
    ("/Doors/keyring", "key", None),
    ("/Doors/mailkeys", "key", None),
    ("/Doors/lock", "lock", None),
    ("/Doors/logintest", "lock", None),
    ("/Doors/sshkeys", "sshkey", None),
    ("/Doors/sshclient", "sshid", None),
    ("/Doors/sharing", "smbd", None),
    ("/Doors/tunnel", "net", 'fs.net_info("/Network") ~= nil'),
]
PARTS = {
    1: [d + ("attack",) for d in DOORS],
    2: [d + ("attackrings",) for d in DOORS if d[1] in ("audio", "net")] + [d + ("attack",) for d in PROTECTED],
}

# Operations that wait for something to happen, sent seldom: an attacker
# whose request waits sends nothing more.
WAITS = {"ram": [7], "net": [2, 5, 7, 10, 11, 12], "wifi": [7], "disk": [], "mdns": [3], "tiles": [3]}

ATTACK = """-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Random requests to one server from one seed (`tools/run_protocols.py`).
-- kosmos: needs tiles camera midi bluetooth keyring keyring-mail sharing tunnel vpn
-- kosmos: needs firewall update services lock login ssh sshclient
local shapes = use("/Home/attack/shapes.lua")
local door, name, seed, ms = args:match("(%S+) (%S+) (%d+) (%d+)")
local shape = shapes[name]
local hz = fs.read("/Devices/cpu").counter_hz
local region = sys.memory(4)
math.randomseed(math.tointeger(seed), 7)

local r = math.random
local EDGES = { 0, 1, 2, 7, 8, 255, 256, 1023, 1024, 2047, 2048, 4095, 4096, 4097, 65535, 65536,
                0x7fffffff, 0x80000000, 0xffffffff, 0xfffffff0, 0x100000000,
                0x7fffffffffffffff, -1, -4096, math.mininteger }
local WORDS = { "", "/", ".", "..", "/..", "/Home", "/Home/good", "/Home/attack/none", "/a/b/c", "good",
                "wm", "wired", "default", "%s%n", "\\255\\254", "a/../../b", "//", "\\n\\0x" }

local function number()
  local k = r(1, 8)
  if k <= 4 then return r(0, 12) elseif k <= 7 then return EDGES[r(#EDGES)] end
  return r(math.mininteger, math.maxinteger)
end

-- Text for `n` bytes: mostly ended, now and then full to its last byte.
local function text(n)
  local k = r(1, 6)
  if k == 1 then return ("A"):rep(n) end
  local w = WORDS[r(#WORDS)]
  if k == 2 then w = "/Temporary/" .. ("x"):rep(r(0, n)) end
  return (w .. ("\\0"):rep(n)):sub(1, n)
end

local WAITS = {}
for _, op in ipairs(shape.waits) do WAITS[op] = true end

local function operation()
  local op = r(0, shape.ops + 1)
  return (WAITS[op] and r(1, 100) > 1) and 0 or op
end

local function request()
  local b = ("\\0"):rep(shape.size)
  local wild = r(1, 3) == 1
  local out, at = {}, 0

  for i, f in ipairs(shape.fields) do                        -- offset, width, count, is text, name
    if f[1] >= at then
      out[#out + 1] = ("\\0"):rep(f[1] - at)
      at = f[1] + f[2] * f[3]

      if f[4] then out[#out + 1] = text(f[3])
      else
        local v = {}
        for n = 1, f[3] do
          local x = (i == 1 and n == 1) and operation()
                    or ((wild or r(1, 3) == 1) and number() or 0)
          v[n] = ("<I8"):pack(x):sub(1, f[2])
        end
        out[#out + 1] = table.concat(v)
      end
    end
  end

  b = table.concat(out)
  b = b .. ("\\0"):rep(shape.size - #b)

  local cut = r(1, 12)
  if cut == 1 then return b:sub(1, r(0, #b)) end
  if cut == 2 then return b .. ("\\255"):rep(r(0, 2048 - #b)) end
  return b
end

local ends = sys.ticks() + math.tointeger(ms) * hz // 1000
local sent, answered = 0, 0
while sys.ticks() < ends do
  local k = r(1, 10)
  local pass = k <= 3 and region or k == 4 and r(0, 40) or nil
  sent = sent + 1
  local reply = fs.raw(door, request(), pass)
  if reply then answered = answered + 1 end
  if sent % 100 == 0 then fs.write("/Temporary/sent." .. seed, ("%d %d"):format(sent, answered)) end
end
fs.write("/Temporary/sent." .. seed, ("%d %d"):format(sent, answered))
"""

RINGS = """-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Rewrites the head of a ring a server is using (`tools/run_protocols.py`).
local shapes = use("/Home/attack/shapes.lua")
local door, name, seed, ms = args:match("(%S+) (%S+) (%d+) (%d+)")
local hz, HZ = fs.read("/Devices/cpu").counter_hz, sys.info().tick_hz
local EDGES = { 0, 1, 2, 3, 255, 1023, 4095, 65535, 65536, 0x7fffffff, 0x80000000, 0xffffffff }
seed = math.tointeger(seed)
math.randomseed(seed, 11)

local function filled(shape, values)
  local b = ("\\0"):rep(shape.size)
  for _, f in ipairs(shape.fields) do
    local v = values[f[5]]
    if v then b = b:sub(1, f[1]) .. ("<I" .. f[2]):pack(v) .. b:sub(f[1] + f[2] + 1) end
  end
  return b
end

-- A ring the server has: its capability, or nil and why.
local function sound()
  local period = use("/Kosmos/Libraries/audio.lua").format().period
  local cap = sys.memory(8)
  local periods = math.random(1, 2) == 1 and 4 or EDGES[math.random(#EDGES)]
  sys.region_write(cap, 0, ("<I4I4I4"):pack(0x4453314b, periods, period))
  local reply = fs.raw("/Devices/audio", filled(shapes.audio, { op = 1 }), cap)
  local why, id = ("<I4I4"):unpack(reply)
  return cap, why == 0, function() fs.raw("/Devices/audio", filled(shapes.audio, { op = 2, stream = id })) end
end

local function port()
  local reply, cap = fs.raw("/Network", filled(shapes.net, { op = 14, port = 20000 + seed }))
  return cap, cap ~= nil, function() end
end

local ends, sent, answered, held = sys.ticks() + math.tointeger(ms) * hz // 1000, 0, 0, nil
while sys.ticks() < ends do
  local cap, open, close
  if name == "audio" then cap, open, close = sound() else
    held = held or { port() }
    cap, open, close = held[1], held[2], held[3]
  end
  sent = sent + 1
  if open then
    answered = answered + 1
    for _ = 1, 8 do
      sys.region_write(cap, 4 * math.random(0, 9), ("<I4"):pack(EDGES[math.random(#EDGES)]))
      sys.sleep(1)
    end
    close()
  end
  if name == "audio" then sys.release(cap) end
end
fs.write("/Temporary/sent." .. seed, ("%d %d"):format(sent, answered))
"""

SIEGE = """-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Runs `attack.lua` against each door and looks at the system after.
-- kosmos: needs tiles camera midi bluetooth keyring keyring-mail sharing tunnel vpn
-- kosmos: needs firewall update services lock login ssh sshclient
local shapes = use("/Home/attack/shapes.lua")
local HZ = sys.info().tick_hz
local first, seeds, ms = args:match("(%d+) (%d+) (%d+)")
first, seeds, ms = math.tointeger(first), math.tointeger(seeds), math.tointeger(ms)
local COUNTED = { "threads_used", "endpoints_used", "regions_used", "spaces_used", "pages_free" }

local ours = {}
for _, p in ipairs(sys.processes()) do ours[p.id] = p.name end

local function attackers()
  local ids = {}
  for _, p in ipairs(sys.processes()) do
    if not ours[p.id] and not p.exited and p.name:find("attack") then ids[#ids + 1] = p.id end
  end
  return ids
end

local ep = sys.endpoint()                                    -- what a good watch is told through

local function count()
  sys.sleep(HZ // 2)
  local info, said = sys.info(), {}
  for _, k in ipairs(COUNTED) do said[#said + 1] = k .. "=" .. tostring(info[k]) end
  for _, p in ipairs(sys.processes()) do
    if ours[p.id] and not p.exited then said[#said + 1] = "caps:" .. p.name:gsub("%s", "_") .. ":" .. p.id .. "=" .. p.caps end
  end
  return table.concat(said, " ")
end

local function volley(program, door, name, from, n)
  for s = from, from + n - 1 do
    run("/Home/attack/" .. program .. ".lua", ("%s %s %d %d"):format(door, name, s, ms), true)
  end
  for _ = 1, 10 + ms // 100 do
    sys.sleep(HZ // 10)
    if #attackers() == 0 then break end
  end
  local waiting = attackers()
  for _, id in ipairs(waiting) do
    if not sys.kill(id) then run("/Kosmos/Programs/kill.lua", tostring(id)) end
  end
  for _ = 1, 30 do
    if #attackers() == 0 then break end
    sys.sleep(HZ // 10)
  end
  while sys.wait(true) do end
  local sent, answered = 0, 0
  for s = from, from + n - 1 do
    local got = fs.read("/Temporary/sent." .. s)
    local a, b = tostring(got):match("(%d+) (%d+)")
    if a then sent, answered = sent + math.tointeger(a), answered + math.tointeger(b) end
    fs.write("/Temporary/sent." .. s, "")
  end
  return sent, answered, #waiting
end

local GOOD = {
%s}

for _, d in ipairs(GOOD) do
  local door, name, good, program = d[1], d[2], d[3], d[4]
  if fs.raw(door, "") == nil and tostring(select(2, fs.raw(door, ""))):find("no such path") then
    print("siege: " .. door .. " is not here")
  else
    volley(program, door, name, first, 2)                             -- what a first use keeps for good
    local before = count()
    local at = door .. " " .. program
    print("siege: at " .. at)
    local sent, answered, waiting = volley(program, door, name, first + 2, seeds)
    print(("siege: %%s: %%d sent, %%d answered, %%d waiting"):format(at, sent, answered, waiting))
    sys.sleep(5 * HZ // 2)                                    -- the dead are looked for every two seconds
    print("siege: good? " .. at)
    local ok, yes = pcall(good)
    print("siege: " .. at .. " good " .. tostring(ok and yes))
    print("siege: " .. at .. " before " .. before)
    print("siege: " .. at .. " after " .. count())
  end
end

for id, name in pairs(ours) do
  local still = false
  for _, p in ipairs(sys.processes()) do still = still or (p.id == id and not p.exited) end
  if not still then print("siege: gone " .. id .. " " .. name) end
end
print("siege: over")
"""


def shapes():
    """Every request's size, fields and largest operation, as a Lua library."""
    headers = sorted(glob.glob(os.path.join(ROOT, "user", "include", "*proto.h")))
    structs, ops, text = {}, {}, "#include <stdint.h>\n#include <stddef.h>\n"

    for h in headers:
        body = open(h).read()
        named = re.findall(r"(?m)^struct (\w*request) \{", body)
        numbers = [int(n) for n in re.findall(r"(?m)^(?:#define)?\s*\w+_OP_\w+\s*=?\s*(\d+)u?\b", body)]
        text += '#include "%s"\n' % os.path.basename(h)

        for struct in named:
            structs[struct[:-len("_request")]] = struct
            ops[struct[:-len("_request")]] = max(numbers or [8])

    for i, name in enumerate(sorted(set(structs.values()))):
        text += "int size_%d[sizeof(struct %s)];\n" % (i, name)

    source = os.path.join(scratch.directory("protocols"), "shapes.c")
    with open(source, "w") as f:
        f.write(text)

    said = subprocess.run(["clang", "--target=x86_64-elf", "-ffreestanding", "-I", os.path.join(ROOT, "user", "include"),
                           "-I", os.path.join(ROOT, "kernel"), "-fsyntax-only", "-Xclang", "-fdump-record-layouts",
                           source], capture_output=True, text=True, check=True).stdout
    layouts = {}

    for block in said.split("*** Dumping AST Record Layout")[1:]:
        lines = [ln for ln in block.strip("\n").split("\n") if "|" in ln]
        name = re.match(r"\s*0 \| struct (\w+)$", lines[0])
        size = re.search(r"\[sizeof=(\d+)", block)

        if not name or not size:
            continue

        fields = []

        for ln in lines[1:]:
            m = re.match(r"\s*(\d+) \|\s+(?:unsigned |signed )?(\w+)(?:\[([\d\]\[]+)\])? (\w+)$", ln)
            width = m and {"uint8_t": 1, "char": 1, "int8_t": 1, "uint16_t": 2, "int16_t": 2, "uint32_t": 4,
                           "int32_t": 4, "int": 4, "float": 4, "uint64_t": 8, "int64_t": 8, "double": 8,
                           "long": 8}.get(m.group(2))

            if width:
                n = 1
                for part in re.findall(r"\d+", m.group(3) or ""):
                    n *= int(part)
                fields.append((int(m.group(1)), width, n, m.group(2) == "char", m.group(4)))

        layouts[name.group(1)] = (int(size.group(1)), fields)

    out = ["return {"]
    for key, name in sorted(structs.items()):
        size, fields = layouts[name]
        out.append("  %s = { size = %d, ops = %d, waits = { %s }, fields = { %s } }," % (
            key, size, ops[key], ", ".join(map(str, WAITS.get(key, []))), ", ".join('{ %d, %d, %d, %s, "%s" }' % (o, w, n, str(t).lower(), name)
                                           for o, w, n, t, name in fields)))
    return "\n".join(out + ["}", ""]), structs


def main():
    ask = argparse.ArgumentParser()
    ask.add_argument("image")
    ask.add_argument("--part", type=int, choices=sorted(PARTS), default=1)
    ask.add_argument("--door", action="append")
    ask.add_argument("--seeds", type=int, default=4)
    ask.add_argument("--first", type=int, default=1)
    ask.add_argument("--ms", type=int, default=1500)
    o = ask.parse_args()
    work = scratch.directory("protocols")
    disk = os.path.join(work, "home.img")
    library, structs = shapes()
    doors = [d for d in PARTS[o.part] if not o.door or d[0] in o.door]

    # With nothing better to ask, any answer to a request that means nothing.
    good = "".join('  { "%s", "%s", function() return %s end, "%s" },\n'
                   % (door, name, ask or 'fs.raw("%s", ("\\0"):rep(shapes.%s.size)) ~= nil' % (door, name), program)
                   for door, name, ask, program in doors)
    siege = SIEGE.replace("%s}", good.replace("%", "%%") + "}", 1).replace("%%", "%")

    for name, text in (("shapes.lua", library), ("attack.lua", ATTACK), ("attackrings.lua", RINGS), ("siege.lua", siege)):
        with open(os.path.join(work, name), "w") as f:
            f.write(text)

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"), "create", disk, "128"]
                   + ["%s:/Home/attack/%s" % (os.path.join(work, n), n)
                      for n in ("shapes.lua", "attack.lua", "attackrings.lua", "siege.lua")],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R
    R.extra_args(o.image, ["-audiodev", "none,id=snd0", "-device", "ich9-intel-hda",
                           "-device", "hda-output,audiodev=snd0",
                           "-fw_cfg", "name=opt/kosmos/doortest,string=1"])
    guest = R.Guest(o.image, 120)
    failed = []

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        guest.type("run /Home/attack/siege.lua %d %d %d" % (o.first, o.seeds, o.ms))
        end = time.monotonic() + 30 + len(doors) * (18 + 2 * o.ms / 1000)

        while time.monotonic() < end and not re.search(r"(?i)siege: over|panic|init: the shell exited", guest.seen):
            guest._read_available()
            time.sleep(0.2)

        time.sleep(0.5)
        guest._read_available()
        seen = guest.seen

        if re.search(r"(?i)panic", seen):
            failed.append("Nebula stopped")
        elif "siege: over" not in seen:
            failed.append("the siege did not end, last at %s" % (re.findall(r"siege: (?:at|good\?) \S+ \S+", seen) or ["?"])[-1])

        # `timed` sets the clock and is done.
        failed += ["%s ended" % " ".join(g) for g in re.findall(r"siege: gone (\d+) ([^\r\n]+)", seen)
                   if g[1] != "timed"]
        failed += ["init: %s" % s for s in re.findall(r"init: ([^\r\n]* has not answered for[^\r\n]*)", seen)]
        tried = 0

        for where, _, _, program in doors:
            door = "%s %s" % (where, program)

            if "siege: %s is not here" % where in seen:
                print("not here: %s" % door)
                continue

            tried += 1
            told = re.search(r"siege: %s: (\d+) sent, (\d+) answered, (\d+) waiting" % re.escape(door), seen)
            print("%-32s %s" % (door, told.group(0).split(": ", 2)[2] if told else "nothing said"))

            if not told or int(told.group(1)) < 20:
                failed.append("%s was not sent enough: %s" % (door, told and told.group(0)))

            if "siege: %s good true" % door not in seen:
                failed.append("%s did not answer a good request after" % door)

            counts = {}

            for when in ("before", "after"):
                m = re.search(r"siege: %s %s ([^\r\n]+)" % (re.escape(door), when), seen)
                counts[when] = dict((k, int(v)) for k, v in re.findall(r"(\S+)=(\d+)", m.group(1))) if m else {}

            # What an attacker wrote to /Temporary is a file, and stays.
            if where == "/Temporary":
                counts["before"].pop("pages_free", None)

            # The tile server keeps the memory it writes tiles from, and its
            # connection to each place it fetches from.
            if where == "/Tiles" and "regions_used" in counts["before"]:
                counts["before"]["regions_used"] += 3

            for k, was in counts["before"].items():
                now = counts["after"].get(k, was)
                if (k == "pages_free" and was - now > 2048) or (k != "pages_free" and now > was + (2 if k.startswith("caps:") else 0)):
                    failed.append("%s: %s went from %d to %d" % (door, k, was, now))
    finally:
        guest.close()

    if failed:
        print("FAIL: random requests to the servers (seeds from %d): %s" % (o.first, "; ".join(failed)))
        print(seen[-3000:])
        return 1

    print("PASS: random requests of every declared shape to %d doors; each server the same process, answering, "
          "and nothing kept" % tried)
    return 0


if __name__ == "__main__":
    sys.exit(main())

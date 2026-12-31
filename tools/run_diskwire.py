#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The disk server refuses what its protocol cannot say, and stays whole.

**A server receives exactly what it expects** (`CLAUDE.md`): `/Home` speaks
`diskproto.h` since `docs/diskfs.md` step 3, and a caller that is wrong, out
of date or hostile has to meet a refusal rather than a server that did
something with it. The namespace only ever sends well-formed requests, so
nothing else in the gate sends a bad one - this does, with `fs.raw`, a
program on the disk sending bytes straight to the server: a request the
wrong size, an operation there is none of, a path with no end, a
destination with no end, lengths past what their fields hold, attributes
and query terms that are not a flat table, a region missing or too small
for what is asked, a format without its words, a write to `.super`, and a
path through a file.

**Each has to be refused with its own number** - `diskproto.h`'s, or the
filesystem's for the path through a file - **and afterwards the disk is as
it was**: a file written before reads back the same, the free space has not
moved, nothing the refused writes named exists, and the server still lists.

Usage: run_diskwire.py IMAGE
"""

import os
import re
import struct
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

# A path that is not there: `kfs.h`'s KFS_E_NO_FILE, above DISK_ERR_KFS.
NOT_THERE = 32 + 7

# Each: a name, the refusal it must get, and the Lua that makes the request.
CASES = [
    ("wrong size", 1, 'send("0123456789")'),
    ("no such operation", 1, 'send(req(99, 0, 0, 0, 0, "/Home"))'),
    ("a path with no end", 1,
     'send(string.pack(REQ, 1, 0, 0, 0, 0, 0, string.rep("a", 512), ""))'),
    ("a destination longer than a path", 1,
     'send(req(5, 0, 0, 0, 600, KEPT, "x"))'),
    ("a destination with no end", 1,
     'send(req(5, 0, 0, 0, 10, KEPT, string.rep("b", 20)))'),
    ("a write longer than its field", 1,
     'send(req(3, 0, 0, 0, 5000, "/Home/wire-x.txt", "abc"))'),
    ("attributes that are not a table", 6,
     'send(req(8, 0, 0, 0, nil, KEPT, "\\1\\2\\3 not a table"))'),
    ("attributes with a table inside", 6,
     'send(req(8, 0, 0, 0, nil, KEPT, sys.pack({ a = { b = 1 } })))'),
    ("query terms named by numbers", 6,
     'send(req(9, 0, 0, 0, nil, "/Home", sys.pack({ [1] = "x" })))'),
    ("a read into no region", 7, 'send(req(2, 1, 0, 100, 0, KEPT))'),
    ("a read larger than its region", 7,
     'send(req(2, 1, 0, 1 << 40, 0, KEPT), page)'),
    ("a write larger than its region", 7,
     'send(req(3, 1, 0, 1 << 20, 0, "/Home/wire-y.txt"), page)'),
    ("a format without its words", 8,
     'send(req(12, 0, 0, 0, nil, "/Home", "please"))'),
    ("a write to .super", 3, 'send(req(3, 0, 0, 0, nil, "/Home/.super", "x"))'),
    ("a path through a file", 32 + 8,
     'send(req(7, 0, 0, 0, 0, KEPT .. "/inside"))'),

    # **The programs' door reaches `/Home` alone** (`docs/keyring.md`, K3).
    # The disk carries `/Keyring/keyring` and `/Keyring/other`, so "not
    # found" is the door and not the disk: every operation that names a path,
    # every spelling of the folder, and a rename into or out of it, is
    # answered as a path that is not there. The two that would change it - a
    # rename out, a delete - each have a file of their own, the delete last,
    # so with the door open every case finds what it names (the control).
    ("rename into /Keyring", NOT_THERE,
     'send(req(5, 0, 0, 0, nil, KEPT, "/Keyring/moved-in"))'),
    ("rename out of /Keyring", NOT_THERE,
     'send(req(5, 0, 0, 0, nil, "/Keyring/other", "/Home/moved-out"))'),
    ("setattr /Keyring/keyring", NOT_THERE,
     'send(req(8, 0, 0, 0, nil, "/Keyring/keyring", sys.pack({ a = "b" })))'),
    ("list /Keyring", NOT_THERE, 'send(req(1, 0, 0, 0, 0, "/Keyring"))'),
    ("read /Keyring/keyring", NOT_THERE,
     'send(req(2, 0, 0, 100, 0, "/Keyring/keyring"))'),
    ("getattr /Keyring/keyring", NOT_THERE,
     'send(req(7, 0, 0, 0, 0, "/Keyring/keyring"))'),
    ("list the volume's root", NOT_THERE, 'send(req(1, 0, 0, 0, 0, "/"))'),
    ("list //keyring", NOT_THERE, 'send(req(1, 0, 0, 0, 0, "//keyring"))'),
    ("list /KEYRING", NOT_THERE, 'send(req(1, 0, 0, 0, 0, "/KEYRING"))'),
    ("write /Keyring/stolen", NOT_THERE,
     'send(req(3, 0, 0, 0, nil, "/Keyring/stolen", "x"))'),
    ("mkdir /Keyring/x", NOT_THERE, 'send(req(6, 0, 0, 0, 0, "/Keyring/x"))'),
    ("query from the root", NOT_THERE,
     'send(req(9, 0, 0, 0, nil, "/", sys.pack({ kind = "x" })))'),
    ("delete /Keyring/keyring", NOT_THERE,
     'send(req(4, 0, 0, 0, 0, "/Keyring/keyring"))'),
]

PROBE_HEAD = r'''
local REQ = "<I4I4I8I8I4I4c512c1024"
local KEPT = "/Home/wire-kept.txt"

local function req(op, flags, offset, bytes, length, path, data)
  data = data or ""
  return string.pack(REQ, op, flags, offset, bytes, length or #data, 0, path, data)
end

local function send(bytes, pass)
  local raw, why = fs.raw("/Home", bytes, pass, "disk")

  if not raw then return "none:" .. tostring(why) end
  if #raw < 1104 then return "short:" .. #raw end

  return (string.unpack("<I4", raw))
end

local body = "kept " .. string.rep("k", 10000)
fs.write(KEPT, body)

local page = sys.memory(1)
local before = fs.read("/Home/.super").free_blocks
'''

# A capability to part of the disk (`docs/confine.md` C2): each a name, what
# it must answer, and the Lua that asks. `music` may change /Home/N/Mine and
# read /Home/N/Music; `album` was made out of it.
DENIED, READ_ONLY = 15, 13

NARROWED = [
    ("reads its folder", 0, 'ask(music, 2, "/Home/N/Music/a", nil, 0, 100)'),
    ("writes its own", 0, 'ask(music, 3, "/Home/N/Mine/new", "mine")'),
    ("lists", 0, 'ask(music, 1, "/Home/N/Music", "")'),
    ("asks how much room there is", 0, 'ask(music, 18, "/Home")'),
    ("writes what it only reads", READ_ONLY, 'ask(music, 3, "/Home/N/Music/a", "x")'),
    ("deletes what it only reads", READ_ONLY, 'ask(music, 4, "/Home/N/Music/a")'),
    ("reads beside it", NOT_THERE, 'ask(music, 2, "/Home/N/secret", nil, 0, 100)'),
    ("reads beside it through ..", NOT_THERE, 'ask(music, 2, "/Home/N/Mine/../secret", nil, 0, 100)'),
    ("lists the folder above", NOT_THERE, 'ask(music, 1, "/Home/N", "")'),
    ("lists /Home", NOT_THERE, 'ask(music, 1, "/Home", "")'),
    ("searches /Home", NOT_THERE, 'ask(music, 9, "/Home", sys.pack({ kind = "x" }))'),
    ("reads the keyring", NOT_THERE, 'ask(music, 2, "/Keyring/keyring", nil, 0, 100)'),
    ("moves its file out", NOT_THERE, 'ask(music, 5, "/Home/N/Mine/keep", "/Home/N/out")'),
    ("moves a file in", NOT_THERE, 'ask(music, 5, "/Home/N/secret", "/Home/N/Mine/in")'),
    ("asks how full the disk is", 0, 'ask(music, 10, "/Home")'),
    ("asks what the disk has read", 1, 'ask(music, 11, "/Home")'),
    ("formats it", 1, 'ask(music, 12, "/Home/N/Mine", "yes, erase it")'),
    ("asks who uses it", 1, 'ask(music, 13, "/Home/N/Mine")'),
    ("asks for more than it has", DENIED, 'ask(music, 21, "", "r/Home/N\\0")'),
    ("asks to change what it reads", DENIED, 'ask(music, 21, "", "w/Home/N/Music\\0")'),
    ("asks what another holds", 1, 'ask(music, 23, "/Home")'),
    ("a narrower one reads its folder", 0, 'ask(album, 2, "/Home/N/Music/Album/b", nil, 0, 100)'),
    ("a narrower one reads the wider", NOT_THERE, 'ask(album, 2, "/Home/N/Music/a", nil, 0, 100)'),
    ("a narrower one asks for the wider", DENIED, 'ask(album, 21, "", "r/Home/N/Music\\0")'),
    ("serves in the disk's place", "false", 'tostring((sys.receive_raw(music, 1)) or false)'),
    ("puts another badge on it", "nil", 'tostring((sys.cap_badge(music, 1)))'),
    ("puts the keyring's badge on /Home", "refused", 'forged()'),
    ("a thousand made and let go", 0, 'many()'),
    ("the file beside it is as it was", "secret", 'tostring(fs.read("/Home/N/secret"))'),
    ("nothing got out", "true", 'tostring(fs.getattr("/Home/N/out") == nil)'),
]

PROBE_TAIL = r'''
local back = fs.read(KEPT)
local after = fs.read("/Home/.super").free_blocks

print(("WHOLE %s %s %s %s %s %s"):format(tostring(back == body), tostring(before),
      tostring(after), tostring(fs.getattr("/Home/wire-x.txt") == nil),
      tostring(fs.getattr("/Home/wire-y.txt") == nil),
      tostring(type(fs.list("/Home")) == "table")))

-- What a narrowed capability reaches.
for _, d in ipairs{ "/Home/N", "/Home/N/Mine", "/Home/N/Music", "/Home/N/Music/Album" } do
  fs.send(d, { type = "mkdir" })
end

for _, f in ipairs{ "/Home/N/secret", "/Home/N/Mine/keep", "/Home/N/Music/a", "/Home/N/Music/Album/b" } do
  fs.write(f, "secret")
end

local function ask(cap, op, path, data, offset, bytes)
  local raw, given = sys.call_raw(cap, req(op, 0, offset or 0, bytes or 0, nil, path, data))

  return raw and (string.unpack("<I4", raw)) or tostring(given), given
end

local function narrowed(cap, paths)
  local raw, given = nil, nil

  if cap then
    raw, given = sys.call_raw(cap, req(21, 0, 0, 0, nil, "", paths))
  else
    raw, given = fs.raw("/Home", req(21, 0, 0, 0, nil, "", paths), nil, "disk")
  end

  assert(raw and string.unpack("<I4", raw) == 0 and given and given >= 0, "no narrowing")
  return given
end

local music = narrowed(nil, "w/Home/N/Mine\0r/Home/N/Music\0")
local album = narrowed(music, "r/Home/N/Music/Album\0")

-- The keyring's badge put on the capability this program holds to /Home, and
-- the keyring's folder asked for through it.
local function forged()
  for _, m in ipairs(fs.for_worker().mounts) do
    if m.prefix == "/Home" then
      local made = sys.cap_badge(m.cap, 1)

      return made and "read with " .. ask(made, 2, "/Keyring/keyring", nil, 0, 100) or "refused"
    end
  end

  return "no /Home"
end

local function many()
  for _ = 1, 1000 do sys.release(narrowed(nil, "r/Home/N/Music\0")) end

  return (ask(music, 2, "/Home/N/Music/a", nil, 0, 100))
end

--NARROWED--

-- A query answered in pages, and the disk changed between two of them: the
-- later pages are the disk as it is, not the answer kept from the first.
fs.send("/Home/P", { type = "mkdir" })

for i = 1, 60 do
  local f = ("/Home/P/a-file-with-a-rather-long-name-%02d.txt"):format(i)

  fs.write(f, "x")
  fs.setattr(f, { kind = "page" })
end

local terms = sys.pack({ kind = "page" })

local function page(offset)
  local raw = fs.raw("/Home", req(9, 0, offset, 0, nil, "/Home/P", terms), nil, "disk")

  return string.unpack("<I4I4I4I4I8", raw)
end

local e1, m1, c1, _, o1 = page(0)

fs.setattr("/Home/P/a-file-with-a-rather-long-name-60.txt", { kind = "" })

local total, offset, more = c1, o1, m1

while more == 1 do
  local _, m, c, _, o = page(offset)

  total, offset, more = total + c, o, m
end

local gathered = #(fs.query("/Home/P", { kind = "page" }) or {})

-- A listing in pages, a file of the first removed before the second: the
-- second begins after the last name given, so nothing is missed.
local listed, last, from = 0, "", 0

repeat
  local raw = fs.raw("/Home", req(1, 0, from, 0, nil, "/Home/P", last), nil, "disk")
  local _, m, c, len, o = string.unpack("<I4I4I4I4I8", raw)

  for name in raw:sub(81, 80 + len):gmatch("[^%z]+") do last = name end
  if from == 0 then fs.send("/Home/P/a-file-with-a-rather-long-name-01.txt", { type = "delete" }) end
  listed, from = listed + c, m == 1 and o or nil
until not from

print(("LISTED %d"):format(listed))

print(("PAGED %d %d %d %d %d"):format(e1, m1, c1, total, gathered))

'''


def damaged_file(path):
    """A file of three blocks, the second an attribute block as kfs writes one."""
    packed = b"\x06\x05" + struct.pack("<I", 4) + b"kind" + b"\x05" + struct.pack("<I", 4) + b"page\x07"
    block = (struct.pack("<I", len(packed)) + packed).ljust(4096, b"\0")

    with open(path, "wb") as f:
        f.write(b"b" * 4096 + block + b"b" * 100)


def damage_folder(disk):
    """Overwrites the names of the folder that holds `only-in-hurt`."""
    with open(disk, "r+b") as f:
        data = f.read()
        at = data.index(b"only-in-hurt") // 4096 * 4096
        f.seek(at)
        f.write(b"\xff" * 4096)


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/kosmos.elf"
    work = scratch.directory("diskwire")
    probe = os.path.join(work, "wire.lua")
    disk = os.path.join(work, "disk.img")
    secret = os.path.join(work, "keyring")
    hurt = os.path.join(work, "hurt")

    damaged_file(hurt)

    with open(secret, "w") as f:
        f.write("not to be read through the programs' door\n")

    with open(probe, "w") as f:
        f.write(PROBE_HEAD)

        for i, (_, _, lua) in enumerate(CASES):
            f.write('print("CASE %d " .. tostring(%s))\n' % (i + 1, lua))

        f.write(PROBE_TAIL.replace("--NARROWED--", "\n".join(
            'print("NARROW %d " .. tostring((%s)))' % (i + 1, lua) for i, (_, _, lua) in enumerate(NARROWED))))

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32",
                    probe + ":/Home/wire.lua", secret + ":/Keyring/keyring",
                    secret + ":/Keyring/other", hurt + ":/Home/Files/hurt",
                    secret + ":/Home/Files/whole", secret + ":/Home/Hurt/only-in-hurt"],
                   check=True, capture_output=True, cwd=ROOT)
    damage_folder(disk)

    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                                  # noqa: E402

    guest = R.Guest(image, 120)

    try:
        guest.wait_for("kosmos>", "a prompt")
        guest.type("run /Home/wire.lua")
        guest.wait_for("PAGED ", "the paged query, which comes last")
        guest.type("checkhome")
        guest.wait_for(": checked ", "checkhome's last line")
        time.sleep(0.5)
        guest._read_available()
    finally:
        guest.close()

    said = guest.seen
    fails = []

    for i, (name, want, _) in enumerate(CASES):
        got = re.search(r"^CASE %d (\S+)" % (i + 1), said, re.M)

        if not got or got.group(1) != str(want):
            fails.append("%s: refused with %s, where %d was due"
                         % (name, got.group(1) if got else "nothing", want))

    for i, (name, want, _) in enumerate(NARROWED):
        got = re.search(r"^NARROW %d (\S+)" % (i + 1), said, re.M)

        if not got or got.group(1) != str(want):
            fails.append("a narrowed capability %s: %s, where %s was due"
                         % (name, got.group(1) if got else "nothing", want))

    whole = re.search(r"^WHOLE (\S+) (\S+) (\S+) (\S+) (\S+) (\S+)", said, re.M)

    if not whole:
        fails.append("the disk was not looked at afterwards:\n" + said[-800:])
    else:
        same, before, after, no_x, no_y, lists = whole.groups()

        if same != "true":
            fails.append("the file written before does not read back the same")

        if before != after or before == "nil":
            fails.append("the free space moved: %s blocks, then %s" % (before, after))

        if no_x != "true" or no_y != "true":
            fails.append("a refused write made its file")

        if lists != "true":
            fails.append("the server does not list any more")

    paged = re.search(r"^PAGED (\d+) (\d+) (\d+) (\d+) (\d+)", said, re.M)

    if not paged:
        fails.append("the paged query did not say what it found")
    else:
        e1, m1, c1, total, gathered = (int(v) for v in paged.groups())

        if e1 != 0 or m1 != 1 or not 0 < c1 < 59:
            fails.append("sixty answers were not paged: error %d, more %d, %d "
                         "on the first page" % (e1, m1, c1))

        if total != 59:
            fails.append("the pages after a change counted %d answers, not the "
                         "59 the disk then held - an answer kept past a change"
                         % total)

        if gathered != 59:
            fails.append("fs.query gathered %d answers, not 59" % gathered)

    listed = re.search(r"^LISTED (\d+)", said, re.M)

    if not listed or listed.group(1) != "60":
        fails.append("a folder of sixty listed in pages, one removed after the first, gave %s names"
                     % (listed.group(1) if listed else "no"))

    for want in ("/Home/Hurt: couldn't read it: a directory entry is damaged",
                 "/Home/Files/hurt: the 4 KB at byte 4096 are another file's attributes",
                 "files, 2 damaged; nothing changed"):
        if want not in said:
            fails.append("checkhome did not say `%s`" % want)

    checks = len(CASES) + len(NARROWED) + 11

    if "died" in said:
        fails.append("something died: " + said[said.find("died") - 60:][:400])

    if fails:
        print("FAIL: %d of %d checks on the disk server's wire:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        return 1

    print("PASS: %d checks on the disk server's wire (%d malformed requests "
          "each refused with its own number, and afterwards the disk as it "
          "was: a file the same, the free space unmoved, nothing a refused "
          "write named, and a listing; and a query of sixty answers paged, "
          "its later pages seeing a change made after its first; and a "
          "listing whose later pages miss nothing when a file goes; "
          "and checkhome names a damaged folder and a damaged file, and no other; "
          "and a capability to two folders reaches those two, %d ways tried)."
          % (checks, len(CASES), len(NARROWED)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

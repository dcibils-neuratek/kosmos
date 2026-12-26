#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Sticks written by Kosmos, and read by the Mac (`docs/drivewrite.md`).

The Mac makes a FAT16, a FAT32 and an exFAT stick with files on them, and a disk
with a FAT32 partition inside the computer. A program in Kosmos then makes
folders, copies files between the sticks, and renames, replaces and deletes.

  - What was refused was refused with the right words, and the disk inside the
    computer was not written.
  - A stick left alone is put away, so pulling it out then loses nothing.
  - An ejected stick is not listed until it is plugged in again.
  - The machine is stopped in the middle of a write. At the next start a notice
    says which stick was not ejected.
  - After each boot the Mac's own check finds the volumes whole, and the Mac
    reads every file that should be there.

Usage: run_drivewrite.py IMAGE
"""

import os
import random
import re
import struct
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402
import run_servers as S                                     # noqa: E402
from fatmac import fresh, fsck, tree                        # noqa: E402

STICKS = [("CAMERA", 16, 32, 4), ("TRAVEL", 32, 64, 1), ("PHOTOS", 64, 64, 8)]
OLD = random.Random(1987).randbytes(200000)

# Everything is said on lines that begin "dw: ", which the echo of the
# command cannot.
CHANGES = r'''
local files = use("/Kosmos/Libraries/files.lua")
local crypto = use("/Kosmos/Kits/crypto")
local function say(...) print("dw: " .. table.concat({ ... }, " ")) end
local function refused(what, ok, why)
  say("refused", what, ok and "NO" or tostring(why))
end

for _, v in ipairs(fs.volumes("/Drives")) do
  say("volume", v.name, v.filesystem, tostring(v.free))
end

for _, name in ipairs{ "CAMERA", "TRAVEL", "PHOTOS" } do
  local at = "/Drives/" .. name
  local function must(what, ok, why)
    if not ok then say("FAILED", name, what, tostring(why)) end
  end
  local function send(path, type, to)
    return fs.send(at .. "/" .. path, { type = type, to = to })
  end

  must("mkdir", send("Italy", "mkdir"))
  must("mkdir in it", send("Italy/Días de playa", "mkdir"))
  must("small", fs.write(at .. "/Italy/Itinerary.txt", "Rome, then Naples\n"))
  must("long", fs.write(at .. "/Italy/Un café en Montevideo.txt", ("mate\n"):rep(1000)))
  must("empty", fs.write(at .. "/Italy/empty.txt", ""))
  must("copy", files.copy(at .. "/old.bin", at .. "/Italy/copy.bin"))
  must("big", files.copy("/Temporary/big.bin", at .. "/Italy/big.bin"))
  must("rename", send("Italy/copy.bin", "rename", "copied.bin"))
  must("respell", send("Italy/Itinerary.txt", "rename", "ITINERARY.txt"))
  must("move", send("Italy/copied.bin", "rename", at .. "/Italy/Días de playa/copied.bin"))
  must("to the top", send("Italy/empty.txt", "rename", at .. "/empty.txt"))
  must("replace", fs.write(at .. "/Old/replaced.txt", "new words\n"))
  must("delete", send("Old/gone.txt", "delete"))
  must("trash", send("Old/Empty", "delete"))
  must("move a folder", send("Old/Moved", "rename", at .. "/Italy/Moved"))

  refused("not-empty", send("Italy", "delete"))
  refused("exists", send("Italy", "mkdir"))
  refused("inside", send("Italy", "rename", at .. "/Italy/Moved/Italy"))
  refused("name", fs.write(at .. "/a:b.txt", "x"))
  refused("nowhere", fs.write(at .. "/None/b.txt", "x"))
  refused("folder", fs.write(at .. "/Italy", "x"))

  local whole = fs.read(at .. "/Italy/big.bin")
  say("read", name, tostring(whole and #whole), whole and crypto.sha256(whole) or "-")
end

local moved, why = files.move("/Drives/CAMERA/Italy/ITINERARY.txt", "/Drives/TRAVEL/from camera.txt")
say("moved", tostring(moved), tostring(why))
refused("inside-disk", fs.write("/Drives/INSIDE/new.txt", "x"))
refused("inside-eject", fs.send("/Drives/INSIDE", { type = "eject" }))
refused("root", fs.send("/Drives", { type = "eject" }))
say("done")
'''

EJECT = r'''
local ok, why = fs.send("/Drives/TRAVEL", { type = "eject" })
print("dw: eject " .. tostring(ok and true) .. " " .. tostring(why))
print("dw: left " .. table.concat(fs.list("/Drives"), ","))
'''
LIST = 'print("dw: list " .. table.concat(fs.list("/Drives"), ","))\n'
FOREVER = r'''
local at = "/Drives/PHOTOS/endless.bin"
fs.write(at, "")
for i = 0, 40 do
  fs.write_from_at(at, sys.memory(16), i * 65536, 65536)
  if i == 8 then print("dw: writing") end
end
while true do fs.write(at, "again") end
'''


def monitor(guest, line):
    guest._connect_monitor()
    guest.monitor.sendall((line + "\n").encode())
    time.sleep(0.3)


def must_be(fails, ok, what):
    if not ok:
        fails.append(what)


def expected(big):
    """What a stick holds after CHANGES, before anything moves between them."""
    return {
        "old.bin": OLD, "Old": None, "Old/replaced.txt": b"new words\n",
        "Italy": None, "Italy/Moved": None, "Italy/Moved/in.txt": b"inside\n",
        "Italy/Días de playa": None, "Italy/Días de playa/copied.bin": OLD,
        "Italy/ITINERARY.txt": b"Rome, then Naples\n",
        "Italy/Un café en Montevideo.txt": b"mate\n" * 1000,
        "Italy/big.bin": big, "empty.txt": b"",
    }


def clean(path, kind):
    """Whether the volume says it was put away (`fat_mark_place`)."""
    with open(path, "rb") as f:
        boot = f.read(512)
        if kind == 64:
            return not boot[106] & 2
        f.seek(struct.unpack_from("<H", boot, 14)[0] * 512)
        table = f.read(8)
    return bool(table[7] & 8) if kind == 32 else bool(table[3] & 0x80)


def look(fails, work, path, name, kind, want, when):
    code, said = fsck(path, kind)
    must_be(fails, code == 0, "%s, %s: the Mac's check says %s" % (name, when, said[-300:]))
    found = tree(path, work=work)
    for p in sorted(set(want) | set(found)):
        if p not in found:
            fails.append("%s, %s: %s is not there" % (name, when, p))
        elif p not in want:
            fails.append("%s, %s: %s should not be there" % (name, when, p))
        elif found[p] != want[p]:
            fails.append("%s, %s: %s has the wrong bytes" % (name, when, p))


def main():
    image = sys.argv[1]
    work = scratch.directory("drivewrite")
    telnet = 23200 + os.getpid() % 500
    fails, extra, paths = [], ["-device", "qemu-xhci,id=usb0"], {}
    big = random.Random(5).randbytes(3 * 1024 * 1024 + 777)
    put = {"old.bin": OLD, "Old": None, "Old/Empty": None, "Old/Moved": None,
           "Old/Moved/in.txt": b"inside\n", "Old/gone.txt": b"gone\n",
           "Old/replaced.txt": b"old words, and more of them\n"}

    for name, kind, megabytes, cluster in STICKS:
        paths[name] = os.path.join(work, name + ".img")
        fresh(paths[name], kind, megabytes, cluster, label=name)
        tree(paths[name], dict(put), work=work)
        extra += ["-drive", "if=none,id=%s,format=raw,file=%s" % (name, paths[name]),
                  "-device", "usb-storage,bus=usb0.0,id=stick%s,drive=%s" % (name, name)]

    inside, disk = os.path.join(work, "volume.img"), os.path.join(work, "inside.img")
    fresh(inside, 32, 40, 1, label="INSIDE")
    with open(inside, "rb") as f:
        volume = f.read()
    entry = bytes([0, 0, 0, 0, 0x0C, 0, 0, 0]) + struct.pack("<II", 2048, len(volume) // 512)
    with open(disk, "wb") as f:
        f.write((bytes(446) + entry + bytes(48) + b"\x55\xaa").ljust(2048 * 512, b"\0") + volume)
    extra += ["-drive", "if=none,id=inside,format=raw,file=" + disk,
              "-device", "ide-hd,drive=inside,bus=ide.0"]

    guest = S.boot(image, telnet, telnet + 600, extra=extra)
    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(big, "/Temporary/big.bin")
        session.put(CHANGES.encode(), "/Temporary/changes.lua")
        said = session.run("/Temporary/changes.lua").decode(errors="replace")
        lines = re.findall(r"^dw: (.*?)\s*$", said, re.M)
        print("\n".join(lines))

        must_be(fails, "done" in lines, "the changes did not finish: " + said[-600:])
        fails += [l for l in lines if l.startswith("FAILED")]
        import hashlib
        for name, *_ in STICKS:
            must_be(fails, "read %s %d %s" % (name, len(big), hashlib.sha256(big).hexdigest())
                    in lines, name + ": the big file does not read back")
        for what, words in (("not-empty", "the folder is not empty"),
                            ("exists", "something by that name is already there"),
                            ("inside", "a folder cannot be moved into itself"),
                            ("name", "a name this drive cannot hold"),
                            ("nowhere", "no such path"), ("folder", "that is a folder")):
            must_be(fails, lines.count("refused %s %s" % (what, words)) == 3,
                    "%s was not refused on all three with: %s" % (what, words))
        for what in ("inside-disk", "inside-eject", "root"):
            must_be(fails, "refused %s this drive can only be read" % what in lines,
                    what + " was not refused as only read")

        # Left alone, the two that stay are put away. TRAVEL is ejected at once.
        session.put(EJECT.encode(), "/Temporary/eject.lua")
        said = session.run("/Temporary/eject.lua").decode(errors="replace")
        must_be(fails, "dw: eject true" in said, "TRAVEL was not ejected: " + said)
        left = re.search(r"dw: left (.*?)\s*$", said, re.M)
        must_be(fails, left and "TRAVEL" not in left.group(1) and "PHOTOS" in left.group(1),
                "after Eject the drives are: " + said)
        must_be(fails, clean(paths["TRAVEL"], 32), "TRAVEL was ejected and is not marked clean")
        time.sleep(5)
        for name, kind in (("CAMERA", 16), ("PHOTOS", 64)):
            must_be(fails, clean(paths[name], kind), name + " was left alone and not put away")

        # The same stick out and in again.
        monitor(guest, "device_del stickTRAVEL")
        time.sleep(2)
        monitor(guest, "drive_add 0 if=none,id=again,format=raw,file=" + paths["TRAVEL"])
        monitor(guest, "device_add usb-storage,bus=usb0.0,id=again1,drive=again")
        session.put(LIST.encode(), "/Temporary/list.lua")
        for _ in range(10):
            time.sleep(1)
            said = session.run("/Temporary/list.lua").decode(errors="replace")
            if "TRAVEL" in said:
                break
        else:
            fails.append("TRAVEL plugged in again is not listed: " + said)

        session.put(FOREVER.encode(), "/Temporary/forever.lua")
        session.sock.sendall(b"/Temporary/forever.lua\r\n")
        said, end = b"", time.monotonic() + 60
        while b"dw: writing" not in said and time.monotonic() < end:
            said += session.sock.recv(4096)
        must_be(fails, b"dw: writing" in said, "the endless write did not start: %r" % said[-300:])
        time.sleep(1)
    finally:
        guest.close()

    want = {name: expected(big) for name, *_ in STICKS}
    del want["CAMERA"]["Italy/ITINERARY.txt"]
    want["TRAVEL"]["from camera.txt"] = b"Rome, then Naples\n"
    for name, kind, *_ in STICKS[:2]:
        look(fails, work, paths[name], name, kind, want[name], "after the changes")
    must_be(fails, not clean(paths["PHOTOS"], 64), "PHOTOS was pulled in a write and says it is clean")
    with open(disk, "rb") as f:
        must_be(fails, f.read()[2048 * 512:] == volume, "the disk inside the computer was written")

    # The files that were there when the machine stopped, on the Mac.
    found = tree(paths["PHOTOS"], work=work)
    found.pop("endless.bin", None)
    must_be(fails, found == want["PHOTOS"], "PHOTOS lost something in the pull: %s"
            % sorted(p for p in want["PHOTOS"] if found.get(p, 0) != want["PHOTOS"][p]))

    with open(paths["PHOTOS"], "r+b") as f:                 # the Mac's mount may have cleaned it
        f.seek(106)
        flags = f.read(1)[0]
        f.seek(106)
        f.write(bytes([flags | 2]))

    guest = S.boot(image, telnet, telnet + 600, extra=extra)
    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(LIST.encode(), "/Temporary/list.lua")
        session.run("/Temporary/list.lua")
        time.sleep(1)
        said = session.run("notify --list").decode(errors="replace")
        must_be(fails, "PHOTOS was removed without Eject" in said, "no notice for PHOTOS: " + said)
        must_be(fails, "TRAVEL was removed" not in said and "CAMERA was removed" not in said,
                "a notice for a stick that was put away: " + said)
    finally:
        guest.close()

    for f in fails:
        print("  FAIL  " + f)
    print("FAIL" if fails else "PASS: three sticks changed by Kosmos and read by the Mac")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())

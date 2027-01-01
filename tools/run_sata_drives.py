#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Every partition of a computer's own disk in the Drives window, Kosmos's
own named for what they are (`docs/drives.md`, *Internal disks*).

Diego, on the M700, 6 December 2026: "the drives app still dont recognize
my kfs partition". The window showed his Windows volume and "Not read" for
the rest: the drive server listed only a person's partitions on an internal
disk, and dropped kfs as "the machine's". So a disk on q35's AHCI controller
laid out as his is, at a smaller scale - a GPT holding

  1. the EFI system partition, FAT32, with no label, as Windows makes it;
  2. Microsoft's reserved partition, zeros;
  3. Windows' basic data partition, an NTFS boot sector (no NTFS server on
     this `/Home`, so listed and not opened);
  4. Kosmos's `/Home`, kfs, by his own partition's GUID, given as
     `opt/kosmos/home` as his boot line does;
  5. `/Sandboxes`, kfs, by his GUID, as `opt/kosmos/sandboxes`

and booted to the desktop. Checked:

  - the Drives window's model names all five, each for what it is - EFI
    system partition, Microsoft reserved, Windows, Kosmos Home, Kosmos
    Sandboxes - with the role the drive server gave each;
  - Home's facts are its superblock's, asked of the disk server that has it
    open: a block of 4096, 16384 blocks, used and free adding up to them,
    and free what the host's `kfs.lua df` counts in the partition after the
    machine stops, within a megabyte of what the boot itself wrote;
  - the window says the same: its map names the five, its rows say Home is
    in use as /Home, a press on Home's row chooses it, and Open sends
    Tracker to /Home - whose sidebar lists Windows' volume and none of the
    machine's or Kosmos's own partitions;
  - **the control**: nothing in the drive server serves the Home partition.
    Its volume is not readable, a listing of it under `/Drives` is refused
    as unreadable, and the block driver refuses its sectors to any program -
    while the same listing of the EFI system partition, which the drive
    server does serve, answers. And `/Home` is one mount;
  - and every byte outside the two kfs partitions is what it was.

The window as it looked is kept in `build/satadrives/` - `first.png`,
`home.png` - to be put beside `docs/drivesapp.html`.

Usage: run_sata_drives.py IMAGE
"""

import hashlib
import os
import re
import shutil
import struct
import subprocess
import sys
import time
import uuid
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import kosmos_vnc as V                                      # noqa: E402
import scratch                                              # noqa: E402

CHECKS = 9
SECTOR = 512
MB = 1024 * 1024 // SECTOR
OUT = os.path.join(ROOT, "build", "satadrives")
LUA = os.path.join(ROOT, "build", "host", "lua")

ESP_TYPE = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
MSR_TYPE = "E3C9E316-0B5C-4DB8-817D-F92DF00215AE"
BASIC_DATA = "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
HOME_GUID = "B28F1C44-2262-41E7-86A9-E0222ED2EC4E"           # Diego's
SANDBOXES_GUID = "4F8760C3-D77C-48BE-ADA3-7B67318B25F3"      # Diego's

# (type, unique GUID, first sector, megabytes, name) in the order Windows
# and then Kosmos made them. Windows makes the two Kosmos partitions too,
# as basic data with "Do not format this volume".
PARTS = [
    (ESP_TYPE, str(uuid.uuid4()), 2048, 40, "EFI system partition"),
    (MSR_TYPE, str(uuid.uuid4()), 2048 + 40 * MB, 16, "Microsoft reserved partition"),
    (BASIC_DATA, str(uuid.uuid4()), 2048 + 56 * MB, 64, "Basic data partition"),
    (BASIC_DATA, HOME_GUID, 2048 + 120 * MB, 64, ""),
    (BASIC_DATA, SANDBOXES_GUID, 2048 + 184 * MB, 48, ""),
]
SECTORS = 2048 + 232 * MB + 2048
HOME, SANDBOXES = PARTS[3], PARTS[4]


def span(part):
    return part[2], part[2] + part[3] * MB - 1


def guid(text):
    return uuid.UUID(text).bytes_le


def build(path):
    """The disk, as Diego's is: a protective MBR, a GPT at both ends, and
    the five partitions filled as Windows and Kosmos fill them."""
    env = dict(os.environ, MTOOLS_SKIP_CHECK="1")
    work = scratch.directory("satadrives")

    entries = bytearray(128 * 128)

    for i, (kind, own, first, mb, name) in enumerate(PARTS):
        entries[i * 128:(i + 1) * 128] = (
            guid(kind) + guid(own) + struct.pack("<QQQ", first, first + mb * MB - 1, 0)
            + name.encode("utf-16-le").ljust(72, b"\0"))

    entries_crc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF

    def header(mine, other, table):
        h = bytearray(struct.pack("<8sIII4sQQQQ16sQIII", b"EFI PART", 0x00010000, 92, 0,
                                  b"\0\0\0\0", mine, other, 34, SECTORS - 34,
                                  uuid.uuid4().bytes_le, table, 128, 128, entries_crc))
        struct.pack_into("<I", h, 16, zlib.crc32(bytes(h)) & 0xFFFFFFFF)
        return bytes(h).ljust(SECTOR, b"\0")

    with open(path, "wb") as f:
        f.truncate(SECTORS * SECTOR)

    # 1. The firmware's: FAT32, no label, a loader where firmware looks.
    at = "%s@@%d" % (path, PARTS[0][2] * SECTOR)
    loader = os.path.join(work, "BOOTX64.EFI")

    with open(loader, "wb") as f:
        f.write(b"MZ" + os.urandom(4094))

    for argv in (["mformat", "-i", at, "-F", "-N", "5EC0B007", "-T", str(40 * MB), "::"],
                 ["mmd", "-i", at, "::EFI"], ["mmd", "-i", at, "::EFI/BOOT"],
                 ["mcopy", "-i", at, loader, "::EFI/BOOT/BOOTX64.EFI"]):
        r = subprocess.run(argv, capture_output=True, text=True, env=env)

        if r.returncode != 0:
            raise SystemExit("run_sata_drives: %s failed: %s" % (" ".join(argv), r.stderr))

    # 4 and 5. Kosmos's own, made on this Mac as `make x86-usb-image` makes
    # a stick's `/Home`, and a file in each.
    kfs = {}

    for part, word in ((HOME, "home"), (SANDBOXES, "sandboxes")):
        image = os.path.join(work, word + ".img")
        note = os.path.join(work, word + ".txt")

        with open(note, "w") as f:
            f.write("kept on the %s partition\n" % word)

        subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", image, str(part[3]),
                        note + ":/Home/" + word + ".txt"],
                       check=True, capture_output=True, cwd=ROOT)
        kfs[word] = image

    ntfs = bytearray(SECTOR)
    ntfs[0:3] = b"\xEB\x52\x90"
    ntfs[3:11] = b"NTFS    "
    ntfs[11:14] = b"\x00\x02\x08"                # 512-byte sectors, 8 a cluster
    ntfs[0x48:0x50] = bytes.fromhex("1032547698BADCFE")
    ntfs[510:512] = b"\x55\xAA"

    mbr = bytearray(SECTOR)
    mbr[446:462] = struct.pack("<BBBBBBBBII", 0, 0, 2, 0, 0xEE, 0xFF, 0xFF, 0xFF, 1,
                               SECTORS - 1)
    mbr[510:512] = b"\x55\xAA"

    with open(path, "r+b") as f:
        f.seek(0)
        f.write(mbr)
        f.write(header(1, SECTORS - 1, 2))
        f.write(entries)
        f.seek(PARTS[2][2] * SECTOR)            # 3. Windows'
        f.write(ntfs)
        f.write(os.urandom(512 * 1024))
        for part, word in ((HOME, "home"), (SANDBOXES, "sandboxes")):
            f.seek(part[2] * SECTOR)
            with open(kfs[word], "rb") as k:
                f.write(k.read())
        f.seek((SECTORS - 33) * SECTOR)
        f.write(entries)
        f.write(header(SECTORS - 1, 1, SECTORS - 33))


def outside(path):
    """A digest of every byte that is not one of the two kfs partitions'."""
    h = hashlib.sha256()

    with open(path, "rb") as f:
        h.update(f.read(HOME[2] * SECTOR))
        f.seek((span(SANDBOXES)[1] + 1) * SECTOR)
        h.update(f.read())

    return h.hexdigest()


def home_free(path):
    """Free blocks in the Home partition, as the host's `kfs.lua df` counts."""
    first, last = span(HOME)
    part = scratch.path("satadrives-home-after.img")

    with open(path, "rb") as f, open(part, "wb") as out:
        f.seek(first * SECTOR)
        out.write(f.read((last - first + 1) * SECTOR))

    r = subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "df", part],
                       capture_output=True, text=True, cwd=ROOT)
    m = re.search(r"(\d+) blocks free of (\d+)", r.stdout)
    return (int(m.group(1)), int(m.group(2))) if m else None


# The Drives window's model, as the window reads it (`opts.held` for the
# facts of the partitions a disk server holds), one line a partition; then
# the control - what `/Drives` serves for Home and for the EFI system
# partition, and a read of Home's sectors by a program - and the mounts.
MODEL = r"""
local dl = use("/Kosmos/Libraries/drivelist.lua")
local function say(...) print("SATADRIVES" .. " " .. table.concat({ ... }, "|")) end
for _, d in ipairs(dl.drives({ held = true })) do
  if d.sata then
    say("drive", d.name, #d.volumes)
    for _, v in ipairs(d.volumes) do
      say("volume", dl.title(v), v.name, v.filesystem, tostring(v.role), tostring(v.readable),
          tostring(dl.opens(v)), dl.path(v), tostring(v.block_size), tostring(v.fs_bytes),
          tostring(v.used), tostring(v.free), tostring(v.free_exact), tostring(dl.in_places(v)))
    end
  end
end
local vols = fs.volumes("/Drives") or {}
for _, v in ipairs(vols) do
  if v.role == "home" or v.role == "firmware" then
    local names, why = fs.list("/Drives/" .. v.name)
    say("served", v.role, v.name, tostring(v.readable), tostring(names and #names), tostring(why))
  end
end
local b = use("/Kosmos/Libraries/blocks.lua")
local r = b.open(b.DISKS)
local x, why = r:read(0, %d, 1)
r:close()
say("sectors", tostring(x and #x), tostring(why))
local n = 0
for _, m in ipairs(fs.mounts()) do if m == "/Home" then n = n + 1 end end
local function line(p) return (tostring(fs.read(p)):gsub("\n", "")) end
say("mounts", n, line("/Home/home.txt"))
say("done", 1)
"""


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

    if shutil.which("mformat") is None:
        print("SKIP: mtools is not installed (brew install mtools)")
        return 0

    disk = scratch.path("sata-drives.img")
    build(disk)
    before = outside(disk)
    os.makedirs(OUT, exist_ok=True)
    fails, said = [], {}

    def check(ok, complaint):
        if not ok:
            fails.append(complaint)

    extra = ["-drive", "file=%s,format=raw,if=none,id=sata" % disk,
             "-device", "ide-hd,drive=sata,bus=ide.0",
             "-fw_cfg", "name=opt/kosmos/home,string=" + HOME_GUID.lower(),
             "-fw_cfg", "name=opt/kosmos/doortest,string=all",
             "-fw_cfg", "name=opt/kosmos/sandboxes,string=" + SANDBOXES_GUID]
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web, extra=extra)
    seen = ""

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        def run(command):
            return session.run(command).decode(errors="replace")

        session.put((MODEL % (HOME[2] + 64)).encode(), "/Temporary/satadrives.lua")
        said["model"] = run("/Temporary/satadrives.lua")

        # ---- the window ----
        mark = len(guest.seen)
        run("open drives")
        placed = guest.wait_for_line("wm: window Drives at ", "the Drives window", mark)
        said["first"] = guest.wait_for_line("drives: showing ", "what it shows first", mark)
        at = guest.wait_for_line("drives: rows at ", "where its list is", mark)
        wx, wy, ww, wh = (int(v) for v in re.match(r"(\d+),(\d+) (\d+)x(\d+)", placed).groups())
        rx, ry, rw, rh, row, head = (int(v) for v in re.match(
            r"(\d+),(\d+) (\d+)x(\d+), a row (\d+) under a head of (\d+)", at).groups())
        said["rows"] = re.findall(r"drives: row (\d+) ([^\r\n]*)", guest.seen[mark:])
        time.sleep(2)
        width, height, _ = R.parse_ppm(guest.screendump())

        def keep(name):
            w_, h_, rgb_ = R.parse_ppm(guest.screendump())
            rows_ = [rgb_[((y_ * w_) + wx) * 3:((y_ * w_) + wx + ww) * 3]
                     for y_ in range(wy, min(h_, wy + wh))]
            V.png(os.path.join(OUT, name), ww, len(rows_), b"".join(rows_))

        keep("first.png")

        # Home is the fourth row: pressed, then Control-O.
        homes = [n for n, words in said["rows"] if words.startswith("Kosmos Home|")]
        index = int(homes[0]) if homes else 4
        mark = len(guest.seen)
        target = R._to_tablet(wx + rx + 120, wy + ry + head + (index - 1) * row + row // 2,
                              width, height)

        # The pointer moved there first, and then pressed: a press with no
        # move before it lands where the pointer last was.
        for _ in range(3):
            guest.mouse_to(target[0] - 40, target[1])
            time.sleep(0.3)
            guest.mouse_to(*target)
            time.sleep(0.5)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)
            time.sleep(1.5)
            guest._read_available()

            if "drives: showing " in guest.seen[mark:]:
                break

        keep("after-click.png")
        said["home"] = guest.wait_for_line("drives: showing ", "Home chosen", mark)
        guest._read_available()
        said["facts"] = re.findall(r"drives: fact ([^\r\n]*)", guest.seen[mark:])
        time.sleep(1.5)
        keep("home.png")

        mark = len(guest.seen)
        guest.sendkey("ctrl-o")
        said["opened"] = guest.wait_for_line("drives: opened ", "Open in Tracker", mark)
        said["tracker"] = guest.wait_for_line("wm: window ", "Tracker's window", mark)
        time.sleep(2)
        guest._read_available()
        said["after"] = guest.seen[mark:]
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the machine stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    lines = [l.split("SATADRIVES ", 1)[1].split("|")
             for l in said.get("model", "").splitlines() if l.startswith("SATADRIVES ")]
    volumes = [l[1:] for l in lines if l[0] == "volume"]
    shown = "\n    ".join("|".join(l) for l in lines) or "(the model said nothing)"
    titles = [v[0] for v in volumes]

    check(titles == ["EFI system partition", "Microsoft reserved", "Windows", "Kosmos Home",
                     "Kosmos Sandboxes"]
          and [v[3] for v in volumes] == ["firmware", "machine", "nil", "home", "sandboxes"],
          "the Drives model did not name the five partitions for what they are, with "
          "their roles:\n    " + shown)

    home = next((v for v in volumes if v[0] == "Kosmos Home"), None)
    sand = next((v for v in volumes if v[0] == "Kosmos Sandboxes"), None)
    check(home is not None and home[2] == "kfs" and home[4] == "false" and home[5] == "true"
          and home[6] == "/Home" and home[12] == "false"
          and sand is not None and sand[5] == "true" and sand[6] == "/Sandboxes",
          "Kosmos Home and Sandboxes were not kfs, not read by the drive server, opening at "
          "/Home and /Sandboxes and kept out of Tracker's places:\n    " + shown)

    after = home_free(disk)
    facts_ok = False

    if home is not None and after is not None:
        try:
            block, size, used, free = int(home[7]), int(home[8]), int(home[9]), int(home[10])
            facts_ok = (block == 4096 and size == after[1] * 4096 == 64 * 1024 * 1024
                        and used + free == size and home[11] == "true"
                        and abs(free - after[0] * 4096) <= 1024 * 1024)
        except ValueError:
            pass

    check(facts_ok, "Home's facts were not its superblock's - a block of 4096, %s blocks, "
          "used and free adding up, free within a megabyte of the host's count %s:\n    %s"
          % (after and after[1], after and after[0] * 4096, shown))

    served = {l[1]: l[2:] for l in lines if l[0] == "served"}
    check(served.get("home") is not None and served["home"][1:3] == ["false", "nil"]
          and served["home"][3] != "nil",
          "the drive server served the Home partition under /Drives - a second reader "
          "beside /Home's writer: %r" % (served.get("home"),))
    check(served.get("firmware") is not None and served["firmware"][1] == "true"
          and served["firmware"][2] not in ("nil", "0"),
          "the control did not bite: the EFI system partition, which the drive server "
          "does serve, did not list under /Drives: %r" % (served.get("firmware"),))

    sectors = next((l for l in lines if l[0] == "sectors"), [])
    mounts = next((l for l in lines if l[0] == "mounts"), [])
    check(sectors[1:2] == ["nil"] and "disk server uses" in "|".join(sectors)
          and mounts[1:] == ["1", "kept on the home partition"]
          and all("ahci: disk 0's sectors %d on, %d of them, for a disk server" % (p[2], p[3] * MB)
                  in seen for p in (HOME, SANDBOXES)),
          "Home's sectors were not refused to a program, or /Home was not one mount on "
          "the partition with its file, or the two Kosmos partitions were not each guarded "
          "by a disk server of their own: %r %r" % (sectors, mounts))

    first = said.get("first", "")
    check(all(n in first for n in ("EFI system partition (", "Microsoft reserved (",
                                    "Windows (NTFS", "Kosmos Home (kfs", "Kosmos Sandboxes (kfs"))
          and "Not read" not in first,
          "the window's map did not name the five partitions: %r" % first)

    rows = dict(said.get("rows", []))
    facts = said.get("facts", [])
    check(rows.get(str(len(titles) - 1), "").startswith("Kosmos Home|kfs|in use as /Home")
          and "Partition|In use as|/Home, served by its disk server" in facts
          and "Filesystem|Block size|4.0 KB" in facts
          and "chosen partition 4" in said.get("home", ""),
          "the window's row and facts for Home did not say it is in use as /Home, with "
          "its block size: %r %r %r" % (said.get("rows"), facts, said.get("home")))

    after_open = said.get("after", "")
    sidebar = re.search(r"tracker: sidebar ([^\r\n]*)", after_open)
    check(said.get("opened", "").strip() == "/Home in Tracker"
          and "tracker: rows of /Home at " in after_open
          and sidebar is not None and "Untitled" in sidebar.group(1)
          and "EFI" not in sidebar.group(1) and "Kosmos" not in sidebar.group(1)
          and " died: " not in seen,
          "Open on Home did not send Tracker to /Home, or Tracker's sidebar listed the "
          "machine's partitions beside Windows' volume: %r %r"
          % (said.get("opened"), sidebar and sidebar.group(1)))

    check(outside(disk) == before,
          "a byte outside the two Kosmos partitions changed: the firmware's, Windows' "
          "or the partition table was written")

    if fails:
        kept = os.path.join(ROOT, "build", "gate", "sata-drives.log")
        os.makedirs(os.path.dirname(kept), exist_ok=True)

        with open(kept, "w") as f:
            f.write(seen)

        print("FAIL: %d of %d checks on a computer's own disk in the Drives window (the "
              "boot in %s):" % (len(fails), CHECKS, kept))

        for f in fails:
            print("  " + f)

        for l in seen.splitlines():
            if "drives" in l or "ahci" in l or "diskfs" in l or "sandboxes:" in l:
                print("  | " + l.strip()[:200])

        return 1

    print("PASS: %d checks on a computer's own disk in the Drives window (the EFI system "
          "partition, Microsoft reserved, Windows, Kosmos Home and Kosmos Sandboxes named, "
          "each with its role; Home's facts from its superblock by its disk server; the "
          "map and rows; Open on Home at /Home; the drive server serving the EFI partition "
          "and refusing Home, its sectors refused, /Home one mount; nothing outside the "
          "Kosmos partitions written). The window: %s" % (CHECKS, OUT))
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The SATA driver: a disk behind AHCI found (A1), and served read only (A2).

`docs/roadmap.md`, *SATA (AHCI)*: the M700's drive is behind an Intel SATA
controller, and Windows is on it. q35's own ICH9 AHCI controller is given a
64 MB disk laid out as one of those is - a protective MBR, a GPT, and a
Microsoft basic data partition beginning with an NTFS boot sector - and:

  - the driver finds the controller (8086:2922) and its ports;
  - the disk on port 0 answers IDENTIFY: QEMU's model, 64 MB in 131072
    sectors of 512;
  - its first sectors read: a protective MBR and a GPT;
  - one disk found and said, and served at `/Devices/disks`, read only;
  - at the prompt, `blocks.lua` sees one unit there, 131072 sectors of 512
    named QEMU HARDDISK; its sector 1 reads "EFI PART" and the partition's
    first sector "NTFS"; a sector past the end is refused by name; a write
    is refused as read only;
  - the Drives window's model lists it as a SATA drive of 64 MB;
  - and afterwards the image is the same bytes it was - nothing written.

Usage: run_ahci.py IMAGE
"""

import hashlib
import os
import struct
import re
import sys
import uuid
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import scratch                                              # noqa: E402

CHECKS = 14
SECTOR = 512
SECTORS = 131072                       # 64 MB
BASIC_DATA = "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"     # Microsoft basic data


def guid(text):
    return uuid.UUID(text).bytes_le


def windows_like(path):
    """A protective MBR, a GPT at both ends, and one basic data partition
    from 1 MB to the end, holding an NTFS boot sector and bytes after it."""
    entries = bytearray(128 * 128)
    first, last = 2048, SECTORS - 34
    entries[0:128] = (guid(BASIC_DATA) + uuid.uuid4().bytes_le
                      + struct.pack("<QQQ", first, last, 0)
                      + "Basic data partition".encode("utf-16-le").ljust(72, b"\0"))
    entries_crc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF

    def header(mine, other, table):
        h = bytearray(struct.pack("<8sIII4sQQQQ16sQIII", b"EFI PART", 0x00010000, 92, 0, b"\0\0\0\0",
                                  mine, other, 34, SECTORS - 34, uuid.uuid4().bytes_le,
                                  table, 128, 128, entries_crc))
        struct.pack_into("<I", h, 16, zlib.crc32(bytes(h)) & 0xFFFFFFFF)
        return bytes(h).ljust(SECTOR, b"\0")

    mbr = bytearray(SECTOR)
    mbr[446:462] = struct.pack("<BBBBBBBBII", 0, 0, 2, 0, 0xEE, 0xFF, 0xFF, 0xFF, 1, SECTORS - 1)
    mbr[510:512] = b"\x55\xAA"

    ntfs = bytearray(SECTOR)
    ntfs[0:3] = b"\xEB\x52\x90"
    ntfs[3:11] = b"NTFS    "
    ntfs[510:512] = b"\x55\xAA"

    with open(path, "wb") as f:
        f.truncate(SECTORS * SECTOR)
        f.seek(0)
        f.write(mbr)
        f.write(header(1, SECTORS - 1, 2))
        f.write(entries)
        f.seek(first * SECTOR)
        f.write(ntfs)
        f.write(os.urandom(256 * 1024))          # something of the partition's own
        f.seek((SECTORS - 33) * SECTOR)
        f.write(entries)
        f.write(header(SECTORS - 1, 1, SECTORS - 33))


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    disk = scratch.path("ahci-disk.img")
    windows_like(disk)
    before = digest(disk)
    fails = []

    def check(ok, complaint):
        if not ok:
            fails.append(complaint)

    # On q35's own AHCI controller, at 00:1f.2: its first port.
    R.extra_args(image, ["-fw_cfg", "name=opt/kosmos/doortest,string=all",
                         "-drive", "file=%s,format=raw,if=none,id=sata" % disk,
                         "-device", "ide-hd,drive=sata,bus=ide.0"])
    guest = R.Guest(image, 120)

    try:
        found = guest.wait_for_line("ahci: ", "the SATA driver to say what it found")
        check(found.startswith("8086:2922, AHCI 1."),
              "the controller was not q35's ICH9 in AHCI mode: %r" % found)
        disk_line = guest.wait_for_line("ahci: port 0, ", "the disk on port 0")
        check(disk_line.strip() == "QEMU HARDDISK, 64 MB in 131072 sectors of 512",
              "IDENTIFY did not say a 64 MB QEMU disk: %r" % disk_line)
        layout = guest.wait_for_line("ahci: port 0 holds", "the disk's first sectors")
        check(layout.strip() == "a GPT, its first sector a protective MBR",
              "the disk's GPT and protective MBR were not read: %r" % layout)
        # Commands end with the controller's interrupt, and no wait at the
        # probe had to be ended by its one-tick look instead (18.849).
        line = guest.wait_for_line("ahci: commands end with interrupt ",
                                   "the driver to wait on its interrupt")
        said = re.match(r"(\d+), the probe's waits (\d+) by it and (\d+) by a tick$",
                        line.strip())
        check(said is not None, "the interrupt was not claimed: %r" % line)
        # Unless no command waited at all: QEMU can end every command of
        # the probe before the driver first looks at PxCI, which a busy host
        # makes likely - twelve gates from 0.11.450 to 0.11.489 read "0 by
        # it and 0 by a tick" and passed alone. Nothing waited, so nothing
        # is proven either way, and the line says so rather than failing.
        # A wait ended by a tick still fails, below.
        if said is not None and said.group(2) == "0" and said.group(3) == "0":
            print("ahci: every command at the probe was done before its first look; "
                  "the interrupt not seen this boot")
        else:
            check(said is not None and int(said.group(2)) > 0,
                  "no command at the probe was ended by its interrupt: %r" % line)
        check(said is not None and said.group(3) == "0", "a command at the probe "
              "waited a tick for an interrupt that did not come: %r" % line)
        count = guest.wait_for_line("ahci: 1 disk", "how many disks")
        check(count.strip() == "found", "the driver did not say one disk found: %r" % count)
        # And served rather than ended: a role that returns runs init's
        # chunk again, which took the screen from the shell on 13 October.
        served = guest.wait_for_line("ahci: serving ", "the driver to serve")
        check(served == "1 disk at /Devices/disks",
              "the driver did not say it serves one disk: %r" % served)

        # ---- A2: the blocks, from a program ----
        #
        # A program, written to /Temporary and run, as `run_x86.py` reads a
        # stick's blocks: `use` is a program's, not the prompt's. A write is
        # sent as the protocol's own bytes, since `blocks.lua` has none -
        # refused, because the endpoint every program has only reads - and
        # `fs.raw` answers more than the reply, so it is in parentheses.
        guest.wait_for("kosmos> ", "reached a prompt")
        guest.type('fs.write("/Temporary/sata.lua", [['
                   'local b = use("/Kosmos/Libraries/blocks.lua") '
                   'local i, why = b.info(0, b.DISKS) '
                   'print("SATAINFO", b.units(b.DISKS), i and i.blocks, '
                   'i and i.block_size, i and i.product or why) '
                   'local r = b.open(b.DISKS) '
                   'local g = r:read(0, 1, 1) local n = r:read(0, 2048, 1) '
                   'local e, past = r:read(0, 131072, 1) '
                   'print("SATAREAD", g and g:sub(1, 8), n and n:sub(4, 7), '
                   'tostring(e), past) '
                   'print("SATAWRITE", (string.unpack("<I4", (fs.raw("/Devices/disks", '
                   'string.pack("<I4I4I8I4I4", 4, 0, 0, 1, r.handle), nil, "blocks"))))) '
                   'r:close() '
                   'local dl = use("/Kosmos/Libraries/drivelist.lua") '
                   'for _, d in ipairs(dl.drives()) do if d.sata then '
                   'print("SATADRIVE", d.kind, d.name, d.bytes) end end '
                   'print("SATADONE", 1)]])')
        # The prompt again before the mark: the line above echoes every
        # marker without its tab, and `SATADONE` with nothing after it was
        # matched in that echo, before the program had run.
        guest.wait_for_line("true", "the program written", len(guest.seen) - 1)
        mark = len(guest.seen)
        guest.type("/Temporary/sata.lua")

        info = guest.wait_for_line("SATAINFO\t", "a SATA disk's INFO", mark).split("\t")
        check(info == ["1", "131072", "512", "QEMU HARDDISK"],
              "/Devices/disks did not say one 64 MB disk named QEMU HARDDISK: %r" % info)

        read = guest.wait_for_line("SATAREAD\t", "sectors read from /Devices/disks", mark).split("\t")
        check(read[:2] == ["EFI PART", "NTFS"],
              "the disk's GPT header and its partition's first sector did not "
              "read back from /Devices/disks: %r" % read[:2])
        check(read[2:] == ["nil", "that block is past the drive's end"],
              "a sector past the disk's end was not refused by name: %r" % read[2:])

        wrote = guest.wait_for_line("SATAWRITE\t", "a write to /Devices/disks answered", mark)
        check(wrote == "7", "a write to /Devices/disks was not refused as read "
              "only (BLOCK_ERR_READ_ONLY, 7): %r" % wrote)

        guest.wait_for_line("SATADONE\t", "the drive list", mark)
        drive = guest.seen[mark:].split("SATADRIVE\t")
        drive = drive[-1].split("\n")[0].strip().split("\t") if len(drive) > 1 else []
        check(drive == ["SATA drive", "QEMU HARDDISK", "67108864"],
              "the Drives window's model did not list the SATA disk: %r" % drive)
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the machine stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    check(digest(disk) == before, "the disk was written to: its bytes changed")

    if fails:
        print("FAIL: %d of %d checks on the SATA driver:" % (len(fails), CHECKS))
        for f in fails:
            print("  " + f)
        for l in seen.splitlines():
            if "ahci" in l or "SATA" in l:
                print("  | " + l.strip()[:200])
        return 1

    print("PASS: %d checks on the SATA driver (q35's ICH9 found in AHCI mode; a 64 MB disk's "
          "IDENTIFY; its protective MBR and GPT read; one disk said and served; /Devices/disks' "
          "INFO, a GPT header and an NTFS sector read, past the end refused, a write refused; "
          "the drive in the Drives model; the disk not written)" % CHECKS)
    return 0


if __name__ == "__main__":
    sys.exit(main())

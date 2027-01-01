#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""**Every common filesystem, named at `/Drives`** (`drives_probe`,
`docs/drives.md`, *What a drive holds*).

Diego, 6 December 2026, after a drive formatted on a Mac showed on the M700
as "a filesystem this cannot read": "add recognizers for all common
filesystems", and "the Drives app can give as much info as possible".

Two sticks on xHCI, made here:

  - **a GPT stick of sixteen partitions**, one per format the drive server
    names and does not read - HFS+, HFS, APFS, ext2, ext3, ext4, XFS,
    Btrfs, ReFS, F2FS, ISO 9660, UDF, LUKS, swap, JFS and FAT12 - each
    holding the superblock its format's document describes, written by
    this file. Sixteen volumes are four pages of `/Drives`' listing, so
    `fs.volumes` has to page.
  - **an MBR stick whose one partition is type 0xAF** with the volume
    header of the M700's own drive, as it was read off it on 6 December:
    the case that started this.

A program asks `fs.volumes`, and every volume has to come back with its
format, its label where the superblock keeps one, which kind of its format
it is, its block size, its partition table and type - and not readable,
since Kosmos names these and opens none of them yet. And the Drives
window's model, `drivelist.details`, has to say the HFS+ partition's type
in words, "Apple HFS or HFS+ (0xAF)".

Usage: run_fsprobe.py IMAGE
"""

import os
import re
import struct
import sys
import uuid
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

SECTOR = 512
SECTORS = 131072                        # 64 MB
EACH = 3072                             # sectors a partition
FIRST = 2048
LINUX = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"

# The M700's drive, 6 December: its volume header's first 48 bytes.
M700 = bytes.fromhex(
    "482b0004800020004846534a00000e90e6bcead3e6bd167000000000"
    "e6bd15030000004b0000001100001000" "07470a00")


def put(buf, at, data):
    buf[at:at + len(data)] = data


def blank():
    """The 77 sectors a probe can look at: 0 to 128 of a partition."""
    return bytearray(129 * SECTOR)


def hfsplus():
    p = blank()
    put(p, 1024, M700)
    return p


def hfs():
    p = blank()
    put(p, 1024, b"BD")
    put(p, 1024 + 20, struct.pack(">I", 1536))
    put(p, 1024 + 36, bytes([8]) + b"Old Disk")
    return p


def apfs():
    p = blank()
    put(p, 32, b"NXSB" + struct.pack("<I", 4096))
    put(p, 72, uuid.UUID("11111111-2222-3333-4444-555555555555").bytes)
    return p


def ext(label, compat, incompat, ro):
    p = blank()
    put(p, 1024 + 24, struct.pack("<I", 2))
    put(p, 1024 + 56, struct.pack("<H", 0xEF53))
    put(p, 1024 + 92, struct.pack("<III", compat, incompat, ro))
    put(p, 1024 + 104, uuid.UUID("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee").bytes)
    put(p, 1024 + 120, label.encode())
    return p


def xfs():
    p = blank()
    put(p, 0, b"XFSB" + struct.pack(">I", 4096))
    put(p, 32, uuid.UUID("12345678-1234-1234-1234-123456789abc").bytes)
    put(p, 100, struct.pack(">H", 0xB4A5))
    put(p, 108, b"xfsvol")
    return p


def btrfs():
    p = blank()
    sb = 65536
    put(p, sb + 32, uuid.UUID("01020304-0506-0708-090a-0b0c0d0e0f10").bytes)
    put(p, sb + 64, b"_BHRfS_M")
    put(p, sb + 0x90, struct.pack("<I", 4096))
    put(p, sb + 0x12B, b"pool")
    return p


def refs():
    p = blank()
    put(p, 3, b"ReFS\0\0\0\0")
    return p


def f2fs():
    p = blank()
    put(p, 1024, struct.pack("<IHHIII", 0xF2F52010, 1, 16, 9, 3, 12))
    return p


def iso():
    p = blank()
    put(p, 32768, b"\x01CD001")
    put(p, 32768 + 40, b"MYDISC".ljust(32))
    put(p, 32768 + 128, struct.pack("<H", 2048))
    return p


def udf():
    p = iso()
    put(p, 34816, b"\x00BEA01")
    put(p, 36864, b"\x00NSR03")
    return p


def luks():
    p = blank()
    put(p, 0, b"LUKS\xba\xbe" + struct.pack(">H", 2))
    put(p, 24, b"vault")
    return p


def swap():
    p = blank()
    put(p, 1024, struct.pack("<I", 1))
    put(p, 1024 + 28, b"swap0")
    put(p, 4086, b"SWAPSPACE2")
    return p


def jfs():
    p = blank()
    put(p, 32768, b"JFS1")
    return p


def fat12():
    """A 1.44 MB floppy's boot sector: 2880 sectors, too few clusters for
    anything but FAT12."""
    p = blank()
    bpb = struct.pack("<3s8sHBHBHHBHHHII", b"\xEB\x3C\x90", b"MSDOS5.0", 512, 1, 1, 2,
                      224, 2880, 0xF0, 9, 18, 2, 0, 0)
    put(p, 0, bpb)
    put(p, 36, bytes([0, 0, 0x29]) + struct.pack("<I", 0x1234ABCD) + b"FLOPPY     " + b"FAT12   ")
    put(p, 510, b"\x55\xAA")
    return p


# What each partition holds, and what the guest has to say about it:
# filesystem, label, detail, block size.
FORMATS = [
    (hfsplus, "HFS+", "", "journalled", 4096),
    (hfs, "HFS", "Old Disk", "", 1536),
    (apfs, "APFS", "", "a container of volumes", 4096),
    (lambda: ext("e2", 0, 0x2, 0), "ext2", "e2", "", 4096),
    (lambda: ext("e3", 0x4, 0x2, 0), "ext3", "e3", "journalled", 4096),
    (lambda: ext("e4", 0x4, 0x242, 0), "ext4", "e4", "journalled, extents", 4096),
    (xfs, "XFS", "xfsvol", "version 5", 4096),
    (btrfs, "Btrfs", "pool", "", 4096),
    (refs, "ReFS", "", "", 0),
    (f2fs, "F2FS", "", "version 1.16", 4096),
    (iso, "ISO 9660", "MYDISC", "", 2048),
    (udf, "UDF", "", "UDF 2.00 or later", 0),
    (luks, "LUKS", "vault", "LUKS2, encrypted", 0),
    (swap, "swap", "swap0", "version 1", 4096),
    (jfs, "JFS", "", "", 0),
    (fat12, "FAT12", "FLOPPY", "", 512),
]


def gpt_stick(path):
    entries = bytearray(128 * 128)

    for i in range(len(FORMATS)):
        first = FIRST + i * EACH
        entries[i * 128:(i + 1) * 128] = (
            uuid.UUID(LINUX).bytes_le + uuid.uuid4().bytes_le
            + struct.pack("<QQQ", first, first + EACH - 1, 0)
            + ("part %d" % (i + 1)).encode("utf-16-le").ljust(72, b"\0"))

    crc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF

    def header(mine, other, table):
        h = bytearray(struct.pack("<8sIII4sQQQQ16sQIII", b"EFI PART", 0x00010000, 92, 0,
                                  b"\0\0\0\0", mine, other, 34, SECTORS - 34,
                                  uuid.uuid4().bytes_le, table, 128, 128, crc))
        struct.pack_into("<I", h, 16, zlib.crc32(bytes(h)) & 0xFFFFFFFF)
        return bytes(h).ljust(SECTOR, b"\0")

    mbr = bytearray(SECTOR)
    mbr[446:462] = struct.pack("<BBBBBBBBII", 0, 0, 2, 0, 0xEE, 0xFF, 0xFF, 0xFF, 1, SECTORS - 1)
    mbr[510:512] = b"\x55\xAA"

    with open(path, "wb") as f:
        f.truncate(SECTORS * SECTOR)
        f.seek(0)
        f.write(mbr)
        f.write(header(1, SECTORS - 1, 2))
        f.write(entries)

        for i, (make, *_rest) in enumerate(FORMATS):
            f.seek((FIRST + i * EACH) * SECTOR)
            f.write(make())

        f.seek((SECTORS - 33) * SECTOR)
        f.write(entries)
        f.write(header(SECTORS - 1, 1, SECTORS - 33))


def mbr_stick(path):
    """The M700's drive in small: an MBR, one partition of type 0xAF from
    sector 2048, HFS+ in it."""
    size = 32768
    mbr = bytearray(SECTOR)
    mbr[446:462] = struct.pack("<BBBBBBBBII", 0x80, 0xFE, 0xFF, 0xFF, 0xAF, 0xFE, 0xFF, 0xFF,
                               2048, size - 2048)
    mbr[510:512] = b"\x55\xAA"

    with open(path, "wb") as f:
        f.truncate(size * SECTOR)
        f.seek(0)
        f.write(mbr)
        f.seek(2048 * SECTOR)
        f.write(hfsplus())


SAY = 'local function say(what, rest) print("probe" .. ": " .. what .. " " .. tostring(rest)) end '
LISTING = SAY + (
    'local n = 0 '
    'for _, v in ipairs(fs.volumes("/Drives") or {}) do n = n + 1 '
    'say("volume", table.concat({ v.unit, v.partition, v.filesystem, v.label or "", '
    'v.detail or "", tostring(v.block_size or 0), v.table, tostring(v.part_type or ""), '
    'tostring(v.type_guid or ""), tostring(v.readable), tostring(v.id or "") }, "|")) end '
    'say("count", n) '
    'local dl = use("/Kosmos/Libraries/drivelist.lua") '
    'for _, d in ipairs(dl.drives()) do for _, v in ipairs(d.volumes) do '
    'if v.table == "MBR" then for _, r in ipairs(dl.details(d, v)) do '
    'say("detail", r.group .. "|" .. r.label .. "|" .. r.value) end end end end '
    'say("listed", "done")'
)


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    work = scratch.directory("fsprobe")
    gpt, mbr = os.path.join(work, "gpt.img"), os.path.join(work, "mbr.img")
    gpt_stick(gpt)
    mbr_stick(mbr)

    import run_screenshot as R                                  # noqa: E402

    R.extra_args(image, ["-fw_cfg", "name=opt/kosmos/doortest,string=all",
                         "-device", "qemu-xhci,id=usb0",
                         "-drive", "file=%s,format=raw,if=none,id=gpt" % gpt,
                         "-device", "usb-storage,bus=usb0.0,drive=gpt",
                         "-drive", "file=%s,format=raw,if=none,id=mbr" % mbr,
                         "-device", "usb-storage,bus=usb0.0,drive=mbr"])
    guest = R.Guest(image, 180)
    fails = []

    try:
        guest.wait_for("kosmos>", "a shell prompt")
        guest.wait_for("drives: serving /Drives", "the drive server to be ready")
        since = len(guest.seen)
        guest.type("fs.write('/Temporary/l.lua', %r)" % LISTING)
        guest.type("/Temporary/l.lua")
        guest.wait_for("probe: listed done", "the listing", since)
        out = guest.seen[since:]
    except R.Failure as e:
        print("FAIL: %s" % e)
        return 1
    finally:
        guest.close()

    rows = [l.split("|") for l in re.findall(r"^probe: volume (.*?)\r?$", out, re.M)]
    by_fs = {}

    for r in rows:
        by_fs.setdefault(r[2], []).append(r)

    for _make, fs, label, detail, block in FORMATS:
        got = [r for r in by_fs.get(fs, []) if r[6] == "GPT"]

        if not got:
            fails.append("%s: not listed as %s" % (fs, fs))
            continue

        r = got[0]

        if r[3] != label:
            fails.append("%s: label %r, wanted %r" % (fs, r[3], label))
        if r[4] != detail:
            fails.append("%s: detail %r, wanted %r" % (fs, r[4], detail))
        if int(r[5]) != block:
            fails.append("%s: block size %s, wanted %d" % (fs, r[5], block))
        if r[8].upper() != LINUX:
            fails.append("%s: type GUID %r, wanted Linux's" % (fs, r[8]))
        if r[9] != "false":
            fails.append("%s: readable, and nothing reads it yet" % fs)

    for fs, want in (("ext4", "uuid:AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"),
                     ("XFS", "uuid:12345678-1234-1234-1234-123456789ABC")):
        got = [r for r in by_fs.get(fs, []) if r[6] == "GPT"]
        if got and got[0][10] != want:
            fails.append("%s: identity %r, wanted %r" % (fs, got[0][10], want))

    mbr_rows = [r for r in rows if r[6] == "MBR"]

    if len(mbr_rows) != 1 or mbr_rows[0][2] != "HFS+" or mbr_rows[0][7] != "175":
        fails.append("the MBR stick: wanted one HFS+ volume of type 175 (0xAF), got %r" % mbr_rows)

    count = re.search(r"^probe: count (\d+)", out, re.M)
    if not count or int(count.group(1)) != len(FORMATS) + 1:
        fails.append("fs.volumes gave %s volumes, wanted %d - every page of them"
                     % (count and count.group(1), len(FORMATS) + 1))

    details = re.findall(r"^probe: detail (.*?)\r?$", out, re.M)
    for want in ("Partition|Type|Apple HFS or HFS+ (0xAF)",
                 "Drive|Table|Master Boot Record (MBR)",
                 "Filesystem|Format|HFS+, Mac OS Extended", "Filesystem|Kind|journalled",
                 "Filesystem|Block size|4.0 KB"):
        if want not in details:
            fails.append("drivelist.details did not say %r: %r" % (want, details))

    for row in details:
        if row.endswith("|false") or row.endswith("|nil"):
            fails.append("drivelist.details said a fact nobody gave: %r" % row)

    if " died: " in out:
        i = out.find(" died: ")
        fails.append("something died: %s" % out[i - 120:][:300])

    if fails:
        print("FAIL: %d of the formats were not named as their superblocks say:" % len(fails))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d filesystems named at /Drives from their superblocks - label, kind, "
          "block size, partition type - across four pages, and the M700's HFS+ drive "
          "on its MBR stick" % len(FORMATS))
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""An NTFS stick, made on this Mac (`docs/drives.md`, *NTFS*).

`mkntfs` makes the volume and `ntfsput` fills it, both from `libntfs-3g`
built for this Mac (`make build/host/mkntfs build/host/ntfsput`) - Homebrew's
ntfs-3g needs macFUSE, which needs a password. The volume goes in the first
partition of an MBR of type 0x07, as a stick Windows formatted has it, and
a second partition beside it is what BitLocker leaves: its boot sector says
`-FVE-FS-` where NTFS says its name, over ciphertext.

What is on it is chosen for what a reader can get wrong:

  - **hello.txt**, nineteen bytes: small enough that NTFS keeps it in its
    MFT record rather than in clusters (resident);
  - **Italy/roma.txt and Italy/Firenze/duomo.txt**, paths one and two down;
  - **film.bin**, 4 MB, read whole and into a region;
  - **spread.bin**, grown after a file was written behind it, so its runs
    are two, with a gap between;
  - **sparse.bin**, a thousand bytes, a hole, and a thousand more three
    megabytes on: what is in the hole reads as zeros;
  - **Many/**, forty names - more than an MFT record's index root holds, so
    the directory is a B+ tree of index blocks, and more than a page of a
    `/Drives` listing;
  - **a name that is not ASCII**, which NTFS keeps in UTF-16 and `/Drives`
    hands over in UTF-8;
  - **Holiday photos.txt with HOLIDA~1.TXT beside it**, the 8.3 name Windows
    gives a long one: a second entry in the directory for the same file,
    which a listing must not show twice.

`tools/test_ntfs.py` reads it on this Mac through the same seam the NTFS
server reads a stick through, and `tools/run_ntfs.py` through `/Drives` on
a booted machine. macOS's own NTFS, which reads without a password, is the
second witness to its free space.
"""

import os
import struct
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scratch                                              # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
MKNTFS = os.path.join(ROOT, "build", "host", "mkntfs")
NTFSPUT = os.path.join(ROOT, "build", "host", "ntfsput")

LABEL = "TRAVEL"
FIRST = 2048                    # the partition's first sector, as Windows puts it
VOLUME_MB = 64
CLUSTER = 4096
BITLOCKER_SECTORS = 2048        # 1 MB

FILM_BYTES = 4 * 1024 * 1024
FILM = bytes((i * 131 + (i >> 12)) & 0xFF for i in range(FILM_BYTES))
SPREAD = bytes((i * 7 + 3) & 0xFF for i in range(9 * CLUSTER))
SPARSE_HEAD = b"h" * 1000
SPARSE_AT = 3000000
SPARSE_TAIL = b"t" * 1000
UNICODE = "Grüße 写真.txt"
LONG = "Holiday photos.txt"
SHORT = "HOLIDA~1.TXT"
MANY = ["n%02d.txt" % i for i in range(40)]

FILES = {
    "hello.txt": b"Kosmos reads NTFS.\n",
    "Italy/roma.txt": b"roma\n",
    "Italy/Firenze/duomo.txt": b"duomo\n",
    "film.bin": FILM,
    "spread.bin": SPREAD,
    "behind.bin": b"b" * CLUSTER,
    "sparse.bin": SPARSE_HEAD + bytes(SPARSE_AT - len(SPARSE_HEAD)) + SPARSE_TAIL,
    UNICODE: b"unicode\n",
    LONG: b"holiday\n",
}
FILES.update({"Many/" + n: n.encode() + b"\n" for n in MANY})
DIRECTORIES = ["Italy", "Italy/Firenze", "Many"]


def available():
    return os.path.exists(MKNTFS) and os.path.exists(NTFSPUT)


def fnv(data):
    """The 64-bit FNV-1a `ntfsls` prints for a file."""
    h = 0xcbf29ce484222325
    for b in data:
        h = ((h ^ b) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    return "%016x" % h


def volume(path):
    """The NTFS volume alone, made and filled, in `path`."""
    with open(path, "wb") as f:
        f.truncate(VOLUME_MB * 1024 * 1024)

    subprocess.run([MKNTFS, "-F", "-f", "-q", "-L", LABEL, "-c", str(CLUSTER), "-s", "512",
                    "-p", str(FIRST), "-H", "255", "-S", "63", path],
                   check=True, capture_output=True)

    work = scratch.directory("ntfs-files")
    try:
        def source(name, data):
            there = os.path.join(work, name)
            with open(there, "wb") as f:
                f.write(data)
            return there

        lines = ["mkdir\t" + d for d in DIRECTORIES]

        for name in ["hello.txt", "Italy/roma.txt", "Italy/Firenze/duomo.txt", "film.bin", UNICODE, LONG]:
            lines.append("put\t%s\t%s" % (name, source("f%d" % len(lines), FILES[name])))

        lines.append("dosname\t%s\t%s" % (LONG, SHORT))

        # Two clusters, a file behind them, then the rest: two runs.
        lines.append("put\tspread.bin\t" + source("s1", SPREAD[:2 * CLUSTER]))
        lines.append("put\tbehind.bin\t" + source("b", FILES["behind.bin"]))
        lines.append("append\tspread.bin\t" + source("s2", SPREAD[2 * CLUSTER:]))

        # A head, then a tail far past it: the library leaves the hole sparse.
        lines.append("put\tsparse.bin\t" + source("p1", SPARSE_HEAD))
        lines.append("at\tsparse.bin\t%d\t%s" % (SPARSE_AT, source("p2", SPARSE_TAIL)))

        for n in MANY:
            lines.append("put\tMany/%s\t%s" % (n, source("m" + n, FILES["Many/" + n])))

        subprocess.run([NTFSPUT, path], input=("\n".join(lines) + "\n").encode(),
                       check=True, capture_output=True)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def bitlocker():
    """What BitLocker's boot sector says of itself, over a megabyte of
    what reads as ciphertext."""
    sector = bytearray(512)
    sector[0:3] = b"\xEB\x58\x90"
    sector[3:11] = b"-FVE-FS-"
    sector[510:512] = b"\x55\xAA"
    rest = bytes((i * 151 + 17) & 0xFF for i in range((BITLOCKER_SECTORS - 1) * 512))
    return bytes(sector) + rest


def build(path):
    """The stick: an MBR, the NTFS volume at sector 2048, BitLocker's beside
    it. Returns the volume's serial as `/Drives` names it."""
    part = path + ".ntfs"
    volume(part)
    sectors = os.path.getsize(part) // 512
    second = FIRST + sectors

    mbr = bytearray(512)

    def entry(at, first, count):
        mbr[at + 4] = 0x07                      # NTFS, exFAT and BitLocker's type
        mbr[at + 8:at + 12] = struct.pack("<I", first)
        mbr[at + 12:at + 16] = struct.pack("<I", count)

    entry(446, FIRST, sectors)
    entry(462, second, BITLOCKER_SECTORS)
    mbr[440:444] = struct.pack("<I", 0x4B534F4D)  # a disk signature
    mbr[510:512] = b"\x55\xAA"

    with open(path, "wb") as out, open(part, "rb") as vol:
        out.write(bytes(mbr))
        out.write(bytes((FIRST - 1) * 512))
        while True:
            piece = vol.read(1 << 20)
            if not piece:
                break
            out.write(piece)
        out.write(bitlocker())
        out.write(bytes(2048 * 512))            # and the rest of the stick, empty

    with open(part, "rb") as vol:
        vol.seek(0x48)
        serial = struct.unpack("<Q", vol.read(8))[0]

    os.remove(part)
    return "ntfs:%016X" % serial


def mac_free(path):
    """The free space macOS's own NTFS counts in the volume alone at `path`,
    or None where it cannot be asked. Mounted read only, in a folder of the
    caller's, never under /Volumes - no password, as `exfatstick.py`'s."""
    if shutil.which("hdiutil") is None:
        return None

    work = scratch.directory("ntfs-mount")
    try:
        mount = os.path.join(work, "m")
        os.makedirs(mount)
        attached = subprocess.run(["hdiutil", "attach", "-nobrowse", "-readonly",
                                   "-mountpoint", mount, "-imagekey",
                                   "diskimage-class=CRawDiskImage", path],
                                  capture_output=True)
        if attached.returncode != 0:
            return None
        try:
            st = os.statvfs(mount)
            return st.f_bfree * st.f_frsize
        finally:
            subprocess.run(["hdiutil", "detach", mount], capture_output=True)
    finally:
        shutil.rmtree(work, ignore_errors=True)

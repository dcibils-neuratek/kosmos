#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""exFAT volumes made and filled by this Mac's own exFAT (USB step 6f).

**Somebody else's reading of the format**, as `fatstick.py` is for FAT with
mtools: `hdiutil` makes the volume, macOS mounts it in a folder of the
caller's - never under /Volumes, and hidden from the Finder - and the files
go in through macOS's exFAT driver, so `exfat_decode.c` is held to bytes it
did not write. Nothing here asks for a password: an image a user made is
theirs to attach.

`make` is the one way both callers get a volume - `tools/test_fat.py` on
this Mac through `fatls`, and `tools/run_x86.py`'s `usb_exfat` through the
drive server on a booted machine (`build`, the stick).

macOS writes an AppleDouble `._` file beside each file it is given; those are
its own, and a check counts only the files that were put there.
"""

import os
import shutil
import struct
import subprocess
import sys

import scratch

CLUSTER = 4096                  # what hdiutil chooses for a volume of this size

# The stick the guest reads: its label, and what is on it.
LABEL = "TRAVEL"
FILM_BYTES = 4 * 1024 * 1024
FILM = bytes((i * 131 + (i >> 12)) & 0xFF for i in range(FILM_BYTES))
SPREAD = bytes((i * 7) & 0xFF for i in range(6 * CLUSTER))
EXTENDED_WRITTEN, EXTENDED_BYTES = 1000, 200000


def available():
    return sys.platform == "darwin" and shutil.which("hdiutil") is not None


def run(argv):
    result = subprocess.run(argv, capture_output=True, text=True)
    if result.returncode != 0:
        raise RuntimeError("%s failed: %s" % (" ".join(argv), result.stderr.strip()))
    return result.stdout


def make(image, label, fill, layout="MBRSPUD", megabytes=64):
    """An exFAT volume in `image`, with no partition table (`layout` NONE)
    or in the MBR partition hdiutil makes, filled by `fill(mounted_folder)`.
    Returns the sector the volume begins at."""
    work = scratch.directory("exfat-mount")
    mount = os.path.join(work, "mounted")
    os.makedirs(mount)
    attached = False

    try:
        run(["hdiutil", "create", "-size", "%dm" % megabytes, "-fs", "ExFAT",
             "-volname", label, "-layout", layout, image + ".dmg"])
        os.replace(image + ".dmg", image)
        run(["hdiutil", "attach", "-nobrowse", "-mountpoint", mount, "-imagekey",
             "diskimage-class=CRawDiskImage", image])
        attached = True
        fill(mount)
        run(["hdiutil", "detach", mount])
        attached = False
    finally:
        if attached:
            subprocess.run(["hdiutil", "detach", "-force", mount], capture_output=True)
        shutil.rmtree(work, ignore_errors=True)

    with open(image, "rb") as f:
        head = f.read(512)

    if layout == "NONE":
        return 0

    return struct.unpack("<I", head[446 + 8:446 + 12])[0]


def grown(mount, name, data, behind="behind.bin"):
    """`name` written as two clusters, a file put behind it, then the rest of
    `data` added: a file whose clusters the table has to chain, which macOS
    otherwise writes contiguous (NoFatChain)."""
    with open(os.path.join(mount, name), "wb") as f:
        f.write(data[:2 * CLUSTER])
    with open(os.path.join(mount, behind), "wb") as f:
        f.write(b"b" * CLUSTER)
    with open(os.path.join(mount, name), "ab") as f:
        f.write(data[2 * CLUSTER:])


def extended(mount, name):
    """A file written for a thousand bytes and extended past them: its
    ValidDataLength under its DataLength, zeros after."""
    with open(os.path.join(mount, name), "wb") as f:
        f.write(b"x" * EXTENDED_WRITTEN)
        f.truncate(EXTENDED_BYTES)


def extended_bytes():
    return b"x" * EXTENDED_WRITTEN + bytes(EXTENDED_BYTES - EXTENDED_WRITTEN)


def build(path):
    """The guest's stick: one exFAT volume in an MBR partition, as a stick
    from a shop is. Returns the id `/Drives` must report for it, and the
    bytes free macOS counted once its files were in."""
    free = []

    def fill(mount):
        with open(os.path.join(mount, "hello.txt"), "wb") as f:
            f.write(b"Kosmos reads exFAT.\n")
        os.makedirs(os.path.join(mount, "Italy"))
        with open(os.path.join(mount, "Italy", "roma.txt"), "wb") as f:
            f.write(b"roma\n")
        with open(os.path.join(mount, "film.bin"), "wb") as f:
            f.write(FILM)
        grown(mount, "spread.bin", SPREAD)
        extended(mount, "extended.bin")
        os.sync()
        st = os.statvfs(mount)
        free.append(st.f_bfree * st.f_frsize)

    first = make(path, LABEL, fill)

    with open(path, "rb") as f:
        f.seek(first * 512 + 100)
        serial = struct.unpack("<I", f.read(4))[0]

    return "fat:%04X-%04X" % (serial >> 16, serial & 0xFFFF), free[0]

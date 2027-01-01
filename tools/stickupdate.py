#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Puts a newer Kosmos on a stick and leaves its /Home as it is.

Writes the image's start-up partition over the stick's, with the stick's own
/Home named in its start words, and reads it back. It refuses a stick whose
partitions are not laid out as the image's are, before writing anything.

Exit 0 when the stick holds the new Kosmos, 1 when what was read back
differs, 2 when nothing was written.

With ESSENTIALS and HOME, the packed apps that go with that Kosmos and the
stick's /Home partition, it puts the apps on the stick first. Kosmos installs
them when it starts.

Usage: stickupdate.py IMAGE DEVICE [ESSENTIALS HOME]
"""

import os
import re
import shutil
import struct
import subprocess
import sys
import uuid
import zipfile

import scratch
from mkusb_image import ESP_TYPE_GUID, KOSMOS_TYPE_GUID, SECTOR, guid_bytes

CHUNK = 4 * 1024 * 1024
WORD = b"opt/kosmos/home="
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CARRIED = "/Home/System/Essentials"    # `packages.CARRIED` in packages.lua
NEEDS = 4                              # free space, in packed apps' sizes


class Refused(Exception):
    """Why nothing was written."""


def read_at(fd, offset, length):
    parts = []
    while length:
        part = os.pread(fd, min(length, CHUNK), offset)
        if not part:
            raise Refused("it ended before it should")
        parts.append(part)
        offset += len(part)
        length -= len(part)
    return b"".join(parts)


def write_at(fd, offset, data):
    view = memoryview(data)
    while view:
        done = os.pwrite(fd, view[:CHUNK], offset)
        offset += done
        view = view[done:]


def partitions(fd, what):
    """The start-up partition's first and last sector, /Home's, and /Home's
    own GUID as text."""
    if read_at(fd, SECTOR, SECTOR)[:8] != b"EFI PART":
        raise Refused("%s has no GUID partition table" % what)
    table = read_at(fd, 2 * SECTOR, SECTOR)
    start, home = table[:128], table[128:256]
    if (start[:16] != guid_bytes(ESP_TYPE_GUID)
            or start[56:68] != "KOSMOS".encode("utf-16-le")
            or home[:16] != guid_bytes(KOSMOS_TYPE_GUID)):
        raise Refused("%s is not a Kosmos stick with a /Home of its own" % what)
    return (struct.unpack("<QQ", start[32:48]), struct.unpack("<QQ", home[32:48]),
            str(uuid.UUID(bytes_le=bytes(home[16:32]))).upper().encode())


def carry(packed, home):
    """Puts the Essentials in the zip `packed` into a folder on the /Home at
    `home`, for Kosmos to install when it starts. The list goes last, so a
    folder without all its files has no list and Kosmos leaves it alone."""
    work = scratch.directory("carried")

    def kfs(*args):
        done = subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                               os.path.join(ROOT, "tools", "kfs.lua"), *args],
                              cwd=ROOT, capture_output=True, text=True)
        if done.returncode:
            raise Refused(done.stderr.strip().removeprefix("kfs: ") or "kfs.lua failed")
        return done.stdout

    try:
        with zipfile.ZipFile(packed) as z:
            names = [n for n in z.namelist() if "/" not in n and not n.startswith(".")]
            z.extractall(work, names)

        # Each app is unpacked beside the one in use, so that much room too.
        need = NEEDS * sum(os.path.getsize(os.path.join(work, n)) for n in names) // 1024
        free = int(re.search(r", (\d+) KB", kfs("df", home)).group(1))

        if free < need:
            raise Refused("its /Home has %d MB free and the apps need %d MB" % (free >> 10, need >> 10))

        put = []

        try:
            for name in sorted(names, key=lambda n: n.startswith("index")):
                put.append(name)
                kfs("put", home, os.path.join(work, name), CARRIED + "/" + name)
        except Refused:
            for name in put[:-1]:
                kfs("rm", home, CARRIED + "/" + name)
            raise
    finally:
        shutil.rmtree(work)


def fitted(image, device):
    """The image's start-up partition with the stick's own /Home named in it,
    and where it goes on the stick."""
    source = os.open(image, os.O_RDONLY)
    stick = os.open(device, os.O_RDONLY)
    try:
        start, home, new_name = partitions(source, "the image")
        old_start, old_home, own_name = partitions(stick, "the stick")
        if start != old_start or home[0] != old_home[0]:
            raise Refused("the stick's partitions are not where the image's are")

        offset = start[0] * SECTOR
        data = read_at(source, offset, (start[1] - start[0] + 1) * SECTOR)
        if data.count(WORD + new_name) != 1:
            raise Refused("the image does not name its /Home once in its start words")
        return data.replace(WORD + new_name, WORD + own_name), offset
    finally:
        os.close(source)
        os.close(stick)


def update(image, device, apps=None):
    """True when the stick holds the new start-up partition. `apps` is the
    packed Essentials and where the stick's /Home is, or None."""
    data, offset = fitted(image, device)

    # With the stick closed: macOS opens no partition of a drive that is open.
    if apps:
        carry(*apps)
        os.sync()

    stick = os.open(device, os.O_RDWR)
    try:
        write_at(stick, offset, data)
        return read_at(stick, offset, len(data)) == data
    finally:
        os.close(stick)


def main():
    if len(sys.argv) not in (3, 5):
        print(__doc__.strip().splitlines()[-1])
        return 2
    try:
        held = update(sys.argv[1], sys.argv[2], sys.argv[3:] or None)
        os.sync()
    except (Refused, OSError) as e:
        print("stickupdate: %s; %s" % (e, "run it again before starting from this stick"
                                       if isinstance(e, OSError) else "nothing written"))
        return 1 if isinstance(e, OSError) else 2
    print("stickupdate: %s" % ("the new Kosmos is on the stick, every sector read back; /Home keeps its files"
                               if held else "what was read back differs from what was written"))
    return 0 if held else 1


if __name__ == "__main__":
    sys.exit(main())

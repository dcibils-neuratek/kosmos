#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Puts a newer Kosmos on a stick and leaves its /Home as it is.

Writes the image's start-up partition over the stick's, with the stick's own
/Home named in its start words, and reads it back. It refuses a stick whose
partitions are not laid out as the image's are, before writing anything.

Exit 0 when the stick holds the new Kosmos, 1 when what was read back
differs, 2 when nothing was written.

Usage: stickupdate.py IMAGE DEVICE
"""

import os
import struct
import sys
import uuid

from mkusb_image import ESP_TYPE_GUID, KOSMOS_TYPE_GUID, SECTOR, guid_bytes

CHUNK = 4 * 1024 * 1024
WORD = b"opt/kosmos/home="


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


def update(image, device):
    """True when the stick holds the new start-up partition."""
    source = os.open(image, os.O_RDONLY)
    stick = os.open(device, os.O_RDWR)
    try:
        start, home, new_name = partitions(source, "the image")
        old_start, old_home, own_name = partitions(stick, "the stick")
        if start != old_start or home[0] != old_home[0]:
            raise Refused("the stick's partitions are not where the image's are")

        offset = start[0] * SECTOR
        data = read_at(source, offset, (start[1] - start[0] + 1) * SECTOR)
        if data.count(WORD + new_name) != 1:
            raise Refused("the image does not name its /Home once in its start words")
        data = data.replace(WORD + new_name, WORD + own_name)

        write_at(stick, offset, data)
        return read_at(stick, offset, len(data)) == data
    finally:
        os.close(source)
        os.close(stick)


def main():
    if len(sys.argv) != 3:
        print(__doc__.strip().splitlines()[-1])
        return 2
    try:
        held = update(sys.argv[1], sys.argv[2])
    except (Refused, OSError) as e:
        print("stickupdate: %s; %s" % (e, "run it again before starting from this stick"
                                       if isinstance(e, OSError) else "nothing written"))
        return 1 if isinstance(e, OSError) else 2
    print("stickupdate: %s" % ("the new Kosmos is on the stick, every sector read back; /Home was not touched"
                               if held else "what was read back differs from what was written"))
    return 0 if held else 1


if __name__ == "__main__":
    sys.exit(main())

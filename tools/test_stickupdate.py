#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Holds `stickupdate.py`: the start-up partition is replaced, the stick's own
/Home is named and unchanged, and a stick laid out otherwise is refused."""

import os
import sys

import scratch
from mkusb_image import SECTOR, write_gpt
from stickupdate import Refused, update

OLD = "11111111-2222-4333-8444-555555555555"
NEW = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
failed = 0


def check(ok, what):
    global failed
    failed += not ok
    print("  %s  %s" % ("PASS" if ok else "FAIL", what))


def make(folder, name, guid, fill, start_sectors=64):
    """A small stick image: its start words, a file's bytes and its /Home."""
    esp, home, out = (os.path.join(folder, name + end) for end in (".esp", ".home", ".img"))
    words = b"opt/kosmos/boot=wm opt/kosmos/home=" + guid.encode()
    with open(esp, "wb") as f:
        f.write(words.ljust(SECTOR, b" ") + fill * ((start_sectors - 1) * SECTOR))
    with open(home, "wb") as f:
        f.write((b"home of " + name.encode()).ljust(SECTOR, b".") * 32)
    write_gpt(out, esp, start_sectors * SECTOR, home, guid)
    return out


def read(path):
    with open(path, "rb") as f:
        return f.read()


def refused(image, stick, what):
    before = read(stick)
    try:
        update(image, stick)
        check(False, what)
    except Refused:
        check(read(stick) == before, what)


def main():
    folder = scratch.directory("stickupdate")
    image = make(folder, "new", NEW, b"N")
    stick = make(folder, "old", OLD, b"O")
    before = read(stick)
    check(update(image, stick), "a stick is updated and reads back the same")
    after = read(stick)
    start, end = 34 * SECTOR, (34 + 64) * SECTOR
    check(after[:start] == before[:start] and after[end:] == before[end:],
          "the partition table and /Home are as they were")
    check(OLD.encode() in after[start:end] and NEW.encode() not in after,
          "its start words name the stick's own /Home")
    check(after[start + SECTOR:end] == read(image)[start + SECTOR:end],
          "the rest of the start-up partition is the image's")

    refused(image, make(folder, "wide", OLD, b"O", 128),
            "another layout is refused, and nothing written")
    blank = os.path.join(folder, "blank.img")
    with open(blank, "wb") as f:
        f.write(bytes(256 * SECTOR))
    refused(image, blank, "a drive that is no Kosmos stick is refused")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

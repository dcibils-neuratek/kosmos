#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Old development sticks taken out of build/, the newest and the stables kept.

Usage: tidy.py [--dry] [BUILD_DIR]

Every `make x86-usb-image` leaves three things beside each other in
build/<arch>/: the stick (`kosmos-usb-<version>-development.img`), the
pieces it was put together from (`.img.parts`) and its symbols
(`.symbols`, a gigabyte or more once the build has rewritten what they
were cloned from). Nothing ever took the old ones away, and on 6 December
2026 they were 3.7 GB of a 47 GB build/ (Diego: "almost 50gb for kosmos
only").

So this keeps, in each architecture's directory, every `-stable` stick
and everything of the newest development one, and deletes the rest of
the development sticks' three things. Versions are compared as numbers,
so 0.12.30 comes before 0.12.281.
`make x86-usb-image` runs it after each stick; `make tidy` runs it alone.
"""

import os
import re
import shutil
import sys

STICK = re.compile(r"^kosmos-usb-(\d+)\.(\d+)\.(\d+)-development(\.img|\.img\.parts|\.symbols)$")


def size(path):
    if os.path.isfile(path):
        return os.path.getsize(path)
    total = 0
    for top, _, files in os.walk(path):
        for f in files:
            try:
                total += os.path.getsize(os.path.join(top, f))
            except OSError:
                pass
    return total


def tidy(directory, dry):
    found = {}
    for name in os.listdir(directory):
        m = STICK.match(name)
        if m:
            found.setdefault(tuple(int(x) for x in m.group(1, 2, 3)), []).append(name)
    if len(found) < 2:
        return 0
    newest = max(found)
    freed = 0
    for version in sorted(found):
        if version == newest:
            continue
        for name in sorted(found[version]):
            path = os.path.join(directory, name)
            bytes_ = size(path)
            freed += bytes_
            print("tidy: %s %s (%.0f MB)" % ("would delete" if dry else "deleting", path, bytes_ / 1e6))
            if not dry:
                if os.path.isdir(path):
                    shutil.rmtree(path)
                else:
                    os.remove(path)
    print("tidy: kept %s's development stick in %s" % (".".join(map(str, newest)), directory))
    return freed


def main():
    args = [a for a in sys.argv[1:] if a != "--dry"]
    dry = "--dry" in sys.argv[1:]
    build = args[0] if args else "build"
    freed = 0
    for arch in ("x86_64", "aarch64"):
        d = os.path.join(build, arch)
        if os.path.isdir(d):
            freed += tidy(d, dry)
    print("tidy: %.1f GB %s" % (freed / 1e9, "would be freed" if dry else "freed"))


if __name__ == "__main__":
    main()

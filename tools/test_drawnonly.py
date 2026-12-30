#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The desktop's own pictures are drawings (`docs/roadmap.md`, SV5).

    python3 tools/test_drawnonly.py TABLE_C      as the build does, for each
    python3 tools/test_drawnonly.py --self       what it refuses and allows

TABLE_C is a file `tools/assets2c.py` wrote, whose names are at its end. No
bitmap in the image may belong to the desktop: only the test pictures, and
the pictures in the book and the tutorials, which are what a page shows.
"""

import os
import re
import sys

CONTENT = ("test-", "tutorial/")
BITMAP = (".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp")
TAIL = 1 << 20                      # bytes that hold every name


def bitmaps(names):
    """The bitmaps among them that are the desktop's own."""
    return [n for n in names if n.lower().endswith(BITMAP) and not n.startswith(CONTENT)]


def names_in(path):
    with open(path, "rb") as f:
        f.seek(max(0, os.path.getsize(path) - TAIL))
        return re.findall(r'^\s*\{ "([^"]+)", asset_', f.read().decode(errors="replace"), re.M)


def main():
    if sys.argv[1:] == ["--self"]:
        fine = ["icons/mail.svg", "test-pattern.png", "tutorial/book/a.jpg", "ca/roots.pem"]
        wrong = ["icons/64x64/mail.png", "line/search-15.png", "wallpaper/kosmos-orbit.jpg", "avatars/cat-64.png"]
        ok = bitmaps(fine + wrong) == wrong
        print("%s: the desktop's bitmaps told from a page's" % ("PASS" if ok else "FAIL"))
        return 0 if ok else 1

    names = names_in(sys.argv[1])
    found = bitmaps(names)

    for name in found:
        print("FAIL: %s is a bitmap, and the desktop's own pictures are drawings" % name)

    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())

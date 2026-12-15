#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Packs the zones `zic` wrote into one file for the image (`docs/timesync.md`
T5): `KZONES 1`, a line `NAME AT LENGTH` per zone, an empty line, then the
files, each once. A link, which zic writes as a second name for the same
file, shares its target's bytes.

Usage: tzpack.py ZONEINFO_DIR OUT
"""

import os
import sys


def main():
    root, out = sys.argv[1], sys.argv[2]
    names, blobs, at, data = [], {}, 0, []

    for folder, _, files in sorted(os.walk(root)):
        for f in sorted(files):
            path = os.path.join(folder, f)
            name = os.path.relpath(path, root)

            with open(path, "rb") as fh:
                body = fh.read()

            if body[:4] != b"TZif":
                continue

            if body not in blobs:
                blobs[body] = at
                data.append(body)
                at += len(body)

            names.append("%s %d %d\n" % (name, blobs[body], len(body)))

    with open(out, "wb") as fh:
        fh.write(b"KZONES 1\n" + "".join(names).encode() + b"\n" + b"".join(data))

    print("tzpack: %d zones in %d files, %d bytes" % (len(names), len(data),
                                                     os.path.getsize(out)))


main()

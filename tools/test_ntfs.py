#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""NTFS read on this Mac through the NTFS server's own seam (`docs/drives.md`,
*NTFS*).

`ntfsls` is `runtime/ports/ntfs-3g/kosmos_volume.c` - the half of the NTFS
server that reads a volume through `libntfs-3g` - over an image file
instead of the USB driver, reading in the same way. It
is held to the files `ntfsput` put on the stick `ntfsimage.py` makes, and
to macOS's own NTFS for the volume's free space.

Usage: test_ntfs.py NTFSLS
"""

import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import ntfsimage
import scratch

failures = 0
checks = 0


def check(ok, what):
    global failures, checks
    checks += 1
    if not ok:
        failures += 1
        print("FAIL: " + what)


def run(ntfsls, *args):
    out = subprocess.run([ntfsls] + [str(a) for a in args], capture_output=True)
    return out.returncode, out.stdout.decode("utf-8", "replace"), out.stderr.decode("utf-8", "replace")


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2

    ntfsls = sys.argv[1]

    if not ntfsimage.available():
        print("FAIL: no mkntfs or ntfsput in build/host - `make build/host/mkntfs build/host/ntfsput`")
        return 1

    work = scratch.directory("ntfs-test")
    stick = os.path.join(work, "stick.img")
    want_id = ntfsimage.build(stick)

    # The whole volume walked: the label, the size, every file's bytes.
    code, out, err = run(ntfsls, stick, ntfsimage.FIRST)
    check(code == 0, "ntfsls would not read the stick: %s%s" % (out, err))
    lines = out.splitlines()
    facts = dict(l.split(" ", 1) for l in lines if l.split(" ", 1)[0] in ("label", "bytes", "free", "reads"))

    check(facts.get("label") == ntfsimage.LABEL,
          "the label was %r, not %r - $Volume's name" % (facts.get("label"), ntfsimage.LABEL))
    check(int(facts.get("bytes", 0)) > 60 * 1024 * 1024,
          "the volume's size was %r, not about 64 MB" % facts.get("bytes"))

    files = {}
    dirs = set()

    for l in lines:
        if l.startswith("file "):
            _, path, size, h = l.rsplit(" ", 3) if l.count(" ") >= 3 else (None, None, None, None)
            path = l[len("file "):].rsplit(" ", 2)[0]
            size, h = l.rsplit(" ", 2)[1:]
            files[path] = (int(size), h)
        elif l.startswith("dir  "):
            dirs.add(l[len("dir  "):])

    for path, data in ntfsimage.FILES.items():
        got = files.get(path)
        check(got == (len(data), ntfsimage.fnv(data)),
              "%s did not read back: %r, wanted %d bytes hashing %s"
              % (path, got, len(data), ntfsimage.fnv(data)))

    check(set(files) == set(ntfsimage.FILES),
          "the walk found other files than were put there - NTFS's own ($MFT and the "
          "rest) or a DOS short name: %r" % sorted(set(files) ^ set(ntfsimage.FILES)))
    check(dirs == set(ntfsimage.DIRECTORIES),
          "the directories were %r, not %r" % (sorted(dirs), ntfsimage.DIRECTORIES))

    # The blocks kept: the MFT and the indexes walked in a few dozen
    # transfers, not one a cluster or an MFT record.
    check(int(facts.get("reads", "99999")) < 120,
          "reading the whole volume took %s transfers - the kept blocks are not "
          "being used" % facts.get("reads"))

    # Found as Windows finds a name: without regard to case.
    code, out, _ = run(ntfsls, stick, ntfsimage.FIRST, "--find", "ITALY/ROMA.TXT")
    check(out.splitlines()[0] == "file 5 %s" % ntfsimage.fnv(b"roma\n"),
          "ITALY/ROMA.TXT was not Italy/roma.txt: %r" % out)
    code, out, _ = run(ntfsls, stick, ntfsimage.FIRST, "--find", ntfsimage.UNICODE)
    check(out.splitlines()[0] == "file 8 %s" % ntfsimage.fnv(b"unicode\n"),
          "%s, a name NTFS keeps in UTF-16, was not found by its UTF-8: %r" % (ntfsimage.UNICODE, out))
    code, out, _ = run(ntfsls, stick, ntfsimage.FIRST, "--find", ntfsimage.SHORT)
    check(out.splitlines()[0] == "file 8 %s" % ntfsimage.fnv(b"holiday\n"),
          "%s, the short name Windows gave %s, did not reach it: %r"
          % (ntfsimage.SHORT, ntfsimage.LONG, out))
    code, out, _ = run(ntfsls, stick, ntfsimage.FIRST, "--find", "Italy/nope.txt")
    check(out.splitlines()[0] == "find no such path", "a name that is not there was %r" % out)
    code, out, _ = run(ntfsls, stick, ntfsimage.FIRST, "--find", "Italy")
    check(out.splitlines()[0] == "dir", "Italy was not a directory: %r" % out)

    # Pages, as `/Drives` asks for them: twelve at a time, `more` until the last.
    names = []
    skip = 0

    while True:
        code, out, _ = run(ntfsls, stick, ntfsimage.FIRST, "--page", "Many", skip, 12)
        page = out.splitlines()
        rows = [l.split(" ", 1)[1].strip() for l in page if l.startswith(("file", "dir"))]
        more = [l for l in page if l.startswith("more ")]
        names += rows
        skip += len(rows)
        if not more or more[0] != "more 1" or not rows:
            break

    check(names == ntfsimage.MANY,
          "Many's forty names, twelve a page, came back as %r" % names)
    code, out, _ = run(ntfsls, stick, ntfsimage.FIRST, "--page", "hello.txt", 0, 12)
    check(out.splitlines()[0] == "page not a directory", "a listing of a file was %r" % out)

    # BitLocker's partition is not a volume the library will open.
    code, out, _ = run(ntfsls, stick, ntfsimage.FIRST + (64 * 1024 * 1024) // 512)
    check(code != 0 and out.startswith("mount "), "BitLocker's partition mounted: %r" % out)

    # And macOS's own NTFS counts the same free space.
    part = os.path.join(work, "volume.img")
    ntfsimage.volume(part)
    code, out, _ = run(ntfsls, part, 0)
    ours = next((int(l.split()[1]) for l in out.splitlines() if l.startswith("free ")), None)
    theirs = ntfsimage.mac_free(part)

    if theirs is None:
        print("SKIP: macOS's NTFS, which this Mac could not be asked")
    else:
        check(ours == theirs, "free space was %r bytes; macOS counts %r" % (ours, theirs))

    check(want_id.startswith("ntfs:") and len(want_id) == 21, "the serial was %r" % want_id)

    if failures:
        print("FAIL: %d of %d NTFS checks" % (failures, checks))
        return 1

    print("PASS: %d checks on NTFS read through libntfs-3g, against ntfsput's files "
          "and macOS's NTFS" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

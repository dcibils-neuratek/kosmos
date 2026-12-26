#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""FAT16, FAT32 and exFAT volumes made, checked and read by the Mac's own tools.

`kind` is 16, 32, or 64 for exFAT.
"""

import os
import plistlib
import struct
import subprocess
import unicodedata


def fresh(path, kind, megabytes, cluster, label="TRAVEL"):
    """A volume with no partition table, made by the Mac."""
    with open(path, "wb") as f:
        f.truncate(megabytes << 20)
    dev = subprocess.run(["hdiutil", "attach", "-nomount", "-imagekey", "diskimage-class=CRawDiskImage",
                          path], check=True, capture_output=True, text=True, errors="replace").stdout.split()[0]
    try:
        if kind == 64:
            subprocess.run(["newfs_exfat", "-b", str(cluster * 512), "-v", label, dev],
                           check=True, capture_output=True)
        else:
            subprocess.run(["newfs_msdos", "-F", str(kind), "-c", str(cluster), "-v", label,
                            dev], check=True, capture_output=True)
    finally:
        subprocess.run(["hdiutil", "detach", dev], check=True, capture_output=True)


def name_of(kind):
    return "exFAT" if kind == 64 else "FAT%d" % kind


def fsck(image, kind):
    """What the Mac's own check says, and the table's copies compared."""
    if kind == 64:
        dev = subprocess.run(["hdiutil", "attach", "-nomount", "-imagekey",
                              "diskimage-class=CRawDiskImage", image], check=True,
                             capture_output=True, text=True, errors="replace").stdout.split()[0]
        out = subprocess.run(["fsck_exfat", "-n", dev], capture_output=True, text=True, errors="replace")
        subprocess.run(["hdiutil", "detach", dev], check=True, capture_output=True)
        return out.returncode, out.stdout + out.stderr
    out = subprocess.run(["fsck_msdos", "-n", image], capture_output=True, text=True, errors="replace")
    with open(image, "rb") as f:
        boot = f.read(512)
        each, _, reserved, fats = struct.unpack_from("<HBHB", boot, 11)
        size = (struct.unpack_from("<H", boot, 22)[0] or struct.unpack_from("<I", boot, 36)[0]) * each
        f.seek(reserved * each)
        copies = [f.read(size) for _ in range(fats)]
    if any(c != copies[0] for c in copies):
        return 1, "the table's copies differ"
    return out.returncode, out.stdout + out.stderr


def tree(image, put=None, work="build"):
    """Every file's bytes and every folder, as the Mac reads them. With `put`, what it
    names is written by the Mac first."""
    info = plistlib.loads(subprocess.run(
        ["hdiutil", "attach"] + ([] if put else ["-readonly"]) + ["-nobrowse", "-plist", "-mountrandom", work,
         "-imagekey", "diskimage-class=CRawDiskImage", image],
        check=True, capture_output=True).stdout)
    at = [e for e in info["system-entities"] if e.get("mount-point")][0]
    found = {}
    try:
        for path, data in (put or {}).items():
            path = os.path.join(at["mount-point"], path)
            if data is None:
                os.mkdir(path)
            else:
                with open(path, "wb") as f:
                    f.write(data)
        for folder, folders, files in os.walk(at["mount-point"]):
            # The Mac lists ñ as n and a tilde: one character here.
            here = os.path.relpath(folder, at["mount-point"])
            for name in folders:
                found[os.path.normpath(os.path.join(here, name))] = None
            for name in files:
                path = os.path.normpath(os.path.join(here, name))
                try:
                    with open(os.path.join(folder, name), "rb") as f:
                        found[path] = f.read()
                except OSError as why:
                    found[path] = str(why)
    finally:
        subprocess.run(["hdiutil", "detach", at["dev-entry"]], check=True, capture_output=True)
    return {unicodedata.normalize("NFC", p): b for p, b in found.items()
            if not p.startswith((".fseventsd", ".Spotlight", ".Trashes"))
            and not os.path.basename(p).startswith("._")}

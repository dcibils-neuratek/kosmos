#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Partition Kit held to this Mac's own partition tools
(`docs/installer.md` I1).

`test_partition.c` builds its tables itself; this is somebody else's
reading of the same chapter of the UEFI specification, both ways:

- **macOS writes, the kit reads.** `diskutil partitionDisk` lays out a
  disk image the way a person's disk looks - an EFI system partition macOS
  adds by itself, a FAT32 and an exFAT volume, free space between and after
  - and the kit's reading, every partition's start, size, type and GUID, is
  held to `gpt -r show`'s and to `diskutil info`'s.
- **The kit writes, macOS reads.** Kosmos's two partitions are placed in
  that disk's largest free space, and Kosmos's layout is written over a
  whole fresh disk and over that one; each image is attached again and
  `diskutil list`, `diskutil info`, `gpt -r show` and `diskutil verifyDisk`
  must all read what the kit planned (a whole disk's ESP made FAT32 by
  `newfs_msdos` first, since `verifyDisk` checks it and the FAT writer is
  step I2). Beside the volumes macOS made, every
  byte of the image outside the table's own blocks is the same afterwards,
  LBA 0 included.
- **Control**: the same read with `PARTTEST_BROKEN=1`, which flips a bit
  of every header the kit is handed, must not agree with macOS.

No password: an image is attached by the user who made it.

    python3 tools/test_partition.py build/host/test_partition
"""
import hashlib
import os
import plistlib
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scratch                                              # noqa: E402

TOOL = sys.argv[1] if len(sys.argv) > 1 else "build/host/test_partition"
BLOCK = 512
ESP = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
KOSMOS = "8A9DC8A8-83CF-4F7F-962B-43157A68F14A"
BASIC = "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
MIB = (1 << 20) // BLOCK

failed = []
checks = 0


def check(ok, what):
    global checks
    checks += 1
    if not ok:
        failed.append(what)


def run(*args, env=None, check_rc=True):
    r = subprocess.run(args, capture_output=True, text=True, env=env)
    if check_rc and r.returncode != 0:
        sys.exit("test_partition.py: %s failed:\n%s%s"
                 % (" ".join(args), r.stdout, r.stderr))
    return r


def kit(mode, image, env=None):
    """What the kit says, as {'result', 'sound', 'parts': [...]}."""
    out = run(TOOL, mode, image, env=env).stdout
    table = {"parts": [], "text": out}
    for line in out.splitlines():
        word = line.split(" ")
        if word[0] == "result":
            table["result"] = int(word[1])
        elif word[0] == "sound":
            table["sound"] = word[1] == "1"
        elif word[0] == "mbr":
            table["mbr"] = int(word[1])
        elif word[0] == "part":
            table["parts"].append({
                "index": int(word[1]), "first": int(word[2]), "last": int(word[3]),
                "type": word[4], "guid": word[5], "name": " ".join(word[6:])})
    return table


class Attached:
    """An image attached as a disk, unmounted, detached on the way out."""

    def __init__(self, image):
        self.image = image

    def __enter__(self):
        out = run("hdiutil", "attach", "-imagekey", "diskimage-class=CRawDiskImage",
                  "-nomount", self.image).stdout
        self.dev = out.split()[0]
        return self

    def __exit__(self, *_):
        run("diskutil", "unmountDisk", "force", self.dev, check_rc=False)
        run("hdiutil", "detach", "-force", self.dev, check_rc=False)

    def gpt(self):
        """`gpt -r show`'s partitions as (index, start, size, type), and
        whether it complained."""
        r = run("gpt", "-r", "show", self.dev)
        rows = []
        for line in r.stdout.splitlines():
            m = re.match(r"\s*(\d+)\s+(\d+)\s+(\d+)\s+GPT part - ([0-9A-F-]+)", line)
            if m:
                rows.append((int(m.group(3)), int(m.group(1)), int(m.group(2)),
                             m.group(4)))
        return sorted(rows), r.stderr.strip()

    def diskutil(self):
        """`diskutil info` of each partition: (index, start, size, guid,
        content)."""
        listing = plistlib.loads(run("diskutil", "list", "-plist", self.dev,
                                     ).stdout.encode())
        rows = []
        for disk in listing.get("AllDisksAndPartitions", []):
            for part in disk.get("Partitions", []):
                ident = part["DeviceIdentifier"]
                info = plistlib.loads(run("diskutil", "info", "-plist",
                                          ident).stdout.encode())
                rows.append((int(ident.rsplit("s", 1)[1]),
                             info["PartitionMapPartitionOffset"] // BLOCK,
                             info["Size"] // BLOCK, info.get("DiskUUID", ""),
                             info.get("Content", "")))
        return sorted(rows)

    def format_esp(self, index):
        """The new ESP made FAT32 by macOS's `newfs_msdos`, standing in for
        the FAT writer (I2): `verifyDisk` checks the first ESP's file system
        as well as the map, and an unformatted one fails it."""
        run("newfs_msdos", "-F", "32", "-v", "EFI", "%ss%d" % (self.dev, index))
        run("diskutil", "unmountDisk", "force", self.dev, check_rc=False)

    def verify(self):
        r = run("diskutil", "verifyDisk", self.dev, check_rc=False)
        return "appears to be OK" in r.stdout


def as_gpt(parts):
    return sorted((p["index"], p["first"], p["last"] - p["first"] + 1, p["type"])
                  for p in parts)


def outside_table(image, table_blocks, last_array):
    """SHA-256 of every byte but the table's: LBA 0, and the blocks from the
    end of the primary array to the start of the backup's."""
    h = hashlib.sha256()
    with open(image, "rb") as f:
        h.update(f.read(BLOCK))
        f.seek(table_blocks * BLOCK)
        left = (last_array - table_blocks) * BLOCK
        while left:
            chunk = f.read(min(left, 8 << 20))
            h.update(chunk)
            left -= len(chunk)
    return h.hexdigest()


def macos_disk():
    """A 3 GB image as diskutil lays it out: its own EFI partition, FAT32,
    free space, exFAT, and free space to the end - with bytes of macOS's
    in each volume."""
    image = scratch.disk("macos.img", 3 << 30)
    with Attached(image) as d:
        run("diskutil", "partitionDisk", d.dev, "GPT", "MS-DOS FAT32", "WIN", "1G",
            "Free Space", "gap", "300M", "ExFAT", "DATA", "500M",
            "Free Space", "rest", "R")
        for volume in ("WIN", "DATA"):
            mount = "/Volumes/" + volume
            if os.path.isdir(mount):
                with open(os.path.join(mount, "kept.bin"), "wb") as f:
                    f.write(os.urandom(256 << 10))
    return image


def main():
    image = macos_disk()

    # ---- macOS writes, the kit reads ----

    mine = kit("read", image)
    check(mine.get("result") == 0 and mine.get("sound") and mine.get("mbr") == 3,
          "the table diskutil made reads sound, behind a protective MBR:\n"
          + mine["text"])
    with Attached(image) as d:
        rows, complaint = d.gpt()
        info = d.diskutil()
    check(as_gpt(mine["parts"]) == rows and len(rows) == 3,
          "the kit's partitions are gpt's: %s against %s"
          % (as_gpt(mine["parts"]), rows))
    check([(p["index"], p["first"], p["last"] - p["first"] + 1, p["guid"])
           for p in mine["parts"]] == [r[:4] for r in info],
          "the kit's starts, sizes and GUIDs are diskutil's: %s" % info)
    check(mine["parts"][0]["type"] == ESP and mine["parts"][1]["type"] == BASIC,
          "macOS's EFI partition and FAT32 volume carry their types")

    # The control.
    env = dict(os.environ, PARTTEST_BROKEN="1")
    bad = kit("read", image, env=env)
    check(not (bad.get("result") == 0 and bad.get("sound")
               and as_gpt(bad["parts"]) == rows),
          "control: headers with a bit flipped still read as macOS's table")

    # ---- the kit writes beside macOS's volumes, macOS reads ----

    before = outside_table(image, 34, (3 << 30) // BLOCK - 33)
    placed = kit("beside", image)
    new = [p for p in placed["parts"] if p["index"] > 3]
    check(len(placed["parts"]) == 5 and len(new) == 2,
          "Kosmos's two partitions are placed beside three:\n" + placed["text"])
    check(outside_table(image, 34, (3 << 30) // BLOCK - 33) == before,
          "every byte outside the table's own blocks is unchanged, LBA 0 and "
          "macOS's volumes included")

    back = kit("read", image)
    check(back.get("sound") and back["parts"][:3] == mine["parts"],
          "the table reads back sound, its first three partitions as they were")
    check(new and new[0]["type"] == ESP and new[1]["type"] == KOSMOS
          and new[0]["first"] % MIB == 0 and new[1]["first"] % MIB == 0
          and new[0]["last"] - new[0]["first"] + 1 == 512 * MIB
          and new[0]["name"] == "KOSMOS BOOT" and new[1]["name"] == "KOSMOS HOME",
          "KOSMOS BOOT, 512 MB, then KOSMOS HOME, each on a megabyte")

    with Attached(image) as d:
        rows, complaint = d.gpt()
        info = d.diskutil()
        ok = d.verify()
    check(rows == as_gpt(back["parts"]) and complaint == "",
          "gpt reads the five partitions the kit wrote, and says nothing else: "
          "%s %s" % (rows, complaint))
    check([r[:4] for r in info] == [(p["index"], p["first"], p["last"] - p["first"] + 1,
                                     p["guid"]) for p in back["parts"]]
          and info[3][4] == "EFI" and info[4][4] == KOSMOS,
          "diskutil reads them too, an EFI partition and Kosmos's type: %s" % info)
    check(ok, "diskutil verifyDisk finds the partition map beside macOS's OK")

    # ---- a whole disk, fresh and erased ----

    # 3 GB: `verifyDisk` calls 2 GB too small for a disk it may make
    # bootable, whatever is on it.
    for name, target in (("fresh", scratch.disk("fresh.img", 3 << 30)),
                         ("erased", image)):
        planned = kit("whole", target)
        back = kit("read", target)
        with Attached(target) as d:
            rows, complaint = d.gpt()
            info = d.diskutil()
            d.format_esp(1)
            ok = d.verify()
        check(back.get("sound") and back["parts"] == planned["parts"]
              and len(back["parts"]) == 2 and back.get("mbr") == 3,
              "a %s whole disk reads back as planned:\n%s" % (name, back["text"]))
        check(rows == as_gpt(planned["parts"]) and complaint == "",
              "gpt reads the %s disk's two partitions: %s" % (name, rows))
        check(len(info) == 2 and info[0][1] == MIB and info[0][4] == "EFI"
              and info[1][4] == KOSMOS and info[1][3] == planned["parts"][1]["guid"],
              "diskutil reads the %s disk's EFI partition and Kosmos's: %s"
              % (name, info))
        check(ok, "diskutil verifyDisk finds the %s disk's map OK" % name)

    if failed:
        for what in failed:
            print("  FAIL:", what)
        print("FAIL: %d of %d checks on the Partition Kit against macOS"
              % (len(failed), checks))
        sys.exit(1)

    print("PASS: %d checks on the Partition Kit against macOS's own diskutil, "
          "gpt and hdiutil (a table macOS made read, Kosmos's partitions "
          "written beside its volumes and over whole disks and read back by "
          "macOS, every byte outside the table kept, and the control)." % checks)


if __name__ == "__main__":
    main()

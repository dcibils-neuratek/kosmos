#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""**An NTFS stick, read at `/Drives`** (`docs/drives.md`, *NTFS*).

The stick `tools/ntfsimage.py` makes - an NTFS volume `libntfs-3g` made and
filled on this Mac, and a BitLocker partition beside it - attached over
xHCI to a machine whose `/Home` carries the NTFS server's image in
`/Home/System/NTFS`, as the install puts it (`installed.ntfs_pairs`). The
drive server finds the volume, the NTFS server reads it, and a program asks
`/Drives` what is there. What each check is for:

  - **the name is `TRAVEL`**, which NTFS keeps in `$Volume`'s name, a file
    of its own - nothing in the boot sector says it;
  - **its filesystem is NTFS**, its **free space** is what macOS's own NTFS
    counts, exactly, and its **id** is the 64-bit serial at 0x48;
  - **the top of the volume holds its nine names, and only those** - not
    `$MFT` and the rest, not `HOLIDA~1.TXT`, the short name Windows keeps
    beside `Holiday photos.txt` - and as the volume spells them, not
    lowered;
  - **ITALY/ROMA.TXT is Italy/roma.txt**, as Windows finds a name, and
    HOLIDA~1.TXT reaches the file it names;
  - **the 4 MB film**, read whole and into a region, every byte; **spread.bin**
    in two runs; **sparse.bin**, whose hole reads as zeros; and a name that
    is not ASCII, read by the name the listing gave;
  - **Many**, forty names, which `/Drives` reads from the NTFS server twelve
    at a time;
  - **BitLocker's partition is listed and not opened**: `Untitled`, its
    filesystem BitLocker, not readable.

**And on a SATA disk** (`docs/drives.md`, *Internal disks*): a second boot
with the same bytes behind q35's AHCI rather than on xHCI, the way the
M700's Windows sits on its own disk - TRAVEL listed on the SATA driver's
unit with DRIVES_UNIT_DISK's bit, the film read through `/Devices/disks`,
BitLocker listed and refused, and the Drives window's model putting both on
the SATA drive.

**Control**: a third boot whose `/Home` has no NTFS server. The volume is
still there, listed as NTFS and not readable, and nothing died - the drive
server never calls a server that is not there.

Usage: run_ntfs.py IMAGE APPS
"""

import hashlib
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import ntfsimage                                            # noqa: E402
import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")

# Written to /Temporary and run, as `usb_exfat` does: a line typed at the
# prompt is cut at about a kilobyte. "ntfs" .. ":" so the echo of the
# program being written is not taken for its answer.
SAY = 'local function say(what, rest) print("ntfs" .. ": " .. what .. " " .. tostring(rest)) end '
FINDS = SAY + (
    'say("volumes", table.concat(fs.list("/Drives") or {}, ",")) '
    'say("top", table.concat(fs.list("/Drives/TRAVEL") or {}, "|")) '
    'say("hello", fs.read("/Drives/TRAVEL/hello.txt")) '
    'say("roma", fs.read("/Drives/TRAVEL/ITALY/ROMA.TXT")) '
    'say("duomo", fs.read("/Drives/TRAVEL/Italy/Firenze/duomo.txt")) '
    'say("short", fs.read("/Drives/TRAVEL/HOLIDA~1.TXT")) '
    'say("nope", fs.read("/Drives/TRAVEL/nope.txt"))'
)
KINDS = SAY + (
    'local it = fs.getattr("/Drives/TRAVEL/Italy") '
    'local fi = fs.getattr("/Drives/TRAVEL/film.bin") '
    'say("kinds", tostring(it and it.kind) .. " " .. tostring(fi and fi.kind) .. " " .. tostring(fi and fi.size)) '
    'say("many", #(fs.list("/Drives/TRAVEL/Many") or {})) '
    'for _, n in ipairs(fs.list("/Drives/TRAVEL") or {}) do if n:find("[\\128-\\255]") then '
    'say("unicode", n .. "|" .. tostring(fs.read("/Drives/TRAVEL/" .. n))) end end'
)
# Every volume, and BitLocker's not opened: the one program the control runs.
LISTING = SAY + (
    'for _, v in ipairs(fs.volumes("/Drives") or {}) do '
    'say("volume", v.name .. "|" .. tostring(v.filesystem) .. "|" .. tostring(v.readable) .. "|" '
    '.. tostring(v.free) .. "|" .. tostring(v.free_exact) .. "|" .. tostring(v.id) .. "|" '
    '.. tostring(v.unit)) end '
    'say("locked", fs.list("/Drives/Untitled")) '
    'say("listed", "done")'
)
SUMS = SAY + (
    'local crypto = use("/Kosmos/Kits/crypto") '
    'local function sum(s) return s and (#s .. " " .. crypto.sha256(s)) or "none" end '
    'local whole = fs.read("/Drives/TRAVEL/film.bin") '
    'local region = sys.memory(1024) '
    'local n = fs.read_into("/Drives/TRAVEL/film.bin", region, 0, 4194304) '
    'local back = n and sys.region_read(region, 0, n) '
    'say("film", sum(whole) .. " " .. sum(back)) '
    'say("spread", sum(fs.read("/Drives/TRAVEL/spread.bin"))) '
    'say("sparse", sum(fs.read("/Drives/TRAVEL/sparse.bin"))) '
    'say("summed", "done")'
)


# The Drives window's model, asked which volumes are on the SATA drive.
SATA = SAY + (
    'local dl = use("/Kosmos/Libraries/drivelist.lua") '
    'for _, d in ipairs(dl.drives()) do if d.sata then local n = {} '
    'for _, v in ipairs(d.volumes) do n[#n + 1] = v.name end '
    'say("sata", d.name .. "|" .. table.concat(n, ",")) end end '
    'say("drivelist", "done")'
)


def make_disk(image, apps, disk, with_server):
    """The suite's /Home: the NTFS server's folder, or nothing. False, said,
    when `make apps` has not linked the image."""
    import installed

    arch = "x86_64" if "x86_64" in image else "aarch64"
    pairs = installed.ntfs_pairs(arch, apps) if with_server else []

    if with_server and not any(p.endswith("/ntfs.elf") for p in pairs):
        print("FAIL: no ntfs.elf in %s - `make apps` builds it" % apps)
        return False

    size = sum(os.path.getsize(p.split(":", 1)[0]) for p in pairs) // (1024 * 1024)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, str(size + 32)] + pairs,
                   check=True, capture_output=True, cwd=ROOT)
    return True


def boot(image, disk, stick, programs, last, ready, sata=False):
    """Boots with the disk as /Home and the stick on xHCI - or, with `sata`,
    the same bytes as a SATA disk behind q35's AHCI, the computer's own
    disk (`docs/drives.md`, *Internal disks*) - runs `programs`, and returns
    everything printed after the first was typed."""
    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                                  # noqa: E402

    # Each boot's devices on the board's own arguments, not on the last
    # boot's as well: two controllers called usb0 is a QEMU that will not start.
    if not hasattr(R, "ntfs_base"):
        R.ntfs_base = (list(R.X86_ARGS), list(R.QEMU_ARGS))
    R.X86_ARGS, R.QEMU_ARGS = list(R.ntfs_base[0]), list(R.ntfs_base[1])
    if sata:
        R.extra_args(image, ["-fw_cfg", "name=opt/kosmos/doortest,string=all",
                             "-device", "qemu-xhci,id=usb0",
                             "-drive", "file=%s,format=raw,if=none,id=sata" % stick,
                             "-device", "ide-hd,drive=sata,bus=ide.0"])
    else:
        R.extra_args(image, ["-fw_cfg", "name=opt/kosmos/doortest,string=all",
                             "-device", "qemu-xhci,id=usb0",
                             "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
                             "-device", "usb-storage,bus=usb0.0,drive=stick"])
    guest = R.Guest(image, 180)

    try:
        guest.wait_for("kosmos>", "a shell prompt")
        guest.wait_for("watching for devices", "the USB driver taking its controllers")
        guest.wait_for(ready, "the drive server to be ready")
        since = len(guest.seen)

        for name, text in programs:
            guest.type("fs.write('/Temporary/%s.lua', %r)" % (name, text))
            guest.type("/Temporary/%s.lua" % name)

        guest.wait_for(last, "the programs' last line", since)
        guest.wait_for("kosmos>", "the prompt after them", guest.seen.find(last, since))
        return guest.seen[since:]
    except R.Failure as e:
        print("FAIL: %s" % e)
        return None
    finally:
        guest.close()


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2

    image, apps = sys.argv[1], sys.argv[2]

    if not ntfsimage.available():
        print("FAIL: no mkntfs or ntfsput in build/host - "
              "`make build/host/mkntfs build/host/ntfsput`")
        return 1

    work = scratch.directory("ntfs")
    stick = os.path.join(work, "stick.img")
    want_id = ntfsimage.build(stick)
    want_free = ntfsimage.mac_free(volume_of(stick, work))
    checks, fails = 0, []

    def check(ok, complaint):
        nonlocal checks
        if ok:
            checks += 1
        else:
            fails.append(complaint)

    disk = os.path.join(work, "disk.img")

    if not make_disk(image, apps, disk, True):
        return 1

    out = boot(image, disk, stick, [("f", FINDS), ("k", KINDS), ("s", SUMS), ("l", LISTING)],
               "ntfs: listed done", "the NTFS server reads NTFS volumes")

    if out is None:
        return 1

    lines = [l.strip() for l in out.splitlines() if "ntfs:" in l or "drives:" in l]
    shown = "\n    ".join(lines) or "(the drive server said nothing)"

    def said(what):
        line = next((l for l in lines if l.startswith("ntfs: %s " % what)), None)
        return None if line is None else line[len("ntfs: %s " % what):]

    def sha(data):
        return "%d %s" % (len(data), hashlib.sha256(data).hexdigest())

    volumes = (said("volumes") or "").split(",")
    check("TRAVEL" in volumes,
          "/Drives did not list the stick under TRAVEL, the name in $Volume:\n    " + shown)

    found = {}
    for l in lines:
        if l.startswith("ntfs: volume "):
            f = l[len("ntfs: volume "):].split("|")
            found[f[0]] = f

    travel = found.get("TRAVEL")
    check(travel is not None and travel[1:3] == ["NTFS", "true"],
          "TRAVEL was not a readable NTFS volume: %r" % (travel,))
    if want_free is None:
        print("SKIP: macOS's count of the free space, which this Mac could not be asked")
        check(travel is not None and travel[4] == "true",
              "TRAVEL's free space was not exact: %r" % (travel,))
    else:
        check(travel is not None and travel[3:5] == [str(want_free), "true"],
              "TRAVEL's free space was not the %d bytes macOS counts, exactly: %r"
              % (want_free, travel))
    check(travel is not None and travel[5].lower() == want_id.lower(),
          "TRAVEL's id was not its serial %s: %r" % (want_id, travel))

    locked = found.get("Untitled")
    check(locked is not None and locked[1:3] == ["BitLocker", "false"],
          "BitLocker's partition was not listed as BitLocker and unreadable: %r" % (locked,))
    check(said("locked") == "nil", "BitLocker's partition was opened: %r" % said("locked"))

    want_top = sorted(set(p.split("/")[0] for p in ntfsimage.FILES))
    top = sorted((said("top") or "").split("|"))
    check(top == want_top,
          "the top of TRAVEL was %r, not %r - NTFS's own files, a short name, or "
          "names lowered" % (top, want_top))

    check(said("hello") == ntfsimage.FILES["hello.txt"].decode().strip(),
          "hello.txt, kept in its MFT record, did not read back: %r" % said("hello"))
    check(said("roma") == "roma", "ITALY/ROMA.TXT did not find Italy/roma.txt: %r" % said("roma"))
    check(said("duomo") == "duomo", "Italy/Firenze/duomo.txt did not read: %r" % said("duomo"))
    check(said("short") == "holiday",
          "%s did not reach %s: %r" % (ntfsimage.SHORT, ntfsimage.LONG, said("short")))
    check(said("nope") == "nil", "a name not there read as %r" % said("nope"))
    check(said("kinds") == "directory file %d" % ntfsimage.FILM_BYTES,
          "Italy was not a directory and film.bin a file of 4 MB: %r" % said("kinds"))
    check(said("many") == "40", "Many held %r names, not forty" % said("many"))
    check(said("unicode") == "%s|unicode" % ntfsimage.UNICODE,
          "the name NTFS keeps in UTF-16 did not come back as %r and read: %r"
          % (ntfsimage.UNICODE, said("unicode")))

    film = sha(ntfsimage.FILM)
    check(said("film") == "%s %s" % (film, film),
          "the film did not read back whole and into a region: %r" % said("film"))
    check(said("spread") == sha(ntfsimage.FILES["spread.bin"]),
          "spread.bin, in two runs, did not read back: %r" % said("spread"))
    check(said("sparse") == sha(ntfsimage.FILES["sparse.bin"]),
          "sparse.bin did not read as its head, zeros and its tail: %r" % said("sparse"))
    check(" died: " not in out, "something died reading the NTFS stick:\n    " + shown)

    # **The same volume on the computer's own disk** (`docs/drives.md`,
    # *Internal disks*): the bytes as a SATA disk, as the M700's Windows is.
    # Listed with the SATA driver's unit and DRIVES_UNIT_DISK's bit, read
    # by the NTFS server through `/Devices/disks`, and shown on the SATA
    # drive by the Drives window's model.
    out = boot(image, disk, stick, [("l", LISTING), ("s", SUMS), ("d", SATA)],
               "ntfs: drivelist done", "the NTFS server reads NTFS volumes", sata=True)

    if out is None:
        return 1

    lines = [l.strip() for l in out.splitlines() if "ntfs:" in l or "drives:" in l]
    shown = "\n    ".join(lines) or "(the drive server said nothing)"
    found = {}
    for l in lines:
        if l.startswith("ntfs: volume "):
            f = l[len("ntfs: volume "):].split("|")
            found[f[0]] = f

    travel = found.get("TRAVEL")
    check(travel is not None and travel[1:3] == ["NTFS", "true"]
          and travel[6] == str(0x80000000),
          "TRAVEL on a SATA disk was not a readable NTFS volume on the SATA "
          "driver's unit 0: %r\n    %s" % (travel, shown))
    check(said("film") == "%s %s" % (film, film),
          "the film on a SATA disk did not read back whole and into a region: %r"
          % said("film"))
    locked = found.get("Untitled")
    check(locked is not None and locked[1:3] == ["BitLocker", "false"],
          "BitLocker's partition on a SATA disk was not listed and unreadable: %r" % (locked,))
    check(said("sata") == "QEMU HARDDISK|TRAVEL,Untitled",
          "the Drives window's model did not put TRAVEL and BitLocker on the SATA drive: %r"
          % said("sata"))
    check(" died: " not in out, "something died reading NTFS on a SATA disk:\n    " + shown)

    # The control: no NTFS server on /Home. The same file, made again:
    # `run_screenshot` reads KOSMOS_DISK once, when it is first imported.
    make_disk(image, apps, disk, False)
    out = boot(image, disk, stick, [("l", LISTING)], "ntfs: listed done", "drives: serving /Drives")

    if out is None:
        return 1

    lines = [l.strip() for l in out.splitlines() if "ntfs:" in l]
    alone = [l for l in lines if l.startswith("ntfs: volume ") and "|NTFS|" in l]
    check(len(alone) == 1 and alone[0].split("|")[2] == "false",
          "without the NTFS server the volume was not listed as NTFS and unreadable: %r"
          % alone)
    check(" died: " not in out, "something died with no NTFS server to ask")

    if fails:
        print("FAIL: %d of %d checks on an NTFS stick at /Drives:" % (len(fails), len(fails) + checks))
        for complaint in fails:
            print("  " + complaint)
        return 1

    print("PASS: %d checks on an NTFS stick at /Drives, read by the NTFS server, "
          "and listed without it" % checks)
    return 0


def volume_of(stick, work):
    """The NTFS partition alone, for macOS to count."""
    part = os.path.join(work, "volume.img")
    with open(stick, "rb") as f, open(part, "wb") as out:
        f.seek(ntfsimage.FIRST * 512)
        left = ntfsimage.VOLUME_MB * 1024 * 1024
        while left:
            piece = f.read(min(left, 1 << 20))
            out.write(piece)
            left -= len(piece)
    return part


if __name__ == "__main__":
    sys.exit(main())

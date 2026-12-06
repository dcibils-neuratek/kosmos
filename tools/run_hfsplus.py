#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""**A Mac's drive, read at `/Drives`** (`docs/hfsplus.md` H2).

A stick laid out as the M700's USB drive is - an MBR whose one partition is
type 0xAF, holding a journalled HFS+ volume - made and filled by this Mac's
own `hdiutil` and HFS+, and attached over xHCI. The drive server finds the
volume, `hfsplus_decode.c` walks it, and a program asks `/Drives` what is
there. What each check is for:

  - **the name is `Mac Drive`** - HFS+ keeps it as the root folder's name in
    the catalog - its filesystem is **HFS+, readable**, and its **free
    space** is the volume header's count, exact, within four blocks of
    `df`'s;
  - **the top holds its seven names, and only those** - not the journal's
    files or HFS+'s private folder, which macOS hides too;
  - **names as the Mac shows them**: `Música/Álbum`, stored decomposed,
    listed and found composed; found again as `MÚSICA/álbum/SONG.BIN`,
    because HFS+ folds case; an emoji, a surrogate pair in UTF-16; and
    `a:b.txt`, which HFS+ stores with a '/';
  - **the 3 MB film**, read whole and into a region, every byte, and
    **Frag/big.bin**, in more than eight pieces, so its last ones come from
    the extents overflow file (`hfsls pieces` says so on this Mac first);
  - **Many**, forty names, which `/Drives` hands over twelve at a time;
  - **a name that is not there** reads as nothing, and nothing died.

**Control**: the same programs against a stick of the same layout whose
partition holds zeros. The volume is not HFS+, nothing is readable, and the
programs say so - so the checks above are the reader's, not a cache's.

Usage: run_hfsplus.py IMAGE APPS
"""

import hashlib
import os
import random
import shutil
import struct
import subprocess
import sys
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")
HFSLS = os.path.join(ROOT, "build", "host", "hfsls")
NAME = "Mac Drive"
TOP = "/Drives/" + NAME

# Written to /Temporary and run: a line typed at the prompt is cut at about
# a kilobyte. "hfs" .. ":" so the echo of the program is not its answer.
SAY = 'local function say(what, rest) print("hfs" .. ": " .. what .. " " .. tostring(rest)) end '
FINDS = SAY + (
    'say("volumes", table.concat(fs.list("/Drives") or {}, ",")) '
    'say("top", table.concat(fs.list("' + TOP + '") or {}, "|")) '
    'say("hello", fs.read("' + TOP + '/Readme.txt")) '
    'say("music", table.concat(fs.list("' + TOP + '/M\\195\\186sica") or {}, "|")) '
    'say("notes", table.concat(fs.list("' + TOP + '/Notes") or {}, "|")) '
    'say("colon", fs.read("' + TOP + '/Notes/a:b.txt")) '
    'say("nope", fs.read("' + TOP + '/nope.txt")) '
    'say("many", #(fs.list("' + TOP + '/Many") or {})) '
    'say("found", "done")'
)
SUMS = SAY + (
    'local crypto = use("/Kosmos/Kits/crypto") '
    'local function sum(s) return s and (#s .. " " .. crypto.sha256(s)) or "none" end '
    'local whole = fs.read("' + TOP + '/film.bin") '
    'local region = sys.memory(1024) '
    'local n = fs.read_into("' + TOP + '/film.bin", region, 0, 4194304) '
    'local back = n and sys.region_read(region, 0, n) '
    'say("film", sum(whole) .. " " .. sum(back)) '
    'say("big", sum(fs.read("' + TOP + '/Frag/big.bin"))) '
    'say("song", sum(fs.read("' + TOP + '/M\\195\\186sica/\\195\\129lbum/song.bin"))) '
    'say("folded", sum(fs.read("' + TOP + '/M\\195\\154SICA/\\195\\161lbum/SONG.BIN"))) '
    'for _, n in ipairs(fs.list("' + TOP + '/Photos") or {}) do '
    'say("photo", n .. "|" .. sum(fs.read("' + TOP + '/Photos/" .. n))) end '
    'say("summed", "done")'
)
LISTING = SAY + (
    'for _, v in ipairs(fs.volumes("/Drives") or {}) do '
    'say("volume", v.name .. "|" .. tostring(v.filesystem) .. "|" .. tostring(v.readable) .. "|" '
    '.. tostring(v.free) .. "|" .. tostring(v.free_exact)) end '
    'say("listed", "done")'
)

SONG = bytes((i * 7) & 255 for i in range(300000))
PHOTO = "2024 \U0001F305 sunrise.jpg"


def run(*args):
    return subprocess.run(args, capture_output=True, check=True)


def make_stick(work, zeros=False):
    """The stick: MBR, one partition of type 0xAF, HFS+J filled by macOS.
    Returns its path, the bytes written by name, df's free bytes, and the
    partition's first byte."""
    stick = os.path.join(work, "stick.dmg")
    mnt = os.path.join(work, "mnt")
    rng = random.Random(1904)
    tree = {}
    run("hdiutil", "create", "-quiet", "-size", "48m", "-fs", "HFS+J",
        "-volname", NAME, "-layout", "MBRSPUD", stick)
    run("hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", mnt, stick)
    try:
        def put(rel, data):
            full = os.path.join(mnt, rel)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "wb") as f:
                f.write(data)
            tree[unicodedata.normalize("NFC", rel)] = data

        put("Readme.txt", b"hello from a Mac\n")
        put("Música/Álbum/song.bin", SONG)
        put("Photos/" + PHOTO, rng.randbytes(12345))
        put("Notes/a:b.txt", b"colon\n")
        put("film.bin", rng.randbytes(3 * 1024 * 1024))
        for i in range(40):
            put("Many/name %02d.txt" % i, b"%d\n" % i)

        # The fragmented file, as test_hfsplus.py makes it: forty pads in
        # turns, the rest filled, every other pad deleted, one file into
        # the holes.
        os.makedirs(os.path.join(mnt, "Frag"))
        pads = [open(os.path.join(mnt, "Frag", "pad%02d" % i), "wb") for i in range(40)]
        for _ in range(16):
            for h in pads:
                h.write(rng.randbytes(4096))
                h.flush()
                os.fsync(h.fileno())
        for h in pads:
            h.close()
        with open(os.path.join(mnt, "Frag", "rest.bin"), "wb") as f:
            while True:
                try:
                    f.write(b"\xa5" * (256 * 1024))
                    f.flush()
                    os.fsync(f.fileno())
                except OSError:
                    break
        for i in range(0, 40, 2):
            os.remove(os.path.join(mnt, "Frag", "pad%02d" % i))
        big = rng.randbytes(16 * 64 * 1024)
        with open(os.path.join(mnt, "Frag", "big.bin"), "wb") as f:
            for k in range(0, len(big), 4096):
                f.write(big[k:k + 4096])
                f.flush()
                os.fsync(f.fileno())
        tree["Frag/big.bin"] = big
        os.sync()
        st = os.statvfs(mnt)
        free = st.f_bavail * st.f_frsize
    finally:
        run("hdiutil", "detach", "-quiet", mnt)

    with open(stick, "r+b") as f:
        mbr = f.read(512)
        kind = mbr[446 + 4]
        first = struct.unpack_from("<I", mbr, 446 + 8)[0] * 512
        sectors = struct.unpack_from("<I", mbr, 446 + 12)[0]
        if zeros:
            f.seek(first)
            f.write(b"\0" * (sectors * 512))
    return stick, tree, free, first, sectors, kind


def boot(image, disk, stick, programs, last):
    """Boots with `disk` as /Home and the stick on xHCI, runs `programs`,
    and returns everything printed after the first was typed."""
    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                                  # noqa: E402

    if not hasattr(R, "hfs_base"):
        R.hfs_base = (list(R.X86_ARGS), list(R.QEMU_ARGS))
    R.X86_ARGS, R.QEMU_ARGS = list(R.hfs_base[0]), list(R.hfs_base[1])
    R.extra_args(image, ["-device", "qemu-xhci,id=usb0",
                         "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
                         "-device", "usb-storage,bus=usb0.0,drive=stick"])
    guest = R.Guest(image, 180)

    try:
        guest.wait_for("kosmos>", "a shell prompt")
        guest.wait_for("watching for devices", "the USB driver taking its controllers")
        guest.wait_for("drives: serving /Drives", "the drive server")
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


def said_in(out):
    lines = [l.strip() for l in out.splitlines() if "hfs:" in l or "drives:" in l]

    def said(what):
        line = next((l for l in lines if l.startswith("hfs: %s " % what)), None)
        return None if line is None else line[len("hfs: %s " % what):]

    return lines, said


def sha(data):
    return "%d %s" % (len(data), hashlib.sha256(data).hexdigest())


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2

    image = sys.argv[1]

    if shutil.which("hdiutil") is None:
        print("FAIL: no hdiutil - the stick is made by this Mac's HFS+")
        return 1
    if not os.path.exists(HFSLS):
        print("FAIL: no %s - `make build/host/hfsls`" % HFSLS)
        return 1

    work = scratch.directory("hfsplus")
    checks, fails = 0, []

    def check(ok, complaint):
        nonlocal checks
        if ok:
            checks += 1
        else:
            fails.append(complaint)

    disk = os.path.join(work, "disk.img")
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "32"],
                   check=True, capture_output=True, cwd=ROOT)

    made = scratch.directory("hfsstick")
    stick, tree, df_free, first, sectors, kind = make_stick(made)

    # On this Mac first: the partition is 0xAF, and big.bin really is past
    # its eighth piece - or the guest's read of it proves less than it says.
    part = os.path.join(made, "part.img")
    with open(stick, "rb") as f, open(part, "wb") as out:
        f.seek(first)
        out.write(f.read(sectors * 512))
    check(kind == 0xAF, "hdiutil's partition is type %#x, not 0xAF as a Mac's drive" % kind)
    pieces = subprocess.run([HFSLS, part, "pieces", "Frag/big.bin"], capture_output=True)
    check(pieces.stdout.strip() == b"overflow",
          "Frag/big.bin is in %r pieces, so the extents overflow file is not read"
          % pieces.stdout.strip())
    facts = subprocess.run([HFSLS, part, "facts"], capture_output=True).stdout.decode()
    words = (facts.splitlines() or [""])[-1].split()
    facts = dict(zip(words[0::2], words[1::2]))
    header_free = int(facts.get("block", 0)) * int(facts.get("free", 0))
    block = int(facts.get("block", 4096))

    out = boot(image, disk, stick, [("f", FINDS), ("s", SUMS), ("l", LISTING)],
               "hfs: listed done")
    if out is None:
        return 1

    lines, said = said_in(out)
    shown = "\n    ".join(lines) or "(the drive server said nothing)"

    check(NAME in (said("volumes") or "").split(","),
          "/Drives did not list the stick as %r, its catalog's name:\n    %s" % (NAME, shown))
    volume = next((l[len("hfs: volume "):].split("|") for l in lines
                   if l.startswith("hfs: volume " + NAME + "|")), None)
    check(volume is not None and volume[1:3] == ["HFS+", "true"],
          "%s was not a readable HFS+ volume: %r" % (NAME, volume))
    check(volume is not None and volume[3:5] == [str(header_free), "true"],
          "%s's free space was not the header's %d bytes, exactly: %r"
          % (NAME, header_free, volume))
    check(abs(header_free - df_free) <= 4 * block,
          "the header says %d bytes free and df %d" % (header_free, df_free))

    want_top = sorted(set(p.split("/")[0] for p in tree))
    top = sorted((said("top") or "").split("|"))
    check(top == want_top,
          "the top of %s was %r, not %r - HFS+'s own files shown, or a name "
          "spelled differently" % (NAME, top, want_top))
    check(said("hello") == "hello from a Mac", "Readme.txt read as %r" % said("hello"))
    check(said("music") == "Álbum",
          "Música held %r, not Álbum composed, as a person types it" % said("music"))
    check(said("notes") == "a:b.txt", "Notes held %r, not a:b.txt" % said("notes"))
    check(said("colon") == "colon", "a:b.txt read as %r" % said("colon"))
    check(said("nope") == "nil", "a name not there read as %r" % said("nope"))
    check(said("many") == "40", "Many held %r names, not forty" % said("many"))

    film = sha(tree["film.bin"])
    check(said("film") == "%s %s" % (film, film),
          "film.bin did not read back whole and into a region: %r" % said("film"))
    check(said("big") == sha(tree["Frag/big.bin"]),
          "Frag/big.bin, past its eighth piece, did not read back: %r" % said("big"))
    check(said("song") == sha(SONG), "Música/Álbum/song.bin read as %r" % said("song"))
    check(said("folded") == sha(SONG),
          "MÚSICA/álbum/SONG.BIN did not find the song on a volume that folds case: %r"
          % said("folded"))
    photo = sha(tree["Photos/" + PHOTO])
    check(said("photo") == "%s|%s" % (PHOTO, photo),
          "the emoji's name or its bytes did not come back: %r" % said("photo"))
    check(" died: " not in out, "something died reading the Mac's drive:\n    " + shown)

    # **Control**: the same layout, the partition zeroed. Not HFS+, nothing read.
    shutil.rmtree(made, ignore_errors=True)
    made = scratch.directory("hfsstick")
    stick, _, _, _, _, _ = make_stick(made, zeros=True)
    out = boot(image, disk, stick, [("f", FINDS), ("l", LISTING)], "hfs: listed done")
    if out is None:
        return 1
    lines, said = said_in(out)
    check(NAME not in (said("volumes") or "").split(","),
          "control: a zeroed partition was still listed as %s - a cache, not the reader" % NAME)
    check(said("hello") == "nil" and said("film") is None,
          "control: Readme.txt read from a zeroed partition: %r" % said("hello"))
    check(" died: " not in out, "control: something died on a zeroed partition")

    shutil.rmtree(made, ignore_errors=True)

    if fails:
        print("FAIL: %d of %d checks on HFS+ at /Drives:" % (len(fails), checks + len(fails)))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on HFS+ at /Drives (a Mac's drive on xHCI, MBR type 0xAF: its "
          "name and exact free space, the journal's files hidden, names composed and found "
          "whatever their case, an emoji and a ':', the film whole and into a region, a file "
          "past its eighth piece, forty names paged; and a zeroed partition read as nothing)"
          % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

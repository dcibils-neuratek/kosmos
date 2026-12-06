#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""HFS+ as the drive server reads it (`docs/hfsplus.md` H1), held to volumes
this Mac's own HFS+ made.

`hdiutil` makes each volume and macOS writes the files into it; `hfsls` -
the server's reader, `user/servers/hfsplus_decode.c`, built for this Mac -
then lists every folder and reads every file back, and both are compared
with what was written:

- a journalled HFS+ volume with a catalog of several levels (a folder of
  700 files), names in accents, an emoji (a surrogate pair) and a ':'
  (stored as '/' on the volume, shown as ':' again);
- a file in more than eight pieces, so its bytes past the eighth come from
  the extents overflow file - made by writing files in turns and deleting
  every other one, so the last file can only fill the holes;
- names found whatever their case on HFS+, and exactly on a case-sensitive
  HFSX volume, where `a.txt` and `A.txt` are two files;
- the free space the volume header says, against `df`'s.

    python3 tools/test_hfsplus.py build/host/hfsls
"""
import hashlib
import os
import shutil
import subprocess
import sys
import unicodedata

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scratch                                              # noqa: E402

HFSLS = sys.argv[1] if len(sys.argv) > 1 else "build/host/hfsls"
failed = []
checks = 0


def check(ok, what):
    global checks
    checks += 1
    if not ok:
        failed.append(what)


def run(*args, **kw):
    return subprocess.run(args, capture_output=True, check=kw.get("check", True), **{
        k: v for k, v in kw.items() if k != "check"})


def make(fs, name, size_mb, fill):
    """A volume of `fs` made by hdiutil, `fill(mountpoint)` writing into
    it; returns the image's path and df's free bytes."""
    work = scratch.directory("hfs")
    image = os.path.join(work, name + ".dmg")
    mnt = os.path.join(work, "mnt")
    run("hdiutil", "create", "-quiet", "-size", "%dm" % size_mb, "-fs", fs,
        "-volname", name, "-layout", "NONE", image)
    run("hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", mnt, image)
    try:
        fill(mnt)
        os.sync()
        st = os.statvfs(mnt)
        free = st.f_bavail * st.f_frsize
    finally:
        run("hdiutil", "detach", "-quiet", mnt)
    return image, free, work


def hfsls(image, *args):
    r = subprocess.run([HFSLS, image] + list(args), capture_output=True)
    return r.returncode, r.stdout, r.stderr.decode(errors="replace")


def listing(image, path):
    code, out, err = hfsls(image, "ls", path)
    rows = {}
    for line in out.decode().splitlines():
        kind, size, name = line.split(" ", 2)
        rows[name] = (kind, int(size))
    return code, rows, err


def walk_and_compare(image, mnt_tree):
    """Every folder listed and every file read, against the tree as
    written: { relative path: bytes or None for a folder }."""
    folders = {""}
    for rel in mnt_tree:
        parts = rel.split("/")
        for i in range(1, len(parts)):
            folders.add("/".join(parts[:i]))
    for folder in sorted(folders):
        code, rows, err = listing(image, folder)
        check(code == 0, "listing %r failed: %s" % (folder, err))
        want = {}
        for rel, data in mnt_tree.items():
            head, _, leaf = rel.rpartition("/")
            if head == folder:
                want[leaf] = ("d", 0) if data is None else ("f", len(data))
        for rel in folders:
            head, _, leaf = rel.rpartition("/")
            if rel and head == folder:
                want[leaf] = ("d", 0)
        check(rows == want, "listing %r: %r, wanted %r" % (folder, sorted(rows.items())[:5],
                                                           sorted(want.items())[:5]))
    for rel, data in mnt_tree.items():
        if data is None:
            continue
        code, out, err = hfsls(image, "cat", rel)
        check(code == 0 and hashlib.sha256(out).digest() == hashlib.sha256(data).digest(),
              "%r read back as %d bytes, wanted %d (%s)" % (rel, len(out), len(data), err))


def first_volume():
    tree = {}

    def fill(mnt):
        def put(rel, data):
            full = os.path.join(mnt, rel)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "wb") as f:
                f.write(data)
            # macOS's own reads hand names back decomposed; the reader gives
            # them composed, as a person typed them.
            tree[unicodedata.normalize("NFC", rel)] = data

        put("Readme.txt", b"hello hfs\n")
        put("Música/Álbum/song.bin", bytes((i * 7) & 255 for i in range(300000)))
        put("Photos/2024 \U0001F305 sunrise.jpg", os.urandom(12345))
        put("Notes/a:b.txt", b"colon\n")
        put("Notes/empty", b"")
        for i in range(700):
            put("Many/file %03d with a longer name.txt" % i, b"%d\n" % i)

        # The fragmented file: forty files of 64 KB written in turns, every
        # other one deleted, then one file written into the holes.
        os.makedirs(os.path.join(mnt, "Frag"), exist_ok=True)
        handles = [open(os.path.join(mnt, "Frag", "pad%02d" % i), "wb") for i in range(40)]
        for round_ in range(16):
            for i, h in enumerate(handles):
                h.write(os.urandom(4096))
                h.flush()
                os.fsync(h.fileno())
        for h in handles:
            h.close()
        # Everything else filled, so the holes are all there is.
        fill_path = os.path.join(mnt, "Fill", "rest.bin")
        os.makedirs(os.path.dirname(fill_path), exist_ok=True)
        kept = bytearray()
        with open(fill_path, "wb") as f:
            chunk = b"\xa5" * (256 * 1024)
            while True:
                try:
                    f.write(chunk)
                    f.flush()
                    os.fsync(f.fileno())
                    kept += chunk
                except OSError:
                    break
        with open(fill_path, "rb") as f:
            tree["Fill/rest.bin"] = f.read()
        for i in range(40):
            p = os.path.join(mnt, "Frag", "pad%02d" % i)
            if i % 2 == 0:
                os.remove(p)
            else:
                with open(p, "rb") as f:
                    tree["Frag/pad%02d" % i] = f.read()
        big = os.urandom(16 * 64 * 1024)
        with open(os.path.join(mnt, "Frag", "big.bin"), "wb") as f:
            for k in range(0, len(big), 4096):
                f.write(big[k:k + 4096])
                f.flush()
                os.fsync(f.fileno())
        tree["Frag/big.bin"] = big

    image, free, work = make("HFS+J", "Mac Drive", 48, fill)
    try:
        code, out, err = hfsls(image, "facts")
        check(code == 0, "the volume did not mount: %s" % err)
        lines = out.decode().splitlines()
        named = lines[0][5:] if lines and lines[0].startswith("name ") else None
        check(named == "Mac Drive", "the volume's name read as %r" % named)
        words = (lines[-1] if lines else "").split()
        facts = dict(zip(words[0::2], words[1::2]))
        check(facts.get("fold") == "1" and facts.get("journaled") == "1",
              "an HFS+J volume read as %r" % facts)
        check(int(facts.get("depth", "0")) >= 2,
              "the catalog is %s level deep, so no index node was descended" % facts.get("depth"))
        if facts:
            header_free = int(facts["block"]) * int(facts["free"])
            check(abs(header_free - free) <= 4 * int(facts["block"]),
                  "the header's free space is %d bytes, df says %d" % (header_free, free))

        walk_and_compare(image, tree)

        code, out, _ = hfsls(image, "pieces", "Frag/big.bin")
        check(out.strip() == b"overflow",
              "Frag/big.bin is in %r pieces, so the extents overflow file is not tried"
              % out.strip())

        # Found whatever its case, and an accent folded with its letter.
        for asked in ("música/ÁLBUM/SONG.BIN", "MÚSICA/álbum/Song.bin"):
            code, out, err = hfsls(image, "cat", asked)
            check(code == 0 and out == tree["Música/Álbum/song.bin"],
                  "%r did not find the song on a volume that folds case (%s)" % (asked, err))

        # A name decomposed, as macOS itself would send it, finds it too
        # only if composed first; the reader matches composed names.
        code, _, err = hfsls(image, "cat", "Nowhere/at/all")
        check(code != 0 and "not found" in err, "a path that is not there: %r" % err)
        code, _, err = hfsls(image, "ls", "Readme.txt")
        check(code != 0, "a file listed as a folder")
        code, _, err = hfsls(image, "cat", "Readme.txt/inside")
        check(code != 0 and "not a folder" in err, "a path through a file: %r" % err)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def case_sensitive():
    tree = {}

    def fill(mnt):
        for name, data in (("a.txt", b"lower\n"), ("A.txt", b"upper\n")):
            with open(os.path.join(mnt, name), "wb") as f:
                f.write(data)
            tree[name] = data

    image, free, work = make("Case-sensitive Journaled HFS+", "Exact", 16, fill)
    try:
        code, out, err = hfsls(image, "facts")
        check(code == 0 and " fold 0 " in out.decode().splitlines()[-1] + " ",
              "a case-sensitive volume read as folding: %r %s" % (out, err))
        walk_and_compare(image, tree)
        code, out, err = hfsls(image, "cat", "A.TXT")
        check(code != 0, "A.TXT found on a case-sensitive volume")
    finally:
        shutil.rmtree(work, ignore_errors=True)


first_volume()
case_sensitive()

if failed:
    print("FAIL: %d of %d checks on HFS+ read:" % (len(failed), checks))
    for f in failed[:20]:
        print("  " + f)
    sys.exit(1)

print("PASS: %d checks on HFS+ read, from volumes this Mac made" % checks)

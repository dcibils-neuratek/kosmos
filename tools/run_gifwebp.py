#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""GIF and WebP read inside the machine (`docs/pictures.md`).

The host test (`test_picture_formats`) proves the decoders. It does not
prove that the system's image links them, or that `gfx.picture` reaches
them from Lua. So a GIF and a lossless WebP from the host test's pictures
go on a disk, and the machine reads each through `gfx.picture`: its kind
told by its first bytes, its size, and three of its pixels held to the
`.known` the maker wrote - the pixels the file was made from. A lossless
WebP and a GIF of no more than 256 colours give those back exactly.

The control: a PNG's bytes renamed `.gif` must still be told as a PNG,
since `gfx.picture` goes by the bytes and never by the name.

Usage: run_gifwebp.py IMAGE
"""

import os
import struct
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import run_disk                                             # noqa: E402
import scratch                                              # noqa: E402

PICTURES = os.path.join(ROOT, "build", "host", "picture-formats", "pictures")
LUA = os.path.join(ROOT, "build", "host", "lua")
KFS = os.path.join(HERE, "kfs.lua")

CASES = [("g-plain", "gif", "gif"), ("w-lossless-opaque", "webp", "webp")]


def known(name):
    with open(os.path.join(PICTURES, name + ".known"), "rb") as f:
        data = f.read()
    w, h = struct.unpack_from("<II", data, 0)
    words = struct.unpack_from("<%dI" % (w * h), data, 8)
    return w, h, words


def probe(path):
    # One line at the prompt, its answers printed on one line of their own.
    return ('print("picture", (function() local s, k = gfx.picture(fs.read("%s")) '
            'if not s then return "none", tostring(k) end '
            'local w, h = s:size() '
            'return k, w, h, s:get(0, 0), s:get(w // 2, h // 2), s:get(w - 1, h - 1) end)())'
            % path)


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    work = scratch.directory("gifwebp")
    disk = os.path.join(work, "disk.img")

    subprocess.run([LUA, KFS, "create", disk, "32"], check=True, capture_output=True, cwd=ROOT)

    for name, ext, _ in CASES:
        subprocess.run([LUA, KFS, "put", disk, os.path.join(PICTURES, name + "." + ext),
                        "/Home/" + name + "." + ext], check=True, capture_output=True, cwd=ROOT)

    png = os.path.join(ROOT, "assets", "images", sorted(
        f for f in os.listdir(os.path.join(ROOT, "assets", "images")) if f.endswith(".png"))[0])
    subprocess.run([LUA, KFS, "put", disk, png, "/Home/renamed.gif"],
                   check=True, capture_output=True, cwd=ROOT)

    out = run_disk.boot(image, disk,
                        [probe("/Home/%s.%s" % (n, e)) for n, e, _ in CASES]
                        + [probe("/Home/renamed.gif")]).replace("\r", "")

    answers = [line.split("\t")[1:] for line in out.splitlines()
               if line.startswith("picture\t")]
    checks, failed = 0, []

    def check(ok, what):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(what)

    check(len(answers) == len(CASES) + 1,
          "%d answers from the machine, not %d" % (len(answers), len(CASES) + 1))

    for (name, _, kind), got in zip(CASES, answers):
        w, h, words = known(name)
        check(got[0] == kind, "%s told as %r, not %r" % (name, got[0], kind))
        if len(got) < 6:
            failed.append("%s: %s" % (name, " ".join(got)))
            continue
        check((int(got[1]), int(got[2])) == (w, h),
              "%s is %sx%s in the machine, %dx%d on the Mac" % (name, got[1], got[2], w, h))
        for at, (x, y) in zip(got[3:6], [(0, 0), (w // 2, h // 2), (w - 1, h - 1)]):
            want = words[y * w + x]
            check(int(at) & 0xffffffff == want,
                  "%s's pixel at %d,%d is %08x in the machine, %08x as made"
                  % (name, x, y, int(at) & 0xffffffff, want))

    if len(answers) > len(CASES):
        check(answers[-1][0] == "png", "a PNG named .gif was told as %r" % answers[-1][0])

    if failed:
        print("FAIL: %d of %d checks on pictures in the machine:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        print(out[-1500:])
        return 1

    print("PASS: %d checks on GIF and WebP in the machine (a GIF and a lossless WebP "
          "told by their bytes, their sizes and three pixels each as the Mac made them; "
          "a PNG named .gif still a PNG)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

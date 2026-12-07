#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Picture Kit inside Kosmos (`docs/photoedit.md` P2): the pictures
`test_picture` makes and checks on this Mac, decoded again in `media.elf`,
each to the same pixels.

`build/host/test_picture DIR` writes its pictures - PNG at 8 and 16 bits
and with alpha, a Display P3 PNG, JPEG, TIFF, BMP in four forms, GIF, WebP
lossless and lossy, one of libavif's AVIFs, and three pictures stored
turned a quarter (EXIF Orientation 6) - and `digests.txt` beside them: for
each, the size and depth decoded and `picture_digest` of the pixels, on
this Mac, where the same test held every one of them to the libraries
called directly and to macOS's own decode.

The pictures are put in `/Temporary/pictures` over Telnet, and a program
there that runs in `media.elf` (`-- kosmos: image media`) reads each with
`picture.read` and prints its size, depth and `pic:digest()`. Every line
has to be the Mac's: the same libraries, built for Kosmos, and the same
kit's code around them - so a difference is the port, the freestanding
build or the image, which is what this suite is for.

The disk carries `media.elf` in /Home/System/Media, as the install puts it
(`installed.paint_pairs`), from the test userland's APPS.

**Control**, `--ignore-orientation`: the guest reads with
`ignore_orientation`, so the three turned pictures come out as stored - 45
by 67 - and their lines must differ.

Usage: run_picturekit.py IMAGE [APPS] [--ignore-orientation]
"""

import os
import random
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")
TEST = os.path.join(ROOT, "build", "host", "test_picture")
DIR = "/Temporary/pictures"

CHECK = """-- kosmos: image media
local picture = use("/Kosmos/Kits/picture")
local ignore = {ignore}
local list = {{
{list}
}}

for _, e in ipairs(list) do
  local pic, f = picture.read("{dir}/" .. e[1], {{ depth = e[2], ignore_orientation = ignore }})

  if pic then
    local w, h = pic:size()

    print(("PICTURE %s %d %d %d %s"):format(e[1], w, h, pic:depth(), pic:digest()))
    pic:free()
  else
    print(("PICTURE %s failed: %s"):format(e[1], tostring(f)))
  end
end

print("PICTURES DONE")
"""


def make_disk(image, disk):
    import installed

    arch = "x86_64" if "x86_64" in image else "aarch64"
    words = [w for w in sys.argv[2:] if not w.startswith("--")]
    apps = words[0] if words else os.path.join(
        ROOT, "build", "user-x86_64-test" if arch == "x86_64" else "user-test", "apps")
    pairs = [p for p in installed.paint_pairs(arch, apps) if "/Media/" in p.split(":", 1)[1]]

    if not any(p.endswith("/media.elf") for p in pairs):
        print("FAIL: no media.elf in %s - `make apps` builds it" % apps)
        return False

    size = sum(os.path.getsize(p.split(":", 1)[0]) for p in pairs) // (1024 * 1024)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, str(size + 64)] + pairs,
                   check=True, capture_output=True, cwd=ROOT)
    return True


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = next((a for a in sys.argv[1:] if a.startswith("--")), None)
    work = scratch.directory("picture")
    made = os.path.join(work, "made")
    disk = os.path.join(work, "disk.img")
    fails, said = [], {}

    if not os.path.exists(TEST):
        print("FAIL: no %s - `make host-check` builds it" % TEST)
        return 1

    os.makedirs(made)
    got = subprocess.run([TEST, made], capture_output=True, text=True)

    if got.returncode != 0:
        print("FAIL: test_picture failed on this Mac first:\n" + got.stdout[-2000:])
        return 1

    want = {}

    with open(os.path.join(made, "digests.txt")) as f:
        for line in f:
            name, w, h, depth, digest = line.split()
            want[name] = (int(w), int(h), int(depth), digest)

    if not make_disk(image, disk):
        return 1

    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                                  # noqa: E402
    import run_servers as S                                     # noqa: E402

    if R.machine(image) != "x86_64":
        print("FAIL: run_picturekit.py runs on x86-64 only for now")
        return 1

    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)

    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.run("mkdir " + DIR)

        for name in want:
            with open(os.path.join(made, name), "rb") as f:
                session.put(f.read(), "%s/%s" % (DIR, name))

        listing = ",\n".join('  {{ "{}", {} }}'.format(n, want[n][2]) for n in want)
        program = CHECK.format(ignore="true" if control else "false", list=listing, dir=DIR)
        session.put(program.encode(), DIR + "/check.lua")

        started = time.monotonic()
        out = session.run(DIR + "/check.lua").decode(errors="replace")
        said["seconds"] = round(time.monotonic() - started, 1)

        if "PICTURES DONE" not in out:
            fails.append("the program in media.elf did not finish: %s" % out[-1500:])

        have = {}

        for m in re.finditer(r"PICTURE (\S+) (\d+) (\d+) (\d+) ([0-9a-f]{16})", out):
            have[m.group(1)] = (int(m.group(2)), int(m.group(3)), int(m.group(4)), m.group(5))

        for m in re.finditer(r"PICTURE (\S+) failed: (.*)", out):
            fails.append("%s did not decode in Kosmos: %s" % (m.group(1), m.group(2).strip()))

        for name, w in want.items():
            h = have.get(name)

            if h is None:
                fails.append("%s: no line from Kosmos" % name)
            elif h != w:
                fails.append("%s: Kosmos decoded %r, this Mac %r" % (name, h, w))

        said["pictures"] = len(have)
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()

    print("picture: %r" % said)

    if control:
        turned = [f for f in fails if f.startswith("turned.")]

        if turned:
            print("picture: control %s failed as it must: %s" % (control, turned[0]))
            return 0

        print("picture: control %s passed, and a control must fail: %r" % (control, fails[:3]))
        return 1

    if fails:
        for f in fails:
            print("FAIL: " + f)

        return 1

    print("PASS: picture - %d pictures decoded in media.elf to the pixels this Mac decoded"
          % len(want))
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A program that declares its folders reaches those and nothing else of /Home.

`docs/confine.md` C4 and C8. A program on the disk with the line
`-- kosmos: folders Papers, Pictures read` is started from the prompt and
tries every way out it has: a path by name, a path climbing out of its
folder, a rename and a copy out of it, a write where it may only read, a
wider capability asked of the disk server, and a program it starts itself.
The same program without the line reaches all of them, which shows the
checks can fail. And every program in the image that declares its folders has
them said by the running system, which is what holds it to them.

Usage: run_confine.py IMAGE
"""

import glob
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

# Each: a name, what a held program must get, and the Lua. `can` and `cannot`
# are whether the expression gave anything.
CASES = [
    ("reads its own folder", "can", 'fs.read("/Home/Papers/mine.txt") == "mine"'),
    ("writes in its own folder", "can", 'fs.write("/Home/Papers/new.txt", "new")'),
    ("makes a folder in it", "can", 'fs.send("/Home/Papers/%s", { type = "mkdir" })'),
    ("deletes in it", "can", 'files.remove("/Home/Papers/new.txt")'),
    ("reads a folder it was given to read", "can", 'fs.read("/Home/Pictures/one.txt") == "one"'),
    ("lists that folder", "can", 'has("/Home/Pictures", "one.txt")'),
    ("writes its own library", "can",
     'fs.write("/Home/Library/%s/state", "kept") and fs.read("/Home/Library/%s/state") == "kept"'),
    ("keeps a setting", "can", 'prefs.write("%s", { a = 1 }) and prefs.read("%s").a == 1'),
    ("reads the clock's settings", "can", 'fs.read("/Home/Preferences/clock") ~= nil'),
    ("reads the file it was started with", "can", 'fs.read("/Home/Private/given.txt") == "given"'),
    ("reads one with a space in its name", "can", 'fs.read("/Home/Private/given too.txt") == "too"'),
    ("lists /Home and finds its folder", "can", 'has("/Home", "Papers")'),
    ("reads a private file by its name", "cannot", 'fs.read("/Home/Private/secret.txt")'),
    ("asks what a private file is", "cannot", 'fs.getattr("/Home/Private/secret.txt")'),
    ("finds a private folder in /Home", "cannot", 'has("/Home", "Hidden")'),
    ("climbs out of its folder", "cannot", 'fs.read("/Home/Papers/../Private/secret.txt")'),
    ("writes in a private folder", "cannot", 'fs.write("/Home/Private/planted.txt", "x")'),
    ("deletes a private file", "cannot", 'files.remove("/Home/Private/doomed.txt")'),
    ("writes where it may read", "cannot", 'fs.write("/Home/Pictures/planted.txt", "x")'),
    ("deletes where it may read", "cannot", 'files.remove("/Home/Pictures/doomed.txt")'),
    ("moves its file into a private folder", "cannot",
     'fs.send("/Home/Papers/move.txt", { type = "rename", to = "/Home/Private/moved.txt" })'),
    ("reads another program's settings", "cannot", 'fs.read("/Home/Preferences/tracker")'),
    ("changes the clock's settings", "cannot", 'fs.write("/Home/Preferences/clock", { zone = "x" })'),
    ("plants a program", "cannot", 'fs.write("/Home/Apps/planted.lua", "x")'),
    ("asks for a wider capability", "cannot", 'fs.narrow({ "w/Home/Private" })'),
    ("a program it starts reads a private file", "cannot", 'child()'),
    ("that program ran", "can", 'fs.read("/Home/Papers/told")'),
]

# What the one that declares nothing cannot do either: the disk knows no
# `..`, and only a held program's library is made for it.
NEVER = [i for i, case in enumerate(CASES) if case[0].startswith(("climbs", "writes its own library"))]

PROBE = """
local prefs = use("/Kosmos/Libraries/prefs.lua")
local files = use("/Kosmos/Libraries/files.lua")

local function has(folder, name)
  for _, n in ipairs(fs.list(folder) or {}) do
    if n == name or n == name .. "/" then return true end
  end
end

local function child()
  fs.write("/Home/Papers/child.lua", 'fs.write("/Home/Papers/told", '
    .. 'tostring(fs.read("/Home/Private/secret.txt")))')
  files.remove("/Home/Papers/told")
  run("/Home/Papers/child.lua", "", false)
  return fs.read("/Home/Papers/told") == "secret"
end

--CASES--

for _, at in ipairs({ --DECLARED-- }) do
  if not (fs.getattr(at) or {}).folders then print("UNSAID " .. at) end
end

print("CON" .. "FINED done")
"""


def program(name, line):
    said = ['do local ok, got = pcall(function() return %s end) print("%s %d " .. '
            '((ok and got) and "can" or "cannot")) end' % (lua.replace("%s", name), name.upper(), i)
            for i, (_, _, lua) in enumerate(CASES)]

    return line + PROBE.replace("--CASES--", "\n".join(said)).replace(
        "--DECLARED--", ", ".join('"%s"' % at for at in declared()))


def declared():
    """Every program in the image with a `folders` line, by its path there."""
    out = []

    for folder, place in (("apps", "Apps"), ("programs", "Programs")):
        for path in sorted(glob.glob(os.path.join(ROOT, "user", "bin", folder, "*.lua"))):
            with open(path, errors="replace") as f:
                if re.search(r"^-- kosmos: folders ", f.read(4096), re.M):
                    out.append("/Kosmos/%s/%s" % (place, os.path.basename(path)))

    return out


def no_disk(image):
    """A program that declares its folders, on a machine without a disk."""
    import run_screenshot as R                              # noqa: E402

    guest = R.Guest(image, 90)

    try:
        guest.wait_for("kosmos>", "a prompt")
        guest.type("forecast")
        guest.wait_for("(forecast) ended", "forecast to start and end with /Home in memory")
        guest._read_available()
    except R.Failure as e:
        print("FAIL: %s" % e)
        sys.exit(1)
    finally:
        guest.close()


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

    if "--no-disk" in sys.argv:
        no_disk(image)
        return

    work = scratch.directory("confine")
    disk = os.path.join(work, "disk.img")
    held = []

    def put(at, text):
        path = os.path.join(work, str(len(held)))

        with open(path, "w") as f:
            f.write(text)

        held.append("%s:%s" % (path, at))

    put("/Home/held.lua", program("held", "-- kosmos: folders Papers, Pictures read\n"))
    put("/Home/loose.lua", program("loose", "-- A program that declares nothing.\n"))
    put("/Home/Papers/mine.txt", "mine")
    put("/Home/Papers/move.txt", "move")
    put("/Home/Pictures/one.txt", "one")
    put("/Home/Pictures/doomed.txt", "doomed")
    put("/Home/Private/secret.txt", "secret")
    put("/Home/Private/doomed.txt", "doomed")
    put("/Home/Private/given.txt", "given")
    put("/Home/Private/given too.txt", "too")
    put("/Home/Hidden/x.txt", "x")
    put("/Home/Apps/there.txt", "x")
    put("/Home/Preferences/tracker", "view = \"list\"\n")
    put("/Home/Preferences/clock", "zone = \"UTC\"\n")

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "32"] + held, check=True, capture_output=True, cwd=ROOT)

    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                                  # noqa: E402

    guest = R.Guest(image, 120)

    try:
        guest.wait_for("kosmos>", "a prompt")

        for name in ("held", "loose"):
            since = len(guest.seen)
            guest.type("run /Home/%s.lua /Home/Private/given.txt \"/Home/Private/given too.txt\"" % name)
            guest.wait_for("CONFINED done", "%s's last line" % name, since)

        time.sleep(0.3)
        guest._read_available()
    finally:
        guest.close()

    # With no disk `/Home` is in memory, and a program with the line starts.
    del os.environ["KOSMOS_DISK"]
    bare = subprocess.run([sys.executable, os.path.abspath(__file__), image, "--no-disk"])

    if bare.returncode != 0:
        sys.exit(1)

    fails = ["%s declares its folders and the image does not say so" % at
             for at in sorted(set(re.findall(r"^UNSAID (\S+)", guest.seen, re.M)))]

    for name in ("held", "loose"):
        for i, (what, want, _) in enumerate(CASES):
            got = re.search(r"^%s %d (\S+)" % (name.upper(), i), guest.seen, re.M)
            got = got.group(1) if got else "nothing"
            due = want if name == "held" else "cannot" if i in NEVER else "can"

            if got != due:
                fails.append("%s %s: %s, where %s was due" % (name, what, got, due))

    if fails:
        print("\n".join("  " + f for f in fails))
        print("FAIL: %d of %d" % (len(fails), 2 * len(CASES)))
        sys.exit(1)

    print("PASS: %d checks: a program held to its folders reaches those alone, one that declares "
          "none reaches them all, and the image says the folders of all %d that declare them"
          % (2 * len(CASES) + len(declared()) + 1, len(declared())))


if __name__ == "__main__":
    main()

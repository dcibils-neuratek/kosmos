#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Which folders of /Home each program used, over a run of the suites.

`KOSMOS_TOUCHED=1 make test` starts every machine with the boot word that has
the disk server say them, and this gathers what the serial lines kept in
`build/gate/serial` say: a program's `folders` line is written from it
(`docs/confine.md` C4).

With `--check`, what each program that declares its folders used outside them.

Usage: touched.py [--check | PROGRAM ...]
"""

import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LINE = re.compile(r"touched: (\S+) ([rw]) (/[^\r\n]*)")


# What every program that declares its folders is given (`init.lua`,
# `IMAGES.home`), and the disk's own folders a listing passes through.
SHARED = ["appearance", "clock", "keyboard", "language", "filetypes", "Themes", "Authorities"]


def outside(program, used):
    """The folders in `used` that the program's own line does not give it."""
    path = os.path.join(ROOT, "user", "bin", program.replace("/Kosmos/Apps", "apps")
                        .replace("/Kosmos/Programs", "programs").lstrip("/"))

    if not os.path.exists(path):
        return None

    with open(path, errors="replace") as f:
        line = re.search(r"^-- kosmos: folders (.+)$", f.read(4096), re.M)

    if not line:
        return None

    name = os.path.basename(program)[:-4]
    given = {"Library/" + name: "rw", "Preferences/" + name: "rw", "System": "r"}

    for shared in SHARED:
        given["Preferences/" + shared] = "r"

    for folder in line.group(1).split(","):
        folder = folder.strip()
        given[re.sub(r"\s+read$", "", folder)] = "r" if folder.endswith(" read") else "rw"

    missed = []

    for folder, (how, suites) in sorted(used.items()):
        under = folder[len("/Home/"):]
        ok = any((under == g or under.startswith(g + "/")) and how <= set(can)
                 or g.startswith(under + "/") and how == {"r"} for g, can in given.items())

        if not ok and under:
            missed.append("  %-2s %-50s %s" % ("".join(sorted(how)), folder, " ".join(sorted(suites)[:4])))

    return missed


def main():
    found = {}

    for path in glob.glob(os.path.join(ROOT, "build", "gate", "serial", "*.log")):
        suite = re.sub(r"-\d+\.log$", "", os.path.basename(path))

        with open(path, errors="replace") as f:
            for program, how, folder in LINE.findall(f.read()):
                used = found.setdefault(program, {}).setdefault(folder.rstrip("/"), [set(), set()])
                used[0].add(how)
                used[1].add(suite)

    if sys.argv[1:] == ["--check"]:
        for program in sorted(found):
            missed = outside(program, found[program])

            if missed:
                print("\n".join([program] + missed))

        return

    for program in sorted(found):
        if sys.argv[1:] and not any(word in program for word in sys.argv[1:]):
            continue

        print(program)

        for folder, (how, suites) in sorted(found[program].items()):
            print("  %-2s %-50s %s" % ("".join(sorted(how)), folder, " ".join(sorted(suites)[:4])))


if __name__ == "__main__":
    main()

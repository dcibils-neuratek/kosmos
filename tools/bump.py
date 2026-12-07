#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Moves the version in VERSION.

major.minor.revision, and which one moves is a decision rather than a
calculation:

    revision   every push
    minor      every milestone
    major      when something was big enough that we say so

Bumping a level zeroes the ones below it, which is the only part of this
worth writing code for - it is also the part people get wrong by hand.
"""

import datetime
import pathlib
import re
import sys

FILE = pathlib.Path(__file__).resolve().parent.parent / "VERSION"


def main():
    which = sys.argv[1] if len(sys.argv) > 1 else "revision"

    if which not in ("major", "minor", "revision"):
        raise SystemExit("bump.py [major|minor|revision]")

    parts = FILE.read_text().strip().split(".")

    if len(parts) != 3 or not all(p.isdigit() for p in parts):
        raise SystemExit(f"VERSION does not hold major.minor.revision: {parts}")

    major, minor, revision = (int(p) for p in parts)

    if which == "major":
        major, minor, revision = major + 1, 0, 0
    elif which == "minor":
        minor, revision = minor + 1, 0
    else:
        revision += 1

    new = f"{major}.{minor}.{revision}"
    FILE.write_text(new + "\n")
    heading(major, minor, new)
    print(new)


# The new version's heading at the top of its minor's changes file
# (`docs/welcome.md` 2.3), with today's date beside it (*What's New,
# redesigned*, decision 7: the image has no git history to date an update
# from), so a change a person can see has a place to be written in the
# same commit. A version that gets no lines shows nowhere: `changes.lua`
# drops a heading with nothing under it.
CHANGES = FILE.parent / "user" / "changes"
HEADING = re.compile(r"^\d+\.\d+\.\d+(\s.*)?$")


def heading(major, minor, new):
    path = CHANGES / f"{major}.{minor}.txt"
    text = path.read_text() if path.exists() else ""
    first = text.split("\n", 1)[0].strip()

    if first.split(" ", 1)[0] == new:
        return

    # A heading left empty above is the last bump's, and goes.
    lines = text.split("\n")
    if lines and HEADING.match(lines[0].strip()) and len(lines) > 1 and lines[1].strip() == "":
        text = "\n".join(lines[2:])

    today = datetime.date.today()
    dated = f"{new}  {today.day} {today.strftime('%B')} {today.year}"

    CHANGES.mkdir(parents=True, exist_ok=True)
    path.write_text(dated + "\n" + ("\n" + text if text.strip() else ""))


if __name__ == "__main__":
    main()

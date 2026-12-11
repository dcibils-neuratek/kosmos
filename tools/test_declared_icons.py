#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Every icon a program names in its header has a picture at 16, 32 and 64.

    python3 tools/test_declared_icons.py           # the checks
    python3 tools/test_declared_icons.py --absent  # the control: must fail

A program says `-- kosmos: icon <name>` and the kit draws
`assets/icons/<name>.png`. A name with no picture is drawn as nothing,
which no suite notices. The control declares a name nobody drew.
"""

import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICONS = os.path.join(ROOT, "assets", "icons")
WHERE = ("user/bin", "user/installed", "user/desktops")
DECLARED = re.compile(r"^-- kosmos: icon ([a-z0-9-]+)\s*$", re.M)


def declared():
    """Each declared icon name, with the first file that names it."""
    names = {}
    for top in WHERE:
        for folder, _, files in os.walk(os.path.join(ROOT, top)):
            for name in files:
                if not name.endswith(".lua"):
                    continue
                path = os.path.join(folder, name)
                with open(path, encoding="utf-8", errors="replace") as f:
                    head = f.read(4096)
                for icon in DECLARED.findall(head):
                    names.setdefault(icon, os.path.relpath(path, ROOT))
    return names


def main():
    names = declared()
    if "--absent" in sys.argv:
        names["no-such-picture"] = "the control"
    bad = 0
    for icon, path in sorted(names.items()):
        for folder in ("16x16", "", "64x64"):
            png = os.path.join(ICONS, folder, icon + ".png")
            if not os.path.isfile(png):
                print("FAIL: %s names icon %r and %s is not there"
                      % (path, icon, os.path.relpath(png, ROOT)))
                bad += 1
    if len(names) < 40:
        print("FAIL: only %d declared icons found; the search is wrong" % len(names))
        bad += 1
    if bad:
        sys.exit(1)
    print("declared icons: %d names, each at 16, 32 and 64" % len(names))


if __name__ == "__main__":
    main()

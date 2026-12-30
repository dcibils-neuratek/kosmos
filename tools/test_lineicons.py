#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The line icons, held to their list and to what the code asks for.

    python3 tools/test_lineicons.py

`tools/lineicons.py` names every small grey icon Kosmos draws - Kosmos's
name beside Lucide's - and writes each as an SVG file into
`assets/icons/line/`. It is run by hand, so nothing in the build would notice
an icon named in the code and never written: `gc:line_icon` would draw
nothing. So this checks:

- every icon in the list has its Lucide file, which is where it came from;
- every file in the folder is what the tool writes now, with none missing and
  none left from an old icon;
- and every icon name written in Kosmos's Lua - a literal to `line_icon`, or
  an `icon = "..."` in lower case - is in the list.

Whether each one draws is the SVG Kit's test (`tools/test_svg.c`).
"""

import glob
import importlib.util
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))

spec = importlib.util.spec_from_file_location(
    "lineicons", os.path.join(ROOT, "tools", "lineicons.py"))
lineicons = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lineicons)

checks = 0
failures = []


def check(ok, what):
    global checks
    checks += 1
    if not ok:
        failures.append(what)


def main():
    icons = lineicons.ICONS
    out = lineicons.OUT

    for name, (lucide, _) in sorted(icons.items()):
        check(os.path.exists(os.path.join(lineicons.LUCIDE, lucide + ".svg")),
              "%s: Lucide has no %s.svg in assets/icons/lucide/" % (name, lucide))

    wanted = lineicons.files()

    for name, text in sorted(wanted.items()):
        path = os.path.join(out, name)
        check(os.path.exists(path) and open(path).read() == text,
              "%s is not what tools/lineicons.py writes - run it" % name)

    for path in sorted(glob.glob(os.path.join(out, "*"))):
        name = os.path.basename(path)
        check(name in wanted or name == "LICENSE",
              "%s is in assets/icons/line/ and the list does not name it" % name)

    used = set()

    for path in glob.glob(os.path.join(ROOT, "user", "**", "*.lua"), recursive=True):
        text = open(path, encoding="utf-8", errors="replace").read()
        used |= set(re.findall(r'line_icon\([^)\n]*?"([a-z_]+)"', text))
        used |= set(re.findall(r'\bicon\s*=\s*"([a-z][a-z_]*)"', text))

    # An `icon = "..."` field names either a line icon or, in a menu's
    # items and a launcher's attributes, a picture of the coloured set in
    # `assets/icons/`. They were told apart by case while that set was
    # Haiku's (`App_Generic`); since 1 December it is Kosmos's own, named
    # in lowercase as Lucide's are, so a name either set holds is a name.
    coloured = {os.path.basename(p)[:-4] for p in glob.glob(os.path.join(ROOT, "assets", "icons", "drawn", "*.svg"))}
    used -= coloured - set(icons)

    for name in sorted(used):
        check(name in icons, "the Lua names a line icon %r that tools/lineicons.py "
              "does not render" % name)

    if failures:
        print("FAIL: %d of %d checks on the line icons:" % (len(failures), checks))
        for f in failures:
            print("  " + f)
        return 1

    print("PASS: %d checks on the line icons (%d icons from Lucide, each as the tool writes it)"
          % (checks, len(icons)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

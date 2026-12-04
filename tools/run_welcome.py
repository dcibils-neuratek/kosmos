#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Welcome, on the screen (`docs/welcome.md`, W1 and W2).

On an empty disk, as a person would:

  - **opened** at the prompt, on its Welcome page, which is read from its
    file in the image: a lead and two groups;
  - **Ctrl 2 to Ctrl 4**: The desktop and How Kosmos works from their files,
    and Applications from the Kosmos menu's own launchers, by section;
  - **Ctrl 5, What's new**: every version the image's changes file has,
    newest first, and opening it counts them seen.

`KEEP_SHOT=path.png` keeps the window on each page, to be held beside
`docs/welcome.html`.

Usage: run_welcome.py IMAGE
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")


def versions_in_tree():
    """How many versions the tree's changes files give lines to."""
    n = 0
    folder = os.path.join(ROOT, "user", "changes")

    for name in os.listdir(folder):
        with open(os.path.join(folder, name)) as f:
            lines = f.read().split("\n")
        for i, line in enumerate(lines):
            if re.match(r"^\d+\.\d+\.\d+\s*$", line) and i + 1 < len(lines) and lines[i + 1].strip():
                n += 1
    return n


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/kosmos.elf"
    work = scratch.directory("welcome")
    disk = os.path.join(work, "disk.img")

    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "32"],
                   check=True, capture_output=True, cwd=ROOT)

    import run_screenshot as R
    import run_writeapp as WA

    fails, checks = [], 0
    keep = os.environ.get("KEEP_SHOT")

    def check(ok, what):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what)

    guest = WA.with_disk(image, disk)

    def said(prefix, since, seconds=30):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()
            at = guest.seen.find(prefix, since)

            if at >= 0 and "\n" in guest.seen[at + len(prefix):]:
                return guest.seen[at + len(prefix):].split("\n", 1)[0].strip()

            time.sleep(0.2)

        return None

    def shot(name):
        if not keep:
            return
        time.sleep(1.0)
        sw, sh, rgb = R.parse_ppm(guest.screendump())
        base, ext = os.path.splitext(keep)
        with open("%s-%s%s" % (base, name, ext or ".png"), "wb") as f:
            f.write(WA.png(sw, sh, rgb))

    pages = {}

    try:
        guest.wait_for("kosmos> ", "a prompt")

        mark = len(guest.seen)
        guest.type("wm welcome")
        opened = said("welcome: open on ", mark, 90)
        pages["welcome"] = said("welcome: page welcome, ", mark, 10)

        if opened is None:
            print("FAIL: Welcome did not open:\n" + guest.seen[mark:][-1500:])
            return 1

        check(opened.startswith("welcome, Kosmos 0."), "not opened on Welcome with the version: %r" % opened)
        shot("welcome")

        for n, page in ((2, "desktop"), (3, "apps"), (4, "ideas"), (5, "whatsnew")):
            mark = len(guest.seen)
            guest.sendkey("ctrl-%d" % n)
            pages[page] = said("welcome: page %s, " % page, mark, 20)
            if page == "whatsnew":
                pages["seen"] = said("welcome: seen up to ", mark, 10)
            shot(page)

    finally:
        guest.close()

    want = versions_in_tree()

    check(pages.get("welcome") == "2 groups", "Welcome's page was not its file's two groups: %r"
          % pages.get("welcome"))
    check(pages.get("desktop") == "4 groups", "The desktop was not its file's four groups: %r"
          % pages.get("desktop"))
    check(pages.get("ideas") == "1 groups", "How Kosmos works was not its file's one group: %r"
          % pages.get("ideas"))
    apps = re.match(r"(\d+) groups", pages.get("apps") or "")
    check(apps is not None and int(apps.group(1)) >= 4,
          "Applications did not list the menu's sections: %r" % pages.get("apps"))
    check(pages.get("whatsnew") == "0 groups, %d versions" % want,
          "What's new did not have the %d versions the changes files have: %r"
          % (want, pages.get("whatsnew")))
    check((pages.get("seen") or "").startswith("0."), "opening What's new did not count them seen: %r"
          % pages.get("seen"))

    if fails:
        print("FAIL: %d of %d checks on Welcome:\n  %s" % (len(fails), checks, "\n  ".join(fails)))
        return 1

    print("PASS: %d checks on Welcome (opened on its first page with the version; Welcome, The "
          "desktop and How Kosmos works from their files; Applications from the menu, %s; What's "
          "new, %d versions, counted seen)" % (checks, pages.get("apps"), want))
    return 0


if __name__ == "__main__":
    sys.exit(main())

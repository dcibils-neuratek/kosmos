#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Every program's `kosmos: needs` line fits what the /bin store holds.

`binfs` keeps `BIN_NEEDS_MAX` words of a program's `needs` and can tell
nobody about the rest: it has no console, and the program is the one too
greedy rather than the protocol. That dropped an authority without a word
three times - the camera, the right to profile, and on 8 October the map's
tiles from the window manager, which Maps then never had. So the build
says so instead: a program in the image or installed beside it that
declares more words than the store holds fails `make test`'s host suite.

And one line, never two: `binfs` reads the first `needs` line and no other
(`declared`), while init's own reading takes every line - so a second line
passed every look at the source and granted nothing. System Monitor's
`needs processes` sat on a second line under `needs network` until 23
November, and its End could not end anything.

And the same for `kosmos: about`, the line Welcome shows under an
application's name (`docs/welcome.md` W3): it fits the `BIN_ABOUT_MAX`
bytes /bin holds, and every application in the Kosmos menu - a section
that is not `none` - has one, so no row in Welcome's Applications page
stands without its words.

And a program that uses a door says so (`docs/confine.md` C7): one whose
libraries ask the GPU, USB, the disks' blocks or another of `DOORS` and that
does not declare it would find no such path.

Usage: check_needs.py [ROOT]
"""

import os
import re
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..")


# The libraries and kits that ask each door.
DOORS = {
    "blocks": r"Libraries/blocks\.lua", "usb": r"Libraries/usb\.lua",
    "gpu": r"Libraries/gpu\.lua|Kits/(?:gpu|compute|gl)\b", "wifi": r"Libraries/wifi\.lua",
    "discovery": r"Libraries/mdns\.lua", "sandboxes": r"Libraries/sandboxes\.lua",
    "models": r"Libraries/llm\.lua",
}


def code(path):
    """A Lua file less its comment lines."""
    with open(path, errors="replace") as f:
        return "\n".join(l for l in f.read().split("\n") if not l.lstrip().startswith("--"))


def doors_used(path, kept={}):
    """The doors the program at `path` asks, itself or through its libraries."""
    text, todo, seen = code(path), [], set()
    used = {w for w, pattern in DOORS.items() if re.search(pattern, text)}
    todo = re.findall(r"Libraries/([\w/]+\.lua)", text)

    while todo:
        name = todo.pop()
        if name in seen:
            continue
        seen.add(name)
        if name not in kept:
            whole = os.path.join(ROOT, "user/lib", name)
            kept[name] = code(whole) if os.path.exists(whole) else ""
        used |= {w for w, pattern in DOORS.items() if re.search(pattern, kept[name])}
        todo += re.findall(r"Libraries/([\w/]+\.lua)", kept[name])

    return used


def main():
    with open(os.path.join(ROOT, "user/include/binproto.h")) as f:
        proto = f.read()
    most = int(re.search(r"#define BIN_NEEDS_MAX\s+(\d+)u", proto).group(1))
    about_max = int(re.search(r"#define BIN_ABOUT_MAX\s+(\d+)u", proto).group(1))
    abouts = 0

    with open(os.path.join(ROOT, "user/init/init.lua")) as f:
        lua = re.search(r"local BIN_NEEDS_MAX = (\d+)", f.read())

    fails, programs, widest = [], 0, (0, "")

    if not lua or int(lua.group(1)) != most:
        fails.append("init.lua reads %s needs words and binproto.h holds %d"
                     % (lua and lua.group(1), most))

    for top in ("user/bin", "user/installed"):
        for folder, _, files in os.walk(os.path.join(ROOT, top)):
            for name in files:
                if not name.endswith(".lua"):
                    continue
                path = os.path.join(folder, name)
                with open(path, errors="replace") as f:
                    head = f.read(4096)
                rel = os.path.relpath(path, ROOT)
                asked = re.search(r"^--\s*kosmos:\s*needs\s+(.*)$", head, re.M)
                asked = set(asked.group(1).split()) if asked else set()
                missing = doors_used(path) - asked
                if missing and "doors" not in asked:
                    fails.append("%s uses %s and does not declare it" % (rel, " ".join(sorted(missing))))
                a = re.search(r"^--\s*kosmos:\s*about\s+(.*)$", head, re.M)
                if a:
                    abouts += 1
                    if len(a.group(1).rstrip()) >= about_max:
                        fails.append("%s's about line is %d characters and /bin holds %d"
                                     % (rel, len(a.group(1).rstrip()), about_max - 1))
                elif (top == "user/bin" and re.search(r"^--\s*kosmos:\s*application", head, re.M)
                      and not re.search(r"^--\s*kosmos:\s*section\s+none", head, re.M | re.I)
                      and not name == "deskbar.lua"):
                    fails.append("%s is in the Kosmos menu and has no `kosmos: about` line" % rel)
                m = re.search(r"^--\s*kosmos:\s*needs\s+(.*)$", head, re.M)
                if not m:
                    continue
                lines = re.findall(r"^--\s*kosmos:\s*needs\s", head, re.M)
                if len(lines) > 1:
                    fails.append("%s declares its needs on %d lines and /bin reads the first: "
                                 "put them on one" % (os.path.relpath(path, ROOT), len(lines)))
                programs += 1
                words = m.group(1).split()
                if len(words) > widest[0]:
                    widest = (len(words), os.path.relpath(path, ROOT))
                if len(words) > most:
                    fails.append("%s declares %d needs and /bin holds %d: %s would be dropped"
                                 % (os.path.relpath(path, ROOT), len(words), most,
                                    " ".join(words[most:])))

    # A page's launcher (`user/pages`) says what the page is: the program it
    # starts is JetSki, whose own line is about JetSki.
    pages = os.path.join(ROOT, "user/pages")
    for name in sorted(os.listdir(pages)) if os.path.isdir(pages) else []:
        with open(os.path.join(pages, name), errors="replace") as f:
            a = re.search(r"^--\s*kosmos:\s*about\s+(.*)$", f.read(4096), re.M)
        if not a:
            fails.append("user/pages/%s is in the Kosmos menu and has no `kosmos: about` line" % name)
        else:
            abouts += 1
            if len(a.group(1).rstrip()) >= about_max:
                fails.append("user/pages/%s's about line is longer than /bin holds" % name)

    if fails:
        print("FAIL: %d header lines are not what /bin reads:" % len(fails))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d programs' needs lines fit the %d words /bin holds (the most, %d, %s); "
          "%d about lines fit %d bytes, every menu application has one"
          % (programs, most, widest[0], widest[1], abouts, about_max))
    return 0


if __name__ == "__main__":
    sys.exit(main())

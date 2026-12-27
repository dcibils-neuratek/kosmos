#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Welcome, on the screen (`docs/welcome.md`, W1 to W4).

On an empty disk, as a person would:

  - **opened** at the prompt, on its Welcome page, which is read from its
    file in the image: a lead and two groups;
  - **Ctrl 2 to Ctrl 4**: The desktop and How Kosmos works from their files,
    and Applications from the Kosmos menu's own launchers, by section,
    each with its line from its own `kosmos: about`, carried by /bin;
  - **Ctrl 5, What's new** (`welcome.md`, *What's New, redesigned*), with
    the version last looked at six back: those six as one new group - its
    new applications, a row per application, what is under the hood folded
    - the same numbers `changes.grouped` gives on the Mac from the tree's
    files, and every version read; a press on the first row opens it to its
    longer words; and opening the page counts them seen.

  - **by itself** (W4), as the desktop starts, five boots more, side by
    side: on a new /Home on its Welcome page, counting it met; after an
    update on What's new; and not at all with Show at Startup off.

`KEEP_SHOT=path.png` keeps the window on each page, to be held beside
`docs/welcome.html`.

Usage: run_welcome.py IMAGE
"""

import os
import re
import shutil
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")

# Where the keyboard's menu has its first row, below its control's middle,
# and a row's height; the first city and Choose in the sheet, in the window.
MENU_FIRST, MENU_ROW = 34, 30
CHOOSE_X, CHOOSE_Y = 704, 499

# Cancel on the window manager's password sheet, on the 1920x1080 screen.
CANCEL_X, CANCEL_Y = 949, 871

# Preferences' city search and the first city under it, on the same screen.
PREFS_FIELD, PREFS_FIRST = (738, 633), (485, 670)


def versions_in_tree():
    """How many versions the tree's changes files give lines to."""
    n = 0
    folder = os.path.join(ROOT, "user", "changes")

    for name in os.listdir(folder):
        with open(os.path.join(folder, name)) as f:
            lines = f.read().split("\n")
        for i, line in enumerate(lines):
            if re.match(r"^\d+\.\d+\.\d+(\s|$)", line) and i + 1 < len(lines) and lines[i + 1].strip():
                n += 1
    return n


def versions_back(n):
    """The version `n` back from the newest the tree's files give lines to."""
    found = []
    folder = os.path.join(ROOT, "user", "changes")

    for name in os.listdir(folder):
        with open(os.path.join(folder, name)) as f:
            lines = f.read().split("\n")
        for i, line in enumerate(lines):
            m = re.match(r"^(\d+)\.(\d+)\.(\d+)(\s|$)", line)
            if m and i + 1 < len(lines) and lines[i + 1].strip():
                found.append(tuple(int(x) for x in m.groups()[:3]))

    found.sort(reverse=True)
    return "%d.%d.%d" % found[min(n, len(found) - 1)]


def grouped_on_the_mac(since):
    """What `changes.grouped(since)` says of the tree's files, on the Mac:
    the new count, its versions, its applications, its new applications and
    what is under the hood - what the guest's page must print."""
    script = (
        'local c = dofile("user/lib/changes.lua")\n'
        'c.source = {}\n'
        'for _, m in ipairs({ MINORS }) do\n'
        '  c.source[m] = io.open("user/changes/" .. m .. ".txt"):read("a")\n'
        'end\n'
        'local g = c.grouped("SINCE").new\n'
        'print(("%d new in %d versions, %d applications, %d new applications, %d under the hood")'
        ':format(g.count, #g.versions, #g.rows + #g.fresh, #g.fresh, g.hood_count))\n'
    ).replace("SINCE", since).replace("MINORS", ", ".join(
        '"%s"' % n[:-4] for n in sorted(os.listdir(os.path.join(ROOT, "user", "changes")))
        if re.match(r"^\d+\.\d+\.txt$", n)))
    path = os.path.join(scratch.directory("welcome-mac"), "grouped.lua")

    with open(path, "w") as f:
        f.write(script)

    out = subprocess.run([LUA, path], cwd=ROOT, capture_output=True, text=True, check=True)
    return out.stdout.strip()


def since_with_a_row():
    """The version six or more back whose newer versions group into at least
    one ordinary row, so the page has a first row to press. Six versions
    that only brought new applications and inside work have none."""
    for n in range(6, 60):
        since = versions_back(n)
        m = re.search(r"(\d+) applications, (\d+) new applications", grouped_on_the_mac(since))
        if m and int(m.group(1)) > int(m.group(2)):
            return since
    return versions_back(6)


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
    last_seen = since_with_a_row()
    first = row = placed = None

    try:
        guest.wait_for("kosmos> ", "a prompt")

        # What's new with the version last looked at six back, as after an
        # update that brought six.
        guest.type('fs.write("/Home/Preferences/welcome", { seen = "%s" })' % last_seen)
        guest.wait_for("kosmos> ", "a prompt")

        mark = len(guest.seen)
        guest.type("wm welcome")
        opened = said("welcome: open on ", mark, 90)
        pages["welcome"] = said("welcome: page welcome, ", mark, 10)

        if opened is None:
            print("FAIL: Welcome did not open:\n" + guest.seen[mark:][-1500:])
            return 1

        check(opened.startswith("welcome, Kosmos 0."), "not opened on Welcome with the version: %r" % opened)
        placed = re.search(r"wm: window Welcome at (-?\d+),(-?\d+) ", guest.seen)
        shot("welcome")

        for n, page in ((2, "desktop"), (3, "apps"), (4, "ideas"), (5, "whatsnew")):
            mark = len(guest.seen)
            guest.sendkey("ctrl-%d" % n)
            pages[page] = said("welcome: page %s, " % page, mark, 20)
            if page == "whatsnew":
                pages["seen"] = said("welcome: seen up to ", mark, 10)
                first = said("welcome: first row ", mark, 10)
            shot(page)

        # A press on the first row of the new group opens it to its longer
        # words, and the page is kept for the drawing beside it.
        row = re.match(r"(.+) at (\d+)$", first or "")
        check(row is not None and placed is not None, "no first row to press: %r, %r" % (first, placed))

        if row and placed:
            sw, sh, _ = R.parse_ppm(guest.screendump())
            mark = len(guest.seen)
            guest.mouse_to(*R._to_tablet(int(placed.group(1)) + 230 + 26 + 120,
                                         int(placed.group(2)) + int(row.group(2)) + 14, sw, sh))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.15)
            guest.mouse_button(False)
            pages["row"] = said("welcome: row ", mark, 10)
            shot("whatsnew-row")

            # And the rest of the page, Under the hood and Earlier, for the
            # drawing beside it.
            if keep:
                guest.sendkey("pgdn")
                shot("whatsnew-earlier")

    finally:
        guest.close()

    # W4: by itself, as the desktop starts. Five boots side by side, each
    # on a copy of the disk, Welcome's settings written first as a /Home
    # would hold them.
    starting, own_disks = threading.Lock(), []

    def desktop(welcome_prefs, items_empty, expect, then=None, files=(), start="wm"):
        # The harness boots with `opt/kosmos/welcome=off`; these boots are
        # the ones that want it on.
        board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"

        # A guest reads the module's arguments as it starts, so one at a time.
        with starting:
            saved = getattr(R, board)
            own = "%s.%d" % (disk, len(own_disks))
            own_disks.append(own)
            shutil.copyfile(disk, own)
            setattr(R, board, R.without_word(saved, "welcome"))

            try:
                g = WA.with_disk(image, own)
            finally:
                setattr(R, board, saved)

        try:
            g.wait_for("kosmos> ", "a prompt")
            g.type('fs.write("/Home/Preferences/welcome", %s)' % welcome_prefs)
            g.wait_for("kosmos> ", "a prompt")
            if items_empty:
                g.type('fs.write("/Home/Preferences/startup", { items = {} })')
                g.wait_for("kosmos> ", "a prompt")
            for path, value in files:
                g.type('fs.write("/Home/Preferences/%s", %s)' % (path, value))
                g.wait_for("kosmos> ", "a prompt")
            mark = len(g.seen)
            g.type(start)
            deadline = time.monotonic() + 90

            while time.monotonic() < deadline:
                g._read_available()
                if expect in g.seen[mark:]:
                    break
                time.sleep(0.2)

            time.sleep(4.0)
            g._read_available()
            if then:
                then(g, mark)
            return g.seen[mark:]
        finally:
            g.close()

    set_up = {}

    # *Set up this machine*, on a new /Home's first page: the layout chosen
    # from its menu and typed in the field, a city searched and chosen in
    # its sheet, the password's sheet asked for; then the page left and come
    # back to, without the group.
    def set_the_machine_up(g, since):
        def line(pattern, mark, seconds=15):
            deadline = time.monotonic() + seconds

            while time.monotonic() < deadline:
                g._read_available()
                m = re.search(pattern, g.seen[mark:])
                if m:
                    return m
                time.sleep(0.2)
            return None

        def picture(name):
            if keep:
                sw, sh, rgb = R.parse_ppm(g.screendump())
                base, ext = os.path.splitext(keep)
                with open("%s-%s%s" % (base, name, ext or ".png"), "wb") as f:
                    f.write(WA.png(sw, sh, rgb))

        sw, sh, _ = R.parse_ppm(g.screendump())
        placed = re.findall(r"wm: window Welcome at (-?\d+),(-?\d+) ", g.seen)[-1]
        wx, wy = int(placed[0]), int(placed[1])
        at = line(r"welcome: set up at keyboard (\d+),(\d+); try (\d+),(\d+); zone (\d+),(\d+); "
                  r"password (\d+),(\d+)", since)
        set_up["groups"] = line(r"welcome: page welcome, 3 groups", since)
        set_up["places"] = at

        if not at:
            return

        kx, ky, tx, ty, zx, zy, px, py = (int(n) for n in at.groups())

        def press(x, y):
            g.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
            time.sleep(0.3)
            g.mouse_button(True)
            time.sleep(0.12)
            g.mouse_button(False)
            time.sleep(0.8)

        picture("setup")
        mark = len(g.seen)
        press(kx, ky)
        picture("setup-keyboard")
        press(kx, ky + MENU_FIRST + MENU_ROW)
        set_up["layout"] = line(r"welcome: keyboard es chosen", mark)
        press(tx, ty)
        g.sendkey("semicolon")            # the key right of L, which Spanish types as n with a tilde
        time.sleep(0.8)
        picture("setup-typed")

        mark = len(g.seen)
        press(zx, zy)
        set_up["cities"] = line(r"welcome: the cities", mark)
        for ch in "montev":
            g.sendkey(ch)
        time.sleep(0.8)
        picture("setup-cities")
        press(CHOOSE_X, CHOOSE_Y)
        set_up["zone"] = line(r"welcome: time zone America/Montevideo\r?\n", mark)
        set_up["kept"] = line(r"welcome: set up: America/Montevideo, chosen", mark)
        picture("setup-zone")

        mark = len(g.seen)
        press(px, py)
        set_up["password"] = line(r"welcome: the password sheet asked for", mark)
        picture("setup-password")
        press(CANCEL_X - wx, CANCEL_Y - wy)
        set_up["cancelled"] = line(r"wm: no password set", mark)
        time.sleep(1.0)
        mark = len(g.seen)
        g.sendkey("ctrl-2")
        line(r"welcome: page desktop", mark)
        g.sendkey("ctrl-1")
        set_up["gone"] = line(r"welcome: page welcome, 2 groups", mark)
        picture("setup-gone")

    # Preferences' own city list, the same one: a city searched and pressed.
    def city_in_preferences(g, since):
        sw, sh, rgb = R.parse_ppm(g.screendump())
        if keep:
            with open(os.path.splitext(keep)[0] + "-preferences.png", "wb") as f:
                f.write(WA.png(sw, sh, rgb))

        def press(x, y):
            g.mouse_to(*R._to_tablet(x, y, sw, sh))
            time.sleep(0.3)
            g.mouse_button(True)
            time.sleep(0.12)
            g.mouse_button(False)
            time.sleep(0.8)

        press(*PREFS_FIELD)
        for ch in "cairo":
            g.sendkey(ch)
        time.sleep(0.8)
        press(*PREFS_FIRST)
        time.sleep(1.5)
        g._read_available()

    with ThreadPoolExecutor(5) as boots:
        new_home, updated, off, found, in_prefs = (b.result() for b in [
            boots.submit(desktop, "{}", True, "welcome: seen up to ", set_the_machine_up),
            boots.submit(desktop, '{ seen = "0.12.240" }', True, "welcome: seen up to "),
            boots.submit(desktop, '{ startup = false }', True, "loading: Astra is up"),
            boots.submit(desktop, "{}", True, "welcome: set up: ", None,
                         (("clock", '{ zone = "Europe/Madrid" }'),
                          ("timesync", '{ zone = "Europe/Madrid" }'))),
            boots.submit(desktop, '{ startup = false }', True, "wm: window Preferences at", city_in_preferences,
                         (("clock", '{ zone = "Europe/Madrid", auto_zone = false }'),),
                         "wm preferences:datetime")])

    check("welcome: set up: Europe/Madrid, from the network" in found,
          "a zone the network gave was not said to be:\n" + found[-800:])
    check(re.search(r"preferences: time zone Africa/Cairo\r?\n", in_prefs),
          "Preferences did not keep the city searched and pressed:\n" + in_prefs[-800:])

    for name, what in (("groups", "a new machine's first page has no third group"),
                       ("places", "the setup rows were not drawn"),
                       ("layout", "Spanish was not chosen from the keyboard's menu"),
                       ("cities", "the time zone's cities did not open"),
                       ("zone", "Montevideo was not kept"),
                       ("kept", "the row did not show the city as chosen by hand"),
                       ("password", "Set Password did not ask for the sheet"),
                       ("cancelled", "the password's sheet was not cancelled"),
                       ("gone", "the group was still there after the page was left")):
        check(set_up.get(name) is not None, what + ":\n" + new_home[-800:])
    check("wm: Welcome at login, on welcome" in new_home
          and re.search(r"welcome: open on welcome, Kosmos 0\.\S+, by itself", new_home)
          and "welcome: seen up to 0." in new_home,
          "a new /Home did not open Welcome by itself on its first page and count it met:\n"
          + new_home[-800:])

    check("wm: Welcome at login, on whatsnew" in updated
          and re.search(r"welcome: page whatsnew, 0 groups, \d+ versions", updated),
          "an update did not open Welcome by itself on What's new:\n" + updated[-800:])

    # With no Startup items, the desktop being up is the loader's last line.
    check("loading: Astra is up" in off and "Welcome at login" not in off
          and "welcome: open on" not in off,
          "Show at Startup off and Welcome opened anyway, or the desktop did not start:\n"
          + off[-800:])

    want = versions_in_tree()

    check(pages.get("welcome") == "2 groups", "Welcome's page was not its file's two groups: %r"
          % pages.get("welcome"))
    check(pages.get("desktop") == "4 groups", "The desktop was not its file's four groups: %r"
          % pages.get("desktop"))
    check(pages.get("ideas") == "1 groups", "How Kosmos works was not its file's one group: %r"
          % pages.get("ideas"))
    apps = re.match(r"(\d+) groups, (\d+) applications, (\d+) described", pages.get("apps") or "")
    check(apps is not None and int(apps.group(1)) >= 4,
          "Applications did not list the menu's sections: %r" % pages.get("apps"))
    # W3: every row's words from its application's own `kosmos: about`,
    # which /bin carries.
    check(apps is not None and int(apps.group(2)) >= 20 and apps.group(2) == apps.group(3),
          "not every application said what it is from its about line: %r" % pages.get("apps"))
    expect = grouped_on_the_mac(last_seen)
    got = re.match(r"0 groups, (\d+) versions, (.+), (\d+) earlier groups$", pages.get("whatsnew") or "")
    check(got is not None and int(got.group(1)) == want,
          "What's new did not read the %d versions the changes files have: %r"
          % (want, pages.get("whatsnew")))
    check(got is not None and got.group(2) == expect and int(got.group(3)) >= 1,
          "What's new since %s was not %s, then earlier days: %r"
          % (last_seen, expect, pages.get("whatsnew")))
    check((pages.get("row") or "").endswith(" opened") and pages["row"].startswith(row.group(1) if row else "?"),
          "a press on the first row did not open it: %r" % pages.get("row"))
    check((pages.get("seen") or "").startswith("0."), "opening What's new did not count them seen: %r"
          % pages.get("seen"))

    if fails:
        print("FAIL: %d of %d checks on Welcome:\n  %s" % (len(fails), checks, "\n  ".join(fails)))
        return 1

    print("PASS: %d checks on Welcome (opened on its first page with the version; Welcome, The "
          "desktop and How Kosmos works from their files; Applications from the menu, %s; What's "
          "new, %d versions, since %s %s, its first row opened; counted seen; by itself on a new Home, after an update, not when "
          "turned off)" % (checks, pages.get("apps"), want, last_seen, expect))
    return 0


if __name__ == "__main__":
    sys.exit(main())

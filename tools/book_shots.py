#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Kosmos Book's pictures: every application the book names, one at a
time, on the desktop a machine starts with, and the whole desktop with many
of them open.

Diego, 29 November 2026: "i do want recent screenshots of every app that is
mentioned in the book with the night theme", "make sure you grab new
screenshots for the desktop and all the apps as they havve changed a lot
the last days".

One boot of the x86-64 system with a /Home made from the install
(`installed.pairs`, from an empty home: nothing of anybody's own), so the
applications kept on the disk - Music, Video, JetSki - are there.
The desktop is started whole, as a machine starts it; then each application is launched,
the window the window manager says it opened is cropped out of a
screendump, and its process is ended before the next. The desktop picture
is taken last, `tile` arranging a set of them.

Games are left out: their data is a person's own copy (`book/OUTLINE.md`).

    make x86-build && make ARCH=x86_64 apps
    python3 tools/book_shots.py build/x86_64/kosmos.elf --out build/book-shots

Writes OUT/<program>.png for each application, OUT/desktop.png, and
prints what it could not take.
"""

import argparse
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import run_screenshot                                         # noqa: E402
from run_screenshot import Guest, Failure, PROMPT, parse_ppm   # noqa: E402
import run_gallery as G                                       # noqa: E402

# Four gigabytes: JetSki's WebKit beside the rest.
if "-m" in run_screenshot.X86_ARGS:
    run_screenshot.X86_ARGS[run_screenshot.X86_ARGS.index("-m") + 1] = "4G"

# **The desktop a machine starts with**, not the suites': the harness gives
# every guest `opt/kosmos/bar=top` and `look=endeavour`, the suites having been written against
# the bar at the top, and the pictures came out with it (Diego, 29 November
# 2026: "all screenshtots are taken using the wrong desktop layout", "the
# default desktop is astra, with the new starlight theme and bottom centred
# bar and floating dock"). So the boot line says nothing about the bar, the
# desktop is started whole with `wm`, and the look is the default one
# unless `--look` names another.
for _word in ("name=opt/kosmos/bar,string=top", "name=opt/kosmos/look,string=endeavour"):
    if _word in run_screenshot.X86_ARGS:
        _at = run_screenshot.X86_ARGS.index(_word)
        del run_screenshot.X86_ARGS[_at - 1:_at + 1]

# The Mac serves the book here, for JetSki to show: QEMU's user network
# reaches the host as 10.0.2.2.
WEB = 8792

# What to open, as (program, its picture's name). The book's own list
# (`book/using/applications.html`), in its order.
APPS = [
    ("tracker", "tracker"), ("terminal", "terminal"),
    ("texteditor:/Temporary/Grooves.md", "texteditor"),
    ("writer:/Temporary/Gallery.write", "writer"),
    ("pdfview", "pdfview"), ("preview", "preview"), ("mail", "mail"),
    ("JetSki:http://10.0.2.2:%d/book/index.html" % WEB, "jetski"), ("maps", "maps"), ("assistant", "xavier"),
    ("automations", "automations"), ("calc", "calc"), ("shortcuts", "shortcuts"),
    ("photo:/Home/Pictures/kosmos-nebula.jpg", "photo"), ("camera", "camera"),
    ("Music", "music"), ("Video", "video"), ("groove:--play", "groove"),
    ("cafesa3d:--rendered", "cafesa3d"), ("sketch", "sketch"), ("mixer", "mixer"),
    ("sysmon", "sysmon"), ("machine", "machine"), ("about", "about"),
    ("logview", "logview"), ("drives", "drives"), ("packages", "packages"),
    ("passwords", "passwords"), ("servers", "servers"), ("sandboxes", "sandboxes"),
    ("llmmon", "llmmon"), ("preferences", "preferences"), ("network", "network"),
    ("scheduler", "scheduler"), ("launcheredit", "launcheredit"),
    ("ide:/Kosmos/Libraries/files.lua", "ide"), ("gallery", "gallery"),
    ("hello-win", "hello-win"), ("sysbench", "sysbench"),
    ("notifications", "notifications"), ("launchpad", "launchpad"),
    ("fractal", "fractal"),
    ("solar", "solar"), ("plasma", "plasma"), ("blocks", "blocks"),
]

# Seconds to let an application finish its first picture, where the
# default is not enough under QEMU: WebKit loading a page, a ray tracer,
# terrain.
SETTLE = {"jetski": 120, "cafesa3d": 45, "maps": 30, "ide": 20,
          "writer": 20, "music": 20, "video": 20, "mail": 20}

# The desktop picture's windows.
DESKTOP = ["tracker", "terminal", "sysmon", "maps", "cafesa3d:--rendered",
           "ide:/Kosmos/Libraries/files.lua", "groove:--play", "writer:/Temporary/Gallery.write",
           "calc", "machine", "solar", "Music"]

LOOK = (
    'local theme = use("/Kosmos/Libraries/theme.lua")\n'
    'local themes = use("/Kosmos/Libraries/themes.lua")\n'
    'local look = theme.read(themes.%s, "dark")\n'
    'local colours = {}\n'
    'for _, k in ipairs(theme.tokens) do colours[k] = look[k] end\n'
    'local r = fs.send("/Running/wm", { type = "theme", palette = colours })\n'
    'print("BOOKNIGHT " .. tostring(r and r.ok))\n')

# Every window that is not chrome or the Deskbar: its process named, for
# the shell's `kill`, and the window closed with the window manager.
CLEAR = (
    'local left, pids = 0, {}\n'
    'for _, x in ipairs((use("/Kosmos/Libraries/wmproto.lua").windows() or {}).windows or {}) do\n'
    '  if not x.chrome and x.title ~= "Deskbar" then\n'
    '    left = left + 1\n'
    '    if x.pid then pids[#pids + 1] = tostring(x.pid) end\n'
    '    fs.send("/Running/wm", { type = "close", window = x.handle })\n'
    '  end\n'
    'end\n'
    'print("BOOKCLEAR " .. left .. " PIDS " .. table.concat(pids, " ") .. " .")\n')

WINDOW = re.compile(r"wm: window (.+?) at (-?\d+),(-?\d+) (\d+)x(\d+)")
IGNORE = {"Deskbar", "desktop", "nil", "window", "tip", "Notifications"}

# The desktop's picture in every capture, brighter than the dark looks'
# windows so that they stand apart from it (Diego, 1 December 2026: "the background is
# dark and the apps are dark", "lets use the new Bands wallpaper"). Carried
# on the disk, so it needs nothing in the system's image.
WALLPAPER = os.path.join(ROOT, "docs/wallpapers/kosmos-bands.jpg")
WALLPAPER_AT = "/Home/Pictures/kosmos-bands.jpg"


SETTINGS = """-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Makes `/Home/Preferences` on a new disk (`tools/book_shots.py`).
use("/Kosmos/Libraries/prefs.lua").open("shots", {}):set{ made = true }
print("shots" .. "-ready")
"""
SETTINGS_AT = "/Home/setup.lua"


def home_disk(apps, extra=()):
    import scratch
    import installed

    work = scratch.directory("book-shots-home")
    empty = os.path.join(work, "empty-home")
    os.makedirs(empty, exist_ok=True)
    pairs = installed.pairs("x86_64", empty, apps)

    setup = os.path.join(work, "setup.lua")
    with open(setup, "w") as f:
        f.write(SETTINGS)

    pairs += ["%s:%s" % (setup, SETTINGS_AT),
              "%s:/Home/Pictures/kosmos-nebula.jpg" % os.path.join(ROOT, "assets/wallpapers/kosmos-nebula.jpg"),
              "%s:/Home/Pictures/kosmos-orbit.jpg" % os.path.join(ROOT, "assets/wallpapers/kosmos-orbit.jpg")]
    if os.path.exists(WALLPAPER):
        pairs.append("%s:%s" % (WALLPAPER, WALLPAPER_AT))
    pairs += list(extra)
    total = sum(os.path.getsize(p.split(":", 1)[0]) for p in pairs)
    disk = os.path.join(work, "home.img")
    subprocess.run([os.path.join(ROOT, "build/host/lua"), os.path.join(ROOT, "tools/kfs.lua"),
                    "create", disk, str(total // (1 << 20) + 300)] + pairs,
                   check=True, capture_output=True, cwd=ROOT)
    run_screenshot.X86_ARGS += ["-drive", "file=%s,format=raw,if=none,id=disk" % disk,
                                "-device", "virtio-blk-pci,drive=disk"]


def paper(session, path=WALLPAPER_AT):
    """The desktop's picture set to `path`; nothing for an empty one."""
    if not path:
        return
    session.put(('local r = fs.send("/Running/wm", { type = "wallpaper", path = %r }) '
                 'print("BOOKPAPER " .. tostring(r and r.ok) .. " " .. tostring(r and r.error))'
                 % path).replace("'", '"').encode(), "/Temporary/paper.lua")
    said = session.run("/Temporary/paper.lua").decode(errors="replace")
    if "BOOKPAPER true" not in said:
        raise Failure("the wallpaper %s was not set: %s" % (path, said.strip()))


def wear(session, look):
    """The desktop in `look`; nothing for the default."""
    if not look:
        return
    session.put((LOOK % look).encode(), "/Temporary/look.lua")
    said = session.run("/Temporary/look.lua").decode(errors="replace")
    if "BOOKNIGHT true" not in said:
        raise Failure("the look %s was not taken: %s" % (look, said.strip()))


def launch(program):
    """A line for the prompt that asks the running window manager to start
    `program`, `name:args` as `wm` takes it."""
    name, _, rest = program.partition(":")
    return ('local r = fs.send("/Running/wm", { type = "launch", program = %r%s }) '
            'print("launched " .. tostring(r and r.ok) .. " " .. tostring(r and r.error))'
            % (name, (", args = %r" % rest) if rest else "")).replace("'", '"')


def start(session, program):
    """`program` started by the running window manager; what it answered."""
    session.put(launch(program).encode(), "/Temporary/launch.lua")
    said = session.run("/Temporary/launch.lua").decode(errors="replace").strip()
    return "" if "launched true" in said else said


def clear(session):
    """Every application ended, and the screen given time to redraw."""
    for _ in range(10):
        said = session.run("/Temporary/clear.lua").decode(errors="replace")
        if "BOOKCLEAR 0" in said:
            break
        found = re.search(r"PIDS ([\d ]*) \.", said)
        for pid in sorted(set((found.group(1) if found else "").split())):
            session.run("kill " + pid)
        time.sleep(2)
    else:
        print("still open: " + said.strip(), file=sys.stderr, flush=True)
    time.sleep(3)


def crop(rgb, width, height, box):
    x0, y0, x1, y1 = (max(0, box[0]), max(0, box[1]), min(width, box[2]), min(height, box[3]))
    out = bytearray()

    for y in range(y0, y1):
        out += rgb[(y * width + x0) * 3:(y * width + x1) * 3]

    return x1 - x0, y1 - y0, bytes(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("--out", default="build/book-shots")
    ap.add_argument("--apps", default="build/user-x86_64/apps")
    ap.add_argument("--only", default="", help="comma-separated pictures' names")
    ap.add_argument("--settle", type=int, default=12)
    ap.add_argument("--look", default="", help="a look to wear instead of the default, e.g. night")
    ap.add_argument("--wallpaper", default=WALLPAPER_AT,
                    help="the desktop's picture; empty for the look's own")
    args = ap.parse_args()

    only = set(filter(None, args.only.split(",")))
    todo = [a for a in APPS if not only or a[1] in only]
    os.makedirs(args.out, exist_ok=True)

    home_disk(args.apps)
    web = subprocess.Popen([sys.executable, "-m", "http.server", str(WEB), "--bind", "127.0.0.1",
                            "--directory", ROOT], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    telnet = G.with_telnet()
    guest = Guest(args.image, 300)
    missed = []

    def save(name, w, h, rgb):
        with open(os.path.join(args.out, name + ".png"), "wb") as f:
            f.write(G.png(w, h, rgb))
        print("wrote %s.png (%dx%d)" % (name, w, h), flush=True)

    def pump(seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            time.sleep(0.5)
            guest._read_available()

    try:
        guest.wait_for(PROMPT, "reached a shell")
        width, height = 1920, 1080

        guest.type("run " + SETTINGS_AT)
        guest.wait_for("shots-ready", "made the preferences folder")
        guest.type('fs.write("/Home/Preferences/startup", { items = {} }) '
                   'fs.write("/Temporary/Grooves.md", "' + G.NOTE + '") '
                   'print("book" .. "-ready")')
        guest.wait_for("book-ready", "emptied the login set")
        guest.type('fs.write("/Temporary/mkwrite.lua", [[' + G.WRITE + ']]) '
                   'print("write" .. "-ready")')
        guest.wait_for("write-ready", "written Write's program")
        guest.type("run /Temporary/mkwrite.lua")
        guest.wait_for("write-made", "made Write's page")
        guest.type("wm")
        guest.wait_for("wm: the dock at", "the desktop and its dock")

        import run_servers as S
        session = S.connect(telnet)
        session.put(CLEAR.encode(), "/Temporary/clear.lua")
        wear(session, args.look)
        paper(session, args.wallpaper)
        pump(5)

        for program, name in todo:
            mark = len(guest.seen)
            said = start(session, program)
            if said:
                print("%s: %s" % (name, said), flush=True)
            box, end = None, time.monotonic() + 120

            while box is None and time.monotonic() < end:
                pump(1)
                for m in WINDOW.finditer(guest.seen[mark:]):
                    if m.group(1) not in IGNORE and not m.group(1).startswith("menu"):
                        box = tuple(int(v) for v in m.groups()[1:])
                        title = m.group(1)
                        break

            if box is None:
                missed.append(name)
                print("no window for %s; the machine said:\n%s" % (name, "\n".join(
                    guest.seen[mark:].replace("\r", "").splitlines()[-25:])), file=sys.stderr, flush=True)
                clear(session)
                continue

            pump(SETTLE.get(name, args.settle))
            # The window may have moved or grown after it opened: the last
            # line for that title is where it is now.
            for m in WINDOW.finditer(guest.seen[mark:]):
                if m.group(1) == title:
                    box = tuple(int(v) for v in m.groups()[1:])

            guest.mouse_to((width - 30) * G.ABS // width, (height - 30) * G.ABS // height)
            pump(1.5)
            w_, h_, rgb = parse_ppm(guest.screendump())
            x, y, w, h = box
            save(name, *crop(rgb, w_, h_, (x - 28, y - 28, x + w + 28, y + h + 36)))
            clear(session)

        if not only or "desktop" in only:
            for program in DESKTOP:
                start(session, program)
            start(session, "tile:%d" % len(DESKTOP))
            end = time.monotonic() + 300
            while "tile: " not in guest.seen[-20000:] and time.monotonic() < end:
                pump(1)
            pump(40)
            guest.mouse_to((width - 30) * G.ABS // width, (height - 30) * G.ABS // height)
            pump(2)
            w_, h_, rgb = parse_ppm(guest.screendump())
            save("desktop", w_, h_, rgb)

    except Failure as why:
        print("\nFAIL: %s" % why, file=sys.stderr)
        print("\n".join(guest.seen.replace("\r", "").splitlines()[-40:]), file=sys.stderr)
        return 1
    finally:
        guest.close()
        web.kill()

    if missed:
        print("missed: " + ", ".join(missed))
    return 0


if __name__ == "__main__":
    sys.exit(main())

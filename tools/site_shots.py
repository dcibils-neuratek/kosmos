#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The website's pictures: scenes of Kosmos being used, rather than one
application at a time or everything tiled at once.

Diego, 29 November 2026, of the first website: "the screenshot is bad as it
has all the apps overlapping", "Show screenshot for real apps", "Multimedia
capabilities", "Real browser browsing real Pages".

So each scene opens a few applications on real content - JetSki on pages
from the internet (QEMU's user network reaches it), Video playing a film,
Maps on a city, Cafesa3D's render - places each window where the scene
says with the window manager's `move`, and keeps either the whole screen
or one window.

The machine is the one `book_shots.py` boots: x86-64, 4 GB, a /Home made
from the install and nothing of anybody's own, on the desktop a machine
starts with: Astra in Starlight, the bar centred at the foot, floating.

    make x86-build && make ARCH=x86_64 apps
    python3 tools/site_shots.py build/x86_64/kosmos.elf --out build/site-shots

    --only desktop,browser-wiki    takes only those scenes
    --film FILE                    the film Video plays (a public one)

Writes OUT/<scene>.png and prints what it could not take.
"""

import argparse
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import book_shots as B                                        # noqa: E402  (sets 4 GB)
import run_screenshot                                         # noqa: E402
from run_screenshot import Guest, Failure, PROMPT, parse_ppm   # noqa: E402
import run_gallery as G                                       # noqa: E402

FILM = "/Home/Videos/film.mp4"

# A scene: what opens, where its window goes (x, y; None leaves it where
# the window manager put it), how long it settles, and what is kept -
# "screen", or the title of one window.
SCENES = [
    {"name": "browser-wiki", "settle": 150, "keep": "window", "windows": [
        ("JetSki:https://en.wikipedia.org/wiki/Operating_system", 120, 70, 1280, 860)]},
    {"name": "browser-github", "settle": 150, "keep": "window", "windows": [
        ("JetSki:https://github.com/torvalds/linux", 120, 70, 1280, 860)]},
    {"name": "browser-lua", "settle": 150, "keep": "window", "windows": [
        ("JetSki:https://www.lua.org/", 120, 70, 1280, 860)]},
    {"name": "video", "settle": 8, "keep": "window", "windows": [
        ("Video:" + FILM, 200, 90, None, None)]},
    {"name": "media", "settle": 40, "keep": "window", "windows": [
        ("groove:--play", 40, 60, None, None)]},
    {"name": "render", "settle": 240, "keep": "screen", "windows": [
        ("cafesa3d:--rendered", 120, 70, None, None)]},
    {"name": "flight", "settle": 90, "keep": "window", "windows": [("flight", 120, 70, None, None)]},
    {"name": "work", "settle": 30, "keep": "screen", "windows": [
        ("writer:/Temporary/Gallery.write", 30, 56, 930, 990),
        ("ide:/Kosmos/Libraries/files.lua", 985, 56, 905, 990)]},
    {"name": "book", "settle": 120, "keep": "window", "windows": [
        ("book:system/architecture", 120, 70, 1280, 860)]},
    {"name": "system", "settle": 25, "keep": "screen", "windows": [
        ("sysmon", 60, 70, None, None), ("machine", 1000, 70, None, None),
        ("packages", 700, 560, None, None)]},
    # The desktop last: by then JetSki has loaded pages and is quick to
    # draw one, where first it was caught at "Loading 0%". The film is
    # given a size, since a 1080p one opens as large as the screen.
    {"name": "desktop", "settle": 150, "keep": "screen", "windows": [
        ("JetSki:https://en.wikipedia.org/wiki/BeOS", 40, 56, 1040, 760),
        ("Video:" + FILM, 980, 300, 900, 560),     # its foot above the dock
    ]},
]


def place(title, x, y, w=None, h=None):
    """A Lua line moving, sizing and raising the window called `title`;
    it prints SIZED when the window took the size asked."""
    size = ('local r = fs.send("/Running/wm", {type="resize", window=w.handle, w=%d, h=%d}) '
            'if r and r.ok then print("SIZED") end ' % (w, h)) if w else ""
    return ('for _, w in ipairs((use("/Kosmos/Libraries/wmproto.lua").windows() or {}).windows or {}) do '
            'if w.title == %s then %sfs.send("/Running/wm", {type="move", window=w.handle, x=%d, y=%d}) '
            'fs.send("/Running/wm", {type="raise", window=w.handle}) end end print("placed") '
            % (lua_string(title), size, x, y))


def lua_string(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("--out", default="build/site-shots")
    ap.add_argument("--apps", default="build/user-x86_64/apps")
    ap.add_argument("--only", default="")
    ap.add_argument("--film", default="")
    ap.add_argument("--look", default="", help="a look instead of the default")
    ap.add_argument("--wallpaper", default=B.WALLPAPER_AT,
                    help="the desktop's picture; empty for the look's own")
    args = ap.parse_args()

    only = set(filter(None, args.only.split(",")))
    todo = [s for s in SCENES if not only or s["name"] in only]
    os.makedirs(args.out, exist_ok=True)

    if args.film:
        run_screenshot_pairs = ["%s:%s" % (os.path.abspath(args.film), FILM)]
    else:
        run_screenshot_pairs = []
    B.home_disk(args.apps, extra=run_screenshot_pairs)

    telnet = G.with_telnet()
    guest = Guest(args.image, 300)
    missed = []

    def pump(seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            time.sleep(0.5)
            guest._read_available()

    try:
        guest.wait_for(PROMPT, "reached a shell")
        width, height = 1920, 1080

        guest.type("run " + G.FLIGHT + "/setup.lua")
        guest.wait_for("flight-ready", "written Flight's settings")
        guest.type('fs.write("/Home/Preferences/startup", { items = {} }) print("site" .. "-ready")')
        guest.wait_for("site-ready", "emptied the login set")
        guest.type('fs.write("/Temporary/mkwrite.lua", [[' + G.WRITE + ']]) '
                   'print("write" .. "-ready")')
        guest.wait_for("write-ready", "written Write's program")
        guest.type("run /Temporary/mkwrite.lua")
        guest.wait_for("write-made", "made Write's page")
        guest.type("wm")
        guest.wait_for("wm: the dock at", "the desktop and its dock")

        import run_servers as S
        session = S.connect(telnet)
        session.put(B.CLEAR.encode(), "/Temporary/clear.lua")
        B.wear(session, args.look)
        B.paper(session, args.wallpaper)
        pump(5)

        for scene in todo:
            titles = []
            sized = {}
            for program, x, y, ww, wh in scene["windows"]:
                mark = len(guest.seen)
                said = B.start(session, program)
                if said:
                    print("%s: %s" % (program, said), flush=True)
                title, end = None, time.monotonic() + 120
                while title is None and time.monotonic() < end:
                    pump(1)
                    for m in B.WINDOW.finditer(guest.seen[mark:]):
                        if m.group(1) not in B.IGNORE and not m.group(1).startswith("menu"):
                            title = m.group(1)
                            break
                if title is None:
                    print("no window for %s" % program, file=sys.stderr, flush=True)
                    continue
                pump(3)
                # The title it has now: JetSki's becomes its page's.
                for m in B.WINDOW.finditer(guest.seen[mark:]):
                    if m.group(1) not in B.IGNORE and not m.group(1).startswith("menu"):
                        title = m.group(1)
                titles.append((title, x, y))
                session.put(place(title, x, y, ww, wh).encode(), "/Temporary/place.lua")
                if "SIZED" in session.run("/Temporary/place.lua").decode(errors="replace"):
                    sized[title] = (x, y, ww, wh)

            if not titles:
                missed.append(scene["name"])
                B.clear(session)
                continue

            pump(scene["settle"])
            # Raised again in the scene's order, the first on top, and the
            # pointer put out of the way.
            # The windows' titles again, now the pages have loaded.
            for title, x, y in reversed(titles):
                session.put(place(title, x, y).encode(), "/Temporary/place.lua")
                session.run("/Temporary/place.lua")
            guest.mouse_to((width - 30) * G.ABS // width, (height - 30) * G.ABS // height)
            pump(3)
            w_, h_, rgb = parse_ppm(guest.screendump())

            if scene["keep"] == "window":
                box = sized.get(titles[0][0])
                if box is None:
                    for m in B.WINDOW.finditer(guest.seen):
                        if m.group(1) == titles[0][0]:
                            box = tuple(int(v) for v in m.groups()[1:])
                x, y, w, h = box
                w_, h_, rgb = B.crop(rgb, w_, h_, (x - 24, max(36, y - 24), x + w + 24, y + h + 32))

            with open(os.path.join(args.out, scene["name"] + ".png"), "wb") as f:
                f.write(G.png(w_, h_, rgb))
            print("wrote %s.png (%dx%d) - %s" % (scene["name"], w_, h_,
                                                 ", ".join(t for t, _, _ in titles)), flush=True)
            B.clear(session)

    except Failure as why:
        print("\nFAIL: %s" % why, file=sys.stderr)
        print("\n".join(guest.seen.replace("\r", "").splitlines()[-40:]), file=sys.stderr)
        return 1
    finally:
        guest.close()

    if missed:
        print("missed: " + ", ".join(missed))
    return 0


if __name__ == "__main__":
    sys.exit(main())

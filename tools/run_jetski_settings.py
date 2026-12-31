#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""JetSki's start page and Settings S2-S4 (`docs/webkit.md`, *The start
page* and *Settings*; `roadmap.md`, *A daily driver* 3).

A /Home with no Favorites folder, JetSki's settings saying its home page is
`about:start`, a site already allowed past blocking (`example.org`) and one
allowed cross-site cookies (`mail.example`). A probe started with the
desktop opens JetSki with nothing named. Then:

1. **The seed**: the 23 top sites made favorites, once, and the start page
   showing them as 23 tiles.
2. **Edit and Add a favorite**: Edit gives an *Add a favorite* tile; the
   suite's page typed into it becomes a favorite and a tile; Done.
3. **A tile opens its page** in the tab: the page's title said.
4. **A new tab is the start page**, Control-T, with the 24.
5. **The right button on a tile**, *Remove from favorites*: the file to
   the Trash, 23 tiles again.
6. **Settings' History**: days kept said; *Clear...* asks which days, and
   *Every day* lets them all go.
7. **Settings' Privacy and Ad Blocking**: the allowed site and the cookie
   site listed; *Remove* on the first puts blocking back on for it.

After the run the disk is read: History holds no day, Favorites 23 files,
the Trash the one removed, and `allowed` no longer names example.org.

Controls: `KOSMOS_JETSKI_SETTINGS_BREAK=noclear` clears nothing, and
`=noseed` makes no favorites; the suite must fail with either.

Usage: run_jetski_settings.py IMAGE [APPS]
"""

import http.server
import os
import re
import shutil
import socketserver
import struct
import subprocess
import sys
import threading
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import jetski_files                                         # noqa: E402
import scratch                                              # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
APPS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "build", "user-x86_64", "apps")
WORK = scratch.directory("jetski-settings")
HOME_DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
BROKEN = os.environ.get("KOSMOS_JETSKI_SETTINGS_BREAK")

CONTROLS = {
    "noclear": [("J.FAV.history.forget_from(from or \"0000-00-00\")", "0")],
    "noseed": [("if J.PRIVATE.on or fs.getattr(lib.DIR) then return false end",
                "if true then return false end")],
}

# A page of several sheets, with a ground printed only when asked, and one
# that prints itself.
LINES = b"".join(b"<p>Line %d of the printed page, walrus%d, with enough words after it to cross the paper "
                 b"and wrap onto a second line of the sheet.</p>" % (n, n) for n in range(1, 61))

PAGES = {
    "/print.html": b"<!doctype html><html><head><title>Page P</title><style>"
                   b"h1 { background: #1040c0; color: #fff; padding: 30px; }</style></head>"
                   b"<body><h1>Printed heading</h1>" + LINES + b"</body></html>\n",
    "/asks.html": b"<!doctype html><html><head><title>Page Q</title></head><body><h1>Asks</h1>"
                  b"<script>onload = () => setTimeout(() => print(), 300);</script></body></html>\n",
    "/src.html": b"""<!doctype html>
<html lang="en">
<!-- A comment, over
     two lines: a < b & c -->
<head><title>Page S</title>
<style>p { color: #333; }</style></head>
<body class="wide" id=main data-n='1'>
<p>Caf\xc3\xa9 &amp; tea</p>

<script>if (1 < 2 && location.href.indexOf("src.html") < 0) document.title = "RAN";</script>
</body>
</html>
""",
    "/a.html": b"<!doctype html><html><head><title>Page A</title>"
               b"<link rel=icon href=/small.png><link rel=icon href=/line.svg type=image/svg+xml>"
               b"<link rel=apple-touch-icon href=/touch.png></head><body><h1>A</h1></body></html>\n",
}



def png(side, ink):
    """A PNG of one colour, `side` by `side`."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = (b"\0" + bytes(ink) * side) * side
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


# Page A's icons: the touch icon is the one to take, and only once.
TOUCH_INK = (230, 20, 160)
PAGES["/touch.png"] = png(180, TOUCH_INK)
PAGES["/small.png"] = png(16, (20, 200, 60))
ASKED = []

# The colours the source's words are in: tag names, attributes, values, comments.
SOURCE_INKS = {"tags": (0x8a, 0x1f, 0x6b), "attributes": (0x8a, 0x52, 0x00),
               "values": (0x1a, 0x4f, 0xb5), "comments": (0x4f, 0x7a, 0x3a)}

QEMU_KEYS = {":": "shift-semicolon", "/": "slash", ".": "dot", "-": "minus"}

# Started with the desktop: JetSki opened through the window manager, as
# the Deskbar does, with nothing named - so it opens on its home page.
PROBE = """-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- JetSki opened with nothing named, for `tools/run_jetski_settings.py`.
sys.sleep(1000)
fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/JetSki/jetski.lua",
                         args = "", wait = false })
print("SETTINGS opened")
"""


def days_ago(n):
    return time.strftime("%Y-%m-%d", time.gmtime(time.time() - n * 86400))


def day_table(pages):
    return "-- kosmos: table\n{\n" + "".join(
        '  { time = "%s", title = "%s", address = "%s" },\n' % p for p in pages) + "}\n"


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        ASKED.append(self.path)
        body = PAGES.get(self.path)
        if body is None:
            self.send_response(404)
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "image/png" if self.path.endswith(".png") else "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


def last(guest, pattern, since=0):
    """The last match of `pattern` said since `since`, or None."""
    guest._read_available()
    got = list(re.finditer(pattern, guest.seen[since:]))
    return got[-1] if got else None


def until(guest, pattern, what, since=0, seconds=30):
    """A line matching `pattern`, waited for; its match."""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        m = last(guest, pattern, since)
        if m and "\n" in guest.seen[since + m.end():]:
            return m
        time.sleep(0.1)
    raise RuntimeError("never %s: %s" % (what, re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-4:]))


def main():
    built = os.path.join(APPS, "webkit.elf")
    if not os.path.exists(built):
        print("FAIL: no %s - `make ARCH=x86_64 apps` builds it" % built)
        return 1

    image = os.path.join(WORK, "webkit.elf")
    subprocess.run([("x86_64-elf-" if "x86_64" in IMAGE else "aarch64-elf-") + "objcopy",
                    "--strip-debug", built, image], check=True)
    texts = jetski_files.read()
    jetski_files.tried(CONTROLS)
    for old, new in CONTROLS.get(BROKEN, []):
        jetski_files.change(texts, old, new, "the control " + BROKEN)
    files = jetski_files.install(texts, WORK)
    files.append((image, "/Home/System/WebKit/webkit.elf"))
    server = Server(("0.0.0.0", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = "http://10.0.2.2:%d/" % server.server_address[1]
    host = "10.0.2.2:%d" % server.server_address[1]

    def written(name, text):
        path = os.path.join(WORK, name)
        with open(path, "w") as f:
            f.write(text)
        return path

    files += [
        (written("probe.lua", PROBE), "/Home/jetski_settings_probe.lua"),
        (written("startup", '-- kosmos: table\n{ items = { "/Home/jetski_settings_probe.lua" } }\n'),
         "/Home/Preferences/startup"),
        (written("settings", '-- kosmos: table\n{ home = "about:start" }\n'),
         "/Home/Settings/JetSki/settings"),
        (written("allowed", '-- kosmos: table\n{ "example.org" }\n'), "/Home/Settings/Filters/allowed"),
        (written("day1", day_table([("21:30", "Rings of Saturn", "https://planets.example/rings"),
                                    ("18:02", "Inbox", "https://mail.example/")])),
         "/Home/Settings/JetSki/History/" + days_ago(1)),
        (written("day3", day_table([("20:15", "Cassini", "https://news.example/saturn-look"),
                                    ("09:12", "Moons", "https://www.planets.example/moons")])),
         "/Home/Settings/JetSki/History/" + days_ago(3)),
        (written("cookies-allowed", "mail.example\n"), "/Home/Settings/Filters/cookies-allowed"),
    ]
    megabytes = sum(os.path.getsize(src) for src, _ in files) // (1 << 20)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", HOME_DISK, str(megabytes + 32)]
                   + ["%s:%s" % f for f in files], check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = HOME_DISK

    import run_screenshot as R                              # noqa: E402 - after the disk
    board = "X86_ARGS" if R.machine(IMAGE) == "x86_64" else "QEMU_ARGS"
    setattr(R, board, [("1G" if a == "512M" else a) for a in getattr(R, board)]
            + ["-netdev", "user,id=net0", "-device", R.device(IMAGE, "net") + ",netdev=net0",
               "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop"])

    guest = R.Guest(IMAGE, 240)
    fails = []
    window = None
    screen = None

    def press(x, y, button="left"):
        guest.mouse_to(*R._to_tablet(window[0] + x, window[1] + y, screen[0], screen[1]))
        time.sleep(0.3)
        guest.mouse_button(True, button)
        time.sleep(0.15)
        guest.mouse_button(False, button)
        time.sleep(0.3)

    def press_screen(x, y):
        guest.mouse_to(*R._to_tablet(x, y, screen[0], screen[1]))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        time.sleep(0.3)

    def typed(text):
        for c in text:
            guest.sendkey(QEMU_KEYS.get(c, c))
            time.sleep(0.03)

    def tile(line, name):
        m = re.search(r"(?:^|; )%s at (\d+),(\d+)" % re.escape(name), line)
        return (int(m.group(1)), int(m.group(2))) if m else None

    def inked(shot, x0, y0, x1, y1):
        """How many pixels there are in the touch icon's colour."""
        wide, tall, rgb = R.parse_ppm(shot)
        return sum(all(abs(rgb[(y * wide + x) * 3 + k] - TOUCH_INK[k]) < 12 for k in range(3))
                   for y in range(max(0, y0), y1) for x in range(max(0, x0), x1))

    START = r"jetski: start page, Favorites, (\d+) tiles, \d+ columns, edit (\w+) at (\d+),(\d+)([^\r\n]*)"

    try:
        guest.wait_for("SETTINGS opened", "JetSki asked for")
        where = until(guest, r"wm: window JetSki at (\d+),(\d+) (\d+)x(\d+)", "JetSki's window", 0, 120)
        window = tuple(int(v) for v in where.groups())
        sw, sh, _ = R.parse_ppm(guest.screendump())
        screen = (sw, sh)

        # 1. The seed, and the start page.
        start = until(guest, START, "the start page shown", 0, 60)
        seeded = last(guest, r"jetski: the top sites made favorites, (\d+)")
        if not seeded or seeded.group(1) != "23":
            fails.append("the top sites were not made favorites: %s"
                         % (seeded.group(0) if seeded else "nothing said"))
        if start.group(1) != "23":
            fails.append("the start page showed %s tiles, not the 23" % start.group(1))
        time.sleep(1)
        os.makedirs(os.path.join(ROOT, "build", "jetski"), exist_ok=True)
        R.write_png(os.path.join(ROOT, "build", "jetski", "start-page.png"), guest.screendump())

        # 2. Edit, and Add a favorite: the suite's page.
        mark = len(guest.seen)
        press(int(start.group(3)), int(start.group(4)))
        edit = until(guest, START.replace(r"edit (\w+)", r"edit (true)"), "in Edit", mark)
        at = tile(edit.group(5), "Add a favorite")
        if not at:
            raise RuntimeError("Edit gave no Add a favorite tile: " + edit.group(0)[:200])
        mark = len(guest.seen)
        press(*at)
        until(guest, r"jetski: start page, Favorites, [^\r\n]* asks at (\d+),(\d+)",
              "Add a favorite asked", mark)
        time.sleep(0.4)
        typed(base + "a.html")
        mark = len(guest.seen)
        guest.sendkey("ret")
        until(guest, r"jetski: start page, added " + re.escape(base + "a.html") + r" as ",
              "the page added as a favorite", mark)
        filled = until(guest, START, "the start page after the add", mark)
        mark = len(guest.seen)
        press(int(filled.group(3)), int(filled.group(4)))
        done = until(guest, START.replace(r"edit (\w+)", r"edit (false)"), "out of Edit", mark)
        if done.group(1) != "24":
            fails.append("after Add a favorite the start page showed %s tiles, not 24" % done.group(1))
        ours = tile(done.group(5), host)
        if not ours:
            raise RuntimeError("no tile for %s: %s" % (host, done.group(5)[:300]))

        # 3. The tile opens its page here.
        mark = len(guest.seen)
        press(*ours)
        until(guest, r"jetski: start page opens " + re.escape(base + "a.html"), "the tile opened", mark)
        until(guest, r"jetski: title Page A", "Page A shown from its tile", mark, 60)

        # Its icon: fetched, kept, and on its tab.
        until(guest, r"webkit: the icon of " + re.escape(base + "a.html") + r" kept", "Page A's icon kept", mark, 30)
        time.sleep(1)
        if inked(guest.screendump(), window[0], window[1], window[0] + 260, window[1] + 40) < 100:
            fails.append("Page A's icon is not on its tab")

        # 4. A new tab is the start page.
        mark = len(guest.seen)
        guest.sendkey("ctrl-t")
        again = until(guest, START, "a new tab's start page", mark)
        if again.group(1) != "24":
            fails.append("a new tab's start page showed %s tiles, not 24" % again.group(1))

        # 5. The right button: Remove from favorites, to the Trash. The
        # tile has the site's icon.
        ours = tile(again.group(5), host)
        time.sleep(1)
        shot = guest.screendump()
        R.write_png(os.path.join(ROOT, "build", "jetski", "site-icon.png"), shot)
        x, y = window[0] + ours[0], window[1] + ours[1]
        seen = inked(shot, x - 40, y - 60, x + 40, y + 60)
        if seen < 3000:
            fails.append("the favorite's tile does not show the site's icon")
        elif seen > 64 * 64 - 40:
            fails.append("the icon's corners are square: %d of its pixels" % seen)
        mark = len(guest.seen)
        press(*ours, button="right")
        menu = until(guest, r"jetski: start page's menu for [^\r\n]* at (-?\d+),(-?\d+): ([^\r\n]*)",
                     "the tile's menu", mark)
        rows = dict((n.strip(), int(y)) for n, y in re.findall(r"([^;]+?) at (\d+)(?:;|$)", menu.group(3)))
        if "Remove from Favorites" not in rows:
            raise RuntimeError("the tile's menu has no Remove from Favorites: " + menu.group(3))
        time.sleep(0.6)
        mark = len(guest.seen)
        press_screen(int(menu.group(1)) + 40, int(menu.group(2)) + rows["Remove from Favorites"])
        until(guest, r"jetski: start page, [^\r\n]* to the Trash as ", "the favorite to the Trash", mark)
        gone = until(guest, START, "the start page after the removal", mark)
        if gone.group(1) != "23":
            fails.append("after Remove the start page showed %s tiles, not 23" % gone.group(1))

        # 6. History's own list: the days, searched, a row opened, a page and a
        # site deleted, and today cleared.
        LIST = (r"jetski: history list, (\d+) of (\d+) pages, (\d+) days, field (\d+),(\d+) "
                r"clear (\d+),(\d+); ([^\r\n]*)")

        def listed(want, what, mark):
            got = until(guest, LIST, what, mark)
            if (int(got.group(1)), int(got.group(2))) != want:
                fails.append("%s: %s of %s pages, not %d of %d (%s)"
                             % ((what, got.group(1), got.group(2)) + want + (got.group(8)[:200],)))
            return got

        def picture(name):
            time.sleep(0.8)
            R.write_png(os.path.join(ROOT, "build", "jetski", name), guest.screendump())

        def row_of(line, address):
            m = re.search(r"%s at (\d+),(\d+)" % re.escape(address), line.group(8))
            if not m:
                raise RuntimeError("no row for %s: %s" % (address, line.group(8)[:300]))
            return int(m.group(1)), int(m.group(2))

        mark = len(guest.seen)
        guest.sendkey("ctrl-y")
        first = listed((5, 5), "History opened", mark)
        if not first.group(8).startswith("[Today]; " + base + "a.html at "):
            fails.append("History did not begin with Today and Page A: " + first.group(8)[:200])
        picture("history.png")
        mark = len(guest.seen)
        press(*row_of(first, base + "a.html"))
        until(guest, r"jetski: history opens " + re.escape(base + "a.html"), "a row opened", mark)
        until(guest, r"jetski: title Page A", "Page A shown from History", mark, 60)
        time.sleep(1)
        mark = len(guest.seen)
        guest.sendkey("ctrl-y")
        first = listed((5, 5), "History opened again", mark)
        press(int(first.group(4)), int(first.group(5)))
        mark = len(guest.seen)
        typed("saturn")
        while True:
            some = until(guest, LIST, "the list narrowed", mark)
            if some.group(1) == "2":
                break
            mark = guest.seen.index(some.group(0), mark) + len(some.group(0))
        mark = len(guest.seen)
        guest.sendkey("down")
        until(guest, r"jetski: history row https://planets\.example/rings chosen", "the first row chosen", mark)
        picture("history-search.png")
        mark = len(guest.seen)
        guest.sendkey("delete")
        until(guest, r"jetski: history forgot https://planets\.example/rings, gone", "a page deleted", mark)
        listed((1, 4), "the list after a page was deleted", mark)
        mark = len(guest.seen)
        guest.sendkey("esc")
        whole = listed((4, 4), "the whole list after Escape", mark)
        mark = len(guest.seen)
        press(*row_of(whole, "https://www.planets.example/moons"), button="right")
        menu = until(guest, r"jetski: history's menu for [^\r\n]* at (-?\d+),(-?\d+): ([^\r\n]*)",
                     "a row's menu", mark)
        picture("history-menu.png")
        rows = dict((n.strip(), int(y)) for n, y in re.findall(r"([^;]+?) at (\d+)(?:;|$)", menu.group(3)))
        mark = len(guest.seen)
        press_screen(int(menu.group(1)) + 40, int(menu.group(2)) + rows["Delete Every Page of This Site"])
        until(guest, r"jetski: history forgot the site planets\.example, 1 pages", "a site deleted", mark)
        fewer = listed((3, 3), "the list after a site was deleted", mark)
        mark = len(guest.seen)
        press(int(fewer.group(6)), int(fewer.group(7)))
        asked = until(guest, r"jetski: history's clear asks: Today (\d+) at [^;]*; The last seven days (\d+) at "
                      r"[^;]*; Every day (\d+) at [^;]*; Clear at (\d+),(\d+)", "Clear History to ask", mark)
        if asked.group(1, 2, 3) != ("1", "3", "3"):
            fails.append("Clear History counted %s, %s and %s pages, not 1, 3 and 3" % asked.group(1, 2, 3))
        picture("history-clear.png")
        mark = len(guest.seen)
        press(int(asked.group(4)), int(asked.group(5)))
        until(guest, r"jetski: history cleared from the list, Today, 1 days", "today cleared", mark)
        until(guest, r"jetski: forgot the icons of 1 sites", "the site's icon let go with its history", mark)
        listed((2, 2), "the list after today was cleared", mark)

        # 7. Page Source, of a page opened from History.
        mark = len(guest.seen)
        guest.sendkey("ctrl-t")
        until(guest, START, "a new tab before the source", mark)
        typed(base + "src.html")
        mark = len(guest.seen)
        guest.sendkey("ret")
        until(guest, r"jetski: title Page S", "Page S shown", mark, 60)
        time.sleep(1)
        mark = len(guest.seen)
        guest.sendkey("ctrl-u")
        until(guest, r"webkit: view \d+'s source, %d bytes, shown in view \d+" % len(PAGES["/src.html"]),
              "the source came", mark, 30)
        until(guest, r"jetski: title Source of Page S", "the source's tab", mark, 30)
        until(guest, r"jetski: loaded view-source:" + re.escape(base + "src.html"), "the source shown", mark, 30)
        time.sleep(1.5)
        shot = guest.screendump()
        R.write_png(os.path.join(ROOT, "build", "jetski", "source.png"), shot)
        wide, tall, rgb = R.parse_ppm(shot)
        inks = {name: 0 for name in SOURCE_INKS}
        tagged = []
        for y in range(window[1] + 100, window[1] + 400):
            for x in range(window[0] + 60, window[0] + 700):
                i = (y * wide + x) * 3
                for name, ink in SOURCE_INKS.items():
                    if all(abs(rgb[i + k] - ink[k]) < 24 for k in range(3)):
                        inks[name] += 1
                        if name == "tags":
                            tagged.append(y)
        missing = [n for n, count in inks.items() if count < 12]
        if missing:
            fails.append("the source's %s not seen in colour: %s" % (", ".join(missing), inks))
        # From line 1 to line 12, eleven lines of 19.5, the empty one among them.
        if tagged and tagged[-1] - tagged[0] < 210:
            fails.append("the source's empty line has no height: %d from first to last" % (tagged[-1] - tagged[0]))
        if re.search(r"jetski: title RAN", guest.seen[mark:]):
            fails.append("a script in the page ran in its source")

        # 8. Print: the sheet, its preview, and what is saved.
        def shown_page(name, title):
            at = len(guest.seen)
            guest.sendkey("ctrl-t")
            until(guest, START, "a new tab before " + name, at)
            typed(base + name)
            at = len(guest.seen)
            guest.sendkey("ret")
            until(guest, r"jetski: title " + title, title + " shown", at, 60)
            time.sleep(1)
            return at

        PREVIEW = r"jetski: print preview, sheet (\d+) of (\d+), ([^,]+), (\d+) glyphs, (\d+) faces missing"

        def print_sheet(at):
            asks = until(guest, r"jetski: print sheet asks: ([^\r\n]*)", "the Print sheet", at, 30).group(1)
            return {n: (int(x), int(y)) for n, x, y in re.findall(r"(?:^|; )([^;]+?) at (\d+),(\d+)", asks)}

        def ground():
            """How many pixels of the heading's ground the preview shows."""
            wide, tall, rgb = R.parse_ppm(guest.screendump())
            x0, y0 = window[0] + at["Preview"][0], window[1] + at["Preview"][1]
            return sum(rgb[(y * wide + x) * 3 + 2] > 170 and rgb[(y * wide + x) * 3] < 40
                       for y in range(y0 - 160, y0 + 160) for x in range(x0 - 110, x0 + 110))

        def pdf_saved(name):
            """A saved PDF's words, sheet by sheet, from the disk."""
            time.sleep(2)
            out = os.path.join(ROOT, "build", "jetski", name)
            if os.path.exists(out):
                os.remove(out)
            subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "get", HOME_DISK,
                            "/Home/Downloads/" + name, out], capture_output=True, cwd=ROOT)
            if not os.path.exists(out):
                fails.append("no /Home/Downloads/%s on the disk" % name)
                return []
            if not shutil.which("pdftotext"):
                raise RuntimeError("pdftotext is not on this machine (Homebrew's poppler)")
            said = subprocess.run(["pdftotext", "-layout", out, "-"], capture_output=True, text=True)
            return said.stdout.split("\f")[:-1]

        def choose(name, n):
            """The `n`th choice, from 0, of one of the sheet's dropdowns."""
            here = len(guest.seen)
            press(*at[name])
            row, x, y = (int(v) for v in until(guest, r"ui: [^\r\n]*'s menu, rows of (\d+), \d+ wide at (-?\d+),(-?\d+)",
                                               "the %s menu" % name, here).groups())
            time.sleep(0.6)
            press_screen(x + 40, y + 2 + n * row + row // 2)

        shown_page("print.html", "Page P")
        mark = len(guest.seen)
        guest.sendkey("ctrl-p")
        at = print_sheet(mark)
        first = until(guest, PREVIEW, "the preview", mark, 30)
        sheets = int(first.group(2))
        if sheets < 3 or int(first.group(4)) < 500 or int(first.group(5)):
            fails.append("the preview was " + first.group(0))
        time.sleep(1)
        R.write_png(os.path.join(ROOT, "build", "jetski", "print.png"), guest.screendump())
        if ground():
            fails.append("the preview has a ground with Backgrounds off")
        mark = len(guest.seen)
        press(*at["Backgrounds"])
        until(guest, PREVIEW, "the preview with backgrounds", mark, 30)
        time.sleep(1)
        R.write_png(os.path.join(ROOT, "build", "jetski", "print-grounds.png"), guest.screendump())
        if ground() < 300:
            fails.append("the preview has no ground with Backgrounds on")
        mark = len(guest.seen)
        press(*at["Next page"])
        if until(guest, PREVIEW, "the second sheet", mark, 30).group(1) != "2":
            fails.append("Next page did not show sheet 2")

        # The sheet shown, alone.
        choose("Pages", 1)
        time.sleep(0.5)
        press(*at["Save"])
        time.sleep(2)
        R.write_png(os.path.join(ROOT, "build", "jetski", "print-save.png"), guest.screendump())
        mark = len(guest.seen)
        guest.sendkey("ret")
        until(guest, r"jetski: printed to /Home/Downloads/Page P\.pdf", "the sheet saved", mark, 30)
        one = pdf_saved("Page P.pdf")
        words = " ".join(" ".join(one).split())
        if len(one) != 1 or "2/%d" % sheets not in words.replace(" ", "") or "Page P" not in words \
           or base + "print.html" not in words or "walrus" not in words or "Printed heading" in words:
            fails.append("the PDF of sheet 2 holds %d sheets: %s" % (len(one), words[:200]))

        # The whole page, on US Letter, without the words in the margins.
        mark = len(guest.seen)
        guest.sendkey("ctrl-p")
        at = print_sheet(mark)
        until(guest, PREVIEW, "the preview again", mark, 30)
        mark = len(guest.seen)
        press(*at["Title and page number"])
        until(guest, PREVIEW, "the preview without its words", mark, 30)
        mark = len(guest.seen)
        choose("Paper", 3)
        letter = until(guest, PREVIEW, "the preview on US Letter", mark, 30)
        if letter.group(3) != "US Letter":
            fails.append("the paper chosen was %s, not US Letter" % letter.group(3))
        press(*at["Save"])
        time.sleep(2)
        mark = len(guest.seen)
        guest.sendkey("ret")
        until(guest, r"jetski: printed to /Home/Downloads/Page P 2\.pdf", "the page saved", mark, 30)
        whole = pdf_saved("Page P 2.pdf")
        words = " ".join(" ".join(whole).split())
        if len(whole) != int(letter.group(2)) or any("walrus%d," % n not in words for n in range(1, 61)) \
           or "print.html" in words:
            fails.append("the PDF of the whole page holds %d sheets of %s: %s"
                         % (len(whole), letter.group(2), words[:200]))

        # From a sheet to another; a sheet the page does not have is refused.
        mark = len(guest.seen)
        guest.sendkey("ctrl-p")
        at = print_sheet(mark)
        until(guest, PREVIEW, "the preview a third time", mark, 30)
        choose("Pages", 2)
        time.sleep(0.5)

        def fill(name, text):
            press(*at[name])
            guest.sendkey("ctrl-a")
            typed(text)

        fill("From", "2")
        fill("To page", "99")
        press(*at["Save"])
        time.sleep(0.8)
        R.write_png(os.path.join(ROOT, "build", "jetski", "print-range.png"), guest.screendump())
        fill("To page", "3")
        press(*at["Save"])
        time.sleep(2)
        mark = len(guest.seen)
        guest.sendkey("ret")
        until(guest, r"jetski: printed to /Home/Downloads/Page P 3\.pdf", "the two sheets saved", mark, 30)
        some = pdf_saved("Page P 3.pdf")
        if len(some) != 2:
            fails.append("From 2 to 3 saved %d sheets" % len(some))

        # A page that prints itself opens the sheet, and Escape closes it.
        mark = shown_page("asks.html", "Page Q")
        print_sheet(mark)
        until(guest, PREVIEW, "the preview of the page that asked", mark, 30)
        mark = len(guest.seen)
        guest.sendkey("esc")
        until(guest, r"jetski: print sheet closed, its file (gone|still there)", "the sheet closed", mark)
        if "still there" in guest.seen[mark:]:
            fails.append("the preview's file was left in /Temporary")

        # 9. Settings' History: Clear..., Every day.
        mark = len(guest.seen)
        guest.sendkey("ctrl-comma")
        hist = until(guest, r"jetski: settings' history, keep for (\d+) at (\d+),(\d+), clear at (\d+),(\d+); "
                     r"(\d+) days kept", "Settings' History", mark)
        priv = until(guest, r"jetski: settings' privacy, [^;\r\n]*; ([^\r\n]*)", "Settings' Privacy", mark)
        if int(hist.group(6)) < 1:
            fails.append("Settings said no day of history after Page A was shown")
        time.sleep(0.8)
        R.write_png(os.path.join(ROOT, "build", "jetski", "settings.png"), guest.screendump())
        mark = len(guest.seen)
        press(int(hist.group(4)), int(hist.group(5)))
        asked = until(guest, r"jetski: clear history asks, at (-?\d+),(-?\d+): ([^\r\n]*)",
                      "Clear history to ask", mark)
        rows = dict((n.strip(), int(y)) for n, y in re.findall(r"([^;]+?) at (\d+)(?:;|$)", asked.group(3)))
        time.sleep(0.6)
        mark = len(guest.seen)
        press_screen(int(asked.group(1)) + 40, int(asked.group(2)) + rows["Every day"])
        cleared = until(guest, r"jetski: history cleared from the first day, (\d+) days", "history cleared", mark)
        after = until(guest, r"jetski: settings' history, [^\r\n]*; (\d+) days kept",
                      "Settings after the clear", mark)
        if int(after.group(1)) != 0:
            fails.append("Clear history, Every day, left %s days (it said %s went)"
                         % (after.group(1), cleared.group(1)))

        # 10. Privacy and Ad Blocking: the allowed sites, one taken off.
        listed = priv.group(1)
        if "example.org at" not in listed or "cookies mail.example at" not in listed:
            fails.append("Settings did not list example.org and mail.example: " + listed)
        else:
            m = re.search(r"(?:^|; )example\.org at (\d+),(\d+)", listed)
            mark = len(guest.seen)
            press(int(m.group(1)), int(m.group(2)))
            until(guest, r"jetski: blocking on for example\.org", "blocking back on for example.org", mark)
            again = until(guest, r"jetski: settings' privacy, [^;\r\n]*; ([^\r\n]*)", "Settings again", mark)
            if "example.org at" in again.group(1):
                fails.append("example.org was still listed after Remove: " + again.group(1))
        time.sleep(2)                       # what was written, on the disk
    except Exception as e:                      # noqa: BLE001 - said below
        fails.append("the machine did not get there: %s: %s"
                     % (type(e).__name__, str(e).splitlines()[0] if str(e) else ""))
    finally:
        guest.close()
        server.shutdown()

    seen = guest.seen
    os.makedirs(os.path.join(ROOT, "build", "jetski"), exist_ok=True)
    with open(os.path.join(ROOT, "build", "jetski", "settings.txt"), "w") as f:
        f.write(seen)
    if " died: " in seen:
        fails.append("something died: %s" % re.findall(r"[^\r\n]* died: [^\r\n]*", seen)[:2])

    # The disk, as JetSki left it.
    def ls(path):
        out = subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "ls", HOME_DISK, path],
                             capture_output=True, text=True, cwd=ROOT)
        return [line.split()[0] for line in out.stdout.splitlines() if line.strip()] \
            if out.returncode == 0 else None

    days = ls("/Home/Settings/JetSki/History")
    if days:
        fails.append("History still holds days on the disk: %s" % days)
    icons = ls("/Home/Settings/Site Icons")
    if icons is None or icons:
        fails.append("Site Icons holds %s after the clear, not nothing" % icons)
    if ASKED.count("/touch.png") != 1 or "/small.png" in ASKED or "/line.svg" in ASKED:
        fails.append("the icons asked for were %s, not the touch icon once"
                     % [a for a in ASKED if not a.endswith(".html")])
    favorites = ls("/Home/Favorites")
    if favorites is None or len(favorites) != 23:
        fails.append("/Home/Favorites holds %s, not the 23" % (len(favorites) if favorites is not None else "nothing"))
    trash = ls("/Home/Desktop/Trash") or []
    if not trash:
        fails.append("the removed favorite is not in the Trash")
    kept = os.path.join(WORK, "allowed-after")
    if os.path.exists(kept):
        os.remove(kept)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "get", HOME_DISK,
                    "/Home/Settings/Filters/allowed", kept], capture_output=True, cwd=ROOT)
    if os.path.exists(kept):
        with open(kept, "rb") as f:
            if b"example.org" in f.read():
                fails.append("/Home/Settings/Filters/allowed still names example.org")

    if fails:
        print("FAIL: JetSki's start page and Settings:\n  " + "\n  ".join(fails))
        tail = [l for l in seen.splitlines() if "jetski:" in l or l.startswith("SETTINGS")]
        print("  the machine said: " + " | ".join(t.strip()[:160] for t in tail[-14:]))
        return 1

    print("PASS: JetSki's start page and Settings - the 23 top sites made favorites and shown "
          "as tiles; a favorite added in Edit, opened from its tile, its site's icon kept and shown, and let go with the history, the page shown again in a new tab and "
          "removed to the Trash by the right button; History listed by day, searched, a row "
          "opened, a page and a site deleted and today cleared; a page's source in colours, its script not run; a page printed as a PDF, its preview, backgrounds, one sheet and all of them, and asked for by the page; History cleared from Settings, every day, "
          "and a site allowed past blocking taken off its list there")
    return 0


if __name__ == "__main__":
    sys.exit(main())

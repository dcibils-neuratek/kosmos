#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""JetSki's private window (`docs/private.md` P1), `x86-private`.

A private window - `wm jetski:--private` - visits a page on a server on
this Mac that leaves everything a page can leave: a cookie with a lifetime
from the server, `localStorage` and an IndexedDB row from its script, and
the page in the history and the tabs. Every one of them carries a word made
for this run, `TOKEN`. The page goes on to a second, which must be asked
for with the cookie and must read both stores back - so they worked, in
memory - and says so in its title. A file is downloaded from it.

Then the window is closed, and an ordinary window opened on the same
server, whose request must carry no private cookie. It leaves its own
word, `OTOKEN`, the same ways.

**Checked on the disk**, `/Home`'s image, once the machine is off:

- `TOKEN` is nowhere in it - read as bytes, the whole image, in UTF-8 and
  in UTF-16 (WebKit's storage keeps a string as the latter) - so neither
  WebKit nor JetSki wrote anything of the private page: cookie, storage,
  cache, history, tabs. A file written and deleted would still be found.
- `OTOKEN` is, in `cookies.db` and on the disk in both encodings: the
  same scan finds what an ordinary window keeps, so its silence about the
  private one means something.
- the downloaded file is in `/Home/Downloads`, byte for byte: kept on
  purpose, though the private network process could not reach `/Home`.
- the private network process said it was started without `/Home`.

The controls: `KOSMOS_PRIVATE_BREAK=persistent` - JetSki believes it is
private and never tells the kit, so WebKit keeps its data as an ordinary
window's - leaves the cookie in `cookies.db`, FAIL; and
`KOSMOS_PRIVATE_BREAK=remembering` - the history written in a private
window - leaves the page's address in the history, FAIL.

Usage: run_private.py [kernel image] [apps folder]
"""

import http.server
import os
import re
import secrets
import socketserver
import subprocess
import sys
import threading
import time

import jetski_files

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                               # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
APPS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "build", "user-x86_64", "apps")
WORK = scratch.directory("private")
HOME_DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
KEPT = os.path.join(ROOT, "build", "private")
BROKEN = os.environ.get("KOSMOS_PRIVATE_BREAK")

# Made for this run, so that nothing on a disk could hold them by chance.
TOKEN = "kosmosprivate" + secrets.token_hex(8)   # lower case: typed a key at a time
OTOKEN = "kosmosordinary" + secrets.token_hex(8)
# The private page's address carries the word too, since the history and
# the tabs keep an address and a title, and nothing else of a page.
PRIVATE_PAGE = "/private-" + TOKEN
DOWNLOAD = b"kept on purpose, from a private window\n" * 64
COOKIE_FILE = "/Home/Settings/JetSki/cookies.db"
QEMU_KEYS = {":": "shift-semicolon", "/": "slash", ".": "dot", "-": "minus", "\n": "ret"}


def leaving(word, then):
    """A page that leaves `word` every way a page can, then goes to `then`."""
    return ("""<!doctype html><html><head><title>Leaving</title></head>
<body style="background:#fff"><h1>A page that leaves things</h1><script>
localStorage.setItem("word", "%s");
var open = indexedDB.open("kosmos", 1);
open.onupgradeneeded = function () { open.result.createObjectStore("words"); };
open.onsuccess = function () {
  var t = open.result.transaction("words", "readwrite");
  t.objectStore("words").put("%s", "word");
  t.oncomplete = function () { location.href = "%s"; };
  t.onerror = function () { document.title = "Leaving failed"; };
};
open.onerror = function () { document.title = "Leaving failed"; };
</script></body></html>
""" % (word, word, then)).encode()


def checking(word, name):
    """The page after it: both stores read back, and said in its title."""
    return ("""<!doctype html><html><head><title>Checking</title></head>
<body style="background:#fff"><h1>Read back</h1><script>
var kept = localStorage.getItem("word") === "%s";
var open = indexedDB.open("kosmos", 1);
open.onsuccess = function () {
  var get = open.result.transaction("words").objectStore("words").get("word");
  get.onsuccess = function () {
    document.title = (kept && get.result === "%s") ? "%s stored" : "%s not stored";
  };
  get.onerror = function () { document.title = "%s not stored"; };
};
open.onerror = function () { document.title = "%s not stored"; };
</script></body></html>
""" % (word, word, name, name, name, name)).encode()


class Page(http.server.BaseHTTPRequestHandler):
    cookies = {}                             # path -> the Cookie header it came with

    def do_GET(self):
        Page.cookies[self.path] = self.headers.get("Cookie", "")
        headers = [("Content-Type", "text/html")]
        if self.path == PRIVATE_PAGE:
            body = leaving(TOKEN, PRIVATE_PAGE + "-check")
            headers.append(("Set-Cookie", "kept=%s; Max-Age=86400; Path=/" % TOKEN))
        elif self.path == PRIVATE_PAGE + "-check":
            body = checking(TOKEN, "Private")
        elif self.path == "/ordinary":
            body = leaving(OTOKEN, "/ordinary-check")
            headers.append(("Set-Cookie", "ordinary=%s; Max-Age=86400; Path=/" % OTOKEN))
        elif self.path == "/ordinary-check":
            body = checking(OTOKEN, "Ordinary")
        elif self.path == "/kept.bin":
            body = DOWNLOAD
            headers = [("Content-Type", "application/octet-stream"),
                       ("Content-Disposition", "attachment; filename=\"kept.bin\"")]
        else:
            body = b"<!doctype html><title>Start</title><p>start</p>"
        self.send_response(200)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True


def said(guest, mark, pattern, seconds):
    """The first match of `pattern`, in whole lines said after `mark`."""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        guest._read_available()
        text = guest.seen[mark:]
        m = re.search(pattern, text[:text.rfind("\n") + 1])
        if m:
            return m
        time.sleep(0.25)
    return None


def last_words(guest, mark):
    return re.findall(r"(?:jetski|webkit): [^\r\n]*", guest.seen[mark:])[-5:] or ["nothing said"]


# **The controls' changes to JetSki's files** (`jetski_files.py`), each
# tried on a copy before every run; the one named by the break is made.
CONTROLS = {
    # JetSki keeps nothing, and the kit is never told.
    "persistent": [("  PRIVATE.on = webkit.private()\n", "  PRIVATE.on = true\n")],
    # The history written in a private window.
    "remembering": [("  if PRIVATE.on then return end\n  if not FAV.keepable(address)",
                     "  if not FAV.keepable(address)")],
}


def on_disk(path):
    """A file from `/Home`'s image, or None."""
    out = os.path.join(WORK, "got")
    if os.path.exists(out):
        os.remove(out)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "get", HOME_DISK, path, out],
                   capture_output=True, cwd=ROOT)
    if not os.path.exists(out):
        return None
    with open(out, "rb") as f:
        return f.read()


def found(data, word):
    """Where `word` is in `data`: UTF-8, UTF-16, or neither."""
    return [name for name, coded in (("UTF-8", word.encode()),
                                     ("UTF-16", word.encode("utf-16-le")))
            if coded in data]


def main():
    built = os.path.join(APPS, "webkit.elf")
    if not os.path.exists(built):
        print("FAIL: no %s - `make ARCH=x86_64 apps` builds it" % built)
        return 1

    server = Server(("127.0.0.1", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    at = "http://10.0.2.2:%d" % server.server_address[1]

    image = os.path.join(WORK, "webkit.elf")
    subprocess.run(["x86_64-elf-objcopy" if "x86_64" in IMAGE else "aarch64-elf-objcopy",
                    "--strip-debug", built, image], check=True)
    texts = jetski_files.read()
    jetski_files.tried(CONTROLS)
    for old, new in CONTROLS.get(BROKEN, []):
        jetski_files.change(texts, old, new, "the control " + BROKEN)
    files = jetski_files.install(texts, WORK) + [(image, "/Home/System/WebKit/webkit.elf")]
    megabytes = sum(os.path.getsize(src) for src, _ in files) // (1 << 20)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", HOME_DISK,
                    str(megabytes + 32)] + ["%s:%s" % f for f in files],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = HOME_DISK

    import run_screenshot as R                               # noqa: E402 - after the disk
    board = "X86_ARGS" if R.machine(IMAGE) == "x86_64" else "QEMU_ARGS"
    setattr(R, board, [("1G" if a == "512M" else a) for a in getattr(R, board)])
    setattr(R, board, getattr(R, board) + [
        "-netdev", "user,id=net0", "-device", R.device(IMAGE, "net") + ",netdev=net0"])

    os.makedirs(KEPT, exist_ok=True)
    failed, mark = [], 0
    guest = R.Guest(IMAGE, 400)
    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")

        def visit(address):
            since = len(guest.seen)
            guest.sendkey("ctrl-l")
            time.sleep(0.4)
            for key in [QEMU_KEYS.get(c, c) for c in address + "\n"]:
                guest.sendkey(key)
            return since

        def shot(name):
            R.write_png(os.path.join(KEPT, name + ".png"), guest.screendump())

        # 1. The private window, and a page that leaves everything.
        mark = len(guest.seen)
        guest.type("wm jetski:--private")
        window = said(guest, mark, r"wm: window JetSki - Private at (\d+),(\d+) \d+x\d+", 120)
        if not window:
            return fail(["the private window never opened: %s" % last_words(guest, mark)], guest)
        wx, wy = int(window.group(1)), int(window.group(2))
        if not said(guest, mark, r"jetski: a private window", 10):
            failed.append("JetSki did not say it was a private window: %s" % last_words(guest, mark))
        # P2: it opens on its own start page, made in JetSki, kept nowhere.
        if not said(guest, mark, r"jetski: loaded the private start page", 60):
            failed.append("the private window did not open on its start page: %s"
                          % last_words(guest, mark))
        elif not said(guest, mark, r"jetski: title New private tab", 10):
            failed.append("the private start page came without its title: %s" % last_words(guest, mark))
        shot("private-start")
        time.sleep(1)
        since = visit(at + PRIVATE_PAGE)
        stored = said(guest, since, r"jetski: title Private (not )?stored", 90)
        if not stored or stored.group(1):
            failed.append("the private page's cookie and stores did not work while it was open: %s"
                          % (stored.group(0) if stored else last_words(guest, since)))
        elif TOKEN not in Page.cookies.get(PRIVATE_PAGE + "-check", "").replace(PRIVATE_PAGE, ""):
            failed.append("the private page's second request came without its cookie: [%s]"
                          % Page.cookies.get(PRIVATE_PAGE + "-check", ""))
        else:
            print("private: the cookie sent back, localStorage and IndexedDB read back, in memory")
        if BROKEN != "persistent" and not said(guest, mark, r"webkit: a private window's network process, no /Home", 5):
            failed.append("the private window's network process did not say it was started without /Home: %s"
                          % last_words(guest, mark))
        shot("private")

        # 2. A download from it: kept, in /Home/Downloads.
        since = visit(at + "/kept.bin")
        if not said(guest, since, r"webkit: download \d+ finished: /Home/Downloads/kept\.bin", 60):
            failed.append("the private window's download did not finish into /Home/Downloads: %s"
                          % last_words(guest, since))

        # 3. Closed, as a person closes it: its one tab's close pressed
        # (`close_tab`), at the strip's first tab, 210 wide from 8.
        time.sleep(3)                       # a cookie's write is a second behind (patch 0032)
        sw, sh, _ = R.parse_ppm(guest.screendump())
        since = len(guest.seen)
        guest.mouse_to(*R._to_tablet(wx + 8 + 210 - 22 - 2 + 7, wy + 6 + 15, sw, sh))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        if not said(guest, since, r"\(jetski\) ended", 30):
            failed.append("the tab's close pressed did not end the private window's process: %s"
                          % guest.seen[since:][-600:])

        # 4. The machine off and on again, on the same disk, and an
        # ordinary window on the same server: no private cookie comes back.
        # (A `wm` started for one application has no launcher pad to open
        # a second from.)
        guest.close()
        EARLIER.append(guest.seen)
        guest = R.Guest(IMAGE, 400)
        since = 0
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")
        guest.type("wm jetski:%s/ordinary" % at)
        ordinary = said(guest, since, r"jetski: title Ordinary (not )?stored", 120)
        if not ordinary or ordinary.group(1):
            failed.append("the ordinary window's page did not keep its own: %s"
                          % (ordinary.group(0) if ordinary else last_words(guest, since)))
        if TOKEN in Page.cookies.get("/ordinary", "") + Page.cookies.get("/ordinary-check", ""):
            failed.append("an ordinary window sent the private window's cookie: [%s]"
                          % Page.cookies.get("/ordinary", ""))
        time.sleep(4)                       # its cookie, written
        shot("ordinary")

        # 5. P2: Control-Shift-N in the ordinary window, a private window
        # of its own - a second JetSki, on its start page.
        since = len(guest.seen)
        guest.sendkey("ctrl-shift-n")
        if not said(guest, since, r"jetski: a private window asked for\r?\n", 10):
            failed.append("Control-Shift-N did not ask for a private window: %s" % last_words(guest, since))
        elif not said(guest, since, r"wm: window JetSki - Private at", 120):
            failed.append("Control-Shift-N's private window never opened: %s" % last_words(guest, since))
        elif not said(guest, since, r"jetski: loaded the private start page", 60):
            failed.append("Control-Shift-N's private window did not open on its start page: %s"
                          % last_words(guest, since))
        else:
            print("private: Control-Shift-N opened a private window on its start page")
            time.sleep(2)
            shot("from-the-key")
    finally:
        guest.close()
        server.shutdown()

    # 6. The disk.
    with open(HOME_DISK, "rb") as f:
        disk = f.read()
    where = found(disk, TOKEN)
    if where:
        failed.append("the private page's word is on /Home's disk, in %s" % " and ".join(where))
        cookies = on_disk(COOKIE_FILE) or b""
        if found(cookies, TOKEN):
            failed.append("... in %s" % COOKIE_FILE)
        history = b"".join(on_disk("/Home/Settings/JetSki/History/" + n) or b""
                           for n in listed("/Home/Settings/JetSki/History"))
        if found(history, TOKEN):
            failed.append("... in the history")
        if found(on_disk("/Home/Settings/JetSki/tabs") or b"", TOKEN):
            failed.append("... in the tabs to reopen")
    cookies = on_disk(COOKIE_FILE)
    if cookies is None or OTOKEN.encode() not in cookies:
        failed.append("the control is silent: the ordinary window's cookie is not in %s" % COOKIE_FILE)
    elif not found(disk, OTOKEN) == ["UTF-8", "UTF-16"]:
        failed.append("the control is half silent: the ordinary window's word is on the disk only in %s"
                      % found(disk, OTOKEN))
    else:
        print("ordinary: its cookie in cookies.db, its stores on the disk in UTF-16")
    got = on_disk("/Home/Downloads/kept.bin")
    if got != DOWNLOAD:
        failed.append("/Home/Downloads/kept.bin is %s" % ("not on the disk" if got is None else
                      "%d bytes, not the %d sent" % (len(got), len(DOWNLOAD))))

    return fail(failed, guest) if failed else passed()


def listed(folder):
    out = subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "ls", HOME_DISK, folder],
                         capture_output=True, text=True, cwd=ROOT).stdout
    return [line.split()[0] for line in out.splitlines() if line.strip()]


EARLIER = []                                # the first boot's words, once it is off


def fail(failed, guest):
    with open(os.path.join(KEPT, "serial.txt"), "w") as f:
        f.write("".join(e + "\n--- the second boot ---\n" for e in EARLIER) + guest.seen)
    print("FAIL: %d of the private window's checks:\n  %s\n  (the machine's words in %s)"
          % (len(failed), "\n  ".join(failed), os.path.join(KEPT, "serial.txt")))
    return 1


def passed():
    print("PASS: JetSki's private window - a page's cookie, localStorage and IndexedDB worked "
          "while it was open and nothing of them, nor its history or tabs, is on /Home's disk "
          "after it closed, where an ordinary window's are; the ordinary window was sent no "
          "private cookie; its network process started without /Home; and its download is "
          "in /Home/Downloads, byte for byte")
    return 0


if __name__ == "__main__":
    sys.exit(main())

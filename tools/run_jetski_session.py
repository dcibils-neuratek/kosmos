#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""JetSki's session, after it closes (`docs/webkit.md`, *A day's browsing,
finished*; `roadmap.md`, *A daily driver* 3).

JetSki set to open on the tabs it had. A probe started with the desktop
(`jetski_session_probe.lua`) opens it on page A; the suite types page B's
address, so the tab has A behind B, and goes Back to A with Alt-Left - A
shown, B ahead of it. Super-W closes the window, the last tab, and the
probe opens JetSki again with nothing named. The tab must come back as it
was: WebKit's session read back (`jetski: restored a tab's session`), A
shown, Forward possible and Back not - which an address alone cannot give
- and Alt-Right must go to B.

Control: `KOSMOS_JETSKI_SESSION_BREAK=addressonly` reopens a tab by its
address alone, as JetSki did before; the tab comes back on A with nothing
ahead of it, and the suite must fail.

Usage: run_jetski_session.py IMAGE [APPS]
"""

import http.server
import os
import re
import socketserver
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import jetski_files                                         # noqa: E402
import scratch                                              # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
APPS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "build", "user-x86_64", "apps")
WORK = scratch.directory("jetski-session")
HOME_DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
BROKEN = os.environ.get("KOSMOS_JETSKI_SESSION_BREAK")

CONTROLS = {
    "addressonly": [("elseif bytes and web.restore(id, bytes) then",
                     "elseif false and bytes and web.restore(id, bytes) then")],
}

PAGES = {
    "/a.html": b"<!doctype html><html><head><title>Page A</title></head><body><h1>A</h1></body></html>\n",
    "/b.html": b"<!doctype html><html><head><title>Page B</title></head><body><h1>B</h1></body></html>\n",
}

QEMU_KEYS = {":": "shift-semicolon", "/": "slash", ".": "dot", "-": "minus"}


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = PAGES.get(self.path)
        if body is None:
            self.send_response(404)
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


def click_window(guest, R, since):
    """The window given the keyboard, as a person's click on its page does."""
    where = re.findall(r"wm: window JetSki at (\d+),(\d+) (\d+)x(\d+)", guest.seen[since:])
    if not where:
        return
    x, y, w, h = (int(v) for v in where[-1])
    sw, sh, _ = R.parse_ppm(guest.screendump())
    guest.mouse_to(*R._to_tablet(x + w // 2, y + h // 2, sw, sh))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.15)
    guest.mouse_button(False)
    time.sleep(0.5)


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

    words = os.path.join(WORK, "words")
    with open(words, "w") as f:
        f.write(base + "a.html\n")
    startup = os.path.join(WORK, "startup")
    with open(startup, "w") as f:
        f.write('-- kosmos: table\n{ items = { "/Home/jetski_session_probe.lua" } }\n')
    settings = os.path.join(WORK, "settings")
    with open(settings, "w") as f:
        f.write('-- kosmos: table\n{ opens = "tabs" }\n')
    files += [(os.path.join(HERE, "jetski_session_probe.lua"), "/Home/jetski_session_probe.lua"),
              (words, "/Home/jetski_session.txt"), (startup, "/Home/Preferences/startup"),
              (settings, "/Home/Settings/JetSki/settings")]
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
    fails, restored = [], None
    try:
        guest.wait_for("SESSION opened", "JetSki opened on page A")
        guest.wait_for("jetski: title Page A", "page A shown")
        mark = len(guest.seen)
        click_window(guest, R, 0)

        # Page B typed, so the tab has A behind it.
        guest.sendkey("ctrl-l")
        time.sleep(0.6)
        for c in base + "b.html":
            guest.sendkey(QEMU_KEYS.get(c, c))
            time.sleep(0.03)
        guest.sendkey("ret")
        guest.wait_for("jetski: title Page B", "page B shown", since=mark)
        guest.wait_for("jetski: back yes", "Back possible on B", since=mark)

        # Back to A: B ahead of it.
        mark = len(guest.seen)
        guest.sendkey("alt-left")
        guest.wait_for("jetski: title Page A", "Alt-Left back to A", since=mark)
        guest.wait_for("jetski: back no, forward yes", "Forward possible on A", since=mark)
        time.sleep(2)                       # the tabs, and their sessions, written

        mark = len(guest.seen)
        guest.sendkey("meta_l-w")
        guest.wait_for("SESSION closed", "the window closed", since=mark)
        guest.wait_for("SESSION opened again", "JetSki opened again", since=mark)
        guest.wait_for("jetski: title Page A", "page A shown again", since=mark)
        time.sleep(2)
        guest._read_available()
        again = guest.seen[mark:]
        restored = re.search(r"jetski: restored a tab's session, (\d+) bytes, at (\S+)", again)
        if not restored:
            fails.append("the tab was not given its session back: %s"
                         % (re.findall(r"jetski: [^\r\n]*", again)[-4:] or "nothing said"))
        moves = re.findall(r"jetski: back (\w+), forward (\w+)", again)
        if not moves or moves[-1] != ("no", "yes"):
            fails.append("page A came back without B ahead of it: back and forward %s" % moves)
        else:
            mark = len(guest.seen)
            click_window(guest, R, 0)
            guest.sendkey("alt-right")
            guest.wait_for("jetski: title Page B", "Alt-Right forward to B", since=mark)
    except Exception as e:                      # noqa: BLE001 - said below
        fails.append("the machine did not get there: %s: %s"
                     % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()
        server.shutdown()

    seen = guest.seen
    os.makedirs(os.path.join(ROOT, "build", "jetski"), exist_ok=True)
    with open(os.path.join(ROOT, "build", "jetski", "session.txt"), "w") as f:
        f.write(seen)
    if " died: " in seen:
        fails.append("something died: %s" % re.findall(r"[^\r\n]* died: [^\r\n]*", seen)[:2])

    if fails:
        print("FAIL: JetSki's session:\n  " + "\n  ".join(fails))
        tail = [l for l in seen.splitlines() if "jetski:" in l or l.startswith("SESSION")]
        print("  the machine said: " + " | ".join(t.strip() for t in tail[-14:]))
        return 1

    print("PASS: JetSki's session - a tab on A with B ahead of it, the window closed and "
          "JetSki opened again on the tabs it had: its session read back (%s bytes), A "
          "shown with Forward possible and Back not, and Alt-Right going to B"
          % restored.group(1))
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Tracking protection at its strongest (`docs/private.md` P3, `docs/adblock.md`
B3), `x86-tracking`.

Two servers on this Mac: the site, at 10.0.2.2, and a tracker on a second
host - 10.0.2.50, an address QEMU's network hands to `nc`, which carries
each connection to the second server - so the browser sees two sites, as a
page and its trackers are. The site's page loads the tracker's `tracker.js`,
which a rule list on the disk keeps out, and its `pixel.gif`, which sets a
cookie on the tracker's host; then it goes on to a second page that asks
for the pixel again, which shows whether that cookie was kept. The site
sets a cookie of its own as well, which its second page must come back
with.

1. **An ordinary window** (B3 is for every window): `tracker.js` never
   asked for; the tracker's cookie not sent back - refused; the site's own
   cookie sent back; and no `Sec-GPC` or `DNT`, which are a private
   window's.
2. **The controls, in the same window, through the shield's panel**:
   *Allow cross-site cookies on 10.0.2.2* switched on, and the page again
   - the tracker's cookie is sent back now, so step 1's silence was the
   policy and not a cookie that could not be set; then *Block adverts and
   trackers* switched off, and the page reloaded asks for `tracker.js`, so
   the list is what kept it out.
3. **A private window**, Control-Shift-N from the ordinary one, on the
   same page: `tracker.js` never asked for, though the site is allowed past
   blocking in `/Home`; the tracker's cookie refused, though the site is
   allowed cross-site cookies there; and every request - the site's and
   the tracker's - with `Sec-GPC: 1` and `DNT: 1`. Its shield's panel says
   every list is on.

Usage: run_tracking.py [kernel image] [apps folder]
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
WORK = scratch.directory("tracking")
HOME_DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
KEPT = os.path.join(ROOT, "build", "tracking")
TRACKER = "10.0.2.50"
# Made for this run, so each window's cookie is its own.
TOKEN = secrets.token_hex(6)
RULES = '[{"trigger": {"url-filter": "/tracker\\\\.js$"}, "action": {"type": "block"}}]'
QEMU_KEYS = {":": "shift-semicolon", "/": "slash", ".": "dot", "-": "minus", "\n": "ret",
             "?": "shift-slash", "=": "equal"}
GIF = (b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x01\x00"
       b"\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;")


def page(title, pixel, then=None):
    """The site's page: the tracker's script and pixel, then `then`."""
    go = ('setTimeout(function () { location.href = "%s"; }, 400);' % then) if then else ""
    return ("""<!doctype html><html><head><title>%s</title>
<script src="http://%s/tracker.js"></script></head>
<body style="background:#fff"><h1>%s</h1>
<img src="http://%s/pixel.gif?%s" width="1" height="1" alt="">
<script>window.onload = function () { %s };</script></body></html>
""" % (title, TRACKER, title, TRACKER, pixel, go)).encode()


class Asked(http.server.BaseHTTPRequestHandler):
    """Both servers: every request kept, with the headers it came with."""
    asked = []                              # (which, path, headers)
    which = None

    def do_GET(self):
        which = self.server.which
        Asked.asked.append((which, self.path, dict(self.headers.items())))
        headers = []
        word = self.path.split("?w=")[-1] if "?w=" in self.path else "none"
        if which == "tracker":
            if self.path == "/tracker.js":
                body, kind = b"var tracked = 1;", "text/javascript"
            else:
                body, kind = GIF, "image/gif"
                if self.path.startswith("/pixel.gif?set-"):
                    headers.append(("Set-Cookie", "third=%s; Max-Age=86400; Path=/"
                                    % self.path[len("/pixel.gif?set-"):]))
        elif self.path.startswith("/page"):
            body, kind = page("Tracked page", "set-" + word, "/again?w=" + word), "text/html"
            headers.append(("Set-Cookie", "first=%s; Max-Age=86400; Path=/" % word))
        elif self.path.startswith("/again"):
            body, kind = page("Tracked again " + word, "again-" + word), "text/html"
        else:
            body, kind = b"<!doctype html><title>Start</title><p>start</p>", "text/html"
        self.send_response(200)
        self.send_header("Content-Type", kind)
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


def serve(which):
    server = Server(("127.0.0.1", 0), Asked)
    server.which = which
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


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


def requests(which, start, since):
    """What `which` was asked whose path starts with `start`, after `since`."""
    return [(p, h) for w, p, h in Asked.asked[since:] if w == which and p.startswith(start)]


def cookie(headers):
    return headers.get("Cookie", "")


def main():
    built = os.path.join(APPS, "webkit.elf")
    if not os.path.exists(built):
        print("FAIL: no %s - `make ARCH=x86_64 apps` builds it" % built)
        return 1

    site, tracker = serve("site"), serve("tracker")
    at = "http://10.0.2.2:%d" % site.server_address[1]

    image = os.path.join(WORK, "webkit.elf")
    subprocess.run(["x86_64-elf-objcopy" if "x86_64" in IMAGE else "aarch64-elf-objcopy",
                    "--strip-debug", built, image], check=True)
    rules = os.path.join(WORK, "test.json")
    with open(rules, "w") as f:
        f.write(RULES)
    files = jetski_files.install(jetski_files.read(), WORK) + [
        (rules, "/Home/Settings/Filters/test.json"), (image, "/Home/System/WebKit/webkit.elf")]
    megabytes = sum(os.path.getsize(src) for src, _ in files) // (1 << 20)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", HOME_DISK,
                    str(megabytes + 32)] + ["%s:%s" % f for f in files],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = HOME_DISK

    import run_screenshot as R                               # noqa: E402 - after the disk
    board = "X86_ARGS" if R.machine(IMAGE) == "x86_64" else "QEMU_ARGS"
    setattr(R, board, [("1G" if a == "512M" else a) for a in getattr(R, board)])
    # The tracker's host: each connection to 10.0.2.50:80 handed to `nc`,
    # which carries it to the second server.
    forward = "guestfwd=tcp:%s:80-cmd:nc 127.0.0.1 %d" % (TRACKER, tracker.server_address[1])
    setattr(R, board, getattr(R, board) + [
        "-netdev", "user,id=net0," + forward, "-device", R.device(IMAGE, "net") + ",netdev=net0"])

    os.makedirs(KEPT, exist_ok=True)
    failed = []
    guest = R.Guest(IMAGE, 400)
    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")
        sw = sh = None
        wx = wy = 0

        def shot(name):
            nonlocal sw, sh
            dump = guest.screendump()
            sw, sh, _ = R.parse_ppm(dump)
            R.write_png(os.path.join(KEPT, name + ".png"), dump)

        def click(px, py):
            guest.mouse_to(*R._to_tablet(wx + px, wy + py, sw, sh))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.15)
            guest.mouse_button(False)

        def visit(address):
            since = len(guest.seen)
            guest.sendkey("ctrl-l")
            time.sleep(0.4)
            for key in [QEMU_KEYS.get(c, c) for c in address + "\n"]:
                guest.sendkey(key)
            return since

        def through(word, since, seconds=90):
            """The page and its second, loaded with `word`."""
            return said(guest, since, r"jetski: title Tracked again " + word, seconds)

        def judged(who, word, since, private):
            """What one pass through the two pages says, as failures."""
            out = []
            if requests("tracker", "/tracker.js", since):
                out.append("%s: tracker.js was asked for, past the list" % who)
            again = requests("tracker", "/pixel.gif?again-" + word, since)
            if not again:
                out.append("%s: the tracker's pixel was never asked for again" % who)
            elif "third=" in cookie(again[0][1]):
                out.append("%s: the tracker's cookie was sent back - third parties' cookies "
                           "not refused: [%s]" % (who, cookie(again[0][1])))
            second = requests("site", "/again?w=" + word, since)
            if not second or "first=" + word not in cookie(second[0][1]):
                out.append("%s: the site's own cookie did not come back: [%s]"
                           % (who, cookie(second[0][1]) if second else "never asked"))
            for which, path, headers in Asked.asked[since:]:
                gpc, dnt = headers.get("Sec-GPC"), headers.get("DNT")
                if private and (gpc != "1" or dnt != "1"):
                    out.append("%s: %s's %s came with Sec-GPC %r and DNT %r"
                               % (who, which, path, gpc, dnt))
                    break
                if not private and (gpc or dnt):
                    out.append("%s: an ordinary window's %s sent Sec-GPC %r, DNT %r"
                               % (who, path, gpc, dnt))
                    break
            return out

        # 1. An ordinary window.
        word = "o" + TOKEN
        since, mark = len(Asked.asked), len(guest.seen)
        guest.type("wm jetski:%s/page?w=%s" % (at, word))
        window = said(guest, mark, r"wm: window JetSki at (\d+),(\d+) \d+x\d+", 120)
        if not window:
            return fail(["JetSki's window never opened: %s" % last_words(guest, mark)], guest)
        wx, wy = int(window.group(1)), int(window.group(2))
        if not said(guest, mark, r"webkit: third parties' cookies refused", 60):
            failed.append("the kit never said it set the cookie policy: %s" % last_words(guest, mark))
        if not through(word, mark, 120):
            return fail(failed + ["the ordinary window's pages never loaded: %s"
                                  % last_words(guest, mark)], guest)
        time.sleep(1)
        ordinary = judged("ordinary", word, since, False)
        failed += ordinary
        if not ordinary:
            print("ordinary: tracker.js kept out, the tracker's cookie refused, the site's kept, "
                  "no Sec-GPC or DNT")
        shot("ordinary")

        # 2. The controls, through the shield's panel.
        def panel():
            shield = said(guest, mark, r"jetski: shield \d+(?:, off)? at (\d+),(\d+)", 5)
            pressed = len(guest.seen)
            # The last place the shield said, since it says it again.
            places = re.findall(r"jetski: shield \d+(?:, off)? at (\d+),(\d+)", guest.seen[mark:])
            if not shield or not places:
                return None, None, pressed
            # Pressed again if it was open already, which the press closed.
            for _ in range(2):
                pressed = len(guest.seen)
                click(int(places[-1][0]), int(places[-1][1]))
                if said(guest, pressed, r"jetski: the shield pressed", 3):
                    break
                time.sleep(0.5)
            blocking = said(guest, pressed, r"jetski: blocking switch at (\d+),(\d+)", 10)
            cookies = said(guest, pressed, r"jetski: cookies switch at (\d+),(\d+)", 10)
            return blocking, cookies, pressed

        shot("before-panel")
        blocking, cookies, pressed = panel()
        if not cookies:
            failed.append("the shield's panel did not show the cookies switch: %s"
                          % last_words(guest, pressed))
        else:
            time.sleep(1)
            shot("panel")
            flipped = len(guest.seen)
            click(int(cookies.group(1)), int(cookies.group(2)))
            if not said(guest, flipped, r"jetski: cross-site cookies allowed on 10\.0\.2\.2\b", 10) \
               or not said(guest, flipped, r"webkit: cross-site cookies allowed on 1 site", 10):
                failed.append("the cookies switch did not allow 10.0.2.2: %s" % last_words(guest, flipped))
            else:
                time.sleep(2)
                word = "c" + TOKEN
                since = len(Asked.asked)
                if not through(word, visit("%s/page?w=%s" % (at, word))):
                    failed.append("the page did not load again after cookies were allowed")
                else:
                    time.sleep(1)
                    again = requests("tracker", "/pixel.gif?again-" + word, since)
                    if not again or "third=" + word not in cookie(again[0][1]):
                        failed.append("the control is silent: with 10.0.2.2 allowed cross-site "
                                      "cookies, the tracker's cookie was still not sent back: [%s]"
                                      % (cookie(again[0][1]) if again else "never asked"))
                    else:
                        print("control: 10.0.2.2 allowed cross-site cookies, and the tracker's "
                              "came back")
            blocking, _, pressed = panel()
            if not blocking:
                failed.append("the shield's panel opened again without its blocking switch: %s"
                              % last_words(guest, pressed))
            else:
                since = len(Asked.asked)
                flipped = len(guest.seen)
                click(int(blocking.group(1)), int(blocking.group(2)))
                if not said(guest, flipped, r"jetski: blocking off for 10\.0\.2\.2\b", 10):
                    failed.append("the blocking switch did not turn blocking off: %s"
                                  % last_words(guest, flipped))
                else:
                    said(guest, flipped, r"jetski: title Tracked again", 60)
                    time.sleep(2)
                    if not requests("tracker", "/tracker.js", since):
                        failed.append("the control is silent: with blocking off for 10.0.2.2 "
                                      "the page reloaded without asking for tracker.js")
                    else:
                        print("control: blocking off for 10.0.2.2, and tracker.js was asked for")

        # 3. A private window, from the ordinary one.
        mark = len(guest.seen)
        guest.sendkey("ctrl-shift-n")
        window = said(guest, mark, r"wm: window JetSki - Private at (\d+),(\d+) \d+x\d+", 120)
        if not window or not said(guest, mark, r"jetski: loaded the private start page", 60):
            return fail(failed + ["the private window never opened on its start page: %s"
                                  % last_words(guest, mark)], guest)
        wx, wy = int(window.group(1)), int(window.group(2))
        if not said(guest, mark, r"webkit: a private window - no site allowed past blocking", 10):
            failed.append("the private window's kit did not refuse the sites allowed: %s"
                          % last_words(guest, mark))
        time.sleep(2)
        word = "p" + TOKEN
        since = len(Asked.asked)
        if not through(word, visit("%s/page?w=%s" % (at, word))):
            failed.append("the private window's pages never loaded: %s" % last_words(guest, mark))
        else:
            time.sleep(1)
            private = judged("private", word, since, True)
            failed += private
            if not private:
                print("private: tracker.js kept out and the tracker's cookie refused though "
                      "10.0.2.2 is allowed both in /Home; Sec-GPC: 1 and DNT: 1 on every request")
            shot("private")
            _, _, pressed = panel()
            if not said(guest, pressed, r"jetski: the shield's panel, private: every list on", 10):
                failed.append("the private window's shield did not say every list is on: %s"
                              % last_words(guest, pressed))
            else:
                time.sleep(1)
                shot("private-panel")
    finally:
        guest.close()
        site.shutdown()
        tracker.shutdown()

    return fail(failed, guest) if failed else passed()


def fail(failed, guest):
    with open(os.path.join(KEPT, "serial.txt"), "w") as f:
        f.write(guest.seen)
    print("FAIL: %d of the tracking checks:\n  %s\n  (the machine's words in %s)"
          % (len(failed), "\n  ".join(failed), os.path.join(KEPT, "serial.txt")))
    return 1


def passed():
    print("PASS: tracking protection - in an ordinary window a tracker's script kept out by "
          "its list and its cookie refused while the site's own was kept, both undone by the "
          "shield's two switches; and in a private window both kept out though the site was "
          "allowed them, with Sec-GPC and DNT on every request")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The filter lists, fetched and chosen (`docs/adblock.md` B5 and B6).

A list on this Mac blocks `/banner.js` and `/player.js`. At the prompt,
`filters update` fetches it, fetches it again and says it has not changed,
and `filters test` names the filter that blocks an address. Then JetSki
loads a page that asks for three scripts, and this Mac counts which were
asked for:

1. with the list: `/mine.js` alone;
2. with a person's own filters typed in Settings, one blocking `/mine.js`,
   one letting `/player.js` through and one WebKit cannot say:
   `/player.js` alone, and one line said to do nothing;
3. a newer copy of the list, by Update Now, that lets `/banner.js` be;
4. with blocking off everywhere: all three.

`KOSMOS_FILTERLISTS_BREAK=undo` leaves the exceptions out of the lists, and
the second must fail.

Usage: run_filterlists.py IMAGE APPS
"""

import http.server
import os
import re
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
APPS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "build", "user-x86_64-test", "apps")
WORK = scratch.directory("filterlists")
DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
BROKEN = os.environ.get("KOSMOS_FILTERLISTS_BREAK")

LIST = ("[Adblock Plus 2.0]\n! Version: %s\n! Title: Test List\n! Expires: 4 days\n%s")
SERVED = {"list": LIST % ("1", "/banner.js\n/player.js\n")}
CONTROL = "  if #undo == 0 then"
SCRIPTS = ("banner", "player", "mine")
asked = []


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name = self.path.split("?")[0].lstrip("/")
        kind = "text/html"

        if name == "list.txt":
            body, kind = SERVED["list"].encode(), "text/plain"
        elif name.endswith(".js"):
            asked.append(self.path.lstrip("/"))
            body, kind = b"1;\n", "text/javascript"
        elif name.startswith("page"):
            n = name[4:]
            body = ("<!doctype html><title>Lists %s</title><p>Page %s</p>" % (n, n)
                    + "".join("<script src='/%s.js?%s'></script>" % (s, n) for s in SCRIPTS)).encode()
        else:
            self.send_response(404)
            self.end_headers()
            return

        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def reddish(picture):
    """Whether Settings' left column, under the lists, has the underline's red."""
    import run_screenshot as R
    width, height, pixels = R.parse_ppm(picture)
    for y in range(660, 830):
        for x in range(150, 400):
            r, g, b = pixels[(y * width + x) * 3:(y * width + x) * 3 + 3]
            if r > 150 and g < 100 and b < 100:
                return True
    return False


def main():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = "http://10.0.2.2:%d/" % server.server_address[1]

    prefs = os.path.join(WORK, "filterlists")
    with open(prefs, "w") as f:
        # The lists on the internet are off, so nothing is asked of it.
        f.write('-- kosmos: table\n{ off = { easylist = true, easyprivacy = true, '
                '["easylist-cookie"] = true }, added = { { id = "added-test", title = "test", what = "10.0.2.2", '
                'address = "%slist.txt", added = true } } }\n' % base)

    library = os.path.join(ROOT, "user", "lib", "filterlists.lua")
    texts = jetski_files.read()
    with open(library) as f:
        changed = f.read()
    if CONTROL not in changed:
        print("FAIL: the control undo finds nothing to change")
        return 1
    files = [(prefs, "/Home/Preferences/filterlists")]
    if BROKEN == "undo":
        kept = os.path.join(WORK, "filterlists.lua")
        with open(kept, "w") as f:
            f.write(changed.replace(CONTROL, "  undo = {}\n" + CONTROL))
        files.append((kept, "/Home/filterlists.lua"))
        jetski_files.change(texts, "/Kosmos/Libraries/filterlists.lua", "/Home/filterlists.lua", "undo")
    image = os.path.join(WORK, "webkit.elf")
    subprocess.run(["x86_64-elf-objcopy" if "x86_64" in IMAGE else "aarch64-elf-objcopy",
                    "--strip-debug", os.path.join(APPS, "webkit.elf"), image], check=True)
    files += jetski_files.install(texts, WORK) + [(image, "/Home/System/WebKit/webkit.elf")]
    room = sum(os.path.getsize(s) for s, _ in files) // (1 << 20) + 48
    subprocess.run([LUA, "tools/kfs.lua", "create", DISK, str(room)] + ["%s:%s" % f for f in files],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = DISK

    import run_screenshot as R

    board = "X86_ARGS" if R.machine(IMAGE) == "x86_64" else "QEMU_ARGS"
    setattr(R, board, [("1G" if a == "512M" else a) for a in getattr(R, board)]
            + ["-netdev", "user,id=net0", "-device", R.device(IMAGE, "net") + ",netdev=net0"])
    guest = R.Guest(IMAGE, 240)
    fails = []

    def until(pattern, what, since, seconds=60):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            guest._read_available()
            text = guest.seen[since:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.1)
        raise RuntimeError("no sign of " + what)

    def at_prompt(line, pattern, what, seconds=60):
        mark = len(guest.seen)
        guest.type(line)
        return until(pattern, what, mark, seconds)

    width = height = 0
    window = (0, 0)

    def press(at):
        guest.mouse_to(*R._to_tablet(window[0] + at[0], window[1] + at[1], width, height))
        time.sleep(0.2)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)

    def shot(name):
        folder = os.path.join(ROOT, "build", "filterlists")
        os.makedirs(folder, exist_ok=True)
        R.write_png(os.path.join(folder, name + ".png"), guest.screendump())

    def load(n, want, what):
        guest.sendkey("ctrl-l")
        time.sleep(0.3)
        mark = len(guest.seen)
        for c in base + "page%d" % n:
            guest.sendkey({":": "shift-semicolon", "/": "slash", ".": "dot"}.get(c, c))
        guest.sendkey("ret")
        until(r"jetski: loaded [^\r\n]*page%d\b" % n, "page %d" % n, mark)
        time.sleep(1)
        got = [s for s in SCRIPTS if "%s.js?%d" % (s, n) in asked]
        if got != want:
            fails.append("%s, the page asked for %s, not %s" % (what, got, want))

    def settings():
        mark = len(guest.seen)
        guest.sendkey("ctrl-comma")
        said = until(r"jetski: settings' lists, ([^\r\n]*)[\s\S]*jetski: settings' privacy", "Settings", mark)
        return places(said.group(1))

    def scrolled(at, names, way="wheel-down"):
        """Settings scrolled as far as it goes, and where `at` puts `names` then."""
        guest.mouse_to(*R._to_tablet(window[0] + 300, window[1] + 500, width, height))
        time.sleep(0.2)
        moved = -1
        while True:
            mark = len(guest.seen)
            guest.mouse_button(True, way)
            time.sleep(0.05)
            guest.mouse_button(False, way)
            now = int(until(r"jetski: settings scrolled to (\d+)", "Settings to scroll", mark).group(1))
            if now == moved:
                now -= at["scrolled"][0]
                return {n: (x, y - now) if n in names else (x, y) for n, (x, y) in at.items()}
            moved = now

    def places(text):
        return {n: (int(x), int(y)) for n, x, y in re.findall(r"([\w-]+) (\d+),(-?\d+)", text)}

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")
        time.sleep(1)
        at_prompt("filters update added-test", r"added-test: fetched[\s\S]*done ok", "the list fetched")
        at_prompt("filters update added-test", r"added-test: not changed[\s\S]*done ok", "the same list again")
        at_prompt("filters test http://ads.example/banner.js", r"blocked by Test List: /banner\.js",
                  "the filter that blocks an address")
        at_prompt("filters test http://ads.example/other.js", r"not blocked", "an address nothing blocks")

        mark = len(guest.seen)
        guest.type("wm jetski:%spage1" % base)
        where = until(r"wm: window JetSki at (\d+),(\d+)", "JetSki's window", mark, 120)
        window = (int(where.group(1)), int(where.group(2)))
        until(r"webkit: rules home-added-test ready", "the list compiled", mark, 120)
        until(r"jetski: loaded [^\r\n]*page1\b", "the first page", mark, 120)
        width, height, _ = R.parse_ppm(guest.screendump())
        time.sleep(1)
        got = [s for s in SCRIPTS if "%s.js?1" % s in asked]
        if got != ["mine"]:
            fails.append("with the list, the page asked for %s, not mine alone" % got)

        # 2. A person's own filters.
        at = settings()
        shot("opened")
        at = scrolled(at, ("own",))
        press(at["own"])
        time.sleep(0.4)
        mark = len(guest.seen)
        for key in ("slash m i n e dot j s ret shift-2 shift-2 slash p l a y e r dot j s ret "
                    "x shift-4 c s p equal a").split():
            guest.sendkey(key)
        kept = until(r"jetski: own filters kept, (\d+) lines do nothing", "the filters kept", mark)
        until(r"webkit: rules home-own ready", "the filters compiled", mark)
        until(r"webkit: rules home-added-test ready", "the list compiled with the exception", mark)
        if kept.group(1) != "1":
            fails.append("%s lines were said to do nothing, not 1" % kept.group(1))
        time.sleep(1)
        shot("settings")
        if not reddish(guest.screendump()):
            fails.append("the line that does nothing is not underlined")
        load(2, ["player"], "with a person's own filters")

        # 3. A newer copy.
        SERVED["list"] = LIST % ("2", "/player.js\n")
        at = settings()
        at = scrolled(at, ("update",))
        mark = len(guest.seen)
        press(at["update"])
        until(r"jetski: the lists fetched, done", "Update Now", mark, 120)
        until(r"webkit: rules home-added-test ready", "the newer list compiled", mark)
        time.sleep(1)
        shot("updated")
        load(3, ["banner", "player"], "with a newer list")

        # 4. All of it off.
        at = scrolled(settings(), ("blocking",), "wheel-up")
        mark = len(guest.seen)
        press(at["blocking"])
        until(r"jetski: blocking everywhere off", "blocking off", mark)
        until(r"webkit: 0 rule lists wanted", "no list wanted", mark)
        load(4, list(SCRIPTS), "with blocking off everywhere")
    except Exception as e:                                  # noqa: BLE001 - said below
        shot("failed")
        fails.append("the machine did not get there: %s" % (str(e).splitlines() or [type(e).__name__])[0])
    finally:
        guest.close()
        server.shutdown()

    with open(os.path.join(ROOT, "build", "filterlists", "serial.txt"), "w") as f:
        f.write(guest.seen)
    if " died: " in guest.seen:
        fails.append("something died: %s" % re.findall(r"[^\r\n]* died: [^\r\n]*", guest.seen)[:2])
    if fails:
        print("FAIL: the filter lists:\n  " + "\n  ".join(fails))
        print("\n".join(guest.seen.splitlines()[-30:]))
        return 1

    print("PASS: the filter lists - one fetched, the same again not converted, an address and the filter "
          "that blocks it; a person's own filters over every list, one line said to do nothing; a newer "
          "copy by Update Now; and all of it off")
    return 0


if __name__ == "__main__":
    sys.exit(main())

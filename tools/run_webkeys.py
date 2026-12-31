#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Keys in a web page (`docs/keys.md` K6), `x86-webkeys`.

The Latin American layout is chosen, and keys are pressed on QEMU's PS/2
keyboard over a page that says every keydown and keyup it hears:

1. a letter goes down when it is pressed and comes up when it is let go;
2. a letter held repeats, each repeat saying so, and comes up once;
3. the keys around ñ say the place they are in, and what they typed;
4. an accent and its letter arrive as one character, and as two when they do
   not join;
5. an arrow with Shift, and Return.

Controls: `KOSMOS_WEBKEYS_BREAK=tap` tells the page down and up at once, as
before; `=placeless` never says which key it was. Each must fail.

Usage: run_webkeys.py [kernel image] [apps folder]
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

import jetski_files                                          # noqa: E402
import scratch                                               # noqa: E402
import run_tracking as T                                     # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
APPS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "build", "user-x86_64", "apps")
WORK = scratch.directory("webkeys")
HOME_DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
KEPT = os.path.join(ROOT, "build", "webkeys")
BROKEN = os.environ.get("KOSMOS_WEBKEYS_BREAK")

CONTROLS = {
    "tap": [('web.key(c, ev.again and "again" or "down", ev.code, ev.mods & 1 ~= 0)', "web.key(c)"),
            ('if was then pcall(was.page.key, was.page, was.key, "up", ev.code, ev.mods & 1 ~= 0) end', "")],
    "placeless": [('web.key(c, ev.again and "again" or "down", ev.code, ev.mods & 1 ~= 0)',
                   'web.key(c, ev.again and "again" or "down")')],
}

# The page writes its log to its title, which JetSki says, a line at a time.
PAGE = """<!doctype html><html><head><meta charset="utf-8"><title>Keys ready</title></head>
<body style="background:#fff"><textarea id="t" rows="8" cols="60" autofocus></textarea>
<script>
var t = document.getElementById("t"), log = [], n = 0, again = 1;
t.focus();
function say(e) {
  if (e.repeat && log.length && log[log.length - 1].indexOf("again") == 0) again++;
  else log.push((e.type == "keydown" ? (e.repeat ? "again" : "down") : "up") + ":" + e.key + ":" + e.code +
           (e.shiftKey ? ":shift" : ""));
  clearTimeout(say.later);
  say.later = setTimeout(function () {
    document.title = "Keys " + (++n) + " " + log.join(" ").replace("again", "again" + again) + " =" + t.value.replace(/\\n/g, "/");
    log = [];
    again = 1;
  }, 900);
}
t.addEventListener("keydown", say);
t.addEventListener("keyup", say);
</script></body></html>
""".encode()


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200 if self.path == "/" else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        if self.path == "/":
            self.wfile.write(PAGE)

    def log_message(self, *args):
        pass


def main():
    built = os.path.join(APPS, "webkit.elf")
    if not os.path.exists(built):
        print("FAIL: no %s - `make ARCH=x86_64 apps` builds it" % built)
        return 1

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()

    image = os.path.join(WORK, "webkit.elf")
    subprocess.run([("x86_64-elf-" if "x86_64" in IMAGE else "aarch64-elf-") + "objcopy", "--strip-debug", built, image], check=True)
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
    setattr(R, board, [("1G" if a == "512M" else a) for a in getattr(R, board)] + [
        "-netdev", "user,id=net0", "-device", R.device(IMAGE, "net") + ",netdev=net0"])

    os.makedirs(KEPT, exist_ok=True)
    failed = []
    guest = R.Guest(IMAGE, 600)

    def until(pattern, what, since, seconds=30):
        got = T.said(guest, since, pattern, seconds)
        if not got:
            raise RuntimeError("no %s: %s" % (what, T.last_words(guest, since)))
        return got

    def press(chord, hold=30):
        guest._connect_monitor()
        guest._drain_monitor()
        guest.monitor.sendall(("sendkey %s %d\n" % (chord, hold)).encode())
        time.sleep(hold / 1000 + 0.05)
        guest._drain_monitor()

    def heard(what, *chords, hold=30):
        """What the page said of these keys, and its field after them."""
        since = len(guest.seen)
        for chord in chords:
            press(chord, hold)
        said = until(r"jetski: title Keys \d+ ([^\r\n]*) =([^\r\n]*)", "word of " + what, since)
        print("  %-12s %s =%s" % (what, said.group(1), said.group(2)))
        return said.group(1).split(" "), said.group(2)

    def expect(what, got, wanted):
        if got != wanted:
            failed.append("%s: heard %s, not %s" % (what, got, wanted))

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")
        mark = len(guest.seen)
        guest.type("keyboard latam")
        until(r"Spanish \(Latin American\)", "the layout", mark)
        mark = len(guest.seen)
        guest.type("wm jetski:http://10.0.2.2:%d/" % server.server_address[1])
        until(r"jetski: title Keys ready", "the page", mark, 120)
        time.sleep(1.5)

        expect("a letter", heard("a letter", "q"), (["down:q:KeyQ", "up:q:KeyQ"], "q"))

        keys, _ = heard("held", "w", hold=1200)
        if not re.fullmatch(r"down:w:KeyW again([2-9]|\d\d+):w:KeyW up:w:KeyW", " ".join(keys)):
            failed.append("a letter held: heard %s" % keys)

        press("ctrl-a")
        time.sleep(1.6)
        expect("ñ", heard("ñ", "semicolon"),
               (["down:ñ:Semicolon", "up:ñ:Semicolon"], "ñ"))
        expect("<", heard("<", "less"),
               (["down:<:IntlBackslash", "up:<:IntlBackslash"], "ñ<"))
        keys, field = heard("an accent", "bracket_left", "e")
        if field != "ñ<é" or [k for k in keys if k.startswith("down:é")] != ["down:é:KeyE"]:
            failed.append("an accent and its letter: heard %s, and the field holds %s" % (keys, field))
        keys, field = heard("no accent", "bracket_left", "x")
        if field != "ñ<é´x" or "down:x:KeyX" not in keys:
            failed.append("an accent that does not join: heard %s, and the field holds %s" % (keys, field))
        keys, _ = heard("Shift Left", "shift-left")
        if "down:ArrowLeft:ArrowLeft:shift" not in keys \
                or not any(k.startswith("up:ArrowLeft") for k in keys):
            failed.append("Shift with an arrow: heard %s" % keys)
        press("end")
        time.sleep(1.6)
        expect("Return", heard("Return", "ret"), (["down:Enter:Enter", "up:Enter:Enter"], "ñ<é´x/"))
    except RuntimeError as why:
        failed.append(str(why))
    finally:
        try:
            R.write_png(os.path.join(KEPT, "keys.png"), guest.screendump())
        except Exception:                       # noqa: BLE001 - the machine may be gone
            pass
        guest.close()
        server.shutdown()

    with open(os.path.join(KEPT, "serial.txt"), "w") as f:
        f.write(guest.seen)
    if failed:
        print("FAIL: keys in a web page:\n  %s\n  (the machine's words in %s)"
              % ("\n  ".join(failed), os.path.join(KEPT, "serial.txt")))
        return 1
    print("PASS: keys in a web page - down when pressed and up when let go, repeats said to be "
          "repeats, ñ and < by their places, an accent with its letter as one character, Shift "
          "with an arrow, and Return")
    return 0


if __name__ == "__main__":
    sys.exit(main())

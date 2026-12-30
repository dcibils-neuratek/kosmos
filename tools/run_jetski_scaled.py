#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""JetSki sharp at every scale of the desktop (`docs/ui.md` 16.18).

A page is opened at 100%, and the scale is changed to 125% and 150% under it,
then JetSki is opened afresh at 125%. It has a row of stripes for each scale,
one pixel of the screen wide at that scale: each must come out one pixel wide,
which a picture drawn at 100% and stretched cannot show. The page must be as
wide in CSS pixels as it was, and a click on its link must land.

Control: `KOSMOS_JETSKI_SCALED_BREAK=stretched` opens JetSki's window without
`sharp`, as it was before 0.12.530, and the stripes at 125% must fail.

Usage: run_jetski_scaled.py IMAGE [APPS]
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
APPS = sys.argv[2] if len(sys.argv) > 2 else "build/user-x86_64-test/apps"
WORK = scratch.directory("jetski-scaled")
HOME_DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
BROKEN = os.environ.get("KOSMOS_JETSKI_SCALED_BREAK", "")
CONTROLS = {"stretched": [("resizable = true, sharp = true }", "resizable = true }")]}

# A row a scale, by its own colour, on one ground.
ROWS = {100: (255, 0, 255), 125: (255, 0, 0), 150: (0, 0, 0)}
GROUND = (0, 255, 0)
STRIPES = 160


def row(n, pct, colour):
    """`STRIPES` pixels of the screen at `pct`, every other one `colour`."""
    one = 100 / pct
    return ('<div class=row style="top:%dpx;width:%.4fpx">%s</div>' % (
        10 + 50 * n, STRIPES * one, "".join(
            '<i style="left:%.4fpx;width:%.4fpx;background:rgb%s"></i>' % (2 * k * one, one, colour)
            for k in range(STRIPES // 2))))


PAGE = ("""<!doctype html><html><head><title>Stripes</title><style>
body { margin: 0; background: #fff; font: 16px sans-serif }
.row { position: absolute; left: 40px; height: 40px; background: #0f0 }
.row i { position: absolute; top: 0; height: 40px }
a { position: absolute; left: 40px; top: 170px; width: 200px; height: 60px; background: #00f; color: #fff }
p { position: absolute; left: 40px; top: 250px; width: 700px }
</style></head><body>%s<a href="/two.html">The link</a>
<p>Every window in Kosmos is drawn at the size it is shown, words, lines and pictures.</p>
<script>
function say() { document.title = "Wide " + innerWidth + " tall " + innerHeight }
say(); addEventListener("resize", say)
</script></body></html>""" % "".join(row(n, *r) for n, r in enumerate(ROWS.items()))).encode()
TWO = b"<!doctype html><html><head><title>Arrived</title></head><body>Two</body></html>"

SCALE = 'fs.send("/Running/wm", { type = "scale", pct = math.tointeger(tonumber(args)) })\n'
OPEN = ('fs.send("/Running/wm", { type = "launch", wait = false, args = args,\n'
        '  program = "/Kosmos/Apps/JetSki/jetski.lua" })\n')
CLOSE = 'for _, p in ipairs(sys.processes()) do if p.name == "jetski" then sys.kill(p.id) end end\n'


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = {"/": PAGE, "/two.html": TWO}.get(self.path)
        self.send_response(200 if body else 404)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body or b"")))
        self.end_headers()
        self.wfile.write(body or b"")

    def log_message(self, *args):
        pass


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


def stripes(dump, pct, R):
    """Where the row for `pct` is, how wide each of its stripes is, and how
    many pixels across it are neither colour: `(x, y, widths, others)`."""
    ours = (ROWS[pct], GROUND)
    w, h, px = R.parse_ppm(dump)

    def line(y):
        got = px[y * w * 3:(y + 1) * w * 3]
        return [tuple(got[i:i + 3]) for i in range(0, len(got), 3)]

    # The lines with the ground in them, and this row's colour beside it.
    rows = [y for y in range(0, h, 4) if bytes(GROUND) in px[y * w * 3:(y + 1) * w * 3]]
    rows = [(y, line(y)) for y in rows]
    rows = [(y, c) for y, c in rows
            if sum(1 for a, b in zip(c, c[1:]) if set((a, b)) == set(ours)) > STRIPES // 4]
    if not rows:
        return None
    across = rows[len(rows) // 2][1]
    at = [x for x, c in enumerate(across) if c == GROUND]
    if across[at[0] - 1] == ours[0]:
        at.insert(0, at[0] - 1)
    left, right = at[0], at[-1]
    widths, others, last = [], 0, None
    for c in across[left:right + 1]:
        others += c not in ours
        if c == last:
            widths[-1] += 1
        else:
            widths.append(1)
        last = c
    return left, rows[0][0], widths, others


def main():
    built = os.path.join(APPS, "webkit.elf")
    if not os.path.exists(built):
        print("FAIL: no %s - `make ARCH=x86_64 apps` builds it" % built)
        return 1

    image = os.path.join(WORK, "webkit.elf")
    subprocess.run(["x86_64-elf-objcopy", "--strip-debug", built, image], check=True)
    texts = jetski_files.read()
    jetski_files.tried(CONTROLS)
    for old, new in CONTROLS.get(BROKEN, []):
        jetski_files.change(texts, old, new, "the control " + BROKEN)
    files = jetski_files.install(texts, WORK) + [(image, "/Home/System/WebKit/webkit.elf")]
    megabytes = sum(os.path.getsize(src) for src, _ in files) // (1 << 20)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", HOME_DISK, str(megabytes + 32)]
                   + ["%s:%s" % f for f in files], check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = HOME_DISK

    server = Server(("0.0.0.0", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    address = "http://10.0.2.2:%d/" % server.server_address[1]

    import run_screenshot as R                              # noqa: E402 - after the disk
    import run_servers as S                                 # noqa: E402
    R.X86_ARGS = [("1G" if a == "512M" else a) for a in R.X86_ARGS]

    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(IMAGE, telnet, web, extra=("-fw_cfg", "name=opt/kosmos/fb,string=1920x1440"))
    fails, checks, wide = [], 0, None

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(complaint)
        return ok

    def look(pct, since, how):
        """The page as it is at `pct`: its stripes, its width, its link."""
        nonlocal wide
        want, found, dump = 1, None, None
        for _ in range(40):
            dump = guest.screendump()
            found = stripes(dump, pct, R)
            if found and set(found[2]) == {want} and not found[3]:
                break
            time.sleep(0.5)
        with open(os.path.join(ROOT, "build", "x86_64", "kosmos-jetski-%s.ppm" % how), "wb") as f:
            f.write(dump)
        check(found and set(found[2]) == {want} and len(found[2]) == STRIPES and not found[3],
              "%s: its stripes are not %d pixel wide each, of two colours: %s" % (
                  how, want, found and "widths %s, %d other pixels" % (sorted(set(found[2])), found[3])))
        said = re.findall(r"jetski: title Wide (\d+) tall (\d+)", guest.seen)
        size = tuple(int(v) for v in said[-1]) if said else None
        wide = wide or size
        check(size and abs(size[0] - wide[0]) <= 1 and abs(size[1] - wide[1]) <= 1,
              "%s: the page is %s CSS pixels, and was %s" % (how, size, wide))
        return found

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(SCALE.encode(), "/Temporary/scale.lua")
        session.put(OPEN.encode(), "/Temporary/open.lua")
        session.put(CLOSE.encode(), "/Temporary/close.lua")

        session.run("/Temporary/open.lua " + address)
        guest.wait_for("jetski: title Wide ", "the page shown")
        look(100, 0, "100")

        for pct in (125, 150):
            mark = len(guest.seen)
            session.run("/Temporary/scale.lua %d" % pct)
            if BROKEN != "stretched":
                guest.wait_for("jetski: drawn at %d%%" % pct, "JetSki told the scale", since=mark)
            look(pct, mark, str(pct))

        # Opened at a scale, rather than told of one, and its link pressed.
        session.run("/Temporary/close.lua")
        time.sleep(2)
        session.run("/Temporary/scale.lua 125")
        time.sleep(1)
        mark = len(guest.seen)
        session.run("/Temporary/open.lua " + address)
        guest.wait_for("jetski: title Wide ", "the page shown again", since=mark)
        found = look(125, mark, "opened-at-125")

        if found:
            w, h, _ = R.parse_ppm(guest.screendump())
            # The link's middle: 100 across from its row's left, 140 below its top.
            guest.mouse_to(*R._to_tablet(found[0] + 100 * 125 // 100, found[1] + 140 * 125 // 100, w, h))
            time.sleep(0.4)
            guest.mouse_button(True)
            time.sleep(0.15)
            guest.mouse_button(False)
            try:
                guest.wait_for("jetski: title Arrived", "the link followed", since=mark)
                check(True, "")
            except Exception as e:                          # noqa: BLE001 - said below
                check(False, "a click on the link at 125%% did not land: %s" % str(e).splitlines()[0])
    except Exception as e:                                  # noqa: BLE001 - said below
        fails.append("the machine did not get there: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()
        server.shutdown()

    if " died: " in guest.seen:
        fails.append("something died: %s" % re.findall(r"[^\r\n]* died: [^\r\n]*", guest.seen)[:2])

    if fails:
        print("FAIL: JetSki at the desktop's scales:\n  " + "\n  ".join(fails))
        tail = [line for line in guest.seen.splitlines() if "jetski:" in line]
        print("  JetSki said: " + " | ".join(t.strip() for t in tail[-10:]))
        return 1

    print("PASS: %d checks on JetSki at 100, 125 and 150%%: stripes one pixel of the screen wide drawn "
          "as they are, the page as wide as it was, and a click on its link landing." % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Updating at login, shown while it happens (`docs/updating.md`, drawn in
`docs/updating.html`).

Diego, 6 December 2026: "we need a progress bar of the installation
progress because you cant run certain apps until that is done".

A package server on this Mac offers four packages, in an index that lists
`front` - an application - before `base`, the package it depends on, as the
real index lists JetSki before WebKit; and `middle` and `late`, two more
applications. The guest installs them all, and then the server is given
another build of each - the netboot's situation - served slowly, so the
update takes seconds. `systemapps`, started as the window manager starts it
at login:

  1. **posts one banner that stays and fills**: "Updating 4 packages",
     changed in place with a progress that grows;
  2. **brings base before front**, though the index lists front first
     (`packages.plan`);
  3. **a click on `late` while it is still waiting** brings it at once,
     beside the update, and its window opens on the new copy - and the
     update finds it brought when it gets there;
  4. **ends with the notification `packages.announce` posts**, "4 packages
     updated", and the banner over.

Then Do Not Disturb, and a third build:

  5. **no banner, the strip's ring**, which Quick settings' row explains;
  6. **the server killed mid-way** gives an alert, shown under Do Not
     Disturb as well - "0 of 4 packages updated", Try Again and Details -
     and the rest not tried;
  7. **Try Again**, pressed on the alert with the server back, brings them
     and says so.

And last:

  8. **an application that is current, clicked while what it needs is still
     coming**, opens when that is in;
  9. **twenty applications waiting**, more than one message holds: the
     Deskbar still hears of its windows, and the pad marks all twenty.

A screendump of each moment is kept beside the drawing's, in
`build/x86_64/updating-*.png`.

Usage: run_updating.py IMAGE
"""

import base64
import hashlib
import http.server
import io
import os
import random
import re
import socket
import subprocess
import sys
import threading
import time
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

# A disk for /Home: a package comes down onto a disk (`packages.lua`).
_DISK = os.path.join(scratch.directory("updating"), "disk.img")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "32"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))
os.environ["KOSMOS_DISK"] = _DISK

import packages as P                                        # noqa: E402
import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

STAMP = P.stamp()
SHOTS = os.path.join(os.path.dirname(HERE), "build", "x86_64")

# Each application opens a window named for its copy, and stays: what a
# person sees open says which copy opened.
APP = """-- kosmos: application
-- kosmos: name {title}
-- kosmos: section applications
-- kosmos: icon app
local ui = use("/Kosmos/Libraries/ui.lua")
local w = ui.window{{ title = "{title} {version}", w = 360, h = 160, x = 300, y = 300 }}
print("{name}: ran, copy {version}")
w:run()
"""

PREFS = ('local ok = fs.write("/Home/Preferences/notifications", { dnd = (args == "on") })\n'
         'print("DND " .. tostring(ok))\n')
LAUNCH = ('local r = fs.send("/Running/wm", { type = "launch", program = args, wait = false })\n'
          'print("LAUNCH " .. tostring(r and r.ok))\n')


def pad(n, seed):
    """`n` bytes of text that do not compress: a download of about that
    size, so the bar has something to fill."""
    rnd = random.Random(seed)
    return base64.b64encode(bytes(rnd.getrandbits(8) for _ in range(n * 3 // 4))).decode()


def package(name, title, version, files, depends="", section=""):
    out = io.BytesIO()
    folder = title.replace(" ", "")
    lines = "".join("file        %d %s %s\n" % (len(t), hashlib.sha256(t.encode()).hexdigest(), n)
                    for n, t in sorted(files.items()))
    f = {"name": name, "title": title, "kind": "application", "about": "a test's",
         "version": version, "build": "test", "protocols": STAMP,
         "into": "/Home/Apps/" + folder, "icon": "", "section": section, "needs": "",
         "depends": depends, "bytes": sum(len(t) for t in files.values()),
         "sums": hashlib.sha256(lines.encode()).hexdigest()[:16]}

    with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
        z.writestr(folder + "/package.txt", P.facts_text(f) + lines)
        for n, t in files.items():
            z.writestr(folder + "/" + n, t)

    zipped = out.getvalue()
    return zipped, dict(f, zip=len(zipped))


def build(version):
    """The four packages at `version`, in the index's order: front first."""
    def app(name, title, size):
        return {name + ".lua": APP.format(name=name, title=title, version=version),
                "pad.txt": pad(size, name + version)}

    return [
        ("front",) + package("front", "Front", version, app("front", "Front", 20000),
                             depends="base", section="applications"),
        ("base",) + package("base", "Base", version, {"lib.txt": pad(1400000, "base" + version)}),
        ("middle",) + package("middle", "Middle", version, app("middle", "Middle", 500000),
                              section="applications"),
        ("late",) + package("late", "Late", version, app("late", "Late", 500000),
                            section="applications"),
    ]


MANY = 20


def many(version):
    """Twenty small applications, the first with enough in it to take a while."""
    out = []

    for i in range(1, MANY + 1):
        name, title = "many%02d" % i, "Application Number %02d" % i
        files = {name + ".lua": APP.format(name=name, title=title, version=version),
                 "pad.txt": pad(600000 if i == 1 else 200, name + version)}
        out.append((name,) + package(name, title, version, files, section="applications"))

    return out


class Server:
    """The packages, served a piece at a time - and `dead`, the server gone:
    every connection closed where it stands, a download cut in the middle."""

    def __init__(self):
        self.offered, self.served = [], {}
        self.fetched = {}                   # archive -> times it was asked for
        self.slow = 0.0
        self.dead = False
        me = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if me.dead:
                    self.connection.shutdown(socket.SHUT_RDWR)
                    return

                if self.path == "/index.txt":
                    body = "".join("\n" + P.facts_text(f) + "zip         %d\n" % f["zip"]
                                   for f in me.offered).encode()
                else:
                    body = me.served.get(self.path[1:])
                    me.fetched[self.path[1:]] = me.fetched.get(self.path[1:], 0) + 1

                if body is None:
                    self.send_error(404)
                    return

                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()

                for at in range(0, len(body), 16384):
                    if me.dead:
                        self.connection.shutdown(socket.SHUT_RDWR)
                        return
                    self.wfile.write(body[at:at + 16384])
                    if me.slow and self.path != "/index.txt":
                        time.sleep(me.slow)

            def log_message(self, *a):
                pass

        self.httpd = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Handler)
        self.httpd.daemon_threads = True
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def offer(self, packages):
        self.offered = [f for _, _, f in packages]
        self.served = {name + ".zip": z for name, z, _ in packages}


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    server = Server()
    server.offer(build("1.0"))

    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web,
                   extra=("-fw_cfg", "name=opt/kosmos/packages,string=10.0.2.2:%d" % server.port))
    checks, fails = 0, []
    said = {}

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(complaint)

    def maybe(text, what, since, seconds=None):
        old = guest.timeout
        if seconds:
            guest.timeout = seconds
        try:
            return guest.wait_for_line(text, what, since)
        except Exception:                  # noqa: BLE001 - its check says
            return None
        finally:
            guest.timeout = old

    def shot(name):
        data = guest.screendump()
        R.write_png(os.path.join(SHOTS, "updating-%s.png" % name), data)
        return data

    def click(x, y):
        width, height, _ = R.parse_ppm(guest.screendump())
        guest.mouse_to(*R._to_tablet(x, y, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)
        time.sleep(0.4)

    def progresses(since, until=None):
        text = guest.seen[since:until]
        return [int(v) for v in re.findall(r"notifications: banner \d+ now Updating 4 packages, (\d+)/1000",
                                           text)]

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(PREFS.encode(), "/Temporary/dnd.lua")
        session.put(LAUNCH.encode(), "/Temporary/launch.lua")

        # The first copies, installed as a person would.
        out = session.run("pkg install front middle late").decode(errors="replace")
        check("late - 1.0 in /Home/Apps/Late" in out and "base - 1.0" in out,
              "the first copies were not installed: %r" % out[-800:])
        session.run("notify --clear")
        time.sleep(6)                       # its banner, gone

        # ---- 1 to 4: another build, and the update ----
        server.offer(build("2.0"))
        server.fetched = {}
        server.slow = 0.04
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua systemapps")

        order = maybe("systemapps: 4 packages to bring, ", "the update's plan", mark, 60)
        said["order"] = order
        check(order is not None and order.endswith("in this order: base, front, middle, late"),
              "the update was not planned with base before front: %r" % order)

        banner = maybe("notifications: banner ", "the update's banner", mark, 30)
        check(banner is not None and "Updating 4 packages" in banner,
              "no banner said the update was under way: %r" % banner)

        maybe("wm: the update at login is running", "the window manager following", mark, 30)
        maybe("systemapps: base here is ", "base coming", mark, 30)
        time.sleep(1.5)
        shot("1-under-way")
        check("deskbar: the update at login under way" in guest.seen[mark:],
              "the Deskbar was not told of the update: %r" % guest.seen[mark:][-1200:])

        # The launcher pad, its tiles marked.
        pad = len(guest.seen)
        session.run("/Temporary/launch.lua launchpad")
        marked = maybe(" marked by the update at login", "the pad's marks", pad, 20)
        check(marked is not None, "the launcher pad's tiles were not marked: %r"
              % guest.seen[pad:][-800:])
        time.sleep(1.0)
        shot("1-launchpad")
        click(1000, 1060)

        # A click on late, still waiting its turn.
        clicked = len(guest.seen)
        session.run("/Temporary/launch.lua /Home/Apps/Late/late.lua")
        routed = maybe("wm: /Home/Apps/Late/late.lua is ", "the click routed", clicked, 20)
        # "waiting", or "coming" once its dependencies are under way.
        check(routed is not None and re.match(r"(waiting|coming) in the update at login: brought now", routed),
              "a click on late during the update was not brought through it: %r" % routed)
        time.sleep(1.0)
        shot("2-clicked")

        late = maybe("late: ran, copy ", "late opened", clicked, 90)
        check(late == "2.0", "late did not open on its new copy: %r" % late)

        ended = maybe('"4 packages updated" from /Kosmos/Programs/systemapps.lua', "the end", mark, 120)
        check(ended is not None, "the update did not end with \"4 packages updated\": %r"
              % guest.seen[mark:][-1500:])
        time.sleep(1.0)
        shot("4-done")

        seen = guest.seen[mark:]
        base_in = seen.find("systemapps: base is in ")
        front_from = seen.find("systemapps: front here is ")
        check(0 <= base_in < front_from,
              "front was fetched before base was in: base at %d, front at %d" % (base_in, front_from))
        # Installed once: by the click, which the update then finds, or by the
        # update, which the click's install waits for.
        check(server.fetched.get("late.zip") == 1,
              "late was fetched %r times during the update, not once" % server.fetched.get("late.zip"))
        grown = progresses(mark)
        said["progress"] = grown[:3] + ["..."] + grown[-3:] if len(grown) > 6 else grown
        check(len(set(grown)) >= 3 and grown == sorted(grown) and grown[-1] > grown[0],
              "the banner's progress did not grow: %r" % grown)
        check(re.search(r"notifications: banner \d+ over", seen) is not None,
              "the banner did not go when the update was over: %r" % seen[-1500:])
        check("wm: the update at login is over" in seen,
              "the window manager did not see the update end: %r" % seen[-1200:])

        # ---- 5 to 7: Do Not Disturb, a third build, the server killed ----
        session.run("/Temporary/dnd.lua on")
        server.offer(build("3.0"))
        server.slow = 0.25
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua systemapps")

        maybe("systemapps: base here is ", "base coming again", mark, 60)
        # The strip's ring, or the one bar's tray's: said where it is.
        deadline, ring = time.monotonic() + 8, None
        while ring is None and time.monotonic() < deadline:
            guest._read_available()
            ring = re.search(r"deskbar: the update ring at \d+|deskbar: the tray at [^\n]*update \d+,\d+",
                             guest.seen[mark:])
            time.sleep(0.2)
        check(ring is not None and "deskbar: the update at login under way" in guest.seen[mark:],
              "no ring in the strip under Do Not Disturb: %r" % guest.seen[mark:][-1200:])
        # The notifications' own process says it, a moment after the strip.
        held = maybe(" held, Do Not Disturb", "the banner held", mark, 20)
        check(held is not None
              and re.search(r"notifications: banner \d+, Updating", guest.seen[mark:]) is None,
              "the progress banner was not held under Do Not Disturb: %r" % guest.seen[mark:][-1200:])
        time.sleep(1.0)
        shot("5-dnd")

        q = len(guest.seen)
        session.run("/Temporary/launch.lua quick")
        row = maybe("quick: the update's row: ", "Quick settings' row", q, 30)
        check(row is not None and " of 4 done" in row,
              "Quick settings did not carry the update's row: %r" % row)
        time.sleep(1.5)
        shot("5-quick")
        guest.mouse_to(*R._to_tablet(200, 600, *R.parse_ppm(guest.screendump())[:2]))
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)

        # The server gone, base half fetched.
        time.sleep(0.5)
        server.dead = True
        alert = maybe('"0 of 4 packages updated", an alert, from /Kosmos/Programs/systemapps.lua',
                      "the alert", mark, 90)
        check(alert is not None, "the server's going did not end in an alert: %r"
              % guest.seen[mark:][-1500:])
        stopped = maybe("systemapps: the package server stopped answering during ", "stopped", mark, 1)
        check(stopped is not None and stopped.startswith("base; the 3 after it were not tried"),
              "the update did not stop at the first package it could not fetch: %r" % stopped)
        place = maybe(" button Try Again at ", "the Try Again button", mark, 30)
        m = re.match(r"(\d+),(\d+) (\d+)x(\d+)", place or "")
        check(m is not None, "the alert was not shown under Do Not Disturb with Try Again: %r"
              % guest.seen[mark:][-1500:])
        time.sleep(1.0)
        shot("3-server-gone")

        # Try Again, the server back.
        server.dead = False
        again = len(guest.seen)

        if m:
            x, y, w, h = (int(v) for v in m.groups())
            click(x + w // 2, y + h // 2)

        started = maybe("notifications: Try Again started systemapps", "Try Again", again, 20)
        check(started is not None, "Try Again did not start the update again: %r"
              % guest.seen[again:][-1200:])
        finished = maybe('"4 packages updated" from /Kosmos/Programs/systemapps.lua', "the end again",
                         again, 150)
        check(finished is not None, "Try Again did not finish the update: %r"
              % guest.seen[again:][-1500:])
        copy = session.run('/Temporary/launch.lua /Home/Apps/Late/late.lua').decode(errors="replace")
        late3 = maybe("late: ran, copy ", "late, third", again, 60)
        check(late3 == "3.0", "late did not open on the third copy after Try Again: %r %r" % (late3, copy))

        # ---- 8: only what an application stands on has another copy ----
        # Front is the server's already, and base, which it needs, is coming.
        fresh = {name: (name, z, f) for name, z, f in build("4.0")}
        server.offer([fresh["base"] if name == "base" else (name, z, f)
                      for name, z, f in build("3.0")])
        server.slow = 0.04
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua systemapps")
        maybe("systemapps: base here is ", "base coming alone", mark, 30)
        maybe("wm: the update at login is running", "the window manager following", mark, 30)
        session.run("/Temporary/launch.lua /Home/Apps/Front/front.lua")
        routed = maybe("wm: /Home/Apps/Front/front.lua is ", "the click on front", mark, 10)
        front = maybe("front: ran, copy ", "front opened", mark, 90)
        maybe("systemapps: base is in ", "base in", mark, 60)
        seen = guest.seen[mark:]
        check(routed is not None and front == "3.0"
              and 0 < seen.find("systemapps: base is in ") < seen.find("front: ran, copy "),
              "front was opened before the base it needs was in: %r %r" % (routed, front))

        # ---- 9: twenty applications waiting, more than one message holds ----
        server.slow = 0.0
        server.offer(many("1.0"))
        session.run("pkg install " + " ".join(name for name, _, _ in many("1.0")))
        server.offer(many("2.0"))
        server.slow = 0.2
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua systemapps")
        maybe("systemapps: many01 here is ", "the first of twenty coming", mark, 30)
        barred = maybe("deskbar: the update at login under way", "the Deskbar told", mark, 10)
        session.run("/Temporary/launch.lua launchpad")
        maybe(" marked by the update at login", "the pad's marks", mark, 20)
        time.sleep(1.0)
        guest._read_available()
        waiting = re.findall(r"(\d+)[^\n]* marked by the update at login", guest.seen[mark:])
        check(barred is not None and "wm: reply for " not in guest.seen,
              "with %d applications waiting, the window manager's answers did not reach the "
              "Deskbar: %r" % (MANY, re.findall(r"wm: reply for [^\n]*", guest.seen)[:2]))
        check(str(MANY) in waiting, "the launcher pad marked %r of %d applications waiting"
              % (waiting, MANY))
    finally:
        transcript = guest.seen
        guest.close()
        server.httpd.shutdown()

    if fails:
        print("FAIL: %d of %d checks on updating at login:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        print("--- the guest said ---\n" + transcript[-4000:])
        return 1

    print("the update said: %s; progress %s" % (said.get("order"), said.get("progress")))
    print("PASS: %d checks on updating at login (one banner that stays and fills; base "
          "before front though the index lists front first; a click on late while it waited "
          "brought it at once and opened its new copy; \"4 packages updated\" at the end; under "
          "Do Not Disturb no banner, the strip's ring and Quick settings' row; the server "
          "killed mid-way gave an alert shown anyway, with Try Again, which finished the "
          "update; an application opened after what it needs came in; "
          "twenty applications waiting, each marked)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

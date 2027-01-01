#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Packages, the window: install, update and remove by the pointer.

`docs/packages.md` step P3, redrawn as `docs/packages-redesign.html` on 2
December 2026. A server on this Mac offers three packages in
`tools/packages.py`'s shape - `hello`, `base`, and `addon`, which depends on
`base` - and the guest installs `hello` 1.0 at the prompt before the server
offers 2.0 of it. Then the window, opened beside, is held to:

  * **its list**: three packages from the boot's server, `hello` under
    Updates with Update, `base` and `addon` under Not installed with
    Install, and Update All on the Updates heading;
  * **Update** on `hello`'s row: `pkg` run in a process of its own, its
    report followed to "done ok", and the row then installed, with no button;
  * **Install** on `addon`'s row: asked first in a sheet, since `base` comes
    with it - "Install Both" - and both installed;
  * **Remove...** of `base` in the details: asked in a sheet, since `addon`
    needs it - "Remove Both" - and both gone;
  * **a damaged update**: `hello` 3.0 offered with a file that is not what
    its manifest says, Update pressed, and the failure on its row - "failed
    hello damaged" from `pkg`'s report, Try Again on the row, Try Again and
    Show Details in the details - with 2.0 still installed;
  * **made larger**, the list takes the width and the details stay 300 wide
    at the right edge.

Usage: run_packages.py <image>
"""

import http.server
import os
import re
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_install as I                                      # noqa: E402 - its disk first
import run_screenshot as R                                   # noqa: E402


def main():
    image = sys.argv[1]
    offered, served = {}, {}

    def offer(name, zipped, f):
        served[name + ".zip"] = zipped
        offered[name] = dict(f, zip=len(zipped))

    offer("hello", *I.package("Hello", {"hello.txt": "the first\n"},
                              I.facts("hello", "Hello", "/Home/Apps/Hello")))
    offer("base", *I.package("Base", {"base.txt": "underneath\n"},
                             I.facts("base", "Base", "/Home/Apps/Base")))
    offer("addon", *I.package("Addon", {"addon.txt": "needs base\n"},
                              dict(I.facts("addon", "Addon", "/Home/Apps/Addon"), depends="base")))

    # A bundle of two (`docs/packages.md` P8), its zip never asked for.
    for name in ("one", "two"):
        offer(name, *I.package(name.title(), {name + ".txt": name + "\n"},
                               I.facts(name, name.title(), "/Home/Apps/" + name.title())))
    offer("pair", b"", dict(I.facts("pair", "Pair", "/Home/System/Bundles/pair"),
                            kind="bundle", depends="one two", bytes=0))

    def index():
        return "".join("\n" + I.P.facts_text(f) + "zip         %d\n" % f["zip"]
                       for f in offered.values()).encode()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            body = index() if self.path == "/index.txt" else served.get(self.path[1:])

            if body is None:
                self.send_error(404)
                return

            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    httpd = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Handler)
    port = httpd.server_address[1]
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    R.extra_args(image, ["-netdev", "user,id=net0",
                         "-device", R.device(image, "net") + ",netdev=net0",
                         "-fw_cfg", "name=opt/kosmos/packages,string=10.0.2.2:%d" % port])
    guest = R.Guest(image, 120)
    failed, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def said(text, since, seconds=30):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            at = guest.seen.find(text, since)
            if at >= 0 and "\n" in guest.seen[at + len(text):]:
                return guest.seen[at + len(text):].split("\n", 1)[0].strip()
            time.sleep(0.1)
            guest._read_available()
        return None

    def run(command, until, seconds=60):
        mark = len(guest.seen)
        guest.type(command)
        deadline = time.monotonic() + seconds
        while until not in guest.seen[mark:] and time.monotonic() < deadline:
            time.sleep(0.2)
            guest._read_available()
        time.sleep(0.5)
        guest._read_available()
        return guest.seen[mark:].replace("\r", "")

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        run('for _ = 1, 100 do local i = fs.net_info("/Network") '
            'if i and i.address and i.address ~= "\\0\\0\\0\\0" then break end sys.sleep(25) end '
            'print("NET" .. "-UP")', "NET-UP", 60)
        run("pkg install hello", "pkg: hello - ")

        # **Its record says what it is**: a Package, of the version installed.
        said_attrs = run("attr /Home/Packages/hello", "kosmos> ", 20)
        check(re.search(r"type\s+package", said_attrs) and re.search(r"version\s+1\.0", said_attrs)
              and re.search(r"installed\s+\d+", said_attrs),
              "hello's record is not a package of 1.0 with its date:\n" + said_attrs[-600:])

        offer("hello", *I.package("Hello", {"hello.txt": "the second\n"},
                                  dict(I.facts("hello", "Hello", "/Home/Apps/Hello"), version="2.0")))

        start = len(guest.seen)
        guest.type("wm packages:--tell")
        opened = said("packages: window at ", start, 90)
        m = re.match(r"(-?\d+),(-?\d+)$", opened or "")

        if m is None:
            print("FAIL: Packages never opened its window: %r\n%s" % (opened, guest.seen[-1500:]))
            return 1

        ox, oy = (int(v) for v in m.groups())
        listed = said("packages: listed ", start, 30)
        check(listed == "6 from 10.0.2.2:%d" % port, "the window did not list its six packages: %r" % listed)

        width, height, _ = R.pixel_reader(guest.screendump())

        def click(x, y):
            guest.mouse_to(*R._to_tablet(x, y, width, height))
            time.sleep(0.4)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)

        def parse_rows(line):
            """`name@x,y` or `name@x,y=Button@x,y`, each: {name: (row, label, button)}."""
            found = {}
            for part in line.split(" | "):
                rm = re.match(r"([^@\s]+)@(\d+),(\d+)(?:=(.+)@(\d+),(\d+))?$", part)
                if rm:
                    g = rm.groups()
                    found[g[0]] = ((int(g[1]), int(g[2])), g[3],
                                   (int(g[4]), int(g[5])) if g[3] else None)
            return found

        def rows(since, ok, seconds=30):
            """The list's rows, once `ok(rows)` holds for the last that were said."""
            deadline = time.monotonic() + seconds
            last = {}
            while time.monotonic() < deadline:
                said_rows = re.findall(r"packages: rows ([^\r\n]*)", guest.seen[since:])
                if said_rows:
                    last = parse_rows(said_rows[-1])
                    if ok(last):
                        return last
                time.sleep(0.2)
                guest._read_available()
            return last

        def label(r, name):
            return r.get(name, (None, None, None))[1]

        def button_at(r, name):
            return r.get(name, (None, None, None))[2]

        def buttons(since, want, seconds=20):
            """The details' buttons, once one of them is `want`: {text: (x, y)}."""
            deadline = time.monotonic() + seconds
            while time.monotonic() < deadline:
                for line in reversed(re.findall(r"packages: buttons \S+: ([^\r\n]*)", guest.seen[since:])):
                    found = {}
                    for part in line.split(" | "):
                        bm = re.match(r"(.+)@(\d+),(\d+)$", part)
                        if bm:
                            found[bm.group(1)] = (int(bm.group(2)), int(bm.group(3)))
                    if want in found:
                        return found
                    break
                time.sleep(0.2)
                guest._read_available()
            return {}

        def sheet(since, title, seconds=20):
            """The sheet called `title`'s two buttons: {text: (x, y)}."""
            line = said("packages: sheet %s: " % title, since, seconds)
            found = {}
            for part in (line or "").split(" | "):
                bm = re.match(r"(.+)@(\d+),(\d+)$", part)
                if bm:
                    found[bm.group(1)] = (int(bm.group(2)), int(bm.group(3)))
            return found

        def done(since, seconds=60):
            return said("packages: done ", since, seconds)

        # **The list as it opens**: hello under Updates, the others to install,
        # and Update All on the Updates heading.
        first = rows(start, lambda r: all(n in r for n in ("hello", "base", "addon", "updates")))
        check(label(first, "hello") == "Update" and label(first, "base") == "Install"
              and label(first, "addon") == "Install" and label(first, "updates") == "Update All",
              "the list did not open with Update on hello, Install on base and addon, and Update "
              "All on the Updates heading: %r" % first)

        # **Update**, on hello's row.
        mark = len(guest.seen)
        if button_at(first, "hello"):
            click(ox + button_at(first, "hello")[0], oy + button_at(first, "hello")[1])
        check(said("packages: pressed ", mark, 10) == "Update on hello",
              "the button on hello's row was not Update")
        finished = done(mark)
        check(finished is not None and finished.startswith("ok") and "1.0 -> 2.0" in finished,
              "updating hello from the window did not finish well: %r" % finished)
        relisted = said("packages: listed ", mark, 30)
        check(relisted is not None, "the window did not look again after the update")
        now = rows(mark, lambda r: "hello" in r and label(r, "hello") is None and "updates" not in r)
        check("hello" in now and label(now, "hello") is None and "updates" not in now,
              "after the update hello still has a button, or Updates is still there: %r" % now)

        # **Install** addon: asked in a sheet, since base comes with it.
        mark = len(guest.seen)
        if button_at(now, "addon"):
            click(ox + button_at(now, "addon")[0], oy + button_at(now, "addon")[1])
        check(said("packages: pressed ", mark, 10) == "Install on addon",
              "the button on addon's row was not Install")
        asked = sheet(mark, "Install Addon?")
        check("Install Both" in asked and "Cancel" in asked,
              "installing addon did not ask first, with base beside it: %r" % asked)
        if "Install Both" in asked:
            click(ox + asked["Install Both"][0], oy + asked["Install Both"][1])
            finished = done(mark)
            check(finished is not None and finished.startswith("ok"),
                  "installing addon and base did not finish well: %r" % finished)
            said("packages: listed ", mark, 30)

        # **Remove...** base, in its details: asked, since addon needs it.
        here = rows(mark, lambda r: "base" in r and label(r, "base") is None)
        mark = len(guest.seen)
        if "base" in here:
            click(ox + here["base"][0][0], oy + here["base"][0][1])
        check(said("packages: chose ", mark, 10) == "base", "a click on base's row did not choose it")
        remove = "Remove…"
        have = buttons(mark, remove)
        if remove in have:
            click(ox + have[remove][0], oy + have[remove][1])
        asked = sheet(mark, "Remove Base?")
        check("Remove Both" in asked, "removing base did not ask to take addon with it: %r" % asked)
        if "Remove Both" in asked:
            # A damaged hello 3.0, for the look the window takes after this.
            offer("hello", *I.package("Hello", {"hello.txt": "the third\n"},
                                      dict(I.facts("hello", "Hello", "/Home/Apps/Hello"), version="3.0"),
                                      tamper=True))
            click(ox + asked["Remove Both"][0], oy + asked["Remove Both"][1])
            finished = done(mark)
            check(finished is not None and finished.startswith("ok"),
                  "removing base and addon did not finish well: %r" % finished)

            # The states the window read *after* this removal was done: the
            # install's own relist prints a states line too, and under the
            # gate's load it arrived after `mark` and was read as this one -
            # "the others still installed" (testing.md 18.589, 18.615).
            after = guest.seen.find("packages: done ", mark)
            states = said("packages: states ", after if after >= 0 else mark, 30)
            check(states == "hello=update 2.0, base=absent, addon=absent, one=absent, two=absent, pair=absent",
                  "after removing, the window does not read hello 2.0 installed with 3.0 offered "
                  "and the others absent: %r" % states)

        # **A damaged update**: the failure on hello's row, in pkg's one word.
        offered_now = rows(mark, lambda r: label(r, "hello") == "Update")
        mark = len(guest.seen)
        if button_at(offered_now, "hello"):
            click(ox + button_at(offered_now, "hello")[0], oy + button_at(offered_now, "hello")[1])
        finished = done(mark)
        check(finished is not None and finished.startswith("failed"),
              "the damaged hello 3.0 did not fail: %r" % finished)
        check(said("packages: failed hello ", mark, 10) == "damaged",
              "pkg's report did not name hello's failure as damaged")
        failed_rows = rows(mark, lambda r: label(r, "hello") == "Try Again")
        check(label(failed_rows, "hello") == "Try Again",
              "hello's row does not offer Try Again after its update failed: %r" % failed_rows)
        have = buttons(mark, "Try Again")
        check("Try Again" in have and "Show Details" in have,
              "hello's details do not offer Try Again and Show Details: %r" % have)
        at = guest.seen.find("packages: done ", mark)
        states = said("packages: states ", at if at >= 0 else mark, 30)
        check(states is not None and states.startswith("hello=update 2.0"),
              "after the failed update hello is not still 2.0: %r" % states)

        # **A bundle**: one press brings both of its packages.
        mark = len(guest.seen)
        pair = button_at(failed_rows, "pair")
        if pair:
            click(ox + pair[0], oy + pair[1])
        check(said("packages: pressed ", mark, 10) == "Install on pair", "the bundle's row had no Install")
        finished = done(mark)
        check(finished is not None and finished.startswith("ok"),
              "installing the bundle did not finish well: %r" % finished)
        at = guest.seen.find("packages: done ", mark)
        states = said("packages: states ", at if at >= 0 else mark, 30)
        check(states is not None and states.endswith("one=installed 1.0, two=installed 1.0, pair=installed"),
              "the bundle did not bring its two packages: %r" % states)

        # One of them removed stays out, and the bundle is still whole.
        here = rows(mark, lambda r: "two" in r and label(r, "two") is None)
        mark = len(guest.seen)
        if "two" in here:
            click(ox + here["two"][0][0], oy + here["two"][0][1])
        have = buttons(mark, remove)
        if remove in have:
            click(ox + have[remove][0], oy + have[remove][1])
        asked = sheet(mark, "Remove Two?")
        if "Remove" in asked:
            click(ox + asked["Remove"][0], oy + asked["Remove"][1])
        finished = done(mark)
        at = guest.seen.find("packages: done ", mark)
        states = said("packages: states ", at if at >= 0 else mark, 30)
        check(states is not None and states.endswith("one=installed 1.0, two=absent, pair=installed"),
              "a package the person removed still counts against its bundle: %r" % states)

        bundle = rows(mark, lambda r: "pair" in r)
        mark = len(guest.seen)
        if "pair" in bundle:
            click(ox + bundle["pair"][0][0], oy + bundle["pair"][0][1])
            time.sleep(1.5)
        with open(os.path.join("build", "gate", "x86-packages-bundle.ppm"), "wb") as f:
            f.write(guest.screendump())

        # **Made larger, the window lays itself out at its new size** (Diego,
        # 1 December 2026: "packages app still wont resize correctly when
        # maiximized"): the list takes the width and the details stay at the
        # right edge, 300 wide.
        # Dragged by its corner, as a person would: a line typed now would
        # go to Packages, which has the focus.
        placed = re.search(r"wm: window Packages at (-?\d+),(-?\d+) (\d+)x(\d+)", guest.seen)
        laid = None
        if placed:
            px, py, pw, ph = (int(v) for v in placed.groups())
            cx, cy = px + pw - 6, py + ph - 6
            mark = len(guest.seen)
            guest.mouse_to(*R._to_tablet(cx, cy, width, height))
            time.sleep(0.4)
            guest.mouse_button(True)
            for k in range(1, 11):
                time.sleep(0.08)
                guest.mouse_to(*R._to_tablet(cx + 36 * k, cy + 14 * k, width, height))
            time.sleep(0.4)
            guest.mouse_button(False)
            laid = said("packages: laid out at ", mark, 20)
        lm = re.match(r"(\d+)x(\d+); list at (\d+), (\d+) wide; details at (\d+), (\d+) wide", laid or "")
        if lm is None:
            check(False, "made larger, Packages did not lay itself out: %r" % laid)
        else:
            ww, _, nlx, nlw, dx, dw = (int(v) for v in lm.groups())
            check(ww >= 980 + 200 and nlx == 172 and nlw == ww - nlx - dw and dw == 300 and dx + dw == ww,
                  "made %d wide, Packages' list is %d wide at %d and its details %d wide at %d"
                  % (ww, nlw, nlx, dw, dx))

        # The picture once the window has painted at its new size: the
        # line above is said as the kit lays it out, before the paint, and
        # a picture taken then showed the old layout in the larger frame.
        time.sleep(1.5)
        shot = guest.screendump()
        with open(os.path.join("build", "gate", "x86-packages.ppm"), "wb") as f:
            f.write(shot)
    finally:
        transcript = guest.seen
        guest.close()
        httpd.shutdown()

    if failed:
        print("FAIL: %d of %d checks on Packages:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        print("--- the guest said ---\n" + transcript[-3000:])
        return 1

    print("PASS: %d checks on Packages (three listed from the boot's server in their "
          "sections; Update on a row ran pkg in its own process and followed its report to "
          "2.0; Install asked in a sheet with the dependency beside it and installed both; "
          "Remove... in the details asked to take what needs it and removed both; a damaged "
          "update failed as damaged with Try Again on its row; a bundle brought both of its packages; made larger, it laid itself "
          "out at the new size)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

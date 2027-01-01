#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Install on request: an application the server offers, opened by name.

`docs/packages.md` P6, drawn in `docs/onrequest.html`. Diego, 27 November
2026: "so i might have the jetski icon but its not really installed ... so
upon clicking it will download from the packages server the first time".

A server on this Mac offers `toy`, an application, which depends on
`toylib`, which is not one. At the prompt:

  * **the index is kept**: `pkg` once, and `/Home/System/offered.txt` holds
    what the server said;
  * **toy is offered and toylib is not**: `packages.offered_apps` names toy
    alone, with what a click brings - both zips; and the Kosmos menu's
    sections carry it, marked `offered`, with its size beside it.

Then the window manager is asked for `nothere` and `toy`, as a click asks:

  * **nothing is brought for a name nobody offers** - the control: it is
    said to be no program, and no install is started;
  * **toy is brought, with toylib first, and opened**: the window manager
    says it is bringing it and then launching it, and toy itself says it ran,
    that toylib's file is there, and that the report it was brought by said
    how far it had come and `done ok`.

Usage: run_onrequest.py <image>
"""

import http.server
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_install as I                                      # noqa: E402 - its disk first
import run_screenshot as R                                   # noqa: E402

# What toy does when it is opened: says it ran, what toylib left, and what
# the report it was brought by said - then ends, opening no window.
TOY = """-- kosmos: application
-- kosmos: name Toy
-- kosmos: section applications
-- kosmos: icon app
-- kosmos: folders Apps/Toylib read
local lib = fs.read("/Home/Apps/Toylib/lib.txt")
local report = fs.read("/Temporary/onrequest-toy.txt") or ""
print(("toy: ran, toylib %s, report progress %s, done %s"):format(
  tostring(lib and lib:gsub("%s+$", "")),
  tostring(report:find("progress %d+ %d+") ~= nil),
  tostring(report:find("done ok", 1, true) ~= nil)))
-- And two starts as a click asks for them: one whose program is gone, one
-- that stops before its window - each said in a window (launchfail.html).
fs.send("/Running/wm", { type = "launch", program = "/Home/Apps/Gone/gone.lua", wait = false })
fs.send("/Running/wm", { type = "launch", program = "/Home/Apps/Broken/broken.lua", wait = false })
"""


def main():
    image = sys.argv[1]
    offered, served = {}, {}

    def offer(name, zipped, f):
        served[name + ".zip"] = zipped
        offered[name] = dict(f, zip=len(zipped))

    # Padded so the download is more than one piece, and says how far.
    offer("toylib", *I.package("Toylib", {"lib.txt": "underneath\n", "pad.txt": "x" * 300000},
                               I.facts("toylib", "Toylib", "/Home/Apps/Toylib")))
    offer("toy", *I.package("Toy", {"toy.lua": TOY},
                            dict(I.facts("toy", "Toy", "/Home/Apps/Toy"),
                                 section="applications", depends="toylib")))

    # Offered, and its zip not there: a click that cannot be brought.
    offer("bad", *I.package("Bad", {"bad.lua": "-- kosmos: application\n"},
                            dict(I.facts("bad", "Bad", "/Home/Apps/Bad"), section="applications")))
    del served["bad.zip"]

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

    ran = None

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        run('for _ = 1, 100 do local i = fs.net_info("/Network") '
            'if i and i.address and i.address ~= "\\0\\0\\0\\0" then break end sys.sleep(25) end '
            'print("NET" .. "-UP")', "NET-UP", 60)

        run("pkg", "\nkosmos> ")
        kept = run('local t = fs.read("/Home/System/offered.txt") '
                   'print("KEPT " .. tostring(t and t:find("name%s+toy\\n") ~= nil))', "KEPT ")
        check("KEPT true" in kept, "the index the server gave was not kept: %r" % kept[-300:])

        # The libraries are a program's (`use`), not the prompt's: the two
        # questions written as one, and run by its file.
        both = offered["toy"]["zip"] + offered["toylib"]["zip"]
        run('fs.write("/Temporary/offers.lua", [[ '
            'local P = use("/Kosmos/Libraries/packages.lua") '
            'local o = {} '
            'for _, a in ipairs(P.offered_apps()) do o[#o + 1] = a.name .. "=" .. a.bytes .. "@" .. a.program end '
            'print("OFFERS " .. table.concat(o, ",")) '
            'local K = use("/Kosmos/Libraries/kosmosmenu.lua") '
            'for _, s in ipairs(K.sections()) do for _, it in ipairs(s.items) do '
            '  if it.name == "Toy" then print("MENU " .. s.name .. " " .. tostring(it.install) .. " " .. tostring(it.hint)) end '
            'end end '
            'print("MENU-END") '
            # The race (P6): another installer's note on toy, quiet for all
            # but its last 8 s - waited for, then taken over.
            'local F = use("/Kosmos/Libraries/files.lua") '
            'local hz = fs.read("/Devices/cpu").counter_hz '
            'F.make_folder(P.BUSY) '
            'fs.write(P.BUSY .. "/toy.busy", ("other 1234 %d\\n"):format(sys.ticks() - (P.BUSY_QUIET_S - 8) * hz)) '
            # An application that stops before its window.
            'F.make_folder("/Home/Apps/Broken") '
            'fs.write("/Home/Apps/Broken/broken.lua", "-- kosmos: application\\n-- kosmos: name Broken\\nerror(\\"broken on purpose\\")\\n") '
            ']])', "\nkosmos> ", 10)
        asked = run("/Temporary/offers.lua", "MENU-END", 60)
        offers = next((l for l in asked.split("\n") if l.startswith("OFFERS ")), "")
        check("toy=%d@/Home/Apps/Toy/toy.lua" % both in offers.split(" ", 1)[-1].split(",")
              and "toylib=" not in offers,
              "toy alone was not offered, with both zips and its program: %r (want %d)"
              % (asked[-500:], both))
        check("MENU Applications offered " in asked,
              "the Kosmos menu did not carry toy under Applications, marked offered: %r"
              % asked[-500:])

        start = len(guest.seen)
        guest.type("wm nothere,bad,toy")
        ran = said("toy: ran, ", start, 120)
        said("launchfail: /Home/Apps/Bad/bad.lua - ", start, 60)
        said("launchfail: /Home/Apps/Broken/broken.lua - ", start, 30)
        said("launchfail: /Home/Apps/Gone/gone.lua - ", start, 30)
        seen = guest.seen[start:].replace("\r", "")

        check("wm: toy is not installed: bringing toy from 10.0.2.2:%d first" % port in seen
              and "wm: toy brought, launching" in seen,
              "the window manager did not bring toy before launching it: %r" % seen[-1500:])
        check(ran == "toylib underneath, report progress true, done true",
              "toy did not run with toylib there and a report that said how far it came: %r" % ran)
        check("packages: another program is installing toy - waiting for it" in seen,
              "toy was not waited for while another installer's note was on it: %r" % seen[-1500:])
        check(said("launchfail: /Home/Apps/Gone/gone.lua - ", start, 1) == "gone did not start",
              "a program that is gone was not said in a window: %r" % seen[-2000:])
        check(said("launchfail: /Home/Apps/Broken/broken.lua - ", start, 1)
              == "Broken stopped while starting"
              and "broken on purpose" in (said("wm: /Home/Apps/Broken/broken.lua did not start (stopped), "
                                               "said in a window: ", start, 1) or ""),
              "one that stopped before its window was not said in a window, with its last words: %r"
              % seen[-2000:])
        check(said("launchfail: /Home/Apps/Bad/bad.lua - ", start, 1) == "Couldn't install Bad",
              "one that could not be brought was not said in a window: %r" % seen[-2000:])
        check("launchfail: /Kosmos/Programs/nothere.lua" not in seen,
              "a program at the prompt was given a window: %r" % seen[-2000:])
        check("bringing nothere" not in seen
              and "wm: could not start /Kosmos/Programs/nothere.lua: no such program" in seen,
              "a name nobody offers was not simply refused: %r" % seen[-1500:])
    finally:
        transcript = guest.seen
        guest.close()
        httpd.shutdown()

    if failed:
        print("FAIL: %d of %d checks on install on request:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        print("--- the guest said ---\n" + transcript[-3000:])
        return 1

    print("toy said: ran, %s" % ran)
    print("PASS: %d checks on install on request (the server's index kept; an "
          "application it offers and this machine lacks offered with what a click "
          "brings, its dependency's zip included, and marked in the Kosmos menu; "
          "a name nobody offers refused as before, with nothing brought; and the "
          "offered one, asked for by name, brought with its dependency first and "
          "opened, its report saying how far it came and done)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Essentials that travel with Kosmos (`docs/packages.md` P8).

One disk, started five times. It has Music from an older Kosmos, no other
Essentials, and a note that the person removed Paint.

  1. A release with no package server offers Essentials in a notification
     with one button. It counts Music as older and leaves Paint out.
  2. Under Kosmos Launcher, a server on this Mac hands out the signed
     Essentials. `systemapps` brings Media, then Music, and leaves Paint out.
     It keeps the list of what else is offered as it was. Paint comes back
     when the person installs it, and a list with no signature is refused.

  3. A stick updated from a Mac has the Essentials in a folder on its disk.
     They come in with no network. A release refuses a list nobody signed, and
     the folder goes either way.
  4. On the desktop a release looks for updates again when its time comes,
     and Preferences has the switch.

The first disk has the switch off. The released packages' address is a dead one.

Usage: run_essentials.py <image>
"""

import hashlib
import http.server
import os
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))

import scratch                                                # noqa: E402

FOLDER = scratch.directory("essentials")

import packages as P                                          # noqa: E402
import run_install as I                                       # noqa: E402
import run_screenshot as R                                    # noqa: E402

DISK = I._DISK          # the one `run_screenshot` starts a guest with
SIGNFILE = os.path.join(ROOT, "build", "host", "signfile")
APPS = {"music": ("Music", "/Home/System/Apps/Music"), "paint": ("Paint", "/Home/System/Apps/Paint"),
        "media": ("Media", "/Home/System/Media")}


def write(name, text):
    path = os.path.join(FOLDER, name)
    with open(path, "wb") as f:
        f.write(text.encode() if isinstance(text, str) else text)
    return path


def facts(name, version, depends=""):
    title, into = APPS[name]
    return dict(I.facts(name, title, into), kind="system", version=version, depends=depends,
                section="" if name == "media" else "applications")


def signfile(*args):
    return subprocess.run([SIGNFILE, *args], check=True, capture_output=True).stdout


def main():
    image = sys.argv[1]
    version = P.version()
    subprocess.run(["make", "--no-print-directory", "build/host/signfile"], cwd=ROOT, check=True,
                   stdout=subprocess.DEVNULL)
    key = write("key", "1" * 64 + "\n")

    old = write("old.txt", P.manifest(facts("music", "0.1.0"), []))
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(ROOT, "tools", "kfs.lua"),
                    "create", DISK, "32", old + ":/Home/System/Apps/Music/package.txt",
                    write("removed", "paint\n") + ":/Home/System/removed.txt",
                    write("offered", "# kept\n") + ":/Home/System/offered.txt"],
                   check=True, capture_output=True, cwd=ROOT)

    served, index = {}, ""

    for name, depends in (("music", "media"), ("paint", "media"), ("media", "")):
        zipped, f = I.package(APPS[name][0], {"new.txt": name + "\n"}, facts(name, version, depends))
        served["/" + name + ".zip"] = zipped
        index += "\n" + P.facts_text(f) + "zip         %d\nsha256      %s\n" % (
            len(zipped), hashlib.sha256(zipped).hexdigest())

    bundle = dict(facts("media", version), name="essentials", kind="bundle", depends="music media paint",
                  into="/Home/System/Bundles/essentials")
    index += "\n" + P.facts_text(bundle) + "zip         1\nsha256      %s\n" % ("0" * 64)
    served["/index.txt"] = index.encode()
    served["/index.sig"] = signfile("sign", key, write("index", index))

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            body = served.get(self.path)
            if body is None:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = httpd.server_address[1]
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    failed, checks, seen = [], 0, ""
    plain = list(R.X86_ARGS)

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def start(words, network=True):
        R.X86_ARGS[:] = plain
        args = ["-netdev", "user,id=net0", "-device", R.device(image, "net") + ",netdev=net0"] if network else ["-nic", "none"]
        # A dead address for the released packages, so no test asks GitHub.
        for name, value in words + [("released", "10.0.2.2:1")]:
            args += ["-fw_cfg", "name=opt/kosmos/%s,string=%s" % (name, value)]
        R.extra_args(image, args)
        guest = R.Guest(image, 120)
        guest.wait_for("kosmos> ", "reached a prompt")
        return guest

    def run(guest, command, until, seconds=90):
        mark = len(guest.seen)
        guest.type(command)
        deadline = time.monotonic() + seconds
        while until not in guest.seen[mark:] and time.monotonic() < deadline:
            time.sleep(0.2)
            guest._read_available()
        time.sleep(0.5)
        guest._read_available()
        return guest.seen[mark:].replace("\r", "")

    def text(guest, path):
        out = run(guest, 'print("TEXT" .. "=" .. tostring(fs.read("%s")):gsub("%%s+$", "") .. "=END")' % path,
                  "=END", 20)
        return out.split("TEXT=", 1)[-1].split("=END", 1)[0]

    guest = start([("release", "1")])
    try:
        run(guest, 'use("/Kosmos/Libraries/prefs.lua").open("updates", {automatic = true}):set("automatic", false)',
            "\nkosmos> ", 20)
        said = run(guest, "systemapps", "missing")
        check("offering Essentials: 1 older, 5 missing" in said,
              "a release with older apps did not offer Essentials: %r" % said[-400:])
        run(guest, 'fs.write("/Temporary/n.lua", [[ for _, e in ipairs(use("/Kosmos/Libraries/notify.lua").all()) do '
                   'print("NOTE " .. tostring(e.title) .. " / " .. tostring(e.body) .. " / " '
                   '.. tostring(e.actions and e.actions[1] and e.actions[1][2])) end print("NOTE" .. "-END") ]])',
            "\nkosmos> ", 10)
        said = run(guest, "/Temporary/n.lua", "NOTE-END", 30)
        check("NOTE Your apps need an update / Music came with an older Kosmos." in said
              and "/ pkg install essentials" in said, "the notification was not the one drawn: %r" % said[-500:])
    finally:
        seen += guest.seen
        guest.close()

    guest = start([("release", "1"), ("essentials", "10.0.2.2:%d" % port),
                   ("packages-key", signfile("public", key).decode().strip())])
    try:
        said = run(guest, "systemapps", "music is in ")
        check(0 < said.find("media is in /Home/System/Media") < said.find("music is in /Home/System/Apps/Music"),
              "the Launcher's Essentials did not come in, Media first: %r" % said[-900:])
        check("paint stays out" in said, "Paint came back after the person removed it: %r" % said[-900:])
        run(guest, 'print("WAIT" .. "ED")', "WAITED", 20)
        check(text(guest, "/Home/System/essentials.txt") == version, "Kosmos did not note its Essentials")
        check(text(guest, "/Home/System/offered.txt") == "# kept",
              "the Launcher's list replaced the one the menus offer from")

        said = run(guest, "pkg install essentials --from 10.0.2.2:%d" % port, "is here", 30)
        check("everything in essentials is here" in said, "the bundle still wanted something: %r" % said[-400:])
        said = run(guest, "pkg install paint --from 10.0.2.2:%d" % port, "pkg: paint - ", 60)
        check(text(guest, "/Home/System/Apps/Paint/new.txt") == "paint"
              and text(guest, "/Home/System/removed.txt") in ("", "nil"),
              "installing Paint again did not bring it back: %r" % said[-400:])
        said = run(guest, "pkg remove music", "removed from", 30)
        check(text(guest, "/Home/System/removed.txt") == "music", "removing Music left no note: %r" % said[-300:])

        del served["/index.sig"]
        said = run(guest, "pkg install music --from 10.0.2.2:%d" % port, "did not sign", 30)
        check("Kosmos did not sign" in said, "Essentials with no signature were taken: %r" % said[-400:])
    finally:
        seen += guest.seen
        guest.close()
        httpd.shutdown()

    served["/index.sig"] = signfile("sign", key, os.path.join(FOLDER, "index"))
    known = ("packages-key", signfile("public", key).decode().strip())

    def carry(signature):
        """The disk again, with the folder on it."""
        pairs = [old + ":/Home/System/Apps/Music/package.txt"]
        for name, body in served.items():
            if name != "/index.sig" or signature:
                pairs.append(write("carried-" + name[1:], body) + ":/Home/System/Essentials" + name)
        subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(ROOT, "tools", "kfs.lua"),
                        "create", DISK, "32", *pairs], check=True, capture_output=True, cwd=ROOT)

    for signature, words in ((True, [("release", "1"), known]), (False, [("release", "1")])):
        carry(signature)
        guest = start(words, network=False)
        try:
            said = run(guest, "systemapps", "music is in " if signature else "couldn't use the apps")
            run(guest, 'print("WAIT" .. "ED")', "WAITED", 20)
            new = text(guest, "/Home/System/Apps/Music/new.txt")
            left = text(guest, "/Home/System/Essentials/index.txt")
            if signature:
                check(new == "music" and "media is in" in said, "the apps on the stick did not come in: %r" % said[-900:])
                check(text(guest, "/Home/System/essentials.txt") == version, "Kosmos did not note the stick's Essentials")
            else:
                check(new == "nil" and "Kosmos did not sign" in said,
                      "a release took apps nobody signed: %r" % said[-600:])
            check(left == "nil", "the folder of apps stayed on the stick")
        finally:
            seen += guest.seen
            guest.close()

    guest = start([("release", "1"), ("updates-every", "15")], network=False)
    try:
        said = run(guest, "wm preferences:system", "deskbar: the bell at", 60)
        for _ in range(300):
            if guest.seen.count("wm: launching systemapps") >= 2:
                break
            time.sleep(0.2)
            guest._read_available()
        check(guest.seen.count("wm: launching systemapps") >= 2, "the desktop did not look again: %r" % guest.seen[-600:])
        picture = guest.screendump()
        with open(os.path.join(ROOT, "build", "gate", "x86-essentials-switch.ppm"), "wb") as f:
            f.write(picture if isinstance(picture, bytes) else open(picture, "rb").read())
    finally:
        seen += guest.seen
        guest.close()

    if failed:
        print("FAIL: %d of %d checks on Essentials:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        print("--- the guests said ---\n" + seen[-4000:])
        return 1

    print("PASS: %d checks on Essentials (a release offers them; the Launcher's came in signed, "
          "dependencies first; what the person removed stayed out; a stick's came in from its own disk, with no network)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

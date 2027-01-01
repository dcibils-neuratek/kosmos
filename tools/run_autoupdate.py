#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A release that updates itself and its apps (`docs/packages.md` P9).

A stick for a PC starts with Music from an older Kosmos and no Media. A
server on this Mac stands for the released packages, signed with the test's
key, and lists Doom as well, which this disk never had.

  1. With the switch off it asks nobody, and offers Essentials instead.
  2. With it on, one `systemapps` brings Music and Media. Doom stays out, and
     the same list again brings nothing. An older list changes nothing.
  3. A newer Kosmos goes on the stick and its Music waits on the disk. The
     Music in use stays as it is, and one notification offers the restart.
     Asked again, nothing is downloaded twice.
  4. The stick then starts from its second place.

Usage: run_autoupdate.py kosmos.bin BOOTX64.EFI
"""

import functools
import hashlib
import http.server
import os
import secrets
import shutil
import sys
import threading

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import packages as P                                        # noqa: E402
import run_install as I                                     # noqa: E402
import run_uefi as U                                        # noqa: E402
import run_update as S                                      # noqa: E402
import scratch                                              # noqa: E402
import system_release as O                                  # noqa: E402

APPS = {"music": ("Music", "/Home/System/Apps/Music", "system", "media"),
        "media": ("Media", "/Home/System/Media", "system", ""),
        "doom": ("Doom", "/Home/Apps/Doom", "application", "")}
MUSIC = "/Home/System/Apps/Music/new.txt"


def facts(name, version):
    title, into, kind, depends = APPS[name]
    return dict(I.facts(name, title, into), kind=kind, version=version, depends=depends,
                section="" if name == "media" else "applications")


def main():
    kernel, loader = sys.argv[1], sys.argv[2]

    if U.firmware()[0] is None:
        print("FAIL: no firmware to start a stick with: %s" % U.firmware()[1])
        return 1

    work = scratch.directory("autoupdate")
    served = os.path.join(work, "served")
    os.makedirs(served)
    signfile = os.path.join(S.HOST, "signfile")
    version = P.version()
    later = ".".join(version.split(".")[:2] + [str(int(version.split(".")[2]) + 1)])

    def write(name, body, folder=work):
        path = os.path.join(folder, name)
        with open(path, "wb") as f:
            f.write(body.encode() if isinstance(body, str) else body)
        return path

    key = write("key", secrets.token_hex(32) + "\n")

    def release(number):
        """The server's packages, as Kosmos `number` left them."""
        index = ""
        for name in APPS:
            zipped, f = I.package(APPS[name][0], {"new.txt": "%s %s\n" % (name, number)}, facts(name, number))
            write(name + ".zip", zipped, served)
            index += "\n" + P.facts_text(f) + "zip         %d\nsha256      %s\n" % (
                len(zipped), hashlib.sha256(zipped).hexdigest())
        write("index.sig", S.quiet(signfile, "sign", key, write("index.txt", index, served)), served)

    release(version)
    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(S.Server, directory=served))
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    stick, home = os.path.join(work, "stick.img"), os.path.join(work, "home.img")
    old = write("old.txt", P.manifest(facts("music", "0.1.0"), []))
    S.quiet(os.path.join(S.HOST, "lua"), os.path.join(S.ROOT, "tools", "kfs.lua"), "create", home, "160",
            old + ":/Home/System/Apps/Music/package.txt")
    S.quiet(sys.executable, os.path.join(S.ROOT, "tools", "mkusb_image.py"), kernel, stick,
            "--loader", loader, "--home", home, "opt/kosmos/release=1",
            "opt/kosmos/released=10.0.2.2:%d" % httpd.server_address[1],
            "opt/kosmos/packages-key=" + S.quiet(signfile, "public", key))

    fails, checks = [], 0

    def check(ok, complaint, said=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(complaint + ": %r" % said[-900:])

    def asked(since):
        return [path for path, _ in S.Server.asked[since:]]

    guest = S.Stick(stick, work)

    try:
        check(guest.wait("update: this start finished", 60), "the first start was not written down", guest.said)
        guest.run('use("/Kosmos/Libraries/prefs.lua").open("updates", {automatic = true}):set("automatic", false)')
        said = guest.run("systemapps")
        check("offering Essentials: 1 older" in said and not S.Server.asked,
              "with the switch off it did not only offer", said + str(S.Server.asked))

        guest.run('use("/Kosmos/Libraries/prefs.lua").open("updates", {automatic = true}):set("automatic", true)')
        mark = len(guest.said)
        guest.run("systemapps")
        check(guest.wait("systemapps: music is in ", 90, mark), "a release did not look by itself", guest.said[mark:])
        check(guest.said.count("(systemapps) ended") <= 4, "one look started others", guest.said[mark:])
        said = guest.run("cat " + MUSIC)
        check("music " + version in said, "Music is not the server's", said)
        check("/media.zip" in asked(0) and "/doom.zip" not in asked(0),
              "it did not bring Media, or brought Doom", str(asked(0)))

        before = len(S.Server.asked)
        guest.run("systemapps internet", 90)
        check(not any(path.endswith(".zip") for path in asked(before)), "the same list brought something", str(asked(before)))

        release("0.1.1")
        said = guest.run("systemapps internet", 90)
        check("bringing" not in said, "an older release replaced a newer app", said)

        # The next Kosmos: this one's bytes under a later number.
        release(later)
        O.offer(kernel, served, key, later, "A test.")
        said = guest.run("systemapps internet", 240)
        check("2 of its apps wait for the restart" in said, "the new Kosmos did not come with its apps", said)
        said = guest.run("cat " + MUSIC)
        check("music " + version in said, "the app in use changed before the restart", said)
        said = guest.run('print("CARRIED", use("/Kosmos/Libraries/packages.lua").carried(), '
                         '#(fs.list("/Home/System/Essentials") or {}))')
        check("CARRIED\t%s\t4" % later in said or "CARRIED %s 4" % later in said,
              "the folder is not its list, its signature and two apps", said)
        guest.run('fs.write("/Temporary/n.lua", [[for _, e in ipairs(use("/Kosmos/Libraries/notify.lua").all()) do '
                  'print("NOTE " .. e.title .. " / " .. tostring(e.actions and e.actions[1] and e.actions[1][2])) end]])')
        said = guest.run("/Temporary/n.lua")
        check("NOTE Kosmos %s is ready / restart" % later in said, "no notification offered the restart", said)

        before = len(S.Server.asked)
        guest.run("systemapps internet", 90)
        check(not any(path.endswith(".zip") for path in asked(before)), "it downloaded the same again", str(asked(before)))
        guest.close()

        guest = S.Stick(stick, work)
        guest.wait("update: this Kosmos is the one to start from now on", 60)
        said = guest.run("system")
        check("started from place 2" in said, "the new Kosmos did not start", said)
    finally:
        guest.close()
        httpd.shutdown()
        shutil.rmtree(work, ignore_errors=True)

    if fails:
        print("FAIL: %d of %d checks on a release updating itself:" % (len(fails), checks))
        print("\n".join("  " + f for f in fails))
        return 1

    print("PASS: %d checks on a release updating itself: nothing asked with the switch off; its apps brought, "
          "and only newer ones; a new Kosmos on the stick with its apps waiting, one restart offered" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

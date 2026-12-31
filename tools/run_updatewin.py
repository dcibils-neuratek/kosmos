#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A new Kosmos taken from the desktop, as a person takes it
(`docs/selfupdate.md` U3).

A PC's firmware starts a stick that comes up in the desktop, and a server
offers a later Kosmos. The notification at login says so, the Packages window
offers it, Update brings it, and Restart starts the machine again into the
second place, where it is kept once its desktop is up.

Pictures of the window are kept in build/x86_64/kosmos-update-*.png.

Usage: run_updatewin.py kosmos.bin BOOTX64.EFI
"""

import functools
import http.server
import os
import re
import secrets
import shutil
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import run_uefi as U                                        # noqa: E402
import run_update as T                                      # noqa: E402
import run_x86 as X                                         # noqa: E402
import scratch                                              # noqa: E402
import system_release as O                                  # noqa: E402

SHOTS = os.path.join(T.ROOT, "build", "x86_64")

OPEN = b"""fs.send("/Running/wm", { type = "launch", program = "packages", args = "--tell", wait = false })
"""
W, H = 1920, 1080


class Stop(Exception):
    """A step that did not happen: the ones after it cannot."""


def main():
    kernel, loader = sys.argv[1], sys.argv[2]
    work = scratch.directory("updatewin")
    stick, home, key = (os.path.join(work, n) for n in ("stick.img", "home.img", "key"))
    offered = os.path.join(work, "offered")
    os.makedirs(offered)

    with open(key, "w") as f:
        f.write(secrets.token_hex(32) + "\n")

    with open(os.path.join(T.ROOT, "VERSION")) as f:
        version = f.read().strip()

    later = ".".join(version.split(".")[:2] + [str(int(version.split(".")[2]) + 1)])
    O.offer(kernel, offered, key, later, O.news("0.12.528"))

    # A list of packages that is not signed: Kosmos is offered all the same.
    with open(os.path.join(offered, "index.txt"), "w") as f:
        f.write("# Nothing.\n")

    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(T.Server, directory=offered))
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    T.quiet(os.path.join(T.HOST, "lua"), os.path.join(T.ROOT, "tools", "kfs.lua"), "create", home, "160")
    T.quiet(sys.executable, os.path.join(T.ROOT, "tools", "mkusb_image.py"), kernel, stick,
            "--loader", loader, "--home", home, "opt/kosmos/boot=wm", "opt/kosmos/telnetd=23",
            "opt/kosmos/packages=10.0.2.2:%d" % httpd.server_address[1],
            "opt/kosmos/packages-key=" + T.quiet(os.path.join(T.HOST, "signfile"), "public", key))

    code, variables = U.firmware()[0]
    writable, monitor = os.path.join(work, "vars.fd"), scratch.path("updatewin.sock")
    shutil.copy(variables, writable)
    port = scratch.port()
    qmp = scratch.path("updatewin.qmp")
    guest = T.Stick.__new__(T.Stick)
    guest.said = ""
    guest.guest = subprocess.Popen(
        [U.QEMU, "-M", "q35", "-m", "2G", "-smp", "4", "-vga", "none",
         "-device", "VGA,vgamem_mb=8", "-device", "virtio-rng-pci", "-display", "none",
         "-serial", "stdio", "-monitor", "unix:%s,server,nowait" % monitor,
         "-qmp", "unix:%s,server,nowait" % qmp,
         "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=" + code,
         "-drive", "if=pflash,format=raw,unit=1,file=" + writable,
         "-device", "qemu-xhci,id=xhci", "-drive", "if=none,id=stick,format=raw,file=" + stick,
         "-device", "usb-storage,bus=xhci.0,drive=stick", "-device", "virtio-tablet-pci",
         "-netdev", "user,id=net0,hostfwd=tcp:127.0.0.1:%d-:23" % port,
         "-device", "e1000e,netdev=net0"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.PIPE)
    os.set_blocking(guest.guest.stdout.fileno(), False)

    # The other suites' pointer, on this guest's socket.
    pointer = R.Guest.__new__(R.Guest)
    pointer.qmp, pointer.qmppath, pointer.timeout = None, qmp, 10

    fails, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1

        if not ok:
            fails.append(complaint + ": %r" % guest.said[-700:])
            raise Stop

    def shot(name):
        raw = os.path.join(work, name + ".ppm")
        screen.ask("screendump " + raw, 0.6)
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", raw,
                        os.path.join(SHOTS, "kosmos-update-%s.png" % name)], check=False)

    def press(name):
        """The mouse, on the button Packages said it drew in its details."""
        ends = time.monotonic() + 40

        while time.monotonic() < ends:
            guest.wait("\0", 0.3)
            at = re.findall(r"packages: window at (\d+),(\d+)", guest.said)
            told = re.findall(r"packages: buttons kosmos: (.*)", guest.said)
            button = re.search(r"\b%s@(\d+),(\d+)" % name, told[-1]) if told else None

            if at and button:
                x, y = int(at[-1][0]) + int(button.group(1)), int(at[-1][1]) + int(button.group(2))
                pointer.mouse_to(*R._to_tablet(x, y, W, H))
                time.sleep(0.3)
                pointer.mouse_button(True)
                pointer.mouse_button(False)
                return True

        return False

    try:
        screen = X.Monitor(monitor)
        check(guest.wait("systemapps: Kosmos %s is available" % later, 120), "it was not offered at login")
        time.sleep(2.5)
        shot("login")
        session = S.connect(port)
        session.put(OPEN, "/Temporary/open.lua")
        session.run("/Temporary/open.lua")
        time.sleep(4)
        shot("offered")
        check(press("Update"), "Update was not there to press")
        check(guest.wait("update: a new Kosmos is on the stick", 150), "Update did not bring it")
        time.sleep(3)
        shot("ready")
        since = len(guest.said)
        check(press("Restart"), "Restart was not there to press")
        check(guest.wait("update: this Kosmos is the one to start from now on", 150, since), "it did not start again and be kept")
        session = S.connect(port)
        said = session.run("system")
        said = said.decode("utf-8", "replace") if isinstance(said, bytes) else said
        check("started from place 2" in said, "it is not the second place: %r" % said[-300:])
    except Stop:
        shot("stopped")
    finally:
        guest.close()
        httpd.shutdown()
        shutil.rmtree(work, ignore_errors=True)

    if fails:
        print("FAIL: %d of %d checks on a new Kosmos taken from the desktop:" % (len(fails), checks))
        print("\n".join("  " + f for f in fails))
        return 1

    print("PASS: %d checks on a new Kosmos taken from the desktop: said at login, brought by Update, "
          "started by Restart, kept." % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

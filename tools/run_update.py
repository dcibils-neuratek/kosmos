#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A new Kosmos put on the stick by the Kosmos that runs from it
(`docs/selfupdate.md` U2), and started by a PC's firmware.

The host's test writes an update to an image of the same stick with the power
gone at each write. Then the stick is started over USB, its /Home beside it:

  1. Updates that are not signed, are signed by another key, have a wrong
     byte, are for another processor and are older are each refused, with the
     reason, and the stick keeps its record.
  2. A program cannot say in Kosmos's place that it is up.
  3. A signed one is taken, starts next from the second place, and is kept.
  4. `system back` starts the first again.
  5. A server offers one (`system_release.py`): with its description changed
     after it was signed it is not listed; `pkg update` brings a whole one,
     its download cut halfway the first time and gone on from there, and it
     starts next; and one no newer than this is not offered.

Usage: run_update.py kosmos.bin BOOTX64.EFI
"""

import functools
import hashlib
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

import mkusb_image as M                                     # noqa: E402
import run_uefi as U                                        # noqa: E402
import scratch                                              # noqa: E402
import system_release as O                                  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOST = os.path.join(ROOT, "build", "host")


def quiet(*argv):
    return subprocess.run(argv, check=True, capture_output=True, text=True, cwd=ROOT).stdout.strip()


def statement(kernel, version, arch="x86_64"):
    return ("kosmos-system 1\narch %s\nversion %s\nbytes %d\nsha256 %s\n"
            % (arch, version, len(kernel), hashlib.sha256(kernel).hexdigest()))


class Server(http.server.SimpleHTTPRequestHandler):
    """The offer's folder, `cut` the number of downloads to end halfway."""
    cut = 0
    asked = []

    def do_GET(self):
        Server.asked.append((self.path, self.headers.get("Range")))
        path = self.translate_path(self.path)

        if not os.path.isfile(path):
            self.send_error(404)
            return

        with open(path, "rb") as f:
            body = f.read()

        start = int(re.match(r"bytes=(\d+)-", self.headers.get("Range", "bytes=0-")).group(1))
        self.send_response(206 if start else 200)
        self.send_header("Content-Length", str(len(body) - start))
        if start:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, len(body) - 1, len(body)))
        self.end_headers()
        end = len(body)

        if self.path == "/kosmos.zip" and Server.cut:
            Server.cut -= 1
            end = len(body) // 2

        self.wfile.write(body[start:end])
        self.close_connection = True

    def log_message(self, *a):
        pass


class Stick:
    """A guest started from the stick, its serial line a prompt."""

    def __init__(self, stick, work):
        code, variables = U.firmware()[0]
        writable = os.path.join(work, "vars.fd")
        shutil.copy(variables, writable)
        self.guest = subprocess.Popen(
            [U.QEMU, "-M", "q35", "-m", "2G", "-smp", "2", "-vga", "none", "-display", "none",
             "-serial", "stdio",
             "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=" + code,
             "-drive", "if=pflash,format=raw,unit=1,file=" + writable,
             "-device", "qemu-xhci,id=xhci", "-drive", "if=none,id=stick,format=raw,file=" + stick,
             "-device", "usb-storage,bus=xhci.0,drive=stick",
             "-netdev", "user,id=net0", "-device", "e1000e,netdev=net0"],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.PIPE)
        os.set_blocking(self.guest.stdout.fileno(), False)
        self.said = ""
        self.wait("kosmos> ", 120)

    def wait(self, text, seconds, since=0):
        ends = time.monotonic() + seconds

        while time.monotonic() < ends:
            self.said += (self.guest.stdout.read() or b"").decode("utf-8", "replace").replace("\r", "")

            if text in self.said[since:]:
                return True

            time.sleep(0.05)

        return False

    def run(self, command, seconds=60):
        """What `command` said, up to the prompt after it."""
        since = len(self.said)
        self.guest.stdin.write(command.encode() + b"\n")
        self.guest.stdin.flush()
        self.wait("\nkosmos> ", seconds, since)
        return self.said[since:]

    def close(self):
        self.guest.kill()
        self.guest.wait()


def main():
    kernel, loader = sys.argv[1], sys.argv[2]

    if U.firmware()[0] is None:
        print("FAIL: no firmware to start a stick with: %s" % U.firmware()[1])
        return 1

    work = scratch.directory("update")
    stick, home = os.path.join(work, "stick.img"), os.path.join(work, "home.img")
    keys = {}

    for name in ("ours", "another"):
        keys[name] = os.path.join(work, name + ".key")

        with open(keys[name], "w") as f:
            f.write(secrets.token_hex(32) + "\n")

    with open(kernel, "rb") as f:
        built = f.read()

    with open(os.path.join(ROOT, "VERSION")) as f:
        version = f.read().strip()

    # The bad ones are small, since none of them is ever written.
    small = bytes(range(256)) * 64
    wrong = bytearray(small)
    wrong[9999] ^= 1
    offers = {
        "good": (built, statement(built, version), "ours"),
        "unsigned": (small, statement(small, version), None),
        "another": (small, statement(small, version), "another"),
        "damaged": (bytes(wrong), statement(small, version), "ours"),
        "arm": (small, statement(small, version, "aarch64"), "ours"),
        "older": (small, statement(small, "0.12.1"), "ours"),
    }

    offered = os.path.join(work, "offered")
    os.makedirs(offered)
    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Server, directory=offered))
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    lua, kfs = os.path.join(HOST, "lua"), os.path.join(ROOT, "tools", "kfs.lua")
    files = []

    folders = os.path.join(work, "home")

    for name, (body, text, key) in offers.items():
        folder = os.path.join(folders, name)
        os.makedirs(folder)

        with open(os.path.join(folder, "kosmos.bin"), "wb") as f:
            f.write(body)

        with open(os.path.join(folder, "system.txt"), "w") as f:
            f.write(text)

        signature = quiet(os.path.join(HOST, "signfile"), "sign", keys[key],
                          os.path.join(folder, "system.txt")) if key else "0" * 128

        with open(os.path.join(folder, "system.sig"), "w") as f:
            f.write(signature + "\n")

        files += ["%s/%s:/Home/%s/%s" % (folder, part, name, part)
                  for part in ("kosmos.bin", "system.txt", "system.sig")]

    quiet(lua, kfs, "create", home, "160", *files)

    quiet(sys.executable, os.path.join(ROOT, "tools", "mkusb_image.py"), kernel, stick,
          "--loader", loader, "--home", home,
          "opt/kosmos/packages=10.0.2.2:%d" % httpd.server_address[1],
          "opt/kosmos/packages-key=" + quiet(os.path.join(HOST, "signfile"), "public", keys["ours"]))

    # A Kosmos of a later version: this one's bytes, offered as another.
    later = ".".join(version.split(".")[:2] + [str(int(version.split(".")[2]) + 1)])
    O.offer(kernel, offered, keys["ours"], later, "What is new: a test.")

    fails, checks = [], 0

    def check(ok, complaint, said=""):
        nonlocal checks
        checks += 1

        if not ok:
            fails.append(complaint + ": %r" % said[-500:])

    def record():
        with open(stick, "rb") as f:
            f.seek(U.ESP_AT)
            boot = f.read(M.ESP_MB * 1048576)

        return set(re.findall(rb"KOSCHOIC.{4}(.{2})", boot, re.S))   # good, trying

    host = subprocess.run([os.path.join(HOST, "test_bootplace"), stick, kernel],
                          capture_output=True, text=True)
    check(host.returncode == 0, "the host's test of the places", host.stdout)

    before = record()
    guest = Stick(stick, work)

    try:
        check(guest.wait("update: this start finished", 60), "the first start was not written down", guest.said)
        said = guest.run("system")
        check("Kosmos %s, started from place 1" % version in said, "the first start", said)

        for name, why in (("unsigned", "it is not signed by Kosmos"),
                          ("another", "it is not signed by Kosmos"),
                          ("damaged", "it is damaged"),
                          ("arm", "it is for another kind of processor"),
                          ("older", "it is older than this one")):
            said = guest.run("system install /Home/" + name)
            check("system: not done: " + why in said, "one that is %s was not refused" % name, said)

        said = guest.run('print("SAID", use("/Kosmos/Libraries/selfupdate.lua").started())')
        check("this program may not say so" in said, "the prompt could say Kosmos was up", said)
        check(record() == before, "a refused update changed the stick's record")

        said = guest.run("system install /Home/good", 150)
        check("the new Kosmos is on the stick, for the next start" in said, "a signed one was not taken", said)
        said = guest.run("system")
        check("A new one starts next, from place 2" in said, "the new one is not to start next", said)
        guest.close()

        guest = Stick(stick, work)
        kept = guest.wait("update: this Kosmos is the one to start from now on", 60)
        check(kept, "the new one was not kept", guest.said)
        said = guest.run("system")
        check("started from place 2" in said and "starts next" not in said, "it did not start from place 2", said)
        said = guest.run("system back", 60)
        check("the Kosmos from before is the next to start" in said, "going back was refused", said)
        guest.close()

        guest = Stick(stick, work)
        check(guest.wait("update: this start finished", 60), "going back was not written down", guest.said)
        check("did not finish" not in guest.said, "a start after one that finished was careful", guest.said)
        said = guest.run("system")
        check("started from place 1" in said and "did not reach" not in said, "it did not go back", said)

        guest.run('for _ = 1, 100 do local i = fs.net_info("/Network") if i and i.address and '
                  'i.address ~= "\\0\\0\\0\\0" then break end sys.sleep(25) end')
        facts = os.path.join(offered, "kosmos.txt")

        with open(facts) as f:
            good = f.read()

        with open(facts, "w") as f:
            f.write(good.replace("a test", "a lie!"))

        said = guest.run("pkg list")
        check(later not in said, "an offer changed after it was signed was listed", said)

        with open(facts, "w") as f:
            f.write(good)

        said = guest.run("pkg list")
        check("%s installed, %s here" % (version, later) in said, "the new one is not listed", said)
        Server.cut = 1
        said = guest.run("pkg update", 180)
        check("kosmos - not installed" in said and "stick" not in said, "a cut download was taken", said)
        said = guest.run("pkg update", 180)
        check("kosmos - %s -> %s in the stick, for the next start" % (version, later) in said,
              "pkg update did not bring it", said)
        check(any(p == "/kosmos.zip" and r for p, r in Server.asked), "the cut download began again",
              str(Server.asked[-3:]))
        said = guest.run("system")
        check("A new one starts next, from place 2" in said, "what pkg brought is not next to start", said)
        said = guest.run("pkg update")
        check("everything installed is the version offered" in said, "it was offered again", said)
        said = guest.run('print("LEFT", #(fs.list("/Home/System/Update") or {}))')
        check("LEFT\t0" in said or "LEFT 0" in said, "its files were left on the disk", said)
        guest.close()

        guest = Stick(stick, work)
        check(guest.wait("update: this Kosmos is the one to start from now on", 60), "the one pkg brought was not kept", guest.said)

        # This one is really `version`, so the same number is no news.
        O.offer(kernel, offered, keys["ours"], version, "The same.")
        said = guest.run("pkg list")
        check("kosmos     Kosmos" in said and "installed" in said and " here" not in said.split("kosmos  ")[-1].split("\n")[0],
              "the same version was offered as new", said)
    finally:
        guest.close()
        httpd.shutdown()
        shutil.rmtree(work, ignore_errors=True)

    if fails:
        print("FAIL: %d of %d checks on Kosmos updating its stick:" % (len(fails), checks))
        print("\n".join("  " + f for f in fails))
        return 1

    print("PASS: %d checks on Kosmos updating its stick: five bad ones refused, a signed one taken, "
          "started, kept, and gone back from; and one brought by pkg update from a server." % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

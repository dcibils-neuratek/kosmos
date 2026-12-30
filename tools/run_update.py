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

Usage: run_update.py kosmos.bin BOOTX64.EFI
"""

import hashlib
import os
import re
import secrets
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import mkusb_image as M                                     # noqa: E402
import run_uefi as U                                        # noqa: E402
import scratch                                              # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOST = os.path.join(ROOT, "build", "host")


def quiet(*argv):
    return subprocess.run(argv, check=True, capture_output=True, text=True, cwd=ROOT).stdout.strip()


def statement(kernel, version, arch="x86_64"):
    return ("kosmos-system 1\narch %s\nversion %s\nbytes %d\nsha256 %s\n"
            % (arch, version, len(kernel), hashlib.sha256(kernel).hexdigest()))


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
             "-device", "usb-storage,bus=xhci.0,drive=stick"],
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
          "opt/kosmos/packages-key=" + quiet(os.path.join(HOST, "signfile"), "public", keys["ours"]))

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

        return re.findall(rb"KOSCHOIC.{8}", boot, re.S)

    host = subprocess.run([os.path.join(HOST, "test_bootplace"), stick, kernel],
                          capture_output=True, text=True)
    check(host.returncode == 0, "the host's test of the places", host.stdout)

    before = record()
    guest = Stick(stick, work)

    try:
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
        kept = guest.wait("system: this Kosmos is kept", 60)
        check(kept, "the new one was not kept", guest.said)
        said = guest.run("system")
        check("started from place 2" in said and "starts next" not in said, "it did not start from place 2", said)
        said = guest.run("system back", 60)
        check("the Kosmos from before is the next to start" in said, "going back was refused", said)
        guest.close()

        guest = Stick(stick, work)
        said = guest.run("system")
        check("started from place 1" in said and "did not reach" not in said, "it did not go back", said)
    finally:
        guest.close()
        shutil.rmtree(work, ignore_errors=True)

    if fails:
        print("FAIL: %d of %d checks on Kosmos updating its stick:" % (len(fails), checks))
        print("\n".join("  " + f for f in fails))
        return 1

    print("PASS: %d checks on Kosmos updating its stick: five bad ones refused, a signed one taken, "
          "started, kept, and gone back from." % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

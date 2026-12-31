#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Two Kosmoses on one stick, and the loader's choice between them
(`docs/selfupdate.md` U1), started by a PC's firmware from a USB stick.

  1. A new one in the second place is started once, and says so to the
     kernel. The machine is switched off before anybody keeps it, and the
     next start is the first one.
  2. A new one with a wrong byte is not started: the machine restarts by
     itself into the first.
  3. A record that cannot be read: the first one starts.
  4. A stick that cannot be written: the first one starts, since a new one
     that hung could not be passed over.
  5. A start cut off before the desktop: the next one leaves out the drivers
     the desktop can do without, and says so to the kernel. If that one is cut
     off too, leaving them out is no help, and the one after is whole.

Usage: run_places.py kosmos.bin BOOTX64.EFI
"""

import os
import shutil
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import mkusb_image as M                                     # noqa: E402
import run_uefi as U                                        # noqa: E402
import scratch                                              # noqa: E402

ESP = "@@%d" % U.ESP_AT
SECONDS = 150


def put(stick, name, data):
    path = stick + "." + name

    with open(path, "wb") as f:
        f.write(data)

    subprocess.run(["mcopy", "-n", "-o", "-i", stick + ESP, path, "::/boot/" + name],
                   check=True, capture_output=True)
    os.remove(path)


def start(stick, until, work, readonly=False):
    """The serial line of one start, up to `until` or the time allowed."""
    code, variables = U.firmware()[0]
    writable = os.path.join(work, os.path.basename(stick) + ".vars")
    shutil.copy(variables, writable)
    drive = "if=none,id=stick,format=raw,file=" + stick + (",readonly=on" if readonly else "")
    guest = subprocess.Popen(
        [U.QEMU, "-M", "q35", "-m", "2G", "-vga", "none", "-display", "none", "-serial", "stdio",
         "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=" + code,
         "-drive", "if=pflash,format=raw,unit=1,file=" + writable,
         "-device", "qemu-xhci,id=xhci", "-drive", drive,
         "-device", "usb-storage,bus=xhci.0,drive=stick"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.PIPE)
    os.set_blocking(guest.stdout.fileno(), False)
    said, ends, asked = b"", time.monotonic() + SECONDS, False

    try:
        while time.monotonic() < ends and until not in said:
            said += guest.stdout.read() or b""

            if b"kosmos>" in said and not asked:
                asked = True
                guest.stdin.write(b'print("START", sys.boot("kosmos-boot/start"), "OVER", "PLACE", sys.boot("kosmos-boot/place"), '
                                  b'sys.boot("kosmos-boot/new"), "END")\n')
                guest.stdin.flush()

            time.sleep(0.1)
    finally:
        guest.kill()
        guest.wait()

    return said.decode("utf-8", "replace").replace("\r", "").replace("\t", " ")


def main():
    kernel, loader = sys.argv[1], sys.argv[2]

    if U.firmware()[0] is None:
        print("FAIL: no firmware to start a stick with: %s" % U.firmware()[1])
        return 1

    work = scratch.directory("places")
    first = os.path.join(work, "stick.img")
    subprocess.run([sys.executable, M.__file__, kernel, first,
                    "--loader", loader], check=True, capture_output=True)

    with open(kernel, "rb") as f:
        built = f.read()

    size = len(built)
    sums = M.page_sums(kernel).ljust(M.PLACE_SUMS, b"\0")
    offered = bytes(512) + M.choice_record(3, 1, 2, 0, (size, size))
    fails, checks, lock = [], [0], threading.Lock()

    def check(ok, complaint, said):
        with lock:
            checks[0] += 1

            if not ok:
                fails.append(complaint + ":\n    " + "\n    ".join(
                    l for l in said.splitlines() if "place" in l.lower() or "Kosmos" in l)[-900:])

    one = M.choice_record(1, 1, 0, 0, (size, 0)) + bytes(512)

    def stick(name, second=None, choice=offered):
        path = os.path.join(work, name + ".img")
        shutil.copy(first, path)

        if second is not None:
            put(path, "second.bin", second.ljust(M.PLACE_BYTES, b"\0"))
            put(path, "second.sums", sums)

        put(path, "choice", choice)
        return path

    def once():
        path = stick("once", built)
        said = start(path, b"END\r", work)
        check("the Kosmos in place 2, new, for the first time" in said,
              "a new Kosmos was not started from the second place", said)
        check("PLACE 2 1 END" in said, "the new one was not told it is new", said)
        said = start(path, b"END\r", work)
        check("the new one started and did not reach the desktop" in said and "PLACE 1 back END" in said,
              "after a new one that nobody kept, the first was not started", said)

    def cut_off():
        path = stick("cut", None, one)
        whole = start(path, b"END\r", work)
        careful = start(path, b"END\r", work)
        after = start(path, b"END\r", work)
        check("START nil OVER" in whole, "the first start was careful", whole)
        check("the last start did not finish" in careful and "START careful OVER" in careful,
              "the start after one cut off was not careful", careful)
        check("START nil OVER" in after, "every start after one cut off is careful", after)

    def damaged():
        wrong = bytearray(built)
        wrong[5 * 4096 + 9] ^= 1
        said = start(stick("damaged", bytes(wrong)), b"END\r", work)
        check("1 of its" in said and "The machine restarts into the one from before" in
              said.replace("\n", " "), "a new one with a wrong byte was not refused", said)
        check("PLACE 1 back END" in said, "the machine did not restart into the first", said)

    def torn():
        said = start(stick("torn", None, bytes(1024)), b"END\r", work)
        check("couldn't read which Kosmos to start" in said and "PLACE 1 nil END" in said,
              "with no record to read, the first was not started", said)

    def unwritable():
        said = start(stick("readonly", built), b"END\r", work, True)
        check("couldn't note on the stick" in said and "PLACE 1 back END" in said,
              "on a stick that cannot be written, the first was not started", said)

    threads = [threading.Thread(target=t) for t in (once, damaged, torn, unwritable, cut_off)]

    for t in threads:
        t.start()

    for t in threads:
        t.join()

    shutil.rmtree(work, ignore_errors=True)

    if fails or checks[0] != 10:
        print("FAIL: %d of %d checks on two Kosmoses on a stick:" % (len(fails), checks[0]))
        print("\n".join("  " + f for f in fails))
        return 1

    print("PASS: 10 checks on two Kosmoses on a stick: a new one started once and passed over, one "
          "with a wrong byte refused, the first started when the record cannot be read or written, "
          "and a careful start after one cut off.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

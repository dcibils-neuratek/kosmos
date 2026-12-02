#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos booted over the network, with /Home on a stick (`testing.md` 18.348).

Diego, 2 October 2026: "is there any way we can simulate the e1000 driver in
qemu so i dont have to build sticks all the time?", then "lets try network
boot" (`roadmap.md`, the M700 booted over the network). The M700's firmware
fetches Kosmos's loader by PXE, the loader fetches the kernel beside it by
TFTP through the firmware's own protocol (`boot/efi/loader.c`,
`source_read`), and `/Home` stays on the stick in the machine, named by the
command line `tools/netboot.py` took off that stick.

This is that, under OVMF: QEMU's own DHCP and TFTP serving the folder
`netboot.py` laid out, the network card first in the boot order, and the
`/Home` stick on USB as the M700's is - so the stick must *not* be what
boots. Checked, in the order it happens:

- the firmware fetched the loader over the network, not off the stick;
- the loader said where it came from and fetched the kernel from there;
- the kernel was the build's, page for page, and said so on its own line;
- `/Home` is the stick's Kosmos partition, where its command line points;
- a command line longer than 200 characters reaches the kernel to its last
  word - the loader read 200 bytes of it, and over the network a longer
  file failed to read at all, so on 11 October the M700 came up with no
  `/Home`, no desktop and no Telnet from a line of 278;
- that line is the machine's own, `boot/<address>.cmdline`, with the
  shared one beside it lacking the last word (`boot.md`, a command line per
  machine) - the card given a fixed address so the name is known;
- and a line longer than the loader's 384 is refused in words, not cut -
  read from the shared file once the machine's is gone, which is the
  fallback a machine nobody listed takes.

**OVMF's network stack starts only with a source of randomness** - EDK II
has required one since its TCP and DHCP were made unpredictable - and
QEMU's default processor has no RDRAND, so a virtio-rng device is given it.
The M700's processor has RDRAND; this is QEMU's need, not Kosmos's.

Usage: run_netboot.py FOLDER HOME_STICK
"""

import os
import re
import shutil
import struct
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402
from run_uefi import firmware                               # noqa: E402

QEMU = "qemu-system-x86_64"
CARD = "52:54:00:12:34:56"
OWN = CARD.replace(":", "") + ".cmdline"


def main():
    folder = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/netboot-test"
    stick = sys.argv[2] if len(sys.argv) > 2 else "build/x86_64/kosmos-uefi-home.img"
    failed, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    fw, why = firmware()

    if fw is None:
        print("SKIP: no firmware to boot over the network with: %s" % why)
        return 0

    for path in (os.path.join(folder, "bootx64.efi"),
                 os.path.join(folder, "boot", "kosmos.bin"), stick):
        if not os.path.isfile(path):
            print("FAIL: no %s - `make gate-images` lays the folder out" % path)
            return 1

    code, varsfd = fw
    work = scratch.directory()
    writable = os.path.join(work, "vars.fd")
    shutil.copy(varsfd, writable)

    # The folder as laid out, its command line made long: padding, then a
    # word at the very end the machine is asked for.
    served = os.path.join(work, "served")
    shutil.copytree(folder, served)
    line_file = os.path.join(served, "boot", "kosmos.cmdline")
    own_file = os.path.join(served, "boot", OWN)
    with open(line_file) as f:
        words = f.read().strip()
    pad = " ".join("opt/kosmos/pad%02d=%s" % (n, "x" * 8) for n in range(1, 99))
    room = 384 - len(words) - len(" opt/kosmos/tail=reached") - 1
    long_words = (words + " " + pad[:room].rsplit(" ", 1)[0]
                  + " opt/kosmos/tail=reached")
    # The machine's own file holds the long line; the shared one keeps the
    # words without its tail, so the tail reaching the kernel says which
    # file the loader read.
    with open(own_file, "w") as f:
        f.write(long_words + "\n")

    # The partition the stick names, off its GPT as `run_uefi.py` reads it.
    with open(stick, "rb") as f:
        f.seek(512)
        header = f.read(92)
        f.seek(struct.unpack_from("<Q", header, 72)[0] * 512 + 128)
        second = f.read(128)

    first, last = struct.unpack_from("<QQ", second, 32)

    cmd = [QEMU, "-M", "q35", "-m", "4G", "-no-reboot",
           "-vga", "none", "-display", "none", "-serial", "stdio",
           "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=" + code,
           "-drive", "if=pflash,format=raw,unit=1,file=" + writable,
           "-netdev", "user,id=n0,tftp=%s,bootfile=bootx64.efi"
           % os.path.abspath(served),
           "-device", "virtio-net-pci,netdev=n0,romfile=,bootindex=0,mac=" + CARD,
           "-device", "virtio-rng-pci",
           "-device", "qemu-xhci,id=xhci",
           "-drive", "if=none,id=stick,format=raw,snapshot=on,file=" + stick,
           "-device", "usb-storage,bus=xhci.0,drive=stick,bootindex=1"]

    p = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, stdin=subprocess.PIPE)
    os.set_blocking(p.stdout.fileno(), False)

    out, typed = b"", False
    start = quiet = time.time()

    try:
        while time.time() - start < 180.0:
            chunk = p.stdout.read()

            if chunk:
                out += chunk
                quiet = time.time()
            else:
                time.sleep(0.1)

            if not typed and b"kosmos>" in out and time.time() - quiet > 0.5:
                p.stdin.write(b"diskinfo\n")
                p.stdin.flush()
                typed = 1

            if typed == 1 and out.count(b"kosmos>") >= 2:
                p.stdin.write(b'print("tail:", sys.boot("opt/kosmos/tail"))\n')
                p.stdin.flush()
                typed = 2

            if typed == 2 and out.count(b"kosmos>") >= 3:
                time.sleep(0.5)
                out += p.stdout.read() or b""
                break
    finally:
        p.kill()
        p.wait()

    said = re.sub(r"\x1b\[[0-9;=?]*[A-Za-z]", "",
                  out.decode("utf-8", "replace")).replace("\r", "")
    shown = "\n    ".join(l.strip() for l in said.splitlines()
                           if "kosmos-boot" in l or "PXE" in l or "NBP" in l
                           or "the loader:" in l or "disk:" in l
                           or "Kosmos partition" in l
                           or "the command line:" in l)

    check("Start PXE over IPv4" in said
          and "UEFI PXEv4" in said and "no \\boot\\disk.img on this stick" not in said,
          "the firmware did not boot the loader over the network - or booted "
          "the stick instead:\n    " + shown)

    check(re.search(r"this loader came over the network: this machine at "
                    r"10\.0\.2\.15, its files from 10\.0\.2\.2", said) is not None,
          "the loader did not say it came over the network, and from where:"
          "\n    " + shown)

    check(re.search(r"the kernel: \d+ KB fetched from 10\.0\.2\.2", said)
          is not None
          and "the kernel is the build's, page for page" in said,
          "the kernel was not fetched over the network and held to the "
          "build's sums:\n    " + shown)

    check("fetched over the network, against the build: same" in said,
          "the kernel's own line did not say it was fetched over the network "
          "and was the build's:\n    " + shown)

    check(("on the Kosmos partition on USB unit 0, blocks %d to %d"
           % (first, last)) in said,
          "/Home was not the stick's Kosmos partition, blocks %d to %d:\n    %s"
          % (first, last, shown))

    check("tail:\treached" in said,
          "a word at the end of a %d-character command line did not reach the "
          "kernel:\n    %s" % (len(long_words), "\n    ".join(
              l.strip() for l in said.splitlines() if "tail" in l or "cmdline" in l)))

    check(("the command line: boot/%s, %d characters" % (OWN, len(long_words)))
          in said,
          "the loader did not say it read this machine's own command line, "
          "boot/%s:\n    %s" % (OWN, shown))

    elapsed = time.time() - start

    # Longer than the loader reads: refused, with its sentence, and no
    # kernel started.
    os.remove(own_file)
    with open(line_file, "w") as f:
        f.write(long_words + " opt/kosmos/over=" + "y" * 40 + "\n")
    shutil.copy(varsfd, writable)
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, stdin=subprocess.PIPE)
    os.set_blocking(p.stdout.fileno(), False)
    out, begun = b"", time.time()
    try:
        while time.time() - begun < 90.0 and b"longer than the 384" not in out:
            out += p.stdout.read() or b""
            time.sleep(0.1)
        time.sleep(0.5)
        out += p.stdout.read() or b""
    finally:
        p.kill()
        p.wait()
    over = re.sub(r"\x1b\[[0-9;=?]*[A-Za-z]", "",
                  out.decode("utf-8", "replace")).replace("\r", "")
    check("longer than the 384 characters the loader reads" in over
          and "the command line: boot/kosmos.cmdline" in over
          and "kosmos>" not in over,
          "a command line over 384 characters was not refused before the kernel:"
          "\n    " + "\n    ".join(over.strip().splitlines()[-6:]))

    if failed:
        print("FAIL: %d of %d checks on booting over the network:"
              % (len(failed), checks))
        for f in failed:
            print("  " + f)
        return 1

    print("PASS: %d checks on booting over the network (the loader by PXE, "
          "the kernel by TFTP and held to the build's sums, /Home on the "
          "stick, the machine's own command line of %d characters to its last "
          "word, the shared one when it has none, refused when too long), %.0f s to the prompt." % (checks, len(long_words), elapsed))
    return 0


if __name__ == "__main__":
    sys.exit(main())

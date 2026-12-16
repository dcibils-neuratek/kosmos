#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""What a boot server hands a machine, laid out in a folder (`make netboot`).

Diego, 2 October 2026: "is there any way we can simulate the e1000 driver in
qemu so i dont have to build sticks all the time?", then "lets try network
boot" (`roadmap.md`, the M700 booted over the network). The machine's
firmware fetches `bootx64.efi` - Kosmos's own loader - by TFTP, and the
loader fetches the rest beside it (`boot/efi/loader.c`, `source_read`):

    bootx64.efi           the loader, as on a stick
    boot/kosmos.bin       the kernel and the userland image
    boot/kosmos.head      its first 36 KB, so the loader can claim the
                          kernel's place before fetching the rest
    boot/kosmos.sums      the build's sums, which the loader holds it to
    boot/kosmos.cmdline   the words the kernel is told, the same for every
                          machine

**One line for every machine** (`docs/boot.md`). The words name no
partition: Kosmos finds `/Home` by what a disk holds - the machine's SATA
disk first, then a stick - and `/Sandboxes` the same way, which
`opt/kosmos/sandboxes=search` asks for. A machine whose `/Home` is on a
stick keeps that stick plugged in.

**And words after them** (`--add`): `make netboot` adds
`opt/kosmos/vnc=control`, which lends the screen's keys and pointer to a
viewer from boot, and where this Mac waits to hear the machine is up.

Usage: netboot.py KERNEL --loader BOOTX64.EFI [--out DIR] [--words WORDS]
                  [--add WORDS]
"""

import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

from mkusb_image import page_sums                           # noqa: E402

HEAD_BYTES = 36 * 1024      # the loader's `head`, in `boot/efi/loader.c`


# The words every machine is told.
DEFAULT_WORDS = "opt/kosmos/boot=wm opt/kosmos/telnetd=23 opt/kosmos/sandboxes=search"
WORDS_MAX = 384            # CMDLINE_WORDS, boot/efi/loader.c


def write_words(path, words):
    # The loader reads 384 characters of words (CMDLINE_WORDS,
    # boot/efi/loader.c) and refuses a longer line; a line of 278 read into
    # its old 200 bytes failed over the network, and the M700 was told
    # nothing (11 October 2026).
    if len(words) > WORDS_MAX:
        sys.exit("netboot: the loader reads %d characters of the command line, "
                 "and the words for %s are %d" % (WORDS_MAX, os.path.basename(path),
                                                  len(words)))

    with open(path, "w") as f:
        f.write(words + "\n")


def main():
    args = sys.argv[1:]
    kernel = args.pop(0) if args and not args[0].startswith("--") else \
        os.path.join(ROOT, "build", "x86_64", "kosmos.bin")
    loader, out, words, added = None, os.path.join(ROOT, "build", "netboot"), DEFAULT_WORDS, ""

    while len(args) >= 2 and args[0] in ("--loader", "--out", "--words", "--add"):
        if args[0] == "--loader":
            loader = args[1]
        elif args[0] == "--out":
            out = args[1]
        elif args[0] == "--add":
            added = args[1].strip()
        else:
            words = args[1]

        args = args[2:]

    if loader is None or not os.path.isfile(loader):
        sys.exit("netboot: no loader at %s - `make x86-build` and the loader "
                 "build it" % loader)

    if not os.path.isfile(kernel):
        sys.exit("netboot: no kernel at %s - `make x86-build`" % kernel)

    if added:
        words = (words + " " + added).strip()

    boot = os.path.join(out, "boot")
    os.makedirs(boot, exist_ok=True)

    shutil.copyfile(loader, os.path.join(out, "bootx64.efi"))
    shutil.copyfile(kernel, os.path.join(boot, "kosmos.bin"))

    with open(kernel, "rb") as f:
        head = f.read(HEAD_BYTES)

    with open(os.path.join(boot, "kosmos.head"), "wb") as f:
        f.write(head)

    with open(os.path.join(boot, "kosmos.sums"), "wb") as f:
        f.write(page_sums(kernel))

    write_words(os.path.join(boot, "kosmos.cmdline"), words)

    print("netboot: %s holds the loader, a %.1f MB kernel, its sums and its "
          "command line" % (out, os.path.getsize(kernel) / 1048576.0))
    print("netboot: every machine is told: %s" % words)


if __name__ == "__main__":
    main()

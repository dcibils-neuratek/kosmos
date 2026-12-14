#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""What a boot server hands the M700, laid out in a folder (`make netboot`).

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
    boot/kosmos.cmdline   the words the kernel is told - taken from the stick
                          in the machine, so that `/Home` is that stick's

**`/Home` stays on the stick**, written once and left plugged in: its
command line names its own partition, and a boot over the network has to
name the same one, or the machine starts with an empty `/Home` in memory.
So the words come out of the stick's image - the newest development one
unless `--stick` says otherwise - read off its FAT the way `run_uefi.py`
reads them.

**And words of its own after them** (`--add`): `make netboot` adds
`opt/kosmos/vnc=control`, which lends the screen's keys and pointer to a
viewer from boot - the Mac's half of the build, boot and test loop (Diego, 3
October, choosing the command line over the Servers window's switch). The
boot server already hands the machine its kernel, so the word grants it
nothing it did not have.

**And a command line per machine** (`--machines FILE`, `boot.md`; Diego, 2
December 2026: "make the netboot work for the t14 too"). The loader asks
first for `boot/<address>.cmdline`, the card's address in twelve lowercase
hex digits, and falls back to `boot/kosmos.cmdline`. The file, kept out of
the repository with `make netboot`'s `NETBOOT_MACHINES`, has a line per
machine: its address, then the words, or `stick=IMAGE` for a stick's words.
`--add` goes after each.

Usage: netboot.py KERNEL --loader BOOTX64.EFI [--stick IMAGE] [--out DIR]
                  [--words WORDS] [--add WORDS] [--machines FILE]
"""

import glob
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

from mkusb_image import page_sums                           # noqa: E402

ESP_AT = 34 * 512           # the ESP starts at the GPT's first usable sector
HEAD_BYTES = 36 * 1024      # the loader's `head`, in `boot/efi/loader.c`


# The words for a machine with no line of its own, when there is no stick.
DEFAULT_WORDS = "opt/kosmos/boot=wm opt/kosmos/telnetd=23"


def stick_words(image):
    """What the stick tells the kernel, off its ESP, or None."""
    got = subprocess.run(["mtype", "-i", "%s@@%d" % (image, ESP_AT),
                          "::/boot/kosmos.cmdline"], capture_output=True)

    if got.returncode != 0:
        return None

    return got.stdout.decode("utf-8", "replace").strip()


WORDS_MAX = 384            # CMDLINE_WORDS, boot/efi/loader.c


def machines(path):
    """The machines in `path`: (address as twelve hex digits, words), in
    order. A missing file is no machines; a line that is not an address and
    words stops the build, naming the line."""
    if not path or not os.path.isfile(path):
        return []

    found = []

    with open(path) as f:
        for number, line in enumerate(f, 1):
            line = line.split("#", 1)[0].strip()

            if not line:
                continue

            address, _, words = line.partition(" ")
            words = words.strip()

            if not re.fullmatch(r"([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}", address) \
                    or not words:
                sys.exit("netboot: %s:%d is not an address and its words"
                         % (path, number))

            if words.startswith("stick="):
                image = os.path.expanduser(words[len("stick="):])
                image = image if os.path.isabs(image) else os.path.join(ROOT, image)
                words = stick_words(image) if os.path.isfile(image) else None

                if words is None:
                    sys.exit("netboot: %s:%d names %s, which has no "
                             "boot/kosmos.cmdline to take" % (path, number, image))

            found.append((re.sub(r"[:-]", "", address).lower(), words))

    return found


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


def newest_stick():
    """The newest development stick this tree built, which is the one most
    likely to be in the machine."""
    images = glob.glob(os.path.join(ROOT, "build", "x86_64",
                                    "kosmos-usb-*-development.img"))

    return max(images, key=os.path.getmtime) if images else None


def main():
    args = sys.argv[1:]
    kernel = args.pop(0) if args and not args[0].startswith("--") else \
        os.path.join(ROOT, "build", "x86_64", "kosmos.bin")
    loader, stick, out, words = None, None, os.path.join(ROOT, "build", "netboot"), None
    added, listed = "", None

    while len(args) >= 2 and args[0] in ("--loader", "--stick", "--out", "--words",
                                         "--add", "--machines"):
        if args[0] == "--machines":
            listed = args[1]
        elif args[0] == "--loader":
            loader = args[1]
        elif args[0] == "--stick":
            stick = args[1]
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

    if words is None:
        stick = stick or newest_stick()

        if stick is not None and os.path.isfile(stick):
            words = stick_words(stick)

            if words is None:
                sys.exit("netboot: %s has no boot/kosmos.cmdline to take" % stick)
        elif listed is not None and machines(listed):
            # With no stick, a machine that is not listed gets the desktop alone.
            words = DEFAULT_WORDS
        else:
            sys.exit("netboot: no stick image to take the command line from; "
                     "give --stick, --words or --machines")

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

    # Each machine's own, and none left from a machine taken off the list.
    for old in glob.glob(os.path.join(boot, "*.cmdline")):
        if re.fullmatch(r"[0-9a-f]{12}\.cmdline", os.path.basename(old)):
            os.remove(old)

    own = machines(listed)

    for address, machine_words in own:
        if added:
            machine_words = (machine_words + " " + added).strip()

        write_words(os.path.join(boot, address + ".cmdline"), machine_words)

    print("netboot: %s holds the loader, a %.1f MB kernel, its sums and its "
          "command line" % (out, os.path.getsize(kernel) / 1048576.0))
    print("netboot: the kernel is told: %s" % words)

    if stick:
        print("netboot: /Home is the stick from %s, which stays in the "
              "machine" % os.path.basename(stick))

    for address, _ in own:
        print("netboot: %s has a command line of its own, boot/%s.cmdline"
              % (":".join(address[i:i + 2] for i in range(0, 12, 2)), address))


if __name__ == "__main__":
    main()

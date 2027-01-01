#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The files of a Kosmos release, for both processors.

    python3 tools/release_files.py            into build/release

Run it from a clean tree at the release's tag, after `make x86-build` and
`make build/kosmos.elf` in their release form and `packages_release.py` for
each processor. Each disk is laid from those packages, so Packages finds
every application on it installed. No file of a person's is on it.

`kosmos-VERSION-essentials-ARCH.zip` is the Essentials bundle with a signed
list of its own. Kosmos Launcher fetches it with the system and hands it to
the machine (`docs/packages.md` P8).

`kosmos-VERSION-usb-x86_64.img.gz` is one image for a USB stick: the system
and that same disk, ready to start a PC with no internet.
"""

import gzip
import hashlib
import os
import shutil
import subprocess
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import installed as I                                         # noqa: E402
import packages as P                                          # noqa: E402
import scratch                                                # noqa: E402

ROOT = P.ROOT
OUT = os.path.join(ROOT, "build", "release")
RECEIPTS = "/Home/Packages"    # `packages.KEPT` in packages.lua
SPARE_MB = 1000                 # room for a person's own files

LOADER = os.path.join(ROOT, "build", "x86_64", "BOOTX64.EFI")
STICK_WORDS = ("opt/kosmos/boot=wm", "opt/kosmos/release=1")

KERNELS = {"x86_64": "build/x86_64/kosmos.bin", "aarch64": "build/kosmos.elf"}
HOMES = {"x86_64": "home", "aarch64": "home-aarch64"}
SCRIPTS = ("run-kosmos-arm.sh", "run-kosmos-x86.sh")


def index(folder):
    """The packages in `folder`, each its facts by name."""
    with open(os.path.join(folder, "index.txt"), encoding="utf-8") as f:
        text = f.read()

    return [{key: value.strip() for key, _, value in
             (line.partition(" ") for line in part.splitlines() if not line.startswith("#"))}
            for part in text.split("\n\n") if "\nzip" in part]


def home_files(arch, work):
    """(here, guest) for each file of the disk: the packages' unpacked in
    `work`, then what `installed.py` lays that no package carries."""
    folder = os.path.join(ROOT, "build", "packages-release", arch)
    files = {}

    for facts in index(folder):
        if facts["kind"] == "bundle":
            continue

        if facts["build"] != P.build_name() or facts["version"] != P.version():
            raise SystemExit("release: %s was made by %s, and this is %s"
                             % (facts["name"], facts["build"], P.build_name()))

        into = os.path.join(work, facts["name"])

        with zipfile.ZipFile(os.path.join(folder, facts["name"] + ".zip")) as z:
            z.extractall(into)
            names = z.namelist()

        for name in names:
            files[facts["into"] + "/" + name.split("/", 1)[1]] = os.path.join(into, name)

            if name.endswith("/package.txt") and name.count("/") == 1:
                files[RECEIPTS + "/" + facts["name"]] = os.path.join(into, name)

    empty = os.path.join(work, "nobody")
    os.makedirs(empty)

    for pair in I.pairs(arch, empty) + I.developer(arch):
        here, guest = pair.split(":", 1)
        files.setdefault(guest, here)

    return sorted((here, guest) for guest, here in files.items())


def pack(image, path):
    with open(image, "rb") as f, gzip.open(path, "wb", 6) as z:
        shutil.copyfileobj(f, z, 1 << 20)


def disk(arch, path, stick=None):
    """The release's disk, packed into `path`. With `stick`, the whole USB
    image that carries it goes there too."""
    work = scratch.directory("release-" + arch)
    files = home_files(arch, work)
    size = sum(os.path.getsize(here) for here, _ in files)
    image = os.path.join(work, "home.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(ROOT, "tools", "kfs.lua"), "create", image,
                    str((size >> 20) + SPARE_MB)] + ["%s:%s" % f for f in files],
                   cwd=ROOT, check=True, stdout=subprocess.DEVNULL)

    pack(image, path)

    if stick:
        whole = os.path.join(work, "usb.img")
        subprocess.run([sys.executable, os.path.join(ROOT, "tools", "mkusb_image.py"),
                        os.path.join(ROOT, KERNELS[arch]), whole, "--loader", LOADER,
                        "--home", image, *STICK_WORDS], cwd=ROOT, check=True)
        pack(whole, stick)

    shutil.rmtree(work)
    print("release: %-8s %d files, %d MB" % (arch, len(files), size >> 20), flush=True)


def essentials(arch, path):
    """The Essentials and their signed list, in one file."""
    P.pack_essentials(os.path.join(ROOT, "build", "packages-release", arch), path)
    print("release: %-8s essentials, %d MB" % (arch, os.path.getsize(path) >> 20), flush=True)


def main():
    version = P.version()
    shutil.rmtree(OUT, ignore_errors=True)
    os.makedirs(OUT)
    names = []

    for arch, kernel in KERNELS.items():
        name = "kosmos-%s-%s%s" % (version, arch, os.path.splitext(kernel)[1])
        shutil.copy(os.path.join(ROOT, kernel), os.path.join(OUT, name))
        home = "kosmos-%s-%s.img.gz" % (version, HOMES[arch])
        stick = "kosmos-%s-usb-x86_64.img.gz" % version if arch == "x86_64" else None
        disk(arch, os.path.join(OUT, home), stick and os.path.join(OUT, stick))
        bundle = "kosmos-%s-essentials-%s.zip" % (version, arch)
        essentials(arch, os.path.join(OUT, bundle))
        names += [name, home, bundle] + ([stick] if stick else [])

    for script in SCRIPTS:
        shutil.copy(os.path.join(ROOT, script), OUT)
        names.append(script)

    with open(os.path.join(OUT, "SHA256SUMS"), "w") as sums:
        for name in names:
            with open(os.path.join(OUT, name), "rb") as f:
                sums.write("%s  %s\n" % (hashlib.file_digest(f, "sha256").hexdigest(), name))

    print("release: %d files in %s" % (len(names) + 1, OUT))
    return 0


if __name__ == "__main__":
    sys.exit(main())

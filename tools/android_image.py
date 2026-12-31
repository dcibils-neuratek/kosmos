#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Android's system and vendor images, for a sandbox image to carry
(`docs/android.md` A2).

    python3 tools/android_image.py <folder>                  arm64_only, VANILLA
    python3 tools/android_image.py --arch x86_64 <folder>   x86_64, VANILLA

Waydroid's images are LineageOS 20 - Android 13 - built for its container:
a system image and a vendor image, each published as a zip on SourceForge
and listed in Waydroid's OTA channels at ota.waydro.id, where each build's
`id` is the SHA-256 of its zip (Waydroid's own `images.py` holds a download
to it). Pinned here to one build of each, read from those channels on 11
December 2026:

    system  lineage-20.0-20260927-VANILLA-waydroid_arm64_only-system.zip
            733,009,660 bytes, system.img inside 1,633,239,040
    vendor  lineage-20.0-20261022-MAINLINE-waydroid_arm64_only-vendor.zip
            77,356,908 bytes, vendor.img inside 235,610,112

The `arm64_only` builds carry no 32-bit programs, so they run on a core
without AArch32 - Apple silicon - as well as on one with it. For a PC
(`docs/android.md` A4), the same two builds for x86_64, read from the
channels on 12 December 2026:

    system  lineage-20.0-20260927-VANILLA-waydroid_x86_64-system.zip
            847,449,341 bytes, system.img inside 1,827,717,120
    vendor  lineage-20.0-20261022-MAINLINE-waydroid_x86_64-vendor.zip
            189,818,691 bytes, vendor.img inside 562,388,992

Each zip fetched once into `build/downloads/waydroid` and kept, held to its
sum every time; its image unpacked beside it once, and then hard-linked -
or copied, across drives - into the folder given as `system.img` and
`vendor.img`. That folder is an image's `android/`: the sandbox's session
points Waydroid at it (`tools/alpine.py`, `android_start`), so Android's
two gigabytes are read where they are, through the image's share, and
never copied onto the guest's disk.

VANILLA, without Google's applications: F-Droid first, as Diego decided
(D4). A GApps build is the same tool with another pin.

F-Droid's own APK goes beside them as `fdroid.apk`, which the window
installs the first time Android is up (`docs/androidapp.md` A8 g): F-Droid
2.0.3, version code 2000053, from f-droid.org's repository, its size and
SHA-256 as the repository's index gave them on 13 December 2026.
"""

import hashlib
import os
import shutil
import sys
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOWNLOADS = os.path.join(ROOT, "build", "downloads", "waydroid")
SOURCEFORGE = "https://sourceforge.net/projects/waydroid/files/images/"

# Per architecture: (what it is, its path under SOURCEFORGE, the zip's size
# and SHA-256 - Waydroid's `id` - and the image in it, with its size)
IMAGES = {"aarch64": (
    ("system", "system/lineage/waydroid_arm64_only/lineage-20.0-20260927-VANILLA-waydroid_arm64_only-system.zip",
     733009660, "a7806741ea8ca5be917d0c66b031d97a60abb7a95031ca5b35c40620b6273ccd",
     "system.img", 1633239040),
    ("vendor", "vendor/waydroid_arm64_only/lineage-20.0-20261022-MAINLINE-waydroid_arm64_only-vendor.zip",
     77356908, "b634f6376cd20accfa835a78381e16f076057f8ca9a538a17282f25af04b44cc",
     "vendor.img", 235610112),
), "x86_64": (
    ("system", "system/lineage/waydroid_x86_64/lineage-20.0-20260927-VANILLA-waydroid_x86_64-system.zip",
     847449341, "053552725bf4ae25e2d3f7e6f1947203294aa9d73dc17fe1f3abe646e5d3bd8a",
     "system.img", 1827717120),
    ("vendor", "vendor/waydroid_x86_64/lineage-20.0-20261022-MAINLINE-waydroid_x86_64-vendor.zip",
     189818691, "91663c337013145208b6c533d7e1fa2a915a9864ddc8fc56966f40cd759648ac",
     "vendor.img", 562388992),
)}


# (the file under F_DROID, its size and SHA-256, its name in the folder)
APKS = (
    ("org.fdroid.fdroid_2000053.apk", 12774751,
     "dac55a0d17b1edf7e7286b48cfbd70c7c52fbb32a00af062c68830a437c47959", "fdroid.apk"),
)
F_DROID = "https://f-droid.org/repo/"
APK_DOWNLOADS = os.path.join(ROOT, "build", "downloads", "apk")


def sha256(path):
    h = hashlib.sha256()

    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)

    return h.hexdigest()


def fetched(where, size, sha):
    """The zip, downloaded once and held to Waydroid's sum every time."""
    path = os.path.join(DOWNLOADS, os.path.basename(where))

    if not os.path.exists(path):
        os.makedirs(DOWNLOADS, exist_ok=True)
        print("android_image: fetching %s, %d MB" % (os.path.basename(where), size // 1000000),
              file=sys.stderr, flush=True)
        # SourceForge's `download` answers with a redirect to a mirror,
        # which urllib follows.
        urllib.request.urlretrieve(SOURCEFORGE + where + "/download", path + ".part")
        os.replace(path + ".part", path)

    if os.path.getsize(path) != size or sha256(path) != sha:
        raise SystemExit("android_image: %s is not the file Waydroid published (sha256 %s)"
                         % (path, sha256(path)))

    return path


def unpacked(zip_path, member, size):
    """The image out of its zip, once, beside it."""
    out = zip_path[:-len(".zip")] + "-" + member

    if not os.path.exists(out) or os.path.getsize(out) != size:
        with zipfile.ZipFile(zip_path) as z, z.open(member) as src, open(out + ".part", "wb") as dst:
            shutil.copyfileobj(src, dst, 1 << 20)

        os.replace(out + ".part", out)

    if os.path.getsize(out) != size:
        raise SystemExit("android_image: %s in %s is not %d bytes" % (member, zip_path, size))

    return out


def main(argv):
    arch = "aarch64"

    if len(argv) == 4 and argv[1] == "--arch" and argv[2] in IMAGES:
        arch, argv = argv[2], argv[:1] + argv[3:]

    if len(argv) != 2:
        raise SystemExit(__doc__)

    folder = argv[1]
    os.makedirs(folder, exist_ok=True)

    for what, where, size, sha, member, image_size in IMAGES[arch]:
        to = os.path.join(folder, member)
        note = to + ".from"

        # Already unpacked from this zip, whose sum was checked then: the zip
        # is not needed again.
        if (os.path.exists(to) and os.path.getsize(to) == image_size
                and os.path.exists(note) and open(note).read() == sha):
            continue

        image = unpacked(fetched(where, size, sha), member, image_size)

        if os.path.exists(to):
            os.remove(to)

        try:
            os.link(image, to)
        except OSError:
            shutil.copyfile(image, to)

        with open(note, "w") as f:
            f.write(sha)

        print("android_image: %s, %d bytes, from %s" % (member, image_size, os.path.basename(where)),
              file=sys.stderr)

    for name, size, sha, member in APKS:
        path = os.path.join(APK_DOWNLOADS, name)

        if not os.path.exists(path):
            os.makedirs(APK_DOWNLOADS, exist_ok=True)
            print("android_image: fetching %s, %d MB" % (name, size // 1000000), file=sys.stderr, flush=True)
            urllib.request.urlretrieve(F_DROID + name, path + ".part")
            os.replace(path + ".part", path)

        if os.path.getsize(path) != size or sha256(path) != sha:
            raise SystemExit("android_image: %s is not the file F-Droid published (sha256 %s)"
                             % (path, sha256(path)))

        to = os.path.join(folder, member)

        if os.path.exists(to):
            os.remove(to)
        shutil.copyfile(path, to)

    print(folder)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

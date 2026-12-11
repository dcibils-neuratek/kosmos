#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Android's system and vendor images, for a sandbox image to carry
(`docs/android.md` A2).

    python3 tools/android_image.py <folder>            arm64_only, VANILLA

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
without AArch32 - Apple silicon - as well as on one with it.

Each zip fetched once into `build/downloads/waydroid` and kept, held to its
sum every time; its image unpacked beside it once, and then hard-linked -
or copied, across drives - into the folder given as `system.img` and
`vendor.img`. That folder is an image's `android/`: the sandbox's session
points Waydroid at it (`tools/alpine.py`, `android_start`), so Android's
two gigabytes are read where they are, through the image's share, and
never copied onto the guest's disk.

VANILLA, without Google's applications: F-Droid first, as Diego decided
(D4). A GApps build is the same tool with another pin.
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

IMAGES = (
    # (what it is, its path under SOURCEFORGE, the zip's size and SHA-256 -
    #  Waydroid's `id` - and the image in it, with its size)
    ("system", "system/lineage/waydroid_arm64_only/lineage-20.0-20260927-VANILLA-waydroid_arm64_only-system.zip",
     733009660, "a7806741ea8ca5be917d0c66b031d97a60abb7a95031ca5b35c40620b6273ccd",
     "system.img", 1633239040),
    ("vendor", "vendor/waydroid_arm64_only/lineage-20.0-20261022-MAINLINE-waydroid_arm64_only-vendor.zip",
     77356908, "b634f6376cd20accfa835a78381e16f076057f8ca9a538a17282f25af04b44cc",
     "vendor.img", 235610112),
)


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
    if len(argv) != 2:
        raise SystemExit(__doc__)

    folder = argv[1]
    os.makedirs(folder, exist_ok=True)

    for what, where, size, sha, member, image_size in IMAGES:
        image = unpacked(fetched(where, size, sha), member, image_size)
        to = os.path.join(folder, member)

        if os.path.exists(to):
            os.remove(to)

        try:
            os.link(image, to)
        except OSError:
            shutil.copyfile(image, to)

        print("android_image: %s, %d bytes, from %s" % (member, image_size, os.path.basename(where)),
              file=sys.stderr)

    print(folder)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

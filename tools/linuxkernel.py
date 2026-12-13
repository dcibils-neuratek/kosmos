#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Linux for the Android sandbox, built here (`docs/android.md`, D8).

Alpine's `lts` kernel as Alpine builds it: kernel.org's 6.18, the 6.18.67
patch, Alpine's own patches and its `lts.<arch>.config`, all taken from one
aports commit and held to the sha512 sums in its APKBUILD. The changes are
in `ARCHES`. Alpine leaves `process_vm_readv` out, and ART reads memory
through it in its signal handler, so without it every Java null check in
Android kills the process. On x86-64 the monitor names its virtio devices
on the command line, since a PC's sandbox has no device tree, so the kernel
takes `virtio_mmio.device=` (`docs/android.md`, A4).

The build runs in an Alpine container of the architecture under Docker. It
writes `build/linux/<arch>/` with `Image`, `modloop` (a squashfs holding
`modules/<version>/`, as Alpine's modloop does), `version`, and in
`initmods/` the modules alpine.py puts in the initramfs, with
`modules.builtin`.
`tools/alpine.py --kernel kosmos` boots them.

    python3 tools/linuxkernel.py                  aarch64
    python3 tools/linuxkernel.py --arch x86_64
"""

import hashlib
import os
import subprocess
import sys
import urllib.request

import alpine

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOWNLOADS = os.path.join(ROOT, "build", "downloads", "linux")

APORTS = ("https://gitlab.alpinelinux.org/alpine/aports/-/raw/"
          "1a7a86f11db6fd9f4e7f136ab5af4b2c78e98f2c/main/linux-lts/")
KERNEL_ORG = "https://cdn.kernel.org/pub/linux/kernel/v6.x/"
VERSION = "6.18.67"
LOCALVERSION = "-0-kosmos"

# (file, where it comes from, Alpine's sha512), in the order applied.
SOURCES = (
    ("linux-6.18.tar.xz", KERNEL_ORG + "linux-6.18.tar.xz",
     "88599ffdec96d150c1feb9b261ba93bb0301a9d0e1ad6bef7aeab1f5372cbfc5"
     "7d8b43c7e902bd8f76921d1dbd8189663c142ea869e51d0e2b483b150ee00fe0"),
    ("patch-6.18.67.patch.xz", KERNEL_ORG + "patch-6.18.67.xz",
     "ec7349acf10a223fed1b6b898077728fb0026ec59b9e09effb749d1e2ace8be2"
     "d5ca16440b6dbe4618d5e192b2230b422a4782bb90ea8f6dd2744b39a3f03214"),
    ("0001-powerpc-boot-wrapper-Add-z-notext-flag-for-ppc64le.patch", None,
     "b296717ef0cd63978142b4d47b3bc49faa04daf77e115e702ba611cc254a6e78"
     "2cdab7d5639e724cd5f029cfb6a3dc33c3036f346d681d1fdfe0df723c7e0321"),
    ("0002-x86-Compress-vmlinux-with-zstd-19-instead-of-22.patch", None,
     "055e10e7b3e00bb3621389315d5206a8feb5022a1f0dc51c3aa107facfe83d19"
     "1da05a502a0c62488be7299677a63c1da84f87c42cbf3125788c56db67e810ee"),
    ("0003-kexec-add-kexec_load_disabled-boot-option.patch", None,
     "e1d2d5358f5b8189236108973395f00eafce8db6d5baaf55025b1360f08ab7cf"
     "fc930d3818719f220b98e7e8541cc8a7f056611b6e290f224a102c1addbe34ac"),
    ("0004-objtool-respect-AWK-setting.patch", None,
     "28c83be4c97152001381cd5e3a8acb8552a42d9dac9aaec8f096e3762b794403"
     "5aa5a4363fb4602f9bb427c4f72cfd2f996a0a725f7f9e07ab250317985aff9e"),
    ("0005-powerpc-config-defang-gcc-check-for-stack-protector-.patch", None,
     "5ce79416f8f111c36393718656e3eeb4cb0adccd117dcf661876d1564010e5c5"
     "8b6351cc4116d187d0a9a838bcca0fecc236d81ac71afb940b89ccb14f21e179"),
    ("0001-x86-CPU-AMD-avoid-printing-reset-reasons-on-Xen-domU.patch", None,
     "4e72af8e77a555d2a850837b64a525a51d5d118048584dc3ea0d0e8620bb56bf"
     "56b69a94aa67dac879b841c9ba033e33d94610da0028fde7b6602ad2fe63f02f"),
    ("sophgo-fixes.patch", None,
     "855522b816bbb2b0738251cf24714c2566c7aacad39aaf6adcebd0a256d11f64"
     "ff2762ecdace0ab1bac38db87fd579863f852f799356a368f057c166e4deb03c"),
)

# Each architecture: its configuration, Docker's platform, Linux's name for
# it, the image make builds, and what Kosmos changes in Alpine's
# configuration. An option written =n is turned off. x86-64 drops debug
# info, which takes about 20 GB across its modules.
ARCHES = {
    "aarch64": {
        "config": ("lts.aarch64.config",
                   "2a80c98aeac63bab061b799440a575524d128679d56fa819659952e703d4693c"
                   "0a7f82b79e5d6edf4dd0f7b6c0c5b8465e3a05aa73b99bfcb07d75b466f44a8f"),
        "platform": "linux/arm64", "linux": "arm64", "image": "Image",
        "extra": ("CONFIG_CROSS_MEMORY_ATTACH=y",),
    },
    "x86_64": {
        "config": ("lts.x86_64.config",
                   "85ff8229b3ba540defe93406b472d5d34c158727e6c01dbd964c0bafe413dacb"
                   "d807b0c030beac0addcd19d0575607c391a95b10826ec909d033ef62f0289825"),
        "platform": "linux/amd64", "linux": "x86_64", "image": "bzImage",
        "extra": ("CONFIG_CROSS_MEMORY_ATTACH=y", "CONFIG_VIRTIO_MMIO=y",
                  "CONFIG_VIRTIO_MMIO_CMDLINE_DEVICES=y",
                  "CONFIG_DEBUG_INFO_DWARF5=n", "CONFIG_DEBUG_INFO_NONE=y"),
    },
}

IMAGE = "alpine:3.24"
# Alpine's makedepends for linux-lts, with build-base, the openssl program
# for the signing key, and squashfs-tools for the modloop.
PACKAGES = ("build-base bash sed bc bison flex perl linux-headers openssl openssl-dev mawk "
            "diffutils elfutils elfutils-dev findutils zstd pahole python3 gmp-dev "
            "mpc1-dev mpfr-dev xz tar patch squashfs-tools")

# Run inside the container, with the downloads at /src and the output at /out.
BUILD = r"""
set -e
apk add --no-cache %(packages)s > /dev/null
cd /tmp
tar -xf /src/linux-6.18.tar.xz
cd linux-6.18
xzcat /src/patch-6.18.67.patch.xz | patch -p1 -s
for p in %(patches)s; do patch -p1 -s < /src/$p; done
rm -f localversion*
cp /src/%(config)s .config
for c in %(extra)s; do
    sed -i "/^# ${c%%%%=*} is not set$/d; /^${c%%%%=*}=/d" .config
    case $c in *=n) echo "# ${c%%%%=*} is not set" ;; *) echo "$c" ;; esac >> .config
done
echo "%(localversion)s" > localversion-kosmos
make -s ARCH=%(linux)s olddefconfig
for c in %(extra)s; do
    case $c in *=n) ! grep -q "^${c%%%%=*}=" .config ;; *) grep -qx "$c" .config ;; esac ||
        { echo "linuxkernel: $c did not hold"; exit 1; }
done
make -s ARCH=%(linux)s -j$(nproc) %(image)s modules
rm -rf /tmp/mods
make -s ARCH=%(linux)s INSTALL_MOD_PATH=/tmp/mods INSTALL_MOD_STRIP=1 modules_install
v=$(make -s ARCH=%(linux)s kernelrelease)
rm -f /tmp/mods/lib/modules/$v/build
rm -rf /out/initmods && mkdir -p /out/initmods
cp /tmp/mods/lib/modules/$v/modules.builtin /out/initmods/
for m in %(initmods)s; do
    for f in /tmp/mods/lib/modules/$v/$m /tmp/mods/lib/modules/$v/$m.*; do
        [ -f "$f" ] || continue
        case "$f" in
        *.gz) gzip -dc "$f" ;; *.xz) xz -dc "$f" ;; *.zst) zstd -qdc "$f" ;; *) cat "$f" ;;
        esac > /out/initmods/$(basename $m)
    done
done
mkdir -p /tmp/loop && mv /tmp/mods/lib/modules /tmp/loop/modules
rm -f /out/modloop
mksquashfs /tmp/loop /out/modloop -comp xz -all-root -quiet
cp arch/%(linuxdir)s/boot/%(image)s /out/Image
cp .config /out/config
echo "$v" > /out/version
"""


def fetched(name, url, sha):
    """The file, downloaded once and held to Alpine's sum every time."""
    path = os.path.join(DOWNLOADS, name)

    if not os.path.exists(path):
        os.makedirs(DOWNLOADS, exist_ok=True)
        print("linuxkernel: fetching %s" % name, flush=True)
        urllib.request.urlretrieve(url or APORTS + name, path + ".part")
        os.replace(path + ".part", path)

    h = hashlib.sha512()

    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)

    if h.hexdigest() != sha:
        raise SystemExit("linuxkernel: %s is not the file Alpine's recipe names" % path)

    return path


def main():
    arch = sys.argv[sys.argv.index("--arch") + 1] if "--arch" in sys.argv else "aarch64"

    if arch not in ARCHES:
        raise SystemExit("linuxkernel: --arch is %s" % " or ".join(ARCHES))

    a = ARCHES[arch]
    out = os.path.join(ROOT, "build", "linux", arch)

    for name, url, sha in SOURCES + ((a["config"][0], None, a["config"][1]),):
        fetched(name, url, sha)

    os.makedirs(out, exist_ok=True)
    patches = " ".join(n for n, _, _ in SOURCES if n.endswith(".patch"))
    script = BUILD % {"packages": PACKAGES, "patches": patches,
                      "extra": " ".join(a["extra"]), "localversion": LOCALVERSION,
                      "initmods": " ".join(alpine.MODULES), "config": a["config"][0],
                      "linux": a["linux"], "image": a["image"],
                      "linuxdir": "x86" if arch == "x86_64" else "arm64"}

    print("linuxkernel: building Linux %s%s for %s in %s" % (VERSION, LOCALVERSION, arch, IMAGE),
          flush=True)
    run = subprocess.run(["docker", "run", "--rm", "--platform", a["platform"],
                          "-v", DOWNLOADS + ":/src:ro", "-v", out + ":/out",
                          IMAGE, "sh", "-c", script])

    if run.returncode != 0:
        raise SystemExit("linuxkernel: the build failed")

    with open(os.path.join(out, "version")) as f:
        version = f.read().strip()

    print("linuxkernel: Image %d bytes, modloop %d bytes, Linux %s, in %s"
          % (os.path.getsize(os.path.join(out, "Image")),
             os.path.getsize(os.path.join(out, "modloop")), version, out))


if __name__ == "__main__":
    sys.exit(main())

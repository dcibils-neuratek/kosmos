#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Alpine Linux for a sandbox: its kernel, unwrapped, from a pinned release.

    python3 tools/alpine.py build/sandboxes/alpine                  aarch64
    python3 tools/alpine.py --arch x86_64 build/sandboxes/alpine-x86_64

`docs/virtualization.md` V3 - Diego, 12 October 2026: "the initial goal for
sandboxes is to run a linux distro like alpine". Alpine 3.24.2 for aarch64,
from Alpine's own mirror, each file held to the SHA-256 Alpine publishes
for it (`latest-releases.yaml`) before anything is read out of it:

  * the netboot tarball's `vmlinuz-virt` - Linux 6.18 built for virtual
    machines. It is an EFI "zboot" image: a PE stub around a gzip-compressed
    arm64 `Image`, the header saying where (`zimg` at 4, the payload's offset
    and size at 8). Unwrapped here, so a sandbox loads a plain Image and its
    monitor needs no decompressor;
  * the minirootfs, Alpine's userland - for the initramfs, V3c.

**And for x86-64** (`docs/sandboxes.md` X2, X3; 13 October), the same
release for a PC: its `vmlinuz-virt` is a bzImage, which a sandbox's
monitor boots as it is (`x86dev.c`), so nothing is unwrapped; `/init` is the
same but for its console, the 16550's `ttyS0`; and `virtio_mmio` is built
into that kernel rather than a module. The sums are Alpine's, from its
`latest-releases.yaml` for x86_64, read 13 October.

**And `--kernel lts`** (`docs/android.md` A1, 29 November): the same
release's other kernel, `vmlinuz-lts`, with its own `initramfs-lts` and
`modloop-lts` - all three in the netboot tarball already held to its sum.
It is Alpine's general kernel, and it has binder and binderfs built in,
which Android needs and `virt` leaves out. ARM only: on x86-64 it cannot
be told where its devices are, and says so. `--no-modloop` leaves the
modloop out, for a suite that never mounts it.

**And `--kernel kosmos`** (`docs/android.md` D8, 11 December): `lts` built
here by `tools/linuxkernel.py`, with `process_vm_readv`, which Android's
runtime needs and Alpine leaves out, and on x86-64 the command line's
virtio devices. Its `Image`, modloop and the modules the initramfs carries
come from `build/linux/<arch>`.

    python3 tools/alpine.py --kernel kosmos build/sandboxes/android
    python3 tools/alpine.py --arch x86_64 --kernel kosmos build/sandboxes/android-x86

Fetched into `build/downloads/alpine` once and kept; written to the folder
given as `Image` and `initramfs` - the minirootfs as a newc archive with an
`/init` of ours - which is an image folder as `/Home/Sandboxes/Images/<name>`
holds one - `/Home/Sandboxes/Images/alpine` once installed as a package.
"""

import hashlib
import os
import struct
import subprocess
import sys
import tarfile
import urllib.request
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOWNLOADS = os.path.join(ROOT, "build", "downloads", "alpine")
RELEASES = {
    "aarch64": {
        "netboot": ("alpine-netboot-3.24.2-aarch64.tar.gz",
                    "124087f5df9ac698bb4e942d603eaae96721e451cdc4706c71a5e42ff863b589"),
        "minirootfs": ("alpine-minirootfs-3.24.2-aarch64.tar.gz",
                       "9bf70a7f18ea44094cbb5f70c58f9af129c8214745743db0e68e5502cc2ce773"),
        "console": "ttyAMA0",
    },
    "x86_64": {
        "netboot": ("alpine-netboot-3.24.2-x86_64.tar.gz",
                    "bbdd643360fac384a7933d8bebc7132eb720002e58d1321edcde4a5a3c3b83c6"),
        "minirootfs": ("alpine-minirootfs-3.24.2-x86_64.tar.gz",
                       "c5ca053cfe1d85c5b96dff8b9bc57045f7f184a30ffb6b65776409ca90388677"),
        "console": "ttyS0",
    },
}

ARCH = "aarch64"
# **Which of the release's kernels** (`docs/android.md` A1): `virt`, built for
# virtual machines and what every sandbox has booted, or `lts`, Alpine's
# general kernel, which has what `virt` leaves out for Android - binder and
# binderfs built in, with `binder`, `hwbinder` and `vndbinder` made at mount.
# Both are in the netboot tarball, held to its one sum; each brings its own
# initramfs and modloop, whose modules load only into it.
KERNELS = ("virt", "lts", "kosmos")
KERNEL = "virt"


def mirror():
    return "https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/%s/" % ARCH


def release(what):
    return RELEASES[ARCH][what]


def fetched(name, sha):
    """The file, downloaded once and held to its sum every time."""
    path = os.path.join(DOWNLOADS, name)

    if not os.path.exists(path):
        os.makedirs(DOWNLOADS, exist_ok=True)
        print("alpine: fetching %s" % name, flush=True)
        urllib.request.urlretrieve(mirror() + name, path + ".part")
        os.replace(path + ".part", path)

    h = hashlib.sha256()

    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)

    if h.hexdigest() != sha:
        raise SystemExit("alpine: %s is not the file Alpine published (sha256 %s)"
                         % (path, h.hexdigest()))

    return path


def built_path(*names):
    """Where a file of the kernel built for this architecture is."""
    return os.path.join(ROOT, "build", "linux", ARCH, *names)


def built(name):
    """A file of the kernel `tools/linuxkernel.py` built."""
    path = os.path.join(ROOT, "build", "linux", ARCH, name)

    if not os.path.exists(path):
        raise SystemExit("alpine: no %s - run tools/linuxkernel.py first" % path)

    with open(path, "rb") as f:
        return f.read()


def kernel():
    """The arm64 Image inside the netboot tarball's zboot `vmlinuz-<kernel>`
    - or, for x86-64, the bzImage itself, or the one built here."""
    if KERNEL == "kosmos":
        return built("Image")

    with tarfile.open(fetched(*release("netboot"))) as t:
        zboot = t.extractfile("boot/vmlinuz-%s" % KERNEL).read()

    if ARCH == "x86_64":
        if zboot[0x202:0x206] != b"HdrS" or not (zboot[0x236] & 1):
            raise SystemExit("alpine: vmlinuz-%s is not a bzImage with a 64-bit entry" % KERNEL)

        return zboot

    if zboot[0:2] != b"MZ" or zboot[4:8] != b"zimg" or zboot[24:28] != b"gzip":
        raise SystemExit("alpine: vmlinuz-%s is not a gzip zboot image" % KERNEL)

    offset, size = struct.unpack_from("<II", zboot, 8)
    image = zlib.decompress(zboot[offset:offset + size], 16 + zlib.MAX_WBITS)

    if image[56:60] != b"ARM\x64":
        raise SystemExit("alpine: what vmlinuz-%s holds is not an arm64 Image" % KERNEL)

    return image


# **The first thing Alpine runs**, as PID 1 (`docs/sandboxes.md` S1). It
# mounts what a system needs, names the machine after the sandbox
# (`kosmos.name=` on its command line) and says what it is. Then, given a
# command (`kosmos.run=`, as hexadecimal so its spaces and quotes are not the
# command line's), it runs it, says how it ended on a line beginning with
# `kosmos.end=`'s token - which the monitor reads and keeps off the console -
# and switches the machine off: busybox's `poweroff -f` is PSCI's SYSTEM_OFF.
# Given none, it is a shell on the serial port, with job control, and the
# machine switches itself off when the shell ends - PID 1 ending would be a
# kernel panic.
INIT = b"""#!/bin/sh
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null
arg() { sed -n "s/.*$1=\\([^ ]*\\).*/\\1/p" /proc/cmdline; }
name=$(arg kosmos.name)
hostname "${name:-alpine}"
unhex() { echo "$1" | awk '{ h = "0123456789abcdef"
    for (i = 1; i < length($0); i += 2)
        printf "%c", (index(h, substr($0, i, 1)) - 1) * 16 + index(h, substr($0, i + 1, 1)) - 1 }'; }
# The transport its folders and its network both stand on.
if grep -q "kosmos.share\\|kosmos.net\\|kosmos.disk\\|kosmos.screen" /proc/cmdline && [ -f /kosmos/modules/virtio_mmio.ko ]; then
    insmod /kosmos/modules/virtio_mmio.ko
fi
# Its network, when it was given one: virtio-net, and the monitor's gateway
# at 10.0.3.2 with its name server at 10.0.3.3.
if grep -q kosmos.net /proc/cmdline; then
    insmod /kosmos/modules/failover.ko && insmod /kosmos/modules/net_failover.ko \
        && insmod /kosmos/modules/virtio_net.ko
    ip link set lo up
    ip link set eth0 up && ip addr add 10.0.3.15/24 dev eth0 && ip route add default via 10.0.3.2
    echo "nameserver 10.0.3.3" > /etc/resolv.conf
fi
# Its disk, when it was given one: virtio-blk, /dev/vda (`docs/linux.md` L1).
if grep -q kosmos.disk /proc/cmdline && [ -f /kosmos/modules/virtio_blk.ko ]; then
    insmod /kosmos/modules/virtio_blk.ko
fi
# Its screen, when it was given one: virtio-gpu and the DRM it stands on,
# in `modules.dep`'s order, and a framebuffer at /dev/fb0 (`docs/linux.md` L2).
if grep -q kosmos.screen /proc/cmdline; then
    for m in i2c-core backlight fb syscopyarea sysfillrect sysimgblt fb_sys_fops \
             drm_panel_orientation_quirks drm drm_kms_helper drm_client_lib \
             virtio_dma_buf drm_shmem_helper virtio-gpu virtio_input; do
        [ -f /kosmos/modules/$m.ko ] && insmod /kosmos/modules/$m.ko
    done
fi
# Its folders: share<i>, each a virtio-fs device the monitor serves, at the
# path and in the mode its command line says.
if grep -q kosmos.share /proc/cmdline; then
    insmod /kosmos/modules/fuse.ko && insmod /kosmos/modules/virtiofs.ko
    for i in 0 1 2 3 4 5 6 7; do
        share=$(arg kosmos.share$i)
        [ -n "$share" ] || continue
        at=$(unhex "${share%%:*}")
        mkdir -p "$at"
        mount -t virtiofs "share$i" "$at" -o "${share##*:}" || echo "alpine: share$i would not mount at $at"
    done
fi
# **Linux on Kosmos** (`docs/linux.md` L4). Every module its kernel has,
# from the image's modloop, read through a share - ext4 and evdev among them.
modloop=$(arg kosmos.modloop)
if [ -n "$modloop" ]; then
    insmod /kosmos/modules/squashfs.ko; insmod /kosmos/modules/loop.ko
    mkdir -p /.modloop /lib/modules
    mount -o loop,ro "$(unhex "$modloop")" /.modloop && mount --bind /.modloop/modules /lib/modules \
        || echo "alpine: the modloop would not mount"
fi
# Its disk set up, once: made ext4, Alpine and what it runs installed onto
# it from the repository named, through the sandbox's network.
setup=$(arg kosmos.setup)
if [ -n "$setup" ]; then
    repo=$(unhex "$setup"); wanted=$(unhex "$(arg kosmos.packages)")
    say() { echo "kosmos-setup: $*"; }
    say "preparing the disk"
    modprobe ext4 && apk add -q --no-cache -X "$repo/main" -X "$repo/community" e2fsprogs \
        && mkfs.ext4 -F -q /dev/vda && mkdir -p /mnt && mount -t ext4 /dev/vda /mnt \
        || { say "failed: the disk could not be made"; poweroff -f; }
    mkdir -p /mnt/etc/apk && cp -r /etc/apk/keys /mnt/etc/apk/
    printf '%s/main\\n%s/community\\n' "$repo" "$repo" > /mnt/etc/apk/repositories
    say "installing $wanted"
    apk add --root /mnt --initdb --no-cache --progress-fd 3 $wanted 3>&1 2>/tmp/apk.err \\
        | awk '{ s = $0
                 # "( 5/103) Installing name (version)": the package, and how far.
                 if (match(s, /\\( *[0-9]+\\/[0-9]+\\) Installing [^ ]+/)) {
                   t = substr(s, RSTART + 1, RLENGTH - 1); s = substr(s, 1, RSTART - 1) substr(s, RSTART + RLENGTH)
                   gsub(/^ +/, "", t); split(t, n, /[\\/) ]+/)
                   print "kosmos-setup: package " n[4] " " n[1] " " n[2]; fflush() }
                 # What is left: the progress apk writes, "done/total", the last one.
                 got = ""
                 while (match(s, /[0-9]+\\/[0-9]+/)) { got = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH) }
                 if (got != "") { split(got, d, "/"); p = int(d[1] * 100 / (d[2] > 0 ? d[2] : 1))
                   if (p >= shown + 2) { shown = p; print "kosmos-setup: " p "%"; fflush() } } }'
    # What apk said last, when it failed: the panel shows it, where
    # "did not install" alone sent a person to a log they cannot read.
    [ -x /mnt/sbin/apk ] || { say "failed: Alpine did not install - $(grep -v '^ *$' /tmp/apk.err | tail -n 1)"; poweroff -f; }
    sync; umount /mnt
    say "done"
    poweroff -f
fi
# Its disk as its root: mounted, the modules carried in, and the session
# started there - seatd, udev, and `cage` showing one application.
if [ "$(arg kosmos.root)" = 1 ]; then
    modprobe ext4; modprobe evdev
    mkdir -p /newroot && mount -t ext4 /dev/vda /newroot || { echo "alpine: no root on the disk"; poweroff -f; }
    mkdir -p /newroot/lib/modules /newroot/kosmos && mount --bind /.modloop/modules /newroot/lib/modules
    # Its folders of /Home, carried into its root where they were - Kosmos's
    # Downloads as its own, among them.
    for i in 0 1 2 3 4 5 6 7; do
        share=$(arg kosmos.share$i)
        [ -n "$share" ] || continue
        at=$(unhex "${share%%:*}")
        # The image's own folder stays behind - but for an image carrying
        # Android's system and vendor images (`docs/android.md` A2), which
        # Waydroid reads from it where it is rather than from a copy on
        # the disk.
        [ "$at" = /kosmos/image ] && [ ! -d /kosmos/image/android ] && continue
        mkdir -p "/newroot$at" && mount --move "$at" "/newroot$at"
    done
    cp /kosmos/android.sh /newroot/kosmos/android.sh
    app=$(unhex "$(arg kosmos.app)")
    # The keyboard Kosmos types with, as xkb's layout and variant.
    keys=$(unhex "$(arg kosmos.keys)")
    cat > /newroot/kosmos/session <<SESSION
#!/bin/sh
mount -t proc proc /proc; mount -t sysfs sysfs /sys; mount -t devtmpfs devtmpfs /dev 2>/dev/null
# Shared memory, where wlroots makes the keyboard's keymap to hand to a
# client: without it cage said "Failed to allocate shm file for keymap"
# and fell over at the first key (the M700, 15 October 2026).
mkdir -p /dev/shm && mount -t tmpfs -o mode=1777,nosuid,nodev shm /dev/shm
mkdir -p /dev/pts /run /tmp && mount -t devpts devpts /dev/pts
# Android (docs/android.md A2): on a disk with Waydroid on it, what it
# needs before anything else starts - /run in memory and the cgroups LXC
# mounts into its container - and, once seatd is up, the container itself
# (/kosmos/android.sh). A disk without Waydroid never reads the file.
# (No backquotes here either, for the reason given below.)
if [ -f /kosmos/android.sh ] && command -v waydroid >/dev/null; then
    ANDROID=1; . /kosmos/android.sh; android_prepare
fi
hostname "${name:-linux}"
ip link set lo up
if [ -e /sys/class/net/eth0 ]; then
    ip link set eth0 up && ip addr add 10.0.3.15/24 dev eth0 && ip route add default via 10.0.3.2
    echo "nameserver 10.0.3.3" > /etc/resolv.conf
fi
# Its size following the window's (docs/linux.md L5): the display changed is
# a new preferred mode on its connector, and cage keeps the mode it began
# with - so a loop beside it, with cage's own environment, sets each new
# preferred mode through wlr-randr. A udev rule ran it in an environment of
# udev's, where wlr-randr said nothing and did nothing.
cat > /kosmos/size <<'SIZE'
#!/bin/sh
last=
while sleep 0.5; do
    for c in /sys/class/drm/card0-*; do
        [ "\\$(cat \\$c/status 2>/dev/null)" = connected ] || continue
        mode=\\$(head -n 1 \\$c/modes 2>/dev/null)
        [ -n "\\$mode" ] && [ "\\$mode" != "\\$last" ] || continue
        if [ -n "\\$last" ]; then
            echo "kosmos-session: size \\$mode"
            wlr-randr --output \\${c##*/card0-} --custom-mode \\$mode 2>&1
        fi
        last=\\$mode
    done
done
SIZE
chmod 755 /kosmos/size
# Copy and paste with Kosmos (docs/clipboard.md C10): what Kosmos asks on
# /dev/hvc0, a line each, answered with wl-copy and wl-paste. cage lets a
# program at the clipboard only while it has the keyboard, which both take
# for a moment, so nothing here runs until Kosmos asks.
#   +BASE64   more of the text to copy, whole threes of bytes but the last
#   =         copy it: answered "ok"
#   ?         what is copied here: answered "size BYTES"
#   <N        its Nth piece of 12288 bytes: answered ":BASE64"
cat > /kosmos/clip <<'CLIP'
#!/bin/sh
modprobe virtio_console 2>/dev/null
port=/dev/hvc0
for i in 1 2 3 4 5 6 7 8 9 10; do [ -c \\$port ] && break; sleep 0.5; done
[ -c \\$port ] || exit 0
command -v wl-copy >/dev/null || apk add -q wl-clipboard || exit 0
# Raw once it is open: an hvc line forgets its settings when it is closed.
exec 3<>\\$port
stty raw -echo <&3
cd \\$XDG_RUNTIME_DIR
cat > clip.copy <<'COPY'
base64 -d clip.in | timeout 3 wl-copy -t text/plain 3>&-
rm -f clip.in
echo ok >&3
COPY
cat > clip.paste <<'PASTE'
timeout 3 wl-paste -n -t text 2>/dev/null > clip.out
echo "size \\$(wc -c < clip.out)" >&3
PASTE
cat > clip.piece <<'PIECE'
echo ":\\$(dd if=clip.out bs=12288 skip=\\$1 count=1 2>/dev/null | base64 -w 0)" >&3
PIECE
rm -f clip.in clip.out
echo ready >&3
# awk reads whole lines at a time, where the shell's own read takes a byte.
awk '
/^[+]/ { print substr(\\$0, 2) >> "clip.in" }
/^=/   { close("clip.in"); system("sh clip.copy") }
/^[?]/ { system("sh clip.paste") }
/^</   { system("sh clip.piece " int(substr(\\$0, 2))) }
' <&3
CLIP
chmod 755 /kosmos/clip
udevd --daemon && udevadm trigger && udevadm settle
seatd -g video >/dev/null 2>&1 &
export XKB_DEFAULT_LAYOUT=${keys%%:*} XKB_DEFAULT_VARIANT=${keys#*:} LANG=C.UTF-8
export XDG_RUNTIME_DIR=/run/xdg HOME=/root WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
mkdir -p \\$XDG_RUNTIME_DIR && chmod 700 \\$XDG_RUNTIME_DIR
# Waydroid's session bind-mounts PulseAudio's socket into its container,
# and LXC refuses to start when there is nothing to mount. No sound server
# runs here, so an empty file stands in and Android finds no server.
if [ -n "\\$ANDROID" ]; then
    mkdir -p \\$XDG_RUNTIME_DIR/pulse && : > \\$XDG_RUNTIME_DIR/pulse/native
fi
[ -n "\\$ANDROID" ] && android_start
# The browser is Kosmos's only one here: not asked to be the default.
if command -v glib-compile-schemas >/dev/null && [ -d /usr/share/glib-2.0/schemas ]; then
    printf '[org.gnome.Epiphany]\\nask-for-default=false\\n' > /usr/share/glib-2.0/schemas/90-kosmos.gschema.override
    glib-compile-schemas /usr/share/glib-2.0/schemas
fi
sleep 1
echo "kosmos-session: cage $app" > /dev/@CONSOLE@
/kosmos/size > /dev/@CONSOLE@ 2>&1 &
[ -n "\\$ANDROID" ] || /kosmos/clip > /dev/@CONSOLE@ 2>&1 &
# cage's own account, kept where Kosmos reads it - Linux's Downloads are
# Kosmos's - since the console keeps only its last lines, and the last of
# them is all there is when it falls over (the M700, 15 October 2026: a
# segmentation fault as an address was typed into Epiphany).
# Under the debugger when the disk asks for it - /root/.kosmos-gdb, and
# gdb installed - its backtrace beside cage's account. (No backquotes in
# here: this is written by an unquoted here-document, and a quoted path in
# a comment was run as a command - "/root/.kosmos-gdb: not found".)
# Removed before it is written: a file rewritten in a shared folder keeps
# its old tail past the new end (roadmap: vmmfs truncation).
rm -f /root/Downloads/.kosmos-cage.log
if [ -e /root/.kosmos-gdb ] && command -v gdb >/dev/null; then
    gdb -batch -ex run -ex "bt full" -ex "info registers" --args /usr/bin/cage -d -- $app > /root/Downloads/.kosmos-cage.log 2>&1
else
    cage -d -- $app > /root/Downloads/.kosmos-cage.log 2>&1
fi
ended=\\$?
tail -n 30 /root/Downloads/.kosmos-cage.log > /dev/@CONSOLE@
# Waydroid's and LXC's accounts, and the kernel's last word, which stay in
# the guest otherwise: a container that would not start says why there.
for f in /var/lib/waydroid/waydroid.log /var/lib/waydroid/lxc/waydroid/*.log; do
    [ -f "\\$f" ] || continue
    echo "kosmos-session: \\$f:"
    tail -n 25 "\\$f"
done > /dev/@CONSOLE@ 2>&1
cat /var/lib/waydroid/waydroid.log > /root/Downloads/.kosmos-waydroid-lxc.log 2>/dev/null
echo "kosmos-session: the kernel's last lines:" > /dev/@CONSOLE@
dmesg | tail -n 20 > /dev/@CONSOLE@
echo "kosmos-session: ended, cage said \\$ended" > /dev/@CONSOLE@
poweroff -f
SESSION
    chmod 755 /newroot/kosmos/session
    exec switch_root /newroot /kosmos/session
fi
run=$(arg kosmos.run)
if [ -z "$run" ]; then
    echo "alpine: Alpine Linux $(cat /etc/alpine-release), $(uname -sr), in a Kosmos sandbox"
    echo "alpine: $(grep -c ^processor /proc/cpuinfo) processor, $(awk '/MemTotal/ {print $2}' /proc/meminfo) kB"
    sh -c 'exec setsid -c sh -l <>/dev/@CONSOLE@ >&0 2>&0'
    exec poweroff -f
fi
command=$(unhex "$run")
cd /root
sh -c "$command" <>/dev/@CONSOLE@ >&0 2>&0
code=$?
echo "$(arg kosmos.end) $code"
exec poweroff -f
"""


# **Android in the session** (`docs/android.md` A2, A3): read by the session
# a Linux disk boots into, and only on a disk with Waydroid installed. In
# two halves, because /run must be in memory before seatd puts its socket
# there, and the container must be listening before `cage` starts what
# talks to it - `waydroid session start`, or `waydroid show-full-ui`.
#
#   android_prepare   /run in memory, cgroup2 for LXC
#   android_start     the modules Waydroid's network and root want, the
#                     system bus, `waydroid init` once - from the image's
#                     `android/` folder when it carries system.img and
#                     vendor.img, from Waydroid's own servers when not -
#                     SwiftShader set, the container started, and a watcher
#                     saying on the console when Android has booted.
#
# What it says begins `kosmos-android:`, which the Linux window passes on
# with `--tell`. Waydroid's own accounts are kept beside cage's in Linux's
# Downloads - Kosmos's own - where a test reads them after.
#
# With `.kosmos-android-tell` in those Downloads, the watcher also says the
# display's size, the launcher's icons and where each is (by uiautomator),
# and which activity is in front each time it changes - what a test needs
# to click one and see it open. Without it, nothing is polled after boot.
ANDROID = rb"""# Android, by Waydroid, in a Kosmos sandbox (docs/android.md). Sourced by
# /kosmos/session; written by tools/alpine.py.
android_prepare() {
    mount -t tmpfs -o mode=755,nosuid,nodev run /run
    mkdir -p /sys/fs/cgroup && mount -t cgroup2 cgroup2 /sys/fs/cgroup
}

android_say() { echo "kosmos-android: $*" > /dev/@CONSOLE@; }

# What a suite reads, with `.kosmos-android-tell` in Downloads: the display's
# size, the launcher's icons and where each is, and the input devices.
android_tell() {
    android_say "display $(waydroid shell -- wm size 2>/dev/null | tr -d '\r' | tail -n 1)"
    # The launcher's icons, and where each is: what uiautomator sees on the
    # screen, a line an icon - its bounds and its label.
    # On one processor System UI can be slow enough for Android to ask
    # whether to close it, and that dialog is all uiautomator sees. So Wait
    # is pressed, as a person would, and the screen read again. The first
    # time, Android's reasons and System UI's main thread are said.
    sleep 20
    told=
    for try in 1 2 3 4 5 6; do
        # `waydroid shell` starts without Android's environment, and
        # uiautomator's dump builds a path from EXTERNAL_STORAGE as it loads.
        waydroid shell -- sh -c 'EXTERNAL_STORAGE=/sdcard uiautomator dump /data/local/tmp/kosmos-ui.xml 2>&1; echo "exit $?"' > /tmp/kosmos-ui.say 2>&1
        waydroid shell -- cat /data/local/tmp/kosmos-ui.xml > /tmp/kosmos-ui.xml 2>/dev/null
        wait=$(python3 -c '
import re, sys
m = re.search(r"text=\"Wait\"[^>]*bounds=\"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", open(sys.argv[1]).read())
print("%d %d" % ((int(m[1]) + int(m[3])) // 2, (int(m[2]) + int(m[4])) // 2) if m else "")
' /tmp/kosmos-ui.xml 2>/dev/null)
        if [ -z "$wait" ]; then
            grep -q "<node" /tmp/kosmos-ui.xml 2>/dev/null && break
            android_say "uiautomator, try $try: $(tr -d '\r' < /tmp/kosmos-ui.say | tr '\n' ' ' | tail -c 300)"
            sleep 20
            continue
        fi
        android_say "not responding: Wait pressed at $wait, try $try"
        if [ -z "$told" ]; then
            told=1
            waydroid shell -- logcat -d -b main,system -v brief 2>/dev/null | tr -d '\r' \
                | grep -A 3 "ANR in" | head -n 16 | while read -r l; do android_say "anr: $l"; done
            waydroid shell -- sh -c 'cat $(grep -l "Cmd line: com.android.systemui" /data/anr/anr_* 2>/dev/null | head -n 1)' 2>/dev/null | tr -d '\r' \
                | awk '/^"main"/ { on = 1 } on { print; if (++n == 40) exit }' | while read -r l; do android_say "anr main: $l"; done
        fi
        waydroid shell -- input tap $wait > /dev/null 2>&1
        sleep 20
    done
    python3 -c '
import sys, xml.etree.ElementTree as E
try:
    nodes = E.parse("/tmp/kosmos-ui.xml").iter("node")
except Exception as e:
    print("no icons: %s" % e)
    sys.exit()
n = 0
for x in nodes:
    label = x.get("text") or x.get("content-desc") or ""
    if x.get("clickable") == "true" and label and "launcher" in (x.get("package") or ""):
        print("icon %s %s" % (x.get("bounds"), label))
        n += 1
if n == 0:
    print("no icons: none clickable with a label")
' 2>&1 | while read -r line; do android_say "$line"; done
    [ -s /tmp/kosmos-ui.xml ] || android_say "uiautomator said: $(tail -n 1 /tmp/kosmos-ui.say)"
    # The input devices Linux has: a keyboard, and a touchscreen when the
    # window was started with `--pointer touch`.
    android_say "linux input: $(grep -h '^N: Name' /proc/bus/input/devices | cut -d'"' -f2 | tr '\n' ',')"
}

# Every APK in Downloads not installed before, installed: a dropped one is
# found on the watcher's next pass. Each is remembered by its name and size
# on the disk, so a restart installs none again, and one that failed is not
# tried again until it changes.
android_apks() {
    for apk in "$LOGS"/*.apk; do
        [ -f "$apk" ] || continue
        key="$(basename "$apk") $(wc -c < "$apk" | tr -d ' ')"
        grep -qxF "$key" /var/lib/kosmos-apks 2>/dev/null && continue
        # Android's own installer, handed the bytes on its input: it
        # answers Success only once the package is there, where
        # `waydroid app install` returns before.
        said=$(waydroid shell -- pm install -r -S "$(wc -c < "$apk" | tr -d ' ')" < "$apk" 2>&1 | tr -d '\r' | tail -n 1)
        if [ "$said" = Success ]; then
            android_say "installed $(basename "$apk")"
        else
            android_say "failed: $(basename "$apk") would not install - $said"
        fi
        echo "$key" >> /var/lib/kosmos-apks
    done
}

# **The agent** (`docs/androidapp.md` 2.4): Kosmos's requests, a file each
# in the control folder - `N.req`, one line, `install FILE`, `remove
# PACKAGE` or `open PACKAGE` - answered by `N.ans` beside it, `ok` or
# `failed` and why. `apps/` holds a `PACKAGE.txt` for every application with
# a launcher, its name on the first line, and its icon as `PACKAGE.png`.
android_agent() {
    C=/kosmos/control
    [ -d $C ] || return
    mkdir -p $C/apps
    android_apps
    while sleep 1; do
        for req in $C/*.req; do
            [ -f "$req" ] || continue
            n=${req%.req}
            read -r op arg < "$req"
            rm -f "$req"
            case $op in
            install)
                said=$(waydroid shell -- pm install -r -S "$(wc -c < "$C/$arg" | tr -d ' ')" < "$C/$arg" 2>&1 | tr -d '\r' | tail -n 1)
                rm -f "$C/$arg"
                [ "$said" = Success ] && answer=ok || answer="failed $said"
                android_apps ;;
            remove)
                # As Android's shell user: as root the uninstall finds no
                # calling package and throws.
                said=$(waydroid shell -u 2000 -- pm uninstall "$arg" 2>&1 | tr -d '\r')
                if [ "$(echo "$said" | tail -n 1)" = Success ]; then
                    answer=ok
                else
                    answer="failed $(echo "$said" | grep -v '^Exception occurred' | grep -m1 -E 'Exception|Failure|Error' || echo "$said" | head -n 1)"
                    echo "$said" | head -n 8 | sed 's/^/kosmos-android: agent:   /'
                fi
                android_apps ;;
            open)
                waydroid shell -- sh -c "monkey -p $arg -c android.intent.category.LAUNCHER --pct-syskeys 0 1 > /data/local/tmp/kosmos-open.txt 2>&1; echo status \$? >> /data/local/tmp/kosmos-open.txt"
                said=$(waydroid shell -- cat /data/local/tmp/kosmos-open.txt 2>&1 | tr -d '\r' | tail -n 1)
                [ "$said" = "status 0" ] && answer=ok || answer="failed $said" ;;
            *)
                answer="failed no such request: $op" ;;
            esac
            android_say "agent: $op $arg - $answer"
            echo "$answer" > "$n.tmp" && mv "$n.tmp" "$n.ans"
        done
    done
}

# Every application with a launcher, its name and icon, into the control
# folder's `apps/`, from the desktop file Waydroid's session writes for each
# (`waydroid.PACKAGE.desktop`, its Name and Icon). Said only when it changed.
android_apps() {
    python3 - /root/.local/share/applications /home/*/.local/share/applications <<'PY' 2>&1 | while read -r line; do android_say "$line"; done
import glob, os, shutil, subprocess, sys
control = "/kosmos/control/apps"
os.makedirs(control, exist_ok=True)
apps = {}
for folder in sys.argv[1:]:
    for path in glob.glob(os.path.join(folder, "waydroid.*.desktop")):
        package, entry = os.path.basename(path)[9:-8], {}
        for line in open(path, errors="replace"):
            key, _, value = line.rstrip("\n").partition("=")
            entry.setdefault(key, value)
        if entry.get("Name"):
            apps[package] = entry
had = {os.path.splitext(f)[0] for f in os.listdir(control) if f.endswith(".txt")}
if apps and set(apps) != had:
    # Each one's version and size, and whether it can be removed - Android's
    # own are not - asked of Android in one shell.
    ask = ("third=\" $(pm list packages -3 | tr -d '\\r' | sed s/package:// | tr '\\n' ' ') \"; "
           "for p in %s; do "
           "v=$(dumpsys package $p | grep -m1 versionName= | sed 's/.*versionName=//'); "
           "a=$(pm path $p | head -n 1 | sed s/package://); "
           "s=$(du -sk \"${a%%/*}\" | cut -f1); "
           "case \"$third\" in *\" $p \"*) t=1;; *) t=0;; esac; "
           "echo \"$p|$v|$s|$t\"; done") % " ".join(sorted(apps))
    facts = {}
    said = subprocess.run(["waydroid", "shell", "--", "sh", "-c", ask], capture_output=True,
                          text=True, timeout=120).stdout
    for line in said.replace("\r", "").split("\n"):
        parts = line.split("|")
        if len(parts) == 4 and parts[0] in apps:
            facts[parts[0]] = "\t".join(parts[1:])
    for package, entry in apps.items():
        with open(os.path.join(control, package + ".txt"), "w") as f:
            f.write(entry["Name"] + "\n" + facts.get(package, "\t0\t0") + "\n")
        if os.path.exists(entry.get("Icon", "")):
            shutil.copy(entry["Icon"], os.path.join(control, package + ".png"))
    for f in os.listdir(control):
        if os.path.splitext(f)[0] not in apps:
            os.remove(os.path.join(control, f))
    print("apps: %d, %d with an icon; added %s" % (len(apps),
          sum(os.path.exists(os.path.join(control, p + ".png")) for p in apps),
          " ".join(sorted(set(apps) - had)) or "none"))
PY
}

android_start() {
    LOGS=/root/Downloads
    [ -d "$LOGS" ] || LOGS=/tmp
    began=$(cut -d. -f1 /proc/uptime)
    # Busybox's shell runs its own modprobe, but Waydroid is Python and
    # needs a file on the path: kmod's, or busybox's.
    export PATH=/usr/sbin:/usr/bin:/sbin:/bin
    for t in modprobe lsmod insmod rmmod; do
        [ -e /sbin/$t ] || ln -s "$(command -v kmod || echo /bin/busybox)" /sbin/$t
    done
    # Its network's bridge and NAT, its root's overlay and loop: modules
    # from the modloop, loaded before Waydroid asks rather than on demand.
    for m in loop overlay erofs bridge veth tun nf_tables nft_chain_nat nft_masq nft_compat \
             nf_nat nf_conntrack iptable_nat iptable_filter iptable_mangle xt_MASQUERADE \
             xt_CHECKSUM xt_tcpudp xt_conntrack xt_addrtype; do
        modprobe -q "$m" 2>/dev/null
    done
    mkdir -p /run/dbus /var/lib/dbus
    dbus-uuidgen --ensure
    dbus-daemon --system --fork || android_say "failed: the system bus would not start"
    # Its images: the Android package's, the sandbox image's, or fetched by
    # Waydroid.
    images=
    for at in /kosmos/android /kosmos/image/android; do
        if [ -f $at/system.img ] && [ -f $at/vendor.img ]; then images=$at; break; fi
    done
    if [ -n "$images" ]; then
        mkdir -p /etc/waydroid-extra && ln -sfn $images /etc/waydroid-extra/images
        android_say "images: $images"
    else
        if [ -f /kosmos/image/android/channels.cfg ]; then
            mkdir -p /usr/share/waydroid-extra
            cp /kosmos/image/android/channels.cfg /usr/share/waydroid-extra/channels.cfg
        fi
        android_say "images: from Waydroid's servers"
    fi
    if [ ! -d /var/lib/waydroid/rootfs ] || [ ! -f /var/lib/waydroid/waydroid.cfg ]; then
        android_say "setting Android up"
        if ! waydroid init > "$LOGS/.kosmos-waydroid-init.log" 2>&1; then
            android_say "failed: waydroid init - $(tail -n 1 "$LOGS/.kosmos-waydroid-init.log")"
            return 1
        fi
        # Drawn in software: the screen is virtio-gpu's 2D, and a render
        # node, where there is one, has no 3D behind it (docs/android.md, D3).
        python3 -c '
import configparser
p = "/var/lib/waydroid/waydroid.cfg"
c = configparser.ConfigParser()
c.read(p)
if "properties" not in c:
    c["properties"] = {}
c["properties"]["ro.hardware.gralloc"] = "default"
c["properties"]["ro.hardware.egl"] = "swiftshader"
# One processor and software drawing: the timeouts for starting a service
# or answering input, made five times longer as in the Android emulator,
# so a slow boot is not reported as not responding.
c["properties"]["ro.hw_timeout_multiplier"] = "5"
# Keys of its own, as far as Android knows: no navigation bar, since the
# header of the Kosmos window has Back, Home and Recent Applications.
c["properties"]["qemu.hw.mainkeys"] = "1"
with open(p, "w") as f:
    c.write(f)
'
        waydroid upgrade --offline >> "$LOGS/.kosmos-waydroid-init.log" 2>&1
        android_say "set up in $(( $(cut -d. -f1 /proc/uptime) - began )) s"
    fi
    # LXC's own account and Android's console, which say why a container
    # stopped. Added after init and upgrade, which write this config.
    lxc=/var/lib/waydroid/lxc/waydroid
    grep -q "^lxc.log.file" $lxc/config 2>/dev/null || cat >> $lxc/config <<LXC
lxc.log.file = $lxc/lxc.log
lxc.log.level = 1
lxc.console.logfile = $lxc/console.log
LXC
    # Every line Android's init writes to the kernel's log, without the
    # rate limit that hides the ones before a stop.
    echo on > /proc/sys/kernel/printk_devkmsg 2>/dev/null
    # Android's low-memory killer needs the kernel's memory pressure.
    if [ -e /proc/pressure/memory ]; then android_say "memory pressure: on"; else android_say "memory pressure: off"; fi
    android_say "processor: $(grep -m1 Features /proc/cpuinfo)"
    rm -f "$LOGS/.kosmos-waydroid.log"
    waydroid container start > "$LOGS/.kosmos-waydroid.log" 2>&1 &
    # Listening before anything asks it: `session start` gives up at once
    # on a container service that is not on the bus yet.
    waited=0
    until python3 -c 'import dbus, sys; sys.exit(0 if dbus.SystemBus().name_has_owner("id.waydro.Container") else 1)' 2>/dev/null; do
        sleep 2; waited=$((waited + 2))
        if [ "$waited" -ge 900 ]; then
            android_say "failed: the container service never listened - $(tail -n 1 "$LOGS/.kosmos-waydroid.log")"
            return 1
        fi
    done
    android_say "container service listening after $waited s"
    android_watch &
}

# Android's own word for having booted, asked of it in its container.
android_prop() { waydroid shell -- getprop "$1" 2>/dev/null | tr -d '\r' | tail -n 1; }

android_watch() {
    t=0
    ran=
    until [ "$(android_prop sys.boot_completed)" = 1 ]; do
        sleep 10; t=$((t + 10))
        [ $((t % 60)) = 0 ] && android_say "booting, $t s"
        # Stopped once it has run, or never started in five minutes. Before
        # the session starts it, it is stopped and that is no failure.
        state=$(lxc-info -P /var/lib/waydroid/lxc -n waydroid -sH 2>/dev/null)
        [ "$state" = RUNNING ] && ran=1
        if [ "$state" = STOPPED ] && { [ -n "$ran" ] || [ "$t" -ge 300 ]; }; then
            for f in console.log lxc.log; do
                tail -n 30 /var/lib/waydroid/lxc/waydroid/$f 2>&1 | while read -r l; do android_say "$f: $l"; done
            done
            tail -n 15 /var/lib/waydroid/waydroid.log 2>&1 | while read -r l; do android_say "waydroid: $l"; done
            dmesg | grep -v "binder\|apexd: Bind\|veth\|waydroid0" | tail -n 80 | while read -r l; do android_say "kernel: $l"; done
            android_say "failed: the container stopped after $t s"
            return
        fi
        # While it boots, every five minutes: what crashed, and the last errors.
        if [ $((t % 300)) = 120 ]; then
            waydroid shell -- logcat -d -b crash 2>&1 | tail -n 15 | while read -r l; do android_say "crash: $l"; done
            waydroid shell -- logcat -d '*:E' 2>&1 | tail -n 25 | while read -r l; do android_say "error: $l"; done
        fi
        # The first time system_server dies: its own last lines, every level,
        # which say what it was doing, and the tombstone's head.
        if [ -z "$told" ] && [ $((t % 30)) = 0 ]; then
            pid=$(waydroid shell -- logcat -d -b crash 2>/dev/null | tr -d '\r' \
                  | grep -m1 ">>> system_server <<<" | sed -n 's/.*pid: \([0-9]*\),.*/\1/p')
            if [ -n "$pid" ]; then
                told=1
                waydroid shell -- logcat -d -b main,system,events -v threadtime 2>/dev/null | tr -d '\r' \
                    | awk -v p="$pid" '$3 == p' | tail -n 150 | while read -r l; do android_say "dying: $l"; done
                waydroid shell -- sh -c 'cat /data/tombstones/tombstone_0*' 2>/dev/null | tr -d '\r' \
                    | head -n 60 | while read -r l; do android_say "tombstone: $l"; done
            fi
        fi
        if [ "$t" -ge 7200 ]; then
            android_say "failed: not booted after $t s - $(tail -n 1 /var/lib/waydroid/waydroid.log 2>/dev/null)"
            return
        fi
    done
    android_say "booted, sys.boot_completed=1 after $(( $(cut -d. -f1 /proc/uptime) - began )) s"
    android_say "memfd $(android_prop sys.use_memfd), egl $(android_prop ro.hardware.egl), gralloc $(android_prop ro.hardware.gralloc), timeouts x$(android_prop ro.hw_timeout_multiplier)"
    # What draws: the GLES line SurfaceFlinger reports names the renderer
    # beneath EGL, which is SwiftShader whether EGL is its own or ANGLE's.
    android_say "vulkan $(android_prop ro.hardware.vulkan), $(waydroid shell -- dumpsys SurfaceFlinger 2>/dev/null | tr -d '\r' | grep -m1 '^GLES:')"
    # The container's network, through Waydroid's bridge and NAT, to the
    # sandbox's gateway - Kosmos's.
    if waydroid shell -- ping -c 1 -W 10 10.0.3.2 >/dev/null 2>&1; then
        android_say "network: the gateway answered"
    else
        android_say "network: the gateway did not answer"
    fi
    [ -e "$LOGS/.kosmos-android-tell" ] && android_tell
    android_agent &
    android_apks
    # What is in front, each time it changes, and the package named in
    # `.kosmos-android-open` opened whenever the file appears, as a person
    # would from its icon. The file is removed once it is read.
    front=
    while sleep 10; do
        [ -d /kosmos/control ] && android_apps
        # Android's disk, used and whole, in KB, for Android Settings.
        # Written in place: the share cannot rename over a file, and a
        # reader that finds half a line takes it as no answer yet.
        [ -d /kosmos/control ] && df -k /var/lib/waydroid | awk 'NR==2 { print $3, $2 }' \
            > /kosmos/control/room.txt
        android_apks
        if [ -e "$LOGS/.kosmos-android-open" ]; then
            package=$(cat "$LOGS/.kosmos-android-open")
            rm -f "$LOGS/.kosmos-android-open"
            android_say "open: $package"
            # Monkey's one event opens it, as its icon would. Monkey is a
            # shell script, which `waydroid shell` runs only through `sh`,
            # and it asks for no hardware keys, which Waydroid has none of.
            # Its answer is written in Android and read back.
            waydroid shell -- sh -c "monkey -p $package -c android.intent.category.LAUNCHER --pct-syskeys 0 1 > /data/local/tmp/kosmos-open.txt 2>&1; echo status \$? >> /data/local/tmp/kosmos-open.txt"
            said=$(waydroid shell -- cat /data/local/tmp/kosmos-open.txt 2>&1 | tr -d '\r' | tail -n 1)
            android_say "open: $package - $said"
        fi
        now=$(waydroid shell -- dumpsys activity activities 2>/dev/null | grep -m 1 -E 'topResumedActivity|mResumedActivity' \
              | grep -o '[A-Za-z][A-Za-z0-9_.]*/[A-Za-z0-9_.$]*' | head -n 1)
        if [ -n "$now" ] && [ "$now" != "$front" ]; then
            front=$now
            android_say "front $front"
        fi
    done
}
"""


# **The modules a sandbox's devices need**, from Alpine's own initramfs for
# its `virt` kernel - where `virtio_mmio`, `fuse`, `virtiofs` and
# `virtio_net` are modules rather than built in - and `virtio_blk`, a
# sandbox's disk (`docs/linux.md` L1). Copied whole, and loaded by
# `/init` in their order (`modules.dep`: virtiofs needs fuse, virtio_net
# needs net_failover, which needs failover).
MODULES = ("kernel/drivers/virtio/virtio_mmio.ko", "kernel/fs/fuse/fuse.ko",
           "kernel/fs/fuse/virtiofs.ko", "kernel/net/core/failover.ko",
           "kernel/drivers/net/net_failover.ko", "kernel/drivers/net/virtio_net.ko",
           "kernel/drivers/block/virtio_blk.ko",
           # A screen (`docs/linux.md` L2): virtio-gpu and what it needs.
           "kernel/drivers/i2c/i2c-core.ko", "kernel/drivers/video/backlight/backlight.ko",
           "kernel/drivers/video/fbdev/core/fb.ko",
           "kernel/drivers/video/fbdev/core/syscopyarea.ko",
           "kernel/drivers/video/fbdev/core/sysfillrect.ko",
           "kernel/drivers/video/fbdev/core/sysimgblt.ko",
           "kernel/drivers/video/fbdev/core/fb_sys_fops.ko",
           "kernel/drivers/gpu/drm/drm_panel_orientation_quirks.ko",
           "kernel/drivers/gpu/drm/drm.ko", "kernel/drivers/gpu/drm/drm_kms_helper.ko",
           "kernel/drivers/gpu/drm/clients/drm_client_lib.ko",
           "kernel/drivers/virtio/virtio_dma_buf.ko",
           "kernel/drivers/gpu/drm/drm_shmem_helper.ko",
           "kernel/drivers/gpu/drm/virtio/virtio-gpu.ko",
           # Its keyboard and pointer (L3).
           "kernel/drivers/virtio/virtio_input.ko",
           # And its modloop, every other module (L4).
           "kernel/fs/squashfs/squashfs.ko", "kernel/drivers/block/loop.ko")
# Built in on one architecture and a module on another: taken when there.
# Beyond these, a module the kernel has built in is left out by name - its
# own `modules.builtin` says which - so `lts`, with the framebuffer, DRM on
# x86-64 and `i2c-core` in the kernel, takes the same list as `virt`.
OPTIONAL = ("backlight.ko",)
RELEASE = "6.18.52-0"



def checked(name, script):
    """`script`, once the shell has read it without running it: a quote
    left open stops the build here rather than the guest at boot."""
    said = subprocess.run(["sh", "-n"], input=script, capture_output=True)

    if said.returncode != 0:
        raise SystemExit("alpine: %s does not parse: %s" % (name, said.stderr.decode().strip()))

    return script

def kernel_version():
    if KERNEL == "kosmos":
        return built("version").decode().strip()

    return "%s-%s" % (RELEASE, KERNEL)


def modules():
    """{name: bytes} of `MODULES`, out of the netboot's `initramfs-<kernel>`
    - a gzip of a newc archive."""
    import gzip

    if KERNEL == "kosmos":
        builtin = set(built("initmods/modules.builtin").decode().split())
        found = {}

        for m in MODULES:
            name = m.rsplit("/", 1)[1]

            if os.path.exists(built_path("initmods", name)):
                found[name] = built("initmods/" + name)
            elif name not in OPTIONAL and m not in builtin:
                raise SystemExit("alpine: the kernel built here has no %s" % name)

        return found

    with tarfile.open(fetched(*release("netboot"))) as t:
        archive = gzip.decompress(t.extractfile("boot/initramfs-%s" % KERNEL).read())

    found, entries, i = {}, {}, 0
    top = "usr/lib/modules/%s/" % kernel_version()
    wanted = {top + m: m.rsplit("/", 1)[1] for m in MODULES}

    while archive[i:i + 6] == b"070701":
        namesize = int(archive[i + 94:i + 102], 16)
        filesize = int(archive[i + 54:i + 62], 16)
        name = archive[i + 110:i + 110 + namesize - 1].decode()
        j = i + 110 + namesize
        j += (-j) % 4

        if name in wanted or name == top + "modules.builtin":
            entries[name] = archive[j:j + filesize]

        if name == "TRAILER!!!":
            break

        i = j + filesize
        i += (-i) % 4

    builtin = set(entries.get(top + "modules.builtin", b"").decode().split())

    for path, module in wanted.items():
        if path in entries:
            found[module] = entries[path]

    missing = [m for path, m in wanted.items()
               if m not in found and m not in OPTIONAL and path[len(top):] not in builtin]

    if missing:
        raise SystemExit("alpine: initramfs-%s has no %s" % (KERNEL, ", ".join(missing)))

    return found


def newc(name, mode, data=b"", ino=0, nlink=1, mtime=0, rdev=(0, 0)):
    """One entry of a `newc` cpio archive - the format an initramfs is
    (`Documentation/driver-api/early-userspace/buffer-format.rst`): a header
    of hexadecimal fields, the name, the data, each padded to four bytes."""
    name_b = name.encode() + b"\0"
    head = b"070701" + b"".join(b"%08X" % v for v in (
        ino, mode, 0, 0, nlink, mtime, len(data), 0, 0, rdev[0], rdev[1], len(name_b), 0))
    out = head + name_b
    out += b"\0" * (-len(out) % 4)
    out += data
    out += b"\0" * (-len(out) % 4)
    return out


def initramfs():
    """Alpine's minirootfs, as an uncompressed newc archive with an `/init`.

    Hard links are written as copies of what they link to, and anything
    that is neither a file, a folder nor a symbolic link is left out - the
    minirootfs has none, and `/dev` is devtmpfs's."""
    parts, ino, files = [], 1, {}

    with tarfile.open(fetched(*release("minirootfs"))) as t:
        for m in t.getmembers():
            name = m.name.lstrip("./")

            if not name or name == "init":
                continue

            perm = m.mode & 0o7777

            if m.isdir():
                parts.append(newc(name, 0o040000 | perm, ino=ino, nlink=2, mtime=int(m.mtime)))
            elif m.isreg():
                data = t.extractfile(m).read()
                files[name] = (data, perm)
                parts.append(newc(name, 0o100000 | perm, data, ino=ino, mtime=int(m.mtime)))
            elif m.issym():
                parts.append(newc(name, 0o120000 | 0o777, m.linkname.encode(), ino=ino,
                                  mtime=int(m.mtime)))
            elif m.islnk() and m.linkname.lstrip("./") in files:
                data, p = files[m.linkname.lstrip("./")]
                parts.append(newc(name, 0o100000 | p, data, ino=ino, mtime=int(m.mtime)))
            else:
                continue

            ino += 1

    console = release("console").encode()
    parts.append(newc("init", 0o100755, checked("init", INIT.replace(b"@CONSOLE@", console)),
                      ino=ino))

    # In a folder of their own: Alpine's `/lib` is a link to `usr/lib`,
    # which the kernel's unpacker does not follow - archived under it, they
    # were not there.
    parts.append(newc("kosmos", 0o040755, ino=ino + 8, nlink=2))
    parts.append(newc("kosmos/modules", 0o040755, ino=ino + 9, nlink=2))
    # What the session runs for Android, on a disk with Waydroid (A2).
    parts.append(newc("kosmos/android.sh", 0o100755,
                      checked("android.sh", ANDROID.replace(b"@CONSOLE@", console)),
                      ino=ino + 3))

    for k, (module, data) in enumerate(sorted(modules().items())):
        parts.append(newc("kosmos/modules/" + module, 0o100644, data, ino=ino + 10 + k))

    # **`/dev/console`, which the archive must carry itself**: the kernel
    # opens it for PID 1 before anything has mounted devtmpfs, and without
    # it `/init` starts with no output at all - "unable to open an initial
    # console", then silence. Character device 5, 1.
    parts.append(newc("dev/console", 0o020600, ino=ino + 2, rdev=(5, 1)))

    parts.append(newc("TRAILER!!!", 0))
    return b"".join(parts)


def config():
    """The chosen kernel's own configuration, from the same tarball."""
    if KERNEL == "kosmos":
        return built("config").decode()

    with tarfile.open(fetched(*release("netboot"))) as t:
        return t.extractfile("boot/config-%s" % kernel_version()).read().decode()


def main():
    global ARCH, KERNEL

    args = sys.argv[1:]

    for flag in ("--arch", "--kernel"):
        if flag in args:
            at = args.index(flag)
            value = args[at + 1] if at + 1 < len(args) else ""
            del args[at:at + 2]

            if flag == "--arch":
                ARCH = value
            else:
                KERNEL = value

    if ARCH not in RELEASES:
        raise SystemExit("alpine: --arch is aarch64 or x86_64")

    if KERNEL not in KERNELS:
        raise SystemExit("alpine: --kernel is %s" % " or ".join(KERNELS))

    # **What the monitor can tell this kernel.** On ARM the devices are in
    # the device tree; on x86-64 there is none, and no ACPI either, so they
    # are named on the command line (`vmm_x86.c`, `virtio_mmio.device=`) -
    # which a kernel built without `VIRTIO_MMIO_CMDLINE_DEVICES` ignores.
    # Alpine's `lts` for x86-64 is such a kernel: it would boot and find no
    # disk, no network and no screen (`docs/android.md`, A4).
    if ARCH == "x86_64" and "CONFIG_VIRTIO_MMIO_CMDLINE_DEVICES=y" not in config():
        raise SystemExit("alpine: Alpine's %s kernel for x86_64 cannot be told where its "
                         "virtio devices are - it has no VIRTIO_MMIO_CMDLINE_DEVICES, and a "
                         "sandbox on a PC has no device tree or ACPI (docs/android.md, A4)"
                         % KERNEL)

    named = [a for a in args if not a.startswith("--")]
    out = named[0] if named else os.path.join(ROOT, "build", "sandboxes", "alpine")
    os.makedirs(out, exist_ok=True)
    image = kernel()

    with open(os.path.join(out, "Image"), "wb") as f:
        f.write(image)

    archive = initramfs()

    with open(os.path.join(out, "initramfs"), "wb") as f:
        f.write(archive)

    # Every module its kernel has (`docs/linux.md` L4), for a sandbox that
    # mounts it - Linux on Kosmos, whose disk wants ext4 and its input evdev.
    # Left out with `--no-modloop`, for a suite that boots only the
    # initramfs: `lts`'s is 264 MB.
    modloop = b""

    if "--no-modloop" not in args:
        if KERNEL == "kosmos":
            modloop = built("modloop")
        else:
            with tarfile.open(fetched(*release("netboot"))) as t:
                modloop = t.extractfile("boot/modloop-%s" % KERNEL).read()

        with open(os.path.join(out, "modloop"), "wb") as f:
            f.write(modloop)

    print("alpine: Image, %d bytes, initramfs, %d bytes, and modloop, %d bytes - "
          "Alpine 3.24.2's %s kernel (%s) for %s, in %s"
          % (len(image), len(archive), len(modloop), KERNEL, kernel_version(), ARCH, out))


if __name__ == "__main__":
    main()

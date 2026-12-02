#!/bin/sh
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# Kosmos for AArch64, under QEMU on a Mac with Apple silicon - on the Mac's
# own cores, through Apple's Hypervisor.framework (`-accel hvf`).
#
#   sh run-kosmos-arm.sh                 the newest kernel and disk beside it
#   sh run-kosmos-arm.sh -r 2560x1440    at another screen size
#   sh run-kosmos-arm.sh -m 8G           with more memory (4G by default)
#   sh run-kosmos-arm.sh -nosound        without a sound card
#   sh run-kosmos-arm.sh -serial         serial only, no window
#   sh run-kosmos-arm.sh -shell          the prompt, without starting the desktop
#   sh run-kosmos-arm.sh -emulate        QEMU's emulator, for a Mac with an Intel processor
#
# Beside it: `kosmos-<version>-aarch64.elf`, the kernel and the system, and
# `kosmos-<version>-home-aarch64.img`, the disk that is `/Home`, with nothing
# of anybody's own on it. The first boot asks for a password for this
# machine; the disk keeps what you do between runs. JetSki is built for
# x86-64 only, so it is on the x86-64 release's disk and not on this one.
#
# It needs `qemu-system-aarch64` (`brew install qemu`). `hvf` runs the guest
# on the Mac's processor, so it has to be told `-cpu host` and a GICv3,
# which is all it can give a guest (`testing.md` 18.1114 is how this came
# to boot). Quit with the window's close button, or Ctrl-A x at the serial
# console.
#
# The sound card has one stream, for output: QEMU's default opens an input
# stream as well, and macOS refuses that to a program without permission to
# use the microphone.
#
# No Telnet: a release never opens port 23 (Diego, 29 November 2026).

set -eu

here=$(dirname "$0")
size=""
memory="4G"
sound="yes"
serial="no"
boot="wm"
accel="-accel hvf -cpu host"

while [ $# -gt 0 ]; do
    case "$1" in
        -r) [ $# -ge 2 ] || { echo "-r wants a size, such as -r 1920x1080" >&2; exit 2; }
            size="$2"; shift ;;
        -m) [ $# -ge 2 ] || { echo "-m wants an amount, such as -m 8G" >&2; exit 2; }
            memory="$2"; shift ;;
        -nosound) sound="no" ;;
        -serial)  serial="yes"; boot="" ;;
        -shell)   boot="" ;;
        -emulate) accel="-cpu cortex-a72" ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

if [ -n "$size" ]; then
    case "$size" in
        [0-9]*x[0-9]*) ;;
        *) echo "-r wants a size, such as -r 1920x1080: not $size" >&2; exit 2 ;;
    esac
fi

newest() {
    ls "$here"/kosmos-*-"$1" 2>/dev/null | sort -V | tail -1
}

kernel=$(newest aarch64.elf)
home=$(newest home-aarch64.img)

[ -n "$kernel" ] || { echo "no kosmos-<version>-aarch64.elf beside this script" >&2; exit 1; }
[ -n "$home" ] || { echo "no kosmos-<version>-home-aarch64.img beside this script (gunzip it first)" >&2; exit 1; }

if ! command -v qemu-system-aarch64 >/dev/null 2>&1; then
    echo "qemu-system-aarch64 is not on PATH: brew install qemu" >&2
    exit 1
fi

echo "kernel: $(basename "$kernel")"
echo "home:   $(basename "$home")"

# shellcheck disable=SC2086  # $accel is two or four words on purpose
set -- -M virt,gic-version=3 $accel -m "$memory" -smp 4 -no-reboot \
       -global virtio-mmio.force-legacy=false \
       -device virtio-keyboard-device -device virtio-tablet-device -device virtio-rng-device \
       -netdev user,id=n0 -device virtio-net-device,netdev=n0 \
       -drive "file=$home,format=raw,if=none,id=d0" -device virtio-blk-device,drive=d0

if [ "$serial" = "yes" ]; then
    set -- "$@" -nographic
else
    set -- "$@" -device ramfb -display cocoa -serial mon:stdio
fi

if [ "$sound" = "yes" ] && [ "$serial" = "no" ]; then
    set -- "$@" -audiodev coreaudio,id=a0 -device virtio-sound-device,audiodev=a0,streams=1
fi

# The desktop, started as typing `wm` at the prompt starts it.
if [ -n "$boot" ]; then
    set -- "$@" -fw_cfg "name=opt/kosmos/boot,string=$boot"
fi

if [ -n "$size" ]; then
    set -- "$@" -fw_cfg "name=opt/kosmos/fb,string=$size"
fi

# A release: Sandboxes, Linux and Automations left out of the menus
# (`docs/release1.md`, question 14).
set -- "$@" -fw_cfg "name=opt/kosmos/release,string=1"

exec qemu-system-aarch64 "$@" -kernel "$kernel"

#!/bin/sh
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# Kosmos for x86-64, under QEMU on a Mac or on Linux.
#
#   sh run-kosmos-x86.sh                 the newest kernel and disk beside it
#   sh run-kosmos-x86.sh -r 2560x1440    at another screen size
#   sh run-kosmos-x86.sh -m 8G           with more memory (4G by default)
#   sh run-kosmos-x86.sh -nosound        without a sound card
#   sh run-kosmos-x86.sh -serial         serial only, no window
#   sh run-kosmos-x86.sh -shell          the prompt, without starting the desktop
#   sh run-kosmos-x86.sh -emulate        QEMU's emulator, whatever the machine has
#
# Beside it: `kosmos-<version>-x86_64.bin`, the kernel and the system, and
# `kosmos-<version>-home.img`, the disk that is `/Home` - JetSki, Music and
# Video installed on it, and nothing of anybody's own. The first boot asks
# for a password for this machine; the disk keeps what you do between runs.
#
# It needs `qemu-system-x86_64`. On a computer with an Intel or AMD processor
# it runs on that processor, through KVM on Linux and Apple's hypervisor on a
# Mac, and under QEMU's emulator where neither is there. An Apple-silicon Mac
# always emulates. Quit with the window's close button, or Ctrl-A x at the
# serial console.
#
# No Telnet: a release never opens port 23 (Diego, 29 November 2026).

set -eu

here=$(dirname "$0")
size=""
memory="4G"
sound="yes"
serial="no"
boot="wm"
emulate="no"

while [ $# -gt 0 ]; do
    case "$1" in
        -r) [ $# -ge 2 ] || { echo "-r wants a size, such as -r 1920x1080" >&2; exit 2; }
            size="$2"; shift ;;
        -m) [ $# -ge 2 ] || { echo "-m wants an amount, such as -m 8G" >&2; exit 2; }
            memory="$2"; shift ;;
        -nosound) sound="no" ;;
        -serial)  serial="yes"; boot="" ;;
        -shell)   boot="" ;;
        -emulate) emulate="yes" ;;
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

kernel=$(newest x86_64.bin)
home=$(newest home.img)

[ -n "$kernel" ] || { echo "no kosmos-<version>-x86_64.bin beside this script" >&2; exit 1; }
[ -n "$home" ] || { echo "no kosmos-<version>-home.img beside this script (gunzip it first)" >&2; exit 1; }

if ! command -v qemu-system-x86_64 >/dev/null 2>&1; then
    echo "qemu-system-x86_64 is not on PATH. On a Mac: brew install qemu." >&2
    echo "On Linux, install qemu-system-x86 with your package manager." >&2
    exit 1
fi

# The accelerator this computer has, its window, and its sound.
accel=""
display="gtk"
audio="none"

case "$(uname -s)" in
Darwin)
    display="cocoa"
    audio="coreaudio"
    [ "$(uname -m)" = "x86_64" ] && accel="hvf"
    ;;
Linux)
    kvm="${KOSMOS_KVM:-/dev/kvm}"
    run="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    drivers=$(qemu-system-x86_64 -audiodev help 2>/dev/null || true)

    if [ "$(uname -m)" = "x86_64" ]; then
        if [ -r "$kvm" ] && [ -w "$kvm" ]; then
            accel="kvm"
        elif [ -e "$kvm" ]; then
            echo "KVM is here and you may not use it, so this will be slow." >&2
            echo "To fix it: sudo usermod -aG kvm $(id -un), then log in again." >&2
        else
            echo "No KVM here, so this will be slow. It may be off in the firmware." >&2
        fi
    fi

    # The sound server that is running, if this QEMU can use it.
    if [ -e "$run/pipewire-0" ] && echo "$drivers" | grep -qx pipewire; then
        audio="pipewire"
    elif [ -e "$run/pulse/native" ] && echo "$drivers" | grep -qx pa; then
        audio="pa"
    fi
    ;;
esac

[ "$emulate" = "no" ] || accel=""

echo "kernel: $(basename "$kernel")"
echo "home:   $(basename "$home")"

set -- -M q35 -m "$memory" -smp 4 -no-reboot -vga none \
       -device virtio-tablet-pci -device virtio-rng-pci \
       -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
       -drive "file=$home,format=raw,if=none,id=d0" -device nvme,drive=d0,serial=kosmos

# QEMU tries them in order. The processor stays its default one, which is the
# one Kosmos is tested on.
[ -z "$accel" ] || set -- "$@" -accel "$accel" -accel tcg

if [ "$serial" = "yes" ]; then
    set -- "$@" -nographic
else
    set -- "$@" -device ramfb -display "$display" -serial mon:stdio
fi

if [ "$sound" = "yes" ] && [ "$serial" = "no" ]; then
    set -- "$@" -device ich9-intel-hda -device hda-output,audiodev=a0 -audiodev "$audio,id=a0"
fi

# The desktop, started as typing `wm` at the prompt starts it.
if [ -n "$boot" ]; then
    set -- "$@" -fw_cfg "name=opt/kosmos/boot,string=$boot"
fi

if [ -n "$size" ]; then
    set -- "$@" -fw_cfg "name=opt/kosmos/fb,string=$size"
fi

# A release leaves Sandboxes out of the menus (`docs/release1.md`, question 14).
set -- "$@" -fw_cfg "name=opt/kosmos/release,string=1"

exec qemu-system-x86_64 "$@" -kernel "$kernel"

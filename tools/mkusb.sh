#!/bin/bash
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
#  Writes the bootable Kosmos image to a USB stick.
#
#  **This erases the drive it is given, and that is the whole reason this
#  file exists rather than a line of `dd` in a document.** A `dd` command
#  copied out of a README is one keystroke from the disk the machine boots
#  from, and it gives no warning at all: it succeeds, and the mistake is
#  discovered at the next restart. So nothing here is positional, nothing is
#  guessed, and the only drives offered are ones this computer says are
#  external and physical.
#
#  Three refusals, in order of how much they matter:
#
#    - internal drives are never listed and are rejected again by name if
#      one is typed anyway, because the list and the answer are two separate
#      moments and the drive set can change between them;
#    - the drive that holds the running system is rejected by a third route,
#      in case a machine ever reports its own boot disk as external;
#    - and a drive that was not on the list this run is refused outright.
#
#  **Choosing the identifier is the confirmation, and it used to not be.**
#  There was a fourth step: the drive's *name*, typed out, on the grounds
#  that a `y/n` is answered by reflex while a name has to be read first.
#  That is still true and it was removed anyway, deliberately, because this
#  script is run several times an hour while a machine is being brought up
#  and the friction was buying nothing the checks above do not already buy.
#
#  What that costs is worth writing down rather than discovering: the three
#  refusals protect the *catastrophic* mistake - the disk this Mac boots
#  from - and they do nothing about the merely expensive one. With two
#  external drives plugged in, `disk4` where you meant `disk5` now erases
#  the other one with no second chance. The summary below is printed before
#  anything happens, and `sudo` asks for a password after it, which is the
#  last moment to read it.
#
#  `--keep-home` after the image erases nothing: a stick that already holds
#  Kosmos gets the image's start-up partition and keeps its own /Home
#  (`stickupdate.py`), and one laid out otherwise is refused. The apps that
#  go with it are in a file beside the image, and go on the stick too.
#
#  macOS only. It is what this project is developed on, and `diskutil` is
#  what makes the checks above possible - Linux wants `lsblk` and different
#  answers, and half a port would be more dangerous than none.

set -euo pipefail

IMG="${1:-}"
KEEP="${2:-}"

die() { printf '%s\n' "$*" >&2; exit 1; }

#  Named every time, because there is more than one to choose from: the stable
#  build and the development one (`CLAUDE.md`, *How to work here*).
[ -n "$IMG" ] || die "mkusb: name the image to write - build/x86_64/kosmos-usb-<version>-stable.img or -development.img."

[ -z "$KEEP" ] || [ "$KEEP" = "--keep-home" ] || die "mkusb: $KEEP is not known; --keep-home is the one option."

[ "$(uname)" = "Darwin" ] || die "mkusb: macOS only - see the comment at the top of this file."

[ -f "$IMG" ] || die "mkusb: no $IMG. Run \`make x86-usb-image\` first."

command -v diskutil >/dev/null 2>&1 || die "mkusb: no diskutil."

#  Asked for before anything is written: the stick is read back with it, and
#  finding it missing after `dd` would leave a written stick and no verdict.
#  A path rather than a name, because `sudo` looks names up in its own PATH.
PYTHON="$(command -v python3)" || die "mkusb: no python3, which reads the stick back after writing it."

#
#  What this computer says is external and physical, with the size and name
#  a person would recognise the drive by.
#
list_drives() {
    diskutil list -plist external physical 2>/dev/null | python3 -c '
import plistlib, subprocess, sys

top = plistlib.loads(sys.stdin.buffer.read())

for name in top.get("WholeDisks", []):
    raw = subprocess.run(["diskutil", "info", "-plist", name],
                         capture_output=True).stdout
    info = plistlib.loads(raw)

    # Belt and braces: `diskutil list external` should never return an
    # internal disk, and this asks each one again anyway.
    if info.get("Internal", True):
        continue

    size = info.get("TotalSize", 0)
    label = info.get("MediaName", "unknown")
    print("%s\t%.1f GB\t%s" % (name, size / 1e9, label))
'
}

DRIVES="$(list_drives)"

[ -n "$DRIVES" ] || die "mkusb: no external drives. Plug the stick in."

printf '\nExternal drives:\n\n'
printf '%s\n' "$DRIVES" | while IFS=$'\t' read -r id size label; do
    printf '  %-10s %-10s %s\n' "$id" "$size" "$label"
done

printf '\nWhich drive? (type its identifier, e.g. disk4, or Enter to stop): '
read -r CHOSEN

[ -n "$CHOSEN" ] || die "mkusb: nothing chosen; nothing written."

CHOSEN="${CHOSEN#/dev/}"
CHOSEN="${CHOSEN#r}"

#
#  Asked again rather than trusted from the list above. The two are separate
#  moments and a drive can be unplugged between them; and a name typed by
#  hand has never been checked at all.
#
printf '%s\n' "$DRIVES" | grep -q "^${CHOSEN}	" \
    || die "mkusb: $CHOSEN is not one of the external drives listed. Nothing written."

diskutil info -plist "$CHOSEN" >/dev/null 2>&1 \
    || die "mkusb: $CHOSEN is not a disk this computer knows about."

INTERNAL="$(diskutil info -plist "$CHOSEN" | python3 -c '
import plistlib, sys
print(plistlib.loads(sys.stdin.buffer.read()).get("Internal", True))')"

[ "$INTERNAL" = "False" ] || die "mkusb: $CHOSEN is an internal drive. Refusing."

#
#  And the drive the running system is on, by a third route. Nothing should
#  ever get this far; a disk that does is a disk worth refusing loudly.
#
BOOT="$(diskutil info -plist / | python3 -c '
import plistlib, sys
d = plistlib.loads(sys.stdin.buffer.read())
print(d.get("ParentWholeDisk", d.get("DeviceIdentifier", "")))')"

[ "$CHOSEN" != "$BOOT" ] || die "mkusb: $CHOSEN is the drive this Mac is running from. Refusing."

LABEL="$(printf '%s\n' "$DRIVES" | grep "^${CHOSEN}	" | cut -f3-)"
SIZE="$(printf '%s\n' "$DRIVES" | grep "^${CHOSEN}	" | cut -f2)"

if [ -n "$KEEP" ]; then
    printf '\n'
    printf '  Updating        /dev/%s\n' "$CHOSEN"
    printf '  Which is        %s, %s\n' "$LABEL" "$SIZE"
    printf '  With            %s\n' "$IMG"
    printf '  Its /Home keeps your files.\n\n'

    diskutil unmountDisk "/dev/$CHOSEN"
    printf 'Writing and reading back (this needs your password)...\n'

    #  A build's file, then a release's.
    APPS="${IMG%.img}.essentials.zip"
    [ -f "$APPS" ] || APPS="${IMG/-usb-x86_64.img/-essentials-x86_64.zip}"

    if [ -f "$APPS" ] && [ "$APPS" != "$IMG" ]; then
        set -- "$APPS" "/dev/${CHOSEN}s2"
    else
        printf 'No apps are beside this image. Kosmos offers them when it starts.\n'
        set --
    fi

    if sudo "$PYTHON" "$(dirname "$0")/stickupdate.py" "$IMG" "/dev/r$CHOSEN" "$@"; then
        diskutil eject "/dev/$CHOSEN"
        printf '\nDone.\n'
        exit 0
    fi

    diskutil eject "/dev/$CHOSEN" || true
    die "mkusb: the stick was not updated; the line above says why."
fi

printf '\n'
printf '  About to ERASE  /dev/%s\n' "$CHOSEN"
printf '  Which is        %s, %s\n' "$LABEL" "$SIZE"
printf '  Writing         %s (%s)\n' "$IMG" "$(du -h "$IMG" | cut -f1)"
printf '\n'
printf '  Everything on that drive will be gone.\n'

printf '\nUnmounting...\n'
diskutil unmountDisk "/dev/$CHOSEN"

#
#  `rdisk` rather than `disk`: the raw device skips the buffer cache and is
#  many times faster for a linear write of a whole image. `bs=4m` is macOS
#  spelling. Ctrl-T while it runs prints how far it has got, which is what
#  this `dd` has instead of a progress bar.
#
printf 'Writing (this needs your password, and Ctrl-T shows progress)...\n'
sudo dd if="$IMG" of="/dev/r$CHOSEN" bs=4m

sync

#
#  **And read back, because nothing had ever checked that a stick holds what
#  was written to it.** The loader fingerprints what it reads, which says
#  nothing about whether those are the build's bytes, and a stick that gives
#  back bytes nobody wrote stops a ThinkPad boot after the loader's last line
#  with nothing on the screen to say why (`docs/boot.md`). So every sector is
#  read again here, while the stick is still on this Mac, and
#  `stickcheck.py` names the file and the kernel page of any that differ.
#
#  **The checker reads the stick itself, as root, and its exit code is the
#  verdict.** The first version piped `sudo dd` into it. `dd` reads in 4 MB
#  blocks, so it read past the end of the image; the checker stopped once it
#  had compared the image and exited; and `dd` died of SIGPIPE, 141, which
#  `pipefail` made the status of the whole pipeline. The first real stick it
#  checked printed "the stick holds the image, every one of its 475203
#  sectors as written" - and was then refused. It had been tried only on an
#  image file, where `dd` stops at the file's end, so it never showed. No pipe
#  now, so there is no second exit code to be mistaken for the first.
#
#  Nothing is copied onto this Mac's disk, which is the thing that fills up.
#  macOS may mount the stick between the write and this, and a mount writes a
#  little filesystem bookkeeping; `stickcheck.py` tells that apart from damage.
#
printf '\nReading it back, every sector...\n'
diskutil unmountDisk "/dev/$CHOSEN" >/dev/null 2>&1 || true

if sudo "$PYTHON" "$(dirname "$0")/stickcheck.py" "$IMG" "/dev/r$CHOSEN"; then
    VERDICT=0
else
    VERDICT=$?
fi

printf '\nEjecting...\n'
diskutil eject "/dev/$CHOSEN"

if [ "$VERDICT" -ne 0 ] && [ "$VERDICT" -ne 3 ]; then
    printf '\n** THIS STICK DOES NOT HOLD THE IMAGE THAT WAS WRITTEN TO IT. **\n'
    printf 'Do not boot it. Write the image to a different stick.\n'
    exit 1
fi

printf '\nDone. Boot it with Secure Boot disabled - an unsigned GRUB is\n'
printf 'refused by firmware with a "Security Violation" and nothing of\n'
printf 'Kosmos runs at all. On a ThinkPad: F1 at power-on, Security,\n'
printf 'Secure Boot, Disabled. F12 picks the boot device.\n'

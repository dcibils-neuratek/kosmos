#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
Host-side display check, in two phases.

`make test` proves the framebuffer and the surfaces from inside the guest:
that they exist, are the right shape, clip instead of overrunning, and that
the alpha maths is exact. There is one property it structurally cannot reach.

**A pitch bug is invisible from inside.** If `row_of` in gfx.c stepped by
`width * 4` instead of by the pitch, every read and every write would agree
with each other and the whole suite would pass - the surface would simply
have an unused gap at the end of each row. It was tried: replacing the pitch
with `width * 4` passes 103 of 103 tests. The only observer who disagrees is
the one on the other side of the framebuffer, where the stride is 4160 and a
row written 4096 bytes along lands sixteen pixels to the left of where it
belongs.

So there are two phases here, and the second is the one that matters:

  1. **The boot screen**, drawn by the kernel: its ten narrated stages and
     the progress bar under them. Geometry against what the guest reported
     over serial, the banner and the body text present, and the bar full -
     a bar stuck short of the end means BOOT_STAGES and the number of stages
     actually announced disagree. The bar's green also covers the channel
     order, since a wrong fourcc turns it blue.

  3. **Real key events**, injected through QEMU's input subsystem into the
     virtio-input device - a path that shares nothing with the serial line
     everything else here types over.

  4. **A detached program still drawing.** `monitor 30 &` redraws the
     reserved rows once a second from a process of its own, and whether it
     does is invisible over serial - it draws on the framebuffer and says
     nothing. Two pictures 3.3 seconds apart, and the reserved rows have to
     differ by more than one glyph cell. The 0.3 is not decoration: the
     cursor blinks twice a second, so a whole number of seconds catches it in
     the same phase and reports a static screen on a moving one.

  5. **Control-C from the keyboard, stopping that program.** The same rows,
     which must go still. Two things this proves and serial cannot: that the
     driver turns Control plus C into byte 3 - the terminal does that on the
     other side of a cable, so Control-C worked over serial long before it
     did anything in the window - and that a running program is told.

  6. **A hung application's window, dragged.** This milestone's definition
     of done, which is BeOS's: `wm hello-win,stuck` puts two applications on
     screen, one of which never replies again, and the hung one's window has
     to keep moving. Last, because the window manager takes the whole screen.

  7. **Scheduling latency**, which is not about the display at all and is
     here because this is the only harness that boots the shipping image and
     drives its shell. `make test` cannot ask it: during the suite the
     kernel's first thread is running the suite, so it never reaches the
     idle loop whose behaviour is the whole question.

  8. **The machine writing its own program.** Four lines typed into `edit`,
     saved, and run from the shell. It depends on so many separate things at
     once that it is the closest thing here to a statement that the system
     works.

  9. **An application scripted from the shell**, with no scripting code in
     it: `fs.write("/Running/gallery/title", ...)` has to widen the window's tab,
     which is as wide as its title. Checked by consequence, not by reply - a
     property store that accepted the write and told nobody would pass a
     read-back and fail this.

 10. **A replicant moved between processes.** One application publishes a
     view as source, state and a `needs` list; another, which has never
     heard of clocks, adopts it and runs it. Both clocks must be ticking and
     reading differently, and the line reporting what the replicant's
     restricted namespace actually answered must be the green one.

 11. **The console staying off the screen** while a compositor owns it. A
     program prints a paragraph while the window manager is running; it has
     to reach the serial line and not the display. One printed line used to
     scroll every window up sixteen pixels.

 12. **The widgets, clicked.** A button, a list row, and the one that
     matters: pressing a button and sliding off before letting go must do
     nothing. A button that fires on the press passes the first two and
     fails this.

 13. **The Deskbar.** A bare `wm` starts it and nothing else; clicking an
     application in its list has to put a second window on screen. Counted
     by tabs, since every window has exactly one.

 14. **An idle desktop is idle.** The processor meter has to be green and
     nearly empty. Everything used to poll, and one thread that never blocks
     keeps a core at a hundred per cent - the meter was right, which is why
     this reads the meter rather than trusting it.

 15. **Programs reached by typing their name**, at the bare prompt: nothing
     in `/bin` hidden by a name in the shell's environment, every kit the
     image lists a table, and `snes --scale 3`, `doom /nowhere.wad` and
     `quake /nowhere.pak` each answered by its program. Three kits that set
     globals once made `snes` print a table.

  2. **A pattern drawn from Lua**, through gfx.screen() at the shell prompt.
     Vertical bars, which is the shape a pitch error destroys: each row would
     shift by (4160 - 4096) / 4 = sixteen pixels, turning every vertical line
     into a diagonal. The check reads each bar's x position at several
     heights and requires them all to be the same.

Usage: run_screenshot.py <image.elf> [--png OUT] [--timeout SECONDS]
"""

import argparse
import codecs
import fcntl
import json
import re
import os
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import threading
import scratch
import time
import traceback
import zlib


def asked_to_stop(_, frame):
    """The gate has waited long enough: says where the suite is, and ends it
    through its `finally`s, which close its machines."""
    print("STOPPED by the gate, here:")
    traceback.print_stack(frame, file=sys.stdout)
    sys.stdout.flush()
    sys.exit(1)


if threading.current_thread() is threading.main_thread():
    signal.signal(signal.SIGTERM, asked_to_stop)

QEMU = "qemu-system-aarch64"

# **How long QEMU holds a key down** for `Guest.sendkey`, in milliseconds.
# QEMU's own default is 100. A press and a release are each one event to
# the guest whatever the hold, and Kosmos repeats a key only after far
# longer, so the hold is time spent waiting for nothing; 30 is three
# times a 100 Hz tick, so the press and the release land in different
# ticks of the reader on either board (`testing.md` 18.782).
KEY_HOLD_MS = 30

# Has to agree with kernel/console.c: RESERVED_ROWS rows of GLYPH_H,
# at the bottom, which the kernel keeps out of the scroll region and
# `monitor` draws its one line of text into.
GLYPH_W = 8
GLYPH_H = 16

# **The kit's fixed row** (`theme.metrics.row`, `roadmap.md` 5x): a list, a
# tree or a menu row is 32 pixels whatever the face - the drawings' row
# since 0.10.149 (`roadmap.md` 5zp); it was 24. Checks that found a row by
# the face's height - 16 in the harness's pinned bitmap - measured the
# layout that followed the face, which is gone.
LAYOUT_ROW = 32
RESERVED_PX = 2 * GLYPH_H


# Has to agree with the Makefile's line, except for the display: a window is
# not wanted here, and `-display none` still gives ramfb a surface to scan
# out and the monitor something to dump.
# **No disk, deliberately.** `run_tests.py` attaches one and this does not,
# so between them both machines are exercised: one that has a drive and one
# that does not. That is not a spare detail - adding the disk server broke
# booting without a drive, init exited, and this harness is what found it.
# If a disk is ever added here, that coverage has to move somewhere else.
#
# ...and a way to attach one anyway, without changing what the suite runs.
#
# `KOSMOS_DISK=build/kosmos.img` adds the drive. The default stays diskless
# so the coverage above is not quietly lost, and anything that needs a real
# file - a PDF, a song, a WAD - can ask for it in one word instead of
# rebuilding the argument list by hand, which is what every ad-hoc script
# had been doing.
#
_DISK = os.environ.get("KOSMOS_DISK")

#
# And a sound device, the same way, when a harness wants to hear the guest.
#
# `KOSMOS_AUDIO_WAV=path` adds virtio-sound with QEMU's WAV writer behind it,
# so what the guest played is a file afterwards - the way `run_x86.py`
# listens to HDA. The default stays silent, for the reason it stays diskless.
#
_WAV = os.environ.get("KOSMOS_AUDIO_WAV")

#
# Which machine, chosen from the image's own path.
#
# **Every harness that boots a guest goes through `Guest`**, so making this
# one function architecture-aware is what lets `run_gallery.py` and the
# rest point at either board without
# knowing there are two. The alternative was a copy of each per machine,
# which is how two test suites drift apart.
#
# The path is the switch because every caller already passes one and they
# differ: the ARM image is `build/kosmos.elf` and the other is
# `build/x86_64/kosmos.elf`. Nothing has to be told twice.
#
def without_word(args, word):
    """`args` with the boot word `opt/kosmos/<word>` taken out, so a suite
    can say it otherwise: QEMU refuses one fw_cfg name given twice."""
    out, i = [], 0

    while i < len(args):
        if args[i] == "-fw_cfg" and i + 1 < len(args) \
           and args[i + 1].startswith("name=opt/kosmos/%s," % word):
            i += 2
            continue
        out.append(args[i])
        i += 1

    return out


def machine(image):
    return "x86_64" if "x86_64" in image else "aarch64"


def device(image, kind):
    """What QEMU calls a virtio device on this machine.

    The same hardware under two names: `virtio-net-device` is the MMIO
    transport the ARM board finds in a window the device tree describes, and
    `virtio-net-pci` is the same card behind a PCI capability. A harness
    that hardcoded one of them attached nothing on the other board and the
    guest reported, quite correctly, that there was no network card.
    """
    tail = "pci" if machine(image) == "x86_64" else "device"

    return "virtio-%s-%s" % (kind, tail)


def virtualize(memory="1G"):
    """The ARM machine started at EL2, with the processor's virtualization on
    and room for a guest beside it (`docs/virtualization.md`): a sandbox's
    harness, before its `Guest` is made. With KOSMOS_HVF=1 it runs on this
    Mac's own cores, which give a guest EL2 on M3 and later."""
    global QEMU_ARGS
    args = []

    for a in QEMU_ARGS:
        if a == "virt,gic-version=3":
            a = "virt,gic-version=3,virtualization=on"
        elif a == "512M":
            a = memory
        elif a == "cortex-a72" and _HVF:
            args[-1:] = ["-accel", "hvf", "-cpu"]
            a = "host"
        args.append(a)

    QEMU_ARGS = args


def extra_args(image, more):
    """Append device arguments to whichever board's list is in force."""
    if machine(image) == "x86_64":
        global X86_ARGS
        X86_ARGS = X86_ARGS + more
    else:
        global QEMU_ARGS
        QEMU_ARGS = QEMU_ARGS + more


#
# **Which display, when asked** (`roadmap.md` 4h a): ramfb, which scans the
# guest's pixels out as they are, or virtio-gpu, which shows only what it is
# sent - `KOSMOS_GPU=virtio`. An environment variable for the reason
# `KOSMOS_SMPWORK` is one: the harness is invoked from the Makefile in five
# places.
#
_VIRTIO_GPU = os.environ.get("KOSMOS_GPU") == "virtio"
_HVF = os.environ.get("KOSMOS_HVF") == "1"

#
# The devices, per board, and they are the same devices.
#
# QEMU gives both machines ramfb, virtio-input and virtio-blk; what differs
# is how a guest finds them, which is `hal/qemu-virt/virtio.c` against
# `hal/pc/virtio.c` and none of this harness's business. What *is* its
# business is `-vga none`: q35 adds a VGA adapter unless told not to and
# QEMU dumps the first display device, so without it every screenshot of
# the x86 machine is 640x480 of black while ramfb draws perfectly into
# memory nobody looks at.
#
X86_ARGS = [
    "-M", "q35",
    "-m", "512M",
    # **The bar at the top**, which every suite here was written against: the
    # desktop's default became a dock at the bottom on 12 October (Diego),
    # and the Deskbar takes this word from the command line as it takes
    # `--bar`. A suite about the dock asks for it in Appearance as it did.
    "-fw_cfg", "name=opt/kosmos/bar,string=top", "-fw_cfg", "name=opt/kosmos/look,string=endeavour", "-fw_cfg", "name=opt/kosmos/shadow,string=off",
    "-fw_cfg", "name=opt/kosmos/camera,string=pattern+silent",   # `QEMU_ARGS` says
    "-fw_cfg", "name=opt/kosmos/midi,string=virtual",            # and MIDI's
    "-fw_cfg", "name=opt/kosmos/bluetooth,string=simulated",     # and Bluetooth's
    # **No lock** (`docs/login.md` D8): a suite's desktop starts as it
    # always did. Since no password is the default (4 December 2026) a boot
    # never asks for one anyway; the word is kept so a disk that has one,
    # which `run_lock.py` sets, says it is ignored. `without_word` takes it
    # out.
    "-fw_cfg", "name=opt/kosmos/lock,string=none",
    # **No Welcome by itself** (`docs/welcome.md` W4): a suite's desktop
    # opens what it always opened, and a window over the icons is not one
    # of them. `run_welcome.py` takes the word out to see it open.
    "-fw_cfg", "name=opt/kosmos/welcome,string=off",
    # **Every network is Home** (`docs/firewall.md`): the host reaches the
    # guest's servers from outside, and a network never seen before is Public.
    # `run_firewalld.py` takes the word out.
    "-fw_cfg", "name=opt/kosmos/network,string=home",
    # **Every program may press controls** (`docs/automations.md` A5): suites
    # do it from scripts of their own. `run_consent.py` takes the word out.
    "-fw_cfg", "name=opt/kosmos/consent,string=off",
    # QEMU holds 32 of these words and its own files unless it is told more.
    "-global", "fw_cfg_io.x-file-slots=64",
    # **No Kosmos network** (`docs/irc.md` C5): `chatd` writes none and the
    # desktop starts none, so no suite's machine looks up or reaches the
    # real Kosmos network. `run_chat.py --login` takes the word out.
    "-fw_cfg", "name=opt/kosmos/chat,string=off",
    # **No time server** (`docs/timesync.md` T3): `timed` asks nobody, so
    # no suite's clock moves under it. `run_timed.py` names its own.
    "-fw_cfg", "name=opt/kosmos/timeserver,string=off",
    "-display", "none",
    "-vga", "none",
    "-device", "virtio-gpu-pci" if _VIRTIO_GPU else "ramfb",
    #
    # No virtio keyboard: q35's i8042 is this board's, so `sendkey` has to
    # reach the PS/2 controller for the check to mean anything. The tablet
    # stays because these checks put the pointer at exact coordinates, which
    # an absolute device does in one step and a relative one only by
    # counting. The i8042's auxiliary port delivers under QEMU now, and
    # `tools/run_x86.py` clicks through it with no tablet at all.
    #
    "-device", "virtio-tablet-pci",
    #
    # Randomness, which QEMU's default processor has no instruction for
    # (`hal/pc/entropy_bind.c`): the M700 answers from RDRAND, this machine
    # from the host through virtio-rng.
    #
    "-device", "virtio-rng-pci",
] + ([
    "-drive", "file=%s,format=raw,if=none,id=disk" % _DISK,
    "-device", "virtio-blk-pci,drive=disk",
] if _DISK else [])

QEMU_ARGS = [
    "-M", "virt,gic-version=3",
    "-fw_cfg", "name=opt/kosmos/bar,string=top", "-fw_cfg", "name=opt/kosmos/look,string=endeavour", "-fw_cfg", "name=opt/kosmos/shadow,string=off",   # as X86_ARGS says
    "-fw_cfg", "name=opt/kosmos/lock,string=none",               # and the lock's
    "-fw_cfg", "name=opt/kosmos/welcome,string=off",             # and Welcome's
    "-fw_cfg", "name=opt/kosmos/network,string=home",            # and the firewall's
    "-fw_cfg", "name=opt/kosmos/chat,string=off",                # and Chat's network
    "-fw_cfg", "name=opt/kosmos/timeserver,string=off",          # and the time server
    "-cpu", "cortex-a72",
    "-m", "512M",
    #
    # Four, which is what `make qemu` boots and what `run_tests.py` boots.
    #
    # This harness ran on one for as long as one was all the kernel could
    # use, and that stopped being true at `docs/smp.md` step three: three
    # secondaries start, claim a `struct percpu` and park in `wfi`. A
    # display test on a one-core machine is a display test of a machine
    # nobody runs - and it showed up immediately, because `cores` and
    # `sysmon` draw a row per processor and drew one.
    #
    # And all four take new threads: a plain boot spreads work across every
    # processor that arrived, so this harness measures the machine as it is
    # used.
    #
    "-smp", "4",
    #
    # And, when asked, the boot option that narrows that.
    # `KOSMOS_SMPWORK=1 make screenshot` homes every new thread on core zero
    # again, which is how a failure here is told apart from one about
    # placement.
    #
    # An environment variable rather than a flag because the harness is
    # invoked from the Makefile in five places and a flag would have to be
    # threaded through all of them to be used in one.
    #
] + ([
    "-fw_cfg", "name=opt/kosmos/smp,string=" + os.environ["KOSMOS_SMPWORK"],
] if os.environ.get("KOSMOS_SMPWORK") else []) + [
    #
    # The USB driver's test pattern, offered at `/Devices/camera` (`usb.md` §11
    # 8d): QEMU has no camera, and the real one needs root on the Mac, so
    # this is what the Camera app is held to. `+silent` offers a second one
    # that never sends a frame, which is what holds the lease (`check_camera`).
    #
    "-fw_cfg", "name=opt/kosmos/camera,string=pattern+silent",
    #
    # And the virtual MIDI keyboard at `/Devices/midi` (`usb.md` §12): QEMU
    # has no MIDI device either, and what is sent to this one comes back as
    # its own events, so a check can play it.
    #
    "-fw_cfg", "name=opt/kosmos/midi,string=virtual",
    #
    # And a simulated Bluetooth adapter, `btsim` (`bluetooth.md` B2): QEMU
    # has none, so the host stack sets this one up in every boot, through
    # the same rings and pulses a USB adapter's packets take.
    #
    "-fw_cfg", "name=opt/kosmos/bluetooth,string=simulated",
    "-display", "none",
    "-device", "virtio-gpu-device" if _VIRTIO_GPU else "ramfb",
    # force-legacy=false is not optional: QEMU's virtio-mmio transports
    # report the legacy interface unless told otherwise, and the driver
    # refuses those.
    "-global", "virtio-mmio.force-legacy=false",
    "-device", "virtio-keyboard-device",
    "-device", "virtio-tablet-device",
    # Randomness: a Cortex-A72 has no RNDR (`hal/qemu-virt/entropy_bind.c`).
    "-device", "virtio-rng-device",

] + ([
    "-drive", "file=%s,format=raw,if=none,id=disk" % _DISK,
    "-device", "virtio-blk-device,drive=disk",
] if _DISK else []) + ([
    "-audiodev", "wav,id=snd0,path=%s" % _WAV,
    "-device", "virtio-sound-device,audiodev=snd0",
] if _WAV else [])


def use_audiodev(spec):
    """Swap the audiodev for the next guest this process boots.

    **The wav writer is paced by QEMU's own timer, and a real device is
    not.** That is the difference this exists for: the writer waits for the
    guest, so a guest that hands over periods too slowly - or a backend that
    retires them too fast - still measures perfect, because both ends are on
    the same clock. A device on a real clock drains whether or not anybody
    is ready.

    Found on 16 September: Diego heard Music play at twice speed under
    `make qemu`, where the backend is coreaudio, while the ThinkPad was
    correct and the whole suite was green. Six runs of a three-clock probe
    put it at 2.09x under coreaudio and exactly 1.00x under the wav writer,
    `none`, and `none` forced to either rate - so no test in this tree had
    ever exercised a device that keeps its own time.

    `none` is that device and makes no sound, which is why the suite can
    boot against it without a person having to listen.
    """
    global QEMU_ARGS

    args = list(QEMU_ARGS)
    args[args.index("-audiodev") + 1] = spec
    QEMU_ARGS = args


PROMPT = "kosmos>"          # printed once the shell is serving

# The kernel's display stage prints its geometry as part of narrating the
# boot. Matched rather than a dedicated marker line, because a marker that
# exists only for a test is a line somebody deletes while tidying and nobody
# notices until the test fails for an unrelated-looking reason.
#
# Kept loose for the same reason it has already broken twice: it matched
# "video 1024x768" until the boot log was rewritten, then "32-bit colour"
# until that line said XRGB instead. The geometry is the part that is really
# being asked for; everything after it is prose and prose changes.
GEOMETRY = re.compile(r"(\d+)x(\d+), 32-bit")

# The pattern phase two draws. Vertical bars on a black field, at x positions
# a pitch error would smear: a wrong stride shifts each row sixteen pixels, so
# a bar two pixels wide stops being a bar by the third row.
BARS = [(200, 0x00ff4040), (500, 0x0040ff40), (800, 0x004040ff)]
BAR_WIDTH = 6

DRAW = (
    "local s = gfx.screen() "
    "local w, h = s:size() "
    "s:fill(0, 0, w, h, 0xff000000) "
    + " ".join(f"s:fill({x}, 0, {BAR_WIDTH}, h, 0xff{c:06x}) " for x, c in BARS)
    # And said, as anything drawing on the screen says what it drew: on
    # virtio-gpu nothing is shown until it is sent, and on ramfb this does
    # nothing (`roadmap.md` 4h a).
    + "s:flush() "
)

#
# **It used to end `return 'drawn'`, and that marker is what broke it.**
#
# The shell echoes what a snippet returns, so the marker was a *print* -
# which scrolls the console, and a console that scrolls now repaints its
# whole grid rather than shifting the framebuffer. The bars were painted
# over by the very line that announced they had been painted.
#
# Under the old console the same print shifted the picture up sixteen pixels
# instead of erasing it, and these bars are vertical and full height, so a
# vertical shift left them looking identical. The phase passed for years on
# a property nobody chose.
#
# So there is no marker. Nothing is printed after the fills, nothing
# scrolls, and the phase waits for the *picture* to show bars rather than
# for a word to appear on the serial line - which is what `settle` exists
# for and what its own docstring recommends over waiting a fixed time.
#


def bars_drawn(width, height, px):
    """Are all three bars on the screen yet? The predicate `settle` waits on."""
    def at(x, y):
        o = (y * width + x) * 3
        return tuple(px[o:o + 3])

    for x, colour in BARS:
        want = ((colour >> 16) & 0xff, (colour >> 8) & 0xff, colour & 0xff)

        if at(x + BAR_WIDTH // 2, 1) != want:
            return None

    return width, height, px


class Failure(Exception):
    """Something about the picture was wrong. The message is the report."""


class Guest:
    """A booted image, with its serial on pipes and its monitor on a socket.

    Two channels because both are needed: the serial line to read what the
    guest says and to type at its shell, and the monitor to ask QEMU for the
    picture. They cannot share stdio.
    """

    def __init__(self, image, timeout):
        self.timeout = timeout
        self.dir = scratch.directory("g")
        self.sockpath = os.path.join(self.dir, "monitor")
        self.qmppath = os.path.join(self.dir, "qmp")
        self.seen = ""
        self.wm_asked = 0
        self.heard = 0.0                # when the serial line last said something
        self._lock = threading.Lock()

        arch = machine(image)
        binary = "qemu-system-x86_64" if arch == "x86_64" else QEMU
        args = X86_ARGS if arch == "x86_64" else QEMU_ARGS

        try:
            self.proc = subprocess.Popen(
                [binary, *args,
                 "-monitor", f"unix:{self.sockpath},server,nowait",
                 "-qmp", f"unix:{self.qmppath},server,nowait",
                 "-serial", "stdio",
                 "-kernel", image],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                stderr=open(os.path.join(self.dir, "stderr"), "wb"), bufsize=0,
            )
        except FileNotFoundError:
            raise Failure(f"{binary} not found. See docs/setup.md.")

        # Bytes and non-blocking, not lines.
        #
        # The thing most worth waiting for is the shell prompt, and the shell
        # prints "kosmos> " with no newline after it - so readline() blocks
        # for ever on a guest that is sitting there perfectly happily waiting
        # to be typed at. Reading whatever has arrived is the only way to see
        # a prompt.
        fd = self.proc.stdout.fileno()
        fcntl.fcntl(fd, fcntl.F_SETFL,
                    fcntl.fcntl(fd, fcntl.F_GETFL) | os.O_NONBLOCK)

        # Started here rather than in the lines above, because it reads
        # `self.proc` and there was no process until a moment ago.
        self._reader = threading.Thread(target=self._drain, daemon=True)
        self._reader.start()

        self.monitor = None
        self.qmp = None

    def _drain(self):
        """Read the serial line for as long as the guest lives.

        **A thread, because the guest blocks when nobody is reading.** This
        used to be drained only from `wait_for` - so during a phase that
        types nothing and waits on the *picture* instead, nothing emptied the
        pipe for seconds at a time. A pipe holds 64 KB; past that the write
        blocks, and the write blocking is in `kputc`, which holds the console
        lock, which stops the machine dead.

        It was invisible while the guest was quiet. The window manager now
        narrates its startup into the log, about five kilobytes per instance
        and twenty instances across a full run, and the last phase - which is
        the one that drags a window through three seconds of sleeps - started
        failing with the window not moving at all. That reads exactly like a
        compositor waiting on an application, which is what its message says,
        and it was the harness holding the machine still.

        So the fix is here rather than a quieter guest: a test that cannot
        survive its subject talking is a test that will fail again the next
        time anything useful is printed.
        """
        fd = self.proc.stdout.fileno()

        # **One decoder for the whole stream, not one a read.** A character
        # of two bytes - the "·" the Servers window prints between a state
        # and its count - split across two reads was decoded as two halves,
        # each a replacement character, and a check waiting for the "·" waited
        # its whole timeout for text the guest had printed correctly. It
        # failed only when a read's boundary fell inside the character, which
        # under a gate's load it did (`testing.md` 18.294). An incremental
        # decoder keeps the first half until the second arrives.
        decoder = codecs.getincrementaldecoder("utf-8")(errors="replace")
        # KOSMOS_LIVE=<file>: a copy of the serial line as it arrives.
        live = os.environ.get("KOSMOS_LIVE")
        live = open(live, "ab", buffering=0) if live else None

        while True:
            try:
                ready, _, _ = select.select([fd], [], [], 0.2)

                if not ready:
                    if self.proc.poll() is not None:
                        return
                    continue

                chunk = os.read(fd, 65536)

                if not chunk:
                    return

                if live:
                    live.write(chunk)

                with self._lock:
                    self.seen += decoder.decode(chunk)
                    self.heard = time.monotonic()
            except (BlockingIOError, OSError, ValueError):
                return

    def _read_available(self):
        """Waits out a line that is still arriving.

        `_drain` reads all along, so `seen` can end halfway through a line,
        and a check that reads to the line's end would take that half. This
        returns at a line's end, or once nothing has come for 50 ms, as at a
        prompt; after half a second it returns whatever there is.
        """
        until = time.monotonic() + 0.5

        while not self.seen.endswith("\n"):
            now = time.monotonic()

            if now - self.heard > 0.05 or now > until:
                return

            time.sleep(0.005)

    def said_on_exit(self):
        """QEMU's last lines on stderr, for a failure that says why it quit."""
        try:
            with open(os.path.join(self.dir, "stderr"), "rb") as f:
                said = f.read()[-600:].decode(errors="replace").strip()
        except OSError:
            return ""
        return " QEMU said: " + said if said else ""

    def wait_for(self, text, what, since=0):
        """Until `text` is in `seen`, at `since` or after it."""
        deadline = time.monotonic() + self.timeout

        while time.monotonic() < deadline:
            self._read_available()
            if self.seen.find(text, since) >= 0:
                return
            if self.proc.poll() is not None:
                raise Failure(f"QEMU exited before {what}.{self.said_on_exit()}")
            # A look every hundredth of a second, not a spin: `_drain` reads
            # all along, and a loop that never sleeps holds the interpreter's
            # lock from every other thread a suite runs - `run_vpn.py`'s
            # router got a turn once in five milliseconds (`testing.md`
            # 18.1040).
            time.sleep(0.01)

        raise Failure(
            f"the guest never {what} within {self.timeout}s.\n"
            f"--- what it did say ---\n{self.seen}"
        )

    def wait_for_line(self, text, what, since=0):
        """The rest of the line that `text` begins, once it has all arrived.

        `wait_for` returns the moment `text` is on the serial line, and a
        check that then reads to the end of its line can take half of it:
        the Appearance panel's `668x590, 5 roles, dark` was read as
        `668x590,` on 22 September, when one more line at the desktop's
        start moved where the serial port's reads fell. So this waits for
        the newline too. `since` is where in `seen` to start looking.
        """
        deadline = time.monotonic() + self.timeout

        while time.monotonic() < deadline:
            self._read_available()
            at = self.seen.find(text, since)

            if at >= 0 and "\n" in self.seen[at + len(text):]:
                return self.seen[at + len(text):].split("\n", 1)[0].strip()

            if self.proc.poll() is not None:
                raise Failure(f"QEMU exited before {what}.{self.said_on_exit()}")

            time.sleep(0.05)

        raise Failure(
            f"the guest never {what} within {self.timeout}s.\n"
            f"--- what it did say ---\n{self.seen[since:][-1500:]}"
        )

    def type(self, text):
        # Where the log stood when a desktop was last asked for (`started`).
        if text == "wm" or text.startswith("wm "):
            self.wm_asked = len(self.seen)

        self.proc.stdin.write((text + "\n").encode())
        self.proc.stdin.flush()

    def _connect_monitor(self):
        if self.monitor is None:
            self.monitor = socket.socket(socket.AF_UNIX)
            self.monitor.settimeout(self.timeout)
            self.monitor.connect(self.sockpath)
            time.sleep(0.3)
            try:
                self.monitor.recv(65536)        # the greeting
            except socket.timeout:
                pass

    def _connect_qmp(self):
        """The other monitor.

        Key presses go through the human monitor's `sendkey`, which is enough
        for a keyboard. A pointer is not: `mouse_move` there sends *relative*
        deltas to whichever device QEMU thinks is current, and a tablet
        reports absolute position - so the two never meet and nothing moves.

        `input-send-event` on the QMP socket is the one that speaks the same
        language as the device: an absolute value on a named axis, in the
        same 0..32767 range the tablet itself reports.
        """
        if self.qmp is not None:
            return

        # QEMU makes the socket a moment after it starts, and a harness that
        # speaks to it before the guest runs - `-S`, then `cont` - is there
        # first (`run_network.py`, before the lease).
        deadline = time.monotonic() + 10

        while not os.path.exists(self.qmppath) and time.monotonic() < deadline:
            time.sleep(0.05)

        self.qmp = socket.socket(socket.AF_UNIX)
        self.qmp.settimeout(self.timeout)
        self.qmp.connect(self.qmppath)
        self.qmp.recv(65536)                        # the greeting

        self.qmp.sendall(b'{"execute":"qmp_capabilities"}\n')
        self.qmp.recv(65536)                        # its answer

    def _qmp(self, command, arguments):
        self._connect_qmp()
        self.qmp.sendall(
            (json.dumps({"execute": command, "arguments": arguments}) + "\n")
            .encode())

        # The reply, plus whatever asynchronous events arrive before it. Not
        # parsed: this is a test harness and the only interesting failure -
        # QEMU refusing the command - shows up as the guest not moving.
        #
        # **Read until the reply is there**, rather than for a fixed 0.15 s
        # and whatever had come: the reply arrives in well under a
        # millisecond, and the sleep was 48 of Cafesa3D's 366 seconds on its
        # own - 324 tablet moves and clicks - and a sixth of every suite that
        # uses the pointer (`testing.md` 18.219). The events a command sets
        # off reach the guest in order either way; a short pace after it
        # keeps a burst of moves from arriving as one.
        got = b""
        deadline = time.monotonic() + 5

        while (b'"return"' not in got and b'"error"' not in got
               and time.monotonic() < deadline):
            try:
                chunk = self.qmp.recv(65536)
            except socket.timeout:
                break

            if not chunk:
                break

            got += chunk

        time.sleep(0.02)
        return got

    def mouse_to(self, x, y):
        """Absolute position, in the tablet's own 0..32767 range."""
        self._qmp("input-send-event", {"events": [
            {"type": "abs", "data": {"axis": "x", "value": int(x)}},
            {"type": "abs", "data": {"axis": "y", "value": int(y)}},
        ]})

    def mouse_button(self, down, button="left"):
        self._qmp("input-send-event", {"events": [
            {"type": "btn", "data": {"down": bool(down), "button": button}},
        ]})

    def sendkey(self, key):
        """One key press and release, through QEMU's own input plumbing.

        This is the only way to test the keyboard from here: `type()` writes
        to the serial line, which is the path that already worked. `sendkey`
        goes into the QEMU input subsystem and out through the virtio-input
        device, which is the path the driver reads - so what it proves is the
        virtqueue, the feature negotiation and the keymap, none of which the
        serial line touches.
        """
        self._connect_monitor()
        self._drain_monitor()
        self.monitor.sendall(f"sendkey {key} {KEY_HOLD_MS}\n".encode())
        #
        # **As long as QEMU holds the key, and a little more.** `sendkey`
        # holds a key down for its hold time and plays the next one after
        # it, so keys arrive in order at that pace whatever this does; the
        # wait is for this side to stay in step, so a click sent next is not
        # played before the last key's release. It was 0.35 s - fifty-five
        # of the Script suite's 114 seconds were this line (`testing.md`
        # 18.219) - then 0.12 s behind QEMU's own 100 ms hold, which was
        # 63 of Mail's sixth part's 180 s (18.782). Now the hold is said
        # (`KEY_HOLD_MS`, below) and the wait follows it. Not much less: a
        # window keeps 64 events, a key is up to three of them, and a busy
        # application has to read them before they are dropped.
        #
        time.sleep(KEY_HOLD_MS / 1000 + 0.02)
        self._drain_monitor()

    def _drain_monitor(self):
        """Empties whatever the monitor has said and nobody read.

        `sendkey` and `screendump` share one socket, and neither of them
        reads the prompt and echo that come back. The unread bytes pile up,
        and a `sendkey` issued after a few hundred screendumps can be lost
        in the backlog - which looks exactly like a key that did not arrive,
        intermittently, only in long runs.

        Non-blocking: there is usually nothing, and waiting for something
        that is not coming would stall every key press.
        """
        self.monitor.setblocking(False)

        try:
            while True:
                if not self.monitor.recv(65536):
                    break
        except (BlockingIOError, socket.timeout, OSError):
            pass
        finally:
            self.monitor.setblocking(True)
            self.monitor.settimeout(self.timeout)

    def screendump(self):
        self._connect_monitor()
        self._drain_monitor()
        path = os.path.join(self.dir, f"shot{time.monotonic_ns()}.ppm")

        self.monitor.sendall(f"screendump {path}\n".encode())

        # QEMU writes the file as this looks, so it is read when it is whole.
        # On a busy Mac a fixed wait returned a picture without its last rows.
        for _ in range(int(self.timeout * 20)):
            if os.path.exists(path):
                data = open(path, "rb").read()
                if whole_ppm(data):
                    return data
            time.sleep(0.05)

        raise Failure("the monitor never produced a whole screendump.")

    def close(self):
        """QEMU told to quit, and waited for.

        **The monitor is connected on first use**, for a screendump or a key,
        and `quit` went only down a monitor already connected - so a guest
        that never used one, which is most of them, was sent nothing, waited
        out five seconds and was killed. Five seconds a boot, some eighty
        boots a gate: the gate crossed ten minutes on 28 September with a
        suite that spent a fifth of its time here (`testing.md` 18.265).
        Connected now if it was not, and SIGTERM behind it, which QEMU also
        takes as a clean shutdown - closing a WAV it was writing properly.

        **And everything the guest said is kept**, under the gate, in
        `build/gate/serial/<suite>-<n>.log`: a suite prints its last few
        thousand characters when it fails, and the telnetd-late flake of
        `testing.md` 18.612 came back on 14 October with nothing before the
        network's silence to read.
        """
        suite = os.environ.get("KOSMOS_SUITE")

        if suite:
            try:
                folder = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                                      "build", "gate", "serial")
                os.makedirs(folder, exist_ok=True)
                n = 1
                while os.path.exists(os.path.join(folder, "%s-%d.log" % (suite, n))):
                    n += 1
                with open(os.path.join(folder, "%s-%d.log" % (suite, n)), "w", errors="replace") as f:
                    f.write(self.seen)
            except Exception:               # noqa: BLE001 - keeping it is a courtesy
                pass
        try:
            if self.qmp is not None:
                self.qmp.close()
                self.qmp = None

            if self.monitor is None and self.proc.poll() is None:
                self._connect_monitor()

            if self.monitor is not None:
                self.monitor.sendall(b"quit\n")
                self.monitor.close()
                self.monitor = None
        except Exception:
            pass

        for stop, wait in ((None, 5), (self.proc.terminate, 2), (self.proc.kill, 2)):
            try:
                if stop is not None:
                    stop()
                self.proc.wait(timeout=wait)
                break
            except Exception:
                continue

        shutil.rmtree(self.dir, ignore_errors=True)


def whole_ppm(data):
    """Whether `data` has every pixel its P6 header promises."""
    parts = data.split(b"\n", 3)

    if len(parts) < 4:
        return False

    width, height = (int(v) for v in parts[1].split())
    return len(parts[3]) >= width * height * 3


def parse_ppm(data):
    """P6, binary, maxval 255. Returns (width, height, pixels)."""
    parts = data.split(b"\n", 3)

    if len(parts) < 4 or parts[0] != b"P6":
        raise Failure("the screendump is not a binary PPM.")

    width, height = (int(v) for v in parts[1].split())

    if parts[2] != b"255":
        raise Failure(f"unexpected PPM maxval {parts[2]!r}.")

    return width, height, parts[3]


def pixel_reader(data):
    width, height, px = parse_ppm(data)

    def at(x, y):
        o = (y * width + x) * 3
        return tuple(px[o:o + 3])

    return width, height, at


def find_colour(at, want, x0, y0, x1, y1):
    """Whether `want` appears anywhere in a region. Returns a sample point."""
    for y in range(y0, y1, 2):
        for x in range(x0, x1, 2):
            if at(x, y) == want:
                return (x, y)
    return None


#
# **What the harness pins, in one place.**
#
# The default faces are IBM Plex since 19 September (`docs/styleguide.html`),
# and nearly every check below finds a row, a baseline or a column by the 8
# by 16 bitmap it was written for. So the harness writes its own faces into
# `/Home/Preferences/appearance` - and *every* phase that rewrites that file has to
# write them too, because a write with the palette alone drops them and the
# next desktop to start comes up in Plex. That is exactly what happened: the
# wallpapers phase rewrote the file, and the Deskbar check three phases later
# found its buttons a few pixels from where it expected them.
#
PINNED_FONTS = ('fonts = { ui = { font = "spleen", px = 16 }, '
                'title = { font = "spleen", px = 16 }, '
                'text = { font = "spleen", px = 16 }, '
                'mono = { font = "spleen", px = 16 } }')


def appearance(extra=""):
    """The `/Home/Preferences/appearance` the harness runs with: the dark palette its
    colours were written against, the bitmap faces its rows were measured
    with, and whatever a phase adds."""
    return ('fs.write("/Home/Preferences/appearance", { palette = "dark", %s%s })'
            % (PINNED_FONTS, (", " + extra) if extra else ""))


def settle(guest, predicate, what, seconds=20):
    """Waits for the screen to satisfy `predicate`, and returns the picture.

    `predicate(width, height, pixels)` returns the thing being waited for, or
    None. The last picture taken is passed to the failure message so it can
    say what it did see.

    This exists because the obvious thing - do something, sleep, look - is
    wrong here in a way that only shows up in a full run. An application
    blocks for up to a second between events, so how long a click takes to
    reach the screen depends on where in that second it landed; a fixed
    sleep is a bet on that, and a suite of bets fails somewhere different
    every time. Two consecutive full runs failed in two different phases,
    both of which passed alone, which is the shape of a racing harness
    rather than a broken system.

    Waiting for the result instead makes the phases say what they mean: not
    "half a second later the bar had moved" but "the bar moved".
    """
    deadline = time.monotonic() + seconds
    width = height = 0
    px = b""

    while time.monotonic() < deadline:
        width, height, px = parse_ppm(guest.screendump())
        found = predicate(width, height, px)

        if found is not None:
            return found

        time.sleep(0.3)

    raise Failure(f"waited {seconds}s and {what}")


# **The kit's header**, which every ordinary window without one of its own is
# given (one window chrome, 7 October): what it draws starts this far below
# the top the window manager says, at the harness's scale.
KIT_HEAD = 46

# An ordinary window, as the window manager says it opened.
OPENED = re.compile(r"wm: window .+? at -?\d+,-?\d+ \d+x\d+")
SHOWN = re.compile(r"wm: [^\r\n]* (?:drawn, shown after \d+ ms|shown before it had drawn)")


def windows_on(guest):
    """How many ordinary windows are open, by the window manager's word:
    those it said it opened since it last started, less those it said it
    closed. Counting title bars on the screen was how this was done until
    there were none to count (one window chrome, 7 October)."""
    guest._read_available()
    start = guest.seen.rfind("wm: faces ")

    # A window manager that has ended has no windows, and the next one has
    # none until it says so: counted from the last one's start, the windows
    # it never closed were the new one's (`x86-display-1`, 0.11.495, where
    # Preferences was taken as open before its wm had printed a line).
    if guest.seen.rfind("the window manager is gone") > start:
        return 0

    tail = guest.seen[start:] if start >= 0 else guest.seen
    events = []

    for m in re.finditer(r"wm: window (.+?) at -?\d+,-?\d+ \d+x\d+"
                         r"|wm: closed (.+)", tail):
        events.append(m)

    open_ = []

    for m in sorted(events, key=lambda m: m.start()):
        if m.group(1) is not None:
            open_.append(m.group(1))
        elif m.group(2).strip() in open_:
            open_.remove(m.group(2).strip())

    return len(open_)


def started(guest, windows=1, seconds=25):
    """Waits until `windows` window(s) are on screen, and returns the picture.

    Replaces the `guest.type("wm ...")` then `time.sleep(12)` that every
    phase used to open with. `settle`'s own docstring says why that was
    wrong - an application blocks for up to a second between events, so how
    long a start takes to reach the screen depends on where in that second
    it landed, and a suite of such bets fails somewhere different each run.
    The sleeps were also sized for the slowest machine anybody had run this
    on, which is what made a green run take twenty minutes.

    Waiting for the window to *be there* is both faster and steadier: it
    returns as soon as it is true, and it says what it was waiting for when
    it never becomes true.
    """
    #
    # **By the window manager's word, not by the colour of a tab** (7
    # October): every window's header is its title bar now (`roadmap.md`,
    # one window chrome), so there is no tab to count. An ordinary window
    # says itself as it opens - `wm: window Calculator at 240,140 300x414,
    # its header the title bar` - and these are counted from the window
    # manager's latest start; the picture is taken once there are enough
    # and the screen has been drawn since.
    #
    #
    # Only a desktop started since `wm` was typed counts. Without that, the
    # windows of the one before answered while the new one was starting.
    #
    def since_start():
        start = guest.seen.rfind("wm: faces ", guest.wm_asked)

        return guest.seen[start:] if start >= 0 else ""

    def opened():
        guest._read_available()

        return len(OPENED.findall(since_start()))

    # **And shown, not only opened** (0.11.136): a window is on the screen
    # from its first frame - `wm: hung drawn, shown after 1 ms`, or `shown
    # before it had drawn` half a second on - and a picture taken between
    # the two caught the hung application's window not there yet, under the
    # whole gate's load, with it spinning beside the window manager.
    def shown():
        return len(SHOWN.findall(since_start()))

    deadline = time.monotonic() + seconds

    while time.monotonic() < deadline:
        if opened() >= windows:
            want = opened()

            while shown() < want and time.monotonic() < deadline:
                time.sleep(0.2)
                guest._read_available()

            time.sleep(0.6)
            return parse_ppm(guest.screendump())

        time.sleep(0.3)

    raise Failure(f"waited {seconds}s and {windows} window(s) never appeared.")


def check_boot_screen(geometry, data, stages):
    """Phase one: what the kernel drew while booting.

    The kernel narrates its ten stages onto the framebuffer through the same
    console that writes to the serial port, and fills a progress bar at the
    bottom as they complete. Both are checked, and between them they cover
    the two things only an outside observer can see: that the geometry the
    guest reported is the geometry QEMU is scanning out, and that the channel
    order is right - a wrong fourcc turns the bar's green into blue.
    """
    width, height, at = pixel_reader(data)

    if geometry != f"{width}x{height}":
        raise Failure(
            f"the guest reported {geometry} and QEMU is scanning out "
            f"{width}x{height}. The ramfb config and the framebuffer "
            "disagree about the geometry."
        )

    checks = 1

    # The console's own colours, from kernel/console.c and kernel/boot.c.
    background = (0x0d, 0x11, 0x17)
    title      = (0x58, 0xa6, 0xff)
    bar_fill   = (0x3f, 0xb9, 0x50)

    got = at(width - 4, height // 2)
    if got != background:
        why = ("that is the same three bytes reversed, so the fourcc or the "
               "channel order is wrong"
               if tuple(reversed(got)) == background
               else "the console did not clear the screen")
        raise Failure(
            f"the background is {got} and should be {background}: {why}."
        )
    checks += 1

    # Blue text in the stage lines, `[n/12]`, in `stages`: a picture taken
    # as the kernel says its last stage, while they are still on the screen.
    #
    # It used to look in the picture taken at the prompt, and the stage lines
    # are one line from scrolling out of that one (`roadmap.md`, `testing.md`
    # 18.1103): any new line said at every boot - the Intel Wi-Fi driver
    # starting and finding no card - failed seven suites. The rest of the
    # checks stay on the prompt's picture, where the bar is full.
    _, _, stage_at = pixel_reader(stages)
    if find_colour(stage_at, title, 0, 0, width, height - 48) is None:
        raise Failure(
            "no blue pixels in the stage lines as the last stage began. "
            "Either the console never attached to the screen or the "
            "channel order is wrong."
        )
    checks += 1

    # Body text, in the rows below it. Any pixel lighter than the background
    # will do: this is "something was written", not "what was written".
    lit = 0
    for y in range(32, 300, 3):
        for x in range(0, width, 3):
            if at(x, y) != background:
                lit += 1
    if lit < 200:
        raise Failure(
            f"only {lit} lit pixels where the boot log should be. The kernel "
            "narrated its stages to the serial port and not to the screen."
        )
    checks += 1

    # The progress bar, full. It is in the rows the text never scrolls
    # through, and by the time the shell is up every stage has completed - a
    # bar stuck short of the end means BOOT_STAGES and the number of
    # boot_stage calls disagree.
    bar = find_colour(at, bar_fill, 0, height - 48, width, height)
    if bar is None:
        raise Failure(
            f"the progress bar's fill colour {bar_fill} is nowhere in the "
            "bottom of the screen. Either it was never drawn, or the "
            "channel order is wrong and it came out blue."
        )
    checks += 1

    _, bar_y = bar
    if at(width - 20, bar_y) != bar_fill:
        raise Failure(
            f"the progress bar is not full at the right-hand end: "
            f"{at(width - 20, bar_y)} rather than {bar_fill}. BOOT_STAGES "
            "and the number of stages actually announced disagree."
        )
    checks += 1

    return checks


#
# **What ends the desktop, as bytes on the serial line**: Super+Control+Q,
# as the keyboard sends it - Super with the control character Q makes,
# `ESC [ 27 ; 9 ; 17 ~` (`keys.md` decision 5). It was Control-C, then
# Control-W Q. A name rather than the bytes at every call site, for the
# day it changes again.
#
STOP_DESKTOP = b"\x1b[27;9;17~"


def check_bars(data):
    """Phase two: what Lua drew, through gfx.screen().

    This is the one no in-guest test can do. A surface that steps by
    `width * 4` instead of by the pitch is perfectly self-consistent to
    everything inside the guest, and produces bars that walk sideways by
    sixteen pixels a row out here.
    """
    width, height, px = data

    def at(x, y):
        o = (y * width + x) * 3
        return tuple(px[o:o + 3])

    rows = [1, 5, 50, 200, 400, 600, height - 2]
    checked = 0

    for x, colour in BARS:
        want = ((colour >> 16) & 0xff, (colour >> 8) & 0xff, colour & 0xff)

        for y in rows:
            got = at(x + BAR_WIDTH // 2, y)

            if got != want:
                # Say where it actually went; a shear has a signature.
                found = [
                    sx for sx in range(0, width)
                    if at(sx, y) == want
                ]
                where = (f"found at x={found[0]}..{found[-1]}"
                         if found else "not on this row at all")

                raise Failure(
                    f"the bar drawn at x={x} is {got} at (x={x}, y={y}), "
                    f"expected {want}; {where}.\n"
                    "A bar that moves sideways as y increases means a "
                    "surface stepped by width * 4 instead of by the pitch. "
                    f"This display's stride is padded, so the drift is "
                    f"sixteen pixels per row."
                )

            checked += 1

        # And that it really is a bar rather than a fill: black beside it.
        if at(x - 4, height // 2) != (0, 0, 0):
            raise Failure(f"the area left of the bar at x={x} is not black.")
        checked += 1

    return checked


def check_keyboard(guest):
    """Phase three: real key events, through the virtio keyboard.

    Everything typed at the shell until now arrived over the serial line.
    This types `2+2` and a shifted `H` as key *events*, which go through
    QEMU's input subsystem into the virtio-input device and come back out of
    a virtqueue - a path that shares nothing with the UART.

    Two things are checked and the second is the interesting one: that the
    answer appears at all, and that shift works. A keymap indexed wrongly
    still produces characters; producing the *right* character under shift
    is what says the two tables and the modifier tracking agree.
    """
    before = len(guest.seen)

    for key in ("2", "shift-equal", "2", "ret"):
        guest.sendkey(key)

    guest.wait_for("2+2", "echoed a key press")

    # The shell answers 4. Waiting for the echo above is not enough: that
    # only proves the characters arrived, not that the line was submitted -
    # which is what the Enter key is for and what a wrong keycode for it
    # would break.
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        guest._read_available()
        if "\n4\n" in guest.seen[before:] or "4\r\n" in guest.seen[before:]:
            break
        time.sleep(0.2)
    else:
        raise Failure(
            "typing 2+2 and Enter on the keyboard did not produce 4.\n"
            f"--- what arrived ---\n{guest.seen[before:]}"
        )

    # Shift. `H` is a different table from `h`, and an unshifted keymap
    # would give a lower-case one that Lua reports differently.
    mark = len(guest.seen)
    for key in ("shift-h", "shift-i", "ret"):
        guest.sendkey(key)

    # Until the Enter has been taken too - a prompt after the `HI` - not only
    # the letters: the next thing typed comes down the serial line, a
    # different source, and arrived ahead of the Enter once the keys were
    # quicker (`testing.md` 18.782), as `HIlocal n = 0 ...`.
    #
    # **And with another program's line taken out of the middle**: the
    # console is shared, and a driver's report - e1000's after its first
    # five seconds - landed between the `H` and the `I` once fourteen
    # suites ran at once (`testing.md` 18.911), as `He1000: ...\nI`. The
    # keys were right; a line that names its program is not the echo.
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        guest._read_available()
        echo = re.sub(r"[a-z][a-z0-9_]*: [^\n]*\n", "", guest.seen[mark:])
        at = echo.find("HI")
        if at >= 0 and "kosmos> " in echo[at:]:
            break
        time.sleep(0.2)
    else:
        raise Failure(
            "shift-h shift-i did not echo as HI, so the shift keymap or the "
            "modifier tracking is wrong.\n"
            f"--- what arrived ---\n{guest.seen[mark:]}"
        )

    return 2


# Typed at the prompt, and whose refusal each must print - which it was for
# `snes --scale 3` and `quake /nowhere.pak`, the lines that found a kit
# hiding its program behind a global. **None now**: Doom, Quake and the
# Super Nintendo are installed applications since 28 September, each in
# `/Home/Apps` with an image of its own (`docs/elf.md` step 5), and this
# harness carries no disk to install them on. `run_loader.py` installs all
# three, types `doom` and `quake`, and starts the Super Nintendo with
# `--scale` through the window manager. What stays here is the class: the
# walk below names any program a global hides, whatever it is called.
PROGRAMS_BY_NAME = ()


def check_programs_by_name(guest):
    """A program in /bin reached by typing its name, and nothing hiding one.

    The shell sends a word to Lua when the word already names something in
    its environment - `print` stays the function - and to `/bin` otherwise.
    So a *global* with a program's name makes the program unreachable, and
    that is what the Doom, Quake and Super Nintendo kits did: each set a
    global named after its program in every Lua state, the shell's included.
    `snes --scale 3` printed `table: 0x00000081002300` and ran nothing, since
    `--scale 3` became a comment. They are installed applications now, each
    in an image of its own (`snes.elf`), and set no global.

    Three checks, and the first is the one that holds the class. The shell
    walks `/Kosmos/Programs` and `/Kosmos/Apps` against its own environment and names every program it
    hides - for any name, not only these three, so the next thing to leak a
    global is caught whatever it is called. The second asks the image for
    its kits and requires each to be a table. The third types the three
    lines and requires each program's own refusal, which is what a person
    sees - and not "not built with" from a program whose kit is listed,
    which is what the second exists to make checkable.
    """
    mark = len(guest.seen)

    # The count is printed so an empty `/bin` cannot pass by hiding nothing.
    # Assembled at run time so waiting for it cannot match the echo.
    guest.type('local n = 0 '
               'for _, d in ipairs({ "/Kosmos/Programs", "/Kosmos/Apps" }) do '
               'for _, e in ipairs(fs.list(d) or {}) do '
               'local w = tostring(e):match("^(.-)%.lua$") '
               'if w then n = n + 1 '
               'if _ENV[w] ~= nil then print("hidden: " .. w) end end end end '
               'print("bin" .. "-scanned " .. n)')
    guest.wait_for("bin-scanned ", "walked /bin against its environment")

    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        said = guest.seen[mark:].replace("\r", "")
        # Its newline, not `$`: under `re.M` a `$` also matches at the end of
        # what has arrived so far, and on 28 September `bin-scanned 121` was
        # read as `bin-scanned 12` with its last digit still on the wire.
        counted = re.search(r"^bin-scanned (\d+)\n", said, re.M)
        if counted:
            break
        time.sleep(0.2)
    else:
        raise Failure("the /bin walk never printed its count.\n"
                      f"--- what arrived ---\n{guest.seen[mark:]}")

    hidden = re.findall(r"^hidden: (\S+)$", said, re.M)
    scanned = int(counted.group(1))

    if scanned < 20:
        raise Failure(
            f"the /bin walk saw {scanned} program(s), so it checked nothing "
            "worth trusting - fs.list is not answering for /bin.\n"
            f"--- what arrived ---\n{said}")

    if hidden:
        raise Failure(
            f"{len(hidden)} of {scanned} program(s) in /bin cannot be run by "
            f"typing their name, because the shell's environment already "
            f"holds that name: {', '.join(hidden)}. A kit that sets a global "
            "does this; a kit is reached with use(\"/Kosmos/Kits/<name>\").")

    #
    # Which kits this image has, and that each one is a table.
    #
    # Without this the lines below cannot tell a missing build from a broken
    # kit, because both end in the same refusal. The move that made these
    # three kits left one `lua_setglobal` behind: `sys.kit("snes")` then
    # returned its own argument, `snes.lua` saw a string, and said the image
    # was not built with SNES=1 - in an image that was. This phase passed it.
    #
    mark = len(guest.seen)
    guest.type('for _, k in ipairs(sys.kit_names()) do '
               'print("kit: " .. k .. " " .. type(sys.kit(k))) end '
               'print("kits" .. "-listed")')
    guest.wait_for("kits-listed", "listed its kits")

    said = guest.seen[mark:].replace("\r", "")
    kits = dict(re.findall(r"^kit: (\S+) (\S+)$", said, re.M))
    broken = sorted(k for k, kind in kits.items() if kind != "table")

    if not kits:
        raise Failure("sys.kit_names() listed no kits at all.\n"
                      f"--- what arrived ---\n{said}")

    if broken:
        raise Failure(
            "sys.kit answered with something other than a table for "
            + ", ".join(f"/Kosmos/Kits/{k} (a {kits[k]})" for k in broken)
            + ". A kit's build function has to leave its table on top of "
            "the stack; one that also sets a global leaves the caller's "
            "argument there instead.")

    for line, name in PROGRAMS_BY_NAME:
        reaches_program(guest, line, name, built=name in kits)

    return 2 + len(PROGRAMS_BY_NAME)


def reaches_program(guest, line, name, built=None):
    """Types `line` at the prompt and fails unless `/Kosmos/Apps/<name>.lua` answered.

    `built` is whether the image lists `/Kosmos/Kits/<name>`. When it does, "this
    image was not built with" is the wrong answer even though it is the
    program's own.

    Its own function so it can be run without the walk above, which fails
    first on the same bug and would otherwise be the only half ever seen
    failing.
    """
    mark = len(guest.seen)
    guest.type(line)

    #
    # **The prompt after this line's echo**, not any prompt after the mark.
    # The mark is taken when the previous command's last words arrive, and
    # its prompt can come after that: a prompt found anywhere past the mark
    # was then the *previous* one, and the check read the program's answer
    # before it had been given - `snes --scale 3` failed in 7 s with only
    # its own echo to show, on 26 September.
    #
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        seen = guest.seen[mark:]
        at = seen.find(line)
        if at >= 0 and PROMPT in seen[at + len(line):]:
            break
        time.sleep(0.2)
    else:
        raise Failure(f"`{line}` at the prompt never came back to it.\n"
                      f"--- what arrived ---\n{guest.seen[mark:]}")

    seen = guest.seen[mark:]
    said = seen[seen.find(line) + len(line):].replace("\r", "")

    if not re.search(rf"^{name}: ", said, re.M):
        raise Failure(
            f"`{line}` at the prompt did not reach /Kosmos/Apps/{name}.lua - "
            f"nothing it printed starts `{name}: `. A `table: 0x...`, or "
            "an `error:` from Lua, means the shell took the line as Lua "
            "because a global of that name exists.\n"
            f"--- what arrived ---\n{said}")

    if built and re.search(rf"^{name}: this image was not built with",
                           said, re.M):
        raise Failure(
            f"`{line}` reached /Kosmos/Apps/{name}.lua, and it said the image was "
            f"not built with it - but this image lists /Kosmos/Kits/{name}, so the "
            "program did not get the kit it asked for.\n"
            f"--- what arrived ---\n{said}")


def _band_changed(width, height, a, b):
    """Did anything in the reserved rows differ between two pictures?

    Only those rows, and that is what makes both phases below sound. The
    kernel console keeps its cursor inside the scroll region - `rows` is
    already RESERVED_ROWS short - so nothing else in the system draws there.
    """
    for y in range(height - RESERVED_PX, height):
        row = y * width * 3

        if a[row:row + width * 3] != b[row:row + width * 3]:
            return True

    return False


def check_status_bar(guest):
    """A detached program still runs, and its drawing still reaches the screen.

    `monitor` redraws the reserved rows once a second from a process of its
    own. Every earlier version of it did not: one drew a single time, one
    redrew only after each typed command, and one counted yields rather than
    seconds - and all three look identical from the serial line, because they
    draw on the framebuffer and say nothing. So it is checked from outside.

    Only the reserved rows are looked at, and that is what makes the check
    sound. The kernel console keeps its cursor inside the scroll region -
    `rows` is already RESERVED_ROWS short - so nothing else in the system
    draws below that line. Any pixel that changes there changed because a
    detached process drew it.

    Scanning the whole screen instead would not work, and the reason is worth
    recording: the cursor blinks twice a second, so on a whole number of
    seconds it is caught in the same phase and contributes nothing, while on
    any other interval it looks exactly like a program drawing. Two pictures
    3.0 seconds apart reported a completely static screen on a system where
    two separate things were moving. 3.3 here for the same reason - it is not
    aligned to the blink or to the monitor's own second.
    """
    guest.type("monitor 30 &")
    time.sleep(2.5)

    width, height, before = parse_ppm(guest.screendump())
    time.sleep(3.3)
    _, _, after = parse_ppm(guest.screendump())

    if not _band_changed(width, height, before, after):
        raise Failure(
            "nothing in the bottom {0} rows changed in 3.3 seconds with "
            "`monitor 30 &` running. Nothing but a detached program draws "
            "there, so either the trailing & is not detaching, or the "
            "program is not redrawing on a clock of its own.".format(
                RESERVED_PX // GLYPH_H)
        )

    return 1


def check_interrupt(guest):
    """Control-C, from the keyboard, stopping a program in the foreground.

    `monitor 30` without a trailing `&` holds the shell for thirty seconds
    while redrawing the reserved rows once a second. Control-C has to end it
    early, and both halves are checked: the rows go still, and the prompt
    comes back.

    Foreground on purpose. Who receives the interrupt is decided by who is
    reading the keyboard, and that turns out to be the right rule by itself:

      * a program in the foreground - the shell is parked in `wait`, not
        reading, so the console hands byte 3 to whoever asks for it, which
        is the program.
      * nothing running - the console is inside `read` for the shell, takes
        the byte itself, and abandons the line, which is what Control-C does
        at a prompt.
      * a program in the background - the shell is at the prompt, so the
        line editor takes it and the background program carries on. Which
        is also correct, and is why this phase does not use `&`.

    Three separate things have to work, and none is visible over serial:
    the driver has to turn a Control press and a C press into byte 3 (the
    terminal does that on the other side of a cable, so Control-C worked
    over serial long before it did anything in the window), the console
    server has to hand it to a program that asks, and the program has to act.
    """
    guest.type("monitor 30")
    time.sleep(2.5)

    width, height, before = parse_ppm(guest.screendump())
    time.sleep(1.6)
    _, _, during = parse_ppm(guest.screendump())

    if not _band_changed(width, height, before, during):
        raise Failure(
            "a foreground `monitor 30` was not drawing at all, so there is "
            "nothing here for Control-C to stop. Check the status bar phase "
            "first - this one cannot mean anything until that passes."
        )

    mark = len(guest.seen)
    guest.sendkey("ctrl-c")
    time.sleep(2.5)                  # the poll is once a second, plus the wipe

    _, _, after_stop = parse_ppm(guest.screendump())
    time.sleep(3.3)
    _, _, later = parse_ppm(guest.screendump())

    if _band_changed(width, height, after_stop, later):
        raise Failure(
            "the reserved rows were still changing 2.5 seconds after "
            "ctrl-c, so `monitor` did not stop. Either the keyboard is not "
            "producing byte 3 for Control-C, or the console server is not "
            "reporting it, or the program is not asking."
        )

    # And the shell has to be usable again. A program that stopped drawing
    # but never returned would pass the check above and leave the system
    # exactly as stuck as before.
    guest.type("")
    deadline = time.monotonic() + 10

    while time.monotonic() < deadline:
        guest._read_available()
        if PROMPT in guest.seen[mark:]:
            break
        time.sleep(0.2)
    else:
        raise Failure(
            "the reserved rows went still after ctrl-c but the prompt never "
            "came back, so the shell is still waiting for a program that "
            "stopped drawing.\n"
            f"--- since the interrupt ---\n{guest.seen[mark:]}"
        )

    return 2


# The hung application's title bar, 0xda3633. Looked for by colour rather
# than by position, because the whole point of the phase below is that the
# position changes.
HUNG_TITLE = (0xda, 0x36, 0x33)


def find_colour_anywhere(width, height, px, want):
    """Where the first pixel of this colour is, scanning top to bottom.

    Every other pixel, both ways: the thing being looked for is a title bar
    three hundred pixels wide and twenty-eight tall, so a step of two cannot
    miss it and the scan is four times cheaper.
    """
    for y in range(0, height, 2):
        for x in range(0, width, 2):
            at = (y * width + x) * 3

            if (px[at], px[at + 1], px[at + 2]) == want:
                return x, y

    return None


def find_colour_in(width, px, box, want):
    """Where the first pixel of this colour is inside `box` (x, y, w, h),
    scanning rows top to bottom and every pixel."""
    x0, y0, w, h = box

    for y in range(y0, y0 + h):
        for x in range(x0, x0 + w):
            at = (y * width + x) * 3

            if (px[at], px[at + 1], px[at + 2]) == want:
                return x, y

    return None


# The chosen row's fill in the gallery's list, `line_soft`. The list's own
# frame is a line of the same colour.
SELECTED = (0x21, 0x26, 0x2d)


def chosen_row(width, px, box):
    """Where the chosen row starts in the list at `box`, inside its frame
    and past its rounded corners, or None."""
    x, y, w, h = box

    return find_colour_in(width, px, (x + 12, y + 2, w - 24, h - 4), SELECTED)


# A window's frame down its sides and along its bottom, `BORDER` in
# `wm.lua`: 4 since 24 September - Diego asked for "some extra chrome to the
# other borders", it was 6 for an afternoon and then "a couple of pixels"
# less; it had been 2.
FRAME = 4

# The Deskbar's height. It is the strip across the top, it is
# tab-coloured, and it is not a window - so anything counting windows
# by their title bars starts below it. 32 and fixed since 22 September
# (`theme.metrics.deskbar`, `roadmap.md` 5v); it was 36.
STRIP_H = 32

# And its icons, `ICON` in deskbar.lua: 24 in the 32-pixel bar, where they
# were 32 in the 36-pixel one.
DESKBAR_ICON = 24

# A menu row, `theme.metrics.row` - the one fixed layout the faces fit
# (`roadmap.md` 5x). `menu_metrics` in `ui.lua` puts two pixels of edge above
# the first row, so row `i` of a menu opened at `y` starts at
# `y + 2 + (i - 1) * MENU_ROW`. The row is `LAYOUT_ROW`, and was a copy of it
# at 24 that stayed 24 when the row became 32 - which is how the direct
# menu phase came to press row 2 for row 3.
MENU_ROW = LAYOUT_ROW

# A separator in a menu is a third of a row (`menu_step` in `ui.lua`,
# `roadmap.md` 6zc), where it had been a whole one. So row `i` of a menu
# opened at `y` starts at `y + 2 + (i - 1 - s) * MENU_ROW + s * MENU_SEP`,
# `s` being how many separators are above it - which the caller knows,
# because it built the menu or read the file that did.
MENU_SEP = MENU_ROW // 3


def menu_row_middle(top, row, separators=0):
    """The middle of row `row`, from one, of a menu whose window is at `top`."""
    return (top + 2 + (row - 1 - separators) * MENU_ROW
            + separators * MENU_SEP + MENU_ROW // 2)


def check_registry(guest):
    """A window manager started a second time is found by name.

    `wm` registers itself in /Running, and a program started with `run` and
    handed nothing else reaches `/Running/wm` by asking the registry for that
    name - which is how `desktop` starts the Tracker. Stopped with
    Control-C, a window manager destroys its endpoint and does not
    unregister, and the registry used to keep the name: the next one was
    filed as `wm2`, a lookup of `wm` was handed an endpoint that had ended,
    and the Tracker died at once with "no such path: /Running/wm" under a
    desktop that was running.

    So this starts a window manager, stops it, and starts another. Each
    time, the program `wm` launches starts a second one with `run` and no
    shares, and that one looks up /Running/wm, calls it, and prints what /Running
    holds.

    **The first start is the control, which is why this phase comes before
    any other that starts a window manager.** Nothing in the registry can be
    stale yet, so the probe has to be answered there; a failure on the
    second start is then the restart's and not the probe's.

    Checked by what the program says rather than by the screen, because
    nothing here opens a window: a lookup that succeeds and an endpoint that
    answers are the whole of the question.
    """
    # The marker is split in the source, so the echo of the line that writes
    # the program cannot be mistaken for the program printing it.
    probe = (
        "local answer, why = fs.send('/Running/wm', { type = 'windows' }) "
        "local said = answer and (answer.ok and 'answered' "
        "or tostring(answer.error)) or tostring(why) "
        "print('registry' .. '-probe: ' .. said .. ' | ' "
        ".. table.concat(fs.list('/Running') or {}, ' ') .. ' |')"
    )
    launcher = (
        "local ok, why = run('/Temporary/probe.lua', '', false) "
        "if not ok then print('registry' .. '-probe: ' .. tostring(why) "
        ".. ' | |') end"
    )

    guest.type("fs.write('/Temporary/probe.lua', %r)" % probe)
    time.sleep(2)
    guest.type("fs.write('/Temporary/viarun.lua', %r)" % launcher)
    time.sleep(2)

    def start_and_probe(which):
        mark = len(guest.seen)
        guest.type("wm /Temporary/viarun.lua")

        deadline = time.monotonic() + 40
        found = None

        while found is None and time.monotonic() < deadline:
            time.sleep(0.3)
            guest._read_available()
            found = re.search(r"registry-probe: ([^\n|]*)\|([^\n|]*)\|",
                              guest.seen[mark:])

        if found is None:
            raise Failure(
                f"the {which} window manager started, and the program run "
                "under it never said what it found at /Running/wm.\n"
                "--- what the guest said ---\n" + guest.seen[mark:][-800:])

        # Back to the shell, the way every phase here ends.
        stop = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()

        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if PROMPT in guest.seen[stop:]:
                break

            time.sleep(0.3)
        else:
            raise Failure(f"Control-C did not get the screen back from the "
                          f"{which} window manager.")

        return found.group(1).strip(), found.group(2).split()

    said, names = start_and_probe("first")

    if said != "answered":
        raise Failure(
            "under the first window manager of this boot, a program started "
            f"with `run` could not reach it through /Running/wm: {said}. /Running "
            f"held {names}. Nothing in the registry can be stale yet, so the "
            "lookup or the probe is what broke, not a restart.")

    said, names = start_and_probe("second")

    if said != "answered":
        raise Failure(
            "under a second window manager, a program started with `run` "
            f"could not reach it through /Running/wm: {said}. /Running held {names}. "
            "The registry is handing out a name whose holder has ended.")

    # The window manager's names only: system servers register there too -
    # `llm` since `docs/xavier.md` X3 - and are not what this is about.
    if [n for n in names if n.lower().startswith("wm")] != ["wm"]:
        raise Failure(
            f"/Running held {names} under the second window manager, where `wm` "
            "alone belongs. The first one's name was kept after it ended, so "
            "the second was registered under another.")

    return 3


def check_context(guest):
    """The right button reaches an application, and presses nothing.

    Both pointer drivers have always reported the right button - `hal.h` says
    bit 0 left, bit 1 right - and everything above the HAL threw it away: the
    window manager masked `buttons & 1` and the `mouse` event it posted
    carried no button at all.

    **The danger in delivering it is that a program which has never heard of
    one reads it as a left press and acts on it.** Paint would draw with it
    and Quake would fire. So a right press goes
    only to a window that said it understands `button`, `ui.lua` says so for
    every window it opens, and the kit drops what no view claimed - see
    `handlers.open` in `wm.lua`.

    The probe is one window with both halves, because the interesting claim
    is about the two together: a button to press, and an `on_context`. A
    right press on the button has to reach `on_context` and leave the button
    alone, and a left press on the same pixel has to press it. Checked by
    what the program prints rather than by the screen, because "the button
    was not pressed" is not a picture.
    """
    # Split in the source so the echo of the line that writes the program
    # cannot be mistaken for the program printing it.
    probe = (
        'local ui = use("/Kosmos/Libraries/ui.lua") '
        'local win = ui.window{ title = "Context", w = 300, h = 160, '
        'x = 200, y = 200 } '
        'win:add(ui.button{ x = 20, y = 40, w = 120, text = "Press", '
        'on_click = function() print("ctx" .. "-probe: pressed") end }) '
        'function win:on_context(x, y) '
        'print("ctx" .. "-probe: context at " .. x .. "," .. y) '
        'return true end '
        'print("ctx" .. "-probe: at " .. win.origin_x .. "," .. (win.origin_y + (win.head_h or 0))) '
        'win:run()'
    )

    guest.type("fs.write('/Temporary/ctxprobe.lua', %r)" % probe)
    time.sleep(2)

    mark = len(guest.seen)
    guest.type("wm /Temporary/ctxprobe.lua")

    deadline = time.monotonic() + 40
    where = None

    while where is None and time.monotonic() < deadline:
        time.sleep(0.3)
        guest._read_available()
        where = re.search(r"ctx-probe: at (\d+),(\d+)", guest.seen[mark:])

    if where is None:
        raise Failure(
            "the window manager started and the probe never said where its "
            "window went.\n--- what the guest said ---\n"
            + guest.seen[mark:][-800:])

    ox, oy = int(where.group(1)), int(where.group(2))
    width, height, _ = parse_ppm(guest.screendump())

    # The button is at 20,40 inside the window and is 120 wide; `ui.button`
    # gives it the font's height plus ten. Its middle, in screen pixels.
    bx, by = ox + 20 + 60, oy + 40 + 13

    def press(button):
        guest.mouse_to(*_to_tablet(bx, by, width, height))
        time.sleep(0.4)
        guest.mouse_button(True, button)
        time.sleep(0.4)
        guest.mouse_button(False, button)
        time.sleep(0.8)
        guest._read_available()

    checks = 0

    # 1 and 2. A right press does not press, and reaches on_context.
    #
    # **Pressed first, and the order is not arbitrary.** Both are wrong when
    # a right press is routed like a left one, and "it pressed the button" is
    # the sentence that says what happened; "on_context never fired" is a
    # symptom of it and sends the reader to the wrong half of the system.
    # Asking the other way round is what this did first, and the negative
    # control below caught it reporting the wrong one - the guest had printed
    # `ctx-probe: pressed` and the failure never mentioned it.
    at_right = len(guest.seen)
    press("right")
    said = guest.seen[at_right:]

    if "ctx-probe: pressed" in said:
        raise Failure(
            "a right press on the probe's button *pressed* it. That is the "
            "whole failure this is here to catch: a right press routed like "
            "a left one draws in Paint and fires in Quake. `dispatch_mouse` "
            "in `ui.lua` has to take `button == \"right\"` out of the normal "
            "path before any widget sees it.\n"
            "--- what the guest said ---\n" + said[-800:])

    checks += 1

    if not re.search(r"ctx-probe: context at \d+,\d+", said):
        raise Failure(
            "a right press on the probe's button never reached its "
            "`on_context`, and did not press it either - so nothing arrived "
            "at all. The window manager sends one only to a window that says "
            "it understands `button`, and `ui.lua` says so for every window "
            "it opens, so either the button never came from the driver or "
            "`wm.lua` dropped it.\n"
            "--- what the guest said ---\n" + said[-800:])

    checks += 1

    # 3. And the left button still does what it always did.
    at_left = len(guest.seen)
    press("left")

    if "ctx-probe: pressed" not in guest.seen[at_left:]:
        raise Failure(
            "a left press on the probe's button no longer presses it, so "
            "adding the right button broke the one that worked.\n"
            "--- what the guest said ---\n" + guest.seen[at_left:][-800:])

    checks += 1

    # Back to the shell, the way every phase here ends.
    stop = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[stop:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back from the probe.")

    return checks



def check_preferences(guest):
    """Preferences: the sidebar picks a page, and the page changes.

    One window drawn from `user/lib/settings.lua` - every row on every page
    comes out of that list, so this phase is really asking whether the list
    reaches the screen at all.

    **What it checks is that the content changes**, not that the highlight
    moves. A sidebar whose selection bar slides down while the right-hand
    side stays put is exactly the bug this application can have and nothing
    else would: the list works, the page is rebuilt, and the rebuild draws
    the same thing because the category never reached it. Comparing the two
    pictures over the content area alone catches that; comparing the
    selection would not.

    Driven from the keyboard, like every other phase here. The sidebar is
    the first focusable thing in the window, so Down moves it.
    """
    guest.type("wm preferences")

    # Through `settle` rather than a bare `screendump`, which is the
    # harness's own idiom: the monitor answers a dump and a key on one
    # socket, and a dump asked for immediately after another can come back
    # as nothing at all. `settle` retries until the picture parses.
    def picture(what):
        """A parsed screendump, retried.

        The monitor answers keys and pictures on one socket and a dump can
        come back empty; `settle` does not catch that, because every other
        phase asks for one only when the screen has already been still for a
        while. This one asks right after a burst of keys.
        """
        for _ in range(12):
            try:
                return parse_ppm(guest.screendump())
            except Failure:
                time.sleep(0.5)

        raise Failure("no picture of Preferences: " + what)

    #
    # **Its own wait, rather than `started`.** `started` and `settle` both
    # call `parse_ppm` without catching it, so a dump that comes back empty
    # - which the monitor does, sharing one socket with the keys - ends the
    # phase instead of being retried. Every other phase asks for a picture
    # only when the screen has been still for a while; this one asks right
    # after typing, and again right after a burst of keys.
    #
    deadline = time.monotonic() + 30
    width = height = 0
    px = b""

    while time.monotonic() < deadline:
        width, height, px = picture("when it opened")

        if windows_on(guest) >= 1:
            break

        time.sleep(0.4)
    else:
        raise Failure("Preferences never put a window on the screen.")


    # Where the window is: where the window manager says it put it. This
    # found the only tab-coloured run on the screen until there were no tabs
    # (one window chrome, 7 October); the region below is the one it read
    # then - its header's band and the page under it - measured from the
    # tab's corner, which was 4 left of the window and 26 above it.
    placed = re.search(r"wm: window Preferences at (-?\d+),(-?\d+) ", guest.seen)

    check = []

    if placed is None:
        raise Failure("Preferences opened no window the window manager said.")

    wx, wy = int(placed.group(1)) - 4, int(placed.group(2)) - 26

    # The content area: right of the sidebar, below the title bar. Numbers
    # from the application's own SIDE and the window's size, kept here so a
    # layout change has to be agreed with rather than silently tracked.
    x0, y0 = wx + 230, wy + 60
    x1, y1 = wx + 760, wy + 400

    def content(px_):
        """A histogram of the content area, which is enough to say whether
        the page is the same page - and cheap, where comparing pixel by
        pixel would fail on a cursor or a one-pixel scroll.

        Indexed straight into the pixels: `pixel_reader` takes a whole
        screendump and parses it again, and this already has the parsed
        bytes."""
        seen = {}

        for y in range(y0, min(y1, height), 3):
            base = y * width * 3

            for x in range(x0, min(x1, width), 3):
                at = base + x * 3
                c = bytes(px_[at:at + 3])
                seen[c] = seen.get(c, 0) + 1

        return seen

    before = content(px)

    # Down the sidebar. The list has the focus when the window opens, so no
    # Tab is needed; five presses clears the gap rows and lands well away
    # from where it started.
    # A pause between them, as every other phase here does: the monitor
    # answers keys and pictures on one socket, and a burst with no gap both
    # loses presses and collides with the dump that follows.
    for _ in range(5):
        guest.sendkey("down")
        time.sleep(0.3)

    time.sleep(1.5)

    width2, height2, px2 = picture("after moving down the sidebar")
    after = content(px2)

    same = sum(min(before.get(c, 0), after.get(c, 0))
               for c in set(before) | set(after))
    total = max(sum(before.values()), 1)

    check.append((
        same < total * 0.92,
        "the content beside the sidebar is %d%% the same after moving down "
        "five categories, so the page did not change. The selection can move "
        "while the page does not: the list works, the rebuild runs, and the "
        "category never reaches it." % (100 * same // total)))

    #
    # **And that choosing a look changes the machine.**
    #
    # Diego, on the ThinkCentre M700 running 0.10.146: *"the preferences
    # pane that is usable but does nothing to the system"*. He was right,
    # and the phase above could not have seen it: it asks whether the page
    # changes when the category does, which was always true. Every *choice*
    # in the window stored a value and returned - `control_for`'s dropdown
    # never called `live` at all - so the look was written to
    # `/Home/Preferences/appearance` and the desktop went on wearing the old one until
    # the next boot.
    #
    # The look is the right one to drive, because it is the loudest: a
    # palette reaches every window and the desktop behind them, so "did
    # anything happen" is a question about the whole screen rather than
    # about one control's pixels.
    #
    # Driven by the keyboard alone: the swatches take the arrows, which is
    # what a person trying looks would reach for.
    #
    # **Back to Appearance first**, because the check above left the sidebar
    # five categories down and the page with it. The first version of this
    # did not, tabbed into whatever control that page happened to start
    # with, and opened a four-item menu 72 pixels wide - the Scale, on
    # Displays. A control answering is not evidence that the right one did.
    #
    for _ in range(6):
        guest.sendkey("up")
        time.sleep(0.25)

    time.sleep(1.0)
    mark = len(guest.seen)

    # One Tab from the sidebar is the Theme row's swatches: the sidebar holds
    # the focus when the window opens, and the swatches are the first control
    # the Appearance page adds. Right chooses the next look along, as the
    # sidebar's arrows choose a category - `docs/preferences.html` draws the
    # look as swatches, and it was a dropdown for one version.
    def whole(px_, w_, h_):
        """A histogram of the whole screen. A look reaches the desk, every
        window's tab and every window's inside, so this is the measurement
        that matches the claim - where one sampled pixel would be asking
        whether one thing happened to change."""
        seen = {}

        for y in range(0, h_, 6):
            base = y * w_ * 3

            for x in range(0, w_, 6):
                at = base + x * 3
                c = bytes(px_[at:at + 3])
                seen[c] = seen.get(c, 0) + 1

        return seen

    guest.sendkey("tab")
    time.sleep(0.4)

    w0, h0, px0 = picture("before the look was changed")
    looked = whole(px0, w0, h0)

    guest.sendkey("right")

    def changed(w_, h_, px_):
        now = whole(px_, w_, h_)
        same = sum(min(looked.get(c, 0), now.get(c, 0))
                   for c in set(looked) | set(now))
        total = max(sum(looked.values()), 1)

        return True if same < total * 0.90 else None

    try:
        settle(guest, changed,
               "the screen is the same after the next look was chosen in "
               "Preferences, so the choice was stored and never applied. A "
               "`theme` request reaches the desk, every window's tab and "
               "every window's inside; the swatches have to send one as well "
               "as write the file.", seconds=15)
        check.append((True, ""))
    except Failure as e:
        check.append((False, str(e)))

    # And the manager said so, which is what a person reads on a machine with
    # no harness (`log`).
    guest._read_available()
    check.append((
        "wm: theme applied" in guest.seen[mark:],
        "the window manager applied a palette and said nothing about "
        "it. `handlers.theme` answers a person's press, and a look that "
        "was chosen has to read differently in the log from one that "
        "was never sent - which is exactly what could not be told apart "
        "on the M700."))

    stop_desktop(guest)

    #
    # **The look this phase chose is this phase's, not the next one's.**
    #
    # It writes `/Home/Preferences/appearance` through Preferences, exactly as a person
    # would, so the desktop that starts after this one wears Endeavour - and
    # every phase after it counts windows by the tab colour it was written
    # against and finds none. Two suites failed that way on the first full
    # run, in phases that have nothing to do with Preferences.
    #
    # The same tidy-up Log View does after choosing a text size, and for the
    # same reason: a phase that changes a setting owns putting it back.
    #
    guest.type(appearance() + ' print("preferences" .. "-restored")')
    guest.wait_for("preferences-restored",
                   "put the harness's own palette and faces back")

    failed = [why for ok, why in check if not ok]

    for why in failed:
        print("FAIL: " + why)

    return len(check) - len(failed) if not failed else -len(failed)


def gallery_layout(guest, mark, seconds=30):
    """What `gallery.lua` says about itself: its size, where its list is and
    the centres of its two buttons and its field, in points inside the
    window.

    **Read rather than copied.** The phases that drive the gallery each held
    its layout as numbers - a list at 16,172, rows 16 apart, a status line
    at 296 - and when the gallery was redrawn to `docs/apps.html` those
    numbers were four copies of a window that no longer existed.
    """
    deadline = time.monotonic() + seconds
    pattern = (r"gallery: (\d+)x(\d+), list at (\d+),(\d+) (\d+)x(\d+), "
               r"buttons at (\d+),(\d+) (\d+),(\d+), field at (\d+),(\d+), "
               r"status at (\d+),(\d+) (\d+)x(\d+)")

    while time.monotonic() < deadline:
        guest._read_available()
        # Only whole lines: one still arriving can match short
        # (testing.md 18.939).
        text = guest.seen[mark:]
        m = re.search(pattern, text[:text.rfind("\n") + 1])

        if m:
            v = [int(g) for g in m.groups()]
            return {"size": (v[0], v[1]), "list": tuple(v[2:6]),
                    "press": (v[6], v[7]), "verb": (v[8], v[9]),
                    "field": (v[10], v[11]), "status": tuple(v[12:16])}

        time.sleep(0.3)

    raise Failure("the gallery never said where its controls are:\n"
                  + guest.seen[mark:][-800:])


def check_app_menu(guest, width, height, mark):
    """The application menu as the guidelines draw it (`docs/hig.md` section
    4, agreed 4 December 2026), on the gallery, whose dots open one of each
    of its pieces: tiles, a group under a heading, a tick, a submenu, a value
    stepped in place, a footer.

    - It opens under the dots, its rows 32 and its panel at least 300 wide.
    - Level's + steps the value twice with the menu staying open between:
      a value changes in place (4.4).
    - The arrows and Return choose from the keyboard (4.5): Down twice from
      nothing lit is the second tile, First, which selects the list's first
      row and says so.

    The gallery sits at 60,90 under the harness's window manager.
    """
    m = re.search(r"gallery: dots at (\d+),(\d+)", guest.seen[mark:])

    if not m:
        raise Failure("the gallery never said where its dots are.")

    dx, dy = 60 + int(m.group(1)), 90 + int(m.group(2))

    def click(x, y):
        guest.mouse_to(*_to_tablet(x, y, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)

    at = len(guest.seen)
    click(dx, dy)
    menu = guest.wait_for_line("ui: gallery's menu, rows of ", "the application menu", at)
    m = re.match(r"(\d+), (\d+) wide at (-?\d+),(-?\d+)", menu)

    if not m or int(m.group(1)) != 32 or int(m.group(2)) < 300:
        raise Failure("the gallery's dots opened no menu of 32-pixel rows at "
                      f"least 300 wide: it said {menu!r}. `hig.md` 4.3.")

    _, mw, mx, my = (int(g) for g in m.groups())

    #
    # Level is the fourth row of the group under Controls: below the tiles
    # (8 of padding, 58, 8) and the heading (28), each row 32. Its + is the
    # last thing on the right, 26 round, `MENU_PAD + 4` in from the edge.
    #
    level_y = my + 8 + 58 + 8 + 28 + 32 * 3 + 16
    plus_x = mx + mw - 12 - 13

    for want in (70, 80):
        at = len(guest.seen)
        click(plus_x, level_y)
        guest.wait_for_line("gallery: level %d" % want,
                            "Level's + stepping to %d with the menu open" % want, at)

    #
    # From the keyboard: Escape closes it, and the dots open it again with
    # nothing lit - the pointer is on the dots, not in the menu - so Down,
    # Down, Return is the second tile. Left open after the + it would start
    # from Level, and two Downs from there are the footer's Preferences.
    #
    guest.sendkey("esc")
    time.sleep(0.5)
    at = len(guest.seen)
    click(dx, dy)
    guest.wait_for_line("ui: gallery's menu, rows of ", "the menu opened again", at)
    at = len(guest.seen)
    guest.sendkey("down")
    time.sleep(0.3)
    guest.sendkey("down")
    time.sleep(0.3)
    guest.sendkey("ret")
    guest.wait_for_line("gallery: said Chose Threads",
                        "First chosen from the keyboard", at)

    return 3


def check_widgets(guest):
    """The UI kit, driven from the keyboard.

    Opens the gallery under the window manager and works every control:
    presses a button, ticks a checkbox, types into a field, moves a list
    with the arrows and selects. Then reads the status label back off the
    screen - by finding the list's selection bar, which only lands where it
    lands if the arrows arrived.

    This is the phase that caught the design error worth having. The window
    manager originally took Tab for "next window" and the arrows for "move
    the window", and with the gallery on screen it was immediately obvious
    that a manager holding those keys has decided no application may have a
    second control. There is one reserved key now and it introduces a
    command.

    Before the window-drag phase, which needs the desktop to itself.
    """
    mark = len(guest.seen)
    mark_gallery = mark
    guest.type("wm gallery")
    started(guest)
    laid = gallery_layout(guest, mark)
    lx, ly, lw, lh = laid["list"]

    width, height, px = parse_ppm(guest.screendump())
    box = (60 + lx, 90 + ly, lw, lh)
    before = chosen_row(width, px, box)

    if before is None:
        raise Failure(
            "the gallery's list has no selection bar on screen, so either "
            "the window never opened or the kit did not draw it."
        )

    #
    # **The list's scrollbar is the pill** (`roadmap.md` 6u) - Diego, 27
    # September: "Let's just have 1 scrollbars style go all the os", "pill".
    # It was a raised thumb with four ridges in this, the harness's `dark`
    # look, and a pill only in the flat ones; the tab's colour it wore from
    # 22 to 24 September is long gone and stays gone. The gallery's list is
    # five items in three rows, so it has a bar: 6 across, 5 in from the
    # list's right edge (`ui.lua`, `draw_scrollbar`). Down its middle column
    # the colour differs from the list's ground beside it for sixteen rows
    # at least, and nowhere in the strip is the raised face, a ridge, or the
    # title bar's yellow. **Control**: the trough and ridged thumb put back -
    # the ridges and the face are found.
    #
    list_x, list_y = 60 + lx, 90 + ly
    RAISED, LIT, DARK = (0x21, 0x26, 0x2d), (0x42, 0x4a, 0x55), (0x05, 0x08, 0x0c)
    yellow = face = ridges = pill = 0

    def colour(x, y):
        at = (y * width + x) * 3
        return (px[at], px[at + 1], px[at + 2])

    # Inside the list's frame, which is a line of the raised face's colour.
    for y in range(list_y + 4, list_y + lh - 5):
        for x in range(list_x + lw - 18, list_x + lw - 4):
            p = colour(x, y)

            if p == TAB:
                yellow += 1
            elif p == RAISED:
                face += 1
            elif p == LIT and colour(x, y + 1) == DARK:
                ridges += 1

        if colour(list_x + lw - 8, y) != colour(list_x + lw - 14, y):
            pill += 1

    if yellow or face or ridges or pill < 16:
        raise Failure(
            f"the gallery's scrollbar has {pill} rows of pill, {face} pixels of "
            f"the raised face, {ridges} of ridge and {yellow} of the tab's "
            "yellow - wanted the pill, sixteen rows or more, and nothing of "
            "the trough and ridged thumb it replaced."
        )

    def send(data, wait=0.4):
        guest.proc.stdin.write(data)
        guest.proc.stdin.flush()
        time.sleep(wait)

    #
    # The card's order, from the first button: the verb, the switch, the
    # tick, the choice, the level and the field. A space on the choice
    # would open its menu, so it is passed over rather than pressed.
    #
    send(b"\t\t")            # past both buttons, to the switch
    send(b" ")                # flip it
    send(b"\t")               # to the tick
    send(b" ")                # tick it
    send(b"\t\t\t")          # past the choice and the level, to the field
    send(b" edited")

    #
    # The list is focused by clicking it, not by tabbing to it.
    #
    # Tabbing there worked and was occasionally a row short in a long run,
    # because it depends on this phase's idea of the focus order matching
    # the gallery's - five controls, in the order they were added, with the
    # focus starting on the first. Any of those changing makes this phase
    # fail somewhere unrelated to what it is about.
    #
    # A click puts the focus where the click is. Tab is still being tested,
    # by everything above this line.
    #
    guest.mouse_to(*_to_tablet(list_x + 60, list_y + 8, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)
    time.sleep(0.6)

    width, height, px = parse_ppm(guest.screendump())
    bar_before = chosen_row(width, px, box)

    #
    # One arrow at a time, and *waited for* rather than slept after.
    #
    # A fixed pause here was flaky in a full run and never standalone, which
    # is the signature of a harness that is racing rather than a system that
    # is broken: an application blocks for up to a second between events, so
    # how long a keystroke takes to show up depends on where in that second
    # it arrived. Watching for the result removes the guess.
    #
    #
    # Real key presses, through QEMU's input plumbing into the virtio
    # keyboard - not escape sequences down the serial line.
    #
    # This is the difference that hid a real bug. An arrow over a cable is
    # three bytes because that is what a terminal sends; on a keyboard it is
    # a single keycode with no character at all, and the driver's keymap has
    # one byte per code, so `keymap_plain[108]` was zero and arrows produced
    # nothing. They worked over serial and did nothing in the window, and
    # every check here typed over serial.
    #
    for step in (1, 2):
        guest.sendkey("down")
        time.sleep(0.2)

        #
        # Twenty-five seconds, which sounds absurd for a keystroke and is
        # not: another process may be polling the console for Control-C
        # between this one and the desktop, and the desktop itself sleeps a
        # tick a pass. Ten seconds was enough almost always, which is the
        # worst amount to be enough.
        #
        deadline = time.monotonic() + 25

        while time.monotonic() < deadline:
            width, height, px = parse_ppm(guest.screendump())
            after = chosen_row(width, px, box)

            if after is not None and after[1] - bar_before[1] >= step * LAYOUT_ROW:
                break

            time.sleep(0.3)
        else:
            raise Failure(
                f"down arrow {step} never moved the list's selection "
                f"({bar_before} then {after}). The list had been clicked, so "
                "it had the focus; the key is not arriving."
            )

    send(b"\r", 1.0)

    rows = (after[1] - bar_before[1]) / float(LAYOUT_ROW)

    if abs(rows - 2) > 0.5:
        raise Failure(
            f"two down arrows moved the list's selection {rows:.1f} rows "
            f"rather than 2 ({bar_before} then {after})."
        )

    menu_checks = check_app_menu(guest, width, height, mark_gallery)

    # Hand the screen back, or the next phase types its command at a shell
    # that is still blocked waiting for this window manager to finish.
    mark = len(guest.seen)
    send(STOP_DESKTOP, 2.0)

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        #
        # With what the guest said, because this sentence alone is every
        # cause at once: a window manager that never saw the byte, one that
        # saw it and did not finish, and a shell that came back and printed
        # nothing. It failed once in a full run and passed on its own, and
        # the next time it fails the transcript is the only way to tell.
        #
        raise Failure(
            "Control-C did not get the screen back from the window manager, "
            "so the shell is still waiting for it.\n"
            "--- what the guest said after Control-C ---\n"
            + (guest.seen[mark:][-3000:] or "(nothing at all)")
            + "\n--- and just before it ---\n"
            + guest.seen[max(0, mark - 1500):mark]
        )

    return 2 + menu_checks


# The focused window's tab, 0xffc700.
TAB = (0xff, 0xc7, 0x00)

# How far a pixel may sit from a tab colour and still be that tab.
#
# **Zero until the chrome stopped being flat.** These three functions each
# tested a pixel with `== TAB`, which was exactly right while a title bar was
# one colour, and became wrong the moment `theme.chrome` gave it a gradient:
# the bar now runs from the base colour lifted 13 counts to the base dropped
# 9, so the row that is *exactly* TAB is one row out of twenty and may not
# exist at all once the ends clamp. `count_windows` needs a run of 40 such
# pixels and found none, so a screen with three windows on it counted zero.
#
# 20 rather than 13 because the ramp's ends clamp per channel and the
# arithmetic rounds, and well under the distance to any other colour that
# appears in a run this long.
TAB_TOL = 20


def is_tab(px, at, base=TAB):
    """Whether the pixel at byte offset `at` belongs to a tab of `base`."""
    return (abs(px[at]     - base[0]) <= TAB_TOL
            and abs(px[at + 1] - base[1]) <= TAB_TOL
            and abs(px[at + 2] - base[2]) <= TAB_TOL)


def check_default_look(guest, ask_wm):
    """**What a machine nobody has told looks like**, which since 19
    September is IBM Plex (`docs/styleguide.html`, roadmap 5).

    Run before the harness pins the bitmap faces its own rows were measured
    against - so this is the only place the default can be checked, and
    without it the pin would hide a face that had stopped loading.

    **The first version of this check could not fail, and the desktop it
    passed on was visibly broken.** It read `theme.fonts` - the constants in
    the file it had just loaded - and compared them with themselves, then
    measured three strings in a console process where nothing had ever
    loaded a face, so every width came back from the bitmap and the "it
    drew" check was `48 > 0`. It passed on the build whose screenshot shows
    menu titles overlapping and every button clipped.

    So three things, and the first two are the ones that bite:

    - **What the window manager holds**, which it is asked for rather than
      told: its `theme` reply carries `held`, the faces it actually loaded,
      beside `fonts`, the ones it hands to applications. That process draws
      the text of every ordinary window, so a desktop holding the bitmap
      while advertising Plex lays out in one face and paints in the other -
      which is exactly what `load_appearance` did, applying a saved font
      table when there was none to apply.
    - **That the face is proportional once loaded**, measured as the
      difference between ten narrow letters and ten wide ones. A face that
      failed to parse leaves the bitmap, where both are eighty pixels.
    - That the roles in the file say what the style guide says.
    """
    checks = 0
    program = (
        "local theme = use('/Kosmos/Libraries/theme.lua') "
        "local f = theme.fonts "
        "local ok = {} "
        "for _, r in ipairs { 'ui', 'title', 'text', 'mono' } do "
        "ok[#ok + 1] = gfx.use_font(f[r].font, f[r].px, r) and 'y' or 'n' end "
        "local thin = gfx.measure('iiiiiiiiii', 'ui') "
        "local wide = gfx.measure('MMMMMMMMMM', 'ui') "
        "local r = (%s) and fs.send('/Running/wm', { type = 'theme' }) or {} "
        "local held = {} "
        "for _, role in ipairs { 'ui', 'title', 'text', 'mono' } do "
        "local h = (r.held or {})[role] "
        "held[#held + 1] = role .. '=' .. "
        "(h and (h.font .. '/' .. h.px) or 'none') end "
        "print('look' .. ': ' .. f.ui.font .. ' ' .. f.ui.px .. ' ' .. "
        "f.title.font .. ' ' .. f.title.px .. ' ' .. f.mono.font .. ' ' .. "
        "f.mono.px .. ' ' .. table.concat(ok) .. ' ' .. thin .. ' ' .. wide "
        ".. ' ' .. table.concat(held, ' ') .. ' why=' .. tostring(r.held_why)) "
        "print('look' .. '-said')"
    ) % ("true" if ask_wm else "false")

    mark = len(guest.seen)
    guest.type("fs.write('/Temporary/look.lua', %r)" % program)

    # **Under `wm`, because half of what is asked is a question only the
    # window manager can answer** - and it has to be a desktop with nothing
    # saved, which is this phase and no other: the pin below gives every
    # later desktop a font table to load, and a window manager that loads
    # what it was given is exactly the bug this cannot see.
    guest.type("wm /Temporary/look.lua" if ask_wm else "./ramfs/look.lua")
    # Waited for the marker *after* the line, not for the line itself: the
    # line arrives from QEMU in pieces, and reading it the instant its first
    # characters land gives "ibmplexsans 14 ibm". `run_media.py` has the same
    # lesson written down; this is the second time it has been learned.
    guest.wait_for("look-said", "report the default faces")

    line = guest.seen[mark:].split("look: ", 1)[1].split("\n")[0].strip()
    parts = line.split()

    if len(parts) < 14:
        raise Failure("the default faces came back as %r" % line)

    ui, ui_px, title, title_px, mono, mono_px = parts[0:6]
    loaded, thin, wide = parts[6], int(parts[7]), int(parts[8])

    # 18 since 24 September: Diego, with a menu open, "push the regular
    # font up a point or two as toy see items in menus look small compared
    # to the height of the selection" (`roadmap.md` 5zz). It was 16 from 22
    # September, "the default font size for regular and widgets is 16".
    if ui != "ibmplexsans" or ui_px != "18":
        raise Failure("the widgets' face is %s %s, not ibmplexsans 18" % (ui, ui_px))

    checks += 1

    # The title at the mockups' 14 semibold, which is 18 here (`roadmap.md`
    # 5zp). It was Plex Sans Condensed at 14 until 0.10.146 - 10.8 as CSS,
    # below everything around it. Diego: "the window tab font is really
    # small if you compare it with the mockups".
    if title != "ibmplexsans-semibold" or title_px != "18":
        raise Failure("a title's face is %s %s, not ibmplexsans-semibold 18"
                      % (title, title_px))

    checks += 1

    if mono != "ibmplexmono" or mono_px != "16":
        raise Failure("the terminal's face is %s %s, not ibmplexmono 16"
                      % (mono, mono_px))

    checks += 1

    if loaded != "yyyy":
        raise Failure("a default face would not load: %s for ui/title/text/mono"
                      % loaded)

    checks += 1

    if wide <= thin:
        raise Failure("ten M's measure %d and ten i's %d, so the widgets' face "
                      "is not proportional - it fell back to the bitmap"
                      % (wide, thin))

    checks += 1

    # What the desktop itself holds, which is what its windows are drawn in.
    if not ask_wm:
        return checks

    held = dict(part.split("=", 1) for part in parts[9:13])
    why = parts[13].split("=", 1)[1]

    for role, want in (("ui", "ibmplexsans/18"),
                       ("title", "ibmplexsans-semibold/18"),
                       ("text", "ibmplexsans/18"),
                       ("mono", "ibmplexmono/16")):
        if held.get(role) != want:
            raise Failure(
                "the window manager draws %s in %s, not %s%s - so every "
                "window it draws for is measured in one face and painted in "
                "another"
                % (role, held.get(role), want,
                   "" if why == "nil" else " (" + why + ")"))

        checks += 1

    return checks


def check_text_size(guest):
    """A window with a heading larger than the desktop's own text.

    `ui.md` said outright that a window drawing through commands "cannot have
    a heading at 28 pixels and a paragraph at 16 on the same screen", because
    a text command carried a role - one of four sizes chosen in Appearance -
    and nothing else. Music's design wants a large title, and Diego chose a
    size the kit carries over a window drawing its own pixels, so that every
    application restyled after Music gets it for nothing.

    **A TrueType face first, and that is not incidental.** The default face
    for every role is the bitmap, which exists at one size; asking it for 28
    pixels can only fall back, and both lines would come out identical - a
    check that measures nothing and passes. So this chooses a scalable face,
    the way the log view phase does, and only then asks for the size.

    What is measured is the consequence on the screen rather than a reply: the
    rows of ink each line puts down. The line asked for at 28 has to be taller
    than the line drawn at the role's own size. A compositor that ignored the
    size, or resolved it against a face index that means nothing in its own
    process - which is what sending a face number rather than a size would
    have done - draws both the same and fails here.
    """
    guest.type('fs.write("/Home/Preferences/appearance", { fonts = { '
               'ui = { font = "ibmplexmono", px = 20 }, '
               'mono = { font = "ibmplexmono", px = 20 } } }) '
               'print("sized-font" .. "-ready")')
    guest.wait_for("sized-font-ready", "chose a scalable face for the widgets")

    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local w = ui.window{ title = 'Sized', w = 320, h = 150, "
        "x = 760, y = 130 } "
        "if not w then return end "
        "local v = ui.view{ x = 0, y = 0, w = 320, h = 150 } "
        "function v:draw(gc) "
        "gc:fill(0, 0, 320, 150, 0xff000000) "
        "gc:text(12, 24, 'HHHH', 0xffffffff, nil, 'ui') "
        "gc:text(12, 96, 'HHHH', 0xffffffff, nil, 'ui', 28) "
        "end "
        "w:add(v) w:run()"
    )

    guest.type("fs.write('/Temporary/sized.lua', %r)" % program)
    guest.type("wm sized,/Temporary/sized.lua")

    mark = len(guest.seen)
    placed, deadline = None, time.monotonic() + 40

    while placed is None and time.monotonic() < deadline:
        found = re.search(r"wm: window Sized at (\d+),(\d+) (\d+)x(\d+)",
                          guest.seen)
        if found:
            placed = tuple(int(v) for v in found.groups())
        time.sleep(0.3)

    if placed is None:
        raise Failure("the window that draws two sizes never opened:\n"
                      + guest.seen[mark:][-900:])

    wx, wy, ww, wh = placed
    # What it draws begins under the kit's header (one chrome, 7 October).
    wy, wh = wy + KIT_HEAD, wh - KIT_HEAD
    time.sleep(2.0)
    width, height, px = parse_ppm(guest.screendump())

    def ink_runs(top, bottom):
        """Each block of consecutive rows that has ink in it: (first, height).

        **Blocks rather than a count per band**, and the difference is what
        made the first version of this check worthless. Counting inked rows
        in a band above and a band below passed with the size resolution
        removed: the window has a few rows of chrome near its bottom edge,
        and three of those plus a small line out-counted the small line
        alone. A block is the line itself, so its height is the letters'
        height and nothing else can pad it.

        Specks of one or two rows are left out for the same reason.
        """
        runs, start = [], None

        for dy in range(top, bottom):
            y = wy + dy
            lit = 0

            if 0 <= y < height:
                for x in range(wx, min(wx + ww, width)):
                    o = (y * width + x) * 3

                    if px[o] > 200 and px[o + 1] > 200 and px[o + 2] > 200:
                        lit += 1

                        if lit >= 2:
                            break

            if lit >= 2:
                if start is None:
                    start = dy
            elif start is not None:
                runs.append((start, dy - start))
                start = None

        if start is not None:
            runs.append((start, bottom - start))

        return [r for r in runs if r[1] >= 3]

    runs = ink_runs(0, min(wh, 130))

    if len(runs) < 2:
        raise Failure(
            f"the window drew {len(runs)} block(s) of text where two were "
            f"asked for, at {runs}. One of the lines is not on screen."
        )

    small, large = runs[0][1], runs[1][1]

    if large <= small + 2:
        raise Failure(
            f"the line asked for at 28 pixels is {large} rows tall and the "
            f"line at the role's size is {small}, so the size the command "
            f"carried changed nothing that shows. The blocks found: {runs}."
        )

    # **The screen back first, and the order is the whole of it.** The shell
    # is blocked running this window manager, so anything typed now is queued
    # and runs only once it exits - which is how the restore below waited
    # thirty seconds for a marker that could not be printed yet.
    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    time.sleep(2.0)

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure(
            "Control-C did not get the screen back after the text size "
            "phase.\n--- what the guest said ---\n"
            + (guest.seen[mark:][-2000:] or "(nothing at all)"))

    # **And the face back to the desktop's own**, which matters more than it
    # looks. The Deskbar sizes its Kosmos button with `gfx.measure("Kosmos")`
    # in whatever face is loaded, while the focus phase below computes that
    # width as `len("Kosmos") * GLYPH_W` - the bitmap's 8-pixel cell. Leave a
    # 20-pixel TrueType face behind and every button sits further right than
    # that phase assumes, so it samples a bevel instead of a button face and
    # calls the focus colours wrong. Found by breaking exactly that.
    # **The palette goes back with it.** Writing an empty table put the face
    # right and took the palette away, and the setup above chose `dark` on
    # purpose: every colour this file looks for is a field of that palette.
    # The focus phase then read its buttons three greens off - the right
    # pixels, the wrong palette - which is a subtler failure than the wrong
    # pixels and took one more run to see.
    guest.type(appearance() + ' '
               'print("sized-font" .. "-back")')
    guest.wait_for("sized-font-back",
                   "put the desktop's own face and palette back")

    return 2


def check_window_resize(guest):
    """A window asking for its own size, and getting it on the screen.

    The window manager has served `resize` since 2 September and refuses only
    a window that draws its own pixels. **Nothing in the userland ever asked**
    - the only matches were the kit's own layout and the event it receives -
    so Music's mini player, which is that window with its list folded away,
    had no way to fold.

    Measured on the screen rather than from the reply, and the difference
    matters: the compositor throws the old surface away and allocates a new
    one, so a window whose *numbers* changed and whose surface did not would
    answer correctly and still be the old size on screen. The window draws one
    block of colour over its whole area; the block has to shrink with it.

    The reply is checked too, because the second half of this fix is that the
    size comes back in it: the `resize` event lays the tree out again but used
    to leave the window's own width and height as they were.
    """
    BLOCK = (0x30, 0x80, 0xd0)
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local w = ui.window{ title = 'Folds', w = 300, h = 200, "
        "x = 700, y = 200 } "
        "if not w then return end "
        "local v = ui.view{ x = 0, y = 0, w = 300, h = 200 } "
        "function v:draw(gc) gc:fill(0, 0, w.w or 300, w.h or 200, 0xff3080d0) end "
        "w:add(v) "
        "function v:mouse(action) "
        "if action == 'release' then "
        "local ok, nw, nh = w:resize(160, 90) "
        "print('folds: ' .. tostring(ok) .. ' ' .. tostring(nw) .. 'x' .. tostring(nh) "
        ".. ' kit ' .. tostring(w.w) .. 'x' .. tostring(w.h)) "
        "end return true end "
        "w:run()"
    )

    guest.type("fs.write('/Temporary/folds.lua', %r)" % program)
    guest.type("wm folds,/Temporary/folds.lua")

    mark = len(guest.seen)
    placed, deadline = None, time.monotonic() + 40

    while placed is None and time.monotonic() < deadline:
        found = re.search(r"wm: window Folds at (\d+),(\d+) (\d+)x(\d+)",
                          guest.seen)
        if found:
            placed = tuple(int(v) for v in found.groups())
        time.sleep(0.3)

    if placed is None:
        raise Failure("the window that resizes itself never opened:\n"
                      + guest.seen[mark:][-900:])

    wx, wy, ww, wh = placed
    wy, wh = wy + KIT_HEAD, wh - KIT_HEAD       # under the kit's header
    time.sleep(1.5)

    def block(px, width, height):
        """How many rows and columns of the window's colour are on screen."""
        rows, cols = 0, 0

        for y in range(wy, min(wy + wh + 40, height)):
            o = (y * width + wx + 4) * 3

            if (px[o], px[o + 1], px[o + 2]) == BLOCK:
                rows += 1

        for x in range(wx, min(wx + ww + 40, width)):
            o = ((wy + 4) * width + x) * 3

            if (px[o], px[o + 1], px[o + 2]) == BLOCK:
                cols += 1

        return rows, cols

    width, height, px = parse_ppm(guest.screendump())
    was = block(px, width, height)

    if was[0] < 150 or was[1] < 250:
        raise Failure(
            f"the window did not draw its block at the size it opened with: "
            f"{was[1]} columns and {was[0]} rows of colour, where 300x200 was "
            "asked for.")

    # The click is what asks: a window cannot resize itself before it is up
    # without racing its own first paint.
    guest.mouse_to(*_to_tablet(wx + 40, wy + 40, width, height))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.2)
    guest.mouse_button(False)
    time.sleep(2.5)

    said = re.search(r"folds: (\w+) (\d+)x(\d+) kit (\d+)x(\d+)",
                     guest.seen[mark:])

    if not said:
        raise Failure("the window never said what its resize answered:\n"
                      + guest.seen[mark:][-900:])

    if said.group(1) != "true" or said.group(2) != "160" or said.group(3) != "90":
        raise Failure(
            f"asking for 160x90 answered {said.group(0)!r}, so the window "
            "manager refused a window it can resize.")

    if said.group(4) != "160" or said.group(5) != "90":
        raise Failure(
            f"the window manager resized to {said.group(2)}x{said.group(3)} "
            f"and the kit still thinks it is {said.group(4)}x{said.group(5)}: "
            "the size has to come back in the reply, because the event that "
            "follows does not carry it into those fields.")

    width, height, px = parse_ppm(guest.screendump())
    now = block(px, width, height)

    if now[0] >= was[0] or now[1] >= was[1]:
        raise Failure(
            f"the window's colour still covers {now[1]} columns and {now[0]} "
            f"rows, where it covered {was[1]} and {was[0]} before: the reply "
            "said 160x90 but the surface on screen did not change.")

    #
    # **And an application that lays itself out again fills the new size.**
    #
    # Diego dragged Music wider on 16 September and the design stayed as it
    # was, with the rest of the window `0xff202020` - the grey a freshly
    # allocated surface is filled with. The window above shrinks; this one
    # grows, which is the direction that leaves room to not draw, and the
    # check is that none of the new room is that grey.
    #
    #
    # **A fresh mark before waiting**, or this looks at output from earlier in
    # the phase, decides the prompt is already back, and types the next
    # command into a window manager that still has the screen - which is how
    # a stray `q` ended up at a prompt and this phase failed on its own
    # interrupt rather than on anything it was testing.
    #
    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    time.sleep(2.0)

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure(
            "Control-C did not get the screen back before the grown window.\n"
            + (guest.seen[mark:][-1500:] or "(nothing at all)"))

    grower = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local w = ui.window{ title = 'Grew', w = 200, h = 140, "
        "x = 700, y = 200, background = false } "
        "if not w then return end "
        "local v = ui.view{ x = 0, y = 0, w = 200, h = 140 } "
        "function v:draw(gc) gc:fill(0, 0, self.w, self.h, 0xff20a060) end "
        "w:add(v) "
        "function w:on_resize(nw, nh) v.w, v.h = nw, nh end "
        "function v:mouse(action) "
        "if action == 'release' then w:resize(340, 260) end return true end "
        "w:run()"
    )

    guest.type("fs.write('/Temporary/grew.lua', %r)" % grower)
    guest.type("wm grew,/Temporary/grew.lua")

    mark = len(guest.seen)
    grown, deadline = None, time.monotonic() + 40

    while grown is None and time.monotonic() < deadline:
        found = re.search(r"wm: window Grew at (\d+),(\d+) (\d+)x(\d+)",
                          guest.seen)
        if found:
            grown = tuple(int(v) for v in found.groups())
        time.sleep(0.3)

    if grown is None:
        raise Failure("the window that grows itself never opened:\n"
                      + guest.seen[mark:][-800:])

    gx, gy = grown[0], grown[1]
    width, height, px = parse_ppm(guest.screendump())

    guest.mouse_to(*_to_tablet(gx + 40, gy + 40, width, height))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.2)
    guest.mouse_button(False)
    time.sleep(2.5)

    width, height, px = parse_ppm(guest.screendump())
    undrawn = 0

    for dy in range(4, 256, 4):
        for dx in range(4, 336, 4):
            o = ((gy + dy) * width + gx + dx) * 3

            if (px[o], px[o + 1], px[o + 2]) == (0x20, 0x20, 0x20):
                undrawn += 1

    if undrawn:
        raise Failure(
            f"{undrawn} places in the grown window are the grey a new surface "
            "is filled with, so the application laid out for its old size and "
            "the new room was never drawn.")

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    time.sleep(2.0)

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure(
            "Control-C did not get the screen back after growing.\n"
            + (guest.seen[mark:][-2000:] or "(nothing at all)"))

    return 4


def check_triangle(guest):
    """A triangle drawn by a window that does not own its pixels.

    An application drawing through commands had rectangles, text and pictures.
    The triangle primitive has been in `gfx.c` since it was written and was
    reachable only by a window that draws its own pixels, so Music's play
    arrow would have been a staircase of thin fills - visibly stepped at the
    18 pixels the design draws it at. Diego chose the command over generating
    seven pictures, because the restyle after Music wants the same shape for
    menus, sliders and disclosure arrows.

    **A triangle is told from a box by what is missing.** The window draws one
    filling the lower-left half of a square of known colour. A point well
    inside the shape is that colour; the opposite corner, outside the
    hypotenuse, is not. A compositor that drew the bounding box instead - or a
    kit that quietly sent a fill - paints both, and fails here.
    """
    INK = (0xf0, 0x90, 0x20)
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local w = ui.window{ title = 'Tri', w = 200, h = 160, "
        "x = 820, y = 240 } "
        "if not w then return end "
        "local v = ui.view{ x = 0, y = 0, w = 200, h = 160 } "
        "function v:draw(gc) "
        "gc:fill(0, 0, 200, 160, 0xff101010) "
        "gc:triangle(20, 20, 20, 120, 120, 120, 0xfff09020) "
        "end "
        "w:add(v) w:run()"
    )

    guest.type("fs.write('/Temporary/tri.lua', %r)" % program)
    guest.type("wm tri,/Temporary/tri.lua")

    mark = len(guest.seen)
    placed, deadline = None, time.monotonic() + 40

    while placed is None and time.monotonic() < deadline:
        found = re.search(r"wm: window Tri at (\d+),(\d+) (\d+)x(\d+)",
                          guest.seen)
        if found:
            placed = tuple(int(v) for v in found.groups())
        time.sleep(0.3)

    if placed is None:
        raise Failure("the window that draws a triangle never opened:\n"
                      + guest.seen[mark:][-900:])

    wx, wy = placed[0], placed[1]
    time.sleep(2.0)
    width, height, px = parse_ppm(guest.screendump())

    def at(dx, dy):
        o = ((wy + dy) * width + wx + dx) * 3
        return (px[o], px[o + 1], px[o + 2])

    inside = at(35, 105)          # low and left, well inside the shape
    outside = at(110, 30)         # the corner the hypotenuse cuts off

    if inside != INK:
        raise Failure(
            f"a point inside the triangle is {inside}, not {INK}: the shape "
            "was not drawn at all.")

    if outside == INK:
        raise Failure(
            f"the corner beyond the triangle's long edge is {outside} as well, "
            "so what was drawn is the bounding box and not a triangle.")

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    time.sleep(2.0)

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure(
            "Control-C did not get the screen back after the triangle phase.\n"
            + (guest.seen[mark:][-2000:] or "(nothing at all)"))

    return 2


def check_scripting(guest):
    """An application scripted by another, with no scripting code in either.

    roadmap.md M7's third definition of done. `gallery.lua` contains not one
    line about properties: it calls `ui.window`, and `ui.window` registers
    the window with /Running and answers for its properties. `setprop` is a
    general four-line program that writes a path. Neither knows about the
    other.

    `wm gallery,setprop:/Running/gallery/title=renamed by another process`
    starts both, each in its own address space, each handed /Running/wm and
    /Running and nothing else.

    Foreground, and that is not incidental. A window manager reads the
    keyboard, and so does the shell's line editor, so running one detached
    means two processes draining one input queue and whichever asks first
    wins. Doing this from the prompt worked and then did not, depending on
    timing. The real answer is the Terminal app, where the shell is a window
    and there is one reader; until then, the honest arrangement is that the
    window manager has the keyboard while it runs.

    Checked by consequence rather than by reply: a property store that
    accepted the write and told nobody would pass a read-back and fail this.

    **The consequence used to be the tab getting wider**, because a tab was
    exactly as wide as its title. Kosmos departed from that - the decoration
    is now one colour across the whole frame, see `ui.md` - so the width
    says nothing any more and the check would pass whatever the title said.

    What it measures instead is the *title text itself*: the pixels along
    the tab where the title is drawn, before and after. A rename changes
    them and nothing else on that row does. That is a weaker signal than a
    width in one way - it cannot say the new title is longer - and a
    stronger one in another, since a store that wrote the right length and
    the wrong text would have passed the old check.
    """

    #
    # **Renamed, by the window manager's word** (one window chrome, 7
    # October): the title was read off the tab, and there is no tab - the
    # gallery's header says "Widgets", its own words, whatever the window is
    # called. What a rename reaches is the window manager, which shows the
    # name in the Deskbar and says so in the log.
    #
    guest.type("wm gallery")
    started(guest)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    time.sleep(2)

    mark = len(guest.seen)
    guest.type("wm gallery,setprop:/Running/gallery/title=renamed by another one")
    started(guest)

    try:
        guest.wait_for_line("wm: window gallery is now renamed by another one",
                            "the window to be renamed by another program", mark)
    except Failure:
        raise Failure(
            "the window manager never heard the window renamed by another "
            "program. Either the registry did not hand over the window's "
            "endpoint, or the property was stored somewhere that is not the "
            "window.")

    # And hand the screen back for the phase after this one.
    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back after scripting.")

    return 2


# A replicant's text, theme.good.
GREEN = (0x3f, 0xb9, 0x50)


def green_bands(width, height, px):
    """The distinct horizontal bands containing replicant-green pixels."""
    bands = []

    for y in range(0, height, 2):
        found = False

        for x in range(0, width, 2):
            at = (y * width + x) * 3

            if (px[at], px[at + 1], px[at + 2]) == GREEN:
                found = True
                break

        if found:
            if bands and y - bands[-1][1] <= 6:
                bands[-1][1] = y
            else:
                bands.append([y, y])

    return bands


def check_replicants(guest):
    """A view moved between processes, still running, with what it declared.

    roadmap.md M7's second definition of done, minus the dragging - there is
    no pointer yet, so `clock` offers the replicant through /Temporary and
    `adopt` picks it up. The mechanism is the whole of it either way; the
    pointer is the part that is missing.

    `wm clock.lua,adopt.lua` starts two applications in two address spaces. The
    first publishes a description - source, state, and a `needs` list - and
    shows the clock. The second has never heard of clocks: it reads the
    description and instantiates it. Both must then be ticking, with
    different state, which is what makes it a replicant rather than a
    picture of one.

    Two things are checked, both by what reaches the screen:

      * two green clocks, in two different windows, and both changing.
        `adopt` re-runs the same source with its own state, so the two
        read differently and neither is a copy of the other's pixels.
      * `adopt` also prints what the replicant's restricted namespace
        actually answers - it tries /Devices/cpu, which was declared, and /Temporary,
        which was not - so the sandbox line on screen is a measurement and
        not a claim. That line is green only when the refusal happened.
    """
    guest.type("wm /Kosmos/Examples/Replicants/clock.lua,/Kosmos/Examples/Replicants/adopt.lua")
    started(guest)

    # The windows fade in, and the green is its own only once they have.
    deadline = time.monotonic() + 15

    while True:
        width, height, before = parse_ppm(guest.screendump())
        bands = green_bands(width, height, before)

        if len(bands) >= 3 or time.monotonic() >= deadline:
            break

        time.sleep(0.5)

    if len(bands) < 3:
        raise Failure(
            f"expected three bands of replicant green - a clock in each of "
            f"two windows and the sandbox result - and found {len(bands)}. "
            "Either the replicant did not load in one of them, or the "
            "restricted namespace let /Temporary through, which turns that line "
            "red."
        )

    time.sleep(3)
    _, _, after = parse_ppm(guest.screendump())

    ticking = 0

    for top, bottom in bands:
        changed = False

        for y in range(top, min(bottom + 2, height)):
            row = y * width * 3

            if before[row:row + width * 3] != after[row:row + width * 3]:
                changed = True
                break

        if changed:
            ticking += 1

    if ticking < 2:
        raise Failure(
            f"only {ticking} of the replicants changed in three seconds. A "
            "replicant that was adopted but is not running is a picture of "
            "a clock."
        )

    # Hand the screen back.
    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back after the clocks.")

    return 3


def _to_tablet(x, y, width, height):
    """Screen pixels to the tablet's own units.

    The device reports 0..32767 on both axes whatever the display is, which
    is why the range travels with the position all the way from the HAL: the
    only place that knows how big the screen is, is the place doing this.
    """
    return x * 32767 // (width - 1), y * 32767 // (height - 1)


def _strip(px, width, x0, y0, w, h):
    """A rectangle of the screen, as bytes, for comparing against itself."""
    out = bytearray()

    for y in range(y0, y0 + h):
        at = (y * width + x0) * 3
        out += px[at:at + w * 3]

    return bytes(out)


# The unfocused tab, 0xb8b8b8. With the focused one that is every window.
# An unfocused window's decoration. **Must match `theme.tab_idle` in the
# default palette** - the harness runs in the dark one. When the theme moved
# into a palette table this silently became a different grey, every
# unfocused window stopped being counted, and the Deskbar check failed
# saying nothing had launched. It had launched; it could not be seen.
TAB_IDLE = (0xb8, 0xb8, 0xb8)


def count_windows(width, height, px, from_y=0):
    """How many windows are on screen, counted by their title bars.

    `from_y` skips rows at the top, and it exists for the Deskbar. The
    bar across the top is tab-coloured, the full width of the screen, and
    it **redraws every second** as its clock ticks - so its gradient rows
    drift in and out of the tab-colour test and the whole-screen count
    wobbles between readings. That made the Deskbar phase flaky rather
    than wrong: it passed or failed depending on which frame it caught.

    The bar is chrome rather than a window, so the answer is to stop
    counting it.

    **Not by rows containing tab colour**, which is what this did until the
    decoration became one colour across the whole frame. A window's *border*
    is now that colour too, for the window's whole height, so any two windows
    that overlap vertically produce one unbroken band of rows and the count
    said 1 when there were plainly 2. That is what made the Deskbar check
    fail while the click it was testing worked perfectly.

    So: a title bar is a *long horizontal run* of tab colour and a border is
    a two-pixel one. Runs shorter than MIN are ignored, and a run that
    overlaps one on the row above is the same window continuing rather than
    a new one.
    """
    MIN = 40                    # wider than a border, narrower than any tab

    def runs_in(y):
        out = []
        run_from = None

        for x in range(width):
            at = (y * width + x) * 3
            hit = is_tab(px, at) or is_tab(px, at, TAB_IDLE)

            if hit and run_from is None:
                run_from = x
            elif not hit and run_from is not None:
                if x - run_from >= MIN:
                    out.append((run_from, x))
                run_from = None

        if run_from is not None and width - run_from >= MIN:
            out.append((run_from, width))

        return out

    # A title bar is not a solid block: the close box and the title's own
    # glyphs are drawn *on* it in another colour, so on those rows the run is
    # chopped into pieces too short to count. Requiring a run on the
    # immediately preceding row therefore made one window look like several
    # starting over and over.
    #
    # So a run continues a window it overlaps that was seen recently, where
    # recently is a little more than a tab is tall. Below the tab there is
    # nothing but a two-pixel border, which never reaches MIN, so a window's
    # entry expires and the next window down is counted as its own.
    MEMORY = 30

    # And a title bar is *tall*. The bottom border of a window is a
    # full-width horizontal run of the same colour, so counting every long
    # run counted each window twice - once for its tab and once for the
    # line underneath it. A tab is TAB_H (20px) deep and a border is two, so
    # requiring a cluster to survive a few sampled rows tells them apart.
    DEEP = 3

    clusters = []                       # [x0, x1, last_y, rows]

    for y in range(from_y, height, 2):
        for a0, a1 in runs_in(y):
            for c in clusters:
                if a0 < c[1] and c[0] < a1 and y - c[2] <= MEMORY:
                    c[0], c[1] = min(a0, c[0]), max(a1, c[1])
                    c[2], c[3] = y, c[3] + 1
                    break
            else:
                clusters.append([a0, a1, y, 1])

    windows = sum(1 for c in clusters if c[3] >= DEEP)

    return windows


def check_idle(guest):
    """An idle desktop is idle.

    Starts the monitor under the window manager, leaves it alone, and looks
    at the processor meter: `sysmon` fills the bar red above eighty per cent
    and green below, so a busy machine has a red run three hundred pixels
    long and an idle one has no red at all.

    Measured as the longest run of red rather than by counting coloured
    pixels. Counting was the first version and it was wrong in the direction
    that matters: at one per cent the green fill is three pixels wide, a scan
    that steps by two can miss it entirely, and the phase then fails on a
    machine that is behaving perfectly.

    **The run tolerates gaps of two pixels, because the bar has them now.**
    A processor meter is drawn in segments - six lit, two dark, BeOS Pulse's
    look, `/Kosmos/Libraries/pulse.lua` - so the longest unbroken run of red in a meter
    that is completely full is six. Left alone, this check would have gone
    on passing and stopped meaning anything, which is worse than failing:
    the threshold below is forty, and six can never reach it. Bridging the
    dark pixel between segments keeps the question the same one it was -
    *is there a long red bar on this screen* - against a bar that is no
    longer continuous.

    This is the regression check for the thing that made it true, which is
    that nothing polls any more. The desktop used to ask the console for
    keys, get none, yield and ask again; every window did the same to the
    desktop; and a machine with four windows open had five threads that were
    permanently runnable. The meter read ninety-six per cent on an empty
    desktop and was telling the truth.
    """
    guest.type("wm sysmon")
    started(guest)

    width, height, px = parse_ppm(guest.screendump())

    if windows_on(guest) < 1:
        raise Failure(
            "the monitor did not open a window, so there is no meter to "
            "read here."
        )

    longest = 0

    # Two, which is the dark gap between two lit segments. Three would
    # start bridging things that are not one bar.
    GAP = 2

    for y in range(height):
        run = 0
        gap = 0

        for x in range(width):
            at = (y * width + x) * 3

            if (px[at], px[at + 1], px[at + 2]) == (0xda, 0x36, 0x33):
                run += 1 + gap          # the gap was inside the bar
                gap = 0

                if run > longest:
                    longest = run
            else:
                gap += 1

                if gap > GAP:
                    run = 0
                    gap = 0

    # The bar is a little over three hundred pixels wide, so a busy meter is
    # a run of that order. Forty is far above any red incidental to the
    # window and far below a meter that is filling up.
    if longest > 40:
        raise Failure(
            f"the processor meter has a red run {longest} pixels long on an "
            "idle desktop. Something is polling: the meter is not wrong, a "
            "thread that never blocks keeps the core busy and the idle "
            "thread never gets a turn."
        )

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back from the desktop.")

    return 1


def check_direct(guest):
    """An application drawing its own pixels, into memory both sides map.

    `gfx.md` 19.4, working. `plasma` opens a window with `direct = true`,
    which allocates a region big enough for two copies of the surface, sends
    the *capability* to it in the open message, and from then on writes
    pixels rather than sending commands. `commit` swaps which buffer is
    shown and says what changed.

    Two things are checked, and the second is the point:

      * the window has colour in it, so the compositor really is reading
        the application's memory - nothing was copied and no drawing
        command was sent;
      * it *changes* between two pictures, so the buffers are being swapped
        rather than one being shown for ever.

    A single frame would pass the first check on its own, which is why the
    second exists: the failure this guards against is a commit that damages
    the right rectangle and never actually swaps.
    """
    guest.type("wm plasma")
    started(guest)

    width, height, before = parse_ppm(guest.screendump())

    # The window is opened at 140,120 and is 420x300.
    x0, y0, w, h = 150, 140, 400, 260

    def sample(px):
        out = []

        for y in range(y0, y0 + h, 8):
            for x in range(x0, x0 + w, 8):
                at = (y * width + x) * 3
                out.append(px[at:at + 3])

        return out

    first = sample(before)
    distinct = len(set(first))

    if distinct < 8:
        raise Failure(
            f"the plasma window has only {distinct} distinct colours in it, "
            "so the compositor is not reading the application's memory. "
            "Either the shared region never reached it - the capability "
            "travels in the open message and is easy to drop - or the "
            "commit is not swapping."
        )

    time.sleep(2)
    _, _, after = parse_ppm(guest.screendump())

    if sample(after) == first:
        raise Failure(
            "the plasma window is not changing. The application is drawing "
            "and committing, so the buffers are not being swapped: the "
            "compositor is showing one of the two for ever."
        )

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back from plasma.")

    return 2


def check_3d(guest):
    """A solid object, rendered in software, into a shared surface.

    The check that says the renderer works and not merely that it runs.
    Three things, and the middle one is the one that would be missed by
    looking at a screenshot and nodding:

      * the window holds face colours from the cube's palette, so triangles
        were actually filled;
      * **no more than three of the six faces appear at once**, because a
        cube cannot show a fourth. Back-face culling is one comparison - the
        sign of a cross product - and getting it backwards draws the far
        faces instead of the near ones, which still looks like a cube, still
        rotates, and is wrong. The face count is what tells the two apart;
      * it changes between two pictures, so it is rotating rather than
        showing one pose.

    The colours come from `g3d.cube` in user/lib/g3d.lua. If that palette
    changes this has to change with it, which is the price of checking
    something specific instead of "there are several colours".
    """
    FACES = {
        (0x3a, 0x5f, 0x8f), (0x5a, 0x7f, 0xbf), (0x2a, 0x4f, 0x7f),
        (0x6a, 0x8f, 0xcf), (0x4a, 0x6f, 0x9f), (0x7a, 0x9f, 0xdf),
    }

    guest.type("wm /Kosmos/Examples/CubeLua/cube3d.lua")
    started(guest)

    # The window is opened at 180,100 and is 400x320.
    x0, y0, x1, y1 = 190, 140, 570, 400

    def faces_on_screen():
        width, height, px = parse_ppm(guest.screendump())
        seen = set()

        for y in range(y0, y1, 3):
            for x in range(x0, x1, 3):
                at = (y * width + x) * 3
                seen.add(tuple(px[at:at + 3]))

        return seen & FACES, px, width

    first, before, width = faces_on_screen()

    if not first:
        raise Failure(
            "the cube window has none of the cube's face colours in it, so "
            "no triangle was filled. Either the shared surface never "
            "arrived or surface:triangle drew nothing."
        )

    if len(first) > 3:
        raise Failure(
            f"{len(first)} of the cube's six faces are visible at once, and "
            "a cube can show three. The back-face test has the wrong sign, "
            "so the far faces are being drawn instead of the near ones - "
            "which still looks like a rotating cube from across the room."
        )

    time.sleep(2)
    _, after, _ = faces_on_screen()

    if after == before:
        raise Failure("the cube is not rotating; every frame is the same.")

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back from cube3d.")

    return 3


# `theme.console`, 0x0b0b0b. While the Terminal is the only window drawn in
# it, the bounding box of that colour is the terminal's character grid - which
# is the one thing that has to change size when the window does.
#
# **Only while.** Log View draws on it too since 0.10.47, and the first gate
# with both on the screen measured a box round the two of them: the Terminal
# grew to full size and the check said it had not. A phase with Log View open
# measures the Terminal from its own corner instead, with `_terminal_grid`.
CONSOLE = (0x0b, 0x0b, 0x0b)


def _terminal_grid(width, height, px, x, y):
    """The Terminal's grid, measured from its own corner. None if it is not there.

    `x, y` is the window as the window manager logged it. The console runs
    from under the header to the window's edges (`docs/apps.html`, 0.10.149;
    it was a framed box 8 in until then), and its first rows and columns
    never hold text - lines start 9 down and 12 in - so the console colour
    runs unbroken from nine in along both to the far edges of the grid.
    Another window's edge stops the walk, so a Log View beside the Terminal,
    or over it, cannot make the grid look bigger than it is.

    **The top is found rather than assumed.** It was `y + 9`, which was the
    grid's first row until the Terminal grew a menu bar (`roadmap.md` 5zc)
    and the grid moved a row down. Looked for in the first sixty rows of the
    window, so this holds whether or not there is a bar.
    """
    x0 = x + 9

    def console(cx, cy):
        at = (cy * width + cx) * 3

        return (px[at], px[at + 1], px[at + 2]) == CONSOLE

    if not (0 <= x0 < width):
        return None

    y0 = None

    for cy in range(max(0, y + 9), min(height, y + 70)):
        if console(x0, cy):
            y0 = cy
            break

    if y0 is None:
        return None

    x1 = x0

    while x1 + 1 < width and console(x1 + 1, y0):
        x1 += 1

    y1 = y0

    while y1 + 1 < height and console(x0, y1 + 1):
        y1 += 1

    return x0, y0, x1, y1


def _console_box(width, height, px):
    """Where the terminal's grid is, and how big. None if there is not one.

    The bounding box of the console colour on the whole screen, so it is the
    Terminal's grid only when nothing else on the screen is that colour.
    """
    x0, y0, x1, y1 = width, height, -1, -1

    for y in range(height):
        row = y * width

        for x in range(width):
            at = (row + x) * 3

            if (px[at], px[at + 1], px[at + 2]) == CONSOLE:
                if x < x0: x0 = x
                if x > x1: x1 = x
                if y < y0: y0 = y
                if y > y1: y1 = y

    if x1 < 0:
        return None

    return x0, y0, x1, y1


def check_budget(guest):
    """The window manager can decode a full-screen picture and maximise a
    window at the same time, at 1920x1080.

    On the ThinkPad it could not. Its log said `no room for a 1916x1016
    surface: the kernel refused 1905 pages` on every step of a Terminal being
    dragged to full size, and a JPEG wallpaper would not load. The window
    manager was allowed 48 MB of mappings like every other process - a number
    chosen as "four full screens at 1080p" - and it holds more than that: its
    backbuffer, the desktop's backdrop, every window, a second surface for a
    window while it resizes, and a picture's decode buffer beside the surface
    it lands in.

    **Checked as a property rather than a number.** The allowance is now
    derived from the framebuffer the process holds, so the test asserts what a
    person needs - the Terminal grows and nothing is refused - and does not
    care how many pages that took. It fails on the flat budget: dragging a
    Terminal to full size beside a decoded `test-screen.jpg` was refused three
    times and the grid stayed put, and with the derived budget it filled the
    screen with nothing refused.

    The picture is carried in the image because this harness boots without a
    disk; `assets/images/README.md` has why it is flat colour. The Terminal is
    raised before its grip is touched, because the windows the Deskbar starts
    at login cascade over its bottom-right corner and a press there lands on
    whichever is on top - which is what made the first attempt at this test
    pass without testing anything.

    **And the second attempt passed without the fix too**, which is why the
    picture is 4:4:4 and Log View is open. It was a 4:2:0 JPEG and three
    windows, and against the flat budget nothing was refused. The ThinkPad's
    wallpapers are 4:4:4 - a full-resolution plane for each colour, about
    three megabytes more of the decoder's scratch than 4:2:0 - and that
    scratch comes from `malloc`, whose arenas are never given back, so it is
    still counted when the drag begins. That and one more window was the
    margin; with both, the flat budget refuses exactly what the ThinkPad
    refused, `1920x1044 surface (7830 KB)` three times.
    """
    width, height, _ = parse_ppm(guest.screendump())

    if (width, height) != (1920, 1080):
        raise Failure(
            f"the compositor budget is checked at 1920x1080, where the ThinkPad "
            f"refused its surfaces, and this display is {width}x{height}."
        )

    mark = len(guest.seen)
    guest.type("wm desktop,deskbar,terminal,logview,photo:test-screen.jpg")
    started(guest)

    #
    # **Waited for, not slept on.** This was 25 seconds, sized for the slowest
    # start anybody had seen, and it stood in for three things: the Terminal
    # placed, Log View open, and the picture decoded - the decode being what
    # this check is about, since its scratch is what the drag has to fit
    # beside. The window manager says each of them now; the Terminal's grid
    # is then looked for until it is drawn.
    #
    for text, what in (("wm: window Terminal at", "placed the Terminal"),
                       ("wm: window Log at", "placed Log View"),
                       ("wm: decoded test-screen.jpg", "decoded the picture")):
        deadline = time.monotonic() + 60

        while text not in guest.seen[mark:]:
            if time.monotonic() > deadline:
                raise Failure(f"the window manager never {what} within 60 s.")

            time.sleep(0.2)
            guest._read_available()

    placed = re.findall(r"wm: window Terminal at (\d+),(\d+) (\d+)x(\d+)",
                        guest.seen[mark:])
    x, y, w, h = (int(v) for v in placed[-1])
    deadline = time.monotonic() + 20
    before = None

    while before is None and time.monotonic() < deadline:
        width, height, px = parse_ppm(guest.screendump())
        # From the Terminal's corner, because Log View is on this screen too
        # and draws on the same black.
        before = _terminal_grid(width, height, px, x, y)

        if before is None:
            time.sleep(0.5)

    if before is None:
        raise Failure("the Terminal opened and its grid is not on the screen.")

    # Raised first, by a press inside its banner.
    guest.mouse_to(*_to_tablet(x + 60, y + 60, width, height))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.2)
    guest.mouse_button(False)
    time.sleep(1.5)

    gx, gy = x + w - 3, y + h - 3
    guest.mouse_to(*_to_tablet(gx, gy, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)

    for i in range(1, 13):
        guest.mouse_to(*_to_tablet(gx + (width - 8 - gx) * i // 12,
                                   gy + (height - 8 - gy) * i // 12,
                                   width, height))
        time.sleep(0.15)

    guest.mouse_button(False)
    time.sleep(5)
    guest._read_available()

    refused = [l.strip() for l in guest.seen[mark:].replace("\r", "").split("\n")
               if "no room for a" in l]

    if refused:
        raise Failure(
            f"the window manager was refused {len(refused)} surface(s) at "
            f"1920x1080 with a full-screen picture decoded - first: "
            f"{refused[0]!r}. Its mapping allowance is meant to scale with the "
            "screen it holds; a flat one runs out exactly here."
        )

    width, height, px = parse_ppm(guest.screendump())
    after = _terminal_grid(width, height, px, x, y)

    #
    # **Filling the screen, not growing by a number.**
    #
    # This asked for 800 pixels of growth, and growth is the wrong thing to
    # measure: the grid is read from the window's own corner and the window is
    # placed by the cascade, so how much room it has to grow into is whatever
    # the cascade left. On 16 September it began at x=969 of 1920 - 951 pixels
    # to its right - and the check wanted 1421. The drag worked, the grid went
    # from 621 wide to 936, which is every pixel available, and the phase
    # failed on arithmetic that could not have succeeded.
    #
    # What the phase is for is in its own first line: the Terminal grows and
    # nothing is refused. So it asserts the grid reaches the screen's edges,
    # which is what filling the screen means wherever the window started.
    #
    # The drag ends 8 pixels from each edge and the grid sits inside the
    # frame, so a filled Terminal stops a little short: 1905 of 1920 and 1061
    # of 1080 on that run. 48 is clear of that, and nowhere near loose enough
    # to pass an undragged window - the same run's grid ended at 1590, which
    # is 330 short.
    #
    EDGE = 48

    if (after is None or after[2] < width - EDGE or after[3] < height - EDGE
            or (after[2] - after[0]) <= (before[2] - before[0])):
        raise Failure(
            f"nothing was refused and the Terminal's grid did not fill the "
            f"screen: {before} before the drag, {after} after, on a "
            f"{width}x{height} display. Its right edge should reach "
            f"{width - EDGE} and its bottom {height - EDGE}. The window was "
            f"placed at {x},{y} {w}x{h} - which is the first thing to look "
            f"at, because where the cascade put it decides how much room it "
            f"had to grow into."
        )

    stop = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[stop:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Super+Control+Q did not get the screen back.")

    return 2


def check_faces(guest):
    """Every outline face the image carries loads, measures and draws.

    `gfx.fonts()` lists what `fonts_table` embeds, and nothing checked that
    each of them actually works: a file stb_truetype cannot read would load
    as nothing and draw as blank text, and the first anybody would know is a
    choice in Appearance that shows no letters. Space Grotesk, five weights
    added on 18 September at Diego's asking, is the reason this exists.

    **A program, run once per eight faces.** A process holds eight outline
    faces beside its four roles (`FACES_MAX` in `gfx.c`) and never lets one
    go, so asking one process for all sixteen would fail at the ninth for a
    reason that has nothing to do with the fonts. Each run is its own
    process and starts with every slot free. It prints, for each face, the
    width `gfx.measure` gives and how many pixels drawing it lit.
    """
    program = (
        "local names = gfx.fonts() "
        "local from, to = args:match('(%d+)%s+(%d+)') "
        "from, to = tonumber(from), tonumber(to) "
        "print('faces' .. ': ' .. (#names - 1) .. ' outline') "
        "for i = from, math.min(to, #names) do "
        "local n = names[i] "
        "if n ~= 'spleen' then "
        "local id, why = gfx.face(n, 24) "
        "if not id then print('face' .. ': ' .. n .. ' refused ' .. tostring(why)) "
        "else "
        "local w = gfx.measure('Kosmos Space', id) "
        "local s = gfx.surface{ w = 320, h = 48 } "
        "s:fill(0, 0, 320, 48, 0xff000000) "
        "s:text(4, 8, 'Kosmos Space', 0xffffffff, nil, id) "
        "local lit = 0 "
        "for y = 0, 47 do for x = 0, 319 do "
        "if s:get(x, y) ~= 0xff000000 then lit = lit + 1 end end end "
        "print('face' .. ': ' .. n .. ' width ' .. w .. ' lit ' .. lit) "
        "end end end "
        "print('faces' .. ': batch done')"
    )
    guest.type("fs.write('/Temporary/faces.lua', %r)" % program)
    time.sleep(1.0)

    drawn, refused, total = {}, {}, None
    first = 2                       # 1 is spleen, the bitmap

    while total is None or first <= total + 1:
        mark = len(guest.seen)
        guest.type("/Temporary/faces.lua %d %d" % (first, first + 7))

        deadline = time.monotonic() + 40

        while "faces: batch done" not in guest.seen[mark:] \
                and time.monotonic() < deadline:
            time.sleep(0.3)
            guest._read_available()

        said = guest.seen[mark:]

        # **A broken font does not refuse; it kills.** stb_truetype believes
        # the offsets inside the file, so forty kilobytes of noise named as a
        # font sent the program reading an address nothing maps - the
        # control that proved this phase (`testing.md` 18.98). So the death
        # is named, with the last face that drew before it.
        died = re.search(r'process "faces" died: ([^\n]*)', said)

        if died:
            before = re.findall(r"face: (\S+) width", said)
            raise Failure("the faces program died loading a face after %s - "
                          "%s. A face in assets/fonts is not a font stb_truetype "
                          "can read:\n%s" % (before[-1] if before else
                                             "none at all", died.group(1),
                                             said[-800:]))

        if "faces: batch done" not in said:
            raise Failure("the faces program never finished its batch from "
                          "%d:\n%s" % (first, said[-800:]))

        counted = re.search(r"faces: (\d+) outline", said)

        if counted:
            total = int(counted.group(1))

        for name, w, lit in re.findall(r"face: (\S+) width (\d+) lit (\d+)",
                                       said):
            drawn[name] = (int(w), int(lit))

        for name, why in re.findall(r"face: (\S+) refused (.*)", said):
            refused[name] = why.strip()

        first += 8

    if refused:
        raise Failure("these faces would not load: %s"
                      % ", ".join("%s (%s)" % kv for kv in refused.items()))

    blank = [n for n, (w, lit) in drawn.items() if w <= 0 or lit < 50]

    if total is None or len(drawn) != total or blank:
        raise Failure("of %s outline faces, %d drew; these measured or drew "
                      "nothing: %s" % (total, len(drawn), ", ".join(blank)
                                       or "none"))

    grotesk = {"spacegrotesk-light", "spacegrotesk", "spacegrotesk-medium",
               "spacegrotesk-semibold", "spacegrotesk-bold"}

    if not grotesk <= set(drawn):
        raise Failure("Space Grotesk is not all there: %s of its five weights "
                      "drew - %s" % (len(grotesk & set(drawn)),
                                     ", ".join(sorted(grotesk - set(drawn)))))

    return 2


def check_wallpapers(guest):
    """The desktop's wallpapers are in the image, and one reaches the screen.

    Twelve abstract pictures Diego chose on 12 October, at their own
    resolutions, carried in a `FULL=1` image as `wallpaper/<file>`
    (`assets/wallpapers/README.md`) - the image this harness boots. A program
    at the prompt counts them, decodes the first and says three of its
    pixels, and names it the wallpaper in `/Home/Preferences/appearance`, which is where
    Appearance saves a choice. Then the desktop starts, and the screen at
    those three points has to be exactly the decoded pixels: the window
    manager draws a picture at least the size of the screen one to one, its
    middle, with the same decoder, so any difference is a fault rather than
    a rounding. The points
    are clear of the desktop's icons, the stamp, and the middle of the screen,
    where the pointer starts - the first choice put one there, and read the
    pointer's outline.

    It took the userland image past sixteen megabytes, where the heap began,
    and the link said so; the heap and the stack moved up sixteen
    (`kernel/process.h`). So this is also the check that a process still
    starts with its image at thirty-two.
    """
    probe = (
        "local names = {} "
        "for _, n in ipairs(sys.asset()) do "
        "if n:match('^wallpaper/') then names[#names + 1] = n end end "
        "table.sort(names) "
        "print('walls' .. ': ' .. #names .. ' ' .. tostring(names[1])) "
        "if names[1] then "
        "local p = gfx.jpeg(sys.asset(names[1])) "
        "local w, h = p:size() "
        "local sc = fs.read('/Devices/screen') or {} "
        "local dx, dy = (w - (sc.width or w)) // 2, (h - (sc.height or h)) // 2 "
        "print('walls' .. ': size ' .. w .. 'x' .. h) "
        "for _, xy in ipairs{ {300, 600}, {1400, 300}, {700, 850} } do "
        "print(string.format('walls' .. ': at %d %d %08x', xy[1], xy[2], "
        "p:get(xy[1] + dx, xy[2] + dy))) end "
        + appearance("wallpaper = 'wallpaper/cristina-gottardi-CSpjU6hYo_0.jpg'") + " " 
        "end "
        "print('walls' .. ': done')"
    )
    guest.type("fs.write('/Temporary/walls.lua', %r)" % probe)
    time.sleep(1.0)
    mark = len(guest.seen)
    guest.type("/Temporary/walls.lua")

    deadline = time.monotonic() + 40

    while "walls: done" not in guest.seen[mark:] and time.monotonic() < deadline:
        time.sleep(0.3)
        guest._read_available()

    said = guest.seen[mark:]
    counted = re.search(r"walls: (\d+) (\S+)", said)

    # **Six, Kosmos's own** (Diego, 1 December 2026: "leave just the new
    # kosmos abstract ones"), at their own resolution. The first by name is
    # Kosmos Bands, 3840 by 2160 - wider and taller than this screen, so
    # filling it shows its middle at its own size and never shrinks it
    # (Diego: "for 1920 we dont need to scale it, we just render the part
    # that fits in 1920"): a picture's pixel lands on the screen exactly,
    # half its overhang in from each side, and the three points are the
    # screen's, read from the picture there. Shrunk, no pixel would be one.
    if not counted or int(counted.group(1)) != 6:
        raise Failure("the image does not carry the desktop's 6 wallpapers:\n"
                      + said[-800:])

    if "walls: size 3840x2160" not in said:
        raise Failure("the first wallpaper, Kosmos Bands, did not decode at "
                      "3840x2160, its own size:\n" + said[-800:])

    points = [(int(x), int(y), int(v, 16)) for x, y, v in
              re.findall(r"walls: at (\d+) (\d+) ([0-9a-f]{8})", said)]

    if len(points) != 3:
        raise Failure("the program did not say three pixels of the picture:\n"
                      + said[-800:])

    def shown(w, h, px):
        for x, y, v in points:
            at = (y * w + x) * 3

            if tuple(px[at:at + 3]) != ((v >> 16) & 255, (v >> 8) & 255,
                                         v & 255):
                return None

        return True

    guest.type("wm desktop")

    try:
        settle(guest, shown,
               "the desktop started and the screen never showed %s at the "
               "three points its decode gave" % counted.group(2), seconds=30)

        # And the window manager says which wallpaper it restored. It used
        # to say nothing either way, so a saved wallpaper that would not
        # load - Diego's plain-colour PNGs, on 21 September - left nothing
        # to search for; the refusal names its reason on the same line.
        #
        # **The saved one is a picture the image no longer carries** - an
        # Unsplash photograph of the set Diego's twelve replaced, on 12
        # October, which is what his stick still named that evening and
        # why his desktop came back bare. A carried picture that has gone
        # gives way to the first one carried now, and says so.
        told = guest.seen[mark:]
        gone = "wallpaper/cristina-gottardi-CSpjU6hYo_0.jpg"
        restored = "wm: wallpaper %s, in place of %s" % (counted.group(2), gone)

        if (gone + " would not load: ") not in told or restored not in told:
            raise Failure("a saved wallpaper the image no longer carries did not "
                          "give way to %s, saying so:\n%s"
                          % (counted.group(2), told[-800:]))
    finally:
        back = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if PROMPT in guest.seen[back:]:
                break

            time.sleep(0.3)

        guest.type(appearance() + ' '
                   'print("walls" .. "-reset")')
        guest.wait_for("walls-reset", "put the flat desktop back")

    return 4


def check_super_drag(guest):
    """**Super and a drag moves a window from anywhere in it** (`roadmap.md`
    6zj). Diego, 27 September: "a key combination and that activates full
    window drag? Like super+ctrl+click and drag" - and Super alone from 8
    October, when the old tab went and this became how a hung window moves.

    A probe window that says when it is pressed, in the middle of its own
    content where no title bar is. A plain press there reaches it - which is
    what shows the probe can hear one. Then Control and Super are held down
    through QEMU's keyboard, the same place is pressed and dragged 120 across
    and 80 down, and let go, Super first:

      the window manager says the window moved by the keys, to exactly where
      the drag took it;
      the probe never heard that press - the window manager kept it;
      and the Super let go after it opened nothing - its tap, which is the
      Kosmos menu, was let by (`OUT.chord` in `wm.lua`).
    """
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local win = ui.window{ title = 'DragProbe', w = 300, h = 200, "
        "x = 400, y = 300 } "
        "local v = ui.view{ x = 0, y = 0, w = 300, h = 200 } "
        "function v:draw(g) g:fill(0, 0, self.w, self.h, 'raised') end "
        "function v:mouse(action) if action == 'press' then "
        "print('drag' .. 'probe: pressed') end return true end "
        "win:add(v) win:run()"
    )
    guest.type("fs.write('/Temporary/dragprobe.lua', %r)" % program)
    time.sleep(1.0)
    mark = len(guest.seen)
    guest.type("wm /Temporary/dragprobe.lua")

    opened = guest.wait_for_line("wm: window DragProbe at ",
                                 "the probe window to open", mark)
    x, y, w, h = (int(v) for v in
                  re.match(r"(\d+),(\d+) (\d+)x(\d+)", opened).groups())
    time.sleep(2.0)
    width, height, _ = parse_ppm(guest.screendump())
    mx, my = x + w // 2, y + h // 2

    def to(px, py):
        guest.mouse_to(*_to_tablet(px, py, width, height))

    def keys(down, *names):
        guest._qmp("input-send-event", {"events": [
            {"type": "key", "data": {"down": down,
                                     "key": {"type": "qcode", "data": n}}}
            for n in names]})
        time.sleep(0.2)

    # A plain press: the probe hears it.
    to(mx, my)
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.1)
    guest.mouse_button(False)
    guest.wait_for_line("dragprobe: pressed", "a plain press to reach the "
                        "probe - which is what shows it can hear one", mark)

    # Super alone held, the same place pressed and dragged.
    held = len(guest.seen)
    keys(True, "meta_l")
    to(mx, my)
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.2)

    for k in range(1, 7):
        to(mx + 20 * k, my + 80 * k // 6)
        time.sleep(0.15)

    time.sleep(0.4)
    guest.mouse_button(False)
    time.sleep(0.4)
    keys(False, "meta_l")

    moved = guest.wait_for_line("wm: moved DragProbe by Super to ",
                                "the window to move by Super", held)
    nx, ny = (int(v) for v in re.match(r"(\d+),(\d+)", moved).groups())

    if abs(nx - (x + 120)) > 3 or abs(ny - (y + 80)) > 3:
        raise Failure("Super and a drag of 120 across and 80 down "
                      "moved the window from %d,%d to %d,%d" % (x, y, nx, ny))

    guest.wait_for_line("wm: Super moved a window, so its tap opens nothing",
                        "the Super held for the move to open nothing when "
                        "let go", held)

    if "dragprobe: pressed" in guest.seen[held:]:
        raise Failure("the press held with Super reached the "
                      "window as well as moving it - the application heard "
                      "a click nobody meant for it")

    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[back:]:
            break

        time.sleep(0.3)

    return 3


def check_no_title_bar(guest):
    """**A window whose header is its title bar** (`roadmap.md` 6zj,
    `docs/nochrome.html`). Diego, 27 September: "i love the fact that the
    mokcups dont have an actual window crome above the app contents", and
    "Let's go" to the page's five answers.

    Tracker, the first window with a header to take it, opened in Plex -
    whose look says `title_bars = no`:

      the window manager says its header is its title bar, where a tabbed
      window's line says how wide the tab is, and places the three where
      the header left room: 12 in from the right and centred in its 46
      rows;
      the three are on the screen there, maximise's green first, and
      above the window is not a tab's yellow;
      a press on the header's empty band, dragged 120 across and 80 down,
      moves the window exactly that far;
      a double click on the sidebar's head maximises it, and another puts
      it back;
      the amber of the three minimises it, and - brought back by Super
      Tab - the red closes it.

    Then the rest (step 2): Preferences opened in the harness's look, with
    its tab, choosing Plex - the tab goes and the three are placed, which is
    a change of look reaching an open window - and dragged by its sidebar's
    head; and System Monitor, Log View, the Terminal and Kosmos Write opened in
    Plex, each with its header as its title bar and the three in place -
    Write's tools under its band rather than at the top - and the
    Calculator, which draws no header and is given the kit's.

    And the control: the same Tracker in the harness's own look, which
    wears title bars, has its tab, is told of no three, and a press on the
    same band dragged the same way moves nothing.
    """
    width = height = 0

    def to(px, py):
        guest.mouse_to(*_to_tablet(px, py, width, height))

    def press_drag(fx, fy, dx, dy):
        to(fx, fy)
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.3)

        for k in range(1, 7):
            to(fx + dx * k // 6, fy + dy * k // 6)
            time.sleep(0.15)

        time.sleep(0.4)
        guest.mouse_button(False)
        time.sleep(0.3)

    def click_at(cx, cy):
        to(cx, cy)
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)

    def double_at(cx, cy):
        to(cx, cy)
        time.sleep(0.4)

        for _ in range(2):
            guest.mouse_button(True)
            time.sleep(0.05)
            guest.mouse_button(False)
            time.sleep(0.1)

    def keys(down, *names):
        guest._qmp("input-send-event", {"events": [
            {"type": "key", "data": {"down": down,
                                     "key": {"type": "qcode", "data": n}}}
            for n in names]})
        time.sleep(0.2)

    def stop():
        back = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if PROMPT in guest.seen[back:]:
                break

            time.sleep(0.3)

    def open_tracker(what):
        mark = len(guest.seen)
        guest.type("wm tracker")
        line = guest.wait_for_line("wm: window Tracker at ", what, mark)
        band = guest.wait_for_line("tracker: band at ",
                                   "Tracker to say where its band is", mark)
        x, y, w, h = (int(v) for v in
                      re.match(r"(\d+),(\d+) (\d+)x(\d+)", line).groups())
        bx, by = (int(v) for v in re.match(r"(\d+),(\d+)", band).groups())
        return mark, line, x, y, w, h, bx, by

    guest.type(appearance('palette = "studio"') + ' print("nochrome" .. "-saved")')
    guest.wait_for("nochrome-saved", "save Studio for the window manager")

    try:
        mark, line, x, y, w, h, bx, by = open_tracker(
            "Tracker to open in Studio")

        if "its header the title bar" not in line:
            raise Failure("Tracker opened in Studio wearing a title bar: %r"
                          % line)

        three = guest.wait_for_line("wm: Tracker's three at ",
                                    "the three to be placed in Tracker's "
                                    "header", mark)
        lx, ly = (int(v) for v in re.match(r"(\d+),(\d+)", three).groups())

        # 62 for the three (`OUT.RUN`) and 12 in from the right; centred in
        # a header of 46 whose last row is its rule.
        if (lx, ly) != (w - 12 - 68, (46 - 1 - 20) // 2):
            raise Failure("Tracker's three are at %d,%d in a window %d wide "
                          "- wanted %d,%d" % (lx, ly, w, w - 74, 13))

        time.sleep(2.0)
        width, height, px = parse_ppm(guest.screendump())

        def rgb(qx, qy):
            at = (qy * width + qx) * 3
            return px[at], px[at + 1], px[at + 2]

        # Maximise's green, at the middle of the first disc: the window
        # manager drew the three over the header.
        r_, g_, b_ = rgb(x + lx + 9, y + ly + 9)

        if not (abs(r_ - 0x28) <= 24 and abs(g_ - 0xc8) <= 24
                and abs(b_ - 0x40) <= 24):
            raise Failure("no green disc at Tracker's maximise, %d,%d: "
                          "#%02x%02x%02x" % (x + lx + 9, y + ly + 9,
                                             r_, g_, b_))

        # And no tab above it: Plex's tab is #f2c230.
        r_, g_, b_ = rgb(x + w // 2, y - 10)

        if abs(r_ - 0xf2) <= 16 and abs(g_ - 0xc2) <= 16 and abs(b_ - 0x30) <= 24:
            raise Failure("a tab's yellow above Tracker, at %d,%d, in a look "
                          "with no title bars" % (x + w // 2, y - 10))

        # Dragged by the header's band.
        held = len(guest.seen)
        press_drag(x + bx, y + by, 120, 80)
        moved = guest.wait_for_line("wm: moved Tracker by its header to ",
                                    "Tracker to move by its header", held)
        nx, ny = (int(v) for v in re.match(r"(\d+),(\d+)", moved).groups())

        if abs(nx - (x + 120)) > 3 or abs(ny - (y + 80)) > 3:
            raise Failure("a drag of 120 across and 80 down by Tracker's "
                          "header moved it from %d,%d to %d,%d"
                          % (x, y, nx, ny))

        # A double click on the sidebar's head, which is band as well.
        at = len(guest.seen)
        double_at(nx + 100, ny + 8)
        guest.wait_for_line("wm: Tracker maximised",
                            "a double click on the sidebar's head to "
                            "maximise Tracker", at)
        at = len(guest.seen)
        time.sleep(1.5)
        double_at(0 + 100, 0 + 8)
        guest.wait_for_line("wm: Tracker restored",
                            "a second double click to put Tracker back", at)
        time.sleep(1.5)

        # The amber of the three: minimised.
        at = len(guest.seen)
        click_at(nx + lx + 22 + 9, ny + ly + 9)
        guest.wait_for_line("wm: minimised Tracker",
                            "the amber of the three to minimise Tracker", at)

        # Back with Super Tab, and the red closes it.
        keys(True, "meta_l")
        keys(True, "tab")
        keys(False, "tab")
        keys(False, "meta_l")
        time.sleep(1.5)
        at = len(guest.seen)
        click_at(nx + lx + 44 + 9, ny + ly + 9)
        guest.wait_for_line("wm: closed Tracker",
                            "the red of the three to close Tracker", at)
    finally:
        stop()
        guest.type(appearance() + ' print("nochrome" .. "-reset")')
        guest.wait_for("nochrome-reset", "put the harness's appearance back")

    # **And the harness's own look, which used to give it a tab.** One
    # window chrome since 7 October (`roadmap.md`; Diego: "we need to get rid
    # of the old window chrome as we are staying with the new one only"):
    # Tracker's header is its title bar in every look, dragged by it.
    try:
        mark, line, x, y, w, h, bx, by = open_tracker(
            "Tracker to open in the harness's look")

        if "its header the title bar" not in line:
            raise Failure("Tracker in the harness's look wears the old tab: %r"
                          % line)

        time.sleep(2.0)
        press_drag(x + bx, y + by, 120, 80)
        guest.wait_for_line("wm: moved Tracker by its header",
                            "Tracker dragged by its header in the harness's look",
                            mark)
    finally:
        stop()

    def placed(title, mark):
        """The window's line and its three, checked: its header the
        title bar, and the three 12 in from the right and centred."""
        line = guest.wait_for_line("wm: window %s at " % title,
                                   "%s to open" % title, mark)
        x, y, w, h = (int(v) for v in
                      re.match(r"(\d+),(\d+) (\d+)x(\d+)", line).groups())
        three = guest.wait_for_line("wm: %s's three at " % title,
                                    "the three to be placed in %s's header"
                                    % title, mark)
        lx, ly = (int(v) for v in re.match(r"(\d+),(\d+)", three).groups())

        if (lx, ly) != (w - 12 - 68, (46 - 1 - 20) // 2):
            raise Failure("%s's three are at %d,%d in a window %d wide - "
                          "wanted %d,%d" % (title, lx, ly, w, w - 74, 13))

        return line, x, y, w, h

    #
    # **A look chosen with a window open**: Preferences opens in the
    # harness's look with its header for a title bar, as every window has
    # since 7 October, and chooses Plex - which leaves the chrome as it is.
    # Then it is dragged by its sidebar's head, the other half of its top
    # band.
    #
    try:
        mark = len(guest.seen)
        guest.type("wm preferences:--theme studio")
        line = guest.wait_for_line("wm: window Preferences at ",
                                   "Preferences to open", mark)

        # One window chrome (7 October): its header is its title bar in the
        # harness's look too, and choosing Plex changes nothing of that.
        if "its header the title bar" not in line:
            raise Failure("Preferences opened in the harness's look wearing "
                          "the old tab: %r" % line)

        _, x, y, w, h = placed("Preferences", mark)

        time.sleep(1.5)
        width, height, _ = parse_ppm(guest.screendump())
        held = len(guest.seen)
        press_drag(x + 100, y + 8, 120, 80)
        moved = guest.wait_for_line("wm: moved Preferences by its header to ",
                                    "Preferences to move by its sidebar's "
                                    "head", held)
        nx, ny = (int(v) for v in re.match(r"(\d+),(\d+)", moved).groups())

        if abs(nx - (x + 120)) > 3 or abs(ny - (y + 80)) > 3:
            raise Failure("a drag of 120 across and 80 down by Preferences' "
                          "sidebar head moved it from %d,%d to %d,%d"
                          % (x, y, nx, ny))
    finally:
        stop()
        guest.type(appearance() + ' print("nochrome" .. "-look")')
        guest.wait_for("nochrome-look", "put the harness's appearance back")

    #
    # **Every window with a header, in Plex** - four more - **and one
    # without keeps its tab**: the Calculator has no header of the kit's to
    # hold the three or to be taken hold of. Kosmos Write draws its own
    # pixels and wore the window manager's bar in every look until 4
    # October 2026, when Diego asked why: it offers a header now, draws the
    # kit's across its top with its tools in it.
    #
    guest.type(appearance('palette = "studio"') + ' print("nochrome" .. "-all")')
    guest.wait_for("nochrome-all", "save Studio for the window manager")

    try:
        mark = len(guest.seen)
        guest.type("wm sysmon,logview,terminal,calc,writer")

        for title in ("System Monitor", "Log", "Terminal", "Untitled - Kosmos Write"):
            line, _, _, _, _ = placed(title, mark)

            if "its header the title bar" not in line:
                raise Failure("%s opened in Studio wearing a title bar: %r"
                              % (title, line))

        # Write's tools are in the header's band since 4 December 2026
        # (`hig.md` 3.3): 26 round, centred in the 45 above the rule, and
        # the dots among them.
        tool = guest.wait_for_line("writer: tool dots at ",
                                   "Write to say where its dots are", mark)

        if not re.match(r"\d+,9 26x26", tool):
            raise Failure("Write's dots are at %s in Plex - wanted 26x26 at "
                          "y 9, in the header's band" % tool)

        tool = guest.wait_for_line("writer: tool table at ",
                                   "Write to say where Table is", mark)

        if not re.match(r"\d+,9 26x26", tool):
            raise Failure("Write's Table tool is at %s in Plex - wanted 26x26 "
                          "at y 9, in the header beside the others" % tool)

        # The Calculator draws no header of its own; the kit gives it one,
        # and that is its title bar, with the three placed in it.
        line, _, _, _, _ = placed("Calculator", mark)

        if "its header the title bar" not in line:
            raise Failure("the Calculator, with no header of its own, was "
                          "not given the kit's: %r" % line)
    finally:
        stop()
        guest.type(appearance() + ' print("nochrome" .. "-done")')
        guest.wait_for("nochrome-done", "put the harness's appearance back")

    return 25


def check_direct_menu(guest):
    """A window that draws its own pixels has a menu bar, drawn above them.

    Diego's choice on 18 September, for the Super Nintendo's File menu: the
    window manager draws the strip over a direct window, as the kit draws
    `ui.menubar`, and the application's buffer is the area below it; a
    press on a title is a `menubar` event, and the application opens an
    ordinary kit menu (`strips` in `wm.lua`, `window:direct_event`).

    Not the Super Nintendo itself, which needs a ROM and this harness has
    none - game data is never in the repository. A program of its own opens
    a direct window with a File menu, Say hello and Quit, and fills its
    pixels blue. Then:

      the strip is drawn at the top and the blue starts under it, so the
      window grew by the strip rather than the strip covering the buffer;
      File, then Say hello, reaches the program's `on_choose`;
      File, then Quit, closes it - the program says so, and ends.
    """
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local wmproto = use('/Kosmos/Libraries/wmproto.lua') "
        "local win "
        "win = ui.window{ title = 'Strip', w = 240, h = 120, x = 400, y = 300, "
        "direct = true, menubar = { { title = 'File', items = { "
        "{ text = 'Say hello', on_choose = function() print('strip' .. ': said hello') end }, "
        "{ separator = true }, "
        "{ text = 'Quit', on_choose = function() print('strip' .. ': quit') win:close() end } "
        "} } } } "
        "for _ = 1, 2 do win:surface():fill(0, 0, 240, 120, 0xff3060c0) "
        "win:commit{ x = 0, y = 0, w = 240, h = 120 } end "
        "while win.running do "
        "local reply = wmproto.poll(win.handle, 10) "
        "if not reply then break end "
        "for _, ev in ipairs(reply.events or {}) do "
        "if ev.type == 'menubar' then "
        "print('strip' .. ': menubar ' .. ev.title .. ' at ' .. ev.x .. ' ' .. ev.y) end "
        "if not win:direct_event(ev) and ev.type == 'close' then win:close() end "
        "end end "
        "print('strip' .. ': gone')"
    )
    guest.type("fs.write('/Temporary/strip.lua', %r)" % program)
    time.sleep(1.0)
    mark = len(guest.seen)
    guest.type("wm /Temporary/strip.lua")

    def said(text, seconds=20):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()

            if text in guest.seen[mark:]:
                return True

            time.sleep(0.3)

        return False

    if not said("wm: window Strip at"):
        raise Failure("the direct window with a menu bar never opened:\n"
                      + guest.seen[mark:][-800:])

    placed = re.search(r"wm: window Strip at (\d+),(\d+) (\d+)x(\d+)",
                       guest.seen[mark:])
    x, y, w, h = (int(v) for v in placed.groups())
    strip = h - 120
    blue = (0x30, 0x60, 0xc0)
    width, height, _ = parse_ppm(guest.screendump())

    def at(px, xx, yy):
        o = (yy * width + xx) * 3
        return tuple(px[o:o + 3])

    def drawn(w_, h_, px):
        below = at(px, x + w - 20, y + strip + 4)
        above = at(px, x + w - 20, y + strip - 6)

        return px if (below == blue and above != blue) else None

    if not 16 <= strip <= 48:
        raise Failure("the window is %d tall for a 120-row buffer, so no menu "
                      "bar was added above it" % h)

    settle(guest, drawn, "the menu bar is not drawn above the window's own "
           "pixels: the blue does not start %d rows down, under a strip that "
           "is not blue" % strip)

    def click(cx, cy):
        guest.mouse_to(*_to_tablet(cx, cy, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)
        time.sleep(0.6)

    def choose(row, marker, separators=0):
        before = len(guest.seen)
        # The menus are in the header's band now (one window chrome, 7
        # October): File where the kit says it drew it.
        told = re.findall(r"ui: Strip's menus in its header: File (\d+),(\d+)",
                          guest.seen)
        fx, fy = (int(v) for v in told[-1]) if told else (4 + 10, strip // 2)
        click(x + fx, y + fy)

        if not said("strip: menubar File at", 15) \
                or "strip: menubar File at" not in guest.seen[before:]:
            raise Failure("a press on File in the strip did not reach the "
                          "program as a menubar event:\n"
                          + guest.seen[before:][-600:])

        where = re.findall(r"strip: menubar File at (\d+) (\d+)",
                           guest.seen[before:])[-1]
        mx, my = int(where[0]), int(where[1])
        time.sleep(1.0)

        # The kit's rows are `MENU_ROW`, the fixed layout's (`menu_metrics`),
        # after a two-row border; `row` counts from one, as `menu_mouse`
        # does. This said 22 - "a glyph and six" - a size the rows had not
        # been since the layout was fixed, and it worked while row 3 at 22
        # still landed inside row 3 at 24.
        click(mx + 20, menu_row_middle(my, row, separators))

        deadline = time.monotonic() + 15

        while marker not in guest.seen[before:] and time.monotonic() < deadline:
            time.sleep(0.3)
            guest._read_available()

        if marker not in guest.seen[before:]:
            raise Failure("File, then row %d, did not reach the program's "
                          "on_choose:\n%s" % (row, guest.seen[before:][-600:]))

    choose(1, "strip: said hello")

    #
    # **The menu is as tall as what is in it** (`roadmap.md` 6zc): two items
    # and a separator between them, so two rows, a third of one and the two
    # pixels of edge at each end - 78, where a separator a whole row tall
    # made it 100. The window manager says the size it opened. Quit, below
    # the separator, is then pressed where it now is.
    #
    sizes = re.findall(r"wm: menu of Strip at -?\d+,-?\d+ (\d+)x(\d+)",
                       guest.seen[mark:])
    want = 2 + 2 * MENU_ROW + MENU_SEP + 2

    if not sizes or int(sizes[-1][1]) != want:
        raise Failure("the Strip's File menu - two items and a separator - "
                      "is not %d pixels tall, which a separator a third of a "
                      "row makes it: the window manager opened %r"
                      % (want, sizes[-1] if sizes else None))

    choose(3, "strip: gone", separators=1)

    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[back:]:
            break

        time.sleep(0.3)

    return 4


def check_appearance(guest):
    """**The look, chosen in Preferences, at the size it was drawn.**

    This was the Appearance panel's phase, and the panel is gone: on 24
    September its look, wallpaper and scale folded into Preferences'
    Appearance page, which `docs/preferences.html` draws and Diego asked to
    be "pixel perfect as the html mockups" (`roadmap.md` 5zp). So the
    window is held to its size - the drawing's column, at 740 by 680 since
    Diego found the drawing's 840 by 920 too big - which it says as it
    opens, and it offers exactly the looks `themes.lua` ships.
    """
    mark = len(guest.seen)

    guest.type("wm preferences")
    line = guest.wait_for_line("preferences: ",
                               "Preferences to lay itself out", mark)
    said = re.match(r"(\d+)x(\d+), (\d+) looks, (\S+)", line)

    if not said:
        raise Failure("Preferences said %r, which is not a layout" % line)

    width, height, looks = (int(said.group(1)), int(said.group(2)),
                            int(said.group(3)))
    checks = 1

    #
    # **Sized from the screen, since 18 October 2026** - Diego, on the
    # M700: "the prerences app needs to default to a wider size as its too
    # compressed now", "measure the current width so we adapt the panels to
    # the current width as default". Half the screen's width between 740 -
    # his call of 24 September, "too big with a lot of whitespace unused",
    # stays the floor - and 1000; the screen's height less 200 between 680
    # and 860. The screen's size is the window manager's word.
    #
    screen = re.search(r"the window server answers, the screen (\d+)x(\d+)", guest.seen)
    sw, sh = (int(screen.group(1)), int(screen.group(2))) if screen else (1480, 880)
    want = (max(740, min(1000, sw // 2)), max(680, min(860, sh - 200)))

    if (width, height) != want:
        raise Failure("Preferences is %dx%d on a %dx%d screen; it is %dx%d - half the "
                      "screen's width and its height less 200, within 740-1000 by 680-860"
                      % (width, height, sw, sh, want[0], want[1]))

    checks += 1

    #
    # **Six, and the number is Diego's to move.** This asked for four and
    # was right to: "Let's just make 3 or 4 good design options in colors and
    # fonts and stick to those", 22 September. Endeavour is the fifth and he
    # asked for it by name on 23 September, with two screenshots of a GNOME
    # desktop beside him (`roadmap.md` 5zk).
    #
    # The check stays a number rather than becoming `len(themes.order)`,
    # because what it is guarding is that nobody adds a sixth without a
    # conversation - and a check that counts whatever is there guards
    # nothing.
    #
    # **Six since 3 October**: Night, which he asked for by name with
    # photographs of Googlebook, and named - "4. night" (`roadmap.md`, a dock
    # at the bottom). The sixth had its conversation.
    #
    # **Eleven since 8 October**: Diego, "add 5 more theme colors, 3 dark
    # ones and 2 light ones" - Aurora, Amethyst, Ember, Sakura and Meadow.
    #
    # **Twelve since 17 November**: Starlight, the look the Starlight desktop
    # wears and offered among the others - Diego, "yes to starlight but dont
    # replace the current astra one" (`docs/astra.md`, *Identity*).
    #
    # **Fourteen since 18 November**: Liquid Glass and Liquid Glass Night,
    # today's Astra made of glass - "Love the Liquid Glass!".
    #
    # **Six again since 1 December 2026**: "we will leave just 6 theme looks
    # to select", with Liquid Glass Night renamed Night.
    #
    # **Five since the same evening**: "i think we should just stick with 5
    # themes", "remove night theme".
    #
    if looks != 5:
        raise Failure("Preferences offers %d looks; there are five - Starlight, "
                      "Endeavour, Aurora, Studio and Meadow" % looks)

    checks += 1

    #
    # **And the desktop is stopped again**, which is the phase's own
    # housekeeping and not a detail: every phase in this part shares one
    # machine, and a desktop that is left running owns the console - so the
    # next phase types `wm snes:--scale 3` at a window manager instead of a
    # shell and hears nothing back. That is exactly how this phase failed
    # the suite the first time it ran beside others.
    #
    # **Waited for from the stop, not from the phase's start.** `mark` was
    # taken before `wm preferences` was typed, and the prompt that command
    # was typed at is after it - so this wait was over before it began, and
    # the next command raced the window manager's exit: twice on x86 on 22
    # September, a stray `q` at the prompt and the next look never chosen
    # (`testing.md` 18.145).
    #
    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    end = time.monotonic() + 15

    while time.monotonic() < end:
        guest._read_available()

        if PROMPT in guest.seen[back:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Super+Control+Q did not get the screen back after the "
                      "Appearance panel")

    checks += check_theme_plex(guest)
    checks += check_theme_events(guest)
    checks += check_deskbar_fixed(guest)

    return checks


def check_deskbar_fixed(guest):
    """**The Deskbar is 32 pixels, whatever was saved** (`roadmap.md` 5v).

    For an afternoon it was 36, 44 or 52, chosen in Appearance and kept in
    `/Home/Preferences/appearance`; then Diego, on the ThinkPad on 22 September: "Taskbar
    size should not be changeable let's make it fixed at 32". A `/Home`
    written by 0.10.111 still says `bar_h = 52`, so that is what is saved
    here, and a desktop started over it has to paint the bar to its 32nd
    row and leave the 35th to the desk.

    **In Studio, whose Deskbar is its tab's orange** (`roadmap.md` 5y).
    Diego: "the deskbar tab color should be yellow or at least the same
    color of the acccent color of the theme". This was Plex's yellow until
    Plex went with the looks on 1 December 2026; Studio's tab is `#e8833a`.
    The bar is a gradient, so its last row is near the tab's colour rather
    than on it. The later of two `palette` keys in the table is the one
    Lua keeps.
    """
    guest.type(appearance('bar_h = 52, palette = "studio"')
               + ' print("height" .. "-saved")')
    guest.wait_for("height-saved", "save a Deskbar height of 52, as 0.10.111 "
                   "did")
    guest.type("wm deskbar")

    def fixed_bar(w, h, px):
        inside = (31 * w + w // 2) * 3
        below = (34 * w + w // 2) * 3

        # Studio's tab orange at the bar's last row, and its desk below.
        def yellow(r_, g_, b_):
            return (abs(r_ - 0xe8) <= 12 and abs(g_ - 0x83) <= 12
                    and abs(b_ - 0x3a) <= 16)

        if yellow(*px[inside:inside + 3]) and not yellow(*px[below:below + 3]):
            return True

        return None

    try:
        settle(guest, fixed_bar, "a desktop started in Studio over a saved "
               "height of 52 never drew a Deskbar 32 pixels tall in Studio's "
               "tab orange", seconds=30)
    finally:
        stop_desktop(guest)
        guest.type(appearance() + ' print("height" .. "-reset")')
        guest.wait_for("height-reset", "put the harness's appearance back")

    return 2


def stop_desktop(guest):
    """Super+Control+Q, and the prompt back - the phases above spell it out."""
    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[back:]:
            break

        time.sleep(0.3)


def cursor_held(guest, mark):
    """**The pointer, drawn by the display when it can** (`roadmap.md` 4h b),
    asked of the desktop `check_desktop` has up.

    Under virtio-gpu the window manager hands its arrow to the device once and
    from then on sends only the pointer's place: the device draws it over the
    screen, so a move composes no frame and the arrow is in no frame at all.
    On ramfb, which has no pointer of its own, it composites the arrow into
    every frame as it always did.

    QEMU's screendump is the device's image without its cursor - QEMU's
    display draws that on top - so the check is the frame: the same spot
    with the pointer on it and then away from it. Drawn by the display, the
    two are the same pixels; composited, the arrow is in the first and not
    the second. And the window manager says which it is doing, which must be
    the display's under virtio-gpu and composited on ramfb.

    Part of the desktop's phase rather than one of its own: it needs the
    same desktop, and starting and stopping one for it cost the gate half a
    minute a board.
    """
    said = None

    for line in guest.seen[mark:].splitlines():
        if line.startswith("wm: the pointer "):
            said = line.strip()

    expected = ("wm: the pointer drawn by the display" if _VIRTIO_GPU
                else "wm: the pointer composited")

    if said != expected:
        raise Failure(f"the window manager should have said {expected!r} on "
                      f"{'virtio-gpu' if _VIRTIO_GPU else 'ramfb'}, and said "
                      f"{said!r}.\n" + guest.seen[mark:][-800:])

    w, h, _ = parse_ppm(guest.screendump())
    spot = (w // 2, h // 2 + 40)

    def frame_at():
        _, _, at = pixel_reader(guest.screendump())
        return [at(spot[0] + dx, spot[1] + dy) for dy in range(16) for dx in range(10)]

    guest.mouse_to(*_to_tablet(spot[0], spot[1], w, h))
    time.sleep(1.0)
    on = frame_at()
    guest.mouse_to(*_to_tablet(40, h - 40, w, h))
    time.sleep(1.0)
    away = frame_at()
    changed = sum(1 for a, b in zip(on, away) if a != b)

    if _VIRTIO_GPU and changed:
        raise Failure(f"the arrow is in the frame: {changed} of 160 pixels where "
                      f"the pointer was differ from the same spot with it away - "
                      f"composited, where the display was said to draw it")

    if not _VIRTIO_GPU and changed < 40:
        raise Failure(f"the composited arrow is not in the frame: {changed} of 160 "
                      f"pixels where the pointer was differ from the same spot "
                      f"with it away")

    print(f"cursor: {said[4:]}, {changed} of 160 pixels where it was differ "
          f"without it", flush=True)
    return 1


def check_starting(guest):
    """**What is starting breathes on the Deskbar** (`docs/launching.html`).

    Diego, 29 September: "When launching an app we do need some indicator
    of the app loading" - "the user might think it didn't actually launch
    and might try again" - and his choice of the three drawn, "the app
    breathing launcher indicator". The window manager lists a program from
    the request until its first window (`starting`), and the Deskbar gives
    it a button whose picture breathes between a third and all of itself.

    A program that waits five seconds before opening its window is started
    from inside the desktop with `wait = false`, as the Deskbar starts one.
    The Deskbar has to say it is starting; its button - on the left half of
    the bar, where only task buttons are, away from the clock and the
    meters - has to change between looks while it starts; and once the
    window has opened, the same place has to hold still.
    """
    slow = ("local ui = use('/Kosmos/Libraries/ui.lua') "
            "sys.sleep(5 * ((sys.info() or {}).tick_hz or 100)) "
            "local w = ui.window{ title = 'Slow', w = 240, h = 90, x = 600, "
            "y = 400 } w:run()")
    starter = ("sys.sleep((sys.info() or {}).tick_hz or 100) "
               "fs.send('/Running/wm', { type = 'launch', "
               "program = '/Temporary/slow.lua', wait = false })")

    guest.type('fs.write("/Temporary/slow.lua", [=[' + slow + ']=])')
    time.sleep(0.5)
    guest.type('fs.write("/Temporary/starter.lua", [=[' + starter + ']=])')
    time.sleep(0.5)

    mark = len(guest.seen)
    guest.type("wm deskbar,/Temporary/starter.lua")

    try:
        guest.wait_for_line("deskbar: Slow is starting",
                            "the Deskbar's starting button", since=mark)
    except Failure:
        stop_desktop(guest)
        raise

    def bar_left():
        width, _, px = parse_ppm(guest.screendump())
        rows = []

        for y in range(4, 28):
            rows.append(px[(y * width) * 3:(y * width + width // 2) * 3])

        return b"".join(rows)

    looks = [bar_left()]

    for _ in range(2):
        time.sleep(0.35)
        looks.append(bar_left())

    breathed = len(set(looks)) > 1
    opened = "wm: window Slow at" in guest.seen[mark:]

    if not opened:
        deadline = time.monotonic() + 15

        while time.monotonic() < deadline and "wm: window Slow at" not in guest.seen[mark:]:
            time.sleep(0.3)
            guest._read_available()

        opened = "wm: window Slow at" in guest.seen[mark:]

    time.sleep(0.8)
    still = [bar_left()]
    time.sleep(0.45)
    still.append(bar_left())

    stop_desktop(guest)

    if not breathed:
        raise Failure(
            "the Deskbar's button for a program that was starting did not change "
            "across three looks of the bar - its picture has to breathe while "
            "the program starts (`docs/launching.html`, `pace_breathing` and "
            "`breath` in deskbar.lua).")

    if not opened:
        raise Failure("the slow program's window never opened.")

    if still[0] != still[1]:
        raise Failure(
            "the Deskbar kept changing after the program's window opened: its "
            "button has to stop breathing when the window's own takes its place.")

    return 3


def check_theme_events(guest):
    """**Four theme events reach a window that was not polling.**

    A theme event is a whole palette and five faces, several hundred bytes,
    and the window manager filled a poll's reply by *count* - twelve events -
    so three of them already made a reply that would not fit in a message.
    On the ThinkPad on 22 September that was `wm: reply for poll failed:
    value does not fit in a message`, and the window's events were gone.

    A program opens a window, sends the window manager four theme messages
    that change nothing - the palette and faces already in force - so four
    theme events queue for it, and then polls. All four have to arrive,
    across however many replies it takes.
    """
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local wmproto = use('/Kosmos/Libraries/wmproto.lua') "
        "local w = ui.window{ title = 'Events', w = 200, h = 80, "
        "x = 100, y = 600 } "
        "for _ = 1, 4 do fs.send('/Running/wm', { type = 'theme', "
        "palette = ui.theme.current(), fonts = ui.theme.fonts }) end "
        "local got, polls = 0, 0 "
        "while got < 4 and polls < 20 do "
        "local r = wmproto.poll(w.handle, 20) "
        "polls = polls + 1 "
        "if not r then break end "
        "for _, ev in ipairs(r.events or {}) do "
        "if ev.type == 'theme' then got = got + 1 end end end "
        "print('theme' .. '-events: ' .. got .. ' in ' .. polls)"
    )
    guest.type("fs.write('/Temporary/events.lua', %r)" % program)
    time.sleep(1.0)
    mark = len(guest.seen)
    guest.type("wm events,/Temporary/events.lua")

    try:
        said = guest.wait_for_line("theme-events: ",
                                   "a window to count its theme events", mark)
    finally:
        back = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if PROMPT in guest.seen[back:]:
                break

            time.sleep(0.3)

    if not said.startswith("4 in "):
        raise Failure("a window sent four theme events received %r - a "
                      "reply that did not fit took the rest with it" % said)

    return 1


# The faces every look wears, Plex's as Diego chose them on 22 September
# (`theme.default_fonts`); Studio stands in for Plex since 1 December 2026.
PLEX_HELD = ("ui=ibmplexsans/18 title=ibmplexsans-semibold/18 "
             "text=ibmplexsans/18 mono=ibmplexmono/16 "
             "heading=ibmplexsans-semibold/18 label=ibmplexsans-medium/18")


def check_theme_plex(guest):
    """**A theme chooses its faces** (`roadmap.md` 5s).

    Diego, 21 September: "a theme is a complete color scheme + font
    selection". The theme file is held on the host by `test_theme.lua`;
    what only a machine can show is the rest of the path - the panel taking
    the theme's five faces, the window manager loading every one of them,
    and the choice written down. So `wm preferences:--theme plex` chooses it
    the way a press on its swatch does, and prints what the window manager
    says it *holds*, which is what was loaded rather than what was asked
    for: a face the image lacks would show there as the previous one.

    Then `/Home/Preferences/appearance` is read back for the palette's name and a face;
    a fresh desktop is asked what it wears, since a theme that does not
    survive a restart is not a setting; and the harness's own appearance is
    put back, since every phase after this one measured its rows in the
    faces that file pins.
    """
    mark = len(guest.seen)

    guest.type("wm preferences:--theme studio")

    try:
        line = guest.wait_for_line("preferences: theme studio",
                                   "Preferences to choose Studio", mark)

        if not line.startswith("applied, held "):
            raise Failure("choosing Studio was not applied: %r" % line)

        held = line[len("applied, held "):]

        # As a set: the panel lists its roles in its own order, which is
        # not the point.
        if sorted(held.split()) != sorted(PLEX_HELD.split()):
            raise Failure("choosing Studio left the window manager holding %r, "
                          "not the looks' faces %r" % (held, PLEX_HELD))
    finally:
        back = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if PROMPT in guest.seen[back:]:
                break

            time.sleep(0.3)

    mark = len(guest.seen)
    guest.type('local a = fs.read("/Home/Preferences/appearance") '
                'print("saved" .. ": " .. tostring(a and a.palette) .. " " '
                '.. tostring(a and a.fonts ~= nil))')
    saved = guest.wait_for_line("saved: ",
                                "the saved appearance to be read back", mark)

    #
    # **And still Plex after a restart**, which is what a theme is for. The
    # window manager applied a saved theme by name and knew only the two
    # palettes compiled into `theme.lua`, so Photon, BeOS, Platinum, IRIX
    # and Plex were written down faithfully and came back as `dark` - with
    # nothing said. A fresh desktop is asked which theme it wears and which
    # heading face it holds.
    #
    #
    # And the fixed layout reaching an application (`roadmap.md` 5x): a
    # list's row is 24 whatever the face, and a button given no size is its
    # words and 16 either side, 28 tall.
    #
    program = ("local ui = use('/Kosmos/Libraries/ui.lua') "
               "local w = ui.window{ title = 'Spacing', w = 200, h = 90, "
               "x = 900, y = 500 } "
               "local l = ui.list{ x = 0, y = 0, w = 100, h = 60, "
               "items = { 'a' } } "
               "local b = ui.button{ text = 'Probe' } "
               "local r = fs.send('/Running/wm', { type = 'theme' }) "
               "local h = r and r.held and r.held.heading "
               "print('theme' .. '-now: ' .. tostring(r and r.palette) .. ' ' "
               ".. tostring(h and (h.font .. '/' .. h.px))) "
               "print('theme' .. '-space: ' .. l:row_height() "
               ".. ' ' .. (b.w - gfx.measure('Probe')) .. ' ' .. b.h)")
    guest.type("fs.write('/Temporary/themenow.lua', %r)" % program)
    time.sleep(1.0)
    mark = len(guest.seen)
    guest.type("wm themenow,/Temporary/themenow.lua")

    try:
        now = guest.wait_for_line("theme-now: ",
                                  "the restarted desktop to say its theme",
                                  mark)
        space = guest.wait_for_line("theme-space: ",
                                    "an application to measure Plex's "
                                    "spacing", mark)
    finally:
        back = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if PROMPT in guest.seen[back:]:
                break

            time.sleep(0.3)

        guest.type(appearance() + ' print("plex" .. "-reset")')
        guest.wait_for("plex-reset", "put the harness's appearance back")

    # The look and nothing of its parts: faces come with the look, so
    # none are written down to outlive it.
    if saved != "studio false":
        raise Failure("/Home/Preferences/appearance holds %r after choosing Studio - "
                      "wanted the look's name and no faces of its own" % saved)

    if now != "studio ibmplexsans-semibold/18":
        raise Failure("a desktop started with Studio saved wears %r - the "
                      "theme was written down and did not come back" % now)

    # The drawings' fixed layout since 0.10.149: a row 32, a button its
    # words and 26 (12 either side and the rule), 31 tall. It was 24, 32, 28.
    if space != "32 26 31":
        raise Failure("under Plex a list's row is %s, a button its words and "
                      "%s, and %s tall - the fixed layout is 32, 26 and 31"
                      % tuple((space.split() + ["?", "?", "?"])[:3]))

    return 5


def check_tabs(guest):
    """The title bar: across the whole window, and a maximise box greyed.

    Diego, 22 September: "i want to switch back the tabs from be os style
    to full width", and "when a window cant be maximixed we shouldnt remove
    the button we should just gray it out and disable it". Two windows of
    one program that draw their own pixels - so neither can be maximised -
    Behind (blue) and Front (green) on top of it, placed so the row of
    Front's title bar lies across Behind's body; and a `/Home/Preferences/appearance`
    that still says `tabs = "beos"`, as the old panel wrote it:

      the point where a BeOS tab would have ended, in Front's title row, is
      the band - across, whatever was saved (since 7 October the band the
      kit draws in a direct window's top rows, and no tab at all);
      the window manager says Front is headed, 46 taller than it drew;
      Front's maximise light is there, grey;
      and a press on it that drags does nothing - before, with no box
      there, the same press took the window by its title and moved it.

    Front is only a third over Behind: more than half and the window
    manager would open it somewhere it is not buried.
    """
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local wmproto = use('/Kosmos/Libraries/wmproto.lua') "
        "local back = ui.window{ title = 'Behind', w = 700, h = 400, x = 300, "
        "y = 250, direct = true } "
        "local front = ui.window{ title = 'Front', w = 500, h = 150, x = 350, "
        "y = 640, direct = true } "
        "for _ = 1, 2 do back:surface():fill(0, 0, 700, 400, 0xff3060c0) "
        "back:commit{ x = 0, y = 0, w = 700, h = 400 } "
        "front:surface():fill(0, 0, 500, 150, 0xff30a040) "
        "front:commit{ x = 0, y = 0, w = 500, h = 150 } end "
        "print('tabs' .. ': ready') "
        "while back.running and front.running do "
        "local r = wmproto.poll(front.handle, 1) if not r then break end "
        "for _, ev in ipairs(r.events or {}) do "
        "if ev.type == 'mouse' and ev.action == 'press' then "
        "print('tabs' .. ': front pressed') back:close() front:close() end end "
        "r = wmproto.poll(back.handle, 0) if not r then break end "
        "end print('tabs' .. ': gone')"
    )
    # In pieces: a line typed at the prompt is cut at about a kilobyte.
    guest.type("TABS_SRC = ''")

    for at in range(0, len(program), 600):
        guest.type("TABS_SRC = TABS_SRC .. %r" % program[at:at + 600])
        time.sleep(0.3)

    guest.type("fs.write('/Temporary/tabs.lua', TABS_SRC) print('tabs' .. '-written')")
    guest.type(appearance('tabs = "beos"') + ' print("tabs" .. "-saved")')
    guest.wait_for("tabs-saved", "save the old panel's tab shape")
    time.sleep(1.0)
    mark = len(guest.seen)
    guest.type("wm /Temporary/tabs.lua")

    def said(text, seconds=25):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()

            if text in guest.seen[mark:]:
                return True

            time.sleep(0.3)

        return False

    try:
        if not said("tabs: ready") or not said("wm: window Front at"):
            raise Failure("the two windows for the title bar never opened:\n"
                          + guest.seen[mark:][-800:])

        front = re.search(r"wm: window Front at (\d+),(\d+) (\d+)x(\d+), its "
                          r"header the title bar", guest.seen[mark:])
        behind = re.search(r"wm: window Behind at (\d+),(\d+) (\d+)x(\d+), its "
                           r"header the title bar", guest.seen[mark:])

        if not front or not behind:
            raise Failure("the window manager did not say where Front and "
                          "Behind are, each headed by the band the kit "
                          "draws:\n" + guest.seen[mark:][-800:])

        fx, fy, fw, fh = (int(v) for v in front.groups())
        bx, by, bw, bh = (int(v) for v in behind.groups())

        if fh != 150 + KIT_HEAD:
            raise Failure("Front is %d tall - wanted its 150 and the band's "
                          "%d above them" % (fh, KIT_HEAD))

        #
        # **Since one window chrome (7 October) a direct window's title bar
        # is a band the kit draws in its own top rows**, and the old
        # panel's `tabs = "beos"` has nothing left to shape. So the band
        # runs across: at six tenths of Front's width, in the band's row and
        # over Behind's body, the pixel is neither Front's green nor
        # Behind's blue - it is the band.
        #
        px, py = fx + fw * 6 // 10, fy + KIT_HEAD // 2

        if not (bx <= px < bx + bw and by <= py < by + bh):
            raise Failure("Front's band does not lie over Behind, so "
                          "the check has nothing to look through")

        width, height, _ = parse_ppm(guest.screendump())

        def pixel(x, y):
            _, _, px_ = parse_ppm(guest.screendump())
            o = (y * width + x) * 3
            return tuple(px_[o:o + 3])

        time.sleep(1.5)
        across = pixel(px, py)

        if across in ((0x30, 0xa0, 0x40), (0x30, 0x60, 0xc0)):
            raise Failure("Front's band is %r at six tenths across - a "
                          "window's own pixels or the one behind, not a band "
                          "across the whole window" % (across,))

        #
        # The maximise light, greyed. A headed window's three are where
        # every header puts them (`OUT.lights_at`): their run 68 wide
        # (`OUT.RUN`), 12 in from the right, centred in the band's 46 -
        # and maximise is the first, in a box 20 across. A maximise that
        # cannot be used is a grey one where a working one is green.
        #
        zx, zy = fx + fw - 12 - 68, fy + (KIT_HEAD - 1 - 20) // 2
        glyph = pixel(zx + 10, zy + 10)
        green = (0x28, 0xc8, 0x40)

        if glyph == green or max(glyph) - min(glyph) > 24:
            raise Failure("Front cannot be maximised and its maximise "
                          "circle's middle is %r - wanted it grey, not the "
                          "green %r of one that works, nor anything else "
                          % (glyph, green))

        # Pressed and dragged, it does nothing: Front's body stays put.
        corner = pixel(fx + 6, fy + KIT_HEAD + 6)
        guest.mouse_to(*_to_tablet(zx + 10, zy + 10, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)

        for step in range(1, 7):
            guest.mouse_to(*_to_tablet(zx + 9 - 12 * step, zy + 9 + 12 * step,
                                       width, height))
            time.sleep(0.1)

        guest.mouse_button(False)
        time.sleep(1.5)
        after = pixel(fx + 6, fy + KIT_HEAD + 6)

        if corner != (0x30, 0xa0, 0x40) or after != corner:
            raise Failure("a press on Front's greyed maximise light, dragged, "
                          "moved the window: its body's corner was %r and is %r"
                          % (corner, after))

        guest.mouse_to(*_to_tablet(fx + fw // 2, fy + fh // 2, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)
        said("tabs: gone", 10)
    finally:
        stop_desktop(guest)
        guest.type(appearance() + ' print("tabs" .. "-reset")')
        guest.wait_for("tabs-reset", "put the harness's appearance back")

    return 4


def check_corners(guest):
    """**A rounded window's corners show what is behind them, after a move
    onto its own old place** (`roadmap.md` 5zr, `ui.md` 16.22).

    Diego, 24 September, with a photograph of Photo's bottom-right corner:
    "There seems to be an issue with rounded corners in that app". Its own
    dark page showed outside the curve. The compositor's culling cut each
    opaque window's whole frame rectangle out of what it painted behind, so
    under a rounded corner nothing was painted and the corner was put back
    from whatever the backbuffer last held - which was that window's own
    page when `tile` had moved it up and to the left onto itself.

    So: a window filled red, moved thirty up and thirty left once it has
    drawn, and the pixel just inside its frame's new bottom-right corner -
    outside the curve - has to be the desk, not red. The control is the
    build before `OUT.uncover`, where that pixel is red.

    **And a menu's corners.** A menu is composed in a loop of its own and
    was never rounded there, while the kit drew a rounded line inside it -
    so once a flat control stopped filling its square, a menu's corners
    were its surface's dark ground (seen with the ui face at 18, 24
    September). The window opens a menu over the desk and its four corner
    pixels have to be the desk. The control is the build before the menu
    loop kept and put back its corners, where they are the menu's own.
    """
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local w = ui.window{ title = 'Corner', w = 240, h = 140, "
        "x = 400, y = 300 } "
        "if not w then return end "
        "local v = ui.view{ x = 0, y = 0, w = 240, h = 140 } "
        "function v:draw(g) g:fill(0, 0, self.w, self.h, 0xffe03030) end "
        "w:add(v) "
        "local n = 0 "
        "function w:on_frame() n = n + 1 "
        "if n == 20 then w:move(370, 270) print('corner' .. ': moved') end "
        "if n == 30 then local m = w:open_menu(700, 300, "
        "{ { text = 'One' }, { text = 'Two' } }) "
        "if m then print(('corner' .. '-menu: %d %d %d %d')"
        ":format(m.x, m.y, m.w, m.h)) end end "
        "return false end "
        "w:run()"
    )
    guest.type("fs.write('/Temporary/corner.lua', %r)" % program)
    mark = len(guest.seen)
    guest.type("wm /Temporary/corner.lua")

    deadline = time.monotonic() + 40

    while time.monotonic() < deadline:
        guest._read_available()

        if "corner: moved" in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        stop_desktop(guest)
        raise Failure("the corner window never moved itself:\n"
                      + guest.seen[mark:][-800:])

    try:
        time.sleep(2.0)
        width, height, px = parse_ppm(guest.screendump())

        def at(x, y):
            o = (y * width + x) * 3
            return tuple(px[o:o + 3])

        # The frame's new bottom-right corner, `FRAME` outside the content,
        # and one pixel in from it: outside any curve a corner has.
        cx, cy = 370 + 240 + FRAME - 1, 270 + 140 + FRAME - 1
        desk = at(10, 700)
        corner = at(cx, cy)

        if corner == (0xe0, 0x30, 0x30) or corner != desk:
            raise Failure(
                "outside the moved window's bottom-right curve is %r where "
                "the desk is %r - what showed there is what the backbuffer "
                "held before, because nothing behind a rounded corner was "
                "painted" % (corner, desk))

        line = guest.wait_for_line("corner-menu: ", "the window to open a "
                                   "menu over the desk", mark)
        mx, my, mw, mh = (int(v) for v in line.split()[:4])
        time.sleep(1.5)
        width, height, px = parse_ppm(guest.screendump())

        for x, y in ((mx, my), (mx + mw - 1, my), (mx, my + mh - 1),
                     (mx + mw - 1, my + mh - 1)):
            if at(x, y) != desk:
                raise Failure(
                    "the corner of a menu at %d,%d %dx%d is %r at %d,%d "
                    "where the desk behind it is %r - a menu's corners are "
                    "not rounded" % (mx, my, mw, mh, at(x, y), x, y, desk))
    finally:
        stop_desktop(guest)

    return 2


def check_shadow(guest):
    """**A window casts a shadow, and takes it with it when it moves.**

    Shadows were made fast on 24 September by clipping them to the rectangle
    being composed (`testing.md` 18.165) - and the window manager hands each
    window only its frame's visible part, so the shadow, which lies outside
    the frame, was clipped to nothing. Diego: "the new drop shadow does not
    work". Nothing here had ever looked for one.

    So: shadows on, a window that moves itself 250 right and 30 down once
    it has drawn - far enough that its new shadow cannot reach where the old
    one was - and then the pixels just under its frame where it is now have
    to be darker than the desk in every channel, and where its shadow was
    before the move have to be the desk again. The control
    is the build that clipped the shadow to the frame, which shows none.
    """
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local w = ui.window{ title = 'Shade', w = 240, h = 140, "
        "x = 400, y = 300 } "
        "if not w then return end "
        "local n = 0 "
        "function w:on_frame() n = n + 1 "
        "if n == 20 then w:move(650, 330) print('shade' .. ': moved') end "
        "return false end "
        "w:run()"
    )
    guest.type("fs.write('/Temporary/shade.lua', %r)" % program)
    guest.type(appearance("shadow = true") + ' print("shadow" .. "-on")')
    guest.wait_for("shadow-on", "switch shadows on")
    mark = len(guest.seen)
    guest.type("wm /Temporary/shade.lua")

    deadline = time.monotonic() + 40

    while time.monotonic() < deadline:
        guest._read_available()

        if "shade: moved" in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        stop_desktop(guest)
        raise Failure("the shadowed window never moved itself:\n"
                      + guest.seen[mark:][-800:])

    try:
        time.sleep(2.0)
        width, height, px = parse_ppm(guest.screendump())

        def at(x, y):
            o = (y * width + x) * 3
            return tuple(px[o:o + 3])

        desk = at(10, 700)

        # Six under the frame's bottom edge, in the middle of it: inside a
        # shadow's band whatever its spread, and clear of the rounding.
        now = at(650 + 120, 330 + 140 + FRAME + 6)
        was = at(400 + 20, 300 + 140 + FRAME + 6)

        if not all(now[i] < desk[i] for i in range(3)):
            raise Failure("under the window's frame is %r where the desk is "
                          "%r - no shadow is being cast" % (now, desk))

        if was != desk:
            raise Failure("where the window's shadow was before it moved is "
                          "%r, not the desk's %r - the shadow was left "
                          "behind" % (was, desk))
    finally:
        stop_desktop(guest)
        guest.type(appearance() + ' print("shadow" .. "-off")')
        guest.wait_for("shadow-off", "put the harness's appearance back")

    return 2


def check_wheel(guest):
    """**The scroll wheel scrolls what is under the pointer.**

    Diego, 24 September: "add scrollwheel mouse suppor to tracker and apps
    so i can scroll a list of files in tracker without going to the
    scrollbars all the time" (`roadmap.md` 5zv). A notch crosses every
    layer - the virtio tablet's wheel, the pointer the kernel reports, the
    window manager posting it to the window under the pointer, and the kit
    handing it to the deepest view that scrolls - and a break in any of them
    is a wheel that does nothing, with nothing to say why.

    The gallery's list shows three of its five rows with the first one
    selected. The pointer goes over the list *without a click*, because the
    wheel follows the pointer and not the focus, and one notch down scrolls
    it by `ui.WHEEL_ROWS`: the selection bar has to leave the list. A notch
    up has to bring it back to the row it was on.

    **Its first run was its control, and found the bug it exists for.** The
    wheel reached the kernel's pointer and stopped at the console: its reply
    to the window manager's `wait` (`conproto.h`) had no field for it, so
    every layer below and above was right and the bar did not move.
    """
    mark = len(guest.seen)
    guest.type("wm gallery")
    started(guest)
    laid = gallery_layout(guest, mark)
    lx, ly, lw, lh = laid["list"]
    box = (60 + lx, 90 + ly, lw, lh)

    try:
        width, height, px = parse_ppm(guest.screendump())
        before = chosen_row(width, px, box)

        if before is None:
            raise Failure("the gallery's list has no selection bar to scroll "
                          "out of sight")

        guest.mouse_to(*_to_tablet(box[0] + lw // 2, box[1] + lh // 2,
                                   width, height))
        time.sleep(0.4)

        def notch(button, gone):
            guest.mouse_button(True, button)
            time.sleep(0.05)
            guest.mouse_button(False, button)
            deadline = time.monotonic() + 20

            while time.monotonic() < deadline:
                _, _, px_ = parse_ppm(guest.screendump())
                bar = chosen_row(width, px_, box)

                if (bar is None) == gone and (gone or bar == before):
                    return bar

                time.sleep(0.3)

            raise Failure(
                "a notch of the wheel (%s) over the gallery's list left its "
                "selection bar at %r - it was at %r and should %s"
                % (button, bar, before,
                   "have scrolled out of the list" if gone
                   else "be back where it was"))

        notch("wheel-down", True)
        notch("wheel-up", False)
    finally:
        stop_desktop(guest)

    return 2


def check_drag_order(guest):
    """**The end of a drag is told as a move, then the release.**

    The window manager posts a move while a button is held and the pointer
    has moved since its last pass. A drag whose last stretch and release
    came in the *same* pass was told only the release, at the new place -
    and an application following a drag by its moves never saw that
    stretch: Cafesa3D's Rotation Z scrub turned 16 degrees for 20 whenever
    a pass fell so, twice in the gate of 3 October and once on 30
    September (`roadmap.md` 6zw).

    So the last move and the release go to QEMU in one batch, which puts
    them in one pass, to a window that says every event it is given: the
    last move it hears must be where the release is, and further on than
    the move before it.
    """
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local wmproto = use('/Kosmos/Libraries/wmproto.lua') "
        "local w = ui.window{ title = 'Drag', w = 400, h = 200, direct = true } "
        "for _ = 1, 2 do w:surface():fill(0, 0, 400, 200, 0xff3060a0) "
        "w:commit{ x = 0, y = 0, w = 400, h = 200 } end "
        "print('drag' .. ': ready') "
        "while w.running do local r = wmproto.poll(w.handle, 1) "
        "if not r then break end "
        "for _, ev in ipairs(r.events or {}) do "
        "if ev.type == 'mouse' and not ev.menu then "
        "print(('drag: %s %d,%d'):format(ev.action, ev.x, ev.y)) end end end"
    )
    guest.type("fs.write('/Temporary/drag.lua', %r)" % program)
    mark = len(guest.seen)
    guest.type("wm /Temporary/drag.lua")

    try:
        placed = None
        deadline = time.monotonic() + 40

        while time.monotonic() < deadline:
            guest._read_available()
            placed = re.search(r"wm: window Drag at (\d+),(\d+) (\d+)x(\d+)",
                               guest.seen[mark:])

            if placed and "drag: ready" in guest.seen[mark:]:
                break

            time.sleep(0.3)
        else:
            raise Failure("the window that says its events did not open:\n"
                          + guest.seen[mark:][-800:])

        wx, wy, ww, wh = (int(v) for v in placed.groups())
        width, height, _ = parse_ppm(guest.screendump())
        y = wy + wh // 2

        guest.mouse_to(*_to_tablet(wx + 60, y, width, height))
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.4)
        guest.mouse_to(*_to_tablet(wx + 140, y, width, height))
        time.sleep(0.6)

        # The last stretch and the release in one batch: one pass.
        tx, ty = _to_tablet(wx + 220, y, width, height)
        guest._qmp("input-send-event", {"events": [
            {"type": "abs", "data": {"axis": "x", "value": int(tx)}},
            {"type": "abs", "data": {"axis": "y", "value": int(ty)}},
            {"type": "btn", "data": {"down": False, "button": "left"}},
        ]})

        heard = []
        deadline = time.monotonic() + 20

        while time.monotonic() < deadline:
            guest._read_available()
            heard = re.findall(r"drag: (press|move|release) (-?\d+),(-?\d+)",
                               guest.seen[mark:])

            if heard and heard[-1][0] == "release":
                break

            time.sleep(0.2)

        if not heard or heard[-1][0] != "release":
            raise Failure("the drag's release never reached the window: %r"
                          % (heard,))

        moves = [h for h in heard if h[0] == "move"]
        release = heard[-1]

        if len(moves) < 2 or moves[-1][1:] != release[1:] \
           or int(moves[-1][1]) <= int(moves[-2][1]):
            raise Failure("a drag ending in the pass it last moved in was not "
                          "told the move before the release - the moves %r, "
                          "the release at %s,%s" % (moves, release[1], release[2]))
    finally:
        stop_desktop(guest)

    return 1


def check_scale(guest):
    """**Everything at 150 per cent** (`roadmap.md` 5z, `ui.md` 16.18).

    Diego, 22 September: "a factor multiplier of all the things in the UI".
    With `scale = 150` in `/Home/Preferences/appearance`, the gallery - a kit window
    asking for the size it says - and a window drawing its own pixels, 200
    by 100 of green:

      the window manager says it is at 150;
      the gallery is half again its size on the screen, and its title bar
      39 tall;
      its list's selection bar is 48 rows, the fixed layout's 32 at 150;
      a click on the list's third row selects the third row - the click
      divided back into points lands where the drawing, multiplied, put it;
      dragged by its title bar 120 by 60, it moves 120 by 60, under the
      pointer;
      and the own-pixel window is 300 by 150, its surface stretched to its
      bottom-right corner.
    """
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local wmproto = use('/Kosmos/Libraries/wmproto.lua') "
        "local w = ui.window{ title = 'Direct', w = 200, h = 100, x = 800, "
        "y = 150, direct = true } "
        "for _ = 1, 2 do w:surface():fill(0, 0, 200, 100, 0xff30a040) "
        "w:commit{ x = 0, y = 0, w = 200, h = 100 } end "
        "print('direct' .. ': ready') "
        "while w.running do local r = wmproto.poll(w.handle, 1) "
        "if not r then break end end"
    )
    guest.type("fs.write('/Temporary/direct.lua', %r)" % program)
    guest.type(appearance("scale = 150") + ' print("scale" .. "-saved")')
    guest.wait_for("scale-saved", "save a scale of 150")
    time.sleep(0.5)
    mark = len(guest.seen)
    guest.type("wm gallery,/Temporary/direct.lua")

    def said(pattern, seconds=30):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()
            # Only whole lines: one still arriving can match short
            # (testing.md 18.939).
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])

            if m:
                return m

            time.sleep(0.3)

        return None

    try:
        if not said(r"wm: scale 150"):
            raise Failure("a window manager started over `scale = 150` never "
                          "said it was at 150:\n" + guest.seen[mark:][-800:])

        gallery = said(r"wm: window gallery at (\d+),(\d+) (\d+)x(\d+)")
        direct = said(r"wm: window Direct at (\d+),(\d+) (\d+)x(\d+)")

        if not gallery or not direct or not said(r"direct: ready"):
            raise Failure("the gallery and the own-pixel window did not both "
                          "open:\n" + guest.seen[mark:][-800:])

        gx, gy, gw, gh = (int(v) for v in gallery.groups())
        dx, dy, dw, dh = (int(v) for v in direct.groups())
        laid = gallery_layout(guest, mark)
        asked = laid["size"]
        lx, ly, lw, lh = laid["list"]

        if (gw, gh) != (asked[0] * 3 // 2, asked[1] * 3 // 2):
            raise Failure("the gallery asked for %dx%d and is %dx%d on the "
                          "screen - at 150 it is %dx%d"
                          % (asked + (gw, gh)
                             + (asked[0] * 3 // 2, asked[1] * 3 // 2)))

        # Its header's band above it since 7 October (one window chrome),
        # scaled with it: 46 points, 69 rows at 150.
        if (dw, dh) != (300, 150 + KIT_HEAD * 3 // 2):
            raise Failure("the own-pixel window asked for 200x100 and is "
                          "%dx%d - at 150 it is 300x150 and its band's 69"
                          % (dw, dh))

        time.sleep(2.0)
        shot = guest.screendump()
        width, height, px = parse_ppm(shot)

        # Kept, so a person can look at the desktop at 150 as the check saw
        # it - through a file of its own, since both boards run this at once.
        kept = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                            "build", "scale-150.ppm")

        with open("%s.%d" % (kept, os.getpid()), "wb") as f:
            f.write(shot)

        os.replace("%s.%d" % (kept, os.getpid()), kept)

        def at(x, y):
            o = (y * width + x) * 3
            return tuple(px[o:o + 3])

        #
        # **Its header's band, inside the window since 7 October** (one
        # window chrome): the rows from its top down to where its own green
        # begins, in the middle of it - 46 points, 69 at 150. It measured
        # the tab above the window until there was none.
        rows = 0

        while rows < 120 and dy + rows < height:
            if at(dx + dw // 2, dy + rows) == (0x30, 0xa0, 0x40):
                break

            rows += 1

        if abs(rows - KIT_HEAD * 3 // 2) > 2:
            raise Failure("the own-pixel window's band is %d rows tall - "
                          "the header's 46 at 150 is 69" % rows)

        # The own-pixel window's surface reaches its bottom-right corner -
        # sampled twelve in from it, since the page is rounded inside the
        # frame (0.10.149) and the last few pixels of its corner are frame.
        corner = at(dx + dw - 12, dy + dh - 12)

        if corner != (0x30, 0xa0, 0x40):
            raise Failure("near the own-pixel window's bottom-right corner is "
                          "%r, not its green - its 200x100 surface was not "
                          "stretched to its 300x150 place" % (corner,))

        # The list's selection bar: its height, in the list's column.
        def selection():
            _, _, px_ = parse_ppm(guest.screendump())
            x = gx + (lx + lw // 3) * 3 // 2
            top = run = None

            for y in range(gy, gy + gh):
                o = (y * width + x) * 3

                if tuple(px_[o:o + 3]) == SELECTED:
                    if top is None:
                        top, run = y, 0

                    run += 1
                elif top is not None:
                    if run > 4:
                        break

                    top = run = None            # the list's frame

            return top, run

        top, run = selection()

        if top is None or abs(run - LAYOUT_ROW * 3 // 2) > 1:
            raise Failure("the gallery's selection bar is %r rows tall at %r "
                          "- a row of %d at 150 is %d"
                          % (run, top, LAYOUT_ROW, LAYOUT_ROW * 3 // 2))

        # A click on the third row: the list's rows start two in, so the
        # third row's middle is two and a half rows below that.
        third = ly + 2 + 2 * LAYOUT_ROW + LAYOUT_ROW // 2
        guest.mouse_to(*_to_tablet(gx + (lx + lw // 3) * 3 // 2,
                                   gy + third * 3 // 2, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)

        want = gy + (ly + 2 + 2 * LAYOUT_ROW) * 3 // 2
        deadline = time.monotonic() + 15
        now = (top, run)

        while time.monotonic() < deadline:
            now = selection()

            if now[0] is not None and abs(now[0] - want) <= 2:
                break

            time.sleep(0.4)
        else:
            raise Failure("a click on the third row left the selection bar at "
                          "%r, not near %d - the click and the drawing do not "
                          "agree on where the row is" % (now, want))

        #
        # **Dragged by its title bar, it stays under the pointer.** Diego, on
        # the ThinkPad at 110: "if you grab a window by the titlebar ... the
        # mouse is off by a margin", "even worse with more scale". The drag
        # handed screen pixels to the handler that converts an application's
        # points, so the window went half again as far as the pointer at 150.
        # 120 across and 60 down is what it has to move - the selection bar,
        # the one thing of its colour, measured before and after.
        #
        def bar_corner():
            _, _, px_ = parse_ppm(guest.screendump())

            for y in range(gy, min(height, gy + gh + 120)):
                for x in range(gx, min(width, gx + gw + 200)):
                    o = (y * width + x) * 3

                    if tuple(px_[o:o + 3]) == SELECTED:
                        return x, y

            return None

        before = bar_corner()
        # The header's band, which is the title bar (one chrome, 7 October):
        # 20 down into it, where the tab used to be 20 above.
        grab_x, grab_y = gx + 300, gy + 20
        guest.mouse_to(*_to_tablet(grab_x, grab_y, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)

        for step in range(1, 7):
            guest.mouse_to(*_to_tablet(grab_x + 20 * step, grab_y + 10 * step,
                                       width, height))
            time.sleep(0.1)

        guest.mouse_button(False)
        time.sleep(1.5)
        after = bar_corner()

        if (before is None or after is None
                or abs(after[0] - before[0] - 120) > 2
                or abs(after[1] - before[1] - 60) > 2):
            raise Failure("dragged by its title bar 120 across and 60 down, "
                          "the gallery went from %r to %r - at 150 the drag "
                          "moved it further than the pointer" % (before, after))
    finally:
        stop_desktop(guest)
        guest.type(appearance() + ' print("scale" .. "-reset")')
        guest.wait_for("scale-reset", "put the harness's appearance back")

    return 7


def check_scale_live(guest):
    """**The scale changed with windows open** (`roadmap.md` 5z).

    Preferences' scale chosen at 150 - `wm gallery,preferences:--scale 150`
    - has to rebuild the gallery, already open at the size it says, at half
    again that, say so, and write 150 down; and let go at 100 again, the
    gallery comes back to its size exactly, not a point smaller for the
    trip.
    """
    guest.type(appearance() + ' print("live" .. "-reset")')
    guest.wait_for("live-reset", "start the live scale at 100")
    mark = len(guest.seen)
    guest.type("wm gallery,preferences:--scale 150")

    def said(pattern, since, seconds=30):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()
            m = re.search(pattern, guest.seen[since:])

            if m:
                return m

            time.sleep(0.3)

        return None

    try:
        if not said(r"preferences: scale 150 applied", mark):
            raise Failure("Preferences never applied a scale of 150:\n"
                          + guest.seen[mark:][-800:])

        asked = gallery_layout(guest, mark)["size"]
        up = said(r"wm: rescaled gallery to (\d+)x(\d+)", mark)
        grown = (asked[0] * 3 // 2, asked[1] * 3 // 2)

        if not up or (int(up.group(1)), int(up.group(2))) != grown:
            raise Failure("the open gallery was rescaled to %s - it asked for "
                          "%dx%d, and at 150 it is %dx%d"
                          % ((up and up.group(0),) + asked + grown))
    finally:
        stop_desktop(guest)

    mark = len(guest.seen)
    guest.type('local a = fs.read("/Home/Preferences/appearance") '
               'print("saved" .. "-scale " .. tostring(a and a.scale))')
    kept = said(r"saved-scale (\S+)", mark)

    if not kept or kept.group(1) != "150":
        raise Failure("/Home/Preferences/appearance holds scale %r after 150 was chosen"
                      % (kept and kept.group(1)))

    mark = len(guest.seen)
    guest.type("wm gallery,preferences:--scale 100")

    try:
        back = said(r"wm: rescaled gallery to (\d+)x(\d+)", mark)

        if not back or (int(back.group(1)), int(back.group(2))) != asked:
            raise Failure("back at 100 the gallery is %s - it asked for "
                          "%dx%d" % ((back and back.group(0),) + asked))
    finally:
        stop_desktop(guest)
        guest.type(appearance() + ' print("live" .. "-done")')
        guest.wait_for("live-done", "put the harness's appearance back")

    return 3


def check_drives_app(guest):
    """The Drives app opens, says what it found, and draws (USB step 6e).

    The harness has no stick and no disk, so what it finds is nothing - and
    "No drives" drawn in its first list, not an empty window and not a Lua
    error, is the case this machine can show. The model under it is held to
    a real stick's two volumes by `run_x86.py`'s `usb_drives`.
    """
    mark = len(guest.seen)
    guest.type("wm drives")
    deadline = time.monotonic() + 30

    while time.monotonic() < deadline:
        guest._read_available()

        if re.search(r"drives: \d+ drive", guest.seen[mark:]) \
                and "wm: window Drives at" in guest.seen[mark:]:
            break

        time.sleep(0.3)

    said = guest.seen[mark:]

    if "wm: window Drives at" not in said:
        raise Failure("the Drives app never opened a window:\n" + said[-800:])

    if not re.search(r"drives: \d+ drive", said):
        raise Failure("the Drives app never said what it found:\n"
                      + said[-800:])

    time.sleep(2.0)
    guest._read_available()
    bad = [l for l in guest.seen[mark:].splitlines()
           if "drives" in l and ("attempt to" in l or "error" in l)]

    if bad:
        raise Failure("the Drives app failed while drawing: " + bad[0])

    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[back:]:
            break

        time.sleep(0.3)

    return 3


def check_volume_keys(guest):
    """The volume keys reach the window manager, on both boards, and are no
    longer keys the keyboard driver does not know.

    On x86 they come through the i8042 as e0 20, e0 2e and e0 30 and the
    driver's table maps them; on the ARM board the keyboard is virtio and
    sends evdev's codes as they are. Either way the window manager takes
    them before any window, and says what it did - which here, with no
    sound device in this harness, is that there was nothing to answer: this
    phase is the key path, and `run_media.py` is whether the machine goes
    quiet.
    """
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local w = ui.window{ title = 'Keys', w = 200, h = 120, x = 400, y = 300 } "
        "if w then w:run() end"
    )
    guest.type("fs.write('/Temporary/keys.lua', %r)" % program)
    time.sleep(1.0)

    mark = len(guest.seen)
    guest.type("wm /Temporary/keys.lua")

    deadline = time.monotonic() + 40
    while "wm: window Keys at" not in guest.seen[mark:] \
            and time.monotonic() < deadline:
        time.sleep(0.3)
        guest._read_available()

    if "wm: window Keys at" not in guest.seen[mark:]:
        raise Failure("the window for the volume keys never opened:\n"
                      + guest.seen[mark:][-600:])

    time.sleep(1.5)
    pressed = len(guest.seen)

    for key in ("volumeup", "volumedown", "audiomute"):
        guest.sendkey(key)
        time.sleep(0.8)

    time.sleep(1.5)
    guest._read_available()
    said = guest.seen[pressed:]

    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    time.sleep(2.0)

    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        guest._read_available()
        if PROMPT in guest.seen[back:]:
            break
        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back after the "
                      "volume keys.\n" + guest.seen[back:][-600:])

    # One pattern per key, and only mute's accepts "muted": a shared one let
    # the mute line stand in for a volume-up that never arrived.
    wanted = {"up": r"wm: volume up\b", "down": r"wm: volume down\b",
              "mute": r"wm: volume (mute\b|muted)"}

    for which, pattern in wanted.items():
        if not re.search(pattern, said):
            raise Failure(
                "the volume key '%s' never reached the window manager:\n%s"
                % (which, said[-600:]))

    if "has no entry for, e0" in said:
        raise Failure(
            "a volume key was still a key the keyboard driver does not know:"
            "\n" + said[-600:])

    return 2


def check_power_setting(guest):
    """**The power button does what Preferences says** (`roadmap.md` 5zp).

    Power's row - Shut down, Open the menu, Do nothing - wrote
    `/Home/Preferences/power` and nothing read it: the window manager shut the machine
    down on every press. Diego, 24 September: "go thrpugh all the settings
    options and make sure they do something useful".

    So: "Do nothing" written where Preferences writes it, a desktop
    started, the button pressed through QEMU (`system_powerdown`, which the
    kernel hears as the ACPI button and the window manager as a key), and
    the manager has to say it did nothing - and the machine has to be
    running afterwards, which is the half that matters. The control is the
    manager before `OUT.keys`, which shuts down and takes QEMU with it.

    x86-64 only: on the ARM board the button reaches its driver, which
    reports it and nothing else.
    """
    guest.type('fs.write("/Home/Preferences/power", { button = "nothing" }) '
               'print("power" .. "-set")')
    guest.wait_for("power-set", "write the power button's setting")
    mark = len(guest.seen)
    guest.type("wm gallery")
    started(guest)
    time.sleep(2.0)

    try:
        guest._qmp("system_powerdown", {})

        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if "wm: the power button" in guest.seen[mark:]:
                break

            time.sleep(0.3)

        said = guest.seen[mark:]

        if "wm: the power button - set to do nothing" not in said:
            raise Failure("the power button was set to do nothing and the "
                          "window manager did not say it did nothing:\n"
                          + said[-600:])

        time.sleep(2.0)

        if guest.proc.poll() is not None:
            raise Failure("the power button was set to do nothing and the "
                          "machine shut down anyway")
    finally:
        # Only a machine still running can be put back; one that shut down
        # has said why above, and a write to its pipe would bury that.
        if guest.proc.poll() is None:
            stop_desktop(guest)
            guest.type('fs.write("/Home/Preferences/power", {}) '
                       'print("power" .. "-reset")')
            guest.wait_for("power-reset", "put the power button back")

    return 1


def check_unknown_keys(guest):
    """A key the keyboard driver has no entry for is named once, not dropped
    in silence. x86 only: the ARM board's keyboard is virtio, and this is
    the i8042's.

    `hal/pc/i8042.c` dropped any key behind an 0xe0 prefix that its table
    did not know, which is where the ThinkPad's volume and brightness keys
    went - Diego, 18 September, "its too dim now and i cant control it". So
    each is said in the kernel's log the first time it goes down, and never
    again, because a held key repeats and `diagnose` carries that log off
    the stick.

    **The calculator key, because nothing will ever map it.** The volume
    keys are about to have entries, and a test built on them would stop
    testing this the day they did. QEMU sends it as e0 21. Pressed twice,
    and Home once between: named once with its byte, and Home, which the
    driver knows, never.
    """
    time.sleep(1.0)
    mark = len(guest.seen)

    for key in ("calculator", "home", "calculator"):
        guest.sendkey(key)
        time.sleep(0.6)

    time.sleep(2.0)
    guest._read_available()

    said = [line.strip() for line in guest.seen[mark:].splitlines()
            if "i8042: a key this driver has no entry for" in line]

    if not said:
        raise Failure(
            "a key the keyboard driver has no entry for was dropped in "
            "silence - the calculator key, pressed twice, was never named:\n"
            + guest.seen[mark:][-600:])

    if not all(" e0 21 " in line for line in said):
        raise Failure(
            "the keyboard driver named a key, and not the one pressed - "
            "wanted e0 21, the calculator: " + " / ".join(said))

    if len(said) != 1:
        raise Failure(
            "the calculator key, pressed twice, was named %d times - once is "
            "the point, because a held key repeats: %s"
            % (len(said), " / ".join(said)))

    return 3


def check_power_button(guest):
    """The power button reaches a driver that is not in the kernel.

    `user/servers/powerbutton.c` is the first driver in this system outside
    the kernel, and it exists to prove `docs/drivers.md`'s three primitives on
    a device simple enough that a failure points at them. It is told where the
    PL061 is, maps its registers, claims its interrupt and blocks in
    `SYS_IRQ_WAIT`; QEMU's `system_powerdown` pulses the power key; the driver
    wakes, clears the controller, acks, and says so.

    **Twice, and the second press is the test that matters.** The first press
    proves the blocking wait ends on a real interrupt - the one piece of the
    primitives no suite could reach, because only a device can end that wait.
    The second proves the acknowledgement: the kernel masked the line on
    delivery, so if `SYS_IRQ_ACK` did not unmask it the second press would
    arrive at a masked line and never be reported. A driver that forgot to ack
    passes a one-press test.

    aarch64 only: the PC's power button is an ACPI event, not a GPIO line.
    """
    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if "powerbutton: waiting on line" in guest.seen:
            break

        time.sleep(0.3)
    else:
        raise Failure(
            "the power button driver never said it was waiting. It is started "
            "by init with device authority and the console server's endpoint; "
            "look for `no power button driver` in the boot log, or for a line "
            "from the driver saying which of find, map or claim refused it."
        )

    mark = len(guest.seen)

    for press in (1, 2):
        guest._qmp("system_powerdown", {})

        deadline = time.monotonic() + 10

        while time.monotonic() < deadline:
            guest._read_available()

            if guest.seen[mark:].count("powerbutton: pressed") >= press:
                break

            time.sleep(0.2)
        else:
            if press == 1:
                raise Failure(
                    "the power key was pressed and the driver never woke. "
                    "Either the interrupt did not reach `irq_deliver`, or the "
                    "wait did not end on it - which is the half of the "
                    "primitives this is the only test of."
                )

            raise Failure(
                "the first press was reported and the second was not. The "
                "kernel masks a line when it delivers, and only `SYS_IRQ_ACK` "
                "unmasks it - so a missing second press is a missing or "
                "ineffective ack, or a controller cleared after the ack "
                "rather than before it."
            )

        # The key is held for 100 ms of the guest's clock. Well past it, so
        # the second press is a new edge rather than the tail of the first.
        time.sleep(1.0)

    return 2


def check_repaints(guest):
    """A window with nothing to do draws nothing.

    The window manager narrates a *finished* frame under `wm trace` - one
    line when an application sends the last batch of a repaint - and this
    counts them with the desktop sitting still. The answer has to be none.

    **This is here because the bug it catches is invisible every other way.**
    The Terminal repainted itself once a second, for ever, with nothing to
    redraw: a 0x0 view called `pump` whose `tick` had been emptied when its
    work moved into `on_frame`, and `window:add` treats *having* a `tick` as
    "this changes on its own, like a clock". A repaint costs far too little
    to move the processor meter the idle phase reads, and it puts the same
    pixels back, so the screen cannot show it either.

    What it did show was a flicker. The window manager writes a window's
    surface on every batch and holds the damage to the last, so a frame is
    never composited half-drawn by its own damage - but the surface is live
    memory, and anything else damaging the screen mid-frame scans out a
    terminal that has been cleared and not yet re-texted. The Terminal sends
    the largest frame on the machine, so it is the widest opening there is.

    Measured rather than reasoned about, and the measurement was checked
    against the bug: with the dead hook back it reads about one frame a
    second, and without it, none.
    """
    guest.type("wm trace,terminal")
    started(guest)

    # The banner, and whatever the desktop does when it opens. Frames during
    # this are the point of the window rather than a fault in it.
    time.sleep(8)
    guest._read_available()
    mark = len(guest.seen)

    IDLE = 8
    time.sleep(IDLE)
    guest._read_available()

    drew = re.findall(r"wm: draw (\S+)", guest.seen[mark:])

    counts = {}

    for name in drew:
        counts[name] = counts.get(name, 0) + 1

    #
    # The clock is allowed one. The Deskbar redraws when the minute changes,
    # which is a real change and may fall inside the window this watches.
    # Anything repeating is not that.
    #
    busy = {name: n for name, n in counts.items() if n > 1}

    if busy:
        worst = ", ".join(f"{name} drew {n} times"
                          for name, n in sorted(busy.items(),
                                                key=lambda kv: -kv[1]))

        raise Failure(
            f"in {IDLE} seconds of an idle desktop, {worst}. A window that "
            "repaints when nothing has happened is sending its whole "
            "contents to the compositor for nothing - and because the "
            "surface is written batch by batch while only the damage waits, "
            "it is also the thing that makes a window flicker while it sits "
            "still. Look for a widget with a `tick` that does nothing: the "
            "kit cannot tell an empty hook from a full one."
        )

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back.")

    return 1


def check_terminal(guest):
    """A program runs inside a window, and prints into it.

    `wm terminal`, click into it, type `hello`, and the program's output has
    to appear *in the window*. It also must not appear on the machine's
    console, which is checked by the graphical-mode phase separately.

    What this proves is the design rather than a feature. The terminal is a
    console server: it speaks the same `write` and `read` a `/Devices/console`
    speaks, and hands itself to its children under that name. No program
    knows or can ask what is behind `/Devices/console` - a name resolves to a
    capability and nothing has a global meaning - so a terminal is a
    process that answers three verbs and passes itself on.

    Checked by ink rather than by reading text: `hello` prints a paragraph,
    so a window that ran it has far more drawn in it than one that did not.
    """
    guest.type("wm terminal")
    started(guest)

    width, height, px = parse_ppm(guest.screendump())

    # The window is opened at 90,40 by terminal.lua. Count the pixels in it
    # that are neither its background nor its frame.
    x0, y0, w, h = 100, 100, 600, 500

    def ink(pixels):
        n = 0
        base = pixels[((y0 + h - 4) * width + x0 + 4) * 3:
                      ((y0 + h - 4) * width + x0 + 4) * 3 + 3]

        for y in range(y0, y0 + h, 2):
            for x in range(x0, x0 + w, 2):
                at = (y * width + x) * 3

                if pixels[at:at + 3] != base:
                    n += 1

        return n

    guest.mouse_to(*_to_tablet(300, 200, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)
    time.sleep(0.6)

    #
    # **`clear` first, and this check was wrong without it.**
    #
    # A terminal opens with the `neofetch` banner in it, so the box sampled
    # above starts full of banner. `before` was taken the moment the window
    # appeared - while the banner was still being painted - so ink in that
    # box went on climbing by hundreds whether or not anything else ran, and
    # the assertion below was satisfied by the banner arriving rather than
    # by `hello` printing. It passed for the wrong reason for as long as the
    # terminal was slow enough, and stopped the day it got fast.
    #
    # Emptying the window first is what makes the growth attributable: after
    # this, everything drawn in there was drawn by the program.
    #
    for ch in "clear\n":
        guest.proc.stdin.write(ch.encode())
        guest.proc.stdin.flush()
        time.sleep(0.08)

    time.sleep(1.5)

    width, height, px = parse_ppm(guest.screendump())
    before = ink(px)

    for ch in "hello\n":
        guest.proc.stdin.write(ch.encode())
        guest.proc.stdin.flush()
        time.sleep(0.08)

    settle(guest,
           lambda w_, h_, px_: True if ink(px_) > before + 200 else None,
           "typing `hello` into the terminal put nothing in its window. "
           "Either the program did not start, or its `write` is not "
           "reaching this terminal - which would mean the child got the "
           "machine's console instead of the one it was handed.",
           seconds=25)

    #
    # **And the grid is the window's size, not the size it opened at.**
    #
    # The view holding the characters was built with the width and height the
    # window opens with, and the kit only resizes a child that *said* it
    # follows an edge - the default is left and top, "something that sits
    # where it was put". So a resized Terminal kept the grid it started with
    # and showed the window's own colour around it, while `draw` went on
    # correctly dividing a width that never changed by the character cell.
    #
    # Measured by the grid rather than by the window frame, because the frame
    # is the window manager's and would move whether or not the application
    # noticed. What has to grow is the black.
    #
    width, height, px = parse_ppm(guest.screendump())
    before = _console_box(width, height, px)

    if before is None:
        raise Failure(
            "there is no console-coloured area on the screen, so the "
            "terminal either did not open or is not drawing its grid."
        )

    bx0, by0, bx1, by1 = before

    # The window's own bottom-right corner, which is the console's: it runs
    # from the header to the window's edges (`docs/apps.html`), so the grip
    # is a few pixels in from where the console colour ends.
    grip_x, grip_y = bx1 - 4, by1 - 4

    # Only into the room that exists. This screen is not large and the
    # terminal already fills most of it, so a drag past the edge would be a
    # test that fails on a smaller display for a reason that is not the bug.
    room_x = (width - 6) - (grip_x + 3)
    room_y = (height - 6) - (grip_y + 3)

    if room_x < 60 or room_y < 40:
        raise Failure(
            f"no room to resize the terminal: {room_x}x{room_y} left on a "
            f"{width}x{height} screen."
        )

    guest.mouse_to(*_to_tablet(grip_x, grip_y, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)

    # In steps, the way a hand does it. One jump can outrun a drag that is
    # tracking the pointer rather than teleporting with it.
    for i in range(1, 9):
        guest.mouse_to(*_to_tablet(grip_x + room_x * i // 8,
                                   grip_y + room_y * i // 8,
                                   width, height))
        time.sleep(0.12)

    guest.mouse_button(False)

    def grew(w_, h_, px_):
        now = _console_box(w_, h_, px_)

        if now is None:
            return None

        wider = (now[2] - now[0]) - (bx1 - bx0)
        taller = (now[3] - now[1]) - (by1 - by0)

        return True if wider > 60 and taller > 40 else None

    settle(guest, grew,
           "the terminal's window was made bigger and its character grid "
           "stayed the size it opened at, which is a view that never said "
           "it follows the right and bottom edges. The window frame moves "
           "either way, so this looks like a border of window colour around "
           "a console that will not grow.",
           seconds=20)

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back from the terminal.")

    return 2


def check_programs_by_file(guest):
    """A program run by its file in the Terminal, and one opened as Tracker
    opens it.

    **In the Terminal**: `cd /Temporary`, then `./term.lua` - a file made at the
    prompt before the desktop starts - and its output has to be drawn in the
    window, counted by ink as `check_terminal` counts `hello`'s.

    **As Tracker opens it**: Tracker asks `/Kosmos/Libraries/filetypes.lua` how to open a
    file and sends what it answers to the window manager - for a Lua program
    that is not an application, a Terminal with the program's path as its
    argument. `opener.lua` does exactly that, from inside the first Terminal.
    So the window manager has to say it launched a Terminal, and the kernel
    has to say `term` ended after that: the second window ran the file in
    place of its banner. Tracker's own double-click is not driven here; the
    decision it asks is `test_filetypes.lua`'s, and the rest of the way is
    this.
    """
    guest.type('fs.write("/Temporary/term.lua", '
               '[[for i = 1, 30 do print("term-" .. i) end]]) '
               'fs.write("/Temporary/opener.lua", '
               '[[local t = use("/Kosmos/Libraries/filetypes.lua") '
               'local how = t.how_to_open("/Temporary/term.lua", nil, '
               'fs.read("/Temporary/term.lua")) '
               'fs.send("/Running/wm", { type = "launch", program = how.program, '
               'args = how.args })]]) '
               'print("programs-by" .. "-file")')
    guest.wait_for("programs-by-file",
                   "wrote the two programs the Terminal runs")

    guest.type("wm terminal")
    started(guest)

    width, height, px = parse_ppm(guest.screendump())
    x0, y0, w, h = 100, 100, 600, 500

    def ink(pixels):
        n = 0
        base = pixels[((y0 + h - 4) * width + x0 + 4) * 3:
                      ((y0 + h - 4) * width + x0 + 4) * 3 + 3]

        for y in range(y0, y0 + h, 2):
            for x in range(x0, x0 + w, 2):
                at = (y * width + x) * 3

                if pixels[at:at + 3] != base:
                    n += 1

        return n

    def typed(text):
        for ch in text:
            guest.proc.stdin.write(ch.encode())
            guest.proc.stdin.flush()
            time.sleep(0.08)

    guest.mouse_to(*_to_tablet(300, 200, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)
    time.sleep(0.6)

    typed("cd /Temporary\n")
    typed("clear\n")
    time.sleep(1.5)

    width, height, px = parse_ppm(guest.screendump())
    before = ink(px)

    typed("./term.lua\n")

    settle(guest,
           lambda w_, h_, px_: True if ink(px_) > before + 200 else None,
           "typing `./term.lua` into the Terminal in /Temporary put nothing in its "
           "window: a file is not being run from where the window is.",
           seconds=25)

    #
    # And the way Tracker opens it. The mark is taken after the first run, so
    # a `term` ending before it cannot stand in for the second.
    #
    time.sleep(1.0)
    guest._read_available()
    mark = len(guest.seen)

    typed("./opener.lua\n")

    deadline = time.monotonic() + 30
    launched = ended = False

    while time.monotonic() < deadline and not (launched and ended):
        guest._read_available()
        after = guest.seen[mark:]
        at = after.find("wm: launched terminal -> true")
        launched = at >= 0
        ended = launched and re.search(r"process \d+ \(term\) ended, code 0",
                                       after[at:]) is not None
        time.sleep(0.3)

    if not launched:
        raise Failure(
            "a Lua program opened the way Tracker opens one did not get a "
            "Terminal from the window manager:\n"
            + guest.seen[mark:][-1200:])

    if not ended:
        raise Failure(
            "the Terminal the window manager started for `/Temporary/term.lua` "
            "never ran it - no `term` ended after the launch:\n"
            + guest.seen[mark:][-1200:])

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Super+Control+Q did not get the screen back from the "
                      "Terminals.")

    return 3


def _log_view_area(width, height, px, win):
    """Where Log View draws its rows, or None if it has no console.

    `win` is the window as the window manager logged it, `(x, y, w, h)`. The
    console box is the bounding rectangle of `theme.console` inside it, which
    is the inside of the view's one-pixel frame; the rows stop short of the
    scroll bar the kit draws down the right-hand side, 16 wide and 2 in.
    """
    x, y, w, h = win
    count = 0
    rows, columns = {}, {}

    for yy in range(max(0, y), min(height, y + h)):
        row = yy * width

        for xx in range(max(0, x), min(width, x + w)):
            at = (row + xx) * 3

            if (px[at], px[at + 1], px[at + 2]) == CONSOLE:
                count += 1
                rows[yy] = rows.get(yy, 0) + 1
                columns[xx] = columns.get(xx, 0) + 1

    #
    # **The rows and columns that are mostly console**, not every pixel that
    # happens to be its colour. This took the bounding box of all of them,
    # and the day Log View grew a menu bar (`roadmap.md` 5zc) one
    # anti-aliased pixel of the word "View" - black text on grey lands on
    # exactly `#0b0b0b` now and then - put the top of the "area" twenty
    # pixels above the view, inside the bar. The corner where the check
    # looks for "new lines below" then held the bar's grey, which is ink,
    # and a phase that was about following the log failed about a menu.
    #
    wanted = max(1, (min(width, x + w) - max(0, x)) // 4)
    solid_rows = sorted(r for r, n in rows.items() if n >= wanted)

    if not solid_rows:
        return None

    tall = max(1, len(solid_rows) // 4)
    solid_columns = sorted(c for c, n in columns.items() if n >= tall)

    if not solid_columns:
        return None

    y0, y1 = solid_rows[0], solid_rows[-1]
    x0, x1 = solid_columns[0], solid_columns[-1]

    # A quarter of the window at least. Black text anti-aliased onto a grey
    # window has pixels that land on exactly this colour, and the first run
    # against the old window drew a box round a handful of them and reported
    # "0 of 0 pixels" instead of saying the window was grey.
    if count < (w * h) // 4:
        return None

    return x0 + 2, y0 + 2, x1 - 20, y1 - 1


def _commonest(width, px, win):
    """The most common colour in a window, sampled every third pixel."""
    x, y, w, h = win
    seen = {}

    for yy in range(y, y + h, 3):
        for xx in range(x, x + w, 3):
            at = (yy * width + xx) * 3
            c = (px[at], px[at + 1], px[at + 2])
            seen[c] = seen.get(c, 0) + 1

    return max(seen, key=seen.get)


def _text_rows(width, px, area, right=None):
    """The rows of text in an area, as bands of pixel rows with ink in them.

    Each band is `[top, bottom, red, green]`, the last two saying whether any
    of it is Log View's fault colour or its stage colour - the console's
    `bad` and `good`, 0xda3633 and 0x3fb950, which this finds by channel
    rather than exactly so a TrueType face's softened edges still count.

    Ink is anything brighter than the console by a margin, so the yellow note
    counts as ink and as neither colour. `right` stops short of the area's
    right edge, which is how a check looks past that note.
    """
    ax0, ay0, ax1, ay1 = area
    stop = ax1 if right is None else right
    bands = []

    for y in range(ay0, ay1):
        row = y * width
        ink = red = green = False

        for x in range(ax0, stop):
            at = (row + x) * 3
            r, g, b = px[at], px[at + 1], px[at + 2]

            if r > 90 or g > 90 or b > 90:
                ink = True

                if r > 150 and g < 110 and b < 110:
                    red = True
                elif g > 140 and r < 120 and b < 130:
                    green = True

        if not ink:
            continue

        if bands and bands[-1][1] == y - 1:
            bands[-1][1] = y
            bands[-1][2] = bands[-1][2] or red
            bands[-1][3] = bands[-1][3] or green
        else:
            bands.append([y, y, red, green])

    return bands


def _settled_rows(guest, area, seconds=15):
    """Log View's rows once two looks a second apart agree.

    For after something that logs a line of its own - a click, which the
    window manager narrates - while the view is still to catch up with it.
    A second is twice the window's refresh, so two agreeing looks cannot both
    have come before a refresh that was on its way.
    """
    deadline = time.monotonic() + seconds
    last = None

    while time.monotonic() < deadline:
        width, height, px = parse_ppm(guest.screendump())
        rows = _text_rows(width, px, area)

        if rows == last:
            return rows

        last = rows
        time.sleep(1.0)

    raise Failure(f"Log View's rows were still changing {seconds}s after a "
                  "click.")


def check_log_view(guest):
    """Log View reads like the Terminal, and follows what is logged.

    Diego, on the ThinkPad: *the log viewer should look like the terminal, on
    a black background, scrolling automatically as new items are added; right
    now it has an overlapping title and the content is not readable because
    it is on a grey background.* Reproduced in QEMU before it was touched, and
    all three were real:

    - The rows were `ui.text`'s body colour, `text_dim`, on the window's
      panel grey: #808080 on #d8d8d8 in the BeOS palette.
    - `ui.text` and its heading label laid text out on the bitmap font's 8x16
      cell while the compositor drew it in the interface face. With a
      20-pixel TrueType face the heading ran into the first row and rows sat
      16 pixels apart. At the default font the two cells agree, so no
      harness screen could show it.
    - It never followed. It set `scroll` past the end and the widget clamped
      that against the height the *previous* draw measured - nothing, the
      first time - so it opened at the top of the log and stayed there.

    **So the conditions are the ThinkPad's, not the harness's.** This phase
    runs Classic, BeOS's palette, because in the dark one the window colour is
    already dark and the old window would pass the first check; and a
    TrueType face at 20 pixels, because at spleen's 16 the second bug cannot
    be seen. Both are put back afterwards.

    What is logged is under this phase's control. `/Temporary/logger.lua` opens a
    small window and prints when it is clicked: forty plain lines, then one
    the log colours as a fault; the second click, forty more and one it
    colours as a stage. Finding them by colour rather than by shape is what
    survives the kernel's stamp, which makes every row start with the same
    nine characters. It prints on the *release*, because the window manager
    logs every click itself and logs the release before it delivers it - so
    the harness's lines come after its own.

    Four checks:

    1. **The rows are on black**: most of the text area is `theme.console`
       and light text is drawn on it.
    2. **Nothing overlaps**: the rows are separate bands of ink, each
       shorter than the pitch between them, and that pitch is no smaller
       than the face. A heading drawn into the first row merges bands; rows
       laid out on a cell smaller than the face may not, which is why the
       pitch is checked as well.
    3. **It follows**: the fault line appears in the lower half of the view,
       under the plain lines printed before it, with nothing touched.
    4. **It holds while scrolled back, and follows again at the bottom**:
       one row up, the second batch arrives, the rows on screen stay as they
       were - the fault line among them - and a note says there are new
       lines; one row down and the stage line is in view.

    **One row, and it was three.** Three rows up, the held view was nothing
    but plain lines, and plain lines look the same whichever batch printed
    them - so a window that followed regardless showed forty identical rows
    and passed. One row up keeps the fault line on screen, and a window that
    jumps takes it away.
    """
    # The face's size, which check 2 holds the row pitch to.
    FACE_PX = 20

    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local w = ui.window{ title = 'Logger', w = 240, h = 90, "
        "x = 900, y = 110 } "
        "if not w then return end "
        "local n = 0 "
        "local v = ui.view{ x = 0, y = 0, w = 240, h = 90 } "
        "function v:mouse(action) "
        "if action == 'release' then "
        "n = n + 1 "
        "for i = 1, 40 do print('filler') end "
        "print(n == 1 and 'error: deliberate' or '[2/2] harness') "
        "end "
        "return true "
        "end "
        "w:add(v) w:run()"
    )

    guest.type("fs.write('/Temporary/logger.lua', %r)" % program)
    #
    # **Classic, named rather than defaulted to.** This wrote no palette and
    # took whatever a machine nobody has set up wears - BeOS, which is what
    # it was written against - and the day the default became Plex (18.139)
    # its console was `#1c1c1e` where the check looks for `#0b0b0b`, and the
    # phase failed on both boards. A phase that depends on the default
    # breaks whenever the default is changed; Classic is BeOS's palette.
    # Classic went with the looks on 1 December 2026, and `dark` - the
    # palette compiled into `theme.lua` - has the same `#0b0b0b` console.
    #
    guest.type('fs.write("/Home/Preferences/appearance", { palette = "dark", '
               'fonts = { '
               'ui = { font = "ibmplexmono", px = %d }, '
               'mono = { font = "ibmplexmono", px = %d } } }) '
               'print("log-view" .. "-ready")' % (FACE_PX, FACE_PX))
    guest.wait_for("log-view-ready",
                   "wrote the logger and chose BeOS with a TrueType face")

    mark = len(guest.seen)
    guest.type("wm logview,/Temporary/logger.lua")

    placed = {}
    deadline = time.monotonic() + 40

    while time.monotonic() < deadline and len(placed) < 2:
        for title, *geometry in re.findall(
                r"wm: window (Log|Logger) at (\d+),(\d+) (\d+)x(\d+)",
                guest.seen[mark:]):
            placed[title] = tuple(int(v) for v in geometry)

        time.sleep(0.3)

    if len(placed) < 2:
        raise Failure(
            f"Log View and the logger did not both open within 40s: "
            f"{sorted(placed)} did."
        )

    log, logger = placed["Log"], placed["Logger"]

    # A second for the first refresh and the window's first paint.
    time.sleep(3)

    width, height, px = parse_ppm(guest.screendump())

    def click(x, y):
        guest.mouse_to(*_to_tablet(x, y, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)
        time.sleep(0.4)

    # The pointer is drawn on the screen too, and a pointer resting over the
    # rows is a row of ink that moves when it does.
    def park():
        guest.mouse_to(*_to_tablet(width - 200, height - 200, width, height))
        time.sleep(0.4)

    park()
    failures = []

    # 1. On black.
    width, height, px = parse_ppm(guest.screendump())
    area = _log_view_area(width, height, px, log)

    if area is None:
        common = _commonest(width, px, log)
        failures.append(
            "Log View's rows are not on a dark ground: almost none of its "
            "window is the console colour, and the commonest colour there is "
            "#%02x%02x%02x. The other three checks find the rows inside that "
            "console, so they were not run." % common
        )
    else:
        ax0, ay0, ax1, ay1 = area
        dark = ink = 0

        for y in range(ay0, ay1, 2):
            for x in range(ax0, ax1, 2):
                at = (y * width + x) * 3
                c = (px[at], px[at + 1], px[at + 2])

                if c == CONSOLE:
                    dark += 1
                elif max(c) > 150:
                    ink += 1

        total = len(range(ay0, ay1, 2)) * len(range(ax0, ax1, 2))

        if dark < total // 2 or ink < 100:
            failures.append(
                f"Log View has a console box but is not text on it: {dark} of "
                f"{total} sampled pixels are the console colour and {ink} are "
                "light."
            )

    lx, ly, lw, lh = logger

    if area is not None:
        ax0, ay0, ax1, ay1 = area
        middle = (ay0 + ay1) // 2
        pitch = None

        # 3 first, because 2 is measured on the rows it puts on screen.
        click(lx + lw // 2, ly + lh // 2)
        park()

        def followed(w_, h_, px_):
            bands = _text_rows(w_, px_, area)
            reds = [i for i, b in enumerate(bands) if b[2]]

            if not reds or bands[reds[-1]][0] < middle:
                return None

            above = bands[max(0, reds[-1] - 3):reds[-1]]

            if len(above) < 3 or any(b[2] or b[3] for b in above):
                return None

            return bands

        try:
            bands = settle(
                guest, followed,
                "a line logged while Log View was open never came into the "
                "lower half of its view, under the plain lines printed before "
                "it. It is not following the log: a reader would have to "
                "scroll by hand to see what just happened.",
                seconds=20)
        except Failure as e:
            failures.append(str(e))
            bands = None

        # 2. Nothing overlaps, measured on those rows.
        if bands is not None:
            tops = [b[0] for b in bands]
            steps = sorted(b - a for a, b in zip(tops, tops[1:]))
            pitch = steps[len(steps) // 2] if steps else None

            inside = [b for b in bands if b[0] > ay0 and b[1] < ay1 - 1]
            tall = [b for b in inside
                    if pitch is None or b[1] - b[0] + 1 >= pitch]

            #
            # **Two conditions, because the first alone passed the bug.**
            # Rows 16 pixels apart in a 20-pixel face do not always touch:
            # Plex Mono's bracket is short enough to leave a pixel between
            # them, so a window laid out on the bitmap cell passed "no band
            # as tall as the pitch". A pitch smaller than the face is the
            # cause itself, seen whether or not these glyphs collide.
            #
            if len(bands) < 4 or pitch is None or pitch < FACE_PX or tall:
                failures.append(
                    f"Log View's rows overlap: {len(bands)} rows of text "
                    f"{pitch} pixels apart in a {FACE_PX}-pixel face, and "
                    f"{len(tall)} of them as tall as that. Text laid out on "
                    "one font's cell and drawn in another runs into the row "
                    "below - which is also what a heading over the first row "
                    "looks like."
                )

        # 4. Held while scrolled back, and following again at the bottom.
        if bands is not None and pitch:
            click(ax0 + 60, ay0 + 40)
            park()

            #
            # Where the fault line is *after* that click, not before it. The
            # window manager logs a click itself, so the click that gives the
            # view the focus also lifts every row by two as its lines arrive -
            # and a position taken before it made one row down look like one
            # row up.
            #
            try:
                reds = [b[0] for b in _settled_rows(guest, area) if b[2]]
            except Failure as e:
                failures.append(str(e))
                reds = []

            if not reds:
                failures.append(
                    "the fault line left Log View's rows when the view was "
                    "clicked, so there was nothing to scroll back over."
                )

            before = reds[-1] if reds else ay1

            guest.sendkey("up")

            def moved(w_, h_, px_):
                now = [b[0] for b in _text_rows(w_, px_, area) if b[2]]

                return (True if not now or now[-1] >= before + pitch // 2
                        else None)

            left = ax0 + (ax1 - ax0) * 55 // 100
            note = (ax0 + (ax1 - ax0) * 6 // 10, ay0, ax1, ay0 + pitch + 2)

            try:
                settle(guest, moved,
                       "the up arrow did not move Log View's rows.",
                       seconds=10)

                width, height, px = parse_ppm(guest.screendump())
                held = _text_rows(width, px, area, right=left)

                said = len(guest.seen)
                click(lx + lw // 2, ly + lh // 2)
                park()

                #
                # Until the logger has finished, which the serial line says,
                # and then for the note - separately. This waited for the
                # note alone, and a window that followed regardless never
                # shows one, so it failed on the note and never reached the
                # question of whether the rows had moved.
                #
                deadline = time.monotonic() + 15

                while "[2/2] harness" not in guest.seen[said:]:
                    if time.monotonic() > deadline:
                        raise Failure("the logger's second batch never "
                                      "reached the serial line.")
                    time.sleep(0.3)

                try:
                    width, height, px = settle(
                        guest,
                        lambda w_, h_, px_: (w_, h_, px_)
                        if _text_rows(w_, px_, note) else None,
                        "more was logged while Log View was scrolled back "
                        "and nothing in its corner said so.", seconds=10)
                except Failure as e:
                    failures.append(str(e))
                    width, height, px = parse_ppm(guest.screendump())

                now = _text_rows(width, px, area, right=left)

                if now != held or any(b[3] for b in _text_rows(width, px, area)):
                    failures.append(
                        "Log View jumped to the newest lines while it was "
                        "scrolled back: the rows on screen changed under a "
                        "reader who had left the bottom to read them."
                    )

                click(ax0 + 60, ay0 + 40)
                park()

                guest.sendkey("down")

                def following(w_, h_, px_):
                    bands_ = _text_rows(w_, px_, area)
                    greens = [b for b in bands_ if b[3]]

                    if not greens or greens[-1][0] < middle:
                        return None

                    return None if _text_rows(w_, px_, note) else True

                settle(guest, following,
                       "back at the bottom, Log View did not follow again: "
                       "the line logged while it was held never came into "
                       "view, or the note that there were new lines stayed.",
                       seconds=15)
            except Failure as e:
                failures.append(str(e))

        #
        # 5. **Larger text, from the `...` menu** (`/Kosmos/Libraries/textsize.lua`).
        # Diego, 22 September: "a way to increase font size in the menu of
        # the log viewer and terminal". The face here is 20, so a step up is
        # 24 and the rows have to stand that much apart afterwards. The menu
        # is opened by clicking the button and the item by where the window
        # manager says the menu went, rather than by arithmetic on padding.
        #
        # **The button moved with the look** (0.10.145): Log View's menu bar
        # became the header every other window has, so the press is at the
        # right-hand end of that header rather than at its left - the kit's
        # dots, 26 square and 10 in, centred in the header's 46 (0.10.149).
        # Measured from the window's own width, which `wm` reports, so a
        # window that opens at another size is still clicked in the right
        # place.
        #
        # **And left of the three** (one window chrome, 7 October): the
        # header is the title bar in every look, so the three take its right
        # end and the dots sit 10 left of them - where the window manager says
        # it put the three, rather than more arithmetic on padding.
        if pitch:
            three = re.search(r"wm: Log's three at (\d+),", guest.seen)
            dots_x = (log[0] + int(three.group(1)) - 10 - 13) if three \
                else (log[0] + log[2] - 23)
            opened = len(guest.seen)
            click(dots_x, log[1] + 22)

            where = None
            deadline = time.monotonic() + 10

            while time.monotonic() < deadline:
                guest._read_available()
                m = re.search(r"wm: menu of Log at (\d+),(\d+) (\d+)x(\d+)",
                              guest.seen[opened:])

                if m:
                    where = tuple(int(v) for v in m.groups())
                    break

                time.sleep(0.3)

            if where is None:
                failures.append("Log View's `...` menu did not open: "
                                "nothing in its header answered a click.")
            else:
                click(where[0] + 30, where[1] + 2 + LAYOUT_ROW // 2)

                def bigger(w_, h_, px_):
                    bands_ = _text_rows(w_, px_, area)
                    tops = [b[0] for b in bands_]
                    steps_ = sorted(b - a for a, b in zip(tops, tops[1:]))

                    if len(steps_) < 3:
                        return None

                    now_ = steps_[len(steps_) // 2]

                    return True if now_ >= FACE_PX + 4 else None

                try:
                    settle(guest, bigger,
                           "Larger text in Log View's View menu did not make "
                           "its rows taller: a %d-pixel face steps up to 24."
                           % FACE_PX, seconds=15)
                except Failure as e:
                    failures.append(str(e))

    stop = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[stop:]:
            break

        time.sleep(0.3)
    else:
        failures.append("Super+Control+Q did not get the screen back.")

    # The size chosen above is this phase's, not the next one's.
    guest.type('fs.write("/Home/Preferences/logview", {}) print("log-view" .. "-done")')
    guest.wait_for("log-view-done", "put Log View's text size back")

    # The palette and faces every other phase was written against.
    guest.type(appearance() + ' '
               'print("log-view" .. "-restored")')
    guest.wait_for("log-view-restored", "put the dark palette back")

    if failures:
        raise Failure("\n  - ".join(["Log View:"] + failures))

    return 5


# The focus ring and the selection, 0x58a6ff. `ui.editor` draws a selected
# run on this ground for the reason the block caret uses it: a selection is
# a widened cursor, so it is the same colour by construction.
HIGHLIGHT = (0x58, 0xa6, 0xff)


def _colour_area(width, height, px, want):
    """How many pixels of the screen are this colour.

    Every other pixel both ways, which is four times cheaper and cannot miss
    anything the size of a meter bar.
    """
    total = 0

    for y in range(0, height, 2):
        row = y * width * 3

        for x in range(0, width, 2):
            at = row + x * 3

            if (px[at], px[at + 1], px[at + 2]) == want:
                total += 1

    return total


def _highlight_area(width, height, px):
    """How many pixels of the screen are selection.

    A count rather than a run, because a focus ring is also drawn in this
    colour and contributes two full-width rows to any longest-run measure.
    Its *area* is a one-pixel outline and is swamped by any real selection,
    which is what makes the count the honest measure of the two.
    """
    total = 0

    for y in range(0, height, 2):
        row = y * width * 3

        for x in range(0, width, 2):
            at = row + x * 3

            if (px[at], px[at + 1], px[at + 2]) == HIGHLIGHT:
                total += 1

    return total


def check_cpu_split(guest):
    """**A processor's busy time, split into a thread's own and the kernel's.**

    Diego, 24 September, with macOS's CPU History beside Monitor: "havint
    the kernel and user space times is great in red and green" (`roadmap.md`
    5zx). The kernel measures the two at each crossing between a thread's
    code and itself (`thread_time_enter`, `thread_time_return`), because the
    tick cannot: the kernel runs with interrupts masked, so a tick due inside
    a system call is taken on the way back out and looks like user code.
    Sampled that way, 200,000 `yield`s read as all user and no kernel.

    At the prompt, with nothing else to do: a loop in Lua has to be at least
    nine tenths user on the core that ran it, and a loop of system calls at
    least four tenths kernel. Measured on 24 September at 99.7% and 75% on
    AArch64, 99.6% and 64% on x86-64. The control is 0.10.153, which has no
    split to read.
    """
    program = (
        "local function snap() local t = {} for i, c in ipairs(sys.cpuload()) "
        "do t[i] = { c.user_counter or -1, c.kernel_counter or -1 } end "
        "return t end "
        "local function busiest(f) local a = snap() f() local b = snap() "
        "local bu, bk = 0, 0 for i = 1, #a do "
        "local du, dk = b[i][1] - a[i][1], b[i][2] - a[i][2] "
        "if du + dk > bu + bk then bu, bk = du, dk end end return bu, bk end "
        "local u1, k1 = busiest(function() local x = 0 "
        "for i = 1, 10000000 do x = x + i end end) "
        "local u2, k2 = busiest(function() for i = 1, 50000 do sys.yield() end end) "
        "print(('split' .. ': %d %d %d %d'):format(u1, k1, u2, k2))"
    )
    # Up to three times: a busy Mac takes the processor away in the middle of
    # a measurement, and a fault is there in each.
    for _ in range(3):
        mark = len(guest.seen)
        guest.type(program)
        line = guest.wait_for_line("split: ", "the split to be measured", mark)

        try:
            u1, k1, u2, k2 = (int(v) for v in line.split()[:4])
        except ValueError:
            raise Failure("the split came back as %r" % line)

        if u1 >= 0.9 * (u1 + k1) > 0 and k2 >= 0.4 * (u2 + k2) > 0:
            break

    if u1 + k1 <= 0 or u1 < 0.9 * (u1 + k1):
        raise Failure("a loop in Lua was %d user and %d kernel on the core "
                      "that ran it - wanted at least nine tenths user"
                      % (u1, k1))

    if u2 + k2 <= 0 or k2 < 0.4 * (u2 + k2):
        raise Failure("a loop of system calls was %d user and %d kernel on "
                      "the core that ran it - wanted at least four tenths "
                      "kernel, which is the time the tick cannot see"
                      % (u2, k2))

    return 2


def check_monitor(guest):
    """**Monitor draws a minute of history, in green and red.**

    Diego, 24 September: "the monitor app needds some historical graph data
    like we have on mac os" (`roadmap.md` 5zx, `docs/apps.html`). Monitor
    keeps a panel a core on a dark ground and puts a column in it every
    second, the thread's own time in green over the kernel's in red.

    With `spin` beside it burning a core for ten seconds, the panels have
    to be on the screen and hold a good few pixels of the user green - the
    legend's swatch in the header is the same green, which is why the count
    is of green *inside* the panels' ground and not anywhere. The control
    is 0.10.153's Monitor, which has no panels at all.
    """
    PANEL = (0x16, 0x18, 0x1d)
    GREEN = (0x34, 0xc7, 0x59)

    mark = len(guest.seen)
    guest.type("wm sysmon,spin")
    started(guest)

    try:
        time.sleep(8.0)
        width, height, px = parse_ppm(guest.screendump())

        x0, y0, x1, y1 = width, height, -1, -1

        for y in range(0, height, 2):
            row = y * width * 3

            for x in range(0, width, 2):
                o = row + x * 3

                if (px[o], px[o + 1], px[o + 2]) == PANEL:
                    x0, y0 = min(x0, x), min(y0, y)
                    x1, y1 = max(x1, x), max(y1, y)

        if x1 < 0:
            raise Failure("Monitor drew no history panel: nothing on the "
                          "screen is its dark ground %r" % (PANEL,))

        green = 0

        for y in range(y0, y1 + 1):
            row = y * width * 3

            for x in range(x0, x1 + 1):
                o = row + x * 3

                if (px[o], px[o + 1], px[o + 2]) == GREEN:
                    green += 1

        if green < 200:
            raise Failure("Monitor's history panels, %d,%d to %d,%d, hold %d "
                          "pixels of the user green after eight seconds of a "
                          "core burning - its columns are not being drawn"
                          % (x0, y0, x1, y1, green))
    finally:
        stop_desktop(guest)

    return 2


def check_camera(guest):
    """**The Camera app shows what `/Devices/camera` sends** (`roadmap.md` 6d,
    `usb.md` §11 8d, `docs/camera.html`).

    Against the USB driver's test pattern, which this harness offers with
    `opt/kosmos/camera=pattern`: eight bars, white to black, over a square
    that moves. The whole path is the real one - `/Devices/camera` handed only to
    a program that declares it, a region made by the app and handed over,
    whole frames published by the driver, and `surface:camera` taking the
    newest in C - with the pattern where a camera would be.

    Six things. **The colours arrive right and the picture is mirrored**, as
    it is by default: the left bar is the pattern's last, black, and the
    right its first, white. **M turns the mirror off**, and they swap.
    **Frames keep coming**: the square is somewhere else a second later.
    **The app counts them**, and says more than none a second. **It says
    where they come from** - "drawn by the driver", never "over USB", which
    the foot said of the pattern until Diego saw it on his MacBook. And **a
    size too big for one to one**, chosen from the dropdown as he chose it,
    draws scaled and keeps coming. And **a camera that sends nothing keeps
    its stream** while the app is looking at it.

    First, **the USB driver runs in the display band**, read at the prompt
    before anything calls it and lends it one: at NORMAL a busy desktop held
    it off its core long enough for QEMU to drop the C920's events
    (`roadmap.md` 6i). The band by the kernel's name for it
    (`sys.scheduler().band_names`), not its number, which game mode moved
    from 3 to 4 on 14 October.
    """
    mark = len(guest.seen)
    guest.type('local n = sys.scheduler().band_names for _, p in ipairs(sys.processes() or {}) do '
               'if p.name == "xhci" then print("BAND" .. "-XHCI", n[p.priority], '
               'p.owns & 16, p.parent) end end print("BAND" .. "-READ")')
    guest.wait_for("BAND-READ", "the USB driver's band")
    bands = re.findall(r"BAND-XHCI\s+(\S+)\s+(\d+)\s+(\d+)",
                       guest.seen[mark:])

    if [b[0] for b in bands] != ["display"]:
        raise Failure("the USB driver is not in the display band: %r - a "
                      "process holding device authority is given it "
                      "(`process_grant_devices`)" % bands)

    #
    # And what Processes calls it by (`roadmap.md` 6g): the kernel reports
    # its device authority, 16 in `owns`, and init as its parent, which is
    # what `prockind.lua` reads a driver and a server from.
    #
    if bands[0][1:] != ("16", "1"):
        raise Failure("the USB driver's row says owns & 16 = %s and parent "
                      "%s - wanted 16 and 1, init" % bands[0][1:])

    mark = len(guest.seen)
    guest.type("wm camera")
    started(guest)

    try:
        line = guest.wait_for_line("camera: Test pattern at ",
                                   "the Camera app to open the test pattern",
                                   mark)

        if "640x480" not in line or "mirrored" not in line:
            raise Failure("Camera opened the pattern as %r - wanted 640x480, "
                          "mirrored" % line)

        if "drawn by the driver" not in line:
            raise Failure("Camera did not say the pattern is drawn by the "
                          "driver - the reply's source did not arrive: %r"
                          % line)

        found = re.findall(r"wm: window Camera at (\d+),(\d+) (\d+)x(\d+)",
                           guest.seen[mark:])

        if not found:
            raise Failure("the window manager never placed the Camera window")

        wx, wy, _, _ = (int(v) for v in found[-1])

        # The picture: 640 by 480, 20 in and 20 below the 46 of header.
        px, py = wx + 20, wy + 46 + 20

        def bars():
            width, height, pixels = parse_ppm(guest.screendump())

            def at(x, y):
                o = (y * width + x) * 3
                return tuple(pixels[o:o + 3])

            return at(px + 40, py + 100), at(px + 600, py + 100), \
                   [at(px + x, py + 420) for x in range(0, 640, 8)]

        deadline = time.monotonic() + 20

        while True:
            left, right, bottom = bars()

            if left == (0, 0, 0) and right == (255, 255, 255):
                break

            if time.monotonic() > deadline:
                raise Failure("mirrored, the pattern's left bar is %r and its "
                              "right %r - wanted black and white, the last "
                              "bar and the first" % (left, right))

            time.sleep(0.5)

        time.sleep(1.5)
        _, _, later = bars()

        if later == bottom:
            raise Failure("the square under the bars did not move in a second "
                          "and a half - frames are not arriving")

        guest.sendkey("m")
        guest.wait_for_line("camera: as the camera sees it",
                            "M to turn the mirror off", mark)
        deadline = time.monotonic() + 10

        while True:
            left, right, _ = bars()

            if left == (255, 255, 255) and right == (0, 0, 0):
                break

            if time.monotonic() > deadline:
                raise Failure("with the mirror off the left bar is %r and the "
                              "right %r - wanted white and black" % (left, right))

            time.sleep(0.5)

        #
        # **A count, not a rate.** This asked for more than none a second,
        # and on x86-64 in the gate - six machines emulated side by side -
        # the app drew fewer than one a second and said 0 five times over,
        # in a run whose picture had moved. How fast is a QEMU number; that
        # the frames it counted keep adding up is the check.
        #
        totals = [int(n) for n in
                  re.findall(r"camera: \d+ frames a second, (\d+) in all",
                             guest.seen[mark:])]

        if len(totals) < 2 or totals[-1] <= totals[0] or totals[-1] < 2:
            raise Failure("the Camera app's count of frames did not grow: %r"
                          % totals)

        #
        # **A size that does not fit, from the dropdown.** 1280 by 720 in
        # 640 by 480 of room is drawn at half, 640 by 360, centred in the
        # 520 rows: `stretch` rather than `blit`. That path never ran while
        # this opened 640 by 480 only, and it passed an alpha of -1, which
        # `stretch` refuses - so on 24 September, on Diego's MacBook with
        # v0.10.156, choosing 1280 x 720 closed the app on its first frame.
        #
        # Camera says where its size box is (its header holds the three
        # now, so the box moves with them), and 20 in from its left is
        # inside it; the menu says where it opened, and its third row is
        # 1280 x 720 (`PATTERN_SIZES`).
        #
        width, height, _ = parse_ppm(guest.screendump())
        bx, by, dx, dy = (int(v) for v in re.findall(
            r"camera: size box at (\d+),(\d+), its dots at (\d+),(\d+)",
            guest.seen)[-1])

        def click(cx, cy):
            guest.mouse_to(*_to_tablet(cx, cy, width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)
            time.sleep(0.6)

        before = len(guest.seen)
        click(wx + bx + 20, wy + by + 15)
        menu = guest.wait_for_line("wm: menu of Camera at ",
                                   "the size dropdown to open", before)
        mx, my = (int(v) for v in
                  re.match(r"(\d+),(\d+)", menu).groups())
        time.sleep(1.0)
        click(mx + 20, my + 2 + 2 * MENU_ROW + MENU_ROW // 2)
        guest.wait_for_line("camera: Test pattern at 1280x720",
                            "1280 x 720 chosen from the dropdown", before)

        sx, sy = wx + 20, wy + 46 + 80
        deadline = time.monotonic() + 20

        while True:
            width, height, pixels = parse_ppm(guest.screendump())

            def at(x, y):
                o = (y * width + x) * 3
                return tuple(pixels[o:o + 3])

            left, right = at(sx + 40, sy + 100), at(sx + 600, sy + 100)
            above = at(sx + 320, sy - 10)

            if left == (255, 255, 255) and right == (0, 0, 0) \
                    and above == (0, 0, 0):
                break

            if "(camera) ended" in guest.seen[before:]:
                raise Failure("choosing 1280 x 720 ended the Camera app:\n"
                              + guest.seen[before:][-600:])

            if time.monotonic() > deadline:
                raise Failure("at 1280 x 720 the picture is not drawn at half "
                              "in 640 by 360: left %r, right %r, above it %r "
                              "- wanted white, black, black" %
                              (left, right, above))

            time.sleep(0.5)

        # The new stream's frames only: its count starts again from none.
        time.sleep(2.5)
        guest._read_available()
        switched = guest.seen.find("camera: Test pattern at 1280x720", before)
        totals = [int(n) for n in
                  re.findall(r"camera: \d+ frames a second, (\d+) in all",
                             guest.seen[switched:])]

        if "(camera) ended" in guest.seen[before:] or len(totals) < 2 \
                or totals[-1] <= totals[0]:
            raise Failure("at 1280 x 720 the frames stopped: %r\n%s"
                          % (totals, guest.seen[before:][-600:]))

        #
        # **A camera that sends nothing keeps its stream while it is looked
        # at.** The lease ran on frames *taken*, and a camera with none to
        # take had its stream closed three seconds after it opened - the
        # C920's first run with root, on 24 September, reopened every three
        # seconds and never showed a picture. The lease runs on looking now.
        # The harness offers a second pattern that never sends
        # (`pattern+silent`), chosen in the dots' Camera group by its name,
        # where the kit says its row is (`ui: Camera's menu item ...`).
        #
        before = len(guest.seen)
        click(wx + dx + 13, wy + dy + 13)   # the dots, as Camera told
        row = guest.wait_for_line("ui: Camera's menu item Silent pattern at ",
                                  "the dots' menu to open", before)
        rx, ry = (int(v) for v in
                  re.match(r"(\d+),(\d+)", row).groups())
        time.sleep(1.0)
        click(rx, ry)
        guest.wait_for_line("camera: Silent pattern at ",
                            "the silent pattern chosen from the menu", before)

        time.sleep(3 + 2.5)                 # the lease, and more
        guest._read_available()
        after = guest.seen[before:]
        looks = re.findall(r"camera: 0 frames a second", after)

        if "nobody has looked at it" in after \
                or after.count("the silent pattern opened") != 1 \
                or "(camera) ended" in after or len(looks) < 3:
            raise Failure("a camera that sends nothing did not keep its "
                          "stream while the app looked at it:\n"
                          + after[-900:])
    finally:
        stop_desktop(guest)

    return 8


def check_clipboard(guest):
    """Text selected in one application, and pasted into another.

    Three things, and they are separable on purpose because each of them
    failed differently while it was being built.

    **A drag selects.** `ui.editor` holds an anchor and a cursor and nothing
    else - there is no shift key on this machine to extend with, because a
    key arrives here as a byte and shift-plus-arrow is the same four bytes
    as an arrow. So the pointer is what makes a range, the press is the
    anchor, and the drag is the cursor.

    **Control-C and Control-V carry it across a process.** The
    clipboard lives in the window manager, which is the one process both
    applications already talk to, and the keys are behind the prefix for
    the same reason the window-moving keys are: Control-C is not available
    here - it is what stops a program, in nine checks in this file - so the
    letters everyone knows have to live behind something.

    **A copy is taken whole, whatever its size** (`docs/clipboard.md` C1).
    The clipboard is a region now, so the whole report copied leaves its
    highlight as it was - it shrank to the 1900 bytes a message held until
    December 2026 - and a megabyte copied by a window of its own comes back
    byte for byte on Control-V. That window is told of the copy by a
    `clipboard` event, and a read nobody pasted for is refused, before the
    paste and right after it.

    **And This Machine's report follows its window when it is made bigger**,
    checked here because this is the window already open: the window manager
    always put a grip on it, and the editor inside was pinned to its left
    and top alone, so what grew was a border of window colour.
    """
    #
    # **Where both windows are is read from the window manager, not assumed.**
    #
    # The clicks below used to be numbers: the report at 100,60, and the
    # gallery "about 460x350 near the top left". The report is always where
    # it asks to be. The gallery is not. It asks for 60,90, which is under
    # the report, and the window manager moves a window that would be more
    # than a third buried into a free quarter (`taken_at` in `wm.lua`). So
    # when `machine` gets its window first the gallery opens bottom right,
    # every click aimed at it lands in the report, and Control-V pastes
    # into a read-only editor - "changed nothing", for a reason that has
    # nothing to do with the clipboard. Which of the two gets its window
    # first is a race, and it went the wrong way four runs in a row.
    #
    # So each click is an offset into the window it is meant for, taken from
    # the line the window manager prints when it places one, and checked to
    # be clear of the other window's frame.
    #
    mark = len(guest.seen)

    def placed(title, seconds=25):
        """Where `title`'s window was put: x, y, w, h of what it draws in."""
        pattern = re.compile(r"wm: window " + re.escape(title)
                             + r" at (\d+),(\d+) (\d+)x(\d+)")
        deadline = time.monotonic() + seconds

        while True:
            guest._read_available()
            found = pattern.search(guest.seen, mark)

            if found:
                return tuple(int(v) for v in found.groups())

            if time.monotonic() > deadline:
                raise Failure(f"the window manager never placed {title!r}:\n"
                              + guest.seen[mark:][-1500:])

            time.sleep(0.25)

    # A window's frame around what it draws in: `BORDER` on three sides and
    # `TAB_H` above, in `wm.lua`. The tab is counted as the whole width, which
    # is more than a tab covers and errs towards "not clear".
    def covers(win, x, y):
        wx, wy, ww, wh = win
        return (wx - FRAME <= x < wx + ww + FRAME
                and wy - 26 <= y < wy + wh + FRAME)

    def clear_point(win, other, offsets):
        """The first offset into `win` that is clear of `other`'s frame."""
        for dx, dy in offsets:
            x, y = win[0] + dx, win[1] + dy

            if not covers(other, x, y):
                return x, y

        raise Failure(f"no point tried on the window at {win} is clear of "
                      f"the one at {other}")

    guest.type("wm machine:report,gallery")
    started(guest)

    report = placed("This Machine")
    gallery = placed("gallery")
    time.sleep(2.0)

    width, height, px = parse_ppm(guest.screendump())
    quiet = _highlight_area(width, height, px)

    #
    # Raise the report first, and do not assume it is already on top.
    #
    # **Which of the two is in front is the same race.** `wm machine,gallery`
    # spawns them in that order and `started` waits for the *first* window,
    # so the one that finishes opening last is the one raised - and that is
    # whichever took longer to build itself, not whichever was named last.
    # When the gallery is last, the drag below lands on it and selects
    # nothing, which is what this said before this click existed.
    #
    # A point in the report and clear of the gallery, wherever that landed.
    # Not the title bar: the left end of a tab is the close box.
    #
    x, y = clear_point(report, gallery, [(500, 640), (300, 600), (600, 300)])
    guest.mouse_to(*_to_tablet(x, y, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)
    time.sleep(1.0)

    #
    # A drag inside the report, whose editor is eight pixels in, so this
    # starts a few characters into a line and ends four lines down. The
    # report is on top now, so the gallery cannot be in the way.
    #
    guest.mouse_to(*_to_tablet(report[0] + 30, report[1] + 90, width, height))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_to(*_to_tablet(report[0] + 460, report[1] + 154, width, height))
    time.sleep(0.5)
    guest.mouse_button(False)
    time.sleep(0.8)

    width, height, px = parse_ppm(guest.screendump())
    dragged = _highlight_area(width, height, px)

    if dragged <= quiet + 200:
        raise Failure(
            f"dragging across the report selected nothing: {quiet} "
            f"highlighted pixels before and {dragged} after. Either the "
            "press is not setting an anchor, or `ui.editor` is not drawing "
            "the run between the anchor and the cursor."
        )

    def send(data, wait=0.6):
        guest.proc.stdin.write(data)
        guest.proc.stdin.flush()
        time.sleep(wait)

    send(b"\x03", 1.0)                       # Control-C, copy

    #
    # The gallery, raised from its bottom label rather than its title bar,
    # because the left of a tab is the close box and clicking it here closes
    # the window this phase is about to use. A point the report does not
    # cover: when the gallery opened under the report, the strip of it left
    # of the report is all there is to click.
    #
    x, y = clear_point(gallery, report, [(15, 306), (15, 14), (440, 306)])
    guest.mouse_to(*_to_tablet(x, y, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)
    time.sleep(1.0)

    # Its text field, which is `ui.field` and takes a paste at the caret,
    # where the gallery says it is. The gallery is on top now, so nothing
    # covers it.
    field = gallery_layout(guest, mark)["field"]
    guest.mouse_to(*_to_tablet(gallery[0] + field[0], gallery[1] + field[1],
                               width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)
    time.sleep(0.8)

    before = guest.screendump()

    send(b"\x16", 1.2)                       # Control-V, paste

    after = guest.screendump()

    if before == after:
        raise Failure(
            "Control-V changed nothing in the gallery's text field. The "
            "copy was made in a different application, so either the "
            "window manager is not holding the clipboard between the two "
            "or `ui.field` is not answering a paste."
        )

    #
    # And the cap. Back to the report, everything selected, then copied -
    # which is more than a message holds, so the selection has to come back
    # to the part that fits.
    #
    # Clear of the gallery, which is on top again and may have opened over
    # the part of the report this used to click.
    x, y = clear_point(report, gallery, [(300, 600), (500, 640), (600, 300)])
    guest.mouse_to(*_to_tablet(x, y, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)
    time.sleep(1.0)

    #
    # **The whole report, by its own Copy button** (8 in, 58 up from the
    # foot, `machine.lua`), and then by Control-A and Control-C: the window
    # manager says how many bytes it holds each time, and the two agree, with
    # the highlight left as it was. A report bigger than a message was cut to
    # 1900 bytes, with its highlight moved back, until C1.
    #
    clip_mark = len(guest.seen)
    guest.mouse_to(*_to_tablet(report[0] + 30, report[1] + report[3] - 46,
                               width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.2)
    guest.mouse_button(False)
    copied = guest.wait_for_line("machine: report copied, ",
                                 "This Machine to copy its report by its button",
                                 clip_mark)
    copied_bytes = int((re.match(r"(\d+)", copied) or re.match("(0)", "0")).group(1))
    held = guest.wait_for_line("wm: the clipboard holds text, ",
                               "the window manager to hold the report",
                               clip_mark)
    time.sleep(0.8)

    guest.mouse_to(*_to_tablet(report[0] + 200, report[1] + 340,
                               width, height))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.2)
    guest.mouse_button(False)
    time.sleep(0.8)

    send(b"\x01", 1.2)                       # Control-A, select everything

    width, height, px = parse_ppm(guest.screendump())
    everything = _highlight_area(width, height, px)

    keyed_mark = len(guest.seen)
    send(b"\x03", 1.5)                       # copy, all of it

    keyed = guest.wait_for_line("wm: the clipboard holds text, ",
                                "the window manager to hold the selection",
                                keyed_mark)

    width, height, px = parse_ppm(guest.screendump())
    capped = _highlight_area(width, height, px)

    if capped != everything:
        raise Failure(
            f"copying the whole report, {copied_bytes} bytes, changed its "
            f"highlight: {everything} highlighted pixels before the copy and "
            f"{capped} after - a copy takes all of it and leaves the "
            "selection alone."
        )

    if held.split(",")[0].strip() != keyed.split(",")[0].strip():
        raise Failure(
            f"the report copied by its button and by Control-A and Control-C "
            f"are different sizes on the clipboard: {held!r} and {keyed!r}."
        )

    #
    # **And the report follows its window.** The window manager has always
    # put a grip on this window, and the editor was built at the size the
    # window opened with and pinned to its left and top alone - so made
    # bigger, the window showed a border of its own colour round a report
    # the size it started. Diego, on the ThinkPad: "make sure is resizable
    # as well".
    #
    # Measured by the editor's own background, the commonest colour in a
    # band of it with nothing selected, against the window's colour in the
    # margin beside it: the two have to differ, or a report that did not grow
    # would read as one that did.
    #
    rx, ry, rw, rh = report

    #
    # **Room to grow, made when the window manager did not leave it.** Where
    # the report lands depends on what opened beside it: once the gallery
    # became a page of cards 658 tall, the report's own corner was taken and
    # it went to a slot at the bottom right, flush with the screen - and a
    # window with no room below cannot be made taller. So it is lifted by
    # its title bar first, as a person would, as far as there is room above.
    #
    below = (height - 6) - (ry + rh)

    if below < 80:
        lift = min(160 - below, ry - (STRIP_H + 26 + 10))

        if lift > 0:
            # By its header, which is its title bar (one chrome, 7 October):
            # 20 into the band, where the tab was 13 above it.
            gx, gy = rx + rw // 2, ry + 20
            guest.mouse_to(*_to_tablet(gx, gy, width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)

            for step in range(1, 9):
                guest.mouse_to(*_to_tablet(gx, gy - lift * step // 8,
                                           width, height))
                time.sleep(0.1)

            guest.mouse_button(False)
            time.sleep(1.0)
            ry -= lift

    guest.mouse_to(*_to_tablet(rx + 200, ry + 200, width, height))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.2)
    guest.mouse_button(False)
    time.sleep(0.8)

    width, height, px = parse_ppm(guest.screendump())
    paper = _commonest(width, px, (rx + 40, ry + rh - 200, rw - 120, 100))
    margin = _commonest(width, px, (rx + rw - 12, ry + rh // 3, 6, rh // 3))

    if paper == margin:
        raise Failure(
            f"This Machine's report and the window round it are both "
            f"{paper}, so whether the report grows with its window cannot be "
            "seen."
        )

    before = _colour_area(width, height, px, paper)
    grip_x, grip_y = rx + rw - 3, ry + rh - 3
    room_x = (width - 6) - (grip_x + 3)
    room_y = (height - 6) - (grip_y + 3)

    if room_x < 60 or room_y < 40:
        raise Failure(
            f"no room to make This Machine bigger: {room_x}x{room_y} left on "
            f"a {width}x{height} screen."
        )

    guest.mouse_to(*_to_tablet(grip_x, grip_y, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)

    # In steps, the way the Terminal's is dragged, and for its reason.
    for i in range(1, 9):
        guest.mouse_to(*_to_tablet(grip_x + room_x * i // 8,
                                   grip_y + room_y * i // 8,
                                   width, height))
        time.sleep(0.12)

    guest.mouse_button(False)

    # What the editor gains if it follows both edges, on the quarter of the
    # pixels `_colour_area` counts - and half of that, so text drawn into the
    # new room cannot fail a report that grew.
    gained = (room_x * (rh - 80) + room_y * (rw - 40)) // 4 // 2

    def followed(w_, h_, px_):
        grown = _colour_area(w_, h_, px_, paper) - before

        return True if grown > gained else None

    settle(guest, followed,
           "This Machine's window was made bigger and its report stayed the "
           "size it opened at: an editor that never said it follows the right "
           "and bottom edges, in a window the manager resized.",
           seconds=20)

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back after the "
                      "clipboard.")

    _clip_megabyte(guest)

    return 7


# A window of its own that copies a megabyte, is told, is refused a read it
# did not paste for, and reads it all after Control-V (`docs/clipboard.md`
# C1). Its lines start "clipprobe: ".
CLIP_PROBE = r"""
local ui = use("/Kosmos/Libraries/ui.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local win = ui.window{ title = "clipprobe", w = 320, h = 120 }

local function events(wait)
  local r = wmproto.poll(win.handle, wait)
  return r and r.events or {}
end

events(0)

local big = string.rep("0123456789abcdef", 65536) .. "THE-END"
local took, why = wmproto.copy(big)

print("clipprobe: copied " .. tostring(took) .. " " .. tostring(why))

local news

for _ = 1, 200 do
  for _, ev in ipairs(events(25)) do
    if ev.type == "clipboard" then news = ev end
  end

  if news then break end
end

print(("clipprobe: told %s %s %s"):format(tostring(news and news.kinds),
      tostring(news and news.sizes and news.sizes.text), tostring(news and news.serial)))

local text, refused = wmproto.paste()

print("clipprobe: unasked " .. tostring(text and #text) .. " " .. tostring(refused))
print("clipprobe: waiting")

local got

for _ = 1, 1200 do
  for _, ev in ipairs(events(25)) do
    if ev.type == "paste" or (ev.type == "key" and ev.code == 22) then
      local t, w = wmproto.paste()

      got = t and (#t .. " " .. t:sub(-7)) or ("nil " .. tostring(w))

      -- And a read naming no window - a program in the background - right
      -- after the paste a person made in this one.
      local regions = use("/Kosmos/Libraries/regions.lua")
      local r = regions.unmapped(4096)
      local bg, bgwhy = fs.send("/Running/wm", { type = "clip_get", kind = "text" }, r.cap)

      regions.free(r)
      print("clipprobe: behind " .. tostring(bg ~= nil) .. " " .. tostring(bgwhy))
    end
  end

  if got then break end
end

print("clipprobe: pasted " .. tostring(got))
"""


def _clip_megabyte(guest):
    """`CLIP_PROBE`, under a desktop of its own, and Control-V sent to it."""
    # In pieces, as `tabs.lua` is: a line typed at the prompt is cut at
    # about a kilobyte.
    guest.type("CLIP_SRC = ''")

    for at in range(0, len(CLIP_PROBE), 600):
        guest.type("CLIP_SRC = CLIP_SRC .. %r" % CLIP_PROBE[at:at + 600])
        time.sleep(0.3)

    guest.type("fs.write('/Temporary/clipprobe.lua', CLIP_SRC) print('clip' .. '-written')")
    guest.wait_for("clip-written", "write the clipboard's probe")
    mark = len(guest.seen)
    guest.type("wm /Temporary/clipprobe.lua")

    copied = guest.wait_for_line("clipprobe: copied ", "the probe to copy a megabyte", mark)
    want = 16 * 65536 + 7

    if copied.split()[0] != str(want):
        raise Failure(f"a window copying {want} bytes was answered {copied!r}: "
                      "the clipboard did not take a megabyte.")

    told = guest.wait_for_line("clipprobe: told ", "the probe to be told of its copy", mark)

    if told.split() != ["text", str(want), told.split()[-1]] or not told.split()[-1].isdigit():
        raise Failure(f"the clipboard event said {told!r}, where it should name "
                      f"the text, its {want} bytes and the copy's number.")

    unasked = guest.wait_for_line("clipprobe: unasked ", "the probe to read unasked", mark)

    if not unasked.startswith("nil ") or "paste a person made" not in unasked:
        raise Failure(f"a window read the clipboard with nobody pasting: {unasked!r}")

    guest.wait_for("clipprobe: waiting", "the probe to wait for its paste", since=mark)
    time.sleep(1.0)
    guest.proc.stdin.write(b"\x16")           # Control-V
    guest.proc.stdin.flush()

    behind = guest.wait_for_line("clipprobe: behind ", "a read naming no window", mark)
    pasted = guest.wait_for_line("clipprobe: pasted ", "the probe's paste", mark)

    if pasted.split() != [str(want), "THE-END"]:
        raise Failure(f"Control-V gave the probe {pasted!r}, where the whole "
                      f"megabyte, {want} bytes ending THE-END, was copied.")

    if not behind.startswith("false ") or "paste a person made" not in behind:
        raise Failure(f"a read naming no window was answered {behind!r}, right "
                      "after a paste in another window: a program in the "
                      "background could read what was copied.")

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    guest.wait_for(PROMPT, "the screen back after the clipboard's probe", since=mark)


def check_deskbar(guest):
    """A desktop you can start things from.

    `wm` with nothing asked for starts a desktop: the Tracker that draws the
    backdrop, and the Deskbar top right, which lists every window on the
    desktop and every program that declared itself an application. Clicking
    one of those launches it.

    Checked by counting tabs rather than by reading the lists: every window
    has exactly one tab, as wide as its title, so the count is the number of
    windows and does not depend on knowing where anything was placed.

    **The backdrop is not one of them**, and that is why this count is still
    one. A backdrop is undecorated - `wm.lua` gives no tab to a menu, a
    backdrop or the strip - so the thing that draws the desktop does not
    appear in a census of windows any more than the desktop itself would.

    The Deskbar asks the window manager what is on screen rather than asking
    /Running what registered. The difference is real: a program that opens a
    window by talking to the desktop directly - which the two oldest
    demonstrations here do - has a window and no registration, and would be
    missing from a list built the other way.
    """
    guest.type("wm Astra.desktop")
    started(guest)

    #
    # The Deskbar is a *strip* now, so it has no tab and does not appear in
    # a census of windows at all.
    #
    # This used to read "expected the Deskbar and nothing else, and counted
    # 1" - the 1 being the Deskbar's own tab. When the Deskbar became the
    # bar across the top it became chrome, like the desktop, and `wm.lua`
    # gives chrome no tab. So the thing to assert is that the strip opened,
    # which the window manager says outright, and the count becomes a
    # baseline rather than a claim.
    #
    # The baseline is what the real check below is made of: after choosing
    # something from the menu there has to be *more* than there was.
    #
    deadline = time.monotonic() + 30

    while "wm: window Deskbar at 0,0 " not in guest.seen:
        if time.monotonic() > deadline:
            raise Failure(
                "a bare `wm` did not open the Deskbar across the top.\n"
                "--- what the guest said ---\n" + guest.seen[-1200:])

        time.sleep(0.3)
        guest._read_available()

    #
    # **The baseline is taken once the machine has stopped opening windows.**
    #
    # The Deskbar starts what `startup.lua` lists - four applications - and
    # they arrive over a second or so. Sampling the count straight after
    # `wm` and then waiting for it to *rise* meant the rise came from those,
    # not from the menu: the check passed without the menu being involved at
    # all, which is the worst kind of green.
    #
    # So: wait for two readings the same, and use that.
    #
    width, height, px = parse_ppm(guest.screendump())
    before = windows_on(guest)

    settled = time.monotonic() + 25

    while time.monotonic() < settled:
        time.sleep(1.5)
        width, height, px = parse_ppm(guest.screendump())
        again = windows_on(guest)

        if again == before:
            break

        before = again

    #
    # Through the menu, which is where the applications are now.
    #
    # The Deskbar used to carry every application in a list of its own and
    # this clicked a row in it. It carries a *menu* now - three sections,
    # the way BeOS's Be menu had three folders - so the path is: press the
    # button, slide onto Applications, slide onto the first item, release.
    #
    # That is three more steps and they are the point: this check exists to
    # prove an application can be started from the Deskbar by a person, and
    # a person now has to open a menu and walk a submenu. A check that still
    # clicked where the old list was would pass on a Deskbar nobody could
    # use.
    #
    # deskbar.lua: the strip at 0,0, `STRIP_H` tall, with the Kosmos button
    # at its left end - twelve in, a 24-pixel icon, eight, then the word. Its
    # menu opens under the bar, at the window's own origin.
    #
    # It used to be a window in the top-right corner and these numbers were
    # measured from there, which is why they had to change: the bar is the
    # whole width now and the middle of it is somebody's window button.
    #
    # Every item in the Deskbar's menus has a picture, and a menu with
    # pictures gives every row the picture's height, 32 and four, from two
    # pixels in.
    #
    row_h = max(LAYOUT_ROW, 32 + 4)
    menu_x, menu_y = 0, STRIP_H

    # And its width, because the submenu opens beside it: the widest name,
    # `Applications`, then the padding, the arrow and the picture - the sum
    # `menu_metrics` in ui.lua makes.
    top_w = len("Applications") * GLYPH_W + 8 * 2 + 12 + 12 + 32 + 6

    # Everything after this point follows a click on the bar.
    opened_at = len(guest.seen)

    guest.mouse_to(*_to_tablet(40, 18, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)
    time.sleep(1.2)

    #
    # **The menu's width as the window manager says it opened**, rather
    # than as its widest name was guessed: the guess was `Applications`,
    # and a wider name in the menu (Switch Desktop..., until 29 November
    # 2026) opened the submenu further right than the pointer went, and the
    # press landed in the menu itself.
    #
    guest._read_available()
    said = re.search(r"wm: menu of Deskbar at \d+,\d+ (\d+)x\d+",
                     guest.seen[opened_at:])

    if said:
        top_w = int(said.group(1))

    # Media is the first row; hovering it opens its submenu, which
    # the window manager forwards because a menu is open.
    guest.mouse_to(*_to_tablet(menu_x + 40, menu_y + 2 + row_h // 2,
                               width, height))
    time.sleep(1.4)

    # And the first item in that submenu, which sits beside the parent row.
    guest.mouse_to(*_to_tablet(menu_x + top_w + 30, menu_y + 2 + row_h // 2 + 4,
                               width, height))
    time.sleep(0.8)

    # From here on, any window the window manager opens is this choice's.
    chose = len(guest.seen)

    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)

    #
    # **Asked of the window manager rather than counted off the screen.**
    #
    # This counted title bars before and after, and the count is a pixel
    # heuristic: a title bar is a long horizontal run of tab colour, and a
    # run that overlaps one seen a few rows above is taken to be the same
    # window continuing. With five windows on a 1920x1080 desktop the new
    # one lands overlapping an old one often enough that the count does not
    # move, so the check failed while the launch it was testing worked
    # perfectly - which is the third time that heuristic has cost a day.
    #
    # The window manager says when it opens a window and what it is called.
    # That is the thing that decides it, so that is what to ask - the same
    # rule the rest of this file follows for everything that could look
    # right and be wrong.
    #
    deadline = time.monotonic() + 25
    opened = None

    while opened is None and time.monotonic() < deadline:
        guest._read_available()
        # A title has spaces in it - "About Kosmos" - so the name is
        # taken up to the position, not up to the first space.
        opened = re.search(r"wm: window (.+?) at \d+,\d+ ",
                           guest.seen[chose:])

        if opened is None:
            time.sleep(0.4)

    if opened is None:
        raise Failure(
            "choosing the first item of the Kosmos menu's first "
            "section opened no window. Either the menu did not open, or its "
            "submenu did not (the window manager forwards pointer movement "
            "only while a menu is open - see `pointer_pass`), or the item "
            "names a program that is not there.\n"
            "--- what the window manager said ---\n"
            + "\n".join(l.strip() for l in guest.seen[chose:].splitlines()
                         if "menu of" in l or "launch" in l
                         or "wm: window" in l)[-900:])

    after = before + 1

    #
    # **And clicking the bar must not resize the desktop.**
    #
    # `pointer_pass` raises whatever is under the pointer before it asks
    # what kind of window it is, so a click on the Deskbar raises the strip
    # itself. `raise` used to take the window out of `windows`, count the
    # strips in that incomplete list - finding none - and resize the
    # backdrop to the whole screen, then put it back and resize it again.
    #
    # Every click on the bar therefore reallocated and repainted an 8 MB
    # desktop surface twice. On a ThinkPad that is a visible flicker across
    # the screen; under QEMU it hid in the noise and the gate stayed green,
    # which is why this check exists at all.
    #
    # The window manager says the backdrop's size every time it sets it, so
    # counting those lines is the whole test: one at startup, and no more.
    #
    resized = len(re.findall(r"wm: the desktop is below the strip", 
                             guest.seen[opened_at:]))

    if resized > 0:
        raise Failure(
            f"clicking the Deskbar resized the desktop {resized} time(s). "
            "`raise` must count the strips over a *complete* window list - "
            "it raises the strip itself, so counting while the strip is "
            "removed finds none and gives the backdrop the whole screen.\n"
            + "\n".join(l.strip() for l in guest.seen[opened_at:].splitlines()
                         if "below the strip" in l)[-500:])

    if False:
        raise Failure(
            f"clicking an application in the Deskbar started nothing: "
            f"{before} window(s) before and {after} after. Either the launch "
            "request is not reaching the window manager, or the program it "
            "named is not marked `-- kosmos: application` and so is not in "
            "the list at all."
        )

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back from the desktop.")

    return 3


def check_deskbar_layers(guest):
    """**The Deskbar's menu in two layers** (`roadmap.md` 6zd): the menu as it
    ships in `/Kosmos/Deskbar`, laid out from each application's header, and
    a person's own in `/Home/Deskbar`, merged.

    A home with a person's own menu in it - a Demos holding a note that
    hides Plasma, a Games of their own and their own Processes - and the
    Deskbar started over it: its menu, read back, has Work from the menu
    that ships, Falling Blocks in the shipped Games, the Cube shipped, no Plasma, their Games and their
    Processes, marked theirs.

    (Until 0.11.512 this home also held what the September Deskbar had
    seeded, which went to the Trash once; every home in use had started a
    Deskbar since, and Diego agreed the migration goes - `cleanup.md` 3.)

    Then the launcher editor on two shipped items: Save on the Calculator
    writes the person's own at the same place in `/Home/Deskbar`, and Hide
    on Blocks leaves a note there, `kind` hidden - which Tracker describes
    for what it is (`tools/test_filetypes.lua`).
    """
    setup = (
        'for _, d in ipairs({ "", "/Demos", "/Games", "/System" }) do '
        'fs.send("/Home/Deskbar" .. d, { type = "mkdir" }) end '
        'local function l(p, prog, args) fs.write(p, "") fs.setattr(p, '
        '{ kind = "launcher", type = "launcher", program = prog, '
        'args = args or "" }) end '
        'fs.write("/Home/Deskbar/Demos/plasma", "") '
        'fs.setattr("/Home/Deskbar/Demos/plasma", { kind = "hidden", '
        'type = "hidden" }) '
        'l("/Home/Deskbar/Games/mine", "/Home/mine.lua") '
        'l("/Home/Deskbar/System/procs", "/Kosmos/Apps/procs.lua", "--wide") '
        'print("layers" .. "-set")'
    )
    guest.type(setup)
    guest.wait_for("layers-set", "write a person's own menu in /Home")

    probe = (
        "local hz = fs.read('/Devices/cpu').counter_hz "
        "local till = sys.ticks() + hz * 20 local said "
        "repeat said = fs.read('/Running/Deskbar/menu') "
        "if said then break end sys.yield() until sys.ticks() > till "
        "print('layers-menu ' .. tostring(said))"
    )
    guest.type("fs.write('/Temporary/layers.lua', %r)" % probe)
    time.sleep(1.0)

    def stop():
        back = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if PROMPT in guest.seen[back:]:
                break

            time.sleep(0.3)

    try:
        mark = len(guest.seen)
        guest.type("wm deskbar,/Temporary/layers.lua")
        menu = guest.wait_for_line("layers-menu ", "the menu read back", mark)
    finally:
        stop()

    sections = dict(part.split(": ", 1) for part in menu.split("; ")[1:])

    def rows(name):
        return [r.strip() for r in sections.get(name, "").split(",")]

    # The nine sections of 1 December: Calculator and Tracker are Work's,
    # and Falling Blocks ships in Games, beside the person's own.
    apps, demo_rows, games, system = (rows("Work"), rows("Demos"),
                                      rows("Games"), rows("System"))

    if not ("calc" in apps and "tracker" in apps):
        raise Failure("Work in the menu is not the one that ships: %r"
                      % sections.get("Work"))

    if "fractal" not in demo_rows or any(r.startswith("plasma") for r in demo_rows):
        raise Failure("Demos in the menu kept Plasma or lost GPU Fractal: "
                      "%r" % sections.get("Demos"))

    if "mine*" not in games or "blocks" not in games or "procs*" not in system:
        raise Failure("the person's own Games and Processes are not in the menu "
                      "as theirs: Games %r, System %r"
                      % (sections.get("Games"), sections.get("System")))

    # The launcher editor on the menu as it ships: Save and Hide.
    def edit(item, verb):
        mark = len(guest.seen)
        guest.type("wm launcheredit:/Kosmos/Deskbar/" + item)

        try:
            line = guest.wait_for_line("wm: window Launcher at ",
                                       "the launcher editor to open", mark)
            at = guest.wait_for_line("launcheredit: hide at ",
                                     "the launcher editor to say where its "
                                     "verbs are", mark)
            x, y = (int(v) for v in re.match(r"(\d+),(\d+)", line).groups())
            hx, hy, sx, sy = (int(v) for v in re.findall(r"\d+", at)[:4])
            time.sleep(2.0)
            width, height, _ = parse_ppm(guest.screendump())
            px, py = (hx, hy) if verb == "hide" else (sx, sy)
            guest.mouse_to(*_to_tablet(x + px, y + py, width, height))
            time.sleep(0.4)
            guest.mouse_button(True)
            time.sleep(0.1)
            guest.mouse_button(False)
            time.sleep(2.0)
        finally:
            stop()

    edit("Work/calc", "save")
    edit("Games/blocks", "hide")

    guest.type(
        'local c = fs.getattr("/Home/Deskbar/Work/calc") or {} '
        'local b = fs.getattr("/Home/Deskbar/Games/blocks") or {} '
        'print("layers" .. "-edit", c.kind, c.program, b.kind, b.type)')
    edited = guest.wait_for_line("layers-edit\t", "the edits read back")

    if edited.split("\t") != ["launcher", "/Kosmos/Apps/calc.lua", "hidden",
                              "hidden"]:
        raise Failure("Save on a shipped launcher and Hide on another did not "
                      "leave the person's own and a note: %r" % edited)

    return 4


def check_file_types(guest):
    """**What opens what, chosen in Preferences and shown in Info**
    (`roadmap.md` 6z, `docs/rightclick.html`). Diego: "file associations
    with programs is nowhere to be found", "A preference panel should be
    added for this to be configurable as well for all file types and what
    programs handle those files".

    Each application says what it opens in its header; the File types page
    lists every type something opens. Opened on it with `--find conf`, as a
    person typing in its Find field would:

      it says it shows one row, and where its choice is;
      Network chosen there for a settings file is what the page says it
      chose, and what `/Home/Preferences/filetypes` keeps - only that, the
      one choice that differs from the default;
      Info on the file then says it opens with Network, of Text Editor and
      Network.

    **The control**: with the choice taken out of the file, Info on the same
    file says Text Editor, the default - so it was the choice that Info read.

    And Tracker's right click on the file: Open with, Text Editor the default
    and then Network, and Network chosen starts Network on it, this once.

    **A settings file**, since 0.12.181: this phase wants a type two of the
    image's own applications open. It was a film until 0.12.96, when Video
    went to the disk, and a settings file until Network stopped opening Markdown (the
    app review's R3); `.conf` is Text Editor's and Network's.
    """
    guest.type('fs.write("/Home/hosts.conf", "a settings file, as far as its name goes") '
               'fs.write("/Home/Preferences/filetypes", {}) '
               'print("types" .. "-set")')
    guest.wait_for("types-set", "put a settings file in /Home")

    def stop():
        back = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if PROMPT in guest.seen[back:]:
                break

            time.sleep(0.3)

    try:
        mark = len(guest.seen)
        guest.type("wm preferences:filetypes --find conf")
        line = guest.wait_for_line("wm: window Preferences at ",
                                   "Preferences to open", mark)
        said = guest.wait_for_line("preferences: file types, ",
                                   "the File types page to be drawn", mark)
        found = re.match(r"(\d+) rows, a choice at (\d+),(\d+)", said)

        if not found or found.group(1) != "1":
            raise Failure("the File types page found for conf is not one row "
                          "with a choice in it: %r" % said)

        x, y = (int(v) for v in re.match(r"(\d+),(\d+)", line).groups())
        cx, cy = int(found.group(2)), int(found.group(3))
        time.sleep(1.5)
        width, height, _ = parse_ppm(guest.screendump())

        def click(px, py):
            guest.mouse_to(*_to_tablet(px, py, width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)
            time.sleep(0.6)

        before = len(guest.seen)
        click(x + cx, y + cy)
        menu = guest.wait_for_line("wm: menu of Preferences at ",
                                   "the file's choice to open", before)
        mx, my = (int(v) for v in re.match(r"(\d+),(\d+)", menu).groups())
        time.sleep(1.0)
        click(mx + 20, menu_row_middle(my, 2))
        chose = guest.wait_for_line("preferences: .conf opens with ",
                                    "Network to be chosen for a settings file", before)
    finally:
        stop()

    if chose != "network":
        raise Failure("choosing Network for a settings file said %r" % chose)

    guest.type('local t = fs.read("/Home/Preferences/filetypes") or {} '
               'local n = 0 for _ in pairs(t) do n = n + 1 end '
               'print("types" .. "-kept", t.conf, n)')
    kept = guest.wait_for_line("types-kept\t", "the choice read back")

    if kept.split("\t") != ["network", "1"]:
        raise Failure("/Home/Preferences/filetypes does not keep Network for a "
                      "settings file and nothing else: %r" % kept)

    def info_says():
        mark = len(guest.seen)
        guest.type("wm info:/Home/hosts.conf")

        try:
            return guest.wait_for_line("info: .conf opens with ",
                                       "Info to say what opens a settings file", mark)
        finally:
            stop()

    shown = info_says()

    if shown != "network, of texteditor, network":
        raise Failure("Info on a settings file, with Network chosen, says %r" % shown)

    guest.type('fs.write("/Home/Preferences/filetypes", {}) '
               'print("types" .. "-cleared")')
    guest.wait_for("types-cleared", "take the choice out")
    shown = info_says()

    if shown != "texteditor, of texteditor, network":
        raise Failure("Info on a settings file with nothing chosen says %r - wanted "
                      "Text Editor, the default" % shown)

    #
    # **Open with, from Tracker's right click**: on the file, its second
    # row, and in it Text Editor, the default, then Network - which starts
    # Network on the file, this once. A folder with only the file in it, so it is the
    # list's first row.
    #
    guest.type('fs.send("/Home/typestest", { type = "mkdir" }) '
               'fs.write("/Home/typestest/hosts.conf", "a settings file, by its name") '
               'print("types" .. "-folder")')
    guest.wait_for("types-folder", "put a settings file in a folder of its own")

    try:
        mark = len(guest.seen)
        guest.type("wm tracker:/Home/typestest")
        line = guest.wait_for_line("wm: window Tracker at ",
                                   "Tracker to open on the file", mark)
        content = guest.wait_for_line("tracker: content at ",
                                      "Tracker to say where its list is", mark)
        wx, wy = (int(v) for v in re.match(r"(\d+),(\d+)", line).groups())
        first_row_y = (int(re.match(r"(\d+)", content).group(1))
                       + LAYOUT_ROW + 1 + LAYOUT_ROW // 2)
        time.sleep(2.0)
        width, height, _ = parse_ppm(guest.screendump())

        def to(px, py):
            guest.mouse_to(*_to_tablet(px, py, width, height))

        at = len(guest.seen)
        to(wx + 260, wy + first_row_y)
        time.sleep(0.3)
        guest.mouse_button(True, "right")
        time.sleep(0.1)
        guest.mouse_button(False, "right")
        said = guest.wait_for_line("wm: menu of Tracker at ",
                                   "the file's menu to open", at)
        mx, my = (int(v) for v in re.match(r"(\d+),(\d+)", said).groups())
        time.sleep(1.0)

        # Onto Open with, and its submenu opens beside it.
        sub_at = len(guest.seen)
        to(mx + 20, menu_row_middle(my, 2))
        said = guest.wait_for_line("wm: menu of Tracker at ",
                                   "Open with's submenu to open", sub_at)
        sx, sy = (int(v) for v in re.match(r"(\d+),(\d+)", said).groups())
        time.sleep(0.8)
        to(sx + 20, menu_row_middle(my, 2))
        time.sleep(0.5)
        to(sx + 20, menu_row_middle(sy, 2))
        time.sleep(0.5)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)
        launched = guest.wait_for_line("wm: launched network -> ",
                                       "Network to start on the file from Open "
                                       "with", at)

        if not launched.startswith("true"):
            raise Failure("Network chosen from Open with did not start: %r"
                          % launched)
    finally:
        stop()

    return 6


def check_compress(guest):
    """**Compress and Extract in Tracker** (`roadmap.md` 6v,
    `docs/rightclick.html`). Diego: "add a way to right click a file in
    tracker, open context menu, click 'compress' and it will Zip the file",
    and "Same thing win uncompressing zip files".

    A folder, `renders`, with two files in it, in a folder of its own:

      Compress from its right click starts `zip` on it, and Tracker says the
      job is done - `renders.zip` beside it;
      Extract from the zip's right click starts `unzip`, into `renders 2`,
      since `renders` is taken, and Tracker says that is done too;
      and the two files are in it, as they were.

    The zip itself is checked against Python's `zipfile` in
    `run_interchange.py`; this is Tracker's half - its menus, its jobs and
    what it says when they end.
    """
    body = "every frame is a picture " * 40

    guest.type('fs.send("/Home/ztest", { type = "mkdir" }) '
               'fs.send("/Home/ztest/renders", { type = "mkdir" }) '
               'fs.write("/Home/ztest/renders/a.txt", string.rep("every frame is a picture ", 40)) '
               'fs.write("/Home/ztest/renders/b.txt", "bee") '
               'print("zipped" .. "-set")')
    guest.wait_for("zipped-set", "make a folder to compress")

    def stop():
        back = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 15

        while time.monotonic() < deadline:
            guest._read_available()

            if PROMPT in guest.seen[back:]:
                break

            time.sleep(0.3)

    try:
        mark = len(guest.seen)
        guest.type("wm tracker:/Home/ztest")
        line = guest.wait_for_line("wm: window Tracker at ",
                                   "Tracker to open", mark)
        content = guest.wait_for_line("tracker: content at ",
                                      "Tracker to say where its list is", mark)
        wx, wy = (int(v) for v in re.match(r"(\d+),(\d+)", line).groups())
        first_row_y = (int(re.match(r"(\d+)", content).group(1))
                       + LAYOUT_ROW + 1 + LAYOUT_ROW // 2)
        time.sleep(2.0)
        width, height, _ = parse_ppm(guest.screendump())

        def menu_choose(row_y, row, separators, what):
            at = len(guest.seen)
            guest.mouse_to(*_to_tablet(wx + 260, wy + row_y, width, height))
            time.sleep(0.3)
            guest.mouse_button(True, "right")
            time.sleep(0.1)
            guest.mouse_button(False, "right")
            said = guest.wait_for_line("wm: menu of Tracker at ", what, at)
            mx, my = (int(v) for v in re.match(r"(\d+),(\d+)", said).groups())
            time.sleep(1.0)
            guest.mouse_to(*_to_tablet(mx + 20,
                                       menu_row_middle(my, row, separators),
                                       width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.1)
            guest.mouse_button(False)

        # The folder's menu: Open, a separator, Pin to sidebar, Compress -
        # the fourth row, a separator counted as one, as the places phase
        # counts it.
        at = len(guest.seen)
        menu_choose(first_row_y, 4, 1, "the folder's menu to open")
        guest.wait_for_line("tracker: compress into /Home/ztest/renders.zip",
                            "Compress to start zip on the folder", at)
        deadline = time.monotonic() + 30

        while "tracker: compress done" not in guest.seen[at:]:
            if ("tracker: compress failed" in guest.seen[at:]
                    or time.monotonic() > deadline):
                raise Failure("Compress on a folder did not finish: "
                              + guest.seen[at:][-600:])

            guest._read_available()
            time.sleep(0.3)

        # The zip is the list's second row now: folders, then files.
        time.sleep(1.5)
        at = len(guest.seen)
        menu_choose(first_row_y + LAYOUT_ROW, 1, 0, "the zip's menu to open")
        guest.wait_for_line("tracker: extract into /Home/ztest/renders 2",
                            "Extract to start unzip into renders 2", at)
        deadline = time.monotonic() + 30

        while "tracker: extract done" not in guest.seen[at:]:
            if ("tracker: extract failed" in guest.seen[at:]
                    or time.monotonic() > deadline):
                raise Failure("Extract on the zip did not finish: "
                              + guest.seen[at:][-600:])

            guest._read_available()
            time.sleep(0.3)
    finally:
        stop()

    guest.type('print("zipped" .. "-back", fs.getattr("/Home/ztest/renders.zip") ~= nil, '
               'fs.read("/Home/ztest/renders 2/a.txt") == string.rep("every frame is a picture ", 40), '
               'fs.read("/Home/ztest/renders 2/b.txt"))')
    back = guest.wait_for_line("zipped-back\t", "the files read back")

    if back.split("\t") != ["true", "true", "bee"]:
        raise Failure("the zip and the folder it opened into do not hold the "
                      "two files: %r" % back)

    return 3


def check_focus_shown(guest):
    """The Deskbar shows where the focus went, at once.

    Diego, on the ThinkPad: when he moved the focus to another application,
    its button on the Deskbar took "like half a second" to show as selected.
    The bar learned where the focus was by asking the window manager on its
    tick, which is once a second, so a focus that moved anywhere but on the
    bar reached it up to a second late. Measured here before anything
    changed: 290 to 1029 ms from the focus moving to the bar's next frame,
    about 600 on average. The window manager now posts the bar a `windows`
    event when its list changes (`tell_watchers` in `wm.lua`).

    **Timed on the guest's own counter**, by two notes the window manager
    writes under `trace`: `focus <title> at <us>` when the top of its stack
    changes, and `draw <title> at <us>` when a window finishes a frame. The
    difference is how long the bar took to finish a frame after the focus
    moved, on the one clock both happened on. A screendump takes most of a
    second here and could not tell 50 ms from 500.

    **The picture says what that frame showed.** After each change the
    button of the window with the focus has to be drawn pressed and the
    other not, so a frame that arrived quickly with the old focus in it does
    not pass.

    Three ways the focus moves, three rounds of each, and **every** sample
    has to land under the bound. The press on the bar's own button was never
    slow - it paints what it asked for - so it is here to stay that way; the
    tab and the key are what a one-second tick fails. The wait before each
    change is a little longer than the one before, so the samples land at
    different points of such a tick rather than all at one: against the old
    bar, before that wait was stepped, every Control-W Tab read about 280 ms
    and would have passed on its own.

    And one that is not about time. A window put away by its own minimise
    box stays at the top of the window manager's stack, so it is still
    reported `focused` - and the bar drew it pressed, as the window you are
    in. Its button must not be.
    """
    #
    # **The bound.** The old bar's frames came 1140 ms apart. The floor is the
    # bar's own paint, which is what a press on its button has always cost -
    # about 100 ms here, with `trace` printing every stage of every pass -
    # and every path costs that now. 400 leaves room for a busy host and is
    # still well inside the tick.
    #
    BOUND_MS = 400

    mark = len(guest.seen)
    guest.type("wm trace,deskbar,/Kosmos/Examples/Replicants/clock.lua,calc")

    #
    # Where each window landed, and the order they opened in: the bar sorts
    # its buttons by handle, and handles are given out in that order.
    #
    placed, order, tab_wide = {}, [], {}
    deadline = time.monotonic() + 40

    while time.monotonic() < deadline:
        for m in re.finditer(r"wm: window (.+?) at (\d+),(\d+) (\d+)x(\d+)"
                             r"(?:, a tab (\d+) wide)?", guest.seen[mark:]):
            if m.group(1) not in placed:
                placed[m.group(1)] = tuple(int(v) for v in m.groups()[1:5])
                tab_wide[m.group(1)] = int(m.group(6) or 0)
                order.append(m.group(1))

        if {"Deskbar", "Clock", "Calculator"} <= set(placed):
            break

        time.sleep(0.3)
    else:
        raise Failure(
            "`wm trace,deskbar,...clock.lua,calc` did not open the bar and both "
            f"windows; the window manager reported {order}.")

    apps = [t for t in order if t != "Deskbar"]

    while "wm: draw Deskbar at" not in guest.seen[mark:]:
        if time.monotonic() > deadline:
            raise Failure("the Deskbar never finished a frame.")
        time.sleep(0.3)

    #
    # **Each with its own picture** (`roadmap.md` 6r). Diego, 27 September,
    # with a photograph of the bar: "all the app icons look the same, not the
    # real app icon as it should be". The window manager knew a window's
    # program only when it had launched it for the Deskbar, and remembered
    # it for the next window to open - so these two, started by `wm` itself,
    # had none, and the Deskbar's own login launches overwrote each other
    # before their windows arrived. A window says the file it runs now, and
    # the Deskbar says, once a program, which picture it drew it with.
    #
    wanted = {"clock": "clock", "calc": "calculator"}
    drawn = {}
    seen_by = time.monotonic() + 15

    while drawn != wanted and time.monotonic() < seen_by:
        guest._read_available()

        for name in wanted:
            m = re.search(r"deskbar: /Kosmos/\S+/%s\.lua draws as (\S+)" % name,
                          guest.seen[mark:])
            drawn[name] = m and m.group(1)

        time.sleep(0.3)

    if drawn != wanted:
        raise Failure(
            "the Deskbar did not draw the clock and the calculator, which the "
            "window manager started, with their own pictures - wanted %r, "
            "drew %r" % (wanted, drawn))

    time.sleep(2)
    width, height, _ = parse_ppm(guest.screendump())

    # wm.lua: BORDER is `FRAME` and TAB_H is 26, and the boxes are the run
    # `boxes_x` puts 72 pixels in from the *tab's* right edge -
    # the whole frame's with a bar across it, the title's end with a BeOS
    # tab, whose width the window manager says as it places the window.
    # The window is its page now, its header the title bar (one chrome, 7
    # October): no border round it and no tab above, so a point 13 into it
    # is on the header's band, which a press takes hold of as it did a tab.
    def frame(title):
        return placed[title]

    def tab_point(title):
        """A point on the header's band that the other window does not
        cover."""
        fx, fy, fw, _ = frame(title)
        ox, oy, ow, oh = frame([t for t in apps if t != title][0])
        y = fy + 13

        # Clear of the three at the right, which take the last 72.
        for x in range(fx + 40, fx + fw - 80, 8):
            if not (ox <= x < ox + ow and oy <= y < oy + oh):
                return x, y

        raise Failure(f"no part of {title}'s tab is clear of the other "
                      "window, so it cannot be pressed.")

    # deskbar.lua: the Kosmos end is 12, an icon, 8, the word and 12; then a
    # button per window, `TASK_W` 190 wide with a `GAP` of 4.
    kosmos_w = 12 + DESKBAR_ICON + 8 + len("Kosmos") * GLYPH_W + 12

    def button_x(i):
        return kosmos_w + 4 + i * (190 + 4)

    # deskbar.lua's `lit`, and its ladder: a button is `FACE` per cent toward
    # white from the strip, and pressed is 20 per cent darker than that.
    def lit(c, k):
        if k >= 0:
            return tuple(v + ((255 - v) * k) // 100 for v in c)
        return tuple(v + (v * k) // 100 for v in c)

    face = lit(TAB, 24)
    pressed = lit(face, -20)

    def buttons_now():
        w, _, px = parse_ppm(guest.screendump())
        # Two in from the button's left edge: inside its fill, left of its
        # icon, and on a row the rounded corners do not reach.
        return [tuple(px[(18 * w + button_x(i) + 2) * 3:
                         (18 * w + button_x(i) + 2) * 3 + 3])
                for i in range(len(apps))]

    def click(x, y):
        guest.mouse_to(*_to_tablet(x, y, width, height))
        time.sleep(0.2)
        guest.mouse_button(True)
        guest.mouse_button(False)

    def shown(since, how, frame=0):
        """Where the focus went, and how long the bar took to finish a frame
        after it did: the first, or the one `frame` after that."""
        limit = time.monotonic() + 6

        while time.monotonic() < limit:
            said = guest.seen[since:]

            # The first move onto an application. A press on the bar raises
            # the strip before the bar asks for anything, and that is noted
            # as a move too.
            for f in re.finditer(r"wm: focus (.+?) at (\d+)us", said):
                if f.group(1) in apps:
                    drawn = re.findall(r"wm: draw Deskbar at (\d+)us",
                                       said[f.end():])

                    if len(drawn) > frame:
                        return (f.group(1),
                                (int(drawn[frame]) - int(f.group(2))) / 1000.0)
                    break

            time.sleep(0.05)

        raise Failure(
            f"after {how}, the window manager noted no move of the focus "
            "onto an application followed by a Deskbar frame, in 6 s.\n"
            + "\n".join(l.strip() for l in guest.seen[since:].splitlines()
                        if "wm: focus" in l or "draw Deskbar" in l)[-800:])

    samples = []
    current = None

    def change(how, act):
        nonlocal current

        #
        # **A different wait before each one, stepping through a second.**
        #
        # Everything between two changes - a screendump, the sleeps - takes
        # about the same time, so without this every sample landed at the
        # same point of the old bar's one-second tick: against the old bar
        # every Control-W Tab read about 280 ms and every tab press about a
        # second, and a small shift in the harness's timing could have put
        # them all under the bound together. Stepped by 170 ms, the samples
        # walk right round a tick that size instead of sitting at one point
        # of it.
        #
        time.sleep(0.2 + (len(samples) * 0.17) % 1.2)

        since = len(guest.seen)
        act()
        title, ms = shown(since, how)

        if title == current:
            raise Failure(f"{how} did not move the focus off {title}.")

        current = title
        want = [pressed if t == title else face for t in apps]
        got = buttons_now()
        frame = 0

        # The bar's own once-a-second frame can fall between the move and
        # the answer to it. The move is shown by the first frame that has
        # it, and that is the one held to BOUND_MS.
        while got != want and ms <= BOUND_MS:
            frame += 1
            _, ms = shown(since, how, frame)
            got = buttons_now()

        samples.append((how, title, ms))

        if got != want:
            raise Failure(
                f"after {how} moved the focus to {title}, the Deskbar's "
                f"buttons for {apps} are {got}; pressed is {pressed} and a "
                f"button that is not is {face}, {ms:.0f} ms and {frame + 1} "
                f"frames after the move, and at most {BOUND_MS} ms are allowed.")

        time.sleep(0.4)

    def other():
        return [t for t in apps if t != current][0]

    def next_window():
        guest.sendkey("alt-tab")

    # The first window opened is never the last, so this always moves it.
    change("a press on a window's tab", lambda: click(*tab_point(apps[0])))

    for _ in range(3):
        change("a press on the other window's tab",
               lambda: click(*tab_point(other())))
        change("Alt+Tab", next_window)
        change("a press on the other window's Deskbar button",
               lambda: click(button_x(apps.index(other())) + 60, 18))

    report = ", ".join(f"{ms:.0f}" for _, _, ms in samples)
    print(f"deskbar focus: the bar finished a frame {report} ms after the "
          "focus moved")

    slow = [(how, title, ms) for how, title, ms in samples if ms > BOUND_MS]

    if slow:
        raise Failure(
            f"the Deskbar showed a focus change more than {BOUND_MS} ms after "
            "it happened: "
            + "; ".join(f"{how} to {title} took {ms:.0f} ms"
                        for how, title, ms in slow)
            + f". All of them: {report} ms. A bar that learns the focus by "
            "asking on its one-second tick reads like this - the window "
            "manager has to post it `windows` when the list changes "
            "(`tell_watchers`).")

    #
    # Minimised by its own box, and not drawn as the window you are in.
    #
    #
    # The minimise box, which is the *second* of the three at the right
    # since 24 September (`OUT.SLOT`: green, amber, red). `boxes_x` in
    # wm.lua ends the run `MARGIN` from the frame and each box takes a
    # `BOX_W` slot: three slots and the margin, 62 and 10 since 0.10.149, so
    # the run starts 72 in and minimise 22 after that.
    #
    since = len(guest.seen)
    fx, fy, fw, _ = frame(current)
    # In its header now (one window chrome, 7 October): 22 past where the
    # window manager says the three begin, and 9 into the box.
    three = re.findall(r"wm: %s's three at (\d+),(\d+)" % re.escape(current),
                       guest.seen)

    if not three:
        raise Failure(f"the window manager never said where {current}'s "
                      "three are in its header")

    lx, ly = (int(v) for v in three[-1])
    click(fx + lx + 22 + 9, fy + ly + 9)

    limit = time.monotonic() + 6

    while not re.search(r"wm: draw Deskbar at", guest.seen[since:]):
        if time.monotonic() > limit:
            raise Failure("minimising a window drew nothing on the Deskbar "
                          "in 6 s.")
        time.sleep(0.05)

    #
    # **Until the button lets go, or six seconds.** The press alone raises
    # the window and draws the bar, before the release minimises it, and the
    # window manager says nothing when it minimises - so the first frame
    # after the click could be the one from before. Read once, that was a
    # check that failed now and then (`roadmap.md` 6q), and every time once
    # the harness stopped pausing 0.15 s after each pointer event
    # (`testing.md` 18.219). A bar that draws a minimised window as the one
    # you are in never lets go, and still fails.
    #
    while (buttons_now()[apps.index(current)] == pressed
           and time.monotonic() < limit + 6):
        time.sleep(0.3)

    if buttons_now()[apps.index(current)] == pressed:
        raise Failure(
            f"{current}, minimised by its own box, is drawn pressed on the "
            "Deskbar - as the window you are in. It stays at the top of the "
            "window manager's stack and so is reported `focused`; the bar "
            "has to read that as selected only while it is not hidden.")

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while PROMPT not in guest.seen[mark:]:
        if time.monotonic() > deadline:
            raise Failure("Control-C did not get the screen back from the "
                          "desktop.")
        time.sleep(0.3)

    return 4


def check_panel(guest):
    """The Open and Save window every application shares, in use: a filter
    that hides, one click that only selects, and a second that hands the
    application the whole path.

    **Arranged so the path says which of three things happened.** The folder
    holds a folder, `a.txt` and `b.sfc`, and the filter keeps `.sfc`. Folders
    come first and then names, so the list's second row is `a.txt` without
    the filter and `b.sfc` with it: the path the application is handed is
    the filter's evidence. One click on that row must hand over nothing - the
    window used to choose a file the moment it was clicked - and a second one
    must hand over `/Home/picktest/b.sfc`, whole.

    Two seconds between the lone click and the pair, because a second click
    is anything within a second of the counter, and under emulation the
    counter runs ahead of the guest (`ui.md` 16.8c): too short a pause would
    make the lone click and the pair's first one a double, and the check that
    one click chooses nothing would pass without proving it.
    """
    guest.type(appearance())
    guest.type('fs.send("/Home/picktest", { type = "mkdir" })')
    guest.type('fs.send("/Home/picktest/sub", { type = "mkdir" })')
    guest.type('fs.write("/Home/picktest/a.txt", "a")')
    guest.type('fs.write("/Home/picktest/b.sfc", "b")')

    # No comments inside: fs.write puts it on one line. The marker is joined
    # by Lua so it never appears in the echo of the line that writes it.
    program = (
        "local panel = use('/Kosmos/Libraries/panel.lua') "
        "local w = panel.open{ title = 'Pick', start = '/Home/picktest', "
        "x = 300, y = 200, "
        "filter = function(n) return n:match('%.sfc$') ~= nil end, "
        "on_choose = function(p) print('pick' .. 'ed ' .. p) end } "
        "if w then w:run() end"
    )
    guest.type("fs.write('/Temporary/pick.lua', %r)" % program)
    time.sleep(1.0)

    # A path alone: `wm` starts every comma-separated entry as a program, so
    # `wm pick,/Temporary/pick.lua` would try `/Kosmos/Programs/pick.lua` first and say it
    # could not - which the triangle and resize phases do, harmlessly.
    mark = len(guest.seen)
    guest.type("wm /Temporary/pick.lua")

    placed, deadline = None, time.monotonic() + 40
    while placed is None and time.monotonic() < deadline:
        found = re.search(r"wm: window Pick at (\d+),(\d+) (\d+)x(\d+)",
                          guest.seen[mark:])
        if found:
            placed = tuple(int(v) for v in found.groups())
        time.sleep(0.3)

    if placed is None:
        raise Failure("the Open window never opened:\n"
                      + guest.seen[mark:][-900:])

    # Its content under the kit's header (one window chrome, 7 October).
    wx, wy = placed[0], placed[1] + KIT_HEAD
    time.sleep(2.5)
    width, height, _ = parse_ppm(guest.screendump())

    # panel.lua: the list starts at x 12 + 190 + 6 and at y 34 plus a header
    # a face high and four; its rows are the fixed layout's, from 2 in. The
    # middle of row two.
    row_x, row_y = 208 + 60, 34 + 20 + 2 + LAYOUT_ROW + LAYOUT_ROW // 2

    def click():
        guest.mouse_to(*_to_tablet(wx + row_x, wy + row_y, width, height))
        time.sleep(0.05)
        guest.mouse_button(True)
        time.sleep(0.05)
        guest.mouse_button(False)

    click()
    time.sleep(2.0)
    guest._read_available()
    after_one = "picked " in guest.seen[mark:]

    click()
    time.sleep(0.1)
    click()
    time.sleep(2.0)
    guest._read_available()

    chose = re.search(r"picked (\S+)", guest.seen[mark:])

    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    time.sleep(2.0)

    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        guest._read_available()
        if PROMPT in guest.seen[back:]:
            break
        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back after the "
                      "panel phase.\n" + guest.seen[back:][-600:])

    if after_one:
        raise Failure(
            "one click on a file in the Open window chose it - one click "
            "selects, and a second click or Enter opens:\n"
            + guest.seen[mark:][-600:])

    if not chose:
        raise Failure(
            "a second click on a file in the Open window handed the "
            "application nothing:\n" + guest.seen[mark:][-600:])

    if chose.group(1) == "/Home/picktest/a.txt":
        raise Failure(
            "the Open window's filter did not hide a.txt - the second row was "
            "a.txt, which the filter keeps out: " + chose.group(0))

    if chose.group(1) != "/Home/picktest/b.sfc":
        raise Failure(
            "the Open window handed over the wrong path, wanted "
            "/Home/picktest/b.sfc: " + chose.group(0))

    #
    # **The keyboard where the work is, as the panel opens** (4 October
    # 2026): the Open window again, answered with Down and Return and no
    # click - the list has the keys from the start, and Down from the
    # folder in the first row is `b.sfc`; then the Save window, answered by
    # typing onto the offered name and Return.
    #
    keyed = (
        "local panel = use('/Kosmos/Libraries/panel.lua') "
        "local w = panel.open{ title = 'Keys', start = '/Home/picktest', "
        "x = 300, y = 200, "
        "filter = function(n) return n:match('%.sfc$') ~= nil end, "
        "on_choose = function(p) print('key' .. 'ed ' .. p) end } "
        "if w then w:run() end"
    )
    saved = (
        "local panel = use('/Kosmos/Libraries/panel.lua') "
        "local w = panel.save{ title = 'Keep', start = '/Home/picktest', "
        "name = 'note', x = 300, y = 200, "
        "on_choose = function(p) print('sav' .. 'ed ' .. p) end } "
        "if w then w:run() end"
    )
    guest.type("fs.write('/Temporary/keys.lua', %r)" % keyed)
    guest.type("fs.write('/Temporary/keep.lua', %r)" % saved)

    for script, title, keys, said, wanted in (
            ("/Temporary/keys.lua", "Keys", ["down", "ret"], "keyed ",
             "/Home/picktest/b.sfc"),
            ("/Temporary/keep.lua", "Keep", ["s", "ret"], "saved ",
             "/Home/picktest/notes")):
        mark = len(guest.seen)
        guest.type("wm " + script)
        guest.wait_for_line("wm: window %s at " % title,
                            "the %s window to open" % title, mark)
        time.sleep(1.5)

        for k in keys:
            guest.sendkey(k)
            time.sleep(0.3)

        got = guest.wait_for_line(said, "the %s window to hand over a path by "
                                  "the keyboard alone" % title, mark)

        back = len(guest.seen)
        guest.proc.stdin.write(STOP_DESKTOP)
        guest.proc.stdin.flush()

        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            guest._read_available()
            if PROMPT in guest.seen[back:]:
                break
            time.sleep(0.3)

        if got.strip() != wanted:
            raise Failure(
                "the %s window, answered by the keyboard alone, handed over "
                "%r, wanted %s - the keys did not start where the work is"
                % (title, got, wanted))

    return 5


def check_places(guest):
    """Tracker's shortcut places: made by a drop, opened by a click, and taken
    out by a right-click - the three paths no picture can show running.

    `tools/test_places.lua` proves the rule, and a photograph on x86 proved
    the sidebar draws a place and finds its drive. Neither runs a drop, the
    name box, or a right-click, and that is where a handler goes wrong in a
    way nothing parses: the drop handler first called `focus_on`, declared
    as a local a thousand lines further down, which Lua binds as a global -
    and the first drop would have stopped Tracker. Caught by reading, which
    is exactly the kind of catch a test is for next time.

    **Checked on the files, not the pixels, wherever a file can say it**,
    because the look can change and `/Home/Places` cannot lie. The harness
    is diskless, so `/Home` starts empty every boot and nothing here can
    pass on a place a previous run left behind.

      - dropped and named, it is a place - found afterwards in the Trash with
        `kind = "place"` and the path it points at, which proves the drop
        and the name box wrote it and the right-click moved it rather than
        destroying it;
      - clicking it goes there: the list, which held one folder, is empty;
      - right-clicked, it is no longer in Places.
    """
    NAME = "PlaceProbe"
    ROW = LAYOUT_ROW                    # a tree's row, the fixed layout's

    guest.type(appearance())
    guest.type('fs.send("/Home/placetest", { type = "mkdir" })')
    guest.type('fs.send("/Home/placetest/%s", { type = "mkdir" })' % NAME)
    time.sleep(1.0)

    mark = len(guest.seen)
    guest.type("wm tracker:/Home/placetest")

    placed, deadline = None, time.monotonic() + 60
    while placed is None and time.monotonic() < deadline:
        found = re.search(r"wm: window Tracker at (\d+),(\d+) (\d+)x(\d+)",
                          guest.seen[mark:])
        if found:
            placed = tuple(int(v) for v in found.groups())
        time.sleep(0.3)

    if placed is None:
        raise Failure("Tracker never opened on /Home/placetest:\n"
                      + guest.seen[mark:][-900:])

    wx, wy = placed[0], placed[1]

    #
    # **The sidebar as the drawings order it** (`roadmap.md` 6w): Home and
    # Desktop, the seven places a person keeps - each made by Tracker the
    # first time it is missing, so a home with nothing in it has all seven -
    # and the Trash last. Downloads, the sixth, since 9 October; Wallpapers
    # since 13 October.
    #
    sidebar = guest.wait_for_line("tracker: sidebar ",
                                  "Tracker to say what its sidebar holds",
                                  mark)

    if sidebar != ("Home, Desktop, Documents, Downloads, Photos, Wallpapers, Movies, "
                   "Captures, Music, Trash"):
        raise Failure("Tracker's sidebar is not Home, Desktop, the seven "
                      "places a person keeps and the Trash: %r" % sidebar)

    time.sleep(3.0)
    width, height, _ = parse_ppm(guest.screendump())

    def to(x, y):
        guest.mouse_to(*_to_tablet(wx + x, wy + y, width, height))

    #
    # The one folder is the list's first row; the sidebar is x 0 to 200,
    # its places from under its own head, and Tracker says where a new one
    # lands (below).
    #
    # **`CONTENT_Y` is Tracker's to say**, and it says it: `tracker: content
    # at N`. It was 86 until 23 September, when the menu bar, toolbar and
    # trail became one band, and 41 until the kit's header (0.10.149) - and
    # each time this phase held a number that the window had moved away
    # from.
    #
    said, deadline = None, time.monotonic() + 15

    while said is None and time.monotonic() < deadline:
        guest._read_available()
        said = re.search(r"tracker: content at (\d+)", guest.seen[mark:])
        time.sleep(0.25)

    if not said:
        raise Failure("Tracker did not say where its content starts:\n"
                      + guest.seen[mark:][-900:])

    content_y = int(said.group(1))
    # The list's heading is a row of the fixed layout with a hairline under
    # it (0.10.149), so the first file's middle is a row and a half down.
    first_row_y = content_y + LAYOUT_ROW + 1 + LAYOUT_ROW // 2

    to(260, first_row_y)
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    to(272, first_row_y + 12)
    time.sleep(0.4)
    # The sidebar's empty lower part: below Home, Desktop, the six places
    # a person keeps and the Trash (`roadmap.md` 6w), nine rows of 33 from
    # 48, ending at 345 - where 300 was empty until the places arrived.
    to(100, 450)
    time.sleep(0.6)
    guest.mouse_button(False)
    time.sleep(1.5)

    guest.sendkey("ret")                # the offered name, as it is
    time.sleep(2.0)

    def differing(px, x0, y0, w, h):
        counts = {}

        for y in range(wy + y0, wy + y0 + h):
            for x in range(wx + x0, wx + x0 + w):
                o = (y * width + x) * 3
                c = (px[o], px[o + 1], px[o + 2])
                counts[c] = counts.get(c, 0) + 1

        return w * h - max(counts.values())

    _, _, before = parse_ppm(guest.screendump())
    held = differing(before, 236, first_row_y - 7, 180, 14)

    #
    # **Where the new place went, as Tracker says**: after the built-in
    # three and a hairline since 0.10.150 (`docs/tracker2.html`), where it
    # had been the fourth row of a tree.
    #
    placed_at = None
    deadline = time.monotonic() + 10

    while placed_at is None and time.monotonic() < deadline:
        guest._read_available()
        placed_at = re.search(r"tracker: place (\S+) at (\d+)",
                              guest.seen[mark:])
        time.sleep(0.25)

    if placed_at is None:
        raise Failure("Tracker never said where the new place went:\n"
                      + guest.seen[mark:][-900:])

    place_row_y = int(placed_at.group(2))

    to(60, place_row_y)                 # the new place: click it
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.1)
    guest.mouse_button(False)
    time.sleep(2.0)

    _, _, after = parse_ppm(guest.screendump())
    emptied = differing(after, 236, first_row_y - 7, 180, 14)

    #
    # **And take it out again, through the menu the right click opens**
    # (`roadmap.md` 6za): Open, a separator, Unpin from sidebar - which the
    # click itself used to do at once. Where the menu opened is the window
    # manager's line.
    #
    opened_at = len(guest.seen)
    to(60, place_row_y)
    time.sleep(0.3)
    guest.mouse_button(True, "right")
    time.sleep(0.1)
    guest.mouse_button(False, "right")

    menu = guest.wait_for_line("wm: menu of Tracker at ",
                               "the sidebar's menu to open", opened_at)
    mx, my = (int(v) for v in re.match(r"(\d+),(\d+)", menu).groups())
    time.sleep(1.0)

    guest.mouse_to(*_to_tablet(mx + 20, menu_row_middle(my, 3, separators=1),
                               width, height))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.1)
    guest.mouse_button(False)
    time.sleep(2.0)

    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    time.sleep(2.0)

    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        guest._read_available()
        if PROMPT in guest.seen[back:]:
            break
        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back after the "
                      "places phase.\n" + guest.seen[back:][-600:])

    #
    # **The marker is joined by Lua, so it is not in what was typed.** The
    # serial line echoes the command, and the first version of this matched
    # its own echo - `placecheck " .. tostring(p` - and failed a Tracker it had
    # not heard from. `run_x86.py` prints `"drives" .. ": ids"` for exactly
    # this reason, and this is that.
    #
    asked = len(guest.seen)
    guest.type('local p = fs.getattr("/Home/Places/%s") '
               'local t = fs.getattr("/Home/Desktop/Trash/%s") or {} '
               'print("place" .. "check " .. tostring(p ~= nil) .. " " '
               '.. tostring(t.kind) .. " " .. tostring(t.path))'
               % (NAME, NAME))
    time.sleep(2.0)
    guest._read_available()

    said = re.search(r"placecheck (\S+) (\S+) (\S+)", guest.seen[asked:])

    if not said:
        raise Failure("the places phase could not read /Home/Places back:\n"
                      + guest.seen[asked:][-600:])

    still_there, kind, path = said.groups()

    if kind != "place" and still_there != "true":
        raise Failure(
            "a folder dropped on the sidebar and named did not become a "
            "place - nothing in /Home/Places and nothing in the Trash, so the "
            "drop or the name box never wrote it: " + said.group(0))

    if still_there == "true":
        raise Failure(
            "a right-click on a place did not take it out of Places - "
            "/Home/Places/%s is still there: %s" % (NAME, said.group(0)))

    if kind != "place" or path != "/Home/placetest/" + NAME:
        raise Failure(
            "the place in the Trash is not what was dropped - wanted a place "
            "pointing at /Home/placetest/%s: %s" % (NAME, said.group(0)))

    if not (held > 15 and emptied < 5):
        raise Failure(
            "clicking the place did not open it - the list's first row had "
            "%d pixels of a row before the click and %d after, where an "
            "empty folder leaves none" % (held, emptied))

    #
    # **Pin to sidebar and Info, from the right click** (`roadmap.md` 6za).
    # A Tracker again on the same folder: the folder's own menu pins it -
    # Open, a separator, Pin to sidebar - and it is a place again, given an
    # order; the empty space's menu opens Info on the folder shown, which
    # counts what is in it and says so. In a list, that menu is New folder,
    # Paste, Select all, Refresh and Info on it, with three separators.
    #
    mark = len(guest.seen)
    guest.type("wm tracker:/Home/placetest")
    guest.wait_for_line("tracker: content at ", "Tracker to open again", mark)
    time.sleep(2.0)

    def menu_choose(x, y, row, separators, what):
        at = len(guest.seen)
        to(x, y)
        time.sleep(0.3)
        guest.mouse_button(True, "right")
        time.sleep(0.1)
        guest.mouse_button(False, "right")

        said_ = guest.wait_for_line("wm: menu of Tracker at ", what, at)
        mx_, my_ = (int(v) for v in re.match(r"(\d+),(\d+)", said_).groups())
        time.sleep(1.0)
        guest.mouse_to(*_to_tablet(mx_ + 20,
                                   menu_row_middle(my_, row, separators),
                                   width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)

    menu_choose(260, first_row_y, 3, 1, "the folder's menu to open")
    guest.wait_for_line("tracker: place %s at " % NAME,
                        "Pin to sidebar to make a place", mark)

    menu_choose(400, first_row_y + 4 * LAYOUT_ROW, 8, 3,
                "the empty space's menu to open")
    counted = guest.wait_for_line("info: /Home/placetest, ",
                                  "Info to open and count", mark)

    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        guest._read_available()
        if PROMPT in guest.seen[back:]:
            break
        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back after Pin and "
                      "Info.\n" + guest.seen[back:][-600:])

    asked = len(guest.seen)
    guest.type('local p = fs.getattr("/Home/Places/%s") or {} '
               'print("pin" .. "check " .. tostring(p.kind) .. " " '
               '.. tostring(p.path) .. " " .. tostring(p.order))' % NAME)
    pin = guest.wait_for_line("pincheck ", "the pinned place to be read",
                              asked)

    if pin.split() != ["place", "/Home/placetest/" + NAME, "1"]:
        raise Failure(
            "Pin to sidebar on %s did not make a place pointing at it and "
            "given the first order - /Home/Places/%s reads %r"
            % (NAME, NAME, pin))

    if counted != "0 files in 1 folders, 0 bytes":
        raise Failure(
            "Info on /Home/placetest, which holds one empty folder, did not "
            "count one folder and nothing else: %r" % counted)

    return 6


def check_icon_sizes(guest):
    """**How big the icons are, chosen on the desktop and kept** (`roadmap.md`
    5za, `iconsize.lua`).

    Diego, 22 September 2026: "with the new icon sizes we should also be able
    to select icon size on desktop, tracker icon view and else", and of the
    sizes: "16,32,64 are the correct ones".

    A desktop has no menu bar, so the choice is a right press on the
    background - which is what a right press on a desktop's background has
    meant since there were two buttons. This drives that menu and then asks
    two different things whether it worked, because either alone would pass
    for the wrong reason: the screen, and the settings file.

    **The screen, measured by where the last icon's name ends.** The
    desktop's items stack down the first column, so the bottom of the last
    label is

        2 + (N - 1) * CELL_H + px + 6 + lines * GH,   CELL_H = px + 8 + 2 * GH

    and every term but `px` is the same before and after. Differentiate it:
    **choosing a size `d` points larger moves that row down by exactly
    `N * d`**, whatever the icons look like, however many lines the last name
    takes and whatever the font is. So the phase measures the lowest row of
    ink in that column, counts the items at the prompt afterwards, and holds
    the move to the point.

    That formula is the reason this is measured at the *bottom* rather than
    at an icon. Every icon-shaped test - is this box mostly ink, how wide is
    the picture - depends on what an icon draws inside a transparent square, and
    on a desktop of stacked cells each icon's neighbours are a few pixels
    away. The last row of ink in a column is none of that.

    **Two desktops, and the second one is the point.** The size is chosen in
    the first, which is then quit; the second has to come up already large,
    which is the claim a settings file is for and the one a phase that never
    restarted anything could not make. `/Home/Preferences/tracker` is read between them
    and has to say 64.

    **Put back to Medium in the second**, and the lowest row has to come back
    to where it started - the same claim in the other direction. Medium is
    the default and a default is kept as *nothing*, so the file has to end
    with no size for the desktop at all, and every other phase finds the
    desktop as it expects it.
    """
    checks = 0

    DESK = (0x1c, 0x25, 0x30)          # the dark palette's `desktop`
    strip = STRIP_H
    STEP = 64 - 32                     # Medium to Large, in points

    # The first column is read over the narrowest cell there is, 112 at 16
    # and 32 (`CELL_W` in `tracker.lua`), so the band holds whichever size is
    # in force. A wider cell only puts more of the same icon and name in it.
    COLUMN = 112

    # And the menu is pressed clear of the widest, 144 at 64.
    #
    # How wide a cell is, this does not try to measure. It would have to be
    # read off where an icon's ink begins and ends, and an icon's 64 and 32 need
    # not fill their squares to the same fraction: the middle of the first
    # block moved 14 pixels where the cell moved 16. `iconsize.cell` holds
    # the arithmetic and `tools/test_iconsize.lua` holds it exactly.
    WIDEST = 144

    # The palette these colours were written against and the bitmap faces the
    # arithmetic above assumes - `GH` is 16 because the pinned face is - and
    # at no scale, whatever the phase before this one left behind.
    guest.type(appearance())
    time.sleep(2)

    # Nothing opened at login, so the first column of the desktop is the
    # desktop's own icons and nothing that landed on top of them.
    guest.type('fs.write("/Home/Preferences/startup", { items = {} })')
    time.sleep(2)

    # And no size chosen by an earlier boot: this one starts at the default
    # and says so.
    guest.type('fs.write("/Home/Preferences/tracker", {})')
    time.sleep(1)

    def lowest_ink(w, h, px, above=None):
        """The last row holding anything but desktop, in the first column -
        or in the part of it above row `above`."""
        for yy in range((above or h) - 1, strip, -1):
            for xx in range(2, min(COLUMN - 2, w)):
                o = (yy * w + xx) * 3

                if tuple(px[o:o + 3]) != DESK:
                    return yy

        return None

    def cell_top(n, icon):
        """Where the first column's cell `n` (from 0) begins, at `icon`
        points: `iconsize.cell`'s height, two lines of the face under the
        picture and its air."""
        return strip + 2 + n * (icon + 8 + 2 * GLYPH_H)

    def column_at(want, what, above):
        """Wait for the ink above row `above` in the first column to end at
        `want`."""
        def look(w, h, px):
            low = lowest_ink(w, h, px, above)

            return (w, h, px) if low is not None and abs(low - want) <= 2 \
                else None

        return look, what

    def start_desktop():
        guest.type("wm desktop,deskbar")

        #
        # Most of the screen its own colour *and* a short first column.
        #
        # Both, because either alone passes on the picture that is already
        # there. The phases above leave the screen black with three coloured
        # stripes down it, and a black column reads as a column of icons that
        # reaches the bottom of the screen - which is how the first version of
        # this measured the boot picture and called it a desktop.
        #
        def drawn(w, h, px):
            seen = 0

            for yy in range(strip + 4, h - 4, 16):
                for xx in range(4, w - 4, 16):
                    o = (yy * w + xx) * 3

                    if tuple(px[o:o + 3]) == DESK:
                        seen += 1

            if seen <= (w // 16) * (h // 16) // 3:
                return None

            low = lowest_ink(w, h, px)

            # Short is above the bottom of the screen, where the black
            # column ends: since 1 December the desktop carries seven
            # launchers, and at 64 points they reach about 730.
            return (w, h, px) if low and strip + 40 < low < h - 100 \
                else None

        return settle(
            guest, drawn,
            "the desktop never drew its first column of icons. "
            "`wm desktop,deskbar` starts Tracker in backdrop mode, and if it "
            "died instead the lines above say why.")

    #
    # The first desktop: at the default, and made large.
    #
    width, height, px = start_desktop()
    px_default = px
    before = lowest_ink(width, height, px)
    checks += 1


    #
    # Somewhere bare to press, with room for the menu under it and clear of
    # the right edge so the window manager does not pull the menu back on.
    #
    # Searched for rather than named, which the desktop phase learned the
    # hard way: a fixed point is a bet on what else is on the screen, and it
    # was what made that phase fail twice for a reason that had nothing to do
    # with what it was testing.
    #
    #
    # **The desktop's menu since the right click offers what applies**
    # (`roadmap.md` 6za): New folder, Paste, a separator, Select all, a
    # separator, the three sizes, a separator, Refresh, a separator, Info on
    # Desktop. The sizes are rows 6, 7 and 8, two separators above them; it
    # was the three sizes alone.
    #
    SMALL, MEDIUM, LARGE = 6, 7, 8
    SEPARATORS = (3, 5)                 # the ones above the sizes
    MENU_W = 220
    MENU_H = 2 + 8 * MENU_ROW + 4 * MENU_SEP + 2

    def row_middle(row):
        return menu_row_middle(at_y, row,
                               sum(1 for sep in SEPARATORS if sep < row))

    def bare(x0, y0):
        # The menu's room, and the strip above the pointer the check below
        # wants still empty when the menu is up.
        for yy in list(range(y0 - 22, y0, 2)) + list(range(y0, y0 + MENU_H, 4)):
            for xx in range(x0, x0 + MENU_W, 4):
                o = (yy * width + xx) * 3

                if tuple(px[o:o + 3]) != DESK:
                    return False

        return True

    spot = next(((x, y)
                 for y in range(strip + 30, height - MENU_H - 8, 24)
                 for x in range(WIDEST + 8, width - MENU_W - 8, 48)
                 if bare(x, y)), None)

    if spot is None:
        raise Failure("there was no bare piece of desktop to press on, on a "
                      f"screen of {width}x{height}. Something is covering it, "
                      "and a right press has to land on the background for "
                      "the icon sizes to come up.")

    at_x, at_y = spot

    def press(button, x, y):
        guest.mouse_to(*_to_tablet(x, y, width, height))
        time.sleep(0.4)
        guest.mouse_button(True, button)
        time.sleep(0.3)
        guest.mouse_button(False, button)
        time.sleep(0.6)

    def choose(row):
        """Right-press the bare desktop, then release on a row of the menu.

        A menu window opens at the press, with two pixels of edge above its
        first row and `MENU_ROW` for each - `menu_metrics` in `ui.lua`.

        **The row is pressed once the menu is on the screen, not a second
        after the right press.** The menu is a window Tracker opens when the
        press reaches it, and under the whole gate that took longer than the
        pauses in `press`: the left press landed on the bare desktop, chose
        nothing, and twenty seconds later the check said the icons had not
        grown - the Large icons failure `roadmap.md` 6q carried as a flake,
        twice in three gates on 27 September. Waiting for the thing is the
        rule the gate is written to (`CLAUDE.md`).
        """
        press("right", at_x, at_y)
        settle(guest, menu_over,
               "a right press on the bare desktop opened no menu to choose "
               f"row {row} from")
        press("left", at_x + 24, row_middle(row))

    #
    # The menu itself first: a press on the background has to put something
    # over the desktop where there was nothing. Without this, a phase whose
    # menu never opened would fail several steps later saying the icons did
    # not change size - which is true and is not the reason.
    #
    guest.mouse_to(*_to_tablet(at_x, at_y, width, height))
    time.sleep(0.4)
    guest.mouse_button(True, "right")
    time.sleep(0.3)
    guest.mouse_button(False, "right")

    def counted(pixels, w, y0, y1):
        ink = 0

        for yy in range(y0, y1):
            for xx in range(at_x + 4, at_x + 60):
                o = (yy * w + xx) * 3

                if tuple(pixels[o:o + 3]) != DESK:
                    ink += 1

        return ink

    #
    # **Under the pointer, and not above it.** Both halves, because a menu
    # is placed on the *screen* from the window's origin and the desktop's
    # origin is the one thing on this machine that is not where the window
    # is: `fit_backdrop` moves it below the strip, and until 22 September it
    # said so with a `resize` and no `moved`. The menu came up 32 pixels
    # high, over the Deskbar, and a check that only counted ink below the
    # pointer saw the same menu and passed.
    #
    def menu_over(w, h, pixels):
        if counted(pixels, w, at_y + 4, at_y + 3 * MENU_ROW) <= 200:
            return None

        return (w, h, pixels) if counted(pixels, w, at_y - 20, at_y - 4) == 0 \
            else None

    settle(guest, menu_over,
           "a right press on the bare desktop opened no menu under the "
           f"pointer at {at_x},{at_y}. The desktop has no menu bar, so "
           "`rows:on_context` in `tracker.lua` is the only way to the icon "
           "sizes - and a menu that is there but above the pointer is a "
           "window that does not know where it is: see `fit_backdrop` in "
           "`wm.lua`, which has to post `moved` as well as `resize`.")
    checks += 1

    #
    # **Which row is marked, which is which size is in force.**
    #
    # The mark is a tick at the right of its row (`hig.md` 4.3; a diamond on
    # the left until 4 December 2026): a 15-pixel line icon ending
    # `MENU_PAD + 4` in from the menu's right edge, which is read from the
    # line `ui.lua` prints as the menu opens. What is around it is the menu's
    # own background, and that is what "ink" means here: the menu is not the
    # desktop's colour, so the test the rest of this phase uses would count
    # every pixel of it.
    #
    def menu_placed():
        found = re.findall(r"ui: menu placed (\d+) wide at (-?\d+),(-?\d+)",
                           guest.seen)
        return tuple(int(v) for v in found[-1]) if found else None

    def marked_rows(w, pixels, ox, oy, rows, skip=()):
        # Where the menu really is, as it said when it opened: the window
        # manager may have moved it to keep it on the screen.
        placed = menu_placed()
        mw = 200

        if placed:
            mw, ox, oy = placed

        #
        # `skip` names the menu's separators. A groove is drawn from
        # `MENU_PAD` to the far side, which crosses the mark's column - so a
        # separator reads as a marked row, and saying which rows are
        # separators is clearer here than teaching this to tell a diamond
        # from a line eight pixels wide.
        #
        # The ground beside the first row's tick, past it towards the edge,
        # where no row draws anything: the text starts at the left now.
        o = ((oy + 2 + MENU_ROW // 2) * w + ox + mw - 4) * 3
        background = tuple(pixels[o:o + 3])
        out = []

        for row in range(1, rows + 1):
            if row in skip:
                continue

            # A separator above this row is a third of one (`MENU_SEP`).
            above = sum(1 for sep in skip if sep < row)
            top = oy + 2 + (row - 1 - above) * MENU_ROW + above * MENU_SEP
            ink = 0

            for yy in range(top + 9, top + 23):
                for xx in range(ox + mw - 27, ox + mw - 5):
                    at = (yy * w + xx) * 3

                    if tuple(pixels[at:at + 3]) != background:
                        ink += 1

            # A tick is more ink than a submenu's arrow, which is nine pixels
            # in the same column (`paint_menu`).
            if ink > 14:
                out.append(row)

        return out

    def only_marked(row):
        def look(w, h, pixels):
            return (w, h, pixels) \
                if marked_rows(w, pixels, at_x, at_y, LARGE, SEPARATORS) \
                == [row] else None

        return look

    _, _, px = settle(
        guest, only_marked(MEDIUM),
        "the desktop's menu should mark Medium icons, the second of its three "
        "sizes, as the size in force - and marks "
        + str(marked_rows(width, px, at_x, at_y, LARGE, SEPARATORS) or "none")
        + ". A menu of choices that "
        "does not say which one you are looking at is a menu you have to "
        "guess at: `mark` in `ui.lua`.")
    checks += 1

    # And away again without choosing: a press outside a menu closes it.
    press("left", min(at_x + 400, width - 40), at_y + 200)

    choose(LARGE)

    def grew(w, h, pixels):
        low = lowest_ink(w, h, pixels)

        return (w, h, pixels) if low is not None and low > before + 8 else None

    _, _, px = settle(
        guest, grew,
        "Large icons was chosen from the desktop's menu and the first column "
        f"did not get taller - its last row of ink is still about {before}.")

    #
    # **And then still**: the first picture in which the column had grown
    # can be one the desktop was still drawing - the name before the last
    # read at row 220 where the finished one has it at 241, once in a gate,
    # after the harness stopped pausing after each event (`testing.md`
    # 18.219). So the one measured is the first that is the same twice.
    #
    #
    # **And still for a second and a half, not for two pictures.** The same
    # picture twice was the first rule, and on 27 September it caught the
    # desktop between two stages of drawing the larger icons - the name at
    # 220 again, in a gate: pictures come every third of a second, and a
    # desktop under the gate's load can pause that long mid-change. What
    # nothing is still drawing looks like is the same picture for a while.
    #
    last = [px, time.monotonic()]

    def still(w, h, pixels):
        if pixels != last[0]:
            last[0], last[1] = pixels, time.monotonic()
            return None

        return (w, h, pixels) if time.monotonic() - last[1] >= 1.5 else None

    _, _, px = settle(
        guest, still,
        "Large icons was chosen and the desktop never stopped changing.")

    px_large = px
    checks += 1


    stop_desktop(guest)

    #
    # What it was measuring, and what was written down.
    #
    #
    # Waited for by a marker on the *next* line, not by the one being read.
    # `wait_for` returns the moment its text appears, and the rest of that
    # line may still be on its way - which is how this read "ICON-KEPT" with
    # nothing after it once and said the size had not been written down.
    #
    guest.type('local t = fs.read("/Home/Preferences/tracker") or {} '
               'print("ICON" .. "-KEPT", #(fs.list("/Home/Desktop") or {}), '
               't.desktop_icon_px, t.window_icon_px) print("ICON" .. "-READ-1")')
    guest.wait_for("ICON-READ-1", "the desktop's listing and the size it kept")

    said = [ln for ln in guest.seen.splitlines() if "ICON-KEPT" in ln][-1]
    fields = said.split()

    try:
        items = int(fields[1])
    except (IndexError, ValueError):
        raise Failure("could not count what is on the desktop:\n" + said)

    if items < 2:
        raise Failure(f"the desktop holds {items} things, and this phase needs "
                      "at least two to measure a grid. Tracker puts the Trash, "
                      "Drive and the cheat sheet there when they are missing.\n"
                      + said)

    #
    # **The cell before the last, not the last.** A wider cell fits more of
    # a name on a line, so a last name that took two lines at 32 takes one
    # at 64 - and on 24 September, when a name began to be measured in
    # pixels and the cell widened to 112 (`roadmap.md` 6f), the desktop's
    # cheat sheet did exactly that, and the column's last ink moved a line
    # less than its cells did. The cell before it is the Drive or the Trash,
    # a name one line long at every size, so its ink moves by the cells
    # above it and the picture: `(items - 1) x d`.
    #
    # **And since 29 November the first cell alone**: The Kosmos Book's
    # launcher joined the desktop, a name of two lines at 32 points and one
    # at 64, and the cell before the last stopped being one line at every
    # size. The first is Drive - capitals sort first - and its ink moves by
    # its own cell: `1 x d`.
    before = lowest_ink(width, height, px_default, cell_top(1, 32))
    large = lowest_ink(width, height, px_large, cell_top(1, 64))
    want = before + STEP if before is not None else None

    if before is None or large is None or abs(large - want) > 2:
        raise Failure(
            f"the desktop's {items} icons were made large and the first "
            f"name in the first column moved to row {large}, where it "
            f"should be {want}. It was at {before} at 32 points, and a size "
            f"`d` larger moves it down by exactly its own cell - {STEP} "
            "here - because every cell in the column grows by `d`. See "
            "`iconsize.cell`.")

    checks += 1

    if fields[2:3] != ["64"]:
        raise Failure("the desktop's icon size was chosen and /Home/Preferences/tracker "
                      "does not say 64, so it would not survive a restart. "
                      "`iconsize.lua` writes the key the place names:\n" + said)

    checks += 1

    #
    # The second desktop, which has to come up large without being told.
    #
    start_desktop()

    look, _ = column_at(want, "large again", cell_top(1, 64))
    settle(guest, look,
           "the desktop was started again after Large icons was chosen and "
           f"came up with its first column ending at some other row than "
           f"{want}. A size is kept per place in /Home/Preferences/tracker and read when "
           "the place opens.")
    checks += 1

    #
    # And the mark has moved to Large, which is the other half of a menu
    # whose items are worked out when it opens: this menu belongs to a
    # desktop that started *after* the choice was made, so a list built when
    # the window was made would say the same thing either way, and a mark
    # that never moved would be a mark that means nothing.
    #
    guest.mouse_to(*_to_tablet(at_x, at_y, width, height))
    time.sleep(0.4)
    guest.mouse_button(True, "right")
    time.sleep(0.3)
    guest.mouse_button(False, "right")

    settle(guest, only_marked(LARGE),
           "Large icons is in force and the desktop's menu does not mark its "
           "third row. `ui.menu_items` works a menu's items out when it "
           "opens, so that a mark says what is true now.")
    checks += 1

    press("left", at_x + 24, row_middle(MEDIUM))

    look, _ = column_at(before, "back where it was", cell_top(1, 32))
    settle(guest, look,
           "the icons were put back to Medium and the first column's name "
           f"before the last did not come back to {before}.")
    checks += 1

    stop_desktop(guest)

    guest.type('local t = fs.read("/Home/Preferences/tracker") or {} '
               'print("ICON" .. "-DEFAULT", t.desktop_icon_px == nil) '
               'print("ICON" .. "-READ-2")')
    guest.wait_for("ICON-READ-2", "what Tracker kept for the default size")

    line = [ln for ln in guest.seen.splitlines() if "ICON-DEFAULT" in ln][-1]

    if "true" not in line:
        raise Failure("Medium was chosen again and /Home/Preferences/tracker still holds "
                      "a size for the desktop. The default is kept as nothing, "
                      "so a place that never chose follows a default that "
                      "changes rather than freezing one.\n" + line)

    checks += 1

    #
    # **And a Tracker window's View menu**, which is the other place that
    # draws a grid of icons and the only one with a menu bar.
    #
    # A window opens as a list, so View marks its second row and offers no
    # sizes at all - a choice that would change nothing is worse than no
    # choice. Chosen as icons, the same menu has to come up marking its
    # first row *and* the three sizes below, with Medium marked among them.
    #
    # That is what `ui.menu_items` is for: a menu bar's items may be a
    # function, worked out when the menu opens. Built once with the window,
    # every row of this would say how things were when Tracker started.
    #
    mark = len(guest.seen)
    guest.type("wm tracker")

    pattern = re.compile(r"wm: window Tracker at (\d+),(\d+) (\d+)x(\d+)")
    deadline = time.monotonic() + 30
    where = None

    while time.monotonic() < deadline:
        guest._read_available()
        found = pattern.search(guest.seen, mark)

        if found:
            where = tuple(int(v) for v in found.groups())
            break

        time.sleep(0.25)

    if where is None:
        raise Failure("`wm tracker` never opened a window:\n"
                      + guest.seen[mark:][-1500:])

    #
    # **The View button in the header**, which is where it went when Tracker
    # lost its menu bar (`roadmap.md` 5zg, 23 September): back, forward and
    # the place on the left, and search, a new folder, View and the dots on
    # the right - icons since 0.10.149, in the kit's 46-pixel header.
    #
    # Where View is, Tracker says (`tracker: ... view at x,y`, its middle in
    # the window), and its menu opens under the header at the button's left.
    # This phase held the header's numbers written out until the header
    # moved twice in two days.
    #
    said = None
    deadline = time.monotonic() + 15

    while said is None and time.monotonic() < deadline:
        guest._read_available()
        said = re.search(r"tracker: content at \d+, view at (\d+),(\d+)",
                         guest.seen[mark:])
        time.sleep(0.25)

    if said is None:
        raise Failure("Tracker did not say where its View button is:\n"
                      + guest.seen[mark:][-1500:])

    win_x, win_y = where[0], where[1]
    view_x = win_x + int(said.group(1))
    view_y = win_y + int(said.group(2))
    menu_x, menu_y = view_x - 13, win_y + 46

    def view_menu(rows, want, skip):
        guest.mouse_to(*_to_tablet(view_x, view_y, width, height))
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.3)
        guest.mouse_button(False)

        def look(w, h, pixels):
            return (w, h, pixels) \
                if marked_rows(w, pixels, menu_x, menu_y, rows, skip) == want \
                else None

        return look

    #
    # The layout is marked; the sort sits in the Sort By submenu (ui.md
    # §16.33). A window opens as a list, so row 2, and no sizes below it.
    #
    settle(guest, view_menu(4, [2], (3,)),
           "a Tracker window opens as a list, and its View menu should mark "
           "List - the second of its four rows - with no icon sizes under it, since a list has no icons and a "
           "choice that changes nothing is worse than no choice. See "
           "`view_menu` in `tracker.lua`.")
    checks += 1

    # "Icons", the first row.
    guest.mouse_to(*_to_tablet(menu_x + 24, menu_y + 2 + MENU_ROW // 2,
                               width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_button(False)
    time.sleep(0.8)

    settle(guest, view_menu(8, [1, 7], (3, 5)),
           "a Tracker window was put into icon view, and its View menu should "
           "now mark that row and offer the three sizes below it with Medium "
           "marked - eight rows, with the first and seventh marked. "
           "`ui.menu_items` works a menu's items out when it opens, so a menu "
           "says what is true now rather than what was true when the window "
           "was made.")
    checks += 1

    stop_desktop(guest)

    return checks


def check_desktop(guest):
    """The desktop: below the strip, holding what it always holds, and an
    icon that stays where it is dragged.

    Each of these could look right and be wrong, so each is asked of the
    thing that decides it rather than read off the picture alone.

    **Below the strip.** `wm desktop,deskbar` starts both, in whichever
    order they arrive, and the window manager has to say the backdrop is at
    the strip's height - either when it opens, or when it is moved there
    because the strip came second. A desktop at 0,0 draws its first row of
    icons under the bar, which is the bug this exists for.

    The strip is the Deskbar itself now. It used to be `topbar`, a second
    bar with five hard-coded shortcuts; the Deskbar is that strip, so there
    is one piece of chrome across the top rather than two.

    **Dragged, it stays.** Drive is pressed where an empty desktop puts it,
    in the cell under the Trash's, and let go on bare desktop further down.
    The icon has to be drawn there, and the place has to be written to the
    file as `desktop_x` and `desktop_y` - read back at the prompt, which is
    the claim that survives a restart.

    **Thrown away.** Then Drive is dragged onto the Trash, which is how
    anything is thrown away from a desktop with no menu bar: the backdrop is
    never raised and the window manager gives keys to the top window, so a
    Delete key would never arrive. The Trash's picture has to change, and
    Drive has to be inside it afterwards with its place still on it.

    **What it always has.** The same listing says the Trash and the cheat
    sheet are in `/Home/Desktop`, and Drive's attributes say it is a
    launcher for Tracker at `/`.
    """
    checks = 0
    mark = len(guest.seen)

    #
    # Nothing opened at login, so what is on the screen is the desktop.
    #
    # This used to start `topbar`, which opened nothing of its own. The
    # Deskbar is the strip now, and the Deskbar starts what `startup.lua`
    # lists - four applications, which cover enough of a 1920x1080 screen
    # that "most of what I sample is desktop colour" stops being true.
    #
    # An empty list rather than a smaller sampling threshold: the phase is
    # about the desktop being *drawn below the strip*, and a threshold tuned
    # around four windows would pass on a desktop that was not there at all
    # the moment somebody changed what opens at login. `startup.lua` treats
    # an absent file and an empty list as different things on purpose, and
    # this is the empty one.
    #
    guest.type('fs.write("/Home/Preferences/startup", { items = {} })')
    time.sleep(2)

    guest.type("wm desktop,deskbar")

    def said_any(texts, seconds=40):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()

            if any(t in guest.seen[mark:] for t in texts):
                return True

            time.sleep(0.3)

        return False

    # The Deskbar's own height, fixed (`STRIP_H`).
    strip = STRIP_H
    below = (f"wm: window Tracker at 0,{strip} ",
             f"wm: the desktop is below the strip, at 0,{strip} ")

    if not said_any(["wm: window Deskbar at 0,0 "]):
        raise Failure("`wm desktop,deskbar` never opened the strip.\n"
                      + guest.seen[mark:][-1200:])

    if not said_any(below):
        placed = [line for line in guest.seen[mark:].splitlines()
                  if "wm: window Tracker" in line or "below the strip" in line]
        raise Failure(
            f"the desktop is not below the {strip}-pixel strip. The window "
            "manager places the backdrop at the height the strip claimed, or "
            "moves it there when the strip opens second - and said:\n"
            + "\n".join(placed))

    checks += 1

    # The pointer, while the desktop is up: drawn by the display under
    # virtio-gpu, composited on ramfb (4h b).
    checks += cursor_held(guest, mark)

    DESK = (0x1c, 0x25, 0x30)          # the dark palette's `desktop`
    CELL_W, CELL_H = 112, 56 + GLYPH_H  # tracker.lua's cell

    #
    # And on the screen, before anything is looked for on it.
    #
    # Everything below tests pixels *against* the desktop's colour, so a
    # screen with no desktop on it passes those tests for the wrong reason
    # and fails several steps later saying something unrelated - which is
    # what a negative control did say, about a sabotage that had nothing to
    # do with it.
    #
    def desktop_drawn(w, h, px):
        seen = 0

        for yy in range(strip + 4, h - 4, 16):
            for xx in range(4, w - 4, 16):
                o = (yy * w + xx) * 3

                if tuple(px[o:o + 3]) == DESK:
                    seen += 1

        return (w, h, px) if seen > (w // 16) * (h // 16) // 3 else None

    settle(guest, desktop_drawn,
           "the desktop never drew. `wm desktop,deskbar` starts Tracker in "
           "backdrop mode through the window manager, and if Tracker died "
           "instead the lines above say why.")

    #
    # And what the compositor paints *under* the desktop is still painted.
    #
    # The wallpaper, the flat colour and the version stamp in the
    # bottom-right corner are one layer, drawn only where no window covers.
    # A desktop window that counted as opaque took the whole screen out of
    # that, so a wallpaper was never drawn at all - and the stamp is the part
    # of that layer a harness can check without a picture on the disk. It has
    # to be legible through the desktop.
    #
    def stamp_shows(w, h, px):
        ink = 0

        for yy in range(h - 26, h - 4):
            for xx in range(w - 600, w - 10):
                o = (yy * w + xx) * 3

                if tuple(px[o:o + 3]) != DESK:
                    ink += 1

        return (w, h, px) if ink > 60 else None

    settle(guest, stamp_shows,
           "the window manager's stamp in the bottom-right corner is not "
           "visible through the desktop, so neither would a wallpaper be. "
           "The desktop is transparent between its icons and must not "
           "occlude the layer under it - see `compose_rect`.")
    checks += 1

    #
    # **And the bottom of the screen is the compositor's**, which is a
    # different claim from anything above it: every check so far looks at the
    # top-left, where the icons are, and would pass on a machine painting
    # three quarters of its display.
    #
    # That is what a 3440x1440 screen did on the ThinkCentre M700. A
    # process's window for the framebuffer was sixteen megabytes - a gap
    # between two addresses that nothing checked - and 3440x1440 is 18.9, so
    # the mapping ran into the window above it and the compositor's first
    # surface was mapped over the bottom of the screen. The desktop drew its
    # top and the kernel's console showed through the rest.
    #
    # Mostly, rather than every pixel: the version stamp is down there and is
    # meant to be.
    #
    def bottom_is_desktop(w, h, px):
        seen, looked = 0, 0

        for yy in range(h - 48, h - 2):
            for xx in range(4, w - 4, 8):
                o = (yy * w + xx) * 3
                looked += 1

                if tuple(px[o:o + 3]) == DESK:
                    seen += 1

        return (w, h, px) if looked > 0 and seen > looked * 3 // 4 else None

    settle(guest, bottom_is_desktop,
           "the last rows of the screen are not the desktop's colour, so the "
           "compositor is painting some of the display and not all of it. "
           "The framebuffer is mapped into the process holding the screen at "
           "`USER_SCREEN_VA` and bounded by `USER_SCREEN_MAX`; a display "
           "larger than that window used to be mapped past it, into the "
           "addresses the next surface is given.")
    checks += 1

    def drawn(x, y):
        """An icon's 32 pixels at x, y are not all desktop."""
        def look(w, h, px):
            n = 0

            for yy in range(y, y + 32, 2):
                for xx in range(x, x + 32, 2):
                    o = (yy * w + xx) * 3

                    if tuple(px[o:o + 3]) != DESK:
                        n += 1

            return (w, h, px) if n > 40 else None

        return look

    # Directories first, then by name: the Trash takes the first cell, and
    # Drive - which sorts before every other launcher - the one under it.
    left = 2 + (CELL_W - 4 - 32) // 2
    trash_y = strip + 2 + 2
    cell_y = 2 + CELL_H
    width, height, px = settle(
        guest, drawn(left, strip + cell_y + 2),
        "Drive never appeared in the second cell under the strip. Either the "
        "desktop did not put the Trash and Drive in /Home/Desktop, or it is "
        "not drawing from the desktop's own top-left corner.")

    def bare(x0, y0, size=96):
        for yy in range(y0, y0 + size, 8):
            for xx in range(x0, x0 + size, 8):
                o = (yy * width + xx) * 3

                if tuple(px[o:o + 3]) != DESK:
                    return False

        return True

    #
    # Somewhere to let go: any 96-pixel square of bare desktop, looked for
    # from the bottom upward. The application the Deskbar phase started is
    # placed by the window manager and lands somewhere different from run to
    # run, and a search over one band of the screen made *that* the reason
    # this phase failed - twice, in a negative control that was supposed to
    # be failing about something else entirely.
    #
    spot = next(((x, y) for y in range(height - 140, strip + CELL_H, -32)
                 for x in range(2, width - 120, 32) if bare(x, y)), None)

    if spot is None:
        raise Failure("there was no bare 96-pixel square of desktop to let an "
                      f"icon go on, on a screen of {width}x{height}.")

    press_x, press_y = left + 16, strip + cell_y + 2 + 16
    drop_x, drop_y = spot[0] + 48, spot[1] + 48
    trash_was = _strip(px, width, 2, trash_y, CELL_W - 4, 40)

    guest.mouse_to(*_to_tablet(press_x, press_y, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_to(*_to_tablet(press_x + 12, press_y + 12, width, height))
    time.sleep(0.4)
    guest.mouse_to(*_to_tablet(drop_x, drop_y, width, height))
    time.sleep(0.6)
    guest.mouse_button(False)

    # Where the cell moved to, in the desktop's own coordinates and on the
    # screen: by exactly how far the pointer went.
    want_x = 2 + (drop_x - press_x)
    want_y = cell_y + (drop_y - press_y)

    settle(guest, drawn(want_x + (CELL_W - 4 - 32) // 2, strip + want_y + 2),
           f"Drive was let go at {drop_x},{drop_y} and is not drawn there. "
           "A drop from the desktop onto the desktop moves the icon.")
    checks += 1

    #
    # And onto the Trash, which is how a thing is thrown away from here.
    #
    guest.mouse_to(*_to_tablet(want_x + (CELL_W - 4 - 32) // 2 + 16,
                               strip + want_y + 18, width, height))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    guest.mouse_to(*_to_tablet(want_x + 40, strip + want_y + 34,
                               width, height))
    time.sleep(0.4)
    guest.mouse_to(*_to_tablet(left + 16, trash_y + 16, width, height))
    time.sleep(0.6)
    guest.mouse_button(False)

    def trash_changed(w, h, pixels):
        now = _strip(pixels, w, 2, trash_y, CELL_W - 4, 40)

        return (w, h, pixels) if now != trash_was else None

    settle(guest, trash_changed,
           "the Trash's picture did not change when Drive was dragged onto "
           "it. `files.icon` draws trash-full while anything is in it.")
    checks += 1

    back = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[back:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back from the desktop.")

    guest.type('local a = fs.getattr("/Home/Desktop/Trash/Drive") or {} '
               'print("DESK" .. "-AT", a.desktop_x, a.desktop_y, a.kind, '
               'a.program, a.args) '
               'print("DESK" .. "-HAS", table.concat(fs.list("/Home/Desktop") '
               'or {}, ",")) '
               'print("DESK" .. "-TRASH", '
               'table.concat(fs.list("/Home/Desktop/Trash") or {}, ",")) '
               'print("DESK" .. "-READ")')

    # Waited for by a marker on the *next* line, as `ICON-READ-1` is: on 24
    # September this waited for `DESK-TRASH` itself, read the line before the
    # rest of it had come, and said Drive was not in a Trash the guest had
    # just listed it in.
    guest.wait_for("DESK-READ", "the desktop and Trash listings")

    at = [line for line in guest.seen.splitlines() if "DESK-AT" in line][-1]
    has = [line for line in guest.seen.splitlines() if "DESK-HAS" in line][-1]
    trash = [line for line in guest.seen.splitlines()
             if "DESK-TRASH" in line][-1]
    fields = at.split()

    if "Drive" not in trash:
        raise Failure("Drive was dragged onto the Trash and is not in it.\n"
                      + trash + "\n" + has)

    checks += 1

    try:
        got_x, got_y = int(float(fields[1])), int(float(fields[2]))
    except (IndexError, ValueError):
        raise Failure("Drive was dragged and nothing wrote where it went: "
                      "`desktop_x` and `desktop_y` should be attributes of "
                      f"the file.\n{at}")

    if abs(got_x - want_x) > 3 or abs(got_y - want_y) > 3:
        raise Failure(f"Drive's place was written as {got_x},{got_y} and it "
                      f"was dropped at {want_x},{want_y}.\n{at}")

    checks += 1

    #
    # The whole path, not the short name.
    #
    # `handlers.launch` accepts either and completes a bare `tracker` to
    # `/Kosmos/Apps/tracker.lua`, which is right for somebody typing. What a *file*
    # records should say what it runs without the reader knowing that rule,
    # so everything that writes a launcher writes the path - and this check
    # is where that decision is held to.
    #
    if fields[3:6] != ["launcher", "/Kosmos/Apps/tracker.lua", "/"]:
        raise Failure("Drive should be a launcher for Tracker at /: "
                      "kind=launcher, program=/Kosmos/Apps/tracker.lua, args=/. A "
                      "launcher records the whole path rather than a short "
                      "name the window manager would complete.\n" + at)

    if "Trash" not in has or "Welcome" not in has or "cheatsheet.html" in has:
        raise Failure("the desktop folder should always hold the Trash and "
                      "Welcome, and no longer the cheat sheet, and holds:\n" + has)

    checks += 1

    return checks


def check_clicks(guest):
    """The widgets, driven with the pointer.

    The gallery opens at a known place, so its controls are at known places.
    This clicks a button, then a list row, and checks each by what changed on
    screen rather than by anything the program said.

    The third check is the one worth having. A button fires on the *release*
    and only if the pointer is still on it, so pressing one and sliding away
    before letting go does nothing - which every graphical system since the
    Macintosh has allowed and which a button that fires on the press takes
    away. It is also the reason the window manager forwards movement while a
    button is held, and the only part of this that a naive implementation
    gets wrong while looking perfectly correct.
    """
    mark = len(guest.seen)
    guest.type("wm gallery")
    started(guest)
    laid = gallery_layout(guest, mark)

    width, height, px = parse_ppm(guest.screendump())

    #
    # The window is opened at x=60, y=90 by gallery.lua, which says where
    # its controls are. What a control did is said beside the header's
    # title, so that is the strip that changes: from where the subject's
    # words start to where the dots are.
    #
    wx, wy = 60, 90
    gw, gh = laid["size"]
    lx, ly, lw, lh = laid["list"]
    press, verb = laid["press"], laid["verb"]
    # The line at the foot, since the UI review (1 December 2026): what a
    # control did was said beside the header's title until then.
    sx_, sy_, sw_, sh_ = laid["status"]
    status = (wx + sx_, wy + sy_, sw_, max(sh_, 20))
    park = (wx + gw - 40, wy + gh - 12)  # the page's foot, with nothing on it

    def click(x, y, release_at=None):
        guest.mouse_to(*_to_tablet(x, y, width, height))
        time.sleep(0.35)
        guest.mouse_button(True)
        time.sleep(0.35)

        if release_at is not None:
            guest.mouse_to(*_to_tablet(release_at[0], release_at[1],
                                       width, height))
            time.sleep(0.35)

        guest.mouse_button(False)
        time.sleep(0.6)

    def screen_now():
        guest.mouse_to(*_to_tablet(park[0], park[1], width, height))
        time.sleep(0.6)
        return parse_ppm(guest.screendump())[2]

    before = _strip(screen_now(), width, *status)

    # 1. The second button, which sets a different message.
    click(wx + verb[0], wy + verb[1])

    settle(guest,
           lambda w, h, px: True if _strip(px, w, *status) != before else None,
           "clicking a button changed nothing on screen. Either the window "
           "manager is not forwarding the press, or the kit is not routing "
           "it to the view under it.")

    # 2. A list row, checked by where the selection bar lands.
    _, _, px = parse_ppm(guest.screendump())
    box = (wx + lx, wy + ly, lw, lh)
    bar_before = chosen_row(width, px, box)

    click(wx + lx + 60, wy + ly + 2 + 2 * LAYOUT_ROW + LAYOUT_ROW // 2)

    settle(guest,
           lambda w, h, px: (lambda at: at if at is not None
                             and at[1] > bar_before[1] else None)(
                                 chosen_row(w, px, box)),
           f"clicking the third row of the list did not move the selection "
           f"from {bar_before}.")

    # 3. Pressed, slid off, released: nothing may happen.
    settled = _strip(screen_now(), width, *status)

    click(wx + press[0], wy + press[1],
          release_at=(wx + lx + 60, wy + press[1]))
    escaped = _strip(screen_now(), width, *status)

    if escaped != settled:
        raise Failure(
            "a button fired after the pointer was dragged off it before the "
            "release. It must fire on the release and only while the pointer "
            "is still on it."
        )

    #
    # 4. A click nobody could have sampled, which is the one that was lost.
    #
    # Every click above is a press, a sleep, and a release - three separate
    # QMP calls - so the window manager samples the pointer while the
    # button is down and sees it. This one sends the press and the release
    # as **one event batch**: the board processes both before anybody
    # looks, so a reader that only ever asks "what is held now" observes
    # nothing at all and the click never existed.
    #
    # That is the bug Diego found on the ThinkPad on 21 September - "the
    # mouse buttons be unrespiosnive under certaun scenarios" - and the
    # reason it needed real hardware is that only a *busy* desktop takes
    # long enough between samples for an ordinary click to fall through.
    # Sending both in one batch reproduces on an idle machine in QEMU what
    # a loaded machine did by itself.
    #
    # `hal/pointer_edges.c` keeps the transitions now and the manager
    # replays them, so this must behave exactly as check 1 did. The
    # control that proves it bites: with the replay removed from `wm.lua`,
    # the window manager reports no button at all.
    #
    before_fast = _strip(screen_now(), width, *status)

    guest.mouse_to(*_to_tablet(wx + verb[0], wy + verb[1], width, height))
    time.sleep(0.5)
    guest._qmp("input-send-event", {"events": [
        {"type": "btn", "data": {"down": True,  "button": "left"}},
        {"type": "btn", "data": {"down": False, "button": "left"}},
    ]})

    settle(guest,
           lambda w, h, px: (True if _strip(px, w, *status) != before_fast
                             else None),
           "a press and release delivered together changed nothing: the "
           "click was dropped because the pointer was sampled rather than "
           "its transitions read. See hal/pointer_edges.c.")

    #
    # 5. The window's own close box, pressed and slid off: the window stays.
    #    The three were acted on at the press until 9 October 2026 (Diego:
    #    "mouse click is working in mouse down not in a real click which is
    #    mouse down+mouse up", "that is in all kosmos"); now, as the button
    #    in check 3, only a release over the box closes. Its middle is 22 in
    #    from the window's right and 22 down (`OUT.lights_at`).
    #
    mark = len(guest.seen)
    click(wx + gw - 22, wy + 22, release_at=(wx + gw - 160, wy + 22))
    deadline = time.monotonic() + 10

    while "wm: let go off the close box" not in guest.seen[mark:] and time.monotonic() < deadline:
        guest._read_available()
        time.sleep(0.2)

    if "wm: let go off the close box" not in guest.seen[mark:] or "wm: closed" in guest.seen[mark:]:
        raise Failure(
            "the window's close box, pressed and slid off before the release, "
            "closed the window or was not held: "
            + guest.seen[mark:][-600:])

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back after clicking.")

    return 4


def check_graphical_mode(guest):
    """While something owns the screen, the console must not print on it.

    `wm gallery,say:...` starts a window manager with two programs: one opens
    a window, and the other waits and then prints six lines to the console.
    Those lines must reach the serial line and must not reach the display.

    They cannot share. The console's scroll moves every pixel there is,
    because as far as it knows every pixel is text - so one printed line
    dragged every window up sixteen rows and left a copy of its title bar
    behind. It read as a compositor bug and was not.

    The console is not silenced, only kept off the framebuffer. Everything
    still goes down the cable, which is where a machine running a window
    manager is debugged from - and a panic takes the screen back regardless
    of who holds it, because the reason the machine stopped matters more
    than what was being drawn.

    `say` waits before printing, and that is the whole reason it exists.
    This check has to photograph the screen before the output and again
    after it, and every other program here prints the moment it starts - so
    the first photograph already contained the answer. Written first with
    `hello`, it passed with the bug deliberately put back, twice, in two
    different shapes.
    """
    mark = len(guest.seen)
    guest.type("wm gallery,say:6 while the window manager owns the screen")

    #
    # The baseline is taken once a window tab is on screen, not after a
    # fixed wait.
    #
    # A fixed wait was wrong in a way that only showed up in a full run: the
    # window manager has to load two programs out of /bin before it composes
    # anything, and until it does the console is still printing the command
    # that started it. The baseline caught that half-drawn, the comparison
    # found the difference, and the phase failed with the code perfectly
    # correct. Standalone it passed every time.
    #
    deadline = time.monotonic() + 30

    # The window by the window manager's word, there being no tab to look
    # for (one window chrome, 7 October).
    while time.monotonic() < deadline:
        guest._read_available()

        if "wm: window gallery at " in guest.seen[mark:]:
            time.sleep(1.0)
            width, height, before = parse_ppm(guest.screendump())
            break

        time.sleep(0.5)
    else:
        raise Failure(
            "no window appeared, so the window manager never took the "
            "screen and there is nothing here to check."
        )

    # And a moment past that, so the first composite is finished.
    time.sleep(1.5)
    width, height, before = parse_ppm(guest.screendump())

    deadline = time.monotonic() + 40

    while time.monotonic() < deadline:
        guest._read_available()

        if "6: while the window manager" in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure(
            "the program that prints never printed, so this phase proves "
            "nothing about where its output went.\n"
            f"--- what arrived ---\n{guest.seen[mark:]}"
        )

    time.sleep(2)
    _, _, after = parse_ppm(guest.screendump())

    for y in range(height):
        row = y * width * 3

        if before[row:row + width * 3] != after[row:row + width * 3]:
            raise Failure(
                f"row {y} of the screen changed while a program printed six "
                "lines and the window manager owned the display. The console "
                "is still drawing on the framebuffer - check that every path "
                "through kernel/console.c asks can_draw() and not just "
                "`attached`."
            )

    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back.")

    return 2


def check_window_manager(guest):
    """This milestone's definition of done: BeOS's test.

    `wm hello-win,stuck` starts two applications in windows. One of them
    answers and one of them is an infinite loop that never replies again.
    Moving the hung one's window has to work anyway - by Super and a drag
    since the old tab went, which needs nothing from the application.

    That is not a question about speed, it is a question about who owns the
    pixels. An application here owns none: it sends a list of drawing
    commands and the window manager renders them into a surface it keeps. So
    a hung application changes nothing - its contents were never in its
    address space, and the manager takes every request with a non-blocking
    receive, so there is nowhere for it to wait.

    The window that gets moved is deliberately the hung one. Moving the
    other would prove nothing: it answers.

    This phase runs last because the window manager takes the whole screen.
    """
    guest.type("wm hello-win,stuck")
    started(guest)

    # **Waited for, not taken once** (0.11.136): a window is shown from its
    # first frame now, and this one's begins its spin straight after it - so
    # the pass that puts it on the screen shares the processor with a
    # program that never stops, and under the whole gate's load that is
    # sometimes more than a moment.
    deadline = time.monotonic() + 15
    before = None

    while before is None and time.monotonic() < deadline:
        width, height, px = parse_ppm(guest.screendump())
        before = find_colour_anywhere(width, height, px, HUNG_TITLE)

        if before is None:
            time.sleep(0.5)

    if before is None:
        # Kept, so a failure here can be looked at rather than guessed at.
        write_png("build/harness-failure-hung.png", guest.screendump())
        raise Failure(
            "the hung application's window is not on screen at all, so "
            "there is nothing here to drag. Either `wm` did not start, or "
            "it could not hand /Running/wm to the applications it started."
        )

    # Dragged by its title bar, with the mouse, which is what the milestone
    # actually asks for. The keyboard path still exists - Super+Control and an
    # arrow - and is checked by the widget phase using the same window
    # manager; this is the one that matters.
    #
    # The events go through QMP's `input-send-event` rather than the human
    # monitor's `mouse_move`, because that one sends *relative* deltas and
    # this device reports absolute position. They never meet, and the
    # symptom is a cursor that never moves.
    #
    # **By Super and a drag** since one chrome's step 3 (8 October): there is
    # no tab the window manager draws any more, and a hung application cannot
    # answer a press on its own title bar - so the window manager's own move,
    # Super held and the window pressed anywhere, is how it moves (Diego:
    # "Super+drag, anywhere").
    #
    def super_key(down):
        guest._qmp("input-send-event", {"events": [
            {"type": "key", "data": {"down": down,
                                     "key": {"type": "qcode", "data": "meta_l"}}}]})
        time.sleep(0.2)

    tab_x, tab_y = before[0] + 40, before[1] + 40

    super_key(True)
    guest.mouse_to(*_to_tablet(tab_x, tab_y, width, height))
    time.sleep(0.5)
    guest.mouse_button(True)
    time.sleep(0.4)

    for step in range(1, 9):
        guest.mouse_to(*_to_tablet(tab_x - step * 30, tab_y + step * 12,
                                   width, height))
        time.sleep(0.25)

    guest.mouse_button(False)
    time.sleep(0.3)
    super_key(False)
    time.sleep(1.5)

    width, height, px = parse_ppm(guest.screendump())
    after = find_colour_anywhere(width, height, px, HUNG_TITLE)

    if after is None:
        raise Failure(
            f"the hung window was at {before} and is now nowhere on screen. "
            "Moving it did not move it, it lost it."
        )

    if after[0] >= before[0] or after[1] <= before[1]:
        raise Failure(
            f"the hung application's window did not follow the pointer: "
            f"{before} then {after}, and the drag went left and down. "
            "Either the compositor is waiting for an application - the one "
            "thing it must never do - or the button press never reached it."
        
            + "\n--- the last of what the machine said ---\n"
            + guest.seen[-1800:]
        )

    return 3


def check_wm_latency(guest):
    """An application's request wakes the window manager.

    Every window asks the window manager something each frame and waits for
    the answer. The manager used to sleep in the console server's input wait
    and collect requests only when that ended, so a request on an idle
    desktop cost 11.5 ms - 2.86 scheduler ticks - and a game making two a
    frame could not pass 43 frames a second on the ThinkPad however little it
    had to draw. The console server now ends its sleep when a caller arrives
    on the manager's endpoint.

    `wmlatency` judges itself against half a scheduler tick, and this reads
    its verdict. It was run first against the manager as it was and failed
    at 2.86 ticks, three times.
    """
    mark = len(guest.seen)
    guest.type("wm wmlatency")
    deadline = time.monotonic() + 90

    while time.monotonic() < deadline:
        guest._read_available()
        tail = guest.seen[mark:]

        if "PASS:" in tail or "FAIL:" in tail or "went away" in tail:
            time.sleep(0.5)
            guest._read_available()
            break

        time.sleep(0.3)

    said = [l.strip() for l in guest.seen[mark:].replace("\r", "").split("\n")
            if "wmlatency" in l or l.strip().startswith(("PASS:", "FAIL:"))]

    stop = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()
    end = time.monotonic() + 15

    while time.monotonic() < end:
        guest._read_available()

        if PROMPT in guest.seen[stop:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Super+Control+Q did not get the screen back after wmlatency.")

    if not any(l.startswith("PASS:") for l in said):
        raise Failure("an application's request does not wake the window "
                      "manager:\n  " + "\n  ".join(said or ["(wmlatency said nothing)"]))

    return 1


def check_latency(guest):
    """A yield is not paced by the timer, and neither is an IPC round trip.

    Not a display check, and here anyway, because this is the only harness
    that boots the *shipping* image and drives its shell. `make test` cannot
    ask this question: during the test suite the kernel's first thread is
    running the suite and never reaches the idle loop, so a yield with an
    empty runqueue returns instantly and the answer is always yes.

    A test was written in luatest.lua that did exactly that. It passed with
    the bug deliberately put back, which is worse than having no test, and
    this replaced it.

    The program judges itself; this reads the verdict. `latency.lua` carries
    the explanation of what it is watching for and why nothing else saw it.
    """
    for _ in range(3):                  # a busy Mac, as in `check_cpu_split`
        mark = len(guest.seen)
        guest.type("latency")
        guest.wait_for_line("(latency) ended", "`latency` to report", mark)
        said = guest.seen[mark:]

        if "PASS:" in said:
            return 1

    raise Failure("scheduling latency: " + said[max(said.find("FAIL:"), 0):].split("\n")[0])


def check_reaped(guest):
    """An application that dies says why, and loses its window.

    **Both halves of this were silent, and the silence cost a day.** A
    detached program - which is every graphical application, because the
    window manager launches them that way - had its error thrown away by a
    `pcall(chunk)` whose result nothing read. And a window whose process had
    gone stayed on the screen for ever, fully drawn, because the compositor
    owns the pixels and nothing told the desktop otherwise.

    Together those two make a dead application and a busy one *identical*
    from the outside. An afternoon went into a window that had died on its
    first pass, read as a hang, then as a lost mouse event, then as a
    message-size limit; the one thing that would have said otherwise in ten
    seconds is the line this now checks for.

    So this writes a program that opens a window and then raises, runs it,
    and asks for both: the reason on the serial line, and the window gone
    from the screen.
    """
    #
    # Written by the machine rather than carried in /bin, because a program
    # whose whole purpose is to crash is not one to ship - and `edit` has
    # already proved the machine can write its own.
    #
    program = (
        "local ui = use('/Kosmos/Libraries/ui.lua') "
        "local w = ui.window{ title = 'Dying', w = 220, h = 90, "
        "x = 300, y = 300 } "
        "if not w then return end "
        "local v = ui.view{ x = 0, y = 0, w = 0, h = 0 } "
        "function v:tick() error('deliberate, for the harness') end "
        "w:add(v) w:run()"
    )

    guest.type("fs.write('/Temporary/dying.lua', %r)" % program)
    time.sleep(2)

    mark = len(guest.seen)
    guest.type("wm /Temporary/dying.lua")

    # It has to appear before it can be missed. If it never opens, the check
    # below would pass for the wrong reason.
    started(guest)
    checks = 1

    #
    # Five seconds of silence plus a pass, which is what the desktop waits
    # before it asks whether a quiet window still has a process behind it.
    #
    deadline = time.monotonic() + 25.0
    gone = False

    while time.monotonic() < deadline:
        time.sleep(1.0)
        width, height, px = parse_ppm(guest.screendump())

        if windows_on(guest) == 0:
            gone = True
            break

    if not gone:
        raise Failure(
            "an application raised on its first tick and its window is "
            "still on the screen. A dead window and a busy one look the "
            "same from outside, which is exactly the confusion this "
            "checks against."
        )

    checks += 1

    guest._read_available()
    said = guest.seen[mark:]

    if "deliberate, for the harness" not in said:
        raise Failure(
            "the application died without saying why. A detached program's "
            "error is reported by the runner in `init.lua`; if that is "
            "silent again, every application crash on this desktop is "
            "invisible.\n" + said[-600:]
        )

    checks += 1

    # Control-C back to the shell, the way every phase here ends.
    mark = len(guest.seen)
    guest.proc.stdin.write(STOP_DESKTOP)
    guest.proc.stdin.flush()

    deadline = time.monotonic() + 15

    while time.monotonic() < deadline:
        guest._read_available()

        if PROMPT in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure("Control-C did not get the screen back after the "
                      "reaping check.")

    return checks


def check_editor(guest):
    """The machine writes and runs its own program.

    Types four lines into `edit`, saves with Control-S, quits with
    Control-Q, and runs the file from the shell. The answer has to be 15.

    The strongest end-to-end statement this harness makes, because of how
    many separate things it depends on: the console draining raw keys to a
    program that has taken the screen, the editor's line handling, `fs.write`
    into a server, the file surviving the editor exiting, and the shell
    running a path outside /bin. Any one of them broken and there is no 15.

    Before the window manager phase, which takes the screen for good.
    """
    guest.type("edit /Temporary/sum.lua")
    time.sleep(3)

    program = (
        "-- written on the machine itself\n"
        "local n = 0\n"
        "for i = 1, 5 do n = n + i end\n"
        "print(\"the sum is \" .. n)\n"
    )

    for ch in program:
        guest.proc.stdin.write(ch.encode())
        guest.proc.stdin.flush()
        time.sleep(0.02)

    time.sleep(1)

    width, height, px = parse_ppm(guest.screendump())
    blank = all(px[i] == px[0] for i in range(0, width * 3 * 40, 3))

    if blank:
        raise Failure(
            "nothing was drawn in the editor's first forty rows. The keys "
            "are not reaching it, or it is not redrawing when they do."
        )

    guest.proc.stdin.write(b"\x13")     # Control-S
    guest.proc.stdin.flush()
    time.sleep(1.5)

    guest.proc.stdin.write(b"\x11")     # Control-Q
    guest.proc.stdin.flush()
    time.sleep(1.5)

    mark = len(guest.seen)
    guest.type("run /Temporary/sum.lua")

    deadline = time.monotonic() + 20

    while time.monotonic() < deadline:
        guest._read_available()

        if "the sum is" in guest.seen[mark:]:
            break

        time.sleep(0.3)
    else:
        raise Failure(
            "the program typed into the editor did not run.\n"
            f"--- what came back ---\n{guest.seen[mark:]}"
        )

    said = guest.seen[mark:]

    if "the sum is 15" not in said:
        line = said[said.index("the sum is"):].split("\n")[0]
        raise Failure(
            f"the editor saved something, and it was not what was typed: "
            f"it printed {line!r} rather than 'the sum is 15'."
        )

    return 2


def write_png(path, data):
    """The screendump, as something a person can open."""
    width, height, px = parse_ppm(data)

    raw = bytearray()
    for y in range(height):
        raw.append(0)                       # filter type 0, none
        raw += px[y * width * 3:(y + 1) * width * 3]

    def chunk(tag, body):
        return (struct.pack(">I", len(body)) + tag + body
                + struct.pack(">I", zlib.crc32(tag + body) & 0xffffffff))

    png = (b"\x89PNG\r\n\x1a\n"
           + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
           + chunk(b"IEND", b""))

    with open(path, "wb") as f:
        f.write(png)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("image", help="the image to boot")
    ap.add_argument("--png", help="also write the Lua-drawn screen here")
    ap.add_argument("--timeout", type=float, default=30.0,
                    help="seconds to wait for the guest (default: 30)")
    ap.add_argument("--phases", default="",
                    help="run only these phases, by name, separated by "
                         "commas - how `tools/gate.py` runs the harness as "
                         "several machines side by side")
    args = ap.parse_args()
    only = [p for p in args.phases.split(",") if p]

    guest = None

    try:
        guest = Guest(args.image, args.timeout)

        # The stage lines' picture first, as the last stage begins, while
        # they are on the screen; then the prompt, because the progress bar
        # is only full once every stage has run, and the point of checking
        # it is that it reaches the end.
        guest.wait_for("[12/12] userland", "reached the last boot stage")
        stages = guest.screendump()
        guest.wait_for(PROMPT, "reached the shell prompt")

        found = GEOMETRY.search(guest.seen)
        if found is None:
            raise Failure(
                "the guest never reported a display geometry. ramfb was on "
                "the QEMU line, so either fw_cfg is not finding the etc/ramfb "
                "item or the display stage stopped printing its size.\n"
                f"--- what it did say ---\n{guest.seen}"
            )

        reported = f"{found.group(1)}x{found.group(2)}"
        splash_checks = check_boot_screen(reported, guest.screendump(), stages)

        # The network's last lines, in any order, which would scroll the bars.
        guest.wait_for("net: a Home network", "the network's settings")
        guest.wait_for("mdnsd: listening", "the name service")
        guest.wait_for("in its first five seconds", "the network card's count")
        guest.type(DRAW)

        bar_checks = check_bars(settle(
            guest, bars_drawn,
            "the three bars never appeared. The snippet draws them straight "
            "into gfx.screen(), so either the shell was not given the screen "
            "or the fill did not reach it."))

        # The picture `--png` saves, in the raw form `write_png` wants.
        # Taken here rather than kept from the wait above, because that now
        # hands back an already-parsed picture - and taken before the line
        # below prints anything, since a print scrolls the console and the
        # console repaints over what was drawn.
        drawn = guest.screendump()

        #
        # **The login set, emptied, before any phase starts a desktop.**
        #
        # `/Kosmos/Libraries/startup.lua` opens the top bar, Tracker, Monitor, Processes
        # and the log on a machine nobody has told otherwise, which is right
        # for a person and wrong for a harness: every phase below counts
        # windows, and a bare `wm` would arrive with six of them for reasons
        # that have nothing to do with what the phase is testing.
        #
        # An empty list rather than deleting the file, because those mean
        # different things and the difference is the feature: absent is
        # "nobody has chosen" and opens the default, empty is "somebody
        # unticked everything" and opens nothing. Writing it here asserts
        # the second, which no other check covers.
        #
        # Waited for, not merely typed. `type` writes into a pipe and returns;
        # the next phase sends key *events* through the monitor, and the two
        # streams land in the same console queue - so an unconsumed line here
        # came back spliced through the middle of `2+2`. The marker is
        # assembled at run time so that waiting for it cannot match the echo
        # of the line that asks for it.
        #
        # **And the palette its colours were written against.** A desktop
        # with nothing saved is BeOS now, and nearly every colour this file
        # looks for - `SELECTED`, `GREEN`, `HUNG_TITLE`, `HIGHLIGHT`,
        # `TAB_IDLE`, the meters - is a field of the kit's own dark palette.
        # Moving them to BeOS is not a change of numbers: its idle tab is the
        # same #e8e8e8 as every raised button, so a check that finds tabs by
        # that colour would find buttons. So this names the dark palette,
        # which `theme.apply` resolves by name. BeOS is what `make shot`
        # photographs and what every desktop boot in `run_x86.py` runs.
        #
        # The default look, before the pin below hides it - and before the
        # phase helper exists, which is the whole point: this is the one
        # check that has to run on a machine nobody has told anything.
        phase_times = []
        default_look_checks = 0

        #
        # **A desktop cannot be quit, so asking one costs a machine.**
        #
        # Half of this check is a question only the window manager can
        # answer, and the window manager it has to ask is one on a machine
        # nobody has told anything - which is this moment and no other,
        # because the pin below hands every later desktop a font table.
        # Starting it here takes the console for the rest of the boot, and
        # there is no way to stop a desktop, so the phases below would have
        # nobody to type to.
        #
        # So `gate.py` gives this phase a machine of its own, and only there
        # is the window manager asked. In a whole run - `make screenshot` -
        # the three checks that need no desktop still run.
        #
        if not only or "default look" in only:
            began = time.monotonic()
            default_look_checks = check_default_look(
                guest, ask_wm=(only == ["default look"]))
            phase_times.append((time.monotonic() - began, "default look"))

            if only == ["default look"]:
                print("%d checks on what a machine nobody has told looks "
                      "like: IBM Plex in its roles, each face drawing, and "
                      "the window manager holding the faces it hands to "
                      "applications." % default_look_checks)
                return 0

        # **And the faces its rows were measured against.** The default is
        # IBM Plex since 19 September (`docs/styleguide.html`), and nearly
        # every check below finds a row, a baseline or a column by the 8 by
        # 16 bitmap they were written for. Pinned here rather than chased
        # through forty phases - and the default itself is checked in
        # `default_look`, on a machine with nothing saved, which is the only
        # place it can be.
        guest.type('fs.write("/Home/Preferences/startup", { items = {} }) '
                   + appearance() + ' '
                   'print("harness-set" .. "-up")')
        guest.wait_for("harness-set-up",
                       "emptied the login set, chose the dark palette and "
                       "pinned the bitmap faces")

        # Each phase timed, because "the harness is slow" is not something
        # to guess about. The number that matters is which phase, not the
        # total: a phase that waits a fixed twelve seconds and a phase that
        # takes twelve seconds of screendumps need different fixes.

        # **A phase not asked for counts nothing and runs nothing** - the
        # gate runs the harness as several machines, each with its share of
        # the phases in their original order, and adds up what they say.
        # The boot screen and the bars above run in every part: seconds,
        # and a machine that did not draw them is not one to test further.
        def phase(name, fn):
            if only and name not in only:
                return 0

            began = time.monotonic()
            result = fn(guest)
            phase_times.append((time.monotonic() - began, name))
            return result

        key_checks = phase("keyboard", check_keyboard)
        # At the bare prompt, before anything else has started a program.
        name_checks = phase("programs by name", check_programs_by_name)

        latency_checks = phase("latency", check_latency)
        wm_latency_checks = phase("window manager latency", check_wm_latency)
        stop_checks = phase("interrupt", check_interrupt)
        bar_updates = phase("status_bar", check_status_bar)
        editor_checks = phase("editor", check_editor)
        # Before `widgets`, the first phase that starts a window manager:
        # this one's first start is its control, and needs a clean registry.
        registry_checks = phase("registry", check_registry)
        context_checks = phase("context", check_context)
        widget_checks = phase("widgets", check_widgets)
        prefs_checks = phase("preferences", check_preferences)
        script_checks = phase("scripting", check_scripting)
        idle_checks = phase("idle", check_idle)
        direct_checks = phase("direct", check_direct)
        three_d_checks = phase("3d", check_3d)
        terminal_checks = phase("terminal", check_terminal)
        file_checks = phase("programs by file", check_programs_by_file)
        log_view_checks = phase("log view", check_log_view)
        sized_checks = phase("text size", check_text_size)
        fold_checks = phase("window resize", check_window_resize)
        tri_checks = phase("triangle", check_triangle)
        repaint_checks = phase("repaints", check_repaints)
        power_checks = (phase("power button", check_power_button)
                        if machine(args.image) == "aarch64" else 0)
        power_setting_checks = (phase("power setting", check_power_setting)
                                if machine(args.image) == "x86_64" else 0)
        unknown_key_checks = (phase("unknown keys", check_unknown_keys)
                              if machine(args.image) == "x86_64" else 0)
        volume_key_checks = phase("volume keys", check_volume_keys)
        budget_checks = phase("compositor budget", check_budget)
        face_checks = phase("faces", check_faces)
        wallpaper_checks = phase("wallpapers", check_wallpapers)
        direct_menu_checks = phase("direct menu", check_direct_menu)
        super_drag_checks = phase("super drag", check_super_drag)
        no_title_checks = phase("no title bar", check_no_title_bar)
        tab_checks = phase("tabs", check_tabs)
        corner_checks = phase("corners", check_corners)
        shadow_checks = phase("shadow", check_shadow)
        wheel_checks = phase("wheel", check_wheel)
        drag_order_checks = phase("drag order", check_drag_order)
        scale_checks = phase("scale", check_scale)
        scale_live_checks = phase("scale changed", check_scale_live)
        appearance_checks = phase("appearance", check_appearance)
        drives_app_checks = phase("drives app", check_drives_app)
        deskbar_checks = phase("deskbar", check_deskbar)
        focus_checks = phase("deskbar focus", check_focus_shown)
        starting_checks = phase("starting", check_starting)
        layers_checks = phase("deskbar layers", check_deskbar_layers)
        types_checks = phase("file types", check_file_types)
        compress_checks = phase("compress", check_compress)
        icon_size_checks = phase("icon sizes", check_icon_sizes)
        desktop_checks = phase("desktop", check_desktop)
        places_checks = phase("places", check_places)
        panel_checks = phase("panel", check_panel)
        clip_checks = phase("clipboard", check_clipboard)
        split_checks = phase("cpu split", check_cpu_split)
        monitor_checks = phase("monitor", check_monitor)
        camera_checks = phase("camera", check_camera)
        reaped_checks = phase("reaped", check_reaped)
        click_checks = phase("clicks", check_clicks)
        graphical_checks = phase("graphical", check_graphical_mode)
        replicant_checks = phase("replicants", check_replicants)
        wm_checks = phase("window_manager", check_window_manager)

        if args.png:
            write_png(args.png, drawn)
            print(f"Wrote {args.png}.")

    except Failure as e:
        print(f"\nFAIL: {e}", file=sys.stderr)

        #
        # **The whole of what the guest said, kept.** A failure used to
        # leave the last few lines and nothing before them, and three
        # failures of one shape - a file server answering as though what is
        # there were not: `/bin` listed as one name twice, a file written two
        # seconds earlier "no such path" once - each left too little to
        # explain (`roadmap.md`, Known and unexplained). `guest.seen` has
        # always held all of it; now a failure writes it down.
        #
        if guest is not None:
            where = "build/harness-failure-%s%s.txt" % (
                machine(args.image),
                ("-" + only[0].replace(" ", "-")) if only else "")

            try:
                guest._read_available()

                with open(where, "w") as kept:
                    kept.write(guest.seen)

                print(f"the guest's whole log is in {where}", file=sys.stderr)
            except OSError as why:
                print(f"the guest's log could not be kept: {why}",
                      file=sys.stderr)

        return 1
    finally:
        if guest is not None:
            guest.close()

    total = (splash_checks + bar_checks + key_checks + bar_updates
             + stop_checks + wm_checks + latency_checks + editor_checks
             + wm_latency_checks
             + widget_checks + prefs_checks + script_checks
             + replicant_checks
             + graphical_checks + click_checks + deskbar_checks
             + focus_checks + starting_checks + desktop_checks + places_checks
             + panel_checks
             + clip_checks + reaped_checks
             + idle_checks + terminal_checks + log_view_checks
             + icon_size_checks
             + sized_checks + fold_checks + tri_checks
             + direct_checks
             + three_d_checks + registry_checks + context_checks
             + repaint_checks + power_checks + budget_checks
             + unknown_key_checks + power_setting_checks + volume_key_checks + face_checks + wallpaper_checks + direct_menu_checks + super_drag_checks + no_title_checks + layers_checks + types_checks + compress_checks
             + default_look_checks
             + tab_checks + corner_checks + shadow_checks + wheel_checks
             + drag_order_checks
             + split_checks + monitor_checks + camera_checks
             + drives_app_checks
             + name_checks + file_checks)
    missing = [n for n in only if n not in {name for _, name in phase_times}]

    if missing:
        print("FAIL: no phase ran by these names: " + ", ".join(missing))
        return 1

    print("\nwhere the time went:")
    for seconds, name in sorted(phase_times, reverse=True):
        print(f"  {seconds:6.1f}s  {name}")
    print(f"  {sum(t for t, _ in phase_times):6.1f}s  in phases")

    print(f"guest: the display is {reported}")
    print(f"\nPASS: {total} display checks "
          f"({splash_checks} on the kernel's boot screen, {bar_checks} on what "
          f"Lua drew through gfx, {key_checks} on the keyboard, "
          f"{name_checks} on programs reached by typing their name, "
          f"{sized_checks} on a heading larger than the desktop's text, "
          f"{fold_checks} on a window asking for its own size, "
          f"{tri_checks} on a triangle drawn through a command, "
          f"{bar_updates} on a detached program still drawing, "
          f"{stop_checks} on Control-C stopping it, "
          f"{wm_checks} on dragging a hung application's window, "
          f"{latency_checks} on scheduling latency, "
          f"{wm_latency_checks} on a request waking the window manager, "
          f"{editor_checks} on the machine writing and running its own "
          f"program, "
          f"{registry_checks} on a window manager found by name after a "
          f"restart, "
          f"{context_checks} on the right button reaching an application "
          f"and pressing nothing, "
          f"{widget_checks} on the widget kit, "
          f"{prefs_checks} on Preferences changing its page when the "
          f"sidebar changes category, "
          f"{script_checks} on scripting a running application, "
          f"{replicant_checks} on a replicant moved between processes, "
          f"{graphical_checks} on the console staying off the screen while "
          f"something else owns it, "
          f"{click_checks} on the widgets under the pointer, "
          f"{deskbar_checks} on starting an application from the Deskbar, "
          f"{focus_checks} on the Deskbar showing where the focus went at "
          f"once, {starting_checks} on a program that is starting breathing "
          f"on the Deskbar until its window opens, "
          f"{desktop_checks} on the desktop below the strip, the pointer "
          f"drawn by the display or composited, and an icon "
          f"staying where it is dragged, "
          f"{icon_size_checks} on the icon size chosen on the desktop and "
          f"kept, "
          f"{places_checks} on a place made by a drop, opened by a click "
          f"and unpinned from its right click's menu, a folder pinned from "
          f"its own and Info counting the folder shown, "
          f"{panel_checks} on the Open window's filter, the keys starting in its list and in the Save window's name, its one click that "
          f"only selects and its second that hands over the path, "
          f"{clip_checks} on copying text from one application into "
          f"another and on This Machine's report following its window, "
          f"{reaped_checks} on an application that dies saying why and "
          "losing its window, "
          f"{idle_checks} on an idle desktop being idle, "
          f"{terminal_checks} on a terminal window (a program printing into "
          f"one, and its character grid following the window when it is "
          f"resized), "
          f"{file_checks} on a program run by its file, in a Terminal and "
          f"as Tracker opens one, "
          f"{log_view_checks} on Log View (rows on black that do not "
          f"overlap, following what is logged, holding still while "
          f"scrolled back, and larger text from its View menu), "
          f"{repaint_checks} on an idle window drawing nothing at all, "
          f"{power_checks} on the power button reaching a driver outside the kernel, "
          f"{power_setting_checks} on the power button doing what Preferences "
          f"says, "
          f"{unknown_key_checks} on a key the keyboard driver has no entry for "
          f"being named once rather than dropped in silence, "
          f"{volume_key_checks} on the volume keys reaching the window "
          f"manager rather than a window, "
          f"{budget_checks} on a full-screen picture and a maximised window fitting "
          f"in the compositor at 1920x1080, "
          f"{default_look_checks} on what a machine nobody has told looks "
          f"like - IBM Plex in its roles, and each face drawing, "
          f"{face_checks} on every outline face loading and drawing, Space "
          f"Grotesk's five weights among them, "
          f"{wallpaper_checks} on the desktop's wallpapers carried in the "
          f"image and one reaching the screen pixel for pixel, "
          f"{super_drag_checks} on a window moved from anywhere in it with "
          f"Super, its application not hearing the press and the "
          f"Super opening nothing, "
          f"{compress_checks} on Compress and Extract from Tracker's right "
          f"click, each a program Tracker watches to its end, "
          f"{types_checks} on what opens what - Play chosen for a film on "
          f"Preferences' File types, kept alone, and shown in Info - "
          f"{layers_checks} on the Deskbar's menu in two layers - the one "
          f"that ships and the person's merged, and a shipped item saved as "
          f"theirs and hidden, "
          f"{no_title_checks} on a window whose header is its title bar - "
          f"the three in it, moved by its band, maximised by a double click, "
          f"minimised and closed by the three, and none of it in a look with "
          f"title bars, "
          f"{direct_menu_checks} on a menu bar above a window that draws its "
          f"own pixels, and its menu reaching the program and as tall as "
          f"what is in it, "
          f"{drives_app_checks} on the Drives app opening and drawing, "
          f"{appearance_checks} on the Appearance panel laying itself out "
          f"from the faces in force rather than from a constant, and Plex "
          f"chosen - its five faces loaded, written down, and still worn "
          f"after a restart, and its spacing inside a widget; and four "
          f"theme events reaching a window across as many replies as fit, "
          f"and the Deskbar held at 32 over a saved height, "
          f"{scale_checks} on everything at 150 per cent - a kit window, "
          f"its title bar, its rows and a click, and a window drawing its own "
          f"pixels stretched, {scale_live_checks} on the scale changed with "
          f"windows open and back again, "
          f"{tab_checks} on the title bar - across the whole window over a "
          f"saved BeOS tab, and a maximise box greyed and doing nothing "
          f"where a window cannot be maximised, "
          f"{corner_checks} on a rounded window's corner showing the desk "
          f"after it moved onto its own old place, and a menu's corners "
          f"showing it too, "
          f"{shadow_checks} on a window casting a shadow and taking it with "
          f"it when it moves, "
          f"{wheel_checks} on the scroll wheel scrolling the list under the "
          f"pointer, both ways, "
          f"{drag_order_checks} on a drag's last move told before its release "
          f"in the same pass, "
          f"{split_checks} on a processor's busy time split into a thread's "
          f"own and the kernel's, "
          f"{monitor_checks} on Monitor's minute of history filling in, "
          f"{camera_checks} on the Camera app showing the test pattern, "
          f"mirrored and not, and moving, "
          f"{direct_checks} on an application drawing its own pixels, "
          f"{three_d_checks} on a software-rendered solid).")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Boots Kosmos on x86-64 and checks that it is the same system.

This replaced a harness that read a staging `kmain`'s printed proofs. That
one earned its keep while the port was being built a piece at a time - the
page tables, an address space, a context switch, a process at ring 3 - and
every one of those is now underneath a machine that boots to a shell, so
the questions worth asking are the ones you can ask a running system.

**It is not a translation of `run_headless.py`.** That one exists because a
machine with nothing plugged into it once booted to a prompt that never
appeared; this one exists because a second architecture can be wrong in ways
the first never was, and the checks are chosen for that: the same numbers
arrived at through the kernel's boot log and through userland's servers, an
answer typed at the prompt, and a program that runs and reports what it was
handed.

Typing is a check rather than a convenience. The machine reached a prompt
and ignored everything typed at it for a while, because `hlt` with
interrupts masked halts for ever where AArch64's `wfi` wakes - and a boot
test that only read the boot log would have called that a pass.
"""

import argparse
import datetime
import os
import re
import signal
import socket
import struct
import subprocess
import sys
import scratch
import threading
import time

QEMU = "qemu-system-x86_64"

# `make x86`'s own line. What a person runs, not a shape invented for a test.
ARGS = [
    # The bar at the top, which these suites were written against: the
    # desktop's default became a dock at the bottom on 12 October (as
    # `run_screenshot.py`'s X86_ARGS says). The lists built by hand below
    # carry it too.
    "-fw_cfg", "name=opt/kosmos/bar,string=top", "-fw_cfg", "name=opt/kosmos/look,string=endeavour", "-fw_cfg", "name=opt/kosmos/shadow,string=off", "-fw_cfg", "name=opt/kosmos/lock,string=none",
    # No Kosmos network written or reached (`run_screenshot.py` says why).
    "-fw_cfg", "name=opt/kosmos/chat,string=off", "-fw_cfg", "name=opt/kosmos/timeserver,string=off",
    "-M", "q35",
    "-m", "512M",
    "-nographic",
    "-no-reboot",
]

PAGE_SIZE = 4096


# The M700's processor, by its brand string.
M700_CPU = "Intel(R) Core(TM) i7-6700 CPU @ 3.40GHz"


def boot(image, option, timeout, typed=(), extra=(), until=None, after=None,
         poke=None):
    """Boots, optionally types at the prompt, and returns everything printed.

    One line per prompt, and only after the machine has been quiet for a
    moment: a line written into the middle of the boot log is a line the
    console server has not been asked for yet.

    `until` is a line to wait for as well, for output that arrives on its
    own clock rather than a prompt's - a driver reporting after the shell
    is already up.

    `after` is a line to see before typing anything, for a command whose
    answer depends on something that starts on its own clock - the USB
    driver taking its controllers, which a report asked for sooner has, and
    truthfully, as undriven.

    `poke` is `(line, function)`: the function is called once, when that line
    has been printed. It is for input that does not go down the serial cable
    - a key sent to an emulated USB keyboard through QEMU's monitor - where
    "the machine is up" is the only moment worth doing it at, and a sleep
    would be a guess about how long booting takes.
    """
    binary = os.path.join(os.path.dirname(image), "kosmos.bin")

    if not os.path.exists(binary):
        print("FAIL: no %s beside the ELF. Run `make x86-build`." % binary)
        return None

    # `-m` last wins in QEMU, so a caller may give a different size in
    # `extra` without this having to know about it.
    cmd = [QEMU] + ARGS + list(extra)

    if option:
        # The same flag the ARM board takes, now that this one answers out
        # of fw_cfg too. It replaced `-append`, which could not carry a
        # value with a space in it - `boot=ls /bin` gave the machine `ls`.
        cmd += ["-fw_cfg", "name=opt/kosmos/boot,string=" + option]

    cmd += ["-kernel", binary]

    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         stdin=subprocess.PIPE)
    os.set_blocking(p.stdout.fileno(), False)

    out = b""
    start = time.time()
    quiet = time.time()
    sent = 0
    poked = poke is None

    try:
        while time.time() - start < timeout:
            chunk = p.stdout.read()

            if chunk:
                out += chunk
                quiet = time.time()
            else:
                time.sleep(0.05)

            prompts = out.count(b"kosmos>")

            if not poked and poke[0].encode() in out:
                poked = True
                poke[1]()
                quiet = time.time()

            if (sent < len(typed) and prompts > sent
                    and time.time() - quiet > 0.4
                    and (after is None or after.encode() in out)):
                p.stdin.write(typed[sent].encode() + b"\n")
                p.stdin.flush()
                sent += 1
                quiet = time.time()

            done = (prompts > len(typed)) if typed else (prompts > 0)

            if until is not None and until.encode() not in out:
                done = False

            if sent == len(typed) and done:
                # A moment more, so a line arriving just after the last
                # prompt is in the output rather than cut off.
                time.sleep(0.8)
                out += p.stdout.read() or b""
                break
    finally:
        p.kill()
        p.wait()

    return out.decode("utf-8", "replace")


#
# **The sound the machine made, read back off the wire.**
#
# Everything else in this file is a string the machine printed, which is the
# machine's own account of itself. Audio is the one subsystem where that is
# not enough: a driver that programs the controller wrongly prints exactly
# what a working one prints, and the whole of the difference is in bytes
# nobody in the guest ever sees again.
#
# So QEMU's `wav` backend writes what it was handed to a file, and this
# reads it. 440 Hz for a third of a second, and silence on either side -
# which is three separate claims about the driver:
#
#   - the samples arrived at all, and in the right format, since a wrong
#     sample rate or channel count reads as the wrong pitch rather than as
#     an error;
#   - they arrived *once*, so the cyclic buffer is not repeating a period
#     it has already played, which is what an HDA ring does when nobody
#     zeroes a period behind the read pointer;
#   - and the silence before and after is real silence, which is the same
#     claim from the other side.
#
# Killing QEMU leaves the header's length fields stale - it writes those on
# a clean exit - so the samples are read from the fixed 44-byte offset
# rather than from the header. Everything that matters is in the data.
#
WAV_HEADER = 44
TONE_HZ = 440
TONE_MS = 333


def tone(path):
    """(milliseconds, hertz, stray) of the loudest run in a captured WAV."""
    with open(path, "rb") as f:
        data = f.read()[WAV_HEADER:]

    frames = len(data) // 4
    left = [struct.unpack_from("<h", data, i * 4)[0] for i in range(frames)]

    live = [i for i, v in enumerate(left) if v != 0]

    if not live:
        return 0, 0, 0

    first, last = live[0], live[-1]
    segment = left[first:last + 1]

    crossings = sum(1 for i in range(1, len(segment))
                    if (segment[i - 1] < 0) != (segment[i] < 0))

    seconds = len(segment) / 44100.0

    # Samples outside the run: silence that is not silent, which is a period
    # played twice or a buffer that was never cleared.
    stray = len(live) - sum(1 for v in segment if v != 0)

    return int(seconds * 1000), int(crossings / 2 / seconds), stray


def storage(image, check):
    """Boots with an NVMe drive, writes a file, reboots, and reads it back.

    **The only disk on this QEMU line is the NVMe one**, which is what makes
    this a test of `hal/pc/nvme.c` rather than of the filesystem: there is no
    virtio-blk to fall back to, so a file that comes back after a reboot came
    back through an admin queue, an identify, a created I/O queue, a write
    command and a read command, and every field offset in all of them.

    `nvme.c` says in as many words that a driver which merely *initialises*
    proves almost nothing, and that the field offsets are the part to
    distrust because they were written from knowledge of the specification
    rather than from a copy of it. This is the test it names: bytes in, a
    reboot, and the same bytes out. A wrong offset anywhere on that path
    cannot produce them.

    The reboot is a kill rather than a shutdown, deliberately - it is what
    `run_disk.py` does on the other board, and the journal is supposed to
    survive exactly that.
    """
    disk = scratch.path("x86-nvme.img")

    with open(disk, "wb") as handle:
        handle.truncate(64 * 1024 * 1024)

    extra = ("-drive", "file=%s,format=raw,if=none,id=nvme0" % disk,
             "-device", "nvme,drive=nvme0,serial=kosmos")

    # QEMU's own record of each time the controller is started and stopped,
    # in a file of its own, for the check after this boot.
    started = os.path.join(scratch.directory("nvme-trace"),
                           "starts")

    first = boot(image, None, 90.0,
                 extra=extra + ("-trace", "pci_nvme_mmio_start_success",
                                "-trace", "pci_nvme_mmio_stopped",
                                "-trace", "pci_nvme_write",
                                "-trace", "pci_nvme_flush_ns",
                                "-D", started),
                 typed=(
                     "diskinfo",
                     "mkfs --yes",
                     "save notes.txt written before the reboot",
                     "diskinfo",
                 ))

    if first is None:
        check(False, "the machine would not boot with an NVMe drive")
        return

    check("sectors" in first,
          "`diskinfo` said nothing about sectors, so the NVMe namespace was "
          "never identified: "
          + next((l.strip() for l in first.splitlines() if "disk" in l),
                 "nothing was said about a disk at all"))

    check("Formatted" in first,
          "`mkfs` did not report formatting, so writing to the drive failed")

    check("saved notes.txt" in first,
          "`save` did not report writing the file")

    #
    # **And the controller started once by the kernel**, however many times
    # the disk was asked about. Every `sys.disk()` used to start it again -
    # `diskinfo` reads `/Home/.super`, and the server answering asks the
    # kernel about the disk - and QEMU counted ten starts in a boot that ran
    # `diskinfo` three times. Nothing broke, because nothing was in flight
    # when it happened; the kernel now starts it at boot and keeps what it
    # found.
    #
    # **The firmware starts it first**, and the first run of this check
    # counted that as a second start: SeaBIOS brings the drive up to look for
    # something to boot, and leaves it running. The kernel's start begins by
    # stopping it - `nvme_init` clears the enable bit before it sets it - so
    # a start before the first stop is the firmware's, and every start after
    # it is the kernel's.
    #
    try:
        with open(started) as handle:
            traced = handle.read()
    except OSError:
        traced = ""

    stopped = traced.find("pci_nvme_mmio_stopped")
    starts = (traced[stopped:].count("pci_nvme_mmio_start_success")
              if stopped >= 0 else 0)

    check(stopped >= 0 and starts == 1,
          "QEMU saw the kernel start the NVMe controller %d times in one boot "
          "that asked about the disk four times%s; it is meant to start it "
          "once and keep what it found"
          % (starts, "" if stopped >= 0 else
             ", and never saw it stopped, so no start of the kernel's could "
             "be told from the firmware's"))

    # The journal's order at the drive. Its header is written twice for each
    # commit: a flush comes between the commit and the blocks it covers, and
    # another between those blocks and the header that marks it done.
    with open(disk, "rb") as handle:
        journal = struct.unpack("<I", handle.read(36)[32:])[0] * 8

    seen = ""

    for line in traced.splitlines():
        at = re.search(r"pci_nvme_write .* lba 0x([0-9a-f]+)", line)

        if "pci_nvme_flush_ns" in line:
            seen += "F"
        elif at:
            seen += "H" if int(at.group(1), 16) == journal else "w"

    commits = re.findall(r"HF+w+F+H", seen)

    check(len(commits) >= 2 and seen.count("H") <= 2 * len(commits) + 2,
          "the drive was not flushed around the journal's commits: %d whole of %d headers, "
          "in %s" % (len(commits), seen.count("H"), seen[-200:]))

    second = boot(image, None, 90.0, extra=extra,
                  typed=("cat /Home/notes.txt",))

    if second is None:
        check(False, "the machine would not boot the second time")
        return

    check("written before the reboot" in second,
          "the file written over NVMe was not there after a reboot, so the "
          "writes never reached the drive - which a driver that formats and "
          "reads back its own cache looks exactly like")


def qemu_usb(extra):
    """What QEMU itself says is on its USB buses, given these devices.

    A second QEMU with the same `-device` lines, `-S` so it never runs an
    instruction, asked `info usb` over its monitor and killed. `info usb`
    describes QEMU's device model, not the guest, so this is an answer that
    owes nothing to Kosmos - which is the point of asking it.

    Product and speed, and not the port: QEMU numbers its buses' ports
    itself, and the controller puts USB 3 ports first, so the keyboard QEMU
    calls port 1 is the controller's port 5.
    """
    work = scratch.directory("infousb")
    path = os.path.join(work, "monitor")
    cmd = [QEMU, "-fw_cfg", "name=opt/kosmos/bar,string=top", "-fw_cfg", "name=opt/kosmos/look,string=endeavour", "-fw_cfg", "name=opt/kosmos/shadow,string=off", "-fw_cfg", "name=opt/kosmos/lock,string=none", "-fw_cfg", "name=opt/kosmos/chat,string=off", "-fw_cfg", "name=opt/kosmos/timeserver,string=off", "-M", "q35", "-m", "512M", "-S", "-no-reboot",
           "-display", "none", "-serial", "none",
           "-monitor", "unix:%s,server,nowait" % path] + list(extra)

    proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL)
    said = ""

    try:
        monitor = Monitor(path)
        said = monitor.ask("info usb", quiet=0.5)
        monitor.close()
    except RuntimeError:
        pass
    finally:
        proc.kill()
        proc.wait()

    return re.findall(r"Device \S+, Port \S+, Speed ([\d.]+) Mb/s, "
                      r"Product ([^\r\n]+)", said)


def qemu_pci(extra):
    """Every PCI function QEMU itself has, given these devices, as
    `vendor:device` strings - from `info pci` on a second QEMU, as `qemu_usb`
    asks `info usb`.

    **Asked once its firmware has run, and not before.** The bus behind a
    bridge is numbered by the firmware, which writes the number into the
    bridge as it enumerates, and QEMU's `info pci` walks the buses by those
    numbers - so a machine stopped before its first instruction lists nothing
    behind a root port. The first run of `machine_report` asked that one and
    was told the drive did not exist. SeaBIOS numbers the buses within a
    second, and then looks for something to boot, of which there is none.
    """
    work = scratch.directory("infopci")
    path = os.path.join(work, "monitor")
    cmd = [QEMU] + ARGS + ["-S", "-serial", "none",
                           "-monitor", "unix:%s,server,nowait" % path] \
        + list(extra)

    proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL)
    said = ""

    try:
        monitor = Monitor(path)
        monitor.ask("cont", quiet=0.3)
        time.sleep(3.0)
        said = monitor.ask("info pci", quiet=0.5)
        monitor.close()
    except RuntimeError:
        pass
    finally:
        proc.kill()
        proc.wait()

    return re.findall(r"PCI device ([0-9a-f]{4}:[0-9a-f]{4})", said)


def qemu_binary():
    """The bytes of the QEMU this runs, or None: strings a device model
    carries are in it, which makes it a source for them that owes nothing
    to Kosmos."""
    for folder in os.environ.get("PATH", "").split(os.pathsep):
        path = os.path.join(folder, QEMU)

        if os.path.isfile(path):
            with open(path, "rb") as handle:
                return handle.read()

    return None


# `info usb`'s rates as the controller names them (xHCI 1.2, Table 7-13).
QEMU_SPEEDS = {"1.5": "Low-speed", "12": "Full-speed", "480": "High-speed",
               "5000": "SuperSpeed", "10000": "SuperSpeedPlus"}


def stick_with_gpt(path):
    """A 16 MB stick laid out as `mkusb_image.py` lays out a real one: a
    protective MBR, a GPT at both ends, and one partition of zeros between
    them, so step 5a has a header to find at block 1 and its backup at the
    last block. Its size in blocks is returned."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import mkusb_image

    blocks = 16 * 1024 * 1024 // mkusb_image.SECTOR
    partition = path + ".partition"

    # write_gpt puts 34 blocks before the partition and 33 after it.
    with open(partition, "wb") as handle:
        handle.truncate((blocks - 67) * mkusb_image.SECTOR)

    try:
        size = mkusb_image.write_gpt(path, partition,
                                     (blocks - 67) * mkusb_image.SECTOR)
    finally:
        os.unlink(partition)

    return size // mkusb_image.SECTOR


def usb(image, check):
    """Two xHCI controllers, a USB stick on the second, a keyboard on the
    first, and what the driver in `user/servers/xhci.c` says it found and
    what the devices said they are.

    **Two controllers, because the index is the part one cannot test.** A
    driver that always asked for the first would find a controller, take it,
    reset it and read its ports perfectly - and on a laptop with two it would
    never see the other. With the stick on the second, that driver reports
    nothing plugged in anywhere, and the check says so by name.

    **Step one** is the controllers found by class, taken from the firmware
    where there is firmware, reset, and their ports read. **The firmware
    handoff is the one path QEMU cannot reach**: its controller has no
    legacy-support capability, and the driver says that rather than claiming
    a handoff it never made.

    **Step two** is each controller given its rings and its interrupter and
    started; a No-Op command answered on the event ring **by interrupt** -
    the first MSI to reach a process on x86, which is why "found by looking"
    fails here rather than passing quietly; the keyboard's USB 2 port reset,
    after which, and only after which, its speed is named; and both devices
    given a slot and an address and asked for their descriptors.

    **And every 64-bit register written low half first and high half
    second** (xHCI 1.2 5.1), read out of QEMU's own trace of the writes the
    controllers were given. QEMU acts on ERDP's low half, so nothing it does
    can show the order; the driver wrote ERDP high half first from 0.10.54,
    and on the ThinkPad that fits every naming step taking a second and a
    mouse read only when a deadline came round.

    **What the devices say is compared with what QEMU says**, from a second
    QEMU's monitor, as product and speed. The keyboard is high-speed - 480 Mb/s
    - which this docstring once had as full-speed.

    **Step four is bytes each way on the stick's bulk endpoints**: its
    configuration read as SCSI over Bulk-Only, both endpoints given to the
    controller, and one command carried through them - INQUIRY, 31 bytes out,
    36 in and a 13-byte status - which QEMU's stick answers from
    `hw/scsi/scsi-disk.c` as "QEMU", "QEMU HARDDISK", a direct-access device.
    It is at SuperSpeed here, on the second controller's USB 3 port, so its
    endpoints are 1024 bytes a packet in bursts of 16 (`hw/usb/dev-storage.c`).

    **Step 5a is the stick's size and its first blocks**: TEST UNIT READY until
    it is ready, READ CAPACITY (10), and READ (10) of block 1 and of the last
    block - where the stick, laid out by `mkusb_image.write_gpt` as a real one
    is, holds a GPT header and its backup. Each header is held to its CRC and
    to the block it says it is at, so a read of the wrong block fails.

    **Step 5b is a stick recovered.** QEMU's stick stalls nothing a driver
    sends it well, so this machine is started with
    `opt/kosmos/stickfault=signature`: the driver sends the first wrapper with
    a wrong signature, the stick stalls it, and the driver has to say so, run
    Reset Recovery and send INQUIRY again - and everything after that, the
    size and the partition table, comes from a stick that was recovered.
    """
    stick = scratch.path("x86-usb-stick.img")
    stick_blocks = stick_with_gpt(stick)

    extra = ("-device", "qemu-xhci,id=usb0",
             "-device", "qemu-xhci,id=usb1",
             "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
             "-device", "usb-storage,bus=usb1.0,drive=stick",
             "-device", "usb-kbd,bus=usb0.0")

    # QEMU's trace of what the controllers were written, in a file of its
    # own: on the serial line its lines would land inside the driver's.
    traced = os.path.join(scratch.directory("xhci-trace"),
                          "writes")

    # The closing line, whatever it counts: "devices named" is never printed
    # by a run that names one device, which then waited out the timeout.
    out = boot(image, None, 90.0,
               extra=extra + ("-fw_cfg",
                              "name=opt/kosmos/stickfault,string=signature",
                              "-trace", "usb_xhci_oper_write",
                              "-trace", "usb_xhci_runtime_write",
                              "-D", traced),
               until="plugged in, ")

    if out is None:
        check(False, "the machine would not boot with two xHCI controllers")
        return

    said = [l[l.index("xhci:"):].strip()
            for l in out.replace("\r", "").splitlines() if "xhci:" in l]
    shown = "\n    ".join(said) or "(the driver said nothing)"
    at = r"([0-9a-f]{2}:[0-9a-f]{2}\.[0-7])"

    found = re.findall(r"xhci: " + at + r", version (\d+\.\d+), "
                       r"(\d+) ports, (\d+) slots", out)

    check(len(found) == 2 and found[0][0] != found[1][0],
          "the driver did not report two different xHCI controllers:\n    "
          + shown)

    # Step two's start: both running, each with its interrupt claimed.
    running = re.findall(r"xhci: " + at + r" runs: contexts of (\d+) bytes, "
                         r"(\d+) scratchpad pages?, (\d+) slots enabled, "
                         r"interrupt (\d+)(?! not claimed)", out)

    check(len(running) == 2,
          "the driver did not start both controllers with an interrupt "
          "claimed:\n    " + shown)

    #
    # **Which controller it is, from the board.** `hal_device.id`, the PCI
    # vendor and device, carried by the kernel's `dev_info` to the driver -
    # which schedules a camera's intervals by Frame ID on QEMU's xHCI
    # alone, because QEMU paces Start ASAP TDs at a timer tick (`usb.md`
    # §11, 24 September). Both of these are QEMU's, 1b36:000d.
    #
    theirs = re.findall(r"xhci: " + at + r" is QEMU's \(1b36:000d\): a "
                        r"camera's intervals go by Frame ID", out)

    check(len(theirs) == 2,
          "the driver was not told both controllers are QEMU's (1b36:000d) "
          "- the board's PCI identity did not reach it:\n    " + shown)

    answered = re.findall(r"xhci: " + at + r" answered a No-Op command on "
                          r"its event ring, by interrupt", out)

    check(len(answered) == 2,
          "a No-Op command was not answered by interrupt on both controllers"
          " - \"found by looking\" means the rings work and no interrupt "
          "reached the driver:\n    " + shown)

    ports = re.findall(r"xhci: " + at + r" port (\d+), USB (\d): a (\S+) "
                       r"device \(speed ID (\d+)\)(, after its reset)?", out)

    check(len(ports) == 2,
          "the driver did not report exactly two devices plugged in:\n    "
          + shown)

    # A speed on a USB 2 port only once the port has been reset (Table 5-27).
    check(all(usb_major != "2" or reset for _, _, usb_major, _, _, reset
              in ports),
          "a speed was named on a USB 2 port that had not been reset, where "
          "the field is invalid:\n    " + shown)

    if len(found) == 2:
        check(re.search(r"xhci: %s port \d+, USB 2: a High-speed device "
                        r"\(speed ID 3\), after its reset"
                        % re.escape(found[0][0]), out) is not None,
              "the keyboard on the first controller, %s, was not reported as a "
              "high-speed device after its port's reset:\n    "
              % found[0][0] + shown)

    devices = re.findall(r"xhci: " + at + r" port (\d+): ([0-9a-f]{4}):"
                         r"([0-9a-f]{4}), USB (\d+\.\d), class (\d+), "
                         r"\"([^\"]*)\"", out)

    check(len(devices) == 2,
          "the driver did not read two devices' descriptors and product "
          "strings:\n    " + shown)

    # `info usb`'s "Product" is QEMU's name for the device model, and for the
    # stick that is not its string descriptor - "QEMU USB MSD" against the
    # "QEMU USB HARDDRIVE" the stick itself says, which the first run of this
    # check found. So the speeds are compared with `info usb`, and each
    # product string must be one the emulator itself carries.
    speed_of = {(a, p): s for a, p, _, s, _, _ in ports}
    from_driver = sorted(speed_of.get((a, p), "?")
                         for a, p, _, _, _, _, _ in devices)
    from_qemu = sorted(QEMU_SPEEDS.get(rate, rate + " Mb/s")
                       for rate, _ in qemu_usb(extra))

    check(len(from_qemu) == 2,
          "QEMU's own monitor did not list the two devices to compare "
          "with: %r" % (from_qemu,))

    check(from_driver == from_qemu,
          "the devices' speeds are not the ones QEMU says it attached "
          "them at:\n    driver: %r\n    QEMU:   %r" % (from_driver, from_qemu))

    carried = qemu_binary()
    named = [name for _, _, _, _, _, _, name in devices]

    check(carried is not None and named
          and all(name.encode() in carried for name in named),
          "a product string the driver read is not one the QEMU binary "
          "carries: %r" % (named,))

    # Step four: the stick's bulk endpoints, and INQUIRY through them.
    bulk = re.search(r"xhci: " + at + r" port \d+: a stick: SCSI over "
                     r"Bulk-Only, bulk IN endpoint (\d+) and OUT endpoint "
                     r"(\d+), up to (\d+) bytes a packet in bursts of (\d+)",
                     out)
    inquiry = re.search(r"xhci: " + at + r" port \d+: the stick says it is "
                        r"\"([^\"]*)\" \"([^\"]*)\", revision "
                        r"\"([^\"]*)\", device type (\d+)", out)

    check(bulk is not None and bulk.group(2, 3, 4, 5) == ("1", "2", "1024",
                                                          "16"),
          "the stick's bulk endpoints were not given to the controller as QEMU "
          "declares them - IN 1 and OUT 2, 1024 bytes a packet in bursts of "
          "16:\n    " + shown)

    check(inquiry is not None
          and inquiry.group(2, 3, 5) == ("QEMU", "QEMU HARDDISK", "0"),
          "the stick did not answer INQUIRY through its bulk endpoints as "
          "QEMU's disk does - \"QEMU\", \"QEMU HARDDISK\", device type "
          "0:\n    " + shown)

    # Step 5a: the stick's size, then a GPT header at block 1 and its backup
    # at the last block, through READ CAPACITY (10) and READ (10).
    capacity = re.search(r"xhci: " + at + r" port \d+: the stick holds (\d+) "
                         r"blocks of (\d+) bytes", out)
    table = re.search(r"xhci: " + at + r" port \d+: block 1 holds (a|no) GUID "
                      r"partition table's header, and block (\d+) (its|no) "
                      r"backup", out)

    check(capacity is not None
          and capacity.group(2, 3) == (str(stick_blocks), "512"),
          "the stick did not say it holds %d blocks of 512 bytes, which READ "
          "CAPACITY (10) should find in its 16 MB:\n    " % stick_blocks
          + shown)

    check(table is not None
          and table.group(2, 3, 4) == ("a", str(stick_blocks - 1), "its"),
          "READ (10) did not find the stick's GPT header at block 1 and its "
          "backup at block %d, where `mkusb_image.write_gpt` put them:\n    "
          % (stick_blocks - 1) + shown)

    # Step 5b: the first wrapper spoiled, the stall it earns, Reset Recovery,
    # and INQUIRY sent again - after which every stick line above came from a
    # stick that was recovered.
    spoiled = re.search(r"xhci: " + at + r" port \d+: its first command goes "
                        r"out with a wrong signature", out)
    recovered = re.search(r"xhci: " + at + r" port \d+: the INQUIRY's command "
                          r"failed: Stall Error \(6\), so the stick is reset"
                          r".*?xhci: " + at + r" port \d+: the stick is "
                          r"reset, and the INQUIRY sent again", out, re.S)

    check(spoiled is not None,
          "the driver did not say it spoiled the stick's first command, so "
          "opt/kosmos/stickfault never reached it and nothing was "
          "recovered:\n    " + shown)

    check(recovered is not None,
          "the stick's stall on a wrong signature was not met with Reset "
          "Recovery and INQUIRY sent again:\n    " + shown)

    if len(found) == 2:
        stick_on = [a for a, _, usb_major, _, _, _ in ports
                    if usb_major == "3"]

        check(stick_on == [found[1][0]],
              "the stick is on the second controller, %s, and the driver "
              "named it on %r - which is what asking for the first "
              "controller twice looks like" % (found[1][0], stick_on))

    check(re.search(r"xhci: 2 controllers \([0-9a-f]{2}:[0-9a-f]{2}\.[0-7], "
                    r"[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]\), 2 ports with something "
                    r"plugged in, 2 devices named", out) is not None,
          "the driver's closing line is not what two controllers, a stick "
          "and a keyboard should give:\n    " + shown)

    #
    # **The 64-bit registers, low half first** (5.1): CRCR and DCBAAP among
    # the operational registers, ERSTBA and ERDP among interrupter 0's.
    #
    # QEMU's firmware drives the controllers before Kosmos does and writes
    # the same registers, so the writes looked at start from the driver's
    # own CONFIG - the slots its line says it enabled, where SeaBIOS enables
    # every slot there is. Everything after that is the driver's: it is one
    # thread, and nothing else in the machine writes a controller.
    #
    wrote = []

    try:
        with open(traced) as handle:
            wrote = re.findall(r"usb_xhci_(oper|runtime)_write off "
                               r"0x([0-9a-f]+), val 0x([0-9a-f]+)",
                               handle.read())
    except OSError:
        pass

    wrote = [(kind, int(off, 16), int(val, 16)) for kind, off, val in wrote]
    halves = {("oper", 0x18): "CRCR", ("oper", 0x30): "DCBAAP",
              ("runtime", 0x30): "ERSTBA", ("runtime", 0x38): "ERDP"}
    slots = int(running[0][3]) if running else -1
    first = next((i for i, (kind, off, val) in enumerate(wrote)
                  if (kind, off) == ("oper", 0x38) and val == slots), None)
    counted = {}
    wrong = []

    for i in range(len(wrote) if first is None else first, len(wrote)):
        kind, off, _ = wrote[i]

        if (kind, off) in halves:
            name = halves[(kind, off)]
            counted[name] = counted.get(name, 0) + 1

            if i + 1 >= len(wrote) or wrote[i + 1][:2] != (kind, off + 4):
                wrong.append("%s's low half with no high half after it"
                             % name)
        elif (kind, off - 4) in halves and wrote[i - 1][:2] != (kind, off - 4):
            wrong.append("%s's high half before its low half"
                         % halves[(kind, off - 4)])

    if first is None:
        why = "no CONFIG write of %d slots to start from" % slots
    elif wrong:
        why = "the order broken in %d places, the first %s" % (len(wrong),
                                                                wrong[0])
    else:
        why = "only %s written" % ", ".join(sorted(counted))

    check(first is not None and len(counted) == 4 and not wrong,
          "the driver did not write every 64-bit register low half first and "
          "high half second (xHCI 1.2 5.1), in QEMU's trace of %d writes: %s"
          % (len(wrote), why))


MEGA = 1024 * 1024


def usb_blocks(image, check):
    """**USB step 5d: the block protocol, from a program at the prompt.**

    A stick laid out by `mkusb_image.write_gpt`, on the second controller.
    Once the driver has read that stick's partition table itself, `sticks`
    asks the driver for it through `/Devices/blocks`: each unit's size and names,
    the header at block 1, and the entries it points to - which have to be
    the partition `write_gpt` wrote, read through a region the program handed
    over. Then a read of one block past the last, by a two-line program
    written to `/Temporary` and run by its file - the prompt's own Lua has no
    `use`, which is a program's - and the driver has to refuse it by name
    rather than send it to the stick.

    And a write and a flush sent on `/Devices/blocks` by a program, the same way:
    both refused as read only (USB step 5e), because the endpoint that writes
    is the disk server's alone. A write that got through would land on this
    check's own stick, which is thrown away.
    """
    stick = scratch.path("x86-usb-blocks.img")
    blocks = stick_with_gpt(stick)

    # **A whole megabyte in one read, and the right one** (`testing.md`
    # 18.371): bytes no two places share, from the second megabyte on, and
    # a read of 2048 blocks from there - one SCSI command, a chain of TRBs
    # each inside a 64 KB boundary - sampled either side of every boundary.
    def pattern(at):
        return (at * 7 + at // 4096 + at // 65536 * 13) % 251

    with open(stick, "r+b") as f:
        f.seek(MEGA)
        f.write(bytes(pattern(MEGA + i) for i in range(MEGA)))

    samples = sorted({0, 1, MEGA - 1} | {k * 65536 + d for k in range(1, 16)
                                         for d in (-1, 0)} | {126975, 126976})

    extra = ("-device", "qemu-xhci,id=usb0",
             "-device", "qemu-xhci,id=usb1",
             "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
             "-device", "usb-storage,bus=usb1.0,drive=stick")

    # `fs.raw` answers more than the reply, and `string.unpack`'s third
    # argument is where to start reading - so the reply is in parentheses.
    out = boot(image, None, 150.0,
               typed=("sticks",
                      'fs.write("/Temporary/past.lua", [[local r = '
                      'use("/Kosmos/Libraries/blocks.lua").open() print("past:", '
                      'r:read(0, %d, 1)) r:close()]])' % blocks,
                      "/Temporary/past.lua",
                      'fs.write("/Temporary/refused.lua", [[local r = '
                      'use("/Kosmos/Libraries/blocks.lua").open() local function ask(op) '
                      'return (string.unpack("<I4", (fs.raw("/Devices/blocks", '
                      'string.pack("<I4I4I8I4I4", op, 0, 0, 1, r.handle))))) '
                      'end print("refused:", ask(4), ask(6)) r:close()]])',
                      "/Temporary/refused.lua",
                      'fs.write("/Temporary/mega.lua", [[local r = '
                      'use("/Kosmos/Libraries/blocks.lua").open() '
                      'local b = r:read(0, %d, 2048) local s = {} '
                      'for _, at in ipairs({%s}) do s[#s + 1] = '
                      'tostring(b and b:byte(at + 1)) end '
                      'print("mega:", b and #b, table.concat(s, ",")) r:close()]])'
                      % (MEGA // 512, ",".join(str(a) for a in samples)),
                      "/Temporary/mega.lua"),
               extra=extra, after="its backup")

    if out is None:
        check(False, "the machine would not boot with a USB stick")
        return

    shown = "\n    ".join(l.strip() for l in out.splitlines()
                           if "unit " in l or "partition" in l
                           or "past:" in l or "refused:" in l
                           or "sticks:" in l)

    unit = re.search(r"unit 0: (\d+) blocks of (\d+) bytes, \"([^\"]*)\" "
                     r"\"([^\"]*)\"", out)

    check(unit is not None
          and unit.group(1, 2, 3, 4) == (str(blocks), "512", "QEMU",
                                         "QEMU HARDDISK"),
          "`sticks` did not say, through /Devices/blocks, that unit 0 is %d "
          "blocks of 512 bytes, \"QEMU\" \"QEMU HARDDISK\":\n    %s"
          % (blocks, shown))

    part = re.search(r"partition 1: \"KOSMOS\", blocks 34 to (\d+), type "
                     r"C12A7328-F81F-11D2-BA4B-00A0C93EC93B", out)

    check(part is not None and part.group(1) == str(blocks - 34),
          "`sticks` did not read, through the driver, the partition "
          "`write_gpt` wrote - \"KOSMOS\", blocks 34 to %d, an EFI system "
          "partition:\n    %s" % (blocks - 34, shown))

    check("past:\tnil\tthat block is past the last" in out,
          "a read of block %d, one past the last, was not refused by the "
          "driver as past the last:\n    %s" % (blocks, shown))

    mega = re.search(r"mega:\t(\d+)\t([0-9,nil]+)", out)
    wanted = ",".join(str(pattern(MEGA + a)) for a in samples)
    check(mega is not None and mega.group(1) == str(MEGA) and mega.group(2) == wanted,
          "a 1 MB read in one command - TRBs chained across sixteen 64 KB "
          "boundaries - did not bring back the megabyte that is there: %r"
          % (mega.group(0) if mega else "nothing said"))

    # BLOCK_OP_WRITE and BLOCK_OP_FLUSH, each answered BLOCK_ERR_READ_ONLY.
    check("refused:\t7\t7" in out,
          "a write and a flush sent on /Devices/blocks were not both refused as "
          "read only, error 7:\n    %s" % shown)


def usb_diskbench(image, check):
    """**Disk Benchmark on a USB stick's blocks** (storage at full speed).

    The stick `usb_blocks` reads, with `diskbench` pointed at it: listed as
    unit 0 by its names; its two read rows measured through `/Devices/blocks` -
    sequential in the largest reads one USB transfer moves, random in 4 KB -
    and both write rows refused by the program itself, because a drive's raw
    blocks are never written. The numbers are QEMU's. What this holds is that
    they arrive, and that the stick is byte for byte what it was.
    """
    import hashlib

    stick = scratch.path("x86-usb-diskbench.img")
    stick_with_gpt(stick)

    with open(stick, "rb") as f:
        before = hashlib.sha256(f.read()).hexdigest()

    extra = ("-device", "qemu-xhci,id=usb0",
             "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
             "-device", "usb-storage,bus=usb0.0,drive=stick")

    out = boot(image, None, 180.0, typed=("diskbench", "diskbench usb 0 1 1"),
               extra=extra, after="its backup")

    if out is None:
        check(False, "the machine would not boot with a USB stick for diskbench")
        return

    lines = out.splitlines()
    shown = "\n    ".join(l.rstrip() for l in lines
                           if "usb 0" in l or " x1" in l or " x8" in l
                           or " x32" in l or "KB reads" in l
                           or "diskbench" in l)

    def row(start):
        return next((l for l in lines if l.startswith(start)), "")

    never = "never: a drive's blocks are not written"
    seq = row("sequential 1 MB x1")
    rnd = row("random 4 KB x1")

    check(re.search(r"usb 0: QEMU QEMU HARDDISK", out) is not None,
          "`diskbench` did not list the stick as usb 0, by the names it "
          "answers INQUIRY with:\n    " + shown)

    speeds = re.findall(r"(\d+\.\d) MB/s", seq)

    check(len(speeds) == 1 and float(speeds[0]) > 0 and never in seq,
          "sequential 1 MB x1 on the stick did not read at a speed above zero "
          "and refuse to write: %r" % seq)

    iops = re.search(r"(\d+) IOPS", rnd)

    check(iops is not None and int(iops.group(1)) > 0 and never in rnd,
          "random 4 KB x1 on the stick did not read a number of IOPS above "
          "zero and refuse to write: %r" % rnd)

    # **And no request waits for the driver's deadline.** `/Devices/blocks` was not
    # on the USB driver's wait, so every read there waited out its 50 ms: 17
    # IOPS, the ThinkPad's own number, where `/Home` on the same stick model
    # read 938. At 200 a request is answered on its own clock rather than the
    # driver's; past that, QEMU's numbers say nothing.
    check(iops is not None and int(iops.group(1)) >= 200,
          "random 4 KB reads on the stick's blocks came at %s IOPS - a request "
          "on /Devices/blocks is waiting for the USB driver's 50 ms deadline: %r"
          % (iops.group(1) if iops else "no", rnd))

    check("in 1024 KB reads, the most one USB read moves" in out,
          "`diskbench` did not say its sequential reads are 1 MB, the most "
          "one USB read moves:\n    " + shown)

    with open(stick, "rb") as f:
        after = hashlib.sha256(f.read()).hexdigest()

    check(before == after,
          "the stick changed while `diskbench` measured it, and a drive's "
          "blocks are never written")


# The Kosmos partition's type (USB step 5e), as `user/init/init.lua` has it.
# Three copies: this one, `tools/mkusb_image.py`'s, which `stick_with_home`
# holds to this, and `init.lua`'s, which every check that boots a stick holds
# to both. A stick laid out with a different one is a `/Home` never found.
KOSMOS_PARTITION = "8A9DC8A8-83CF-4F7F-962B-43157A68F14A"


def stick_with_home(path, megabytes=16, unique=None):
    """A stick laid out as USB step 5 lays one out: a protective MBR, a GPT at
    both ends, an EFI system partition, and a Kosmos partition after it - left
    blank, because the disk server formats a blank disk the first time it is
    asked, and that is part of what is being checked. Answers the Kosmos
    partition's first and last block.

    `unique` is the Kosmos partition's own GUID, as text, for a check that
    names it as the loader will; otherwise every GUID is a random one."""
    import struct
    import uuid
    import zlib

    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import mkusb_image

    assert mkusb_image.KOSMOS_TYPE_GUID == KOSMOS_PARTITION, \
        "tools/mkusb_image.py and tools/run_x86.py name different Kosmos types"

    sector = mkusb_image.SECTOR
    total = megabytes * 1024 * 1024 // sector
    esp = (2048, 4095)
    home = (4096, total - 34)

    entries = bytearray(128 * 128)

    def entry(i, type_guid, span, name, own=None):
        at = i * 128
        entries[at:at + 16] = mkusb_image.guid_bytes(type_guid)
        entries[at + 16:at + 32] = (uuid.UUID(own) if own
                                    else uuid.uuid4()).bytes_le
        entries[at + 32:at + 48] = struct.pack("<QQ", span[0], span[1])
        label = name.encode("utf-16-le")
        entries[at + 56:at + 128] = label + b"\0" * (72 - len(label))

    entry(0, mkusb_image.ESP_TYPE_GUID, esp, "EFI")
    entry(1, KOSMOS_PARTITION, home, "KOSMOS HOME", unique)

    entries_crc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF
    disk_guid = uuid.uuid4().bytes_le

    def header(mine, other, entries_at):
        h = bytearray(92)
        h[0:8] = b"EFI PART"
        h[8:16] = struct.pack("<II", 0x00010000, 92)
        h[24:56] = struct.pack("<QQQQ", mine, other, 34, total - 34)
        h[56:72] = disk_guid
        h[72:92] = struct.pack("<QIII", entries_at, 128, 128, entries_crc)
        h[16:20] = struct.pack("<I", zlib.crc32(bytes(h)) & 0xFFFFFFFF)
        return bytes(h) + b"\0" * (sector - 92)

    with open(path, "wb") as f:
        f.truncate(total * sector)

        mbr = bytearray(sector)
        mbr[446:462] = struct.pack("<BBBBBBBBII", 0, 0, 2, 0, 0xEE, 0xFF,
                                   0xFF, 0xFF, 1, total - 1)
        mbr[510:512] = b"\x55\xAA"
        f.write(mbr)

        f.seek(1 * sector)
        f.write(header(1, total - 1, 2))
        f.seek(2 * sector)
        f.write(bytes(entries))
        f.seek((total - 33) * sector)
        f.write(bytes(entries))
        f.seek((total - 1) * sector)
        f.write(header(total - 1, 1, total - 33))

    return home


def usb_exfat(image, check):
    """**USB step 6f: a stick of exFAT, at `/Drives`.**

    A stick this Mac's own exFAT made and filled (`tools/exfatstick.py`),
    in the MBR partition of type 0x07 a stick from a shop has, attached over
    xHCI. What each check is for:

      - **the name is `TRAVEL`**, which exFAT keeps in a Volume Label entry
        in the root directory rather than in the boot sector - a reader that
        never walked the root would call it Untitled;
      - **its filesystem is exFAT**, and its **free space** is the bytes
        macOS counted, exactly: the allocation bitmap counted out, one bit a
        cluster, rather than a hint;
      - **its id is its VolumeSerialNumber**, as FAT's is its BS_VolID;
      - **hello.txt and Italy/roma.txt**, a file and a path one down;
      - **the 4 MB film**, read whole and into a region, its every byte -
        a file macOS wrote with NoFatChain, whose clusters the table says
        nothing about, so a reader that followed the table would stop at
        the first;
      - **spread.bin**, grown after another file was written behind it, so
        its clusters are chained in the table;
      - **extended.bin**, written for a thousand bytes and extended to
        200000: what is past its ValidDataLength reads as zeros.
    """
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import hashlib
    import exfatstick

    if not exfatstick.available():
        print("SKIP: the exFAT phase, because hdiutil is macOS's.")
        return

    stick = scratch.path("x86-exfat-stick.img")
    want_id, want_free = exfatstick.build(stick)

    extra = ("-device", "qemu-xhci,id=usb0",
             "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
             "-device", "usb-storage,bus=usb0.0,drive=stick")

    # Programs written to /Temporary and run, as `usb_drives` does: a line
    # typed at the prompt is cut at about a kilobyte, and has no `use`.
    listing = (
        'local names = fs.list("/Drives") '
        'print("exfat" .. ": volumes " .. table.concat(names or {}, ",")) '
        'local top = fs.list("/Drives/TRAVEL") '
        'print("exfat" .. ": top " .. table.concat(top or {}, "|")) '
        'print("exfat" .. ": hello " .. tostring(fs.read("/Drives/TRAVEL/hello.txt"))) '
        'print("exfat" .. ": roma " .. tostring(fs.read("/Drives/TRAVEL/Italy/roma.txt"))) '
        'local it = fs.getattr("/Drives/TRAVEL/Italy") '
        'local fi = fs.getattr("/Drives/TRAVEL/film.bin") '
        'print("exfat" .. ": kinds " .. tostring(it and it.kind) .. " " .. tostring(fi and fi.kind) '
        '.. " " .. tostring(fi and fi.size)) '
        'for _, v in ipairs(fs.volumes("/Drives") or {}) do '
        'print("exfat" .. ": volume " .. v.name .. " " .. tostring(v.filesystem) .. " " '
        '.. tostring(v.free) .. " " .. tostring(v.free_exact) .. " " .. tostring(v.id)) end'
    )
    sums = (
        'local crypto = use("/Kosmos/Kits/crypto") '
        'local whole = fs.read("/Drives/TRAVEL/film.bin") '
        'local region = sys.memory(1024) '
        'local n = fs.read_into("/Drives/TRAVEL/film.bin", region, 0, 4194304) '
        'local back = n and sys.region_read(region, 0, n) '
        'print("exfat" .. ": film " .. tostring(whole and #whole) .. " " '
        '.. (whole and crypto.sha256(whole) or "none") .. " " .. tostring(n) .. " " '
        '.. (back and crypto.sha256(back) or "none")) '
        'local sp = fs.read("/Drives/TRAVEL/spread.bin") '
        'print("exfat" .. ": spread " .. tostring(sp and #sp) .. " " .. (sp and crypto.sha256(sp) or "none")) '
        'local ex = fs.read("/Drives/TRAVEL/extended.bin") '
        'print("exfat" .. ": extended " .. tostring(ex and #ex) .. " " .. (ex and crypto.sha256(ex) or "none")) '
        'print("exfat" .. ": done")'
    )

    out = boot(image, None, 180.0,
               typed=("fs.write('/Temporary/e.lua', %r)" % listing,
                      "/Temporary/e.lua",
                      "fs.write('/Temporary/s.lua', %r)" % sums,
                      "/Temporary/s.lua"),
               extra=extra, after="watching for devices", until="exfat: done")

    if out is None:
        check(False, "the machine would not boot with an exFAT stick")
        return

    lines = [l.strip() for l in out.splitlines() if "exfat:" in l or "drives:" in l]
    shown = "\n    ".join(lines) or "(the drive server said nothing)"

    def said(prefix):
        return next((l for l in lines if l.startswith("exfat: " + prefix)), "")

    def sha(data):
        return hashlib.sha256(data).hexdigest()

    check("TRAVEL" in said("volumes").split(" ")[-1].split(","),
          "/Drives did not list the stick under its label TRAVEL, from the root "
          "directory's Volume Label entry:\n    " + shown)
    volume = re.search(r"exfat: volume TRAVEL (\S+) (\S+) (\S+) (\S+)", out)
    check(volume is not None and volume.group(1) == "exFAT",
          "the stick's filesystem was not exFAT: %r" % (volume.group(0) if volume else shown))
    check(volume is not None and volume.group(2) == str(want_free) and volume.group(3) == "true",
          "the stick's free space was not the %d bytes macOS counted, exactly: %r"
          % (want_free, volume.group(0) if volume else None))
    check(volume is not None and volume.group(4) == want_id,
          "the stick's id was not its VolumeSerialNumber %s: %r"
          % (want_id, volume.group(0) if volume else None))

    top = said("top")
    check(all(n in top.split(" ", 2)[-1].split("|") for n in
              ("hello.txt", "Italy", "film.bin", "spread.bin", "extended.bin")),
          "a listing of the volume did not hold its five entries:\n    " + shown)
    check("Kosmos reads exFAT." in said("hello"), "hello.txt did not read back:\n    " + shown)
    check(said("roma") == "exfat: roma roma", "Italy/roma.txt did not resolve:\n    " + shown)
    check(said("kinds") == "exfat: kinds directory file %d" % exfatstick.FILM_BYTES,
          "Italy was not a directory and film.bin a file of 4 MB:\n    " + shown)

    film = sha(exfatstick.FILM)
    check(said("film") == "exfat: film %d %s %d %s" % (exfatstick.FILM_BYTES, film,
                                                      exfatstick.FILM_BYTES, film),
          "the 4 MB film, written NoFatChain, did not read back whole both ways, "
          "its SHA-256 %s:\n    %s" % (film, shown))
    check(said("spread") == "exfat: spread %d %s" % (len(exfatstick.SPREAD),
                                                    sha(exfatstick.SPREAD)),
          "spread.bin, chained in the table, did not read back:\n    " + shown)
    ext = exfatstick.extended_bytes()
    check(said("extended") == "exfat: extended %d %s" % (len(ext), sha(ext)),
          "extended.bin did not read as its thousand bytes and zeros after its "
          "ValidDataLength:\n    " + shown)
    check(" died: " not in out, "something died reading the exFAT stick")


def usb_drives(image, check):
    """**USB step 6b: another machine's FAT volume, at `/Drives`.**

    A stick mtools laid out - `tools/fatstick.py` - attached over xHCI, and
    the drive server asked what is on it. **Somebody else's reading of the
    format on both sides**: mtools wrote the volume and `user/servers/
    fat_decode.c` walks it, so agreement is two readings meeting rather than
    one reader agreeing with itself.

    What each check is for, because several of them look alike and are not:

      - **the name is `PHOTOS`**, which is the volume's label. `Untitled` is
        what an unlabelled volume is called (Diego, 16 September), so a
        reader that never found the label would pass a test whose volume had
        none;
      - **`hello.txt` reads back its exact bytes**, which is a file found by
        a short name and read from its one cluster;
      - **the long name appears in a listing**, gathered from its pieces with
        the checksum that ties them to the short entry;
      - **`Italy/roma.txt` resolves**, which is a path walked one directory
        down rather than a root directory scanned;
      - **3000 bytes come back**, and the volume is formatted with one sector
        a cluster, so that file is a chain of six. A reader that returned the
        first cluster and stopped gives 512 and passes everything above it.
    """
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import fatstick

    if not fatstick.available():
        print("SKIP: the /Drives phase, because mtools is not installed.")
        return

    stick = scratch.path("x86-fat-stick.img")
    fatstick.build(stick)

    extra = ("-device", "qemu-xhci,id=usb0",
             "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
             "-device", "usb-storage,bus=usb0.0,drive=stick")

    # Written to a file and run, never typed at the prompt: `use` is a global
    # inside a program the loader runs and not in the chunk the shell reads
    # from stdin. And no Lua comments in it - `fs.write` puts the whole thing
    # on one line, so a `--` would comment out everything after it.
    program = (
        'local names, err = fs.list("/Drives") '
        'print("drives" .. ": volumes " .. table.concat(names or {}, ",") '
        '.. " err=" .. tostring(err)) '
        'local top = fs.list("/Drives/PHOTOS") '
        'print("drives" .. ": top " .. table.concat(top or {}, "|")) '
        'local hello = fs.read("/Drives/PHOTOS/hello.txt") '
        'print("drives" .. ": hello " .. tostring(hello)) '
        'local roma = fs.read("/Drives/PHOTOS/Italy/roma.txt") '
        'print("drives" .. ": roma " .. tostring(roma)) '
        'local big = fs.read("/Drives/PHOTOS/A Long File Name.txt") '
        'print("drives" .. ": big " .. tostring(big and #big or -1)) '

        'local second = fs.list("/Drives/BACKUP") '
        'print("drives" .. ": second " .. table.concat(second or {}, "|")) '
        'local notes = fs.read("/Drives/BACKUP/notes.txt") '
        'print("drives" .. ": notes " .. tostring(notes)) '
        'local ids = {} '
        'for _, v in ipairs(fs.volumes("/Drives") or {}) do '
        'ids[#ids + 1] = v.name .. "=" .. tostring(v.id) end '
        'print("drives" .. ": ids " .. table.concat(ids, ",")) '
        'print("drives" .. ": done")'
    )

    # What a folder and a file are, asked as Tracker asks: a program of its
    # own too, for the same reason.
    kinds = (
        'local it = fs.getattr("/Drives/PHOTOS/Italy") '
        'local hi = fs.getattr("/Drives/PHOTOS/hello.txt") '
        'print("drives" .. ": kinds " .. tostring(it and it.kind) .. " " '
        '.. tostring(hi and hi.kind) .. " " .. tostring(hi and hi.size))'
    )

    # The Drives app's model, as a program of its own: the one above is
    # typed at the prompt, and a line there is cut at about a kilobyte.
    model = (
        'for _, d in ipairs(use("/Kosmos/Libraries/drivelist.lua").drives()) do '
        'local v = {} for _, x in ipairs(d.volumes) do v[#v + 1] = x.name end '
        'print("drives" .. ": model " .. d.kind .. "|" .. d.bytes .. "|" '
        '.. table.concat(v, ",") .. "|" .. d.unclaimed) end'
    )

    # **What a drive says it read** (`.device`, `deviceproto.h`; Disk
    # Monitor's D1): the stick's volume and /Temporary asked before and
    # after known work - the 3000-byte file read, 5000 bytes written to
    # /Temporary and read back - and the differences exactly that.
    device = (
        'local a = fs.read("/Drives/PHOTOS/.device") '
        'local x = fs.read("/Drives/PHOTOS/A Long File Name.txt") '
        'local b = fs.read("/Drives/PHOTOS/.device") '
        'local t0 = fs.read("/Temporary/.device") '
        'fs.write("/Temporary/counted.txt", string.rep("k", 5000)) '
        'local back = fs.read("/Temporary/counted.txt") '
        'local t1 = fs.read("/Temporary/.device") '
        'print("drives" .. ": device " .. (b.read_bytes - a.read_bytes) .. " in " '
        '.. (b.reads - a.reads) .. " timed " .. tostring(b.read_counter_ticks > a.read_counter_ticks) '
        '.. " temporary wrote " .. (t1.write_bytes - t0.write_bytes) '
        '.. " read " .. (t1.read_bytes - t0.read_bytes) .. " of " .. #back)'
    )

    # **A film from a stick, at speed** (`roadmap.md`, *every cap that costs
    # speed*): 4 MB read whole with `fs.read`, and again into a region with
    # `fs.read_into`, each timed on the counter and summed with SHA-256 for
    # the host to hold to the bytes `fatstick.py` wrote. It was a round trip
    # a kilobyte, each one reading again from the file's start everything
    # before it - at 256 KB that was seconds; at 4 MB it would not finish.
    film = (
        'local crypto = use("/Kosmos/Kits/crypto") '
        'local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000 '
        'local t0 = sys.ticks() '
        'local whole = fs.read("/Drives/PHOTOS/film.bin") '
        'local t1 = sys.ticks() '
        'local region = sys.memory(1024) '
        'local t2 = sys.ticks() '
        'local n = fs.read_into("/Drives/PHOTOS/film.bin", region, 0, 4194304) '
        'local t3 = sys.ticks() '
        'local back = n and sys.region_read(region, 0, n) '
        'print("drives" .. ": film " .. tostring(whole and #whole) .. " " '
        '.. (whole and crypto.sha256(whole) or "none") .. " in " .. (t1 - t0) * 1000 // hz .. " ms, into " '
        '.. tostring(n) .. " " .. (back and crypto.sha256(back) or "none") .. " in " '
        '.. (t3 - t2) * 1000 // hz .. " ms")'
    )

    # **And the same 4 MB through /Temporary** (`ramproto.h`), written,
    # read whole and read into a region, each timed and summed. A program
    # of its own: a line typed at the prompt is cut at about a kilobyte.
    temporary = (
        'local crypto = use("/Kosmos/Kits/crypto") '
        'local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000 '
        'local whole = fs.read("/Drives/PHOTOS/film.bin") '
        'local region = sys.memory(1024) '
        'local t4 = sys.ticks() '
        'local wrote = fs.write("/Temporary/film.bin", whole) '
        'local t5 = sys.ticks() '
        'local again = fs.read("/Temporary/film.bin") '
        'local t6 = sys.ticks() '
        'local m = fs.read_into("/Temporary/film.bin", region, 0, 4194304) '
        'local t7 = sys.ticks() '
        'local back = m and sys.region_read(region, 0, m) '
        'print("temporary" .. ": film wrote " .. tostring(wrote) .. " in " .. (t5 - t4) * 1000 // hz '
        '.. " ms, read " .. tostring(again and #again) .. " " .. (again and crypto.sha256(again) or "none") '
        '.. " in " .. (t6 - t5) * 1000 // hz .. " ms, into " .. tostring(m) .. " " '
        '.. (back and crypto.sha256(back) or "none") .. " in " .. (t7 - t6) * 1000 // hz .. " ms")'
    )

    # **And which programs** (`.programs`, D2): this program, named, found
    # in each drive's rows by its own process id - the stick's bytes exactly
    # the file it read, /Temporary's exactly what it wrote and read back,
    # and each row's last path the file it touched.
    programs = (
        'sys.name("devcount") local me = 0 '
        'for _, p in ipairs(sys.processes()) do if p.name == "devcount" then me = p.id end end '
        'local x = fs.read("/Drives/PHOTOS/A Long File Name.txt") '
        'fs.write("/Temporary/mine.txt", string.rep("m", 3000)) '
        'local y = fs.read("/Temporary/mine.txt") '
        'local function row(where) for _, r in ipairs(fs.read(where .. "/.programs") or {}) do '
        'if r.process == me then return r end end end '
        'local s, t = row("/Drives/PHOTOS"), row("/Temporary") '
        'print("drives" .. ": programs " .. tostring(s and s.read_bytes) .. " " .. tostring(s and s.last) '
        '.. " temporary " .. tostring(t and t.write_bytes) .. " " .. tostring(t and t.read_bytes) '
        '.. " " .. tostring(t and t.last))'
    )

    # **Not `its backup`, which every other USB phase waits for.** That line
    # comes from a stick laid out with a GPT, and this one has an MBR - as a
    # camera or a Windows box writes - so the driver prints "no GUID
    # partition table's header ... and no backup" and the gate never opens.
    # Nothing was typed, and seven checks failed against a program that was
    # never sent. This is the driver's own last line, whatever the stick.
    out = boot(image, None, 180.0,
               typed=("fs.write('/Temporary/d.lua', %r)" % program,
                      "/Temporary/d.lua",
                      "fs.write('/Temporary/m.lua', %r)" % model,
                      "/Temporary/m.lua",
                      "fs.write('/Temporary/k.lua', %r)" % kinds,
                      "/Temporary/k.lua",
                      "fs.write('/Temporary/v.lua', %r)" % device,
                      "/Temporary/v.lua",
                      "fs.write('/Temporary/p.lua', %r)" % programs,
                      "/Temporary/p.lua",
                      "fs.write('/Temporary/f.lua', %r)" % film,
                      "/Temporary/f.lua",
                      "fs.write('/Temporary/t.lua', %r)" % temporary,
                      "/Temporary/t.lua",
                      "diskstat"),
               extra=extra, after="watching for devices")

    if out is None:
        check(False, "the machine would not boot with a FAT stick")
        return

    lines = [l.strip() for l in out.splitlines() if "drives:" in l]
    shown = "\n    ".join(lines) or "(the drive server said nothing)"

    def said(prefix):
        return next((l for l in lines if l.startswith("drives: " + prefix)), "")

    volumes = said("volumes")

    check("PHOTOS" in volumes,
          "/Drives did not list the stick's volume under its label PHOTOS - "
          "a volume with no label is Untitled, so this is the label being "
          "read rather than a default:\n    " + shown)

    dev = re.search(r"drives: device (\d+) in (\d+) timed (\w+) temporary wrote (\d+) read (\d+) of (\d+)",
                    out)
    # Two requests: the first kilobyte in the reply, the rest in a region.
    check(dev is not None and dev.group(1) == "3000" and int(dev.group(2)) == 2
          and dev.group(3) == "true",
          "the stick's .device did not count the 3000-byte file - its bytes, in "
          "two requests (a kilobyte, then the rest through a region), and time "
          "spent: %r"
          % (dev.group(0) if dev else [l for l in lines if "device" in l]))
    check(dev is not None and dev.group(4) == "5000" and dev.group(5) == dev.group(6) == "5000",
          "/Temporary's .device did not count 5000 bytes written and read back: %r"
          % (dev.group(0) if dev else None))

    progs = re.search(r"drives: programs (\S+) (.*?) temporary (\S+) (\S+) (\S+)", out)
    check(progs is not None and progs.group(1) == "3000"
          and progs.group(2).endswith("A Long File Name.txt"),
          "the stick's .programs did not hold this program's 3000 bytes and its file: %r"
          % (progs.group(0) if progs else [l for l in lines if "programs" in l]))
    # Read: the 3000 bytes it wrote and read back, and its own source - the
    # program was run from /Temporary, and its process read itself first.
    check(progs is not None and progs.group(3) == "3000"
          and progs.group(4) == str(3000 + len(programs))
          and progs.group(5).endswith("mine.txt"),
          "/Temporary's .programs did not hold this program's 3000 written and "
          "3000 read beside its own %d-byte source: %r"
          % (len(programs), progs.group(0) if progs else None))
    check(re.search(r"diskstat: /Drives/PHOTOS read \d+ bytes in \d+", out) is not None,
          "diskstat did not print the stick's totals")

    # The film, both ways, its every byte: the sum `fatstick.py` wrote.
    import hashlib
    film_sum = hashlib.sha256(fatstick.FILM).hexdigest()
    film = re.search(r"drives: film (\S+) (\S+) in (\d+) ms, into (\S+) (\S+) in (\d+) ms", out)
    print("  /Drives film: %s" % (film.group(0) if film else "not read"))
    temp = re.search(r"temporary: film wrote (\S+) in (\d+) ms, read (\S+) (\S+) in (\d+) ms, "
                     r"into (\S+) (\S+) in (\d+) ms", out)
    print("  /Temporary film: %s" % (temp.group(0) if temp else "not written"))
    check(temp is not None and temp.group(1) == "true"
          and temp.group(3) == temp.group(6) == str(fatstick.FILM_BYTES)
          and temp.group(4) == temp.group(7) == film_sum,
          "the 4 MB film did not go through /Temporary whole - written, read "
          "with fs.read and into a region, its SHA-256 %s: %r"
          % (film_sum, temp.group(0) if temp else [l for l in out.splitlines() if "temporary:" in l]))
    check(film is not None and film.group(1) == film.group(4) == str(fatstick.FILM_BYTES)
          and film.group(2) == film.group(5) == film_sum,
          "the 4 MB film on the stick did not read back whole, with fs.read and "
          "into a region, its SHA-256 %s: %r"
          % (film_sum, film.group(0) if film else [l for l in lines if "film" in l]))

    top = said("top")

    check("hello.txt" in top,
          "a listing of the volume did not hold hello.txt:\n    " + shown)

    check("A Long File Name.txt" in top,
          "a listing did not hold the long name, gathered from its pieces:"
          "\n    " + shown)

    check("Italy" in top,
          "a listing did not hold the Italy directory:\n    " + shown)

    check("Kosmos reads a drive." in said("hello"),
          "hello.txt did not read back the bytes mtools put in it:"
          "\n    " + shown)

    check("roma" in said("roma"),
          "Italy/roma.txt did not resolve one directory down:\n    " + shown)

    # **What a folder is, asked as Tracker asks it.** Every entry Tracker
    # draws is a `getattr`, and the namespace passed the drive server's
    # answer on beside `attrs` rather than in it - so every folder on a USB
    # drive was nothing, drawn as a file of 0 B that would not open (Diego,
    # on the M700, 27 September). Listing and reading never asked.
    check(said("kinds") == "drives: kinds directory file %d"
          % len(b"Kosmos reads a drive.\n"),
          "Italy was not a directory and hello.txt a file of its size, asked "
          "with getattr:\n    " + shown)

    # **Each volume's own identity, as the whole set.** A shortcut in Places
    # is remembered by this, because a unit number is handed out afresh on
    # every replug (`drivesproto.h`). Compared as a dictionary against the
    # serials `fatstick.py` stamped, not by substring: a stride error or an
    # empty id is invisible to `in`, which is what 18.87 was about.
    ids = said("ids")[len("drives: ids "):]
    got = dict(p.split("=", 1) for p in ids.split(",") if "=" in p)

    check(got == fatstick.IDS,
          "/Drives did not report each volume's own serial - wanted %r, "
          "got %r:\n    %s" % (fatstick.IDS, got, shown))

    # The chain, which is the part nothing else here can show.
    big = re.search(r"drives: big (-?\d+)", out)

    # **The second volume, which is what a one-volume fixture cannot show.**
    #
    # A listing of `/Drives` was answered with 104-byte volume records and
    # decoded as 80-byte entries, so the first name was right - a name is the
    # first 64 bytes of both - and the second read 24 bytes into the middle
    # of the first record. One volume is exactly the case where that is
    # invisible, and this test was green over it.
    # **The exact set, not a substring, and the difference is the whole
    # point.** Decoding two 104-byte volume records at a stride of 80 gives
    # `PHOTOS` and then an *empty* name - the second read lands 24 bytes into
    # the first record, in the middle of its sizes, which trim to nothing. An
    # empty entry is invisible to `"BACKUP" in volumes`, so a substring test
    # passes on corrupted data. The set cannot: a missing volume, an extra
    # blank, or a garbage name all fail here and say what came back.
    found = re.search(r"drives: volumes (\S*) err=", out)
    names = sorted(n for n in (found.group(1).split(",") if found else [])
                   if n != "")

    check(names == ["BACKUP", "PHOTOS"],
          "/Drives listed %r where both volumes should be there, exactly. "
          "A stride error decodes the second name as empty, which a "
          "substring test cannot see:\n    %s"
          % (names, shown))

    # And FAT16, whose root directory is a fixed run of sectors rather than a
    # cluster chain - a different walk from everything above.
    check("notes.txt" in said("second"),
          "the FAT16 volume did not list notes.txt from its fixed root "
          "directory:\n    " + shown)

    check("the second volume" in said("notes"),
          "notes.txt on the FAT16 volume did not read back its bytes:"
          "\n    " + shown)

    check(big is not None and int(big.group(1)) == 3000,
          "a 3000-byte file on a volume of one-sector clusters read back %s "
          "bytes - 512 is a reader that returned the first cluster and never "
          "followed the table:\n    %s"
          % (big.group(1) if big else "nothing", shown))

    # **The Drives app's model** (USB step 6e): the stick as one drive of
    # its own size, its two volumes in partition order, and what they do
    # not account for - the stick's 64 MB less their 48 and 12, which is
    # its partition table and the room after them.
    stick_model = [l for l in lines if l.startswith("drives: model USB stick|")]
    want = "drives: model USB stick|%d|PHOTOS,BACKUP|%d" % (
        fatstick.SECTORS * 512, (fatstick.SECTORS - 98304 - 24576) * 512)

    check(stick_model == [want],
          "the Drives app's model did not see one stick of %d bytes holding "
          "PHOTOS then BACKUP - wanted %r, got %r"
          % (fatstick.SECTORS * 512, want, stick_model))


def usb_home(image, check):
    """**USB step 5e: `/Home` on a stick's Kosmos partition, across a reboot.**

    A stick with an EFI partition and a blank Kosmos partition, and a machine
    started with `opt/kosmos/home=usb`. On the first boot the disk server finds
    the partition through `/Devices/blocks`, formats it because it is blank, and
    `save` writes a file to `/Home` through the write endpoint only it holds;
    the second boot is a machine that has never seen the stick, and the file
    has to be there. What a file written and read back in one boot could not
    show: that the blocks went to the stick, and to the right blocks of it.

    And that the save's commit flushed the stick. A flush cannot be seen
    under QEMU, whose stick writes straight to a file, so what is checked is
    the driver's line for a stick's first flush that it kept.
    """
    stick = scratch.path("x86-usb-home.img")
    first, last = stick_with_home(stick)

    extra = ("-device", "qemu-xhci,id=usb0",
             "-device", "qemu-xhci,id=usb1",
             "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
             "-device", "usb-storage,bus=usb1.0,drive=stick",
             "-fw_cfg", "name=opt/kosmos/home,string=usb")

    # **`/Home`'s partition is the disk server's alone** (keyring K7): a
    # program reading a block inside it through `/Devices/blocks` is refused,
    # and one outside it - the table's own, block 1 - is answered.
    guard = ('fs.write("/Temporary/guard.lua", [[local r = '
             'use("/Kosmos/Libraries/blocks.lua").open() '
             'local b, why = r:read(0, %d, 1) print("inside:", b and #b, why) '
             'local c = r:read(0, 1, 1) print("outside:", c and #c) r:close()]])'
             % (first + 64))

    one = boot(image, None, 150.0,
               typed=("diskinfo", "save notes.txt kept on a stick", guard,
                      "/Temporary/guard.lua",
                      'print("origin", sys.info().log_origin > 0 and '
                      'sys.info().log_origin <= sys.ticks())',
                      "log save", "diagnose"),
               extra=extra, after="its backup")

    two = boot(image, None, 150.0,
               typed=("diskinfo", "cat /Home/notes.txt"),
               extra=extra, after="its backup")

    if one is None or two is None:
        check(False, "the machine would not boot with a stick for /Home")
        return

    def shown(out):
        return "\n    ".join(l.strip() for l in out.splitlines()
                              if "disk:" in l or "filesystem:" in l
                              or "Kosmos partition" in l or "cache" in l
                              or "saved" in l or "kept on a stick" in l
                              or "found at" in l or "look(s)" in l
                              or "log:" in l)

    # The disk server owns no console, so what it found comes back through
    # `/Home/.super` and `diskinfo` says it: the partition's own size rather
    # than the stick's, and which partition it is.
    said = ("disk: %d sectors of 512 bytes" % (last - first + 1),
            "on the Kosmos partition on USB unit 0, blocks %d to %d"
            % (first, last))

    check(all(s in one and s in two for s in said),
          "diskinfo did not say /Home is the Kosmos partition, blocks %d to "
          "%d - %d sectors - on both boots:\n    %s\n    %s"
          % (first, last, last - first + 1, shown(one), shown(two)))

    check(re.search(r"inside:\tnil\tthat block is a drive's a disk server holds", one) is not None
          and re.search(r"outside:\t512", one) is not None,
          "a program's read of block %d, inside /Home's partition, was not "
          "refused, or block 1 outside it not answered:\n    %s"
          % (first + 64, "\n    ".join(l for l in one.splitlines()
                                       if "inside:" in l or "outside:" in l
                                       or "kept from" in l)))

    check("filesystem: version" in one and "saved notes.txt" in one,
          "the first boot did not format the blank partition and save a file "
          "to /Home on it:\n    %s" % shown(one))

    check("the stick wrote out its cache when asked" in one,
          "the first boot's save did not flush the stick - the driver never "
          "said a SYNCHRONIZE CACHE (10) was kept:\n    %s" % shown(one))

    check("filesystem: version" in two
          and "kept on a stick" in two.split("cat /Home/notes.txt")[-1],
          "the second boot did not find the file the first saved to /Home on "
          "the stick:\n    %s" % shown(two))

    # **What finding the stick took**, said by `diskinfo` in the log's own
    # seconds: the look that found it, and a first look no later than that.
    found = re.search(r"found at (\d+\.\d+) s, by look (\d+); the first look "
                      r"was at (\d+\.\d+) s", one)

    # The counter's reading at the log's zero, which those seconds count from:
    # set, and not after now.
    check(re.search(r"^origin\s+true\s*$", one, re.M) is not None,
          "sys.info().log_origin was not the counter at the log's zero - set, "
          "and no later than sys.ticks()")

    check(found is not None
          and 0.0 < float(found.group(3)) <= float(found.group(1)) < 150.0,
          "diskinfo did not say, in the log's seconds, when the stick was "
          "found and when the first look for it was:\n    %s" % shown(one))

    # **`log save`, and the log off the stick as `make stick-log` takes it**:
    # the Kosmos partition copied out by `sticklog.py` and the file taken from
    # the copy by `kfs.lua` - from the stick the machine wrote it to, so what
    # is checked is the whole way a log reaches the Mac but the raw device.
    # The end of the file is the command that saved it, which a save of part
    # of the ring would not reach.
    tools = os.path.dirname(os.path.abspath(__file__))
    part, log, text = stick + ".home", stick + ".log.txt", ""
    report, diagnosis = stick + ".diagnose.txt", ""

    with open(part, "wb") as out:
        copied = subprocess.run([sys.executable,
                                 os.path.join(tools, "sticklog.py"), stick],
                                stdout=out, stderr=subprocess.PIPE)

    if copied.returncode == 0:
        subprocess.run([os.path.join("build", "host", "lua"),
                        os.path.join(tools, "kfs.lua"), "get", part,
                        "/Home/log.txt", log], capture_output=True)

        if os.path.exists(log):
            with open(log, errors="replace") as f:
                text = f.read()

        subprocess.run([os.path.join("build", "host", "lua"),
                        os.path.join(tools, "kfs.lua"), "get", part,
                        "/Home/diagnose.txt", report], capture_output=True)

        if os.path.exists(report):
            with open(report, errors="replace") as f:
                diagnosis = f.read()

    check(re.search(r"log: \d+ lines, \d+ KB, saved to /Home/log\.txt", one)
          and "saved notes.txt" in text and "xhci:" in text
          and "log save" in text[-200:],
          "`log save` did not put the log on the stick in a form `make "
          "stick-log` reads back - the save said:\n    %s\n  and what came "
          "back was %d bytes ending %r (%s)"
          % (shown(one), len(text), text[-120:],
             copied.stderr.decode("utf-8", "replace").strip()))

    # **`diagnose`, off the same stick**: one file with what a diagnosis of
    # the ThinkPad asks for, instead of photographs - the build, the machine,
    # its devices, the disk as `/Home/.super` has it, the sticks, the
    # processes, and the whole log last, so the file ends with the command
    # that wrote it.
    sections = ("== build", "== machine", "== devices", "== disk",
                "== /Home", "== sticks", "== processes", "== log")
    missing = [s for s in sections if ("\n%s\n" % s) not in diagnosis]

    check(diagnosis.startswith("Kosmos diagnosis") and not missing
          and "Kosmos partition on USB unit 0" in diagnosis
          and "diagnose" in diagnosis[-200:],
          "`diagnose` did not put a whole diagnosis on the stick - %d bytes, "
          "missing %s, ending %r"
          % (len(diagnosis), ", ".join(missing) or "no section",
             diagnosis[-120:]))


def usb_flush_refused(image, check):
    """**USB step 5e: a stick that does not do SYNCHRONIZE CACHE is told once.**

    The ThinkPad's Kingston answers every SYNCHRONIZE CACHE (10) with ILLEGAL
    REQUEST, 20h/00h, and the driver asked it twice a commit, each time with a
    REQUEST SENSE and a line on the screen. QEMU's stick does every flush, so
    this one's are made to fail: blkdebug fails each flush of the image with
    EINVAL, which QEMU's SCSI disk answers as ILLEGAL REQUEST, 24h/00h.

    The format and three saves are several commits, each flushed twice. The
    driver has to say once that the stick does not do the command and never
    that the stick failed it; the saves have to land; and `diskinfo` has to
    say the cache is not written out, and why.
    """
    stick = scratch.path("x86-usb-no-flush.img")
    rules = stick + ".blkdebug"
    stick_with_home(stick)

    with open(rules, "w") as f:
        f.write('[inject-error]\nevent = "flush_to_disk"\niotype = "flush"\n'
                'errno = "22"\nonce = "off"\n')

    extra = ("-device", "qemu-xhci,id=usb0",
             "-device", "qemu-xhci,id=usb1",
             "-drive", "file=blkdebug:%s:%s,format=raw,if=none,id=stick"
             % (rules, stick),
             "-device", "usb-storage,bus=usb1.0,drive=stick",
             "-fw_cfg", "name=opt/kosmos/home,string=usb")

    out = boot(image, None, 150.0,
               typed=("save a.txt one", "save b.txt two", "save c.txt three",
                      "diskinfo"),
               extra=extra, after="its backup")

    if out is None:
        check(False, "the machine would not boot with a stick whose flushes "
                     "fail")
        return

    lines = [l.strip() for l in out.splitlines()]
    told = [l for l in lines if "does not do SYNCHRONIZE CACHE (10)" in l]
    failed = [l for l in lines
              if "SYNCHRONIZE CACHE (10), which the stick failed" in l]

    check(len(told) == 1 and not failed,
          "a stick that does not do SYNCHRONIZE CACHE was not told once and "
          "left alone - %d line(s) saying it does not, %d saying it failed:"
          "\n    %s" % (len(told), len(failed),
                        "\n    ".join((told + failed)[:6])))

    check(all("saved %s" % name in out for name in ("a.txt", "b.txt", "c.txt")),
          "saves to a stick that does not flush did not land:\n    %s"
          % "\n    ".join(l for l in lines if "save" in l))

    cache = [l for l in lines if "its cache:" in l]

    check(len(cache) == 1
          and "the stick does not do SYNCHRONIZE CACHE" in cache[0],
          "diskinfo did not say why the stick's cache is not written out:"
          "\n    %s" % "\n    ".join(cache or lines[-8:]))


# How many times the driver may say a speaker went quiet before the part
# is called starved: once is a moment's load, six is the whole part slowed.
# `RUN_X86_STARVED_AFTER=0` is its control: every wait starved at once.
STARVED_SILENCES = int(os.environ.get("RUN_X86_STARVED_AFTER", "6"))


class Starved(Exception):
    """A machine the host is too busy to let play in time (`wait_for`)."""


def starved_in(out):
    """The same verdict over a console `boot` returned whole: a part that
    boots once and reads what it said, as the tone and the play parts do."""
    waits = [int(m) for m in re.findall(r"speaker: nothing back from the controller "
                                        r"for (\d+) ms", out or "")]

    if len(waits) >= STARVED_SILENCES:
        raise Starved("STARVED: QEMU handed the speaker's TDs back late %d times, "
                      "the longest %d ms - the host is too busy for its sound "
                      "to keep time" % (len(waits), max(waits) if waits else 0))


class PluggedMachine:
    """A machine for a check that plugs something in while it runs.

    QEMU with its monitor on a socket, and its serial line read on a thread -
    for `usb_hotplug`'s reason: a guest whose line is not read stops inside
    `kputc` once the pipe is full - and typed at, a line at a time.
    """

    def __init__(self, image, extra):
        binary = os.path.join(os.path.dirname(image), "kosmos.bin")
        work = scratch.directory("x86-plugged")
        path = os.path.join(work, "monitor")
        cmd = ([QEMU] + ARGS + ["-monitor", "unix:%s,server,nowait" % path]
               + list(extra) + ["-kernel", binary])

        self.monitor = None
        self.heard = bytearray()
        # The console as it arrives, where asked: a suite that hangs is
        # killed before `close` could keep it.
        keep = os.environ.get("RUN_X86_CONSOLE")
        self.live = None
        if keep:
            os.makedirs(keep, exist_ok=True)
            self.live = open(os.path.join(keep, "live-%d-%d.txt"
                                          % (os.getpid(), int(time.time() * 1000))), "wb")
        self.proc = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT,
                                     stdin=subprocess.PIPE)
        threading.Thread(target=self._drain, daemon=True).start()

        try:
            self.monitor = Monitor(path)
        except Exception:
            self.close()
            raise

    def _drain(self):
        while True:
            chunk = os.read(self.proc.stdout.fileno(), 65536)

            if not chunk:
                return

            self.heard.extend(chunk)

            if self.live is not None:
                self.live.write(chunk)
                self.live.flush()

    def mark(self):
        return len(self.heard)

    def since(self, mark):
        return self.heard[mark:].decode("utf-8", "replace").replace("\r", "")

    def starving(self):
        """How often the speaker's driver has said nothing came back from the
        controller, and the longest it waited (`serve_speakers`)."""
        waits = [int(m) for m in re.findall(rb"speaker: nothing back from the controller "
                                            rb"for (\d+) ms", bytes(self.heard))]
        return len(waits), max(waits) if waits else 0

    def wait_for(self, mark, pattern, seconds):
        until = time.time() + seconds

        while time.time() < until:
            if re.search(pattern, self.since(mark)):
                return True

            # **Starved, said and stopped** (`testing.md` 18.1021): QEMU
            # handing the speaker's TDs back late plays the sound at a
            # fraction of its speed, every wait in a part runs out in turn,
            # and the suite crawls into the gate's limit and is killed
            # saying nothing. A machine whose driver has said so this often
            # is not tested any further.
            silences, worst = self.starving()

            if silences >= STARVED_SILENCES:
                raise Starved("STARVED: QEMU handed the speaker's TDs back late %d times, "
                              "the longest %d ms - the host is too busy for its sound "
                              "to keep time" % (silences, worst))

            time.sleep(0.25)

        return False

    def typed(self, line, pattern, seconds=60.0):
        """A line at the prompt, and everything since, once `pattern` and the
        prompt after it have come."""
        mark = self.mark()
        self.proc.stdin.write(line.encode() + b"\n")
        self.proc.stdin.flush()
        came = self.wait_for(mark, r"(?:%s)[\s\S]*kosmos>" % pattern, seconds)
        time.sleep(0.5)
        return came, self.since(mark)

    def close(self):
        if self.monitor is not None:
            self.monitor.close()
            self.monitor = None

        self.proc.kill()
        self.proc.wait()

        # The whole console, kept where asked: a failure seen only under the
        # gate's load is read from here afterwards.
        keep = os.environ.get("RUN_X86_CONSOLE")

        if keep:
            os.makedirs(keep, exist_ok=True)
            with open(os.path.join(keep, "console-%d-%d.txt"
                                   % (os.getpid(), int(time.time() * 1000))), "wb") as f:
                f.write(self.heard)


def usb_second_stick(image, check):
    """**USB step 5e: a stick plugged in while `/Home` is on another.**

    The stick with `/Home` on its Kosmos partition is on the second
    controller. A file is saved there; then a second stick, holding a
    partition of its own, is plugged into the first controller through QEMU's
    monitor, and another file is saved.

    **This is the check that found a unit was a position.** A unit was the
    Nth stick ready, counting controllers and then slots, so the stick just
    plugged in became unit 0 and moved `/Home`'s stick to 1 - and the disk
    server, which keeps the unit it found its partition on, wrote the second
    file's blocks onto the new stick. So: not one block of the new stick may
    differ from what it held before it went in; the second file has to be in
    `/Home` beside the first; and `sticks` has to show `/Home`'s stick still
    unit 0 and the new one unit 1, the next number.
    """
    home = scratch.path("x86-usb-home-first.img")
    other = scratch.path("x86-usb-second.img")

    stick_with_home(home)
    stick_with_gpt(other)

    with open(other, "rb") as handle:
        before = handle.read()

    machine = PluggedMachine(image, (
        "-device", "qemu-xhci,id=usb0",
        "-device", "qemu-xhci,id=usb1",
        "-drive", "file=%s,format=raw,if=none,id=home" % home,
        "-device", "usb-storage,bus=usb1.0,drive=home",
        "-drive", "file=%s,format=raw,if=none,id=other" % other,
        "-fw_cfg", "name=opt/kosmos/home,string=usb"))

    try:
        if not (machine.wait_for(0, r"its backup[\s\S]*kosmos>", 150.0)
                or machine.wait_for(0, r"kosmos>[\s\S]*its backup", 1.0)):
            check(False, "the machine never had its prompt and `/Home`'s stick "
                         "read:\n    " + repr(machine.since(0)[-600:]))
            return

        time.sleep(1.0)
        _, first = machine.typed("save first.txt kept before",
                                 r"saved first\.txt|save:")

        mark = machine.mark()
        machine.monitor.ask("device_add usb-storage,bus=usb0.0,drive=other,"
                            "id=other")
        plugged = machine.wait_for(mark, r"its backup", 90.0)
        time.sleep(1.0)

        check(plugged, "the stick plugged into the first controller was never "
                       "read by the driver:\n    "
                       + repr(machine.since(mark)[-600:]))

        if not plugged:
            return

        _, listing = machine.typed("sticks", r"unit|sticks:")
        _, second = machine.typed("save second.txt kept after",
                                  r"saved second\.txt|save:")
        _, cat = machine.typed("cat /Home/first.txt", r"kept before|cat:")
    finally:
        machine.close()

    with open(other, "rb") as handle:
        after = handle.read()

    changed = [n for n in range(len(before) // 512)
               if before[n * 512:(n + 1) * 512] != after[n * 512:(n + 1) * 512]]

    check(not changed,
          "%d block(s) of the stick plugged in later were written, the first "
          "at block %s - `/Home`'s writes followed a unit number to another "
          "stick:\n    %s"
          % (len(changed), changed[0] if changed else "-",
             "\n    ".join(l for l in second.splitlines() if l.strip())))

    check("saved first.txt" in first and "saved second.txt" in second
          and "read back: kept after" in second and "kept before" in cat,
          "the files saved to `/Home` before and after the second stick went "
          "in are not both there:\n    %s\n    %s\n    %s"
          % (first.strip(), second.strip(), cat.strip()))

    zero, _, one = listing.partition("unit 1:")

    check("unit 0:" in zero and "\"KOSMOS HOME\"" in zero
          and "partition 1: \"KOSMOS\", blocks 34 to 32734" in one,
          "`sticks` did not show `/Home`'s stick as unit 0 and the one "
          "plugged in later as unit 1:\n    %s"
          % "\n    ".join(l for l in listing.splitlines() if l.strip()))


def usb_home_late(image, check):
    """**USB step 5e: a stick named after the machine first asks for `/Home`.**

    The shell decides where `/Home` is once, as it builds its namespace: on the
    disk server when `/Home/.super` answers a filesystem, and in memory when it
    does not. Under QEMU the driver names a stick before the shell starts; on
    the ThinkPad naming a stick takes seconds, and nothing makes init wait for
    the driver. So the disk server waits for the stick its option asked for,
    bounded, until the first time it has looked for as long as it may.

    Here the stick is not in at boot. The machine starts with
    `opt/kosmos/home=usb`, the driver says it is watching, and five seconds
    later the stick goes in through QEMU's monitor. `/Home` has to be the
    stick's partition - `diskinfo` says so, and a file saved there has extents
    on a disk - rather than memory, where `diskinfo` finds no `/Home/.super`.
    """
    stick = scratch.path("x86-usb-home-late.img")
    first, last = stick_with_home(stick)

    machine = PluggedMachine(image, (
        "-device", "qemu-xhci,id=usb0",
        "-device", "qemu-xhci,id=usb1",
        "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
        "-fw_cfg", "name=opt/kosmos/home,string=usb"))

    try:
        if not machine.wait_for(0, r"xhci: watching for devices plugged in "
                                   r"and out", 90.0):
            check(False, "the USB driver never said it was watching for "
                         "devices:\n    " + repr(machine.since(0)[-600:]))
            return

        time.sleep(5.0)
        mark = machine.mark()
        machine.monitor.ask("device_add usb-storage,bus=usb1.0,drive=stick,"
                            "id=stick")
        plugged = (machine.wait_for(mark, r"its backup", 60.0)
                   and machine.wait_for(0, r"kosmos>", 90.0))

        check(plugged, "the stick plugged in five seconds after the driver "
                       "started was not read, or no prompt came after it:\n    "
                       + repr(machine.since(mark)[-600:]))

        if not plugged:
            return

        time.sleep(1.0)
        _, info = machine.typed("diskinfo", r"filesystem:|diskinfo:|disk:")
        _, saved = machine.typed("save late.txt named late",
                                 r"saved late\.txt|save:")
    finally:
        machine.close()

    said = ("disk: %d sectors of 512 bytes" % (last - first + 1),
            "on the Kosmos partition on USB unit 0, blocks %d to %d"
            % (first, last))

    check(all(s in info for s in said),
          "`/Home` was not the Kosmos partition, blocks %d to %d, when its "
          "stick came after the shell had asked - a shell that is told no "
          "filesystem keeps `/Home` in memory:\n    %s"
          % (first, last,
             "\n    ".join(l for l in info.splitlines() if l.strip())))

    check(re.search(r"saved late\.txt: \d+ bytes, [1-9]\d* extent", saved)
          is not None,
          "a file saved to `/Home` did not land on a disk, with extents:\n    %s"
          % "\n    ".join(l for l in saved.splitlines() if l.strip()))

    # **The wait, counted.** The stick went in five seconds after the driver
    # started watching, so the disk server looked many times, a tenth of a
    # second apart; the looks before it found no stick named; and the one that
    # found it came well after the first - which is what `diskinfo` has to be
    # able to say about the ThinkPad's twenty seconds.
    found = re.search(r"found at (\d+\.\d+) s, by look (\d+); the first look "
                      r"was at (\d+\.\d+) s", info)
    before = re.search(r"(\d+) look\(s\) before it found no stick named yet",
                       info)

    check(found is not None and before is not None
          and int(found.group(2)) >= 10 and int(before.group(1)) >= 9
          and float(found.group(1)) - float(found.group(3)) >= 1.0,
          "diskinfo did not count the disk server's wait for a stick plugged in "
          "late - many looks, the ones before finding no stick named, and the "
          "find well after the first:\n    %s"
          % "\n    ".join(l for l in info.splitlines() if l.strip()))


def usb_home_named(image, check):
    """**USB step 5f: `/Home` on the partition the machine was told, and no
    other.**

    Two sticks, each with a Kosmos partition, and a machine started with
    `opt/kosmos/home` naming the second one's unique GUID - in small letters,
    to see that case does not matter - as the loader names the partition on
    the stick it started from. `usb` would take the first stick, unit 0. The
    name has to take unit 1, on the second controller, whose partition is a
    different size so the two cannot be mistaken; and the first stick's
    blocks have to be exactly what they were.
    """
    import uuid

    other = scratch.path("x86-usb-named-a.img")
    stick = scratch.path("x86-usb-named-b.img")
    named = str(uuid.uuid4()).upper()

    stick_with_home(other)
    first, last = stick_with_home(stick, megabytes=24, unique=named)

    with open(other, "rb") as handle:
        before = handle.read()

    extra = ("-device", "qemu-xhci,id=usb0",
             "-device", "qemu-xhci,id=usb1",
             "-drive", "file=%s,format=raw,if=none,id=other" % other,
             "-device", "usb-storage,bus=usb0.0,drive=other",
             "-drive", "file=%s,format=raw,if=none,id=named" % stick,
             "-device", "usb-storage,bus=usb1.0,drive=named",
             "-fw_cfg", "name=opt/kosmos/home,string=%s" % named.lower())

    # And what the Drives window and Tracker's sidebar say of each volume,
    # through the one library both read: the partition that is `/Home` by
    # that name and opening there, and the other stick's by its own.
    labels = ('local dl = use("/Kosmos/Libraries/drivelist.lua") '
              'for _, d in ipairs(dl.drives()) do for _, v in ipairs(d.volumes) do '
              'print("drives" .. ": volume " .. dl.label(v) .. " at " .. dl.path(v) '
              '.. " opens " .. tostring(dl.opens(v))) end end')

    out = boot(image, None, 150.0,
               typed=("diskinfo", "save named.txt on the named stick",
                      "fs.write('/Temporary/dl.lua', %r)" % labels,
                      "/Temporary/dl.lua"),
               extra=extra, after="its backup")

    if out is None:
        check(False, "the machine would not boot with two Kosmos sticks")
        return

    volumes = [l.strip() for l in out.splitlines() if "drives: volume " in l]
    homes = [l for l in volumes if l.startswith("drives: volume Home at /Home opens true")]

    # Each stick has an EFI partition too, so four volumes: one of them Home.
    others = [l for l in volumes if l not in homes]

    check(len(homes) == 1 and len(volumes) == 4
          and not any(" at /Home " in l for l in others),
          "the partition named as /Home was not called Home and opened at /Home, "
          "once, beside the other stick's (Diego on the M700: it read Untitled, "
          "not opened):\n    %s" % ("\n    ".join(volumes) or "(nothing listed)"))

    shown = "\n    ".join(l.strip() for l in out.splitlines()
                           if "disk:" in l or "Kosmos partition" in l
                           or "filesystem:" in l or "saved" in l
                           or "diskinfo:" in l)

    said = ("disk: %d sectors of 512 bytes" % (last - first + 1),
            "on the Kosmos partition on USB unit 1, blocks %d to %d"
            % (first, last))

    check(all(s in out for s in said),
          "`/Home` was not the partition named, on unit 1, blocks %d to %d:"
          "\n    %s" % (first, last, shown))

    check(re.search(r"saved named\.txt: \d+ bytes, [1-9]\d* extent", out)
          is not None,
          "a file saved to the named partition did not land on a disk:\n    %s"
          % shown)

    with open(other, "rb") as handle:
        after = handle.read()

    check(after == before,
          "the stick whose partition was not named was written:\n    %s"
          % shown)


def usb_sandboxes(image, check):
    """**`docs/linux.md` L1: `/Sandboxes`, guests' disks on a drive of their
    own.**

    Diego, 14 October 2026: "what if instead /home we crate a new /Sandboxes
    drive with virtual machibes disks?", "that pollutes the home?". A stick
    with `/Home` on it, made larger than its image as a 128 GB stick is, and
    given `/Sandboxes` by `tools/stick_drive.py` - the tool a stick in
    use is given it with - each partition named by its own GUID as the
    loader names them. Three boots:

      1. both formatted, each on its own; a file written to `/Sandboxes`; a
         program's read of a block inside its partition refused, as
         `/Home`'s is; and the Drives list calling it Sandboxes, at
         `/Sandboxes`;
      2. the file there again on a machine that has never seen the stick -
         and, read off the stick on the Mac, in the second partition and
         not in `/Home`'s;
      3. **the control**: `opt/kosmos/sandboxes` naming a partition that is
         on no stick. `/Sandboxes` has to say it is not there - never take
         the first Kosmos partition, which is `/Home`'s - and `/Home` has to
         be untouched.
    """
    import uuid

    stick = scratch.path("x86-usb-sandboxes.img")
    home_id = str(uuid.uuid4()).upper()
    h_first, h_last = stick_with_home(stick, megabytes=24, unique=home_id)

    with open(stick, "r+b") as f:
        f.truncate(48 * 1024 * 1024)

    made = subprocess.run([sys.executable, os.path.join(
                               os.path.dirname(os.path.abspath(__file__)),
                               "stick_drive.py"),
                           "--drive", "sandboxes", stick, "--mb", "20", "--no-cmdline"],
                          capture_output=True, text=True)
    at = re.search(r"at sectors (\d+) to (\d+)", made.stdout)
    named = re.search(r"its GUID: (\S+)", made.stdout)

    if made.returncode != 0 or not at or not named:
        check(False, "stick_drive.py did not give the stick /Sandboxes: %s"
              % (made.stdout + made.stderr))
        return

    s_first, s_last = int(at.group(1)), int(at.group(2))
    sand_id = named.group(1)

    def extra(sandboxes):
        return ("-device", "qemu-xhci,id=usb0",
                "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
                "-device", "usb-storage,bus=usb0.0,drive=stick",
                "-fw_cfg", "name=opt/kosmos/home,string=%s" % home_id,
                "-fw_cfg", "name=opt/kosmos/sandboxes,string=%s" % sandboxes)

    guard = ('fs.write("/Temporary/guard.lua", [[local r = '
             'use("/Kosmos/Libraries/blocks.lua").open() '
             'local b, why = r:read(0, %d, 1) print("inside:", b and #b, why) '
             'r:close()]])' % (s_first + 64))
    labels = ('local dl = use("/Kosmos/Libraries/drivelist.lua") '
              'for _, d in ipairs(dl.drives()) do for _, v in ipairs(d.volumes) do '
              'print("drives" .. ": volume " .. dl.label(v) .. " at " .. dl.path(v) '
              '.. " opens " .. tostring(dl.opens(v))) end end')
    put = ('fs.write("/Sandboxes/linux.img", "a guest disk") '
           'print("written:", fs.read("/Sandboxes/linux.img"))')

    one = boot(image, None, 150.0,
               typed=("save notes.txt in home", put, guard,
                      "/Temporary/guard.lua",
                      "fs.write('/Temporary/dl.lua', %r)" % labels,
                      "/Temporary/dl.lua", "ls /Sandboxes"),
               extra=extra(sand_id), after="its backup")

    two = boot(image, None, 150.0,
               typed=('print("again:", fs.read("/Sandboxes/linux.img"))',
                      'print("home has it:", fs.read("/Home/linux.img") ~= nil)'),
               extra=extra(sand_id), after="its backup")

    three = boot(image, None, 150.0,
                 typed=('print("missing:", fs.read("/Sandboxes/x"))',
                        "cat /Home/notes.txt"),
                 extra=extra(str(uuid.uuid4()).upper()), after="its backup")

    if one is None or two is None or three is None:
        check(False, "the machine would not boot with a stick for /Home and "
                     "/Sandboxes")
        return

    def shown(out):
        return "\n    ".join(l.strip() for l in out.splitlines()
                              if "disk:" in l or "sandboxes:" in l
                              or "written:" in l or "inside:" in l
                              or "drives: volume" in l or "again:" in l
                              or "home has it" in l or "missing:" in l
                              or "saved" in l or "in home" in l)

    check(one.count("it was blank, so it has been formatted") == 2
          and "sandboxes: it was blank, so it has been formatted" in one
          and "written:\ta guest disk" in one and "saved notes.txt" in one,
          "the two partitions were not each formatted by their own server, "
          "or a file not written to /Sandboxes and /Home:\n    %s" % shown(one))

    check(re.search(r"inside:\tnil\tthat block is a drive's a disk server "
                    r"holds", one) is not None,
          "a program's read of block %d, inside /Sandboxes' partition, was "
          "not refused:\n    %s" % (s_first + 64, shown(one)))

    volumes = [l.strip() for l in one.splitlines() if "drives: volume " in l]

    check("drives: volume Sandboxes at /Sandboxes opens true" in volumes
          and "drives: volume Home at /Home opens true" in volumes,
          "the Drives list did not call the two partitions Home and "
          "Sandboxes, each opening where it is served:\n    %s"
          % ("\n    ".join(volumes) or "(nothing listed)"))

    check("again:\ta guest disk" in two and "home has it:\tfalse" in two,
          "the file written to /Sandboxes was not there on a second boot, or "
          "was in /Home:\n    %s" % shown(two))

    # Off the stick, on the Mac: the second partition's own filesystem has
    # the file, and `/Home`'s has not.
    tools = os.path.dirname(os.path.abspath(__file__))
    found = {}

    for name, (first, last), want in (("home", (h_first, h_last), "/Home/linux.img"),
                                      ("sandboxes", (s_first, s_last),
                                       "/Sandboxes/linux.img")):
        part, got = stick + "." + name, stick + "." + name + ".got"

        with open(stick, "rb") as f, open(part, "wb") as out:
            f.seek(first * 512)
            out.write(f.read((last - first + 1) * 512))

        if os.path.exists(got):
            os.remove(got)

        subprocess.run([os.path.join("build", "host", "lua"),
                        os.path.join(tools, "kfs.lua"), "get", part, want, got],
                       capture_output=True)
        found[name] = open(got, "rb").read() if os.path.exists(got) else None

    check(found["sandboxes"] == b"a guest disk" and found["home"] is None,
          "read on the Mac, the file was not in /Sandboxes' partition alone - "
          "there: %r, in /Home's: %r" % (found["sandboxes"], found["home"]))

    check("missing:\tnil" in three
          and "in home" in three.split("cat /Home/notes.txt")[-1]
          and three.count("it was blank, so it has been formatted") == 0,
          "named a partition no stick has, /Sandboxes did not say it is not "
          "there, or /Home was not read as before:\n    %s" % shown(three))


def usb_models(image, check):
    """**`/Models`, language models on a drive of their own** (`docs/xavier.md`,
    *Where the models live*).

    Diego, 8 November 2026, after `/Home`'s 2 GB met phi-2's 1.5: "Let's do
    option 2" - a partition of its own, as `/Sandboxes` is. A stick whose
    `/Home` holds the tiny phi-2 in `/Home/Models`, made larger than its
    image and given `/Models` by `tools/stick_drive.py`. Two boots:

      1. `/Models` formatted by its own server; the model copied into it with
         `cp` - 3.7 MB, past the 1 MB copy window, so a piece at a time
         through `write_at` - and `/Home`'s copy removed, so a model the LLM
         server then loads can only have come from `/Models`; and a
         program's read of a block of `/Models` refused, as `/Home`'s is;
      2. **the control**: the same stick without the word - no `/Models`.

    And off the stick on the Mac, the copy in `/Models`' partition is the
    model byte for byte.
    """
    import uuid

    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import mkusb_image

    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.dirname(here)
    model = os.path.join(root, "build", "models", "tiny-phi2.Q4_0.gguf")

    if not os.path.exists(model):
        check(False, "no tiny phi-2 in build/models - `make llm-tiny`")
        return

    work = scratch.directory("x86-usb-models")
    folder = os.path.join(work, "home")
    home = os.path.join(work, "home.img")
    esp = os.path.join(work, "esp.img")
    stick = os.path.join(work, "stick.img")
    home_id = str(uuid.uuid4()).upper()
    lua = os.path.join(root, "build", "host", "lua")
    name = "tiny-phi2.Q4_0.gguf"
    want = open(model, "rb").read()

    os.makedirs(os.path.join(folder, "Models"), exist_ok=True)

    with open(os.path.join(folder, "Models", name), "wb") as out:
        out.write(want)

    made = subprocess.run([sys.executable, os.path.join(here, "homeimage.py"),
                           folder, home, "16"], capture_output=True, text=True)

    if made.returncode != 0:
        check(False, "homeimage.py would not make /Home: " + made.stdout + made.stderr)
        return

    with open(esp, "wb") as handle:
        handle.truncate(1024 * 1024)

    if os.path.exists(stick):
        os.remove(stick)

    mkusb_image.write_gpt(stick, esp, os.path.getsize(esp), home=home, home_guid=home_id)

    with open(stick, "r+b") as f:
        f.truncate(os.path.getsize(stick) + 40 * 1024 * 1024)

    given = subprocess.run([sys.executable, os.path.join(here, "stick_drive.py"),
                            "--drive", "models", stick, "--mb", "32", "--no-cmdline"],
                           capture_output=True, text=True)
    at = re.search(r"at sectors (\d+) to (\d+)", given.stdout)
    named = re.search(r"its GUID: (\S+)", given.stdout)

    if given.returncode != 0 or not at or not named:
        check(False, "stick_drive.py did not give the stick /Models: %s"
              % (given.stdout + given.stderr))
        return

    m_first, m_last = int(at.group(1)), int(at.group(2))
    models_id = named.group(1)

    def extra(models):
        words = ("-device", "qemu-xhci,id=usb0",
                 "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
                 "-device", "usb-storage,bus=usb0.0,drive=stick",
                 "-fw_cfg", "name=opt/kosmos/home,string=%s" % home_id)

        return words + (("-fw_cfg", "name=opt/kosmos/models,string=%s" % models)
                        if models else ())

    guard = ('fs.write("/Temporary/guard.lua", [[local r = '
             'use("/Kosmos/Libraries/blocks.lua").open() '
             'local b, why = r:read(0, %d, 1) print("inside:", b and #b, why) '
             'r:close()]])' % (m_first + 64))

    # A program, since the prompt has no `use`: where `llm.lua` looks.
    where = ('fs.write("/Temporary/where.lua", [[print("where:", '
             'use("/Kosmos/Libraries/llm.lua").MODELS)]])')

    one = boot(image, None, 180.0,
               typed=("cp /Home/Models/%s /Models/%s" % (name, name),
                      "ls /Models",
                      "rm /Home/Models/%s" % name,
                      where, "/Temporary/where.lua",
                      "xavier --model %s --tokens 4 hello" % name,
                      guard, "/Temporary/guard.lua"),
               extra=extra(models_id), after="its backup")

    two = boot(image, None, 150.0,
               typed=("ls /Models", where, "/Temporary/where.lua"),
               extra=extra(None), after="its backup")

    if one is None or two is None:
        check(False, "the machine would not boot with a stick for /Home and /Models")
        return

    def shown(out):
        return "\n    ".join(l.strip() for l in out.splitlines()
                              if "models:" in l or "llm:" in l or "inside:" in l
                              or "where:" in l or "cp:" in l or name in l
                              or "xavier" in l)

    check("models: it was blank, so it has been formatted" in one,
          "/Models was not formatted by a server of its own:\n    %s" % shown(one))

    check(re.search(r"%s\s+%d" % (re.escape(name), len(want)), one) is not None,
          "the model was not copied into /Models at its size, %d bytes:\n    %s"
          % (len(want), shown(one)))

    check("where:\t/Models" in one and "llm: %s is loaded" % name in one,
          "the LLM server did not load the model from /Models, with /Home's "
          "copy gone:\n    %s" % shown(one))

    check(re.search(r"inside:\tnil\tthat block is a drive's a disk server "
                    r"holds", one) is not None,
          "a program's read of block %d, inside /Models' partition, was not "
          "refused:\n    %s" % (m_first + 64, shown(one)))

    check("where:\t/Home/Models" in two and "models:" not in two,
          "without the word, there was a /Models, or programs were not told "
          "/Home/Models:\n    %s" % shown(two))

    part, got = stick + ".models", stick + ".models.got"

    with open(stick, "rb") as f, open(part, "wb") as out:
        f.seek(m_first * 512)
        out.write(f.read((m_last - m_first + 1) * 512))

    if os.path.exists(got):
        os.remove(got)

    subprocess.run([lua, os.path.join(here, "kfs.lua"), "get", part,
                    "/Models/" + name, got], capture_output=True)
    back = open(got, "rb").read() if os.path.exists(got) else None

    check(back == want,
          "read off /Models' partition on the Mac, the copy was not the model "
          "byte for byte: %s bytes of %d" % (len(back) if back is not None else None,
                                            len(want)))


def usb_home_large(image, check):
    """**A 512 MB `/Home`, read past where the old one ended.**

    Diego, 19 September: "from now on we need to make the drive image at
    least 512mb". The stick's `/Home` is a partition read by the USB driver,
    so its size should not matter to anything but the filesystem - and "should
    not" is what this checks. The image is made the way a stick's is,
    `homeimage.py` from a folder, at 512 MB: a 40 MB file first and a 256 KB
    one after it, so the second sits past the 32 MB the old disk ended at -
    found in the image's bytes here, rather than assumed from the order. The
    stick is `mkusb_image.write_gpt`'s, and the kernel is told the partition's
    GUID as the loader tells it.

    Then `/Home` has to be all 512 MB - `diskinfo`'s sector count - with the
    free blocks the host's `kfs.lua df` counts in the same image, and the far
    file has to read back: its length, and bytes at its start, middle and
    end.
    """
    import uuid

    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import mkusb_image

    work = scratch.directory("x86-home512")
    folder = os.path.join(work, "home")
    home = os.path.join(work, "home.img")
    esp = os.path.join(work, "esp.img")
    stick = os.path.join(work, "stick.img")
    guid = str(uuid.uuid4()).upper()
    far = bytes(i % 251 for i in range(256 * 1024))
    here = os.path.dirname(os.path.abspath(__file__))
    lua = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(image))),
                       "host", "lua")

    os.makedirs(os.path.join(folder, "videos"))

    with open(os.path.join(folder, "videos", "a-filler.bin"), "wb") as out:
        out.write(b"\x5a" * (40 * 1024 * 1024))

    with open(os.path.join(folder, "videos", "far.bin"), "wb") as out:
        out.write(far)

    made = subprocess.run([sys.executable, os.path.join(here, "homeimage.py"),
                           folder, home, "512"], capture_output=True, text=True)

    if made.returncode != 0:
        check(False, "homeimage.py would not make a 512 MB /Home: "
              + made.stdout + made.stderr)
        return

    with open(home, "rb") as handle:
        at = handle.read().find(far[:4096])

    check(at >= 32 * 1024 * 1024,
          "the far file begins at byte %d of the image, not past 32 MB - the "
          "test would not reach where the old disk ended" % at)

    free = subprocess.run([lua, os.path.join(here, "kfs.lua"), "df", home],
                          capture_output=True, text=True).stdout.strip()

    with open(esp, "wb") as handle:
        handle.truncate(1024 * 1024)

    mkusb_image.write_gpt(stick, esp, os.path.getsize(esp), home=home,
                          home_guid=guid)

    out = boot(image, None, 150.0,
               # `df` first: the shell keeps its history in /Home after each
               # line (0.12.144), so a later df counts that file as well.
               typed=("df", "diskinfo",
                      'local d = fs.read("/Home/videos/far.bin") '
                      'print("FAR" .. "FILE", d and #d, d and d:byte(1), '
                      'd and d:byte(131073), d and d:byte(#d))'),
               extra=("-device", "qemu-xhci,id=usb0",
                      "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
                      "-device", "usb-storage,bus=usb0.0,drive=stick",
                      "-fw_cfg", "name=opt/kosmos/home,string=%s" % guid),
               after="its backup")

    if out is None:
        check(False, "the machine would not boot with a 512 MB /Home")
        return

    shown = "\n    ".join(l.strip() for l in out.splitlines()
                           if "disk:" in l or "FARFILE" in l
                           or "blocks free" in l or "Kosmos partition" in l)

    check("disk: %d sectors of 512 bytes" % (512 * 2048) in out,
          "/Home was not the whole 512 MB partition:\n    " + shown)

    wanted = re.search(r"(\d+) blocks free of (\d+)", free)
    guest = re.search(r"(\d+) blocks free of (\d+)", out)

    # The shell makes its folders in /Home as it starts, a few blocks, before
    # df counts or after it.
    check(wanted is not None and guest is not None
          and guest.group(2) == wanted.group(2)
          and 0 <= int(wanted.group(1)) - int(guest.group(1)) <= 4,
          "the machine's df and kfs.lua's disagree about the 512 MB /Home: "
          "%r and %r" % (guest and guest.groups(), free))

    expect = "FARFILE\t%d\t%d\t%d\t%d" % (len(far), far[0], far[131072],
                                          far[-1])

    check(expect in out,
          "the file past 32 MB did not read back as written - wanted %r:"
          "\n    %s" % (expect, shown))


def cmdline_long(image, check):
    """**A command line longer than 256 characters keeps its last word.**

    The loader passes a stick's words and then 117 characters of its own, and
    the kernel kept 255 of them, so a stick with long `KOSMOS_ARGS` lost the
    loader's words from the end without a word said - and from USB step 5f
    those words carry `opt/kosmos/home`. QEMU's `-kernel` fills the same
    buffer through Multiboot 1's `-append`, so a line of 335 characters goes
    in with a word at its very end, and the machine is asked for that word.
    """
    pad = " ".join("opt/kosmos/pad%02d=%s" % (n, "x" * 8) for n in range(12))
    line = pad + " opt/kosmos/tail=reached"

    out = boot(image, None, 60.0,
               typed=('print("tail:", sys.boot("opt/kosmos/tail"))',),
               extra=("-append", line))

    if out is None:
        check(False, "the machine would not boot with a long command line")
        return

    check("tail:\treached" in out,
          "a word at the end of a %d-character command line did not reach "
          "sys.boot:\n    %s" % (len(line), "\n    ".join(
              l.strip() for l in out.splitlines() if "tail" in l)))


def usb_hotplug(image, check):
    """A keyboard pulled out and put back, once for every slot it could take.

    **Through QEMU's monitor, the way a person pulls a cable.** `device_del`
    detaches the keyboard and `device_add` puts another on the same port -
    `port=1` on its bus, which the driver calls port 5. The driver has to say
    the port is unplugged and name what left, then name the new keyboard on
    that port exactly as it named the one at boot.

    **Every round must bring exactly one of each.** A port raises no further
    change events until every change bit is cleared (xHCI 1.2 4.19.2), and a
    driver that never clears them sees the same change on every pass.

    **The rounds outnumber the slots, because a slot is what an unplug has to
    give back.** QEMU forgets which port a slot was for as the device leaves
    (`xhci_detach_slot` in `hcd-xhci.c`), so a replug is addressed whether or
    not the driver disabled the slot before it: two rounds passed with that
    code taken out, which is how this was found. What QEMU will not do is
    hand out a slot that is still enabled. So the keyboard goes back once for
    every slot its controller says it enabled - with the keyboard found at
    boot, one more than there are slots - and a driver that keeps them runs
    out before the last.
    """
    binary = os.path.join(os.path.dirname(image), "kosmos.bin")
    work = scratch.directory("x86-hotplug")
    path = os.path.join(work, "monitor")
    stick = os.path.join(work, "stick.img")     # `usb` may be running too

    with open(stick, "wb") as handle:
        handle.truncate(16 * 1024 * 1024)

    cmd = [QEMU, "-fw_cfg", "name=opt/kosmos/bar,string=top", "-fw_cfg", "name=opt/kosmos/look,string=endeavour", "-fw_cfg", "name=opt/kosmos/shadow,string=off", "-fw_cfg", "name=opt/kosmos/lock,string=none", "-fw_cfg", "name=opt/kosmos/chat,string=off", "-fw_cfg", "name=opt/kosmos/timeserver,string=off", "-M", "q35", "-m", "512M", "-no-reboot",
           "-display", "none", "-serial", "stdio",
           "-monitor", "unix:%s,server,nowait" % path,
           "-device", "qemu-xhci,id=usb0",
           "-device", "qemu-xhci,id=usb1",
           "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
           "-device", "usb-storage,bus=usb1.0,drive=stick",
           "-device", "usb-kbd,bus=usb0.0,id=kbd0",
           "-kernel", binary]

    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT,
                            stdin=subprocess.DEVNULL)
    heard = bytearray()

    # On a thread, for the pointer check's reason: a guest whose serial line
    # is not read stops inside `kputc` once the pipe is full.
    def drain():
        while True:
            chunk = os.read(proc.stdout.fileno(), 65536)

            if not chunk:
                return

            heard.extend(chunk)

    threading.Thread(target=drain, daemon=True).start()

    def since(mark):
        return heard[mark:].decode("utf-8", "replace").replace("\r", "")

    def wait_for(mark, pattern, seconds):
        until = time.time() + seconds

        while time.time() < until:
            if re.search(pattern, since(mark)):
                return True

            time.sleep(0.25)

        return False

    unplugged = (r'xhci: [0-9a-f]{2}:[0-9a-f]{2}\.[0-7] port (\d+): unplugged, '
                 r'0627:0001 "QEMU USB Keyboard"')
    named = (r'xhci: [0-9a-f]{2}:[0-9a-f]{2}\.[0-7] port (\d+): 0627:0001, '
             r'USB 2\.0, class 0, "QEMU USB Keyboard"')

    try:
        monitor = Monitor(path)

        if not wait_for(0, r"xhci: watching for devices plugged in and out",
                        90.0):
            check(False, "the USB driver never said it was watching for "
                         "devices:\n    " + repr(since(0)[-400:]))
            return

        boot = since(0)
        keyboard = re.search(r"xhci: ([0-9a-f]{2}:[0-9a-f]{2}\.[0-7]) port "
                             r"\d+: 0627:0001", boot)
        enabled = keyboard and re.search(
            r"xhci: %s runs: [^\n]* (\d+) slots enabled"
            % re.escape(keyboard.group(1)), boot)
        rounds = int(enabled.group(1)) if enabled else 0

        check(rounds >= 2,
              "the keyboard's controller did not say it enabled two slots or "
              "more, so there is nothing to run out of:\n    "
              + repr(boot[-600:]))

        # A failed round ends it: the next would start from a keyboard that
        # is not where the check thinks, and wait out both timeouts to say so.
        for round_ in range(1, rounds + 1):
            gone, new = "kbd%d" % (round_ - 1), "kbd%d" % round_

            mark = len(heard)
            monitor.ask("device_del " + gone)
            left = wait_for(mark, unplugged, 20.0)
            time.sleep(1.0)
            ports_left = re.findall(unplugged, since(mark))
            ok = left and len(ports_left) == 1

            check(ok, "round %d of %d: pulling the keyboard out did not bring "
                      "exactly one unplug line naming it:\n    %r"
                      % (round_, rounds, since(mark)[-400:]))

            if not ok:
                break

            mark = len(heard)
            monitor.ask("device_add usb-kbd,bus=usb0.0,port=1,id=" + new)
            came = wait_for(mark, named, 30.0)
            time.sleep(1.0)
            after = since(mark)
            ok = (came and re.findall(named, after) == ports_left
                  and not re.search(unplugged, after))

            check(ok, "round %d of %d: putting a keyboard back on port %s did "
                      "not name it there exactly once, with nothing "
                      "unplugged:\n    %r"
                      % (round_, rounds, ports_left[0], after[-600:]))

            if not ok:
                break

        #
        # **And each said where a person sees it** (`roadmap.md`,
        # *Notifications*): a notification from the USB driver for every
        # keyboard taken out and every one put back - and none for the
        # keyboard the machine started with, which is not news.
        #
        time.sleep(1.0)
        heard_all = since(0)
        watching_at = heard_all.find("xhci: watching for devices plugged in and out")
        gone_said = re.findall(r'notify: \d+ "QEMU USB Keyboard disconnected" from xhci',
                               heard_all)
        came_said = re.findall(r'notify: \d+ "QEMU USB Keyboard connected" from xhci',
                               heard_all)
        first = re.search(r'notify: \d+ "', heard_all)
        first_said = first.start() if first else -1

        check(len(gone_said) == round_ and len(came_said) == round_
              and (first_said < 0 or first_said > watching_at),
              "the keyboards taken out and put back were not each said as a "
              "notification, or the one at boot was: %d out, %d in, for %d "
              "rounds" % (len(gone_said), len(came_said), round_))

        monitor.close()
    finally:
        proc.kill()
        proc.wait()


def usb_hub(image, check):
    """**Devices behind a hub** (`usb.md` §13): the Surface Go's one port
    takes a hub, and nothing behind it was seen.

    QEMU's hub, eight ports, on the first controller: a stick holding
    `/Home` on hub port 1 and a mouse on port 2 at boot, with no word naming
    `/Home`, so the disk server has to find it by searching. The mouse moves
    the pointer, `diskinfo` names the stick's partition, and a file is saved
    there. A keyboard plugged into port 3 while the machine runs is named;
    then the hub is pulled out, and every device behind it is said to have
    left with it.
    """
    stick = scratch.path("x86-usb-hub.img")
    stick_with_home(stick)

    machine = PluggedMachine(image, (
        "-device", "qemu-xhci,id=usb0",
        "-device", "usb-hub,bus=usb0.0,port=1,id=hub",
        "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
        "-device", "usb-storage,bus=usb0.0,port=1.1,drive=stick,id=st",
        "-device", "usb-mouse,bus=usb0.0,port=1.2,id=m0"))

    try:
        if not machine.wait_for(0, r"xhci: watching for devices plugged in and out", 90):
            check(False, "the USB driver never said it was watching")
            return

        said = machine.since(0)
        check(re.search(r"port \d+: a hub with 8 ports", said) is not None,
              "the hub was not named with its 8 ports: %r"
              % [l for l in said.splitlines() if "xhci" in l][-6:])
        check(re.search(r"port \d+, hub port 1: a Full-speed device, route 00001", said)
              is not None
              and re.search(r"port \d+, hub port 2: a Full-speed device, route 00002", said)
              is not None,
              "the stick and the mouse behind the hub were not found: %r"
              % [l for l in said.splitlines() if "hub port" in l])

        listed = re.search(r"Mouse #(\d+): QEMU HID Mouse", machine.monitor.ask("info mice", quiet=0.3))

        if listed:
            machine.monitor.ask("mouse_set " + listed.group(1), quiet=0.3)

        mark = machine.mark()

        for i in range(20):
            machine.monitor.ask("mouse_move %d 0" % (3 if i % 2 == 0 else -3), quiet=0.05)

            if "the mouse's first report" in machine.since(mark):
                break

        check(re.search(r"the mouse's first report: buttons 0, moved -?3,0",
                        machine.since(mark)) is not None,
              "the mouse behind the hub sent nothing the driver read")

        came, out = machine.typed("diskinfo", r"disk:")
        check(came and "on the Kosmos partition on USB unit 0" in out,
              "diskinfo did not find /Home on the stick behind the hub: %r"
              % [l for l in out.splitlines() if "disk" in l])

        came, out = machine.typed("save behind.txt behind a hub", r"saved|save:")
        came2, out2 = machine.typed("cat /Home/behind.txt", r"behind a hub|cat:")
        check(came2 and "behind a hub" in out2,
              "a file saved to the stick behind the hub did not read back: %r %r"
              % (out[-200:], out2[-200:]))

        mark = machine.mark()
        machine.monitor.ask("device_add usb-kbd,bus=usb0.0,port=1.3,id=k0")
        check(machine.wait_for(mark, r"port \d+, hub port 3: 0627:0001, USB 2.0, class 0, \"QEMU USB Keyboard\"", 15),
              "a keyboard plugged into the hub while it ran was not named: %r"
              % [l for l in machine.since(mark).splitlines() if "xhci" in l][-4:])

        mark = machine.mark()
        machine.monitor.ask("device_del hub")
        gone = machine.wait_for(mark, r"port \d+: unplugged, 0409:55aa", 15)
        left = machine.since(mark)
        check(gone and all(re.search(r"port \d+, hub port %d: unplugged[^\n]*\n[\s\S]*"
                                     r"port \d+: unplugged, 0409:55aa" % p, left)
                           for p in (1, 2, 3)),
              "pulling the hub out did not say the three devices behind it left: %r"
              % [l for l in left.splitlines() if "unplugged" in l])
    finally:
        machine.close()


def usb_mouse_recovers(image, check):
    """**A mouse's report that fails is asked for again** (`testing.md`
    18.376; Diego's M700, whose mouse the driver gave up after one USB
    Transaction Error, 2,998 seconds and 48,726 reports in).

    QEMU's mouse never fails a report, so `opt/kosmos/mousefault=once` has
    the driver take the first good one for a Transaction Error. What follows
    is the real recovery: the endpoint stopped, its dequeue pointer set past
    the request, the report asked for again - and the mouse read again, its
    movements reaching the pointer, rather than "not read again until it is
    plugged in again".
    """
    machine = PluggedMachine(image, ("-device", "qemu-xhci,id=usb0",
                                     "-device", "usb-mouse,bus=usb0.0,port=1,id=m0",
                                     "-fw_cfg", "name=opt/kosmos/mousefault,string=once"))

    try:
        if not machine.wait_for(0, r"xhci: watching for devices plugged in and out", 90):
            check(False, "the USB driver never said it was watching")
            return

        check(machine.wait_for(0, r"taken for a Transaction Error, as opt/kosmos/mousefault asks", 5),
              "the driver did not say it took the mouse fault option")

        listed = re.search(r"Mouse #(\d+): QEMU HID Mouse", machine.monitor.ask("info mice", quiet=0.3))

        if listed:
            machine.monitor.ask("mouse_set " + listed.group(1), quiet=0.3)

        mark = machine.mark()

        for i in range(40):
            machine.monitor.ask("mouse_move %d 0" % (3 if i % 2 == 0 else -3), quiet=0.05)

            if re.search(r"read again after its report failed", machine.since(mark)):
                break

        said = machine.since(mark)
        check(re.search(r"port \d+: the mouse's report failed: USB Transaction Error \(4\); "
                        r"asked for again, 1 of 5", said) is not None,
              "the failed report was not asked for again: %r"
              % [l for l in said.splitlines() if "xhci" in l][-4:])
        check(re.search(r"port \d+: read again after its report failed", said) is not None
              and re.search(r"the mouse's first report: buttons 0, moved -?3,0", said) is not None,
              "the mouse was not read again after its report failed: %r"
              % [l for l in said.splitlines() if "xhci" in l][-4:])
        check("not read again until it is plugged in again" not in said,
              "the mouse was given up after one failed report")
    finally:
        machine.close()


def memdisk(image, check):
    """Boots with a disk the loader handed over, and reads a file off it.

    **The disk a ThinkPad gets its game data from**, and the path it takes:
    GRUB loads a kfs image from the USB stick into memory as a module, and
    `hal/pc/memdisk.c` presents that memory as the board's block device.
    QEMU's `-kernel` does the loader's half with `-initrd`, which puts the
    image in memory as a Multiboot 1 module - so this is everything from the
    kernel finding the module to the filesystem mounting it, without the
    firmware.

    **An empty NVMe drive is attached as well.** The loader's disk is meant
    to win over a real drive, and the drive holds nothing, so a file that
    comes back could only have come out of the module. It also catches the
    module's pages being handed to the allocator: the first processes would
    be built on top of the disk, and the file would not survive to be read.
    """
    here = os.path.dirname(os.path.abspath(__file__))
    lua = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(image))),
                       "host", "lua")
    work = scratch.directory()
    marker = os.path.join(work, "marker.txt")
    disk = os.path.join(work, "loader-disk.img")
    drive = os.path.join(work, "empty-nvme.img")

    with open(marker, "w") as handle:
        handle.write("carried in by the loader, not the drive\n")

    made = subprocess.run([lua, os.path.join(here, "kfs.lua"), "create", disk,
                           "8", marker + ":/Home/marker.txt"],
                          capture_output=True, text=True)

    if made.returncode != 0:
        check(False, "kfs.lua could not make the loader's disk: "
              + (made.stderr or made.stdout).strip())
        return

    with open(drive, "wb") as handle:
        handle.truncate(64 * 1024 * 1024)

    extra = ("-initrd", disk,
             "-drive", "file=%s,format=raw,if=none,id=nvme0" % drive,
             "-device", "nvme,drive=nvme0,serial=kosmos")

    out = boot(image, None, 90.0, extra=extra,
               typed=("diskinfo", "cat /Home/marker.txt"))

    if out is None:
        check(False, "the machine would not boot with a disk from the loader")
        return

    check("a disk from the loader: 8192 KB" in out,
          "the boot log did not name the loader's disk, so the module was "
          "never captured: "
          + next((l.strip() for l in out.splitlines() if "loader" in l),
                 "nothing was said about a loader at all"))

    check("disk: 16384 sectors" in out,
          "`diskinfo` did not report the loader's 8 MB disk as 16384 sectors, "
          "so the module was not the disk that was bound: "
          + next((l.strip() for l in out.splitlines() if "disk:" in l),
                 "nothing was said about a disk at all"))

    check("carried in by the loader, not the drive" in out,
          "the file on the loader's disk did not come back - either the "
          "module was never read, or the allocator was given its pages and "
          "something was built on top of it")



def synth_start(image, check):
    """The Synth Kit started thirty times, each a program's first start.

    A note posted while the kit's thread had not yet taken the song was
    dropped - the thread plays nothing without a song - and Flight's engine
    was heard silent in about one gate in three: `rendered` counting and the
    peak at nought (`testing.md` 18.983). `synthstart` opens the sound,
    starts the thread, hands it a song and a held note in Flight's order, and
    says whether the note was heard; on four processors, so the thread runs
    beside the program that is handing it things.
    """
    rounds = 30
    out = boot(image, None, 240.0, typed=["synthstart"] * rounds, extra=(
        "-smp", "4",
        "-device", "ich9-intel-hda",
        "-device", "hda-output,audiodev=a0",
        "-audiodev", "none,id=a0",
    ))

    if out is None:
        check(False, "the machine would not boot with an HDA controller")
        return

    said = re.findall(r"synthstart: (heard|silent|no sound[^\r\n]*)", out)
    silent = [w for w in said if w != "heard"]
    print("synth_start: %d starts, %d heard, %d not"
          % (len(said), len(said) - len(silent), len(silent)))
    check(len(said) == rounds and not silent,
          "of %d starts of the Synth Kit, %d said and %d were not heard: %r"
          % (rounds, len(said), len(silent), silent[:3]))


def audio_restart(image, check):
    """**The audio server killed while a kit's thread plays through it**
    (`docs/restart.md`, step 4).

    `audiorestart` opens a stream called Survivor, turns it down to 77, and
    has the Synth Kit play a held note into it from its own thread; then it
    ends the audio server. init starts it again with the page it keeps; the
    program's audio client, which tends every ring it opened, finds the
    ring's periods waiting untaken and opens it again under the number it
    had; and the kit's thread, told nothing, is taken from again.

    The checks: init started the server again; the stream is listed again
    under its own number with its fader at 77, within five seconds; the
    thread rendered on afterwards with a peak above nought; and the close
    that followed reached the stream it has now.
    """
    out = boot(image, None, 120.0, typed=["audiorestart"], extra=(
        "-device", "ich9-intel-hda",
        "-device", "hda-output,audiodev=a0",
        "-audiodev", "none,id=a0",
    ))

    if out is None:
        check(False, "the machine would not boot with an HDA controller")
        return

    said = re.search(r"audiorestart: back as (\d+), was (\d+), gain (\d+), after "
                     r"(\d+) ms; rendered (\d+) more, peak ([0-9.]+); closed (\w+)", out)
    told = "\n    ".join(l for l in out.splitlines()
                         if "audiorestart" in l or l.startswith("init: the audio"))

    check("init: the audio server started again" in out,
          "init did not start the audio server again:\n    " + told)
    check(said is not None,
          "the stream did not come back after the audio server was killed:\n    " + told)

    if said is not None:
        print("audio_restart: back after %s ms, %s frames rendered after"
              % (said.group(4), said.group(5)))
        check(said.group(1) == said.group(2),
              "the stream came back as %s, not under its own number %s"
              % (said.group(1), said.group(2)))
        check(said.group(3) == "77",
              "the stream came back with its fader at %s, not the 77 it had"
              % said.group(3))
        check(int(said.group(5)) >= 16384 and float(said.group(6)) > 0.01,
              "the kit's thread was not taken from again: %s frames rendered, "
              "peak %s" % (said.group(5), said.group(6)))
        check(said.group(7) == "true",
              "the stream was still listed after it was closed: the close "
              "named a number it no longer had")


def audio_clock(image, check):
    """**The media clock, idle, playing and across a restart**
    (`docs/mediagraph.md`, G1).

    `audioclock` maps the clock page the audio server writes and reads it
    with no message, held to the machine's counter. The checks: with nothing
    playing it goes on at its rate - a reader works that out from the last
    pair, so it is exact; with a held note playing it follows the output,
    which QEMU's silent audio device takes at about real time; it never goes
    back, sampled every tenth of a second throughout; and when the server is
    ended mid-note and init starts it again, media time carries on from
    where the counter says it should be, neither reset nor jumped, and goes
    on at its rate after.
    """
    out = boot(image, None, 120.0, typed=["audioclock"], extra=(
        "-device", "ich9-intel-hda",
        "-device", "hda-output,audiodev=a0",
        "-audiodev", "none,id=a0",
    ))

    if out is None:
        check(False, "the machine would not boot with an HDA controller")
        return

    said = re.search(r"audioclock: rate (\d+); idle ([0-9.]+) fed (\w+); playing "
                     r"([0-9.]+) fed (\w+); restart back (\w+) off (-?\d+) ms, "
                     r"after ([0-9.]+) written (\d+) ms ago; back steps (\d+)", out)
    told = "\n    ".join(l for l in out.splitlines()
                         if "audioclock" in l or l.startswith("init: the audio"))

    check(said is not None, "the clock was not read through:\n    " + told)

    if said is None:
        return

    print("audio_clock: idle %s, playing %s, %s ms off after a restart, %s after"
          % (said.group(2), said.group(4), said.group(7), said.group(8)))
    check(int(said.group(1)) > 0, "the clock has no rate")
    check(0.97 <= float(said.group(2)) <= 1.03,
          "with nothing playing media time went at %s of the counter's pace, "
          "not 1" % said.group(2))
    check(said.group(3) == "false", "the clock said it was fed with nothing playing")
    check(0.85 <= float(said.group(4)) <= 1.15 and said.group(5) == "true",
          "while a note played media time went at %s of the counter's pace "
          "(fed %s)" % (said.group(4), said.group(5)))
    check(said.group(6) == "true", "the stream did not come back after the restart")
    check(abs(int(said.group(7))) <= 250,
          "after a restart media time was %s ms from where it should have been"
          % said.group(7))
    check(0.85 <= float(said.group(8)) <= 1.15,
          "after the restart media time went at %s of the counter's pace"
          % said.group(8))
    check(int(said.group(9)) <= 200,
          "after the restart the clock's page was last written %s ms before: "
          "the server that came back is not writing the page programs read"
          % said.group(9))
    check(said.group(10) == "0", "media time went back %s times" % said.group(10))


def sound_eapd(image, check):
    """**A pin that controls an amplifier's power has it switched on.**

    EAPD/BTL Enable, section 7.3.3.16 of the HDA specification: bit 1 of verb
    70Ch powers the amplifier a pin feeds. The ThinkPad's speaker and headphone
    pins are EAPD Capable, and nothing set it - the codec took the samples and
    made no sound. QEMU's codec has no such pin, so `opt/kosmos/hdaeapd=1` has
    the driver take its output pin for one.

    **And QEMU's codec keeps no EAPD/BTL register** - it reads back 0 whatever
    was written - so the write is seen where it arrives instead: with
    `debug=1` the codec names every verb it does not handle, and 70Ch is one.
    That has to carry bit 1; sound has to come up; and the pin's line has to
    say what EAPD/BTL reads back. What QEMU cannot say is whether that makes a
    speaker audible; only the ThinkPad can.
    """
    out = boot(image, None, 90.0, extra=(
        "-device", "ich9-intel-hda",
        "-device", "hda-output,audiodev=a0,debug=1",
        "-audiodev", "none,id=a0",
        "-fw_cfg", "name=opt/kosmos/hdaeapd,string=1",
    ))

    if out is None:
        check(False, "the machine would not boot with a pin taken for EAPD")
        return

    wrote = [int(m.group(1), 16) for m in re.finditer(
        r"nid \d+ \(\w+\), verb 0x70c, payload 0x([0-9a-f]+)", out)]

    check(any(w & 0x2 for w in wrote),
          "the pin taken for EAPD was not sent 70Ch with EAPD, bit 1, set: "
          + ("sent " + ", ".join("0x%x" % w for w in wrote) if wrote
             else "70Ch never arrived at the codec"))

    # QEMU's debug lines land in the middle of the kernel's, so the pin's line
    # is looked for in pieces rather than whole.
    check("sound: Intel HDA" in out
          and "the codec drives pin 0x" in out and "EAPD/BTL 0x" in out,
          "sound did not come up with a pin taken for EAPD, or the pin's line "
          "did not say what EAPD/BTL reads back: "
          + "; ".join(l.strip() for l in out.splitlines()
                      if "codec drives" in l or "sound:" in l)[:400])


def sound_slow_codec(image, check):
    """**A codec that is slow after reset is waited for, in milliseconds.**

    The HDA driver gave the codec half a million reads, and on the ThinkPad
    sound came up on one boot and not the next with nothing changed: a fast
    processor finishes those reads in a few milliseconds. QEMU's codec answers
    at once, so `opt/kosmos/hdaslow=150` holds back what it announces and
    answers until 150 ms after the controller leaves reset. The driver has to
    wait that out, bring sound up, and say how long the codec took.
    """
    out = boot(image, None, 90.0, extra=(
        "-device", "ich9-intel-hda",
        "-device", "hda-output,audiodev=a0",
        "-audiodev", "none,id=a0",
        "-fw_cfg", "name=opt/kosmos/hdaslow,string=150",
    ))

    if out is None:
        check(False, "the machine would not boot with a slow HDA codec")
        return

    said = [l.strip() for l in out.splitlines()
            if "codec" in l or "sound" in l]
    took = re.search(r"the codec announced itself (\d+) ms after reset, and "
                     r"answered its root node in (\d+) ms", out)

    check("sound: Intel HDA" in out and took is not None
          and int(took.group(1)) >= 150,
          "a codec held back for 150 ms after reset was not waited for: "
          + ("; ".join(said[:4]) or "nothing was said about sound"))


def sound(image, check):
    """Boots with a real HDA controller, plays a tone, and listens."""
    wav = scratch.path("x86-hda.wav")

    if os.path.exists(wav):
        os.remove(wav)

    out = boot(image, "beep", 90.0, extra=(
        "-device", "ich9-intel-hda",
        "-device", "hda-output,audiodev=a0",
        "-audiodev", "wav,id=a0,path=" + wav,
    ))

    if out is None:
        check(False, "the machine would not boot with an HDA controller")
        return

    check("sound: Intel HDA" in out,
          "an ich9-intel-hda was on the bus and the driver did not take it: "
          + next((l.strip() for l in out.splitlines() if "sound" in l),
                 "nothing was said about sound at all"))

    # **And where the sound goes, said on a machine that plays it**: the
    # converter and the pin, and the pins' configuration after it. The
    # ThinkPad played with its meter moving and was silent, and this line is
    # what says which pin the codec was playing into.
    check(re.search(r"the codec plays converter 0x[0-9a-f]{2} through pin "
                    r"0x[0-9a-f]{2}", out) is not None
          and re.search(r"codec node 0x[0-9a-f]{2} is a pin, output, pin caps "
                        r"0x[0-9a-f]{8}, config 0x[0-9a-f]{8}", out) is not None,
          "the HDA driver played without saying which converter and pin, and "
          "what the pin is: "
          + "; ".join(l.strip() for l in out.splitlines() if "codec" in l)[:400])

    # **And what the pin was set to, read back**: a pin made to play says what
    # the codec kept of its control, rather than what was written to it.
    check(re.search(r"the codec drives pin 0x[0-9a-f]{2}: control 0x[0-9a-f]{8}",
                    out) is not None,
          "the HDA driver did not say what its output pin was set to: "
          + "; ".join(l.strip() for l in out.splitlines() if "codec" in l)[:400])

    check(re.search(r"beep: %d Hz, \d+ ms of sound" % TONE_HZ, out) is not None,
          "`beep` did not report that it had played anything")

    if not os.path.exists(wav):
        check(False, "nothing was written to the capture file at all")
        return

    ms, hz, stray = tone(wav)
    os.remove(wav)

    #
    # **A tone stretched, heard twice before it is believed.** Under the
    # whole gate QEMU's HDA model has given a tone 7 to 9% low and as much
    # too long - 410 Hz and 365 ms, 403 and 371, 396 and 377 (0.11.489 twice,
    # 0.11.498) - and alone it is exact: the host, not the driver. A driver
    # playing at the wrong rate - 44.1 kHz where 48 was asked - stretches the
    # tone by the same 8%, so the bound is not widened; it is wrong on every
    # boot, and a host's stall lands on one. So one boot more, said.
    #
    if abs(hz - TONE_HZ) > 4 or abs(ms - TONE_MS) > 25:
        print("sound: the capture was %d Hz and %d ms against %d and %d - "
              "played again, in case the host stretched it" % (hz, ms, TONE_HZ, TONE_MS))
        out = boot(image, "beep", 90.0, extra=(
            "-device", "ich9-intel-hda",
            "-device", "hda-output,audiodev=a0",
            "-audiodev", "wav,id=a0,path=" + wav,
        ))

        if out is None or not os.path.exists(wav):
            check(False, "the second boot to play the tone again gave nothing")
            return

        ms, hz, stray = tone(wav)
        os.remove(wav)

    check(abs(hz - TONE_HZ) <= 4,
          "the captured tone is %d Hz and `beep` played %d" % (hz, TONE_HZ))
    check(abs(ms - TONE_MS) <= 25,
          "the captured tone is %d ms and `beep` played %d" % (ms, TONE_MS))
    check(stray == 0,
          "%d samples outside the tone are not silent, which is a period "
          "the ring played more than once" % stray)

    #
    # **And that the controller is raising its line**, which the capture
    # above cannot tell you.
    #
    # A cyclic buffer plays whether or not anybody is listening for the
    # interrupt, so a driver whose handler never runs produces a tone that
    # sounds correct - the ring is refilled by whoever polls the read
    # pointer. What it does *not* produce is a period retired on time, and
    # what nothing produces is the zeroing that keeps an underrun silent.
    #
    # `audiolag` asks the machine directly: one line raised per period, and
    # the queue floor above zero rather than the four-out-of-four a stream
    # that never filled would report.
    #
    lag = boot(image, "audiolag", 120.0, extra=(
        "-device", "ich9-intel-hda",
        "-device", "hda-output,audiodev=a0",
        "-audiodev", "none,id=a0",
    ))

    if lag is None:
        check(False, "the machine would not run `audiolag` with HDA")
        return

    raised = re.search(r"raised its line (\d+) times for (\d+) periods", lag)

    check(raised is not None, "`audiolag` did not report the interrupt count")

    if raised:
        lines, periods = int(raised.group(1)), int(raised.group(2))

        #
        # **About one per period, not exactly one.** The count is read
        # after the last period is queued and before the device has
        # necessarily finished with it, so the boundary moves by one or two
        # between runs - 401 and 399 have both been seen for 400 periods.
        # An exact comparison failed on the second of those and said the
        # handler was not running, which was not true of anything.
        #
        # The tolerance is wide enough for the boundary and nowhere near
        # wide enough to miss what this is for: virtio-sound raises 194
        # times for the same 400 periods, because that device services two
        # periods per interrupt. Half is the failure; a couple either way
        # is the measurement.
        #
        check(lines >= periods * 9 // 10,
              "the controller raised its line %d times for %d periods; the "
              "handler is not running once per period" % (lines, periods))

    check("UNDERRUNS 0" in lag,
          "the HDA ring underran: "
          + next((l.strip() for l in lag.splitlines() if "UNDERRUNS" in l),
                 "and said nothing about it"))

    floor = re.search(r"queue floor (\d+) of (\d+) periods", lag)

    check(floor is not None and 0 < int(floor.group(1)) <= int(floor.group(2)),
          "the queue floor is not a number between one and the device depth, "
          "which means the depth this driver reports is not the HAL's")


#
# **The pointer a laptop has, and the serial port it does not.**
#
# Every other boot in this file has a COM1, because QEMU gives a machine one
# unless told not to, and either a virtio tablet or no pointer at all. The
# first real machine had neither: its pointer is a TrackPoint on the i8042's
# auxiliary port, and it has no serial port - which mattered more than
# anything about the pointer. An I/O port nothing answers reads 0xFF, and
# 0xFF in a 16550's line status register says a byte has arrived. The
# console read a phantom byte for ever, never slept, and posted keys that
# pushed every mouse release out of the focused window's queue: a core at
# 100% and buttons that went down and never came up, on a machine that
# booted and typed perfectly.
#
# So two boots, both straight into the desktop on the 8259 the laptop uses
# and with QEMU's PS/2 mouse as the only pointer:
#
#   - with COM1, where the log can be read: the auxiliary port is bound, and
#     a click on the Deskbar's button - driven through the monitor as
#     relative counts, which is what a TrackPoint sends - opens its menu;
#   - without COM1, where nothing can be read: the machine halts between
#     events, sampled from QEMU's own `HLT=` rather than from anything the
#     guest says about itself, and the same click opens the same menu,
#     found in a screendump.
#
# **What each check is known to catch, because both were run against the
# build before the fix.** The idle check failed there - HLT=1 in 0 of 40
# samples - with either queue policy in `wm.lua`. The menu check did not:
# with the phantom port put back the click still opened the menu here,
# because whether a release is lost depends on where it lands in a queue the
# flood is filling, and this harness's timing does not land it there on
# demand. So the menu check is the end-to-end claim that a click works on a
# machine with no serial port, and the idle check is the test of the fault.
#
MOUSE_SPEED = 32        # `pointer_scale` in hal/pc/i8042.c: units per count
POINTER_RANGE = 32767   # the range it reports, which the wm maps to pixels


class Monitor:
    """QEMU's human monitor over a socket: a command in, whatever it said."""

    def __init__(self, path):
        for _ in range(400):
            self.sock = socket.socket(socket.AF_UNIX)

            try:
                self.sock.connect(path)
                break
            except OSError:
                self.sock.close()
                time.sleep(0.05)
        else:
            raise RuntimeError("QEMU's monitor never opened at " + path)

        self.sock.settimeout(0.05)
        self.ask("")

    def ask(self, line, quiet=0.15):
        """Sends a line and returns what came back before it went quiet."""
        self.sock.sendall((line + "\n").encode())
        out, heard = b"", time.time()

        while time.time() - heard < quiet:
            try:
                chunk = self.sock.recv(65536)
            except socket.timeout:
                continue

            if not chunk:
                break

            out += chunk
            heard = time.time()

        return out.decode("utf-8", "replace")

    def screendump(self, path):
        """Width, height and RGB bytes of the screen, or None."""
        self.ask("screendump " + path, quiet=0.5)

        for _ in range(100):
            if os.path.exists(path):
                picture = parse_ppm(open(path, "rb").read())

                if picture is not None:
                    return picture

            time.sleep(0.1)

        return None

    def close(self):
        self.sock.close()


def parse_ppm(data):
    """Width, height and pixels of a binary PPM, or None if it is short."""
    fields, at = [], 0

    while len(fields) < 4:
        while at < len(data) and data[at:at + 1].isspace():
            at += 1

        start = at

        while at < len(data) and not data[at:at + 1].isspace():
            at += 1

        if start == at:
            return None

        fields.append(data[start:at])

    width, height = int(fields[1]), int(fields[2])
    pixels = data[at + 1:]

    if fields[0] != b"P6" or len(pixels) < width * height * 3:
        return None

    return width, height, pixels


def click(monitor, x, y, width, height):
    """Moves the pointer to a screen pixel in relative counts, and clicks."""

    # To the corner first, so where it starts is known rather than assumed:
    # the driver clamps at its range, so enough movement up and to the left
    # is exactly the origin however far the pointer had wandered.
    for _ in range(24):
        monitor.ask("mouse_move -100 -100", quiet=0.03)

    # The window manager maps the driver's range onto the screen and the
    # driver multiplies each count by its speed, so this undoes both. Down
    # is positive here; QEMU turns it into PS/2's convention, where up is.
    need_x = -(-(x * POINTER_RANGE // (width - 1) + 1) // MOUSE_SPEED)
    need_y = -(-(y * POINTER_RANGE // (height - 1) + 1) // MOUSE_SPEED)

    while need_x > 0 or need_y > 0:
        step_x, step_y = min(need_x, 60), min(need_y, 60)
        monitor.ask("mouse_move %d %d" % (step_x, step_y), quiet=0.03)
        need_x, need_y = need_x - step_x, need_y - step_y

    time.sleep(1.5)
    monitor.ask("mouse_button 1", quiet=0.03)
    time.sleep(0.25)
    monitor.ask("mouse_button 0", quiet=0.03)


def pointer(image, check):
    """Clicks the Deskbar's button through a PS/2 mouse, with and without COM1."""
    binary = os.path.join(os.path.dirname(image), "kosmos.bin")
    work = scratch.directory("x86-pointer")

    def start(serial):
        path = os.path.join(work, "monitor-" + serial)
        cmd = [QEMU, "-fw_cfg", "name=opt/kosmos/bar,string=top", "-fw_cfg", "name=opt/kosmos/look,string=endeavour", "-fw_cfg", "name=opt/kosmos/shadow,string=off", "-fw_cfg", "name=opt/kosmos/lock,string=none", "-fw_cfg", "name=opt/kosmos/chat,string=off", "-fw_cfg", "name=opt/kosmos/timeserver,string=off", "-M", "q35,vmport=off", "-m", "512M", "-no-reboot",
               "-display", "none", "-vga", "none", "-device", "ramfb",
               "-monitor", "unix:%s,server,nowait" % path,
               "-serial", serial,
               "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop",
               "-fw_cfg", "name=opt/kosmos/irq,string=pic",
               "-kernel", binary]

        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT,
                                stdin=subprocess.DEVNULL)
        heard = bytearray()

        # On a thread, because a guest whose serial line is not read stops
        # inside `kputc` once the pipe is full - the lesson the display
        # harness learned first.
        def drain():
            while True:
                chunk = os.read(proc.stdout.fileno(), 65536)

                if not chunk:
                    return

                heard.extend(chunk)

        threading.Thread(target=drain, daemon=True).start()
        return proc, Monitor(path), heard

    def said(heard):
        return heard.decode("utf-8", "replace")

    def wait_for(heard, pattern, seconds):
        until = time.time() + seconds

        while time.time() < until:
            found = re.search(pattern, said(heard))

            if found:
                return tuple(int(v) for v in found.groups())

            time.sleep(0.25)

        return None

    # 1. With COM1, where the machine can say what happened.
    proc, monitor, heard = start("stdio")
    began = time.time()

    try:
        deskbar = wait_for(heard, r"wm: window Deskbar at (\d+),(\d+) (\d+)x(\d+)",
                           120.0)
        to_desktop = time.time() - began

        check("pointer: the i8042 auxiliary port" in said(heard),
              "with no tablet on the machine the board did not bind the "
              "i8042's auxiliary port, so QEMU's PS/2 mouse reaches nothing")

        check(deskbar is not None,
              "booted into the desktop, the Deskbar never opened a window")

        if deskbar is None:
            return

        # The rest of the login windows placed first, so none of them lands
        # on the button after the pointer has got there.
        time.sleep(6.0)

        screen = monitor.screendump(os.path.join(work, "geometry.ppm"))

        check(screen is not None, "QEMU would not screendump the desktop")

        if screen is None:
            return

        width, height = screen[0], screen[1]

        #
        # The Kosmos end of the bar, not the middle of it.
        #
        # This was the centre of the Deskbar's window plus 24, which was the
        # button when the Deskbar was a small window in the top-right
        # corner. It is the strip across the whole top now - `0,0 1920x36` -
        # so the centre is somewhere among the buttons for running windows,
        # and a click there raises an application instead of opening the
        # menu. The menu is at the left, where the Kosmos button is.
        #
        at_x, at_y = deskbar[0] + 40, deskbar[1] + 18

        click(monitor, at_x, at_y, width, height)

        menu = wait_for(heard, r"wm: menu of Deskbar at (\d+),(\d+) (\d+)x(\d+)",
                        20.0)

        check(menu is not None,
              "a click on the Deskbar's button through QEMU's PS/2 mouse "
              "opened no menu; the driver and the window manager said: "
              + " | ".join(l.strip() for l in said(heard).splitlines()
                           if "i8042" in l or "wm: button" in l
                           or "not collecting" in l)[-400:])
    finally:
        monitor.close()
        proc.kill()
        proc.wait()

    if menu is None:
        return

    # 2. Without COM1, which is the machine the fault was on.
    proc, monitor, _ = start("none")

    try:
        # Nothing to wait on, so as long again as the first boot took and
        # then some. A machine slower than that fails the menu check below,
        # which says so.
        time.sleep(max(30.0, 2.5 * to_desktop + 10.0))

        halted = 0

        for _ in range(40):
            if "HLT=1" in monitor.ask("info registers"):
                halted += 1

            time.sleep(0.1)

        check(halted >= 10,
              "with no serial port the machine never idles - HLT=1 in %d of "
              "40 samples, where the same desktop with one halts in most - so "
              "something is reading a device that is not there as input"
              % halted)

        mx, my, mw, mh = menu
        before = monitor.screendump(os.path.join(work, "before.ppm"))

        click(monitor, at_x, at_y, width, height)
        time.sleep(5.0)

        after = monitor.screendump(os.path.join(work, "after.ppm"))
        changed = 0

        if before and after:
            for y in range(my, min(my + mh, height)):
                for x in range(mx, min(mx + mw, width)):
                    i = (y * width + x) * 3

                    if before[2][i:i + 3] != after[2][i:i + 3]:
                        changed += 1

        check(before is not None and after is not None,
              "QEMU would not screendump the desktop with no serial port")

        check(changed * 3 > mw * mh,
              "with no serial port a click on the Deskbar's button opened no "
              "menu: %d of the %d pixels where it opens changed"
              % (changed, mw * mh))
    finally:
        monitor.close()
        proc.kill()
        proc.wait()


def power_button(image, check):
    """The power button, pressed: a key, the desktop shut down, and S5.

    QEMU's `system_powerdown` is the button - it sets PWRBTN_STS in the
    ICH9's PM1 status, which it does only once the enable is set, as
    `ec.c` sets it after switching to ACPI mode. From there it is the path
    the ThinkPad's button takes: `ec_tick` hears it and queues `KEY_POWER`,
    the window manager takes that key and shuts down as the Deskbar's menu
    does, and `hal_power_off` writes the DSDT's sleep type to the FADT's
    PM1a control - which QEMU answers by exiting. A machine that is still
    running afterwards failed somewhere along that line, and the log says
    where.

    **And no press before the press.** The status is cleared at boot, so a
    button the firmware saw before Kosmos did is not a shutdown the moment
    the desktop comes up; the log is read for one first.
    """
    binary = os.path.join(os.path.dirname(image), "kosmos.bin")
    work = scratch.directory("x86-power")
    path = os.path.join(work, "monitor")
    cmd = [QEMU, "-fw_cfg", "name=opt/kosmos/bar,string=top", "-fw_cfg", "name=opt/kosmos/look,string=endeavour", "-fw_cfg", "name=opt/kosmos/shadow,string=off", "-fw_cfg", "name=opt/kosmos/lock,string=none", "-fw_cfg", "name=opt/kosmos/chat,string=off", "-fw_cfg", "name=opt/kosmos/timeserver,string=off", "-M", "q35,vmport=off", "-m", "512M", "-no-reboot",
           "-display", "none", "-vga", "none", "-device", "ramfb",
           "-monitor", "unix:%s,server,nowait" % path,
           "-serial", "stdio",
           "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop",
           "-kernel", binary]

    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT,
                            stdin=subprocess.DEVNULL)
    heard = bytearray()

    def drain():
        while True:
            chunk = os.read(proc.stdout.fileno(), 65536)

            if not chunk:
                return

            heard.extend(chunk)

    threading.Thread(target=drain, daemon=True).start()
    monitor = Monitor(path)

    def said():
        return heard.decode("utf-8", "replace")

    try:
        until = time.time() + 120.0

        while time.time() < until and "wm: window Deskbar at" not in said():
            time.sleep(0.25)

        check("wm: window Deskbar at" in said(),
              "booted into the desktop, the Deskbar never opened a window")

        if "wm: window Deskbar at" not in said():
            return

        check("acpi: switched to ACPI mode" in said(),
              "the machine never switched to ACPI mode, so its power button "
              "is the firmware's")

        # The rest of the desktop settled, and a moment for a stale press to
        # show itself if the status was not cleared.
        time.sleep(4.0)

        check("acpi: the power button\n" not in said().replace("\r", ""),
              "the power button was heard before anybody pressed it")

        monitor.ask("system_powerdown")

        try:
            proc.wait(timeout=30.0)
        except subprocess.TimeoutExpired:
            pass

        time.sleep(0.3)
        text = said().replace("\r", "")

        check("acpi: the power button\n" in text,
              "QEMU pressed the power button and the kernel never heard it")
        check("wm: the power button - shutting down" in text,
              "the kernel heard the power button and the window manager "
              "never took the key")
        check("deskbar: battery" not in text,
              "a machine with no battery to read showed one in the "
              "Deskbar: "
              + next((l for l in text.splitlines() if "deskbar: battery" in l),
                     ""))
        check(proc.poll() is not None,
              "the machine is still running after the power button - S5 "
              "was not entered:\n"
              + "\n".join(l for l in text.splitlines()
                          if "acpi:" in l or "power" in l)[-800:])
    finally:
        monitor.close()
        proc.kill()
        proc.wait()


def battery(image, check):
    """The battery, from the kernel's reading to the Deskbar's words.

    q35 has no embedded controller, so the reading is `opt/kosmos/battery`'s
    - the one input the kernel takes for a test instead of the ThinkPad's
    registers, and says so at boot - and everything above it is what runs on
    the ThinkPad: `hal_battery_read`, `sysinfo`, `/Devices/battery` from the
    devices server, and the Deskbar drawing it. The registers themselves are
    `test_batterydecode`'s, on the host.

      at a prompt, 57 and charging: `/Devices/battery` says 57, charging, on AC;
      the desktop, 57 and charging: the Deskbar says "57% charging";
      the desktop, 8: the Deskbar says "8%", and says it in red - which is
        the reddish pixels of that screen against the charging one's, the
        battery icon being orange and on both.

    And a machine with no battery shows none: `power_button`'s boot has no
    option, and its Deskbar must say nothing about one.
    """
    binary = os.path.join(os.path.dirname(image), "kosmos.bin")

    #
    # **Reddish, rather than one exact colour**, and the difference is the
    # face. The number is drawn in 0xe04848, and this counted pixels equal
    # to those three bytes - which is every pixel of a glyph only while the
    # glyph is a bitmap, one bit to a pixel. The desktop's face became IBM
    # Plex on 19 September, an outline rasterised with coverage, so a red
    # "8%" is a handful of solid pixels in a cloud of blends and the exact
    # count fell to zero. The check said the low battery was not shown; the
    # screen said it was, in red.
    #
    # What it means is "that number is red", so that is what it asks: a
    # pixel whose red clearly leads its green and blue. The background it
    # sits on is the Deskbar's tab, which is grey, and grey has no lead.
    #
    # **And it is asked as a difference between the two machines**, because
    # the battery *icon* is in the same band and is itself reddish - 79
    # pixels of it, which a fixed threshold read as a low battery on a
    # machine that was charging. The icon is the same on both screens and
    # the label is red on one of them, so what the red costs is exactly the
    # difference, and nothing has to know where the icon ends.
    #
    def reddish(r, g, b):
        return r > 0x90 and r - g > 0x40 and r - b > 0x40

    # QEMU splits an option's value at commas, so a comma inside one is two.
    def option(value):
        return ["-fw_cfg", "name=opt/kosmos/battery,string="
                + value.replace(",", ",,")]

    out = boot(image, None, 90.0,
               typed=('local b = fs.read("/Devices/battery") print("BAT" .. "TERY", '
                      'b and b.percent, b and b.state, b and b.on_ac)',),
               extra=option("57,charging"))

    if out is None:
        check(False, "the machine would not boot with a battery option")
        return

    check("ec: the battery is opt/kosmos/battery's, for a test: 57%, charging"
          in out,
          "the kernel did not say the battery reading was the option's")
    check(re.search(r"BATTERY\s+57\s+charging\s+1", out) is not None,
          "/Devices/battery did not say 57, charging, on AC: "
          + next((l.strip() for l in out.splitlines()
                  if l.startswith("BATTERY")), "nothing"))

    def desktop(value, label, extra=(), network=None):
        work = scratch.directory("x86-battery")
        path = os.path.join(work, "monitor")
        cmd = [QEMU, "-fw_cfg", "name=opt/kosmos/bar,string=top", "-fw_cfg", "name=opt/kosmos/look,string=endeavour", "-fw_cfg", "name=opt/kosmos/shadow,string=off", "-fw_cfg", "name=opt/kosmos/lock,string=none", "-fw_cfg", "name=opt/kosmos/chat,string=off", "-fw_cfg", "name=opt/kosmos/timeserver,string=off", "-M", "q35,vmport=off", "-m", "512M", "-no-reboot",
               "-display", "none", "-vga", "none", "-device", "ramfb",
               "-monitor", "unix:%s,server,nowait" % path,
               "-serial", "stdio",
               "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop"] + option(value) \
              + list(extra) + ["-kernel", binary]
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT,
                                stdin=subprocess.DEVNULL)
        heard = bytearray()

        def drain():
            while True:
                chunk = os.read(proc.stdout.fileno(), 65536)

                if not chunk:
                    return

                heard.extend(chunk)

        threading.Thread(target=drain, daemon=True).start()
        monitor = Monitor(path)
        red = None

        try:
            until = time.time() + 120.0
            want = "deskbar: battery " + label

            while time.time() < until \
                    and want not in heard.decode("utf-8", "replace"):
                time.sleep(0.25)

            said = heard.decode("utf-8", "replace")
            check(want in said,
                  "with opt/kosmos/battery=%s the Deskbar never said %r: %s"
                  % (value, want,
                     next((l.strip() for l in said.splitlines()
                           if "deskbar: battery" in l), "nothing")))

            #
            # **And the network, said offline too** (`roadmap.md` 6zl):
            # where a machine has no card the Deskbar draws the crossed
            # arcs, and used to draw nothing - a gap that said nothing.
            #
            if network is not None:
                check("deskbar: network " + network in said,
                      "the Deskbar did not say the network is %s: %s"
                      % (network, next((l.strip() for l in said.splitlines()
                                        if "deskbar: network" in l),
                                       "nothing")))

            time.sleep(2.0)
            screen = monitor.screendump(os.path.join(work, "bar.ppm"))

            if screen is not None:
                width, height, px = screen
                red = 0

                # The Deskbar's rows: 32, fixed (`theme.metrics.deskbar`).
                for y in range(0, min(32, height)):
                    for x in range(width // 2, width):
                        o = (y * width + x) * 3

                        if reddish(px[o], px[o + 1], px[o + 2]):
                            red += 1
        finally:
            monitor.close()
            proc.kill()
            proc.wait()

        return red

    quiet = desktop("57,charging", "57% charging")
    low = desktop("8", "8%", ["-nic", "none"], network="offline")

    check(quiet is not None and low is not None,
          "a battery desktop drew nothing to look at: 57%% charging gave "
          "%r and 8%% gave %r" % (quiet, low))

    check(quiet is not None and low is not None and low - quiet >= 12,
          "8%% and discharging drew %r reddish pixels in the bar against "
          "%r while charging - the low battery was not shown as low"
          % (low, quiet))


# A ring's requests before its Link back to the first: `RING_TRBS - 1` in
# `user/servers/xhci.c`.
RING_REQUESTS = 255

# Movements before the click - past two rounds of that, with room - and the
# quiet asked for after each. QEMU folds a movement into the one before while
# that one is unread, so a driver that reads late reads fewer reports; and a
# gap has to be well under the 50 ms such a driver waits for that to show.
MOVEMENTS_BEFORE_THE_CLICK = 640
MOVEMENT_GAP = 0.01
MOVEMENT_GAP_MOST_MS = 30.0

# A keyboard plugged in while the mouse moves, once on each controller: the
# movements around it and the one it comes before, how long after it the
# mouse's requests are read, and the longest gap between two of them that
# still counts as a mouse being read. A plug that held the mouse made it 104
# and 107 ms in QEMU's trace - USB 2.0's debounce, never under 100 - where
# movements are 12 apart, and up to 62 on a Mac busy with other suites.
PLUG_MOVEMENTS = 240
PLUG_AT = 80
PLUG_WINDOW = 1.5
PLUG_BEFORE = 0.6                  # the mouse is moving by then
PLUG_GAP_MOST_MS = 90.0


def usb_mouse(image, check):
    """A USB mouse on the second of two controllers moves the pointer and
    clicks the Deskbar's button - after enough reports to go round its ring
    twice - lets go of a button held as it is pulled out, and is read again
    when it is plugged back in.

    **The mouse is the first thing to go round a ring.** A ring is 255
    requests and a Link back to its start (`ring_push` in `xhci.c`), and
    nothing before the mouse sent one ring that many: a keyboard replugged
    for every slot is a few dozen commands. A mouse sends a request for each
    report, 125 a second, so the Link and the cycle bit it turns over are
    reached within two seconds of moving it - on the ThinkPad, where a mistake
    there is a mouse that stops. So the monitor moves it to and fro past two
    rounds first, and the click comes after.

    **The second controller, with nothing on the first**, because a driver
    that waits on one controller at a time still clicks - its reports only
    arrive late. What it cannot do is keep up: QEMU folds a movement into the
    one before while that one is unread, so a mouse read late sends fewer
    reports, and their count against the movements is the check. The
    movements are 20 ms apart, and a driver asleep on the other controller for
    50 ms reads fewer than one report in two. `mouse_set` routes the monitor's
    movement to the USB mouse rather than the PS/2 mouse every q35 machine
    also has, so the menu opens through USB or not at all.

    **On the machine's own interrupt controller, as the ThinkPad boots**, and
    not `opt/kosmos/irq=pic` as `pointer` does. Under the 8259s QEMU's two
    controllers share line 11: the second's claim is refused, it is polled,
    and the shared line wakes the driver for both - so the wait on two lines
    would never run, and a driver waiting on one would pass. The first run of
    this check was on the 8259s, and that is how it was found.

    **A button held as the mouse is pulled out has to come up.** The pointer
    holds each source's buttons, and a driver that forgot a mouse's as it left
    would leave the desktop dragging for good. QEMU sends no release for a
    device it deletes, which is exactly that case.

    **A keyboard plugged in while the mouse moves does not stop it being
    read**, on the other controller or on its own. Naming a device waits -
    USB 2.0's debounce, a reset, commands and transfers - and every one of
    those waits reads mice (`wait_serving` in `xhci.c`). When they did not,
    QEMU's trace had 104 and 107 ms between two of the mouse's requests
    during a plug, where the movements are 12 ms apart; the trace is read
    once QEMU has gone, because it writes as it pleases.

    **And the mouse that goes back in is full-speed**, like the ThinkPad's,
    whose interval is milliseconds rather than a power of two.
    """
    binary = os.path.join(os.path.dirname(image), "kosmos.bin")
    work = scratch.directory("x86-usbmouse")
    path = os.path.join(work, "monitor")
    traced = os.path.join(work, "trace")
    plugs = []
    endpoint = 0
    cmd = [QEMU, "-fw_cfg", "name=opt/kosmos/bar,string=top", "-fw_cfg", "name=opt/kosmos/look,string=endeavour", "-fw_cfg", "name=opt/kosmos/shadow,string=off", "-fw_cfg", "name=opt/kosmos/lock,string=none", "-fw_cfg", "name=opt/kosmos/chat,string=off", "-fw_cfg", "name=opt/kosmos/timeserver,string=off", "-M", "q35,vmport=off", "-m", "512M", "-no-reboot",
           "-display", "none", "-vga", "none", "-device", "ramfb",
           "-monitor", "unix:%s,server,nowait" % path,
           "-serial", "stdio",
           "-device", "qemu-xhci,id=usb0",
           "-device", "qemu-xhci,id=usb1",
           "-device", "usb-mouse,bus=usb1.0,port=1,id=mouse0",
           "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop",
           # Every doorbell the driver rings for an endpoint, with its time.
           "-msg", "timestamp=on", "-trace", "usb_xhci_ep_kick",
           "-D", traced,
           "-kernel", binary]

    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT,
                            stdin=subprocess.DEVNULL)
    heard = bytearray()

    # On a thread, for the pointer check's reason: a guest whose serial line
    # is not read stops inside `kputc` once the pipe is full.
    def drain():
        while True:
            chunk = os.read(proc.stdout.fileno(), 65536)

            if not chunk:
                return

            heard.extend(chunk)

    threading.Thread(target=drain, daemon=True).start()

    def since(mark):
        return heard[mark:].decode("utf-8", "replace").replace("\r", "")

    def wait_for(mark, pattern, seconds):
        until = time.time() + seconds

        while time.time() < until:
            found = re.search(pattern, since(mark))

            if found:
                return found

            time.sleep(0.25)

        return None

    def said():
        return "\n    ".join(l.strip() for l in since(0).splitlines()
                             if "xhci:" in l or "wm: button" in l)[-1500:]

    def route_to_usb(monitor):
        """The monitor's mouse, made QEMU's USB one. True if it took."""
        listed = re.search(r"Mouse #(\d+): QEMU HID Mouse",
                           monitor.ask("info mice", quiet=0.3))

        if listed is None:
            return False

        monitor.ask("mouse_set " + listed.group(1), quiet=0.3)
        return re.search(r"\* Mouse #\d+: QEMU HID Mouse",
                         monitor.ask("info mice", quiet=0.3)) is not None

    at = r"[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]"
    reading = (r"xhci: (" + at + r") port (\d+): a mouse, read from "
               r"endpoint (\d+), up to (\d+) bytes every (\d+) (ms|us)")
    by_descriptor = (r"xhci: " + at + r" port \d+: its reports, by its "
                     r"descriptor: ([^\n]*)")
    first_report = r"xhci: " + at + r" port \d+: the mouse's first report"

    try:
        monitor = Monitor(path)

        mouse = wait_for(0, reading, 120.0)
        closing = wait_for(0, r"xhci: 2 controllers \((" + at + r"), ("
                           + at + r")\)", 30.0)
        deskbar = wait_for(0, r"wm: window Deskbar at (\d+),(\d+) (\d+)x(\d+)",
                           120.0)

        check(mouse is not None,
              "the USB driver did not say it was reading QEMU's mouse:\n    "
              + said())

        #
        # **And read by what its Report descriptor says**, which is QEMU's
        # boot layout exactly - five buttons, padding, X, Y, a wheel - so the
        # clicks and movements below pass either way. What they cannot tell
        # is whether the driver read the descriptor, and a mouse that ignores
        # the boot protocol, as the ThinkPad's does, is where that decides
        # everything. `test_usbdecode.c` has the layouts QEMU cannot send.
        #
        layout = wait_for(0, by_descriptor, 10.0)

        check(layout is not None and layout.group(1).strip()
              == "5 buttons from bit 0, X from bit 8 in 8, Y from bit 16 in "
                 "8, no report ID",
              "the driver did not read QEMU's mouse by its Report descriptor "
              "- five buttons, then X and Y a byte each:\n    " + said())

        check(mouse is not None and closing is not None
              and mouse.group(1) == closing.group(2),
              "the mouse is on the second controller and was not read "
              "there:\n    " + said())

        # Two lines, or the wait on every controller at once waits on one.
        lines = re.findall(r"xhci: " + at + r" runs: [^\n]*, interrupt (\d+)\n",
                           since(0))

        check(len(lines) == 2 and lines[0] != lines[1],
              "the two controllers did not each run on an interrupt of their "
              "own, so the driver's wait is not on two lines:\n    " + said())

        check(deskbar is not None,
              "booted into the desktop with a USB mouse, the Deskbar never "
              "opened a window")

        if mouse is None or deskbar is None:
            return

        # The rest of the login windows placed first, as in `pointer`.
        time.sleep(6.0)

        screen = monitor.screendump(os.path.join(work, "geometry.ppm"))

        check(screen is not None, "QEMU would not screendump the desktop")

        if screen is None:
            return

        width, height = screen[0], screen[1]
        at_x, at_y = int(deskbar.group(1)) + 40, int(deskbar.group(2)) + 18

        routed = route_to_usb(monitor)

        check(routed, "QEMU would not route the monitor's mouse to its USB "
                      "mouse: " + repr(monitor.ask("info mice", quiet=0.3)))

        if not routed:
            return

        # To and fro, so the pointer ends where it started - on a socket that
        # gives up after 2 ms rather than `Monitor`'s 50. `ask` returns once
        # the monitor has been quiet as long as it was asked, and it cannot
        # see a quiet shorter than its socket's timeout: at 50 ms every
        # movement came 50 ms after the last, and a driver waiting 50 ms on
        # the wrong controller kept up with them and passed.
        monitor.sock.settimeout(0.002)
        began = time.time()

        for i in range(MOVEMENTS_BEFORE_THE_CLICK):
            monitor.ask("mouse_move %d 0" % (1 if i % 2 == 0 else -1),
                        quiet=MOVEMENT_GAP)

        gap_ms = (time.time() - began) * 1000.0 / MOVEMENTS_BEFORE_THE_CLICK
        monitor.sock.settimeout(0.05)

        check(gap_ms <= MOVEMENT_GAP_MOST_MS,
              "the movements were %.1f ms apart, too far apart to tell a "
              "driver that reads late from one that does not" % gap_ms)

        mark = len(heard)
        click(monitor, at_x, at_y, width, height)
        menu = wait_for(mark, r"wm: menu of Deskbar at (\d+),(\d+) (\d+)x(\d+)",
                        20.0)

        check(menu is not None,
              "after %d movements a click on the Deskbar's button through "
              "QEMU's USB mouse opened no menu; the driver and the window "
              "manager said:\n    %s" % (MOVEMENTS_BEFORE_THE_CLICK, said()))

        check(re.search(first_report, since(0)) is not None,
              "the driver never said it read the mouse's first report:\n    "
              + said())

        #
        # A keyboard plugged in while the mouse moves - into the other
        # controller, then into the mouse's own - and named. The times of the
        # plugs are kept, and the mouse's requests around them are read out of
        # the trace below, once QEMU has gone.
        #
        endpoint = int(mouse.group(3))

        for n, (bus, where) in enumerate(
                (("usb0.0,port=1", "the other controller"),
                 ("usb1.0,port=2", "the mouse's own controller"))):
            mark = len(heard)
            monitor.sock.settimeout(0.002)

            for i in range(PLUG_MOVEMENTS):
                if i == PLUG_AT:
                    plugs.append((where, time.time()))
                    monitor.ask("device_add usb-kbd,bus=%s,id=plugged%d"
                                % (bus, n), quiet=MOVEMENT_GAP)

                monitor.ask("mouse_move %d 0" % (1 if i % 2 == 0 else -1),
                            quiet=MOVEMENT_GAP)

            monitor.sock.settimeout(0.05)
            named = wait_for(mark, r'xhci: [^\n]*: 0627:0001, [^\n]*'
                             r'"QEMU USB Keyboard"', 20.0)

            check(named is not None,
                  "a keyboard plugged into %s while the USB mouse moved was "
                  "never named:\n    %s" % (where, said()))

        # A button held, and the mouse pulled out while it is.
        mark = len(heard)
        monitor.ask("mouse_button 1", quiet=0.1)
        down = wait_for(mark, r"wm: button down", 10.0)

        check(down is not None,
              "a button pressed on the USB mouse never reached the window "
              "manager:\n    " + said())

        mark = len(heard)
        monitor.ask("device_del mouse0")
        gone = wait_for(mark, r'xhci: ' + at + r' port \d+: unplugged, '
                        r'0627:0001 "QEMU USB Mouse", after (\d+) reports?, '
                        r'(\d+) found by looking', 20.0)
        up = wait_for(mark, r"wm: button up", 10.0)

        check(gone is not None,
              "pulling the USB mouse out brought no unplug line naming it and "
              "counting its reports:\n    " + said())

        reports = int(gone.group(1)) if gone else 0

        check(reports >= 2 * RING_REQUESTS,
              "the driver read %d reports before the mouse was pulled out, "
              "fewer than two rounds of a ring (%d), so its Link was not "
              "tested" % (reports, 2 * RING_REQUESTS))

        check(reports * 5 >= MOVEMENTS_BEFORE_THE_CLICK * 4,
              "the driver read %d reports for %d movements %.1f ms apart - "
              "fewer than four in five, which is a mouse read late: QEMU "
              "folds a movement into the one before while that is unread"
              % (reports, MOVEMENTS_BEFORE_THE_CLICK, gap_ms))

        # **And brought by the controller's interrupt**, which a count of
        # reports cannot tell from a driver that looks often enough. The line
        # when the mouse leaves says how many were found by looking instead,
        # which is also how a photograph of the ThinkPad says whether its
        # reports come by interrupt.
        looked = int(gone.group(2)) if gone else reports

        check(gone is not None and looked * 10 <= reports,
              "%d of the %d reports were found by looking rather than brought "
              "by the controller's interrupt, more than one in ten"
              % (looked, reports))

        check(up is not None,
              "a button held on the USB mouse as it was pulled out never came "
              "up:\n    " + said())

        # And plugged back in, where it is read again from its first report -
        # a full-speed mouse this time, as the ThinkPad's is. `usb_version=1`
        # gives QEMU's mouse only its full-speed descriptors, whose bInterval
        # is 10 milliseconds rather than a power of two: the driver has to
        # read it as 8 ms (xHCI 6.2.3.6), and taking it for a power would
        # make it 64.
        mark = len(heard)
        monitor.ask("device_add usb-mouse,usb_version=1,bus=usb1.0,port=1,"
                    "id=mouse1")
        again = wait_for(mark, reading, 30.0)
        full = re.search(r"xhci: " + at + r" port \d+, USB 2: a Full-speed "
                         r"device \(speed ID 1\)", since(mark))
        first = None

        if again is not None and route_to_usb(monitor):
            monitor.ask("mouse_move 5 5", quiet=0.1)
            first = wait_for(mark, first_report, 10.0)

        check(again is not None and first is not None,
              "a USB mouse plugged back in was not read again from its first "
              "report:\n    " + said())

        check(full is not None and again is not None
              and (again.group(5), again.group(6)) == ("8", "ms"),
              "a full-speed mouse asking for a report every 10 ms was not "
              "read every 8 ms:\n    " + said())

        monitor.close()
    finally:
        proc.kill()
        proc.wait()

    #
    # **The mouse's requests after each plug**, from QEMU's trace now that it
    # has written all of it: each doorbell for the mouse's endpoint is a
    # `usb_xhci_ep_kick` with the time it was rung, and a mouse being read
    # has one for every movement.
    #
    if not plugs:
        return

    dci = 2 * endpoint + 1
    kicks = []

    try:
        with open(traced) as handle:
            for text in handle:
                found = re.match(r"(\S+)Z usb_xhci_ep_kick slotid \d+, "
                                 r"epid (\d+)", text)

                if found and int(found.group(2)) == dci:
                    # QEMU writes no fraction at all on a whole second, and
                    # one strptime format raised on it and took the session
                    # down - rarely, since a kick has to land on the second.
                    when = found.group(1)
                    stamp = datetime.datetime.strptime(
                        when, "%Y-%m-%dT%H:%M:%S.%f" if "." in when
                        else "%Y-%m-%dT%H:%M:%S")
                    kicks.append(stamp.replace(
                        tzinfo=datetime.timezone.utc).timestamp())
    except OSError:
        pass

    for where, at in plugs:
        after = [t for t in kicks if at <= t < at + PLUG_WINDOW]
        gaps = [b - a for a, b in zip(after, after[1:])]
        longest = 1000.0 * max(gaps) if gaps else float("inf")
        before = [t for t in kicks if at - PLUG_BEFORE <= t < at]
        waited = 1000.0 * max([b - a for a, b in zip(before, before[1:])] or [0.0])

        # A mouse as late before the plug is held by the Mac, and the gate
        # runs the suite again alone.
        if longest > PLUG_GAP_MOST_MS and waited > PLUG_GAP_MOST_MS / 2:
            print("STARVED: the mouse waited %.1f ms before the plug as well" % waited)

        check(len(after) >= 20 and longest <= PLUG_GAP_MOST_MS,
              "with a keyboard plugged into %s, the USB mouse's requests in "
              "the %.1f s after were %d, and the longest gap between two was "
              "%.1f ms, more than %.0f: the plug held the mouse (QEMU's trace, "
              "%d of the mouse's requests in all)"
              % (where, PLUG_WINDOW, len(after), longest, PLUG_GAP_MOST_MS,
                 len(kicks)))


def machine_report(image, check):
    """`machine` at the prompt, on a q35 with a drive behind a bridge.

    **This Machine described a q35 on the ThinkPad.** It listed twenty-two
    devices on bus 0, every one "NO DRIVER" - the two xHCI controllers the
    USB driver runs among them - and closed on a paragraph about QEMU's
    bridges and SATA controller. The board's scan walked bus 0 alone, so
    nothing behind a bridge was listed, and it called a device driven only if
    `claimed_here` had been taught its kind: virtio, and one class of sound
    controller.

    **So this machine has the ThinkPad's shape where it matters**: an NVMe
    drive behind a PCI Express root port, on the bus behind it, and two xHCI
    controllers. `machine` is typed once the USB driver has said it runs
    both, because the driver is a process that takes its controllers one
    after the other as it starts, and a report asked for sooner has the
    second undriven - which is what the first run of this check did. Without
    a window manager `machine` prints its report, which is the text its
    window shows.

    **What QEMU has is asked of QEMU**: the vendor and device of every PCI
    function, from `info pci` on a second QEMU, must be what the listing
    holds - which a scan that stops at bus 0 fails by exactly the drive. Then
    the drive driven and off bus 0, both controllers driven, the count
    agreeing with the lines, the screen's source in the words of the boot
    log, and neither of the two things the report said that were never true
    of a ThinkPad.
    """
    disk = scratch.path("x86-machine-nvme.img")

    with open(disk, "wb") as handle:
        handle.truncate(16 * 1024 * 1024)

    extra = ("-device", "ramfb",
             "-device", "pcie-root-port,id=rp0,bus=pcie.0,chassis=1,slot=1",
             "-drive", "file=%s,format=raw,if=none,id=nvme0" % disk,
             "-device", "nvme,drive=nvme0,serial=kosmos,bus=rp0",
             "-device", "qemu-xhci,id=usb0",
             "-device", "qemu-xhci,id=usb1")

    out = boot(image, None, 120.0, typed=("machine",), extra=extra,
               after="xhci: 2 controllers")

    if out is None:
        check(False, "the machine would not boot with a drive behind a bridge")
        return

    parts = out.replace("\r", "").split("kosmos>")
    report = next((p for p in reversed(parts) if "On the bus" in p), "")
    shown = report[report.find("On the bus"):][:3000] or "(no report)"

    listed = re.findall(r"^([0-9a-f]{2}):([0-9a-f]{2})\.([0-7]) +"
                        r"(driven|no driver) +(.*) ([0-9a-f]{6}) "
                        r"\(([0-9a-f]{4}:[0-9a-f]{4})\)$",
                        report, re.MULTILINE)
    driven = sum(1 for l in listed if l[3] == "driven")
    from_qemu = sorted(qemu_pci(extra))

    check(len(from_qemu) > 0 and sorted(l[6] for l in listed) == from_qemu,
          "`machine` did not list every PCI function QEMU has, behind the "
          "root port as well as on bus 0:\n    machine: %r\n    QEMU:    %r"
          % (sorted(l[6] for l in listed), from_qemu))

    drives = [l for l in listed if l[5].startswith("0108")]

    check(len(drives) == 1 and drives[0][0] != "00"
          and drives[0][3] == "driven",
          "the NVMe drive behind the root port was not listed once, off bus 0 "
          "and driven:\n    " + shown)

    controllers = [l for l in listed if l[5] == "0c0330"]

    check(len(controllers) == 2
          and all(l[3] == "driven" for l in controllers),
          "the two xHCI controllers the USB driver took were not both listed "
          "as driven:\n    " + shown)

    counted = re.search(r"(\d+) devices? found, (\d+) driven, (\d+) with "
                        r"no driver\.", report)

    check(counted is not None and int(counted.group(1)) == len(listed)
          and int(counted.group(2)) == driven,
          "the report's count does not agree with its own lines, %d listed "
          "and %d driven: %s" % (len(listed), driven,
                                 counted.group(0) if counted else "no count"))

    frame = re.search(r"^Framebuffer +(.+?) *$", report, re.MULTILINE)

    check(frame is not None and frame.group(1).startswith("ramfb")
          and frame.group(1) in parts[0],
          "the report's framebuffer is %r, not the board's own description of "
          "its screen in the boot log" % (frame.group(1) if frame else None))

    # The sentences themselves, and not "q35": that word is in the machine's
    # own name here, which SMBIOS gives as QEMU's q35.
    stale = [l.strip() for l in report.splitlines()
             if "on a q35" in l or "SMP is being built" in l
             or "no host controller driver" in l]

    check(report != "" and not stale,
          "the report still says what was never true of a ThinkPad:\n    "
          + ("\n    ".join(stale) or "(no report at all)"))


def row(out, label):
    """The value of one of `neofetch`'s rows, or None - **the last one**.

    The shell runs `neofetch` as its banner, so a boot that types it again
    prints the rows twice, and the one asked for is the second: the banner
    was printed before a lease arrived by DHCP, and said it was asking.
    """
    found = re.findall(r"^%s +(.+?)\r?$" % label, out, re.MULTILINE)

    return found[-1] if found else None


def identity(image, check):
    """Boots as QEMU and as a ThinkPad, and asks the machine what it is.

    **`neofetch` on a ThinkPad T14 printed two rows about the machine and
    neither had read it.** `Host  QEMU q35 x86-64` was the Makefile's platform
    string, compiled into every PC build. `Network  virtio-net at 0.0.0.0` was
    any answer from the network stack, which has an address of four zero
    bytes and no card on a machine with nothing it can drive.

    Both are reproducible here without the laptop, and that is what makes
    this worth two boots:

      - q35 carries an Intel e1000e unless it is told otherwise, and nothing
        in Kosmos drives one. That is the ThinkPad's shape exactly - an
        Ethernet controller on the bus and no virtio-net.
      - `-smbios type=1` puts any strings QEMU is given into System
        Information, so the second boot *is* a ThinkPad as far as the table
        is concerned. And `smbios-entry-point-type=64` gives it the 3.0 entry
        point a 2021 firmware is likely to use; QEMU's default is 2.1, so
        without it only the older half of `smbios_entry` would ever run.

    The first boot is QEMU saying it is QEMU, which is the half that stops a
    fix from being "print something else".
    """
    #
    # **Asked once the lease is in**: the address is DHCP's since 29
    # September, and on this card it comes through a driver that is a
    # process of its own, up a moment after the stack - the M700's shape.
    # Waiting for the stack's line is the check that it came at all.
    #
    # The processor named as the M700's is, 39 characters - longer than the
    # 31 a device's text held until 8 October, when the M700 said "Intel(R)
    # Core(TM) i7-6700 CPU @" and stopped.
    out = boot(image, None, 120.0, typed=("neofetch",),
               after="net: an address from DHCP",
               extra=("-cpu", "qemu64,model-id=" + M700_CPU))

    if out is None:
        check(False, "the machine would not boot to be asked what it is")
        return

    named = next((l.strip() for l in out.splitlines() if "machine:" in l), "")

    check("machine: QEMU Standard PC" in named and "in the BIOS area" in named,
          "the boot log did not name QEMU out of SMBIOS in the BIOS area: "
          + (named or "no machine line"))

    host = row(out, "Host") or ""

    check(host.startswith("QEMU Standard PC") and host.endswith(", x86-64"),
          "neofetch's Host is %r, not the name QEMU's firmware gives" % host)

    # The processor by its own name, CPUID's brand string (Diego, 8 October:
    # "why ... does not show the real name of the cpu like Intel Core i7"):
    # QEMU's default processor calls itself this, where the row said
    # "GenuineIntel f6m6 s3".
    cpu_row = row(out, "CPU") or ""

    check(cpu_row.startswith(M700_CPU + ","),
          "neofetch's CPU is %r, not the processor's own name, whole" % cpu_row)

    # The desktop by its name, Astra (7 October), at the system's version.
    version = open(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                                "VERSION")).read().strip()
    desktop = row(out, "Desktop") or ""

    check(desktop == "Astra " + version,
          "neofetch's Desktop is %r, not Astra %s" % (desktop, version))

    network = row(out, "Network") or ""

    # q35's own card, and `user/servers/e1000.c` drives it - so the row is
    # the card's name and the address slirp handed it, not the "not driven"
    # sentence this asked for until 0.10.127. The second boot below keeps
    # that sentence tested with a card nothing here drives.
    # **From DHCP** since 29 September, which says how the address came.
    # **By its name** since 12 October (`hardware.NETWORK_NAMES`): the
    # numbers stay only for a card this system does not drive.
    check(re.match(r"Intel 82574L Gigabit Ethernet at \d+\.\d+\.\d+\.\d+, from DHCP$", network)
          is not None,
          "neofetch's Network is %r on a machine whose e1000e this system "
          "drives" % network)

    # A Realtek, and q35's own card turned off so it is the only one: class
    # 02 like any other, and nothing in this system claims it - which is the
    # branch that says so rather than calling the machine cardless. It is
    # also a vendor `hardware.VENDORS` does not name, so the row comes back
    # as the number instead of a guess at a model, which is the whole of
    # what that fallback is for and had no test until now.
    extra = ("-machine", "smbios-entry-point-type=64",
             "-smbios", "type=1,manufacturer=LENOVO,product=20W000T9US,"
                        "version=ThinkPad T14 Gen 2i",
             "-nic", "none", "-device", "rtl8139")

    out = boot(image, None, 120.0, typed=("neofetch",), extra=extra)

    if out is None:
        check(False, "the machine would not boot with a ThinkPad's SMBIOS")
        return

    named = next((l.strip() for l in out.splitlines() if "machine:" in l), "")

    check("machine: LENOVO 20W000T9US ThinkPad T14 Gen 2i, from SMBIOS 3."
          in named,
          "given a 3.0 entry point and a ThinkPad's System Information, the "
          "boot log said: " + (named or "no machine line"))

    host = row(out, "Host") or ""

    check(host == "LENOVO 20W000T9US ThinkPad T14 Gen 2i, x86-64",
          "neofetch's Host on the ThinkPad's table is %r" % host)

    network = row(out, "Network") or ""

    check(re.match(r"not driven: Realtek 10ec:8139 "
                   r"at 00:[0-9a-f]{2}\.\d$", network) is not None,
          "neofetch's Network is %r on a machine whose only card nothing "
          "here drives" % network)


def test_ssdt():
    """A table of AML made here, for QEMU to hand the machine with its own.

    `Name (KOSM, 0x2026)`, a string, and a buffer of six thousand bytes, so
    the table is longer than the page `sys.firmware` reads at a time and its
    bytes have to cross a seam to come back whole. `iasl -d` reads it as
    exactly that - checked once on the Mac rather than on every run, since
    nothing in `make test` needs ACPICA.
    """
    def pkglength(after):
        # AML's PkgLength counts its own bytes, so try each size in turn.
        for size in (1, 2, 3, 4):
            total = after + size

            if size == 1 and total < 0x40:
                return bytes([total])

            if size > 1 and total < (1 << (4 + 8 * (size - 1))):
                out, rest = [(size - 1) << 6 | (total & 0x0F)], total >> 4

                for _ in range(size - 1):
                    out.append(rest & 0xFF)
                    rest >>= 8

                return bytes(out)

        raise ValueError(after)

    fill = bytes((i * 7 + 3) & 0xFF for i in range(6000))
    size = b"\x0b" + struct.pack("<H", len(fill))
    body = (b"\x08KOSM\x0b" + struct.pack("<H", 0x2026)
            + b"\x08KSTR\x0dKosmos reads its firmware\x00"
            + b"\x08KBUF\x11" + pkglength(len(size) + len(fill)) + size + fill)
    head = struct.pack("<4sIBB6s8sI4sI", b"SSDT", 36 + len(body), 2, 0,
                       b"KOSMOS", b"KOSMOSTS", 1, b"KSMS", 1)
    table = bytearray(head + body)
    table[9] = (-sum(table)) & 0xFF
    return bytes(table)


def firmware(image, check):
    """The firmware's AML, off the machine and onto this one, byte for byte.

    **The ThinkPad's brightness is set somewhere its DSDT says**, and nobody
    here has read it: `acpi save` puts the DSDT and the SSDTs in `/Home/acpi`
    for `make stick-log` to bring to the Mac. This is that path under QEMU,
    with one table whose every byte is known: `-acpitable` hands the machine
    an SSDT made by `test_ssdt`, beside QEMU's own DSDT and SSDTs, and the
    same bytes have to come off the disk. The DSDT, which QEMU makes and this
    does not know, has to be whole: its signature, the length it states and
    the size of the file agreeing, and its bytes summing to zero.

    So the kernel has to have followed the FADT to the DSDT - the one table
    the XSDT does not list - kept the SSDTs from the walk, mapped them once
    the MMU was on, and handed them up a page at a time; and `acpi` has to
    have written them whole.
    """
    here = os.path.dirname(os.path.abspath(__file__))
    lua = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(image))),
                       "host", "lua")
    work = scratch.directory("acpi")
    given = test_ssdt()
    table = os.path.join(work, "kosmos.aml")
    disk = os.path.join(work, "home.img")

    with open(table, "wb") as handle:
        handle.write(given)

    made = subprocess.run([lua, os.path.join(here, "kfs.lua"), "create", disk,
                           "16"], capture_output=True, text=True)

    if made.returncode != 0:
        check(False, "kfs.lua could not make the disk for the tables: "
              + (made.stderr or made.stdout).strip())
        return

    extra = ("-drive", "file=%s,format=raw,if=none,id=nvme0" % disk,
             "-device", "nvme,drive=nvme0,serial=kosmos",
             "-acpitable", "file=" + table)

    out = boot(image, None, 120.0, extra=extra, typed=("acpi", "acpi save"))

    if out is None:
        check(False, "the machine would not boot with a table of the test's")
        return

    fact = re.search(r"firmware tables: a DSDT of (\d+) bytes and (\d+) SSDTs?",
                     out)

    check(fact is not None,
          "the boot log did not say it had a DSDT to hand up: "
          + next((l.strip() for l in out.splitlines()
                  if "firmware tables" in l), "no firmware line at all"))

    listed = re.search(r"^DSDT +(\d+) bytes +\S+ +\S+ +sums to zero",
                       out, re.MULTILINE)
    ours = re.search(r"^(SSDT\d+) +(\d+) bytes +KOSMOS +KOSMOSTS +sums to "
                     r"zero", out, re.MULTILINE)

    check(listed is not None and fact is not None
          and listed.group(1) == fact.group(1),
          "`acpi` did not list a whole DSDT the size the boot log gave:\n"
          + "\n".join(l for l in out.splitlines()
                      if l.startswith(("DSDT", "SSDT", "acpi:"))))

    check(ours is not None and int(ours.group(2)) == len(given),
          "`acpi` did not list the test's own table, whole, at %d bytes:\n%s"
          % (len(given), "\n".join(l for l in out.splitlines()
                                   if l.startswith(("SSDT", "acpi:")))))

    check(re.search(r"acpi: \d+ tables? saved to /Home/acpi", out) is not None,
          "`acpi save` did not say it saved the tables: "
          + next((l.strip() for l in out.splitlines()
                  if l.startswith("acpi:") and "saved" in l),
                 "nothing about saving"))

    # And off the disk, as `make stick-log FILE=/Home/acpi/` takes them.
    folder = os.path.join(work, "acpi")
    os.makedirs(folder)
    subprocess.run([lua, os.path.join(here, "kfs.lua"), "getdir", disk,
                    "/Home/acpi", folder], capture_output=True)

    def read(name):
        try:
            with open(os.path.join(folder, name), "rb") as handle:
                return handle.read()
        except OSError:
            return b""

    dsdt = read("DSDT.aml")
    stated = struct.unpack("<I", dsdt[4:8])[0] if len(dsdt) >= 8 else 0

    check(dsdt[:4] == b"DSDT" and stated == len(dsdt) > 36
          and sum(dsdt) & 0xFF == 0
          and (fact is None or len(dsdt) == int(fact.group(1))),
          "the DSDT off the disk is not whole: %d bytes, %r, stating %d, "
          "summing to %d" % (len(dsdt), dsdt[:4], stated, sum(dsdt) & 0xFF))

    back = read(ours.group(1) + ".aml") if ours else b""

    check(back == given,
          "the test's table off the disk is not the table QEMU was given: "
          "%d bytes of %d, the first difference at %s"
          % (len(back), len(given),
             next((i for i, (a, b) in enumerate(zip(back, given)) if a != b),
                  "the end of the shorter")))


def core(image, check, fails):
    """The machine itself: it boots through twelve stages, names its
    processor, agrees with userland about the memory, takes what is typed,
    runs a program, finds four processors and spreads work over them, and
    takes either interrupt controller.

    What main() did inline before the parts; an early exit is a failed check
    that stops the part, as it stopped the whole before.
    """
    # 1. It boots, all the way, and takes what is typed at it.
    out = boot(image, None, 90.0, typed=("mem", "cpu"))

    # Checked on the default machine as well as in `ethernet`, because the
    # devices differ and this is the one fault in the interrupt path that
    # breaks nothing: the driver polls, the machine works, and it is a
    # hundred times slower. `pci_enable` says it; nothing else can.
    if out is not None:
        check("a device with an MSI capability is on a legacy line" not in out,
              "`pci_enable` reported a device with an MSI capability sitting "
              "on a legacy line, so its driver polls:\n    "
              + "\n    ".join(l.strip() for l in out.splitlines()
                              if "legacy line" in l))

    if out is None:
        check(False, "the machine would not boot")
        return

    if "kosmos>" not in out:
        print("FAIL: x86-64 never reached a prompt.")

        for line in out.splitlines():
            if ("PANIC" in line or "could not start" in line
                    or "process died" in line):
                print("  the machine said: " + line.strip())

        print("  last of what it did say: " + repr(out[-400:]))
        check(False, "x86-64 never reached a prompt")
        return

    check(True, "")

    if "PANIC" in out:
        check(False, "it panicked: "
              + [l for l in out.splitlines() if "PANIC" in l][0].strip())
        return

    # 2. Nothing refused to start on the way there. A prompt can appear with
    #    a server missing, and a shell talking to servers that are not there
    #    is not a working machine.
    for line in out.splitlines():
        if "could not start" in line:
            check(False, "reached a prompt, but: " + line.strip())
            return

    check(True, "")

    # 2a. And the USB driver said nothing, because this machine has no USB
    #     controller: it asks, is told there is none, and exits.
    check("xhci:" not in out,
          "a machine with no xHCI controller heard from the USB driver: "
          + next((l.strip() for l in out.splitlines() if "xhci:" in l), ""))

    # 2b. And the backlight driver said there was nothing to read - q35 has
    #     an Intel network card at 00:02.0, 8086:10d3, where Intel's graphics
    #     would be, and its class and its 32-bit BAR must each tell the two
    #     apart. Found as graphics, the driver would have read a network
    #     card's registers.
    check("backlight: no Intel graphics on this machine" in out,
          "the backlight driver did not say this machine has no Intel "
          "graphics: "
          + next((l.strip() for l in out.splitlines() if "backlight" in l),
                 "nothing from it at all"))

    # 2c. And ACPI mode (`hal/pc/ec.c`): q35's ICH9 puts its SCI on 9 and
    #     its SMI command port at B2h, SeaBIOS leaves SCI_EN clear because
    #     switching is an OS's to do, and writing the FADT's 02h to B2h is
    #     the switch - QEMU sets SCI_EN at once, as the ICH9 does. Then the
    #     power button is a key, nothing answers at 66h, where a laptop's
    #     embedded controller would be, and S5 is the DSDT's `\_S5`, sleep
    #     type 0 at PM1a control 604h - the two numbers `power.c` wrote as
    #     constants before it read them.
    said = "\n".join(l.strip() for l in out.splitlines()
                     if l.startswith(("ec: ", "acpi: ")))

    check("acpi: the FADT: SCI 9, SMI command port 0xb2 (0x02 enables ACPI)"
          in said
          and "acpi: switched to ACPI mode - 0x02 to port 0xb2" in said
          and "acpi: the 8253 still counts" in said
          and "acpi: the power button is a key now" in said
          and "at 0x66 - nothing answers there" in said
          and "acpi: S5 is sleep type 0, from the DSDT's \\_S5, written to "
              "PM1a control at 0x0604" in said,
          "the machine did not switch to ACPI mode, take the power button, "
          "look for an embedded controller and find S5, all as q35 has "
          "them:\n" + (said or "nothing from acpi.c or ec.c at all"))

    # 3. All twelve stages. The kernel prints one per subsystem it brings
    #    up, so a missing number is a subsystem that did not.
    for stage in range(1, 13):
        check("[%d/12]" % stage in out, "boot stage %d/12 is missing" % stage)

    # 4. The processor named itself out of CPUID rather than out of a
    #    constant in the image.
    check(re.search(r"x86-64 f\d+m\d+s\d+\s+\(CPUID\.1:EAX 0x[0-9a-f]+\)",
                    out) is not None,
          "the boot log does not name an x86-64 processor from CPUID")

    # 5. **The same memory, counted twice.** The boot log is the kernel's
    #    own; `mem` at the prompt is userland asking a server, which asks
    #    the kernel through a syscall. Two paths through the whole system to
    #    one number - and the megabytes are computed here rather than
    #    compared against a word that was printed.
    # **Anchored so that the two cannot be the same line.**
    #
    # The kernel's boot fact and userland's `mem` now print the same three
    # numbers in the same words, because the base was added to the boot log
    # where it was already in `mem` - and at that moment a search for the
    # shorter pattern found the longer line and this check compared a line
    # with itself. The boot fact carries `-> `; `mem` starts at the margin.
    kern = re.search(r"-> (\d+) MB of RAM at 0x([0-9a-f]+), in (\d+) pages",
                     out)
    user = re.search(r"^(\d+) MB of RAM at 0x([0-9a-f]+), in (\d+) pages",
                     out, re.MULTILINE)

    check(kern is not None, "the boot log did not report the memory")
    check(user is not None, "`mem` at the prompt printed nothing usable")

    if kern and user:
        kmb, kn = int(kern.group(1)), int(kern.group(3))
        umb, un = int(user.group(1)), int(user.group(3))

        # And where it starts, which is the third number and the one a PC
        # can get wrong on its own: `virt` has RAM at a constant and a PC
        # has it wherever the firmware left room.
        check(int(kern.group(2), 16) == int(user.group(2), 16),
              "the kernel says RAM begins at 0x%s and userland was told 0x%s"
              % (kern.group(2), user.group(2)))

        check(kn == un,
              "the kernel manages %d pages and userland was told %d" % (kn, un))
        check(kmb == umb, "the two paths disagree about the size in MB")
        check(kn * PAGE_SIZE // (1024 * 1024) == kmb,
              "%d pages of %d bytes is not %d MB" % (kn, PAGE_SIZE, kmb))

    # 6. And that typing reached the shell at all, which is the check the
    #    idle loop failed silently.
    check("architecture  x86-64" in out,
          "`cpu` at the prompt did not answer, or did not say x86-64")

    # 7. A program, started from the command line the loader passed - which
    #    also exercises `hal_boot_option`, a different mechanism from ARM's
    #    fw_cfg answering to the same name.
    ran = boot(image, "hello", 90.0)

    if ran is None:
        check(False, "the machine would not boot to run a program")
        return

    check("Hello from a process of my own." in ran,
          "the fw_cfg boot option did not run a program")

    # What it prints is its own capability list, asked of the namespace - so
    # this is IPC and the servers rather than a string in the image.
    for path in ("/Kosmos/Apps", "/Devices", "/Home", "/Kosmos/Libraries"):
        check(path in ran, "a process could not see %s" % path)

    check("process died" not in ran, "the program faulted on its way out")

    # Nothing below is worth booting for when the machine cannot do that.
    if fails:
        return

    #
    # **The processor count comes out of the firmware's tables.**
    #
    # This board answered 1 for as long as it existed, and the comment in
    # `hal/pc/cpus.c` was right to: the count is in the ACPI MADT, one entry
    # per local APIC, and nothing parsed it. AArch64 gets it from PSCI,
    # which will say whether a processor exists without starting it; x86 has
    # no equivalent and has to read a table.
    #
    # Four, asked for on the command line, so what is checked is that the
    # machine found what QEMU was told to give it - not that it printed a
    # number. A hardcoded 1 would fail this, and so would a count that came
    # from CPUID's core count, which is a different question with a
    # different answer on a hybrid processor.
    #
    smp = boot(image, None, 90.0, extra=("-smp", "4"))

    check(smp is not None and "-> 4 processors" in smp,
          "the machine did not find the four processors it was given; "
          "the MADT is the only place that number is")

    #
    # **And the other three are running kernel code**, which for as long as
    # this board existed they were not: nothing could send INIT and STARTUP,
    # and there was no page under 1 MB for a core to land on. Each climbs out
    # of real mode on its own, claims its per-CPU block through GS, loads its
    # own TSS and ticks on its own local APIC timer.
    #
    check(smp is not None and "3 of the others in the kernel too" in smp,
          "the machine found four processors and did not bring the other "
          "three into the kernel: "
          + next((l.strip() for l in (smp or "").splitlines()
                  if "others" in l or "firmware" in l), "no line about them"))

    #
    # **And each of them said so, from the board's side.** `cpu_on.c` reads
    # back a word every processor writes into the trampoline page as it
    # climbs, and prints one line per processor whatever became of it: why
    # it was refused, the last stage it reached, or how long reaching the
    # kernel took. The first real machine this ran on started none of its
    # cores and said nothing about why, and on a machine with no serial port
    # these lines are all there is to go on - this keeps them printing.
    #
    started = [l.strip() for l in (smp or "").splitlines()
               if "cpu_on: processor" in l]

    check(len(started) == 3
          and all("reached the kernel" in l for l in started),
          "the board should print one line per processor it started, each "
          "saying it reached the kernel; it printed: "
          + ("; ".join(started) or "nothing"))

    # And all four are given new threads, with nobody asking: a plain boot
    # spreads work across every processor that arrived. This said "1" until
    # 0.10.22, when that was the default rather than a limit.
    check(smp is not None and "4 of them given new threads" in smp,
          "a plain boot should give every processor that arrived new "
          "threads; it said: "
          + next((l.strip() for l in (smp or "").splitlines()
                  if "given new threads" in l), "no placement line"))

    #
    # **And the boot option from the loader's command line**, which is how a
    # machine with no fw_cfg - the ThinkPad, booted by GRUB - is given one at
    # all. `-append` fills Multiboot's command line under QEMU, the field
    # GRUB's `multiboot2` line fills on the laptop, and no fw_cfg is passed.
    #
    # Two rather than four, because four is what a plain boot says now and an
    # option that never arrived would pass. The option narrows.
    #
    narrowed = boot(image, None, 90.0,
                    extra=("-smp", "4", "-append", "opt/kosmos/smp=2"))

    check(narrowed is not None
          and "2 of them given new threads; opt/kosmos/smp asked for fewer"
          in narrowed,
          "opt/kosmos/smp=2 on the command line did not reach the kernel: "
          + next((l.strip() for l in (narrowed or "").splitlines()
                  if "given new threads" in l), "no placement line"))

    #
    # **A machine with a real amount of memory in it.**
    #
    # Every x86 boot in this file until now asked for 512 MB, which is the
    # one size where a PC's memory looks simple: one usable block, the
    # kernel inside it, and nothing above the four-gigabyte line. No machine
    # built this decade has that shape, and the port would have met the real
    # one for the first time on a laptop with no serial port - which is a
    # black screen and nothing to ask.
    #
    # Two faults, both found here and neither a driver:
    #
    #   - the boot page tables mapped one gigabyte, and a multiboot loader
    #     may leave its information structure anywhere below four. QEMU put
    #     it at 0x7ffe2349 and reading it faulted at boot stage three;
    #   - the largest usable region on a machine with a PCI hole is the one
    #     *above* four gigabytes, so the board chose the block the kernel is
    #     not loaded into. `pmm_init: the kernel image does not fit in RAM`.
    #
    # Sixteen gigabytes rather than four, because that is a ThinkPad and
    # because both faults get worse rather than better with size.
    #
    big = boot(image, None, 120.0, extra=("-m", "16G"))

    if big is None:
        check(False, "the machine would not boot with 16 GB of memory")
    else:
        check("kosmos>" in big,
              "16 GB of memory did not reach a prompt: "
              + next((l.strip() for l in big.splitlines()
                      if "PANIC" in l or "fault" in l),
                     "and said nothing about why"))

        # And it gives nothing up any more. `hal_ram_capped` printed a line
        # here on every machine with more than 768 MB until 23 September and
        # on every machine with a PCI hole until later the same day; there is
        # nothing left on QEMU for it to report, and a machine that prints it
        # again has lost a range.
        told = re.search(r"of (\d+) MB this machine has", big)

        check(told is None,
              "with 16 GB the machine still reports memory it is not using, "
              "so a range is counted and not adopted: %s"
              % (told.group(0) if told else ""))

        used = re.search(r"(\d+) MB of RAM at 0x0*([0-9a-f]+), in \d+ pages",
                         big)

        #
        # **All of it**, which took three numbers to get to and is worth
        # keeping the history of in one place.
        #
        # This asked for 700 to 768 until 23 September, and was right to: RAM
        # was identity mapped below the region processes are given, so 768 MB
        # was the ceiling on every machine whatever it had. A window in the
        # kernel's own half of the address space removed that and it became
        # 2046, the range below the PCI hole. One bitmap spanning every range
        # with the holes marked taken removed that too.
        #
        # The base still matters as much as the size: 0x100000 is the low
        # range, the one the kernel was loaded into and therefore the only
        # one `pmm_place` can put a bitmap in.
        #
        check(used is not None and 16300 < int(used.group(1)) <= 16384,
              "with 16 GB the machine adopted %s MB rather than nearly all "
              "of it. 767 is the old identity-map ceiling, 2046 is holding "
              "one range, and anything above 16384 is the bitmap's span "
              "being reported as memory" % (used.group(1) if used else "no"))

        check(used is not None and int(used.group(2), 16) == 0x100000,
              "the adopted range starts at 0x%s, not the low 0x100000 - so "
              "the board chose a block on the far side of the PCI hole, "
              "which is not the one the kernel is in"
              % (used.group(2) if used else "?"))

    #
    # **Both interrupt controllers, because this machine has two and a
    # laptop may have one.**
    #
    # Intel has been removing the legacy 8259 pair and the 8253 from
    # UEFI-only platforms, and a kernel that hard-wired them gets no
    # scheduler tick there - a boot that prints all twelve stages and then
    # stops, with nothing else visibly wrong. So the controller is chosen at
    # run time from what the firmware described, and `opt/kosmos/irq=pic`
    # forces the other one.
    #
    # Checked because a fallback nobody runs is a fallback that rots, and
    # the machine it would fail on is the one with least to debug with. q35
    # has both, so both are exercised on every gate.
    #
    legacy = boot(image, None, 90.0,
                  extra=("-fw_cfg", "name=opt/kosmos/irq,string=pic"))

    check(legacy is not None and "kosmos>" in legacy,
          "forced onto the 8259 pair, the machine did not reach a prompt")

    if legacy:
        check("8259" in legacy,
              "the machine was forced onto the legacy pair and did not say "
              "so; the boot log is the only instrument a laptop has")

        check("PANIC" not in legacy,
              "the legacy interrupt path panicked: "
              + next((l.strip() for l in legacy.splitlines() if "PANIC" in l),
                     "?"))

    # And that the default took the other one, so the two checks above are
    # about a path this machine is not otherwise using.
    #
    # Anchored on the phrase the boot fact prints when the APIC is running,
    # not on "I/O APIC" alone: every sentence that explains a fallback names
    # the I/O APIC too - "because nothing answers at the I/O APIC's address" -
    # so the short match would pass on the very boot this exists to catch.
    #
    check("interrupts: an I/O APIC" in out,
          "the default boot did not take the APIC, so this machine only "
          "ever tests one of the two controllers")



def usb_audio(image, check):
    """**A USB speaker named, and what it offers said** - `docs/usbaudio.md`
    U1.

    QEMU's own speaker, `-device usb-audio` - UAC1, one setting, 48 kHz,
    16 bits, stereo, synchronous, 192 bytes a frame, exactly as
    `tools/test_uacdecode.c` holds the decoder to its bytes - and `lsusb`
    once the driver has watched: the driver's log names it a speaker and
    says the setting, and `lsusb` lists it driven as audio. Before U1 it
    was "no driver", class 01/01/00.

    Its control, `USBAUDIO_ABSENT=1`, boots without the speaker, and every
    check must fail.
    """
    extra = ("-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-audiodev", "none,id=ua0")

    if os.environ.get("USBAUDIO_ABSENT") is None:
        extra += ("-device", "usb-audio,bus=usb0.0,audiodev=ua0")

    out = boot(image, None, 90.0, typed=("lsusb",), extra=extra,
               after="xhci: watching for devices plugged in and out",
               until="lsusb: ")

    if out is None:
        check(False, "the machine would not boot with a USB speaker")
        return

    out = out.replace("\r", "")
    named = re.search(r"xhci: .* port \d+: a speaker, USB Audio Class 1: 1 setting$",
                      out, re.M)
    setting = re.search(r"xhci: .* port \d+:   plays on 1\.1: 2 channels, 16 bits, "
                        r"48000 Hz, synchronous, 192 bytes an interval$", out, re.M)
    # Its whole configuration, said so a real speaker's becomes a fixture:
    # QEMU's is 113 bytes, starting with the configuration descriptor's own.
    dumped = re.search(r"xhci: .* port \d+: its configuration, 113 bytes: 09 02 71 00 02 01",
                       out, re.M)
    rows = [l for l in out.splitlines() if re.match(r"\S+ port \d+ +[0-9a-f]{4}:[0-9a-f]{4}", l)]
    shown = "\n    ".join(rows) or "(lsusb listed nothing)"
    said = "\n    ".join(l for l in out.splitlines() if "xhci:" in l and "port" in l) or "(nothing)"

    check(named is not None, "the driver did not name a speaker, UAC1, one setting:\n    " + said)
    check(setting is not None,
          "the driver did not say the setting - 1.1, stereo, 16 bits, 48 kHz, "
          "synchronous, 192 bytes:\n    " + said)
    check(dumped is not None,
          "the driver did not say the speaker's configuration, 113 bytes:\n    " + said)
    check(any("46f4:0002" in l and "driven: audio" in l for l in rows),
          "lsusb did not list QEMU's speaker (46f4:0002) driven as audio:\n    " + shown)


def usb_audio_held(image, check):
    """The ten beeps, with the whole machine stopped for 120 ms five times
    while they play: the controller's clock goes on and the driver's sound is
    late. Every beep must still be played, in the time they take."""
    machine = PluggedMachine(image, (
        "-device", "qemu-xhci,id=usb0", "-audiodev", "none,id=ua0",
        "-device", "usb-audio,bus=usb0.0,audiodev=ua0",
        "-fw_cfg", "name=opt/kosmos/usbaudio,string=tone"))

    try:
        if not machine.wait_for(0, r"speaker: playing 10 beeps", 90):
            check(False, "the beeps never began")
            return

        for _ in range(5):
            time.sleep(0.7)
            machine.proc.send_signal(signal.SIGSTOP)
            time.sleep(0.12)
            machine.proc.send_signal(signal.SIGCONT)

        check(machine.wait_for(0, r"the beeps played", 20),
              "held up for 120 ms, the speaker did not play the rest of its beeps")
    finally:
        machine.close()


def usb_audio_tone(image, check):
    """**A USB speaker played** - `docs/usbaudio.md` U2.

    QEMU's speaker again, its sound written to a WAV file at its own 48 kHz,
    and the driver told `opt/kosmos/usbaudio=tone`: ten beeps of 440 Hz,
    400 ms in each second, fed by the driver over isochronous OUT. The
    driver says it started and that the beeps played - 480,000 frames - and
    the WAV holds them: beeps of the length and pitch played, at a level,
    and silence between. QEMU's clock is TCG's, so a beep may be cut short
    by a missed interval; most of the ten must be whole.

    Its control, `USBAUDIO_SILENT=1`, boots without the word, and every
    check must fail.
    """
    import struct

    wav = os.path.join(os.path.dirname(image), "usb-audio-tone.wav")

    if os.path.exists(wav):
        os.remove(wav)

    silent = os.environ.get("USBAUDIO_SILENT") is not None
    extra = ("-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-audiodev", "wav,id=ua0,path=%s,out.frequency=48000,"
                          "out.channels=2,out.format=s16" % wav,
             "-device", "usb-audio,bus=usb0.0,audiodev=ua0")

    if silent:
        out = boot(image, None, 90.0, typed=("lsusb",), extra=extra,
                   after="xhci: watching for devices plugged in and out",
                   until="lsusb: ")
    else:
        extra += ("-fw_cfg", "name=opt/kosmos/usbaudio,string=tone")
        out = boot(image, None, 150.0, extra=extra,
                   until="speaker: the beeps played")

    if out is None:
        check(False, "the machine would not boot with a USB speaker")
        return

    starved_in(out)

    out = out.replace("\r", "")
    said = "\n    ".join(l for l in out.splitlines() if "speaker" in l) or "(nothing)"
    started = re.search(r"port \d+: speaker: playing 10 beeps of 440 Hz on 1\.1 "
                        r"at 48000 Hz, 192 bytes an interval at most$", out, re.M)
    played = re.search(r"speaker: the beeps played - (\d+) frames in (\d+) "
                       r"intervals; (\d+) missed, (\d+) lost, (\d+) ran dry, "
                       r"(\d+) errors", out)

    check(started is not None,
          "the driver did not say it plays ten beeps on 1.1 at 48 kHz:\n    " + said)
    check(played is not None and int(played.group(1)) >= 480000
          and int(played.group(6)) == 0,
          "the driver did not say the beeps played, 480000 frames, no errors:\n    "
          + said)

    # The WAV's samples, left channel: QEMU writes the header's sizes only
    # when it closes, so the data is read from byte 44 whatever they say.
    samples = []

    if os.path.exists(wav):
        with open(wav, "rb") as f:
            data = f.read()[44:]
        n = len(data) // 4
        samples = [v for v in struct.unpack("<%dh" % (2 * n), data[:4 * n])][0::2]

    # Beeps: runs of sound, a gap of 20 ms of quiet ending one.
    beeps, start, quiet, peak = [], None, 0, 0

    for i, v in enumerate(samples):
        if abs(v) > 64:
            if start is None:
                start, crossings, last = i, 0, v
            quiet = 0
            peak = max(peak, abs(v))
        elif start is not None:
            quiet += 1
            if quiet > 960:
                beeps.append((start, i - quiet, crossings))
                start = None
        if start is not None:
            if last < 0 <= v:
                crossings += 1
            last = v

    whole = [b for b in beeps if 0.37 * 48000 <= b[1] - b[0] <= 0.43 * 48000]
    pitched = [b for b in whole if abs(b[2] / ((b[1] - b[0]) / 48000.0) - 440) < 15]
    shown = ", ".join("%.0f ms at %.0f Hz" % ((b[1] - b[0]) / 48.0,
                                             b[2] / max((b[1] - b[0]) / 48000.0, 1e-9))
                      for b in beeps[:12]) or "(no sound)"

    check(len(whole) >= 7,
          "the WAV did not hold seven or more whole 400 ms beeps of the ten (%d "
          "samples): %s" % (len(samples), shown))
    check(len(pitched) >= 7 and peak > 1000,
          "the beeps were not 440 Hz at a level (peak %d): %s" % (peak, shown))


def usb_audio_play(image, check):
    """**The mix through a USB speaker** - `docs/usbaudio.md` U3.

    The machine's own HD Audio and QEMU's USB speaker both present, as on
    the M700, and `opt/kosmos/audio=usb` saying the mix goes to the
    speaker. `beep 1000 2000` opens a stream like any program, its 44.1 kHz
    periods mixed by the audio server, converted to the speaker's 48 kHz
    (`pcm_convert_to`) and written into the ring init gave the server and
    the driver (`usbaudioring.h`); the driver feeds the speaker from it.
    QEMU's WAV must hold two seconds of 1 kHz - within half a per cent,
    which a conversion at the wrong rate (44.1 heard as 48 is 8.8% sharp)
    is far outside - with no gap in it.

    Its control, `USBAUDIO_HDA=1`, boots with `opt/kosmos/audio=machine`:
    the beep goes to HD Audio, the WAV stays silent, and every check must
    fail. Since U4 no word chooses the speaker: the newest device plays.
    """
    import struct

    wav = os.path.join(os.path.dirname(image), "usb-audio-play.wav")

    if os.path.exists(wav):
        os.remove(wav)

    extra = ("-device", "ich9-intel-hda",
             "-device", "hda-output,audiodev=a0",
             "-audiodev", "none,id=a0",
             "-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-audiodev", "wav,id=ua0,path=%s,out.frequency=48000,"
                          "out.channels=2,out.format=s16" % wav,
             "-device", "usb-audio,bus=usb0.0,audiodev=ua0")

    if os.environ.get("USBAUDIO_HDA") is not None:
        extra += ("-fw_cfg", "name=opt/kosmos/audio,string=machine")

    out = boot(image, None, 150.0, typed=("beep 1000 2000",), extra=extra,
               after="xhci: watching for devices plugged in and out",
               until="beep: 1000 Hz")

    if out is None:
        check(False, "the machine would not boot with HD Audio and a USB speaker")
        return

    starved_in(out)

    out = out.replace("\r", "")
    said = "\n    ".join(l for l in out.splitlines()
                         if "speaker" in l or "beep" in l) or "(nothing)"
    playing = re.search(r"port \d+: speaker: playing the mix on 1\.1 at 48000 Hz",
                        out)

    check(playing is not None and "beep: 1000 Hz" in out,
          "the driver did not say it plays the mix on 1.1 at 48 kHz:\n    " + said)

    samples = []

    if os.path.exists(wav):
        with open(wav, "rb") as f:
            data = f.read()[44:]
        n = len(data) // 4
        samples = list(struct.unpack("<%dh" % (2 * n), data[:4 * n]))[0::2]

    # The longest run of sound, a gap of 2 ms of quiet ending it.
    best, start, quiet, crossings, last = (0, 0, 0), None, 0, 0, 0

    for i, v in enumerate(samples + [0] * 200):
        if abs(v) > 64:
            if start is None:
                start, crossings, last = i, 0, v
            quiet = 0
        elif start is not None:
            quiet += 1
            if quiet > 96:
                end = i - quiet
                if end - start > best[1] - best[0]:
                    best = (start, end, crossings)
                start = None
        if start is not None:
            if last < 0 <= v:
                crossings += 1
            last = v

    seconds = (best[1] - best[0]) / 48000.0
    hz = best[2] / seconds if seconds > 0 else 0

    check(seconds >= 1.9,
          "the WAV did not hold two seconds of sound without a gap (%d samples; "
          "the longest run %.3f s)" % (len(samples), seconds))
    check(abs(hz - 1000) <= 5,
          "the beep reached the speaker at %.1f Hz, not 1000: converted at the "
          "wrong rate" % hz)


def lua_string(text):
    """`text` as a Lua long string, its level past any `]=*]` inside it."""
    level = 0

    while ("]" + "=" * level + "]") in text:
        level += 1

    return "[" + "=" * level + "[" + text + "]" + "=" * level + "]"


def wav_tone(path, after=44):
    """The longest run of sound in QEMU's WAV past byte `after`, a gap of
    2 ms of quiet ending it: its seconds and its pitch, from the left
    channel's rising crossings up to its last loud sample.

    **Up to it, not through the quiet after.** A tone cut off mid-cycle
    and resampled by a sinc rings for a few dozen samples under the
    threshold (testing.md 18.1003, U10b: +-45 at most, -57 dB), and counting
    those crossings read a 1000 Hz beep as 1007.6. The linear converter
    left nothing there to count."""
    import struct

    samples = []

    if os.path.exists(path):
        with open(path, "rb") as f:
            f.seek(max(44, after))
            data = f.read()
        n = len(data) // 4
        samples = list(struct.unpack("<%dh" % (2 * n), data[:4 * n]))[0::2]

    best, start, quiet, crossings, last, loud = (0, 0, 0), None, 0, 0, 0, 0

    for i, v in enumerate(samples + [0] * 200):
        if start is not None:
            if last < 0 <= v:
                crossings += 1
            last = v
        if abs(v) > 64:
            if start is None:
                start, crossings, last = i, 0, v
            quiet = 0
            loud = crossings
        elif start is not None:
            quiet += 1
            if quiet > 96:
                end = i - quiet
                if end - start > best[1] - best[0]:
                    best = (start, end, loud)
                start = None

    seconds = (best[1] - best[0]) / 48000.0
    return seconds, (best[2] / seconds if seconds > 0 else 0)


def usb_audio_choose(image, check):
    """**Which device plays, and a speaker pulled out mid-song** -
    `docs/usbaudio.md` U4.

    HD Audio and QEMU's USB speaker, the speaker plugged in through QEMU's
    monitor so it can be pulled out the same way. At the prompt:

      * `audio.devices()` lists both, the speaker playing - the newest -
        named by its product string, with what it offers;
      * a door given to `audio.watch` is pulsed when the machine's own is
        chosen, and `beep` then sends nothing to the speaker's WAV;
      * choosing "" again, the newest, a beep reaches the WAV;
      * a beep of three seconds with the speaker pulled out after one
        still ends in its three, the rest on HD Audio, the program never
        told; the list then has only the machine's, playing;
      * plugged in again, the speaker plays again with nothing chosen.

    Its control, `USBAUDIO_STUCK=1`, boots with `opt/kosmos/audio=machine`
    and never chooses: the speaker is never the one playing, and the checks
    that hear it fail.
    """
    wav = os.path.join(os.path.dirname(image), "usb-audio-choose.wav")

    if os.path.exists(wav):
        os.remove(wav)

    extra = ("-device", "ich9-intel-hda",
             "-device", "hda-output,audiodev=a0",
             "-audiodev", "none,id=a0",
             "-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-audiodev", "wav,id=ua0,path=%s,out.frequency=48000,"
                          "out.channels=2,out.format=s16" % wav)
    stuck = os.environ.get("USBAUDIO_STUCK") is not None

    if stuck:
        extra += ("-fw_cfg", "name=opt/kosmos/audio,string=machine")

    machine = PluggedMachine(image, extra)
    # The shell has no `use`; a program does. Each step is a program in
    # /Temporary, as `run_bluetooth.py`'s are.
    head = 'local A = use("/Kosmos/Libraries/audio.lua") '
    programs = {
        "devs": head + ('local d, c = A.devices() for _, x in ipairs(d or {}) do '
                        'print("DEV " .. x.name .. " " .. x.kind .. " " .. tostring(x.playing) .. " " '
                        '.. x.rate .. " " .. table.concat(x.offers.bits, "/")) end '
                        'print("CHOSEN [" .. tostring(c) .. "]")'),
        "watched": head + ('local W = sys.endpoint() print("WATCH " .. tostring(A.watch(4242, W))) '
                           'A.choose("Built-in") local m = sys.receive(W, false, 500) '
                           'print("TOLD " .. tostring(m and m.pulse and m.code))'),
        "newest": head + ('A.choose(%s) print("CHOSE")' % ('"Built-in"' if stuck else '""')),
    }
    show = "run /Temporary/devs.lua"

    def speaker_playing(text):
        return re.search(r"DEV \S.* usb true 48000 16", text) is not None

    try:
        if not machine.wait_for(0, r"kosmos> ", 90) or \
           not machine.wait_for(0, r"xhci: watching for devices plugged in and out", 60):
            check(False, "the machine did not reach a prompt with its USB driver watching")
            return

        mark = machine.mark()
        machine.monitor.ask("device_add usb-audio,id=spk,bus=usb0.0,audiodev=ua0", quiet=0.3)
        plugged = machine.wait_for(mark, r"speaker: playing the mix on 1\.1 at 48000 Hz", 30)
        check(plugged, "the speaker plugged in was not streamed: %r"
              % [l for l in machine.since(mark).splitlines() if "speaker" in l][-3:])


        for name, text in programs.items():
            machine.typed('fs.write("/Temporary/%s.lua", %s) print("WROTE")'
                          % (name, lua_string(text)), r"WROTE", 10)

        _, listed = machine.typed(show, r"CHOSEN \[", 20)
        check(speaker_playing(listed)
              and re.search(r"DEV Built-in machine false 44100 16", listed) is not None
              and "CHOSEN []" in listed,
              "the list was not the machine's and the speaker's, the speaker playing: %r"
              % [l for l in listed.splitlines() if l.startswith(("DEV", "CHOSEN"))])

        # A door, watched: pulsed when the machine's own is chosen.
        _, chose = machine.typed("run /Temporary/watched.lua", r"TOLD ", 20)
        check("TOLD 4242" in chose, "the watching door was not pulsed with its code "
              "when the machine's own was chosen: %r" % chose[-200:])

        size = os.path.getsize(wav) if os.path.exists(wav) else 44
        machine.typed("beep 1000 800", r"beep: 1000 Hz", 30)
        quiet, _ = wav_tone(wav, size)
        check(quiet < 0.1, "with the machine's own chosen the beep still reached the "
              "speaker: %.3f s of it" % quiet)

        machine.typed("run /Temporary/newest.lua", r"CHOSE", 20)
        size = os.path.getsize(wav) if os.path.exists(wav) else 44
        machine.typed("beep 1000 800", r"beep: 1000 Hz", 30)
        heard, hz = wav_tone(wav, size)
        check(heard >= 0.7 and abs(hz - 1000) <= 5,
              "chosen again, the speaker did not play the beep: %.3f s at %.1f Hz"
              % (heard, hz))

        # Pulled out mid-beep.
        mark = machine.mark()
        size = os.path.getsize(wav) if os.path.exists(wav) else 44
        machine.proc.stdin.write(b"beep 1000 3000\n")
        machine.proc.stdin.flush()
        started = time.time()
        deadline = started + 10

        while time.time() < deadline and wav_tone(wav, size)[0] < 0.5:
            time.sleep(0.1)

        machine.monitor.ask("device_del spk", quiet=0.3)
        ended = machine.wait_for(mark, r"beep: 1000 Hz[\s\S]*kosmos>", 30)
        took = time.time() - started
        check(ended and took < 8.0,
              "a beep with the speaker pulled out mid-way did not end (%.1f s): %r"
              % (took, machine.since(mark)[-300:]))

        _, after = machine.typed(show, r"CHOSEN \[", 20)
        check(re.search(r"DEV Built-in machine true 44100 16", after) is not None
              and " usb " not in after,
              "pulled out, the list was not the machine's alone, playing: %r"
              % [l for l in after.splitlines() if l.startswith(("DEV", "CHOSEN"))])

        mark = machine.mark()
        machine.monitor.ask("device_add usb-audio,id=spk2,bus=usb0.0,audiodev=ua0", quiet=0.3)
        machine.wait_for(mark, r"speaker: playing the mix", 30)
        _, again = machine.typed(show, r"CHOSEN \[", 20)
        check(speaker_playing(again),
              "plugged in again with nothing chosen, the speaker did not play: %r"
              % [l for l in again.splitlines() if l.startswith(("DEV", "CHOSEN"))])
    finally:
        machine.close()


def usb_audio_format(image, check):
    """**Streams in formats of their own, converted into the mix** -
    `docs/usbaudio.md` U10c.

    HD Audio for the mix's clock and QEMU's USB speaker, plugged in, its
    sound written to a WAV at 48 kHz. A program opens a stream with a
    format - `audio.open(name, periods, { rate, bits, channels })` - and
    writes 0.8 s of a tone in it, at half scale, as a file would hold it:

      * 96 kHz, 24 bits, stereo, 1000 Hz;
      * 48 kHz, 32 bits, mono, 1000 Hz;
      * 22.05 kHz, 16 bits, stereo, 1050 Hz;
      * 44.1 kHz, 16 bits, stereo, 1050 Hz - the mix's own, said aloud.

    Each must reach the speaker as that tone, 0.7 s of it and within 5 Hz,
    and its position must come back in the stream's own frames, within a
    period of all it wrote. A format the server cannot take - 20
    bits - is refused by number, and said.

    Its control is the server built to take every stream's rate for the
    mix's (`testing.md` 18.1010): the pitches move by the ratio and the
    first three tones fail.
    """
    wav = os.path.join(os.path.dirname(image), "usb-audio-format.wav")

    if os.path.exists(wav):
        os.remove(wav)

    extra = ("-device", "ich9-intel-hda",
             "-device", "hda-output,audiodev=a0",
             "-audiodev", "none,id=a0",
             "-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-audiodev", "wav,id=ua0,path=%s,out.frequency=48000,"
                          "out.channels=2,out.format=s16" % wav)
    machine = PluggedMachine(image, extra)
    program = r"""
local A = use("/Kosmos/Libraries/audio.lua")
local rate, bits, ch, hz = %d, %d, %d, %d
local s, why = A.open("format", 8, { rate = rate, bits = bits, channels = ch })
if not s then print("FMT refused " .. tostring(why)) return end
local per = rate // hz
local code = bits == 16 and "<i2" or bits == 24 and "<i3" or "<i4"
local amp = (1 << (bits - 1)) // 2
local cyc = {}
for i = 0, per - 1 do
  local one = string.pack(code, math.floor(math.sin(2 * math.pi * i / per) * amp))
  cyc[#cyc + 1] = ch == 2 and one .. one or one
end
local tone = table.concat(cyc):rep(hz * 8 // 10)
print("FMT open " .. s.frames .. " frames, " .. s.period .. " bytes")
for at = 1, #tone, s.period do
  local ok, w = s:write(tone:sub(at, at + s.period - 1))
  if not ok then local st = A.stats() or {} print("FMT stopped " .. tostring(w) .. " mixes " .. tostring(st.mixes) .. " starved " .. tostring(st.starved) .. " late " .. tostring(st.late)) break end
end
local want = #tone // (ch * bits // 8)
for _ = 1, 2000 do
  if s:position() >= want then break end
  sys.sleep(1)
end
print("FMT played " .. s:position() .. " of " .. want .. " frames " .. s.frames)
s:close()
"""
    tones = [(96000, 24, 2, 1000), (48000, 32, 1, 1000),
             (22050, 16, 2, 1050), (44100, 16, 2, 1050)]

    try:
        if not machine.wait_for(0, r"kosmos> ", 90) or \
           not machine.wait_for(0, r"xhci: watching for devices plugged in and out", 60):
            check(False, "the machine did not reach a prompt with its USB driver watching")
            return

        mark = machine.mark()
        machine.monitor.ask("device_add usb-audio,id=spk,bus=usb0.0,audiodev=ua0", quiet=0.3)
        check(machine.wait_for(mark, r"speaker: playing the mix on 1\.1 at 48000 Hz", 30),
              "the speaker plugged in was not streamed")

        for rate, bits, ch, hz in tones + [(48000, 20, 2, 1000)]:
            name = "fmt%d_%d_%d" % (rate, bits, ch)
            # One line: what is typed at the prompt ends at its newline.
            text = " ".join(l.strip() for l in (program % (rate, bits, ch, hz)).splitlines()
                            if l.strip())
            # And in pieces: the prompt keeps a line of only so many bytes.
            machine.typed('FMT_T = ""', r"", 10)

            for at in range(0, len(text), 300):
                machine.typed('FMT_T = FMT_T .. %s' % lua_string(text[at:at + 300]), r"", 10)

            wrote, said = machine.typed('fs.write("/Temporary/%s.lua", FMT_T) print("WROTE")'
                                        % name, r"WROTE", 10)
            check(wrote, "the program for %s was not written: %r" % (name, said[-300:]))

        for rate, bits, ch, hz in tones:
            label = "%d Hz, %d bits, %d channel%s" % (rate, bits, ch, "s" if ch > 1 else "")
            size = os.path.getsize(wav) if os.path.exists(wav) else 44
            _, out = machine.typed("run /Temporary/fmt%d_%d_%d.lua" % (rate, bits, ch),
                                   r"FMT (?:played|refused|stopped)[^\n]*\n", 120)
            played = re.search(r"FMT played (\d+) of (\d+) frames (\d+)", out)
            heard, pitch = wav_tone(wav, size)
            check(heard >= 0.7 and abs(pitch - hz) <= 5,
                  "%s: the speaker did not play %d Hz for 0.7 s - %.3f s at %.1f Hz: %r"
                  % (label, hz, heard, pitch,
                     [l for l in out.splitlines() if l.startswith("FMT")]
                     or out[-400:]))
            # Within a period of all it wrote, either way: the end is
            # padded to a period, and the filters' taps - the stream's and
            # the speaker's - hold its last 33 frames or so. Counted in the
            # mix's frames instead it would be 2.2 times off at 96 kHz.
            check(played is not None
                  and abs(int(played.group(1)) - int(played.group(2)))
                  <= int(played.group(3)) + 64,
                  "%s: the position was not the stream's frames, within a period of all "
                  "it wrote: %r" % (label, played and played.group(0)))

        _, out = machine.typed("run /Temporary/fmt48000_20_2.lua", r"FMT refused[^\n]*\n", 30)
        check("FMT refused the audio server cannot take that format" in out,
              "20 bits was not refused as a format: %r"
              % [l for l in out.splitlines() if l.startswith("FMT")])
    finally:
        machine.close()


def usb_audio_exact(image, check):
    """**Whether a stream is heard bit for bit, and why not** -
    `docs/usbaudio.md` U10e.

    HD Audio for the machine's clock and QEMU's USB speaker plugged in, at
    48 kHz and 16 bits, so the mix runs at 48 kHz (U10d). A program plays
    0.6 s of a tone and, half way, asks `audio.streams()` about its own
    stream:

      * 48 kHz, 16 bits, at unity, alone - exact;
      * the same at a gain of 253 of 256 - "volume";
      * 44.1 kHz, 16 bits - "rate";
      * 48 kHz, 24 bits, into the speaker's 16 - "narrowed";
      * 48 kHz, 16 bits, with a second stream playing beside it - "mixed".

    Each is held to its exact words, and the stream's own format to what
    it opened. Its control is the server built to call every stream exact
    (`testing.md` 18.1013): the four reasons fail and the first passes.
    """
    wav = os.path.join(os.path.dirname(image), "usb-audio-exact.wav")

    if os.path.exists(wav):
        os.remove(wav)

    extra = ("-device", "ich9-intel-hda",
             "-device", "hda-output,audiodev=a0",
             "-audiodev", "none,id=a0",
             "-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-audiodev", "wav,id=ua0,path=%s,out.frequency=48000,"
                          "out.channels=2,out.format=s16" % wav)
    machine = PluggedMachine(image, extra)
    program = r"""
local A = use("/Kosmos/Libraries/audio.lua")
local rate, bits, gain, two = %d, %d, %d, %d
local function tone(r, b, hz)
  local per = r // hz
  local code = b == 16 and "<i2" or "<i3"
  local amp = (1 << (b - 1)) // 2
  local cyc = {}
  for i = 0, per - 1 do
    local one = string.pack(code, math.floor(math.sin(2 * math.pi * i / per) * amp))
    cyc[#cyc + 1] = one .. one
  end
  return table.concat(cyc):rep(hz * 6 // 10)
end
local s, why = A.open("exact", 8, { rate = rate, bits = bits, channels = 2 })
if not s then print("EX refused " .. tostring(why)) return end
if gain ~= 256 then A.set({ stream = s.id, gain = gain }) end
local t = two == 1 and A.open("other", 8, { rate = 48000, bits = 16, channels = 2 }) or nil
local mine, other = tone(rate, bits, 1000), tone(48000, 16, 700)
local said = false
for at = 1, #mine, s.period do
  s:write(mine:sub(at, at + s.period - 1))
  if t then t:write(other:sub(at, at + t.period - 1)) end
  if not said and at > #mine // 2 then
    said = true
    for _, e in ipairs(A.streams()) do
      if e.stream == s.id then
        print("EX " .. e.rate .. "/" .. e.bits .. "/" .. e.channels .. " "
              .. (e.exact and "exact" or "inexact") .. " [" .. e.why .. "]")
      end
    end
  end
end
s:close()
if t then t:close() end
print("EX done")
"""
    cases = [(48000, 16, 256, 0, "exact []"),
             (48000, 16, 253, 0, "inexact [volume]"),
             (44100, 16, 256, 0, "inexact [rate]"),
             (48000, 24, 256, 0, "inexact [narrowed]"),
             (48000, 16, 256, 1, "inexact [mixed]")]

    try:
        if not machine.wait_for(0, r"kosmos> ", 90) or \
           not machine.wait_for(0, r"xhci: watching for devices plugged in and out", 60):
            check(False, "the machine did not reach a prompt with its USB driver watching")
            return

        mark = machine.mark()
        machine.monitor.ask("device_add usb-audio,id=spk,bus=usb0.0,audiodev=ua0", quiet=0.3)
        check(machine.wait_for(mark, r"speaker: playing the mix on 1\.1 at 48000 Hz", 30),
              "the speaker plugged in was not streamed")

        for n, (rate, bits, gain, two, _) in enumerate(cases):
            text = " ".join(l.strip() for l in
                            (program % (rate, bits, gain, two)).splitlines() if l.strip())
            machine.typed('EX_T = ""', r"", 10)

            for at in range(0, len(text), 300):
                machine.typed('EX_T = EX_T .. %s' % lua_string(text[at:at + 300]), r"", 10)

            wrote, said = machine.typed('fs.write("/Temporary/ex%d.lua", EX_T) print("WROTE")'
                                        % n, r"WROTE", 10)
            check(wrote, "the program for case %d was not written: %r" % (n, said[-300:]))

        for n, (rate, bits, gain, two, want) in enumerate(cases):
            label = "%d/%d, gain %d%s" % (rate, bits, gain, ", beside another" if two else "")
            _, out = machine.typed("run /Temporary/ex%d.lua" % n,
                                   r"EX (?:done|refused)[^\n]*\n", 120)
            got = re.search(r"EX (\d+)/(\d+)/(\d+) (\w+ \[[a-z, ]*\])", out)
            check(got is not None and got.group(4) == want
                  and got.group(1, 2, 3) == (str(rate), str(bits), "2"),
                  "%s: the stream was not said %s at %d/%d/2: %r"
                  % (label, want, rate, bits,
                     [l for l in out.splitlines() if l.startswith("EX")] or out[-400:]))
    finally:
        machine.close()


def noise_frames(seed, frames):
    """The noise the bit-for-bit part's program writes, made the same way:
    a 31-bit LCG, each step's top 16 bits a sample, left then right."""
    out, x = [], seed

    for _ in range(2 * frames):
        x = (x * 1103515245 + 12345) & 0x7fffffff
        out.append((x >> 15) - 32768)

    return out


def wav_holds(path, after, want):
    """Whether QEMU's WAV, past byte `after`, holds `want` - interleaved
    16-bit samples - bit for bit: its first four frames found, then every
    sample from there compared. The offset in frames, or None."""
    import struct

    if not os.path.exists(path):
        return None

    with open(path, "rb") as f:
        f.seek(max(44, after))
        data = f.read()

    body = struct.pack("<%dh" % len(want), *want)
    at = data.find(body[:16])

    while at >= 0:
        if at % 4 == 0 and data[at:at + len(body)] == body:
            return at // 4
        at = data.find(body[:16], at + 1)

    return None


def usb_audio_exact_bits(image, check):
    """**Bit for bit, when the server says exact** - `docs/usbaudio.md`
    U10f, under QEMU.

    HD Audio for the machine's clock and QEMU's USB speaker at 48 kHz and 16
    bits, its sound written to a WAV. A program writes 0.8 s of noise from a
    known seed at 48/16 - a 31-bit LCG, the same here - and, half way, reads
    its stream's `exact` and `why`:

      * at unity and alone, the WAV must hold the first 32,768 frames
        unchanged, and the server must say exact;
      * at a gain of 253 of 256, beside a 700 Hz tone, and at 44.1 kHz,
        the noise must not be found, and the server must say "volume",
        "mixed" and "rate".

    So `exact` (U10e) is held to what the speaker was sent, both ways.

    **The master on the speaker's own volume** (U10g). QEMU's speaker
    scales samples by its volume over 255 and its 0 dB is 240, so only its
    top, +8 dB, passes them untouched (`testing.md` 18.1014). `xhci` takes
    that top as the master's 256 - a quirk named for QEMU's 46f4:0002 - and
    sets it when the speaker is opened: the range said, -128 to +8 dB in
    steps of 0.53, and "master 256 ... +8.00 dB (2048)", the first set.
    Then, after the four cases above:

      * the master at 128: a second set, +2.16 dB (553), and the speaker's
        own read back within one of its steps; the noise played again at
        unity must be said `exact []` - the master is the speaker's, not
        the stream's - and is not bit for bit in the WAV, since QEMU records
        after its volume. It must be there at QEMU's level for 553, 244/255
        of itself by its loudest tenth of a second, between 0.93 and 0.98;
      * the master at 256 again: a third set, +8.00 dB (2048), and the noise
        bit for bit once more.

    Bit for bit at a master of 50% cannot be shown under QEMU, whose WAV is
    written after its own volume; on the M60 it is the driver's counts and
    the ear.

    **Controls.** The server's mix built a least bit off at unity: the
    first case fails the WAV, with the server still saying exact. And the
    master left in the mix where the speaker carries it (`master_in_mix`
    returning `master` whatever `master_hw` says): the noise at a master of
    128 arrives at 0.48 of itself, outside the band, and that case fails.
    """
    wav = os.path.join(os.path.dirname(image), "usb-audio-bits.wav")

    if os.path.exists(wav):
        os.remove(wav)

    extra = ["-device", "ich9-intel-hda",
             "-device", "hda-output,audiodev=a0",
             "-audiodev", "none,id=a0",
             "-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-audiodev", "wav,id=ua0,path=%s,out.frequency=48000,"
                          "out.channels=2,out.format=s16" % wav]

    machine = PluggedMachine(image, extra)
    seed, frames, compared = 12345, 38400, 32768
    program = r"""
local A = use("/Kosmos/Libraries/audio.lua")
local rate, gain, two = %d, %d, %d
local s, why = A.open("bits", 8, { rate = rate, bits = 16, channels = 2 })
if not s then print("BB refused " .. tostring(why)) return end
if gain ~= 256 then A.set({ stream = s.id, gain = gain }) end
local x, buf = %d, {}
for i = 1, 2 * %d do
  x = (x * 1103515245 + 12345) & 0x7fffffff
  buf[i] = string.pack("<i2", (x >> 15) - 32768)
end
local mine = table.concat(buf)
local t, other = nil, nil
if two == 1 then
  t = A.open("beep", 8, { rate = 48000, bits = 16, channels = 2 })
  local cyc = {}
  for i = 0, 47 do
    local one = string.pack("<i2", math.floor(math.sin(2 * math.pi * i / 48) * 8000))
    cyc[#cyc + 1] = one .. one
  end
  other = table.concat(cyc):rep(800)
end
local said = false
for at = 1, #mine, s.period do
  s:write(mine:sub(at, at + s.period - 1))
  if t then t:write(other:sub(at, at + t.period - 1)) end
  if not said and at > #mine // 2 then
    said = true
    for _, e in ipairs(A.streams()) do
      if e.stream == s.id then
        print("BB " .. (e.exact and "exact" or "inexact") .. " [" .. e.why .. "]")
      end
    end
  end
end
for _ = 1, 2000 do
  if s:position() >= %d then break end
  sys.sleep(1)
end
s:close()
if t then t:close() end
print("BB done")
"""
    cases = [(48000, 256, 0, True, "exact []"),
             (48000, 253, 0, False, "inexact [volume]"),
             (48000, 256, 1, False, "inexact [mixed]"),
             (44100, 256, 0, False, "inexact [rate]")]
    want = noise_frames(seed, compared)

    try:
        if not machine.wait_for(0, r"kosmos> ", 90) or \
           not machine.wait_for(0, r"xhci: watching for devices plugged in and out", 60):
            check(False, "the machine did not reach a prompt with its USB driver watching")
            return

        mark = machine.mark()
        machine.monitor.ask("device_add usb-audio,id=spk,bus=usb0.0,audiodev=ua0", quiet=0.3)
        check(machine.wait_for(mark, r"speaker: playing the mix on 1\.1 at 48000 Hz", 30),
              "the speaker plugged in was not streamed")
        check(machine.wait_for(mark, r"speaker: its own volume carries the master: unit 2, "
                                     r"-128\.00 to \+8\.00 dB in steps of 0\.53 dB, its top "
                                     r"\+8\.00 dB(?![ ,(])", 10)
              and machine.wait_for(mark, r"speaker: its own volume is on each of 2 channels, "
                                         r"a mute on its master \(QEMU's speaker: unity at "
                                         r"its MAX\)", 10),
              "the speaker's own volume was not said to carry the master: %r"
              % [l for l in machine.since(mark).splitlines() if "speaker" in l][-4:])
        first = volume_set(machine, mark, 256, 2048, 1)
        check(first is not None and abs(first - 2048) <= 136, "the master's 256 was not set on the speaker's own volume as "
                     "+8.00 dB (2048), its first set, and read back within a step: %r"
              % [l for l in machine.since(mark).splitlines() if "speaker" in l][-4:])

        for n, (rate, gain, two, _, _) in enumerate(cases):
            text = " ".join(l.strip() for l in
                            (program % (rate, gain, two, seed, frames, frames)).splitlines()
                            if l.strip())
            machine.typed('BB_T = ""', r"", 10)

            for at in range(0, len(text), 300):
                machine.typed('BB_T = BB_T .. %s' % lua_string(text[at:at + 300]), r"", 10)

            wrote, said = machine.typed('fs.write("/Temporary/bb%d.lua", BB_T) print("WROTE")'
                                        % n, r"WROTE", 10)
            check(wrote, "the program for case %d was not written: %r" % (n, said[-300:]))

        for n, (rate, gain, two, whole, words) in enumerate(cases):
            label = "%d/16, gain %d%s" % (rate, gain, ", beside a tone" if two else "")
            size = os.path.getsize(wav) if os.path.exists(wav) else 44
            _, out = machine.typed("run /Temporary/bb%d.lua" % n,
                                   r"BB (?:done|refused)[^\n]*\n", 120)
            got = re.search(r"BB (\w+ \[[a-z, ]*\])", out)
            check(got is not None and got.group(1) == words,
                  "%s: the server did not say %s: %r"
                  % (label, words, [l for l in out.splitlines() if l.startswith("BB")]
                     or out[-400:]))
            at = wav_holds(wav, size, want)

            if whole:
                check(at is not None,
                      "%s: the speaker was not sent the noise bit for bit" % label)
                if at is not None:
                    print("usb_audio_exact_bits: %s - %d frames bit for bit, from frame %d"
                          % (label, compared, at))
            else:
                check(at is None,
                      "%s: the noise was found bit for bit, and it should not have been"
                      % label)

        # **The master on the speaker's own volume** (U10g): 128, then 256.
        for level, value, sets, whole in ((128, 553, 2, False), (256, 2048, 3, True)):
            mark = machine.mark()
            # The shell has no `use`; a program does.
            machine.typed('fs.write("/Temporary/ms%d.lua", %s) print("WROTE")'
                          % (level, lua_string('use("/Kosmos/Libraries/audio.lua")'
                                               '.set({ master = %d }) print("MS" .. "SET")'
                                               % level)), r"WROTE", 10)
            machine.typed("run /Temporary/ms%d.lua" % level, r"MSSET", 10)
            back = volume_set(machine, mark, level, value, sets)
            check(back is not None and abs(back - value) <= 136,
                  "the master at %d was not set on the speaker's own volume as %d, "
                  "set %d, and read back within a step of it: %r"
                  % (level, value, sets, machine.since(mark).splitlines()[-25:]))

            label = "48000/16 at a master of %d" % level
            size = os.path.getsize(wav) if os.path.exists(wav) else 44
            _, out = machine.typed("run /Temporary/bb0.lua", r"BB (?:done|refused)[^\n]*\n", 120)
            got = re.search(r"BB (\w+ \[[a-z, ]*\])", out)
            check(got is not None and got.group(1) == "exact []",
                  "%s: the server did not say exact [], the master being the "
                  "speaker's: %r" % (label, [l for l in out.splitlines()
                                             if l.startswith("BB")] or out[-400:]))
            at = wav_holds(wav, size, want)

            if whole:
                check(at is not None,
                      "%s: the speaker was not sent the noise bit for bit" % label)
            else:
                ratio = wav_loudness(wav, size, want)
                check(at is None and ratio is not None and 0.93 <= ratio <= 0.98,
                      "%s: the noise should have come at QEMU's 244/255 of itself and "
                      "not bit for bit; found %s, at %s of itself"
                      % (label, "bit for bit" if at is not None else "not bit for bit",
                         "nothing" if ratio is None else "%.3f" % ratio))
                if ratio is not None:
                    print("usb_audio_exact_bits: %s - said exact, heard at %.3f of itself "
                          "through QEMU's own volume" % (label, ratio))
    finally:
        machine.close()


def volume_set(machine, mark, level, value, sets):
    """`xhci`'s word that the master's `level` was set on the speaker's own
    volume as `value`, its `sets`th time (U10g): what the speaker read back,
    or None when the line did not come."""
    said = r"speaker: master %d on its own volume, [-+]\d+\.\d\d dB \(%d\), read back " \
           r"(-?\d+); %d sets?" % (level, value, sets)

    if not machine.wait_for(mark, said, 10):
        return None

    got = re.search(said, machine.since(mark))
    return int(got.group(1)) if got else None


def wav_loudness(path, after, want):
    """How loud QEMU's WAV is, past byte `after`, against `want`: the RMS of
    its loudest tenth of a second over the RMS of `want`. None when there is
    nothing there."""
    import math
    import struct

    if not os.path.exists(path):
        return None

    with open(path, "rb") as f:
        f.seek(max(44, after))
        data = f.read()

    samples = struct.unpack("<%dh" % (len(data) // 2), data[:len(data) // 2 * 2])
    window, best = 9600, 0.0           # 4800 frames, both channels

    for at in range(0, len(samples) - window, window // 2):
        part = samples[at:at + window]
        best = max(best, sum(v * v for v in part) / window)

    whole = sum(v * v for v in want) / len(want)
    return math.sqrt(best / whole) if best > 0 and whole > 0 else None


def usb_audio_switch(image, check):
    """**The speaker's setting follows the best stream** -
    `docs/usbaudio.md` U10d.

    HD Audio for the machine's clock, QEMU's USB speaker plugged in, its
    sound written to a WAV at 48 kHz, and `opt/kosmos/usbaudio=switch`:
    QEMU's speaker has one setting, 48 kHz of 16 bits, so the best it
    offers for any stream is the one it has, and the option makes the
    driver switch to it anyway - which is every step of a switch but the
    format: the server asked, `switching` said, the ring drained, the
    endpoint stopped and dropped, setting 0, the setting and rate again,
    the TDs restarted, and the new generation taken up by the server.

      * A 96 kHz, 24-bit stream asks for 96/24: the switch is said, timed,
        and the tone is heard through it, 1.2 s of 1.5 at its pitch, and
        its position comes back in its own frames;
      * then a 44.1 kHz, 16-bit stream - format 0's - asks for 44.1/16,
        and the speaker switches again and plays it.

    The mix runs at the speaker's 48 kHz throughout (U10d), so the second
    tone is converted per stream, not at the door.

    Its control, `USBAUDIO_NOSWITCH=1`, boots without the option: QEMU's
    speaker has nothing better, so nothing switches, and the two checks
    that a switch was said fail while the tones still play.
    """
    wav = os.path.join(os.path.dirname(image), "usb-audio-switch.wav")

    if os.path.exists(wav):
        os.remove(wav)

    extra = ["-device", "ich9-intel-hda",
             "-device", "hda-output,audiodev=a0",
             "-audiodev", "none,id=a0",
             "-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-audiodev", "wav,id=ua0,path=%s,out.frequency=48000,"
                          "out.channels=2,out.format=s16" % wav]

    if os.environ.get("USBAUDIO_NOSWITCH") != "1":
        extra += ["-fw_cfg", "name=opt/kosmos/usbaudio,string=switch"]

    machine = PluggedMachine(image, extra)
    program = r"""
local A = use("/Kosmos/Libraries/audio.lua")
local rate, bits, ch, hz, tenths = %d, %d, %d, %d, %d
local fmt = rate ~= 44100 and { rate = rate, bits = bits, channels = ch } or nil
local s, why = A.open("switch", 8, fmt)
if not s then print("SW refused " .. tostring(why)) return end
local per = rate // hz
local code = bits == 16 and "<i2" or bits == 24 and "<i3" or "<i4"
local amp = (1 << (bits - 1)) // 2
local cyc = {}
for i = 0, per - 1 do
  local one = string.pack(code, math.floor(math.sin(2 * math.pi * i / per) * amp))
  cyc[#cyc + 1] = ch == 2 and one .. one or one
end
local tone = table.concat(cyc):rep(hz * tenths // 10)
for at = 1, #tone, s.period do
  local ok, w = s:write(tone:sub(at, at + s.period - 1))
  if not ok then print("SW stopped " .. tostring(w)) break end
end
local want = #tone // (ch * bits // 8)
for _ = 1, 3000 do
  if s:position() >= want then break end
  sys.sleep(1)
end
print("SW played " .. s:position() .. " of " .. want .. " frames " .. s.frames)
s:close()
"""
    tones = [(96000, 24, 2, 1000, 15), (44100, 16, 2, 1050, 15)]
    switched = (r"speaker: switched 1\.1 48000/16 to 1\.1 48000/16 for %d/%d: "
                r"drained in (\d+) ms, switched in (\d+) ms")

    try:
        if not machine.wait_for(0, r"kosmos> ", 90) or \
           not machine.wait_for(0, r"xhci: watching for devices plugged in and out", 60):
            check(False, "the machine did not reach a prompt with its USB driver watching")
            return

        mark = machine.mark()
        machine.monitor.ask("device_add usb-audio,id=spk,bus=usb0.0,audiodev=ua0", quiet=0.3)
        check(machine.wait_for(mark, r"speaker: playing the mix on 1\.1 at 48000 Hz", 30),
              "the speaker plugged in was not streamed")

        for rate, bits, ch, hz, tenths in tones:
            name = "sw%d_%d" % (rate, bits)
            text = " ".join(l.strip() for l in
                            (program % (rate, bits, ch, hz, tenths)).splitlines()
                            if l.strip())
            machine.typed('SW_T = ""', r"", 10)

            for at in range(0, len(text), 300):
                machine.typed('SW_T = SW_T .. %s' % lua_string(text[at:at + 300]), r"", 10)

            wrote, said = machine.typed('fs.write("/Temporary/%s.lua", SW_T) print("WROTE")'
                                        % name, r"WROTE", 10)
            check(wrote, "the program for %s was not written: %r" % (name, said[-300:]))

        for rate, bits, ch, hz, tenths in tones:
            label = "%d Hz, %d bits" % (rate, bits)
            size = os.path.getsize(wav) if os.path.exists(wav) else 44
            mark = machine.mark()
            _, out = machine.typed("run /Temporary/sw%d_%d.lua" % (rate, bits),
                                   r"SW (?:played|refused|stopped)[^\n]*\n", 120)
            said = re.search(switched % (rate, bits), machine.since(mark))
            check(said is not None,
                  "%s: the speaker's switch for it was not said: %r"
                  % (label, [l for l in machine.since(mark).splitlines()
                             if "speaker" in l][-4:]))
            if said:
                print("usb_audio_switch: %s - drained in %s ms, switched in %s ms"
                      % (label, said.group(1), said.group(2)))
            played = re.search(r"SW played (\d+) of (\d+) frames (\d+)", out)
            heard, pitch = wav_tone(wav, size)
            check(heard >= tenths / 10.0 - 0.3 and abs(pitch - hz) <= 5,
                  "%s: the speaker did not play %d Hz through the switch - %.3f s at "
                  "%.1f Hz: %r" % (label, hz, heard, pitch,
                                   [l for l in out.splitlines() if l.startswith("SW")]
                                   or out[-400:]))
            # Two periods: one as U10c's, and the part of one a converter
            # held when the switch let it go.
            check(played is not None
                  and abs(int(played.group(1)) - int(played.group(2)))
                  <= 2 * int(played.group(3)) + 64,
                  "%s: the position was not the stream's frames, within two periods of "
                  "all it wrote: %r" % (label, played and played.group(0)))
    finally:
        machine.close()


def usb_audio_mixer(image, check):
    """**Mixer's Output card, and a speaker plugged in, said** -
    `docs/usbaudio.md` U5.

    The Deskbar and Mixer at boot (`opt/kosmos/boot` is `wm deskbar,mixer`),
    HD Audio and QEMU's USB controller, and nothing typed - the desktop
    takes the serial line's keys. Through QEMU's monitor alone:

      * Mixer shows Built-in, the one device, and the Deskbar is told of
        the list;
      * the speaker plugged in: the Deskbar says so, with the sound playing
        there, and Mixer moves to it - 48 kHz, two devices - by the audio
        server's pulse, not on its tick;
      * pulled out: the Deskbar says so, and that the sound is on Built-in,
        and Mixer is back on Built-in alone.

    Its control, `USBAUDIO_STUCK=1`, boots with `opt/kosmos/audio=machine`:
    the speaker is never the one playing, so the Deskbar says the sound
    stays on Built-in and Mixer never moves - two of the five fail.
    """
    wav = os.path.join(os.path.dirname(image), "usb-audio-mixer.wav")

    if os.path.exists(wav):
        os.remove(wav)

    extra = ("-device", "ich9-intel-hda",
             "-device", "hda-output,audiodev=a0",
             "-audiodev", "none,id=a0",
             "-device", "qemu-xhci,id=usb0",
             "-audiodev", "wav,id=ua0,path=%s,out.frequency=48000,"
                          "out.channels=2,out.format=s16" % wav,
             "-vga", "none", "-device", "ramfb",
             "-fw_cfg", "name=opt/kosmos/boot,string=wm deskbar,,mixer")  # ",," is QEMU's comma

    if os.environ.get("USBAUDIO_STUCK") is not None:
        extra += ("-fw_cfg", "name=opt/kosmos/audio,string=machine")

    machine = PluggedMachine(image, extra)

    def said(mark):
        return [l for l in machine.since(mark).splitlines()
                if l.startswith(("mixer:", "deskbar: told"))]

    try:
        watching = machine.wait_for(0, r"deskbar: told of sound devices", 120)
        alone = machine.wait_for(0, r"mixer: output Built-in, 16 bit, 44100 Hz, 2 channels; "
                                    r"1 devices", 60)
        check(watching and alone and
              machine.wait_for(0, r"xhci: watching for devices plugged in and out", 30),
              "Mixer did not show Built-in alone, or the Deskbar was not told of devices: %r"
              % said(0))

        # The format's tiles as tall as their three lines and 6 above and
        # below: they were 54 pixels, and the third line ran over "Mixed at"
        # (Diego on the M700, 23 November 2026).
        machine.wait_for(0, r"mixer: a tile \d+ tall", 30)
        tile = re.search(r"mixer: a tile (\d+) tall, its lines (\d+)", machine.since(0))
        check(tile is not None and int(tile.group(1)) >= int(tile.group(2)) + 12,
              "Mixer's tiles are not as tall as their lines: %r"
              % (tile.group(0) if tile else said(0)))

        mark = machine.mark()
        machine.monitor.ask("device_add usb-audio,id=spk,bus=usb0.0,audiodev=ua0", quiet=0.3)
        check(machine.wait_for(mark, r"speaker: playing the mix on 1\.1 at 48000 Hz", 30),
              "the speaker plugged in was not streamed")
        check(machine.wait_for(mark, r"deskbar: told that QEMU USB Audio was plugged in; "
                                     r"playing on QEMU USB Audio", 20),
              "plugged in, the Deskbar did not say so with the sound playing there: %r"
              % said(mark))
        check(machine.wait_for(mark, r"mixer: output QEMU USB Audio, 16 bit, 48000 Hz, "
                                     r"2 channels; 2 devices", 20),
              "plugged in, Mixer did not move to the speaker: %r" % said(mark))

        mark = machine.mark()
        machine.monitor.ask("device_del spk", quiet=0.3)
        check(machine.wait_for(mark, r"deskbar: told that QEMU USB Audio was unplugged; "
                                     r"playing on Built-in", 20)
              and machine.wait_for(mark, r"mixer: output Built-in, 16 bit, 44100 Hz, "
                                         r"2 channels; 1 devices", 20),
              "pulled out, the Deskbar did not say where the sound went, or Mixer "
              "did not go back to Built-in: %r" % said(mark))
    finally:
        machine.close()


def usb_list(image, check):
    """**Every USB device, driven or not, said to a program** - `docs/
    machine.md` M1, `usbproto.h`.

    QEMU's xHCI with a keyboard, a boot mouse and a tablet - the last a
    HID device that is not a boot mouse, which nothing in Kosmos reads - and
    `lsusb` asked once the driver has watched for devices: three lines, the
    keyboard and the mouse driven as what they are, the tablet "no driver"
    with its class. The driver knew all of it before and said it only to
    the log. (QEMU's `usb-serial` would be the plainer stranger, but it
    never reaches a port of `qemu-xhci`.)

    And `lsdev` and `lsdev tree` after it (M2): the same three in the
    machine's one list - the keyboard in USB, driven by `xhci`, the tablet
    with no driver - and, by connection, the tablet under the controller
    under the host bridge under the processor.
    """
    extra = ("-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-device", "usb-mouse,bus=usb0.0",
             "-device", "usb-tablet,bus=usb0.0")

    out = boot(image, None, 90.0, typed=("lsusb", "lsdev", "lsdev tree"), extra=extra,
               after="xhci: watching for devices plugged in and out",
               until="lsusb: ")

    if out is None:
        check(False, "the machine would not boot with three USB devices")
        return

    out = out.replace("\r", "")
    rows = [l for l in out.splitlines() if re.match(r"\S+ port \d+ +[0-9a-f]{4}:[0-9a-f]{4}", l)]
    shown = "\n    ".join(rows) or "(lsusb listed nothing)"

    check(len(rows) == 3, "lsusb listed %d devices, not 3:\n    %s" % (len(rows), shown))
    check(any("driven: keyboard" in l for l in rows),
          "the keyboard was not listed as one, driven:\n    " + shown)
    check(any("driven: mouse" in l for l in rows),
          "the mouse was not listed as one, driven:\n    " + shown)
    check(any("Tablet" in l and "no driver" in l and "class 03/00/00" in l for l in rows),
          "the tablet was not listed with no driver and its class:\n    " + shown)
    check(re.search(r"lsusb: 3 devices, 2 driven", out) is not None,
          "lsusb did not count 3 devices, 2 driven: %r" % (re.findall(r"lsusb: .*", out),))

    # The machine's one list: `lsdev`, then `lsdev tree`.
    at = out.find("lsdev\n")
    tree_at = out.find("lsdev tree\n")
    by_kind = out[at:tree_at] if 0 <= at < tree_at else ""
    tree = out[tree_at:] if tree_at >= 0 else ""

    def row(text, name):
        return next((l for l in text.splitlines() if name in l), None)

    keyboard = row(by_kind, "QEMU USB Keyboard")
    tablet = row(by_kind, "QEMU USB Tablet")

    check(keyboard is not None and "driven: xhci" in keyboard,
          "lsdev did not list the keyboard driven by xhci: %r" % keyboard)
    check(tablet is not None and "no driver" in tablet and "class 03/00/00" in tablet,
          "lsdev did not list the tablet with no driver: %r" % tablet)

    groups = [l for l in by_kind.splitlines() if l in ("Processor", "Memory", "USB", "Other")]

    check(groups[:2] == ["Processor", "Memory"] and "USB" in groups,
          "lsdev did not group the machine Processor, Memory ... USB: %r" % groups)

    totals = re.search(r"lsdev: (\d+) devices, (\d+) driven, (\d+) with no driver", by_kind)

    check(totals is not None and int(totals.group(1)) == int(totals.group(2)) + int(totals.group(3))
          and int(totals.group(1)) >= 6,
          "lsdev did not count the machine: %r" % (totals and totals.group(0)))

    # By connection: each line's indent is its depth.
    def depth(name):
        l = row(tree, name)
        return (len(l) - len(l.lstrip(" "))) // 2 if l else None

    controller = next((l for l in tree.splitlines() if "USB controller" in l), None)
    deep = depth("QEMU USB Tablet")

    first = row(tree, "driven: Nebula") or ""

    check(first != "" and not first.startswith(" "),
          "lsdev tree did not start at the processor: %r" % first)
    check(controller is not None and deep is not None
          and deep == (len(controller) - len(controller.lstrip(" "))) // 2 + 1,
          "lsdev tree did not hang the tablet from its controller:\n    %s\n    %s"
          % (controller, row(tree, "QEMU USB Tablet")))


def usb_list_none(image, check):
    """**The device list answers with no controller to list** - `lsusb` on a
    machine with no xHCI says "nothing plugged in" and returns.

    The driver stays on such a machine to answer `/Devices/blocks` and the
    rest, waiting on their endpoints; the list's was not on that wait, so
    a call to it waited for ever - `lsusb` hung, and This Machine's window
    with it, the first time it was opened under QEMU without a USB
    controller (`testing.md` 18.676).
    """
    out = boot(image, None, 60.0, typed=("lsusb", "lsdev"), until="lsdev: ")

    if out is None:
        check(False, "the machine would not boot")
        return

    out = out.replace("\r", "")

    check("lsusb: nothing plugged in" in out,
          "lsusb with no USB controller did not answer \"nothing plugged in\": %r"
          % out[out.find("lsusb"):][:300])
    check(re.search(r"lsdev: \d+ devices", out) is not None,
          "lsdev with no USB controller did not answer: %r" % out[out.find("lsdev"):][:300])


def usb_keyboard(image, check):
    """**A USB keyboard, on a machine whose only keyboard it is** -
    `usb.md` step 9b, `roadmap.md` 5zd-b.

    Diego's ThinkCentre M700 has no PS/2 port. Its Apple keyboard was read
    as *a mouse*: the driver walked past the boot keyboard interface looking
    for something it knew, found the second HID interface - the one for the
    media keys - and settled on that. A machine with a pointer and no keys.

    So this plugs QEMU's `usb-kbd` in and **types a command on it**, through
    QEMU's own monitor rather than down the serial cable, which is the only
    way to put a key into the emulated keyboard rather than into the
    console. Then the command has to run.

    **Two claims, and they are different.** That the keys arrive at all is
    the driver reading an eight-byte boot report and pushing what changed;
    that they arrive as *characters* is `keys.c` turning them into what the
    same key on a cable would mean. A key is both things and both have to
    reach somebody - the event goes to the window manager, the character to
    the shell - and until this the pushed half was only ever the event, so a
    key pressed on a USB keyboard could move a window and could not type its
    own name.
    """
    import socket

    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]

    extra = ("-device", "qemu-xhci,id=usb0",
             "-device", "usb-kbd,bus=usb0.0",
             "-monitor", "tcp:127.0.0.1:%d,server,nowait" % port)

    def typed_on_the_keyboard():
        """`devices`, a key at a time, into the emulated keyboard."""
        try:
            line = socket.create_connection(("127.0.0.1", port), 10)
        except OSError as why:
            print("usb_keyboard: no monitor at %d: %s" % (port, why))
            return

        time.sleep(0.5)

        # **A key held** (Diego, 3 October 2026: "maintaining pressed
        # backspace does not keep deleting letters"): x for 1.2 seconds,
        # which a USB keyboard reports as one press and one release, and
        # Return - the shell says it knows no such program, x after x.
        line.sendall(b"sendkey x 1200\n")
        time.sleep(1.6)
        line.sendall(b"sendkey ret\n")
        time.sleep(0.8)

        # The numeric keypad (Diego's full-size keyboard): x and 1 2 3 off
        # the pad, and the pad's Enter - the shell says it knows no x123.
        for key in ("x", "kp_1", "kp_2", "kp_3", "kp_enter"):
            line.sendall(("sendkey " + key + "\n").encode())
            time.sleep(0.25)

        time.sleep(0.8)

        for key in ("d", "e", "v", "i", "c", "e", "s", "ret"):
            line.sendall(("sendkey " + key + "\n").encode())
            time.sleep(0.25)

        line.close()

    out = boot(image, None, 90.0, extra=extra,
               poke=("Type `help` for what there is", typed_on_the_keyboard),
               until="Devices found on this machine")

    if out is None:
        check(False, "the machine would not boot with a USB keyboard")
        return

    out = out.replace("\r", "")
    said = [l for l in out.splitlines() if "xhci:" in l]
    shown = "\n    ".join(said[-8:]) or "(the driver said nothing)"

    named = re.search(r"xhci: \S+ port \d+: a keyboard, read from endpoint "
                      r"(\d+), up to (\d+) bytes", out)

    check(named is not None,
          "the driver did not name QEMU's USB keyboard as one. A boot "
          "keyboard is HID class 3, subclass 1, protocol 1 with an interrupt "
          "IN endpoint - the same shape as the boot mouse beside it, and it "
          "is found first because a keyboard often declares both:\n    "
          + shown)

    if named is not None:
        check(named.group(2) == "8",
              "the keyboard's report is %s bytes, and a boot keyboard's is "
              "eight with a fixed layout (HID 1.11 B.1)" % named.group(2))

    check("a mouse, read from endpoint" not in out,
          "the keyboard was read as a mouse, which is what the ThinkCentre "
          "M700's was:\n    " + shown)

    check("the keyboard's first key:" in out,
          "no key ever arrived from the keyboard. The driver reads its "
          "report on an interrupt IN endpoint and pushes what changed "
          "against the report before:\n    " + shown)

    held = max((len(run) for run in re.findall(r"x+", out)), default=0)

    check(held >= 10,
          "x held for 1.2 seconds on the USB keyboard came out %d times - a "
          "USB keyboard never repeats a key, so `keys.c` has to: half a "
          "second, then about thirty a second (Diego: \"maintaining pressed "
          "backspace does not keep deleting letters\")" % held)

    check("x123" in out,
          "x, then 1 2 3 and Enter off the numeric keypad, did not arrive as "
          "x123 - the pad's keys had no characters in `keys.c`")

    check("Devices found on this machine" in out,
          "`devices` was typed on the USB keyboard and did not run. The keys "
          "arrive as events; what makes them *characters* is `keys.c`, "
          "through the same tables a key on a cable goes through - and until "
          "22 September a pushed key was only ever an event, so it could "
          "move a window and not type its own name.")


def keys_ps2(image, check):
    """**Keys typed on the PS/2 keyboard, made into text by the console**
    (`docs/keys.md`, K2; `testing.md` 18.1181).

    Since K2 Nebula reports only which key went down or up; the console
    server's Keymap Kit decides what each types and makes a held key repeat,
    the same for every keyboard. So this types through QEMU's monitor - the
    emulated i8042, never the serial cable, which carries text - and needs:

    - Shift, Control, and the key beside the left Shift, which the kernel's
      US table left empty and the layout gives `<` and `>`: `say Kx<>! ~|`
      and Control-C, which the console's line editor echoes as typed and
      ends with `^C` - the shell would take `<`, `>` and `|` as its own;
    - x held for 1.2 seconds repeats, which QEMU's PS/2 keyboard does not
      do itself - the console makes it, half a second then about thirty a
      second.
    `usb_keyboard`, in x86-usb-2, types and holds keys on a USB keyboard
    through the same kit.
    """
    import socket

    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]

    extra = ("-monitor", "tcp:127.0.0.1:%d,server,nowait" % port)

    keys = ["s", "a", "y", "spc", "shift-k", "x", "less", "shift-less",
            "shift-1", "spc", "shift-grave_accent", "shift-backslash", "ctrl-c"]

    def typed():
        try:
            line = socket.create_connection(("127.0.0.1", port), 10)
        except OSError as why:
            print("keys_ps2: no monitor at %d: %s" % (port, why))
            return

        time.sleep(0.5)

        for key in keys:
            line.sendall(("sendkey " + key + "\n").encode())
            time.sleep(0.2)

        time.sleep(0.8)

        for key in ("s", "a", "y", "spc"):
            line.sendall(("sendkey " + key + "\n").encode())
            time.sleep(0.2)

        line.sendall(b"sendkey x 1200\n")
        time.sleep(1.6)
        line.sendall(b"sendkey ret\n")
        time.sleep(0.8)

        for key in ("d", "e", "v", "i", "c", "e", "s", "ret"):
            line.sendall(("sendkey " + key + "\n").encode())
            time.sleep(0.2)

        line.close()

    out = boot(image, None, 90.0, extra=extra,
               # After the network driver's report, which lands five seconds
               # in and would otherwise split the echoed line in two.
               poke=("in its first five seconds", typed),
               until="Devices found on this machine")

    if out is None:
        check(False, "the machine would not boot for the PS/2 keys")
        return

    lines = [l.strip() for l in out.replace("\r", "").splitlines()]

    check(any(l.endswith("say Kx<>! ~|^C") for l in lines),
          "`say Kx<>! ~|` and Control-C typed on the PS/2 keyboard were not "
          "echoed as that line ending in ^C. "
          "Shift is the console's Keymap Kit's now, and the key beside the "
          "left Shift (LSGT, evdev 86) is < and > in the US layout - the "
          "kernel's table had nothing there:\n    "
          + "\n    ".join(l for l in lines if "say" in l or "Kx" in l)[-600:])

    held = max((len(run) for l in lines if not l.startswith("kosmos>")
                for run in re.findall(r"x+", l)), default=0)

    check(held >= 10,
          "x held for 1.2 seconds on the PS/2 keyboard printed %d x's. QEMU's "
          "keyboard does not repeat; the console does, from the kit's clock, "
          "half a second and then every 33 ms" % held)

    check("Devices found on this machine" in out,
          "`devices` typed on the PS/2 keyboard did not run")


def keys_latam(image, check):
    """**Latin American typed on the PS/2 keyboard, and every character**
    (`docs/keys.md` K3).

    `keyboard latam` at the prompt hands the console the layout
    (`keyboard.lua`, `CON_OP_LAYOUT`), and the keys a Latin American
    keyboard has for "¿Qué año? ¡Pingüino! <a@b.com> {x}" - the dead acute
    right of P, ñ right of L, ¿ and ¡ left of Backspace, AltGr Q for @ -
    have to come back as that line, through the shell's line editor, which
    steps a character at a time. Then the dead key's two other rules: ´
    Space is ´, ´ x is ´x. Then `keyboard us` and the same keys, but AltGr
    Q, give the US text. Control-C ends each line, which the editor echoes
    as `^C`: the shell would take `<` and `>` as its own.
    """
    import socket

    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]

    extra = ("-monitor", "tcp:127.0.0.1:%d,server,nowait" % port)

    def word(text):
        return [("spc" if ch == " " else ch) for ch in text]

    line_keys = ["equal", "shift-q", "u", "bracket_left", "e", "spc",
                 "a", "semicolon", "o", "shift-minus", "spc",
                 "shift-equal", "shift-p", "i", "n", "g", "shift-bracket_left", "u",
                 "i", "n", "o", "shift-1", "spc",
                 "less", "a", "alt_r-q", "b", "dot", "c", "o", "m", "shift-less", "spc",
                 "apostrophe", "x", "backslash"]
    dead_keys = ["spc", "bracket_left", "spc", "bracket_left", "x"]
    us_keys = [k for k in line_keys if k != "alt_r-q"]

    script = (word("keyboard latam") + ["ret", 1.5] + line_keys + dead_keys
              + ["ctrl-c", 0.6] + word("keyboard us") + ["ret", 1.5] + us_keys
              + ["ctrl-c", 0.6] + word("devices") + ["ret"])

    def typed():
        try:
            line = socket.create_connection(("127.0.0.1", port), 10)
        except OSError as why:
            print("keys_latam: no monitor at %d: %s" % (port, why))
            return

        time.sleep(0.5)

        for key in script:
            if isinstance(key, float):
                time.sleep(key)
                continue

            line.sendall(("sendkey " + key + "\n").encode())
            time.sleep(0.15)

        line.close()

    out = boot(image, None, 120.0, extra=extra,
               poke=("in its first five seconds", typed),
               until="Devices found on this machine")

    if out is None:
        check(False, "the machine would not boot for the Latin American keys")
        return

    lines = [l.strip() for l in out.replace("\r", "").splitlines()]
    shown = "\n    ".join(l for l in lines if "keyboard" in l or "^C" in l)[-900:]

    check(any("keyboard: Spanish (Latin American)" in l for l in lines),
          "`keyboard latam` did not say it took Spanish (Latin American):\n    " + shown)

    check(any(l.endswith("¿Qué año? ¡Pingüino! <a@b.com> {x} ´´x^C") for l in lines),
          "the Latin American keys for \"¿Qué año? ¡Pingüino! <a@b.com> {x}\", "
          "then ´ Space and ´ x, did not come back as that line and ´´x:\n    " + shown)

    check(any(l.endswith("=Qu[e a;o_ +Ping{uino! <ab.com> 'x\\^C") for l in lines),
          "after `keyboard us` the same keys did not give the US text "
          "\"=Qu[e a;o_ +Ping{uino! <ab.com> 'x\\\":\n    " + shown)

    check("Devices found on this machine" in out,
          "`devices` typed after going back to US did not run")


def usb_stack(image, check):
    """**The machine on the network through a USB Ethernet adapter** -
    `usb.md` 7d, `roadmap.md` 5m-d.

    No virtio card at all, so the kernel has no network of its own: the
    stack finds the adapter through the USB driver, takes its MAC and its
    MTU, and moves every frame through a ring the two of them share
    (`ethring.h`). Then `ping 10.0.2.2`, which is QEMU's gateway, and four
    replies.

    **The round trip is the check that matters most**, and not because it is
    fast. The stack drained its card *after* blocking on its next message,
    so a reply that arrived while it was busy - which is exactly where the
    answer to something it just sent lands - waited out the deadline: 103 ms
    over the kernel's own virtio card, 104 over this, on a link whose real
    round trip is under a millisecond. Anything under 50 here says the stack
    is answering the network rather than its own clock.

    **Nothing is configured.** init gives the stack 10.0.2.15 and a gateway
    at 10.0.2.2 whether or not the kernel found a card, which it did not
    until this work: `may_pass_net` gated it, so a machine whose network
    arrived on USB came up with frames moving and no address at all.
    """
    mac = "52:54:00:4b:4d:53"
    extra = ("-device", "qemu-xhci,id=usb0",
             "-netdev", "user,id=usbnet",
             "-device", "usb-net,bus=usb0.0,netdev=usbnet,mac=" + mac)

    out = boot(image, None, 120.0, extra=extra, typed=(
        'for _, a in ipairs(fs.net_adapters("/Network")) do print("adapter " .. a.kind, a.in_use) end',
        "ping 10.0.2.2"))

    if out is None:
        check(False, "the machine would not boot with a USB Ethernet adapter "
                     "and no card")
        return

    check(re.search(r"^adapter usb\s+true", out, re.M),
          "the network stack does not say that its adapter is in a USB socket")

    out = out.replace("\r", "")
    said = [l for l in out.splitlines() if "xhci:" in l or "ping" in l]
    shown = "\n    ".join(said[-14:]) or "(nothing was said)"

    check("the network stack has it; frames go through a ring of" in out,
          "the stack never attached to the adapter. It asks the USB driver "
          "for one when the kernel has no card of its own, and the driver "
          "answers with the MAC, the MTU and the ring it was handed:\n    "
          + shown)

    check("this machine has no address yet" not in out,
          "the stack came up with no address. init gives it one whether or "
          "not the kernel found a card - an address is the stack's, not a "
          "card's - and a machine whose network arrives on USB has no card "
          "here:\n    " + shown)

    times = [float(m) for m in
             re.findall(r"64 bytes from 10\.0\.2\.2: seq=\d+ ttl=\d+ "
                        r"time=([0-9.]+) ms", out)]

    check(len(times) == 4,
          "%d of four pings came back from 10.0.2.2 through the adapter. A "
          "frame goes out on the bulk OUT endpoint and comes back on the "
          "bulk IN, through the ring the stack and the driver share:\n    %s"
          % (len(times), shown))

    if times:
        check(max(times) < 50.0,
              "the slowest round trip was %.1f ms, on a link whose real one "
              "is under a millisecond. That is the stack's own receive "
              "deadline, not the network: it drained the wire after blocking "
              "on its next message rather than before, so a reply that "
              "arrived while it was busy waited out the deadline. See "
              "`drain` in `net.c`." % max(times))


def usb_ethernet(image, check):
    """A USB Ethernet adapter, named, configured, and moving frames.

    `usb.md` steps 7a, 7b and 7c.

    QEMU's `usb-net` is a CDC Ethernet device with two configurations,
    RNDIS first and CDC-ECM second. That is the shape of Diego's RTL8153,
    whose first configuration is Realtek's own interface and whose second
    is ECM (`roadmap.md` 5m) - so a driver that reads only a device's first
    configuration says nothing here, as it said nothing about the adapter
    on the ThinkPad on 21 September.

    **The MAC address is this machine's choice**, handed to QEMU, and has to
    come back out of the string descriptor that the adapter's Ethernet
    Networking descriptor names: the walk of every configuration, the ECM
    function's two interfaces, and a string read in the adapter's own
    language, end to end. The endpoints are the ones QEMU 11.1.1's `usb-net`
    offered when this was written, as the driver read them; the setting is 1
    because setting 0 of an ECM Data interface has none (ECM 1.2 3.3).

    **And then it is driven** (7b): the three endpoints handed to the
    controller, the configuration chosen, the Data interface taken off that
    empty setting 0, and the packet filter *accepted* - which is a request
    QEMU's adapter answers, so a driver that asked for the wrong thing is
    told so here rather than on the ThinkPad.

    **The setting in that line is the device's own answer.** Everything else
    in the sequence fails loudly when it fails; an interface left on setting
    0 behaves exactly like one that was set until a frame is expected, which
    is 7c. So the driver asks GET_INTERFACE and prints what comes back, and a
    driver that never sent SET_INTERFACE prints a 0 here.

    **And then frames move** (7c). `opt/kosmos/ethprobe` asks the driver for
    two ARP requests, and QEMU's user networking answers both from its
    gateway at 10.0.2.2, whose MAC is 52:55: and the address's four bytes.

    **Two requests, because the second one is the zero-length packet's
    test.** The first is 60 bytes, Ethernet's shortest, which no endpoint's
    packet size divides; the second is padded to a multiple of the bulk OUT
    endpoint's packet - 64 here - which is exactly the length ECM 1.2 3.3.1
    wants a zero-length packet after, since otherwise the adapter is still
    waiting for the rest of a frame that has already ended. Without that rule
    one answer comes back instead of two, which is a test rather than a
    specification quoted in a comment.

    **The link arrives with the traffic.** QEMU's adapter sent no
    notification at all through forty seconds of an idle link; with frames
    moving, NETWORK_CONNECTION comes. That is an observation and not a
    mechanism - what it means for the driver is only that the read is
    outstanding and nothing waits on it.

    **The comma in the option is doubled** on the command line: QEMU's own
    option parser takes a single one as the end of the value.
    """
    mac = "52:54:00:4b:4d:53"
    extra = ("-device", "qemu-xhci,id=usb0",
             "-netdev", "user,id=usbnet",
             "-device", "usb-net,bus=usb0.0,netdev=usbnet,mac=" + mac,
             "-fw_cfg",
             "name=opt/kosmos/ethprobe,string=10.0.2.15,,10.0.2.2")

    out = boot(image, None, 90.0, extra=extra, until="plugged in, ")

    if out is None:
        check(False, "the machine would not boot with a USB Ethernet adapter")
        return

    said = [l[l.index("xhci:"):].strip()
            for l in out.replace("\r", "").splitlines() if "xhci:" in l]
    shown = "\n    ".join(said) or "(the driver said nothing)"

    named = re.search(r"xhci: \S+ port \d+: USB Ethernet, CDC-ECM, in "
                      r"configuration (\d+): MAC ([0-9a-f:]{17}), frames up "
                      r"to (\d+) bytes", out)

    check(named is not None,
          "the driver did not name QEMU's USB Ethernet adapter as CDC-ECM:"
          "\n    " + shown)

    if named is not None:
        check(named.group(2) == mac,
              "the adapter's MAC came back as %s, not the %s QEMU was given"
              % (named.group(2), mac))
        check(named.group(1) == "1",
              "the adapter's ECM function was in configuration %s, not 1, "
              "which is QEMU's CDC one" % named.group(1))
        check(named.group(3) == "1514",
              "the adapter's largest frame was %s bytes, not 1514"
              % named.group(3))

    where = re.search(r"its frames on interface (\d+) setting (\d+), bulk "
                      r"IN (\d+) and OUT (\d+) of (\d+) bytes; its link on "
                      r"interrupt IN (\d+)", out)

    check(where is not None
          and where.groups() == ("1", "1", "2", "2", "64", "1"),
          "the adapter's frames were not on interface 1 setting 1, bulk 2 "
          "each way of 64 bytes, with its link on interrupt IN 1:\n    "
          + shown)

    #
    # And driven: 7b. The setting is named in the line because picking the
    # wrong one is the mistake ECM is known for, and the filter is named
    # because the adapter answered the request rather than stalling it.
    #
    driven = re.search(r"xhci: \S+ port \d+: configured, on setting (\d+) as it "
                       r"says itself, taking frames addressed to it, broadcast "
                       r"and multicast; listening for its link", out)

    check(driven is not None,
          "the adapter was named and not configured. 7b chooses the "
          "configuration, takes the Data interface off setting 0 - which has "
          "no endpoints, so no frame would ever arrive - and asks for the "
          "frames this machine wants:\n    " + shown)

    if driven is not None:
        check(driven.group(1) == "1",
              "the adapter says it is on setting %s. Setting 0 of an ECM Data "
              "interface has no endpoints at all (ECM 1.2 3.3), and leaving "
              "it there is why a correct-looking driver never receives a "
              "frame - which is why the number in that line is the device's "
              "own answer to GET_INTERFACE rather than what it was told."
              % driven.group(1))

    check("is not driven" not in out and "no frame would ever arrive" not in out,
          "a request the adapter is configured with was refused:\n    "
          + shown)

    #
    # And frames: 7c. Both requests out, and both answered by the gateway.
    #
    asked = re.search(r"xhci: \S+ port \d+: asking who has 10\.0\.2\.2, twice - "
                      r"(\d+) bytes and (\d+) -", out)

    check(asked is not None and asked.groups() == ("60", "64"),
          "the driver did not send two ARP requests of 60 and 64 bytes when "
          "opt/kosmos/ethprobe asked for them:\n    " + shown)

    replies = len(re.findall(r"xhci: \S+ port \d+: a frame of \d+ bytes from "
                             r"52:55:0a:00:02:02, type 0806 \(ARP\)", out))

    check(replies >= 1,
          "no ARP reply came back from QEMU's gateway at 10.0.2.2, whose MAC "
          "is 52:55: and the address's four bytes. A frame goes out on the "
          "bulk OUT endpoint and comes back on the bulk IN; if the Data "
          "interface is on setting 0 there are no endpoints to move it "
          "on:\n    " + shown)

    check(replies >= 2,
          "only %d ARP reply came back and two requests went out. The second "
          "is 64 bytes, an exact multiple of the endpoint's packet, and ECM "
          "1.2 3.3.1 wants a zero-length packet after one of those - without "
          "it the adapter is still waiting for the rest of a frame that has "
          "already ended, and never sends it:\n    %s" % (replies, shown))

    check("its link is up" in out,
          "the adapter never said its link was up. QEMU's `usb-net` sends no "
          "notification at all while nothing moves, and sends "
          "NETWORK_CONNECTION once frames do - so this is downstream of the "
          "probe above rather than a claim of its own:\n    " + shown)


def usb_replug(image, check):
    """A USB Ethernet adapter pulled out and plugged in again carries frames.

    A mouse is plugged in between, so the adapter comes back in another of
    the controller's slots. The stack has to let go of the adapter that left
    and attach to the one that arrived.
    """
    adapter = "usb-net,id=net0,bus=usb0.0,netdev=usbnet,mac=52:54:00:4b:4d:53"
    extra = ("-device", "qemu-xhci,id=usb0", "-netdev", "user,id=usbnet",
             "-device", adapter)
    machine = PluggedMachine(image, extra)
    held = r"the network stack has it; frames go through a ring of"

    def answered():
        _, out = machine.typed("ping 10.0.2.2", r"packets? (?:sent|transmitted)|lost|kosmos> $", 30)
        return re.search(r"time[= ]", out) is not None or " ms" in out, out[-300:]

    try:
        if not machine.wait_for(0, held, 90) or \
           not machine.wait_for(0, r"xhci: watching for devices plugged in and out", 60):
            check(False, "the stack never attached to the adapter")
            return

        ok, said = answered()
        check(ok, "the router did not answer before anything was unplugged: %r" % said)

        mark = machine.mark()
        machine.monitor.ask("device_del net0", quiet=0.3)
        check(machine.wait_for(mark, r"unplugged, ", 20), "the adapter's unplugging was not said")
        machine.monitor.ask("device_add usb-mouse,id=between,bus=usb0.0", quiet=0.3)
        check(machine.wait_for(mark, r"QEMU USB Mouse", 20), "the mouse plugged in was not named")

        mark = machine.mark()
        machine.monitor.ask("device_add " + adapter, quiet=0.3)
        check(machine.wait_for(mark, held, 20),
              "the stack did not attach to the adapter plugged in again: %r"
              % machine.since(mark)[-600:])

        ok, said = answered()
        check(ok, "the router did not answer over the adapter plugged in again: %r" % said)
    finally:
        machine.close()


def usb_slow_stick(image, check):
    """A stick that takes seconds over a write holds up nothing else.

    `/Home` is on a stick QEMU slows to 500 KB a second once the machine is
    up. A program writes megabytes to it while the router is asked for over a
    USB Ethernet adapter on the same driver.
    """
    stick = scratch.path("x86-slow-stick.img")
    stick_with_home(stick, 48)
    extra = ("-device", "qemu-xhci,id=usb0", "-device", "qemu-xhci,id=usb1",
             "-drive", "file=%s,format=raw,if=none,id=stick" % stick,
             "-device", "usb-storage,bus=usb1.0,drive=stick",
             "-fw_cfg", "name=opt/kosmos/home,string=usb",
             "-netdev", "user,id=usbnet",
             "-device", "usb-net,bus=usb0.0,netdev=usbnet,mac=52:54:00:4b:4d:53")
    machine = PluggedMachine(image, extra)

    try:
        if not machine.wait_for(0, r"the network stack has it; frames go through a ring of", 90) or \
           not machine.wait_for(0, r"kosmos> ", 60):
            check(False, "the machine did not start with its stick and its adapter")
            return

        machine.typed('fs.write("/Temporary/slow.lua", [[local part = ("k"):rep(1048576) '
                      'for i = 1, 8 do fs.write("/Home/slow" .. i, part) print("slow: wrote", i) end '
                      'print("slow: done")]])', "", 20)
        machine.typed('fs.write("/Temporary/begin.lua", [[print("slow: begun", '
                      'run("/Temporary/slow.lua", nil, true))]])', "", 20)
        machine.monitor.ask("block_set_io_throttle stick 0 0 500000 0 0 0", quiet=0.3)
        mark = machine.mark()
        machine.typed("/Temporary/begin.lua", r"slow: begun\s+true", 20)
        _, out = machine.typed("ping 10.0.2.2", r"seq=3 ttl=\d+ time=[0-9.]+ ms|seq=3: ", 40)
        times = [float(m) for m in re.findall(r"seq=\d+ ttl=\d+ time=([0-9.]+) ms", out)]
        heard = machine.since(mark)
        writing = re.search(r"slow: begun\s+true", heard) and "slow: done" not in heard

        print("  slow stick: replies in %s ms while it was written" % times)
        check(writing, "nothing was being written while the router was asked for: %r" % heard[-400:])
        check(len(times) == 4 and max(times) < 100.0,
              "the router answered in %s ms while the stick was being written: "
              "the driver waited for the stick" % times)
    finally:
        machine.close()


def ethernet(image, check):
    """An Intel Ethernet card, driven by `user/servers/e1000.c`, on its line.

    The M700's own card is an I219 at 00:1f.6 and QEMU has no model of it.
    What QEMU has that is closest is the **82574L** (`e1000e`): the same
    register family and the same legacy descriptors, and - the part that
    matters - an MSI capability, which is how every Intel card made this
    century is actually wired. The 82540EM has none and falls back to an
    INTx line, whose I/O APIC input this system can only guess at, so
    testing on it tested the guess rather than the driver.

    That guess is what broke Diego's M700: it was changed to q35's measured
    value, which is right for q35 and wrong for a PCH. Under MSI there is no
    guess to get wrong.

    **The round trip is the check, not the answer.** Every bug this found
    answered the ping: the driver waits on its interrupt *or* on a deadline
    of 25 ticks, so a line that never arrives is a system that still works
    and is 150 times slower. A test that asked whether the ping came back
    passed at 103 ms, twice, while two separate faults sat in the interrupt
    path - the wrong I/O APIC input for a PCI link, and a mask that wrote
    the trigger mode away. So the bar here is the time.

    A tick is 4 ms at 250 Hz and the driver's deadline is a hundred of them.
    Twenty-five milliseconds is far below anything the deadline can produce
    and far above the 0.7 ms the line gives, so it separates the two without
    being a number to tune.
    """
    # The xHCI is here for its MSI, not for USB: it is the machine's other
    # interrupting device, and the numbers the two report have to come from
    # different spaces. See the check on them below.
    extra = ("-netdev", "user,id=n0", "-device", "e1000e,netdev=n0",
             "-device", "qemu-xhci,id=usb0")
    out = boot(image, None, 120.0, extra=extra,
               typed=("ping 10.0.2.2", "ping 10.0.2.2", "kill e1000",
                      "ping 10.0.2.2", "ping 10.0.2.2", "kill net",
                      "ping 10.0.2.2", "ping 10.0.2.2", "ping 10.0.2.2"))

    if out is None:
        check(False, "the machine would not boot with an Intel Ethernet card")
        return

    # **The driver killed, and the network still there** (`docs/restart.md`,
    # step 4): init starts it again on the same endpoint, it resets the card,
    # the stack finds it gone at its next SEND or look and attaches again -
    # and the address, the stack's, never changed.
    after = out[out.find("kill e1000"):] if "kill e1000" in out else ""
    stack = after[after.find("kill net"):] if "kill net" in after else ""
    after = after[:len(after) - len(stack)]

    check("init: the Intel Ethernet driver started again" in after,
          "init did not start the Intel Ethernet driver again after `kill "
          "e1000`:\n    " + after[:600].replace("\n", "\n    "))
    check("net: the card's driver is gone; attaching to it again" in after
          and "net: the card's driver answers again; frames go through it" in after,
          "the stack did not find the driver gone and attach to it again:\n    "
          + "\n    ".join(l for l in after.splitlines() if l.startswith(("net:", "e1000:"))))
    check(len(re.findall(r"ttl=255 time=", after)) >= 3,
          "%d pings came back after the driver was started again, of the 8 "
          "sent: the frames do not go through the new one"
          % len(re.findall(r"ttl=255 time=", after)))

    # **The stack killed, and the network still there** (`docs/restart.md`,
    # step 4): init starts it again on the same endpoint with the page it
    # keeps; the driver lets the new stack take the ring the dead one held,
    # and DHCP gives the address again.
    told = "\n    ".join(l for l in stack.splitlines()
                         if l.startswith(("net:", "e1000:", "init:")))

    check("init: the network stack started again" in stack
          and "net: started again (stack 2)" in stack,
          "init did not start the network stack again after `kill net`:\n    "
          + told)
    check("e1000: the stack that had it has ended; the new one takes it" in stack,
          "the driver did not give the dead stack's ring to the new one:\n    "
          + told)
    check(len(re.findall(r"ttl=255 time=", stack)) >= 2,
          "%d pings came back after the stack was started again, of the 12 "
          "sent: the new stack has no address, or no card"
          % len(re.findall(r"ttl=255 time=", stack)))

    shown = "\n    ".join(l.strip() for l in out.splitlines()
                          if l.strip().startswith("e1000:"))

    found = re.search(r"e1000: 8086:([0-9a-f]{4}) at (\S+), MAC "
                      r"([0-9a-f:]{17}), (\d+) receive descriptors, \d+ to send, "
                      r"interrupt (\d+)", out)

    check(found is not None,
          "the driver did not find and name QEMU's 82540EM:\n    " + shown)

    if found is not None:
        check(found.group(1) == "10d3",
              "the card came back as 8086:%s, not the 10d3 of QEMU's 82574L"
              % found.group(1))

        check(int(found.group(4)) == 256,
              "the card has %s descriptors to receive into, not 256" % found.group(4))

        # An MSI, not a line. A card with the capability that ends up on a
        # line is a card whose driver polls, and on real silicon it is the
        # normal case for it to have one.
        check(int(found.group(5)) >= 20,
              "the card's interrupt is %s, which is a PCI link and not an "
              "MSI. An 82574L has an MSI capability, so landing on a line "
              "means `pci_enable` could not give it a number - which is how "
              "the M700 lost its USB controller's interrupt on 23 September"
              % found.group(5))

    #
    # A line and an MSI on one machine, and the two numbers disjoint.
    #
    # `pci.c` used to mint MSI numbers from 20, with a comment saying the
    # PCI links were inputs 16 to 19. On q35 the links are 20 to 23, so the
    # numbers it handed out were also real inputs - and `apic_unmask` read
    # anything from 20 up as an MSI and left those inputs masked for ever.
    # An MSI number is now whatever is above the last input this I/O APIC
    # has, asked of `apic.c` rather than agreed with it, and this is the
    # check that the two ends still agree.
    #
    msi = re.search(r"xhci: \S+ .*?interrupt (\d+)", out)

    check(msi is not None,
          "the xHCI never said which interrupt it took, so the number an "
          "MSI gets could not be compared with the number a line gets")

    if msi is not None:
        check(int(msi.group(1)) >= 20,
              "the xHCI's interrupt is %s, a PCI link rather than an MSI. "
              "This is the M700's fault exactly: `pci.c` asked for a number "
              "before `pc_irq_on_apic()` had initialised the controller, so "
              "the first device probed was refused one and fell back to a "
              "line nothing routed - and on that machine the first device "
              "was the xHCI holding the mouse, the keyboard and /Home"
              % msi.group(1))

    check("answered a No-Op command on its event ring, by interrupt" in out,
          "the xHCI did not answer its No-Op by interrupt. It says `found by "
          "looking: no interrupt within a second` instead when its MSI never "
          "arrives, and then every transfer on that controller waits for a "
          "poll - which is what three minutes to a desktop looks like")

    #
    # And the line that would have said so on the machine itself.
    #
    check("a device with an MSI capability is on a legacy line" not in out,
          "`pci_enable` reported a device that has an MSI capability sitting "
          "on a legacy line. That is always a driver that polls, and the "
          "line it lands on is a convention this system guesses at")

    check("e1000: its link is up at 1000 Mb/s, full duplex" in out,
          "the card never reported its link up. The driver reads STATUS and "
          "decodes it in `e1000_decode_link`:\n    " + shown)

    check("e1000: the network stack has it" in out,
          "the stack never attached to the card. `net.c` asks each driver in "
          "turn and takes the first that answers with a ring:\n    " + shown)

    times = [float(t) for t in re.findall(r"ttl=255 time=([\d.]+) ms", out)]

    check(len(times) >= 6,
          "%d of 16 pings came back across four runs. The first of a run is "
          "lost to ARP - the stack has no queue for a packet whose address "
          "is not resolved yet - so six is every one that can answer:\n    %s"
          % (len(times), shown))

    if times:
        check(min(times) < 25.0,
              "the quickest round trip was %.1f ms. The driver's own "
              "deadline is 25 ticks, 100 ms, so anything near that is a "
              "card whose interrupt never arrives and a driver that is "
              "polling. On the line it is under one millisecond."
              % min(times))


def ethernet_unsent(image, check):
    """A card that keeps every frame cannot stop the network stack.

    `testing.md` 18.345. On 2 October the M700 sat with its Deskbar blank for
    23 seconds, its menu deaf and a processor at a hundred per cent, and the
    cause was its I219 confirming no frame it was given. The driver waited
    for each confirmation - a thousand sleeps of a tick - and the stack asks
    the driver to send in a call, so the stack waited with it, and every
    program asking the stack anything waited behind that. DHCP made it
    constant: a question every few seconds, each one a frame.

    **QEMU's 82574L does the same with its transmitter off** - it takes the
    descriptors and confirms nothing - so `opt/kosmos/e1000fault` leaves
    TCTL.EN clear, and the stack asks DHCP for an address it will never get.

    **The time of an answer is the check**: three questions to the stack, a
    little apart, and the slowest in milliseconds. A driver that waits holds
    the stack four seconds a frame and a question behind a retry waits that
    long; one that does not wait answers in the time a message takes. And
    the driver has to say what it saw, once, with the transmitter's
    registers - which is what the M700's log needs to say why it will not
    send.
    """
    extra = ("-netdev", "user,id=n0", "-device", "e1000e,netdev=n0",
             "-fw_cfg", "name=opt/kosmos/e1000fault,string=transmitter")

    # Split so the echo of the typed line cannot be read as its answer.
    probe = ('local hz = fs.read("/Devices/cpu").counter_hz local worst = 0 '
             'for i = 1, 3 do local t = sys.ticks() fs.net_info("/Network") '
             'worst = math.max(worst, sys.ticks() - t) sys.sleep(100) end '
             'print("NET" .. "INFO worst", worst * 1000 // hz, "ms")')

    out = boot(image, None, 120.0, extra=extra, typed=(probe,),
               until="e1000: the card has kept a frame")

    if out is None:
        check(False, "the machine would not boot with a card whose "
                     "transmitter is off")
        return

    shown = "\n    ".join(l.strip() for l in out.splitlines()
                          if l.strip().startswith(("e1000:", "net:")))

    check("e1000: its transmitter left off, as opt/kosmos/e1000fault asks"
          in out,
          "the driver did not take `opt/kosmos/e1000fault`, so this machine "
          "was not the one the check is about:\n    " + shown)

    held = re.search(r"e1000: the card has kept a frame a second without "
                     r"sending it, (\d+) waiting\s+e1000: its transmitter: "
                     r"TCTL ([0-9a-f]{8}) TDH (\d+) TDT (\d+) TXDCTL "
                     r"[0-9a-f]{8} CTRL [0-9a-f]{8} CTRL_EXT [0-9a-f]{8} "
                     r"STATUS ([0-9a-f]{8})", out)

    check(held is not None,
          "the driver never said the card was keeping its frames. "
          "`tx_watch` says so once a frame has waited a second, with the "
          "transmitter's registers, and that line is what the M700's log "
          "needs:\n    " + shown)

    if held is not None:
        # The registers are the card's own, read when it was said: the
        # transmitter really is off, and the card has not read past where
        # this end has written.
        check(int(held.group(2), 16) & 0x2 == 0,
              "TCTL was said as %s, with its enable bit set, on a card whose "
              "transmitter was left off - so the line did not read the card"
              % held.group(2))

    worst = re.search(r"NETINFO worst\s+(\d+)\s+ms", out)

    check(worst is not None,
          "the three questions to the network stack never came back:\n    "
          + out[-600:])

    if worst is not None:
        check(int(worst.group(1)) < 500,
              "the slowest of three questions to the network stack took %s ms "
              "while the card kept its frames. A driver that waits for the "
              "card holds the stack four seconds a frame; one that collects "
              "the card's confirmations afterwards answers at once"
              % worst.group(1))


def ethernet_pch(image, check):
    """The I219's way, run on the one Intel card QEMU has.

    `testing.md` 18.346. The M700's I219 took a frame and never read its
    descriptor (TDH 0 against TDT 1), and Linux's `e1000e` brings one up
    differently from an 82574L: no register touched for 20 ms after a reset
    ("it hangs the hardware"), the bus requests stopped first, the units
    quiet, the firmware's flag taken, and transmit bits set before the
    transmitter is enabled. The driver does that for the I219s `e1000e`
    calls SPT, its MAC reset first (18.353: without it the M700's card kept
    working from the firmware's ring); `pch` takes the card as the firmware
    left it and resets only if a frame to itself does not go out.

    QEMU has no I219, so `opt/kosmos/e1000path` puts its 82574L through the
    same way, three times: as the firmware left it (`pch`), straight to the
    reset (`pch-reset`), and with the transmitter held off, where both tries
    must fail and say so - the control on the self-test, which would
    otherwise be free to claim success. Each must still ping, or say why it
    cannot. What QEMU cannot say is whether the I219 needed any of it; the
    M700's log says that.

    The first is also left by its "firmware" not snooping (18.353):
    `opt/kosmos/e1000fault=nosnoop` sets GCR's six no-snoop bits and allows
    reordered writes before the driver looks, and the I219's way has to say
    so and put both back, as `e1000_init_hw_ich8lan` does. QEMU's memory is
    coherent whatever the bits say, so it pings either way; the machine is
    where the bits matter.
    """
    def run(path, fault=None):
        extra = ["-netdev", "user,id=n0", "-device", "e1000e,netdev=n0",
                 "-fw_cfg", "name=opt/kosmos/e1000path,string=" + path]

        if fault:
            extra += ["-fw_cfg", "name=opt/kosmos/e1000fault,string=" + fault]

        return boot(image, None, 120.0, extra=tuple(extra),
                    typed=("ping 10.0.2.2",))

    def shown(out):
        return "\n    ".join(l.strip() for l in out.splitlines()
                             if l.strip().startswith("e1000:"))

    out = run("pch", fault="nosnoop")

    if out is None:
        check(False, "the machine would not boot with its card on the I219's way")
    else:
        check("e1000: an I219, first as the firmware left it, without a "
              "reset, as opt/kosmos/e1000path asks" in out
              and "e1000: as the firmware left it: CTRL " in out,
              "the card did not go the I219's way, or did not say what the "
              "firmware left:\n    " + shown(out))
        # What the card is on the bus, from `SYS_DEV_CONFIG` (18.347): read
        # through the kernel, since a driver cannot reach configuration
        # space itself, and bus mastering on, which `pci_enable` sets.
        check(re.search(r"e1000: on PCI: command [0-9a-f]{4}, bus mastering "
                        r"on; status [0-9a-f]{4}; descriptor rings [0-9a-f]{4}",
                        out) is not None,
              "the driver did not say what the card is on PCI - command, "
              "status and the descriptor-ring status - through SYS_DEV_CONFIG:"
              "\n    " + shown(out))
        # Snooping put back (18.353): the firmware's state said - every
        # no-snoop bit, as the fault left it - then none, and reordering off;
        # and what PCI Express allows, from the capability list.
        check("e1000: its transfers set not to snoop, as opt/kosmos/e1000fault "
              "asks" in out
              and re.search(r"e1000: its memory transfers as the firmware left "
                            r"them: GCR [0-9a-f]{8}, no-snoop bits 3f of 3f; "
                            r"CTRL_EXT [0-9a-f]{8}, relaxed ordering on", out)
              is not None
              and re.search(r"e1000: its memory transfers now: GCR [0-9a-f]{8}, "
                            r"no-snoop bits 00 of 3f; CTRL_EXT [0-9a-f]{8}, "
                            r"relaxed ordering off", out) is not None,
              "left not snooping, the card was not put back to snooping with "
              "its writes in order - or the driver did not say so:\n    "
              + shown(out))
        check(re.search(r"e1000: on PCI Express: device control [0-9a-f]{4}, "
                        r"no-snoop (not )?allowed, relaxed ordering (not )?"
                        r"allowed", out) is not None,
              "the driver did not say what PCI Express allows the card - its "
              "capability's device control:\n    " + shown(out))
        check(re.search(r"e1000: a frame to itself went out in \d+ us - it "
                        r"sends", out) is not None
              and "its MAC reset" not in out,
              "taken without a reset, the card did not send its frame to "
              "itself - or was reset anyway:\n    " + shown(out))
        check(len(re.findall(r"ttl=255 time=", out)) >= 3,
              "taken without a reset, the card answered %d of 4 pings"
              % len(re.findall(r"ttl=255 time=", out)))

    out = run("pch-reset")

    if out is None:
        check(False, "the machine would not boot with its card reset the I219's way")
    else:
        check(re.search(r"e1000: its MAC reset as e1000e does it: bus requests "
                        r"stopped in \d+ us, the flag taken", out) is not None,
              "the MAC reset did not say its bus requests stopped and the "
              "flag was taken:\n    " + shown(out))
        check(re.search(r"e1000: after the reset, a frame to itself went out "
                        r"in \d+ us - it sends", out) is not None,
              "after the I219's reset the card did not send its frame to "
              "itself:\n    " + shown(out))
        check(len(re.findall(r"ttl=255 time=", out)) >= 3,
              "after the I219's reset the card answered %d of 4 pings"
              % len(re.findall(r"ttl=255 time=", out)))

    out = run("pch", fault="transmitter")

    if out is None:
        check(False, "the machine would not boot with the I219's way and the "
                     "transmitter held off")
    else:
        check("e1000: a frame to itself did not go out in 50 ms: TCTL " in out
              and "e1000: after the reset, a frame to itself did not go out "
                  "either: TCTL " in out,
              "with the transmitter held off, the self-test did not say both "
              "tries failed - it would claim a card sends that does not:\n    "
              + shown(out))
        check("ping: this machine has no address yet" in out,
              "with nothing sent, ping did not say the machine has no "
              "address:\n    " + out[-500:])


def notifications(image, check):
    """**Notifications, step 1** (`roadmap.md`, *Notifications*): the server,
    and who sent a post said by the kernel rather than by the post.

    `notify` at the prompt posts a banner and an alert, and the server's log
    files each under `/Kosmos/Programs/notify.lua` - the file the kernel says
    the posting process runs (`SYS_SENDER`). A program that tries to say it
    is Cafesa3D (`sys.name` with a second file) is refused, and its post is
    filed under its own file. Then the history: walked oldest first, a post
    with no title refused, kept to two when asked, the newest number
    reported, and cleared.
    """
    forge = ("print('rename', sys.name('forged', '/Kosmos/Apps/cafesa3d.lua')) "
             "local n = use('/Kosmos/Libraries/notify.lua') "
             "print('posted', n.post{title='Forged'})")
    keep = ("local n = use('/Kosmos/Libraries/notify.lua') n.keep(2) "
            "for i = 1, 3 do n.post{title = 'k' .. i} end "
            "print('held', select(3, n.next(0)), 'newest', n.newest(), "
            "'after the newest', n.next(n.newest()))")

    out = boot(image, None, 150.0, typed=(
        # Quoted: the shell reads a bare bar as a pipe (0.12.144).
        'notify "Hello | from the prompt"',
        'notify --alert "Timer | The 25 minutes are up"',
        'fs.write("/Temporary/forge.lua", "%s")' % forge,
        "run /Temporary/forge.lua",
        "notify --list",
        'notify "| a line and no title"',
        "fs.write(\"/Temporary/keep.lua\", \"%s\")" % keep,
        "run /Temporary/keep.lua",
        "notify --list",
        "notify --clear",
        "notify --list",
    ))

    if out is None:
        check(False, "the machine would not boot for the notifications")
        return

    serving = re.search(r"notify: serving /Notifications, keeping up to (\d+)", out)
    check(serving is not None and int(serving.group(1)) >= 64,
          "the notification server did not say it was serving, with a "
          "history of at least 64: %r"
          % (serving.group(0) if serving else "nothing"))

    check('notify: 1 "Hello" from /Kosmos/Programs/notify.lua' in out,
          "a post from `notify` was not filed under the file it runs")
    check('notify: 2 "Timer", an alert, from /Kosmos/Programs/notify.lua' in out,
          "an alert from `notify` was not filed as one, under its file")

    check(re.search(r"rename\s+false", out) is not None,
          "a program saying a second file for itself was not refused")
    check('notify: 3 "Forged" from /Temporary/forge.lua' in out
          and "from /Kosmos/Apps/cafesa3d.lua" not in out,
          "a program that tried to be Cafesa3D was not filed under its own "
          "file: " + next((l.strip() for l in out.splitlines()
                           if "Forged" in l and "notify:" in l), "no post"))

    lists = re.findall(r"((?:\d+  .*\n)*)notify: (\d+) kept", out)
    first = lists[0] if lists else ("", "")
    check(first[1] == "3" and "1  Notify  Hello  from the prompt" in first[0]
          and "2  Notify  [alert] Timer  The 25 minutes are up" in first[0]
          and "3  Forge  Forged" in first[0],
          "the history was not the three posts, oldest first: %r" % (first,))


    check("notify: a notification needs a title" in out,
          "a post with no title was not refused")

    held = re.search(r"held\s+(\d+)\s+newest\s+(\d+)\s+after the newest\s+nil", out)
    check(held is not None and held.group(1) == "2" and held.group(2) == "6",
          "kept to two, the history did not hold two with 6 the newest and "
          "nothing after it: %r" % (held.group(0) if held else "nothing said"))

    second = lists[1] if len(lists) > 1 else ("", "")
    check(second[1] == "2" and "5  Keep  k2" in second[0]
          and "6  Keep  k3" in second[0],
          "kept to two, the history was not the last two: %r" % (second,))

    check("notify: cleared" in out and len(lists) > 2 and lists[2][1] == "0",
          "the history was not empty once cleared: %r"
          % ((lists[2],) if len(lists) > 2 else ("no third listing",)))


def settings_text(image, check):
    """**Every setting a text file** (`testing.md` 18.373; Diego, 4 October:
    "Nothing is stored in binary format for settings and preferences").

    A disk with `/Home` on it, and an old setting on it in the binary form
    every one had until now - `\0KTV` and the serialiser's bytes, as the
    M700's `appearance` was read back. The machine writes a table, reads the
    old file and writes it again, and reads one broken by hand and one edited
    by hand; then the Mac reads the files straight off the disk image: the
    table is the text a person would write, and the old file has become it.
    """
    here = os.path.dirname(os.path.abspath(__file__))
    lua = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(image))),
                       "host", "lua")
    work = scratch.directory("settings-text")
    disk = os.path.join(work, "disk.img")
    old = os.path.join(work, "old")

    # { old = "yes!" } as the serialiser wrote it: a table (6), a string (5)
    # with its length in four bytes, the value the same, and the end (7).
    with open(old, "wb") as f:
        f.write(b"\0KTV\x06\x05\x03\x00\x00\x00old\x05\x04\x00\x00\x00yes!\x07")

    made = subprocess.run([lua, os.path.join(here, "kfs.lua"), "create", disk,
                           "32", old + ":/Home/Preferences/old"],
                          capture_output=True, text=True)

    if made.returncode != 0:
        check(False, "kfs.lua could not make the disk: " + (made.stderr or made.stdout).strip())
        return

    extra = ("-drive", "file=%s,format=raw,if=none,id=nvme0" % disk,
             "-device", "nvme,drive=nvme0,serial=kosmos")

    out = boot(image, None, 150.0, extra=extra, typed=(
        'print("WROTE", fs.write("/Home/Preferences/test", { bar = "dock", '
        'pins = { "tracker", "terminal" }, dock_transparency = 25, shadow = true, '
        '["two words"] = "a \\"quoted\\" word" }))',
        'local t = fs.read("/Home/Preferences/test") print("BACK", type(t), t and t.bar, '
        't and t.pins[2], t and t.dock_transparency, t and t.shadow, t and t["two words"])',
        'local o = fs.read("/Home/Preferences/old") print("OLD", type(o), o and o.old, '
        'fs.write("/Home/Preferences/old", o))',
        'fs.write("/Home/Preferences/broken", "-- kosmos: table\\n{\\n  x = print\\n}\\n") '
        'print("BROKEN", fs.read("/Home/Preferences/broken"))',
        'fs.write("/Home/Preferences/byhand", "-- kosmos: table\\n-- edited by hand\\n{ gap = 6 }\\n") '
        'local h = fs.read("/Home/Preferences/byhand") print("HAND", type(h), h and h.gap)',
    ))

    if out is None:
        check(False, "the machine would not boot with /Home on a disk")
        return

    check("WROTE\ttrue" in out, "a table was not written to /Home: %r"
          % next((l for l in out.splitlines() if "WROTE" in l), "nothing said"))
    check('BACK\ttable\tdock\tterminal\t25\ttrue\ta "quoted" word' in out,
          "a table written to /Home did not come back as it went: %r"
          % next((l for l in out.splitlines() if "BACK" in l), "nothing said"))
    check("OLD\ttable\tyes!\ttrue" in out,
          "a setting in the old binary form was not read, or not written again: %r"
          % next((l for l in out.splitlines() if "OLD" in l), "nothing said"))
    check(re.search(r"BROKEN\tnil\t.*not a table Kosmos can read: line 3: "
                    r"only values are read, not 'print'", out) is not None,
          "a setting broken by hand was not refused at its line: %r"
          % next((l for l in out.splitlines() if l.startswith("BROKEN")), "nothing said"))
    check("HAND\ttable\t6" in out, "a setting edited by hand was not read: %r"
          % next((l for l in out.splitlines() if "HAND" in l), "nothing said"))

    def off_the_disk(path):
        got = os.path.join(work, path.replace("/", "_"))
        r = subprocess.run([lua, os.path.join(here, "kfs.lua"), "get", disk, path, got],
                           capture_output=True, text=True)
        return open(got, "rb").read() if r.returncode == 0 and os.path.exists(got) else None

    wanted = ('-- kosmos: table\n{\n  dock_transparency = 25,\n  pins = { "tracker", "terminal" },\n'
              '  shadow = true,\n  ["two words"] = "a \\"quoted\\" word",\n  bar = "dock",\n}\n')
    test = off_the_disk("/Home/Preferences/test")
    check(test is not None and test.decode("utf-8", "replace").startswith("-- kosmos: table\n{\n")
          and b"\0" not in test and b'  bar = "dock",' in test
          and b'  pins = { "tracker", "terminal" },' in test
          and b'  ["two words"] = "a \\"quoted\\" word",' in test,
          "the setting on the disk is not the text a person would write: %r" % (test,))
    _ = wanted

    rewritten = off_the_disk("/Home/Preferences/old")
    check(rewritten == b'-- kosmos: table\n{\n  old = "yes!",\n}\n',
          "the old binary setting did not become text when it was written again: %r"
          % (rewritten,))


def restart(image, check):
    """`restart` at the prompt restarts the machine, the firmware's way first.

    `testing.md` 18.352. Restart was the 8042's reset pulse and a triple
    fault, and on the M700 the 8042 is the firmware playing one, gone once
    the USB driver takes the controller: the menu's Restart did nothing
    there (Diego, 3 October). Now the FADT's reset register comes first,
    then the chipset's port 0xCF9 by hand, then the 8042, then the triple
    fault, each said before it is tried.

    QEMU's q35 names its reset register - port 0xCF9, value 0x0F - so the
    first way has to be the one that works: the machine resets, which
    `-no-reboot` turns into QEMU leaving, and nothing after the ACPI line
    is tried. Timed from the command, since a machine that did not restart
    would sit at the prompt until the harness gave up.
    """
    binary = os.path.join(os.path.dirname(image), "kosmos.bin")
    p = subprocess.Popen([QEMU] + ARGS + ["-kernel", binary],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         stdin=subprocess.PIPE)
    os.set_blocking(p.stdout.fileno(), False)

    out, typed_at, exited_after = b"", None, None
    start = quiet = time.time()

    try:
        while time.time() - start < 120.0:
            chunk = p.stdout.read()

            if chunk:
                out += chunk
                quiet = time.time()
            elif p.poll() is not None:
                if typed_at is not None:
                    exited_after = time.time() - typed_at
                break
            else:
                time.sleep(0.1)

            if (typed_at is None and b"kosmos>" in out
                    and time.time() - quiet > 0.5):
                p.stdin.write(b"restart\n")
                p.stdin.flush()
                typed_at = time.time()

            if typed_at is not None and time.time() - typed_at > 30.0:
                break
    finally:
        if p.poll() is None:
            p.kill()
        p.wait()

    said = out.decode("utf-8", "replace").replace("\r", "")
    shown = "\n    ".join(l.strip() for l in said.splitlines()
                           if "restart" in l)

    check(exited_after is not None,
          "`restart` at the prompt did not restart the machine within 30 "
          "seconds:\n    " + shown)

    check(re.search(r"restart: the ACPI reset register, port 0cf9 <- 0f", said)
          is not None
          and "restart: the reset port" not in said
          and "restart: the keyboard controller" not in said,
          "the machine was not restarted by the FADT's reset register - "
          "QEMU's q35 names port 0xCF9 and 0x0F, and nothing after that "
          "should have been tried:\n    " + shown)


def memory_home(image, check):
    """A `/Home` in memory takes a write from pages, and says it is memory.

    `testing.md` 18.350. The M700 booted over the network with its stick out
    (Diego, 2 October), so `/Home` was in memory, and `diagnose` said
    "/Home/diagnose.txt: nil". `fs.write_from` hands the server a region, and
    the namespace's path to the in-memory server ignored it: it wrote `nil`,
    packed, as the file and answered with no count. Now the region is read
    and written as the string it is, an answer with no count is an error
    with a reason, and `diagnose` says the file goes with the machine rather
    than that `make stick-log` will bring it back.
    """
    probe = ('local b = sys.memory(2) sys.region_write(b, 0, ("x"):rep(5000)) '
             'local n, e = fs.write_from("/Home/wf.txt", b, 5000) '
             'local back = fs.read("/Home/wf.txt") '
             'print("WF" .. "ROM", n, e, type(back), back and #back, '
             'back == ("x"):rep(5000))')

    out = boot(image, None, 120.0, typed=(probe, "diagnose"))

    if out is None:
        check(False, "the machine would not boot with /Home in memory")
        return

    wrote = re.search(r"WFROM\t(\S+)\t(\S+)\t(\S+)\t(\S+)\t(\S+)", out)

    check(wrote is not None and wrote.groups() == ("5000", "nil", "string",
                                                   "5000", "true"),
          "5000 bytes written from pages to a /Home in memory did not come "
          "back whole: %r" % ((wrote.groups() if wrote else out[-400:]),))

    check(re.search(r"diagnose: \d+ KB saved to /Home/diagnose\.txt - but "
                    r"/Home is in memory", out) is not None,
          "diagnose on a /Home in memory did not save, or did not say the "
          "file goes with the machine:\n    " + "\n    ".join(
              l for l in out.splitlines() if "diagnose" in l))


def memory(image, check):
    """More RAM than the kernel used to be able to describe.

    Until 23 September every machine ran on at most 768 megabytes, whatever
    it had: RAM was identity mapped and the identity map shares a PML4 slot
    with the region processes are given, so it had to stop before
    `USER_VA_BASE`. Diego's ThinkCentre has eight gigabytes and ran on 767 of
    them; his ThinkPad has sixteen and ran on the same 767.

    `roadmap.md` 5zd-d lifted it by giving the kernel a window over all of
    physical memory in its own half of the address space, so the identity map
    stopped being how the kernel reaches RAM. **Nothing in the gate had ever
    booted a machine with more than 512 MB**, which is why the ceiling could
    sit there for months being nobody's failure.

    Two sizes, and the second is the point:

    - **2 GB**, where the whole of it is one range below the PCI hole. The
      machine should adopt all of it, and the old code would have reported
      767 MB here.
    - **4 GB and 8 GB**, where QEMU's q35 puts the PCI hole at 2 GB and the
      rest above four. Until step four the allocator held one range and
      adopted 2046 MB of either; now one bitmap spans both pieces with the
      hole marked taken, and the machine adopts nearly all of what it has.

    8190 of 8192 rather than 8192: the firmware keeps a little of the first
    megabyte and a little at the top, and the allocator drops a partial page
    at the end of a range. A number within a couple of megabytes of the whole
    is the right shape of answer; the wrong shapes are 767 (the old ceiling),
    2046 (one range) and anything *above* the machine's size, which is the
    bitmap's span being counted as memory.
    """
    for size, least, most in (("2G", 2000, 2048), ("4G", 4000, 4096),
                              ("8G", 8100, 8192)):
        out = boot(image, None, 120.0, typed=("mem",), extra=("-m", size))

        if out is None:
            check(False, "the machine would not boot with %s of RAM" % size)
            continue

        found = re.search(r"(\d+) MB of RAM at 0x([0-9a-f]+), in (\d+) pages",
                          out)

        check(found is not None,
              "with %s of RAM the machine never said how much it had:\n    %s"
              % (size, out[-400:]))

        if found is None:
            continue

        megabytes = int(found.group(1))

        check(least <= megabytes <= most,
              "with %s of RAM the machine adopted %d MB, not between %d and "
              "%d. Below that range is either the 768 MB identity-map "
              "ceiling or the 2046 MB of holding one range; above it is the "
              "bitmap's span being reported as memory, holes included"
              % (size, megabytes, least, most))

        # The pages have to agree with the megabytes, because a bitmap sized
        # from one and indexed by the other is the failure this whole change
        # could produce and nothing else would notice.
        pages = int(found.group(3))

        check(abs(pages * 4 // 1024 - megabytes) <= 1,
              "with %s of RAM the machine says %d MB and %d pages of 4 KB, "
              "which do not describe the same memory"
              % (size, megabytes, pages))

    #
    # And it no longer says it is giving anything up.
    #
    # `hal_ram_capped` prints that line when the board found memory this
    # kernel does not adopt. It fired on every machine with more than 768 MB
    # until step three and on every machine with a PCI hole until step four;
    # on QEMU there is nothing left for it to report, and a machine that
    # prints it again has lost a range somewhere.
    #
    out = boot(image, None, 120.0, typed=("mem",), extra=("-m", "8G"))

    if out is None:
        check(False, "the machine would not boot with 8G to be asked twice")
        return

    said = next((l.strip() for l in out.splitlines()
                 if "this machine has" in l), "")

    check(said == "",
          "with 8 GB the machine still reports memory it is not using, so a "
          "range is being counted and not adopted: %r" % said)


PARTS = ["core"] + ['sound', 'sound_slow_codec', 'sound_eapd', 'synth_start', 'audio_restart', 'audio_clock', 'storage', 'memdisk', 'usb', 'usb_blocks', 'usb_diskbench', 'usb_home', 'usb_second_stick', 'usb_home_late', 'usb_home_named', 'usb_sandboxes', 'usb_models', 'usb_home_large', 'usb_drives', 'usb_exfat', 'usb_flush_refused', 'cmdline_long', 'usb_hotplug', 'usb_mouse', 'usb_mouse_recovers', 'usb_hub', 'usb_keyboard', 'keys_ps2', 'keys_latam', 'usb_list', 'usb_list_none', 'usb_audio', 'usb_audio_held', 'usb_audio_tone', 'usb_audio_play', 'usb_audio_choose', 'usb_audio_mixer', 'usb_audio_format', 'usb_audio_switch', 'usb_audio_exact', 'usb_audio_exact_bits', 'usb_ethernet', 'usb_replug', 'usb_slow_stick', 'usb_stack', 'ethernet', 'ethernet_unsent', 'ethernet_pch',
    'memory', 'memory_home', 'restart', 'notifications', 'settings_text', 'identity', 'firmware', 'machine_report', 'pointer', 'power_button', 'battery']


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("image", nargs="?", default="build/x86_64/kosmos.elf")
    parser.add_argument("--parts", default="",
                        help="parts to run, by name, separated by commas: "
                             + ", ".join(PARTS))
    args = parser.parse_args()
    image = args.image
    wanted = [w for w in args.parts.split(",") if w] or PARTS

    for w in wanted:
        if w not in PARTS:
            print("FAIL: no part called %s; there are %s"
                  % (w, ", ".join(PARTS)))
            return 1

    checks = 0
    fails = []

    def check(ok, complaint):
        nonlocal checks

        if ok:
            checks += 1
        else:
            fails.append(complaint)

    if "core" in wanted:
        core(image, check, fails)

    # And the sound, which is the one subsystem this board does not take
    # from virtio. `hal/pc/hda.c` says why an emulated Intel controller is
    # worth more here than an emulated virtio one: it is the same silicon
    # interface a ThinkPad has, so what passes here is what will run there.
    #
    if 'sound' in wanted:
        sound(image, check)
    if 'sound_slow_codec' in wanted:
        sound_slow_codec(image, check)
    if 'sound_eapd' in wanted:
        sound_eapd(image, check)
    if 'synth_start' in wanted:
        synth_start(image, check)
    if 'audio_restart' in wanted:
        audio_restart(image, check)
    if 'audio_clock' in wanted:
        audio_clock(image, check)

    # And the disk, which is the other thing this board does not take from
    # virtio. A ThinkPad's storage is NVMe or nothing - `docs/thinkpad.md`
    # has the table - so the driver that has to work there is the one
    # exercised here, and virtio-blk stays the ARM board's disk so that
    # neither is orphaned. The same argument as the sound controller above,
    # made a second time.
    #
    if 'storage' in wanted:
        storage(image, check)

    # And a disk that is no drive at all: the image GRUB loads from a USB
    # stick into memory, which is how a machine with nothing it can read
    # carries its own data. `memdisk` says why a drive is attached anyway.
    #
    if 'memdisk' in wanted:
        memdisk(image, check)

    # And USB: two controllers, one stick, and which of them it is on.
    #
    if 'usb' in wanted:
        usb(image, check)
    if 'usb_blocks' in wanted:
        usb_blocks(image, check)
    if 'usb_diskbench' in wanted:
        usb_diskbench(image, check)
    if 'usb_home' in wanted:
        usb_home(image, check)
    if 'usb_second_stick' in wanted:
        usb_second_stick(image, check)
    if 'usb_home_late' in wanted:
        usb_home_late(image, check)
    if 'usb_home_named' in wanted:
        usb_home_named(image, check)
    if 'usb_sandboxes' in wanted:
        usb_sandboxes(image, check)
    if 'usb_models' in wanted:
        usb_models(image, check)
    if 'usb_home_large' in wanted:
        usb_home_large(image, check)
    if 'usb_drives' in wanted:
        usb_drives(image, check)
    if 'usb_exfat' in wanted:
        usb_exfat(image, check)
    if 'usb_flush_refused' in wanted:
        usb_flush_refused(image, check)
    if 'cmdline_long' in wanted:
        cmdline_long(image, check)
    if 'usb_hotplug' in wanted:
        usb_hotplug(image, check)

    # And a USB mouse moving the pointer a TrackPoint moves. `usb_mouse` says
    # why it goes round its ring twice before it clicks.
    #
    if 'usb_mouse_recovers' in wanted:
        usb_mouse_recovers(image, check)
    if 'usb_hub' in wanted:
        usb_hub(image, check)
    if 'usb_mouse' in wanted:
        usb_mouse(image, check)
    if 'usb_keyboard' in wanted:
        usb_keyboard(image, check)
    if 'keys_ps2' in wanted:
        keys_ps2(image, check)
    if 'keys_latam' in wanted:
        keys_latam(image, check)

    # And every USB device listed to a program, driven or not (M1).
    if 'usb_list' in wanted:
        usb_list(image, check)

    if 'usb_audio' in wanted:
        usb_audio(image, check)
    if 'usb_audio_held' in wanted:
        usb_audio_held(image, check)

    if 'usb_audio_tone' in wanted:
        usb_audio_tone(image, check)
    if 'usb_audio_play' in wanted:
        usb_audio_play(image, check)
    if 'usb_audio_choose' in wanted:
        usb_audio_choose(image, check)
    if 'usb_audio_mixer' in wanted:
        usb_audio_mixer(image, check)
    if 'usb_audio_format' in wanted:
        usb_audio_format(image, check)
    if 'usb_audio_switch' in wanted:
        usb_audio_switch(image, check)
    if 'usb_audio_exact' in wanted:
        usb_audio_exact(image, check)
    if 'usb_audio_exact_bits' in wanted:
        usb_audio_exact_bits(image, check)

    # And the list answering where there is no controller at all.
    if 'usb_list_none' in wanted:
        usb_list_none(image, check)

    if 'usb_ethernet' in wanted:
        usb_ethernet(image, check)

    if 'usb_replug' in wanted:
        usb_replug(image, check)

    if 'usb_slow_stick' in wanted:
        usb_slow_stick(image, check)
    if 'usb_stack' in wanted:
        usb_stack(image, check)

    # And what the machine says it is, which it used to read out of the
    # Makefile. `identity` says why QEMU can stand in for the ThinkPad here.
    #
    # And a machine with more memory than the kernel used to describe.
    if 'memory' in wanted:
        memory(image, check)

    # And a /Home in memory, written from pages (18.350).
    if 'memory_home' in wanted:
        memory_home(image, check)

    # And `restart`, the firmware's way first (18.352).
    if 'restart' in wanted:
        restart(image, check)

    # And what applications have said, and who the kernel says said it.
    if 'notifications' in wanted:
        notifications(image, check)

    # And every setting a text file a person can read.
    if 'settings_text' in wanted:
        settings_text(image, check)

    # And an Intel Ethernet card on a PCI line, which is the M700's.
    if 'ethernet' in wanted:
        ethernet(image, check)

    # And a card that keeps every frame, which is the M700's (18.345).
    if 'ethernet_unsent' in wanted:
        ethernet_unsent(image, check)

    # And the I219's way, on QEMU's 82574L (18.346).
    if 'ethernet_pch' in wanted:
        ethernet_pch(image, check)

    if 'identity' in wanted:
        identity(image, check)

    # And the firmware's AML, onto this Mac as the ThinkPad's will come -
    # which is where its brightness is set. `firmware` says how it is known
    # to be whole.
    #
    if 'firmware' in wanted:
        firmware(image, check)

    # And the machine's own report of what is on its bus, which on the
    # ThinkPad listed bus 0 and nothing driven. `machine_report` says why the
    # drive is behind a bridge.
    #
    if 'machine_report' in wanted:
        machine_report(image, check)

    # And the pointer a laptop has, with and without the serial port it does
    # not have. `pointer` says why the second half is the one that matters.
    #
    if 'pointer' in wanted:
        pointer(image, check)

    # And the power button, which ACPI mode makes the system's to answer.
    if 'power_button' in wanted:
        power_button(image, check)

    # And the battery, from the kernel's reading to the Deskbar.
    if 'battery' in wanted:
        battery(image, check)

    partial = "" if wanted == PARTS else " (%s)" % ", ".join(wanted)

    if fails:
        print("FAIL: %d of %d checks on x86-64%s:"
              % (len(fails), len(fails) + checks, partial))

        for f in fails:
            print("  " + f)

        return 1

    if partial:
        print("PASS: %d checks on x86-64%s." % (checks, partial))
        return 0

    print("PASS: %d checks on x86-64 (it boots through twelve stages, names "
          "its processor out of CPUID, agrees with userland about the memory "
          "by two paths, answers what is typed at it, runs a program that "
          "reports what it was handed, plays a tone an Intel HDA "
          "controller hands back at the right pitch, keeps a file on an "
          "NVMe drive across a reboot, reads one off a disk the loader "
          "handed over in memory, names itself out of SMBIOS as QEMU and "
          "as a ThinkPad, saves the firmware's AML to a disk byte for byte, "
          "finds a USB stick and a keyboard on two xHCI "
          "controllers and asks the stick what it is through its bulk "
          "endpoints, moves the pointer and clicks with a USB mouse, reads "
          "it through a plug on either controller, reads another machine's FAT32 volume at /Drives - its label, its long names, a file one directory down and a chain of clusters - and "
          "opens a menu with a click through a PS/2 mouse whether or not "
          "the machine has a serial port)."
          % checks)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Starved as why:
        # Said in the words the gate looks for, which run it again alone.
        print(str(why))
        sys.exit(1)

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Bluetooth host stack, end to end (`bluetooth.md` B2).

QEMU has no Bluetooth adapter, so every boot of the harness has `btsim`, a
controller in software, under `opt/kosmos/bluetooth=simulated`. The USB
driver puts it where a USB adapter would be, so what this holds is the real
path with only the radio pretended:

- **the ring**: the stack made it and handed it to the USB driver, which
  says nothing of it - a machine with no controller hears nothing from that
  driver, `x86-core` holds - so the stack's line is the evidence;
- **the setup**: the stack sent Reset, Read Local Version, Read BD_ADDR,
  Read Local Supported Features and Read Buffer Size through the ring, was
  pulsed for each answer, and named the adapter in one line from what came
  back - Bluetooth 5.1, the testing company, `btsim`'s address, Classic and
  Low Energy with Secure Simple Pairing, eight ACL buffers of 1021 bytes;
- **nothing refused or lost on the way**: no wait the kernel would not
  take (the driver's seventh endpoint), and no command unanswered;
- **what is nearby** (B4), through `bt` and `bluetooth.lua`: `bt scan`
  finds `btsim`'s three made-up neighbours - the K380 by Classic inquiry,
  named in its EIR; the mouse by Low Energy scan, a random address and the
  mouse appearance; the headphones by inquiry, named only once a Remote
  Name Request is answered - each with its kind, address and RSSI; `bt`
  then lists them nearest first and says the lease has run out; and a
  program that did not declare `needs bluetooth` has no door to ask.

Twice: with an xHCI controller, where the driver serves the stack from the
wait it keeps over its controllers, and without one, where it serves it from
the wait it keeps when there is none - which is what most suites boot.

Usage: run_bluetooth.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

SCANNED = [
    ("Keyboard K380", "keyboard", "classic", "02:4B:53:00:03:80", "-48 dBm"),
    ("Mouse M557", "mouse", "classic", "02:4B:53:00:55:57", "-55 dBm"),
    ("MX Anywhere 3", "mouse", "le", "F2:4B:53:4D:58:33", "-60 dBm"),
    ("Pixel Buds", "headphones", "classic", "02:4B:53:00:D5:5B", "-71 dBm"),
]

READY = ("bluetooth: simulated, Bluetooth 5.1 from a test company, "
         "02:4B:4F:53:4D:4F: Classic and Low Energy, SSP, 8 ACL buffers of "
         "1021 bytes")

def boot(with_controller, failed):
    import run_screenshot as R

    # Added for the second boot: `extra_args` only ever appends, which is
    # why the boot without a controller is the first.
    if with_controller:
        R.extra_args(IMAGE, ["-device", "qemu-xhci,id=usb0"])
    guest = R.Guest(IMAGE, 120)
    where = "with a controller" if with_controller else "without a controller"
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append("%s: %s" % (where, complaint))

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        mark = len(guest.seen)
        guest.type("log bluetooth")
        deadline = time.monotonic() + 30

        while time.monotonic() < deadline and READY not in guest.seen[mark:]:
            time.sleep(0.2)
            guest._read_available()

        said = guest.seen[mark:]

        check(READY in said, "the stack did not name the simulated adapter "
              "through the ring:\n" + said[-800:])
        check("bluetooth: the adapter did not answer" not in said
              and "bluetooth: the adapter answered" not in said,
              "a command went unanswered or failed:\n" + said[-800:])
        def run(line, until, seconds=30):
            at = len(guest.seen)
            guest.type(line)
            end = time.monotonic() + seconds

            # `until` counts after the line itself is on the screen: the prompt
            # the command before ended with may come after `at`.
            def answered():
                typed = guest.seen.find(line, at)

                return typed >= 0 and until in guest.seen[typed + len(line):]

            while time.monotonic() < end and not answered():
                time.sleep(0.2)
                guest._read_available()

            return guest.seen[at:]

        said = run("bt scan 2", "bt: done")
        check("bt: simulated adapter, Bluetooth 5.1 from a test company, "
              "02:4B:4F:53:4D:4F: Classic and Low Energy, SSP; looking" in said,
              "bt scan did not say the adapter, looking:\n" + said[-800:])

        for name, kind, transport, addr, rssi in SCANNED:
            line = re.search(r"bt:   %s\s+%s\s+%s\s+%s  %s" % (
                re.escape(name), re.escape(kind), transport, addr, rssi), said)
            check(line, "bt scan did not find %s as a %s on %s:\n%s" % (
                name, kind, transport, said[-900:]))

        check("bt: done, 4 devices heard" in said,
              "bt scan did not end with four devices:\n" + said[-600:])

        # **Until the prompt, not the count.** `bt` says "4 devices heard"
        # before it lists them, so waiting for that read the listing while it
        # was still arriving: under the 0.11.334 gate's load the third row had
        # not, and the order looked wrong (`testing.md` 18.753).
        said = run("bt", "kosmos> ")
        rows = re.findall(r"bt:   (\S.*?)\s{2,}", said)
        check(rows[:4] == [n for n, *_ in SCANNED],
              "bt did not list them nearest first: %r" % rows)
        check("; not looking" in said,
              "the scan's lease did not end by itself:\n" + said[-600:])

        # No door for a program that did not ask for one.
        run('fs.write("/Temporary/nobt.lua", [[local b = use("/Kosmos/Libraries/bluetooth.lua") '
            'local s, why = b.state() print("nobt: " .. tostring(s) .. " " .. tostring(why))]]) '
            'print("no" .. "bt-written")', "nobt-written")
        said = run("run /Temporary/nobt.lua", "kosmos> ")   # its whole line, not its start
        check("nobt: nil " in said,
              "a program that did not ask for Bluetooth reached it:\n" + said[-400:])

        # **Pairing a Classic keyboard** (B5): the K380 answers Secure Simple
        # Pairing, types the passkey shown on it and Return, the HID channels
        # open, and what it types after - "bt" and Return - comes out of the
        # stack as keys (`SPAWN_INPUT`) and reaches the prompt, which runs it.
        # The passkey is the stack's to say, in its log and in `bt`; the
        # K380 types it so quickly that `bt`, asking four times a second, may
        # see the pairing already done - so either says it.
        start = len(guest.seen)
        said = run("bt pair 02:4B:53:00:03:80", "bt: paired with", 40)
        check(re.search(r"type \d{6} on the keyboard, then Return", said),
              "pairing did not show a passkey:\n" + said[-800:])
        check("bt: paired with 02:4B:53:00:03:80" in said,
              "the K380 did not pair:\n" + said[-800:])
        end = time.monotonic() + 15
        while time.monotonic() < end and \
                "; not looking" not in guest.seen[start:].split("bt: paired with", 1)[-1]:
            time.sleep(0.2)
            guest._read_available()
        check("; not looking" in guest.seen[start:].split("bt: paired with", 1)[-1],
              "the K380's typing did not reach the prompt as `bt`:\n" + guest.seen[-800:])
        check("a key refused by the kernel" not in guest.seen,
              "the kernel refused the stack's keys:\n" + guest.seen[-600:])

        # **A Classic mouse in report protocol** (B5): its descriptor read by
        # SDP, then a movement. QEMU's pointer is a tablet, so the movement
        # is refused and the stack says so; either line shows it arrived.
        said = run("bt pair 02:4B:53:00:55:57", "bt: paired with", 40)
        check("bt: paired with 02:4B:53:00:55:57" in said,
              "the M557 did not pair:\n" + said[-800:])
        said = run("log bluetooth", "kosmos> ")
        check("02:4B:53:00:55:57 is pointing: a mouse in report protocol" in said,
              "the M557 was not read in report protocol:\n" + said[-800:])
        check("a mouse's first movement" in said
              or "this machine's pointer is absolute" in said,
              "no movement arrived from the M557:\n" + said[-800:])

        # **A mouse on Low Energy** (B6): SMP Just Works, the LTK kept,
        # encryption, GATT's HID service and a notification.
        run("bt scan 2", "bt: done")
        said = run("bt pair F2:4B:53:4D:58:33", "bt: paired with", 40)
        check("bt: paired with F2:4B:53:4D:58:33" in said,
              "the LE mouse did not pair:\n" + said[-800:])
        said = run("log bluetooth", "kosmos> ")
        check("F2:4B:53:4D:58:33: an unauthenticated LE key" in said,
              "SMP did not make an LE key:\n" + said[-800:])
        check("F2:4B:53:4D:58:33 is pointing: a mouse in report protocol over LE"
              in said, "HID over GATT did not start:\n" + said[-800:])

        check("refused the wait" not in guest.seen,
              "the kernel refused the driver's wait on its endpoints")
        check("no Bluetooth stack" not in guest.seen,
              "init could not start the stack")
    finally:
        guest.close()

    return checks


def reconnect(failed):
    """B7: a pairing that outlives the stack. A disk, so the keyring has a
    file; pair the K380, kill the stack, and init's new one reads the link
    key back and lets the keyboard in when it pages - no passkey again."""
    import run_screenshot as R
    import scratch
    import subprocess

    work = scratch.directory("bluetooth")
    disk = os.path.join(work, "disk.img")
    root = os.path.dirname(HERE)
    subprocess.run([os.path.join(root, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32"],
                   check=True, capture_output=True)
    # After the second boot's controller: `extra_args` only appends.
    R.extra_args(IMAGE, ["-drive", "file=%s,format=raw,if=none,id=disk" % disk,
                         "-device", "virtio-blk-pci,drive=disk"])
    guest = R.Guest(IMAGE, 120)
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append("with a disk: " + complaint)

    def wait(start, text, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end and text not in guest.seen[start:]:
            time.sleep(0.2)
            guest._read_available()
        return text in guest.seen[start:]

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        start = len(guest.seen)
        guest.type("log bluetooth")
        check(wait(start, READY, 30), "the stack did not start:\n" + guest.seen[-600:])
        start = len(guest.seen)
        guest.type("bt pair 02:4B:53:00:03:80")
        check(wait(start, "bt: paired with 02:4B:53:00:03:80", 40),
              "the K380 did not pair:\n" + guest.seen[start:][-800:])
        guest.type("log bluetooth")
        check(wait(start, "02:4B:53:00:03:80: its key kept in the keyring", 20),
              "the link key was not kept in the keyring:\n" + guest.seen[start:][-800:])

        # The stack dies; init starts another, which has only the keyring.
        # `log` replays the whole history, so what the new stack said is
        # told by its stamp - the innermost one, later than the death - and
        # what the K380 made the prompt run by a line with no stamp at all.
        restart = len(guest.seen)
        guest.type("kill bluetooth")
        check(wait(restart, "init: the Bluetooth stack died", 20),
              "the stack did not die:\n" + guest.seen[restart:][-600:])
        time.sleep(3)
        guest.type("log bluetooth")
        check(wait(restart, "1 paired device's key from the keyring", 40),
              "the new stack did not read the K380's key back:\n"
              + guest.seen[restart:][-800:])

        # The death's own stamp is known only once `log` has replayed it:
        # init's first word of it reaches the console with none.
        def since(pattern):
            died = re.search(r"\[(\d+\.\d+)\] init: the Bluetooth stack died",
                             guest.seen[restart:])
            if not died:
                return ["(the death was never logged with a stamp)"]
            died = float(died.group(1))
            return [l for l in guest.seen[restart:].splitlines()
                    if re.search(pattern, l)
                    and float((re.findall(r"\[(\d+\.\d+)\]", l) or ["0"])[-1]) > died]

        # The K380 pages when the stack turns scanning on, and types `bt`.
        end = time.monotonic() + 40
        typed = lambda: [l for l in guest.seen[restart:].splitlines()
                         if not l.startswith("[") and "; not looking" in l]
        while time.monotonic() < end and not typed():
            time.sleep(0.2)
            guest._read_available()
        check(typed(), "the K380 did not come back and type `bt`:\n"
              + guest.seen[restart:][-800:])
        guest.type("log bluetooth")
        time.sleep(2)
        guest._read_available()
        check(since(r"bluetooth: 02:4B:53:00:03:80 is typing")
              and not since(r"bluetooth: 02:4B:53:00:03:80 is typing")[0].startswith("(the"),
              "the new stack did not say the K380 is typing:\n" + guest.seen[-800:])
        asked = since(r"type \d{6} on the keyboard")
        check(not asked, "the K380 was asked for a passkey again: %r" % asked)

        # Forgotten: the key gone here and from the keyring, the link ended.
        # A device never paired is refused, by name.
        at = len(guest.seen)
        guest.type("bt forget 02:4B:53:00:03:80")
        check(wait(at, "bt: forgot 02:4B:53:00:03:80", 20),
              "bt forget did not say it forgot the K380:\n" + guest.seen[at:][-600:])
        guest.type("bt forget 02:4B:53:00:D5:5B")
        check(wait(at, "bt: that device is not paired", 20),
              "forgetting a device never paired was not refused:\n"
              + guest.seen[at:][-600:])
        time.sleep(1)
        guest.type("log bluetooth")
        check(wait(at, "bluetooth: 02:4B:53:00:03:80 forgotten", 20)
              and wait(at, "02:4B:53:00:03:80: its key gone from the keyring", 20),
              "the stack did not drop the K380's key from the keyring:\n"
              + guest.seen[at:][-800:])

        # And after another restart the keyring has nothing for it: the
        # K380 calls and is turned away.
        again = len(guest.seen)
        guest.type("kill bluetooth")
        check(wait(again, "init: the Bluetooth stack died", 20),
              "the stack did not die a second time")
        time.sleep(4)
        # Narrow words: `log` prints at most forty matches, the first ones,
        # and by now "bluetooth" has more than that.
        for word in ("died", "turned", "keyring"):
            at = len(guest.seen)
            guest.type("log " + word)
            wait(at, "(log) ended", 10)

        # Only what the third stack said: stamped after the last death.
        def after_last(text):
            tail = guest.seen[again:]
            stamps = [float(x) for x in re.findall(
                r"\[(\d+\.\d+)\] init: the Bluetooth stack died", tail)]
            last = max(stamps) if stamps else 1e9
            return [l for l in tail.splitlines() if text in l
                    and float((re.findall(r"\[(\d+\.\d+)\]", l) or ["0"])[-1]) > last]

        check(after_last("asked to connect and is not paired: turned away"),
              "the forgotten K380 was not turned away:\n" + guest.seen[again:][-800:])
        back = after_last("paired device's key from the keyring")
        check(not back, "the keyring still handed back a forgotten key: %r" % back)
    finally:
        guest.close()

    return checks


INTEL_SENDING = ("bluetooth: Intel variant 19 revision 16 in its "
                 "bootloader: sending intel/ibt-19-0-4.sfi, build 83 week 7 "
                 "of 2026, 801412 bytes, boot at 0x00024800")
INTEL_RUNNING = "bluetooth: Intel firmware running: build 83, week 7 of 2026, loaded in "


def intel(failed):
    """**An Intel chip in its bootloader** (`bluetooth.md` B3): `btsim` as
    the T14's AX201, under `opt/kosmos/bluetooth=simulated-intel`, holding
    what the stack sends to the image's own `ibt-19-0-4.sfi` byte for byte.
    The stack finds the file under the link the chip's version names, sends
    it, boots it, writes its DDC, and only then sets the chip up as any
    other - which a scan that finds the K380 proves it is."""
    import run_screenshot as R

    saved = R.X86_ARGS
    R.X86_ARGS = R.without_word(R.X86_ARGS, "bluetooth") + [
        "-fw_cfg", "name=opt/kosmos/bluetooth,string=simulated-intel"]
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append("an Intel chip: %s" % complaint)

    guest = R.Guest(IMAGE, 120)

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        mark = len(guest.seen)
        guest.type("log bluetooth")
        deadline = time.monotonic() + 40

        while time.monotonic() < deadline and READY not in guest.seen[mark:] \
                and "Intel firmware not loaded" not in guest.seen[mark:]:
            time.sleep(0.2)
            guest._read_available()

        said = guest.seen[mark:]
        check(INTEL_SENDING in said, "the stack did not send the AX201's file "
              "from its bootloader:\n" + said[-1200:])
        loaded = re.search(re.escape(INTEL_RUNNING) + r"(\d+) ms", said)
        check(loaded is not None, "the chip did not say its firmware runs:\n"
              + said[-1200:])
        check(READY in said, "the adapter was not set up once it ran:\n"
              + said[-800:])
        check("Intel firmware not loaded" not in said
              and "bluetooth: the adapter did not answer" not in said,
              "a command failed or went unanswered:\n" + said[-800:])
        if loaded:
            print("bluetooth: the AX201's firmware, 801412 bytes, sent and "
                  "booted in %s ms" % loaded.group(1))

        at = len(guest.seen)
        guest.type("bt scan 2")
        end = time.monotonic() + 30
        while time.monotonic() < end and "bt: done" not in guest.seen[at:]:
            time.sleep(0.2)
            guest._read_available()
        check("Keyboard K380" in guest.seen[at:],
              "after its firmware, a scan did not find the K380:\n"
              + guest.seen[at:][-800:])
    finally:
        guest.close()
        R.X86_ARGS = saved

    return checks


def main():
    failed = []
    checks = (boot(False, failed) + boot(True, failed) + reconnect(failed)
              + intel(failed))

    if failed:
        for f in failed:
            print("bluetooth: FAIL: " + f)
        print("FAIL: %d of %d checks on the Bluetooth host stack" % (len(failed), checks))
        return 1

    print("PASS: %d checks on the Bluetooth host stack, on x86-64 (btsim named "
          "through the ring, with an xHCI controller and without; a pairing "
          "kept in the keyring across a restart of the stack; an Intel chip's "
          "firmware sent and booted)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

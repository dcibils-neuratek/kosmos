#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Bluetooth app, on the screen (`docs/bluetooth.md`, B7).

A machine with an xHCI controller - where `btsim`, the simulated adapter,
lives - and a disk, so the keyring keeps what is paired. Then, as a person
would:

  - **the window opens** and names the adapter, on, nothing paired;
  - **Nearby** lists the K380 with Add; **Add** shows the six digits, the
    K380 types them, and the sheet says it is added; Done closes it;
  - **My devices** has the K380, connected;
  - **its menu**, Forget..., asks first; Forget empties My devices, and the
    keyring says so;
  - **the switch** turns Bluetooth off - the stack says every link ended -
    and on again.

Then a second machine, whose K380 takes five seconds to type the digits
(`opt/kosmos/bluetooth=simulated-slow`), paired by `bt pair` with
no Bluetooth window open:

  - **the Deskbar opens the window**, which shows the six digits;
  - **the Deskbar's Bluetooth sign** is there, and opens the window;
  - **This Machine** has the adapter's card, with the K380 on it.

Usage: run_btapp.py IMAGE
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")
K380 = "02:4B:53:00:03:80"


def elsewhere(image):
    """The pairing begun outside the window; the complaints, and how many
    checks."""
    import run_screenshot as R
    import run_servers as S

    R.X86_ARGS = R.without_word(R.X86_ARGS, "bluetooth")
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web,
                   extra=["-fw_cfg", "name=opt/kosmos/bluetooth,string=simulated-slow"])
    fails, checks = [], 0
    pictures = os.path.join(ROOT, "build", "btapp")
    os.makedirs(pictures, exist_ok=True)

    def check(ok, what):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what)

    def line(pattern, mark, seconds=30):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            guest._read_available()
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.2)
        return None

    def picture(name):
        R.write_png(os.path.join(pictures, name + ".png"), guest.screendump())

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        check(line(r"deskbar: (?:the Bluetooth at \d+|Bluetooth on at \d+)", 0) is not None,
              "the Deskbar drew no Bluetooth sign")

        def launch(program, words=""):
            """Started by the window manager, which has Bluetooth to give; a
            Telnet session has not."""
            session.put(('fs.send("/Running/wm", { type = "launch", program = "%s", args = "%s" })\n'
                         % (program, words)).encode(), "/Temporary/btopen.lua")
            session.run("/Temporary/btopen.lua")

        launch("/Kosmos/Programs/bt.lua", "scan")
        check(line(r"bt: .*heard", 0, 40) is not None, "bt scan heard nothing")
        mark = len(guest.seen)
        launch("/Kosmos/Programs/bt.lua", "pair " + K380)
        check(line(r"deskbar: digits to type on " + K380, mark) is not None,
              "the Deskbar did not hear the pairing:\n" + guest.seen[mark:][-800:])
        check(line(r"bluetooth: adding %s: passkey \d{6}, 0 typed" % K380, mark) is not None,
              "the window did not show the digits:\n" + guest.seen[mark:][-800:])
        picture("digits")
        check(line(r"bluetooth: adding %s: done" % K380, mark) is not None,
              "the window did not say the K380 was added:\n" + guest.seen[mark:][-800:])

        mark = len(guest.seen)
        launch("/Kosmos/Apps/machine.lua")
        check(line(r"machine: Bluetooth adapter, Keyboard K380 connected", mark) is not None,
              "This Machine has no card for the adapter with the K380:\n" + guest.seen[mark:][-800:])
        time.sleep(1)
        picture("machine")
    finally:
        guest.close()

    return fails, checks


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    work = scratch.directory("btapp")
    disk = os.path.join(work, "disk.img")

    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "32"],
                   check=True, capture_output=True, cwd=ROOT)

    import run_screenshot as R
    import run_writeapp as WA

    R.extra_args(image, ["-device", "qemu-xhci,id=usb0"])

    fails, checks = [], 0

    def check(ok, what):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what)

    args = R.X86_ARGS
    more, more_checks = elsewhere(image)
    R.X86_ARGS = args
    fails.extend(more)
    checks += more_checks

    guest = WA.with_disk(image, disk)

    def said(prefix, since, seconds=30):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()
            at = guest.seen.find(prefix, since)

            if at >= 0 and "\n" in guest.seen[at + len(prefix):]:
                return guest.seen[at + len(prefix):].split("\n", 1)[0].strip()

            time.sleep(0.2)

        return None

    def at_of(text):
        m = re.search(r"at (\d+),(\d+)", text or "")
        return (int(m.group(1)), int(m.group(2))) if m else None

    try:
        guest.wait_for("kosmos> ", "a prompt")
        # On one processor the prompt can come before the driver is up.
        guest.wait_for("bluetooth: simulated", "the simulated adapter")

        mark = len(guest.seen)
        guest.type("wm bluetooth")
        window = said("wm: window Bluetooth at ", mark, 90)
        opened = said("bluetooth: simulated", mark, 60) or said("bluetooth: ", mark, 5)

        if window is None:
            print("FAIL: Bluetooth did not open:\n" + guest.seen[mark:][-1500:])
            return 1

        wx, wy = (int(v) for v in re.match(r"(\d+),(\d+)", window).groups())
        check(opened is not None and "on; 0 paired" in opened,
              "the window did not name the adapter, on, nothing paired: %r" % opened)

        sw, sh, _ = R.parse_ppm(guest.screendump())

        def click(x, y):
            guest.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.15)
            guest.mouse_button(False)
            time.sleep(0.4)

        # Nearby: the K380 found while the window looks, with Add.
        add = at_of(said("bluetooth: Add for Keyboard K380 ", mark, 40))
        check(add is not None, "Nearby did not offer the K380:\n" + guest.seen[mark:][-1200:])

        if add is None:
            raise RuntimeError("no Add")

        # Add: the digits, typed by the K380, then added.
        mark = len(guest.seen)
        click(*add)
        check(said("bluetooth: adding keyboard " + K380, mark, 20) is not None,
              "Add did not begin adding the K380")
        # The digits to type: the stack's line. The simulated K380 types them
        # at once, faster than the sheet's quarter-second look, so the sheet
        # may go straight to done; a person is slower.
        passkey = said("bluetooth: pairing with %s: type " % K380, mark, 30)
        check(passkey is not None and re.match(r"\d{6} on the keyboard", passkey),
              "no digits to type: %r" % passkey)
        check(said("bluetooth: adding %s: done" % K380, mark, 40) is not None,
              "the sheet did not say the K380 was added:\n" + guest.seen[mark:][-1200:])
        done = at_of(said("bluetooth: the sheet's Done ", mark, 10))
        check(done is not None, "the sheet had no Done")

        mark = len(guest.seen)
        if done:
            click(*done)

        mine = said("bluetooth: my devices: Keyboard K380 connected", mark - 4000, 20)
        check(mine is not None, "My devices did not show the K380 connected:\n"
              + guest.seen[-1200:])
        row = at_of(mine)

        # Its menu, Forget..., and the question before it.
        if row:
            mark = len(guest.seen)
            click(*row)
            menu = at_of(said("bluetooth: %s's menu " % K380, mark, 10))
            rows = said("ui: Bluetooth's menu, rows of ", mark, 10)
            check(menu is not None and rows is not None, "the row's menu did not open")

            if menu and rows:
                rh = int(re.match(r"\d+", rows).group(0))
                # Forget... is the second row.
                click(menu[0] + 40, menu[1] + 2 + rh + rh // 2)
                forget = at_of(said("bluetooth: the sheet's Forget ", mark, 10))
                check(forget is not None, "Forget... did not ask first")

                if forget:
                    mark = len(guest.seen)
                    click(*forget)
                    check(said("bluetooth: forgot " + K380, mark, 20) is not None,
                          "Forget did not forget the K380")
                    check(said("bluetooth: my devices: none", mark, 20) is not None,
                          "My devices still had the K380 after Forget")
                    check(said("bluetooth: %s: removed its key from the keyring" % K380,
                               mark, 20) is not None,
                          "the keyring did not lose the K380's key:\n"
                          + guest.seen[mark:][-1200:])

        # The switch: off - every link ended - and on again.
        switch = at_of(said("bluetooth: the switch ", 0, 5))
        check(switch is not None, "the switch's place was not said")

        if switch:
            mark = len(guest.seen)
            click(*switch)
            check(said("bluetooth: turned off", mark, 10) is not None
                  and said("bluetooth: turned off; every link ended", mark, 10) is not None,
                  "the switch did not turn Bluetooth off:\n" + guest.seen[mark:][-800:])
            mark = len(guest.seen)
            click(*switch)
            check(said("bluetooth: turned on", mark, 10) is not None,
                  "the switch did not turn Bluetooth on again")

        check("Lua error" not in guest.seen and "attempt to" not in guest.seen,
              "the app raised an error:\n" + guest.seen[-1500:])
    except RuntimeError:
        pass
    finally:
        with open(os.path.join(ROOT, "build", "btapp-guest.log"), "w") as f:
            f.write(guest.seen)
        guest.close()

    if fails:
        for f in fails:
            print("btapp: FAIL: " + f)
        print("btapp: the guest's output is in " + os.path.join(ROOT, "build", "btapp-guest.log"))
        print("FAIL: %d of %d checks on the Bluetooth app" % (len(fails), checks))
        return 1

    print("PASS: %d checks on the Bluetooth app (the K380 added with its digits, "
          "shown connected, forgotten after a question; Bluetooth off and on; a pairing begun "
          "by a script shown with its digits, the Deskbar's sign and This Machine's card)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

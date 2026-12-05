#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Wi-Fi, end to end (`docs/wifi.md`, W3, W4 and W6).

QEMU has no Wi-Fi card, so this boots with `opt/kosmos/wifi=simulated`,
which starts `wifid` with `wifisim` where a radio would be, and with no
network card at all (`-nic none`), so the radio is the stack's only wire.
The station, the supplicant, the Crypto Kit, the stack and the programs are
the real ones; only the air is pretended.

- **the station starts**: `wifid` says its simulated radio and that
  `/Devices/wifi` answers;
- **a scan**, through `wifi scan` and `wifi.lua`: wifisim's three BSSs -
  `Kosmos Open` on channel 1, `Kosmos WPA2` on 6 and again, weaker, on 11 -
  each with its security;
- **an open join**, and leaving it;
- **a wrong password**, which the access point answers by never sending
  message 3 and then sending the station away: `wifi` says "wrong
  password", and that is the control for the join after it;
- **a WPA2 join** with `kosmos-wifi`, on channel 6 because it is the
  stronger of the two of that name;
- **the network over it**: the stack takes the radio as its wire, DHCP
  hands out 10.77.0.2 with 10.77.0.1 as router, a ping is answered and
  `fetch` reads wifisim's page over TCP - every data frame sealed and
  opened with CCMP on the way.

Usage: run_wifi.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

SCANNED = [
    ("Kosmos Open", "open", 1),
    ("Kosmos WPA2", "WPA2", 6),
    ("Kosmos WPA2", "WPA2", 11),
]


def main():
    import run_screenshot as R

    R.extra_args(IMAGE, ["-nic", "none",
                         "-fw_cfg", "name=opt/kosmos/wifi,string=simulated"])
    guest = R.Guest(IMAGE, 120)
    failed = []
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def run(line, until, seconds=30):
        at = len(guest.seen)
        guest.type(line)
        end = time.monotonic() + seconds

        while time.monotonic() < end and until not in guest.seen[at:]:
            time.sleep(0.2)
            guest._read_available()

        return guest.seen[at:]

    try:
        guest.wait_for("kosmos> ", "reached a prompt")

        said = run("log wifid", "kosmos> ")
        check("wifid: a simulated radio" in guest.seen
              and "/Devices/wifi answers" in guest.seen,
              "wifid did not say its radio:\n" + said[-800:])
        check("no Wi-Fi station" not in guest.seen,
              "init could not start the station")

        said = run("wifi scan", "networks heard")
        for name, security, channel in SCANNED:
            check(re.search(r"wifi:   %s\s+%s\s+channel %d " % (
                re.escape(name), security, channel), said),
                "the scan did not hear %s (%s) on channel %d:\n%s" % (
                    name, security, channel, said[-900:]))
        check("wifi: 3 networks heard" in said,
              "the scan did not end with three networks:\n" + said[-600:])

        said = run('wifi join "Kosmos Open"', "kosmos> ", 40)
        check("wifi: joined Kosmos Open, open, channel 1" in said,
              "the open network was not joined:\n" + said[-800:])
        said = run("wifi leave", "kosmos> ")
        check("wifi: not joined: left" in said,
              "leaving did not say so:\n" + said[-600:])

        # The control: the same join with the wrong password fails, and says
        # why, so the join after it is proved by the passphrase.
        said = run('wifi join "Kosmos WPA2" not-the-password', "kosmos> ", 40)
        check("wifi: not joined: wrong password" in said,
              "a wrong password was not called that:\n" + said[-800:])

        said = run('wifi join "Kosmos WPA2" kosmos-wifi', "kosmos> ", 40)
        check("wifi: joined Kosmos WPA2, WPA2, channel 6" in said,
              "WPA2 was not joined on the stronger channel:\n" + said[-800:])

        # The stack takes the radio and asks DHCP through it.
        end = time.monotonic() + 30
        lease = "net: an address from DHCP: 10.77.0.2 mask 255.255.255.0, router 10.77.0.1"
        while time.monotonic() < end and lease not in guest.seen:
            time.sleep(0.3)
            guest._read_available()
        check("wifid: the network stack has the radio" in guest.seen,
              "the stack never attached to the radio:\n" + guest.seen[-1200:])
        check(lease in guest.seen,
              "no lease over Wi-Fi:\n" + guest.seen[-1200:])

        said = run("ping 10.77.0.1 2", "kosmos> ", 40)
        check(re.search(r"10\.77\.0\.1", said) and "timed out" not in said
              and "no answer" not in said,
              "the router did not answer a ping:\n" + said[-600:])

        said = run("fetch http://10.77.0.1/", "kosmos> ", 40)
        check("Hello from Kosmos Wi-Fi" in said,
              "the page did not come over Wi-Fi:\n" + said[-800:])

        said = run("wifi", "kosmos> ")
        check("wifi: joined Kosmos WPA2" in said,
              "the station did not stay joined:\n" + said[-400:])

        # The radio off and on (`docs/quicksettings.md` Q2): off leaves the
        # network and says so, a join is refused while it is off, and on
        # again it joins as before.
        said = run("wifi off", "kosmos> ")
        check("wifi: the radio is off" in said and "wifid: the radio off" in guest.seen,
              "the radio did not turn off:\n" + said[-400:])
        said = run('wifi join "Kosmos Open"', "kosmos> ")
        check("wifi: Wi-Fi is turned off" in said,
              "a join was not refused with the radio off:\n" + said[-400:])
        said = run("wifi on", "kosmos> ")
        check("wifid: the radio on" in guest.seen and "the radio is off" not in said,
              "the radio did not turn on again:\n" + said[-400:])
        said = run('wifi join "Kosmos Open"', "kosmos> ", 40)
        check("wifi: joined Kosmos Open, open, channel 1" in said,
              "the radio on again did not join:\n" + said[-800:])

        # W1: the dongles' firmware is in the image, where their driver
        # reads it (`user/drivers/firmware.c`), at the sizes vendored.
        said = run('print("fw " .. #sys.asset("firmware/rtlwifi/rtl8188eufw.bin") '
                   '.. " " .. #sys.asset("firmware/rtlwifi/rtl8192fufw.bin"))',
                   "kosmos> ")
        check("fw 15262 31136" in said,
              "the image does not carry Realtek's firmware:\n" + said[-400:])
    finally:
        guest.close()

    if failed:
        for f in failed:
            print("wifi: FAIL: " + f)
        print("FAIL: %d of %d checks on Wi-Fi" % (len(failed), checks))
        return 1

    cable_failed, cable_checks = cable()

    if cable_failed:
        for f in cable_failed:
            print("wifi: FAIL: with a cable: " + f)
        print("FAIL: %d of %d checks on Wi-Fi" % (len(cable_failed),
                                                  checks + cable_checks))
        return 1

    print("PASS: %d checks on Wi-Fi, on x86-64 (wifisim scanned, an open "
          "join, a wrong password refused, WPA2 joined, a lease, a ping and "
          "a page over it; a cable unplugged handing over to the radio and "
          "plugged in taking it back)" % (checks + cable_checks))
    return 0


def cable():
    """W2's first half: a cable and a radio, one link at a time.

    An Intel card on the PCI bus, whose cable QEMU unplugs and plugs back in
    (`set_link`), beside the simulated radio. With the cable in, the stack
    has the card and QEMU's address. Pulled out, nothing moves while the
    radio has joined nothing; joined, the stack moves to the radio, asks
    DHCP there and fetches the page. Plugged back in, it moves back and asks
    again. The `link` word in each ring (`ethring.h`) is what it reads.
    """
    import run_screenshot as R

    # Appended to the first boot's: no virtio card, the radio, and this one.
    R.extra_args(IMAGE, ["-netdev", "user,id=n0",
                         "-device", "e1000e,netdev=n0,id=card"])
    guest = R.Guest(IMAGE, 120)
    failed = []
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def until(text, start, seconds=30):
        end = time.monotonic() + seconds
        while time.monotonic() < end and text not in guest.seen[start:]:
            time.sleep(0.3)
            guest._read_available()
        return text in guest.seen[start:]

    def run(line, upto, seconds=30):
        at = len(guest.seen)
        guest.type(line)
        until(upto, at, seconds)
        return guest.seen[at:]

    wired = "net: an address from DHCP: 10.0.2.15"
    radio = "net: an address from DHCP: 10.77.0.2"
    moved = re.compile(r"net: frames go through wire \d now; wire \d carries nothing")

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        check(until(wired, 0), "the card gave no lease with its cable in:\n"
              + guest.seen[-1200:])
        check("wifid: the network stack has the radio" in guest.seen,
              "the stack did not hold the radio beside the card:\n"
              + guest.seen[-1200:])

        # Pulled out: the radio has joined nothing, so nothing moves.
        at = len(guest.seen)
        guest._qmp("set_link", {"name": "card", "up": False})
        check(until("e1000: its link is down", at, 15),
              "the card did not see its cable go:\n" + guest.seen[at:][-800:])
        said = run('wifi join "Kosmos WPA2" kosmos-wifi', "kosmos> ", 40)
        check("wifi: joined Kosmos WPA2, WPA2, channel 6" in said,
              "WPA2 was not joined:\n" + said[-800:])
        check(until(radio, at), "the stack did not move to the radio and "
              "ask there:\n" + guest.seen[at:][-1200:])
        check(moved.search(guest.seen[at:]),
              "the move was not said:\n" + guest.seen[at:][-800:])
        said = run("fetch http://10.77.0.1/", "kosmos> ", 40)
        check("Hello from Kosmos Wi-Fi" in said,
              "the page did not come over the radio:\n" + said[-800:])

        # Plugged back in: the cable is first, and the stack goes back.
        at = len(guest.seen)
        guest._qmp("set_link", {"name": "card", "up": True})
        check(until(wired, at, 40), "the stack did not move back to the "
              "cable:\n" + guest.seen[at:][-1200:])
        check(moved.search(guest.seen[at:]),
              "the move back was not said:\n" + guest.seen[at:][-800:])
    finally:
        guest.close()

    return failed, checks


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Firewall window (`docs/firewall.md`, `docs/firewall.html`).

The machine is on `run_firewall.py`'s wire, with the desktop up, and the Web
server turned on once the network is known. A probe started with the desktop
(`firewallwin_probe.lua`) uses each control by its name, and at each step
this knocks from the wire to see that the firewall did it. A screenshot of each page is left in SHOTS when given.

Usage: run_firewallwin.py IMAGE [SHOTS]
"""

import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

WORK = scratch.directory("firewallwin")
DISK = os.path.join(WORK, "disk.img")


def kfs(*words):
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua")]
                   + list(words), check=True, capture_output=True, cwd=ROOT)


# The disk is made before the harness reads KOSMOS_DISK. The desktop starts
# the probe, as it does a person's own startup item.
with open(os.path.join(WORK, "startup"), "w") as f:
    f.write('-- kosmos: table\n{ items = { "/Home/firewallwin_probe.lua" } }\n')
kfs("create", DISK, "32")
kfs("put", DISK, os.path.join(HERE, "firewallwin_probe.lua"), "/Home/firewallwin_probe.lua")
kfs("put", DISK, f.name, "/Home/Preferences/startup")
os.environ["KOSMOS_DISK"] = DISK

import run_firewall as F                                    # noqa: E402

NEAR, OTHER = F.NEAR, bytes([10, 9, 0, 9])


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    shots = sys.argv[2] if len(sys.argv) > 2 else None
    wire, guest = F.start(image, [])
    c = F.Checks(wire, guest)
    check = c.check
    sport = 4000

    def met(src):
        """Whether a connection to the Web server from `src` is answered."""
        nonlocal sport
        sport += 1
        return c.knock(src, sport, 80, 1) is not None

    def at(step, near=None, name=None):
        """The probe at `step`: whether the neighbour is let in, and a picture."""
        guest.wait_for("fwwin: at " + step, step)
        if shots:
            with open(os.path.join(shots, (name or step) + ".ppm"), "wb") as f:
                f.write(guest.screendump())
        if near is not None:
            check(met(NEAR) == near, "at %s a neighbour %s" % (step, "did not get in" if near else "got in"))

    try:
        guest.wait_for("kosmos>", "the prompt")
        c.address()
        guest.wait_for("firewall: a new network, treated as Public", "the network met")
        guest.type("httpd &")
        guest.wait_for("httpd: ", "the Web server answering")
        guest.type("wm Astra.desktop")
        wire.arp(NEAR)
        wire.arp(OTHER)

        at("public", False)
        at("home", True)
        at("activity")
        at("incoming", True)
        at("nobody", False)
        at("sheet")
        at("chosen", True)
        check(not met(OTHER), "a computer not chosen got in")
        at("blocked", False)
        at("unblocked", True)
        at("cut", False)
        at("back", True)

        mark = guest.seen.find("fwwin: at back")
        at("prompt", False)
        check("firewall: overview, on, Public" in guest.seen[mark:],
              "the window did not follow a change made at the prompt")
        for app in ("Network", "Preferences", "Servers"):
            at(app)
        guest.wait_for("fwwin: over", "the probe's end")
        guest.wait_for("firewall: incoming", "the Firewall window from Servers",
                       since=guest.seen.find("fwwin: at Servers"))
    except Exception as e:                      # noqa: BLE001 - said below
        check(False, "the machine stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    for line in seen.splitlines():
        if "fwwin: FAIL" in line:
            check(False, "the probe said " + line.strip())

    check(" died: " not in seen and "stack traceback" not in seen, "something died")

    if c.fails:
        print("FAIL: %d of %d checks on the Firewall window:" % (len(c.fails), c.count))
        for f in c.fails:
            print("  " + f)
        print("--- the guest said ---")
        print(seen[-9000:])
        return 1

    print("PASS: %d checks on the Firewall window (Public and Home, nobody, chosen computers, "
          "an address blocked and let in, everything disconnected, and the prompt followed)." % c.count)
    return 0


if __name__ == "__main__":
    sys.exit(main())

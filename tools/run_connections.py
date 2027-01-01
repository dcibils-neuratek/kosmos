#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Network's Connections page: every adapter, the one in use, and the order
they are used in (`docs/netadapters.html`).

A PC with an Intel e1000e and the simulated Wi-Fi radio. QEMU pulls the cable
out and puts it back while a program on the machine reads the page:

- C1: both on. The cable is in use, and Wi-Fi is joined and ready.
- C2: the cable out. Wi-Fi is in use, the page says when the cable went, one
  notification says why, and the bar draws Wi-Fi's arcs in the port's place.
- C3: the cable back. It is in use again.
- C4: Wi-Fi dragged above the cable with the pointer. It is in use although the
  cable works, the order is kept, and dragged back the cable is in use again.

Usage: run_connections.py IMAGE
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

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
SHOT = os.path.join(ROOT, "build", "x86_64", "kosmos-connections.ppm")

DISK = scratch.path("connections-disk.img")
subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                "create", DISK, "32"], check=True, capture_output=True, cwd=ROOT)
os.environ["KOSMOS_DISK"] = DISK

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import run_wifi as W                                        # noqa: E402

BODY = W.WPRELUDE + r'''
local net = app("Network")
if not net then print("WF FAIL Network is not open") return end

local function page(words, seconds)
  return until_(seconds or 40, function()
    local t = net:read("Connections") or ""
    return t:find(words, 1, true) and t
  end)
end

local function now(what, words, seconds)
  local t = page(words, seconds)

  try(what, t, net:read("Connections"))
  show(what, t)
  return t
end

now("alone", "1 Built-in Ethernet | 10.0.2.15")
local wifi = use("/Kosmos/Libraries/wifi.lua")
try("asked to join", wifi.connect("Kosmos Open", "open"))
now("C1", "Ready")
print("CX out")
now("C2", "You are online through Wi-Fi.")
print("CX in")
now("C3", "You are online through the cable.")

print("CX drag")
now("C4", "1 Wi-Fi")
now("C4 used", "You are online through Wi-Fi.")
try("kept", until_(10, function()
  return use("/Kosmos/Libraries/prefs.lua").read("network").order == "wifi ethernet usb"
end), use("/Kosmos/Libraries/prefs.lua").read("network").order)
print("CX back")
now("C4 back", "You are online through the cable.")
print("CX done")
'''


def main():
    telnet, web = scratch.port(), scratch.port()
    saved = R.X86_ARGS
    R.X86_ARGS = saved + [
        "-netdev", "user,id=net0,hostfwd=tcp::%d-:23,hostfwd=tcp::%d-:8080" % (telnet, web),
        "-device", "e1000e,netdev=net0",
        "-fw_cfg", "name=opt/kosmos/telnetd,string=23",
        "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop",
        "-fw_cfg", "name=opt/kosmos/wifi,string=simulated",
        "-fw_cfg", "name=opt/kosmos/doortest,string=all",
    ]

    try:
        guest = R.Guest(IMAGE, 150)
    finally:
        R.X86_ARGS = saved

    failed, checks = [], 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def monitor(line):
        guest._connect_monitor()
        guest._drain_monitor()
        guest.monitor.sendall((line + "\n").encode())
        time.sleep(0.2)

    def wait(word, seconds=60):
        """The machine's program at `word`. What it said since is the caller's."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            guest._read_available()
            if re.search(r"^CX %s\r?$" % word, guest.seen, re.M):
                return True
            if "CX done" in guest.seen:
                return False
            time.sleep(0.1)
        return False

    def drag(first, last, still=0.0):
        """One row onto another, held `still` seconds before it moves."""
        at = re.findall(r"wm: window Network at (\d+),(\d+) (\d+)x(\d+)", guest.seen)
        rows = re.findall(r"network: connections rows at (\d+),(\d+), (\d+) each", guest.seen)
        if not at or not rows:
            return False
        wx, wy = int(at[-1][0]), int(at[-1][1])
        x, y, each = (int(v) for v in rows[-1])
        w, h, _ = R.parse_ppm(guest.screendump())
        places = [(wx + x + 150, wy + y + each * i + each // 2) for i in range(2)]
        a, b = places[first], places[last]
        guest.mouse_to(*R._to_tablet(a[0], a[1], w, h))
        time.sleep(0.2)
        guest.mouse_button(True)
        time.sleep(still)
        for i in range(1, 9):
            guest.mouse_to(*R._to_tablet(a[0], a[1] + (b[1] - a[1]) * i // 8, w, h))
            time.sleep(0.08)
        guest.mouse_button(False)
        return True

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(BODY.encode(), "/Home/connections-step.lua")
        session.put(b'fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/network.lua" })\n'
                    b'fs.send("/Running/wm", { type = "launch", program = "/Home/connections-step.lua" })\n',
                    "/Temporary/open.lua")
        session.run("/Temporary/open.lua")

        check(wait("out"), "Wi-Fi was never ready beside the cable")
        check("open on connections" in guest.seen, "Network did not open on Connections")
        with open(SHOT, "wb") as f:
            f.write(guest.screendump())
        mark = len(guest.seen)
        monitor("set_link net0 off")
        check(wait("in"), "Wi-Fi did not take over")
        time.sleep(1.5)
        guest._read_available()
        said = guest.seen[mark:]
        check(said.count("deskbar: Using Wi-Fi: the cable disconnected") == 1,
              "the bar did not say once that the cable was unplugged")
        check(re.search(r"deskbar: network wifi-\d", said), "the bar did not draw Wi-Fi's arcs")
        check(re.search(r"The cable disconnected at \d", said), "the page did not say when the cable went")
        with open(SHOT.replace(".ppm", "-out.ppm"), "wb") as f:
            f.write(guest.screendump())

        mark = len(guest.seen)
        monitor("set_link net0 on")
        check(wait("drag"), "the cable was not used again")
        check("Using " not in guest.seen[mark:].replace("Using Wi-Fi: the cable was", ""),
              "going back to the cable was notified")
        check(drag(0, 1), "the rows were not said")
        check(wait("back"), "Wi-Fi dragged first was not used")
        check("net: frames go through wire" in guest.seen[mark:] and "comes after it" in guest.seen[mark:],
              "the network stack did not say why it moved")
        with open(SHOT.replace(".ppm", "-order.ppm"), "wb") as f:
            f.write(guest.screendump())
        # Longer than the page takes to look again.
        check(drag(0, 1, 2.5), "the rows were not said again")
        check(wait("done"), "the machine's program did not finish")
        check("Lua error" not in guest.seen and "stack traceback" not in guest.seen, "a program failed")
    except Exception as e:                                  # noqa: BLE001 - said below
        failed.append(str(e)[:600])
    finally:
        guest._read_available()
        guest.close()

    failed += [l.strip() for l in guest.seen.splitlines() if l.startswith("WF FAIL")]

    if failed:
        for f in failed:
            print("connections: FAIL: " + f)
        print("\n".join(l for l in guest.seen.splitlines()
                        if re.match(r"(CX|WF|net:|network:|deskbar: network|wifid:|deskbar: Using)", l))[-5000:])
        print("FAIL: Network's Connections page")
        return 1

    print("PASS: %d checks on Network's Connections page: the cable and Wi-Fi, one in use; the cable out "
          "and back; and the order dragged, kept and used" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

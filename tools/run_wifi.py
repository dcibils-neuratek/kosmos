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
- **the Intel driver's init sequence** (W8c), with `opt/kosmos/iwx=simulated`
  putting `iwxsim` where the AX201 would be: `log iwx` names the bands,
  the channels, the antennas, the country and the MAC address; and its
  scan (W8d), wifisim's three networks heard through `iwxsim`'s RX_MPDU
  packets, each with its channel, security and signal;
- **a scan**, through `wifi scan` and `wifi.lua`: wifisim's three BSSs -
  `Kosmos Open` on channel 1, `Kosmos WPA2` on 6 and again, weaker, on 36 -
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

**`--intel` is the Intel radio's door** (`docs/wifi.md` W8e): a boot with
`opt/kosmos/wifi=intel` and `opt/kosmos/iwx=simulated`, so `wifid` drives
the AX201's driver through `wifiring.h` as it drives a Realtek dongle's.
`wifid` names the radio by its ids and address, `iwx` says the station
attached, and `wifi scan` hears wifisim's three networks through the
driver's one-channel firmware scans. `wifi join` then tells the firmware
the network (W8f1): its authentication frame names the BSSID, and `iwx`
adds the PHY and MAC contexts, the binding, the station and the session.
The frame itself goes out with W8f2, so the join ends without an answer
and the firmware is told to forget the network.

**`--window` is the person's side** (`docs/wifi.md` W9a, drawn in
`docs/wifi.html`), on a boot of the desktop with Telnet and the simulated
radio, the windows driven by their controls' names through
`automate.lua` and the Deskbar's arcs pressed with QEMU's pointer:

  N1. **Network's Wi-Fi page** opened by its word: the three BSSs heard,
      shown as two networks, each with its line and the lock on WPA2's.
  N2. **The open network joined** from its row's Join, and remembered.
  N3. **A wrong password refused, with its reason**: Join on `Kosmos WPA2`
      opens the password sheet; the wrong one comes back to the sheet
      with "Wrong password. Check it and try again." over the field.
  N4. **WPA2 joined** with the right one, and remembered with its password.
  N5. **The password in the keyring**: the page says it is kept, and
      Passwords, through the keyring's own `manage` door, lists it.
  N6. **Forget**: the page's Forget this network leaves it and takes the
      entry out of the keyring; Passwords no longer lists it.
  N7. **The arcs' list**: the Deskbar draws the arcs; a press on them opens
      quick settings' Wi-Fi list, which joins the open network from its
      row, and sends `Kosmos WPA2`, forgotten, to Network's password sheet.

N2, N4, N5 and N6's keyring halves need the keyring's `wifi` door (W9a's
shared change); without it the windows join and say they could not
remember.

**`--both` is two radios** (`docs/wifi.md`, *Every radio*): the same with
`opt/kosmos/wifi=intel+usb`, what a machine with an Intel card is given
with no word, so `wifid` holds the USB driver's door and the Intel
driver's. QEMU has no dongle, so the USB radio never says it is ready,
and the station has to take the Intel one by itself.

**`--signin` is a cafe's sign-in page** (W9): see `signin_main`.

**`--restarts` is the Intel driver and the station ended** and started
again by init (`docs/restart.md`, step 4): see `restarts_main`.

**`--stops` is the Intel radio whose firmware stops** while a network is
joined.

Usage: run_wifi.py IMAGE [--intel | --stops | --both | --window | --signin]
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch  # noqa: E402
IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

SCANNED = [
    ("Kosmos Open", "open", 1),
    ("Kosmos WPA2", "WPA2", 6),
    ("Kosmos WPA2", "WPA2", 36),
]


def main():
    import run_screenshot as R

    R.extra_args(IMAGE, ["-nic", "none",
                         "-fw_cfg", "name=opt/kosmos/wifi,string=simulated",
                         "-fw_cfg", "name=opt/kosmos/iwx,string=simulated"])
    guest = R.Guest(IMAGE, 120)
    failed = []
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def run(line, until, seconds=30):
        # `until` counts from the line's own echo: the command before may
        # still owe its prompt.
        at = len(guest.seen)
        guest.type(line)
        end = time.monotonic() + seconds

        while (time.monotonic() < end
               and until not in guest.seen[at:].partition(line)[2]):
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

        # The Intel driver's init sequence against iwxsim (W8c, W8g).
        said = run("log iwx", "kosmos> ")
        check("iwx: ready, 2.4 and 5 GHz, 11ax, 48 channels, 2 antennas, "
              "country US" in said
              and "iwx: MAC address 02:4b:4f:53:4d:53" in said,
              "the Intel driver did not finish its init sequence:\n" + said[-800:])
        for heard in ("iwx: channel 1: Kosmos Open 02:4b:4f:53:57:01 open -48 dBm",
                      "iwx: channel 6: Kosmos WPA2 02:4b:4f:53:57:02 WPA2 -52 dBm",
                      "iwx: channel 36: Kosmos WPA2 02:4b:4f:53:57:03 WPA2 -71 dBm",
                      "iwx: scan complete, 3 networks from 3 beacons"):
            check(heard in said, "the Intel driver's scan did not say %r:\n%s" % (heard, said[-800:]))

        said = run("wifi scan", "networks heard")
        for name, security, channel in SCANNED:
            band = "2.4 GHz" if channel <= 14 else "5 GHz"
            check(re.search(r"wifi:   %s\s+%s\s+channel %d\s+%s " % (
                re.escape(name), security, channel, re.escape(band)), said),
                "the scan did not hear %s (%s) on channel %d, %s:\n%s" % (
                    name, security, channel, band, said[-900:]))
        check("wifi: 3 networks heard" in said,
              "the scan did not end with three networks:\n" + said[-600:])

        said = run('wifi join "Kosmos Open"', "kosmos> ", 40)
        check("wifi: joined Kosmos Open, open, channel 1" in said,
              "the open network was not joined:\n" + said[-800:])
        # Its speed is a data frame's, so the first may be a moment later.
        end = time.monotonic() + 20
        while "dBm, 54 Mb/s" not in said and time.monotonic() < end:
            time.sleep(1)
            said = run("wifi", "kosmos> ")
        check("dBm, 54 Mb/s" in said, "the network's speed was not said:\n" + said[-400:])
        said = run("wifi leave", "kosmos> ")
        check("wifi: not joined: left" in said,
              "leaving did not say so:\n" + said[-600:])

        # The control: the same join with the wrong password fails, and says
        # why, so the join after it is proved by the passphrase.
        said = run('wifi join "Kosmos WPA2" not-the-password', "kosmos> ", 40)
        check("wifi: not joined: wrong password" in said,
              "a wrong password was not called that:\n" + said[-800:])

        said = run('wifi join "Kosmos WPA2" kosmos-wifi', "kosmos> ", 40)
        check("wifi: joined Kosmos WPA2, WPA2, channel 6, 2.4 GHz" in said,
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
        check("bytes from 10.77.0.1:" in said,
              "the router did not answer a ping:\n" + said[-600:])

        said = run("fetch http://10.77.0.1/", "kosmos> ", 40)
        check("Hello from Kosmos Wi-Fi" in said,
              "the page did not come over Wi-Fi:\n" + said[-800:])

        said = run("wifi", "kosmos> ")
        check("wifi: joined Kosmos WPA2" in said,
              "the station did not stay joined:\n" + said[-400:])

        # A join to the same network after a drop asks DHCP again, since
        # another router may answer for that name now.
        mark = len(guest.seen)
        run("wifi leave", "kosmos> ")
        run('wifi join "Kosmos WPA2" kosmos-wifi', "kosmos> ", 40)
        end = time.monotonic() + 30
        while time.monotonic() < end and lease not in guest.seen[mark:]:
            time.sleep(0.3)
            guest._read_available()
        check("net: the radio joined its network again; asking DHCP" in guest.seen[mark:]
              and lease in guest.seen[mark:],
              "a join to the same network after leaving did not ask DHCP again:\n"
              + guest.seen[mark:][-1200:])

        # The radio off and on (`docs/quicksettings.md` Q2): off leaves the
        # network and says so, a join is refused while it is off, and on
        # again it joins as before.
        said = run("wifi off", "kosmos> ")
        check("wifi: the radio is off" in said and "wifid: the radio off" in guest.seen,
              "the radio did not turn off:\n" + said[-400:])
        said = run('wifi join "Kosmos Open"', "kosmos> ")
        check("wifi: Wi-Fi is off" in said,
              "a join was not refused with the radio off:\n" + said[-400:])
        said = run("wifi on", "kosmos> ")
        check("wifid: the radio on" in guest.seen and "the radio is off" not in said,
              "the radio did not turn on again:\n" + said[-400:])
        said = run('wifi join "Kosmos Open"', "kosmos> ", 40)
        check("wifi: joined Kosmos Open, open, channel 1" in said,
              "the radio on again did not join:\n" + said[-800:])

        # Each network's own addresses (`netsettings.html`, Wi-Fi per
        # network): kept by the stack for a name, used while the radio is
        # joined to that network and never for another.
        def own(name, address):
            body = ("nil" if address is None else
                    "{ manual = true, address = string.char(%s), "
                    "netmask = string.char(255,255,255,0), gateway = string.char(10,77,0,1) }"
                    % address.replace(".", ","))
            return run('print("own " .. tostring(fs.net_ifconfig("/Network", "radio", %s, %s)))'
                       % (body, lua_string(name)), "kosmos> ")

        def address_becomes(want, seconds=20):
            got = ""
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                said = run('print("addr " .. use("/Kosmos/Libraries/ipv4.lua")'
                           '.text(fs.net_info("/Network").address))', "kosmos> ")
                found = re.findall(r"addr (\d+\.\d+\.\d+\.\d+|none)", said)
                got = found[-1] if found else said[-200:]
                if got == want:
                    break
                time.sleep(0.5)
            return got

        said = own("Kosmos WPA2", "10.77.0.40")
        check("own true" in said, "the stack did not take a network's settings:\n" + said[-400:])
        got = address_becomes("10.77.0.40", 3)
        check(got != "10.77.0.40",
              "another network's settings were used on Kosmos Open: " + got)

        said = own("Kosmos Open", "10.77.0.50")
        got = address_becomes("10.77.0.50")
        check(got == "10.77.0.50",
              "the joined network's own address was not applied at once: " + got)

        run("wifi leave", "kosmos> ")
        said = run('wifi join "Kosmos WPA2" kosmos-wifi', "kosmos> ", 40)
        got = address_becomes("10.77.0.40")
        check(got == "10.77.0.40",
              "joining a network did not use its own address: " + got)
        said = run("ping 10.77.0.1 2", "kosmos> ", 40)
        check("bytes from 10.77.0.1:" in said,
              "the router did not answer from a network's own address:\n" + said[-600:])

        own("Kosmos WPA2", None)
        own("Kosmos Open", None)
        got = address_becomes("10.77.0.2")
        check(got == "10.77.0.2",
              "forgetting a network's settings did not ask DHCP again: " + got)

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
          "a page over it; each network's own address; a cable unplugged handing over to the radio and "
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
    moved = re.compile(r"net: frames go through wire \d now; wire \d (?:carries nothing|comes after it)")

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


WPRELUDE = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local hz = (sys.info() or {}).tick_hz or 250

local function try(what, ok, no)
  print((ok and "WF ok " or "WF FAIL ") .. what .. (ok and "" or (": " .. tostring(no))))
  return ok
end

local function show(what, text)
  for line in (tostring(text or "") .. "\n"):gmatch("(.-)\n") do print("WFL " .. what .. " " .. line) end
end

local function until_(seconds, test)
  local deadline = sys.ticks() + seconds * counter_hz
  repeat
    local v = test()
    if v then return v end
    sys.sleep(math.max(1, hz // 10))
  until sys.ticks() > deadline
end

local function app(name)
  return until_(15, function() return (auto.app(name)) end)
end
'''

# The Network window, found, for the steps that drive it.
NETPART = r'''
local net = app("Network")
if not net then print("WF FAIL Network is not open") return end

local function has(words, seconds)
  return until_(seconds or 20, function()
    local t = net:read("Networks") or ""
    return t:find(words, 1, true) and t
  end)
end
'''


def window_main():
    """N1 to N7: the Network window's Wi-Fi page, its sheet, the keyring
    and the Deskbar's arcs, against wifisim."""
    import random
    import subprocess
    # The keyring keeps what Network remembers on /Home, so the machine has
    # a disk: without one every remembered network is "not remembered".
    disk = scratch.path("wifi-disk.img")
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    subprocess.run([os.path.join(root, "build", "host", "lua"),
                    os.path.join(root, "tools", "kfs.lua"), "create", disk, "32"],
                   check=True, capture_output=True, cwd=root)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R
    import run_servers as S

    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(IMAGE, telnet, web,
                   extra=["-fw_cfg", "name=opt/kosmos/wifi,string=simulated",
                          "-fw_cfg", "name=opt/kosmos/doortest,string=all"])
    session = None
    failed, checks, said = [], 0, {}

    def check(ok, complaint, detail=""):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint + ((":\n" + detail[-1500:]) if detail else ""))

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

    def step(name, body, needs_network=True):
        """`body` after the prelude on the machine; {what: [lines]}."""
        script = WPRELUDE + (NETPART if needs_network else "") + body
        session.put(script.encode(), "/Temporary/wifi-step.lua")
        text = session.run("/Temporary/wifi-step.lua").decode(errors="replace").replace("\r", "")
        bad = [l for l in text.splitlines() if l.startswith("WF FAIL")]
        check(not bad, "%s: %s" % (name, "; ".join(bad)), text)
        out = {}
        for l in text.splitlines():
            if l.startswith("WFL "):
                what, _, rest = l[4:].partition(" ")
                out.setdefault(what, []).append(rest)
        said[name] = out
        return out

    def launch(program, argument=None):
        body = 'local r = fs.send("/Running/wm", { type = "launch", program = %s%s })\n' % (
            lua_string(program), (", args = " + lua_string(argument)) if argument else "")
        session.put(body.encode(), "/Temporary/wifi-open.lua")
        session.run("/Temporary/wifi-open.lua")

    def passwords_list(mark):
        launch("/Kosmos/Apps/passwords.lua")
        m = line(r"passwords: sorted by last changed: ([^\r\n]*)\r?\n", mark, 30)
        return m.group(1) if m else None

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        # N1. The page, by its word, and what it heard.
        mark = len(guest.seen)
        launch("/Kosmos/Apps/network.lua", "wifi")
        check(line(r"network: open on wifi,", mark), "Network did not open on its Wi-Fi page",
              guest.seen[mark:])
        # A page open before the radio's first scan ended says 0 first.
        heard = line(r"network: wifi heard ([1-9]\d*), (\d+) networks: ([^\r\n]*)\r?\n", mark, 40)
        check(heard and heard.group(1) == "3" and heard.group(2) == "2"
              and "Kosmos WPA2" in heard.group(3) and "Kosmos Open" in heard.group(3)
              # both at the top level (-48 and -52 dBm), so by name
              and heard.group(3).index("Kosmos Open") < heard.group(3).index("Kosmos WPA2"),
              "the page did not hear wifisim's three BSSs as two networks, strongest first",
              guest.seen[mark:])
        o = step("N1", 'show("page", has("Kosmos Open |"))\n')
        page = "\n".join(o.get("page", []))
        check("Kosmos WPA2 | WPA2 | channel 6, 2.4 GHz | strong | locked" in page,
              "Kosmos WPA2 is not shown on channel 6, strong, with its lock", page)
        check("Kosmos Open | Open: others nearby can read what you send | channel 1" in page
              and "Kosmos Open | Open: others nearby can read what you send | channel 1 | strong | locked"
              not in page, "Kosmos Open is not shown open, without a lock", page)

        # N2. The open network, from its row.
        mark = len(guest.seen)
        step("N2", 'try("join", net:press("button/Join Kosmos Open"))\n'
                   'show("page", has("joined: Kosmos Open"))\n')
        check(line(r"network: wifi joined Kosmos Open", mark, 40), "the open network was not joined",
              guest.seen[mark:])
        check(line(r"network: wifi remembered Kosmos Open", mark, 10),
              "the open network was not remembered", guest.seen[mark:])

        # N3. The sheet, and a wrong password sent back to it with the reason.
        mark = len(guest.seen)
        step("N3", 'try("join", net:press("button/Join Kosmos WPA2"))\n'
                   'try("sheet", until_(10, function() return net:find("field/Password") end))\n'
                   'try("typed", net:type("Password", "not-the-password"))\n'
                   'try("pressed", net:press("button/Join"))\n')
        check(line(r"network: wifi password sheet for Kosmos WPA2\r?\n", mark, 10),
              "Join on a locked network did not open the password sheet", guest.seen[mark:])
        check(line(r"network: wifi not joined Kosmos WPA2: Wrong password\. Check it and try again\.",
                   mark, 40), "a wrong password was not refused with its reason", guest.seen[mark:])
        check(line(r"network: wifi password sheet for Kosmos WPA2 - Wrong password\.", mark, 10),
              "the sheet did not come back with the reason over it", guest.seen[mark:])

        # N4. The right one.
        mark = len(guest.seen)
        o = step("N4", 'try("typed", net:type("Password", "kosmos-wifi"))\n'
                       'try("pressed", net:press("button/Join"))\n'
                       'show("page", has("joined: Kosmos WPA2 | Joined.", 40))\n')
        check(line(r"network: wifi joined Kosmos WPA2", mark, 40), "WPA2 was not joined",
              guest.seen[mark:])
        check(line(r"network: wifi remembered Kosmos WPA2, its password in the keyring", mark, 10),
              "WPA2's password was not kept", guest.seen[mark:])
        check("kosmos-wifi" not in guest.seen, "the password was printed")

        # N5. In the keyring: the page says so, and Passwords lists it.
        o = step("N5", 'show("page", has("password in the keyring"))\n')
        page = "\n".join(o.get("page", []))
        check("Speed: 54 Mb/s" in page, "the page does not say how fast it is joined", page)
        check("Security: WPA2, password in the keyring" in page
              and "Join when Kosmos starts: on" in page,
              "the page does not say the password is kept, joined at start", page)
        listed = passwords_list(len(guest.seen))
        check(listed is not None and "Kosmos WPA2" in listed,
              "Passwords does not list Kosmos WPA2", str(listed))

        # N6. Forget: left, and out of the keyring.
        mark = len(guest.seen)
        step("N6", 'try("forget", net:press("button/Forget this network"))\n'
                   'try("asked", until_(10, function() return net:find("button/Forget") end))\n'
                   'try("sure", net:press("button/Forget"))\n')
        check(line(r"network: wifi asks to forget Kosmos WPA2", mark, 10),
              "Forget did not ask first", guest.seen[mark:])
        check(line(r"network: wifi forgot Kosmos WPA2", mark, 20), "Forget did not forget",
              guest.seen[mark:])
        check(line(r"wifid: not joined: left|wifi leaving|network: wifi heard", mark, 20),
              "Forget did not leave the network", guest.seen[mark:])
        listed = passwords_list(len(guest.seen))
        check(listed is not None and "Kosmos WPA2" not in listed and "Kosmos Open" in listed,
              "Passwords still lists Kosmos WPA2 after Forget, or lost Kosmos Open", str(listed))

        # N7. The bar's one picture stays the port, since the cable is in
        # use. Pressed, it opens Connections. Quick settings' list sends a
        # forgotten network to Network's sheet and joins a remembered one.
        mark = len(guest.seen)
        step("N7", 'try("join", net:press("button/Join Kosmos Open"))\n')
        check(line(r"network: wifi joined Kosmos Open", mark, 40), "the open network was not joined again",
              guest.seen[mark:])
        check("deskbar: network wifi-" not in guest.seen[mark:],
              "the Deskbar drew Wi-Fi's arcs with the cable in use", guest.seen[mark:])
        bars = re.findall(r"wm: window Deskbar(?: strip)? at (\d+),(\d+) (\d+)x(\d+)", guest.seen)
        at = re.findall(r"deskbar: the network at (\d+)", guest.seen)
        width, height, _ = R.parse_ppm(guest.screendump())
        check(bars and at, "the Deskbar did not say where the network's picture is")

        if bars and at:
            bx, by, _, bh = (int(v) for v in bars[-1])
            mark = len(guest.seen)
            guest.mouse_to(*R._to_tablet(bx + int(at[-1]) + 9, by + bh // 2, width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)
            check(line(r"deskbar: the connections asked for", mark, 10)
                  and line(r"network: open on connections", mark, 30),
                  "a press on the network's picture did not open Connections", guest.seen[mark:])
            mark = len(guest.seen)
            launch("/Kosmos/Apps/quick.lua", "wifi")
            check(line(r"quick: the Wi-Fi list at ", mark, 30), "the Wi-Fi list did not open",
                  guest.seen[mark:])
            check(line(r"quick: wifi heard 2: ", mark, 30), "the Wi-Fi list did not list the networks",
                  guest.seen[mark:])

            mark = len(guest.seen)
            step("N7a", 'local q = app("Quick Settings")\n'
                        'if not q then print("WF FAIL the list is not open") return end\n'
                        'try("wpa2", q:press("button/Kosmos WPA2"))\n', needs_network=False)
            check(line(r"quick: wifi Kosmos WPA2 needs its password, asked in Network", mark, 10),
                  "a forgotten WPA2 network was not sent to Network", guest.seen[mark:])
            check(line(r"network: wifi password sheet for Kosmos WPA2", mark, 40),
                  "Network did not open the password sheet for it", guest.seen[mark:])

        # Left, then the list joins the remembered open network from its row.
        step("N7b", 'try("left", use("/Kosmos/Libraries/wifi.lua").leave())\n', needs_network=False)
        mark = len(guest.seen)
        launch("/Kosmos/Apps/quick.lua", "wifi")
        check(line(r"quick: wifi heard 2: ", mark, 30), "the list did not open by its word",
              guest.seen[mark:])
        mark = len(guest.seen)
        step("N7c", 'local q = app("Quick Settings")\n'
                    'if not q then print("WF FAIL the list is not open") return end\n'
                    'try("open", q:press("button/Kosmos Open"))\n', needs_network=False)
        check(line(r"quick: wifi joining Kosmos Open", mark, 10)
              and line(r"quick: wifi joined Kosmos Open", mark, 40),
              "the list did not join the open network from its row", guest.seen[mark:])

        # N9. Joined by itself: the station started again, as at boot, joins
        # the remembered open network from the keyring (W9b). Asked from the
        # Telnet shell, which holds `/Services`.
        mark = len(guest.seen)
        session.sock.sendall(b"service restart wifid\r\n")
        check(line(r"wifid: joining Kosmos Open, remembered", mark, 60)
              and line(r"wifid: joined Kosmos Open", mark, 30),
              "the station started again did not join the remembered network by itself",
              guest.seen[mark:])
        session = S.connect(telnet, 60)

        # N8. Forget on a row: left, then forgotten from the list, after asking.
        step("N8a", 'try("left", use("/Kosmos/Libraries/wifi.lua").leave())\n', needs_network=False)
        mark = len(guest.seen)
        step("N8", 'try("row", until_(30, function() return net:find("button/Forget Kosmos Open") end))\n'
                   'try("forget", net:press("button/Forget Kosmos Open"))\n'
                   'try("asked", until_(10, function() return net:find("button/Forget") end))\n'
                   'try("sure", net:press("button/Forget"))\n')
        check(line(r"network: wifi asks to forget Kosmos Open", mark, 10)
              and line(r"network: wifi forgot Kosmos Open", mark, 20),
              "Forget on a remembered network's row did not forget it", guest.seen[mark:])
        listed = passwords_list(len(guest.seen))
        check(listed is not None and "Kosmos Open" not in listed,
              "Passwords still lists Kosmos Open after Forget on its row", str(listed))
    finally:
        guest.close()

    if failed:
        for f in failed:
            print("wifi: FAIL: window: " + f)
        print("FAIL: %d of %d checks on Wi-Fi's windows" % (len(failed), checks))
        return 1

    print("PASS: %d checks on Wi-Fi's windows, on x86-64 (Network's Wi-Fi page: wifisim heard, "
          "the open network joined, a wrong password refused with its reason, WPA2 joined and "
          "kept in the keyring, Forget after asking, on the page and on a row; the Deskbar's arcs and their list; a remembered network joined by itself)" % checks)
    return 0


def signin_main():
    """An open network's sign-in page, and one that has none.

    The desktop with the simulated radio as its only wire. `signin` asks for
    wifisim's front page, which is not the line it expects, so it says the
    network has a sign-in page and Sign in opens it. Then, the control, a
    network that answers with the line, where nothing is said."""
    import run_screenshot as R
    board, failed = R.X86_ARGS, []

    for page, says in (("http://kosmos.test/", "has a sign-in page"),
                       ("http://kosmos.test/check_network_status.txt", "reaches the internet")):
        R.X86_ARGS = board + ["-nic", "none",
                              "-fw_cfg", "name=opt/kosmos/wifi,string=simulated",
                              "-fw_cfg", "name=opt/kosmos/signin,string=" + page]
        guest = R.Guest(IMAGE, 120)

        def line(pattern, mark, seconds=60):
            end = time.monotonic() + seconds
            while time.monotonic() < end:
                guest._read_available()
                m = re.search(pattern + r"[^\n]*\n", guest.seen[mark:])
                if m:
                    return m
                time.sleep(0.2)
            failed.append("%s: never said %r:\n%s" % (page, pattern, guest.seen[mark:][-1500:]))

        try:
            guest.wait_for("kosmos> ", "reached a prompt")
            guest.type('wifi join "Kosmos Open"')
            line("wifi: joined Kosmos Open", 0)
            mark = len(guest.seen)
            guest.type("wm Astra.desktop")
            line("signin: Kosmos Open " + says, mark, 120)

            if says.startswith("has"):
                card = line(r"notifications: banner \d+ button Sign in at (\d+),(\d+) (\d+)x(\d+)", mark, 30)
                width, height, _ = R.parse_ppm(shot := guest.screendump())
                if os.environ.get("KOSMOS_SIGNIN_SHOT"):
                    R.write_png(os.environ["KOSMOS_SIGNIN_SHOT"], shot)
                if card:
                    x, y, w, h = (int(v) for v in card.groups())
                    guest.mouse_to(*R._to_tablet(x + w // 2, y + h // 2, width, height))
                    time.sleep(0.3)
                    guest.mouse_button(True)
                    time.sleep(0.2)
                    guest.mouse_button(False)
                    line("signin: the page asked for in JetSki", mark, 30)
            elif re.search(r"notify: [^\n]*sign in", guest.seen[mark:]):
                failed.append("a network with no sign-in page was said to have one")
        finally:
            guest.close()

    for f in failed:
        print("wifi: FAIL: sign-in: " + f)
    if failed:
        return 1
    print("PASS: an open network's sign-in page said and opened, and nothing said without one")
    return 0


def intel_main(word="intel"):
    """W8e: wifid over the Intel driver's door, the chip simulated."""
    import run_screenshot as R

    R.extra_args(IMAGE, ["-nic", "none",
                         "-fw_cfg", "name=opt/kosmos/wifi,string=" + word,
                         "-fw_cfg", "name=opt/kosmos/iwx,string=simulated"])
    guest = R.Guest(IMAGE, 120)
    failed = []
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def run(line, until, seconds=30):
        # `until` counts from the line's own echo: the command before may
        # still owe its prompt.
        at = len(guest.seen)
        guest.type(line)
        end = time.monotonic() + seconds

        while (time.monotonic() < end
               and until not in guest.seen[at:].partition(line)[2]):
            time.sleep(0.2)
            guest._read_available()

        return guest.seen[at:]

    try:
        guest.wait_for("kosmos> ", "reached a prompt")

        # The station attaches by itself: nothing has asked for a scan.
        end = time.monotonic() + 30
        said = run("wifi", "kosmos> ", 10)
        while "none radio" in said and time.monotonic() < end:
            time.sleep(1)
            said = run("wifi", "kosmos> ", 10)
        check("wifi: not joined" in said and "none radio" not in said,
              "the radio was not offered before a scan asked for it:\n" + said[-600:])

        said = run("wifi scan", "networks heard", 60)
        for name, security, channel in SCANNED:
            check(re.search(r"wifi:   %s\s+%s\s+channel %d " % (
                re.escape(name), security, channel), said),
                "the scan through iwx did not hear %s (%s) on channel %d:\n%s" % (
                    name, security, channel, said[-900:]))
        check("wifi: 3 networks heard" in said,
              "the scan through iwx did not end with three networks:\n" + said[-600:])

        said = run('wifi join "Kosmos Open"', "kosmos> ", 40)
        check("wifi: joined Kosmos Open, open, channel 1" in said,
              "wifi join over iwx did not say joined:\n" + said[-800:])
        said = run("wifi leave", "iwx: the firmware forgot the network", 15)
        check("wifi: not joined: left" in said, "leaving over iwx did not say so:\n" + said[-600:])

        # WPA2 (W8f3): the wrong password refused first, so the join after
        # it is proved by the passphrase and the keys the firmware took.
        said = run('wifi join "Kosmos WPA2" not-the-password', "kosmos> ", 40)
        check("wifi: not joined: wrong password" in said,
              "a wrong password over iwx was not called that:\n" + said[-800:])
        said = run('wifi join "Kosmos WPA2" kosmos-wifi', "kosmos> ", 40)
        check("wifi: joined Kosmos WPA2, WPA2, channel 6" in said,
              "WPA2 was not joined over iwx:\n" + said[-800:])
        # The speed of the last data frame the driver was handed.
        end = time.monotonic() + 20
        while "dBm, 54 Mb/s" not in said and time.monotonic() < end:
            time.sleep(1)
            said = run("wifi", "kosmos> ")
        check("dBm, 54 Mb/s" in said, "the network's speed was not said:\n" + said[-400:])
        check("iwx: the firmware holds the pairwise key" in guest.seen
              and re.search(r"iwx: the firmware holds group key [12]", guest.seen),
              "the firmware was not given both keys:\n" + guest.seen[-1200:])

        # Data (W8f4): the stack takes the radio's wire, asks DHCP through
        # it, and pings and fetches across it.
        end = time.monotonic() + 30
        lease = "net: an address from DHCP: 10.77.0.2 mask 255.255.255.0, router 10.77.0.1"
        while time.monotonic() < end and lease not in guest.seen:
            time.sleep(0.3)
            guest._read_available()
        check("iwx: the network stack has the radio" in guest.seen,
              "the stack never attached to the Intel radio:\n" + guest.seen[-1200:])
        check(lease in guest.seen, "no lease over the Intel radio:\n" + guest.seen[-1200:])
        said = run("ping 10.77.0.1 2", "kosmos> ", 40)
        check("bytes from 10.77.0.1:" in said,
              "the router did not answer a ping over the Intel radio:\n" + said[-600:])
        said = run("fetch http://10.77.0.1/", "kosmos> ", 40)
        check("Hello from Kosmos Wi-Fi" in said,
              "the page did not come over the Intel radio:\n" + said[-800:])

        said = run("wifi leave", "iwx: the firmware forgot the network 02:4b:4f:53:57:02", 15)
        check("wifi: not joined: left" in said,
              "leaving WPA2 over iwx did not undo the join, keys first:\n" + said[-800:])

        said = run("log wifid", "kosmos> ")
        check("wifid: a radio, 8086:02f0, 02:4b:4f:53:4d:53" in said,
              "wifid did not take the Intel radio:\n" + said[-800:])
        check("wifid: joined Kosmos Open (02:4b:4f:53:57:01, channel 1, open)" in said,
              "the authentication and association frames did not go out through iwx, "
              "or their answers did not come back:\n" + said[-800:])
        check("wifid: the radio could not" not in said,
              "the driver refused one of the station's requests:\n" + said[-800:])
        said = run("log iwx", "kosmos> ")
        check("iwx: the Wi-Fi station attached" in said
              and "iwx: scan complete, 3 networks from 3 beacons" in said,
              "the driver did not take the station:\n" + said[-800:])
        check("iwx: the firmware knows the network 02:4b:4f:53:57:01 on channel 1" in said,
              "the join did not tell the firmware the network:\n" + said[-800:])
        # Said while a prompt is on the screen, so `log` leaves them out.
        check("iwx: the firmware joined 02:4b:4f:53:57:01 on channel 1" in guest.seen,
              "the join did not tell the firmware it is associated:\n" + said[-800:])
        check("iwx: the firmware forgot the network 02:4b:4f:53:57:01 on channel 1" in guest.seen,
              "the station's leave did not undo the join:\n" + said[-800:])
    finally:
        guest.close()

    if failed:
        for f in failed:
            print("wifi: FAIL: intel: " + f)
        print("FAIL: %d of %d checks on the Intel radio's door" % (len(failed), checks))
        return 1
    print("PASS: %d checks on the Intel radio's door (wifid over iwx and iwxsim; "
          "wifi scan hears wifisim's three networks; open and WPA2 joins; a lease, a ping and a page)" % checks)
    return 0


def stops_main():
    """The Intel radio's firmware stops while a network is joined: the
    network stack goes on answering, and the radio comes back."""
    import run_screenshot as R

    R.extra_args(IMAGE, ["-nic", "none",
                         "-fw_cfg", "name=opt/kosmos/wifi,string=intel",
                         "-fw_cfg", "name=opt/kosmos/iwx,string=stops"])
    guest = R.Guest(IMAGE, 120)
    failed = []
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def heard(text, start, seconds):
        end = time.monotonic() + seconds
        while text not in guest.seen[start:] and time.monotonic() < end:
            time.sleep(0.2)
            guest._read_available()
        return text in guest.seen[start:]

    def run(line, until, seconds=30):
        at = len(guest.seen)
        guest.type(line)
        end = time.monotonic() + seconds
        while (time.monotonic() < end
               and until not in guest.seen[at:].partition(line)[2]):
            time.sleep(0.2)
            guest._read_available()
        return guest.seen[at:].partition(line)[2]

    def joined(seconds):
        """Joined, by itself or asked."""
        end = time.monotonic() + seconds
        said = ""
        while time.monotonic() < end:
            said = run('wifi join "Kosmos WPA2" kosmos-wifi', "kosmos> ", 40)
            if "wifi: joined Kosmos WPA2" in said:
                return True, said
            time.sleep(1)
        return False, said

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        check(heard("iwx: the network stack has the radio", 0, 40),
              "the stack never took the radio:\n" + guest.seen[-800:])
        ok, said = joined(60)
        check(ok, "WPA2 was not joined:\n" + said[-600:])

        # It stops by the clock, which may be before the join is answered.
        stopped = "iwx: the simulated firmware stopped with an error"
        check(heard(stopped, 0, 60), "the firmware never stopped:\n" + guest.seen[-600:])
        at = max(0, guest.seen.find(stopped))
        # Longer than the second between two of the stack's questions.
        time.sleep(3)
        said = run("netstat", "kosmos> ", 15)
        check("kosmos> " in said, "the network stack stopped with the firmware:\n" + said[-600:])

        check(heard("iwx: starting the firmware again", at, 30),
              "the firmware was not started again:\n" + guest.seen[at:][-800:])
        check(heard("wifid: the radio is gone", at, 5), "wifid was not told:\n" + guest.seen[at:][-800:])
        check(heard("wifid: a radio, 8086:02f0", at, 40),
              "the radio did not come back to wifid:\n" + guest.seen[at:][-800:])
        ok, said = joined(60)
        check(ok, "the network was not joined again:\n" + said[-600:])
        said = run("ping 10.77.0.1 2", "kosmos> ", 40)
        check("bytes from 10.77.0.1:" in said,
              "no ping over the radio that came back:\n" + said[-600:])
    finally:
        guest.close()

    if failed:
        for f in failed:
            print("wifi: FAIL: stops: " + f)
        print("FAIL: %d of %d checks on a radio whose firmware stops" % (len(failed), checks))
        return 1
    print("PASS: %d checks on a radio whose firmware stops (the stack answers, the firmware is "
          "started again, and the network is joined again)" % checks)
    return 0


def restarts_main():
    """The Intel driver ended, then the station, then the driver stopped for
    good: each comes back with the radio, and nobody waits for one that is
    not there."""
    import run_screenshot as R

    R.extra_args(IMAGE, ["-nic", "none",
                         "-fw_cfg", "name=opt/kosmos/wifi,string=intel",
                         "-fw_cfg", "name=opt/kosmos/iwx,string=simulated"])
    guest = R.Guest(IMAGE, 120)
    failed = []
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def heard(text, start, seconds):
        end = time.monotonic() + seconds
        while text not in guest.seen[start:] and time.monotonic() < end:
            time.sleep(0.2)
            guest._read_available()
        return text in guest.seen[start:]

    def run(line, seconds=30):
        at = len(guest.seen)
        guest.type(line)
        end = time.monotonic() + seconds
        while time.monotonic() < end and "kosmos> " not in guest.seen[at:].partition(line)[2]:
            time.sleep(0.2)
            guest._read_available()
        return guest.seen[at:].partition(line)[2]

    def online(what):
        end = time.monotonic() + 60
        said = ""
        while "wifi: joined Kosmos WPA2" not in said and time.monotonic() < end:
            said = run('wifi join "Kosmos WPA2" kosmos-wifi', 40)
            time.sleep(1)
        check("wifi: joined Kosmos WPA2" in said, what + ": not joined:\n" + said[-600:])
        for _ in range(4):
            said = run("ping 10.77.0.1 2", 40)
            if "bytes from 10.77.0.1:" in said:
                break
            time.sleep(2)
        check("bytes from 10.77.0.1:" in said, what + ": no ping:\n" + said[-600:])

    try:
        guest.wait_for("kosmos> ", "reached a prompt")
        check(heard("iwx: the network stack has the radio", 0, 40), "the stack never took the radio")
        online("at first")

        at = len(guest.seen)
        run("kill iwx")
        check(heard("init: the Intel Wi-Fi driver started again", at, 10), "the driver was not started again")
        check(heard("wifid: the radio is gone", at, 10), "the station was not told:\n" + guest.seen[at:][-600:])
        check(heard("wifid: a radio, 8086:02f0", at, 40),
              "the radio did not come back:\n" + guest.seen[at:][-800:])
        online("after the driver ended")

        at = len(guest.seen)
        run("kill wifid")
        check(heard("init: the Wi-Fi station started again", at, 10), "the station was not started again")
        check(heard("wifid: a radio, 8086:02f0", at, 20),
              "the new station has no radio:\n" + guest.seen[at:][-800:])
        online("after the station ended")

        at = len(guest.seen)
        run("service stop wifid")
        check(heard("iwx: the Wi-Fi station ended; leaving its network", at, 10),
              "the driver kept a stopped station's network")
        said = run("wifi", 15)
        check("kosmos> " in said, "asking a station that was stopped never came back:\n" + said[-400:])
        at = len(guest.seen)
        run("service start wifid")
        check(heard("wifid: a radio, 8086:02f0", at, 20), "started by hand, the station has no radio")

        run("wifi off")
        at = len(guest.seen)
        run("kill wifid")
        check(heard("wifid: a radio, 8086:02f0", at, 30), "no radio for the third station")
        said = run("wifi")
        check("the radio is off" in said, "turned off, the radio came back on: " + said[-300:])
        run("wifi on")

        at = len(guest.seen)
        run("service stop iwx")
        check(heard("wifid: the radio is gone", at, 10), "the station was not told of the stop")
        said = run("wifi scan", 15)
        check("kosmos> " in said, "a scan with no driver never came back:\n" + said[-400:])
        said = run("netstat", 15)
        check("kosmos> " in said, "the network stack stopped with the driver:\n" + said[-400:])
        at = len(guest.seen)
        run("service start iwx")
        check(heard("wifid: a radio, 8086:02f0", at, 40), "started by hand, the radio did not come back")
        online("after the driver was stopped and started")
        check("has not answered for" not in guest.seen, "somebody was ended for silence")
    finally:
        guest.close()

    if failed:
        for f in failed:
            print("wifi: FAIL: restarts: " + f)
        print("FAIL: %d of %d checks on Wi-Fi started again" % (len(failed), checks))
        return 1
    print("PASS: %d checks on Wi-Fi started again (its driver ended, its station ended, a radio turned off "
          "left off, and nobody waiting for a driver that was stopped)" % checks)
    return 0


def lua_string(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


if __name__ == "__main__":
    if "--signin" in sys.argv[2:]:
        sys.exit(signin_main())
    if "--window" in sys.argv[2:]:
        sys.exit(window_main())
    if "--stops" in sys.argv[2:]:
        sys.exit(stops_main())
    if "--restarts" in sys.argv[2:]:
        sys.exit(restarts_main())
    if "--intel" in sys.argv[2:]:
        sys.exit(intel_main())
    if "--both" in sys.argv[2:]:
        sys.exit(intel_main("intel+usb"))
    sys.exit(main())

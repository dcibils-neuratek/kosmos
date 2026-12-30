#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Network's Ethernet page: the cable off and on, its link, and its address
from DHCP or typed in (`docs/netsettings.html`, 6 December 2026).

A desktop with Telnet on an Intel e1000e - QEMU's 82574L, which says it is
at 1000 Mb/s, full duplex - and a disk for `/Home/Preferences/network`.
The person is a script started by the window manager, driving Network by
its controls' names through the automations' library (`automate.lua`), so
it goes on while the cable it would be asked over is off; what the stack
and the window say comes back on the serial line.

  E0. **The page opens on DHCP**, with the stack's lease - 10.0.2.15 from
      QEMU's server - and the card's link, "1000 Mbps, full duplex".
  E1. **The cable off**: the stack turns it off and forgets the address,
      the window says so, an echo to the router is refused (the negative
      half of the echo after), and `wired = "off"` is kept. **On again**:
      DHCP asked, 10.0.2.15 back, and the router answers an echo.
  E2. **Manually**: a netmask of 255.255.0.0, the router and two DNS
      servers of its own, Applied - the stack has the address given, and
      that mask. **A broken address refused** with its reason, the stack
      and the file as they were.
  E3. **Kept across a restart of the stack** (`service restart net`): the
      new stack applies the cable's typed address itself.
  E4. **Automatically again**: DHCP asked at once, the lease back, with
      the DNS server of its own kept over the lease's; then the lease's.

Usage: run_netsettings.py IMAGE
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

# The disk, before the harness reads `KOSMOS_DISK`.
DISK = scratch.path("netsettings-disk.img")
subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                "create", DISK, "32"], check=True, capture_output=True, cwd=ROOT)
os.environ["KOSMOS_DISK"] = DISK

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

PRELUDE = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local hz = (sys.info() or {}).tick_hz or 250

local function say(...) print("NS " .. table.concat({ ... }, " ")) end

local function try(what, ok, no)
  say(ok and "ok" or "FAIL", what .. (ok and "" or (": " .. tostring(no))))
  return ok
end

local function until_(seconds, test)
  local deadline = sys.ticks() + seconds * counter_hz
  repeat
    local v = test()
    if v then return v end
    sys.sleep(math.max(1, hz // 10))
  until sys.ticks() > deadline
end

local function info() return fs.net_info("/Network") or {} end

local function text(b)
  return type(b) == "string" and #b == 4 and ("%d.%d.%d.%d"):format(b:byte(1, 4)) or "none"
end

local function echo()
  local r, _, why = fs.ping("/Network", "\10\0\2\2", 1, "netsettings")
  return r ~= nil, why
end

local net = until_(15, function() return (auto.app("Network")) end)
if not net then say("FAIL Network is not open") say("done") return end
'''

STEPS = {
    "E1": r'''
try("cable off", net:set("Ethernet", "off"))
local off = until_(10, function() local i = info() return i.wired_off and i.iface == "none" and i end)
try("the stack has the cable off and nothing in use", off, info().iface)
try("and no address", off and text(off.address) == "0.0.0.0" and off.addressed_by == "none",
    off and (text(off.address) .. " " .. tostring(off.addressed_by)))
local went, why = echo()
try("an echo to the router refused with the cable off", not went, "it was answered")
-- Kept after the stack is told, so a moment later.
try("off kept in the settings", until_(10, function() return prefs.read("network").wired == "off" end),
    prefs.read("network").wired)
try("cable on", net:set("Ethernet", "on"))
local back = until_(30, function() local i = info() return i.addressed_by == "dhcp" and i end)
try("the lease back with the cable on", back and text(back.address) == "10.0.2.15",
    back and text(back.address) or "no lease")
try("the router answers an echo", until_(15, function() return (echo()) end), "no answer")
try("on kept in the settings", until_(10, function() return prefs.read("network").wired == nil end),
    prefs.read("network").wired)
''',
    "E2": r'''
try("manually", net:choose("Manually"))
try("address", net:type("Address", "10.0.2.15"))
try("netmask", net:type("Netmask", "255.255.0.0"))
try("router", net:type("field/Router", "10.0.2.2"))
try("own DNS", net:choose("Your own"))
try("servers", net:type("field/DNS servers", "10.0.2.9, 1.1.1.1"))
try("apply", net:press("Apply"))
local given = until_(15, function() local i = info() return i.addressed_by == "given" and i end)
try("the stack has the address given", given and text(given.address) == "10.0.2.15", given and text(given.address))
try("with its mask", given and text(given.netmask) == "255.255.0.0", given and text(given.netmask))
try("and the first DNS server", given and text(given.dns) == "10.0.2.9", given and text(given.dns))
local kept = prefs.read("network")
try("kept as typed", kept.ipv4 == "manual" and kept.netmask == "255.255.0.0" and kept.dns == "10.0.2.9, 1.1.1.1",
    tostring(kept.ipv4) .. " " .. tostring(kept.netmask) .. " " .. tostring(kept.dns))
-- The negative control: an address that is not one.
try("a broken address typed", net:type("Address", "10.0.2"))
try("apply it", net:press("Apply"))
sys.sleep(hz)
local still = info()
try("the stack as it was", text(still.address) == "10.0.2.15" and text(still.netmask) == "255.255.0.0",
    text(still.address) .. "/" .. text(still.netmask))
try("the file as it was", prefs.read("network").address == "10.0.2.15", prefs.read("network").address)
try("the address typed back", net:type("Address", "10.0.2.15"))
''',
    "E4": r'''
try("automatically", net:choose("Automatically (DHCP)"))
local leased = until_(30, function() local i = info() return i.addressed_by == "dhcp" and i end)
try("a lease at once", leased and text(leased.address) == "10.0.2.15", leased and text(leased.address))
try("the mask the lease's", leased and text(leased.netmask) == "255.255.255.0", leased and text(leased.netmask))
try("the DNS server of its own over the lease's", leased and text(leased.dns) == "10.0.2.9",
    leased and text(leased.dns))
-- The DNS card's From DHCP, the second of the name: the Router card's is first.
try("the DNS servers from DHCP", net:choose("segment/From DHCP#2"))
local theirs = until_(10, function() local i = info() return text(i.dns) == "10.0.2.3" and i end)
try("the lease's DNS server, and the address kept", theirs and text(theirs.address) == "10.0.2.15",
    text(info().dns) .. " " .. text(info().address))
local kept = prefs.read("network")
try("kept as chosen", kept.ipv4 == "dhcp" and kept.dns_from == "dhcp",
    tostring(kept.ipv4) .. " " .. tostring(kept.dns_from))
''',
}


def main():
    telnet, web = scratch.port(), scratch.port()
    board = "X86_ARGS" if R.machine(IMAGE) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, saved + [
        "-netdev", "user,id=net0,hostfwd=tcp::%d-:23,hostfwd=tcp::%d-:8080" % (telnet, web),
        "-device", "e1000e,netdev=net0,id=card",
        "-fw_cfg", "name=opt/kosmos/telnetd,string=23",
        "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop",
    ])

    try:
        guest = R.Guest(IMAGE, 150)
    finally:
        setattr(R, board, saved)

    failed, checks = [], 0
    session = None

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

    def launch(path, args=""):
        body = 'fs.send("/Running/wm", { type = "launch", program = "%s", args = "%s" })\n' % (path, args)
        session.put(body.encode(), "/Temporary/ns-open.lua")
        session.run("/Temporary/ns-open.lua")

    def step(name, seconds=90):
        """A step, started by the window manager; what it said."""
        session.put((PRELUDE + STEPS[name] + '\nsay("done")\n').encode(), "/Home/ns-%s.lua" % name)
        mark = len(guest.seen)
        launch("/Home/ns-%s.lua" % name)
        check(line(r"NS done", mark, seconds), "%s did not finish" % name, guest.seen[mark:])
        said = guest.seen[mark:]
        bad = [l for l in said.splitlines() if l.startswith("NS FAIL")]
        check(not bad, "%s: %s" % (name, "; ".join(bad)), said)
        return mark

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        # E0. The page, its lease and its link.
        mark = len(guest.seen)
        launch("/Kosmos/Apps/network.lua", "ethernet")
        now = line(r"network: ethernet now wired 10\.0\.2\.15 dhcp \S+ off=false link=(\S+)\r?\n", mark, 40)
        check(now, "the page did not hear the lease from QEMU's DHCP", guest.seen[mark:])
        check(now and now.group(1) == "1000_Mbps,_full_duplex",
              "the card's link is not 1000 Mbps, full duplex", now.group(0) if now else "")

        # E1. Off and on.
        mark = step("E1")
        check(line(r"network: ethernet off\r?\n", mark, 5), "the click was not painted off", guest.seen[mark:])
        check(line(r"net: the cable turned off", mark, 5) and
              line(r"net: no interface carries anything; the address is forgotten", mark, 5),
              "the stack did not say the cable off and the address forgotten", guest.seen[mark:])
        check(line(r"net: the cable's address by DHCP; asking", mark, 5),
              "the stack did not ask DHCP with the cable on again", guest.seen[mark:])

        # E2. Typed in, and a broken address refused.
        mark = step("E2")
        check(line(r"net: the cable's address by hand: 10\.0\.2\.15, router 10\.0\.2\.2, DNS 10\.0\.2\.9", mark, 5),
              "the stack did not say the address given", guest.seen[mark:])
        check(line(r"network: ethernet not applied: the address is not four numbers", mark, 5),
              "the broken address was not refused with its reason", guest.seen[mark:])
        check(len(re.findall(r"net: the cable's address by hand", guest.seen[mark:])) == 1,
              "the broken address reached the stack", guest.seen[mark:])

        # E3. The stack started again applies what it was given. Asked
        # from the Telnet shell, which holds `/Services` - the window
        # manager does not hand it on - and the session goes with the
        # stack, so nothing waits for its prompt.
        mark = len(guest.seen)
        session.sock.sendall(b"service restart net\r\n")
        check(guest.seen.find("net: started again", mark) >= 0 or line(r"net: started again", mark, 40),
              "the stack was not started again", guest.seen[mark:])
        check(line(r"net: each interface's settings, as the stack before had them", mark, 20)
              and line(r"net: the cable's address by hand: 10\.0\.2\.15", mark, 20),
              "the stack started again did not apply the cable's typed address", guest.seen[mark:])
        session = S.connect(telnet, 60)

        # E4. DHCP again.
        mark = step("E4")
        check(line(r"net: the cable's address by DHCP; asking", mark, 5)
              and line(r"net: an address from DHCP: 10\.0\.2\.15", mark, 30),
              "Automatically did not ask DHCP at once", guest.seen[mark:])
    except Exception as e:                      # noqa: BLE001 - said below
        failed.append("did not get there: %s: %s" % (type(e).__name__, str(e).splitlines()[0] if str(e) else ""))
    finally:
        seen = guest.seen
        guest.close()

    check(" died: " not in seen, "something died")

    if failed:
        for f in failed:
            print("netsettings: FAIL: " + f)
        print("FAIL: %d of %d checks on Network's Ethernet page" % (len(failed), checks))
        return 1

    print("PASS: %d checks on Network's Ethernet page, on x86-64 (an e1000e at 1000 Mbps, full "
          "duplex; the cable off - no address, an echo refused, kept - and on, the lease back; "
          "an address typed, with its mask and DNS servers, a broken one refused; kept across "
          "the stack started again; DHCP again, its own DNS server over the lease's)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

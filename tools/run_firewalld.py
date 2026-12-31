#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Who may reach the machine, chosen by a person (`docs/firewall.md`, F2).

This file is every other machine on the wire, as `run_firewall.py` is, and
the guest has a disk. A program at the prompt waits on port 7000, and
`firewall` is typed.

  - a network never seen before is Public: no neighbour gets in, no ping is
    answered, and a notification says so;
  - marked Home, a neighbour gets in and the far machine does not;
  - a program for anyone, for one chosen computer, for nobody;
  - marked Public again, a connection already made is ended;
  - an address blocked and let in again;
  - everything disconnected: nothing goes out, and then it does;
  - who was stopped is in the log, a scan as one row;
  - the settings and the rules are there after `firewalld` and after the
    network stack is started again;
  - another router is another network, and Public;
  - settings that cannot be read let nobody in, are not written over, and
    are put aside when asked.

Usage: run_firewalld.py IMAGE
"""

import os
import re
import struct
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

# A disk for /Home, before the harness reads KOSMOS_DISK.
DISK = os.path.join(scratch.directory("firewalld"), "disk.img")
subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                "create", DISK, "32"], check=True, capture_output=True, cwd=ROOT)
os.environ["KOSMOS_DISK"] = DISK

import run_firewall as F                                    # noqa: E402
import run_udp as U                                         # noqa: E402

NEAR, FAR, ROUTER = F.NEAR, F.FAR, F.ROUTER
OTHER = bytes([10, 9, 0, 9])
PORT = 7000


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    wire, guest = F.start(image, [])
    c = F.Checks(wire, guest)
    check, ask = c.check, c.ask
    sport = 4000

    def met(src):
        """Whether a connection from `src` is answered."""
        nonlocal sport
        sport += 1
        return c.knock(src, sport, PORT, 1) is not None

    def typed(line):
        """A `fw` command, and all it said."""
        mark = len(guest.seen)
        guest.type(line)
        guest.wait_for("(%s) ended, code" % line.split()[0], line + " done", since=mark)
        return guest.seen[mark:]

    def listen():
        ask('l = fs.listen("/Network", %d) print("fw " .. "waits " .. tostring(l ~= nil))' % PORT,
            "fw waits true", "a program waiting on port %d" % PORT)

    def restarted(name):
        mark = len(guest.seen)
        guest.type("service restart " + name)
        guest.wait_for("service: %s restarted, process" % name, name + " started again", since=mark)

    try:
        guest.wait_for("kosmos> ", "a prompt")
        wire.asked = (ROUTER, NEAR, OTHER)
        wire.guest_mac = wire.guest_mac or b"\xff" * 6
        c.address()
        wire.pump(1)
        guest.wait_for("firewall: a new network, treated as Public", "the network met")
        listen()

        # Never seen before.
        check(not met(NEAR), "on a new network a neighbour got in")
        check(not c.echoed(NEAR, 61), "on a new network a ping was answered")
        said = typed("fw")
        check("a cable, Public" in said, "`firewall` did not say the network is Public: " + said)

        # Home.
        said = typed("fw home")
        check("a cable, Home" in said, "`fw home` did not say so: " + said)
        name = re.search(r"^  (\S+) +port %d +Local network" % PORT, said, re.M)
        check(name is not None, "the program waiting was not listed: " + said)
        name = name.group(1) if name else "shell"
        check(met(NEAR), "at Home a neighbour did not get in")
        check(c.echoed(NEAR, 62), "at Home a ping was not answered")
        check(not met(FAR), "at Home the far machine got in")
        typed("fw ping off")
        check(not c.echoed(NEAR, 63), "a ping was answered with ping off")

        # Who may reach the program.
        typed("fw %s anyone" % name)
        check(met(FAR), "a program for anyone did not answer the far machine")
        typed("fw %s 10.9.0.7" % name)
        check(met(NEAR), "a chosen computer did not get in")
        check(not met(OTHER) and not met(FAR), "a computer that was not chosen got in")
        typed("fw %s nobody" % name)
        check(not met(NEAR), "a program for nobody answered")
        typed("fw %s local" % name)

        # A connection already made, and the network marked Public.
        def alive(port, seq, ack):
            """Whether the guest acknowledges a byte on that connection."""
            since = len(wire.frames)
            wire.tcp(NEAR, port, PORT, F.ACK | 8, seq, ack, b"x")
            wire.pump(1)
            return any(p[9] == 6 and p[22:24] == struct.pack("!H", port)
                       and struct.unpack("!I", p[28:32])[0] == seq + 1
                       for _, p in wire.frames[since:])
        first = c.knock(NEAR, 5001, PORT)
        check(first is not None, "a neighbour did not get in before the network was made Public")
        if first:
            wire.tcp(NEAR, 5001, PORT, F.ACK, 1001, first[3] + 1)
            check(alive(5001, 1001, first[3] + 1), "the connection made did not carry a byte")
            typed("fw public")
            check(not alive(5001, 1002, first[3] + 1), "a connection went on after the network was made Public")
        check(not met(NEAR), "a neighbour got in on a Public network")
        typed("fw home")

        # One address.
        typed("fw block 10.9.0.7")
        check(not met(NEAR) and not c.echoed(NEAR, 64), "a blocked address got in")
        check(met(OTHER), "blocking one address stopped another")
        typed("fw unblock 10.9.0.7")
        check(met(NEAR), "an address let in again did not get in")

        # Wrong passwords, said by a server that checks them itself.
        mark = len(guest.seen)
        guest.type('do local c = fs.accept("/Network", l, 2000) for i = 1, 10 do c:wrong_password() end print("fw " .. "told") end')
        c.knock(NEAR, 5100, PORT)
        wire.tcp(NEAR, 5100, PORT, F.ACK, 1001, (wire.answers(0)[-1])[3] + 1)
        wire.pump(1)
        guest.wait_for("firewall: 10.9.0.7 blocked for 15 minutes", "ten wrong passwords counted", since=mark)
        check(not met(NEAR), "an address that gave ten wrong passwords got in")
        typed("fw unblock 10.9.0.7")

        # Everything disconnected.
        def pings_out():
            since, mark = len(wire.frames), len(guest.seen)
            guest.type("ping 10.9.0.1")
            wire.pump(3)
            guest.wait_for("(ping) ended, code", "ping done", since=mark)
            return any(p[9] == 1 and p[16:20] == ROUTER for _, p in wire.frames[since:])
        check("everything disconnected" in typed("fw disconnect"), "`fw disconnect` did not say so")
        check(not pings_out(), "a ping went out with everything disconnected")
        check(not met(NEAR), "a neighbour got in with everything disconnected")
        typed("fw connect")
        check(pings_out(), "nothing went out after `fw connect`")
        check(met(NEAR), "a neighbour did not get in after `fw connect`")

        # Who was stopped. A scan is one row.
        for port in range(100, 140):
            wire.tcp(FAR, 6000, port, F.SYN, 1)
        wire.pump(2.5)
        said = typed("fw log")
        check(re.search(r"203\.0\.113\.9 +4\d ports +4\d +Tried several ports", said) is not None,
              "a scan was not one row of the log: " + said)
        check(re.search(r"10\.9\.0\.7 .*This is a Public network", said) is not None,
              "a neighbour stopped on the Public network is not in the log: " + said)
        check("Only chosen computers may use" in said and "The firewall blocks this address" in said,
              "the log does not say why: " + said)

        # Started again: firewalld, and then the stack.
        restarted("firewalld")
        time.sleep(1)
        said = typed("fw")
        check("a cable, Home" in said and "not answered" in said,
              "the settings were not there after firewalld started again: " + said)
        check(met(NEAR), "a neighbour did not get in after firewalld started again")
        restarted("net")
        wire.pump(4)
        listen()
        wire.pump(2)
        check(met(NEAR) and not met(FAR), "the rules were not there after the stack started again")

        # Another router.
        mark = len(guest.seen)
        mac, U.PEER_MAC = U.PEER_MAC, bytes([0x52, 0x54, 0, 0x77, 0x77, 0x77])
        wire.arp(ROUTER)
        wire.pump(1.5)
        U.PEER_MAC = mac
        check("firewall: a new network, treated as Public" in guest.seen[mark:],
              "another router was not another network: " + guest.seen[mark:])
        wire.arp(ROUTER)
        wire.pump(1.5)
        check(met(NEAR), "back on the first network a neighbour did not get in")

        # Settings somebody broke.
        ask('print("fw " .. "wrote " .. tostring(fs.write("/Home/Preferences/firewall", "firewall maybe\\n")))',
            "fw wrote ", "broken settings written")
        restarted("firewalld")
        time.sleep(1)
        said = typed("fw")
        check("couldn't read line 1 of the firewall's settings" in said,
              "broken settings were not said: " + said)
        check(not met(NEAR), "a neighbour got in on settings that cannot be read")
        check("couldn't read the firewall's settings" in typed("fw home"), "broken settings were written over")
        typed("fw reset")
        typed("fw home")
        check(met(NEAR), "a neighbour did not get in after the settings were made again")
        said = typed("cat /Home/Preferences/firewall.unread")
        check("firewall maybe" in said, "the broken settings were not put aside: " + said)
    except Exception as e:                      # noqa: BLE001 - said below
        check(False, "the machine stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    check(" died: " not in seen, "something died: " + seen[seen.find(" died: ") - 80:][:300])

    if c.fails:
        print("FAIL: %d of %d checks on who may reach the machine:" % (len(c.fails), c.count))
        for f in c.fails:
            print("  " + f)
        print("--- the guest said ---\n" + seen[-2500:])
        return 1

    print("PASS: %d checks on who may reach the machine (Public until marked Home; anyone, chosen, nobody; a "
          "connection ended with its permission; blocked, disconnected, logged; kept across firewalld and the "
          "stack started again; another router another network; and broken settings let nobody in)" % c.count)
    return 0


if __name__ == "__main__":
    sys.exit(main())

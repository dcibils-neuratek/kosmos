#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Two interfaces in the stack: the card and `tun0` (`docs/vpn.md` V3).

The machine is put on a wire of its own, as `run_udp.py` puts it - `-netdev
dgram`, every frame a UDP datagram on the Mac's loopback - with its address
and a router from the boot (`opt/kosmos/net_address=10.9.0.2/24,10.9.0.1`),
and booted into `tun check`: a full tunnel opened, 10.7.0.2 its address,
198.51.100.1 its server, the kill switch on, and every packet routed into it
reflected back by the program as though from the far side. This file is the
router at 10.9.0.1, answering ARP and keeping every IPv4 packet the machine
puts on the wire:

  - the server's datagram goes out through the card, to the router, though
    the tunnel takes everything else - the rule without which `wgd`'s
    datagrams would be routed into the tunnel they make;
  - so does one for the local subnet;
  - one for 203.0.113.5 does not reach the wire: it goes into the tunnel,
    from the tunnel's address, and its echo comes back out;
  - TCP through the tunnel, its MSS and its segments the tunnel's;
  - a name asked of the tunnel's DNS, through the tunnel;
  - the kill switch: with the tunnel down, nothing on the wire, and a
    connection refused at once;
  - and with it off, a tunnel that is down sends through the card;
  - nothing from the tunnel's address ever on the wire.

And since V4 the tunnel is opened through the stack's tunnel door alone,
which `tun` holds because it declares `kosmos: needs tunnel`: asked of
`/Network`, the stack refuses it.

The control (`testing.md`): `route_for`'s server rule removed, and the
server's datagram goes into the tunnel - the suite fails.

Usage: run_tun.py IMAGE
"""

import os
import random
import re
import sys
import threading

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import run_udp as U                                         # noqa: E402

GUEST = bytes([10, 9, 0, 2])
SERVER = bytes([198, 51, 100, 1])
FAR = bytes([203, 0, 113, 5])
TUNNEL = bytes([10, 7, 0, 2])

LINES = [
    "tun: /Network alone refused a tunnel",
    "tun: open, mtu 1420",
    "tun: the server's datagram stayed outside the tunnel",
    "tun: the subnet's datagram stayed outside the tunnel",
    "tun: 203.0.113.5:7 went into the tunnel, from 10.7.0.2",
    "tun: its echo came out of the tunnel, from 203.0.113.5:7",
    "tun: TCP through the tunnel, 20000 bytes, mss 1380, segments at most",
    "tun: names asked of 10.7.0.1, through the tunnel",
    "tun: the kill switch dropped",
    "tun: a connection refused by the kill switch",
    "tun: with the tunnel down and no kill switch, through the card",
]


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    ours, theirs = random.randint(20000, 40000), random.randint(40001, 60000)
    seg = U.Segment(ours, theirs)
    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, saved + [
        "-netdev", "dgram,id=net0,local.type=inet,local.host=127.0.0.1,local.port=%d,"
                   "remote.type=inet,remote.host=127.0.0.1,remote.port=%d" % (theirs, ours),
        "-device", R.device(image, "net") + ",netdev=net0",
        "-fw_cfg", "name=opt/kosmos/net_address,string=10.9.0.2/24,,10.9.0.1",
        "-fw_cfg", "name=opt/kosmos/boot,string=tun check",
    ])

    # The router answers ARP the whole time, not only while this waits on
    # a frame: the machine asks as it sends.
    stop = threading.Event()

    def router():
        while not stop.is_set():
            seg.pump(0.1)

    try:
        guest = R.Guest(image, 120)
    finally:
        setattr(R, board, saved)

    pumping = threading.Thread(target=router, daemon=True)
    pumping.start()
    fails, said = [], {}

    try:
        guest.wait_for_line("tun: check done, ", "finished the check")
        guest.wait_for("net: tun0 down", "took tun0 down")
    except Exception as e:                      # noqa: BLE001 - said below
        fails.append("the check did not finish: %s: %s" % (type(e).__name__,
                                                          str(e).splitlines()[0]))
    finally:
        stop.set()
        pumping.join(2)
        seen = guest.seen
        guest.close()

    lines = [l.strip() for l in seen.splitlines() if l.strip().startswith("tun:")]

    for want in LINES:
        got = [l for l in lines if l.startswith(want)]
        if not got:
            fails.append("the machine never said %r" % want)
        else:
            said[want] = got[0]

    for l in lines:
        if "FAIL" in l:
            fails.append("the machine said " + l)

    done = re.search(r"tun: check done, (\d+) failed", seen)
    if done and done.group(1) != "0":
        fails.append("the machine's own check failed %s" % done.group(1))

    def on_wire(text):
        for dst, p in seg.frames:
            u = U.udp_of(p)
            if u and u[4] == text:
                return dst, u
        return None

    server = on_wire(b"to the server")
    if not server:
        fails.append("the server's datagram never reached the wire")
    elif server[0] != U.PEER_MAC or server[1][1] != SERVER or server[1][0] != GUEST:
        fails.append("the server's datagram went to %s, %r from %r, not to the router"
                     % (server[0].hex(), server[1][1], server[1][0]))

    subnet = on_wire(b"to the subnet")
    if not subnet or subnet[1][1] != U.PEER_IP or subnet[1][0] != GUEST:
        fails.append("the subnet's datagram did not reach 10.9.0.1 from 10.9.0.2")

    for inside in (b"through the tunnel", b"killed"):
        if on_wire(inside):
            fails.append("%r reached the wire" % inside.decode())

    outside = on_wire(b"outside")
    if not outside or outside[1][1] != FAR or outside[1][0] != GUEST or outside[0] != U.PEER_MAC:
        fails.append("with the tunnel down and no kill switch, nothing went to the router")

    leaked = [p for _, p in seg.frames if p[12:16] == TUNNEL]
    if leaked:
        fails.append("%d packets from the tunnel's address reached the wire" % len(leaked))

    if "net: tun0 down" not in seen:
        fails.append("the stack never said tun0 went down when it was closed")

    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    if fails:
        print("FAIL: %d checks on two interfaces, the card and tun0:" % len(fails))
        for f in fails:
            print("  " + f)
        tail = [l for l in seen.splitlines() if re.match(r"\s*(tun|net|DEBUG)", l)]
        print("  the machine said: " + " | ".join(tail[-12:]))
        return 1

    print("PASS: 16 checks on two interfaces, the card and tun0 (/Network alone refused a "
          "tunnel, which only the stack's tunnel door opens; a full tunnel, its server "
          "and the local subnet through the card to the router; 203.0.113.5 into the tunnel "
          "from 10.7.0.2 and its echo back; %s; names asked of the tunnel's DNS; the kill "
          "switch dropping a datagram and refusing a connection; a tunnel down without it "
          "through the card; nothing from 10.7.0.2 on the wire; tun0 down when closed)"
          % said.get(LINES[6], "TCP"))
    return 0


if __name__ == "__main__":
    sys.exit(main())

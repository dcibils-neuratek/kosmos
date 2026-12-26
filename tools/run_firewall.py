#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""What reaches the machine from outside (`docs/firewall.md`, F1).

This file is every other machine on the wire: neighbours on the local
network, one far away behind the router, and one that forges addresses. The
guest has Telnet turned on.

  - a neighbour's connection to Telnet is answered; the far machine's is not,
    nor one that forges the guest's own address or 127.0.0.1;
  - a scan from far away finds no port at all;
  - a neighbour's ping is answered, and the far machine's is not;
  - a datagram from far away reaches a program only as the answer to one the
    program sent, from the same address and port;
  - a name's address is taken from the server that was asked and no other;
  - a program cannot take Telnet's port;
  - one neighbour may have 32 unfinished connections, and after a flood from
    many addresses another neighbour still gets through.

Usage: run_firewall.py IMAGE
"""

import os
import random
import struct
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import run_udp as U                                         # noqa: E402

GUEST = U.GUEST_IP
ROUTER = U.PEER_IP
NEAR = bytes([10, 9, 0, 7])
FAR = bytes([203, 0, 113, 9])
SYN, ACK = 0x02, 0x10


class Wire(U.Segment):
    """Every address but the guest's, at one Ethernet address."""

    def pump(self, seconds):
        for ip in self.asked:
            self.arp(ip)
        super().pump(seconds)

    def arp(self, ip):
        """Says where `ip` is, so the guest can answer it."""
        self.send(self.guest_mac + U.PEER_MAC + b"\x08\x06"
                  + struct.pack("!HHBBH", 1, 0x0800, 6, 4, 2) + U.PEER_MAC + ip + self.guest_mac + GUEST)

    asked = ()

    def tcp(self, src, sport, dport, flags, seq, ack=0, payload=b""):
        head = struct.pack("!HHIIBBHHH", sport, dport, seq, ack, 5 << 4, flags, 0xffff, 0, 0)
        pseudo = src + GUEST + struct.pack("!BBH", 0, 6, len(head) + len(payload))
        total = U.checksum(pseudo + head + payload)
        self.ip(self.guest_mac, src, GUEST, 6, head[:16] + struct.pack("!H", total) + head[18:] + payload)

    def ping(self, src, ident):
        body = struct.pack("!BBHHH", 8, 0, 0, ident, 1) + b"anybody there"
        body = body[:2] + struct.pack("!H", U.checksum(body)) + body[4:]
        self.ip(self.guest_mac, src, GUEST, 1, body)

    def datagram(self, src, sport, dport, data):
        head = struct.pack("!HHHH", sport, dport, 8 + len(data), 0)
        self.ip(self.guest_mac, src, GUEST, 17, head + data)

    def answers(self, since):
        """The SYN-ACKs the guest sent: (to, its port, their port, seq, ack)."""
        out = []
        for _, p in self.frames[since:]:
            if p[9] == 6:
                sport, dport, seq, ack, _, flags = struct.unpack("!HHIIBB", p[20:34])
                if flags & (SYN | ACK) == SYN | ACK:
                    out.append((p[16:20], sport, dport, seq, ack))
        return out


def start(image, extra):
    """A guest on a wire of its own, with `extra` for QEMU: the wire, the guest."""
    ours, theirs = random.randint(20000, 40000), random.randint(40001, 60000)
    wire = Wire(ours, theirs)
    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, R.without_word(saved, "network") + [
        "-netdev", "dgram,id=net0,local.type=inet,local.host=127.0.0.1,local.port=%d,"
                   "remote.type=inet,remote.host=127.0.0.1,remote.port=%d" % (theirs, ours),
        "-device", R.device(image, "net") + ",netdev=net0",
    ] + extra)
    try:
        return wire, R.Guest(image, 120)
    finally:
        setattr(R, board, saved)


class Checks:
    """What was held, what failed, and the prompt they are asked at."""

    def __init__(self, wire, guest):
        self.wire, self.guest, self.count, self.fails = wire, guest, 0, []

    def check(self, ok, complaint):
        self.count += 1
        if not ok:
            self.fails.append(complaint)

    def knock(self, src, sport, dport=23, seconds=1.5):
        """A SYN sent; the guest's answer to it, or None."""
        since = len(self.wire.frames)
        self.wire.tcp(src, sport, dport, SYN, 1000)
        self.wire.pump(seconds)
        got = [a for a in self.wire.answers(since) if a[2] == sport]
        return got[0] if got else None

    def ask(self, line, want, what):
        """A line typed at the prompt; the line it prints that begins with `want`."""
        mark = len(self.guest.seen)
        self.guest.type(line)
        return self.guest.wait_for_line(want, what, mark)

    def echoed(self, src, ident):
        """Whether a ping from `src` is answered."""
        since = len(self.wire.frames)
        self.wire.ping(src, ident)
        self.wire.pump(1)
        return any(p[9] == 1 and p[20] == 0 and p[24:26] == struct.pack("!H", ident)
                   for _, p in self.wire.frames[since:])

    def address(self):
        """The guest's address set by hand, and its Ethernet address learned."""
        self.ask('fs.net_ifconfig("/Network", "wired", { manual = true, address = "\\10\\9\\0\\2", '
                 'netmask = "\\255\\255\\255\\0", gateway = "\\10\\9\\0\\1", '
                 'dns = { "\\10\\9\\0\\1" } })',
                 "net: the cable's address by hand: 10.9.0.2", "the address set")
        self.wire.wait(lambda dst, p: False, 1)
        if self.wire.guest_mac is None:
            self.ask("ping 10.9.0.1", "ping", "a ping, for the guest's Ethernet address")
            self.wire.pump(1)


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    wire, guest = start(image, ["-fw_cfg", "name=opt/kosmos/telnetd,string=23"])
    c = Checks(wire, guest)
    check, knock, ask, echoed = c.check, c.knock, c.ask, c.echoed

    try:
        guest.wait_for("kosmos> ", "a prompt")
        c.address()
        guest.wait_for("telnetd: on port ", "telnetd listening")
        wire.asked = (ROUTER, NEAR)

        # Telnet, from here and from there.
        near = knock(NEAR, 4001)
        check(near is not None and near[0] == NEAR and near[1] == 23, "a neighbour's connection was not answered")
        check(knock(FAR, 4002) is None, "a connection from far away was answered")
        check(knock(GUEST, 4003) is None, "one forging the machine's own address was answered")
        check(knock(bytes([127, 0, 0, 1]), 4004) is None, "one forging 127.0.0.1 was answered")

        # A scan, from there and then from here.
        def scan(src, base):
            since = len(wire.frames)
            for port in list(range(1, 1025)) + [1900, 3389, 5353, 5900, 6881, 8000, 8080, 9100]:
                wire.tcp(src, base, port, SYN, 5000 + port)
                if port % 64 == 0:
                    wire.pump(0.05)
            wire.pump(1.5)
            return sorted({a[1] for a in wire.answers(since) if a[2] == base})
        open_far, open_near = scan(FAR, 4100), scan(NEAR, 4101)
        check(open_far == [], "a scan from far away found ports %r" % open_far)
        check(23 in open_near, "a neighbour's scan found %r, without Telnet" % open_near)

        # Ping.
        check(echoed(NEAR, 71), "a neighbour's ping was not answered")
        check(not echoed(FAR, 72), "a ping from far away was answered")

        # Datagrams to a program's port.
        ask('u = fs.udp("/Network", 7001) print("fw bound " .. tostring(u ~= nil))', "fw bound true", "the port bound")
        wire.datagram(FAR, 9, 7001, b"unasked")
        wire.datagram(NEAR, 9, 7001, b"neighbour")
        wire.pump(0.5)
        reads = 'for i = 1, 9 do local d = u:receive() if d then print("fw got " .. d) end end print("fw " .. "read")'
        mark = len(guest.seen)
        ask(reads, "fw read", "the port read")
        got = guest.seen[mark:]
        check("fw got neighbour" in got, "a neighbour's datagram did not reach the program")
        check("fw got unasked" not in got, "a datagram nobody asked for came from far away")

        since = len(wire.frames)
        ask('u:send("\\203\\0\\113\\9", 9, "hello") print("fw " .. "sent")', "fw sent", "a datagram sent far away")
        wire.pump(1)
        check(any((U.udp_of(p) or (0, 0, 0, 0, b""))[4] == b"hello" for _, p in wire.frames[since:]),
              "the program's datagram did not go far away")
        wire.datagram(FAR, 10, 7001, b"other port")
        wire.datagram(bytes([203, 0, 113, 8]), 9, 7001, b"other machine")
        wire.datagram(FAR, 9, 7001, b"the answer")
        wire.pump(0.5)
        mark = len(guest.seen)
        ask(reads, "fw read", "the port read again")
        got = guest.seen[mark:]
        check("fw got the answer" in got, "the answer from far away did not reach the program")
        check("other port" not in got and "other machine" not in got, "a datagram that was no answer came in")

        # A name's answer, first from a neighbour that was not asked.
        since = len(wire.frames)
        mark = len(guest.seen)
        guest.type("host kosmos.example")
        query = wire.wait(lambda dst, p: (U.udp_of(p) or (0,) * 5)[3] == 53, 5)
        check(query is not None, "no question was sent for a name")
        if query:
            _, server, sport, _, body = U.udp_of(query[1])

            def named(address):
                return (body[:2] + b"\x81\x80\0\1\0\1\0\0\0\0" + body[12:]
                        + b"\xc0\x0c\0\1\0\1\0\0\0\x3c\0\4" + bytes(address))
            wire.datagram(NEAR, 53, sport, named((6, 6, 6, 6)))
            wire.pump(0.3)
            wire.datagram(server, 53, sport, named((198, 51, 100, 4)))
            guest.wait_for("198.51.100.4", "the name's address")
            check("6.6.6.6" not in guest.seen[mark:], "a neighbour that was not asked answered for a name")

        # Telnet's port, asked for by another program.
        mark = len(guest.seen)
        ask('l, why = fs.listen("/Network", 23) print("fw " .. "port " .. tostring(l) .. " " .. tostring(why))',
                   "fw port ", "the port asked for")
        check("fw port nil" in guest.seen[mark:], "a program took Telnet's port")
        check(knock(NEAR, 4005) is not None, "Telnet stopped answering after its port was asked for")

        # Unfinished connections: 32 from one address.
        since = len(wire.frames)
        for n in range(100):
            wire.tcp(bytes([10, 9, 0, 9]), 10000 + n, 23, SYN, 1)
        wire.asked = (ROUTER, NEAR, bytes([10, 9, 0, 9]))
        wire.pump(4)
        mine = {a[2] for a in wire.answers(since) if a[0] == bytes([10, 9, 0, 9])}
        check(0 < len(mine) <= 32, "%d unfinished connections from one address were answered" % len(mine))

        # A flood from many, and then somebody real.
        for n in range(6000):
            wire.tcp(bytes([10, 9, 0, 20 + n % 200]), 20000 + n // 200, 23, SYN, 1)
            if n % 100 == 0:
                wire.pump(0.02)
        wire.asked = (ROUTER, NEAR)
        wire.pump(1)
        since = len(wire.frames)
        met = knock(NEAR, 4006, seconds=4)
        check(met is not None, "after a flood a neighbour's connection was not answered")
        if met:
            wire.tcp(NEAR, 4006, 23, ACK, 1001, met[3] + 1)
            wire.pump(4)
            said = b"".join(p[20 + (p[32] >> 4) * 4:] for _, p in wire.frames[since:]
                            if p[9] == 6 and p[22:24] == struct.pack("!H", 4006))
            check(len(said) > 0, "Telnet said nothing to a neighbour after the flood")
        ask('print("fw " .. "alive")', "fw alive", "the prompt after the flood")
    except Exception as e:                      # noqa: BLE001 - said below
        check(False, "the machine stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    check(" died: " not in seen, "something died: " + seen[seen.find(" died: ") - 80:][:300])

    fails = c.fails

    if fails:
        print("FAIL: %d of %d checks on what reaches the machine from outside:" % (len(fails), c.count))
        for f in fails:
            print("  " + f)
        print("--- the guest said ---\n" + seen[-2500:])
        return 1

    print("PASS: %d checks on what reaches the machine from outside (a neighbour reaches Telnet, ping and a "
          "program's port; from far away a scan finds nothing, ping is silent and only an answer comes in; "
          "forged addresses refused; Telnet's port kept; and a flood does not keep a neighbour out)" % c.count)
    return 0


if __name__ == "__main__":
    sys.exit(main())

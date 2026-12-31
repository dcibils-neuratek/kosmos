#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A cable that reaches no internet hands over to Wi-Fi, and takes over again
when it does (`docs/netadapters.html`, decision 3).

A PC with an Intel e1000e, whose cable goes to a router written here (QEMU's
`-netdev dgram`), and the simulated Wi-Fi radio, joined. The router answers
ARP and DHCP, and its DNS server as told:

- H1: it answers. Names are found through the cable, one that does not exist
  among them, and nothing moves.
- H2: it says it could ask nobody, which is what a home router says when its
  line is down. One name is not enough. After a second the network stack
  moves to Wi-Fi, and the page of the Wi-Fi network arrives.
- H3: it still cannot. The stack stays on Wi-Fi, and asks through the cable
  for the last name again.
- H4: it answers again, and the stack goes back to the cable.
- H5: a cable whose router gives no address. The stack moves to Wi-Fi, and
  goes back once an address is offered.

Usage: run_handover.py IMAGE
"""

import os
import re
import select
import socket
import struct
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402
import run_screenshot as R                                  # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

MAC = bytes.fromhex("525400a40001")
ROUTER = bytes([10, 9, 0, 1])
GUEST = bytes([10, 9, 0, 2])


def checksum(data):
    data += b"\0" * (len(data) % 2)
    total = sum(struct.unpack("!%dH" % (len(data) // 2), data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


class Router(threading.Thread):
    """`line`: whether names are answered. `gives`: whether addresses are."""

    def __init__(self, port, qemu_port):
        super().__init__(daemon=True)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", port))
        self.qemu = ("127.0.0.1", qemu_port)
        self.line = self.gives = True
        self.asked = []
        self.over = False

    def send(self, mac, kind, body):
        frame = mac + MAC + struct.pack("!H", kind) + body
        self.sock.sendto(frame + b"\0" * max(0, 60 - len(frame)), self.qemu)

    def udp(self, mac, to, sport, dport, body):
        packet = struct.pack("!HHHH", sport, dport, 8 + len(body), 0) + body
        head = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(packet), 0, 0, 64, 17, 0, ROUTER, to)
        head = head[:10] + struct.pack("!H", checksum(head)) + head[12:]
        self.send(mac, 0x0800, head + packet)

    def run(self):
        while not self.over:
            if select.select([self.sock], [], [], 0.2)[0]:
                self.frame(self.sock.recv(4096))

    def frame(self, f):
        mac, kind, body = f[6:12], struct.unpack("!H", f[12:14])[0], f[14:]
        if kind == 0x0806 and body[6:8] == b"\0\1" and body[24:28] == ROUTER:
            self.send(mac, 0x0806, struct.pack("!HHBBH", 1, 0x0800, 6, 4, 2) + MAC + ROUTER + body[8:18])
        elif kind == 0x0800 and body[9] == 17:
            sport, dport, size = struct.unpack("!HHH", body[20:26])
            data = body[28:20 + size]
            if dport == 67 and self.gives:
                self.dhcp(mac, data)
            elif dport == 53 and body[16:20] == ROUTER:
                self.dns(mac, sport, data)

    def dhcp(self, mac, d):
        options, at, said = d[240:], 0, {}
        while at < len(options) and options[at] != 255:
            if options[at] == 0:
                at += 1
                continue
            said[options[at]] = options[at + 2:at + 2 + options[at + 1]]
            at += 2 + options[at + 1]
        answer = {1: 2, 3: 5}.get(said.get(53, b"\0")[0])
        if answer:
            reply = (struct.pack("!BBBB4sHH", 2, 1, 6, 0, d[4:8], 0, 0x8000) + bytes(4) + GUEST + ROUTER
                     + bytes(4) + mac + bytes(10 + 192) + bytes([99, 130, 83, 99, 53, 1, answer, 54, 4])
                     + ROUTER + bytes([51, 4]) + struct.pack("!I", 86400) + bytes([1, 4, 255, 255, 255, 0, 3, 4])
                     + ROUTER + bytes([6, 4]) + ROUTER + b"\xff")
            self.udp(b"\xff" * 6, b"\xff" * 4, 67, 68, reply)

    def dns(self, mac, sport, q):
        at, labels = 12, []
        while q[at]:
            labels.append(q[at + 1:at + 1 + q[at]].decode())
            at += 1 + q[at]
        name, question = ".".join(labels), q[12:at + 5]
        self.asked.append((name, sport))
        if not self.line:
            code, answers = 2, b""
        elif name.startswith("nobody"):
            code, answers = 3, b""
        else:
            code = 0
            answers = b"\xc0\x0c" + struct.pack("!HHIH", 1, 1, 60, 4) + bytes([93, 184, 216, 34])
        self.udp(mac, GUEST, 53, sport,
                 q[:2] + struct.pack("!HHHHH", 0x8180 | code, 1, 1 if answers else 0, 0, 0) + question + answers)


def main():
    port, qemu_port = scratch.port(), scratch.port()
    router = Router(port, qemu_port)
    router.start()

    saved = R.X86_ARGS
    R.X86_ARGS = saved + [
        "-netdev", ("dgram,id=net0,local.type=inet,local.host=127.0.0.1,local.port=%d,"
                    "remote.type=inet,remote.host=127.0.0.1,remote.port=%d" % (qemu_port, port)),
        "-device", "e1000e,netdev=net0",
        "-fw_cfg", "name=opt/kosmos/wifi,string=simulated",
    ]

    try:
        guest = R.Guest(IMAGE, 120)
    finally:
        R.X86_ARGS = saved

    failed, checks = [], 0

    def check(ok, complaint, since=0):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint + ":\n" + guest.seen[since:][-900:])

    def until(pattern, since, seconds=30):
        end = time.monotonic() + seconds
        while time.monotonic() < end and not re.search(pattern, guest.seen[since:]):
            guest._read_available()
            time.sleep(0.1)
        return re.search(pattern, guest.seen[since:])

    def run(line, seconds=30):
        at = len(guest.seen)
        guest.type(line)
        until(r"ended, code \d+", at, seconds)
        return guest.seen[at:]

    CABLE = r"net: an address from DHCP: 10\.9\.0\.2 "
    RADIO = r"net: an address from DHCP: 10\.77\.0\.2 "
    MOVED = r"net: frames go through wire \d now; wire \d reaches no internet"

    try:
        guest.wait_for("kosmos> ", "a prompt")
        check(until(CABLE, 0), "no address through the cable")
        run('wifi join "Kosmos WPA2" kosmos-wifi', 60)

        at = len(guest.seen)
        check("one.example is 93.184.216.34" in run("host one.example"), "H1: a name was not found", at)
        run("host nobody.example")
        run("host nobody2.example")
        check("frames go through" not in guest.seen[at:], "H1: it moved although the cable answers", at)

        router.line = False
        at = len(guest.seen)
        run("host two.example")
        time.sleep(3)
        run("host two.example")
        check("frames go through" not in guest.seen[at:], "H2: one name was enough", at)
        run("host three.example")
        check(until(MOVED, at), "H2: it did not move to Wi-Fi", at)
        check(until(RADIO, at), "H2: no address through Wi-Fi", at)
        check("Hello from Kosmos Wi-Fi" in run("fetch http://10.77.0.1/", 40), "H2: no page through Wi-Fi", at)

        at, heard = len(guest.seen), len(router.asked)
        time.sleep(12)
        guest._read_available()
        again = router.asked[heard:]
        check("frames go through" not in guest.seen[at:], "H3: it went back to a cable that does not answer", at)
        check(1 <= len(again) <= 4 and set(again) == {("three.example", 40053)},
              "H3: asked through the cable: %r" % again, at)

        router.line = True
        at = len(guest.seen)
        check(until(r"net: the internet answers through wire \d again", at), "H4: it did not notice", at)
        check(until(CABLE, at), "H4: it did not go back to the cable", at)
        check("four.example is" in run("host four.example"), "H4: a name was not found", at)

        # The cable out and in, to a router that gives nothing.
        router.gives = False
        at = len(guest.seen)
        guest._qmp("set_link", {"name": "net0", "up": False})
        check(until(RADIO, at), "H5: no address through Wi-Fi with the cable out", at)
        at = len(guest.seen)
        guest._qmp("set_link", {"name": "net0", "up": True})
        check(until(r"net: no server gives an address through wire \d", at, 40), "H5: it kept asking the cable", at)
        check(until(RADIO, at), "H5: it did not go back to Wi-Fi", at)
        router.gives = True
        at = len(guest.seen)
        check(until(CABLE, at, 40), "H5: it did not take the address offered", at)
    except Exception as e:                                  # noqa: BLE001 - said below
        failed.append(str(e)[:600])
    finally:
        guest.close()
        router.over = True

    if failed:
        for f in failed:
            print("handover: FAIL: " + f)
        print("FAIL: %d of %d checks on a cable that reaches no internet" % (len(failed), checks))
        return 1

    print("PASS: %d checks on a cable that reaches no internet: Wi-Fi taken after two names, the cable asked "
          "again and taken back, and one that gives no address" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

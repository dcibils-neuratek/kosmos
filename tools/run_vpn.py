#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The VPN, end to end: `wgd` against wireguard-go (`docs/vpn.md` V4).

The machine is put on a wire of its own, as `run_tun.py` puts it - `-netdev
dgram`, every frame a UDP datagram on the Mac's loopback - at 10.9.0.2, and
this file is the router at 10.9.0.1. It is the VPN's server too: a WireGuard
datagram the machine sends to 10.9.0.1:51820 is handed to `wgpeer` -
wireguard-go on its user-space network stack - on the Mac's loopback, and
what `wgpeer` answers comes back to the machine as though from 10.9.0.1. So
every packet the machine puts on the wire passes through here and is kept.

Two key pairs are made fresh by `wgpeer -genkey`, and the machine boots into
`vpn check`, given its own private key and the server's public key. Inside
the tunnel `wgpeer` is 10.7.0.1, with a page on port 80 and a DNS server
that answers every name with 10.7.0.53 (`-serve`); the machine is 10.7.0.2.

  - the key kept in the keyring - on a disk made here, empty - and the
    public key it tells back the one
    `wgpeer` was given for the machine;
  - up: a handshake, and `wgd` telling the stack;
  - a page from 10.7.0.1, which only the tunnel reaches;
  - a name answered by the tunnel's DNS;
  - a megabyte through the tunnel, its rate said;
  - **nothing on the wire while the VPN is on but WireGuard to its server**
    (and multicast, which never leaves the segment, counted);
  - the server stopped, a connection tried: it goes to the server, sealed,
    or nowhere - never around the tunnel;
  - the VPN off, and `tun0` down with it.

  - and on again to the stopped server: connecting, never up, and with the
    kill switch what is tried then is dropped - only handshakes reach the
    wire.

The control (`testing.md`): `wgd` opening `tun0` without the kill switch,
and while it connects to the stopped server a connection and a datagram go
round the tunnel to the router - FAIL.

Usage: run_vpn.py IMAGE [WGPEER]
"""

import base64
import os
import re
import select
import socket
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

# A disk of its own, empty, for the keyring to keep the key on - made before
# the harness is imported, which reads `KOSMOS_DISK` then. A suite that
# imports this one for its router (`run_vpnwin.py`) has made its own first.
if not os.environ.get("KOSMOS_DISK"):
    WORK = scratch.directory("vpn")
    DISK = os.path.join(WORK, "disk.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", DISK, "32"], check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = DISK

import run_screenshot as R                                  # noqa: E402
import run_udp as U                                         # noqa: E402

GUEST = U.GUEST_IP
SERVER = U.PEER_IP
WG_PORT = 51820

LINES = [
    "vpn: key kept, public ",
    "vpn: asked up, ",
    "vpn: up in ",
    "vpn: the page came through the tunnel",
    "vpn: vpn.kosmos.test is 10.7.0.53, asked through the tunnel",
    "vpn: 1048576 bytes through the tunnel in ",
    "vpn: counted ",
    "vpn: the network changed, and the page came through",
    "vpn: a connection tried with the server gone",
    "vpn: connecting to a server gone, the kill switch dropped ",
    "vpn: off",
]


def b64(hexkey):
    """A key as a `.conf` writes it."""
    return base64.b64encode(bytes.fromhex(hexkey)).decode()


def genkey(wgpeer):
    out = subprocess.run([wgpeer, "-genkey"], capture_output=True, text=True, timeout=30)
    private, public = out.stdout.split()
    return private, public


class Router(U.Segment):
    """The segment, ARP answered, and WireGuard to 10.9.0.1:51820 handed to
    `wgpeer` on the loopback and its answers handed back."""

    def __init__(self, ours, theirs, peer_port):
        super().__init__(ours, theirs)
        self.proxy = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.proxy.bind(("127.0.0.1", 0))
        self.peer = ("127.0.0.1", peer_port)
        self.guest_port = None
        self.seen = 0
        self.lock = threading.Lock()
        self.trace = []             # (when, "out" or "in", bytes), for KOSMOS_VPN_TRACE
        self.cut_until = 0.0        # the wire cut until then (V6)
        self.rebind = False         # and back from another port to the server
        self.rebound = None         # the port it came back from

    def cut(self, seconds):
        """Nothing through for `seconds`, then this machine on another port
        as the server sees it: the network changed under the tunnel."""
        with self.lock:
            self.cut_until = time.monotonic() + seconds
            self.rebind = True

    def step(self):
        cutting = time.monotonic() < self.cut_until

        if not cutting and self.rebind:
            self.proxy.close()
            self.proxy = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            self.proxy.bind(("127.0.0.1", 0))
            self.rebind = False
            self.rebound = self.proxy.getsockname()[1]

        ready, _, _ = select.select([self.rx, self.proxy], [], [], 0.05)

        if self.rx in ready:
            self.pump(0.001)

            with self.lock:
                fresh = self.frames[self.seen:]
                self.seen = len(self.frames)

            for _, p in fresh:
                u = U.udp_of(p)
                if cutting:
                    continue
                if u and u[1] == SERVER and u[3] == WG_PORT and u[0] == GUEST:
                    self.guest_port = u[2]
                    self.proxy.sendto(u[4], self.peer)
                    self.trace.append((time.monotonic(), "out", len(u[4])))

        # Every datagram `wgpeer` has sent, not one: a window's worth of
        # segments arrives together, and forwarding one a step held a
        # megabyte to 0.13 MB/s (`testing.md` 18.1040).
        while self.proxy in ready:
            try:
                data, _ = self.proxy.recvfrom(4096, socket.MSG_DONTWAIT)
            except (BlockingIOError, OSError):
                break
            if self.guest_port and self.guest_mac and not cutting:
                self.udp(self.guest_mac, GUEST, WG_PORT, self.guest_port, data)
                self.trace.append((time.monotonic(), "in", len(data)))


def kind(p):
    """What a packet the machine put on the wire is, for the leak check."""
    u = U.udp_of(p)

    if p[16] >= 224 and p[16] <= 239:
        return "multicast"
    if u and u[0] == GUEST and u[1] == SERVER and u[3] == WG_PORT:
        return "wireguard"
    return "%d.%d.%d.%d proto %d" % (p[16], p[17], p[18], p[19], p[9])


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    wgpeer = sys.argv[2] if len(sys.argv) > 2 else "build/host/wgpeer"
    fails, said = [], {}

    server_private, server_public = genkey(wgpeer)
    guest_private, guest_public = genkey(wgpeer)
    peer_port = scratch.port()
    peer = subprocess.Popen([wgpeer, "-port", str(peer_port), "-private", server_private,
                             "-peer", guest_public, "-address", "10.7.0.1",
                             "-allowed", "10.7.0.2/32", "-serve"],
                            stdout=subprocess.PIPE, text=True,
                            stderr=open(os.environ["WGPEER_TRACE"], "w")
                            if os.environ.get("WGPEER_TRACE") else subprocess.STDOUT)
    if peer.stdout.readline().strip() != "wgpeer: ready":
        peer.kill()
        print("FAIL: wgpeer did not start")
        return 1

    # A provider's file on the disk, for `vpn import` at the prompt.
    prompt_private, _ = genkey(wgpeer)
    conf = os.path.join(os.path.dirname(os.environ["KOSMOS_DISK"]), "prov.conf")
    with open(conf, "w") as f:
        f.write("[Interface]\nPrivateKey = %s\nAddress = 10.8.0.2/32\n\n[Peer]\n"
                "PublicKey = %s\nAllowedIPs = 0.0.0.0/0\nEndpoint = 10.9.0.1:51820\n"
                % (b64(prompt_private), b64(server_public)))
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "put", os.environ["KOSMOS_DISK"], conf, "/Home/prov.conf"],
                   check=True, capture_output=True, cwd=ROOT)

    ours, theirs = scratch.port(), scratch.port()
    seg = Router(ours, theirs, peer_port)
    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, saved + [
        "-netdev", "dgram,id=net0,local.type=inet,local.host=127.0.0.1,local.port=%d,"
                   "remote.type=inet,remote.host=127.0.0.1,remote.port=%d" % (theirs, ours),
        "-device", R.device(image, "net") + ",netdev=net0",
        "-fw_cfg", "name=opt/kosmos/net_address,string=10.9.0.2/24,,10.9.0.1",
        "-fw_cfg", "name=opt/kosmos/boot,string=vpn check %s %s"
                   % (b64(guest_private), b64(server_public)),
    ])

    stop = threading.Event()

    def route():
        while not stop.is_set():
            seg.step()

    try:
        guest = R.Guest(image, 180)
    finally:
        setattr(R, board, saved)

    routing = threading.Thread(target=route, daemon=True)
    routing.start()
    marks = {}
    life = False
    prompt = None
    back = False

    def mark(name):
        with seg.lock:
            marks[name] = len(seg.frames)

    try:
        guest.wait_for("vpn: asked up, ", "asked the VPN up")
        mark("up")
        guest.wait_for("vpn: change the network", "came to the network's change")
        seg.cut(2.0)
        guest.wait_for("vpn: stop the peer", "came to the peer's stopping")
        mark("stopped")
        peer.kill()
        guest.wait_for_line("vpn: check done, ", "finished the check")
        mark("done")
        guest.wait_for("net: tun0 down", "took tun0 down")

        # **Held, and `wgd` ended** (V6): the life line takes `tun0` down
        # with it, and the stack's hold - which outlives it - keeps what is
        # tried after it off the card.
        guest.wait_for("vpn: held, stop wgd", "held, ready for wgd to stop")

        # **`vpn` at the prompt** (V6's owed suite): a provider's file kept,
        # listed, forgotten, and the list empty again.
        at = len(guest.seen)
        guest.type("vpn import /Home/prov.conf prov")
        kept = guest.wait_for_line("vpn: kept prov, ", "vpn import", since=at)
        at = len(guest.seen)
        guest.type("vpn")
        listed = guest.wait_for_line("vpn: prov ", "vpn listing prov", since=at)
        at = len(guest.seen)
        guest.type("vpn remove prov")
        guest.wait_for("vpn: prov forgotten", "vpn remove", since=at)
        at = len(guest.seen)
        guest.type("vpn")
        guest.wait_for("vpn: none kept", "vpn listing none", since=at)
        prompt = (kept, listed)
        back = False
        down_before = guest.seen.count("net: tun0 down")
        mark("held")
        guest.type("kill wgd")
        guest.wait_for("net: tun0 down", "the life line taking tun0 down",
                       since=guest.seen.rfind("vpn: held, stop wgd"))
        life = guest.seen.count("net: tun0 down") > down_before
        guest.type('local c = fs.connect("/Network", string.char(203, 0, 113, 5), 80, true) '
                   'local u = fs.udp("/Network", 0) if u then u:send(string.char(203, 0, 113, 5), '
                   '7, "with wgd gone") end sys.sleep(500) print("HELD" .. "TRIED", c ~= nil)')
        guest.wait_for("HELDTRIED", "a connection tried with wgd gone")
        time.sleep(1)
        mark("tried")

        # **And started again** (`docs/restart.md`, step 4): init brings
        # `wgd` back, and it brings back the VPN that was on - left with the
        # stack, which outlived it - with the hold never let go.
        at = guest.seen.rfind("vpn: held, stop wgd")
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            again = guest.seen.find("wgd: started again; the VPN that was on, again", at)
            if (again >= 0 and "init: the VPN started again" in guest.seen[at:]
                    and guest.seen.find("net: tun0 at ", again) >= 0):
                back = True
                break
            time.sleep(0.2)
    except Exception as e:                      # noqa: BLE001 - said below
        fails.append("the check did not finish: %s: %s" % (type(e).__name__,
                                                          str(e).splitlines()[0]))
    finally:
        stop.set()
        routing.join(2)
        seen = guest.seen
        guest.close()
        if peer.poll() is None:
            peer.kill()

    lines = [l.strip() for l in seen.splitlines() if l.strip().startswith("vpn:")]

    for want in LINES:
        got = [l for l in lines if l.startswith(want)]
        if not got:
            fails.append("the machine never said %r" % want)
        else:
            said[want] = got[0]

    for l in lines:
        if "FAIL" in l:
            fails.append("the machine said " + l)

    done = re.search(r"vpn: check done, (\d+) failed", seen)
    if done and done.group(1) != "0":
        fails.append("the machine's own check failed %s" % done.group(1))

    kept = said.get(LINES[0], "")
    if kept and kept[len(LINES[0]):] != guest_public:
        fails.append("the public key told back is not the one wgpeer was given")

    if "wgd: up, a session with the server" not in seen:
        fails.append("wgd never said it was up")

    frames = seg.frames
    up, stopped, end = marks.get("up"), marks.get("stopped"), marks.get("done")
    multicast = 0

    if up is not None and stopped is not None:
        wire = [kind(p) for _, p in frames[up:stopped]]
        other = sorted(set(k for k in wire if k not in ("wireguard", "multicast")))
        multicast = wire.count("multicast")
        if other:
            fails.append("with the VPN on, these reached the wire around it: " + ", ".join(other))
        # The machine's own datagrams: an acknowledgement for every two of
        # the megabyte's 760 segments, and the page.
        if wire.count("wireguard") < 380:
            fails.append("only %d WireGuard datagrams for a megabyte and a page"
                         % wire.count("wireguard"))

    if stopped is not None and end is not None:
        wire = [kind(p) for _, p in frames[stopped:end]]
        other = sorted(set(k for k in wire if k not in ("wireguard", "multicast")))
        if other:
            fails.append("with the server stopped, these went around the tunnel: "
                         + ", ".join(other))
        if "wireguard" not in wire:
            fails.append("with the server stopped, nothing went to it at all - not the "
                         "sealed connection, not a handshake")

    held, tried = marks.get("held"), marks.get("tried")

    if held is not None and tried is not None:
        if not life:
            fails.append("wgd ended, and tun0 was not taken down with it")
        wire = [kind(p) for _, p in frames[held:tried]]
        other = sorted(set(k for k in wire if k not in ("wireguard", "multicast")))
        if other:
            fails.append("with wgd gone, these reached the wire: " + ", ".join(other))
        if "net: held" not in seen:
            fails.append("the stack never said it was held")
        if "net: no longer held" in seen[seen.rfind("vpn: held, stop wgd"):]:
            fails.append("the hold let go when wgd ended")

    if not back:
        fails.append("wgd, killed, was not started again with the VPN that was on")

    if prompt is None:
        fails.append("vpn at the prompt did not import, list and remove a provider's file")
    elif not prompt[0].startswith("everything through 10.9.0.1:51820"):
        fails.append("vpn import said: " + prompt[0])

    if marks.get("done") is not None and seg.rebound is None:
        fails.append("the wire was never cut and brought back from another port")

    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    rate = said.get(LINES[5], "")

    if os.environ.get("KOSMOS_VPN_TRACE"):
        with open(os.environ["KOSMOS_VPN_TRACE"], "w") as f:
            for when, way, n in seg.trace:
                f.write("%.6f %s %d\n" % (when, way, n))

    if fails and os.environ.get("KOSMOS_VPN_LOG"):
        with open(os.environ["KOSMOS_VPN_LOG"], "w") as f:
            f.write(seen)

    if fails:
        print("FAIL: %d checks on the VPN, wgd against wireguard-go:" % len(fails))
        for f in fails:
            print("  " + f)
        tail = [l for l in seen.splitlines() if re.match(r"\s*(vpn|wgd|net)", l)]
        print("  the machine said: " + " | ".join(tail[-16:]))
        return 1

    print("PASS: 23 checks on the VPN, wgd against wireguard-go (the key kept and its "
          "public key told back; %s; a page and a name through the tunnel; %s; "
          "nothing on the wire but WireGuard to its server while on, %d multicast; "
          "the server stopped and nothing around the tunnel; on again to it and the kill "
          "switch dropping what was tried; off, and tun0 down; held, wgd ended, tun0 "
          "down with it and nothing on the wire after, then wgd started again by init and "
          "the VPN that was on with it; %s; vpn at the prompt importing, "
          "listing and removing a provider's file)"
          % (said.get(LINES[2], "up"), rate[len("vpn: "):] if rate else "a megabyte",
             multicast, said.get(LINES[7], "the network changed")[len("vpn: "):]))
    return 0


if __name__ == "__main__":
    sys.exit(main())

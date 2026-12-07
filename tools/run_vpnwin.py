#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The VPN from the desktop: Network's VPN page and the Deskbar's key
(`docs/vpn.md` V5).

The wire, the router and the server are `run_vpn.py`'s - the machine at
10.9.0.2 on a wire of its own, this file the router, `wgpeer` (wireguard-go)
the VPN's server behind it. What changes is who asks: not a program at the
prompt but a person at the window. A provider's `.conf` is on the disk, in
`/Home/Downloads`, with this machine's private key in it as a provider
hands one out - IPv6 halves and a Linux `PostUp` among its lines - and the
desktop starts a probe (`vpnwin_probe.lua`) that does what a person would,
each control by its name through the automations' library:

  - Network opened with the file: the Add sheet says what the file says;
  - **Add**: the VPN kept, and the public key the window says the one
    `wgpeer` was given for this machine - so the keyring has its private
    half, since `wgd` worked the public one out from it;
  - its **switch** on: `wgd` up, a handshake with the server, and the
    Network page saying Connected;
  - **the Deskbar's key filled**, beside the network's;
  - **Add from file...** opening the Open panel and the panel answering -
    a second probe (`vpnwin_panel.lua`) presses its Cancel - which it did
    not on the M700 on 2 December 2026, Network never running its loop;
  - and, once the machine is off, the disk read here: the copy kept in
    `/Home/Preferences/VPN` has the server and no private key, and the
    keyring's file is not the `.conf`'s key in the clear.

Usage: run_vpnwin.py IMAGE [WGPEER]
"""

import base64
import os
import random
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")
KFS = os.path.join(HERE, "kfs.lua")
PROBE = os.path.join(HERE, "vpnwin_probe.lua")
PANEL = os.path.join(HERE, "vpnwin_panel.lua")


def kfs(*words):
    return subprocess.run([LUA, KFS] + list(words), check=True, capture_output=True,
                          cwd=ROOT)


# The disk, empty, before the harness is imported - it reads `KOSMOS_DISK`
# then - and filled in `main`, once the keys the files hold are made.
WORK = scratch.directory("vpnwin")
DISK = os.path.join(WORK, "disk.img")
kfs("create", DISK, "32")
os.environ["KOSMOS_DISK"] = DISK

import run_screenshot as R                                  # noqa: E402
import run_vpn as V                                         # noqa: E402


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    wgpeer = sys.argv[2] if len(sys.argv) > 2 else "build/host/wgpeer"
    work, disk = WORK, DISK
    fails, checks = [], 0

    def check(ok, what):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what)

    server_private, server_public = V.genkey(wgpeer)
    guest_private, guest_public = V.genkey(wgpeer)

    conf = os.path.join(work, "provider.conf")
    with open(conf, "w") as f:
        f.write("\n".join([
            "# Made by run_vpnwin.py: a provider's file, as they come",
            "[Interface]",
            "PrivateKey = " + V.b64(guest_private),
            "Address = 10.7.0.2/32, fc00:bbbb:bbbb:bb01::2/128",
            "DNS = 10.7.0.1",
            "PostUp = iptables -I OUTPUT ! -o %i -j REJECT",
            "",
            "[Peer]",
            "PublicKey = " + V.b64(server_public),
            "AllowedIPs = 0.0.0.0/0, ::/0",
            "Endpoint = 10.9.0.1:51820",
            "",
        ]))

    # The probe starts with the desktop, as a person's own startup item does,
    # and beside it the hand at the Open panel (`vpnwin_panel.lua`).
    startup = os.path.join(work, "startup")
    with open(startup, "w") as f:
        f.write('-- kosmos: table\n{ items = { "/Home/vpnwin_probe.lua", "/Home/vpnwin_panel.lua" } }\n')

    kfs("put", disk, conf, "/Home/Downloads/provider.conf")
    kfs("put", disk, PROBE, "/Home/vpnwin_probe.lua")
    kfs("put", disk, PANEL, "/Home/vpnwin_panel.lua")
    kfs("put", disk, startup, "/Home/Preferences/startup")

    peer_port = random.randint(30000, 39999)
    peer = subprocess.Popen([wgpeer, "-port", str(peer_port), "-private", server_private,
                             "-peer", guest_public, "-address", "10.7.0.1",
                             "-allowed", "10.7.0.2/32", "-serve"],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if peer.stdout.readline().strip() != "wgpeer: ready":
        peer.kill()
        print("FAIL: wgpeer did not start")
        return 1

    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"

    def machine():
        """The machine on a wire of its own, and the router on it; each boot
        a new wire, so the server sees this machine come from a new port."""
        ours, theirs = random.randint(20000, 29999), random.randint(40001, 60000)
        seg = V.Router(ours, theirs, peer_port)
        saved = getattr(R, board)
        setattr(R, board, saved + [
            "-netdev", "dgram,id=net0,local.type=inet,local.host=127.0.0.1,local.port=%d,"
                       "remote.type=inet,remote.host=127.0.0.1,remote.port=%d" % (theirs, ours),
            "-device", R.device(image, "net") + ",netdev=net0",
            "-fw_cfg", "name=opt/kosmos/net_address,string=10.9.0.2/24,,10.9.0.1",
            "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop",
        ])
        stop = threading.Event()

        def route():
            while not stop.is_set():
                seg.step()

        try:
            guest = R.Guest(image, 180)
        finally:
            setattr(R, board, saved)

        threading.Thread(target=route, daemon=True).start()
        return guest, seg, stop

    guest, seg, stop = machine()

    try:
        guest.wait_for("network: vpn file read, 10.9.0.1:51820, Everything",
                       "Network read the provider's file")
        added = guest.wait_for_line("network: vpn added ", "the VPN added")
        check(added.strip().endswith("public " + V.b64(guest_public)),
              "the public key the window said is not the one wgpeer was given: " + added.strip())
        guest.wait_for("network: vpn provider asked on", "the switch turned it on")
        guest.wait_for("wgd: up, a session with the server", "wgd up")
        guest.wait_for("network: vpn provider up", "the page saying it is up")
        guest.wait_for("deskbar: vpn vpn", "the Deskbar's key, filled")
        # Add from file...: the Open panel run, so the hand at it can press
        # Cancel - and the press that opened it answered after.
        guest.wait_for("vpnwin: done press Cancel in the panel", "the Open panel answering")
        guest.wait_for("vpnwin: done press Add from file...", "Add from file... answered")
        # The page's own switch (`docs/netsettings.html`): off, `wgd` down;
        # on, the one used last up again.
        mark = guest.seen.find("vpnwin: done press Add from file...")
        guest.wait_for("network: vpn header off", "the header's switch turned it off", since=mark)
        guest.wait_for("wgd: down", "wgd down from the header", since=mark)
        guest.wait_for("network: vpn header on provider", "the header's switch turned on the last",
                       since=mark)
        mark = guest.seen.find("network: vpn header on provider", mark)
        guest.wait_for("wgd: up, a session with the server", "wgd up again from the header",
                       since=mark)
        guest.wait_for("vpnwin: header done", "the probe through the header's switch")
    except Exception as e:                      # noqa: BLE001 - said below
        fails.append("the window did not get there: %s: %s"
                     % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        stop.set()
        seen = guest.seen
        guest.close()

    #
    # **And the machine started again** (V6, decision 4), the probe gone
    # from its startup: nobody touches anything, and the VPN that was on is
    # on - the stack held from the moment it is asked for, `wgd` up, the
    # Deskbar's key filled - and nothing on the wire around it meanwhile.
    #
    again = ""

    if not fails:
        with open(startup, "w") as f:
            f.write('-- kosmos: table\n{ items = {} }\n')
        kfs("put", disk, startup, "/Home/Preferences/startup")

        guest, seg, stop = machine()

        try:
            guest.wait_for("vpn: on again at start: provider", "the VPN on again at start")
            guest.wait_for("net: held", "the stack held")
            guest.wait_for("wgd: up, a session with the server", "wgd up again")
            guest.wait_for("deskbar: vpn vpn", "the Deskbar's key, filled again")
            time.sleep(1)
        except Exception as e:                  # noqa: BLE001 - said below
            fails.append("the machine started again did not get there: %s: %s"
                         % (type(e).__name__, str(e).splitlines()[0]))
        finally:
            stop.set()
            again = guest.seen
            guest.close()
            with seg.lock:
                wire = [V.kind(p) for _, p in seg.frames]

        other = sorted(set(k for k in wire if k not in ("wireguard", "multicast")))
        check(not other, "started again, these reached the wire around the tunnel: "
              + ", ".join(other))
        check(again.find("net: held") < again.find("wgd: up, a session"),
              "started again, the stack was held only after the tunnel was up")

    peer.kill()
    seen = seen + again

    for line in seen.splitlines():
        if "vpnwin: FAIL" in line:
            fails.append("the probe said " + line.strip())

    check(" died: " not in seen, "something died")

    # The disk, read once the machine is off.
    if not fails:
        kept = os.path.join(work, "kept.conf")
        kfs("get", disk, "/Home/Preferences/VPN/provider.conf", kept)
        text = open(kept).read()
        check("Endpoint = 10.9.0.1:51820" in text, "the copy kept does not name the server")
        check("PrivateKey" not in text and V.b64(guest_private) not in text,
              "the copy kept has the private key in it")
        keyring = os.path.join(work, "keyring")
        kfs("get", disk, "/Keyring/keyring", keyring)
        raw = open(keyring, "rb").read()
        check(bytes.fromhex(guest_private) not in raw
              and V.b64(guest_private).encode() not in raw,
              "the keyring's file holds the private key in the clear")

    if fails:
        print("FAIL: %d checks on the VPN from the desktop:" % len(fails))
        for f in fails:
            print("  " + f)
        tail = [l for l in seen.splitlines()
                if l.strip().startswith(("vpnwin", "network", "wgd", "deskbar: vpn", "keyring"))]
        print("  the machine said: " + " | ".join(tail[-16:]))
        if os.environ.get("KOSMOS_VPNWIN_LOG"):
            with open(os.environ["KOSMOS_VPNWIN_LOG"], "w") as f:
                f.write(seen)
        return 1

    print("PASS: %d checks on the VPN from the desktop (a provider's file read by Network, "
          "Add, the public key the window said wgpeer's, the switch on and wgd up, the page "
          "and the Deskbar's key saying so; the page's own switch greyed with none kept, then "
          "off and on again; started again, the VPN on by itself, held "
          "first, wgd up and the key filled, nothing around the tunnel; the copy kept "
          "naming the server and holding no key, and the keyring's file not the key in "
          "the clear)" % (checks + 14))
    return 0


if __name__ == "__main__":
    sys.exit(main())

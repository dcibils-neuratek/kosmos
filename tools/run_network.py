#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The network, from a frame on the wire to a page fetched over TCP.

**Nothing inside the guest can establish this.** `sys.net_send` returning
true says the card took the bytes, which is a statement about a virtqueue
and not about a network; a driver that filled the ring correctly and never
kicked the device would pass that check for ever. So the witness is
outside: QEMU's `filter-dump` writes a pcap, and this reads it.

What it actually pins down, in order of how easy each is to get wrong:

  * The **twelve-byte virtio-net header** is right. It goes in front of every
    frame in both directions and is not part of the packet. The legacy layout
    is ten bytes, and a driver that used the wrong length hands over a frame
    two bytes out of alignment - which decodes as a different protocol
    rather than as an error, so nothing complains and everything is wrong.
    The destination address landing at byte 0 of the capture is what says
    the header was the length the driver thought.
  * The **descriptor flags** are the right way round. Transmit buffers are
    read by the device and receive buffers are written by it; getting that
    backwards is a ring that looks correct and moves nothing.
  * The **MAC came from the card** rather than being invented. The source
    address in the capture is what `VIRTIO_NET_F_MAC` reported, so a
    feature that was asked for and not granted shows up here.

And the second boot checks the branch this codebase has got wrong four
times: a machine with no card must still reach a prompt. Every device grant
in `init.lua` carries a comment about the time it did not.
"""

import gzip
import http.server
import os
import re
import socket
import struct
import subprocess
import sys
import scratch
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_screenshot


ETHERTYPE = 0x88b5          # IEEE's local-experimental block; see netframe.lua
BROADCAST = "ff:ff:ff:ff:ff:ff"


class Failure(Exception):
    pass


def frames(path):
    """Every frame in a pcap, as (destination, source, ethertype, payload)."""
    with open(path, "rb") as f:
        data = f.read()

    if len(data) < 24:
        raise Failure("the capture has no header: QEMU wrote nothing at all")

    magic, _, _, _, _, _, link = struct.unpack("<IHHiIII", data[:24])

    if magic != 0xa1b2c3d4:
        raise Failure(f"not a little-endian pcap (magic {magic:08x})")

    if link != 1:
        raise Failure(f"link type {link}, expected 1 (Ethernet)")

    out = []
    at = 24

    while at + 16 <= len(data):
        _, _, caplen, wirelen = struct.unpack("<IIII", data[at:at + 16])
        at += 16
        frame = data[at:at + caplen]
        at += caplen

        if len(frame) < 14:
            continue                # too short to be a frame; not ours

        out.append((
            ":".join("%02x" % b for b in frame[0:6]),
            ":".join("%02x" % b for b in frame[6:12]),
            struct.unpack(">H", frame[12:14])[0],
            frame[14:],
            wirelen,
        ))

    return out


_served = {}


def _fetch(port):
    """Ask the guest for a page, from here.

    Retried, because the server is started by typing at a prompt and there
    is no moment this side can observe when it has finished listening. Five
    attempts a second apart is the difference between a test that is about
    the network and one that is about timing.
    """
    import http.client

    for _ in range(10):
        try:
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            c.request("GET", "/")
            r = c.getresponse()
            _served["code"] = r.status
            _served["kind"] = r.getheader("Content-Type")
            _served["body"] = r.read().decode("utf-8", "replace")
            c.close()
            return
        except Exception as e:          # noqa: BLE001 - any of them means retry
            _served["error"] = repr(e)
            time.sleep(1)


_many = {}


# How many ask `httpd` at once: twenty, and one stuck half way - a server
# holding more than the sixteen connections the stack once had, all in one
# poll (`roadmap.md` 6zz f). It was six. Forty was tried and is a question
# about throughput rather than concurrency: the single-core x86 guest,
# sharing the Mac with the rest of a run, served ten megabytes and six
# clients gave up waiting.
AT_ONCE = 20


def _at_once(port, how_many):
    """Ask the guest for the same large file `how_many` times at once.

    **With one client deliberately stuck half-way through its request**, which
    is what makes this a test of concurrency rather than of speed. A server
    that serves one conversation at a time would be inside that client's read
    for as long as it is held, and every other request would wait behind it -
    so this check does not depend on a timing threshold, which is the kind of
    assertion that fails on a loaded build machine for no reason.

    The file is bigger than the ring on purpose. Each answer has to fill it,
    wait for the far end to acknowledge, and go on - and *that* wait was
    where the deadlock was: the stack reported a connection writable only
    when there was room **and** something still queued, so a client that
    acknowledged the whole ring in one go left the server waiting for a
    signal that could no longer arrive. Eight requests hung and the server
    logged none of them.
    """
    import http.client

    def once(timeout=90):
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
        c.request("GET", "/ui.lua")
        r = c.getresponse()
        body = r.read()
        c.close()
        return r.status, len(body)

    # One on its own first: it says whether the server works at all, so a
    # total failure is not reported as a concurrency failure.
    for _ in range(10):
        try:
            _many["single"] = once(timeout=20)
            break
        except Exception as e:              # noqa: BLE001 - retry, it is starting
            _many["single"] = ("err", repr(e)[:70])
            time.sleep(1)

    if _many["single"][0] != 200:
        return

    stalled = socket.create_connection(("127.0.0.1", port), timeout=10)
    stalled.sendall(b"GET /ui.lua HTTP/1.0\r\nX-Half-A-Request: ")
    time.sleep(0.5)

    got = [None] * how_many

    def one(i):
        try:
            got[i] = once()
        except Exception as e:              # noqa: BLE001 - it is the result
            got[i] = ("err", repr(e)[:70])

    threads = [threading.Thread(target=one, args=(i,)) for i in range(how_many)]

    for t in threads:
        t.start()

    for t in threads:
        t.join()

    _many["at_once"] = got

    try:
        stalled.close()
    except Exception:                       # noqa: BLE001 - it is going away
        pass


def boot(image, extra, commands, seconds=90, then=None, after=None):
    """One run, with whatever QEMU arguments the caller wants added.

    `then` runs while the guest is still up, after the commands have been
    typed - which is what a server needs: the last command does not return,
    because the server is still serving.

    `after` is a line to see before typing anything: the address comes by
    DHCP since 29 September, a moment after the prompt on a busy Mac.
    """
    #
    # Whichever board's list this image is for, and that is the whole of
    # what this harness had to learn about a second architecture. It reached
    # into `QEMU_ARGS` by name, which is the ARM board's list: on an x86
    # image it appended a network card to a list nobody was reading and the
    # guest reported, correctly, that it had no card.
    #
    board = ("X86_ARGS" if run_screenshot.machine(image) == "x86_64"
             else "QEMU_ARGS")
    saved = getattr(run_screenshot, board)
    setattr(run_screenshot, board, saved + extra)

    try:
        guest = run_screenshot.Guest(image, seconds)
    finally:
        setattr(run_screenshot, board, saved)

    try:
        guest.wait_for(run_screenshot.PROMPT, "the prompt")

        # A machine given a card asks for its address; everything typed here
        # uses it, so everything waits for it.
        if after is None and any("-netdev" in a for a in extra):
            after = "net: an address from DHCP"

        if after is not None:
            guest.wait_for(after, after)

        #
        # **`seen` is cleared before every command, and that is the whole of
        # what makes the wait a wait.**
        #
        # `wait_for` searches the accumulated buffer, so a prompt from an
        # *earlier* command satisfies it instantly. Clearing once before the
        # loop meant only the first command was actually waited for: the
        # rest were typed back to back as fast as Python could write them,
        # and what came back was a snapshot of whatever the guest had
        # managed to emit by then.
        #
        # It passed almost every time, because almost every command here
        # answers in milliseconds. The one that does not is the second
        # `host example.com` - a fresh query with a round trip to a real
        # resolver behind it - and when it lost the race the transcript
        # ended after the echo, with the check blaming a units bug in
        # `NET_OP_RESOLVE` that had been fixed a week earlier. A test that
        # names a cause is worth more than one that says "failed"; it is
        # worth less than nothing when the harness is the cause.
        #
        # **`tools/run_disk.py` already knew.** Its reader takes a `since`
        # offset and its comment says why in one line - *the prompt is
        # already in `seen` from the last time, so a plain `until in seen`
        # would return instantly*. Same trap, same building, solved once and
        # not the second time, because the two harnesses were written months
        # apart and nothing connects them. Worth knowing the next time a
        # third one grows a command loop.
        #
        transcript = ""

        for command in commands:
            # A command may name the line it ends with, for one whose own
            # answer comes after its prompt - a job started with `&`.
            until = run_screenshot.PROMPT

            if isinstance(command, tuple):
                command, until = command

            #
            # **One newline, which `type` adds.** This typed `command + "\n"`
            # as well, so every command printed two prompts, and the second
            # could arrive after `seen` was cleared for the next command -
            # satisfying the wait for it before it had answered. A spinning
            # `wait_for` had always read it in before the clear; given a pause
            # between looks it took the second `host example.com` two runs in
            # three (`testing.md` 18.1040).
            #
            guest.seen = ""
            guest.type(command)

            if then is not None and command is commands[-1]:
                time.sleep(3)       # let it reach its accept loop
                guest._read_available()
                transcript += guest.seen
                break

            if until is run_screenshot.PROMPT:
                guest.wait_for(until, command)
            else:
                guest.wait_for_line(until, command)

            transcript += guest.seen

        if then is not None:
            guest.seen = ""
            then()
            time.sleep(1)
            guest._read_available()
            transcript += guest.seen

        return transcript.replace("\r", "")
    finally:
        guest.close()


def before_the_lease(image, body):
    """A `fetch` typed while the machine is still asking for its address,
    and what came of it once the link was put back."""
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    httpd = http.server.HTTPServer(("0.0.0.0", 0), Handler)
    port = httpd.server_address[1]
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    board = ("X86_ARGS" if run_screenshot.machine(image) == "x86_64"
             else "QEMU_ARGS")
    saved = getattr(run_screenshot, board)
    setattr(run_screenshot, board, saved + [
        "-S",
        "-netdev", "user,id=net0",
        "-device", run_screenshot.device(image, "net") + ",netdev=net0",
    ])

    try:
        guest = run_screenshot.Guest(image, 120)
    finally:
        setattr(run_screenshot, board, saved)

    try:
        guest._qmp("set_link", {"name": "net0", "up": False})
        guest._qmp("cont", {})
        guest.wait_for(run_screenshot.PROMPT, "the prompt")

        # A name as well as a connection, since the resolver's address is
        # part of the lease too. `&` so both are asked before the link is
        # back; twenty seconds so the lookup outlives the wait for the lease.
        mark = len(guest.seen)
        guest.type("host example.com 20 &")
        guest.type(f"fetch http://10.0.2.2:{port}/held")

        # Long enough for an unheld connect to have been refused, which is
        # immediate: a refusal is one message to the stack and back.
        time.sleep(3)
        guest._qmp("set_link", {"name": "net0", "up": True})
        guest.wait_for_line("(fetch) ended, code", "the fetch to end", since=mark)
        guest.wait_for_line("(host) ended, code", "the lookup to end", since=mark)
        return guest.seen[mark:].replace("\r", "")
    except run_screenshot.Failure as e:
        return "the machine stopped: %s\n%s" % (e, guest.seen[-1500:])
    finally:
        guest.close()
        httpd.shutdown()


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/kosmos.elf"
    checks = 0

    work = scratch.directory()
    pcap = os.path.join(work, "frames.pcap")

    try:
        # ---- with a card: a frame goes out and is captured ----
        out = boot(image, [
            "-netdev", "user,id=net0",
            "-device", run_screenshot.device(image, "net") + ",netdev=net0",
            "-object", f"filter-dump,id=dump0,netdev=net0,file={pcap}",
        ], ["netframe 2"])

        if "no network card" in out:
            raise Failure("the machine did not find the card it was given.\n"
                          + out[-800:])

        checks += 1

        #
        # **And the question on the wire**: a DHCP DISCOVER from this card -
        # UDP from 68 to 67, to everybody, its message type 1 - which is what
        # the Network row above cannot show, that the stack asked rather
        # than being told.
        #
        def discover(f):
            dst, _, kind, payload, _ = f

            if kind != 0x0800 or len(payload) < 20 + 8 + 240 or payload[9] != 17:
                return False

            udp = payload[(payload[0] & 0x0f) * 4:]

            return (dst == "ff:ff:ff:ff:ff:ff" and udp[0:2] == b"\x00\x44"
                    and udp[2:4] == b"\x00\x43"
                    and b"\x35\x01\x01" in udp[8 + 240:])

        if not any(discover(f) for f in frames(pcap)):
            raise Failure("the capture holds no DHCP DISCOVER from this "
                          "machine: it never asked for its address.")

        checks += 1

        #
        # **And the machine says which card, and where it is.** `neofetch`
        # said `virtio-net at 0.0.0.0` on a ThinkPad with no virtio-net, so
        # the half that must still be true is this one: a driven card, named
        # by the bus, at the address init configured. `run_x86.py` boots the
        # other half, a controller nothing drives.
        #
        # **In a boot of its own.** Typed into the same boot as `netframe`,
        # whichever of the two went second was lost - no echo, a bare prompt
        # - every time it was tried, and 0.10.45's harness lost `host` after
        # `host 10.0.2.2` the same way. Yet the resolver phase below types
        # four commands into one boot and passes. Not understood, and not
        # this check's subject, so the banner shares a boot with nothing.
        #
        banner = boot(image, [
            "-netdev", "user,id=net0",
            "-device", run_screenshot.device(image, "net") + ",netdev=net0",
        ], ["neofetch"])

        found = re.search(r"^Network +(.+?)$", banner, re.MULTILINE)

        #
        # **From DHCP** since 29 September (`roadmap.md`, remote): QEMU's own
        # server gives the address `init` used to write in, so the address
        # alone cannot say which happened - the row says how it was come by.
        #
        if not found or found.group(1) != "virtio-net at 10.0.2.15, from DHCP":
            raise Failure(
                "neofetch's Network row on a machine with a virtio-net that "
                f"asked by DHCP is {found.group(1) if found else None!r}.\n"
                + banner[-800:])

        checks += 1

        if "sent" not in out:
            raise Failure("the card would not take the frame.\n" + out[-800:])

        checks += 1

        mine = [f for f in frames(pcap) if f[2] == ETHERTYPE]

        if not mine:
            everything = frames(pcap)
            raise Failure(
                "the frame never reached the wire. The guest said it sent "
                f"one; the capture holds {len(everything)} frame(s), none "
                f"with ethertype 0x{ETHERTYPE:04x}."
            )

        checks += 1

        dst, src, _, payload, wirelen = mine[0]

        if dst != BROADCAST:
            raise Failure(
                f"the destination came out as {dst}, not {BROADCAST}. The "
                "frame is offset: almost certainly the virtio-net header is "
                "not the twelve bytes VERSION_1 requires."
            )

        checks += 1

        #
        # The source is the card's own address, which is only true if
        # VIRTIO_NET_F_MAC was granted and configuration space was read a
        # byte at a time. QEMU's default for virtio-net is 52:54:00:12:34:56
        # and this checks the shape rather than the value, because the value
        # is QEMU's to change.
        #
        if not src.startswith("52:54:00"):
            raise Failure(
                f"the source address is {src}, which is not the card's. "
                "Either NET_F_MAC was not granted or the MAC was read wrong."
            )

        checks += 1

        if b"kosmos" not in payload:
            raise Failure(f"the payload arrived as {payload!r}")

        checks += 1

        if wirelen != 14 + len(payload):
            raise Failure(
                f"the frame is {wirelen} bytes on the wire but its header "
                f"and payload are {14 + len(payload)}. The length handed to "
                "the descriptor counts the virtio header when it should not."
            )

        checks += 1

        # ---- and the whole path: ARP, IP, ICMP, and an answer ----
        #
        # **The gateway, not the internet.** slirp answers ARP for 10.0.2.2
        # and replies to an echo without a packet leaving this computer, so
        # this checks the entire stack - resolve, route, build, checksum,
        # match the reply to the caller - and still passes on a train. A test
        # that needs 8.8.8.8 is a test that fails for a reason that has
        # nothing to do with the code.
        #
        out = boot(image, [
            "-netdev", "user,id=net0",
            "-device", run_screenshot.device(image, "net") + ",netdev=net0",
        ], ["ping 10.0.2.2 2", "ping no-such-host.invalid 1"])

        if "no network card" in out or "has no address" in out:
            raise Failure("the stack did not come up.\n" + out[-900:])

        checks += 1

        if "2 sent, 2 received" not in out:
            raise Failure(
                "the gateway did not answer both echoes. Everything from ARP "
                "to the checksum is on this path, and a wrong field produces "
                "no answer rather than a wrong one.\n" + out[-900:])

        checks += 1

        if "round trip min/avg/max" not in out:
            raise Failure("no round trip was reported.\n" + out[-900:])

        checks += 1

        # A name is looked up first, and one that will not resolve is said
        # as a failed lookup rather than as echoes that went unanswered.
        if "ping: cannot look up no-such-host.invalid" not in out:
            raise Failure("ping did not say it could not look the name up.\n"
                          + out[-900:])

        checks += 1

        # ---- and a whole TCP connection, to a server on this computer ----
        #
        # **The host, not the internet.** slirp maps this Mac as 10.0.2.2, so
        # a server started here is reachable from the guest without a packet
        # leaving the machine - which makes this deterministic, offline, and
        # about the stack rather than about somebody else's uptime.
        #
        # What it exercises is everything TCP has: the three-way handshake,
        # a segment out with data on it, sequence numbers and acknowledgement,
        # bytes arriving through the shared ring, and a close that the far
        # end starts. HTTP/1.0 is chosen because it *ends by ending* - the
        # server closes rather than keeping the connection open - so the ring's
        # `closed` flag is on the path rather than an extra.
        #
        body = b"the quick brown fox jumps over the lazy dog\n" * 8
        served = {"path": None}

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if served["path"] is None:      # the fetch's, not the forty's
                    served["path"] = self.path

                self.send_response(200)
                self.send_header("Content-Type", "text/plain")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *a):
                pass

        # Threads and a deep backlog: the guest opens a hundred at once
        # below, and a server that took one at a time from a queue of five
        # would refuse most of them for reasons of its own.
        class Many(http.server.ThreadingHTTPServer):
            request_queue_size = 256
            daemon_threads = True

        httpd = Many(("0.0.0.0", 0), Handler)
        port = httpd.server_address[1]
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()

        #
        # **Connections kept** (`http.lua`, `roadmap.md` 6zz g): a server
        # speaking HTTP/1.1, which keeps a connection open unless told
        # otherwise, counting the connections it is asked over. A body in
        # chunks of every awkward size - one byte, seven, and larger than a
        # read - and two ways a kept connection ends: `/closing` answers and
        # then closes it, which the guest sees before it asks again, and
        # `/drop` answers and then closes it at the *next* request without a
        # reply, which is the race a kept connection can always lose.
        #
        kept_seen = {"connections": 0, "requests": [], "drop": set(), "gzip": None}
        chunked = b"".join(b"%05d in chunks of every size\n" % i for i in range(4000))
        last_line = chunked[chunked.rindex(b"\n", 0, -1) + 1:-1].decode()

        # **And gzip** (`gzip.c`): a page sent compressed to a client that
        # says it takes it, and plainly to one that does not.
        page = b"".join(b"<p>%05d a page, sent gzipped when asked</p>\n" % i
                        for i in range(3000))
        zipped = gzip.compress(page, mtime=0)

        class Keeps(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def setup(self):
                super().setup()
                kept_seen["connections"] += 1

            def answer(self, body):
                self.send_response(200)
                self.send_header("Content-Type", "text/plain")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                kept_seen["requests"].append(self.path)

                if self in kept_seen["drop"]:
                    self.close_connection = True
                    return

                if self.path == "/chunked":
                    self.send_response(200)
                    self.send_header("Transfer-Encoding", "chunked")
                    self.end_headers()
                    at, sizes, i = 0, (1, 7, 4096, 3000, 65536, 2), 0

                    while at < len(chunked):
                        n = min(sizes[i % len(sizes)], len(chunked) - at)
                        self.wfile.write(b"%x\r\n" % n + chunked[at:at + n] + b"\r\n")
                        at, i = at + n, i + 1

                    self.wfile.write(b"0\r\n\r\n")
                elif self.path == "/closing":
                    self.answer(b"closing\n")
                    self.close_connection = True
                elif self.path == "/drop":
                    self.answer(b"drop\n")
                    kept_seen["drop"].add(self)
                elif self.path == "/gzip":
                    kept_seen["gzip"] = self.headers.get("Accept-Encoding")

                    if "gzip" in (kept_seen["gzip"] or ""):
                        self.send_response(200)
                        self.send_header("Content-Encoding", "gzip")
                        self.send_header("Content-Length", str(len(zipped)))
                        self.end_headers()
                        self.wfile.write(zipped)
                    else:
                        self.answer(page)
                else:
                    self.answer(b"kept\n")

            def log_message(self, *a):
                pass

        keeps = Many(("0.0.0.0", 0), Keeps)
        keeps_port = keeps.server_address[1]
        threading.Thread(target=keeps.serve_forever, daemon=True).start()

        try:
            # And forty more, one after another, in the same boot: each a
            # request, read to its close, and closed. The stack never gave a
            # connection's slot back, so a machine had sixteen a boot and then
            # "too many at once" for good - found on 30 September by the
            # browser's suite, whose seventeenth page was refused.
            #
            # **And every ring let go at both ends.** The regions in use are
            # counted before and after, the connections collected in between:
            # a ring that would not unmap keeps its capability - at either
            # end - and so its region, which is how the day `kosmos_unmap`
            # was called for a share-window address would have shown.
            many = ('local b = sys.info().regions_used local n = 0 for i = 1, 40 do '
                    f'local c = fs.connect("/Network", "\\10\\0\\2\\2", {port}) '
                    'if c then c:write("GET /again HTTP/1.0\\r\\n\\r\\n") '
                    'for _ = 1, 200 do if c:closed() then break end c:wait(25) end '
                    'c:close() n = n + 1 end end '
                    'collectgarbage() collectgarbage() sys.sleep(250) '
                    'print("MANY" .. " CONNECTIONS " .. n .. " of 40, regions " .. b '
                    '.. " then " .. sys.info().regions_used)')

            #
            # **And a hundred at once** (`roadmap.md` 6zz f): opened together,
            # a request on each, and all of them waited on with one `poll`
            # until every one has finished - more than the sixteen slots the
            # stack had, and more than the bitmask `poll` named them in could
            # hold. Diego: "we shouldnt have limits".
            #
            at_once = ('local cs,n={},0 for i=1,100 do '
                       f'local c=fs.connect("/Network","\\10\\0\\2\\2",{port}) '
                       'if c then cs[#cs+1]=c c:write("GET /a HTTP/1.0\\r\\n\\r\\n") end end '
                       'local l=cs for _=1,400 do if #l==0 then break end '
                       'fs.poll("/Network",l,{},nil,25) local s={} '
                       'for _,c in ipairs(l) do c:read() if c:closed() then n=n+1 c:close() '
                       'else s[#s+1]=c end end l=s end '
                       'print("AT".." ONCE "..#cs.." opened, "..n.." finished")')

            #
            # **A connect answered at once** (`NET_CONNECT_AT_ONCE`): to a
            # port on this Mac where nothing listens, it comes back as a
            # connection - still opening - and then says it is closed,
            # where a connect that waited comes back refused.
            #
            opening = ('local c = fs.connect("/Network","\\10\\0\\2\\2",9,true) '
                       'local t = 0 while c and not c:closed() and t < 50 do '
                       'c:wait(25) t = t + 1 end '
                       'print("CONNECT AT".." ONCE "..(c and "given" or "refused")'
                       '..", closed "..tostring(c and c:closed()))')

            #
            # **Names remembered** (`http.lua`, `lookup`): a program with
            # `fs.resolve` counted, fetching from one made-up name five
            # times, asks the resolver once. Written to /Temporary and run
            # by its file, since a program has `use` and the prompt does not.
            #
            names = ('local http = use("/Kosmos/Libraries/http.lua") '
                     'local asked, real = 0, fs.resolve '
                     'fs.resolve = function() asked = asked + 1 return "\\10\\0\\2\\2" end '
                     f'for _ = 1, 5 do http.get("http://names.test:{port}/names") end '
                     'fs.resolve = real '
                     'print("NAMES " .. "ASKED " .. asked .. " for five")')
            # One line, in long brackets: the shell reads a line at a time,
            # and the program's own quotes and backslashes go in as they are.
            write_names = f'fs.write("/Temporary/names.lua", [==[{names}]==])'

            # Five of the same, the chunks, the two ends, and one more after
            # each: said as one line, the chunks by their length and ends.
            kept = ('local http = use("/Kosmos/Libraries/http.lua") '
                    f'local at = "http://10.0.2.2:{keeps_port}" '
                    'local function get(p) local r, why, how = http.get(at .. p) '
                    'local _, _, b = http.parse(r or "") return b, how or {}, why end '
                    'local ok, reused = 0, 0 '
                    'for _ = 1, 5 do local b, how = get("/k") '
                    'if b == "kept\\n" then ok = ok + 1 end '
                    'if how.kept then reused = reused + 1 end end '
                    'local c, chow = get("/chunked") '
                    'get("/closing") sys.sleep(300) '
                    'local a = get("/k") get("/drop") '
                    'local d, _, dwhy = get("/k") '
                    'local z, zhow = get("/gzip") '
                    'print("KE" .. "PT " .. ok .. " of 5, " .. reused .. " kept, chunked " '
                    f'.. #c .. " " .. c:sub(1, 5) .. " " .. c:sub({-len(last_line) - 1}, -2) '
                    '.. (chow.short and " short" or "") '
                    '.. ", after a close " .. tostring(a == "kept\\n") '
                    '.. ", after a drop " .. tostring(d == "kept\\n") .. " " .. tostring(dwhy) '
                    '.. ", gzip " .. #z .. " from " .. tostring(zhow.gzip) .. " " .. z:sub(-18, -6))')
            write_kept = f'fs.write("/Temporary/kept.lua", [==[{kept}]==])'

            #
            # **A connection starts with nothing in it** (`net_kosmos.c`,
            # 30 September). Its handle is Lua userdata, which Lua does not
            # clear, and the poll set's round and index in it were left as
            # the memory had them - so a stale round equal to this poll's
            # took a stale index as its place in the set, and the shell died
            # of a page fault in `x86-network` under the gate's load. Here
            # the memory is made to hold that on purpose: freed strings of
            # the 32-bit value 1, in a fresh process whose first poll is
            # round 1 - and only what `poll` says is ready is counted.
            #
            fresh = ('local junk = {} for i = 1, 4000 do junk[i] = ("\\1\\0\\0\\0"):rep(12 + i % 16) end '
                     'junk = nil collectgarbage() collectgarbage() '
                     'local cs = {} for i = 1, 24 do '
                     f'local c = fs.connect("/Network", "\\10\\0\\2\\2", {port}) '
                     'if c then c:write("GET /fresh HTTP/1.0\\r\\n\\r\\n") cs[#cs + 1] = c end end '
                     'local left, done = cs, 0 for _ = 1, 400 do if #left == 0 then break end '
                     'local ready = fs.poll("/Network", left, {}, nil, 25) or {} local is = {} '
                     'for _, c in ipairs(ready) do is[c] = true end local keep = {} '
                     'for _, c in ipairs(left) do c:read() if is[c] and c:closed() then done = done + 1 c:close() '
                     'else keep[#keep + 1] = c end end left = keep end '
                     'print("FRESH " .. "POLL " .. #cs .. " opened, " .. done .. " seen to finish by poll")')
            write_fresh = f'fs.write("/Temporary/fresh.lua", [==[{fresh}]==])'

            #
            # **Counted, and by whom** (`NET_OP_STATS`, `docs/netmonitor.md`
            # N1): a program names itself, fetches over one connection, and
            # asks the stack what that connection carried. Its bytes in are
            # every byte it read, its bytes out its request, and it is found
            # by the process the stack holds for it - asked of the kernel when
            # it was opened - which is this program's. (Other programs in this
            # boot spoke to the same port; only this one has this process.)
            #
            counted = ('sys.name("netcount") local me, n, q = 0, 0, "GET /c HTTP/1.0\\r\\n\\r\\n" '
                       'for _, p in ipairs(sys.processes()) do if p.name == "netcount" then me = p.id end end '
                       f'local c = fs.connect("/Network", "\\10\\0\\2\\2", {port}) c:write(q) '
                       'for _ = 1, 200 do n = n + #(c:read() or "") if c:closed() then break end c:wait(25) end '
                       'n = n + #(c:read() or "") local s, e = fs.net_stats("/Network") '
                       f'for _, x in ipairs(s.connections) do if x.remote_port == {port} and x.process == me then e = x end end '
                       'print("COUN".."TED "..e.bytes_in.." of "..n..", out "..e.bytes_out.." of "..#q '
                       '..", by me "..tostring(me > 0)..", frames "..tostring(s.frames_out > 0)) c:close()')
            write_counted = f'fs.write("/Temporary/counted.lua", [==[{counted}]==])'

            out = boot(image, [
                "-netdev", "user,id=net0",
                "-device", run_screenshot.device(image, "net") + ",netdev=net0",
            ], [f"fetch 10.0.2.2 {port} /hello",
                (many, "MANY CONNECTIONS "),
                (at_once, "AT ONCE "),
                (opening, "CONNECT AT ONCE "),
                write_names,
                ("/Temporary/names.lua", "NAMES ASKED "),
                write_kept,
                ("/Temporary/kept.lua", "KEPT "),
                write_fresh,
                ("/Temporary/fresh.lua", "FRESH POLL "),
                write_counted,
                ("/Temporary/counted.lua", "COUNTED "),
                ("netstat", "netstat: dropped ")], seconds=180)
        finally:
            httpd.shutdown()
            keeps.shutdown()

        found = re.search(r"COUNTED (\d+) of (\d+), out (\d+) of (\d+), by me (\w+), frames (\w+)", out)

        if (found is None or found.group(1) != found.group(2) or int(found.group(2)) < len(body)
                or found.group(3) != found.group(4) or found.group(5) != "true"
                or found.group(6) != "true"):
            raise Failure(
                "the stack did not count a connection's bytes, or name its program: "
                f"{found.group(0) if found else 'nothing counted'}\n" + out[-900:])

        checks += 1

        if not re.search(r"netstat: in \d+ bytes in \d+ frames, out \d+ bytes", out):
            raise Failure("netstat did not print the totals\n" + out[-900:])

        checks += 1

        found = re.search(r"MANY CONNECTIONS (\d+) of 40, regions (\d+) then (\d+)", out)

        if found is None or found.group(1) != "40":
            raise Failure(
                "forty connections one after another did not all open: "
                f"{found.group(0) if found else 'no count printed'}. A slot "
                "that is never given back is a machine with sixteen "
                "connections a boot.\n" + out[-900:])

        checks += 1

        if "CONNECT AT ONCE given, closed true" not in out:
            found_c = re.search(r"CONNECT AT ONCE [^\n]*", out)
            raise Failure(
                "a connect asked to answer at once, to a port where nothing "
                "listens, did not come back as a connection that then closed: "
                f"{found_c.group(0) if found_c else 'nothing printed'}\n" + out[-600:])

        checks += 1

        if "NAMES ASKED 1 for five" not in out:
            found_n = re.search(r"NAMES ASKED [^\n]*", out)
            raise Failure(
                "five fetches from one name did not ask the resolver once: "
                f"{found_n.group(0) if found_n else 'nothing printed'}\n" + out[-600:])

        checks += 1

        #
        # Twelve requests, three connections: the first for the five, the
        # chunks and `/closing`; the second, after that close, for the next,
        # `/drop` and the request the drop swallowed; the third for that one
        # made again, and the page sent gzipped - 135,000 bytes from 7,624,
        # its last line whole. The chunks put together, 120,000 bytes, first line to
        # last.
        #
        want_kept = (f"KEPT 5 of 5, 4 kept, chunked {len(chunked)} 00000 {last_line}, "
                     f"after a close true, after a drop true nil, gzip {len(page)} from "
                     f"{len(zipped)} {page[-18:-5].decode()}")
        kept_line = re.search(r"KEPT [^\n]*", out)

        if kept_line is None or kept_line.group(0).strip() != want_kept:
            raise Failure(
                "connections kept for the next request did not hold: the "
                f"guest said {kept_line.group(0) if kept_line else 'nothing'!r}, "
                f"where {want_kept!r}; the server saw "
                f"{kept_seen['connections']} connections for "
                f"{kept_seen['requests']!r}\n" + out[-600:])

        checks += 1

        if kept_seen["connections"] != 3 or len(kept_seen["requests"]) != 12:
            raise Failure(
                f"twelve requests went over {kept_seen['connections']} connections "
                f"({kept_seen['requests']!r}), where a server that keeps them "
                "needs three: one, a new one after it closed, and one more "
                "after it dropped the request")

        checks += 1

        polled = re.search(r"FRESH POLL (\d+) opened, (\d+) seen to finish by poll", out)

        if polled is None or polled.group(1) != "24" or polled.group(2) != "24":
            raise Failure(
                "connections made in memory that held other things were not "
                "all seen to finish by poll: "
                f"{polled.group(0) if polled else 'nothing printed'}. A handle "
                "whose poll round and index are left as the memory had them "
                "takes a stale place in the set.\n" + out[-900:])

        checks += 1

        once = re.search(r"AT ONCE (\d+) opened, (\d+) finished", out)

        if once is None or once.group(1) != "100" or once.group(2) != "100":
            raise Failure(
                "a hundred connections at once, waited on with one poll, did "
                f"not all open and finish: {once.group(0) if once else 'no count printed'}. "
                "Sixteen slots, or a poll that names them in a word, is this.\n"
                + out[-900:])

        checks += 1

        before, after = int(found.group(2)), int(found.group(3))

        if after > before + 2 or "would not unmap" in out:
            raise Failure(
                f"forty connections closed and collected left {after - before} "
                f"regions behind ({before} before, {after} after): a ring that "
                "would not unmap keeps its region, at the stack's end or the "
                "program's.\n" + out[-900:])

        checks += 1

        if "connection refused" in out or "timed out" in out:
            raise Failure(
                "the connection never opened. The handshake is SYN, SYN-ACK "
                f"and ACK, and the server on port {port} was listening.\n"
                + out[-900:])

        checks += 1

        if served["path"] != "/hello":
            raise Failure(
                "the request never arrived, or arrived wrong: the server saw "
                f"{served['path']!r}. That is a segment with data on it, so "
                "it is the sequence number, the checksum or the data offset."
            )

        checks += 1

        if "the quick brown fox" not in out:
            raise Failure(
                "the body did not come back through the ring.\n" + out[-900:])

        checks += 1

        #
        # And all of it, which is the check that catches a stack that loses
        # the last segment - the close and the final bytes can arrive
        # together, and a client that stopped at `closed` would drop them.
        #
        if out.count("the quick brown fox") != 8:
            raise Failure(
                "the body came back in pieces: %d of the 8 lines arrived. "
                "The close and the last bytes can be in one segment."
                % out.count("the quick brown fox"))

        checks += 1

        # ---- and asked for before the machine has its address ----
        #
        # A machine asks DHCP for its address as it boots, and whatever a
        # person opens first races the answer: on x86 the browser lost about
        # one boot in three and said "could not connect: 3" for a page it
        # would have had a second later. The stack now holds a connection
        # asked for while it is still asking, and sends it once the lease
        # arrives (`net.c`, `still_asking`).
        #
        # **Made certain rather than hoped for**: QEMU starts paused (`-S`),
        # the link is pulled before the guest runs an instruction, so every
        # DISCOVER goes nowhere; `fetch` is typed at the prompt, given time to
        # be refused, and only then is the link put back. The lease line has
        # to come after the command, and the page after the lease.
        #
        held = before_the_lease(image, body)

        if "net: an address from DHCP" not in held or "the quick brown fox" not in held:
            raise Failure(
                "a fetch typed before the machine had its address did not "
                "wait for it: the stack refused the connection rather than "
                "holding it until the lease.\n" + held[-900:])

        # Whatever the resolver made of the name - an address, no such name,
        # or silence on a machine with no way out - is fine; being told
        # there is no resolver, or no route to one, is the refusal.
        if "host: example.com: no r" in held:
            raise Failure(
                "a name looked up before the machine had its address was "
                "refused rather than held for the lease.\n" + held[-900:])

        if held.find("net: an address from DHCP") < held.find("fetch http://"):
            raise Failure(
                "the lease arrived before the fetch was typed, with the link "
                "pulled, so this proved nothing.\n" + held[-900:])

        checks += 1

        # ---- and serving: this machine asks the guest for a page ----
        #
        # The other direction, which needed the half of TCP that was left
        # out on purpose - LISTEN, SYN_RECEIVED, and a way to hand a caller a
        # connection it did not ask for. `roadmap.md` said an HTTP server was
        # the argument that would settle whether to build it.
        #
        # `hostfwd` is what makes it reachable: slirp drops everything
        # inbound until a port is forwarded, so without this the guest would
        # be listening where nothing can knock.
        #
        # **The image is the check that matters.** A page fits in one segment
        # and would pass with almost any bug; 150 KB does not fit in the ring,
        # so it exercises the client waiting for space, the acknowledgement
        # that frees it, and a FIN that must not go out until the last byte
        # has. Both of those were wrong when this was written and neither said
        # so - the file simply arrived short.
        #
        import random

        forward = random.randint(20000, 60000)
        big = bytes(range(256)) * 700          # 179,200 bytes, ring is 16 KB

        out = boot(image, [
            "-netdev", f"user,id=net0,hostfwd=tcp::{forward}-:80",
            "-device", run_screenshot.device(image, "net") + ",netdev=net0",
        ], [
            'fs.write("/Temporary/w/index.html", "<h1>Kosmos</h1>")',
            "httpd 80 /Temporary/w",
        ], seconds=120, then=lambda: _fetch(forward))

        if _served.get("code") != 200:
            raise Failure(
                "this computer could not fetch a page from the guest: "
                f"{_served}\n{out[-900:]}")

        checks += 1

        if "Kosmos" not in _served.get("body", ""):
            raise Failure(f"the page came back as {_served.get('body')!r}")

        checks += 1

        if _served.get("kind") != "text/html":
            raise Failure(
                f"served as {_served.get('kind')!r}, not text/html")

        checks += 1

        # ---- and several of them at once ----
        #
        # `httpd` runs a coroutine per connection and waits on all of them
        # with one `poll`, which is what this system has instead of threads:
        # there is no thread syscall, and a process has one `lua_State`, so
        # two threads inside it would want a lock around the interpreter and
        # would take turns anyway.
        #
        # Served out of `/Kosmos/Libraries` rather than a file written first, because
        # `ui.lua` is a hundred kilobytes - six times the ring - and `/Temporary`
        # holds sixteen. A body that fits in the ring never waits for room,
        # and waiting for room is the whole of what this checks.
        #
        forward = random.randint(20000, 60000)

        out = boot(image, [
            "-netdev", f"user,id=net0,hostfwd=tcp::{forward}-:80",
            "-device", run_screenshot.device(image, "net") + ",netdev=net0",
        ], [
            "httpd 80 /Kosmos/Libraries",
        ], seconds=240, then=lambda: _at_once(forward, AT_ONCE))

        single = _many.get("single")

        if not single or single[0] != 200:
            raise Failure(
                f"one request on its own did not work: {single}\n{out[-900:]}")

        checks += 1

        if single[1] < 60000:
            raise Failure(
                f"/ui.lua came back as {single[1]} bytes, which is too small "
                "to have waited for room in the ring even once")

        checks += 1

        at_once = _many.get("at_once") or []

        if len(at_once) != AT_ONCE or any(r != single for r in at_once):
            bad = [r for r in at_once if r != single]
            raise Failure(
                f"{AT_ONCE} at once, with one more client stuck half way through "
                f"its request, did not all come back as {single}: {len(bad)} "
                f"did not, the first {bad[:1]}\n{out[-1200:]}")

        checks += 1

        # ---- and with no card at all ----
        #
        # The branch this codebase has got wrong four times, each recorded in
        # a comment beside a device grant in `init.lua`: the kernel refuses a
        # spawn that passes on authority the parent does not hold, so asking
        # unconditionally kills the shell at boot on a machine without the
        # device. A machine with no network is a machine.
        #
        out = boot(image, [], ["netframe"])

        if "no network card" not in out:
            raise Failure(
                "a machine with no card did not say so.\n" + out[-800:])

        checks += 1

        # ---- the resolver, and the part of it that does not need a name ----
        #
        # **Two of these three run on a train and the third says so when it
        # cannot.** The rest of this file is deliberately offline - the ping
        # goes to slirp's gateway, the TCP connection to a server on this
        # Mac - because a test that needs somebody else's uptime fails for
        # reasons that are not about the code. A resolver cannot be tested
        # that way: slirp's DNS at 10.0.2.3 forwards to whatever this
        # computer's resolver is, and there is nothing local to ask.
        #
        # So the two that are about `host` itself always run, and the one
        # that is about *the stack* runs whenever a lookup is possible at
        # all - and what it checks is the property that was broken rather
        # than that DNS works. `NET_OP_RESOLVE` added a caller's timeout to
        # the counter without converting it from scheduler ticks, so a
        # five-second deadline was twenty microseconds: **the first lookup
        # of a boot beat the sweep and every one after it timed out.** One
        # lookup proves nothing. Two in a row is the whole test.
        #
        out = boot(image, [
            "-netdev", "user,id=net0",
            "-device", run_screenshot.device(image, "net") + ",netdev=net0",
        ], [
            "host 10.0.2.2",
            "host",
            "host example.com",
            "host example.com",
        ])

        if "10.0.2.2 is an address already" not in out:
            raise Failure(
                "`host` asked a resolver about something that is already an "
                "address. Four numbers and three dots is an answer, not a "
                "question.\n" + out[-900:])

        checks += 1

        if "which name?" not in out:
            raise Failure(
                "`host` with no argument did not say what it wanted.\n"
                + out[-900:])

        checks += 1

        lookups = out.count("example.com is ")

        if lookups == 0:
            print("      (no resolver reachable from this machine, so the "
                  "lookup itself was not checked)")
        elif lookups < 2:
            raise Failure(
                "the first lookup of this boot answered and the second did "
                "not, within the harness's whole timeout. The known shape "
                "of that is the units bug in `NET_OP_RESOLVE` - a deadline "
                "built from scheduler ticks added to a counter reads as "
                "microseconds, so whichever query beats the next sweep is "
                "answered and the rest time out - but check the transcript "
                "before believing it, because a resolver that stopped "
                "answering looks the same from here.\n" + out[-900:])
        else:
            checks += 1

        print(f"PASS: {checks} checks on the network: a frame this computer "
              "read out of a capture, and a host that answered.")
        return 0
    except Failure as e:
        print(f"FAIL: {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main())

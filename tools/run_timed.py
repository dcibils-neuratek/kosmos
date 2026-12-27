#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The time from a time server (`docs/timesync.md` T3).

Four time servers on the Mac, each on a port of its own, which QEMU's user
network takes the guest's datagrams for 10.0.2.2 to:

  - one answers a moment in 2030, and the machine boots told to ask it
    (`opt/kosmos/timeserver`): `timed`, started by the shell, has to set the
    clock there by itself;
  - one refuses with a kiss of death (stratum 0, RSTR);
  - one answers with a stamp that is not the one asked with;
  - one never answers.

Each of the last three is asked with `timed now`, which has to say the clock
was not set, and the clock has to stay where the first one put it. Then
`timed now` with no server, which is Set Now's way, has to reach the
`timed` the shell started and have it ask the first server again.

And a second boot on the same disk, whose clock starts from 2026 again: the
first boot's record of its last ask is then in the future, and must not hold
the boot's `timed` back - on the M700 it did, for every boot after the
first.

Usage: run_timed.py IMAGE
"""

import http.server
import os
import socket
import struct
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

# A disk for /Home, so the first boot's record is there for the second.
# Named before `run_screenshot` is imported, which reads KOSMOS_DISK once.
import scratch                                              # noqa: E402

_DISK = os.path.join(scratch.directory("timed"), "disk.img")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "32"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))
os.environ["KOSMOS_DISK"] = _DISK

import run_screenshot as R                                  # noqa: E402
import run_lock as K                                        # noqa: E402

MOMENT = 1893456000           # 1 January 2030, 00:00 UTC
EPOCH_1900 = 2208988800


def ntp(seconds):
    whole = int(seconds)
    return struct.pack(">II", (whole + EPOCH_1900) & 0xffffffff,
                       int((seconds - whole) * 4294967296) & 0xffffffff)


class Server:
    """A time server on the Mac's loopback, answering as `kind` says."""

    def __init__(self, kind):
        self.kind = kind
        self.asked = 0
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", 0))
        self.port = self.sock.getsockname()[1]
        self.started = time.monotonic()
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        while True:
            try:
                ask, who = self.sock.recvfrom(512)
            except OSError:
                return

            if len(ask) < 48:
                continue

            self.asked += 1

            if self.kind == "silent":
                continue

            now = MOMENT + (time.monotonic() - self.started)
            stamp = ask[40:48]
            stratum, ref = 1, b"GPS\0"

            if self.kind == "refuses":
                stratum, ref = 0, b"RSTR"
            elif self.kind == "stranger":
                stamp = bytes(b ^ 0xff for b in stamp)

            reply = (struct.pack(">BBbbII", (0 << 6) | (4 << 3) | 4, stratum, 6, -20, 0, 0)
                     + ref + ntp(now) + stamp + ntp(now) + ntp(now))
            self.sock.sendto(reply, who)

    def close(self):
        self.sock.close()


def answer(guest, line, marker="timed: "):
    mark = len(guest.seen)
    guest.type(line)
    guest.wait_for_line(marker, "answered %r" % line, since=mark)
    at = guest.seen.find(marker, mark)
    return guest.seen[at:guest.seen.find("\n", at)].strip()


def clock_of(line):
    """The number after "the clock reads", or None."""
    try:
        return int(line.rsplit("the clock reads", 1)[1].strip())
    except (IndexError, ValueError):
        return None


class ZoneService:
    """Stands in for ipapi.co: answers every GET with `answer`, and counts."""

    def __init__(self):
        service = self
        self.answer, self.asked = "America/Montevideo", 0

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                service.asked += 1
                body = (service.answer + "\n").encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/plain")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_):
                pass

        self.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.http.server_address[1]
        threading.Thread(target=self.http.serve_forever, daemon=True).start()

    def close(self):
        self.http.shutdown()


def zone_of(line):
    """The zone `timed status` names, or None."""
    m = line.split("the zone is ", 1)
    return m[1].split(";")[0].strip() if len(m) > 1 else None


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    servers = {kind: Server(kind) for kind in ("good", "refuses", "stranger", "silent")}
    good = "10.0.2.2:%d" % servers["good"].port
    zones = ZoneService()

    def boot():
        board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
        saved = getattr(R, board)
        setattr(R, board, R.without_word(saved, "timeserver")
                + ["-fw_cfg", "name=opt/kosmos/timeserver,string=" + good,
                   "-fw_cfg", "name=opt/kosmos/zoneservice,string=http://10.0.2.2:%d/timezone/"
                   % zones.port])

        try:
            guest = R.Guest(image, 90)
        finally:
            setattr(R, board, saved)

        guest.wait_for(R.PROMPT, "reached the shell prompt")
        return guest

    fails, said = [], {}
    guest = boot()

    try:

        # The boot's own ask: the shell started `timed`, which asked the
        # server it was told to and set the clock.
        line, end = "", time.monotonic() + 40

        while time.monotonic() < end:
            line = answer(guest, "timed status")

            if "from " + good in line:
                break

            time.sleep(2)

        said["boot"] = line
        set_at = time.monotonic()
        set_to = clock_of(line)

        if "from " + good not in line:
            fails.append("at boot: %s - wanted the clock set from %s (asked %d times)"
                         % (line, good, servers["good"].asked))
        elif set_to is None or not MOMENT <= set_to < MOMENT + 120:
            fails.append("at boot: the clock reads %s, not 2030" % set_to)

        # The zone, asked once the clock was set: the service's answer kept.
        end = time.monotonic() + 30

        while zone_of(line) is None and time.monotonic() < end:
            time.sleep(1)
            line = answer(guest, "timed status")

        said["zone"] = line

        if zone_of(line) != "America/Montevideo" or zones.asked != 1:
            fails.append("the zone: %s - wanted America/Montevideo, asked once (asked %d)"
                         % (line, zones.asked))

        # A name that is not a zone is not kept.
        zones.answer = "Mars/Olympus"
        line = answer(guest, "timed zone", "timed: no zone")
        said["not a zone"] = line
        kept = zone_of(answer(guest, "timed status"))

        if "no zone" not in line or "Mars/Olympus" not in line or kept != "America/Montevideo":
            fails.append("a name that is not a zone: %s, the zone now %s" % (line, kept))

        zones.answer = "America/Montevideo"

        # The three that must leave the clock alone.
        for kind, why in (("refuses", "refused (RSTR)"),
                          ("stranger", "not to our question"),
                          ("silent", "no answer")):
            server = "10.0.2.2:%d" % servers[kind].port
            line = answer(guest, "timed now " + server)
            said[kind] = line

            if not line.startswith("timed: Not set") or why not in line:
                fails.append("%s: %s - wanted 'Not set' and %r" % (kind, line, why))

            if servers[kind].asked == 0:
                fails.append("%s: the server was never asked" % kind)

        line = answer(guest, "timed status")
        said["after"] = line
        after = clock_of(line)

        if after is None or not MOMENT <= after < MOMENT + 300:
            fails.append("after the three: the clock reads %s, which moved off 2030" % after)

        # Set Now's way: `timed now` with no server reaches the `timed` the
        # shell started, which asks its own server again - once fifteen
        # seconds have passed since it last did.
        time.sleep(max(0.0, 16 - (time.monotonic() - set_at)))
        before = servers["good"].asked
        line = answer(guest, "timed now")
        said["now"] = line

        if servers["good"].asked <= before or "from " + good not in line:
            fails.append("timed now: %s - wanted the boot's timed to ask %s again "
                         "(asked %d times before, %d after)"
                         % (line, good, before, servers["good"].asked))

        # Preferences' Date & Time page: Set Now, clicked, has the boot's
        # `timed` ask again, and Last set says so.
        time.sleep(16)
        mark, before = len(guest.seen), servers["good"].asked
        guest.type("wm preferences:datetime")
        win = K.wait_line(guest, r"wm: window Preferences at (\d+),(\d+)", mark, 90)
        at = K.wait_line(guest, r"preferences time set now at (\d+),(\d+)", mark, 30)
        time.sleep(1)

        if win and at:
            w, h = R.parse_ppm(guest.screendump())[:2]
            guest.mouse_to(*R._to_tablet(int(win.group(1)) + int(at.group(1)),
                                         int(win.group(2)) + int(at.group(2)), w, h))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.1)
            guest.mouse_button(False)

        asked = K.wait_line(guest, r"preferences: time asked for: (\S+)", mark, 20)
        again = K.wait_line(guest, r"preferences time set now at",
                            mark + asked.end() if asked else len(guest.seen), 20)
        said["set now"] = asked.group(0) if asked else None

        if not (win and at and asked and asked.group(1) == "true" and again
                and servers["good"].asked > before):
            fails.append("Set Now: window %s, button %s, %s, page drawn again %s, "
                         "asked %d times before and %d after"
                         % (bool(win), at and at.groups(), asked and asked.group(0),
                            bool(again), before, servers["good"].asked))
    except Exception as e:                  # noqa: BLE001 - said as a failure
        fails.append("%s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()

    # The second boot: the clock starts from the RTC, years before the
    # record's last ask, and the boot's `timed` still has to ask. The
    # network is the same one, so the zone is not asked again.
    before, zones_before = servers["good"].asked, zones.asked

    try:
        guest = boot()
        end, line = time.monotonic() + 40, ""

        while time.monotonic() < end:
            line = answer(guest, "timed status")
            at = clock_of(line)

            if servers["good"].asked > before and at and at >= MOMENT:
                break

            time.sleep(2)

        said["second boot"] = line
        at = clock_of(line)

        if servers["good"].asked <= before or at is None or at < MOMENT:
            fails.append("second boot: %s - the record of an ask in the future held "
                         "timed back (asked %d times before it, %d after)"
                         % (line, before, servers["good"].asked))

        time.sleep(3)
        if zones.asked != zones_before or zone_of(line) != "America/Montevideo":
            fails.append("second boot, the same network: the zone asked %d more times, "
                         "the zone %s" % (zones.asked - zones_before, zone_of(line)))
    except Exception as e:                  # noqa: BLE001 - said as a failure
        fails.append("second boot: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()

        for s in servers.values():
            s.close()
        zones.close()

    checks = 15

    if fails:
        print("FAIL: %d of %d checks on the time from a server:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        for k, v in said.items():
            print("  said, %s: %s" % (k, v))

        return 1

    print("PASS: %d checks on the time from a server (timed set the clock to 2030 "
          "at boot from the server it was told; a refusal, a stranger's stamp and "
          "silence each said and the clock left alone; timed now and Preferences' Set Now reaching the boot's timed; a second boot asking again with the first one's record in its future; the zone kept from the service once the clock was set, a name that is not a zone refused, and the zone not asked again on the same network)." % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

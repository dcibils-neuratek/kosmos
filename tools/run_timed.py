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
was not set, and the clock has to stay where the first one put it.

Usage: run_timed.py IMAGE
"""

import os
import socket
import struct
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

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


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    servers = {kind: Server(kind) for kind in ("good", "refuses", "stranger", "silent")}
    good = "10.0.2.2:%d" % servers["good"].port

    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, R.without_word(saved, "timeserver")
            + ["-fw_cfg", "name=opt/kosmos/timeserver,string=" + good])

    try:
        guest = R.Guest(image, 90)
    finally:
        setattr(R, board, saved)

    fails, said = [], {}

    try:
        guest.wait_for(R.PROMPT, "reached the shell prompt")

        # The boot's own ask: the shell started `timed`, which asked the
        # server it was told to and set the clock.
        line, end = "", time.monotonic() + 40

        while time.monotonic() < end:
            line = answer(guest, "timed status")

            if "set from " + good in line:
                break

            time.sleep(2)

        said["boot"] = line
        set_to = clock_of(line)

        if "set from " + good not in line:
            fails.append("at boot: %s - wanted the clock set from %s (asked %d times)"
                         % (line, good, servers["good"].asked))
        elif set_to is None or not MOMENT <= set_to < MOMENT + 120:
            fails.append("at boot: the clock reads %s, not 2030" % set_to)

        # The three that must leave the clock alone.
        for kind, why in (("refuses", "refused (RSTR)"),
                          ("stranger", "not to our question"),
                          ("silent", "no answer")):
            server = "10.0.2.2:%d" % servers[kind].port
            line = answer(guest, "timed now " + server)
            said[kind] = line

            if not line.startswith("timed: not set") or why not in line:
                fails.append("%s: %s - wanted 'not set' and %r" % (kind, line, why))

            if servers[kind].asked == 0:
                fails.append("%s: the server was never asked" % kind)

        line = answer(guest, "timed status")
        said["after"] = line
        after = clock_of(line)

        if after is None or not MOMENT <= after < MOMENT + 300:
            fails.append("after the three: the clock reads %s, which moved off 2030" % after)
    except Exception as e:                  # noqa: BLE001 - said as a failure
        fails.append("%s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()

        for s in servers.values():
            s.close()

    checks = 9

    if fails:
        print("FAIL: %d of %d checks on the time from a server:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        for k, v in said.items():
            print("  said, %s: %s" % (k, v))

        return 1

    print("PASS: %d checks on the time from a server (timed set the clock to 2030 "
          "at boot from the server it was told; a refusal, a stranger's stamp and "
          "silence each said and the clock left alone)." % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

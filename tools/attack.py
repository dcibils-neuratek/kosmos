#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Attacks a Kosmos machine's servers from this Mac (`docs/security.md` X3b).

  attack.py HOST telnet=23 http=80 vnc=5900 ssh=22 smb=445 chat=6697 [passwords]

Only for a guest or a computer of our own, which the caller names. A Telnet
session is signed in first and stays: after each attack it asks how much
memory is free and whether every server's process is still there, and each
server is asked something ordinary. `passwords` tries wrong ones last: after ten
the firewall shuts this address out of the machine for a quarter of an hour.
"""

import os
import random
import socket
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import kosmos_telnet as T                                     # noqa: E402

SILENT = 150                    # connections opened and left without a word
ENDLESS = 6 << 20               # bytes sent with no end of line
KEPT_MOST = 48 << 20            # what an attack may make a machine set aside

ASK = b"""local names = {}
for _, p in ipairs(sys.processes() or {}) do
  if not p.exited then names[#names + 1] = p.name end
end
print("FREE " .. sys.info().pages_free * 4096)
print("NAMES " .. table.concat(names, " "))
"""


def connect(at, seconds=5):
    s = socket.create_connection(at, timeout=seconds)
    s.settimeout(seconds)
    return s


def hear(s, most=65536):
    """What comes until the other end closes, is quiet, or `most` bytes."""
    got = b""
    try:
        while len(got) < most:
            piece = s.recv(65536)
            if not piece:
                break
            got += piece
    except OSError:
        pass
    return got


class Attack:
    def __init__(self, host, ports, log=print):
        self.host, self.ports, self.log = host, ports, log
        self.fails, self.checks, self.began = [], 0, time.monotonic()
        self.session = T.Session("%s:%d" % (host, ports["telnet"]), timeout=60)
        self.session.put(ASK, "/Temporary/attacked.lua")
        self.free, self.names = self.ask()

    def check(self, ok, what):
        self.checks += 1
        if not ok:
            self.fails.append(what)
            self.log("  FAIL  " + what)

    def ask(self):
        said = self.session.run("/Temporary/attacked.lua").decode(errors="replace")
        free = int(said.split("FREE ")[1].split()[0])
        return free, set(said.split("NAMES ")[1].splitlines()[0].split())

    def at(self, name):
        return (self.host, self.ports[name])

    # What each server says to somebody ordinary.

    def ordinary(self, name, seconds=10):
        with connect(self.at(name), seconds) as s:
            if name == "http":
                s.sendall(b"GET / HTTP/1.0\r\n\r\n")
                return hear(s).startswith(b"HTTP/1.0 ")
            if name == "smb":
                body = (b"\xfeSMB" + struct.pack("<HHIHHIIQIIQ", 64, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0)
                        + bytes(16) + struct.pack("<HHHHI", 36, 1, 1, 0, 0) + bytes(16)
                        + struct.pack("<Q", 0) + struct.pack("<H", 0x0210))
                s.sendall(struct.pack(">I", len(body)) + body)
                return hear(s, 8)[4:8] == b"\xfeSMB"
            if name == "chat":
                return True                             # it speaks after TLS
            want = {"telnet": b":", "vnc": b"RFB ", "ssh": b"SSH-2.0"}[name]
            got = b""
            while want not in got:
                piece = s.recv(4096)
                if not piece:
                    return False
                got += piece
            return True

    def well(self, after):
        """The machine after an attack: every server there, its memory given back."""
        for name in self.ports:
            ok, why = False, ""
            for _ in range(20):
                try:
                    ok = self.ordinary(name)
                except OSError as e:
                    why = str(e)
                if ok:
                    break
                time.sleep(0.5)
            self.check(ok, "after %s, %s did not answer: %s" % (after, name, why))
        free, names = self.ask()
        self.check(self.names <= names, "after %s, gone: %s" % (after, " ".join(self.names - names)))
        self.check(self.free - free < KEPT_MOST, "after %s, %d MB fewer are free"
                   % (after, (self.free - free) >> 20))
        self.free = free
        self.log("%6.1f s  %-34s %4d MB free" % (time.monotonic() - self.began, after, free >> 20))

    # The attacks.

    def silent(self, name):
        """Many connections at once, none of which says anything."""
        held = []
        for _ in range(SILENT):
            try:
                held.append(connect(self.at(name), 2))
            except OSError:
                break
        time.sleep(1)
        free, _ = self.ask()
        self.check(self.free - free < KEPT_MOST, "%d silent connections to %s took %d MB"
                   % (len(held), name, (self.free - free) >> 20))
        for s in held:
            s.close()
        self.well("%d silent to %s" % (len(held), name))

    def endless(self, name):
        """A line, a request or a message that never ends."""
        begin = {"http": b"GET /", "smb": b"\0\xff\xff\xff\xfeSMB", "telnet": b"",
                 "vnc": b"", "ssh": b"", "chat": b""}[name]
        sent, shut = 0, False
        with connect(self.at(name)) as s:
            try:
                s.sendall(begin)
                while sent < ENDLESS:
                    s.sendall(b"a" * 65536)
                    sent += 65536
            except OSError:
                shut = True
            free, _ = self.ask()
        self.check(shut, "%s took %d MB with no end and did not close" % (name, sent >> 20))
        self.check(self.free - free < KEPT_MOST, "a line without end to %s took %d MB"
                   % (name, (self.free - free) >> 20))
        self.well("a line without end to " + name)

    def noise(self, name, seed):
        """Whatever, from the first byte on and after the first right words."""
        first = {"http": b"GET / HTTP/1.0\r\n", "smb": b"\0\0\0\x80\xfeSMB@\0", "telnet": b"\xff\xfd\x01",
                 "vnc": b"RFB 003.008\n", "ssh": b"SSH-2.0-OpenSSH_9.9\r\n", "chat": b"\x16\x03\x01"}[name]
        r = random.Random(seed)
        for i in range(60):
            try:
                with connect(self.at(name), 0.3) as s:
                    said = (first if i % 2 else b"") + r.randbytes(r.choice((1, 20, 300, 5000)))
                    if name == "telnet":
                        said = said.translate(None, b"\r\n")       # a whole line is a password
                    s.sendall(said)
                    if i % 3:
                        hear(s, 4096)
            except OSError:
                pass
        self.well("noise to " + name)

    def web(self):
        """Files outside the folder served, and a page made to carry a script."""
        for path in ("/../../Preferences", "/%2e%2e/%2e%2e/Preferences/appearance",
                     "//Home/Preferences/appearance", "/..%2f..%2fPreferences", "/\\..\\..\\Preferences",
                     "/./.././Preferences/appearance", "http://x/../../Preferences"):
            with connect(self.at("http")) as s:
                s.sendall(("GET %s HTTP/1.0\r\n\r\n" % path).encode())
                said = hear(s)
            self.check(b" 200 " not in said.split(b"\r\n")[0], "httpd served %s: %r" % (path, said[:80]))
        with connect(self.at("http")) as s:
            s.sendall(b"GET /<script>alert(1)</script> HTTP/1.0\r\n\r\n")
            said = hear(s)
        self.check(b"<script>" not in said, "httpd's page carries what was asked for as it came")
        self.log("  web: eight paths refused")

    def answers(self, name):
        """Whether this address gets a word out of a server, or is let in at all."""
        try:
            return self.ordinary(name, 2)
        except OSError:
            return False

    def wrong(self):
        """Wrong passwords over Telnet, until this address is shut out."""
        made_to_wait, asked = False, 0
        for _ in range(40):
            try:
                with connect(self.at("telnet"), 8) as s:
                    got = b""
                    while b"Password: " not in got:
                        piece = s.recv(4096)
                        if not piece:
                            break
                        got += piece
                    if not got:
                        break
                    s.sendall(b"not-this-one\r\n")
                    asked += 1
                    said = b""
                    while b"password" not in said and b"try again in" not in said:
                        piece = s.recv(4096)
                        if not piece:
                            break
                        said += piece
                    made_to_wait = made_to_wait or b"try again in" in said
            except OSError:
                break
        self.check(made_to_wait, "%d wrong passwords and never made to wait" % asked)
        self.check(asked < 40, "%d wrong passwords and never shut out" % asked)
        for name in self.ports:
            if name != "chat":
                self.check(not self.answers(name), "%s answers an address that is shut out" % name)
        self.log("  %d wrong passwords, then shut out of every server" % asked)

    def all(self, passwords, seed=1, only=()):
        self.well("nothing yet")
        for name in only or self.ports:
            self.silent(name)
            self.endless(name)
            self.noise(name, seed)
        if "http" in self.ports:
            self.web()
        if passwords:
            self.wrong()


def main():
    host, ports = sys.argv[1], dict(a.split("=") for a in sys.argv[2:] if "=" in a)
    a = Attack(host, {k: int(v) for k, v in ports.items()})
    a.all("passwords" in sys.argv)
    print("%s: %d checks, %d failed" % ("FAIL" if a.fails else "PASS", a.checks, len(a.fails)))
    return 1 if a.fails else 0


if __name__ == "__main__":
    sys.exit(main())

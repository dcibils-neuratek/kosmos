#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
**An FTP and FTPS server for the tests** (`docs/transfer.md` T7): what
`tools/test_ftp.c` holds the FTP Kit and `ftpfs.c` to on the Mac, and what
`tools/run_transfer.py` reaches from a guest as 10.0.2.2. Python's standard
library and nothing else - `pyftpdlib` is not on this Mac, and decision 8's
download is not needed for a peer this size.

It speaks what Kosmos asks and a little more, the way a real server does:
USER, PASS, AUTH TLS, PBSZ, PROT, TYPE, PWD, CWD, CDUP, EPSV, PASV, MLSD,
LIST, NLST, MLST, SIZE, MDTM, RETR, STOR, APPE, REST, DELE, RMD, MKD, RNFR,
RNTO, NOOP, FEAT, SYST, OPTS, QUIT. One account, one folder as its `/`, a
thread a connection.

Switches that make it a different server, so each fallback is held:

  --tls none|explicit|implicit   no TLS; AUTH TLS offered; TLS from the
                                 first byte (a certificate made here, with
                                 `openssl`, unless --cert and --key name one)
  --no-mlsd, --no-mlst, --no-epsv, --no-rest-stor
                                 answer 502 to those, as older servers do
  --cut-after N                  each data connection dropped, without a
                                 word, once N bytes have passed - a copy cut
                                 in the middle, for resuming

It prints `ready PORT` on its first line once it listens.

Usage: ftppeer.py --port P --root DIR --user U --password W [switches]
"""

import argparse
import os
import socket
import ssl
import stat
import subprocess
import sys
import threading
import time

# Its own folder, for `scratch.py`: test_ftp runs this with `python3 -I`,
# which leaves the script's folder off the path.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import scratch  # noqa: E402

MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


def make_cert(where):
    """A self-signed certificate for `localhost`, made with openssl."""
    cert = os.path.join(where, "peer.crt")
    key = os.path.join(where, "peer.key")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                    "-subj", "/CN=localhost", "-days", "2", "-keyout", key, "-out", cert],
                   check=True, capture_output=True)
    return cert, key


class Session(threading.Thread):
    def __init__(self, server, sock):
        super().__init__(daemon=True)
        self.s = server
        self.sock = sock
        self.cwd = "/"
        self.user = None
        self.signed = False
        self.rest = 0
        self.rnfr = None
        self.pasv = None
        self.prot = False
        self.secure = False
        self.buf = b""

    # The control connection.

    def send(self, line):
        self.sock.sendall((line + "\r\n").encode())

    def readline(self):
        while b"\n" not in self.buf:
            more = self.sock.recv(4096)
            if not more:
                return None
            self.buf += more
        line, self.buf = self.buf.split(b"\n", 1)
        return line.rstrip(b"\r").decode("utf-8", "replace")

    # Paths: virtual, under the root, never out of it.

    def virtual(self, arg):
        path = arg if arg.startswith("/") else self.cwd.rstrip("/") + "/" + arg
        out = []
        for part in path.split("/"):
            if part in ("", "."):
                continue
            if part == "..":
                if out:
                    out.pop()
                continue
            out.append(part)
        return "/" + "/".join(out)

    def real(self, arg):
        return os.path.join(self.s.root, self.virtual(arg).lstrip("/"))

    # Data connections.

    def open_pasv(self):
        if self.pasv:
            self.pasv.close()
        self.pasv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.pasv.bind(("0.0.0.0", 0))
        self.pasv.listen(1)
        self.pasv.settimeout(15)
        return self.pasv.getsockname()[1]

    def data(self):
        if not self.pasv:
            return None
        try:
            conn, _ = self.pasv.accept()
        except OSError:
            return None
        finally:
            self.pasv.close()
            self.pasv = None
        conn.settimeout(30)
        if self.prot:
            conn = self.s.context.wrap_socket(conn, server_side=True)
        return conn

    def close_data(self, conn):
        try:
            if isinstance(conn, ssl.SSLSocket):
                try:
                    conn.unwrap()
                except (OSError, ssl.SSLError):
                    pass
            conn.close()
        except OSError:
            pass

    def send_bytes(self, conn, payload):
        cut = self.s.cut_after
        if cut is not None and len(payload) > cut:
            conn.sendall(payload[:cut])
            # Dropped without a word: no close_notify, and a reset, not a FIN.
            try:
                conn.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, b"\x01\x00\x00\x00\x00\x00\x00\x00")
            except OSError:
                pass
            conn.close()
            return False
        conn.sendall(payload)
        return True

    # Facts.

    def facts(self, real, name):
        st = os.stat(real)
        t = time.strftime("%Y%m%d%H%M%S", time.gmtime(st.st_mtime))
        if stat.S_ISDIR(st.st_mode):
            return "type=dir;modify=%s; %s" % (t, name)
        return "type=file;size=%d;modify=%s; %s" % (st.st_size, t, name)

    def ls_line(self, real, name):
        st = os.stat(real)
        g = time.gmtime(st.st_mtime)
        when = "%s %2d %02d:%02d" % (MONTHS[g.tm_mon - 1], g.tm_mday, g.tm_hour, g.tm_min)
        kind = "d" if stat.S_ISDIR(st.st_mode) else "-"
        size = 0 if kind == "d" else st.st_size
        return "%srw-r--r--   1 kosmos  staff %10d %s %s" % (kind, size, when, name)

    # The conversation.

    def run(self):
        try:
            if self.s.tls == "implicit":
                self.sock = self.s.context.wrap_socket(self.sock, server_side=True)
                self.secure = True
            self.send("220 Kosmos test peer ready")
            while True:
                line = self.readline()
                if line is None:
                    return
                verb, _, arg = line.partition(" ")
                verb = verb.upper()
                if verb == "QUIT":
                    self.send("221 Goodbye")
                    return
                self.command(verb, arg)
        except (OSError, ssl.SSLError):
            return
        finally:
            try:
                self.sock.close()
            except OSError:
                pass

    def command(self, verb, arg):
        s = self.s

        if verb == "AUTH":
            if s.tls == "none" or arg.upper() != "TLS" or self.secure:
                self.send("502 TLS is not offered here")
                return
            self.send("234 Begin TLS")
            self.sock = s.context.wrap_socket(self.sock, server_side=True)
            self.secure = True
            return
        if verb == "FEAT":
            self.sock.sendall(b"211-Features\r\n" + (b"" if s.no_mlst else b" MLST type*;size*;modify*;\r\n")
                              + b" SIZE\r\n MDTM\r\n REST STREAM\r\n" + (b" AUTH TLS\r\n PBSZ\r\n PROT\r\n" if s.tls != "none" else b"")
                              + b" EPSV\r\n211 End\r\n")
            return
        if verb == "SYST":
            self.send("215 UNIX Type: L8")
            return
        if verb == "OPTS":
            self.send("200 OK")
            return
        if verb == "NOOP":
            self.send("200 Still here")
            return
        if verb == "USER":
            if s.tls != "none" and s.require_tls and not self.secure:
                self.send("530 Encrypt first")
                return
            self.user = arg
            self.send("331 Password, please")
            return
        if verb == "PASS":
            if self.user == s.user and arg == s.password:
                self.signed = True
                self.send("230 Signed in")
            else:
                self.send("530 Not signed in: wrong name or password")
            return
        if not self.signed:
            self.send("530 Sign in first")
            return

        if verb == "PBSZ":
            self.send("200 PBSZ=0")
            return
        if verb == "PROT":
            if arg.upper() == "P" and self.secure:
                self.prot = True
                self.send("200 Data is private")
            elif arg.upper() == "C":
                self.prot = False
                self.send("200 Data is clear")
            else:
                self.send("536 Not that level")
            return
        if verb == "TYPE":
            self.send("200 Type set")
            return
        if verb == "PWD":
            self.send('257 "%s" is the current folder' % self.cwd.replace('"', '""'))
            return
        if verb in ("CWD", "CDUP"):
            target = self.virtual(arg if verb == "CWD" else "..")
            if os.path.isdir(self.real(target)):
                self.cwd = target
                self.send("250 Now in %s" % target)
            else:
                self.send("550 No such folder")
            return
        if verb == "EPSV":
            if s.no_epsv:
                self.send("502 Not here")
                return
            self.send("229 Entering Extended Passive Mode (|||%d|)" % self.open_pasv())
            return
        if verb == "PASV":
            p = self.open_pasv()
            self.send("227 Entering Passive Mode (10,99,99,99,%d,%d)" % (p // 256, p % 256))
            return
        if verb == "REST":
            try:
                self.rest = int(arg)
                self.send("350 Restarting at %d" % self.rest)
            except ValueError:
                self.send("501 A number")
            return
        if verb == "MLST":
            if s.no_mlst:
                self.send("502 Not here")
                return
            real = self.real(arg or ".")
            if not os.path.exists(real):
                self.send("550 No such file")
                return
            self.sock.sendall(("250-Listing %s\r\n %s\r\n250 End\r\n"
                               % (arg, self.facts(real, self.virtual(arg or ".")))).encode())
            return
        if verb == "SIZE":
            real = self.real(arg)
            if os.path.isfile(real):
                self.send("213 %d" % os.path.getsize(real))
            else:
                self.send("550 Not a plain file")
            return
        if verb == "MDTM":
            real = self.real(arg)
            if os.path.exists(real):
                self.send("213 " + time.strftime("%Y%m%d%H%M%S", time.gmtime(os.stat(real).st_mtime)))
            else:
                self.send("550 No such file")
            return
        if verb in ("MLSD", "LIST", "NLST"):
            if verb == "MLSD" and s.no_mlsd:
                self.send("502 Not here")
                return
            path = arg
            if verb == "LIST" and path.startswith("-"):
                path = ""
            real = self.real(path or ".")
            if not os.path.isdir(real):
                self.send("550 No such folder")
                return
            conn = self.data()
            if conn is None:
                self.send("425 No data connection")
                return
            self.send("150 Here it comes")
            lines = []
            for name in sorted(os.listdir(real)):
                full = os.path.join(real, name)
                if verb == "MLSD":
                    lines.append(self.facts(full, name))
                elif verb == "LIST":
                    lines.append(self.ls_line(full, name))
                else:
                    lines.append(name)
            if verb == "MLSD":
                lines.insert(0, "type=cdir;modify=20260101000000; .")
            conn.sendall(("".join(l + "\r\n" for l in lines)).encode())
            self.close_data(conn)
            self.send("226 Listed")
            return
        if verb == "RETR":
            real = self.real(arg)
            if not os.path.isfile(real):
                self.rest = 0
                self.send("550 No such file")
                return
            conn = self.data()
            if conn is None:
                self.send("425 No data connection")
                return
            with open(real, "rb") as f:
                f.seek(self.rest)
                payload = f.read()
            self.rest = 0
            self.send("150 Sending")
            try:
                whole = self.send_bytes(conn, payload)
            except (OSError, ssl.SSLError):
                self.send("426 The data connection closed")
                return
            if not whole:
                # The control connection dropped too: the server "went away".
                try:
                    self.sock.close()
                except OSError:
                    pass
                raise OSError("cut")
            self.close_data(conn)
            self.send("226 Sent")
            return
        if verb in ("STOR", "APPE"):
            if verb == "STOR" and self.rest and s.no_rest_stor:
                self.rest = 0
                if self.pasv:
                    self.pasv.close()
                    self.pasv = None
                self.send("554 Restarting a store is not done here")
                return
            real = self.real(arg)
            if os.path.isdir(real) or not os.path.isdir(os.path.dirname(real)):
                self.rest = 0
                self.send("553 Cannot store there")
                return
            conn = self.data()
            if conn is None:
                self.send("425 No data connection")
                return
            self.send("150 Ready for the bytes")
            if verb == "APPE":
                f = open(real, "ab")
            elif self.rest:
                f = open(real, "r+b" if os.path.exists(real) else "wb")
                f.seek(self.rest)
            else:
                f = open(real, "wb")
            self.rest = 0
            try:
                while True:
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    f.write(chunk)
            except (OSError, ssl.SSLError):
                f.close()
                self.send("426 The data connection closed")
                return
            f.close()
            self.close_data(conn)
            self.send("226 Stored")
            return
        if verb == "DELE":
            real = self.real(arg)
            if os.path.isfile(real):
                os.remove(real)
                self.send("250 Deleted")
            else:
                self.send("550 No such file")
            return
        if verb == "RMD":
            real = self.real(arg)
            try:
                os.rmdir(real)
                self.send("250 Removed")
            except OSError:
                self.send("550 Not removed")
            return
        if verb == "MKD":
            real = self.real(arg)
            try:
                os.mkdir(real)
                self.send('257 "%s" made' % self.virtual(arg))
            except OSError:
                self.send("550 Not made")
            return
        if verb == "RNFR":
            real = self.real(arg)
            if os.path.exists(real):
                self.rnfr = real
                self.send("350 And to what?")
            else:
                self.send("550 No such file")
            return
        if verb == "RNTO":
            if not self.rnfr:
                self.send("503 RNFR first")
                return
            try:
                os.replace(self.rnfr, self.real(arg))
                self.send("250 Renamed")
            except OSError:
                self.send("553 Not renamed")
            self.rnfr = None
            return
        self.send("502 %s is not done here" % verb)


class Server:
    pass


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, required=True)
    p.add_argument("--root", required=True)
    p.add_argument("--user", required=True)
    p.add_argument("--password", required=True)
    p.add_argument("--tls", choices=["none", "explicit", "implicit"], default="none")
    p.add_argument("--require-tls", action="store_true")
    p.add_argument("--cert")
    p.add_argument("--key")
    p.add_argument("--no-mlsd", action="store_true")
    p.add_argument("--no-mlst", action="store_true")
    p.add_argument("--no-epsv", action="store_true")
    p.add_argument("--no-rest-stor", action="store_true")
    p.add_argument("--cut-after", type=int)
    a = p.parse_args()

    s = Server()
    s.root = os.path.realpath(a.root)
    s.user, s.password = a.user, a.password
    s.tls, s.require_tls = a.tls, a.require_tls
    s.no_mlsd, s.no_mlst, s.no_epsv, s.no_rest_stor = a.no_mlsd, a.no_mlst, a.no_epsv, a.no_rest_stor
    s.cut_after = a.cut_after
    s.context = None

    if a.tls != "none":
        cert, key = a.cert, a.key
        if not cert:
            cert, key = make_cert(scratch.directory("ftppeer"))
        s.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        s.context.minimum_version = ssl.TLSVersion.TLSv1_2
        s.context.load_cert_chain(cert, key)

    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(("0.0.0.0", a.port))
    listener.listen(16)
    print("ready %d" % listener.getsockname()[1], flush=True)

    while True:
        conn, _ = listener.accept()
        Session(s, conn).start()


if __name__ == "__main__":
    # Stopped by SIGTERM, as test_ftp stops it: out through sys.exit, so the
    # scratch folder holding the certificate is removed (`scratch.py`).
    import signal
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))

    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)

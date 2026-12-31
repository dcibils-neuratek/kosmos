#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A mail server of Kosmos's own, on this Mac: IMAP and SMTP for the suites.

`docs/mail.md`, *How it is tested* - as `smbpeer.py` is Samba for the
sharing suites. Never a real mailbox: every message here is written for it,
every address is example.com, example.org or example.net.

IMAP4rev1 over TLS, with what `imap.lua` uses - CONDSTORE, MOVE, UIDPLUS,
SPECIAL-USE, IDLE - and SMTP with STARTTLS and AUTH PLAIN, which keeps what
it is sent for the suite to look at; and POP3 over the same Inbox, over TLS
and plain with STLS, for `pop3.lua`. Enough of each to hold a client to the
protocol, not a server for anybody to use.

For Mail's rework (`docs/mailrework.md`), all of it off unless a suite asks:
`peer.fill(box, n)` puts n made-up messages in a mailbox (R0's 10,000);
`peer.conversation()` a conversation of five across the Inbox and Sent and
two strangers with one subject (R4); `peer.gm = True` gives every message
Gmail's `X-GM-THRID`; and `peer.start_oauth()` an OAuth 2 provider of its
own over HTTPS - `/authorize` and `/token` - whose access tokens IMAP's
`AUTHENTICATE XOAUTH2` and SMTP's `AUTH XOAUTH2` then take (R6).

As a module, `Peer(work, cert, key)` and `peer.start()`; the suite reads and
changes `peer.boxes` and `peer.sent` directly. As a program, it serves the
same mailbox until stopped:

    mailpeer.py WORK            (WORK holding server.pem and server.key)
"""

import base64
import os
import re
import socket
import ssl
import sys
import threading
import time

USER = "lena@example.com"
PASSWORD = "test-only-word"

def png(width, height, rgb):
    """A real PNG of one colour, for a picture a message carries."""
    import struct
    import zlib

    def chunk(tag, data):
        return (struct.pack(">I", len(data)) + tag + data
                + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff))

    raw = b"".join(b"\0" + bytes(rgb) * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


# A picture sent inside a message: the route's map, 40 by 20, green.
PICTURE = base64.b64encode(png(40, 20, (0x0f, 0x5c, 0x4d))).decode()

# An attachment large enough that its literal comes in many reads: 300 KB
# of bytes, base64 in lines of 76.
BIG = bytes((i * 7) & 0xFF for i in range(300 * 1024))


def lines76(data):
    text = base64.b64encode(data).decode()
    return "\r\n".join(text[i:i + 76] for i in range(0, len(text), 76))


SEED = [
    ("From: =?windows-1252?Q?Tom=E1s_Ferreira?= <tomas@example.org>\r\n"
     "To: Lena Moreau <lena@example.com>\r\n"
     "Subject: =?windows-1252?Q?Caf=E9_on_Saturday?=\r\n"
     "Date: Tue, 6 Oct 2026 09:41:07 +0200\r\n"
     "Message-ID: <one@example.org>\r\n"
     "Content-Type: text/plain; charset=utf-8\r\n"
     "\r\n"
     "Lena,\r\n\r\n> shall we?\r\nYes - at ten, by the mill.\r\n").encode(),
    ("From: Greenway Rides <rides@example.net>\r\n"
     "To: lena@example.com\r\n"
     "Subject: This week's route\r\n"
     "Date: Wed, 7 Oct 2026 18:00:00 +0000\r\n"
     "Message-ID: <two@example.net>\r\n"
     "MIME-Version: 1.0\r\n"
     "Content-Type: multipart/related; boundary=rel\r\n"
     "\r\n"
     "--rel\r\n"
     "Content-Type: text/html; charset=utf-8\r\n"
     "\r\n"
     "<p>Forty kilometres. <img src=\"cid:map@example.net\"></p>\r\n"
     "--rel\r\n"
     "Content-Type: image/png\r\n"
     "Content-ID: <map@example.net>\r\n"
     "Content-Transfer-Encoding: base64\r\n"
     "\r\n" + PICTURE + "\r\n"
     "--rel--\r\n").encode(),
    ("From: Ana Ruiz <ana@example.com>\r\n"
     "To: lena@example.com\r\n"
     "Subject: The photos\r\n"
     "Date: Thu, 8 Oct 2026 08:15:00 +0100\r\n"
     "Message-ID: <three@example.com>\r\n"
     "MIME-Version: 1.0\r\n"
     "Content-Type: multipart/mixed; boundary=mix\r\n"
     "\r\n"
     "--mix\r\n"
     "Content-Type: text/plain\r\n"
     "\r\n"
     "Here they are.\r\n"
     "--mix\r\n"
     "Content-Type: application/octet-stream; name=\"photos.bin\"\r\n"
     "Content-Disposition: attachment; filename=\"photos.bin\"\r\n"
     "Content-Transfer-Encoding: base64\r\n"
     "\r\n" + lines76(BIG) + "\r\n"
     "--mix--\r\n").encode(),
]

# What IDLE brings: delivered while a client is idling.
ARRIVING = ("From: Bob <bob@example.net>\r\n"
            "To: lena@example.com\r\n"
            "Subject: While you were idling\r\n"
            "Date: Thu, 8 Oct 2026 12:00:00 +0000\r\n"
            "\r\n"
            "Hello.\r\n").encode()

# Mailboxes, their SPECIAL-USE, and a name outside ASCII (`Café`, in
# IMAP's modified UTF-7).
BOXES = [("INBOX", ""), ("Sent", "\\Sent"), ("Drafts", "\\Drafts"),
         ("Trash", "\\Trash"), ("Archive", "\\Archive"), ("Caf&AOk-", ""),
         # A folder inside a folder, and Gmail's own parent, which holds
         # mailboxes and cannot be opened.
         ("Projects", ""), ("Projects/Kosmos", ""), ("[Gmail]", "\\Noselect")]


class Box:
    def __init__(self, name, use, validity):
        self.name, self.use, self.validity = name, use, validity
        self.messages = []          # [{uid, flags, data, modseq}]
        self.next_uid = 1


class Peer:
    # `user` and `password`: whom this server takes, Lena by default - a
    # second account is a second Peer with another (Mail M8).
    def __init__(self, work, cert="server.pem", key="server.key", user=USER, password=PASSWORD):
        self.work = work
        self.user, self.password = user, password
        self.lock = threading.RLock()
        self.modseq = 1
        self.boxes = {}
        self.sent = []              # [{from, to, data}] what SMTP was given
        self.goodbye = True         # SMTP answers QUIT before it closes
        self.logins = []            # [(user, ok)]
        self.pop_logins = []        # [(user, ok, secure)]
        self.idle_delivers = True
        self.listeners = []
        self.gm = False             # X-GM-EXT-1: Gmail's thread numbers
        self.thrid = {}             # Message-ID -> X-GM-THRID
        self.oauth = None           # an OAuth provider, by start_oauth()
        self.sessions = []          # IMAP sessions open, for drop()
        self.moves = []             # [(from, to, uids)] each UID MOVE, as asked
        self.made = 0               # folders made by CREATE
        self.deleted = []           # [(name, messages it still held)] by DELETE
        self.refuse_create = None   # why CREATE says no, when it does
        self.idle_moves = False     # UID MOVE answers OK and moves nothing

        for i, (name, use) in enumerate(BOXES):
            self.boxes[name] = Box(name, use, 1000 + i)

        for data in SEED:
            self.deliver("INBOX", data)

        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(os.path.join(work, cert), os.path.join(work, key))

    # -- the mailbox ----------------------------------------------------

    def deliver(self, box, data, flags=()):
        with self.lock:
            b = self.boxes[box]
            self.modseq += 1
            m = {"uid": b.next_uid, "flags": set(flags), "data": data, "modseq": self.modseq}
            b.next_uid += 1
            b.messages.append(m)
            return m

    def fill(self, box, n, start=1767225600):
        """n made-up messages, oldest first, an hour apart from `start`."""
        with self.lock:
            for i in range(n):
                when = time.strftime("%a, %d %b %Y %H:%M:%S +0000", time.gmtime(start + i * 3600))
                data = ("From: Sender %d <sender%d@example.org>\r\n"
                        "To: %s\r\n"
                        "Subject: Message number %d\r\n"
                        "Date: %s\r\n"
                        "Message-ID: <fill-%d@example.org>\r\n"
                        "Content-Type: text/plain; charset=utf-8\r\n"
                        "\r\n"
                        "This is message %d of %d, made up for a test.\r\n"
                        % (i % 97, i % 97, self.user, i, when, i, i, n)).encode()
                self.deliver(box, data, ("\\Seen",) if i % 3 else ())

    # A conversation of five across the Inbox and Sent - a question, Lena's
    # answer kept in Sent, two replies, and a reply whose References were cut
    # to its parent alone - and two strangers who chose the same subject.
    CONVERSATION = [
        ("INBOX", "Marta <marta@example.org>", "lena@example.com", "Trip in May",
         "<trip1@example.org>", "", "Shall we go to the coast in May?"),
        ("Sent", "Lena Moreau <lena@example.com>", "marta@example.org", "Re: Trip in May",
         "<trip2@example.com>", "<trip1@example.org>", "Yes, the second week."),
        ("INBOX", "Marta <marta@example.org>", "lena@example.com", "Re: Trip in May",
         "<trip3@example.org>", "<trip1@example.org> <trip2@example.com>", "Booked the train."),
        ("INBOX", "Joan <joan@example.net>", "lena@example.com", "Re: Trip in May",
         "<trip4@example.net>", "<trip1@example.org> <trip2@example.com> <trip3@example.org>",
         "Can I come too?"),
        ("INBOX", "Marta <marta@example.org>", "lena@example.com", "Re: Trip in May",
         "<trip5@example.org>", "<trip4@example.net>", "Of course, Joan."),
        ("INBOX", "Kim <kim@example.org>", "lena@example.com", "Hello",
         "<hello1@example.org>", "", "Hello from Kim."),
        ("INBOX", "Lou <lou@example.net>", "lena@example.com", "Hello",
         "<hello2@example.net>", "", "Hello from Lou."),
    ]

    def conversation(self, start=1780000000):
        with self.lock:
            for i, (box, frm, to, subject, mid, refs, text) in enumerate(self.CONVERSATION):
                when = time.strftime("%a, %d %b %Y %H:%M:%S +0000", time.gmtime(start + i * 600))
                head = ("From: %s\r\nTo: %s\r\nSubject: %s\r\nDate: %s\r\nMessage-ID: %s\r\n"
                        % (frm, to, subject, when, mid))
                if refs:
                    head += "In-Reply-To: %s\r\nReferences: %s\r\n" % (refs.split()[-1], refs)
                thread = 7001 if "trip" in mid else 7100 + i
                self.thrid[mid.strip("<>")] = thread
                self.deliver(box, (head + "\r\n" + text + "\r\n").encode(), ("\\Seen",))

    def junk_box(self):
        """A Junk mailbox, `\\Junk` by SPECIAL-USE, for Mail's Junk
        (`docs/mailrework.md` R3). Not among BOXES, so the other parts'
        mailboxes stay as they were."""
        with self.lock:
            if "Junk" not in self.boxes:
                self.boxes["Junk"] = Box("Junk", "\\Junk", 1900)
            return self.boxes["Junk"]

    def thrid_of(self, m):
        found = re.search(rb"(?im)^Message-ID:\s*<([^>]+)>", m["data"])
        mid = found.group(1).decode(errors="replace") if found else ""
        return self.thrid.get(mid, 9000 + m["uid"])

    # -- OAuth 2: a provider of its own ------------------------------------

    def start_oauth(self, port=0):
        """`/authorize` approves at once and sends the browser back with a
        code; `/token` exchanges a code (PKCE S256 checked) or a refresh
        token. `expire()` makes every access token given so far fail, as an
        hour passing would; `revoke()` takes the refresh tokens back too."""
        self.oauth = OAuthProvider(self)
        self.oauth_port = self.listen(port, self.oauth.serve)
        return self.oauth_port

    def find(self, box, subject):
        with self.lock:
            for m in self.boxes[box].messages:
                if ("Subject: " + subject).encode() in m["data"]:
                    return m
        return None

    # -- serving --------------------------------------------------------

    def listen(self, port, handler):
        s = socket.socket()
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", port))
        s.listen(8)
        self.listeners.append(s)

        def loop():
            while True:
                try:
                    conn, _ = s.accept()
                except OSError:
                    return
                threading.Thread(target=handler, args=(conn,), daemon=True).start()

        threading.Thread(target=loop, daemon=True).start()
        return s.getsockname()[1]

    def start(self, imap_port=0, smtp_port=0):
        self.imap_port = self.listen(imap_port, self.imap)
        self.smtp_port = self.listen(smtp_port, self.smtp)
        return self.imap_port, self.smtp_port

    def start_pop(self, port=0, plain_port=0):
        """POP3 over TLS from the first byte, and plain with STLS."""
        self.pop_port = self.listen(port, lambda raw: self.pop(raw, True))
        self.pop_plain_port = self.listen(plain_port, lambda raw: self.pop(raw, False))
        return self.pop_port, self.pop_plain_port

    def drop(self):
        """Every IMAP connection closed, as a server restarting does: what
        signs in next signs in afresh."""
        with self.lock:
            sessions, self.sessions = self.sessions, []
        for sess in sessions:
            try:
                sess.f.conn.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            sess.f.close()

    def stop(self):
        for s in self.listeners:
            s.close()

    # -- IMAP -----------------------------------------------------------

    def imap(self, raw):
        try:
            conn = self.context.wrap_socket(raw, server_side=True)
        except (ssl.SSLError, OSError):
            raw.close()
            return
        Session(self, conn).run()

    # -- SMTP -----------------------------------------------------------

    def smtp(self, conn):
        f = Lines(conn)
        user = None
        mail_from, rcpts = None, []

        def say(text):
            f.write((text + "\r\n").encode())

        say("220 mailpeer.example.com ESMTP")

        try:
            while True:
                line = f.line()
                if line is None:
                    return
                word = line.split(" ", 1)[0].upper()

                if word in ("EHLO", "HELO"):
                    auth = "AUTH PLAIN XOAUTH2" if self.oauth else "AUTH PLAIN"
                    extras = [auth] if f.secure else ["STARTTLS"]
                    for e in ["mailpeer.example.com", "SIZE 35882577"] + extras[:-1]:
                        say("250-" + e)
                    say("250 " + extras[-1])
                elif word == "STARTTLS" and not f.secure:
                    say("220 go ahead")
                    f.start_tls(self.context)
                elif word == "AUTH":
                    parts = line.split()
                    if not f.secure:
                        say("530 STARTTLS first")
                        continue
                    if len(parts) > 1 and parts[1].upper() == "XOAUTH2" and self.oauth:
                        blob = base64.b64decode(parts[2]) if len(parts) > 2 else b""
                        who, ok = self.oauth.check_xoauth2(blob)
                        self.logins.append((who, ok, "xoauth2"))
                        if ok:
                            user = who
                            say("235 2.7.0 accepted")
                        else:
                            say("334 " + base64.b64encode(b'{"status":"401","schemes":"Bearer"}').decode())
                            f.line()
                            say("535 5.7.8 the token was not taken")
                        continue
                    blob = base64.b64decode(parts[2]) if len(parts) > 2 else b""
                    fields = blob.split(b"\0")
                    ok = len(fields) == 3 and fields[1].decode() == self.user \
                        and fields[2].decode() == self.password
                    self.logins.append((fields[1].decode() if len(fields) > 1 else "", ok))
                    if ok:
                        user = fields[1].decode()
                        say("235 2.7.0 accepted")
                    else:
                        say("535 5.7.8 those are not the right name and password")
                elif word == "MAIL":
                    if not user:
                        say("530 5.7.0 sign in first")
                        continue
                    mail_from, rcpts = re.search(r"<(.*?)>", line).group(1), []
                    say("250 2.1.0 ok")
                elif word == "RCPT":
                    to = re.search(r"<(.*?)>", line).group(1)
                    if to.endswith("@refused.example.com"):
                        say("550 5.1.1 no such person")
                        continue
                    rcpts.append(to)
                    say("250 2.1.5 ok")
                elif word == "DATA":
                    say("354 go on, end with a dot")
                    body = []
                    while True:
                        l = f.line()
                        if l is None:
                            return
                        if l == ".":
                            break
                        body.append(l[1:] if l.startswith("..") else l)
                    with self.lock:
                        self.sent.append({"from": mail_from, "to": rcpts,
                                          "data": "\r\n".join(body) + "\r\n"})
                    say("250 2.0.0 queued as %d" % len(self.sent))
                elif word == "QUIT":
                    if self.goodbye:
                        say("221 2.0.0 goodbye")
                    return
                else:
                    say("502 5.5.2 not understood")
        except (OSError, ssl.SSLError):
            pass
        finally:
            f.close()


    # -- POP3 -----------------------------------------------------------

    def pop(self, raw, tls):
        """The Inbox as a maildrop (RFC 1939): its messages numbered for the
        session, each's unique id its UID, and what DELE marked gone at QUIT.
        LIST counts a line's end as one byte, as a server keeping its mail
        with Unix line ends does - short of what RETR sends, which a client
        has to survive."""
        if tls:
            try:
                raw = self.context.wrap_socket(raw, server_side=True)
            except (ssl.SSLError, OSError):
                raw.close()
                return
        f = Lines(raw)
        user, signed, drop, marked = None, False, None, set()

        def say(text):
            f.write((text + "\r\n").encode())

        def caps():
            return ["USER", "UIDL", "TOP"] + ([] if f.secure else ["STLS"])

        def message(arg):
            try:
                n = int(arg)
            except ValueError:
                return None, None
            if drop is None or not 1 <= n <= len(drop) or n in marked:
                return None, n
            return drop[n - 1], n

        say("+OK mailpeer POP3 ready")

        try:
            while True:
                line = f.line()
                if line is None:
                    return
                word, _, arg = line.partition(" ")
                word = word.upper()

                if word == "CAPA":
                    say("+OK what I can do")
                    for c in caps():
                        say(c)
                    say(".")
                elif word == "STLS" and not f.secure:
                    say("+OK begin TLS")
                    f.start_tls(self.context)
                elif word == "USER":
                    if not f.secure:
                        say("-ERR not in the clear")
                        continue
                    user = arg
                    say("+OK and the password")
                elif word == "PASS":
                    ok = user == self.user and arg == self.password
                    self.pop_logins.append((user or "", ok, f.secure))
                    if not ok:
                        say("-ERR [AUTH] those are not the right name and password")
                        continue
                    signed = True
                    with self.lock:
                        drop = list(self.boxes["INBOX"].messages)
                    say("+OK %d messages" % len(drop))
                elif not signed and word != "QUIT":
                    say("-ERR sign in first")
                elif word == "STAT":
                    live = [m for i, m in enumerate(drop, 1) if i not in marked]
                    say("+OK %d %d" % (len(live), sum(self.pop_size(m) for m in live)))
                elif word in ("LIST", "UIDL"):
                    def item(m):
                        return self.pop_size(m) if word == "LIST" else "uid-%d" % m["uid"]
                    if arg:
                        m, n = message(arg)
                        say("+OK %d %s" % (n, item(m)) if m else "-ERR no such message")
                        continue
                    say("+OK")
                    for i, m in enumerate(drop, 1):
                        if i not in marked:
                            say("%d %s" % (i, item(m)))
                    say(".")
                elif word == "RETR":
                    m, n = message(arg)
                    if not m:
                        say("-ERR no such message")
                        continue
                    data = m["data"]
                    if not data.endswith(b"\r\n"):
                        data += b"\r\n"
                    stuffed = b"\r\n".join(b"." + l if l.startswith(b".") else l
                                            for l in data[:-2].split(b"\r\n"))
                    f.write(b"+OK %d octets\r\n" % self.pop_size(m) + stuffed + b"\r\n.\r\n")
                elif word == "DELE":
                    m, n = message(arg)
                    if not m:
                        say("-ERR no such message")
                        continue
                    marked.add(n)
                    say("+OK marked")
                elif word == "RSET":
                    marked.clear()
                    say("+OK")
                elif word == "NOOP":
                    say("+OK")
                elif word == "QUIT":
                    if signed and marked:
                        gone = {drop[n - 1]["uid"] for n in marked}
                        with self.lock:
                            b = self.boxes["INBOX"]
                            b.messages = [m for m in b.messages if m["uid"] not in gone]
                    say("+OK goodbye")
                    return
                else:
                    say("-ERR not understood")
        except (OSError, ssl.SSLError):
            pass
        finally:
            f.close()

    @staticmethod
    def pop_size(m):
        return len(m["data"]) - m["data"].count(b"\r\n")


class Lines:
    """A connection read a line at a time, and literals by size."""

    def __init__(self, conn):
        self.conn, self.buf, self.secure = conn, b"", isinstance(conn, ssl.SSLSocket)

    def fill(self):
        try:
            got = self.conn.recv(65536)
        except (OSError, ssl.SSLError):
            got = b""
        if not got:
            return False
        self.buf += got
        return True

    def line(self):
        while b"\r\n" not in self.buf:
            if not self.fill():
                return None
        line, self.buf = self.buf.split(b"\r\n", 1)
        return line.decode("utf-8", "replace")

    def bytes(self, n):
        while len(self.buf) < n:
            if not self.fill():
                return None
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def write(self, data):
        self.conn.sendall(data)

    def start_tls(self, context):
        self.conn = context.wrap_socket(self.conn, server_side=True)
        self.secure = True

    def close(self):
        try:
            self.conn.close()
        except OSError:
            pass


def tokens(text):
    """IMAP arguments: atoms, quoted strings, parenthesised lists."""
    out, stack, i = [], [], 0
    cur = out
    while i < len(text):
        c = text[i]
        if c == " ":
            i += 1
        elif c == "(":
            stack.append(cur)
            new = []
            cur.append(new)
            cur = new
            i += 1
        elif c == ")":
            cur = stack.pop() if stack else out
            i += 1
        elif c == '"':
            j, s = i + 1, []
            while j < len(text) and text[j] != '"':
                if text[j] == "\\":
                    j += 1
                s.append(text[j])
                j += 1
            cur.append("".join(s))
            i = j + 1
        else:
            j, depth = i, 0
            while j < len(text):
                if text[j] == "[":
                    depth += 1
                elif text[j] == "]":
                    depth -= 1
                elif depth <= 0 and text[j] in " ()":
                    break
                j += 1
            cur.append(text[i:j])
            i = j
    return out


def uid_set(text, top):
    out = set()
    for part in text.split(","):
        if ":" in part:
            a, b = part.split(":")
            a = top if a == "*" else int(a)
            b = top if b == "*" else int(b)
            lo, hi = min(a, b), max(a, b)
            out.update(range(lo, hi + 1))
        else:
            out.add(top if part == "*" else int(part))
    return out


class Session:
    def __init__(self, peer, conn):
        self.peer, self.f = peer, Lines(conn)
        self.user, self.box, self.condstore = None, None, False
        with peer.lock:
            peer.sessions.append(self)

    def say(self, text):
        self.f.write((text + "\r\n").encode())

    def caps(self):
        return ("IMAP4rev1 IDLE UIDPLUS MOVE SPECIAL-USE CONDSTORE ENABLE"
                + (" X-GM-EXT-1" if self.peer.gm else "")
                + ("" if self.user else " AUTH=PLAIN")
                + (" AUTH=XOAUTH2 SASL-IR" if self.peer.oauth and not self.user else ""))

    def read_command(self):
        """A command's line with its literals put in as quoted text."""
        line = self.f.line()
        if line is None:
            return None
        while True:
            m = re.search(r"\{(\d+)(\+?)\}$", line)
            if not m:
                return line
            if not m.group(2):
                self.say("+ go on")
            data = self.f.bytes(int(m.group(1)))
            if data is None:
                return None
            rest = self.f.line()
            if rest is None:
                return None
            self.literal = data
            line = line[:m.start()] + '"\0LIT\0"' + rest

    def run(self):
        self.say("* OK [CAPABILITY %s] mailpeer ready" % self.caps())
        try:
            while True:
                self.literal = None
                line = self.read_command()
                if line is None:
                    return
                tag, _, rest = line.partition(" ")
                cmd, _, args = rest.partition(" ")
                cmd = cmd.upper()
                if cmd == "UID":
                    sub, _, args = args.partition(" ")
                    cmd = "UID " + sub.upper()
                handler = getattr(self, "c_" + cmd.replace(" ", "_"), None)
                if handler is None:
                    self.say(tag + " BAD unknown command")
                    continue
                if cmd not in ("CAPABILITY", "LOGIN", "AUTHENTICATE", "LOGOUT", "NOOP") \
                        and not self.user:
                    self.say(tag + " NO sign in first")
                    continue
                with self.peer.lock:
                    pass
                if handler(tag, args) is False:
                    return
        except (OSError, ssl.SSLError):
            pass
        finally:
            self.f.close()

    # -- commands -------------------------------------------------------

    def c_CAPABILITY(self, tag, args):
        self.say("* CAPABILITY " + self.caps())
        self.say(tag + " OK done")

    def c_NOOP(self, tag, args):
        self.say(tag + " OK done")

    def c_LOGOUT(self, tag, args):
        self.say("* BYE see you")
        self.say(tag + " OK done")
        return False

    def c_LOGIN(self, tag, args):
        t = tokens(args)
        user = t[0] if t else ""
        word = t[1] if len(t) > 1 else ""
        if word == "\0LIT\0":
            word = self.literal.decode("utf-8", "replace")
        ok = user == self.peer.user and word == self.peer.password
        self.peer.logins.append((user, ok))
        if not ok:
            self.say(tag + " NO [AUTHENTICATIONFAILED] those are not the right name and password")
            return
        self.user = user
        self.say(tag + " OK [CAPABILITY %s] signed in" % self.caps())

    def c_AUTHENTICATE(self, tag, args):
        t = args.split()
        if not t or t[0].upper() != "XOAUTH2" or not self.peer.oauth:
            self.say(tag + " NO [CANNOT] not a mechanism this server has")
            return
        if len(t) > 1:
            blob = t[1]
        else:
            self.say("+ ")
            blob = self.f.line() or ""
        try:
            raw = base64.b64decode(blob)
        except ValueError:
            raw = b""
        who, ok = self.peer.oauth.check_xoauth2(raw)
        self.peer.logins.append((who, ok, "xoauth2"))
        if not ok:
            # RFC 7628: the error as a continuation, answered by an empty
            # line, and only then the NO.
            self.say("+ " + base64.b64encode(
                b'{"status":"401","schemes":"Bearer","scope":"https://mail.google.com/"}').decode())
            self.f.line()
            self.say(tag + " NO [AUTHENTICATIONFAILED] the token was not taken")
            return
        self.user = who
        self.say(tag + " OK [CAPABILITY %s] signed in" % self.caps())

    def c_ENABLE(self, tag, args):
        self.condstore = True
        self.say("* ENABLED CONDSTORE")
        self.say(tag + " OK done")

    def c_LIST(self, tag, args):
        with self.peer.lock:
            for name, b in self.peer.boxes.items():
                attrs = "\\HasNoChildren" + (" " + b.use if b.use else "")
                if b.use == "\\Noselect":
                    attrs = "\\Noselect \\HasChildren"
                self.say('* LIST (%s) "/" "%s"' % (attrs, name))
        self.say(tag + " OK done")

    def c_CREATE(self, tag, args):
        name = tokens(args)[0]
        with self.peer.lock:
            if self.peer.refuse_create:
                self.say(tag + " NO [OVERQUOTA] " + self.peer.refuse_create)
                return
            if name in self.peer.boxes:
                self.say(tag + " NO [ALREADYEXISTS] there is one")
                return
            self.peer.made += 1
            self.peer.boxes[name] = Box(name, None, 3000 + self.peer.made)
        self.say(tag + " OK made")

    def c_SUBSCRIBE(self, tag, args):
        self.say(tag + " OK done")

    def c_RENAME(self, tag, args):
        old, new = tokens(args)[:2]
        with self.peer.lock:
            if old not in self.peer.boxes or new in self.peer.boxes:
                self.say(tag + " NO cannot")
                return
            for name in [n for n in self.peer.boxes if n == old or n.startswith(old + "/")]:
                b = self.peer.boxes.pop(name)
                b.name = new + name[len(old):]
                self.peer.boxes[b.name] = b
        self.say(tag + " OK renamed")

    def c_DELETE(self, tag, args):
        name = tokens(args)[0]
        with self.peer.lock:
            b = self.peer.boxes.pop(name, None)
            if b is None:
                self.say(tag + " NO no such mailbox")
                return
            self.peer.deleted.append((name, len(b.messages)))
        self.say(tag + " OK deleted")

    def c_STATUS(self, tag, args):
        t = tokens(args)
        with self.peer.lock:
            b = self.peer.boxes.get(t[0])
            if not b:
                self.say(tag + " NO no such mailbox")
                return
            unseen = sum(1 for m in b.messages if "\\Seen" not in m["flags"])
            self.say('* STATUS "%s" (MESSAGES %d UNSEEN %d UIDNEXT %d)'
                     % (b.name, len(b.messages), unseen, b.next_uid))
        self.say(tag + " OK done")

    def c_SELECT(self, tag, args):
        t = tokens(args)
        with self.peer.lock:
            b = self.peer.boxes.get(t[0])
            if not b:
                self.say(tag + " NO no such mailbox")
                return
            if len(t) > 1 and isinstance(t[1], list) and "CONDSTORE" in [x.upper() for x in t[1]]:
                self.condstore = True
            self.box = b
            self.say("* FLAGS (\\Seen \\Flagged \\Answered \\Deleted \\Draft)")
            self.say("* %d EXISTS" % len(b.messages))
            self.say("* OK [UIDVALIDITY %d] valid" % b.validity)
            self.say("* OK [UIDNEXT %d] next" % b.next_uid)
            self.say("* OK [HIGHESTMODSEQ %d] modseq" % self.peer.modseq)
        self.say(tag + " OK [READ-WRITE] selected")

    def fetch_line(self, seq, m, items, body):
        parts = ["UID %d" % m["uid"], "FLAGS (%s)" % " ".join(sorted(m["flags"]))]
        if self.condstore:
            parts.append("MODSEQ (%d)" % m["modseq"])
        if "RFC822.SIZE" in items:
            parts.append("RFC822.SIZE %d" % len(m["data"]))
        if "X-GM-THRID" in items and self.peer.gm:
            parts.append("X-GM-THRID %d" % self.peer.thrid_of(m))
        head = "* %d FETCH (%s" % (seq, " ".join(parts))
        if "BODY.PEEK[HEADER]" in items and not body:
            data = m["data"]
            end = data.find(b"\r\n\r\n")
            data = data[:end + 4] if end >= 0 else data
            self.f.write((head + " BODY[HEADER] {%d}\r\n" % len(data)).encode() + data + b")\r\n")
        elif body:
            self.f.write((head + " BODY[] {%d}\r\n" % len(m["data"])).encode()
                         + m["data"] + b")\r\n")
        else:
            self.say(head + ")")

    def c_UID_FETCH(self, tag, args):
        t = tokens(args)
        items = " ".join(x if isinstance(x, str) else "" for x in (t[1] if isinstance(t[1], list) else [t[1]])).upper()
        since = None
        if len(t) > 2 and isinstance(t[2], list) and t[2][0].upper() == "CHANGEDSINCE":
            since = int(t[2][1])
            self.condstore = True
        with self.peer.lock:
            msgs = self.box.messages
            top = msgs[-1]["uid"] if msgs else 0
            want = uid_set(t[0], top)
            # `n:*` names the last message even when its UID is below n.
            if "*" in t[0] and msgs:
                want.add(top)
            for seq, m in enumerate(msgs, 1):
                if m["uid"] in want and (since is None or m["modseq"] > since):
                    self.fetch_line(seq, m, items, "BODY.PEEK[]" in items or "BODY[]" in items)
                    if "BODY[]" in items and "BODY.PEEK" not in items:
                        m["flags"].add("\\Seen")
        self.say(tag + " OK done")

    def c_FETCH(self, tag, args):
        """By place in the mailbox, as a first look asks for the newest."""
        t = tokens(args)
        items = " ".join(x if isinstance(x, str) else "" for x in (t[1] if isinstance(t[1], list) else [t[1]])).upper()
        with self.peer.lock:
            msgs = self.box.messages
            want = uid_set(t[0], len(msgs))
            for seq, m in enumerate(msgs, 1):
                if seq in want:
                    self.fetch_line(seq, m, items, "BODY.PEEK[]" in items)
        self.say(tag + " OK done")

    def c_UID_SEARCH(self, tag, args):
        t = tokens(args)
        with self.peer.lock:
            msgs = self.box.messages
            top = msgs[-1]["uid"] if msgs else 0
            want = uid_set(t[1], top) if len(t) > 1 and t[0].upper() == "UID" else None
            found = [str(m["uid"]) for m in msgs if want is None or m["uid"] in want]
        self.say("* SEARCH" + ("".join(" " + u for u in found)))
        self.say(tag + " OK done")

    def c_UID_STORE(self, tag, args):
        t = tokens(args)
        how = t[1].upper()
        flags = set(t[2])
        with self.peer.lock:
            msgs = self.box.messages
            want = uid_set(t[0], msgs[-1]["uid"] if msgs else 0)
            for seq, m in enumerate(msgs, 1):
                if m["uid"] not in want:
                    continue
                before = set(m["flags"])
                if how.startswith("+"):
                    m["flags"] |= flags
                elif how.startswith("-"):
                    m["flags"] -= flags
                else:
                    m["flags"] = set(flags)
                if m["flags"] != before:
                    self.peer.modseq += 1
                    m["modseq"] = self.peer.modseq
                if ".SILENT" not in how:
                    self.fetch_line(seq, m, "", False)
        self.say(tag + " OK done")

    def take(self, uids_text, to_name, remove):
        with self.peer.lock:
            dest = self.peer.boxes.get(to_name)
            if not dest:
                return None
            msgs = self.box.messages
            want = uid_set(uids_text, msgs[-1]["uid"] if msgs else 0)
            src, dst, gone = [], [], []
            for seq, m in enumerate(msgs, 1):
                if m["uid"] in want:
                    n = self.peer.deliver(dest.name, m["data"], m["flags"])
                    src.append(str(m["uid"]))
                    dst.append(str(n["uid"]))
                    gone.append(seq)
            if remove:
                self.box.messages = [m for m in msgs if m["uid"] not in want]
            return dest, src, dst, gone

    def c_UID_MOVE(self, tag, args):
        t = tokens(args)
        if self.peer.idle_moves:
            self.say(tag + " OK done")
            return
        got = self.take(t[0], t[1], True)
        if not got:
            self.say(tag + " NO [TRYCREATE] no such mailbox")
            return
        dest, src, dst, gone = got
        with self.peer.lock:
            self.peer.moves.append((self.box.name, dest.name, [int(u) for u in src]))
        self.say("* OK [COPYUID %d %s %s] moved" % (dest.validity, ",".join(src), ",".join(dst)))
        for seq in sorted(gone, reverse=True):
            self.say("* %d EXPUNGE" % seq)
        self.say(tag + " OK done")

    def c_UID_COPY(self, tag, args):
        t = tokens(args)
        got = self.take(t[0], t[1], False)
        if not got:
            self.say(tag + " NO [TRYCREATE] no such mailbox")
            return
        dest, src, dst, _ = got
        self.say(tag + " OK [COPYUID %d %s %s] copied" % (dest.validity, ",".join(src), ",".join(dst)))

    def c_UID_EXPUNGE(self, tag, args):
        t = tokens(args)
        with self.peer.lock:
            msgs = self.box.messages
            want = uid_set(t[0], msgs[-1]["uid"] if msgs else 0)
            gone = [seq for seq, m in enumerate(msgs, 1)
                    if m["uid"] in want and "\\Deleted" in m["flags"]]
            self.box.messages = [m for seq, m in enumerate(msgs, 1) if seq not in gone]
        for seq in sorted(gone, reverse=True):
            self.say("* %d EXPUNGE" % seq)
        self.say(tag + " OK done")

    def c_APPEND(self, tag, args):
        t = tokens(args)
        name = t[0]
        flags = t[1] if len(t) > 2 and isinstance(t[1], list) else []
        with self.peer.lock:
            b = self.peer.boxes.get(name)
            if not b or self.literal is None:
                self.say(tag + " NO [TRYCREATE] no such mailbox")
                return
            m = self.peer.deliver(name, self.literal, flags)
        self.say(tag + " OK [APPENDUID %d %d] appended" % (b.validity, m["uid"]))

    def c_IDLE(self, tag, args):
        self.say("+ idling")
        if self.peer.idle_delivers and self.box is not None and self.box.name == "INBOX":
            self.peer.idle_delivers = False
            time.sleep(0.3)
            self.peer.deliver("INBOX", ARRIVING)
            self.say("* %d EXISTS" % len(self.box.messages))
        line = self.f.line()
        if line is None:
            return False
        self.say(tag + " OK IDLE done" if line.upper() == "DONE" else tag + " BAD expected DONE")


class OAuthProvider:
    """An OAuth 2 provider for the suite, over HTTPS with the peer's
    certificate: `/authorize` and `/token`, as Google's and Microsoft's
    are shaped (RFC 6749, RFC 7636). Never anybody's account."""

    CLIENT = "kosmos-test-client"

    def __init__(self, peer):
        self.peer = peer
        self.codes = {}             # code -> (challenge, redirect, user)
        self.access = {}            # token -> user
        self.refresh = {}           # token -> user
        self.given = []             # [(grant, ok)]
        self.count = 0
        # A refresh answered with a new refresh token past the keyring's
        # 128-byte shape, as Microsoft's are (`keyproto.h`, *A long
        # secret*): the old one still good, as Microsoft's stays a while.
        self.rotate_long = False
        self.long_given = []        # the long refresh tokens handed out

    def token(self, kind):
        self.count += 1
        return "%s-%d-%s" % (kind, self.count, os.urandom(6).hex())

    def expire(self):
        with self.peer.lock:
            self.access.clear()

    def revoke(self):
        with self.peer.lock:
            self.access.clear()
            self.refresh.clear()

    def check_xoauth2(self, raw):
        fields = raw.split(b"\1")
        user, bearer = "", ""
        for f in fields:
            if f.startswith(b"user="):
                user = f[5:].decode(errors="replace")
            elif f.startswith(b"auth=Bearer "):
                bearer = f[12:].decode(errors="replace")
        with self.peer.lock:
            return user, bool(bearer) and self.access.get(bearer) == user

    def serve(self, raw):
        try:
            conn = self.peer.context.wrap_socket(raw, server_side=True)
        except (ssl.SSLError, OSError):
            raw.close()
            return
        f = Lines(conn)
        try:
            line = f.line()
            if not line:
                return
            method, target = (line.split(" ") + ["", ""])[:2]
            length = 0
            while True:
                h = f.line()
                if h is None:
                    return
                if h == "":
                    break
                name, _, value = h.partition(":")
                if name.strip().lower() == "content-length":
                    length = int(value.strip() or "0")
            body = f.bytes(length).decode(errors="replace") if length else ""
            path, _, query = target.partition("?")
            status, head, out = self.answer(method, path, query, body)
            data = out.encode()
            f.write(("HTTP/1.1 %s\r\n%sContent-Length: %d\r\nConnection: close\r\n\r\n"
                     % (status, "".join("%s: %s\r\n" % kv for kv in head), len(data))).encode() + data)
        except (OSError, ssl.SSLError, ValueError):
            pass
        finally:
            f.close()

    @staticmethod
    def form(text):
        from urllib.parse import parse_qs
        return {k: v[0] for k, v in parse_qs(text, keep_blank_values=True).items()}

    def answer(self, method, path, query, body):
        import hashlib
        import json
        from urllib.parse import urlencode

        def js(status, obj):
            return status, [("Content-Type", "application/json")], json.dumps(obj)

        if path == "/authorize" and method == "GET":
            q = self.form(query)
            if q.get("client_id") != self.CLIENT or q.get("code_challenge_method") != "S256":
                return "400 Bad Request", [], "not a sign-in this provider takes"
            code = self.token("code")
            with self.peer.lock:
                self.codes[code] = (q.get("code_challenge", ""), q.get("redirect_uri", ""),
                                    q.get("login_hint") or self.peer.user)
            back = q.get("redirect_uri", "") + "?" + urlencode({"code": code, "state": q.get("state", "")})
            return "302 Found", [("Location", back)], ""

        if path == "/token" and method == "POST":
            q = self.form(body)
            grant = q.get("grant_type")
            if q.get("client_id") != self.CLIENT:
                return js("401 Unauthorized", {"error": "invalid_client"})
            with self.peer.lock:
                if grant == "authorization_code":
                    c = self.codes.pop(q.get("code", ""), None)
                    verifier = q.get("code_verifier", "").encode()
                    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier).digest()).rstrip(b"=").decode()
                    ok = c is not None and c[0] == challenge and c[1] == q.get("redirect_uri")
                    self.given.append((grant, ok))
                    if not ok:
                        return js("400 Bad Request", {"error": "invalid_grant",
                                                      "error_description": "that code is not one"})
                    user = c[2]
                    refresh = self.token("refresh")
                    self.refresh[refresh] = user
                elif grant == "refresh_token":
                    refresh = q.get("refresh_token", "")
                    user = self.refresh.get(refresh)
                    self.given.append((grant, user is not None))
                    if user is None:
                        return js("400 Bad Request", {"error": "invalid_grant",
                                                      "error_description": "the token was taken back"})
                    if self.rotate_long:
                        refresh = self.token("refresh") + "." + "M" * 1000
                        self.refresh[refresh] = user
                        self.long_given.append(refresh)
                else:
                    return js("400 Bad Request", {"error": "unsupported_grant_type"})
                access = self.token("access")
                self.access[access] = user
            return js("200 OK", {"access_token": access, "refresh_token": refresh,
                                 "expires_in": 3599, "token_type": "Bearer",
                                 "scope": "https://mail.google.com/"})

        return "404 Not Found", [], "nothing here"


def main():
    work = sys.argv[1] if len(sys.argv) > 1 else "."
    peer = Peer(work)
    imap_port, smtp_port = peer.start(int(os.environ.get("IMAP_PORT", "9930")),
                                      int(os.environ.get("SMTP_PORT", "5870")))
    print("mailpeer: IMAP over TLS on %d, SMTP on %d, %s" % (imap_port, smtp_port, USER))
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        peer.stop()


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A small IRC server on this Mac, for Chat's suite (`docs/irc.md`, C2).

Enough of IRC for `chatd` to be held to: CAP LS 302 and REQ, SASL PLAIN,
registration with a nickname that may be taken (433), 005, the MOTD, PING
both ways, JOIN with its topic and NAMES, PART, NICK, TOPIC, PRIVMSG and
NOTICE to channels and people, echo-message and server-time, and LIST
with ELIST's mask and people conditions (`M` and `U`) over the channels
joined and a few that only exist to be listed (`LISTED`). TLS on one
port, from the first byte, with a certificate `run_tls.pki` made; plain
text on another.

One person lives here who is not a connection: **ana**, an operator in
every channel, whose nickname is therefore taken and who says what the
suite tells her to (`peer.say`). What every connection sends is kept,
line by line, in `peer.heard`, for the suite to read back.

`docs/irc.md` C2 names Ergo, downloaded and run on the Mac, as the server
for `x86-irc`; this stands in for it until then, and keeps the suite free
of a download. It is not a server for people: one process, one network,
no flood control, no modes beyond ranks.

    python3 tools/ircpeer.py [--plain PORT] [--tls PORT WORKDIR]
"""

import base64
import os
import socket
import ssl
import sys
import threading
import time

USER = "dan"
PASSWORD = "correct horse"
NETWORK = "PeerNet"
SERVER = "peer.kosmos.test"
CAPS = {"multi-prefix": None, "sasl": "PLAIN", "server-time": None, "message-tags": None,
        "echo-message": None, "away-notify": None, "cap-notify": None, "batch": None,
        "draft/chathistory": None}
# How many lines one CHATHISTORY answer holds at most, as Ergo's
# `history.chathistory-maxmessages`.
HISTORY_MOST = 100
BOT = "ana"
# Channels that are only listed, never joined unless somebody joins them:
# (name, people, topic), for Chat's Browse Channels.
LISTED = [("#linux", 40, "Linux, all of it"), ("#kosmos-dev", 12, "Building Kosmos"),
          ("#linux-help", 7, "Help with Linux, \x02bold\x02 and all"), ("#music", 3, "Songs"),
          ("#quiet", 1, "")]


def fold(name):
    """RFC 1459's casemapping, which this server announces."""
    return name.lower().translate(str.maketrans("[]\\~", "{}|^"))


def stamp():
    t = time.time()
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(t)) + ".%03dZ" % int((t % 1) * 1000)


def parse(line):
    """A line into tags, source, command and parameters."""
    tags, source = {}, None
    if line.startswith("@"):
        raw, _, line = line.partition(" ")
        for item in raw[1:].split(";"):
            k, _, v = item.partition("=")
            tags[k] = v
    line = line.lstrip(" ")
    if line.startswith(":"):
        source, _, line = line[1:].partition(" ")
    trailing = None
    if " :" in line:
        line, _, trailing = line.partition(" :")
    words = line.split()
    if not words:
        return None
    params = words[1:] + ([trailing] if trailing is not None else [])
    return {"tags": tags, "source": source, "command": words[0].upper(), "params": params}


class Client:
    def __init__(self, peer, conn, secure):
        self.peer, self.conn, self.secure = peer, conn, secure
        self.nick, self.user, self.caps = None, None, set()
        self.negotiating, self.registered, self.account = False, False, None
        self.sasl, self.buf, self.lock = None, b"", threading.Lock()
        self.alive = True

    @property
    def mask(self):
        return "%s!~%s@kosmos.test" % (self.nick, self.user or self.nick)

    def send(self, line, tags=None):
        if tags and ("message-tags" in self.caps or "server-time" in self.caps):
            line = "@" + ";".join("%s=%s" % kv for kv in tags.items()) + " " + line
        data = (line + "\r\n").encode()
        with self.lock:
            try:
                self.conn.sendall(data)
            except OSError:
                self.alive = False

    def num(self, code, *params):
        last = list(params)
        text = " ".join(last[:-1] + [":" + last[-1]]) if last else ""
        self.send(":%s %s %s %s" % (SERVER, code, self.nick or "*", text))

    def run(self):
        try:
            while self.alive:
                piece = self.conn.recv(4096)
                if not piece:
                    break
                self.buf += piece
                while b"\n" in self.buf:
                    raw, _, self.buf = self.buf.partition(b"\n")
                    line = raw.rstrip(b"\r").decode("utf-8", "replace")
                    if not line:
                        continue
                    self.peer.hear(self, line)
                    m = parse(line)
                    if m:
                        self.handle(m)
        except (OSError, ssl.SSLError):
            pass
        finally:
            self.peer.gone(self)

    # -- registration --------------------------------------------------

    def maybe_welcome(self):
        if self.registered or not self.nick or not self.user or self.negotiating:
            return
        self.registered = True
        self.num("001", "Welcome to the %s IRC Network %s" % (NETWORK, self.nick))
        self.num("002", "Your host is %s" % SERVER)
        self.num("003", "This server was created for a test")
        self.send(":%s 004 %s %s ircpeer-1 iow ovntk" % (SERVER, self.nick, SERVER))
        self.send(":%s 005 %s CASEMAPPING=rfc1459 CHANTYPES=# PREFIX=(ov)@+ NICKLEN=30 "
                  "CHANMODES=b,k,l,imnt ELIST=MU NETWORK=%s :are supported by this server"
                  % (SERVER, self.nick, NETWORK))
        self.num("375", "- %s Message of the day -" % SERVER)
        self.num("372", "- Kosmos's test network")
        self.num("376", "End of /MOTD command.")

    def handle(self, m):
        c, p = m["command"], m["params"]
        peer = self.peer

        if c == "CAP":
            sub = (p[0] if p else "").upper()
            if sub == "LS":
                self.negotiating = True
                listed = " ".join(k if v is None else "%s=%s" % (k, v) for k, v in CAPS.items())
                self.send(":%s CAP %s LS :%s" % (SERVER, self.nick or "*", listed))
            elif sub == "REQ":
                asked = (p[1] if len(p) > 1 else "").split()
                if all(a.lstrip("-") in CAPS for a in asked):
                    for a in asked:
                        if a.startswith("-"):
                            self.caps.discard(a[1:])
                        else:
                            self.caps.add(a)
                    self.send(":%s CAP %s ACK :%s" % (SERVER, self.nick or "*", " ".join(asked)))
                else:
                    self.send(":%s CAP %s NAK :%s" % (SERVER, self.nick or "*", " ".join(asked)))
            elif sub == "END":
                self.negotiating = False
                self.maybe_welcome()
            return

        if c == "AUTHENTICATE":
            arg = p[0] if p else ""
            if "sasl" not in self.caps:
                self.num("904", "SASL authentication failed")
            elif self.sasl is None:
                if arg.upper() == "PLAIN":
                    self.sasl = ""
                    self.send("AUTHENTICATE +")
                else:
                    self.num("908", "PLAIN", "are available SASL mechanisms")
                    self.num("904", "SASL authentication failed")
            elif arg == "*":
                self.sasl = None
                self.num("906", "SASL authentication aborted")
            else:
                if arg != "+":
                    self.sasl += arg
                if len(arg) == 400:
                    return
                try:
                    _, who, secret = base64.b64decode(self.sasl).split(b"\0")
                    ok = who.decode() == USER and secret.decode() == PASSWORD
                except (ValueError, UnicodeDecodeError):
                    ok, who = False, b"?"
                self.sasl = None
                peer.sasl.append((who.decode(errors="replace"), ok))
                if ok:
                    self.account = USER
                    self.send(":%s 900 %s %s %s :You are now logged in as %s"
                              % (SERVER, self.nick or "*", self.mask, USER, USER))
                    self.num("903", "SASL authentication successful")
                else:
                    self.num("904", "SASL authentication failed")
            return

        if c == "PING":
            self.send(":%s PONG %s :%s" % (SERVER, SERVER, p[0] if p else ""))
            return

        if c == "PONG":
            peer.pongs.append(p[-1] if p else "")
            return

        if c == "NICK":
            want = p[0] if p else ""
            if not want or fold(want) == fold(BOT) or peer.nick_taken(want, self):
                self.send(":%s 433 %s %s :Nickname is already in use"
                          % (SERVER, self.nick or "*", want))
                return
            old = self.mask
            had = self.nick
            self.nick = want
            if self.registered and had:
                peer.everyone_with(self, ":%s NICK %s" % (old, want))
            self.maybe_welcome()
            return

        if c == "USER":
            self.user = p[0] if p else "user"
            self.maybe_welcome()
            return

        if not self.registered:
            self.num("451", "You have not registered")
            return

        if c == "JOIN":
            for name in (p[0] if p else "").split(","):
                if name.startswith("#"):
                    peer.join(self, name)
        elif c == "PART":
            peer.part(self, p[0] if p else "", p[1] if len(p) > 1 else None)
        elif c == "TOPIC":
            peer.topic(self, p[0] if p else "", p[1] if len(p) > 1 else None)
        elif c in ("PRIVMSG", "NOTICE"):
            if len(p) < 2:
                self.num("412", "No text to send")
                return
            peer.message(self, c, p[0], p[1])
        elif c == "AWAY":
            pass
        elif c == "CHATHISTORY":
            peer.chathistory(self, p)
        elif c == "LIST":
            peer.list_channels(self, p)
        elif c == "QUIT":
            peer.quit(self, p[0] if p else "Quit")
            self.alive = False
            try:
                self.conn.close()
            except OSError:
                pass
        else:
            self.num("421", c, "Unknown command")


class Peer:
    def __init__(self, work=None, cert="good.pem", key="server.key"):
        self.lock = threading.RLock()
        self.clients = []
        self.channels = {}          # fold(name) -> {"name", "members": set of Client, "topic"}
        self.history = {}           # fold(name) -> [(time, source, kind, text)], as Ergo keeps it
        self.replayed = []          # (nick, target, how many), each CHATHISTORY answered
        self.lists = []             # (nick, conditions), each LIST answered
        self.batches = 0
        self.heard = []             # (nick, line), every line every connection sent
        self.sasl = []              # (name, ok)
        self.pongs = []
        self.listeners = []
        self.connections = 0
        self.banned = None          # the reason given to every connection, while set
        self.context = None
        if work:
            self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            self.context.load_cert_chain(os.path.join(work, cert), os.path.join(work, key))

    # -- serving -------------------------------------------------------

    def listen(self, port, secure):
        s = socket.socket()
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", port))
        s.listen(8)
        self.listeners.append(s)

        def loop():
            while True:
                try:
                    raw, _ = s.accept()
                except OSError:
                    return
                threading.Thread(target=self.serve, args=(raw, secure), daemon=True).start()

        threading.Thread(target=loop, daemon=True).start()
        return s.getsockname()[1]

    def serve(self, raw, secure):
        conn = raw
        if secure:
            try:
                conn = self.context.wrap_socket(raw, server_side=True)
            except (ssl.SSLError, OSError):
                raw.close()
                return
        client = Client(self, conn, secure)
        with self.lock:
            self.clients.append(client)
            self.connections += 1
        if self.banned:
            client.send("ERROR :Closing Link: kosmos.test (%s)" % self.banned)
            client.alive = False
            try:
                conn.close()
            except OSError:
                pass
            self.gone(client)
            return
        client.run()

    def start(self, tls_port=0, plain_port=0):
        """Both ports; (tls, plain). TLS only when a certificate was given."""
        tls = self.listen(tls_port, True) if self.context else None
        plain = self.listen(plain_port, False)
        return tls, plain

    def stop(self):
        """Nobody can connect, and everyone connected is cut off."""
        for s in self.listeners:
            try:
                s.close()
            except OSError:
                pass
        self.listeners = []
        self.drop()

    def ban(self, reason):
        """Every connection told it is banned and cut, and every new one too."""
        self.banned = reason
        with self.lock:
            clients = list(self.clients)
        for c in clients:
            c.send("ERROR :Closing Link: kosmos.test (%s)" % reason)
        self.drop()

    def unban(self):
        self.banned = None

    def drop(self):
        """Every connection cut, as a network that goes away cuts them."""
        with self.lock:
            clients = list(self.clients)
        for c in clients:
            c.alive = False
            try:
                c.conn.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                c.conn.close()
            except OSError:
                pass

    # -- what the suite reads and does --------------------------------

    def hear(self, client, line):
        with self.lock:
            self.heard.append((client.nick, line))

    def lines(self, since=0):
        with self.lock:
            return list(self.heard[since:])

    def wait_line(self, test, since=0, seconds=30):
        """The first line heard after `since` that `test(nick, line)` likes."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            for nick, line in self.lines(since):
                if test(nick, line):
                    return nick, line
            time.sleep(0.05)
        return None

    def wait(self, test, seconds=30):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if test():
                return True
            time.sleep(0.05)
        return False

    def member(self, nick, channel):
        with self.lock:
            ch = self.channels.get(fold(channel))
            return bool(ch) and any(c.nick and fold(c.nick) == fold(nick) for c in ch["members"])

    def say(self, channel, text, who=BOT, kind="PRIVMSG"):
        """`who`, who is not a connection, says `text` to a channel or a person."""
        with self.lock:
            if channel.startswith("#"):
                ch = self.channels.get(fold(channel))
                targets = list(ch["members"]) if ch else []
            else:
                targets = [c for c in self.clients if c.nick and fold(c.nick) == fold(channel)]
        t = stamp()
        if channel.startswith("#"):
            self.keep(channel, t, "%s!~%s@kosmos.test" % (who, who), kind, text)
        for c in targets:
            c.send(":%s!~%s@kosmos.test %s %s :%s" % (who, who, kind, channel, text),
                   {"time": t})

    def ping(self, token):
        with self.lock:
            clients = [c for c in self.clients if c.registered]
        for c in clients:
            c.send("PING :%s" % token)

    # -- the network ---------------------------------------------------

    def nick_taken(self, want, me):
        with self.lock:
            return any(c is not me and c.nick and fold(c.nick) == fold(want) and c.alive
                       for c in self.clients)

    def everyone_with(self, client, line):
        """`line` to everyone who shares a channel with `client`, and to it."""
        with self.lock:
            seen = {client}
            for ch in self.channels.values():
                if client in ch["members"]:
                    seen |= ch["members"]
        for c in seen:
            c.send(line)

    def join(self, client, name):
        with self.lock:
            ch = self.channels.setdefault(fold(name), {"name": name, "members": set(),
                                                       "topic": "Kosmos, tested"})
            if client in ch["members"]:
                return
            ch["members"].add(client)
            members = list(ch["members"])
        for c in members:
            c.send(":%s JOIN %s" % (client.mask, ch["name"]), {"time": stamp()})
        if ch["topic"]:
            client.num("332", ch["name"], ch["topic"])
            client.send(":%s 333 %s %s %s %d" % (SERVER, client.nick, ch["name"],
                                                 "ana!~ana@kosmos.test", 1764700000))
        names = ["@" + BOT] + [c.nick for c in members]
        client.send(":%s 353 %s = %s :%s" % (SERVER, client.nick, ch["name"], " ".join(names)))
        client.num("366", ch["name"], "End of /NAMES list.")

    def part(self, client, name, why):
        with self.lock:
            ch = self.channels.get(fold(name))
            if not ch or client not in ch["members"]:
                client.num("442", name, "You're not on that channel")
                return
            members = list(ch["members"])
            ch["members"].discard(client)
        line = ":%s PART %s" % (client.mask, ch["name"]) + (" :%s" % why if why else "")
        for c in members:
            c.send(line)

    def topic(self, client, name, text):
        with self.lock:
            ch = self.channels.get(fold(name))
        if not ch:
            client.num("403", name, "No such channel")
            return
        if text is None:
            client.num("332", ch["name"], ch["topic"])
            return
        ch["topic"] = text
        for c in list(ch["members"]):
            c.send(":%s TOPIC %s :%s" % (client.mask, ch["name"], text))

    def list_channels(self, client, p):
        """LIST, with ELIST's conditions in its first parameter, comma
        between them: `>N` and `<N` people, and masks with `*` and `?`."""
        import fnmatch
        conds = [x for x in (p[0] if p else "").split(",") if x]
        with self.lock:
            self.lists.append((client.nick, ",".join(conds)))
            rows = {fold(n): (n, k, t) for n, k, t in LISTED}
            for key, ch in self.channels.items():
                if key not in rows:
                    rows[key] = (ch["name"], len(ch["members"]) + 1, ch["topic"] or "")
        client.num("321", "Channel", "Users  Name")
        for name, people, topic in rows.values():
            ok = True
            for c in conds:
                if c.startswith(">"):
                    ok = ok and c[1:].isdigit() and people > int(c[1:])
                elif c.startswith("<"):
                    ok = ok and c[1:].isdigit() and people < int(c[1:])
                else:
                    ok = ok and fnmatch.fnmatchcase(fold(name), fold(c))
            if ok:
                client.send(":%s 322 %s %s %d :%s" % (SERVER, client.nick, name, people, topic))
        client.num("323", "End of /LIST")

    def keep(self, channel, t, source, kind, text):
        with self.lock:
            self.history.setdefault(fold(channel), []).append((t, source, kind, text))

    def chathistory(self, client, p):
        """`CHATHISTORY AFTER <target> timestamp=<t> <limit>` (IRCv3's
        draft/chathistory): the lines after `t`, oldest first, in a batch."""
        if len(p) < 4 or p[0].upper() != "AFTER" or not p[2].startswith("timestamp="):
            client.send(":%s FAIL CHATHISTORY INVALID_PARAMS %s :only AFTER with a timestamp here"
                        % (SERVER, p[0] if p else "*"))
            return
        target, after = p[1], p[2][len("timestamp="):]
        try:
            most = min(int(p[3]), HISTORY_MOST)
        except ValueError:
            most = HISTORY_MOST
        with self.lock:
            lines = [h for h in self.history.get(fold(target), []) if h[0] > after][:most]
            self.batches += 1
            ref = "h%d" % self.batches
            self.replayed.append((client.nick, target, len(lines)))
        client.send(":%s BATCH +%s chathistory %s" % (SERVER, ref, target))
        for t, source, kind, text in lines:
            client.send(":%s %s %s :%s" % (source, kind, target, text), {"batch": ref, "time": t})
        client.send(":%s BATCH -%s" % (SERVER, ref))

    def message(self, client, kind, target, text):
        tags = {"time": stamp()}
        line = ":%s %s %s :%s" % (client.mask, kind, target, text)
        with self.lock:
            if target.startswith("#"):
                ch = self.channels.get(fold(target))
                if not ch:
                    client.num("403", target, "No such channel")
                    return
                self.keep(target, tags["time"], client.mask, kind, text)
                to = [c for c in ch["members"] if c is not client]
            elif fold(target) == fold(BOT):
                to = []
            else:
                to = [c for c in self.clients if c.nick and fold(c.nick) == fold(target)]
                if not to:
                    client.num("401", target, "No such nick/channel")
                    return
        for c in to:
            c.send(line, tags)
        if "echo-message" in client.caps:
            client.send(line, tags)

    def quit(self, client, why):
        self.everyone_with(client, ":%s QUIT :%s" % (client.mask, why))
        self.gone(client)

    def gone(self, client):
        with self.lock:
            if client in self.clients:
                self.clients.remove(client)
            for ch in self.channels.values():
                ch["members"].discard(client)


def main():
    args = sys.argv[1:]
    peer, tls_port, plain_port = None, 0, 6667
    if "--tls" in args:
        i = args.index("--tls")
        tls_port, work = int(args[i + 1]), args[i + 2]
        peer = Peer(work)
    else:
        peer = Peer()
    if "--plain" in args:
        plain_port = int(args[args.index("--plain") + 1])
    tls, plain = peer.start(tls_port, plain_port)
    print("ircpeer: plain on %s, TLS on %s; %s's password is %r" % (plain, tls, USER, PASSWORD))
    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        peer.stop()


if __name__ == "__main__":
    main()

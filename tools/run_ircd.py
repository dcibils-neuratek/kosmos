#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos's own chat server, `ircd`, spoken to from this Mac over TLS
(`docs/irc.md`, S1 and S2; the suite `x86-ircd`).

The machine boots its desktop with `opt/kosmos/ircd=6697`, forwarded to a
port here, and clients in Python - TLS by OpenSSL - join it:

  1. **The certificate** is the one whose fingerprint the server printed,
     and TLS 1.1 is refused.
  2. **Two people in a room**: who made it runs it, a line reaches the other
     and not its sender, and echo-message brings it back. A private message.
     A line too long is cut at a whole character, within 512 bytes.
  3. **Names**: a nickname in use, and one that cannot be used, refused.
  4. **Running a room**: the topic, moderated, a key, invitation only, a
     limit and KICK, each refused to whoever does not run it.
  5. **What was missed**: CHATHISTORY after a time, in a batch with each
     line's own time, and refused to whoever is not in the room.
  6. **A flood** is slowed, and the others are still answered.
  7. **A password**: none and a wrong one refused, the right one let in.
  8. **Only the people listed**: SASL with a wrong password and an unknown
     name refused alike, a listed one signed in and running the rooms the
     settings name; nobody else may take a listed name; five wrong passwords
     shut the address out for a while.
  9. **Disconnect**, as the Servers window asks for it, ends them.
 10. **What the log says**: who came and went, never a line or a password.

Its control is `--open`: the settings never ask for a password, so the
checks that somebody is refused have to fail.

**`--chat` is Chat's side** (the suite `x86-ircd-chat`): `chatd` on the same
machine joins the server at 127.0.0.1 with its password, remembers its
certificate, and hears and is heard by a person on this Mac. Told to expect
another certificate, it refuses before a byte is sent; and without *Private
server*'s say-so it refuses a certificate nobody signed.

Usage: run_ircd.py IMAGE [--open | --chat | --window [PICTURES]]
"""

import base64
import hashlib
import os
import re
import socket
import ssl
import subprocess
import sys
import time
import warnings

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402

warnings.simplefilter("ignore", DeprecationWarning)

PASSWORD, ANA = "open sesame", "ana's own words"

# Writes the server's settings: `SET network`, `SET password` or `SET people`.
SETTINGS = r'''
local prefs = use("/Kosmos/Libraries/prefs.lua")
local crypto = use("/Kosmos/Kits/crypto")
local join = tostring(args or ""):match("%S+")

local function kept(password)
  local salt = crypto.random(16)
  return (salt:gsub(".", function(c) return ("%02x"):format(c:byte()) end)),
         crypto.stretch(password, salt)
end

local salt, hash = kept("PASSWORD")
local asalt, ahash = kept("ANA")
local ok = prefs.write("servers", { chat = { port = 6697, network = "Studio", join = join,
  password = { salt = salt, hash = hash },
  people = join == "people" and { { name = "ana", salt = asalt, hash = ahash } } or {},
  channels = join == "people" and { { name = "#office", topic = "The office", operators = { "ana" } } } or {},
} })
print("SET " .. join .. " " .. tostring(ok))
'''.replace("PASSWORD", PASSWORD).replace("ANA", ANA)

CUT = r'''
local ok, r = pcall(fs.send, "/Running/ircd", { type = "disconnect", from = "10.0.2.2" })
print("CUT " .. tostring(ok and r.ended))
'''


CHAT = r'''
local what = tostring(args or ""):match("%S+")
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local function ask(req)
  local ok, r = pcall(fs.send, "/Running/chatd", req)
  return ok and type(r) == "table" and r or { ok = false, why = tostring(r) }
end
local function state()
  for _, n in ipairs(ask{ type = "status" }.networks or {}) do
    if n.name == "Studio" then return tostring(n.state), tostring(n.why) end
  end
  return "none", ""
end
local function wait(test, seconds)
  local till = sys.ticks() + (seconds or 20) * counter_hz
  while sys.ticks() < till do
    if test() then return true end
    sys.sleep(10)
  end
  return false
end

if what == "say" then
  print("CHAT said " .. tostring(ask{ type = "input", network = "Studio", target = "#studio",
                                      text = "hello from Chat" }.ok))
  return
end

if not fs.getattr("/Running/chatd") then fs.send("/Running/wm", { type = "launch", program = "chatd" }) end
wait(function() return fs.getattr("/Running/chatd") end)
ask{ type = "remove", network = "Studio" }

local net = { name = "Studio", host = "127.0.0.1", port = 6697, tls = true, nick = "dan",
              sign_in = "server", channels = { "#studio" }, own_certificate = what ~= "unknown" or nil,
              fingerprint = what == "changed" and ("0"):rep(64) or nil }

-- The password first, so the first connection has it.
print("CHAT add " .. tostring(ask{ type = "add", network = net }.ok))
print("CHAT password " .. tostring(ask{ type = "password", network = "Studio", secret = "PASSWORD",
                                        server = true }.ok))

if what == "join" then
  print("CHAT state " .. tostring(wait(function() return state() == "connected" end)) .. " " .. state())
  local kept = fs.read("/Home/Chat/Studio/network") or {}
  print("CHAT kept " .. tostring(kept.fingerprint))
else
  print("CHAT state " .. tostring(wait(function() local s = state() return s == "reconnecting" or s == "changed" end)) .. " "
        .. table.concat({ state() }, " "))
end
'''.replace("PASSWORD", PASSWORD)


class Person:
    """One client: lines sent and heard, each read as (tags, source, words)."""

    def __init__(self, port, nick=None, caps="", sasl=None, password=None):
        self.port, self.nick, self.buf, self.heard = port, nick, b"", []
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
        self.s = context.wrap_socket(socket.create_connection(("127.0.0.1", port), 20))
        self.s.settimeout(0.2)
        self.cert = hashlib.sha256(self.s.getpeercert(True)).hexdigest()
        self.version = self.s.version()
        if not nick:
            return
        if password is not None:
            self.say("PASS :" + password)
        if caps:
            self.say("CAP LS 302")
            self.offered = self.want(" CAP ").split(" :", 1)[1]
            self.say("CAP REQ :" + caps)
        self.say("NICK " + nick, "USER %s 0 * :%s the person" % (nick, nick))
        if caps:
            self.want(" CAP ", " ACK ")
            if sasl:
                self.said_sasl = self.sign(*sasl)
            self.say("CAP END")
        self.joined = self.want(" 422 ", " 464 ", either=True)

    def sign(self, name, password):
        self.say("AUTHENTICATE PLAIN")
        self.want("AUTHENTICATE +")
        self.say("AUTHENTICATE " + base64.b64encode(("\0%s\0%s" % (name, password)).encode()).decode())
        return self.want(" 903 ", " 904 ", either=True)

    def say(self, *lines):
        self.s.sendall("".join(l + "\r\n" for l in lines).encode())

    def read(self):
        try:
            piece = self.s.recv(65536)
        except (socket.timeout, ssl.SSLWantReadError):
            return True
        except (OSError, ssl.SSLError):
            return False
        self.buf += piece
        while b"\r\n" in self.buf:
            raw, _, self.buf = self.buf.partition(b"\r\n")
            self.heard.append(raw.decode("utf-8", "strict"))
        return bool(piece)

    def want(self, *parts, either=False, seconds=20):
        """The first line not looked at yet with every part (or any one), those
        before it passed over."""
        end = time.monotonic() + seconds
        at = 0
        while True:
            while at < len(self.heard):
                line = self.heard[at]
                at += 1
                if (any if either else all)(p in line for p in parts):
                    del self.heard[:at]
                    return line
            if time.monotonic() > end or not self.read():
                raise AssertionError("%s never heard %r; heard %r" % (self.nick, parts, self.heard[-8:]))

    def silent(self, part, mark="done"):
        """Whether nothing with `part` comes before the answer to a PING."""
        self.say("PING :" + mark)
        before = []
        end = time.monotonic() + 20
        while time.monotonic() < end:
            while self.heard:
                line = self.heard.pop(0)
                if " PONG " in line and line.endswith(mark):
                    return not any(part in l for l in before)
                before.append(line)
            if not self.read():
                break
        raise AssertionError("%s: no PONG" % self.nick)

    def ended(self, seconds=20):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if not self.read():
                return True
        return False

    def close(self):
        self.s.close()


def chat(guest, session, port, printed, check):
    session.put(CHAT.encode(), "/Temporary/ircchat.lua")
    session.run("/Temporary/ircset.lua password")

    bob = Person(port, "bob", password=PASSWORD)
    bob.say("JOIN #studio")
    bob.want(" 366 ")

    def ask(what):
        return session.run("/Temporary/ircchat.lua " + what).decode("utf-8", "replace")

    said = ask("join")
    check("CHAT state true connected" in said, "Chat did not join", said)
    check("CHAT kept " + printed in said, "Chat did not remember the certificate", said, printed)
    check(":dan!" in bob.want(" JOIN #studio"), "Chat is not in its channel")
    ask("say")
    check("hello from Chat" in bob.want("PRIVMSG #studio"), "a line from Chat")
    bob.say("PRIVMSG #studio :hello from the Mac")
    guest.wait_for("ircd: 127.0.0.1  dan joined", "Chat in the server's log")
    for _ in range(40):
        kept = session.run("cat /Home/Chat/Studio/#studio.chat").decode("utf-8", "replace")
        if "hello from the Mac" in kept:
            break
        time.sleep(0.25)
    check("hello from the Mac" in kept, "a line to Chat is not in its history", kept)

    joined = guest.seen.count("dan joined")
    said = ask("changed")
    check("its certificate changed" in said, "another certificate was not refused", said)
    said = ask("unknown")
    check("CHAT state true reconnecting the certificate" in said, "a certificate nobody signed was taken unasked", said)
    check(guest.seen.count("dan joined") == joined and "refused" not in guest.seen,
          "something was sent to a server not known")
    check(PASSWORD not in guest.seen, "the password is in the log")


STEPS = {
    "open": r"""
fs.send("/Running/wm", { type = "launch", program = "servers", args = "chat" })
sys.sleep(300)
local s = A.app("Servers")
say("early", s:press("switch/Running"))
sys.sleep(200)
say("early running", tostring(use("/Kosmos/Libraries/netprogram.lua").running("ircd")))
say("sheet", s:press("button/Password"))
say("typed", s:set("field/Password", "PASSWORD"))""",
    "start": r"""
local s = A.app("Servers")
say("set", s:press("button/Set"))
sys.sleep(400)
say("room sheet", s:press("button/Add Room\u{2026}"))
sys.sleep(100)
say("add", s:press("button/Add"))
sys.sleep(50)""",
    "room": r"""
local s = A.app("Servers")
say("name", s:set("field/Room", "#office"))
say("topic", s:set("field/Topic", "The office"))
say("add", s:press("button/Add"))
sys.sleep(100)
say("run", s:press("switch/Running"))
sys.sleep(700)
say("copy", s:press("button/Copy Invitation"))""",
    "sheet": r"""
fs.send("/Running/wm", { type = "launch", program = "chat", args = "private" })
sys.sleep(900)
local s = A.app("Chat")
say("invite", s:set("field/Invitation", "INVITE"))
sys.sleep(150)
say("nick", s:set("field/Nickname", "dan"))
say("password", s:set("field/Password", "PASSWORD"))""",
    "join": r"""
say("connect", A.app("Chat"):press("button/Connect"))
sys.sleep(1000)""",
    "again": r"""
local s = A.app("Servers")
say("stop", s:press("switch/Running"))
sys.sleep(500)
local net = use("/Kosmos/Libraries/netprogram.lua")
say("stopped", net.running("ircd") == nil or nil)
for _, p in ipairs{ "httpd", "sshd", "vncd" } do
  fs.send("/Running/wm", { type = "launch", program = p })
end
sys.sleep(500)
for _, p in ipairs{ "httpd", "sshd", "vncd" } do
  say("ran " .. p, net.running(p))
  say("stopped " .. p, net.stop(p))
end
use("/Kosmos/Libraries/prefs.lua").write("ircd/identity", {})
say("run", s:press("switch/Running"))
sys.sleep(300)""",
    "trust": r"""
say("trust", A.app("Chat"):press("button/Trust the New One"))
sys.sleep(1000)""",
}


def window(guest, session, check, shots):
    """The Servers window's Chat page and Chat's sheets, pressed by name."""
    def step(name, invite=""):
        code = STEPS[name].replace("PASSWORD", PASSWORD).replace("INVITE", invite)
        session.put(('local A = use("/Kosmos/Libraries/automate.lua")\n'
                     'local function say(what, ok, why) print("STEP " .. what .. " " .. tostring(ok), why or "") end\n'
                     + code + "\n").encode(), "/Temporary/step.lua")
        said = session.run("/Temporary/step.lua").decode("utf-8", "replace")
        ok = not re.search(r"STEP (?!early)[^\n]* nil", said)
        check(ok, "a step of " + name, said)
        if not ok:
            print(said)
        if shots:
            with open(os.path.join(shots, "ircd-%s.ppm" % name), "wb") as f:
                f.write(guest.screendump())
        return said

    said = step("open")
    check("STEP early running nil" in said or "STEP early running false" in said,
          "it started with no password set", said)
    step("start")
    guest.wait_for("the sheet says: ", "a room with no name refused in the sheet")
    step("room")
    first = re.search(r"certificate SHA256:([0-9a-f]{64})", guest.seen)
    line = re.search(r"servers: invitation (\S+)", guest.seen)
    check(first and line, "no invitation was copied")
    check(line and first.group(1) in line.group(1), "the invitation has another certificate", line and line.group(1))
    step("sheet", line.group(1))
    check("chat: on this network: KOSMOS 127.0.0.1:6697" in guest.seen, "this computer's server is not listed in Chat")
    step("join")
    guest.wait_for("ircd: 10.0.2.15  dan joined", "Chat joining by an invitation")

    # The server set up again: another certificate, and a person to say so.
    joined = guest.seen.count("dan joined")
    step("again")
    guest.wait_for("chat: KOSMOS is not the server Chat knows", "the sheet for a changed certificate")
    check(guest.seen.count("dan joined") == joined, "Chat joined a server whose certificate changed")
    step("trust")
    for _ in range(60):
        guest._read_available()
        if guest.seen.count("dan joined") > joined:
            break
        time.sleep(0.25)
    check(guest.seen.count("dan joined") > joined, "Chat did not join once trusted")
    check(PASSWORD not in guest.seen, "the password is in the log")


def main():
    image = sys.argv[1]
    telnet, web, port = scratch.port(), scratch.port(), scratch.port()
    done, fails = [0], []

    def check(good, what, *more):
        done[0] += 1
        if not good:
            fails.append(what + "".join("\n      " + str(m)[-900:] for m in more))

    windowed = "--window" in sys.argv

    if "--chat" in sys.argv or windowed:           # Chat keeps what was said on /Home
        disk = scratch.path("disk.img")
        subprocess.run([os.path.join(HERE, "..", "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                        "create", disk, "32"], check=True, stdout=subprocess.DEVNULL)
        os.environ["KOSMOS_DISK"] = disk

    guest = S.boot(image, telnet, web, more="hostfwd=tcp::%d-:6697" % port,
                   extra=[] if windowed else ["-fw_cfg", "name=opt/kosmos/ircd,string=6697"])

    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        if windowed:
            guest.wait_for("wm: window Deskbar at ", "the desktop")
            shots = sys.argv[sys.argv.index("--window") + 1:]
            window(guest, S.connect(telnet), check, shots[0] if shots else None)
            raise EOFError

        guest.wait_for("ircd: on port 6697", "ircd listening")
        printed = re.search(r"certificate SHA256:([0-9a-f]{64})", guest.seen).group(1)
        session = S.connect(telnet)
        if "--open" in sys.argv:
            SCRIPT = SETTINGS.replace("join = join,", 'join = "network",')
        else:
            SCRIPT = SETTINGS
        session.put(SCRIPT.encode(), "/Temporary/ircset.lua")
        session.put(CUT.encode(), "/Temporary/irccut.lua")

        if "--chat" in sys.argv:
            chat(guest, session, port, printed, check)
            raise EOFError

        session.run("/Temporary/ircset.lua network")

        ALL = "server-time echo-message batch draft/chathistory away-notify multi-prefix extended-join"
        ana, bob = Person(port, "ana", ALL), Person(port, "bob")
        check(ana.cert == printed, "another certificate than the one printed", ana.cert, printed)
        check(ana.version == "TLSv1.2", "not TLS 1.2", ana.version)

        old = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        old.check_hostname, old.verify_mode = False, ssl.CERT_NONE
        old.minimum_version = ssl.TLSVersion.TLSv1
        old.maximum_version = ssl.TLSVersion.TLSv1_1
        old.set_ciphers("ALL:@SECLEVEL=0")
        try:
            old.wrap_socket(socket.create_connection(("127.0.0.1", port), 20))
            check(False, "TLS 1.1 was let in")
        except (ssl.SSLError, OSError):
            check(True, "")

        # ---- A room, and two people in it --------------------------------
        ana.say("JOIN #studio")
        ana.want(" 366 ")
        bob.say("JOIN #studio")
        row = bob.want(" 353 ")
        check("@ana" in row and "@bob" not in row, "who made the room does not run it", row)
        check(" JOIN #studio * :bob the person" in ana.want(" JOIN "), "extended-join")

        ana.say("PRIVMSG #studio :hello bob, it's día one")
        said = bob.want("PRIVMSG #studio")
        check(re.match(r":ana!~ana@[0-9a-f]{10}\.kosmos PRIVMSG #studio :hello bob, it's día one$", said),
              "a line did not arrive as it was said", said)
        echo = ana.want("PRIVMSG #studio")
        check(re.match(r"@time=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z :ana!", echo), "no echo with its time", echo)
        bob.say("PRIVMSG #studio :no echo for me")
        ana.want("no echo for me")
        check(bob.silent("no echo for me"), "a line came back to who did not ask")
        bob.say("PRIVMSG ana :just you")
        check(" PRIVMSG ana :just you" in ana.want("PRIVMSG ana"), "a private message")

        bob.say("PRIVMSG #studio :" + "ñ" * 245)
        got = ana.want("PRIVMSG #studio")
        bare = got.split(" ", 1)[1]
        check(len(bare.encode()) + 2 <= 512 and set(bare.split("#studio ")[1].lstrip(":")) == {"ñ"},
              "a long line was not cut whole", len(bare.encode()), bare)

        # ---- Names -------------------------------------------------------
        eve = Person(port)
        eve.nick = "eve"
        eve.say("NICK ANA")
        check(" 433 " in eve.want(" 433 "), "a name in use")
        eve.say("NICK 9lives")
        check(" 432 " in eve.want(" 432 "), "a name that cannot be used")
        eve.say("JOIN #studio")
        check(" 451 " in eve.want(" 451 "), "a command before joining")
        eve.say("NICK eve", "USER eve 0 * :Eve")
        eve.want(" 422 ")

        # ---- Running a room ----------------------------------------------
        bob.say("TOPIC #studio :mine now")
        check(" 482 " in bob.want(" 482 "), "a topic set by who does not run it")
        ana.say("TOPIC #studio :Songs for spring")
        check("Songs for spring" in bob.want(" TOPIC "), "the topic")
        ana.say("MODE #studio +m")
        bob.want(" MODE #studio +m")
        bob.say("PRIVMSG #studio :quiet")
        check(" 404 " in bob.want(" 404 "), "a moderated room")
        ana.say("MODE #studio +v bob")
        bob.want(" +v bob")
        bob.say("PRIVMSG #studio :a voice")
        check("a voice" in ana.want("a voice"), "a voice in a moderated room")
        ana.say("MODE #studio -m+k secret")
        bob.want(" MODE #studio -m+k secret")
        eve.say("JOIN #studio")
        check(" 475 " in eve.want(" 475 "), "a room's key")
        eve.say("JOIN #studio wrong")
        check(" 475 " in eve.want(" 475 "), "a wrong key")
        ana.say("MODE #studio -k+i secret")
        bob.want(" -k+i")
        eve.say("JOIN #studio secret")
        check(" 473 " in eve.want(" 473 "), "by invitation only")
        eve.say("LIST")
        check("#studio" not in eve.want(" 322 ", " 323 ", either=True), "a closed room listed to a stranger")
        bob.say("INVITE eve #studio")
        check(" 482 " in bob.want(" 482 "), "an invitation from who does not run it")
        ana.say("INVITE eve #studio")
        eve.want(" INVITE eve ")
        eve.say("JOIN #studio")
        eve.want(" 366 ")
        ana.say("KICK #studio eve :out")
        check(" KICK #studio eve out" in eve.want(" KICK "), "KICK")
        eve.say("PRIVMSG #studio :still here?")
        check(" 404 " in eve.want(" 404 "), "a line from somebody put out")
        ana.say("MODE #studio -i+l 2")
        bob.want(" -i+l 2")
        eve.say("JOIN #studio")
        check(" 471 " in eve.want(" 471 "), "a full room")
        ana.say("MODE #studio -l")
        bob.want(" MODE #studio -l")

        # ---- What was missed ---------------------------------------------
        ana.say("PRIVMSG #studio :before")
        stamp = re.match(r"@time=(\S+) ", ana.want("before")).group(1)
        time.sleep(0.05)
        bob.say("QUIT :later")
        ana.want(" QUIT ")
        ana.say("PRIVMSG #studio :missed one", "PRIVMSG #studio :missed two")
        ana.want("missed two")
        bob = Person(port, "bob", ALL)
        bob.say("CHATHISTORY AFTER #studio timestamp=%s 50" % stamp)
        check(" FAIL CHATHISTORY " in bob.want("CHATHISTORY"), "a room's lines given to who is not in it")
        bob.say("JOIN #studio")
        bob.want(" 366 ")
        bob.say("CHATHISTORY AFTER #studio timestamp=%s 50" % stamp)
        ref = bob.want(" BATCH +", "chathistory #studio").split("+")[1].split(" ")[0]
        one, two, end = (bob.want("") for _ in range(3))
        check("batch=%s;time=" % ref in one and one.endswith(":missed one") and two.endswith(":missed two")
              and end.endswith("BATCH -" + ref), "what was missed", one, two, end)

        # ---- A flood -----------------------------------------------------
        began = time.monotonic()
        eve.say(*["PING :%d" % i for i in range(30)])
        bob.say("PING :through")
        bob.want("through")
        quick = time.monotonic() - began
        eve.want(" PONG ", "29")
        slow = time.monotonic() - began
        check(quick < 2 and slow > 3, "a flood was not slowed, or slowed the others", quick, slow)

        # ---- A password --------------------------------------------------
        session.run("/Temporary/ircset.lua password")
        for given, name in ((None, "none"), ("guess", "wrong")):
            p = Person(port, name, password=given)
            check(" 464 " in p.joined and p.ended(), "%s password let in" % name, p.joined)
        p = Person(port, "cara", password=PASSWORD)
        check(" 422 " in p.joined, "the right password refused", p.joined)
        check(bob.silent("nothing"), "somebody inside was put out by a change of settings")
        p.close()

        # ---- Only the people listed --------------------------------------
        session.run("/Temporary/ircset.lua people")
        ana.say("QUIT :to sign in")
        check(ana.ended(), "QUIT did not end the connection")
        p = Person(port, "zoe", password=PASSWORD)
        check(" 464 " in p.joined, "somebody not listed let in by the old password", p.joined)
        p = Person(port, "zoe", ALL + " sasl", ("ana", "wrong"))
        q = Person(port, "zoe", ALL + " sasl", ("nobody", ANA))
        check(" 904 " in p.said_sasl and " 464 " in p.joined, "a wrong password signed in", p.said_sasl)
        check(p.said_sasl.split(" 904 ")[1] == q.said_sasl.split(" 904 ")[1],
              "the answer tells a wrong name from a wrong password", p.said_sasl, q.said_sasl)
        eve.say("NICK ana")
        check(" 433 " in eve.want(" 433 "), "a listed name taken by somebody else")
        ana = Person(port, "ana", ALL + " sasl", ("ana", ANA))
        check(" 903 " in ana.said_sasl and " 422 " in ana.joined, "a listed person refused", ana.said_sasl)
        ana.say("JOIN #office")
        check("The office" in ana.want(" 332 "), "a room the settings name")
        check("@ana" in ana.want(" 353 "), "whoever the settings say does not run it")

        # The same person again: the first connection gives its name back.
        again = Person(port, "ana", ALL + " sasl", ("ana", ANA))
        check(" 422 " in again.joined and ana.ended(), "a second sign-in did not replace the first")

        for _ in range(5):
            Person(port, "zoe", ALL + " sasl", ("ana", "guess")).close()
        p = Person(port, "zoe", ALL + " sasl", ("ana", ANA))
        check(" 904 " in p.said_sasl, "five wrong passwords and the right one still let in", p.said_sasl)

        # ---- The status, and Disconnect ----------------------------------
        status = session.run("cat /Temporary/ircd/status").decode("utf-8", "replace")
        check("bob" in status and "10.0.2.2" in status and printed in status, "the status", status)
        session.run("/Temporary/irccut.lua")
        check(bob.ended() and again.ended() and eve.ended(), "Disconnect")

        log = "\n".join(l for l in guest.seen.splitlines() if "ircd" in l)
        check("ana joined, signed in" in log and "bob left" in log, "the log of who came and went", log)
        check(not any(w in guest.seen for w in ("missed one", "just you", "guess", PASSWORD, ANA)),
              "something said, or a password, is in the log", log)
    except EOFError:
        pass
    except (AssertionError, OSError) as e:
        fails.append("%s: %s" % (type(e).__name__, e))
        fails.append("ircd said:\n      " + "\n      ".join(
            [l for l in guest.seen.splitlines() if "ircd" in l][-12:]))
    finally:
        guest.close()

    if "--open" in sys.argv:
        caught = [f for f in fails if "password let in" in f]
        print("ircd: control --open %s: %s" % ("failed as it must" if caught else "PASSED, and must not",
                                               (caught or [""])[0].splitlines()[:1]))
        return 0 if caught else 1

    if fails:
        print("FAIL: ircd\n  " + "\n  ".join(fails))
        return 1

    if windowed:
        print("PASS: %d checks on the Servers window's Chat page and Chat's sheets - a password first, a room, "
              "an invitation pasted, this computer's server listed, a changed certificate asked about" % done[0])
        return 0

    if "--chat" in sys.argv:
        print("PASS: %d checks on Chat with Kosmos's own chat server - its certificate remembered, lines "
              "both ways, a changed certificate and an unknown one refused before anything is sent" % done[0])
        return 0

    print("PASS: %d checks on Kosmos's chat server - its certificate, rooms and who runs them, what was "
          "missed, a flood slowed, a password, the people listed, Disconnect, and a log without a word said"
          % done[0])
    return 0


if __name__ == "__main__":
    sys.exit(main())

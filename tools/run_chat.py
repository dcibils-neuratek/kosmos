#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Chat's background half, `chatd`, against an IRC server on this Mac
(`docs/irc.md`, C2; the suite `x86-irc`).

A small IRC server runs here (`tools/ircpeer.py`), reached from the guest
at 10.0.2.2 over TLS, its certificate signed by an authority made for the
test (`run_tls.pki`) and handed to the guest as `/Home/ca.der`. The machine
boots to its prompt with the network, a network is written in
`/Home/Chat/Peer/network`, `chatd &` is started as Chat starts it, and a
script at the prompt (`/Home/chatcheck.lua`) asks `/Running/chatd` what a
window would ask:

  1. **Registration over TLS, with CAP 302**: the nickname wanted, `ana`,
     is taken (433), so the next, `dan`, is used; #kosmos joined from the
     network's file, its topic (332) and its people by rank (353).
  2. **A line heard**: ana says "hello dan, welcome" and it arrives as a
     message, marked as a mention and counted.
  3. **Lines sent**: a message, an action, a message long enough to be
     split - every line the server relays within 512 bytes, nothing lost,
     no character cut - and a paste whose second line says `QUIT`, sent as
     two messages and never as a command. With echo-message, what was sent
     comes back as the server took it.
  4. **Told, not looked for**: the script hands `chatd` an endpoint and a
     code; when ana speaks again, it is pulsed.
  5. **SASL PLAIN**: the password handed once, `chatd` signs in again, the
     server sees `dan` with the right password, and the password is never
     printed.
  6. **The connection cut** by the server: lost, reconnected, signed in
     again and #kosmos joined again.
  7. **The server gone** for a while, then back on its port: `chatd` keeps
     trying, waiting longer each time, and comes back.
  8. **PING** from the server answered.
  9. **History**: `/Home/Chat/Peer/#kosmos.chat` keeps ana's line and the
     action, one line each.

Its control is `--wrong`: the password handed is wrong, so the server
refuses it, `chatd` says so and stays connected without an account.

Usage: run_chat.py IMAGE [--wrong]
"""

import os
import random
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import ircpeer                                              # noqa: E402
import run_tls                                              # noqa: E402
import scratch                                              # noqa: E402

LONG = "palabra ñandú " * 90

SETUP = r'''
local files = use("/Kosmos/Libraries/files.lua")
files.make_folder("/Home/Chat/Peer")
local ok, why = fs.write("/Home/Chat/Peer/network", {
  name = "Peer", host = "10.0.2.2", port = PORT, tls = true,
  certificate = "/Home/ca.der", tls_name = "kosmos-test.local",
  nick = "ana", nicks = { "dan" }, user = "dan", realname = "Dan Tester",
  account = "dan", channels = { "#kosmos" } })
print("SETUP " .. tostring(ok) .. " " .. tostring(why) .. " DONE")
'''

# What a window asks, by the word after the script's name.
CHECK = r'''
local what = tostring(args or ""):match("%S+") or ""
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local hz = (sys.info() or {}).tick_hz or 250

local function say(...) print("C " .. table.concat({ ... }, " ")) end
local function ask(req, pass)
  local ok, r = pcall(fs.send, "/Running/chatd", req, pass)
  if ok and type(r) == "table" then return r end
  return { ok = false, why = tostring(r) }
end
local function net() return (ask{ type = "status" }.networks or {})[1] end
local function conv(name)
  for _, c in ipairs((net() or {}).convs or {}) do if c.name == name then return c end end
end
local function until_(seconds, test)
  local deadline = sys.ticks() + seconds * counter_hz
  while sys.ticks() < deadline do
    local v = test()
    if v then return v end
    sys.sleep(math.max(1, hz // 10))
  end
end
local function events(after)
  local all = {}
  after = after or 0
  while true do
    local r = ask{ type = "since", after = after }
    for _, e in ipairs(r.events or {}) do all[#all + 1] = e; after = e.seq end
    if not r.more then return all end
  end
end
local function find(test, seconds)
  return until_(seconds or 20, function()
    for _, e in ipairs(events()) do if test(e) then return e end end
  end)
end

if what == "joined" then
  local n = until_(30, function() local x = net(); return x and x.state == "connected" and x end)
  local c = until_(20, function() local c = conv("#kosmos"); return c and c.joined and c end)
  say("joined", tostring(n and n.nick), tostring(c ~= nil))
  local p = ask{ type = "people", network = "Peer", channel = "#kosmos" }
  local first = (p.people or {})[1] or {}
  say("people", tostring(first[1]) .. tostring(first[2] or ""), tostring(p.total))
  say("topic", tostring(c and c.topic))
elseif what == "heard" then
  local e = find(function(e) return e.who == "ana" and e.text == "hello dan, welcome" end)
  local c = conv("#kosmos") or {}
  say("heard", tostring(e and e.kind), tostring(e and e.mention), tostring(c.mentions))
elseif what == "send" then
  local function input(text)
    local r = ask{ type = "input", network = "Peer", target = "#kosmos", text = text }
    return tostring(r.ok) .. "/" .. tostring(r.lines or r.why)
  end
  say("send", input("hi ana"), input("/me waves"), input(LONG), input("one\r\nQUIT :gone"))
  local echo = find(function(e) return e.mine and e.text == "hi ana" end)
  local action = find(function(e) return e.mine and e.kind == "action" and e.text == "waves" end)
  say("echo", tostring(echo ~= nil), tostring(action ~= nil))
elseif what == "watch" then
  local ep = sys.endpoint()
  local r = ask({ type = "watch", code = 7 }, ep)
  say("watching", tostring(r.ok))
  local got = sys.receive(ep, false, 20 * hz)
  say("pulse", tostring(got and got.pulse), tostring(got and got.code))
  local e = find(function(e) return e.who == "ana" and e.text == "second" end, 10)
  say("second", tostring(e ~= nil))
elseif what == "password" then
  local r = ask{ type = "password", network = "Peer", secret = SECRET }
  say("password", tostring(r.ok))
  local n = until_(30, function()
    local x = net()
    return x and x.state == "connected" and x.signed_in and x
  end)
  say("signed", tostring(n ~= nil))
elseif what == "history" then
  local h = fs.read("/Home/Chat/Peer/#kosmos.chat")
  h = type(h) == "string" and h or ""
  local lines = 0
  for _ in h:gmatch("\n") do lines = lines + 1 end
  say("history", tostring(lines),
      tostring(h:find("\tmessage\tana\thello dan, welcome\n", 1, true) ~= nil),
      tostring(h:find("\taction\tdan\twaves\n", 1, true) ~= nil))
elseif what == "state" then
  local n = net() or {}
  say("state", tostring(n.state), tostring(n.signed_in))
end
print("CHECK" .. " END")
'''


def lua_string(text):
    return '"' + "".join("\\%d" % b if b < 32 or b > 126 or b in (34, 92) else chr(b)
                         for b in text.encode()) + '"'


def boot(image, work, scripts):
    """A disk holding the authority and `scripts`, and the machine on the
    network with it, as `run_mail.py` boots one."""
    disk = os.path.join(work, "disk.img")
    put = [os.path.join(work, "ca.der") + ":/Home/ca.der"]

    for name, text in scripts.items():
        with open(os.path.join(work, name), "w") as f:
            f.write(text)
        put.append(os.path.join(work, name) + ":/Home/" + name)

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32", *put],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_network                                      # noqa: F401 - after the disk
    import run_screenshot as R

    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, saved + ["-netdev", "user,id=net0",
                               "-device", R.device(image, "net") + ",netdev=net0"])

    try:
        guest = R.Guest(image, 180)
    finally:
        setattr(R, board, saved)

    return guest, R


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    wrong = "--wrong" in sys.argv
    secret = "wrong-pass-77" if wrong else ircpeer.PASSWORD

    work = scratch.directory("chat")
    run_tls.pki(work)
    peer = ircpeer.Peer(work, "good.pem", "server.key")
    tls_port, plain_port = peer.start()

    scripts = {"setup.lua": SETUP.replace("PORT", str(tls_port)),
               "chatcheck.lua": CHECK.replace("LONG", lua_string(LONG))
                                     .replace("SECRET", lua_string(secret))}
    guest, R = boot(image, work, scripts)
    checks, fails, said = 0, [], {}

    def check(ok, what, detail=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + ((": " + detail) if detail else ""))

    def run(word, seconds=None):
        """The check script with `word`; what it said, as {name: rest}."""
        mark = len(guest.seen)
        guest.type("/Home/chatcheck.lua " + word)
        guest.wait_for_line("CHECK END", "the check script's " + word, since=mark)
        out = {}
        for line in guest.seen[mark:].replace("\r", "").splitlines():
            if line.startswith("C "):
                name, _, rest = line[2:].partition(" ")
                out[name] = rest
        said[word] = out
        return out

    def dan_lines(since=0):
        return [l for n, l in peer.lines(since) if n == "dan"]

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")

        mark = len(guest.seen)
        guest.type("/Home/setup.lua")
        setup = guest.wait_for_line("SETUP ", "the network written", since=mark)
        check(setup.startswith("true"), "the network was not written", setup)

        # 1. Registration over TLS, CAP 302, a nickname taken.
        mark = len(guest.seen)
        guest.type("chatd &")
        guest.wait_for_line("chatd: Peer: registered as dan", "registered over TLS", since=mark)
        heard = dan_lines()
        caps = next((l for n, l in peer.lines() if l.startswith("CAP LS")), None)
        check(caps == "CAP LS 302", "CAP LS 302 was not asked first", str(caps))
        req = next((l for n, l in peer.lines() if l.startswith("CAP REQ")), "")
        check("echo-message" in req and "server-time" in req and "sasl" not in req,
              "the capabilities asked for (no sasl without a password)", req)
        j = run("joined")
        check(j.get("joined") == "dan true", "#kosmos joined as dan", j.get("joined", ""))
        check(j.get("people") == "ana@ 2", "the people: ana first, an operator, two in all",
              j.get("people", ""))
        check(j.get("topic") == "Kosmos, tested", "the topic from 332", j.get("topic", ""))

        # 2. A line heard, and a mention.
        peer.say("#kosmos", "hello dan, welcome")
        h = run("heard")
        check(h.get("heard") == "message true 1", "ana's line, a mention, counted", h.get("heard", ""))

        # 3. Lines sent.
        mark = len(peer.heard)
        s = run("send")
        parts = (s.get("send") or "").split()
        check(len(parts) == 4 and parts[0] == "true/1" and parts[1] == "true/1"
              and parts[3] == "true/2" and parts[2].startswith("true/")
              and int(parts[2].split("/")[1]) >= 3,
              "a message, an action, a long one in three or more lines, a paste in two",
              s.get("send", ""))
        check(s.get("echo") == "true true", "the echoes of the message and the action",
              s.get("echo", ""))
        peer.wait(lambda: any("QUIT :gone" in l for l in dan_lines(mark)), 15)
        sent = dan_lines(mark)
        priv = [l for l in sent if l.startswith("PRIVMSG #kosmos ")]
        long_lines = [l for l in priv if "palabra" in l]
        relayed = [len((":dan!~dan@kosmos.test " + l + "\r\n").encode()) for l in long_lines]
        check(long_lines and max(relayed) <= 512, "every long line within 512 as relayed", str(relayed))
        joined = " ".join(l.split(" :", 1)[1] for l in long_lines).split()
        check(joined == LONG.split(), "the long message whole, no character cut")
        check("PRIVMSG #kosmos :\x01ACTION waves\x01" in priv, "the action on the wire")
        check(not any(l.startswith("QUIT") for l in sent), "a pasted QUIT became a command")
        check("PRIVMSG #kosmos :QUIT :gone" in priv, "the pasted line sent as a message")

        # 4. Told, not looked for.
        mark = len(guest.seen)
        guest.type("/Home/chatcheck.lua watch")
        guest.wait_for_line("C watching", "the watch", since=mark)
        time.sleep(0.5)
        peer.say("#kosmos", "second")
        guest.wait_for_line("CHECK END", "the pulse", since=mark)
        w = {}
        for line in guest.seen[mark:].replace("\r", "").splitlines():
            if line.startswith("C "):
                name, _, rest = line[2:].partition(" ")
                w[name] = rest
        check(w.get("watching") == "true" and w.get("pulse") == "true 7" and w.get("second") == "true",
              "pulsed with the code given when ana spoke", repr(w))

        # 5. SASL PLAIN.
        heard_at = len(peer.lines())
        mark = len(guest.seen)
        p = run("password")
        check(p.get("password") == "true", "the password not taken", p.get("password", ""))
        if wrong:
            check(p.get("signed") == "false", "a wrong password signed in")
            check(peer.wait(lambda: ("dan", False) in peer.sasl, 10), "the server saw no wrong password")
            check("chatd: Peer: SASL refused" in guest.seen[mark:], "chatd did not say it was refused")
            st = run("state")
            check(st.get("state") == "connected false", "still connected, without an account",
                  st.get("state", ""))
        else:
            check(p.get("signed") == "true", "not signed in by SASL",
                  "the server heard: %r" % [l for _, l in peer.lines(heard_at)][:20])
            check(("dan", True) in peer.sasl, "the server saw no right password", repr(peer.sasl))
            check("chatd: Peer: signed in to account dan" in guest.seen[mark:],
                  "chatd did not say it signed in")
        check(secret not in guest.seen, "the password was printed")

        # 6. The connection cut by the server.
        mark = len(guest.seen)
        peer.drop()
        guest.wait_for_line("chatd: Peer: connection lost", "the cut noticed", since=mark)
        guest.wait_for_line("chatd: Peer: registered as dan", "back after the cut", since=mark)
        check(peer.wait(lambda: peer.member("dan", "#kosmos"), 20), "#kosmos not joined again after the cut")

        # 7. The server gone for a while, then back on its port.
        mark = len(guest.seen)
        peer.stop()
        guest.wait_for_line("chatd: Peer: connection lost", "the server's going noticed", since=mark)
        time.sleep(8)
        tries = len(re.findall(r"chatd: Peer: connecting to", guest.seen[mark:]))
        check(tries >= 1, "chatd stopped trying while the server was gone")
        peer.start(tls_port, plain_port)
        guest.wait_for_line("chatd: Peer: registered as dan", "back after the server returned", since=mark)
        check(peer.wait(lambda: peer.member("dan", "#kosmos"), 20), "#kosmos not joined after the server returned")
        said["tries while gone"] = {"n": str(tries)}

        # 8. PING from the server.
        peer.ping("check")
        check(peer.wait(lambda: "check" in peer.pongs, 10), "PING not answered")

        # 9. History.
        time.sleep(1)
        hi = run("history")
        parts = (hi.get("history") or "").split()
        check(len(parts) == 3 and parts[1] == "true" and parts[2] == "true",
              "the history file keeps ana's line and the action", hi.get("history", ""))
    except Exception as e:                  # noqa: BLE001 - said below
        check(False, "the steps stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0][:300]))
    finally:
        transcript = guest.seen.replace("\r", "")
        guest.close()
        peer.stop()

    if " died: " in transcript or "chatd: a request failed" in transcript:
        at = max(transcript.find(" died: "), transcript.find("chatd: a request failed"))
        check(False, "something failed in the guest", transcript[at - 200:at + 300])

    if fails:
        print("FAIL: %d of %d checks on chatd%s:" % (len(fails), checks, " (--wrong)" if wrong else ""))
        for f in fails:
            print("  " + f)
        for k, v in said.items():
            print("  %s: %r" % (k, v))
        print("--- the guest said ---\n" + transcript[-3000:])
        return 1

    print("PASS: %d checks on chatd against an IRC server on this Mac%s (registered over TLS "
          "with CAP 302, a taken nickname passed over; #kosmos joined with its topic and its "
          "people; a mention heard and counted; a message, an action, a long message split "
          "within 512 with nothing lost, a pasted QUIT sent as words; echoes; a pulse when "
          "a line arrived; SASL PLAIN %s; the connection cut and the server gone, both come "
          "back from; PING answered; the history file kept)"
          % (checks, " (--wrong)" if wrong else "",
             "refused with a wrong password" if wrong else "signed in"))
    return 0


if __name__ == "__main__":
    sys.exit(main())

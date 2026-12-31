#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Chat's background half, `chatd`, against an IRC server on this Mac
(`docs/irc.md`, C2; the suite `x86-irc`).

A small IRC server runs here (`tools/ircpeer.py`), reached from the guest
at 10.0.2.2 over TLS, its certificate signed by an authority made for the
test (`run_tls.pki`) and handed to the guest as `/Home/Library/chatd/ca.der`. The machine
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
  5. **SASL PLAIN**: the password handed once and kept in the keyring
     through Chat's `irc` door, `chatd` signs in again with it, the server
     sees `dan` with the right password, and the password is never printed.
  6. **The connection cut** by the server: lost, reconnected, signed in
     again and #kosmos joined again; two lines ana said while dan was away
     are asked for with `CHATHISTORY AFTER` and played back (C6).
  7. **The server gone** for a while, then back on its port: `chatd` keeps
     trying, waiting longer each time, and comes back.
  8. **PING** from the server answered.
  9. **History**: `/Home/Chat/Peer/#kosmos.chat` keeps ana's line and the
     action, one line each, and each line said while away once, though the
     server was asked again after it came back in step 7.

Its control is `--wrong`: the password handed is wrong, so the server
refuses it, `chatd` says so and stays connected without an account.

**`--window` is the window's half** (`docs/irc.md` C3 and C4), on a boot
with the desktop and Telnet, two IRC servers on this Mac as two networks -
`Peer` over TLS and `Peer2` in plain text - and Chat driven by its
controls' names through `automate.lua`, as `run_remoteterm.py` drives
Remote Terminal:

  W1. **Opened on the history file at once**: `/Home/Chat/Peer/#kosmos.chat`
      holds two lines from before, and Chat says it opened on them before it
      started `chatd`; the conversation shows them.
  W2. **Two networks**: `chatd`, started by the window, registers on both,
      and the sidebar lists both with their channels.
  W3. **A line typed shows dim, then solid**: typed into Message and sent,
      it is in the conversation at once, marked not yet back; the server
      relays it; and it is solid once the echo comes.
  W4. **The sidebar's unread mark, and a banner**: ana names dan in
      Peer2's #lounge, which is not shown - its row says one unread and a
      mention, and a banner says it, opening #lounge's history file.
  W5. **No banner for what is shown**: ana names dan in #kosmos, which the
      window shows, and no banner says it (the control of W4).
  W6. **A private message**: a banner with ana's name.
  W7. **The banner's press**: Chat opened on #lounge's file finds the open
      Chat, which shows #lounge, its unread mark gone; the second Chat ends.
  W8. **A paste of two lines asks first**: Control-V with two lines on the
      clipboard opens the sheet, Send 2 Lines sends two messages.
  W9. **The password in the keyring**: handed through the irc door, kept,
      and forgotten again.
  ...
  W13. **Browse Channels**: the sheet opens on Peer2's channels, asked with
      ELIST's `>9` for "10 or more" and sorted by people; "Anyone" asks
      again for all of them; the filter narrows them in the window without
      asking; and a channel joined from its row.

**`--login` is Chat at boot** (`docs/irc.md` C5; Diego, 6 December 2026:
"our chat app connects automatically when kosmos is booted"), on a /Home
with nothing in /Home/Chat and the boot word `opt/kosmos/chat` pointing
the Kosmos network at a plain IRC server on this Mac:

  L1. **Started with the desktop, without Chat**: the window manager starts
      `chatd login`, which writes the Kosmos network - at the boot word's
      address, `at_login` on, #kosmos and #ideas - and its mark; no Chat
      window opens.
  L2. **Nothing before the network**: `chatd` connects only after the
      machine has its address from DHCP.
  L3. **Both rooms joined**: registered on the server, and a member of
      #kosmos and #ideas.
  L4. **One switch turns it off**: the network written again with
      "Connect when Kosmos starts" off, as Chat's Settings saves it; on the
      next boot of the same disk `chatd` is not started, the server hears
      nobody, and the network is not written a second time.

Usage: run_chat.py IMAGE [--wrong | --window | --login]
"""

import os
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
  certificate = "/Home/Library/chatd/ca.der", tls_name = "kosmos-test.local",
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
  say("password", tostring(r.ok), tostring(r.keyring))
  local n = until_(30, function()
    local x = net()
    return x and x.state == "connected" and x.signed_in and x
  end)
  say("signed", tostring(n ~= nil))
elseif what == "state" then
  local n = net() or {}
  say("state", tostring(n.state), tostring(n.why))
elseif what == "connect" then
  say("connect", tostring(ask{ type = "connect", network = "Peer" }.ok))
elseif what == "history" then
  local h = fs.read("/Home/Chat/Peer/#kosmos.chat")
  h = type(h) == "string" and h or ""
  local lines = 0
  for _ in h:gmatch("\n") do lines = lines + 1 end
  say("history", tostring(lines),
      tostring(h:find("\tmessage\tana\thello dan, welcome\n", 1, true) ~= nil),
      tostring(h:find("\taction\tdan\twaves\n", 1, true) ~= nil))
elseif what == "missed" then
  -- C6: each line said while away kept once, whatever was played back.
  local h = fs.read("/Home/Chat/Peer/#kosmos.chat")
  h = type(h) == "string" and h or ""
  local function count(line)
    local n, at = 0, 1
    while true do
      local s, e = h:find(line, at, true)
      if not s then return n end
      n, at = n + 1, e + 1
    end
  end
  say("missed", tostring(count("\tmessage\tana\twhile you were away\n")),
      tostring(count("\tmessage\tana\tand again\n")),
      tostring(count("\tmessage\tana\thello dan, welcome\n")))
elseif what == "state" then
  local n = net() or {}
  say("state", tostring(n.state), tostring(n.signed_in))
end
print("CHECK" .. " END")
'''


def lua_string(text):
    return '"' + "".join("\\%03d" % b if b < 32 or b > 126 or b in (34, 92) else chr(b)
                         for b in text.encode()) + '"'


def chat_word(R, args, value="off"):
    """`args` with the boot word `opt/kosmos/chat` said as `value`: `off`
    unless a check wants the Kosmos network written, so the suite's own
    networks are the only ones `chatd` has."""
    return R.without_word(args, "chat") + ["-fw_cfg", "name=opt/kosmos/chat,string=" + value]


def boot(image, work, scripts, chat="off"):
    """A disk holding the authority and `scripts`, and the machine on the
    network with it, as `run_mail.py` boots one."""
    disk = os.path.join(work, "disk.img")
    put = [os.path.join(work, "ca.der") + ":/Home/Library/chatd/ca.der"]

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
    # W8 copies from a script, which only the window a person is using may
    # do otherwise (`wm.lua`, *The clipboard.*).
    setattr(R, board, chat_word(R, saved, chat) + ["-netdev", "user,id=net0",
                               "-device", R.device(image, "net") + ",netdev=net0",
                               "-fw_cfg", "name=opt/kosmos/cliptest,string=1"])

    try:
        guest = R.Guest(image, 180)
    finally:
        setattr(R, board, saved)

    return guest, R


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"

    if "--window" in sys.argv:
        return window_main(image)

    if "--login" in sys.argv:
        return login_main(image)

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
        check(p.get("password") == "true true",
              "the password not taken, or not kept in the keyring through the irc door",
              p.get("password", ""))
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

        # 6. The connection cut by the server - and, while dan is away,
        # ana says two lines, which come back by chathistory (C6).
        mark = len(guest.seen)
        peer.drop()
        guest.wait_for_line("chatd: Peer: connection lost", "the cut noticed", since=mark)
        peer.say("#kosmos", "while you were away")
        peer.say("#kosmos", "and again")
        guest.wait_for_line("chatd: Peer: registered as dan", "back after the cut", since=mark)
        check(peer.wait(lambda: peer.member("dan", "#kosmos"), 20), "#kosmos not joined again after the cut")
        back = None
        # From the cut on: the sign-in before it says how many it missed as well,
        # and on a busy Mac that line can arrive after `mark`.
        cut = guest.seen.index("chatd: Peer: connection lost", mark)
        for _ in range(40):
            got = re.search(r"chatd: Peer: missed in #kosmos, played back: (\d+)\r?\n",
                            guest.seen[cut:])
            if got:
                back = got.group(1)
                break
            time.sleep(0.5)
            guest._read_available()
        check(back is not None and back.strip().startswith("2"),
              "the two lines said while away were not played back, two of them: %r" % back,
              guest.seen[mark:][-1500:])
        asked = [l for _, l in peer.lines() if l.startswith("CHATHISTORY AFTER #kosmos timestamp=")]
        check(len(asked) >= 1, "chatd did not ask what it missed", "\n".join(asked))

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

        # 9. History - with what was missed kept once, after two returns.
        time.sleep(1)
        missed = run("missed").get("missed", "").split()
        check(missed == ["1", "1", "1"],
              "a line kept more or less than once after chathistory (away, again, hello): %r"
              % missed)
        hi = run("history")
        parts = (hi.get("history") or "").split()
        check(len(parts) == 3 and parts[1] == "true" and parts[2] == "true",
              "the history file keeps ana's line and the action", hi.get("history", ""))

        # 10. Banned (K-Lined): no more tries until Connect is pressed.
        mark = len(guest.seen)
        peer.ban("K-Lined")
        before, end = peer.connections, time.monotonic() + 15
        while time.monotonic() < end:
            time.sleep(1)
            guest._read_available()
        check("chatd: Peer: banned by the server; waiting for Connect" in guest.seen[mark:],
              "chatd did not say it was banned", guest.seen[mark:][-800:])
        check(peer.connections <= before,
              "chatd connected %d more times after a ban" % (peer.connections - before))
        st = run("state").get("state", "").split(" ", 1)
        check(st[0] == "banned" and "K-Lined" in (st[1] if len(st) > 1 else ""),
              "the network's state after a ban: %r" % st)
        peer.unban()
        mark = len(guest.seen)
        run("connect")
        guest.wait_for_line("chatd: Peer: registered as dan", "back after Connect", since=mark)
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


# ---------------------------------------------------------------------------
# The window's half.
# ---------------------------------------------------------------------------

# Two lines from before, as `chatd` writes them: time, kind, who, words.
BEFORE = ("1764700000\tmessage\tana\tyesterday's line from ana\n"
          "1764700060\tmessage\tdan\tand dan answered\n")

WINDOW_SETUP = r'''
local files = use("/Kosmos/Libraries/files.lua")
files.make_folder("/Home/Chat/Peer")
files.make_folder("/Home/Chat/Peer2")
local a = fs.write("/Home/Chat/Peer/network", {
  name = "Peer", host = "10.0.2.2", port = TLSPORT, tls = true,
  certificate = "/Home/Library/chatd/ca.der", tls_name = "kosmos-test.local",
  nick = "ana", nicks = { "dan" }, user = "dan", realname = "Dan Tester",
  account = "dan", channels = { "#kosmos" } })
local b = fs.write("/Home/Chat/Peer2/network", {
  name = "Peer2", host = "10.0.2.2", port = PLAINPORT, tls = false,
  nick = "dan", user = "dan", realname = "Dan Tester", channels = { "#lounge" } })
local c = fs.write("/Home/Chat/Peer/#kosmos.chat", BEFORE)
print("WSETUP " .. tostring(a) .. " " .. tostring(b) .. " " .. tostring(c and true) .. " DONE")
'''

PRELUDE = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local chat, why = auto.app("Chat")

if not chat then print("CH FAIL the window: " .. tostring(why)) return end

local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local hz = (sys.info() or {}).tick_hz or 250

local function try(what, ok, no)
  print((ok and "CH ok " or "CH FAIL ") .. what .. (ok and "" or (": " .. tostring(no))))
  return ok
end

local function show(what, text)
  for line in (tostring(text or "") .. "\n"):gmatch("(.-)\n") do print("CHL " .. what .. " " .. line) end
end

local function until_(seconds, test)
  local deadline = sys.ticks() + seconds * counter_hz

  repeat
    local v = test()
    if v then return v end
    sys.sleep(math.max(1, hz // 10))
  until sys.ticks() > deadline
end

local function has(label, words)
  return until_(20, function()
    local t = chat:read(label) or ""
    return t:find(words, 1, true) and t
  end)
end
'''


def window_main(image):
    work = scratch.directory("chatwin")
    run_tls.pki(work)
    peer = ircpeer.Peer(work, "good.pem", "server.key")
    tls_port, _ = peer.start()
    peer2 = ircpeer.Peer()
    _, plain_port = peer2.start()

    disk = os.path.join(work, "disk.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "32", os.path.join(work, "ca.der") + ":/Home/Library/chatd/ca.der"],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_servers as S
    import run_screenshot as R

    telnet, web = scratch.port(), scratch.port()
    # No Kosmos network: the two peers are the only networks (`chat_word`).
    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    setattr(R, board, chat_word(R, saved))
    # W8 copies from a script, which only the window a person is using may
    # do otherwise (`wm.lua`, *The clipboard.*).
    try:
        guest = S.boot(image, telnet, web,
                       extra=["-fw_cfg", "name=opt/kosmos/cliptest,string=1"])
    finally:
        setattr(R, board, saved)
    session = None
    checks, fails, said = 0, [], {}

    def check(ok, what, detail=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + ((": " + detail[-1500:]) if detail else ""))

    def step(name, body):
        """`body` after the prelude, on the machine; {what: [lines]}, and the text."""
        session.put((PRELUDE + body).encode(), "/Temporary/chat-step.lua")
        text = session.run("/Temporary/chat-step.lua").decode(errors="replace").replace("\r", "")
        bad = [l for l in text.splitlines() if l.startswith("CH FAIL")]
        check(not bad, "%s: %s" % (name, "; ".join(bad)), text)
        out = {}
        for line in text.splitlines():
            if line.startswith("CHL "):
                what, _, rest = line[4:].partition(" ")
                out.setdefault(what, []).append(rest)
        said[name] = out
        return out, text

    try:
        guest.wait_for("net: an address from DHCP", "a lease")
        guest.wait_for("wm: window", "the desktop")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        setup = WINDOW_SETUP.replace("TLSPORT", str(tls_port)).replace("PLAINPORT", str(plain_port)) \
                            .replace("BEFORE", lua_string(BEFORE))
        session.put(setup.encode(), "/Temporary/chat-setup.lua")
        out = session.run("/Temporary/chat-setup.lua").decode(errors="replace")
        check("WSETUP true true true DONE" in out, "the networks and the history not written", out)

        # W1. Opened on the history file, before chatd.
        mark = len(guest.seen)
        session.put(b'local r = fs.send("/Running/wm", { type = "launch", program = "chat" })\n'
                    b'print("OPEN " .. tostring(r and r.ok))\n', "/Temporary/open.lua")
        session.run("/Temporary/open.lua")
        guest.wait_for("wm: window Chat at", "Chat's window", since=mark)
        guest.wait_for("chat: opened on Peer #kosmos, 2 line(s) from its file", "Chat on its file",
                       since=mark)
        guest.wait_for("chat: chatd started", "chatd started by Chat", since=mark)
        seen = guest.seen[mark:]
        check(seen.find("chat: opened on Peer #kosmos") < seen.find("chat: chatd started"),
              "the history was not drawn before chatd was started", seen[-1500:])
        o, _ = step("W1", 'show("conv", has("Conversation", "line from ana"))\n')
        conv = "\n".join(o.get("conv", []))
        check("ana: yesterday's line from ana" in conv and "dan: and dan answered" in conv,
              "the conversation does not show the file's two lines", conv)

        # W2. Two networks.
        guest.wait_for("chatd: Peer: registered as dan", "Peer registered", since=mark)
        guest.wait_for("chatd: Peer2: registered as dan", "Peer2 registered", since=mark)
        guest.wait_for("chat: chatd tells this window when something happens", "the watch", since=mark)
        check(peer.wait(lambda: peer.member("dan", "#kosmos"), 20), "#kosmos not joined on Peer")
        check(peer2.wait(lambda: peer2.member("dan", "#lounge"), 20), "#lounge not joined on Peer2")
        o, _ = step("W2", 'show("side", has("Conversations", "Peer2/#lounge"))\n')
        side = "\n".join(o.get("side", []))
        check("Peer connected" in side and "Peer2 connected" in side and "Peer/#kosmos" in side
              and "Peer2/#lounge" in side, "the sidebar does not list both networks", side)

        # W3. Dim, then solid.
        heard_at = len(peer.heard)
        o, _ = step("W3", r'''
try("typed", chat:type("Message", "hello from the window"))
try("sent", chat:press("field/Message"))
show("now", chat:read("Conversation"))
show("later", has("Conversation", "  dan: hello from the window"))
''')
        now = "\n".join(o.get("now", []))
        later = "\n".join(o.get("later", []))
        check("~ dan: hello from the window" in now, "the line typed was not shown dim at once", now)
        check(peer.wait(lambda: any(l == "PRIVMSG #kosmos :hello from the window"
                                    for _, l in peer.lines(heard_at)), 15),
              "the server did not hear the line typed")
        check("  dan: hello from the window" in later and "~ dan: hello from the window" not in later,
              "the line typed was not made solid by its echo", later)

        # W4. An unread mark and a banner for what is not shown.
        peer2.say("#lounge", "dan, look at this")
        o, _ = step("W4", r'''
show("side", has("Conversations", "Peer2/#lounge 1 !"))
local notify = use("/Kosmos/Libraries/notify.lua")
local b = until_(15, function()
  for _, e in ipairs(notify.all(0)) do
    if e.body == "dan, look at this" then return e end
  end
end)
show("banner", b and (b.title .. "|" .. b.open) or "none")
''')
        side = "\n".join(o.get("side", []))
        banner = "\n".join(o.get("banner", []))
        check("Peer2/#lounge 1 !" in side, "the sidebar did not mark #lounge unread, a mention", side)
        check(banner == "ana in #lounge|/Home/Chat/Peer2/#lounge.chat",
              "no banner for the mention in #lounge, opening its file", banner)

        # W5. None for what is shown.
        peer.say("#kosmos", "dan: you are looking at this")
        o, _ = step("W5", r'''
show("conv", has("Conversation", "dan: you are looking at this"))
sys.sleep(hz)
local notify = use("/Kosmos/Libraries/notify.lua")
local n = 0
for _, e in ipairs(notify.all(0)) do
  if e.body:find("you are looking at this", 1, true) then n = n + 1 end
end
show("banners", tostring(n))
''')
        check(o.get("banners") == ["0"], "a banner for a mention in the conversation shown",
              repr(o.get("banners")))

        # W6. A private message.
        peer.say("dan", "psst, dan")
        o, _ = step("W6", r'''
local notify = use("/Kosmos/Libraries/notify.lua")
local b = until_(15, function()
  for _, e in ipairs(notify.all(0)) do
    if e.body == "psst, dan" then return e end
  end
end)
show("banner", b and b.title or "none")
''')
        check(o.get("banner") == ["ana"], "no banner with ana's name for a private message",
              repr(o.get("banner")))

        # W7. The banner's press: a second Chat on the file.
        mark = len(guest.seen)
        session.put(b'local files = use("/Kosmos/Libraries/files.lua")\n'
                    b'local r = fs.send("/Running/wm", { type = "launch", program = "chat", '
                    b'args = files.quote("/Home/Chat/Peer2/#lounge.chat") })\n'
                    b'print("OPEN " .. tostring(r and r.ok))\n', "/Temporary/open2.lua")
        session.run("/Temporary/open2.lua")
        guest.wait_for("chat: the open Chat shows /Home/Chat/Peer2/#lounge.chat", "the second Chat",
                       since=mark)
        guest.wait_for("chat: showing Peer2 #lounge", "#lounge shown", since=mark)
        o, _ = step("W7", r'''
show("side", has("Conversations", "Peer2/#lounge 0"))
show("conv", chat:read("Conversation"))
''')
        check(any("Peer2/#lounge 0" == l.strip() for l in o.get("side", [])),
              "#lounge still marked unread once shown", repr(o.get("side")))
        check("ana: dan, look at this" in "\n".join(o.get("conv", [])), "#lounge not shown",
              repr(o.get("conv")))
        check(len(re.findall(r"wm: window Chat at", guest.seen[mark:])) == 0,
              "a second Chat window opened", guest.seen[mark:][-1500:])

        # W8. A paste of two lines.
        heard_at = len(peer2.heard)
        step("W8a", r'''
local wm = use("/Kosmos/Libraries/wmproto.lua")
try("copied", wm.copy("first pasted line\nsecond pasted line"))
''')
        mark = len(guest.seen)
        guest.sendkey("ctrl-v")
        guest.wait_for("chat: a paste of 2 lines, asked about", "the paste's sheet", since=mark)
        step("W8b", 'try("Send 2 Lines", chat:press("Send 2 Lines"))\n')
        check(peer2.wait(lambda: [l for _, l in peer2.lines(heard_at) if l.startswith("PRIVMSG #lounge ")]
                         == ["PRIVMSG #lounge :first pasted line", "PRIVMSG #lounge :second pasted line"],
                         15),
              "the paste was not sent as two messages",
              repr([l for _, l in peer2.lines(heard_at)]))

        # W9. The password, in the keyring and out of it.
        o, _ = step("W9", r'''
local r = fs.send("/Running/chatd", { type = "password", network = "Peer", secret = SECRET })
show("kept", tostring(r and r.ok) .. " " .. tostring(r and r.keyring))
local signed = until_(30, function()
  local s = fs.send("/Running/chatd", { type = "status" })
  for _, n in ipairs(s and s.networks or {}) do
    if n.name == "Peer" and n.signed_in then return true end
  end
end)
show("signed", tostring(signed))
local f = fs.send("/Running/chatd", { type = "forget", network = "Peer" })
show("forgot", tostring(f and f.ok) .. " " .. tostring(f and f.keyring))
'''.replace("SECRET", lua_string(ircpeer.PASSWORD)))
        check(o.get("kept") == ["true true"], "the password not kept in the keyring", repr(o.get("kept")))
        check(o.get("signed") == ["true"], "not signed in with the kept password", repr(o.get("signed")))
        check(o.get("forgot") == ["true true"], "the password not forgotten", repr(o.get("forgot")))
        check(ircpeer.PASSWORD not in guest.seen, "the password was printed")

        # W10. Join Channel..., from the dots (hig.md 4), as drawn.
        o, _ = step("W10", r'''
try("menu", chat:press("menu/more/Join Channel\u{2026}"))
try("channel", chat:type("Channel", "builds"))
try("join", chat:press("button/Join"))
show("side", has("Conversations", "Peer2/#builds"))
''')
        check(peer2.wait(lambda: peer2.member("dan", "#builds"), 15),
              "#builds not joined on Peer2 from the Join Channel sheet")
        check("Peer2/#builds" in "\n".join(o.get("side", [])),
              "#builds not in the sidebar after the Join Channel sheet", repr(o.get("side")))

        # W11. Add Network's picks fill the sheet; Cancel puts it away.
        o, _ = step("W11", r'''
try("menu", chat:press("menu/more/Add Network\u{2026}"))
try("pick", chat:press("pick/OFTC"))
show("name", chat:read("Name"))
show("server", chat:read("Server"))
try("account", chat:press("segment/Account"))
show("password", chat:read("Password") ~= nil and "there" or "none")
try("other", chat:press("pick/Other"))
show("other", chat:read("Password") ~= nil and "there" or "none")
try("private", chat:press("pick/Private server"))
show("private", chat:read("Password") ~= nil and "there" or "none")
try("cancel", chat:press("button/Cancel"))
''')
        check(o.get("name") == ["OFTC"] and o.get("server") == ["irc.oftc.net"],
              "the OFTC pick did not fill the sheet", repr(o))
        check(o.get("password") == ["there"], "no Password row for an account's sign in", repr(o))
        check(o.get("other") == ["none"] and o.get("private") == ["there"],
              "a private server did not ask for its password, or another did", repr(o))

        # W12. Show People off and on, from the dots and from the header's
        # button, which is the same switch.
        o, _ = step("W12", r'''
show("before", chat:read("menu/more/Show People"))
try("off", chat:press("menu/more/Show People"))
show("after", chat:read("menu/more/Show People"))
try("on", chat:press("menu/more/Show People"))
show("conv", chat:read("Conversation") ~= nil and "there" or "none")
try("button", chat:press("button/Show People"))
show("button", chat:read("menu/more/Show People"))
try("back", chat:press("button/Show People"))
show("back", chat:read("menu/more/Show People"))
''')
        check(o.get("before") == ["on"] and o.get("after") == ["off"] and o.get("conv") == ["there"],
              "the dots' Show People did not turn the people off", repr(o))
        check(o.get("button") == ["off"] and o.get("back") == ["on"],
              "the header's Show People button did not turn the people off and on", repr(o))

        # W13. Browse Channels, on Peer2 (the conversation shown is #builds
        # there, from W10): "10 or more" first, asked of the server with
        # ELIST's `>9`.
        lists_at = len(peer2.lists)
        mark = len(guest.seen)
        step("W13a", r'try("menu", chat:press("menu/more/Browse Channels\u{2026}"))' + "\n")
        first = None
        for _ in range(60):
            got = re.findall(r"chat: browsing Peer2, (\d+) of (\d+) shown: (\S*)\n",
                             guest.seen[mark:].replace("\r", ""))
            if got and got[-1][0] != "0":
                first = got[-1]
                break
            time.sleep(0.5)
            guest._read_available()
        check(peer2.wait(lambda: ("dan", ">9") in peer2.lists[lists_at:], 15),
              "the list was not asked with ELIST's >9 for 10 or more", repr(peer2.lists))
        check(first is not None and first[2] == "#linux,#kosmos-dev",
              "not #linux and #kosmos-dev, by people, for 10 or more: %r" % (first,),
              guest.seen[mark:][-1500:])

        # "Anyone" asks again, for all of them.
        mark = len(guest.seen)
        step("W13b", 'try("least", chat:choose("At least", "Anyone"))\n')
        check(peer2.wait(lambda: ("dan", "") in peer2.lists[lists_at:], 15),
              "Anyone did not ask the server for every channel", repr(peer2.lists))
        every = None
        for _ in range(60):
            got = re.findall(r"chat: browsing Peer2, (\d+) of (\d+) shown: (\S*)\n",
                             guest.seen[mark:].replace("\r", ""))
            if got and got[-1][2].startswith("#linux,#kosmos-dev,#linux-help"):
                every = got[-1]
                break
            time.sleep(0.5)
            guest._read_available()
        check(every is not None, "every channel not listed for Anyone",
              guest.seen[mark:][-1500:])

        # The filter narrows in the window, without asking again.
        asked = len(peer2.lists)
        mark = len(guest.seen)
        step("W13c", 'try("filter", chat:type("Filter", "linux"))\n')
        narrowed = None
        for _ in range(40):
            got = re.findall(r"chat: browsing Peer2, (\d+) of (\d+) shown: (\S*)\n",
                             guest.seen[mark:].replace("\r", ""))
            if got:
                narrowed = got[-1]
                if narrowed[2] == "#linux,#linux-help":
                    break
            time.sleep(0.5)
            guest._read_available()
        check(narrowed is not None and narrowed[2] == "#linux,#linux-help",
              "the filter did not narrow the list to #linux and #linux-help: %r" % (narrowed,))
        check(len(peer2.lists) == asked, "the filter asked the server again", repr(peer2.lists))

        # A row chosen, and still chosen when the list is asked for again.
        mark = len(guest.seen)
        step("W13d", r'''
try("row", chat:choose("Channels", "#linux-help"))
try("again", chat:press("button/Ask Again"))
''')
        for _ in range(60):
            seen = guest.seen[mark:]
            if "channels listed: " in seen and "chat: browsing" in seen.split("channels listed: ")[-1]:
                break
            time.sleep(0.25)
            guest._read_available()
        else:
            check(False, "Ask Again did not read the list again", guest.seen[mark:][-1500:])

        step("W13e", r'''
try("join", chat:press("button/Join"))
show("side", has("Conversations", "Peer2/#linux-help"))
''')
        check(peer2.wait(lambda: peer2.member("dan", "#linux-help"), 15),
              "#linux-help not joined from Browse Channels")

        # Pictures to put beside docs/irc.html: the conversation as people
        # talk in it, and the Add Network sheet.
        if os.environ.get("KOSMOS_CHAT_SHOT"):
            def picture(name):
                time.sleep(2)
                shot = os.environ["KOSMOS_CHAT_SHOT"]
                R.write_png(shot.replace(".png", name + ".png"), guest.screendump())

            step("shot", 'try("row", chat:choose("Conversations", "Peer/#kosmos"))')
            peer.say("#kosmos", "booted the new stick on my desktop, Wi-Fi and all")
            peer.say("#kosmos", "which card? https://pictures.example/k8f2", "bob")
            peer.say("#kosmos", "\x01ACTION waves from QEMU on a Mac\x01")
            peer.say("#kosmos", "dan, did the Mail rework land in the last build?")
            picture("")
            step("shot2", r'try("add", chat:press("menu/more/Add Network\u{2026}")) try("pick", chat:press("pick/Private server"))')
            picture("-add")
    except Exception as e:                  # noqa: BLE001 - said below
        check(False, "the steps stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0][:300]))
    finally:
        transcript = guest.seen.replace("\r", "")
        if session:
            session.close()
        guest.close()
        peer.stop()
        peer2.stop()

    for bad in (" died: ", "chatd: a request failed", "ui: an answer was not taken",
                "wm: Chat shown before it had drawn", "wm: Chat is not collecting its events"):
        if bad in transcript:
            at = transcript.find(bad)
            check(False, "the guest said " + bad.strip(), transcript[max(0, at - 300):at + 300])

    if fails:
        print("FAIL: %d of %d checks on Chat's window:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        for k, v in said.items():
            print("  %s: %r" % (k, v))
        print("--- the guest said ---\n" + transcript[-3000:])
        return 1

    print("PASS: %d checks on Chat's window against two IRC servers on this Mac (opened on its "
          "history file before chatd started; two networks in the sidebar; a line typed dim, then "
          "solid with its echo; an unread mention marked and bannered, none for the conversation "
          "shown, a banner for a private message; the banner's file shown by the open Chat; a "
          "paste of two lines asked about and sent as two; the password kept in the keyring and "
          "forgotten; a channel joined from the Join Channel sheet; Add Network's OFTC pick "
          "filling it, Account's sign in asking a password; View's Show People off and on; "
          "Browse Channels asking with ELIST, all for Anyone, narrowed by a filter without "
          "asking, and a channel joined from it)" % checks)
    return 0


# ---------------------------------------------------------------------------
# Chat at boot.
# ---------------------------------------------------------------------------

LOGIN_CHECK = r'''
local net = fs.read("/Home/Chat/Kosmos/network")
net = type(net) == "table" and net or {}
print("LOGIN net " .. tostring(net.host) .. ":" .. tostring(net.port) .. " tls=" .. tostring(net.tls)
      .. " at_login=" .. tostring(net.at_login) .. " channels=" .. table.concat(net.channels or {}, ","))
print("LOGIN nick " .. tostring(net.nick))
print("LOGIN mark " .. tostring(fs.getattr("/Home/Chat/.kosmos-network") ~= nil))
print("LOGIN chatd " .. tostring(fs.getattr("/Running/chatd") ~= nil))
print("LOGIN chat " .. tostring(fs.getattr("/Running/Chat") ~= nil))
print("LOGIN" .. " END")
'''

# The switch turned off as Chat's Settings saves it: the network handed to
# `chatd` again with `at_login` false.
LOGIN_OFF = r'''
local net = fs.read("/Home/Chat/Kosmos/network")
net.at_login = false
local r = fs.send("/Running/chatd", { type = "add", network = net })
print("OFF " .. tostring(r and r.ok) .. " " .. tostring(r and r.why))
local again = fs.read("/Home/Chat/Kosmos/network")
print("OFF written " .. tostring(type(again) == "table" and again.at_login))
print("OFF" .. " END")
'''


def login_main(image):
    work = scratch.directory("chatlogin")
    peer = ircpeer.Peer()
    _, plain_port = peer.start()
    word = "10.0.2.2:%d/plain" % plain_port
    checks, fails, said = 0, [], {}
    transcript = ""

    def check(ok, what, detail=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + ((": " + detail[-1500:]) if detail else ""))

    # A /Home with nothing in /Home/Chat, kept for the second boot.
    disk = os.path.join(work, "disk.img")
    note = os.path.join(work, "note.txt")
    with open(note, "w") as f:
        f.write("a /Home with no Chat in it\n")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "32", note + ":/Home/note.txt"],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_servers as S
    import run_screenshot as R

    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"

    def start():
        """The desktop at boot, as a person's machine starts it, with Telnet
        for the checks and the boot word pointing the Kosmos network here."""
        telnet, web = scratch.port(), scratch.port()
        saved = getattr(R, board)
        setattr(R, board, chat_word(R, saved, word))
        try:
            guest = S.boot(image, telnet, web)
        finally:
            setattr(R, board, saved)
        return guest, telnet

    def run(session, name, body, head):
        session.put(body.encode(), "/Temporary/" + name)
        text = session.run("/Temporary/" + name).decode(errors="replace").replace("\r", "")
        out = {}
        for line in text.splitlines():
            if line.startswith(head):
                key, _, rest = line[len(head):].partition(" ")
                out[key] = rest
        said[name] = out
        return out

    guest, session = None, None
    try:
        guest, telnet = start()
        guest.wait_for("chatd: the Kosmos network added", "the Kosmos network written")
        guest.wait_for("chatd: Kosmos: registered as ", "registered on the Kosmos network")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        seen = guest.seen.replace("\r", "")

        # L1. Started with the desktop, written once, and no window.
        check(("chatd: the Kosmos network at 10.0.2.2:%d, without TLS, as the boot word says"
               % plain_port) in seen, "the boot word's address not taken", seen[-1500:])
        check("wm: window Chat" not in seen, "a Chat window opened at boot")

        # L2. Nothing before the address.
        lease = seen.find("net: an address from DHCP")
        first = seen.find("chatd: Kosmos: connecting to")
        check(lease >= 0 and first > lease, "chatd connected before the machine had an address",
              "lease at %d, first try at %d" % (lease, first))

        # L3. Both rooms.
        nick = next((l.split(" ", 1)[1] for n, l in peer.lines() if l.startswith("NICK ")), "")
        check(nick.startswith("kosmos"), "the nickname is not kosmos and four digits", nick)
        check(peer.wait(lambda: peer.member(nick, "#kosmos"), 20), "#kosmos not joined at boot")
        check(peer.wait(lambda: peer.member(nick, "#ideas"), 20), "#ideas not joined at boot")

        o = run(session, "logincheck.lua", LOGIN_CHECK, "LOGIN ")
        check(o.get("net") == "10.0.2.2:%d tls=false at_login=true channels=#kosmos,#ideas" % plain_port,
              "the network written is not the boot word's, at login, with both rooms", repr(o))
        check(o.get("mark") == "true", "the mark beside the networks not written", repr(o))
        check(o.get("chatd") == "true" and o.get("chat") == "false",
              "chatd not running, or Chat open, after boot", repr(o))

        # L4. The switch, and the boot after it.
        off = run(session, "loginoff.lua", LOGIN_OFF, "OFF ")
        check(off.get("written") == "false", "Connect when Kosmos starts not turned off", repr(off))
        time.sleep(2)
        session.close()
        session = None
        guest.close()
        transcript += guest.seen.replace("\r", "")
        guest = None

        connections = peer.connections
        guest, telnet = start()
        guest.wait_for("wm: window", "the desktop, again")
        guest.wait_for("telnetd: on port ", "telnetd listening, again")
        time.sleep(8)
        guest._read_available()
        again = guest.seen.replace("\r", "")
        check("chatd: the Kosmos network added" not in again, "the Kosmos network written twice",
              again[-1500:])
        session = S.connect(telnet)
        o2 = run(session, "logincheck.lua", LOGIN_CHECK, "LOGIN ")
        check(o2.get("chatd") == "false", "chatd started though the switch is off", repr(o2))
        check(o2.get("net", "").endswith("at_login=false channels=#kosmos,#ideas"),
              "the switch not kept across the boot", repr(o2))
        check(peer.connections == connections, "the server heard from a machine whose switch is off")
    except Exception as e:                  # noqa: BLE001 - said below
        check(False, "the steps stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0][:300]))
    finally:
        if session:
            session.close()
        if guest:
            transcript += guest.seen.replace("\r", "")
            guest.close()
        peer.stop()

    if " died: " in transcript or "chatd: a request failed" in transcript:
        at = max(transcript.find(" died: "), transcript.find("chatd: a request failed"))
        check(False, "something failed in the guest", transcript[at - 200:at + 300])

    if fails:
        print("FAIL: %d of %d checks on Chat at boot:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        for k, v in said.items():
            print("  %s: %r" % (k, v))
        print("--- the guest said ---\n" + transcript[-3000:])
        return 1

    print("PASS: %d checks on Chat at boot against an IRC server on this Mac (chatd started with "
          "the desktop and no window; the Kosmos network written once at the boot word's address; "
          "nothing sent before the machine's address; #kosmos and #ideas joined; Connect when "
          "Kosmos starts turned off, and the next boot starting nothing)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

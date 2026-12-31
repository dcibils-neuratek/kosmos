#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Mail's conversations: `imap.lua` and `smtp.lua` against `mailpeer.py`.

`docs/mail.md` M2. A mail server runs on this Mac (`tools/mailpeer.py`),
reached from the guest at 10.0.2.2 over TLS, its certificate signed by an
authority made for the test (`run_tls.pki`) and handed to the guest as
`/Home/Library/maild/ca.der`. Every message and address in it is made up. A script on
the guest's disk speaks to it and says what it found, and this holds both
what it said and what the server now holds:

  - signed in, and what the server can do; a wrong password refused with
    the server's own words;
  - the mailboxes by their use, `Café`'s name out of modified UTF-7, and
    the Inbox's count;
  - what is new, then a message fetched into a file and read by the Mail
    Kit - its Windows-1252 subject - and one of 420 KB, whose literal comes
    in many reads, byte for byte;
  - a flag and a move reaching the server, and what changed since, by
    CONDSTORE; an append to Sent;
  - IDLE told of a message delivered while it waited;
  - a message sent through SMTP with STARTTLS, to two people, a line that
    begins with a dot kept, and a recipient the server refuses said so.

Usage: run_mail.py IMAGE
"""

import base64
import os
import re
import subprocess
import time
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import mailpeer                                             # noqa: E402
import run_tls                                              # noqa: E402
from stretched import stretched, unpainted                             # noqa: E402
import scratch                                              # noqa: E402

CHECK = r'''
local imap = use("/Kosmos/Libraries/imap.lua")
local smtp = use("/Kosmos/Libraries/smtp.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local mail = use("/Kosmos/Kits/mail")

local der = fs.read("/Home/Library/maild/ca.der")
local where = { host = "10.0.2.2", port = IMAP, name = "kosmos-test.local",
                anchors = { der }, user = "USER", password = "PASSWORD" }

local function say(...) print("M " .. table.concat({ ... }, " ")) end

local function run()
  local s, why = imap.open(where)
  if not s then return say("open", "failed", why) end

  local caps, cwhy = s:wait(s.ready)
  say("ready", tostring(caps ~= nil), caps and tostring(caps.MOVE and caps.CONDSTORE) or tostring(cwhy))

  local wrong = {}
  for k, v in pairs(where) do wrong[k] = v end
  wrong.password = "not-it"
  local w = imap.open(wrong)
  local _, wwhy = w:wait(w.ready)
  say("refused", tostring(wwhy))

  local boxes = s:wait(s:mailboxes()) or {}
  local named = {}
  for _, b in ipairs(boxes) do named[#named + 1] = b.title .. "=" .. tostring(b.use) end
  table.sort(named)
  say("boxes", table.concat(named, ","))

  local st = s:wait(s:status("INBOX")) or {}
  say("status", tostring(st.messages), tostring(st.unseen))

  local box = s:wait(s:select("INBOX")) or {}
  say("select", tostring(box.exists), tostring(box.uidvalidity), tostring(box.highestmodseq ~= nil))

  -- A first look at a large mailbox asks for its newest alone, by place.
  local two = s:wait(s:changes(nil, { newest = 2 })) or { new = {} }
  local newest = {}
  for _, m in ipairs(two.new) do newest[#newest + 1] = m.uid end
  table.sort(newest)
  say("newest", table.concat(newest, ","))

  local seen = s:wait(s:changes(nil)) or { new = {} }
  local uids = {}
  for _, m in ipairs(seen.new) do uids[#uids + 1] = m.uid end
  say("new", table.concat(uids, ","), tostring(seen.uid_high))

  local got, fwhy = s:wait(s:fetch(1, "/Home/m1.eml"))
  local r, size = regions.read_whole("/Home/m1.eml")
  local m = r and mail.parse(r.at, size)
  say("fetch1", tostring(got and got.bytes), tostring(m and m:header("subject")) or tostring(fwhy))
  regions.free(r)

  local big, bwhy = s:wait(s:fetch(3, "/Home/m3.eml"), 60)
  local r3, size3 = regions.read_whole("/Home/m3.eml")
  local m3 = r3 and mail.parse(r3.at, size3)
  local part
  for _, p in ipairs(m3 and m3:parts() or {}) do
    if p.name == "photos.bin" then part = p end
  end
  if part then
    local out = regions.make(part.bound)
    local n = m3:part_into(part.id, out.at, out.size)
    local head = sys.region_read(out.cap, 0, 4)
    local tail = sys.region_read(out.cap, n - 4, 4)
    say("fetch3", tostring(big and big.bytes), tostring(size3), tostring(n),
        (head:gsub(".", function(c) return ("%02x"):format(c:byte()) end)),
        (tail:gsub(".", function(c) return ("%02x"):format(c:byte()) end)))
    regions.free(out)
  else
    say("fetch3", "no attachment", tostring(bwhy))
  end
  regions.free(r3)

  local fl = s:flag({ 1 }, "seen", true)
  s:wait(fl)
  say("flag", tostring(fl.ok), tostring(fl.why))

  local since = { uidvalidity = seen.uidvalidity, uid_high = seen.uid_high, modseq = seen.modseq }
  local ch = s:wait(s:changes(since)) or { changed = {}, present = {} }
  local changed = {}
  for _, c in ipairs(ch.changed) do
    changed[#changed + 1] = c.uid .. (c.flags.seen and ":seen" or "")
  end
  say("changed", table.concat(changed, ","), tostring(#ch.new))

  local mv = s:move({ 2 }, "Archive")
  s:wait(mv)
  say("move", tostring(mv.ok), tostring(mv.why))

  local after = s:wait(s:changes(ch)) or { present = {} }
  say("present", table.concat(after.present, ","))

  fs.write("/Home/sent.eml", "From: lena@example.com\r\nTo: bob@example.net\r\n"
           .. "Subject: Kept in Sent\r\n\r\nA copy.\r\n")
  local ap = s:append("Sent", "/Home/sent.eml", { "seen" })
  local apr = s:wait(ap)
  say("append", tostring(ap.ok), tostring(apr and apr.uid), tostring(ap.why))

  local idle = s:idle()
  local hz = (sys.info() or {}).tick_hz or 250
  local until_ = sys.ticks() + 10 * (fs.read("/Devices/cpu") or {}).counter_hz
  while not s.news and sys.ticks() < until_ and not s.broken do
    s:step()
    s.stream.conn:wait(math.max(1, hz // 20))
  end
  local news = s.news
  s:done()
  s:wait(idle)
  say("idle", tostring(news), tostring(idle.ok), tostring(s.mailbox.exists))

  s:wait(s:logout())

  local job, jwhy = smtp.send{ host = "10.0.2.2", port = SMTP, name = "kosmos-test.local",
                               anchors = { der }, user = "USER", password = "PASSWORD",
                               from = "USER", to = { "bob@example.net", "carol@example.org" },
                               message = "From: USER\r\nTo: bob@example.net\r\n"
                                         .. "Subject: Sent from Kosmos\r\n\r\nFirst line.\r\n"
                                         .. ".a line that begins with a dot\r\nLast.\r\n" }
  local sent, swhy = job and job:wait(30)
  say("smtp", tostring(sent), tostring(swhy or jwhy))

  local bad = smtp.send{ host = "10.0.2.2", port = SMTP, name = "kosmos-test.local",
                         anchors = { der }, user = "USER", password = "PASSWORD",
                         from = "USER", to = { "nobody@refused.example.com" },
                         message = "Subject: x\r\n\r\ny\r\n" }
  local _, badwhy = bad:wait(30)
  say("smtp-refused", tostring(badwhy))
end

local ok, err = pcall(run)
if not ok then say("error", tostring(err)) end
print("MAILCHECK" .. " END")
'''


def setup():
    """The authority, the server, and their ports."""
    work = scratch.directory("mail")
    run_tls.pki(work)
    peer = mailpeer.Peer(work, "good.pem", "server.key")
    imap_port, smtp_port = peer.start()
    return work, peer, imap_port, smtp_port


def fill(text, imap_port, smtp_port):
    return (text.replace("IMAP", str(imap_port)).replace("SMTP", str(smtp_port))
            .replace("USER", mailpeer.USER).replace("PASSWORD", mailpeer.PASSWORD))


def undo_off(work):
    """Mail's settings with Undo Send off (`docs/mailrework.md` D4), as a
    file for `kfs.lua create` to put on the disk: every send in these runs
    is said at once, and the one check that holds a message turns it on."""
    path = os.path.join(work, "mail-settings")
    with open(path, "w") as f:
        f.write("-- kosmos: table\n{ undo = 0 }\n")
    return path + ":/Home/Preferences/mail"


def boot(image, work, scripts, megabytes=32):
    """A disk holding the authority and `scripts`, and the machine on the
    network with it."""
    disk = os.path.join(work, "disk.img")
    put = [os.path.join(work, "ca.der") + ":/Home/Library/maild/ca.der", undo_off(work)]

    for name, text in scripts.items():
        with open(os.path.join(work, name), "w") as f:
            f.write(text)
        put.append(os.path.join(work, name) + ":/Home/" + name)

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, str(megabytes), *put],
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


def said_lines(said, mark="M "):
    lines = {}

    for line in said.splitlines():
        if line.startswith(mark):
            name, _, rest = line[len(mark):].partition(" ")
            lines[name] = rest

    return lines


def part1(image):
    work, peer, imap_port, smtp_port = setup()
    guest, R = boot(image, work, {"mailcheck.lua": fill(CHECK, imap_port, smtp_port)})
    said, error = "", None

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")
        mark = len(guest.seen)
        guest.type("/Home/mailcheck.lua")
        guest.wait_for_line("MAILCHECK END", "the mail check", since=mark)
        said = guest.seen[mark:].replace("\r", "")
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
        said = guest.seen.replace("\r", "")
    finally:
        guest.close()
        peer.stop()

    lines = said_lines(said)
    fails = []

    def expect(name, want, what):
        got = lines.get(name)

        if got != want:
            fails.append("%s: said %r, not %r" % (what, got, want))

    if error:
        fails.append("the machine stopped: " + error)

    if "error" in lines:
        fails.append("the check raised: " + lines["error"])

    expect("ready", "true true", "signed in, MOVE and CONDSTORE")

    if "AUTHENTICATIONFAILED" not in lines.get("refused", ""):
        fails.append("a wrong password was not refused in the server's words: %r"
                     % lines.get("refused"))

    expect("boxes", "Archive=archive,Café=nil,Drafts=drafts,INBOX=inbox,Projects/Kosmos=nil,Projects=nil,Sent=sent,Trash=trash,[Gmail]=nil",
           "the mailboxes by their use")
    expect("status", "3 3", "the Inbox's messages and unseen")
    expect("select", "3 1000 true", "INBOX selected, with its UIDVALIDITY and a MODSEQ")
    expect("new", "1,2,3 3", "what is new in a mailbox seen for the first time")
    expect("newest", "2,3", "a first look asking for the newest two, by place")

    m1 = len(mailpeer.SEED[0])
    expect("fetch1", "%d Café on Saturday" % m1,
           "a message fetched and its Windows-1252 subject read by the Mail Kit")

    m3 = len(mailpeer.SEED[2])
    big = mailpeer.BIG
    expect("fetch3", "%d %d %d %s %s" % (m3, m3, len(big), big[:4].hex(), big[-4:].hex()),
           "420 KB fetched whole and its attachment undone")

    expect("flag", "true nil", "a flag stored")
    expect("changed", "1:seen 0", "what changed since, by CONDSTORE: the message flagged")
    expect("move", "true nil", "a message moved")
    expect("present", "1,3", "what is still in the Inbox after the move")
    expect("idle", "true true 3", "IDLE told of a message delivered while it waited")

    if not (lines.get("append", "").startswith("true ") and lines["append"].endswith(" nil")):
        fails.append("an append to Sent: said %r" % lines.get("append"))

    expect("smtp", "true nil", "a message sent through SMTP with STARTTLS")

    if "the server refused" not in lines.get("smtp-refused", "") or "550" not in lines.get("smtp-refused", ""):
        fails.append("a refused recipient was not said: %r" % lines.get("smtp-refused"))

    # And what the server now holds.
    with peer.lock:
        inbox = peer.boxes["INBOX"].messages
        first = next((m for m in inbox if m["uid"] == 1), None)

        if not first or "\\Seen" not in first["flags"]:
            fails.append("the flag did not reach the server")

        if peer.find("Archive", "This week's route") is None or any(m["uid"] == 2 for m in inbox):
            fails.append("the move did not reach the server")

        if peer.find("Sent", "Kept in Sent") is None:
            fails.append("the append did not reach the server")

        sent = [s for s in peer.sent if "Sent from Kosmos" in s["data"]]

        if not sent or sent[0]["to"] != ["bob@example.net", "carol@example.org"] \
           or "\r\n.a line that begins with a dot\r\n" not in sent[0]["data"]:
            fails.append("the message sent did not arrive as written: %r" % (sent[:1],))

        if any("refused.example.com" in r for s in peer.sent for r in s["to"]):
            fails.append("a refused recipient's message was delivered")

    if " died: " in said:
        fails.append("something died: " + said[said.find(" died: ") - 80:][:300])

    checks = 21

    if fails:
        print("FAIL: %d of %d checks on mail's conversations:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        return 1

    print("PASS: %d checks on mail's conversations with a server on this Mac "
          "(signed in over TLS and a wrong password refused; mailboxes by their use, "
          "Café's name; what is new, and only the newest when asked; a message fetched and read by the Mail Kit, and "
          "420 KB byte for byte; a flag, a move and an append reaching the server; "
          "what changed by CONDSTORE; IDLE told of new mail; a message sent with "
          "STARTTLS to two people, a dot kept, and a refused recipient said)." % checks)
    return 0



# `maild`'s part: an account, kept, and what happens to it.
SETUP = r"""
local files = use("/Kosmos/Libraries/files.lua")
files.make_folder("/Home/Mail/USER")
local ok, why = fs.write("/Home/Mail/USER/account", {
  address = "USER", name = "Lena Moreau",
  imap = { host = "10.0.2.2", port = IMAP },
  smtp = { host = "10.0.2.2", port = SMTP },
  certificate = "/Home/Library/maild/ca.der", tls_name = "kosmos-test.local" })
print("SETUP " .. tostring(ok) .. " " .. tostring(why) .. " DONE")
"""

# Two automations on mail arriving (`docs/pulses.md` P3): one for Bob, whose
# message the server delivers during IDLE, and one for somebody else.
AUTOS = r"""
local A = use("/Kosmos/Libraries/automations.lua")
local bob = A.write{ name = "Bob wrote", when = { kind = "mail", from = "Bob" },
  steps = { { verb = "notify", title = "Mail from {sender}: {subject}" } } }
local zed = A.write{ name = "Zed wrote", when = { kind = "mail", from = "Zed" },
  steps = { { verb = "notify", title = "Zed wrote" } } }
local digest = A.write{ name = "Digest arrived", when = { kind = "mail", from = "Digest" },
  steps = { { verb = "notify", title = "The digest: {subject}" } } }
print("AUTOS " .. tostring(bob and zed and digest and true) .. " DONE")
"""

LOOK = r"""
local dir = "/Home/Mail/USER/INBOX"
local names = {}
for _, n in ipairs(fs.list(dir) or {}) do
  if n:match("%.eml$") then names[#names + 1] = n end
end
table.sort(names)
for _, n in ipairs(names) do
  local a = fs.getattr(dir .. "/" .. n) or {}
  print(("L %s|%s|%s|%s|%s|%s|%s|%s|%s"):format(n, tostring(a.from), tostring(a.subject),
        tostring(a.seen), tostring(a.attachments), tostring(a.date), tostring(a.preview),
        tostring(a.facts), tostring(a.words and #a.words)))
end
local boxes = fs.read("/Home/Mail/USER/mailboxes") or {}
local uses = {}
for _, b in ipairs(boxes) do uses[#uses + 1] = b.title .. "=" .. tostring(b.use) end
table.sort(uses)
print("B " .. table.concat(uses, ","))
local st = fs.send("/Running/maild", { type = "status" }) or {}
local a = (st.accounts or {})[1] or {}
print(("S %s %s %s %s"):format(tostring(st.ok), tostring(a.state), tostring(a.messages),
      tostring(a.unseen)))
print("LOOK" .. " END")
"""

SYNC = 'local r = fs.send("/Running/maild", { type = "sync" })\nprint("SYNC " .. tostring(r and r.ok))\n'

# A newsletter's shape: a crowd it went to and three thousand characters of
# text, accented - facts and words more than one request to the disk takes
# (`maild`'s `keep_facts`; on the M700, 9 October, every such write failed).
LONG = ("From: Weekly Digest <digest@example.org>\r\n"
        "To: " + ", ".join("Reader %d <reader%d@example.org>" % (i, i) for i in range(60)) + "\r\n"
        "Subject: A long letter\r\n"
        "Date: Fri, 9 Oct 2026 07:00:00 +0000\r\n"
        "Content-Type: text/plain; charset=utf-8\r\n"
        "\r\n" + "Café society, résumé and naïve façades. " * 80 + "\r\n").encode()

# A message's facts as an older reading worked them out.
STALE = ('fs.setattr("/Home/Mail/USER/INBOX/1.eml", { facts = 1, preview = "stale" })\n'
         'local r = fs.send("/Running/maild", { type = "sync" })\nprint("STALE " .. tostring(r and r.ok))\n')


def part2(image):
    work, peer, imap_port, smtp_port = setup()
    scripts = {"setup.lua": fill(SETUP, imap_port, smtp_port),
               "look.lua": fill(LOOK, imap_port, smtp_port), "sync.lua": SYNC,
               "stale.lua": fill(STALE, imap_port, smtp_port), "autos.lua": AUTOS}
    guest, R = boot(image, work, scripts)
    who = mailpeer.USER
    looks, error, said = [], None, ""

    def look():
        mark = len(guest.seen)
        guest.type("/Home/look.lua")
        guest.wait_for_line("LOOK END", "a look at what maild kept", since=mark)
        looks.append(guest.seen[mark:].replace("\r", ""))

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")

        mark = len(guest.seen)
        guest.type("/Home/setup.lua")
        guest.wait_for_line("DONE", "the account written", since=mark)

        mark = len(guest.seen)
        guest.type("mailpass keep imap://10.0.2.2:%d %s %s" % (imap_port, who, mailpeer.PASSWORD))
        guest.wait_for_line("mailpass: kept", "the password kept", since=mark)

        # The automations' runner first, with one waiting for Bob's mail
        # (`docs/pulses.md` P3): maild is told of it when maild starts.
        mark = len(guest.seen)
        guest.type("/Home/autos.lua")
        guest.wait_for_line("AUTOS true DONE", "the automations written", since=mark)
        guest.type("autod &")
        guest.wait_for("autod: watching /Home/Automations", "autod")

        guest.type("maild &")
        guest.wait_for("maild: %s: 3 messages kept, 3 unseen" % who, "the Inbox kept")

        # IDLE: the server delivers while maild waits, and it says so.
        guest.wait_for("maild: %s: INBOX: 1 new, 0 changed, 0 gone" % who, "the arrival fetched")
        guest.wait_for('"Bob" from /Kosmos/Programs/maild.lua', "the arrival said")

        # And autod, subscribed, is pulsed and runs Bob's automation - not
        # the other one - with what arrived in its words.
        guest.wait_for("autod: told of mail by maild", "autod subscribed")
        guest.wait_for("autod: Bob wrote done in ", "the mail's automation run")
        guest.wait_for('"Mail from Bob: ', "the automation's banner, with {sender} and {subject}")
        if "Zed wrote queued" in guest.seen:
            error = error or "mail from Bob ran the automation for Zed"
        look()

        # Facts from an older reading, worked out again at the next look.
        mark = len(guest.seen)
        guest.type("/Home/stale.lua")
        guest.wait_for_line("maild: %s: INBOX: 1 worked out again" % who,
                            "an older reading's facts redone", since=mark)

        # Changed on the server: one message read, one deleted elsewhere.
        with peer.lock:
            inbox = peer.boxes["INBOX"]
            for m in inbox.messages:
                if m["uid"] == 2:
                    m["flags"].add("\\Seen")
                    peer.modseq += 1
                    m["modseq"] = peer.modseq
            inbox.messages = [m for m in inbox.messages if m["uid"] != 3]

        mark = len(guest.seen)
        guest.type("/Home/sync.lua")
        guest.wait_for_line("maild: %s: INBOX: 0 new, 1 changed, 1 gone" % who,
                            "the changes caught up", since=mark)
        look()

        # A newsletter's facts, longer than one request to the disk.
        peer.deliver("INBOX", LONG)
        mark = len(guest.seen)
        guest.type("/Home/sync.lua")
        guest.wait_for_line("maild: %s: INBOX: 1 new, 0 changed, 0 gone" % who,
                            "the long letter fetched", since=mark)
        # Long after autod subscribed, and nothing in autod looks at mail on
        # a clock: only maild's pulse can start this one.
        guest.wait_for_line("autod: Digest arrived done in ", "the digest's automation, by pulse",
                            since=mark)
        guest.wait_for_line('"The digest: A long letter"', "its banner", since=mark)
        look()
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
    finally:
        said = guest.seen.replace("\r", "")
        guest.close()
        peer.stop()

    fails = []

    if error:
        fails.append("the machine stopped: " + error + " ... " + said[-600:])

    def rows(text):
        return [l[2:].split("|") for l in text.splitlines() if l.startswith("L ")]

    def mark_of(text, m):
        return next((l[2:] for l in text.splitlines() if l.startswith(m + " ")), None)

    first = looks[0] if looks else ""
    r1 = rows(first)

    if [r[0] for r in r1] != ["1.eml", "2.eml", "3.eml", "4.eml"]:
        fails.append("the Inbox kept as files, and the arrival: %r" % [r[0] for r in r1])
    else:
        if r1[0][1] != "Tomás Ferreira" or r1[0][2] != "Café on Saturday":
            fails.append("a message's sender and subject as attributes: %r" % r1[0][:3])
        if r1[0][5] != "1791272467" or not r1[0][6].startswith("Lena, Yes - at ten"):
            fails.append("a message's date and preview as attributes: %r" % r1[0][5:])
        if r1[2][4] != "1":
            fails.append("the attachment counted: %r" % r1[2])
        if r1[3][1] != "Bob" or r1[3][2] != "While you were idling":
            fails.append("the message that arrived during IDLE: %r" % r1[3][:3])
        if any(r[3] != "false" for r in r1):
            fails.append("messages nobody read marked seen: %r" % [r[3] for r in r1])

    if mark_of(first, "B") != "Archive=archive,Café=nil,Drafts=drafts,INBOX=inbox,Projects/Kosmos=nil,Projects=nil,Sent=sent,Trash=trash,[Gmail]=nil":
        fails.append("the mailboxes kept: %r" % mark_of(first, "B"))

    if mark_of(first, "S") != "true idle 4 4":
        fails.append("/Running/maild's status: %r" % mark_of(first, "S"))

    second = looks[1] if len(looks) > 1 else ""
    r2 = rows(second)

    if r2 and not r2[0][6].startswith("Lena, Yes - at ten"):
        fails.append("a preview from an older reading not worked out again: %r" % r2[0][6])

    if [r[0] for r in r2] != ["1.eml", "2.eml", "4.eml"]:
        fails.append("a message deleted on the server not taken away: %r" % [r[0] for r in r2])
    elif r2[1][3] != "true":
        fails.append("a message read elsewhere not marked seen: %r" % r2[1])

    if mark_of(second, "S") != "true idle 3 2":
        fails.append("the status after the changes: %r" % mark_of(second, "S"))

    third = rows(looks[2]) if len(looks) > 2 else []
    long_row = next((r for r in third if r[2] == "A long letter"), None)

    if not long_row or long_row[1] != "Weekly Digest" or long_row[7] != "5" \
            or not long_row[8].isdigit() or int(long_row[8]) < 800:
        fails.append("a newsletter's facts, longer than one request to the disk, not kept: %r"
                     % (long_row,))

    if "couldn't save the facts" in said:
        fails.append("maild said it could not keep a message's facts: "
                     + said[said.find("couldn't save the facts") - 80:][:200])

    if any(l.startswith("maild:") and mailpeer.PASSWORD in l for l in said.splitlines()):
        fails.append("maild printed the password")

    if " died: " in said:
        fails.append("something died: " + said[said.find(" died: ") - 80:][:300])

    checks = 15

    if fails:
        print("FAIL: %d of %d checks on maild:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on maild against a server on this Mac (an account "
          "signed in with the keyring's password and never printing it; the Inbox "
          "kept as files with sender, subject, date, preview and attachments as "
          "attributes; the mailboxes; a message delivered during IDLE fetched and "
          "said in a notification; one read and one deleted on the server caught "
          "up by CONDSTORE; /Running/maild's status)." % checks)
    return 0



# The window's part (M4): Mail on the desktop, an account added through it.
KEYS = {".": "dot", "@": "shift-2", "-": "minus", " ": "spc", ":": "shift-semicolon",
        "/": "slash", "_": "shift-minus"}


def keys_for(text):
    out = []
    for ch in text:
        if ch in KEYS:
            out.append(KEYS[ch])
        elif ch.isupper():
            out.append("shift-" + ch.lower())
        else:
            out.append(ch)
    return out


def part3(image):
    import importlib
    import random
    import re
    import time

    work = scratch.directory("mail")
    # The certificate is for the address the guest types: 10.0.2.2.
    run_tls.pki(work, "10.0.2.2")
    peer = mailpeer.Peer(work, "good.pem", "server.key")
    peer.idle_delivers = False

    # An Inbox longer than the window, for the wheel to move.
    for i in range(12):
        peer.deliver("INBOX", ("From: Club <club@example.net>\r\nTo: lena@example.com\r\n"
                               "Subject: Notice %d\r\nDate: Mon, 5 Oct 2026 08:%02d:00 +0000\r\n"
                               "\r\nNotice %d.\r\n" % (i, i, i)).encode())

    # Labels enough that the sidebar is taller than the window, as Gmail's.
    for i in range(1, 21):
        name = "Label %02d" % i
        peer.boxes[name] = mailpeer.Box(name, "", 2000 + i)

    # A picture on the network the route names, served from this Mac -
    # fetched only when Load Pictures is pressed.
    import http.server
    import threading

    asked_far = []
    posted_far = []

    class Far(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        # **Unsubscribe** (D2): the list's one-press address, RFC 8058's
        # POST with its one line of body.
        def do_POST(self):
            n = int(self.headers.get("Content-Length") or 0)
            posted_far.append((self.path, self.headers.get("Content-Type"),
                               self.rfile.read(n).decode(errors="replace")))
            self.send_response(200)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def do_GET(self):
            asked_far.append(self.path)
            body = mailpeer.png(60, 30, (0xc8, 0x40, 0x30))
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    far = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Far)
    threading.Thread(target=far.serve_forever, daemon=True).start()

    # The list's one-press address is HTTPS, as RFC 8058 asks: the same
    # handler behind the test's certificate for 10.0.2.2.
    import ssl
    leave = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Far)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(os.path.join(work, "good.pem"), os.path.join(work, "server.key"))
    leave.socket = tls.wrap_socket(leave.socket, server_side=True)
    threading.Thread(target=leave.serve_forever, daemon=True).start()
    route = peer.find("INBOX", "This week's route")
    route["data"] = route["data"].replace(
        b'<img src="cid:map@example.net">',
        b'<img src="cid:map@example.net"> <img src="http://10.0.2.2:%d/far.png">' % far.server_address[1])
    # A link first, for the status bar to name under the pointer (D2), and
    # the list's two headers, for Unsubscribe in the head.
    route["data"] = route["data"].replace(
        b"<p>Forty kilometres.",
        b'<p><a href="https://rides.example.net/whole-route">The whole route on the map</a></p>'
        b"<p>Forty kilometres.").replace(
        b"MIME-Version: 1.0\r\n",
        b"List-Unsubscribe: <https://10.0.2.2:%d/leave/lena>, <mailto:leave@example.net>\r\n"
        b"List-Unsubscribe-Post: List-Unsubscribe=One-Click\r\nMIME-Version: 1.0\r\n"
        % leave.server_address[1], 1)

    # The three of the drawing newest, so they stay the first rows.
    inbox = peer.boxes["INBOX"]
    inbox.messages = inbox.messages[3:] + inbox.messages[:3]
    for m in inbox.messages:
        m["uid"] = inbox.next_uid
        inbox.next_uid += 1
    imap_port, smtp_port = peer.start()

    # The test's authority trusted as a person trusts one: a file in
    # /Home/Preferences/Authorities, which every TLS connection reads.
    disk = os.path.join(work, "disk.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32",
                    os.path.join(work, "ca.der") + ":/Home/Preferences/Authorities/test.der",
                    undo_off(work)],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R
    import run_servers as S
    importlib.reload(R)

    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web)
    said, error = {}, None
    who = mailpeer.USER

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        mark = len(guest.seen)
        session.run("open mail")
        placed = guest.wait_for_line("wm: window Mail at ", "the Mail window", mark)
        sheet = guest.wait_for_line("mail: sheet ", "Add Account, with no account yet", mark)
        wx, wy = (int(v) for v in re.match(r"(\d+),(\d+)", placed).groups())
        width, height, _ = R.parse_ppm(guest.screendump())

        def click(x, y):
            guest.mouse_to(*R._to_tablet(wx + x, wy + y, width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)
            time.sleep(0.6)

        def keep_window(name):
            import kosmos_vnc as V
            w_, h_, rgb_ = R.parse_ppm(guest.screendump())
            ww, wh = (int(v) for v in re.search(r"(\d+)x(\d+)", placed).groups())
            rows_ = [rgb_[((y * w_) + wx) * 3:((y * w_) + wx + ww) * 3]
                     for y in range(wy, min(h_, wy + wh))]
            os.makedirs(os.path.join(ROOT, "build", "mail"), exist_ok=True)
            V.png(os.path.join(ROOT, "build", "mail", name), ww, len(rows_), b"".join(rows_))
            return b"".join(rows_)

        def at(name, text):
            m = re.search(r"\b" + name + r" (\d+),(\d+)", text)
            return (int(m.group(1)), int(m.group(2))) if m else None

        def typed(text):
            for k in keys_for(text):
                guest.sendkey(k)

        def tab():
            guest.sendkey("tab")
            time.sleep(0.3)

        def cleared(n=24):
            for _ in range(n):
                guest.sendkey("backspace")
                time.sleep(0.05)

        # **The kinds as drawn** (D3): Gmail first, with Sign in with Google
        # across the sheet and three fields; iCloud an app password and no
        # servers to type; Outlook Microsoft's page and the address, its
        # Sign In asking for the address first. The tiles never move.
        said["kind_gmail"] = sheet
        mark = len(guest.seen)
        click(*at("icloud", sheet))
        said["kind_icloud"] = guest.wait_for_line("mail: sheet ", "iCloud's fields", mark)
        mark = len(guest.seen)
        click(*at("outlook", sheet))
        said["kind_outlook"] = guest.wait_for_line("mail: sheet ", "Outlook's fields", mark)
        mark = len(guest.seen)
        click(*at("go", said["kind_outlook"]))
        said["outlook_go"] = guest.wait_for_line("mail: sheet says ", "Outlook's Sign In", mark)

        # Other IMAP, its fields in order.
        mark = len(guest.seen)
        click(*at("imap", sheet))
        sheet = guest.wait_for_line("mail: sheet ", "the IMAP fields", mark)
        click(*at("field1", sheet))
        typed("Lena Moreau")

        # **A field's words can be chosen, copied and pasted**: a click puts
        # the caret where it lands, Control-A chooses the address, Control-C
        # copies it, Control-V pastes it into another field; and a
        # password's field refuses to copy. The box is 350 wide about the
        # centre `field1` names, its words 10 in. What each field holds is
        # read by its name, as a script reads it.
        def holds(field):
            time.sleep(0.6)
            return session.run("automate read Mail %s" % field).decode(errors="replace").strip()

        f1x, f1y = at("field1", sheet)
        click(f1x - 175 + 10 + 20, f1y)
        typed("x")
        said["caret_in"] = holds("Name")
        guest.sendkey("backspace")
        click(f1x + 165, f1y)
        typed("x")
        said["caret_end"] = holds("Name")
        guest.sendkey("backspace")
        tab()

        typed(who)
        mark = len(guest.seen)
        guest.sendkey("ctrl-a")
        said["sel_address"] = guest.wait_for_line("ui: edit selectall in Mail: ", "Control-A", mark)
        mark = len(guest.seen)
        guest.sendkey("ctrl-c")
        guest.wait_for_line("ui: edit copy in Mail: ", "the address copied", mark)
        said["copied"] = holds("Address")
        guest.sendkey("end")
        tab()

        typed(mailpeer.PASSWORD)
        said["secret_read"] = holds("Password")
        mark = len(guest.seen)
        guest.sendkey("ctrl-a")
        guest.wait_for_line("ui: edit selectall in Mail: ", "Control-A in the password", mark)
        mark = len(guest.seen)
        guest.sendkey("ctrl-c")
        said["secret_copy"] = guest.wait_for_line("ui: edit copy in Mail: ", "copy in the password", mark)
        guest.sendkey("end")
        tab()

        # The incoming server, guessed from the address: emptied, the
        # address pasted in, and then the server typed over it.
        said["guessed"] = holds("Incoming")
        cleared(40)
        mark = len(guest.seen)
        guest.sendkey("ctrl-v")
        guest.wait_for_line("ui: edit paste in Mail: ", "the address pasted", mark)
        said["pasted"] = holds("Incoming")
        cleared(40); typed("10.0.2.2"); tab()
        cleared(6); typed(str(imap_port)); tab()
        cleared(); typed("10.0.2.2"); tab()
        cleared(6); typed(str(smtp_port))

        # Tab stays in the sheet: past the last field, the two buttons and
        # the tiles, it is back at the name.
        for _ in range(4):
            tab()
        typed("z")
        said["around"] = holds("Name")
        guest.sendkey("backspace")

        mark = len(guest.seen)
        guest.sendkey("ret")
        said["signing"] = guest.wait_for_line("mail: signing in ", "Sign In pressed", mark)
        said["signed"] = guest.wait_for_line("mail: signed in ", "the account signed in", mark)
        guest.wait_for("maild: %s: 15 messages kept" % who, "the Inbox kept")
        said["account"] = session.run("cat /Home/Mail/%s/account" % who).decode(errors="replace")
        said["boxes"] = guest.wait_for_line("mail: mailboxes ", "the mailboxes listed", 0)

        # The list, newest first: the photos, the route in HTML, the café.
        places = guest.wait_for_line("mail: places ", "the window's places", 0)
        lx, ly = at("list", places)
        rh = int(re.search(r"rows (\d+)", places).group(1))
        time.sleep(2)

        # The wheel over the sidebar, taller than the window, moves it on.
        mark = len(guest.seen)
        guest.mouse_to(*R._to_tablet(wx + 100, wy + 400, width, height))
        time.sleep(0.4)
        guest.mouse_button(True, "wheel-down")
        time.sleep(0.05)
        guest.mouse_button(False, "wheel-down")
        said["side"] = guest.wait_for_line("mail: sidebar from ", "the wheel over the sidebar", mark)

        # The wheel over the Inbox moves the list a row a notch.
        mark = len(guest.seen)
        guest.mouse_to(*R._to_tablet(wx + lx + 100, wy + ly + rh, width, height))
        time.sleep(0.4)
        guest.mouse_button(True, "wheel-down")
        time.sleep(0.05)
        guest.mouse_button(False, "wheel-down")
        said["wheel"] = guest.wait_for_line("mail: list from ", "the wheel over the list", mark).split()[0]
        guest.mouse_button(True, "wheel-up")
        time.sleep(0.05)
        guest.mouse_button(False, "wheel-up")
        time.sleep(1.5)
        guest._read_available()
        said["turns"] = re.findall(r"mail: list from [^\n]*", guest.seen[mark:])

        # **The status bar** (9 October): what Mail and maild are doing -
        # checking the account while it syncs, up to date once it has.
        said["status"] = re.findall(r"mail: status ([^\r\n]*)", guest.seen)

        mark = len(guest.seen)
        click(lx + 100, ly + rh // 2)
        said["photos"] = guest.wait_for_line("mail: showing ", "the newest shown", mark)

        mark = len(guest.seen)
        click(lx + 100, ly + rh + rh // 2)
        said["route"] = guest.wait_for_line("mail: showing ", "the second shown", mark)
        # **No WebKit on this disk** (`docs/mailweb.md`, *When there is no
        # WebKit*): the route's text, the bar saying what is missing, and
        # WebKit offered from the package server. Nothing is fetched.
        said["html"] = guest.wait_for_line("mail: Pictures and layout need WebKit. Install WebKit at ",
                                           "the bar saying WebKit is missing", mark)
        said["kit"] = re.findall(r"mail: (HTML by WebKit|no WebKit here[^\r\n]*)", guest.seen)
        time.sleep(1.5)
        keep_window("mail-html.png")
        said["asked_before"] = len(asked_far)
        ix, iy = (int(v) for v in said["html"].split(",")[:2])
        mark = len(guest.seen)
        click(ix, iy)
        said["install"] = guest.wait_for_line("mail: WebKit asked for from the package server: ",
                                              "Install WebKit pressed", mark)
        said["pkg"] = guest.wait_for_line("wm: launching ", "the package program started", mark)

        # A link's address under the pointer is WebKit's to say, and part
        # 12 holds it: the text here is the message's text part.

        # **Unsubscribe** (D2), in the head of a list's message: one press,
        # a POST to the list's address, nothing opened.
        unsub = re.findall(r"mail: unsubscribe at (\d+),(\d+)", guest.seen)
        said["unsub_shown"] = bool(unsub)
        if unsub:
            mark = len(guest.seen)
            click(int(unsub[-1][0]), int(unsub[-1][1]))
            said["unsubscribed"] = guest.wait_for_line("mail: Unsubscribed from ", "the list left", mark)


        mark = len(guest.seen)
        click(lx + 100, ly + 2 * rh + rh // 2)
        said["cafe"] = guest.wait_for_line("mail: showing ", "the oldest shown", mark)
        said["set"] = guest.wait_for_line("mail: set ", "its text set", mark)
        time.sleep(2)

        # The window as it looked, kept for whoever reads the run after.
        rows_ = keep_window("mail.png")
        said["paper"] = sum(1 for i in range(0, len(rows_), 3 * 7)
                            if rows_[i:i + 3] == b"\xf7\xf7\xf5")

        # Flag it; then delete the photos and archive the route.
        mark = len(guest.seen)
        click(*[v + 13 for v in at("flag", places)])
        said["flag"] = guest.wait_for_line("mail: flagged ", "the flag pressed", mark)

        mark = len(guest.seen)
        click(lx + 100, ly + rh // 2)
        guest.wait_for_line("mail: showing ", "the photos again", mark)
        mark = len(guest.seen)
        click(*[v + 13 for v in at("delete", places)])
        said["delete"] = guest.wait_for_line("mail: delete ", "Delete pressed", mark)

        # Deleted, the next one is shown - the route, now at the top. Its
        # "showing" can come in the same read as the delete's, so it is
        # waited for from before the press, not clicked for again: a
        # press on the row already chosen says nothing new.
        deadline = time.time() + 60
        while time.time() < deadline and "This week's route, from Greenway Rides" not in guest.seen[mark:]:
            time.sleep(0.3)
            guest._read_available()
        if "This week's route, from Greenway Rides" not in guest.seen[mark:]:
            raise RuntimeError("the route was not shown after the delete")
        click(*[v + 13 for v in at("archive", places)])
        said["archive"] = guest.wait_for_line("mail: archive ", "Archive pressed", mark)
        guest.wait_for("maild: %s: archive " % who, "the archive done on the server")
        time.sleep(2)

        # The window made narrower by its corner: Get Mail and then the
        # message's tools go into the dots, and the answers stay.
        ww, wh = (int(v) for v in re.search(r"(\d+)x(\d+)", placed).groups())
        mark = len(guest.seen)
        for was, now in ((0, 500), (500, 600)):
            guest.mouse_to(*R._to_tablet(wx + ww - 4 - was, wy + wh - 4, width, height))
            time.sleep(0.4)
            guest.mouse_button(True)
            for less in range(was + 50, now + 1, 50):
                guest.mouse_to(*R._to_tablet(wx + ww - 4 - less, wy + wh - 4, width, height))
                time.sleep(0.1)
            guest.mouse_button(False)
            time.sleep(2)
        guest._read_available()
        steps = re.findall(r"mail: places ([^\r\n]*)", guest.seen[mark:])
        said["folds"] = [line.split()[-1] for line in steps]
        said["narrow"] = (steps or [""])[-1]
        keep_window("narrow.png")
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
    finally:
        seen = guest.seen.replace("\r", "")
        guest.close()
        peer.stop()

        # The whole transcript, kept for whoever reads a failure after.
        os.makedirs(os.path.join(ROOT, "build", "mail"), exist_ok=True)
        with open(os.path.join(ROOT, "build", "mail", "guest.log"), "w") as f:
            f.write(seen)

    fails = []

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-800:])

    if not said.get("signed", "").startswith(who):
        fails.append("the account was not signed in through Add Account: %r" % said.get("signed"))

    acc = said.get("account", "")
    if "10.0.2.2" not in acc or mailpeer.PASSWORD in acc:
        fails.append("the account file, its server and no password: %r" % acc[:300])

    labels = ", ".join("Label %02d" % i for i in range(1, 21))
    if said.get("boxes") != "Inbox, Drafts, Sent, Archive, Trash, Café, " + labels + ", Projects, -Kosmos":
        fails.append("the mailboxes as a person reads them, [Gmail] left out: %r"
                     % said.get("boxes"))

    def fields(line):
        return sorted(re.findall(r"\b(field\d|withgoogle|withmicrosoft)\b", line or ""))

    def tiles(line):
        return re.findall(r"\b(google|icloud|outlook|imap|pop3) (\d+,\d+)", line or "")

    if fields(said.get("kind_gmail")) != ["field1", "field2", "field3", "withgoogle"] \
            or fields(said.get("kind_icloud")) != ["field1", "field2", "field3"] \
            or fields(said.get("kind_outlook")) != ["field1", "field2", "withmicrosoft"]:
        fails.append("the kinds as drawn: Gmail %r, iCloud %r, Outlook %r"
                     % (fields(said.get("kind_gmail")), fields(said.get("kind_icloud")),
                        fields(said.get("kind_outlook"))))
    if len(tiles(said.get("kind_gmail"))) != 5 \
            or tiles(said.get("kind_gmail")) != tiles(said.get("kind_outlook")):
        fails.append("the five tiles moved as the kind changed: %r, then %r"
                     % (tiles(said.get("kind_gmail")), tiles(said.get("kind_outlook"))))
    if not said.get("outlook_go", "").startswith("Type your address first"):
        fails.append("Outlook's Sign In did not ask for the address first: %r" % said.get("outlook_go"))

    if mailpeer.PASSWORD in seen:
        fails.append("the password was printed")

    # Add Account's fields edit as every field does (6 December 2026).
    MASK = "\u2022"               # `fieldedit.lua`'s

    if not re.fullmatch(r"L\w*x\w* ?\w*", said.get("caret_in", "")) or said["caret_in"].endswith("x"):
        fails.append("a click inside the name put the caret there: %r" % said.get("caret_in"))
    if said.get("caret_end") != "Lena Moreaux":
        fails.append("a click past the name's end put the caret after it: %r" % said.get("caret_end"))
    if not (said.get("sel_address") or "").startswith("done"):
        fails.append("Control-A chose the address: %r" % said.get("sel_address"))
    if said.get("copied") != who:
        fails.append("the address, copied, still in its field: %r" % said.get("copied"))
    if said.get("around") != "Lena Moreauz":
        fails.append("Tab went round the sheet to the name: %r" % said.get("around"))
    if said.get("guessed") != "imap." + who.split("@")[1]:
        fails.append("the incoming server guessed from the address: %r" % said.get("guessed"))
    if said.get("pasted") != who:
        fails.append("the address pasted into the incoming server's field: %r" % said.get("pasted"))
    if not (said.get("secret_copy") or "").startswith("notice"):
        fails.append("the password's field refused to copy: %r" % said.get("secret_copy"))
    if said.get("secret_read") != MASK * len(mailpeer.PASSWORD):
        fails.append("a script read the password: %r" % said.get("secret_read"))

    if said.get("side") != "93":
        fails.append("a notch of the wheel over the sidebar: %r" % said.get("side"))

    if not (len(said.get("turns", [])) == 2 and said["turns"][0].startswith("mail: list from 4 ")
            and said["turns"][1].startswith("mail: list from 1 ")):
        fails.append("a notch of the wheel over the list: %r" % said.get("turns"))
    if not said.get("photos", "").startswith("30, The photos"):
        fails.append("the newest message first: %r" % said.get("photos"))
    if not said.get("route", "").startswith("29, This week's route"):
        fails.append("the second, in HTML: %r" % said.get("route"))
    if not re.match(r"\d+,\d+$", said.get("html", "")):
        fails.append("the route's HTML as text, the bar saying WebKit is missing: %r" % said.get("html"))
    if said.get("kit") != ["no WebKit here; showing HTML as text"]:
        fails.append("Mail did not say it has no WebKit: %r" % said.get("kit"))
    if not said.get("install", "").startswith("true") or not said.get("pkg", "").startswith("pkg"):
        fails.append("Install WebKit did not start the package program: %r, %r"
                     % (said.get("install"), said.get("pkg")))
    statuses = said.get("status") or []
    if not any(t.startswith("Checking ") for t in statuses) or not any("up to date" in t.lower() for t in statuses):
        fails.append("the status bar did not say it was checking the account and then that it was "
                     "up to date: %r" % statuses[-6:])
    if not said.get("unsub_shown") or not said.get("unsubscribed", "").startswith("Greenway Rides") \
            or posted_far != [("/leave/lena", "application/x-www-form-urlencoded",
                               "List-Unsubscribe=One-Click")]:
        fails.append("Unsubscribe did not leave the list by one press: shown %r, said %r, posted %r"
                     % (said.get("unsub_shown"), said.get("unsubscribed"), posted_far))
    if said.get("asked_before") != 0 or asked_far:
        fails.append("a picture on the network fetched with no WebKit to show it: %r" % asked_far)
    if not said.get("cafe", "").startswith("28, Café on Saturday, from Tomás Ferreira"):
        fails.append("the café message read by the Mail Kit: %r" % said.get("cafe"))
    if not re.match(r"\d+ paragraphs", said.get("set", "")):
        fails.append("its text set by Write's engine: %r" % said.get("set"))
    if said.get("paper", 0) < 2000:
        fails.append("the paper not drawn: %d of its pixels" % said.get("paper", 0))

    with peer.lock:
        def flags(box, subject):
            m = peer.find(box, subject)
            return m["flags"] if m else None

        if "\\Seen" not in (flags("INBOX", "=?windows-1252?Q?Caf=E9_on_Saturday?=") or ()):
            fails.append("reading a message did not mark it seen on the server")
        if "\\Flagged" not in (flags("INBOX", "=?windows-1252?Q?Caf=E9_on_Saturday?=") or ()):
            fails.append("the flag did not reach the server")
        if peer.find("Trash", "The photos") is None or peer.find("INBOX", "The photos"):
            fails.append("Delete did not move the message to the Trash")
        if peer.find("Archive", "This week's route") is None or peer.find("INBOX", "This week's route"):
            fails.append("Archive did not move the message to the Archive")

    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    narrow = dict((n, int(x)) for n, x in re.findall(r"(\w+) (-?\d+),", said.get("narrow", "")))
    if not said.get("narrow", "").endswith("folded 2") or said.get("folds") != ["1", "2"] \
            or [n for n in ("reply", "forward", "compose", "dots") if narrow.get(n, -1) < 0] \
            or [n for n in ("archive", "flag", "fetch") if narrow.get(n, 0) >= 0]:
        fails.append("a narrow window did not fold two groups into the dots, one after the other: %r, %r"
                     % (said.get("folds"), said.get("narrow")))

    checks = 26

    if fails:
        print("FAIL: %d of %d checks on Mail's window:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Mail's window (an account added through Add Account "
          "against a server on this Mac, kept without its password; the Inbox newest "
          "first; a plain message, an HTML one and one with an attachment read by the "
          "Mail Kit, the text set by Write's engine on its paper; read, flagged, "
          "deleted to the Trash and archived, each on the server)." % checks)
    return 0


# The composer's part (M6): written, completed, answered, sent and kept.
PLANS = ("From: Priya Nair <priya.nair@example.com>\r\n"
         "To: Lena Moreau <lena@example.com>, Tom <tomas@example.org>\r\n"
         "Cc: Ana Ruiz <ana@example.com>\r\n"
         "Subject: Saturday plans\r\n"
         "Date: Fri, 9 Oct 2026 07:00:00 +0000\r\n"
         "Message-ID: <four@example.com>\r\n"
         "References: <one@example.org>\r\n"
         "Content-Type: text/plain; charset=utf-8\r\n"
         "\r\n"
         "Who's in for Saturday?\r\n").encode()



# A newsletter whose table is a fixed 900, wider than the pane: fitted.
WIDE = ("From: Weekly Wide <wide@example.net>\r\n"
        "To: lena@example.com\r\n"
        "Subject: The wide one\r\n"
        "Date: Fri, 9 Oct 2026 06:00:00 +0000\r\n"
        "Message-ID: <wide@example.net>\r\n"
        "Content-Type: text/html; charset=utf-8\r\n"
        "\r\n"
        "<table width=\"900\" style=\"width:900px\"><tr><td style=\"background:#e8e0d0\">"
        "<p>The left edge of a wide newsletter.</p></td>"
        "<td style=\"text-align:right;background:#d0e0e8\"><p>The right edge, which must be seen.</p>"
        "</td></tr></table>\r\n").encode()

# The same with enough below it to be some time in laying out.
WIDE_LONG = WIDE + b"".join(b"<p>Line %d of a long newsletter.</p>\r\n" % n for n in range(1, 1501))


# A picture far wider than its column, not loaded: the column is what the
# page is, so it is not shrunk.
PICTURE_WIDE = ("From: Picture Post <pictures@example.net>\r\n"
                "To: lena@example.com\r\n"
                "Subject: One big picture\r\n"
                "Date: Fri, 9 Oct 2026 05:00:00 +0000\r\n"
                "Message-ID: <picture@example.net>\r\n"
                "Content-Type: text/html; charset=utf-8\r\n"
                "\r\n"
                "<div style=\"width:500px\"><p>A column of words.</p>"
                "<img width=\"1400\" height=\"700\" src=\"http://10.0.2.2:9/big.png\"></div>"
                # As newsletters are made: a table, which grows to hold its
                # picture before a percentage can hold it back (the M700).
                "<table><tr><td><p>And in a table.</p>"
                "<img width=\"1456\" height=\"728\" src=\"http://10.0.2.2:9/bigger.png\"></td></tr></table>"
                # And as Substack makes them (the M700): a table
                # of 100% whose cell says the picture's own 1456, which a
                # browser takes as a wish and NetSurf as a floor.
                "<table width=\"100%\"><tr><td></td><td class=\"content\" width=\"1456\">"
                "<img width=\"1456\" height=\"819\" src=\"http://10.0.2.2:9/biggest.png\"></td></tr></table>\r\n").encode()


def mail_window(image, deliver, kept, said, prepare=None, megabytes=32, times=None, seconds=None,
                files=(), memory=None, extra=()):
    """Mail on the desktop against the peer on this Mac, an account added
    through Add Account as a person adds one - a telnet session is not
    handed Mail's passwords, rightly - and `deliver` in its Inbox first,
    oldest first. What parts 4 and 5 stand on; on a failure the machine and
    the peer are stopped before it is raised. `megabytes` is the disk's
    size; `times`, a table to put when the account was added and when its
    Inbox was kept, by this Mac's clock, and `seconds` how long any one
    wait may take (part 11). `files`, more (host path, /Home path) pairs for
    the disk, and `memory`, the machine's in place of 512M (part 12, WebKit
    beside the desktop). `extra` goes to QEMU as it is."""
    import importlib
    import random
    import re
    import time
    import types

    work = scratch.directory("mail")
    run_tls.pki(work, "10.0.2.2")
    peer = mailpeer.Peer(work, "good.pem", "server.key")
    peer.goodbye = False                    # what it took is sent all the same
    peer.idle_delivers = False

    for data in deliver:
        peer.deliver("INBOX", data)

    # Anything else the server should hold before Mail first looks (part 10).
    if prepare:
        prepare(peer)

    imap_port, smtp_port = peer.start()

    disk = os.path.join(work, "disk.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, str(megabytes),
                    os.path.join(work, "ca.der") + ":/Home/Preferences/Authorities/test.der",
                    undo_off(work)] + ["%s:%s" % f for f in (files(work) if callable(files) else files)],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R
    import run_servers as S
    importlib.reload(R)
    if memory:
        board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
        setattr(R, board, [memory if a == "512M" else a for a in getattr(R, board)])

    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web, extra=list(extra))
    if seconds:
        guest.timeout = seconds
    who = mailpeer.USER
    w = types.SimpleNamespace(guest=guest, peer=peer, who=who, R=R, imap_port=imap_port,
                              smtp_port=smtp_port)

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        w.session = S.connect(telnet)

        mark = len(guest.seen)
        w.session.run("open mail")
        w.placed = guest.wait_for_line("wm: window Mail at ", "the Mail window", mark)
        sheet = guest.wait_for_line("mail: sheet ", "Add Account, with no account yet", mark)
        w.wx, w.wy = (int(v) for v in re.match(r"(\d+),(\d+)", w.placed).groups())
        w.width, w.height, _ = R.parse_ppm(guest.screendump())

        def at(name, text):
            m = re.search(r"\b" + name + r" (\d+),(\d+)", text)
            return (int(m.group(1)), int(m.group(2))) if m else None

        def click(x, y, ox=None, oy=None):
            guest.mouse_to(*R._to_tablet((w.wx if ox is None else ox) + x, (w.wy if oy is None else oy) + y,
                                         w.width, w.height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)
            time.sleep(0.6)

        def typed(text):
            for k in keys_for(text):
                guest.sendkey(k)

        def key(name):
            guest.sendkey(name)
            time.sleep(0.4)

        def composer(title, mark):
            line = guest.wait_for_line("mail: composer ", "a composer", mark)
            cid = line.split()[0]
            spot = guest.wait_for_line("wm: window %s at " % title, "the composer's window", mark)
            cx, cy = (int(v) for v in re.match(r"(\d+),(\d+)", spot).groups())
            where = guest.wait_for_line("mail: composer %s places " % cid, "its places", mark)
            time.sleep(1)
            return cid, cx, cy, where

        w.at, w.click, w.typed, w.key, w.composer = at, click, typed, key, composer

        if times is not None:
            times["adding"] = time.time()
        said["setup"] = add_account(w, sheet, "Lena Moreau", who, mailpeer.PASSWORD, imap_port, smtp_port)
        if times is not None:
            times["added"] = time.time()
        guest.wait_for("maild: %s: %d messages kept" % (who, kept), "the Inbox kept")
        if times is not None:
            times["kept"] = time.time()
        w.places = guest.wait_for_line("mail: places ", "the window's places", 0)
        w.lx, w.ly = at("list", w.places)
        w.rh = int(re.search(r"rows (\d+)", w.places).group(1))
        time.sleep(2)
    except BaseException:
        os.makedirs(os.path.join(ROOT, "build", "mail"), exist_ok=True)
        with open(os.path.join(ROOT, "build", "mail", "window-failed.log"), "w") as f:
            f.write(guest.seen.replace("\r", ""))
        guest.close()
        peer.stop()
        raise

    return w


def add_account(w, sheet, name, who, password, imap_port, smtp_port, kind="imap"):
    """Add Account's Other IMAP - or POP3, `kind` - filled in as a person
    fills it, from the sheet's line; what Mail said when it signed in."""
    guest, at, click, typed, key = w.guest, w.at, w.click, w.typed, w.key
    mark = len(guest.seen)
    click(*at(kind, sheet))
    sheet = guest.wait_for_line("mail: sheet ", "the %s fields" % kind, mark)
    click(*at("field1", sheet))
    typed(name); key("tab")
    typed(who); key("tab")
    typed(password); key("tab")
    for _ in range(24): guest.sendkey("backspace")
    typed("10.0.2.2"); key("tab")
    for _ in range(6): guest.sendkey("backspace")
    typed(str(imap_port)); key("tab")
    for _ in range(24): guest.sendkey("backspace")
    typed("10.0.2.2"); key("tab")
    for _ in range(6): guest.sendkey("backspace")
    typed(str(smtp_port))
    mark = len(guest.seen)
    guest.sendkey("ret")
    return guest.wait_for_line("mail: signed in ", "the account signed in", mark)


def window_closed(w, log):
    """The machine and the peer stopped, the transcript kept; what it said."""
    seen = w.guest.seen.replace("\r", "") if w else ""

    if w:
        w.guest.close()
        w.peer.stop()

    os.makedirs(os.path.join(ROOT, "build", "mail"), exist_ok=True)
    with open(os.path.join(ROOT, "build", "mail", log), "w") as f:
        f.write(seen)

    return seen


def part4(image):
    """The composer: Reply All quoting and threading, a new message whose
    address is completed and whose Bcc is in no header, a draft kept on the
    server and written on again, and a recipient the server refuses."""
    import re
    import time

    said, error, w = {}, None, None

    try:
        w = mail_window(image, [PICTURE_WIDE, WIDE, PLANS], 6, said)
        guest, peer, session, who, R = w.guest, w.peer, w.session, w.who, w.R
        at, click, typed, key, composer = w.at, w.click, w.typed, w.key, w.composer
        places, placed, wx, wy, lx, ly, rh = w.places, w.placed, w.wx, w.wy, w.lx, w.ly, w.rh
        width, height = w.width, w.height

        # 00. A click is a press and a release: New Message pressed, slid off
        #     and let go opens nothing; Mail's buttons act on the release
        #     over them (Diego, 9 October: "that is in all kosmos").
        mark = len(guest.seen)
        cx_, cy_ = [v + 13 for v in at("compose", places)]
        guest.mouse_to(*R._to_tablet(wx + cx_, wy + cy_, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.3)
        guest.mouse_to(*R._to_tablet(wx + cx_ - 300, wy + cy_ + 200, width, height))
        time.sleep(0.3)
        guest.mouse_button(False)
        time.sleep(1.5)
        guest._read_available()
        said["slid"] = "mail: composer " in guest.seen[mark:]

        # 0. The wide newsletter and the big picture are WebKit's to fit,
        #    and part 12 holds them; here, with no WebKit, they are only
        #    rows to pass.

        # 1. Reply All to Priya's: everyone but Lena, quoted, threaded.
        mark = len(guest.seen)
        click(lx + 100, ly + rh // 2)
        said["plans"] = guest.wait_for_line("mail: showing ", "the plans shown", mark)
        mark = len(guest.seen)
        click(*[v + 13 for v in at("replyall", places)])
        rid, _, _, _ = composer("Reply All", mark)
        typed("See you there.")
        mark = len(guest.seen)
        key("ctrl-ret")
        said["reply_sent"] = guest.wait_for_line("mail: composer %s sent to " % rid, "Reply All sent", mark)
        guest.wait_for("maild: sent %s" % rid, "maild sent the reply")
        guest.wait_for("maild: %s: kept %s in Sent: done" % (who, rid), "the reply kept in Sent")

        # 2. A new message: Ana completed from three letters, Bob in Bcc.
        mark = len(guest.seen)
        click(*[v + 13 for v in at("compose", places)])
        nid, nx, ny, where = composer("New Message", mark)
        mark = len(guest.seen)
        typed("ana")
        said["suggests"] = guest.wait_for_line("mail: composer suggests ", "Ana suggested", mark)
        key("tab")                                   # taken; on to Cc
        key("tab")                                   # Bcc
        typed("bob@example.net,")
        key("tab")                                   # Subject
        typed("Lunch")
        key("tab")                                   # the body
        typed("Hello Ana.")
        time.sleep(1.5)

        # The composer as it looked, kept for whoever reads the run after.
        import kosmos_vnc as V
        w_, h_, rgb_ = R.parse_ppm(guest.screendump())
        rows_ = [rgb_[((y * w_) + nx) * 3:((y * w_) + nx + 680) * 3] for y in range(ny, min(h_, ny + 560))]
        V.png(os.path.join(ROOT, "build", "mail", "composer.png"), 680, len(rows_), b"".join(rows_))

        mark = len(guest.seen)
        click(*at("send", where), ox=nx, oy=ny)
        said["new_sent"] = guest.wait_for_line("mail: composer %s sent to " % nid, "the new one sent", mark)
        guest.wait_for("maild: sent %s" % nid, "maild sent the new one")

        # 3. A draft: closed half written, kept on the server, opened from
        #    Drafts and sent - its server copy gone after.
        mark = len(guest.seen)
        click(*[v + 13 for v in at("compose", places)])
        did, dx, dy, _ = composer("New Message", mark)
        typed("tomas@example.org")
        key("tab"); key("tab"); key("tab")
        typed("Draft plans")
        key("tab")
        typed("Half written.")
        # Closed by its red light, as a person closes it - which gives the
        # window a second to go - and the window gone before the draft is
        # written (the M700, 9 October: a slow disk past that second ended
        # the whole of Mail).
        mark = len(guest.seen)
        click(658, 22, ox=dx, oy=dy)
        said["kept"] = guest.wait_for_line("mail: composer %s closed" % did, "the draft closed", mark)
        said["close_order"] = (guest.seen.find("wm: closed New Message", mark),
                               guest.seen.find("mail: composer %s closed" % did, mark))
        guest.wait_for("maild: %s: draft %s kept in Drafts: done" % (who, did), "the draft on the server")
        with peer.lock:
            d = peer.find("Drafts", "Draft plans")
            said["draft_flags"] = sorted(d["flags"]) if d else None

        guest.wait_for("drafts ", "the sidebar with its Drafts")
        side = re.findall(r"mail: side ([^\n]*drafts[^\n]*)", guest.seen)[-1]
        mark = len(guest.seen)
        click(*at("drafts", side))
        # The first look at a mailbox is not said in the log: its file, then.
        for _ in range(40):
            if ".eml" in session.run("ls /Home/Mail/%s/Drafts" % who).decode(errors="replace"):
                break
            time.sleep(1)
        time.sleep(2)
        click(lx + 100, ly + rh // 2)
        said["reopened"] = guest.wait_for_line("mail: composer %s open" % did, "the draft opened again", mark)
        time.sleep(1)
        typed("Now whole. ")
        mark = len(guest.seen)
        key("ctrl-ret")
        guest.wait_for_line("mail: composer %s sent to " % did, "the draft sent", mark)
        guest.wait_for("maild: sent %s" % did, "maild sent the draft")
        guest.wait_for("maild: %s: draft %s taken from Drafts" % (who, did), "the draft's copy taken away")

        # 3b. Undo Send (`docs/mailrework.md` D4): held ten seconds by
        #     maild, the status bar's Undo Send pressed, the composer open
        #     again with what was written - and sent after, held again.
        session.put(b'use("/Kosmos/Libraries/prefs.lua").open("mail"):set("undo", 10)\n',
                    "/Temporary/undo-on.lua")
        session.run("/Temporary/undo-on.lua")
        mark = len(guest.seen)
        click(*[v + 13 for v in at("compose", places)])
        uid_, _, _, _ = composer("New Message", mark)
        typed("tomas@example.org")
        key("tab"); key("tab"); key("tab")
        typed("Second thoughts")
        key("tab")
        typed("Not yet.")
        mark = len(guest.seen)
        key("ctrl-ret")
        said["held"] = guest.wait_for_line("maild: holding %s for " % uid_, "the message held", mark)
        undo_at = guest.wait_for_line("mail: undo send at ", "Undo Send offered", mark)
        ux_, uy_ = (int(v) for v in re.match(r"(\d+),(\d+)", undo_at).groups())
        mark = len(guest.seen)
        click(ux_, uy_)
        said["unsent"] = guest.wait_for_line("maild: unsent ", "maild gave it back", mark)
        said["undone"] = guest.wait_for_line("mail: composer %s open" % uid_, "the composer open again", mark)
        time.sleep(1)
        mark = len(guest.seen)
        key("ctrl-ret")
        guest.wait_for("maild: holding %s for " % uid_, "held again", mark)
        guest.wait_for("maild: sent %s" % uid_, "sent once the ten seconds had gone", mark)
        session.put(b'use("/Kosmos/Libraries/prefs.lua").open("mail"):set("undo", 0)\n',
                    "/Temporary/undo-off.lua")
        session.run("/Temporary/undo-off.lua")

        # 3c. Send Later (`docs/mailrework.md` D4b): Send's arrow, Send
        #     Tomorrow at 08:00 from its menu, maild holding it for that
        #     moment; the header saying when, and the dots' Waiting to Send
        #     sending it now.
        mark = len(guest.seen)
        click(*[v + 13 for v in at("compose", places)])
        lid, lx_, ly_, lwhere = composer("New Message", mark)
        typed("tomas@example.org")
        key("tab"); key("tab"); key("tab")
        typed("Saturday plans")
        key("tab")
        typed("The bridge at nine.")
        mark = len(guest.seen)
        click(*at("later", lwhere), ox=lx_, oy=ly_)
        row = guest.wait_for_line("ui: New Message's menu item Send Tomorrow at 08:00 at ",
                                  "Send's menu", mark)
        rx_, ry_ = (int(v) for v in re.match(r"(\d+),(\d+)", row).groups())
        time.sleep(0.6)
        mark = len(guest.seen)
        click(rx_, ry_, ox=0, oy=0)
        said["later"] = guest.wait_for_line("maild: sending %s in " % lid, "held for tomorrow", mark)
        time.sleep(2)
        mark = len(guest.seen)
        click(*[v + 13 for v in at("dots", places)])
        guest.wait_for_line("mail: dots menu at ", "the dots' menu", mark)
        row = guest.wait_for_line("ui: Mail's menu item Saturday plans at ", "Waiting to Send", mark)
        rx_, ry_ = (int(v) for v in re.match(r"(\d+),(\d+)", row).groups())
        time.sleep(0.6)
        mark = len(guest.seen)
        click(rx_, ry_, ox=0, oy=0)
        row = guest.wait_for_line("ui: Mail's menu item Send Now at ", "Send Now", mark)
        rx_, ry_ = (int(v) for v in re.match(r"(\d+),(\d+)", row).groups())
        time.sleep(0.6)
        mark = len(guest.seen)
        click(rx_, ry_, ox=0, oy=0)
        guest.wait_for("maild: sending %s now" % lid, "Send Now asked", mark)
        said["later_sent"] = guest.wait_for_line("maild: sent %s" % lid, "sent now", mark)

        # 3d. A signature (`docs/mailrework.md` D4c): the account given two,
        #     Home chosen, so a new message starts with it; Work chosen from
        #     the composer's Signature row in its place. Then Send Later...'s
        #     sheet, a day on, and the dots' Don't Send, which opens the
        #     message again to be sent now - Work's signature in it.
        session.put(('use("/Kosmos/Libraries/mailsigs.lua").write("%s", { chosen = "Home", list = {'
                     ' { name = "Home", text = "Lena" },'
                     ' { name = "Work", text = "Lena Moreau\\nNorthbank Studio" } } })\n' % who).encode(),
                    "/Temporary/sigs.lua")
        session.run("/Temporary/sigs.lua")
        mark = len(guest.seen)
        click(*[v + 13 for v in at("compose", places)])
        sid, sx_, sy_, swhere = composer("New Message", mark)
        typed("tomas@example.org")
        key("tab"); key("tab"); key("tab")
        typed("Signature check")
        key("tab")
        typed("See you there.")
        mark = len(guest.seen)
        click(*at("signature", swhere), ox=sx_, oy=sy_)
        line = guest.wait_for_line("mail: composer %s signature menu at " % sid, "the Signature menu", mark)
        m = re.match(r"(\d+),(\d+), rows of (\d+)", line)
        mx_, my_, mrow = (int(v) for v in m.groups())
        time.sleep(0.6)
        mark = len(guest.seen)
        click(mx_ + 24, my_ + 2 + 2 * mrow + mrow // 2, ox=0, oy=0)        # Work, the third
        said["signature"] = guest.wait_for_line("mail: composer %s signature " % sid, "Work chosen", mark)
        time.sleep(0.6)
        mark = len(guest.seen)
        click(*at("later", swhere), ox=sx_, oy=sy_)
        row = guest.wait_for_line("ui: New Message's menu item Send Later\u2026 at ", "Send Later...", mark)
        rx_, ry_ = (int(v) for v in re.match(r"(\d+),(\d+)", row).groups())
        time.sleep(0.6)
        mark = len(guest.seen)
        click(rx_, ry_, ox=0, oy=0)
        sheet_at = guest.wait_for_line("mail: composer %s send later day " % sid, "the Send Later sheet", mark)
        sheet_at = "day " + sheet_at
        time.sleep(0.6)
        mark = len(guest.seen)
        click(*at("day", sheet_at), ox=sx_, oy=sy_)                          # a day on
        said["later_day"] = guest.wait_for_line("mail: composer %s send later day " % sid, "a day on", mark)
        time.sleep(0.6)
        mark = len(guest.seen)
        click(*at("go", sheet_at), ox=sx_, oy=sy_)
        said["later_sheet"] = guest.wait_for_line("maild: sending %s in " % sid, "held for two days on", mark)
        time.sleep(2)
        mark = len(guest.seen)
        click(*[v + 13 for v in at("dots", places)])
        guest.wait_for_line("mail: dots menu at ", "the dots' menu", mark)
        row = guest.wait_for_line("ui: Mail's menu item Signature check at ", "Waiting to Send", mark)
        rx_, ry_ = (int(v) for v in re.match(r"(\d+),(\d+)", row).groups())
        time.sleep(0.6)
        mark = len(guest.seen)
        click(rx_, ry_, ox=0, oy=0)
        row = guest.wait_for_line("ui: Mail's menu item Don't Send at ", "Don't Send", mark)
        rx_, ry_ = (int(v) for v in re.match(r"(\d+),(\d+)", row).groups())
        time.sleep(0.6)
        mark = len(guest.seen)
        click(rx_, ry_, ox=0, oy=0)
        guest.wait_for("maild: unsent %s" % sid, "maild gave it back", mark)
        said["dont_send"] = guest.wait_for_line("mail: composer %s open" % sid, "opened again", mark)
        time.sleep(1)
        mark = len(guest.seen)
        key("ctrl-ret")
        guest.wait_for("maild: sent %s" % sid, "sent now", mark)

        # 4. Nobody there: the server's refusal said, the message kept.
        mark = len(guest.seen)
        click(*[v + 13 for v in at("compose", places)])
        fid, _, _, _ = composer("New Message", mark)
        typed("nobody@refused.example.com")
        key("tab"); key("tab"); key("tab")
        typed("Nowhere")
        mark = len(guest.seen)
        key("ctrl-ret")
        said["refused"] = guest.wait_for_line("maild: not sent %s: " % fid, "the refusal said", mark)
        said["outbox"] = session.run("ls /Home/Mail/Outbox").decode(errors="replace")
        time.sleep(1)
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
    finally:
        seen = window_closed(w, "guest-4.log")

    if w is None:
        print("FAIL: Mail's composer: the machine never came up: %s" % error)
        return 1

    peer, who = w.peer, w.who

    fails = []

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-1200:])

    later_s = re.match(r"(\d+) s", said.get("later", ""))
    if said.get("later") is not None and not (later_s and 8 * 3600 - 60 < int(later_s.group(1)) <= 32 * 3600):
        fails.append("Send Tomorrow at 08:00 was held for %r, not until tomorrow at eight" % said.get("later"))
    if said.get("signature") is not None and not said["signature"].startswith("Work"):
        fails.append("Work's signature was not chosen: %r" % said["signature"])
    later_s = re.match(r"(\d+) s", said.get("later_sheet", ""))
    if said.get("later_sheet") is not None and not (later_s and 32 * 3600 - 60 < int(later_s.group(1)) <= 56 * 3600):
        fails.append("Send Later... a day on was held for %r, not until the day after tomorrow" % said.get("later_sheet"))
    with peer.lock:
        signed = [m_ for m_ in peer.sent if "Signature check" in m_["data"]]
        if said.get("dont_send") is not None and not (
                len(signed) == 1 and "See you there.\r\n\r\nLena Moreau\r\nNorthbank Studio" in signed[0]["data"]):
            fails.append("the signed message did not reach the server once, with Work's signature under "
                         "what was written: %r" % [m_["data"][-300:] for m_ in signed])
    with peer.lock:
        if said.get("later_sent") is not None and not any("Saturday plans" in m["data"] for m in peer.sent):
            fails.append("the message sent later, then sent now, did not reach the server")

    if not said.get("setup", "").startswith(who):
        fails.append("the account was not signed in: %r" % said.get("setup"))

    with peer.lock:
        def sent(subject):
            got = [m for m in peer.sent if ("Subject: " + subject + "\r\n") in m["data"]]
            return got[0] if got else None

        r = sent("Re: Saturday plans")
        if not r:
            fails.append("Reply All did not reach the server: %r" % [m["data"][:200] for m in peer.sent])
        else:
            d = r["data"]
            if sorted(r["to"]) != ["ana@example.com", "priya.nair@example.com", "tomas@example.org"]:
                fails.append("Reply All went to %r, not everyone but Lena" % r["to"])
            for want in ("To: Priya Nair <priya.nair@example.com>, Tom <tomas@example.org>\r\n",
                         "Cc: Ana Ruiz <ana@example.com>\r\n", "In-Reply-To: <four@example.com>\r\n",
                         "References: <one@example.org> <four@example.com>\r\n",
                         "From: Lena Moreau <lena@example.com>\r\n",
                         "\r\n\r\nSee you there.\r\n",
                         "On 9 October 2026, Priya Nair wrote:\r\n> Who's in for Saturday?\r\n"):
                if want not in d:
                    fails.append("the reply lacked %r: %r" % (want, d[:900]))
        if peer.find("Sent", "Re: Saturday plans") is None:
            fails.append("the reply was not kept in Sent")
        p = peer.find("INBOX", "Saturday plans")
        if not p or "\\Answered" not in p["flags"]:
            fails.append("the answered message was not flagged Answered: %r" % (p and p["flags"]))

        n = sent("Lunch")
        if not n:
            fails.append("the new message did not reach the server")
        else:
            if sorted(n["to"]) != ["ana@example.com", "bob@example.net"]:
                fails.append("the new message went to %r" % n["to"])
            if "To: Ana Ruiz <ana@example.com>\r\n" not in n["data"]:
                fails.append("Ana's completed address not in To: %r" % n["data"][:500])
            if "bob@example.net" in n["data"] or "Bcc" in n["data"]:
                fails.append("the Bcc was in the message: %r" % n["data"][:500])
            if "Hello Ana.\r\n" not in n["data"]:
                fails.append("the new message's text: %r" % n["data"][:600])

        w = sent("Draft plans")
        if not w or "Now whole. Half written.\r\n" not in w["data"]:
            fails.append("the draft written on was not sent whole: %r" % (w and w["data"][:600]))
        if peer.find("Drafts", "Draft plans") is not None:
            fails.append("the sent draft's copy stayed in Drafts")

    if "ana@example.com" not in said.get("suggests", ""):
        fails.append("three letters did not suggest Ana: %r" % said.get("suggests"))
    if said.get("draft_flags") != ["\\Draft", "\\Seen"]:
        fails.append("the draft on the server and its flags: %r" % said.get("draft_flags"))
    if said.get("slid") is not False:
        fails.append("New Message pressed and slid off before the release opened a composer")

    order = said.get("close_order", (-1, -1))
    if not (0 <= order[0] < order[1]):
        fails.append("the composer's window did not go before its draft was written: %r" % (order,))
    if not said.get("kept", "").endswith("kept as a draft"):
        fails.append("closing the composer did not keep the draft: %r" % said.get("kept"))
    if "550" not in said.get("refused", "") and "refused" not in said.get("refused", ""):
        fails.append("the server's refusal not said: %r" % said.get("refused"))
    if ".eml" not in said.get("outbox", ""):
        fails.append("the refused message was not kept in the Outbox: %r" % said.get("outbox"))
    if mailpeer.PASSWORD in seen:
        fails.append("the password was printed")
    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    checks = 23

    if fails:
        print("FAIL: %d of %d checks on Mail's composer:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Mail's composer (Reply All to everyone but the account, quoted "
          "and threaded, kept in Sent and the message flagged Answered; a new message with an "
          "address completed from three letters and a Bcc in no header; a draft closed by its "
          "red light, its window gone before it was written, kept on the server, opened from Drafts, sent whole and its copy taken away; "
          "a recipient refused, said, and the message kept in the Outbox)." % checks)
    return 0


# A message carrying a text file, which opens in the Text Editor.
NOTES = ("From: Tom <tomas@example.org>\r\n"
         "To: lena@example.com\r\n"
         "Subject: The notes\r\n"
         "Date: Fri, 9 Oct 2026 08:00:00 +0000\r\n"
         "Message-ID: <notes@example.org>\r\n"
         "MIME-Version: 1.0\r\n"
         "Content-Type: multipart/mixed; boundary=n\r\n"
         "\r\n"
         "--n\r\nContent-Type: text/plain\r\n\r\nThe notes, attached.\r\n"
         "--n\r\nContent-Type: text/plain; name=\"notes.txt\"\r\n"
         "Content-Disposition: attachment; filename=\"notes.txt\"\r\n\r\n"
         "Bring the map.\r\n--n--\r\n").encode()


def part5(image):
    """Attachments (M7): a message's file saved through the Save window,
    whole; a text file opened in the Text Editor; a file attached with the
    paperclip and the Open window and sent, arriving byte for byte; and
    Forward carrying the message's own file."""
    import email
    import re
    import time
    from email import policy

    said, error, w = {}, None, None

    try:
        w = mail_window(image, [NOTES], 4, said,
                        extra=["-fw_cfg", "name=opt/kosmos/cliptest,string=1"])
        guest, session = w.guest, w.session
        at, click, typed, key, composer = w.at, w.click, w.typed, w.key, w.composer
        places, lx, ly, rh = w.places, w.lx, w.ly, w.rh

        def menu_item(n, mark):
            line = guest.wait_for_line("mail: attachment menu at ", "the attachment's menu", mark)
            m = re.match(r"(\d+),(\d+), (\d+) wide, rows of (\d+)", line)
            mx, my, _, row = (int(v) for v in m.groups())
            time.sleep(0.6)
            click(mx + 24, my + 2 + (n - 1) * row + row // 2, ox=0, oy=0)

        # 1. The photos, second: its file saved into Downloads, whole.
        mark = len(guest.seen)
        click(lx + 100, ly + rh + rh // 2)
        guest.wait_for_line("mail: showing ", "the photos shown", mark)
        chip = guest.wait_for_line("mail: attachments ", "its file's chip", mark)
        time.sleep(1)
        click(*at("at", chip))
        menu_item(2, mark)                       # Save...
        guest.wait_for_line("panel: save at ", "the Save window", mark)
        time.sleep(1.5)
        key("ret")                               # its own name, in Downloads
        said["saved"] = guest.wait_for_line("mail: saved photos.bin to ", "the file saved", mark)
        said["downloads"] = session.run("ls /Home/Downloads").decode(errors="replace")
        said["chip_menu"] = session.run("automate controls Mail").decode(errors="replace")

        # 2. The notes, first: its text file opened in the Text Editor.
        mark = len(guest.seen)
        click(lx + 100, ly + rh // 2)
        guest.wait_for_line("mail: showing ", "the notes shown", mark)
        chip = guest.wait_for_line("mail: attachments ", "its file's chip", mark)
        time.sleep(1)
        click(*at("at", chip))
        menu_item(1, mark)                       # Open
        said["opened"] = guest.wait_for_line("mail: opening notes.txt with ", "the notes opened", mark)
        said["editor"] = guest.wait_for_line("wm: window ", "a window for the notes", mark)
        time.sleep(2)

        # 3. A new message with a file from Documents, by the paperclip.
        session.run("cp /Home/Downloads/photos.bin /Home/Documents/photos.bin")
        mark = len(guest.seen)
        click(*[v + 13 for v in at("compose", places)])
        cid, cx, cy, where = composer("New Message", mark)
        typed("ana@example.com,")
        key("tab"); key("tab"); key("tab")
        typed("With the photos")
        key("tab")
        typed("Here.")
        mark = len(guest.seen)
        click(*at("attach", where), ox=cx, oy=cy)
        guest.wait_for_line("panel: open at ", "the Open window", mark)
        time.sleep(1.5)
        key("ret")                               # the one file there
        said["attached"] = guest.wait_for_line("mail: composer %s attached " % cid, "the file attached", mark)

        # Another, copied as Tracker copies it and pasted by the key.
        session.put(b'''fs.write("/Home/Documents/pasted.txt", "pasted\\n")
use("/Kosmos/Libraries/wmproto.lua").copy_kinds{ files = "/Home/Documents/pasted.txt" }''', "/Temporary/copy.lua")
        session.run("/Temporary/copy.lua")
        mark = len(guest.seen)
        key("ctrl-v")
        said["pasted"] = guest.wait_for_line("mail: composer %s attached " % cid, "the copied file attached", mark)

        # And a picture, copied with no file.
        session.put(b'''local s = gfx.surface{ w = 40, h = 30 }
s:fill(0, 0, 40, 30, 0xff0ac83c)
use("/Kosmos/Libraries/wmproto.lua").copy_kinds{ picture = s }''', "/Temporary/copy.lua")
        session.run("/Temporary/copy.lua")
        mark = len(guest.seen)
        key("ctrl-v")
        guest.wait_for_line("mail: composer %s attached Pasted Picture.png" % cid, "the copied picture attached", mark)
        time.sleep(1.5)
        import kosmos_vnc as V
        w_, h_, rgb_ = w.R.parse_ppm(guest.screendump())
        rows_ = [rgb_[((y * w_) + cx) * 3:((y * w_) + cx + 680) * 3] for y in range(cy, min(h_, cy + 560))]
        V.png(os.path.join(ROOT, "build", "mail", "composer-files.png"), 680, len(rows_), b"".join(rows_))
        mark = len(guest.seen)
        key("ctrl-ret")
        guest.wait_for("maild: sent %s" % cid, "the photos sent")

        # 4. Forward the photos: its file goes with it.
        mark = len(guest.seen)
        click(lx + 100, ly + rh + rh // 2)
        guest.wait_for_line("mail: showing ", "the photos again", mark)
        mark = len(guest.seen)
        click(*[v + 13 for v in at("forward", places)])
        fid, _, _, _ = composer("Forward", mark)
        said["carried"] = guest.wait_for_line("mail: composer %s attached " % fid, "its file carried", mark)
        typed("bob@example.net,")
        mark = len(guest.seen)
        key("ctrl-ret")
        guest.wait_for("maild: sent %s" % fid, "the forward sent")
        time.sleep(1)

        # 5. **Save as PDF** (D2), last - the paperclip takes Documents' one
        # file above - from the photos' menu: the Save window at
        # Documents, the message's subject its name, Return.
        session.put(PRESS.encode(), "/Temporary/press.lua")
        mark = len(guest.seen)
        # The press is answered once the Save window closes, so it is sent
        # and its answer read after Return.
        session.sock.sendall("/Temporary/press.lua press|menu/message/Save as PDF\u2026\r\n".encode())
        guest.wait_for_line("panel: save at ", "the Save window for the PDF", mark)
        time.sleep(1.5)
        key("ret")
        said["pdf"] = guest.wait_for_line("mail: saved as PDF to ", "the PDF written", mark)
        said["pdf_press"] = session.until_prompt().decode(errors="replace")
        said["documents"] = session.run("ls /Home/Documents").decode(errors="replace")
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
    finally:
        seen = window_closed(w, "guest-5.log")

    if w is None:
        print("FAIL: Mail's attachments: the machine never came up: %s" % error)
        return 1

    fails = []

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-1200:])

    if not said.get("saved", "").endswith("/Home/Downloads/photos.bin: %d bytes" % len(mailpeer.BIG)):
        fails.append("the photos' file not saved whole into Downloads: %r" % said.get("saved"))
    if "photos.bin" not in said.get("downloads", ""):
        fails.append("Downloads did not hold the file: %r" % said.get("downloads"))
    if "menu/photos.bin/Open" not in said.get("chip_menu", ""):
        fails.append("the attachment's menu is not published: %r" % said.get("chip_menu", "")[:400])
    if not re.search(r"/Home/Documents/[^:]*\.pdf: [1-9]\d* pages, \d+ bytes", said.get("pdf", "")) \
            or ".pdf" not in said.get("documents", ""):
        fails.append("Save as PDF did not write the message into Documents: %r, pressed %r, holds %r"
                     % (said.get("pdf"), said.get("pdf_press"), said.get("documents")))
    if not said.get("opened", "").startswith("texteditor"):
        fails.append("the notes did not open in the Text Editor: %r" % said.get("opened"))
    if not said.get("attached", "").startswith("photos.bin, %d bytes" % len(mailpeer.BIG)):
        fails.append("the paperclip did not attach the file: %r" % said.get("attached"))
    if not said.get("pasted", "").startswith("pasted.txt, 7 bytes"):
        fails.append("Control-V did not attach the copied file: %r" % said.get("pasted"))
    if not said.get("carried", "").startswith("photos.bin, %d bytes" % len(mailpeer.BIG)):
        fails.append("Forward did not carry the message's file: %r" % said.get("carried"))

    def carried(subject):
        with w.peer.lock:
            got = [m for m in w.peer.sent if ("Subject: " + subject + "\r\n") in m["data"]]
        if not got:
            return None, None
        msg = email.message_from_string(got[0]["data"], policy=policy.default)
        files = [(p.get_filename(), p.get_content()) for p in msg.iter_attachments()]
        return msg, files

    msg, files = carried("With the photos")
    if not msg:
        fails.append("the message with the photos did not reach the server")
    elif [n for n, _ in files] != ["photos.bin", "pasted.txt", "Pasted Picture.png"] \
            or files[0][1] != mailpeer.BIG or files[1][1] != "pasted\n" \
            or files[2][1][:8] != b"\x89PNG\r\n\x1a\n" or files[2][1][16:24] != bytes([0, 0, 0, 40, 0, 0, 0, 30]):
        fails.append("the photos did not arrive byte for byte: %r" % [(n, len(b)) for n, b in (files or [])])
    elif "Here." not in msg.get_body(("plain",)).get_content():
        fails.append("the text beside the file was lost")

    msg, files = carried("Fwd: The photos")
    if not msg or files != [("photos.bin", mailpeer.BIG)]:
        fails.append("the forward did not carry the photos whole: %r"
                     % [(n, len(b)) for n, b in (files or [])])

    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    checks = 10

    if fails:
        print("FAIL: %d of %d checks on Mail's attachments:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Mail's attachments (a message's file saved through the Save "
          "window into Downloads, whole; the message saved as a PDF into Documents; a text file opened in the Text Editor; a file attached "
          "with the paperclip and the Open window, sent and arriving byte for byte beside its "
          "text; Forward carrying the message's own file)." % checks)
    return 0


# A second account's mail (M8): Sam's, at another server on this Mac.
SAM = "sam@example.org"
PAT = "pat@example.net"
QUARTER = ("From: Priya Nair <priya.nair@example.com>\r\n"
           "To: Sam Ortiz <sam@example.org>\r\n"
           "Subject: Quarterly numbers\r\n"
           "Date: Fri, 9 Oct 2026 11:00:00 +0000\r\n"
           "Message-ID: <quarter@example.com>\r\n"
           "Content-Type: text/plain; charset=utf-8\r\n"
           "\r\n"
           "Sam, the spreadsheet is attached to the shared folder.\r\n").encode()
LUNCH = ("From: Ana Ruiz <ana@example.com>\r\n"
         "To: Sam Ortiz <sam@example.org>\r\n"
         "Subject: Team lunch\r\n"
         "Date: Thu, 8 Oct 2026 12:00:00 +0000\r\n"
         "Message-ID: <lunch@example.com>\r\n"
         "Content-Type: text/plain; charset=utf-8\r\n"
         "\r\n"
         "Thursday at one.\r\n").encode()


def add_account_row(guest, since):
    """Where the kit put Add Account in Mail's ⋮ (`window:open_app_menu`)."""
    import re

    line = guest.wait_for_line("menu item Add Account", "Add Account in the dots' menu", since)
    m = re.search(r" at (\d+),(\d+)", line)
    return int(m.group(1)), int(m.group(2))


def part6(image):
    """Several accounts (M8): a second added, All Inboxes over both, Flagged
    over every mailbox, a search in a message's words, here and in all mail,
    a reply from All Inboxes sent from the account it came to, and a new
    message whose From was chosen."""
    import re
    import time

    said, error, w, sam, pat = {}, None, None, None, None

    try:
        w = mail_window(image, [], 3, said)
        guest, session, R = w.guest, w.session, w.R
        at, click, typed, key, composer = w.at, w.click, w.typed, w.key, w.composer
        places, lx, ly, rh = w.places, w.lx, w.ly, w.rh

        # Sam's server: two messages of its own, one flagged.
        sam = mailpeer.Peer(w.peer.work, "good.pem", "server.key", user=SAM)
        sam.idle_delivers = False
        sam.boxes["INBOX"].messages = []
        sam.deliver("INBOX", LUNCH)
        sam.deliver("INBOX", QUARTER, flags=("\\Flagged",))
        sam_imap, sam_smtp = sam.start()

        # The second account, from the dots' Add Account.
        mark = len(guest.seen)
        click(*[v + 13 for v in at("dots", places)])
        line = guest.wait_for_line("mail: dots menu at ", "the dots' menu", mark)
        # Add Account is the Account group's, where the kit says it is
        # (`window:open_app_menu`), now that ⋮ is grouped (`hig.md` 4.2).
        ax, ay = add_account_row(guest, mark)
        time.sleep(0.6)
        click(ax, ay, ox=0, oy=0)                                # Add Account...
        sheet = guest.wait_for_line("mail: sheet ", "Add Account", mark)
        said["sam"] = add_account(w, sheet, "Sam Ortiz", SAM, mailpeer.PASSWORD, sam_imap, sam_smtp)
        guest.wait_for("maild: %s: 2 messages kept" % SAM, "Sam's Inbox kept")
        time.sleep(2)
        guest._read_available()
        side = re.findall(r"mail: side ([^\n]*)", guest.seen)[-1]
        said["side"] = side

        # All Inboxes: both accounts' Inbox, newest first.
        mark = len(guest.seen)
        click(*at("inboxes", side))
        said["all"] = guest.wait_for_line("mail: opened All Inboxes, ", "All Inboxes", mark)
        said["first"] = guest.wait_for_line("mail: showing ", "the newest of all", mark)

        # Flagged, over every mailbox.
        mark = len(guest.seen)
        click(*at("flagged", side))
        said["flagged"] = guest.wait_for_line("mail: opened Flagged, ", "Flagged", mark)

        # A search in Lena's Inbox for a word inside Sam's message: nothing,
        # then All - every mailbox - finds it.
        mark = len(guest.seen)
        click(*at("inbox", side))
        guest.wait_for_line("mail: opened INBOX of ", "Lena's Inbox", mark)
        time.sleep(1)
        search = re.findall(r"mail: search at ([^\n]*)", guest.seen)[-1]
        click(*at("at", "at " + search))
        typed("spreadsheet")
        time.sleep(1)
        guest._read_available()
        said["here"] = re.findall(r"mail: (\d+) shown for \"spreadsheet\"", guest.seen[mark:])[-1:]
        mark = len(guest.seen)
        click(*at("all", search))
        said["everywhere"] = guest.wait_for_line("mail: searching all mail, ", "All pressed", mark)
        # An Escape alone is answered when it is pressed, not when the next
        # key comes (`keys.lua`); it waited once, and closed Add Account.
        mark = len(guest.seen)
        key("esc")
        said["esc"] = guest.wait_for_line("mail: search left", "the search's Escape", mark) is not None

        # A reply from All Inboxes to Sam's message goes from Sam, by Sam's
        # server.
        mark = len(guest.seen)
        click(*at("inboxes", side))
        guest.wait_for_line("mail: showing ", "All Inboxes again", mark)
        mark = len(guest.seen)
        click(*[v + 13 for v in at("reply", places)])
        rid, _, _, _ = composer("Reply", mark)
        typed("Thanks.")
        key("ctrl-ret")
        guest.wait_for("maild: sent %s" % rid, "the reply sent")

        # A new message, its From chosen: Lena's.
        mark = len(guest.seen)
        click(*[v + 13 for v in at("compose", places)])
        nid, nx, ny, where = composer("New Message", mark)
        click(200, 46 + 19, ox=nx, oy=ny)                       # the From row
        line = guest.wait_for_line("mail: composer %s from menu at " % nid, "the From menu", mark)
        m = re.match(r"(\d+),(\d+), rows of (\d+)", line)
        fx, fy, frow = (int(v) for v in m.groups())
        time.sleep(0.6)
        click(fx + 24, fy + 2 + frow // 2, ox=0, oy=0)          # lena@example.com, the first
        said["from"] = "mail: composer %s from %s" % (nid, mailpeer.USER) in guest.seen[mark:] or \
            guest.wait_for_line("mail: composer %s from %s" % (nid, mailpeer.USER), "From chosen", mark) is not None
        where = re.findall(r"mail: composer %s places ([^\n]*)" % nid, guest.seen)[-1]
        click(*at("to", where), ox=nx, oy=ny)
        mark = len(guest.seen)
        typed("ana")
        guest.wait_for_line("mail: composer suggests ana@example.com", "a suggestion", mark)
        key("esc")
        said["esc_composer"] = guest.wait_for_line("mail: composer %s suggestions put away" % nid,
                                                   "the composer's Escape", mark) is not None
        typed("@example.com,")
        click(*at("subject", where), ox=nx, oy=ny)
        typed("From Lena")
        key("ctrl-ret")
        guest.wait_for("maild: sent %s" % nid, "the new one sent")
        time.sleep(1)

        # A third account, POP3's: Add Account's third choice, its mail
        # fetched and kept here.
        pat = mailpeer.Peer(w.peer.work, "good.pem", "server.key", user=PAT)
        pat.boxes["INBOX"].messages = []
        pat.deliver("INBOX", LUNCH)
        _, pat_smtp = pat.start()
        pat_pop, _ = pat.start_pop()
        mark = len(guest.seen)
        click(*[v + 13 for v in at("dots", places)])
        line = guest.wait_for_line("mail: dots menu at ", "the dots' menu again", mark)
        # Add Account is the Account group's, where the kit says it is
        # (`window:open_app_menu`), now that ⋮ is grouped (`hig.md` 4.2).
        ax, ay = add_account_row(guest, mark)
        time.sleep(0.6)
        click(ax, ay, ox=0, oy=0)                                # Add Account...
        sheet = guest.wait_for_line("mail: sheet ", "Add Account again", mark)
        said["pat"] = add_account(w, sheet, "Pat Lee", PAT, mailpeer.PASSWORD, pat_pop, pat_smtp,
                                  kind="pop3")
        guest.wait_for("maild: %s: 1 messages kept" % PAT, "Pat's Inbox kept")
        said["pat_kept"] = True
        said["pat_logins"] = list(pat.pop_logins)

        # An account already kept, added again and Cancelled: it stays, mail
        # and all - a Cancel took Diego's Gmail on the M700, 9 October.
        mark = len(guest.seen)
        click(*[v + 13 for v in at("dots", places)])
        line = guest.wait_for_line("mail: dots menu at ", "the dots' menu a third time", mark)
        # Add Account is the Account group's, where the kit says it is
        # (`window:open_app_menu`), now that ⋮ is grouped (`hig.md` 4.2).
        ax, ay = add_account_row(guest, mark)
        time.sleep(0.6)
        click(ax, ay, ox=0, oy=0)                                # Add Account...
        sheet = guest.wait_for_line("mail: sheet ", "Add Account a third time", mark)
        mark = len(guest.seen)
        click(*at("imap", sheet))
        sheet = guest.wait_for_line("mail: sheet ", "the IMAP fields again", mark)
        click(*at("field1", sheet))
        typed("Lena"); key("tab")
        typed(mailpeer.USER); key("tab")
        typed("not-the-password"); key("tab")
        for _ in range(24): guest.sendkey("backspace")
        typed("10.0.2.2"); key("tab")
        for _ in range(6): guest.sendkey("backspace")
        typed(str(w.peer.imap_port))
        guest.sendkey("ret")
        guest.wait_for_line("mail: signing in %s" % mailpeer.USER, "Lena signing in again", mark)
        key("esc")
        deadline = time.time() + 30
        while time.time() < deadline and not re.search(r"mail: (kept as it was|not kept) ", guest.seen[mark:]):
            time.sleep(0.3)
            guest._read_available()
        said["again"] = (re.findall(r"mail: kept as it was ([^\n]*)", guest.seen[mark:]) or [""])[-1]
        # The wrong password went to maild as a candidate (D5b) and was
        # refused there: the keyring's, the right one, was never replaced.
        deadline = time.time() + 30
        while time.time() < deadline and "maild: %s: the new password " % mailpeer.USER not in guest.seen[mark:]:
            time.sleep(0.3)
            guest._read_available()
        said["candidate"] = (re.findall(r"maild: %s: the new password ([^\r\n]*)" % re.escape(mailpeer.USER),
                                        guest.seen[mark:]) or [""])[-1]
        time.sleep(1)
        said["lena_kept"] = session.run("ls /Home/Mail/%s" % mailpeer.USER).decode(errors="replace")

        # Sam's password changed at the server: a red dot beside Sam's name,
        # which says why when pressed. It is in the row above Sam's Inbox.
        sam.password = "another"
        sam.drop()
        guest._read_available()
        side = re.findall(r"mail: side ([^\n]*)", guest.seen)[-1]
        y = int(re.findall(r"\binbox \d+,(\d+)", side)[-1]) - 27
        mark = len(guest.seen)
        deadline = time.time() + 90
        while time.time() < deadline and "said_dot" not in said:
            click(207, y)
            time.sleep(1.5)
            guest._read_available()
            m = re.search(r"mail: %s is not well: ([^\r\n]*)" % re.escape(SAM), guest.seen[mark:])
            if m:
                said["said_dot"] = m.group(1)
        import kosmos_vnc as V
        w_, h_, rgb_ = w.R.parse_ppm(guest.screendump())
        V.png(os.path.join(ROOT, "build", "mail", "accounts.png"), w_, h_, rgb_)
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
    finally:
        seen = window_closed(w, "guest-6.log")
        if sam:
            sam.stop()
        if pat:
            pat.stop()

    if w is None:
        print("FAIL: Mail's accounts: the machine never came up: %s" % error)
        return 1

    fails = []

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-1200:])
    if not said.get("sam", "").startswith(SAM):
        fails.append("the second account was not added: %r" % said.get("sam"))
    if not re.search(r"\binboxes \d+,\d+ flagged \d+,\d+", said.get("side", "")):
        fails.append("All Inboxes and Flagged not first in the sidebar: %r" % said.get("side"))
    if not said.get("all", "").startswith("5 messages"):
        fails.append("All Inboxes did not hold both accounts' five: %r" % said.get("all"))
    if "Quarterly numbers" not in said.get("first", ""):
        fails.append("All Inboxes' newest was not Sam's, the newest of all: %r" % said.get("first"))
    if not said.get("flagged", "").startswith("1 messages"):
        fails.append("Flagged did not hold the one flagged message: %r" % said.get("flagged"))
    if said.get("here") != ["0"]:
        fails.append("a word in Sam's message was found in Lena's Inbox: %r" % said.get("here"))
    if not said.get("everywhere", "").startswith("1 shown"):
        fails.append("All did not find the word in Sam's message: %r" % said.get("everywhere"))
    if said.get("from") is not True:
        fails.append("the From menu did not choose Lena: %r" % said.get("from"))

    with sam.lock:
        r = [m for m in sam.sent if "Subject: Re: Quarterly numbers\r\n" in m["data"]]
    if not r or "From: Sam Ortiz <sam@example.org>\r\n" not in r[0]["data"]:
        fails.append("the reply from All Inboxes did not go from Sam by Sam's server")
    with w.peer.lock:
        n = [m for m in w.peer.sent if "Subject: From Lena\r\n" in m["data"]]
    if not n or "From: Lena Moreau <lena@example.com>\r\n" not in n[0]["data"]:
        fails.append("the message whose From was chosen did not go from Lena by Lena's server")
    if not said.get("candidate", "").startswith("did not work; keeping the old one"):
        fails.append("a kept account's wrong password, typed again in Add Account, was not refused "
                     "with the right one kept: %r" % said.get("candidate"))
    if not said.get("again", "").startswith(mailpeer.USER) or "account" not in said.get("lena_kept", "") \
            or "INBOX" not in said.get("lena_kept", ""):
        fails.append("an account kept, added again and Cancelled, was not kept: %r, %r"
                     % (said.get("again"), said.get("lena_kept", "")[-300:]))
    if not said.get("said_dot"):
        fails.append("the dot of an account refused by its server did not say why")
    if not (said.get("esc") and said.get("esc_composer")):
        fails.append("an Escape alone waited for the next key: search %r, composer %r"
                     % (said.get("esc"), said.get("esc_composer")))
    if not said.get("pat", "").startswith(PAT) or not said.get("pat_kept"):
        fails.append("a POP3 account added from Add Account was not signed in and kept: %r"
                     % (said.get("pat"),))
    if not any(ok and secure for _, ok, secure in said.get("pat_logins", [])):
        fails.append("the POP3 account did not sign in over TLS: %r" % said.get("pat_logins"))
    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    checks = 18

    if fails:
        print("FAIL: %d of %d checks on Mail's accounts:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Mail's accounts (a second account added; All Inboxes and Flagged "
          "first, over both; a word inside a message found only with All; a reply from All "
          "Inboxes sent from the account it came to; a new message's From chosen; a third, "
          "POP3, added from Add Account and kept; an Escape alone answered at once; an account "
          "added again with a wrong password and Cancelled, kept, the wrong password refused and the "
          "right one kept)." % checks)
    return 0


# POP3 (`docs/mail.md`, *POP3*): `pop3.lua` against the peer's maildrop, and
# then `maild` keeping a POP3 account.
POPCHECK = r"""
local pop3 = use("/Kosmos/Libraries/pop3.lua")
local regions = use("/Kosmos/Libraries/regions.lua")
local mail = use("/Kosmos/Kits/mail")

local der = fs.read("/Home/Library/maild/ca.der")
local function where(port, tls, password)
  return { host = "10.0.2.2", port = port, tls = tls, name = "kosmos-test.local",
           anchors = { der }, user = "USER", password = password or "PASSWORD" }
end

local function say(...) print("M " .. table.concat({ ... }, " ")) end

local function run()
  local s, why = pop3.open(where(PORTTLS, true))
  if not s then return say("open", "failed", why) end

  local caps, cwhy = s:wait(s.ready)
  say("ready", tostring(caps ~= nil), caps and tostring(caps.UIDL ~= nil) or tostring(cwhy))

  local w = pop3.open(where(PORTTLS, true, "not-it"))
  local _, wwhy = w:wait(w.ready)
  say("refused", tostring(wwhy))

  -- Plain, on a port that is not 110: STLS before the password.
  local p = pop3.open(where(PORTPLAIN, false))
  local pcaps, pwhy = p:wait(p.ready)
  say("stls", tostring(pcaps ~= nil), tostring(p.stream.tls ~= nil), tostring(pwhy))
  if pcaps then p:wait(p:quit()) end

  local list = s:wait(s:list()) or {}
  local ids = {}
  for _, m in ipairs(list) do ids[#ids + 1] = m.n .. "=" .. m.id end
  say("list", table.concat(ids, ","))

  local got, fwhy = s:wait(s:fetch(1, "/Home/p1.eml", list[1] and list[1].size))
  local r, size = regions.read_whole("/Home/p1.eml")
  local m = r and mail.parse(r.at, size)
  say("fetch1", tostring(got and got.bytes), tostring(m and m:header("subject")) or tostring(fwhy))
  regions.free(r)

  -- 420 KB, which the server counted short: the region grows.
  local big, bwhy = s:wait(s:fetch(3, "/Home/p3.eml", list[3] and list[3].size), 60)
  local r3, size3 = regions.read_whole("/Home/p3.eml")
  local m3 = r3 and mail.parse(r3.at, size3)
  local part
  for _, q in ipairs(m3 and m3:parts() or {}) do
    if q.name == "photos.bin" then part = q end
  end
  if part then
    local out = regions.make(part.bound)
    local n = m3:part_into(part.id, out.at, out.size)
    local head = sys.region_read(out.cap, 0, 4)
    local tail = sys.region_read(out.cap, n - 4, 4)
    say("fetch3", tostring(big and big.bytes), tostring(size3), tostring(n),
        (head:gsub(".", function(c) return ("%02x"):format(c:byte()) end)),
        (tail:gsub(".", function(c) return ("%02x"):format(c:byte()) end)))
    regions.free(out)
  else
    say("fetch3", "no attachment", tostring(bwhy))
  end
  regions.free(r3)

  -- Lines that begin with a dot, as they were written.
  local dots = s:wait(s:fetch(4, "/Home/p4.eml", list[4] and list[4].size))
  local text = fs.read("/Home/p4.eml") or ""
  say("dots", tostring(dots and dots.bytes),
      tostring(text:find("\r\n.a line that begins with a dot\r\n..two\r\n", 1, true) ~= nil))

  local d, dwhy = s:wait(s:delete(2))
  local q, qwhy = s:wait(s:quit())
  -- The server hangs up after it has answered.
  for _ = 1, 100 do
    if s.broken then break end
    s:step()
    sys.sleep(5)
  end
  say("quit", tostring(dwhy == nil), tostring(qwhy == nil), tostring(s.broken))
end

local ok, err = pcall(run)
if not ok then say("error", tostring(err)) end
print("POPCHECK" .. " END")
"""

POP_SETUP = r"""
local files = use("/Kosmos/Libraries/files.lua")
files.make_folder("/Home/Mail/USER")
local ok, why = fs.write("/Home/Mail/USER/account", {
  address = "USER", name = "Lena Moreau", kind = "pop3",
  pop3 = { host = "10.0.2.2", port = PORTTLS },
  smtp = { host = "10.0.2.2", port = SMTP },
  certificate = "/Home/Library/maild/ca.der", tls_name = "kosmos-test.local" })
print("SETUP " .. tostring(ok) .. " " .. tostring(why) .. " DONE")
"""

POP_LOOK = r"""
for _, box in ipairs({ "INBOX", "Sent" }) do
  local dir = "/Home/Mail/USER/" .. box
  local names = {}
  for _, n in ipairs(fs.list(dir) or {}) do
    if n:match("%.eml$") then names[#names + 1] = n end
  end
  table.sort(names)
  for _, n in ipairs(names) do
    local a = fs.getattr(dir .. "/" .. n) or {}
    print(("L %s/%s|%s|%s|%s"):format(box, n, tostring(a.from), tostring(a.subject), tostring(a.seen)))
  end
end
local boxes = fs.read("/Home/Mail/USER/mailboxes") or {}
local uses = {}
for _, b in ipairs(boxes) do uses[#uses + 1] = b.title .. "=" .. tostring(b.use) end
print("B " .. table.concat(uses, ","))
local st = fs.send("/Running/maild", { type = "status" }) or {}
local a = (st.accounts or {})[1] or {}
print(("S %s %s %s %s"):format(tostring(st.ok), tostring(a.state), tostring(a.messages),
      tostring(a.unseen)))
print("LOOK" .. " END")
"""

# The second message kept here - the server's third - deleted from the window.
POP_DELETE = ('local r = fs.send("/Running/maild", { type = "delete", account = "USER", '
              'mailbox = "INBOX", uids = { 2 } })\nprint("DELETE " .. tostring(r and r.ok))\n')

POP_SEND = r"""
local files = use("/Kosmos/Libraries/files.lua")
files.make_folder("/Home/Mail/Outbox")
fs.write("/Home/Mail/Outbox/pop1.eml", "From: Lena Moreau <USER>\r\nTo: bob@example.net\r\n" ..
         "Subject: Sent by POP3's account\r\nDate: Fri, 9 Oct 2026 10:00:00 +0000\r\n\r\nHello, Bob.\r\n")
fs.write("/Home/Mail/Outbox/pop1.send", { account = "USER", rcpt = { "bob@example.net" },
                                          subject = "Sent by POP3's account" })
local r = fs.send("/Running/maild", { type = "send", name = "pop1" })
print("SEND " .. tostring(r and r.ok))
"""

DOTS = ("From: Ana Ruiz <ana@example.com>\r\nTo: lena@example.com\r\nSubject: Dots\r\n"
        "Date: Thu, 8 Oct 2026 09:00:00 +0000\r\n\r\n"
        ".a line that begins with a dot\r\n..two\r\nthe end\r\n").encode()


def part7(image):
    """POP3: `pop3.lua` signed in over TLS and by STLS, a wrong password
    refused, the maildrop listed by unique id, a message fetched and read,
    420 KB whose size the server said short, lines that begin with a dot, a
    deletion that takes at QUIT; then `maild` keeping a POP3 account - its
    Inbox fetched, a new message found at the next look and said, one
    deleted here deleted there, and what it sends kept in its Sent."""
    work, peer, imap_port, smtp_port = setup()
    peer.deliver("INBOX", DOTS)
    pop_port, plain_port = peer.start_pop()

    def popfill(text):
        return (fill(text, imap_port, smtp_port).replace("PORTPLAIN", str(plain_port))
                .replace("PORTTLS", str(pop_port)))

    guest, R = boot(image, work, {"popcheck.lua": popfill(POPCHECK),
                                  "setup.lua": popfill(POP_SETUP), "look.lua": popfill(POP_LOOK),
                                  "sync.lua": SYNC, "delete.lua": popfill(POP_DELETE),
                                  "send.lua": popfill(POP_SEND)})
    who = mailpeer.USER
    said, looks, error = "", [], None

    def look():
        mark = len(guest.seen)
        guest.type("/Home/look.lua")
        guest.wait_for_line("LOOK END", "a look at what maild kept", since=mark)
        looks.append(guest.seen[mark:].replace("\r", ""))

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")
        mark = len(guest.seen)
        guest.type("/Home/popcheck.lua")
        guest.wait_for_line("POPCHECK END", "the POP3 check", since=mark)

        mark = len(guest.seen)
        guest.type("/Home/setup.lua")
        guest.wait_for_line("DONE", "the account written", since=mark)
        mark = len(guest.seen)
        guest.type("mailpass keep pop3://10.0.2.2:%d %s %s" % (pop_port, who, mailpeer.PASSWORD))
        guest.wait_for_line("mailpass: kept", "the password kept", since=mark)

        guest.type("maild &")
        guest.wait_for("maild: %s: 3 messages kept, 3 unseen" % who, "the POP3 Inbox kept")
        look()

        # Delivered on the server; found at the look the window asks for.
        peer.deliver("INBOX", mailpeer.ARRIVING)
        mark = len(guest.seen)
        guest.type("/Home/sync.lua")
        guest.wait_for_line("maild: %s: INBOX: 1 new, 0 deleted on the server" % who,
                            "the arrival fetched", since=mark)
        guest.wait_for('"Bob" from /Kosmos/Programs/maild.lua', "the arrival said")

        mark = len(guest.seen)
        guest.type("/Home/delete.lua")
        guest.wait_for_line("maild: %s: INBOX: 0 new, 1 deleted on the server" % who,
                            "a message deleted there", since=mark)

        mark = len(guest.seen)
        guest.type("/Home/send.lua")
        guest.wait_for_line("maild: sent pop1", "a message sent", since=mark)
        guest.wait_for_line("SEND", "the send asked", since=mark)
        look()
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
    finally:
        said = guest.seen.replace("\r", "")
        guest.close()
        peer.stop()

    lines = said_lines(said)
    fails = []

    def expect(name, want, what):
        got = lines.get(name)

        if got != want:
            fails.append("%s: said %r, not %r" % (what, got, want))

    if error:
        fails.append("the machine stopped: " + error + " ... " + said[-800:])

    if "error" in lines:
        fails.append("the check raised: " + lines["error"])

    expect("ready", "true true", "signed in over TLS, and UIDL offered")

    if "[AUTH]" not in lines.get("refused", ""):
        fails.append("a wrong password was not refused in the server's words: %r"
                     % lines.get("refused"))

    expect("stls", "true true nil", "signed in on a plain port after STLS")
    expect("list", "1=uid-1,2=uid-2,3=uid-3,4=uid-4", "the maildrop by unique id")
    expect("fetch1", "%d Café on Saturday" % len(mailpeer.SEED[0]),
           "a message fetched and its subject read by the Mail Kit")

    m3, big = len(mailpeer.SEED[2]), mailpeer.BIG
    expect("fetch3", "%d %d %d %s %s" % (m3, m3, len(big), big[:4].hex(), big[-4:].hex()),
           "420 KB, counted short by the server, fetched whole")
    expect("dots", "%d true" % len(DOTS), "lines that begin with a dot, as written")
    expect("quit", "true true signed out", "a deletion, and QUIT")

    pops = [l for l in peer.pop_logins]

    if not any(ok and secure for _, ok, secure in pops) or any(not secure for _, _, secure in pops):
        fails.append("a password went to the server other than over TLS: %r" % pops)

    def rows(text):
        return [l[2:].split("|") for l in text.splitlines() if l.startswith("L ")]

    def mark_of(text, m):
        return next((l[2:] for l in text.splitlines() if l.startswith(m + " ")), None)

    first = looks[0] if looks else ""

    if [r[0] for r in rows(first)] != ["INBOX/1.eml", "INBOX/2.eml", "INBOX/3.eml"]:
        fails.append("the POP3 Inbox kept as files: %r" % rows(first))
    elif rows(first)[0][1:3] != ["Tomás Ferreira", "Café on Saturday"]:
        fails.append("a POP3 message's facts as attributes: %r" % rows(first)[0])

    if mark_of(first, "B") != "INBOX=inbox,Sent=sent":
        fails.append("a POP3 account's two folders: %r" % mark_of(first, "B"))

    if mark_of(first, "S") != "true idle 3 3":
        fails.append("/Running/maild's status for a POP3 account: %r" % mark_of(first, "S"))

    second = looks[1] if len(looks) > 1 else ""
    r2 = rows(second)

    if [r[0] for r in r2] != ["INBOX/1.eml", "INBOX/3.eml", "INBOX/4.eml", "Sent/1.eml"]:
        fails.append("after an arrival, a deletion and a send: %r" % [r[0] for r in r2])
    else:
        if r2[2][1:3] != ["Bob", "While you were idling"]:
            fails.append("the message found at the next look: %r" % r2[2])
        if r2[3][2:] != ["Sent by POP3's account", "true"]:
            fails.append("what was sent, kept in Sent and read: %r" % r2[3])

    with peer.lock:
        subjects = [m["data"].split(b"Subject: ")[1].split(b"\r\n")[0].decode("utf-8", "replace")
                    for m in peer.boxes["INBOX"].messages]
        sent = [x for x in peer.sent if "Sent by POP3's account" in x["data"]]

    if "The photos" in subjects or "This week's route" in subjects:
        fails.append("deleted messages still on the server: %r" % subjects)

    if "Dots" not in subjects or "While you were idling" not in subjects:
        fails.append("messages kept here are no longer on the server: %r" % subjects)

    if not sent or sent[0]["to"] != ["bob@example.net"]:
        fails.append("the message did not go by SMTP: %r" % sent)

    if any(l.startswith("maild:") and mailpeer.PASSWORD in l for l in said.splitlines()):
        fails.append("maild printed the password")

    if " died: " in said:
        fails.append("something died: " + said[said.find(" died: ") - 80:][:300])

    checks = 18

    if fails:
        print("FAIL: %d of %d checks on POP3:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on POP3 (pop3.lua signed in over TLS and by STLS, a wrong "
          "password refused, never a password in the clear; the maildrop by unique id; a "
          "message fetched and read, 420 KB counted short fetched whole, dotted lines as "
          "written, a deletion taken at QUIT; maild keeping a POP3 account: its Inbox and "
          "Sent, a message found at the next look and said, one deleted here deleted there, "
          "what it sent kept in Sent)." % checks)
    return 0


# -- Mail's rework (`docs/mailrework.md`) ------------------------------------

# R0, measured in the guest: a mailbox of N messages opened the way the
# window opened one until R4 - its folder listed and every message's
# attributes asked - against the same mailbox's index read and gathered into
# conversations. The files are made here rather than fetched, so what is
# timed is the opening alone.
R0 = r"""
local index = use("/Kosmos/Libraries/mailindex.lua")
local threads = use("/Kosmos/Libraries/mailthreads.lua")
local files = use("/Kosmos/Libraries/files.lua")
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 1
local function ms(t0) return (sys.ticks() - t0) * 1000 // hz end
local N = COUNT
local dir = "/Home/R0"
files.make_folder(dir)
local entries, t0 = {}, sys.ticks()
for i = 1, N do
  local path = ("%s/%d.eml"):format(dir, i)
  fs.write(path, ("Subject: Message number %d\r\n\r\nMade up.\r\n"):format(i))
  local e = { uid = i, date = 1767225600 + i * 3600, seen = i % 3 ~= 0, flagged = false,
              attachments = 0, thread = "t" .. (i // 4), id = ("fill-%d@example.org"):format(i),
              from = "Sender " .. (i % 97), from_address = ("sender%d@example.org"):format(i % 97),
              subject = "Message number " .. i, preview = "This is message " .. i .. ", made up." }
  fs.setattr(path, { uid = e.uid, date = e.date, seen = e.seen, flagged = e.flagged,
                     attachments = 0, thread = e.thread, from = e.from,
                     from_address = e.from_address, subject = e.subject, preview = e.preview,
                     facts = 5 })
  entries[#entries + 1] = e
end
print(("R0 made %d %d"):format(N, ms(t0)))
t0 = sys.ticks()
local ok = use("/Kosmos/Libraries/regions.lua").write_string(index.path(dir), index.format(entries))
print(("R0 written %s %d"):format(tostring(ok), ms(t0)))

-- The old way: the folder listed, and a getattr a message.
t0 = sys.ticks()
local names, rows = fs.list(dir) or {}, {}
for _, n in ipairs(names) do
  local uid = tonumber(n:match("^(%d+)%.eml$"))
  if uid then rows[#rows + 1] = { uid = uid, facts = fs.getattr(dir .. "/" .. n) or {} } end
end
table.sort(rows, function(x, y) return x.uid > y.uid end)
local first_old = rows[1] and rows[1].facts.subject
print(("R0 getattr %d %d"):format(#rows, ms(t0)))

-- The new: the folder listed, the index read, and conversations gathered.
t0 = sys.ticks()
names = fs.list(dir) or {}
local got = index.read(dir) or {}
local by = {}
for _, e in ipairs(got) do by[e.uid] = e end
rows = {}
for _, n in ipairs(names) do
  local uid = tonumber(n:match("^(%d+)%.eml$"))
  if uid then rows[#rows + 1] = { uid = uid, facts = by[uid] } end
end
table.sort(rows, function(x, y) return x.uid > y.uid end)
local t_read = ms(t0)
local c = threads.group(rows, function(r) return r.facts and r.facts.thread end,
                        function(r) return r.facts and not r.facts.seen end)
print(("R0 index %d %d %d %d"):format(#got, t_read, ms(t0), #c))
print(("R0 newest %s|%s"):format(tostring(first_old), tostring(rows[1] and rows[1].facts
                                                             and rows[1].facts.subject)))
print("R0" .. " END")
"""

# R4 against the server: what maild keeps in each mailbox's index, the
# conversation it found across the Inbox and Sent, the 500 older messages
# Load Older keeps by their heads, and a body asked for.
R4_LOOK = r"""
local index = use("/Kosmos/Libraries/mailindex.lua")
local function show(box)
  local got, why = index.read("/Home/Mail/USER/" .. box)
  local n, partial, threads = 0, 0, {}
  for _, e in ipairs(got or {}) do
    n = n + 1
    if e.partial then partial = partial + 1 end
    -- The index keeps a Message-ID as the header says it, in its brackets.
    local id = e.id and e.id:gsub("^<", ""):gsub(">$", "")
    if id and (id:match("^trip") or id:match("^hello")) then
      threads[#threads + 1] = id .. "=" .. tostring(e.thread)
    end
  end
  table.sort(threads)
  print(("I %s %d %d %s %s"):format(box, n, partial, table.concat(threads, ","), tostring(why)))
end
show("INBOX")
show("Sent")
print("R4LOOK" .. " END")
"""

R4_ASK = r"""
local w = use("/Kosmos/Libraries/files.lua").words(args)
local what = w[1]
local req = { type = what, account = "USER", mailbox = w[2] or "INBOX" }
if what == "body" then req.uid = tonumber(w[3]) end
local r = fs.send("/Running/maild", req)
print(("ASKED %s %s %s"):format(what, tostring(r and r.ok), tostring(r and r.why)))
"""

R4_BODY = r"""
local w = use("/Kosmos/Libraries/files.lua").words(args)
local p = "/Home/Mail/USER/INBOX/" .. tostring(w[1]) .. ".eml"
local a = fs.getattr(p) or {}
print(("BODY %s %s %s"):format(tostring(a.partial), tostring(a.size), tostring(a.subject)))
"""


def part8(image):
    """R0's measurement and R4's index, conversations, Load Older and body."""
    count = int(os.environ.get("MAIL_R0_COUNT", "10000"))
    work, peer, imap_port, smtp_port = setup()
    peer.idle_delivers = False
    peer.fill("INBOX", 1200)
    peer.conversation()
    scripts = {"r0.lua": R0.replace("COUNT", str(count)),
               "setup.lua": fill(SETUP, imap_port, smtp_port),
               "r4look.lua": fill(R4_LOOK, imap_port, smtp_port),
               "ask.lua": fill(R4_ASK, imap_port, smtp_port),
               "body.lua": fill(R4_BODY, imap_port, smtp_port)}
    # Ten thousand messages and their attributes want more than the others'
    # 32 MB: about 64 KB each on kfs, so 256 MB held 4084 of them and the
    # keyring then could not write its key (2 December 2026). The image is
    # sparse, so a gigabyte costs the Mac only what is written.
    guest, R = boot(image, work, scripts, 1024)
    who = mailpeer.USER
    error, said, looks, r0 = None, "", [], ""

    def look():
        mark = len(guest.seen)
        guest.type("/Home/r4look.lua")
        guest.wait_for_line("R4LOOK END", "a look at the indexes", since=mark)
        looks.append(guest.seen[mark:].replace("\r", ""))

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")

        mark = len(guest.seen)
        guest.type("/Home/r0.lua")
        guest.timeout = 900                 # ten thousand files made, then opened twice
        guest.wait_for_line("R0 END", "R0's measurement", since=mark)
        guest.timeout = 180
        r0 = guest.seen[mark:].replace("\r", "")

        mark = len(guest.seen)
        guest.type("/Home/setup.lua")
        guest.wait_for_line("DONE", "the account written", since=mark)
        mark = len(guest.seen)
        guest.type("mailpass keep imap://10.0.2.2:%d %s %s" % (imap_port, who, mailpeer.PASSWORD))
        guest.wait_for_line("mailpass: kept", "the password kept", since=mark)

        guest.type("maild &")
        guest.wait_for("maild: %s: 100 messages kept" % who, "the newest hundred kept")

        # Sent, which nothing kept yet: asked once, it is looked at.
        # A first look says nothing, so the index is looked at until it
        # holds Sent's one message.
        guest.type("/Home/ask.lua older Sent")
        for _ in range(30):
            time.sleep(2)
            look()
            if re.search(r"^I Sent 1 ", looks[-1], re.M):
                break
        looks[:] = looks[-1:]

        mark = len(guest.seen)
        guest.type("/Home/ask.lua older INBOX")
        guest.wait_for_line("older kept, ", "Load Older", since=mark)
        # The whole line: what `wait_for_line` returns is what came after.
        found = re.search(r"\d+ older kept, \d+ older on the server", guest.seen[mark:])
        said_older = found.group(0) if found else guest.seen[mark:][-300:]
        time.sleep(3)
        look()

        # The oldest of them, by its head alone, opened.
        with peer.lock:
            msgs = peer.boxes["INBOX"].messages
            n = len(msgs)
            oldest_kept = msgs[n - 100 - 500]["uid"]
        mark = len(guest.seen)
        guest.type("/Home/body.lua %d" % oldest_kept)
        before = guest.wait_for_line("BODY ", "its head kept", since=mark)
        mark = len(guest.seen)
        guest.type("/Home/ask.lua body INBOX %d" % oldest_kept)
        guest.wait_for_line("the body of %d kept" % oldest_kept, "its body kept", since=mark)
        mark = len(guest.seen)
        guest.type("/Home/body.lua %d" % oldest_kept)
        after = guest.wait_for_line("BODY ", "its body", since=mark)
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
        said_older = before = after = None
    finally:
        said = guest.seen.replace("\r", "")
        guest.close()
        peer.stop()

    fails = []
    lines = said_lines(r0, "R0 ")

    if error:
        fails.append("the machine stopped: " + error + " ... " + said[-600:])

    made = lines.get("made", "").split()
    old = lines.get("getattr", "").split()
    new = lines.get("index", "").split()

    if not old or old[0] != str(count):
        fails.append("R0: the old way did not see every message: %r" % lines.get("getattr"))
    if not new or new[0] != str(count):
        fails.append("R0: the index did not hold every message: %r" % lines.get("index"))
    if lines.get("newest") != "Message number %d|Message number %d" % (count, count):
        fails.append("R0: the newest row is not the same both ways: %r" % lines.get("newest"))

    if old and new:
        print("R0: %s messages made in %s ms; opened by getattr in %s ms; by the index in %s ms, "
              "%s ms with %s conversations gathered"
              % (count, made[1] if len(made) > 1 else "?", old[1], new[1], new[2], new[3]))
        # Twice, not four times: R0 measured 3x under TCG with all ten
        # thousand on the disk (2 December 2026) - the index decided, and
        # this holds it to staying the faster way.
        if int(new[2]) * 2 > int(old[1]):
            fails.append("R0: the index (%s ms) is not twice as quick as getattr (%s ms)"
                         % (new[2], old[1]))

    def index_line(text, box):
        return next((l[2:].split(" ") for l in text.splitlines() if l.startswith("I %s " % box)), None)

    first = looks[0] if looks else ""
    inbox, sent = index_line(first, "INBOX"), index_line(first, "Sent")

    if not inbox or inbox[1] != "100":
        fails.append("the Inbox's index after the first look: %r" % (inbox,))
    else:
        threads = dict(t.split("=", 1) for t in inbox[3].split(",") if "=" in t)
        sent_threads = dict(t.split("=", 1) for t in (sent[3] if sent else "").split(",") if "=" in t)
        trip = {threads.get("trip%d@example.%s" % (i, d)) for i, d in
                ((1, "org"), (3, "org"), (4, "net"), (5, "org"))}
        if len(trip) != 1 or None in trip:
            fails.append("the conversation of four in the Inbox is not one: %r" % threads)
        if sent_threads.get("trip2@example.com") not in trip:
            fails.append("Lena's answer, kept in Sent, is not in its conversation: %r" % sent_threads)
        if threads.get("hello1@example.org") == threads.get("hello2@example.net"):
            fails.append("two strangers with one subject were made one conversation: %r" % threads)

    second = looks[1] if len(looks) > 1 else ""
    inbox2 = index_line(second, "INBOX")

    if not said_older or "500 older kept" not in said_older:
        fails.append("Load Older did not keep 500: %r" % said_older)
    if not inbox2 or inbox2[1] != "600" or inbox2[2] != "500":
        fails.append("the Inbox's index after Load Older (600 kept, 500 by their heads): %r" % (inbox2,))

    # After "BODY ", which `wait_for_line` matched.
    if not before or not before.startswith("true "):
        fails.append("a message Load Older kept is not marked partial: %r" % before)
    if not after or not after.startswith("false "):
        fails.append("a message's body asked for did not make it whole: %r" % after)
    elif before:
        try:
            if int(after.split()[2]) <= int(before.split()[2]):
                fails.append("the whole message is no larger than its head: %r, %r" % (before, after))
        except (ValueError, IndexError):
            pass

    if " died: " in said:
        fails.append("something died: " + said[said.find(" died: ") - 80:][:300])

    checks = 13

    if fails:
        print("FAIL: %d of %d checks on Mail's index:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Mail's index (R0: %d messages opened by the index and by getattr, "
          "the same newest row; R4: the index maild keeps, a conversation of five across the "
          "Inbox and Sent, one subject from two strangers kept apart, Load Older's 500 by their "
          "heads, and a body asked for)." % (checks, count))
    return 0


# R0 against the server (`docs/mailrework.md` R0): the mailbox `mailpeer.py`
# serves, 10,000 messages, kept by `maild` as a person would keep it - the
# newest hundred on the first look, then Load Older until all of it is kept
# - and today's window opened over it. What is timed, in the guest, over the
# mailbox `maild` kept: the folder listed, every message's attributes asked
# (as the window read a mailbox before R4, and as `maild`'s `redo_facts`
# still does on every look), the index read, and the rows gathered into
# conversations.
R0S = r"""
local index = use("/Kosmos/Libraries/mailindex.lua")
local threads = use("/Kosmos/Libraries/mailthreads.lua")
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 1
local function ms(t0) return (sys.ticks() - t0) * 1000 // hz end
local dir = "/Home/Mail/USER/INBOX"

local t0 = sys.ticks()
local names = fs.list(dir) or {}
local t_list = ms(t0)

t0 = sys.ticks()
local n, newest = 0, 0
for _, name in ipairs(names) do
  local uid = tonumber(name:match("^(%d+)%.eml$"))
  if uid then
    n = n + 1
    if uid > newest then newest = uid end
    fs.getattr(dir .. "/" .. name)
  end
end
local t_attr = ms(t0)

t0 = sys.ticks()
local got = index.read(dir) or {}
local t_index = ms(t0)

t0 = sys.ticks()
local rows = {}
for _, e in ipairs(got) do rows[#rows + 1] = { uid = e.uid, facts = e } end
table.sort(rows, function(x, y) return x.uid > y.uid end)
local c = threads.group(rows, function(r) return r.facts.thread end,
                        function(r) return not r.facts.seen end)
local t_group = ms(t0)

print(("R0S files %d newest %d list %d attr %d index %d lines %d group %d conversations %d")
      :format(n, newest, t_list, t_attr, t_index, #got, t_group, #c))
print("R0S" .. " END")
"""


def part11(image):
    """R0 against the server: 10,000 messages served by mailpeer, kept by
    maild - the newest hundred, then Load Older to the end - and today's
    Mail window opened over them, timed."""
    import math
    import re
    import time

    count = int(os.environ.get("MAIL_R0_COUNT", "10000"))
    # Load Older keeps 500 a press. Once in the gate, about a minute under
    # TCG; MAIL_R0_ROUNDS=all keeps the whole mailbox, which took 39
    # minutes under TCG on 6 December 2026 (`docs/mailrework.md` R0).
    want = os.environ.get("MAIL_R0_ROUNDS", "1")
    rounds = math.ceil((count - 100) / 500) if want == "all" else int(want)
    said, error, w, times = {}, None, None, {}
    who = mailpeer.USER
    older, opens, steps = [], [], []

    def prepare(peer):
        # The three every peer holds, and the rest made up.
        peer.fill("INBOX", count - 3)

    def press(verb, *addresses):
        out = w.session.run("/Temporary/press.lua %s|%s" % (verb, "|".join(addresses)))
        return out.decode(errors="replace")

    def open_window(label):
        """Mail started, and how long until its Inbox's rows and its newest
        message were there, by this Mac's clock from the `open`."""
        guest = w.guest
        said["kill_" + label] = w.session.run("kill mail").decode(errors="replace")
        time.sleep(3)
        mark = len(guest.seen)
        t0 = time.time()
        w.session.run("open mail")
        guest.wait_for_line("wm: window Mail at ", "the Mail window", mark)
        t_window = time.time() - t0
        line = guest.wait_for_line("mail: opened ", "the Inbox opened", mark)
        t_opened = time.time() - t0
        showing = guest.wait_for_line("mail: showing ", "the newest shown", mark)
        t_showing = time.time() - t0
        opens.append({"label": label, "window": t_window, "opened": t_opened,
                      "showing": t_showing, "line": line, "newest": showing})

    try:
        # A message kept by its head is about 64 KB of the disk (part 8).
        w = mail_window(image, [], 100, said, prepare, megabytes=max(256, count // 8),
                        times=times, seconds=900)
        guest = w.guest
        w.session.put(PRESS.encode(), "/Temporary/press.lua")
        w.session.put(fill(R0S, w.imap_port, w.smtp_port).encode(), "/Temporary/r0s.lua")
        open_window("open, 100 kept")

        # Load Older, pressed until every message is kept or the rounds run
        # out; each round timed from the press to maild's line.
        left = count - 100
        for i in range(rounds):
            if left <= 0:
                break
            mark = len(guest.seen)
            t0 = time.time()
            for _ in range(30):
                if " ok " in press("press", "menu/more/Load Older Messages"):
                    break
                time.sleep(1)
            line = guest.wait_for_line("INBOX: ", "Load Older %d" % (i + 1), mark)
            while "older kept" not in line:
                mark = guest.seen.find(line, mark) + len(line)
                line = guest.wait_for_line("INBOX: ", "Load Older %d" % (i + 1), mark)
            m = re.match(r"(\d+) older kept, (\d+) older on the server", line)
            older.append((time.time() - t0, line))
            if not m:
                break
            left = int(m.group(2))

        # The breakdown, in the guest, over what maild kept.
        out = w.session.run("/Temporary/r0s.lua").decode(errors="replace")
        said["r0s"] = next((l for l in out.splitlines() if l.startswith("R0S files")), out[-400:])

        # The window a second time: the process ended and started again,
        # so it knows nothing and reads the mailbox as a person's first
        # open after a boot would.
        open_window("open again, after Load Older")

        # The window over all of it: Down, and the next message shown.
        time.sleep(2)
        for _ in range(3):
            mark = len(guest.seen)
            t0 = time.time()
            w.guest.sendkey("down")
            line = guest.wait_for_line("mail: showing ", "the next one shown", mark)
            steps.append((time.time() - t0, line))
            time.sleep(1)

        # A new message: its composer completes addresses from every
        # message kept (`addresses.gather`).
        mark = len(guest.seen)
        t0 = time.time()
        w.guest.sendkey("ctrl-n")
        said["composer"] = guest.wait_for_line("mail: composer ", "a composer", mark)
        said["composer_s"] = time.time() - t0
        # Its addresses, gathered on the window's worker, come after it
        # opened (R2): said as a line of their own.
        cid = said["composer"].split()[0]
        said["book"] = guest.wait_for_line("mail: composer %s has " % cid, "its addresses", mark)
        said["book_s"] = time.time() - t0
        said["book_after"] = (guest.seen.find("mail: composer %s open" % cid, mark)
                              < guest.seen.find("mail: composer %s has " % cid, mark))
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
    finally:
        if w:
            said["all"] = w.guest.seen.replace("\r", "")
            w.guest.close()
            w.peer.stop()

    fails = []
    if error:
        fails.append("the machine stopped: " + error + " ... " + said.get("all", "")[-800:])

    print("R0 against the server, %d messages in its Inbox:" % count)
    if "added" in times and "kept" in times:
        print("  first look: the newest 100 kept %.1f s after Add Account" % (times["kept"] - times["added"]))
    for i, (secs, line) in enumerate(older):
        print("  Load Older %2d: %5.1f s  (%s)" % (i + 1, secs, line))
    for secs, line in steps:
        print("  Down pressed: the next shown in %.2f s (%s)" % (secs, line))
    if "r0s" in said:
        print("  in the guest: " + said["r0s"])
    if "composer_s" in said:
        print("  New Message: the composer open in %.1f s (%s)" % (said["composer_s"], said["composer"]))
    if "book_s" in said:
        print("  its addresses, from the worker, %.1f s after the key (%s)" % (said["book_s"], said["book"]))
    for o in opens:
        print("  %s: window %.1f s, opened %.1f s (%s), newest shown %.1f s (%s)"
              % (o["label"], o["window"], o["opened"], o["line"], o["showing"], o["newest"]))

    m = re.search(r"files (\d+) newest (\d+)", said.get("r0s", ""))
    if not m or int(m.group(1)) < min(count, 100 + 500 * rounds):
        fails.append("maild did not keep what Load Older asked for: %r" % said.get("r0s"))
    if m and opens and not opens[-1]["newest"].startswith(m.group(2) + ","):
        fails.append("the window did not show the newest message, %s: %r" % (m.group(2), opens[-1]["newest"]))
    if not said.get("book_after"):
        fails.append("the composer's addresses did not come from the worker after it opened: %r"
                     % said.get("book"))
    if " died: " in said.get("all", ""):
        s_all = said["all"]
        fails.append("something died: " + s_all[s_all.find(" died: ") - 80:][:300])

    checks = 4
    if fails:
        print("FAIL: %d of %d checks on R0 against the server:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1
    print("PASS: %d checks on R0 against the server (%d messages served, kept by Load Older, "
          "the window showing the newest, a composer's addresses from the worker)." % (checks, count))
    return 0


# R6: OAuth 2 against mailpeer's own provider. The browser is stood in for
# by a GET of the provider's page, whose answer's Location is the address
# the browser would have come back to. And by the script itself on the
# loopback route (`net.c`, `VIA_LOOP`): a flow listening, and a connection
# to 127.0.0.1 bringing it the browser's GET, answered with the page.
OAUTH_SPEC = ('{ id = "test", name = "Test", auth = "https://10.0.2.2:OPORT/authorize", '
              'token = "https://10.0.2.2:OPORT/token", client_id = "kosmos-test-client", '
              'scope = "https://mail.google.com/", tls_name = "kosmos-test.local" }')

OAUTH = r"""
local oauth = use("/Kosmos/Libraries/oauth.lua")
local http = use("/Kosmos/Libraries/http.lua")
local smtp = use("/Kosmos/Libraries/smtp.lua")
local imap = use("/Kosmos/Libraries/imap.lua")
local der = fs.read("/Home/Library/maild/ca.der")
local function say(...) print("O " .. table.concat({ ... }, " ")) end
local function run()
  local p = assert(oauth.provider(SPEC))
  p.anchors = { der }

  -- The loopback route: oauth.begin listens; this connects to 127.0.0.1
  -- as JetSki would when the provider sends it back.
  local lf, lwhy = oauth.begin(p, { login_hint = "USER" })
  say("loopback-listen", tostring(lf ~= nil and lf.port ~= nil), tostring(lwhy))
  if lf then
    local c, cwhy = fs.connect("/Network", "\127\0\0\1", lf.port)
    say("loopback-connect", tostring(c ~= nil), tostring(cwhy))
    if c then
      c:write(("GET /?code=loop-code&state=%s HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"):format(lf.state))
      local got
      for _ = 1, 200 do
        got = lf:step()
        if got or lf.why then break end
        sys.sleep(5)
      end
      local page = ""
      for _ = 1, 200 do
        local piece = c:read()
        if piece then page = page .. piece end
        if c:closed() and not piece then break end
        if not piece then c:wait(5) end
      end
      say("loopback", tostring(got), tostring(page:match("^HTTP/1%.1 200") ~= nil),
          tostring(page:find("Signed in", 1, true) ~= nil))
      c:close()
    end
    lf:close()
  end

  local flow = assert(oauth.begin(p, { listen = false, redirect = "http://127.0.0.1:5555/",
                                       login_hint = "USER" }))
  local reply, why = http.get(flow.url, { anchors = { der }, name = "kosmos-test.local" })
  local status, head = http.parse(reply or "")
  local back = (head or ""):match("\r\n[Ll]ocation:%s*([^\r\n]+)")
  say("authorize", tostring(status), tostring(back ~= nil), tostring(why))
  local code, cwhy = oauth.answer(flow, back or "")
  say("code", tostring(code ~= nil), tostring(cwhy))
  local wrong = oauth.answer(flow, (back or ""):gsub("state=[^&]*", "state=other"))
  say("state", tostring(wrong))
  local t, twhy = oauth.exchange(p, flow, code or "")
  say("exchange", tostring(t and t.access ~= nil), tostring(t and t.refresh ~= nil), tostring(twhy))
  if not t then return end
  -- Kept by `mailpass`, below: the keyring's mail door goes only to a
  -- program the image serves (`keyring_grant`), as Mail and maild are,
  -- never to a script in /Home. The token is the test server's own.
  say("refresh", tostring(t.refresh))
  local again, awhy = oauth.exchange(p, flow, code)
  say("twice", tostring(again), tostring(awhy and awhy:match("not one") ~= nil))

  local where = { host = "10.0.2.2", port = IMAP, name = "kosmos-test.local", anchors = { der },
                  user = "USER", token = t.access }
  local s = imap.open(where)
  local caps, iwhy = s:wait(s.ready)
  say("imap", tostring(caps ~= nil), tostring(iwhy))
  s:wait(s:logout())
  where.token = "access-not-one"
  local bad = imap.open(where)
  local bcaps, bwhy = bad:wait(bad.ready)
  say("imap-refused", tostring(bcaps ~= nil), tostring(bad.refused_token))

  local job = smtp.send{ host = "10.0.2.2", port = SMTP, name = "kosmos-test.local",
                         anchors = { der }, user = "USER", token = t.access, from = "USER",
                         to = { "bob@example.net" },
                         message = "From: USER\r\nTo: bob@example.net\r\nSubject: By a token\r\n\r\nHi.\r\n" }
  local sent, swhy = job:wait(30)
  say("smtp", tostring(sent), tostring(swhy))
  local refused = smtp.send{ host = "10.0.2.2", port = SMTP, name = "kosmos-test.local",
                             anchors = { der }, user = "USER", token = "access-not-one",
                             from = "USER", to = { "bob@example.net" }, message = "Subject: x\r\n\r\ny\r\n" }
  refused:wait(30)
  say("smtp-refused", tostring(refused.refused_token))
end
local ok, err = pcall(run)
if not ok then say("error", tostring(err)) end
print("OAUTH" .. " END")
"""

OAUTH_SETUP = r"""
local files = use("/Kosmos/Libraries/files.lua")
files.make_folder("/Home/Mail/USER")
local ok, why = fs.write("/Home/Mail/USER/account", {
  address = "USER", name = "Lena Moreau", auth = "oauth", oauth = SPEC,
  imap = { host = "10.0.2.2", port = IMAP },
  smtp = { host = "10.0.2.2", port = SMTP },
  certificate = "/Home/Library/maild/ca.der", tls_name = "kosmos-test.local" })
print("SETUP " .. tostring(ok) .. " " .. tostring(why) .. " DONE")
"""


def part9(image):
    """R6: OAuth 2 - the sign-in, the token kept, XOAUTH2, a token refreshed."""
    work, peer, imap_port, smtp_port = setup()
    peer.idle_delivers = False
    oport = peer.start_oauth()
    peer.oauth.rotate_long = True       # a refresh hands back a 1,000-byte token
    spec = OAUTH_SPEC.replace("OPORT", str(oport))

    def lua(text):
        return fill(text, imap_port, smtp_port).replace("SPEC", spec)

    guest, R = boot(image, work, {"oauth.lua": lua(OAUTH), "setup.lua": lua(OAUTH_SETUP),
                                  "sync.lua": SYNC})
    who = mailpeer.USER
    error, said, checked = None, "", ""

    kept_said = check_said = ""

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")

        mark = len(guest.seen)
        guest.type("/Home/oauth.lua")
        guest.wait_for_line("OAUTH END", "the sign-in", since=mark)
        checked = guest.seen[mark:].replace("\r", "")

        if "O exchange true true" in checked:
            refresh = said_lines(checked, "O ").get("refresh", "")
            mark = len(guest.seen)
            guest.type("mailpass keep oauth://test %s %s" % (who, refresh))
            guest.wait_for_line("mailpass: ", "the refresh token kept", since=mark)
            kept_said = guest.seen[mark:]
            mark = len(guest.seen)
            guest.type("mailpass check oauth://test %s %s" % (who, refresh))
            guest.wait_for_line("mailpass: it ", "the refresh token checked", since=mark)
            check_said = guest.seen[mark:]

            mark = len(guest.seen)
            guest.type("/Home/setup.lua")
            guest.wait_for_line("DONE", "the account written", since=mark)

            guest.type("maild &")
            guest.wait_for("maild: %s: 3 messages kept" % who, "the Inbox kept by XOAUTH2")

            # An hour passes and the server restarts: the access token is
            # refused on the new connection, and refreshed.
            peer.oauth.expire()
            peer.deliver("INBOX", ARRIVED_LATER)
            mark = len(guest.seen)
            peer.drop()
            time.sleep(1)
            guest.type("/Home/sync.lua")
            guest.wait_for_line("maild: %s: INBOX: 1 new" % who, "a new token, and the sync",
                                since=mark)

            # Taken back: the person must sign in again, and maild says so.
            peer.oauth.revoke()
            mark = len(guest.seen)
            peer.drop()
            time.sleep(1)
            guest.type("/Home/sync.lua")
            guest.wait_for_line("taken back", "the refusal said", since=mark)
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
    finally:
        said = guest.seen.replace("\r", "")
        guest.close()
        peer.stop()

    lines = said_lines(checked, "O ")
    fails = []

    def expect(name, want, what):
        if lines.get(name) != want:
            fails.append("%s: said %r, not %r" % (what, lines.get(name), want))

    if error:
        fails.append("the machine stopped: " + error + " ... " + said[-600:])
    if "error" in lines:
        fails.append("the check raised: " + lines["error"])

    if not lines.get("authorize", "").startswith("302 true"):
        fails.append("the provider's page did not send the browser back: %r" % lines.get("authorize"))
    expect("code", "true nil", "the code taken from where the browser came back")
    expect("state", "nil", "an answer to another sign-in refused")
    expect("exchange", "true true nil", "the code exchanged for tokens (http.post)")
    if "mailpass: kept, entry" not in kept_said:
        fails.append("the refresh token kept in the keyring: %r" % kept_said[-200:])
    if "mailpass: it matches" not in check_said:
        fails.append("the refresh token read back: %r" % check_said[-200:])
    expect("loopback-listen", "true nil", "a sign-in listening on the loopback address")
    expect("loopback-connect", "true nil", "a connection to 127.0.0.1 (net.c's loopback route)")
    expect("loopback", "loop-code true true",
           "the browser's GET over 127.0.0.1 taken, and the page answered")
    expect("twice", "nil true", "a code used twice refused")
    expect("imap", "true nil", "IMAP signed in by XOAUTH2")
    expect("imap-refused", "false true", "a token IMAP refused, said as one")
    expect("smtp", "true nil", "SMTP signed in by XOAUTH2 and sent")
    expect("smtp-refused", "true", "a token SMTP refused, said as one")

    grants = [g for g in (peer.oauth.given if peer.oauth else [])]
    if ("refresh_token", True) not in grants:
        fails.append("maild never refreshed its token: %r" % grants)
    # The long one kept (`keyproto.h`, *A long secret*): maild says when a
    # new refresh token could not be kept, and it was over 128 bytes.
    if not (peer.oauth and peer.oauth.long_given):
        fails.append("the provider never handed back a long refresh token")
    if "couldn't save the new refresh token" in said:
        fails.append("a refresh token of 1,000 bytes not kept: "
                     + said[said.find("couldn't save the new refresh token") - 40:][:200])
    if not any(l[2:] == ("xoauth2",) and l[1] is False for l in peer.logins if len(l) == 3) \
            or sum(1 for l in peer.logins if len(l) == 3 and l[1]) < 3:
        fails.append("the refused token and the refreshed one did not reach IMAP: %r" % peer.logins)
    if any(l.startswith("maild:") and ("refresh-" in l or "access-" in l) for l in said.splitlines()):
        fails.append("maild printed a token")
    if " died: " in said:
        fails.append("something died: " + said[said.find(" died: ") - 80:][:300])

    checks = 21

    if fails:
        print("FAIL: %d of %d checks on Mail's OAuth 2:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Mail's OAuth 2 against a provider on this Mac (the sign-in's code "
          "taken and a stranger's answer refused, exchanged with PKCE, the refresh token kept "
          "in the keyring, XOAUTH2 to IMAP and SMTP, a refused token said as one, an expired "
          "token refreshed by maild and its 1,000-byte successor kept, a token taken back said, no "
          "token printed; the browser's answer over 127.0.0.1, net.c's loopback route)." % checks)
    return 0


# **Mail's HTML drawn by WebKit** (`docs/mailweb.md` W3-W6): one message of
# flex and grid, its own picture by Content-ID, one on the network, a link,
# and two scripts that would paint the page magenta and call home. Every
# place is in the page's own pixels from the paper's top left; the page is
# 400 wide, so the pane does not shrink it, and if it ever does the places
# are scaled by the zoom Mail says.
WEB_PAGE = """<!DOCTYPE html><html><head><style>
body { margin: 0; background: #ffffff }
.row { display: flex; width: 400px }
.row div { flex: 1; height: 60px }
.a { background: #c83c28 } .b { background: #2850c8 }
.grid { display: grid; grid-template-columns: 100px 100px; grid-template-rows: 40px 40px }
.g1 { background: #20a040 } .g2 { background: #e0c020 }
.g3 { background: #8020a0 } .g4 { background: #20a0a0 }
img { display: block }
a.go { display: block; width: 300px; height: 40px; background: #303030; color: #ffffff }
</style></head><body>
<div class="row"><div class="a"></div><div class="b"></div></div>
<div class="grid"><div class="g1"></div><div class="g2"></div><div class="g3"></div><div class="g4"></div></div>
<img src="cid:dot@example.net" width="60" height="30">
<img src="http://10.0.2.2:FAR/far.png" width="60" height="30">
<a class="go" href="https://rides.example.net/whole-route">The whole route on the map</a>
<script>document.body.style.background = '#ff00ff';
fetch('http://10.0.2.2:FAR/script-ran')</script>
<img src="http://10.0.2.2:FAR/missing.png" width="1" height="1"
 onerror="document.body.style.background = '#ff00ff'; new Image().src = 'http://10.0.2.2:FAR/onerror-ran'">
<p>Below the page.</p>
</body></html>
"""

# Where each thing is, in the page's pixels, and its colour.
WEB_PLACES = [
    ("the flex row's left half", 100, 30, (0xc8, 0x3c, 0x28)),
    ("the flex row's right half", 300, 30, (0x28, 0x50, 0xc8)),
    ("the grid's first cell", 50, 80, (0x20, 0xa0, 0x40)),
    ("the grid's second cell", 150, 80, (0xe0, 0xc0, 0x20)),
    ("the grid's third cell", 50, 120, (0x80, 0x20, 0xa0)),
    ("the grid's fourth cell", 150, 120, (0x20, 0xa0, 0xa0)),
    ("the picture sent inside", 30, 155, (0x10, 0x80, 0x60)),
    ("the link", 150, 220, (0x30, 0x30, 0x30)),
    ("the page beside the grid, white where a script would paint it", 300, 100, (0xff, 0xff, 0xff)),
]
WEB_FAR = ("the picture on the network", 30, 185, (0xd0, 0x30, 0x90))


# Words to copy: a page of 2,399 characters, and a text whose first line and
# second word are known.
LONG_WORDS = " ".join("word%03d" % i for i in range(300))
LONG_PAGE = ("From: Long Letter <long@example.net>\r\n"
             "To: lena@example.com\r\n"
             "Subject: Many words\r\n"
             "Date: Mon, 5 Oct 2026 05:00:00 +0000\r\n"
             "Message-ID: <long@example.net>\r\n"
             "Content-Type: text/html; charset=utf-8\r\n"
             "\r\n<p>" + LONG_WORDS + "</p>\r\n").encode()
CODE_TEXT = ("From: Sign In <code@example.net>\r\n"
             "To: lena@example.com\r\n"
             "Subject: Your code\r\n"
             "Date: Mon, 5 Oct 2026 04:00:00 +0000\r\n"
             "Message-ID: <code@example.net>\r\n"
             "Content-Type: text/plain; charset=utf-8\r\n"
             "\r\n481207 is your code.\r\n\r\nIt works for ten minutes.\r\n").encode()


def web_message(far_port):
    """The page as a person is sent it: multipart/related, the HTML and the
    picture its `cid:` names."""
    html = WEB_PAGE.replace("FAR", str(far_port))
    dot = base64.b64encode(mailpeer.png(60, 30, (0x10, 0x80, 0x60))).decode()
    return ("From: Greenway Rides <rides@example.net>\r\n"
            "To: lena@example.com\r\n"
            "Subject: The page in WebKit\r\n"
            "Date: Sat, 5 Dec 2026 09:00:00 +0000\r\n"
            "Message-ID: <webkit@example.net>\r\n"
            "MIME-Version: 1.0\r\n"
            "Content-Type: multipart/related; boundary=\"edge\"\r\n"
            "\r\n"
            "--edge\r\n"
            "Content-Type: text/html; charset=utf-8\r\n"
            "\r\n" + html.replace("\n", "\r\n") + "\r\n"
            "--edge\r\n"
            "Content-Type: image/png\r\n"
            "Content-Transfer-Encoding: base64\r\n"
            "Content-ID: <dot@example.net>\r\n"
            "\r\n" + dot + "\r\n"
            "--edge--\r\n").encode()


def keep_window(w, name):
    """The Mail window as the screen shows it, kept in build/mail."""
    import kosmos_vnc as V
    keep = os.path.join(ROOT, "build", "mail")
    os.makedirs(keep, exist_ok=True)
    wide, tall, rgb = w.R.parse_ppm(w.guest.screendump())
    ww, wh = (int(v) for v in re.search(r"(\d+)x(\d+)", w.placed).groups())
    ww = min(ww, wide - w.wx)              # what of it is on the screen
    rows_ = [rgb[((y * wide) + w.wx) * 3:((y * wide) + w.wx + ww) * 3]
             for y in range(w.wy, min(tall, w.wy + wh))]
    V.png(os.path.join(keep, name), ww, len(rows_), b"".join(rows_))


def part12(image, broken=None):
    """Mail in WebKit's image: the page laid out by WebKit, checked by its
    pixels; nothing fetched before Load Pictures and the picture fetched
    after, on this Mac's log; no script run, even with the network let
    through; a link pressed handed to JetSki; the address under the pointer
    in the status line. `KOSMOS_MAIL_BREAK` names a control: `nowebkit`
    leaves WebKit off the disk, so Mail shows the text and every place must
    fail; `trusted` keeps the sender's pictures always loading, so the
    network is not held and this Mac sees the fetch before anything is
    pressed. `norule`, part 19, puts a file where the rule that holds the
    network is kept, so it never compiles; the same checks must pass."""
    import http.server
    import re
    import threading
    import time

    broken = broken or os.environ.get("KOSMOS_MAIL_BREAK", "")
    arch = "x86_64" if "x86_64" in image else "aarch64"
    built = os.path.join(ROOT, "build", "user-x86_64-test" if arch == "x86_64" else "user-test",
                         "apps", "webkit.elf")
    if broken != "nowebkit" and not os.path.exists(built):
        print("FAIL: no %s - `make ARCH=%s TEST=1 apps` builds it" % (built, arch))
        return 1

    asked = []

    class Far(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_GET(self):
            asked.append(self.path)
            if self.path != "/far.png":
                self.send_response(404)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            body = mailpeer.png(60, 30, WEB_FAR[3])
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    far = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Far)
    threading.Thread(target=far.serve_forever, daemon=True).start()

    def files(work):
        out = []
        if broken != "nowebkit":
            stripped = os.path.join(work, "webkit.elf")
            subprocess.run([arch + "-elf-objcopy", "--strip-debug", built, stripped], check=True)
            out.append((stripped, "/Home/System/WebKit/webkit.elf"))
        if broken == "norule":
            wall = os.path.join(work, "wall")
            with open(wall, "w") as f:
                f.write("a file where the folder of rules goes\n")
            out.append((wall, "/Home/Settings/Filters/Rules"))
        if broken == "trusted":
            kept = os.path.join(work, "mail-prefs")
            with open(kept, "w") as f:
                f.write('-- kosmos: table\n{\n  pictures_from = { "rides@example.net" },\n}\n')
            out.append((kept, "/Home/Preferences/mail"))
        return out

    said, w, error = {}, None, None
    megabytes = 32 + (os.path.getsize(built) // (1 << 20) if broken != "nowebkit" else 0)

    try:
        w = mail_window(image, [CODE_TEXT, LONG_PAGE, PICTURE_WIDE, WIDE_LONG, web_message(far.server_address[1])], 8, said,
                        megabytes=megabytes, files=files, memory="1G",
                        extra=("-fw_cfg", "name=opt/kosmos/fb,string=1920x1200"))
        guest, R = w.guest, w.R
        said["kit"] = re.findall(r"mail: (HTML by WebKit|no WebKit here[^\r\n]*)", guest.seen)

        def page(mark, what):
            line = guest.wait_for_line("mail: html shown at ", what, mark)
            m = re.match(r"(\d+)x(\d+) in (\d+),(\d+), fitted at (\d+)%", line)
            return line, m

        def paper():
            # The page's latest place, once the bar above it has settled.
            time.sleep(1.5)
            guest._read_available()
            at_ = re.findall(r"mail: page at (\d+),(\d+) ", guest.seen)
            return int(at_[-1][0]), int(at_[-1][1])

        def colours(m, places):
            px, py = paper()
            wide, tall, rgb = R.parse_ppm(guest.screendump())
            zoom = int(m.group(5)) / 100.0
            got = []
            for name, x, y, want in places:
                sx, sy = w.wx + px + int(x * zoom), w.wy + py + int(y * zoom)
                i = (sy * wide + sx) * 3
                have = tuple(rgb[i:i + 3])
                got.append((name, have, want, all(abs(a - b) <= 12 for a, b in zip(have, want))))
            return got

        mark = len(guest.seen)
        w.click(w.lx + 100, w.ly + w.rh // 2)
        said["showing"] = guest.wait_for_line("mail: showing ", "the message shown", mark)
        if broken == "nowebkit":
            # The same message with no WebKit: its text and the bar. Kept
            # beside the WebKit one, and the page's checks then fail.
            guest.wait_for_line("mail: Pictures and layout need WebKit.", "the bar with no WebKit", mark)
            time.sleep(2)
            keep_window(w, "mail-webkit-nowebkit.png")
        said["given"] = guest.wait_for_line("mail: html given to WebKit, ", "the page given to WebKit", mark)
        said["shown"], m = page(mark, "the page laid out")
        # The count of what was held can follow the page by a moment.
        time.sleep(1.5)
        guest._read_available()
        said["shown"] = re.findall(r"mail: html shown at ([^\r\n]*)", guest.seen[mark:])[-1]
        time.sleep(2)
        said["before"] = colours(m, WEB_PLACES + [WEB_FAR])
        said["asked_before"] = list(asked)

        # The address under the pointer, in the status line, before a press.
        hover_mark = len(guest.seen)
        (px, py), zoom = paper(), int(m.group(5)) / 100.0
        for dx in range(100, 200, 25):
            guest.mouse_to(*R._to_tablet(w.wx + px + int(dx * zoom), w.wy + py + int(220 * zoom),
                                         w.width, w.height))
            time.sleep(0.6)
            guest._read_available()
            if "mail: over the link " in guest.seen[hover_mark:]:
                break
        said["over"] = re.findall(r"mail: over the link ([^\r\n]*)", guest.seen[hover_mark:])

        # Load Pictures: the network let through, the page given again.
        load = re.findall(r"mail: load pictures at (\d+),(\d+)", guest.seen)
        said["offered"] = bool(load)
        if load:
            mark = len(guest.seen)
            w.click(int(load[-1][0]), int(load[-1][1]))
            said["loading"] = guest.wait_for_line("mail: loading pictures", "Load Pictures pressed", mark)
            said["after_line"], m2 = page(mark, "the page shown again with its pictures")
            time.sleep(2)
            said["after"] = colours(m2, [WEB_FAR] + WEB_PLACES[-1:])
            m = m2
        said["asked_after"] = list(asked)
        keep_window(w, "mail-webkit-%s.png" % (broken or "page"))

        # A link pressed: Mail hands it to JetSki, and the window manager is
        # asked to start one, since none is open.
        if m:
            mark = len(guest.seen)
            (px, py), zoom = paper(), int(m.group(5)) / 100.0
            w.click(px + int(150 * zoom), py + int(220 * zoom))
            said["link"] = guest.wait_for_line("mail: link ", "the link pressed", mark)
            said["launch"] = guest.wait_for_line("wm: launching ", "JetSki asked for", mark)
        said["asked_end"] = list(asked)

        # The wide newsletter, a table of 900: fitted to the pane. And the
        # big pictures, each wider than its column: held to it by Mail's
        # sheet, so the page is not shrunk for them.
        mark = len(guest.seen)
        w.click(w.lx + 100, w.ly + w.rh + w.rh // 2)
        said["wide_row"] = guest.wait_for_line("mail: showing ", "the second row shown", mark)
        said["wide"] = guest.wait_for_line("mail: html shown at ", "the wide one shown", mark)
        time.sleep(1)
        guest._read_available()
        said["wide_fit"] = re.findall(r"mail: html fitted at (\d+)%", guest.seen[mark:])
        mark = len(guest.seen)
        w.click(w.lx + 100, w.ly + 2 * w.rh + w.rh // 2)
        said["picture_row"] = guest.wait_for_line("mail: showing ", "the third row shown", mark)
        said["picture"] = guest.wait_for_line("mail: html shown at ", "the big pictures shown", mark)

        # From the wide one to the first, while the wide one is still being
        # laid out: its width is not the first's.
        said["hurried"] = []
        w.click(w.lx + 100, w.ly + w.rh // 2)
        time.sleep(1)
        for wait in (0, 0.05, 0.1, 0.2, 0.3, 0.45):
            mark = len(guest.seen)
            guest.sendkey("down")
            guest.wait_for_line("mail: showing 7, The wide one", "the wide one", mark)
            time.sleep(wait)
            mark = len(guest.seen)
            guest.sendkey("up")
            guest.wait_for_line("mail: html given to WebKit, 1266 bytes", "the first given", mark)
            mark = guest.seen.rfind("mail: html given to WebKit, 1266 bytes")
            guest.wait_for_line("mail: html shown at ", "the first shown", mark)
            time.sleep(1.5)
            guest._read_available()
        said["hurried"] += re.findall(r"fitted at (\d+)%", guest.seen[mark:])

        # The words of a message, copied: all of a long page, then a text's
        # second press on a word, a drag along its first line, and all of it.
        def shown(subject):
            for row in range(3, 8):
                mark = len(guest.seen)
                w.click(w.lx + 100, w.ly + row * w.rh + w.rh // 2)
                if subject in guest.wait_for_line("mail: showing ", "a row shown", mark):
                    return mark
            raise AssertionError("no row for " + subject)

        def copied(what):
            mark = len(guest.seen)
            guest.sendkey("ctrl-c")
            said[what] = guest.wait_for_line("mail: copied ", what, mark)

        def point(x, y):
            guest.mouse_to(*R._to_tablet(w.wx + x, w.wy + y, w.width, w.height))
            time.sleep(0.3)

        guest.wait_for_line("mail: html shown at ", "the long page", shown("Many words"))
        px, py = paper()
        w.click(px + 60, py + 60)
        guest.sendkey("ctrl-a")
        time.sleep(1.5)
        copied("copied_page")

        tx, ty = (int(v) for v in re.match(r"(\d+),(\d+)", guest.wait_for_line(
            "mail: text at ", "the text shown", shown("Your code"))).groups())
        time.sleep(1)
        point(tx + 40, ty + 32)
        for _ in range(2):
            guest.mouse_button(True)
            guest.mouse_button(False)
        time.sleep(0.5)
        copied("copied_word")
        point(tx + 2, ty + 32)
        guest.mouse_button(True)
        for k in range(1, 6):
            point(tx + 80 * k, ty + 32)
        guest.mouse_button(False)
        time.sleep(0.5)
        keep_window(w, "mail-text-selected.png")
        copied("copied_line")
        guest.sendkey("ctrl-a")
        time.sleep(0.5)
        copied("copied_text")

        # The desktop at 125%: the same page, each thing where the layout has
        # it and every pixel of it the screen's own, and the link still under
        # the pointer. Then a composer, sharp as well.
        w.session.put(b'fs.send("/Running/wm", { type = "scale", pct = 125 })\n', "/Temporary/scale.lua")
        w.session.run("/Temporary/scale.lua")
        time.sleep(3)
        w.wx, w.wy = int(w.wx * 1.25 + 0.5), int(w.wy * 1.25 + 0.5)

        def big(x, y):
            return w.wx + int(x * 1.25), w.wy + int(y * 1.25)

        def press(x, y):
            guest.mouse_to(*R._to_tablet(*big(x, y), w.width, w.height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)

        mark = len(guest.seen)
        for row in range(3, 8):
            press(w.lx + 100, w.ly + row * w.rh + w.rh // 2)
            time.sleep(0.8)
            guest._read_available()
            if re.search(r"mail: showing [^\r\n]*Your code", guest.seen[mark:]):
                break
        time.sleep(2)
        _, _, rgb = R.parse_ppm(guest.screendump())
        ww, wh = (int(int(v) * 1.25) for v in re.search(r"(\d+)x(\d+)", w.placed).groups())
        inside = (w.wx + 16, w.wy + 80, min(ww, w.width - w.wx) - 32, min(wh, w.height - w.wy) - 100)
        said["sharp_text"] = stretched(rgb, w.width, inside)

        mark = len(guest.seen)
        press(w.lx + 100, w.ly + w.rh // 2)
        said["scaled"], m = page(mark, "the page at 125%")
        time.sleep(2)
        px, py = paper()
        dump = guest.screendump()
        with open(os.path.join(ROOT, "build", "mail", "mail-125.ppm"), "wb") as f:
            f.write(dump)
        _, _, rgb = R.parse_ppm(dump)
        said["scaled_places"] = []
        for name, x, y, want in WEB_PLACES:
            sx, sy = big(px + x, py + y)
            have = tuple(rgb[(sy * w.width + sx) * 3:(sy * w.width + sx) * 3 + 3])
            if any(abs(a - b) > 12 for a, b in zip(have, want)):
                said["scaled_places"].append("%s: %s for %s" % (name, have, want))
        said["sharp_page"] = stretched(rgb, w.width, inside)
        said["gap"] = unpainted(rgb, w.width, (inside[0], w.wy + 16, inside[2], inside[3] + 64))

        mark = len(guest.seen)
        for dx in range(100, 200, 25):
            guest.mouse_to(*R._to_tablet(*big(px + dx, py + 220), w.width, w.height))
            time.sleep(0.6)
        guest._read_available()
        said["scaled_over"] = re.findall(r"mail: over the link ([^\r\n]*)", guest.seen[mark:])

        mark = len(guest.seen)
        guest.sendkey("ctrl-r")
        guest.wait_for_line("mail: composer ", "a composer at 125%", mark)
        time.sleep(2)
        guest._read_available()
        spots = re.findall(r"wm: window ([^\r\n]*?) at (\d+),(\d+) (\d+)x(\d+)", guest.seen[mark:])
        cx, cy, cw, ch = (int(v) for v in spots[-1][1:])
        dump = guest.screendump()
        with open(os.path.join(ROOT, "build", "mail", "composer-125.ppm"), "wb") as f:
            f.write(dump)
        _, _, rgb = R.parse_ppm(dump)
        said["sharp_composer"] = stretched(rgb, w.width, (cx + 16, cy + 80, min(cw, w.width - cx) - 32,
                                                          min(ch, w.height - cy) - 100))
    except Exception as e:                   # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])

    seen = window_closed(w, "guest-webkit.log")
    far.shutdown()
    fails = []

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-800:])
    if said.get("kit") != ["HTML by WebKit"]:
        fails.append("Mail did not find the WebKit Kit in its image: %r" % said.get("kit"))
    if not re.search(r"\d+ bytes, 1 sent inside, the network held", said.get("given", "")):
        fails.append("the page given to WebKit, its picture sent inside, the network held: %r"
                     % said.get("given"))
    for name, have, want, ok in said.get("before", [])[:-1] if said.get("before") else [("the page", None, None, False)]:
        if not ok:
            fails.append("%s: %s where %s was laid out" % (name, have, want))
    if said.get("before") and said["before"][-1][3]:
        fails.append("the picture on the network was drawn before Load Pictures")
    if said.get("asked_before") != []:
        fails.append("this Mac was asked before Load Pictures: %r" % said.get("asked_before"))
    # Two held: the picture on the network and the one whose `onerror`
    # would run a script.
    # A page held by its own policy has no count, and says one.
    held = 1 if broken == "norule" else 2
    if not re.search(r"fitted at 100%%, 1 sent inside, %d held" % held, said.get("shown", "")):
        fails.append("the page shown, its two pictures on the network held: %r" % said.get("shown"))
    if said.get("over") != ["https://rides.example.net/whole-route"]:
        fails.append("the link's address in the status line under the pointer: %r" % said.get("over"))
    if not said.get("offered"):
        fails.append("Load Pictures was not offered")
    after = said.get("after") or []
    if not (after and after[0][3]):
        fails.append("the picture on the network not drawn after Load Pictures: %r" % (after[:1],))
    if not (after and after[-1][3]):
        fails.append("the page magenta after Load Pictures - a script ran: %r" % (after[-1:],))
    if "/far.png" not in said.get("asked_after", []):
        fails.append("Load Pictures did not fetch the picture: %r" % said.get("asked_after"))
    ran = [p for p in said.get("asked_end", asked) if "ran" in p]
    if ran:
        fails.append("a script in the message ran, and called home: %r" % ran)
    if not said.get("link", "").startswith("https://rides.example.net/whole-route handed to JetSki: true"):
        fails.append("the link pressed was not handed to JetSki: %r" % said.get("link"))
    if not said.get("launch", "").startswith("jetski"):
        fails.append("the window manager was not asked for JetSki: %r" % said.get("launch"))
    if set(said.get("hurried", [])) != {"100"}:
        fails.append("a page opened straight after a wide one was fitted at %s" % said.get("hurried"))
    if "The wide one" not in said.get("wide_row", "") or "One big picture" not in said.get("picture_row", ""):
        fails.append("the rows below the page, in order: %r, %r" % (said.get("wide_row"), said.get("picture_row")))
    fit = re.search(r"^(\d+)x\d+ in \d+,\d+, fitted at (\d+)%", said.get("wide", ""))
    zoom = int((said.get("wide_fit") or [fit.group(2) if fit else "100"])[-1])
    if not (fit and zoom < 100 and abs(zoom - 100 * int(fit.group(1)) / 900) <= 3):
        fails.append("a page wider than the pane was not fitted to it: %r, then %r"
                     % (said.get("wide"), said.get("wide_fit")))
    if not re.search(r"fitted at 100%", said.get("picture", "")):
        fails.append("pictures wider than their column shrank the page: %r" % said.get("picture"))
    for name, want in (("copied_page", "2399 characters from the page"), ("copied_word", "6 characters of text"),
                       ("copied_line", "20 characters of text"), ("copied_text", "47 characters of text")):
        if said.get(name) != want:
            fails.append("%s: %r, for %r" % (name, said.get(name), want))
    if not re.search(r"fitted at 100%", said.get("scaled", "")):
        fails.append("the page at 125%% not at its own size: %r" % said.get("scaled"))
    if said.get("scaled_places") != []:
        fails.append("the page at 125%%: %r" % said.get("scaled_places"))
    if said.get("scaled_over") != ["https://rides.example.net/whole-route"]:
        fails.append("the link under the pointer at 125%%: %r" % said.get("scaled_over"))
    if said.get("gap") is not None:
        fails.append("nothing drawn %d pixels down Mail's window at 125%%" % (said["gap"] + 16))
    for name, what in (("sharp_text", "a text"), ("sharp_page", "a page"), ("sharp_composer", "a composer")):
        if said.get(name) is not False:
            fails.append("%s at 125%% is %s" % (what, "stretched" if said.get(name) else "not there to look at"))
    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    if ("webkit: the network hold refused" in seen) != (broken == "norule"):
        fails.append("the rule that holds the network: %r" % re.findall(r"webkit: the network hold[^\r\n]*", seen))

    checks = 30 + len(WEB_PLACES) - 1
    if fails:
        print("FAIL: %d of %d checks on Mail's page in WebKit%s:" % (len(fails), checks,
              " (control %s)" % broken if broken else ""))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Mail's page in WebKit (flex, grid and a picture sent inside "
          "at their places; nothing on the network before Load Pictures and the picture after; "
          "no script run; the link's address under the pointer, and the link handed to JetSki)."
          % checks)
    return 0


# Part 10's presses, by name, as a script does them (`docs/automations.md`
# A1): `args` is "<verb>|<address>[|<address>...]" under Mail's controls.
def lua_string(text):
    """`text` as a Lua string literal."""
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


PRESS = ('local verb, rest = args:match("^([^|]*)|(.*)$")\n'
         'for address in rest:gmatch("[^|]+") do\n'
         '  local r, why = fs.send("/Running/Mail/controls/" .. address, { type = verb })\n'
         '  print(("PRESS %s %s %s %s"):format(verb, address, r and "ok" or "refused",\n'
         '        tostring(r and r.value or why)))\n'
         'end\n')


def part10(image):
    """R2 and R3: several messages chosen - Shift with the arrows, the pane's
    buttons, three to Café by Choose by Name, Control-A - Junk by the right
    button's item, and 197 moved to the Archive in one UID MOVE, checked at
    the server. Every request went from the window's worker (`win:ask`)."""
    import re
    import time

    said, error, w = {}, None, None
    who = mailpeer.USER

    def prepare(peer):
        peer.junk_box()
        # 198 and the three every peer holds: 201, one of which goes to Junk.
        peer.fill("INBOX", 198)

    def press(verb, *addresses):
        out = w.session.run("/Temporary/press.lua %s|%s" % (verb, "|".join(addresses)))
        return out.decode(errors="replace")

    def chosen():
        m = re.search(r"PRESS read display/Chosen ok (\d+)", press("read", "display/Chosen"))
        return int(m.group(1)) if m else -1

    try:
        w = mail_window(image, [], 100, said, prepare)
        guest = w.guest
        w.session.put(PRESS.encode(), "/Temporary/press.lua")

        # The scroll bar dragged to its end, and the older 101 by the button
        # under the list (part 7 presses the menu's item): the list stays
        # where it was.
        guest.wait_for_line("mail: load older at ", "the Load Older button", 0)
        bar = w.lx + 360 - 9

        def over(x, y):
            guest.mouse_to(*w.R._to_tablet(w.wx + x, w.wy + y, w.width, w.height))
            time.sleep(0.3)

        over(bar, w.ly + 12)
        guest.mouse_button(True)
        for y in range(60, 640, 80):
            over(bar, w.ly + y)
        guest.mouse_button(False)
        time.sleep(1)
        guest._read_available()
        said["bar"] = re.findall(r"mail: list from (\d+) of (\d+)[\r\n]", guest.seen)
        mark = len(guest.seen)
        w.click(*(int(n) for n in re.findall(r"mail: load older at (\d+),(\d+) \d+[\r\n]", guest.seen)[-1]))
        guest.wait_for_line("INBOX: 101 older kept", "Load Older's 101", mark)

        # A narrow window puts the mailboxes away, and a wide one brings
        # them back.
        def corner(fw, fh, tw, th):
            over(fw - 3, fh - 3)
            guest.mouse_button(True)
            for i in range(1, 5):
                over(fw - 3 + (tw - fw) * i // 4, fh - 3 + (th - fh) * i // 4)
            guest.mouse_button(False)

        said["columns"] = []
        for size in ((1220, 740, 760, 600), (760, 600, 1220, 740)):
            mark = len(guest.seen)
            corner(*size)
            guest.wait_for_line("mail: places ", "the header laid out again", mark)
            time.sleep(1)
            guest._read_available()
            said["columns"] += re.findall(r"mail: places [^\r\n]* list (\d+),", guest.seen[mark:])[-1:]

        # The newest, shown at the start, to Junk by the message menu's item.
        mark = len(guest.seen)
        said["junk_press"] = press("press", "menu/message/Junk")
        said["junk"] = guest.wait_for_line("maild: %s: junk " % who, "Junk done at maild", mark)

        # The next one is shown in its place; Shift-Down twice from it
        # chooses three.
        guest.wait_for_line("mail: showing ", "the next one shown", mark)
        time.sleep(1)
        # Each Shift-Down waited for before the next: under a full gate two
        # sent together could reach the window as one pass's key and be
        # read as one (two chosen, twice in a loaded batch).
        for want in (2, 3):
            w.key("shift-down")
            deadline = time.time() + 8
            while time.time() < deadline and chosen() < want:
                time.sleep(0.4)
        said["shift"] = chosen()
        said["named"] = press("read", "list/Messages")
        said["pane_button"] = press("read", "button/Mark as Read")
        said["several_pane"] = re.findall(r"mail: several chosen, ([^\r\n]*)", guest.seen[mark:])

        # The three to Café by Choose by Name (Control-Shift-M): "caf"
        # typed, the one left lit, Return.
        mark = len(guest.seen)
        w.key("ctrl-shift-m")
        guest.wait_for_line("mail: choose a mailbox by name", "the chooser", mark)
        w.typed("caf")
        time.sleep(0.5)
        w.key("ret")
        said["by_name"] = guest.wait_for_line("mail: chosen by name, ", "a mailbox chosen by name", mark)
        guest.wait_for_line("maild: %s: move " % who, "the three moved at maild", mark)
        time.sleep(2)

        # Control-A, until every row kept is in the window: 197 left.
        count = -1
        deadline = time.time() + 40
        while time.time() < deadline:
            w.key("ctrl-a")
            time.sleep(1)
            count = chosen()
            if count == 197:
                break
            time.sleep(1)
        said["all"] = count

        mark = len(guest.seen)
        said["move_press"] = press("press", "menu/Move To/Archive")
        said["moved"] = guest.wait_for_line("maild: %s: move " % who, "the move done at maild", mark)
        time.sleep(2)

        # D5a, Mail Settings: opened by Control-Comma, driven by its
        # controls' names (`window:controls`) - Composing's Undo Send set to
        # 20 seconds, and on Signatures a signature added, named and written
        # - then the files read back, which the composer and maild read.
        w.session.put(PRESS.replace("/Running/Mail/controls/", "/Running/Mail Settings/controls/").encode(),
                      "/Temporary/spress.lua")

        def spress(verb, address, value=None):
            line = "%s|%s" % (verb, address)
            if value is not None:
                w.session.put(('local r, why = fs.send("/Running/Mail Settings/controls/%s",'
                               ' { type = "write", value = %s })\n'
                               'print(("PRESS write %%s %%s"):format(r and "ok" or "refused", tostring(why)))\n'
                               % (address, lua_string(value))).encode(), "/Temporary/swrite.lua")
                return w.session.run("/Temporary/swrite.lua").decode(errors="replace")
            return w.session.run("/Temporary/spress.lua %s" % line).decode(errors="replace")

        mark = len(guest.seen)
        w.key("ctrl-comma")
        said["settings"] = guest.wait_for_line("mailsettings: open on ", "Mail Settings open", mark)
        time.sleep(1)
        mark = len(guest.seen)
        said["pages"] = spress("write", "list/Pages", "Composing")
        guest.wait_for_line("mailsettings: page composing", "Composing shown", mark)
        said["undo_write"] = spress("write", "dropdown/Undo Send", "20 seconds")
        said["undo"] = guest.wait_for_line("mailsettings: undo send ", "Undo Send set", mark)
        mark = len(guest.seen)
        spress("write", "list/Pages", "Signatures")
        guest.wait_for_line("mailsettings: page signatures", "Signatures shown", mark)
        said["add"] = spress("press", "button/Add Signature")
        guest.wait_for_line("mailsettings: %s's signature Signature added" % who, "a signature added", mark)
        time.sleep(1)
        said["name_write"] = spress("write", "field/Name 1", "Work")
        said["text_write"] = spress("write", "text/Text 1", "Lena Moreau, Northbank Studio")
        time.sleep(1)
        w.session.put(('local t = use("/Kosmos/Libraries/mailsigs.lua").read("%s")\n'
                       'local s = t.list[1] or {}\n'
                       'print(("SIGS %%d chosen=%%s name=%%s text=%%s"):format(#t.list, tostring(t.chosen),'
                       ' tostring(s.name), tostring(s.text)))\n'
                       'print("UNDO " .. tostring(use("/Kosmos/Libraries/prefs.lua").read("mail").undo))\n'
                       % who).encode(), "/Temporary/sigsread.lua")
        said["files"] = w.session.run("/Temporary/sigsread.lua").decode(errors="replace")

        # D5b, the account's sheets, on Accounts: a wrong new password
        # refused in the server's words with the old one kept, the right one
        # taken; Servers... saved as they are; then Remove Account..., which
        # takes the folder and the password with it.
        mark = len(guest.seen)
        spress("write", "list/Pages", "Accounts")
        guest.wait_for_line("mailsettings: page accounts", "Accounts shown", mark)
        time.sleep(1)
        said["change_press"] = spress("press", "button/Change Password " + who)
        guest.wait_for_line("mailsettings: change password for ", "Change Password's sheet", mark)
        spress("write", "field/New password", "not-the-word")
        spress("press", "button/Change")
        said["refused"] = guest.wait_for_line("maild: %s: the new password did not work" % who,
                                              "a wrong password refused", mark)
        said["refused_said"] = guest.wait_for_line("mailsettings: sheet says ", "the refusal said", mark)
        # What the sheet says last is the server's words, after "Signing in...".
        deadline = time.time() + 10
        while time.time() < deadline and "right name" not in guest.seen[mark:]:
            time.sleep(0.5)
        mark = len(guest.seen)
        spress("write", "field/New password", mailpeer.PASSWORD)
        spress("press", "button/Change")
        said["taken"] = guest.wait_for_line("maild: %s: the new password " % who, "the right one taken", mark)
        said["closed"] = guest.wait_for_line("mailsettings: %s's new password taken" % who,
                                             "the sheet put away", mark)

        mark = len(guest.seen)
        spress("press", "button/Servers " + who)
        guest.wait_for_line("mailsettings: servers for ", "Servers' sheet", mark)
        spress("press", "button/Save")
        said["servers"] = guest.wait_for_line("mailsettings: %s's servers " % who, "the servers saved", mark)
        guest.wait_for_line("maild: %s: added" % who, "the account started over", mark)

        mark = len(guest.seen)
        spress("press", "button/Remove Account " + who)
        guest.wait_for_line("mailsettings: remove ", "Remove Account's sheet", mark)
        spress("press", "button/Remove Account")
        said["forgotten"] = guest.wait_for_line("maild: %s: 1 password" % who, "the password forgotten", mark)
        said["removed"] = guest.wait_for_line("mailsettings: %s removed" % who, "the account removed", mark)
        w.session.put(('print("FOLDER " .. tostring(fs.getattr("/Home/Mail/%s") ~= nil))\n' % who).encode(),
                      "/Temporary/folder.lua")
        said["folder"] = w.session.run("/Temporary/folder.lua").decode(errors="replace")
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])

    seen = window_closed(w, "part10.log")
    peer = w.peer if w else None
    fails = []

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-800:])

    if peer:
        junk = peer.boxes.get("Junk")
        if not junk or len(junk.messages) != 1:
            fails.append("Junk did not hold the one message: %r" % (junk and len(junk.messages)))
        elif "$Junk" not in junk.messages[0]["flags"]:
            fails.append("the junk message has no $Junk keyword: %r" % junk.messages[0]["flags"])

        to_archive = [m for m in peer.moves if m[0] == "INBOX" and m[1] == "Archive"]
        if len(to_archive) != 1 or len(to_archive[0][2]) != 197:
            fails.append("the 197 were not one UID MOVE: %r"
                         % [(a, b, len(u)) for a, b, u in to_archive])
        if len(peer.boxes["Archive"].messages) != 197 or peer.boxes["INBOX"].messages:
            fails.append("the server's Archive holds %d and its Inbox %d, not 197 and 0"
                         % (len(peer.boxes["Archive"].messages), len(peer.boxes["INBOX"].messages)))
        cafe = peer.boxes.get("Caf&AOk-")
        if not cafe or len(cafe.messages) != 3:
            fails.append("Choose by Name did not put the three in Café: %r" % (cafe and len(cafe.messages)))

    if said.get("shift") != 3:
        fails.append("Shift-Down twice did not choose three: %r" % said.get("shift"))
    if said.get("columns") != ["0", "230"]:
        fails.append("a narrow window did not put the mailboxes away, or a wide one did not "
                     "bring them back: %r" % said.get("columns"))
    if " ok " not in said.get("pane_button", ""):
        fails.append("the pane's Mark as Read is not a control a script finds: %r" % said.get("pane_button"))
    if " ok " not in said.get("named", "") or said["named"].count("|") != 2:
        fails.append("a script did not read the three chosen by their subjects: %r" % said.get("named"))
    if not said.get("bar") or int(said["bar"][-1][0]) < 90 or said["bar"][-1][1] != "100":
        fails.append("the scroll bar did not reach the end of the 100: %r" % said.get("bar"))
    if said.get("all") != 197:
        fails.append("Control-A did not choose the 197: %r" % said.get("all"))
    if "mail: move 197 messages to " not in seen:
        fails.append("the window did not say it moved 197")
    pane = (said.get("several_pane") or [""])[-1]
    if not all(w_ in pane for w_ in ("Archive ", "Move To\u2026 ", "Mark as Read ", "Move to Trash ")):
        fails.append("the pane did not offer Archive, Move To..., Mark as Read and Move to Trash "
                     "for the three: %r" % said.get("several_pane"))
    if not said.get("by_name", "").startswith("Caf"):
        fails.append("Choose by Name chose %r, not Café" % said.get("by_name"))
    if "ui: Mail has no worker" in seen:
        fails.append("Mail asked in the window, with no worker: R2 did not run on one")
    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])
    if not said.get("settings", "").startswith("accounts"):
        fails.append("Control-Comma did not open Mail Settings on Accounts: %r" % said.get("settings"))
    if said.get("undo") != "20" or "UNDO 20" not in said.get("files", ""):
        fails.append("Undo Send was not set to 20 seconds in Mail's settings: %r %r"
                     % (said.get("undo"), said.get("files")))
    if "SIGS 1 chosen=Work name=Work text=Lena Moreau, Northbank Studio" not in said.get("files", ""):
        fails.append("the signature added, named and written was not kept: %r %r %r"
                     % (said.get("files"), said.get("name_write"), said.get("text_write")))

    if not said.get("refused", "").startswith("; keeping the old one"):
        fails.append("a wrong new password was not refused with the old one kept: %r" % said.get("refused"))
    sheet_said = re.findall(r"mailsettings: sheet says ([^\r\n]*)", seen)
    if not any("right name" in line for line in sheet_said):
        fails.append("the sheet did not say the server's words: %r" % sheet_said)
    if not said.get("taken", "").startswith("taken") or said.get("closed") is None:
        fails.append("the right password was not taken and the sheet put away: %r %r"
                     % (said.get("taken"), said.get("closed")))
    if peer:
        logins = [ok for _, ok in peer.logins]
        if False not in logins or not logins or logins[-1] is not True:
            fails.append("the server did not see the wrong password refused and then the right one: %r"
                         % logins)
    if said.get("servers") is None:
        fails.append("Servers... did not save: %r" % said.get("servers"))
    if said.get("forgotten", "").strip() != "forgotten" or said.get("removed") is None \
       or "FOLDER false" not in said.get("folder", ""):
        fails.append("Remove Account did not take the password and the folder: %r %r %r"
                     % (said.get("forgotten"), said.get("removed"), said.get("folder")))

    checks = 20

    if fails:
        print("FAIL: %d of %d checks on Mail's several chosen:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Mail's several chosen (R3: Shift with the arrows, the pane's four "
          "buttons, three to Café by Choose by Name, Control-A, Junk with its keyword, 197 moved "
          "in one UID MOVE at the server; R2: every request from the window's worker; D5a: Mail "
          "Settings by Control-Comma, Undo Send and a signature set by name and kept; D5b: a wrong "
          "new password refused in the server's words and the old one kept, the right one taken, "
          "Servers... saved, Remove Account taking the folder and the password)." % checks)
    return 0


def part13(image):
    """Mail's folders (R3): a message dragged onto one with the pointer, a folder
    made in another, renamed with what is in it, and moved to the Trash - each
    at the server, in the window and on the disk. What is refused is said, and a
    folder whose messages did not move is never deleted.
    MAIL_SHOT=prefix keeps pictures."""
    import re
    import time

    said, error, w = {}, None, None
    who = mailpeer.USER
    fails = []

    def check(ok, words):
        if not ok:
            fails.append(words)

    def control(verb, address, value=None):
        w.session.put(('local r, why = fs.send(%s, { type = %s, value = %s })\n'
                       'print(("DID %%s %%s"):format(r and "ok" or "refused", tostring(r and r.value or why)))\n'
                       % (lua_string("/Running/Mail/controls/" + address), lua_string(verb),
                          lua_string(value) if value is not None else "nil")).encode(), "/Temporary/did.lua")
        return w.session.run("/Temporary/did.lua").decode(errors="replace")

    def must(verb, address, value=None):
        out = control(verb, address, value)
        check("DID ok" in out, "%s %s was not taken: %r" % (verb, address, out))

    def names():
        return re.findall(r"mail: mailboxes ([^\r\n]*)", w.guest.seen)[-1].split(", ")

    def row(name):
        """Where a mailbox's row is, All Inboxes and Flagged before them."""
        side = re.findall(r"mail: side ([^\r\n]*)", w.guest.seen)[-1]
        spots = re.findall(r"\S+ (\d+),(\d+)", side)
        x, y = spots[2 + names().index(name)]
        return int(x), int(y)

    def says(words):
        deadline = time.time() + 15
        out = ""
        while time.time() < deadline:
            out = control("read", "display/Says")
            if words in out:
                return
            time.sleep(0.5)
        check(False, "the sheet did not say %r: %r" % (words, out))

    def at_screen(x, y):
        return w.R._to_tablet(w.wx + x, w.wy + y, w.width, w.height)

    def shot(name):
        if os.environ.get("MAIL_SHOT"):
            time.sleep(0.8)
            w.R.write_png("%s-%s.png" % (os.environ["MAIL_SHOT"], name), w.guest.screendump())

    def folders():
        w.session.put(('local function walk(p, at)\n'
                       '  for _, n in ipairs(fs.list(p) or {}) do\n'
                       '    local a = fs.getattr(p .. "/" .. n) or {}\n'
                       '    if a.kind == "directory" then print("DIR " .. at .. n .. "|") walk(p .. "/" .. n, at .. n .. "/")\n'
                       '    elseif n:match("%%.eml$") then print("EML " .. at .. n .. "|") end\n'
                       '  end\nend\nwalk("/Home/Mail/%s", "")\n' % who).encode(), "/Temporary/walk.lua")
        out = w.session.run("/Temporary/walk.lua").decode(errors="replace")
        return re.findall(r"DIR (.*?)\|", out), re.findall(r"EML (.*?)\|", out)

    try:
        w = mail_window(image, [], 3, said)
        guest, peer = w.guest, w.peer
        boxes = peer.boxes

        # ---- A message dragged onto a folder ------------------------------------
        x, y = row("-Kosmos")
        fx, fy = w.lx + 60, w.ly + w.rh // 2
        mark = len(guest.seen)
        guest.mouse_to(*at_screen(fx, fy))
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.3)
        for i in range(1, 9):
            guest.mouse_to(*at_screen(fx + (x - fx) * i // 8, fy + (y - fy) * i // 8))
            time.sleep(0.12)
        shot("drag")
        guest.mouse_button(False)
        guest.wait_for_line("maild: %s: move " % who, "the dragged message moved", mark)
        time.sleep(1)
        check(len(boxes["Projects/Kosmos"].messages) == 1 and len(boxes["INBOX"].messages) == 2,
              "the drag left %d in Projects/Kosmos and %d in the Inbox"
              % (len(boxes["Projects/Kosmos"].messages), len(boxes["INBOX"].messages)))

        mark = len(guest.seen)
        w.click(x, y)
        guest.wait_for_line("mail: showing 1, ", "the folder's message shown", mark)

        # ---- The menu, and a folder made inside Projects -----------------------------
        x, y = row("Projects")
        w.click(x, y)
        time.sleep(1)
        guest.mouse_button(True, "right")
        time.sleep(0.2)
        guest.mouse_button(False, "right")
        time.sleep(0.6)
        shot("menu")
        guest.sendkey("esc")
        time.sleep(0.5)

        mark = len(guest.seen)
        must("press", "menu/mailbox/New Folder\u2026")
        must("write", "field/Name", "a/b")
        must("press", "button/Create")
        says("cannot have / in it")
        must("write", "field/Name", "\u00dcberblick & Co")
        shot("new")
        must("press", "button/Create")
        guest.wait_for_line("maild: %s: folder new " % who, "the folder made", mark)
        time.sleep(2)
        check("Projects/&ANw-berblick &- Co" in boxes, "the server has %r" % list(boxes))
        check("-\u00dcberblick & Co" in names(), "the column has %r" % names())

        # ---- Refused by the server, in its words -----------------------------------------
        peer.refuse_create = "This account has no room for another folder"
        must("press", "menu/mailbox/New Folder\u2026")
        must("write", "field/Name", "One more")
        must("press", "button/Create")
        says("The server said: This account has no room for another folder")
        must("press", "button/Cancel")
        peer.refuse_create = None

        # ---- Renamed, with what is in it ----------------------------------------------------
        mark = len(guest.seen)
        must("press", "menu/mailbox/Rename\u2026")
        must("write", "field/Name", "archive")
        must("press", "button/Rename")
        says("already a folder called archive")
        must("write", "field/Name", "Works")
        must("press", "button/Rename")
        guest.wait_for_line("maild: %s: folder rename " % who, "the folder renamed", mark)
        time.sleep(2)
        check({"Works", "Works/Kosmos", "Works/&ANw-berblick &- Co"} <= set(boxes) and "Projects" not in boxes,
              "after the rename the server has %r" % list(boxes))
        dirs, mail = folders()
        check("Works/Kosmos" in dirs and "Projects" not in dirs and any(m.startswith("Works/Kosmos/") for m in mail),
              "after the rename the disk has %r, %r" % (dirs, mail))
        check("Works" in names() and "Projects" not in names(), "the column has %r" % names())

        # ---- To the Trash: refused while a message is still there, then done ----------------
        peer.idle_moves = True
        must("press", "menu/mailbox/Move to Trash\u2026")
        shot("trash")
        must("press", "button/Move to Trash")
        says("Some messages are still in Works/Kosmos")
        check("Works" in boxes and len(boxes["Works/Kosmos"].messages) == 1 and not peer.deleted,
              "a folder was deleted with its messages not moved: %r" % peer.deleted)
        peer.idle_moves = False
        mark = len(guest.seen)
        must("press", "button/Move to Trash")
        guest.wait_for_line("maild: %s: folder trash " % who, "the folder in the Trash", mark)
        time.sleep(2)
        check(not any(n.startswith("Works") for n in boxes) and len(boxes["Trash"].messages) == 1,
              "after the Trash the server has %r, %d in the Trash" % (list(boxes), len(boxes["Trash"].messages)))
        check(len(peer.deleted) == 3 and all(n == 0 for _, n in peer.deleted), "deleted %r" % peer.deleted)
        dirs, _ = folders()
        check(not any(d.startswith("Works") for d in dirs), "the disk still has %r" % dirs)
        out = control("press", "menu/mailbox/Rename\u2026")
        check("DID refused" in out, "the window is not back on the Inbox: %r" % out)
        shot("after")
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
        if w:
            shot("stopped")

    seen = window_closed(w, "part13.log")

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-800:])
    if " died: " in seen or "stopped on an error" in seen:
        fails.append("something died: " + "".join(re.findall(r"[^\n]*(?: died: |stopped on an error)[^\n]*", seen))[:400])

    if fails:
        print("FAIL: %d checks on Mail's folders:" % len(fails))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: Mail's folders - a message dragged onto one, one made inside another, renamed with its mail, "
          "refusals in words, and to the Trash only once its messages were there.")
    return 0


def part14(image):
    """Spelling in Mail's composer: a wave under what is misspelled, each line in
    the language it is in, none under the word being typed or somebody else's
    words; the right button's word put in, Ignore, and Add to Dictionary kept on
    the disk. MAIL_SHOT=prefix keeps pictures."""
    import re
    import time

    fails, error, w = [], None, None

    def check(ok, words):
        if not ok:
            fails.append(words)

    def shot(name):
        if os.environ.get("MAIL_SHOT"):
            w.R.write_png("%s-%s.png" % (os.environ["MAIL_SHOT"], name), w.guest.screendump())

    def waves(words):
        """Waits until exactly `words` have a wave; where each is."""
        deadline = time.time() + 20
        found = {}
        while time.time() < deadline:
            w.guest._read_available()
            said = re.findall(r"mail: composer \w+ misspells ([^\r\n]*)\r?\n", w.guest.seen)
            found = {m[0]: (int(m[1]), int(m[2])) for m in re.findall(r"(\S+) (\d+),(\d+)", said[-1] if said else "")}
            if sorted(found) == sorted(words):
                return found
            time.sleep(0.4)
        check(False, "waves are under %r, not %r" % (sorted(found), sorted(words)))
        return found

    try:
        w = mail_window(image, [], 3, {})
        guest = w.guest
        mark = len(guest.seen)
        w.click(*[v + 13 for v in w.at("compose", w.places)])
        cid, cx, cy, where = w.composer("New Message", mark)

        body = ("Nos vemos el sábado en la estasión.\n"
                "The train leaves at nine and arrives tomorow, says Zorbla.\n"
                "\n"
                "On Friday, Tomasz wrote:\n"
                "> we wil meet at the statoin\n")
        w.session.put(('local r, why = fs.send("/Running/New Message/controls/field/Message",'
                       ' { type = "write", value = %s })\n'
                       'print("DID", r and "ok" or why)\n' % lua_string(body)).encode(), "/Temporary/did.lua")
        out = w.session.run("/Temporary/did.lua").decode(errors="replace")
        check("ok" in out, "the message was not written: %r" % out)
        at = waves(["estasión", "tomorow", "Zorbla"])

        def choose(word, pick, language):
            """The right button on `word`, then `pick`: a word offered, or Ignore
            or Add to Dictionary, the last two rows, under a line."""
            x, y = at[word]
            mark = len(guest.seen)
            guest.mouse_to(*w.R._to_tablet(cx + x + 8, cy + y - 5, w.width, w.height))
            time.sleep(0.3)
            guest.mouse_button(True, "right")
            time.sleep(0.2)
            guest.mouse_button(False, "right")
            line = guest.wait_for_line("mail: composer %s spelling menu for %s in " % (cid, word), "the menu", mark)
            m = re.match(r"(\S+) at (\d+),(\d+), rows of (\d+): ?(.*)", line)
            mx, my, row = int(m[2]), int(m[3]), int(m[4])
            offers = [o for o in m[5].strip().split(", ") if o]
            check(m[1] == language, "%s was checked in %s" % (word, m[1]))
            time.sleep(0.6)
            shot("menu-" + word)
            if pick in offers:
                down = offers.index(pick) * row
            else:
                check(pick in ("Ignore", "Add to Dictionary"), "%s is not offered for %s: %r" % (pick, word, offers))
                down = (max(1, len(offers)) + (pick != "Ignore")) * row + 10
            w.click(mx + 24, my + 2 + down + row // 2, ox=0, oy=0)

        def message():
            w.session.put(b'local r = fs.send("/Running/New Message/controls/field/Message", { type = "read" })\n'
                          b'print("BODY<" .. tostring(r and r.value) .. ">")\n', "/Temporary/read.lua")
            return w.session.run("/Temporary/read.lua").decode(errors="replace").replace("\r", "")

        shot("waves")
        choose("estasión", "estación", "es")
        at = waves(["tomorow", "Zorbla"])
        check("en la estación.\n" in message(), "the word chosen is not in the message: %r" % message())
        choose("tomorow", "Ignore", "en-US")
        at = waves(["Zorbla"])
        mark = len(guest.seen)
        choose("Zorbla", "Add to Dictionary", "en-US")
        waves([])
        guest.wait_for_line("mail: Zorbla kept in the dictionary: yes", "the word on the disk", mark)
        kept = w.session.run("cat /Home/Preferences/spelling").decode(errors="replace")
        check("Zorbla" in kept and "tomorow" not in kept, "the dictionary has %r" % kept)

        # ---- A word being typed has no wave; a space ends it --------------------------------
        w.session.put(('fs.send("/Running/New Message/controls/field/Message", { type = "write", value = "" })\n'
                       ).encode(), "/Temporary/clear.lua")
        w.session.run("/Temporary/clear.lua")
        w.click(300, 280, ox=cx, oy=cy)
        mark = len(guest.seen)
        w.typed("wensday")
        time.sleep(2)
        guest._read_available()
        check("misspells wensday" not in guest.seen[mark:], "the word being typed has a wave")
        w.typed(" ")
        waves(["wensday"])

        # ---- Turned off in Mail Settings: the next message has none --------------------------
        w.session.run("open mailsettings composing")
        mark = len(guest.seen)
        w.session.put(b'for _ = 1, 40 do\n'
                      b'  local ok, r = pcall(fs.send, "/Running/Mail Settings/controls/switch/Check spelling",'
                      b' { type = "press" })\n'
                      b'  if ok and r then break end\n'
                      b'  sys.sleep(50)\nend\n', "/Temporary/off.lua")
        w.session.run("/Temporary/off.lua")
        guest.wait_for_line("mailsettings: check spelling off", "Check spelling off", mark)
        shot("settings")
        mark = len(guest.seen)
        w.click(*[v + 13 for v in w.at("compose", w.places)])
        nid, nx, ny, _ = w.composer("New Message", mark)
        w.click(300, 280, ox=nx, oy=ny)
        w.typed("wensday came ")
        time.sleep(2)
        guest._read_available()
        shot("off")
        check("mail: composer %s misspells" % nid not in guest.seen, "a wave with Check spelling off")
        w.session.put(('for _, n in ipairs(fs.list("/Running") or {}) do\n'
                       '  local ok, r = pcall(fs.send, "/Running/" .. n .. "/controls/field/Message", { type = "read" })\n'
                       '  if ok and r and r.value then print("BODY<" .. r.value .. ">") end\nend\n').encode(), "/Temporary/all.lua")
        out = w.session.run("/Temporary/all.lua").decode(errors="replace")
        check("BODY<wensday came " in out, "the second message was not typed in: %r" % out)
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
        if w:
            shot("stopped")

    seen = window_closed(w, "part14.log")

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-800:])
    if " died: " in seen or "stopped on an error" in seen:
        fails.append("something died: " + "".join(re.findall(r"[^\n]*(?: died: |stopped on an error)[^\n]*", seen))[:400])

    if fails:
        print("FAIL: %d checks on spelling in Mail's composer:" % len(fails))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: spelling in Mail's composer - Spanish and English each in its own language, a quote left alone, a "
          "suggestion put in, Ignore, Add to Dictionary kept on the disk, no wave under a word being typed, and the "
          "switch in Mail Settings.")
    return 0


def png_of(w, h):
    """A picture of `w` by `h`: blue, with a yellow band across its middle."""
    import struct
    import zlib

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(b"\0" + (b"\xe8\xb4\x30" if h // 3 <= y < 2 * h // 3 else b"\x2c\x5a\xa0") * w for y in range(h))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def part15(image):
    """A styled message: Styled chosen, bold typed by its key, a word made a
    link, a list and a quote from the tools, sent and read at the server as
    plain text with HTML beside it; Plain Text and back with the styles kept, a
    draft closed and opened again styled, and Styled as Mail Settings' choice.
    MAIL_SHOT=prefix keeps pictures."""
    import email
    import re
    import time

    fails, error, w = [], None, None

    def check(ok, words):
        if not ok:
            fails.append(words)

    def shot(name):
        if os.environ.get("MAIL_SHOT"):
            time.sleep(0.8)
            w.R.write_png("%s-%s.png" % (os.environ["MAIL_SHOT"], name), w.guest.screendump())

    try:
        # A picture on the disk, and a draft begun on another computer with
        # two files of one name.
        def bridge(work):
            path = os.path.join(work, "bridge.png")
            with open(path, "wb") as f:
                f.write(png_of(900, 300))
            return [(path, "/Home/Documents/bridge.png")]

        elsewhere = ("From: lena@example.com\r\nTo: bob@example.org\r\nSubject: Begun elsewhere\r\n"
                     "Date: Mon, 01 Jun 2026 10:00:00 +0000\r\nMessage-ID: <77@phone.example>\r\n"
                     "MIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n"
                     "--b\r\nContent-Type: text/plain\r\n\r\nTwo files.\r\n"
                     + "".join("--b\r\nContent-Type: text/plain; name=\"note.txt\"\r\n"
                               "Content-Disposition: attachment; filename=\"note.txt\"\r\n\r\nnote %d\r\n" % n
                               for n in (1, 2)) + "--b--\r\n")
        w = mail_window(image, [], 3, {}, files=bridge, extra=["-fw_cfg", "name=opt/kosmos/cliptest,string=1"],
                        prepare=lambda peer: peer.deliver("Drafts", elsewhere.encode()))
        guest = w.guest

        def control(window, verb, path, value=None):
            w.session.put(('local r, why\nfor _ = 1, 40 do\n'
                           '  local ok, a, b = pcall(fs.send, "/Running/%s/controls/%s", { type = "%s", value = %s })\n'
                           '  if ok and a then r = a break end\n  why = ok and b or a\n  sys.sleep(50)\nend\n'
                           'print("DID<" .. tostring(r and (r.value or "ok") or why) .. ">")\n'
                           % (window, path, verb, lua_string(value) if value is not None else "nil")).encode(),
                          "/Temporary/did.lua")
            out = w.session.run("/Temporary/did.lua").decode(errors="replace").replace("\r", "")
            m = re.search(r"DID<(.*)>", out, re.S)
            return m[1] if m else out

        def places(cid, mark):
            line = guest.wait_for_line("mail: composer %s places " % cid, "its places", mark)
            return {m[0]: (int(m[1]), int(m[2])) for m in re.findall(r"(\w+) (\d+),(\d+)", line)}

        def new(mark):
            w.click(*[v + 13 for v in w.at("compose", w.places)])
            cid, cx, cy, _ = w.composer("New Message", mark)
            return cid, cx, cy, places(cid, mark)

        mark = len(guest.seen)
        cid, cx, cy, at = new(mark)
        shot("plain")

        # ---- Styled, by the pointer; the tools come in under it -----------------------------
        mark = len(guest.seen)
        w.click(*at["styled"], ox=cx, oy=cy)
        guest.wait_for_line("mail: composer %s is styled" % cid, "Styled", mark)
        at = places(cid, mark)
        check(at["tools"][1] > at["styled"][1], "no tools under Styled: %r" % at)

        def tool(n, said):
            mark = len(guest.seen)
            w.click(at["tools"][0] + 30 * n, at["tools"][1], ox=cx, oy=cy)
            guest.wait_for_line("mail: composer %s %s" % (cid, said), "the tool " + said, mark)

        w.typed("Meet at ")
        w.key("ctrl-b")
        w.typed("nine")
        w.key("ctrl-b")
        w.typed(" on the bridge")

        # The word the caret is in, a link.
        w.key("ctrl-k")
        guest.wait_for_line("mail: composer %s link asked" % cid, "the link sheet", mark)
        w.typed("nonsense")
        w.key("ret")
        shot("link-refused")
        for _ in range(8):
            guest.sendkey("backspace")
        w.typed("example.org/bridge")
        shot("link")
        w.key("ret")
        guest.wait_for_line("mail: composer %s link to https://example.org/bridge" % cid, "the link", mark)

        w.key("end")
        w.key("ret")
        tool(3, "list on")
        w.typed("map")
        w.key("ret")
        w.typed("boots")
        w.key("ret")
        tool(3, "list off")
        tool(5, "quote on")
        w.typed("See you there")
        shot("styled")

        want = "Meet at nine on the bridge\n\n- map\n- boots\n\n> See you there\n"
        deadline = time.time() + 10
        while (text := control("New Message", "read", "field/Message")) != want and time.time() < deadline:
            time.sleep(0.3)
        check(text == want, "as plain text it is %r" % text)

        # ---- A picture pasted into the text, no wider than it --------------------------------
        w.session.put(b'print("TOOK", use("/Kosmos/Libraries/wmproto.lua").copy_kinds{ '
                      b'files = "/Home/Documents/bridge.png" })', "/Temporary/copy.lua")
        took = w.session.run("/Temporary/copy.lua").decode(errors="replace")
        check("TOOK\t" in took and "TOOK\tnil" not in took, "the copy was refused: %r" % took)
        time.sleep(1)
        mark = len(guest.seen)
        w.key("ctrl-v")
        guest.wait_for_line("mail: composer %s shows bridge.png, 900x300" % cid, "the picture in the text", mark)
        shot("picture")
        check(control("New Message", "read", "field/Message").strip() == want.strip(), "a picture changed the words")

        # ---- Plain and back: the styles are still there -------------------------------------
        mark = len(guest.seen)
        w.click(*at["plain"], ox=cx, oy=cy)
        guest.wait_for_line("mail: composer %s is plain" % cid, "Plain Text", mark)
        time.sleep(0.5)
        shot("made-plain")
        plain_now = control("New Message", "read", "field/Message")
        check(plain_now.rstrip() == want.rstrip(), "made plain it is %r" % plain_now)
        w.click(*at["styled"], ox=cx, oy=cy)
        guest.wait_for_line("mail: composer %s is styled" % cid, "Styled again", mark)

        # ---- Sent: the text, and the HTML beside it -----------------------------------------
        control("New Message", "write", "field/To", "bob@example.org")
        control("New Message", "write", "field/Subject", "Saturday")
        check(control("New Message", "press", "button/Send") == "ok", "Send refused")
        deadline = time.time() + 30
        while not w.peer.sent and time.time() < deadline:
            time.sleep(0.3)
        check(len(w.peer.sent) == 1, "%d messages at the server" % len(w.peer.sent))

        if w.peer.sent:
            m = email.message_from_string(w.peer.sent[0]["data"])
            check(m.get_content_type() == "multipart/alternative", "it was sent as " + m.get_content_type())
            parts = [(p.get_content_type(), p.get_payload(decode=True).decode("utf-8", "replace")) for p in m.walk()
                     if not p.is_multipart()]
            check([t for t, _ in parts] == ["text/plain", "text/html", "image/png"],
                  "its parts are %r" % [t for t, _ in parts])
            plain, html = parts[0][1].replace("\r", ""), parts[1][1].replace("\r", "")
            image_part = [p for p in m.walk() if p.get_content_type() == "image/png"][0]
            check(image_part.get_payload(decode=True) == png_of(900, 300), "the picture's bytes changed")
            check('<img src="cid:%s" alt="" width="' % image_part["Content-ID"].strip("<>") in html,
                  "the HTML does not show the picture it carries: %r" % html)
            check(plain.strip() == want.strip(), "its plain text is %r" % plain)
            for piece in ('<span style="font-weight:700">nine</span>',
                          '<a href="https://example.org/bridge">bridge</a>',
                          "<ul>\n<li", ">map</li>", ">boots</li>\n</ul>", ">See you there</blockquote>"):
                check(piece in html, "the HTML has no %s: %r" % (piece, html))

        # ---- Styled for every new message; a draft kept and opened again as it was ----------
        time.sleep(1)
        w.session.run("open mailsettings composing")
        control("Mail Settings", "write", "dropdown/New messages", "Styled")
        guest.wait_for_line("mailsettings: new messages Styled", "Mail Settings' choice", mark)
        shot("settings")

        # A signature with a bold name and a link, which every new message starts with.
        control("Mail Settings", "write", "list/Pages", "Signatures")
        guest.wait_for_line("mailsettings: page signatures", "Signatures shown", mark)
        control("Mail Settings", "press", "button/Add Signature")
        guest.wait_for_line("signature Signature added", "a signature added", mark)
        time.sleep(1)
        control("Mail Settings", "press", "button/Bold Text 1")
        w.typed("Lena Moreau")
        control("Mail Settings", "press", "button/Bold Text 1")
        w.key("ret")
        w.typed("Northbank")
        control("Mail Settings", "press", "button/Link Text 1")
        time.sleep(1)
        w.typed("northbank.example")
        w.key("ret")
        guest.wait_for_line("mailsettings: a signature links to https://northbank.example", "the link", mark)
        time.sleep(1)
        shot("signature")
        signed = control("Mail Settings", "read", "text/Text 1")
        check(signed == "Lena Moreau\nNorthbank", "the signature reads %r" % signed)
        # Out of the way of Mail's list, by its red light.
        sx, sy = (int(v) for v in re.findall(r"wm: window Mail Settings at (\d+),(\d+)", guest.seen)[-1])
        w.click(738, 22, ox=sx, oy=sy)
        mark = len(guest.seen)
        w.click(*[v + 13 for v in w.at("compose", w.places)])
        cid, cx, cy, _ = w.composer("New Message", mark)
        at = places(cid, mark)
        check(at["tools"] != (0, 0), "a new message is not styled")
        w.click(*at["body"], ox=cx, oy=cy)
        w.typed("A wensday walk then lunch")
        guest.wait_for_line("mail: composer %s misspells wensday" % cid, "a wave in styled text", mark)
        w.key("home")
        control("New Message", "press", "button/Bold")
        guest.wait_for_line("mail: composer %s bold on" % cid, "Bold by its name", mark)
        w.typed("Big ")
        mark = len(guest.seen)
        w.key("ctrl-v")
        guest.wait_for_line("mail: composer %s shows bridge.png" % cid, "a picture in the draft", mark)
        time.sleep(3)
        shot("draft")

        # Closed, and opened again from Drafts.
        mark = len(guest.seen)
        w.click(658, 22, ox=cx, oy=cy)
        guest.wait_for_line("mail: composer %s closed, kept as a draft" % cid, "the draft closed", mark)
        guest.wait_for("maild: lena@example.com: draft %s kept in Drafts: done" % cid, "the draft on the server")
        deadline = time.time() + 20
        while ".eml" not in w.session.run("ls /Home/Mail/lena@example.com/Drafts").decode(errors="replace") \
                and time.time() < deadline:
            time.sleep(0.5)
        side = re.findall(r"mail: side ([^\n]*drafts[^\n]*)", guest.seen)[-1]
        w.click(*w.at("drafts", side))
        time.sleep(1.5)
        mark = len(guest.seen)
        w.click(w.lx + 100, w.ly + w.rh // 2)
        guest.wait_for_line("mail: composer %s open" % cid, "the draft opened again", mark)
        time.sleep(1.5)
        shot("reopened")
        check(control("New Message", "press", "button/Bulleted List") == "ok", "the draft opened again is not styled")
        again = control("New Message", "read", "field/Message")
        check("Big " in again and "A wensday walk then lunch" in again.replace("Big ", ""),
              "the draft opened again is %r" % again)

        # Its picture is still in it, and goes with it.
        control("New Message", "write", "field/To", "bob@example.org")
        check(control("New Message", "press", "button/Send") == "ok", "Send refused the draft")
        deadline = time.time() + 30
        while len(w.peer.sent) < 2 and time.time() < deadline:
            time.sleep(0.3)
        kept = email.message_from_string(w.peer.sent[-1]["data"])
        html = [p for p in kept.walk() if p.get_content_type() == "text/html"][0].get_payload(decode=True).decode()
        for piece in ('<span style="font-weight:700">Lena Moreau</span>',
                      '<a href="https://northbank.example">Northbank</a>'):
            check(html.count(piece) == 1, "the signature's %s is there %d times: %r" % (piece, html.count(piece), html))
        check(len(w.peer.sent) == 2 and [p.get_payload(decode=True) for p in kept.walk()
                                         if p.get_content_type() == "image/png"] == [png_of(900, 300)],
              "the draft opened again lost its picture")
        time.sleep(4)

        # ---- The draft begun elsewhere keeps both its files ----------------------------------
        mark = len(guest.seen)
        w.click(w.lx + 100, w.ly + w.rh // 2)
        guest.wait_for_line("attached note 2.txt, 6 bytes", "the second file of that name", mark)

        # ---- Forty files and seventy people, all of them in the message ----------------------
        w.session.put(b"""local list, cc = {}, {}
fs.write("/Temporary/one.txt", "one")
for n = 1, 40 do list[n] = { path = "/Temporary/one.txt", name = n .. ".txt" } end
for n = 1, 70 do cc[n] = { name = "", address = "p" .. n .. "@example.org" } end
local ok, why = use("/Kosmos/Libraries/mailout.lua").write("/Temporary/many.eml",
  { from = { name = "", address = "lena@example.com" }, to = {}, cc = cc, subject = "Many", text = "x",
    id = "many@example.com" }, list)
local text = tostring(ok and fs.read("/Temporary/many.eml") or why)
print("MANY " .. select(2, text:gsub("Content%-Disposition: attachment", "")) .. " files, "
      .. select(2, text:gsub("p%d+@example%.org", "")) .. " people")
""", "/Temporary/many.lua")
        many = w.session.run("/Temporary/many.lua").decode(errors="replace")
        check("MANY 40 files, 70 people" in many, "forty files and seventy people came out as %r" % many)
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
        if w:
            shot("stopped")

    seen = window_closed(w, "part15.log")

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-800:])
    if " died: " in seen or "stopped on an error" in seen:
        fails.append("something died: " + "".join(re.findall(r"[^\n]*(?: died: |stopped on an error)[^\n]*", seen))[:400])

    if fails:
        print("FAIL: %d checks on styled mail:" % len(fails))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: a styled message - bold, a link, a list and a quote, sent as plain text with HTML beside it, made "
          "plain and styled again with nothing lost, a picture in the text sent beside its HTML, spelling, the draft "
          "kept, the choice in Mail Settings, a draft from another computer with both its files, and a message "
          "of forty files to seventy people.")
    return 0


CARD_IN = ("From: Priya <priya@example.org>\r\n"
           "To: lena@example.com, tomas@example.org\r\n"
           "Subject: Sam's card\r\n"
           "Date: Fri, 9 Oct 2026 08:30:00 +0000\r\n"
           "Message-ID: <card@example.org>\r\n"
           "MIME-Version: 1.0\r\n"
           "Content-Type: multipart/mixed; boundary=c\r\n"
           "\r\n"
           "--c\r\nContent-Type: text/plain\r\n\r\nHere is Sam.\r\n"
           "--c\r\nContent-Type: text/vcard; name=\"sam.vcf\"\r\n"
           "Content-Disposition: attachment; filename=\"sam.vcf\"\r\n\r\n"
           "BEGIN:VCARD\r\nVERSION:3.0\r\nN:Okoro;Sam;;;\r\nFN:Sam Okoro\r\n"
           "EMAIL;TYPE=WORK:sam@example.net\r\nTEL;TYPE=CELL:+44 20 7946 0000\r\n"
           "ORG:Harbour Clinic;Reception\r\nEND:VCARD\r\n--c--\r\n").encode()


def part16(image):
    """Contacts (N3): a sender's card, Add to Contacts, the contact changed in
    its sheet, its name shown for its address; a .vcf in a message opened as a
    card and kept; a group written to as one recipient and sent to each of its
    people; a card sent; and a contact moved to the Trash. MAIL_SHOT=prefix
    keeps pictures."""
    import email
    import re
    import time

    fails, error, w = [], None, None

    def check(ok, words):
        if not ok:
            fails.append(words)

    def shot(name):
        if os.environ.get("MAIL_SHOT"):
            time.sleep(0.8)
            w.R.write_png("%s-%s.png" % (os.environ["MAIL_SHOT"], name), w.guest.screendump())

    try:
        w = mail_window(image, [CARD_IN], 4, {})
        guest = w.guest

        def control(window, verb, path, value=None):
            w.session.put(('local r, why\nfor _ = 1, 40 do\n'
                           '  local ok, a, b = pcall(fs.send, "/Running/%s/controls/%s", { type = "%s", value = %s })\n'
                           '  if ok and a then r = a break end\n  why = ok and b or a\n  sys.sleep(50)\nend\n'
                           'print("DID<" .. tostring(r and (r.value or "ok") or why) .. ">")\n'
                           % (window, path, verb, lua_string(value) if value is not None else "nil")).encode(),
                          "/Temporary/did.lua")
            out = w.session.run("/Temporary/did.lua").decode(errors="replace").replace("\r", "")
            m = re.search(r"DID<(.*)>", out, re.S)
            return m[1] if m else out

        def until(what, get, good, seconds=15):
            deadline, got = time.time() + seconds, None
            while time.time() < deadline:
                got = get()
                if good(got):
                    return got
                time.sleep(0.4)
            fails.append("%s: %r" % (what, got))
            return got

        def sender(mark):
            line = guest.wait_for_line("mail: sender at ", "the sender's place", mark)
            return tuple(int(v) for v in re.match(r"(\d+),(\d+)", line).groups())

        def attributes(name):
            w.session.put(('local a = fs.getattr("/Home/People/%s.person") or {}\n'
                           'print("DID<" .. table.concat({ tostring(a.name), tostring(a.email), tostring(a.phone), '
                           'tostring(a.company), tostring(a.groups) }, "|"):gsub("[\\t\\n]", ";") .. ">")\n'
                           % name).encode(), "/Temporary/who.lua")
            out = w.session.run("/Temporary/who.lua").decode(errors="replace").replace("\r", "")
            m = re.search(r"DID<(.*)>", out, re.S)
            return m[1] if m else out

        # ---- The sender's card, by a press on her name -------------------------------------
        mark = 0
        w.click(w.lx + 100, w.ly + w.rh // 2)
        guest.wait_for_line("mail: showing ", "the newest message", mark)
        place = sender(mark)
        time.sleep(1)
        w.click(*place)
        guest.wait_for_line("mail: card of priya@example.org", "Priya's card", mark)
        until("how often she was seen", lambda: control("Mail", "read", "display/Seen"), lambda v: v.isdigit() and int(v) > 0)
        check(control("Mail", "read", "display/Contact") == "Priya, not in your contacts", "her card says otherwise")
        shot("card")

        check(control("Mail", "press", "button/Add to Contacts") == "ok", "Add to Contacts refused")
        guest.wait_for_line("mail: contact kept in /Home/People/Priya.person", "Priya kept", mark)
        until("the card once she is kept", lambda: control("Mail", "read", "display/Contact"),
              lambda v: v == "Priya, in your contacts")

        # ---- Changed: her whole name, a phone and a group -----------------------------------
        control("Mail", "press", "button/Edit\u2026")
        guest.wait_for_line("mail: contact sheet of Priya", "the sheet", mark)
        control("Mail", "write", "field/Email", "not an address")
        control("Mail", "press", "button/Save")
        time.sleep(0.5)
        shot("refused")
        for field, value in (("Name", "Priya Nair"), ("Email", "priya@example.org, priya@work.example"),
                             ("Phone", "+598 99 123 456"), ("Company", "Northbank"), ("Groups", "Cycling club, Family")):
            control("Mail", "write", "field/" + field, value)
        shot("sheet")
        mark = len(guest.seen)
        control("Mail", "press", "button/Save")
        guest.wait_for_line("mail: contact kept in /Home/People/Priya.person", "her changes kept", mark)
        got = attributes("Priya")
        check(got == "Priya Nair|;priya@example.org;;priya@work.example|;+598 99 123 456|Northbank|Cycling club;Family",
              "her file holds %r" % got)
        time.sleep(0.6)
        shot("named")

        # ---- A card in a message, opened and kept -------------------------------------------
        chip = re.findall(r"mail: attachments ([^\n]*)", guest.seen)[-1]
        mark = len(guest.seen)
        w.click(*w.at("at", chip))
        line = guest.wait_for_line("mail: attachment menu at ", "the attachment's menu", mark)
        mx, my, _, row = (int(v) for v in re.match(r"(\d+),(\d+), (\d+) wide, rows of (\d+)", line).groups())
        time.sleep(0.6)
        w.click(mx + 24, my + 2 + row // 2, ox=0, oy=0)
        guest.wait_for_line("mail: card of sam@example.net", "Sam's card", mark)
        time.sleep(0.6)
        shot("vcf")
        control("Mail", "press", "button/Add to Contacts")
        guest.wait_for_line("mail: contact kept in /Home/People/Sam Okoro.person", "Sam kept", mark)
        got = attributes("Sam Okoro")
        check(got == "Sam Okoro|work;sam@example.net|mobile;+44 20 7946 0000|Harbour Clinic|nil", "Sam's file holds %r" % got)
        until("Sam's card once kept", lambda: control("Mail", "read", "display/Contact"),
              lambda v: v == "Sam Okoro, in your contacts")
        control("Mail", "press", "button/Edit\u2026")
        control("Mail", "write", "field/Groups", "Cycling club")
        mark = len(guest.seen)
        control("Mail", "press", "button/Save")
        guest.wait_for_line("mail: contact kept in ", "Sam in the group", mark)

        # ---- A group as one recipient, completed as it is typed -----------------------------
        time.sleep(0.5)
        mark = len(guest.seen)
        w.click(*[v + 13 for v in w.at("compose", w.places)])
        cid, cx, cy, _ = w.composer("New Message", mark)
        w.typed("cyc")
        guest.wait_for_line("mail: composer suggests Cycling club", "the group offered", mark)
        shot("group")
        w.key("ret")
        w.typed("pri")
        guest.wait_for_line("mail: composer suggests priya@example.org priya@work.example", "Priya's addresses", mark)
        shot("people")
        for _ in range(3):
            guest.sendkey("backspace")
        control("New Message", "write", "field/Subject", "Saturday's ride")
        control("New Message", "write", "field/Message", "At nine.")
        shot("written")
        control("New Message", "press", "button/Send")
        until("the ride sent", lambda: len(w.peer.sent), lambda n: n == 1, 40)
        if w.peer.sent:
            m = w.peer.sent[0]
            check(sorted(m["to"]) == ["priya@example.org", "sam@example.net"], "the ride went to %r" % m["to"])
            to = email.message_from_string(m["data"])["To"]
            check(to is not None and "Priya Nair <priya@example.org>" in to and "Sam Okoro" in to
                  and "Cycling" not in to, "its To is %r" % to)

        # ---- Her card sent; and she is moved to the Trash ----------------------------------
        w.click(*place)
        until("her card again", lambda: control("Mail", "read", "display/Contact"),
              lambda v: v == "Priya Nair, in your contacts")
        shot("kept")
        mark = len(guest.seen)
        control("Mail", "press", "button/Send Card")
        guest.wait_for_line("mail: card sent as /Temporary/Mail/Cards/Priya Nair.vcf", "her card written", mark)
        time.sleep(1)
        control("New Message", "write", "field/To", "bob@example.org")
        check(control("New Message", "press", "button/Send") == "ok", "her card was not sent")
        until("the card sent", lambda: len(w.peer.sent), lambda n: n == 2, 40)
        if len(w.peer.sent) == 2:
            parts = [p for p in email.message_from_string(w.peer.sent[1]["data"]).walk() if p.get_filename()]
            text = parts[0].get_payload(decode=True).decode() if parts else ""
            check(parts and parts[0].get_content_type() == "text/vcard" and "FN:Priya Nair\r\n" in text
                  and "ORG:Northbank" in text, "her card arrived as %r, %r" % (parts and parts[0].get_content_type(), text))

        w.click(*place)
        time.sleep(0.8)
        control("Mail", "press", "button/Edit\u2026")
        mark = len(guest.seen)
        control("Mail", "press", "button/Move to Trash")
        guest.wait_for_line("mail: contact in the Trash: /Home/People/Priya.person", "her file in the Trash", mark)
        check("Priya.person" not in w.session.run("ls /Home/People").decode(errors="replace"), "her file is still there")
        shot("after")
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
        if w:
            shot("stopped")

    seen = window_closed(w, "part16.log")

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-600:])
    if " died: " in seen or "stopped on an error" in seen:
        fails.append("something died: " + "".join(re.findall(r"[^\n]*(?: died: |stopped on an error)[^\n]*", seen))[:400])

    if fails:
        print("FAIL: %d checks on contacts:" % len(fails))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: contacts in Mail - a sender's card, Add to Contacts, changed in its sheet, a .vcf opened and kept, "
          "a group sent to each of its people, a card sent, and a contact in the Trash.")
    return 0


def rules_mail(name, sender, to, subject, extra=""):
    """One made-up message for the rules."""
    return ("From: %s\r\nTo: %s\r\nSubject: %s\r\nDate: Fri, 9 Oct 2026 14:00:00 +0000\r\n"
            "Message-ID: <%s@example.org>\r\n%s\r\n%s.\r\n" % (sender, to, subject, name, extra, subject)).encode()


def part17(image):
    """Rules and reading (R7): rules made in Mail Settings as a person makes
    them, one refused until it is whole; mail that arrives moved, read,
    flagged and kept quiet by them, at the server and here, and mail no rule
    is for left alone; a rule dragged above another; the order, a switch and
    Remove kept; when a message counts as read; and grouping by conversation.
    MAIL_SHOT=prefix keeps pictures."""
    fails, error, w = [], None, None

    def check(ok, words):
        if not ok:
            fails.append(words)

    def shot(name):
        if os.environ.get("MAIL_SHOT"):
            time.sleep(0.8)
            w.R.write_png("%s-%s.png" % (os.environ["MAIL_SHOT"], name), w.guest.screendump())

    old = rules_mail("old", "Northbank Library <library@example.org>", "lena@example.com", "An older receipt")

    try:
        w = mail_window(image, [old], 4, {})
        guest, who = w.guest, w.who

        def control(verb, path, value=None, window="Mail Settings"):
            w.session.put(('local r, why\nfor _ = 1, 40 do\n'
                           '  local ok, a, b = pcall(fs.send, "/Running/%s/controls/%s", { type = "%s", value = %s })\n'
                           '  if ok and a then r = a break end\n  why = ok and b or a\n  sys.sleep(50)\nend\n'
                           'print("DID<" .. tostring(r and (r.value or "ok") or why) .. ">")\n'
                           % (window, path, verb, lua_string(value) if value is not None else "nil")).encode(),
                          "/Temporary/did.lua")
            out = w.session.run("/Temporary/did.lua").decode(errors="replace").replace("\r", "")
            m = re.search(r"DID<(.*)>", out, re.S)
            got = m[1] if m else out
            if verb != "read":
                check(got == "ok", "%s %s: %s" % (verb, path, got))
            return got

        def said(what, words, mark):
            return guest.wait_for_line(words, what, mark)

        def arrive(*messages):
            """Delivered, and Mail asked to look, as Check for Mail does."""
            for m in messages:
                w.peer.deliver("INBOX", m)
            w.session.put(b'fs.send("/Running/maild", { type = "sync" })\n', "/Temporary/sync.lua")
            w.session.run("/Temporary/sync.lua")

        def flags_of(box, name):
            with w.peer.lock:
                for m in w.peer.boxes[box].messages:
                    if ("<%s@example.org>" % name).encode() in m["data"]:
                        return set(m["flags"])
            return None

        def until(what, get, good, seconds=25):
            deadline, got = time.time() + seconds, None
            while time.time() < deadline:
                got = get()
                if good(got):
                    return got
                time.sleep(0.3)
            fails.append("%s: %r" % (what, got))
            return got

        mark = len(guest.seen)
        w.session.run("open mailsettings rules")
        placed = said("Mail Settings", "wm: window Mail Settings at ", mark)
        sx, sy = (int(v) for v in re.match(r"(\d+),(\d+)", placed).groups())
        said("the Rules page", "mailsettings: open on rules", mark)
        time.sleep(1)
        shot("none")

        # ---- A rule, refused until it is whole ---------------------------------------------
        def add(name, field, how, text, then, more=()):
            mark = len(guest.seen)
            control("press", "button/Add Rule\u2026")
            said("the rule sheet", "mailsettings: rule sheet for a new rule", mark)
            control("write", "field/Name", name)
            control("write", "dropdown/Field 1", field)
            control("write", "dropdown/Comparison 1", how)
            control("write", "field/Text 1", text)
            for i, (f, h, t) in enumerate(more):
                control("press", "button/Add Condition")
                control("write", "dropdown/Field %d" % (i + 2), f)
                control("write", "dropdown/Comparison %d" % (i + 2), h)
                control("write", "field/Text %d" % (i + 2), t)
            for path, value in then:
                control("write", path, value)

        def save(name):
            mark = len(guest.seen)
            control("press", "button/Save")
            return said(name + " kept", "mailsettings: rule %s kept, " % name, mark)

        add("Library receipts", "From", "contains", "Northbank Library", [], [("Subject", "contains", "receipt")])
        mark = len(guest.seen)
        control("press", "button/Save")
        said("a rule that does nothing refused", "mailsettings: rule refused: Choose what the rule does", mark)
        control("write", "dropdown/Move to", "Archive")
        shot("sheet")
        words = save("Library receipts")
        check(words.strip() == "From contains Northbank Library, Subject contains receipt: move to Archive",
              "the first rule says %r" % words)
        add("Rides", "To", "contains", "rides@", [("switch/Mark as read", "on"), ("switch/Notify me", "off")])
        save("Rides")
        add("Invoices", "Subject", "contains", "invoice", [("switch/Flag", "on")])
        save("Invoices")
        time.sleep(1)
        shot("rules")

        # ---- Mail arriving -------------------------------------------------------------------
        mark = len(guest.seen)
        arrive(rules_mail("book", "Northbank Library <library@example.org>", "lena@example.com",
                          "Your receipt for two books"),
               rules_mail("ride", "Marta <marta@example.org>", "rides@example.org", "Sunday, the hill"),
               rules_mail("bill", "Studio <hello@studio.example>", "lena@example.com", "Invoice 12"),
               rules_mail("plain", "Bob <bob@example.net>", "lena@example.com", "Lunch?"))
        until("the receipt in Archive", lambda: flags_of("Archive", "book"), lambda f: f is not None)
        until("the ride read", lambda: flags_of("INBOX", "ride"), lambda f: f and "\\Seen" in f)
        until("the invoice flagged", lambda: flags_of("INBOX", "bill"), lambda f: f and "\\Flagged" in f)
        time.sleep(2)
        check(flags_of("INBOX", "book") is None, "the receipt is still in the Inbox")
        check(flags_of("INBOX", "plain") == set(), "the message no rule is for holds %r" % flags_of("INBOX", "plain"))
        check(flags_of("INBOX", "old") is not None, "a rule moved mail that was already here")
        check("\\Seen" not in (flags_of("INBOX", "bill") or ()), "the invoice was marked read")
        told = guest.seen[mark:]
        said_of = re.findall(r'notify: [^\n]*"([^"]*)" from /Kosmos/Programs/maild.lua', told)
        check(sorted(said_of) == ["Bob", "Northbank Library", "Studio"], "notified of %r" % said_of)
        shot("arrived")

        # ---- The order, by dragging the last above the first --------------------------------
        def drag(x0, y0, x1, y1):
            to = lambda x, y: guest.mouse_to(*w.R._to_tablet(sx + x, sy + y, w.width, w.height))
            to(x0, y0); time.sleep(0.3)
            guest.mouse_button(True); time.sleep(0.2)
            for k in range(1, 6):
                to(x0 + (x1 - x0) * k // 5, y0 + (y1 - y0) * k // 5); time.sleep(0.12)
            shot("dragging")
            # The line saying where it goes: above the first rule, and only over the rules.
            _, _, rgb = w.R.parse_ppm(guest.screendump())
            ink = lambda x, y: tuple(rgb[((sy + y) * w.width + sx + x) * 3 + k] for k in range(3))
            blue = lambda x: any(ink(x, y)[2] - ink(x, y)[0] > 100 for y in range(90, 98))
            check(blue(400) and not blue(120), "the line for a dragged rule is not over the rules")
            guest.mouse_button(False); time.sleep(0.6)

        def order():
            w.session.put(b'for _, r in ipairs(fs.read("/Home/Preferences/mailrules").list) do\n'
                          b'  print("RULE<" .. r.name .. ">")\nend\n', "/Temporary/order.lua")
            return re.findall(r"RULE<([^>]*)>", w.session.run("/Temporary/order.lua").decode(errors="replace"))

        mark = len(guest.seen)
        drag(240, 238, 240, 96)
        said("a rule dragged", "mailsettings: rule Invoices is now 1", mark)
        check(order() == ["Invoices", "Library receipts", "Rides"], "the order is %r" % order())

        # ---- One switched off, one removed -----------------------------------------------------
        mark = len(guest.seen)
        control("write", "switch/Library receipts", "off")
        said("a rule off", "mailsettings: rule Library receipts off", mark)
        control("press", "button/Edit Rides")
        time.sleep(0.6)
        shot("edit")
        control("press", "button/Remove Rule")
        said("a rule removed", "mailsettings: rule Rides removed", mark)
        check(order() == ["Invoices", "Library receipts"], "after Remove, %r" % order())
        arrive(rules_mail("book2", "Northbank Library <library@example.org>", "lena@example.com",
                          "Receipt and invoice"))
        until("the invoice rule alone", lambda: flags_of("INBOX", "book2"), lambda f: f and "\\Flagged" in f)

        # ---- A rule whose mailbox is gone, and a sender whose pictures load ----------------------
        w.session.put(b'local p = "/Home/Preferences/mailrules"\n'
                      b'local t = fs.read(p)\n'
                      b'table.insert(t.list, 1, { name = "Lost", move = "Nowhere", title = "Nowhere", read = true,\n'
                      b'  when = { { field = "subject", how = "contains", text = "Tax" } } })\n'
                      b'fs.write(p, t)\n'
                      b'local m = fs.read("/Home/Preferences/mail") or {}\n'
                      b'm.pictures_from = { "news@northbank.example", "hello@studio.example" }\n'
                      b'print("WROTE<" .. tostring(fs.write("/Home/Preferences/mail", m)) .. ">")\n',
                      "/Temporary/lost.lua")
        out = w.session.run("/Temporary/lost.lua")
        check(b"WROTE<true>" in out, "the rule for a gone mailbox was not written: %r" % out)
        arrive(rules_mail("tax", "Office <office@example.org>", "lena@example.com", "Tax invoice"))
        until("the rule after the lost one", lambda: flags_of("INBOX", "tax"), lambda f: f and "\\Flagged" in f)
        check("\\Seen" not in (flags_of("INBOX", "tax") or ()), "a rule whose mailbox is gone marked mail read")

        # ---- Reading ---------------------------------------------------------------------------
        mark = len(guest.seen)
        control("write", "list/Pages", "Reading")
        time.sleep(0.8)
        shot("senders")
        control("press", "button/Remove news@northbank.example")
        said("a sender removed", "mailsettings: pictures no longer from news@northbank.example", mark)
        w.session.put(b'print("LEFT<" .. table.concat(fs.read("/Home/Preferences/mail").pictures_from, " ") .. ">")\n',
                      "/Temporary/left.lua")
        check(b"LEFT<hello@studio.example>" in w.session.run("/Temporary/left.lua"), "the other sender was not kept")
        control("write", "list/Pages", "Rules")
        said("the gone mailbox said", "mailsettings: rule Lost: There is no mailbox called Nowhere", mark)
        time.sleep(0.8)
        shot("lost")
        mark = len(guest.seen)
        control("write", "list/Pages", "Reading")
        said("the Reading page", "mailsettings: page reading", mark)
        # Chosen from its menu, by the pointer: the last of its four.
        time.sleep(0.8)
        w.click(630, 172, ox=sx, oy=sy)
        time.sleep(0.8)
        shot("menu")
        w.click(630, 187 + 32 * 3 + 20, ox=sx, oy=sy)
        said("the menu's last choice taken", "mailsettings: read after -1", mark)
        shot("reading")
        control("write", "switch/Group by conversation", "off")
        said("by message", "mailsettings: conversations off", mark)
        w.session.run("open mail")
        time.sleep(2)
        mark = len(guest.seen)
        w.click(w.lx + 100, w.ly + w.rh // 2)
        said("the newest shown", "mail: showing ", mark)
        time.sleep(4)
        check("\\Seen" not in (flags_of("INBOX", "book2") or ()), "a message was marked read though nobody said")
        control("write", "dropdown/Mark as read", "After 2 seconds")
        mark = len(guest.seen)
        w.click(w.lx + 100, w.ly + w.rh + w.rh // 2)
        said("the second shown", "mail: showing ", mark)
        check("mail: seen " not in guest.seen[mark:], "marked read at once")
        said("marked read after a while", "mail: seen ", mark)
        shot("read")
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])
        if w:
            shot("stopped")

    seen = window_closed(w, "part17.log")

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-600:])
    if " died: " in seen or "stopped on an error" in seen:
        fails.append("something died: " + "".join(re.findall(r"[^\n]*(?: died: |stopped on an error)[^\n]*", seen))[:400])

    if fails:
        print("FAIL: %d checks on Mail's rules and reading:" % len(fails))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: Mail's rules and reading - rules made in their sheet, mail moved, read, flagged and kept quiet as it "
          "arrives, the order dragged, one off and one removed, and when a message counts as read.")
    return 0


ARRIVED_LATER = ("From: Bob <bob@example.net>\r\n"
                 "To: lena@example.com\r\n"
                 "Subject: After an hour\r\n"
                 "Date: Fri, 9 Oct 2026 13:00:00 +0000\r\n"
                 "\r\n"
                 "Still there?\r\n").encode()


def part18(image):
    """R1's last: every control Mail publishes, pressed by its name as a
    script presses it, with a message of its own chosen before each - the
    header, the dots' menu, the message's and the mailbox's menus, the
    several-chosen pane, an attachment - and Mail still answering after
    each."""
    fails, error, w, pressed = [], None, None, []
    notices = [("From: Tram Works <trams@example.net>\r\nTo: lena@example.com\r\nSubject: Notice %d\r\n"
                "Date: Fri, 9 Oct 2026 %02d:%02d:00 +0000\r\nMessage-ID: <notice%d@example.net>\r\n\r\n"
                "Number %d.\r\n" % (n, 7 + n // 60, n % 60, n, n)).encode() for n in range(64)]

    try:
        w = mail_window(image, [NOTES] + notices, 68, {}, megabytes=64)
        guest, session = w.guest, w.session
        session.put(PRESS.encode(), "/Temporary/press.lua")

        def script(verb, *addresses):
            return session.run("/Temporary/press.lua %s|%s" % (verb, "|".join(addresses))) \
                .decode(errors="replace").replace("\r", "")

        session.put(b'local r, why = fs.send("/Running/Mail/controls/list/Messages", { type = "write", value = args })\n'
                    b'print("CHOSE", r and "ok" or tostring(why))\n', "/Temporary/choose.lua")

        def choose(subject):
            out = session.run("/Temporary/choose.lua " + subject).decode(errors="replace")
            if "CHOSE\tok" not in out and "CHOSE ok" not in out:
                fails.append("%s could not be chosen: %s" % (subject, out.strip()[-160:]))
            time.sleep(0.5)

        # The addresses with a press, as `automate controls` lists them.
        def published():
            out = session.run("automate controls Mail").decode(errors="replace").replace("\r", "")
            rows = [re.match(r"(\S.*?)\s+(?:read )?(?:write )?press( \(disabled\))?$", line) for line in out.split("\n")]
            return {m[1]: m[2] is not None for m in rows if m and not m[1].startswith(("words/", "icon/"))}

        # The chosen message's menus and buttons first, then the attachment's
        # and the several-chosen pane's.
        choose("Notice 0")
        # The one shown chosen again after all of them is shown again.
        script("press", "button/Choose Every Message")
        out = script("read", "list/Messages")
        names = out.strip().splitlines()[-1].split(" ok ", 1)[-1].split("|") if " ok " in out else []
        if len(names) != 68 or "" in [n.strip() for n in names]:
            fails.append("%d messages have names, %d have none" % (len(names), sum(not n.strip() for n in names)))
        mark = len(guest.seen)
        choose("Notice 0")
        time.sleep(1)
        guest._read_available()
        if "Notice 0, from" not in guest.seen[mark:]:
            fails.append("Notice 0 was not shown again after every message was chosen")
        first = published()
        turn = 63
        for address in sorted(first):
            choose("Notice %d" % turn)
            turn -= 1
            mark = len(guest.seen)
            out = script("press", address)
            pressed.append(address)
            if " ok " not in out:
                fails.append("%s was refused: %s" % (address, out.strip()[-160:]))
            # A sheet is put away by its own Cancel.
            if re.search(r"mail: (folder sheet|choose a mailbox|add account)", guest.seen[mark:]):
                if " ok " not in script("press", "button/Cancel"):
                    fails.append("no Cancel after %s" % address)
            # The Save window is another process, and Mail waits for it.
            time.sleep(0.3)
            guest._read_available()
            if "launching /Kosmos/Apps/filepanel.lua" in guest.seen[mark:]:
                guest.wait_for_line("panel: save at ", "the Save window", mark)
                session.run('automate press "Save as PDF" Cancel')
            if " ok " not in script("read", "list/Messages"):
                fails.append("Mail did not answer after %s" % address)
                break
            guest._read_available()
            if " died: " in guest.seen[mark:] or "stopped on an error" in guest.seen[mark:]:
                fails.append("something died after %s" % address)
                break

        # An attachment's chip, and the pane's four for several chosen.
        for extra, address in (("The notes", "menu/notes.txt/Open"),
                               ("The notes", "button/notes.txt"),
                               ("Notice 1|Notice 2", "button/Mark as Read"),
                               ("Notice 1|Notice 2", "button/Archive"),
                               ("Notice 3|Notice 4", "button/Move to Trash"),
                               ("Notice 5|Notice 6", "button/Move To\u2026")):
            choose(extra)
            out = script("press", address)
            pressed.append(address)
            if " ok " not in out:
                fails.append("%s was refused with %r chosen: %s" % (address, extra, out.strip()[-160:]))
        if " ok " not in script("read", "list/Messages"):
            fails.append("Mail did not answer at the end")
    except Exception as e:                  # noqa: BLE001 - said below
        error = "%s: %s" % (type(e).__name__, str(e).splitlines()[0])

    seen = window_closed(w, "part18.log")

    if error:
        fails.append("the machine stopped: " + error + " ... " + seen[-600:])
    if len(pressed) < 35:
        fails.append("only %d controls were published: %r" % (len(pressed), pressed))

    if fails:
        print("FAIL: %d checks on Mail's controls pressed by a script:" % len(fails))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d of Mail's controls pressed by their names, a message chosen before each, and Mail answering "
          "after every one." % len(pressed))
    return 0


if __name__ == "__main__":
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    part = sys.argv[sys.argv.index("--part") + 1] if "--part" in sys.argv else "1"
    sys.exit(part12(image, "norule") if part == "19" else part18(image) if part == "18" else part17(image) if part == "17" else part16(image) if part == "16" else part15(image) if part == "15" else part14(image) if part == "14" else part13(image) if part == "13" else part12(image) if part == "12" else part11(image) if part == "11" else part10(image) if part == "10" else part9(image) if part == "9" else part8(image) if part == "8" else part7(image) if part == "7" else part6(image) if part == "6" else part5(image) if part == "5" else part4(image) if part == "4" else part3(image) if part == "3"
             else part2(image) if part == "2" else part1(image))

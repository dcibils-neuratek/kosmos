#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Automations window, as drawn (`docs/automations.md` A4).

Driven by name - through `automate`, the window's own controls published as
any application's are - on a machine with a disk for /Home:

  1. It opens on the automations written, each in the list.
  2. **Run Now** on the chosen one: `autod` started, the run lit and done,
     and the row saying so; its **History** sheet with the run.
  3. Its **switch** off: kept in the file, and `autod` says it is off.
  4. **+ New** makes one; **Change** gives it a trigger - every 15 minutes -
     which the list then says; **Add a step**'s sheet keeps an Open of
     Calculator, read back as the step's sentence.
  5. **Chat** (`docs/irc.md` C7), against an IRC server on this Mac
     (`tools/ircpeer.py`, plain text, reached at 10.0.2.2): a network
     written and `chatd` started; a new automation's step **Post to a
     channel** made by name, read back as its sentence, and Run Now says
     its line in #kosmos, as the server hears it; then **Change** makes its
     trigger **When a message mentions me** on that network, its step says
     `{sender} said: {text}` in `{conversation}`, and when ana names dan
     the line comes back - once: a line before it that names nobody, and
     the automation's own answer, which names dan too, fire nothing.
  6. **Script** (A6): Answer's steps shown as the script they are, and
     copied; made a script after its sheet's question; run, done; a mistake
     typed is kept, said and not run; and one with a trigger of its own
     gives the automation that trigger.
  7. **Its file opened**, as Tracker opens one: the automation chosen and
     run.

Usage: run_automationswin.py IMAGE
"""

import os
import random
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import ircpeer                                              # noqa: E402
import scratch                                              # noqa: E402

_DISK = os.path.join(scratch.directory("automationswin"), "disk.img")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "16"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))
os.environ["KOSMOS_DISK"] = _DISK

import run_servers as S                                     # noqa: E402

WRITE = r'''
local A = use("/Kosmos/Libraries/automations.lua")
print("W " .. tostring(A.write{ name = "Answer", when = { kind = "hand" }, steps = {
  { verb = "open", app = "Calculator" }, { verb = "press", app = "Calculator", control = "C" },
  { verb = "press", app = "Calculator", control = "7" }, { verb = "press", app = "Calculator", control = "×" },
  { verb = "press", app = "Calculator", control = "6" }, { verb = "press", app = "Calculator", control = "=" },
  { verb = "read", app = "Calculator", control = "Result", as = "answer" },
  { verb = "notify", title = "The answer is {answer}" } } }))
print("W " .. tostring(A.write{ name = "Good morning", when = { kind = "at", time = "8:00",
  days = { "mon", "tue", "wed", "thu", "fri" } }, steps = { { verb = "notify", title = "Morning" } } }))
'''

# What Tracker does with a double-click: the type's opener, launched with
# the file.
OPENER = ('local ft = use("/Kosmos/Libraries/filetypes.lua")\n'
          'local p = ft.opener(args, fs.getattr(args))\n'
          'print("OPENER " .. tostring(p))\n'
          'if p then fs.send("/Running/wm", { type = "launch", program = p,\n'
          '  args = use("/Kosmos/Libraries/files.lua").quote(args) }) end\n')

# A network for chatd, and chatd started as Chat starts it.
CHAT = r'''
local files = use("/Kosmos/Libraries/files.lua")
files.make_folder("/Home/Chat/Peer")
local ok = fs.write("/Home/Chat/Peer/network", {
  name = "Peer", host = "10.0.2.2", port = PORT, tls = false,
  nick = "dan", user = "dan", realname = "Dan Tester", channels = { "#kosmos" } })
local r = fs.send("/Running/wm", { type = "launch", program = "chatd", wait = false })
print("CHAT " .. tostring(ok) .. " " .. tostring(r and r.ok))
'''

# A step's words typed by name - here rather than at the prompt, where a
# `#` and braces would be the shell's to read.
TYPE = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local a = auto.app("Automations")
local out = {}
for _, f in ipairs(FIELDS) do
  local ok, why = a:type(f[1], f[2])
  out[#out + 1] = tostring(ok and true or why)
end
print("TYPED " .. table.concat(out, " "))
'''


def lua_fields(pairs):
    def q(t):
        return '"' + t.replace("\\", "\\\\").replace('"', '\\"') + '"'
    return "{ " + ", ".join("{ %s, %s }" % (q(k), q(v)) for k, v in pairs) + " }"


# The script's text replaced, as one typed it.
def retyped(text):
    return ('local a = use("/Kosmos/Libraries/automate.lua").app("Automations")\n'
            'print("WROTE " .. tostring(a:type("text/Script", [[%s]])))\n' % text)


BAD = "return automation {\n  when = auto.by_hand(),\n  run = function( end,\n}\n"
GOOD = ('return automation {\n  when = auto.every(25),\n\n  run = function()\n'
        '    auto.notify("Every so often")\n  end,\n}\n')

FILE = ('local a = fs.read("/Home/Automations/" .. (args:gsub(\'"\', "")) .. ".automation")\n'
        'print("FILE " .. tostring(type(a) == "table" and a.on) .. " " ..\n'
        '      tostring(type(a) == "table" and a.when.kind) .. " " ..\n'
        '      tostring(type(a) == "table" and a.when.minutes) .. " " ..\n'
        '      tostring(type(a) == "table" and #a.steps))\n')


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    peer = ircpeer.Peer()
    _, irc_port = peer.start()
    guest = S.boot(image, telnet, web)
    checks, fails, said = 0, [], {}

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(complaint)

    def line(text, since, seconds=30):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            guest._read_available()
            m = re.search(re.escape(text) + r"([^\r\n]*)\r?\n", guest.seen[since:])
            if m:
                return m.group(1)
            time.sleep(0.1)
        return None

    # KOSMOS_SHOTS=DIR keeps a picture of each side, to look at.
    shots = os.environ.get("KOSMOS_SHOTS")

    def shot(name):
        if shots:
            with open(os.path.join(shots, name + ".ppm"), "wb") as f:
                f.write(guest.screendump())

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        def step(words):
            out = session.run("automate " + words).decode(errors="replace")
            said[words] = out
            return out

        session.put(WRITE.encode(), "/Temporary/write.lua")
        session.put(FILE.encode(), "/Temporary/file.lua")
        session.put(retyped(BAD).encode(), "/Temporary/bad.lua")
        session.put(retyped(GOOD).encode(), "/Temporary/good.lua")
        session.put(OPENER.encode(), "/Temporary/opener.lua")
        session.put(CHAT.replace("PORT", str(irc_port)).encode(), "/Temporary/chat.lua")
        session.put(TYPE.replace("FIELDS", lua_fields([
            ("Network", "Peer"), ("Channel or person", "#kosmos"),
            ("Text", "hello from Automations")])).encode(), "/Temporary/post.lua")
        session.put(TYPE.replace("FIELDS", lua_fields([
            ("Channel or person", "{conversation}"),
            ("Text", "{sender} said: {text}")])).encode(), "/Temporary/reply.lua")
        said["write"] = session.run("/Temporary/write.lua").decode(errors="replace")

        # ---- 1: it opens on them ----
        mark = len(guest.seen)
        out = step("open Automations")
        check("open as Automations" in out, "the window did not open: %r" % out)
        opened = line("automations: window at ", mark)
        check(opened is not None and ", 2 listed" in opened, "it did not list the two: %r" % opened)
        out = step("controls Automations")
        for want in ("row/Answer", "row/Good morning", "switch/Answer", "button/Run Now",
                     "button/+ New", "button/Change", "button/Add a step", "button/History"):
            check(re.search("^" + re.escape(want) + r"\s", out, re.M) is not None,
                  "the window did not publish %s: %r" % (want, out[-500:]))

        # Its steps copied as a script, while it is the window in use.
        mark = len(guest.seen)
        step('press Automations "menu/more/Copy as Script"')
        check(line("automations: copied Answer as a script", mark) is not None,
              "Copy as Script copied nothing: %r" % guest.seen[mark:][-600:])

        # ---- 2: Run Now, lit and done ----
        mark = len(guest.seen)
        step("press Automations row/Answer")
        check(line("automations: chose Answer", mark) is not None, "Answer was not chosen")
        out = step('press Automations "Run Now"')
        check("button/Run Now" in out, "Run Now was not pressed: %r" % out)
        ran = line("automations: Answer ran - ", mark, 60)
        check(ran == "done", "the window did not see the run done: %r" % ran)
        out = step("read Automations row/Answer")
        check(re.search(r"ran \d+:\d\d, done", out) is not None, "the row did not say it ran: %r" % out)
        out = step("read Automations step/7")
        check("Read Result in Calculator" in out, "step 7 did not read as its sentence: %r" % out)
        mark = len(guest.seen)
        step("press Automations button/History")
        hist = line("automations: history of Answer, ", mark)
        check(hist == "1 runs", "the history sheet did not have the run: %r" % hist)
        step("press Automations Done")

        # ---- 3: its switch off ----
        out = step("set Automations switch/Answer off")
        check("switch/Answer" in out, "the switch was not set: %r" % out)
        said["file"] = session.run("/Temporary/file.lua Answer").decode(errors="replace")
        check("FILE false hand" in said["file"], "off was not kept in the file: %r" % said["file"])
        time.sleep(1)
        out = step("automations")
        check(re.search(r"^Answer\s+off", out, re.M) is not None, "autod did not say it is off: %r" % out)

        # ---- 4: a new one, its trigger, a step ----
        mark = len(guest.seen)
        step('press Automations "+ New"')
        check(line("automations: kept New automation", mark) is not None, "+ New made nothing")
        mark = len(guest.seen)
        step("press Automations Change")
        check(line("automations: when, hand", mark) is not None, "Change did not open the trigger's sheet")
        out = step('choose Automations "What starts it" "Every so many minutes"')
        check("dropdown/What starts it" in out, "the trigger's kind was not chosen: %r" % out)
        step("type Automations Minutes 15")
        mark = len(guest.seen)
        step("press Automations Keep")
        check(line("automations: kept New automation", mark) is not None, "the trigger was not kept")
        out = step('read Automations "row/New automation"')
        said["file2"] = session.run('/Temporary/file.lua "New automation"').decode(errors="replace")
        check("FILE true every 15" in said["file2"], "every 15 minutes was not kept: %r" % said["file2"])

        mark = len(guest.seen)
        out = step('press Automations "Add a step"')
        check(line("automations: add a step, 17 verbs", mark) is not None, "Add a step offered no verbs")
        mark = len(guest.seen)
        out = step('press Automations "menu/Add a step/Open an application"')
        check(line("automations: editing step 1, open", mark) is not None,
              "choosing Open did not open its sheet: %r" % out)
        step("type Automations Application Calculator")
        mark = len(guest.seen)
        step("press Automations Keep")
        check(line("automations: kept New automation", mark) is not None, "the step was not kept")
        out = step("read Automations step/1")
        check("Open Calculator" in out, "the new step did not read as Open Calculator: %r" % out)

        # ---- 5: Chat - a post, and a mention as a trigger ----
        mark = len(guest.seen)
        said["chat"] = session.run("/Temporary/chat.lua").decode(errors="replace")
        check("CHAT true true" in said["chat"], "chatd was not started: %r" % said["chat"])
        check(line("chatd: Peer: registered as ", mark, 60) == "dan", "chatd did not register as dan")
        check(peer.wait(lambda: peer.member("dan", "#kosmos"), 20), "chatd did not join #kosmos")

        mark = len(guest.seen)
        step('press Automations "+ New"')
        check(line("automations: kept New automation 2", mark) is not None, "the second + New made nothing")
        mark = len(guest.seen)
        out = step('press Automations "menu/Add a step/Post to a channel"')
        check(line("automations: editing step 1, post", mark) is not None,
              "choosing Post to a channel did not open its sheet: %r" % out)
        said["post"] = session.run("/Temporary/post.lua").decode(errors="replace")
        check("TYPED true true true" in said["post"], "the post's words were not typed: %r" % said["post"])
        mark = len(guest.seen)
        step("press Automations Keep")
        check(line("automations: kept New automation 2", mark) is not None, "the post step was not kept")
        out = step("read Automations step/1")
        check("Post to #kosmos on Peer" in out, "the step did not read as its post: %r" % out)

        heard = len(peer.heard)
        mark = len(guest.seen)
        step('press Automations "Run Now"')
        ran = line("automations: New automation 2 ran - ", mark, 60)
        check(ran == "done", "the post did not run done: %r" % ran)
        check(peer.wait_line(lambda n, l: n == "dan" and l == "PRIVMSG #kosmos :hello from Automations",
                             heard, 15) is not None,
              "the server did not hear the post: %r" % [l for _, l in peer.lines(heard)][-10:])

        mark = len(guest.seen)
        step("press Automations Change")
        check(line("automations: when, hand", mark) is not None, "Change did not open the trigger's sheet")
        out = step('choose Automations "What starts it" "When a message mentions me"')
        check("dropdown/What starts it" in out, "the mention trigger was not chosen: %r" % out)
        step("type Automations Network Peer")
        step("press Automations Keep")
        check(line("automations: kept New automation 2", mark) is not None, "the trigger was not kept")
        said["file3"] = session.run('/Temporary/file.lua "New automation 2"').decode(errors="replace")
        check("FILE true mention" in said["file3"], "the mention trigger was not kept: %r" % said["file3"])
        step("press Automations step/1")
        said["reply"] = session.run("/Temporary/reply.lua").decode(errors="replace")
        check("TYPED true true" in said["reply"], "the reply's words were not typed: %r" % said["reply"])
        step("press Automations Keep")
        check(line("autod: told of chat by chatd", mark, 30) is not None, "autod did not watch chatd")

        heard = len(peer.heard)
        mark = len(guest.seen)
        peer.say("#kosmos", "nobody is named in this one")
        peer.say("#kosmos", "dan, are you there?")
        done = line("autod: New automation 2 done in ", mark, 30)
        check(done is not None, "the mention did not run the automation")
        want = "PRIVMSG #kosmos :ana said: dan, are you there?"
        check(peer.wait_line(lambda n, l: n == "dan" and l == want, heard, 15) is not None,
              "the server did not hear the answer: %r" % [l for _, l in peer.lines(heard)][-10:])
        time.sleep(2)
        guest._read_available()
        fired = re.findall(r"autod: New automation 2 queued, ([^\r\n]*)", guest.seen[mark:])
        check(fired == ["a mention from ana"],
              "a mention fired other than once (a line naming nobody, its own answer): %r" % fired)

        # ---- 6: as a script ----
        step("press Automations row/Answer")
        out = step("press Automations segment/Script")
        out = step("read Automations text/Script")
        check('auto.open("Calculator")' in out and 'found.answer = calculator:read("Result")' in out,
              "the steps were not shown as a script: %r" % out)
        shot("automations-as-script")
        step('press Automations "Edit as Script"')
        mark = len(guest.seen)
        out = step('press Automations "button/Edit as Script#2"')
        check(line("automations: Answer is a script now", mark) is not None, "it was not made a script: %r" % out)
        mark = len(guest.seen)
        step('press Automations "Run Now"')
        ran = line("automations: Answer ran - ", mark, 60)
        check(ran == "done", "the script did not run done: %r" % ran)
        time.sleep(1)
        shot("automations-script")

        said["bad"] = session.run("/Temporary/bad.lua").decode(errors="replace")
        check("WROTE text/Script" in said["bad"], "the script was not typed: %r" % said["bad"])
        mark = len(guest.seen)
        step('press Automations "Run Now"')
        check(line("automations: kept Answer", mark) is not None, "a script with a mistake was not kept")
        check(line("automations: run now", mark, 3) is None, "a script with a mistake was run")
        shot("automations-script-mistake")
        said["good"] = session.run("/Temporary/good.lua").decode(errors="replace")
        mark = len(guest.seen)
        step("press Automations row/Answer")
        check(line("automations: kept Answer", mark) is not None, "leaving a script did not keep it")
        said["file4"] = session.run("/Temporary/file.lua Answer").decode(errors="replace")
        check("FILE false every 25 0" in said["file4"], "the script's trigger was not taken: %r" % said["file4"])

        # ---- 7: its file opened, as Tracker opens it: chosen and run ----
        mark = len(guest.seen)
        said["open file"] = session.run("/Temporary/opener.lua /Home/Automations/Answer.automation")\
            .decode(errors="replace")
        check("OPENER automations" in said["open file"],
              "Tracker would not open an .automation with Automations: %r" % said["open file"])
        check(line("automations: opened Answer from its file", mark) is not None,
              "opening Answer's file did not choose it: %r" % said["open file"])
        check(line("automations: Answer ran - ", mark, 60) == "done",
              "opening Answer's file did not run it")
    except Exception as e:                  # noqa: BLE001 - said below
        check(False, "the steps stopped: %s: %s" % (type(e).__name__, str(e)[:500]))
    finally:
        transcript = guest.seen
        guest.close()
        peer.stop()

    if fails:
        print("FAIL: %d of %d checks on the Automations window:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        for k, v in said.items():
            print("  %s: %r" % (k, v[-300:]))
        print("--- the guest said ---\n" + transcript[-3000:])
        return 1

    print("PASS: %d checks on the Automations window (opened on two, its controls published; "
          "Run now ran Answer, lit and done, the row and the history saying so; its switch "
          "off kept and told to autod; + New, Change to every 15 minutes, Add a step's Open of "
          "Calculator kept, all by name; a post to #kosmos made and run, heard by the IRC server, "
          "then fired by a mention of dan and by nothing else; its steps shown and copied as a script, "
          "made one, run, a mistake said and its own trigger taken; its file opened as Tracker opens it, "
          "chosen and run)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

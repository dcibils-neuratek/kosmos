#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A person asked before a program uses another's window (`docs/automations.md`
A5), in one boot with a disk for /Home:

  1. what is typed at the prompt is not asked about;
  2. an automation's first press opens the question, `autod` answers others
     meanwhile, and Allow lets the run go on;
  3. the next run is not asked;
  4. a program from /Home is asked for by its own name, cannot answer or
     press the question itself, and Don't Allow refuses it from then on;
  5. it is refused as well when it starts `automate` to press for it, itself
     or through the window manager, or names the control by a longer path;
  6. Preferences' switch takes the automations' permission back.

Usage: run_consent.py IMAGE [SHOTS]
"""

import os
import random
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

_DISK = os.path.join(scratch.directory("consent"), "disk.img")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "16"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))
os.environ["KOSMOS_DISK"] = _DISK

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

WRITE = r'''
local automations = use("/Kosmos/Libraries/automations.lua")
print("WROTE " .. tostring(automations.write{ name = "Sums", when = { kind = "hand" }, steps = {
  { verb = "press", app = "Calculator", control = "7" } } }))
automations.write{ name = "Script", when = { kind = "hand" }, steps = {}, script =
  'return automation { when = auto.by_hand(), run = function() auto.app("Calculator"):press("C") end }' }
'''

# A program of a person's: each word says what it tries.
STRANGER = r'''
-- kosmos: name Stranger
local auto = use("/Kosmos/Libraries/automate.lua")
auto.ANSWER = 45

local function say(what, ok, why) print(("%s %s: %s"):format(what, ok and "done" or "refused", tostring(why))) end

if args == "press" then
  say("PRESS", auto.app("Calculator"):press("8"))
elseif args == "answer" then
  local r, why = fs.send("/Running/wm", { type = "drive_answer", on = true })
  say("ANSWER", r and r.ok, why or (r and r.error))
  local sheet = auto.app("Automations")
  local r2, why2 = fs.send(sheet.path .. "/controls/button/Allow", { type = "press" })
  say("SHEET", r2 and r2.ok, why2 or (r2 and r2.error))
elseif args == "path" then
  local app = auto.app("Calculator")
  local r, why = fs.send(app.path .. "/x/controls/button/8", { type = "press" })
  say("PATH", r and r.ok, why or (r and r.error))
elseif args == "launch" then
  local r = fs.send("/Running/wm", { type = "launch", program = "automate", args = "press Calculator 8" })
  print("LAUNCHED " .. tostring(r and r.ok))
elseif args == "run" then
  say("RUN", auto.run("automate", "press Calculator 8"))
end
'''


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    shots = sys.argv[2] if len(sys.argv) > 2 else None
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)

    R.X86_ARGS = R.without_word(R.X86_ARGS, "consent")
    R.QEMU_ARGS = R.without_word(R.QEMU_ARGS, "consent")
    guest = S.boot(image, telnet, web)
    checks, fails = 0, []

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

    def shot(name):
        if shots:
            with open(os.path.join(shots, name + ".ppm"), "wb") as f:
                f.write(guest.screendump())

    def result():
        return session.run("automate read Calculator Result").decode(errors="replace").strip()

    def click(x, y):
        w, h = R.parse_ppm(guest.screendump())[:2]
        guest.mouse_to(x * 32767 // w, y * 32767 // h)
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)

    def question(mark, name):
        """The sheet, waited for: where Don't Allow and Allow are."""
        place = line("wm: window Automations at ", mark, 40)
        spots = line("allowdrive: asks at ", mark, 20)
        if not (place and spots):
            return None
        x, y = map(int, re.match(r"(\d+),(\d+)", place).groups())
        dx, dy, ax, ay = map(int, re.match(r"(\d+),(\d+) and (\d+),(\d+)", spots).groups())
        time.sleep(1.0)
        shot(name)
        down = 46                       # its header
        return (x + dx, y + down + dy), (x + ax, y + down + ay)

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(WRITE.encode(), "/Temporary/write.lua")
        session.put(STRANGER.encode(), "/Home/stranger.lua")
        check("WROTE true" in session.run("/Temporary/write.lua").decode(errors="replace"),
              "the automation was not written")
        session.run("automate open Calculator")
        session.put(b"fs.send('/Running/wm', { type = 'launch', program = 'autod' })", "/Temporary/autod.lua")
        session.run("/Temporary/autod.lua")
        check(line("autod: 2 automation", 0) is not None, "autod did not start")

        # ---- 1: the prompt ----
        said = session.run("automate press Calculator 5").decode(errors="replace")
        check(result().endswith("5"), "a press typed at the prompt did not work: %r, %r" % (said, result()))
        check("wm: asking whether" not in guest.seen, "a press typed at the prompt was asked about")

        # ---- 2: an automation, asked and allowed ----
        mark = len(guest.seen)
        session.run("automate automation Sums")
        check(line("wm: asking whether ", mark) == "Automations may use Calculator",
              "the automation's first press was not asked about")
        spots = question(mark, "asked")
        check(spots is not None, "the question had no window")
        started = time.monotonic()
        listed = session.run("automate automations").decode(errors="replace")
        check("Sums" in listed and time.monotonic() - started < 5,
              "autod answered nobody while it waited: %r" % listed)
        check(result().endswith("5"), "the press was made before the answer: %r" % result())
        if spots:
            click(*spots[1])
        check(line("wm: Automations may use ", mark, 15) == "Calculator", "Allow was not taken")
        check(line("autod: Sums done in ", mark) is not None, "the run did not go on after Allow")
        check(result().endswith("57"), "the automation's press did nothing: %r" % result())

        # ---- 3: not asked again ----
        mark = len(guest.seen)
        session.run("automate automation Sums")
        check(line("autod: Sums done in ", mark) is not None, "the second run did not finish")
        check("wm: asking whether" not in guest.seen[mark:], "the second run was asked about")

        # One written as Lua runs in a process of its own, and is Automations'
        # as the rest are.
        session.run("automate automation Script")
        check(line("autod: Script done in ", mark) is not None, "a script did not run as Automations")
        check("wm: asking whether" not in guest.seen[mark:], "a script was asked about apart")
        session.run("automate press Calculator 7")

        # ---- 4: somebody's program ----
        mark = len(guest.seen)
        before = result()
        fs = "fs.send('/Running/wm', { type = 'launch', program = '/Home/stranger.lua', args = 'press', wait = false })"
        session.put(fs.encode(), "/Temporary/go.lua")
        session.run("/Temporary/go.lua")
        check(line("wm: asking whether ", mark) == "Stranger may use Calculator",
              "a program from /Home was not asked about by its name")
        spots = question(mark, "stranger")
        said = session.run("/Home/stranger.lua answer").decode(errors="replace")
        check("ANSWER refused" in said, "a program answered the question for itself: %r" % said)
        check("SHEET refused: only a person answers this" in said, "a program pressed Allow itself: %r" % said)
        if spots:
            click(*spots[0])
        check(line("wm: Stranger may not use ", mark, 15) == "Calculator", "Don't Allow was not taken")
        check(line("PRESS refused: ", mark, 15) is not None, "the refused press was not told")

        # ---- 5: and by another way round ----
        mark = len(guest.seen)
        for word, wanted in (("press", "PRESS refused"), ("path", "PATH refused"), ("run", "RUN refused")):
            said = session.run("/Home/stranger.lua " + word).decode(errors="replace")
            check(wanted in said or word == "run", "%s went through: %r" % (word, said))
        session.run("/Home/stranger.lua launch")
        time.sleep(3)
        check(result() == before, "a refused program's press arrived: %r, then %r" % (before, result()))
        check("wm: asking whether" not in guest.seen[mark:], "a refused program was asked about again")

        # ---- 6: taken back in Preferences ----
        mark = len(guest.seen)
        session.put(b"fs.send('/Running/wm', { type = 'launch', program = 'preferences', args = 'automation' })",
                    "/Temporary/page.lua")
        session.run("/Temporary/page.lua")
        check(line("wm: window Preferences at ", mark) is not None, "Preferences did not open")
        time.sleep(1.5)
        shot("preferences")
        said = session.run("automate set Preferences switch/Calculator off").decode(errors="replace")
        kept = session.run("cat /Home/Preferences/automation").decode(errors="replace")
        check(len(re.findall(r"on\s*=\s*false", kept)) == 2, "the switch was not kept: %r, %r" % (said, kept))
        mark = len(guest.seen)
        session.run("automate automation Sums")
        failed = line("autod: Sums failed - ", mark)
        check(failed is not None and "Automations may not use Calculator" in failed,
              "the automation ran after its permission was taken back: %r" % failed)
        session.close()
    finally:
        guest.close()

    if fails:
        print("FAIL: %d of %d checks on consent:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        print("--- the guest said ---\n" + guest.seen[-3500:])
        return 1

    print("PASS: %d checks on consent (the prompt not asked about; an automation asked once, waiting while it "
          "answers others; a program from /Home by its name, unable to answer for itself, refused every way "
          "round; and taken back in Preferences)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

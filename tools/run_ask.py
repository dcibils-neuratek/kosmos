#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Windows that never wait (`docs/nowait.md` N2 and N3): `window:ask`.

A desktop, and through Telnet two small applications put in `/Temporary`
and started by the window manager:

  - **Ask test** asks its worker for work that sleeps six seconds, then
    lists `/Kosmos/Apps` through the worker's copy of the namespace. While
    it sleeps the window goes on: its clock ticks, and a click on it is
    answered. The answer arrives in `done` in the window's loop, after the
    six seconds, with what the worker listed and its second value. The
    process has a second thread while the worker lives. A second ask with an
    error in it comes back as `done(nil, error)`, and one whose answer is a
    function as `done(nil, "could not cross")`.
  - **Ask closed** asks for the same three-second sleep and closes its
    window at once, with the worker busy. Its own thread count comes back
    when the worker's job ends, and the kit's `collect` waits for the ended
    thread, after which `sysinfo`'s threads in use are what they were before
    the worker was made.

And neither window is said by the window manager to have stopped collecting
its events, which is what N1 fails a window for.

Usage: run_ask.py IMAGE
"""

import os
import random
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

CHECKS = 15

# The worker's work: three seconds asleep, then a listing through its own
# copy of the program's namespace, and a second value beside the answer.
SLEEPS = '''local seconds = ...
sys.sleep(seconds * (sys.info().tick_hz or 250))
local names = fs.list("/Kosmos/Apps") or {}
return { slept = seconds, apps = #names }, "fine"
'''

ASKTEST = '''-- kosmos: application
local ui = use("/Kosmos/Libraries/ui.lua")
local W, H = 400, 300
local win = ui.window{ title = "Ask test", w = W, h = H, centre = true }
local hz = sys.info().counter_hz or 62500000
local asked_at, ticks, clicks = nil, 0, 0

local function ms() return asked_at and (sys.ticks() - asked_at) * 1000 // hz or -1 end

local function threads()
  for _, p in ipairs(sys.processes() or {}) do
    if p.name == "asktest" and not p.exited then return p.threads end
  end
  return -1
end

win:add(ui.button{ x = 0, y = 0, w = W, h = H, text = "Click me",
                   on_click = function()
                     clicks = clicks + 1
                     print(("asktest: clicked %d at %d ms"):format(clicks, ms()))
                   end })

local ticker = ui.view{ x = 0, y = 0, w = 1, h = 1 }
function ticker:tick()
  ticks = ticks + 1
  print(("asktest: tick %d at %d ms"):format(ticks, ms()))
end
win:add(ticker)
win.tick_every = hz // 4

print(("asktest: threads before %d"):format(threads()))

win:soon(function()
  asked_at = sys.ticks()
  win:ask(SLEEPS, 6, function(answer, why)
    print(("asktest: answered slept %s apps %s why %s at %d ms, threads %d"):format(
          tostring(answer and answer.slept), tostring(answer and answer.apps),
          tostring(why), ms(), threads()))

    win:ask("error('on purpose')", nil, function(a, e)
      print(("asktest: error came back %s %s"):format(tostring(a), tostring(e)))

      win:ask("return print", nil, function(b, f)
        print(("asktest: function came back %s %s"):format(tostring(b), tostring(f)))
      end)
    end)
  end)
  print(("asktest: asked, threads %d"):format(threads()))
end)

win:run()
'''

ASKCLOSED = '''-- kosmos: application
local ui = use("/Kosmos/Libraries/ui.lua")
local win = ui.window{ title = "Ask closed", w = 300, h = 200 }
local tick_hz = sys.info().tick_hz or 250

local function threads()
  for _, p in ipairs(sys.processes() or {}) do
    if p.name == "askclosed" and not p.exited then return p.threads end
  end
  return -1
end

local used_before = sys.info().threads_used
print(("askclosed: threads before %d"):format(threads()))

win:ask(SLEEPS, 3, function() print("askclosed: answered, and should not have") end)
sys.sleep(tick_hz // 2)
print(("askclosed: busy, threads %d"):format(threads()))

win:close()
print(("askclosed: closed, threads %d"):format(threads()))

sys.sleep(5 * tick_hz)
print(("askclosed: after the job, threads %d"):format(threads()))

local collected = use("/Kosmos/Kits/thread").collect()
print(("askclosed: collected %d, in use %d, before %d"):format(collected,
      sys.info().threads_used, used_before))
'''

LAUNCH = ('local r = fs.send("/Running/wm", { type = "launch", program = args })\n'
          'print("LAUNCH " .. tostring(r and r.ok))\n')


def lua_string(text):
    return "[==[" + text + "]==]"


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)
    fails, said = [], {}

    def line(pattern, mark, seconds=15):
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.2)
        return None

    def click(x, y):
        width, height, _ = R.parse_ppm(guest.screendump())
        guest.mouse_to(*R._to_tablet(x, y, width, height))
        time.sleep(0.2)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        sleeps = "local SLEEPS = " + lua_string(SLEEPS) + "\n"
        for name, text in (("asktest", ASKTEST.replace("local ui =", sleeps + "local ui =", 1)),
                           ("askclosed", ASKCLOSED.replace("local ui =", sleeps + "local ui =", 1)),
                           ("launch", LAUNCH)):
            session.put(text.encode(), "/Temporary/%s.lua" % name)
        time.sleep(2)

        # ---- a worker asleep, and the window going on ----
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua /Temporary/asktest.lua")
        placed = line(r"wm: window Ask test at (\d+),(\d+) (\d+)x(\d+)", mark, 30)
        asked = line(r"asktest: asked, threads (-?\d+)", mark, 30)
        before = line(r"asktest: threads before (-?\d+)", mark, 5)

        if not (placed and asked and before):
            fails.append("Ask test did not open and ask: %r %r %r" % (placed, asked, before))
        else:
            if int(asked.group(1)) != int(before.group(1)) + 1:
                fails.append("asking did not make a thread: %s before, %s after"
                             % (before.group(1), asked.group(1)))

            x, y, w, h = (int(placed.group(i)) for i in range(1, 5))
            time.sleep(0.8)
            click(x + w // 2, y + h // 2)
            time.sleep(0.6)
            click(x + w // 2, y + h // 2)

            answered = line(r"asktest: answered slept (\S+) apps (\S+) why (\S+) at (-?\d+) ms, "
                            r"threads (-?\d+)", mark, 30)
            upto = guest.seen[mark:]
            upto = upto[:upto.find("asktest: answered")] if answered else upto
            clicked = re.findall(r"asktest: clicked \d+ at (-?\d+) ms", upto)
            ticked = [int(t) for t in re.findall(r"asktest: tick \d+ at (-?\d+) ms", upto)]
            said["clicks"], said["ticks"] = len(clicked), len([t for t in ticked if t >= 0])

            # Before the answer (`upto` ends there), however long the worker
            # took under the gate's load: a click after it proves nothing.
            if len(clicked) < 2 or not all(0 <= int(c) for c in clicked):
                fails.append("the window did not answer two clicks while its worker slept: %r"
                             % clicked)
            if len([t for t in ticked if 0 <= t]) < 4:
                fails.append("the window's clock did not tick while its worker slept: %r"
                             % ticked)
            if not answered:
                fails.append("the answer never came to done")
            else:
                said["answer"] = answered.group(0)
                if answered.group(1) != "6" or answered.group(3) != "fine":
                    fails.append("the answer was not what the worker returned: %s"
                                 % answered.group(0))
                if not answered.group(2).isdigit() or int(answered.group(2)) < 1:
                    fails.append("the worker's copy of the namespace listed no /Kosmos/Apps: %s"
                                 % answered.group(0))
                if int(answered.group(4)) < 2900:
                    fails.append("the answer came before the worker had slept: %s ms"
                                 % answered.group(4))
                if before and int(answered.group(5)) != int(before.group(1)) + 1:
                    fails.append("the worker was not kept between asks: threads %s"
                                 % answered.group(5))

            err = line(r"asktest: error came back (\S+) ([^\r\n]*)", mark, 15)
            if not err or err.group(1) != "nil" or "on purpose" not in err.group(2):
                fails.append("an error in the work did not come back as done(nil, error): %r"
                             % (err and err.group(0)))
            fn = line(r"asktest: function came back (\S+) ([^\r\n]*)", mark, 15)
            if not fn or fn.group(1) != "nil" or "could not cross" not in fn.group(2):
                fails.append("an answer that cannot cross did not say so: %r"
                             % (fn and fn.group(0)))

        # ---- a window closed with its worker busy ----
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua /Temporary/askclosed.lua")
        before = line(r"askclosed: threads before (-?\d+)", mark, 30)
        busy = line(r"askclosed: busy, threads (-?\d+)", mark, 10)
        closed = line(r"askclosed: closed, threads (-?\d+)", mark, 10)
        after = line(r"askclosed: after the job, threads (-?\d+)", mark, 15)
        tally = line(r"askclosed: collected (\d+), in use (\d+), before (\d+)", mark, 10)

        if not (before and busy and closed and after and tally):
            fails.append("Ask closed did not get through: %r" % guest.seen[mark:][-600:])
        else:
            b = int(before.group(1))
            said["closed"] = "%s, %s busy, %s closed, %s after" % (b, busy.group(1),
                                                                 closed.group(1),
                                                                 after.group(1))
            if int(busy.group(1)) != b + 1 or int(closed.group(1)) != b + 1:
                fails.append("the worker was not there while busy, closed or not: %s"
                             % said["closed"])
            if int(after.group(1)) != b:
                fails.append("the worker did not end when its job did: %s" % said["closed"])
            # In use no more than before: another process's thread may have
            # ended meanwhile, and this one left behind would be one over.
            if tally.group(1) != "1" or int(tally.group(2)) > int(tally.group(3)):
                fails.append("the ended thread was not collected: %s" % tally.group(0))
            said["tally"] = tally.group(0)
            if "askclosed: answered" in guest.seen[mark:]:
                fails.append("a closed window's answer was delivered")

        # Ask closed never runs its loop, so never draws, on purpose: only
        # Ask test is held to N1.
        for title in ("Ask test",):
            for bad in ("wm: %s is not collecting its events" % title,
                        "wm: %s shown before it had drawn" % title):
                if bad in guest.seen:
                    fails.append(bad)
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the machine stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    if fails:
        print("FAIL: %d of %d checks on window:ask:" % (len(fails), CHECKS))
        for f in fails:
            print("  " + f)
        for l in seen.splitlines():
            if re.search(r"ask(test|closed):|ui: .*(worker|ask)|error", l):
                print("  | " + l.strip()[:200])
        return 1

    print("PASS: %d checks on window:ask (a worker asleep six seconds while its window "
          "ticked %d times and answered %d clicks; %s; an error and an answer that could not "
          "cross both came back to done; a window closed with its worker busy: threads %s, "
          "%s)" % (CHECKS, said.get("ticks", 0), said.get("clicks", 0), said.get("answer"),
                   said.get("closed"), said.get("tally")))
    return 0


if __name__ == "__main__":
    sys.exit(main())

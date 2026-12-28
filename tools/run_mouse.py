#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Preferences' Mouse page (`roadmap.md` 6zi, `docs/preferences.html`):
the pointer's speed and the double click's.

Diego, 27 September 2026: "preferences app need a mouse setting panel
(pointer speed, mouse click speed)". Two boots on one disk:

  1. **With the tablet**, as every suite has it: the page opens on Mouse; the
     pointer's row says a tablet has no speed rather than offering a slider;
     the folder opens on a double click at the second the kit has always
     had; the double-click slider pressed at its fast end writes 200 ms,
     the window manager says so, and every window is told - the folder,
     which counts with the kit's span as every window does, no longer opens
     for two presses that the slow span took.
  2. **With a PS/2 mouse alone**, which is relative, as the M700's is: the
     speed written at the end of the first boot and the double click from
     its slider are applied when the desktop starts - a speed outliving a
     restart, which `pointer`'s never did - the page has a speed slider,
     and a speed asked of the window manager reaches the board.

Usage: run_mouse.py IMAGE
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

# A disk for /Home, so what the first boot writes is there for the second.
# Named before `run_screenshot` is imported, which reads KOSMOS_DISK once.
import scratch                                              # noqa: E402

_DISK = os.path.join(scratch.directory("mouse"), "disk.img")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "32"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))
os.environ["KOSMOS_DISK"] = _DISK

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

# Appearance, the page taller than its window: the scrollbar a machine with
# no wheel scrolls it by (Diego, 11 October: "It does not have a scroll bar",
# "It should").
LOOKS = ('local r = fs.send("/Running/wm", { type = "launch", '
         'program = "/Kosmos/Apps/preferences.lua", args = "appearance" })\n'
         'print("LOOKS " .. tostring(r and r.ok))\n')
PREFS = ('local r = fs.send("/Running/wm", { type = "launch", '
         'program = "/Kosmos/Apps/preferences.lua", args = "mouse" })\n'
         'print("PREFS " .. tostring(r and r.ok))\n')
# What the file keeps, and the speed the window manager answers with.
KEPT = ('local f = fs.read("/Home/Preferences/mouse")\n'
        'print(("KEPT %s %s"):format(tostring(type(f) == "table" and f.speed), '
        'tostring(type(f) == "table" and f.double_click_ms)))\n')
# The speed, as Preferences' slider would set it on a mouse: kept for the
# next boot.
KEEP_SPEED = ('local prefs = use("/Kosmos/Libraries/prefs.lua")\n'
              'local f = prefs.read("mouse") or {}\n'
              'f.speed = 60\n'
              'print("KEEP " .. tostring(prefs.write("mouse", f)))\n'
              # And focus following the pointer, as Preferences keeps it, for
              # the second boot to start with (Diego, 10 October: "i have to
              # enable it again every reboot").
              'local a = prefs.read("appearance") or {}\n'
              'a.focus_follows, a.focus_delay_ms = true, 250\n'
              'print("KEEP FOCUS " .. tostring(prefs.write("appearance", a)))\n')
# What the running window manager has in force: focus following the pointer.
FOCUS = ('local r = fs.send("/Running/wm", { type = "keys" }) or {}\n'
         'print(("FOCUS %s %s"):format(tostring(r.focus_follows), tostring(r.focus_delay_ms)))\n')
# The Keyboard page (`docs/keys.md` K4), and what its file keeps.
KBD = ('local r = fs.send("/Running/wm", { type = "launch", '
       'program = "/Kosmos/Apps/preferences.lua", args = "keyboard" })\n'
       'print("KBD " .. tostring(r and r.ok))\n')
KEPT_KBD = ('local f = fs.read("/Home/Preferences/keyboard")\n'
            'print(("KB %s %s"):format(tostring(type(f) == "table" and f.layout), '
            'tostring(type(f) == "table" and f.repeat_interval_ms)))\n')
ASK = ('local r = fs.send("/Running/wm", { type = "mouse", speed = 48 })\n'
       'print(("ASKED %s %s %s"):format(tostring(r and r.ok), tostring(r and r.speed), '
       'tostring(sys.pointer_speed())))\n')


def first(image, fails, said):
    """The tablet: the page, the folder, the double click made fast."""
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web)

    size = {}

    def click(x, y):
        guest.mouse_to(*R._to_tablet(x, y, size["w"], size["h"]))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)

    # Two presses where the pointer is, this far apart: under the slow span
    # one double click, under the fast one two clicks.
    def twice(x, y, apart=0.45):
        click(x, y)
        time.sleep(apart)
        guest.mouse_button(True)
        time.sleep(0.05)
        guest.mouse_button(False)

    def found(pattern, since, seconds=30):
        deadline = time.time() + seconds

        while time.time() < deadline:
            guest._read_available()
            # Whole lines only: the last may still be arriving.
            m = re.findall(pattern, guest.seen[since:guest.seen.rfind("\n") + 1])

            if m:
                return m[-1]

            time.sleep(0.3)

        return None

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        size["w"], size["h"] = R.parse_ppm(guest.screendump())[:2]

        for name, text in (("prefs", PREFS), ("kept", KEPT), ("keep", KEEP_SPEED),
                           ("looks", LOOKS), ("kbd", KBD), ("keptkbd", KEPT_KBD)):
            session.put(text.encode(), "/Temporary/%s.lua" % name)

        mark = len(guest.seen)
        session.run("/Temporary/prefs.lua")
        win = found(r"wm: window Preferences at (\d+),(\d+)", mark)
        slider = found(r"preferences slider: double_click_ms at (\d+),(\d+), (\d+) wide", mark)
        folder = found(r"preferences folder at (\d+),(\d+)", mark)
        time.sleep(1)
        guest._read_available()
        said["speed slider on a tablet"] = "preferences slider: speed at" in guest.seen[mark:]

        if not (win and slider and folder):
            fails.append("the Mouse page did not open with its slider and folder: %r %r %r"
                         % (win, slider, folder))
            return

        wx, wy = int(win[0]), int(win[1])
        fx, fy = wx + int(folder[0]), wy + int(folder[1])

        # A double click at the second the kit has always had: opens.
        mark = len(guest.seen)
        twice(fx, fy)
        said["opened"] = found(r"preferences: the folder (opened)", mark, 10)

        # The slider at its fast end: 200 ms, written, and every window told.
        mark = len(guest.seen)
        click(wx + int(slider[0]) + int(slider[2]) - 2, wy + int(slider[1]))
        said["fast"] = found(r"preferences: double_click_ms (\d+)", mark, 10)
        said["told"] = found(r"wm: mouse (double click \d+ ms)", mark, 10)
        said["kept"] = session.run("/Temporary/kept.lua").decode(errors="replace")

        # The same two presses, which the slow span took as one double click
        # and the fast one takes as two: the folder stays open.
        time.sleep(1)
        mark = len(guest.seen)
        twice(fx, fy)
        time.sleep(3)
        guest._read_available()
        said["closed at the fast span"] = "the folder closed" in guest.seen[mark:]

        said["keep"] = session.run("/Temporary/keep.lua").decode(errors="replace")

        # Appearance, dragged by its scrollbar's thumb: the page follows.
        mark = len(guest.seen)
        session.run("/Temporary/looks.lua")
        win = found(r"wm: window Preferences at (\d+),(\d+)", mark)
        thumb = found(r"preferences scrollbar: thumb at (\d+),(\d+), (\d+) tall, 0 of (\d+)", mark)
        said["thumb"] = thumb

        if win and thumb:
            time.sleep(1)
            tx, ty = int(win[0]) + int(thumb[0]), int(win[1]) + int(thumb[1])
            guest.mouse_to(*R._to_tablet(tx, ty, size["w"], size["h"]))
            time.sleep(0.3)
            mark = len(guest.seen)
            guest.mouse_button(True)
            time.sleep(0.1)

            # Down, and drifting left off the bar as a hand does.
            for step in range(1, 9):
                guest.mouse_to(*R._to_tablet(tx - 3 * step, ty + 15 * step, size["w"], size["h"]))
                time.sleep(0.1)

            guest.mouse_button(False)

            # Where the drag ends, not its first step: a window still making
            # its wallpapers' thumbnails, 280 ms each, takes the drag a step
            # a pass, and the first line said was 32 while the rest queued
            # (0.11.500's prepush). Read until the page is far enough down or
            # has said nothing new for two seconds.
            said["scrolled"], last, quiet = None, None, time.time()
            deadline = time.time() + 15
            while time.time() < deadline:
                got = found(r"preferences: scrolled to (\d+) of (\d+)", mark, 0.3)
                if got != last:
                    last, quiet = got, time.time()
                said["scrolled"] = got
                if (got and int(got[0]) >= 60) or (got and time.time() - quiet > 2):
                    break

        keyboard_page(guest, session, click, found, size, said)
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the first boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        said["first seen"] = guest.seen
        guest.close()


def keyboard_page(guest, session, click, found, size, said):
    """The Keyboard page: Spanish chosen, á typed by its dead key, repeat
    made fast, and both kept."""
    mark = len(guest.seen)
    session.run("/Temporary/kbd.lua")
    win = found(r"wm: window Preferences at (\d+),(\d+)", mark)
    layouts = found(r"preferences keyboard: layouts ([^\r\n]*)", mark)
    said["kbd page"] = bool(win and layouts)

    if not (win and layouts):
        return

    time.sleep(1)
    wx, wy = int(win[0]), int(win[1])
    places = dict((m[0], (int(m[1]), int(m[2])))
                  for m in re.findall(r"([\w-]+) at (\d+),(\d+)", layouts))
    rate = found(r"preferences slider: repeat_interval_ms at (\d+),(\d+), (\d+) wide", mark, 10)
    said["kbd rate at"] = rate
    said["kbd window"] = win

    # The rate first, while the page is US's and the slider in the window:
    # Spanish's dead keys make the page longer.
    if rate:
        mark = len(guest.seen)
        click(wx + int(rate[0]) + int(rate[2]) - 2, wy + int(rate[1]))
        said["kbd repeat"] = found(r"wm: keys repeat after (\d+ ms, every \d+ ms)", mark, 10)

    mark = len(guest.seen)
    click(wx + places["es"][0], wy + places["es"][1])
    said["kbd chose"] = found(r"wm: the keyboard types ([^\r\n]*)", mark, 10)
    field = found(r"preferences keyboard: field at (\d+),(\d+)", mark, 10)

    if field:
        time.sleep(1)
        click(wx + int(field[0]), wy + int(field[1]))
        time.sleep(0.5)
        mark = len(guest.seen)
        guest.sendkey("apostrophe")
        said["kbd waits"] = found(r"preferences keyboard: (\S+) waiting", mark, 10)

        if os.environ.get("KOSMOS_KBD_SHOT"):
            time.sleep(0.5)
            with open(os.environ["KOSMOS_KBD_SHOT"] + ".waiting", "wb") as f:
                f.write(guest.screendump())

        guest.sendkey("a")
        said["kbd typed"] = found(r"preferences keyboard: typed ([^\r\n]*)", mark, 10)

    if os.environ.get("KOSMOS_KBD_SHOT"):
        with open(os.environ["KOSMOS_KBD_SHOT"], "wb") as f:
            f.write(guest.screendump())

    said["kbd kept"] = session.run("/Temporary/keptkbd.lua").decode(errors="replace")


def second(image, fails, said):
    """A PS/2 mouse alone: both settings applied at the desktop's start."""
    telnet, web = scratch.port(), scratch.port()
    saved = list(R.X86_ARGS)
    i = R.X86_ARGS.index("virtio-tablet-pci")
    del R.X86_ARGS[i - 1:i + 1]
    # And no word about the bar, which the harness gives every other guest:
    # this machine starts as a person's does, with the default (Diego, 12
    # October: "by default the bottom bar should be in the bottom setting,
    # not top and floating"; and on 29 November: "the default desktop is
    # astra, with the new starlight theme and bottom centred bar and
    # floating dock").
    j = R.X86_ARGS.index("name=opt/kosmos/bar,string=top")
    del R.X86_ARGS[j - 1:j + 1]

    try:
        guest = S.boot(image, telnet, web)
    finally:
        R.X86_ARGS[:] = saved

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        guest._read_available()
        # Waited for: the Deskbar says how it placed itself a moment after
        # its window appears, later under load.
        deadline = time.time() + 15
        while time.time() < deadline and "deskbar: a dock" not in guest.seen \
                and "deskbar: across the top" not in guest.seen:
            time.sleep(0.3)
            guest._read_available()
        said["default bar"] = "deskbar: a dock, floating" in guest.seen
        m = re.findall(r"wm: mouse ([^\n]*)", guest.seen)
        said["at the start"] = m[0].strip() if m else None

        session = S.connect(telnet)

        for name, text in (("prefs", PREFS), ("ask", ASK), ("focus", FOCUS),
                           ("keptkbd", KEPT_KBD)):
            session.put(text.encode(), "/Temporary/%s.lua" % name)

        mark = len(guest.seen)
        session.run("/Temporary/prefs.lua")
        deadline = time.time() + 30

        while time.time() < deadline and "preferences slider: speed at" not in guest.seen[mark:]:
            time.sleep(0.3)
            guest._read_available()

        said["speed slider on a mouse"] = "preferences slider: speed at" in guest.seen[mark:]
        said["asked"] = session.run("/Temporary/ask.lua").decode(errors="replace")
        said["focus at the start"] = session.run("/Temporary/focus.lua").decode(errors="replace")
        said["kbd at the start"] = session.run("/Temporary/keptkbd.lua").decode(errors="replace")
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the second boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        said["second seen"] = guest.seen
        guest.close()


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    fails, said = [], {}

    first(image, fails, said)
    second(image, fails, said)

    if said.get("speed slider on a tablet") is not False:
        fails.append("a tablet was offered a speed slider that moves nothing")
    if said.get("opened") != "opened":
        fails.append("a double click on the folder at the slow span did not open it")
    if said.get("fast") != "200" or said.get("told") != "double click 200 ms":
        fails.append("the slider's fast end was not written and told: %r, %r"
                     % (said.get("fast"), said.get("told")))
    if "KEPT nil 200" not in said.get("kept", ""):
        fails.append("the double click was not kept in /Home/Preferences/mouse: %r"
                     % said.get("kept", "")[-200:])
    if said.get("closed at the fast span") is not False:
        fails.append("two presses the fast span takes as two still closed the folder")
    if "KEEP true" not in said.get("keep", ""):
        fails.append("the speed could not be written for the second boot: %r"
                     % said.get("keep", "")[-200:])
    if said.get("at the start") != "speed 60, double click 200 ms":
        fails.append("the desktop did not apply the mouse settings it was left with: %r"
                     % said.get("at the start"))
    if "FOCUS true 250" not in said.get("focus at the start", ""):
        fails.append("focus following the pointer, kept by the first boot, was not on at the "
                     "second's start: %r" % said.get("focus at the start"))
    if said.get("default bar") is not True:
        fails.append("a machine with nothing saved did not start with the bar at the bottom, "
                     "floating")
    if said.get("speed slider on a mouse") is not True:
        fails.append("a relative mouse was not offered a speed slider")
    if "ASKED true 48 48" not in said.get("asked", ""):
        fails.append("a speed asked of the window manager did not reach the board: %r"
                     % said.get("asked", "")[-200:])

    if said.get("kbd page") is not True:
        fails.append("the Keyboard page did not open with its layouts")
    if said.get("kbd chose") != "Spanish":
        fails.append("Spanish chosen on the page did not reach the console: %r" % said.get("kbd chose"))
    if said.get("kbd waits") != "\u00b4":
        fails.append("the acute accent was not shown waiting for its letter: %r" % said.get("kbd waits"))
    if said.get("kbd typed") != "\u00e1":
        fails.append("the dead acute then a typed %r in the try field, not \u00e1"
                     % said.get("kbd typed"))
    if said.get("kbd repeat") != "500 ms, every 20 ms":
        fails.append("the rate's fast end was not given to the console: %r (slider %r, window %r)"
                     % (said.get("kbd repeat"), said.get("kbd rate at"), said.get("kbd window")))
    if "KB es 20" not in said.get("kbd kept", ""):
        fails.append("the layout and repeat were not kept: %r" % said.get("kbd kept", "")[-200:])
    if "KB es 20" not in said.get("kbd at the start", ""):
        fails.append("the next boot did not find the layout and repeat kept: %r"
                     % said.get("kbd at the start", "")[-200:])

    scrolled = said.get("scrolled")
    if not said.get("thumb"):
        fails.append("Appearance, taller than its window, showed no scrollbar")
    elif not scrolled or int(scrolled[0]) < 60:
        fails.append("dragging the scrollbar's thumb did not scroll the page: %r" % (scrolled,))

    for which in ("first seen", "second seen"):
        seen = said.get(which, "")

        if " died: " in seen:
            fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    checks = 19

    if fails:
        print("FAIL: %d of %d checks on the Mouse page:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on the Mouse page (a tablet offered no speed; the folder opened by a "
          "double click at the slow span; the fast end written, told to every window, and two "
          "presses then two clicks; both settings applied at the next desktop's start on a PS/2 "
          "mouse, which has a speed slider; a speed asked of the window manager on the board; "
          "focus following the pointer kept across the restart; Appearance's scrollbar shown and "
          "its thumb dragged, the page scrolled %s px; the Keyboard page: Spanish chosen and given "
          "to the console, its dead acute then a typing \u00e1, the rate's fast end given, and both kept "
          "for the next boot)."
          % (checks, (said.get("scrolled") or ("?",))[0]))
    return 0


if __name__ == "__main__":
    sys.exit(main())

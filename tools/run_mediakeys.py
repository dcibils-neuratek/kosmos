#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""A keyboard's media keys (`docs/usb.md` 9d): play, next and previous go to
whatever is making sound, and without a sound to the window called Music.

A desktop, a window titled Music opened from the prompt, and a Terminal
opened in front of it. QEMU's keyboard then presses next and play:

  - both reach the Music window as `media` events, though the Terminal is
    in front, and the window manager says why it chose it ("open");
  - the Terminal hears nothing of them;
  - stop reaches it too, and it closes itself on it; then play goes to
    the window in front.

The choice by a stream making a noise needs a sound device this suite does
not give the machine; the same code reads it, and the Mixer's suite holds
what `audio.streams()` says.

Usage: run_mediakeys.py IMAGE
"""

import os
import random
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_servers as S                                     # noqa: E402

CHECKS = 6

PLAYER = '''-- kosmos: application
local ui = use("/Kosmos/Libraries/ui.lua")
local win = ui.window{ title = "Music", w = 320, h = 140, x = 60, y = 60 }

function win:on_media(action)
  print("player: media " .. tostring(action))
  if action == "stop" then win:close() end
  return false
end

function win:on_event(ev)
  if ev.type == "rawkey" then print("player: rawkey " .. tostring(ev.code)) end
  return false
end

win:run()
'''

LAUNCH = ('local r = fs.send("/Running/wm", { type = "launch", program = args })\n'
          'print("LAUNCH " .. tostring(r and r.ok))\n')



def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)
    fails = []

    def press(name):
        for down in (True, False):
            guest._qmp("input-send-event", {"events": [
                {"type": "key", "data": {"down": down,
                                         "key": {"type": "qcode", "data": name}}}]})
            time.sleep(0.2)

    def line(pattern, mark, seconds=12):
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.2)
        return None

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        for name, text in (("player", PLAYER), ("launch", LAUNCH)):
            session.put(text.encode(), "/Temporary/%s.lua" % name)

        mark = len(guest.seen)
        session.run("/Temporary/launch.lua /Temporary/player.lua")
        if not line(r"wm: window Music at ", mark, 20):
            fails.append("the Music window did not open")
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua /Kosmos/Apps/terminal.lua")
        if not line(r"wm: window Terminal at ", mark, 20):
            fails.append("the Terminal did not open in front")
        time.sleep(2)

        mark = len(guest.seen)
        press("audionext")
        chose = line(r"wm: media next to ([^,\r\n]*), (\w[^\r\n]*)", mark)
        heard = line(r"player: media next", mark)
        if not chose or chose.group(1) != "Music" or chose.group(2).strip() != "open":
            fails.append("next was not sent to Music as the window open: %r"
                         % (chose and chose.group(0)))
        if not heard:
            fails.append("the Music window behind the Terminal did not hear next")

        mark = len(guest.seen)
        press("audioplay")
        if not line(r"player: media play", mark):
            fails.append("the Music window did not hear play")
        guest._read_available()
        if "player: rawkey" in guest.seen[mark:]:
            fails.append("a media key reached a window as a raw key as well")

        mark = len(guest.seen)
        press("audiostop")
        if not line(r"wm: closed Music|wm: window Music closed|player: media stop", mark):
            fails.append("the Music window did not hear stop")
        time.sleep(2)
        mark = len(guest.seen)
        press("audioplay")
        front = line(r"wm: media play to ([^,\r\n]*), in front", mark)
        if not front or front.group(1) != "Terminal":
            fails.append("with no Music window, play did not go to the window in front: %r"
                         % (front and front.group(0)))
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the machine stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()

    if " died: " in seen:
        fails.append("something died: " + seen[seen.find(" died: ") - 80:][:300])

    if fails:
        print("FAIL: %d of %d checks on the media keys:" % (len(fails), CHECKS))
        for f in fails:
            print("  " + f)
        for l in seen.splitlines():
            if re.search(r"wm: media|player:|error|failed", l):
                print("  | " + l.strip()[:200])
        return 1

    print("PASS: %d checks on the media keys (next and play from QEMU's keyboard sent to "
          "the window called Music behind a Terminal, and said why; stop, and none of them a raw "
          "key as well; and with Music closed, play to the window in front)" % CHECKS)
    return 0


if __name__ == "__main__":
    sys.exit(main())

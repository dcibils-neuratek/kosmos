#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Every application driven by a script, through the kit alone
(`docs/automations.md` A1: what a window draws).

Each application is opened with `automate open` and has to publish something
that can be pressed, though none of them does anything for it. Then, by name
only:

  1. **Bluetooth**: `Add` in the keyboard's row, drawn by the application and
     not a control. Pressing it starts the pairing, whose digits `btsim`
     shows as it does for the pointer.
  2. **Maps**, which draws its own pixels in a loop of its own: zoomed by the
     name of its icon and by a key.
  3. **Calculator**: keys by `automate key`, and a click on a place, on 7.

Usage: run_scriptable.py IMAGE [1 | 2]    half the applications, and with 2
                                          the presses by name
"""

import os
import random
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_servers as S                                     # noqa: E402

APPS = ["About Kosmos", "Firewall", "Kosmos Backlog", "Log Viewer", "This Machine",
        "Network", "Packages", "Passwords", "Photo Viewer", "Preferences",
        "Sandboxes", "Scheduler", "Servers", "Shortcuts", "Sound Mixer", "System Monitor",
        "Tracker", "Weather", "Welcome", "Chat", "Drives", "Kosmos IDE", "Maps", "Kosmos Write",
        "Mail", "Cafesa3D", "Groove", "Remote Screen", "Plasma", "Camera", "Sketch", "Falling Blocks"]


# Not here: Solar System, which never sleeps and is above every ordinary
# program, so on the one processor this boots nothing else is answered.
#
# Nothing in these has words.
CANVASES = ("Plasma", "Falling Blocks")


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    half = sys.argv[2] if len(sys.argv) > 2 else None
    apps = APPS[::2] if half == "1" else APPS[1::2] if half == "2" else APPS
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)
    fails, published = [], {}

    def automate(words):
        return session.run("automate " + words).decode(errors="replace")

    def pressable(app):
        said = automate('controls "%s"' % app)
        return said, re.findall(r"(?m)^(\S.*?)\s+(?:read )?(?:write )?press\b", said)

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        for app in apps:
            opened = automate('open "%s"' % app)
            name = re.search(r"open as ([^\r\n]+)", opened)
            if not name:
                fails.append("%s did not open: %s" % (app, opened.strip()[-200:]))
                continue
            time.sleep(1.0)
            said, can = pressable(name.group(1).strip())
            published[app] = can
            if not can and app not in CANVASES:
                fails.append("%s publishes nothing to press: %r" % (app, said[-300:]))

            said = automate('close "%s"' % name.group(1).strip())
            if "still open" in said or "not open" in said:
                fails.append("%s was not closed: %r" % (app, said[-200:]))

        if half == "1":
            raise StopIteration

        # 1. Bluetooth.
        automate("open Bluetooth")
        end = time.monotonic() + 30
        rows = []
        while time.monotonic() < end and not any("K380" in r for r in rows):
            time.sleep(1)
            rows = [r for r in pressable("Bluetooth")[1] if r.endswith("/Add")]
        said = automate('press Bluetooth "Keyboard K380/Add"')
        if "words/Keyboard K380/Add" not in said:
            fails.append("the K380's Add was not pressed by name: %r, of %s" % (said, rows))
        else:
            time.sleep(3)
            said = automate("controls Bluetooth") + session.run("bt").decode(errors="replace")
            published["Bluetooth"] = rows
            if "Connected, typing" not in said and "Adding Keyboard K380" not in said:
                fails.append("pressing Add did not start the pairing: %r" % said[-900:])

        # 2. Maps, which draws its own pixels in a loop of its own: a place
        # clicked by its words, and a key.
        automate("open Maps")
        time.sleep(2)
        mark = len(guest.seen)
        said = automate("press Maps icon/plus") + automate("key Maps +")
        try:
            guest.wait_for_line("maps: at ", "Maps moved by a script", mark)
        except Exception:                                   # noqa: BLE001
            fails.append("Maps did not zoom: %r, of %s" % (said, published.get("Maps")))

        # 3. Calculator.
        automate("open Calculator")
        time.sleep(1)
        for key in ("4", "+", "3", "enter"):
            automate("key Calculator " + key)
        said = automate("read Calculator Result")
        if not re.search(r"(?m)^7\s*$", said):
            fails.append("4 + 3 by keys did not read 7: %r" % said)
        if "outside the window" not in automate("click Calculator 5000 10"):
            fails.append("a click outside the window was not refused")
    except StopIteration:
        pass
    except Exception as e:                                  # noqa: BLE001 - said below
        fails.append("the machine did not get there: %s" % (str(e).splitlines() or [type(e).__name__])[0])
    finally:
        guest.close()

    os.makedirs("build/scriptable", exist_ok=True)
    with open("build/scriptable/published%s.txt" % (half or ""), "w") as f:
        for app, can in published.items():
            f.write("%s (%d)\n  %s\n" % (app, len(can), "\n  ".join(can)))
    with open("build/scriptable/serial%s.txt" % (half or ""), "w") as f:
        f.write(guest.seen)

    if " died: " in guest.seen:
        fails.append("something died: %s" % re.findall(r"[^\r\n]* died: [^\r\n]*", guest.seen)[:3])
    if fails:
        print("FAIL: applications driven by a script:\n  " + "\n  ".join(fails))
        return 1

    print("PASS: %d applications opened by name, each publishing what it draws with nothing written "
          "for it%s" % (len(published), "" if half == "1" else
          "; Bluetooth's Add pressed in the K380's row and the pairing begun; Maps zoomed by its icon "
          "and a key; Calculator by keys"))
    return 0


if __name__ == "__main__":
    sys.exit(main())

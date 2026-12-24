#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The launcher pad finding places inside applications (`docs/search.md`,
Q8; drawn in `docs/search.html`).

One boot of the desktop, driven by QEMU's keys and pointer:

  1. `wallpaper` and Return opens Preferences on its Wallpaper page.
  2. `scale` and Return turns that same window to Displays, at the Scale
     row, lit.
  3. `lock` turns it to the Lock page, and Clock is not what Return opens.
  4. `vpn` pressed with the pointer opens Network on its VPN page.
  5. `screen` lists applications, settings and Lock Screen; Down reaches
     the settings, and the letters rubbed out bring the grid back.
  6. `empty` and Return presses Empty Trash in Tracker's own menu.
  7. `calc` and Return still opens the Calculator.

`KEEP_SHOTS=directory` keeps a picture of 2, 3 and 5.

Usage: run_launcher.py IMAGE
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

WORK = scratch.directory("launcher")
_DISK = os.path.join(WORK, "disk.img")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "16"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))
os.environ["KOSMOS_DISK"] = _DISK

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

DOCK = 'local ok, why = fs.write("/Running/Deskbar/bar", "dock")\nprint("BAR " .. tostring(ok) .. " " .. tostring(why))\n'

FOUND_TOP, HEAD, ROW = 78, 32, 52       # launchgrid.lua


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    telnet = random.randint(20000, 40000)
    guest = S.boot(image, telnet, random.randint(40001, 60000))
    keep = os.environ.get("KEEP_SHOTS")
    checks, fails = 0, []

    def check(ok, complaint):
        nonlocal checks

        if ok:
            checks += 1
        else:
            fails.append(complaint)

    def line(pattern, mark, seconds=30):
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.2)
        return None

    def shot(name):
        if keep:
            time.sleep(0.7)
            R.write_png(os.path.join(keep, name + ".png"), guest.screendump())

    def launcher():
        mark = len(guest.seen)
        guest.sendkey("meta_l")
        m = line(r"launchpad: the grid at (\d+),(\d+) (\d+)x(\d+)", mark)
        if not m:
            raise RuntimeError("the launcher did not open")
        time.sleep(0.5)
        return tuple(int(v) for v in m.groups())

    def typed(word):
        """Types it, and returns what the launcher said of the whole word."""
        mark = len(guest.seen)
        for c in word:
            guest.sendkey(c)
            time.sleep(0.15)
        return line(r'launchpad: "%s" finds (\d+), the best ([^\r\n]+)\r?\n' % word, mark)

    def answers(word, best, *opened):
        """Return on `word` chooses `best`, and each of `opened` is said."""
        mark = len(guest.seen)
        launcher()
        m = typed(word)
        check(m and m.group(2) == best, "`%s` chose %s, not %s" % (word, m and m.group(2), best))
        shot(word)
        guest.sendkey("ret")
        for pattern in opened:
            check(line(pattern, mark), "`%s` and Return: never saw %s" % (word, pattern))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        time.sleep(2)

        # The launcher pad is the dock's; the harness's desktop has the bar.
        mark = len(guest.seen)
        session = S.connect(telnet)
        session.put(DOCK.encode(), "/Temporary/dock.lua")
        print(session.run("/Temporary/dock.lua").decode(errors="replace").strip()[-60:])
        line(r"wm: window Deskbar at ", mark)
        time.sleep(3)
        width, height, _ = R.parse_ppm(guest.screendump())

        answers("wallpaper", "place Wallpaper", r"launchpad: place Wallpaper, wallpaper\r?\n",
                r"wm: window Preferences at ", r"preferences wallpapers: at ")
        answers("scale", "place Scale", r"launchpad: place Scale, displays --row scale\r?\n",
                r"preferences: opened at scale", r"preferences: turned to displays")
        shot("scale-row")
        answers("lock", "place Lock", r"launchpad: place Lock, lock\r?\n",
                r"preferences: turned to lock")

        # The pointer, on the one row found.
        at = launcher()
        m = typed("vpn")
        check(m and m.group(1) == "1", "`vpn` found %s places" % (m and m.group(1)))
        mark = len(guest.seen)
        guest.mouse_to(*R._to_tablet(at[0] + 200, at[1] + FOUND_TOP + HEAD + ROW // 2, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)
        check(line(r"launchpad: place VPN, vpn\r?\n", mark), "a press on the VPN row did not open it")
        check(line(r"wm: window Network at ", mark), "Network did not open")

        launcher()
        m = typed("screen")
        check(m and int(m.group(1)) >= 10, "`screen` found %s" % (m and m.group(1)))
        shot("screen")
        mark = len(guest.seen)
        for key in ("down", "down", "ret"):
            guest.sendkey(key)
            time.sleep(0.3)
        check(line(r"launchpad: place Wallpaper, wallpaper\r?\n", mark), "Down twice did not reach Wallpaper")

        # Rubbed out, the grid is back, and Return opens its first tile.
        launcher()
        typed("zz")
        mark = len(guest.seen)
        for key in ("backspace", "backspace", "ret"):
            guest.sendkey(key)
            time.sleep(0.3)
        check(line(r"launchpad: opened ", mark), "nothing typed did not bring the grid back")

        answers("empty", "command Empty Trash", r"launchpad: pressed more/Empty Trash: yes")
        answers("calc", "app Calculator", r"launchpad: opened ", r"wm: window Calculator at ")

        m = re.search(r"launchpad: (\d+) places read in (\d+) ms", guest.seen)
        check(m and int(m.group(1)) > 60, "the places were not read: %s" % (m and m.group(0)))
        if m:
            print(m.group(0))
        check(len(re.findall(r"wm: window Preferences at ", guest.seen)) == 1,
              "Preferences was opened more than once")
        check("panic" not in guest.seen.lower(), "something panicked")
    except RuntimeError as why:
        fails.append(str(why))
    finally:
        with open(os.path.join(WORK, "guest.log"), "w") as f:
            f.write(guest.seen)
        guest.close()

    if fails:
        print("FAIL: the launcher's places, %d of %d" % (len(fails), checks + len(fails)))
        for f in fails:
            print("  " + f)
        print(guest.seen[-3000:])
        return 1

    print("PASS: the launcher's places - Wallpaper, Scale lit, Lock over Clock, VPN by the pointer, "
          "the arrows, the grid back, Empty Trash pressed, Calculator (%d checks)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Preferences' System page (`docs/prefsystem.md`, drawn in `prefsystem.html`).

Diego, 2 December 2026: "i want to rework the system panel in preferences",
"I want to show the entire system specs, devices, etc" - and of the drawing,
"the new preferences system page is perfect!". A `/Home` on a disk of its
own, Preferences opened on System, and:

  - the first paint from what Nebula and `/Devices` hold alone, before any
    driver is asked: the processor, the memory in use, the uptime, the
    Kosmos version this image is, the screen at its size;
  - the drivers' pass after it: Home's free space as a bar's numbers, the
    network card with the address QEMU's network hands out;
  - the machine at the top as SMBIOS names it - QEMU, and its chassis byte
    (01h, "Other", which QEMU's tables write) carried from the HAL's
    decoder through `sys.info()` - drawn as a desktop, with no Battery row,
    since there is no battery;
  - the devices counted, driven and not;
  - Display Settings... turning the window to the Displays page;
  - and This Machine..., at the foot, opening This Machine.

Usage: run_prefsystem.py IMAGE
"""

import os
import random
import re
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402

CHECKS = 10

OPEN = ('local r = fs.send("/Running/wm", { type = "launch", program = "preferences", '
        'args = "%s" })\n'
        'print("OPENED " .. tostring(r and r.ok))\n')

SAID = re.compile(r"preferences system: (kernel|full) pass, (\w+), chassis (\d+), ([^|\r\n]*) \| "
                  r"([^;\r\n]*); ([^\r\n]*)\r?\npreferences system buttons: ([^\r\n]*) \(scrolled (\d+)\)")


def rows_of(text):
    """`Label = value / sub; ...` as {label: value}."""
    out = {}
    for part in text.split("; "):
        label, _, value = part.partition(" = ")
        out[label.strip()] = value.strip()
    return out


def buttons_of(text):
    out = {}
    for part in text.split("; "):
        m = re.match(r"(.+) at (\d+),(\d+)$", part.strip())
        if m:
            out[m.group(1)] = (int(m.group(2)), int(m.group(3)))
    return out


NAME = """
local machinename = use("/Kosmos/Libraries/machinename.lua")
local _, why = machinename.set("a-name-longer-than-that")
print(("NAME %s refused %s"):format(machinename.get(), why))
"""


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    version = open(os.path.join(ROOT, "VERSION")).read().strip()

    folder, disk = scratch.path("prefsystem-home"), scratch.path("prefsystem-home.img")
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(os.path.join(folder, "Documents"))
    made = subprocess.run([sys.executable, os.path.join(HERE, "homeimage.py"), folder, disk, "64"],
                          capture_output=True, text=True)

    if made.returncode != 0:
        print("FAIL: homeimage.py would not make a /Home:\n" + made.stdout + made.stderr)
        return 1

    guest = S.boot(image, telnet, web, extra=["-drive", "file=%s,format=raw,if=none,id=home" % disk,
                                              "-device", "virtio-blk-pci,drive=home"])
    fails = []

    def check(ok, complaint):
        if not ok:
            fails.append(complaint)

    def line(pattern, mark, seconds=15):
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.1)
        return None

    def said(mark, pass_, seconds=40):
        """The page's last account of itself from that pass, once it has one."""
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            text = guest.seen[mark:]
            found = [m for m in SAID.finditer(text[:text.rfind("\n") + 1]) if m.group(1) == pass_]
            if found:
                return found[-1]
            time.sleep(0.2)
        return None

    def press(x, y):
        width, height, _ = R.pixel_reader(guest.screendump())
        guest.mouse_to(*R._to_tablet(x, y, width, height))
        time.sleep(0.1)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")

        session = S.connect(telnet)
        # Each window kept at the row its button is under (`--row`), so a
        # screen of any height has the button in view.
        session.put((OPEN % "system --row displays:1").encode(), "/Temporary/open.lua")
        session.put((OPEN % "system --row full_report").encode(), "/Temporary/foot.lua")
        time.sleep(1)

        # 1-3. The first paint, from Nebula and /Devices alone.
        mark = len(guest.seen)
        session.run("/Temporary/open.lua")
        win = line(r"wm: window Preferences at (\d+),(\d+)", mark, 30)
        size = line(r"preferences: (\d+)x(\d+), \d+ looks", mark, 30)
        first = said(mark, "kernel")

        if not first or not win or not size:
            raise RuntimeError("Preferences never said its System page")

        rows = rows_of(first.group(6))
        check(rows.get("Processor", "-") != "-" and "processor" in rows.get("Processor", ""),
              "the first paint had no processor: %r" % rows.get("Processor"))
        check(re.match(r"\d+(\.\d)? [GM]B / \d+(\.\d)? [GM]B in use$", rows.get("Memory", "")),
              "the first paint's memory was not its size and what is in use: %r" % rows.get("Memory"))
        check(("Kosmos " + version) in rows and rows.get("Up for", "-") != "-"
              and re.search(r"\d+ × \d+", "; ".join(rows.values())),
              "the first paint had no Kosmos %s, uptime or screen size: %r" % (version, sorted(rows)))

        # 4-7. The drivers' pass, on the page's next tick.
        full = said(mark, "full")

        if not full:
            raise RuntimeError("the System page never asked the drivers")

        rows = rows_of(full.group(6))
        kind, chassis, model, maker = full.group(2), int(full.group(3)), full.group(4), full.group(5)
        check(re.match(r"[\d.]+ [KMG]?B free / of [\d.]+ [KMG]?B$", rows.get("Home", "")),
              "Home's free space was not said: %r" % rows.get("Home"))
        check(any(v == "10.0.2.15" for v in rows.values()),
              "no network row said QEMU's address: %r" % rows)
        check(chassis == 1 and kind == "desktop" and "Battery" not in rows,
              "the machine was not QEMU's chassis 01h drawn as a desktop with no battery: "
              "chassis %d, %s, %r" % (chassis, kind, rows.get("Battery")))
        check(model.strip() != "" and maker.startswith("QEMU"),
              "the machine was not named as its firmware names it: %r | %r" % (model, maker))

        # 8. The devices, counted.
        counted = [(k, v) for k, v in rows.items() if re.match(r"\d+ devices?$", k)]
        check(counted and int(counted[0][0].split()[0]) > 3,
              "the devices were not counted: %r" % counted)

        # The machine's name, typed on the System page by an automation,
        # which finds the field by its row's words; then a name too long.
        session.put(NAME.encode(), "/Temporary/name.lua")
        said_ = session.run('automate type preferences Name studio-2').decode(errors="replace")
        said_ += session.run("/Temporary/name.lua").decode(errors="replace")
        check("NAME STUDIO-2 refused At most 15 characters" in said_,
              "the machine's name was not kept: " + said_)

        # 9. Display Settings... turns the window to the Displays page.
        wx, wy = int(win.group(1)), int(win.group(2))
        height = int(size.group(2))
        # The page builds again once the drivers' answers have grown its
        # rows, and the row `--row` asked for is put back at the top: the
        # buttons are read once that has settled, as for the second window.
        time.sleep(1.5)
        full = said(mark, "full", 5) or full
        buttons = buttons_of(full.group(7))
        at = buttons.get("Display Settings…")

        if at and 46 < at[1] < height:
            mark = len(guest.seen)
            press(wx + at[0], wy + at[1])
            check(line(r"preferences: turned to displays", mark, 10) is not None,
                  "Display Settings... did not turn to the Displays page")
        else:
            check(False, "Display Settings... was not in view: %r in a window %d tall"
                  % (at, height))

        # 10. This Machine..., at the foot of a second window kept at it.
        mark = len(guest.seen)
        session.run("/Temporary/foot.lua")
        win = line(r"wm: window Preferences at (\d+),(\d+)", mark, 30)
        foot = said(mark, "full")

        if foot:
            time.sleep(1.5)                      # its last rebuild, settled
            foot = said(mark, "full", 5)

        at = foot and buttons_of(foot.group(7)).get("This Machine…")

        if at and win and 46 < at[1] < height:
            fx, fy = at
            mark = len(guest.seen)
            press(int(win.group(1)) + fx, int(win.group(2)) + fy)
            check(line(r"wm: window This Machine at ", mark, 30) is not None,
                  "This Machine... did not open This Machine")
        else:
            check(False, "This Machine... was not in view at the page's foot: %r in a window %d tall"
                  % (at, height))
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the machine stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        try:
            os.makedirs(os.path.join("build", "gate"), exist_ok=True)
            with open(os.path.join("build", "gate", "x86-prefsystem.ppm"), "wb") as f:
                f.write(guest.screendump())
        except Exception:                   # noqa: BLE001 - a picture is extra
            pass
        guest.close()

    if fails:
        print("FAIL: %d of %d checks on Preferences' System page:" % (len(fails), CHECKS))
        for f in fails:
            print("  " + f)
        for l in seen.splitlines():
            if ("preferences" in l or "wm: window" in l or "error" in l.lower()):
                print("  | " + l.strip()[:300])
        return 1

    print("PASS: %d checks on Preferences' System page (the first paint from Nebula alone - processor, "
          "memory, uptime, Kosmos %s, the screen; the drivers' pass - Home's free space, the address; "
          "QEMU named and its chassis byte read, a desktop with no battery; the devices counted; "
          "Display Settings... turning the page; This Machine... opening it)" % (CHECKS, version))
    return 0


if __name__ == "__main__":
    sys.exit(main())

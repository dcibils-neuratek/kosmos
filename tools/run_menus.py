#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Menus in the window, under Astra.

Astra, with the PDF viewer - a window that draws its own pixels, its
commands behind the three dots in its header since 0.12.230 (`hig.md` 4),
where File, Edit, View and Go were titles in it before:

  - nothing handed over to the window manager, and no menu bar started;
  - the dots in the PDF viewer's header, and a press on them opens its menu
    inside the window, under the header;
  - the busiest path, measured: from the press on the dots to the menu
    drawn, as the kit says it (`window:open_menu`). QEMU's numbers are not
    performance numbers; it is printed, and it must be said.

This suite held Pewter's menus at the top of the screen beside Astra's
until Pewter was removed on 29 November 2026 (`docs/pewter.md`); what is
left is Astra's half.

The control is the menu's place: a menu opened at the top of the screen,
as Pewter's bar opened them, is not inside the window, which fails it.

Usage: run_menus.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

CHECKS = 5

WINDOW = r"wm: window %s at (\d+),(\d+) (\d+)x(\d+)"
MENU = r"wm: menu of %s at (\d+),(\d+) (\d+)x(\d+)"
DRAWN = r"ui: %s's menu drawn ([\d.]+) ms after the press"

PDF = "PDF Viewer"


def line(guest, pattern, mark, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        guest._read_available()
        # Only whole lines: one still arriving can match short
        # (testing.md 18.939).
        text = guest.seen[mark:]
        m = re.search(pattern, text[:text.rfind("\n") + 1])
        if m:
            return m
        time.sleep(0.2)
    return None


def boot(items, timeout=150):
    image = "build/x86_64/kosmos.elf" if len(sys.argv) < 2 else sys.argv[1]
    guest = R.Guest(image, timeout)
    guest.wait_for_line("kosmos> ", "the prompt")
    mark = len(guest.seen)
    guest.type('print("STARTUP", fs.write("/Home/Preferences/startup", { items = { %s } }))'
               % ", ".join('"%s"' % i for i in items))
    guest.wait_for_line("STARTUP", "the Startup setting", mark)
    guest.type("wm")
    return guest


def rect(m):
    return tuple(int(m.group(k)) for k in range(1, 5))


def clicker(guest, sw, sh):
    def click(x, y):
        guest.mouse_to(*R._to_tablet(x, y, sw, sh))
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.08)
        guest.mouse_button(False)
        time.sleep(0.1)
    return click


def astra(fails, ms):
    guest = boot(["pdfview"])
    try:
        line(guest, r"wm: desktop Astra loaded", 0, 150)
        screen = line(guest, r"wm: the window server answers, the screen (\d+)x(\d+)", 0, 5)
        pdf = line(guest, WINDOW % re.escape(PDF), 0, 30)
        # Where the dots are, on the screen (`pdfview.lua`, `say_controls`).
        header = line(guest, r"pdfview: controls .* dots (\d+),(\d+)", 0, 30)
        time.sleep(3)
        guest._read_available()
        seen = guest.seen

        if "menubar:" in seen or re.search(r"wm: .*'s menus: ", seen):
            fails.append("Astra handed menus over or started a menu bar")

        if not (screen and pdf and header):
            fails.append("the PDF viewer's dots were not in its header under Astra")
            return guest.seen

        click = clicker(guest, int(screen.group(1)), int(screen.group(2)))
        r = rect(pdf)
        mark = len(guest.seen)
        click(int(header.group(1)), int(header.group(2)))
        menu = line(guest, MENU % re.escape(PDF), mark, 15)
        drawn = line(guest, DRAWN % re.escape(PDF), mark, 15)

        if drawn:
            ms["astra"] = float(drawn.group(1))
        if not (menu and rect(menu)[1] > r[1] + 10):
            fails.append("the dots in the PDF viewer's header did not open its menu in the window: %r"
                         % (menu and menu.group(0)))

        guest._read_available()
        return guest.seen
    finally:
        guest.close()


def main():
    fails, ms = [], {}

    try:
        seen = astra(fails, ms)
    except Exception as e:                        # noqa: BLE001
        fails.append("astra: %s" % e)
        seen = ""

    if seen and " died: " in seen:
        fails.append("something died: %s" % seen[seen.find(" died: ") - 80:][:300])

    if "astra" not in ms:
        fails.append("the press to the menu drawn was not measured")

    if fails:
        print("FAIL: %d of %d checks on menus in the window:" % (len(fails), CHECKS))
        for f in fails:
            print("  " + f)
        for l in (seen or "").splitlines():
            if re.search(r"menubar:|wm: menu |'s menus|menu drawn|died", l):
                print("  | " + l.strip()[:200])
        return 1

    print("PASS: %d checks on menus in the window (nothing handed over and no menu bar, "
          "the PDF viewer's dots in its header, its menu opened inside the window; press "
          "to menu drawn %.1f ms, QEMU's)" % (CHECKS, ms["astra"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())

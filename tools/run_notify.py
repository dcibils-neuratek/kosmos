#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Notifications on the desktop (`roadmap.md`, *Notifications*, step 2;
the drawing is `docs/notifications.html`).

One boot at the M700's 1720x1440, driven over Telnet and by QEMU's pointer:

  1. A banner: `notify` posts, and the `notifications` program - started
     with the desktop - shows it at the top right under the bar, in a
     banner window: the Terminal typed in keeps the keys, and the card is
     on the screen where nothing was.
  2. Gone by itself after its five seconds, the screen as it was.
  3. An alert stays past those five seconds and goes when its cross is
     pressed.
  4. A press on a banner that names a folder opens it.
  5. Do Not Disturb holds the banner; the history still has it.
  6. The history, from the clock: an alert showing goes as it opens;
     everything said, Clear all, and Do Not Disturb turned off from it.
  7. Preferences' Notifications lists the application that said something,
     and turned off there, its next one shows no banner.
  8. The system's news: an application that stops on an error, and one the
     window manager ends because it would not close, each an alert.

Usage: run_notify.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402
import subprocess                                           # noqa: E402

# A disk for /Home, as the M700's stick is: the rules are a file there.
_DISK = os.path.join(scratch.directory("notify"), "disk.img")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "16"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))
os.environ["KOSMOS_DISK"] = _DISK

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

CARD_W = 400        # `notifications.lua`'s CARD_W
EDGE = 8            # and EDGE: room round the cards

FOCUS = ('local r = use("/Kosmos/Libraries/wmproto.lua").windows()\n'
         'for _, w in ipairs(r and r.windows or {}) do\n'
         '  if w.focused then print("FOCUS " .. tostring(w.title)) end\n'
         'end\n')

ROOM = ('local r = fs.send("/Running/wm", { type = "workarea" })\n'
        'print(("ROOM %d %d %d %d"):format(r.x, r.y, r.w, r.h))\n')

TERMINAL = ('local r = fs.send("/Running/wm", { type = "launch", '
            'program = "/Kosmos/Apps/terminal.lua" })\n'
            'print("TERMINAL " .. tostring(r and r.ok))\n')

DND = ('local ok = fs.write("/Home/Preferences/notifications", { dnd = (args == "on") })\n'
       'print("DND " .. tostring(ok))\n')

# Started from the desktop, as an application is: one that stops on an
# error, and one that opens a window and never answers it again.
LAUNCH = ('local r = fs.send("/Running/wm", { type = "launch", program = args })\n'
          'print("LAUNCH " .. tostring(r and r.ok))\n')
BAD = ('local function fails() error("stopped on purpose, for the notifications test") end\n'
       'fails()\n')
# One a fault ends after its window opened: a picture read at address 16.
FAULT = ('local w = use("/Kosmos/Libraries/ui.lua").window{ title = "Faulty", w = 200, h = 100 }\n'
         'w:paint()\n'
         'gfx.exif(16, 4096)\n')
# Every crash report, whole.
REPORTS = ('for _, e in ipairs(fs.list("/Home/Crash Reports") or {}) do\n'
           '  local n = type(e) == "table" and e.name or e\n'
           '  print("REPORT " .. n)\n'
           '  print(fs.read("/Home/Crash Reports/" .. n))\n'
           'end\n')
STUBBORN = ('local ui = use("/Kosmos/Libraries/ui.lua")\n'
            'local w = ui.window{ title = "Stubborn", w = 320, h = 140, x = 260, y = 420 }\n'
            'w:paint()\n'
            'print("stubborn: open, and never listening")\n'
            'while true do sys.sleep(1000) end\n')

PREFS = ('local r = fs.send("/Running/wm", { type = "launch", '
         'program = "/Kosmos/Apps/preferences.lua", args = "notifications" })\n'
         'print("PREFS " .. tostring(r and r.ok))\n')

SCALE = 'fs.send("/Running/wm", { type = "scale", pct = math.tointeger(tonumber(args)) })\n'
OPEN = ('local name, words = args:match("^(%S+) ?(.*)$")\n'
        'fs.send("/Running/wm", { type = "launch", wait = false, args = words,\n'
        '  program = "/Kosmos/Apps/" .. name .. ".lua" })\n')
RULES = ('local r = fs.read("/Home/Preferences/notifications")\n'
         'print("RULES dnd=" .. tostring(type(r) == "table" and r.dnd))\n')

# Whose each window is: the window manager's process for it, by the name
# the process table gives that process.
OWNERS = ('local names = {}\n'
          'for _, p in ipairs(sys.processes() or {}) do names[p.id] = p.name end\n'
          'local r = use("/Kosmos/Libraries/wmproto.lua").windows()\n'
          'for _, w in ipairs(r and r.windows or {}) do\n'
          '  print(("OWNER %s %s"):format(tostring(w.title), tostring(names[w.pid])))\n'
          'end\n')


def scaled_main(image):
    """Every window placed by the screen's edge is on it at 125 and 200%."""
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web)
    fails, checks = [], 0

    try:
        guest.wait_for("notifications: banners from ", "the notifications program")
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(SCALE.encode(), "/Temporary/scale.lua")
        session.put(OPEN.encode(), "/Temporary/open.lua")
        width, height, _ = R.parse_ppm(guest.screendump())

        # This session is said in a banner of its own: let go first, since a
        # banner that is showing takes the next one into the same window.
        guest.wait_for('notify: 1 "Command line opened from', "the session said")
        session.run("notify --clear")
        guest.wait_for("wm: closed Notifications", "its banner going")

        for pct in (125, 200):
            session.run("/Temporary/scale.lua %d" % pct)

            for title, line in (
                    ("Notifications", "notify --alert Scaled | An alert at %d%%" % pct),
                    ("Notification history", "/Temporary/open.lua notifications panel"),
                    ("Quick Settings", "/Temporary/open.lua quick"),
                    ("Screenshot", "/Temporary/open.lua capture"),
                    ("Preferences", "/Temporary/open.lua preferences")):
                mark = len(guest.seen)
                session.run(line)
                checks += 1

                try:
                    said = guest.wait_for_line("wm: window %s at " % title, title, mark)
                except Exception:                  # noqa: BLE001 - its check says
                    said = ""

                m = re.match(r"(-?\d+),(-?\d+) (\d+)x(\d+)", said or "")
                x, y, w, h = (int(v) for v in m.groups()) if m else (-1, -1, 0, 0)

                if x < 0 or y < 0 or x + w > width or y + h > height:
                    fails.append("at %d%% %s was not on the %dx%d screen: %r"
                                 % (pct, title, width, height, said))

                # The place it asked for, in points. The window manager puts a new
                # window back on the screen, and not one that a second banner
                # moves, so where the first one landed does not show a wrong place.
                if title == "Notifications":
                    checks += 1

                    try:
                        guest.wait_for_line("notifications: banners at ", "the banner's place", mark)
                    except Exception:              # noqa: BLE001 - its check says
                        pass

                    m = re.search(r"notifications: banners at (\d+),(\d+) (\d+)x(\d+)",
                                  guest.seen[mark:])
                    x, y, w, h = (int(v) for v in m.groups()) if m else (-1, -1, 0, 0)

                    if x < 0 or (x + w) * pct > width * 100 or (y + h) * pct > height * 100:
                        fails.append("at %d%% a banner asked for a place off the screen: %d,%d %dx%d"
                                     % (pct, x, y, w, h))

                guest.sendkey("esc")
                time.sleep(0.4)
    finally:
        guest.close()

    if fails:
        print("FAIL: %d of %d checks on windows by the screen's edge at a scale:"
              % (len(fails), checks))
        print("\n".join("  " + f for f in fails))
        return 1

    print("PASS: %d checks: at 125%% and 200%% a banner, the history, Quick Settings, the "
          "screenshot bar and Preferences each open whole on the %dx%d screen."
          % (checks, width, height))
    return 0


def main():
    if "--scaled" in sys.argv:
        return scaled_main(sys.argv[1])

    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web,
                   extra=("-fw_cfg", "name=opt/kosmos/fb,string=1720x1440"))
    checks, fails = 0, []
    said = {}

    def check(ok, complaint):
        nonlocal checks

        if ok:
            checks += 1
        else:
            fails.append(complaint)

    def maybe(text, what, since):
        try:
            return guest.wait_for_line(text, what, since)
        except Exception:                  # noqa: BLE001 - its check says
            return None

    def click(x, y, width, height):
        guest.mouse_to(*R._to_tablet(x, y, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)
        time.sleep(0.4)

    def banner_place(since):
        line = maybe("wm: window Notifications at ", "a banner window", since)
        m = re.match(r"(\d+),(\d+) (\d+)x(\d+)", line or "")
        return tuple(int(v) for v in m.groups()) if m else None

    try:
        guest.wait_for("net: an address from DHCP", "a lease")
        guest.wait_for("notifications: banners from ", "the notifications program")
        guest.wait_for("wm: window Deskbar at ", "the bar")
        # The server said it listens, before it is asked: QEMU's forwarded
        # port takes a connection before anything in the machine does, and
        # under the whole gate's load on 4 October that was forty seconds
        # of nobody answering (`testing.md` 18.381).
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        for name, text in (("focus", FOCUS), ("room", ROOM), ("terminal", TERMINAL),
                           ("dnd", DND), ("rules", RULES), ("owners", OWNERS),
                           ("prefs", PREFS), ("launch", LAUNCH), ("bad", BAD),
                           ("stubborn", STUBBORN)):
            session.put(text.encode(), "/Temporary/%s.lua" % name)

        # This very session is said as a notification - "Command line opened
        # from 10.0.2.2", since 7 October - which is not one of the five this
        # suite counts: waited for, cleared, and its banner let go before the
        # first step looks at the screen.
        maybe('notify: 1 "Command line opened from', "the session said", 0)
        session.run("notify --clear")
        time.sleep(6)

        width, height, _ = R.parse_ppm(guest.screendump())
        room = session.run("/Temporary/room.lua").decode(errors="replace")
        m = re.search(r"ROOM (\d+) (\d+) (\d+) (\d+)", room)
        top = int(m.group(2)) if m else 32

        # ---- 1: a banner, and the keys kept ----
        mark = len(guest.seen)
        session.run("/Temporary/terminal.lua")
        guest.wait_for("wm: window Terminal at ", "a Terminal")
        time.sleep(2)
        _, _, before = R.parse_ppm(guest.screendump())

        mark = len(guest.seen)
        said["post"] = session.run("notify Render finished | Kitchen.c3d, 1920 by 1080, "
                                   "256 samples, in 4 min 12 s.").decode(errors="replace")
        # Whatever number it is given: the session's own notice came first.
        deadline = time.monotonic() + 30
        said["banner"] = None

        while said["banner"] is None and time.monotonic() < deadline:
            guest._read_available()
            m = re.search(r"notifications: banner \d+, Render finished(.*)\n",
                          guest.seen[mark:])
            said["banner"] = m.group(1) if m else None
            time.sleep(0.2)
        place = banner_place(mark)
        said["place"] = place
        time.sleep(0.5)
        _, _, shown = R.parse_ppm(guest.screendump())
        said["focus"] = session.run("/Temporary/focus.lua").decode(errors="replace")
        said["owners"] = session.run("/Temporary/owners.lua").decode(errors="replace")

        # ---- 2: gone by itself ----
        said["gone"] = maybe("wm: closed Notifications", "the banner going", mark)
        time.sleep(1)
        _, _, after = R.parse_ppm(guest.screendump())

        # ---- 3: an alert stays, and its cross closes it ----
        mark = len(guest.seen)
        session.run("notify --alert Timer | The 25 minutes are up")
        alert = banner_place(mark)
        time.sleep(7)
        guest._read_available()
        said["alert stayed"] = "wm: closed Notifications" not in guest.seen[mark:]

        if alert:
            ax, ay, _, _ = alert
            click(ax + EDGE + 4, ay + EDGE + 4, width, height)

        said["crossed"] = maybe("notifications: closed ", "the cross", mark)

        # ---- 4: a press opens what it names ----
        mark = len(guest.seen)
        session.run("notify --open /Home KINGSTON connected | 57.3 GB, FAT32")
        opened = banner_place(mark)

        if opened:
            ox, oy, ow, _ = opened
            click(ox + ow // 2, oy + EDGE + 30, width, height)

        said["opened"] = maybe("notifications: opened /Home with tracker", "a press on a banner", mark)
        said["tracker"] = maybe("wm: launched tracker -> true", "Tracker started", mark)

        # ---- 5: Do Not Disturb ----
        session.run("/Temporary/dnd.lua on")
        mark = len(guest.seen)
        session.run("notify Download finished | BeOS_Bible.pdf, 2.4 MB")
        said["held"] = maybe("held, Do Not Disturb", "Do Not Disturb", mark)
        time.sleep(1)
        guest._read_available()
        said["no window"] = "wm: window Notifications at " not in guest.seen[mark:]

        # ---- 6: the history, from the clock - and the banners go ----
        session.run("/Temporary/dnd.lua off")
        mark = len(guest.seen)
        session.run("notify --alert Still here | An alert, showing when the history opens")
        said["alert 5"] = maybe(", Still here", "an alert before the history", mark)
        session.run("/Temporary/dnd.lua on")

        mark = len(guest.seen)
        click(width - 40, top // 2, width, height)
        said["history"] = maybe("notifications: the history at ", "the history", mark)
        said["hidden"] = maybe("notifications: banners hidden for the history", "the banners going", mark)
        said["hidden closed"] = maybe("wm: closed Notifications", "the banner window closing", mark)
        m = re.match(r"(\d+),(\d+) (\d+)x(\d+), (\d+) kept in (\d+) groups",
                     said["history"] or "")

        if m:
            hx, hy, hw, _, kept, groups = (int(v) for v in m.groups())
            said["kept"] = (kept, groups)

            # Do Not Disturb off, from its row: the switch at the row's end.
            mark = len(guest.seen)
            click(hx + hw - 14 - 12 - 22, hy + 14 + 36 + 26, width, height)
            said["dnd off"] = maybe("notifications: Do Not Disturb off", "the switch", mark)
            said["rules"] = session.run("/Temporary/rules.lua").decode(errors="replace")

            # Clear all, at the heading's end.
            click(hx + hw - 14 - 6 - 20, hy + 14 + 8, width, height)
            said["cleared"] = maybe("notifications: the history cleared", "Clear all", mark)
            said["list"] = session.run("notify --list").decode(errors="replace")

            # And a press outside it closes it.
            click(width // 3, height // 2, width, height)
            said["closed"] = maybe("wm: closed Notification history", "the history closing", mark)

        # ---- 7: an application turned off, in Preferences ----
        session.run("notify Before | said before it was turned off")
        mark = len(guest.seen)
        session.run("/Temporary/prefs.lua")
        window = maybe("wm: window Preferences at ", "Preferences", mark)
        row = maybe("preferences: notifications, ", "the Notifications page", mark)
        said["prefs row"] = row
        w_ = re.match(r"(\d+),(\d+)", window or "")
        r_ = re.search(r"/Kosmos/Programs/notify\.lua (\d+),(\d+) on", row or "")

        if w_ and r_:
            mark = len(guest.seen)
            click(int(w_.group(1)) + int(r_.group(1)), int(w_.group(2)) + int(r_.group(2)),
                  width, height)
            said["turned off"] = maybe("preferences: /Kosmos/Programs/notify.lua notifications off",
                                       "the switch", mark)
            session.run("notify After | said after it was turned off")
            said["off held"] = maybe("held, /Kosmos/Programs/notify.lua is off", "held", mark)

        # ---- 8: the system's own news ----
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua /Temporary/bad.lua")
        said["bad"] = maybe('"Bad stopped", an alert, from /Temporary/bad.lua', "a program that stopped", mark)

        # And said in a window too, a start a person asked for that stopped
        # (`docs/launchfail.html`) - closed by its OK, at its bottom right,
        # so it covers nothing the checks below click.
        window = maybe("wm: window bad at ", "the window saying why it did not start", mark)
        said["window"] = maybe("launchfail: /Temporary/bad.lua - ", "the failure window", mark)
        w = re.match(r"(\d+),(\d+) (\d+)x(\d+)", window or "")

        if w:
            fx, fy, fw, fh = (int(v) for v in w.groups())
            click(fx + fw - 24 - 22, fy + fh - 64 + 14 + 14, width, height)
            maybe("launchfail: /Temporary/bad.lua - closed", "the failure window closed", mark)

        # A report of each on the disk: the error's by itself, the fault's by
        # the window manager.
        mark = len(guest.seen)
        session.put(FAULT.encode(), "/Temporary/faulty.lua")
        session.put(REPORTS.encode(), "/Temporary/reports.lua")
        session.run("/Temporary/launch.lua /Temporary/faulty.lua")
        said["fault report"] = maybe("crashreport: Faulty: ", "the fault's report", mark)
        said["fault"] = maybe('"Faulty stopped", an alert, from /Kosmos/Programs/crashreport.lua',
                              "a fault said", mark)
        said["reports"] = session.run("/Temporary/reports.lua").decode(errors="replace").replace("\r", "")
        said["why"] = maybe("/Temporary/bad.lua did not start (stopped), said in a window: ", "why it stopped", 0)

        if os.environ.get("NOTIFY_DEBUG"):
            print(said["reports"])

        mark = len(guest.seen)
        session.run("/Temporary/launch.lua /Temporary/stubborn.lua")
        stubborn = maybe("wm: window Stubborn at ", "a window that will not listen", mark)
        three = maybe("wm: Stubborn's three at ", "the three in its header", mark)
        m = re.match(r"(\d+),(\d+) ", stubborn or "")
        n = re.match(r"(\d+),(\d+)", three or "")

        if m and n:
            sx, sy = (int(v) for v in m.groups())
            lx, ly = (int(v) for v in n.groups())
            # Its close box: the red, last of the three in its header, which
            # is its title bar (one window chrome, 7 October) - 44 past where
            # the window manager says the three begin, and 9 into it.
            click(sx + lx + 44 + 9, sy + ly + 9, width, height)

        said["ended"] = maybe('"Stubborn was not responding", an alert, from /Kosmos/Programs/wm.lua',
                              "the window manager ending it", mark)

    finally:
        if os.environ.get("NOTIFY_DEBUG"):
            guest._read_available()
            print("\n".join(l for l in guest.seen.splitlines() if "notif" in l or "stopped" in l))
        guest.close()

    # ---- what was seen ----
    check(said.get("banner") is not None,
          "the notifications program never showed the banner: %r" % said.get("post"))

    expect_x = width - 16 + EDGE - (CARD_W + 2 * EDGE)
    place = said.get("place")
    check(place is not None and place[0] == expect_x and place[1] == top + 10 - EDGE,
          "the banner was not at the top right under the bar (%d,%d): %r"
          % (expect_x, top + 10 - EDGE, place))

    check("FOCUS Terminal" in (said.get("focus") or ""),
          "the banner took the keys from the Terminal: %r" % said.get("focus"))

    # The window manager ties a window to its process by the kernel's word
    # (`SYS_SENDER`) - a guess about the last one started would give a
    # banner nobody's, or somebody else's.
    owners = said.get("owners") or ""
    check("OWNER Notifications notifications" in owners
          and "OWNER Terminal terminal" in owners,
          "a window was not its own process's: %r"
          % [l for l in owners.splitlines() if l.startswith("OWNER")])

    # The card's rectangle, compared whole: what is behind it may be the
    # card's own colour - a white header in a light look - so a pixel
    # cannot say, and the picture, the name and the text can. And gone, its
    # picture is not where it was: the rest of the card is over windows -
    # the Log, Processes - that go on changing while it shows, so "as it
    # was before" is not a thing the screen can be asked.
    def differing(a, b, x0, y0, w, h):
        n = 0

        for y in range(y0, y0 + h):
            row = (y * width + x0) * 3

            if a[row:row + w * 3] != b[row:row + w * 3]:
                for x in range(w):
                    i = row + x * 3
                    n += a[i:i + 3] != b[i:i + 3]

        return n

    if place:
        px, py, pw, ph = place
        x0, y0, w0, h0 = px + EDGE, py + EDGE, pw - 2 * EDGE, ph - 2 * EDGE
        shown_n = differing(before, shown, x0, y0, w0, h0)
        icon_n = differing(shown, after, x0 + 14, y0 + 12, 40, 40)
        check(shown_n > w0 * h0 // 20,
              "the banner's card was not on the screen: %d of %d pixels changed"
              % (shown_n, w0 * h0))
        check(icon_n > 40 * 40 // 2,
              "the banner's picture was still on the screen once it had gone: "
              "%d of 1600 pixels changed" % icon_n)

    check(said.get("gone") is not None, "the banner did not go by itself")
    check(said.get("alert stayed") is True, "an alert went by itself")
    check(said.get("crossed") is not None, "the alert's cross did not close it")
    check(said.get("opened") is not None and said.get("tracker") is not None,
          "a press on a banner did not open the folder it names in Tracker: %r"
          % ((said.get("opened"), said.get("tracker")),))
    check(said.get("held") is not None and said.get("no window"),
          "Do Not Disturb did not hold the banner: %r" % (said.get("held"),))
    check(said.get("alert 5") is not None and said.get("hidden") is not None
          and said.get("hidden closed") is not None,
          "an alert showing did not go when the history opened: %r"
          % ((said.get("alert 5"), said.get("hidden"), said.get("hidden closed")),))
    check(said.get("kept") == (5, 1),
          "the history was not the five said, by one sender: %r" % (said.get("kept"),))
    check(said.get("dnd off") is not None and "RULES dnd=false" in (said.get("rules") or ""),
          "Do Not Disturb was not turned off from the history: %r" % (said.get("rules"),))
    check(said.get("cleared") is not None and "notify: 0 kept" in (said.get("list") or ""),
          "Clear all did not empty the history: %r" % (said.get("list"),))
    check(said.get("closed") is not None, "a press outside the history did not close it")
    check(said.get("prefs row") is not None
          and "/Kosmos/Programs/notify.lua" in (said.get("prefs row") or ""),
          "Preferences' Notifications did not list the application that had said "
          "something: %r" % (said.get("prefs row"),))
    check(said.get("bad") is not None,
          "an application that stopped on an error was not said as an alert under its name")
    check(said.get("window") == "bad stopped while starting",
          "an application that stopped while starting was not said in a window: %r"
          % (said.get("window"),))
    check("stopped on purpose" in (said.get("why") or ""),
          "the window did not quote the error: %r" % said.get("why"))
    reports = said.get("reports") or ""
    check(reports.count("REPORT ") == 2, "there were not two crash reports: %r" % reports)
    check("stopped on purpose, for the notifications test" in reports and "fails" in reports
          and "stack traceback" in reports,
          "the error's report did not say the error and where: %r" % reports)
    check(said.get("fault") is not None and re.search(r"Fault +page fault", reports, re.I)
          and re.search(r"Address +0x1[0-9a-f]\b", reports) and re.search(r"At +0x[0-9a-f]{6,}", reports),
          "the fault's report did not say what it was: %r" % ((said.get("fault"), reports),))
    check(said.get("ended") is not None,
          "an application the window manager ended was not said as an alert")
    check(said.get("turned off") is not None and said.get("off held") is not None,
          "an application turned off in Preferences still showed a banner: %r"
          % ((said.get("turned off"), said.get("off held")),))

    if fails:
        print("FAIL: %d of %d checks on notifications on the desktop:"
              % (len(fails), checks + len(fails)))

        for f in fails:
            print("  " + f)

        return 1

    print("PASS: %d checks on notifications on the desktop at %dx%d - a banner at the "
          "top right that keeps nobody's keys, gone by itself, an alert that stays "
          "until its cross, a press that opens, Do Not Disturb, and the history from "
          "the clock." % (checks, width, height))
    return 0


if __name__ == "__main__":
    sys.exit(main())

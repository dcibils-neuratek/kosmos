#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos Backlog's window, B3 and B4 (`docs/backlog.md` Part 6, `docs/backlog.html`).

300 made-up items in /Home/Backlog: a Bug Claude has answered Built, with
a picture, a log and a note of Diego's; a New App with a Question; a Fix
that is Done; and 297 new ones. The window opens on Open and reads the
heads on its worker, a chunk an ask, so its first rows are painted before
the last head is read; the time is printed. The sidebar's counts are held
to the fixtures. Waiting for Me shows the two waiting; a search for
"clock" leaves the Bug, whose conversation is Diego's note and Claude's
three answers in time order, and whose thumbnail is the picture's colour
on the screen. Then `report answer` over Telnet makes #4 Built while the
window is open, and the row changes with no press: the folder's pulse.
The window manager's lines for a window that waits name no Backlog.

B4, a new item: a capture is put in /Home/Captures, Control N opens the
New Item sheet, the kind is made Fix with the arrows (which turns the log's
tick off), the title and the text are typed, Return in the title going to
the text, the capture is pressed among the recent ones, and Control Return
adds. The row is #301 at once; the file read back over Telnet has the kind,
the title, the text and the picture's name and no log; the capture is
deleted, and #301's own copy is the same bytes and its thumbnail is the
capture's colour on the screen. Then a sheet with a title typed asks before
Escape throws it away, Escape again keeps editing, and Throw Away writes
nothing.

The window is kept as `build/backlog/window.png` and the sheet as
`build/backlog/sheet.png`, to be put beside the page.

**Controls**: `--elsewhere`: the answer is written into a copy of #4 in
another folder, so the window's folder never changes and the pulse check
must fail. `--with-log`: the new item is left a Bug, whose log tick is on,
so #301.log is written and the check that no log is written must fail.

Usage: run_backlog.py IMAGE [--elsewhere | --with-log]
"""

import os
import random
import re
import struct
import sys
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

FOLDER = "/Home/Backlog"
ITEMS = 300
KINDS = ["bug", "fix", "feature", "app", "idea", "design"]
TEAL = (0x20, 0xc0, 0xa0)
ORANGE = (0xf0, 0x80, 0x20)
CAPTURE = "/Home/Captures/screenshot-2026-12-10-120000.png"
TITLE, TEXT = "a word cut short", ("the last letter is missing from every word in the title bar when the window "
                "is narrow and the font is large enough to fill it")
KEY_NAMES = {" ": "spc", ".": "dot", ",": "comma", "-": "minus"}
NO_LOG = "was written with the log's tick off"

# The fixtures, written on the machine by one script rather than 300 puts.
MAKE = r'''
local F = "/Home/Backlog"
if not fs.getattr(F) then fs.send(F, { type = "mkdir" }) end
local function put(name, text) assert(fs.write(F .. "/" .. name, text)) end

put("1.md", [[
kind: bug
title: The Deskbar's clock covers the Wi-Fi indicator
about: Deskbar
soon: now
state: new
machine: Lenovo ThinkCentre M700
version: 0.12.329
screen: 1280x800
written: 2026-11-20 14:32
pictures: 1-1.png
log: 1.log

At 1280 by 800 the clock sits over the Wi-Fi arcs.

## 2026-11-21 09:10
Still there after a boot.
]])
put("1.answers.md", [[
state: built
version: 0.12.341

## 2026-11-20 16:02 read
## 2026-11-20 16:05 planned
On the roadmap as an OPEN fix.
## 2026-11-22 08:40 built
Built in 0.12.341.
]])
put("1.log", ("a line of the log\n"):rep(400))

put("2.md", [[
kind: app
title: A podcast player
about: Other
soon: later
state: new
written: 2026-11-25 10:00

Something to follow a few podcasts.
]])
put("2.answers.md", [[
## 2026-11-25 16:40 question
Inside Music, or an application of its own?
]])

put("3.md", [[
kind: fix
title: A word without its apostrophe in Transfer
about: Transfer
soon: soon
state: new
written: 2026-11-26 10:00

## 2026-11-26 12:00 done
Works.
]])
put("3.answers.md", [[
## 2026-11-26 11:00 built
Built.
]])

local kinds = { "bug", "fix", "feature", "app", "idea", "design" }
local soons = { "later", "soon", "now" }

for n = 4, %d do
  put(n .. ".md", ("kind: %%s\ntitle: Made-up item %%d\nabout: Other\nsoon: %%s\nstate: new\n"
      .. "written: 2026-11-01 12:00\n\nA made-up item for the window's suite.\n"):format(
      kinds[n %% 6 + 1], n, soons[n %% 3 + 1]))
end
print("BACKLOG MADE")
''' % ITEMS

ANSWER = b"state: built\nversion: 0.12.999\n\nBuilt in 0.12.999.\n"
PLANNED = b"state: planned\n\nOn the roadmap.\n"


def png(width, height, rgb):
    """A PNG of one colour."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    row = b"\x00" + bytes(rgb) * width
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(row * height))
            + chunk(b"IEND", b""))


def expected_counts():
    """The counts the sidebar must say: #1 Built and #2 a Question wait,
    #3 is Done, and every other item is new."""
    c = {"open": 0, "waiting": 2, "done": 1, "all": ITEMS}
    c.update({k: 0 for k in KINDS})
    c["open"] = ITEMS - 1
    c["bug"] += 1
    c["app"] += 1
    for n in range(4, ITEMS + 1):
        c[KINDS[n % 6]] += 1
    kinds = " ".join("%s=%d" % (k, c[k]) for k in KINDS)
    return "open=%d waiting=%d done=%d all=%d %s" % (c["open"], c["waiting"], c["done"], c["all"], kinds)


def near(a, b, by):
    return all(abs(p - q) <= by for p, q in zip(a, b))


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    elsewhere = "--elsewhere" in sys.argv
    with_log = "--with-log" in sys.argv
    keep_pen = "--keep-pen" in sys.argv     # the control: Undo never pressed
    fails, said = [], {}

    def check(ok, what):
        if not ok:
            fails.append(what)

    import run_screenshot as R                                  # noqa: E402
    import run_servers as S                                     # noqa: E402

    if R.machine(image) != "x86_64":
        print("FAIL: run_backlog.py runs on x86-64 only for now")
        return 1

    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)

    def wait(text, since, seconds=30):
        """The line `text` begins, or None after `seconds`."""
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            guest._read_available()
            at = guest.seen.find(text, since)
            if at >= 0 and "\n" in guest.seen[at:]:
                return guest.seen[at:].split("\n", 1)[0].rstrip("\r")
            time.sleep(0.05)

        return None

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        s = S.connect(telnet)
        s.put(MAKE.encode(), "/Temporary/backlog-make.lua")
        made = s.run("/Temporary/backlog-make.lua").decode(errors="replace")
        check("BACKLOG MADE" in made, "the fixtures were not written: %r" % made[-300:])
        s.put(png(320, 200, TEAL), FOLDER + "/1-1.png")

        mark = len(guest.seen)
        s.run("open backlog")
        placed = guest.wait_for_line("wm: window Backlog at ", "the Backlog window", mark)
        wx, wy, ww, wh = (int(v) for v in re.match(r"(\d+),(\d+) (\d+)x(\d+)", placed).groups())

        loaded = wait("backlog: %d items in " % ITEMS, mark, 120)
        check(loaded is not None, "the window never said it had read %d items" % ITEMS)
        if loaded:
            ms, at = (int(v) for v in re.search(r"in (\d+) ms, first rows painted at (\d+) read", loaded).groups())
            said["read_ms"], said["painted_at"] = ms, at
            check(0 < at < ITEMS, "the first rows were painted with %d of %d heads read, not before "
                                  "the last" % (at, ITEMS))
        first = wait("backlog: first rows painted at ", mark, 5)
        said["first_rows"] = first

        counts = wait("backlog: counts ", mark, 10)
        check(counts is not None and counts.endswith(expected_counts()),
              "the sidebar's counts are %r, not %r" % (counts, expected_counts()))
        check(wait("backlog: showing #%d" % ITEMS, mark, 20) is not None,
              "the newest item, #%d, was not shown on the right" % ITEMS)

        places = wait("backlog: places ", mark, 10)
        width, height, _ = R.parse_ppm(guest.screendump())

        def spot(name):
            m = re.search(r"\b" + re.escape(name) + r" (\d+),(\d+)", places or "")
            return (int(m.group(1)), int(m.group(2))) if m else None

        def click(x, y):
            guest.mouse_to(*R._to_tablet(wx + x, wy + y, width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)

        def type_text(text):
            for ch in text:
                guest.sendkey(KEY_NAMES.get(ch, ch))

        def place(line, name):
            m_ = re.search(r"\b" + re.escape(name) + r" (\d+),(\d+)", line or "")
            return (int(m_.group(1)), int(m_.group(2))) if m_ else None

        def keep_window(name):
            import kosmos_vnc as V                              # noqa: E402
            w_, h_, rgb = R.parse_ppm(guest.screendump())
            rows = [rgb[(y * w_ + wx) * 3:(y * w_ + wx + ww) * 3] for y in range(wy, min(h_, wy + wh))]
            os.makedirs(os.path.join(ROOT, "build", "backlog"), exist_ok=True)
            V.png(os.path.join(ROOT, "build", "backlog", name), ww, len(rows), b"".join(rows))

        # Waiting for Me: the Question and the Built, the newest first.
        m = len(guest.seen)
        click(*spot("waiting"))
        check(wait("backlog: filter waiting, 2 shown", m, 15) is not None,
              "Waiting for Me did not show the two waiting")
        check(wait("backlog: showing #2", m, 15) is not None, "Waiting for Me did not show #2 first")

        # A search leaves the Bug, read whole: one note and three answers.
        m = len(guest.seen)
        guest.sendkey("ctrl-f")
        for ch in "clock":
            guest.sendkey(ch)
        check(wait('backlog: filter search "clock", 1 shown', m, 15) is not None,
              "the search for clock did not leave one item")
        shown = wait("backlog: showing #1,", m, 15)
        check(shown is not None and "4 in the conversation" in shown,
              "#1's conversation is not Diego's note and Claude's three answers: %r" % shown)

        thumb = wait("backlog: thumbnail 1-1.png at ", m, 20)
        check(thumb is not None, "#1's picture was not drawn as a thumbnail")
        if thumb:
            tx, ty = (int(v) for v in re.search(r"at (\d+),(\d+)", thumb).groups())
            time.sleep(0.5)
            _, _, at = R.pixel_reader(guest.screendump())
            pixel = at(wx + tx + 75, wy + ty + 47)
            said["thumbnail"] = pixel
            check(near(pixel, TEAL, 6), "the thumbnail's middle is %r, not the picture's %r" % (pixel, TEAL))

        # The window as it stands, to be put beside its page.
        keep_window("window.png")

        # Claude answers #4 while the window is open: its row changes by itself.
        m = len(guest.seen)
        s.put(ANSWER, "/Temporary/backlog-answer.md")
        if elsewhere:
            s.run("mkdir /Temporary/Elsewhere")
            s.put(s.get(FOLDER + "/4.md"), "/Temporary/Elsewhere/4.md")
            out = s.run("report answer 4 /Temporary/backlog-answer.md --folder /Temporary/Elsewhere")
        else:
            out = s.run("report answer 4 /Temporary/backlog-answer.md")
        check(b"report: answered #4" in out, "report answer was refused: %r" % out)
        check(wait("backlog: #4 now Built", m, 20) is not None,
              "the window did not change #4 to Built after report answer, with no press")
        if not elsewhere:
            check(b"report: the banner posted, Built in 0.12.999" in out, "report answer posted no banner: %r" % out)
            check(wait("notifications: banner ", m, 20) is not None
                  and "Claude answered #4" in guest.seen[m:], "the banner for #4 was not shown")
        recount = wait("backlog: counts ", m, 5)
        check(recount is not None and " waiting=3 " in recount,
              "after #4 was Built, Waiting for Me does not count three: %r" % recount)

        # B4: a new item, written in the sheet.
        new = ITEMS + 1
        capture = png(320, 200, ORANGE)
        s.run("mkdir /Home/Captures")
        s.put(capture, CAPTURE)

        m = len(guest.seen)
        guest.sendkey("ctrl-n")
        check(wait("backlog: new item sheet at ", m, 15) is not None, "Control N did not open the New Item sheet")
        check(wait("backlog: sheet ready, ", m, 20) is not None, "the sheet's facts were never read")

        if not with_log:
            guest.sendkey("shift-tab")
            guest.sendkey("right")
            check(wait("backlog: kind fix, log off", m, 10) is not None,
                  "the arrow on Kind did not make it Fix with the log's tick off")
            guest.sendkey("tab")

        type_text(TITLE)
        guest.sendkey("ret")
        type_text(TEXT)

        # The keys are taken before the pointer is used: a click overtakes
        # keys still on their way, and they land on what it focused.
        settled, last = time.monotonic() + 10, None
        while time.monotonic() < settled:
            now = guest.screendump()
            if now == last:
                break
            last = now
            time.sleep(0.3)

        recent = None
        deadline = time.monotonic() + 15
        while recent is None and time.monotonic() < deadline:
            guest._read_available()
            for line in guest.seen[m:].splitlines():
                line = line.rstrip("\r")
                if line.startswith("backlog: sheet recent ") and line.endswith(" " + CAPTURE):
                    recent = place(line, "at")
            time.sleep(0.1)
        check(recent is not None, "the capture was not among the sheet's recent ones")
        if recent:
            click(*recent)
            check(wait("backlog: attached %s (recent)" % CAPTURE, m, 10) is not None,
                  "pressing the recent capture did not attach it")
        keep_window("sheet.png")

        guest.sendkey("ctrl-ret")
        check(wait("backlog: adding #%d, %s, 1 pictures" % (new, "bug" if with_log else "fix"), m, 10)
              is not None, "Control Return did not add #%d with its picture at the press" % new)
        added = wait("backlog: added #%d, " % new, m, 30)
        check(added is not None, "#%d was not written" % new)
        check(wait("backlog: showing #%d" % new, m, 20) is not None, "the new row was not chosen in the list")

        thumb = wait("backlog: thumbnail %d-1.png at " % new, m, 20)
        s.run("rm " + CAPTURE)
        item = s.get("%s/%d.md" % (FOLDER, new)).decode(errors="replace")
        said["new_item"] = item
        check(("kind: %s\n" % ("bug" if with_log else "fix")) in item, "#%d's kind is wrong: %r" % (new, item))
        check("title: %s\n" % TITLE in item, "#%d's title is not what was typed: %r" % (new, item))
        check("\n%s\n" % TEXT in item, "#%d's text is not what was typed: %r" % (new, item))
        check("pictures: %d-1.png\n" % new in item, "#%d does not name its picture: %r" % (new, item))
        check(s.get("%s/%d-1.png" % (FOLDER, new)) == capture,
              "#%d-1.png is not a copy of the capture, byte for byte" % new)
        listing = s.run("ls " + FOLDER).decode(errors="replace")
        check("log:" not in item and ("%d.log" % new) not in listing, "#%d.log %s" % (new, NO_LOG))

        check(thumb is not None, "#%d's picture was not drawn as a thumbnail" % new)
        if thumb:
            tx, ty = (int(v) for v in re.search(r"at (\d+),(\d+)", thumb).groups())
            time.sleep(0.5)
            _, _, at = R.pixel_reader(guest.screendump())
            pixel = at(wx + tx + 75, wy + ty + 47)
            said["new_thumbnail"] = pixel
            check(near(pixel, ORANGE, 6), "with the capture deleted, #%d's thumbnail is %r, not %r"
                                          % (new, pixel, ORANGE))

        # Escape with a title typed asks; Escape again keeps it; Throw Away writes nothing.
        m = len(guest.seen)
        guest.sendkey("ctrl-n")
        check(wait("backlog: new item sheet at ", m, 15) is not None, "Control N did not open the sheet again")
        type_text("x")
        guest.sendkey("esc")
        asked = wait("backlog: asking before throwing away the new item", m, 10)
        check(asked is not None, "Escape with a title typed closed the sheet without asking")
        m = len(guest.seen)
        guest.sendkey("esc")
        check(wait("backlog: kept editing", m, 10) is not None, "Escape on the question did not keep editing")
        guest.sendkey("esc")
        asked = wait("backlog: asking before throwing away the new item", m, 10)
        throw = place(asked, "throw")
        check(throw is not None, "the question said nowhere for Throw Away: %r" % asked)
        if throw:
            click(*throw)
            check(wait("backlog: new item sheet closed, thrown away", m, 10) is not None,
                  "Throw Away did not close the sheet")
        listing = s.run("ls " + FOLDER).decode(errors="replace")
        check(("%d.md" % (new + 1)) not in listing, "a thrown-away item was written as #%d" % (new + 1))

        # B7, answering back. `backlog N` hands the open window item N.
        def show(n):
            mark = len(guest.seen)
            s.put(('fs.send("/Running/wm", { type = "launch", program = "backlog", args = "%d", '
                   'wait = false })\n' % n).encode(), "/Temporary/show.lua")
            s.run("/Temporary/show.lua")
            check(wait("backlog: the open Backlog shows #%d" % n, mark, 20) is not None,
                  "backlog %d did not hand the open window #%d" % (n, n))
            return mark

        def item(n):
            return s.get("%s/%d.md" % (FOLDER, n)).decode(errors="replace")

        s.put(PLANNED, "/Temporary/backlog-planned.md")

        # A Question: a reply field, and Works not offered (the control).
        m = show(2)
        asked_line = wait("backlog: #2 a question, ", m, 15)
        check(asked_line is not None, "the Question #2 shows no reply field")
        check("backlog: #2 built," not in guest.seen[m:], "Works is offered on #2, which is not Built")
        if asked_line:
            click(*place(asked_line, "field"))
            type_text("as a page in music")
            guest.sendkey("ret")
            check(wait("backlog: #2 replied", m, 15) is not None, "Return in the reply field wrote nothing")
            check("as a page in music" in item(2), "the reply is not in 2.md: %r" % item(2)[-200:])

        # Built: Works makes it Done.
        m = show(4)
        built = wait("backlog: #4 built, ", m, 15)
        check(built is not None, "the Built #4 shows no Works")
        if built:
            time.sleep(0.5)
            with open("build/backlog/built.ppm", "wb") as f_:
                f_.write(guest.screendump())
            click(*place(built, "Works"))
            check(wait("backlog: #4 works, Done", m, 15) is not None, "Works wrote nothing")
            check(re.search(r"## \d{4}-\d\d-\d\d \d\d:\d\d done", item(4)), "4.md has no Done note")

        # Still Broken with a note, written while report answer writes the
        # answers file: both kept, each by its own writer.
        m = show(1)
        built = wait("backlog: #1 built, ", m, 15)
        check(built is not None, "the Built #1 shows no Still Broken")
        if built:
            click(*place(built, "Broken"))
            sheet_ = wait("backlog: note sheet Still Broken on #1, ", m, 15)
            check(sheet_ is not None, "Still Broken opened no sheet")
            if sheet_:
                click(*place(sheet_, "text"))
                type_text("still over the arcs")
                out = s.run("report answer 1 /Temporary/backlog-planned.md")
                click(*place(sheet_, "Broken"))
                check(wait("backlog: #1 still broken, Open again", m, 15) is not None,
                      "Still Broken in the sheet wrote nothing")
                check(b"report: answered #1" in out, "report answer 1 was refused: %r" % out)
                check(re.search(r"open\nstill over the arcs", item(1)), "1.md lacks the note: %r" % item(1)[-200:])
                check("On the roadmap." in s.get(FOLDER + "/1.answers.md").decode(errors="replace"),
                      "1.answers.md lost the answer written beside the note")

        # Under Do Not Disturb the banner is held and the row still changes.
        s.put(b'use("/Kosmos/Libraries/prefs.lua").open("notifications", {}):set("dnd", true)\n',
              "/Temporary/dnd.lua")
        s.run("/Temporary/dnd.lua")
        m = len(guest.seen)
        out = s.run("report answer 5 /Temporary/backlog-planned.md")
        check(b"report: the banner posted, Planned" in out, "report answer 5 posted no banner: %r" % out)
        check(wait("backlog: #5 now Planned", m, 20) is not None, "#5's row did not change under Do Not Disturb")
        check(wait("held, Do Not Disturb", m, 20) is not None, "the banner was not held under Do Not Disturb")
        s.put(b'use("/Kosmos/Libraries/prefs.lua").open("notifications", {}):set("dnd", false)\n',
              "/Temporary/dnd.lua")
        s.run("/Temporary/dnd.lua")

        # B5, Super+B with Backlog open: the screen as it was, handed to
        # this window as a new item's picture, and no second window.
        import run_lock as K
        import run_screenshot_app as SA
        time.sleep(2)                       # the question's sheet gone from the screen
        dw, dh, before = R.parse_ppm(guest.screendump())
        m = len(guest.seen)
        K.chord(guest, "meta_l", "b")
        shot = wait("screenshot: /Home/Captures/", m, 40)
        check(shot is not None, "Super+B took no screenshot")
        check(wait("backlog: the open Backlog takes ", m, 30) is not None,
              "Super+B's picture was not handed to the open Backlog")
        check(wait("backlog: new item sheet at ", m, 15) is not None,
              "Super+B did not open the sheet in the open Backlog")
        check("wm: window Backlog at" not in guest.seen[m:], "Super+B opened a second Backlog window")
        if shot:
            # Backlog's window, where nothing moves by itself; System
            # Monitor's graphs and the Deskbar do. The screendump has the
            # arrow and the picture leaves it out, a few points at most.
            pw, ph, at = SA.read_png(s.get(shot.split()[1].rstrip(",")))
            points = [(x, y) for y in range(wy, wy + wh, 9) for x in range(wx, wx + ww, 9)]
            differ = sum(1 for x, y in points
                         if at(x, y) != tuple(before[(y * dw + x) * 3:(y * dw + x) * 3 + 3]))
            said["super_b_differ"] = differ
            check((pw, ph) == (dw, dh) and differ <= 6,
                  "Super+B's picture is not the screen before the key: %d of %d points in "
                  "Backlog's window differ" % (differ, len(points)))
            # The same comparison against the screen with the sheet open must
            # see the sheet: the check above could otherwise pass on anything.
            time.sleep(1)
            _, _, after = R.parse_ppm(guest.screendump())
            seen_sheet = sum(1 for x, y in points
                             if at(x, y) != tuple(after[(y * dw + x) * 3:(y * dw + x) * 3 + 3]))
            said["super_b_sheet"] = seen_sheet
            check(seen_sheet > 100, "the picture matched the screen with the sheet open too (%d points "
                                    "differ), so the comparison sees nothing" % seen_sheet)

        # B6, marking the picture: a box, a hide and a pen line, the pen
        # undone, then Done. The kept picture is red on the box's edge,
        # blurred under the hide and as it was under the undone pen and
        # everywhere else; the capture is untouched.
        sheet_line = wait("backlog: sheet picture ", m, 15)
        mark_at = place(sheet_line, "Mark")
        check(mark_at is not None, "the attached picture said nowhere for Mark: %r" % sheet_line)
        if shot and mark_at:
            capture = shot.split()[1].rstrip(",")
            original = s.get(capture)
            m = len(guest.seen)
            click(*mark_at)
            opened = wait("annotate: sheet open, ", m, 20)
            check(opened is not None, "Mark did not open the sheet")
            g = re.search(r"the picture at (\d+),(\d+) (\d+)x(\d+) of (\d+)x(\d+)", opened or "")
            if g:
                ox, oy, dw_, dh_, pw_, ph_ = (int(v) for v in g.groups())
                k = dw_ / pw_

                def at_pic(px, py):
                    return ox + round(px * k), oy + round(py * k)

                def drag(points):
                    x, y = at_pic(*points[0])
                    guest.mouse_to(*R._to_tablet(wx + x, wy + y, width, height))
                    time.sleep(0.3)
                    guest.mouse_button(True)
                    time.sleep(0.2)
                    for p_ in points[1:]:
                        x, y = at_pic(*p_)
                        guest.mouse_to(*R._to_tablet(wx + x, wy + y, width, height))
                        time.sleep(0.15)
                    guest.mouse_button(False)
                    time.sleep(0.4)

                BOX, HIDE, PEN = (200, 200, 700, 500), (900, 300, 1300, 450), (300, 760, 900, 760)
                drag([(BOX[0], BOX[1]), (450, 350), (BOX[2], BOX[3])])
                check(wait("annotate: box 1 marks", m, 10) is not None, "the box was not kept")
                click(*place(opened, "Hide"))
                drag([(HIDE[0], HIDE[1]), (HIDE[2], HIDE[3])])
                check(wait("annotate: hide 2 marks", m, 10) is not None, "the hide was not kept")
                click(*place(opened, "Pen"))
                drag([(PEN[0], PEN[1]), (500, PEN[1]), (700, PEN[1]), (PEN[2], PEN[3])])
                check(wait("annotate: pen 3 marks", m, 10) is not None, "the pen line was not kept")
                os.makedirs("build/backlog", exist_ok=True)
                with open("build/backlog/mark.ppm", "wb") as f_:
                    f_.write(guest.screendump())
                if not keep_pen:
                    click(*place(opened, "Undo"))
                    check(wait("annotate: undone, 2 marks", m, 10) is not None, "Undo did not take the pen away")
                click(*place(opened, "Done"))
                kept = wait("backlog: marked ", m, 20)
                check(kept is not None and ("with 3 marks" if keep_pen else "with 2 marks") in kept,
                      "Done kept no marked picture: %r" % kept)
                if kept:
                    _, _, was = SA.read_png(original)
                    mw_, mh_, now = SA.read_png(s.get(kept.rsplit(" kept as ", 1)[1]))
                    red = sum(1 for x in range(BOX[0] + 20, BOX[2] - 20, 20)
                              if any(c[0] > 200 and c[1] < 90 and c[2] < 80
                                     for c in (now(x, y) for y in range(BOX[1] - 8, BOX[1] + 9))))
                    hidden = sum(1 for y in range(HIDE[1] + 4, HIDE[3] - 4, 4)
                                 for x in range(HIDE[0] + 4, HIDE[2] - 4, 4) if now(x, y) != was(x, y))
                    pen = sum(1 for x in range(PEN[0], PEN[2], 10)
                              if any(now(x, y) != was(x, y) for y in range(PEN[1] - 8, PEN[1] + 9)))
                    inside = [(x, y) for y in range(0, mh_, 37) for x in range(0, mw_, 37)
                              if not (BOX[0] - 12 <= x <= BOX[2] + 12 and BOX[1] - 12 <= y <= BOX[3] + 12)
                              and not (HIDE[0] - 40 <= x <= HIDE[2] + 40 and HIDE[1] - 40 <= y <= HIDE[3] + 40)]
                    away = sum(1 for x, y in inside if now(x, y) != was(x, y))
                    said["marks"] = dict(red=red, hidden=hidden, pen=pen, away=away)
                    check((mw_, mh_) == (pw_, ph_), "the marked picture is %dx%d" % (mw_, mh_))
                    check(red >= 20, "the box's top edge is not red: %d of 23 points" % red)
                    check(hidden >= 60, "the hide changed %d points under it" % hidden)
                    check(pen == 0, "the undone pen line left %d points" % pen)
                    check(away <= 2, "%d points away from the marks changed" % away)
                    check(s.get(capture) == original, "the capture in /Home/Captures changed")
        s.close()

        # The gate's lines for a window that waits (`nowait.md`), for this one.
        for line in guest.seen.splitlines():
            if "Backlog" in line and ("shown before it had drawn" in line
                                      or "is not collecting its events" in line):
                fails.append("the window waited: " + line.strip())
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        seen = guest.seen
        guest.close()
        os.makedirs("build/backlog", exist_ok=True)
        with open("build/backlog/serial.txt", "w") as f_:
            f_.write(seen)

    print("backlog: %r" % said)

    if elsewhere:
        if fails:
            print("backlog: control --elsewhere failed as it must: %s" % fails[0])
            return 0
        print("backlog: control --elsewhere passed, and a control must fail")
        return 1

    if keep_pen:
        bit = [f for f in fails if "undone pen line" in f]
        if bit:
            print("backlog: control --keep-pen failed as it must: %s" % bit[0])
            return 0
        print("backlog: control --keep-pen did not fail on the pen, and it must: %r" % fails)
        return 1

    if with_log:
        bit = [f for f in fails if NO_LOG in f]
        if bit:
            print("backlog: control --with-log failed as it must: %s" % bit[0])
            return 0
        print("backlog: control --with-log did not fail on the log, and it must: %r" % fails)
        return 1

    if fails:
        for f in fails:
            print("FAIL: " + f)
        print("--- backlog's lines ---")
        print("\n".join(l for l in seen.splitlines() if "backlog" in l.lower())[-3000:])
        return 1

    print("PASS: backlog - %d items read on the worker, the first rows painted at %s of them in %s ms, "
          "the counts, Waiting for Me, a search, a conversation in order, a thumbnail on the screen, "
          "an answer arriving by the folder's pulse, a new item written in the sheet with a copied "
          "picture and no log, its row there at the press, and Super+B handing the open window "
          "the screen as it was" % (ITEMS, said.get("painted_at"), said.get("read_ms")))
    return 0


if __name__ == "__main__":
    sys.exit(main())

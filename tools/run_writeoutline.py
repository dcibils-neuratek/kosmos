#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Write's outline (`docs/write.md` R4).

One boot, on a report of five headings over several pages:

  - the dots' Outline opens the sidebar on the headings, and a press on the
    fourth puts the caret before it: a letter typed goes there;
  - the second heading dragged to the end takes its own section with it and
    nothing else, and Control-Z puts it back;
  - the switch at the top shows the pages, and the last can be scrolled to;
  - Table of Contents lists the five, and a press with Control on the last
    goes to it; with one level it lists three, in the PDF each goes to its
    heading, and Word's file reads back with it.

Control: `--still` presses the heading and does not drag it; it must fail.

Usage: run_writeoutline.py IMAGE [control]
"""

import importlib
import os
import re
import subprocess
import sys
import time

import run_screenshot as R
import run_servers as S
import scratch
from run_capture import key
from run_photos import LAUNCH, LUA
from run_writeapp import save_here, write_menu

HERE = os.path.dirname(os.path.abspath(__file__))
FILE = "/Home/report.write"
HEADINGS = [(1, "Why the path matters"), (2, "Who uses it"), (1, "What it would cost"),
            (2, "Three options"), (1, "Recommendation")]
LINES = 14

MAKE = """
local wd = use("/Kosmos/Libraries/writedoc.lua")
local doc, body = wd.new(), {}
for level, text in ([[%s]]):gmatch("(%%d) ([^\\n]+)") do
  body[#body + 1] = { style = "Heading " .. level, runs = { { text = text } } }
  for i = 1, %d do
    body[#body + 1] = { style = "Body", runs = { { text = text .. ", line " .. i .. ". " .. ("Words enough for a line or two. "):rep(4) } } }
  end
end
doc.body = body
print("MADE " .. tostring(wd.save("%s", doc)))
"""

READ = """
local doc = use("/Kosmos/Libraries/writedoc.lua").open("%s")
for _, p in ipairs(doc.body) do
  print("PARA " .. tostring(p.style) .. "|" .. use("/Kosmos/Libraries/richtext.lua").plain(p):sub(1, 40))
end
"""


def whole(order):
    """The document's paragraphs, its headings in `order`."""
    out = []
    for i in order:
        level, text = HEADINGS[i]
        out.append(("Heading %d" % level, text))
        out += [("Body", "%s, line %d." % (text, n + 1)) for n in range(LINES)]
    return out


def main():
    image = sys.argv[1]
    control = next((a for a in sys.argv[2:] if a.startswith("--")), None)
    fails = []

    def check(ok, what):
        if not ok:
            fails.append(what)

    disk = os.path.join(scratch.directory("writeoutline"), "disk.img")
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "64"], check=True,
                   capture_output=True, cwd=os.path.dirname(HERE))
    os.environ["KOSMOS_DISK"] = disk
    importlib.reload(R)
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web)

    def wait(pattern, since, what, seconds=40):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            m = re.search(pattern, guest.seen[since:])

            if m and "\n" in guest.seen[since + m.end():]:
                return m
            time.sleep(0.05)

        raise R.Failure("the guest never said %s within %ds" % (what, seconds))

    def script(source):
        session.put(source.encode() + b"\n", "/Temporary/outline_ask.lua")
        return session.run("/Temporary/outline_ask.lua").decode(errors="replace")

    def point(x, y):
        guest.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
        time.sleep(0.3)

    def press(x, y):
        point(x, y)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)

    def saved():
        """The file's paragraphs, after Control-S."""
        mark = len(guest.seen)
        guest.sendkey("ctrl-s")
        wait(r"writer: saved ", mark, "the report saved")
        return re.findall(r"PARA ([^|]*)\|(.*?)\r?\n", script(READ % FILE))

    def same(got, want):
        return len(got) == len(want) and all(g[0] == w[0] and g[1].startswith(w[1])
                                             for g, w in zip(got, want))

    def shot(name):
        if os.environ.get("OUTLINE_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["OUTLINE_SHOT"], name), "wb") as f:
                f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        made = script(MAKE % ("\n".join("%d %s" % h for h in HEADINGS), LINES, FILE))
        check("MADE true" in made, "the report was not made: %r" % made[-300:])

        session.put(LAUNCH.format(args=FILE).replace('"photo"', '"writer"').encode(), "/Temporary/launch.lua")
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua")
        at = wait(r"wm: window report\.write - Kosmos Write at (\d+),(\d+)", mark, "Write's window")
        wx, wy = int(at.group(1)), int(at.group(2))
        wait(r"writer: tool dots at ", mark, "Write's tools")
        time.sleep(1.5)
        sw, sh, _ = R.parse_ppm(guest.screendump())

        # ---- The headings, and one pressed -------------------------------------
        mark = len(guest.seen)
        check(write_menu(guest, sw, sh, wx, wy, "dots", "Outline") is not None, "the dots have no Outline")
        row = wait(r"writer: sidebar outline, its first row at (\d+),(\d+)", mark, "the outline shown")
        x0, y0 = int(row.group(1)), int(row.group(2))

        def heading(i):
            return x0, y0 + 28 * i

        mark = len(guest.seen)
        press(*heading(3))
        wait(r"writer: at heading 4, paragraph %d\b" % (3 * (LINES + 1) + 1), mark, "the fourth heading gone to")
        time.sleep(1)
        shot("outline")
        guest.sendkey("x")
        time.sleep(0.5)
        got = saved()
        check(len(got) > 45 and got[45] == ("Heading 2", "xThree options"),
              "a letter typed after the press went elsewhere: %r" % got[45:46])
        guest.sendkey("ctrl-z")

        # ---- A section dragged ---------------------------------------------------
        mark = len(guest.seen)
        point(*heading(1))
        guest.mouse_button(True)
        time.sleep(0.2)

        if control != "--still":
            for step in (2, 3, 4, 5):
                point(*heading(step))

        shot("dragged")
        guest.mouse_button(False)
        time.sleep(1.5)
        got = saved()
        check(same(got, whole([0, 2, 3, 4, 1])), "the section dragged to the end left the headings as %r"
              % [g[1] for g in got if g[0] != "Body"])
        shot("moved")
        guest.sendkey("ctrl-z")
        time.sleep(1)
        check(same(saved(), whole(range(5))), "Control-Z did not put the section back")

        # ---- The pages -----------------------------------------------------------
        mark = len(guest.seen)
        press(60, y0 - 28 // 2 - 48 + 24)
        wait(r"writer: sidebar pages", mark, "the pages shown")
        point(90, y0 + 200)
        time.sleep(1)
        before = R.parse_ppm(guest.screendump())[2]

        for _ in range(30):
            guest.mouse_button(True, "wheel-down")
            time.sleep(0.02)
            guest.mouse_button(False, "wheel-down")

        time.sleep(1.5)
        after = R.parse_ppm(guest.screendump())[2]

        def strip(px, left, right):
            return b"".join(px[3 * (sw * y + wx + left):3 * (sw * y + wx + right)]
                            for y in range(wy + y0 + 40, wy + 700))

        check(strip(before, 10, 150) != strip(after, 10, 150), "the wheel did not turn the pages' list")
        check(strip(before, 200, 800) == strip(after, 200, 800), "the wheel over the list moved the document")
        shot("pages")

        # ---- A table of contents --------------------------------------------------
        guest.sendkey("ctrl-home")
        time.sleep(0.5)
        mark = len(guest.seen)
        check(write_menu(guest, sw, sh, wx, wy, "dots", "Table of Contents") is not None,
              "the dots have no Table of Contents")
        last = wait(r"writer: contents at paragraph 1, 5 entries, the last at (\d+),(\d+)", mark, "the contents put in")
        time.sleep(1)
        shot("contents")
        mark = len(guest.seen)
        key(guest, "ctrl", True)
        time.sleep(0.2)
        press(int(last.group(1)), int(last.group(2)))
        key(guest, "ctrl", False)
        wait(r"writer: gone to paragraph %d, page [2-9]" % (4 * (LINES + 1) + 2), mark, "the last heading gone to", 10)

        guest.sendkey("ctrl-home")
        time.sleep(1)
        at = re.findall(r"writer: control contents_levels at (\d+),(\d+) (\d+)x(\d+)", guest.seen)
        check(at, "the panel has no levels for the contents")
        x, y, w, h = (int(v) for v in at[-1])
        mark = len(guest.seen)
        press(x + w // 2, y + h // 2)
        menu = wait(r"writer: menu contents_levels at (\d+),(\d+)", mark, "the levels' list", 10)
        press(int(menu.group(1)) + 30, int(menu.group(2)) + 4 + 15)
        wait(r"writer: contents of 1 levels, 3 headings", mark, "one level chosen", 10)

        mark = len(guest.seen)
        guest.sendkey("ctrl-e")
        save_here(guest, mark)
        wait(r"writer: exported /Home/report\.pdf", mark, "the PDF written")
        links = re.findall(rb"/Dest \[(\d+) 0 R /XYZ null [\d.]+ null\]", session.get("/Home/report.pdf"))
        check(len(links) == 3 and len(set(links)) == 3, "the PDF's contents go to %r" % links)

        mark = len(guest.seen)
        write_menu(guest, sw, sh, wx, wy, "dots", "Export", "Word Document\u2026")
        save_here(guest, mark)
        wait(r"writer: exported .*report\.docx", mark, "the Word document written")
        out = script("""
local doc = use("/Kosmos/Libraries/docxread.lua").open("/Home/report.docx")
print("BACK " .. #doc.body .. " " .. tostring(doc.body[1].contents and doc.body[1].contents.levels))
""")
        check("BACK %d 1" % (5 * (LINES + 1) + 1) in out, "Word's file reads back as %r" % out[-200:])
        shot("contents-one")
    except (R.Failure, TimeoutError) as why:
        fails.append(str(why))
        shot("stopped")
    finally:
        seen = guest.seen
        guest.close()

    if control:
        print("writeoutline: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                               else "PASSED: the checks do not bite"))
        return 0 if fails else 1

    if fails:
        print("\n".join("FAIL: " + f for f in fails))
        print("\n".join(l for l in seen.splitlines() if "writer" in l or "rror" in l)[-3000:])
        return 1

    print("PASS: writeoutline - the headings listed, one gone to, a section dragged and put back, the pages, and a table of contents")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Text and Markdown in Write, and a document out as text (`docs/write.md` R3).

One boot, with `notes.md` and `list.txt` in /Home:

  - `notes.md` opens as a document of its headings, lists and words, and
    Control-S writes `notes.write` beside it, `notes.md` as it was;
  - Export, Markdown asks before it writes over `notes.md`, and Cancel leaves
    the file alone; Replace writes it;
  - Export, Web Page writes `notes.html`, with its heading and its bold;
  - `list.txt` opens a line to a paragraph, and is written back the same.

Control: `--replace` presses Replace where the check presses Cancel; it must
fail.

Usage: run_writetext.py IMAGE [control]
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
from run_photos import LAUNCH, LUA
from run_writeapp import save_here, write_menu

HERE = os.path.dirname(os.path.abspath(__file__))

NOTES = """# Garden

Some **bold** and *italic* words,
on two lines.

- one
- two

> Said once
"""
LIST = "milk\n\n  bread\ntea\n"

# The Save panel's own Cancel, in its window.
PANEL_CANCEL = (475, 416)

READ = """
local rt = use("/Kosmos/Libraries/richtext.lua")
local doc = use("/Kosmos/Libraries/writedoc.lua").open("%s")
for _, p in ipairs(doc.body) do print("PARA " .. p.style .. "|" .. (p.list or "") .. "|" .. rt.plain(p) .. "|") end
"""


def main():
    image = sys.argv[1]
    control = next((a for a in sys.argv[2:] if a.startswith("--")), None)
    fails = []
    wx = wy = 0

    def check(ok, what):
        if not ok:
            fails.append(what)

    disk = os.path.join(scratch.directory("writetext"), "disk.img")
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
        session.put(source.encode() + b"\n", "/Temporary/text_ask.lua")
        return session.run("/Temporary/text_ask.lua").decode(errors="replace")

    def press(x, y):
        guest.mouse_to(*R._to_tablet(x, y, sw, sh))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)

    def paragraphs(path):
        """The saved document's, each `(style, list, words)`."""
        return re.findall(r"PARA ([^|]*)\|([^|]*)\|([^|]*)\|", script(READ % path))

    def open_file(name):
        nonlocal wx, wy
        session.put(LAUNCH.format(args="/Home/" + name).replace('"photo"', '"writer"').encode(),
                    "/Temporary/launch.lua")
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua")
        at = wait(r"wm: window %s - Kosmos Write at (\d+),(\d+)" % re.escape(name), mark, "%s's window" % name)
        wx, wy = int(at.group(1)), int(at.group(2))
        wait(r"writer: tool dots at ", mark, "Write's tools")
        time.sleep(1.5)

    def export(item, answer=None):
        """`item` chosen from Export and its name accepted; `answer` is the
        button pressed when the name is taken."""
        mark = len(guest.seen)
        check(write_menu(guest, sw, sh, wx, wy, "dots", "Export", item) is not None, "the dots have no " + item)
        at = wait(r"wm: window Save[^\r\n]* at (\d+),(\d+)", mark, "the Save panel")
        time.sleep(1)
        shot("panel" + ("-" + answer if answer else ""))
        guest.sendkey("ret")

        if answer:
            box = wait(r"panel: replace [^\r\n]*\? replace (\d+),(\d+) cancel (\d+),(\d+)", mark, "Replace asked", 10)
            x, y = (int(v) for v in box.groups()[0 if answer == "replace" else 2:][:2])
            left, top = int(at.group(1)), int(at.group(2))
            time.sleep(0.5)
            shot("asked")
            press(left + x, top + y)

            if answer == "cancel":
                time.sleep(1)
                press(left + PANEL_CANCEL[0], top + PANEL_CANCEL[1])
                time.sleep(1)
                return

        wait(r"writer: exported ", mark, "the file written", 15)

    def shot(name):
        if os.environ.get("TEXT_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["TEXT_SHOT"], name), "wb") as f:
                f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        sw, sh, _ = R.parse_ppm(guest.screendump())
        session.put(NOTES.encode(), "/Home/notes.md")
        session.put(LIST.encode(), "/Home/list.txt")

        # ---- Markdown --------------------------------------------------------------
        open_file("notes.md")
        shot("markdown")
        mark = len(guest.seen)
        guest.sendkey("ctrl-s")
        save_here(guest, mark)
        wait(r"writer: saved /Home/notes\.write", mark, "the document saved")
        got = paragraphs("/Home/notes.write")
        check(got == [("Heading 1", "", "Garden"), ("Body", "", "Some bold and italic words, on two lines."),
                      ("Body", "bullet", "one"), ("Body", "bullet", "two"), ("Quote", "", "Said once")],
              "notes.write has %r" % got)

        export("Markdown\u2026", "replace" if control == "--replace" else "cancel")
        check(session.get("/Home/notes.md") == NOTES.encode(), "notes.md changed after Cancel")
        export("Markdown\u2026", "replace")
        check(session.get("/Home/notes.md") == NOTES.replace(",\non", ", on").encode(),
              "notes.md is %r" % session.get("/Home/notes.md"))

        export("Web Page\u2026")
        page = session.get("/Home/notes.html").decode(errors="replace")
        check("<title>notes</title>" in page and ">Garden</h1>" in page and "<strong>bold</strong>" in page
              and page.count("<li") == 2, "notes.html is %r" % page[-600:])

        # ---- Plain text ------------------------------------------------------------
        open_file("list.txt")
        shot("text")
        export("Plain Text\u2026", "replace")
        check(session.get("/Home/list.txt") == LIST.encode(), "list.txt is %r" % session.get("/Home/list.txt"))

        # ---- A file of another day, and a copy kept from a Write that stopped -------
        mark = len(guest.seen)
        check(write_menu(guest, sw, sh, wx, wy, "dots", "Open Recent", "notes.write") is not None,
              "Open Recent has no notes.write")
        wait(r"writer: opened /Home/notes\.write, read", mark, "the recent document opened")
        wait(r"writer: tool dots at ", mark, "its tools")
        time.sleep(1.5)
        guest.sendkey("x")
        wait(r"writer: kept /Home/notes\.write", mark, "a copy kept", 60)
        session.run("kill writer")
        time.sleep(1)
        session.run("kill writer")
        time.sleep(1)
        mark = len(guest.seen)
        open_file("notes.write")
        wait(r"writer: kept copy offered, notes\.write from ", mark, "the kept copy offered", 10)
    except (R.Failure, TimeoutError) as why:
        fails.append(str(why))
        shot("stopped")
    finally:
        seen = guest.seen
        guest.close()

    if control:
        print("writetext: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                            else "PASSED: the checks do not bite"))
        return 0 if fails else 1

    if fails:
        print("\n".join("FAIL: " + f for f in fails))
        print("\n".join(l for l in seen.splitlines() if "writer" in l or "window" in l or "panel" in l or "rror" in l)[-3500:])
        return 1

    print("PASS: writetext - Markdown and text opened and saved, a file replaced only when asked, a web page written, "
          "a recent document opened, and a kept copy offered")
    return 0


if __name__ == "__main__":
    sys.exit(main())

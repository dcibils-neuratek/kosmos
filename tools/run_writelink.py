#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Links in Write (`docs/write.md` R2).

One boot, on a document of two lines:

  - Control-K with the caret in a word, an address typed and Return: the word
    is a link, whole, in the saved file, and Control-Z takes it back;
  - what is typed after its end is not in it;
  - an address that is not one is said, and the field stays;
  - a press on it with Control opens its address, and one without does not;
  - Export gives a PDF with the address over the word, and a Word document
    that reads back with the link;
  - Remove Link takes it off.

Control: `--escape` ends the address with Escape instead of Return; it must
fail.

Usage: run_writelink.py IMAGE [control]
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
FILE = "/Home/links.write"
ADDRESS = "https://example.org/a"

MAKE = """
local wd = use("/Kosmos/Libraries/writedoc.lua")
local doc = wd.new()
doc.body = { { style = "Body", runs = { { text = "Kosmos has a page." } } },
             { style = "Body", runs = { { text = "And a second line." } } } }
print("MADE " .. tostring(wd.save("%s", doc)))
"""

READ = """
local rt = use("/Kosmos/Libraries/richtext.lua")
local doc = %s
for _, l in ipairs(rt.links(doc.body)) do print("LINK " .. l.link .. "|" .. rt.text(doc.body, l.a, l.b)) end
print("TEXT " .. rt.plain(doc.body[1]))
"""
WRITE = 'use("/Kosmos/Libraries/writedoc.lua").open("%s")' % FILE
WORD = '(use("/Kosmos/Libraries/docxread.lua").open("/Home/links.docx"))'


def main():
    image = sys.argv[1]
    control = next((a for a in sys.argv[2:] if a.startswith("--")), None)
    fails = []

    def check(ok, what):
        if not ok:
            fails.append(what)

    disk = os.path.join(scratch.directory("writelink"), "disk.img")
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
        session.put(source.encode() + b"\n", "/Temporary/link_ask.lua")
        return session.run("/Temporary/link_ask.lua").decode(errors="replace")

    def press(x, y):
        guest.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)

    def typed(text):
        names = {":": "shift-semicolon", "/": "slash", ".": "dot", " ": "spc"}

        for c in text:
            guest.sendkey(names.get(c, c))
            time.sleep(0.05)

    def part(name):
        """Where the panel said its control `name` is, in its middle."""
        at = re.findall(r"writer: control %s at (\d+),(\d+) (\d+)x(\d+)" % name, guest.seen)

        if not at:
            raise R.Failure("the panel has no control %s" % name)

        x, y, w, h = (int(v) for v in at[-1])
        return x + w // 2, y + h // 2

    def saved():
        """The file after Control-S: its links and its first line."""
        mark = len(guest.seen)
        guest.sendkey("ctrl-s")
        wait(r"writer: saved ", mark, "the document saved")
        return read(WRITE)

    def read(how):
        out = script(READ % how)
        text = re.search(r"TEXT (.*?)\r?\n", out)
        return re.findall(r"LINK ([^|]*)\|(.*?)\r?\n", out), text.group(1) if text else out[-300:]

    def shot(name):
        if os.environ.get("LINK_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["LINK_SHOT"], name), "wb") as f:
                f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        made = script(MAKE % FILE)
        check("MADE true" in made, "the document was not made: %r" % made[-300:])

        session.put(LAUNCH.format(args=FILE).replace('"photo"', '"writer"').encode(), "/Temporary/launch.lua")
        mark = len(guest.seen)
        session.run("/Temporary/launch.lua")
        at = wait(r"wm: window links\.write - Kosmos Write at (\d+),(\d+)", mark, "Write's window")
        wx, wy = int(at.group(1)), int(at.group(2))
        wait(r"writer: tool dots at ", mark, "Write's tools")
        time.sleep(1.5)
        sw, sh, _ = R.parse_ppm(guest.screendump())

        # ---- A word made a link --------------------------------------------------
        guest.sendkey("ctrl-home")
        guest.sendkey("right")
        mark = len(guest.seen)
        guest.sendkey("ctrl-k")
        wait(r'writer: linking "Kosmos"', mark, "the word chosen")
        typed("no way")
        guest.sendkey("ret")
        time.sleep(0.5)
        check("writer: link on" not in guest.seen[mark:], "words were taken as an address")
        shot("refused")

        for _ in range(6):
            guest.sendkey("backspace")
            time.sleep(0.05)

        typed(ADDRESS[len("https://"):])
        time.sleep(0.5)
        shot("typing")
        guest.sendkey("esc" if control == "--escape" else "ret")
        wait(r'writer: link on "Kosmos" to %s' % re.escape(ADDRESS), mark, "the link made", 10)
        typed("x")
        time.sleep(0.5)
        links, text = saved()
        check(links == [(ADDRESS, "Kosmos")] and text == "Kosmosx has a page.",
              "the file has %r and %r" % (links, text))
        guest.sendkey("backspace")
        time.sleep(1)
        shot("linked")

        # ---- Pressed --------------------------------------------------------------
        end = re.findall(r"writer: link on .*, ending at (\d+),(\d+)", guest.seen)[-1]
        x, y = int(end[0]) - 12, int(end[1])
        mark = len(guest.seen)
        press(x, y)
        time.sleep(1)
        check("writer: opening" not in guest.seen[mark:], "a plain press opened the link")
        key(guest, "ctrl", True)
        time.sleep(0.2)
        press(x, y)
        key(guest, "ctrl", False)
        wait(r"writer: opening %s" % re.escape(ADDRESS), mark, "the link opened", 10)
        time.sleep(1)

        # ---- Out -------------------------------------------------------------------
        mark = len(guest.seen)
        guest.sendkey("ctrl-e")
        save_here(guest, mark)
        wait(r"writer: exported /Home/links\.pdf", mark, "the PDF written")
        pdf = re.findall(rb"/Subtype /Link /Rect \[([^\]]*)\].*?/URI /URI \(([^)]*)\)", session.get("/Home/links.pdf"))
        check(len(pdf) == 1 and pdf[0][1] == ADDRESS.encode() and len(pdf[0][0].split()) == 4,
              "the PDF's links are %r" % pdf)

        mark = len(guest.seen)
        check(write_menu(guest, sw, sh, wx, wy, "dots", "Export", "Word Document\u2026") is not None,
              "the dots have no Word Document")
        save_here(guest, mark)
        wait(r"writer: exported .*links\.docx", mark, "the Word document written")
        links, _ = read(WORD)
        check(links == [(ADDRESS, "Kosmos")], "the Word document has %r" % links)

        # ---- Taken off --------------------------------------------------------------
        mark = len(guest.seen)
        press(*part("link_remove"))
        wait(r'writer: link on "Kosmos" to nothing', mark, "the link removed", 10)
        check(saved()[0] == [], "the link is still in the file")
        guest.sendkey("ctrl-z")
        time.sleep(0.5)
        check(saved()[0] == [(ADDRESS, "Kosmos")], "Control-Z did not put the link back")
    except (R.Failure, TimeoutError) as why:
        fails.append(str(why))
        shot("stopped")
    finally:
        seen = guest.seen
        guest.close()

    if control:
        print("writelink: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                            else "PASSED: the checks do not bite"))
        return 0 if fails else 1

    if fails:
        print("\n".join("FAIL: " + f for f in fails))
        print("\n".join(l for l in seen.splitlines() if "writer" in l or "rror" in l)[-3500:])
        return 1

    print("PASS: writelink - a link made, refused, opened, in the PDF and the Word document, removed and put back")
    return 0


if __name__ == "__main__":
    sys.exit(main())

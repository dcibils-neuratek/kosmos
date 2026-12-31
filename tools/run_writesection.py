#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Write's sections and columns (`docs/write.md` R4).

One boot, on a heading, twelve short paragraphs and a last line:

  - the dots' Section Break before the first of the twelve makes a section on
    a new page; the panel puts it in two columns, on the heading's page;
  - one before the last line is in one column on a landscape page;
  - a press in the second column types there, and Backspace at a section's
    start joins it to the one before, which Control-Z undoes;
  - the document saved, the PDF's pages and Word's file all say the same.

Control: `--one` leaves the section in one column; it must fail.

Usage: run_writesection.py IMAGE [control]
"""

import importlib
import os
import re
import shutil
import subprocess
import sys
import time

import run_screenshot as R
import run_servers as S
import scratch
from run_photos import LAUNCH, LUA
from run_writeapp import save_here, write_menu

HERE = os.path.dirname(os.path.abspath(__file__))

MAKE = """
local wd = use("/Kosmos/Libraries/writedoc.lua")
local doc, body = wd.new(), { { style = "Heading 1", runs = { { text = "The survey" } } } }
for i = 1, 12 do body[i + 1] = { style = "Body", runs = { { text = "Reading " .. i } } } end
body[14] = { style = "Body", runs = { { text = "The end." } } }
doc.body = body
print("MADE " .. tostring(wd.save("/Home/survey.write", doc)))
"""

READ = """
local wd = use("/Kosmos/Libraries/writedoc.lua")
local doc = use("/Kosmos/Libraries/%s.lua").open("/Home/survey.%s")
local rt = use("/Kosmos/Libraries/richtext.lua")
for _, s in ipairs(wd.sections(doc)) do
  print(("SECTION %%d %%d %%s %%s|"):format(s.para, s.columns.count, s.new_page and "new" or "same",
                                     s.paper.landscape and "wide" or "tall"))
end
for _, p in ipairs(doc.body) do print("PARA " .. rt.plain(p) .. "|") end
"""


def main():
    image = sys.argv[1]
    control = next((a for a in sys.argv[2:] if a.startswith("--")), None)
    fails = []

    def check(ok, what):
        if not ok:
            fails.append(what)

    disk = os.path.join(scratch.directory("writesection"), "disk.img")
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "64"], check=True,
                   capture_output=True, cwd=os.path.dirname(HERE))
    os.environ["KOSMOS_DISK"] = disk
    importlib.reload(R)
    telnet, web = scratch.port(), scratch.port()
    guest = S.boot(image, telnet, web)

    def wait(pattern, what, seconds=20):
        """The pattern, said since the last mark."""
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            m = re.search(pattern, guest.seen[mark[0]:])

            if m and "\n" in guest.seen[mark[0] + m.end():]:
                return m
            time.sleep(0.05)

        raise R.Failure("the guest never said %s within %ds" % (what, seconds))

    mark = [0]

    def now():
        mark[0] = len(guest.seen)

    def script(source):
        session.put(source.encode() + b"\n", "/Temporary/section_ask.lua")
        return session.run("/Temporary/section_ask.lua").decode(errors="replace")

    def press(x, y):
        guest.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)

    def typed(text):
        for ch in text:
            guest.sendkey({" ": "spc", "!": "shift-1"}.get(ch, ch))
            time.sleep(0.08)

    def saved(kind="write"):
        """The sections, each `(paragraph, columns, begins, lies)`, and the paragraphs."""
        now()
        if kind == "write":
            guest.sendkey("ctrl-s")
            wait(r"writer: saved ", "the document saved")
        out = script(READ % ("writedoc" if kind == "write" else "docxread", kind))
        return (re.findall(r"SECTION (\d+) (\d+) (\w+) (\w+)\|", out), re.findall(r"PARA (.*?)\|", out))

    def shot(name):
        if os.environ.get("SECTION_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["SECTION_SHOT"], name), "wb") as f:
                f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        check("MADE true" in script(MAKE), "the document was not made")

        session.put(LAUNCH.format(args="/Home/survey.write").replace('"photo"', '"writer"').encode(),
                    "/Temporary/launch.lua")
        now()
        session.run("/Temporary/launch.lua")
        at = wait(r"wm: window survey\.write - Kosmos Write at (\d+),(\d+)", "Write's window", 40)
        wx, wy = int(at.group(1)), int(at.group(2))
        wait(r"writer: tool dots at ", "Write's tools")
        time.sleep(1.5)
        sw, sh, _ = R.parse_ppm(guest.screendump())

        def section(want, seconds=20):
            return wait(r"writer: section %s\b" % want, "section " + want, seconds)

        def control_at(name, part=0.5):
            """Pressed: the control `name`, `part` of the way across it."""
            at_ = re.findall(r"writer: control %s at (\d+),(\d+) (\d+)x(\d+)" % name, guest.seen)
            if not at_:
                raise R.Failure("the panel has no control " + name)
            x, y, w, h = (int(v) for v in at_[-1])
            now()
            press(x + int(w * part), y + h // 2)

        def breaks():
            now()
            check(write_menu(guest, sw, sh, wx, wy, "dots", "Section Break") is not None,
                  "the dots have no Section Break")

        # ---- Two columns under the heading ------------------------------------------
        x, y, w, h = (int(v) for v in re.findall(r"writer: control tabs at (\d+),(\d+) (\d+)x(\d+)", guest.seen)[-1])
        press(x + w * 3 // 4, y + h // 2)
        time.sleep(0.7)
        shot("one")
        guest.sendkey("ctrl-home")
        guest.sendkey("down")
        guest.sendkey("home")
        time.sleep(0.5)
        breaks()
        section("2 of 2, 1 column, 2 pages")
        time.sleep(1)

        if control != "--one":
            control_at("columns", 0.5)
            section("2 of 2, 2 columns, 2 pages")

        time.sleep(0.5)
        control_at("section_begins", 0.75)
        section(r"2 of 2, \d columns?, 1 page")
        time.sleep(1)
        shot("columns")

        # ---- A press in the second column ----------------------------------------------
        guest.sendkey("ctrl-home")
        time.sleep(0.7)
        x, y, w, h = (int(v) for v in re.search(r"page 1 at (\d+),(\d+) (\d+)x(\d+)", guest.seen).groups())
        press(x + w * 7 // 10, y + h * 12 // 100)
        time.sleep(0.7)
        guest.sendkey("end")
        typed("!")
        _, paras = saved()
        marked = [i for i, p in enumerate(paras) if p.endswith("!")]
        check(len(marked) == 1 and 7 <= marked[0] <= 12, "a press in the second column typed in %r" % paras)
        shot("pressed")
        guest.sendkey("ctrl-z")

        # ---- A landscape page after them ----------------------------------------------
        guest.sendkey("ctrl-end")
        guest.sendkey("home")
        time.sleep(0.5)
        breaks()
        section(r"3 of 3, \d columns?, 2 pages")
        time.sleep(1)
        control_at("columns", 0.1)
        section("3 of 3, 1 column, 2 pages")
        time.sleep(0.5)
        control_at("turn", 0.75)
        section("3 of 3, 1 column, 2 pages")
        time.sleep(1)
        shot("landscape")

        WANT = [("1", "1", "new", "tall"), ("2", "2", "same", "tall"), ("14", "1", "new", "wide")]
        sections, _ = saved()
        check(sections == WANT, "the sections are saved as %r" % sections)

        # ---- Backspace at a section's start ----------------------------------------------
        guest.sendkey("ctrl-end")
        guest.sendkey("home")
        guest.sendkey("backspace")
        time.sleep(0.7)
        sections, paras = saved()
        check(len(sections) == 2 and paras[-1:] == ["The end."], "Backspace left %r, %r" % (sections, paras[-1:]))
        guest.sendkey("ctrl-z")
        time.sleep(0.7)
        sections, _ = saved()
        check(sections == WANT, "Control-Z left %r" % sections)

        # ---- The PDF and Word's file -------------------------------------------------------
        now()
        guest.sendkey("ctrl-e")
        save_here(guest, mark[0])
        wait(r"writer: exported /Home/survey\.pdf", "the PDF written")
        pdf = session.get("/Home/survey.pdf")
        boxes = [(round(float(a)), round(float(b))) for a, b in re.findall(rb"/MediaBox \[0 0 ([\d.]+) ([\d.]+)\]", pdf)]
        check(boxes == [(595, 842), (842, 595)], "the PDF's pages are %r" % boxes)

        if shutil.which("pdftotext"):
            path = os.path.join(scratch.directory("writesection"), "survey.pdf")
            with open(path, "wb") as f:
                f.write(pdf)
            words = subprocess.run(["pdftotext", "-layout", path, "-"], capture_output=True, text=True).stdout
            check(re.search(r"Reading 1 +Reading 7\n", words), "the PDF's words are %r" % words)

        now()
        write_menu(guest, sw, sh, wx, wy, "dots", "Export", "Word Document\u2026")
        save_here(guest, mark[0])
        wait(r"writer: exported .*survey\.docx", "the Word document written")
        sections, paras = saved("docx")
        check(sections == WANT and paras[-1:] == ["The end."] and len(paras) == 14,
              "Word's file reads back as %r, %r" % (sections, paras))
    except (R.Failure, TimeoutError) as why:
        fails.append(str(why))
        shot("stopped")
    finally:
        seen = guest.seen
        guest.close()

    if control:
        print("writesection: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                            else "PASSED: the checks do not bite"))
        return 0 if fails else 1

    if fails:
        print("\n".join("FAIL: " + f for f in fails))
        print("\n".join(l for l in seen.splitlines() if "writer" in l or "rror" in l)[-3000:])
        return 1

    print("PASS: writesection - two columns under a heading, a landscape page, a press in a column, undone, and in the PDF and Word's file")
    return 0


if __name__ == "__main__":
    sys.exit(main())

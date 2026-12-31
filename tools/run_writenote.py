#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Write's footnotes (`docs/write.md` R4).

One boot, on a document of three paragraphs:

  - the dots' Footnote puts one at the caret and the keyboard in its field,
    Return goes back to the text, and what is typed there is text;
  - one put in before it is the first, and the other the second;
  - a press on the second's words at the foot of the page goes to them, a
    character typed is theirs, and Control-Z takes it back;
  - the PDF has both under the text, where this Mac can read one;
  - Delete footnote takes it out, and Word's file has the one left.

Control: `--beside` presses above the words; it must fail.

Usage: run_writenote.py IMAGE [control]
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
local doc, body = wd.new(), {}
for i, text in ipairs{ "The ridge is steeper than the maps said.", "We measured it twice.", "The camp is above it." } do
  body[i] = { style = "Body", runs = { { text = text } } }
end
doc.body, doc.paper = body, { name = "A5", landscape = true }
print("MADE " .. tostring(wd.save("/Home/notes.write", doc)))
"""

READ = """
local doc = use("/Kosmos/Libraries/%s.lua").open("/Home/notes.%s")
local rt = use("/Kosmos/Libraries/richtext.lua")
for n, note in ipairs(rt.notes(doc.body)) do print("NOTE " .. n .. " in " .. note.a.para .. "|" .. note.text .. "|") end
for _, p in ipairs(doc.body) do print("PARA " .. rt.plain(p):gsub(rt.NOTE, "^") .. "|") end
"""


def main():
    image = sys.argv[1]
    control = next((a for a in sys.argv[2:] if a.startswith("--")), None)
    fails = []

    def check(ok, what):
        if not ok:
            fails.append(what)

    disk = os.path.join(scratch.directory("writenote"), "disk.img")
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
        session.put(source.encode() + b"\n", "/Temporary/note_ask.lua")
        return session.run("/Temporary/note_ask.lua").decode(errors="replace")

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
        """The notes, each `(paragraph, words)`, and the paragraphs."""
        now()
        if kind == "write":
            guest.sendkey("ctrl-s")
            wait(r"writer: saved ", "the document saved")
        out = script(READ % ("writedoc" if kind == "write" else "docxread", kind))
        return (re.findall(r"NOTE \d+ in (\d+)\|(.*?)\|", out), re.findall(r"PARA (.*?)\|", out))

    def shot(name):
        if os.environ.get("NOTE_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["NOTE_SHOT"], name), "wb") as f:
                f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

    def footnote(want):
        now()
        check(write_menu(guest, sw, sh, wx, wy, "dots", "Footnote") is not None, "the dots have no Footnote")
        wait(r"writer: footnote %s\b" % want, "footnote " + want)

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        check("MADE true" in script(MAKE), "the document was not made")

        session.put(LAUNCH.format(args="/Home/notes.write").replace('"photo"', '"writer"').encode(),
                    "/Temporary/launch.lua")
        now()
        session.run("/Temporary/launch.lua")
        at = wait(r"wm: window notes\.write - Kosmos Write at (\d+),(\d+)", "Write's window", 40)
        wx, wy = int(at.group(1)), int(at.group(2))
        wait(r"writer: tool dots at ", "Write's tools")
        time.sleep(1.5)
        sw, sh, _ = R.parse_ppm(guest.screendump())

        # ---- One put in, its words typed, and the text again --------------------
        guest.sendkey("ctrl-home")
        guest.sendkey("down")
        guest.sendkey("end")
        time.sleep(0.5)
        footnote("1 of 1")
        now()
        typed("with a rope")
        guest.sendkey("ret")
        wait(r'writer: footnote 1 says "with a rope"', "the note's words")
        typed(" ok")
        notes, paras = saved()
        check(notes == [("2", "with a rope")] and paras[1:2] == ["We measured it twice.^ ok"],
              "the first footnote is saved as %r, %r" % (notes, paras))

        # ---- One before it --------------------------------------------------------
        guest.sendkey("ctrl-home")
        guest.sendkey("end")
        time.sleep(0.5)
        footnote("1 of 2")
        now()
        typed("the old ones")
        shot("typing")
        guest.sendkey("ret")
        foot = wait(r'writer: footnote 1 says "the old ones", on page 1 at (\d+),(\d+)', "the note before it")
        notes, _ = saved()
        check(notes == [("1", "the old ones"), ("2", "with a rope")], "two footnotes are saved as %r" % notes)

        # ---- The second pressed at the foot of the page ----------------------------
        # A line of notes is about 15 points tall, so the second is under the first.
        page = int(foot.group(2))
        now()
        press(int(foot.group(1)), page + (16 if control != "--beside" else -200))
        time.sleep(0.7)
        typed("!")
        guest.sendkey("ret")
        wait(r'writer: footnote 2 says "with a rope!"', "the second's words changed", 10)
        guest.sendkey("ctrl-z")
        time.sleep(0.7)
        notes, _ = saved()
        check(notes[1:] == [("2", "with a rope")], "Control-Z left the second as %r" % notes[1:])

        now()
        guest.sendkey("ctrl-e")
        save_here(guest, mark[0])
        wait(r"writer: exported /Home/notes\.pdf", "the PDF written")

        if shutil.which("pdftotext"):
            pdf = os.path.join(scratch.directory("writenote"), "notes.pdf")
            with open(pdf, "wb") as f:
                f.write(session.get("/Home/notes.pdf"))
            words = subprocess.run(["pdftotext", "-layout", pdf, "-"], capture_output=True, text=True).stdout
            check(words.find("The camp") < words.find("the old ones") < words.find("with a rope"),
                  "the PDF's words are %r" % words)

        # ---- One deleted, and Word's file --------------------------------------------
        press(int(foot.group(1)), page + 16)
        time.sleep(0.7)
        button = re.findall(r"writer: control note_delete at (\d+),(\d+) (\d+)x(\d+)", guest.seen)
        check(button, "the panel has no Delete for the footnote")
        x, y, w, h = (int(v) for v in button[-1])
        press(x + w // 2, y + h // 2)
        time.sleep(0.7)
        now()
        write_menu(guest, sw, sh, wx, wy, "dots", "Export", "Word Document\u2026")
        save_here(guest, mark[0])
        wait(r"writer: exported .*notes\.docx", "the Word document written")
        notes, paras = saved("docx")
        check(notes == [("1", "the old ones")] and paras[1:2] == ["We measured it twice. ok"],
              "Word's file reads back as %r, %r" % (notes, paras))
        shot("deleted")
    except (R.Failure, TimeoutError) as why:
        fails.append(str(why))
        shot("stopped")
    finally:
        seen = guest.seen
        guest.close()

    if control:
        print("writenote: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                            else "PASSED: the checks do not bite"))
        return 0 if fails else 1

    if fails:
        print("\n".join("FAIL: " + f for f in fails))
        print("\n".join(l for l in seen.splitlines() if "writer" in l or "rror" in l)[-3000:])
        return 1

    print("PASS: writenote - footnotes put in, numbered, pressed, undone, deleted, and in Word's file")
    return 0


if __name__ == "__main__":
    sys.exit(main())

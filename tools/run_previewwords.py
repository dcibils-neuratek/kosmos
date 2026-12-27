#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Words found and copied in Preview (`docs/preview.md`, V5).

A PDF of three pages, a Markdown page, code and a Word document, in one
folder. In each, Control F finds a word, the count is right, and Control C
puts the word on the clipboard. In the PDF and the Word document the word is
chosen first by a double click where the screen shows it marked, so a mark
in the wrong place fails. A drag in the PDF copies the rest of its line.
Then File Types lists what Preview opens.

Usage: run_previewwords.py IMAGE
"""

import os
import re
import subprocess
import sys
import time
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_quicklook as Q                                   # noqa: E402
import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402

FOLDER = "/Home/Words"
NOTES = b"# Harbour\n\nThe lamp is lit at dusk.\n\n- oil the lamp\n- wind the clock\n"
CODE = b"local tide = 2\n\nreturn tide * 2\n"
# The current match, over a PDF's paper and over a Word document's.
ON_PDF, ON_WORD = (0xFB, 0xB4, 0x5E), (0xFF, 0xBA, 0x66)

PASTE = 'print("CLIP[" .. tostring(use("/Kosmos/Libraries/wmproto.lua").paste()) .. "]")\n'
PRESS = '''local a = use("/Kosmos/Libraries/automate.lua").app("Preview")
print("PRESS " .. tostring(a) .. " " .. tostring(a and a:press("menu/more/File Types\\u{2026}")))
'''


def main():
    image = sys.argv[1]
    work = scratch.directory("previewwords")
    telnet = scratch.port()
    guest = S.boot(image, telnet, scratch.port(),
                   extra=["-fw_cfg", "name=opt/kosmos/cliptest,string=1"])
    fails, passed = [], 0

    def check(ok, what):
        nonlocal passed
        if ok:
            passed += 1
        else:
            fails.append(what)
            print("  FAIL  " + what, flush=True)

    def line(pattern, mark, seconds=20):
        """The first whole line said since `mark` that matches."""
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.05)
        return None

    def shot(name):
        if os.environ.get("KEEP_SHOTS"):
            with open(os.path.join(os.environ["KEEP_SHOTS"], name + ".ppm"), "wb") as f:
                f.write(guest.screendump())

    def key(*names):
        mark = len(guest.seen)
        for name in names:
            guest.sendkey(name)
        return mark

    def pointer(x, y):
        guest.mouse_to(*R._to_tablet(x, y, *size))
        time.sleep(0.12)

    def press(down):
        guest.mouse_button(down)
        time.sleep(0.04)

    def marked(colour):
        """The box of the pixels of a colour, once there are some."""
        nonlocal size
        end = time.time() + 8
        while True:
            w, h, px = R.parse_ppm(guest.screendump())
            size = (w, h)
            at = [i // 3 for i in range(0, w * h * 3, 3)
                  if all(abs(px[i + c] - colour[c]) < 5 for c in range(3))]
            rows = Counter(p // w for p in at)          # a word is wide, a stray pixel is not
            at = [p for p in at if rows[p // w] >= 20]
            if len(at) > 60 or time.time() > end:
                break
            time.sleep(0.2)
        if not at:
            return None
        xs, ys = [p % w for p in at], [p // w for p in at]
        return min(xs), min(ys), max(xs), max(ys)

    def clipboard():
        session.put(PASTE.encode(), "/Temporary/paste.lua")
        out = session.run("/Temporary/paste.lua").decode(errors="replace")
        m = re.search(r"CLIP\[(.*?)\]", out, re.S)
        return m and m.group(1).replace("\r", "")

    def find(word, want):
        """Finds `word`, and holds the last count said to `want`."""
        key("ctrl-f")
        time.sleep(0.4)
        mark = len(guest.seen)
        for ch in word:
            guest.sendkey("spc" if ch == " " else ch)
        m = line(r'preview: found "%s" %s\r?\n' % (re.escape(word), want), mark, 15)
        check(m, "%r was not found as %s: %r" % (word, want,
              re.findall(r"preview: found [^\n]*", guest.seen[mark:])[-1:]))

    def twice(box):
        """A double click in the middle of a box."""
        pointer((box[0] + box[2]) // 2, (box[1] + box[3]) // 2)
        for _ in range(2):
            press(True)
            press(False)
        time.sleep(0.3)

    size = None

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.run("mkdir " + FOLDER)
        fixtures = os.path.join(work, "docx")
        subprocess.run([sys.executable, "-I", os.path.join(HERE, "fixtures/docx/make.py"), fixtures],
                       check=True, capture_output=True)
        with open(os.path.join(fixtures, "word.docx"), "rb") as f:
            letter = f.read()
        for name, body in (("a-pages.pdf", Q.pdf_pages(work, "--tounicode")), ("b-notes.md", NOTES),
                           ("c-tide.lua", CODE), ("d-letter.docx", letter), ("e-scan.pdf", Q.pdf_pages(work))):
            session.put(body, FOLDER + "/" + name)

        # A PDF: 46 lines a page, each with the word once.
        mark = len(guest.seen)
        session.put(('fs.send("/Running/wm", { type = "launch", program = "preview", args = "%s" })\n'
                     % (FOLDER + "/a-pages.pdf")).encode(), "/Temporary/launch.lua")
        session.run("/Temporary/launch.lua")
        check(line(r"preview: showing a-pages.pdf - pdf", mark, 30), "the PDF was not shown")
        find("document", "1 of 138")
        mark = key("ret")
        check(line(r'preview: found "document" 2 of 138', mark), "Return did not go to the next match")
        box = marked(ON_PDF)
        shot("find-pdf")
        check(box and 30 < box[2] - box[0] < 200 and box[3] - box[1] < 60,
              "the current match is not marked as one word: %r" % (box,))
        if box:
            twice(box)
            key("ctrl-c")
            time.sleep(0.5)
            got = clipboard()
            check(got == "document", "a double click on the match copied %r" % got)

            # From the word's start to past the end of its line.
            y = (box[1] + box[3]) // 2
            time.sleep(0.6)
            pointer(box[0] + 1, y)
            press(True)
            for x in range(box[0] + 40, box[0] + 640, 60):
                pointer(x, y)
            press(False)
            shot("select-pdf")
            key("ctrl-c")
            time.sleep(0.5)
            got = clipboard()
            check(got == "document as its pages, one under another.", "the drag copied %r" % got)

        find("pages", r"\d+ of 138")
        key("esc")
        time.sleep(0.4)
        mark = key("right")
        check(line(r"preview: showing b-notes.md - markdown", mark), "the arrow after Escape did nothing")
        find("lamp", "1 of 2")
        shot("find-markdown")
        key("esc")
        time.sleep(0.4)
        key("ctrl-c")
        time.sleep(0.5)
        got = clipboard()
        check(got == "lamp", "the word found in the Markdown copied as %r" % got)

        mark = key("right")
        check(line(r"preview: showing c-tide.lua - code", mark), "the code was not shown")
        find("tide", "1 of 2")
        mark = key("ret")
        check(line(r'preview: found "tide" 2 of 2', mark), "Return did not find it again in the code")
        shot("find-code")
        key("esc")
        time.sleep(0.4)

        # The Word document: a word made of its own run, and one page on.
        mark = key("right")
        check(line(r"preview: showing d-letter.docx - word", mark, 40), "the letter was not shown")
        find("steeper", "1 of 1")
        box = marked(ON_WORD)
        shot("find-word")
        check(box and 20 < box[2] - box[0] < 200, "the word is not marked in the letter: %r" % (box,))
        if box:
            twice(box)
            key("ctrl-c")
            time.sleep(0.5)
            got = clipboard()
            check(got == "steeper", "a double click in the letter copied %r" % got)
        find("after the break", "1 of 1")
        time.sleep(0.5)
        box = marked(ON_WORD)
        shot("find-second")
        check(box and 60 < box[2] - box[0] < 400, "the match on the second page is not in view: %r" % (box,))
        key("esc")
        time.sleep(0.3)

        # Pages with no text in them, as a scan's.
        mark = key("right")
        check(line(r"preview: showing e-scan.pdf - pdf", mark, 30), "the last PDF was not shown")
        find("document", "0 of 0, no text")
        shot("find-scan")
        key("esc")
        time.sleep(0.3)

        # File Types, from the three dots.
        mark = len(guest.seen)
        session.put(PRESS.encode(), "/Temporary/press.lua")
        said = session.run("/Temporary/press.lua").decode(errors="replace")
        m = line(r"preview: opens (\d+) formats", mark)
        check(m and int(m.group(1)) >= 13, "File Types did not list the formats: %r" % said[-200:])
        time.sleep(0.6)
        shot("file-types")
        mark = key("esc")
        time.sleep(0.4)
        check("wm: closed Preview" not in guest.seen[mark:], "Escape on File Types closed the window")

        # Control O: the Open window.
        mark = key("ctrl-o")
        check(line(r"wm: window Open", mark), "Control O did not bring the Open window")
    except Exception as e:                                  # noqa: BLE001 - said below
        fails.append("the machine stopped: %s: %s" % (type(e).__name__, str(e)[:300]))
    finally:
        seen = guest.seen
        guest.close()

    if fails:
        print("FAIL: %d of %d checks on Preview's words:" % (len(fails), len(fails) + passed))
        for f in fails:
            print("  " + f)
        for l in seen.splitlines():
            if re.match(r"preview:|.*(attempt to|error)", l):
                print("    " + l[:200])
        return 1

    print("PASS: %d checks on finding and copying in Preview (a PDF, Markdown, code and a Word "
          "document, by the find bar, a double click and a drag; and File Types)" % passed)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Headers and footers in Write (`docs/write.md` R2).

One boot, on a document of three pages:

  - the footer opened from the Document panel, its left typed and "Page 1 of
    9" put in its middle; First page apart, with words of the first page's;
  - the saved file has them, and the PDF's pages say them: the first its own,
    the third "Page 3 of 3" and the document's name in the header;
  - Control-Z takes back what was typed;
  - the Word document reads back with the same words and fields.

Control: `--together` leaves First page apart off; it must fail.

Usage: run_writehead.py IMAGE [control]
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
from run_write import pdf_objects, stream_of
from run_writeapp import save_here, write_menu

HERE = os.path.dirname(os.path.abspath(__file__))
FILE = "/Home/heads.write"

MAKE = """
local wd = use("/Kosmos/Libraries/writedoc.lua")
local doc = wd.new()
doc.header.right = "{title}"
doc.body = {}
for i = 1, 3 do
  doc.body[i] = { style = "Body", page_break_before = i > 1, runs = { { text = "This is page " .. i .. "." } } }
end
print("MADE " .. tostring(wd.save("%s", doc)))
"""

READ = """
local doc = %s
for _, t in ipairs{ { "header", doc.header }, { "footer", doc.footer }, { "first", doc.first.footer } } do
  print("WORDS " .. t[1] .. "|" .. t[2].left .. "|" .. t[2].middle .. "|" .. t[2].right .. "|" .. tostring(doc.first.on) .. "|")
end
"""
WRITE = 'use("/Kosmos/Libraries/writedoc.lua").open("%s")' % FILE
WORD = 'use("/Kosmos/Libraries/docxread.lua").open("/Home/heads.docx")'


def pdf_pages(path):
    """What each page of the PDF says, its pieces a space apart, read
    through the faces' own ToUnicode tables."""
    with open(path, "rb") as f:
        objects = pdf_objects(f.read())

    pages = []

    for _, page in sorted(objects.items()):
        if b"/Type /Page " not in page:
            continue

        faces = {}

        for name, number in re.findall(rb"/F(\d+) (\d+) 0 R", page):
            table = re.search(rb"/ToUnicode (\d+) 0 R", objects[int(number)])
            cmap = stream_of(objects[int(table.group(1))]).decode("latin-1")
            chars = "".join(re.findall(r"beginbfchar\n(.*?)endbfchar", cmap, re.S))
            faces[name.decode()] = {g: bytes.fromhex(u).decode("utf-16-be")
                                    for g, u in re.findall(r"<([0-9A-F]{4})> <([0-9A-F]+)>", chars)}

        contents = re.search(rb"/Contents (\d+) 0 R", page)
        ops = stream_of(objects[int(contents.group(1))]).decode("latin-1")
        said = []

        for face, shown in re.findall(r"BT /F(\d+) .*? Td (<[0-9A-F]*> Tj|\[[^\]]*\] TJ) ET", ops):
            glyphs = "".join(re.findall(r"<([0-9A-F]*)>", shown))
            said.append("".join(faces[face].get(glyphs[i:i + 4], "?") for i in range(0, len(glyphs), 4)))

        pages.append(" ".join(said))

    return pages


def main():
    image = sys.argv[1]
    control = next((a for a in sys.argv[2:] if a.startswith("--")), None)
    fails = []

    def check(ok, what):
        if not ok:
            fails.append(what)

    disk = os.path.join(scratch.directory("writehead"), "disk.img")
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
        session.put(source.encode() + b"\n", "/Temporary/head_ask.lua")
        return session.run("/Temporary/head_ask.lua").decode(errors="replace")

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

    def whole(name):
        """Where the panel said its control `name` is."""
        at = re.findall(r"writer: control %s at (\d+),(\d+) (\d+)x(\d+)" % name, guest.seen)

        if not at:
            raise R.Failure("the panel has no control %s" % name)

        return tuple(int(v) for v in at[-1])

    def part(name):
        x, y, w, h = whole(name)
        return x + w // 2, y + h // 2

    def tab(name):
        x, y, w, h = whole("tabs")
        return x + w * (1 if name == "Text" else 3) // 4, y + h // 2

    def saved():
        """The file after Control-S: `{ header, footer, first }`, each its
        three places and whether the first page is apart."""
        mark = len(guest.seen)
        guest.sendkey("ctrl-s")
        wait(r"writer: saved ", mark, "the document saved")
        return read(WRITE)

    def read(how):
        out = script(READ % how)
        found = {m[0]: tuple(m[1:]) for m in re.findall(r"WORDS (\w+)\|([^|]*)\|([^|]*)\|([^|]*)\|(\w+)\|", out)}
        return found or out[-300:]

    def shot(name):
        if os.environ.get("HEAD_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["HEAD_SHOT"], name), "wb") as f:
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
        at = wait(r"wm: window heads\.write - Kosmos Write at (\d+),(\d+)", mark, "Write's window")
        wx, wy = int(at.group(1)), int(at.group(2))
        wait(r"writer: tool dots at ", mark, "Write's tools")
        time.sleep(1.5)
        sw, sh, _ = R.parse_ppm(guest.screendump())

        # ---- The footer typed -------------------------------------------------------
        press(*tab("Document"))
        time.sleep(1)

        if control != "--together":
            press(*part("first_page"))
            time.sleep(0.5)

        shot("document")
        mark = len(guest.seen)
        press(*part("footer_text"))
        wait(r"writer: the footer opened", mark, "the footer opened", 10)
        time.sleep(0.5)

        for _ in range(3):
            guest.sendkey("ctrl-a")
            guest.sendkey("backspace")

        mark = len(guest.seen)
        press(*part("margin_insert"))
        m = wait(r"writer: menu insert at (\d+),(\d+) (\d+)x(\d+)", mark, "Insert's list", 10)
        press(int(m.group(1)) + 60, int(m.group(2)) + 4 + 30 + 15)
        time.sleep(0.5)
        press(*part("margin_words_left"))
        typed("draft")
        time.sleep(0.5)
        shot("footer")

        if control != "--together":
            pages = whole("which_pages")
            press(pages[0] + pages[2] * 3 // 4, pages[1] + pages[3] // 2)
            time.sleep(0.5)
            typed("start")
            time.sleep(0.5)
            shot("first")

        press(*part("margin_done"))
        time.sleep(1)
        want = {"header": ("", "", "{title}", "true"), "footer": ("draft", "Page {page} of {pages}", "", "true"),
                "first": ("", "start", "", "true")}
        got = saved()
        check(got == want, "the file has %r" % got)
        guest.sendkey("ctrl-end")
        time.sleep(1)
        shot("third")

        # ---- Out ---------------------------------------------------------------------
        mark = len(guest.seen)
        guest.sendkey("ctrl-e")
        save_here(guest, mark)
        wait(r"writer: exported /Home/heads\.pdf", mark, "the PDF written")
        path = os.path.join(scratch.directory("writeheadpdf"), "heads.pdf")

        with open(path, "wb") as f:
            f.write(session.get("/Home/heads.pdf"))

        said = pdf_pages(path)
        check(len(said) == 3 and "start" in said[0] and "draft" not in said[0] and "heads" not in said[0]
              and "Page 3 of 3" in said[2] and "draft" in said[2] and "heads" in said[2], "the PDF's pages say %r" % said)
        mark = len(guest.seen)
        check(write_menu(guest, sw, sh, wx, wy, "dots", "Export", "Word Document\u2026") is not None,
              "the dots have no Word Document")
        save_here(guest, mark)
        wait(r"writer: exported .*heads\.docx", mark, "the Word document written")
        got = read(WORD)
        check(got == want, "the Word document has %r" % got)

        # ---- Undone --------------------------------------------------------------------
        guest.sendkey("ctrl-z")
        time.sleep(0.5)
        got = saved()
        check(isinstance(got, dict) and got["first"][1] == "" and got["footer"] == want["footer"],
              "Control-Z left %r" % got)
    except (R.Failure, TimeoutError) as why:
        fails.append(str(why))
        shot("stopped")
    finally:
        seen = guest.seen
        guest.close()

    if control:
        print("writehead: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                            else "PASSED: the checks do not bite"))
        return 0 if fails else 1

    if fails:
        print("\n".join("FAIL: " + f for f in fails))
        print("\n".join(l for l in seen.splitlines() if "writer" in l or "rror" in l)[-3500:])
        return 1

    print("PASS: writehead - a footer typed, a field put in, the first page's own, in the PDF and in Word's file, undone")
    return 0


if __name__ == "__main__":
    sys.exit(main())

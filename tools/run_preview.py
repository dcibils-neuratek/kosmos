#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Preview's window (`docs/preview.md`, V2): any file, shown.

One boot, with the media image on its disk. `/Home/Looks` holds files made
here: a red picture 64 by 48, a note, a PDF of three pages, a tone and a
film. Then:

  - the picture opened: at its own size, "1 of 9";
  - Ctrl +: half as large again, and Ctrl 0: fitted;
  - Right, held down: the files passed named, the one it stops at shown;
  - the PDF: its paper, Page Down to its second page, Ctrl + making it wider;
  - the song heard, and Space pausing it;
  - the film playing, dark and then light;
  - the window made as large as the screen, the film with it;
  - a Markdown handbook, larger by Ctrl +, and code; a click on the
    handbook's link opening the PDF it names;
  - the letter, a page of it; the archive, its rows, and Return to unpack it;
  - Return: the picture opened in Photo;
  - in Tracker, the panel's button on the PDF's second page: the window
    opened on the second page.

Usage: run_preview.py IMAGE APPS      (KEEP_SHOTS=dir keeps the pictures)
"""

import importlib
import io
import os
import re
import subprocess
import sys
import time
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import installed                                            # noqa: E402
import run_quicklook as Q                                   # noqa: E402
import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402
from run_media import mjpeg_mp4                             # noqa: E402

LUA = os.path.join(os.path.dirname(HERE), "build/host/lua")
LOOKS = "/Home/Looks"
LINK = (0x35, 0x84, 0xE4)       # the look's accent
HANDBOOK = b"""# The harbour handbook

See the [pages](c-pages.pdf) first.

Everything a **new keeper** needs in the first week,
written so that `tides.lua` can be read beside it.

- the lamp
- the *rota*

| Tide | Hour |
|---|---|
| High | 6 |
"""
TIDES = b"""-- The height of the tide at an hour.
local function height(hour)
  return 2.1 * math.sin(hour / 12.4)
end

return height
"""
DRAWING = (b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32" width="32" height="32">'
           b'<path d="M0 0L32 32H0z" fill="#%02x%02x%02x"/></svg>' % Q.RED)
SIZED = b"""local pictures = use("/Kosmos/Libraries/pictures.lua")
local w, h = pictures.from(pictures.drawn("/Home/Drawing.svg", 90, 60)):size()
print("sized", w .. " " .. h .. " " .. table.concat({ pictures.from(pictures.drawn("/Home/Drawing.svg", 40, 40)):size() }, " "))
"""
COPIED = b"""use("/Kosmos/Libraries/wmproto.lua").copy_kinds{ files = "/Home/Drawing.svg" }"""
FILES = ["a-red.png", "b-notes.txt", "c-pages.pdf", "d-tone.wav", "e-film.mp4", "f-handbook.md", "g-tides.lua",
         "h-letter.docx", "i-shore.zip"]


# What the archive's rows say, asked of the viewer itself.
ROWS = """
local out = {}
local archive = use("/Kosmos/Libraries/viewers/archive.lua")
local entries = use("/Kosmos/Libraries/zip.lua").entries("/Home/Looks/i-shore.zip")
for _, r in ipairs(archive.rows(archive.tree(entries))) do
  out[#out + 1] = r.depth .. ":" .. r.name .. (r.dir and "/" or ":" .. r.size .. ":" .. tostring(r.changed))
end
print("rows " .. table.concat(out, "|") .. " end")
"""


def shore():
    """An archive with a file at the top and two folders, one with no entry of its own."""
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for name, body in (("read-me.md", b"# Shore\n"), ("Coast/pier.txt", b"p" * 5000),
                           ("Coast/Lighthouse/stairs.txt", b"s" * 900)):
            z.writestr(zipfile.ZipInfo(name, (2026, 10, 2, 9, 30, 0)), body)
    return out.getvalue()


def main():
    image, apps = sys.argv[1], sys.argv[2]
    work = scratch.directory("preview")
    disk, heard = os.path.join(work, "disk.img"), os.path.join(work, "heard.wav")
    pairs = [p for p in installed.player_pairs("x86_64", apps) if "/Media/" in p]

    if not any(p.endswith("/media.elf") for p in pairs):
        print("FAIL: no media.elf in %s - `make apps` builds it" % apps)
        return 1

    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "256"] + pairs, check=True,
                   capture_output=True, cwd=os.path.dirname(HERE))
    os.environ["KOSMOS_DISK"] = disk
    importlib.reload(R)
    R.extra_args(image, ["-audiodev", "wav,id=snd0,path=%s" % heard,
                         "-device", "ich9-intel-hda", "-device", "hda-output,audiodev=snd0"])
    telnet = scratch.port()
    guest = S.boot(image, telnet, scratch.port(), extra=["-fw_cfg", "name=opt/kosmos/cliptest,string=1"])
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

    def screen():
        return R.parse_ppm(guest.screendump())

    def shot(name):
        if os.environ.get("KEEP_SHOTS"):
            with open(os.path.join(os.environ["KEEP_SHOTS"], name + ".ppm"), "wb") as f:
                f.write(guest.screendump())

    def until(measure, good, seconds=10):
        """`measure` of the screen, taken until it is `good` or time is up."""
        end = time.time() + seconds
        while True:
            w, h, px = screen()
            n = measure(px, w, h)
            if good(n) or time.time() > end:
                return n
            time.sleep(0.2)

    def key(*names):
        mark = len(guest.seen)
        for name in names:
            guest.sendkey(name)
        return mark

    def click(x, y):
        w, h, _ = screen()
        guest.mouse_to(*R._to_tablet(x, y, w, h))
        time.sleep(0.15)
        guest.mouse_button(True)
        time.sleep(0.05)
        guest.mouse_button(False)
        time.sleep(0.3)
        guest.mouse_to(*R._to_tablet(5, h - 5, w, h))

    def launch(program, args):
        mark = len(guest.seen)
        session.put(('fs.send("/Running/wm", { type = "launch", program = "%s", args = "%s" })\n'
                     % (program, args)).encode(), "/Temporary/launch.lua")
        session.run("/Temporary/launch.lua")
        return mark

    paper = lambda px, w, h: Q.count(px, w, h, Q.PAPER, 4)          # noqa: E731

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.run("mkdir " + LOOKS)
        mjpeg_mp4(os.path.join(work, "film.mp4"), [40] * 10 + [210] * 10 + [40] * 40, 64, 48, 10)
        with open(os.path.join(work, "film.mp4"), "rb") as f:
            film = f.read()
        fixtures = os.path.join(work, "docx")
        subprocess.run([sys.executable, "-I", os.path.join(HERE, "fixtures/docx/make.py"), fixtures],
                       check=True, capture_output=True)
        with open(os.path.join(fixtures, "word.docx"), "rb") as f:
            letter = f.read()
        for name, body in zip(FILES, [Q.png(Q.PIC_W, Q.PIC_H, Q.RED), b"A note, made up.\n",
                                      Q.pdf_pages(work), Q.tone(os.path.join(work, "t.wav"), 8), film,
                                      HANDBOOK, TIDES, letter, shore()]):
            session.put(body, LOOKS + "/" + name)

        # The picture, at its own size, then zoomed, then fitted.
        size = Q.PIC_W * Q.PIC_H
        mark = launch("preview", LOOKS + "/a-red.png")
        m = line(r"preview: showing a-red.png - picture, ([^;]*); 1 of 9", mark, 30)
        check(m and "64 \u00d7 48" in m.group(1), "the picture was not shown as 1 of 9: %r" % (m and m.group(0)))
        n = until(Q.reds, lambda v: v >= size * 0.9)
        shot("picture")
        check(size * 0.9 <= n <= size * 1.1, "the picture is not at its own size: %d red pixels" % n)
        key("ctrl-shift-equal")
        n = until(Q.reds, lambda v: v >= size * 2)
        check(size * 2.1 <= n <= size * 2.4, "Ctrl + did not make it half as large again: %d" % n)
        key("ctrl-0")
        n = until(Q.reds, lambda v: v <= size * 1.1)
        check(n <= size * 1.1, "Ctrl 0 did not fit it again: %d" % n)

        # A drawing of the same red, half of it clear.
        session.put(DRAWING, "/Home/Drawing.svg")
        mark = launch("preview", "/Home/Drawing.svg")
        m = line(r"preview: showing Drawing.svg - picture, ([^;]*);", mark, 30)
        check(m, "the drawing did not open")
        n = until(Q.reds, lambda v: v > 20000)
        shot("drawing")
        check(n > 20000, "the drawing was not drawn: %d red pixels" % n)
        dark = until(lambda px, w, h: Q.count(px, w, h, (0, 0, 0), 2), lambda v: v < 20000)
        check(dark < 20000, "its clear half is black: %d pixels" % dark)
        key("ctrl-shift-equal")
        bigger = until(Q.reds, lambda v: v > n * 1.1)
        check(bigger > n * 1.1, "Ctrl + did not enlarge the drawing: %d then %d" % (n, bigger))
        shot("drawing-larger")
        session.put(SIZED, "/Temporary/sized.lua")
        said = session.run("/Temporary/sized.lua")
        check("sized 90 60 40 40" in " ".join(said.decode(errors="replace").split()), "a drawing was not drawn at the size asked for: %r" % said[-200:])
        key("ctrl-w")

        # The same drawing pasted into Write, which keeps it as a PNG.
        mark = launch("writer", "")
        check(line(r"wm: Untitled - Kosmos Write drawn|writer: Untitled, ", mark, 30), "Write did not open")
        time.sleep(1.5)
        session.put(COPIED, "/Temporary/copied.lua")
        session.run("/Temporary/copied.lua")
        key("ctrl-v")
        check(line(r"writer: picture pictures/1.png, 2048x2048 px", mark, 20),
              "the drawing pasted into Write did not go in: %s" % guest.seen[mark:][-400:])
        time.sleep(1)
        shot("drawing-in-write")
        session.run("kill writer")

        # Return on the first file shown, before any arrow; Photo closed again.
        mark = key("ret")
        check(line(r"preview: opened /Home/Looks/a-red.png with photo", mark)
              and line(r"wm: window Photo", mark), "Return on the first file did nothing")
        time.sleep(1.5)
        mark = key("ctrl-w")
        line(r"wm: closed Photo", mark)
        time.sleep(1)

        # Right twice, close together: the note named and passed, the PDF shown.
        mark = key("right", "right")
        m = line(r"preview: showing c-pages.pdf - pdf, ([^;]*); 3 of 9", mark)
        check(m and "3 pages" in m.group(1), "Right twice did not show the PDF: %r" % (m and m.group(0)))
        n = until(paper, lambda v: v > 60000)
        shot("pdf")
        check(n > 60000, "the PDF's page was not drawn: %d of its paper" % n)
        mark = key("pgdn", "pgdn")
        check(line(r"preview: page 2 of 3", mark), "Page Down did not reach the second page")
        key("ctrl-shift-equal", "ctrl-shift-equal")
        wider = until(paper, lambda v: v > n * 1.15)
        shot("pdf-zoomed")
        check(wider > n * 1.15, "Ctrl + did not make the page wider: %d then %d" % (n, wider))

        # The song: heard, and paused by Space.
        at = os.path.getsize(heard)
        mark = key("right")
        m = line(r"preview: showing d-tone.wav - song, ([^;]*); 4 of 9", mark)
        check(m and "0:08" in m.group(1), "the song was not shown: %r" % (m and m.group(0)))
        end = time.time() + 12
        while time.time() < end and Q.loudest_since(heard, at) < 2000:
            time.sleep(0.2)
        shot("song")
        check(Q.loudest_since(heard, at) > 2000, "the song was not heard")
        mark = key("spc")
        check(line(r"preview: paused /Home/Looks/d-tone.wav", mark), "Space did not pause the song")

        # The film: dark, then light. And larger with its window.
        light = lambda px, w, h: Q.count(px, w, h, (210, 210, 210), 14)     # noqa: E731
        before = until(light, lambda v: True)
        mark = key("right")
        m = line(r"preview: showing e-film.mp4 - film, ([^;]*); 5 of 9", mark)
        check(m, "the film did not open in the window")
        n = until(light, lambda v: v - before > 1500, 12)
        shot("film")
        check(n - before > 1500, "the film's light second never showed: %d more light pixels"
              % (n - before))
        key("meta_l-up")
        time.sleep(1.5)
        shot("film-large")

        # The handbook, its words counted without their marks, larger by
        # Ctrl +; the code after it; and back, a click on the handbook's link.
        ink = lambda px, w, h: Q.count(px, w, h, (29, 31, 36), 40)          # noqa: E731
        mark = key("right")
        m = line(r"preview: showing f-handbook.md - markdown, ([^;]*); 6 of 9", mark)
        check(m and "33 words" in m.group(1), "the handbook was not shown: %r" % (m and m.group(0)))
        time.sleep(1)
        n = until(ink, lambda v: True)
        shot("markdown")
        key("ctrl-shift-equal", "ctrl-shift-equal")
        bigger = until(ink, lambda v: v > n * 1.3)
        shot("markdown-zoomed")
        check(bigger > n * 1.3, "Ctrl + did not make the words larger: %d then %d" % (n, bigger))
        key("ctrl-0")
        mark = key("right")
        m = line(r"preview: showing g-tides.lua - code, ([^;]*); 7 of 9", mark)
        check(m and "6 lines" in m.group(1), "the code was not shown: %r" % (m and m.group(0)))
        time.sleep(1)
        shot("code")

        # A Word document's pages, larger by Ctrl +; and an archive, listed.
        mark = key("right")
        m = line(r"preview: showing h-letter.docx - word, Word document \S+ 2 pages; 8 of 9", mark, 40)
        check(m, "the Word document was not shown")
        time.sleep(1.5)
        shot("word")
        white = lambda px, w, h: Q.count(px, w, h, (255, 255, 255), 2)      # noqa: E731
        n = until(white, lambda v: v > 100000)
        check(n > 100000, "no page of the Word document on the screen: %d white pixels" % n)
        mark = key("ctrl-shift-equal")
        time.sleep(2)
        shot("word-zoomed")
        key("ctrl-0")
        mark = key("right")
        m = line(r"preview: showing i-shore.zip - archive, ([^;]*); 9 of 9", mark)
        check(m and "3 files" in m.group(1) and "unpacked" in m.group(1),
              "the archive was not listed: %r" % (m and m.group(0)))
        time.sleep(1)
        shot("archive")
        session.put(ROWS.encode(), "/Temporary/rows.lua")
        said = session.run("/Temporary/rows.lua").decode("utf-8", "replace")
        want = ("0:Coast/|1:Lighthouse/|2:stairs.txt:900:2 October 2026|"
                "1:pier.txt:5000:2 October 2026|0:read-me.md:8:2 October 2026")
        check(want in said, "the archive's rows are wrong: %r" % said[:300])
        mark = len(guest.seen)
        click(40, 120)
        check(line(r"preview: shut Coast", mark), "a click did not shut the folder")
        shot("archive-shut")
        mark = key("ret")
        check(line(r"preview: opened /Home/Looks/i-shore.zip with tracker", mark)
              and line(r"wm: window Tracker", mark), "Extract did not start Tracker")
        got = ""
        for _ in range(20):
            got = session.run("cat /Home/Looks/i-shore/read-me.md").decode("utf-8", "replace")
            if "# Shore" in got:
                break
            time.sleep(1)
        check("# Shore" in got, "the archive was not unpacked: %r" % got[:200])
        shot("extracted")
        time.sleep(1)
        key("ctrl-w")
        time.sleep(1)
        for name in ("h-letter.docx", "g-tides.lua", "f-handbook.md"):
            mark = key("left")
            line(r"preview: showing " + name, mark)
        time.sleep(1)
        w, h, px = screen()
        blue = [(x, y) for y in range(90, h - 40) for x in range(300, w - 300)
                if all(abs(c - v) < 12 for c, v in zip(px[(y * w + x) * 3:(y * w + x) * 3 + 3], LINK))]
        mark = len(guest.seen)
        if blue:
            click(sum(x for x, _ in blue) // len(blue), sum(y for _, y in blue) // len(blue))
        check(blue and line(r"preview: link c-pages.pdf", mark)
              and line(r"preview: showing c-pages.pdf", mark),
              "a click on the handbook's link did not open the PDF: %d of its pixels" % len(blue))

        # Back to the picture, and Return: Photo.
        mark = key("left", "left")
        check(line(r"preview: showing a-red.png - picture, [^;]*; 1 of 9", mark),
              "Left did not go back to the first file")
        n = until(Q.reds, lambda v: size * 0.9 <= v <= size * 1.1)
        check(size * 0.9 <= n <= size * 1.1, "the picture is not in the larger window: %d" % n)
        shot("large")
        mark = key("ret")
        check(line(r"preview: opened /Home/Looks/a-red.png with photo", mark)
              and line(r"wm: window Photo", mark), "Return did not open it in Photo")

        # Tracker's panel, on the PDF's second page, turned into a window.
        mark = launch("tracker", LOOKS)
        rows = line(r"tracker: rows of /Home/Looks at (\d+),(\d+), (\d+) apart", mark, 30)
        if not rows:
            raise R.Failure("Tracker never showed " + LOOKS)
        time.sleep(1)
        x, y, apart = (int(v) for v in rows.groups())
        click(x, y + 3 * apart)        # under the unpacked folder
        mark = key("spc")
        m = line(r"tracker: quick look c-pages.pdf - pdf,.*middle at (\d+),(\d+); window at (\d+),(\d+)", mark)
        check(m, "Space did not show the PDF in the panel")
        if m:
            ox, oy = [int(v) for v in re.findall(r"wm: window Tracker at (\d+),(\d+)", guest.seen)[-1]]
            mx, my, bx, by = (int(v) for v in m.groups())
            w, h, _ = screen()
            guest.mouse_to(*R._to_tablet(ox + mx, oy + my, w, h))
            time.sleep(0.2)
            mark = len(guest.seen)
            for _ in range(20):
                guest.mouse_button(True, "wheel-down")
                time.sleep(0.03)
                guest.mouse_button(False, "wheel-down")
                time.sleep(0.05)
            check(line(r"tracker: quick look page 2 of 3", mark), "the wheel did not reach page 2")
            shot("panel")
            mark = len(guest.seen)
            click(ox + bx, oy + by)
            m = line(r"tracker: quick look to a window: --at (\S+) ", mark)
            check(m and float(m.group(1)) == 2, "the panel's button did not say page 2: %r"
                  % (m and m.group(0)))
            check(line(r"preview: showing c-pages.pdf - pdf, [^;]*; 3 of 9", mark, 30),
                  "the panel's button did not open the window")
            mark = key("down")
            check(line(r"preview: page 2 of 3", mark), "the window did not open on the second page")
            shot("from-panel")
    except Exception as e:                                  # noqa: BLE001 - said below
        fails.append("the machine stopped: %s: %s" % (type(e).__name__, str(e)[:300]))
    finally:
        seen = guest.seen
        guest.close()

    if fails:
        print("FAIL: %d checks on Preview's window, %d passed:" % (len(fails), passed))
        for f in fails:
            print("  " + f)
        for l in seen.splitlines():
            if re.match(r"(preview|tracker|photo):|.*(attempt to|error)", l):
                print("  | " + l.strip()[:200])
        return 1

    print("PASS: %d checks on Preview's window (a picture, a PDF, a song, a film, Markdown, code, a Word "
          "document and an archive shown, "
          "zoomed, stepped through, a drawing among them and in Write, and opened from Tracker's panel at its page)" % passed)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The PDF Kit's three additions for the reader (`docs/pdfview.md` step 1).

A PDF made here by `tools/mkpdf.py`, with a ToUnicode map, an outline of
two chapters on two pages, and a JPEG drawn on page 1 at a known place -
the four solid quadrants of `assets/images/test-quads.jpg`. In the guest,
through the kit's door alone:

  - `pdf.text`: page 1's text holds its sentences, in reading order, and
    each run says where it is;
  - `pdf.outline`: the two chapters, titled, on pages 1 and 2;
  - `pdf.render`: the picture is on the page, each quadrant its colour
    where the page puts it;
  - `pdf.boxes`: where a stretch of the text is, from each glyph's own
    width - an m wider than an i, which a share of the run would make the
    same - and a whole sentence its run's box.

And the same three on a PDF made without each addition, as controls: no
map is no text (the codes are glyph ids, not characters), no outline
is no entries, no picture is paper where the picture would be.

Usage: run_pdfkit.py IMAGE
"""

import os
import random
import re
import subprocess
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402
import run_servers as S                                     # noqa: E402

SENTENCES = ["The quick brown fox jumps over the lazy dog.",
             "Pack my box with five dozen liquor jugs."]
LATER = "Sphinx of black quartz, judge my vow."

# Page 1: a chapter and two sentences, then blank lines to the end of the
# page - the picture sits 400 to 600 points up, where lines 10 to 23 would
# be - so the second chapter begins page 2.
TEXT = ("# The first chapter\n" + "\n".join(SENTENCES) + "\n" + "\n" * 43
        + "# The second chapter\n" + LATER + "\n")

# Where each quadrant's middle lands at scale 1, in points from the top:
# the picture is 200 square with its corner at (72, 400) from the bottom.
QUADS = [("red",   122, 242, 0xd02828),
         ("green", 222, 242, 0x28b43c),
         ("blue",  122, 342, 0x3246c8),
         ("white", 222, 342, 0xf0f0f0)]

PAPER = 0x808080          # neither white nor any quadrant: paper is paper

# A page written by hand: shapes, colours, a clip, a line, and pictures that
# are samples - each at a place the test knows, at scale 1 from the top.
def painted_pdf():
    rgb = bytes([200, 30, 40]) * 2 + bytes([20, 160, 60]) * 2
    mask = bytes([255, 0, 255, 255])
    grey = bytes([64, 64, 64, 192])
    content = b"""1 0 0 -1 0 792 cm
q 0.0627 0.251 0.7529 rg 20 20 100 60 re f Q
q 1 0.5 0 rg 140 20 m 240 20 l 240 80 l 140 80 l h 170 35 m 170 65 l 210 65 l 210 35 l h f Q
q 300 20 40 60 re W* n 0 0.6 0.2 rg 260 20 120 60 re f Q
0 0 1 RG 6 w 400 50 m 500 50 l S
q 0 1 1 0 k 20 100 50 50 re f Q
q /Ink cs 1 scn 90 100 50 50 re f Q
q /Half gs 1 0 0 rg 160 100 50 50 re f Q
q /Pat cs /P0 scn 230 100 50 50 re f Q
q 80 0 0 -80 20 280 cm /Rgb Do Q
q 80 0 0 -80 140 280 cm /Grey Do Q
"""
    def stream(d, data):
        return b"<< " + d + b" /Length %d >>\nstream\n" % len(data) + data + b"\nendstream"
    flat = zlib.compress(rgb)
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << "
        b"/XObject << /Rgb 5 0 R /Grey 7 0 R >> /ExtGState << /Half << /ca 0.5 >> >> "
        b"/ColorSpace << /Ink [/Separation /Black /DeviceGray 8 0 R] /Pat [/Pattern] >> >> >>",
        stream(b"", content),
        stream(b"/Type /XObject /Subtype /Image /Width 2 /Height 2 /BitsPerComponent 8 "
               b"/ColorSpace /DeviceRGB /SMask 6 0 R /Filter /FlateDecode", flat),
        stream(b"/Type /XObject /Subtype /Image /Width 2 /Height 2 /BitsPerComponent 8 "
               b"/ColorSpace /DeviceGray", mask),
        stream(b"/Type /XObject /Subtype /Image /Width 2 /Height 2 /BitsPerComponent 8 "
               b"/ColorSpace /DeviceGray", grey),
        b"<< /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >>",
    ]
    out, at = b"%PDF-1.4\n", []
    for n, o in enumerate(objects, 1):
        at.append(len(out))
        out += b"%d 0 obj\n" % n + o + b"\nendobj\n"
    where = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1)
    out += b"".join(b"%010d 00000 n \n" % a for a in at)
    return out + b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objects) + 1, where)


PAINTED = [("a filled rectangle", 70, 50, 0x1040c0), ("a shape with a hole", 150, 50, 0xff8000),
           ("the hole", 190, 50, 0x808080), ("inside a clip", 320, 50, 0x009933),
           ("left of the clip", 280, 50, 0x808080), ("right of the clip", 360, 50, 0x808080),
           ("a line", 450, 51, 0x0000ff), ("beside the line", 450, 60, 0x808080),
           ("a colour of inks", 45, 125, 0xff0000), ("a full ink", 115, 125, 0x000000),
           ("half clear", 185, 125, 0xff8080), ("a pattern, left out", 255, 125, 0x808080),
           ("a picture's red", 30, 210, 0xc81e28), ("its clear pixel", 90, 210, 0x808080),
           ("its green", 90, 270, 0x14a03c), ("a grey picture", 150, 210, 0x404040),
           ("its light pixel", 210, 270, 0xc0c0c0)]

PAINT_PROBE = r'''
local pdf = use("/Kosmos/Libraries/pdf.lua")
local s = gfx.surface{ w = 612, h = 792 }
s:fill(0, 0, 612, 792, 0xff808080)
local ok, why = pcall(function()
  local doc = pdf.open("/Temporary/painted.pdf")
  pdf.render(doc, doc:page(1), s, 1, 0xff000000)
  print("PDFKIT painted pictures " .. doc.pictures_drawn)
end)
if not ok then print("PDFKIT painted failed " .. tostring(why)) end
for x, y in ("@POINTS@"):gmatch("(%d+),(%d+)") do
  x, y = tonumber(x), tonumber(y)
  print(("PDFKIT at %d %d %06x"):format(x, y, s:get(x, y) & 0xffffff))
end
s:free()
'''.replace("@POINTS@", " ".join("%d,%d" % (x, y) for _, x, y, _ in PAINTED))

PROBE = r'''
local pdf = use("/Kosmos/Libraries/pdf.lua")
local path = args
local ok, doc = pcall(pdf.open, path)
if not ok then print("PDFKIT open failed " .. tostring(doc)) return end

local p1 = doc:page(1)
local ok1, t = pcall(pdf.text, doc, p1)
if not ok1 then print("PDFKIT text failed " .. tostring(t)) else
  print("PDFKIT runs " .. #t.runs)
  local r = t.runs[1]
  if r then print(("PDFKIT run1 %d %d %d %d"):format(r.x // 1, r.y // 1, r.w // 1, r.size // 1)) end
  print("PDFKIT text<<" .. t.text:gsub("\n", "|") .. ">>")
end

-- Where words are, from the glyphs' own widths: an m wider than an i, and
-- the sentence's own box the run's.
local s1 = ok1 and t.text:find("The quick", 1, true)
if s1 then
  local i_at = t.text:find("i", s1, true)
  local m_at = t.text:find("m", s1, true)
  local bi = pdf.boxes(t, i_at, i_at)[1]
  local bm = pdf.boxes(t, m_at, m_at)[1]
  local whole = pdf.boxes(t, s1, s1 + #"The quick brown fox jumps over the lazy dog." - 1)[1]
  local run
  for _, r in ipairs(t.runs) do if r.from == s1 then run = r end end
  print(("PDFKIT boxes i %.2f m %.2f whole %.2f %.2f run %.2f %.2f"):format(bi.w, bm.w, whole.x,
        whole.w, run and run.x or -1, run and run.w or -1))
end

local ok2, out = pcall(pdf.outline, doc)
if not ok2 then print("PDFKIT outline failed " .. tostring(out)) else
  print("PDFKIT entries " .. #out)
  for _, e in ipairs(out) do print(("PDFKIT entry %s|%d|%d"):format(e.title, e.page or 0, e.depth or 0)) end
end

local s = gfx.surface{ w = 612, h = 792 }
s:fill(0, 0, 612, 792, 0xff808080)
local ok3, why = pcall(pdf.render, doc, p1, s, 1, 0xff000000)
if not ok3 then print("PDFKIT render failed " .. tostring(why)) end
print("PDFKIT pictures " .. tostring(doc.pictures_drawn or 0))
for _, at in ipairs({ {122, 242}, {222, 242}, {122, 342}, {222, 342} }) do
  print(("PDFKIT pixel %d %d %06x"):format(at[1], at[2], s:get(at[1], at[2]) & 0xffffff))
end
s:free()
print("PDFKIT done")
'''


def make(work, name, flags):
    text = os.path.join(work, "kit.txt")
    with open(text, "w") as f:
        f.write(TEXT)
    out = os.path.join(work, name)
    subprocess.run([sys.executable, os.path.join(HERE, "mkpdf.py"), text, out] + flags,
                   check=True, capture_output=True, cwd=ROOT)
    with open(out, "rb") as f:
        return f.read()


def near(got, want, by=24):
    return all(abs(((got >> s) & 0xff) - ((want >> s) & 0xff)) <= by for s in (16, 8, 0))


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    work = scratch.directory("pdfkit")

    full = make(work, "full.pdf", ["--tounicode", "--outline",
                                   "--jpeg", "assets/images/test-quads.jpg"])
    bare = make(work, "bare.pdf", [])

    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)
    checks, fails, said = 0, [], {}

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(complaint)

    def probe(path):
        out = session.run("/Temporary/probe.lua " + path).decode(errors="replace")
        said[path] = out
        return out

    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.put(PROBE.encode(), "/Temporary/probe.lua")
        session.put(full, "/Temporary/full.pdf")
        session.put(bare, "/Temporary/bare.pdf")

        out = probe("/Temporary/full.pdf")
        check("PDFKIT done" in out, "the probe did not finish on the full PDF")

        # The text, in reading order, each sentence whole.
        m = re.search(r"PDFKIT text<<(.*?)>>", out)
        text = m.group(1) if m else ""
        for s in SENTENCES:
            check(s in text, "page 1's text does not hold %r: %r" % (s, text[:300]))
        check(text.find(SENTENCES[0]) < text.find(SENTENCES[1]),
              "page 1's sentences are out of order: %r" % text[:300])
        check("The first chapter" in text and LATER not in text,
              "page 1's text is not page 1's: %r" % text[:300])

        # And where: the first run is the heading, at the top left of the page.
        m = re.search(r"PDFKIT run1 (-?\d+) (-?\d+) (\d+) (\d+)", out)
        check(m is not None and 30 <= int(m.group(1)) <= 100 and 0 <= int(m.group(2)) <= 120
              and int(m.group(3)) > 50 and int(m.group(4)) >= 8,
              "the first run is not at the top left: %r" % (m and m.group(0)))

        # Where words are: each glyph its own width, the sentence its run.
        m = re.search(r"PDFKIT boxes i ([\d.]+) m ([\d.]+) whole ([\d.]+) ([\d.]+) run ([\d.-]+) ([\d.-]+)", out)
        check(m is not None and float(m.group(2)) > 1.5 * float(m.group(1))
              and abs(float(m.group(3)) - float(m.group(5))) < 0.01
              and abs(float(m.group(4)) - float(m.group(6))) < 0.01,
              "pdf.boxes does not give each glyph its width, or the sentence its run: %r"
              % (m and m.group(0)))

        # The outline.
        entries = re.findall(r"PDFKIT entry ([^|\r\n]*)\|(\d+)\|(\d+)", out)
        check(entries == [("The first chapter", "1", "0"), ("The second chapter", "2", "0")],
              "the outline is %r" % entries)

        # The picture, each quadrant where the page puts it.
        check(re.search(r"PDFKIT pictures 1\b", out) is not None, "no picture was drawn")
        pixels = re.findall(r"PDFKIT pixel (\d+) (\d+) ([0-9a-f]{6})", out)
        for (name, x, y, want), got in zip(QUADS, pixels or [None] * 4):
            check(got is not None and near(int(got[2], 16), want),
                  "the picture's %s quadrant at (%d, %d) is %s" % (name, x, y, got and got[2]))

        # Shapes, colours, clips and pictures that are samples.
        session.put(PAINT_PROBE.encode(), "/Temporary/painted.lua")
        session.put(painted_pdf(), "/Temporary/painted.pdf")
        out = session.run("/Temporary/painted.lua").decode(errors="replace")
        said["painted"] = out
        check("PDFKIT painted pictures 2" in out, "the two sample pictures were not drawn")
        got = {(int(x), int(y)): int(c, 16)
               for x, y, c in re.findall(r"PDFKIT at (\d+) (\d+) ([0-9a-f]{6})", out)}
        for name, x, y, want in PAINTED:
            have = got.get((x, y))
            check(have is not None and near(have, want, 12),
                  "%s at (%d, %d) is %s, not %06x" % (name, x, y, have if have is None else "%06x" % have, want))

        # The controls: the same document without each addition.
        out = probe("/Temporary/bare.pdf")
        check("PDFKIT done" in out, "the probe did not finish on the bare PDF")
        m = re.search(r"PDFKIT text<<(.*?)>>", out)
        bare_text = m.group(1) if m else ""
        # Identity-H codes are glyph ids, not characters: without the map
        # the page says nothing rather than something wrong.
        check(bare_text == "",
              "without a ToUnicode map there was text - the map is not what finds it: %r"
              % bare_text[:200])
        check(re.search(r"PDFKIT entries 0\b", out) is not None,
              "without an outline there were entries")
        pixels = re.findall(r"PDFKIT pixel \d+ \d+ ([0-9a-f]{6})", out)
        check(len(pixels) == 4 and all(int(p, 16) == PAPER for p in pixels),
              "without a picture the page is not paper there: %r" % pixels)
    except Exception as e:                  # noqa: BLE001 - said below
        check(False, "the steps stopped: %s: %s" % (type(e).__name__, str(e)[:500]))
    finally:
        transcript = guest.seen
        guest.close()

    if fails:
        print("FAIL: %d of %d checks on the PDF Kit's text, outline and pictures:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        for k, v in said.items():
            print("--- %s ---\n%s" % (k, v[-2000:]))
        print("--- the guest said ---\n" + transcript[-3000:])
        return 1

    print("PASS: %d checks on the PDF Kit (a page's text in reading order with where it is, "
          "the outline's two chapters and their pages, a JPEG drawn where the page puts it, shapes, colours, clips and pictures of samples; "
          "and without a map, an outline or a picture, none of them)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

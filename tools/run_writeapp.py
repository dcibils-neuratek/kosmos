#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos Write's window: **the page on the screen is the page that prints**
(`docs/write.md` W4, `testing.md` 18.382).

A document is made in the machine and opened in Write; the window is looked
at, zoomed, and exported to PDF with Control-E; the PDF is taken off the
machine's disk on this Mac, and macOS renders it (`sips`) at the size the
window showed the page. **With a disk**, as Write is used: without one,
`/Home` is held in memory, where a file could be no larger than 16 KB until
5 October 2026, and a PDF of five faces is not (`roadmap.md`, *In memory, no
size compiled in*). Then the two pictures are compared **line by line**: the
same lines of text, each starting, ending and standing where the other's
does, to a couple of pixels - which is what one setting for the screen and
the PDF promises, and what a screen set with a screen font's rounded widths
would break within a line.

**Previews and templates** (`docs/office.md` O4): the typed document's
save draws its first page small into the file as `preview.png`, which
`docfile.preview` reads back in the machine and this Mac reads out of the
zip; File, New from Template lists the system's five and one saved into
`/Home/Templates/write`, and Letter chosen opens a new, untitled copy with
the letter's text.

**Spelling as it is typed** (`docs/office.md` O3): a misspelling typed is
marked when a space ends it, the wave said with its word, paragraph and
place; the right button on it offers suggestions and one replaces it; Add
to Dictionary takes a wave away and holds in a new window; View turns
checking off and on; a Spanish document marks an English word and not
"canción"; and a key at the end of a hundred pages says what spelling cost
it beside what the key cost.

Usage: run_writeapp.py IMAGE
"""

import os
import re
import struct
import subprocess
import sys
import time
import zipfile
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                   # noqa: E402
import scratch                                               # noqa: E402
from run_editor import letters                               # noqa: E402

HOST_LUA = "build/host/lua"

# The document, made at the prompt: a title, a justified paragraph long
# enough to wrap several times, a heading, and a line in two looks.
MAKE = ('local wd = use("/Kosmos/Libraries/writedoc.lua") local d = wd.new() '
        'd.body = { { style = "Title", runs = { { text = "Screen and paper" } } }, '
        '{ style = "Body", align = "justify", runs = { { text = ("The page on the '
        'screen is the page that prints, line for line. "):rep(5) } } }, '
        '{ style = "Heading 1", runs = { { text = "Faces" } } }, '
        '{ style = "Body", runs = { { text = "Italic, ", italic = true }, '
        '{ text = "bold", weight = "Bold" }, { text = " and plain." } } } } '
        'print("made" .. ":", wd.save("/Home/t.write", d))')


# **Names with spaces, and a file opened the way Tracker opens one**
# (`testing.md` 18.414). Run by the window manager, so it can ask it to
# start things: a folder and a file with spaces in their names made,
# renamed, listed and deleted as Tracker's New Folder, Rename and Delete
# send it - and then a picture and a document whose paths have spaces in
# them opened exactly as Tracker's Open does, through `filetypes.how_to_open`
# and a `launch`. Photo and Write each say the whole path they were handed.
OPENS = r"""
local types = use("/Kosmos/Libraries/filetypes.lua")
local dir = "/Home/My Documents"
local function said(what, ok, why) print("spaces: " .. what .. " " .. (ok and "ok" or tostring(why))) end

said("mkdir", fs.send(dir, { type = "mkdir" }))
said("write", fs.write(dir .. "/draft note.write", fs.read("/Home/t.write")))
said("rename", fs.send(dir .. "/draft note.write", { type = "rename", to = "sea note.write" }))
said("mkdir2", fs.send("/Home/old folder x", { type = "mkdir" }))
said("rename2", fs.send("/Home/old folder x", { type = "rename", to = "new folder y" }))
print("spaces: listed [" .. table.concat(fs.list(dir) or {}, "|") .. "] ["
      .. table.concat(fs.list("/Home/My Pictures") or {}, "|") .. "]")
said("delete", fs.send("/Home/new folder y", { type = "delete" }))
print("spaces: gone " .. tostring(fs.getattr("/Home/new folder y") == nil))

for _, p in ipairs({ "/Home/My Pictures/sea photo.png", dir .. "/sea note.write" }) do
  local how = types.how_to_open(p, fs.getattr(p))
  local ok, why = fs.send("/Running/wm", { type = "launch", program = how.program,
                                           args = how.args })
  print(("spaces: opening %s in %s with %s: %s"):format(p, how.program, how.args,
                                                        ok and "sent" or tostring(why)))
end
"""


# **Previews and templates** (O4), at the prompt: the typed document's
# preview read back without opening it - none in a system template, which
# the build makes where no page can be drawn - then the document saved into
# the person's templates, and the list a chooser would show.
TEMPLATES = r"""
local docfile = use("/Kosmos/Libraries/docfile.lua")
local templates = use("/Kosmos/Libraries/templates.lua")
local png, why = docfile.preview("/Home/Documents/Untitled.write")
local w, h = 0, 0

if png then
  local ok, s = pcall(gfx.png, png)
  if ok and s then w, h = s:size() s:free() end
end

print(("tpl: preview %s, %dx%d"):format(png and (#png .. " bytes") or tostring(why), w, h))
print("tpl: none in Letter " .. tostring(docfile.preview("/Kosmos/Templates/write/Letter.write") == nil))
fs.send("/Home/Templates", { type = "mkdir" })
fs.send("/Home/Templates/write", { type = "mkdir" })
print("tpl: copied " .. tostring(fs.write("/Home/Templates/write/Mine.write",
                                          fs.read("/Home/Documents/Untitled.write"))))

local names = {}

for _, t in ipairs(templates.list("write")) do names[#names + 1] = t.name .. (t.mine and "*" or "") end

print("tpl: listed " .. table.concat(names, ", ") .. ".")
"""


# **Spelling** (`docs/office.md` O3): a Spanish document with an English
# word in it, and a hundred pages of English with nothing wrong, for a key
# typed at the end of them to be timed.
SPELLDOCS = r"""
local wd = use("/Kosmos/Libraries/writedoc.lua")
local es = wd.new()
es.language = "es"
es.body = { { style = "Body", runs = { { text = "La canción del window." } } } }
print("es" .. ":", wd.save("/Home/es.write", es))

local long = wd.new()
local text = ("The page on the screen is the page that prints, line for line, and "
              .. "every word of it is checked as it is typed. "):rep(3)
local body = {}
for i = 1, 950 do body[i] = { style = "Body", runs = { { text = text } } } end
long.body = body
print("long" .. ":", wd.save("/Home/long.write", long))
"""


def kfs(*args):
    done = subprocess.run([HOST_LUA, "tools/kfs.lua", *args],
                          capture_output=True, text=True)

    if done.returncode != 0:
        raise R.Failure("kfs.lua %s failed:\n%s%s"
                        % (" ".join(args), done.stdout, done.stderr))


def with_disk(image, disk):
    """The display harness's machine, with `disk` as its drive."""
    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    device = "virtio-blk-pci" if board == "X86_ARGS" else "virtio-blk-device"

    setattr(R, board, saved + [
        "-drive", "file=%s,format=raw,if=none,id=disk" % disk,
        "-device", device + ",drive=disk",
    ])

    try:
        return R.Guest(image, 120)
    finally:
        setattr(R, board, saved)


def png(width, height, rgb):
    """RGB bytes as a PNG: for `KEEP_SHOT`, a picture a person can open."""
    rows = b"".join(b"\0" + rgb[3 * width * y:3 * width * (y + 1)]
                    for y in range(height))

    def chunk(kind, body):
        return (struct.pack(">I", len(body)) + kind + body
                + struct.pack(">I", zlib.crc32(kind + body) & 0xffffffff))

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def sea_png(width=160, height=100):
    """A picture to put in (W5): sky over sea, as a PNG made here."""
    rows = []

    for y in range(height):
        sky = y < height * 2 // 5
        row = bytearray(b"\0")

        for x in range(width):
            row += bytes((90 + x // 4, 150 + y // 2, 230) if sky else (20, 70 + y // 3, 140))

        rows.append(bytes(row))

    def chunk(kind, body):
        return (struct.pack(">I", len(body)) + kind + body
                + struct.pack(">I", zlib.crc32(kind + body) & 0xffffffff))

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b""))


def bands(width, height, inked):
    """The lines of text in a picture: runs of rows with ink, each as its
    top, bottom, leftmost and rightmost inked pixel."""
    out, current = [], None

    for y in range(height):
        xs = [x for x in range(width) if inked(x, y)]

        if xs:
            if current is None:
                current = [y, y, xs[0], xs[-1]]
            else:
                current[1] = y
                current[2] = min(current[2], xs[0])
                current[3] = max(current[3], xs[-1])
        elif current is not None:
            out.append(tuple(current))
            current = None

    if current is not None:
        out.append(tuple(current))

    return out


#
# **Write's menus are the kit's** since 4 December 2026 (`hig.md` 4, 5):
# every command in the dots, and Chart's and Shape's pickers under their
# tools. The kit says where each item is, on the screen, as a menu opens -
# a submenu's too - so a command is pressed by its name.
#
def _seen(guest, pattern, since, seconds=10):
    deadline = time.monotonic() + seconds

    while time.monotonic() < deadline:
        m = re.search(pattern, guest.seen[since:])

        if m:
            return m

        time.sleep(0.1)
        guest._read_available()

    return None


def press_screen(guest, sw, sh, x, y):
    guest.mouse_to(*R._to_tablet(x, y, sw, sh))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.15)
    guest.mouse_button(False)
    time.sleep(0.4)


def save_here(guest, mark):
    """The Save panel's own place and name taken, with Return."""
    guest.wait_for_line("panel: save at ", "the Save panel", mark)
    time.sleep(1)
    guest.sendkey("ret")


def write_menu(guest, sw, sh, wx, wy, tool, *names):
    """Write's `tool` pressed - "dots", or a picker's, "chart" or "shape" -
    and each of `names` chosen from what opens: a submenu's row, then its
    item. The mark before the last press, or None."""
    tools = re.findall(r"writer: tool %s at (\d+),(\d+) (\d+)x(\d+)" % tool, guest.seen)

    if not tools:
        return None

    x, y, w, h = (int(v) for v in tools[-1])
    mark = len(guest.seen)
    press_screen(guest, sw, sh, wx + x + w // 2, wy + y + h // 2)

    for n in names:
        m = _seen(guest, r"Kosmos Write's menu item %s at (\d+),(\d+)" % re.escape(n), mark)

        if m is None:
            return None

        mark = len(guest.seen)
        press_screen(guest, sw, sh, int(m.group(1)), int(m.group(2)))

    return mark


def checks_spelling(guest, check, sw, sh):
    """**Spelling as it is typed** (`docs/office.md` O3, `docs/write.md`).

    A misspelled word typed gets its wave, said with its paragraph and where
    it stands; the right button on it offers suggestions, and one chosen
    replaces it. Add to Dictionary takes the wave away and holds in a new
    window. View turns checking off and on. A Spanish document marks an
    English word and not "canción". And a key at the end of a hundred pages
    says what spelling cost it beside what the whole key cost.
    """

    def to_prompt():
        # At the prompt with no desktop since, Ctrl-W q would type a stray
        # "q" into it: the desktop is up only if it spoke after the prompt.
        last = guest.seen.rfind(R.PROMPT)

        if last >= 0 and not re.search(r"\nwm: ", guest.seen[last:]):
            return

        mark = len(guest.seen)
        guest.proc.stdin.write(R.STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 20

        while time.monotonic() < deadline and R.PROMPT not in guest.seen[mark:]:
            guest._read_available()
            time.sleep(0.2)

    def found(pattern, since, seconds=30):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            m = re.search(pattern, guest.seen[since:])

            if m:
                return m

            time.sleep(0.1)
            guest._read_available()

        return None

    def press(*names):
        for n in names:
            guest.sendkey(n)
            time.sleep(0.05)

    def press_at(wx, wy, x, y, button="left"):
        guest.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
        time.sleep(0.3)
        guest.mouse_button(True, button)
        time.sleep(0.15)
        guest.mouse_button(False, button)
        time.sleep(0.3)

    def dots(wx, wy, *names):
        return write_menu(guest, sw, sh, wx, wy, "dots", *names)

    # `shown`: what the window manager titles it, when that is not Write's
    # own name - a Word file is titled as opened, and named as it will save.
    def window(command, title, shown=None):
        to_prompt()
        mark = len(guest.seen)
        guest.type(command)
        at = found(r"wm: window %s - Kosmos Write at (\d+),(\d+)" % re.escape(shown or title),
                   mark, 120)
        shown = found(r"writer: %s, (\d+) pages? at" % re.escape(title), mark, 120)

        if not at or not shown:
            check(False, "spelling: %r did not open Write: %s" % (command, guest.seen[mark:][-800:]))
            return None

        time.sleep(1.0)
        return int(at.group(1)), int(at.group(2)), int(shown.group(1)), mark

    # The right button on a word's wave, and the item called `want` - or
    # the last, with `want` None - chosen from the list it opens.
    def right_press(wx, wy, word, since, want):
        wave = found(r'writer: wave "%s", paragraph (\d+), at (\d+),(\d+) (\d+)x(\d+)'
                     % re.escape(word), since, 30)

        if not wave:
            check(False, "spelling: no wave was drawn under %r" % word)
            return None

        x, y, w, h = (int(v) for v in wave.groups()[1:])
        mark = len(guest.seen)
        press_at(wx, wy, x + w // 2, y + h // 2, "right")
        menu = found(r"writer: menu spelling at (\d+),(\d+)", mark, 15)
        offers = found(r'writer: spelling offers for "%s": ([^\r\n]*)' % re.escape(word), mark, 15)

        if not menu or not offers:
            check(False, "spelling: the right button on %r opened no list: %s"
                  % (word, guest.seen[mark:][-600:]))
            return None

        labels = offers.group(1).split(" | ")
        i = len(labels) if want is None else (labels.index(want) + 1 if want in labels else None)

        if i is None:
            check(False, "spelling: %r was not among the suggestions for %r: %r"
                  % (want, word, labels))
            return None

        mark = len(guest.seen)
        press_at(wx, wy, int(menu.group(1)) + 40, int(menu.group(2)) + 4 + (i - 1) * 30 + 15)
        return mark, labels

    # ---- a misspelling typed, its wave, and a suggestion chosen ----
    opened = window("wm writer", "Untitled")

    if not opened:
        return

    wx, wy, _, start = opened
    mark = len(guest.seen)
    press(*letters("The quick brwn fox "))
    spelled = found(r'writer: spelled "brwn" wrong in (\d+) us, waves (\d+) us, the key (\d+) us',
                    mark, 30)
    marked = found(r'writer: spelling paragraph 1 marks "brwn"', mark, 10)
    check(spelled is not None and marked is not None,
          "spelling: \"brwn\" typed and ended by a space was not marked: %s"
          % "\n".join(re.findall(r"writer: spell.*", guest.seen[mark:])))

    if spelled:
        print("  spelling: a word ended and checked in %s us, waves %s us, the key %s us"
              % spelled.groups())

    chose = right_press(wx, wy, "brwn", mark, "brown")

    if chose:
        replaced = found(r'writer: spelling replaced "brwn" with "brown"', chose[0], 15)
        clean = found(r"writer: spelling paragraph 1 marks nothing", chose[0], 15)
        check(replaced is not None and clean is not None,
              "spelling: \"brown\" chosen did not replace \"brwn\" and take its wave: %s"
              % "\n".join(re.findall(r"writer: spell.*", guest.seen[chose[0]:])))
        print("  spelling: offered for \"brwn\": %s" % ", ".join(chose[1]))

    # ---- Add to Dictionary ----
    # A suggestion chosen leaves the caret after the word it put in, as a
    # word processor does: to the end before typing on.
    mark = len(guest.seen)
    press("ctrl-end", *letters(" Nebulix "))
    check(found(r'writer: spelled "Nebulix" wrong', mark, 30) is not None,
          "spelling: \"Nebulix\" was not marked")
    chose = right_press(wx, wy, "Nebulix", mark, None)

    if chose:
        added = found(r'writer: spelling added "Nebulix"', chose[0], 15)
        clean = found(r"writer: spelling paragraph 1 marks nothing", chose[0], 15)
        kept = found(r'writer: spelling kept "Nebulix" in the person\'s words: (\S+)', chose[0], 30)
        check(added is not None and clean is not None and kept is not None
              and kept.group(1) == "yes",
              "spelling: Add to Dictionary did not take \"Nebulix\"'s wave and keep it: %s"
              % "\n".join(re.findall(r"writer: spell.*", guest.seen[chose[0]:])))

    # ---- View: checking off, then on, from the dots ----
    def view_item():
        return dots(wx, wy, "Check Spelling as You Type")

    mark = view_item()

    if mark is not None:
        check(found(r"writer: spelling as you type off", mark, 10) is not None,
              "spelling: the dots' Check Spelling as You Type did not turn it off")
        mark = len(guest.seen)
        press(*letters("teh "))
        found(r"writer: \d+ words?, \d+ characters", mark, 15)
        time.sleep(0.5)
        check("writer: spelled" not in guest.seen[mark:],
              "spelling: a word was checked with checking turned off")
        mark = view_item()
        on = found(r"writer: spelling as you type on", mark or 0, 10)
        teh = found(r'writer: spelling paragraph 1 marks "teh"', mark or 0, 30)
        check(mark is not None and on is not None and teh is not None,
              "spelling: turned on again, the document was not checked: %s"
              % "\n".join(re.findall(r"writer: spell.*", guest.seen[mark or 0:])))
    else:
        check(False, "spelling: Write's dots did not open with Check Spelling as You Type")

    # ---- the person's word, in a new window ----
    opened = window("wm writer", "Untitled")

    if opened:
        mark = len(guest.seen)
        press(*letters("Nebulix "))
        check(found(r'writer: spelled "Nebulix" right', mark, 30) is not None,
              "spelling: the word added was not the person's in a new window: %s"
              % "\n".join(re.findall(r"writer: spell.*", guest.seen[mark:])))

    # ---- a Spanish document ----
    to_prompt()
    mark = len(guest.seen)
    guest.type("run /Home/spelldocs.lua")
    made = found(r"long:\s+(\S+)", mark, 120)
    check(made is not None and made.group(1) == "true"
          and re.search(r"es:\s+true", guest.seen[mark:]) is not None,
          "spelling: the Spanish and the long documents were not made: %s"
          % guest.seen[mark:][-600:])

    opened = window("wm writer:/Home/es.write", "es.write")

    if opened:
        _, _, _, mark = opened
        lang = found(r"writer: spelling in (\S+)", mark, 30)
        marks = found(r"writer: spelling paragraph 1 marks ([^\r\n]*)", mark, 30)
        check(lang is not None and lang.group(1) == "es" and marks is not None
              and marks.group(1) == '"window"',
              "spelling: the Spanish document did not mark \"window\" alone: %r, %r"
              % (lang and lang.group(1), marks and marks.group(1)))

    # ---- a key at the end of a hundred pages ----
    opened = window("wm writer:/Home/long.write", "long.write")

    if opened:
        wx, wy, pages, mark = opened
        swept = found(r"writer: spelling checked (\d+) paragraphs in ([\d.]+) ms, (\d+) words? marked",
                      mark, 120)
        check(pages >= 100 and swept is not None and swept.group(3) == "0",
              "spelling: the hundred pages (%d) were not checked in the background: %s"
              % (pages, "\n".join(re.findall(r"writer: spell.*", guest.seen[mark:]))))

        if swept:
            print("  spelling: %d pages, %s paragraphs checked in the background in %s ms"
                  % (pages, swept.group(1), swept.group(2)))

        mark = len(guest.seen)
        press("ctrl-end", *letters(" teh "))
        spelled = found(r'writer: spelled "teh" wrong in (\d+) us, waves (\d+) us, the key (\d+) us',
                        mark, 60)

        if spelled:
            word, waves, key = (int(v) for v in spelled.groups())
            print("  spelling: a key at the end of %d pages: the word %d us, waves %d us, "
                  "the key %d us" % (pages, word, waves, key))
            check(word + waves <= key // 4,
                  "spelling: its share of a key in a hundred pages is more than a quarter: "
                  "the word %d us, waves %d us, the key %d us" % (word, waves, key))
        else:
            check(False, "spelling: \"teh\" typed at the end of a hundred pages was not marked: %s"
                  % "\n".join(re.findall(r"writer: spell.*", guest.seen[mark:])))

    # ---- Word's file, opened (R3, `docxread.lua`) ----
    #
    # The made-up Word 365 document `test_docxread` reads on the Mac, opened
    # here through the window: through the XML Kit in the image, its note
    # said, and named as the `.write` it will be saved as beside it.
    opened = window("wm writer:/Home/word.docx", "word.write", "word.docx")

    if opened:
        _, _, _, mark = opened
        said_open = found(r"writer: opened /Home/word.docx, ([^\r\n]*)", mark, 10)
        check(said_open is not None and said_open.group(1).startswith("a Word document; ")
              and "2 tracked changes accepted" in said_open.group(1),
              "Word's file did not open as a Word document with its note: %r"
              % (said_open and said_open.group(1)))

        if said_open:
            print("  word.docx: %s" % said_open.group(1))


def main():
    image = sys.argv[1]
    work = scratch.directory("w")
    disk = os.path.join(work, "write.img")
    maker = os.path.join(work, "mk.lua")

    with open(maker, "w") as f:
        f.write(MAKE)

    kfs("create", disk, "32")
    kfs("put", disk, maker, "/Home/mk.lua")

    sea = os.path.join(work, "sea.png")
    sea_bytes = sea_png()

    with open(sea, "wb") as f:
        f.write(sea_bytes)

    kfs("put", disk, sea, "/Home/Photos/sea.png")
    kfs("put", disk, sea, "/Home/My Pictures/sea photo.png")

    opens = os.path.join(work, "opens.lua")

    with open(opens, "w") as f:
        f.write(OPENS)

    kfs("put", disk, opens, "/Home/opens.lua")

    tpl = os.path.join(work, "tpl.lua")

    with open(tpl, "w") as f:
        f.write(TEMPLATES)

    kfs("put", disk, tpl, "/Home/tpl.lua")

    spelldocs = os.path.join(work, "spelldocs.lua")

    with open(spelldocs, "w", encoding="utf-8") as f:
        f.write(SPELLDOCS)

    kfs("put", disk, spelldocs, "/Home/spelldocs.lua")

    # Word's file, made as the Mac's own test makes it.
    fixtures = scratch.directory("docx")
    subprocess.run([sys.executable, "-I", "tools/fixtures/docx/make.py", fixtures], check=True)
    kfs("put", disk, os.path.join(fixtures, "word.docx"), "/Home/word.docx")

    guest = with_disk(image, disk)
    failed = []
    checks = 0

    def check(ok, complaint):
        nonlocal checks
        checks += 1
        if not ok:
            failed.append(complaint)

    def said(text, since, seconds=30):
        deadline = time.monotonic() + seconds

        while time.monotonic() < deadline:
            at = guest.seen.find(text, since)

            if at >= 0 and "\n" in guest.seen[at + len(text):]:
                return guest.seen[at + len(text):].split("\n", 1)[0].strip()

            time.sleep(0.1)

        return None

    preview_said = None                 # the save's preview line, when it is reached
    try:
        guest.wait_for("kosmos> ", "reached a prompt")

        # A program, since `use` is a program's and not the prompt's.
        mark = len(guest.seen)
        guest.type("run /Home/mk.lua")

        if said("made:", mark) != "true":
            print("FAIL: the document was not made at the prompt:\n"
                  + guest.seen[mark:][-800:])
            return 1

        # ---- the window, and the page in it ----
        mark = len(guest.seen)
        guest.type("wm writer:/Home/t.write")
        opened = said("wm: window t.write - Kosmos Write at ", mark, 90)
        shown = said("writer: t.write, ", mark, 90)

        if opened is None or shown is None:
            print("FAIL: Write did not open t.write.\n--- the guest said ---\n"
                  + guest.seen[mark:][-1500:])
            return 1

        wx, wy, ww, wh = (int(v) for v in
                          re.match(r"(\d+),(\d+) (\d+)x(\d+)", opened).groups())
        m = re.match(r"(\d+) pages? at (\d+)%, page 1 at (\d+),(\d+) (\d+)x(\d+)",
                     shown)
        pages, percent, px_, py_, pw, ph = (int(v) for v in m.groups())

        check(pages == 1 and percent == 125 and pw == round(595.276 * 1.25),
              "Write did not show one A4 page at 125%%: %r" % shown)

        time.sleep(2)
        sw, sh, pixels = R.parse_ppm(guest.screendump())

        # `KEEP_SHOT=file.png` keeps the screen, to be looked at by a person.
        if os.environ.get("KEEP_SHOT"):
            with open(os.environ["KEEP_SHOT"], "wb") as f:
                f.write(png(sw, sh, pixels))
        left, top = wx + px_, wy + py_

        def rgb(x, y):
            i = 3 * (y * sw + x)
            return pixels[i], pixels[i + 1], pixels[i + 2]

        # The page's rows the window shows: it is taller than the view.
        visible = min(ph, wy + wh - top, sh - top)

        # White paper at its corners - the bottom ones where the window
        # stops showing it.
        corners = [rgb(left + 2, top + 2), rgb(left + pw - 3, top + 2),
                   rgb(left + 2, top + visible - 4),
                   rgb(left + pw - 3, top + visible - 4)]

        check(all(c == (255, 255, 255) for c in corners),
              "the page is not white paper at its corners: %r" % corners)
        # Ink is text: the caret - the drawing's accent, 0x2a55c9 - stands at
        # the title's start and is not.
        caret_colour = (0x2a, 0x55, 0xc9)
        screen = bands(pw, visible,
                       lambda x, y: (sum(rgb(left + x, top + y)) < 3 * 150
                                     and rgb(left + x, top + y) != caret_colour))

        check(len(screen) >= 6, "the page on the screen has %d lines of ink"
              % len(screen))

        # ---- zoom, by the bar's buttons: + and - are typed ----
        def click(x, y):
            guest.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.15)
            guest.mouse_button(False)
            time.sleep(0.3)

        # The dots' Zoom (`hig.md` 4.3, a value): its + steps once, from
        # 125% to 150%, with the menu open; its - steps back. The + is the
        # last thing on the row, 26 round and `MENU_PAD + 4` in from the
        # panel's edge, and the - 52 to the left of it.
        def zoom_step(more):
            mark = write_menu(guest, sw, sh, wx, wy, "dots")

            if mark is None:
                return None

            menu = re.search(r"Kosmos Write's menu, rows of \d+, (\d+) wide at (-?\d+),(-?\d+)",
                             guest.seen[mark:]) if said("Kosmos Write's menu, rows of ", mark, 10) else None
            row = _seen(guest, r"Kosmos Write's menu item Zoom at (\d+),(\d+)", mark)

            if menu is None or row is None:
                return None

            mw, mx = int(menu.group(1)), int(menu.group(2))
            x = mx + mw - 25 - (0 if more else 78)
            mark = len(guest.seen)
            press_screen(guest, sw, sh, x, int(row.group(2)))
            got = said("writer: t.write, ", mark, 20)
            guest.sendkey("esc")
            time.sleep(0.5)
            return got

        zoomed = zoom_step(True)
        check(zoomed is not None and " at 150%, " in zoomed
              and ("%dx" % round(595.276 * 1.5)) in zoomed,
              "the dots' Zoom + did not zoom to 150%%: %r" % zoomed)

        if zoomed:
            zoom_step(False)

        # ---- Export PDF ----
        mark = len(guest.seen)
        guest.sendkey("ctrl-e")
        save_here(guest, mark)
        exported = said("writer: exported ", mark, 60)
        check(exported is not None and exported.startswith("/Home/t.pdf, 1 pages"),
              "Control-E did not export the PDF: %r - the guest said:\n%s"
              % (exported, guest.seen[mark:][-600:]))

        # ---- the PDF opened in Kosmos's own PDF viewer, through the PDF
        # Kit's door: every glyph of its page drawn, no face missing ----
        # The desktop put away first, as `run_editor.py` does: typed lines
        # reach the shell only when it is at its prompt.
        mark = len(guest.seen)
        guest.proc.stdin.write(R.STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 20

        while time.monotonic() < deadline and R.PROMPT not in guest.seen[mark:]:
            guest._read_available()
            time.sleep(0.2)

        mark = len(guest.seen)
        guest.type("wm pdfview:/Home/t.pdf")
        viewed = said("pdfview: page 1 of 1, ", mark, 90)
        m = re.match(r"(\d+) glyphs, (\d+) faces missing", viewed or "")
        check(m is not None and int(m.group(1)) > 100 and m.group(2) == "0",
              "the PDF viewer did not draw the exported page: %r" % viewed)

        # ---- typing (W4b): a new document, by the keyboard and a click ----
        mark = len(guest.seen)
        guest.proc.stdin.write(R.STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 20

        while time.monotonic() < deadline and R.PROMPT not in guest.seen[mark:]:
            guest._read_available()
            time.sleep(0.2)

        mark = len(guest.seen)
        new_window_from = mark
        guest.type("wm writer")
        fresh = said("writer: Untitled, 1 page at 125%, page 1 at ", mark, 90)
        opened = said("wm: window Untitled - Kosmos Write at ", mark, 30)

        if fresh is None or opened is None:
            check(False, "Write did not open a new document: %r" % fresh)
        else:
            wx, wy = (int(v) for v in re.match(r"(\d+),(\d+)", opened).groups())
            fx, fy = (int(v) for v in re.match(r"(\d+),(\d+)", fresh).groups())
            time.sleep(1.5)

            def press(*names):
                for n in names:
                    guest.sendkey(n)
                    time.sleep(0.05)

            press(*letters("Hello wordl"), "backspace", "backspace", *letters("ld"))
            press("ret", *letters("Second line"))
            press("home", *letters("A "))
            press("ctrl-z", "ctrl-y")
            press("end", *(["shift-left"] * 4), *letters("text"))
            press("up", "end", *letters("!"))

            # A click left of the first line's text, inside the margin: the
            # caret at its start. The line's baseline is 25 mm and an ascent
            # down the page, about 103 pixels at 125%.
            time.sleep(0.5)
            guest.mouse_to(*R._to_tablet(wx + fx + 60, wy + fy + 98, sw, sh))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.15)
            guest.mouse_button(False)
            time.sleep(0.3)
            press(*letters("Yes "))

            # Formatting (W4c): "Hello world!" selected, made bold by
            # Control-B and italic by the panel, and its paragraph made a
            # Heading 1 from the style's list.
            press("shift-end", "ctrl-b")
            seen_from = new_window_from

            def control(key):
                m = re.search(r"writer: control %s at (\d+),(\d+) (\d+)x(\d+)" % key,
                              guest.seen[seen_from:])
                return tuple(int(v) for v in m.groups()) if m else None

            def press_at(x, y):
                guest.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
                time.sleep(0.3)
                guest.mouse_button(True)
                time.sleep(0.15)
                guest.mouse_button(False)
                time.sleep(0.4)

            marks = control("marks")
            style_box = control("style")

            if marks and style_box:
                # Italic is the second of four.
                press_at(marks[0] + 3 + (marks[2] - 6) * 3 // 8, marks[1] + marks[3] // 2)
                mark = len(guest.seen)
                press_at(style_box[0] + 30, style_box[1] + style_box[3] // 2)
                styles = re.search(r"writer: menu style at (\d+),(\d+) (\d+)x(\d+)",
                                   guest.seen[mark:])

                if styles:
                    sx, sy = int(styles.group(1)), int(styles.group(2))
                    press_at(sx + 40, sy + 4 + 2 * 30 + 15)      # Heading 1
            else:
                check(False, "the Format panel did not say where its controls are")

            # The Document panel and the tools (W4d): Add Page, Letter, the
            # header's words, the left margin, View.
            def tool(key):
                m = re.search(r"writer: tool %s at (\d+),(\d+) (\d+)x(\d+)" % key,
                              guest.seen[seen_from:])
                return tuple(int(v) for v in m.groups()) if m else None

            def last_report(since):
                return said("writer: Untitled, ", since, 15)

            add = tool("addpage")
            mark = len(guest.seen)

            if add:
                press_at(add[0] + add[2] // 2, add[1] + 20)

            pages = last_report(mark)
            check(pages is not None and pages.startswith("2 pages"),
                  "Page Break did not make a second page: %r" % pages)

            tabs = control("tabs")

            if tabs:
                press_at(tabs[0] + tabs[2] * 3 // 4, tabs[1] + tabs[3] // 2)

            paper = control("paper")
            mark = len(guest.seen)

            if paper:
                press_at(paper[0] + 30, paper[1] + paper[3] // 2)
                listed = re.search(r"writer: menu paper at (\d+),(\d+)", guest.seen[mark:])

                if listed:
                    mark = len(guest.seen)
                    press_at(int(listed.group(1)) + 40, int(listed.group(2)) + 4 + 30 + 15)

            letter = last_report(mark)
            check(letter is not None and (" %dx%d" % (round(612 * 1.25), round(792 * 1.25))) in letter,
                  "choosing Letter did not make the page 612 by 792 points: %r" % letter)

            words = control("header_text")
            left = control("margin_left")

            if words and left:
                press_at(words[0] + 20, words[1] + words[3] // 2)
                press(*letters("Header words"), "ret")
                plus = left[0] + left[2] - 12
                press_at(plus, left[1] + left[3] // 2)
                press_at(plus, left[1] + left[3] // 2)
            else:
                check(False, "the Document panel did not say where its controls are")

            # The Document panel's switches (W4e): facing pages, hyphenation,
            # ligatures off, and Spanish.
            for key in ("facing", "hyphenation", "ligatures"):
                box = control(key)

                if box:
                    press_at(box[0] + 8, box[1] + box[3] // 2)
                else:
                    check(False, "the Document panel did not say where %s is" % key)

            language = control("language")
            mark = len(guest.seen)

            if language:
                press_at(language[0] + 30, language[1] + language[3] // 2)
                listed = re.search(r"writer: menu language at (\d+),(\d+)", guest.seen[mark:])

                if listed:
                    press_at(int(listed.group(1)) + 40, int(listed.group(2)) + 4 + 30 + 15)

            # The page thumbnails, from the dots' View group.
            mark = write_menu(guest, sw, sh, wx, wy, "dots", "Page Thumbnails")

            check(mark is not None and said("writer: sidebar pages", mark, 10) is not None,
                  "the dots' Page Thumbnails did not show the page thumbnails")

            # A numbered list (W4e): at the document's end, Numbers from the
            # Layout part, two items, Return twice to leave it, and a line.
            press("ctrl-end", "ret")

            if tabs:
                press_at(tabs[0] + tabs[2] // 4, tabs[1] + tabs[3] // 2)

            parts = control("parts")

            if parts:
                press_at(parts[0] + parts[2] // 2, parts[1] + parts[3] // 2)

            lists = control("list")
            mark = len(guest.seen)

            if lists:
                press_at(lists[0] + 30, lists[1] + lists[3] // 2)
                listed = re.search(r"writer: menu list at (\d+),(\d+)", guest.seen[mark:])

                if listed:
                    press_at(int(listed.group(1)) + 40,
                             int(listed.group(2)) + 4 + 2 * 30 + 15)       # Numbers
            else:
                check(False, "the Layout part did not say where its list chooser is")

            press(*letters("Item one"), "ret", *letters("Item two"), "ret", "ret",
                  *letters("After"))

            # A picture (W5): Picture, the Open panel at /Home/Photos with
            # the one picture there chosen, Return, and a caption.
            media = tool("media")
            mark = len(guest.seen)

            if media:
                press_at(media[0] + media[2] // 2, media[1] + 20)

            # The Open panel (`panel.lua`): its first entry is chosen as it
            # opens, and its Open button - 96 by 24, 12 from the right and
            # 62 from the foot - opens it.
            chooser = said("wm: window Choose a picture at ", mark, 30)
            where = re.match(r"(\d+),(\d+) (\d+)x(\d+)", chooser or "")

            if where:
                cx, cy, cw, ch = (int(v) for v in where.groups())
                time.sleep(1.0)
                guest.mouse_to(*R._to_tablet(cx + cw - 12 - 48, cy + ch - 62 + 12, sw, sh))
                time.sleep(0.3)
                guest.mouse_button(True)
                time.sleep(0.15)
                guest.mouse_button(False)
                time.sleep(0.5)

            put_in = said("writer: picture ", mark, 30)
            check(put_in is not None and put_in.startswith("pictures/1.png, 160x100 px"),
                  "Picture did not put the picture in: %r" % put_in)
            press(*letters("A sea"))

            # A table (W5b): the Table tool, its cells typed into with Tab -
            # Shift-Tab back once, and a fourth row made by Tab in the last
            # cell - a column added from the Format panel's Table part, and
            # Return out of its last row onto the line after it.
            table_tool = tool("table")
            mark = len(guest.seen)

            if table_tool:
                press_at(table_tool[0] + table_tool[2] // 2, table_tool[1] + 20)

            made = said("writer: table 3 by 3 at paragraph ", mark, 30)
            check(made is not None, "the Table tool did not put a table in")

            for i, word in enumerate(["Planet", "Moons", "Kind", "Mars", "2", "rock",
                                      "Earth", "1", "rock", "Venus"]):
                if i:
                    press("tab")
                press(*letters(word))

            press("tab", "0", "shift-tab", "shift-1", "tab", "tab", *letters("rock"))
            columns = control("table_columns")
            mark = len(guest.seen)

            if columns:
                press_at(columns[0] + columns[2] - 12, columns[1] + columns[3] // 2)

            check(said("writer: table 4 by 4", mark, 15) is not None,
                  "the Table part's stepper did not add a column to the table "
                  "Tab had made four rows")
            press("ret", *letters("Done"))

            # A text box (W7a): the Text tool, two lines - Return breaks one
            # in a box - its fill chosen from the panel, Down out of it.
            text_tool = tool("textbox")
            mark = len(guest.seen)

            if text_tool:
                press_at(text_tool[0] + text_tool[2] // 2, text_tool[1] + 20)

            check(said("writer: text box at paragraph ", mark, 30) is not None,
                  "the Text tool did not put a text box in")
            press(*letters("Note"), "ret", *letters("two"))
            fill = control("box_fill")
            mark = len(guest.seen)

            if fill:
                press_at(fill[0] + 20, fill[1] + fill[3] // 2)
                listed = re.search(r"writer: menu fill at (\d+),(\d+)", guest.seen[mark:])

                if listed:
                    press_at(int(listed.group(1)) + 40, int(listed.group(2)) + 4 + 30 + 15)

            check(said("writer: text box 80 mm, bordered, #eef3fb", mark, 15) is not None,
                  "the Text box part did not fill the box with Mist")
            press("down", *letters("End"))

            # A shape (W7b): the Shape tool's picker, its Star - and
            # on the screen a star: the drawing's blue at its middle and the
            # paper at its box's corner, which a rectangle would have
            # covered. Then wider from the Shape part, and Down past it.
            mark = write_menu(guest, sw, sh, wx, wy, "shape", "Star")
            drawn = said("writer: shape star at paragraph ", mark, 30) if mark is not None else None
            box = re.search(r", (\d+)x(\d+) px at (-?\d+),(-?\d+)", drawn or "")
            check(box is not None, "the Shape tool did not put a star in: %r" % drawn)

            if box:
                bw, bh, bx, by = (int(v) for v in box.groups())
                time.sleep(1.0)
                sw2, sh2, shot = R.parse_ppm(guest.screendump())

                def on_screen(x, y):
                    i = 3 * ((wy + y) * sw2 + wx + x)
                    return shot[i], shot[i + 1], shot[i + 2]

                middle = on_screen(bx + bw // 2, by + bh // 2)
                corner = on_screen(bx + 3, by + 3)
                check(middle == (0x2a, 0x55, 0xc9) and corner == (0xff, 0xff, 0xff),
                      "the star on the screen is not blue at its middle on white paper "
                      "at its corner: %r and %r" % (middle, corner))

            wider = control("shape_width")
            mark = len(guest.seen)

            if wider:
                press_at(wider[0] + wider[2] - 12, wider[1] + wider[3] // 2)

            check(said("writer: shape star 45 by 30 mm, #2a55c9", mark, 15) is not None,
                  "the Shape part's stepper did not make the star wider")
            press("down", *letters("Fin"))

            # A chart (W7c): the Chart tool's picker, Column - on the screen
            # in both series' colours - its data shown from the panel, a
            # number typed over, Bar chosen, the data hidden, Down past it.
            mark = write_menu(guest, sw, sh, wx, wy, "chart", "Column")
            drawn = said("writer: chart column at paragraph ", mark, 30) if mark is not None else None
            box = re.search(r", (\d+)x(\d+) px at (-?\d+),(-?\d+)", drawn or "")
            check(box is not None, "the Chart tool did not put a chart in: %r" % drawn)

            if box:
                bw, bh, bx, by = (int(v) for v in box.groups())
                time.sleep(1.0)
                sw3, sh3, shot3 = R.parse_ppm(guest.screendump())
                inks = {}

                for yy in range(max(0, wy + by), min(sh3, wy + by + bh), 2):
                    for xx in range(max(0, wx + bx), min(sw3, wx + bx + bw), 2):
                        i = 3 * (yy * sw3 + xx)
                        key = (shot3[i], shot3[i + 1], shot3[i + 2])
                        inks[key] = inks.get(key, 0) + 1

                common = sorted(inks.items(), key=lambda kv: -kv[1])[:5]
                check(inks.get((0x2a, 0x55, 0xc9), 0) > 100 and inks.get((0xd3, 0x54, 0x00), 0) > 100,
                      "the chart on the screen is not columns in its two series' colours: "
                      "%r, the box's commonest %r" % (drawn, common))

            data = control("chart_data")
            mark = len(guest.seen)

            if data:
                press_at(data[0] + 8, data[1] + data[3] // 2)

            check(said("writer: chart data shown", mark, 15) is not None,
                  "Edit data did not show the chart's data")
            press("backspace", "backspace", *letters("40"))

            kinds = control("chart_kind")
            mark = len(guest.seen)

            if kinds:
                press_at(kinds[0] + 3 + (kinds[2] - 6) * 3 // 8, kinds[1] + kinds[3] // 2)

            check(said("writer: chart bar 70 mm, 4 categories, 2 series", mark, 15) is not None,
                  "the Chart part did not make the chart bars")

            if data:
                mark = len(guest.seen)
                press_at(data[0] + 8, data[1] + data[3] // 2)

            check(said("writer: chart data hidden", mark, 15) is not None,
                  "Edit data did not hide the chart's data again")
            press("down", *letters("Last"))

            # A comment (W7d): the word just typed selected, the Comment
            # tool, its words typed into the panel's field, Return.
            press("shift-home")
            comment_tool = tool("comment")
            mark = len(guest.seen)

            if comment_tool:
                press_at(comment_tool[0] + comment_tool[2] // 2, comment_tool[1] + 20)

            check(said('writer: comment 1 on "Last"', mark, 30) is not None,
                  "the Comment tool did not put a comment on the selected word")
            mark = len(guest.seen)
            press(*letters("Check this"), "ret")
            check(said('writer: comment 1 says "Check this"', mark, 15) is not None,
                  "the comment's words were not typed into its field")

            # The dots' Export, its Word Document: Word's DOCX (W6).
            mark = write_menu(guest, sw, sh, wx, wy, "dots", "Export", "Word Document\u2026")
            save_here(guest, mark or 0)
            docx_said = said("writer: exported /Home/Documents/Untitled.docx, ", mark, 30) \
                if mark is not None else None
            check(docx_said is not None and docx_said.startswith("16 paragraphs"),
                  "the dots' Export did not export Word's DOCX: %r" % docx_said)

            mark = len(guest.seen)
            press("ctrl-s")
            save_here(guest, mark)
            saved = said("writer: saved ", mark, 30)
            check(saved == "/Home/Documents/Untitled.write, 16 paragraphs",
                  "Control-S did not save the typed document: %r" % saved)
            # Its first page, drawn small into the file (O4), and what that
            # added to the save.
            preview_said = said("writer: preview ", mark, 10)
            # 180 wide and the page's shape: 233 high for Letter, which this
            # document is, 255 for A4.
            check(preview_said is not None
                  and re.match(r"180x(233|255), ", preview_said) is not None,
                  "the save drew no preview 180 wide in a page's shape: %r" % preview_said)
            print("  preview on save: %s" % preview_said)

            # **Find and replace** (`office.md` O2): Control-F, "Item" typed
            # - the list's two - Return to the next, Shift-Return back;
            # Control-Shift-H for the replacement, All, and none left.
            def fl(key):
                m = None
                for m in re.finditer(r"writer: find %s at (\d+),(\d+) (\d+)x(\d+)" % key,
                                     guest.seen[seen_from:]):
                    pass
                return tuple(int(v) for v in m.groups()) if m else None

            mark = len(guest.seen)
            press("ctrl-f")
            check(said("writer: find bar open", mark, 15) is not None,
                  "Control-F did not open the find bar")
            typed = len(guest.seen)
            press(*letters("Ite"))
            # Each letter looked for before the next is pressed: under TCG
            # the window answers behind the keys, and the answer to "Ite"
            # would be read as the answer to "m".
            # Three answers at least, and then a second with none: the bar's
            # own search on opening may be among the three.
            deadline = time.monotonic() + 15
            last, quiet = -1, time.monotonic()

            while time.monotonic() < deadline:
                guest._read_available()
                n = guest.seen[typed:].count("writer: found ")

                if n != last:
                    last, quiet = n, time.monotonic()
                elif n >= 3 and time.monotonic() - quiet > 1.0:
                    break

                time.sleep(0.1)

            mark = len(guest.seen)
            press("m")
            check(said("writer: found ", mark, 15) == "2",
                  "\"Item\" was not found twice: %r" % said("writer: found ", mark, 1))
            mark = len(guest.seen)
            press("ret")
            check(said("writer: match ", mark, 15) == "2 of 2", "Return did not go to the second match: %s"
                  % "\n".join(re.findall(r"writer: (?:match|found|find).*", guest.seen[mark - 2000:])))
            mark = len(guest.seen)
            press("shift-ret")
            check(said("writer: match ", mark, 15) == "1 of 2", "Shift-Return did not go back to the first")

            mark = len(guest.seen)
            press("ctrl-shift-h")
            check(said("writer: find bar open", mark, 15) == ", with replace",
                  "Control-Shift-H did not open the replacement")
            said("writer: find all at ", mark, 10)
            press("tab", *letters("Entry"))
            all_box = fl("all")
            mark = len(guest.seen)
            if all_box:
                press_at(all_box[0] + all_box[2] // 2, all_box[1] + all_box[3] // 2)
            check(said("writer: replaced ", mark, 15) == "2",
                  "All did not replace the two: %r" % said("writer: replaced ", mark, 1))
            check(said("writer: found ", mark, 15) == "0", "Item was still found after All")
            mark = len(guest.seen)
            press("esc")
            check(said("writer: find bar closed", mark, 15) is not None, "Escape did not close the find bar")

            # **Words counted, and Control-Backspace takes one** (R1).
            counts = re.findall(r"writer: (\d+) words?, \d+ characters\r?\n", guest.seen[seen_from:])
            mark = len(guest.seen)
            press("ctrl-end", "ctrl-backspace")
            now = re.search(r"writer: (\d+) words?, \d+ characters\r?\n", guest.seen[mark:]) \
                if said(" characters", mark, 15) is not None else None
            check(counts and now and int(now.group(1)) == int(counts[-1]) - 1,
                  "Control-Backspace at the end did not take one word: %s then %s"
                  % (counts[-1:] or "nothing counted", now.group(1) if now else "nothing"))
            press("ctrl-z")

            # **A double press chooses the word, a triple the paragraph.**
            def quick(n):
                for _ in range(n):
                    guest.mouse_button(True)
                    time.sleep(0.04)
                    guest.mouse_button(False)
                    time.sleep(0.05)

            guest.mouse_to(*R._to_tablet(wx + fx + 120, wy + fy + 98, sw, sh))
            time.sleep(0.6)
            mark = len(guest.seen)
            quick(2)
            check(said("writer: pressed 2 times, ", mark, 15) is not None,
                  "a double press did not choose the word")
            time.sleep(1.0)
            mark = len(guest.seen)
            quick(3)
            check(said("writer: pressed 3 times", mark, 15) is not None,
                  "a triple press did not choose the paragraph")
            press("ctrl-end")

            # **Recent documents**: the dots' Open Recent lists the one
            # document opened before this, as a submenu of one item.
            mark = write_menu(guest, sw, sh, wx, wy, "dots", "Open Recent")
            time.sleep(0.5)
            offered = set(re.findall(r"Kosmos Write's menu item (.+?) at \d+,\d+",
                                     guest.seen[mark:])) if mark is not None else set()
            check(len(offered) == 1 and "No Recent Documents" not in offered,
                  "the dots' Open Recent did not offer one recent document: %r" % offered)
            press("esc")
            time.sleep(0.5)
            press("esc")
            time.sleep(0.5)

            # **Resized, as the browser is** (Diego, 5 October: "I need to be
            # able to resizse the window like we do with the browsser"): the
            # grip, the window's bottom right corner, dragged 300 left and
            # 100 up - Write takes 900x700 and lays its tools out to it, the
            # dots ending as far in from the new right edge as they did from
            # the old one.
            mark = len(guest.seen)
            gx, gy = wx + 1200 - 6, wy + 800 - 6
            guest.mouse_to(*R._to_tablet(gx, gy, sw, sh))
            time.sleep(0.4)
            guest.mouse_button(True)
            time.sleep(0.3)

            for step in range(1, 6):
                guest.mouse_to(*R._to_tablet(gx - 60 * step, gy - 20 * step, sw, sh))
                time.sleep(0.15)

            guest.mouse_button(False)
            resized = said("writer: resized to ", mark, 30)
            opened_dots = re.findall(r"writer: tool dots at (\d+),\d+ (\d+)x", guest.seen)
            inset = 1200 - int(opened_dots[0][0]) - int(opened_dots[0][1]) if opened_dots else None
            check(resized == "900x700, the dots ending %s in from the right" % inset,
                  "the grip dragged 300 left and 100 up did not resize Write to "
                  "900x700 with its tools laid out to it: %r (the dots opened %s in)"
                  % (resized, inset))

            time.sleep(1)

            if os.environ.get("KEEP_TYPED"):
                tw, th, typed_px = R.parse_ppm(guest.screendump())

                with open(os.environ["KEEP_TYPED"], "wb") as f:
                    f.write(png(tw, th, typed_px))

        # ---- names with spaces (18.414): at the prompt, then from Tracker ----
        mark = len(guest.seen)
        guest.proc.stdin.write(R.STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 20

        while time.monotonic() < deadline and R.PROMPT not in guest.seen[mark:]:
            guest._read_available()
            time.sleep(0.2)

        # Typed as a person types them: quoted where a path has a space, and
        # a path without one exactly as before.
        def prompt(line, until, seconds=30):
            mark = len(guest.seen)
            guest.type(line)
            deadline = time.monotonic() + seconds

            while time.monotonic() < deadline and not re.search(until, guest.seen[mark:]):
                guest._read_available()
                time.sleep(0.1)

            return guest.seen[mark:]

        heard = prompt('ls "/Home/My Pictures"', r"sea photo\.png|ls:")
        check("sea photo.png" in heard,
              "`ls \"/Home/My Pictures\"` did not list sea photo.png: %r" % heard[-300:])
        heard = prompt('cp "/Home/My Pictures/sea photo.png" "/Temporary/a copy.png"',
                       r"kosmos> ")
        heard = prompt("ls /Temporary", r"a copy\.png|kosmos> ")
        check("a copy.png" in heard,
              "`cp` with a quoted source and destination made no "
              "/Temporary/a copy.png: %r" % heard[-300:])
        heard = prompt('cd "/Home/My Pictures"', r"\n/Home/My Pictures|cd:")
        check("\n/Home/My Pictures" in heard or heard.startswith("/Home/My Pictures"),
              "`cd \"/Home/My Pictures\"` did not go there: %r" % heard[-300:])
        prompt("cd /", r"kosmos> ")

        mark = len(guest.seen)
        guest.type("wm /Home/opens.lua")
        photo = said("photo: showing ", mark, 90)
        write = said("writer: opened ", mark, 90)
        made = guest.seen[mark:]

        for step in ("mkdir", "write", "rename", "mkdir2", "rename2", "delete"):
            check("spaces: %s ok" % step in made,
                  "a name with spaces: %s did not work: %r"
                  % (step, re.findall(r"spaces: .*", made)))

        check("spaces: listed [sea note.write] [sea photo.png]" in made,
              "the folders with spaces did not list their files whole: %r"
              % re.findall(r"spaces: listed.*", made))
        check("spaces: gone true" in made, "a folder with spaces was not deleted")
        check(photo is not None and photo.startswith("/Home/My Pictures/sea photo.png, 160 "),
              "Photo, opened as Tracker opens a file, was not handed the whole "
              "path /Home/My Pictures/sea photo.png: %r\n%s"
              % (photo, "\n".join(re.findall(r"spaces: opening.*", made))))
        check(write == "/Home/My Documents/sea note.write, read",
              "Write, opened as Tracker opens a file, was not handed the whole "
              "path /Home/My Documents/sea note.write: %r" % write)
        print("  spaces: Photo showed %r, Write opened %r" % (photo, write))

        # ---- previews and templates (O4) ----
        mark = len(guest.seen)
        guest.proc.stdin.write(R.STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 20

        while time.monotonic() < deadline and R.PROMPT not in guest.seen[mark:]:
            guest._read_available()
            time.sleep(0.2)

        mark = len(guest.seen)
        guest.type("run /Home/tpl.lua")
        listed = said("tpl: listed ", mark, 60)
        heard = guest.seen[mark:]
        got = re.search(r"tpl: preview (\d+) bytes, (\d+)x(\d+)", heard)

        check(got is not None and preview_said is not None
              and preview_said.startswith("%sx%s, " % got.group(2, 3)),
              "docfile.preview did not read back the saved document's preview, the size drawn "
              "preview: %r" % re.findall(r"tpl: preview.*", heard))
        check("tpl: none in Letter true" in heard,
              "a system template carries a preview, or none was asked: %r"
              % re.findall(r"tpl: none.*", heard))
        check("tpl: copied true" in heard, "the document was not saved into /Home/Templates/write")
        check(listed == "Blank, CV, Essay, Letter, Report, Mine*.",
              "templates.list(\"write\") is not the system's five and one's own: %r" % listed)

        # The dots' New from Template, in a new window: the chooser lists the
        # six, Letter chosen and Create pressed.
        def tap(x, y):
            guest.mouse_to(*R._to_tablet(x, y, sw, sh))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.15)
            guest.mouse_button(False)
            time.sleep(0.3)

        def box(line):
            m = re.match(r"(\d+),(\d+)", line or "")
            return (int(m.group(1)), int(m.group(2))) if m else None

        mark = len(guest.seen)
        guest.type("wm writer")
        at = box(said("wm: window Untitled - Kosmos Write at ", mark, 90))
        dots_at = box(said("writer: tool dots at ", mark, 30))
        chooser = None

        if at and dots_at:
            time.sleep(1.5)
            mark = len(guest.seen)
            chose_at = write_menu(guest, sw, sh, at[0], at[1], "dots", "New from Template\u2026")

            if chose_at is not None:
                chooser = box(said("wm: window New from Template at ", mark, 30))

        choices = said("templates: write, ", mark, 30) if chooser else None
        check(choices == "6 to choose - Blank, CV, Essay, Letter, Report, Mine",
              "New from Template's chooser did not list the five and one's own: %r\n%s"
              % (choices, guest.seen[mark:][-1200:]))
        previews = said("templates: 6 previews, ", mark, 60) if chooser else None
        check(previews == "1 from the file, 5 drawn here, 0 none",
              "the chooser did not show a preview for each: %r" % previews)

        # Where each one is, in the window: "Blank at x,y; CV at x,y; ...".
        rest = said("templates: Blank at ", mark, 5) if chooser else None
        places = dict(re.findall(r"(\w+) at (\d+,\d+)", "Blank at " + (rest or "")))
        letter = box(places.get("Letter"))
        create = box(said("templates: Create at ", mark, 5))
        made = None

        if chooser and letter and create:
            from_mark = len(guest.seen)
            tap(chooser[0] + letter[0], chooser[1] + letter[1])
            tap(chooser[0] + create[0], chooser[1] + create[1])
            chose = said("templates: chose ", from_mark, 15)
            check(chose == "Letter, /Kosmos/Templates/write/Letter.write",
                  "Letter clicked and Create pressed did not choose it: %r" % chose)
            made = said("writer: from template /Kosmos/Templates/write/Letter.write, ",
                        from_mark, 90)
            untitled = said("writer: Untitled, 1 page at 125%", from_mark, 60)
            check(untitled is not None,
                  "the copy of Letter did not open as an untitled document of one page")

        check(made == '10 paragraphs, "Your Name"',
              "Letter did not open as a copy with its text: %r" % made)
        print("  templates: %s; Letter opened as %r" % (choices, made))

        # ---- spelling as it is typed (`docs/office.md` O3) ----
        checks_spelling(guest, check, sw, sh)

        # ---- the PDF, off the disk ----
        guest.close()
        pdf = os.path.join(work, "t.pdf")
        kfs("get", disk, "/Home/t.pdf", pdf)

        with open(pdf, "rb") as f:
            data = f.read()

        check(data.startswith(b"%PDF-1.4") and str(len(data)) in (exported or ""),
              "the PDF on the disk is %d bytes and the window said %r"
              % (len(data), exported))

        # The typed document, read here: what the keys and the click meant.
        typed_file = os.path.join(work, "typed.write")

        try:
            kfs("get", disk, "/Home/Documents/Untitled.write", typed_file)

            with zipfile.ZipFile(typed_file) as z:
                text = z.read("document").decode("utf-8")

            got = re.findall(r'text = "([^"]*)"', text)

            with zipfile.ZipFile(typed_file) as z:
                kept = z.read("pictures/1.png") if "pictures/1.png" in z.namelist() else None
                shown = z.read("preview.png") if "preview.png" in z.namelist() else b""

            # Its preview, read here as a PNG: 180 wide, the page's shape.
            check(shown[:8] == b"\x89PNG\r\n\x1a\n"
                  and struct.unpack(">II", shown[16:24]) in ((180, 233), (180, 255)),
                  "the .write file holds no preview.png 180 wide in a page's shape")

            check(kept == sea_bytes and 'name = "pictures/1.png"' in text,
                  "the .write file does not hold the picture as it came, or its paragraph")
            hello = re.search(r'\{[^{}]*text = "Hello world!"[^{}]*\}', text)
            check("columns = 4" in text and "header = true" in text,
                  "the table in the file is not four columns with a header row")
            check(re.search(r'box = \{[^{}]*fill = "#eef3fb"', text) is not None,
                  "the text box in the file is not filled with Mist")
            check(re.search(r'shape = \{[^{}]*kind = "star"[^{}]*width_mm = 45', text) is not None,
                  "the star in the file is not 45 mm wide")
            check(re.search(r'chart = \{[^{}]*kind = "bar"', text) is not None,
                  "the chart in the file is not bars")
            check(re.search(r'\{[^{}]*id = 1,[^{}]*text = "Check this"', text) is not None
                  and re.search(r'\{[^{}]*comment = 1,[^{}]*text = "Last"', text) is not None,
                  "the comment and the word it is about are not in the file")

            # Word's DOCX, read here: the table as Word's, its new column.
            word_file = os.path.join(work, "typed.docx")
            kfs("get", disk, "/Home/Documents/Untitled.docx", word_file)

            with zipfile.ZipFile(word_file) as z:
                word = z.read("word/document.xml").decode("utf-8")

            check(word.count("<w:tbl>") == 2 and word.count("<w:gridCol ") == 5
                  and 'r:id="rIdChart1"' in word and '<w:commentRangeStart w:id="1"/>' in word
                  and word.count("<w:tr>") == 5
                  and "Venus!" in word and "<w:tblHeader/>" in word,
                  "the DOCX does not hold the table, four by four with its header")
            heading = re.search(r'style = "Heading 1"', text)
        except (R.Failure, OSError, KeyError, zipfile.BadZipFile) as e:
            got, hello, heading = ["could not be read: %s" % e], None, None

        # The body's words, in order.
        check(got == ["Yes ", "Hello world!", "A Second text", "Item one",
                      "Item two", "After", "A sea", "Planet", "Moons", "Kind",
                      "Mars", "2", "rock", "Earth", "1", "rock", "Venus!", "0",
                      "rock", "Done", "Note\\ntwo", "End", "Fin",
                      "2025", "2026", "Spring", "40", "18", "Summer", "20", "26",
                      "Autumn", "15", "21", "Winter", "9", "14", "Last", "Check this"],
              "the typed document holds %r, not what the keys meant" % got)
        check(text.count('name = "Letter"') == 1 and 'middle = "Header words"' in text
              and re.search(r"left = 27[,\n]", text) is not None
              and "page_break_before = true" in text,
              "the Document panel's paper, header words and margin, and Add "
              "Page's break, are not in the file")
        check("facing = true" in text and "hyphenation = true" in text
              and "ligatures = false" in text and 'language = "es"' in text,
              "the Document panel's switches and language are not in the file")
        check(text.count('list = "number"') == 2,
              "the two items are not a numbered list in the file, and the "
              "line after them out of it: %d" % text.count('list = "number"'))
        check(hello is not None and 'weight = "Bold"' in hello.group(0)
              and "italic = true" in hello.group(0) and heading is not None,
              "the Format panel did not make the words bold and italic and "
              "the paragraph a Heading 1: %r" % (hello.group(0) if hello else text[:400]))

        picture = os.path.join(work, "t.bmp")

        # ---- macOS draws the PDF at the window's size, and the lines are
        # held to each other ----
        done = subprocess.run(["sips", "-s", "format", "bmp",
                               "--resampleHeightWidth", str(ph), str(pw), pdf,
                               "--out", picture], capture_output=True, text=True)

        if done.returncode != 0:
            failed.append("macOS would not render the exported PDF: "
                          + done.stdout + done.stderr)
            raise R.Failure("no picture")

        with open(picture, "rb") as f:
            bmp = f.read()

        offset = struct.unpack("<I", bmp[10:14])[0]
        bw, bh = struct.unpack("<ii", bmp[18:26])
        rows_down = bh < 0
        bh = abs(bh)

        def alpha(x, y):
            row = y if rows_down else bh - 1 - y
            return bmp[offset + 4 * (row * bw + x) + 3]

        paper = bands(bw, min(bh, visible), lambda x, y: alpha(x, y) > 110)

        check(bw == pw and bh == ph, "macOS drew the page %dx%d, not %dx%d"
              % (bw, bh, pw, ph))

        if len(paper) != len(screen):
            check(False, "the screen shows %d lines and the PDF %d:\n  screen %r"
                  "\n  paper  %r" % (len(screen), len(paper), screen, paper))
        else:
            worst = 0

            for a, b in zip(screen, paper):
                worst = max(worst, *(abs(p - q) for p, q in zip(a, b)))

            check(worst <= 3, "a line on the screen is %d pixels from the "
                  "PDF's:\n  screen %r\n  paper  %r" % (worst, screen, paper))

        print("  %d lines on the screen, each within %s pixels of the PDF's"
              % (len(screen), "a few" if failed else "3"))

    except R.Failure as e:
        failed.append(str(e))
    finally:
        guest.close()

    if failed:
        print("FAIL: %d of %d checks on Kosmos Write's window:\n  %s"
              % (len(failed), max(checks, len(failed)), "\n  ".join(failed)))
        return 1

    print("PASS: %d checks on Kosmos Write's window (the page on the screen "
          "is the PDF's, line by line)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

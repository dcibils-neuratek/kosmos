#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Two editors, typed at through a keyboard (`roadmap.md` 6n steps 0 and 1,
and 6zs).

Booted, and then every key pressed with QEMU's own keyboard - `sendkey`,
which goes through the virtio keyboard on one board and the PS/2 controller
on the other - so what is checked is the whole path a key takes: the driver,
the board's sequence with its modifiers, the window manager, the kit's
decoder, and the editor doing what the key means over
`/Kosmos/Libraries/textbuf.lua`.

**Twice, into two editors that are not the same code**: Text Editor's page
(`docview.lua` - a proportional face, rows that wrap, a caret between
characters) and the IDE's (`ui.editor`, monospace by construction). They
share the buffer and nothing on top of it, and this was the only suite that
typed at `ui.editor` - through Editor, until Editor became Text Editor.

Each file is written by keys alone and saved with Control-S, then read back
at the prompt, and it has to be exactly what the keys meant:

  hello world      typed
  shift-left x5    selects "world"; typing "there" replaces it
  ctrl-z x2        undoes the typing, then the replacement: "world" back
  end, !           the end of the line, and a mark: "hello world!"
  home, ctrl-right, delete, ctrl-z
                   Home, a word right, the space deleted and put back
  pgup, pgdn       which typed a "~" each until 26 September; nothing now
  end, ret, second, ctrl-shift-left, backspace, end
                   a new line, a word selected by words and taken back -
                   and End after it, since typing over a selection that
                   Backspace had left would hide a Backspace that did
                   nothing: until 28 September it did, and nothing noticed
  two, ctrl-z, ctrl-y
                   typed, undone, redone

  hello world!
  two

Usage: run_editor.py IMAGE
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                   # noqa: E402

WANT = "hello world!\ntwo\n"

# **And Markdown as it is written** (`roadmap.md` 6zs step 2), into a new
# `.md`: an item ticked with Control-Return, Return starting the next item
# with an open box, Return on that empty item ending the list, and Control-B
# with nothing selected putting the caret between two pairs of stars - and
# Control-I between one, which a window took for Tab.
# Characters of two and three bytes over the same line in plain letters, a
# comment after each, and ten bars to measure a column by. The caret is on
# the empty first line.
WIDE = '\ns = "\u00f1\u00d7\u20ac" -- end\ns = "aaa" -- end\n-- ||||||||||\n'
WANT_WIDE = '\ns = "\u00d7\u20ac" -- z\ns = "aaa" -- end\n-- ||||||||||\n'


def ten_bars(data, sw, box):
    """The left edge of the first of ten bars at one pitch, the pitch, and the
    bars' middle; three None without them."""
    left, top, right, bottom = box

    for y in range(top, bottom):
        row = [data[(y * sw + x) * 3:(y * sw + x) * 3 + 3] for x in range(left, right)]
        ground = max(set(row), key=row.count)
        edges = [left + i for i in range(1, len(row))
                 if row[i] != ground and row[i - 1] == ground]
        last = edges[-10:]

        if len(last) == 10 and len({b - a for a, b in zip(last, last[1:])}) == 1:
            x, down = last[0], y

            while down < bottom and data[(down * sw + x) * 3:(down * sw + x) * 3 + 3] != ground:
                down += 1

            return x, last[1] - x, (y + down) / 2

    return None, None, None


WANT_MD = "- [x] one\n- [ ] two\nend**b** *i*\n"


def letters(text):
    """QEMU's names for typing `text`."""
    names = []

    for ch in text:
        if ch == " ":
            names.append("spc")
        elif ch == "!":
            names.append("shift-1")
        elif ch.isupper():
            names.append("shift-" + ch.lower())
        else:
            names.append(ch)

    return names


def main():
    image = sys.argv[1]
    guest = R.Guest(image, 120)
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

    def press(*names):
        for name in names:
            guest.sendkey(name)

    def keys_into(since, title_line, saved_line):
        """The keys, into the editor that said `title_line`; what its save said."""
        if said(title_line, since, 90) is None:
            return None

        time.sleep(1.5)

        press(*letters("hello world"))
        press(*["shift-left"] * 5)
        press(*letters("there"))
        press("ctrl-z", "ctrl-z")
        press("end", *letters("!"))
        press("home", "ctrl-right", "delete", "ctrl-z")
        press("pgup", "pgdn")
        press("end", "ret", *letters("second"))
        press("ctrl-shift-left", "backspace", "end")
        press(*letters("two"))
        press("ctrl-z", "ctrl-y")

        mark = len(guest.seen)
        press("ctrl-s")
        return said(saved_line, mark, 20)

    def to_the_prompt():
        """The desktop away, and the shell back."""
        mark = len(guest.seen)
        guest.proc.stdin.write(R.STOP_DESKTOP)
        guest.proc.stdin.flush()
        deadline = time.monotonic() + 20

        while time.monotonic() < deadline and R.PROMPT not in guest.seen[mark:]:
            guest._read_available()
            time.sleep(0.2)

    def read_back(path):
        """The file, as hex, so a stray byte cannot hide in what a terminal shows."""
        mark = len(guest.seen)
        guest.type('local b, t = fs.read("%s") or "", {} '
                   'for c in b:gmatch(".") do t[#t + 1] = ("%%02x"):format(c:byte()) end '
                   'print("file" .. "-hex:" .. table.concat(t, " "))' % path)
        hexes = said("file-hex:", mark, 20)

        if hexes is None:
            return None

        return bytes(int(h, 16) for h in hexes.split()).decode("utf-8", "replace")

    try:
        guest.wait_for("kosmos> ", "reached a prompt")

        # Text Editor's page.
        mark = len(guest.seen)
        guest.type("wm texteditor:/Temporary/keys.txt")
        saved = keys_into(mark, "wm: window keys.txt - Text Editor at ",
                          "texteditor: saved ")

        if saved is None and "Text Editor at" not in guest.seen[mark:]:
            print("FAIL: Text Editor never opened its window.\n--- the guest said ---\n"
                  + guest.seen[mark:][-1500:])
            return 1

        check(saved == "2 lines to /Temporary/keys.txt",
              "Control-S in Text Editor did not save two lines: %r" % saved)

        # **Closing with changes asks** (`docs/release1.md` R1-8): Super+Q
        # on an edited page puts up Save, Don't Save, Cancel; the desktop's
        # one second is held while it is read; Cancel keeps the window and
        # what was typed; Don't Save closes it and the file is as saved.
        if saved is not None:
            asking_held = cancel_kept = dropped = False
            opened = guest.seen.rfind("wm: window keys.txt - Text Editor at ")
            at = said("wm: window keys.txt - Text Editor at ", opened, 5) or ""
            m = re.match(r"(\d+),(\d+)", at)
            sw, sh, _ = R.parse_ppm(guest.screendump())

            def chord(*names):
                # The keys typed before it go through the monitor and the
                # chord through QMP: a moment, so they arrive in order.
                time.sleep(0.8)
                for down, order in ((True, names), (False, tuple(reversed(names)))):
                    guest._qmp("input-send-event", {"events": [
                        {"type": "key", "data": {"down": down,
                                                 "key": {"type": "qcode", "data": n}}}
                        for n in order]})
                    time.sleep(0.25)

            def click(x, y):
                guest.mouse_to(*R._to_tablet(wx + x, wy + y, sw, sh))
                time.sleep(0.3)
                guest.mouse_button(True)
                time.sleep(0.15)
                guest.mouse_button(False)
                time.sleep(0.5)

            def asked(mark):
                got = said("ui: asking to save keys.txt; ", mark, 15)
                p = [int(v) for v in re.findall(r"\d+", got or "")]
                return p if len(p) == 6 else None

            if m:
                wx, wy = int(m.group(1)), int(m.group(2))
                press(*letters("x"))
                mark = len(guest.seen)
                chord("meta_l", "q")
                p = asked(mark)
                asking_held = p is not None
                time.sleep(2.5)
                asking_held = asking_held and "was not responding" not in guest.seen[mark:] \
                    and "wm: closed keys.txt" not in guest.seen[mark:]

                if p:
                    click(p[2], p[3])                    # Cancel
                    press("backspace")
                    mark = len(guest.seen)
                    press("ctrl-s")
                    cancel_kept = said("texteditor: saved ", mark, 15) == \
                        "2 lines to /Temporary/keys.txt"

                    # Saved now: Super+Q closes without asking a thing.
                    press(*letters("z"))
                    mark = len(guest.seen)
                    chord("meta_l", "q")
                    p = asked(mark)

                    if p:
                        click(p[4], p[5])                # Don't Save
                        dropped = said("wm: closed keys.txt", mark, 15) is not None

            check(asking_held, "Super+Q on an edited page did not ask, or the desktop "
                  "took the window while it asked:\n" + guest.seen[opened:][-1200:])
            check(cancel_kept, "Cancel did not keep the window and its page")
            check(dropped, "Don't Save did not close the window:\n"
                  + guest.seen[opened:][-1500:])

        to_the_prompt()

        # Markdown, in Text Editor again: a new `.md`.
        mark = len(guest.seen)
        guest.type("wm texteditor:/Temporary/list.md")

        if said("wm: window list.md - Text Editor at ", mark, 90) is None:
            check(False, "Text Editor did not open list.md")
        else:
            time.sleep(1.5)
            press("minus", "spc", "bracket_left", "spc", "bracket_right", "spc",
                  *letters("one"))
            press("ctrl-ret", "end", "ret", *letters("two"), "ret", "ret")
            press(*letters("end"), "ctrl-b", "b", "end", "spc", "ctrl-i", "i")
            mark = len(guest.seen)
            press("ctrl-s")
            saved = said("texteditor: saved ", mark, 20)
            check(saved == "3 lines to /Temporary/list.md",
                  "Control-S did not save the Markdown's three lines: %r" % saved)

        to_the_prompt()

        # Spelling and a link: "statoin" is a link's words and has the one wave,
        # `wierd` is code. The right button offers a word, and Control and a
        # click opens the file named beside this one.
        guest.type('fs.write("/Temporary/other.md", "Here.\\n") '
                   'fs.write("/Temporary/link.md", "The [statoin](other.md) and `wierd` code.\\n")')
        time.sleep(1)
        mark = len(guest.seen)
        guest.type("wm texteditor:/Temporary/link.md")
        at = re.match(r"(\d+),(\d+)", said("wm: window link.md - Text Editor at ", mark, 90) or "")
        check(at is not None, "Text Editor did not open link.md")

        if at:
            time.sleep(2.5)
            sw, sh, data = R.parse_ppm(guest.screendump())
            left, top = int(at.group(1)), int(at.group(2))
            red = [(x, y) for y in range(top + 46, min(sh, top + 200)) for x in range(left, min(sw, left + 740))
                   if data[(y * sw + x) * 3] > 200 and data[(y * sw + x) * 3 + 1] < 90
                   and data[(y * sw + x) * 3 + 2] < 90]
            if os.environ.get("EDITOR_SHOT"):
                R.write_png(os.environ["EDITOR_SHOT"] + "-wave.png", guest.screendump())
            check(len(red) > 20, "no wave under a misspelled word")

            if red:
                x0, x1 = min(x for x, _ in red), max(x for x, _ in red)
                y = min(y for _, y in red) - 6
                check(x1 - x0 < 90, "the waves reach from %d to %d: code is marked too" % (x0, x1))
                guest.mouse_to(*R._to_tablet((x0 + x1) // 2, y, sw, sh))
                time.sleep(0.4)
                mark = len(guest.seen)
                guest.mouse_button(True, "right")
                time.sleep(0.2)
                guest.mouse_button(False, "right")
                offers = said("texteditor: statoin in en-US could be ", mark, 15)
                check(offers is not None and "station" in offers, "the menu offers %r" % offers)
                time.sleep(1)
                if os.environ.get("EDITOR_SHOT"):
                    R.write_png(os.environ["EDITOR_SHOT"] + "-menu.png", guest.screendump())
                press("esc")
                time.sleep(0.8)

                def control(down):
                    guest._qmp("input-send-event", {"events": [
                        {"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": "ctrl"}}}]})
                    time.sleep(0.3)

                mark = len(guest.seen)
                control(True)
                guest.mouse_button(True)
                time.sleep(0.2)
                guest.mouse_button(False)
                time.sleep(0.3)
                control(False)
                check(said("wm: window other.md - Text Editor at ", mark, 20) is not None,
                      "Control and a click did not open the link's file:\n" + guest.seen[mark:][-800:])

        to_the_prompt()

        # The IDE's editor, over a file in a folder of its own.
        # The file made first: the IDE takes a path that is not there for a
        # project folder to open, not a file to write.
        guest.type('fs.send("/Temporary/ide", { type = "mkdir" }) '
                   'fs.write("/Temporary/ide/keys.txt", "")')
        time.sleep(1)
        mark = len(guest.seen)
        guest.type("wm ide:/Temporary/ide/keys.txt")
        saved = keys_into(mark, "ide: editor at ", "ide: saved ")
        check(saved == "keys.txt, 2 lines",
              "Control-S in the IDE did not save two lines: %r\n%s"
              % (saved, guest.seen[mark:][-800:]))
        to_the_prompt()

        # The IDE again, over characters of several bytes: what follows them
        # is drawn where it is after plain letters, a double click takes the
        # word under it, and Delete takes one whole.
        lua = "".join("\\%03d" % b for b in WIDE.encode())
        guest.type('fs.write("/Temporary/ide/wide.lua", "%s")' % lua)
        time.sleep(1)
        mark = len(guest.seen)
        guest.type("wm ide:/Temporary/ide/wide.lua")
        place = re.match(r"(\d+),(\d+) (\d+)x(\d+)", said("ide: editor at ", mark, 90) or "")
        frame = re.search(r"wm: window [^\n]* at (\d+),(\d+)", guest.seen[mark:])
        check(place is not None and frame is not None, "the IDE did not open wide.lua")

        if place and frame:
            time.sleep(2.5)
            picture = guest.screendump()
            sw, sh, data = R.parse_ppm(picture)
            if os.environ.get("EDITOR_SHOT"):
                R.write_png(os.environ["EDITOR_SHOT"] + "-wide.png", picture)
            ex, ey, ew, eh = map(int, place.groups())
            ex, ey = ex + int(frame.group(1)), ey + int(frame.group(2))
            bar, pitch, middle = ten_bars(data, sw, (ex, ey, min(sw, ex + ew - 30),
                                                     min(sh, ey + eh)))
            check(bar is not None, "the ten bars are not in the picture")

        if place and frame and bar:
            # The bars begin in column 4 of line 4; the text 2 pixels down.
            line = round((middle - ey - 2) / 3.5)
            left = bar - 3 * pitch - pitch // 2

            def after_the_string(row):
                top = ey + 2 + (row - 1) * line
                x = left + 9 * pitch + pitch // 2
                return [data[(y * sw + x) * 3:(y * sw + x + 8 * pitch) * 3]
                        for y in range(top, top + line)]

            check(len({px for r in after_the_string(3) for px in r}) > 3
                  and after_the_string(2) == after_the_string(3),
                  "the comment after characters of several bytes is not drawn where it is "
                  "after plain letters")

            guest.mouse_to(*R._to_tablet(left + 14 * pitch + pitch, ey + 2 + line + line // 2, sw, sh))
            time.sleep(0.4)
            for _ in range(2):
                guest.mouse_button(True)
                time.sleep(0.06)
                guest.mouse_button(False)
                time.sleep(0.06)
            time.sleep(0.5)
            press("z", "home", *["right"] * 5, "delete")
            mark = len(guest.seen)
            press("ctrl-s")
            check(said("ide: saved ", mark, 20) == "wide.lua, 4 lines", "wide.lua was not saved")

        to_the_prompt()

        for who, path, want in (("Text Editor", "/Temporary/keys.txt", WANT),
                                ("Text Editor's Markdown", "/Temporary/list.md", WANT_MD),
                                ("the IDE", "/Temporary/ide/keys.txt", WANT),
                                ("the IDE's wide.lua", "/Temporary/ide/wide.lua", WANT_WIDE)):
            content = read_back(path)

            if content is None:
                check(False, "%s's file could not be read back" % who)
            else:
                check(content == want,
                      "the keys wrote %r in %s, where they meant %r" % (content, who, want))
    finally:
        guest.close()

    if failed:
        print("FAIL: %d of %d checks on two editors, typed at:" % (len(failed), checks))
        for f in failed:
            print("  " + f)
        return 1

    print("PASS: %d checks on two editors typed at through the keyboard - Text "
          "Editor's page and the IDE's (Shift and the arrows selecting, typing "
          "over a selection, undo and redo a step at a time, Home, End, a word "
          "right, Delete, the page keys typing nothing, Control+Shift+Left by "
          "words, Control-S; each file exactly what the keys meant) - and "
          "Markdown in Text Editor: a box ticked with Control-Return, a list "
          "going on and ending, Control-B and Control-I, a misspelled word marked and "
          "corrected from the right button, a link opened - and in the IDE characters of "
          "several bytes a column each, drawn, pressed and deleted" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

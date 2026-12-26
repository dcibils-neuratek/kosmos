#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""One's own styles in Write (`docs/write.md` R2).

One boot, on a heading and three paragraphs, the second of them bold:

  - Update Style from Selection in the bold one: its style is bold in the
    saved file, and the other paragraphs follow it;
  - Control-Z puts the style and the text back;
  - New Style, a name taken refused and another given: the paragraph wears
    it, and its look is the paragraph's;
  - Rename and Delete, from the style's list;
  - a character style, on the words of one line: Emphasis worn, underlined
    and updated, put back by Control-Z, a new one made from it, and deleted.

Controls: `--unnamed` ends the new style's name with Escape; `--bare` does
not wear Emphasis. Each must fail.

Usage: run_writestyles.py IMAGE [control]
"""

import importlib
import os
import random
import re
import subprocess
import sys
import time

import run_screenshot as R
import run_servers as S
import scratch
from run_photos import LAUNCH, LUA

HERE = os.path.dirname(os.path.abspath(__file__))
FILE = "/Home/styles.write"

MAKE = """
local wd = use("/Kosmos/Libraries/writedoc.lua")
local doc = wd.new()
doc.body = { { style = "Heading 1", runs = { { text = "Styles" } } },
             { style = "Body", runs = { { text = "The first line." } } },
             { style = "Body", runs = { { text = "The bold line.", weight = "Bold" } } },
             { style = "Body", runs = { { text = "The last line." } } } }
print("MADE " .. tostring(wd.save("%s", doc)))
"""

READ = """
local doc = use("/Kosmos/Libraries/writedoc.lua").open("%s")
for _, s in ipairs(doc.styles) do print("STYLE " .. s.name .. "|" .. s.weight) end
for _, s in ipairs(doc.char_styles) do
  print("CHAR " .. s.name .. "|" .. tostring(s.italic) .. "|" .. tostring(s.underline))
end
local r = doc.body[2].runs[1]
print("WORDS " .. tostring(r.char_style) .. "|" .. tostring(r.italic) .. "|" .. tostring(r.underline))
for _, p in ipairs(doc.body) do print("PARA " .. p.style .. "|" .. tostring(p.runs[1].weight)) end
"""


def main():
    image = sys.argv[1]
    control = next((a for a in sys.argv[2:] if a.startswith("--")), None)
    fails = []

    def check(ok, what):
        if not ok:
            fails.append(what)

    disk = os.path.join(scratch.directory("writestyles"), "disk.img")
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", disk, "64"], check=True,
                   capture_output=True, cwd=os.path.dirname(HERE))
    os.environ["KOSMOS_DISK"] = disk
    importlib.reload(R)
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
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
        session.put(source.encode() + b"\n", "/Temporary/style_ask.lua")
        return session.run("/Temporary/style_ask.lua").decode(errors="replace")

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
        """The file after Control-S: its styles' weights, and each
        paragraph's style and own weight."""
        mark = len(guest.seen)
        guest.sendkey("ctrl-s")
        wait(r"writer: saved ", mark, "the document saved")
        out = script(READ % FILE)
        return (dict(re.findall(r"STYLE ([^|]*)\|(\w+)", out)), re.findall(r"PARA ([^|]*)\|(\w+)", out))

    def characters():
        """The file after Control-S: its character styles, and what the
        second paragraph's words say for themselves."""
        saved()
        out = script(READ % FILE)
        return ({m[0]: m[1:] for m in re.findall(r"CHAR ([^|]*)\|(\w+)\|(\w+)", out)},
                re.findall(r"WORDS ([^|]*)\|(\w+)\|(\w+)", out)[0])

    def choose(item, which="style"):
        """A style's list opened, and its `item`th row pressed."""
        mark = len(guest.seen)
        press(*part(which))
        m = wait(r"writer: menu " + which + r" at (\d+),(\d+) (\d+)x(\d+), (\d+) items", mark, "the styles' list")
        x, y, w, _, n = (int(v) for v in m.groups())
        press(x + w // 2, y + 4 + 30 * ((item if item >= 0 else n + item)) + 15)

    def shot(name):
        if os.environ.get("STYLE_SHOT"):
            import run_gallery

            with open("%s-%s.png" % (os.environ["STYLE_SHOT"], name), "wb") as f:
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
        at = wait(r"wm: window styles\.write - Kosmos Write at (\d+),(\d+)", mark, "Write's window")
        wx, wy = int(at.group(1)), int(at.group(2))
        wait(r"writer: tool dots at ", mark, "Write's tools")
        time.sleep(1.5)
        sw, sh, _ = R.parse_ppm(guest.screendump())

        # ---- Updated --------------------------------------------------------------
        plain, before = saved()
        check(plain["Body"] == "Regular" and before[2] == ("Body", "Bold"), "the file began as %r" % before)
        guest.sendkey("ctrl-home")

        for _ in range(2):
            guest.sendkey("down")
            time.sleep(0.1)

        guest.sendkey("end")
        time.sleep(0.5)
        shot("bold")
        mark = len(guest.seen)
        press(*part("style_update"))
        wait(r'writer: style "Body" updated', mark, "the style updated", 10)
        weights, paras = saved()
        check(weights["Body"] == "Bold" and paras == [("Heading 1", "nil")] + [("Body", "nil")] * 3,
              "updated, the file has %r and %r" % (weights.get("Body"), paras))
        shot("updated")
        guest.sendkey("ctrl-z")
        time.sleep(0.5)
        check(saved() == (plain, before), "Control-Z did not put the style back")

        # ---- Added ----------------------------------------------------------------
        press(*part("style_new"))
        time.sleep(0.5)
        mark = len(guest.seen)
        typed("body")
        guest.sendkey("ret")
        time.sleep(0.5)
        check("writer: style" not in guest.seen[mark:], "a name that is taken was accepted")
        shot("taken")

        for _ in range(4):
            guest.sendkey("backspace")
            time.sleep(0.05)

        typed("strong")
        shot("naming")
        guest.sendkey("esc" if control == "--unnamed" else "ret")
        wait(r'writer: style "strong" added', mark, "the style added", 10)
        weights, paras = saved()
        check(weights.get("strong") == "Bold" and weights["Body"] == "Regular" and paras[2] == ("strong", "nil"),
              "added, the file has %r and %r" % (weights, paras))
        shot("added")

        # ---- Renamed and deleted -----------------------------------------------------
        choose(-2)
        time.sleep(0.5)
        mark = len(guest.seen)
        typed("loud")
        guest.sendkey("ret")
        wait(r'writer: style "strong" renamed', mark, "the style renamed", 10)
        weights, paras = saved()
        check("loud" in weights and "strong" not in weights and paras[2] == ("loud", "nil"),
              "renamed, the file has %r and %r" % (weights, paras))
        mark = len(guest.seen)
        choose(-1)
        wait(r'writer: style "loud" deleted', mark, "the style deleted", 10)
        weights, paras = saved()
        check(weights == plain and paras[2] == ("Body", "nil"), "deleted, the file has %r and %r" % (weights, paras))
        guest.sendkey("ctrl-z")
        time.sleep(0.5)
        check(saved()[1][2] == ("loud", "nil"), "Control-Z did not put the deleted style back")

        # ---- Of characters -------------------------------------------------------------
        guest.sendkey("ctrl-home")
        guest.sendkey("down")
        guest.sendkey("home")
        guest.sendkey("shift-end")
        time.sleep(0.5)

        if control != "--bare":
            choose(1, "char_style")

        time.sleep(0.5)
        chars, words = characters()
        check(chars["Emphasis"] == ("true", "nil") and words == ("Emphasis", "nil", "nil"),
              "Emphasis worn, the file has %r and %r" % (chars, words))
        guest.sendkey("ctrl-u")
        time.sleep(0.5)
        shot("emphasis")

        # None and the three, then Update, New, Rename and Delete.
        mark = len(guest.seen)
        choose(4, "char_style")
        wait(r'writer: style of characters "Emphasis" updated', mark, "Emphasis updated", 10)
        chars, words = characters()
        check(chars["Emphasis"] == ("true", "true") and words == ("Emphasis", "nil", "nil"),
              "Emphasis updated, the file has %r and %r" % (chars, words))
        guest.sendkey("ctrl-z")
        time.sleep(0.5)
        chars, words = characters()
        check(chars["Emphasis"] == ("true", "nil") and words == ("Emphasis", "nil", "true"),
              "Control-Z left %r and %r" % (chars, words))

        # Control-Z leaves nothing chosen.
        guest.sendkey("home")
        guest.sendkey("shift-end")
        time.sleep(0.5)
        mark = len(guest.seen)
        choose(5, "char_style")
        time.sleep(0.5)
        typed("term")
        guest.sendkey("ret")
        wait(r'writer: style of characters "term" added', mark, "the character style added", 10)
        chars, words = characters()
        check(chars.get("term") == ("true", "true") and words == ("term", "nil", "nil"),
              "a character style added, the file has %r and %r" % (chars, words))
        shot("term")
        mark = len(guest.seen)
        choose(-1, "char_style")
        wait(r'writer: style of characters "term" deleted', mark, "the character style deleted", 10)
        chars, words = characters()
        check("term" not in chars and words == ("nil", "nil", "nil"),
              "a character style deleted, the file has %r and %r" % (chars, words))
    except (R.Failure, TimeoutError) as why:
        fails.append(str(why))
        shot("stopped")
    finally:
        seen = guest.seen
        guest.close()

    if control:
        print("writestyles: control %s %s" % (control, "failed as it must: " + fails[0] if fails
                                            else "PASSED: the checks do not bite"))
        return 0 if fails else 1

    if fails:
        print("\n".join("FAIL: " + f for f in fails))
        print("\n".join(l for l in seen.splitlines() if "writer" in l or "rror" in l)[-3500:])
        return 1

    print("PASS: writestyles - a style updated, put back, added, a taken name refused, renamed and deleted, and the same for a character style")
    return 0


if __name__ == "__main__":
    sys.exit(main())

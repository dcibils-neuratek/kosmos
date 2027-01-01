#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""App Access (`docs/security.md` D7, `docs/appaccess.html`), used with the
pointer as a person does:

  1. an installed application's page, and its folder taken back while it runs;
  2. a program of Kosmos's own loses a folder at its next start, and no other;
  3. a file a person opened, taken back while it is open;
  4. no script presses a switch;
  5. what happened is listed, and forgotten when asked;
  6. each page draws.

Usage: run_appaccess.py IMAGE [SHOTS]
"""

import hashlib
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_permits as P                                     # noqa: E402

R, check = P.R, P.check

# Says what it reaches each second, in a window.
TOY = '''-- kosmos: application
-- kosmos: name Toy
-- kosmos: icon blocks
-- kosmos: copies nothing
-- kosmos: folders Photos read, Music
-- kosmos: needs camera
local ui = use("/Kosmos/Libraries/ui.lua")
local win = ui.window{ title = "Toy", w = 240, h = 120, x = 1000, y = 200 }
local said, last = nil, 0
local HZ = fs.read("/Devices/cpu").counter_hz

function win:on_frame()
  self.poll_wait_ticks = 50
  if sys.ticks() - last > HZ // 4 then
    last = sys.ticks()
    local now = ("photo=%s music=%s"):format(tostring((fs.read("/Home/Photos/a.txt"))),
                                             tostring((fs.read("/Home/Music/a.txt"))))
    if now ~= said then said = now print("TO" .. "Y " .. now) end
  end
  return false
end

print("TO" .. "Y up")
win:run()
'''

NOTE = TOY.replace("Toy", "Note").replace('"TO" .. "Y', '"NO" .. "TE').replace(
    "folders Photos read, Music", "folders none").replace("needs camera", "words note").replace(
    "\nwin:run()", """
local panel = use("/Kosmos/Libraries/panel.lua")
panel.open{ start = "/Home/Photos", title = "Note", on_choose = panel.keep }:run()
win:run()""")


def disk():
    manifest = ("name toy\ntitle Toy\nkind application\nabout A toy.\nversion 1.2\ninto /Home/Apps/Toy\n"
                "needs camera\nfile %d %s toy.lua\n" % (len(TOY), hashlib.sha256(TOY.encode()).hexdigest()))
    files = {"/Home/Apps/Toy/toy.lua": P.put("toy.lua", TOY), "/Home/note.lua": P.put("note.lua", NOTE),
             "/Home/Apps/Toy/package.txt": P.put("package.txt", manifest),
             "/Home/Photos/a.txt": P.put("a.txt", "sea"), "/Home/Music/a.txt": P.put("m.txt", "song")}
    P.subprocess.run([os.path.join(P.ROOT, "build", "host", "lua"), os.path.join(P.HERE, "kfs.lua"),
                      "create", P.DISK, "16"] + ["%s:%s" % (at, name) for name, at in files.items()],
                     check=True, capture_output=True, cwd=P.ROOT)


class Window:
    """The App Access window of a boot, pressed by where its controls are."""

    def __init__(self, boot, words=""):
        self.b = boot
        self.mark = boot.start("/Kosmos/Apps/appaccess.lua", words)
        place = boot.line("wm: window App Access at ", self.mark)
        self.x, self.y = map(int, re.match(r"(\d+),(\d+)", place).groups())
        self.said()

    def said(self, mark=None):
        """What the window last said it shows."""
        said = self.b.line("appaccess: ", self.mark if mark is None else mark)
        time.sleep(0.6)
        return said

    def shot(self, name):
        if self.b.shots:
            with open(os.path.join(self.b.shots, name + ".ppm"), "wb") as f:
                f.write(self.b.guest.screendump())

    def press(self, x, y):
        return self.b.press((self.x + x, self.y + y))


# Where the switches and buttons are on an application's page.
FIRST, SECOND, STOP, BACK = (685, 188), (685, 249), (692, 89), (23, 21)


def held(b, name):
    """The folders a running program reaches, as the disk server has them."""
    b.session.put(("for _, p in ipairs(sys.processes()) do if p.name == '%s' and not p.exited then "
                   "print('HE' .. 'LD ' .. table.concat(fs.held(p.id) or { 'all' }, ' ')) end end" % name).encode(),
                  "/Temporary/held.lua")
    return b.session.run("/Temporary/held.lua").decode(errors="replace")


def parts(b):
    # ---- 1: an installed application, running ----
    mark = b.start("/Home/Apps/Toy/toy.lua")
    check(b.line("TOY photo", mark) == "=sea music=song", "it did not start with its folders")
    w = Window(b, "toy")
    w.shot("toy")
    mark = w.press(*FIRST)
    said = b.line("TOY photo", mark)
    check(said == "=nil music=song", "Photos taken back while it runs: %r" % said)
    check(w.said(mark) == "changed set", "the window said it waits until the application closes")
    mark = w.press(*SECOND)
    said = b.line("TOY photo", mark)
    check(said == "=nil music=nil", "Music taken back while it runs: %r" % said)
    w.said(mark)

    mark = w.press(*FIRST)
    check(w.said(mark) == "changed set, until it closes", "a folder given while it runs was not told apart")
    w.shot("given")

    # ---- 4: a script ----
    b.session.put(b"print(select(2, use('/Kosmos/Libraries/automate.lua').app('App Access'):press('Stop')))",
                  "/Temporary/press.lua")
    said = b.session.run("/Temporary/press.lua").decode(errors="replace")
    check("only a person" in said, "a script pressed Stop: %r" % said)

    mark = w.press(*STOP)
    check(w.said(mark) == "changed stop", "Stop did nothing")
    time.sleep(1.5)
    check("HELD" not in held(b, "toy"), "Stop left it running")
    mark = b.start("/Home/Apps/Toy/toy.lua")
    said = b.line("TOY photo", mark)
    check(said == "=sea music=nil", "what it reaches at its next start: %r" % said)
    check("wm: asking about" not in b.guest.seen[mark:], "it was asked about what a person took from it")

    # ---- 2: one of Kosmos's own ----
    b.start("/Kosmos/Apps/photo.lua")
    b.line("wm: window Photo Viewer at ", 0)
    before = held(b, "photo")
    check("w/Home/Photos" in before, "Photo Viewer's folders: %r" % before)
    w = Window(b, "photo")
    w.shot("photo")
    mark = w.press(*FIRST)
    check(w.said(mark) == "changed set", "Photos was not taken from Photo Viewer at once")
    after = held(b, "photo")
    check("HELD" in after and "/Home/Photos" not in after, "Photo Viewer still reaches Photos: %r" % after)
    mark = w.press(*STOP)
    w.said(mark)
    time.sleep(1.5)
    mark = b.start("/Kosmos/Apps/photo.lua")
    b.line("wm: window Photo Viewer at ", mark)
    after = held(b, "photo")
    check("HELD" in after and "w/Home/Photos" not in after and "/Home/Library/photo" in after,
          "Photo Viewer's folders at its next start: %r" % after)

    # ---- 3: a file a person opened ----
    mark = b.start("/Home/note.lua")
    check(b.line("panel: open at ", mark) is not None, "the Open window did not come up")
    time.sleep(1.5)
    b.guest.sendkey("ret")
    said = b.line("NOTE photo", mark)
    check(said == "=sea music=nil", "the file a person chose: %r" % said)
    check(b.line("filepanel: remembered for ", mark) is not None, "the file was not remembered")
    w = Window(b, "note")
    w.shot("note")
    mark = w.press(660, 188)
    said = b.line("NOTE photo", mark)
    check(said == "=nil music=nil", "the file taken back while it is open: %r" % said)

    # ---- 5 and 6: what happened, and every page ----
    for page in ("files", "camera", "other", "apps", "activity"):
        w = Window(b, page)
        said = b.line("appaccess: %s, " % page, w.mark)
        check(said is not None and not said.startswith("0 "), "the page %s: %r" % (page, said))
        w.shot(page)
    check(said.endswith(" 4 events"), "what happened: %r" % said)


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    shots = sys.argv[2] if len(sys.argv) > 2 else None

    R.X86_ARGS = R.without_word(R.X86_ARGS, "consent")
    R.QEMU_ARGS = R.without_word(R.QEMU_ARGS, "consent")
    disk()
    b = P.Boot(image, shots)
    try:
        parts(b)
    except P.Stop:
        pass
    except TimeoutError as e:
        P.fails.append("the guest went quiet: %s" % e)
    finally:
        said = b.guest.seen
        b.close()

    if "stack traceback" in said:
        P.fails.append("a program failed")

    if P.fails:
        print("FAIL: %d of %d checks on App Access:" % (len(P.fails), P.checks))
        for f in P.fails:
            print("  " + f)
        print("--- the guest said ---\n" + said[-4500:])
        return 1

    print("PASS: %d checks on App Access (a folder and a file taken back from a running application, Kosmos's own "
          "held at the next start, only a person presses it, what happened listed)" % P.checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

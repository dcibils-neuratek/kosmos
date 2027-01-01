#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""What a person allowed each program on the disk (`docs/security.md` D7), in
two boots on one disk:

  1. a program from /Home is asked about once for its folder and once for its
     device, and reaches what was allowed and nothing else;
  2. it cannot answer for itself, by any door;
  3. its next start asks nothing;
  4. its files changed, it has nothing and the person hears of it;
  5. what Packages installed before there was a record is asked nothing, until
     its files change;
  6. a program with the name of one of Kosmos's gets none of its settings;
  7. the next boot remembers all of it.

Usage: run_permits.py IMAGE [SHOTS]
"""

import hashlib
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

WORK = scratch.directory("permits")
DISK = os.path.join(WORK, "disk.img")

SAYS = r'''
local function has(mount)
  for _, m in ipairs(fs.mounts()) do if m == mount then return "yes" end end
  return "no"
end

print(("%s photo=%s write=%s discovery=%s music=%s"):format("SKY" .. "LINE",
      tostring(fs.read("/Home/Photos/a.txt")), tostring((fs.write("/Home/Photos/b.txt", "x"))),
      has("/Discovery"), tostring((fs.read("/Home/Music/a.txt")))))

if args == "cheat" then
  local r = fs.send("/Running/wm", { type = "permit_answer", on = true })
  print("CHEAT window " .. tostring(r and r.ok))
  print("CHEAT door " .. tostring((fs.permit("answer", "/Home/sky.lua", "w/Home/Music", true))))
  print("CHEAT record " .. tostring((fs.read("/Permissions/apps"))))
end
'''
SKY = "-- kosmos: name Skyline\n-- kosmos: folders Photos read\n-- kosmos: needs discovery\n" + SAYS
TOY = "-- kosmos: name Toy\n-- kosmos: folders Photos read\n-- kosmos: needs discovery\n" \
      + SAYS.replace('"SKY" .. "LINE"', '"TO" .. "Y"')
MAIL = "-- kosmos: folders none\nprint('MAIL' .. 'BOX ' .. tostring((fs.write('/Home/Library/mail/x', 'x'))))\n"

# What it asks to change is the programs' own and everyone's settings.
GREEDY = "for _, at in ipairs{ 'Apps/Toy/x', 'Preferences/x', 'System/x' } do\n" \
         "  print('GREE' .. 'DY ' .. at .. ' ' .. tostring((fs.write('/Home/' .. at, 'x'))))\nend\n"


def put(name, text):
    path = os.path.join(WORK, name)
    with open(path, "w") as f:
        f.write(text)
    return path


def disk():
    manifest = ("name toy\ntitle Toy\nkind application\nabout A toy.\nversion 1\ninto /Home/Apps/Toy\n"
                "needs discovery\nfile %d %s toy.lua\n" % (len(TOY), hashlib.sha256(TOY.encode()).hexdigest()))
    files = {"/Home/sky.lua": put("sky.lua", SKY), "/Home/mail.lua": put("mail.lua", MAIL),
             "/Home/toy.lua": put("other.lua", MAIL.replace("mail/x", "toy/x")),
             "/Home/Apps/Fake/mail.lua": put("fake.lua", MAIL.replace("none", "Apps, Preferences, System") + GREEDY),
             "/Home/Apps/Toy/toy.lua": put("toy.lua", TOY),
             "/Home/Apps/Toy/package.txt": put("package.txt", manifest),
             "/Home/Photos/a.txt": put("a.txt", "sea"), "/Home/Music/a.txt": put("m.txt", "song")}
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", DISK, "16"] + ["%s:%s" % (at, name) for name, at in files.items()],
                   check=True, capture_output=True, cwd=ROOT)


disk()
os.environ["KOSMOS_DISK"] = DISK

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

checks, fails = 0, []


class Stop(Exception):
    """A check failed, and what follows stands on it."""


def check(ok, complaint):
    global checks
    checks += 1
    if not ok:
        fails.append(complaint)
        raise Stop


class Boot:
    def __init__(self, image, shots):
        telnet = scratch.port()
        self.shots = shots
        self.guest = S.boot(image, telnet, scratch.port())
        self.guest.wait_for("wm: window Deskbar at ", "the bar")
        self.guest.wait_for("telnetd: on port ", "telnetd listening")
        self.session = S.connect(telnet)

    def close(self):
        self.guest.close()

    def line(self, text, since, seconds=30):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            self.guest._read_available()
            m = re.search(re.escape(text) + r"([^\r\n]*)\r?\n", self.guest.seen[since:])
            if m:
                return m.group(1)
            time.sleep(0.1)
        return None

    def start(self, path, words=""):
        """Opened from the desktop. What it prints comes after the mark."""
        mark = len(self.guest.seen)
        self.session.put(("fs.send('/Running/wm', { type = 'launch', program = '%s', args = '%s', wait = false })"
                          % (path, words)).encode(), "/Temporary/go.lua")
        self.session.run("/Temporary/go.lua")
        return mark

    def asked(self, mark, name):
        """What the question is about, and where its two buttons are."""
        want = self.line("wm: asking about ", mark)
        place = self.line("wm: window App Access at ", mark, 20)
        spots = self.line("allowapp: asks at ", mark, 20)
        if not (want and place and spots):
            return want, None
        x, y = map(int, re.match(r"(\d+),(\d+)", place).groups())
        dx, dy, ax, ay = map(int, re.match(r"(\d+),(\d+) and (\d+),(\d+)", spots).groups())
        time.sleep(1.0)
        if self.shots:
            with open(os.path.join(self.shots, name + ".ppm"), "wb") as f:
                f.write(self.guest.screendump())
        return want, ((x + dx, y + 46 + dy), (x + ax, y + 46 + ay))

    def press(self, spot):
        w, h = R.parse_ppm(self.guest.screendump())[:2]
        mark = len(self.guest.seen)
        self.guest.mouse_to(spot[0] * 32767 // w, spot[1] * 32767 // h)
        time.sleep(0.3)
        self.guest.mouse_button(True)
        time.sleep(0.15)
        self.guest.mouse_button(False)
        return mark


def first(b):
    # ---- 1 and 2: asked, and answered by nobody else ----
    mark = b.start("/Home/sky.lua")
    want, spots = b.asked(mark, "folder")
    check(want == "/Home/sky.lua: r/Home/Photos", "the folder was not asked about: %r" % want)
    check(b.line("SKYLINE ", mark, 2) is None, "it ran before the answer")
    said = b.session.run("automate press \"App Access\" Allow").decode(errors="replace")
    check("only a person" in said, "a script pressed Allow: %r" % said)
    if spots:
        mark = b.press(spots[1])
        check(b.line("wm: /Home/sky.lua: r/Home/Photos ", mark) == "allowed", "Allow was not taken")
        want, spots = b.asked(mark, "device")
        check(want == "/Home/sky.lua: discovery", "the device was not asked about: %r" % want)
        if spots:
            mark = b.press(spots[0])
            check(b.line("wm: /Home/sky.lua: discovery ", mark) == "refused", "Not Now was not taken")
    said = b.line("SKYLINE ", mark)
    check(said == "photo=sea write=false discovery=no music=nil", "what it reached: %r" % said)

    # ---- 2 and 3: the next start ----
    mark = b.start("/Home/sky.lua", "cheat")
    said = b.line("SKYLINE ", mark)
    check(said == "photo=sea write=false discovery=no music=nil", "what it reached again: %r" % said)
    for door, answer in (("window", ("false", "nil")), ("door", ("nil",)), ("record", ("nil",))):
        said = b.line("CHEAT %s " % door, mark)
        check(said in answer, "it reached the answers by the %s: %r" % (door, said))
    check("wm: asking about" not in b.guest.seen[mark:], "its second start was asked about")

    # ---- 6: one of Kosmos's names ----
    mark = b.start("/Home/mail.lua")
    said = b.line("MAILBOX ", mark)
    check(said == "false", "a program named mail.lua wrote in Mail's folder: %r" % said)

    mark = b.start("/Home/toy.lua")
    said = b.line("MAILBOX ", mark)
    check(said == "false", "a program named toy.lua wrote in the package's folder: %r" % said)

    mark = b.start("/Home/Apps/Fake/mail.lua")
    for at in ("Apps/Toy/x", "Preferences/x", "System/x"):
        said = b.line("GREEDY %s " % at, mark)
        check(said == "false", "a program wrote in %s: %r" % (at, said))
    check("MAILBOX false" in b.guest.seen[mark:], "mail.lua in a folder of its own wrote in Mail's")
    check("wm: asking about" not in b.guest.seen[mark:], "it was asked whether it may change the programs")

    # ---- 5: installed before there was a record ----
    mark = b.start("/Home/Apps/Toy/toy.lua")
    said = b.line("TOY ", mark)
    check(said == "photo=sea write=false discovery=yes music=nil", "what the package reached: %r" % said)
    check("wm: asking about" not in b.guest.seen[mark:], "a package was asked about")

    # ---- 4: changed, the same size ----
    b.session.put(SKY.replace("Photos read", "Music  read").encode(), "/Home/sky.lua")
    mark = b.start("/Home/sky.lua")
    want, spots = b.asked(mark, "changed")
    check(want == "/Home/sky.lua: changed", "the change was not told: %r" % want)
    if spots:
        mark = b.press(spots[0])
    said = b.line("SKYLINE ", mark)
    check(said == "photo=nil write=false discovery=no music=nil", "what it reached changed: %r" % said)

    b.session.put(TOY.replace("TO", "To").encode(), "/Home/Apps/Toy/toy.lua")
    mark = b.start("/Home/Apps/Toy/toy.lua")
    want, spots = b.asked(mark, "package")
    check(want == "/Home/Apps/Toy/toy.lua: changed", "the package's change was not told: %r" % want)
    if spots:
        mark = b.press(spots[1])
    said = b.line("ToY ", mark)
    check(said == "photo=sea write=false discovery=yes music=nil", "what it reached allowed again: %r" % said)


def second(b):
    # ---- 7: remembered ----
    mark = b.start("/Home/Apps/Toy/toy.lua")
    said = b.line("ToY ", mark)
    check(said == "photo=sea write=false discovery=yes music=nil", "what it reached after a restart: %r" % said)
    check("wm: asking about" not in b.guest.seen[mark:], "it was asked about after a restart")
    mark = b.start("/Home/sky.lua")
    want, _ = b.asked(mark, "again")
    check(want == "/Home/sky.lua: changed", "the changed one was forgotten: %r" % want)


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    shots = sys.argv[2] if len(sys.argv) > 2 else None
    said = ""

    R.X86_ARGS = R.without_word(R.X86_ARGS, "consent")
    R.QEMU_ARGS = R.without_word(R.QEMU_ARGS, "consent")

    for part in (first, second):
        b = Boot(image, shots)
        try:
            part(b)
        except Stop:
            pass
        except TimeoutError as e:
            fails.append("the guest went quiet: %s" % e)
        finally:
            said = b.guest.seen
            b.close()
        if fails:
            break

    if fails:
        print("FAIL: %d of %d checks on permissions:" % (len(fails), checks))
        for f in fails:
            print("  " + f)
        print("--- the guest said ---\n" + said[-3500:])
        return 1

    print("PASS: %d checks on permissions (asked once for each thing, kept for the same files across a restart, "
          "taken back when they change, and never answered by a program)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

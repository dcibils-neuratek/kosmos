#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The lock screen (`docs/login.md`, step L3), at the keyboard.

One boot of the desktop on a fresh disk, in the keyring suite's mode
(`opt/kosmos/locktest=1`) so `locktest` may set a password, with a window
of a colour nothing else on the screen has, that says every key it is sent.
Then:

  1. **No password is the default** (Diego, 4 December 2026): the desktop
     starts with no sheet and no lock - this boot leaves out the harness's
     `lock=none` (`docs/login.md` D8), so the boot itself decides - and the
     first-password sheet opens only as Preferences' Set Password... opens
     it (`lock_sheet`).
  2. **A person, a picture and a password set on the sheet** (`login.md`
     D16, D17), typed: a full name; Shift-Tab to the pictures, Left past the
     first and Right nine times, to the cat whatever the sheet chose first;
     Tab back to the name, Tab - the user name made from it - Tab, the
     password, Tab, again, Tab, a hint, Return. The keyring says it is open,
     the log names the user name the full name made and the picture the
     keyring answers with, and the desktop starts.
  3. **Super+L locks**: the window manager says so, and the screen holds
     none of the window's colour - no window is named in the scene - where
     before the lock it held thousands of its pixels; it holds the cat's
     orange instead, the person's picture above the fields.
  4. **Keys go to the lock and nowhere else**: the user name, Tab, a wrong
     password and Return reach the keyring as a wrong try, and the window is
     sent none of them; a capture key (Print Screen, Super+Shift+3) starts
     no `screenshot`.
     Two notifications posted then are counted on the lock.
  5. **Three wrong tries, then a wait**: the second is the right password
     with a name that is not the person's, answered as wrong; the third
     says five seconds to wait, and a fourth typed inside them is not sent.
  6. **The right name and password open it**, after the wait - the full
     name typed in lower case: the window is on the screen again, and a key
     typed then reaches it.

Its control is `--no-lock`: the same boot with the lock's Super+L chord
never pressed, so step 3 fails - the window's colour is still there.

Usage: run_lock.py IMAGE [--no-lock]
"""

import os
import random
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                               # noqa: E402

# `run_screenshot` reads `KOSMOS_DISK` when it is imported, so it is
# imported in `main`, once the disk is made.
R = S = None

PASSWORD = "kosmos-lock"
HINT = "the-machine"
FULL = "Test Person"            # what the sheet is given
USER = "testperson"             # what it makes of it

# A window the colour #335577, nothing else on the desktop's, that prints
# what it is sent.
PROGRAM = '''-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
local ui = use("/Kosmos/Libraries/ui.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local win = ui.window{ title = "locktarget", w = 320, h = 240, x = 400, y = 260, direct = true }
if not win then print("locktarget: no window") return end
local s = win:surface()
s:fill(0, 0, 320, 240, 0xff335577)
win:commit{ x = 0, y = 0, w = 320, h = 240 }
print("locktarget: open")
while win.running do
  local r = wmproto.poll(win.handle, 2)
  if not r then break end
  for _, ev in ipairs(r.events or {}) do
    if ev.type == "close" then win:close()
    elseif ev.type == "key" then print("locktarget: key " .. tostring(ev.code))
    elseif ev.type == "rawkey" then print("locktarget: rawkey " .. tostring(ev.code))
    end
  end
end
'''

LAUNCH = ('local r = fs.send("/Running/wm", { type = "launch", '
          'program = "/Temporary/locktarget.lua" })\n'
          'print("LAUNCH " .. tostring(r and r.ok))\n')


def key(guest, name, down):
    guest._qmp("input-send-event", {"events": [
        {"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": name}}}]})


def chord(guest, *names):
    for n in names:
        key(guest, n, True)
        time.sleep(0.05)
    for n in reversed(names):
        key(guest, n, False)
        time.sleep(0.05)
    time.sleep(0.2)


def typed(guest, text):
    for ch in text:
        name = {"-": "minus", " ": "spc"}.get(ch, ch)
        guest.sendkey(name)


def ours(rgb):
    """How many pixels are the window's own colour."""
    return rgb.count(b"\x33\x55\x77")


def cats(rgb):
    """How many pixels are the cat's fur (`tools/avatars.py`, 0xf0a04b)."""
    return rgb.count(b"\xf0\xa0\x4b")


def wait_line(guest, pattern, since, seconds):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        guest._read_available()
        m = re.search(pattern, guest.seen[since:])
        if m:
            return m
        time.sleep(0.1)
    return None


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = "--no-lock" in sys.argv
    fails, checks = [], 0
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)

    def check(ok, what, said=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + (("\n" + said[-1200:]) if said else ""))

    work = scratch.directory("lock")
    disk = os.path.join(work, "disk.img")
    subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32"],
                   check=True, capture_output=True, cwd=os.path.dirname(HERE))
    os.environ["KOSMOS_DISK"] = disk

    global R, S
    import run_screenshot as R                              # noqa: E402
    import run_servers as S                                 # noqa: E402

    # Every suite's boot says `lock=none`; this one is the boot that does not.
    R.X86_ARGS = R.without_word(R.X86_ARGS, "lock")
    R.QEMU_ARGS = R.without_word(R.QEMU_ARGS, "lock")
    guest = S.boot(image, telnet, web, extra=["-fw_cfg", "name=opt/kosmos/locktest,string=1"])

    try:
        # 1. No password: the desktop, with no sheet and no lock; then the
        # sheet, as Preferences opens it.
        S.password_sheet(guest, telnet)
        check("wm: the first-password sheet (boot)" not in guest.seen,
              "the first-password sheet came at boot, where no password is the default", guest.seen)
        check("wm: locked" not in guest.seen, "the desktop locked with no password set",
              guest.seen)
        if os.environ.get("KOSMOS_SHEET_SHOT"):
            with open(os.environ["KOSMOS_SHEET_SHOT"], "wb") as f:
                f.write(guest.screendump())

        # 2. A password, typed on the sheet.
        mark = len(guest.seen)
        for ch in FULL:
            guest.sendkey("shift-" + ch.lower() if ch.isupper() else {" ": "spc"}.get(ch, ch))
        guest.sendkey("shift-tab")
        for _ in range(10):
            guest.sendkey("left")
        for _ in range(9):
            guest.sendkey("right")
        guest.sendkey("tab")
        guest.sendkey("tab")
        guest.sendkey("tab")
        typed(guest, PASSWORD)
        guest.sendkey("tab")
        typed(guest, PASSWORD)
        guest.sendkey("tab")
        typed(guest, HINT)
        guest.sendkey("ret")
        set_ = wait_line(guest, r"wm: a password set for this machine, for ([^,\s]+), "
                                r"with the picture ([^,\s]+)", mark, 90)
        check(set_ is not None and set_.group(1) == USER,
              "the sheet did not set a password for the user name its full name makes",
              guest.seen[mark:])
        check(set_ is not None and set_.group(2) == "cat",
              "the keyring did not answer with the picture chosen on the sheet",
              guest.seen[mark:])
        check("keyring: the first person of this machine: " + USER in guest.seen[mark:],
              "the keyring did not keep the person", guest.seen[mark:])
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        # Telnet asks for the password once there is one (login L5).
        os.environ["KOSMOS_PASSWORD"] = PASSWORD
        session = S.connect(telnet)
        said = session.run("locktest state").decode(errors="replace")
        check("state open" in said, "the keyring is not open after the sheet", said)

        session.put(PROGRAM.encode(), "/Temporary/locktarget.lua")
        session.put(LAUNCH.encode(), "/Temporary/launch.lua")
        session.run("/Temporary/launch.lua")
        guest.wait_for("locktarget: open", "the target's window")
        time.sleep(3)
        _, _, rgb = R.parse_ppm(guest.screendump())
        before = ours(rgb)
        check(before > 10000, "the target's window is not on the screen (%d pixels)" % before)

        # 3. Super+L.
        mark = len(guest.seen)
        if not control:
            chord(guest, "meta_l", "l")
        locked = wait_line(guest, r"wm: locked \(key\), a password", mark, 20)
        check(locked is not None, "Super+L did not lock", guest.seen[mark:])
        time.sleep(2)
        shot = guest.screendump()
        _, _, rgb = R.parse_ppm(shot)
        during = ours(rgb)
        # The lock as it looked, when asked for (`KOSMOS_LOCK_SHOT=path.ppm`).
        if os.environ.get("KOSMOS_LOCK_SHOT"):
            with open(os.environ["KOSMOS_LOCK_SHOT"], "wb") as f:
                f.write(shot)
        check(during < 50, "the window is still on the screen behind the lock (%d pixels)" % during)
        fur = cats(rgb)
        check(fur > 500, "the lock does not show the person's picture (%d pixels of the cat)" % fur)

        # 4. Keys to the lock: a wrong password, and capture keys.
        # The name comes filled in, the password field focused (D16).
        mark = len(guest.seen)
        typed(guest, "wrong-one")
        guest.sendkey("ret")
        first = wait_line(guest, r"wm: the lock: a wrong password, (\d+) in a row", mark, 90)
        check(first is not None and first.group(1) == "1",
              "a wrong password was not said as the first", guest.seen[mark:])
        chord(guest, "sysrq")
        chord(guest, "meta_l", "shift", "3")
        time.sleep(2)
        guest._read_available()
        check("locktarget: key" not in guest.seen[mark:] and "locktarget: rawkey" not in guest.seen[mark:],
              "the window behind the lock was sent keys", guest.seen[mark:])
        check("wm: a screenshot asked for" not in guest.seen[mark:],
              "a capture key started a screenshot behind the lock", guest.seen[mark:])

        # Two notifications while it is locked: the lock says how many.
        mark = len(guest.seen)
        session.put(b'local n = use("/Kosmos/Libraries/notify.lua")\n'
                    b'n.post{ title = "First" } n.post{ title = "Second" }\n', "/Temporary/post.lua")
        session.run("/Temporary/post.lua")
        check(wait_line(guest, r"wm: the lock: 2 arrived", mark, 15) is not None,
              "the lock did not count the two notifications", guest.seen[mark:])
        if os.environ.get("KOSMOS_LOCK_SHOT"):
            time.sleep(1)
            R.write_png(os.environ["KOSMOS_LOCK_SHOT"] + ".arrived.png", guest.screendump())

        # 5. Two more wrong ones, then a wait; a fourth inside it is not sent.
        for n in (2, 3):
            mark = len(guest.seen)
            if n == 2:
                # The right password with a name that is not the person's.
                guest.sendkey("tab")
                for _ in USER:
                    guest.sendkey("backspace")
                typed(guest, "nobody")
                guest.sendkey("tab")
                typed(guest, PASSWORD)
            else:
                typed(guest, "wrong-%d" % n)
            guest.sendkey("ret")
            m = wait_line(guest, r"wm: the lock: a wrong password, (\d+) in a row, (\d+) s to wait",
                          mark, 90)
            check(m is not None and m.group(1) == str(n), "wrong try %d not said" % n,
                  guest.seen[mark:])
        check(m is not None and int(m.group(2)) >= 5,
              "the third wrong try did not ask for a wait", guest.seen[mark:])
        waited_from = time.monotonic()
        mark = len(guest.seen)
        typed(guest, "wrong-4")
        guest.sendkey("ret")
        time.sleep(1.5)
        guest._read_available()
        check("wm: the lock: a wrong password" not in guest.seen[mark:],
              "a try inside the wait was sent", guest.seen[mark:])

        # 6. The right password, after the wait.
        time.sleep(max(0.0, 6.5 - (time.monotonic() - waited_from)))
        mark = len(guest.seen)
        guest.sendkey("esc")
        guest.sendkey("tab")
        for _ in "nobody":
            guest.sendkey("backspace")
        typed(guest, FULL.lower())
        guest.sendkey("tab")
        typed(guest, PASSWORD)
        guest.sendkey("ret")
        opened = wait_line(guest, r"wm: unlocked", mark, 90)
        check(opened is not None, "the full name in lower case and the password did not unlock",
              guest.seen[mark:])
        time.sleep(2)
        _, _, rgb = R.parse_ppm(guest.screendump())
        after = ours(rgb)
        check(after > 10000, "the window is not back after the lock (%d pixels)" % after)
        mark = len(guest.seen)
        guest.sendkey("x")
        got = wait_line(guest, r"locktarget: (raw)?key", mark, 10)
        check(got is not None, "a key after the lock did not reach the window", guest.seen[mark:])
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()

    if fails:
        print("FAIL: %d of %d checks" % (len(fails), checks))
        for f in fails:
            print("  - " + f)
        return 1

    print("PASS: the lock, %d checks (a person and a password on the sheet, Super+L, no window "
          "in the scene, keys and captures kept from the window, a wrong name answered as a "
          "wrong password, three wrong tries and a wait, the name and the password)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Preferences' Lock page (`docs/login.md` L4), pressed with the pointer.

One boot of a fresh disk. The first-password sheet sets a password for a
person, and the desktop opens. Then Preferences opens on its Lock page,
which says what the window manager says: a password, a person, not signed
in at boot.

  1. **Change Password...**: the window manager's sheet, over everything.
     An old password that is wrong is refused as wrong; the right one with
     a new one twice changes it. Super+L then opens with the new password.
  2. **Sign in automatically**: the switch asks for its sheet; the
     password turns it on, and the page, reading again by itself, says so.
     Pressed again, its sheet is cancelled with Escape: nothing changes.
  3. **Measure**: the page shows what a check costs on this machine.
  4. **Remove...**: the password, and the page says there is none; the
     Set Password... button is back.
  5. **Over the network** (`docs/ssh.md` S6): the page shows the machine's
     SSH key as `sshd` does; a key of the Mac's own, its line typed into
     the field, is let in and listed with a Remove, and Remove takes it out.

Its control is `--cancel`: Change's sheet is closed with Escape instead of
answered, so step 1 fails.

Usage: run_lockpage.py IMAGE [--cancel]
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
import run_lock as K                                         # noqa: E402

PASSWORD, HINT, FULL, USER = K.PASSWORD, K.HINT, K.FULL, K.USER
NEW = "second-lock"
ROOT = os.path.dirname(HERE)
LUA = os.path.join(ROOT, "build", "host", "lua")
KFS = os.path.join(HERE, "kfs.lua")

PREFS = ('local r = fs.send("/Running/wm", { type = "launch", '
         'program = "/Kosmos/Apps/preferences.lua", args = "lock" })\n'
         'print("PREFS " .. tostring(r and r.ok))\n')


def keyline(work):
    """A fresh Ed25519 key's public line, `ssh-keygen`'s, named the-mac."""
    key = os.path.join(work, "id_ed25519")
    subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "the-mac",
                    "-f", key], check=True)
    with open(key + ".pub") as f:
        return f.read().strip()


# A key's line, as QEMU's keys: base64 has capitals, + and /.
KEYS = {"-": "minus", " ": "spc", "+": "shift-equal", "/": "slash", "=": "equal",
        "@": "shift-2", ".": "dot"}


def typed_line(guest, text):
    for ch in text:
        guest.sendkey(KEYS.get(ch) or ("shift-" + ch.lower() if ch.isupper() else ch))


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = "--cancel" in sys.argv
    fails, checks = [], 0

    def check(ok, what, said=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + (("\n" + said[-1500:]) if said else ""))

    work = scratch.directory("lockpage")
    disk = os.path.join(work, "disk.img")
    subprocess.run([LUA, KFS, "create", disk, "32"], check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R                              # noqa: E402
    import run_servers as S                                 # noqa: E402

    R.X86_ARGS = R.without_word(R.X86_ARGS, "lock")
    R.QEMU_ARGS = R.without_word(R.QEMU_ARGS, "lock")
    extra = ["-fw_cfg", "name=opt/kosmos/locktest,string=1",
             # sshd, for step 5's host key; nothing connects to it.
             "-fw_cfg", "name=opt/kosmos/sshd,string=22"]
    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web, extra=extra)
    size = {}
    win = {}

    def click(x, y):
        guest.mouse_to(*R._to_tablet(win["x"] + x, win["y"] + y, size["w"], size["h"]))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)

    # The newest place the page printed for a control, after `since`.
    def place(pattern, since, seconds=20):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            guest._read_available()
            m = re.findall(pattern, guest.seen[since:])
            if m:
                return int(m[-1][0]), int(m[-1][1])
            time.sleep(0.2)
        return None

    def press(what, since):
        at = place(r"preferences lock button: %s at (\d+),(\d+)" % what, since)
        if at:
            click(*at)
        return at

    def state(pattern, since, seconds=20):
        return K.wait_line(guest, r"preferences lock: " + pattern, since, seconds)

    try:
        # The password, set on the sheet at boot - no tick.
        guest.wait_for("wm: the first-password sheet (boot)", "the first-password sheet")
        time.sleep(2)
        mark = len(guest.seen)
        for ch in FULL:
            guest.sendkey("shift-" + ch.lower() if ch.isupper() else {" ": "spc"}.get(ch, ch))
        guest.sendkey("tab")
        guest.sendkey("tab")
        K.typed(guest, PASSWORD)
        guest.sendkey("tab")
        K.typed(guest, PASSWORD)
        guest.sendkey("tab")
        K.typed(guest, HINT)
        guest.sendkey("ret")
        set_ = K.wait_line(guest, r"wm: a password set for this machine, for ([^,\s]+)", mark, 90)
        check(set_ is not None, "the sheet did not set a password", guest.seen[mark:])
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        # Telnet asks for the password once there is one (login L5).
        os.environ["KOSMOS_PASSWORD"] = PASSWORD
        session = S.connect(telnet)
        size["w"], size["h"] = R.parse_ppm(guest.screendump())[:2]
        session.put(PREFS.encode(), "/Temporary/prefs.lua")

        # The page, as the window manager says the machine stands.
        mark = len(guest.seen)
        session.run("/Temporary/prefs.lua")
        w = K.wait_line(guest, r"wm: window Preferences at (\d+),(\d+)", mark, 30)
        check(w is not None, "Preferences did not open", guest.seen[mark:])
        if w is None:
            raise RuntimeError("no Preferences")
        win["x"], win["y"] = int(w.group(1)), int(w.group(2))
        first = state(r"open, a person, at boot off", mark)
        check(first is not None, "the page did not say open, a person, at boot off",
              guest.seen[mark:])
        time.sleep(1.5)

        # 1. Change Password..., a wrong old one, then the right one.
        mark = len(guest.seen)
        at = press("change", 0)
        sheet = K.wait_line(guest, r"wm: the change sheet \(preferences\)", mark, 20)
        check(at is not None and sheet is not None, "Change Password... did not show its sheet",
              guest.seen[mark:])
        time.sleep(1)
        K.typed(guest, "not-it")
        guest.sendkey("tab")
        K.typed(guest, NEW)
        guest.sendkey("tab")
        K.typed(guest, NEW)
        guest.sendkey("tab")
        K.typed(guest, "the-second")
        guest.sendkey("ret")
        wrong = K.wait_line(guest, r"wm: the change sheet: a wrong password, (\d+) in a row",
                            mark, 90)
        check(wrong is not None, "a wrong old password was not refused", guest.seen[mark:])
        time.sleep(1)
        mark = len(guest.seen)
        if control:
            guest.sendkey("esc")
        else:
            K.typed(guest, PASSWORD)
            guest.sendkey("tab")
            K.typed(guest, NEW)
            guest.sendkey("tab")
            K.typed(guest, NEW)
            guest.sendkey("ret")
        done = K.wait_line(guest, r"wm: the change sheet done", mark, 90)
        check(done is not None, "the right old password did not change it", guest.seen[mark:])
        time.sleep(1)

        # Super+L, and the new password opens it.
        mark = len(guest.seen)
        K.chord(guest, "meta_l", "l")
        K.wait_line(guest, r"wm: locked \(key\), a password", mark, 20)
        time.sleep(1)
        K.typed(guest, USER)
        guest.sendkey("tab")
        K.typed(guest, NEW)
        guest.sendkey("ret")
        opened = K.wait_line(guest, r"wm: unlocked", mark, 90)
        check(opened is not None, "the new password did not open the lock", guest.seen[mark:])
        time.sleep(1.5)

        # 2. Sign in automatically: on by the password, then cancelled off.
        mark = len(guest.seen)
        switch = place(r"preferences lock switch at (\d+),(\d+)", 0)
        if switch:
            click(*switch)
        sheet = K.wait_line(guest, r"wm: the at_boot_on sheet \(preferences\)", mark, 20)
        check(switch is not None and sheet is not None,
              "the switch did not show the sign-in sheet", guest.seen[mark:])
        time.sleep(1)
        K.typed(guest, NEW if not control else PASSWORD)
        guest.sendkey("ret")
        on = K.wait_line(guest, r"wm: the at_boot_on sheet done, signed in at boot", mark, 90)
        check(on is not None, "the password did not turn signing in at boot on",
              guest.seen[mark:])
        seen = state(r"open, a person, at boot on", mark, 15)
        check(seen is not None, "the page did not see signing in at boot turned on",
              guest.seen[mark:])
        time.sleep(1.5)

        mark = len(guest.seen)
        switch = place(r"preferences lock switch at (\d+),(\d+)", 0)
        if switch:
            click(*switch)
        sheet = K.wait_line(guest, r"wm: the at_boot_off sheet \(preferences\)", mark, 20)
        time.sleep(1)
        guest.sendkey("esc")
        closed = K.wait_line(guest, r"wm: the sheet closed", mark, 20)
        check(sheet is not None and closed is not None
              and "at_boot_off sheet done" not in guest.seen[mark:],
              "the turning-off sheet did not show and close on Escape", guest.seen[mark:])
        os.environ["KOSMOS_PASSWORD"] = NEW if not control else PASSWORD
        said = S.connect(telnet).run("locktest state").decode(errors="replace")
        check(", at boot" in said, "Escape turned signing in at boot off", said)
        time.sleep(1)

        # 3. Measure: the cost of a check, measured here.
        mark = len(guest.seen)
        at = press("measure", 0)
        cost = state(r"open, a person, at boot on, a check ([1-9]\d*) ms", mark, 60)
        check(at is not None and cost is not None, "Measure did not show what a check costs",
              guest.seen[mark:])
        time.sleep(1.5)

        # 4. Remove..., and the page says there is none.
        mark = len(guest.seen)
        at = press("remove", 0)
        sheet = K.wait_line(guest, r"wm: the remove sheet \(preferences\)", mark, 20)
        check(at is not None and sheet is not None, "Remove... did not show its sheet",
              guest.seen[mark:])
        time.sleep(1)
        K.typed(guest, NEW)
        guest.sendkey("ret")
        gone = K.wait_line(guest, r"wm: the remove sheet done", mark, 90)
        check(gone is not None, "the password did not remove it", guest.seen[mark:])
        none = state(r"none,", mark, 15)
        back = place(r"preferences lock button: set at (\d+),(\d+)", mark, 15)
        check(none is not None and back is not None,
              "the page did not say there is no password, with Set Password...",
              guest.seen[mark:])
        time.sleep(1.5)

        # 5. Over the network: the host key, a key let in, and removed.
        host = re.search(r"sshd: on port \d+, at \S+, host key (\S+)", guest.seen)
        page = re.findall(r"preferences ssh: host (\S+), 0 keys let in", guest.seen)
        check(host is not None and page and page[-1] == host.group(1),
              "the page's SSH key was not sshd's", guest.seen[-3000:])
        line = keyline(work)
        mark = len(guest.seen)
        field = place(r"preferences ssh field at (\d+),(\d+)", 0)
        if field:
            click(*field)
            time.sleep(0.5)
            typed_line(guest, line)
            guest.sendkey("ret")
        let = K.wait_line(guest, r"wm: ssh key the-mac let in", mark, 30)
        listed = place(r"preferences ssh remove the-mac at (\d+),(\d+)", mark, 20)
        check(field is not None and let is not None and listed is not None
              and re.search(r"preferences ssh: host \S+, 1 key let in", guest.seen[mark:]),
              "a key typed into the field was not let in and listed", guest.seen[mark:])
        time.sleep(1.5)
        mark = len(guest.seen)
        if listed:
            click(*listed)
        out = K.wait_line(guest, r"wm: ssh key the-mac no longer let in", mark, 30)
        empty = K.wait_line(guest, r"preferences ssh: host \S+, 0 keys let in", mark, 20)
        check(out is not None and empty is not None, "Remove did not take the key out",
              guest.seen[mark:])
    finally:
        with open(os.path.join(work, "boot.log"), "w") as f:
            f.write(guest.seen)
        guest.close()

    if fails:
        print("FAIL: %d of %d checks" % (len(fails), checks))
        for f in fails:
            print("  - " + f)
        return 1

    print("PASS: Preferences' Lock page, %d checks (the page as the keyring stands, Change "
          "Password... refusing a wrong old one and taking the right one, the new one at "
          "Super+L, signing in at boot turned on by its switch and a cancelled sheet changing "
          "nothing, a check's cost measured, Remove... and Set Password... back, and the SSH "
          "key and a key let in and removed)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Signing in at boot (`docs/login.md` D18), over three boots of one disk.

  1. **The sheet, with *Sign in automatically* left as it comes - ticked
     since D19**: a full name, the user name made from it, the password
     twice and a hint, then Tab to the tick box, and Return. The window manager says the password
     is set and the person signed in at boot; the disk then holds the lock
     and the machine key both.
  2. **The next boot asks nothing**: the keyring says its person is signed
     in at boot, the window manager says so, and the Deskbar opens with no
     lock before it. Super+L still locks, with a password. Then `locktest
     at-boot off` with a wrong password is refused as wrong, and with the
     right one turns it off; the state no longer says *at boot*, and the
     machine key is gone from the disk.
  3. **The boot after asks again**: the lock at boot, sealed, no Deskbar.

Its control is `--no-tick`: Space unticks the box, so the second boot locks
and step 2 fails.

Usage: run_autologin.py IMAGE [--no-tick]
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
ROOT = os.path.dirname(HERE)
LUA = os.path.join(ROOT, "build", "host", "lua")
KFS = os.path.join(HERE, "kfs.lua")


def listing(disk):
    return subprocess.run([LUA, KFS, "ls", disk, "/Keyring"], check=True, capture_output=True,
                          text=True, cwd=ROOT).stdout


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = "--no-tick" in sys.argv
    fails, checks = [], 0

    def check(ok, what, said=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + (("\n" + said[-1200:]) if said else ""))

    work = scratch.directory("autologin")
    disk = os.path.join(work, "disk.img")
    subprocess.run([LUA, KFS, "create", disk, "32"], check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R                              # noqa: E402
    import run_servers as S                                 # noqa: E402

    R.X86_ARGS = R.without_word(R.X86_ARGS, "lock")
    R.QEMU_ARGS = R.without_word(R.QEMU_ARGS, "lock")
    extra = ["-fw_cfg", "name=opt/kosmos/locktest,string=1"]

    def boot():
        telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
        return S.boot(image, telnet, web, extra=extra), telnet

    # Each boot's whole log, kept beside the disk for whoever reads a failure.
    def keep(guest, n):
        with open(os.path.join(work, "boot%d.log" % n), "w") as f:
            f.write(guest.seen)

    # 1. The sheet, ticked.
    guest, telnet = boot()
    try:
        # As Preferences' Set Password... opens it: no sheet at boot.
        S.password_sheet(guest, telnet)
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
        guest.sendkey("tab")
        if control:                    # ticked unless untouched (D19)
            guest.sendkey("spc")
        guest.sendkey("ret")
        set_ = K.wait_line(guest, r"wm: a password set for this machine, for ([^,\s]+), "
                                  r"with the picture [^,\s]+(, signed in at boot)?", mark, 90)
        check(set_ is not None and set_.group(1) == USER,
              "the sheet did not set a password for its person", guest.seen[mark:])
        check(set_ is not None and set_.group(2) is not None,
              "the person is not signed in at boot after the tick", guest.seen[mark:])
        guest.wait_for("wm: window Deskbar at ", "the bar")
    finally:
        keep(guest, 1)
        guest.close()

    kept = listing(disk)
    check(re.search(r"\block\b", kept) is not None and "machine-key" in kept,
          "the disk does not hold the lock and the machine key both:\n" + kept)

    # 2. Signed in at boot; Super+L still locks; then turned off.
    guest, telnet = boot()
    try:
        guest.wait_for("wm: window Deskbar at ", "the bar, with nothing typed")
        check("keyring: its person is signed in at boot, as they asked: " + USER in guest.seen,
              "the keyring did not say its person is signed in at boot", guest.seen)
        check("wm: signed in at boot, without the password, as asked" in guest.seen,
              "the window manager did not say it signed in at boot", guest.seen)
        check("wm: locked (boot)" not in guest.seen and "first-password sheet" not in guest.seen,
              "the boot showed the lock or the sheet", guest.seen)

        guest.wait_for("telnetd: on port ", "telnetd listening")
        mark = len(guest.seen)
        K.chord(guest, "meta_l", "l")
        locked = K.wait_line(guest, r"wm: locked \(key\), a password", mark, 20)
        check(locked is not None, "Super+L did not lock with a password", guest.seen[mark:])

        # Telnet asks for the password once there is one (login L5).
        os.environ["KOSMOS_PASSWORD"] = PASSWORD
        session = S.connect(telnet)
        said = session.run("locktest state").decode(errors="replace")
        check("state open" in said and ", at boot" in said,
              "the state does not say open and at boot", said)
        said = session.run("locktest at-boot off not-it").decode(errors="replace")
        check("verdict wrong" in said, "a wrong password turned signing in at boot off", said)
        time.sleep(1)
        said = session.run("locktest at-boot off %s" % PASSWORD).decode(errors="replace")
        check("verdict right" in said and ", at boot" not in said,
              "the right password did not turn signing in at boot off", said)
        # diskfs commits a group of writes a second after its first
        # (`docs/diskfs.md`, *Grouped commits*); the machine is not cut off
        # inside that second, which would leave it as it was - safely.
        time.sleep(3)
    finally:
        keep(guest, 2)
        guest.close()

    kept = listing(disk)
    check("machine-key" not in kept, "the machine key is still on the disk:\n" + kept)

    # 3. Asked again.
    guest, _ = boot()
    try:
        locked = K.wait_line(guest, r"wm: locked \(boot\), a password", 0, 120)
        check(locked is not None, "the boot after turning it off did not lock", guest.seen)
        time.sleep(2)
        guest._read_available()
        check("wm: window Deskbar at " not in guest.seen,
              "the desktop started behind the lock", guest.seen)
    finally:
        keep(guest, 3)
        guest.close()

    if fails:
        print("FAIL: %d of %d checks" % (len(fails), checks))
        for f in fails:
            print("  - " + f)
        return 1

    print("PASS: signing in at boot, %d checks (ticked on the sheet, the lock and the machine "
          "key kept, the next boot asks nothing, Super+L still asks, turned off by the password, "
          "and the boot after asks again)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

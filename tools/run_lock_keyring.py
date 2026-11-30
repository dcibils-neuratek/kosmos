#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The keyring sealed under a login password (`docs/login.md`, step L2).

The `lock` and `login` doors are driven by `locktest`, a program the image
serves and init hands both doors only in a boot whose line says
`opt/kosmos/locktest=1`. Each of its runs ends with `locktest-end`, which is
what this waits for; Argon2id over 64 MiB takes seconds under TCG, so the
waits are long and the boots few.

  1. **Set.** A disk with no `/Keyring`: the keyring makes a machine key,
     Mail's door keeps an account, and `locktest set` seals the keyring
     under a password. On the Mac afterwards: `/Keyring/lock` is there and
     `/Keyring/machine-key` is not.
  2. **Sealed, wrong, right, change.** The same disk again: the log says the
     keyring is sealed, Mail's door is not listed the account, `forgot` is
     refused without its boot word, three wrong passwords are counted and
     the hint is shown after them, the fourth try waits, `login`'s CHECK
     says wrong and right, and the right password opens the keyring with
     Mail's entry in it. Then `change`. The lock file now differs; the
     keyring's own file is the same bytes it was after the unlock, since a
     change reseals only the key.
  3. **The new password, and removal.** The old password is wrong, the new
     one right; `remove` puts the machine key back - the same 32 bytes as
     before the password was set - and deletes the lock.
  4. **The power-cut orders**, on disks made here from the files above:
     the lock and the machine key both present with the keyring at place 2
     (SET cut after its commit) opens with the key, and the key goes after
     the next right password; both present with the keyring at place 0 (SET
     cut before its commit, or REMOVE after) is no password at all.
  5. **`lock=forgot`.** A sealed disk booted with the word: a new password
     sets the keyring and its lock aside, byte for byte, and an empty
     keyring is sealed under the new one.

What this does not hold, said: the held GET answered after UNLOCK, which
only smbfs's door can ask with `KEY_WAIT_OPEN` (smbfs is not changed yet);
and the 64-address table's limit, which wants 65 addresses' worth of slow
hashes.

Usage: run_lock_keyring.py IMAGE
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

LUA = os.path.join(ROOT, "build", "host", "lua")
KFS = os.path.join(HERE, "kfs.lua")

MAIL = ("imap://imap.example.com:993", "lena@example.com", "test-only-word")
FIRST, SECOND, FRESH = "kosmos-first-1", "kosmos-second-2", "kosmos-fresh-3"
HINT = "the first of three"

# The keyring file's header: "KOSKEYR1", version 4, then the key place, 4
# bytes little-endian (`keyfile.h`).
PLACE_AT = 12


def kfs(*args):
    return subprocess.run([LUA, KFS, *args], check=True, capture_output=True,
                          text=True, cwd=ROOT).stdout


def get(disk, path, out):
    kfs("get", disk, path, out)
    with open(out, "rb") as f:
        return f.read()


def place_of(keyring):
    return int.from_bytes(keyring[PLACE_AT:PLACE_AT + 4], "little")


class Boot:
    """One boot, typed at: each `run` waits for `locktest-end`, or for the
    text given, after what was there before it was typed."""

    def __init__(self, R, image, timeout=240):
        self.guest = R.Guest(image, timeout)
        self.guest.wait_for("kosmos>", "a prompt")

    def run(self, command, until="locktest-end"):
        since = len(self.guest.seen)
        self.guest.type(command)
        self.guest.wait_for(until, "an answer to '%s'" % command, since + len(command))
        time.sleep(0.2)
        self.guest._read_available()
        return self.guest.seen[since:]

    def close(self):
        try:
            time.sleep(0.5)
            self.guest._read_available()
        finally:
            self.guest.close()
        return self.guest.seen


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/kosmos.elf"
    work = scratch.directory("lock-keyring")
    disk = os.path.join(work, "disk.img")
    fails, checks = [], 0

    def check(ok, what, said=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + (("\n" + said[-800:]) if said else ""))

    def path(name):
        return os.path.join(work, name)

    kfs("create", disk, "32")
    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                              # noqa: E402

    R.extra_args(image, ["-fw_cfg", "name=opt/kosmos/locktest,string=1"])
    plain = list(R.X86_ARGS), list(R.QEMU_ARGS)

    # 1. Set.
    b = Boot(R, image)
    try:
        said = b.run("locktest state")
        check("locktest: state none" in said, "a disk without a lock is not 'none'", said)
        b.run("mailpass keep %s %s %s Lena" % MAIL, "mailpass: kept")
        said = b.run("locktest set ab")
        check("locktest: error 8" in said, "a two-letter password was not refused as too short",
              said)
        said = b.run("locktest set %s %s" % (FIRST, HINT))
        check("locktest: taken" in said and "locktest: pulsed" in said,
              "SET was not taken and pulsed", said)
        check("state open, verdict right" in said, "SET did not leave the keyring open", said)
        check(re.search(r"passes ([2-9]|\d\d+), memory 65536", said) is not None,
              "the lock is not 64 MiB with at least two passes", said)
        said = b.run("locktest set %s" % SECOND)
        check("locktest: error 4" in said, "a second SET was not refused", said)
    finally:
        log = b.close()
    check("sealed under a password now; the machine key is gone from the disk" in log,
          "the log did not say the keyring was sealed", log)

    listing = kfs("ls", disk, "/Keyring")
    check(re.search(r"\block\b", listing) is not None, "no /Keyring/lock:\n" + listing)
    check("machine-key" not in listing, "the machine key is still on the disk:\n" + listing)
    sealed_keyring = get(disk, "/Keyring/keyring", path("k-sealed"))
    first_lock = get(disk, "/Keyring/lock", path("lock-first"))
    check(place_of(sealed_keyring) == 2, "the keyring's key place is %d, not 2"
          % place_of(sealed_keyring))
    check(first_lock[:8] == b"KOSLOCK1", "the lock does not begin KOSLOCK1")
    check(HINT.encode() in first_lock, "the hint is not in the lock, in the clear")
    check(FIRST.encode() not in first_lock and FIRST.encode() not in sealed_keyring,
          "the password itself is on the disk")

    # 2. Sealed, wrong, right, change.
    b = Boot(R, image)
    try:
        said = b.run("locktest state")
        check("locktest: state sealed" in said, "the second boot is not sealed", said)
        check(", hint" not in said, "the hint was shown before any wrong try", said)
        said = b.run("mailpass", "mailpass:")
        b.run("locktest state")         # the prompt's next answer: mailpass has said all
        check("lena@example.com" not in said, "Mail's door listed an account while sealed", said)
        said = b.run("locktest forgot %s" % FRESH)
        check("locktest: error 10" in said, "FORGOT was not refused without lock=forgot", said)

        for n in (1, 2, 3):
            said = b.run("locktest unlock wrong-%d" % n)
            check("verdict wrong, tries %d" % n in said, "wrong try %d was not counted" % n, said)
        check(", hint " + HINT in said, "the hint was not shown after three wrong tries", said)
        said = b.run("locktest unlock %s" % FIRST)
        check(re.search(r"locktest: error 5, tries 3, wait [1-5]\b", said) is not None,
              "the fourth try did not have to wait", said)

        said = b.run("locktest check not-it 10.0.2.9")
        check("locktest: wrong, tries 1" in said, "login's CHECK did not say wrong", said)
        said = b.run("locktest check %s 10.0.2.9" % FIRST)
        check("locktest: right" in said, "login's CHECK did not say right", said)
        said = b.run("locktest state")
        check("state sealed" in said, "a right CHECK opened the keyring", said)

        time.sleep(6)                   # the keyboard's five seconds
        said = b.run("locktest unlock %s" % FIRST)
        check("state open, verdict right, tries 0" in said,
              "the right password did not open the keyring", said)
        said = b.run("mailpass", "lena@example.com")
        check("lena@example.com" in said, "Mail's entry is not in the keyring opened", said)
    finally:
        log = b.close()
    check("sealed under the password; it opens when the password is typed" in log,
          "the log did not say the boot was sealed", log)
    check("opened by the password: 1 entry" in log,
          "the log did not say the password opened one entry", log)

    # The change: a boot of its own, so the keyring's bytes before it are
    # the ones on the disk now.
    before_change = get(disk, "/Keyring/keyring", path("k-before-change"))
    b = Boot(R, image)
    try:
        said = b.run("locktest unlock %s" % FIRST)
        check("verdict right" in said, "the first password did not open before the change", said)
        said = b.run("locktest change %s %s new hint" % (FIRST, SECOND))
        check("state open, verdict right" in said, "CHANGE did not succeed", said)
    finally:
        b.close()
    second_lock = get(disk, "/Keyring/lock", path("lock-second"))
    after_change = get(disk, "/Keyring/keyring", path("k-after-change"))
    check(second_lock != first_lock, "the lock is the same after a change")
    check(second_lock[28:44] != first_lock[28:44], "the change kept the salt")
    check(after_change == before_change,
          "the keyring file was rewritten by a change, which reseals only its key")

    # 3. The new password, and removal.
    b = Boot(R, image)
    try:
        said = b.run("locktest unlock %s" % FIRST)
        check("verdict wrong" in said, "the old password still opens", said)
        said = b.run("locktest unlock %s" % SECOND)
        check("state open, verdict right" in said, "the new password does not open", said)
        said = b.run("locktest remove %s" % SECOND)
        check("state none, verdict right" in said, "REMOVE did not leave no password", said)
    finally:
        log = b.close()
    check("the password removed; the machine key is beside the keyring again" in log,
          "the log did not say the password was removed", log)
    listing = kfs("ls", disk, "/Keyring")
    check("machine-key" in listing and re.search(r"\block\b", listing) is None,
          "after REMOVE /Keyring is not the machine key without a lock:\n" + listing)
    key = get(disk, "/Keyring/machine-key", path("key"))
    plain_keyring = get(disk, "/Keyring/keyring", path("k-plain"))
    check(len(key) == 32, "the machine key put back is %d bytes" % len(key))
    check(place_of(plain_keyring) == 0, "after REMOVE the key place is %d"
          % place_of(plain_keyring))

    b = Boot(R, image)
    try:
        said = b.run("mailpass", "lena@example.com")
        check("lena@example.com" in said, "the keyring did not open by its key after REMOVE",
              said)
        said = b.run("locktest state")
        check("state none" in said, "a machine whose password was removed is not 'none'", said)
    finally:
        b.close()

    # 4a. SET cut after its commit: the lock, the machine key, place 2.
    os.remove(disk)
    kfs("create", disk, "32", path("key") + ":/Keyring/machine-key",
        path("k-sealed") + ":/Keyring/keyring", path("lock-first") + ":/Keyring/lock")
    b = Boot(R, image)
    try:
        said = b.run("locktest state")
        check("state open" in said, "a cut SET's keyring did not open with the machine key",
              said)
        said = b.run("locktest unlock %s" % FIRST)
        check("verdict right" in said, "the password did not check on the cut SET's disk", said)
    finally:
        log = b.close()
    check("sealed under a password, with the machine key still beside it" in log,
          "the log did not say the machine key was left beside a lock", log)
    check("the machine key the last change left is gone from the disk" in log,
          "the right password did not finish the removal", log)
    check("machine-key" not in kfs("ls", disk, "/Keyring"),
          "the machine key is still there after the right password")

    # 4b. SET cut before its commit (or REMOVE after): place 0 and a lock.
    os.remove(disk)
    kfs("create", disk, "32", path("key") + ":/Keyring/machine-key",
        path("k-plain") + ":/Keyring/keyring", path("lock-first") + ":/Keyring/lock")
    b = Boot(R, image)
    try:
        said = b.run("locktest state")
        check("state none" in said, "a cut SET left a password", said)
    finally:
        log = b.close()
    check("a change of password was cut short; the machine has none" in log,
          "the log did not say the change was cut short", log)
    check(re.search(r"\block\b", kfs("ls", disk, "/Keyring")) is None,
          "the cut SET's lock was not removed")

    # 5. lock=forgot, on the sealed disk of step 1.
    os.remove(disk)
    kfs("create", disk, "32", path("k-sealed") + ":/Keyring/keyring",
        path("lock-first") + ":/Keyring/lock")
    R.X86_ARGS = R.without_word(plain[0], "lock") + ["-fw_cfg", "name=opt/kosmos/lock,string=forgot"]
    R.QEMU_ARGS = R.without_word(plain[1], "lock") + ["-fw_cfg", "name=opt/kosmos/lock,string=forgot"]
    b = Boot(R, image)
    try:
        said = b.run("locktest state")
        check("state sealed" in said and ", forgot" in said,
              "the forgot boot is not sealed and saying lock=forgot", said)
        said = b.run("locktest forgot %s" % FRESH)
        check("state open, verdict right" in said, "FORGOT did not open a new keyring", said)
        said = b.run("mailpass", "kept")
        check("lena@example.com" not in said, "the forgotten keyring's entry is still there",
              said)
    finally:
        log = b.close()
        R.X86_ARGS, R.QEMU_ARGS = plain
    check("(lock=forgot)" in log, "the log did not say the boot may forget", log)
    check("a new password, and an empty keyring sealed under it" in log,
          "the log did not say an empty keyring was sealed", log)

    listing = kfs("ls", disk, "/Keyring")
    kept = re.findall(r"(keyring\.unopened-\d+)", listing)
    kept_lock = re.findall(r"(lock\.unopened-\d+)", listing)
    check(len(kept) == 1 and len(kept_lock) == 1,
          "the keyring and its lock were not each set aside once:\n" + listing)
    if kept and kept_lock:
        check(get(disk, "/Keyring/" + kept[0], path("aside-k")) == sealed_keyring,
              "the set-aside keyring is not the bytes it was")
        check(get(disk, "/Keyring/" + kept_lock[0], path("aside-l")) == first_lock,
              "the set-aside lock is not the bytes it was")
    check("machine-key" not in listing, "FORGOT left a machine key on the disk")

    b = Boot(R, image)
    try:
        said = b.run("locktest unlock %s" % FRESH)
        check("state open, verdict right" in said, "the new password does not open", said)
    finally:
        log = b.close()
    check("opened by the password: 0 entries" in log,
          "the keyring under the new password is not empty", log)

    if fails:
        print("FAIL: %d of %d checks on the lock:\n  %s"
              % (len(fails), checks, "\n  ".join(fails)))
        return 1

    print("PASS: %d checks on the lock (a password set, the machine key gone and the "
          "password nowhere on the disk; a sealed boot refusing Mail's door, three wrong "
          "tries free and the hint after them, the fourth waiting, login's CHECK wrong and "
          "right without opening anything, the right password opening Mail's entry; a "
          "change resealing only the key; removal putting the same key back; both power-cut "
          "orders; lock=forgot setting the keyring and its lock aside byte for byte)"
          % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

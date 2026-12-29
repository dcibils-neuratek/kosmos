#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos signs in to a machine over SSH (`docs/ssh.md`, S8): `ssh` in the
Terminal.

One boot. `sshd` listens on the guest, started by the boot line, and a
password is set; QEMU forwards a port of this computer to it, so the guest
reaching `10.0.2.2` at that port reaches its own `sshd` from outside - the
whole client path, the Network Kit's connection, the transport, the
password and a terminal, against a server that is already held to OpenSSH
by `run_sshd.py`.

Each check is something a person does at the Terminal:

  - `ssh -p P kosmos@10.0.2.2` asks for a grid, and shows the server's key
    as new: the fingerprint `sshd` said it has;
  - `yes`, and the password, typed with no echo: `sshd` lets it in;
  - `hello` typed at the far prompt, and its output drawn in the grid;
  - `exit`: the Terminal back to lines, and `ssh` ended;
  - the key kept in `/Home/Settings/SSH/known_hosts`;
  - a second `ssh`, to a server now known: no question, the password, in;
  - a known host whose key is not the one kept: refused, with the warning,
    and no password ever sent.

Its control is `--wrong`: the first password typed is wrong, three times,
so nobody signs in and the grid never shows `hello`'s output.

Usage: run_sshc.py IMAGE [--wrong]
"""

import os
import base64
import hashlib
import struct
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch  # noqa: E402
PASSWORD = "ssh-lock"
USER = "kosmos"
KNOWN = "/Home/Settings/SSH/known_hosts"

NAMED = {".": "dot", "/": "slash", "-": "minus", " ": "spc", "@": "shift-2",
         "\n": "ret"}


def lua_string(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def keys_for(text):
    out = []

    for ch in text:
        if ch in NAMED:
            out.append(NAMED[ch])
        elif ch.isupper():
            out.append("shift-" + ch.lower())
        else:
            out.append(ch)

    return out


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    control = "--wrong" in sys.argv
    fails, checks = [], 0

    def check(ok, what, said=""):
        nonlocal checks
        checks += 1
        if not ok:
            fails.append(what + (("\n" + said[-1500:]) if said else ""))

    # A fresh /Home and the keyring on, which is where sshd's host key is:
    # the suites' usual boot says `lock=none`. The disk is named before
    # run_screenshot is imported, which reads it then.
    root = os.path.dirname(HERE)
    disk = os.path.join(scratch.directory("sshc"), "disk.img")
    subprocess.run([os.path.join(root, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "32"], check=True, capture_output=True, cwd=root)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R
    import run_servers as S
    import run_lock as K

    R.X86_ARGS = R.without_word(R.X86_ARGS, "lock")
    R.QEMU_ARGS = R.without_word(R.QEMU_ARGS, "lock")
    global PASSWORD
    PASSWORD = K.PASSWORD

    telnet, web = scratch.port(), scratch.port()
    sshp = scratch.port()
    guest = S.boot(image, telnet, web, more="hostfwd=tcp::%d-:22" % sshp, extra=[
        "-fw_cfg", "name=opt/kosmos/sshd,string=22",
        "-fw_cfg", "name=opt/kosmos/locktest,string=1",
    ])
    user = USER

    def type_keys(text):
        for k in keys_for(text):
            guest.sendkey(k)

    def terminal(line, mark):
        session.put(('local r = fs.send("/Running/wm", { type = "launch", '
                     'program = "/Kosmos/Apps/terminal.lua", args = %r })\n'
                     'print("TERM " .. tostring(r and r.ok))\n' % line).encode(),
                    "/Temporary/open.lua")
        session.run("/Temporary/open.lua")
        return K.wait_line(guest, r"wm: window Terminal at (\d+),(\d+) (\d+)x(\d+)", mark, 30)

    def grid_rows(mark):
        rows = {}
        guest._read_available()
        for m in re.finditer(r"terminal grid (\d+): (.*?)\r?\n", guest.seen[mark:]):
            rows[int(m.group(1))] = m.group(2)
        return "\n".join(rows[r] for r in sorted(rows))

    # Signed in: the far shell's first program, `neofetch`, noted by sshd -
    # a session runs nothing before the password is let in.
    def wait_signed(mark, seconds):
        return K.wait_line(guest, r"sshd: 10\.0\.2\.2  neofetch", mark, seconds)

    def fingerprint_of(hexkey):
        blob = b"".join(struct.pack(">I", len(x)) + x
                        for x in (b"ssh-ed25519", bytes.fromhex(hexkey)))
        return "SHA256:" + base64.b64encode(hashlib.sha256(blob).digest()).decode().rstrip("=")

    try:
        # The machine's password, set on the sheet as Preferences' Set
        # Password... opens it: no password is the default.
        S.password_sheet(guest, telnet)
        time.sleep(2)
        for ch in K.FULL:
            guest.sendkey("shift-" + ch.lower() if ch.isupper() else {" ": "spc"}.get(ch, ch))
        guest.sendkey("tab")
        guest.sendkey("tab")
        K.typed(guest, PASSWORD)
        guest.sendkey("tab")
        K.typed(guest, PASSWORD)
        guest.sendkey("tab")
        K.typed(guest, K.HINT)
        guest.sendkey("ret")
        set_ = K.wait_line(guest, r"wm: a password set for this machine, for ([^,\s]+)", 0, 90)
        check(set_ is not None, "the sheet did not set a password", guest.seen[-2000:])
        user = set_.group(1) if set_ else USER
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        os.environ["KOSMOS_PASSWORD"] = PASSWORD
        said = K.wait_line(guest, r"sshd: on port 22, at \S+, host key (SHA256:\S+)", 0, 60)
        check(said is not None, "sshd did not say it listens, with its key", guest.seen[-3000:])
        fingerprint = said.group(1) if said else "?"
        session = S.connect(telnet)

        # The first connection: the key asked about, the password, a
        # program at the far prompt, and exit.
        mark = len(guest.seen)
        line = "ssh -p %d %s@10.0.2.2" % (sshp, user)
        win = terminal(line, mark)
        check(win is not None, "the Terminal did not open", guest.seen[mark:])
        if win is None:
            raise RuntimeError("no Terminal")

        check(K.wait_line(guest, r"terminal: a grid, \d+ by \d+", mark, 30) is not None,
              "ssh did not ask the Terminal for a grid", guest.seen[mark:])

        time.sleep(4)
        type_keys("yes\n")
        time.sleep(2)

        if control:
            for _ in range(3):
                type_keys("not-it\n")
                time.sleep(2)
        else:
            type_keys(PASSWORD + "\n")

        signed = wait_signed(mark, 30)
        check(signed is not None, "sshd did not let the password in", guest.seen[mark:])

        time.sleep(3)
        type_keys("hello\n")
        time.sleep(3)
        type_keys("exit\n")

        done = K.wait_line(guest, r"terminal: lines again, after a grid", mark, 30)
        check(done is not None, "the Terminal did not go back to lines after exit",
              guest.seen[mark:])
        time.sleep(1)
        shown = grid_rows(mark)
        check("Hello from a process of my own." in shown
              and "sshd: 10.0.2.2  hello" in guest.seen[mark:],
              "hello's output was not drawn in the grid", shown)

        try:
            known = session.get(KNOWN).decode(errors="replace")
        except IOError as e:
            known = "(%s)" % e
        kept = re.search(r"10\.0\.2\.2:%d ([0-9a-f]{64})" % sshp, known)
        check(kept is not None, "the key was not kept in %s: %r" % (KNOWN, known))
        check(kept is not None and fingerprint_of(kept.group(1)) == fingerprint,
              "the key kept is not sshd's %s: %r" % (fingerprint, known))

        # The second: a server now known - no question, straight to the
        # password.
        mark = len(guest.seen)
        terminal(line, mark)
        K.wait_line(guest, r"terminal: a grid, \d+ by \d+", mark, 30)
        time.sleep(4)
        type_keys(PASSWORD + "\n")
        again = wait_signed(mark, 30)
        check(again is not None and "is new to this machine" not in guest.seen[mark:],
              "a known server was asked about, or not signed in to", guest.seen[mark:])
        time.sleep(2)
        type_keys("exit\n")
        K.wait_line(guest, r"terminal: lines again, after a grid", mark, 30)

        # The third: the kept key is not the server's. Refused at once.
        if kept:
            session.put(("10.0.2.2:%d %s\n" % (sshp, "ab" * 32)).encode(), KNOWN)
        mark = len(guest.seen)
        terminal(line, mark)
        done = K.wait_line(guest, r"terminal: lines again, after a grid", mark, 30)
        time.sleep(1)
        shown = grid_rows(mark)
        check(done is not None and "HAS CHANGED" in shown
              and "signed in as" not in guest.seen[mark:],
              "a changed key was not refused with the warning", shown or guest.seen[mark:])

        # The fourth (3 December 2026, the Terminal handed the keyring's
        # `sshclient` door): `ssh --key` prints this computer's key, sshd
        # lets it in, and `ssh` signs in with it - no password asked.
        if kept and not control:
            session.put(("10.0.2.2:%d %s\n" % (sshp, kept.group(1))).encode(), KNOWN)
            mark = len(guest.seen)
            terminal("ssh --key > /Temporary/sshkey.txt", mark)
            printed = ""
            for _ in range(30):
                time.sleep(1)
                try:
                    printed = session.get("/Temporary/sshkey.txt").decode(errors="replace")
                except IOError:
                    printed = ""
                if "SHA256:" in printed:
                    break
            key_line = re.search(r"^(ssh-ed25519 \S+.*)$", printed, re.M)
            check(key_line is not None, "ssh --key printed no key", printed or guest.seen[mark:])
            if key_line:
                session.put(('local r = fs.send("/Running/wm", { type = "ssh_allow", '
                             'line = %s, name = "sshc" })\n'
                             'print("SSHC LETIN " .. tostring(r and r.ok) .. " " '
                             '.. tostring(r and (r.fingerprint or r.error)))\n'
                             % lua_string(key_line.group(1))).encode(), "/Temporary/letin.lua")
                letin = session.run("/Temporary/letin.lua").decode(errors="replace")
                check("SSHC LETIN true" in letin, "sshd did not let this computer's key in", letin)
                mark = len(guest.seen)
                terminal(line, mark)
                K.wait_line(guest, r"terminal: a grid, \d+ by \d+", mark, 30)
                by_key = wait_signed(mark, 40)
                time.sleep(1)
                shown = grid_rows(mark)
                check(by_key is not None and "password:" not in shown,
                      "ssh in the Terminal did not sign in with this computer's key",
                      shown or guest.seen[mark:])
                time.sleep(2)
                type_keys("exit\n")
                K.wait_line(guest, r"terminal: lines again, after a grid", mark, 30)

        # `scp` (`docs/transfer.md` T8): a file up to the guest's own sshd
        # and down again, through the file server and `cp --job`; the server
        # is known by now, so only the password is asked.
        if kept and not control:
            payload = bytes(range(256)) * 1200 + b"scp's end"
            session.put(payload, "/Home/scp-up.bin")

            def scp(words, result):
                mark = len(guest.seen)
                terminal("scp -P %d %s" % (sshp, words), mark)
                # The password is asked for once the server has answered. Keys
                # typed before that are not part of it.
                K.wait_line(guest, r"smbfs: sftp://10\.0\.2\.2:\d+ answered", mark, 40)
                time.sleep(5)
                type_keys(PASSWORD + "\n")
                got = None
                for _ in range(60):
                    time.sleep(1)
                    try:
                        got = session.get(result)
                    except IOError:
                        got = None
                    if got is not None and len(got) == len(payload):
                        break
                return got, mark

            up, mark = scp("/Home/scp-up.bin %s@10.0.2.2:scp-there.bin" % user, "/Home/scp-there.bin")
            check(up == payload, "scp did not copy a file up whole: %r bytes"
                  % (None if up is None else len(up)), guest.seen[mark:][-2000:])
            # Into /Home: a copy job writes `.part` a piece at a time, which
            # /Temporary's ramfs has no request for (roadmap).
            session.run("mkdir /Home/scp-down")
            down, mark = scp("%s@10.0.2.2:/Home/scp-there.bin /Home/scp-down" % user,
                             "/Home/scp-down/scp-there.bin")
            check(down == payload, "scp did not copy a file down whole: %r bytes"
                  % (None if down is None else len(down)), guest.seen[mark:][-2000:])

        # Keys typed while a program is between two reads are its own. This
        # one reads a key and sleeps, so most of the line arrives in between.
        session.put(b"""local got = ""
print("reading keys")
while true do
  local b = fs.raw_keys("/Devices/console")
  if not b then break end
  got = got .. b
  if b:find("[\\r\\n]") then break end
  sys.sleep(60)
end
local first = fs.raw_keys("/Devices/console")
sys.sleep(250)
local line = fs.read("/Devices/console")
fs.write("/Temporary/slow-keys", (got:gsub("[\\r\\n]", "")) .. " " .. first .. tostring(line))
""", "/Home/slowkeys.lua")
        mark = len(guest.seen)
        terminal("/Home/slowkeys.lua", mark)
        time.sleep(4)
        type_keys("between-reads\n")
        time.sleep(5)
        type_keys("then-a-line\n")
        got = None
        until = time.monotonic() + 15
        while got is None and time.monotonic() < until:
            time.sleep(0.5)
            try:
                got = session.get("/Temporary/slow-keys")
            except IOError:
                pass
        check(got is not None and got.strip() == b"between-reads then-a-line", "keys typed between two reads were not the program's: %r" % got)

        if " died: " in guest.seen:
            at = guest.seen.find(" died: ")
            check(False, "something died: " + guest.seen[at - 80:at + 400])
    finally:
        guest.close()
        os.makedirs("build", exist_ok=True)
        with open("build/sshc-guest.log", "w") as f:
            f.write(guest.seen)

    if fails:
        print("FAIL: %d of %d checks on ssh, the client" % (len(fails), checks))
        for f in fails:
            print("  - " + f)
        return 1

    print("PASS: %d checks on ssh, the client (a grid in the Terminal; the server's key "
          "asked about and kept; the password; hello at the far prompt; exit; a known "
          "server not asked about; a changed key refused; this computer's key "
          "printed by ssh --key and signed in with; scp up and down; keys typed between two reads kept)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Remote Terminal, the SSH client in a window (`docs/sshclient.md`, T1 and
T6's first half).

One boot, as `run_sshc.py` boots it: `sshd` listens on the guest, started
by the boot line, a password is set on the first-password sheet, and QEMU
forwards a port of this computer to it - so the guest reaching `10.0.2.2`
at that port reaches its own `sshd` from outside, the whole client path
against a server already held to OpenSSH by `run_sshd.py`.

Remote Terminal is opened, and everything after is done by each control's
name through the automations' library (`automate.lua`), as a person
presses them - a few lines of Lua at a time, put on the machine and run by
Telnet:

  - New Host..., its fields filled, Save: the host kept in
    `/Home/Settings/Hosts/MacSSH` with its address, port and user, and no
    password in it, then or ever;
  - Connect: the new-key sheet, the fingerprint the one `sshd` said;
  - Connect and Remember: the key kept in `/Home/Settings/SSH/known_hosts`,
    the file the `ssh` program keeps (`knownhosts.lua`);
  - the password sheet, the password, Sign In: `sshd` lets it in;
  - `hello` typed into the session, and its output in the session's grid;
  - Disconnect: the session closed, its tab kept;
  - the recent connection kept;
  - the kept key made wrong, and Connect again: refused at once with the
    changed-key sheet, and nobody signed in.

Its control is `--wrong`: the password typed is wrong, three times, so
nobody signs in and the session never shows `hello`'s output.

Usage: run_remoteterm.py IMAGE [--wrong]
"""

import base64
import hashlib
import os
import random
import re
import struct
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

HOST = "MacSSH"
HOSTS = "/Home/Settings/Hosts"
KNOWN = "/Home/Settings/SSH/known_hosts"

# What every step starts with: the window, found by its name, and a way
# to say how each press went that this file reads back.
PRELUDE = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local rt, why = auto.app("Remote Terminal")

if not rt then print("RT FAIL the window: " .. tostring(why)) return end

local function try(what, ok, no)
  print((ok and "RT ok " or "RT FAIL ") .. what .. (ok and "" or (": " .. tostring(no))))
  return ok
end
'''


def fingerprint_of(hexkey):
    blob = b"".join(struct.pack(">I", len(x)) + x
                    for x in (b"ssh-ed25519", bytes.fromhex(hexkey)))
    return "SHA256:" + base64.b64encode(hashlib.sha256(blob).digest()).decode().rstrip("=")


def lua_string(text):
    """`text` as a Lua string literal, whatever it holds."""
    return '"' + "".join("\\%d" % b if b < 32 or b > 126 or b in (34, 92) else chr(b)
                         for b in text.encode()) + '"'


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

    import scratch

    # A fresh /Home and the keyring on, which is where sshd's host key is:
    # the suites' usual boot says `lock=none`. The disk is named before
    # run_screenshot is imported, which reads it then.
    root = os.path.dirname(HERE)
    disk = os.path.join(scratch.directory("remoteterm"), "disk.img")
    subprocess.run([os.path.join(root, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "32"], check=True, capture_output=True, cwd=root)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R
    import run_servers as S
    import run_lock as K

    R.X86_ARGS = R.without_word(R.X86_ARGS, "lock")
    R.QEMU_ARGS = R.without_word(R.QEMU_ARGS, "lock")
    password = K.PASSWORD

    telnet, web = random.randint(20000, 40000), random.randint(40001, 50000)
    sshp = random.randint(50001, 60000)
    guest = S.boot(image, telnet, web, more="hostfwd=tcp::%d-:22" % sshp, extra=[
        "-fw_cfg", "name=opt/kosmos/sshd,string=22",
        "-fw_cfg", "name=opt/kosmos/locktest,string=1",
    ])
    here = "10.0.2.2:%d" % sshp
    session = None

    def step(name, body):
        """`body` run on the machine after the prelude; what it printed."""
        session.put((PRELUDE + body).encode(), "/Temporary/rt-step.lua")
        said = session.run("/Temporary/rt-step.lua").decode(errors="replace")
        bad = [line for line in said.splitlines() if line.startswith("RT FAIL")]
        check(not bad, "%s: %s" % (name, "; ".join(bad)), said)
        return said

    def wait_signed(mark, seconds):
        return K.wait_line(guest, r"sshd: 10\.0\.2\.2  neofetch", mark, seconds)

    try:
        # The machine's password, set on the sheet a fresh /Home opens on.
        guest.wait_for("wm: the first-password sheet (boot)", "the first-password sheet")
        time.sleep(2)
        for ch in K.FULL:
            guest.sendkey("shift-" + ch.lower() if ch.isupper() else {" ": "spc"}.get(ch, ch))
        guest.sendkey("tab")
        guest.sendkey("tab")
        K.typed(guest, password)
        guest.sendkey("tab")
        K.typed(guest, password)
        guest.sendkey("tab")
        K.typed(guest, K.HINT)
        guest.sendkey("ret")
        set_ = K.wait_line(guest, r"wm: a password set for this machine, for ([^,\s]+)", 0, 90)
        check(set_ is not None, "the sheet did not set a password", guest.seen[-2000:])
        user = set_.group(1) if set_ else "kosmos"
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        os.environ["KOSMOS_PASSWORD"] = password
        said = K.wait_line(guest, r"sshd: on port 22, at \S+, host key (SHA256:\S+)", 0, 60)
        check(said is not None, "sshd did not say it listens, with its key", guest.seen[-3000:])
        fingerprint = said.group(1) if said else "?"
        session = S.connect(telnet)

        # Remote Terminal, opened as the launcher opens it.
        mark = len(guest.seen)
        session.put(b'local r = fs.send("/Running/wm", { type = "launch", '
                    b'program = "/Kosmos/Apps/remoteterm.lua" })\n'
                    b'print("OPEN " .. tostring(r and r.ok))\n', "/Temporary/open.lua")
        session.run("/Temporary/open.lua")
        opened = K.wait_line(guest, r"wm: window Remote Terminal at", mark, 30)
        check(opened is not None, "Remote Terminal did not open", guest.seen[mark:])
        if opened is None:
            raise RuntimeError("no window")
        time.sleep(2)

        # A host added by its sheet.
        mark = len(guest.seen)
        step("New Host... and Save", r'''
try("New Host...", rt:press("button/New Host\u{2026}"))
try("Name", rt:type("Name", "%s"))
try("Host address", rt:type("Host address", "10.0.2.2"))
try("Port", rt:type("Port", "%d"))
try("User", rt:type("User", "%s"))
try("Save", rt:press("Save"))
''' % (HOST, sshp, user))
        check(K.wait_line(guest, r"remoteterm: host %s saved, %s@10\.0\.2\.2:%d"
                          % (HOST, re.escape(user), sshp), mark, 10) is not None,
              "the host was not saved", guest.seen[mark:])

        # Connect: the key is new to this machine, and is sshd's.
        mark = len(guest.seen)
        step("Connect", 'try("Connect", rt:press("Connect"))\n')
        new = K.wait_line(guest, r"remoteterm: the key of %s is new: (SHA256:\S+)"
                          % re.escape(here), mark, 40)
        check(new is not None and new.group(1) == fingerprint,
              "the new-key sheet's fingerprint is not sshd's %s" % fingerprint, guest.seen[mark:])

        step("Connect and Remember",
             'try("Connect and Remember", rt:press("Connect and Remember"))\n')
        check(K.wait_line(guest, r"remoteterm: the key of %s kept" % re.escape(here),
                          mark, 10) is not None,
              "the key was not kept", guest.seen[mark:])

        # The password, asked only now that the key is proved.
        tries = 3 if control else 1
        for n in range(tries):
            typed = "not-it" if control else password
            step("Password and Sign In (%d)" % (n + 1), '''
try("Password", rt:type("Password", %s))
try("Sign In", rt:press("Sign In"))
''' % lua_string(typed))
            if control and n < tries - 1:
                K.wait_line(guest, r"remoteterm: %s refused a password \(%d\)"
                            % (re.escape(here), n + 1), mark, 20)
                time.sleep(1)

        signed = K.wait_line(guest, r"remoteterm: signed in to %s as " % re.escape(here),
                             mark, 30)
        check(signed is not None and wait_signed(mark, 30) is not None,
              "sshd did not let the password in", guest.seen[mark:])

        # A command typed into the session, and what it printed, in the grid -
        # once the shell's prompt is there. Typed while the welcome's
        # neofetch still draws, the line goes to neofetch and is lost.
        if signed:
            for _ in range(30):
                said = step("the prompt", 'local t = rt:read("Session") or ""\n'
                            'print(t:find("kosmos" .. "> ", 1, true) and "RT PROMPT" or "RT WAIT")\n')
                if "RT PROMPT" in said:
                    break
                time.sleep(2)
        mark = len(guest.seen)
        shown = ""
        if signed:
            step("hello", 'try("hello typed", rt:type("terminal/Session", "hello\\r"))\n')
            time.sleep(3)
            said = step("the session read", r'''
local text, no = rt:read("Session")
try("the session read", text, no)
print("RT BEGIN")
-- The far shell's prompt is the Telnet session's too: printed as it is,
-- it ends this step early.
print((tostring(text):gsub("kosmos" .. "> ", "kosmos] ")))
print("RT END")
''')
            found = re.search(r"RT BEGIN\r?\n(.*?)RT END", said, re.S)
            shown = found.group(1) if found else ""
        check("Hello from a process of my own." in shown
              and "sshd: 10.0.2.2  hello" in guest.seen[mark:],
              "hello's output was not in the session", shown or guest.seen[mark:])

        # Disconnect, from the session's menu: the tab kept, closed.
        mark = len(guest.seen)
        step("Disconnect", 'try("Disconnect", rt:menu("more", "Disconnect"))\n')
        check(control or K.wait_line(guest, r"remoteterm: closed %s: " % re.escape(here),
                                     mark, 20) is not None,
              "Disconnect did not close the session", guest.seen[mark:])

        # What is on the disk: the host, with no password; the key; recent.
        try:
            kept_host = session.get(HOSTS + "/" + HOST).decode(errors="replace")
        except IOError as e:
            kept_host = "(%s)" % e
        check("10.0.2.2" in kept_host and str(sshp) in kept_host and user in kept_host,
              "the host's file does not say where it is: %r" % kept_host)
        check(password not in kept_host and "password =" not in kept_host
              and "not-it" not in kept_host,
              "a password is in the host's file: %r" % kept_host)

        try:
            known = session.get(KNOWN).decode(errors="replace")
        except IOError as e:
            known = "(%s)" % e
        kept = re.search(r"10\.0\.2\.2:%d ([0-9a-f]{64})" % sshp, known)
        check(kept is not None and fingerprint_of(kept.group(1)) == fingerprint,
              "the key kept is not sshd's %s: %r" % (fingerprint, known))

        if not control:
            try:
                recent = session.get(HOSTS + "/.recent").decode(errors="replace")
            except IOError as e:
                recent = "(%s)" % e
            check(HOST in recent and str(sshp) in recent,
                  "the connection is not among the recent ones: %r" % recent)

        # The kept key made wrong: Connect is refused at once, nothing sent.
        if kept:
            session.put(("10.0.2.2:%d %s\n" % (sshp, "ab" * 32)).encode(), KNOWN)
        mark = len(guest.seen)
        step("Hosts, and Connect again", '''
try("Hosts", rt:choose("Hosts"))
try("Connect", rt:press("Connect"))
''')
        changed = K.wait_line(guest, r"remoteterm: the key of %s HAS CHANGED: (SHA256:\S+); refused"
                              % re.escape(here), mark, 40)
        check(changed is not None and changed.group(1) == fingerprint,
              "a changed key was not refused", guest.seen[mark:])
        step("the changed-key sheet", r'''
try("Forget the Old Key... offered", rt:wait("Forget the Old Key\u{2026}", 10))
try("Close", rt:press("Close"))
''')
        time.sleep(2)
        check("remoteterm: signed in" not in guest.seen[mark:]
              and "sshd: 10.0.2.2  neofetch" not in guest.seen[mark:],
              "somebody signed in past a changed key", guest.seen[mark:])

        if " died: " in guest.seen:
            at = guest.seen.find(" died: ")
            check(False, "something died: " + guest.seen[at - 80:at + 400])
    finally:
        if session:
            session.close()
        guest.close()
        os.makedirs("build", exist_ok=True)
        with open("build/remoteterm-guest.log", "w") as f:
            f.write(guest.seen)

    if control:
        # The control passes when the checks that need the password failed.
        wanted = [f for f in fails if f.startswith(("sshd did not let", "hello's output"))]
        if len(wanted) == 2:
            print("PASS: the control - a wrong password let nobody in (%d checks)" % checks)
            return 0
        print("FAIL: the control signed in, or failed elsewhere")
        for f in fails:
            print("  - " + f)
        return 1

    if fails:
        print("FAIL: %d of %d checks on Remote Terminal" % (len(fails), checks))
        for f in fails:
            print("  - " + f)
        return 1

    print("PASS: %d checks on Remote Terminal (a host added by its sheet and kept with no "
          "password; the new-key sheet with sshd's fingerprint; the key kept; the password "
          "after the key; hello in the session; Disconnect; the recent connection; a changed "
          "key refused with nobody signed in)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

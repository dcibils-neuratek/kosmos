#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Every server of a guest attacked from this Mac (`docs/security.md` X3b).

Telnet, SSH, the web server, the screen, file sharing and chat, all on and with
a password set. `tools/attack.py` holds many silent connections to each, sends
each a line with no end and noise, asks the web server for what is outside its
folder, and types wrong passwords. After each the servers all answer, no
process has gone, and the memory is given back.

Usage: run_attacked.py IMAGE [SEED [SERVER ...]], every server unless some are named
"""

import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import attack                                               # noqa: E402
import run_servers as S                                     # noqa: E402
import scratch                                              # noqa: E402

PASSWORD = "a-fixture-word"
INSIDE = {"telnet": 23, "http": 8080, "vnc": 5900, "ssh": 22, "smb": 445, "chat": 6697}


def main():
    image = sys.argv[1]
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    work = scratch.directory("attacked")
    disk, page = os.path.join(work, "disk.img"), os.path.join(work, "index.html")

    with open(page, "w") as f:
        f.write("<html><body>A page.</body></html>\n")

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"), "create",
                    disk, "32", page + ":/Home/www/index.html", page + ":/Home/Projects/a.html"],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk
    os.environ["KOSMOS_PASSWORD"] = PASSWORD

    import run_screenshot as R                              # reads KOSMOS_DISK

    ports = {name: scratch.port() for name in INSIDE}
    R.extra_args(image, [
        "-netdev", "user,id=net0," + ",".join("hostfwd=tcp:127.0.0.1:%d-:%d" % (ports[n], INSIDE[n])
                                              for n in INSIDE),
        "-device", R.device(image, "net") + ",netdev=net0",
        "-fw_cfg", "name=opt/kosmos/telnetd,string=23",
        "-fw_cfg", "name=opt/kosmos/vnc,string=control",
        "-fw_cfg", "name=opt/kosmos/sshd,string=22",
        "-fw_cfg", "name=opt/kosmos/ircd,string=6697",
        "-fw_cfg", "name=opt/kosmos/locktest,string=1"])
    guest = R.Guest(image, 120)

    try:
        # At the machine's own prompt: a program started over Telnet is not
        # handed file sharing's door.
        guest.wait_for(R.PROMPT, "a prompt")
        for line, said in (("sharing folders Projects:/Home/Projects", "ended, code"),
                           ("sharing account kosmos " + PASSWORD, "ended, code"),
                           ("sharing start kosmos", "smbd: sharing on port 445"),
                           ("locktest set %s the-hint" % PASSWORD, "locktest-end")):
            mark = len(guest.seen)
            guest.type(line)
            guest.wait_for_line(said, line, mark)
        guest.type("wm Astra.desktop")
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        web = S.connect(ports["telnet"])
        web.sock.sendall(b"httpd 8080 /Home/www\r\n")
        for word in ("sshd: on port 22", "smbd: sharing on port 445", "ircd: ", "vncd: on port "):
            guest.wait_for(word, word)

        # What it prints goes to the session that started it.
        web.sock.settimeout(60)
        said = b""
        while b"serving /Home/www" not in said:
            piece = web.sock.recv(4096)
            if not piece:
                raise R.Failure("httpd did not start: %r" % said[-300:])
            said += piece

        found = attack.Attack("127.0.0.1", ports)
        found.all(passwords=True, seed=seed, only=sys.argv[3:])
        found.check("firewall: 10.0.2.2 blocked for " in guest.seen, "the firewall did not say it blocked")
        found.check("Lua error" not in guest.seen and "fault at" not in guest.seen,
                    "a program stopped:\n" + "\n".join(
                        l for l in guest.seen.splitlines() if "error" in l or "fault" in l)[-1500:])
    finally:
        guest.close()

    for f in found.fails:
        print("FAIL: " + f)
    if not found.fails:
        print("PASS: %d checks on every server attacked from outside (silent connections, a line without "
              "end, noise, files outside the web server's folder, wrong passwords; each server answers "
              "after each)" % found.checks)
    return 1 if found.fails else 0


if __name__ == "__main__":
    sys.exit(main())

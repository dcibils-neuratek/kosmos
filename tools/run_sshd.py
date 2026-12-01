#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Mac signs in to a Kosmos machine over SSH (`docs/ssh.md`, S4).

`sshd` on the guest, started by the boot line as a development stick would
start it, and the Mac's own `/usr/bin/ssh` - OpenSSH, unconfigured -
through a port QEMU forwards from this computer.

Each check is something Diego will do from the Mac:

  - the host key: what `ssh` writes into its known hosts is the key the
    guest says it has (`sshd`'s line, `ssh-keys`);
  - a key of the Mac's own, let in by `ssh-keys add`, signing in with no
    password asked;
  - a command and its output; a builtin, `pwd`; a program that fails, and
    its exit status as `ssh`'s own;
  - a line given to a command that reads one, through `ssh`'s stdin;
  - a terminal (`ssh -tt`): the prompt, a line typed and echoed, a
    program's output, Control-C reaching a program that asks, `exit`;
  - the machine's password, through `SSH_ASKPASS`: the right one let in, a
    wrong one refused, and after three wrong from this address the next
    connection told to wait - while a key still signs in;
  - files (S5): `scp` of a megabyte with every byte value there and back,
    `scp -r` of a folder, and `sftp`'s mkdir, put, rename, ls, get, rm and
    rmdir;
  - a key removed with `ssh-keys remove` no longer let in;
  - and nothing dead.

Usage: run_sshd.py IMAGE
"""

import os
import random
import re
import select
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

PASSWORD = "ssh-lock"
USER = "kosmos"

PROBES = {
    "ask.lua": 'print("ASK?")\nprint("GOT " .. tostring(fs.read("/Devices/console")))\n',
    "fail.lua": 'print("FAILING")\nerror("on purpose")\n',
    "spin.lua": ('print("SPINNING")\n'
                 'while not interrupted() do sys.sleep(1) end\n'
                 'print("STOPPED")\n'),
}

results = {}
WORK = None


def ssh_args(port, *more):
    return ["/usr/bin/ssh", "-F", "none", "-p", str(port),
            "-o", "UserKnownHostsFile=" + os.path.join(WORK, "known_hosts"),
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=60", "-o", "IdentityAgent=none",
            "-o", "LogLevel=ERROR", *more]


def with_key(port, *more):
    return ssh_args(port, "-i", os.path.join(WORK, "id_ed25519"), "-o", "IdentitiesOnly=yes",
                    "-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey",
                    *more)


def with_password(port, password, tries=1, *more):
    askpass = os.path.join(WORK, "askpass")

    with open(askpass, "w") as f:
        f.write("#!/bin/sh\necho '%s'\n" % password)
    os.chmod(askpass, 0o700)

    return ssh_args(port, "-o", "PreferredAuthentications=password",
                    "-o", "PubkeyAuthentication=no",
                    "-o", "NumberOfPasswordPrompts=%d" % tries, *more)


def scp_args(port, *more):
    return ["/usr/bin/scp", "-F", "none", "-P", str(port),
            "-o", "UserKnownHostsFile=" + os.path.join(WORK, "known_hosts"),
            "-o", "StrictHostKeyChecking=accept-new", "-o", "IdentityAgent=none",
            "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes",
            "-i", os.path.join(WORK, "id_ed25519"), *more]


# Every byte value, a megabyte of it, and a tail that ends off a boundary.
BLOB = bytes(range(256)) * 4096 + bytes(range(77))


def files_part(port):
    """S5: scp both ways, a folder with -r, and sftp's own commands."""
    import shutil

    up = os.path.join(WORK, "up.bin")
    back = os.path.join(WORK, "back.bin")

    with open(up, "wb") as f:
        f.write(BLOB)
    if os.path.exists(back):
        os.remove(back)

    results["scp_up"] = run(scp_args(port, up, "%s@127.0.0.1:/Home/up.bin" % USER))
    results["scp_down"] = run(scp_args(port, "%s@127.0.0.1:/Home/up.bin" % USER, back))
    results["scp_same"] = os.path.exists(back) and open(back, "rb").read() == BLOB

    tree = os.path.join(WORK, "tree")
    shutil.rmtree(tree, ignore_errors=True)
    os.makedirs(os.path.join(tree, "inner"))
    wanted = {"a.txt": b"first\n", "inner/b.bin": bytes(reversed(BLOB[:70000])),
              "inner/empty": b""}
    for name, data in wanted.items():
        with open(os.path.join(tree, name), "wb") as f:
            f.write(data)

    fetched = os.path.join(WORK, "fetched")
    shutil.rmtree(fetched, ignore_errors=True)
    results["scp_r_up"] = run(scp_args(port, "-r", tree, "%s@127.0.0.1:/Home/" % USER))
    results["scp_r_down"] = run(scp_args(port, "-r", "%s@127.0.0.1:/Home/tree" % USER, fetched))
    same = True
    for name, data in wanted.items():
        path = os.path.join(fetched, name)
        same = same and os.path.exists(path) and open(path, "rb").read() == data
    results["scp_r_same"] = same

    batch = os.path.join(WORK, "batch")
    got = os.path.join(WORK, "got.bin")
    if os.path.exists(got):
        os.remove(got)
    with open(batch, "w") as f:
        f.write("mkdir /Home/made\n"
                "put %s /Home/made/x.bin\n"
                "rename /Home/made/x.bin /Home/made/y.bin\n"
                "ls -l /Home/made\n"
                "get /Home/made/y.bin %s\n"
                "rm /Home/made/y.bin\n"
                "rmdir /Home/made\n"
                "ls /Home\n" % (up, got))
    argv = ["/usr/bin/sftp", "-F", "none", "-P", str(port), "-b", batch,
            "-o", "UserKnownHostsFile=" + os.path.join(WORK, "known_hosts"),
            "-o", "StrictHostKeyChecking=accept-new", "-o", "IdentityAgent=none",
            "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes",
            "-i", os.path.join(WORK, "id_ed25519"), "%s@127.0.0.1" % USER]
    results["sftp"] = run(argv)
    results["sftp_same"] = os.path.exists(got) and open(got, "rb").read() == BLOB


def run(argv, stdin=b"", seconds=120):
    env = dict(os.environ, SSH_ASKPASS=os.path.join(WORK, "askpass"),
               SSH_ASKPASS_REQUIRE="force", DISPLAY=":0")

    try:
        p = subprocess.run(argv, input=stdin, capture_output=True, timeout=seconds, env=env)
        return p.returncode, (p.stdout + p.stderr).decode(errors="replace")
    except subprocess.TimeoutExpired as e:
        return -1, "timed out: %r" % (e.stdout,)


def terminal(port):
    """`ssh -tt`: a terminal at the other end, driven as a person would."""
    p = subprocess.Popen(with_key(port, "-tt", "%s@127.0.0.1" % USER),
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT)
    heard = b""

    def until(text, seconds=60):
        nonlocal heard
        deadline = time.monotonic() + seconds

        while text not in heard and time.monotonic() < deadline:
            ready, _, _ = select.select([p.stdout], [], [], 0.5)

            if ready:
                piece = os.read(p.stdout.fileno(), 4096)

                if not piece:
                    break
                heard += piece

        return text in heard

    def typed(text):
        p.stdin.write(text)
        p.stdin.flush()

    try:
        results["tty_prompt"] = until(b"kosmos> ")
        typed(b"hello\r")
        results["tty_hello"] = until(b"Hello from a process of my own.")
        # A line typed with a key taken back: `pwdd`, Backspace, Return.
        typed(b"pwdd\x7f\r")
        results["tty_backspace"] = until(b"/Home\r\n")
        typed(b"/Home/spin.lua\r")
        results["tty_spinning"] = until(b"SPINNING")
        typed(b"\x03")
        results["tty_stopped"] = until(b"STOPPED")
        until(b"kosmos> ", 20)
        typed(b"exit\r")
        p.wait(timeout=30)
        results["tty_exit"] = p.returncode
    except Exception as e:                  # noqa: BLE001 - said below
        results["tty_error"] = "%s: %s" % (type(e).__name__, e)
        p.kill()

    results["tty"] = heard.decode(errors="replace")


def talk(port, guest_log):
    # Listening a moment after the shell's prompt: QEMU's forward refuses
    # until it is.
    deadline = time.monotonic() + 60
    code, out = -1, ""

    while time.monotonic() < deadline:
        code, out = run(with_key(port, "%s@127.0.0.1" % USER, "hello"), seconds=60)

        if code == 0 or "Connection refused" not in out and "closed" not in out:
            break

        time.sleep(1)

    results["key_code"], results["key"] = code, out

    known = subprocess.run(["/usr/bin/ssh-keygen", "-l", "-f",
                            os.path.join(WORK, "known_hosts")],
                           capture_output=True, text=True).stdout
    results["known"] = known

    results["pwd"] = run(with_key(port, "%s@127.0.0.1" % USER, "pwd"))
    results["fail"] = run(with_key(port, "%s@127.0.0.1" % USER, "/Home/fail.lua"))
    results["ask"] = run(with_key(port, "%s@127.0.0.1" % USER, "/Home/ask.lua"),
                         stdin=b"banana\n")
    results["nothing"] = run(with_key(port, "%s@127.0.0.1" % USER, "no-such-thing"))

    terminal(port)

    results["right"] = run(with_password(port, PASSWORD) + ["%s@127.0.0.1" % USER, "hello"])
    results["wrong"] = run(with_password(port, "not-it") + ["%s@127.0.0.1" % USER, "hello"])

    # Three wrong from this address, and the right one then told to wait;
    # a key is not a password, and still signs in.
    results["three"] = run(with_password(port, "nor-this", 3) + ["%s@127.0.0.1" % USER,
                                                                  "hello"])
    results["waited"] = run(with_password(port, PASSWORD) + ["%s@127.0.0.1" % USER, "hello"])
    results["key_after"] = run(with_key(port, "%s@127.0.0.1" % USER, "hello"))

    files_part(port)

    results["removed"] = run(with_key(port, "%s@127.0.0.1" % USER, "ssh-keys remove mac"))
    results["key_gone"] = run(with_key(port, "%s@127.0.0.1" % USER, "hello"))


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    global WORK

    work = scratch.directory("sshd")
    WORK = work
    disk = os.path.join(work, "disk.img")
    pairs = []

    for name, source in PROBES.items():
        with open(os.path.join(work, name), "w") as f:
            f.write(source)
        pairs.append(os.path.join(work, name) + ":/Home/" + name)

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32", *pairs],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    key = os.path.join(work, "id_ed25519")

    for leftover in (key, key + ".pub", os.path.join(work, "known_hosts")):
        if os.path.exists(leftover):
            os.remove(leftover)

    subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "the-mac",
                    "-f", key], check=True)

    with open(key + ".pub") as f:
        public = f.read().strip()

    import run_network                                      # noqa: E402
    import run_screenshot                                   # noqa: E402

    port = random.randint(20000, 60000)
    fails = []

    def then():
        try:
            talk(port, None)
        except Exception as e:              # noqa: BLE001 - said below
            results["error"] = "%s: %s" % (type(e).__name__, e)

    out = run_network.boot(image, [
        "-netdev", "user,id=net0,hostfwd=tcp::%d-:22" % port,
        "-device", run_screenshot.device(image, "net") + ",netdev=net0",
        "-fw_cfg", "name=opt/kosmos/sshd,string=22",
        "-fw_cfg", "name=opt/kosmos/locktest,string=1",
    ], ["ssh-keys add mac " + public,
        "locktest set %s the-hint" % PASSWORD,
        "ssh-keys"], seconds=300, then=then)

    if "error" in results:
        fails.append("the client stopped: " + results["error"])

    said = re.search(r"sshd: on port 22, at \S+, host key (SHA256:\S+)", out)

    if not said:
        fails.append("sshd did not say it listens, with its host key:\n    " + "\n    ".join(
            l for l in out.splitlines() if "sshd" in l or "ssh-keys" in l))
    elif said.group(1) not in results.get("known", ""):
        fails.append("the host key the Mac was shown is not the one the guest has: "
                     "%s, and the Mac's known hosts say %r" % (said.group(1),
                                                              results.get("known")))

    if "let in: mac SHA256:" not in out:
        fails.append("ssh-keys did not let the Mac's key in:\n    " + "\n    ".join(
            l for l in out.splitlines() if "ssh-keys" in l or "let in" in l))

    if (results.get("key_code") != 0
            or "Hello from a process of my own." not in results.get("key", "")):
        fails.append("the Mac's key did not sign in and run hello: %r %r"
                     % (results.get("key_code"), results.get("key")))

    code, text = results.get("pwd", (None, ""))
    if code != 0 or text.strip() != "/Home":
        fails.append("pwd as a command: %r %r" % (code, text))

    code, text = results.get("fail", (None, ""))
    if code in (0, None, -1, 255) or "FAILING" not in text:
        fails.append("a failing program's exit status did not reach ssh: %r %r" % (code, text))

    code, text = results.get("ask", (None, ""))
    if code != 0 or "GOT banana" not in text:
        fails.append("a command's read did not get ssh's stdin: %r %r" % (code, text))

    code, text = results.get("nothing", (None, ""))
    if code != 127 or "no such program" not in text:
        fails.append("a name that is no program: %r %r" % (code, text))

    for key, what in (("tty_prompt", "the prompt"), ("tty_hello", "a program's output"),
                      ("tty_backspace", "a line edited with Backspace"),
                      ("tty_spinning", "a program started"),
                      ("tty_stopped", "Control-C reaching the program")):
        if not results.get(key):
            fails.append("in a terminal, %s did not arrive: %r%s" % (
                what, results.get("tty", "")[-600:],
                (" (" + results["tty_error"] + ")") if "tty_error" in results else ""))
            break

    if results.get("tty_exit") != 0:
        fails.append("`exit` in a terminal did not end ssh with 0: %r" % results.get("tty_exit"))

    code, text = results.get("right", (None, ""))
    if code != 0 or "Hello from a process of my own." not in text:
        fails.append("the right password did not sign in: %r %r" % (code, text))

    code, text = results.get("wrong", (None, ""))
    if code != 255 or "Permission denied" not in text:
        fails.append("a wrong password was not refused: %r %r" % (code, text))

    code, text = results.get("waited", (None, ""))
    if code != 255 or "try again in" not in text:
        fails.append("after three wrong, the next connection was not told to wait: "
                     "%r %r (the three: %r)" % (code, text, results.get("three")))

    code, text = results.get("key_after", (None, ""))
    if code != 0 or "Hello from a process of my own." not in text:
        fails.append("a key did not sign in while passwords wait: %r %r" % (code, text))

    code, text = results.get("removed", (None, ""))
    if code != 0 or "no longer let in: mac" not in text:
        fails.append("ssh-keys remove: %r %r" % (code, text))

    code, text = results.get("key_gone", (None, ""))
    if code != 255 or "Permission denied" not in text:
        fails.append("a removed key still signed in: %r %r" % (code, text))

    code, text = results.get("scp_up", (None, ""))
    if code != 0:
        fails.append("scp to the guest: %r %r" % (code, text))
    code, text = results.get("scp_down", (None, ""))
    if code != 0 or not results.get("scp_same"):
        fails.append("scp back from the guest did not bring the same %d bytes: %r %r"
                     % (len(BLOB), code, text))

    if (results.get("scp_r_up", (None,))[0] != 0 or results.get("scp_r_down", (None,))[0] != 0
            or not results.get("scp_r_same")):
        fails.append("scp -r of a folder there and back: %r %r"
                     % (results.get("scp_r_up"), results.get("scp_r_down")))

    code, text = results.get("sftp", (None, ""))
    listed = text.split("ls /Home")[-1] if "ls /Home" in text else ""
    if (code != 0 or "y.bin" not in text or not results.get("sftp_same")
            or "made" in listed.replace("/Home/made", "")):
        fails.append("sftp's mkdir, put, rename, ls, get, rm and rmdir: %r %r" % (code, text))

    if " died: " in out:
        fails.append("something died: " + out[out.find(" died: ") - 80:][:400])

    checks = 21

    if fails:
        print("FAIL: %d of %d checks on sshd:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        print("  the guest's sshd lines:\n    " + "\n    ".join(
            l for l in out.splitlines()[-400:]
            if l.startswith(("sshd", "keyring", "ssh-keys", "locktest"))
            or " died" in l or ".lua:" in l))
        return 1

    print("PASS: %d checks on sshd, through the Mac's own ssh (the host key "
          "the Mac was shown is the guest's; a key let in by ssh-keys signs "
          "in; a command's output; pwd; a failure's exit status; ssh's stdin "
          "read; no such program, 127; a terminal's prompt, echo, Backspace, "
          "a program's output and Control-C, and exit; the right password; a "
          "wrong one refused; the wait after three wrong; a key while "
          "passwords wait; scp of %d bytes there and back; scp -r of a folder; "
          "sftp's mkdir, put, rename, ls, get, rm and rmdir; a key removed and "
          "refused; nothing dead)." % (checks, len(BLOB)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos Backlog's way to the Mac, B2 (`docs/backlog.md` 3.2, 3.3).

QEMU with Telnet. `report new` writes three items on the machine, one with
a picture put beside it; `tools/backlog.py pull` copies them, and every
file is compared byte for byte with the machine's. A second pull with
nothing changed fetches nothing; the picture rewritten on the machine is
fetched again and nothing else is. `answer` puts an answer on item 1 and
`report show` prints it; an answer for item 99 is refused and no file
appears; an answer with the state `finished` is refused.

**Control**, `--forgetful`: the second pull is given an empty copy, so it
fetches everything again and the nothing-changed check must fail.

Usage: run_backlog_pull.py IMAGE [--forgetful]
"""

import os
import random
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

FOLDER = "/Home/Backlog"


def main():
    image = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("-") \
        else "build/x86_64/kosmos.elf"
    forgetful = "--forgetful" in sys.argv
    work = scratch.directory("backlog-pull")
    home, other = os.path.join(work, "home"), os.path.join(work, "other")
    fails = []

    def check(ok, what):
        if not ok:
            fails.append(what)

    import run_screenshot as R                                  # noqa: E402
    import run_servers as S                                     # noqa: E402

    if R.machine(image) != "x86_64":
        print("FAIL: run_backlog_pull.py runs on x86-64 only for now")
        return 1

    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    for d in (home, other):
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "machines"), "w") as f:
            f.write("qemu 127.0.0.1:%d\n" % telnet)

    guest = S.boot(image, telnet, web)

    def tool(*words, at=home):
        r = subprocess.run([sys.executable, os.path.join(HERE, "backlog.py"), "--home", at] + list(words),
                           capture_output=True, text=True, timeout=180)
        return r.returncode, r.stdout

    def fetched(out):
        for line in out.splitlines():
            if line.startswith("backlog: qemu, "):
                return int(line.split()[2])
        return -1

    try:
        guest.wait_for("telnetd: on port ", "telnetd listening")
        s = S.connect(telnet)
        s.put(b"At 1280 by 800 the clock sits over the arcs.\n", "/Temporary/text.md")
        said = [s.run("report new bug The clock covers the arcs --about Deskbar --soon now "
                      "--text /Temporary/text.md").decode(errors="replace"),
                s.run("report new idea A second item").decode(errors="replace"),
                s.run("report new design A third item").decode(errors="replace")]
        check(all("report: added #%d" % (i + 1) in t for i, t in enumerate(said)),
              "report new did not add #1, #2 and #3: %r" % said)
        picture = bytes(range(256)) * 40
        s.put(picture, FOLDER + "/1-1.png")

        code, out = tool("pull")
        check(code == 0 and fetched(out) == 4, "the first pull fetched %d files, not 4:\n%s" % (fetched(out), out))
        for f in ("1.md", "2.md", "3.md", "1-1.png"):
            local = os.path.join(home, "qemu", f)
            have = open(local, "rb").read() if os.path.exists(local) else None
            check(have == s.get(FOLDER + "/" + f), "%s in the copy differs from the machine's" % f)
        check(b"about: Deskbar" in open(os.path.join(home, "qemu", "1.md"), "rb").read(),
              "item 1 lost what it is about")

        code, out = tool("pull", at=other if forgetful else home)
        check(fetched(out) == 0, "a second pull with nothing changed fetched %d files" % fetched(out))

        s.put(picture + b"more", FOLDER + "/1-1.png")
        code, out = tool("pull")
        check(fetched(out) == 1, "after the picture was rewritten the pull fetched %d files, not 1" % fetched(out))
        check(open(os.path.join(home, "qemu", "1-1.png"), "rb").read() == picture + b"more",
              "the rewritten picture was not fetched")

        code, out = tool("answer", "qemu", "1", "--state", "planned", "--where", "roadmap.md, R1-11",
                         "--text", "On the roadmap.")
        check(code == 0 and "answered #1" in out, "the answer to #1 was refused: %s" % out)
        shown = s.run("report show 1").decode(errors="replace")
        check("where: roadmap.md, R1-11" in shown and "On the roadmap." in shown,
              "report show 1 does not have the answer:\n" + shown)
        list_out = s.run("report list").decode(errors="replace")
        check("1 bug planned" in list_out, "report list does not say #1 is planned:\n" + list_out)

        code, out = tool("answer", "qemu", "99", "--state", "read", "--text", "x")
        check(code != 0 and "no item 99" in out, "an answer for #99 was not refused: %s" % out)
        check("99.answers.md" not in s.run("ls " + FOLDER).decode(errors="replace"),
              "a refused answer left a file")
        code, out = tool("answer", "qemu", "2", "--state", "finished", "--text", "x")
        check(code != 0 and "finished" in out, "an answer with the state finished was not refused: %s" % out)

        code, out = tool("pull")
        code, out = tool("list")
        check("qemu #1 bug now planned" in out and "qemu #3 design soon new" in out,
              "the Mac's list is not right:\n" + out)
        s.close()
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the boot stopped: %s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()

    if forgetful:
        if fails:
            print("backlog-pull: control --forgetful failed as it must: %s" % fails[0])
            return 0
        print("backlog-pull: control --forgetful passed, and a control must fail")
        return 1

    if fails:
        for f in fails:
            print("FAIL: " + f)
        return 1

    print("PASS: backlog-pull - three items written by report, pulled and compared byte for byte, "
          "a second pull fetching nothing, a changed picture alone, answers checked and refused")
    return 0


if __name__ == "__main__":
    sys.exit(main())

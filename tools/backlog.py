#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Kosmos Backlog, from the Mac (`docs/backlog.md` 3.3, B2).

  tools/backlog.py pull [MACHINE...]        fetch what is new or changed
  tools/backlog.py list [--open]            every item, every machine, from the copy
  tools/backlog.py show MACHINE N           one item, and the paths of its pictures
  tools/backlog.py answer MACHINE N --state STATE [--where W] [--version V] --text T

The machines are named in `~/Kosmos/backlog/machines`, one a line,
`NAME ADDRESS` (`m700 192.168.1.40`, `qemu localhost:2323`). The copy of
each machine's `/Home/Backlog` is `~/Kosmos/backlog/NAME/`. Both are kept
outside the repository: the repository is public, and a screenshot holds
whatever was on the screen.

`pull` runs `report list` on the machine, compares each file's size with
the copy's, and fetches only those that differ; it prints what was new or
changed, and how many files it fetched. `answer` writes the answer to a
file, puts it in `/Temporary`, and runs `report answer` on it.

`--home DIR` puts the copy and the machines file somewhere else, for a suite.
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import kosmos_telnet as T                                   # noqa: E402

LINE = re.compile(r"^(\d+) (\w+) (\w+) (\S+) (.*?) \| (.*)$")


def machines(home):
    out = {}
    path = os.path.join(home, "machines")

    if os.path.exists(path):
        for line in open(path):
            parts = line.split()
            if len(parts) == 2 and not parts[0].startswith("#"):
                out[parts[0]] = parts[1]

    return out


def listing(session):
    """`report list`, as { number: (kind, state, changed, {file: size}, title) }."""
    items = {}

    for line in session.run("report list").decode(errors="replace").splitlines():
        m = LINE.match(line.strip())
        if m:
            files = dict((f.rsplit("=", 1)[0], int(f.rsplit("=", 1)[1]))
                         for f in m.group(5).split() if "=" in f)
            items[int(m.group(1))] = (m.group(2), m.group(3), m.group(4), files, m.group(6))

    return items


def pull(home, name, address):
    copy = os.path.join(home, name)
    os.makedirs(copy, exist_ok=True)
    session = T.Session(address)
    fetched = 0

    try:
        for n, (kind, state, changed, files, title) in sorted(listing(session).items()):
            new = False

            for f, size in sorted(files.items()):
                local = os.path.join(copy, f)

                if os.path.exists(local) and os.path.getsize(local) == size:
                    continue

                data = session.get("/Home/Backlog/" + f)
                with open(local, "wb") as out:
                    out.write(data)
                fetched += 1
                new = True

            if new:
                print("%s #%d %s %s - %s" % (name, n, kind, state, title))
    finally:
        session.close()

    print("backlog: %s, %d files fetched" % (name, fetched))
    return fetched


def read_item(path):
    head, body = {}, []
    if not os.path.exists(path):
        return head, ""
    lines = open(path, encoding="utf-8").read().split("\n")
    i = 0
    while i < len(lines) and re.match(r"^[\w_]+:", lines[i]):
        k, v = lines[i].split(":", 1)
        head[k] = v.strip()
        i += 1
    return head, "\n".join(lines[i:]).strip()


def main(argv):
    home = os.path.expanduser("~/Kosmos/backlog")

    if "--home" in argv:
        at = argv.index("--home")
        home = argv[at + 1]
        del argv[at:at + 2]

    if len(argv) < 2:
        print(__doc__)
        return 2

    verb, rest = argv[1], argv[2:]
    known = machines(home)

    if verb == "pull":
        names = rest or sorted(known)
        if not names:
            print("backlog: no machines in %s/machines" % home)
            return 1
        for name in names:
            if name not in known:
                print("backlog: no machine %s in %s/machines" % (name, home))
                return 1
            pull(home, name, known[name])
        return 0

    if verb == "list":
        for name in sorted(os.listdir(home)) if os.path.isdir(home) else []:
            folder = os.path.join(home, name)
            if not os.path.isdir(folder):
                continue
            for f in sorted((f for f in os.listdir(folder) if re.match(r"^\d+\.md$", f)),
                            key=lambda f: int(f[:-3])):
                head, _ = read_item(os.path.join(folder, f))
                answered, _ = read_item(os.path.join(folder, f[:-3] + ".answers.md"))
                state = answered.get("state") or head.get("state", "new")
                if "--open" in rest and state in ("done", "withdrawn"):
                    continue
                print("%s #%s %s %s %s - %s" % (name, f[:-3], head.get("kind", "?"),
                                               head.get("soon", "soon"), state, head.get("title", "")))
        return 0

    if verb == "show" and len(rest) == 2:
        folder = os.path.join(home, rest[0])
        for f in (rest[1] + ".md", rest[1] + ".answers.md"):
            path = os.path.join(folder, f)
            if os.path.exists(path):
                print(open(path, encoding="utf-8").read())
        for f in sorted(os.listdir(folder)):
            if f.startswith(rest[1] + "-") or f == rest[1] + ".log":
                print("file: " + os.path.join(folder, f))
        return 0

    if verb == "answer" and len(rest) >= 2:
        name, n = rest[0], rest[1]
        opts = {}
        i = 2
        while i < len(rest) - 1:
            if rest[i].startswith("--"):
                opts[rest[i][2:]] = rest[i + 1]
                i += 2
            else:
                i += 1
        if name not in known or "state" not in opts:
            print("backlog: answer needs a known machine and --state")
            return 1
        text = "".join("%s: %s\n" % (k, opts[k]) for k in ("state", "where", "version") if k in opts)
        text += "\n" + opts.get("text", "") + "\n"
        session = T.Session(known[name])
        try:
            session.put(text.encode(), "/Temporary/backlog-answer.md")
            said = session.run("report answer %s /Temporary/backlog-answer.md" % n).decode(errors="replace")
        finally:
            session.close()
        print(said.strip())
        return 0 if "answered" in said else 1

    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))

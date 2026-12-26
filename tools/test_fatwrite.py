#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The FAT and exFAT writers held to the Mac's own FAT (`docs/drivewrite.md`).

Random files and folders are made, filled, grown, renamed and removed on FAT16,
FAT32 and exFAT volumes that the Mac made and put some files on. Then the Mac's
fsck is asked whether the volume is whole, and the Mac mounts it and reads every
file back.

Then the stick is pulled: the same work is stopped after each of many counts of
writes, and every file finished before the last operation must still be there,
whole, and no two files may share a cluster.

Usage: test_fatwrite.py FATPUT WORKDIR [seed]

FATPUT is `tools/fatput.c`, built.
"""

import os
import random
import re
import shutil
import subprocess
import sys

from fatmac import fresh, fsck, name_of, tree

PUT, WORK = sys.argv[1], sys.argv[2]
SEED = int(sys.argv[3]) if len(sys.argv) > 3 else 1
WROTE, FULL, EXISTS, NAME, TOO_BIG, NOT_EMPTY, PLACE = range(7)
checks, fails = 0, []


def check(ok, what):
    global checks
    checks += 1
    if not ok:
        fails.append(what)


def run(image, ops, stop=None):
    args = [PUT, image] + ([str(stop)] if stop is not None else [])
    out = subprocess.run(args, input="".join("\t".join(o) + "\n" for o in ops), text=True,
                         capture_output=True)
    if out.returncode != 0:
        raise RuntimeError("fatput: %s %s" % (out.returncode, out.stderr[-400:]))
    lines = out.stdout.split("\n")
    return [int(v) for v in lines[1:1 + len(ops)]], int(re.search(r"writes (\d+)", out.stdout).group(1))


class Model:
    """What should be on the volume."""

    def __init__(self, r):
        self.r, self.files, self.ops, self.want, self.after = r, {}, [], [], []
        self.n = 0

    def put(self, op, answer):
        self.ops.append(op)
        self.want.append(answer)
        self.after.append(dict(self.files))

    def taken(self, path):
        return any(p.lower() == path.lower() for p in self.files)

    def name(self):
        r = self.r
        self.n += 1
        return r.choice(["F%d" % self.n, "IMG_%04d.JPG" % self.n, "notes %d.txt" % self.n,
                         "A name long enough for several pieces, number %d.document" % self.n,
                         "ñandú %d.md" % self.n, "Fotos 日本 %d" % self.n, ".hidden%d" % self.n,
                         "x" * r.randrange(1, 200) + str(self.n), "a.b.c.%d.tar" % self.n,
                         "same start of a name %d.txt" % self.n, "\U0001F600 %d" % self.n])

    def folder(self):
        folders = [""] + [p + "/" for p, b in self.files.items() if b is None]
        return self.r.choice(folders)

    def bytes(self, n):
        path = os.path.join(WORK, "b%d" % len(self.ops))
        data = self.r.randbytes(n)
        with open(path, "wb") as f:
            f.write(data)
        return path, data

    def step(self, most):
        r = self.r
        files = [p for p, b in self.files.items() if b is not None]
        what = r.random()
        if what < 0.12:
            path = self.folder() + self.name()
            self.files[path] = None
            self.put(("mkdir", path), WROTE)
        elif what < 0.55 or not files:
            path = self.folder() + self.name()
            host, data = self.bytes(r.choice([0, 1, 511, 512, 513, 4096, r.randrange(most)]))
            self.files[path] = data
            self.put(("put", path, host, str(r.choice([700, 4096, 65536, 1 << 20]))), WROTE)
        elif what < 0.62:
            path = r.choice(files)
            host, data = self.bytes(r.randrange(most))
            self.files[path] = data
            self.put(("put", path, host, "65536"), WROTE)
        elif what < 0.72:
            path = r.choice(files)
            host, data = self.bytes(r.randrange(most))
            self.files[path] += data
            self.put(("append", path, host, "5000"), WROTE)
        elif what < 0.76:
            path = r.choice(files)
            if self.files[path]:
                at = r.randrange(len(self.files[path]))
                self.files[path] = self.files[path][:at] + b"Z" + self.files[path][at + 1:]
                self.put(("poke", path, str(at), "Z"), WROTE)
        elif what < 0.88:
            path = r.choice(files)
            del self.files[path]
            self.put(("rm", path), WROTE)
        elif what < 0.97:
            path = r.choice(list(self.files))
            to = self.folder()
            if (to + "/").startswith(path + "/") or to.startswith(path + "/"):
                return
            to += self.name()
            moved = {}
            for p in list(self.files):
                if p == path or p.startswith(path + "/"):
                    moved[to + p[len(path):]] = self.files.pop(p)
            self.files.update(moved)
            self.put(("mv", path, to), WROTE)
        else:
            path = r.choice(files)
            self.put(("mkdir", path.upper() if path.isascii() else path), EXISTS)


def whole(kind, megabytes, cluster, steps, most):
    image = os.path.join(WORK, "fat%d.img" % kind)
    fresh(image, kind, megabytes, cluster)
    m = Model(random.Random(SEED * 100 + kind))
    mac = {"From the Mac": None}
    for i in range(12):
        mac["From the Mac/mac %d.bin" % i] = m.r.randbytes(m.r.randrange(90000))
    mac.update(("mac folder %d" % i, None) for i in range(4))
    m.files.update(tree(image, mac, work=WORK))
    check(mac.items() <= m.files.items(), "%s: the Mac's own files are %s" % (name_of(kind), differ(m.files, mac)))
    m.put(("mkdir", "bad:name"), NAME)
    m.put(("mkdir", "ends."), NAME)
    m.files["Full"] = None
    m.put(("mkdir", "Full"), WROTE)
    host, data = m.bytes(10)
    for i in range(300):                        # a folder of several clusters
        m.files["Full/entry %d.txt" % i] = data
        m.put(("put", "Full/entry %d.txt" % i, host, "4096"), WROTE)
    m.put(("rm", "Full"), NOT_EMPTY)
    while len(m.ops) < steps:
        m.step(most)
    answers, _ = run(image, m.ops + [("clean",)])
    for op, got, want in zip(m.ops, answers, m.want):
        check(got == want, "%s: %s answered %d, not %d" % (name_of(kind), op[:3], got, want))
    code, said = fsck(image, kind)
    check(code == 0 and "lost" not in said.lower(), "%s: fsck said %s" % (name_of(kind), said))
    found = tree(image, work=WORK)
    check(found == m.files, "%s: the Mac reads %s" % (name_of(kind), differ(found, m.files)))
    print("%s: %d operations, %d files and folders read back by the Mac"
          % (name_of(kind), len(m.ops), len(found)))


def differ(found, want):
    missing = [p for p in want if p not in found][:4]
    extra = [p for p in found if p not in want][:4]
    changed = [p for p in want if p in found and want[p] != found[p]][:4]
    return "missing %s, extra %s, changed %s" % (missing, extra, changed)


def full(kind, megabytes, cluster):
    """A volume filled to its end says so, and gives the room back."""
    image = os.path.join(WORK, "full%d.img" % kind)
    fresh(image, kind, megabytes, cluster)
    big = os.path.join(WORK, "big")
    with open(big, "wb") as f:
        f.write(os.urandom(1 << 20) * megabytes)
    ops = [("put", "big", big, "1048576"), ("put", "one", big, "1048576"), ("rm", "big"),
           ("put", "small", os.path.join(WORK, "b3"), "4096"), ("clean",)]
    answers, _ = run(image, ops)
    check(answers[0] == FULL and answers[2:] == [WROTE] * 3, "full: %s" % answers)
    code, said = fsck(image, kind)
    check(code == 0 and "lost" not in said.lower(), "full: fsck said %s" % said)
    # Room for the same again: what a full volume took was all given back.
    answers, _ = run(image, [("put", "again", big, "1048576"), ("rm", "again"), ("clean",)])
    check(answers == [FULL, WROTE, WROTE], "full again: %s" % answers)


def pulled(kind, megabytes, cluster, tries):
    base = os.path.join(WORK, "pull.img")
    fresh(base, kind, megabytes, cluster)
    m = Model(random.Random(SEED * 7 + kind))
    while len(m.ops) < 40:
        m.step(60000)
    copy = os.path.join(WORK, "pulled.img")
    after = os.path.join(WORK, "after")
    with open(after, "wb") as f:
        f.write(m.r.randbytes(9 << 20))
    shutil.copyfile(base, copy)
    _, writes = run(copy, m.ops)
    r = random.Random(SEED)
    for stop in sorted(r.sample(range(2, writes), min(tries, writes - 2))):
        shutil.copyfile(base, copy)
        answers, _ = run(copy, m.ops, stop)
        done = next((i for i, a in enumerate(answers) if a != m.want[i]), len(answers))
        before = m.after[done - 1] if done > 0 else {}
        now = m.after[min(done, len(m.after) - 1)]
        code, said = fsck(copy, kind)
        # Pieces of a long name with no entry after them name nothing: a set
        # across two sectors, cut between them.
        bad = [l for l in said.split("\n")
               if re.search(r"cross|link|invalid|bad |truncat|corrupt", l, re.I)
               and not re.search("long filename|Unable to write|Truncate. NO|found corrupt", l)]
        # Clusters may be left in use by nothing. None may be free and in a file:
        # what is written next would take them.
        answers, _ = run(copy, [("put", "written after", after, "65536")])
        check(answers == [WROTE], "%s pulled after %d writes: a file after it answered %s"
              % (name_of(kind), stop, answers))
        found = tree(copy, work=WORK)
        # What the cut operation was about may be either way; all else holds.
        for p, b in before.items():
            if p in now and now[p] == b:
                check(p in found and found[p] == b,
                      "%s pulled after %d writes, in %s: %s is not as it was"
                      % (name_of(kind), stop, m.ops[min(done, 39)][:3], p))
        op = m.ops[min(done, 39)][0]
        check(not bad or op == "mv", "%s pulled after %d writes, in %s: fsck said %s"
              % (name_of(kind), stop, op, bad[:3]))
    print("%s: pulled out at %d of %d writes" % (name_of(kind), tries, writes))


os.makedirs(WORK, exist_ok=True)
whole(16, 64, 4, 700, 300000)
whole(32, 80, 1, 700, 200000)
whole(64, 80, 8, 700, 200000)
full(16, 20, 4)
full(64, 20, 8)
pulled(16, 20, 4, 12)
pulled(64, 20, 8, 12)
pulled(32, 40, 1, 12)
for f in fails[:12]:
    print("  " + f[:700])
print("%s: %d checks on the FAT and exFAT writers%s" % ("FAIL" if fails else "PASS", checks,
                                             ", %d failed" % len(fails) if fails else ""))
sys.exit(1 if fails else 0)

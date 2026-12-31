#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
Fails on a message written in the passive voice (docs/hig.md, section 11).

    python3 tools/test_voice.py [--list] [FILE or FOLDER ...]

Reads the strings in the Lua and C sources and the text pages: what a window,
a notification, a program or a log says. Comments are left out. `--list` prints every one
and passes.
"""

import os
import re
import sys

ROOTS = ["user", "kernel", "arch", "hal", "boot"]
SKIP = ("/upstream/", "/tests/", "test/", "user/include/tables")

# Participles that do not end in "ed".
IRREGULAR = """been begun bound broken brought built bought caught chosen cut
done drawn driven eaten felt found forgotten frozen given gone held hidden
kept known laid led left lent let lost made meant met paid put read reset run
said seen sent set shown shut split spent stolen stuck taken taught thought
thrown told torn understood undone won written heard overwritten withdrawn
rebuilt spoken worn asked""".split()

# Words that end in "ed" and are no participle.
PLAIN = set("""need speed feed seed red bed shed indeed hundred bleed breed
embed exceed proceed succeed led speed used-to""".split())

# States, allowed after "is" and "are" and with nobody named by "by".
STATES = set("""connected disconnected selected installed encrypted locked
unlocked paired damaged closed protected signed muted charged finished
compressed supported limited gone stuck empty""".split())

BE = r"(is|are|was|were|be|been|being|isn't|aren't|wasn't|weren't|gets|get|got)"
ADVERB = r"(?:\s+(?:not|never|always|already|also|still|now|only|just|yet|" \
         r"currently|all|both|then|once|\w+ly))*"
PASSIVE = re.compile(r"\b" + BE + ADVERB + r"\s+(\w+ed|" +
                     "|".join(IRREGULAR) + r")\b(\s+by\b)?", re.I)

ONE = r'"((?:[^"\\\n]|\\.)*)"'
STRING = re.compile(ONE)
LONG = re.compile(r"\[(=*)\[(.*?)\]\1\]", re.S)
LUA = re.compile(ONE + r'((?:\s*\.\.\s*' + ONE + r')*)')
C = re.compile(ONE + r'((?:\s*' + ONE + r')*)')


def passives(text):
    """Returns the passive phrases in one message."""
    out = []
    text = text.replace("\\u{2019}", "'").replace("\u2019", "'")

    for m in PASSIVE.finditer(text):
        be, word, by = m[1].lower(), m[2].lower(), m[3]

        if word in PLAIN:
            continue

        if word in STATES and not by and be in ("is", "are", "isn't", "aren't"):
            continue

        out.append(m[0])

    return out


def messages(path):
    """Yields the line and text of each string, joined where the source is."""
    with open(path, encoding="utf-8", errors="replace") as f:
        source = f.read()

    if path.endswith((".txt", ".page")):
        joined = None
        at = 1

        for block in re.split(r"(\n(?=\S)|\n\s*\n)", source):
            if not re.match(r"\s*(--|#)", block):
                yield at, " ".join(block.split())

            at += block.count("\n")

        return

    if path.endswith(".lua"):
        source = re.sub(r"(?m)^\s*--.*$", "", source)
        joined = LUA

        for m in LONG.finditer(source):
            for i, line in enumerate(m[2].split("\n")):
                yield source.count("\n", 0, m.start()) + 1 + i, line
    else:
        source = re.sub(r"/\*.*?\*/", lambda m: "\n" * m[0].count("\n"),
                        source, flags=re.S)
        joined = C

    for m in joined.finditer(source):
        text = m[1] + "".join(STRING.findall(m[2]))
        yield source.count("\n", 0, m.start()) + 1, text


def sources(roots):
    for root in roots:
        if os.path.isfile(root):
            yield root
            continue

        for folder, _, names in os.walk(root):
            for name in sorted(names):
                path = os.path.join(folder, name)

                if name.endswith((".lua", ".c", ".h", ".txt", ".page")) and \
                        not any(s in path for s in SKIP):
                    yield path


def main():
    args = sys.argv[1:]
    only_list = "--list" in args
    roots = [a for a in args if a != "--list"]
    read = found = 0

    for path in sources(roots or ROOTS):
        for line, text in messages(path):
            read += 1
            bad = passives(text)

            if bad:
                found += 1
                print("%s%s:%d: \"%s\"  [%s]" % ("" if only_list else "  FAIL: ",
                                                 path, line, text, ", ".join(bad)))

    if only_list:
        print("%d of %d messages" % (found, read))
        return 0

    if not roots and read < 10000:
        print("FAIL: only %d strings were read" % read)
        return 1

    if found:
        print("FAIL: %d messages in the passive voice" % found)
        return 1

    print("PASS: %d strings, none in the passive voice" % read)
    return 0


if __name__ == "__main__":
    sys.exit(main())

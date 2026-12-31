#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
The sentences Kosmos can say in another language (docs/languages.md).

    python3 tools/messages.py es              writes user/languages/es/*.txt
    python3 tools/messages.py es --check      fails on a file that is wrong
    python3 tools/messages.py es --missing    counts what has no translation

Finds each sentence in the Lua sources that asked to be translated: a file
with `-- kosmos: words NAME` in its opening comment. Its sentences go in
NAME.txt. A `-- kosmos: says A | B` line names the ones it can't find. A translation stays while its English does. One the code no longer
has moves to the end of the file, after a note.
"""

import glob
import os
import re
import sys

ONE = r'"((?:[^"\\\n]|\\.)*)"'
JOINED = ONE + r'((?:\s*\.\.\s*' + ONE + r')*)'

# tr("..."), tr.count(n, "one", "many"), and every other literal that reads
# as a label: it starts with a capital and nothing is glued to it.
SAID = re.compile(r'\b(?:tr|eth_ask)\((?:[\w.]+, (?:[\w.]+|\{[^}]*\}), |[\w.()]+ and )?\s*' + JOINED)
COUNTED = re.compile(r'\btr\.count\([^"\n]*?,\s*' + ONE + r'\s*,\s*' + ONE)
LABEL = re.compile(JOINED)
CAPITAL = re.compile(r"[A-Z][\w'\u2019-]*[a-z]|[A-Z]{3,}|[A-Z] ")
WORDS = re.compile(r"^-- kosmos: words (\S+)\s*$", re.M)
SAYS = re.compile(r"^-- kosmos: says (.+?)\s*$", re.M)
NAMES = re.compile(r"\{(\w+)\}")
OLD = "# The code no longer has these."


def plain(literal):
    """Returns the text a Lua literal stands for."""
    literal = re.sub(r"\\u\{([0-9a-fA-F]+)\}", lambda m: chr(int(m[1], 16)), literal)
    return literal.replace('\\"', '"').replace("\\\\", "\\")


def uncommented(line):
    """Returns a line without its comment. A string may hold two dashes."""
    for m in re.finditer(r"--", line):
        if len(re.findall(r'(?<!\\)"', line[:m.start()])) % 2 == 0:
            return line[:m.start()]
    return line


def label(source, m, text):
    """Returns whether a literal is a label the kit looks up by itself."""
    before = source[max(0, m.start() - 200):m.start()]
    after = source[m.end():m.end() + 40]
    statement = before.rsplit("\n", 1)[-1]

    return (bool(CAPITAL.match(text)) and "%" not in text and "\\0" not in text
            and not re.search(r"\.\.\s*$", before) and not re.match(r"\s*(\.\.|:)", after)
            and not re.search(r"\bprint\(|\buse\(|\bfs\.\w+\(|\btype ==|\bby_name\b", statement))


def sentences(source):
    """Yields each sentence of one file, in its order."""
    for line in SAYS.findall(source):
        yield from line.split(" | ")

    source = re.sub(r"(?s)\[\[.*?\]\]", '""', source)
    source = "\n".join(uncommented(line) for line in source.split("\n"))
    found = []

    for m in LABEL.finditer(source):
        text = plain(m[1] + "".join(re.findall(ONE, m[2])))

        if label(source, m, text):
            found.append((m.start(1), text))

    for m in SAID.finditer(source):
        found.append((m.start(1), plain(m[1] + "".join(re.findall(ONE, m[2])))))

    for m in COUNTED.finditer(source):
        found.append((m.start(1), plain(m[1]) + " | " + plain(m[2])))

    for _, text in sorted(set(found)):
        if re.search(r"[A-Za-z]{2}", text) and "\\n" not in text:
            yield text


def collect(root):
    """Returns {name: [(file, [sentence, ...]), ...]} for the whole tree."""
    out, seen = {}, {}

    for path in sorted(glob.glob(os.path.join(root, "user", "**", "*.lua"), recursive=True)):
        with open(path, encoding="utf-8") as f:
            source = f.read()

        head = WORDS.search(source)

        if not head:
            continue

        name = head[1]
        had = seen.setdefault(name, set())
        new = []

        for text in sentences(source):
            if text not in had:
                had.add(text)
                new.append(text)

        out.setdefault(name, []).append((os.path.relpath(path, root), new))

    return out


def read(path, language):
    """Returns a language file's translations, and the lines that are wrong."""
    said, bad, english = {}, [], None

    if not os.path.exists(path):
        return said, bad

    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip()
            tag, _, rest = line.partition(" ")
            rest = rest.strip()

            if not line:
                english = None
            elif line.startswith("#") or tag == "counts":
                continue
            elif tag == "en" and rest and english is None:
                english = rest
            elif tag == language and english is not None:
                if rest:
                    said[english] = rest

                    if set(NAMES.findall(english)) != set(NAMES.findall(rest)):
                        bad.append("%s:%d: the values differ: %s" % (path, n, rest))
                english = None
            else:
                bad.append("%s:%d: %s" % (path, n, line))

    # The kit may look up a translation again, so it can't be another sentence.
    for english, text in said.items():
        if said.get(text, text) != text:
            bad.append("%s: \"%s\" is also an English sentence" % (path, text))

    return said, bad


def write(path, language, files, said):
    """Writes a language file, keeping the translations it had."""
    rule = "one-other"

    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            m = re.search(r"^counts\s+(\S+)", f.read(), re.M)
            rule = m[1] if m else rule

    out = ["# Kosmos in %s. Write each translation after \"%s\"." % (language, language),
           "# Keep the names in braces. tools/messages.py writes this list.",
           "counts  " + rule, ""]
    now = set()

    for source, texts in files:
        if texts:
            out += ["# " + source, ""]

        for text in texts:
            now.add(text)
            out += ["en  " + text, (language + "  " + said.get(text, "")).rstrip(), ""]

    old = [t for t in said if t not in now]

    if old:
        out += [OLD, ""]

        for text in old:
            out += ["en  " + text, language + "  " + said[text], ""]

    os.makedirs(os.path.dirname(path), exist_ok=True)

    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(out))


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    flags = [a for a in sys.argv[1:] if a.startswith("--")]

    if not args:
        print(__doc__)
        return 2

    language = args[0]
    root = args[1] if len(args) > 1 else "."
    found = collect(root)
    folder = os.path.join(root, "user", "languages", language)
    wrong, total, done = [], 0, 0

    for name, files in sorted(found.items()):
        path = os.path.join(folder, name + ".txt")
        said, bad = read(path, language)
        texts = [t for _, ts in files for t in ts]
        have = sum(1 for t in texts if t in said)
        wrong += bad
        total += len(texts)
        done += have

        if "--missing" in flags:
            print("%-14s %d of %d" % (name, have, len(texts)))
        elif "--check" not in flags and not bad:
            write(path, language, files, said)

    for line in wrong:
        print("  FAIL: " + line)

    if wrong:
        return 1

    print("PASS: %s: %d of %d sentences in %d files have a translation"
          % (language, done, total, len(found)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

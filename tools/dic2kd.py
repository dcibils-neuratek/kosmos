#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
A Hunspell dictionary, expanded and packed into a word graph for the
Spelling Kit (`user/kits/spell/`, `docs/office.md` O3).

Hunspell ships a language as two files: the `.dic`, a list of stems each
with the flags of the affix rules it takes (`walk/DGS`), and the `.aff`,
those rules (`SFX G e ing e` - drop an e, add "ing", where the stem ends in
e). Hunspell applies the rules at run time in every process. Kosmos applies
them here, once, on the Mac: every form the rules make is written out, and
the whole list is packed into a DAWG - a minimal acyclic word graph, a trie
in which words that share an ending also share the nodes for it. Spanish's
660,574 forms then fit in 469 KB, which the image carries and the kit
reads where they lie, read-only, in every process at once.

What is expanded, of the rules the two dictionaries use:

  - prefixes and suffixes, with their strip, append and condition;
  - the cross product: a prefix and a suffix on the same stem, when both
    say Y;
  - continuation classes (`SFX A r ción/S ar`): a suffix whose own flags
    allow a second suffix on the form it made, or a prefix on it - the
    "twofold" suffixes Spanish uses for plurals of derived nouns;
  - NOSUGGEST: the word is kept, and marked, so it is accepted when typed
    and never offered;
  - FLAG: one ASCII character a flag (the default), or one UTF-8 character
    (`FLAG UTF-8`, Spanish's), or `long` and `num` should another
    dictionary need them.

Not expanded, and said so: compounding. English uses it for ordinals
(1st, 22nd) only, and the kit leaves any token with a digit unchecked;
stems marked ONLYINCOMPOUND or NEEDAFFIX are not words on their own and are
left out, and a FORBIDDENWORD is left out. Spanish declares none of these.

After packing, the graph is read back and every path walked: the build
stops unless it holds exactly the forms it was made from, each with its
NOSUGGEST mark.

The file, all integers little-endian (`user/kits/spell/spell.h` reads it):

  offset  size
   0       4    magic "KD01"
   4       4    edge count E, edge 0 included
   8       4    root: the index of the root node's first edge
  12       4    words: how many forms the graph holds
  16       4    alphabet size A, at most 255
  20      12    the language tag, NUL-padded ("en-US", "es")
  32      4*A   the alphabet: the code points words are made of, ascending;
                symbol s (1..A) is code point alphabet[s - 1]
  32+4A   4*E   the edges

An edge is one 32-bit word:

  bits  0-7    its symbol, 1..A
  bit   8      LAST: the last edge of its node
  bit   9      END: a word ends after taking this edge
  bit  10      NOSUGGEST: that word is not offered as a suggestion
  bits 11-31   the index of the first edge of the node it leads to, or 0
               when that node has no edges (21 bits: two million edges)

A node is its run of edges, in ascending symbol order, the last one marked.
Edge 0 is unused, so that 0 can mean "no node". Looking a word up is a walk
of the graph as long as the word: at each node, a scan of its edges for the
next symbol.

Usage:
  dic2kd.py <lang.aff> <lang.dic> <tag> <out.kd>   the graph
  dic2kd.py --words <lang.aff> <lang.dic>          every form, one a line,
                                                   to compare with unmunch
"""

import re
import struct
import sys

MAGIC = b"KD01"
LAST, END, NOSUGGEST = 1 << 8, 1 << 9, 1 << 10
TARGET_SHIFT, TARGET_MAX = 11, (1 << 21) - 1


class Rule:
    __slots__ = ("strip", "add", "cont", "cond", "cross")

    def __init__(self, kind, strip, add, cont, cond, cross):
        self.strip = strip
        self.add = add
        self.cont = cont
        self.cross = cross
        pattern = "" if cond == "." else cond
        if kind == "SFX":
            self.cond = re.compile("(?:" + pattern + ")$") if pattern else None
        else:
            self.cond = re.compile("(?:" + pattern + ")") if pattern else None

    def suffix(self, word):
        """The form this suffix makes of `word`, or None."""
        if self.strip and not word.endswith(self.strip):
            return None
        if self.cond is not None and not self.cond.search(word):
            return None
        stem = word[: len(word) - len(self.strip)] if self.strip else word
        return stem + self.add if stem or self.add else None

    def prefix(self, word):
        """The form this prefix makes of `word`, or None."""
        if self.strip and not word.startswith(self.strip):
            return None
        if self.cond is not None and not self.cond.match(word):
            return None
        stem = word[len(self.strip):]
        return self.add + stem if stem or self.add else None


class Affixes:
    def __init__(self, path):
        self.flagtype = "char"
        self.sfx = {}
        self.pfx = {}
        self.nosuggest = None
        self.skip = set()              # ONLYINCOMPOUND, NEEDAFFIX, FORBIDDENWORD
        headers = {}

        with open(path, encoding="utf-8") as f:
            lines = f.read().split("\n")

        for line in lines:
            line = line.rstrip("\r")
            if line.startswith("#"):
                continue
            parts = line.split()
            if not parts:
                continue
            key = parts[0]
            if key == "FLAG" and len(parts) > 1:
                self.flagtype = {"UTF-8": "utf8", "long": "long",
                                 "num": "num"}.get(parts[1], "char")
            elif key == "NOSUGGEST" and len(parts) > 1:
                self.nosuggest = self.flags(parts[1])[0]
            elif key in ("ONLYINCOMPOUND", "NEEDAFFIX", "FORBIDDENWORD") \
                    and len(parts) > 1:
                self.skip.add(self.flags(parts[1])[0])
            elif key in ("SFX", "PFX") and len(parts) >= 4:
                flag = self.flags(parts[1])[0]
                if (key, flag) not in headers:
                    # The header: SFX flag cross count.
                    headers[(key, flag)] = parts[2] == "Y"
                    continue
                strip = "" if parts[2] == "0" else parts[2]
                add, _, cont = parts[3].partition("/")
                add = "" if add == "0" else add
                cond = parts[4] if len(parts) > 4 else "."
                rule = Rule(key, strip, add, self.flags(cont) if cont else (),
                            cond, headers[(key, flag)])
                table = self.sfx if key == "SFX" else self.pfx
                table.setdefault(flag, []).append(rule)

    def flags(self, text):
        """A run of flags, as the FLAG line says they are written."""
        if self.flagtype == "long":
            return tuple(text[i:i + 2] for i in range(0, len(text), 2))
        if self.flagtype == "num":
            return tuple(t for t in text.split(",") if t)
        # One character a flag, ASCII or UTF-8 alike once Python decoded
        # it. A flag written with a variation selector after it (Spanish's
        # telephone, U+260E U+FE0F) is its first character: Hunspell's own
        # reading of a rule's header.
        return tuple(text)


def expand(aff, stem, flags):
    """Every form `stem` makes under `flags`: (form, nosuggest) pairs."""
    flags = set(flags)
    if flags & aff.skip:
        return []
    out = [stem]
    suffixed = []                    # (form, rule) of the first suffixes

    for flag in flags:
        for rule in aff.sfx.get(flag, ()):
            w1 = rule.suffix(stem)
            if w1 is None:
                continue
            out.append(w1)
            suffixed.append((w1, rule))
            # Twofold: a suffix the first one's continuation allows.
            for c in rule.cont:
                for rule2 in aff.sfx.get(c, ()):
                    w2 = rule2.suffix(w1)
                    if w2 is not None:
                        out.append(w2)
                # ...or a prefix it allows, on the suffixed form.
                for prule in aff.pfx.get(c, ()):
                    w2 = prule.prefix(w1)
                    if w2 is not None:
                        out.append(w2)

    for flag in flags:
        for prule in aff.pfx.get(flag, ()):
            p = prule.prefix(stem)
            if p is None:
                continue
            out.append(p)
            # The cross product: this prefix on every suffixed form.
            if prule.cross:
                for w1, srule in suffixed:
                    if srule.cross:
                        w2 = prule.prefix(w1)
                        if w2 is not None:
                            out.append(w2)
            # A suffix the prefix's own continuation allows.
            for c in prule.cont:
                for srule in aff.sfx.get(c, ()):
                    w1 = srule.suffix(stem)
                    if w1 is not None:
                        w2 = prule.prefix(w1)
                        if w2 is not None:
                            out.append(w2)

    nosug = aff.nosuggest is not None and aff.nosuggest in flags
    return [(w, nosug) for w in out if w]


def read_dic(aff, path):
    """Every form of every stem, as {form: nosuggest}."""
    words = {}
    with open(path, encoding="utf-8") as f:
        lines = f.read().split("\n")
    # The first line is the stems' count.
    for line in lines[1:]:
        line = line.strip()
        if not line:
            continue
        # Morphological fields follow a tab or a space; neither dictionary
        # has them, but a word never holds one either.
        line = line.split("\t")[0].split(" ")[0]
        # A slash inside a word is written "\/"; the first bare one starts
        # the flags.
        m = re.match(r"((?:\\/|[^/])*)(?:/(.*))?$", line)
        stem = m.group(1).replace("\\/", "/")
        flags = aff.flags(m.group(2)) if m.group(2) else ()
        for form, nosug in expand(aff, stem, flags):
            # Typographic apostrophes are the kit's to fold (ICONV ’ ').
            form = form.replace("’", "'")
            words[form] = words.get(form, True) and nosug
    return words


class Node:
    __slots__ = ("edges", "ident")

    def __init__(self):
        self.edges = []              # [symbol, flags, child]
        self.ident = -1


def build(words, symbol_of):
    """A minimal graph of the words (Daciuk, Mihov, Watson and Watson's
    algorithm for sorted input): the root, and the nodes, in the order
    they were registered."""
    root = Node()
    register = {}
    nodes = []
    unchecked = []                   # (parent, edge index, child)
    previous = ()

    def minimise(down_to):
        while len(unchecked) > down_to:
            parent, ei, child = unchecked.pop()
            key = tuple((s, f, c.ident) for s, f, c in child.edges)
            same = register.get(key)
            if same is not None:
                parent.edges[ei][2] = same
            else:
                child.ident = len(nodes)
                nodes.append(child)
                register[key] = child

    for word, nosug in words:
        syms = tuple(symbol_of[ch] for ch in word)
        common = 0
        for a, b in zip(syms, previous):
            if a != b:
                break
            common += 1
        minimise(common)
        node = unchecked[-1][2] if unchecked else root
        for s in syms[common:]:
            child = Node()
            node.edges.append([s, 0, child])
            unchecked.append((node, len(node.edges) - 1, child))
            node = child
        parent, ei, _ = unchecked[-1]
        parent.edges[ei][1] |= END | (NOSUGGEST if nosug else 0)
        previous = syms

    minimise(0)
    return root, nodes


def pack(words, tag):
    """The graph as the bytes the kit reads."""
    alphabet = sorted({ch for w in words for ch in w})
    if len(alphabet) > 255:
        sys.exit("dic2kd: %d characters in the words; a symbol is a byte"
                 % len(alphabet))
    symbol_of = {ch: i + 1 for i, ch in enumerate(alphabet)}
    ordered = sorted(words.items())
    root, nodes = build(ordered, symbol_of)

    # Every node's edges get a run in the array; children are registered
    # before their parents, so a child's run is always placed first.
    first = {}
    edges = [0]                      # edge 0: unused, so 0 means "none"
    for node in nodes + [root]:
        if not node.edges:
            first[id(node)] = 0
            continue
        first[id(node)] = len(edges)
        for i, (s, f, child) in enumerate(node.edges):
            target = first[id(child)]
            if target > TARGET_MAX:
                sys.exit("dic2kd: more edges than 21 bits can point at")
            last = LAST if i == len(node.edges) - 1 else 0
            edges.append(s | last | f | (target << TARGET_SHIFT))

    if len(edges) - 1 > TARGET_MAX:
        sys.exit("dic2kd: more edges than 21 bits can point at")

    head = MAGIC + struct.pack("<IIII", len(edges), first[id(root)],
                               len(words), len(alphabet))
    head += tag.encode("ascii")[:11].ljust(12, b"\0")
    body = struct.pack("<%dI" % len(alphabet), *(ord(c) for c in alphabet))
    body += struct.pack("<%dI" % len(edges), *edges)
    return head + body, len(nodes) + 1, len(edges)


def verify(data, words):
    """Read the packed graph back and walk every path: it must hold exactly
    the words it was made of, each with its NOSUGGEST mark."""
    nedges, root, count, nalpha = struct.unpack_from("<IIII", data, 4)
    alphabet = struct.unpack_from("<%dI" % nalpha, data, 32)
    edges = struct.unpack_from("<%dI" % nedges, data, 32 + 4 * nalpha)
    found = {}
    stack = [(root, "")]
    while stack:
        node, prefix = stack.pop()
        i = node
        while node:
            e = edges[i]
            word = prefix + chr(alphabet[(e & 0xff) - 1])
            if e & END:
                found[word] = bool(e & NOSUGGEST)
            if e >> TARGET_SHIFT:
                stack.append((e >> TARGET_SHIFT, word))
            if e & LAST:
                break
            i += 1
    if found != words or count != len(words):
        missing = len(set(words) - set(found))
        extra = len(set(found) - set(words))
        sys.exit("dic2kd: the graph does not hold the words: %d missing, "
                 "%d extra, or a NOSUGGEST mark lost" % (missing, extra))


def main(argv):
    if len(argv) == 4 and argv[1] == "--words":
        aff = Affixes(argv[2])
        for w in sorted(read_dic(aff, argv[3])):
            sys.stdout.write(w + "\n")
        return 0
    if len(argv) != 5:
        sys.stderr.write(__doc__)
        return 2
    aff = Affixes(argv[1])
    words = read_dic(aff, argv[2])
    data, nnodes, nedges = pack(words, argv[3])
    verify(data, words)
    with open(argv[4], "wb") as f:
        f.write(data)
    sys.stderr.write("dic2kd: %s: %d forms, %d nodes, %d edges, %d bytes\n"
                     % (argv[3], len(words), nnodes, nedges, len(data)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

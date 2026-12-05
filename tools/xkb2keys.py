#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# A keyboard layout, from xkeyboard-config's files to a Kosmos `.keys` file
# (docs/keys.md, *Layouts as files*).
#
#   python3 tools/xkb2keys.py latam latam basic build/keys/latam.keys
#   python3 tools/xkb2keys.py us-intl us intl build/keys/us-intl.keys
#
# The arguments are the name Kosmos gives the layout, xkb's symbols file and
# variant, and where to write. The files read are the ones vendored under
# assets/xkb/, unmodified: the symbols file and whatever it includes, X's
# keysymdef.h to name each keysym by its code point, and libX11's
# Compose.pre for what each dead key the layout uses makes.
#
# What is written, one line each:
#
#   name Spanish (Latin American)
#   AD01  q  Q  @  Ω  caps          a key by xkb's name, four levels: alone,
#                                   Shift, AltGr, AltGr Shift; then `caps`
#                                   when Caps Lock shifts levels 1 and 2,
#                                   `caps4` when it shifts 3 and 4 as well
#   level3 RALT                     the key that is AltGr
#   dead dead_acute ´               a dead key the layout uses, and the
#                                   accent it types by itself
#   combine dead_acute e é          a dead key, then a character, makes this
#
# A level is the character itself, `U+XXXX` for one that is a space, a
# combining mark or invisible, a dead key's name, or `none`. Combinations are written in the
# order of the `dead` lines, then by the character's code point, and only
# for characters the layout can type; the Keymap Kit refuses a file that
# is out of that order.
#
# One departure from Compose.pre, as docs/keys.md's rules have it: a dead
# key by itself - then Space, or twice - is the accent Compose gives for
# the key twice (´ for dead_acute), where Compose gives an apostrophe for
# dead_acute then Space. Windows types ´ for both, and so does Kosmos.

import os
import re
import sys
import unicodedata

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
XKB = os.path.join(ROOT, "assets", "xkb")


def fail(message):
    sys.stderr.write("xkb2keys: %s\n" % message)
    sys.exit(1)


# keysymdef.h: name -> code point, or None for a keysym with none ----------

def read_keysyms():
    path = os.path.join(XKB, "keysyms", "keysymdef.h")
    pattern = re.compile(r"^#define XK_(\w+)\s+0x([0-9a-fA-F]+)\s*(.*)$")
    names = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            m = pattern.match(line)
            if not m:
                continue
            name, value, rest = m.group(1), int(m.group(2), 16), m.group(3)
            u = re.search(r"U\+([0-9A-Fa-f]{4,6})", rest)
            if u:
                cp = int(u.group(1), 16)
            elif 0x01000000 <= value <= 0x0110FFFF:
                cp = value - 0x01000000
            elif 0x20 <= value <= 0x7E or 0xA0 <= value <= 0xFF:
                cp = value
            else:
                cp = None
            if name not in names:
                names[name] = cp
    return names


KEYSYMS = read_keysyms()


def keysym(name, strict=True):
    """A keysym's name as a code point, ('dead', name), or None."""
    if name.startswith("dead_"):
        return ("dead", name)
    m = re.fullmatch(r"U([0-9A-Fa-f]{4,6})", name)
    if m:
        return int(m.group(1), 16)
    if name in ("NoSymbol", "VoidSymbol"):
        return None
    if name not in KEYSYMS:
        if not strict:
            return None
        fail("a keysym keysymdef.h does not name: %s" % name)
    return KEYSYMS[name]


# A symbols file: its variants and their statements ------------------------

def read_symbols(filename):
    path = os.path.join(XKB, "symbols", filename)
    if not os.path.exists(path):
        fail("no symbols file %s under assets/xkb/symbols" % filename)
    with open(path, encoding="utf-8") as f:
        text = f.read()
    text = re.sub(r"//[^\n]*", "", text)
    variants = {}
    default = None
    for m in re.finditer(r'((?:\w+\s+)*)xkb_symbols\s+"([^"]+)"\s*\{(.*?)\n\};',
                         text, re.S):
        flags, name, body = m.group(1).split(), m.group(2), m.group(3)
        variants[name] = body
        if "default" in flags and default is None:
            default = name
    if default is None and variants:
        default = next(iter(variants))
    return variants, default


def resolve(filename, variant, keys, order, level3, depth=0, base=False):
    """Apply a variant's statements to `keys`, a name -> list of levels.

    `base` is for pc(pc105), which xkb's rules put under every layout
    (`pc+latam`): of it only the keys that type a character are taken -
    Space, and LSGT for a layout that does not say what it types - and not
    its includes, the keypad and the server's keys, which the Keymap Kit
    holds in a table of its own."""
    if depth > 8:
        fail("includes nest too deep at %s(%s)" % (filename, variant))
    variants, default = read_symbols(filename)
    name = variant or default
    if name not in variants:
        fail("%s has no variant %s" % (filename, name))
    body = variants[name]
    statement = re.compile(
        r'include\s+"([^"(]+)(?:\(([^)]+)\))?"'
        r'|key\s+<(\w+)>\s*\{(.*?)\}\s*;', re.S)
    for m in statement.finditer(body):
        if m.group(1):
            if not base:
                resolve(m.group(1), m.group(2), keys, order, level3, depth + 1)
            continue
        key, inside = m.group(3), m.group(4)
        group = re.search(r"\[([^\]]*)\]", inside)
        if not group:
            continue
        syms = [s.strip() for s in group.group(1).split(",") if s.strip()]
        if syms == ["ISO_Level3_Shift"]:
            if not base:
                level3.append(key)
            continue
        new = [keysym(s, strict=not base) for s in syms[:4]]
        if base and all(n is None for n in new):
            continue
        levels = keys.get(key, [None, None, None, None])
        for i, n in enumerate(new):
            levels[i] = n
        if key not in keys:
            order.append(key)
        keys[key] = levels


# Compose.pre: pairs that start with a dead key ----------------------------

def read_compose():
    path = os.path.join(XKB, "compose", "Compose.pre")
    pattern = re.compile(r'^<(dead_\w+)>\s*<(\w+)>\s*:\s*"((?:[^"\\]|\\.)*)"')
    pairs = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            m = pattern.match(line)
            if not m:
                continue
            dead, second = m.group(1), m.group(2)
            result = re.sub(r"\\(.)", r"\1", m.group(3))
            if len(result) != 1:
                continue
            pairs.setdefault((dead, second), ord(result))
    return pairs


# Writing -------------------------------------------------------------------

def token(level):
    if level is None:
        return "none"
    if isinstance(level, tuple):
        return level[1]
    ch = chr(level)
    if unicodedata.category(ch)[0] in "ZCM":
        return "U+%04X" % level
    return ch


def case_pair(a, b):
    if not isinstance(a, int) or not isinstance(b, int) or a == b:
        return False
    ca, cb = chr(a), chr(b)
    return ca.upper() == cb and cb.lower() == ca


def main():
    if len(sys.argv) != 5:
        fail("usage: xkb2keys.py NAME FILE VARIANT OUT")
    layout, filename, variant, out = sys.argv[1:]

    keys, order, level3 = {}, [], []
    resolve("pc", "pc105", keys, order, level3, base=True)
    resolve(filename, variant, keys, order, level3)

    variants, _ = read_symbols(filename)
    title = re.search(r'name\[Group1\]\s*=\s*"([^"]+)"', variants[variant])
    title = title.group(1) if title else layout

    deads, typed = [], set()
    for key in order:
        for level in keys[key]:
            if isinstance(level, tuple) and level[1] not in deads:
                deads.append(level[1])
            elif isinstance(level, int):
                typed.add(level)

    compose = read_compose()
    lines = [
        "# Kosmos keyboard layout %s: %s" % (layout, title),
        "# Made by tools/xkb2keys.py from xkeyboard-config's symbols/%s(%s)"
        % (filename, variant),
        "# and libX11's Compose.pre, vendored in assets/xkb/. Not edited by hand.",
        "name %s" % title,
    ]
    for key in order:
        levels = keys[key]
        tail = ""
        if case_pair(levels[0], levels[1]):
            tail = "  caps4" if case_pair(levels[2], levels[3]) else "  caps"
        lines.append("%-5s %s%s" % (key, "  ".join(token(l) for l in levels), tail))
    for key in level3:
        lines.append("level3 %s" % key)

    for dead in deads:
        alone = compose.get((dead, dead)) or compose.get((dead, "space"))
        if alone is None:
            fail("Compose.pre says nothing %s types by itself" % dead)
        lines.append("dead %s %s" % (dead, token(alone)))
    for dead in deads:
        made = {}
        for (d, second), result in compose.items():
            if d != dead or second.startswith("dead_") or second == "space":
                continue
            base = keysym(second)
            # Two keysyms can be one character (plus and KP_Add): the first
            # Compose.pre lists is kept.
            if isinstance(base, int) and base in typed and base not in made:
                made[base] = result
        for base, result in sorted(made.items()):
            lines.append("combine %s %s %s" % (dead, token(base), token(result)))

    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()

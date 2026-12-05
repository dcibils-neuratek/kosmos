#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# What every key of a layout types, read from xkeyboard-config's files a
# second time, for test_keymap to hold the Keymap Kit to (docs/keys.md, K1).
#
#   python3 tools/xkbref.py latam basic build/keys/latam.ref
#
# This is deliberately not tools/xkb2keys.py. That one writes the `.keys`
# file the kit reads, and a mistake in it would be read back by the kit and
# agreed with. This one shares none of its code: it finds a key's place in
# xkb's keycodes/evdev rather than in the kit's table, and decides what a
# key types with Shift, AltGr and Caps Lock from xkb's key types as
# types/{basic,extra} spell them - a table from modifiers to a level - where
# the kit flips Shift. What it writes is what a person would see:
#
#   level3 100                  the AltGr key, when the layout has one
#   key 30 1 0 41               evdev 30 with Shift, no Caps: "A", as hex UTF-8
#   key 26 0 0 dead:c2b4        a dead key; with Space after it, "´"
#   key 41 2 1 none             types nothing
#   combine 26 0 18 0 c3a9      dead key 26 alone, then 18 alone: "é"
#
# The modifiers are 0 alone, 1 Shift, 2 AltGr, 3 AltGr Shift; then Caps
# Lock, 0 or 1. The base is pc(pc105)'s keys that type characters, as
# xkb's rules put it under every layout (`pc+latam`) - Space and LSGT.

import os
import re
import sys
import unicodedata

XKB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                   "assets", "xkb")


def read(*parts):
    with open(os.path.join(XKB, *parts), encoding="utf-8") as f:
        return f.read()


def codes():
    """xkb's key names -> evdev numbers, from keycodes/evdev."""
    out = {}
    for name, num in re.findall(r"^\s*<(\w+)>\s*=\s*(\d+)\s*;", read("keycodes", "evdev"), re.M):
        out.setdefault(name, int(num) - 8)
    return out


def keysyms():
    table = {}
    for line in read("keysyms", "keysymdef.h").splitlines():
        if not line.startswith("#define XK_"):
            continue
        parts = line.split(None, 3)
        name, value = parts[1][3:], int(parts[2], 16)
        comment = parts[3] if len(parts) > 3 else ""
        m = re.search(r"U\+([0-9A-F]+)", comment, re.I)
        if m:
            table.setdefault(name, chr(int(m.group(1), 16)))
        elif value >> 24 == 1:
            table.setdefault(name, chr(value & 0xFFFFFF))
        elif value < 0x100 and (value >= 0xA0 or 0x20 <= value < 0x7F):
            table.setdefault(name, chr(value))
        else:
            table.setdefault(name, None)
    return table


KS = keysyms()


def sym(name):
    """A character, a ('dead', name), or None."""
    if name.startswith("dead_"):
        return ("dead", name)
    if re.fullmatch(r"U[0-9A-Fa-f]{4,6}", name):
        return chr(int(name[1:], 16))
    return KS.get(name)


def variant_body(filename, variant):
    text = re.sub(r"//.*", "", read("symbols", filename))
    blocks = re.split(r"\bxkb_symbols\b", text)[1:]
    first = None
    for block in blocks:
        name = re.match(r'\s*"([^"]+)"', block).group(1)
        body = block[block.index("{") + 1:]
        body = body[:body.index("\n};")]
        if first is None:
            first = body
        if name == variant:
            return body
    if variant is None:
        # The variant marked default, else the first.
        marked = re.search(r'default[^"]*xkb_symbols\s*"([^"]+)"', text)
        return variant_body(filename, marked.group(1)) if marked else first
    raise SystemExit("xkbref: %s has no variant %s" % (filename, variant))


def apply(filename, variant, keys, level3, base=False):
    body = variant_body(filename, variant)
    for stmt in re.finditer(r'include\s+"(\w+)(?:\((\w+)\))?"|key\s+<(\w+)>\s*\{([^}]*)\}', body):
        if stmt.group(1):
            if not base:
                apply(stmt.group(1), stmt.group(2), keys, level3)
            continue
        name, inside = stmt.group(3), stmt.group(4)
        group = re.search(r"\[([^\]]*)\]", inside)
        names = [n.strip() for n in group.group(1).split(",") if n.strip()]
        if "ISO_Level3_Shift" in names:
            if not base:
                level3.add(name)
            continue
        new = [sym(n) for n in names]
        if base and not any(new):
            continue
        old = keys.get(name, [])
        merged = list(new) + old[len(new):]
        keys[name] = merged


# xkb's key types, as types/basic and types/extra write them: modifiers ->
# level, for Shift (S), Lock (L) and LevelThree (3). A combination not in
# the map is level 1.
TYPES = {
    "ONE_LEVEL": {},
    "TWO_LEVEL": {"S": 2},
    "ALPHABETIC": {"S": 2, "L": 2},
    "FOUR_LEVEL": {"S": 2, "3": 3, "S3": 4},
    "FOUR_LEVEL_ALPHABETIC": {"S": 2, "L": 2, "3": 3, "S3": 4,
                              "L3": 4, "SL3": 3},
    "FOUR_LEVEL_SEMIALPHABETIC": {"S": 2, "L": 2, "3": 3, "S3": 4,
                                  "L3": 3, "SL3": 4},
}


def lower_upper(a, b):
    return (isinstance(a, str) and isinstance(b, str)
            and unicodedata.category(a) == "Ll" and a.upper() == b
            and b.lower() == a)


def type_of(levels):
    """The type xkb chooses by itself for a key's keysyms."""
    lv = (levels + [None] * 4)[:4]
    count = max(i + 1 for i, s in enumerate(lv) if s is not None)
    if count == 1:
        return "ONE_LEVEL"
    if count == 2:
        return "ALPHABETIC" if lower_upper(lv[0], lv[1]) else "TWO_LEVEL"
    if lower_upper(lv[0], lv[1]):
        if lower_upper(lv[2], lv[3]):
            return "FOUR_LEVEL_ALPHABETIC"
        return "FOUR_LEVEL_SEMIALPHABETIC"
    return "FOUR_LEVEL"


def level_for(levels, shift, altgr, caps):
    mapping = TYPES[type_of(levels)]
    mods = ("S" if shift else "") + ("L" if caps else "") + ("3" if altgr else "")
    want = mapping.get(mods)
    if want is None:
        # Modifiers the type does not use are left out, as xkb masks them.
        used = set("".join(mapping))
        mods = "".join(m for m in mods if m in used)
        want = mapping.get(mods, 1)
    lv = (levels + [None] * 4)[:4]
    return lv[want - 1]


def compose_pairs():
    pairs = {}
    for m in re.finditer(r'^<(dead_\w+)>\s*<(\w+)>\s*:\s*"((?:\\.|[^"\\])*)"', read("compose", "Compose.pre"), re.M):
        made = re.sub(r"\\(.)", r"\1", m.group(3))
        if len(made) == 1:
            pairs.setdefault((m.group(1), m.group(2)), made)
    return pairs


def hexed(s):
    return s.encode("utf-8").hex()


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: xkbref.py FILE VARIANT OUT")
    filename, variant, out = sys.argv[1:]
    keys, level3 = {}, set()
    apply("pc", "pc105", keys, level3, base=True)
    apply(filename, variant, keys, level3)
    where = codes()
    pairs = compose_pairs()

    def alone(dead):
        return pairs.get((dead, dead)) or pairs.get((dead, "space"))

    lines = []
    if level3:
        lines.append("level3 %d" % where[sorted(level3)[0]])
    combos = [(0, 0), (1, 0)] + ([(2, 0), (3, 0)] if level3 else [])
    reach = {}      # character -> (code, modifiers), Caps off
    deads = []      # (code, modifiers, name)
    for name in sorted(keys, key=lambda n: where[n]):
        code = where[name]
        for mods in range(4 if level3 else 2):
            for caps in (0, 1):
                s = level_for(keys[name], mods & 1, mods & 2, caps)
                if s is None:
                    text = "none"
                elif isinstance(s, tuple):
                    text = "dead:" + hexed(alone(s[1]))
                    if not caps:
                        deads.append((code, mods, s[1]))
                else:
                    text = hexed(s)
                    if not caps:
                        reach.setdefault(s, (code, mods))
                lines.append("key %d %d %d %s" % (code, mods, caps, text))
    for code, mods, dead in deads:
        for (d, second), made in sorted(pairs.items()):
            if d != dead or second == "space" or second.startswith("dead_"):
                continue
            ch = sym(second)
            if isinstance(ch, str) and ch in reach:
                bcode, bmods = reach[ch]
                lines.append("combine %d %d %d %d %s"
                             % (code, mods, bcode, bmods, hexed(made)))

    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
Every application says what it gives the clipboard, and it is true.

`docs/clipboard.md`, *A static check*. The clipboard suite learns of a
silent application when it boots one; this learns of it before anything is
built, the way `luaglobals.py` learns of a missing global, and runs beside
it in the host's `lua.ok`.

For every Lua file given whose opening comment says `kosmos: application`,
it fails when:

- there is no `copies` line - every application says what it gives, even
  if that is `nothing`;
- `copies` or `pastes` has a word it does not know;
- the file says `copies text` and has no path to answer it: no widget with
  `edit` (a field, an editor, a text, a list), no `on_edit`, and no handling
  of the `copy` event in a loop of its own;
- the file says `copies nothing` or `copies keys` and builds a `ui.field`
  or a `ui.editor`, which would be lying;
- it writes Cut, Copy and Paste rows by hand, when the kit's are the only
  ones - but for the files in `BY_HAND`, each with the step that removes it.

A header and a grep-shaped check, not an analysis of the program: exact
about the one thing it claims, which is what makes "every application"
hold for the next one written.
"""

import re
import sys

APPLICATION = re.compile(r'^--\s*kosmos:\s*application\s*$', re.M)
COPIES = re.compile(r'^--\s*kosmos:\s*copies\s+(.+?)\s*$', re.M)
PASTES = re.compile(r'^--\s*kosmos:\s*pastes\s+(.+?)\s*$', re.M)

KINDS = {"text", "picture", "files"}

# What answers a copy of text: a kit widget with `edit`, the window's
# `on_edit`, the four events handled in a loop of its own, or a kit module
# that does so for it.
ANSWERS = re.compile(
    r'ui\.(field|editor|text|list|columns|tree|cards|search|selection)\b'
    r'|on_edit|"copy"|docview|textedit|mailcompose|ui\.field'
)
WIDGETS = re.compile(r'ui\.(field|editor)\s*[{(]')

# Hand-written Cut, Copy and Paste rows: a menu item whose text is one of
# them. Copy Report and the like are a command of the application's own, and
# so is a button - About This Machine's Copy, which copies the report.
BY_HAND_ROW = re.compile(r'text\s*=\s*"(Cut|Copy|Paste)"')

# Files that still write them, each until the step that gives the kit what
# they copy (`docs/clipboard.md`, *Steps*).
BY_HAND = {
    "tracker.lua": "C5 - files: Tracker's Cut, Copy and Paste move files",
    "terminal.lua": "C4 - the Terminal's grid and its selection",
    "remoteterm.lua": "C4 - the same grid, a session's",
    "chat.lua": "C4 - the conversation's log, a grid of its own",
    "pdfview.lua": "C6 - its own selection, with Find under Edit",
}


def first_block(text):
    """The opening comment: the lines up to the first that is not one."""
    out = []

    for line in text.splitlines():
        if line and not line.startswith("--"):
            break
        out.append(line)

    return "\n".join(out)


def check(path):
    try:
        text = open(path, encoding="utf-8").read()
    except OSError as why:
        return [f"{path}: {why}"]

    head = first_block(text)

    if not APPLICATION.search(head):
        return []

    problems = []
    copies = COPIES.search(head)
    pastes = PASTES.search(head)
    name = path.rsplit("/", 1)[-1]

    if not copies:
        return [f"{path}: an application with no `-- kosmos: copies` line"]

    words = copies.group(1).split()

    if words in (["nothing"], ["keys"]):
        if WIDGETS.search(text):
            problems.append(f"{path}: says `copies {words[0]}` and builds a field or an editor")
    elif not words or any(w not in KINDS for w in words):
        problems.append(f"{path}: `copies {copies.group(1)}` - words are text, picture, files, "
                        "or `nothing`, or `keys`")
    elif "text" in words and not ANSWERS.search(text):
        problems.append(f"{path}: says `copies text` and nothing in it answers a copy")

    if pastes:
        pw = pastes.group(1).split()

        if pw != ["nothing"] and (not pw or any(w not in KINDS for w in pw)):
            problems.append(f"{path}: `pastes {pastes.group(1)}` - words are text, picture, "
                            "files, or `nothing`")

    rows = [l for l in text.splitlines() if BY_HAND_ROW.search(l) and "ui.button" not in l]

    if rows and name not in BY_HAND:
        problems.append(f"{path}: writes Cut, Copy or Paste rows by hand - "
                        "`win:edit_items()` is the kit's")

    return problems


def main(argv):
    problems = []
    seen = 0

    for path in argv[1:]:
        if not path.endswith(".lua"):
            continue

        found = check(path)
        problems += found
        seen += 1

    if problems:
        for p in problems:
            print("clipcheck: " + p)
        print(f"clipcheck: {len(problems)} problem(s) - docs/clipboard.md, A static check")
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

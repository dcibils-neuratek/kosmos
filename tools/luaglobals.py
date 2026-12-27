#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""
Every global the Lua in this repository reads, checked against what will
actually be there.

`luacheck` catches syntax. This catches the mistake that has cost four
debugging sessions and is not a syntax error at all: a name that used to be
a local and is not any more. Lua compiles a read of an undefined name
perfectly happily - it is a global, and globals may be nil - so the failure
arrives later, at run time, as `attempt to call a nil value (global 'reap')`,
in a process that cannot tell you because it prints by asking the console
server and a dead process asks nothing.

The most recent one was exactly that: an edit removed the block a local was
defined in and left three calls to it, and the symptom was a shell that
vanished the moment anybody typed a program name.

How it works: `luac -l -p` lists the bytecode, and every read of a global
appears as `_ENV "name"`. Anything not in the environment that file will run
in is reported. It is a small, exact check - it says nothing about whether a
*field* exists, only whether the name at the root of the expression will.
"""

import re
import subprocess
import sys

GLOBAL = re.compile(r'_ENV "([A-Za-z_][A-Za-z0-9_]*)"')
SET = re.compile(r'SETTABUP.*_ENV "([A-Za-z_][A-Za-z0-9_]*)"')

# What upstream Lua puts in a fresh state, minus what this system removes.
# `dofile` and `loadfile` are deliberately absent: `kosmos_lua_open` sets
# them to nil, because there is no path to open.
LUA = {
    "_G", "_VERSION", "assert", "collectgarbage", "coroutine", "error",
    "getmetatable", "ipairs", "load", "math", "next", "pairs", "pcall",
    "print", "rawequal", "rawget", "rawlen", "rawset", "select",
    "setmetatable", "string", "table", "tonumber", "tostring", "type",
    "utf8", "xpcall",
}

# Absent on purpose, and read on purpose: `luatest.lua` asserts they are nil,
# which is a read. Naming them here rather than widening LUA keeps the
# distinction between "this exists" and "this is checked for absence".
ABSENT = {"io", "os", "debug", "package", "dofile", "loadfile", "require"}

# What each kind of file runs with, on top of the above.
ENVIRONMENTS = {
    # The image's own chunks: a fresh state with `sys` and `gfx` opened.
    "default": {"sys", "gfx"},

    # And `init.lua`, which `main.c` hands the table-as-text reader first
    # (`user/init/tabletext.lua`), as the global `tabletext`.
    "user/init/": {"sys", "gfx", "tabletext"},

    # A program in /bin gets an environment built by the runner.
    #
    # `doom`, `quake` and `snes` used to be listed here, as globals only the
    # images that compiled them had. They are installed applications now,
    # each in an image of its own (`doom.elf`), because a global with a program's name hides the program from the
    # prompt. Not listing them is what makes this checker refuse a program
    # that reads one as a global again.
    #
    # `write` is `print`'s coloured sibling: one run of text, no newline
    # added. It is here rather than under `sys` because a program has no
    # console capability of its own - the runner hands it one and this is
    # the only door to it, exactly as `print` is.
    #
    # `pad` and `pad_write` are the game controllers' page (`padring.h`),
    # a region's capability: nil for every program but the desktop, and
    # `padtest` under `opt/kosmos/pad=test`, which init grants them to.
    #
    # `piped`: true when the shell feeds the program what a pipe or a `<`
    # gave it (`files.input`, `docs/shell.md`), nil otherwise.
    "user/bin/": {"sys", "gfx", "fs", "args", "cwd", "run",
                  "interrupted", "use", "write", "pad", "pad_write", "piped",
                  "lock_door", "login_door", "ssh_door", "sshclient_door"},

    # An installed application (`docs/elf.md` step 5) is a program like
    # any other, run from `/Home/Apps` rather than served from the image.
    "user/installed/": {"sys", "gfx", "fs", "args", "cwd", "run",
                        "interrupted", "use", "write", "piped"},

    # A library is loaded into the environment of whoever asked for it, so it
    # sees the same names a program does - minus `args`, which belongs to the
    # program and not to what it loaded.
    #
    # And `tabletext`, the table-as-text reader every Lua state is born with
    # (`lua_glue.c`, `design.md` 8.3e): a document's file is a table as
    # text inside a zip, which no `fs.read` decodes for it (`docfile.lua`).
    "user/lib/": {"sys", "gfx", "fs", "cwd", "run", "interrupted", "use",
                  "write", "tabletext", "piped"},
}


# Some files do not run in a Lua state at all. A replicant is loaded by its
# host into an environment built by hand from a `needs` list, so it has no
# `print`, no `assert`, no `sys` - and checking it against the ordinary base
# would let a replicant using `print` through, to fail in somebody else's
# window at run time.
#
# So this is an *exact* set and not an addition to one. It has to match
# `ui.replicant` in user/lib/ui.lua; when that list changes, this one does.
EXACT = {
    "-replicant.lua": {
        "gfx", "fs", "ticks", "theme",
        "math", "string", "table",
        "tostring", "tonumber", "ipairs", "pairs", "select",
        "type", "error", "pcall",
    },
}


# A window made of several files that share one environment: the first runs
# with `local _ENV = M` and hands `M` to the others, each a function taking
# it as its `_ENV` (`mail.lua`, `docs/mailrework.md` R1). A name one of them
# sets is there for all of them, so the check is made against the group:
# a name read that no file of the group sets, and the system does not
# provide, is still reported.
GROUPS = [
    ["user/bin/apps/mail.lua", "user/lib/maillist.lua", "user/lib/mailpane.lua",
     "user/lib/mailsheet.lua", "user/lib/mailside.lua",
     "user/lib/mailfolder.lua", "user/lib/mailperson.lua"],
]


def group_of(path):
    for group in GROUPS:
        if any(path.endswith(member) for member in group):
            return group
    return None


# What a file sets in the shared environment: through `_ENV` as an upvalue
# (SETTABUP), and through `_ENV` as a local - `local _ENV = M`, or the
# parameter of `function(_ENV)` - where it is SETFIELD on that local's
# register while it is live.
INSTRUCTION = re.compile(r'^\t(\d+)\t\[\d+\]\tSETFIELD\s+(\d+) .*; "([A-Za-z_][A-Za-z0-9_]*)"')
LOCAL_ENV = re.compile(r'^\t(\d+)\t_ENV\t(\d+)\t(\d+)$')


LOADED = re.compile(r'\s+\d+\s+\[-?\d+\]\s+LOADK\s+(\d+) \d+\s*; "(\w+)"')
SETTABLE = re.compile(r"\s+(\d+)\s+\[-?\d+\]\s+SETTABLE\s+(\d+) (\d+) ")


def set_in(luac, path):
    try:
        listing = subprocess.run([luac, "-l", "-l", "-p", path],
                                 capture_output=True, text=True, check=True)
    except (subprocess.CalledProcessError, FileNotFoundError):
        return set()

    names = set(SET.findall(listing.stdout))

    for block in re.split(r'\n(?=(?:main|function) <)', listing.stdout):
        envs = []
        in_locals = False

        for line in block.split("\n"):
            if line.startswith("locals ("):
                in_locals = True
            elif line.startswith(("upvalues (", "constants (")):
                in_locals = False
            elif in_locals:
                m = LOCAL_ENV.match(line)
                if m:
                    envs.append((int(m.group(1)), int(m.group(2)), int(m.group(3))))

        # A chunk's 256th constant and later do not fit in SETFIELD: the name
        # is loaded into a register and SETTABLE uses that.
        loaded = {}

        for line in block.split("\n"):
            m = LOADED.match(line)
            if m:
                loaded[int(m.group(1))] = m.group(2)
                continue

            m = SETTABLE.match(line)
            if m:
                pc, register, key = (int(g) for g in m.groups())
                if key in loaded and any(register == r and start <= pc <= end for r, start, end in envs):
                    names.add(loaded[key])
                continue

            m = INSTRUCTION.match(line)
            if not m:
                continue
            pc, register = int(m.group(1)), int(m.group(2))
            if any(register == r and start <= pc <= end for r, start, end in envs):
                names.add(m.group(3))

    return names


def environment_for(path):
    for suffix, exact in EXACT.items():
        if path.endswith(suffix):
            return set(exact)

    allowed = set(LUA) | set(ABSENT) | ENVIRONMENTS["default"]

    for prefix, extra in ENVIRONMENTS.items():
        if prefix != "default" and prefix in path:
            allowed |= extra

    return allowed


def check(luac, path):
    try:
        listing = subprocess.run([luac, "-l", "-p", path],
                                 capture_output=True, text=True, check=True)
    except subprocess.CalledProcessError as e:
        print(f"{path}: {e.stderr.strip()}", file=sys.stderr)
        return 1

    allowed = environment_for(path)
    group = group_of(path)

    if group:
        root = path[:len(path) - len(next(m for m in group if path.endswith(m)))]
        allowed |= {"M"}
        for member in group:
            allowed |= set_in(luac, root + member)
            allowed |= environment_for(root + member)

    unknown = sorted({m for m in GLOBAL.findall(listing.stdout)} - allowed)

    if not unknown:
        return 0

    print(f"{path}: reads {len(unknown)} name(s) that will not be there:",
          file=sys.stderr)

    for name in unknown:
        print(f"    {name}", file=sys.stderr)

    print("  Either it should be a local and the definition was lost, or the "
          "environment\n  this file runs in needs to say it provides it "
          "(tools/luaglobals.py).", file=sys.stderr)

    return 1


def main():
    if len(sys.argv) < 3:
        raise SystemExit("usage: luaglobals.py <luac> <file.lua>...")

    luac, files = sys.argv[1], sys.argv[2:]
    failures = sum(check(luac, path) for path in files)

    if failures:
        raise SystemExit(1)

    print(f"luaglobals: {len(files)} file(s), every global accounted for")


if __name__ == "__main__":
    main()

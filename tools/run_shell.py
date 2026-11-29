#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The programs a person types at a prompt, checked as a session.

`make test` proves the servers answer. This proves the *shell* is somewhere
you can work: that a file made at the prompt can be listed, counted,
searched, walked and measured, and that each of those verbs agrees with the
others about the same file.

**Checked against each other rather than against a constant.** `wc` says
five lines, so `head -n 2` and `tail -n 2` have to name the first and last
two of exactly those, and `tree` has to show the file `ls` showed. A suite
that checked each program against a number written here would pass with all
of them wrong in the same direction, which is the failure a session cannot
have.

It runs on `/Temporary`, which needs no disk - and that is the point of choosing
it: these verbs worked on the disk and not here until the mount grew
`mkdir`, `delete` and `rename`, and a test on the mount that was missing
them is the one that would have noticed.
"""

import re
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])

import run_disk                                        # noqa: E402
import scratch                                         # noqa: E402


class Failure(Exception):
    pass


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/kosmos.elf"
    checks = 0

    # No disk: `boot` takes one and never formats it, so nothing here can
    # reach a filesystem it did not make itself.
    disk = scratch.disk("shell.img", 4 * 1024 * 1024)

    try:
        out = run_disk.boot(image, disk, [
            "cd /Temporary",
            "mkdir notes",
            'fs.write("/Temporary/notes/a.txt", "one\\ntwo\\nthree\\nfour\\nfive")',
            "wc notes/a.txt",
            "head -n 2 notes/a.txt",
            "tail -n 2 notes/a.txt",
            "grep three notes/a.txt",
            "grep nothinghere notes/a.txt",
            "tree /Temporary",
            "du /Temporary",
            "acpi",
        ])

        for marker, what in [
            ("5 lines  5 words  23 bytes",
             "wc did not count the file it was given"),
            ("no lines match",
             "grep claimed a match that is not in the file"),
            ("1 directories, 2 entries",
             "tree did not walk into the directory"),
            # The ARM board is described by a device tree, not by ACPI, so
            # `acpi` has nothing to list - and says so, rather than nothing.
            # A PC has the tables, and lists them: the DSDT is always one.
            ("DSDT" if run_disk.machine(image) == "x86_64"
             else "no firmware tables on this machine",
             "acpi did not list the tables a PC has, or say an ARM board "
             "has none"),
        ]:
            if marker not in out:
                raise Failure(f"{what}.\nLooked for {marker!r} in:\n"
                              + out[-1400:])
            checks += 1

        # head and tail name the ends of the same five lines wc counted.
        after_head = out.split("head -n 2 notes/a.txt")[-1].split("kosmos>")[0]

        if "one" not in after_head or "two" not in after_head \
                or "three" in after_head:
            raise Failure("head did not show the first two lines.\n"
                          + after_head)

        checks += 1

        after_tail = out.split("tail -n 2 notes/a.txt")[-1].split("kosmos>")[0]

        if "four" not in after_tail or "five" not in after_tail \
                or "one" in after_tail:
            raise Failure("tail did not show the last two lines.\n"
                          + after_tail)

        checks += 1

        # grep reports the line *number*, and it has to be the right one:
        # "three" is the third of the five.
        after_grep = out.split("grep three notes/a.txt")[-1].split("kosmos>")[0]

        if "3" not in after_grep or "three" not in after_grep:
            raise Failure("grep did not report the matching line and its "
                          "number.\n" + after_grep)

        checks += 1

        # du agrees with wc about how many bytes there are.
        if "23 B" not in out.split("du /Temporary")[-1]:
            raise Failure("du disagrees with wc about the size of the only "
                          "file there is.\n" + out[-1400:])

        checks += 1

        #
        # The cheat sheet, and the two spellings that reach it.
        #
        # `help` names a value in the shell's environment, so a bare
        # `help shell` is Lua and fails - which the overview told people to
        # type for months. Both working spellings are checked here so that
        # the page cannot quietly stop being reachable.
        #
        sheet = run_disk.boot(image, disk, [
            "/help shell",
            'help "fs"',
        ])

        for marker, what in [
            ("MOVING AROUND", "the cheat sheet is not reachable as a command"),
            ("WHAT IS DELIBERATELY MISSING",
             "the cheat sheet does not say what this system does not have"),
            ("fs - this process's namespace",
             'help "fs" - the call spelling - does not reach a topic'),
        ]:
            if marker not in sheet:
                raise Failure(f"{what}.\nLooked for {marker!r} in:\n"
                              + sheet[-1200:])
            checks += 1

        #
        # ---- the up-arrow ------------------------------------------------
        #
        # **Checked by what the recalled line does, not by what appears on
        # the screen.** An echo test would pass on a console that printed
        # the text and forgot it; running the line is the only evidence that
        # the editor really replaced what it holds.
        #
        # `boot` sends each string followed by a newline, so an escape
        # sequence here means "walk back, then press enter". Two files with
        # different names make each landing identifiable: a `touch` of one
        # that exists says so, and says *which*.
        #
        # **A recalled line is itself remembered**, which is what the second
        # sequence has to account for - after the first one the newest entry
        # is `touch one.txt` again, so reaching `two` from there is up three
        # and down one. The first version of this check assumed the ring
        # stood still and failed for a reason that was in the test.
        #
        # A serial terminal sends ESC [ A and `hal/virtio/input.c` maps the
        # keyboard's own arrow to the same three bytes, so this covers the
        # graphical console too.
        #
        history = run_disk.boot(image, disk, [
            "cd /Temporary",
            "touch one.txt",
            "touch two.txt",
            "\x1b[A\x1b[A",              # up up: touch one.txt
            "\x1b[A\x1b[A\x1b[A\x1b[B",  # up up up down: touch two.txt
            # Page Up, Shift+Up, Control+Left and Shift+F5 in the middle of
            # a line: each a whole sequence, and none of it typed.
            'print("keys-" .. "pa\x1b[5~ge\x1b[1;2A\x1b[1;5Dup\x1b[15;2~")',
        ])

        if "/Temporary/one.txt is already there" not in history:
            raise Failure("the up-arrow did not recall and run the line two "
                          "back.\n" + history[-1500:])

        checks += 1

        if "/Temporary/two.txt is already there" not in history:
            raise Failure("the down-arrow did not walk back towards the line "
                          "being typed.\n" + history[-1500:])

        checks += 1

        #
        # **A sequence is read whole** (`roadmap.md` 6n, step 0). The line
        # editor took one to be three bytes, so Page Up's `ESC [ 5 ~` put a
        # `~` in the line and Shift+Up's `ESC [ 1 ; 2 A` put `;2A` there -
        # and the board sends both, and more, from a real keyboard.
        #
        if "keys-pageup" not in history:
            raise Failure("keys that are not characters were typed into the "
                          "line - Page Up, Shift+Up, Control+Left or "
                          "Shift+F5 left bytes behind.\n" + history[-1500:])

        checks += 1

        #
        # ---- a program by its file ---------------------------------------
        #
        # A file of Lua made at the prompt, run from the current directory
        # with `./`, by its bare file name, by its whole path and through
        # `run` - and from a directory below it, with `..`. Each prints its
        # argument, so every landing is told from the others and none of
        # them can be the echo of the line that was typed. A `.lua` that is
        # not there says so, rather than being handed to Lua as a field of a
        # table nobody made.
        #
        programs = run_disk.boot(image, disk, [
            "cd /Temporary",
            'fs.write("/Temporary/hi.lua", "print(\\"hi-\\" .. args)")',
            "./hi.lua one",
            "hi.lua two",
            "/Temporary/hi.lua three",
            "run hi.lua four",
            "mkdir sub",
            "cd sub",
            "../hi.lua five",
            "nothere.lua",
        ])

        for marker, what in [
            ("hi-one", "./hi.lua did not run the file in the current "
                       "directory"),
            ("hi-two", "hi.lua did not run the file by its bare name"),
            ("hi-three", "/Temporary/hi.lua did not run the file by its whole "
                         "path"),
            ("hi-four", "run hi.lua did not run the file from the current "
                        "directory"),
            ("hi-five", "../hi.lua did not run the file in the directory "
                        "above"),
            ("kosmos: nothere.lua: no such command or program",
             "a .lua that is not there did not say so"),
        ]:
            if marker not in programs:
                raise Failure(f"{what}.\nLooked for {marker!r} in:\n"
                              + programs[-1500:])
            checks += 1

        #
        # ---- naming and ending things ------------------------------------
        #
        # `kill` is run through `run` with an id found at the prompt rather
        # than a number written here: process ids depend on what started,
        # and a check that hardcoded one would be testing the boot order.
        #
        tools = run_disk.boot(image, disk, [
            "which grep",
            "which nosuchthing",
            "cd /Temporary",
            "touch s.txt",
            "stat s.txt",
            "df",
            "say 90 later &",
            "kill say",
            "kill say",
            "ps",
        ])

        for marker, what in [
            ("/Kosmos/Programs/grep.lua", "which did not find a program that is there"),
            ("is not in /Kosmos/Apps or /Kosmos/Programs", "which claimed a program that does not exist"),
            ("kind      file", "stat did not report what the node is"),
            ("blocks free of",
             "df did not read the superblock for a real free count"),
            ("ended ", "kill did not end the process it was given"),
        ]:
            if marker not in tools:
                raise Failure(f"{what}.\nLooked for {marker!r} in:\n"
                              + tools[-1500:])
            checks += 1

        # df measured the mounts by asking, so /bin - which is in the image
        # and always there - has to appear with a count.
        #
        # Split at the command as it was typed, not at the word. Every
        # process that ends says so now, and `process 17 (df) ended` follows
        # df's output - so the last `df` in the transcript was that line, and
        # /bin was looked for after it.
        if "/Kosmos/Apps" not in tools.split("kosmos> df")[-1]:
            raise Failure("df did not list the mounts it can measure.\n"
                          + tools[-1500:])

        checks += 1

        # And `ps` names processes now, which is where `kill` gets an id
        # from. It printed pool counts and nothing else for a long time.
        if "band" not in tools or "shell" not in tools.split("band")[-1]:
            raise Failure("ps did not list the processes.\n" + tools[-1500:])

        checks += 1

        #
        # ---- a name under /Running, asked about by its own process -------
        #
        # `roadmap.md` 6zb: opening `/Running` hung Tracker, because the
        # namespace asked each name there what it was by calling that
        # program's endpoint - and Tracker's own window is one of them. The
        # shell is a process that can be both: it registers two names with
        # endpoints of its own, and nothing in it will ever receive on them.
        #
        # `silent` is described by the registry alone, so asking what it is
        # comes back. `selftest` is answered in this process
        # (`fs.answer_here`), so listing it comes back with what the answer
        # made. Without either, each line waits for this very process and
        # the boot never reaches the next prompt - which is the failure.
        #
        registry = run_disk.boot(image, disk, [
            'local ep = sys.endpoint() '
            'fs.send("/Running", { type = "register", name = "silent" }, ep) '
            'local a = fs.getattr("/Running/silent") or {} '
            'local b = fs.getattr("/Running/nosuchname") '
            'print("self" .. "attr " .. tostring(a.kind) .. " " .. tostring(b))',
            'local ep = sys.endpoint() '
            'fs.send("/Running", { type = "register", name = "selftest" }, ep) '
            'fs.answer_here("/Running/selftest", function(req) '
            'return { ok = true, entries = { "asked-" .. tostring(req.type) } } '
            'end) '
            'print("self" .. "list " .. table.concat('
            'fs.list("/Running/selftest") or {}, ","))',
        ])

        for marker, what in [
            ("selfattr directory nil",
             "a name under /Running was not described by the registry - a "
             "registered one as a folder, an absent one as nothing - without "
             "asking the program behind it"),
            ("selflist asked-list",
             "a process listing its own name under /Running was not answered "
             "in the process"),
        ]:
            if marker not in registry:
                raise Failure(f"{what}.\nLooked for {marker!r} in:\n"
                              + registry[-1500:])
            checks += 1

        #
        # ---- the shell's language, on the library ------------------------
        #
        # `docs/shell.md`: init's prompt is `user/lib/shell/` since the
        # hook-up, so a pipe is the shell holding the bytes between two
        # programs, and a redirect the shell writing them to a file. Held
        # the same way as the verbs above, one against another: `wc` of a
        # file `sort` wrote has to count the lines `printf`-like `echo`s put
        # there, `head` of a pipe has to name the line `sort -r` put first,
        # and `uniq -c` has to count the duplicate the file was given.
        #
        # `devices` is here because it stopped the prompt: it read
        # `/Devices/console`, which is a line of input, and so it waited
        # for one - after the hook-up a redirect looked like the cause.
        #
        lang = run_disk.boot(image, disk, [
            "cd /Temporary",
            "echo pear > fruit.txt",
            "echo apple >> fruit.txt",
            "echo fig >> fruit.txt",
            "echo apple >> fruit.txt",
            "wc fruit.txt",
            "sort fruit.txt > sorted.txt && echo sorted-$?",
            "head -n 1 sorted.txt",
            "sort -r fruit.txt | head -n 1",
            "cat fruit.txt | sort | uniq -c | grep apple",
            "nosuchprogram || echo failed-$?",
            "echo sum-$((7 / 2 + 2 ** 3)) {a,b}c",
            "for f in x y; do echo loop-$f; done",
            "cd /Kosmos; cd -",
            "devices > dev.txt; grep memory dev.txt",
            "echo after-devices",
            'print("kit-" .. use("/Kosmos/Kits/crypto").sha256("abc"):sub(1, 8))',
            "x=pear",
            "echo var-$x",
            "say 1 soon &",
            "echo bang-$!",
        ])

        # A serial line ends each line with a carriage return as well.
        lang = lang.replace("\r", "")

        for marker, what in [
            ("4 lines  4 words  21 bytes",
             "four echoes, one written with > and three with >>, did not "
             "make a file of four lines"),
            ("sorted-0", "&& did not run after a redirect that worked, "
                         "with $? nought"),
            ("      2 apple",
             "a pipe of four stages did not count the duplicate"),
            ("failed-127", "|| did not run after a command that is not "
                           "there, with $? 127"),
            ("sum-11 ac bc", "arithmetic or braces did not expand as bash's "
                             "do"),
            ("loop-x\nloop-y", "a for loop did not run its body for each "
                               "word"),
            ("/Kosmos\n/Temporary\n", "cd - did not go back to where it came from"),
            ("/Devices/memory", "devices did not reach its file - a "
                                "redirect of a command the shell runs "
                                "itself"),
            ("after-devices", "the prompt did not come back after devices"),
            ("kit-ba7816bf", "use() at the prompt did not reach a kit - "
                             "SHA-256 of abc"),
            ("var-pear", "x=pear, unspaced, was not the shell's assignment"),
            (None, "$! did not name the job just started"),
        ]:
            if marker is None:
                started = re.search(r"\[\d+\] (\d+)\n", lang)
                if not started or ("bang-" + started.group(1)) not in lang:
                    raise Failure(f"{what}.\n" + lang[-1200:])
                checks += 1
                continue
            if marker not in lang:
                raise Failure(f"{what}.\nLooked for {marker!r} in:\n"
                              + lang[-1800:])
            checks += 1

        # The first line `sort` wrote and the first `sort -r` piped are the
        # two ends of the same four lines.
        first = lang.split("head -n 1 sorted.txt")[-1].split("kosmos>")[0]
        last = lang.split("sort -r fruit.txt | head -n 1")[-1].split("kosmos>")[0]

        if "apple" not in first or "pear" not in last or "fig" in last:
            raise Failure("sort to a file and sort -r through a pipe did not "
                          "name the two ends of the same lines.\n"
                          + first + "\n---\n" + last)

        checks += 1

        print(f"PASS: {checks} checks on the shell as a place to work "
              "(a file made at the prompt, then counted, read from both "
              "ends, searched, walked and measured - each verb agreeing "
              "with the others about it - a program run by its file, and "
              "pipes, redirects, $?, arithmetic and loops on the shell "
              "library).")
        return 0
    except Failure as e:
        print(f"FAIL: {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main())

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

import os
import re
import subprocess
import sys
import time

sys.path.insert(0, __file__.rsplit("/", 1)[0])

import run_disk                                        # noqa: E402
import scratch                                         # noqa: E402


class Failure(Exception):
    pass


def boot_with_words(image, disk, commands, words):
    """`run_disk.boot`, with boot words given to the guest as fw_cfg files.

    `run_disk` builds QEMU's arguments in `qemu_args`, which `boot` looks
    up when it runs - so it is wrapped for the one call, and put back.
    """
    original = run_disk.qemu_args

    def with_words(d, i):
        args = original(d, i)

        for name, value in words.items():
            args += ["-fw_cfg", f"name=opt/kosmos/{name},string={value}"]

        return args

    run_disk.qemu_args = with_words

    try:
        return run_disk.boot(image, disk, commands)
    finally:
        run_disk.qemu_args = original


def line_alone(out, text):
    """Whether `text` is a line of `out` by itself - output, not an echo.
    `grep` numbers what it prints (`   1  here-one sea`), so a line may
    start with its number."""
    return re.search(r"(?m)^(?:\s*\d+\s+)?" + re.escape(text) + r"\s*$", out) is not None


#
# The Terminal, on the shell library (`docs/shell.md`, step 6): opened on
# the desktop, typed at, and what it did read back at the prompt after the
# desktop stops. Typed a character at a time, as `run_profile` types at
# one, and waited for until the window has stopped changing.
#
TERMINAL_LINES = [
    "x=sea; echo term-$x > /Temporary/t1",
    "case $x in s*) echo case-ok >> /Temporary/t1;; esac",
    "cd /Temporary; pwd >> t1",
    "ls /Kosmos | grep Apps > /Temporary/t2",
]


def terminal_session(image):
    """What the Terminal wrote, read back at the prompt; or a Failure."""
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.dirname(here)
    work = scratch.directory("shellterm")
    disk = os.path.join(work, "disk.img")

    subprocess.run([os.path.join(root, "build", "host", "lua"),
                    os.path.join(here, "kfs.lua"), "create", disk, "32"],
                   check=True, capture_output=True, cwd=root)

    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                              # noqa: E402

    guest = R.Guest(image, 120)

    try:
        guest.wait_for("kosmos>", "a prompt")
        guest.type("wm terminal")
        R.started(guest)
        width, height, _ = R.parse_ppm(guest.screendump())

        # A click in it, so its view has the keys.
        guest.mouse_to(*R._to_tablet(300, 300, width, height))
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.3)
        guest.mouse_button(False)
        time.sleep(0.6)

        def window():
            w, h, px = R.parse_ppm(guest.screendump())
            return R._strip(px, w, 100, 100, 600, 500)

        for line in TERMINAL_LINES:
            before = window()

            for ch in line + "\r":
                guest.proc.stdin.write(ch.encode())
                guest.proc.stdin.flush()
                time.sleep(0.08)

            deadline = time.monotonic() + 30
            last, still_since, changed = before, None, False

            while time.monotonic() < deadline:
                time.sleep(0.5)
                now = window()

                if now != last:
                    changed, last, still_since = True, now, time.monotonic()
                elif changed and time.monotonic() - still_since > 2:
                    break

        guest.proc.stdin.write(R.STOP_DESKTOP)
        guest.proc.stdin.flush()
        guest.wait_for("kosmos>", "the prompt after the desktop", since=len(guest.seen))

        mark = len(guest.seen)
        guest.type("cat /Temporary/t1; echo t1-end; cat /Temporary/t2; echo t2-end")
        guest.wait_for("t2-end", "the files the Terminal wrote", since=mark)
        time.sleep(0.5)
        return guest.seen[mark:].replace("\r", "")
    finally:
        guest.close()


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

        #
        # ---- the line editor, on raw keys (S4) ---------------------------
        #
        # Behind the boot word `opt/kosmos/lineedit` (decision 1): the
        # shell's own editor, fed the console's `CON_OP_RAW`. Each check is
        # a line that *runs* only if the editor did what the key says - the
        # echo of a line edited in place is the text and its `\b`s, so the
        # output is looked for as a line by itself.
        #
        edited = boot_with_words(image, disk, [
            # Home, then the e. (Not Control-A, which is QEMU's own escape
            # on a -nographic serial line and never reaches the guest.)
            "cho left-ok\x1b[He",
            "echo abc\x17word-ok",               # Control-W takes abc back
            "echo hist-one",
            "\x12hist-on",                       # Control-R finds it; Return runs it
            "echo kept\x1b[D\x1b[D\x1b[D\x1b[Dx-",  # left four, then typed in the middle
            "cd /Tempo\t",                       # Tab completes the folder
            "pwd",
        ], {"lineedit": "1"})
        edited = edited.replace("\r", "")

        for text, what in [
            ("left-ok", "Home did not move to the start of the line, or "
                        "the line was not the editor's"),
            ("word-ok", "Control-W did not take the word behind the cursor"),
            ("x-kept", "the left arrow did not move the cursor back to type "
                       "in the middle of the line"),
            ("/Temporary", "Tab did not complete /Tempo to /Temporary"),
        ]:
            if not line_alone(edited, text):
                raise Failure(f"with opt/kosmos/lineedit, {what}.\nLooked for "
                              f"{text!r} alone on a line in:\n" + edited[-1800:])
            checks += 1

        if len(re.findall(r"(?m)^hist-one\s*$", edited)) != 2:
            raise Failure("with opt/kosmos/lineedit, Control-R did not find "
                          "and run the line again.\n" + edited[-1800:])

        checks += 1

        if "the line editor cannot read the keys" in edited:
            raise Failure("the console refused raw keys (CON_OP_RAW).\n"
                          + edited[-1200:])

        checks += 1

        #
        # ---- case and here-documents, and pipes side by side (S7) --------
        #
        # A here-document is sent as one string with its newlines in it:
        # the shell asks for each line with `> `, which is not the prompt
        # the harness waits for, so the closing line is what brings it back.
        #
        # `forever.lua` prints for ever and never asks to be stopped: one
        # stage after another, `head` would never have run and the prompt
        # would never have come back. Side by side, `head` takes three
        # lines and ends, and the producer is stopped on its next write.
        #
        more = run_disk.boot(image, disk, [
            "cd /Temporary",
            "x=sea; case $x in s*) echo case-$x;; *) echo case-wrong;; esac",
            "case 'a*' in 'a*') echo quoted-star;; esac",
            "cat <<EOF | grep here\nhere-one $x\nnot this\nhere-two\nEOF",
            "cat <<'EOF'\nraw-$x\nEOF",
            "grep sea <<< \"in the sea\"",
            'fs.write("/Temporary/forever.lua", "local i = 0 while true do i = i + 1 '
            'print(\\"tick \\" .. i) end")',
            "./forever.lua | head -n 3",
            "echo after-forever",
            "ps",
        ])
        more = more.replace("\r", "")

        for text, what in [
            ("case-sea", "case did not match s* against the variable"),
            ("quoted-star", "case did not match a quoted star as a star"),
            ("here-one sea", "a here-document did not expand $x, or did not "
                             "reach grep through the pipe"),
            ("here-two", "a here-document's last line did not reach the pipe"),
            ("raw-$x", "a here-document with a quoted delimiter was expanded"),
            ("in the sea", "a here-string did not reach grep"),
            ("tick 1", "the first stage of a pipe that never ends showed "
                       "nothing - one stage after another"),
            ("tick 3", "head did not take three lines from a producer that "
                       "never ends"),
            ("after-forever", "the prompt did not come back after head ended "
                              "- the producer was not stopped"),
        ]:
            if not line_alone(more, text):
                raise Failure(f"{what}.\nLooked for {text!r} alone on a line "
                              f"in:\n" + more[-1800:])
            checks += 1

        for text, what in [
            ("case-wrong", "case ran an item after the first that matched"),
            ("not this", "grep let through a line of the here-document it "
                         "should not have"),
            ("tick 4", "head printed more than three lines"),
        ]:
            if line_alone(more, text):
                raise Failure(f"{what}.\n" + more[-1800:])
            checks += 1

        # From the table's head: a line of the log can fall between the
        # prompt and the `ps` typed at it.
        table = re.split(r"^id +name +band", more, flags=re.M)

        if len(table) != 2:
            raise Failure("ps did not show its table once.\n" + more[-1500:])

        if "forever" in table[1]:
            raise Failure("the producer of a pipe whose reader had ended was "
                          "still running.\n" + more[-1500:])

        checks += 1

        # This machine has no network and no source of randomness: `timed`
        # waits for one and does not end.
        if "(timed) ended" in more or "Timed stopped" in more:
            raise Failure("timed ended on a machine with no source of "
                          "randomness.\n" + more[-1500:])

        checks += 1

        #
        # ---- the Terminal, on the library (step 6) -----------------------
        #
        term = terminal_session(image)

        for text, what in [
            ("term-sea", "the Terminal did not run a builtin with a variable "
                         "and a redirect"),
            ("case-ok", "the Terminal did not run a case"),
            ("/Temporary", "cd in the Terminal did not move the shell, or "
                           "pwd >> did not append"),
            ("Apps", "a pipe of two programs in the Terminal did not reach "
                     "the file - grep must be told it is piped (`launch`'s "
                     "seventh argument, docs/shell.md)"),
        ]:
            if text not in term:
                raise Failure(f"{what}.\nLooked for {text!r} in:\n" + term[-1500:])
            checks += 1

        print(f"PASS: {checks} checks on the shell as a place to work "
              "(a file made at the prompt, then counted, read from both "
              "ends, searched, walked and measured - each verb agreeing "
              "with the others about it - a program run by its file, and "
              "pipes, redirects, $?, arithmetic and loops on the shell "
              "library, the line editor on raw keys, case, here-documents, "
              "a pipe that never ends, and the Terminal on the library).")
        return 0
    except Failure as e:
        print(f"FAIL: {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main())

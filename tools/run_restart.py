#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Servers started again when they die (`docs/restart.md`, step 2;
`roadmap.md`, *A daily driver* 6).

The machine boots to the shell. `kill binfs` ends the program store, as a
crash would: init must say it started it again, and a program run by name
afterwards - `hello`, which the store serves - must answer, through the
same endpoint everyone already held. The library store the same way, with a
library read through it after.

Then `service` (step 3): the list says binfs, libfs and notify are
running; `service restart binfs`, and `hello` again; `service stop notify`,
which must stay stopped and be listed so, and `service start notify`, asked
afterwards.

Then the back-off: the library store killed until init gives up on it. The
first three deaths of a minute are restarts, and the fourth must be said and
left: `died 4 times in a minute; not started again`.

Control, run by hand: the two stores started without `true` in `init.lua`
(not marked as ones that come back) - nothing is started again, `hello`
never answers, and the suite fails.

Usage: run_restart.py [X86_IMAGE]
"""

import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"

# Printed in two halves, so the shell's echo of the line is never the answer.
LIBRARY = ('local t, why = fs.read("/Kosmos/Libraries/clock.lua") '
           'print("LIB" .. "RARY " .. (type(t) == "string" and #t > 100 and "true" or tostring(why)))')


def killed(guest, name, what, since):
    """`kill name`, and init's line about it.

    A server started again names itself a moment after init says so, and a
    `kill` before then finds nothing of that name: asked again until it does.
    """
    for _ in range(40):
        mark = len(guest.seen)
        guest.type("kill " + name)
        guest.wait_for(R.PROMPT, "answered kill", since=mark + 1)
        if "no running program has the name" not in guest.seen[mark:]:
            break
        time.sleep(0.25)
    guest.wait_for("init: %s died with code" % what, "said %s died" % what, since=since)


def main():
    fails = []
    guest = R.Guest(IMAGE, 120)

    try:
        guest.wait_for(R.PROMPT, "reached the shell prompt")

        # The program store, once.
        mark = len(guest.seen)
        killed(guest, "binfs", "the program store", mark)
        guest.wait_for("init: the program store started again (1 of 3 this minute)",
                       "started the program store again", since=mark)
        mark = len(guest.seen)
        guest.type("hello")
        guest.wait_for("Hello from a process", "ran hello from the program store started again", since=mark)

        # The library store, once, and a library read through it.
        mark = len(guest.seen)
        killed(guest, "libfs", "the library store", mark)
        guest.wait_for("init: the library store started again (1 of 3 this minute)",
                       "started the library store again", since=mark)
        mark = len(guest.seen)
        guest.type(LIBRARY)
        got = guest.wait_for_line("LIBRARY ", "read a library through it", since=mark)
        if got != "true":
            fails.append("a library read through the library store started again: %s" % got)

        # Step 3: `service` lists them, restarts one, and stops one that
        # then stays stopped until started.
        mark = len(guest.seen)
        guest.type("service")
        guest.wait_for("notify ", "listed the servers", since=mark)
        time.sleep(1)
        listing = guest.seen[mark:]
        for name in ("binfs", "libfs", "notify"):
            if not re.search(r"\n%s +running " % name, listing):
                fails.append("`service` did not list %s as running: %s"
                             % (name, listing[-600:]))

        # A server that ended before init read its name - the power button
        # driver, which exits on a machine without one - is still named.
        if re.search(r"\n\? +ended ", listing):
            fails.append("`service` listed an ended server with no name: %s"
                         % listing[-900:])

        mark = len(guest.seen)
        guest.type("service restart binfs")
        guest.wait_for("service: binfs restarted, process", "restarted binfs", since=mark)
        mark = len(guest.seen)
        guest.type("hello")
        guest.wait_for("Hello from a process", "ran hello after service restart", since=mark)

        # A number said before the notification server goes, to number on
        # from (`docs/restart.md`, step 4).
        def said(title):
            mark = len(guest.seen)
            guest.type("notify " + title)
            guest.wait_for("notify: said, as ", "posted " + title, since=mark)
            time.sleep(0.5)
            got = re.search(r"notify: said, as (\d+)", guest.seen[mark:])
            return int(got.group(1)) if got else None

        first = said("Before")

        mark = len(guest.seen)
        guest.type("service stop notify")
        guest.wait_for("service: notify stopped", "stopped notify", since=mark)
        time.sleep(3)
        if "init: the notification server started" in guest.seen[mark:]:
            fails.append("the notification server, stopped, was started again")
        mark = len(guest.seen)
        guest.type("service")
        guest.wait_for("WHAT", "listed again", since=mark)
        time.sleep(1)
        if not re.search(r"\nnotify +stopped ", guest.seen[mark:]):
            fails.append("`service` did not list notify as stopped: %s" % guest.seen[mark:][-600:])
        mark = len(guest.seen)
        guest.type("service start notify")
        guest.wait_for("service: notify started, process", "started notify", since=mark)
        mark = len(guest.seen)
        guest.type("notify --list")
        guest.wait_for("notify: 0 kept", "asked the notification server started again", since=mark)

        # Numbered on: the next post is the one after, not 1 again - which
        # the Deskbar, asking for what came after the last it saw, needs.
        after_start = said("After the start")
        if first is None or after_start != first + 1:
            fails.append("the notification server started again numbered %r after %r"
                         % (after_start, first))

        # And a death, which it comes back from now.
        mark = len(guest.seen)
        killed(guest, "notify", "the notification server", mark)
        guest.wait_for("init: the notification server started again",
                       "started the notification server again", since=mark)
        guest.wait_for("notify: started again; numbering from",
                       "the notification server said where it numbers from", since=mark)
        after_death = said("After the death")
        if after_start is None or after_death != after_start + 1:
            fails.append("the notification server, after a death, numbered %r after %r"
                         % (after_death, after_start))

        # Until init gives up: deaths two and three are restarts, four is not.
        for n in (2, 3):
            mark = len(guest.seen)
            killed(guest, "libfs", "the library store", mark)
            guest.wait_for("init: the library store started again (%d of 3 this minute)" % n,
                           "started the library store again, %d of 3" % n, since=mark)
        mark = len(guest.seen)
        killed(guest, "libfs", "the library store", mark)
        guest.wait_for("init: the library store died 4 times in a minute; not started again",
                       "gave up on the library store", since=mark)
        time.sleep(3)
        if re.search(r"init: the library store started again \(4", guest.seen):
            fails.append("the library store was started a fourth time in a minute")
    except Exception as e:                      # noqa: BLE001 - said below
        fails.append("%s: %s" % (type(e).__name__, str(e).splitlines()[0]))
    finally:
        guest.close()

    seen = guest.seen
    os.makedirs(os.path.join(os.path.dirname(HERE), "build", "restart"), exist_ok=True)
    with open(os.path.join(os.path.dirname(HERE), "build", "restart", "serial.txt"), "w") as f:
        f.write(seen)

    if fails:
        print("FAIL: restarting what dies:\n  " + "\n  ".join(fails))
        said = [l.strip() for l in seen.splitlines() if "init: " in l]
        print("  init said: " + " | ".join(said[-10:]))
        return 1

    print("PASS: restarting what dies - the program store killed and started again, "
          "hello run through it; the library store the same, a library read through it; "
          "`service` listing them, restarting binfs, and stopping notify until started; "
          "and the library store given up on at its fourth death in a minute")
    return 0


if __name__ == "__main__":
    sys.exit(main())

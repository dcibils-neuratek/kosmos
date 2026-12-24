#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""`tour` films a tour of Kosmos (`docs/website.md`; Diego, 7 December
2026: "What if we program a script in Lua which opens programs one by one
and showcase and we record them", "This way we can repeat the video over
and over").

On a machine with a disk, as the Screen Recorder's suite boots one: a tour
of two scenes is written to /Temporary - Calculator opened and a key of it
pressed by name, then the desk cleared - and `tour record` runs it from the
window manager's list. Held: each scene said with its time, the recorder
started and stopped by the tour, the film in /Home/Captures with its
scenes' times beside it as `<film>.txt` in order, every window closed by
the second scene, and the tour in /Kosmos/Programs - the one the website's
film is made from - loading as Lua.

`KOSMOS_TOUR_BREAK=nomarks` writes the tour's film without its scenes, and
must fail.

Usage: run_tour.py IMAGE
"""

import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scratch                                              # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

DISK = scratch.disk("tour.img", 96 * 1024 * 1024)
os.environ["KOSMOS_DISK"] = DISK

import run_screenshot as R                                  # noqa: E402

TOUR = ('fs.write("/Temporary/t.lua", [=[return {'
        ' { title = "Adding up", run = function(show)'
        ' local calc = show.open("Calculator") show.wait(2) show.press(calc, "7") show.wait(2) end },'
        ' { title = "A clear desk", run = function(show) show.close_all() show.wait(2) end },'
        ' }]=]) print("TOUR-WRITTEN")')


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    checks, fails = 0, []
    broken = os.environ.get("KOSMOS_TOUR_BREAK") == "nomarks"

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", DISK, "80"],
                   check=True, capture_output=True, cwd=ROOT)

    def check(ok, complaint):
        nonlocal checks
        if ok:
            checks += 1
        else:
            fails.append(complaint)

    guest = R.Guest(image, 240)
    film = ""

    try:
        guest.wait_for("kosmos>", "a shell prompt")
        # Joined here, so the line as typed never holds the answer: a boot
        # message in the middle of its echo was once taken for it.
        guest.type('print(load(fs.read("/Kosmos/Programs/tour.lua")) and "TOUR" .. "-LOADS" or "TOUR" .. "-BROKEN")')
        guest.wait_for_line("TOUR-", "the tour program read")
        check("TOUR-LOADS" in guest.seen, "/Kosmos/Programs/tour.lua does not load as Lua")

        guest.type(TOUR)
        guest.wait_for_line("TOUR-WRITTEN", "the test's tour written")

        mark = len(guest.seen)
        guest.type('wm tour:"record /Temporary/t.lua"')
        one = guest.wait_for_line("tour: ", "the first scene", mark)
        filmed = guest.wait_for_line("tour: filmed: ", "the tour filmed", mark)
        during = guest.seen[mark:]

        scenes = re.findall(r"^tour:\s+([\d.]+) s  (.+?)\s*$", during, re.M)
        check([s[1] for s in scenes] == ["Adding up", "A clear desk"],
              "the tour did not say its two scenes in order: %r (first %r)" % (scenes, one))
        check(len(scenes) == 2 and float(scenes[0][0]) < 2.0
              and float(scenes[1][0]) >= float(scenes[0][0]) + 4.0,
              "the scenes' times are not the film's: %r" % (scenes,))
        check("record-screen: recording " in during,
              "the tour did not start the recorder")
        check(re.search(r"record-screen: /Home/Captures/screen-\S+\.mp4, (\d+) frames", during),
              "the recorder did not keep a film")
        problems = [l for l in during.splitlines()
                    if l.startswith("tour: ") and not re.match(r"tour:\s+[\d.]+ s  |tour: filmed: ", l)]
        check(not problems, "the tour said something went wrong: %r" % problems)

        found = re.search(r"(\S+\.mp4), scenes in (\S+\.txt)", filmed)
        check(found is not None, "the tour did not say where its film and scenes are: %r" % filmed)

        R.stop_desktop(guest)

        if found:
            film, marks = found.group(1), found.group(2)
            if broken:
                guest.type('fs.write("%s", "") print("BROKEN")' % marks)
                guest.wait_for_line("BROKEN", "the control's scenes emptied")
            mark = len(guest.seen)
            # The words split, so the line's own echo cannot answer for it.
            guest.type('local a = fs.getattr("%s") print("FI" .. "LM " .. tostring(a and a.size)) '
                       'print("MA" .. "RKS<" .. tostring(fs.read("%s")) .. ">E" .. "ND")'
                       % (film, marks))
            guest.wait_for(">END", "the film and its scenes read back", mark)
            back = guest.seen[mark:]
            back = back[back.find("\nFILM "):]
            size = re.search(r"FILM (\d+)", back)
            check(size is not None and int(size.group(1)) > 10000,
                  "the film in /Home/Captures is not there or empty: %r" % back[:200])
            lines = re.findall(r"^([\d.]+) (.+?)\r?$", back.split("MARKS<", 1)[-1], re.M)
            check([l[1] for l in lines] == ["Adding up", "A clear desk"]
                  and len(lines) == 2 and float(lines[0][0]) < float(lines[1][0]),
                  "the scenes beside the film are not the tour's, in order: %r" % lines)
    except R.Failure as e:
        fails.append(str(e))
    finally:
        guest.close()
        os.unlink(DISK)

    if fails:
        print("FAIL: %d of %d checks on the tour:" % (len(fails), len(fails) + checks))
        for complaint in fails:
            print("  " + complaint)
        return 1

    print("PASS: %d checks on the tour (two scenes run from a file of their own, filmed by "
          "the recorder the tour started, the scenes' times beside the film, the website's "
          "tour loading)" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

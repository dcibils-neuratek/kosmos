#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Groove, held to its folders, keeps its song (docs/confine.md).

    python3 tools/run_groove.py build/x86_64/kosmos.elf

On a disk with none of its folders, Groove saves its project, opens it again
and exports a WAV into Music. SHOT=FILE keeps a picture of the window.
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import run_screenshot as R    # noqa: E402
import run_servers as S       # noqa: E402
import scratch                # noqa: E402

EXPORT = (940, 24)            # Export's middle, in the window


def main():
    disk = os.path.join(scratch.directory("groove"), "disk.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "64"], check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk
    telnet = scratch.port()
    guest = S.boot(sys.argv[1], telnet, scratch.port())
    failed = []

    def check(ok, what):
        if not ok:
            failed.append(what)

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)
        session.run("open groove")
        at = guest.wait_for_line("wm: window Groove at ", "its window")
        x, y = (int(v) for v in re.match(r"(\d+),(\d+) ", at).groups())
        time.sleep(2)

        guest.sendkey("ctrl-s")
        said = guest.wait_for_line("groove: Saved to ", "the project saved")
        check(said.strip() == "/Home/Documents/Groove/Project.groove", "saved: " + said)
        guest.sendkey("ctrl-o")
        guest.wait_for_line("groove: Project opened", "the project opened again")

        dump = guest.screendump()
        if os.environ.get("SHOT"):
            with open(os.environ["SHOT"], "wb") as f:
                f.write(dump)
        width, height, _ = R.parse_ppm(dump)
        guest.mouse_to(*R._to_tablet(x + EXPORT[0], y + EXPORT[1], width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)
        said = guest.wait_for_line("groove: Exported ", "the song exported")
        name = re.search(r"^(.*\.wav) \(", said).group(1)
        head = session.get('"/Home/Music/%s"' % name)
        check(head[:4] == b"RIFF" and head[8:12] == b"WAVE" and any(head[44:]), "the WAV: %r" % head[:44])
        check("stack traceback" not in guest.seen, "a program failed")
    except R.Failure as e:
        failed.append(str(e).splitlines()[0])
    finally:
        guest.close()

    if failed:
        for what in failed:
            print("FAIL: " + what)
        print("\n".join(line for line in guest.seen.splitlines() if "groove" in line)[-3000:])
        return 1

    print("PASS: Groove saved its project, opened it again and exported a WAV, held to its folders")
    return 0


if __name__ == "__main__":
    sys.exit(main())

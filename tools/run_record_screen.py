#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Screen Recorder films the screen (`docs/screenrecord.md`, R3).

On a machine with a disk, as the camera's suite boots one, since a film is
kept whole in a region and written with one `write_from`, which only kfs
takes: the desktop starts with Plasma - a window that changes every frame -
and `record-screen now for 5` beside it. Halfway through, Print Screen takes
a screenshot, which borrows the screen too (R2): the screen is lent to both,
the screenshot's copy is let go, and the film goes on.

Then the film, at the prompt: in `/Home/Captures`, the size the recorder
said, read by the Media Kit as one H.264 track of the screen's size with as
many samples as frames and the first a key frame, and decoded by FFmpeg
through `/Kosmos/Libraries/video.lua` into as many pictures.

Usage: run_record_screen.py IMAGE APPS
"""

import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scratch                                              # noqa: E402
import installed                                            # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

DISK = scratch.disk("record-screen.img", 256 * 1024 * 1024)
os.environ["KOSMOS_DISK"] = DISK

import run_screenshot as R                                  # noqa: E402
from film_readback import READ_BACK, DECODE                # noqa: E402


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    arch = "x86_64" if "x86_64" in image else "aarch64"
    apps = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        ROOT, "build", "user-x86_64-test" if arch == "x86_64" else "user-test", "apps")
    pairs = installed.film_pairs(arch, apps)
    checks, fails = 0, []

    if not any(p.endswith("/media.elf") for p in pairs):
        print("FAIL: no media.elf in %s - `make apps` builds it" % apps)
        return 1

    size = sum(os.path.getsize(p.split(":", 1)[0]) for p in pairs) // (1024 * 1024)
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", DISK, str(size + 192)] + pairs,
                   check=True, capture_output=True, cwd=ROOT)

    def check(ok, complaint):
        nonlocal checks
        if ok:
            checks += 1
        else:
            fails.append(complaint)

    guest = R.Guest(image, 240)
    frames = nbytes = late = 0
    w = h = 0
    seconds = 0.0

    try:
        guest.wait_for("kosmos>", "a shell prompt")
        mark = len(guest.seen)
        guest.type('wm plasma,record-screen:"now for 5"')
        began = guest.wait_for_line("record-screen: recording ", "the recording to start", mark)
        size_said = re.match(r"(\d+)x(\d+) of a (\d+)x(\d+) screen, 30 a second, into (\S+)$", began)
        check(size_said is not None and size_said.group(5).startswith("/Home/Captures/screen-")
              and size_said.group(5).endswith(".mp4"),
              "the recording did not say its size and a film in /Home/Captures: %r" % began)

        if size_said:
            w, h = int(size_said.group(1)), int(size_said.group(2))
            check((w, h) == (int(size_said.group(3)) & ~1, int(size_said.group(4)) & ~1),
                  "the film is not the screen's size: %r" % began)

        # Halfway: a screenshot, beside the recording.
        shot_mark = len(guest.seen)
        guest.wait_for("wm: window ", "a window on the desktop", mark)
        guest.sendkey("print")
        guest.wait_for_line("screenshot: ", "a screenshot during the recording", shot_mark)

        kept = guest.wait_for_line("record-screen: /Home/Captures/", "the film to be kept", mark)
        said = re.match(r"(\S+), (\d+) frames in ([\d.]+) s, (\d+) bytes, (\d+) frames late "
                        r"\(5 seconds\)$", kept)
        check(said is not None, "the recorder did not say what it kept: %r" % kept)

        path = "/Home/Captures/" + said.group(1) if said else ""
        frames = int(said.group(2)) if said else 0
        seconds = float(said.group(3)) if said else 0.0
        nbytes = int(said.group(4)) if said else 0
        late = int(said.group(5)) if said else 0

        # Five seconds under TCG: more than a few frames, and a file with
        # something in it.
        check(frames >= 5 and nbytes > 10000 and 4.5 <= seconds <= 7.0,
              "five seconds recorded %d frames in %d bytes over %.1f s" % (frames, nbytes, seconds))

        during = guest.seen[mark:]
        # Let go twice: the screenshot's when it has its picture, and the
        # recorder's when its five seconds are up.
        check(during.count("wm: sharing the screen with") == 2
              and during.count("stopped sharing the screen (let go)") == 2,
              "the screen was not lent to the recorder and the screenshot at once: "
              "watched %d times, let go %d" % (during.count("wm: sharing the screen with"),
                                               during.count("stopped sharing the screen (let go)")))
        check("another asked" not in during,
              "the screenshot took the screen from the recording")

        R.stop_desktop(guest)
        mark = len(guest.seen)
        guest.type(READ_BACK)
        guest.type("/Temporary/readback.lua " + path)
        guest.wait_for("MP4-READ", "the film read back")
        row = re.search(r"^MP4\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+"
                        r"(\S+)\s+(\S+)\s+(\S+)", guest.seen[mark:], re.M)
        got = row.groups() if row else None

        check(got is not None and got[0] == str(nbytes),
              "the file is not the %d bytes the recorder kept: %r" % (nbytes, got))
        check(got is not None and got[1:6] == ("1", "video", "h264", str(w), str(h)),
              "the Media Kit did not find one H.264 stream of %dx%d: %r" % (w, h, got))
        check(got is not None and got[6] == str(frames) and got[7] == "true",
              "it did not find %d samples with the first a key frame: %r" % (frames, got))

        mark = len(guest.seen)
        guest.type(DECODE)
        guest.type("/Temporary/decode.lua " + path)
        guest.wait_for("DECODE-DONE", "the film decoded")
        row = re.search(r"^DECODE (\S+) (\d+) ([\d.]+) (\S+)", guest.seen[mark:], re.M)
        check(row is not None and "264" in row.group(1) and int(row.group(2)) >= frames // 2,
              "the film did not play: %r" % ((row.groups(),) if row else guest.seen[mark:][-300:]))
    except R.Failure as e:
        fails.append(str(e))
    finally:
        guest.close()
        os.unlink(DISK)

    if fails:
        print("FAIL: %d of %d checks on recording the screen:" % (len(fails), len(fails) + checks))
        for complaint in fails:
            print("  " + complaint)
        return 1

    print("PASS: %d checks on recording the screen (Plasma, five seconds: %d frames of %dx%d "
          "in %d bytes over %.1f s, %d late under QEMU, a screenshot taken beside it, the film "
          "read back by the Media Kit and played)" % (checks, frames, w, h, nbytes, seconds, late))
    return 0


if __name__ == "__main__":
    sys.exit(main())

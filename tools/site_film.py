#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The website's film: Kosmos's own tour, filmed on a real machine, and
finished on this Mac.

Diego, 7 December 2026: "instead of several screenshots we will do a video
record of kosmos of how it works", then "What if we program a script in Lua
which opens programs one by one and showcase and we record them", "This way
we can repeat the video over and over", "And keep tweak it". So the tour is
a program on Kosmos, `tour` (`user/bin/programs/tour.lua`), that runs on
the machine and films itself with `record-screen`; this only starts it over
Telnet, fetches the film and its scenes' times, and finishes it.

  site_film.py record [--host 192.168.1.35] [--tour MY_TOUR.lua] [--out build/film]
  site_film.py finish --music TRACK.mp3 [--out build/film]

`--tour` puts a tour written here on the machine as /Home/tour.lua and
films that one, so a change to the film is an edit on the Mac and a run.
`record` writes OUT/raw.mp4 and OUT/raw.txt (each scene's start in seconds
from the film's first frame); `finish` writes OUT/kosmos.mp4, H.264 and AAC
for the web, moov first.
"""

import argparse
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import kosmos_telnet                                          # noqa: E402


def record(host, out, tour=None):
    os.makedirs(out, exist_ok=True)
    session = kosmos_telnet.Session(host)

    try:
        line = "tour record"

        if tour:
            with open(tour, "rb") as f:
                session.put(f.read(), "/Home/tour.lua")
            line += " /Home/tour.lua"

        said = session.run(line).decode(errors="replace")
        print(said.strip())
        found = re.search(r"tour: filmed: (\S+\.mp4), scenes in (\S+\.txt)", said)

        if not found:
            raise SystemExit("the tour was not filmed")

        for path, name in ((found.group(1), "raw.mp4"), (found.group(2), "raw.txt")):
            data = session.get(path)
            with open(os.path.join(out, name), "wb") as f:
                f.write(data)
            print("film: %s, %d bytes -> %s" % (path, len(data), os.path.join(out, name)))
    finally:
        session.close()


def finish(out, music):
    """Title cards over the start of each part, the music under all of it,
    faded out at the end; H.264 for the web."""
    raw = os.path.join(out, "raw.mp4")
    marks = []
    with open(os.path.join(out, "raw.txt")) as f:
        for line in f:
            at, _, title = line.strip().partition(" ")
            marks.append((float(at), title))

    # The website's title face, Unbounded (OFL), where it was fetched to
    # build/downloads; IBM Plex Sans, which the site carries, otherwise.
    face = None
    for candidate in (os.path.join(ROOT, "build", "downloads", "Unbounded.ttf"),
                      os.path.join(ROOT, "website", "assets", "fonts", "IBMPlexSans-Medium.ttf")):
        if os.path.exists(candidate):
            face = candidate
            break

    length = float(subprocess.run(
        ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", raw],
        capture_output=True, text=True, check=True).stdout.strip())

    cards = []
    for at, title in marks:
        text = title.replace(":", r"\:").replace("'", r"\'")
        cards.append("drawtext=%stext='%s':fontsize=h/18:fontcolor=white:"
                     "box=1:boxcolor=0x070b18@0.72:boxborderw=28:"
                     "x=(w-text_w)/2:y=h-h/6:enable='between(t,%.2f,%.2f)'"
                     % (("fontfile='%s':" % face) if face else "", text, at, at + 3.0))

    video = ",".join(["scale=1920:-2:flags=lanczos"] + cards + ["format=yuv420p"])
    audio = "afade=t=in:d=1.5,afade=t=out:st=%.2f:d=3" % max(0.0, length - 3.0)

    subprocess.run(["ffmpeg", "-y", "-i", raw, "-i", music,
                    "-filter_complex", "[0:v]%s[v];[1:a]%s[a]" % (video, audio),
                    "-map", "[v]", "-map", "[a]", "-t", "%.2f" % length,
                    "-c:v", "libx264", "-preset", "slow", "-crf", "22",
                    "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart",
                    os.path.join(out, "kosmos.mp4")], check=True)
    print("film: %s" % os.path.join(out, "kosmos.mp4"))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("verb", choices=("record", "finish"))
    p.add_argument("--host", default="192.168.1.35")
    p.add_argument("--out", default=os.path.join(ROOT, "build", "film"))
    p.add_argument("--music")
    p.add_argument("--tour")
    a = p.parse_args()

    if a.verb == "record":
        record(a.host, a.out, a.tour)
    else:
        if not a.music:
            p.error("finish needs --music")
        finish(a.out, a.music)


if __name__ == "__main__":
    main()

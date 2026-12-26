#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's Info, used with a pointer and keys (`docs/player.md` P12).

Three songs on a made disk. One song's artist is changed on its sheet, Down
goes to the next song, and a genre is given to all three at once. Then the
first song is put back as its file says. What was changed is read from the
disk by the shell, and every file has to hold the bytes it was made with.

Controls: a year that is not a number is refused and keeps nothing, and the
fields three songs differ in are left as they were on each.

Usage: run_info.py IMAGE APPS [--shots FOLDER]
"""

import hashlib
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_player as P                                      # noqa: E402
import run_playlists as PL                                  # noqa: E402

made = {}


def make(work):
    songs = P.make_album(work)
    for s in songs:
        path, name = s.split(":", 1)
        made[name] = open(path, "rb").read()
    return songs


def row(n):
    return PL.TOP + PL.HEAD_ROW + (n - 1) * PL.ROW + PL.ROW // 2


def act(guest, hand, check):
    import run_screenshot as R

    def on(at):
        """The song the sheet opened on, in what was said since `at`."""
        m = re.findall(r"music: info on (.+), \d+x\d+", guest.seen[at:])
        return m[-1].strip() if m else None

    hand.click(60, PL.SONGS_ROW)
    hand.click(500, row(1))
    at = len(guest.seen)
    hand.step("music: info on ", lambda: hand.keys("i"), "I on a song")
    first = on(at)
    hand.shot("1-song")

    # A year that is no number is refused; then the artist, one Tab from Title.
    hand.keys("\t" * 5 + "x\r")
    check("music: info kept" not in guest.seen, "control: a year that is no number was kept")
    hand.shot("2-refused")
    hand.keys("\x1b")
    hand.step("music: info on ", lambda: hand.keys("i"), "I after Escape")
    hand.keys("\t" + "\x7f" * 20 + "Ana Lindqvist")
    at = len(guest.seen)
    hand.step("music: info kept, artist of 1 song", lambda: guest.sendkey("down"), "Down")
    check(hand.says("music: info on ", at) and on(at) not in (None, first),
          "Down did not go to the next song from %r: %r" % (first, on(at)))
    hand.shot("3-next")
    at = len(guest.seen)
    hand.step("music: info on ", lambda: guest.sendkey("up"), "Up")
    check(on(at) == first, "Up went to %r, from %r" % (on(at), first))
    hand.shot("4-changed")
    hand.keys("\x1b")

    # All three: only the genre is typed.
    hand.click(500, row(1))
    hand.step("music: 3 songs chosen", lambda: guest.sendkey("ctrl-a"), "Control A")
    hand.step("music: info on 3 songs", lambda: hand.keys("i"), "I on three songs")
    hand.shot("5-several")
    hand.keys("\t\t\tFolk")
    hand.step("music: info kept, genre of 3 songs", lambda: hand.keys("\r"), "a genre for three")
    hand.shot("6-kept")

    def disk(tag):
        hand.stopped = hand.stopped or len(guest.seen)
        R.stop_desktop(guest)
        at = len(guest.seen)
        guest.type("for _, p in ipairs{%s} do local a = fs.getattr(p) print('%s ' .. p .. ' ' .. "
                   "tostring(a['audio:own_artist']) .. '|' .. tostring(a['audio:own_genre']) .. '|' .. "
                   "tostring(a['audio:own_album'])) end print('%s' .. 'done')"
                   % (", ".join("'%s'" % n for n in made), tag, tag))
        guest.wait_for_line(tag + "done", "the facts read from the disk", at)
        return sorted(re.findall(tag + r" /Home/\S+ ([^\r\n]+)", guest.seen[at:]))

    kept = disk("KEPT")
    check(kept == ["Ana Lindqvist|Folk|nil", "nil|Folk|nil", "nil|Folk|nil"],
          "the disk keeps %r" % kept)

    # Opened again: there, and taken away.
    mark = len(guest.seen)
    guest.type("wm music")
    hand.place = P.window_of(guest, mark)
    guest.wait_for_line("music: library 3 songs", "Music to open again", mark)
    hand.click(60, PL.SONGS_ROW)
    n = 0
    while n < 3:
        n += 1
        hand.click(500, row(n))
        at = len(guest.seen)
        hand.step("music: info on ", lambda: hand.keys("i"), "I after opening again")
        if on(at) == first:
            break
        hand.keys("\x1b")
    size = re.findall(r"music: info on .+, (\d+)x(\d+)", guest.seen[at:])[-1]
    w, h = (int(v) for v in size)
    left, top = (1080 - w) // 2, max(0, (660 - h) * 2 // 5)
    hand.shot("7-again")
    hand.step("music: info as the file says", lambda: hand.click(left + 60, top + h - 28),
              "As the File Says")
    hand.shot("8-back")
    hand.keys("\x1b")
    back = disk("BACK")
    check(back == ["nil|Folk|nil", "nil|Folk|nil", "nil|nil|nil"], "put back, the disk keeps %r" % back)


def untouched(disk):
    """The songs whose bytes on the disk are not those they were made with."""
    out = []
    for name, was in made.items():
        copy = disk + ".song"
        subprocess.run([P.LUA, os.path.join(HERE, "kfs.lua"), "get", disk, name, copy],
                       check=True, capture_output=True, cwd=P.ROOT)
        with open(copy, "rb") as f:
            now = f.read()
        if hashlib.sha256(now).digest() != hashlib.sha256(was).digest():
            out.append("%s: %d bytes, from %d" % (name, len(now), len(was)))
    return out


if __name__ == "__main__":
    code = PL.on_music("info", make, 3, act,
                       "Music's Info - an artist changed, a genre given to three songs, a year "
                       "refused, and a song put back as its file says")
    changed = untouched(os.environ["KOSMOS_DISK"]) if "KOSMOS_DISK" in os.environ else ["no disk"]
    for line in changed:
        print("FAIL: a file was written to: " + line)
    if not changed:
        print("info: all %d files hold the bytes they were made with" % len(made))
    sys.exit(1 if changed else code)

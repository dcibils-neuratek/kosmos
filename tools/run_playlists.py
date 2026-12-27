#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's playlists and ratings, used with a pointer and keys (`docs/player.md` P8).

Three songs on a made disk. A playlist is made from the sidebar, filled by a
drag from the song list and from a song's right click, put in order by a drag
inside it, renamed, and moved to the Trash; a song is rated by its stars.
Each step is read from what Music says, and the playlist and the rating are
then read from the disk by the shell, after the desktop has stopped.

Controls: a playlist's name with a / is refused and makes nothing, and the
same drag that orders a playlist changes nothing in Songs, which has no order
of its own to change.

Usage: run_playlists.py IMAGE APPS [--shots FOLDER]
"""

import os
import re
import sys
import time
import types

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_player as P                                      # noqa: E402
import scratch                                              # noqa: E402

# Where `music.lua` puts things, from the window's corner.
SIDE, TOP, HEAD_ROW, ROW = 206, 46, 30, 31
SIDEBAR = TOP + 8
SONGS_ROW = SIDEBAR + 24 + 17             # Songs, the sidebar's first row
LISTS = SIDEBAR + 24 + 5 * 35 + 12 + 24 + 4 * 35   # below the four that ship
RATING_X = SIDE + 744 + 3 * 13 + 4              # the fourth star
WARM = "/Home/Music/Playlists/"


def hands(R, guest, place, check, shots):
    """A pointer and a keyboard on Music's window, in pixels from its corner.

    `hand.place` is where the window is, to be set again when it is opened
    again; `hand.stopped`, set by a suite that stops the desktop, how much the
    guest had said by then."""
    width, height, _ = R.parse_ppm(guest.screendump())
    hand = types.SimpleNamespace(place=place, stopped=None)

    def to(x, y):
        guest.mouse_to(*R._to_tablet(x, y, width, height))
        time.sleep(0.12)

    def click(dx, dy, button="left"):
        to(hand.place[0] + dx, hand.place[1] + dy)
        guest.mouse_button(True, button)
        time.sleep(0.1)
        guest.mouse_button(False, button)
        time.sleep(0.25)

    def holding(key, act):
        """`act` run while `key` is held down."""
        guest.monitor.sendall(("sendkey %s 1500\n" % key).encode())
        time.sleep(0.4)
        act()
        time.sleep(1.4)

    def drag(x0, y0, x1, y1, name=None):
        to(hand.place[0] + x0, hand.place[1] + y0)
        guest.mouse_button(True)
        time.sleep(0.1)
        for i in range(1, 9):
            to(hand.place[0] + x0 + (x1 - x0) * i // 8, hand.place[1] + y0 + (y1 - y0) * i // 8)
        if name:
            shot(name)
        guest.mouse_button(False)
        time.sleep(0.4)

    def says(words, mark, seconds=8):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            guest._read_available()
            if words in guest.seen[mark:]:
                return True
            time.sleep(0.1)
        return False

    def step(words, act, complaint):
        at = len(guest.seen)
        act()
        check(says(words, at), "%s: Music never said %r, but %r"
              % (complaint, words, [l for l in guest.seen[at:].splitlines()
                                    if "music:" in l][-4:]))

    def keys(text):
        guest.proc.stdin.write(text.encode())
        guest.proc.stdin.flush()
        time.sleep(0.5)

    def shot(name):
        if shots:
            time.sleep(0.4)
            import run_gallery

            with open(os.path.join(shots, name + ".png"), "wb") as f:
                f.write(run_gallery.png(*R.parse_ppm(guest.screendump())))

    def first_menu(n, at):
        """Presses row `n` of the menu a right click opened."""
        end = time.monotonic() + 8
        while time.monotonic() < end:
            guest._read_available()
            m = re.search(r"menu, rows of (\d+), (\d+) wide at (\d+),(\d+)", guest.seen[at:])
            if m:
                tall, _, x, y = (int(v) for v in m.groups())
                time.sleep(0.3)
                click(x + 40 - hand.place[0], y + 2 + (n - 1) * tall + tall // 2 - hand.place[1])
                return
            time.sleep(0.1)
        raise R.Failure("a right click opened no menu")

    def item(words, at):
        """Presses the submenu item `words`, where the kit says it is."""
        end = time.monotonic() + 8
        while time.monotonic() < end:
            guest._read_available()
            m = re.findall(r"menu item %s at (\d+),(\d+)" % re.escape(words), guest.seen[at:])
            if m:
                time.sleep(0.3)
                click(int(m[-1][0]) - hand.place[0], int(m[-1][1]) - hand.place[1])
                return
            time.sleep(0.1)
        raise R.Failure("no menu showed %r" % words)

    for f in (click, drag, holding, says, step, keys, shot, first_menu, item):
        setattr(hand, f.__name__, f)

    return hand


def on_music(name, make, count, act, about, start="wm music", wav=None, extra=()):
    """Runs `act(guest, hand, check)` on Music, opened over the `count` songs
    `make(folder)` gives, with the image, the applications and `--shots` from
    the command line; `start` is what is typed at the prompt, `wav` a file in
    the folder for what the sound card plays, and `extra` more of QEMU's
    arguments. Returns the exit code, and says `about` when it passed."""
    image = sys.argv[1]
    shots = sys.argv[sys.argv.index("--shots") + 1] if "--shots" in sys.argv else None
    work = scratch.directory(name)
    disk = os.path.join(work, "disk.img")
    passed, fails = [], []

    def check(ok, complaint):
        (passed if ok else fails).append(complaint)

    if not P.make_disk(image, disk, make(work)):
        return 1

    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                              # noqa: E402

    sound = "wav,id=snd0,path=" + os.path.join(work, wav) if wav else "none,id=snd0"

    R.extra_args(image, ["-audiodev", sound, "-device", "ich9-intel-hda",
                         "-device", "hda-output,audiodev=snd0", *extra])
    guest = R.Guest(image, 180)
    guest.wav = os.path.join(work, wav) if wav else None

    try:
        guest.wait_for("kosmos>", "a shell prompt")
        mark = len(guest.seen)
        guest.type(start)
        place = P.window_of(guest, mark)

        if place is None:
            raise R.Failure("Music's window never opened")

        guest.wait_for_line("music: library %d song" % count, "Music to read its library", mark)
        time.sleep(1)
        hand = hands(R, guest, place, check, shots)
        act(guest, hand, check)
        check(not re.search(r"process \d+ \(music\) ended", guest.seen[mark:hand.stopped]),
              "Music stopped")
    except R.Failure as e:
        fails.append(str(e))
    finally:
        if fails:
            P.say_starved(guest)

        if shots:
            with open(os.path.join(shots, "guest.log"), "w") as f:
                f.write(guest.seen)

        guest.close()

    for f in fails:
        print("FAIL: " + f)

    if not fails:
        print("PASS: %d checks on %s" % (len(passed), about))

    return 1 if fails else 0


def main():
    image = sys.argv[1]
    shots = sys.argv[sys.argv.index("--shots") + 1] if "--shots" in sys.argv else None
    work = scratch.directory("playlists")
    disk = os.path.join(work, "disk.img")
    checks, fails = 0, []

    def check(ok, complaint):
        nonlocal checks
        if ok:
            checks += 1
        else:
            fails.append(complaint)

    if not P.make_disk(image, disk, P.make_album(work)):
        return 1

    os.environ["KOSMOS_DISK"] = disk
    import run_screenshot as R                              # noqa: E402

    R.extra_args(image, ["-audiodev", "none,id=snd0", "-device", "ich9-intel-hda",
                         "-device", "hda-output,audiodev=snd0"])
    guest = R.Guest(image, 180)

    try:
        guest.wait_for("kosmos>", "a shell prompt")
        mark = len(guest.seen)
        guest.type("wm music")
        place = P.window_of(guest, mark)

        if place is None:
            raise R.Failure("Music's window never opened")

        guest.wait_for_line("music: library 3 songs", "Music to read its library", mark)
        time.sleep(1)

        hand = hands(R, guest, place, check, shots)
        click, drag, step, keys = hand.click, hand.drag, hand.step, hand.keys
        shot, first_menu, item = hand.shot, hand.first_menu, hand.item

        def row(n):
            return TOP + HEAD_ROW + (n - 1) * ROW + ROW // 2

        # Made, empty, and shown.
        click(60, LISTS + 12)
        keys("a/b\r")
        shot("1-name")
        check("music: playlist made" not in guest.seen, "control: a name with a / made a playlist")
        step("music: playlist made, Sunday, 0 songs", lambda: keys("\x7f\x7f\x7fSunday\r"),
             "a playlist made from the sidebar")

        # Control: Songs has no order of its own to drag into.
        click(60, SONGS_ROW)
        at = len(guest.seen)
        drag(400, row(1), 400, row(3) + 12)
        time.sleep(0.5)
        guest._read_available()
        check("music: moved" not in guest.seen[at:], "control: a drag reordered Songs")

        # Filled: one song dragged to it, one from its right click.
        step("music: 1 song added to Sunday",
             lambda: drag(400, row(1), 60, LISTS + 17, "2-drag"), "a song dragged to the playlist")

        def from_menu(n, words):
            at = len(guest.seen)
            click(400, row(n), "right")
            first_menu(4, at)                   # Add to playlist
            shot("3-menu")
            item(words, at)

        for n in (2, 3):
            step("music: 1 song added to Sunday",
                 lambda n=n: from_menu(n, "Sunday"), "song %d from its menu" % n)

        # Rated by its stars, and arranged by a drag.
        step("music: rated ", lambda: click(RATING_X, row(2)), "a star pressed")
        click(60, LISTS + 17)
        shot("4-playlist")
        step("music: moved ", lambda: drag(400, row(1), 400, row(3) + 12, "5-order"),
             "a song dragged down its playlist")
        shot("6-ordered")
        order = [l.split("moved ", 1)[1].split(" in ")[0]
                 for l in guest.seen.splitlines() if "music: moved " in l]

        at = len(guest.seen)
        click(60, LISTS + 17, "right")
        first_menu(1, at)
        step("music: playlist Sunday renamed Monday", lambda: keys("\x7f" * 6 + "Monday\r"),
             "a playlist renamed")

        def read_disk(tag):
            R.stop_desktop(guest)
            at = len(guest.seen)
            guest.type("local p = fs.read('%sMonday') for i, s in ipairs(p and p.songs or {}) do "
                       "print('%s' .. i .. ' ' .. s .. ' ' .. tostring((fs.getattr(s) or {})"
                       "['audio:rating'])) end print('%s' .. 'done')" % (WARM, tag, tag))
            guest.wait_for_line(tag + "done", "the playlist read from the disk", at)
            return re.findall(tag + r"\d+ (/Home/Music/\S+) (\S+)", guest.seen[at:])

        kept = read_disk("KEPT")
        check(len(kept) == 3, "the disk holds %r, where three songs were added" % kept)
        check(len(kept) == 3 and len(order) == 1
              and order[0].split()[-1].split("-")[-1] in kept[2][0],
              "the song moved to the end, %r, is not last on the disk: %r" % (order, kept))
        check(sorted(r for _, r in kept) == ["4", "nil", "nil"],
              "one song was given four stars, and the disk says %r" % kept)

        # Opened again, it is there; then thrown away, and its songs stay.
        mark = len(guest.seen)
        guest.type("wm music:/Home/nowhere/song.mp3")
        hand.place = P.window_of(guest, mark)
        guest.wait_for_line("music: library 3 songs", "Music to open again", mark)
        time.sleep(1)

        # The path that is not there: the sidebar's foot opens its reason.
        shot("7-foot")
        step("music: couldn't read /Home/nowhere/song.mp3: there is nothing there",
             lambda: click(60, hand.place[3] - P.NOW_H - 15), "what could not be read")
        shot("7-unread")
        keys("\x1b")

        # Several songs: reached with Shift, dragged to the end together.
        click(60, LISTS + 17)
        first = [p.rsplit("/", 1)[1] for p, _ in kept]
        click(400, row(1))
        step("music: 2 songs chosen", lambda: hand.holding("shift", lambda: click(400, row(2))),
             "Shift and a press on the second song")
        step("music: moved 2 songs in Monday",
             lambda: drag(400, row(1), 400, row(3) + 12, "7-two"), "two songs dragged together")

        # Control takes one away; a plain press on one of them leaves only it.
        step("music: 1 song chosen", lambda: hand.holding("ctrl", lambda: click(400, row(2))),
             "Control and a press on a chosen song")

        # Every song, by Control A, dropped on New playlist.
        step("music: 3 songs chosen", lambda: guest.sendkey("ctrl-a"), "Control A")
        shot("7-all")

        # Copied and pasted: the playlist has them already.
        step("wm: the clipboard holds text files", lambda: guest.sendkey("ctrl-c"), "Control C")
        step("music: 0 songs added to Monday", lambda: guest.sendkey("ctrl-v"), "Control V")
        drag(400, row(2), 60, LISTS + 17 + 30, "7-drag")
        step("music: playlist made, Every, 3 songs", lambda: keys("Every\r"),
             "three songs dropped on New playlist")
        swapped = read_disk("SWAP")
        check([p.rsplit("/", 1)[1] for p, _ in swapped] == first[2:] + first[:2],
              "two songs moved to the end: %r, from %r" % (swapped, first))

        mark = len(guest.seen)
        guest.type("wm music")
        hand.place = P.window_of(guest, mark)
        guest.wait_for_line("music: library 3 songs", "Music to open a third time", mark)
        time.sleep(1)
        at = len(guest.seen)
        click(60, LISTS + 17 + 35, "right")
        step("music: playlist Monday in the Trash", lambda: first_menu(2, at),
             "a playlist thrown away")
        shot("7-gone")
        check(read_disk("GONE") == [], "the playlist is still there after Move to Trash")
        at = len(guest.seen)
        guest.type("print('LEFT' .. ' ' .. #fs.list('/Home/Music/Tones') .. ' ' .. "
                   "tostring(fs.getattr('/Home/Desktop/Trash/Monday') ~= nil))")
        guest.wait_for_line("LEFT 2 true", "its songs left and the playlist in the Trash", at)
        checks += 1
    except R.Failure as e:
        fails.append(str(e))
    finally:
        if fails:
            P.say_starved(guest)

        if shots:
            with open(os.path.join(shots, "guest.log"), "w") as f:
                f.write(guest.seen)

        guest.close()

    if fails:
        print("FAIL: %d of %d checks on Music's playlists:" % (len(fails), len(fails) + checks))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on Music's playlists: made, filled, ordered, renamed, rated, "
          "kept on the disk and thrown away" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

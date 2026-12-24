#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's column browser, used with a pointer (`docs/player.md` P8).

Four songs of two genres, three artists and three albums. A genre narrows the
artists, the albums and the songs; an artist and an album narrow them again;
All widens them; another genre drops an artist it does not have.

Then a smart playlist is made in the sheet the sidebar opens: its rule typed,
the songs that match counted as it is, a second rule added and taken away, a
name with a / refused; saved, edited from its right click, and removed.

Control: with the columns hidden, the same press picks nothing.

Usage: run_columns.py IMAGE APPS [--shots FOLDER]
"""

import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_player as P                                      # noqa: E402
import run_playlists as L                                   # noqa: E402

SONGS = (("Lanterns", "Folk", "Ana Lind", "Night Ferry"),
         ("Kept Warm", "Folk", "Ana Lind", "Paper Moons"),
         ("Tides", "Folk", "Orrin Hale", "Nightjar"),
         ("Glass", "Jazz", "Mirae", "Weather"))
NAMES, LINE = 28, 24
RULE = 54 + 39 + 6 + 39           # the first rule, from the sheet's top


def make_songs(work):
    out = []
    for i, (title, genre, artist, album) in enumerate(SONGS):
        path = os.path.join(work, "%d.flac" % i)
        P.ff("-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=1",
             "-c:a", "flac", "-metadata", "title=" + title, "-metadata", "genre=" + genre,
             "-metadata", "artist=" + artist, "-metadata", "album=" + album, path)
        out.append("%s:/Home/Music/%s/%s.flac" % (path, album, title))
    return out


def act(guest, hand, check):
    wide = (hand.place[2] - L.SIDE) // 3

    def pick(column, n):
        """Presses line `n` of a column, 0 being All."""
        hand.click(L.SIDE + column * wide + 40, L.TOP + NAMES + n * LINE + LINE // 2)

    pick(0, 1)
    check("music: genre" not in guest.seen, "control: a hidden column picked something")

    hand.step("music: columns shown", lambda: hand.keys("\x02"), "Control B")
    hand.shot("1-shown")
    hand.step("music: genre Folk, 3 songs", lambda: pick(0, 1), "a genre")
    hand.step("music: artist Ana Lind, 2 songs", lambda: pick(1, 1), "an artist")
    hand.step("music: album Paper Moons, 1 song", lambda: pick(2, 2), "an album")
    hand.shot("2-picked")
    hand.step("music: album all, 2 songs", lambda: pick(2, 0), "All albums")
    hand.step("music: genre Jazz, 1 song", lambda: pick(0, 2), "another genre")
    hand.step("music: genre all, 4 songs", lambda: pick(0, 0), "All genres")
    hand.step("music: columns hidden", lambda: hand.keys("\x02"), "Control B again")

    # The sheet, two fifths of the way down the window; `tall` is its height.
    def sheet_at(at):
        if not hand.says("smartsheet: ", at):
            raise RuntimeError("no sheet")
        tall = int(re.findall(r"smartsheet: \d+ rules, 640x(\d+)", guest.seen[at:])[-1])
        return (hand.place[2] - 640) // 2, (hand.place[3] - tall) * 2 // 5, tall

    at = len(guest.seen)
    hand.click(60, L.LISTS + 30)                # New smart playlist, under New playlist
    left, top, tall = sheet_at(at)
    hand.keys("Folk/tales")
    hand.click(left + 400, top + RULE + 15)
    hand.step("smartsheet: 3 songs match", lambda: hand.keys("Folk"), "the rule typed")
    hand.shot("3-sheet")
    hand.step("smartsheet: 2 rules", lambda: hand.click(left + 50, top + tall - 28), "Add a rule")
    left, top, tall = sheet_at(at)
    hand.step("smartsheet: 1 song matches", lambda: hand.keys("Orrin"), "the second rule typed")
    hand.shot("4-two")
    hand.step("smartsheet: 1 rules", lambda: hand.click(left + 609, top + RULE + 39 + 15),
              "the second taken away")
    left, top, tall = sheet_at(at)
    hand.step("smartsheet: 3 songs match", lambda: None, "three again")
    at = len(guest.seen)
    hand.step("smartsheet: not kept: A playlist's name cannot have a /", lambda: hand.keys("\r"),
              "a name with a /")
    check("music: smart playlist" not in guest.seen[at:]
          and "songs match" not in guest.seen[at:], "control: it was kept, or the reason went")
    hand.click(left + 500, top + 70)
    hand.step("music: smart playlist Folk, 3 songs", lambda: hand.keys("\x7f" * 6 + "\r"), "Save")
    hand.shot("5-saved")

    at = len(guest.seen)
    hand.click(60, L.LISTS + 17, "right")
    hand.first_menu(1, at)
    left, top, tall = sheet_at(at)
    hand.shot("6-edit")
    hand.step("music: smart playlist Folk, 1 song",
              lambda: (hand.click(left + 480, top + RULE + 15), hand.keys("\x7f" * 4 + "Jazz\r")),
              "edited to Jazz")
    at = len(guest.seen)
    hand.click(60, L.LISTS + 17, "right")
    hand.step("music: smart playlist Folk removed", lambda: hand.first_menu(2, at), "Move to Trash")


if __name__ == "__main__":
    sys.exit(L.on_music("columns", make_songs, 4, act,
                        "Music's column browser: narrowed and widened; and a smart playlist made, edited and removed"))

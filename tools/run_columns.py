#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's column browser, used with a pointer (`docs/player.md` P8).

Four songs of two genres, three artists and three albums. A genre narrows the
artists, the albums and the songs; an artist and an album narrow them again;
All widens them; another genre drops an artist it does not have.

Control: with the columns hidden, the same press picks nothing.

Usage: run_columns.py IMAGE APPS [--shots FOLDER]
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import run_player as P                                      # noqa: E402
import run_playlists as L                                   # noqa: E402

SONGS = (("Lanterns", "Folk", "Ana Lind", "Night Ferry"),
         ("Kept Warm", "Folk", "Ana Lind", "Paper Moons"),
         ("Tides", "Folk", "Orrin Hale", "Nightjar"),
         ("Glass", "Jazz", "Mirae", "Weather"))
NAMES, LINE = 28, 24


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


if __name__ == "__main__":
    sys.exit(L.on_music("columns", make_songs, 4, act,
                        "Music's column browser: narrowed by genre, artist and album, and widened"))

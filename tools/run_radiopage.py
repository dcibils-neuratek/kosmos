#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Music's Radio page, used with a pointer and keys (`docs/player.md` P12).

A station on this Mac (`run_radio.py`'s: a tone as MP3, reached by a redirect
and a .pls, with names inside its sound) is added on the page's sheet, which
says what it sends and fills in its name, and is played by a double click. Its
names are read, the sound card's tone is counted, Pause ends the connection
and Play begins another. The kept list is then read from the disk.

Control: a station that sends AAC is refused on the sheet with the reason, and
Add keeps nothing.

Usage: run_radiopage.py IMAGE APPS [--shots FOLDER]
"""

import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_playlists as PL                                  # noqa: E402
import run_radio                                            # noqa: E402

RADIO_ROW = PL.SIDEBAR + 24 + 4 * 35 + 17
PLAY = (16 + 68 + 14 + 66 + 16, 660 - 96 + 52 + 16)         # the strip's play button


def make(work):
    song = os.path.join(work, "song.flac")
    subprocess.run([run_radio.FFMPEG, "-y", "-loglevel", "error", "-f", "lavfi", "-i",
                    "sine=frequency=440:duration=8", song], check=True)
    return [song + ":/Home/Music/song.flac"]


def act(guest, hand, check):
    # The first name lasts seconds after the burst the station begins with, so
    # the page, which looks four times a second, shows it.
    httpd, asked = run_radio.serve(run_radio.station_bytes(), first_name=16)
    base = "http://10.0.2.2:%d" % httpd.server_address[1]

    def add(address, answer):
        at = len(guest.seen)
        hand.click(1080 - 210, 23)
        hand.keys(address)
        check(hand.says("radio: probe, " + answer, at, 20), "the sheet never said %r for %s: %r"
              % (answer, address, [l for l in guest.seen[at:].splitlines() if "radio:" in l]))

    try:
        hand.click(60, RADIO_ROW)
        hand.shot("1-empty")

        add(base + "/aac", "It sends AAC. Kosmos only plays MP3")
        hand.shot("2-refused")
        at = len(guest.seen)
        hand.keys("\r")
        check(not hand.says("radio: kept", at, 1), "a station that cannot be played was kept")
        hand.keys("\x1b")

        add(base + "/tune", "Answering: MP3, 128 kbps, with song names")
        hand.shot("3-answering")
        hand.step("radio: kept Kosmos test station, 1 stations", lambda: hand.keys("\r"),
                  "adding the station")

        def twice():
            hand.click(500, PL.TOP + 30 + 21)
            hand.click(500, PL.TOP + 30 + 21)

        hand.step("radio: Kosmos test station plays First Light - Ana", twice, "a double click")
        check(hand.says("plays Caf\u00e9 - Leo", 0, 10), "the second name was not read")
        time.sleep(2)
        hand.shot("4-playing")
        at = len(guest.seen)
        hand.click(500, PL.TOP + 30 + 21, "right")
        time.sleep(0.8)
        hand.shot("4-menu")
        hand.keys("\x1b")

        was = asked["station"]
        hand.step("radio: paused", lambda: hand.click(*PLAY), "Pause")
        time.sleep(1.5)
        check(asked["station"] == was, "a paused station was asked again")
        hand.step("plays First Light - Ana", lambda: hand.click(*PLAY), "Play again")
        check(asked["station"] == was + 1, "Play did not join the station again: %d, %d"
              % (was, asked["station"]))
        hand.shot("5-again")

        # A song stops the station.
        hand.click(60, PL.SONGS_ROW)
        hand.step("music: heard song", lambda: (hand.click(500, PL.TOP + 30 + 15),
                                                hand.click(500, PL.TOP + 30 + 15)), "a song")
        now = asked["station"]
        time.sleep(6)
        check(asked["station"] == now, "the station went on under the song")
        hand.shot("6-song")
        seconds, loudest = run_radio.heard(guest.wav)
        print("radiopage: the station was asked %d times; %.1f s of sound, its loudest %d"
              % (asked["station"], seconds, loudest))
        check(seconds > 4 and loudest > 1000, "the sound card heard %.1f s, loudest %d"
              % (seconds, loudest))
    finally:
        httpd.shutdown()

    import run_screenshot as R

    hand.stopped = len(guest.seen)
    R.stop_desktop(guest)
    at = len(guest.seen)
    guest.type("print('KEPT ' .. tostring(fs.read('/Home/Library/Stations')):gsub('%c', '|'))")
    guest.wait_for_line("KEPT kosmos stations 1|" + base + "/tune|Kosmos test station|Test tones|MP3",
                        "the station on the disk", at)


if __name__ == "__main__":
    sys.exit(PL.on_music("radiopage", make, 1, act,
                         "Music's Radio page - a station added on its sheet, its names read and its "
                         "tone heard, paused and joined again, AAC refused, a song in its place",
                         wav="heard.wav"))

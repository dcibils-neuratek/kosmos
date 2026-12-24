#!/usr/bin/env python3
# Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""What reaches a USB speaker, held to the files bit for bit.

An album of four songs is played through QEMU's USB speaker, which takes
48 kHz / 16-bit. The first two are one noise cut in half, and the recording
has to hold that noise byte for byte across the join. The last two are a tone
at 44.1 kHz and one at 48, so the stream changes its rate twice, and the
silence at each change is measured.

Controls: the volume lowered, and the noise at 44.1 kHz. Neither may be found
in the recording, and Music has to say why.

    python3 tools/run_playerexact.py <image> <apps folder> [--shots <folder>]
"""

import array
import os
import random
import re
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import run_player as P                                      # noqa: E402
import run_playlists as L                                   # noqa: E402
import scratch                                              # noqa: E402

NAME = "playerexact"
WORK = scratch.directory(NAME)
SPEAKER = os.path.join(WORK, "speaker.wav")
FRAME = 4                                   # bytes: two channels of 16 bits
HEAD = 4096 * FRAME                         # what a search aligns by
FRAMES, CUT = 48000 * 8, 190123             # the noise, and where it is cut
TONE_SECONDS = 3
QUIET = 200                                 # a sample under this is silence
CHANGE_MOST_MS = 150                        # what the two changes of rate may cost


def noise():
    """Eight seconds of noise, the same in every run, as 16-bit stereo."""
    data = array.array("h")
    data.frombytes(random.Random(2026).randbytes(FRAMES * FRAME))
    return array.array("h", (v >> 2 for v in data)).tobytes()


def make_songs(work):
    whole, out = noise(), []

    def song(track, name, source, *args):
        path = os.path.join(work, name + ".flac")
        P.ff(*source, "-c:a", "flac", "-sample_fmt", "s16", *args, "-metadata", "title=" + name,
             "-metadata", "artist=The Trees", "-metadata", "album=Orchard",
             "-metadata", "track=%d" % track, path)
        out.append("%s:/Home/Music/Orchard/%02d-%s.flac" % (path, track, name))

    def raw(name, data, rate):
        path = os.path.join(work, name + ".raw")
        with open(path, "wb") as f:
            f.write(data)
        return ("-f", "s16le", "-ar", str(rate), "-ac", "2", "-i", path)

    def tone(rate):
        return ("-f", "lavfi", "-i", "aevalsrc=0.25*sin(2*PI*500*t)|0.25*sin(2*PI*500*t):s=%d:d=%d"
                % (rate, TONE_SECONDS))

    song(1, "Ash", raw("a", whole[:CUT * FRAME], 48000))
    song(2, "Beech", raw("b", whole[CUT * FRAME:], 48000))
    song(3, "Cedar", tone(44100))
    song(4, "Dogwood", tone(48000))
    song(5, "Elm", raw("e", whole, 44100))
    return out


def recorded(since):
    with open(SPEAKER, "rb") as f:
        f.seek(since)
        return f.read()


def matched(sound, wanted):
    """How many of `wanted`'s frames are in `sound` in a row from its first,
    0 when its first 4096 are nowhere."""
    at = sound.find(wanted[:HEAD])
    if at < 0:
        return 0
    n = min(len(sound) - at, len(wanted))
    if sound[at:at + n] == wanted[:n]:
        return n // FRAME
    return next(i for i in range(n) if sound[at + i] != wanted[i]) // FRAME


def silences(sound):
    """Each silence between two sounds, in milliseconds, over 1 of them."""
    left = array.array("h", sound[:len(sound) // FRAME * FRAME])[::2]
    out, last = [], None
    for i, v in enumerate(left):
        if abs(v) >= QUIET:
            if last is not None and i - last > 48:
                out.append((i - last) / 48.0)
            last = i
    return out


def clocked(run):
    """`run`'s answer, and how many milliseconds the recording fell behind the
    clock meanwhile: time in which the speaker was sent nothing at all."""
    looks, done = [], threading.Event()

    def look():
        while not done.wait(0.01):
            looks.append(time.monotonic() - os.path.getsize(SPEAKER) / (48000.0 * FRAME))

    watcher = threading.Thread(target=look)
    watcher.start()
    try:
        answer = run()
    finally:
        done.set()
        watcher.join()

    # The least of each second: the file grows a block at a time.
    first, last = min(looks[:100]), min(looks[-100:])
    return answer, 1000 * (last - first)


def act(guest, hand, check):
    whole = noise()
    wide, strip = hand.place[2], hand.place[3] - P.NOW_H

    def row(n):
        hand.click(400, L.TOP + L.HEAD_ROW + (n - 1) * L.ROW + L.ROW // 2)

    def play(n, name, badge):
        start = os.path.getsize(SPEAKER)
        row(n)
        hand.step("music: badge " + badge, lambda: hand.keys("\r"), name)
        return start - (start - P.WAV_HEADER) % FRAME

    # The album: one noise over two songs, then two changes of rate.
    at = len(guest.seen)
    start = play(1, "the album", "FLAC 48 kHz / 16-bit \u00b7 bit-perfect")
    time.sleep(1)
    reached, behind = clocked(lambda: hand.says("music: heard Elm", at, 40))
    check(reached, "the fifth song was never reached")
    guest._read_available()
    order = re.findall(r"music: heard (\w+)", guest.seen[at:])
    check(order == ["Ash", "Beech", "Cedar", "Dogwood", "Elm"], "the songs were heard as %r" % order)
    sound = recorded(start)
    n = matched(sound, whole)
    check(n == FRAMES, "the speaker got %d of the noise's %d frames unchanged; the songs join at %d"
          % (n, FRAMES, CUT))

    # Silences after the noise: into the 44.1 kHz tone, and out of it.
    tail = sound[sound.find(whole[:HEAD]) + FRAMES * FRAME:]
    gaps = silences(whole[-HEAD:] + tail)
    print("at the changes of rate: %s ms of silence, and %.0f ms with nothing sent"
          % (", ".join("%.1f" % g for g in gaps[:2]), behind))
    check(sum(gaps[:2]) + behind <= CHANGE_MOST_MS,
          "the two changes of rate cost %.0f ms, more than %d"
          % (sum(gaps[:2]) + behind, CHANGE_MOST_MS))

    # Control: the same bytes with a period of silence put in at the join.
    broken = whole[:CUT * FRAME] + bytes(1024) + whole[CUT * FRAME:]
    check(matched(broken, whole) == CUT, "control: a silence at the join was not found")

    # Control: at 44.1 kHz the speaker's rate changes the noise.
    time.sleep(3)
    guest._read_available()
    badge = re.findall(r"music: badge (.*)", guest.seen[at:])[-1].strip()
    check(badge == "FLAC 44.1 kHz / 16-bit \u00b7 converted (rate)", "the last song's badge is " + badge)
    check(matched(recorded(start)[len(sound):], whole) == 0,
          "control: a converted song was found unchanged")

    # Control: and so does the volume, a little under full.
    at = len(guest.seen)
    hand.click(wide - 470 + 96, strip + 68)
    start = play(1, "the volume lowered", "FLAC 48 kHz / 16-bit \u00b7 converted (volume")
    time.sleep(3)
    check(matched(recorded(start), whole) == 0, "control: a quieter song was found unchanged")
    hand.shot("exact")


if __name__ == "__main__":
    sys.exit(L.on_music(NAME, make_songs, 5, act,
                        "what reaches a USB speaker: two songs bit for bit across their join, "
                        "and the silence at a change of rate", wav="heard.wav",
                        extra=("-device", "qemu-xhci,id=usb9",
                               "-audiodev", "wav,id=spk0,path=%s,out.frequency=48000,"
                               "out.channels=2,out.format=s16" % SPEAKER,
                               "-device", "usb-audio,bus=usb9.0,audiodev=spk0")))

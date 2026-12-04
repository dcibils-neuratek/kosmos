#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Super Nintendo on the machine: a ROM from the drive, a picture, sound.

A ROM read from `/Home/roms/snes` into a region, the core loaded, a window
drawing the game, and its sound going through the audio server to a device.
And the number this port was started to find out: how many frames a second
the core manages under QEMU's TCG, which `snes.lua` reports every ten
seconds. Enter is pressed to get past title screens, and whether it reached
the pad is not checked - the saved pictures show it.

**The ROM is not in the repository**, so this needs one:
`make snes-check ROM=/path/to/game.sfc`. It goes on a disk image of its own
under `build/snes/`, never on `build/kosmos.img`.

**The sound is heard rather than trusted.** The guest gets virtio-sound with
QEMU's WAV writer behind it, so what came out of the device is
`build/snes/sound.wav` afterwards, and the check is that it is not silence.
Under TCG the core runs at a third of the console's speed, so most of that
file is the gaps between frames; how much of it is sound is reported, not
judged.

The picture is saved as `build/snes/screen.png` and the window alone as
`build/snes/window.png`, because a frame rate says nothing about whether the
frames are right.

Usage: run_snes.py [image] rom [seconds]
"""

import os
import re
import struct
import subprocess
import sys
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
OUT = os.path.join(ROOT, "build", "snes")
DISK = os.path.join(OUT, "snes.img")
WAV = os.path.join(OUT, "sound.wav")
LUA = os.path.join(ROOT, "build", "host", "lua")

# QEMU's WAV writer: a 44-byte header, then 16-bit stereo little-endian.
WAV_HEADER = 44

REPORT = re.compile(r"snes: ([\d.]+) frames a second of ([\d.]+), "
                    r"([\d.]+) ms emulating each, (\d+) frames of sound dropped")


def soak(guest, seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        guest._read_available()
        time.sleep(0.25)


def said_after(guest, mark, text, seconds):
    """Whether `text` appears after `mark` within `seconds`."""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        guest._read_available()
        if text in guest.seen[mark:]:
            return True
        time.sleep(0.25)
    return text in guest.seen[mark:]


def png(path, w, h, rgb):
    """RGB bytes to a PNG, with nothing but zlib."""
    rows = b"".join(b"\x00" + rgb[y * w * 3:(y + 1) * w * 3] for y in range(h))

    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n"
                + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(rows, 6))
                + chunk(b"IEND", b""))


def crop(sw, rgb, x, y, w, h):
    return b"".join(rgb[(row * sw + x) * 3:(row * sw + x + w) * 3]
                    for row in range(y, y + h))


def colours(rgb):
    return len({rgb[i:i + 3] for i in range(0, len(rgb), 3 * 7)})


def heard(path):
    """(seconds captured, fraction of frames not silent, loudest sample)."""
    if not os.path.exists(path):
        return 0.0, 0.0, 0

    with open(path, "rb") as f:
        data = f.read()[WAV_HEADER:]

    frames = len(data) // 4

    if frames == 0:
        return 0.0, 0.0, 0

    samples = struct.unpack("<%dh" % (frames * 2), data[:frames * 4])
    live = sum(1 for i in range(frames) if samples[2 * i] or samples[2 * i + 1])
    loudest = max(abs(s) for s in samples)

    return frames / 44100.0, live / frames, loudest


def main():
    args = sys.argv[1:]
    image = args.pop(0) if args and args[0].endswith(".elf") else "build/kosmos.elf"
    rom = args[0] if args else os.environ.get("ROM", "")
    seconds = int(args[1]) if len(args) > 1 else 45

    if not rom or not os.path.isfile(rom):
        print("FAIL: no ROM. make snes-check ROM=/path/to/game.sfc - a ROM of "
              "your own, which is not in the repository.")
        return 1

    # `kfs.lua create` splits `host:guest` at the first colon.
    if ":" in rom:
        print("FAIL: %s has a colon in it, which kfs.lua would read as the end "
              "of the host path - copy the ROM somewhere without one" % rom)
        return 1

    if os.path.getsize(rom) < 0x8000:
        print("FAIL: %s is too small to be a ROM" % rom)
        return 1

    os.makedirs(OUT, exist_ok=True)
    for stale in (DISK, WAV):
        if os.path.exists(stale):
            os.remove(stale)

    # The installed applications - the Super Nintendo among them since 28
    # September, in `/Home/Apps/SNES` (`docs/elf.md` step 5) - and the ROM
    # in /Home/roms/snes, which is a person's own.
    sys.path.insert(0, HERE)
    import installed                                         # noqa: E402

    name = os.path.basename(rom)
    # The Super Nintendo's own files only. Every installed application was
    # put on this disk, and they outgrew it - Flight's and JetSki's images
    # are over a gigabyte together - so the check stopped at "the disk is
    # full" before it booted, and on a disk big enough the guest had no room
    # left for the game's image.
    pairs = [rom + ":/Home/roms/snes/" + name] + \
        [p for p in installed.pairs("x86_64" if "x86_64" in image else "aarch64", None)
         if "/apps/snes/" in p.split(":", 1)[1].lower()]

    # As big as what goes on it, and half again.
    held = sum(os.path.getsize(p.split(":", 1)[0]) for p in pairs)
    mb = max(160, (held * 3 // 2) // (1 << 20) + 32)

    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", DISK, str(mb)] + pairs,
                   check=True)

    # Both read by run_screenshot when it is imported, so they are set first.
    os.environ["KOSMOS_DISK"] = DISK
    os.environ["KOSMOS_AUDIO_WAV"] = WAV
    sys.path.insert(0, HERE)
    import run_screenshot as R                                  # noqa: E402
    from run_screenshot import Guest, Failure, PROMPT, parse_ppm   # noqa: E402

    # On x86-64 the recording is an HDA card's, as `run_film.py` gives one:
    # `KOSMOS_AUDIO_WAV` alone adds a sound device to the ARM board only, so
    # here the console found none and paced itself by the clock.
    if "x86_64" in image:
        R.extra_args(image, ["-audiodev", "wav,id=snd0,path=%s" % WAV,
                             "-device", "ich9-intel-hda", "-device", "hda-output,audiodev=snd0"])

    guest = Guest(image, 600)
    checks = 0
    mark = 0
    reports = []

    try:
        guest.wait_for(PROMPT, "reached a shell")
        mark = len(guest.seen)
        guest.type("wm snes")

        if not said_after(guest, mark, "snes: /Home/roms/snes/", 120):
            raise Failure("the ROM did not start:\n" + guest.seen[mark:][-1500:])
        checks += 1

        if not said_after(guest, mark, "snes: sound, ", 30):
            raise Failure("the machine has a sound device and the ROM opened "
                          "no stream:\n" + guest.seen[mark:][-1500:])
        checks += 1

        where = None
        end = time.monotonic() + 60
        while where is None and time.monotonic() < end:
            soak(guest, 1)
            where = re.search(r"wm: window (.+?) at (\d+),(\d+) (\d+)x(\d+)",
                              guest.seen[mark:])

        if where is None:
            raise Failure("no window:\n" + guest.seen[mark:][-1500:])
        checks += 1

        # Past the title screens: Start, a few times, with time between.
        for _ in range(4):
            soak(guest, 5)
            guest.sendkey("ret")

        soak(guest, seconds)

        reports = REPORT.findall(guest.seen[mark:])

        if not reports:
            raise Failure("the loop never reported its rate:\n"
                          + guest.seen[mark:][-1500:])
        checks += 1

        sw, sh, rgb = parse_ppm(guest.screendump())
        png(os.path.join(OUT, "screen.png"), sw, sh, rgb)

        x, y, w, h = (int(v) for v in where.groups()[1:])
        w, h = min(w, sw - x), min(h, sh - y)
        window = crop(sw, rgb, x, y, w, h)
        png(os.path.join(OUT, "window.png"), w, h, window)

        seen = colours(window)
        if seen <= 8:
            raise Failure("the window holds %d colours - it is not drawing "
                          "the game" % seen)
        checks += 1

        if "died:" in guest.seen[mark:]:
            raise Failure("the process faulted:\n" + guest.seen[mark:][-1500:])
        checks += 1

        # The header (`docs/snes.html`): P pauses, the window drawn paused;
        # a click on the three dots opens the menu with Reset in it; and P
        # again resumes.
        at = len(guest.seen)
        guest.sendkey("p")
        if not said_after(guest, at, "snes: paused at frame", 10):
            raise Failure("P did not pause the game:\n" + guest.seen[at:][-800:])
        soak(guest, 1.5)
        sw, sh, rgb = parse_ppm(guest.screendump())
        png(os.path.join(OUT, "window-paused.png"), w, h, crop(sw, rgb, x, y, w, h))

        dots = re.search(r"snes: the dots at (\d+),(\d+)", guest.seen[mark:])
        if dots is None:
            raise Failure("the window did not say where its three dots are")
        at = len(guest.seen)
        guest.mouse_to(*R._to_tablet(int(dots.group(1)), int(dots.group(2)), sw, sh))
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.1)
        guest.mouse_button(False)
        if not said_after(guest, at, "'s menu item Reset at ", 10):
            raise Failure("a click on the three dots did not open the menu:\n"
                          + guest.seen[at:][-800:])
        soak(guest, 1)
        sw, sh, rgb = parse_ppm(guest.screendump())
        png(os.path.join(OUT, "window-dots.png"), sw, sh, rgb)
        guest.sendkey("esc")
        soak(guest, 0.5)
        at = len(guest.seen)
        guest.sendkey("p")
        if not said_after(guest, at, "snes: resumed at frame", 10):
            raise Failure("P again did not resume the game:\n" + guest.seen[at:][-800:])
        checks += 1
    except Failure as e:
        print("FAIL: %s" % e)
        return 1
    finally:
        # Closed before the WAV is read: QEMU finishes the file on the way out.
        guest.close()

    length, live, loudest = heard(WAV)

    if length < 5 or live == 0 or loudest < 64:
        print("FAIL: the device played %.1f s, %.1f%% of it not silent, loudest "
              "%d - the game's sound did not reach it" % (length, live * 100,
                                                          loudest))
        return 1
    checks += 1

    for fps, target, ms, dropped in reports:
        print("  %5s frames a second of %s, %s ms emulating each, %s frames of "
              "sound dropped" % (fps, target, ms, dropped))

    print("  the device played %.1f s: %.1f%% of it sound, loudest sample %d"
          % (length, live * 100, loudest))

    print("PASS: %d checks on the Super Nintendo (the ROM started, a sound "
          "stream, a window, the rate reported, the game drawn in %d colours, "
          "no fault, paused and its three dots opened from the header, and "
          "sound out of the device). Pictures and sound in "
          "build/snes/." % (checks, seen))
    return 0


if __name__ == "__main__":
    sys.exit(main())

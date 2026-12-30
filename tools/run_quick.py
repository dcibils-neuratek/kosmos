#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Quick settings (`docs/quicksettings.md`, Q1; drawn in
`docs/quicksettings.html`).

One boot of the desktop with a sound card and a /Home, driven by QEMU's
keys and pointer and read back over Telnet:

  1. **Super A opens it**, under the strip at the right, 380 wide, with
     the volume the audio server holds and Do Not Disturb as the
     preference has it, and no brightness row on a machine without a
     backlight.
  2. **Do Not Disturb's tile** turns it on, in the preference the
     notification history's switch writes.
  3. **The volume slider**, pressed at a quarter, sets the audio server's
     master to a quarter; **the speaker** mutes it.
  4. **Escape** closes it; opened again it says Do Not Disturb is on, read
     from the one preference.
  5. **A press outside** closes it.
  6. **Screenshot's tile** closes the panel and takes the screen into
     /Home/Captures, as Print Screen does.

Q2, with the simulated radio and the harness's simulated Bluetooth
adapter: the tiles are Wi-Fi, Bluetooth, Do Not Disturb and Screenshot,
in that order; Wi-Fi's tile turns `wifid`'s radio off and on again,
Bluetooth's the adapter, and Wi-Fi's › opens Network.

Q3, with a VPN kept on the disk: its tile names it, off, and its › opens
Network on the VPN page; Servers counts the Telnet server the harness
runs, and its tile opens Servers.

Q4: a press on the strip's speaker opens them too.

`KEEP_SHOT=path.png` keeps the panel's picture, to be held beside
`docs/quicksettings.html`.

Usage: run_quick.py IMAGE
"""

import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

WORK = scratch.directory("quick")
_DISK = os.path.join(WORK, "disk.img")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "create", _DISK, "16"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))
os.environ["KOSMOS_DISK"] = _DISK

# A VPN kept, so its tile is there (Q3): made-up keys and an endpoint that
# answers nothing, since the suite never turns it on - a tunnel up would
# carry the Telnet session somewhere that does not exist.
_CONF = os.path.join(WORK, "Test.conf")
with open(_CONF, "w") as _f:
    _f.write("[Interface]\nPrivateKey = " + "A" * 43 + "=\nAddress = 10.7.0.2/32\n\n"
             "[Peer]\nPublicKey = " + "B" * 43 + "=\nAllowedIPs = 0.0.0.0/0\n"
             "Endpoint = 10.9.0.1:51820\n")
subprocess.run([os.path.join(os.path.dirname(HERE), "build", "host", "lua"),
                os.path.join(HERE, "kfs.lua"), "put", _DISK, _CONF,
                "/Home/Preferences/VPN/Test.conf"],
               check=True, capture_output=True, cwd=os.path.dirname(HERE))

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402

# `quick.lua`'s layout: the panel's width and padding, the button and row
# heights, the gap, a tile's height, and the slider's knob.
W, PAD, GAP, ROW, BUTTON, TILE_H, KNOB = 380, 14, 12, 40, 34, 64, 16

SOUND = ('local a = use("/Kosmos/Libraries/audio.lua")\n'
         'local s = a.stats() or {}\n'
         'print(("SOUND %s %s"):format(tostring(s.master), tostring(s.master_muted)))\n')

RULES = ('local r = fs.read("/Home/Preferences/notifications")\n'
         'print("RULES dnd=" .. tostring(type(r) == "table" and r.dnd))\n')

CAPTURES = ('for _, e in ipairs(fs.list("/Home/Captures") or {}) do\n'
            '  print("CAPTURE " .. tostring(e.name or e))\n'
            'end\n')


def sound_of(text):
    m = re.search(r"SOUND (\d+) (\w+)", text or "")
    return (int(m.group(1)), m.group(2)) if m else None


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    telnet, web = scratch.port(), scratch.port()
    sound = ("-audiodev", "wav,id=snd0,path=%s" % os.path.join(WORK, "heard.wav"))

    if R.machine(image) == "x86_64":
        sound += ("-device", "ich9-intel-hda", "-device", "hda-output,audiodev=snd0")
    else:
        sound += ("-device", "virtio-sound-device,audiodev=snd0")

    # The simulated radio (`opt/kosmos/wifi=simulated`), so Wi-Fi's tile is
    # there to turn; the harness boots a simulated Bluetooth adapter already.
    sound += ("-fw_cfg", "name=opt/kosmos/wifi,string=simulated")
    guest = S.boot(image, telnet, web, extra=sound)
    checks, fails, said = 0, [], {}
    keep = os.environ.get("KEEP_SHOT")

    def check(ok, complaint):
        nonlocal checks

        if ok:
            checks += 1
        else:
            fails.append(complaint)

    def line(pattern, mark, seconds=20):
        end = time.time() + seconds
        while time.time() < end:
            guest._read_available()
            text = guest.seen[mark:]
            m = re.search(pattern, text[:text.rfind("\n") + 1])
            if m:
                return m
            time.sleep(0.2)
        return None

    def keys(down, *names):
        guest._qmp("input-send-event", {"events": [
            {"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": n}}}
            for n in names]})
        time.sleep(0.25)

    def super_a():
        keys(True, "meta_l")
        keys(True, "a")
        keys(False, "a")
        keys(False, "meta_l")

    def click(x, y):
        guest.mouse_to(*R._to_tablet(x, y, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.2)
        guest.mouse_button(False)
        time.sleep(0.5)

    def opened(mark):
        m = line(r"quick: open at (\d+),(\d+) (\d+)x(\d+), volume (\S+), "
                 r"brightness (\S+), Do Not Disturb (\S+)\r?\n", mark, 40)
        t = line(r"quick: tiles ([a-z ]+); network ([^,]+), Bluetooth ([^,]+), "
                 r"VPN ([^,]+), servers (\d+)\r?\n", mark, 10)
        if m and t:
            said["tiles"] = t.groups()
        return m.groups() if m else None

    def tile_at(x, y, name, more=False):
        """The middle of a tile, or its ›, from the order the panel said."""
        order = (said.get("tiles") or ("",))[0].split()
        i = order.index(name)
        tile_w = (W - 2 * PAD - 8) // 2
        tx = x + PAD + (i % 2) * (tile_w + 8)
        ty = y + PAD + BUTTON + GAP + ROW + GAP + (i // 2) * (TILE_H + 8)
        return (tx + tile_w - 6 - 13 if more else tx + tile_w // 2), ty + TILE_H // 2

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        for name, text in (("sound", SOUND), ("rules", RULES), ("captures", CAPTURES)):
            session.put(text.encode(), "/Temporary/%s.lua" % name)

        width, height, _ = R.parse_ppm(guest.screendump())
        said["sound before"] = session.run("/Temporary/sound.lua").decode(errors="replace")

        # ---- 1: Super A opens it ----
        mark = len(guest.seen)
        super_a()
        first = opened(mark)
        said["first"] = first
        said["window"] = line(r"wm: window Quick Settings at (\S+)", mark, 10)

        if not first:
            print("Super A, and what the machine said:\n" + guest.seen[mark:][-2500:])

        if first:
            x, y = int(first[0]), int(first[1])
            vy = y + PAD + BUTTON + GAP
            ty = y + PAD + BUTTON + GAP + ROW + GAP
            time.sleep(1.0)

            if keep:
                R.write_png(keep, guest.screendump())

            said["first tiles"] = said.get("tiles")

            # ---- 2: Do Not Disturb's tile ----
            mark = len(guest.seen)
            click(*tile_at(x, y, "dnd"))
            said["dnd"] = line(r"quick: Do Not Disturb (on|off)\r?\n", mark, 10)
            said["rules"] = session.run("/Temporary/rules.lua").decode(errors="replace")

            # ---- 3: the volume at a quarter, then muted ----
            slider_x = x + PAD + BUTTON + 8
            slider_w = W - 2 * PAD - BUTTON - 8 - 50
            click(slider_x + KNOB // 2 + (slider_w - KNOB) // 4, vy + ROW // 2)
            # Read until it is no longer the full volume it was.
            until = time.monotonic() + 10
            said["sound quarter"] = None

            while time.monotonic() < until:
                time.sleep(0.5)
                said["sound quarter"] = session.run("/Temporary/sound.lua").decode(errors="replace")
                at = sound_of(said["sound quarter"])

                if at is not None and at[0] < 256:
                    break

            mark = len(guest.seen)
            click(x + PAD + BUTTON // 2, vy + ROW // 2)
            said["mute"] = line(r"quick: muted (on|off)\r?\n", mark, 10)
            said["sound muted"] = session.run("/Temporary/sound.lua").decode(errors="replace")

            # ---- Q2: Wi-Fi's tile turns the radio off, and on ----
            mark = len(guest.seen)
            click(*tile_at(x, y, "wifi"))
            said["wifi off"] = line(r"quick: Wi-Fi (on|off)\r?\n", mark, 10)
            said["radio off"] = line(r"wifid: the radio off", mark, 10)
            mark = len(guest.seen)
            click(*tile_at(x, y, "wifi"))
            said["wifi on"] = line(r"quick: Wi-Fi (on|off)\r?\n", mark, 10)
            said["radio on"] = line(r"wifid: the radio on", mark, 10)

            # ---- Q2: Bluetooth's tile, off and on (the simulated adapter) ----
            mark = len(guest.seen)
            click(*tile_at(x, y, "bt"))
            said["bt off"] = line(r"quick: Bluetooth (on|off)\r?\n", mark, 10)
            mark = len(guest.seen)
            click(*tile_at(x, y, "bt"))
            said["bt on"] = line(r"quick: Bluetooth (on|off)\r?\n", mark, 10)

            # ---- 4: Escape closes it; opened again, Do Not Disturb is on ----
            mark = len(guest.seen)
            keys(True, "esc")
            keys(False, "esc")
            said["escaped"] = line(r"wm: closed Quick Settings", mark, 10)

            mark = len(guest.seen)
            super_a()
            said["again"] = opened(mark)

            # ---- 5: a press outside closes it ----
            mark = len(guest.seen)
            click(width // 3, height // 2)
            said["outside"] = line(r"wm: closed Quick Settings", mark, 10)

            # ---- Q4: the strip's speaker opens them ----
            bars = re.findall(r"wm: window Deskbar(?: strip)? at (\d+),(\d+) (\d+)x(\d+)", guest.seen)
            speakers = re.findall(r"deskbar: the speaker at (\d+)", guest.seen)

            if bars and speakers:
                bx, by, _, bh = (int(v) for v in bars[-1])
                mark = len(guest.seen)
                click(bx + int(speakers[-1]) + 9, by + bh // 2)
                said["speaker"] = opened(mark)
                keys(True, "esc")
                keys(False, "esc")
                line(r"wm: closed Quick Settings", mark, 10)
            else:
                print("no bar or no speaker said: %r %r" % (bars[-1:], speakers[-1:]))

            # ---- 6: Screenshot's tile ----
            mark = len(guest.seen)
            super_a()
            third = opened(mark)

            if not third:
                print("Super A for Screenshot, and what the machine said:\n"
                      + guest.seen[mark - 1500:][-3000:])

            if third:
                mark = len(guest.seen)
                click(*tile_at(int(third[0]), int(third[1]), "shot"))
                said["shot asked"] = line(r"quick: the capture bar asked for", mark, 10)
                said["shot closed"] = line(r"wm: closed Quick Settings", mark, 10)
                # The bar: Screen, then Capture.
                at = line(r"capture: at Region \d+,\d+, Window \d+,\d+, Screen (\d+),(\d+), "
                          r"Record \d+,\d+, Capture (\d+),(\d+)", mark, 20)
                if at:
                    click(int(at.group(1)), int(at.group(2)))
                    click(int(at.group(3)), int(at.group(4)))
                said["shot"] = line(r"screenshot: (/Home/Captures/\S+), (\d+)x(\d+)", mark, 40)
                said["captures"] = session.run("/Temporary/captures.lua").decode(errors="replace")
                if not said.get("shot asked"):
                    print("Screenshot's tile, and what the machine said:\n" + guest.seen[mark:][-2000:])

            # ---- Q2: Wi-Fi's › opens Network ----
            mark = len(guest.seen)
            super_a()
            more = opened(mark)

            if more:
                mark = len(guest.seen)
                click(*tile_at(int(more[0]), int(more[1]), "wifi", more=True))
                said["network"] = line(r"quick: opened /Kosmos/Apps/network\.lua", mark, 10)
                said["network window"] = line(r"wm: window Network at ", mark, 30)
                time.sleep(1.5)

            # ---- Q3: the VPN's › opens Network on its VPN page ----
            mark = len(guest.seen)
            super_a()
            more = opened(mark)

            if more:
                mark = len(guest.seen)
                click(*tile_at(int(more[0]), int(more[1]), "vpn", more=True))
                said["vpn page"] = line(r"network: open on (\S+),", mark, 30)
                time.sleep(1.5)

            # ---- Q3: Servers' tile opens Servers ----
            mark = len(guest.seen)
            super_a()
            more = opened(mark)

            if more:
                mark = len(guest.seen)
                click(*tile_at(int(more[0]), int(more[1]), "servers"))
                said["servers"] = line(r"wm: window Servers at ", mark, 30)

    finally:
        guest.close()

    first = said.get("first")
    check(first is not None, "Super A did not open quick settings")

    if first:
        x, y, w = int(first[0]), int(first[1]), int(first[2])
        check(w == W and x + w == width - 8,
              "quick settings were not 380 wide with their right edge 8 in from the "
              "screen's: %r" % (first[:3],))
        check(30 <= y <= 80, "quick settings were not just under the strip: y %d" % y)
        before = sound_of(said.get("sound before"))
        check(before is not None and first[4] == str((before[0] * 100 + 128) // 256),
              "the volume did not start at the audio server's master: %r against %r"
              % (first[4], said.get("sound before")))
        check(first[5] == "none", "a brightness row on a machine with no backlight: %r" % first[5])
        check(first[6] == "off", "Do Not Disturb did not start off: %r" % first[6])

    check(said.get("window") is not None, "the window manager did not show the panel")
    tiles = said.get("first tiles")
    check(tiles is not None and tiles[0] == "wifi bt dnd vpn servers shot"
          and tiles[1].startswith("wifi ") and tiles[2] == "on",
          "the tiles were not Wi-Fi, Bluetooth, Do Not Disturb, VPN, Servers and "
          "Screenshot, in that order: %r" % (tiles,))
    check(tiles is not None and tiles[3] == "Test off" and int(tiles[4]) >= 1,
          "the VPN tile did not name the one kept, off, or Servers did not count "
          "Telnet's server running: %r" % (tiles,))
    check(said.get("vpn page") is not None and said["vpn page"].group(1) == "vpn",
          "the VPN's › did not open Network on its VPN page")
    check(said.get("servers") is not None, "Servers' tile did not open Servers")
    check(said.get("bt off") is not None and said["bt off"].group(1) == "off"
          and said.get("bt on") is not None and said["bt on"].group(1) == "on",
          "Bluetooth's tile did not turn the adapter off and on")
    check(said.get("wifi off") is not None and said["wifi off"].group(1) == "off"
          and said.get("radio off") is not None,
          "Wi-Fi's tile did not turn the radio off in wifid")
    check(said.get("wifi on") is not None and said["wifi on"].group(1) == "on"
          and said.get("radio on") is not None,
          "Wi-Fi's tile did not turn the radio on again")
    check(said.get("network") is not None and said.get("network window") is not None,
          "Wi-Fi's › did not open Network")
    check(said.get("dnd") is not None and said["dnd"].group(1) == "on",
          "Do Not Disturb's tile did not turn it on")
    check("RULES dnd=true" in (said.get("rules") or ""),
          "Do Not Disturb was not kept in the notifications' preference: %r" % said.get("rules"))

    quarter = sound_of(said.get("sound quarter"))
    check(quarter is not None and 56 <= quarter[0] <= 72,
          "the slider at a quarter did not set the master to about 64: %r"
          % said.get("sound quarter"))
    muted = sound_of(said.get("sound muted"))
    check(said.get("mute") is not None and muted is not None and muted[1] == "true",
          "the speaker did not mute the master: %r" % said.get("sound muted"))

    check(said.get("escaped") is not None, "Escape did not close quick settings")
    again = said.get("again")
    check(again is not None and again[6] == "on",
          "opened again, quick settings did not say Do Not Disturb was on: %r" % (again,))
    check(said.get("outside") is not None, "a press outside did not close quick settings")
    check(said.get("speaker") is not None,
          "a press on the strip's speaker did not open quick settings")

    check(said.get("shot asked") is not None and said.get("shot closed") is not None,
          "Screenshot's tile did not close the panel and ask for a screenshot")
    shot = said.get("shot")
    check(shot is not None and int(shot.group(2)) == width
          and os.path.basename(shot.group(1)) in (said.get("captures") or ""),
          "the screenshot was not taken into /Home/Captures: %r" % (said.get("captures"),))

    if fails:
        print("FAIL: %d of %d checks on quick settings:" % (len(fails), checks + len(fails)))
        for f in fails:
            print("  " + f)
        return 1

    print("PASS: %d checks on quick settings - Super A opens them under the strip, "
          "Do Not Disturb kept in its one preference, the volume set and muted in the "
          "audio server, Escape and a press outside close them, and Screenshot takes "
          "the screen into /Home/Captures." % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

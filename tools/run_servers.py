#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""The Servers window sees its servers, and what it keeps starts at boot.

`user/bin/apps/servers.lua`, as `docs/servers.html` draws it (Diego, 29
September: "a servers app that hold all servers like web, telnet, vnc, etc
... so we can config and activate/deactivate network servers"; on the
drawing, "The mockup looks great"). Two boots of the M700's own shape - the
desktop by itself, `telnetd` beside it - driven from here by the Mac's own
client, since this is what it is for:

  1. `open servers` over Telnet opens the window, which says the command
     line is running with the one session that opened it, the web server
     stopped and the screen started by the boot line's `opt/kosmos/vnc`, a
     second `vncd` refused; `telnetd`'s name in `/Running` answers
     a Disconnect by ending the session asked about; and the web server
     (port 8080) and the screen are set to start with the machine, as the
     window keeps them, in `/Home/Preferences/servers`.
  2. The same disk booted again: the web server started by itself, and a
     page fetched from it by this Mac; and **the screen by VNC**
     (`vncd`, `roadmap.md` remote 7a), started by itself too and looked at
     by `tools/kosmos_vnc.py`: the size the display has, a whole frame as
     QEMU's own screendump has it, a window opened afterwards arriving as
     an update of what changed, a region in 16-bit 565, a Disconnect from
     the Servers window's side, the window manager letting its copy go when
     nobody has looked for five seconds, and a password - refused wrong,
     admitted right, the right answer computed by OpenSSL's DES rather than
     by the one it checks.

Usage: run_servers.py IMAGE
"""

import http.client
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                              # noqa: E402

PAGE = "<h1>served by itself</h1>\n"

PROBES = {
    # What the window keeps when Start with the machine is switched on for
    # the web server, written as it writes it.
    "keep.lua": ('fs.send("/Home/Preferences", { type = "mkdir" })\n'
                 'fs.write("/Home/Preferences/servers", { web = { port = 8080, '
                 'folder = "/Home/www", at_start = true }, '
                 'vnc = { port = 5900, at_start = true, password = "" }, '
                 # And SSH's row, kept as its page keeps it (`docs/ssh.md` S6).
                 'ssh = { port = 2222, at_start = true } })\n'
                 # And a quiet desktop for the second boot: Processes re-sorts
                 # every second, and two rows that swap and swap back between
                 # two screendumps pass for still while a frame caught them
                 # swapped - which failed a correct frame under a gate's load.
                 'fs.write("/Home/Preferences/startup", { items = { "tracker" } })\n'
                 'print("KEPT " .. tostring(fs.read("/Home/Preferences/servers").web.port))\n'),
    # The window's Disconnect, as it sends it - to the command line, and to
    # the screen.
    "kick.lua": ('local r = fs.send("/Running/telnetd", { type = "disconnect", from = "10.0.2.2" })\n'
                 'print("KICKED " .. tostring(r and r.ended))\n'),
    # Who is lent the desktop: a program launched by the window manager
    # without `needs desktop`, and one on the disk that says it - which is
    # refused as well, since a program's needs are read from the image alone
    # (`binfs`): a header in `/Home` is words anybody could have written, and
    # grants nothing. `vncd`, in the image, is lent it (below). Neither may
    # watch through the public name any more.
    "reach.lua": ('local r = fs.send("/Running/wm/remote", { type = "watch" })\n'
                  'local p = fs.send("/Running/wm", { type = "watch" })\n'
                  'print("REACH plain " .. tostring(type(r) == "table" and r.ok == true) '
                  '.. " public " .. tostring(type(p) == "table" and p.ok == true))\n'),
    "reach2.lua": ('-- kosmos: needs desktop\n'
                   'local r = fs.send("/Running/wm/remote", { type = "watch" })\n'
                   'local p = fs.send("/Running/wm", { type = "watch" })\n'
                   'print("REACH lent " .. tostring(type(r) == "table" and r.ok == true) '
                   '.. " public " .. tostring(type(p) == "table" and p.ok == true))\n'),
    "vnckick.lua": ('local r = fs.send("/Running/vncd", { type = "disconnect", from = "10.0.2.2" })\n'
                    'print("VNCKICKED " .. tostring(r and r.ended))\n'),
    # A password typed on the Screen page, and its switch for a viewer to
    # use the keyboard and the pointer, as the window keeps them.
    "vncpass.lua": ('local all = fs.read("/Home/Preferences/servers")\n'
                    'all.vnc.password = "Kosmos"\n'
                    'all.vnc.control = true\n'
                    'fs.write("/Home/Preferences/servers", all)\n'
                    'print("PASSWORD " .. fs.read("/Home/Preferences/servers").vnc.password)\n'),
}


# A field that says what it holds, and the place and text of each key.
TYPED = """-- kosmos: application
-- kosmos: copies nothing
local ui = use("/Kosmos/Libraries/ui.lua")
local win = ui.window{ title = "Typed", w = 300, h = 90 }
local f = ui.field{ x = 20, y = 40, w = 260 }
win:add(f)
f.on_change = function() print("typed: holds [" .. f.text .. "]") end
function win:on_keydown(ev) print(("typed: key %d [%s] base %d"):format(ev.code, ev.text, ev.base)) end
win:soon(function() print("typed: ready") end)
win:run()
"""

STRIPES = """-- kosmos: application
local ui = use("/Kosmos/Libraries/ui.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local win = ui.window{ title = "Stripes", w = 4000, h = 120, x = 0, y = 60, direct = true }
local s = win:surface()
local w, h = s:size()
for x = 0, w - 1 do s:fill(x, 0, 1, h, 0xff000000 | ((x * 2654435761) & 0xffffff)) end
win:commit{ x = 0, y = 0, w = w, h = h }
print(("STRIPES %dx%d, granted %dx%d"):format(w, h, win.w, win.h))
while win.running do
  if not wmproto.poll(win.handle, 25) then break end
end
"""


def upright(width, px, placed):
    """Whether the probe's columns are on the screen where it drew them: at
    every 37th column of its window, near its top and near its bottom, the
    very colour it gave that column. Answers how many of the places looked
    at are wrong, and how many were looked at. A blank window, a shear and
    a picture stretched from another size all fail it."""
    m = re.match(r"(\d+),(\d+) (\d+)x(\d+)", placed)
    x0, y0, w, h = (int(m.group(i)) for i in range(1, 5))
    wrong = looked = 0

    for x in range(0, min(w, width - x0), 37):     # what is on the screen
        c = (x * 2654435761) & 0xffffff
        want = bytes(((c >> 16) & 255, (c >> 8) & 255, c & 255))

        # Under its header's band, which the window manager's place includes
        # (one window chrome, 7 October), and far enough above the bottom
        # that column 0 is inside the rounded corner rather than outside it.
        for y in (y0 + 46 + 10, y0 + h - 20):
            at = (y * width + x0 + x) * 3
            looked += 1

            wrong += px[at:at + 3] != want

    return wrong, looked


def same_share(frame, width, height, px):
    """How much of a viewer's frame is what QEMU scans out, row by row."""
    same = 0
    row = width * 3

    for y in range(height):
        a, b = frame[y * row:(y + 1) * row], px[y * row:(y + 1) * row]

        if a == b:
            same += width
            continue

        for x in range(0, row, 3):
            if a[x:x + 3] == b[x:x + 3]:
                same += 1

    return same / float(width * height)


def still_share(frame, width, before, after):
    """How much of the screen that held still is in the viewer's frame.

    The desktop is alive - Processes re-sorts every second, Monitor draws a
    column - so a frame and a screendump taken after it may honestly
    differ. What held still in a screendump before the frame and one after
    it is what the frame must have: a region the window manager failed to
    copy is still, and shows. Returns the share, and how much held still.
    """
    still = same = 0
    row = width * 3

    for y in range(len(after) // row):
        a, b, c = before[y * row:(y + 1) * row], after[y * row:(y + 1) * row], frame[y * row:(y + 1) * row]

        if a == b == c:
            still += width
            same += width
            continue

        for x in range(0, row, 3):
            if a[x:x + 3] == b[x:x + 3]:
                still += 1

                if c[x:x + 3] == b[x:x + 3]:
                    same += 1

    return same / float(max(1, still)), still


def where_differs(frame, width, height, px):
    """The rectangle round the pixels that differ, for a failure to name."""
    xs, ys = [], []
    row = width * 3

    for y in range(height):
        a, b = frame[y * row:(y + 1) * row], px[y * row:(y + 1) * row]

        if a != b:
            ys.append(y)

            for x in range(0, row, 3):
                if a[x:x + 3] != b[x:x + 3]:
                    xs.append(x // 3)

    if not ys:
        return "nowhere"

    return "%d,%d to %d,%d" % (min(xs), min(ys), max(xs), max(ys))


def boot(image, telnet, web, vnc=None, extra=(), more=None):
    import run_screenshot as R

    board = "X86_ARGS" if R.machine(image) == "x86_64" else "QEMU_ARGS"
    saved = getattr(R, board)
    forward = "hostfwd=tcp::%d-:23,hostfwd=tcp::%d-:8080" % (telnet, web)

    if vnc:
        forward += ",hostfwd=tcp::%d-:5900" % vnc

    if more:
        forward += "," + more

    setattr(R, board, saved + [
        "-netdev", "user,id=net0," + forward,
        "-device", R.device(image, "net") + ",netdev=net0",
        "-fw_cfg", "name=opt/kosmos/telnetd,string=23",
        "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop",
    ] + list(extra))

    try:
        return R.Guest(image, 120)
    finally:
        setattr(R, board, saved)


def password_sheet(guest, port):
    """The first-password sheet, opened as Preferences' Set Password...
    opens it (`lock_sheet`), once the desktop is up: no password is the
    default (Diego, 4 December 2026), so a boot never shows it. `telnetd`,
    started by the boot word on a machine with no password, serves without
    one. Returns the session, which stays signed in after a password is
    set."""
    guest.wait_for("wm: window Deskbar at ", "the bar")
    guest.wait_for("telnetd: on port ", "telnetd listening")
    session = connect(port)
    session.put(b'fs.send("/Running/wm", { type = "lock_sheet", what = "set" })\n',
                "/Temporary/password-sheet.lua")
    mark = len(guest.seen)
    session.run("/Temporary/password-sheet.lua")
    guest.wait_for_line("wm: the first-password sheet (preferences)", "the first-password sheet", mark)
    return session


def connect(port, seconds=40):
    import kosmos_telnet as K

    deadline = time.monotonic() + seconds

    while True:
        try:
            return K.Session("127.0.0.1:%d" % port, timeout=60)
        except (ConnectionError, OSError):
            if time.monotonic() > deadline:
                raise

            time.sleep(0.5)


def look(guest, telnet, vnc, seen, fails):
    """The screen by VNC, on the boot that started it by itself."""
    import kosmos_vnc as V
    import run_screenshot as R

    address = "127.0.0.1:%d" % vnc
    guest.wait_for("wm: window", "the desktop")
    time.sleep(2)

    # No password kept: security type 1, and the display's own size.
    viewer = V.Viewer(address)
    width, height, px = R.parse_ppm(guest.screendump())

    if viewer.security != 1:
        fails.append("with no password the security type was %d, not none" % viewer.security)

    # And the person at the machine is told someone is looking.
    told = r'notify: \d+ "Screen shared with [\d.]+" from /Kosmos/Programs/vncd\.lua'
    deadline = time.monotonic() + 15

    while time.monotonic() < deadline and not re.search(told, guest.seen):
        guest._read_available()
        time.sleep(0.3)

    if not re.search(told, guest.seen):
        fails.append("a viewer connecting was not said as a notification")


    if (viewer.width, viewer.height) != (width, height):
        fails.append("the viewer was told %dx%d and the display is %dx%d"
                     % (viewer.width, viewer.height, width, height))

    # Lent to a program that says it needs the desktop, and to no other.
    guest.wait_for("telnetd: on port ", "telnetd listening")
    session = connect(telnet)
    session.run("open /Home/reach.lua")
    session.run("open /Home/reach2.lua")

    for want, what in (("REACH plain false public false",
                        "a program that does not say it needs the desktop reached it"),
                       ("REACH lent false public false",
                        "a program on the disk was lent the desktop for saying "
                        "it needs it")):
        try:
            guest.wait_for(want, "the probe's answer")
        except Exception:                   # noqa: BLE001 - said as a failure
            fails.append(what + ": " + " | ".join(l for l in guest.seen.splitlines()
                                                  if "REACH" in l)[:200])

    # A whole frame, against what QEMU scans out and held still around it.
    _, _, before = R.parse_ppm(guest.screendump())
    viewer.request(False)
    viewer.update()
    width, height, px = R.parse_ppm(guest.screendump())
    whole, still = still_share(viewer.frame, width, before, px)
    seen["whole"] = "%.2f%% of the %.0f%% that held still" % (
        100 * whole, 100.0 * still / (width * height))

    if whole < 0.999 or still < 0.5 * width * height:
        # Both pictures kept, since the difference is the evidence - in
        # `build/`, which outlives the run as a scratch folder does not.
        os.makedirs(os.path.join(ROOT, "build", "servers"), exist_ok=True)
        kept = os.path.join(ROOT, "build", "servers", "whole-")
        V.png(kept + "viewer.png", width, height, viewer.frame)
        V.png(kept + "screen.png", width, height, px)
        fails.append("a whole frame was %s of the screen QEMU scans out, the "
                     "difference within %s (both in %s*.png)"
                     % (seen["whole"], where_differs(viewer.frame, width, height, px), kept))

    # **The send window** (10 October 2026): a whole frame is megabytes, and
    # the stack says, once a connection has sent four of them, the most it
    # had in flight - which was one segment, 1460 bytes, while it waited for
    # each to be acknowledged. QEMU's network acknowledges at once, so the
    # speed cannot show here; that more than a segment went out can.
    flight = re.search(r"net: 4 MB to [\d.]+, at most (\d+) in flight", guest.seen)
    deadline = time.monotonic() + 10

    while not flight and time.monotonic() < deadline:
        guest._read_available()
        time.sleep(0.3)
        flight = re.search(r"net: 4 MB to [\d.]+, at most (\d+) in flight", guest.seen)

    if not flight or int(flight.group(1)) <= 1460:
        fails.append("the frame went out a segment at a time: %r"
                     % (flight.group(0) if flight else "the stack never said what it sent"))
    else:
        seen["flight"] = flight.group(1)

    # A window opened after: it arrives as an update of what changed.
    mark = len(guest.seen)
    session.run("open calc")
    guest.wait_for("wm: window Calculator at", "the Calculator's window")
    deadline, best, partial = time.monotonic() + 40, 0.0, False

    while time.monotonic() < deadline:
        viewer.request(True)

        try:
            rects = viewer.update()
        except OSError:
            fails.append("no update came after the Calculator opened")
            break

        partial = partial or any(w * h < width * height for _, _, w, h in rects)
        width, height, px = R.parse_ppm(guest.screendump())
        best = same_share(viewer.frame, width, height, px)

        if best >= 0.995 and "Calculator" in guest.seen[mark:]:
            break

    seen["update"] = "%.2f%%" % (100 * best)

    if (best < 0.995 or not partial) and "no update came" not in " ".join(fails):
        fails.append("after the Calculator opened, the viewer's frame was %.2f%% "
                     "the screen, %s" % (100 * best, "by rectangles of what changed"
                                          if partial else "and no update was of "
                                          "less than the whole screen"))

    # A region in 565, each channel rounded as the viewer will widen it.
    viewer.set_format(16, False, 31, 63, 31, 11, 5, 0)
    viewer.request(False, 0, 0, 320, 200)
    viewer.update()
    width, height, px = R.parse_ppm(guest.screendump())
    good = 0

    for y in range(200):
        for x in range(320):
            at = (y * width + x) * 3
            want = bytes(((c * m + 127) // 255) * 255 // m
                         for c, m in zip(px[at:at + 3], (31, 63, 31)))

            if viewer.frame[at:at + 3] == want:
                good += 1

    seen["565"] = "%.2f%%" % (100 * good / 64000.0)

    if good < 0.99 * 64000:
        fails.append("a region in 565 was %.2f%% the screen" % (100 * good / 64000.0))

    # **ZRLE** (remote 7c): a second viewer that offers it, its whole frame
    # against the screen as the raw one's was, and what it cost; then a
    # region in 565 on the same zlib stream, which is the stream going on.
    zv = V.Viewer(address, zrle=True)
    _, _, before = R.parse_ppm(guest.screendump())
    began = zv.received
    zv.request(False)
    zv.update()
    width, height, px = R.parse_ppm(guest.screendump())
    whole, still = still_share(zv.frame, width, before, px)
    cost = zv.received - began
    seen["zrle"] = "%.2f%% of what held still, in %d KB - %.1f%% of raw" % (
        100 * whole, cost // 1024, 100.0 * cost / (width * height * 4))

    if whole < 0.999 or still < 0.5 * width * height:
        fails.append("a whole frame by ZRLE was %.2f%% of the screen, the difference "
                     "within %s" % (100 * whole, where_differs(zv.frame, width, height, px)))

    if cost > width * height * 4 // 10:
        fails.append("a whole frame by ZRLE took %d bytes, more than a tenth of raw's %d"
                     % (cost, width * height * 4))

    zv.set_format(16, False, 31, 63, 31, 11, 5, 0)
    zv.request(False, 0, 0, 320, 200)
    zv.update()
    width, height, px = R.parse_ppm(guest.screendump())
    good = 0

    for y in range(200):
        for x in range(320):
            at = (y * width + x) * 3
            want = bytes(((c * m + 127) // 255) * 255 // m
                         for c, m in zip(px[at:at + 3], (31, 63, 31)))

            if zv.frame[at:at + 3] == want:
                good += 1

    seen["zrle565"] = "%.2f%%" % (100 * good / 64000.0)

    if good < 0.99 * 64000:
        fails.append("a region in 565 by ZRLE, the stream's second update, was %.2f%% "
                     "the screen" % (100 * good / 64000.0))

    zv.close()

    # A command line from elsewhere, said once a session: this suite has
    # opened several from the same address by now, and only the first is a
    # banner (`netprogram`'s `tell_connected`).
    lines = re.findall(r'notify: \d+ "Command line opened from [\d.]+" '
                       r'from /Kosmos/Programs/telnetd\.lua', guest.seen)

    if len(lines) != 1:
        fails.append("Telnet connections from one address were said %d times, "
                     "not once: %r" % (len(lines), [l for l in guest.seen.splitlines()
                                                    if "notify" in l or "telnetd:" in l][-12:]))

    # With no control kept, a viewer only looks: its click goes nowhere.
    viewer.pointer(211, 311, 1)
    viewer.pointer(211, 311, 0)
    viewer.cut("not taken")
    time.sleep(1)
    guest._read_available()

    if "wm: the clipboard holds" in guest.seen:
        fails.append("a viewer with no control kept put its text on the clipboard")

    if "wm: button down at 211,311" in guest.seen:
        fails.append("a viewer with no control kept clicked the desktop")

    # The Servers window's Disconnect, to the screen.
    said = session.run("/Home/vnckick.lua").decode(errors="replace")
    viewer.sock.settimeout(10)

    try:
        closed = viewer.sock.recv(65536) == b""

        while not closed:
            closed = viewer.sock.recv(65536) == b""
    except OSError:
        closed = False

    if "VNCKICKED 1" not in said or not closed:
        fails.append("a Disconnect did not end the viewer: %r, closed %s" % (said, closed))

    # Nobody looking: the window manager lets its copy go.
    try:
        guest.wait_for("wm: stopped sharing the screen (not asked for five seconds)",
                       "let the screen's copy go")
    except Exception as e:                  # noqa: BLE001 - said as a failure
        fails.append("the window manager kept copying the screen with nobody "
                     "looking: " + str(e).splitlines()[0])

    # **Something new while nobody looks**, which then holds still: the next
    # viewer's first frame has to have it. Without this a copy the window
    # manager had let go would pass for the screen, since everything that
    # moved is left out of the comparison and nothing else had changed.
    mark = len(guest.seen)
    session.run("open about")
    guest.wait_for("wm: window About Kosmos at", "About's window")
    time.sleep(1.5)

    # A password: refused wrong, admitted right.
    said = session.run("/Home/vncpass.lua").decode(errors="replace")

    if "PASSWORD Kosmos" not in said:
        fails.append("the password was not kept: %r" % said)

    try:
        V.Viewer(address, password="wrong")
        fails.append("a wrong password was admitted")
    except V.RFBError as e:
        if "refused" not in str(e):
            fails.append("a wrong password failed oddly: %s" % e)

    try:
        viewer = V.Viewer(address, password="Kosmos")

        if viewer.security != 2:
            fails.append("with a password kept the security type was %d" % viewer.security)

        _, _, before = R.parse_ppm(guest.screendump())
        viewer.request(False)
        viewer.update()
        width, height, px = R.parse_ppm(guest.screendump())
        share, _ = still_share(viewer.frame, width, before, px)

        # Control kept: the viewer's keys, as a keyboard's, into a Terminal -
        # a command that makes a file - and its click, at its own place.
        session.run("open terminal")
        guest.wait_for("wm: window Terminal at", "the Terminal's window")
        time.sleep(2)
        viewer.type_text("touch /Home/typed-by-a-viewer\n")
        deadline = time.monotonic() + 30
        listing = ""

        while time.monotonic() < deadline and "typed-by-a-viewer" not in listing:
            time.sleep(1)
            listing = session.run("ls /Home").decode(errors="replace")

        if "typed-by-a-viewer" not in listing:
            fails.append("keys typed by a viewer did not run a command in the "
                         "Terminal: %r" % listing[-300:])

        viewer.pointer(200, 300, 0)
        viewer.pointer(200, 300, 1)
        viewer.pointer(200, 300, 0)

        try:
            guest.wait_for("wm: button down at 200,300", "a viewer's click")
        except Exception:                   # noqa: BLE001 - said as a failure
            fails.append("a viewer's click did not reach the desktop at 200,300")

        # **And the pointer stays where the viewer left it**, with the mouse
        # lying still: the cursor drawn at a place, then gone from there when
        # moved away, then back. A mouse at rest that took the pointer back
        # each pass would leave that corner the same all three times. The
        # place is the bare desk near the bottom right, above the version
        # line and below where any window here opens - a corner a Terminal
        # covers blinks by itself, which on x86 it did.
        cx, cy = viewer.width - 80, viewer.height - 120

        def corner():
            viewer.request(False, cx - 10, cy - 10, 40, 40)
            viewer.update()
            return b"".join(bytes(viewer.frame[((y * viewer.width) + cx - 10) * 3:
                                              ((y * viewer.width) + cx + 30) * 3])
                            for y in range(cy - 10, cy + 30))

        # Each look repeated until the corner is what it should become, for
        # at most three seconds - so a step costs what the cursor takes to
        # move, and only a pointer that never arrives waits the whole time.
        # The corner bare, then with the cursor, bare again when it has gone,
        # and with it again when it is back.
        def until(settled):
            deadline = time.monotonic() + 3
            crop = corner()

            while not settled(crop) and time.monotonic() < deadline:
                time.sleep(0.1)
                crop = corner()

            return crop, settled(crop)

        bare = corner()
        steps = []
        viewer.pointer(cx, cy, 0)
        cursor, ok = until(lambda c: c != bare)
        steps.append(("the cursor arrived", ok))
        viewer.pointer(cx - 300, cy, 0)
        steps.append(("the cursor left", until(lambda c: c == bare)[1]))
        viewer.pointer(cx, cy, 0)
        steps.append(("the cursor came back", until(lambda c: c == cursor)[1]))
        missed = [what for what, ok in steps if not ok]

        if missed:
            fails.append("the pointer did not stay where the viewer put it - "
                         "at %d,%d the corner never showed that " % (cx, cy)
                         + ", ".join(missed))

        if share < 0.999:
            os.makedirs(os.path.join(ROOT, "build", "servers"), exist_ok=True)
            kept = os.path.join(ROOT, "build", "servers", "password-")
            V.png(kept + "viewer.png", width, height, viewer.frame)
            V.png(kept + "screen.png", width, height, px)
            fails.append("the frame after the password was %.2f%% the screen "
                         "that held still, the difference within %s (both in %s*.png)"
                         % (100 * share, where_differs(viewer.frame, width, height, px), kept))

        viewer.close()
    except V.RFBError as e:
        fails.append("the right password was not admitted: %s" % e)

    session.close()


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/kosmos.elf"
    work = scratch.directory("servers")
    disk = os.path.join(work, "disk.img")
    pairs = []

    with open(os.path.join(work, "index.html"), "w") as f:
        f.write(PAGE)

    pairs.append(os.path.join(work, "index.html") + ":/Home/www/index.html")

    for name, source in PROBES.items():
        with open(os.path.join(work, name), "w") as f:
            f.write(source)

        pairs.append(os.path.join(work, name) + ":/Home/" + name)

    subprocess.run([os.path.join(ROOT, "build", "host", "lua"),
                    os.path.join(HERE, "kfs.lua"), "create", disk, "32", *pairs],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk

    fails = []
    said = {}

    # ---- 1: the window, the Disconnect, and what is kept ----
    # With the screen's keys and pointer lent by the command line, as the
    # M700's network boot lends them (`opt/kosmos/vnc=control`): nothing kept
    # says so on this disk, so a click that arrives is the word's alone.
    telnet, web = scratch.port(), scratch.port()
    lent = scratch.port()
    guest = boot(image, telnet, web, lent,
                 extra=("-fw_cfg", "name=opt/kosmos/vnc,string=control",
                        "-fw_cfg", "name=opt/kosmos/cliptest,string=1"))

    try:
        guest.wait_for("net: an address from DHCP", "a lease")
        guest.wait_for("wm: window", "the desktop")
        guest.wait_for("telnetd: on port ", "telnetd listening")

        session = connect(telnet)
        said["help"] = session.run("help").decode(errors="replace")

        # **A large file by `put`, and the door still open after it**
        # (`testing.md` 18.933): 4 MB - some seventy thousand lines of base64
        # sent in one go - written whole, and a second session answered
        # straight after. Taken a line at a time from the front of a list, a
        # put's lines piled up faster than they were taken, and on the M700 a
        # 58 MB one stopped telnetd answering anyone.
        #
        # Sent while the session is still running a program (`jitter 5`),
        # so every line of it is waiting at once when the put begins - which
        # is what the M700's network does to a put and QEMU's does not: sent
        # after the prompt, the lines came a window at a time and the old
        # code passed this (the control).
        import base64

        big = os.urandom(4 << 20)
        text = base64.b64encode(big)
        started = time.monotonic()

        try:
            session.sock.sendall(b"jitter 5\r\n" + ("put /Temporary/big.bin %d\r\n" % len(big)).encode()
                                 + b"".join(text[at:at + 76] + b"\r\n"
                                            for at in range(0, len(text), 76))
                                 + b"END\r\n")
            answer = session.until_prompt() + session.until_prompt()
            took = time.monotonic() - started

            if ("put: /Temporary/big.bin, %d bytes" % len(big)).encode() not in answer:
                fails.append("a 4 MB put did not arrive whole: %r" % answer[-200:])
            elif took > 60:
                fails.append("a 4 MB put took %.0f s" % took)
        except (IOError, OSError) as e:
            fails.append("a 4 MB put sent behind a program did not finish: %s" % e)

        try:
            other = connect(telnet, 20)
            answered = other.run("pwd").decode(errors="replace")
            other.close()

            if "/Home" not in answered:
                fails.append("a session after the put said %r to pwd" % answered.strip())
        except (IOError, OSError) as e:
            fails.append("no session was answered after a 4 MB put: %s" % e)

        # The same file fetched: whole, with another session answered while it
        # comes, and the server still there after a fetch cut off half way.
        try:
            started = time.monotonic()
            session.sock.sendall(b"get /Temporary/big.bin\r\n")
            other = connect(telnet, 20)
            answered = other.run("pwd").decode(errors="replace")
            back = session.until_prompt()
            took = time.monotonic() - started
            found = re.search(rb"BEGIN \d+ [^\n]*\n(.*?)^END$", back, re.M | re.S)

            if "/Home" not in answered:
                fails.append("a session beside a get said %r to pwd" % answered.strip())
            if not found or base64.b64decode(b"".join(found.group(1).split())) != big:
                fails.append("a 4 MB get did not come back as it was sent")
            if took > 60:
                fails.append("a 4 MB get took %.0f s" % took)

            other.sock.sendall(b"get /Temporary/big.bin\r\n")
            other.sock.recv(65536)
            other.sock.close()

            if "/Home" not in connect(telnet, 20).run("pwd").decode(errors="replace"):
                fails.append("no session was answered after a get cut off")
        except (IOError, OSError) as e:
            fails.append("a 4 MB get did not finish: %s" % e)

        # **The screen is the desktop's** (`testing.md` 18.648): `monitor`,
        # which draws a bar into the screen's last rows, run at this prompt
        # while the desktop composes - refused, and saying why, where on the
        # M700 it drew under the Deskbar and stayed there.
        said["monitor"] = session.run("monitor 1").decode(errors="replace")

        # **A command line longer than a message is refused, and the
        # session lives** (`testing.md` 18.734): a question of 1593 bytes
        # to `xavier` raised "value does not fit in a message" inside
        # telnetd on the M700, and telnetd ended.
        said["long"] = session.run("hello " + "x" * 1800).decode(errors="replace")
        said["after_long"] = session.run("help").decode(errors="replace")

        # An application written here, pushed and opened on this desktop -
        # `open` asking the window manager, as the Deskbar does. Moved here
        # from `run_telnetd.py`'s boot of its own, which was this boot.
        import contextlib
        import io
        import kosmos_telnet as K

        app = os.path.join(work, "hellowin.lua")

        with open(os.path.join(ROOT, "user", "bin", "apps", "hello-win.lua")) as f:
            source = f.read()

        with open(app, "w") as f:
            f.write(source)

        heard = io.StringIO()

        with contextlib.redirect_stdout(heard):
            K.push(session, app)

        said["push"] = heard.getvalue()
        guest.wait_for("wm: launched /Home/Apps/hellowin/hellowin.lua -> true",
                       "the pushed application launched")

        said["open"] = session.run("open servers").decode(errors="replace")
        guest.wait_for("servers: web=", "the Servers window's first look")
        guest.wait_for("telnet=running · 1 session", "the window seeing this session")
        guest.wait_for("ssh=stopped|telnet=", "the window's SSH row, sshd not running")
        said["keep"] = session.run("/Home/keep.lua").decode(errors="replace")

        guest.wait_for("vncd: keys and the pointer lent to every viewer, as "
                       "opt/kosmos/vnc asks", "the boot's word taken")
        # A second copy is refused while the boot's runs, not left to fight it
        # for the port.
        said["vncd"] = session.run("open vncd").decode(errors="replace")
        guest.wait_for("vncd: running already", "a second vncd refused")
        import kosmos_vnc as V
        import run_screenshot as R

        viewer = V.Viewer("127.0.0.1:%d" % lent)
        viewer.pointer(233, 333)
        viewer.pointer(233, 333, 1)
        viewer.pointer(233, 333, 0)
        guest.wait_for("wm: button down at 233,333", "a click lent by the boot")

        # **The clipboard both ways**: a sum the viewer copied, pasted into
        # the Calculator by the viewer's keys, and its answer copied back. A
        # letter Latin-1 has crosses as itself; a copied password does not.
        def pressed(letter):
            for keysym, down in ((0xffe3, True), (ord(letter), True), (ord(letter), False), (0xffe3, False)):
                viewer.key(keysym, down)

        mark = len(guest.seen)
        viewer.cut("caf\u00e9")
        guest.wait_for("wm: the clipboard holds text, 5 bytes", "the viewer's text on the clipboard", mark)
        viewer.cut("12 + 30 =")
        session.run("open calc")
        guest.wait_for("wm: window Calculator at ", "the Calculator", mark)
        time.sleep(2)
        pressed("v")
        guest.wait_for("calc: pasted, showing 42", "the viewer's sum pasted", mark)
        pressed("c")
        session.put(b'local w = use("/Kosmos/Libraries/wmproto.lua")\n'
                    b'w.copy_kinds{ text = "a made-up password", secret = true }\n'
                    b'sys.sleep(100)\n'
                    b'w.copy("caf\xc3\xa9 \xe2\x82\xac")\n', "/Temporary/copies.lua")
        viewer.sock.settimeout(20)
        said["cut"] = [viewer.cut_text()]
        session.run("/Temporary/copies.lua")
        said["cut"].append(viewer.cut_text())

        # **A window that draws its own pixels, granted less than it asked**
        # (`testing.md` 18.355): 4000 wide on any screen, so the window
        # manager gives it the screen less a border. Its buffers must be
        # made again at that size and read at it - the stripes it draws stay
        # upright - where Groove came out in diagonal bands on the M700. Each
        # column its own colour: stripes that repeat let a shear of a whole
        # number of them pass, which the first version's did.
        session.put(STRIPES.encode(), "/Temporary/stripes.lua")
        session.run("open /Temporary/stripes.lua")
        said["stripes"] = guest.wait_for_line("STRIPES ", "the probe's size")
        placed = guest.wait_for_line("wm: window Stripes at ", "the probe's window")
        # The viewer's banner, "Screen shared with ...", lies over the
        # probe's right end for its five seconds; looked at after it.
        time.sleep(6)
        width, height, px = R.parse_ppm(guest.screendump())
        said["upright"] = upright(width, px, placed)

        if said["upright"][0]:
            # The picture kept, since it is the evidence.
            os.makedirs(os.path.join(ROOT, "build", "servers"), exist_ok=True)
            V.png(os.path.join(ROOT, "build", "servers", "stripes.png"), width, height,
                  bytes(px))

        # **Groove resized by its grip** (Diego, 3 October: "groove needs to
        # be resizable", "like we did with the browser"): opened at 700 by
        # 500, the bottom right corner dragged 120 right and 80 down, and
        # Groove lays itself out at the size the kit's new buffers are.
        session.run("open groove --size 700x500")
        line = guest.wait_for_line("wm: window Groove at ", "Groove's window")
        m = re.match(r"(\d+),(\d+) (\d+)x(\d+)", line)
        gx, gy = int(m.group(1)) + int(m.group(3)) - 6, int(m.group(2)) + int(m.group(4)) - 6
        time.sleep(3)
        V.step(viewer, "drag %d %d %d %d" % (gx, gy, gx + 120, gy + 80))
        said["groove"] = guest.wait_for_line("groove: resized to ", "Groove laid out again")
        viewer.close()

        # **Letters no US keyboard has** (`docs/keys.md` K7): the layout
        # changed to Latin American, and a viewer that connects after it
        # types "ñandú €" into a field by keysym - ú, which no key types
        # alone, and the euro by X's Unicode number. A key's event carries
        # its place on this layout, what it typed and what it types alone.
        session.put(TYPED.encode(), "/Temporary/typed.lua")
        session.run("keyboard latam")
        session.run("open /Temporary/typed.lua")
        guest.wait_for("typed: ready", "a window with a field")
        viewer = V.Viewer("127.0.0.1:%d" % lent)
        time.sleep(1)

        for k in [ord(c) for c in "\u00f1and\u00fa "] + [0x010020ac]:
            viewer.key(k, True)
            viewer.key(k, False)

        guest.wait_for("typed: holds [\u00f1and\u00fa \u20ac]", "the viewer's letters in the field")
        guest.wait_for("typed: key 39 [\u00f1] base 241", "the key ñ is on")

        # The euro is AltGr and E here, which the viewer did not hold: a
        # window that reads keys has AltGr around it. An arrow types nothing.
        guest.wait_for("typed: key 100 [] base 0", "AltGr sent for the euro")
        viewer.key(0xff51, True)
        viewer.key(0xff51, False)
        guest.wait_for("typed: key 105 [] base 0", "an arrow's event whole")
        viewer.close()
        session.run("keyboard us")

        # The Disconnect ends this very session, so it is read to its close.
        session.sock.sendall(b"/Home/kick.lua\r\n")
        closed = b""
        session.sock.settimeout(20)

        try:
            while True:
                piece = session.sock.recv(4096)

                if not piece:
                    break

                closed += piece
        except OSError:
            pass

        said["kick"] = (session.buffer + closed).decode(errors="replace")
        time.sleep(1)
        guest._read_available()
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the first boot stopped: %s: %s" % (type(e).__name__, e))
    finally:
        guest.close()

    first = guest.seen

    if "open: started" not in said.get("push", ""):
        fails.append("an application pushed to a machine running its desktop "
                     "did not open there: %r" % said.get("push"))

    if "this session's own:" not in said.get("help", ""):
        fails.append("help did not list the session's own words: %r" % said.get("help"))

    if "is too long to hand to it" not in said.get("long", "") \
            or "this session's own:" not in said.get("after_long", ""):
        fails.append("a command line of 1806 bytes was not refused with the session "
                     "answering after: %r, then %r" % (said.get("long", "")[-200:],
                                                      said.get("after_long", "")[-120:]))

    if "monitor: the desktop is using the screen" not in said.get("monitor", ""):
        fails.append("a program at a prompt was handed the screen while the desktop "
                     "ran: %r" % said.get("monitor"))

    if "open: started servers" not in said.get("open", ""):
        fails.append("open servers did not start the window: %r" % said.get("open"))

    # This boot's line says `opt/kosmos/vnc`, which starts the screen; the web
    # server, which nothing asked for, stays stopped (`decisions.md`, 13 Dec).
    if "vnc=running" not in first or "web=stopped" not in first:
        fails.append("the window did not say the web server stopped and the "
                     "screen started by the boot line:\n"
                     + "\n".join(l for l in first.splitlines()
                                  if "servers:" in l)[:600])


    stripes = re.match(r"(\d+)x(\d+), granted (\d+)x(\d+)", said.get("stripes", ""))

    if not stripes or stripes.group(1, 2) != stripes.group(3, 4):
        fails.append("a direct window granted less than it asked drew into "
                     "buffers of another size: %r" % said.get("stripes"))

    wrong, looked = said.get("upright", (None, 0))

    if wrong is None or wrong > 0:
        fails.append("a direct window granted less than it asked was not on "
                     "the screen as it drew it: %s of %d places the wrong "
                     "colour" % (wrong, looked))

    resized = re.match(r"(\d+)x(\d+)", said.get("groove", ""))

    if not resized or int(resized.group(1)) <= 700 or int(resized.group(2)) <= 500:
        fails.append("Groove dragged larger by its grip did not lay itself out "
                     "larger: %r" % said.get("groove"))

    if said.get("cut") != ["42", "café ?"]:
        fails.append("the viewer was sent %r of what was copied, for 42 and café ?" % said.get("cut"))

    if "wm: button down at 233,333" not in first:
        fails.append("with opt/kosmos/vnc=control and no control kept, a "
                     "viewer's click did not reach the desktop:\n"
                     + "\n".join(l for l in first.splitlines() if "vncd" in l)[:600])

    if "KEPT 8080" not in said.get("keep", ""):
        fails.append("the settings were not kept: %r" % said.get("keep"))

    if "disconnected from this machine" not in said.get("kick", ""):
        fails.append("a Disconnect did not end the session: %r" % said.get("kick", "")[-300:])

    # ---- 2: the same disk again, the web server and the screen by themselves ----
    telnet, vnc = scratch.port(), scratch.port()
    guest = boot(image, telnet, web, vnc)
    fetched = {}
    seen = {}

    try:
        guest.wait_for("net: an address from DHCP", "a lease")
        guest.wait_for("starting httpd 8080 /Home/www", "the web server started at boot")
        guest.wait_for("vncd: on port 5900", "the screen's server started at boot")
        guest.wait_for("starting sshd 2222", "SSH kept to start with the machine")
        guest.wait_for("sshd: on port 2222", "sshd listening on the port kept")

        for _ in range(20):
            try:
                c = http.client.HTTPConnection("127.0.0.1", web, timeout=10)
                c.request("GET", "/")
                r = c.getresponse()
                fetched = {"code": r.status, "body": r.read().decode(errors="replace")}
                c.close()
                break
            except Exception as e:          # noqa: BLE001 - any means retry
                fetched = {"error": repr(e)}
                time.sleep(1)

        look(guest, telnet, vnc, seen, fails)

        # `look`'s viewers have gone, and their copy goes five seconds later:
        # waited for, so that the next viewer's is a new one.
        end = time.monotonic() + 15

        while (time.monotonic() < end
               and guest.seen.count("wm: sharing the screen with")
               > guest.seen.count("wm: stopped sharing the screen")):
            time.sleep(0.2)
            guest._read_available()

        # **A window past the screen's edge while a viewer watches.** Its
        # rectangle reached `watched` with a negative corner, the reply
        # failed, and `vncd` watched again - the whole screen copied each
        # pass (the M700, 8 October). The copy is to be watched once.
        import kosmos_vnc as V
        edge_session = connect(telnet)
        # The Calculator, since Process Viewer went (`docs/sysmonitor.md` S9):
        # any window does, and its name in /Running has no space.
        edge_session.run("open calc")
        guest.wait_for("wm: window Calculator", "the Calculator's window")
        time.sleep(1)
        moved = edge_session.run("setprop /Running/Calculator/x -60").decode(errors="replace")
        mark = len(guest.seen)
        # The password `look` kept, the suite's own.
        viewer = V.Viewer("127.0.0.1:%d" % vnc, password="Kosmos")
        # Connected for a few seconds, which is what has `vncd` ask what
        # changed on every pass; a still screen sends no frame to wait for.
        time.sleep(4)
        # **A screenshot while the viewer watches** (`docs/screenrecord.md`,
        # R2): the screen is lent to both, the screenshot's copy is let go
        # when it has its picture, and the viewer's is kept - it used to be
        # taken from the viewer ("another asked").
        # By Print Screen, as a person takes one: the window manager lends
        # the screen only to what it starts.
        guest.sendkey("print")
        shot = guest.wait_for_line("screenshot: ", "a screenshot while a viewer watched", mark)
        time.sleep(2)
        guest._read_available()
        during = guest.seen[mark:]
        viewer.close()
        time.sleep(1)
        guest._read_available()
        seen["edge"] = (moved, during.count("wm: sharing the screen with"))
        seen["shot"] = (shot, during.count("stopped sharing the screen (let go)"),
                        during.count("stopped sharing the screen ("))
    except Exception as e:                  # noqa: BLE001 - said below
        fails.append("the second boot stopped: %s: %s" % (type(e).__name__, e))
    finally:
        guest.close()

    if fetched.get("code") != 200 or PAGE.strip() not in fetched.get("body", ""):
        fails.append("the web server kept to start with the machine did not "
                     "serve its page: %r" % fetched)

    for out in (first, guest.seen):
        if " died: " in out:
            fails.append("something died: " + out[out.find(" died: ") - 80:][:400])

    for line in ("wm: lending the desktop to vncd", "wm: sharing the screen with",
                 "vncd: 10.0.2.2  connected"):
        if line not in guest.seen:
            fails.append("the log never said %r" % line)

    # Beside the bell (Diego, 8 October: "a screen sharing status symbol
    # near the notifications bell"): the screen shared while a viewer
    # watched, and the command line while a session was open.
    reach = re.findall(r"deskbar: the screen ([^\r\n]*)", guest.seen)

    if not any(r.startswith("shared with 1 viewer") for r in reach) \
            or not any("with 1 session" in r for r in reach):
        fails.append("the Deskbar's icons beside the bell never said a viewer watching and a "
                     "session open: %r" % reach[-6:])

    edge = seen.get("edge", ("", -1))

    # Watched twice: the viewer, once, and the screenshot.
    if "is now -60" not in edge[0] or edge[1] != 2:
        fails.append("a window past the screen's left edge, watched by a viewer, made the screen "
                     "be watched %d times, not the viewer's and the screenshot's: %r"
                     % (edge[1], edge[0][:80]))

    shot = seen.get("shot", ("", -1, -1))

    # `wait_for_line` gives the rest of the line, after "screenshot: ".
    if not shot[0].startswith("/Home/Captures/") or shot[1] != 1 or shot[2] != 1:
        fails.append("a screenshot taken while a viewer watched did not leave the viewer "
                     "watching: let go %d, copies ended %d: %r" % (shot[1], shot[2], shot[0][:160]))

    # ---- 3: the same disk on a network that gives no address ----
    #
    # **Every server starts with the machine by default** (8 November 2026),
    # and on the M700 the web server began before DHCP had answered: the
    # stack refuses to listen with no address, and it said "could not listen
    # on port 80: 3" and left. `telnetd` learned to wait in 18.352; the web
    # server and the screen's had never started that early. A card on a hub
    # with nothing else on it is a network whose DHCP never answers: both
    # must say they are waiting, and still be running seconds later.
    import run_network
    import run_screenshot as R
    waiting = ("httpd: waiting for an address to listen on port 8080",
               "vncd: waiting for an address to listen on port 5900")

    try:
        # The desktop holds the prompt, so the log is the witness: both
        # say they wait, and in the seconds after neither has ended.
        lonely = run_network.boot(image, [
            "-netdev", "hubport,id=net0,hubid=0",
            "-device", R.device(image, "net") + ",netdev=net0",
            # The screen's server shares a desktop, and starts with one.
            "-fw_cfg", "name=opt/kosmos/boot,string=wm Astra.desktop",
        ], [], seconds=120, after=waiting[0], then=lambda: time.sleep(8))
        lonely = waiting[0] + "\n" + lonely
    except Exception as e:              # noqa: BLE001 - said below
        lonely = "%s: %s" % (type(e).__name__, e)

    left = re.search(r"\((httpd|vncd)\) ended", lonely)

    if any(w not in lonely for w in waiting) or "could not listen" in lonely or left:
        fails.append("on a network that gives no address, the web server and the screen's "
                     "did not both wait for one, or one of them left:\n    " + "\n    ".join(
                         l for l in lonely.splitlines() if "httpd" in l or "vncd" in l))

    checks = 36

    if fails:
        print("FAIL: %d of %d checks on the Servers window:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        return 1

    print("PASS: %d checks on the Servers window, on the M700's own boot and "
          "from the Mac's clients (help; an application pushed from here and "
          "opened on the desktop; the window opened by open; the "
          "command line running with this session, the web server and the "
          "screen stopped; the settings kept; a Disconnect ending a session; "
          "the web server kept to start with the machine serving its page "
          "with the Deskbar showing a viewer and a session beside its bell "
          "after a boot; and the screen by VNC started with it - its size, a "
          "whole frame as QEMU scans it out (%s), at most %s bytes in flight, a window opened after "
          "arriving as an update (%s), 565 (%s), by ZRLE a whole frame (%s) and "
          "565 on the same stream (%s), a click that went nowhere "
          "with no control kept, a Disconnect, the copy let go, a password "
          "refused wrong and admitted right, and with control kept a command "
          "typed into a Terminal, a click at its own place and the pointer "
          "staying there with the mouse at rest; the desktop "
          "lent to vncd and to nothing else; a click lent by "
          "opt/kosmos/vnc=control alone; a direct window granted less than "
          "it asked drawing upright at the granted size; and Groove resized "
          "by its grip)."
          % (checks, seen.get("whole"), seen.get("flight"), seen.get("update"), seen.get("565"),
             seen.get("zrle"), seen.get("zrle565")))
    return 0


if __name__ == "__main__":
    sys.exit(main())

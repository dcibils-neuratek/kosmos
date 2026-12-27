#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Remote Screen, the VNC client (`docs/screens.md`, steps 1 to 5).

One boot. A VNC server written here, on this computer, serves a picture
it made - every ZRLE subencoding in it, tiles cut by the screen's edge, and
VNC Authentication checked with OpenSSL's DES, a second implementation
beside the RFB kit's (`kosmos_vnc.vnc_answer`). The guest reaches it at
`10.0.2.2`. What Remote Screen shows is held to that picture pixel for
pixel, from a screendump, and what it sends back to what the server read:

  - the first window, by its controls' names (`automate.lua`): a wrong
    password refused, saying so in the window, and the right one taken -
    the same window, a second try;
  - the picture at actual size, ZRLE, exact;
  - a part of the server's screen changed: the update, exact;
  - a click on the picture: a pointer event at that point of the remote
    screen, button one down and up;
  - keys typed: their keysyms, Shift as Shift;
  - the server's screen made smaller (DesktopSize): the new picture, exact;
  - a second connection asking for Raw only, with no password asked:
    exact again;
  - the server ending the connection: said, and the window's panel;
  - the machine's own `vncd`, reached through QEMU's forwarded port: its
    screen, by ZRLE - the RFB kit's two sides speaking to each other.

Its control is `--wrong`: the password typed is wrong both times, so
nothing connects and the checks after the first window fail.

Usage: run_screens.py IMAGE [--wrong] [--shot PNG]
"""

import os
import re
import select
import socket
import struct
import subprocess
import sys
import threading
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import scratch  # noqa: E402
PASSWORD = "Kosmos"
NAME = "Pattern"

# ------------------------------------------------------------------------
# The picture the server serves, a function of the point and a generation.
# ------------------------------------------------------------------------

BG = (0x1a, 0x2b, 0x3c)
FIVE = [(0xe0, 0x40, 0x30), (0x30, 0xc0, 0x60), (0x20, 0x60, 0xe0), (0xf0, 0xd0, 0x20),
        (0x90, 0x30, 0xb0)]


def colour(x, y, gen):
    if y == 0 and x < 16:                               # a marker to find it by
        return (x * 16, 255 - x * 16, (x * 37) & 255)
    if gen >= 2 and 100 <= x < 300 and 220 <= y < 300:  # the part that changes
        return ((x * 3) & 255, 200, y & 255)
    if 64 <= x < 256 and 64 <= y < 192:                 # two colours: packed, 1 bit
        return (240, 240, 240) if (x // 8) % 2 else (16, 16, 16)
    if 320 <= x < 448 and 64 <= y < 192:                # five: a palette, or palette RLE
        return FIVE[(y // 3) % 5]
    if 512 <= x < 768 and y < 256:                      # many: raw, or plain RLE
        return (x & 255, y & 255, (x ^ y) & 255)
    if 320 <= y < 448:                                  # long runs: plain RLE
        k = (x // 37 + y // 11) % 23
        return ((k * 11) & 255, (k * 29) & 255, (k * 53) & 255)
    return BG


class Server:
    """A VNC server for one viewer at a time, on 127.0.0.1:`port`."""

    def __init__(self, port, password):
        self.password = password
        self.w, self.h, self.gen = 800, 480, 1
        self.lock = threading.Lock()
        self.events = []            # what viewers sent and what happened
        self.todo = []              # "change", "resize", "end"
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(("127.0.0.1", port))
        self.listener.listen(4)
        self.port = port
        threading.Thread(target=self.serve, daemon=True).start()

    def note(self, *what):
        with self.lock:
            self.events.append(what)

    def seen(self, kind):
        with self.lock:
            return [e for e in self.events if e[0] == kind]

    def ask(self, what):
        with self.lock:
            self.todo.append(what)

    def serve(self):
        while True:
            try:
                c, _ = self.listener.accept()
            except OSError:
                return
            try:
                self.viewer(c)
            except (OSError, ValueError, struct.error) as e:
                self.note("error", repr(e))
            finally:
                c.close()

    @staticmethod
    def exact(c, n):
        out = b""
        while len(out) < n:
            more = c.recv(n - len(out))
            if not more:
                raise ValueError("the viewer went")
            out += more
        return out

    def viewer(self, c):
        import kosmos_vnc as V

        c.sendall(b"RFB 003.008\n")
        said = self.exact(c, 12)
        self.note("version", said)

        if self.password:
            c.sendall(bytes([1, 2]))
            if self.exact(c, 1) != b"\x02":
                raise ValueError("not VNC Authentication")
            challenge = os.urandom(16)
            c.sendall(challenge)
            answer = self.exact(c, 16)
            if answer != V.vnc_answer(self.password, challenge):
                self.note("refused")
                c.sendall(struct.pack(">I", 1) + struct.pack(">I", 18) + b"the wrong password")
                return
            self.note("signed in")
        else:
            c.sendall(bytes([1, 1]))
            if self.exact(c, 1) != b"\x01":
                raise ValueError("not None")
            self.note("no password")

        c.sendall(struct.pack(">I", 0))
        self.exact(c, 1)                                    # ClientInit
        c.sendall(struct.pack(">HH", self.w, self.h)
                  + struct.pack(">BBBBHHHBBB3x", 32, 24, 0, 1, 255, 255, 255, 16, 8, 0)
                  + struct.pack(">I", len(NAME)) + NAME.encode())

        fmt = dict(big=False, rmax=255, gmax=255, bmax=255, rs=16, gs=8, bs=0)
        encodings = []
        wanted = None               # an update asked for: incremental?
        zs = zlib.compressobj()
        sent_gen = None

        while True:
            ready, _, _ = select.select([c], [], [], 0.05)

            if ready:
                kind = self.exact(c, 1)[0]
                if kind == 0:
                    b = self.exact(c, 19)[3:]
                    bpp, depth, big, tc, rmax, gmax, bmax, rs, gs, bs = \
                        struct.unpack(">BBBBHHHBBB", b[:13])
                    fmt = dict(big=bool(big), rmax=rmax, gmax=gmax, bmax=bmax, rs=rs, gs=gs, bs=bs)
                    self.note("format", bpp, depth, big, tc, rmax, gmax, bmax, rs, gs, bs)
                elif kind == 2:
                    n = struct.unpack(">xH", self.exact(c, 3))[0]
                    encodings = list(struct.unpack(">%di" % n, self.exact(c, 4 * n)))
                    self.note("encodings", encodings)
                elif kind == 3:
                    inc, x, y, w, h = struct.unpack(">BHHHH", self.exact(c, 9))
                    wanted = bool(inc) if wanted is None else (wanted and bool(inc))
                    self.note("request", inc, x, y, w, h)
                elif kind == 4:
                    down, sym = struct.unpack(">B2xI", self.exact(c, 7))
                    self.note("key", down, sym)
                elif kind == 5:
                    mask, x, y = struct.unpack(">BHH", self.exact(c, 5))
                    self.note("pointer", mask, x, y)
                elif kind == 6:
                    n = struct.unpack(">3xI", self.exact(c, 7))[0]
                    self.note("cut", self.exact(c, n))
                else:
                    raise ValueError("a message of kind %d" % kind)
                continue

            with self.lock:
                todo, self.todo = self.todo, []

            resized = False
            for t in todo:
                if t == "end":
                    self.note("ended")
                    return
                if t == "change":
                    self.gen = 2
                if t == "copy":
                    c.sendall(struct.pack(">BxxxI", 3, 4) + b"caf\xe9")
                if t == "resize":
                    self.w, self.h = 640, 400
                    resized = True

            if wanted is None:
                continue

            zrle = 16 in encodings
            rects = []

            if resized:
                rects.append(struct.pack(">HHHHi", 0, 0, self.w, self.h, -223))
                rects.append(self.rect(0, 0, self.w, self.h, fmt, zrle, zs))
            elif not wanted or sent_gen is None:
                rects.append(self.rect(0, 0, self.w, self.h, fmt, zrle, zs))
            elif sent_gen != self.gen:
                rects.append(self.rect(100, 220, 200, 80, fmt, zrle, zs))
            else:
                continue

            c.sendall(struct.pack(">BxH", 0, len(rects)) + b"".join(rects))
            self.note("update", len(rects), "ZRLE" if zrle else "Raw", self.gen, self.w, self.h)
            sent_gen, wanted = self.gen, None

    def pixel(self, rgb, f):
        v = ((rgb[0] * f["rmax"] // 255) << f["rs"]) | ((rgb[1] * f["gmax"] // 255) << f["gs"]) \
            | ((rgb[2] * f["bmax"] // 255) << f["bs"])
        return struct.pack(">I" if f["big"] else "<I", v)

    def cpixel(self, rgb, f):
        p = self.pixel(rgb, f)
        return p[1:] if f["big"] else p[:3]

    def rect(self, x0, y0, w, h, f, zrle, zs):
        head = struct.pack(">HHHHi", x0, y0, w, h, 16 if zrle else 0)

        if not zrle:
            return head + b"".join(self.pixel(colour(x, y, self.gen), f)
                                   for y in range(y0, y0 + h) for x in range(x0, x0 + w))

        out = bytearray()
        t = 0
        for ty in range(y0, y0 + h, 64):
            for tx in range(x0, x0 + w, 64):
                tw, th = min(64, x0 + w - tx), min(64, y0 + h - ty)
                px = [colour(x, y, self.gen) for y in range(ty, ty + th) for x in range(tx, tx + tw)]
                out += self.tile(px, tw, th, f, t)
                t += 1

        data = zs.compress(bytes(out)) + zs.flush(zlib.Z_SYNC_FLUSH)
        return head + struct.pack(">I", len(data)) + data

    def tile(self, px, tw, th, f, t):
        palette = []
        for p in px:
            if p not in palette:
                palette.append(p)
                if len(palette) > 16:
                    break

        def length(n):
            n -= 1
            return b"\xff" * (n // 255) + bytes([n % 255])

        runs = []
        for p in px:
            if runs and runs[-1][0] == p:
                runs[-1][1] += 1
            else:
                runs.append([p, 1])

        if len(palette) == 1:
            return b"\x01" + self.cpixel(palette[0], f)

        if len(palette) <= 16:
            head = b"".join(self.cpixel(p, f) for p in palette)
            if t % 2 == 0:                                  # packed palette
                bits = 1 if len(palette) == 2 else 2 if len(palette) <= 4 else 4
                body = bytearray()
                for row in range(th):
                    acc, n = 0, 0
                    for col in range(tw):
                        acc = (acc << bits) | palette.index(px[row * tw + col])
                        n += bits
                        if n == 8:
                            body.append(acc)
                            acc, n = 0, 0
                    if n:
                        body.append(acc << (8 - n))
                return bytes([len(palette)]) + head + bytes(body)
            body = bytearray()                              # palette RLE
            for p, n in runs:
                i = palette.index(p)
                body += bytes([i]) if n == 1 else bytes([i | 128]) + length(n)
            return bytes([128 + len(palette)]) + head + bytes(body)

        if t % 2 == 0:                                      # raw
            return b"\x00" + b"".join(self.cpixel(p, f) for p in px)
        return b"\x80" + b"".join(self.cpixel(p, f) + length(n) for p, n in runs)


# ------------------------------------------------------------------------
# The picture on the guest's screen.
# ------------------------------------------------------------------------

def find(width, height, px, w, h, gen):
    """Where the server's picture is in a screendump: by its marker row,
    and of every place the marker shows, the one that differs least. Two
    connections' windows each carry the marker - the first, by then a
    smaller picture of a later generation, too - and which is found first
    is only which lies higher on the screen, which the window manager's
    placement decides (0.12.293 put the second window beside the first,
    lower, and the first one's picture was the one held to the second's)."""
    marker = b"".join(bytes(colour(x, 0, gen)) for x in range(16))
    best, least = None, None
    at = px.find(marker)
    while at >= 0:
        if at % 3 == 0:
            p = at // 3
            here = (p % width, p // width)
            bad = differences(width, height, px, here[0], here[1], w, h, gen)
            if least is None or bad < least:
                best, least = here, bad
            if bad == 0:
                break
        at = px.find(marker, at + 1)
    return best


def differences(width, height, px, ox, oy, w, h, gen):
    """How many of the picture's pixels the screen has otherwise."""
    bad = 0
    for y in range(h):
        if oy + y >= height:
            return bad + (h - y) * w
        row = px[((oy + y) * width + ox) * 3:((oy + y) * width + ox + w) * 3]
        want = b"".join(bytes(colour(x, y, gen)) for x in range(w))
        if row != want:
            bad += sum(1 for x in range(w) if row[x * 3:x * 3 + 3] != want[x * 3:x * 3 + 3])
    return bad


def png(path, width, height, px):
    import kosmos_vnc as V
    V.png(path, width, height, px)


PRELUDE = r'''
local auto = use("/Kosmos/Libraries/automate.lua")
local rs, why = auto.app("Remote Screen")

if not rs then print("RS FAIL the window: " .. tostring(why)) return end

local function try(what, ok, no)
  print((ok and "RS ok " or "RS FAIL ") .. what .. (ok and "" or (": " .. tostring(no))))
  return ok
end
'''


def main():
    argv = sys.argv[1:]
    control = "--wrong" in argv
    shot = argv[argv.index("--shot") + 1] if "--shot" in argv else None
    image = next((a for a in argv if not a.startswith("-") and a != shot), "build/x86_64/kosmos.elf")
    fails, checks = [], [0]

    def check(ok, what, said=""):
        checks[0] += 1
        if not ok:
            fails.append(what + (("\n" + said[-1500:]) if said else ""))
        return ok

    root = os.path.dirname(HERE)
    disk = os.path.join(scratch.directory("screens"), "disk.img")
    subprocess.run([os.path.join(root, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "32"], check=True, capture_output=True, cwd=root)
    os.environ["KOSMOS_DISK"] = disk

    import run_screenshot as R
    import run_servers as S

    locked = Server(scratch.port(), PASSWORD)
    open_ = Server(scratch.port(), None)
    telnet, web = scratch.port(), scratch.port()
    vnc = scratch.port()
    guest = S.boot(image, telnet, web, more="hostfwd=tcp::%d-:5900" % vnc)
    session = None

    def step(name, body):
        session.put((PRELUDE + body).encode(), "/Temporary/rs-step.lua")
        said = session.run("/Temporary/rs-step.lua").decode(errors="replace")
        bad = [line for line in said.splitlines() if line.startswith("RS FAIL")]
        check(not bad, "%s: %s" % (name, "; ".join(bad)), said)
        return said

    def launch(args):
        session.put(('local r = fs.send("/Running/wm", { type = "launch", '
                     'program = "/Kosmos/Apps/screens.lua", args = %r })\n'
                     'print("OPEN " .. tostring(r and r.ok))\n' % args).encode().replace(b"'", b'"'),
                    "/Temporary/open.lua")
        session.run("/Temporary/open.lua")

    def line(pattern, mark, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            guest._read_available()
            m = re.search(pattern, guest.seen[mark:])
            if m:
                return m
            time.sleep(0.2)
        return None

    def until(test, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if test():
                return True
            time.sleep(0.2)
        return False

    def picture(gen, w, h, what, near=None):
        """The server's picture found on the screen and held to it - the
        pointer moved to the screen's far corner first, since with no
        cursor plane the compositor draws the arrow into the frame."""
        guest.mouse_to(32767, 32767)
        time.sleep(0.5)
        found = None
        for _ in range(25):
            width, height, px = R.parse_ppm(guest.screendump())
            found = find(width, height, px, w, h, gen)
            if found and differences(width, height, px, found[0], found[1], w, h, gen) == 0:
                break
            time.sleep(0.4)
        if not check(found is not None, "%s: the picture is nowhere on the screen" % what):
            return None, (width, height, px)
        bad = differences(width, height, px, found[0], found[1], w, h, gen)
        check(bad == 0, "%s: %d of %d pixels differ from the server's, at %d,%d"
              % (what, bad, w * h, found[0], found[1]))
        if near:
            check(abs(found[0] - near[0]) <= 1 and abs(found[1] - near[1]) <= 1,
                  "%s: the picture at %r, where the window said %r" % (what, found, near))
        return found, (width, height, px)

    def click(x, y, width, height):
        guest.mouse_to(*R._to_tablet(x, y, width, height))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        time.sleep(0.5)

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        guest.wait_for("net: an address from DHCP", "a lease")
        session = S.connect(telnet)

        # ---- the first window: wrong, then right ----
        mark = len(guest.seen)
        launch("10.0.2.2:%d --actual --tell" % locked.port)
        check(line(r"screens: the first window, for 10\.0\.2\.2", mark, 30) is not None,
              "the first window did not open", guest.seen[mark:])
        time.sleep(2)

        mark = len(guest.seen)
        step("a wrong password", r'''
try("Password", rs:type("Password", "Wrong1"))
try("Connect", rs:press("Connect"))
''')
        refused = line(r"screens: refused: ([^\r\n]*)", mark, 20)
        check(refused is not None and "did not take that password" in refused.group(1),
              "a wrong password was not said in the window", guest.seen[mark:])
        check(len(locked.seen("refused")) == 1, "the server did not refuse one answer: %r"
              % locked.seen("refused"))
        time.sleep(1)

        mark = len(guest.seen)
        step("the password", r'''
try("Password", rs:type("Password", "%s"))
try("Connect", rs:press("Connect"))
''' % ("Wrong2" if control else PASSWORD))
        said = line(r"screens: connected to 10\.0\.2\.2:%d, \"Pattern\", 800x480, version 3\.8"
                    % locked.port, mark, 20)
        check(said is not None, "the right password did not connect", guest.seen[mark:])
        check(len(locked.seen("signed in")) == 1, "the server never let the viewer in")
        win = line(r"the screen's window, (\d+)x(\d+), actual; the picture at (\d+),(\d+)", mark, 20)
        check(win is not None, "the screen's window did not open", guest.seen[mark:])
        first = line(r"screens: the first update, (\w+)", mark, 20)
        check(first is not None and first.group(1) == "ZRLE", "the first update was not ZRLE: %r"
              % (first and first.group(1)))

        fmt = locked.seen("format")
        check(fmt and fmt[-1][1:] == (32, 24, 0, 1, 255, 255, 255, 16, 8, 0),
              "the pixel format asked for: %r" % fmt)
        enc = locked.seen("encodings")
        check(enc and enc[-1][1] == [16, 0, -223], "the encodings asked for: %r" % enc)

        near = (int(win.group(3)), int(win.group(4))) if win else None
        found, (width, height, px) = picture(1, 800, 480, "the first picture", near)

        # ---- a part of it changed ----
        locked.ask("change")
        check(until(lambda: any(u[3] == 2 for u in locked.seen("update")), 10),
              "the server never sent the changed part")
        picture(2, 800, 480, "the changed picture")

        if shot:
            width, height, px = R.parse_ppm(guest.screendump())
            png(shot, width, height, px)

        # ---- a click, and keys ----
        if found:
            before = len(locked.seen("pointer"))
            click(found[0] + 123, found[1] + 77, width, height)
            check(until(lambda: any(p[1] & 1 for p in locked.seen("pointer")[before:]), 10),
                  "no pointer event with the button down arrived")
            downs = [p for p in locked.seen("pointer")[before:] if p[1] & 1]
            check(downs and abs(downs[0][2] - 123) <= 1 and abs(downs[0][3] - 77) <= 1,
                  "the click arrived at %r, not 123,77" % (downs[:1],))
            check(any(p[1] == 0 for p in locked.seen("pointer")[before + 1:]),
                  "the button was never let go")

            keys = len(locked.seen("key"))
            guest.sendkey("k")
            guest.sendkey("shift-k")
            check(until(lambda: len(locked.seen("key")) >= keys + 6, 10),
                  "the keys typed did not all arrive: %r" % locked.seen("key")[keys:])
            got = [(k[1], k[2]) for k in locked.seen("key")[keys:]]
            check((1, 0x6b) in got and (0, 0x6b) in got, "k was not sent as k: %r" % got)
            check((1, 0xffe1) in got and (1, 0x4b) in got, "shift-k was not Shift and K: %r" % got)

            # ---- the layout: \u00f1 on its own key, \u00fa from an accent and u, @ with AltGr ----
            session.run("keyboard latam")
            time.sleep(1)
            keys = len(locked.seen("key"))
            for k in ("semicolon", "bracket_left", "u", "alt_r-q"):
                guest.sendkey(k)
            check(until(lambda: (0, 0x40) in [(k[1], k[2]) for k in locked.seen("key")[keys:]], 10),
                  "AltGr Q was not sent as @: %r" % locked.seen("key")[keys:])
            got = [k[2] for k in locked.seen("key")[keys:] if k[1] == 1]
            check(got == [0xf1, 0xfa, 0xfe03, 0x40], "typed on a Latin American keyboard: %r"
                  % [hex(k) for k in got])
            session.run("keyboard us")
            time.sleep(1)

            # ---- the clipboard, both ways ----
            mark = len(guest.seen)
            locked.ask("copy")
            check(line(r"wm: the clipboard holds text, 5 bytes", mark, 10) is not None,
                  "what the server copied is not on the clipboard", guest.seen[mark:])
            time.sleep(1)
            # A window of its own copies, since a program in the background may not.
            session.put(b'-- kosmos: application\n-- kosmos: copies text\n'
                        b'local w = use("/Kosmos/Libraries/ui.lua").window{ title = "Copier", w = 200, h = 80 }\n'
                        b'w:soon(function() use("/Kosmos/Libraries/wmproto.lua").copy("na\xc3\xafve") w:close() end)\n'
                        b'w:run()\n', "/Temporary/copier.lua")
            session.run("open /Temporary/copier.lua")
            check(line(r"wm: the clipboard holds text, 6 bytes", mark, 10) is not None,
                  "the other window did not copy", guest.seen[mark:])
            time.sleep(1.5)
            keys = len(locked.seen("key"))
            guest.sendkey("ctrl-v")
            guest.sendkey("ctrl-v")
            check(until(lambda: len(locked.seen("key")) >= keys + 8, 10),
                  "Ctrl V twice did not arrive: %r" % locked.seen("key")[keys:])
            check([e[1] for e in locked.seen("cut")] == [b"na\xefve"],
                  "the clipboard was not sent once: %r" % locked.seen("cut"))
            with locked.lock:
                order = [e[0] + ("v" if e[0] == "key" and e[2] == 0x76 else "") for e in locked.events]
            check("cut" in order and order.index("cut") < order.index("keyv"),
                  "the text came after the key that pastes it")

        # ---- the server's screen made smaller ----
        mark = len(guest.seen)
        locked.ask("resize")
        check(line(r"screens: the screen is 640x400 now", mark, 15) is not None,
              "the new size was not taken", guest.seen[mark:])
        picture(2, 640, 400, "the smaller picture")

        # ---- Raw only, and no password ----
        mark = len(guest.seen)
        launch("10.0.2.2:%d --raw --actual --connect --tell" % open_.port)
        check(line(r"screens: connected to 10\.0\.2\.2:%d, \"Pattern\", 800x480, version 3\.8"
                   % open_.port, mark, 30) is not None,
              "the connection with no password did not connect", guest.seen[mark:])
        first = line(r"screens: the first update, (\w+)", mark, 20)
        check(first is not None and first.group(1) == "Raw", "the --raw update was not Raw: %r"
              % (first and first.group(1)))
        enc = open_.seen("encodings")
        check(enc and enc[-1][1] == [0, -223], "--raw asked for: %r" % enc)
        picture(1, 800, 480, "the raw picture")

        # ---- the server ends it ----
        mark = len(guest.seen)
        open_.ask("end")
        check(line(r"screens: 10\.0\.2\.2:%d: The connection ended \(ended\)" % open_.port,
                   mark, 15) is not None, "the end was not said", guest.seen[mark:])

        # ---- this machine's own vncd ----
        mark = len(guest.seen)
        session.run("open vncd")
        check(line(r"vncd: on port 5900", mark, 20) is not None, "vncd did not start",
              guest.seen[mark:])
        mark = len(guest.seen)
        launch("10.0.2.2:%d --connect --tell" % vnc)
        said = line(r"screens: connected to 10\.0\.2\.2:%d, \"([^\"]*)\", (\d+)x(\d+), version 3\.3"
                    % vnc, mark, 30)
        check(said is not None and (int(said.group(2)), int(said.group(3))) == (width, height),
              "this machine's vncd: %r against a %dx%d screen" % (said and said.groups(), width,
                                                                  height), guest.seen[mark:])
        first = line(r"screens: the first update, (\w+)", mark, 30)
        check(first is not None and first.group(1) == "ZRLE", "vncd's first update was not ZRLE: %r"
              % (first and first.group(1)), guest.seen[mark:])
        check(line(r"vncd: 10\.0\.2\.2  connected", mark, 10) is not None,
              "vncd never said the viewer connected", guest.seen[mark:])
        time.sleep(3)

        if shot:
            width, height, px = R.parse_ppm(guest.screendump())
            png(shot.replace(".png", "-vncd.png"), width, height, px)

        guest._read_available()
        check(" died: " not in guest.seen, "something died: "
              + guest.seen[guest.seen.find(" died: ") - 200:][:600])
        check("screens: no window" not in guest.seen, "a window could not be opened")
    except Exception as e:                      # noqa: BLE001 - said below
        fails.append("the run stopped: %s: %s\n%s" % (type(e).__name__, e, guest.seen[-3000:]))
    finally:
        guest.close()

    if fails:
        print("screens: FAIL (%d of %d checks)" % (len(fails), checks[0]))
        for f in fails:
            print("  - " + f)
        return 1

    print("screens: PASS - %d checks: a wrong password said and the right one taken; the picture "
          "exact at actual size by ZRLE, after a change, after the server's screen shrank, and "
          "by Raw; a click and keys as the server read them; the end said; this machine's vncd "
          "seen by ZRLE" % checks[0])
    return 0


if __name__ == "__main__":
    sys.exit(main())

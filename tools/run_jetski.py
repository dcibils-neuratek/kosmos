#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""JetSki's window (`docs/w7.md` W7c): WebKit's page in a Kosmos window.

`x86-sites` says WebKit loads and paints pages with no window. This says
the browser does it as an application a person opens: `wm jetski:<address>`
from the shell, JetSki on the disk in /Home/System/Apps/JetSki and seen as
/Kosmos/Apps/JetSki, read only, as Kosmos's own (Diego, 15 November) - and
the image it runs in Kosmos's WebKit, `webkit.elf` in /Home/System/WebKit,
seen as /Kosmos/WebKit and named `-- kosmos: image webkit`
(`docs/mailweb.md` W1) - its window
opened, the page fetched from a server on this Mac and painted into the
window's surface below the address field.

**Checked on the screen**, from a screendump: the page is a block of one
colour that nothing else on the desktop is, under a heading and a
paragraph, and the block must be in the window, the size the page says, and
below the window's top edge - where the header leaves room for it. The
window's title must become the page's, which only WebKit could have told it.

**Then a person uses it** (W7c's input), through QEMU's own tablet and
keyboard: the link is clicked - a block of a colour of its own, found on
the screen - and the second page must arrive; the wheel is turned over it,
and its script must say it scrolled; its field is clicked and three keys
typed, and its script must say what they typed. Each answer is the page's
title, set by the page's own JavaScript, so only WebKit having been handed
the event could have produced it.

Controls: `KOSMOS_JETSKI_BREAK=missing` serves the page as a 404 - the
window opens and loads, and the block is nowhere, so the screen check
fails. `KOSMOS_JETSKI_BREAK=deaf` installs a `jetski.lua` whose page view
hands WebKit nothing - the pointer, the wheel and keys reach the window
and stop there - so the link is clicked and nothing comes of it; and
`deaf-wheel` and `deaf-key` keep only the wheel or only the keys, so the
link and the other still pass and that one fails. `KOSMOS_JETSKI_BREAK=beside`
puts `webkit.elf` beside `jetski.lua`, where an image was looked for before
it had a name, and not in /Home/System/WebKit - so JetSki must not start.

**And a page copies and pastes** (`docs/clipboard.md` C8): the field's word
copied, cut and pasted by the keys, bold words pasted bold, and a page that
asks to paste by itself given nothing. `KOSMOS_JETSKI_BREAK=noclip` must
fail it.

**And it keeps cookies**: the first page's answer sets one, with a
lifetime, and its script sets another; the second page must be asked for
with both, and the one with a lifetime must be in the cookie file on
`/Home` when the machine is off - read from the disk with `kfs.lua`.
**And it says what a browser says of itself**: the first page reports
`navigator.platform`, its window's outer size and a canvas it drew on,
encoded, to the server - each of which a site's robot check reads, and each
of which was empty here until Google's search answered every query with
one.

**And it plays a film** (`docs/media.md` M2): the second page has a
`<video>`, fixed where the wheel cannot move it, playing six seconds of
one colour that this Mac's FFmpeg makes at the start as VP9 in WebM. The
page reports to the server once it has played a second - its size, and
whether VP9 in WebM is "probably" playable - and the colour must be in the
window, near rather than exact after YUV. `KOSMOS_JETSKI_BREAK=no-film`
serves the film as a 404.

**And a film the way YouTube plays one** (M3): beside it, a second
`<video>` whose source is a `MediaSource`, with a picture SourceBuffer
(VP9) and a sound one (Opus) as YouTube's player makes them, each fed its
file fetched whole and appended in pieces cut at arbitrary bytes - so a
WebM cluster arrives in two appends - then `endOfStream()` - all but the picture's last piece, which waits until
the page has kept its own thread busy for four and a half seconds, as a
site's script does, while the clock ran past what was buffered. It must
wait where its picture ran out (it waited where the counter had got to,
and skipped the film between), play to its end, be its size, have its
six seconds buffered, and show its own colour; `MediaSource.isTypeSupported` must say yes to VP9 and no to 10-bit
VP9, which is decoded and not yet shown. `KOSMOS_JETSKI_BREAK=no-appended`
serves its picture as a 404, which a SourceBuffer cannot parse.

Its sound must be heard (M4): the machine has a sound card whose output
QEMU writes to a WAV, and the appended film's sound is a 440 Hz tone, so
what comes out must hold seconds of it - decoded by the Media Kit, played
by the Playback Kit into a stream of the audio server's. The control,
`KOSMOS_JETSKI_BREAK=silent`, appends a sound track of silence instead,
and nothing else changes; `KOSMOS_JETSKI_BREAK=muted` mutes the film on
the page, which must silence it at the audio server's fader.

`KOSMOS_JETSKI_BREAK=foreign-cookie` has the server set its cookie for
another site and the script set none, which a browser must refuse, so the
second page arrives without them.

**And it keeps adverts out** (`docs/adblock.md` B1): WebKit's content
blocker is on, and two rule lists on the disk, `/Home/Settings/Filters/
test.json` and `second.json`, block the first page's `ad.js` and
`track.gif`. The server must never be asked for either, the page must
still load, both lists must be compiled, and the WebKit Kit must count
both as kept out. They are of different sizes on purpose: a web process
is handed every list in one message, and the regions must not be crossed.
`KOSMOS_JETSKI_BREAK=unblocked` leaves the list off the disk, and both are
asked for.

**And the right button downloads**: the first page's picture is another
site's - the same server on a second port - and its menu's Save Image must
put it in /Home/Downloads with the server's bytes, asked for with the
page's address as the referrer, as the page would; the link's Download
Linked File must do the same for the second page, a link of the page's own
site. Both must be in the downloads panel's count. The control,
`KOSMOS_JETSKI_BREAK=wrong-save`, has Save Image ask for another address.

Outside the gate, `KOSMOS_JETSKI_LIVE=https://...` opens a real site
instead, and the picture is kept in `build/jetski/` to be looked at,
with the cookie file the site left as `live-cookies.db`;
`KOSMOS_JETSKI_LIVE=file:<path>` serves that file from this Mac as the
page, for a case to look at by eye. `KOSMOS_JETSKI_LINGER=<seconds>` waits
that long after a live page has loaded before the picture is taken - a
film starts well after its page - and takes a second, `live-later.png`,
three seconds on, so a film that plays is told from its poster.

Usage: run_jetski.py [kernel image] [apps folder]
"""

import http.server
import math
import os
import re
import socketserver
import struct
import subprocess
import sys
import threading
import time

import jetski_files
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import scratch                                               # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
APPS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "build", "user-x86_64", "apps")
WORK = scratch.directory("jetski")
HOME_DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
KEPT = os.path.join(ROOT, "build", "jetski")
BROKEN = os.environ.get("KOSMOS_JETSKI_BREAK")
LIVE = os.environ.get("KOSMOS_JETSKI_LIVE")
LINGER = float(os.environ.get("KOSMOS_JETSKI_LINGER", "0")) if LIVE else 0

# The block: a colour nothing on the desktop is drawn in, and its size.
BLOCK = (0x13, 0x7a, 0x5c)
BLOCK_W, BLOCK_H = 320, 160
TITLE = "JetSki window test"

# The cookies: one from the server's answer, with a lifetime so it is
# kept on the disk, and one from the page's script.
SERVER_COOKIE = "jetski=from-the-server"
SCRIPT_COOKIE = "script=from-the-page"
COOKIE_FILE = "/Home/Settings/JetSki/cookies.db"

# The film the second page plays: a colour of its own, made at the start
# by this Mac's FFmpeg as VP9 in WebM - YouTube's - so no site's bytes are
# in the tree. Through YUV and back a colour comes back near, not exact.
FILM_COLOUR = (0xc0, 0x30, 0x70)
FILM_SIZE = (320, 180)
FILM = None

# The film appended through a MediaSource (M3): another colour, its picture
# and its sound in files of their own, as YouTube's are.
APPENDED_COLOUR = (0x40, 0xb0, 0x50)
APPENDED = None

# What a page sees of the browser: the system it names, its window, and a
# canvas it can read back - each of which a robot check asks.
PLATFORM = "Kosmos x86_64" if "x86_64" in IMAGE else "Kosmos aarch64"
WINDOW = (1200, 800)

PAGE = b"""<!doctype html>
<html><head><meta charset="utf-8"><title>%s</title>
<style>
body { margin: 24px; font-family: sans-serif; background: #fff; color: #222; }
#block { width: %dpx; height: %dpx; background: rgb(%d, %d, %d); }
</style></head>
<body>
<h1>A page in a window</h1>
<p><a id="blank" href="/other.html" target="_blank">In a new tab</a></p>
<p>WebKit laid this out and painted it, and JetSki put it on the screen.</p>
<div id="block"></div>
<script>document.cookie = "%s; path=/";
var canvas = document.createElement("canvas");
canvas.width = 40; canvas.height = 20;
var g = canvas.getContext("2d");
g.fillStyle = "rgb(200, 40, 40)"; g.fillRect(0, 0, 40, 20);
var said = { platform: navigator.platform, outer: outerWidth + "x" + outerHeight,
             canvas: canvas.toDataURL() };
new Image().src = "/report?" + new URLSearchParams(said);
</script>
<p><a id="go" href="/other.html">Another page</a></p>
<script src="/ad.js"></script><img src="/track.gif" width="1" height="1" alt="">
</body></html>
""" % ((TITLE.encode(), BLOCK_W, BLOCK_H) + BLOCK + (SCRIPT_COOKIE.encode(),))

# The link and the second page's field, each a colour of its own, so they
# are found on the screen rather than assumed to be where a layout put them.
LINK = (0x8a, 0x2b, 0x6e)
BLANK = (0x6e, 0x8a, 0x2b)          # the link to a new tab, `target=_blank`
FIELD = (0x2b, 0x4f, 0x8a)
SECOND = "JetSki second page"
# A page whose script renames it: what Settings' JavaScript switch is held to.
SCRIPTED = (b"<!doctype html><html><head><title>Without its script</title>"
            b"<script>document.title = 'With its script';</script></head>"
            b"<body>Scripted</body></html>\n")
TYPED = "kos"

# **The picture Save Image is held to**: a PNG of a colour of its own,
# made here, from another site - the same server on a second port, so
# WebKit ignores the link's `download` and the WebKit Kit has to make the
# navigation a download itself (`webkit_download`).
PICTURE_COLOUR = (0x91, 0x3d, 0x0f)
PICTURE_W, PICTURE_H = 120, 60


def png(w, h, colour):
    import zlib
    rows = b"".join(b"\0" + bytes(colour) * w for _ in range(h))

    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


PICTURE = png(PICTURE_W, PICTURE_H, PICTURE_COLOUR)
PICTURE_PATH = "/Home/Downloads/picture.png"
LINKED_PATH = "/Home/Downloads/other.html"

PAGE = PAGE.replace(b'<p><a id="go" href="/other.html">Another page</a></p>\n',
                    b'<p><a id="go" href="/other.html">Another page</a></p>\n'
                    b'<p><img id="picture" src="PICTURE_AT/picture.png" width="%d" height="%d" alt=""></p>\n'
                    % (PICTURE_W, PICTURE_H))
PAGE = PAGE.replace(b"#block {", b"#go { display: block; width: 240px; height: 48px; "
                    b"background: rgb(%d, %d, %d); color: #fff; }\n#block {" % LINK)
PAGE = PAGE.replace(b"#block {", b"#blank { display: block; width: 240px; height: 36px; "
                    b"background: rgb(%d, %d, %d); color: #fff; }\n#block {" % BLANK)

OTHER = b"""<!doctype html>
<html><head><meta charset="utf-8"><title>%s</title>
<style>
body { margin: 0; height: 6000px; background: #fff; }
#film { position: fixed; top: 200px; left: 40px; width: 320px; height: 180px; }
#appended { position: fixed; top: 200px; left: 400px; width: 320px; height: 180px; }
#field { position: fixed; top: 120px; left: 40px; width: 320px; height: 44px;
         border: 0; padding: 0; outline: none; color: #fff;
         background: rgb(%d, %d, %d); font-size: 20px; }
</style></head>
<body>
<input id="field">
<video id="film" src="/film.webm" autoplay muted></video>
<video id="appended" autoplay></video>
<script>
var film = document.getElementById("film"), told = false;
function tell(what) {
  if (told) return;
  told = true;
  new Image().src = "/film-report?" + new URLSearchParams(what);
}
film.addEventListener("timeupdate", function () {
  if (film.currentTime >= 1)
    tell({ time: film.currentTime, size: film.videoWidth + "x" + film.videoHeight,
           webm: document.createElement("video").canPlayType('video/webm; codecs="vp9"') });
});
film.addEventListener("error", function () { tell({ error: film.error ? film.error.code : "?" }); });

var appended = document.getElementById("appended"), source = new MediaSource(), toldAppended = false;
function tellAppended(what) {
  if (toldAppended) return;
  toldAppended = true;
  new Image().src = "/appended-report?" + new URLSearchParams(what);
}
/* Appends all but `held` of the pieces; answers with a function that
   appends the rest and answers when it is in. */
function feed(buffer, address, pieces, held) {
  return fetch(address).then(function (r) { return r.arrayBuffer(); }).then(function (bytes) {
    var size = Math.ceil(bytes.byteLength / pieces), at = 0, count = 0;
    function rest() {
      return new Promise(function (done) {
        if (at >= bytes.byteLength) { done(); return; }
        buffer.addEventListener("updateend", function () { done(); }, { once: true });
        var tail = bytes.slice(at);
        at = bytes.byteLength;
        buffer.appendBuffer(tail);
      });
    }
    return new Promise(function (done, fail) {
      function next() {
        if (count >= pieces - held || at >= bytes.byteLength) { done(rest); return; }
        buffer.appendBuffer(bytes.slice(at, at + size));
        at += size;
        count++;
      }
      buffer.addEventListener("updateend", next);
      buffer.addEventListener("error", function () { fail("an append failed"); });
      next();
    });
  });
}
/* Where the film waited when its picture ran out: the page's thread kept
   busy, as a site's script keeps it, while the clock goes on. */
var waited = null;
source.addEventListener("sourceopen", function () {
  var picture = source.addSourceBuffer('video/webm; codecs="vp9"');
  var sound = source.addSourceBuffer('audio/webm; codecs="opus"');
  Promise.all([feed(picture, "/appended-picture.webm", 3, 1), feed(sound, "/appended-sound.webm", 2, 0)])
    .then(function (rests) {
      return new Promise(function (done) {
        function started() {
          if (appended.currentTime < 0.5) return;
          appended.removeEventListener("timeupdate", started);
          var until = Date.now() + 4500;
          while (Date.now() < until) { }
          setTimeout(function () {
            waited = { at: appended.currentTime,
                       end: appended.buffered.length ? appended.buffered.end(0) : 0 };
            done(rests);
          }, 1500);
        }
        appended.addEventListener("timeupdate", started);
      });
    })
    .then(function (rests) { return rests[0](); })
    .then(function () { source.endOfStream(); })
    .catch(function (why) { tellAppended({ error: why }); });
});
/* Started once the page has been scrolled, the last thing done to it, so
   the busy thread holds up no click or key the test sends. */
window.addEventListener("scroll", function () {
  if (!appended.src) appended.src = URL.createObjectURL(source);
});
appended.addEventListener("timeupdate", function () {
  if (waited && appended.currentTime >= 5.5)
    tellAppended({ time: appended.currentTime, waitedAt: waited.at, waitedEnd: waited.end,
                   size: appended.videoWidth + "x" + appended.videoHeight,
                   buffered: appended.buffered.length ? appended.buffered.end(0) : 0,
                   vp9: MediaSource.isTypeSupported('video/webm; codecs="vp9"'),
                   deep: MediaSource.isTypeSupported('video/webm; codecs="vp09.02.10.10"') });
});
appended.addEventListener("error", function () { tellAppended({ error: appended.error ? appended.error.code : "?" }); });
var field = document.getElementById("field");
window.addEventListener("scroll", function () {
  if (window.scrollY > 0) document.title = "scrolled " + window.scrollY;
});
field.addEventListener("input", function () { document.title = "typed " + field.value; });
field.addEventListener("keydown", function (e) {
  if (e.key == "Enter") document.title = "entered " + field.value;
  if (e.key == "F2") {
    var had = field.value, may = document.execCommand("paste");
    document.title = "alone " + may + " " + (had == field.value);
  }
  if (e.key == "F3") {
    var rich = document.createElement("div");
    rich.contentEditable = true;
    rich.style = "position: fixed; left: 0; top: 0; background: white";
    rich.innerHTML = "plain <b>bold</b>";
    document.body.append(rich);
    rich.focus();
    rich.addEventListener("copy", function () { setTimeout(function () { rich.innerHTML = ""; }, 0); });
    rich.addEventListener("input", function () {
      var b = rich.querySelector("b, span");
      document.title = "rich " + rich.textContent.replace(/\\s/g, " ") + " " + (b ? getComputedStyle(b).fontWeight : "none");
      rich.remove();
      field.focus();
    });
  }
});
window.addEventListener("resize", function () {
  document.title = "resized " + window.innerWidth + "x" + window.innerHeight;
});
</script>
</body></html>
""" % ((SECOND.encode(),) + FIELD)
# The appended film is heard, and the page's mute must silence it.
if BROKEN == "muted":
    OTHER = OTHER.replace(b'<video id="appended" autoplay>', b'<video id="appended" autoplay muted>')


class Page(http.server.BaseHTTPRequestHandler):
    asked = []
    cookies = {}
    referers = {}
    report = None
    film = None
    appended = None

    def do_GET(self):
        Page.asked.append(self.path)
        Page.cookies[self.path] = self.headers.get("Cookie", "")
        Page.referers[self.path] = self.headers.get("Referer", "")
        if self.path == "/picture.png":
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(PICTURE)))
            self.end_headers()
            self.wfile.write(PICTURE)
            return
        if self.path.startswith("/film-report?"):
            Page.film = urllib.parse.parse_qs(self.path.split("?", 1)[1], keep_blank_values=True)
            self.send_response(204)
            self.end_headers()
            return
        if self.path.startswith("/appended-report?"):
            Page.appended = urllib.parse.parse_qs(self.path.split("?", 1)[1], keep_blank_values=True)
            self.send_response(204)
            self.end_headers()
            return
        appended = {"/appended-picture.webm": 0, "/appended-sound.webm": 1}.get(self.path)
        if appended is not None and APPENDED and not (appended == 0 and BROKEN == "no-appended"):
            with open(APPENDED[appended], "rb") as f:
                body = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "video/webm")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path == "/film.webm" and FILM and BROKEN != "no-film":
            with open(FILM, "rb") as f:
                body = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "video/webm")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path.startswith("/report?"):
            # The first page's first report: it is loaded again later, in a
            # tab of its own, after the window was made smaller.
            if Page.report is None:
                Page.report = urllib.parse.parse_qs(self.path.split("?", 1)[1], keep_blank_values=True)
            self.send_response(204)
            self.end_headers()
            return
        if self.path in ("/file.bin", "/archive.zip"):
            # Downloads: one its server calls an attachment, and one no
            # page can show. `attachless` serves both as a page of text.
            self.send_response(200)
            if BROKEN == "attachless":
                self.send_header("Content-Type", "text/plain")
            elif self.path == "/file.bin":
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Disposition", 'attachment; filename="%s"' % DOWNLOAD_NAME)
            else:
                self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Length", str(len(DOWNLOAD)))
            self.end_headers()
            self.wfile.write(DOWNLOAD)
            return
        if self.path in ("/ad.js", "/track.gif"):
            # What the rule list keeps out: answered, harmlessly, when it
            # is let through, so only being asked for tells.
            body = (b"var advert = 1;" if self.path == "/ad.js" else
                    b"GIF89a\x01\x00\x01\x00\x00\x00\x00;")
            self.send_response(200)
            self.send_header("Content-Type", "text/javascript" if self.path == "/ad.js" else "image/gif")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        body = {"/": PAGE, "/other.html": OTHER, "/scripted.html": SCRIPTED,
                "/changes.html": CHANGES, "/stuck.html": STUCK}.get(self.path)
        if BROKEN == "missing" or body is None:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        if self.path == "/" and not LIVE:
            self.send_header("Set-Cookie", SERVER_COOKIE + "; Path=/; Max-Age=86400"
                             + ("; Domain=example.com" if BROKEN == "foreign-cookie" else ""))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def block_at(parse_ppm, data, x, y, w, h, colour=BLOCK):
    """The bounding box of a colour inside the window, and how many of its
    pixels there are."""
    sw, sh, rgb = parse_ppm(data)
    want = bytes(colour)
    left = top = 1 << 30
    right = bottom = -1
    count = 0
    for row in range(max(0, y), min(y + h, sh)):
        line = rgb[row * sw * 3:(row + 1) * sw * 3]
        at = line.find(want, max(0, x) * 3)
        while 0 <= at < min(x + w, sw) * 3:
            if at % 3 == 0:
                col = at // 3
                count += 1
                left, right = min(left, col), max(right, col)
                top, bottom = min(top, row), max(bottom, row)
                at = line.find(want, at + 3)
            else:
                at = line.find(want, at + 1)
    return count, (left, top, right - left + 1, bottom - top + 1)


def said(guest, mark, text, seconds):
    """Whether the guest says `text` within `seconds`."""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        guest._read_available()
        if text in guest.seen[mark:]:
            return True
        time.sleep(0.25)
    return False


def use(guest, R, dump, window, mark):
    """The link clicked, the wheel turned, the field typed into: what failed."""
    failed = []
    x, y, w, h = window
    sw, sh, _ = R.parse_ppm(dump)

    def click(box):
        cx, cy = box[0] + box[2] // 2, box[1] + box[3] // 2
        guest.mouse_to(*R._to_tablet(cx, cy, sw, sh))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)

    count, link = block_at(R.parse_ppm, dump, x, y, w, h, LINK)
    if count < 200:
        return ["the link is not on the screen: %d of its pixels" % count]

    # **Find on the page** (Control-F): "page" is on it twice - "A page in a
    # window" and "Another page" - and WebKit says which is shown; Return
    # the next, Shift-Return back, Escape the bar closed. And the bar takes
    # its room: the page's top moves down by it, and back.
    since = len(guest.seen)
    guest.sendkey("ctrl-f")
    if not said(guest, since, "jetski: find bar open", 15):
        failed.append("Control-F did not open the find bar")
    else:
        since = len(guest.seen)
        for k in "page":
            guest.sendkey(k)
            time.sleep(0.1)
        # Return twice: the second, then round to the first. Shift-Return
        # is Return's byte from the board until it sends it as its own.
        steps = (("ret", "found 2, showing 2"), ("ret", "found 2, showing 1"))
        if not said(guest, since, "jetski: found 2, showing 1", 20):
            failed.append("\"page\" was not found twice, the first shown: %s"
                          % (re.findall(r"jetski: found[^\r\n]*", guest.seen[since:])[-2:] or "nothing said"))
            steps = ()
        for key, want in steps:
            since = len(guest.seen)
            guest.sendkey(key)
            if not said(guest, since, "jetski: " + want, 15):
                failed.append("%s after \"page\" did not say %s: %s"
                              % (key, want, re.findall(r"jetski: found[^\r\n]*", guest.seen[since:]) or "nothing"))
        since = len(guest.seen)
        guest.sendkey("esc")
        if not said(guest, since, "jetski: find bar closed", 15):
            failed.append("Escape did not close the find bar")
        time.sleep(1.0)

    # **The right button** over the link: its menu leads with the link's
    # own two, and the first opens it in a tab of its own - which the
    # test's key closes again, so the page clicked below is the first tab's.
    cx, cy = link[0] + link[2] // 2, link[1] + link[3] // 2
    guest.mouse_to(*R._to_tablet(cx, cy, sw, sh))
    time.sleep(0.5)
    since = len(guest.seen)
    guest.mouse_button(True, "right")
    time.sleep(0.15)
    guest.mouse_button(False, "right")
    menu = None
    if said(guest, since, "jetski: the page's menu", 20):
        menu = re.search(r"jetski: the page's menu, (\d+) items, link (\S+), image \S+, selected \d+, "
                         r"at (\d+),(\d+), rows of (\d+)", guest.seen[since:])
    if not menu or not menu.group(2).endswith("/other.html"):
        failed.append("the right button over the link did not offer the link: %s"
                      % (menu.group(0) if menu else "no menu"))
        guest.sendkey("esc")                # the menu put away, or it takes the click
        time.sleep(0.5)
    else:
        mx, my, row = int(menu.group(3)), int(menu.group(4)), int(menu.group(5))
        since = len(guest.seen)
        guest.mouse_to(*R._to_tablet(mx + 24, my + 2 + row // 2, sw, sh))
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        if not said(guest, since, "jetski: a new tab for " + menu.group(2), 20) \
           or not said(guest, since, "jetski: title " + SECOND, 60):
            failed.append("Open link in a new tab did not open %s in a tab: %s"
                          % (menu.group(2), re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:]
                             or "nothing said"))
        since = len(guest.seen)
        guest.sendkey("ctrl-alt-e")
        said(guest, since, "jetski: test closed the tab", 10)
        time.sleep(1.5)
    failed.extend(saved_from_menu(guest, R, dump, window, link))
    clicked = len(guest.seen)
    click(link)
    if not said(guest, clicked, "jetski: title " + SECOND, 60):
        return failed + ["the link was clicked and the second page did not arrive: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[mark:])[-3:] or "nothing said")]
    # Said the moment it was followed, before the page began to arrive
    # (Diego: "i click some links and nothing happens").
    after = guest.seen[clicked:]
    followed = after.find("jetski: following http")
    titled = after.find("jetski: title " + SECOND)
    if followed < 0 or followed > titled:
        failed.append("the link was followed and JetSki did not show it until the page came")

    time.sleep(1.5)                     # its picture, painted and composed
    second = guest.screendump()
    os.makedirs(KEPT, exist_ok=True)
    R.write_png(os.path.join(KEPT, "jetski-second.png"), second)
    count, field = block_at(R.parse_ppm, second, x, y, w, h, FIELD)
    if count < 2000:
        return ["the second page's field is not on the screen: %d of its pixels" % count]

    click(field)
    time.sleep(0.5)
    for key in TYPED:
        guest.sendkey(key)
    if not said(guest, mark, "jetski: title typed " + TYPED, 30):
        failed.append("\"%s\" was typed into the page's field and it did not arrive: %s"
                      % (TYPED, re.findall(r"jetski: title [^\r\n]*", guest.seen[mark:])[-2:]))
    failed += copied_and_pasted(guest)
    # And Return reaches the page: from 0.11.462 Control-J's downloads took
    # it, since the board sends both as one byte (18.866).
    since = len(guest.seen)
    guest.sendkey("ret")
    if not said(guest, since, "jetski: title entered " + TYPED, 20):
        failed.append("Return in the page's field did not reach the page: %s"
                      % (re.findall(r"jetski: (?:title|the downloads)[^\r\n]*", guest.seen[since:])[-2:]
                         or "nothing said"))

    # The wheel, over the page and below the field.
    guest.mouse_to(*R._to_tablet(field[0] + 40, field[1] + field[3] + 120, sw, sh))
    time.sleep(0.3)
    for _ in range(3):
        guest.mouse_button(True, "wheel-down")
        time.sleep(0.05)
        guest.mouse_button(False, "wheel-down")
        time.sleep(0.1)
    if not said(guest, mark, "jetski: title scrolled ", 30):
        failed.append("the wheel was turned over the page and it did not scroll")

    # The films, fixed on the page, once each has played a second.
    end = time.monotonic() + 60
    while (Page.film is None or Page.appended is None) and time.monotonic() < end:
        time.sleep(0.5)
    time.sleep(0.5)
    shot = guest.screendump()
    R.write_png(os.path.join(KEPT, "jetski-film.png"), shot)
    failed.extend(film(R, shot, window))
    failed.extend(appended(R, shot, window))
    failed.extend(resized(guest, R, window, mark, sw, sh))
    failed.extend(tabbed(guest, R, window, sw, sh))
    failed.extend(from_disk(guest, R, window, sw, sh))
    failed.extend(documentation(guest))
    failed.extend(downloaded(guest, R))
    failed.extend(saved_page(guest))
    failed.extend(menued(guest, R, window, sw, sh))
    failed.extend(suggested(guest, R, window, sw, sh))
    failed.extend(settings(guest, R, window, sw, sh))
    failed.extend(inspected(guest, R, window, sw, sh))
    failed.extend(stopped(guest, R, window, sw, sh))
    failed.extend(changes(guest, R, window, sw, sh))
    failed.extend(stuck(guest, R, window, sw, sh))
    failed.extend(never_waited(guest))
    return failed


def copied_and_pasted(guest):
    """The field's word copied and pasted after itself, cut and pasted back;
    and a page that asks to paste by itself, which gets nothing."""
    def pressed(keys, line):
        mark = len(guest.seen)

        for key in keys:
            guest.sendkey(key)
            time.sleep(0.4)
        return said(guest, mark, line, 20)

    copied = "jetski: a page copied %d bytes" % len(TYPED)
    for keys, line, wrong in (
            (["ctrl-a", "ctrl-c"], copied, "Ctrl C did not copy the field's word"),
            (["end", "ctrl-v"], "jetski: title typed " + TYPED * 2, "Ctrl V did not paste it"),
            (["ctrl-a", "ctrl-x"], "jetski: a page copied %d bytes" % (2 * len(TYPED)),
             "Ctrl X did not cut it"),
            (["ctrl-v"], "jetski: title typed " + TYPED * 2, "what was cut did not paste back"),
            (["f2"], "jetski: title alone false true", "a page read the clipboard by itself"),
            (["f3", "ctrl-a", "ctrl-c"], "jetski: a page copied 10 bytes", "Ctrl C did not copy the bold words"),
            (["ctrl-v"], "jetski: title rich plain bold 700", "the bold words did not paste as bold"),
            (["ctrl-a", "ctrl-x"], "jetski: title typed", "the field was not emptied")):
        if not pressed(keys, line):
            return [wrong + ": " + guest.seen[-400:]]
    mark = len(guest.seen)
    for key in TYPED:
        guest.sendkey(key)
    return [] if said(guest, mark, "jetski: title typed " + TYPED, 20) else ["the field did not take the word again"]


def menu_choose(guest, R, sw, sh, at, item):
    """The right button at `at`, and the menu's row `item`, from 0,
    pressed: what the menu said, or None when none opened."""
    guest.mouse_to(*R._to_tablet(at[0], at[1], sw, sh))
    time.sleep(0.5)
    since = len(guest.seen)
    guest.mouse_button(True, "right")
    time.sleep(0.15)
    guest.mouse_button(False, "right")
    menu = None
    if said(guest, since, "jetski: the page's menu", 20):
        menu = re.search(r"jetski: the page's menu, (\d+) items, link (\S+), image (\S+), selected \d+, "
                         r"at (\d+),(\d+), rows of (\d+)", guest.seen[since:])
    if not menu:
        guest.sendkey("esc")
        time.sleep(0.5)
        return None
    mx, my, row = int(menu.group(4)), int(menu.group(5)), int(menu.group(6))
    guest.mouse_to(*R._to_tablet(mx + 24, my + 2 + row * item + row // 2, sw, sh))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.15)
    guest.mouse_button(False)
    return menu


def saved_from_menu(guest, R, dump, window, link):
    """Save Image over the picture - another site's - and Download Linked
    File over the link: each said, and downloaded into /Home/Downloads
    with the server's bytes (`downloads_kept`), the picture asked for with
    the page as its referrer."""
    failed = []
    x, y, w, h = window
    sw, sh, _ = R.parse_ppm(dump)
    count, box = block_at(R.parse_ppm, dump, x, y, w, h, PICTURE_COLOUR)
    if count < PICTURE_W * PICTURE_H // 2:
        return ["the picture is not on the screen: %d of its pixels" % count]
    for at, item, want, path, size in (
            ((box[0] + box[2] // 2, box[1] + box[3] // 2), 1, "Save Image", PICTURE_PATH, len(PICTURE)),
            ((link[0] + link[2] // 2, link[1] + link[3] // 2), 2, "Download Linked File", LINKED_PATH, len(OTHER))):
        since = len(guest.seen)
        menu = menu_choose(guest, R, sw, sh, at, item)
        name = path.rsplit("/", 1)[1]
        offered = menu and (menu.group(3).endswith("/picture.png") if item == 1
                            else menu.group(2).endswith("/other.html"))
        if not offered:
            failed.append("the right button did not offer %s: %s" % (want, menu.group(0) if menu else "no menu"))
            continue
        if not said(guest, since, "jetski: %s, " % want, 15):
            failed.append("%s was not chosen from the menu: %s"
                          % (want, re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said"))
            continue
        if not said(guest, since, "jetski: downloaded %s, %d bytes, into %s" % (name, size, path), 60):
            failed.append("%s did not download %s into %s: %s"
                          % (want, name, path, re.findall(r"(?:jetski|webkit): [^\r\n]*download[^\r\n]*",
                                                         guest.seen[since:])[-4:] or "nothing said"))
        if "jetski: title" in guest.seen[since:] or "jetski: could not load" in guest.seen[since:]:
            failed.append("%s loaded a page rather than downloading: %s"
                          % (want, re.findall(r"jetski: (?:title|could not load)[^\r\n]*", guest.seen[since:])[-2:]))
    if not Page.referers.get("/picture.png", "").startswith(Page.address):
        failed.append("Save Image did not ask for the picture as the page would, with the page as its "
                      "referrer: %r" % Page.referers.get("/picture.png"))
    return failed


def saved_page(guest):
    """**Save page as** (Control-S, `docs/webkit.html`): the system's Save
    window at /Home/Downloads, named after the page; Return in its name
    saves a web page, complete - WebKit's MHTML, written by the kit - and
    then the page's HTML only, chosen in the window's As row from the keys -
    Tab to it and Down, then Tab to Save and Return - and smaller than the
    MHTML; and the MHTML, typed into the address, opens again as a page."""
    failed = []

    def outcome(since, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            guest._read_available()
            m = re.search(r"jetski: (saved ([^\r\n]+?), (\d+) bytes, as (\w+)|could not save [^\r\n]*)",
                          guest.seen[since:])
            if m:
                return m
            time.sleep(0.25)
        return None

    since = len(guest.seen)
    guest.sendkey("ctrl-s")
    time.sleep(2.5)
    guest.sendkey("ret")
    got = outcome(since, 40)
    print("save: " + (got.group(0) if got else "nothing said"))
    if not got or not got.group(2) or not got.group(2).startswith("/Home/Downloads/") \
       or not got.group(2).endswith(".mhtml") or got.group(4) != "complete" or int(got.group(3)) < 200:
        return ["Control-S and Return did not save the page as one MHTML file in /Home/Downloads: %s"
                % (got.group(0) if got else "nothing said")]

    # And the HTML only, from the As row, of the same page: smaller than
    # the MHTML, which holds this and everything the page is drawn from.
    path, whole = got.group(2), int(got.group(3))
    since = len(guest.seen)
    guest.sendkey("ctrl-s")
    time.sleep(2.5)
    for k in ("tab", "down"):
        guest.sendkey(k)
        time.sleep(0.6)
    chose = said(guest, since, "panel: saving as html", 5)
    for k in ("tab", "ret"):
        guest.sendkey(k)
        time.sleep(0.6)
    got = outcome(since, 40)
    print("save: " + (got.group(0) if got else "nothing said") + ("" if chose else " (the As row said nothing)"))
    if not chose or not got or not got.group(2) or not got.group(2).endswith(".html") \
       or got.group(4) != "html" or not 100 <= int(got.group(3)) < whole:
        failed.append("the As row's \"the page's HTML only\" did not save the HTML: %s, %s, the MHTML %d bytes"
                      % ("chosen" if chose else "not chosen", got.group(0) if got else "nothing said", whole))

    # The file, opened again from the address field.
    since = len(guest.seen)
    guest.sendkey("ctrl-l")
    time.sleep(0.6)
    for c, k in zip(path, keys_for(path)):
        guest.sendkey("spc" if c == " " else k)
        time.sleep(0.02)
    guest.sendkey("ret")
    if not said(guest, since, "jetski: loaded file://", 60):
        failed.append("the saved %s did not open again: %s"
                      % (path, re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said"))
    else:
        time.sleep(1.0)
        guest._read_available()
        after = guest.seen[since:]
        loaded = re.search(r"jetski: loaded (file://[^\r\n]*)", after)
        print("save: opened again, " + loaded.group(1))
        if "could not load" in after or not loaded.group(1).endswith(".mhtml"):
            failed.append("the saved page opened as something else: %s" % loaded.group(0))
    return failed


def menued(guest, R, window, sw, sh):
    """**The menu** (`docs/webkit.html`, *The menu*): the three dots pressed
    as a hand does open every row the drawing has, those not built yet
    left out; a row pressed does what its key does - Find on the page opens
    the find bar - and Control-plus and Control-nought step the zoom."""
    failed = []
    at = re.findall(r"jetski: the menu's button at (\d+),(\d+)", guest.seen)
    if not at:
        return ["JetSki did not say where its menu's button is"]
    bx, by = window[0] + int(at[-1][0]), window[1] + int(at[-1][1])

    since = len(guest.seen)
    guest.mouse_to(*R._to_tablet(bx, by, sw, sh))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.15)
    guest.mouse_button(False)
    if not said(guest, since, "jetski: the menu at", 20):
        return ["the three dots did not open the menu: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said")]
    menu = re.search(r"jetski: the menu at (-?\d+),(-?\d+) (\d+)x(\d+): ([^\r\n]*)", guest.seen[since:])
    mx, my = int(menu.group(1)), int(menu.group(2))
    rows = dict((name, int(y)) for name, y in re.findall(r"([^;]+?) at (\d+)(?:;|$)", menu.group(5)))
    rows = dict((k.strip(), v) for k, v in rows.items())
    print("menu: " + menu.group(5))
    time.sleep(0.8)
    R.write_png(os.path.join(KEPT, "jetski-menu.png"), guest.screendump())
    want = ["New Tab", "Open File\u2026", "Save Page As\u2026", "Print\u2026", "Find\u2026",
            "Zoom: 100%", "Downloads", "History", "Page Source", "Add to Favorites", "Settings"]
    missing = [w for w in want if w not in rows]
    if missing:
        failed.append("the menu is not the drawing's: %s missing from %s" % (missing, menu.group(5)))

    if "Find\u2026" in rows:
        since = len(guest.seen)
        guest.mouse_to(*R._to_tablet(mx + 40, my + rows["Find\u2026"], sw, sh))
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        if not said(guest, since, "jetski: find bar open", 15):
            failed.append("the menu's Find on the page did not open the find bar: %s"
                          % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said"))
        guest.sendkey("esc")
        said(guest, since, "jetski: find bar closed", 10)
        time.sleep(0.5)

    # **A favorite and history**: Control-D makes the page shown a favorite -
    # a file in /Home/Favorites - and the star lights; again, and it is not.
    at = re.findall(r"jetski: the star at (\d+),(\d+) (\d+)x(\d+)", guest.seen)
    box = [window[0] + int(at[-1][0]), window[1] + int(at[-1][1]), int(at[-1][2]), int(at[-1][3])] if at else None
    before = guest.screendump()
    since = len(guest.seen)
    guest.sendkey("ctrl-d")
    made = said(guest, since, "jetski: a favorite, ", 15)
    time.sleep(1.0)
    lit = changed_in(R, before, guest.screendump(), box) if box else 0.0
    if not made or not re.search(r"jetski: a favorite, \S+ as /Home/Favorites/", guest.seen[since:]):
        failed.append("Control-D did not make the page a favorite in /Home/Favorites: %s"
                      % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said"))
    elif lit < 0.02:
        failed.append("the page was made a favorite and the star did not light: %.1f%% of it changed" % (lit * 100))
    print("favorite: star %.1f%% changed" % (lit * 100))
    since = len(guest.seen)
    guest.sendkey("ctrl-d")
    if not said(guest, since, "jetski: no longer a favorite, ", 15) \
       or not re.search(r"no longer a favorite, \S+ \(1 files\)", guest.seen[since:]):
        failed.append("Control-D again did not let the favorite go: %s"
                      % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said"))
    said_pages = re.findall(r"jetski: history (\S+), ([^\r\n]*)", guest.seen)
    pages = set(p for p, _ in said_pages)
    print("history: %d pages, %d writes" % (len(pages), len(said_pages)))
    if len(pages) < 3:
        failed.append("history kept %d pages of the run's, not every one shown: %s" % (len(pages), sorted(pages)))
    if any(p.endswith((".bin", ".zip")) for p in pages):
        failed.append("a download was kept in history as a page: %s" % sorted(pages))
    twice = [said_pages[i] for i in range(1, len(said_pages)) if said_pages[i] == said_pages[i - 1]]
    if twice:
        failed.append("history wrote the same page twice in a row: %s" % (twice[:2],))
    # A page's own titles after it finished are not written: other.html
    # says "typed k", "scrolled 120" and the rest in its title.
    restless = [t for p, t in said_pages if t.startswith(("typed ", "scrolled ", "resized "))]
    if restless:
        failed.append("history was written for a title the page changed after it finished: %s" % restless[:3])

    # The zoom from the keys, and back.
    for key, word in (("ctrl-equal", "zoom 125%"), ("ctrl-0", "zoom 100%")):
        since = len(guest.seen)
        guest.sendkey(key)
        if not said(guest, since, "jetski: " + word, 10):
            failed.append("%s did not say %s: %s" % (key, word, re.findall(r"jetski: [^\r\n]*",
                                                                      guest.seen[since:])[-3:] or "nothing said"))
    return failed


def suggested(guest, R, window, sw, sh):
    """**Suggestions under the address field** (`docs/webkit.html`, *Typing
    in the address field*; `suggest.lua`): letters typed offer the search
    first and then the pages of History they are in; Down chooses the page
    - its row drawn chosen - and Return goes there. Escape puts the list
    away, and a press on a row goes as Return does."""
    failed = []
    other = Page.address + "other.html"
    offered = re.compile(r"jetski: suggests (\d+): ([^;\r\n]*); row 2 at (\d+),(\d+)")

    def typed(word):
        since = len(guest.seen)
        guest.sendkey("ctrl-l")
        time.sleep(0.6)
        for k in keys_for(word):
            guest.sendkey(k)
            time.sleep(0.05)
        end = time.monotonic() + 15
        while time.monotonic() < end:
            guest._read_available()
            got = offered.findall(guest.seen[since:])
            if got and got[-1][1].startswith(word + " |"):
                return got[-1]
            time.sleep(0.25)
        return None

    got = typed("other")
    if not got:
        return ["\"other\" typed in the address field offered nothing: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen)[-3:] or "nothing said")]
    rows = got[1].split(" | ")
    print("suggested: " + got[1])
    if rows[0] != "other" or other not in rows[1:]:
        failed.append("\"other\" was not offered as a search first and %s after it: %s" % (other, got[1]))
    x, y = window[0] + int(got[2]), window[1] + int(got[3])
    box = [x - 120, y - 8, 240, 16]
    before = guest.screendump()
    since = len(guest.seen)
    guest.sendkey("down")
    time.sleep(0.8)
    shot = guest.screendump()
    R.write_png(os.path.join(KEPT, "jetski-suggestions.png"), shot)
    lit = changed_in(R, before, shot, box)
    print("suggested: row 2 %.1f%% changed when chosen" % (lit * 100))
    if lit < 0.2:
        failed.append("Down did not draw the second suggestion chosen: %.1f%% of it changed" % (lit * 100))
    guest.sendkey("ret")
    if not said(guest, since, "jetski: suggestion taken: " + other, 10) \
       or not said(guest, since, "jetski: loaded " + other, 30):
        failed.append("Down and Return did not go to %s: %s"
                      % (other, re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said"))

    # Escape puts it away; typed again, a press on the row goes there.
    got = typed("other")
    since = len(guest.seen)
    guest.sendkey("esc")
    if not said(guest, since, "jetski: suggests none", 10):
        failed.append("Escape did not put the suggestions away")
    guest.sendkey("backspace")
    if not said(guest, since, "jetski: suggests 2", 10) and not offered.search(guest.seen[since:]):
        failed.append("a letter taken back did not offer again")
    got = offered.findall(guest.seen[since:])
    if got:
        since = len(guest.seen)
        x, y = window[0] + int(got[-1][2]), window[1] + int(got[-1][3])
        guest.mouse_to(*R._to_tablet(x, y, sw, sh))
        time.sleep(0.4)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        if not said(guest, since, "jetski: suggestion taken: ", 10):
            failed.append("a press on a suggestion did not take it: %s"
                          % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said"))
        said(guest, since, "jetski: loaded ", 30)
    return failed


def never_waited(guest):
    """No paint into the window waited for the web process (`testing.md`
    18.860, patch 0046): painting a page with no picture yet forced one and
    waited up to half a second for it, the window frozen - 501-505 ms,
    several times a run, before."""
    worst = [float(m) for m in re.findall(r"drawn into the window [0-9.]+ ms, most ([0-9.]+)", guest.seen)]
    if not worst:
        return ["the kit said nothing of drawing pages into the window"]
    if max(worst) >= 400:
        return ["a page drawn into the window waited for its web process: %.1f ms at worst" % max(worst)]
    return []


# **A page from the disk** (`roadmap.md`, *HTML files from the disk*): an
# HTML file in /Home, and a script beside it that the page names by a
# relative address - so what loads is the file and its folder, not only
# the one file. The script sets the title; the title is what is checked.
LOCAL_HTML = (b"<!doctype html><html><head><title>Not yet</title>"
              b"<script src=\"local.js\" onerror=\"document.title='The script beside it failed'\"></script></head>"
              b"<body><h1>From the disk</h1></body></html>\n")
LOCAL_JS = b"document.title = 'From the disk, with its script';\n"
LOCAL_TITLE = "From the disk, with its script"
CHOSEN_HTML = b"<!doctype html><html><head><title>Chosen in the Open window</title></head><body>Chosen</body></html>\n"
DROPPED_HTML = b"<!doctype html><html><head><title>Dropped on the window</title></head><body>Dropped</body></html>\n"


def keys_for(text):
    """QEMU's names for the keys that type `text`: a capital is Shift and
    its letter."""
    return [("shift-" + c.lower()) if c.isupper() else QEMU_KEYS.get(c, c) for c in text]


def from_disk(guest, R, window, sw, sh):
    """An address `file:` - an HTML file in /Home, typed into a new tab -
    loads, with the script beside it."""
    since = len(guest.seen)
    guest.sendkey("ctrl-t")
    deadline = time.time() + 20
    while not re.search(r"jetski: tab (\d+) of \1\b", guest.seen[since:]):
        if time.time() > deadline:
            return ["Control-T opened no tab for a file"]
        time.sleep(0.2)
    time.sleep(0.5)
    since = len(guest.seen)
    # A path, as a person types one: JetSki makes it `file:`.
    for key in keys_for("/Home/Pages/local.html\n"):
        guest.sendkey(key)
    # JetSki may not read there yet: the Open window comes up in that folder,
    # and the third web page in it is this one.
    if not said(guest, since, "jetski: asking for /Home/Pages/local.html", 20) \
            or not said(guest, since, "panel: open at ", 20):
        return ["the path of a file JetSki may not read did not bring up the Open window: %s"
                % (re.findall(r"(?:jetski|panel): [^\r\n]*", guest.seen[since:])[-4:] or "nothing said")]
    time.sleep(1.0)
    for key in ("down", "down", "ret"):
        guest.sendkey(key)
        time.sleep(0.3)
    if not said(guest, since, "jetski: title " + LOCAL_TITLE, 30):
        return ["a file from /Home did not load with its script: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-4:] or "nothing said")]
    failed = []
    # Control-O: the Open window, in the folder of the page shown, where
    # `a-chosen.html` is the first web page and is selected; Return opens it.
    since = len(guest.seen)
    guest.sendkey("ctrl-o")
    time.sleep(2.0)
    guest.sendkey("ret")
    if not said(guest, since, "jetski: title Chosen in the Open window", 30):
        failed.append("Control-O and Return did not open the web page the Open window chose: %s"
                      % (re.findall(r"(?:jetski|panel): [^\r\n]*", guest.seen[since:])[-4:]
                         or "nothing said"))
    # A file dropped on the window, as Tracker drops one: by the window
    # manager's own drop, which the test's key hands it (`HOOK`).
    since = len(guest.seen)
    guest.sendkey("ctrl-alt-d")
    if not said(guest, since, "jetski: title Dropped on the window", 30):
        failed.append("a web page dropped on the window did not open: %s"
                      % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-4:]
                         or "nothing said"))
    return failed


def documentation(guest):
    """The one door to JetSki (`weblink.lua`) and the documentation as files
    (17 November 2026, the old browser removed): the IDE's tutorial, handed
    as a path in /Kosmos/Documentation by the test's key as the IDE's F1
    hands it, opens in a new tab with its title."""
    since = len(guest.seen)
    guest.sendkey("ctrl-alt-b")
    if not said(guest, since, "jetski: opened for another program: "
                "/Kosmos/Documentation/ide/index.html", 20):
        return ["an address written to /Running/JetSki/open did not open a tab: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-4:] or "nothing said")]
    if not said(guest, since, "jetski: title Kosmos IDE tutorial", 30):
        return ["the IDE's tutorial, a file in /Kosmos/Documentation, did not load: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-4:] or "nothing said")]
    # Whole before the downloads start: one asked of a page that is still
    # loading can be lost (`roadmap.md`, JetSki).
    said(guest, since, "jetski: loaded file:///Kosmos/Documentation/ide/index.html", 30)
    return []


# **Downloads** (`docs/webkit.html`, *Downloads*): bytes a page cannot
# show, or its server calls an attachment, are not a page - WebKit's network
# process writes them into /Home/Downloads, under the name the server
# suggested, made unique, and the page stays where it was.
DOWNLOAD_NAME = "kosmos-test.bin"
DOWNLOAD = bytes((i * 7 + i // 251) % 256 for i in range(300000))
DOWNLOADED = ["/Home/Downloads/kosmos-test.bin", "/Home/Downloads/kosmos-test (2).bin",
              "/Home/Downloads/archive.zip"]


def changed_in(R, before, after, box):
    """How much of `box` (x, y, w, h) differs between two screendumps."""
    sw, sh, a = R.parse_ppm(before)
    _, _, b = R.parse_ppm(after)
    x, y, w, h = box
    differ = total = 0
    for row in range(max(0, y), min(sh, y + h), 2):
        for col in range(max(0, x), min(sw, x + w), 2):
            i = (row * sw + col) * 3
            total += 1
            if a[i:i + 3] != b[i:i + 3]:
                differ += 1
    return differ / total if total else 0.0


def downloaded(guest, R):
    """An attachment downloaded twice - the second made `(2)` - and a zip,
    each said with its path; the page shown stays, and Control-Shift-J shows the
    three - five, with Save Image's and Download Linked File's from before.
    Their bytes are checked on the disk after (`downloads_kept`)."""
    failed = []
    for key, path in (("ctrl-alt-y", DOWNLOADED[0]), ("ctrl-alt-y", DOWNLOADED[1]), ("ctrl-alt-u", DOWNLOADED[2])):
        since = len(guest.seen)
        guest.sendkey(key)
        name = path.rsplit("/", 1)[1]
        if not said(guest, since, "jetski: downloaded %s, %d bytes, into %s" % (name, len(DOWNLOAD), path), 60):
            return failed + ["%s was not downloaded into %s: %s"
                             % (name, path, re.findall(r"(?:jetski|webkit): [^\r\n]*download[^\r\n]*",
                                                      guest.seen[since:])[-4:] or "nothing said")]
        if "jetski: could not load" in guest.seen[since:]:
            failed.append("a download was said to be a page that could not load")
    since = len(guest.seen)
    before = guest.screendump()
    guest.sendkey("ctrl-shift-j")
    if not said(guest, since, "jetski: the downloads shown, 5", 20):
        failed.append("Control-Shift-J did not show the five downloads: %s"
                      % (re.findall(r"jetski: the downloads[^\r\n]*", guest.seen[since:]) or "nothing said"))
    else:
        # And drawn: 0.11.462's said so and painted nothing (18.864).
        time.sleep(1.5)
        at = re.search(r"jetski: the downloads shown, 5, at (\d+),(\d+) (\d+)x(\d+)", guest.seen[since:])
        part = changed_in(R, before, guest.screendump(), [int(v) for v in at.groups()]) if at else 0.0
        if part < 0.5:
            failed.append("the downloads panel was said shown and %.0f%% of it is on the screen" % (part * 100))
    guest.sendkey("ctrl-shift-j")
    return failed


def downloads_kept():
    """The downloads' bytes on the disk, as the server sent them."""
    failed = []
    for path, sent in [(each, DOWNLOAD) for each in DOWNLOADED] + [(PICTURE_PATH, PICTURE), (LINKED_PATH, OTHER)]:
        kept = os.path.join(WORK, "downloaded")
        if os.path.exists(kept):
            os.remove(kept)
        subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "get", HOME_DISK, path, kept],
                       capture_output=True, cwd=ROOT)
        if not os.path.exists(kept):
            failed.append("%s is not on the disk" % path)
            continue
        with open(kept, "rb") as f:
            got = f.read()
        if got != sent:
            failed.append("%s holds %d bytes, not the %d the server sent%s"
                          % (path, len(got), len(sent), "" if len(got) != len(sent) else ", different ones"))
    return failed


# **Only the page's changes** (`testing.md` 18.856): a block that changes
# colour three times and stays, then a square far from it that blinks for
# nine seconds. JetSki draws each change into the window's buffer it draws
# into, and only that - so every buffer has to have been given the block's
# last colour, or the one before it is there on every other blink. The
# window manager composes only what a commit names, so each picture is
# taken after the whole window is composed again (Control-G, `HOOK`).
CHANGES_FINAL = (0x5a, 0x13, 0x7c)
CHANGES = b"""<!doctype html>
<html><head><title>Changes</title><style>
body { margin: 0; background: #ffffff; }
#a { position: absolute; left: 40px; top: 40px; width: 200px; height: 100px; background: rgb(200, 30, 30); }
#b { position: absolute; left: 600px; top: 300px; width: 40px; height: 40px; background: #000000; }
</style></head><body><div id="a"></div><div id="b"></div><script>
var colours = ["rgb(30, 30, 200)", "rgb(200, 200, 30)", "rgb(90, 19, 124)"], i = 0;
var t = setInterval(function () {
    document.getElementById("a").style.background = colours[i++];
    if (i < colours.length) return;
    clearInterval(t);
    var n = 0, u = setInterval(function () {
        document.getElementById("b").style.background = n % 2 ? "#000000" : "#888888";
        if (++n == 60) { clearInterval(u); document.title = "Changes done"; }
    }, 150);
}, 300);
document.title = "Changes begun";
</script></body></html>
"""



# **Sticky boxes in a grid** (`testing.md` 18.859, patch 0045): a header and
# a sidebar held at the top as the page scrolls under them, inside a grid as
# Wikipedia's are, one grid inside another. WebKit laid every sticky box out
# again on each scroll, and its blocks with it, so a grid repainted its items
# whole - the whole view, on every turn of the wheel. Without compositing a sticky box's
# offset comes from the scroll as its layer is placed, so it is left out of
# that layout: the boxes must still be where they were after the page has
# scrolled under them, and a scroll must not dirty the page's column.
# `KOSMOS_JETSKI_BREAK=unstuck` serves them `position: relative`, which
# scrolls them away; `relaid` lays the grid out again on every scroll from
# the page's own script, which dirties the column.
STUCK_HEAD = (0x14, 0x8a, 0x3c)
STUCK_SIDE = (0x8c, 0x2a, 0x1e)
STUCK = (b"""<!doctype html>
<html><head><title>Stuck</title><style>
body { margin: 0; background: #ffffff; }
#grid { display: grid; grid-template-columns: 220px 1fr; }
#head { grid-column: 1 / 3; position: STICKY; top: 0; height: 40px; background: rgb(20, 138, 60); z-index: 1; }
#side { position: STICKY; top: 40px; height: 260px; background: rgb(140, 42, 30); }
#main { display: grid; grid-template-columns: 1fr 160px; }
#text { position: relative; }
#tools { position: STICKY; top: 40px; height: 200px; background: rgb(40, 60, 150); }
#text div { height: 180px; margin: 10px; background: #e8e8f0; }
#text div:nth-child(2n) { background: #d0d8e0; }
</style></head><body><div id="grid"><div id="head"></div><div><div id="side"></div></div>
<div id="main"><div id="text">""" + b"<div></div>" * 40 + b"""</div><div><div id="tools"></div></div></div></div><script>
window.addEventListener("scroll", function () {
    RELAID
    if (window.scrollY > 0) document.title = "Stuck " + window.scrollY;
});
document.title = "Stuck begun";
</script></body></html>
""").replace(b"STICKY", b"relative" if BROKEN == "unstuck" else b"sticky").replace(
    b"RELAID", b"var g = document.getElementById('grid'); g.style.paddingBottom = "
               b"(g.style.paddingBottom == '1px' ? '0px' : '1px');" if BROKEN == "relaid" else b"")


def stuck(guest, R, window, sw, sh):
    """Sticky boxes inside a grid stay where they were as the page scrolls
    under them, and a scroll dirties only what it should."""
    x, y, w, h = window
    since = len(guest.seen)
    guest.sendkey("ctrl-t")
    deadline = time.time() + 20
    while not re.search(r"jetski: tab (\d+) of \1\b", guest.seen[since:]):
        if time.time() > deadline:
            return ["Control-T opened no tab for the page with sticky boxes"]
        time.sleep(0.2)
    time.sleep(0.5)
    since = len(guest.seen)
    for key in keys_for(Page.address + "stuck.html\n"):
        guest.sendkey(key)
    if not said(guest, since, "jetski: title Stuck begun", 30):
        return ["the page with sticky boxes did not load: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-4:] or "nothing said")]
    time.sleep(1.0)

    def boxes():
        mark = len(guest.seen)
        guest.sendkey("ctrl-alt-g")
        said(guest, mark, "jetski: test composed again", 10)
        time.sleep(0.3)
        shot = guest.screendump()
        return (shot, block_at(R.parse_ppm, shot, x, y, w, h, STUCK_HEAD),
                block_at(R.parse_ppm, shot, x, y, w, h, STUCK_SIDE))

    _, head0, side0 = boxes()
    if head0[0] < 4000 or side0[0] < 4000:
        return ["the sticky boxes were not on the screen before the page scrolled: header %s, sidebar %s"
                % (head0, side0)]
    mark = len(guest.seen)
    guest.mouse_to(*R._to_tablet(side0[1][0] + side0[1][2] + 200, side0[1][1] + 200, sw, sh))
    time.sleep(0.3)
    for _ in range(4):
        guest.mouse_button(True, "wheel-down")
        time.sleep(0.05)
        guest.mouse_button(False, "wheel-down")
        time.sleep(0.3)
    if not said(guest, mark, "jetski: title Stuck ", 30):
        return ["the wheel was turned over the page with sticky boxes and it did not scroll"]
    time.sleep(1.5)
    failed = []
    shot, head1, side1 = boxes()
    # Where each is, and whole there: the pointer may cover a few pixels.
    def held(before, after):
        (_, (_, _, bw, bh)) = before
        return after[1] == before[1] and after[0] >= 0.95 * bw * bh
    if not held(head0, head1) or not held(side0, side1):
        R.write_png(os.path.join(KEPT, "jetski-stuck.png"), shot)
        failed.append("the sticky boxes moved as the page scrolled under them: header %s then %s, "
                      "sidebar %s then %s" % (head0, head1, side0, side1))

    # What the first scrolled frames dirtied, as the web process says it
    # (patch 0042): a strip, the boxes and the scrollbar, never most of
    # the view - which is what a grid laid out again gives.
    dirtied = []
    for b in re.finditer(r"webkit: scrolled by -?\d+,-?\d+, bounds -?\d+,-?\d+ (\d+)x(\d+)[^,]*, "
                         r"\d+ rectangles:((?: -?\d+,-?\d+ \d+x\d+)+)", guest.seen[mark:]):
        area = sum(int(rw) * int(rh) for rw, rh in re.findall(r" -?\d+,-?\d+ (\d+)x(\d+)", b.group(3)))
        dirtied.append(round(area / (int(b.group(1)) * int(b.group(2))), 2))
    if not dirtied:
        failed.append("the web process said nothing of what its scrolled frames dirtied")
    elif max(dirtied) > 0.6:
        failed.append("a scroll past sticky boxes dirtied most of the view: %s of it" % dirtied)
    return failed

def changes(guest, R, window, sw, sh):
    """A page whose picture changes in a corner: shown from WebKit's own two
    buffers as an inset over the window (`webkit.md` *Fast* 1c), a change
    at a time, and never a stale corner - the buffer behind catching up
    with what the other changed."""
    x, y, w, h = window
    since = len(guest.seen)
    guest.sendkey("ctrl-t")
    deadline = time.time() + 20
    while not re.search(r"jetski: tab (\d+) of \1\b", guest.seen[since:]):
        if time.time() > deadline:
            return ["Control-T opened no tab for the page that changes"]
        time.sleep(0.2)
    time.sleep(0.5)
    since = len(guest.seen)
    for key in keys_for(Page.address + "changes.html\n"):
        guest.sendkey(key)
    if not said(guest, since, "jetski: title Changes begun", 30):
        return ["the page that changes did not load: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-4:] or "nothing said")]
    time.sleep(2.0)                     # the block's colours, all three
    failed, stale = [], []
    for n in range(6):
        mark = len(guest.seen)
        guest.sendkey("ctrl-alt-g")
        said(guest, mark, "jetski: test composed again", 10)
        time.sleep(0.3)
        shot = guest.screendump()
        count, _ = block_at(R.parse_ppm, shot, x, y, w, h, CHANGES_FINAL)
        if count < 18000:
            stale.append(count)
            R.write_png(os.path.join(KEPT, "jetski-changes.png"), shot)
        time.sleep(0.4)
    if stale:
        failed.append("the block's last colour was not on the screen while the square blinked: "
                      "%d of 6 pictures had %s of its 20000 pixels" % (len(stale), stale))
    said(guest, since, "jetski: title Changes done", 30)
    time.sleep(1.5)                     # the second's frames, said
    parts = [int(n) for n in re.findall(r"jetski: frames of the page's changes only (\d+)",
                                        guest.seen[since:])]
    if not any(parts):
        failed.append("no frame drew only the page's changes: %s"
                      % (re.findall(r"jetski: frames[^\r\n]*", guest.seen[since:])[-3:]
                         or "nothing said"))
    insets = [int(n) for n in re.findall(r"jetski: the page shown as an inset (\d+) times",
                                         guest.seen[since:])]
    if not any(insets):
        failed.append("the page was never shown as an inset: %s"
                      % (re.findall(r"jetski: (?:the page|frames)[^\r\n]*", guest.seen[since:])[-3:]
                         or "nothing said"))
    woken = [int(n) for n in re.findall(r"jetski: woken by WebKit (\d+) times",
                                        guest.seen[since:])]
    if not any(woken):
        failed.append("JetSki was never woken by WebKit, only by its poll's tick: %s"
                      % (re.findall(r"jetski: (?:woken|no code)[^\r\n]*", guest.seen[since:])[-3:]
                         or "nothing said"))
    return failed


def inspected(guest, R, window, sw, sh):
    """Web Inspector (`docs/webkit.html`, *Developer mode*): Control-Alt-I
    docks it against the page's right edge - WebKit's own front end, from
    `/Kosmos/Apps/JetSki/Inspector`, in a page of its own - the page laid out
    narrower for it, and the same key puts it away."""
    x, y, w, h = window
    width = re.findall(r"jetski: resized to (\d+)x(\d+)", guest.seen)
    width = int(width[-1][0]) if width else w
    since = len(guest.seen)
    guest.sendkey("ctrl-alt-i")
    if not said(guest, since, "jetski: Web Inspector docked, the page", 60):
        return ["Control-Alt-I docked no Web Inspector: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-4:] or "nothing said")]
    failed = []
    if not re.search(r"webkit: view \d+'s inspector docked", guest.seen[since:]):
        failed.append("WebKit made no inspector's view for the tab")
    page = int(re.findall(r"jetski: Web Inspector docked, the page (\d+) wide",
                          guest.seen[since:])[-1])
    split = min(548, width // 2)
    if page != width - split:
        failed.append("the page is %d wide beside the inspector, not %d" % (page, width - split))
    # The front end, painted: its toolbar and tabs, many colours, where the
    # page's right half was white with a line of text.
    time.sleep(INSPECTOR_WAIT)
    shot = guest.screendump()
    R.write_png(os.path.join(KEPT, "jetski-inspector.png"), shot)
    colours = inspector_colours(R, shot, x + page + 1, y + 76, split - 1, 120)
    if colours < INSPECTOR_COLOURS:
        failed.append("the inspector's half has %d colours in its top 120 rows: nothing of "
                      "Web Inspector drawn" % colours)
    since = len(guest.seen)
    guest.sendkey("ctrl-alt-i")
    if not said(guest, since, "jetski: Web Inspector away, the page %d wide" % width, 30):
        failed.append("Control-Alt-I again did not put Web Inspector away: %s"
                      % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-4:] or "nothing said"))
    return failed


# How long the front end has to arrive and draw - 254 files, 8.7 MB of
# script and style, under TCG - and how many colours its toolbar and tabs
# make at the least, measured where the page's own half has two or three.
INSPECTOR_WAIT = 20
INSPECTOR_COLOURS = 12


def inspector_colours(R, shot, x, y, w, h):
    sw, sh, pixels = R.parse_ppm(shot)
    seen = set()
    for row in range(max(0, y), min(sh, y + h)):
        for col in range(max(0, x), min(sw, x + w), 2):
            at = (row * sw + col) * 3
            seen.add(pixels[at:at + 3])
    return len(seen)


def stopped(guest, R, window, sw, sh):
    """A tab whose page stopped (`docs/webkit.html`): its web process ended
    - by the test's own key, which `sys.kill`s the shown tab's (`HOOK`) -
    and JetSki collects it, says so with what Nebula recorded, and draws the
    stopped page in the page's place."""
    since = len(guest.seen)
    guest.sendkey("ctrl-alt-k")
    if not said(guest, since, "jetski: the page's process ended", 30):
        return ["a tab's web process was ended and JetSki did not say so: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said")]
    after = guest.seen[since:]
    ended = re.search(r"jetski: test ends process (\d+)", after)
    failed = []
    if not ended or ended.group(1) == "0":
        return ["the shown tab had no web process to end: %s" % (ended and ended.group(0))]
    pid = ended.group(1)
    # The function an address is in, by the Debug Kit, from the image's
    # own symbols in /Home and demangled (`docs/debug.md`).
    if not said(guest, since, "jetski: test names %s + 0x4" % NAMED[1], 10):
        failed.append("the Debug Kit did not name %#x as %s + 0x4: %s"
                      % (NAMED[0], NAMED[1],
                         re.findall(r"jetski: (?:test names|no function)[^\r\n]*",
                                    guest.seen[since:]) or "nothing said"))
    # Collected: the zombie gone from Nebula's table, and its death known.
    if not said(guest, since, "webkit: process %s ended, code" % pid, 10):
        failed.append("JetSki never collected its ended web process %s" % pid)
    if not said(guest, since, "jetski: process   web, %s" % pid, 10) \
       or not said(guest, since, "jetski: ended     with code", 10):
        failed.append("the stopped page does not say which process ended or how: %s"
                      % re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-6:])
    time.sleep(1.5)                     # the stopped page, painted and composed
    shot = guest.screendump()
    R.write_png(os.path.join(KEPT, "jetski-stopped.png"), shot)
    x, y, w, h = window
    count, _ = block_at(R.parse_ppm, shot, x, y, w, h, FIELD)
    if count >= 200:
        failed.append("the page that stopped is still drawn: %d of its field's pixels" % count)
    return failed


# **The test's keys** (`stopped`): Control-K ends the shown tab's web
# process, as a fault would have, by JetSki's own right over its children.
# (`changes`) Control-G has the window manager compose the whole window
# again from the buffer it shows - a move to where it is, which JetSki is
# not told of - so a buffer's stale corner reaches the screen.
# Only in the suite's copy of `jetski.lua`.
HOOK = ("local t do local hk, hm = keys.parts(c) if hm == (keys.CTRL | keys.ALT) then "
        "t = ({ [100] = 4, [121] = 25, [117] = 21, [101] = 5, [98] = 2, [103] = 7, [107] = 11 })[hk | 32] end end "
        "if t == 4 then return win:on_drop(\"files\", \"/Home/Pages/dropped.html\\n\") end "
        "if t == 25 then web.load(\"ADDRESS_ATfile.bin\") return true end "
        "if t == 21 then web.load(\"ADDRESS_ATarchive.zip\") return true end "
        "if t == 5 then close_tab(web.shown_id()) print(\"jetski: test closed the tab\") return true end "
        "if t == 2 then use(\"/Kosmos/Libraries/weblink.lua\").open("
        "\"/Kosmos/Documentation/ide/index.html\") return true end "
        "if t == 7 then fs.send(\"/Running/wm\", { type = \"move\", window = win.handle, quiet = true }) "
        "print(\"jetski: test composed again\") return false end "
        "if t == 11 then web.tabs(tabs) for _, t in ipairs(tabs) do if t.shown then "
        "print(\"jetski: test ends process \" .. t.pid) sys.kill(t.pid) end end "
        "print(\"jetski: test names \" .. tostring(STOP.look_up(NAMED_AT))) "
        "return true end\n")


def named_function(built):
    """A function of WebKit's in the image, its address and its name as
    binutils demangles it - one with a size, in a class, and no template,
    so libc++abi's demangler and `nm -C` spell it alike. The test's key
    asks the Debug Kit to name an address inside it (`docs/debug.md`): a
    page the test ends was killed rather than faulted, so it has no
    instruction of its own to name."""
    out = subprocess.run([("x86_64-elf-" if "x86_64" in IMAGE else "aarch64-elf-") + "nm",
                          "-S", "-C", "--defined-only", built],
                         check=True, capture_output=True, text=True).stdout
    for line in out.splitlines():
        got = re.match(r"([0-9a-f]+) ([0-9a-f]+) T (WebKit::WebPageProxy::\w+\([^<>]*\))$", line)
        if got and int(got.group(2), 16) > 8:
            return int(got.group(1), 16) + 4, got.group(3)
    raise SystemExit("run_jetski: no WebKit::WebPageProxy function in %s to name" % built)


# A character as QEMU's `sendkey` names its key.
QEMU_KEYS = {":": "shift-semicolon", "/": "slash", ".": "dot", "-": "minus", "\n": "ret"}


def settings(guest, R, window, sw, sh):
    """JetSki's Settings (`roadmap.md`, S1): Control-comma opens it in a tab
    of its own; JavaScript switched off there, a page's script does not
    run - its title stays the page's own - and switched on, it runs again.
    The setting is kept in JetSki's file, checked after the run."""
    x, y, _, _ = window

    def opened():
        since = len(guest.seen)
        guest.sendkey("ctrl-comma")
        if not said(guest, since, "jetski: settings opened", 20) \
           or not said(guest, since, "jetski: settings, ", 5):
            return None
        time.sleep(0.5)
        m = re.search(r"jetski: settings, \d+ columns, javascript (\d+),(\d+)", guest.seen[since:])
        return (int(m.group(1)), int(m.group(2))) if m else None

    def switched(at, want):
        since = len(guest.seen)
        guest.mouse_to(*R._to_tablet(x + at[0], y + at[1], sw, sh))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)
        return said(guest, since, "jetski: set javascript " + want, 10)

    def loaded(title):
        since = len(guest.seen)
        guest.sendkey("ctrl-l")
        time.sleep(0.3)
        for key in [QEMU_KEYS.get(c, c) for c in Page.address + "scripted.html\n"]:
            guest.sendkey(key)
        if not said(guest, since, "jetski: loaded " + Page.address + "scripted.html", 30):
            return False
        time.sleep(2)                   # a script that would rename it, run
        titles = re.findall(r"jetski: title ([^\r\n]*)", guest.seen[since:])
        return titles[-1:] == [title]

    at = opened()
    if not at:
        return ["Control-comma did not open Settings: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen)[-3:])]
    shot = guest.screendump()
    R.write_png(os.path.join(KEPT, "jetski-settings.png"), shot)
    if not switched(at, "false"):
        return ["Settings' JavaScript switch was clicked and nothing was set"]
    if not loaded("Without its script"):
        return ["with JavaScript off a page's script still ran, or the page did not load: %s"
                % (re.findall(r"jetski: title [^\r\n]*", guest.seen)[-2:])]
    at = opened()
    if not at or not switched(at, "true"):
        return ["Settings did not open again, or JavaScript did not switch back on"]
    if not loaded("With its script"):
        return ["with JavaScript on again a page's script did not run: %s"
                % (re.findall(r"jetski: title [^\r\n]*", guest.seen)[-2:])]
    return []


def tabbed(guest, R, window, sw, sh):
    """Tabs (`docs/webkit.html`): Control-T opens one and an address typed
    loads in it, Super-1 goes back to the first, its close closes it, and a
    link to a new window - `target=_blank` - opens in a tab of its own."""
    def step(keys, want, seconds=20):
        since = len(guest.seen)
        for key in keys:
            guest.sendkey(key)
        return said(guest, since, want, seconds)

    if not step(["ctrl-t"], "jetski: tab 2 of 2"):
        return ["Control-T opened no tab: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen)[-2:])]
    time.sleep(0.5)
    typed = [QEMU_KEYS.get(c, c) for c in Page.address + "\n"]
    if not step(typed, "jetski: title " + TITLE, 30):
        return ["an address typed into a new tab did not load there: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen)[-3:])]
    if not step(["meta_l-1"], "jetski: tab 1 of 2"):
        return ["Super-1 did not go back to the first tab"]
    # Its close, at the shown tab's right end: the first tab, at the
    # strip's left, as wide as a tab is (`TAB_W` in `jetski.lua`).
    x, y, w, h = window
    since = len(guest.seen)
    guest.mouse_to(*R._to_tablet(x + 8 + 210 - 17, y + 6 + 16, sw, sh))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.15)
    guest.mouse_button(False)
    if not said(guest, since, "jetski: tab 1 of 1", 20):
        return ["the shown tab's close did not close it"]

    time.sleep(1.5)                     # the tab left, painted and composed
    shot = guest.screendump()
    count, link = block_at(R.parse_ppm, shot, x, y, w - 300, h - 100, BLANK)
    if count < 200:
        R.write_png(os.path.join(KEPT, "jetski-tabs.png"), shot)
        return ["the tab left after the close is not the first page: its link to a new tab "
                "is not on the screen (%d of its pixels)" % count]
    since = len(guest.seen)
    cx, cy = link[0] + link[2] // 2, link[1] + link[3] // 2
    guest.mouse_to(*R._to_tablet(cx, cy, sw, sh))
    time.sleep(0.3)
    guest.mouse_button(True)
    time.sleep(0.15)
    guest.mouse_button(False)
    if not said(guest, since, "jetski: a page opened a tab", 20) \
       or not said(guest, since, "jetski: tab 2 of 2", 5) \
       or not said(guest, since, "jetski: title " + SECOND, 30):
        return ["a link to a new window did not open a tab of its own: %s"
                % (re.findall(r"jetski: [^\r\n]*", guest.seen[since:])[-3:] or "nothing said")]
    time.sleep(1.5)
    R.write_png(os.path.join(KEPT, "jetski-tabs.png"), guest.screendump())
    return []


def resized(guest, R, window, mark, sw, sh):
    """The grip, the window's bottom right corner, dragged 300 left and 100
    up: the window manager resizes the frame, JetSki lays itself out again
    and tells WebKit, and the page's `resize` event says its new size."""
    x, y, w, h = window
    since = len(guest.seen)
    gx, gy = x + w - 6, y + h - 6
    guest.mouse_to(*R._to_tablet(gx, gy, sw, sh))
    time.sleep(0.4)
    guest.mouse_button(True)
    time.sleep(0.3)
    for step in range(1, 6):
        guest.mouse_to(*R._to_tablet(gx - 60 * step, gy - 20 * step, sw, sh))
        time.sleep(0.15)
    guest.mouse_button(False)
    time.sleep(0.4)
    guest.mouse_to(*R._to_tablet(sw - 30, sh - 30, sw, sh))
    if not said(guest, since, "jetski: resized to ", 30):
        return ["the grip was dragged and JetSki was not resized: %s"
                % (re.findall(r"(?:wm|jetski): [^\r\n]*", guest.seen[since:])[-3:] or "nothing said")]
    if not said(guest, since, "jetski: title resized ", 30):
        return ["JetSki was resized and the page was not told"]
    got = re.findall(r"jetski: resized to (\d+)x(\d+)", guest.seen[since:])[-1]
    page = re.findall(r"jetski: title resized (\d+)x(\d+)", guest.seen[since:])[-1]
    if int(got[0]) != w - 300 or int(page[0]) != int(got[0]):
        return ["the grip dragged 300 left made the window %sx%s and the page %sx%s, not %d wide"
                % (got + page + (w - 300,))]
    return []


def itself():
    """What the page said of the browser it is in: what every browser says."""
    if Page.report is None:
        return ["the page never said what it sees of the browser"]
    said = {k: v[0] for k, v in Page.report.items()}
    failed = []
    if said.get("platform") != PLATFORM:
        failed.append("navigator.platform is \"%s\", not \"%s\"" % (said.get("platform"), PLATFORM))
    if said.get("outer") != "%dx%d" % WINDOW:
        failed.append("the window's outer size is %s, not %dx%d" % ((said.get("outer"),) + WINDOW))
    picture = said.get("canvas", "")
    if not picture.startswith("data:image/png;base64,") or len(picture) < 80:
        failed.append("a canvas drawn on encodes as \"%s\", not a PNG" % picture[:40])
    return failed


def make_film():
    """Six seconds of FILM_COLOUR, VP9 in WebM, or None without FFmpeg."""
    out = os.path.join(WORK, "film.webm")
    made = subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
         "color=c=0x%02x%02x%02x:size=%dx%d:rate=25:duration=6" % (FILM_COLOUR + FILM_SIZE),
         "-c:v", "libvpx-vp9", "-pix_fmt", "yuv420p", "-b:v", "200k", out],
        capture_output=True)
    return out if made.returncode == 0 and os.path.exists(out) else None


def make_appended():
    """The MediaSource's film: six seconds of APPENDED_COLOUR, its picture
    VP9 and its sound Opus, each in a WebM of its own; or None."""
    picture = os.path.join(WORK, "appended-picture.webm")
    sound = os.path.join(WORK, "appended-sound.webm")
    made = subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
         "color=c=0x%02x%02x%02x:size=%dx%d:rate=25:duration=6" % (APPENDED_COLOUR + FILM_SIZE),
         "-c:v", "libvpx-vp9", "-pix_fmt", "yuv420p", "-b:v", "200k", "-g", "25", picture],
        capture_output=True)
    tone = ("anullsrc=r=48000:cl=mono:d=6" if BROKEN == "silent"
            else "sine=frequency=%d:sample_rate=48000:duration=6" % TONE)
    heard = subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
         tone, "-c:a", "libopus", sound],
        capture_output=True)
    if made.returncode or heard.returncode or not os.path.exists(picture) or not os.path.exists(sound):
        return None
    return (picture, sound)


TONE = 440
HEARD = os.path.join(WORK, "heard.wav")


def sound():
    """The appended film's tone, in what the machine's sound card played."""
    if "x86_64" not in IMAGE:
        return []                       # its machine is given no sound card

    if not os.path.exists(HEARD):
        return ["the machine's sound card wrote nothing"]
    with open(HEARD, "rb") as f:
        data = f.read()
    at = data.find(b"fmt ")
    if at < 0 or data.find(b"data") < 0:
        return ["the sound card's WAV has no format or no data"]
    channels, rate = struct.unpack("<HI", data[at + 10:at + 16])
    pcm = data[data.find(b"data") + 8:]
    n = len(pcm) // 2
    left = struct.unpack("<%dh" % n, pcm[:n * 2])[::max(1, channels)]
    # Loud stretches, a tenth of a second at a time, and the tone's pitch
    # from the zero crossings in them.
    step = rate // 10
    loud, crossings = 0, 0
    for start in range(0, len(left) - step, step):
        block = left[start:start + step]
        if math.sqrt(sum(v * v for v in block[::8]) / len(block[::8])) < 1000:
            continue
        loud += 1
        crossings += sum(1 for a, b in zip(block, block[1:]) if (a < 0) != (b < 0))
    seconds = loud / 10
    if seconds < 4:
        return ["the appended film's tone was heard for %.1f s of its 6" % seconds]
    pitch = crossings / 2 / seconds
    if abs(pitch - TONE) > 20:
        return ["what was heard is %.0f Hz, not the film's %d" % (pitch, TONE)]
    return []


def near(parse_ppm, data, x, y, w, h, colour, slack=12):
    """How many pixels in the window are within `slack` of `colour`."""
    sw, sh, rgb = parse_ppm(data)
    count = 0
    for row in range(max(0, y), min(y + h, sh)):
        line = rgb[row * sw * 3:(row + 1) * sw * 3]
        for col in range(max(0, x), min(x + w, sw)):
            r, g, b = line[col * 3:col * 3 + 3]
            if abs(r - colour[0]) <= slack and abs(g - colour[1]) <= slack \
                    and abs(b - colour[2]) <= slack:
                count += 1
    return count


def film(R, picture, window):
    """The second page's film: playing, its size, and its colour on the screen."""
    if FILM is None:
        return ["this Mac's FFmpeg made no film (libvpx-vp9)"]
    failed = []
    said = {k: v[0] for k, v in (Page.film or {}).items()}
    if not said:
        failed.append("the film never played a second, nor said why")
    elif "error" in said:
        failed.append("the film did not play: MediaError %s" % said["error"])
    else:
        if said.get("size") != "%dx%d" % FILM_SIZE:
            failed.append("the film is %s, not %dx%d" % ((said.get("size"),) + FILM_SIZE))
        if said.get("webm") != "probably":
            failed.append("canPlayType(VP9 in WebM) is \"%s\", not \"probably\"" % said.get("webm"))
    count = near(R.parse_ppm, picture, *window, FILM_COLOUR)
    if count < FILM_SIZE[0] * FILM_SIZE[1] * 8 // 10:
        failed.append("the film's picture is not in the window: %d of its %d pixels"
                      % (count, FILM_SIZE[0] * FILM_SIZE[1]))
    return failed


def appended(R, picture, window):
    """The MediaSource's film: playing, its size, all of it buffered, what
    isTypeSupported says, and its colour on the screen."""
    if APPENDED is None:
        return ["this Mac's FFmpeg made no film to append (libvpx-vp9, libopus)"]
    failed = []
    said = {k: v[0] for k, v in (Page.appended or {}).items()}
    if not said:
        failed.append("the appended film never played a second, nor said why")
    elif "error" in said:
        failed.append("the appended film did not play: %s" % said["error"])
    else:
        if said.get("size") != "%dx%d" % FILM_SIZE:
            failed.append("the appended film is %s, not %dx%d" % ((said.get("size"),) + FILM_SIZE))
        at, end = float(said.get("waitedAt") or 0), float(said.get("waitedEnd") or 0)
        if not end - 0.25 <= at <= end + 0.05:
            failed.append("its picture ran out at %.3f s and the film waited at %.3f s, "
                          "not there" % (end, at))
        if float(said.get("buffered") or 0) < 5.5:
            failed.append("the appended film's buffered range ends at %s s, not near 6"
                          % said.get("buffered"))
        if said.get("vp9") != "true":
            failed.append("MediaSource.isTypeSupported(VP9 in WebM) is %s" % said.get("vp9"))
        if said.get("deep") != "false":
            failed.append("MediaSource.isTypeSupported(10-bit VP9) is %s, which is not shown yet"
                          % said.get("deep"))
    count = near(R.parse_ppm, picture, *window, APPENDED_COLOUR)
    if count < FILM_SIZE[0] * FILM_SIZE[1] * 8 // 10:
        failed.append("the appended film's picture is not in the window: %d of its %d pixels"
                      % (count, FILM_SIZE[0] * FILM_SIZE[1]))
    return failed


RULES_DIR = "/Home/Settings/Filters/Rules"
STALE_LIST = "ContentRuleList-home-test-0000000000000000"
ANOTHER_LIST = "ContentRuleList-home-test-more-0000000000000000"


def compiled():
    """A list compiled under its name and its bytes' hash (B2), so the next
    JetSki finds it rather than compiling it again: the same list's file of
    other bytes removed, another list's kept."""
    listing = subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "ls", HOME_DISK, RULES_DIR],
                             capture_output=True, text=True, cwd=ROOT).stdout
    failed = []
    if not re.search(r"ContentRuleList-home-test-[0-9a-f]{16}\b", listing.replace(STALE_LIST, "")):
        failed.append("the list was not kept compiled under its hash in %s: %r"
                      % (RULES_DIR, listing.strip()[-300:]))
    if STALE_LIST in listing:
        failed.append("the list's compiled file of other bytes was not removed")
    if ANOTHER_LIST not in listing:
        failed.append("another list's compiled file was removed with this one's")
    return failed


def kept_settings():
    """Settings' switches in JetSki's own file on the disk, as last set."""
    kept = os.path.join(WORK, "settings")
    if os.path.exists(kept):
        os.remove(kept)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "get", HOME_DISK,
                    "/Home/Settings/JetSki/settings", kept], capture_output=True, cwd=ROOT)
    if not os.path.exists(kept):
        return ["Settings kept nothing in /Home/Settings/JetSki/settings"]
    with open(kept, "rb") as f:
        text = f.read().decode("latin-1")
    if not re.search(r"javascript\W+true", text):
        return ["JetSki's settings file does not say JavaScript is on: %r" % text[:200]]
    return []


def cookies():
    """The second page asked for with both cookies, the lasting one on the disk."""
    failed = []
    sent = Page.cookies.get("/other.html", "")
    for cookie in (SERVER_COOKIE, SCRIPT_COOKIE):
        if cookie not in sent:
            failed.append("the second page was asked for without %s: Cookie: [%s]"
                          % (cookie.split("=")[0], sent))
    kept = os.path.join(WORK, "cookies.db")
    if os.path.exists(kept):
        os.remove(kept)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "get", HOME_DISK, COOKIE_FILE, kept],
                   capture_output=True, cwd=ROOT)
    if not os.path.exists(kept):
        failed.append("there is no %s on the disk" % COOKIE_FILE)
    else:
        with open(kept, "rb") as f:
            data = f.read()
        if not data.startswith(b"SQLite format 3"):
            failed.append("%s is not a SQLite database" % COOKIE_FILE)
        elif SERVER_COOKIE.split("=")[1].encode() not in data:
            failed.append("the server's cookie, with its lifetime, is not in %s" % COOKIE_FILE)
    return failed


# **The controls' changes to JetSki's files** (`jetski_files.py`), each a
# list of `(old, new)`, made in order. Every one is tried on a copy before
# every run, so a control whose string has gone stops the suite on an
# ordinary run rather than only on its own; the one named by
# `KOSMOS_JETSKI_BREAK` is made.
DEAF = "(function() return false end)("
CONTROLS = {
    # Laid out again at the new size, and WebKit never told.
    "fixed": [("  web.resize(w, h)\n", "")],
    # The page never an inset: painted into the window, as in 0.11.456.
    "no-inset": [("  local id = web.shown_id()\n  local fresh",
                  "  do return false end\n  local id = web.shown_id()\n  local fresh")],
    # WebKit not handed the window's code: every picture waits for the
    # poll's tick, as before 0.11.455.
    "sleeper": [("    webkit.wake(r.passed, r.code)\n", "    -- (the wake left out)\n")],
    # WebKit's buffer not being drawn owes nothing (`KosmosStore.h`).
    "forgetting": [("local inset = { gen = nil, view = nil }",
                    "webkit.store_forgets(true)\nlocal inset = { gen = nil, view = nil }")],
    # Control-T, the window's, never answered.
    "tabless": [("if c == 20 then new_tab() return true end", "")],
    # A link followed, and nothing shown until WebKit begins the load.
    "unannounced": [("if st.asked then", "if false then")],
    # The page's view keeps what it is handed: everything, or the one.
    "deaf": [("web.mouse(", DEAF), ("web.wheel(", DEAF), ("web.key(", DEAF)],
    "deaf-wheel": [("web.wheel(", DEAF)],
    "deaf-key": [("web.key(", DEAF)],
    # 0.11.462's: the downloads panel added to the window, never painted;
    # and Web Inspector docked and never drawn.
    "unpainted": [("  if not DL.panel.hidden then ui.paint_view(DL.panel, s, DL.panel.x, DL.panel.y) end\n", ""),
                  ("web.paint_inspector(pixels,", "local _ = (function() end)(pixels,")],
    # 0.11.462's: byte 10 - Return's and Control-J's - JetSki's own.
    "returnless": [("  if inspector_key(c) or downloads_key(c) or zoom_key(c) or PRIVATE.key(c) then return true end\n",
                    "  if c == 10 or inspector_key(c) or downloads_key(c) or zoom_key(c) or PRIVATE.key(c) then return true end\n")],
    # The bar asks WebKit nothing.
    "unfound": [("function web.find(...) if shown then shown:find(...) end end", "function web.find(...) end")],
    # Copy, cut and paste never reach the page.
    "noclip": [("function web.edit(...) if shown then shown:edit(...) end end", "function web.edit(...) end")],
    # The menu never asks what is under the pointer.
    "underless": [("  local u = web.under()\n  page.under = u\n",
                   "  local u = { link = \"\", label = \"\", image = \"\", selected = \"\" }\n")],
    # Save Image asks for another address than the picture's.
    "wrong-save": [('download_address("Save Image", u.image)', 'download_address("Save Image", u.image .. "?wrong")')],
    # The Debug Kit never asked.
    "nameless": [("debugkit.name(IMAGE, pc)", "nil, \"not asked\"")],
    # No door: an address written to /Running/JetSki/open is refused.
    "doorless": [('win:publish("open", function() return "" end, function(address)',
                  'win:publish("open", function() return "" end, nil and function(address)')],
    # A path typed is a search, not a file.
    "pathless": [('if text:match("^%s*/") then', 'if false then')],
    # Control-O, never answered.
    "openless": [("if c == 15 then MENU.open_file() return true end", "")],
    # A file dropped, never taken.
    "dropless": [('if kind ~= "files" then return false end\n  local first',
                  'do return false end\n  local first')],
    # Control-Alt-I and the button, never asking WebKit.
    "uninspected": [("web.inspect(not inspecting)", "do end")],
    # The page that stopped, never asked why.
    "unexplained": [("crash = J.web.crash(st.tab)", "crash = nil")],
    # One of JetSki's files never loaded: find's.
    "partless": [('part("find")\n', "")],
    # A name a file asks for never handed to it (`J`'s metatable).
    "unhanded": [("J.downloads, J.st, J.page, J.say, J.visit, J.frame = DL, st, page, say, visit, frame",
                  "J.downloads, J.st, J.page, J.visit, J.frame = DL, st, page, visit, frame")],
}


def main():
    built = os.path.join(APPS, "webkit.elf")
    if not os.path.exists(built):
        print("FAIL: no %s - `make ARCH=x86_64 apps` builds it" % built)
        return 1

    global FILM, APPENDED
    FILM = None if LIVE else make_film()
    APPENDED = None if LIVE else make_appended()
    server = Server(("0.0.0.0", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    # Another site, for the picture: the same server on a second port.
    elsewhere = Server(("0.0.0.0", 0), Page)
    threading.Thread(target=elsewhere.serve_forever, daemon=True).start()
    global PAGE
    PAGE = PAGE.replace(b"PICTURE_AT", b"http://10.0.2.2:%d" % elsewhere.server_address[1])
    address = LIVE or "http://10.0.2.2:%d/" % server.server_address[1]
    Page.address = address
    if LIVE and LIVE.startswith("file:"):
        with open(LIVE[5:], "rb") as f:
            PAGE = f.read()
        address = "http://10.0.2.2:%d/" % server.server_address[1]

    global NAMED
    NAMED = named_function(built)
    image = os.path.join(WORK, "webkit.elf")
    subprocess.run([("x86_64-elf-" if "x86_64" in IMAGE else "aarch64-elf-") + "objcopy",
                    "--strip-debug", built, image], check=True)
    if BROKEN == "foreign-cookie":
        PAGE = PAGE.replace(SCRIPT_COOKIE.encode(), b"")
    texts = jetski_files.read()
    jetski_files.tried(CONTROLS)
    for old, new in CONTROLS.get(BROKEN, []):
        jetski_files.change(texts, old, new, "the control " + BROKEN)
    # The suite's own hook, after the control, which never changes it.
    jetski_files.change(texts, " or c == 25 then return true end",
            " or c == 25 or select(2, keys.parts(c)) == (keys.CTRL | keys.ALT) then return true end", "the suite's own hook")
    jetski_files.change(texts, "win.on_key = function(_, c)\n", "win.on_key = function(_, c)\n"
            + HOOK.replace("NAMED_AT", "0x%x" % NAMED[0]).replace("ADDRESS_AT", address), "the suite's own hook")
    app = jetski_files.install(texts, WORK)
    local_html = os.path.join(WORK, "local.html")
    local_js = os.path.join(WORK, "local.js")
    with open(local_html, "wb") as f:
        f.write(LOCAL_HTML)
    with open(local_js, "wb") as f:
        f.write(LOCAL_JS)
    chosen_html = os.path.join(WORK, "a-chosen.html")
    dropped_html = os.path.join(WORK, "dropped.html")
    with open(chosen_html, "wb") as f:
        f.write(CHOSEN_HTML)
    with open(dropped_html, "wb") as f:
        f.write(DROPPED_HTML)
    files = app + [(image, "/Home/System/Apps/JetSki/webkit.elf" if BROKEN == "beside"
                     else "/Home/System/WebKit/webkit.elf"),
             (local_html, "/Home/Pages/local.html"),
             (local_js, "/Home/Pages/local.js"),
             (chosen_html, "/Home/Pages/a-chosen.html"),
             (dropped_html, "/Home/Pages/dropped.html")]
    # Web Inspector's front end, as `installed.py` puts it in WebKit's folder.
    import inspector
    files += [(host, "/Home/System/WebKit/Inspector/" + inside) for host, inside in inspector.files()]
    # JetSki's load trace on (`webkit.cpp`, *A page's load, traced*): the
    # file's being there is the switch.
    if BROKEN != "untraced":
        switch = os.path.join(WORK, "trace")
        open(switch, "w").close()
        files.append((switch, "/Home/Settings/JetSki/trace"))
    # The rule list B1 is held to: WebKit's own JSON, by hand.
    if BROKEN != "unblocked":
        rules = os.path.join(WORK, "test.json")
        with open(rules, "w") as f:
            f.write('[{"trigger": {"url-filter": "/ad\\\\.js$"}, "action": {"type": "block"}}]')
        files.append((rules, "/Home/Settings/Filters/test.json"))
        # And a second list, of another size, keeping out the other request:
        # a web process is handed every list in one message, a region each,
        # and on 16 November it mapped each list's region under the other's
        # name and read JSON as bytecode (`ConnectionKosmos.cpp`). Two lists
        # of one size would not have shown it.
        second = os.path.join(WORK, "second.json")
        with open(second, "w") as f:
            f.write("[" + ", ".join(['{"trigger": {"url-filter": "/track\\\\.gif$"}, "action": {"type": "block"}}']
                                    + ['{"trigger": {"url-filter": "/never-%d\\\\.png$"}, "action": {"type": "block"}}' % n
                                       for n in range(40)]) + "]")
        files.append((second, "/Home/Settings/Filters/second.json"))
        # And two compiled files from before (B2): this list's of other
        # bytes, which the kit must remove, and another list's, whose name
        # begins with this one's, which it must leave.
        for stale in (STALE_LIST, ANOTHER_LIST):
            path = os.path.join(WORK, stale)
            with open(path, "w") as f:
                f.write("not a compiled list")
            files.append((path, RULES_DIR + "/" + stale))
    # The real lists, for looking into them by hand (B2): what a FULL build
    # converted, on this disk, as a person's own. Not in the gate - each
    # takes minutes to compile under TCG.
    lists = os.environ.get("KOSMOS_JETSKI_LISTS")
    if lists:
        for name in sorted(os.listdir(lists)):
            if name.endswith(".json.gz"):
                files.append((os.path.join(lists, name), "/Home/Settings/Filters/" + name))
    megabytes = sum(os.path.getsize(src) for src, _ in files) // (1 << 20)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", HOME_DISK,
                    str(megabytes + (512 if lists else 32))] + ["%s:%s" % f for f in files],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = HOME_DISK

    import run_screenshot as R                               # noqa: E402 - after the disk
    board = "X86_ARGS" if R.machine(IMAGE) == "x86_64" else "QEMU_ARGS"
    # A real site is a real browser's memory: Wikipedia's article in three
    # WebKit processes does not fit beside the desktop in the suites' 512 MB
    # (`testing.md` 18.810), and no machine it is meant for has so little.
    #
    # And Web Inspector is a fourth web process beside three tabs', reading
    # 4 MB of script into JavaScriptCore's parser: at 512 MB the machine ran
    # out under it, and the parser met a reserved page Nebula had no page
    # to fill (`testing.md` 18.828). A gigabyte, which is still less than
    # any machine it is meant for.
    args = getattr(R, board)
    setattr(R, board, [(("2G" if LIVE else "1G") if a == "512M" else a) for a in args])
    setattr(R, board, getattr(R, board) + [
        "-netdev", "user,id=net0", "-device", R.device(IMAGE, "net") + ",netdev=net0"])
    # Every frame the card saw, as a pcap, when asked - a live page's
    # packets, to tell a wait on the wire from one in this machine.
    if os.environ.get("KOSMOS_JETSKI_PCAP"):
        setattr(R, board, getattr(R, board) + [
            "-object", "filter-dump,id=dump0,netdev=net0,file=%s" % os.environ["KOSMOS_JETSKI_PCAP"]])
    # A sound card, whose output is kept: the film's sound must come out.
    if R.machine(IMAGE) == "x86_64":
        if os.path.exists(HEARD):
            os.remove(HEARD)
        setattr(R, board, getattr(R, board) + [
            "-audiodev", "wav,id=snd0,path=%s" % HEARD,
            "-device", "ich9-intel-hda", "-device", "hda-output,audiodev=snd0"])

    guest = R.Guest(IMAGE, 400)
    failed, mark, dump, where, used = [], 0, None, None, None
    wait = 300 if LIVE else 120
    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")
        # Kosmos's own, on the disk: /Home/System/Apps/JetSki and
        # /Home/System/WebKit, seen by every program as /Kosmos/Apps/JetSki
        # and /Kosmos/WebKit, and read only there.
        mark = len(guest.seen)
        guest.type('local ok, why = fs.write("/Kosmos/Apps/JetSki/mine.txt", "x") '
                   'local ok2, why2 = fs.write("/Kosmos/WebKit/mine.txt", "x") '
                   'local kit, kwhy = sys.kit("webkit") '
                   'print("SYS" .. "TEM " .. tostring(fs.getattr("/Kosmos/WebKit/webkit.elf") '
                   '~= nil) .. " " .. tostring(ok) .. " " .. tostring(why) .. " | " '
                   '.. tostring(ok2) .. " " .. tostring(why2) .. " | " .. tostring(kit) .. " " '
                   '.. tostring(kwhy))')
        guest.wait_for("SYSTEM ", "JetSki looked for in /Kosmos")
        time.sleep(0.5)
        guest._read_available()
        system = re.search(r"SYSTEM ([^\r\n]*)", guest.seen[mark:])
        system = system.group(1) if system else ""
        mark = len(guest.seen)
        guest.type("wm jetski:" + address)
        end = time.monotonic() + wait
        while time.monotonic() < end:
            time.sleep(0.25)
            guest._read_available()
            seen = guest.seen[mark:]
            if re.search(r"jetski: (loaded|could not load|the page's process ended)", seen):
                break
        time.sleep(2 + LINGER)  # the last picture, painted and composed
        guest._read_available()
        seen = guest.seen[mark:]
        where = re.search(r"wm: window JetSki at (\d+),(\d+) (\d+)x(\d+)", seen)
        dump = guest.screendump()
        if LINGER:
            # A second picture, three seconds on: a film that plays has
            # moved between them, where a poster has not.
            time.sleep(3)
            R.write_png(os.path.join(KEPT, "live-later.png"), guest.screendump())
        if where and not LIVE and "jetski: loaded" in seen:
            used = use(guest, R, dump, [int(v) for v in where.groups()], mark)
    finally:
        guest.close()
        server.shutdown()
        elsewhere.shutdown()

    os.makedirs(KEPT, exist_ok=True)
    picture = os.path.join(KEPT, "live.png" if LIVE else "jetski.png")
    # What the machine said, beside the picture: a window that went away
    # says why only here.
    with open(os.path.join(KEPT, "live.txt" if LIVE else "jetski.txt"), "w") as f:
        f.write(guest.seen)
    if dump:
        R.write_png(picture, dump)

    if not where:
        print("FAIL: JetSki opened no window\n--- the guest's last words ---\n" + seen[-3000:])
        return 1
    if "jetski: loaded" not in seen:
        failed.append("the page was not loaded: %s"
                      % (re.findall(r"jetski: [^\r\n]*", seen)[-3:] or "nothing said"))

    if LIVE:
        # What the site left in the cookie file, kept beside the picture.
        subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "get", HOME_DISK, COOKIE_FILE,
                        os.path.join(KEPT, "live-cookies.db")], capture_output=True, cwd=ROOT)
        print("%s: %s - the picture is %s" % ("FAIL" if failed else "PASS",
                                               "; ".join(failed) or "loaded", picture))
        return 1 if failed else 0

    if system != ("true false /Kosmos/Apps/JetSki/mine.txt is part of Kosmos, and read only"
                  " | false /Kosmos/WebKit/mine.txt is part of Kosmos, and read only"
                  " | nil there is no kit called webkit"):
        failed.append("JetSki and WebKit are not Kosmos's own, read only in /Kosmos/Apps/JetSki "
                      "and /Kosmos/WebKit, or the WebKit Kit is not WebKit's image's alone: %r"
                      % system)
    if "/" not in Page.asked:
        failed.append("the page was never asked for")
    kept_out = [path for path in ("/ad.js", "/track.gif") if path in Page.asked]
    if kept_out:
        failed.append("the rule list did not keep out %s: the server was asked for it"
                      % " and ".join(kept_out))
    if not re.search(r"webkit: rules home-second ready in \d+ ms", seen):
        failed.append("the second rule list was not compiled: %s"
                      % (re.findall(r"webkit: rules [^\r\n]*", seen) or "nothing said"))
    if not re.search(r"webkit: rules home-test ready in \d+ ms", seen):
        failed.append("the rule list was not compiled: %s"
                      % (re.findall(r"webkit: rules [^\r\n]*", seen) or "nothing said"))
    if not re.search(r"webkit: view \d+ kept out [2-9]\d* requests", seen):
        failed.append("the WebKit Kit did not count what was kept out: %s"
                      % (re.findall(r"webkit: view \d+ kept out [^\r\n]*", seen) or "nothing said"))
    if "jetski: title " + TITLE not in seen:
        failed.append("the window was not given the page's title")

    x, y, w, h = (int(v) for v in where.groups())
    count, box = block_at(R.parse_ppm, dump, x, y, w, h)
    if count < BLOCK_W * BLOCK_H * 9 // 10:
        failed.append("the page's block is not in the window: %d of its %d pixels"
                      % (count, BLOCK_W * BLOCK_H))
    elif abs(box[2] - BLOCK_W) > 2 or abs(box[3] - BLOCK_H) > 2:
        failed.append("the block is %dx%d, not %dx%d" % (box[2], box[3], BLOCK_W, BLOCK_H))
    elif box[1] - y < 46 + 24:
        failed.append("the block is %d pixels below the window's top - over the header"
                      % (box[1] - y))

    if used is None:
        failed.append("nothing was clicked: the page was not there to use")
    else:
        failed.extend(used)
        failed.extend(cookies())
        failed.extend(kept_settings())
        failed.extend(downloads_kept())
        if BROKEN != "unblocked":
            failed.extend(compiled())
        failed.extend(itself())
        if not LIVE:
            failed.extend(sound())

    checks = 47
    if failed:
        print("FAIL: %d of %d checks on JetSki's window (the picture is %s):\n  "
              % (len(failed), checks, picture) + "\n  ".join(failed))
        return 1
    print("PASS: JetSki's window - opened from the shell, Kosmos's own in /Kosmos/Apps/JetSki, "
          "a page fetched over HTTP by WebKit's network process and painted below the "
          "address field, %dx%d at %d,%d in the window, and the title the page's; "
          "then its link clicked to a second page, shown as followed the moment it was clicked, the wheel turned and its script told "
          "the page scrolled, and its field clicked and \"%s\" typed into it; and the "
          "second page asked for with the server's cookie and the script's, the lasting "
          "one kept on /Home, its advert and tracker kept out by a rule list in "
          "/Home/Settings/Filters, never asked for; and the page saw \"%s\" as the platform, its window "
          "1200x800 and a canvas read back as a PNG; and a VP9 film in WebM played on "
          "the second page by WebKit's Media Kit engine, its picture in the window; and "
          "beside it a film appended in pieces to a MediaSource, VP9 and Opus in "
          "SourceBuffers of their own, played, all of it buffered, on the screen, and "
          "its tone heard from the sound card; and the window resized by its grip, the "
          "page told its new width; and a tab's web process ended, collected, and the "
          "stopped page drawn in its place, saying which process and how; and from the "
          "right button, another site's picture saved and a link's file downloaded into "
          "/Home/Downloads with the server's bytes"
          % (box[2], box[3], box[0] - x, box[1] - y, TYPED, PLATFORM))
    return 0


if __name__ == "__main__":
    sys.exit(main())

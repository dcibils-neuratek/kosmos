#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""JetSki's cookies (`docs/adblock.md` B5), `x86-cookies`.

A /Home with a cookie database already in it - a site's own cookies, one of
them for the whole domain, a shop's, a tracker's, and one that has expired -
and two servers on this Mac, the site and a tracker's on a second host, as
`run_tracking.py` has them.

1. **Manage cookies** lists every site with its count: the one just visited
   and the tracker said to be so, the expired cookie not counted.
2. One cookie of `.example.org` is removed and the other kept; the shop is
   starred; the trackers' cookies, then every one not starred, are removed.
3. **When JetSki closes** is set to remove, in Settings, a page sets a cookie
   again, and JetSki is closed.
4. The disk then holds the shop's cookie alone.
5. **Third-party cookies**, refused at first, are allowed in Settings, and
   the tracker's cookie comes back to it.

Controls: `KOSMOS_COOKIES_BREAK=undotted` removes a cookie without its
domain's dot, `=forgetful` closes without removing, and `=refusing` never
hands the kit the choice of third parties' cookies. Each must fail.

Usage: run_cookies.py [kernel image] [apps folder]
"""

import gzip
import os
import re
import sqlite3
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import jetski_files                                          # noqa: E402
import scratch                                               # noqa: E402
import run_tracking as T                                     # noqa: E402

IMAGE = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
APPS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "build", "user-x86_64", "apps")
WORK = scratch.directory("cookies")
HOME_DISK = os.path.join(WORK, "home.img")
LUA = os.path.join(ROOT, "build", "host", "lua")
KEPT = os.path.join(ROOT, "build", "cookies")
BROKEN = os.environ.get("KOSMOS_COOKIES_BREAK")
JAR = "/Home/Settings/JetSki/cookies.db"
KEYS = dict(T.QEMU_KEYS, **{"#": "shift-3"})
RULE = ('[\n{"action":{"type":"block"},"trigger":{"url-filter":'
        '"^[^:]+:(//)?([^/]+\\\\.)?tracker\\\\.example[/:]"}}\n]\n')

CONTROLS = {
    "undotted": [("webkit.forget_cookie(c.name, c.domain, c.path)",
                  "webkit.forget_cookie(c.name, (c.domain:gsub(\"^%.\", \"\")), c.path)")],
    "forgetful": [("\nJ.CK.closing()\n", "\n")],
    "refusing": [("J.webkit.third_parties(J.setting.third_party == \"allowed\")", "do end")],
}


def jar(path):
    """The database a day's browsing would have left."""
    if os.path.exists(path):
        os.remove(path)
    db = sqlite3.connect(path)
    db.execute("CREATE TABLE Cookie (name TEXT NOT NULL, value TEXT, domain TEXT NOT NULL,"
               " path TEXT NOT NULL, expires INTEGER NOT NULL, size INTEGER NOT NULL,"
               " session INTEGER NOT NULL, httponly INTEGER NOT NULL DEFAULT 0,"
               " secure INTEGER NOT NULL DEFAULT 0,"
               " lastupdated INTEGER NOT NULL DEFAULT CURRENT_TIMESTAMP,"
               " UNIQUE(name, domain, path))")
    now = time.time()
    for name, domain, days, httponly, secure in (
            ("sid", ".example.org", 180, 1, 1), ("theme", "www.example.org", 180, 0, 0),
            ("old", "www.example.org", -2, 0, 0), ("basket", ".shop.co.uk", 30, 0, 1),
            ("uid", ".tracker.example", 700, 0, 1)):
        db.execute("INSERT INTO Cookie (name, value, domain, path, expires, size, session, httponly,"
                   " secure) VALUES (?, 'a-secret', ?, '/', ?, 12, 0, ?, ?)",
                   (name, domain, int((now + days * 86400) * 1000), httponly, secure))
    db.execute("PRAGMA user_version=1")
    db.commit()
    db.close()


def main():
    built = os.path.join(APPS, "webkit.elf")
    if not os.path.exists(built):
        print("FAIL: no %s - `make ARCH=x86_64 apps` builds it" % built)
        return 1

    site, tracker = T.serve("site"), T.serve("tracker")
    at = "http://10.0.2.2:%d" % site.server_address[1]

    image = os.path.join(WORK, "webkit.elf")
    subprocess.run(["x86_64-elf-objcopy" if "x86_64" in IMAGE else "aarch64-elf-objcopy",
                    "--strip-debug", built, image], check=True)
    jar(os.path.join(WORK, "cookies.db"))
    with gzip.open(os.path.join(WORK, "test.json.gz"), "wt") as f:
        f.write(RULE)
    texts = jetski_files.read()
    jetski_files.tried(CONTROLS)
    for old, new in CONTROLS.get(BROKEN, []):
        jetski_files.change(texts, old, new, "the control " + BROKEN)
    files = jetski_files.install(texts, WORK) + [
        (os.path.join(WORK, "cookies.db"), JAR),
        (os.path.join(WORK, "test.json.gz"), "/Home/Settings/Filters/test.json.gz"),
        (image, "/Home/System/WebKit/webkit.elf")]
    megabytes = sum(os.path.getsize(src) for src, _ in files) // (1 << 20)
    subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "create", HOME_DISK,
                    str(megabytes + 32)] + ["%s:%s" % f for f in files],
                   check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = HOME_DISK

    import run_screenshot as R                               # noqa: E402 - after the disk
    board = "X86_ARGS" if R.machine(IMAGE) == "x86_64" else "QEMU_ARGS"
    setattr(R, board, [("1G" if a == "512M" else a) for a in getattr(R, board)])
    forward = "guestfwd=tcp:%s:80-cmd:nc 127.0.0.1 %d" % (T.TRACKER, tracker.server_address[1])
    setattr(R, board, getattr(R, board) + [
        "-netdev", "user,id=net0," + forward, "-device", R.device(IMAGE, "net") + ",netdev=net0"])

    os.makedirs(KEPT, exist_ok=True)
    failed = []
    guest = R.Guest(IMAGE, 600)
    size = [0, 0]
    window = [0, 0]

    def until(pattern, what, since, seconds=30):
        got = T.said(guest, since, pattern, seconds)
        if not got:
            raise RuntimeError("no %s: %s" % (what, T.last_words(guest, since)))
        return got

    def shot(name):
        dump = guest.screendump()
        size[0], size[1], _ = R.parse_ppm(dump)
        R.write_png(os.path.join(KEPT, name + ".png"), dump)
        # A dot of the page, low and to the left, below any sheet.
        return R.pixel_reader(dump)[2](window[0] + 100, window[1] + 700)

    def click_screen(x, y):
        guest.mouse_to(*R._to_tablet(x, y, *size))
        time.sleep(0.3)
        guest.mouse_button(True)
        time.sleep(0.15)
        guest.mouse_button(False)

    def click(at):
        click_screen(window[0] + int(at[0]), window[1] + int(at[1]))

    def visit(address):
        since = len(guest.seen)
        guest.sendkey("ctrl-l")
        time.sleep(0.4)
        for c in address + "\n":
            guest.sendkey(KEYS.get(c, c))
        return since

    def page(since, wanted, what):
        """The cookies page once it lists the sites `wanted`: its places and its rows."""
        end = time.monotonic() + 30
        while time.monotonic() < end:
            guest._read_available()
            text = guest.seen[since:]
            for places, rows in reversed(re.findall(
                    r"jetski: cookies of \d+ of \d+ sites, ([^;\r\n]*); ?([^\r\n]*)\r?\n", text)):
                sites = {m[0]: (int(m[1]), m[2], (int(m[3]), int(m[4]))) for m in re.findall(
                    r"([\w.-]+) (\d+) ((?:visited|tracker|other)(?: kept)?) at (\d+),(\d+)", rows)}
                if {s: v[:2] for s, v in sites.items()} == wanted:
                    spots = {n: (x, y) for n, x, y in re.findall(r"(\w+) (\d+),(\d+)", places)}
                    spots.update((n, int(x)) for n, x in re.findall(r"(star|close) (\d+)(?=,)", places))
                    return spots, sites, rows
            time.sleep(0.25)
        said = re.findall(r"jetski: cookies of [^\r\n]*", guest.seen[since:])[-2:]
        raise RuntimeError("%s: the cookies page never said %s, but %s" % (what, wanted, said))

    def settings(since):
        """Settings' cookie controls, scrolled into the window."""
        text = until(r"jetski: settings' cookies, ([^\r\n]*)", "Settings' cookies", since).group(1)
        spots = {n: (int(x), int(y)) for n, x, y in re.findall(r"(\w+) (\d+),(-?\d+)", text)}
        guest.mouse_to(*R._to_tablet(window[0] + 300, window[1] + 500, *size))
        moved, now = 0, -1
        while now != moved:
            moved, mark = now, len(guest.seen)
            guest.mouse_button(True, "wheel-down")
            time.sleep(0.05)
            guest.mouse_button(False, "wheel-down")
            now = int(until(r"jetski: settings scrolled to (\d+)", "Settings to scroll", mark).group(1))
        time.sleep(0.6)
        return {n: (x, y - now) for n, (x, y) in spots.items()}, text

    def choose(at, n):
        here = len(guest.seen)
        click(at)
        row, x, y = (int(v) for v in until(
            r"ui: [^\r\n]*'s menu, rows of (\d+), \d+ wide at (-?\d+),(-?\d+)", "the menu", here).groups())
        time.sleep(0.6)
        click_screen(x + 40, y + 2 + n * row + row // 2)

    def opened(command):
        mark = len(guest.seen)
        guest.type(command)
        found = until(r"wm: window JetSki at (\d+),(\d+) \d+x\d+", "JetSki's window", mark, 120)
        window[0], window[1] = int(found.group(1)), int(found.group(2))
        return mark

    try:
        guest.wait_for(R.PROMPT, "the prompt")
        guest.wait_for("net: an address from DHCP", "a lease")
        mark = opened("wm jetski:%s/page?w=one" % at)
        until(r"jetski: title Tracked again one", "the site's pages", mark, 120)
        time.sleep(1.5)
        shot("site")

        # 1. Every site, its count, and which is visited or a tracker.
        mark = visit("about:settings#cookies")
        spots, sites, _ = page(mark, {"example.org": (2, "other"), "shop.co.uk": (1, "other"),
                                      "tracker.example": (1, "tracker"), "10.0.2.2": (1, "visited")}, "opened")
        time.sleep(0.6)
        shot("sites")

        # 2. A site opened, and the cookie of its whole domain removed.
        mark = len(guest.seen)
        click(sites["example.org"][2])
        until(r"jetski: cookies of example\.org opened", "example.org to open", mark)
        said = until(r"sid of \.example\.org, in 6 months, secure only[^;]*not to scripts at (\d+),(\d+)",
                     "its cookies", mark)
        time.sleep(0.6)
        shot("opened")
        if "a-secret" in guest.seen:
            failed.append("a cookie's value was said")
        mark = len(guest.seen)
        click(said.groups())
        spots, sites, rows = page(mark, {"example.org": (1, "other"), "shop.co.uk": (1, "other"),
                                         "tracker.example": (1, "tracker"), "10.0.2.2": (1, "visited")},
                                  "sid removed")
        if "theme of" not in rows:
            failed.append("theme went with sid: " + rows)

        mark = len(guest.seen)
        click((spots["star"], sites["shop.co.uk"][2][1]))
        spots, _, _ = page(mark, {"example.org": (1, "other"), "shop.co.uk": (1, "other kept"),
                                  "tracker.example": (1, "tracker"), "10.0.2.2": (1, "visited")}, "a star")
        time.sleep(0.6)
        shot("starred")
        mark = len(guest.seen)
        click(spots["trackers"])
        spots, _, _ = page(mark, {"example.org": (1, "other"), "shop.co.uk": (1, "other kept"),
                                  "10.0.2.2": (1, "visited")}, "trackers removed")
        mark = len(guest.seen)
        click(spots["unkept"])
        page(mark, {"shop.co.uk": (1, "other kept")}, "all but the starred removed")

        # 3. Remove All asks, and Escape is no.
        mark = len(guest.seen)
        click(spots["all"])
        until(r"jetski: remove all asks", "Remove All to ask", mark)
        time.sleep(0.6)
        dim = shot("remove-all")
        if sum(dim) > 500:                  # the page behind a sheet is darkened
            failed.append("Remove All asked and nothing was drawn: the page is %s" % (dim,))
        guest.sendkey("esc")
        time.sleep(0.5)

        # 4. Third parties: refused, then allowed in Settings.
        mark = len(guest.seen)
        click(spots["back"])
        controls, text = settings(mark)
        if not text.startswith("1 cookie from 1 site"):
            failed.append("Settings did not count one cookie: " + text)
        shot("settings")
        since = len(T.Asked.asked)
        again = T.requests("tracker", "/pixel.gif?again-one", 0)
        if not again or "third=" in T.cookie(again[0][1]):
            failed.append("refused, the tracker's cookie came back: %s" % again)
        mark = len(guest.seen)
        choose(controls["third"], 1)
        until(r"webkit: third parties' cookies allowed", "third parties' cookies allowed", mark)
        time.sleep(0.6)
        mark = len(guest.seen)
        choose(controls["closes"], 1)
        time.sleep(1)
        shot("settings-after")
        mark = visit("%s/page?w=two" % at)
        until(r"jetski: title Tracked again two", "the site's pages again", mark, 60)
        time.sleep(2)
        again = T.requests("tracker", "/pixel.gif?again-two", since)
        if not again or "third=two" not in T.cookie(again[0][1]):
            failed.append("allowed, the tracker's cookie did not come back: %s" % again)

        # 5. Closed: every cookie but the starred site's gone.
        mark = len(guest.seen)
        for _ in range(2):                  # its two tabs, and the window with the last
            guest.sendkey("meta_l-w")
            time.sleep(1.5)
        until(r"webkit: \d+ of \d+ cookies let go", "the cookies let go at the close", mark, 20)
        time.sleep(4)
    except Exception as e:                      # noqa: BLE001 - said below
        failed.append("%s: %s" % (type(e).__name__, e))
        try:
            shot("failed")
        except Exception:                       # noqa: BLE001 - the machine may be gone
            pass
    finally:
        guest.close()
        site.shutdown()
        tracker.shutdown()

    with open(os.path.join(KEPT, "serial.txt"), "w") as f:
        f.write(guest.seen)
    if not failed:
        after = os.path.join(WORK, "after.db")
        for name in (after, after + "-journal"):
            if os.path.exists(name):
                os.remove(name)
        for end in ("", "-journal"):
            subprocess.run([LUA, os.path.join(HERE, "kfs.lua"), "get", HOME_DISK, JAR + end, after + end],
                           capture_output=True, cwd=ROOT)
        db = sqlite3.connect(after)
        left = db.execute("SELECT name, domain FROM Cookie").fetchall()
        used = db.execute("SELECT domain FROM CookieUse").fetchall()
        if left != [("basket", ".shop.co.uk")]:
            failed.append("the disk holds %s, not the shop's cookie alone" % left)
        if used:
            failed.append("the disk still says when removed cookies were used: %s" % used)

    if failed:
        print("FAIL: JetSki's cookies:\n  %s\n  (the machine's words in %s)"
              % ("\n  ".join(failed), os.path.join(KEPT, "serial.txt")))
        return 1
    print("PASS: JetSki's cookies - listed by site, the visited one and the tracker named, one "
          "cookie of a whole domain removed, the trackers' and all but a starred site's removed, "
          "third parties' refused then allowed, and at the close the starred site's left on the "
          "disk alone")
    return 0


if __name__ == "__main__":
    sys.exit(main())

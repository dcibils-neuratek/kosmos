#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Weather, in the machine (`docs/weather.md` W2 to W4).

A made-up Open-Meteo and a made-up place finder on this Mac
(`tools/weatherpeer.py`), reached by the guest as 10.0.2.2.

**W2 - fetched and kept**, by `forecast` at the prompt, the Weather
library's own door: a place fetched and kept in `/Home/Cache/Weather`, 48
hours and 10 days read from it; a place given to five decimals asked for at
two; a 500, and an answer cut off halfway, each said and the last good file
kept and still read.

**The control**: the peer keeps every request whose coordinates have more
than two decimals, and the suite fails on any. That check is shown to bite
by one such request made on purpose, with `http.get`, beside the library:
it lands there, and it is the only one.

**W3 and W4 - the window**: Weather opened with no places says so; "paris"
typed in its search and Return pressed asks the tiles server's finder, and
the two places it answers are listed under Found, the first shown; Return
on it keeps it in the settings kit's `weather` and its forecast in the
cache, and it is there and shown when Weather is closed and opened again -
the control a place shown and never chosen, which is not; "montevideo",
three answers of two places, listed as two; a forecast held back three
seconds shows the spinner and "Getting the forecast..." (the control: one
answered at once); the 48 hours run across their card, and nothing of the
window's orange is drawn under its cards or beside it; a word no
place is called says so; a refresh while Open-Meteo answers 500 leaves the
forecast shown and says Offline; Delete and Return remove the place, its
row and its kept forecast.

**And the IDE's example** (`tools/examples.py`): `/Kosmos/Examples/Weather`
copied into `/Home/Projects/Weather` as the IDE's New Project copies it,
and its `app.lua` opened from there - the window that opens is Weather's.

The window as it looked is kept in `build/weather/` - `empty.png`,
`fetching.png`, `found.png`, `reopened.png`, `weather.png`, `offline.png`
- to be put beside
`docs/weather.html`.

Usage: run_weather.py IMAGE
"""

import importlib
import os
import random
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import run_screenshot as R                                  # noqa: E402
import run_servers as S                                     # noqa: E402
import kosmos_vnc as V                                      # noqa: E402
import scratch                                              # noqa: E402
import weatherpeer                                          # noqa: E402

OUT = os.path.join(ROOT, "build", "weather")

# The IDE's New Project, as `adopt_project` in ide.lua does it: every file
# of the example's folder read and written into the project's.
ADOPT = r"""
local files = use("/Kosmos/Libraries/files.lua")
local from, to = "/Kosmos/Examples/Weather", "/Home/Projects/Weather"
files.make_folder("/Home/Projects")
files.make_folder(to)
local names = fs.list(from) or {}
for _, f in ipairs(names) do
  local body = fs.read(from .. "/" .. f)
  if type(body) == "string" then fs.write(to .. "/" .. f, body) end
end
local main
for _, f in ipairs(fs.list(to) or {}) do
  if f:match("%.lua$") and not main then main = f end
end
print("EXAMPLE " .. table.concat(names, " ") .. "; opens " .. tostring(main))
"""

# One request with a latitude to three decimals, made on purpose: the
# peer's check must catch it (the control).
PRECISE = r"""
local http = use("/Kosmos/Libraries/http.lua")
local reply, why = http.get("%s/v1/forecast?latitude=-34.906&longitude=-56.16")
print("PRECISE " .. (reply and "asked" or tostring(why)))
"""


def main():
    image = sys.argv[1] if len(sys.argv) > 1 else "build/x86_64/kosmos.elf"
    peer = weatherpeer.start()
    source = "http://10.0.2.2:%d" % peer.port
    finder = "http://10.0.2.2:%d/search" % peer.port

    disk = os.path.join(scratch.directory("weather"), "disk.img")
    subprocess.run([os.path.join(ROOT, "build", "host", "lua"), os.path.join(HERE, "kfs.lua"),
                    "create", disk, "32"], check=True, capture_output=True, cwd=ROOT)
    os.environ["KOSMOS_DISK"] = disk
    importlib.reload(R)
    os.makedirs(OUT, exist_ok=True)

    telnet, web = random.randint(20000, 40000), random.randint(40001, 60000)
    guest = S.boot(image, telnet, web)
    fails, said = [], {}

    try:
        guest.wait_for("wm: window Deskbar at ", "the bar")
        guest.wait_for("telnetd: on port ", "telnetd listening")
        session = S.connect(telnet)

        def run(command):
            return session.run(command).decode(errors="replace")

        # ---- W2: forecast at the prompt ----
        said["fetch"] = run("forecast -34.91,-56.16 --source " + source)
        said["ls"] = run("ls /Home/Cache/Weather")
        said["round"] = run("forecast -34.90567,-56.1645 --source " + source)
        said["round_asked"] = [a for a in peer.asked if a.startswith("/v1/forecast")][-1:]
        peer.mode = "500"
        said["500"] = run("forecast -34.91,-56.16 --source " + source)
        peer.mode = "half"
        said["half"] = run("forecast -34.91,-56.16 --source " + source)
        peer.mode = "ok"
        said["kept"] = run("forecast -34.91,-56.16 --kept")
        said["precise_before"] = list(peer.precise)
        session.put((PRECISE % source).encode(), "/Temporary/precise.lua")
        said["precise_run"] = run("/Temporary/precise.lua")
        said["precise_after"] = list(peer.precise)

        # ---- W3 and W4: the window ----
        mark = len(guest.seen)
        run("open weather --source " + source + " --finder " + finder)
        placed = guest.wait_for_line("wm: window Weather at ", "the Weather window", mark)
        controls = guest.wait_for_line("weather: controls ", "the Weather controls", mark)
        said["empty"] = guest.wait_for_line("weather: showing ", "what it shows first", mark)
        box = [int(v) for v in re.match(r"(\d+),(\d+) (\d+)x(\d+)", placed).groups()]
        wx, wy, ww, wh = box
        time.sleep(2)
        width, height, _ = R.parse_ppm(guest.screendump())

        def at(name, text):
            m = re.search(name + r" (\d+),(\d+)", text)
            return (int(m.group(1)), int(m.group(2))) if m else None

        def click(x, y):
            guest.mouse_to(*R._to_tablet(wx + x, wy + y, width, height))
            time.sleep(0.3)
            guest.mouse_button(True)
            time.sleep(0.2)
            guest.mouse_button(False)
            time.sleep(0.5)

        def keep(name):
            w_, h_, rgb_ = R.parse_ppm(guest.screendump())
            rows_ = [rgb_[((y_ * w_) + wx) * 3:((y_ * w_) + wx + ww) * 3]
                     for y_ in range(wy, min(h_, wy + wh))]
            V.png(os.path.join(OUT, name), ww, len(rows_), b"".join(rows_))

        def waiting(dump):
            # The page, in the window: right of the sidebar, under the
            # header, above the foot. Its ground is read at its top left.
            w_, h_, rgb_ = R.parse_ppm(dump)

            def px(x_, y_):
                i_ = ((wy + y_) * w_ + wx + x_) * 3
                return rgb_[i_], rgb_[i_ + 1], rgb_[i_ + 2]

            left, top, right, bottom = 232, 46, ww, wh - 26
            ground = px(left + 4, top + 4)

            def inked(x0, y0, x1, y1):
                n_ = 0
                for y_ in range(y0, y1, 2):
                    for x_ in range(x0, x1, 2):
                        if sum(abs(a - b) for a, b in zip(px(x_, y_), ground)) > 60:
                            n_ += 1
                return n_

            cx, cy = (left + right) // 2, (top + bottom) // 2
            # The spinner and its words in the middle; nothing where Now's
            # card would stand.
            middle = inked(cx - 160, cy - 40, cx + 160, cy + 40)
            card = inked(left + 30, top + 30, left + 300, top + 150)
            return middle, card

        def outside(dump, cards_end):
            w_, h_, rgb_ = R.parse_ppm(dump)
            V.png(os.path.join(OUT, "screen.png"), w_, h_, rgb_)
            # The orange of the 48 hours' line and the sun's arc, on the
            # page's ground under the cards and in a band 150 wide right of
            # and under the window: on the M700 the arc ran from the
            # Visibility card down to the foot, and the 48 hours' line past
            # the window's edge. That screenshot, counted this way, has 52.
            w_, h_, rgb_ = R.parse_ppm(dump)
            n_ = 0

            for y_ in range(wy, min(h_, wy + wh + 150), 2):
                for x_ in range(wx, min(w_, wx + ww + 150), 2):
                    # In the window, only the page's ground under the cards
                    # (46 the header, 26 the foot).
                    if wx <= x_ < wx + ww and wy <= y_ < wy + wh and not (
                            x_ >= wx + 232 and wy + 46 + cards_end + 4 <= y_ < wy + wh - 26):
                        continue
                    i_ = (y_ * w_ + x_) * 3
                    r_, g_, b_ = rgb_[i_], rgb_[i_ + 1], rgb_[i_ + 2]
                    # The line's hot (224,120,43) and the arc's warm
                    # (180,83,9), and what they blend to on the desk.
                    if r_ > 170 and 75 <= g_ < 140 and b_ < 70 and r_ - g_ > 60:
                        n_ += 1
            return n_

        def type_in(words):
            for k in words:
                guest.sendkey(k)
                time.sleep(0.3)

        keep("empty.png")
        search = at("search", controls)

        def find(words, what):
            mark_ = len(guest.seen)
            click(search[0] + 60, search[1] + 15)
            guest.sendkey("esc")
            time.sleep(0.3)
            type_in(words)
            guest.sendkey("ret")
            return guest.wait_for_line("weather: found ", what, mark_), mark_

        def close_and_open(what):
            # The red light, the window's close, found in its header's row.
            w_, h_, rgb_ = R.parse_ppm(guest.screendump())
            row_ = wy + 23
            red = None

            for x_ in range(wx + ww - 1, wx + ww - 160, -1):
                i_ = (row_ * w_ + x_) * 3
                if rgb_[i_] > 200 and rgb_[i_ + 1] < 130 and rgb_[i_ + 2] < 130:
                    red = x_ - 6
                    break

            mark_ = len(guest.seen)
            ended = None

            if red is not None:
                click(red - wx, 23)
                ended = guest.wait_for_line("(weather) ended", "Weather closed: " + what, mark_)
            mark_ = len(guest.seen)
            run("open weather --source " + source + " --finder " + finder)
            again = guest.wait_for_line("wm: window Weather at ", "Weather again: " + what, mark_)
            kept = guest.wait_for_line(" places: ", "its places: " + what, mark_)
            shown = guest.wait_for_line("weather: showing ", "what it shows: " + what, mark_)
            guest.wait_for_line("weather: controls ", "its controls: " + what, mark_)
            # Where the window is now: the presses below are into it.
            box[:] = [int(v) for v in re.match(r"(\d+),(\d+) (\d+)x(\d+)", again).groups()]
            return ended is not None, kept, shown

        # **The control** (Diego, 6 December 2026: "is not saving my
        # locations"): a place found and shown, never chosen, is not kept -
        # Weather closed and opened again has no places, which is what every
        # place was before choosing one kept it. And the finder's three
        # answers for "montevideo", the city twice, are listed as two.
        #
        # **Waiting, said and drawn** (Diego: "something that says its
        # downloading"): the forecast held back three seconds, the window
        # is looked at inside them - "fetching" in the log, and a spinner
        # over "Getting the forecast for Montevideo..." in the middle of the
        # page with no cards yet. Its control is `found.png`, taken after an
        # answer given at once, which the same test must call not waiting.
        #
        peer.delay = 3
        said["montevideo"], mark = find("montevideo", "the finder's answer for montevideo")
        said["montevideo_answers"] = len(weatherpeer.MONTEVIDEO)
        time.sleep(1)
        said["fetching"] = guest.seen[mark:]
        said["waiting_pic"] = waiting(guest.screendump())
        keep("fetching.png")
        said["fetched_mv"] = guest.wait_for_line("weather: fetched Montevideo", "the held forecast", mark)
        peer.delay = 0
        time.sleep(1)
        said["control"] = close_and_open("nothing chosen")
        wx, wy, ww, wh = box
        time.sleep(1)

        # A place found by name, through the tiles server's finder, shown.
        said["found"], mark = find("paris", "the finder's answer")
        said["peek"] = guest.wait_for_line("weather: fetched Paris", "the found place's forecast", mark)
        said["searches"] = [a for a in peer.asked if a.startswith("/search")]
        said["ls_peek"] = run("ls /Home/Cache/Weather")
        time.sleep(2)
        said["waiting_control"] = waiting(guest.screendump())
        keep("found.png")

        # Chosen - Return, the list having the keys - and so kept.
        mark = len(guest.seen)
        guest.sendkey("ret")
        said["added"] = guest.wait_for_line("weather: added ", "the place chosen and kept", mark)
        guest.wait_for_line("weather: fetched Paris", "the kept place fetched and kept", mark)
        time.sleep(1)
        said["prefs"] = run("cat /Home/Preferences/weather")
        said["ls_added"] = run("ls /Home/Cache/Weather")

        # Closed and opened again: Paris is there, and shown.
        said["reopened"] = close_and_open("Paris chosen")
        wx, wy, ww, wh = box
        time.sleep(2)
        keep("reopened.png")

        # A found place pressed in the list is kept too: Montevideo,
        # Minnesota, the second row under Found.
        said["found_mv"], mark = find("montevideo", "montevideo again")
        time.sleep(1)
        click(100, 46 + 4 + 24 + 35 + 24 + 46 + 23)
        said["pressed"] = guest.wait_for_line("weather: added ", "a found place pressed and kept", mark)
        time.sleep(1)
        said["prefs_two"] = run("cat /Home/Preferences/weather")

        # A word no place is called.
        mark = len(guest.seen)
        click(search[0] + 60, search[1] + 15)
        guest.sendkey("esc")
        time.sleep(0.3)
        type_in("zzz")
        guest.sendkey("ret")
        said["nothing"] = guest.wait_for_line("weather: found nothing", "a search that finds none",
                                              mark) is not None
        guest.sendkey("esc")
        time.sleep(1)

        # The kept place chosen in the sidebar, which takes the keys, and
        # the picture to put beside the drawing.
        mark = len(guest.seen)
        click(100, 46 + 4 + 24 + 17)
        time.sleep(2)
        keep("weather.png")
        ends = re.findall(r"weather: cards end at (\d+), page (\d+)x(\d+)", guest.seen)
        said["outside"] = outside(guest.screendump(), int(ends[-1][0]) if ends else wh)
        said["columns"] = re.findall(r"weather: 48 hours in a card (\d+) wide, (\d+) columns of (\d+), "
                                     r"from (\d+)", guest.seen)
        guest._read_available()
        said["shown"] = (re.findall(r"weather: showing (Paris, [^\r\n]*)", guest.seen) or [""])[-1]

        # Offline: Refresh while Open-Meteo answers 500.
        peer.mode = "500"
        mark = len(guest.seen)
        guest.sendkey("ctrl-r")
        said["offline"] = guest.wait_for_line("weather: showing Paris", "the page after a failed refresh",
                                              mark)
        said["offline_why"] = guest.seen[mark:]
        time.sleep(1)
        keep("offline.png")
        peer.mode = "ok"

        # Remove: Delete, and Return on the sheet.
        mark = len(guest.seen)
        guest.sendkey("delete")
        guest.wait_for_line("weather: asked to remove Paris", "Delete's sheet", mark)
        time.sleep(0.5)
        guest.sendkey("ret")
        said["removed"] = guest.wait_for_line("weather: removed ", "the place removed", mark)
        time.sleep(1)
        said["prefs_after"] = run("cat /Home/Preferences/weather")
        said["ls_after"] = run("ls /Home/Cache/Weather")

        # ---- the IDE's example, opened from its project ----
        session.put(ADOPT.encode(), "/Temporary/adopt.lua")
        said["adopt"] = run("/Temporary/adopt.lua")
        mark = len(guest.seen)
        run("open /Home/Projects/Weather/app.lua --source " + source)
        said["example"] = guest.wait_for_line("wm: window Weather at ", "the example's window", mark)
        said["example_shown"] = guest.wait_for_line("weather: showing ", "the example's page", mark)
        said["example_log"] = guest.seen[mark:]
    finally:
        guest.close()
        peer.shutdown()

    # ---- W2 ----
    fetch = said.get("fetch", "")

    if not re.search(r"^-34\.91,-56\.16: \d+°, [^,]+, feels like", fetch, re.M) \
            or "48 hours, 10 days" not in fetch or "-34.91,-56.16.json" not in said.get("ls", ""):
        fails.append("forecast did not fetch the place, read 48 hours and 10 days and keep it: "
                     "%r, %r" % (fetch[-500:], said.get("ls", "")[-200:]))

    asked = said.get("round_asked") or [""]

    if "latitude=-34.91&longitude=-56.16&" not in asked[0]:
        fails.append("a place given to five decimals was not asked for at two: %r" % asked)

    if "the source answered 500" not in said.get("500", "") \
            or "what was kept" not in said.get("500", "") or "48 hours" not in said.get("500", ""):
        fails.append("a 500 was not said, with the last good forecast read: %r"
                     % said.get("500", "")[-400:])

    if "could not be fetched" not in said.get("half", "") or "what was kept" not in said.get("half", ""):
        fails.append("half an answer was not refused with the last good one kept: %r"
                     % said.get("half", "")[-400:])

    if "48 hours, 10 days" not in said.get("kept", ""):
        fails.append("the kept forecast was not read after a 500 and half an answer: %r"
                     % said.get("kept", "")[-300:])

    # The control: nothing of the library's landed in `precise`; the one made
    # on purpose did, so the check bites.
    if said.get("precise_before"):
        fails.append("the library asked with more than two decimals: %r" % said["precise_before"])

    if "PRECISE asked" not in said.get("precise_run", "") \
            or len(said.get("precise_after", [])) != 1 + len(said.get("precise_before", [])):
        fails.append("the control did not bite: a request with three decimals was not caught: "
                     "%r, %r" % (said.get("precise_run", "")[-200:], said.get("precise_after")))

    # ---- W3 and W4 ----
    if not (said.get("empty") or "").startswith("nothing, no places yet"):
        fails.append("Weather with no places did not say so: %r" % said.get("empty"))

    if not re.match(r"\s*2: Paris \(Ile-de-France, France\); Paris \(Texas, United States\)",
                    said.get("found", "")) or not said.get("searches") \
            or "q=paris" not in said["searches"][-1]:
        fails.append('"paris" did not find two places through the finder: %r, %r'
                     % (said.get("found"), said.get("searches")))

    if "48.86,2.32.json" in said.get("ls_peek", ""):
        fails.append("a found place's forecast was kept before it was chosen: %r" % said.get("ls_peek"))

    if not re.match(r"\s*Paris, 1 places", said.get("added", "")) \
            or "Paris" not in said.get("prefs", "") or "48.86,2.32.json" not in said.get("ls_added", ""):
        fails.append("Return on the found place did not keep Paris and its forecast: %r, %r, %r"
                     % (said.get("added"), said.get("prefs", "")[-300:], said.get("ls_added", "")))

    # One row a place: three answers, the city twice, listed as two.
    if not re.match(r"\s*2: Montevideo \(Uruguay\); Montevideo \(Minnesota, United States\)",
                    said.get("montevideo") or "") or said.get("montevideo_answers") != 3:
        fails.append("the finder's three answers for montevideo were not listed as two places: %r"
                     % said.get("montevideo"))

    # Nothing drawn outside the window, and the hours across their card.
    if said.get("outside", 1) > 3:
        fails.append("orange drawn outside the window: %d pixels beside it" % said.get("outside"))

    cols = said.get("columns") or []

    if not cols or any(int(c) * int(cw) + int(at) < int(w) - 2 for w, c, cw, at in cols):
        fails.append("the 48 hours did not run across their card: %r" % cols[-3:])

    # Waiting: said, drawn, and the control not taken for it.
    log = said.get("fetching", "")
    middle, card = said.get("waiting_pic") or (0, 999)
    c_middle, c_card = said.get("waiting_control") or (0, 0)

    if "weather: fetching Montevideo" not in log \
            or "showing Montevideo, no forecast yet" not in log \
            or "weather: fetched Montevideo" in log:
        fails.append("a forecast held back was not said as being fetched: %r" % log[-600:])

    if not (middle >= 20 and card <= 4):
        fails.append("a forecast held back did not draw the spinner and its words, with no cards: "
                     "middle %d, card %d" % (middle, card))

    if c_card <= 4:
        fails.append("the waiting control did not bite: the page with its forecast looked like "
                     "waiting (card %d, middle %d)" % (c_card, c_middle))

    if not said.get("fetched_mv"):
        fails.append("the held forecast never came")

    # The control: nothing chosen, nothing kept across closing.
    ended, kept, shown = said.get("control") or (False, "", "")

    if not ended or (kept or "") != "none" \
            or not (shown or "").startswith("nothing, no places yet"):
        fails.append("the control did not bite: a place shown and never chosen was there after "
                     "closing: %r, %r, %r" % (ended, kept, shown))

    ended, kept, shown = said.get("reopened") or (False, "", "")

    if not ended or (kept or "") != "Paris" \
            or not (shown or "").startswith("Paris"):
        fails.append("Paris chosen was not there and shown after Weather closed and opened: %r, %r, %r"
                     % (ended, kept, shown))

    if not re.match(r"\s*Montevideo, 2 places", said.get("pressed") or "") \
            or "Minnesota" not in said.get("prefs_two", "") \
            or said.get("prefs_two", "").find("Paris") > said.get("prefs_two", "").find("Montevideo"):
        fails.append("a found place pressed in the list was not kept after Paris: %r, %r"
                     % (said.get("pressed"), said.get("prefs_two", "")[-400:]))

    if not said.get("nothing"):
        fails.append("a word no place is called did not say so")

    if not re.search(r"\d+ columns \(.*\), 10 days, sub \"Updated", said.get("shown", "")):
        fails.append("the kept place did not show its 48 hours and 10 days, updated: %r"
                     % said.get("shown"))

    if "sub \"Offline" not in (said.get("offline") or "") \
            or "could not be fetched" not in said.get("offline_why", ""):
        fails.append("a failed refresh did not keep the forecast and say Offline: %r"
                     % said.get("offline"))

    if not re.match(r"\s*Paris, 1 places", said.get("removed", "")) \
            or "48.86,2.32.json" in said.get("ls_after", "") \
            or "Paris" in said.get("prefs_after", ""):
        fails.append("Delete did not remove Paris, its row and its kept forecast: %r, %r, %r"
                     % (said.get("removed"), said.get("prefs_after", "")[-200:],
                        said.get("ls_after", "")))

    # ---- the IDE's example ----
    if not re.search(r"EXAMPLE README\.md app\.lua weather\.lua; opens app\.lua", said.get("adopt", "")) \
            or not said.get("example") or "Weather" not in said.get("example_log", "") \
            or re.search(r"app\.lua:\d+:", said.get("example_log", "")):
        fails.append("the IDE's Weather example did not copy into a project and open from it: "
                     "%r, %r" % (said.get("adopt", "")[-300:], said.get("example_log", "")[-500:]))

    checks = 23

    if fails:
        print("FAIL: %d of %d checks on Weather:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        return 1

    print("PASS: %d checks on Weather (W2: a place fetched and kept, asked at two decimals, a 500 "
          "and half an answer refused with the last good one read, the control catching a "
          "request at three; W3 and W4: no places said, paris found through the tiles server's "
          "finder and shown without keeping it; montevideo's three answers listed as two; its "
          "forecast held back and the spinner said and drawn, the control an answer given at "
          "once; a place found and never chosen not there after closing and opening (the "
          "control), Return on Paris keeping it and its forecast, there and shown after "
          "closing and opening, a found row pressed kept after it; the 48 hours across their "
          "card and nothing orange outside the cards; none found "
          "said, the 48 hours and 10 days shown, Offline after a failed refresh, Delete removing "
          "it with its forecast; the IDE's example copied into a project and opened from it)"
          % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

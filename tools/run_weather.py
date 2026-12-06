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
the two places it answers are listed under Found, the first shown; Add keeps
it in the settings kit's `weather` and its forecast in the cache; a word no
place is called says so; a refresh while Open-Meteo answers 500 leaves the
forecast shown and says Offline; Delete and Return remove the place, its
row and its kept forecast.

**And the IDE's example** (`tools/examples.py`): `/Kosmos/Examples/Weather`
copied into `/Home/Projects/Weather` as the IDE's New Project copies it,
and its `app.lua` opened from there - the window that opens is Weather's.

The window as it looked is kept in `build/weather/` - `empty.png`,
`found.png`, `weather.png`, `offline.png` - to be put beside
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
        wx, wy, ww, wh = (int(v) for v in re.match(r"(\d+),(\d+) (\d+)x(\d+)", placed).groups())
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

        def type_in(words):
            for k in words:
                guest.sendkey(k)
                time.sleep(0.3)

        keep("empty.png")
        search = at("search", controls)

        # A place found by name, through the tiles server's finder.
        mark = len(guest.seen)
        click(search[0] + 60, search[1] + 15)
        type_in("paris")
        guest.sendkey("ret")
        said["found"] = guest.wait_for_line("weather: found ", "the finder's answer", mark)
        controls2 = guest.wait_for_line("weather: controls ", "the controls with Add", mark)
        said["peek"] = guest.wait_for_line("weather: fetched Paris", "the found place's forecast", mark)
        said["searches"] = [a for a in peer.asked if a.startswith("/search")]
        said["ls_peek"] = run("ls /Home/Cache/Weather")
        time.sleep(2)
        keep("found.png")

        # Add.
        add = at("add", controls2)
        mark = len(guest.seen)
        click(add[0] + 20, add[1] + 15)
        said["added"] = guest.wait_for_line("weather: added ", "Add", mark)
        guest.wait_for_line("weather: fetched Paris", "the added place fetched and kept", mark)
        time.sleep(1)
        said["prefs"] = run("cat /Home/Preferences/weather")
        said["ls_added"] = run("ls /Home/Cache/Weather")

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
        fails.append("a found place's forecast was kept before Add: %r" % said.get("ls_peek"))

    if not re.match(r"\s*Paris, 1 places", said.get("added", "")) \
            or "Paris" not in said.get("prefs", "") or "48.86,2.32.json" not in said.get("ls_added", ""):
        fails.append("Add did not keep Paris and its forecast: %r, %r, %r"
                     % (said.get("added"), said.get("prefs", "")[-300:], said.get("ls_added", "")))

    if not said.get("nothing"):
        fails.append("a word no place is called did not say so")

    if not re.search(r"\d+ columns \(.*\), 10 days, sub \"Updated", said.get("shown", "")):
        fails.append("the kept place did not show its 48 hours and 10 days, updated: %r"
                     % said.get("shown"))

    if "sub \"Offline" not in (said.get("offline") or "") \
            or "could not be fetched" not in said.get("offline_why", ""):
        fails.append("a failed refresh did not keep the forecast and say Offline: %r"
                     % said.get("offline"))

    if not re.match(r"\s*Paris, 0 places", said.get("removed", "")) \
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

    checks = 15

    if fails:
        print("FAIL: %d of %d checks on Weather:" % (len(fails), checks))

        for f in fails:
            print("  " + f)

        return 1

    print("PASS: %d checks on Weather (W2: a place fetched and kept, asked at two decimals, a 500 "
          "and half an answer refused with the last good one read, the control catching a "
          "request at three; W3 and W4: no places said, paris found through the tiles server's "
          "finder and shown without keeping it, Add keeping it and its forecast, none found "
          "said, the 48 hours and 10 days shown, Offline after a failed refresh, Delete removing "
          "it with its forecast; the IDE's example copied into a project and opened from it)"
          % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())

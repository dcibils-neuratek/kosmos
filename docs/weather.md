<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Weather

The weather where you are and in the places you care about: now, the next
48 hours, the next ten days, and a warning when something bad is coming.
Diego, 6 December 2026: "we need a weather app! design it!".

This document is the feature set and the architecture. `docs/weather.html`
is the window, drawn to the Human Interface Guidelines (`hig.md`), and
`docs/weather-architecture.png`, from `docs/weather-architecture.html`, is
the picture of what it stands on. **Designed for Diego to agree; not
built.**

---

## Part 1. What a person can do

1. **See the weather now** at a place: the temperature, what the sky is
   doing in words and as a picture ("Partly cloudy"), what it feels like,
   and today's high and low.
2. **See the next 48 hours**, an hour a column: the time, the picture, the
   temperature with a line joining the hours, and the chance of rain. The
   strip scrolls sideways; sunrise and sunset take a column of their own at
   their minute.
3. **See the next ten days**, a day a row: the day, the picture, the chance
   of rain, the low and the high, and a bar between them placed on the
   ten days' range, so a cold day looks cold beside the others.
4. **Read the details**, each a card: wind (speed, gusts, and where it
   comes from, as an arrow and a word), humidity and the dew point,
   pressure, the UV index now and today's highest, visibility, rain today
   in millimetres, sunrise and sunset with the length of the day, and air
   quality (decision 4).
5. **Keep several places**, listed in the sidebar with each one's picture
   and temperature beside its name. Press one to see it. Drag to put them
   in order; the first is the one the bar shows.
6. **Find a place by name.** Type in the header's search and press Return:
   the places that match are listed in the sidebar under Found, each with
   its region and country, one row a place however often the finder
   answers it. The first is shown, not yet kept; **choosing one - a press,
   or Return with the list's keys - keeps it** at once, written to the
   settings, so it is there when Weather opens again. There is no Add
   (Diego, 6 December 2026: "is not saving my locations", "when i close
   it", "it should save them" - he had seen a place shown and closed the
   window).
7. **Choose the units**: °C or °F; km/h, m/s, mph or knots; hPa, mmHg or
   inHg; mm or inches. Metric until changed. Changing them repaints at once
   and fetches nothing.
8. **Each place in its own time.** The hours of a place on the other side
   of the world are its own hours, said in the header ("14:20 there").
9. **The weather in the bar.** The first place's picture and temperature
   among the strip's indicators, in the bar at the top and in the dock's
   strip alike. A press opens a popup: the place, now, the next six hours,
   today's high and low, and Open Weather.
10. **Warnings.** When the forecast for a kept place shows a thunderstorm,
    heavy rain or snow, freezing rain, very strong gusts, extreme heat or
    cold, or a very high UV index in the next 24 hours, a banner says what,
    where and from when - once for each event - and the place's page opens
    with the warning as its first card. Turned off in ⋮ or in Preferences.
11. **Without the network.** The last forecast of each place is kept on the
    disk and shown with its age ("Offline - from 3 hours ago"); the hours
    already past drop off the strip. Nothing in the window waits for the
    network, ever.
12. **Fresh on its own clock.** Each place is fetched again every 30
    minutes while the desktop runs, and when the window opens on a
    forecast older than 15. Refresh (Ctrl R) fetches now.
13. **Show the place in Maps**, from ⋮.
14. **From the keyboard**: the arrows choose a place in the sidebar, Ctrl F
    goes to the search, Ctrl R refreshes, Ctrl B shows or hides the
    sidebar, Delete removes the chosen place after asking.

**Not in it**, and why:
- **A rain radar map.** It needs a source of radar tiles whose terms allow
  it, and a map layer drawn over the Map Kit. It is written down as a later
  step (*After*, below), so it is not mistaken for forgotten.
- **Where this machine is, found by itself.** Kosmos has no location
  service. A place is chosen by name (decision 3).
- **Official warnings from a weather service.** The source chosen has none;
  the warnings above are read from the forecast and say so (decision 5).

---

## Part 2. Where the data comes from

### 2.1 The sources looked at

| Source | Key or account | Covers | What it gives | Terms |
|---|---|---|---|---|
| **Open-Meteo** (`api.open-meteo.com`) | none | the world | current, hourly and daily forecast to 16 days, WMO weather codes, `timezone=auto`; a geocoding API and an air quality API of the same shape | free for non-commercial use, 10,000 requests a day, data CC BY 4.0 |
| **MET Norway** (`api.met.no`) | none, but a `User-Agent` naming the application and a contact | the world | hourly to about 9 days, its own symbol names | CC BY 4.0; must honour `Expires` and send `If-Modified-Since`; coordinates to 4 decimals at most |
| **NWS** (`api.weather.gov`) | none | the United States only | forecasts and official alerts | public domain |
| **OpenWeatherMap** | a key, from an account | the world | current and forecast | free tier limited; the key would live in the keyring |

### 2.2 Recommended: Open-Meteo

- **No key and no account.** Nothing to sign up for, nothing to keep in the
  keyring, nothing tying the requests to a person.
- **One shape for three questions**: the forecast, place names (if
  decision 2 goes that way) and air quality all answer JSON of the same
  form, and one request gets current, 48 hours and 10 days together.
- **`timezone=auto`** answers with the place's own offset from UTC. That is
  what item 8 needs, and Kosmos's clock has only a fixed offset for this
  machine (`clock.lua`; `timesync.md` adds zones later) - so a place's
  hours come from the source, for that place, and nothing waits on tzdata.
- **Small.** Asked for exactly what the window shows - `forecast_hours=48`,
  `forecast_days=10`, twelve hourly and nine daily fields - the answer is
  about 8 KB.
- **Its terms fit**: Kosmos is a personal, non-commercial project, well under
  the limits (four places, two requests each, every 30 minutes, is 384 a
  day). The data is CC BY 4.0, so the window's foot says "Weather data by
  Open-Meteo.com" (attribution, and a fact).

MET Norway is the second source the library is written to take (2.4): the
same forecast, from a national weather service. It is the one to turn to if
Open-Meteo's terms or service change.

### 2.3 What leaves the machine, and to whom

- **To Open-Meteo, every 30 minutes, for each kept place**: the place's
  latitude and longitude **rounded to two decimals** (about a kilometre,
  enough for a forecast and too coarse for an address), the units fixed to
  metric, and the request's headers - a `User-Agent` naming Kosmos and its
  revision (`http.agent()`), nothing else. With it, as with every server,
  this machine's public address. No cookie, no account, no key.
- **To the place finder, when a person searches**: the words typed, on
  Return only (decision 2).
- **Nothing else**, and nothing about which place is the person's home.
- With the VPN on, both go through it (`vpn.md`).

The page says this in one line of ⋮'s About the Data, with the source named.

### 2.4 Asked, exactly

```
https://api.open-meteo.com/v1/forecast
  ?latitude=-34.91&longitude=-56.16
  &current=temperature_2m,apparent_temperature,relative_humidity_2m,
           weather_code,is_day,wind_speed_10m,wind_direction_10m,
           wind_gusts_10m,pressure_msl,precipitation
  &hourly=temperature_2m,weather_code,precipitation_probability,
          precipitation,wind_speed_10m,wind_gusts_10m,uv_index,
          visibility,dew_point_2m,relative_humidity_2m,is_day,pressure_msl
  &daily=weather_code,temperature_2m_max,temperature_2m_min,
         precipitation_probability_max,precipitation_sum,sunrise,sunset,
         uv_index_max,wind_gusts_10m_max
  &forecast_hours=48&forecast_days=10
  &timezone=auto&timeformat=unixtime
```

`timeformat=unixtime` gives every time as seconds since 1970 in UTC, so the
library compares it with `/Devices/clock` and never parses a date; the
answer's `utc_offset_seconds` turns it into the place's hours for showing.

---

## Part 3. The architecture

### 3.1 Its shape

A **browser window** (`hig.md` 2.1): the places in the sidebar, whose head
says "Weather"; the place's weather on the right.

The header, left to right (`hig.md` 3.1): the sidebar's toggle; the subject,
the place's name, with the sub-line "Updated 12 min ago" or "Offline - from
3 hours ago", and "14:20 there" when the place's offset is not this
machine's - "Updating..." while a fetch is out, Refresh a spinner meanwhile;
the band; Search, "Find a place"; Refresh as an icon tool; ⋮ last. No go
button: a found place is kept by choosing it (feature 6).

**Waiting is said** (Diego, 6 December 2026: "the weather app needs a
'fetching weather data' or something that says its downloading"): a place
with no forecast yet shows the kit's spinner over "Getting the forecast for
Montevideo..." in the page, and a spinner where its temperature goes in the
sidebar; Found says "Searching..." while the finder is asked; a refresh
keeps the forecast shown. Every state is painted as it starts.

The page is cards (`hig.md` 7): the warning when there is one, now, the 48
hours, the ten days, and the details in a grid of cards two or three wide by
the window's width. The foot (`hig.md` 10): "Weather data by
Open-Meteo.com" at its left; at its right, the state of a fetch while one
runs.

⋮ (`hig.md` 4.2):
- **Place**: Find a Place (Ctrl F), Refresh (Ctrl R), Show in Maps, Move
  Up, Move Down, Remove (Delete).
- **View**: Sidebar (Ctrl B), Units ›, Show in the Bar ✓, Warnings ✓.
- **Weather**: About the Data… (the source, its licence, what is sent).
- Foot: Shortcuts.

The empty state, with no place kept: "No places yet" and Find a Place…,
which puts the caret in the search.

### 3.2 Who else wants this - the Weather library

The premise (`CLAUDE.md`, *Kits, servers and drivers supply; applications
orchestrate*): asked of every piece, does another application want it? For
the forecast itself the answer is yes, several times over:

- **the bar** shows the first place's weather, without the window open;
- **Automations** wants a step "stop unless the forecast says rain at
  Montevideo in the next 3 hours" and a trigger "when a weather warning
  comes" (`automations.md`);
- **Xavier** wants to answer "will it rain tomorrow?" (`xavier.md`);
- **Flight** sets its weather and wind by hand (`flight.md` F6, W1 and W2);
  a "Real weather" choice would read the cloud, visibility and wind at the
  airport;
- **Maps** could show the weather on a place's card;
- **Welcome**, the launcher pad, a desktop widget - anything that wants
  "what's it like outside".

So the forecast is **the Weather library**, `user/lib/weather.lua`, one door
for all of them: `use("/Kosmos/Libraries/weather.lua")`. Lua, so a library
by the glossary's words (a kit is C); the premise holds the same. The
application is its first user.

```
local weather = use("/Kosmos/Libraries/weather.lua")

weather.places()                 the kept places, in order: { id, name, region,
                                 country, lat, lon }
weather.forecast(place)          the last forecast kept for it, or nil:
                                 { now, hours[48], days[10], air, offset,
                                   fetched, age } - decoded, metric
weather.fetch(place)             fetch now, keep it, return the forecast or
                                 nil and why (blocks: a worker's or weatherd's)
weather.find(words)              places by name (decision 2)
weather.warnings(forecast)       what the next 24 hours hold that is worth a
                                 warning: { kind, from, to, words }
weather.condition(code, is_day)  "Partly cloudy", "cloud-sun"
weather.show(value, kind, units) "18°", "24 km/h", "1016 hPa"
weather.UNITS                    the choices, for ⋮ and Preferences
```

Every caller reads the same decoded table, so "the temperature now" means
one thing everywhere, and a unit is converted in one function.

### 3.3 Every piece, and who supplies it

| Piece | Supplied by | New? |
|---|---|---|
| The window, header, sidebar, cards, ⋮, the empty state | **`ui.lua`**, the Window Kit, and the window manager's `win:open_menu` | exists |
| The hourly strip's temperature line | **`ui.lua`**'s `gc:polyline`, on gfx's paths (`maps.md` M1) | exists |
| The weather pictures | **Lucide's line icons**, vendored in `assets/icons/lucide/` and rendered by `tools/lineicons.py`: `sun`, `moon`, `cloud`, `cloud-sun`, `cloud-moon`, `cloudy`, `cloud-drizzle`, `cloud-rain`, `cloud-snow`, `cloud-lightning`, `cloud-fog`, `cloud-hail`, `wind`, `droplet`, `gauge`, `sunrise`, `sunset`, `eye`, `thermometer`, `umbrella`, `navigation-2`, `leaf` (air quality), `map` (Show in Maps), `ruler` (Units) | the art exists; the names are added to `lineicons.py`'s list |
| The application's icon | Kosmos's own set, `assets/icons/` | **new**: `weather.png`, 16, 32 and 64 |
| HTTPS | **`http.lua`**, on `netstream.lua`, the Network Kit and the TLS Kit | exists |
| Reading JSON | **`json.lua`**, the system's one JSON reader, strict and bounded | exists |
| Forecast decoded, units, conditions, warnings, the cache | **the Weather library**, `weather.lua` | **new** |
| Asking without the window waiting | **`window:ask`** and its worker (`nowait.md` N3) | exists |
| Fetching while the window is closed, and the warnings | **`weatherd`**, a background program the desktop starts, as it starts `maild` and `autod` | **new**, Lua |
| Being told a forecast changed | **folder watches** (`pulses.md` P4): `/Home/Cache/Weather` pulses whoever watches it | exists |
| Places by name | the **`tiles` server's `FIND`** (`tileproto.h`, Nominatim), or Open-Meteo's geocoding through the library (decision 2) | exists, or a function in the new library |
| The places, the units, the switches | **`prefs.lua`**, as `weather`; Preferences shows the units and Warnings (`settings.lua`) | exists; a few rows added |
| The banner | **`notify.lua`**, `/Notifications`; Do Not Disturb is the server's | exists |
| The bar's picture, temperature and popup | **`indicators.lua`**, read by the Deskbar and the dock's strip | exists; one indicator added |
| Show in Maps | **Maps**, opened with the place (`open maps --at lat,lon`) | exists; the `--at` word may be new |
| A key for the source | none needed; the **keyring** stays out of it | - |

**New, in all**: one Lua library, one Lua background program, one Lua
application, one application icon, a list of icon names, an indicator, and
a few rows in Preferences. No server, no C, no protocol header. The kernel,
the servers and the kits are untouched.

### 3.4 What crosses where

- **No stream.** A forecast is a one-shot answer of about 8 KB, asked
  twice an hour: a message's kind of thing by `CLAUDE.md`'s rate test. It
  arrives over the network server's shared rings, as every connection
  does.
- **The forecast lives on the disk**, in `/Home/Cache/Weather/` - the
  folder an application each `layout.md` gives what can be fetched again:
  `<id>.json`, the source's answer exactly as it came, and
  `<id>.air.json`. The id is the place's rounded coordinates
  (`-34.91,-56.16`), so the same place kept twice is one file. A file is
  written whole, beside, and renamed over the old one, so a reader never
  sees half of one; a failed fetch leaves the last good file where it is.
- **Being told**: whoever wrote the file, the folder watch pulses the
  window, the bar and `autod`, which read it. A pulse says only that
  something changed.
- **The places and units** are a table in `/Home/Preferences/weather`.
- **Warnings already said** are kept there too, by place and event, so a
  restart does not say one again.

### 3.5 C or Lua

All Lua. Each piece fails both of `CLAUDE.md`'s questions for C: nothing
here is a loop over bytes (an 8 KB answer, read by `json.lua`, twice an
hour), and nothing sits where a collector pause would be felt (no deadline
anywhere; the bar reads a file only when told). JSON from outside is read
most safely where nothing can overflow, which is why `json.lua` is Lua.

`weatherd` answers nobody, so it is no server: it writes files and others
read them, as `maild` does. Nobody's timing depends on it.

### 3.6 The busiest path, and where the time goes

**Opening the window, or pressing a place**, is the path a person feels:

1. Draw at once from what is in memory, or the empty cards if nothing is
   (`hig.md` 15).
2. On the window's worker (`window:ask`): read `<id>.json` (8 KB, one
   `fs.read`) and decode it - `json.decode`, then the library's pass that
   turns the parallel arrays into 48 hours and 10 days and converts nothing
   yet (the table is metric; units are applied when drawn).
3. The worker's answer arrives as an event; the page paints.
4. If the forecast is older than 15 minutes, the worker fetches - a name
   looked up, a TLS handshake, one GET - writes the file, and the folder's
   pulse repaints the page. The sub-line says "Updating…" meanwhile.

Expected, to be measured in W1 and W3: decoding 8 KB of JSON in Lua is a
few milliseconds on the M700, on the worker; the fetch is network time,
hundreds of milliseconds, on the worker too. **The window's own thread does
neither.** A repaint draws 48 columns of a picture and two numbers, ten
rows, and up to nine cards - text and line icons the kit already draws, and
one polyline of 48 points. If decoding turns out to be the slow part, the
library keeps the decoded table in memory by file and modification time,
so a second press on a place decodes nothing.

**The bar** reads the first place's file when the folder pulses, decodes it
once, and draws a picture and a number from then on. A repaint touches
neither the disk nor the network.

**`weatherd`** wakes every 30 minutes (with up to two minutes of jitter, so
machines do not all ask on the hour), fetches each place in turn, writes,
and reads `weather.warnings` for each forecast it wrote.

### 3.7 Warnings, read from the forecast

Each is a rule over the next 24 hours of a forecast, in the library, the
same for the window, the banner and Automations:

| Kind | When |
|---|---|
| Thunderstorm | a weather code of 95, 96 or 99 in any hour |
| Heavy rain | 10 mm or more in an hour, or 50 mm or more in 24 hours |
| Snow | a snow code (71-77, 85, 86) and 5 cm or more in 24 hours |
| Freezing rain | a code of 56, 57, 66 or 67 |
| Strong wind | gusts of 75 km/h or more |
| Heat | 35 °C or more |
| Cold | -10 °C or less |
| UV | an index of 8 or more |

A banner says the kind, the place and from when: "Thunderstorms in
Montevideo from 15:00". It is said once for each place, kind and day, and
the banner's press opens Weather on that place. These are numbers to tune
by living with them, and the banner says the warning is from the forecast.

---

## Part 4. Decisions - agreed

**Agreed 6 December 2026, all eight as recommended** (Diego: "Weather app mockup is perfect. Yes to all").

1. **The source.** Open-Meteo (no key, no account, worldwide, one request
   for everything shown, CC BY 4.0, free for non-commercial use), MET
   Norway (no key, a national weather service, a `User-Agent` with a
   contact and its caching rules), or OpenWeatherMap (a key in the
   keyring). *Recommended: Open-Meteo, with MET Norway as the second source
   the library can take if it is ever needed.*

2. **Finding a place by name.** (a) The `tiles` server's `FIND`, which asks
   Nominatim and already serves Maps' search - one door for place names in
   Kosmos, its answers the same as Maps'; Weather would declare `kosmos:
   needs tiles`. (b) Open-Meteo's geocoding API, through the Weather
   library - the same source as the forecast, and it answers with
   population, so "Paris" puts the French one first. *Recommended: (a)*.
   A second way to look up a place would be a second copy of something that
   exists, and Maps' finder can learn to rank by importance, which
   Nominatim returns.

3. **A place for "here".** (a) Only places chosen by name. (b) Also
   Date & Time's city, once `timesync.md` T6 lets a person choose one from
   the tz database's list - its coordinate is coarse and choosing it sends
   nothing. (c) This machine's place guessed from its network address by a
   web service. *Recommended: (a) now, (b) when T6 is built*, offered as
   the first place on a new `/Home`; never (c) without a person asking,
   since it tells another service where the machine is.

4. **Air quality.** A card from Open-Meteo's air quality API (the European
   AQI and PM2.5, from CAMS) at one more request a place, or left out.
   *Recommended: in, as W7*, after the rest works.

5. **Warnings.** (a) Read from the forecast by the rules in 3.7, said as
   such. (b) Also official warnings, one source per region - NWS in the
   United States, MeteoAlarm in Europe, MET Norway's MetAlerts in Norway -
   each a source of its own to read and test. *Recommended: (a) in W5; (b)
   later, a region at a time, when somebody lives under it.*

6. **The big temperature.** The type scale's largest step is display, 28
   (`hig.md` 11a). The temperature now reads best larger; the drawing uses
   56. (a) Add a step, "figure", 56, for one number that is a window's
   point - Weather now, the Clock later - or (b) keep display, 28.
   *Recommended: (a)*, added to `hig.md` 11a and `theme.scale` in W3 so it
   is the scale's, used through `ui.type("figure")`.

7. **The bar.** The weather among the strip's indicators: on by default
   once a place is kept, off by default, or not at all. *Recommended: on
   once a place is kept*, with Show in the Bar in ⋮ and Preferences to turn
   it off; nothing shows before a place exists.

8. **When it is built.** Release 1 is Wi-Fi, Bluetooth and the agreed
   queue. *Recommended: after Wi-Fi and Bluetooth, in Release 1*: it
   builds only on pieces that exist, it is small, and a public release is
   better for an application people open every day.

---

## Part 5. Steps

Each step ends in a permanent test with a control: a deliberately wrong
input or a broken piece that the test has to catch, so a passing test is
known to bite. The guest suites never touch the internet: **`tools/weatherpeer.py`**,
a small HTTP server on the Mac, answers Open-Meteo's two paths with fixed,
made-up JSON from `tools/weather/` - a mild day, a thunderstorm, a
snowstorm, a place on the other side of the world - and keeps what it was
asked, as `run_maps.py` serves a made-up Nominatim. The library takes its
source's address from the settings, so a suite points it at the peer.
Each suite names its subjects in `tools/suite_subjects.py`, and fits the
gate's budget.

- **W1 - the Weather library, reading.** `weather.lua`: the answer decoded
  into now, 48 hours and 10 days; conditions and pictures from WMO codes,
  day and night; units; the place's hours from its offset; `warnings` by
  3.7. Held on the Mac by `tools/test_weather.lua` against the fixtures.
  *Controls*: a fixture whose hourly arrays differ in length, one with a
  code the table lacks, and one missing `current` are each refused with a
  sentence; a fixture one degree under the heat rule warns nothing and
  one degree over warns once.

- **W2 - fetching and the cache.** `weather.fetch`: the request of 2.4,
  coordinates rounded to two decimals, the file written beside and renamed,
  the last good one kept on a failure; and a program, `weather <place>`,
  that prints the forecast at the prompt. Held by `x86-weather`'s first
  half: the peer checks every request it gets. *Controls*: the peer answers
  500, then half a JSON - the file keeps its last good forecast and its age
  grows; and the peer fails the suite on a coordinate with more than two
  decimals, proved by one asked for that way on purpose.

- **W3 - the window.** `user/bin/apps/weather.lua` to `weather.html`
  detail by detail (`CLAUDE.md`, *built to its mockup*): the sidebar, the
  header, now, the 48 hours with its line, the ten days with their bars,
  the details' cards, ⋮, the empty state, the foot; the icon; the figure
  step (decision 6). Held by `tools/run_weather.py`, a display suite, with
  the window put beside its page. *Controls*: the peer stopped - the page
  shows the last forecast with "Offline" and its age; and the peer made to
  answer after ten seconds - the window keeps answering presses
  meanwhile, which the gate's "a window that waits" lines check
  (`nowait.md` N1).

- **W4 - places.** Search, Found, Add, Remove, the order, kept in
  `/Home/Preferences/weather` (decision 2's finder; `run_maps.py`'s made-up
  Nominatim answers). *Controls*: a search with no match shows "No places
  called that" and keeps nothing; a place removed is gone after the window
  is opened again, and its cache file with it.

- **W5 - `weatherd` and warnings.** Started with the desktop; each place
  every 30 minutes and on a press of Refresh; the folder's pulse; a banner
  for each new warning. *Controls*: the peer serves the thunderstorm twice -
  one banner, never two; Warnings off - none; the warning gone from the
  forecast and back the next day - said again.

- **W6 - the bar.** The indicator in `indicators.lua`, drawn by the
  Deskbar and the dock's strip, and its popup. *Controls*: no place kept -
  no indicator and no gap; the forecast file rewritten with another
  temperature - the bar shows it after the pulse and without a repaint
  asking the disk (the suite counts the bar's reads).

- **W7 - air quality** (decision 4): the second request and its card.
  *Control*: the air answer failing leaves the forecast drawn and the card
  saying "Not available", the rest of the page unchanged.

### After

- **Automations**: the step "stop unless the forecast…" and the trigger
  "when a weather warning comes", both on `weather.warnings`
  (`automations.md`).
- **Flight**: a Real Weather choice in the pause sheet - cloud, visibility
  and wind at the airport, from `weather.fetch` of its coordinates.
- **Xavier**: the weather as something it can read when asked.
- **A rain radar**: radar tiles drawn over the Map Kit, in Weather and in
  Maps, once a source whose terms allow it is found; the `tiles` server
  already fetches picture tiles by `{z}/{x}/{y}`.
- **Official warnings**, a region at a time (decision 5 b).

## Part 6. The code as an example, and what it learned

**Weather is the IDE's example** (⋮ → New Project → Examples → Weather),
copied byte for byte from `user/bin/apps/weather.lua` and
`user/lib/weather.lua` by `tools/examples.py`, so the example and the
application are one copy. Diego, 6 December 2026, opening it there: "Is
not very human friendly to read and learn", "it should preseve indentaions,
and good practices for variable naming conventions and comments for the
reader", "right now is very machhine oriented".

The IDE showed the indentation faithfully: its editor places every column
on a monospace cell, and a line two levels in starts exactly four cells in
(measured on a screendump of `app.lua`, 14 pixels a level at the default
size). What read as machine-oriented was the code. So both files were
rewritten for a reader learning from them, with the behaviour, the windows
and every `weather:` line the suite reads kept exactly:

- each opens with a tour - what it does, its sections in order, and the
  techniques to look for: the worker so the window never waits, the cache
  on disk, the kit's header and sidebar, the chart, the layout that stacks,
  the settings, forward declarations;
- names say what they hold (`forecast`, `place`, `place_state`,
  `first_hour_column`), constants are UPPER_CASE with their unit, and the
  numbered sections match the tour;
- one statement a line, and the clever one-liners turned into plain lines.

The dated history that lived in the comments is kept here instead:

- **Drawn in the card's own coordinates.** `g:push` moves the origin as
  well as the clip. The 48 hours once drew at the page's coordinates inside
  a push to the card, and on the M700 (6 December 2026) the columns began a
  card's width to the right and their chance of rain fell off the bottom.
- **One index each.** `t[#t + 1], t[#t + 1] = x, y` works out both indices
  before storing either, so x and y went to one slot and the sun's arc drew
  as a diagonal off its card (the M700, the same day).
- **The window fits the screen.** At 1280 by 800 there are 766 pixels under
  the bar and the window opens 40 down, so the drawing's 790 put the foot
  off the screen's bottom; the window takes the work area's room when that
  is less.
- **One row a place.** A finder answers a city and the boundary around it
  as two results - "Montevideo, Uruguay" twice, on the M700 on 6 December
  2026 - and `weather.found` lists them as one.
- **Choosing keeps, and waiting is said** - Part 1's item on places and
  3.1's spinner, both from that evening on the M700.

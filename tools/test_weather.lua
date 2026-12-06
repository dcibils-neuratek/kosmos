-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Weather library, held on this computer with no machine booted
-- (`docs/weather.md` W1): Open-Meteo's answer read into now, 48 hours and
-- ten days; the sky in words and pictures, day and night; the units; the
-- place's own hours; the warnings of 3.7; and the places kept.
--
--   build/host/lua tools/test_weather.lua
--
-- The answers are `tools/weather/*.json`, made up in Open-Meteo's exact
-- shape by `tools/weatherfixtures.py` at 6 December 2026, 20:00 UTC.
--
-- **The controls are checks here**, each a fixture that must be refused or a
-- rule that must not fire: an hourly array a value short, a weather code
-- WMO does not list and an answer with no `current` are each refused with a
-- sentence; a day one degree under the heat rule warns of nothing, and one
-- degree over warns once.

local FIXED = 1796587200                   -- tools/weatherfixtures.py's FIXED
local NOW = FIXED + 20 * 60                -- 17:20 in the city of the south

local disk = {}                            -- path -> text or table
local attrs = {}                           -- path -> { modified, size }

fs = {
  read = function(path)
    if path == "/Devices/clock" then return { epoch = NOW } end
    return disk[path]
  end,
  write = function(path, v)
    disk[path] = v
    attrs[path] = { kind = "file", modified = NOW, size = type(v) == "string" and #v or 0 }
    return true
  end,
  getattr = function(path)
    if path == "/Home" or path == "/Home/Cache" or path == "/Home/Cache/Weather"
       or path == "/Home/Preferences" then
      return { kind = "directory" }
    end
    return attrs[path]
  end,
  send = function(path, msg)
    if msg.type == "delete" then
      disk[path], attrs[path] = nil, nil
      return true
    end
    if msg.type == "rename" then
      if attrs[msg.to] then return nil, "taken" end
      disk[msg.to], attrs[msg.to] = disk[path], attrs[path]
      disk[path], attrs[path] = nil, nil
      return true
    end
    if msg.type == "mkdir" then return true end
    return { ok = true }
  end,
}

-- The Network Kit's HTTP, answering whatever `answer` holds.
local answer, asked = nil, {}
local http_stub = {
  get = function(url) asked[#asked + 1] = url; return answer and answer.reply, answer and answer.why end,
  parse = function(reply) return reply.status, {}, reply.body end,
}

use = use or function(path)
  if path == "/Kosmos/Libraries/http.lua" then return http_stub end
  return dofile((path:gsub("^/Kosmos/Libraries/", "user/lib/")))
end

local weather = dofile("user/lib/weather.lua")

local checks, failed = 0, 0

local function check(ok, what)
  checks = checks + 1

  if not ok then
    failed = failed + 1
    print("not ok - " .. what)
  end
end

local function fixture(name)
  local f = assert(io.open("tools/weather/" .. name .. ".json", "rb"))
  local t = f:read("a")

  f:close()
  return t
end

local function timed(fn)
  local t0 = os.clock()
  local a, b = fn()

  return a, b, (os.clock() - t0) * 1000
end

-- ---- W1: an answer read ----
local mild, why, ms = timed(function() return weather.decode(fixture("mild"), NOW) end)

check(mild ~= nil, "the mild day was not read: " .. tostring(why))
mild = mild or { now = {}, hours = {}, days = {} }

check(#mild.hours == 48, ("48 hours, not %d"):format(#mild.hours))
check(#mild.days == 10, ("10 days, not %d"):format(#mild.days))
check(mild.offset == -10800, "the place's offset is not -3 hours: " .. tostring(mild.offset))
check(mild.now.temp == 26.6 and mild.now.code == 2 and mild.now.is_day == 1,
      "now is not 26.6 degrees, partly cloudy, by day")
check(mild.now.feels == 27.6 and mild.now.wind_from == 45 and mild.now.gusts == 22,
      "feels like, the wind's direction and its gusts were not read")
check(mild.hours[1].time == FIXED and mild.hours[48].time == FIXED + 47 * 3600,
      "the hours do not run from the first to the 48th")
check(mild.hours[2].chance == 5 and mild.hours[2].uv ~= nil and mild.hours[2].visibility == 24140,
      "an hour's chance of rain, UV and visibility were not read")
check(mild.days[1].sunrise and mild.days[1].sunset and mild.days[1].high == 26.6,
      "a day's sunrise, sunset and high were not read")
check(mild.age == 5 * 60, "the age is not five minutes past the answer's time: " .. tostring(mild.age))

-- ---- the sky ----
local words, icon = weather.condition(2, 1)

check(words == "Partly cloudy" and icon == "cloud-sun", "2 by day is not partly cloudy, cloud-sun")
words, icon = weather.condition(2, 0)
check(icon == "cloud-moon", "2 by night is not cloud-moon: " .. tostring(icon))
check(select(2, weather.condition(0, 0)) == "moon" and select(2, weather.condition(0, 1)) == "sun",
      "a clear sky is not the sun by day and the moon by night")
check(select(2, weather.condition(95, 1)) == "cloud-lightning", "95 is not a storm's picture")
check(select(2, weather.condition(73, 1)) == "cloud-snow", "73 is not snow's picture")
check(select(2, weather.condition(3, 0)) == "cloudy", "overcast is the same by night")

for code in pairs(weather.SKY) do
  local _, pic = weather.condition(code, 1)
  local _, dark = weather.condition(code, 0)

  check(type(pic) == "string" and type(dark) == "string", "code " .. code .. " has no picture")
end

-- ---- units ----
local metric = weather.METRIC
local us = { temperature = "F", wind = "mph", pressure = "inHg", rain = "in" }

check(weather.show(18.4, "temperature", metric) == "18\u{b0}", "18.4 C is not 18°")
check(weather.show(-2.6, "temperature", metric) == "-3\u{b0}", "-2.6 C is not -3°")
check(weather.show(20, "temperature", us) == "68\u{b0}", "20 C is not 68° F")
check(weather.show(24, "wind", metric) == "24 km/h", "24 km/h")
check(weather.show(36, "wind", { wind = "ms" }) == "10 m/s", "36 km/h is not 10 m/s")
check(weather.show(32.2, "wind", us) == "20 mph", "32.2 km/h is not 20 mph")
check(weather.show(37.04, "wind", { wind = "kn" }) == "20 kn", "37 km/h is not 20 knots")
check(weather.show(1016.2, "pressure", metric) == "1016 hPa", "1016 hPa")
check(weather.show(1013.25, "pressure", { pressure = "mmHg" }) == "760 mmHg", "1013 hPa is not 760 mmHg")
check(weather.show(1013.25, "pressure", us) == "29.92 inHg", "1013 hPa is not 29.92 inHg")
check(weather.show(25.4, "rain", us) == "1.00 in", "25.4 mm is not an inch")
check(weather.show(0.4, "rain", metric) == "0.4 mm" and weather.show(18, "rain", metric) == "18 mm",
      "rain in mm is not 0.4 and 18")
check(weather.show(24140, "visibility", metric) == "24 km", "24140 m is not 24 km")
check(weather.show(24140, "visibility", us) == "15 mi", "24140 m is not 15 miles")
local _, n, u = weather.show(19, "wind", metric)
check(n == "19" and u == "km/h", "the number and the unit apart: " .. tostring(n) .. " " .. tostring(u))
check(weather.compass(45) == "northeast" and weather.compass(350) == "north"
      and weather.compass(225) == "southwest", "the compass words")
check(weather.uv_word(7) == "High" and weather.uv_word(8) == "Very high", "UV words")

-- ---- the place's own hours ----
check(weather.hm(FIXED, mild) == "17:00", "20:00 UTC is not 17:00 in the south: " .. weather.hm(FIXED, mild))
local far = assert(weather.decode(fixture("far"), NOW))
check(weather.hm(FIXED, far) == "5:00", "20:00 UTC is not 5:00 in the far city: " .. weather.hm(FIXED, far))
check(weather.day_name(mild.days[1].time, mild, NOW) == "Today", "the first day is not Today")
check(weather.day_name(mild.days[2].time, mild, NOW) == "Mon", "7 December 2026 is not a Monday")
check(weather.day_name(far.days[1].time, far, NOW) == "Today", "the far city's first day is not its today")

-- The strip: an hour gone drops off, and sunset sits at its minute.
local strip = weather.strip(mild, FIXED + 2 * 3600 + 60)
check(strip[1].kind == "hour" and strip[1].time == FIXED + 2 * 3600 and strip[1].first,
      "the strip does not begin at the hour under way")
check(#weather.ahead(mild, FIXED + 2 * 3600 + 60) == 46, "two hours gone do not drop off")
local sunset

for i, c in ipairs(strip) do
  if c.kind == "sunset" and not sunset then sunset = i end
end

check(sunset and weather.hm(strip[sunset].time, mild) == "19:58"
      and strip[sunset - 1].time == strip[sunset].time - 58 * 60,
      "sunset is not a column of its own at 19:58, after the 19:00 hour")

-- ---- warnings ----
check(#weather.warnings(mild, NOW) == 0, "the mild day warns of something")

local storm = assert(weather.decode(fixture("storm"), NOW))
local kinds = {}

for _, w in ipairs(weather.warnings(storm, NOW)) do kinds[w.kind] = w end

check(kinds.storm and kinds.storm.words == "Thunderstorms from 19:00",
      "the storm does not warn of thunderstorms from 19:00: "
      .. tostring(kinds.storm and kinds.storm.words))
check(kinds.storm and weather.hm(kinds.storm.to, storm) == "0:00",
      "the thunderstorms do not end at midnight")
check(kinds.rain ~= nil, "12 mm in an hour does not warn of heavy rain")
check(kinds.wind ~= nil, "gusts to 80 do not warn of strong wind")
check(kinds.heat == nil and kinds.uv == nil, "the storm warns of heat or UV")

local snow = assert(weather.decode(fixture("snow"), NOW))
kinds = {}
for _, w in ipairs(weather.warnings(snow, NOW)) do kinds[w.kind] = true end
check(kinds.snow and kinds.cold, "heavy snow at -12 does not warn of snow and cold")

local h34 = assert(weather.decode(fixture("heat34"), NOW))
local h36 = assert(weather.decode(fixture("heat36"), NOW))
local w34, w36 = weather.warnings(h34, NOW), weather.warnings(h36, NOW)
check(#w34 == 0, "34 degrees, a degree under the rule, warns: " .. tostring(w34[1] and w34[1].words))
check(#w36 == 1 and w36[1].kind == "heat",
      "36 degrees, a degree over the rule, does not warn of heat once")

-- An hour beyond the next 24 is not today's warning.
check(#weather.warnings(h36, FIXED + 21 * 3600 + 1) == 0,
      "an hour gone by is still warned of")

-- ---- the controls: refused with a sentence ----
local refused = {
  { "ragged", "the hourly forecast's uv_index has 47 values for 48 times" },
  { "badcode", "hour 10 has the weather code 42, which WMO does not list" },
  { "nocurrent", "the answer has no weather now" },
}

for _, r in ipairs(refused) do
  local got, said = weather.decode(fixture(r[1]), NOW)

  check(got == nil and said == r[2], ("%s was not refused with %q: %s"):format(r[1], r[2], tostring(said)))
end

check(weather.decode("{\"latitude\": 1,", NOW) == nil, "half an answer was not refused")
check(weather.decode("", NOW) == nil, "nothing was not refused")

-- ---- what is asked ----
local address = weather.address({ lat = -34.90567, lon = -56.1645 }, "http://10.0.2.2:8000/")
check(address:find("^http://10.0.2.2:8000/v1/forecast%?latitude=%-34.91&longitude=%-56.16&") ~= nil,
      "the coordinates are not rounded to two decimals: " .. address)
check(address:find("forecast_hours=48&forecast_days=10&timezone=auto&timeformat=unixtime", 1, true)
      ~= nil, "48 hours, 10 days, the place's zone and unix times are not asked for")
check(weather.id(0.001, -0.004) == "0.00,0.00", "a coordinate near zero is -0.00")

-- ---- places, kept in the settings ----
local list = weather.add({ name = "Montevideo", region = nil, country = "Uruguay", lat = -34.9059, lon = -56.1913 })
check(list and #list == 1 and list[1].id == "-34.91,-56.19", "a place was not kept")
weather.add({ name = "Tokyo", country = "Japan", lat = 35.68, lon = 139.69 })
local _, again = weather.add({ name = "Montevideo again", lat = -34.91, lon = -56.19 })
check(again == false and #weather.places() == 2, "the same place was kept twice")
weather.move("35.68,139.69", -1)
check(weather.places()[1].name == "Tokyo", "Move Up did not put Tokyo first")
check(select(2, weather.move("35.68,139.69", -1)) == false, "the first moved further up")

-- The cache: a forecast kept, read back, and gone with its place.
disk[weather.path("-34.91,-56.19")] = fixture("mild")
attrs[weather.path("-34.91,-56.19")] = { kind = "file", modified = NOW - 12 * 60, size = 5395 }
local kept = weather.forecast({ id = "-34.91,-56.19" }, NOW)
check(kept and kept.age == 12 * 60, "a kept forecast's age is not 12 minutes: " .. tostring(kept and kept.age))
check(weather.age_words(12 * 60) == "12 min ago" and weather.age_words(3 * 3600) == "3 hours ago",
      "the age in words")
weather.remove("-34.91,-56.19")
check(#weather.places() == 1 and not fs.getattr(weather.path("-34.91,-56.19")),
      "a place removed kept its cache file or its row")

-- Fetched: kept on the disk; a found place's peek keeps nothing; a broken
-- answer, a 500 and no network leave the last good file where it was.
local mvd = { id = "-34.91,-56.16", name = "Montevideo", lat = -34.91, lon = -56.16 }
local mvd_path = weather.path(mvd.id)
answer = { reply = { status = 200, body = fixture("mild") } }
local peeked = weather.peek_job({ place = mvd, source = "http://peer", now = NOW })
check(peeked.forecast and peeked.forecast.age == 0 and not fs.getattr(mvd_path),
      "a peek at a found place kept a file, or had no forecast")
local got = weather.fetch_job({ place = mvd, source = "http://peer", now = NOW })
check(got.forecast and got.fetched and disk[mvd_path] == fixture("mild"), "a fetch did not keep its answer")
check(asked[#asked]:find("^http://peer/v1/forecast%?latitude=%-34.91&longitude=%-56.16&") ~= nil,
      "the fetch asked " .. tostring(asked[#asked]))
answer = { reply = { status = 200, body = fixture("mild"):sub(1, 900) } }
check(not weather.fetch(mvd, { source = "http://peer", now = NOW }) and disk[mvd_path] == fixture("mild"),
      "half an answer replaced the good one")
answer = { reply = { status = 500, body = "" } }
local _, why500 = weather.fetch(mvd, { source = "http://peer", now = NOW })
check(why500 == "the source answered 500" and disk[mvd_path] == fixture("mild"), "a 500: " .. tostring(why500))
answer = { why = "no route" }
local _, whynet = weather.fetch(mvd, { source = "http://peer", now = NOW })
check(tostring(whynet):find("couldn't reach") and disk[mvd_path] == fixture("mild"), "no network: " .. tostring(whynet))
check(not fs.getattr(mvd_path .. ".part"), "a .part was left behind")

check(weather.settings().units.temperature == "C" and weather.settings().source == weather.SOURCE,
      "metric and Open-Meteo are not the defaults")

if failed > 0 then
  print(("FAIL: %d of %d checks on the Weather library"):format(failed, checks))
  os.exit(1)
end

print(("PASS: %d checks on the Weather library (an answer read into 48 hours and 10 days in "
       .. "%.1f ms, the sky by day and night, the units, the place's own hours, the strip with "
       .. "sunset at its minute, the warnings of 3.7, three broken answers refused, the "
       .. "coordinates rounded, the places kept, fetched and peeked, a broken answer never kept)"):format(checks, ms))

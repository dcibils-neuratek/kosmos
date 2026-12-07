-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Weather library: one door to the forecast, for whoever wants it
-- (`docs/weather.md` 3.2) - the Weather window first, then the bar,
-- Automations, Xavier and Flight.
--
--   local weather = use("/Kosmos/Libraries/weather.lua")
--
--   weather.places()                 the kept places, in order: { id, name,
--                                    region, country, lat, lon }
--   weather.forecast(place [, now])  the last forecast kept for it, or nil
--                                    and why: { now, hours, days, offset,
--                                    zone, fetched, age } - decoded, metric
--   weather.fetch(place [, opts])    fetch now, keep it, and the forecast -
--                                    or nil and why. It waits on the
--                                    network: a worker's call, never a
--                                    window's (`window:ask`)
--   weather.decode(text [, now])     Open-Meteo's answer read, or nil and a
--                                    sentence saying what was wrong
--   weather.warnings(forecast [, now])  the next 24 hours' warnings:
--                                    { kind, title, from, to, words }
--   weather.condition(code, is_day)  "Partly cloudy", "cloud-sun"
--   weather.show(value, kind, units) "18°", "24 km/h", "1016 hPa" - and
--                                    the number and the unit apart
--   weather.UNITS                    the choices, for the dots and
--                                    Preferences
--
-- **Open-Meteo** (decision 1): no key and no account, the world, current,
-- 48 hours and 10 days in one request of about 8 KB, `timezone=auto` for
-- the place's own hours, and `timeformat=unixtime` so that every time is
-- seconds since 1970 in UTC - compared with `/Devices/clock`, never parsed
-- as a date. The request is exactly `weather.md` 2.4's.
--
-- **What leaves the machine** (2.3): the place's latitude and longitude
-- rounded to two decimals - about a kilometre, enough for a forecast and too
-- coarse for an address - the fields asked for, and `http.lua`'s headers.
-- No key, no cookie, nothing saying which place is home.
--
-- **The table is metric**, as the source sends it, and a unit is applied
-- only where a number is shown (`weather.show`), so changing the units
-- repaints and fetches nothing, and "the temperature now" means one thing
-- in every caller.
--
-- **The cache** is `/Home/Cache/Weather/<id>.json`, the source's answer as
-- it came: the id is the place's rounded coordinates (`-34.91,-56.16`), so
-- the same place kept twice is one file. A fetch is decoded before it is
-- kept, so an answer cut short or broken leaves the last good one where it
-- was; and it is written beside and put in place by a rename, so a reader
-- never sees half of one. Kosmos's rename does not replace, so the old file
-- goes first - for that instant there is no file, and a reader keeps what
-- it had, which is what an absent file means anyway.
--
-- Lua, not C (3.5): an 8 KB answer twice an hour, read by `json.lua`, and
-- no deadline anywhere. JSON from outside is read most safely where nothing
-- can overflow.

local weather = {}

local json, http, prefs, files, clock          -- each when first wanted

local function lib(name) return use("/Kosmos/Libraries/" .. name .. ".lua") end

weather.SOURCE = "https://api.open-meteo.com"
weather.CACHE = "/Home/Cache/Weather"
weather.FRESH = 15 * 60          -- a window opened on an older one fetches
weather.EVERY = 30 * 60          -- and each place is fetched this often

--------------------------------------------------------------------------
-- The settings: the places, the units, the source, the two switches.
--------------------------------------------------------------------------

weather.UNITS = {
  { key = "temperature", name = "Temperature",
    choices = { { id = "C", text = "\u{b0}C" }, { id = "F", text = "\u{b0}F" } } },
  { key = "wind", name = "Wind",
    choices = { { id = "kmh", text = "km/h" }, { id = "ms", text = "m/s" },
                { id = "mph", text = "mph" }, { id = "kn", text = "knots" } } },
  { key = "pressure", name = "Pressure",
    choices = { { id = "hPa", text = "hPa" }, { id = "mmHg", text = "mmHg" },
                { id = "inHg", text = "inHg" } } },
  { key = "rain", name = "Rain",
    choices = { { id = "mm", text = "mm" }, { id = "in", text = "inches" } } },
}

weather.METRIC = { temperature = "C", wind = "kmh", pressure = "hPa", rain = "mm" }

-- The settings kit's `weather`, its defaults filled in.
function weather.settings()
  prefs = prefs or lib("prefs")

  local s = prefs.read("weather")

  if type(s.places) ~= "table" then s.places = {} end
  if type(s.units) ~= "table" then s.units = {} end

  for k, v in pairs(weather.METRIC) do
    if type(s.units[k]) ~= "string" then s.units[k] = v end
  end

  if type(s.source) ~= "string" or s.source == "" then s.source = weather.SOURCE end
  if s.bar == nil then s.bar = true end
  if s.warnings == nil then s.warnings = true end

  return s
end

-- One setting changed and written, every other key kept as it was on the
-- disk (the settings kit's read, change, write).
function weather.set(key, value)
  prefs = prefs or lib("prefs")

  local s = prefs.read("weather")

  s[key] = value
  return prefs.write("weather", s)
end

-- A place's id: its coordinates to two decimals, the name of its file.
local function two(x)
  local s = ("%.2f"):format(x)

  return s == "-0.00" and "0.00" or s
end

function weather.id(lat, lon)
  if type(lat) == "table" then lat, lon = lat.lat, lat.lon end

  return two(tonumber(lat) or 0) .. "," .. two(tonumber(lon) or 0)
end

function weather.places()
  return weather.settings().places
end

-- A place kept at the end of the list - unless it is kept already, which is
-- the same place (the same id). Answers the list.
function weather.add(place)
  local list = weather.places()
  local id = weather.id(place)

  for _, p in ipairs(list) do
    if p.id == id then return list, false end
  end

  list[#list + 1] = { id = id, name = tostring(place.name or id), region = place.region,
                      country = place.country, lat = tonumber(place.lat),
                      lon = tonumber(place.lon) }

  local ok, why = weather.set("places", list)

  if not ok then return nil, why end

  return list, true
end

-- A place no longer kept, and its cache file with it.
function weather.remove(id)
  local list, out = weather.places(), {}

  for _, p in ipairs(list) do
    if p.id ~= id then out[#out + 1] = p end
  end

  local ok, why = weather.set("places", out)

  if not ok then return nil, why end

  if fs.getattr(weather.path(id)) then fs.send(weather.path(id), { type = "delete" }) end

  return out
end

-- A place moved up (-1) or down (1). The first is the one the bar shows.
function weather.move(id, by)
  local list = weather.places()

  for i, p in ipairs(list) do
    if p.id == id then
      local j = i + by

      if j < 1 or j > #list then return list, false end

      list[i], list[j] = list[j], list[i]

      local ok, why = weather.set("places", list)

      if not ok then return nil, why end

      return list, true
    end
  end

  return list, false
end

--
-- **The finder's answer as places** (`tiles.places`): each its id, name,
-- region and country, at most `most` (6), and **one of each place**. A
-- finder answers a city and the boundary around it as two - "Montevideo,
-- Uruguay" twice, on the M700 on 6 December 2026 - and to a forecast they
-- are one place. So a result with the same name and the same words after
-- it as one already listed, within half a degree of it, is left out; as is
-- one with the same id (the same two decimals).
--
local SAME_PLACE = 0.5

function weather.found(list, most)
  local out, ids = {}, {}

  most = most or 6

  for _, r in ipairs(list or {}) do
    local lat, lon = tonumber(r.lat), tonumber(r.lon)

    if lat and lon then
      local id = weather.id(lat, lon)
      local where = tostring(r.where or "")
      local country = where:match("([^,]+)$")
      local region = where:match("^(.*),[^,]*$")
      local name = tostring(r.name or id)
      local again = ids[id]

      country = country and country:gsub("^%s+", "") or nil

      for _, p in ipairs(out) do
        if not again and p.name == name and (p.region or "") == (region or "")
           and (p.country or "") == (country or "")
           and math.abs(p.lat - lat) <= SAME_PLACE and math.abs(p.lon - lon) <= SAME_PLACE then
          again = true
        end
      end

      if not again and #out < most then
        ids[id] = true
        out[#out + 1] = { id = id, name = name, region = region, country = country, lat = lat, lon = lon }
      end
    end
  end

  return out
end

--------------------------------------------------------------------------
-- What is asked (`weather.md` 2.4).
--------------------------------------------------------------------------

local CURRENT = "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,is_day,"
                .. "wind_speed_10m,wind_direction_10m,wind_gusts_10m,pressure_msl,precipitation"
local HOURLY = "temperature_2m,weather_code,precipitation_probability,precipitation,"
               .. "wind_speed_10m,wind_gusts_10m,uv_index,visibility,dew_point_2m,"
               .. "relative_humidity_2m,is_day,pressure_msl"
local DAILY = "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,"
              .. "precipitation_sum,sunrise,sunset,uv_index_max,wind_gusts_10m_max"

function weather.address(place, source)
  local lat, lon = weather.id(place):match("^(.-),(.*)$")

  return ("%s/v1/forecast?latitude=%s&longitude=%s&current=%s&hourly=%s&daily=%s"
          .. "&forecast_hours=48&forecast_days=10&timezone=auto&timeformat=unixtime")
         :format((source or weather.SOURCE):gsub("/+$", ""), lat, lon, CURRENT, HOURLY, DAILY)
end

function weather.path(id)
  return weather.CACHE .. "/" .. id .. ".json"
end

--------------------------------------------------------------------------
-- The sky, in words and as a picture: WMO's weather codes, as Open-Meteo
-- lists them. A code not here is refused when an answer is read, so a
-- picture is never a guess.
--------------------------------------------------------------------------

local SKY = {
  [0] = { "Clear", "sun", "moon" },
  [1] = { "Mainly clear", "sun", "moon" },
  [2] = { "Partly cloudy", "cloud-sun", "cloud-moon" },
  [3] = { "Overcast", "cloudy" },
  [45] = { "Fog", "cloud-fog" },
  [48] = { "Freezing fog", "cloud-fog" },
  [51] = { "Light drizzle", "cloud-drizzle" },
  [53] = { "Drizzle", "cloud-drizzle" },
  [55] = { "Heavy drizzle", "cloud-drizzle" },
  [56] = { "Freezing drizzle", "cloud-drizzle" },
  [57] = { "Heavy freezing drizzle", "cloud-drizzle" },
  [61] = { "Light rain", "cloud-rain" },
  [63] = { "Rain", "cloud-rain" },
  [65] = { "Heavy rain", "cloud-rain" },
  [66] = { "Freezing rain", "cloud-hail" },
  [67] = { "Heavy freezing rain", "cloud-hail" },
  [71] = { "Light snow", "cloud-snow" },
  [73] = { "Snow", "cloud-snow" },
  [75] = { "Heavy snow", "cloud-snow" },
  [77] = { "Snow grains", "cloud-snow" },
  [80] = { "Light showers", "cloud-sun-rain", "cloud-moon-rain" },
  [81] = { "Showers", "cloud-sun-rain", "cloud-moon-rain" },
  [82] = { "Heavy showers", "cloud-rain" },
  [85] = { "Snow showers", "cloud-snow" },
  [86] = { "Heavy snow showers", "cloud-snow" },
  [95] = { "Thunderstorm", "cloud-lightning" },
  [96] = { "Thunderstorm with hail", "cloud-lightning" },
  [99] = { "Thunderstorm with heavy hail", "cloud-lightning" },
}

weather.SKY = SKY

function weather.condition(code, is_day)
  local s = SKY[tonumber(code) or -1]

  if not s then return "Unknown", "cloud" end

  local night = is_day ~= nil and is_day ~= 1 and is_day ~= true

  return s[1], night and s[3] or s[2]
end

--------------------------------------------------------------------------
-- Reading an answer.
--------------------------------------------------------------------------

-- A JSON null is no value.
local function value(v)
  if v == nil or (json and v == json.null) then return nil end
  return v
end

local function number(v) v = value(v) return type(v) == "number" and v or nil end

-- `section`'s arrays, each as long as its `time`, or nil and what was wrong.
local function arrays(answer, section, keys, words)
  local s = answer[section]

  if type(s) ~= "table" then return nil, ("the answer has no %s forecast"):format(words) end

  local times = s.time

  if type(times) ~= "table" or #times == 0 then
    return nil, ("the %s forecast has no times"):format(words)
  end

  for _, k in ipairs(keys) do
    local a = s[k]

    if type(a) ~= "table" then
      return nil, ("the %s forecast has no %s"):format(words, k)
    end

    if #a ~= #times then
      return nil, ("the %s forecast's %s has %d values for %d times")
                  :format(words, k, #a, #times)
    end
  end

  for i, t in ipairs(times) do
    if type(value(t)) ~= "number" then
      return nil, ("the %s forecast's time %d is not a number"):format(words, i)
    end
  end

  return s
end

local HOUR_KEYS = { "temperature_2m", "weather_code", "precipitation_probability", "precipitation",
                    "wind_speed_10m", "wind_gusts_10m", "uv_index", "visibility", "dew_point_2m",
                    "relative_humidity_2m", "is_day", "pressure_msl" }
local DAY_KEYS = { "weather_code", "temperature_2m_max", "temperature_2m_min",
                   "precipitation_probability_max", "precipitation_sum", "sunrise", "sunset",
                   "uv_index_max", "wind_gusts_10m_max" }

local function known(code, where)
  code = number(code)

  if not code then return nil, where .. " has no weather code" end
  if not SKY[code] then
    return nil, ("%s has the weather code %d, which WMO does not list"):format(where, code)
  end

  return code
end

--
-- **Open-Meteo's answer, read**: `text` is the JSON as it came. What comes
-- back is the forecast, metric, with its hours and days turned from the
-- answer's parallel arrays into a row each - or nil and a sentence. An
-- answer is refused whole rather than shown in part: arrays of different
-- lengths, a code the table does not have, no `current` - each would draw
-- something wrong rather than something missing.
--
function weather.decode(text, now)
  json = json or lib("json")

  if type(text) ~= "string" or text == "" then return nil, "there is no answer" end

  local a, why = json.decode(text)

  if type(a) ~= "table" then return nil, "the answer is not JSON: " .. tostring(why) end

  if type(value(a.error)) == "boolean" and a.error then
    return nil, "the source refused: " .. tostring(value(a.reason) or "no reason given")
  end

  local offset = number(a.utc_offset_seconds)

  if not offset then return nil, "the answer does not say the place's offset from UTC" end

  local c = value(a.current)

  if type(c) ~= "table" then return nil, "the answer has no weather now" end

  local temp = number(c.temperature_2m)

  if not temp then return nil, "the weather now has no temperature" end

  local code, cwhy = known(c.weather_code, "the weather now")

  if not code then return nil, cwhy end

  local h, hwhy = arrays(a, "hourly", HOUR_KEYS, "hourly")

  if not h then return nil, hwhy end

  local d, dwhy = arrays(a, "daily", DAY_KEYS, "daily")

  if not d then return nil, dwhy end

  local f = {
    lat = number(a.latitude), lon = number(a.longitude), offset = offset,
    zone = value(a.timezone), elevation = number(a.elevation),
    now = {
      time = number(c.time), temp = temp, feels = number(c.apparent_temperature),
      humidity = number(c.relative_humidity_2m), code = code,
      is_day = number(c.is_day) or 1, wind = number(c.wind_speed_10m),
      wind_from = number(c.wind_direction_10m), gusts = number(c.wind_gusts_10m),
      pressure = number(c.pressure_msl), rain = number(c.precipitation),
    },
    hours = {}, days = {},
  }

  for i, t in ipairs(h.time) do
    local hc, why_ = known(h.weather_code[i], ("hour %d"):format(i))

    if not hc then return nil, why_ end

    local ht = number(h.temperature_2m[i])

    if not ht then return nil, ("hour %d has no temperature"):format(i) end

    f.hours[i] = {
      time = t, temp = ht, code = hc, chance = number(h.precipitation_probability[i]),
      rain = number(h.precipitation[i]), wind = number(h.wind_speed_10m[i]),
      gusts = number(h.wind_gusts_10m[i]), uv = number(h.uv_index[i]),
      visibility = number(h.visibility[i]), dew = number(h.dew_point_2m[i]),
      humidity = number(h.relative_humidity_2m[i]), is_day = number(h.is_day[i]) or 1,
      pressure = number(h.pressure_msl[i]),
    }
  end

  for i, t in ipairs(d.time) do
    local dc, why_ = known(d.weather_code[i], ("day %d"):format(i))

    if not dc then return nil, why_ end

    local hi, lo = number(d.temperature_2m_max[i]), number(d.temperature_2m_min[i])

    if not hi or not lo then return nil, ("day %d has no high or low"):format(i) end

    f.days[i] = {
      time = t, code = dc, high = hi, low = lo, chance = number(d.precipitation_probability_max[i]),
      rain = number(d.precipitation_sum[i]), sunrise = number(d.sunrise[i]),
      sunset = number(d.sunset[i]), uv = number(d.uv_index_max[i]),
      gusts = number(d.wind_gusts_10m_max[i]),
    }
  end

  f.fetched = f.now.time
  if now and f.fetched then f.age = math.max(0, now - f.fetched) end

  return f
end

--------------------------------------------------------------------------
-- The place's own hours.
--------------------------------------------------------------------------

-- A moment as it is where the forecast is: `clock.at`'s answer, at the
-- answer's offset rather than this machine's.
function weather.at(epoch, f)
  clock = clock or lib("clock")

  return clock.at(epoch, ((f and f.offset) or 0) // 60)
end

function weather.hm(epoch, f)
  local t = weather.at(epoch, f)

  return ("%d:%02d"):format(t.hour, t.min)
end

local DAYS = { [0] = "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

-- "Today", then the place's weekdays.
function weather.day_name(epoch, f, now)
  local t = weather.at(epoch, f)

  if now and weather.at(now, f).day == t.day and math.abs(now - epoch) < 86400 then
    return "Today"
  end

  return DAYS[t.weekday]
end

-- The hours still to come: the one under way and after, so a forecast kept
-- while offline drops the hours already past (item 11).
function weather.ahead(f, now)
  local out = {}

  for _, h in ipairs(f and f.hours or {}) do
    if not now or h.time + 3600 > now then out[#out + 1] = h end
  end

  return out
end

--
-- **The strip of the 48 hours**: a column an hour, and sunrise and sunset in
-- columns of their own at their minute, between the hours they fall in.
--
function weather.strip(f, now)
  local hours = weather.ahead(f, now)
  local out = {}

  if #hours == 0 then return out end

  local first, last = hours[1].time, hours[#hours].time + 3600
  local events = {}

  for _, d in ipairs(f.days or {}) do
    if d.sunrise and d.sunrise > first and d.sunrise < last then
      events[#events + 1] = { kind = "sunrise", time = d.sunrise }
    end

    if d.sunset and d.sunset > first and d.sunset < last then
      events[#events + 1] = { kind = "sunset", time = d.sunset }
    end
  end

  table.sort(events, function(a, b) return a.time < b.time end)

  local e = 1

  for i, h in ipairs(hours) do
    out[#out + 1] = { kind = "hour", hour = h, time = h.time, first = (i == 1) }

    while events[e] and events[e].time < h.time + 3600 do
      if events[e].time > h.time then out[#out + 1] = events[e] end
      e = e + 1
    end
  end

  return out
end

-- Today's row, by the place's date.
function weather.today(f, now)
  local days = f and f.days or {}

  if not now then return days[1] end

  for _, d in ipairs(days) do
    if now >= d.time and now < d.time + 86400 then return d end
  end

  return days[1]
end

--------------------------------------------------------------------------
-- Numbers, in the units chosen.
--------------------------------------------------------------------------

local function round(x) return math.floor(x + 0.5) end

local CONVERT = {
  temperature = { C = function(c) return c end, F = function(c) return c * 9 / 5 + 32 end },
  wind = { kmh = function(v) return v end, ms = function(v) return v / 3.6 end,
           mph = function(v) return v / 1.609344 end, kn = function(v) return v / 1.852 end },
  pressure = { hPa = function(v) return v end, mmHg = function(v) return v * 0.750062 end,
               inHg = function(v) return v * 0.0295300 end },
  rain = { mm = function(v) return v end, ["in"] = function(v) return v / 25.4 end },
}

local UNIT_WORDS = { kmh = "km/h", ms = "m/s", mph = "mph", kn = "kn", hPa = "hPa",
                     mmHg = "mmHg", inHg = "inHg", mm = "mm", ["in"] = "in" }

--
-- `value` (metric, as the forecast holds it) as `kind` is shown in `units`:
-- the whole words, and the number and the unit apart for a window that
-- draws them in two sizes. `kind` is temperature, wind, pressure, rain or
-- visibility (metres, shown in km, or miles when the wind is in mph).
--
function weather.show(v, kind, units)
  units = units or weather.METRIC

  if type(v) ~= "number" then return "-", "-", "" end

  if kind == "temperature" then
    local n = round(CONVERT.temperature[units.temperature or "C"](v))

    return ("%d\u{b0}"):format(n), ("%d\u{b0}"):format(n), ""
  end

  if kind == "visibility" then
    local miles = units.wind == "mph"
    local n = miles and v / 1609.344 or v / 1000
    local s = n >= 10 and ("%d"):format(round(n)) or ("%.1f"):format(n):gsub("%.0$", "")
    local u = miles and "mi" or "km"

    return s .. " " .. u, s, u
  end

  local choice = units[kind] or weather.METRIC[kind]
  local n = (CONVERT[kind] and CONVERT[kind][choice] or function(x) return x end)(v)
  local s

  if kind == "pressure" and choice == "inHg" then
    s = ("%.2f"):format(n)
  elseif kind == "rain" then
    s = choice == "in" and ("%.2f"):format(n)
        or (n > 0 and n < 1) and ("%.1f"):format(n) or ("%d"):format(round(n))
  elseif kind == "wind" and choice == "ms" then
    s = ("%d"):format(round(n))
  else
    s = ("%d"):format(round(n))
  end

  local u = UNIT_WORDS[choice] or ""

  return s .. " " .. u, s, u
end

-- Where the wind comes from, as a word: "northeast".
local POINTS = { "north", "northeast", "east", "southeast", "south", "southwest", "west",
                 "northwest" }

function weather.compass(degrees)
  if type(degrees) ~= "number" then return nil end

  return POINTS[(round(degrees / 45) % 8) + 1]
end

-- The UV index as WHO words it.
function weather.uv_word(uv)
  if type(uv) ~= "number" then return "" end
  if uv < 3 then return "Low" elseif uv < 6 then return "Moderate" elseif uv < 8 then return "High"
  elseif uv < 11 then return "Very high" end
  return "Extreme"
end

-- "12 min ago", "3 hours ago", "just now".
function weather.age_words(seconds)
  seconds = math.max(0, seconds or 0)

  if seconds < 60 then return "just now" end
  if seconds < 3600 then return ("%d min ago"):format(seconds // 60) end

  local h = seconds // 3600

  if h < 48 then return ("%d %s ago"):format(h, h == 1 and "hour" or "hours") end

  return ("%d days ago"):format(h // 24)
end

--------------------------------------------------------------------------
-- Warnings, read from the forecast (`weather.md` 3.7, decision 5): rules
-- over the next 24 hours, the same for the window, the banner and
-- Automations. Numbers to tune by living with them.
--------------------------------------------------------------------------

local STORM = { [95] = true, [96] = true, [99] = true }
local FREEZING = { [56] = true, [57] = true, [66] = true, [67] = true }
local SNOW = { [71] = true, [73] = true, [75] = true, [77] = true, [85] = true, [86] = true }

weather.RULES = { rain_hour = 10, rain_day = 50, snow_mm = 5, gusts = 75, heat = 35,
                  cold = -10, uv = 8 }

local TITLES = {
  storm = "Thunderstorms", rain = "Heavy rain", snow = "Heavy snow",
  freezing = "Freezing rain", wind = "Strong wind", heat = "Extreme heat",
  cold = "Extreme cold", uv = "Very high UV",
}

function weather.warnings(f, now)
  local R = weather.RULES
  local hours = weather.ahead(f, now)
  local first = hours[1] and hours[1].time or 0
  local within = {}

  for _, h in ipairs(hours) do
    if h.time < first + 24 * 3600 then within[#within + 1] = h end
  end

  local found, order = {}, {}

  local function mark(kind, h)
    local w = found[kind]

    if not w then
      w = { kind = kind, title = TITLES[kind], from = h.time, to = h.time + 3600 }
      found[kind] = w
      order[#order + 1] = w
    else
      w.to = h.time + 3600
    end
  end

  local rain_sum, snow_sum = 0, 0

  for _, h in ipairs(within) do
    rain_sum = rain_sum + (h.rain or 0)
    if SNOW[h.code] then snow_sum = snow_sum + (h.rain or 0) end
  end

  for _, h in ipairs(within) do
    if STORM[h.code] then mark("storm", h) end
    if (h.rain or 0) >= R.rain_hour or (rain_sum >= R.rain_day and (h.rain or 0) > 0) then
      mark("rain", h)
    end
    -- 5 cm of snow is about 5 mm of water, which is what the forecast
    -- gives (`precipitation`); its snowfall is not asked for.
    if SNOW[h.code] and snow_sum >= R.snow_mm then mark("snow", h) end
    if FREEZING[h.code] then mark("freezing", h) end
    if (h.gusts or 0) >= R.gusts then mark("wind", h) end
    if h.temp >= R.heat then mark("heat", h) end
    if h.temp <= R.cold then mark("cold", h) end
    if (h.uv or 0) >= R.uv then mark("uv", h) end
  end

  for _, w in ipairs(order) do
    w.words = ("%s from %s"):format(w.title, weather.hm(w.from, f))
  end

  return order
end

--------------------------------------------------------------------------
-- The cache, and fetching.
--------------------------------------------------------------------------

-- Remembered by file and when it was written, so a second press on a place
-- decodes nothing (3.6).
local decoded = {}

--
-- The last forecast kept for `place`, or nil and why. Its age is against
-- `now` (seconds since 1970; `/Devices/clock` when not given), and its
-- `fetched` is when the file was written - or, where the filesystem does
-- not date files, the answer's own time.
--
function weather.forecast(place, now)
  local path = weather.path(type(place) == "table" and (place.id or weather.id(place)) or place)
  local attrs = fs.getattr(path)

  if not attrs then return nil, "no forecast kept yet" end

  if not now then
    local c = fs.read("/Devices/clock")

    now = type(c) == "table" and c.epoch or nil
  end

  local stamp = tostring(attrs.modified or attrs.mtime or "") .. ":" .. tostring(attrs.size or "")
  local kept = decoded[path]
  local f

  if kept and kept.stamp == stamp then
    f = kept.f
  else
    local text, why = fs.read(path)

    if type(text) ~= "string" then return nil, "the forecast kept could not be read: " .. tostring(why) end

    local got, dwhy = weather.decode(text)

    if not got then return nil, "the forecast kept is broken: " .. tostring(dwhy) end

    f = got
    f.fetched = tonumber(attrs.modified) or f.now.time
    decoded[path] = { stamp = stamp, f = f }
  end

  if now and f.fetched then f.age = math.max(0, now - f.fetched) end

  return f
end

-- Written beside, then put in place: the old file goes and the new one is
-- renamed to its name.
local function keep(path, text)
  files = files or lib("files")

  local ok, why = files.make_folder(weather.CACHE)

  if not ok then return nil, why end

  local part = path .. ".part"

  if fs.getattr(part) then fs.send(part, { type = "delete" }) end

  local wrote, wwhy = fs.write(part, text)

  if not wrote then return nil, "the forecast could not be kept: " .. tostring(wwhy) end

  if fs.getattr(path) then fs.send(path, { type = "delete" }) end

  local moved, mwhy = fs.send(part, { type = "rename", to = path })

  if not moved then return nil, "the forecast could not be put in place: " .. tostring(mwhy) end

  decoded[path] = nil
  return true
end

--
-- **Fetched now**, and kept: the request of 2.4, the answer decoded before
-- it is kept so a broken one never replaces a good one. `opts.source` is
-- where Open-Meteo is - the settings' unless given, so a suite points it at
-- a server of its own; `opts.keep = false` shows a found place's forecast
-- and keeps nothing. Waits on the network.
--
function weather.fetch(place, opts)
  opts = opts or {}
  http = http or lib("http")

  local source = opts.source or weather.settings().source
  local address = weather.address(place, source)
  local reply, why = http.get(address)

  if not reply then return nil, "couldn't reach the source: " .. tostring(why) end

  local status, _, body = http.parse(reply)

  if status ~= 200 then return nil, ("the source answered %d"):format(status) end

  local f, dwhy = weather.decode(body, opts.now)

  if not f then return nil, dwhy end

  -- A found place, shown before it is added, leaves nothing on the disk.
  if opts.keep == false then
    f.fetched = opts.now or (f.now and f.now.time)
    if opts.now and f.fetched then f.age = 0 end
    return f
  end

  local ok, kwhy = keep(weather.path(weather.id(place)), body)

  if not ok then return nil, kwhy end

  return weather.forecast(place, opts.now)
end

--
-- **For a window's worker** (`window:ask_with`): what crosses is a copy, so
-- each takes plain tables and answers one. `args.place`, and for `fetch`
-- `args.source`; both answer `{ forecast, why, id }`, the forecast nil when
-- there is none.
--
function weather.read_job(args)
  local f, why = weather.forecast(args.place, args.now)

  return { forecast = f, why = why, id = weather.id(args.place) }
end

function weather.fetch_job(args)
  local f, why = weather.fetch(args.place, { source = args.source, now = args.now })

  return { forecast = f, why = why, id = weather.id(args.place), fetched = f ~= nil }
end

function weather.peek_job(args)
  local f, why = weather.fetch(args.place, { source = args.source, now = args.now, keep = false })

  return { forecast = f, why = why, id = weather.id(args.place), fetched = f ~= nil }
end

return weather

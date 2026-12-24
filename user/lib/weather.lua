-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Weather library: one door to the forecast, for whoever wants it.
-- The Weather window is its first user; the bar, Automations, Xavier and
-- Flight can read the same forecasts through it.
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
-- A tour of this file, for a reader learning from it
-- ---------------------------------------------------
--
-- A library is a Lua file that builds one table and returns it. Everything
-- a caller may use is a field of `weather`; everything else is `local`, so
-- it stays private to this file.
--
-- The sections, in order:
--
--   1. Settings: the places kept, the units, where forecasts come from.
--      They live in the settings kit (`prefs.lua`) under the name "weather".
--   2. The request: the web address asked for a place's forecast.
--   3. The sky: WMO's weather codes turned into words and icon names.
--   4. Reading an answer: Open-Meteo's JSON checked and turned into a table
--      with one row per hour and one per day.
--   5. Time at the place: hours and weekdays in the place's own time zone.
--   6. Numbers in the units chosen: "18°", "24 km/h".
--   7. Warnings: simple rules over the next 24 hours.
--   8. The cache and fetching: each forecast kept as a file on disk, so the
--      window opens with something to show before the network answers.
--
-- Techniques to look for:
--
--   - Loading on first use. `json`, `http` and the rest are loaded the first
--     time a function needs them, so a caller that only formats numbers
--     never pays for the HTTP library.
--   - Checking data from outside. `weather.decode` refuses an answer whole
--     when anything in it is wrong, and says why in a sentence.
--   - Writing a file safely. A new forecast is written beside the old one
--     and then renamed into place, so a reader never sees half a file.
--   - Metric inside, units at the edge. Every number is kept as the source
--     sent it; `weather.show` converts only when it is put on the screen, so
--     changing the units fetches nothing.
--   - Jobs for a worker. `read_job`, `fetch_job` and `peek_job` take plain
--     tables and answer plain tables, so a window can run them on its worker
--     thread and never wait on the network itself.
--
-- About privacy: what leaves the machine is the place's latitude and
-- longitude rounded to two decimals (about a kilometre), the fields asked
-- for, and `http.lua`'s headers. No key, no cookie, nothing saying which
-- place is home.
--
-- Design notes: `docs/weather.md` - 2.3 and 2.4 for the request, 3.2 for
-- this library, 3.7 for the warnings.

local weather = {}

-- The other libraries this one stands on, each loaded when first wanted.
local json, http, prefs, files, clock

local SECONDS_PER_MINUTE = 60
local SECONDS_PER_HOUR = 3600
local SECONDS_PER_DAY = 86400

weather.SOURCE = "https://api.open-meteo.com"
weather.CACHE = "/Home/Cache/Weather"

-- A window opened on a forecast older than this fetches a new one (seconds).
weather.FRESH = 15 * SECONDS_PER_MINUTE

-- Every kept place is fetched again this often (seconds).
weather.EVERY = 30 * SECONDS_PER_MINUTE

--------------------------------------------------------------------------
-- 1. Settings: the places, the units, the source, and two switches.
--------------------------------------------------------------------------

-- The units a person can choose, grouped, in the order a menu lists them.
weather.UNITS = {
  {
    key = "temperature",
    name = "Temperature",
    choices = {
      { id = "C", text = "\u{b0}C" },
      { id = "F", text = "\u{b0}F" },
    },
  },
  {
    key = "wind",
    name = "Wind",
    choices = {
      { id = "kmh", text = "km/h" },
      { id = "ms", text = "m/s" },
      { id = "mph", text = "mph" },
      { id = "kn", text = "knots" },
    },
  },
  {
    key = "pressure",
    name = "Pressure",
    choices = {
      { id = "hPa", text = "hPa" },
      { id = "mmHg", text = "mmHg" },
      { id = "inHg", text = "inHg" },
    },
  },
  {
    key = "rain",
    name = "Rain",
    choices = {
      { id = "mm", text = "mm" },
      { id = "in", text = "inches" },
    },
  },
}

-- The units the source sends, and the default for anybody who chose none.
weather.METRIC = { temperature = "C", wind = "kmh", pressure = "hPa", rain = "mm" }

-- The settings as kept on disk, with a default filled in for anything
-- missing or of the wrong type.
function weather.settings()
  prefs = prefs or use("/Kosmos/Libraries/prefs.lua")

  local settings = prefs.read("weather")

  if type(settings.places) ~= "table" then
    settings.places = {}
  end

  if type(settings.units) ~= "table" then
    settings.units = {}
  end

  for kind, metric_unit in pairs(weather.METRIC) do
    if type(settings.units[kind]) ~= "string" then
      settings.units[kind] = metric_unit
    end
  end

  if type(settings.source) ~= "string" or settings.source == "" then
    settings.source = weather.SOURCE
  end

  if settings.bar == nil then
    settings.bar = true
  end

  if settings.warnings == nil then
    settings.warnings = true
  end

  return settings
end

-- One setting changed and written. It reads the file again first, so every
-- other key stays as it is on disk.
function weather.set(key, value)
  prefs = prefs or use("/Kosmos/Libraries/prefs.lua")

  local settings = prefs.read("weather")

  settings[key] = value
  return prefs.write("weather", settings)
end

-- A number to two decimals, with "-0.00" written as "0.00".
local function two_decimals(number)
  local text = ("%.2f"):format(number)

  if text == "-0.00" then
    return "0.00"
  end

  return text
end

-- A place's id: its coordinates to two decimals, "-34.91,-56.16". It is
-- also the name of its cache file, so one place kept twice is one file.
-- Takes a latitude and a longitude, or a place table holding both.
function weather.id(lat, lon)
  if type(lat) == "table" then
    lat, lon = lat.lat, lat.lon
  end

  return two_decimals(tonumber(lat) or 0) .. "," .. two_decimals(tonumber(lon) or 0)
end

function weather.places()
  return weather.settings().places
end

-- A place added at the end of the list, unless a place with the same id is
-- kept already. Answers the list, and whether it changed.
function weather.add(place)
  local list = weather.places()
  local id = weather.id(place)

  for _, kept in ipairs(list) do
    if kept.id == id then
      return list, false
    end
  end

  list[#list + 1] = {
    id = id,
    name = tostring(place.name or id),
    region = place.region,
    country = place.country,
    lat = tonumber(place.lat),
    lon = tonumber(place.lon),
  }

  local ok, why = weather.set("places", list)

  if not ok then
    return nil, why
  end

  return list, true
end

-- A place no longer kept, and its cache file deleted with it.
function weather.remove(id)
  local list = weather.places()
  local remaining = {}

  for _, kept in ipairs(list) do
    if kept.id ~= id then
      remaining[#remaining + 1] = kept
    end
  end

  local ok, why = weather.set("places", remaining)

  if not ok then
    return nil, why
  end

  if fs.getattr(weather.path(id)) then
    fs.send(weather.path(id), { type = "delete" })
  end

  return remaining
end

-- A place moved up (`by` = -1) or down (1) in the list. The first place is
-- the one the bar shows.
function weather.move(id, by)
  local list = weather.places()

  for index, kept in ipairs(list) do
    if kept.id == id then
      local other = index + by

      if other < 1 or other > #list then
        return list, false
      end

      list[index], list[other] = list[other], list[index]

      local ok, why = weather.set("places", list)

      if not ok then
        return nil, why
      end

      return list, true
    end
  end

  return list, false
end

-- Two answers this close (in degrees), with the same name and region, are
-- taken to be the same place.
local SAME_PLACE_DEGREES = 0.5

-- The place finder's answer (`tiles.places`) turned into places: each with
-- its id, name, region and country, at most `most` of them (6 when not
-- given), and one row per place.
--
-- A finder often answers a city and the boundary around it as two results
-- with the same name. For a forecast they are one place, so a result is
-- left out when one already listed has the same name, region and country
-- and lies within SAME_PLACE_DEGREES of it, or has the same id.
function weather.found(list, most)
  local places = {}
  local seen_ids = {}

  most = most or 6

  for _, result in ipairs(list or {}) do
    local lat, lon = tonumber(result.lat), tonumber(result.lon)

    if lat and lon then
      local id = weather.id(lat, lon)
      local where = tostring(result.where or "")
      local country = where:match("([^,]+)$")
      local region = where:match("^(.*),[^,]*$")
      local name = tostring(result.name or id)
      local already_listed = seen_ids[id]

      country = country and country:gsub("^%s+", "") or nil

      for _, listed in ipairs(places) do
        local same_words = listed.name == name
                           and (listed.region or "") == (region or "")
                           and (listed.country or "") == (country or "")
        local close_by = math.abs(listed.lat - lat) <= SAME_PLACE_DEGREES
                         and math.abs(listed.lon - lon) <= SAME_PLACE_DEGREES

        if not already_listed and same_words and close_by then
          already_listed = true
        end
      end

      if not already_listed and #places < most then
        seen_ids[id] = true
        places[#places + 1] = {
          id = id,
          name = name,
          region = region,
          country = country,
          lat = lat,
          lon = lon,
        }
      end
    end
  end

  return places
end

--------------------------------------------------------------------------
-- 2. The request: one address that asks for the weather now, the next 48
-- hours and the next 10 days, about 8 KB in all.
--
-- `timezone=auto` gives the place's own offset from UTC, and
-- `timeformat=unixtime` makes every time a count of seconds since 1970 in
-- UTC, so times are compared as numbers and never parsed as dates.
--------------------------------------------------------------------------

local CURRENT_FIELDS = "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,"
                       .. "is_day,wind_speed_10m,wind_direction_10m,wind_gusts_10m,pressure_msl,"
                       .. "precipitation"

local HOURLY_FIELDS = "temperature_2m,weather_code,precipitation_probability,precipitation,"
                      .. "wind_speed_10m,wind_gusts_10m,uv_index,visibility,dew_point_2m,"
                      .. "relative_humidity_2m,is_day,pressure_msl"

local DAILY_FIELDS = "weather_code,temperature_2m_max,temperature_2m_min,"
                     .. "precipitation_probability_max,precipitation_sum,sunrise,sunset,"
                     .. "uv_index_max,wind_gusts_10m_max"

-- The address of a place's forecast. `source` is where Open-Meteo is; a
-- test points it at a server of its own.
function weather.address(place, source)
  local lat, lon = weather.id(place):match("^(.-),(.*)$")
  local base = (source or weather.SOURCE):gsub("/+$", "")

  return ("%s/v1/forecast?latitude=%s&longitude=%s&current=%s&hourly=%s&daily=%s"
          .. "&forecast_hours=48&forecast_days=10&timezone=auto&timeformat=unixtime")
         :format(base, lat, lon, CURRENT_FIELDS, HOURLY_FIELDS, DAILY_FIELDS)
end

-- Where a place's forecast is kept on disk.
function weather.path(id)
  return weather.CACHE .. "/" .. id .. ".json"
end

--------------------------------------------------------------------------
-- 3. The sky, in words and as an icon name: WMO's weather codes, as
-- Open-Meteo lists them. Each entry is { words, day icon, night icon };
-- where the night icon is missing, the day one serves both. A code that is
-- not here makes an answer be refused, so an icon is never a guess.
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

-- The sky's words and its icon's name, for a code and whether it is day.
function weather.condition(code, is_day)
  local sky = SKY[tonumber(code) or -1]

  if not sky then
    return "Unknown", "cloud"
  end

  local night = is_day ~= nil and is_day ~= 1 and is_day ~= true
  local words, day_icon, night_icon = sky[1], sky[2], sky[3]

  if night and night_icon then
    return words, night_icon
  end

  return words, day_icon
end

--------------------------------------------------------------------------
-- 4. Reading an answer.
--------------------------------------------------------------------------

-- A JSON `null` arrives as a special value (`json.null`); this treats it as
-- no value at all.
local function value(raw)
  if raw == nil or (json and raw == json.null) then
    return nil
  end

  return raw
end

-- A number, or nil when the value is missing or is not a number.
local function number(raw)
  raw = value(raw)

  if type(raw) == "number" then
    return raw
  end

  return nil
end

-- Open-Meteo sends the hours (and the days) as parallel arrays: one array of
-- times, and beside it one array per field, all the same length. This
-- checks that `answer[section]` has every array in `fields`, each as long
-- as its times, and that every time is a number. It answers the section, or
-- nil and what was wrong; `words` names the section in that sentence.
local function parallel_arrays(answer, section_name, fields, words)
  local section = answer[section_name]

  if type(section) ~= "table" then
    return nil, ("the answer has no %s forecast"):format(words)
  end

  local times = section.time

  if type(times) ~= "table" or #times == 0 then
    return nil, ("the %s forecast has no times"):format(words)
  end

  for _, field in ipairs(fields) do
    local values = section[field]

    if type(values) ~= "table" then
      return nil, ("the %s forecast has no %s"):format(words, field)
    end

    if #values ~= #times then
      return nil, ("the %s forecast's %s has %d values for %d times")
                  :format(words, field, #values, #times)
    end
  end

  for index, time in ipairs(times) do
    if type(value(time)) ~= "number" then
      return nil, ("the %s forecast's time %d is not a number"):format(words, index)
    end
  end

  return section
end

local HOUR_FIELDS = {
  "temperature_2m", "weather_code", "precipitation_probability", "precipitation",
  "wind_speed_10m", "wind_gusts_10m", "uv_index", "visibility", "dew_point_2m",
  "relative_humidity_2m", "is_day", "pressure_msl",
}

local DAY_FIELDS = {
  "weather_code", "temperature_2m_max", "temperature_2m_min",
  "precipitation_probability_max", "precipitation_sum", "sunrise", "sunset",
  "uv_index_max", "wind_gusts_10m_max",
}

-- A weather code that is in the SKY table, or nil and a sentence. `where`
-- says which part of the answer it came from: "hour 3", "the weather now".
local function known_code(raw, where)
  local code = number(raw)

  if not code then
    return nil, where .. " has no weather code"
  end

  if not SKY[code] then
    return nil, ("%s has the weather code %d, which WMO does not list"):format(where, code)
  end

  return code
end

-- Open-Meteo's answer read. `text` is the JSON as it came. The forecast that
-- comes back is metric, with its hours and days turned from parallel arrays
-- into one row each - or nil and a sentence saying what was wrong.
--
-- Any fault refuses the whole answer: arrays of different lengths, a code
-- the table does not have, no weather now. Each would draw something wrong,
-- and a window showing nothing new is better than one showing a mistake.
function weather.decode(text, now)
  json = json or use("/Kosmos/Libraries/json.lua")

  if type(text) ~= "string" or text == "" then
    return nil, "there is no answer"
  end

  local answer, why = json.decode(text)

  if type(answer) ~= "table" then
    return nil, "the answer is not JSON: " .. tostring(why)
  end

  if type(value(answer.error)) == "boolean" and answer.error then
    return nil, "the source refused: " .. tostring(value(answer.reason) or "no reason given")
  end

  local offset = number(answer.utc_offset_seconds)

  if not offset then
    return nil, "the answer does not say the place's offset from UTC"
  end

  local current = value(answer.current)

  if type(current) ~= "table" then
    return nil, "the answer has no weather now"
  end

  local temperature = number(current.temperature_2m)

  if not temperature then
    return nil, "the weather now has no temperature"
  end

  local code, code_why = known_code(current.weather_code, "the weather now")

  if not code then
    return nil, code_why
  end

  local hourly, hourly_why = parallel_arrays(answer, "hourly", HOUR_FIELDS, "hourly")

  if not hourly then
    return nil, hourly_why
  end

  local daily, daily_why = parallel_arrays(answer, "daily", DAY_FIELDS, "daily")

  if not daily then
    return nil, daily_why
  end

  local forecast = {
    lat = number(answer.latitude),
    lon = number(answer.longitude),
    offset = offset,
    zone = value(answer.timezone),
    elevation = number(answer.elevation),
    now = {
      time = number(current.time),
      temp = temperature,
      feels = number(current.apparent_temperature),
      humidity = number(current.relative_humidity_2m),
      code = code,
      is_day = number(current.is_day) or 1,
      wind = number(current.wind_speed_10m),
      wind_from = number(current.wind_direction_10m),
      gusts = number(current.wind_gusts_10m),
      pressure = number(current.pressure_msl),
      rain = number(current.precipitation),
    },
    hours = {},
    days = {},
  }

  for index, time in ipairs(hourly.time) do
    local hour_code, hour_why = known_code(hourly.weather_code[index], ("hour %d"):format(index))

    if not hour_code then
      return nil, hour_why
    end

    local hour_temperature = number(hourly.temperature_2m[index])

    if not hour_temperature then
      return nil, ("hour %d has no temperature"):format(index)
    end

    forecast.hours[index] = {
      time = time,
      temp = hour_temperature,
      code = hour_code,
      chance = number(hourly.precipitation_probability[index]),
      rain = number(hourly.precipitation[index]),
      wind = number(hourly.wind_speed_10m[index]),
      gusts = number(hourly.wind_gusts_10m[index]),
      uv = number(hourly.uv_index[index]),
      visibility = number(hourly.visibility[index]),
      dew = number(hourly.dew_point_2m[index]),
      humidity = number(hourly.relative_humidity_2m[index]),
      is_day = number(hourly.is_day[index]) or 1,
      pressure = number(hourly.pressure_msl[index]),
    }
  end

  for index, time in ipairs(daily.time) do
    local day_code, day_why = known_code(daily.weather_code[index], ("day %d"):format(index))

    if not day_code then
      return nil, day_why
    end

    local high = number(daily.temperature_2m_max[index])
    local low = number(daily.temperature_2m_min[index])

    if not high or not low then
      return nil, ("day %d has no high or low"):format(index)
    end

    forecast.days[index] = {
      time = time,
      code = day_code,
      high = high,
      low = low,
      chance = number(daily.precipitation_probability_max[index]),
      rain = number(daily.precipitation_sum[index]),
      sunrise = number(daily.sunrise[index]),
      sunset = number(daily.sunset[index]),
      uv = number(daily.uv_index_max[index]),
      gusts = number(daily.wind_gusts_10m_max[index]),
    }
  end

  forecast.fetched = forecast.now.time

  if now and forecast.fetched then
    forecast.age = math.max(0, now - forecast.fetched)
  end

  return forecast
end

--------------------------------------------------------------------------
-- 5. Time at the place. Every time in a forecast is seconds since 1970 in
-- UTC; these turn one into the hour, the minute and the weekday as they
-- are where the forecast is, using the offset the answer gave.
--------------------------------------------------------------------------

-- A moment as the clock library breaks it down (`clock.at`), at the
-- forecast's own offset from UTC.
function weather.at(epoch, forecast)
  clock = clock or use("/Kosmos/Libraries/clock.lua")

  local offset_minutes = ((forecast and forecast.offset) or 0) // 60

  return clock.at(epoch, offset_minutes)
end

-- "14:05", at the place.
function weather.hm(epoch, forecast)
  local moment = weather.at(epoch, forecast)

  return ("%d:%02d"):format(moment.hour, moment.min)
end

local WEEKDAYS = { [0] = "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

-- "Today" for the place's today, and the weekday's short name for the rest.
function weather.day_name(epoch, forecast, now)
  local moment = weather.at(epoch, forecast)

  if now and weather.at(now, forecast).day == moment.day
     and math.abs(now - epoch) < SECONDS_PER_DAY then
    return "Today"
  end

  return WEEKDAYS[moment.weekday]
end

-- The hours still to come: the one under way and every one after it. A
-- forecast kept while offline drops the hours already past this way.
function weather.ahead(forecast, now)
  local hours = {}

  for _, hour in ipairs(forecast and forecast.hours or {}) do
    if not now or hour.time + SECONDS_PER_HOUR > now then
      hours[#hours + 1] = hour
    end
  end

  return hours
end

-- The columns of the 48-hour strip: one per hour, plus a column of its own
-- for each sunrise and sunset, placed between the two hours it falls in.
-- Each column is { kind = "hour" | "sunrise" | "sunset", time, ... }.
function weather.strip(forecast, now)
  local hours = weather.ahead(forecast, now)
  local columns = {}

  if #hours == 0 then
    return columns
  end

  local first = hours[1].time
  local last = hours[#hours].time + SECONDS_PER_HOUR

  -- Every sunrise and sunset inside the strip, in time order.
  local sun_events = {}

  for _, day in ipairs(forecast.days or {}) do
    if day.sunrise and day.sunrise > first and day.sunrise < last then
      sun_events[#sun_events + 1] = { kind = "sunrise", time = day.sunrise }
    end

    if day.sunset and day.sunset > first and day.sunset < last then
      sun_events[#sun_events + 1] = { kind = "sunset", time = day.sunset }
    end
  end

  table.sort(sun_events, function(a, b) return a.time < b.time end)

  -- Walk the hours, and after each one add the events inside it.
  local next_event = 1

  for index, hour in ipairs(hours) do
    columns[#columns + 1] = { kind = "hour", hour = hour, time = hour.time, first = (index == 1) }

    while sun_events[next_event] and sun_events[next_event].time < hour.time + SECONDS_PER_HOUR do
      if sun_events[next_event].time > hour.time then
        columns[#columns + 1] = sun_events[next_event]
      end

      next_event = next_event + 1
    end
  end

  return columns
end

-- Today's row of the ten days, by the place's date.
function weather.today(forecast, now)
  local days = forecast and forecast.days or {}

  if not now then
    return days[1]
  end

  for _, day in ipairs(days) do
    if now >= day.time and now < day.time + SECONDS_PER_DAY then
      return day
    end
  end

  return days[1]
end

--------------------------------------------------------------------------
-- 6. Numbers, in the units chosen.
--------------------------------------------------------------------------

local function round(number_)
  return math.floor(number_ + 0.5)
end

local function unchanged(number_)
  return number_
end

-- How to turn a metric value into each unit: CONVERT[kind][unit](value).
local CONVERT = {
  temperature = {
    C = unchanged,
    F = function(celsius) return celsius * 9 / 5 + 32 end,
  },
  wind = {
    kmh = unchanged,
    ms = function(kmh) return kmh / 3.6 end,
    mph = function(kmh) return kmh / 1.609344 end,
    kn = function(kmh) return kmh / 1.852 end,
  },
  pressure = {
    hPa = unchanged,
    mmHg = function(hpa) return hpa * 0.750062 end,
    inHg = function(hpa) return hpa * 0.0295300 end,
  },
  rain = {
    mm = unchanged,
    ["in"] = function(mm) return mm / 25.4 end,
  },
}

-- What each unit is called after a number.
local UNIT_WORDS = {
  kmh = "km/h", ms = "m/s", mph = "mph", kn = "kn",
  hPa = "hPa", mmHg = "mmHg", inHg = "inHg",
  mm = "mm", ["in"] = "in",
}

-- `metric_value` shown as `kind` in `units`. Answers three strings: the
-- whole words ("24 km/h"), and the number and the unit apart ("24",
-- "km/h") for a window that draws them in two sizes.
--
-- `kind` is temperature, wind, pressure, rain or visibility. Visibility
-- comes in metres and is shown in km, or in miles when the wind is in mph.
function weather.show(metric_value, kind, units)
  units = units or weather.METRIC

  if type(metric_value) ~= "number" then
    return "-", "-", ""
  end

  if kind == "temperature" then
    local degrees = round(CONVERT.temperature[units.temperature or "C"](metric_value))
    local text = ("%d\u{b0}"):format(degrees)

    return text, text, ""
  end

  if kind == "visibility" then
    local in_miles = units.wind == "mph"
    local distance
    local unit

    if in_miles then
      distance = metric_value / 1609.344
      unit = "mi"
    else
      distance = metric_value / 1000
      unit = "km"
    end

    -- Whole numbers from 10 up; one decimal below, without a trailing ".0".
    local text

    if distance >= 10 then
      text = ("%d"):format(round(distance))
    else
      text = ("%.1f"):format(distance):gsub("%.0$", "")
    end

    return text .. " " .. unit, text, unit
  end

  local choice = units[kind] or weather.METRIC[kind]
  local convert = CONVERT[kind] and CONVERT[kind][choice] or unchanged
  local converted = convert(metric_value)
  local text

  if kind == "pressure" and choice == "inHg" then
    text = ("%.2f"):format(converted)
  elseif kind == "rain" and choice == "in" then
    text = ("%.2f"):format(converted)
  elseif kind == "rain" and converted > 0 and converted < 1 then
    text = ("%.1f"):format(converted)
  else
    text = ("%d"):format(round(converted))
  end

  local unit = UNIT_WORDS[choice] or ""

  return text .. " " .. unit, text, unit
end

local COMPASS_POINTS = {
  "north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest",
}

-- Where the wind comes from, as a word: "northeast". Each point covers 45
-- degrees, centred on its direction.
function weather.compass(degrees)
  if type(degrees) ~= "number" then
    return nil
  end

  return COMPASS_POINTS[(round(degrees / 45) % 8) + 1]
end

-- The UV index as the World Health Organisation words it.
function weather.uv_word(uv)
  if type(uv) ~= "number" then
    return ""
  end

  if uv < 3 then
    return "Low"
  elseif uv < 6 then
    return "Moderate"
  elseif uv < 8 then
    return "High"
  elseif uv < 11 then
    return "Very high"
  end

  return "Extreme"
end

-- How long ago, in words: "just now", "12 min ago", "3 hours ago".
function weather.age_words(seconds)
  seconds = math.max(0, seconds or 0)

  if seconds < SECONDS_PER_MINUTE then
    return "just now"
  end

  if seconds < SECONDS_PER_HOUR then
    return ("%d min ago"):format(seconds // SECONDS_PER_MINUTE)
  end

  local hours = seconds // SECONDS_PER_HOUR

  if hours < 48 then
    return ("%d %s ago"):format(hours, hours == 1 and "hour" or "hours")
  end

  return ("%d days ago"):format(hours // 24)
end

--------------------------------------------------------------------------
-- 7. Warnings, read from the forecast: simple rules over the next 24
-- hours, the same for the window, a banner and Automations. The numbers
-- are a first guess, to be tuned by living with them.
--------------------------------------------------------------------------

local STORM_CODES = { [95] = true, [96] = true, [99] = true }
local FREEZING_CODES = { [56] = true, [57] = true, [66] = true, [67] = true }
local SNOW_CODES = { [71] = true, [73] = true, [75] = true, [77] = true, [85] = true, [86] = true }

-- The thresholds: rain in mm (in an hour, and over the day), snow in mm of
-- water, gusts in km/h, heat and cold in °C, and the UV index.
weather.RULES = {
  rain_hour = 10,
  rain_day = 50,
  snow_mm = 5,
  gusts = 75,
  heat = 35,
  cold = -10,
  uv = 8,
}

local WARNING_TITLES = {
  storm = "Thunderstorms",
  rain = "Heavy rain",
  snow = "Heavy snow",
  freezing = "Freezing rain",
  wind = "Strong wind",
  heat = "Extreme heat",
  cold = "Extreme cold",
  uv = "Very high UV",
}

-- The warnings for the next 24 hours, in the order they first apply. Each
-- is { kind, title, from, to, words }, `from` and `to` covering every hour
-- the rule fired in.
function weather.warnings(forecast, now)
  local rules = weather.RULES
  local hours = weather.ahead(forecast, now)
  local first = hours[1] and hours[1].time or 0

  -- Only the next 24 hours count.
  local next_day = {}

  for _, hour in ipairs(hours) do
    if hour.time < first + 24 * SECONDS_PER_HOUR then
      next_day[#next_day + 1] = hour
    end
  end

  -- `by_kind` finds a warning already started; `in_order` keeps the order
  -- they started in.
  local by_kind = {}
  local in_order = {}

  local function warn(kind, hour)
    local warning = by_kind[kind]

    if not warning then
      warning = {
        kind = kind,
        title = WARNING_TITLES[kind],
        from = hour.time,
        to = hour.time + SECONDS_PER_HOUR,
      }
      by_kind[kind] = warning
      in_order[#in_order + 1] = warning
    else
      warning.to = hour.time + SECONDS_PER_HOUR
    end
  end

  local rain_total, snow_total = 0, 0

  for _, hour in ipairs(next_day) do
    rain_total = rain_total + (hour.rain or 0)

    if SNOW_CODES[hour.code] then
      snow_total = snow_total + (hour.rain or 0)
    end
  end

  for _, hour in ipairs(next_day) do
    local rain = hour.rain or 0

    if STORM_CODES[hour.code] then
      warn("storm", hour)
    end

    if rain >= rules.rain_hour or (rain_total >= rules.rain_day and rain > 0) then
      warn("rain", hour)
    end

    -- 5 cm of snow is about 5 mm of water, which is what the forecast gives
    -- (`precipitation`); its snowfall is not asked for.
    if SNOW_CODES[hour.code] and snow_total >= rules.snow_mm then
      warn("snow", hour)
    end

    if FREEZING_CODES[hour.code] then
      warn("freezing", hour)
    end

    if (hour.gusts or 0) >= rules.gusts then
      warn("wind", hour)
    end

    if hour.temp >= rules.heat then
      warn("heat", hour)
    end

    if hour.temp <= rules.cold then
      warn("cold", hour)
    end

    if (hour.uv or 0) >= rules.uv then
      warn("uv", hour)
    end
  end

  for _, warning in ipairs(in_order) do
    warning.words = ("%s from %s"):format(warning.title, weather.hm(warning.from, forecast))
  end

  return in_order
end

--------------------------------------------------------------------------
-- 8. The cache, and fetching.
--
-- Each place's forecast is kept in /Home/Cache/Weather/<id>.json, exactly
-- as the source sent it. A fetch is decoded before it is kept, so a broken
-- or cut-off answer never replaces the last good one.
--------------------------------------------------------------------------

-- Forecasts already decoded, by file, with the file's date and size. A
-- second look at the same place decodes nothing when the file is unchanged.
local decoded_cache = {}

-- The current time from the system clock, in seconds since 1970, or nil.
local function clock_now()
  local reading = fs.read("/Devices/clock")

  if type(reading) == "table" then
    return reading.epoch
  end

  return nil
end

-- The last forecast kept for `place`, or nil and why. `place` is a place
-- table or an id. Its `age` is measured against `now` (the system clock
-- when not given), and its `fetched` is when the file was written - or,
-- where the filesystem does not date files, the answer's own time.
function weather.forecast(place, now)
  local id

  if type(place) == "table" then
    id = place.id or weather.id(place)
  else
    id = place
  end

  local path = weather.path(id)
  local attributes = fs.getattr(path)

  if not attributes then
    return nil, "no forecast kept yet"
  end

  if not now then
    now = clock_now()
  end

  local stamp = tostring(attributes.modified or attributes.mtime or "") .. ":"
                .. tostring(attributes.size or "")
  local cached = decoded_cache[path]
  local forecast

  if cached and cached.stamp == stamp then
    forecast = cached.forecast
  else
    local text, why = fs.read(path)

    if type(text) ~= "string" then
      return nil, "the forecast kept could not be read: " .. tostring(why)
    end

    local decoded, decode_why = weather.decode(text)

    if not decoded then
      return nil, "the forecast kept is broken: " .. tostring(decode_why)
    end

    forecast = decoded
    forecast.fetched = tonumber(attributes.modified) or forecast.now.time
    decoded_cache[path] = { stamp = stamp, forecast = forecast }
  end

  if now and forecast.fetched then
    forecast.age = math.max(0, now - forecast.fetched)
  end

  return forecast
end

-- `text` written to `path` without a reader ever seeing half of it: written
-- first to `path.part`, then renamed. Kosmos's rename does not replace a
-- file, so the old one is deleted just before; for that instant there is
-- no file, and a reader keeps what it already had.
local function keep_on_disk(path, text)
  files = files or use("/Kosmos/Libraries/files.lua")

  local ok, why = files.make_folder(weather.CACHE)

  if not ok then
    return nil, why
  end

  local part = path .. ".part"

  if fs.getattr(part) then
    fs.send(part, { type = "delete" })
  end

  local wrote, write_why = fs.write(part, text)

  if not wrote then
    return nil, "the forecast could not be kept: " .. tostring(write_why)
  end

  if fs.getattr(path) then
    fs.send(path, { type = "delete" })
  end

  local moved, move_why = fs.send(part, { type = "rename", to = path })

  if not moved then
    return nil, "the forecast could not be put in place: " .. tostring(move_why)
  end

  decoded_cache[path] = nil
  return true
end

-- A forecast fetched now, and kept. This waits on the network, so a window
-- calls it on its worker (see the jobs below), never while drawing.
--
-- `opts.source` is where Open-Meteo is - the settings' unless given, so a
-- test can point it at a server of its own. `opts.keep = false` fetches a
-- place that has been found but not kept: its forecast is shown, and
-- nothing is written to disk.
function weather.fetch(place, opts)
  opts = opts or {}
  http = http or use("/Kosmos/Libraries/http.lua")

  local source = opts.source or weather.settings().source
  local address = weather.address(place, source)
  local reply, why = http.get(address)

  if not reply then
    return nil, "couldn't reach the source: " .. tostring(why)
  end

  local status, _, body = http.parse(reply)

  if status ~= 200 then
    return nil, ("the source answered %d"):format(status)
  end

  local forecast, decode_why = weather.decode(body, opts.now)

  if not forecast then
    return nil, decode_why
  end

  if opts.keep == false then
    forecast.fetched = opts.now or (forecast.now and forecast.now.time)

    if opts.now and forecast.fetched then
      forecast.age = 0
    end

    return forecast
  end

  local ok, keep_why = keep_on_disk(weather.path(weather.id(place)), body)

  if not ok then
    return nil, keep_why
  end

  return weather.forecast(place, opts.now)
end

-- Jobs for a window's worker (`window:ask_with`). What crosses between the
-- window and its worker is a copy, so each job takes a plain table and
-- answers one: `args.place`, and `args.source` for a fetch. Each answers
-- { forecast, why, id }, the forecast nil when there is none.

-- The forecast kept on disk, read.
function weather.read_job(args)
  local forecast, why = weather.forecast(args.place, args.now)

  return { forecast = forecast, why = why, id = weather.id(args.place) }
end

-- A kept place's forecast, fetched and kept.
function weather.fetch_job(args)
  local forecast, why = weather.fetch(args.place, { source = args.source, now = args.now })

  return { forecast = forecast, why = why, id = weather.id(args.place), fetched = forecast ~= nil }
end

-- A found place's forecast, fetched and only shown.
function weather.peek_job(args)
  local options = { source = args.source, now = args.now, keep = false }
  local forecast, why = weather.fetch(args.place, options)

  return { forecast = forecast, why = why, id = weather.id(args.place), fetched = forecast ~= nil }
end

return weather

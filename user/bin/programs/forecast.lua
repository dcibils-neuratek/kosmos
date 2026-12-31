-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: folders Cache/Weather, Preferences/weather read
-- The weather at the prompt (`docs/weather.md` W2).
--
--   forecast                       every place Weather keeps
--   forecast LAT,LON               that place, fetched now
--   forecast NAME                  the kept place of that name
--   forecast ... --source URL      Open-Meteo somewhere else - a suite's own
--   forecast ... --kept            what is kept on the disk, fetching nothing
--
-- Named `forecast` because a program named `weather` would be shadowed by
-- the application of that name, which the namespace finds first. Everything
-- it says comes from the Weather library, the one the window uses, so a
-- fetch that works here works there.

local weather = use("/Kosmos/Libraries/weather.lua")

local words = {}

for w in tostring(args or ""):gmatch("%S+") do words[#words + 1] = w end

local source, kept, wanted = nil, false, {}
local i = 1

while i <= #words do
  if words[i] == "--source" and words[i + 1] then
    source, i = words[i + 1], i + 2
  elseif words[i] == "--kept" then
    kept, i = true, i + 1
  else
    wanted[#wanted + 1], i = words[i], i + 1
  end
end

local function now()
  local c = fs.read("/Devices/clock")

  return type(c) == "table" and c.epoch or nil
end

local place

if #wanted > 0 then
  local text = table.concat(wanted, " ")
  local lat, lon = text:match("^(%-?[%d.]+)%s*,%s*(%-?[%d.]+)$")

  if lat then
    lat, lon = tonumber(lat), tonumber(lon)

    if not lat or not lon or lat < -90 or lat > 90 or lon < -180 or lon > 180 then
      print("forecast: " .. text .. " is not a latitude and a longitude")
      return
    end

    place = { name = text, lat = lat, lon = lon }
  else
    for _, p in ipairs(weather.places()) do
      if p.name:lower() == text:lower() then place = p end
    end

    if not place then
      print("forecast: Weather has no place called " .. text
            .. " - give its latitude and longitude, as -34.91,-56.16")
      return
    end
  end
end

local places = place and { place } or weather.places()

if #places == 0 then
  print("forecast: Weather has no places - name one, for example forecast -34.91,-56.16")
  return
end

local units = weather.settings().units

local function say(p, f)
  local t = now()
  local words_, _ = weather.condition(f.now.code, f.now.is_day)
  local today = weather.today(f, t)

  print(("%s: %s, %s, feels like %s; high %s, low %s"):format(p.name,
        weather.show(f.now.temp, "temperature", units), words_,
        weather.show(f.now.feels, "temperature", units),
        weather.show(today and today.high, "temperature", units),
        weather.show(today and today.low, "temperature", units)))

  local hours = weather.ahead(f, t)
  local line = {}

  for k = 1, math.min(6, #hours) do
    line[#line + 1] = ("%s %s"):format(weather.hm(hours[k].time, f),
                                       weather.show(hours[k].temp, "temperature", units))
  end

  print("  next hours: " .. table.concat(line, ", "))

  for k = 1, math.min(3, #f.days) do
    local d = f.days[k]

    print(("  %-5s %s to %s, %s, rain %d%%"):format(weather.day_name(d.time, f, t),
          weather.show(d.low, "temperature", units), weather.show(d.high, "temperature", units),
          (weather.condition(d.code, 1)), d.chance or 0))
  end

  for _, w in ipairs(weather.warnings(f, t)) do print("  warning: " .. w.words) end

  print(("  %d hours, %d days, %s"):format(#f.hours, #f.days,
        f.age and ("from " .. weather.age_words(f.age)) or "fetched now"))
end

for _, p in ipairs(places) do
  local f, why

  if kept then
    f, why = weather.forecast(p, now())
  else
    print(("forecast: asking for %s at %s"):format(p.name, weather.id(p.lat, p.lon)))
    f, why = weather.fetch(p, { source = source, now = now() })

    -- Not reached: what was kept last is still worth saying, and how old.
    if not f then
      print(("forecast: couldn't fetch %s: %s"):format(p.name, tostring(why)))
      f = weather.forecast(p, now())
      if f then print("forecast: the last one saved, from " .. weather.age_words(f.age or 0)) end
    end
  end

  if f then
    say(p, f)
  else
    print(("forecast: nothing for %s: %s"):format(p.name, tostring(why)))
  end
end

-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Time zones from the tz database (`docs/timesync.md` T5).
--
--   local tzif = use("/Kosmos/Libraries/tzif.lua")
--   local zone = tzif.zone("America/Montevideo")   -- nil and why if unknown
--   local seconds, abbr, dst = tzif.offset(zone, epoch)
--   tzif.cities()                                  -- zone1970.tab, as a list
--
-- The image carries every zone as `zic -b slim` writes it, packed into
-- `zoneinfo/zones` by `tools/tzpack.py`: a line `KZONES 1`, a line per name,
-- `NAME AT LENGTH`, an empty line, then the files. A link shares its
-- target's bytes.

local tzif = {}

-- Reads `n` bytes from `s` at `at` as an unsigned big-endian number.
local function u(s, at, n)
  local v = 0

  for i = at, at + n - 1 do v = v * 256 + s:byte(i) end

  return v
end

-- The same, signed.
local function i(s, at, n)
  local v = u(s, at, n)

  if v >= 2 ^ (8 * n - 1) then v = v - 2 ^ (8 * n) end

  return math.tointeger(v) or v
end

-- A TZif file's transitions, its local time types and its closing rule.
-- Nil and why for anything that is not one.
function tzif.parse(s)
  if type(s) ~= "string" or s:sub(1, 4) ~= "TZif" or #s < 44 then
    return nil, "not a TZif file"
  end

  local function counts(at)
    return u(s, at + 20, 4), u(s, at + 24, 4), u(s, at + 28, 4),
           u(s, at + 32, 4), u(s, at + 36, 4), u(s, at + 40, 4)
  end

  -- Version 1 data is skipped: every file zic writes has the 64-bit block.
  local isut, isstd, leap, timecnt, typecnt, charcnt = counts(1)
  local at = 45 + timecnt * 5 + typecnt * 6 + charcnt + leap * 8 + isstd + isut

  if s:byte(5) == 0 or s:sub(at, at + 3) ~= "TZif" then
    return nil, "a version 1 TZif file"
  end

  isut, isstd, leap, timecnt, typecnt, charcnt = counts(at)
  at = at + 44

  local zone = { times = {}, index = {}, types = {} }

  for k = 1, timecnt do zone.times[k] = i(s, at + (k - 1) * 8, 8) end
  at = at + timecnt * 8

  for k = 1, timecnt do zone.index[k] = s:byte(at + k - 1) + 1 end
  at = at + timecnt

  local names_at = at + typecnt * 6

  for k = 1, typecnt do
    local p = at + (k - 1) * 6
    local from = names_at + s:byte(p + 5)

    zone.types[k] = { offset = i(s, p, 4), dst = s:byte(p + 4) == 1,
                      abbr = s:match("^[^%z]*", from) }
  end

  at = names_at + charcnt + leap * 12 + isstd + isut
  zone.rule = s:match("^\n([^\n]*)\n", at)

  if not zone.rule then return nil, "a TZif file with no closing rule" end

  zone.posix = tzif.rule(zone.rule)
  return zone
end

-- A name in a rule: letters, or anything between < and >.
local function rule_name(r, at)
  if r:sub(at, at) == "<" then
    local close = r:find(">", at, true)

    if not close then return nil end
    return r:sub(at + 1, close - 1), close + 1
  end

  local name = r:match("^%a+", at)

  if not name or #name < 3 then return nil end
  return name, at + #name
end

-- `[+-]hh[:mm[:ss]]` as seconds, and where it ends.
local function rule_time(r, at)
  local sign, h, rest = r:match("^([+-]?)(%d+)()", at)

  if not h then return nil end

  local seconds = tonumber(h) * 3600

  for _, unit in ipairs({ 60, 1 }) do
    local n, after = r:match("^:(%d+)()", rest)

    if not n then break end
    seconds, rest = seconds + tonumber(n) * unit, after
  end

  return sign == "-" and -seconds or seconds, rest
end

-- A rule's date: `Mm.w.d`, `Jn` or `n`, and its time, 02:00 when unsaid.
local function rule_date(r, at)
  local date = {}
  local m, w, d, rest = r:match("^M(%d+)%.(%d)%.(%d)()", at)

  if m then
    date.month, date.week, date.day = tonumber(m), tonumber(w), tonumber(d)
  else
    local j, n

    j, n, rest = r:match("^(J?)(%d+)()", at)
    if not n then return nil end
    date.julian, date.n = j == "J", tonumber(n)
  end

  date.time = 7200
  if r:sub(rest, rest) == "/" then
    date.time, rest = rule_time(r, rest + 1)
    if not date.time then return nil end
  end

  return date, rest
end

-- A POSIX TZ string, as zic writes it at a file's end: the standard name
-- and offset, and the summer name, offset and dates when there is one.
-- Offsets are seconds east of UTC. Nil for a rule it cannot read.
function tzif.rule(r)
  local p, at = {}, 1

  p.std, at = rule_name(r, at)
  if not p.std then return nil end

  local west

  west, at = rule_time(r, at)
  if not west then return nil end
  p.std_offset = -west

  if at > #r then return p end

  p.dst, at = rule_name(r, at)
  if not p.dst then return nil end

  p.dst_offset = p.std_offset + 3600
  if r:sub(at, at) ~= "," then
    west, at = rule_time(r, at)
    if not west then return nil end
    p.dst_offset = -west
  end

  if r:sub(at, at) ~= "," then return nil end
  p.start, at = rule_date(r, at + 1)
  if not p.start or r:sub(at, at) ~= "," then return nil end
  p["end"], at = rule_date(r, at + 1)
  if not p["end"] or at <= #r then return nil end

  return p
end

-- Days from 1970-01-01 to a date (Howard Hinnant's days_from_civil).
local function days(y, m, d)
  y = m <= 2 and y - 1 or y

  local era = y // 400
  local yoe = y - era * 400
  local doy = (153 * (m > 2 and m - 3 or m + 9) + 2) // 5 + d - 1
  local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy

  return era * 146097 + doe - 719468
end

local function leap(y) return y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0) end

local MONTH_DAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

-- The day a rule's date falls on in year `y`, as days since 1970.
local function rule_day(date, y)
  if date.month then
    local first = days(y, date.month, 1)
    local weekday = (first + 4) % 7                     -- 1970-01-01 was a Thursday
    local day = first + (date.day - weekday) % 7 + (date.week - 1) * 7
    local length = MONTH_DAYS[date.month] + ((date.month == 2 and leap(y)) and 1 or 0)

    while day >= first + length do day = day - 7 end
    return day
  elseif date.julian then
    -- 1 to 365, February 29 never counted.
    local n = date.n

    if leap(y) and n >= 60 then n = n + 1 end
    return days(y, 1, 1) + n - 1
  end

  return days(y, 1, 1) + date.n
end

-- The rule's offset at `t`: summer between its start, in standard time,
-- and its end, in summer time. Southern zones' summer spans the new year.
local function rule_offset(p, t)
  if not p.dst then return p.std_offset, p.std, false end

  local y = (t + p.std_offset) // 86400
  local year = 1970 + y // 365

  while days(year, 1, 1) > y do year = year - 1 end
  while days(year + 1, 1, 1) <= y do year = year + 1 end

  local function summer(yr)
    local from = rule_day(p.start, yr) * 86400 + p.start.time - p.std_offset
    local to = rule_day(p["end"], yr) * 86400 + p["end"].time - p.dst_offset

    if from < to then return t >= from and t < to end
    return t < to or t >= from
  end

  if summer(year) then return p.dst_offset, p.dst, true end
  return p.std_offset, p.std, false
end

-- Seconds east of UTC at `epoch` in `zone`, its abbreviation, and whether
-- it is summer time.
function tzif.offset(zone, epoch)
  local times = zone.times

  if #times == 0 or epoch >= times[#times] then
    if zone.posix then return rule_offset(zone.posix, epoch) end

    local ty = zone.types[zone.index[#times] or 1]
    return ty.offset, ty.abbr, ty.dst
  end

  if epoch < times[1] then
    local ty = zone.types[1]
    return ty.offset, ty.abbr, ty.dst
  end

  local lo, hi = 1, #times

  while lo < hi do
    local mid = (lo + hi + 1) // 2

    if times[mid] <= epoch then lo = mid else hi = mid - 1 end
  end

  local ty = zone.types[zone.index[lo]]
  return ty.offset, ty.abbr, ty.dst
end

-- The packed zones: their index read once, each file parsed once.
local pack, index, parsed = nil, nil, {}

function tzif.read_pack(bytes)
  pack, index, parsed = bytes, {}, {}

  if type(bytes) ~= "string" or bytes:sub(1, 9) ~= "KZONES 1\n" then
    pack, index = nil, nil
    return nil, "not a zone pack"
  end

  local body = bytes:find("\n\n", 1, true)

  for name, at, length in bytes:sub(10, body):gmatch("(%S+) (%d+) (%d+)\n") do
    index[name] = { body + 2 + tonumber(at), tonumber(length) }
  end

  return true
end

local function loaded()
  if index then return true end
  if not (sys and sys.asset) then return nil, "no zones in this image" end

  return tzif.read_pack(sys.asset("zoneinfo/zones"))
end

-- A zone by its name, `America/Montevideo`. Nil and why if there is none.
function tzif.zone(name)
  if parsed[name] then return parsed[name] end

  local ok, why = loaded()

  if not ok then return nil, why end

  local e = index[tostring(name)]

  if not e then return nil, "no zone called " .. tostring(name) end

  local zone, bad = tzif.parse(pack:sub(e[1], e[1] + e[2] - 1))

  parsed[name] = zone
  return zone, bad
end

-- Whether `name` is a zone this image carries.
function tzif.known(name)
  return loaded() and index[tostring(name)] ~= nil or false
end

-- The zones people choose from, from `zone1970.tab`: a table per zone with
-- `name`, `countries` (ISO codes, comma separated) and `comment`, in the
-- file's order.
function tzif.cities(text)
  text = text or (sys and sys.asset and sys.asset("zoneinfo/zone1970.tab"))

  local out = {}

  for line in tostring(text or ""):gmatch("[^\n]+") do
    if line:sub(1, 1) ~= "#" then
      local countries, _, name, comment = line:match("^([^\t]+)\t([^\t]+)\t([^\t]+)\t?(.*)$")

      if name then
        out[#out + 1] = { name = name, countries = countries, comment = comment }
      end
    end
  end

  return out
end

return tzif

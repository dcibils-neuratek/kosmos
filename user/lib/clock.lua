-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What time it is here, as opposed to what time it is.
--
-- `/Devices/clock` answers in UTC. This turns that into the time on the wall
-- where the machine is: by a zone from the tz database (`tzif.lua`,
-- `docs/timesync.md` T5), which knows each place's summer time and its
-- history, or by a fixed offset when that is what was chosen. The settings
-- file "clock" keeps `zone`, a name like `America/Montevideo`, or `offset`,
-- minutes east of UTC; a zone wins.

local clock = {}

-- Kept by the settings kit, as "clock" (`prefs.lua`).
local function prefs() return use("/Kosmos/Libraries/prefs.lua") end

--
-- Days since 1970 into a year, month and day.
--
-- Howard Hinnant's `civil_from_days`, exact for the proleptic Gregorian
-- calendar with no table and no loop over years: it shifts the era to begin
-- on 1 March, which puts the leap day at the *end* of the year rather than
-- in a hole in the middle of one, and then the months tile evenly.
--
-- The same lines are in `init.lua`, for `/Devices/clock` itself, and that is a
-- real duplicate rather than an oversight. `init.lua` is the process that
-- serves `/Kosmos/Libraries`, so it cannot `use()` something out of a namespace it has
-- not finished building - and a machine that could not say what time it is
-- until its library server was up would be one you could not debug.
--
local function civil(days)
  local z = days + 719468
  local era = (z >= 0 and z or z - 146096) // 146097
  local doe = z - era * 146097
  local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
  local y = yoe + era * 400
  local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
  local mp = (5 * doy + 2) // 153
  local d = doy - (153 * mp + 2) // 5 + 1
  local m = mp + (mp < 10 and 3 or -9)

  if m <= 2 then y = y + 1 end

  return y, m, d
end

clock.DAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
clock.MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun",
                 "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
clock.FULL_MONTHS = { "January", "February", "March", "April", "May", "June",
                      "July", "August", "September", "October", "November",
                      "December" }

-- A time as IRCv3 and ISO 8601 write it, in UTC: 2026-12-27T18:05:09.250Z.
function clock.iso(epoch, ms)
  local y, m, d = civil(epoch // 86400)
  local s = epoch % 86400

  return ("%04d-%02d-%02dT%02d:%02d:%02d.%03dZ"):format(y, m, d, s // 3600, s % 3600 // 60,
                                                        s % 60, ms or 0)
end

--
-- Minutes east of UTC at `epoch`, or now: Montevideo is -180, Berlin 60 in
-- winter and 120 in summer. The settings are read each time, so a change
-- shows in the bar at once; a zone's file is read once a process.
--
function clock.offset(epoch)
  local saved = prefs().read("clock")
  local zone = type(saved.zone) == "string" and use("/Kosmos/Libraries/tzif.lua").zone(saved.zone)

  if zone then
    epoch = epoch or (sys.info() or {}).epoch or 0
    return use("/Kosmos/Libraries/tzif.lua").offset(zone, epoch) // 60
  end

  if type(saved.offset) == "number" then
    return saved.offset
  end

  return 0
end

-- The zone's name when one is chosen, `America/Montevideo`, or nil.
function clock.zone()
  local saved = prefs().read("clock")

  if type(saved.zone) == "string" and use("/Kosmos/Libraries/tzif.lua").known(saved.zone) then
    return saved.zone
  end
end

--
-- **The offsets anybody lives at**, in minutes east of UTC: every whole hour
-- from -12 to +14, and the half and quarter hours places actually keep -
-- Newfoundland, India, Nepal, the Chathams. One list, read by Preferences'
-- Date & Time page - which a window of its own read too until 5 October
-- 2026, when it went for being the page twice.
--
clock.OFFSETS = {
  -720, -660, -600, -570, -540, -480, -420, -360, -300, -240, -210, -180,
  -120, -60, 0, 60, 120, 180, 210, 240, 270, 300, 330, 345, 360, 390, 420,
  480, 540, 570, 600, 630, 660, 720, 765, 780, 840,
}

--
-- The offset as people write it: UTC-03:00.
--
-- Signed and zero-padded, because "UTC-3" and "UTC-3:30" do not line up in
-- a list and this is chosen from a list.
--
function clock.offset_name(minutes)
  local sign = minutes < 0 and "-" or "+"
  local abs = minutes < 0 and -minutes or minutes

  return ("UTC%s%02d:%02d"):format(sign, abs // 60, abs % 60)
end

--
-- Now, where you are. Nil when the machine has no clock at all.
--
function clock.now()
  local dev = fs.read("/Devices/clock")

  if type(dev) ~= "table" or not dev.epoch then return nil end

  return clock.at(dev.epoch)
end

--
-- **Any moment, where you are**: `now`'s answer for `epoch` rather than for
-- this second - a file's Modified (`roadmap.md` 6za step b), which is a
-- date the disk kept rather than the time it is.
--
function clock.at(epoch, offset)
  offset = offset or clock.offset(epoch)
  local local_epoch = epoch + offset * 60

  -- Floor division, so a machine set west of UTC on the first hours of the
  -- day lands on the previous day rather than on day zero of nothing.
  local days = local_epoch // 86400
  local secs = local_epoch % 86400

  local y, m, d = civil(days)

  return {
    year = y, month = m, day = d,
    hour = secs // 3600, min = (secs % 3600) // 60, sec = secs % 60,

    -- 1 January 1970 was a Thursday, which is where the 4 comes from.
    weekday = (days + 4) % 7,

    offset = offset,
    epoch = epoch,
  }
end

function clock.time_string(now)
  now = now or clock.now()

  if not now then return "--:--" end

  return ("%02d:%02d"):format(now.hour, now.min)
end

-- As the drawings write a file's date: 27 September 2026, 18:42.
function clock.long_string(t)
  if not t then return "no clock" end

  return ("%d %s %d, %02d:%02d"):format(t.day, clock.FULL_MONTHS[t.month],
                                        t.year, t.hour, t.min)
end

--
-- **A moment as a list of files says it** (`docs/sharing.html`'s Modified
-- column): "Today, 11:20", "Yesterday, 23:51", or "3 Oct 2026, 22:14" -
-- against `now`, both seconds since 1970, in local time at `offset`
-- minutes (`clock.offset()` when not given: a list of two thousand asks it
-- once and hands it in, since it is a read of the settings each time).
--
function clock.relative(epoch, now, offset)
  offset = offset or clock.offset()

  local t = clock.at(epoch, offset)
  local day = (epoch + offset * 60) // 86400
  local today = (now + offset * 60) // 86400
  local hm = ("%02d:%02d"):format(t.hour, t.min)

  if day == today then return "Today, " .. hm end
  if day == today - 1 then return "Yesterday, " .. hm end

  return ("%d %s %d, %s"):format(t.day, clock.MONTHS[t.month], t.year, hm)
end

--
-- **And a day as a list of recent things says it**: "today", "yesterday",
-- or "2 Oct" - Connect to Server's recent servers.
--
function clock.day_word(epoch, now, offset)
  offset = offset or clock.offset()

  local day = (epoch + offset * 60) // 86400
  local today = (now + offset * 60) // 86400

  if day == today then return "today" end
  if day == today - 1 then return "yesterday" end

  local t = clock.at(epoch, offset)

  return ("%d %s"):format(t.day, clock.MONTHS[t.month])
end

function clock.date_string(now)
  now = now or clock.now()

  if not now then return "no clock" end

  return ("%s %d %s"):format(clock.DAYS[now.weekday + 1], now.day,
                             clock.MONTHS[now.month])
end

--
-- **The date in figures, day first**: 06/12/2026, as the one bar's tray
-- writes it under the time (`docs/dockposition.html`) - or 06/12 with
-- `year` false, where a column 76 points wide has no room for the year.
--
function clock.figures(now, year)
  now = now or clock.now()

  if not now then return "--/--" end
  if year == false then return ("%02d/%02d"):format(now.day, now.month) end

  return ("%02d/%02d/%04d"):format(now.day, now.month, now.year)
end

--
-- **A moment in the name of a file a program saves**: 2026-10-05-142301.
-- No spaces, so a prompt can name it, and it sorts as the moments do.
-- `screenshot`, `profile` and Disk Benchmark each wrote it out themselves.
--
function clock.stamp(t)
  return ("%04d-%02d-%02d-%02d%02d%02d"):format(t.year, t.month, t.day,
                                               t.hour, t.min, t.sec)
end

--
-- **And in the name of one a person keeps**: 2026-10-05 14.23, to the
-- minute and with a dot where a colon may not go - a recording's, an
-- export's - and a number after it for a second one in the same minute,
-- which is `files.free_name`'s to add.
--
function clock.minute_stamp(t)
  return ("%04d-%02d-%02d %02d.%02d"):format(t.year, t.month, t.day,
                                            t.hour, t.min)
end

--
-- **How long something lasts, as a player shows it**: 3:07 - minutes, and
-- the seconds in two digits. An hour is 60:00 rather than 1:00:00, as a
-- song's length and a film's place have always been written here. Music,
-- Video, the camera's recording and Groove's song each had a copy.
--
function clock.duration(seconds)
  local whole = math.floor(tonumber(seconds) or 0)

  return ("%d:%02d"):format(whole // 60, whole % 60)
end


--
-- **How long something has been going, in words**: "2 hours, 14 minutes",
-- "38 minutes", "12 seconds", and past a day "3 days, 2 hours" - the two
-- largest units and no more. Preferences' Up for and `neofetch`'s Uptime,
-- which had it inside it (`docs/prefsystem.md`).
--
function clock.span(seconds)
  local s = math.max(0, math.floor(tonumber(seconds) or 0))
  local function n(count, word)
    return ("%d %s%s"):format(count, word, count == 1 and "" or "s")
  end

  local minutes, hours, days = s // 60, s // 3600, s // 86400

  if days > 0 then return n(days, "day") .. ", " .. n(hours % 24, "hour") end
  if hours > 0 then return n(hours, "hour") .. ", " .. n(minutes % 60, "minute") end
  if minutes > 0 then return n(minutes, "minute") end

  return n(s, "second")
end

return clock

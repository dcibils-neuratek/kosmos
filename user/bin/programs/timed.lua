-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs clock
-- kosmos: folders Preferences/clock, Preferences/timesync
-- timed: the time from a time server, over SNTP (`docs/timesync.md` T3).
--
--   timed                 asks at boot and every four hours, until stopped
--   timed now [SERVER]    asks once, says what it found, and ends
--   timed status          says when the clock was last set, and from where
--   timed zone            asks where this network is, and keeps the zone
--
-- A server is a name or an address, with `:PORT` when it is not 123. The
-- shell starts it at boot. It reads `auto`, `server` and `auto_zone` from
-- `/Home/Preferences/clock`, or the server from the boot option
-- `opt/kosmos/timeserver` (`off`: none), and writes what happened to
-- `/Home/Preferences/timesync`, which Preferences shows.
--
-- The zone (`docs/timesync.md` T6) is asked of a web service once the clock
-- is right, since HTTPS checks dates, and again only when the network's
-- address or router changes. The boot option `opt/kosmos/zoneservice`
-- names another service, for a test.
--

local sntp = use("/Kosmos/Libraries/sntp.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local timesync = use("/Kosmos/Libraries/timesync.lua")
local http = use("/Kosmos/Libraries/http.lua")
local tzif = use("/Kosmos/Libraries/tzif.lua")

local SERVER = "pool.ntp.org"
local ZONE_SERVICE = "https://ipapi.co/timezone/"
local EVERY = 4 * 3600           -- seconds between asks after a success
local JITTER = 600               -- up to this many seconds added to each
local RETRY_FIRST, RETRY_MOST = 60, 3600
local NEVER_SOONER = 15          -- RFC 4330 section 10
local CHECK_OVER = 3600          -- a jump this large needs a second server
local AGREE = 1                  -- within this many seconds

local info = sys.info() or {}
local tick_hz = info.tick_hz or 250
local counter_hz = info.counter_hz or 1

local function now() return (sys.info() or {}).epoch or 0 end

local function settings()
  local s = prefs.read("clock")
  local booted = sys.boot("opt/kosmos/timeserver")

  if booted and booted ~= "" then return true, booted end

  return s.auto ~= false, type(s.server) == "string" and s.server ~= "" and s.server or SERVER
end

-- A server's address and port: four bytes and a number, or nil.
local function locate(server)
  local name, port = server:match("^(.-):(%d+)$")

  name, port = name or server, tonumber(port) or sntp.PORT

  return ipv4.bytes(name) or fs.resolve(name, 5 * tick_hz), port
end

local function status() return timesync.read() end

-- Writes what a sync found, keeping what the zone's ask left there.
local function keep(t)
  local was = status()

  t.network, t.zone, t.zone_from = was.network, was.zone, was.zone_from
  prefs.write(timesync.FILE, t)
end

-- Eight random bytes for the request's stamp, or the counter's on a machine
-- with no source of randomness, where `crypto.random` raises.
local function stamp()
  local ok, crypto = pcall(use, "/Kosmos/Kits/crypto")
  local made, bytes = pcall(function() return ok and crypto.random(8) end)

  return made and bytes or string.pack(">I8", sys.ticks())
end

-- One question to one address. The moment the answer stands for, in
-- seconds since 1970 with a fraction, or nil, why and the kiss code.
local function ask(address, port)
  local sock, code, why = fs.udp("/Network", 0)

  if not sock then return nil, tostring(why or code) end

  local mine = stamp()
  local sent = sys.ticks()

  if not sock:send(address, port, sntp.request(mine)) then
    sock:close()
    return nil, "no room to send"
  end

  local deadline = sent + 5 * counter_hz
  local reply

  while not reply and sys.ticks() < deadline do
    reply = sock:receive()

    if not reply then sock:wait(tick_hz // 4) end
  end

  local got = sys.ticks()

  sock:close()

  if not reply then return nil, "no answer" end

  local r, bad = sntp.decode(reply)

  if not r then return nil, bad end

  local ok, refused, kiss = sntp.check(r, mine)

  if not ok then return nil, refused, kiss end

  -- The round trip by the counter, less the time the server held it.
  local trip = (got - sent) / counter_hz
  local held = (r.transmit or 0) - (r.receive or r.transmit or 0)

  return r.transmit + math.max(trip - held, 0) / 2
end

-- The kiss codes that mean "stop asking this address" (RFC 4330 section 8).
local STOP = { DENY = true, RSTR = true }

local refused = {}               -- addresses that said DENY or RSTR
local synced_this_boot = false

-- Asks `server`, sets the clock, and keeps what happened. Returns true, or
-- nil, why, the kiss code, and whether a question was sent.
local function sync(server)
  local address, port = locate(server)

  if not address then return nil, "no network" end

  if refused[address] then return nil, "the time server refused it before" end

  local moment, bad, kiss = ask(address, port)

  if not moment then
    if STOP[kiss] then refused[address] = true end
    return nil, bad, kiss, true
  end

  local before = now()
  local off = moment - before

  -- A large jump after this boot's first sync must agree with a second
  -- address, which the pool's DNS gives on the next ask.
  if synced_this_boot and math.abs(off) > CHECK_OVER then
    local other = locate(server)
    local second = other and other ~= address and ask(other, port)

    if not second or math.abs(second - moment) > AGREE then
      return nil, ("%s says the clock is %d s off, and no second server agreed"):format(
        server, math.floor(off))
    end
  end

  local seconds = math.floor(moment)
  local ok, set_why = sys.clock_set(seconds, math.floor((moment - seconds) * 1e9))

  if not ok then return nil, "the clock could not be set: " .. tostring(set_why) end

  synced_this_boot = true
  keep({ set = seconds, asked = seconds, server = server, address = ipv4.text(address),
         offset = off })
  return true
end

-- One ask, noted whether it worked. A server is asked at most once every
-- fifteen seconds; a try that sent nothing does not count. An ask that
-- seems to be in the future was made by a clock that was later corrected,
-- so it does not hold the next one back.
local function once(server)
  local last = status()
  local since = last.asked and now() - last.asked

  if last.server == server and since and since >= 0 and since < NEVER_SOONER then
    return last.why == nil, last
  end

  local ok, why, kiss, sent = sync(server)

  if not ok then
    last.asked = sent and now() or nil
    last.server, last.why, last.kiss = server, why, kiss
    keep(last)
  end

  return ok, status(), kiss
end

-- The network as the zone was last asked for: its address and router.
local function network_key()
  local ok, net = pcall(fs.net_info, "/Network")

  if not ok or type(net) ~= "table" or not ipv4.given(net.address) then return nil end
  return ipv4.text(net.address) .. " " .. ipv4.text(net.gateway, "none")
end

-- Asks the zone service where this network is and keeps the zone it
-- names, when this image carries it. The zone, or nil and why. Asked `by_itself`,
-- a zone a person chose while the service was answering stays.
local function ask_zone(by_itself)
  local booted = sys.boot("opt/kosmos/zoneservice")
  local service = booted and booted ~= "" and booted or ZONE_SERVICE
  local reply, why = http.get(service)

  if not reply then return nil, tostring(why) end

  local code, _, body = http.parse(reply)
  local name = tostring(body):match("^%s*(%S+)%s*$")

  if code ~= 200 then return nil, "the service answered " .. code end
  if not name or not tzif.known(name) then
    return nil, ("%q is not a zone"):format(tostring(name or body):sub(1, 40))
  end

  local t = prefs.read("clock")

  if by_itself and t.auto_zone == false then return nil, "a city was chosen meanwhile" end
  t.zone = name
  prefs.write("clock", t)

  local kept = status()

  kept.network, kept.zone, kept.zone_from = network_key(), name, service
  prefs.write(timesync.FILE, kept)
  return name
end

local verb = tostring(args or ""):match("%S+")
local named = tostring(args or ""):match("^%S+%s+(%S+)")

if verb == "status" then
  local zone = prefs.read("clock").zone

  print(("timed: %s;%s the clock reads %d"):format(timesync.said(status()),
        type(zone) == "string" and (" the zone is " .. zone .. ";") or "", now()))
  return
end

if verb == "now" then
  local before = status().asked

  -- The `timed` started at boot holds the right to set the clock, so it is
  -- asked when it is there; a named server is asked from here.
  if not named and timesync.ask() then
    local deadline = sys.ticks() + 8 * counter_hz

    while status().asked == before and sys.ticks() < deadline do
      sys.sleep(tick_hz // 4)
    end

    print("timed: " .. timesync.said(status()))
    return
  end

  local _, t = once(named or select(2, settings()))

  print("timed: " .. timesync.said(t))
  return
end

if verb == "zone" then
  local name, why = ask_zone()

  print("timed: " .. (name and ("the zone is " .. name) or ("no zone: " .. why)))
  return
end

if verb then
  print("timed: [now [SERVER] | status | zone]")
  return
end

if sys.boot("opt/kosmos/timeserver") == "off" then return end

local control = sys.endpoint()

if control then fs.send("/Running", { type = "register", name = "timed" }, control) end

-- Waits `seconds`, or less when somebody asks for the time now (`timesync.ask`).
-- True when asked.
local function rest(seconds)
  if not control then
    sys.sleep(math.max(1, math.floor(seconds * tick_hz)))
    return false
  end

  local deadline = sys.ticks() + seconds * counter_hz

  while sys.ticks() < deadline do
    local left = math.max(1, math.floor((deadline - sys.ticks()) / counter_hz * tick_hz))
    local req, who = sys.receive(control, false, left)

    if type(req) == "table" and not req.pulse then
      if req.type == "now" then
        pcall(sys.reply, who, { ok = true })
        return true
      end

      pcall(sys.reply, who, { ok = false, error = "timed answers now" })
    elseif req == nil then
      return false
    end
  end

  return false
end

-- At boot the network may not have an address yet: asked every two seconds
-- for a minute, then left to the schedule.
local wait = RETRY_FIRST
local started = now()
local asked = false

while true do
  local auto, server = settings()
  local ok, _, kiss

  if auto or asked then
    ok, _, kiss = once(server)
  end

  -- The zone, once the clock is right, when the network is a new one.
  if ok and prefs.read("clock").auto_zone ~= false then
    local key = network_key()

    if key and key ~= status().network then
      local name, why = ask_zone(true)

      print("timed: " .. (name and ("the zone is " .. name) or ("no zone: " .. why)))
    end
  end

  if not auto then
    asked = rest(60)
  elseif ok then
    wait = RETRY_FIRST
    asked = rest(EVERY + sys.ticks() % (JITTER + 1))
  elseif not synced_this_boot and now() - started < 60 then
    asked = rest(2)
  else
    if kiss == "RATE" then wait = wait * 2 end

    asked = rest(wait)
    wait = math.min(wait * 2, RETRY_MOST)
  end
end

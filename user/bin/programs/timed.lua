-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: needs clock
-- timed: the time from a time server, over SNTP (`docs/timesync.md` T3).
--
--   timed                 asks at boot and every four hours, until stopped
--   timed now [SERVER]    asks once, says what it found, and ends
--   timed status          says when the clock was last set, and from where
--
-- A server is a name or an address, with `:PORT` when it is not 123. The
-- shell starts it at boot. It reads `auto` and `server` from
-- `/Home/Preferences/clock`, or the server from the boot option
-- `opt/kosmos/timeserver` (`off`: none), and writes what happened to
-- `/Home/Preferences/timesync`, which Preferences shows.
--

local sntp = use("/Kosmos/Libraries/sntp.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")

local SERVER = "pool.ntp.org"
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

local function status() return prefs.read("timesync") end

local function keep(t) prefs.write("timesync", t) end

-- Eight random bytes for the request's stamp, or the counter's where the
-- Crypto Kit has no generator.
local function stamp()
  local ok, crypto = pcall(use, "/Kosmos/Kits/crypto")
  local bytes = ok and crypto and crypto.random(8)

  return bytes or string.pack(">I8", sys.ticks())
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

-- What happened, in a line a person reads.
local function said(t)
  if t.why then
    return ("not set: %s (%s)"):format(t.why, t.server or SERVER)
  elseif t.set then
    return ("set from %s (%s); the clock was %.1f s %s"):format(
      t.server or SERVER, t.address or "?", math.abs(t.offset or 0),
      (t.offset or 0) >= 0 and "slow" or "fast")
  end

  return "never set"
end

-- One ask, noted whether it worked. A server is asked at most once every
-- fifteen seconds; a try that sent nothing does not count.
local function once(server)
  local last = status()

  if last.server == server and last.asked and now() - last.asked < NEVER_SOONER then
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

local verb = tostring(args or ""):match("%S+")

if verb == "status" then
  print(("timed: %s; the clock reads %d"):format(said(status()), now()))
  return
end

if verb == "now" then
  local _, t = once(tostring(args):match("^%S+%s+(%S+)") or select(2, settings()))

  print("timed: " .. said(t))
  return
end

if verb then
  print("timed: [now | status]")
  return
end

if sys.boot("opt/kosmos/timeserver") == "off" then return end

-- At boot the network may not have an address yet: asked every two seconds
-- for a minute, then left to the schedule.
local wait = RETRY_FIRST
local started = now()

while true do
  local auto, server = settings()
  local ok, _, kiss

  if auto then
    ok, _, kiss = once(server)
  end

  if not auto then
    sys.sleep(60 * tick_hz)
  elseif ok then
    wait = RETRY_FIRST
    sys.sleep((EVERY + (sys.ticks() % (JITTER + 1))) * tick_hz)
  elseif not synced_this_boot and now() - started < 60 then
    sys.sleep(2 * tick_hz)
  else
    if kiss == "RATE" then wait = wait * 2 end

    sys.sleep(wait * tick_hz)
    wait = math.min(wait * 2, RETRY_MOST)
  end
end

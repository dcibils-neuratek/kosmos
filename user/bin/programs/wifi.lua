-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: folders none
-- kosmos: needs wifi
-- Wi-Fi, at the prompt (`docs/wifi.md`).
--
--   wifi                           what the station is doing
--   wifi scan                      look, and list every network heard
--   wifi join NAME [PASSWORD]      join, and wait up to fifteen seconds
--                                  to say how it went
--   wifi leave
--   wifi off | wifi on             the radio off, leaving first, and on
--
-- The smallest thing that uses `/Devices/wifi` end to end, through
-- `wifi.lua`, as `bt` is for Bluetooth. A name with a space in it is
-- quoted: wifi join "Kosmos WPA2" kosmos-wifi

local wifi = use("/Kosmos/Libraries/wifi.lua")
local words = use("/Kosmos/Libraries/files.lua").words(args)
local tick_hz = (sys.info() or {}).tick_hz or 250

local function fail(why)
  print("wifi: " .. tostring(why))
end

local function say_state(s)
  if s.state == "connected" and s.joined then
    print(("wifi: joined %s, %s, channel %d, %s, %d dBm%s"):format(
      s.joined.ssid, s.joined.security, s.joined.channel,
      wifi.band(s.joined.channel) or "?", s.joined.rssi,
      s.mbps > 0 and (", %g Mb/s"):format(s.mbps) or ""))
  elseif s.state == "off" then
    print("wifi: the radio is off")
  elseif s.state ~= "idle" then
    print(("wifi: %s%s"):format(s.state, s.joined and (" " .. s.joined.ssid) or ""))
  elseif s.why ~= "" then
    print(("wifi: not joined: %s%s"):format(s.why, s.code ~= 0 and (" (code " .. s.code .. ")") or ""))
  else
    print(("wifi: not joined; %s radio %s"):format(s.radio, s.address))
  end
end

-- Asks four times a second until the state is not one on the way.
local function settle(seconds, busy)
  local s, why

  for _ = 1, seconds * 4 do
    sys.sleep(math.max(1, tick_hz // 4))
    s, why = wifi.state()
    if not s then return nil, why end
    if not busy[s.state] then return s end
  end

  return s
end

local verb = words[1]

if verb == nil then
  local s, why = wifi.state()
  if not s then return fail(why) end
  say_state(s)
elseif verb == "scan" then
  local s, why = wifi.scan()
  if not s then return fail(why) end

  local before = s.scans
  for _ = 1, 20 do
    sys.sleep(math.max(1, tick_hz // 4))
    s = wifi.state()
    if not s or s.scans > before then break end
  end

  local list, err = wifi.networks()
  if not list then return fail(err) end

  for _, n in ipairs(list) do
    print(("wifi:   %-32s %-6s channel %-3d %-7s %4d dBm  %s"):format(
      n.ssid ~= "" and n.ssid or "(hidden)", n.security, n.channel,
      wifi.band(n.channel) or "?", n.rssi, n.bssid))
  end

  print(("wifi: %d %s heard"):format(#list, #list == 1 and "network" or "networks"))
elseif verb == "join" then
  if not words[2] then return fail("join which network? wifi join NAME [PASSWORD]") end

  local s, why = wifi.join(words[2], words[3])
  if not s then return fail(why) end

  s, why = settle(15, { scanning = true, authenticating = true, associating = true,
                        handshake = true })
  if not s then return fail(why) end
  say_state(s)
elseif verb == "leave" then
  local s, why = wifi.leave()
  if not s then return fail(why) end
  say_state(s)
elseif verb == "off" or verb == "on" then
  local s, why = wifi.radio(verb == "on")
  if not s then return fail(why) end
  say_state(s)
else
  fail("wifi, wifi scan, wifi join NAME [PASSWORD], wifi leave, wifi off or wifi on")
end

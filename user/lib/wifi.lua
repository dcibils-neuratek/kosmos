-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Wi-Fi, from Lua: `/Devices/wifi`, the station `wifid` serves
-- (`docs/wifi.md`). The one door to it - the `wifi` program, and the
-- Network window's Wi-Fi page and the Deskbar's arcs when W9 draws them.
--
-- **The layout below is `wifiproto.h` written a second time**, asserted
-- when this loads, as `usb.lua` writes `usbproto.h`'s.
--
-- Nothing here waits for the air. `wifi.join` and `wifi.scan` answer at
-- once with the state, and a caller that wants to see a join through asks
-- `wifi.state()` on its own clock until `state` is "connected" or a reason
-- says why not.
--
--   wifi.state()                 -> {radio, state, reason, code, scans,
--                                    count, joined = network, address}
--   wifi.scan()                  -> the same, a scan under way
--   wifi.networks()              -> every network heard, strongest first
--   wifi.join(ssid, passphrase)  -> the state, or nil and a sentence
--   wifi.leave()                 -> the state
--   wifi.radio(on)               -> the state; off leaves first, and
--                                   `state` is "off" until it is on again
--
-- A network is {ssid, security, channel, rssi, bssid}. Each returns nil
-- and a sentence when there is no station to ask.

local wifi = {}

local PATH = "/Devices/wifi"

local OP_STATE, OP_SCAN, OP_LIST, OP_JOIN, OP_LEAVE, OP_RADIO = 1, 2, 3, 4, 5, 6
local PAGE = 16

local REQUEST = "<I4I4I4I4c32c64"
local HEAD = "<I4I4I4I4I4I4I4I4"
local NETWORK = "<c32I1I1I1i1c6c2"
local HEAD_BYTES = 32 + 44 + 8           -- through `address` and its padding

assert(#string.pack(REQUEST, 0, 0, 0, 0, "", "") == 112,
       "wifi: the request layout does not match wifiproto.h")
assert(#string.pack(NETWORK, "", 0, 0, 0, 0, "", "") == 44,
       "wifi: the network layout does not match wifiproto.h")

wifi.STATES = { [0] = "idle", "scanning", "authenticating", "associating",
                "handshake", "connected", "off" }

wifi.SECURITY = { [0] = "open", "WPA2", "WPA3", "other" }

-- `station.h`'s reasons, in its order, as a person would be told them.
wifi.REASONS = {
  [0] = "",
  "left",
  "no network of that name answered",
  "this network needs a password",
  "this network is open, and a password was given",
  "this network asks for a kind of security Kosmos does not speak yet",
  "the router refused to let this computer in",
  "the router did not answer",
  "the router refused to let this computer in",
  "the router did not answer",
  "the router never started the handshake",
  "wrong password",
  "the handshake failed",
  "the router sent this computer away",
  "the router sent this computer away",
}

wifi.ERRORS = { [1] = "there is no Wi-Fi radio", [2] = "the station did not understand that",
                [3] = "a WPA2 password is 8 to 63 characters",
                [4] = "Wi-Fi is turned off" }

local function network(bytes, at)
  local ssid, len, security, channel, rssi, bssid = string.unpack(NETWORK, bytes, at)

  return {
    ssid = ssid:sub(1, len), security = wifi.SECURITY[security] or "other",
    channel = channel, rssi = rssi,
    bssid = (bssid:gsub(".", function(c) return ("%02x:"):format(c:byte()) end)):sub(1, -2),
  }
end

local function ask(op, arg, ssid, passphrase)
  ssid, passphrase = ssid or "", passphrase or ""

  local reply, why = fs.raw(PATH, string.pack(REQUEST, op, arg or 0, #ssid, #passphrase,
                                              ssid, passphrase), nil, "wifi")

  if not reply then return nil, tostring(why) end
  if #reply < HEAD_BYTES then return nil, "the Wi-Fi station sent a reply of the wrong size" end

  local err, radio, state, reason, code, scans, count, listed = string.unpack(HEAD, reply)

  if err ~= 0 then return nil, wifi.ERRORS[err] or ("error " .. err) end

  local address = reply:sub(32 + 44 + 1, 32 + 44 + 6)
  local s = {
    radio = ({ [0] = "none", "simulated", "radio" })[radio] or "radio",
    state = wifi.STATES[state] or ("state " .. state),
    reason = reason, why = wifi.REASONS[reason] or "", code = code,
    scans = scans, count = count,
    address = (address:gsub(".", function(c) return ("%02x:"):format(c:byte()) end)):sub(1, -2),
    list = {},
  }

  if state >= 2 and state <= 5 then s.joined = network(reply, 33) end

  for i = 1, math.min(listed, (#reply - HEAD_BYTES) // 44) do
    s.list[i] = network(reply, HEAD_BYTES + (i - 1) * 44 + 1)
  end

  return s
end

function wifi.state() return ask(OP_STATE) end
function wifi.scan() return ask(OP_SCAN) end
function wifi.leave() return ask(OP_LEAVE) end
function wifi.radio(on) return ask(OP_RADIO, on and 1 or 0) end

function wifi.join(ssid, passphrase)
  if type(ssid) ~= "string" or #ssid == 0 or #ssid > 32 then
    return nil, "a network's name is 1 to 32 characters"
  end

  if passphrase and passphrase ~= "" and (#passphrase < 8 or #passphrase > 63) then
    return nil, wifi.ERRORS[3]
  end

  return ask(OP_JOIN, 0, ssid, passphrase)
end

function wifi.networks()
  local out, first = {}, 0

  repeat
    local s, why = ask(OP_LIST, first)

    if not s then return nil, why end

    for _, n in ipairs(s.list) do out[#out + 1] = n end
    first = first + #s.list
  until #s.list < PAGE or first >= s.count

  return out
end

return wifi

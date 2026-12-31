-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: words network
-- kosmos: says weak | fair | good | strong
-- Wi-Fi, from Lua: `/Devices/wifi`, the station `wifid` serves
-- (`docs/wifi.md`). The one door to it - the `wifi` program, the Network
-- window's Wi-Fi page, quick settings' list and the Deskbar's arcs (W9a).
--
-- **The layout below is `wifiproto.h` written a second time**, asserted
-- when this loads, as `usb.lua` writes `usbproto.h`'s.
--
-- Nothing here waits for the air. `wifi.join` and `wifi.scan` answer at
-- once with the state, and a caller that wants to see a join through asks
-- `wifi.state()` on its own clock until `state` is "connected" or a reason
-- says why not (`wifi.outcome`). A window asks all of it from its worker
-- (`win:ask`, `docs/nowait.md`), never from a paint or a click.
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
-- A network is {ssid, security, channel, rssi, bssid, mixed}. Each returns
-- nil and a sentence when there is no station to ask.
--
-- **What a window shows, in one place** (W9a), so the Network window, quick
-- settings and the Deskbar say a network the same way:
--
--   wifi.bars(rssi)              -> 0 to 3, the arcs filled
--   wifi.strength(rssi)          -> "strong", "good", "fair", "weak"
--   wifi.joinable(n)             -> true, or false and why not, in words
--   wifi.describe(n, known)      -> the line under a network's name
--   wifi.sorted(list, joined)    -> one row a name, its strongest access
--                                   point, the joined one first
--   wifi.outcome(s, asked)       -> "joining" | "joined" | "failed", words
--   wifi.look(scan)              -> {state, networks, known, heard}: what a
--                                   page shows, in one ask
--
-- **The networks remembered** (`docs/wifi.md` W9, question 2): each joined
-- network kept in the keyring through its `wifi` door - service the
-- network's name, account its security ("WPA2", or "open" with no secret),
-- the entry's at-start flag its "Join when Kosmos starts" - which W9b's
-- `wifid` reads at start to join the strongest known one.
--
--   wifi.can_remember()          -> whether this process holds the door
--   wifi.known()                 -> {ssid, security, at_start, id}, each
--   wifi.password(ssid, security)-> the secret kept, or nil and why
--   wifi.remember(ssid, security, password, at_start) -> true, or nil, why
--   wifi.at_start(ssid, security, on)                 -> true, or nil, why
--   wifi.forget(ssid)            -> true, or nil and why

local wifi = {}

local PATH = "/Devices/wifi"

local OP_STATE, OP_SCAN, OP_LIST, OP_JOIN, OP_LEAVE, OP_RADIO = 1, 2, 3, 4, 5, 6
local PAGE = 16

local REQUEST = "<I4I4I4I4c32c64"
local HEAD = "<I4I4I4I4I4I4I4I4"
local NETWORK = "<c32I1I1I1i1c6I1c1"
local HEAD_BYTES = 32 + 44 + 8           -- through `address` and its padding

assert(#string.pack(REQUEST, 0, 0, 0, 0, "", "") == 112,
       "wifi: the request layout does not match wifiproto.h")
assert(#string.pack(NETWORK, "", 0, 0, 0, 0, "", 0, "") == 44,
       "wifi: the network layout does not match wifiproto.h")

wifi.STATES = { [0] = "idle", "scanning", "authenticating", "associating",
                "handshake", "connected", "off" }

wifi.SECURITY = { [0] = "open", "WPA2", "WPA3", "other" }

-- `station.h`'s reasons, in its order, as a person would be told them.
wifi.REASONS = {
  [0] = "",
  "left",
  "no network with that name answered",
  "this network needs a password",
  "this network is open and needs no password",
  "this network uses security Kosmos doesn't support yet",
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
                [4] = "Wi-Fi is off" }

-- `flags`, the first of the two bytes `wifiproto.h` keeps reserved after
-- the BSSID: bit 0 a router that offers WPA3 beside WPA2, joined over WPA2
-- (`WIFI_NET_MIXED`, asked for in W9a's shared change). Nought from a
-- `wifid` that does not set it, which reads as "not mixed".
local function network(bytes, at)
  local ssid, len, security, channel, rssi, bssid, flags = string.unpack(NETWORK, bytes, at)

  return {
    ssid = ssid:sub(1, len), security = wifi.SECURITY[security] or "other",
    channel = channel, rssi = rssi, mixed = (flags & 1) == 1,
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
    mbps = string.unpack("<I2", reply, 32 + 44 + 7) / 10,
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

--------------------------------------------------------------------------
-- What a window shows (W9a, `docs/wifi.html`).
--------------------------------------------------------------------------

--
-- **The arcs filled, from the signal**: the mockup's legend - strong, good,
-- fair, weak - at the thresholds most desktops draw them at. Three arcs at
-- -55 dBm and better, two to -67, one to -78, and the dot alone below.
--
wifi.STRENGTH = { [0] = "weak", "fair", "good", "strong" }

function wifi.bars(rssi)
  rssi = tonumber(rssi) or -100

  if rssi >= -55 then return 3 end
  if rssi >= -67 then return 2 end
  if rssi >= -78 then return 1 end
  return 0
end

function wifi.strength(rssi) return wifi.STRENGTH[wifi.bars(rssi)] end

-- The band a channel is on: "2.4 GHz" for 1 to 14, "5 GHz" from 32, or nil.
function wifi.band(channel)
  if not channel or channel <= 0 then return nil end
  return channel <= 14 and "2.4 GHz" or "5 GHz"
end

-- A channel with its band, as "channel 6, 2.4 GHz".
function wifi.where(channel, tr)
  local band = wifi.band(channel)

  if band and tr then return tr("channel {n}, {band}", { n = channel, band = band }) end
  return band and ("channel %d, %s"):format(channel, band) or "channel ?"
end

-- Whether a network can be joined by this Kosmos, and why not in words.
function wifi.joinable(n)
  if n.security == "WPA3" then return false, "WPA3 only: not yet in Kosmos" end
  if n.security == "other" then
    return false, "Older or company security Kosmos doesn't support"
  end

  return true
end

--
-- The line under a network's name, as the mockup writes it: "WPA2",
-- "WPA2/WPA3, uses WPA2", "Open: what you send can be read by others
-- nearby", or why it cannot be joined; and ", remembered" when the keyring
-- has it.
--
function wifi.describe(n, known, tr)
  tr = tr or function(text) return text end

  local ok, why = wifi.joinable(n)

  if not ok then return tr(why) end

  local words

  if n.security == "open" then
    words = tr("Open: others nearby can read what you send")
  elseif n.mixed then
    words = tr("WPA2/WPA3, uses WPA2")
  else
    words = n.security
  end

  if known then words = words .. ", " .. tr("remembered") end
  return words
end

--
-- **One row a name**: a router heard on two channels - wifisim's `Kosmos
-- WPA2` on 6 and on 36 - is one network with two access points, and the
-- station joins the stronger itself. So the list keeps the strongest of
-- each name, by signal level and then by name, with the one joined
-- (`joined`, a name) on top; each row says how many it heard (`aps`). A hidden network, whose
-- name is empty, is left out: it is joined by typing its name.
--
function wifi.sorted(list, joined)
  local best, order = {}, {}

  for _, n in ipairs(list or {}) do
    if n.ssid ~= "" then
      local b = best[n.ssid]

      if not b then
        b = { aps = 0 }
        best[n.ssid] = b
        order[#order + 1] = n.ssid
      end

      b.aps = b.aps + 1
      if not b.n or n.rssi > b.n.rssi then b.n = n end
    end
  end

  local out = {}

  for _, name in ipairs(order) do
    local n = {}

    for k, v in pairs(best[name].n) do n[k] = v end
    n.aps = best[name].aps
    out[#out + 1] = n
  end

  table.sort(out, function(a, b)
    if (a.ssid == joined) ~= (b.ssid == joined) then return a.ssid == joined end
    -- By signal level, not the exact reading, so rows stay put between scans.
    local ba, bb = wifi.bars(a.rssi), wifi.bars(b.rssi)

    if ba ~= bb then return ba > bb end
    return a.ssid < b.ssid
  end)

  return out
end

--
-- **Why a join failed, in plain words** (`docs/wifi.md` feature 3), by
-- `station.h`'s reason. The router never says "wrong password": it stops
-- after the second handshake message and sends the machine away, and the
-- station calls that what it is.
--
wifi.FAILURES = {
  [2] = "No network with that name answered. It may be out of range.",
  [3] = "This network needs its password.",
  [4] = "This network is open: it needs no password.",
  [5] = "This network uses security Kosmos doesn't support yet.",
  [6] = "The router refused to let this computer in.",
  [7] = "The router did not answer. It may be out of range.",
  [8] = "The router refused to let this computer in.",
  [9] = "The router did not answer. It may be out of range.",
  [10] = "The router never started checking the password. Try again.",
  [11] = "Wrong password. Check it and try again.",
  [12] = "The router and this computer could not agree on the keys. Try again.",
  [13] = "The router sent this computer away.",
  [14] = "The router sent this computer away.",
}

local JOINING = { scanning = true, authenticating = true, associating = true,
                  handshake = true }

wifi.JOINING = JOINING

--
-- **How a join that was asked for is going**, from a state read after it:
-- "joining" while the station is on its way, "joined" once it is connected
-- to `asked`, and "failed" with the sentence when it stopped - or "joining"
-- still when it is idle with no reason yet, the moment between the ask
-- and the station's first step.
--
function wifi.outcome(s, asked)
  if not s then return "failed", "The Wi-Fi station did not answer." end
  if s.state == "off" then return "failed", "Wi-Fi is off." end

  if s.state == "connected" then
    if not asked or (s.joined and s.joined.ssid == asked) then return "joined" end
    return "failed", "It joined another network."
  end

  if JOINING[s.state] then return "joining" end

  if s.reason ~= 0 and s.reason ~= 1 then
    return "failed", wifi.FAILURES[s.reason] or ("It did not join: " .. tostring(s.why))
  end

  return "joining"
end

--------------------------------------------------------------------------
-- The networks remembered, in the keyring through its `wifi` door.
--
-- `fs.wifi_password`, `fs.wifi_password_keep`, `fs.wifi_passwords` and
-- `fs.wifi_password_forget` exist only in a process init handed the door
-- (`kosmos: needs keyring-wifi`, the Network window and the Deskbar); every
-- function here says so in words where they do not, and joining goes on
-- without remembering.
--------------------------------------------------------------------------

local NO_DOOR = "this program has no access to saved Wi-Fi passwords"

local function account_of(security)
  return security == "open" and "open" or tostring(security or "WPA2")
end

function wifi.can_remember() return type(fs.wifi_password_keep) == "function" end

function wifi.known()
  if type(fs.wifi_passwords) ~= "function" then return {}, NO_DOOR end

  local list, why = fs.wifi_passwords()

  if not list then return {}, why end

  local out = {}

  for _, e in ipairs(list) do
    out[#out + 1] = { ssid = e.service, security = e.account, at_start = e.at_start,
                      id = e.id, used = e.used }
  end

  return out
end

-- The one remembered by that name, from a `known()` list.
function wifi.find(known, ssid)
  for _, k in ipairs(known or {}) do
    if k.ssid == ssid then return k end
  end
end

function wifi.password(ssid, security)
  if type(fs.wifi_password) ~= "function" then return nil, NO_DOOR end

  return fs.wifi_password(ssid, account_of(security))
end

--
-- Kept, or kept again: the password replaced only when it is given, as a
-- join that worked gives it - a refused one never reaches here, so a kept
-- password that stopped working is never lost to a typing mistake.
--
function wifi.remember(ssid, security, password, at_start)
  if not wifi.can_remember() then return nil, NO_DOOR end

  local ok, why = fs.wifi_password_keep(ssid, account_of(security), password or "", ssid,
                                        at_start ~= false)

  if not ok then return nil, why end
  return true
end

-- The switch alone: the entry kept again with no secret, which keeps the
-- one it has (`keyproto.h`, PUT with none).
function wifi.at_start(ssid, security, on)
  if not wifi.can_remember() then return nil, NO_DOOR end

  local ok, why = fs.wifi_password_keep(ssid, account_of(security), "", ssid, on and true)

  if not ok then return nil, why end
  return true
end

-- Every entry of that name, whatever its security.
function wifi.forget(ssid)
  if type(fs.wifi_password_forget) ~= "function" then return nil, NO_DOOR end

  local any = false

  for _, k in ipairs((wifi.known())) do
    if k.ssid == ssid then
      local ok, why = fs.wifi_password_forget(k.id)

      if not ok then return nil, why end
      any = true
    end
  end

  if not any then return nil, "Kosmos has nothing saved for " .. tostring(ssid) end
  return true
end

--
-- **What a page shows, in one ask**: the state, the networks heard sorted
-- for a list, and the networks remembered. `scan` looks again first, which
-- the station does only when it is not joined or joining (`station.c`);
-- joined, the last list stands. Asked from a window's worker.
--
-- **While the station is scanning `networks` is nil**, meaning keep the
-- list shown: a scan begins by clearing its results, and a list read then
-- would empty the window for the second it takes. And a window watching a
-- join it asked for asks `wifi.state()` alone, never `look(true)`: a scan
-- also clears the reason a join failed for, before the window has read it.
--
function wifi.look(scan)
  local s, why = wifi.state()

  if not s then return nil, why end

  local out = { state = s, networks = {}, known = {}, heard = 0,
                remembers = wifi.can_remember() }

  if s.radio == "none" or s.state == "off" then return out end

  if scan and s.state == "idle" then
    local again = wifi.scan()

    if again then s = again; out.state = s end
  end

  out.known = wifi.known()

  -- While a scan runs, the station still answers with the last whole one
  -- (`wifid.c`, *What the last full scan heard*); only before any scan has
  -- finished is there nothing to show. A window that waited for a moment
  -- with no scan running waited for ever on a machine whose other windows
  -- kept the radio scanning (`testing.md` 18.1190).
  if s.state == "scanning" and (s.count or 0) == 0 then
    out.networks = nil
    return out
  end

  local list = wifi.networks() or {}

  out.heard = #list
  out.networks = wifi.sorted(list, s.state == "connected" and s.joined and s.joined.ssid or nil)
  return out
end

--
-- **A join, the password found when it is not given**: the one kept for
-- the network, if any. What a window asks its worker to do for Join and
-- for a network chosen from quick settings' list. Answers the state, and
-- the password used - so the caller keeps it once the join works - or nil
-- and why.
--
function wifi.connect(ssid, security, password)
  if (password == nil or password == "") and security ~= "open" then
    password = wifi.password(ssid, security)
  end

  if security ~= "open" and (password == nil or password == "") then
    return nil, "needs a password"
  end

  local s, why = wifi.join(ssid, security ~= "open" and password or nil)

  if not s then return nil, why end
  return { state = s, password = password }
end

return wifi

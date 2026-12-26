-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Bluetooth, as a program sees it (`bluetooth.md` B4).
--
--   local bt = use("/Kosmos/Libraries/bluetooth.lua")
--   local s = bt.state()          -- the adapter: present, maker, version,
--                                 -- address, what it can do, scanning
--   bt.scan(10000)                -- look for ten seconds more: a lease,
--                                 -- renewed while results are wanted
--   for _, d in ipairs(bt.devices()) do ... end   -- nearest first
--   bt.stop()
--   bt.pair("02:4B:53:00:03:80")   -- a Classic keyboard or mouse (B5)
--   bt.forget("02:4B:53:00:03:80") -- and let go of it (B7)
--   bt.disconnect("02:4B:53:00:03:80") -- until it calls again (B7)
--   bt.power(false)                -- Bluetooth off, and on again (B7)
--
-- `/Devices/bluetooth` speaks a declared struct (`btproto.h`), and this is
-- the one place in Lua that knows its shape - the Bluetooth app, `bt`,
-- This Machine and the devices indicator all go through it. Only a program
-- that declares `kosmos: needs bluetooth` has `/Devices/bluetooth` at all;
-- for any other, `bt.state()` is nil and says why.
--
-- **Asked, never waited on.** The host stack answers from what it has
-- heard; a scan's results arrive as the radio hears them, so a program
-- asks again on its own clock rather than waiting for one.
--
-- A device is a table:
--
--   address    "02:4B:53:00:03:80", as a person reads it
--   name       what it calls itself, or "" until it has said
--   kind       "keyboard", "mouse", "keyboard and mouse", "headphones",
--              "game controller", "phone", "computer", "input device",
--              "other"
--   transport  "classic" or "le"
--   rssi       dBm, -40 near and -90 far, or nil when it did not say
--   heard_ms   how long ago it was last heard; nil for a paired device
--              not heard since Kosmos started
--   paired, connected, typing   true or false
--
-- `bt.devices()` gives the devices heard, nearest first, and then every
-- paired one not heard: the Bluetooth app's My devices and Nearby are two
-- views of one list.

local bluetooth = {}

-- struct bt_request: op, arg, address (PAIR, least significant byte
-- first), reserved
local REQUEST = "<I4I4c6c2"

-- struct bt_reply's header: error, present, bus, scanning, flags, port,
-- version, reserved, manufacturer, acl_length, acl_packets, reserved,
-- address, reserved, devices, first, count, maker, and the pairing (B5):
-- pair_address, pairing, pair_why, passkey, pair_status, typed, and B7's
-- off and paired
local HEADER = "<I4BBBBI2BBI2I2I2I2c6c2I4I4I4c24c6BBI4BBBB"
local HEADER_SIZE = 80

assert(#string.pack(HEADER, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, "", "", 0, 0, 0, "",
                    "", 0, 0, 0, 0, 0, 0, 0) == HEADER_SIZE,
       "bluetooth: the reply's header does not match btproto.h")

-- struct bt_device: address, transport, kind, rssi, flags, appearance, cod,
-- heard_ms, name
local DEVICE = "<c6BBbBI2I4I4c52"
local DEVICE_SIZE = 72
local REPLY_SIZE = HEADER_SIZE + 24 * DEVICE_SIZE

local OP = { state = 1, scan = 2, stop = 3, list = 4, pair = 5, forget = 6,
             power = 7, disconnect = 8 }

local ERRORS = {
  [1] = "the Bluetooth stack did not understand that",
  [2] = "there is no Bluetooth adapter",
  [3] = "the Bluetooth adapter is not ready",
  [4] = "another pairing is under way",
  [5] = "that device is not paired",
  [6] = "Bluetooth is off",
}

-- `btproto.h`'s BT_PAIR_* and BT_WHY_*, in their order.
local PAIRING = { [0] = "none", "connecting", "authenticating", "passkey",
                  "encrypting", "channels", "done", "failed" }

local WHY = {
  [0] = "",
  "the device did not answer",
  "the device refused",
  "the passkey was not typed in time",
  "the device could not be authenticated",
  "the device asks for an old PIN, which Kosmos does not take",
  "the link could not be encrypted",
  "the device's channels did not open",
  "the device is not one Kosmos can read",
  "the device went away",
  "no room for another device",
}

-- `gap_decode.h`'s GAP_KIND_*: the words are the reader's to choose, as
-- every protocol here has it.
local KINDS = {
  [0] = "other", "keyboard", "mouse", "keyboard and mouse", "headphones",
  "game controller", "phone", "computer", "input device",
}

-- Assigned Numbers' HCI versions, by number.
local VERSIONS = {
  [0] = "1.0b", "1.1", "1.2", "2.0", "2.1", "3.0", "4.0", "4.1", "4.2",
  "5.0", "5.1", "5.2", "5.3", "5.4", "6.0",
}

local BUSES = { [1] = "usb", [2] = "simulated" }

local function cstring(s)
  return (s:match("^[^%z]*"))
end

-- An address as a person reads it: most significant byte first.
local function address(raw)
  local out = {}

  for i = 6, 1, -1 do out[#out + 1] = ("%02X"):format(raw:byte(i)) end

  return table.concat(out, ":")
end

local function ask(op, arg, raw_address)
  local ok, reply, why = pcall(fs.raw, "/Devices/bluetooth",
                               string.pack(REQUEST, op, arg or 0,
                                           raw_address or "", ""),
                               nil, "bluetooth")

  if not ok or not reply then
    return nil, tostring(ok and why or reply)
  end

  if #reply < REPLY_SIZE then
    return nil, "the Bluetooth stack sent a reply of the wrong size"
  end

  local err = string.unpack("<I4", reply)

  if err ~= 0 then
    return nil, ERRORS[err] or ("Bluetooth error " .. tostring(err))
  end

  return reply
end

local function state_of(reply)
  local _, present, bus, scanning, flags, port, version, _, manufacturer,
        acl_length, acl_packets, _, raw, _, devices, first, count, maker,
        pair_raw, pairing, pair_why, passkey, pair_status, typed, off, paired =
    string.unpack(HEADER, reply)

  return {
    present = present ~= 0,
    bus = BUSES[bus] or "other",
    port = port,
    scanning = scanning ~= 0,
    classic = flags & 1 ~= 0,
    le = flags & 2 ~= 0,
    ssp = flags & 4 ~= 0,
    version = VERSIONS[version] or ("version " .. version),
    manufacturer = manufacturer,
    maker = cstring(maker) ~= "" and cstring(maker)
            or ("company " .. manufacturer),
    acl_length = acl_length,
    acl_packets = acl_packets,
    address = address(raw),
    devices = devices,
    first = first,
    count = count,
    pairing = PAIRING[pairing] or "failed",
    pair_address = address(pair_raw),
    pair_why = WHY[pair_why] or ("reason " .. pair_why),
    pair_status = pair_status,
    passkey = passkey,
    typed = typed,
    on = off == 0,
    paired = paired,
  }
end

-- The adapter, and how many devices it has heard.
function bluetooth.state()
  local reply, why = ask(OP.state)

  if not reply then return nil, why end

  return state_of(reply)
end

-- What an indicator says of the adapter: `bluetooth.state()` with `names`,
-- the connected devices' names, added. nil where there is no adapter.
function bluetooth.now()
  local s = bluetooth.state()

  if not s or not s.present then return nil end

  s.names = {}

  for _, d in ipairs(s.on and bluetooth.devices() or {}) do
    if d.connected then s.names[#s.names + 1] = d.name ~= "" and d.name or d.address end
  end

  return s
end

-- Look for `ms` more milliseconds: 10 seconds unless said, 30 at most.
function bluetooth.scan(ms)
  local reply, why = ask(OP.scan, ms or 10000)

  if not reply then return nil, why end

  return state_of(reply)
end

function bluetooth.stop()
  local reply, why = ask(OP.stop)

  if not reply then return nil, why end

  return state_of(reply)
end

-- Every device heard, nearest first.
function bluetooth.devices()
  local out, first = {}, 0

  repeat
    local reply, why = ask(OP.list, first)

    if not reply then return out, why end

    local s = state_of(reply)

    for i = 0, s.count - 1 do
      local raw, transport, kind, rssi, flags, appearance, cod, heard_ms, name =
        string.unpack(DEVICE, reply, HEADER_SIZE + i * DEVICE_SIZE + 1)

      out[#out + 1] = {
        address = address(raw),
        name = cstring(name),
        kind = KINDS[kind] or "other",
        transport = transport == 1 and "classic" or "le",
        rssi = rssi ~= 127 and rssi or nil,
        appearance = appearance,
        cod = cod,
        heard_ms = heard_ms ~= 0xFFFFFFFF and heard_ms or nil,
        paired = flags & 1 ~= 0,
        connected = flags & 2 ~= 0,
        typing = flags & 4 ~= 0,
      }
    end

    first = first + s.count
  until s.count == 0 or first >= s.devices

  return out
end

-- Pair with the Classic device at `addr` ("02:4B:53:00:03:80"): begun and
-- answered at once. Where it has got to - the passkey to type on it, the
-- digits typed, done, or why not - is in `bluetooth.state()` after.
-- "02:4B:53:00:03:80" as the six bytes the stack takes, least significant
-- first; nil and why for anything else.
local function address_bytes(addr)
  local bytes = {}

  for h in tostring(addr):gmatch("%x%x") do bytes[#bytes + 1] = tonumber(h, 16) end
  if #bytes ~= 6 then return nil, "an address is six pairs of hex digits" end

  return string.char(bytes[6], bytes[5], bytes[4], bytes[3], bytes[2], bytes[1])
end

function bluetooth.pair(addr)
  local raw, bad = address_bytes(addr)

  if not raw then return nil, bad end

  local reply, why = ask(OP.pair, 0, raw)

  if not reply then return nil, why end

  return state_of(reply)
end

-- Forget the device at `addr` (B7): its key gone, here and from the
-- keyring, and its link ended. It must pair again to be let back in.
function bluetooth.forget(addr)
  local raw, bad = address_bytes(addr)

  if not raw then return nil, bad end

  local reply, why = ask(OP.forget, 0, raw)

  if not reply then return nil, why end

  return state_of(reply)
end

-- Let the device at `addr` go until it calls again; its key is kept.
function bluetooth.disconnect(addr)
  local raw, bad = address_bytes(addr)

  if not raw then return nil, bad end

  local reply, why = ask(OP.disconnect, 0, raw)

  if not reply then return nil, why end

  return state_of(reply)
end

-- Bluetooth on (true) or off (false). Off ends every link and stops
-- listening; scanning and pairing are refused until it is on.
function bluetooth.power(on)
  local reply, why = ask(OP.power, on and 1 or 0)

  if not reply then return nil, why end

  return state_of(reply)
end

return bluetooth

-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- `user/lib/connections.lua`'s words, for what the network stack may say.

use = function(path)
  if path == "/Kosmos/Libraries/words.lua" then return dofile("user/lib/words.lua") end
  if path == "/Kosmos/Libraries/prefs.lua" then return { read = function() return {} end } end
  local name = path:match("([^/]+)$")

  if name == "wifi.lua" then
    return { strength = function(r) return r > -60 and "strong" or "weak" end }
  end

  if name == "clock.lua" then
    return { at = function(e) return e end,
             time_string = function(e) return ("%02d:%02d"):format(e // 3600 % 24, e // 60 % 60) end }
  end

  error("no " .. path)
end

local C = dofile("user/lib/connections.lua")
local failed, checks = 0, 0

local function eq(got, want, what)
  checks = checks + 1
  if got ~= want then
    failed = failed + 1
    print(("FAIL: %s: got %q, wanted %q"):format(what, tostring(got), tostring(want)))
  end
end

local ORDER = { "ethernet", "usb", "wifi" }
local AT = string.char(192, 168, 1, 20)
local JOINED = { radio = "radio", state = "connected", mbps = 86, joined = { ssid = "Maple", rssi = -50 } }

local function page(adapters, wifi, info, more)
  local l = { adapters = adapters, order = ORDER, info = info or { address = AT }, wifi = wifi }

  for k, v in pairs(more or {}) do l[k] = v end
  return C.page(l)
end

local function usb(t) t.kind = "usb"; return t end

-- Both on.
local p = page({ usb{ link = "up", mbps = 1000, in_use = true }, { kind = "wifi", link = "up" } }, JOINED)

eq(p.say, "You are online through the cable.", "both: the sentence")
eq(p.more, "Wi-Fi is connected and takes over if you unplug the cable.", "both: the line")
eq(p.rows[1].line, "192.168.1.20 · 1000 Mbps", "both: the cable")
eq(p.rows[1].word, "In use", "both: the cable's word")
eq(p.rows[2].line, "Joined to Maple · strong signal", "both: Wi-Fi")
eq(p.rows[2].word, "Ready", "both: Wi-Fi's word")
eq(p.notes.ethernet .. "/" .. p.notes.wifi, "In use/Ready", "both: the sidebar")

-- The cable out.
p = page({ usb{ link = "down", changed = 60 }, { kind = "wifi", link = "up", in_use = true } }, JOINED, nil,
         { now = 14 * 3600 + 33 * 60 })
eq(p.say, "You are online through Wi-Fi.", "out: the sentence")
eq(p.more, "The cable disconnected at 14:32.", "out: the line")
eq(p.rows[1].word .. "/" .. p.rows[1].line, "Not connected/No cable", "out: the cable")
eq(p.rows[2].line, "192.168.1.20 · Maple · 86 Mbps", "out: Wi-Fi")
eq(p.notes.ethernet, "No cable", "out: the sidebar")

-- The cable is in and reaches no internet.
do
  local was = { usb{ link = "up", in_use = true }, { kind = "wifi", link = "up" } }
  local now = { usb{ link = "up", silent = true }, { kind = "wifi", link = "up", in_use = true } }

  p = page(now, JOINED)
  eq(p.say, "You are online through Wi-Fi.", "silent: the sentence")
  eq(p.more, "The cable is connected, but nothing on the internet answers through it.", "silent: the line")
  eq(p.rows[1].word .. "/" .. p.rows[1].ink, "No internet/warn", "silent: the cable's word")
  eq(p.notes.ethernet, "No internet", "silent: the sidebar")
  eq(C.moved(was, now), "Using Wi-Fi: the cable reaches no internet", "silent: the message")
  eq(C.moved(now, was), nil, "answering again: no message")

  p = page({ usb{ link = "up", in_use = true, silent = true } })
  eq(p.say .. " " .. p.more, "You are not online. The cable is connected, but nothing on the internet answers through it.",
     "silent alone")
  eq(p.rows[1].word, "No internet", "silent alone: the word")
end

-- Put first again, before the network stack has moved.
p = page({ usb{ link = "up", changed = 60 }, { kind = "wifi", link = "up", in_use = true } }, JOINED, nil, { now = 90 })
eq(p.more, "Moving to the cable.", "back first")

-- The adapter itself out.
p = page({ usb{ link = "down", gone = true, changed = 5 }, { kind = "wifi", link = "up", in_use = true } }, JOINED,
         nil, { now = 60 })
eq(p.more, "The Ethernet adapter disconnected at 00:00.", "gone: the line")
eq(p.rows[1].line, "Not plugged in", "gone: the row")

-- A radio that has joined nothing has a row, in its place in the order.
p = page({ usb{ link = "up", in_use = true } }, { radio = "radio", state = "idle" })
eq(#p.rows .. p.rows[2].name .. p.rows[2].line, "2Wi-FiNot joined to a network", "a radio not joined")
eq(p.more, "Nothing else is connected.", "a radio not joined: the line")
p = C.page{ adapters = { usb{ link = "up", in_use = true } }, order = { "wifi", "ethernet", "usb" },
            info = { address = AT }, wifi = { radio = "radio", state = "idle" } }
eq(p.rows[1].kind, "wifi", "a radio not joined, put first")

-- Turned off, two cables, no address, nothing at all.
p = page({ { kind = "ethernet", link = "up", mbps = 1000, in_use = true }, usb{ link = "up", mbps = 1000 } },
         { radio = "radio", state = "off" })
eq(p.more, "The other cable is connected and takes over if you unplug this one.", "two cables")
eq(p.rows[2].line .. p.rows[2].word, "1000 MbpsReady", "two cables: the second")
eq(p.rows[3].word .. p.notes.wifi, "OffOff", "two cables: Wi-Fi off")
p = page({ usb{ link = "up", in_use = true } }, nil, {})
eq(p.say .. " " .. p.more, "You are not online yet. Asking for an address through the cable.", "no address")
p = page({}, nil, {})
eq(p.more, "This computer has no network adapter that Kosmos can use.", "none")

-- The other two rows.
p = page({}, nil, {}, { vpn = { state = "up", name = "Home" }, firewall = { on = true, home = false } })
eq(p.vpn .. "/" .. p.firewall, "On, through Home/On, Public network: only answers come in", "on top")

-- What a person is told of a move.
local cable, radio = usb{ link = "up", in_use = true }, { kind = "wifi", link = "up", in_use = true }

eq(C.moved({ cable }, { usb{ link = "down" }, radio }), "Using Wi-Fi: the cable disconnected", "moved down")
eq(C.moved({ cable }, { usb{ link = "down", gone = true }, radio }),
   "Using Wi-Fi: the Ethernet adapter disconnected", "moved, the adapter out")
eq(C.moved({ usb{ link = "down" }, radio }, { cable, { kind = "wifi", link = "up" } }), nil, "moved back up")
eq(C.moved({ cable }, { usb{ link = "up", off = true }, radio }), nil, "turned off by a person")
eq(C.moved(nil, { cable }), nil, "the first time")

eq(table.concat(C.first(ORDER, "wifi"), " "), "wifi ethernet usb", "used first")

print(("%s: %d checks on the Connections page's words"):format(failed == 0 and "PASS" or "FAIL", checks))
os.exit(failed == 0 and 0 or 1)

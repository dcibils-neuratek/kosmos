-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Every way this computer is connected, in a person's words: what Network's
-- Connections page shows, and what the bar says when the one in use changes
-- (`docs/netadapters.html`).
--
--   connections.look()           -> { adapters, order, info, wifi, vpn, firewall },
--                                   from every server that knows a part
--   connections.page(l)          -> { say, more, rows, vpn, firewall, notes }
--   connections.moved(was, now)  -> what to tell a person, or nil
--   connections.first(order, k)  -> the order with kind `k` first
--
-- `look` asks servers, so a window calls it from its worker (`win:ask`). The
-- rest only works on what `look` returned, and is tested on its own.
-- kosmos: words network

local M = {}
local tr = use("/Kosmos/Libraries/words.lua").of("network")

M.NAMES = { ethernet = "Built-in Ethernet", usb = "USB Ethernet adapter", wifi = "Wi-Fi" }
M.ICONS = { ethernet = "wired", usb = "wired", wifi = "wifi" }
M.PAGES = { ethernet = "ethernet", usb = "ethernet", wifi = "wifi" }

local function ask(library, how)
  local ok, lib = pcall(use, "/Kosmos/Libraries/" .. library .. ".lua")
  local got, answer = pcall(function() return ok and how(lib) or nil end)

  return got and answer or nil
end

function M.look()
  local adapters, order = fs.net_adapters("/Network")

  if not adapters then return nil, order end

  return {
    adapters = adapters, order = order,
    info = fs.net_info("/Network"),
    wifi = ask("wifi", function(l) return l.state() end),
    vpn = ask("vpn", function(l) return l.status() end),
    firewall = ask("firewall", function(l) return l.status() end),
    now = (fs.read("/Devices/clock") or {}).epoch,
    usb_name = ask("usb", function(l)
      for _, d in ipairs(l.devices() or {}) do
        if d.kind == "network" and d.name ~= "" then return d.name end
      end
    end),
  }
end

local function cable(kind) return kind ~= "wifi" end

local function dotted(bytes)
  if type(bytes) ~= "string" or #bytes ~= 4 or bytes == "\0\0\0\0" then return nil end

  return ("%d.%d.%d.%d"):format(bytes:byte(1, 4))
end

local function joined(words)
  local out = {}

  for i = 1, words.n do
    if words[i] then out[#out + 1] = words[i] end
  end

  return table.concat(out, " · ")
end

local function speed(mbps)
  mbps = math.tointeger(mbps) or 0
  return mbps > 0 and mbps .. " Mbps" or nil
end

-- Every adapter, Wi-Fi among them before it has joined anything: the network
-- stack meets the radio only when it first joins.
local function adapters_of(l)
  local list = {}
  local radio = l.wifi and l.wifi.radio ~= "none"
  local met = false

  for _, a in ipairs(l.adapters) do
    met = met or a.kind == "wifi"
    if a.kind ~= "wifi" or radio or a.in_use then list[#list + 1] = a end
  end

  if radio and not met then
    local at = #list + 1
    local rank = {}

    for i, kind in ipairs(l.order or {}) do rank[kind] = i end

    for i = #list, 1, -1 do
      if (rank[list[i].kind] or 0) > (rank.wifi or 9) then at = i end
    end

    table.insert(list, at, { kind = "wifi", link = "down" })
  end

  return list
end

-- One adapter's row: its line, its state in a word and that word's color.
local function row_of(l, a)
  local r = { kind = a.kind, name = M.NAMES[a.kind], icon = M.ICONS[a.kind],
              page = M.PAGES[a.kind], ink = "text_dim" }
  local info, wifi = l.info or {}, l.wifi
  local address = a.in_use and (dotted(info.address) or tr("Asking for an address")) or nil

  if cable(a.kind) then
    if a.off then r.line, r.word = "Turned off", "Off"
    elseif a.gone then
      r.line = a.kind == "usb" and "Not plugged in" or "Its driver is not answering"
      r.word = "Not connected"
    elseif a.link == "down" then r.line, r.word = "No cable", "Not connected"
    else
      r.line = joined{ n = 2, address, speed(a.mbps) }
      if r.line == "" then r.line = "Connected" end
      r.word = a.in_use and "In use" or "Ready"
    end
  else
    local on = wifi and wifi.state == "connected" and wifi.joined

    if wifi and wifi.state == "off" then r.line, r.word = "Turned off", "Off"
    elseif not on then
      r.line, r.word = wifi and wifi.joined and tr("Joining {name}", { name = wifi.joined.ssid }) or "Not joined to a network",
                       "Not connected"
    elseif a.in_use then
      r.line, r.word = joined{ n = 3, address, on.ssid, speed(wifi.mbps) }, "In use"
    else
      local arcs = use("/Kosmos/Libraries/wifi.lua")

      r.line, r.word = joined{ n = 2, tr("Joined to {name}", { name = on.ssid }),
                                tr("{strength} signal", { strength = tr(arcs.strength(on.rssi)) }) }, "Ready"
    end
  end

  r.dim = r.word == "Off" or r.word == "Not connected"
  if a.silent and (r.word == "In use" or r.word == "Ready") then r.word = "No internet" end
  if r.word == "In use" then r.ink = "good" elseif r.word == "No internet" then r.ink = "warn" end
  return r
end

local function clock_words(epoch, back)
  local ok, clock = pcall(use, "/Kosmos/Libraries/clock.lua")

  if not ok or not epoch then return nil end

  local got, words = pcall(function() return clock.time_string(clock.at(epoch - back)) end)

  return got and words or nil
end

-- The sentence and the line under it.
local function said(l, list, rows)
  local at

  for i, r in ipairs(rows) do
    if list[i].in_use and not r.dim then at = i end
  end

  if not at then
    for i, r in ipairs(rows) do
      if r.word == "Ready" then return "You are not online yet.", "Asking for an address." end
      if list[i].kind == "wifi" and r.word == "Not connected" then
        return "You are not online.", "Plug in a cable or join a Wi-Fi network."
      end
    end

    return "You are not online.",
           #rows == 0 and "This computer has no network adapter that Kosmos can use." or "Plug in a cable."
  end

  local used = list[at]

  if not dotted((l.info or {}).address) then
    return "You are not online yet.",
           cable(used.kind) and "Asking for an address through the cable."
                                or "Asking for an address through Wi-Fi."
  end

  local say = cable(used.kind) and "You are online through the cable." or "You are online through Wi-Fi."

  local function silent(a)
    return cable(a.kind) and "The cable is connected, but nothing on the internet answers through it."
           or "Wi-Fi is connected, but nothing on the internet answers through it."
  end

  if used.silent then return "You are not online.", silent(used) end

  -- The one that should be used and is not, then the one that waits.
  for i = 1, at - 1 do
    if rows[i].word == "No internet" then return say, silent(list[i]) end

    if rows[i].word == "Ready" then
      return say, cable(list[i].kind) and "Moving to the cable." or "Moving to Wi-Fi."
    end

    if cable(list[i].kind) and list[i].link == "down" and list[i].changed and not list[i].off then
      local when = clock_words(l.now, list[i].changed)
      local what = list[i].kind == "usb" and list[i].gone and "The Ethernet adapter disconnected"
                   or list[i].gone and "The Ethernet driver stopped answering"
                   or "The cable disconnected"

      return say, when and tr("{what} at {time}.", { what = tr(what), time = when }) or tr(what) .. "."
    end
  end

  for i = at + 1, #rows do
    if rows[i].word == "Ready" then
      if not cable(list[i].kind) then
        return say, "Wi-Fi is connected and takes over if you unplug the cable."
      end

      return say, cable(used.kind) and "The other cable is connected and takes over if you unplug this one."
                  or "The cable is connected and takes over if Wi-Fi loses its network."
    end
  end

  return say, "Nothing else is connected."
end

local function vpn_line(v)
  if not v or v.state == "off" then return "Off" end
  if v.state == "up" then return tr("On, through {name}", { name = v.name or "?" }) end
  return tr("Connecting to {name}", { name = v.name or "?" })
end

local function firewall_line(f)
  if not f then return "Not running" end
  if not f.on then return "Off" end
  return f.home and "On, Home network" or "On, Public network: only answers come in"
end

function M.page(l)
  local list = adapters_of(l)
  local rows, notes = {}, {}

  for i, a in ipairs(list) do rows[i] = row_of(l, a) end

  -- The sidebar's word for each page: the best of its adapters'.
  local worth = { ["In use"] = 4, ["No internet"] = 3, Ready = 2 }

  for i, r in ipairs(rows) do
    local had = notes[r.page]
    local word = r.word

    if word == "Not connected" then
      word = r.page == "ethernet" and not list[i].gone and "No cable" or ""
    end

    if not had or (worth[word] or 0) > (worth[had] or 0) then notes[r.page] = word end
  end

  local say, more = said(l, list, rows)

  return { say = say, more = more, rows = rows, notes = notes, online = notes.ethernet == "In use"
                                                                  or notes.wifi == "In use",
           vpn = vpn_line(l.vpn), firewall = firewall_line(l.firewall) }
end

-- The adapter frames go through, or nil.
function M.used(adapters)
  for _, a in ipairs(adapters or {}) do
    if a.in_use then return a end
  end
end

--
-- `was` and `now` are two lists from the network stack. A move down the order
-- is told, since a person did not ask for it. A move back up is not.
--
function M.moved(was, now)
  local before, after = M.used(was), M.used(now)

  if not before or not after or before.kind == after.kind then return nil end

  for _, a in ipairs(now) do
    if a.kind == after.kind then return nil end

    if a.kind == before.kind then
      if a.off or a.link ~= "down" and not a.silent then return nil end

      local why = a.link ~= "down" and (a.kind == "wifi" and "Wi-Fi" or "the cable") .. " reaches no internet"
                  or a.kind == "wifi" and "Wi-Fi lost its network"
                  or a.gone and (a.kind == "usb" and "the Ethernet adapter disconnected"
                                 or "the Ethernet driver stopped answering")
                  or "the cable disconnected"

      return ("Using %s: %s"):format(after.kind == "wifi" and "Wi-Fi" or "the cable", why)
    end
  end
end

function M.first(order, kind)
  local out = { kind }

  for _, k in ipairs(order) do
    if k ~= kind then out[#out + 1] = k end
  end

  return out
end

return M

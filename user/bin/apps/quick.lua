-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon preferences
-- kosmos: name Quick Settings
-- kosmos: section none
-- kosmos: about The sound, the brightness and a few switches, under the strip
-- kosmos: needs screen bluetooth vpn
--
-- quick: quick settings, a panel under the strip's indicators
-- (`docs/quicksettings.md`, drawn in `docs/quicksettings.html`; `astra.md`
-- A6). A press on the indicators or Super A opens it; a second press,
-- Escape, or a press anywhere else closes it.
--
--   quick          the panel
--
-- **A program of its own, a popup under the strip**, the notification
-- history's shape exactly: every tile is a call to a server - the audio
-- server, the backlight, the preferences, later `wifid` and the Bluetooth
-- host - and a Deskbar that asked one inside a press would stop drawing
-- while that server was slow (`CLAUDE.md`, *Nothing waits on hardware*).
-- Here a slow server holds the panel and nothing else.
--
-- **Every tile paints its new state at the press**, from what it already
-- knows, and the call goes after (`instant-feedback`). A slider moves under
-- the pointer and sends at most one `set` a pass; what the servers say is
-- read again once a second while the panel is open, so a change made
-- elsewhere - Mixer, a volume key - shows here too.
--
-- Q1 of the steps: the top row, the volume, the brightness, Do Not Disturb
-- and Screenshot; Q2 Wi-Fi and Bluetooth; Q3 the VPN and Servers.

local ui         = use("/Kosmos/Libraries/ui.lua")
local prefs      = use("/Kosmos/Libraries/prefs.lua")
local kosmosmenu = use("/Kosmos/Libraries/kosmosmenu.lua")
local indicators = use("/Kosmos/Libraries/indicators.lua")
local theme      = ui.theme

local have_audio, audio = pcall(use, "/Kosmos/Libraries/audio.lua")
local have_light, backlight = pcall(use, "/Kosmos/Libraries/backlight.lua")
local have_wifi, wifi = pcall(use, "/Kosmos/Libraries/wifi.lua")
local have_bt, bt = pcall(use, "/Kosmos/Libraries/bluetooth.lua")
local ipv4 = use("/Kosmos/Libraries/ipv4.lua")
local netprogram = use("/Kosmos/Libraries/netprogram.lua")
local have_vpn, vpn = pcall(use, "/Kosmos/Libraries/vpn.lua")

local TITLE = "Quick Settings"

local function say(text) print("quick: " .. text) end

--------------------------------------------------------------------------
-- What the servers say, each nil when it does not answer.
--------------------------------------------------------------------------

-- The master gain 0 to 256 and whether it is muted, as the strip's speaker
-- reads them (`indicators.lua`).
local function volume_now()
  if not have_audio then return nil end

  local ok, stats = pcall(audio.stats)

  if not ok or not stats or not stats.master then return nil end

  return stats.master, stats.master_muted and true or false
end

-- The backlight's level 0 to 256, or nil on a machine without one the
-- driver knows - then the row is not there.
local function light_now()
  if not have_light then return nil end

  local ok, level = pcall(backlight.get)

  return ok and level or nil
end

local function battery_now()
  local ok, b = pcall(fs.read, "/Devices/battery")

  if not ok or type(b) ~= "table" or b.present ~= 1 or not b.percent then return nil end

  return b
end

-- Do Not Disturb: one preference, which the notification history's switch
-- and this tile both write, and the banners read when something arrives.
local function dnd_now()
  return prefs.read("notifications").dnd == true
end

--
-- **The network's tile** (decision 3): Wi-Fi where `wifid` has a radio;
-- where it has none and a cable is in, the tile is the network - "Wired"
-- and the address - and a press does nothing but its › opens Network; with
-- neither there is no tile. `{ kind = "wifi", s = the station's state }`,
-- `{ kind = "wired", address = "10.0.2.15" }`, or nil.
--
local function network_now()
  if have_wifi then
    local ok, s = pcall(wifi.state)

    if ok and s and s.radio ~= "none" then return { kind = "wifi", s = s } end
  end

  local ok, info = pcall(fs.net_info, "/Network")

  if ok and type(info) == "table" and info.card then
    return { kind = "wired", address = ipv4.text(info.address, "") }
  end

  return nil
end

-- Bluetooth: whether it is on, and the names of what is connected; nil
-- where there is no adapter (then no tile).
local function bluetooth_now()
  if not have_bt then return nil end

  local ok, s = pcall(bt.state)

  if not ok or not s or not s.present then return nil end

  local names = {}

  if s.on then
    local got, list = pcall(bt.devices)

    for _, d in ipairs(got and list or {}) do
      if d.connected then names[#names + 1] = (d.name ~= "" and d.name or d.address) end
    end
  end

  return { on = s.on, names = names }
end

--
-- **The VPN** (decision 2: only on a machine with one kept): the one on,
-- or else the first kept; whether it is up or on its way.
-- `{ name = "Office", state = "up" | "connecting" | "off" }`, or nil.
--
local function vpn_now()
  if not have_vpn then return nil end

  local ok, list = pcall(vpn.list)

  if not ok or type(list) ~= "table" or #list == 0 then return nil end

  local got, st = pcall(vpn.status)

  if got and type(st) == "table" and st.state and st.state ~= "off" and st.name then
    return { name = st.name, state = (st.state == "up") and "up" or "connecting" }
  end

  return { name = list[1].name, state = "off" }
end

--
-- **The servers**: how many of Web, SSH, Telnet and Screen sharing are
-- running, as the Servers window reads each (`netprogram`).
--
local SERVER_PROGRAMS = { "httpd", "sshd", "telnetd", "vncd" }

local function servers_now()
  local n = 0

  for _, program in ipairs(SERVER_PROGRAMS) do
    if netprogram.running(program) then n = n + 1 end
  end

  return n
end

local function percent(level) return (level * 100 + 128) // 256 end

--------------------------------------------------------------------------
-- The panel.
--------------------------------------------------------------------------

local W, PAD, GAP = 380, 14, 12
local ROW, BUTTON = 40, 34
local TILE_H, TILE_GAP = 64, 8

local level, muted = volume_now()
local light = light_now()
local battery = battery_now()
local dnd = dnd_now()
local net = network_now()
local blue = bluetooth_now()
local tunnel = vpn_now()
local serving = servers_now()

-- The tiles, two to a row, in decision 2's order: Wi-Fi, Bluetooth, Do Not
-- Disturb, then the VPN and Servers (Q3), and Screenshot last. A tile with
-- nothing behind it on this machine is not there.
local tile_specs = {}

if net and net.kind == "wifi" then
  tile_specs[#tile_specs + 1] = { id = "wifi", icon = "wifi", name = "Wi-Fi", more = true }
elseif net then
  tile_specs[#tile_specs + 1] = { id = "wifi", icon = "wired", name = "Network", more = true }
end

if blue then
  tile_specs[#tile_specs + 1] = { id = "bt", icon = "bluetooth", name = "Bluetooth", more = true }
end

tile_specs[#tile_specs + 1] = { id = "dnd", icon = "moon", name = "Do Not Disturb" }

if tunnel then
  tile_specs[#tile_specs + 1] = { id = "vpn", icon = "vpn", name = "VPN", more = true }
end

tile_specs[#tile_specs + 1] = { id = "servers", icon = "server", name = "Servers", more = true }
tile_specs[#tile_specs + 1] = { id = "shot", icon = "camera", name = "Screenshot", once = true }

local rows_h = BUTTON + GAP + ROW + (light and (GAP // 2 + ROW) or 0)
local tile_rows = (#tile_specs + 1) // 2
local H = PAD + rows_h + GAP + tile_rows * TILE_H + (tile_rows - 1) * TILE_GAP + PAD

-- Under the indicators at the right of the strip, in the bar and in the
-- dock alike: its right edge 8 in from the screen's, its top 6 under what
-- windows may not cover.
local wa = fs.send("/Running/wm", { type = "workarea" }) or {}
local screen = gfx.screen()
local sw = screen and (screen:size()) or 1920
local X, Y = sw - 8 - W, (tonumber(wa.y) or 34) + 6

local win = ui.window{ title = TITLE, w = W, h = H, x = X, y = Y, popup = true }

if not win then
  say("no window")
  return
end

say(("open at %d,%d %dx%d, volume %s, brightness %s, Do Not Disturb %s"):format(
    X, Y, W, H, level and tostring(percent(level)) or "none",
    light and tostring(percent(light)) or "none", dnd and "on" or "off"))

local root = ui.view{ x = 0, y = 0, w = W, h = H }

local ver_text = "Kosmos " .. tostring((sys.build() or {}).version or "")

function root:draw(g)
  -- By name, so the kit answers it with the glass where the panel is
  -- glass (`theme.glass_for`, A4b), and with the window's colour where not.
  g:fill(0, 0, self.w, self.h, "window")

  -- The version, and the battery beside it on a machine with one.
  local ty = PAD + (BUTTON - gfx.height(ui.type("small"))) // 2
  local small = ui.type("small")

  g:text(PAD + 2, ty, ver_text, theme.text_dim, nil, small)

  if battery then
    local bx = PAD + 2 + gfx.measure(ver_text, small) + 12
    local glyph = indicators.battery_glyph(battery)

    g:line_icon(bx, PAD + (BUTTON - 15) // 2, glyph, theme.text, 15)
    g:text(bx + 19, ty, ("%d%%"):format(battery.percent), theme.text, nil, small)
  end

  -- The percentages at each slider's end.
  local vy = PAD + BUTTON + GAP

  if level then
    local n = ("%d%%"):format(percent(level))

    g:text(self.w - PAD - gfx.measure(n, small), vy + (ROW - gfx.height(small)) // 2, n,
           theme.text_dim, nil, small)
  end

  if light then
    local n = ("%d%%"):format(percent(light))
    local ly = vy + ROW + GAP // 2

    g:text(self.w - PAD - gfx.measure(n, small), ly + (ROW - gfx.height(small)) // 2, n,
           theme.text_dim, nil, small)
    g:line_icon(PAD + (BUTTON - 19) // 2, ly + (ROW - 19) // 2, "brightness", theme.text, 19)
  end
end

--
-- The top row: Preferences, then Lock Screen, Restart and Shut Down - the
-- Kosmos menu's own three (`kosmosmenu.power_items`), not copies of them.
--
local top = {
  { icon = "settings", name = "Preferences",
    run = function()
      fs.send("/Running/wm", { type = "launch", program = "/Kosmos/Apps/preferences.lua" })
      say("Preferences asked for")
    end },
}

for _, item in ipairs(kosmosmenu.power_items({ say = say })) do
  top[#top + 1] = { icon = item.button_icon, name = item.text, run = item.on_choose }
end

for i, t in ipairs(top) do
  local bx = W - PAD - (#top - i + 1) * BUTTON - (#top - i) * 6

  root:add(ui.iconbutton{
    x = bx, y = PAD, w = BUTTON, h = BUTTON, icon = t.icon, name = t.name,
    glyph = 19, ground = ui.quiet_ground(), ink = theme.text,
    on_click = function()
      win:close()
      t.run()
    end,
  })
end

--
-- The volume: its speaker mutes, its slider sets the master, at most one
-- `set` a pass (`pending`), sent from the window's frame.
--
local vy = PAD + BUTTON + GAP
local pending_volume, pending_light = nil, nil
local moved_at = 0          -- when a slider last moved, so a read does not fight the pointer
local speaker, volume, brightness

if level then
  speaker = root:add(ui.iconbutton{
    x = PAD, y = vy + (ROW - BUTTON) // 2, w = BUTTON, h = BUTTON, name = "Mute",
    icon = muted and "muted" or "sound", glyph = 19,
    ink = muted and theme.text_dim or theme.text,
    on_click = function(self)
      muted = not muted
      self.icon = muted and "muted" or "sound"
      self.ink = muted and theme.text_dim or theme.text
      win.dirty = true

      local ok, why = audio.set{ master_muted = muted }

      say(ok and ("muted " .. (muted and "on" or "off")) or ("mute refused: " .. tostring(why)))
    end,
  })

  volume = root:add(ui.slider{
    x = PAD + BUTTON + 8, y = vy + (ROW - 20) // 2, w = W - 2 * PAD - BUTTON - 8 - 50, h = 20,
    max = 256, value = level, name = "Volume",
    on_change = function(_, value)
      level = value
      pending_volume = value
      moved_at = sys.ticks()
      win.dirty = true
    end,
  })
else
  say("no audio to set")
end

if light then
  brightness = root:add(ui.slider{
    x = PAD + BUTTON + 8, y = vy + ROW + GAP // 2 + (ROW - 20) // 2,
    w = W - 2 * PAD - BUTTON - 8 - 50, h = 20, max = 256, value = light, name = "Brightness",
    on_change = function(_, value)
      light = value
      pending_light = value
      win.dirty = true
    end,
  })
end

--
-- The tiles.
--
local tiles = {}
local ty0 = PAD + rows_h + GAP
local TILE_W = (W - 2 * PAD - TILE_GAP) // 2

-- Each tile's on or off and its line, from what was last heard.
local JOINING = { scanning = true, authenticating = true, associating = true, handshake = true }

local function state_of(id)
  if id == "dnd" then return dnd, dnd and "Banners hidden" or "Banners shown" end
  if id == "shot" then return false, "Whole screen" end

  if id == "wifi" then
    if net.kind == "wired" then
      return true, net.address ~= "" and ("Wired, " .. net.address) or "Wired"
    end

    local st = net.s

    if st.state == "off" then return false, "Off" end
    if st.state == "connected" and st.joined then return true, st.joined.ssid end
    if JOINING[st.state] and st.joined then return true, "Joining " .. st.joined.ssid end

    return true, "Not connected"
  end

  if id == "vpn" then
    if tunnel.state == "up" then return true, tunnel.name .. ", Connected" end
    if tunnel.state == "connecting" then return true, tunnel.name .. ", Connecting" end

    return false, tunnel.name
  end

  if id == "servers" then
    return serving > 0, serving > 0 and ("%d on"):format(serving) or "None on"
  end

  if id == "bt" then
    if not blue.on then return false, "Off" end
    if #blue.names == 1 then return true, blue.names[1] end
    if #blue.names > 1 then return true, ("%d connected"):format(#blue.names) end

    return true, "On"
  end
end

-- When a tile was last pressed: what the server says is not read back for
-- two seconds after, so the state painted at the press is not undone by
-- an answer from before it.
local pressed_at = {}

local function launch(program, args_)
  win:close()
  fs.send("/Running/wm", { type = "launch", program = program, args = args_ })
  say("opened " .. program)
end

local press = {
  -- The radio off and on (`WIFI_OP_RADIO`); a wired network's tile is
  -- only a way into Network, by its ›.
  wifi = function(t)
    if net.kind ~= "wifi" then return end

    local on = not t.on

    t.on, t.state = on, on and "Not connected" or "Off"
    pressed_at.wifi = sys.ticks()
    win.dirty = true

    local st, why = wifi.radio(on)

    if st then net.s = st end
    say(st and ("Wi-Fi " .. (on and "on" or "off")) or ("Wi-Fi not turned: " .. tostring(why)))
  end,

  bt = function(t)
    local on = not t.on

    t.on, t.state = on, on and "On" or "Off"
    pressed_at.bt = sys.ticks()
    win.dirty = true

    local st, why = bt.power(on)

    if st then blue.on = st.on end
    say(st and ("Bluetooth " .. (on and "on" or "off")) or ("Bluetooth not turned: " .. tostring(why)))
  end,

  -- The VPN on or off, through `vpn.lua` as Network's page and the
  -- Deskbar's key do; on, it is "Connecting" until `wgd` says it is up.
  vpn = function(t)
    local on = not t.on

    tunnel.state = on and "connecting" or "off"
    t.on, t.state = state_of("vpn")
    pressed_at.vpn = sys.ticks()
    win.dirty = true

    local st, why

    if on then st, why = vpn.on(tunnel.name) else st, why = vpn.off() end

    say(st and ("VPN " .. tunnel.name .. (on and " asked on" or " off"))
        or ("VPN not turned: " .. tostring(why)))
  end,

  -- Servers opens its window, as its › does: which servers a switch
  -- would start, on which ports, is the Servers window's to know.
  servers = function() launch("/Kosmos/Apps/servers.lua") end,

  dnd = function(t)
    dnd = not dnd
    t.on, t.state = state_of("dnd")
    win.dirty = true

    local ok, why = prefs.open("notifications"):set("dnd", dnd)

    say(ok ~= false and ("Do Not Disturb " .. (dnd and "on" or "off"))
        or ("Do Not Disturb not kept: " .. tostring(why)))
  end,

  -- After the panel has gone, so it is not in the picture: as Print
  -- Screen does, by the program of its own (`screenshot.lua`).
  shot = function()
    win:close()
    fs.send("/Running/wm", { type = "launch", program = "screenshot" })
    say("a screenshot asked for")
  end,
}

-- The ›: the window behind a tile. Network has no Wi-Fi page until W9
-- draws one, so Wi-Fi's › opens Network as it stands.
local more_of = {
  wifi = function() launch("/Kosmos/Apps/network.lua") end,
  bt = function() launch("/Kosmos/Apps/bluetooth.lua") end,
  vpn = function() launch("/Kosmos/Apps/network.lua", "vpn") end,
  servers = function() launch("/Kosmos/Apps/servers.lua") end,
}

for i, spec in ipairs(tile_specs) do
  local col, row = (i - 1) % 2, (i - 1) // 2
  local on, state = state_of(spec.id)

  tiles[spec.id] = root:add(ui.tile{
    x = PAD + col * (TILE_W + TILE_GAP), y = ty0 + row * (TILE_H + TILE_GAP),
    w = TILE_W, h = TILE_H, icon = spec.icon, name = spec.name, once = spec.once,
    on = on, state = state, more = spec.more,
    on_press = press[spec.id],
    on_more = more_of[spec.id],
  })
end

local order = {}

for _, spec in ipairs(tile_specs) do order[#order + 1] = spec.id end

say(("tiles %s; network %s, Bluetooth %s, VPN %s, servers %d"):format(table.concat(order, " "),
    net and ((net.kind == "wired") and ("wired " .. net.address) or ("wifi " .. net.s.state)) or "none",
    blue and (blue.on and "on" or "off") or "none",
    tunnel and (tunnel.name .. " " .. tunnel.state) or "none", serving))

win:add(root)

--
-- The keys: Escape closes it, and the arrows move between the controls on
-- a tile or a button - on a slider they move the slider, which takes them
-- first (`hig.md` 14).
--
local function step_focus(by)
  local list = win.frame:focusables()

  if #list == 0 then return end

  win.focus = ((win.focus or 1) - 1 + by) % #list + 1
  win.keyed = true
  win.dirty = true
end

function win:on_key(c)
  if c == 27 then
    win:close()
    return true
  end

  if c == -2 or c == -3 then step_focus(1) return true end
  if c == -1 or c == -4 then step_focus(-1) return true end

  return false
end

--
-- Every pass: what a slider asked for, sent once; once a second, what the
-- servers say now, so a change made elsewhere shows.
--
local hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local asked = sys.ticks()

win.on_frame = function()
  local changed = false

  if pending_volume then
    local ok, why = audio.set{ master = pending_volume }

    if not ok then say("volume refused: " .. tostring(why)) end
    pending_volume = nil
  end

  if pending_light then
    local now = backlight.set(pending_light)

    if not now then say("brightness refused") end
    pending_light = nil
  end

  if sys.ticks() - asked >= hz then
    asked = sys.ticks()

    local l, m = volume_now()

    if l and volume and asked - moved_at > hz and (l ~= level or m ~= muted) then
      level, muted = l, m
      volume.value = l
      speaker.icon = m and "muted" or "sound"
      speaker.ink = m and theme.text_dim or theme.text
      changed = true
    end

    local d = dnd_now()

    if d ~= dnd then
      dnd = d
      tiles.dnd.on, tiles.dnd.state = state_of("dnd")
      changed = true
    end

    battery = battery_now() or battery

    -- The network and Bluetooth, unless a tile was pressed just now.
    if tiles.wifi and asked - (pressed_at.wifi or 0) > 2 * hz then
      net = network_now() or net
      local on, line_ = state_of("wifi")

      if on ~= tiles.wifi.on or line_ ~= tiles.wifi.state then
        tiles.wifi.on, tiles.wifi.state = on, line_
        changed = true
      end
    end

    if tiles.vpn and asked - (pressed_at.vpn or 0) > 2 * hz then
      tunnel = vpn_now() or tunnel
      local on, line_ = state_of("vpn")

      if on ~= tiles.vpn.on or line_ ~= tiles.vpn.state then
        tiles.vpn.on, tiles.vpn.state = on, line_
        changed = true
      end
    end

    serving = servers_now()

    do
      local on, line_ = state_of("servers")

      if on ~= tiles.servers.on or line_ ~= tiles.servers.state then
        tiles.servers.on, tiles.servers.state = on, line_
        changed = true
      end
    end

    if tiles.bt and asked - (pressed_at.bt or 0) > 2 * hz then
      blue = bluetooth_now() or blue
      local on, line_ = state_of("bt")

      if on ~= tiles.bt.on or line_ ~= tiles.bt.state then
        tiles.bt.on, tiles.bt.state = on, line_
        changed = true
      end
    end
  end

  return changed
end

win:focus_on(tiles[tile_specs[1].id])
win:run()
say("closed")

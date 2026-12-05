-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: icon preferences
-- kosmos: name Quick Settings
-- kosmos: section none
-- kosmos: about The sound, the brightness and a few switches, under the strip
-- kosmos: needs screen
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
-- and Screenshot. Wi-Fi and Bluetooth are Q2, the VPN and Servers Q3.

local ui         = use("/Kosmos/Libraries/ui.lua")
local prefs      = use("/Kosmos/Libraries/prefs.lua")
local kosmosmenu = use("/Kosmos/Libraries/kosmosmenu.lua")
local indicators = use("/Kosmos/Libraries/indicators.lua")
local theme      = ui.theme

local have_audio, audio = pcall(use, "/Kosmos/Libraries/audio.lua")
local have_light, backlight = pcall(use, "/Kosmos/Libraries/backlight.lua")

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

-- The tiles, two to a row. Q1's two; Wi-Fi and Bluetooth come first when
-- they arrive (Q2), the VPN and Servers after Do Not Disturb (Q3).
local tile_specs = {
  { id = "dnd", icon = "moon", name = "Do Not Disturb" },
  { id = "shot", icon = "camera", name = "Screenshot", once = true },
}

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
  g:fill(0, 0, self.w, self.h, theme.window)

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

local function state_of(id)
  if id == "dnd" then return dnd, dnd and "Banners hidden" or "Banners shown" end
  if id == "shot" then return false, "Whole screen" end
end

local press = {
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

for i, spec in ipairs(tile_specs) do
  local col, row = (i - 1) % 2, (i - 1) // 2
  local on, state = state_of(spec.id)

  tiles[spec.id] = root:add(ui.tile{
    x = PAD + col * (TILE_W + TILE_GAP), y = ty0 + row * (TILE_H + TILE_GAP),
    w = TILE_W, h = TILE_H, icon = spec.icon, name = spec.name, once = spec.once,
    on = on, state = state,
    on_press = press[spec.id],
  })
end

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
  end

  return changed
end

win:focus_on(tiles.dnd)
win:run()
say("closed")

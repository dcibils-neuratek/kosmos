-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- equaliser: ten bands and a preamp on one program's sound, and the panel
-- that sets them.
--
--   local eq = equaliser.open("music")     -- its settings, kept by prefs.lua
--   eq:follow(stream_id)                   -- each pass: puts it on the stream
--   eq:check(why)                          -- now and then: puts it back if lost
--   root:add(eq:panel{ x =, y =, ask = })  -- the sliders
--
-- The filters run in the audio server (`audio.equalise`).

local ui = use("/Kosmos/Libraries/ui.lua")
local audio = use("/Kosmos/Libraries/audio.lua")
local prefs = use("/Kosmos/Libraries/prefs.lua")

local equaliser = { W = 556, H = 270, MOST = 12 }

equaliser.BANDS = { 32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000 }

local NAMES = { "Preamp", "32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k" }

-- Each band's gain, in dB.
equaliser.PRESETS = {
  { "Flat",       { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 } },
  { "Bass",       { 6, 5, 4, 2, 0, 0, 0, 0, 0, 0 } },
  { "Classical",  { 0, 0, 0, 0, 0, 0, -2, -2, -2, -3 } },
  { "Jazz",       { 3, 2, 1, 2, -1, -1, 0, 1, 2, 3 } },
  { "Pop",        { -1, 0, 1, 2, 3, 3, 2, 0, -1, -1 } },
  { "Rock",       { 4, 3, 2, 0, -1, -1, 0, 2, 3, 4 } },
  { "Treble",     { 0, 0, 0, 0, 0, 0, 2, 4, 5, 6 } },
  { "Voice",      { -4, -3, -1, 1, 3, 4, 4, 2, 0, -2 } },
}

local methods = {}
methods.__index = methods

local function half(db)
  return math.max(-equaliser.MOST, math.min(equaliser.MOST, math.floor(db * 2 + 0.5) / 2))
end

-- The preamp that keeps the loudest band at full scale.
local function room_for(gains)
  local most = 0

  for _, db in ipairs(gains) do most = math.max(most, db) end

  return -most
end

-- Ten gains out of a kept value, or nil when it does not hold them.
local function gains_of(t)
  local out = {}

  for i = 1, #equaliser.BANDS do
    local db = type(t) == "table" and tonumber(t[i])

    if not db then return nil end

    out[i] = half(db)
  end

  return out
end

-- The equaliser `name` keeps its settings for.
function equaliser.open(name)
  local kept = prefs.open(name .. "/equaliser", { on = false, preamp = 0 })
  local gains = gains_of(kept.gains) or gains_of(equaliser.PRESETS[1][2])

  return setmetatable({ kept = kept, on = kept.on == true, gains = gains,
                        preamp = half(tonumber(kept.preamp) or 0) }, methods)
end

function methods:keep()
  local ok, why = self.kept:set{ on = self.on, preamp = self.preamp, gains = self.gains }

  if not ok then print("equaliser: not kept: " .. tostring(why)) end
  self.unkept = false
end

-- Its own presets, by name: a table of name to gains.
function methods:own()
  return type(self.kept.presets) == "table" and self.kept.presets or {}
end

-- Every preset as { name, gains }: the built-in ones, then its own by name.
function methods:presets()
  local out, names = {}, {}

  for _, p in ipairs(equaliser.PRESETS) do out[#out + 1] = p end
  for name in pairs(self:own()) do names[#names + 1] = name end

  table.sort(names)

  for _, name in ipairs(names) do
    out[#out + 1] = { name, gains_of(self:own()[name]) or equaliser.PRESETS[1][2] }
  end

  return out
end

-- The preset the bands are at now, or nil.
function methods:preset()
  for _, p in ipairs(self:presets()) do
    local same = true

    for i, db in ipairs(p[2]) do same = same and db == self.gains[i] end

    if same then return p[1] end
  end

  return nil
end

function methods:choose(name)
  for _, p in ipairs(self:presets()) do
    if p[1] == name then
      self.gains, self.preamp, self.changed = gains_of(p[2]), room_for(p[2]), true
      self:keep()
      print("equaliser: " .. name .. ", preamp " .. self.preamp)
      return true
    end
  end

  return false
end

-- The bands kept as a preset. Returns nil and why for a built-in's name.
function methods:save_as(name)
  for _, p in ipairs(equaliser.PRESETS) do
    if p[1]:lower() == name:lower() then return nil, p[1] .. " comes with the equaliser; choose another name" end
  end

  local own = {}

  for k, v in pairs(self:own()) do own[k] = v end

  own[name] = gains_of(self.gains)

  local ok, why = self.kept:set("presets", own)

  if ok then print("equaliser: saved as " .. name) end

  return ok, why
end

function methods:turn(on)
  self.on, self.changed = on, true
  self:keep()
  print("equaliser: " .. (on and "on" or "off"))
end

-- Slider `i` moved: 1 is the preamp, and the bands follow.
function methods:put(i, db)
  db = half(db)

  if i == 1 then self.preamp = db else self.gains[i - 1] = db end

  self.changed, self.unkept = true, true
end

-- Puts the equaliser on `stream` while it is on, and sends what changed.
-- Called on each pass; it asks the server for something only when needed.
function methods:follow(stream)
  if stream ~= self.stream then
    -- The old stream's effect went with it.
    self.stream, self.node, self.changed = stream, nil, true
  end

  if not self.changed then return end

  self.changed = false

  if not stream then return end

  if not self.on then
    if self.node then audio.remove_effect(self.node) end
    self.node = nil
    return
  end

  local why

  if self.node then
    self.node, why = audio.set_equaliser(self.node, self.preamp, equaliser.BANDS, self.gains)
  end

  if not self.node then
    self.node, why = audio.equalise(stream, self.preamp, equaliser.BANDS, self.gains)
  end

  if not self.node then print("equaliser: " .. tostring(why)) end
end

-- `why` is what the server says is done to the stream. An effect that
-- should be there and is not, after the server came back, is made again.
function methods:check(why)
  if self.on and self.node and not why:find("effects", 1, true) then
    self.node, self.changed = nil, true
  end
end

--------------------------------------------------------------------------
-- The panel.
--------------------------------------------------------------------------

local TOP, TRACK, KNOB = 78, 142, 16

local function says(db)
  if db == 0 then return "0" end

  local n = math.abs(db)

  return (db > 0 and "+" or "\u{2212}") .. (n % 1 == 0 and ("%d"):format(n) or ("%.1f"):format(n))
end

-- The eleven sliders, one view: the arrows choose one and move it.
local function sliders(eq, changed)
  local v = ui.view{ x = 12, y = 52, w = equaliser.W - 24, h = equaliser.H - 60,
                     name = "Bands", control = "sliders" }
  local WIDE = 70
  local each = (v.w - WIDE) // 10
  local held, last, last_at

  v.focusable, v.at = true, 2

  local function middle(i)
    return i == 1 and WIDE // 2 or WIDE + (i - 2) * each + each // 2
  end

  local function value(i)
    return i == 1 and eq.preamp or eq.gains[i - 1]
  end

  local function which(x)
    return x < WIDE and 1 or math.max(2, math.min(11, 2 + (x - WIDE) // each))
  end

  function v:read()
    local out = {}

    for i, name in ipairs(NAMES) do out[i] = name .. " " .. says(value(i)) end

    return table.concat(out, ", ")
  end

  function v:draw(g)
    local theme = ui.theme
    local top = TOP - 52

    for i, name in ipairs(NAMES) do
      local x, db = middle(i), value(i)
      local zero = top + TRACK // 2
      local y = zero - math.floor(db * TRACK / (2 * equaliser.MOST) + 0.5)
      local words = says(db)
      local ink = eq.on and theme.accent or theme.text_dim

      g:text(x - gfx.measure(words, "ui") // 2, 0, words, theme.text_dim, nil, "ui")
      g:fill_round(x - 2, top, 4, TRACK, theme.track, 2)
      g:fill(x - 2, math.min(y, zero), 4, math.abs(y - zero), ink)
      g:fill_round(x - KNOB // 2, y - KNOB // 2 + 1, KNOB, KNOB, 0x30000000, KNOB // 2)
      g:fill_round(x - KNOB // 2, y - KNOB // 2, KNOB, KNOB, 0xffffffff, KNOB // 2)
      g:frame_round(x - KNOB // 2, y - KNOB // 2, KNOB, KNOB,
                    self.focused and self.keyed and self.at == i and theme.ring
                    or theme.line_soft, KNOB // 2)
      g:text(x - gfx.measure(name, "ui") // 2, top + TRACK + 16, name, theme.text_dim, nil, "ui")
    end
  end

  local function move(i, db)
    if half(db) == value(i) then return end

    eq:put(i, db)
    changed()
  end

  function v:mouse(action, x, y)
    if action == "press" then
      local i, now = which(x), sys.ticks()

      self.at = i

      -- A second press on a slider puts it back to 0.
      if i == last and now - last_at < ui.double_click_ticks() then
        last, held = nil, nil
        move(i, 0)
        if eq.unkept then eq:keep() end
        print("equaliser: " .. NAMES[i] .. " " .. says(value(i)))
        return true
      end

      last, last_at, held = i, now, i
    end

    if held and (action == "press" or action == "move") then
      move(held, (TRACK / 2 - (y - (TOP - 52))) * 2 * equaliser.MOST / TRACK)
    elseif action == "release" and held then
      print("equaliser: " .. NAMES[held] .. " " .. says(value(held)))
      held = nil
      if eq.unkept then eq:keep() end
    end

    return true
  end

  function v:key(c)
    local step = ({ [-1] = 0.5, [-2] = -0.5 })[c]
    local side = ({ [-3] = 1, [-4] = -1 })[c]

    if side then self.at = math.max(1, math.min(11, self.at + side)) return true end
    if not step then return false end

    move(self.at, value(self.at) + step)
    if eq.unkept then eq:keep() end
    return true
  end

  return v
end

-- The panel as a view. `spec.ask(done)` asks for a preset's name and calls
-- `done(name)`, which returns nil and why when the name will not do.
function methods:panel(spec)
  local eq = self
  local W, H = equaliser.W, equaliser.H
  local v = ui.view{ x = spec.x, y = spec.y, w = W, h = H, hidden = true, follow = spec.follow }
  local preset, bands

  local function choices()
    local out = {}

    for _, p in ipairs(eq:presets()) do out[#out + 1] = { p[1], p[1] } end

    if not eq:preset() then out[#out + 1] = { "", "Custom" } end
    out[#out + 1] = { "\0save", "Save\u{2026}" }
    return out
  end

  local function shown()
    preset.choices, preset.value = choices(), eq:preset() or ""
    v.dirty = true
    if v.window then v.window.dirty = true end
  end

  local switch = ui.switch{ x = 116, y = 15, on = eq.on, name = "Equaliser",
                            on_change = function(_, on) eq:turn(on) shown() end }

  preset = ui.dropdown{ x = W - 18 - 72 - 12 - 140, y = 11, w = 140, name = "Preset",
                        choices = choices(), value = eq:preset() or "" }

  function preset.on_change(_, name)
    if name == "\0save" then
      shown()
      spec.ask(function(called)
        local ok, why = eq:save_as(called)

        shown()
        return ok, why
      end)
    elseif name ~= "" then
      eq:choose(name)
      shown()
    end
  end

  local reset = ui.button{ x = W - 18 - 72, y = 11, w = 72, h = 31, text = "Reset",
                           on_click = function() eq:choose("Flat") shown() end }

  bands = sliders(eq, shown)

  function v:draw(g)
    local theme = ui.theme

    g:fill_round(0, 0, W, H, theme.raised, theme.radius.card)
    g:frame_round(0, 0, W, H, theme.line, theme.radius.card)
    g:text(18, 26 - gfx.height("label") // 2, "Equaliser", theme.text, nil, "label")
  end

  -- A press on the panel's own ground stays in it.
  function v:mouse() return true end

  for _, child in ipairs({ switch, preset, reset, bands }) do v:add(child) end

  return v
end

return equaliser

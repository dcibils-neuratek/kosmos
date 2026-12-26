-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- cropview: cropping a picture in a window (`docs/photos.md` V6, drawn in
-- `docs/photos.html` 4): the picture with the frame and the straighten dial
-- over it, and the panel of ratios, turns and flips beside it.
--
--   local c = cropview.new{ win = win, w = 5120, h = 3413,
--                           picture = function() return surface end,
--                           on_change = function() end }
--   win:add(c.view) win:add(c.panel)
--   c:place(x, y, w, h)       -- and again when the window changes size
--   c:key(k, mods)            -- true when the key was for it
--   c.frame:cut()             -- what `pictures.crop` is given
--   c:close()
--
-- `frame`, in the call, is a `cut` to begin from: an edited copy's. `changed`
-- is said against it.
--
-- The frame's sums are `cropframe.lua`; the turned picture is drawn in C by
-- the Picture Kit, from a copy the window's size.

local ui = use("/Kosmos/Libraries/ui.lua")
local keys = use("/Kosmos/Libraries/keys.lua")
local cropframe = use("/Kosmos/Libraries/cropframe.lua")
local kit = use("/Kosmos/Kits/picture")
local theme = ui.theme

local cropview = {}
local Crop = {}
Crop.__index = Crop

local LENT = "cropview"
local PANEL_W = 300
local MARGIN = 28                       -- around the picture
local DIAL_W, DIAL_H, DIAL_UP = 460, 74, 14
local NEAR = 12                         -- how near a handle a press may be
local MOST_STEPS = 100

local WHITE, EDGE, GRID = 0xffffffff, 0xe6ffffff, 0x59ffffff
local OUTSIDE, CHIP = 0xb806090f, 0x80000000

-- The two small numbers a ratio is nearly, as "3:2".
local function ratio_words(r)
  for b = 1, 16 do
    local a = math.floor(r * b + 0.5)

    if a > 0 and math.abs(a / b - r) < 0.002 * r then return ("%d:%d"):format(a, b) end
  end

  return ("%.2f:1"):format(r)
end

local function angle_words(a) return ("%.1f°"):format(a == 0 and 0 or a) end

--------------------------------------------------------------------------
-- Changes, and taking them back.
--------------------------------------------------------------------------

local function copy(t)
  local out = {}

  for k, v in pairs(t) do out[k] = v end
  return out
end

local function restore(self, was)
  for k in pairs(self.frame) do self.frame[k] = nil end
  for k, v in pairs(was) do self.frame[k] = v end
end

local function changed(self)
  self.dial.value = math.floor(self.frame.angle * 10 + 450.5)
  self.win.dirty = true
  if self.on_change then self.on_change(self) end
end

-- `f` run on the frame as one step. Steps of the same `name` one after
-- another are one: the dial's, and a drag's.
function Crop:change(name, f)
  if not name or name ~= self.last then
    self.undos[#self.undos + 1] = copy(self.frame)
    if #self.undos > MOST_STEPS then table.remove(self.undos, 1) end
  end

  self.last, self.redos = name, {}
  f(self.frame)
  changed(self)
end

local function back(self, from, to)
  local was = table.remove(from)

  if not was then return false end

  to[#to + 1] = copy(self.frame)
  restore(self, was)
  self.last = nil
  changed(self)
  return true
end

function Crop:undo() return back(self, self.undos, self.redos) end
function Crop:redo() return back(self, self.redos, self.undos) end

function Crop:turn(how) self:change(nil, function(f) f:turn(how) end) end
function Crop:reset() self:change(nil, function(f) f:reset() end) end
function Crop:turn_ratio()
  if self.frame.ratio then self:change(nil, function(f) f:turn_ratio() end) end
end

function Crop:straighten(angle)
  self:change("dial", function(f) f:turn_to(math.floor(angle * 10 + 0.5) / 10) end)
end

--------------------------------------------------------------------------
-- The picture, the frame and the dial.
--------------------------------------------------------------------------

-- The size a picture `w` by `h` is shown at, turned by `angle`.
local function fitted(self, w, h, angle)
  local c, s = math.cos(math.rad(angle)), math.abs(math.sin(math.rad(angle)))
  local room_w = self.view.w - 2 * MARGIN
  local room_h = self.view.h - 2 * MARGIN - DIAL_H - DIAL_UP

  return math.max(0.001, math.min(1, room_w / (w * c + h * s), room_h / (w * s + h * c)))
end

local function free(self)
  ui.lend_picture(LENT, nil)
  if self.small then self.small:free() end
  if self.shown then self.shown:free() end
  self.small, self.shown, self.drawn = nil, nil, nil
end

-- A copy of the picture at the largest size it is shown, and the surface it
-- is drawn turned into.
local function make(self)
  local f = self.frame
  local k = math.max(fitted(self, f.was_w, f.was_h, 0), fitted(self, f.was_h, f.was_w, 0))
  local source = self.picture()
  local sw, sh = source:size()
  local w, h = math.max(1, math.floor(sw * k)), math.max(1, math.floor(sh * k))

  free(self)
  self.small = gfx.surface{ w = w, h = h }
  self.small:stretch(source, 0, 0, sw, sh, 0, 0, w, h, nil, true)
  self.shown = gfx.surface{ w = self.view.w, h = self.view.h }
  self.small_scale = w / f.was_w
end

-- The view's pixels to a picture's, and the picture's middle in the view.
local function where(self)
  local f, v = self.frame, self.view

  return fitted(self, f.pw, f.ph, f.angle), v.w // 2, (v.h - DIAL_H - DIAL_UP) // 2
end

local function draw_picture(self, g)
  local f, v = self.frame, self.view
  local k, cx, cy = where(self)
  local said = ("%d %.1f %d %d"):format(f.orientation, f.angle, v.w, v.h)

  if not self.small then make(self) end

  if said ~= self.drawn then
    local s = k / self.small_scale

    kit.look(self.shown, self.small, { orientation = f.orientation, angle = f.angle,
             x = (v.w / 2 - cx) / s, y = (v.h / 2 - cy) / s }, s, theme.console)
    ui.lend_picture(LENT, self.shown)
    self.drawn = said
  end

  g:lent(0, 0, v.w, v.h, LENT, v.w, v.h)
end

local function draw_frame(self, g)
  local f, v = self.frame, self.view
  local k, cx, cy = where(self)
  local l, t = math.floor(cx + (f.x - f.w / 2) * k + 0.5), math.floor(cy + (f.y - f.h / 2) * k + 0.5)
  local r, b = math.floor(cx + (f.x + f.w / 2) * k + 0.5), math.floor(cy + (f.y + f.h / 2) * k + 0.5)
  local w, h = r - l, b - t

  g:wash(0, 0, v.w, t, OUTSIDE)
  g:wash(0, b, v.w, v.h - b, OUTSIDE)
  g:wash(0, t, l, h, OUTSIDE)
  g:wash(r, t, v.w - r, h, OUTSIDE)

  -- Thirds, while the frame or the dial is moved.
  if self.last then
    for i = 1, 2 do
      g:wash(l + w * i // 3, t, 1, h, GRID)
      g:wash(l, t + h * i // 3, w, 1, GRID)
    end
  end

  g:wash(l, t, w, 1, EDGE)
  g:wash(l, b - 1, w, 1, EDGE)
  g:wash(l, t, 1, h, EDGE)
  g:wash(r - 1, t, 1, h, EDGE)

  for _, x in ipairs{ l - 3, r - 15 } do
    g:fill(x, t - 3, 18, 3, WHITE)
    g:fill(x, b, 18, 3, WHITE)
  end

  for _, y in ipairs{ t - 3, b - 15 } do
    g:fill(l - 3, y, 3, 18, WHITE)
    g:fill(r, y, 3, 18, WHITE)
  end

  g:fill(l + w // 2 - 11, t - 3, 22, 3, WHITE)
  g:fill(l + w // 2 - 11, b, 22, 3, WHITE)
  g:fill(l - 3, t + h // 2 - 11, 3, 22, WHITE)
  g:fill(r, t + h // 2 - 11, 3, 22, WHITE)

  local said = ("frame %d,%d %dx%d"):format((self.win.origin_x or 0) + v.x + l,
                                            (self.win.origin_y or 0) + v.y + t, w, h)

  if said ~= self.said then
    self.said = said
    print("cropview: " .. said)
  end
end

local function draw_dial(self, g)
  local d, words = self.dial, angle_words(self.frame.angle)
  local y, w = d.y - 48, gfx.measure(words)
  local middle = d.x + d.w // 2

  g:fill_round(middle - w // 2 - 8, y, w + 16, 20, CHIP, 4)
  g:text(middle - w // 2, y + (20 - gfx.height()) // 2, words, WHITE)

  for x = 0, d.w // 2, 10 do
    local long = x % 50 == 0
    local top = y + (long and 32 or 38)

    g:wash(middle + x, top, 1, y + 48 - top, long and EDGE or 0x8cffffff)
    if x > 0 then g:wash(middle - x, top, 1, y + 48 - top, long and EDGE or 0x8cffffff) end
  end

  g:fill(middle - 1, y + 26, 2, 22, theme.accent)
end

local function make_view(self)
  local v = ui.view{ x = 0, y = 0, w = 1, h = 1 }

  v.focusable = true

  function v.draw(_, g)
    draw_picture(self, g)
    draw_frame(self, g)
    draw_dial(self, g)
  end

  function v.mouse(_, action, x, y)
    if self.busy then return true end

    local k, cx, cy = where(self)
    local px, py = (x - cx) / k, (y - cy) / k

    if action == "press" then
      self.part = self.frame:part(px, py, NEAR / k)
      self.at_x, self.at_y = px, py
      self.drags = (self.drags or 0) + 1
    elseif action == "move" and self.part and (px ~= self.at_x or py ~= self.at_y) then
      self:change("drag " .. self.drags, function(f)
        if self.part == "in" then f:move(px - self.at_x, py - self.at_y) else f:drag(self.part, px, py) end
      end)
      self.at_x, self.at_y = px, py
    elseif action == "release" then
      self.part, self.last = nil, nil
      self.win.dirty = true
    end

    return true
  end

  self.dial = ui.slider{ x = 0, y = 0, w = DIAL_W, h = 20, max = 900, value = 450, step = 1,
                         name = "Straighten",
                         on_change = function(_, n) self:straighten((n - 450) / 10) end }
  v:add(self.dial)
  return v
end

--------------------------------------------------------------------------
-- The panel.
--------------------------------------------------------------------------

local ROW, ROW_GAP = 32, 2

-- Each ratio: its name, its width to its height, and the size of its sign.
local function ratios(self)
  local f = self.frame
  local own = f.pw / f.ph

  return {
    { name = "Free", w = 14, h = 10 },
    { name = "Original", ratio = own, w = own >= 1 and 14 or 10, h = own >= 1 and 10 or 14 },
    { name = "Square", ratio = 1, w = 14, h = 14 },
    { name = "Portrait", ratio = 4 / 5, w = 13, h = 17 },
    { name = "Classic", ratio = 3 / 2, w = 14, h = 9 },
    { name = "Wide", ratio = 16 / 9, w = 14, h = 8 },
  }
end

local function make_panel(self)
  local p = ui.view{ x = 0, y = 0, w = PANEL_W, h = 1 }
  local top = 0
  local turns = {
    { "Left", "rotateleft", "left" }, { "Right", "rotateright", "right" },
    { "Horizontal", "fliph", "across" }, { "Vertical", "flipv", "over" },
  }
  local reset = ui.button{ text = "Reset Crop", w = PANEL_W - 32, on_click = function()
    if not self.busy then self:reset() end
  end }

  for i, t in ipairs(turns) do
    turns[i] = ui.button{ text = t[1], icon = t[2], w = (PANEL_W - 38) // 2, h = 29, centre = true,
                          on_click = function() if not self.busy then self:turn(t[3]) end end }
    p:add(turns[i])
  end

  p:add(reset)

  local function heading(g, y, words)
    g:text(18, y, words, theme.text, nil, "heading")
    return y + gfx.height("heading") + 8
  end

  function p:draw(g)
    local f, cw = self.crop.frame, self.w - 32
    local small = ui.type("small")
    local lh = gfx.height()

    g:fill(0, 0, self.w, self.h, theme.window)
    g:fill(0, 0, 1, self.h, theme.line_soft)

    local y = heading(g, 14 - top, "Ratio")

    self.rows_y = y

    for _, r in ipairs(self.crop:ratios()) do
      local on = (f.kept or "Free") == r.name
      local ink = on and theme.text_on or theme.text

      if on then g:fill_round(16, y, cw, ROW, theme.accent, 7) end

      g:frame_round(24, y + (ROW - r.h) // 2, r.w, r.h, ink, 2)
      g:text(54, y + (ROW - lh) // 2, r.name, ink)

      if r.ratio then
        local words = ratio_words(r.ratio)

        g:text(16 + cw - 8 - gfx.measure(words, small), y + (ROW - gfx.height(small)) // 2, words,
               on and theme.text_on or theme.text_dim, nil, small)
      end

      y = y + ROW + ROW_GAP
    end

    y = y + 6
    self.turn_y = y

    local ink = f.ratio and theme.text or theme.text_dim

    g:text(54, y + (ROW - lh) // 2, "Turn the ratio", ink)
    g:text(16 + cw - 8 - gfx.measure("X", small), y + (ROW - gfx.height(small)) // 2, "X", theme.text_dim,
           nil, small)
    y = heading(g, y + ROW + 14, "Rotate and flip")

    for i, b in ipairs(turns) do
      b.x, b.y = 16 + (i - 1) % 2 * (b.w + 6), y + (i - 1) // 2 * (b.h + 6)
    end

    y = heading(g, y + 2 * 29 + 6 + 14, "Straighten")
    g:fill_round(16, y, cw, 36, theme.raised, theme.radius.card)
    g:text(28, y + (36 - gfx.height(small)) // 2, "Angle", theme.text_dim, nil, small)
    g:text(28 + 88, y + (36 - gfx.height(small)) // 2, angle_words(f.angle), theme.text, nil, small)
    reset.x, reset.y = 16, y + 36 + 10
    reset.disabled = not f:changed()
    self.content_h = reset.y + reset.h + 18 + top
  end

  function p:mouse(action, x, y)
    if action ~= "press" or self.crop.busy or not self.rows_y then return true end

    local i = (y - self.rows_y) // (ROW + ROW_GAP) + 1
    local r = y >= self.rows_y and self.crop:ratios()[i]

    if r then
      self.crop:change(nil, function(f) f:keep_ratio(r.ratio, r.ratio and r.name or nil) end)
    elseif y >= self.turn_y and y < self.turn_y + ROW then
      self.crop:turn_ratio()
    end

    return true
  end

  function p:wheel(n)
    top = math.max(0, math.min(math.max(0, (self.content_h or 0) - self.h), top - n * 48))
    self.crop.win.dirty = true
    return true
  end

  p.crop = self
  return p
end

Crop.ratios = ratios

--------------------------------------------------------------------------
-- Together.
--------------------------------------------------------------------------

function cropview.new(spec)
  local self = setmetatable({ win = spec.win, picture = spec.picture, on_change = spec.on_change,
                              frame = cropframe.new(spec.w, spec.h), undos = {}, redos = {} }, Crop)

  if spec.frame then self.frame:load(spec.frame) end
  self.began = copy(self.frame)
  self.view = make_view(self)
  self.dial.value = math.floor(self.frame.angle * 10 + 450.5)
  self.panel = make_panel(self)
  return self
end

function Crop:place(x, y, w, h)
  local v, p, d = self.view, self.panel, self.dial
  local was_w, was_h = v.w, v.h

  v.x, v.y, v.w, v.h = x, y, math.max(1, w - PANEL_W), h
  p.x, p.y, p.w, p.h = x + w - PANEL_W, y, PANEL_W, h
  d.w = math.min(DIAL_W, v.w - 40)
  d.x, d.y = (v.w - d.w) // 2, v.h - DIAL_UP - d.h
  if v.w ~= was_w or v.h ~= was_h then free(self) end
end

-- Whether the frame is another than the one it began as.
function Crop:changed()
  for _, k in ipairs{ "orientation", "angle", "x", "y", "w", "h" } do
    if self.frame[k] ~= self.began[k] then return true end
  end

  return false
end

-- Whether the frame cuts or turns the picture at all.
function Crop:edited() return self.frame:changed() end

function Crop:key(k, mods)
  if self.busy then return true end

  if k == 26 and mods == 0 then self:undo() return true end                        -- Ctrl Z
  if k == 25 and mods == 0 then self:redo() return true end                        -- Ctrl Y
  if (k == 122 or k == 90) and mods == keys.CTRL | keys.SHIFT then self:redo() return true end

  if mods == 0 then
    if k == keys.LEFT then self:straighten(self.frame.angle - 0.1) return true end
    if k == keys.RIGHT then self:straighten(self.frame.angle + 0.1) return true end
    if k == 120 then self:turn_ratio() return true end                             -- X
  end

  return false
end

function Crop:close()
  free(self)
  self.win:remove(self.view)
  self.win:remove(self.panel)
end

return cropview

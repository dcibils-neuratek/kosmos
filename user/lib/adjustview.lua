-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- adjustview: a photograph developed in a window (`docs/photos.md` V5, drawn
-- in `docs/photos.html` 3): the picture as it is becoming, and the panel of
-- its histogram, sliders and Looks beside it.
--
--   local a = adjustview.new{ win = win, edit = photoedit.new{...},
--                             picture = function() return surface end }
--   win:add(a.view) win:add(a.panel)
--   a:place(x, y, w, h)       -- and again when the window changes size
--   a:key(k, mods)            -- true when the key was for it
--   a:close()
--
-- The picture is developed from a copy the size it is shown, so a slider
-- costs what the window is large and not what the photograph is.

local ui = use("/Kosmos/Libraries/ui.lua")
local develop = use("/Kosmos/Libraries/develop.lua")
local kit = use("/Kosmos/Kits/picture")
local theme = ui.theme
local VALUES = develop.VALUES

local adjustview = {}
local Adjust = {}
Adjust.__index = Adjust

local LENT, LENT_HIST = "adjustview", "adjusthist"
local PANEL_W, SIDE = 300, 16
local INNER = PANEL_W - 2 * SIDE
local MARGIN = 28                       -- around the picture
local HIST_W, HIST_H = 252, 96
local ROW = 40                          -- a slider and its words
local LOOKS_ACROSS, LOOK_GAP, LOOK_H = 4, 6, 40
local LOOK_W = (INNER - (LOOKS_ACROSS - 1) * LOOK_GAP) // LOOKS_ACROSS

local GROUND, BAR = 0xff0b1019, 0xff3a4456
local LOW, HIGH = 0xff6aa8ff, 0xffff7a6a
local CLIPPED = 0.004                   -- the share of the pixels that is said

local RAILS = {
  temperature = { 0xff4f7fd8, 0xffc9c9c9, 0xffe3a046 },
  tint = { 0xff4fb36a, 0xffc9c9c9, 0xffc35bc0 },
  vibrance = { 0xff8a8a8a, 0xffe0574a },
  saturation = { 0xff8a8a8a, 0xffe0574a },
}

--------------------------------------------------------------------------
-- The picture.
--------------------------------------------------------------------------

local function free_picture(self)
  ui.lend_picture(LENT, nil)
  if self.base then self.base:free() end
  if self.shown then self.shown:free() end
  self.base, self.shown, self.drawn = nil, nil, nil
end

local function free_looks(self)
  for i, s in ipairs(self.looks or {}) do
    ui.lend_picture("adjustlook" .. i, nil)
    s:free()
  end

  self.looks = nil
end

-- The frame's part of the picture at the size it is shown, not developed.
local function make_base(self)
  local cut, v = self.edit.frame:cut(), self.view
  local source = self.picture()
  local sw, sh = source:size()
  local k = math.min(1, (v.w - 2 * MARGIN) / cut.w, (v.h - 2 * MARGIN) / cut.h)
  local w, h = math.max(1, math.floor(sw * k)), math.max(1, math.floor(sh * k))
  local small = gfx.surface{ w = w, h = h }

  if cut.orientation >= 5 then w, h = h, w end

  small:stretch(source, 0, 0, sw, sh, 0, 0, small:size(), select(2, small:size()), nil, true)
  free_picture(self)
  self.scale = k
  self.w = math.max(1, math.min(w, math.floor(cut.w * k)))
  self.h = math.max(1, math.min(h, math.floor(cut.h * k)))
  self.base = gfx.surface{ w = self.w, h = self.h }
  self.shown = gfx.surface{ w = self.w, h = self.h }
  kit.look(self.base, small, { orientation = cut.orientation, angle = cut.angle,
                               x = cut.x * k, y = cut.y * k }, 1, theme.console)
  small:free()

  -- Each Look over the middle of the picture.
  local at = math.min(self.w / LOOK_W, self.h / LOOK_H)
  local part_w, part_h = math.max(1, math.floor(LOOK_W * at)), math.max(1, math.floor(LOOK_H * at))

  free_looks(self)
  self.looks = {}

  for i, name in ipairs(develop.LOOKS) do
    local s, r = gfx.surface{ w = LOOK_W, h = LOOK_H }, develop.new()

    r.look, r.strength = name, 1
    s:stretch(self.base, (self.w - part_w) // 2, (self.h - part_h) // 2, part_w, part_h,
              0, 0, LOOK_W, LOOK_H, nil, true)
    kit.develop(s, s, develop.struct(r), 1)
    ui.lend_picture("adjustlook" .. i, s)
    self.looks[i] = s
  end
end

-- Developed again when anything it is made of has changed.
local function make_shown(self)
  local cut, v = self.edit.frame:cut(), self.view
  local placed = ("%d %.1f %.2f %.2f %d %d %d %d"):format(cut.orientation, cut.angle, cut.x, cut.y, cut.w,
                                                          cut.h, v.w, v.h)

  if placed ~= self.placed then
    make_base(self)
    self.placed = placed
  end

  local before = self.before_on or self.before.pressed
  local said = before and "before" or develop.line(self.edit.recipe)

  if said .. tostring(self.end_held) == self.drawn then return end

  self.drawn = said .. tostring(self.end_held)
  kit.develop(self.shown, self.base, develop.struct(before and develop.new() or self.edit.recipe), self.scale)
  self.hist:fill(0, 0, HIST_W, HIST_H, GROUND)
  self.low, self.high = kit.histogram(self.shown, self.hist)
  print(("adjustview: %.1f%% low, %.1f%% high"):format(self.low * 100, self.high * 100))
  if self.end_held then kit.mark(self.shown, self.end_held, self.end_held == "low" and LOW or HIGH) end
  ui.lend_picture(LENT, self.shown)
  ui.lend_picture(LENT_HIST, self.hist)
end

local function make_view(self)
  local v = ui.view{ x = 0, y = 0, w = 1, h = 1 }

  v.focusable = true

  function v.draw(_, g)
    make_shown(self)

    local x, y = (v.w - self.w) // 2, (v.h - self.h) // 2

    g:fill(0, 0, v.w, v.h, theme.console)
    g:lent(x, y, self.w, self.h, LENT, self.w, self.h)

    local ox, oy = self.win.origin_x or 0, self.win.origin_y or 0
    local said = ("picture %d,%d %dx%d, panel %d,%d"):format(ox + v.x + x, oy + v.y + y, self.w, self.h,
                                                             ox + self.panel.x, oy + self.panel.y)

    if said ~= self.said then
      self.said = said
      print("adjustview: " .. said)
    end
  end

  return v
end

--------------------------------------------------------------------------
-- The panel's parts.
--------------------------------------------------------------------------

local function slider(self, name)
  local p = VALUES.by_name[name]
  local k = p.scale

  return ui.slider{ w = INNER, h = 20, min = p.min * k, max = p.max * k, grain = p.step * k,
                    rest = p.default * k, rail = RAILS[name], name = name == "vignette" and "Vignette" or p.label,
                    on_change = function(s, n)
                      if self.busy then
                        s.value = self.edit.recipe[name] * k
                        return
                      end

                      self.before_on = false
                      self.edit:change(name, function(e) develop.set(e.recipe, name, n / k) end)
                    end,
                    on_done = function() self.edit:seal() end }
end

local function choose_look(self, name)
  if self.busy or not name or name == self.edit.recipe.look then return end

  self.before_on = false
  self.edit:change(nil, function(e) develop.set(e.recipe, "look", name) end)
end

-- The Looks, each a small picture and its name.
local function make_looks(self)
  local caption = ui.type("caption")
  local cell_h = LOOK_H + 2 + gfx.height(caption) + 6
  local v = ui.view{ w = INNER, h = cell_h * ((#develop.LOOKS + LOOKS_ACROSS - 1) // LOOKS_ACROSS) }

  v.focusable = true
  v.control, v.name, v.items = "sidebar", "Look", {}

  for i, name in ipairs(develop.LOOKS) do v.items[i] = { id = name, name = name } end

  function v.on_select(_, name) choose_look(self, name) end

  function v:draw(g)
    for i, name in ipairs(develop.LOOKS) do
      local x = (i - 1) % LOOKS_ACROSS * (LOOK_W + LOOK_GAP)
      local y = (i - 1) // LOOKS_ACROSS * cell_h
      local on = name == self.selected

      if self.owner.looks then g:lent(x, y, LOOK_W, LOOK_H, "adjustlook" .. i, LOOK_W, LOOK_H) end

      if on then
        g:frame(x, y, LOOK_W, LOOK_H, theme.accent)
        g:frame(x + 1, y + 1, LOOK_W - 2, LOOK_H - 2, theme.accent)
      end

      if self.focused and self.keyed and on then g:frame(x + 3, y + 3, LOOK_W - 6, LOOK_H - 6, theme.ring) end

      g:text(x + (LOOK_W - gfx.measure(name, caption)) // 2, y + LOOK_H + 2, name,
             on and theme.text or theme.text_dim, nil, caption)
    end
  end

  function v:mouse(action, x, y)
    if action == "press" and x < self.w then
      choose_look(self.owner, develop.LOOKS[y // cell_h * LOOKS_ACROSS + x // (LOOK_W + LOOK_GAP) + 1])
    end

    return true
  end

  function v:key(c)
    local by = ({ [ui.LEFT] = -1, [ui.RIGHT] = 1, [ui.UP] = -LOOKS_ACROSS, [ui.DOWN] = LOOKS_ACROSS })[c]

    if not by then return false end

    for i, name in ipairs(develop.LOOKS) do
      if name == self.selected then choose_look(self.owner, develop.LOOKS[i + by]) return true end
    end
  end

  v.owner = self
  return v
end

local function clip_words(share, none)
  return share > CLIPPED and ("%.1f%% clipped"):format(share * 100) or none
end

--------------------------------------------------------------------------
-- The panel.
--------------------------------------------------------------------------

local function auto(self)
  if self.busy or not self.base then return end

  self.before_on = false
  self.edit:change(nil, function(e) develop.auto(e.recipe, kit.bins(self.base)) end)
end

local function make_panel(self)
  local p = ui.view{ x = 0, y = 0, w = PANEL_W, h = 1 }
  local small, caption = ui.type("small"), ui.type("caption")
  local heading_h = gfx.height("heading")
  local top, folded, heads, parts = 0, {}, {}, {}
  local auto_button = ui.button{ text = "Auto", icon = "wand", w = (INNER - 6) // 2, h = 29, centre = true,
                                 on_click = function() auto(self) end }

  self.before = ui.button{ text = "Before", icon = "compare", w = (INNER - 6) // 2, h = 29, centre = true }
  p:add(auto_button)
  p:add(self.before)

  for _, section in ipairs(develop.SECTIONS) do
    for i = 2, #section do
      local name = section[i]

      parts[name] = name == "look" and make_looks(self) or slider(self, name)
      p:add(parts[name])
    end
  end

  -- Where everything is from the top, and how tall it all is.
  local function lay(self_)
    local y = 14 - top

    self_.hist_y = y
    y = y + HIST_H + 14 + 5 + gfx.height(caption) + 10
    auto_button.x, auto_button.y = SIDE, y
    self.before.x, self.before.y = SIDE + auto_button.w + 6, y
    y = y + 29 + 16

    for s, section in ipairs(develop.SECTIONS) do
      heads[s] = y
      y = y + 10 + heading_h + 8

      for i = 2, #section do
        local part = parts[section[i]]
        local is_look = section[i] == "look"

        part.hidden = folded[s] or false
        part.x, part.y = SIDE, is_look and y or y + ROW - 24
        if not folded[s] then y = y + (is_look and part.h + 4 or ROW) end
      end

      y = y + 6
    end

    self_.content_h = y + 10 + top
  end

  local function scroll_to(self_, to)
    top = math.max(0, math.min(math.max(0, (self_.content_h or 0) - self_.h), to))
    self.win.dirty = true
  end

  -- The part that has the keyboard, brought into sight when it changes.
  local function follow_focus(self_)
    for name, part in pairs(parts) do
      if part.focused and part.keyed and self.followed ~= name then
        self.followed = name

        if part.y < 24 or part.y + part.h > self_.h then
          scroll_to(self_, top + part.y - self_.h // 2)
          lay(self_)
        end
      end
    end
  end

  local function triangle(g, x, y, lit)
    for i = 0, 7 do g:fill(x + 6 - (i * 6 + 6) // 8, y + i, 2 * ((i * 6 + 6) // 8), 1, lit) end
  end

  function p:draw(g)
    local recipe = self.owner.edit.recipe
    local low, high = self.owner.low or 0, self.owner.high or 0

    lay(self)
    follow_focus(self)

    g:fill(0, 0, self.w, self.h, theme.window)
    g:fill(0, 0, 1, self.h, theme.line_soft)

    local y = self.hist_y

    g:fill_round(SIDE, y, INNER, HIST_H + 14, GROUND, theme.radius.card)
    g:lent(SIDE + 8, y + 8, HIST_W, HIST_H, LENT_HIST, HIST_W, HIST_H)
    triangle(g, SIDE + 6, y + HIST_H - 1, low > CLIPPED and LOW or BAR)
    triangle(g, SIDE + INNER - 18, y + HIST_H - 1, high > CLIPPED and HIGH or BAR)

    y = y + HIST_H + 14 + 5

    local right = clip_words(high, "Highlights")

    g:text(SIDE + 2, y, clip_words(low, "Shadows"), theme.text_dim, nil, caption)
    g:text(SIDE + INNER - 2 - gfx.measure(right, caption), y, right, theme.text_dim, nil, caption)

    if low <= CLIPPED and high <= CLIPPED then
      local words = "RGB \u{b7} luminance"

      g:text(SIDE + (INNER - gfx.measure(words, caption)) // 2, y, words, theme.text_dim, nil, caption)
    end

    for s, section in ipairs(develop.SECTIONS) do
      local at = heads[s]
      local x = SIDE + 2 + gfx.measure(section[1], "heading") + 8
      local middle = at + 10 + heading_h // 2

      g:fill(SIDE, at, INNER, 1, theme.line_soft)
      g:text(SIDE + 2, at + 10, section[1], theme.text, nil, "heading")

      if folded[s] then g:triangle(x, middle - 4, x + 5, middle, x, middle + 4, theme.text_dim)
      else g:triangle(x, middle - 2, x + 8, middle - 2, x + 4, middle + 3, theme.text_dim) end

      g:text(SIDE + INNER - 2 - gfx.measure("Reset", small), at + 10 + (heading_h - gfx.height(small)) // 2,
             "Reset", theme.accent, nil, small)

      for i = 2, #section do
        local name = section[i]
        local part = parts[name]

        if name == "look" then
          part.selected = recipe.look
        else
          part.value = recipe[name] * VALUES.by_name[name].scale

          if not folded[s] then
            local off = name == "strength" and recipe.look == "None"
            local words = VALUES:format(name, recipe[name])

            g:text(SIDE + 2, part.y - 15, VALUES.by_name[name].label, theme.text_dim, nil, small)
            g:text(SIDE + INNER - 2 - gfx.measure(words, small), part.y - 15, words,
                   off and theme.text_dim or theme.text, nil, small)
          end
        end
      end
    end

    ui.scrollbar(g, self.w, self.h, self.content_h, self.h, top)

    if self.said ~= top then
      self.said = top
      print(("adjustview: Exposure at %d,%d"):format((self.owner.win.origin_x or 0) + self.x + SIDE,
                                                     (self.owner.win.origin_y or 0) + self.y + parts.exposure.y))
    end
  end

  function p:mouse(action, x, y)
    local to = ui.scrollbar_mouse(self, action, x, y, self.w, self.h, self.content_h or 0, self.h, top)

    if to then scroll_to(self, to) return true end

    if action == "release" and self.owner.end_held then
      self.owner.end_held = nil
      self.owner.win.dirty = true
    end

    if action ~= "press" or self.owner.busy or not self.hist_y then return true end

    if y >= self.hist_y + HIST_H - 10 and y < self.hist_y + HIST_H + 14 and x >= SIDE and x < SIDE + INNER then
      self.owner.end_held = x < SIDE + 28 and "low" or x >= SIDE + INNER - 28 and "high" or nil
      self.owner.win.dirty = true
      return true
    end

    for s, section in ipairs(develop.SECTIONS) do
      if y >= heads[s] and y < heads[s] + 10 + heading_h + 6 then
        if x >= SIDE + INNER - 60 then
          self.owner.edit:change(nil, function(e) develop.reset(e.recipe, table.move(section, 2, #section, 1, {})) end)
        else
          folded[s] = not folded[s]
        end

        self.owner.win.dirty = true
      end
    end

    return true
  end

  function p:wheel(n)
    scroll_to(self, top - n * ui.WHEEL_ROWS * 16)
    return true
  end

  p.owner = self
  return p
end

--------------------------------------------------------------------------
-- Together.
--------------------------------------------------------------------------

function adjustview.new(spec)
  local self = setmetatable({ win = spec.win, picture = spec.picture, edit = spec.edit,
                              hist = gfx.surface{ w = HIST_W, h = HIST_H } }, Adjust)

  self.view = make_view(self)
  self.panel = make_panel(self)
  return self
end

function Adjust:place(x, y, w, h)
  local v, p = self.view, self.panel

  v.x, v.y, v.w, v.h = x, y, math.max(2 * MARGIN + 1, w - PANEL_W), math.max(2 * MARGIN + 1, h)
  p.x, p.y, p.w, p.h = x + w - PANEL_W, y, PANEL_W, h
end

function Adjust:key(k, mods)
  if k == 92 and mods == 0 then                                    -- \
    self.before_on = not self.before_on
    self.win.dirty = true
    return true
  end

  return false
end

function Adjust:close()
  free_picture(self)
  free_looks(self)
  ui.lend_picture(LENT_HIST, nil)
  self.hist:free()
  self.win:remove(self.view)
  self.win:remove(self.panel)
end

return adjustview

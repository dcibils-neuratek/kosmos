-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- annotate: marks over a picture - Box, Arrow, Pen and Hide - kept as a
-- list and drawn by gfx (`docs/backlog.md` decision 6). Backlog's Mark
-- sheet is the first user; Screenshot's Mark Up, Mail and Photo Viewer use
-- the same.
--
--   local annotate = use("/Kosmos/Libraries/annotate.lua")
--   local a = annotate.new(picture)
--   a:add{ kind = "box", colour = annotate.COLOURS[1], points = { x0, y0, x1, y1 } }
--   a:undo()
--   local marked = a:flatten()       -- a new surface; the picture is not changed
--
-- Points are in the picture's pixels. A box, an arrow and a hide take two
-- corners or two ends; a pen takes every point it passed.

local A = {}

A.KINDS = { "box", "arrow", "pen", "hide" }
A.COLOURS = { 0xffff3b30, 0xffffcc00, 0xff34c759, 0xff2a62d6 }

-- The rectangle two corners span, as x, y, w, h.
function A.rect(x0, y0, x1, y1)
  return math.min(x0, x1), math.min(y0, y1), math.abs(x1 - x0), math.abs(y1 - y0)
end

-- A stroke's width for a picture of this size: 4 on a 1080-line screen.
function A.width_for(w, h)
  return math.max(3, math.floor(math.min(w, h) / 270 + 0.5))
end

-- The two ends of an arrow's head at x1, y1, each `len` back along the
-- shaft and 30 degrees off it. Nil when the arrow has no length.
function A.head(x0, y0, x1, y1, len)
  local dx, dy = x1 - x0, y1 - y0
  local d = math.sqrt(dx * dx + dy * dy)

  if d < 1 then return nil end

  local ux, uy = dx / d, dy / d
  local c, s = math.cos(math.pi / 6), math.sin(math.pi / 6)
  local ax, ay = -(ux * c - uy * s) * len, -(uy * c + ux * s) * len
  local bx, by = -(ux * c + uy * s) * len, -(uy * c - ux * s) * len

  return x1 + ax, y1 + ay, x1 + bx, y1 + by
end

-- A pen's points with those closer than `gap` to the one before left out.
function A.thin(points, gap)
  local out = { points[1], points[2] }

  for i = 3, #points - 1, 2 do
    local dx, dy = points[i] - out[#out - 1], points[i + 1] - out[#out]

    if dx * dx + dy * dy >= gap * gap then
      out[#out + 1], out[#out + 2] = points[i], points[i + 1]
    end
  end

  return out
end

-- Draws one mark onto `dst`, a surface the picture's size.
function A.draw_mark(dst, m, width)
  local p = m.points

  if m.kind == "box" then
    local x, y, w, h = A.rect(p[1], p[2], p[3], p[4])

    dst:polyline({ x, y, x + w, y, x + w, y + h, x, y + h, x, y }, width, m.colour)
  elseif m.kind == "arrow" then
    local ax, ay, bx, by = A.head(p[1], p[2], p[3], p[4], width * 5)

    if ax then
      dst:polyline({ p[1], p[2], p[3], p[4] }, width, m.colour)
      dst:polyline({ ax, ay, p[3], p[4], bx, by }, width, m.colour)
    end
  elseif m.kind == "pen" then
    if #p >= 4 then dst:polyline(p, width, m.colour) end
  elseif m.kind == "hide" then
    local x, y, w, h = A.rect(p[1], p[2], p[3], p[4])
    local pw, ph = dst:size()

    x, y = math.max(0, math.floor(x)), math.max(0, math.floor(y))
    w, h = math.min(math.floor(w), pw - x), math.min(math.floor(h), ph - y)

    if w > 1 and h > 1 then
      local part = dst:view(x, y, w, h)

      part:blur(part, math.max(4, math.min(w, h) // 3), 3)
    end
  end
end

local methods = {}
methods.__index = methods

-- A mark more, drawn last.
function methods:add(mark)
  self.marks[#self.marks + 1] = mark
end

-- The last mark taken away. False when there is none.
function methods:undo()
  if #self.marks == 0 then return false end

  table.remove(self.marks)
  return true
end

-- A new surface: the picture with every mark drawn over it in order.
function methods:flatten()
  local w, h = self.picture:size()
  local out = gfx.surface{ w = w, h = h }
  local width = A.width_for(w, h)

  out:blit(self.picture, 0, 0, w, h, 0, 0)

  for _, m in ipairs(self.marks) do A.draw_mark(out, m, width) end

  return out
end

function A.new(picture)
  return setmetatable({ picture = picture, marks = {} }, methods)
end

--
-- **The sheet** (`docs/backlog.html`, Mark the Picture): Box, Arrow, Pen
-- and Hide, four colours, Undo, the picture large, Cancel and Done.
--
--   local s = annotate.sheet{ win = win, picture = surface, say = print,
--                             on_done = function(marked) end, on_cancel = function() end }
--   win:add(s)       -- and `s:key(c)` from the window's keys
--
-- A mark is drawn while the pointer drags, onto a copy the sheet's size;
-- each mark kept is flattened at the picture's size once.
--
function A.sheet(spec)
  local ui = use("/Kosmos/Libraries/ui.lua")
  local theme = ui.theme
  local say = spec.say or print
  local a = A.new(spec.picture)
  local pw, ph = spec.picture:size()
  local SW, BOX_W, BOX_H, TOP = 860, 816, 400, 52
  local k = math.min(BOX_W / pw, BOX_H / ph)
  local dw, dh = math.max(1, math.floor(pw * k)), math.max(1, math.floor(ph * k))
  local s = ui.sheet{ title = "Mark the Picture", w = SW }
  local kinds = ui.segments{ x = 18, y = TOP, items = { "Box", "Arrow", "Pen", "Hide" },
                             icons = { "markbox", "markarrow", "markpen", "markhide" }, on = 1 }
  local colour = 1
  local discs = ui.view{ x = 18 + kinds.w + 16, y = TOP, w = #A.COLOURS * 26, h = kinds.h }
  local undo = ui.iconbutton{ icon = "undo", name = "Undo", x = SW - 18 - 26, y = TOP + (kinds.h - 26) // 2 }
  local pic = ui.view{ x = (SW - BOX_W) // 2, y = TOP + kinds.h + 12, w = BOX_W, h = BOX_H }
  local ox, oy = (BOX_W - dw) // 2, (BOX_H - dh) // 2
  local base, preview = nil, gfx.surface{ w = dw, h = dh }
  local pending, told = nil, false
  local LENT = "annotate-preview"

  -- The marks kept, flattened; the preview from them and the one being drawn.
  local function show()
    preview:stretch(base, 0, 0, pw, ph, 0, 0, dw, dh, nil, true)

    if pending then
      local scaled = { kind = pending.kind, colour = pending.colour, points = {} }

      for i, v in ipairs(pending.points) do scaled.points[i] = v * k end
      A.draw_mark(preview, scaled, math.max(2, A.width_for(pw, ph) * k))
    end

    ui.lend_picture(LENT, preview)
    spec.win.dirty = true
  end

  local function kept()
    if base then base:free() end
    base = a:flatten()
    show()
  end

  function discs:draw(g)
    for i, c in ipairs(A.COLOURS) do
      local x, y = (i - 1) * 26 + 3, (self.h - 20) // 2

      if i == colour then
        g:fill_round(x - 3, y - 3, 26, 26, theme.accent, 26 // 2)
        g:fill_round(x - 1, y - 1, 22, 22, theme.window, 22 // 2)
      end

      g:fill_round(x, y, 20, 20, c, 20 // 2)
    end
  end

  function discs:mouse(action, x)
    if action == "press" then
      local i = math.floor(x / 26) + 1

      if A.COLOURS[i] then
        colour = i
        spec.win.dirty = true
        say(("annotate: colour %d"):format(i))
      end
    end

    return true
  end

  function pic:draw(g)
    g:fill_round(0, 0, self.w, self.h, theme.sunken, theme.radius.control)
    g:lent(ox, oy, dw, dh, LENT, dw, dh)

    if not told then
      told = true

      local px, py = s.panel.x + self.x + ox, s.panel.y + self.y + oy
      local at = {}

      for i, name in ipairs{ "Box", "Arrow", "Pen", "Hide" } do
        local sx, sw_ = kinds:segment(i)
        at[#at + 1] = ("%s %d,%d"):format(name, s.panel.x + kinds.x + sx + sw_ // 2, s.panel.y + kinds.y + kinds.h // 2)
      end

      for i = 1, #A.COLOURS do
        at[#at + 1] = ("colour%d %d,%d"):format(i, s.panel.x + discs.x + (i - 1) * 26 + 13, s.panel.y + discs.y + discs.h // 2)
      end

      at[#at + 1] = ("Undo %d,%d"):format(s.panel.x + undo.x + 13, s.panel.y + undo.y + 13)

      for _, b in ipairs(s.panel.children or {}) do
        if b.text == "Done" or b.text == "Cancel" then
          at[#at + 1] = ("%s %d,%d"):format(b.text, s.panel.x + b.x + b.w // 2, s.panel.y + b.y + b.h // 2)
        end
      end

      say(("annotate: sheet open, the picture at %d,%d %dx%d of %dx%d; %s"):format(px, py, dw, dh, pw, ph,
          table.concat(at, ", ")))
    end
  end

  local function at_picture(x, y)
    return math.max(0, math.min(pw, (x - ox) / k)), math.max(0, math.min(ph, (y - oy) / k))
  end

  function pic:mouse(action, x, y)
    local px, py = at_picture(x, y)

    if action == "press" then
      pending = { kind = A.KINDS[kinds.on], colour = A.COLOURS[colour], points = { px, py, px, py } }
    elseif pending and action == "move" then
      if pending.kind == "pen" then
        local p = pending.points
        p[#p + 1], p[#p + 2] = px, py
      else
        pending.points[3], pending.points[4] = px, py
      end
      show()
    elseif pending and action == "release" then
      local p = pending.points
      local big = math.abs(p[#p - 1] - p[1]) + math.abs(p[#p] - p[2]) >= 3

      if pending.kind == "pen" then pending.points = A.thin(p, 2) end
      if big then
        a:add(pending)
        say(("annotate: %s %d marks"):format(pending.kind, #a.marks))
      end
      pending = nil
      kept()
    end

    return true
  end

  undo.on_click = function()
    if a:undo() then
      say(("annotate: undone, %d marks"):format(#a.marks))
      kept()
    end
  end

  kinds.on_change = function(_, i) say("annotate: " .. A.KINDS[i]) end

  for _, v in ipairs{ kinds, discs, undo, pic } do s:put(v) end

  s:top(pic.y + BOX_H + 4)

  local function finish(done)
    local marked = done and a:flatten() or nil

    ui.lend_picture(LENT, nil)
    preview:free()
    if base then base:free() end

    if done then spec.on_done(marked, #a.marks) else spec.on_cancel() end
  end

  s:foot{ { "Done", function() finish(true) end, true }, { "Cancel", function() finish(false) end } }

  -- Escape cancels; Control-Z takes the last mark away.
  function s:key(c)
    if c == 27 then finish(false) return true end
    if c == 26 then undo.on_click() return true end
    return false
  end

  s.marks = a.marks
  kept()
  return s
end

return A

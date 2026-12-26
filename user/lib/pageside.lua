-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The sidebar beside a document's pages: the pages drawn small, or its
-- headings.
--
--   local side = pageside.new{
--     ui = ui, pk = pk, desk = desk,
--     headings = function() return list, current end,   -- outline.of, outline.at
--     go = function(i) ... end,                         -- to heading i
--     move = function(i, before) ... end,               -- section i, dragged
--     choose = function(kind) ... end,                  -- the switch pressed
--     draw = function() ... end,                        -- a frame
--   }
--
--   side.shown                    nil, "pages" or "outline"
--   side:draw(s, y, h, page)      `page` is the one with the caret
--   side:press(x, y)  side:drag(x, y)  side:release(x, y)
--   side:wheel(n)
--   side:show(kind)               opens it on one, or closes it with nil

local pageside = {}

pageside.W = 190

local TOP = 48                    -- the switch, and the room round it
local ROW = 28
local PAD = 10
local STEP = 14                   -- a level's indent
local KINDS = { "pages", "outline" }

function pageside.new(o)
  local pk, theme, desk, ui = o.pk, o.ui.theme, o.desk, o.ui

  local side = {
    shown = nil,
    top = { pages = 0, outline = 0 },
    segs = { items = { { text = "Pages" }, { text = "Outline" } } },
  }

  local at = { y = 0, h = 0 }     -- where it was last drawn
  local tall = 0                  -- how tall what it lists is
  local held = nil                -- a heading pressed: { i, y, to }
  local seen = nil                -- the heading or page it last scrolled to

  local function rows_top() return at.y + TOP - side.top.outline end

  local function clamp()
    local kind = side.shown
    side.top[kind] = math.max(0, math.min(side.top[kind], tall - (at.h - TOP)))
  end

  -- Scrolls until `y` to `y + h`, measured in the list, can be seen.
  local function reveal(y, h)
    local kind = side.shown
    local room = at.h - TOP

    if y < side.top[kind] then
      side.top[kind] = y
    elseif y + h > side.top[kind] + room then
      side.top[kind] = y + h - room
    end
  end

  local function draw_outline(s)
    local list, current = o.headings()

    tall = #list * ROW + PAD

    if current ~= seen and not held then
      seen = current
      if current then reveal((current - 1) * ROW, ROW) end
    end

    clamp()

    if #list == 0 then
      pk.empty(s, 0, at.y + TOP, pageside.W - 1, at.h - TOP,
               { "No headings", "Give a line a Heading style", "to see it here." })
    end

    local y0 = rows_top()

    for i, h in ipairs(list) do
      local y = y0 + (i - 1) * ROW

      if y + ROW > at.y + TOP and y < at.y + at.h then
        local x = PAD + 8 + (h.level - 1) * STEP

        if i == current or held and held.i == i then
          s:fill_round(PAD, y, pageside.W - 2 * PAD, ROW - 2, theme.raised, theme.radius.control)
        end

        s:text(x, y + (ROW - 2 - gfx.height("ui")) // 2, ui.fitted(h.text, pageside.W - PAD - 8 - x),
               (h.level == 1 or i == current) and theme.text or theme.text_dim, nil, "ui")
      end
    end

    if held and held.to then
      s:fill(PAD, y0 + (held.to - 1) * ROW - 2, pageside.W - 2 * PAD, 2, theme.accent)
    end
  end

  function side:draw(s, y, h, page)
    at.y, at.h = y, h

    s:fill(0, y, pageside.W, h, theme.window)

    if self.shown == "outline" then
      draw_outline(s)
    else
      tall = desk:thumbs_height()

      if page ~= seen then
        seen = page
        reveal(desk:thumb_place(page))
      end

      clamp()
      desk:thumbs(s, 0, y + TOP, pageside.W, h - TOP, page, self.top.pages)
    end

    -- Over what scrolls under it.
    s:fill(0, y, pageside.W, TOP, theme.window)
    s:fill(pageside.W - 1, y, 1, h, theme.line_soft)

    local b = self.segs
    b.x, b.y, b.w = PAD, y + PAD, pageside.W - 2 * PAD
    b.chosen = self.shown == "outline" and 2 or 1
    pk.segments(s, b)
  end

  -- Shows "pages" or "outline", or nil to hide it.
  function side:show(kind)
    self.shown, held, seen = kind, nil, nil
  end

  function side:press(x, y)
    local i = pk.segment_at(self.segs, x, y)

    if i then
      if self.shown ~= KINDS[i] then o.choose(KINDS[i]) end
      return
    end

    if y < at.y + TOP then return end

    if self.shown == "pages" then
      local page = desk:thumb_at(x, y)
      if page then desk:show(page) o.draw() end
      return
    end

    local n = (y - rows_top()) // ROW + 1

    if (o.headings())[n] then
      held = { i = n, y = y }
      o.go(n)
    end
  end

  -- A heading dragged: the gap its section would go to.
  function side:drag(_, y)
    if not held or not held.to and math.abs(y - held.y) < 5 then return end

    local count = #(o.headings())
    local to = math.max(1, math.min(count + 1, (y - rows_top() + ROW // 2) // ROW + 1))

    if to ~= held.to then
      held.to = to
      o.draw()
    end
  end

  function side:release()
    local h = held
    held = nil

    if h and h.to then
      o.move(h.i, h.to)
      o.draw()
    end

    return h ~= nil
  end

  function side:wheel(n)
    self.top[self.shown] = self.top[self.shown] - n * 3 * 20
    clamp()
    o.draw()
  end

  -- Where heading `i` is drawn, for a suite's pointer.
  function side:row_at(i) return PAD + 30, rows_top() + (i - 1) * ROW + ROW // 2 end

  return side
end

return pageside

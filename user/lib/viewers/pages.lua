-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/pages: pages one under another, for the viewers of documents that
-- have them (`pdf.lua`, `word.lua`).
--
--   return pages.new(view, path, named, place, {
--     n = 3, width = 612, height = 792,      -- how many, and one's size in points
--     paint = function(i, surface, scale) end,
--     words = words,                         -- optional, see below
--     close = function() end })
--
-- A page is drawn into a surface when it comes into view, and the surface
-- is lent to the painter by name. The four nearest are kept. Every page is
-- taken at one size. Fitted, a page is as wide as the view has room for;
-- zoomed, it is drawn again at that scale.
--
-- `words` finds and selects the words on the pages. Places and boxes are in
-- points from a page's top left; a box is `{ x, y, w, h }`.
--
--   words:look(i, needle)         the matches on page i, in order
--   words:boxes(i, match)         where a match is
--   words:press(i, x, y, n)       the nth press in a row; true when on words
--   words:drag(i, x, y)           the selection's other end
--   words:marks(i)                the selection's boxes on page i
--   words:edit(kind, i)           "copy" or "selectall"
--   words:can_copy()              whether anything is selected
--   words:clear()                 nothing selected
--   words.any                     whether any page looked at has words

local ui = use("/Kosmos/Libraries/ui.lua")
local theme = ui.theme

local GAP, KEEP = 14, 4
local MOST = 3                  -- the largest scale: a page is a surface
local HIT, HIT_NOW = 0x55ffc400, 0x99ff8c00
local HZ = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000
local TURN = HZ // 125          -- how long one turn of finding may take

local pages = {}

function pages.new(view, path, named, place, spec)
  local n, pw, ph = spec.n, spec.width, spec.height
  local made, top, left = {}, 0, 0
  local w, h, scale
  local fit = true
  local words = spec.words
  local from = nil              -- a drag: where it began, and `top` and `left` then
  local selecting = false       -- a drag that selects
  local last = nil              -- the press before, for double clicks
  local found = nil             -- `{ needle, by, page, left, total, at }`
  local o = { facts = { n == 1 and "1 page" or (n .. " pages") } }

  local function give_back(i)
    ui.lend_picture(named .. i, nil)
    made[i]:free()
    made[i] = nil
  end

  local function hold()
    top = math.max(0, math.min(math.max(0, n * (h + GAP) + GAP - view.h), top))
    left = math.max(0, math.min(math.max(0, w + 2 * GAP - view.w), left))
  end

  -- The pages at a scale, or fitted, with what is at the top kept there.
  local function lay(to)
    local was = h and top / (h + GAP) or 0

    fit = to == nil
    w = fit and math.max(120, math.min(view.w - 48, 760)) or math.floor(pw * to + 0.5)
    scale = w / pw
    h = math.floor(ph * scale + 0.5)

    for i in pairs(made) do give_back(i) end

    top = math.floor(was * (h + GAP) + 0.5)
    left = math.max(0, (w - view.w) // 2)
    hold()
  end

  lay()

  if place then
    top = (math.max(1, math.min(n, math.floor(place))) - 1) * (h + GAP)
    hold()
  end

  -- Page `i` drawn if it is not, and the farthest of the rest given back.
  local function page(i)
    if made[i] then return true end

    local got, surface = pcall(gfx.surface, { w = w, h = h })

    if not got or not surface then return false end

    local drawn, why = pcall(spec.paint, i, surface, scale)

    if not drawn then
      print(("preview: page %d of %s not drawn: %s"):format(i, tostring(path), tostring(why)))
    end

    made[i] = surface
    ui.lend_picture(named .. i, surface)

    local count, far, far_d = 0, nil, -1

    for j in pairs(made) do
      count = count + 1
      if math.abs(j - i) > far_d then far, far_d = j, math.abs(j - i) end
    end

    if count > KEEP and far then give_back(far) end
    return true
  end

  -- The page at the top of the view, and how many there are.
  function o:page_shown() return math.min(n, top // (h + GAP) + 1), n end

  function o:place() return (self:page_shown()) end

  function o:scroll(by)
    top = top + by
    hold()
    if view.on_page then view.on_page(self:page_shown()) end
    return true
  end

  function o:wheel(turns) return self:scroll(-turns * 60) end
  function o:zoom() return scale, fit end

  function o:zoom_to(to)
    lay(to and math.min(MOST, to))
    if view.on_page then view.on_page(self:page_shown()) end
  end

  function o:resized() if fit then lay() else hold() end end

  local function page_x() return w + 2 * GAP > view.w and GAP - left or (view.w - w) // 2 end

  -- The page under a point of the view, and the point on it.
  local function under(x, y)
    local i = math.max(1, math.min(n, (top + y - GAP) // (h + GAP) + 1))

    return i, (x - page_x()) / scale, (top + y - GAP - (i - 1) * (h + GAP)) / scale
  end

  -- A press on words selects them, when the view is one that copies.
  local function press_words(x, y)
    if not (words and view.selects) then return false end

    local now = sys.ticks()
    local again = last and now - last.at <= ui.double_click_ticks()
                  and math.abs(x - last.x) + math.abs(y - last.y) < 8

    last = { at = now, x = x, y = y, n = again and last.n + 1 or 1 }

    local i, px, py = under(x, y)

    if words:press(i, px, py, last.n) then return true end
    words:clear()
    return false
  end

  local function drag_words(x, y)
    if y < 0 or y > view.h then
      top = top + (y < 0 and y or y - view.h)
      hold()
    end

    words:drag(under(x, y))
  end

  function o:mouse(action, x, y)
    if action == "press" then
      selecting = press_words(x, y)
      from = not selecting and { x, y, top, left } or nil
    elseif action == "move" and selecting then
      drag_words(x, y)
    elseif action == "move" and from then
      top, left = from[3] - (y - from[2]), from[4] - (x - from[1])
      hold()
    elseif action == "release" then
      from, selecting = nil, false
    end

    return true
  end

  if words then
    function o:edit(kind) return words:edit(kind, (self:page_shown())) end

    function o:can_edit(kind)
      return kind == "selectall" or kind == "copy" and words:can_copy()
    end

    -- The current match brought into view.
    local function show()
      local box = words:boxes(found.at.page, found.by[found.at.page][found.at.k])[1]

      if not box then return end

      local x, y = box.x * scale, GAP + (found.at.page - 1) * (h + GAP) + box.y * scale

      if y < top + 20 or y + box.h * scale > top + view.h - 20 then top = y - view.h // 3 end
      if x < left or x + box.w * scale > left + view.w - GAP then left = x - view.w // 3 end
      top, left = math.floor(top), math.floor(left)
      hold()
      if view.on_page then view.on_page(o:page_shown()) end
    end

    -- Looks at pages until the turn is over. True while some are left.
    local function look()
      local started = sys.ticks()

      while found.left > 0 and sys.ticks() - started < TURN do
        local i = found.page
        local here = words:look(i, found.needle)

        found.by[i], found.total = here, found.total + #here
        found.page, found.left = i % n + 1, found.left - 1

        if #here > 0 and not found.at then
          found.at = { page = i, k = 1 }
          show()
        end
      end

      return found.left > 0
    end

    -- Finds `needle` from the page in view, or stops finding for nil.
    function o:find(needle)
      found = needle and needle ~= "" and { needle = needle:lower(), by = {}, total = 0, left = n,
                                            page = (self:page_shown()) } or nil
      if found then look() end
    end

    -- The match after the current one, or before it, round the document.
    function o:step_match(by)
      if not (found and found.at) then return end

      local at = found.at

      at.k = at.k + by

      while not (found.by[at.page] and found.by[at.page][at.k]) do
        at.page = (at.page - 1 + by) % n + 1
        at.k = by > 0 and 1 or #(found.by[at.page] or {})
      end

      show()
    end

    -- Which match is current, how many there are, whether all are found, and
    -- whether the document has words at all: a scan has none.
    function o:matches()
      if not found then return 0, 0, true, true end

      local index = found.at and found.at.k or 0

      for i, here in pairs(found.by) do
        if found.at and i < found.at.page then index = index + #here end
      end

      return index, found.total, found.left == 0, words.any
    end

    function o:busy() return found ~= nil and found.left > 0 end
    function o:tick() return self:busy() and look() end
  end

  -- What was found on page `i`, and what is selected, over it at `x`, `y`.
  local function draw_marks(g, i, x, y)
    local function wash(boxes, colour)
      for _, b in ipairs(boxes) do
        g:wash(math.floor(x + b.x * scale), math.floor(y + b.y * scale),
               math.max(1, math.ceil(b.w * scale)), math.ceil(b.h * scale), colour)
      end
    end

    for k, m in ipairs(found and found.by[i] or {}) do
      wash(words:boxes(i, m), found.at.page == i and found.at.k == k and HIT_NOW or HIT)
    end

    wash(words:marks(i), 0x50000000 | (theme.accent & 0xffffff))
  end

  function o:draw(g)
    local x = page_x()

    for i = top // (h + GAP) + 1, n do
      local y = GAP + (i - 1) * (h + GAP) - top

      if y >= view.h then break end
      if page(i) then g:lent(x, y, w, h, named .. i, w, h) end
      if words then draw_marks(g, i, x, y) end
    end

    local badge = ("%d / %d"):format(self:page_shown())
    local bw = gfx.measure(badge) + 16

    g:fill_round(view.w - bw - 12, 10, bw, gfx.font.h + 6, theme.raised, theme.radius.control)
    g:text(view.w - bw - 4, 13, badge, theme.text)
  end

  function o:close()
    for i in pairs(made) do give_back(i) end
    if spec.close then spec.close() end
  end

  return o
end

return pages

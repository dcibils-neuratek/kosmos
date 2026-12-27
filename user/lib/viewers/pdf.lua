-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/pdf: a PDF's pages one under another, for `preview.lua`.
--
-- A page is drawn into a surface when it comes into view, and the surface
-- is lent to the painter by name. The four nearest are kept. Every page is
-- taken at the first one's size. Fitted, a page is as wide as the view has
-- room for; zoomed, it is drawn again at that scale.

local ui = use("/Kosmos/Libraries/ui.lua")
local pdf = use("/Kosmos/Libraries/pdf.lua")
local theme = ui.theme

local PAPER, INK = 0xfff4f1ea, 0xff101418     -- the PDF viewer's
local GAP, KEEP = 14, 4
local MOST = 3                  -- the largest scale: a page is a surface

local viewer = {}

function viewer.open(view, path, named, place)
  local ok, opened = pcall(pdf.open, path)

  if not ok or not opened or #opened.pages == 0 then
    return nil, "it would not open: " .. (ok and "no pages" or tostring(opened))
  end

  local box = opened:resolve(opened:page(1).MediaBox) or { 0, 0, 612, 792 }
  local pw = (box[3] or 612) - (box[1] or 0)
  local ph = (box[4] or 792) - (box[2] or 0)
  local n, made, top, left = #opened.pages, {}, 0, 0
  local w, h, scale
  local fit = true
  local from = nil              -- a drag: where it began, and `top` and `left` then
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

    surface:fill(0, 0, w, h, PAPER)

    local drawn, why = pcall(pdf.render, opened, opened:page(i), surface, scale, INK)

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

  function o:mouse(action, x, y)
    if action == "press" then
      from = { x, y, top, left }
    elseif action == "move" and from then
      top, left = from[3] - (y - from[2]), from[4] - (x - from[1])
      hold()
    elseif action == "release" then
      from = nil
    end

    return true
  end

  function o:draw(g)
    local x = w + 2 * GAP > view.w and GAP - left or (view.w - w) // 2

    for i = top // (h + GAP) + 1, n do
      local y = GAP + (i - 1) * (h + GAP) - top

      if y >= view.h then break end
      if page(i) then g:lent(x, y, w, h, named .. i, w, h) end
    end

    local badge = ("%d / %d"):format(self:page_shown())
    local bw = gfx.measure(badge) + 16

    g:fill_round(view.w - bw - 12, 10, bw, gfx.font.h + 6, theme.raised, theme.radius.control)
    g:text(view.w - bw - 4, 13, badge, theme.text)
  end

  function o:close()
    for i in pairs(made) do give_back(i) end
    if opened.source and opened.source.close then opened.source.close() end
  end

  return o
end

return viewer

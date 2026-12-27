-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/pdf: a PDF's pages one under another, for `preview.lua`.
--
-- A page is drawn into a surface when it comes into view, and the surface
-- is lent to the painter by name. The four nearest are kept. Every page is
-- taken at the first one's size.

local ui = use("/Kosmos/Libraries/ui.lua")
local pdf = use("/Kosmos/Libraries/pdf.lua")
local theme = ui.theme

local PAPER, INK = 0xfff4f1ea, 0xff101418     -- the PDF viewer's
local GAP, KEEP = 14, 4

local viewer = {}

function viewer.open(view, path, named)
  local ok, opened = pcall(pdf.open, path)

  if not ok or not opened or #opened.pages == 0 then
    return nil, "it would not open: " .. (ok and "no pages" or tostring(opened))
  end

  local box = opened:resolve(opened:page(1).MediaBox) or { 0, 0, 612, 792 }
  local pw = (box[3] or 612) - (box[1] or 0)
  local ph = (box[4] or 792) - (box[2] or 0)
  local w = math.max(120, math.min(view.w - 48, 760))
  local scale = w / pw
  local h = math.floor(ph * scale + 0.5)
  local n, made, top = #opened.pages, {}, 0
  local o = { facts = { n == 1 and "1 page" or (n .. " pages") } }

  local function give_back(i)
    ui.lend_picture(named .. i, nil)
    made[i]:free()
    made[i] = nil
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

  function o:wheel(turns)
    local most = math.max(0, n * (h + GAP) + GAP - view.h)

    top = math.max(0, math.min(most, top - turns * 60))
    if view.on_page then view.on_page(self:page_shown()) end
    return true
  end

  function o:draw(g)
    local x = (view.w - w) // 2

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

-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/pdf: a PDF's pages, for `preview.lua`. Every page is taken at the
-- first one's size.

local pdf   = use("/Kosmos/Libraries/pdf.lua")
local pages = use("/Kosmos/Libraries/viewers/pages.lua")

local PAPER, INK = 0xfff4f1ea, 0xff101418     -- the PDF viewer's

local viewer = {}

function viewer.open(view, path, named, place)
  local ok, opened = pcall(pdf.open, path)

  if not ok or not opened or #opened.pages == 0 then
    return nil, "it would not open: " .. (ok and "no pages" or tostring(opened))
  end

  local box = opened:resolve(opened:page(1).MediaBox) or { 0, 0, 612, 792 }

  return pages.new(view, path, named, place, {
    n = #opened.pages,
    width = (box[3] or 612) - (box[1] or 0),
    height = (box[4] or 792) - (box[2] or 0),
    paint = function(i, surface, scale)
      local w, h = surface:size()

      surface:fill(0, 0, w, h, PAPER)
      pdf.render(opened, opened:page(i), surface, scale, INK)
    end,
    close = function()
      if opened.source and opened.source.close then opened.source.close() end
    end,
  })
end

return viewer

-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/word: a Word document's pages, for `preview.lua`. The document is
-- read, set and drawn by the libraries Kosmos Write uses, so its pages here
-- are its pages there.

local docxread = use("/Kosmos/Libraries/docxread.lua")
local faces    = use("/Kosmos/Libraries/faces.lua")
local hyphen   = use("/Kosmos/Libraries/hyphen.lua")
local pagedraw = use("/Kosmos/Libraries/pagedraw.lua")
local pages    = use("/Kosmos/Libraries/viewers/pages.lua")
local pageset  = use("/Kosmos/Libraries/pageset.lua")

local PAPER = 0xffffffff

local viewer = {}

function viewer.open(view, path, named, place)
  local ok, doc, held, note = pcall(docxread.open, path)

  if not ok or not doc then
    return nil, "it would not open: " .. tostring(ok and held or doc)
  end

  if note and note ~= "" then print("preview: " .. path .. ": " .. note) end

  local measure = faces.measure(faces.catalogue(gfx.typefaces()), gfx.typeface)
  local surfaces = {}           -- a picture's name -> its surface, or false

  local function picture(name)
    if surfaces[name] == nil then
      local bytes = held[name]
      local read = bytes and (bytes:sub(1, 2) == "\xff\xd8" and gfx.jpeg or gfx.png)
      local got, surface = pcall(read or error, bytes)

      surfaces[name] = got and surface or false
    end

    return surfaces[name] or nil
  end

  local drawer = pagedraw.new(measure, picture)
  local set = pageset.set(doc, measure, pageset.cache(),
                          { hyphenate = doc.hyphenation and hyphen.language(doc.language) or nil })
  local first = set.pages[1]

  return pages.new(view, path, named, place, {
    n = #set.pages, width = first.width_pt, height = first.height_pt,
    paint = function(i, surface, scale)
      drawer:page(set, set.pages[i], surface, scale, 0, 0, PAPER)
    end,
    close = function()
      for _, surface in pairs(surfaces) do
        if surface then surface:free() end
      end
    end,
  })
end

return viewer

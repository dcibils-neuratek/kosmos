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
local textedit = use("/Kosmos/Libraries/textedit.lua")

local PAPER = 0xffffffff

local viewer = {}

-- The words of a document, for `pages.lua`: Kosmos Write's caret, selection
-- and find, with nothing typed.
local function words_of(doc, set, measure)
  local ed = textedit.new{ doc = doc, by_name = {}, measure = measure, set = function() return set end }
  local words = { any = true }
  local needle, matches = nil, nil      -- a paragraph's or a cell's -> its matches

  local function key(p) return ("%d/%s/%s"):format(p.para, tostring(p.row), tostring(p.col)) end

  -- A selection's boxes by page.
  local function boxes(a, b)
    local by = {}

    for _, r in ipairs(pageset.selection(set, measure, a, b)) do
      by[r.page] = by[r.page] or {}
      table.insert(by[r.page], { x = r.x_pt, y = r.y_pt, w = r.w_pt, h = r.h_pt })
    end

    return by
  end

  -- The lines of a page that hold the document's text, its cells' among them.
  local function lines_of(page)
    local out = {}

    for _, line in ipairs(page.lines) do
      if line.cells and not line.repeated then
        for _, cell in ipairs(line.cells) do table.move(cell.lines, 1, #cell.lines, #out + 1, out) end
      elseif not line.cells and not line.drawn then
        out[#out + 1] = line
      end
    end

    return out
  end

  local function end_of(line)
    local to = line.from

    for _, p in ipairs(line.pieces) do
      if not p.soft then to = p.at + (p.bytes or #p.text) end
    end

    return to
  end

  function words:look(i, wanted)
    if wanted ~= needle then
      needle, matches = wanted, {}

      for _, m in ipairs(ed:find(wanted)) do
        local k = key(m.from)

        matches[k] = matches[k] or {}
        table.insert(matches[k], m)
      end
    end

    local out = {}

    for _, line in ipairs(lines_of(set.pages[i])) do
      local to = end_of(line)

      for _, m in ipairs(matches[key(line)] or {}) do
        if m.from.at >= line.from and m.from.at < to then out[#out + 1] = m end
      end
    end

    return out
  end

  function words:boxes(i, m)
    m.boxes = m.boxes or boxes(m.from, m.to)
    return m.boxes[i] or {}
  end

  function words:press(i, x, y, n)
    local place = pageset.hit(set, measure, i, x, y)
    local at = place and pageset.locate(set, measure, place)

    if not at then return false end

    local left, top = at.line.x_pt + set.pages[i].shift_pt, at.baseline_pt - at.ascent_pt

    if y < top - 4 or y > top + at.height_pt + 4 or x < left - 8
       or x > left + at.line.width_pt + 8 then
      return false
    end

    ed:press(place, n)
    self.selected = nil
    return true
  end

  function words:drag(i, x, y)
    local place = pageset.hit(set, measure, i, x, y)

    if place then ed:drag(place) end
    self.selected = nil
  end

  function words:clear() ed.anchor, self.selected = nil, nil end
  function words:can_copy() return ed:selected() and true or false end

  function words:marks(i)
    if not ed:selected() then return {} end

    self.selected = self.selected or boxes(ed.anchor, ed.caret)
    return self.selected[i] or {}
  end

  function words:edit(kind)
    if kind ~= "copy" and kind ~= "selectall" then return false end

    self.selected = nil
    return ed:edit(kind)
  end

  return words
end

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
    words = words_of(doc, set, measure),
    close = function()
      for _, surface in pairs(surfaces) do
        if surface then surface:free() end
      end
    end,
  })
end

return viewer

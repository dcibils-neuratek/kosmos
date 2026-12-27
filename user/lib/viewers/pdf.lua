-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- viewers/pdf: a PDF's pages, for `preview.lua`. Every page is taken at the
-- first one's size.

local pdf     = use("/Kosmos/Libraries/pdf.lua")
local pages   = use("/Kosmos/Libraries/viewers/pages.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")

local PAPER, INK = 0xfff4f1ea, 0xff101418     -- the PDF viewer's

local WORD = "[%w_\128-\255]"

local viewer = {}

-- The words of a PDF, for `pages.lua`. A place is a page and a byte of its
-- text, and a page's text is read when it is first asked for.
local function words_of(opened)
  local texts = {}
  local anchor, caret           -- the selection's two ends
  local words = {}

  local function text_of(i)
    if not texts[i] then
      local ok, t = pcall(pdf.text, opened, opened:page(i))

      t = ok and t or { text = "", runs = {} }
      t.lower = t.text:lower():gsub("\n", " ")
      words.any = words.any or t.text ~= ""
      texts[i] = t
    end

    return texts[i]
  end

  -- The byte nearest a point, and whether the point is on that run.
  local function byte_at(i, x, y)
    local best, least

    for _, r in ipairs(text_of(i).runs) do
      local dy = math.max(r.y - y, y - (r.y + r.size * 1.25), 0)
      local dx = math.max(r.x - x, x - (r.x + r.w), 0)
      local far = dy * 1000 + dx

      if not least or far < least then best, least = r, far end
    end

    if not best then return 1, false end

    local at, gap = 0, math.huge

    for k = 1, #best.edges, 2 do
      local d = math.abs(best.edges[k + 1] - (x - best.x))

      if d < gap then at, gap = best.edges[k], d end
    end

    return best.from + at, least <= best.size
  end

  local function ends()
    if not anchor then return nil end

    if caret.page < anchor.page or caret.page == anchor.page and caret.at < anchor.at then
      return caret, anchor
    end

    return anchor, caret
  end

  -- The selected bytes of page `i`, or nil.
  local function range(i)
    local a, b = ends()

    if not a or i < a.page or i > b.page then return nil end

    local from = i == a.page and a.at or 1
    local to = i == b.page and b.at - 1 or #text_of(i).text

    if to >= from then return from, to end
  end

  function words:look(i, needle)
    local t, out, at = text_of(i), {}, 1

    while true do
      local a, b = t.lower:find(needle, at, true)

      if not a then return out end

      out[#out + 1] = { a, b }
      at = b + 1
    end
  end

  function words:boxes(i, m) return pdf.boxes(text_of(i), m[1], m[2]) end

  function words:press(i, x, y, n)
    local at, on = byte_at(i, x, y)

    if not on then return false end

    local text, from, to = text_of(i).text, at, at

    if n == 2 then
      while from > 1 and text:sub(from - 1, from - 1):find(WORD) do from = from - 1 end
      while text:sub(to, to):find(WORD) do to = to + 1 end
    elseif n > 2 then
      while from > 1 and text:sub(from - 1, from - 1) ~= "\n" do from = from - 1 end
      to = text:find("\n", at, true) or #text + 1
    end

    anchor, caret = { page = i, at = from }, { page = i, at = to }
    return true
  end

  function words:drag(i, x, y) caret = { page = i, at = (byte_at(i, x, y)) } end
  function words:clear() anchor, caret = nil, nil end

  function words:marks(i)
    local from, to = range(i)

    return from and pdf.boxes(text_of(i), from, to) or {}
  end

  function words:can_copy()
    return anchor ~= nil and (anchor.page ~= caret.page or anchor.at ~= caret.at)
  end

  -- Select All is the page in view: a book's every page is not read for it.
  function words:edit(kind, i)
    if kind == "selectall" then
      anchor, caret = { page = i, at = 1 }, { page = i, at = #text_of(i).text + 1 }
      return true
    end

    if kind ~= "copy" or not self:can_copy() then return false end

    local a, b = ends()
    local out = {}

    for p = a.page, b.page do
      local from, to = range(p)

      out[#out + 1] = from and text_of(p).text:sub(from, to) or nil
    end

    return wmproto.copy(table.concat(out, "\n")) and true or false
  end

  return words
end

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
    words = words_of(opened),
    close = function()
      if opened.source and opened.source.close then opened.source.close() end
    end,
  })
end

return viewer

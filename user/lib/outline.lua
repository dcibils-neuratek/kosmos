-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A document's headings as a tree, and a section moved whole.
--
--   local outline = use("/Kosmos/Libraries/outline.lua")
--   local list = outline.of(body)            { { para, level, text }, ... }
--   outline.listed(body, 3)                  a table of contents' headings
--   outline.at(list, para)                   the heading a paragraph is under
--   outline.section(list, i, #body)          the paragraphs of section i
--   outline.move(body, list, i, before)      section i before heading `before`
--
-- A heading is a paragraph whose style is "Heading" and a number. Its
-- section is everything down to the next heading of its level or above.

local outline = {}

local richtext = use("/Kosmos/Libraries/richtext.lua")

-- A style's level, or nil when it is not a heading's.
function outline.level(style)
  return tonumber((tostring(style or ""):match("^Heading (%d)$")))
end

-- The headings of a body, in order. One with no words is left out.
function outline.of(body)
  local list = {}

  for n, p in ipairs(body) do
    local level = p.runs and outline.level(p.style)
    local text = level and richtext.plain(p):gsub(richtext.NOTE, ""):gsub("%s+", " "):match("^ ?(.-) ?$")

    if level and text ~= "" then
      list[#list + 1] = { para = n, level = level, text = text }
    end
  end

  return list
end

-- The headings of levels 1 to `levels`, each with how far in it stands:
-- `deep`, 0 for the highest level there is.
function outline.listed(body, levels)
  local out, top = {}, math.huge

  for _, h in ipairs(outline.of(body)) do
    if h.level <= levels then
      out[#out + 1] = h
      top = math.min(top, h.level)
    end
  end

  for _, h in ipairs(out) do h.deep = h.level - top end

  return out
end

-- Which heading paragraph `para` is under, or nil above the first.
function outline.at(list, para)
  local found = nil

  for i, h in ipairs(list) do
    if h.para > para then break end
    found = i
  end

  return found
end

-- Section `i`'s first and last paragraph, and the first heading after it.
function outline.section(list, i, count)
  local next_ = i + 1

  while list[next_] and list[next_].level > list[i].level do next_ = next_ + 1 end

  return list[i].para, list[next_] and list[next_].para - 1 or count, next_
end

--
-- Section `i` moved to stand before heading `before`, or at the end for one
-- past the last. Returns the new body and a function giving a paragraph's
-- new number for its old one, or nil when the section would not move.
--
function outline.move(body, list, i, before)
  local first, last, next_ = outline.section(list, i, #body)

  if before >= i and before <= next_ then return nil end

  local to = list[before] and list[before].para or #body + 1
  local size = last - first + 1

  local function place(n)
    if n >= first and n <= last then
      return n - first + (to > last and to - size or to)
    elseif to > last and n > last and n < to then
      return n - size
    elseif to < first and n >= to and n < first then
      return n + size
    end

    return n
  end

  local moved = {}
  for n, p in ipairs(body) do moved[place(n)] = p end

  return moved, place
end

return outline

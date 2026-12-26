-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A document's own styles changed (`docs/write.md` R2): one updated, added,
-- renamed or deleted, and every paragraph that wears it brought along.
--
--   local stylebook = use("/Kosmos/Libraries/stylebook.lua")
--   local styles, body = stylebook.update(styles, body, "Body", fields)
--   local styles, body = stylebook.add(styles, body, "Aside", "Body", fields)
--   local styles, body = stylebook.rename(styles, body, "Aside", "Note")
--   local styles, body = stylebook.delete(styles, body, "Note", "Body")
--
-- `fields` is a look and a layout, as `richtext.look_at` gives them. Each
-- returns a new list and a new body, or nil and why. A paragraph whose style
-- did not change is the same table as before.

local stylebook = {}

local richtext = use("/Kosmos/Libraries/richtext.lua")

local function named(styles)
  local by_name = {}
  for _, s in ipairs(styles) do by_name[s.name] = s end
  return by_name
end

local function copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

-- `body` with each paragraph and cell in the style `from` put in `to`, and
-- checked against `styles`.
local function worn(body, styles, from, to)
  local by_name = named(styles)

  local function over(p)
    local q, hit = p, p.style == from

    if p.table then
      local rows = {}

      for r, row in ipairs(p.table.rows) do
        rows[r] = {}

        for c, cell in ipairs(row) do
          rows[r][c] = over(cell)
          hit = hit or rows[r][c] ~= cell
        end
      end

      if hit then
        q = copy(p)
        q.table = copy(p.table)
        q.table.rows = rows
      end
    end

    if not hit then return p end
    if q == p then q = copy(p) end
    if q.style == from then q.style = to end

    return richtext.paragraph(q, by_name, to)
  end

  local out = {}
  for n, p in ipairs(body) do out[n] = over(p) end
  return out
end

-- A name as a style may have it, or nil and why.
local function good_name(styles, name)
  name = tostring(name or ""):gsub("%c", " "):match("^%s*(.-)%s*$")

  if name == "" then return nil, "A style needs a name" end
  if #name > 60 or not utf8.len(name) then return nil, "That name is too long" end

  for _, s in ipairs(styles) do
    if s.name:lower() == name:lower() then return nil, "There is a style called " .. s.name end
  end

  return name
end

stylebook.good_name = good_name

function stylebook.update(styles, body, name, fields)
  local out = {}

  for i, s in ipairs(styles) do
    out[i] = s

    if s.name == name then
      local raw = copy(fields)
      raw.name, raw.next = s.name, s.next
      out[i] = richtext.style(raw, s)
    end
  end

  return out, worn(body, out, name, name)
end

function stylebook.add(styles, body, name, after, fields)
  local why
  name, why = good_name(styles, name)
  if not name then return nil, why end

  local out = {}

  for _, s in ipairs(styles) do
    out[#out + 1] = s

    if s.name == after then
      local raw = copy(fields)
      raw.name, raw.next = name, name
      out[#out + 1] = richtext.style(raw, s)
    end
  end

  return out, body
end

function stylebook.rename(styles, body, old, name)
  local others, out = {}, {}

  for _, s in ipairs(styles) do
    if s.name ~= old then others[#others + 1] = s end
  end

  local why
  name, why = good_name(others, name)
  if not name then return nil, why end

  for i, s in ipairs(styles) do
    local new = s

    if s.name == old or s.next == old then
      new = copy(s)
      if s.name == old then new.name = name end
      if s.next == old then new.next = name end
    end

    out[i] = new
  end

  return out, worn(body, out, old, name)
end

function stylebook.delete(styles, body, name, instead)
  if name == instead then return nil, instead .. " is what the others fall back to" end

  local out = {}

  for _, s in ipairs(styles) do
    if s.name ~= name then
      if s.next == name then
        s = copy(s)
        s.next = s.name
      end

      out[#out + 1] = s
    end
  end

  return out, worn(body, out, name, instead)
end

return stylebook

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
-- Each but `add` takes the document's character styles last, or nil.
--
-- `fields` is a look and a layout, as `richtext.look_at` gives them. Each
-- returns a new list and a new body, or nil and why. A paragraph whose style
-- did not change is the same table as before.
--
-- The same four for the character styles, `chars`, which `styles` are worn
-- under. `fields` is only what the style changes.
--
--   local chars, body = stylebook.char_update(styles, chars, body, "Code", fields)
--   local chars, body = stylebook.char_add(styles, chars, body, "Term", fields)
--   local chars, body = stylebook.char_rename(styles, chars, body, "Term", "Word")
--   local chars, body = stylebook.char_delete(styles, chars, body, "Word")

local stylebook = {}

local richtext = use("/Kosmos/Libraries/richtext.lua")
local writedoc = use("/Kosmos/Libraries/writedoc.lua")

local function copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

-- `body` with each paragraph and cell `wears` says yes to changed by `put`,
-- and checked against the styles.
local function over_body(body, styles, chars, wears, put)
  local by_name = writedoc.by_name({ styles = styles, char_styles = chars })

  local function over(p)
    local own = wears(p)
    local q, hit = p, own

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
    if own then put(q) end

    return richtext.paragraph(q, by_name, q.style)
  end

  local out = {}
  for n, p in ipairs(body) do out[n] = over(p) end
  return out
end

-- `body` with each paragraph and cell in the style `from` put in `to`.
local function worn(body, styles, chars, from, to)
  return over_body(body, styles, chars, function(p) return p.style == from end,
                   function(q) q.style = to end)
end

-- `body` with each run in the character style `from` put in `to`, or in none.
local function char_worn(body, styles, chars, from, to)
  return over_body(body, styles, chars, function(p)
    for _, r in ipairs(p.runs or {}) do
      if r.char_style == from then return true end
    end

    return false
  end, function(q)
    local runs = {}

    for i, r in ipairs(q.runs) do
      runs[i] = r

      if r.char_style == from then
        runs[i] = copy(r)
        runs[i].char_style = to
      end
    end

    q.runs = runs
  end)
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

function stylebook.update(styles, body, name, fields, chars)
  local out = {}

  for i, s in ipairs(styles) do
    out[i] = s

    if s.name == name then
      local raw = copy(fields)
      raw.name, raw.next = s.name, s.next
      out[i] = richtext.style(raw, s)
    end
  end

  return out, worn(body, out, chars, name, name)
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

function stylebook.rename(styles, body, old, name, chars)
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

  return out, worn(body, out, chars, old, name)
end

function stylebook.delete(styles, body, name, instead, chars)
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

  return out, worn(body, out, chars, name, instead)
end

-- `fields` over what the style said already.
function stylebook.char_update(styles, chars, body, name, fields)
  local out = {}

  for i, s in ipairs(chars) do
    out[i] = s

    if s.name == name then
      out[i] = copy(s)
      for k, v in pairs(fields) do out[i][k] = v end
      out[i].name = name
    end
  end

  out = richtext.char_styles(out)

  return out, char_worn(body, styles, out, name, name)
end

function stylebook.char_add(_, chars, body, name, fields)
  local why
  name, why = good_name(chars, name)
  if not name then return nil, why end

  local out, new = copy(chars), copy(fields)
  new.name = name
  out[#out + 1] = new

  return (richtext.char_styles(out)), body
end

function stylebook.char_rename(styles, chars, body, old, name)
  local others, out = {}, {}

  for _, s in ipairs(chars) do
    if s.name ~= old then others[#others + 1] = s end
  end

  local why
  name, why = good_name(others, name)
  if not name then return nil, why end

  for i, s in ipairs(chars) do
    out[i] = s

    if s.name == old then
      out[i] = copy(s)
      out[i].name = name
    end
  end

  return out, char_worn(body, styles, out, old, name)
end

-- Its words go back to how their paragraph looks, but for what is their own.
function stylebook.char_delete(styles, chars, body, name)
  local out = {}

  for _, s in ipairs(chars) do
    if s.name ~= name then out[#out + 1] = s end
  end

  return out, char_worn(body, styles, out, name, nil)
end

return stylebook

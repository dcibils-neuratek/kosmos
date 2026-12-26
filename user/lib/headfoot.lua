-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The words of a header or a footer (`docs/write.md` R2): one line with a
-- left, a middle and a right, and the fields that may stand in them.
--
--   local headfoot = use("/Kosmos/Libraries/headfoot.lua")
--   headfoot.words(t)                 the three from a file, cleaned
--   headfoot.on_page(doc, "footer", 4)   the three page 4 shows
--   headfoot.filled("Page {page} of {pages}", { page = 4, pages = 9 })
--   headfoot.parts(text)              the text as words and fields, in order
--   headfoot.date(year, month, day, language)
--
-- A field is `{page}`, `{pages}`, `{date}` or `{title}`. Anything else in
-- braces is words.

local headfoot = {}

headfoot.SLOTS = { "left", "middle", "right" }
headfoot.FIELDS = { page = true, pages = true, date = true, title = true }

local MOST = 200

local MONTHS = {
  en = { "January", "February", "March", "April", "May", "June", "July", "August",
         "September", "October", "November", "December" },
  es = { "enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto",
         "septiembre", "octubre", "noviembre", "diciembre" },
}

-- "26 December 2026", or "26 de diciembre de 2026".
function headfoot.date(year, month, day, language)
  if language == "es" then return ("%d de %s de %d"):format(day, MONTHS.es[month], year) end
  return ("%d %s %d"):format(day, MONTHS.en[month], year)
end

-- One line, printable, no longer than a margin holds.
local function clean(v)
  if type(v) ~= "string" then return "" end

  v = v:gsub("[%z\1-\31\127]", "")
  if #v <= MOST then return v end

  -- Cut before a character, never inside one.
  local cut = MOST + 1
  while cut > 1 and v:byte(cut) >= 0x80 and v:byte(cut) < 0xc0 do cut = cut - 1 end
  return v:sub(1, cut - 1)
end

function headfoot.words(t)
  t = type(t) == "table" and t or {}
  return { left = clean(t.left), middle = clean(t.middle), right = clean(t.right) }
end

function headfoot.empty(words)
  return words.left == "" and words.middle == "" and words.right == ""
end

-- What page `number` shows in its `which`, "header" or "footer": the first
-- page's own when it has them, and on facing pages a left-hand page's left
-- and right changed over. `words` are its section's, the document's without
-- them. Nil when it shows nothing.
function headfoot.on_page(doc, which, number, words)
  if not doc[which].on then return nil end

  words = words or doc[which]

  if number == 1 and doc.first and doc.first.on then words = doc.first[which] end
  if headfoot.empty(words) then return nil end

  if doc.facing and number % 2 == 0 then
    return { left = words.right, middle = words.middle, right = words.left }
  end

  return { left = words.left, middle = words.middle, right = words.right }
end

function headfoot.filled(text, facts)
  return (text:gsub("{(%l+)}", function(k)
    if headfoot.FIELDS[k] then return tostring(facts[k] or "") end
  end))
end

-- The text with each field in words, for a list or a summary.
local SHOWN = { page = "n", pages = "m", date = "date", title = "name" }

function headfoot.shown(text)
  return text == "{page}" and "page number" or headfoot.filled(text, SHOWN)
end

-- "Left: name \u{b7} Right: date", or nil when there are no words.
function headfoot.summary(words)
  local out = {}

  for i, slot in ipairs(headfoot.SLOTS) do
    if words[slot] ~= "" then
      out[#out + 1] = ({ "Left: ", "Middle: ", "Right: " })[i] .. headfoot.shown(words[slot])
    end
  end

  return #out > 0 and table.concat(out, " \u{b7} ") or nil
end

-- "Page 1 of 9" as fields, in the document's language.
function headfoot.counted(language)
  return language == "es" and "P\u{e1}gina {page} de {pages}" or "Page {page} of {pages}"
end

-- `{ { text }, { field } }`, in order.
function headfoot.parts(text)
  local out, at = {}, 1

  while at <= #text do
    local a, b, k = text:find("{(%l+)}", at)

    while a and not headfoot.FIELDS[k] do a, b, k = text:find("{(%l+)}", b + 1) end

    if (a or #text + 1) > at then out[#out + 1] = { text = text:sub(at, (a or #text + 1) - 1) } end
    if a then out[#out + 1] = { field = k } end

    at = a and b + 1 or #text + 1
  end

  return out
end

return headfoot

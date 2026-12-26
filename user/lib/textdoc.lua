-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Plain text and Markdown read into a document of Write's (`docs/write.md`
-- R3).
--
--   local textdoc = use("/Kosmos/Libraries/textdoc.lua")
--   local doc = textdoc.open("/Home/notes.md")     or nil and why
--   local doc = textdoc.plain(bytes)
--   local doc = textdoc.markdown(bytes)
--
-- Plain text: a line is a paragraph, with no space after it, so the blank
-- lines are the ones in the file.
--
-- Markdown: headings, paragraphs, lists, quotations, code, tables and links
-- (`markdown.lua` and `mdstyle.lua` say what each line is). Bold is Strong,
-- italic Emphasis and code Code, the document's character styles. A
-- picture stays its words, since the file it names is not in the document.

local textdoc = {}

local markdown = use("/Kosmos/Libraries/markdown.lua")
local md       = use("/Kosmos/Libraries/mdstyle.lua")
local richtext = use("/Kosmos/Libraries/richtext.lua")
local writedoc = use("/Kosmos/Libraries/writedoc.lua")

-- The width of one level of a list's indent.
local LEVEL_MM = 6

-- Bytes as UTF-8 with "\n" at each line's end; a file that is not UTF-8 is
-- taken as Latin-1. Nil when it is not text.
local function utf8_of(bytes)
  if bytes:find("\0", 1, true) then return nil end

  bytes = bytes:gsub("^\239\187\191", ""):gsub("\r\n?", "\n")

  if not utf8.len(bytes) then
    bytes = bytes:gsub("[\128-\255]", function(c) return utf8.char(c:byte()) end)
  end

  return bytes
end

local function lines_of(text)
  local out = {}
  for line in (text:gsub("\n$", "") .. "\n"):gmatch("([^\n]*)\n") do out[#out + 1] = line end
  return out
end

local function checked(doc) return writedoc.check(doc) end

function textdoc.plain(bytes)
  local text = utf8_of(bytes)
  if not text then return nil, "it is not text" end

  local doc = writedoc.new()
  doc.body = {}

  for i, line in ipairs(lines_of(text)) do
    doc.body[i] = { style = writedoc.BODY, after_pt = 0, runs = { { text = line } } }
  end

  return checked(doc)
end

--------------------------------------------------------------------------
-- Markdown.
--------------------------------------------------------------------------

local LOOK = {
  bold = { char_style = "Strong" }, italic = { char_style = "Emphasis" },
  bolditalic = { char_style = "Strong", italic = true }, code = { char_style = "Code" },
}

-- The words of `s` as runs, its marks left out.
local function runs_of(s)
  local out = {}
  local spans = md.inline(s, 1)

  for i, span in ipairs(spans) do
    local text, kind = s:sub(span[1], span[2]), span[3]

    if kind == nil or LOOK[kind] or kind == "link" then
      local run = { text = text }

      for k, v in pairs(LOOK[kind] or {}) do run[k] = v end

      -- A link's place is the address that comes after its words.
      if kind == "link" then
        for j = i + 1, #spans do
          if spans[j][3] == "url" then
            run.link = richtext.link_address(s:sub(spans[j][1], spans[j][2]))
            break
          end
        end
      end

      out[#out + 1] = run
    end
  end

  return out
end

-- Lines one after another as one text: a space between, or a line's break
-- where one ends in two spaces or a backslash.
local function joined(lines)
  local out = {}

  for i, line in ipairs(lines) do
    local broken = i < #lines and (line:find("  $") or line:find("\\$"))
    local words = line:gsub("%s+$", "")

    if broken then words = words:gsub("\\$", "") end
    if i > 1 then words = words:gsub("^%s+", "") end

    out[#out + 1] = words
    if i < #lines then out[#out + 1] = broken and "\n" or " " end
  end

  return table.concat(out)
end

-- A table's row as its cells' words, or nil for a line that is no row.
local function row_of(line)
  if not line:find("|", 1, true) then return nil end

  line = line:match("^%s*(.-)%s*$"):gsub("\\|", "\1"):gsub("^|", ""):gsub("|$", "")

  local cells = {}
  for cell in (line .. "|"):gmatch("([^|]*)|") do
    cells[#cells + 1] = cell:match("^%s*(.-)%s*$"):gsub("\1", "|")
  end

  return cells
end

-- A paragraph's lines as a table, when its second is the row of dashes.
local function table_of(lines)
  local dashes = lines[2] and row_of(lines[2])
  if not dashes then return nil end

  for _, d in ipairs(dashes) do
    if not d:find("^:?%-+:?$") then return nil end
  end

  local rows = {}

  for i, line in ipairs(lines) do
    local cells = i ~= 2 and row_of(line)
    if not cells and i ~= 2 then return nil end

    if cells then
      local row = {}
      for c = 1, #dashes do row[c] = { style = writedoc.BODY, runs = runs_of(cells[c] or "") } end
      rows[#rows + 1] = row
    end
  end

  return { columns = #dashes, header = true, rows = rows }
end

-- Heading 3 and on, which a new document does not have: Heading 2, smaller.
local function heading_style(doc, level)
  local called = "Heading " .. level

  for _, s in ipairs(doc.styles) do
    if s.name == called then return called end
  end

  local from, at = nil, nil

  for i, s in ipairs(doc.styles) do
    if s.name:find("^Heading %d$") and tonumber(s.name:sub(9)) < level then from, at = s, i end
  end

  local new = {}
  for k, v in pairs(from) do new[k] = v end
  new.name, new.size_pt = called, math.max(11, 15 - level)
  table.insert(doc.styles, at + 1, new)

  return called
end

function textdoc.markdown(bytes)
  local text = utf8_of(bytes)
  if not text then return nil, "it is not text" end

  local doc = writedoc.new()
  local body = {}
  local indents = {}      -- the indents of the list being read, outermost first

  local function add(p)
    p.style = p.style or writedoc.BODY
    body[#body + 1] = p
  end

  for _, b in ipairs(markdown.blocks(text)) do
    if b.kind ~= "item" then indents = {} end

    if b.kind == "heading" then
      add{ style = heading_style(doc, b.level), runs = runs_of(joined(b.lines)) }
    elseif b.kind == "item" then
      while #indents > 0 and indents[#indents] > b.indent do table.remove(indents) end
      if indents[#indents] ~= b.indent then indents[#indents + 1] = b.indent end

      add{ list = b.number and "number" or "bullet", indent_left_mm = (#indents - 1) * LEVEL_MM,
           runs = runs_of(joined(b.lines)) }
    elseif b.kind == "quote" then
      add{ style = "Quote", runs = runs_of(joined(b.lines)) }
    elseif b.kind == "code" then
      add{ runs = { { text = b.text, char_style = "Code" } } }
    elseif b.kind == "rule" then
      add{ align = "center", runs = { { text = "* * *" } } }
    else
      local t = table_of(b.lines)
      if t then add{ table = t } else add{ runs = runs_of(joined(b.lines)) } end
    end
  end

  if #body == 0 then add{ runs = {} } end

  doc.body = body

  return checked(doc)
end

-- What reads a file of this name, or nil.
function textdoc.reader(path)
  local ext = tostring(path):lower():match("%.(%w+)$")
  return ext == "txt" and textdoc.plain or (ext == "md" or ext == "markdown") and textdoc.markdown or nil
end

function textdoc.open(path)
  local reads = textdoc.reader(path)
  if not reads then return nil, path .. ": not a kind of text Write reads" end

  local bytes, why = fs.read(path)
  if type(bytes) ~= "string" then return nil, path .. ": " .. tostring(why or "not a file of text") end

  local doc, bad = reads(bytes)
  if not doc then return nil, path .. ": " .. bad end

  return doc
end

return textdoc

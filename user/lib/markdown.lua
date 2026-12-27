-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Markdown, in the part of it that a manual actually uses.
--
-- Headings, paragraphs, bullet lists, code blocks, block quotes, horizontal
-- rules, and `code` inside a line. Not tables, not links, not images, not
-- nested lists - `roadmap.md` asks for "manuals and tutorials in the system
-- itself", and every one of those is made of the seven things above.
--
-- **Line-based on purpose.** A real markdown parser builds a tree because
-- markdown nests, and the nesting is where the specification gets long and
-- disagreeable. This walks lines and emits a flat list of blocks, which is
-- a hundred lines instead of a thousand and renders every document in
-- `docs/` correctly. When something needs a nested list, that is the moment
-- to find out whether a tree is worth it.
--
-- `markdown.blocks(source)` is the blocks, for whoever makes something else
-- of them (`textdoc.lua`). `markdown.page(source)` is the document to read,
-- for Preview. What a line is, is `mdstyle.lua`'s to say, as it is in Text
-- Editor.

local md = use("/Kosmos/Libraries/mdstyle.lua")

local markdown = {}

-- The block each kind of line starts; a list's three kinds are one here.
local ITEM = { item = true, number = true, check = true }

--
-- **A paragraph, an item or a quotation goes on until a line says
-- otherwise**: a plain line under an item is more of the item, and quoted
-- lines one after another are one quotation - CommonMark's lazy
-- continuation. Each line was a block of its own, so an item's second line
-- was a paragraph after a gap, and bold that began on one line and ended on
-- the next was two stray marks once the marks were read rather than
-- guessed at.
--
-- Each block is `{ kind, lines }`, its lines as they were written but for
-- the mark they start with; a heading has its `level`, an item its `indent`
-- in bytes and `number` when it is numbered, and code its `text`.
--
function markdown.blocks(source)
  local blocks = {}
  local open = nil          -- the block still being written

  local function start(b)
    blocks[#blocks + 1] = b
    open = b
  end

  local in_code = false
  local code = {}

  local function end_code()
    blocks[#blocks + 1] = { kind = "code", text = table.concat(code, "\n") }
    code = {}
  end

  for line in (tostring(source) .. "\n"):gmatch("([^\n]*)\n") do
    local info, after = md.line(line, in_code)
    local kind = info.kind

    if kind == "fence" then
      open = nil
      if in_code then end_code() end
    elseif kind == "code" then
      code[#code + 1] = line
    elseif kind == "blank" then
      open = nil
    elseif kind == "rule" then
      blocks[#blocks + 1] = { kind = "rule" }
      open = nil
    elseif kind:match("^h%d$") then
      blocks[#blocks + 1] = { kind = "heading", level = #line:match("^#+"),
                              lines = { line:sub(info.hang + 1) } }
      open = nil
    elseif ITEM[kind] then
      -- A checklist's box stays in its words: `[ ] swing`, `[x] done`.
      start{ kind = "item", number = kind == "number" and line:match("%d+[.)]"), indent = #line:match("^%s*"),
             lines = { line:sub(kind == "check" and info.box - 1 or info.hang + 1) } }
    elseif kind == "quote" and open and open.kind == "quote" then
      open.lines[#open.lines + 1] = line:sub(info.hang + 1)
    elseif kind == "quote" then
      start{ kind = "quote", lines = { line:sub(info.hang + 1) } }
    elseif open then
      open.lines[#open.lines + 1] = line:match("^%s*(.*)$")
    else
      start{ kind = "para", lines = { (line:match("^%s*(.*)$")) } }
    end

    in_code = after
  end

  if in_code and #code > 0 then end_code() end

  return blocks
end

--
-- **A document to read**: its words with the marks taken out, a paragraph a
-- line, and what each line is. `text` is the lines, `infos` has one for each
-- as `mdstyle.line` answers it, with the address of a link in its span:
-- `{ from, to, "link", address }`. `markdown.style(infos)` hands them to
-- `docview.lua`.
--
function markdown.page(source)
  local lines, infos = {}, {}

  local function add(line, kind, more)
    local info = { kind = kind, hang = 0, level = 0, spans = {} }

    for k, v in pairs(more or {}) do info[k] = v end

    lines[#lines + 1] = line
    infos[#lines] = info
  end

  -- The words of `s`, after `lead`, and their spans. Faces are `mdstyle`'s.
  local function plain(s, lead)
    local out, spans, at = { lead }, {}, #lead + 1

    for _, sp in ipairs(md.inline(s, 1)) do
      local what = sp[3]

      if what ~= "mark" and what ~= "url" then
        local text = s:sub(sp[1], sp[2])

        out[#out + 1] = text
        spans[#spans + 1] = { at, at + #text - 1, what, what == "link" and md.link_at(s, sp[1]) or nil }
        at = at + #text
      end
    end

    return table.concat(out), spans
  end

  local function words(kind, parts, more, lead)
    local trimmed = {}

    for i, part in ipairs(parts) do trimmed[i] = part:match("^(.-)%s*$") end

    local text, spans = plain(table.concat(trimmed, " "), lead or "")

    more = more or {}
    more.spans = spans
    add(text, kind, more)
  end

  -- A table's rows, its columns lined up, in the code face.
  local function rows_of(parts)
    local rows, widths = {}, {}

    for _, line in ipairs(parts) do
      if not line:match("^%s*|[%s:|%-]+$") then
        local row = {}

        for cell in line:gsub("^%s*|", ""):gsub("|%s*$", ""):gmatch("[^|]+") do
          local text = plain(cell:match("^%s*(.-)%s*$"), "")

          row[#row + 1] = text
          widths[#row] = math.max(widths[#row] or 0, utf8.len(text) or #text)
        end

        rows[#rows + 1] = row
      end
    end

    for _, row in ipairs(rows) do
      for i, cell in ipairs(row) do
        if i < #row then row[i] = cell .. (" "):rep(widths[i] - (utf8.len(cell) or #cell)) end
      end

      local line = table.concat(row, "  ")

      add(line, "code", { spans = { { 1, #line, "code" } } })
    end
  end

  -- A paragraph, and any table written straight under it.
  local function para(parts)
    local i = 1

    while i <= #parts do
      local table_here = parts[i]:match("^%s*|") ~= nil
      local run = {}

      while i <= #parts and (parts[i]:match("^%s*|") ~= nil) == table_here do
        run[#run + 1] = parts[i]
        i = i + 1
      end

      if table_here then rows_of(run) else words("para", run) end
    end
  end

  local last = nil

  for _, b in ipairs(markdown.blocks(source)) do
    -- Space between blocks, but for the items of one list.
    if last and not (last == "item" and b.kind == "item") then add("", "blank") end

    last = b.kind

    if b.kind == "code" then
      for line in (b.text .. "\n"):gmatch("([^\n]*)\n") do
        add(line, "code", { spans = #line > 0 and { { 1, #line, "code" } } or {} })
      end
    elseif b.kind == "rule" then
      add("", "rule")
    elseif b.kind == "heading" then
      words("h" .. b.level, b.lines)
    elseif b.kind == "item" then
      local level = b.indent // 2
      local box, rest = b.lines[1]:match("^%[([ xX])%]%s+(.*)$")

      if b.number then
        local lead = b.number .. " "

        words("number", b.lines, { level = level, hang = #lead }, lead)
      elseif box then
        b.lines[1] = rest
        words("check", b.lines, { level = level, checked = box ~= " " })
      else
        words("item", b.lines, { level = level })
      end
    else
      if b.kind == "quote" then words("quote", b.lines) else para(b.lines) end
    end
  end

  return table.concat(lines, "\n"), infos
end

-- `docview`'s style for a page: each line is what `infos` says, the number
-- of the next one carried from line to line.
function markdown.style(infos)
  return function(_, n)
    n = n or 1

    return infos[n] or { kind = "para", hang = 0, level = 0 }, n + 1
  end
end

return markdown

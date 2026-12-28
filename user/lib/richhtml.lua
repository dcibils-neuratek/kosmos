-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Rich text written as HTML, as Markdown and as plain text (`docs/office.md`
-- O5).
--
--   local richhtml = use("/Kosmos/Libraries/richhtml.lua")
--   richhtml.html(body, { by_name =, pictures = function(name) return src end })
--   richhtml.page(doc, { title =, pictures = })     a whole page, styles and all
--   richhtml.markdown(body, { by_name = })
--   richhtml.text(body, { by_name = })
--
-- Each returns the text and how many pictures and shapes had nowhere to go.
-- `by_name` is the document's styles (`writedoc.by_name`), and `columns` its
-- first section's columns, which only a web page keeps.
--
-- In Markdown, bold, italic, code and links are kept, and a run's face,
-- size, colour, underline and strike are not: there is nothing to write
-- them as. A chart is the table of its numbers in all three.

local richhtml = {}

local richtext = use("/Kosmos/Libraries/richtext.lua")
local writedoc = use("/Kosmos/Libraries/writedoc.lua")
local markup   = use("/Kosmos/Libraries/markup.lua")
local outline  = use("/Kosmos/Libraries/outline.lua")

local esc = markup.escape

local WEIGHT = { Light = 300, Regular = 400, Medium = 500, SemiBold = 600, Bold = 700 }

local function level_of(style) return tonumber((tostring(style):match("^Heading (%d)$"))) end

-- The number each numbered paragraph has on the page: one more than the
-- last, for as long as they follow one another.
local function numbers_of(body, by_name)
  local out, n = {}, 0

  for i, p in ipairs(body) do
    local layout = richtext.layout(p, by_name[p.style] or richtext.PLAIN)
    n = layout.list == "number" and n + 1 or 0
    out[i] = { list = layout.list, number = n, layout = layout }
  end

  return out
end

--------------------------------------------------------------------------
-- HTML.
--------------------------------------------------------------------------

-- The character fields of `t` as CSS, those it has.
local function char_css(t)
  local out = {}
  local function add(k, v) out[#out + 1] = k .. ":" .. v end

  if t.face then
    add("font-family", ("'%s',%s"):format(t.face:gsub("['\\<>\"]", ""),
        t.face:find("Mono") and "monospace" or t.face:find("Serif") and "serif" or "sans-serif"))
  end

  if t.weight then add("font-weight", WEIGHT[t.weight]) end
  if t.italic ~= nil then add("font-style", t.italic and "italic" or "normal") end
  if t.size_pt then add("font-size", ("%gpt"):format(t.size_pt)) end
  if t.colour then add("color", t.colour) end

  if t.underline ~= nil or t.strike ~= nil then
    local lines = (t.underline and "underline " or "") .. (t.strike and "line-through" or "")
    add("text-decoration", lines ~= "" and lines:gsub(" $", "") or "none")
  end

  return out
end

-- And the paragraph fields.
local function para_css(t)
  local out = {}
  local function add(k, v) out[#out + 1] = k .. ":" .. v end

  if t.align then add("text-align", t.align) end
  if t.spacing_lines then add("line-height", ("%g"):format(t.spacing_lines * 1.25)) end
  if t.before_pt then add("margin-top", ("%gpt"):format(t.before_pt)) end
  if t.after_pt then add("margin-bottom", ("%gpt"):format(t.after_pt)) end
  if t.indent_left_mm then add("margin-left", ("%gmm"):format(t.indent_left_mm)) end
  if t.indent_right_mm then add("margin-right", ("%gmm"):format(t.indent_right_mm)) end
  if t.indent_first_mm then add("text-indent", ("%gmm"):format(t.indent_first_mm)) end

  return out
end

local CHAR_TAG = { Emphasis = "em", Strong = "strong", Code = "code" }

-- A style's name as a class.
local function class_of(name) return (name:lower():gsub("[^%w]+", "-")) end

-- The words of the footnotes met so far, in the text being written.
local noted = {}

local function run_html(r)
  local open, close = {}, {}

  local function wrap(tag, attrs)
    open[#open + 1] = "<" .. tag .. (attrs or "") .. ">"
    table.insert(close, 1, "</" .. tag .. ">")
  end

  if r.note then
    noted[#noted + 1] = r.note
    return ('<sup id="r%d"><a href="#n%d">%d</a></sup>'):format(#noted, #noted, #noted)
  end

  if r.link then wrap("a", (' href="%s"'):format(esc(r.link))) end

  if r.char_style then
    local tag = CHAR_TAG[r.char_style]
    wrap(tag or "span", not tag and (' class="c-%s"'):format(class_of(r.char_style)) or nil)
  end

  local css = char_css(r)
  if #css > 0 then wrap("span", (' style="%s"'):format(esc(table.concat(css, ";")))) end

  return table.concat(open) .. esc(r.text):gsub("\n", "<br>") .. table.concat(close)
end

local function runs_html(p)
  local out = {}
  for _, r in ipairs(p.runs or {}) do out[#out + 1] = run_html(r) end
  return table.concat(out)
end

local function attributes(p, class)
  local css = para_css(p)

  return (class and (' class="%s"'):format(class) or "")
         .. (#css > 0 and (' style="%s"'):format(table.concat(css, ";")) or "")
end

local function table_html(p)
  local t = p.table
  local out = { "<table>" }

  if t.box then
    local css = { ("width:%gmm"):format(t.box.width_mm) }
    if t.box.fill then css[#css + 1] = "background:" .. t.box.fill end
    if not t.box.border then css[#css + 1] = "border:none" end
    out[1] = ('<table class="box" style="%s">'):format(table.concat(css, ";"))
  end

  for r, row in ipairs(t.rows) do
    local tag = r == 1 and t.header and "th" or "td"
    out[#out + 1] = "<tr>"

    for _, cell in ipairs(row) do
      out[#out + 1] = ("<%s%s>%s</%s>"):format(tag, attributes(cell, class_of(cell.style)), runs_html(cell), tag)
    end

    out[#out + 1] = "</tr>\n"
  end

  return table.concat(out) .. "</table>\n"
end

function richhtml.html(body, opts)
  opts = opts or {}
  noted = {}

  local info = numbers_of(body, opts.by_name or {})
  local out, left, open, columned = {}, 0, nil, false

  -- Headings have names to go to when something lists them.
  local listing = false
  for _, p in ipairs(body) do listing = listing or p.contents ~= nil end

  for i, p in ipairs(body) do
    local list = not (p.table or p.picture or p.shape) and info[i].list or "none"
    local kind = list == "bullet" and "ul" or list == "number" and "ol" or nil

    if open and (open ~= kind or p.section) then
      out[#out + 1], open = "</" .. open .. ">\n", nil
    end

    -- A section in columns is in a part of its own.
    if i == 1 or p.section then
      local c = i == 1 and opts.columns or p.section and p.section.columns

      if columned then out[#out + 1] = "</div>\n" end
      columned = c and c.count > 1
      if columned then
        out[#out + 1] = ('<div style="columns:%d;column-gap:%gmm">\n'):format(c.count, c.gap_mm)
      end
    end

    if kind and open ~= kind then out[#out + 1] = "<" .. kind .. ">\n" end
    open = kind

    if p.picture then
      local src = opts.pictures and opts.pictures(p.picture.name)

      if src then
        out[#out + 1] = ('<p%s><img src="%s" alt="" style="width:%gmm"></p>\n')
                        :format(attributes(p), esc(src), p.picture.width_mm)
      else
        left = left + 1
      end
    elseif p.shape then
      left = left + 1
    elseif p.contents then
      out[#out + 1] = "<nav>\n"

      for _, h in ipairs(outline.listed(body, p.contents.levels)) do
        out[#out + 1] = ('<p style="margin:0 0 0 %dmm"><a href="#h%d">%s</a></p>\n'):format(6 * h.deep, h.para,
                                                                                         esc(h.text))
      end

      out[#out + 1] = "</nav>\n"
    elseif p.table then
      out[#out + 1] = table_html(p)
    else
      local level = level_of(p.style)
      local tag = kind and "li" or p.style == "Title" and "h1" or level and "h" .. math.min(level, 6)
                  or p.style == "Quote" and "blockquote" or "p"
      local words = runs_html(p)

      out[#out + 1] = ("<%s%s%s>%s</%s>\n"):format(tag, listing and level and (' id="h%d"'):format(i) or "",
                                                attributes(p, class_of(p.style)),
                                                words ~= "" and words or "<br>", tag)
    end
  end

  if open then out[#out + 1] = "</" .. open .. ">\n" end
  if columned then out[#out + 1] = "</div>\n" end

  -- The footnotes last, each with the way back to its number.
  if #noted > 0 then
    out[#out + 1] = "<hr>\n<ol>\n"

    for n, words in ipairs(noted) do
      out[#out + 1] = ('<li id="n%d">%s <a href="#r%d">\u{21A9}</a></li>\n'):format(n, esc(words), n)
    end

    out[#out + 1] = "</ol>\n"
  end

  return table.concat(out), left
end

function richhtml.page(doc, opts)
  local body, left = richhtml.html(doc.body, { by_name = writedoc.by_name(doc), pictures = opts.pictures,
                                                      columns = doc.columns })
  local css = { "body{max-width:42em;margin:3em auto;padding:0 1em}",
                "table{border-collapse:collapse;margin:0 0 8pt}",
                "td,th{border:1px solid #c5ccd6;padding:4pt 6pt;vertical-align:top}",
                "table.box,table.box td{border:1px solid #c5ccd6}", "img{max-width:100%}",
                "p,h1,h2,h3,h4,h5,h6,li,blockquote,td,th{white-space:pre-wrap}" }

  -- Text that wears a style, in whatever element it is.
  for _, s in ipairs(doc.styles) do
    local all = char_css(s)
    for _, one in ipairs(para_css(s)) do all[#all + 1] = one end
    css[#css + 1] = (".%s{%s}"):format(class_of(s.name), table.concat(all, ";"))
  end

  -- A header row, over the look of the style its cells wear.
  css[#css + 1] = "th[class]{background:#e9edf2;font-weight:700;text-align:left}"

  for _, s in ipairs(doc.char_styles) do
    css[#css + 1] = ("%s{%s}"):format(CHAR_TAG[s.name] or ".c-" .. class_of(s.name),
                                      table.concat(char_css(s), ";"))
  end

  return table.concat{
    '<!doctype html>\n<html lang="', esc(doc.language), '">\n<head>\n<meta charset="utf-8">\n',
    '<meta name="viewport" content="width=device-width, initial-scale=1">\n<title>', esc(opts.title or ""),
    "</title>\n<style>\n", table.concat(css, "\n"), "\n</style>\n</head>\n<body>\n", body, "</body>\n</html>\n",
  }, left
end

-- The body as a mail message's HTML: in the reader's own fonts and colours,
-- so it is its structure and what was chosen by hand.
function richhtml.message(body, opts)
  return table.concat{
    '<!doctype html>\n<html>\n<head>\n<meta charset="utf-8">\n<style>',
    "p,li,blockquote{white-space:pre-wrap}</style>\n</head>\n<body>\n",
    (richhtml.html(body, opts):gsub(' class="[^"]*"', "")
       -- A picture's width as mail programs read it, and never past the page.
       :gsub(' style="width:([%d%.]+)mm"', function(mm)
         return (' width="%d" style="max-width:100%%;height:auto"'):format(math.floor(tonumber(mm) * 96 / 25.4 + 0.5))
       end)
       :gsub("<blockquote>", '<blockquote style="margin:0 0 1em 0;padding-left:1em;border-left:2px solid #c5ccd6">')),
    "</body>\n</html>\n",
  }
end

--------------------------------------------------------------------------
-- Markdown.
--------------------------------------------------------------------------

-- Words with what Markdown would read as a mark escaped.
local function plain_md(s)
  s = s:gsub("[\\`*%[<]", "\\%0")

  -- An underscore inside a word is only an underscore.
  return (s:gsub("()_()", function(a, b)
    if s:sub(a - 1, a - 1):find("%w") and a > 1 and s:sub(b, b):find("%w") then return "_" end
    return "\\_"
  end))
end

-- A paragraph's words, its runs that Markdown writes alike put together.
local function runs_md(p, style, by_name)
  local plain = richtext.look({}, style)
  local function heavy(w) return WEIGHT[w] >= 600 end
  local parts = {}

  for _, r in ipairs(p.runs or {}) do
    if r.note then
      noted[#noted + 1] = r.note
      parts[#parts + 1] = { note = #noted }
      goto next
    end

    local look = richtext.look(r, style, by_name)
    local part = { text = r.text, link = r.link, code = r.char_style == "Code",
                   bold = heavy(look.weight) and not heavy(plain.weight),
                   italic = look.italic and not plain.italic }
    local last = parts[#parts]

    if last and not last.note and last.link == part.link and last.code == part.code and last.bold == part.bold
       and last.italic == part.italic then
      last.text = last.text .. part.text
    else
      parts[#parts + 1] = part
    end

    ::next::
  end

  local out = {}

  for _, part in ipairs(parts) do
    if part.note then
      out[#out + 1] = ("[^%d]"):format(part.note)
      goto next
    end

    -- A mark stands against a word, never a space.
    local before, words, after = part.text:match("^(%s*)(.-)(%s*)$")
    local code = part.code and not words:find("[`\n]")

    if words ~= "" then
      words = code and "`" .. words .. "`" or plain_md(words)

      local mark = (part.bold and "**" or "") .. (part.italic and "*" or "")
      words = mark .. words .. mark

      if part.link then words = ("[%s](%s)"):format(words, part.link:gsub("[()]", { ["("] = "%28", [")"] = "%29" })) end
    end

    out[#out + 1] = before .. words .. after

    ::next::
  end

  return table.concat(out)
end

-- A paragraph's first words, which would begin a heading, a list or a quote.
local function not_a_block(s)
  s = s:gsub("^%s+", "")
  if s:find("^#+%s") or s:find("^>") or s:find("^[-+]%s") or s:find("^%-%-%-") then return "\\" .. s end
  return (s:gsub("^(%d+)([.)]%s)", "%1\\%2"))
end

local function table_md(t, by_name)
  local out = {}

  for r, row in ipairs(t.rows) do
    local cells = {}

    for c, cell in ipairs(row) do
      local words = runs_md(cell, by_name[cell.style] or richtext.PLAIN, by_name)
      cells[c] = words:gsub("|", "\\|"):gsub("\n", " ")
    end

    out[#out + 1] = "| " .. table.concat(cells, " | ") .. " |"

    -- Its first row is the header, whether it was one or not: Markdown has
    -- no table without.
    if r == 1 then out[#out + 1] = "|" .. (" --- |"):rep(#row) end
  end

  return table.concat(out, "\n")
end

function richhtml.markdown(body, opts)
  noted = {}
  local by_name = opts and opts.by_name or {}
  local info = numbers_of(body, by_name)
  local out, left, item = {}, 0, false

  local function put(s, is_item)
    if #out > 0 then out[#out + 1] = item and is_item and "\n" or "\n\n" end
    out[#out + 1] = s
    item = is_item or false
  end

  for i, p in ipairs(body) do
    local style = by_name[p.style] or richtext.PLAIN
    local list, level = info[i].list, level_of(p.style)
    local bare = p.runs and richtext.plain(p) or ""

    if p.picture or p.shape then
      left = left + 1
    elseif p.contents then
      for _, h in ipairs(outline.listed(body, p.contents.levels)) do put(("   "):rep(h.deep) .. "- " .. plain_md(h.text), true) end
    elseif p.table and p.table.box then
      local cell = p.table.rows[1][1]
      put(runs_md(cell, by_name[cell.style] or richtext.PLAIN, by_name):gsub("\n", "  \n"))
    elseif p.table then
      put(table_md(p.table, by_name))
    elseif bare:find("%S") then
      local all_code = #p.runs == 1 and p.runs[1].char_style == "Code"

      if all_code and list == "none" and not bare:find("```", 1, true) then
        put("```\n" .. bare .. "\n```")
      elseif bare == "* * *" then
        put("---")
      else
        local words = runs_md(p, style, by_name)

        if p.style == "Title" or level then
          put(("#"):rep(level and math.min(level, 6) or 1) .. " " .. words:gsub("%s*\n%s*", " "))
        elseif list ~= "none" then
          local deep = ("   "):rep(math.floor(info[i].layout.indent_left_mm / 6 + 0.5))
          local mark = list == "number" and info[i].number .. ". " or "- "

          -- A checklist's box is its own mark.
          words = words:gsub("^\\%[([ xX])%] ", "[%1] ")
          put(deep .. mark .. words:gsub("\n", "  \n" .. deep .. "  "), true)
        elseif p.style == "Quote" then
          put("> " .. words:gsub("\n", "  \n> "))
        else
          put((not_a_block(words):gsub("\n", "  \n")))
        end
      end
    end
  end

  for n, words in ipairs(noted) do put(("[^%d]: %s"):format(n, plain_md(words))) end

  return table.concat(out) .. "\n", left
end

--------------------------------------------------------------------------
-- Plain text.
--------------------------------------------------------------------------

-- A paragraph's words, with its footnotes' numbers in square brackets.
local function words_of(p)
  local out = {}

  for i, r in ipairs(p.runs) do
    if r.note then noted[#noted + 1] = r.note end
    out[i] = r.note and "[" .. #noted .. "]" or r.text
  end

  return table.concat(out)
end

function richhtml.text(body, opts)
  noted = {}

  local by_name = opts and opts.by_name or {}
  local info = numbers_of(body, by_name)
  local out, left, last = {}, 0, nil

  for i, p in ipairs(body) do
    local at = info[i]
    local words = nil

    if p.picture or p.shape then
      left = left + 1
    elseif p.contents then
      local rows = {}
      for r, h in ipairs(outline.listed(body, p.contents.levels)) do rows[r] = ("  "):rep(h.deep) .. h.text end
      words = table.concat(rows, "\n")
    elseif p.table then
      local rows = {}

      for r, row in ipairs(p.table.rows) do
        local cells = {}
        for c, cell in ipairs(row) do
          cells[c] = words_of(cell):gsub("[\t\n]", p.table.box and "%0" or " ")
        end
        rows[r] = table.concat(cells, "\t")
      end

      words = table.concat(rows, "\n")
    else
      local deep = ("  "):rep(math.floor(at.layout.indent_left_mm / 6 + 0.5))

      words = words_of(p)
      if at.list == "bullet" then words = deep .. "- " .. words
      elseif at.list == "number" then words = deep .. at.number .. ". " .. words
      elseif p.style == "Quote" then words = "> " .. words:gsub("\n", "\n> ") end
    end

    if words then
      -- An empty line where the page has a space, and none in a list.
      if last then
        local apart = last.layout.after_pt + at.layout.before_pt > 0
                      and not (last.list ~= "none" and at.list ~= "none")
        out[#out + 1] = apart and "\n\n" or "\n"
      end

      out[#out + 1] = words
      last = at
    end
  end

  for n, words in ipairs(noted) do
    out[#out + 1] = ("%s[%d] %s"):format(n == 1 and "\n\n" or "\n", n, words)
  end

  return table.concat(out) .. "\n", left
end

return richhtml

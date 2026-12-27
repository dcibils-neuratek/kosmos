-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Opening Word's files, on the Mac (`user/lib/docxread.lua`, `ooxml.lua`,
-- the XML Kit; `docs/write.md` R3, `docs/office.md` O7).
--
--   build/host/test_xml tools/test_docxread.lua FIXTURES_DIR [measure]
--
-- Run by `test_xml`, which hands the XML Kit's Lua door to this script as
-- `XML_KIT`. Three things:
--
-- 1. **Held by going round**: documents of every kind Write makes, written
--    by `docxwrite` and read back by `docxread`, equal to themselves - but
--    for what `docxwrite` says it does not keep, applied to the original
--    by `as_written` below so the comparison is exact - and a second trip
--    changing nothing at all.
-- 2. **The other side's files**: `tools/fixtures/docx/make.py`'s made-up
--    documents in Word's, Pages' and LibreOffice's shapes, opened through
--    `zip.lua` from the files themselves, their text checked word for word
--    and the note of what was simplified checked to the letter.
-- 3. With `measure`, how long a hundred pages take, and where.

tabletext = dofile("user/init/tabletext.lua")

local fixtures = arg[1] or "build/host/docx"
local measuring = arg[2] == "measure"

--------------------------------------------------------------------------
-- What the image would give: libraries by name, the XML Kit, and for
-- `zip.lua` a memory of regions, a disk of host files and the two
-- Compression Kit calls a stored zip needs.
--------------------------------------------------------------------------

local loaded = {}
local captured = nil   -- what `zip.write` was handed, for a package in memory
local real_zip = false -- whether `use` gives `zip.lua` itself or the capture

local mem, next_cap = {}, 1

local function region_of(at)
  local cap = at >> 32
  return mem[cap], at & 0xffffffff
end

local CRC = {}
for i = 0, 255 do
  local c = i
  for _ = 1, 8 do c = (c & 1 == 1) and (0xEDB88320 ~ (c >> 1)) or (c >> 1) end
  CRC[i] = c
end

local compress = {
  copy_into = function(src, dst, n)
    local s, so = region_of(src)
    local d, doff = region_of(dst)
    local bytes = s.bytes:sub(so + 1, so + n)
    d.bytes = d.bytes:sub(1, doff) .. bytes .. d.bytes:sub(doff + n + 1)
  end,
  crc32 = function(at, n)
    local r, off = region_of(at)
    local c = 0xffffffff
    for i = off + 1, off + n do c = CRC[(c ~ r.bytes:byte(i)) & 0xff] ~ (c >> 8) end
    return c ~ 0xffffffff
  end,
  inflate_into = function() error("the Mac's test reads stored zips only") end,
}

sys = {
  memory = function(pages)
    local cap = next_cap
    next_cap = next_cap + 1
    mem[cap] = { bytes = string.rep("\0", pages * 4096) }
    return cap
  end,
  memory_map = function(cap) return cap << 32 end,
  release = function(cap) mem[cap] = nil end,
  region_read = function(cap, off, n) return mem[cap].bytes:sub(off + 1, off + n) end,
  region_write = function(cap, off, data)
    local r = mem[cap]
    r.bytes = r.bytes:sub(1, off) .. data .. r.bytes:sub(off + #data + 1)
    return true
  end,
}

fs = {
  getattr = function(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return { kind = "file", size = size }
  end,
  read_into = function(path, cap, off, size)
    local f = io.open(path, "rb")
    if not f then return nil, "no such file" end
    f:seek("set", off)
    local data = f:read(size) or ""
    f:close()
    sys.region_write(cap, 0, data)
    return #data
  end,
}

function use(path)
  if path == "/Kosmos/Kits/xml" then return XML_KIT end
  if path == "/Kosmos/Kits/compress" then return compress end

  local name = path:match("^/Kosmos/Libraries/(.+)$")
  assert(name, "no such library here: " .. path)

  if name == "zip.lua" and not real_zip then
    return { write = function(spec) captured = spec.entries return true end }
  end

  if not loaded[name] then loaded[name] = dofile("user/lib/" .. name) end
  return loaded[name]
end

local writedoc = use("/Kosmos/Libraries/writedoc.lua")
local richtext = use("/Kosmos/Libraries/richtext.lua")
local docxwrite = use("/Kosmos/Libraries/docxwrite.lua")
local docxread = use("/Kosmos/Libraries/docxread.lua")
local ooxml = use("/Kosmos/Libraries/ooxml.lua")

local checks, fails = 0, 0

local function check(ok, what)
  if ok then checks = checks + 1 else fails = fails + 1 print("  FAIL: " .. what) end
end

-- The first place two values differ, as a path; nil when they are equal.
local function differ(a, b, path)
  path = path or "doc"
  if type(a) ~= type(b) then
    return ("%s: %s against %s"):format(path, tostring(a), tostring(b))
  end
  if type(a) ~= "table" then
    if a ~= b then return ("%s: %s against %s"):format(path, tostring(a), tostring(b)) end
    return nil
  end
  for k, v in pairs(a) do
    local d = differ(v, b[k], path .. "." .. tostring(k))
    if d then return d end
  end
  for k, v in pairs(b) do
    if a[k] == nil then return ("%s.%s: nothing against %s"):format(path, tostring(k), tostring(v)) end
  end
end

--------------------------------------------------------------------------
-- 1. Going round.
--------------------------------------------------------------------------

-- A document through `docxwrite` and back: the checked document, its
-- pictures and its counts.
local function round(doc, pictures)
  captured = nil
  local ok, why = docxwrite.write("/Home/round.docx", doc, {
    title = "Round", pictures = function(name) return pictures and { bytes = pictures[name] } end })
  assert(ok, why)

  local raw, pics, counts = docxread.read(ooxml.package(captured))
  assert(raw, pics)

  local back, bad = writedoc.check(raw)
  assert(back, bad)

  return back, pics, counts
end

local function deep_copy(t)
  if type(t) ~= "table" then return t end
  local out = {}
  for k, v in pairs(t) do out[k] = deep_copy(v) end
  return out
end

--
-- **What `docxwrite` says it does not keep**, done to the original so the
-- comparison is exact: a weight is Word's bold or not (SemiBold and Bold
-- are bold, the rest are not); a drop cap is its first letter; a picture
-- is `imageN` in the order the body shows them; `ligatures` is not
-- written. Anything else that differs is this reader's fault.
--
local function as_written(doc)
  local out = deep_copy(doc)
  local BOLD = { SemiBold = "Bold", Bold = "Bold" }

  local function weight(t)
    if t.weight then t.weight = BOLD[t.weight] or "Regular" end
  end

  for _, s in ipairs(out.styles) do weight(s) s.drop_cap_lines = 0 end

  local pictures, n = {}, 0

  richtext.each_text(out.body, function(p) for _, r in ipairs(p.runs) do weight(r) end end)

  for _, p in ipairs(out.body) do
    p.drop_cap_lines = nil
    if p.picture then
      local new = pictures[p.picture.name]
      if not new then
        n = n + 1
        new = ("pictures/image%d.%s"):format(n, p.picture.name:match("%.(%w+)$"):lower())
        pictures[p.picture.name] = new
      end
      p.picture.name = new
    end
  end

  -- Checked again: a weight made Regular in a Regular style is no longer
  -- the run's own.
  return assert(writedoc.check(out)), pictures
end

local function cell(text, look)
  local r = { text = text }
  for k, v in pairs(look or {}) do r[k] = v end
  return { style = "Body", runs = { r } }
end

local PNG = "\137PNG\r\n\26\n-not-a-real-picture-but-bytes-to-carry"

local everything = assert(writedoc.check{ format = "kosmos-write", version = 1,
  paper = { name = "Letter", landscape = true },
  margins_mm = { top = 20, bottom = 22.5, left = 18, right = 30 },
  header = { on = true, from_top_mm = 10, left = "Quarterly <notes> & figures", middle = "", right = "{date}" },
  footer = { on = true, from_bottom_mm = 7, left = "", middle = "Page {page} of {pages}", right = "{title}" },
  first = { on = true, header = { middle = "Only the first" }, footer = {} },
  facing = true, hyphenation = true, language = "es",
  body = {
    { style = "Title", runs = { { text = "A <title> & more" } } },
    { style = "Subtitle", runs = { { text = "under it" } } },
    { style = "Heading 1", runs = { { text = "First" } } },
    { style = "Body", align = "justify", runs = {
      { text = "plain " }, { text = "bold", weight = "Bold" }, { text = " " },
      { text = "semi", weight = "SemiBold" }, { text = " light", weight = "Light" },
      { text = " italic", italic = true }, { text = " under", underline = true },
      { text = " struck", strike = true }, { text = " red", colour = "#c0392b" },
      { text = " big", size_pt = 14.5 }, { text = " mono", face = "IBM Plex Mono" },
      { text = "\tafter a tab\nand a break" } } },
    { style = "Body", before_pt = 3, after_pt = 15, spacing_lines = 1.5,
      indent_left_mm = 12, indent_right_mm = 4, indent_first_mm = -6,
      keep_with_next = true, runs = { { text = "laid out" } } },
    { style = "Body", indent_first_mm = 8, align = "center", runs = { { text = "indented" } } },
    { style = "Body", runs = { { text = "call " }, { text = "it", char_style = "Code" },
                               { text = "now", char_style = "Emphasis", weight = "Bold" } } },
    { style = "Body", list = "number", runs = { { text = "first" } } },
    { style = "Body", list = "number", runs = { { text = "second" } } },
    { style = "Body", list = "bullet", page_break_before = true, runs = { { text = "dot" } } },
    { style = "Body", runs = {} },
    { style = "Quote", runs = { { text = "said ", comment = 1 }, { text = "twice", comment = 1, italic = false } } },
    { style = "Body", runs = { { text = "a " }, { text = "link", link = "https://example.org/?a=1&b=2" },
                               { text = " in", link = "https://example.org/?a=1&b=2", weight = "Bold" },
                               { text = " two, " }, { text = "bare", link = "mailto:ana@example.org", underline = false,
                                 colour = "#000000" } } },
    { style = "Caption", runs = { { text = "a caption with a ", comment = 2 }, { text = "note" } } },
    { style = "Body", table = { columns = 3, header = true, rows = {
      { cell("Planet"), cell("Moons"), cell("Rings") },
      { cell("Mars"), cell("2"), cell("no", { italic = true }) },
      { cell("Saturn"), cell("146"), { style = "Caption", align = "right", runs = { { text = "yes" } } } } } } },
    { style = "Body", runs = { { text = "between tables" } } },
    { style = "Body", align = "center", table = { columns = 1, rows = { { cell("Boxed") } },
      box = { width_mm = 60, fill = "#eef3fb" } } },
    { style = "Body", table = { columns = 1, rows = { { cell("Bare box") } },
      box = { width_mm = 40, border = false } } },
    { style = "Body", picture = { name = "pictures/Moon.PNG", width_mm = 40, height_mm = 30 } },
    { style = "Body", align = "center", picture = { name = "pictures/Moon.PNG", width_mm = 20, height_mm = 15 } },
    { style = "Body", shape = { kind = "star", width_mm = 40, height_mm = 30, fill = "#d35400" } },
    { style = "Body", shape = { kind = "arrow", width_mm = 50, height_mm = 20 } },
    { style = "Body", table = { columns = 3, chart = { kind = "bar", height_mm = 60 }, rows = {
      { cell(""), cell("2025"), cell("2026") },
      { cell("North"), cell("12"), cell("14.5") },
      { cell("South"), cell("7"), cell("-3") } } } },
    { style = "Body", table = { columns = 2, chart = { kind = "pie", height_mm = 50 }, rows = {
      { cell(""), cell("Share") }, { cell("Ours"), cell("60") }, { cell("Theirs"), cell("40") } } } },
    { style = "Body", runs = { { text = "the end" } } },
  },
  comments = { { id = 1, text = "Is this right?" }, { id = 2, text = "Two lines\nof comment" } },
})

do
  local want, renamed = as_written(everything)
  local back, pics, counts = round(everything, { ["pictures/Moon.PNG"] = PNG })
  local d = differ(want, back)

  check(d == nil, "going round: " .. tostring(d))
  check(pics[renamed["pictures/Moon.PNG"]] == PNG, "the picture's bytes came back")
  check(docxread.note(counts) == "", "Write's own file needed a note: " .. docxread.note(counts))

  local again = round(back, pics)
  d = differ(back, again)
  check(d == nil, "a second trip changed something: " .. tostring(d))
end

-- A new document, as Write starts one, goes round untouched.
do
  local new = writedoc.check(writedoc.new())
  local want = as_written(new)
  local back = round(new)
  local d = differ(want, back)
  check(d == nil, "a new document going round: " .. tostring(d))
end

-- A4 upright, every style Write has, no comments, page numbers off.
do
  local doc = assert(writedoc.check{ format = "kosmos-write", version = 1,
    paper = { name = "A4" }, footer = { on = true, middle = "" },
    body = { { style = "Heading 2", runs = { { text = "Two" } } },
             { style = "Body", runs = { { text = "x", size_pt = 9, colour = "#000000" } } } } })
  local back = round(doc)
  local d = differ(as_written(doc), back)
  check(d == nil, "A4 without page numbers going round: " .. tostring(d))
end

-- Footnotes going round: in a paragraph, against a word in another look, in a
-- table's cell and with no words; and an endnote made one.
do
  local N = richtext.NOTE
  local doc = assert(writedoc.check{ format = "kosmos-write", version = 1, paper = { name = "A4" }, body = {
    { style = "Body", runs = { { text = "One" }, { text = N, note = "First & <last>" }, { text = " bold", weight = "Bold" },
                               { text = N, note = "" }, { text = N, note = "Third" } } },
    { style = "Body", table = { columns = 2, rows = { { { runs = { { text = "Cell" }, { text = N, note = "Fourth" } } },
                                                        { runs = { { text = "Next" } } } } } } } } })
  local back, _, counts = round(doc)
  local said = {}
  for i, n in ipairs(richtext.notes(back.body)) do said[i] = n.text .. "@" .. (n.a.row or 0) .. ":" .. n.a.at end
  check(table.concat(said, "|") == "First & <last>@0:4|@0:12|Third@0:15|Fourth@1:5" and next(counts) == nil,
        "footnotes going round: " .. table.concat(said, "|"))
  local d = differ(as_written(doc), back)
  check(d == nil, "a document with footnotes: " .. tostring(d))
end

-- Sections going round: ended by words, by nothing, by a table and by a table
-- of contents; in columns, on another paper, with their own words or none.
do
  local W = writedoc
  local A5 = { name = "Custom", width_mm = 150, height_mm = 200 }
  local grid = { columns = 1, rows = { { { runs = { { text = "Cell" } } } } } }
  local function words(text, section) return { style = "Body", runs = { { text = text } }, section = section } end
  local doc = assert(W.check{ format = "kosmos-write", version = 1, paper = { name = "A4" },
    header = { on = true, middle = "Report" }, first = { on = true, header = { left = "Cover" } },
    margins_mm = { top = 25, bottom = 25, left = 25, right = 25 }, body = {
    words("One"), words("Two", { paper = { name = "A4" }, columns = { count = 2, gap_mm = 10 }, new_page = false }),
    { style = "Body", runs = {} },
    { style = "Body", section = { paper = { name = "A4", landscape = true }, margins_mm = { top = 12, bottom = 12,
      left = 15, right = 15 }, header = { right = "Tables" }, footer = { left = "Wide" } }, table = grid },
    { style = "Body", contents = { levels = 2 }, section = { paper = A5, header = {}, footer = {} } },
    words("Last", { paper = A5, columns = { count = 3, gap_mm = 5 }, new_page = false }) } })
  local back, _, counts = round(doc)
  local d = differ(as_written(doc), back)
  check(d == nil and next(counts) == nil, "sections going round: " .. tostring(d))
  local all = W.sections(back)
  check(#all == 5 and all[3].header.right == "Tables" and all[4].header.right == "" and all[5].columns.count == 3
        and not all[5].new_page and not all[5].own, "the sections read back")
end

-- A table of contents going round, and one as Word writes it: a link and a
-- page field in each entry, and the field's end in a paragraph of its own.
do
  local doc = assert(writedoc.check{ format = "kosmos-write", version = 1, body = {
    { style = "Body", contents = { levels = 2 } },
    { style = "Heading 1", runs = { { text = "One" } } },
    { style = "Heading 2", runs = { { text = "Two" } } },
    { style = "Body", runs = { { text = "Words" } } } } })
  local back, _, counts = round(doc)
  check(#back.body == 4 and back.body[1].contents and back.body[1].contents.levels == 2
        and richtext.plain(back.body[2]) == "One" and not counts.fields,
        "a table of contents going round: " .. #back.body .. " paragraphs")

  local function field(kind) return '<w:r><w:fldChar w:fldCharType="' .. kind .. '"/></w:r>' end
  local function instr(s) return '<w:r><w:instrText xml:space="preserve">' .. s .. "</w:instrText></w:r>" end
  local function entry(before, text)
    return "<w:p>" .. before .. '<w:hyperlink w:anchor="_Toc1"><w:r><w:t>' .. text .. "</w:t></w:r><w:r><w:tab/></w:r>"
           .. field("begin") .. instr(" PAGEREF _Toc1 \\h ") .. field("separate") .. "<w:r><w:t>7</w:t></w:r>"
           .. field("end") .. "</w:hyperlink></w:p>"
  end
  local toc = "<w:sdt><w:sdtContent><w:p><w:r><w:t>Contents</w:t></w:r></w:p>"
    .. entry(field("begin") .. instr(' TOC \\o "1-3" \\h \\z \\u ') .. field("separate"), "One")
    .. entry("", "Two") .. "<w:p>" .. field("end") .. "</w:p></w:sdtContent></w:sdt>"

  for _, f in ipairs(captured) do
    if f.name == "word/document.xml" then
      f.text = f.text:gsub("<w:body><w:p>.-</w:p><w:p>.-</w:p>", function() return "<w:body>" .. toc end)
    end
  end

  local raw, _, seen = docxread.read(ooxml.package(captured))
  local words = {}
  for i, p in ipairs(raw.body) do words[i] = p.contents and "[" .. p.contents.levels .. "]" or richtext.plain(p) end
  check(table.concat(words, "|") == "Contents|[3]|One|Two|Words" and not seen.fields,
        "Word's own table of contents: " .. table.concat(words, "|"))
end

-- The XML Kit's filter: calls only for the names asked for, and text
-- only inside them.
do
  local seen = {}
  local ok = XML_KIT.parse('<a xmlns:x="urn:x"><x:p><x:q>in</x:q> out <b>deep</b></x:p>after</a>', {
    ns = { ["urn:x"] = "x" }, only = { ["x:q"] = true, b = true },
    open = function(name) seen[#seen + 1] = "<" .. name end,
    text = function(s) seen[#seen + 1] = s end,
    close = function(name) seen[#seen + 1] = "/" .. name end })
  check(ok and table.concat(seen, ",") == "<x:q,in,/x:q,<b,deep,/b",
        "the filter: " .. table.concat(seen, ","))

  local raised = pcall(XML_KIT.parse, "<a/>", { open = function() error("from a handler") end })
  check(raised == false, "an error in a handler is raised from parse")
  local nope, why = XML_KIT.parse("<a>", {})
  check(nope == nil and why:find("line 1", 1, true), "an unfinished document refused: " .. tostring(why))
end

--------------------------------------------------------------------------
-- 2. The other side's files.
--------------------------------------------------------------------------

real_zip = true

-- A body's words, a line a paragraph, a table's cells joined by " | ".
local function words(doc)
  local out = {}
  for _, p in ipairs(doc.body) do
    if p.table then
      for _, row in ipairs(p.table.rows) do
        local cells = {}
        for _, c in ipairs(row) do cells[#cells + 1] = richtext.plain(c) end
        out[#out + 1] = table.concat(cells, " | ")
      end
    elseif p.picture then
      out[#out + 1] = "[picture " .. p.picture.name .. "]"
    elseif p.shape then
      out[#out + 1] = "[shape " .. p.shape.kind .. "]"
    else
      out[#out + 1] = richtext.plain(p)
    end
  end
  return out
end

local function same_lines(got, want, what)
  local d = differ(want, got, what)
  check(d == nil, d or "")
  if d then
    for i, line in ipairs(got) do print(("    %2d %s"):format(i, line)) end
  end
end

local function style_of(doc, p) return writedoc.style(doc, p.style) end

do
  local doc, pictures, note = docxread.open(fixtures .. "/word.docx")
  check(doc ~= nil, "word.docx would not open: " .. tostring(pictures))

  if doc then
    same_lines(words(doc), {
      "A Field Report",
      "Written by the survey team",
      "Survey",
      "The ridge was steeper than the maps said by far." .. richtext.NOTE,
      "Recorded on 3 December 2026 in the log.",
      "Check the second camp",
      "[picture pictures/image1.png]",
      "Pack the ropes",
      "Pack the lamps",
      "Crater | Depth",
      "Tycho | 4.8 km",
      "Red ink and a box",
      "Boxed aside",
      "After the break",
    }, "word.docx")

    check(note == "1 floating picture placed in the text; 2 tracked changes accepted; "
          .. "1 field shown as its last result; 1 text box set in the text",
          "word.docx's note: " .. tostring(note))
    local foot = richtext.notes(doc.body)
    check(#foot == 1 and foot[1].text == "Measured twice.", "word.docx's footnote")

    check(doc.paper.name == "Letter" and not doc.paper.landscape, "Letter, upright")
    check(doc.margins_mm.left == 25.4 and doc.margins_mm.top == 25.4, "an inch of margin")
    check(doc.header.left == "Expedition notes", "the header's words: " .. doc.header.left)
    check(doc.footer.middle == "{page}", "the footer numbers the pages: " .. doc.footer.middle)
    check(doc.language == "en-us", "in English")
    check(pictures["pictures/image1.png"] and pictures["pictures/image1.png"]:sub(2, 4) == "PNG",
          "the picture's bytes")

    local body = doc.body
    local title = style_of(doc, body[1])
    check(body[1].style == "Title" and title.face == "Aptos Display" and title.size_pt == 28,
          "the title in the theme's heading face, 28 points")
    check(body[2].style == "Body", "Normal is Write's Body")
    local body_style = writedoc.style(doc, "Body")
    check(body_style.face == "Aptos" and body_style.size_pt == 12 and body_style.after_pt == 8
          and body_style.spacing_lines == 1.16, "Body made whole from the document's defaults")
    local h1 = style_of(doc, body[3])
    check(body[3].style == "Heading 1" and h1.keep_with_next and h1.colour == "#0f4761"
          and h1.size_pt == 20 and h1.after_pt == 4 and h1.face == "Aptos Display",
          "heading 1 named Heading 1, whole from Normal and its own")
    check(h1.next == "Body", "a heading's next style")

    local runs = body[4].runs
    check(runs[2].text == "steeper" and runs[2].weight == "Bold" and runs[2].italic,
          "a bold italic run")

    local link_runs = body[5].runs
    check(#link_runs >= 2 and link_runs[#link_runs - 1].link == "https://example.com/log"
          and link_runs[#link_runs - 1].colour == "#467886",
          "a link, in its character style's colour")

    check(body[6].runs[1].comment == 1 and doc.comments[1].text == "Which camp is second?",
          "the comment and its words")
    check(body[7].picture and body[7].picture.width_mm == 20 and body[7].picture.height_mm == 10,
          "the floating picture at its size")
    check(body[8].list == "bullet" and body[8].style == "List Paragraph"
          and style_of(doc, body[8]).indent_left_mm == 12.7, "a bulleted List Paragraph")
    check(body[10].table and body[10].table.header and body[10].table.columns == 2,
          "the table's header row")
    check(body[11].runs[1].colour == "#c00000" and body[11].runs[1].size_pt == 14
          and body[11].runs[1].underline, "red, 14 points, underlined")
    check(body[12].table and body[12].table.box and body[12].table.box.width_mm == 50
          and body[12].table.box.fill == "#fff2cc", "the text box as a box, 50 mm, its fill")
    check(body[13].page_break_before and body[13].align == "center",
          "the page break before the last paragraph")
  end
end

do
  local doc, pictures, note = docxread.open(fixtures .. "/pages.docx")
  check(doc ~= nil, "pages.docx would not open: " .. tostring(pictures))

  if doc then
    same_lines(words(doc), {
      "Garden Plan",
      "Spring beds, first draft.",
      "Tomatoes",
      "Basil",
      "[picture pictures/pixel.png]",
      "Bed | Plant | Water",
      "North | Kale | Daily",
      "Water before nine.",
    }, "pages.docx")

    check(note == "", "pages.docx needed a note: " .. tostring(note))
    check(doc.paper.name == "A4" and doc.margins_mm.left == 20, "A4, 20 mm margins")
    check(doc.footer.right:find("{page}", 1, true), "the page number as fldSimple: " .. doc.footer.right)
    check(doc.body[3].list == "bullet", "a bulleted item")
    check(doc.body[5].picture.width_mm == 30 and doc.body[5].align == "center",
          "the inline picture, 30 mm, centred")
    local title = writedoc.style(doc, "Title")
    check(title.weight == "Bold" and title.face == "Helvetica Neue" and title.size_pt == 28,
          "Pages' title")
    check(doc.body[1].style == "Title" and doc.body[2].style == "Body"
          and writedoc.style(doc, "Normal") ~= nil
          and writedoc.style(doc, "Body").colour == "#222222"
          and writedoc.style(doc, "Body").spacing_lines == 1.2, "Pages' Body, its own style")
    local last = doc.body[7].runs[1]
    check(last.face == nil and last.weight == "Medium" and last.size_pt == 13,
          "a face's weight read from its name")
    check(doc.body[6].table and not doc.body[6].table.header and doc.body[6].table.columns == 3,
          "a table without a header row")
  end
end

do
  local doc, _, note = docxread.open(fixtures .. "/libreoffice.docx")
  check(doc ~= nil, "libreoffice.docx would not open: " .. tostring(_))

  if doc then
    same_lines(words(doc), {
      "Acta de la reunión",
      "Se leyeron las actas anteriores.",
      "Nota al margen",
      "Presupuesto",
      "Calendario",
      "Tema | Responsable | ",
      " | Lucía | Martes",
      "Fin del acta.",
    }, "libreoffice.docx")

    check(note == "1 text box set in the text; 1 list item at a deeper level made one level; "
          .. "2 merged cells split", "libreoffice.docx's note: " .. tostring(note))
    check(doc.paper.name == "A4" and doc.paper.landscape, "A4 landscape")
    check(doc.language == "es" and doc.hyphenation, "Spanish, hyphenated")
    local h1 = writedoc.style(doc, "Heading 1")
    check(h1.face == "Liberation Sans" and h1.weight == "Bold" and h1.size_pt == 18
          and h1.keep_with_next and h1.before_pt == 12, "a style whole from three parents")
    check(writedoc.style(doc, "Body").face == "Liberation Serif", "Normal as Body")
    check(writedoc.style(doc, "Heading").face == "Liberation Sans", "Heading, a parent, offered too")
    check(doc.body[2].style == "Body Text", "LibreOffice's Body Text")
    check(doc.body[4].list == "number" and doc.body[5].list == "number", "numbered items")
    check(doc.body[7].align == "justify" and doc.body[7].runs[1].weight == "Bold",
          "justified, bold")
    check(doc.body[3].table and doc.body[3].table.box and doc.body[3].table.box.fill == "#ddeeff"
          and doc.body[3].table.box.width_mm == 42.3, "a VML text box as a box")
  end
end

-- Links in files other programs write, as a run's `link`.
do
  local function link_of(file, text)
    local raw = docxread.read(assert(ooxml.open(fixtures .. "/" .. file)))
    for _, p in ipairs(raw.body) do
      for _, r in ipairs(p.runs or {}) do
        if r.text == text then return r.link end
      end
    end
  end

  check(link_of("word.docx", "the log") == "https://example.com/log", "w:hyperlink's address")
  check(link_of("libreoffice.docx", "las actas") == "https://example.org/actas",
        "a HYPERLINK field's address")
  check(link_of("libreoffice.docx", " anteriores.") == nil, "the link ends with its field")
end

-- A file that is not one is refused, with why.
do
  local ok, why = docxread.read(ooxml.package{ ["[Content_Types].xml"] = "<Types/>" })
  check(ok == nil and why:find("names no main part"), "a package without a document refused")

  local doc, bad = docxread.read(ooxml.package{
    ["_rels/.rels"] = '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      .. '<Relationship Id="r" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
    ["[Content_Types].xml"] = '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      .. '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
    ["word/document.xml"] = "<w:document><broken" })
  check(doc == nil and bad:find("word/document.xml: line 1", 1, true), "malformed XML refused: " .. tostring(bad))
end

--------------------------------------------------------------------------
-- 3. A hundred pages, measured.
--------------------------------------------------------------------------

if measuring then
  real_zip = false

  local body = {}
  for i = 1, 3000 do
    if i % 40 == 1 then
      body[#body + 1] = { style = "Heading 1", runs = { { text = "Chapter " .. i } } }
    else
      body[#body + 1] = { style = "Body", runs = {
        { text = "Some words of a paragraph that goes on for a while, " },
        { text = "a bold phrase", weight = "Bold" },
        { text = " and then the rest of it, which is long enough to wrap twice on a page." } } }
    end
  end

  local doc = assert(writedoc.check{ format = "kosmos-write", version = 1, body = body })

  docxwrite.write("/Home/big.docx", doc, {})
  local pkg = ooxml.package(captured)
  local xmlbytes = pkg:part("word/document.xml")
  local xml = XML_KIT
  local NS = ooxml.NS

  local function time(what, f)
    local best = math.huge
    for _ = 1, 5 do
      local t = os.clock()
      f()
      best = math.min(best, os.clock() - t)
    end
    print(("  %-44s %7.1f ms"):format(what, best * 1000))
    return best
  end

  local elements = 0
  xml.parse(xmlbytes, { ns = NS, open = function() elements = elements + 1 end })

  print(("  100 pages: %d paragraphs, %.2f MB of document.xml, %d elements")
        :format(#body, #xmlbytes / 1048576, elements))

  local bare = time("expat alone (no handlers)", function() assert(xml.parse(xmlbytes, { ns = NS })) end)
  local calls = time("every event a Lua call, doing nothing", function()
    assert(xml.parse(xmlbytes, { ns = NS, open = function() end, text = function() end,
                                 close = function() end }))
  end)
  time("only w:p, w:r, w:t (the filter)", function()
    assert(xml.parse(xmlbytes, { ns = NS, only = { ["w:p"] = true, ["w:r"] = true, ["w:t"] = true },
                                 open = function() end, text = function() end, close = function() end }))
  end)
  local whole = time("docxread.read, the whole document", function()
    local fresh = ooxml.package(captured)
    assert(docxread.read(fresh))
  end)

  print(("  the calls are %.0f%% of reading; expat %.0f%%")
        :format((calls - bare) / whole * 100, bare / whole * 100))
end

print(("docxread: %d checks, %d failed"):format(checks, fails))
if fails > 0 then os.exit(1) end

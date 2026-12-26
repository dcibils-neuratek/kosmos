-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Word's DOCX into a Kosmos Write document (`docs/write.md` R3,
-- `docs/office.md` O7).
--
--   local docxread = use("/Kosmos/Libraries/docxread.lua")
--   local doc, pictures, note = docxread.open("/Home/Letter.docx")
--   -- doc: checked by writedoc; pictures: { ["pictures/image1.png"] = bytes }
--   -- note: "1 floating picture placed in the text; 1 tracked change accepted"
--
--   local raw, pictures, notes = docxread.read(pkg)   -- an ooxml package
--
-- **What comes across**: paragraphs and their runs, with each run's face,
-- weight, italic, underline, strike-through, size and colour; the
-- paragraph styles, each made whole from Word's chain of parents and its
-- document defaults, as Write's styles are; lists, bulleted or numbered;
-- tables, with a header row; pictures, shapes and charts in the text; the
-- page's size, orientation and margins; the header's words and whether the
-- footer numbers the pages; facing pages, hyphenation and the language;
-- comments; and links, as a run's `link`.
--
-- **What has nowhere to go here is simplified, and counted**, and the
-- counts are the note Write shows under the title (`docxread.note`): a
-- floating picture placed where it is anchored, a tracked change accepted,
-- a field shown as its last result, a text box set in the text, a list's
-- deeper levels made one, a cell merged across columns split, a later
-- section's own first page. Nothing is dropped without a count
-- but what a person would not miss (bookmarks, proofing marks, Word's
-- private settings).
--
-- **One door per thing**: the package is `ooxml.lua`'s, the XML the XML
-- Kit's, and the document `writedoc`'s - what is returned is checked by
-- `writedoc.check` like any `.write` file, so nothing here can hand Write
-- a field it did not declare. Reading what `docxwrite` wrote gives the
-- document back (`tools/test_docxread.lua`, *held by going round*), but for
-- what that writer itself says it does not keep.
--
-- **Measures**: Word's are twentieths of a point, half points for a size,
-- and EMUs - 36,000 to the millimetre - for a drawing. Millimetres are kept
-- to a tenth, which is finer than a twentieth of a point can say twice.

local docxread = {}

local ooxml = use("/Kosmos/Libraries/ooxml.lua")
local writedoc = use("/Kosmos/Libraries/writedoc.lua")
local richtext = use("/Kosmos/Libraries/richtext.lua")
local headfoot = use("/Kosmos/Libraries/headfoot.lua")

-- Word's fields a header may hold, by Write's names.
local MARGIN_FIELDS = { PAGE = "page", NUMPAGES = "pages", SECTIONPAGES = "pages", TITLE = "title",
                        DATE = "date" }

--------------------------------------------------------------------------
-- Words and numbers as Word writes them.
--------------------------------------------------------------------------

local function mm_of_twips(v)
  v = tonumber(v)
  if not v then return nil end
  return math.floor(v / 20 * 25.4 / 72 * 10 + 0.5) / 10
end

local function pt_of_twips(v)
  v = tonumber(v)
  if not v then return nil end
  return v / 20
end

local function mm_of_emu(v)
  v = tonumber(v)
  if not v then return nil end
  return math.floor(v / 36000 * 10 + 0.5) / 10
end

-- A toggle: there, or there and saying yes; there and saying no is no.
local OFF = { ["0"] = true, ["false"] = true, off = true, none = true }

local function on(a)
  local v = a["w:val"]
  return v == nil or not OFF[v]
end

local function colour_of(v)
  if v == "auto" then return "#000000" end
  if type(v) == "string" and v:find("^%x%x%x%x%x%x$") then return "#" .. v:lower() end
end

local JC = { left = "left", start = "left", center = "center", right = "right",
             ["end"] = "right", both = "justify", distribute = "justify" }

-- A face's name that carries its weight, as Windows names a face's
-- weights: "Segoe UI Semibold" is Segoe UI, SemiBold.
local WEIGHT_WORDS = {
  { " Semibold$", "SemiBold" }, { " SemiBold$", "SemiBold" }, { " Semi Bold$", "SemiBold" },
  { " DemiBold$", "SemiBold" }, { " Demibold$", "SemiBold" }, { " ExtraBold$", "Bold" },
  { " Black$", "Bold" }, { " Heavy$", "Bold" }, { " Bold$", "Bold" },
  { " Medium$", "Medium" }, { " ExtraLight$", "Light" }, { " Thin$", "Light" },
  { " Light$", "Light" },
}

local function split_face(face)
  for _, w in ipairs(WEIGHT_WORDS) do
    local base = face:gsub(w[1], "")
    if base ~= face and base ~= "" then return base, w[2] end
  end
  return face, nil
end

-- What a note says, in the order it says it, singular and plural.
local NOTES = {
  { "floating", "floating picture placed in the text", "floating pictures placed in the text" },
  { "changes", "tracked change accepted", "tracked changes accepted" },
  { "fields", "field shown as its last result", "fields shown as their last results" },
  { "text_boxes", "text box set in the text", "text boxes set in the text" },
  { "levels", "list item at a deeper level made one level", "list items at deeper levels made one level" },
  { "merged", "merged cell split", "merged cells split" },
  { "nested_tables", "table inside a table set as its text", "tables inside tables set as their text" },
  { "cell_pictures", "picture in a table left out", "pictures in tables left out" },
  { "columns", "table column past the twentieth left out", "table columns past the twentieth left out" },
  { "unshown", "picture in a format Write cannot show left out", "pictures in formats Write cannot show left out" },
  { "shapes", "shape drawn as a rectangle", "shapes drawn as rectangles" },
  { "charts", "chart drawn as columns", "charts drawn as columns" },
  { "notes", "endnote made a footnote", "endnotes made footnotes" },
  { "equations", "equation shown as its text", "equations shown as their text" },
  { "sections", "section's own first page made like the rest", "sections' own first pages made like the rest" },
  { "hidden", "stretch of hidden text left out", "stretches of hidden text left out" },
}

docxread.NOTES = NOTES

-- `counts` as the sentence under the title: "" when nothing was simplified.
function docxread.note(counts)
  local out = {}

  for _, n in ipairs(NOTES) do
    local k = counts[n[1]] or 0
    if k > 0 then out[#out + 1] = ("%d %s"):format(k, k == 1 and n[2] or n[3]) end
  end

  return table.concat(out, "; ")
end

--------------------------------------------------------------------------
-- Properties: a paragraph's and a run's, wherever they are written.
--------------------------------------------------------------------------

-- One child of `w:pPr` into `t`.
local function read_ppr(name, a, t)
  if name == "w:pStyle" then t.style_id = a["w:val"]
  elseif name == "w:jc" then t.align = JC[a["w:val"]]
  elseif name == "w:spacing" then
    t.before_pt = pt_of_twips(a["w:before"]) or t.before_pt
    t.after_pt = pt_of_twips(a["w:after"]) or t.after_pt
    local line = tonumber(a["w:line"])
    local rule = a["w:lineRule"] or "auto"
    if line and rule == "auto" then
      t.spacing_lines = math.floor(line / 240 * 100 + 0.5) / 100
    end
  elseif name == "w:ind" then
    t.indent_left_mm = mm_of_twips(a["w:left"] or a["w:start"]) or t.indent_left_mm
    t.indent_right_mm = mm_of_twips(a["w:right"] or a["w:end"]) or t.indent_right_mm
    if a["w:hanging"] then
      t.indent_first_mm = -mm_of_twips(a["w:hanging"])
    elseif a["w:firstLine"] then
      t.indent_first_mm = mm_of_twips(a["w:firstLine"])
    end
  elseif name == "w:keepNext" then t.keep_with_next = on(a)
  elseif name == "w:pageBreakBefore" then t.page_break_before = on(a)
  elseif name == "w:numId" then t.num_id = a["w:val"]
  elseif name == "w:ilvl" then t.ilvl = tonumber(a["w:val"])
  end
end

-- One child of `w:rPr` into `t`.
local function read_rpr(name, a, t)
  if name == "w:rStyle" then t.rstyle_id = a["w:val"]
  elseif name == "w:rFonts" then
    local face = a["w:ascii"] or a["w:hAnsi"]
    if face then t.face, t.theme_face = face, nil
    elseif a["w:asciiTheme"] or a["w:hAnsiTheme"] then
      t.theme_face, t.face = a["w:asciiTheme"] or a["w:hAnsiTheme"], nil
    end
  elseif name == "w:b" then t.bold = on(a)
  elseif name == "w:i" then t.italic = on(a)
  elseif name == "w:strike" or name == "w:dstrike" then t.strike = on(a)
  elseif name == "w:u" then t.underline = on(a)
  elseif name == "w:sz" then
    local v = tonumber(a["w:val"])
    if v then t.size_pt = v / 2 end
  elseif name == "w:color" then t.colour = colour_of(a["w:val"]) or t.colour
  elseif name == "w:vanish" then t.hidden = on(a)
  elseif name == "w:lang" then t.lang = a["w:val"]
  end
end

local function merge(into, from)
  if from then for k, v in pairs(from) do into[k] = v end end
  return into
end

--------------------------------------------------------------------------
-- The parts around the document: theme, styles, numbering, settings.
--------------------------------------------------------------------------

-- The theme's two faces, `minor` for text and `major` for headings.
local function read_theme(bytes)
  local faces, where = {}, nil

  if not bytes then return faces end

  ooxml.parse(bytes, {
    open = function(name, a)
      if name == "a:majorFont" then where = "major"
      elseif name == "a:minorFont" then where = "minor"
      elseif name == "a:latin" and where and not faces[where] then faces[where] = a.typeface
      end
    end,
    close = function(name)
      if name == "a:majorFont" or name == "a:minorFont" then where = nil end
    end,
  })

  return faces
end

-- styles.xml: every style by its id, and the document's defaults.
local function read_styles(bytes)
  local out = { by_id = {}, order = {}, defaults = { ppr = {}, rpr = {} } }

  if not bytes then return out end

  local style, target, depth, skip = nil, nil, 0, nil

  ooxml.parse(bytes, {
    open = function(name, a)
      depth = depth + 1
      if skip then return end

      if name == "w:style" then
        style = { id = a["w:styleId"], type = a["w:type"] or "paragraph",
                  default = a["w:default"] == "1" or a["w:default"] == "true",
                  ppr = {}, rpr = {} }
      elseif name == "w:pPrChange" or name == "w:rPrChange" or name == "w:tblStylePr" then
        skip = depth
      elseif name == "w:pPrDefault" then target = "dppr"
      elseif name == "w:rPrDefault" then target = "drpr"
      elseif name == "w:pPr" then
        target = style and "ppr" or (target == "dppr" and "dppr")
      elseif name == "w:rPr" then
        target = style and "rpr" or (target == "drpr" and "drpr")
      elseif style and name == "w:name" then style.name = a["w:val"]
      elseif style and name == "w:basedOn" then style.based_on = a["w:val"]
      elseif style and name == "w:next" then style.next_id = a["w:val"]
      elseif style and name == "w:qFormat" then style.quick = true
      elseif target == "ppr" then read_ppr(name, a, style.ppr)
      elseif target == "rpr" then read_rpr(name, a, style.rpr)
      elseif target == "dppr" then read_ppr(name, a, out.defaults.ppr)
      elseif target == "drpr" then read_rpr(name, a, out.defaults.rpr)
      end
    end,
    close = function(name)
      if skip == depth then skip = nil end
      depth = depth - 1
      if skip then return end

      if name == "w:style" then
        if style.id and not out.by_id[style.id] then
          out.by_id[style.id] = style
          out.order[#out.order + 1] = style
        end
        style, target = nil, nil
      elseif name == "w:pPr" or name == "w:rPr" or name == "w:pPrDefault"
             or name == "w:rPrDefault" then
        target = nil
      end
    end,
  })

  for _, s in ipairs(out.order) do
    if s.type == "paragraph" and s.name == "Body" then out.has_body = true end
    if s.default and not out.default_id and s.type == "paragraph" then out.default_id = s.id end
    if s.default and not out.default_char and s.type == "character" then
      out.default_char = s.id
    end
  end

  return out
end

-- A style's properties with its parents', the farthest first; `kind` is
-- "ppr" or "rpr".
local function chain(styles, id, kind)
  local list, seen = {}, {}
  local s = styles.by_id[id]

  while s and not seen[s] and #list < 32 do
    seen[s] = true
    table.insert(list, 1, s[kind])
    s = s.based_on and styles.by_id[s.based_on]
  end

  local out = {}
  for _, t in ipairs(list) do merge(out, t) end
  return out
end

-- numbering.xml: a list's number to what each of its levels shows.
local function read_numbering(bytes)
  local abstract, nums = {}, {}

  if not bytes then return nums end

  local cur_abs, cur_lvl, cur_num, depth, skip = nil, nil, nil, 0, nil

  ooxml.parse(bytes, {
    open = function(name, a)
      depth = depth + 1
      if skip then return end

      if name == "w:abstractNum" then
        cur_abs = {}
        abstract[a["w:abstractNumId"] or ""] = cur_abs
      elseif name == "w:lvl" and cur_abs then
        cur_lvl = tonumber(a["w:ilvl"]) or 0
      elseif name == "w:numFmt" and cur_abs and cur_lvl then
        cur_abs[cur_lvl] = a["w:val"]
      elseif name == "w:num" then
        cur_num = a["w:numId"]
      elseif name == "w:abstractNumId" and cur_num then
        nums[cur_num] = a["w:val"]
      elseif name == "w:lvlOverride" or name == "w:numberingChange" then
        skip = depth
      end
    end,
    close = function(name)
      if skip == depth then skip = nil end
      depth = depth - 1
      if name == "w:abstractNum" then cur_abs = nil
      elseif name == "w:lvl" then cur_lvl = nil
      elseif name == "w:num" then cur_num = nil
      end
    end,
  })

  local out = {}

  for num, abs in pairs(nums) do out[num] = abstract[abs] end

  return out
end

local function read_settings(bytes)
  local out = {}

  if not bytes then return out end

  ooxml.parse(bytes, { open = function(name, a)
    if name == "w:mirrorMargins" then out.facing = on(a)
    elseif name == "w:autoHyphenation" then out.hyphenation = on(a)
    end
  end })

  return out
end

--------------------------------------------------------------------------
-- A story: the body, a header, a footer, a comment, a text box - the
-- paragraphs, tables and drawings of one part.
--------------------------------------------------------------------------

-- What `mc:Choice` may require and still be read: drawings this reader
-- knows, and Word's own additions that change nothing it reads.
local KNOWN = { wps = true, wpg = true, wpc = true, wp14 = true, w14 = true, w15 = true,
                w16se = true, w16cid = true, a14 = true, v = true }

local function requires_known(req)
  for word in (req or ""):gmatch("%S+") do
    if not KNOWN[word] then return false end
  end
  return true
end

-- Elements read past whole: their insides are not the document's text.
local SKIP = {
  ["w:del"] = "changes", ["w:moveFrom"] = "changes", ["w:pPrChange"] = "changes",
  ["w:rPrChange"] = "changes", ["w:sectPrChange"] = "changes", ["w:tblPrChange"] = "changes",
  ["w:trPrChange"] = "changes", ["w:tcPrChange"] = "changes", ["w:tblGridChange"] = "changes",
  ["w:numberingChange"] = "changes", ["w:cellDel"] = "changes",
  ["w:sdtPr"] = true, ["w:sdtEndPr"] = true, ["w:fldData"] = true, ["w:tblStylePr"] = true,
  ["wp:docPr"] = true, ["w:tblGrid"] = true, ["m:oMathParaPr"] = true, ["m:rPr"] = true,
  ["v:fill"] = true, ["v:stroke"] = true, ["o:lock"] = true,
}

local PRESET = { rect = "rectangle", roundRect = "rounded", ellipse = "oval",
                 triangle = "triangle", star5 = "star", rightArrow = "arrow" }

-- The formats Write draws a picture in.
local SHOWN = { png = true, jpg = true, jpeg = true, webp = true, gif = true }

-- A name's prefix and local part, worked out once a name: a document
-- says `w:r` tens of thousands of times. A vocabulary is a few hundred
-- names; a document that invents more is worked out each time.
local SPLIT_P, SPLIT_L, split_kept = {}, {}, 0

local function split(name)
  local p = SPLIT_P[name]
  if p ~= nil then return p, SPLIT_L[name] end

  local l
  p, l = name:match("^(%w+):(.+)$")
  p, l = p or false, l or name

  if split_kept < 2048 then
    split_kept = split_kept + 1
    SPLIT_P[name], SPLIT_L[name] = p, l
  end

  return p, l
end

local function new_reader(ctx, part)
  local rels = ctx.pkg:relationships(part).by_id
  local R = {
    stack = {}, depth = 0, skip = nil,
    containers = { { blocks = {} } },
    frames = {},           -- what a text box inside a paragraph put aside
    p = nil, r = nil, d = nil,
    target = nil,          -- the properties being read: a table and its kind
    targets = {},
    link = nil, comments = {}, fields = {},
    table = nil, tables = {}, row = nil, cell = nil,
    sect = nil, sections = 0,
    taken = {},
  }

  local counts = ctx.counts

  local function count(k, n) counts[k] = (counts[k] or 0) + (n or 1) end

  local function container() return R.containers[#R.containers] end

  -- Whether a table of contents is open: its results are not the document's.
  function R.in_contents()
    for _, f in ipairs(R.fields) do
      if f.contents then return true end
    end
    return false
  end

  -- The run's words so far, as an item of the paragraph.
  local function flush_run()
    local r = R.r
    if r and #r.pieces > 0 then
      local text = table.concat(r.pieces)
      r.pieces = {}
      if R.in_contents() then
        -- Its entries are made from the headings.
      elseif r.props.hidden then
        count("hidden")
      elseif text ~= "" then
        R.p.items[#R.p.items + 1] = { text = text, props = r.props, link = r.link,
                                      comment = r.comment }
      end
    end
  end

  local function in_instruction()
    for _, f in ipairs(R.fields) do
      if f.phase == "instr" then return true end
    end
    return false
  end

  local function field_link()
    for i = #R.fields, 1, -1 do
      if R.fields[i].link then return R.fields[i].link end
    end
  end

  -- In a header or a footer, the field of Write's an instruction is.
  local function margin_field(instr)
    return R.margin and MARGIN_FIELDS[(instr:match("^%s*(%S+)") or ""):upper()]
  end

  -- An instruction's first word, and a link's address when it is one.
  local function field_ended(instr)
    local word = (instr:match("^%s*(%S+)") or ""):upper()
    if margin_field(instr) or word == "TOC" or R.in_contents() then return
    elseif word ~= "HYPERLINK" and word ~= "" then count("fields") end
  end

  local function hyperlink_of(instr)
    local word, rest = instr:match("^%s*(%S+)%s*(.*)$")
    if word and word:upper() == "HYPERLINK" then
      return rest:match('^"([^"]+)"') or rest:match("^(%S+)")
    end
  end

  local function begin_run()
    R.r = { props = {}, pieces = {}, link = R.link or field_link() }
    local active = R.comments[#R.comments]
    R.r.comment = active
  end

  -- A text box's paragraphs: aside until it closes, then the drawing's.
  local function push_frame()
    R.frames[#R.frames + 1] = { p = R.p, r = R.r, d = R.d, link = R.link,
                                target = R.target, targets = R.targets }
    R.p, R.r, R.d, R.target, R.targets = nil, nil, nil, nil, {}
    R.containers[#R.containers + 1] = { blocks = {} }
  end

  local function pop_frame()
    local blocks = table.remove(R.containers).blocks
    local f = table.remove(R.frames)
    R.p, R.r, R.d, R.link, R.target, R.targets = f.p, f.r, f.d, f.link, f.target, f.targets
    return blocks
  end

  local function relationship(id)
    return id and rels[id]
  end

  -- A picture's bytes into the document's pictures, under a name Write
  -- keeps: `pictures/` and the file's own name, made unique.
  local function picture(rid, w_mm, h_mm)
    local rel = relationship(rid)
    if not rel or rel.external then return nil end

    local file = rel.target:match("([^/]+)$") or "picture"
    local ext = (file:match("%.([^.]+)$") or ""):lower()

    if not SHOWN[ext] then count("unshown") return nil end

    local name = ctx.picture_names[rel.target]

    if not name then
      local bytes = ctx.pkg:part(rel.target)
      if not bytes then return nil end

      local base = file:gsub("[^%w_%-%.]", "_"):gsub("^[^%w]+", "")
      if base == "" or base:find("%.%.") then base = "picture." .. ext end
      base = base:sub(-60)

      name = "pictures/" .. base
      local n = 1
      while ctx.pictures[name] do
        n = n + 1
        name = ("pictures/%d-%s"):format(n, base)
      end

      ctx.pictures[name] = bytes
      ctx.picture_names[rel.target] = name
    end

    return { name = name, width_mm = w_mm or 50, height_mm = h_mm or 50 }
  end

  ---------------------------------------------------------------------
  -- A paragraph, finished: its runs and what sits among them, into Write's
  -- paragraphs.
  ---------------------------------------------------------------------

  local function finish_paragraph()
    local p = R.p
    R.p = nil

    if p.in_contents and #p.items == 0 then return end

    local own = p.ppr
    local base = {
      style_id = own.style_id, align = own.align, before_pt = own.before_pt,
      after_pt = own.after_pt, spacing_lines = own.spacing_lines,
      indent_left_mm = own.indent_left_mm, indent_right_mm = own.indent_right_mm,
      indent_first_mm = own.indent_first_mm, keep_with_next = own.keep_with_next,
      page_break_before = own.page_break_before,
    }

    if own.num_id then
      base.num_id, base.ilvl = own.num_id, own.ilvl or 0
    end

    local out = {}
    local carried = R.pending_break
    R.pending_break = nil

    local function text_para(items, broken)
      local q = merge({}, base)
      q.items = items
      if broken then q.page_break_before = true end
      out[#out + 1] = q
    end

    local group, broken = {}, false

    local function close_group(always)
      if #group > 0 or always then text_para(group, broken) end
      group, broken = {}, false
    end

    local any_special = false

    for _, it in ipairs(p.items) do
      if it.text then
        group[#group + 1] = it
      elseif it.page_break then
        if #group > 0 then close_group() end
        broken = true
      else
        any_special = true
        if #group > 0 then close_group() end
        if it.blocks then
          -- A text box: one paragraph is a box of one cell; more are set
          -- in the text where it was anchored.
          for _, b in ipairs(it.blocks) do out[#out + 1] = b end
        else
          local q = merge({}, base)
          q.special = it
          if broken then q.page_break_before = true end
          broken = false
          out[#out + 1] = q
        end
      end
    end

    if #group > 0 then
      close_group()
    elseif broken then
      -- A page break that ends a paragraph, or is all of one, is a page
      -- break before the next: Write's.
      R.pending_break = true
    elseif #out == 0 then
      close_group(true)
    end

    -- A page break that ended the paragraph before begins this one.
    if carried and out[1] then out[1].page_break_before = true end

    local blocks = container().blocks

    -- An empty paragraph after a table or a table of contents, there only to
    -- end the section, is Word's and not the document's.
    local last = blocks[#blocks]
    local only_ends = own.sect and last and (last.table or last.special) and #p.items == 0
                      and not own.style_id

    if not only_ends then
      for _, q in ipairs(out) do blocks[#blocks + 1] = q end
    end

    if own.sect and blocks[#blocks] then blocks[#blocks].ends = own.sect end
  end

  ---------------------------------------------------------------------
  -- A drawing, finished.
  ---------------------------------------------------------------------

  local function finish_drawing()
    local d = R.d
    R.d = nil

    if not R.p then return end

    if d.txbx then
      count("text_boxes")
      local blocks = d.txbx
      if #blocks == 1 and blocks[1].items and not blocks[1].special then
        local q = blocks[1]
        R.p.items[#R.p.items + 1] = { special = true, kind = "box", cell = q,
                                      width_mm = d.w_mm, fill = d.fill }
        return
      end
      R.p.items[#R.p.items + 1] = { blocks = blocks }
      return
    end

    if d.anchor then count("floating") end

    if d.chart then
      R.p.items[#R.p.items + 1] = { kind = "chart", rid = d.chart, height_mm = d.h_mm }
    elseif d.embed then
      local pic = picture(d.embed, d.w_mm, d.h_mm)
      if pic then R.p.items[#R.p.items + 1] = { kind = "picture", picture = pic } end
    elseif d.prst then
      local kind = PRESET[d.prst]
      if not kind then count("shapes") kind = "rectangle" end
      R.p.items[#R.p.items + 1] = { kind = "shape", shape = {
        kind = kind, width_mm = d.w_mm or 30, height_mm = d.h_mm or 20, fill = d.fill } }
    end
  end

  ---------------------------------------------------------------------
  -- A table, finished.
  ---------------------------------------------------------------------

  local function finish_cell()
    local c = R.cell
    R.cell = nil

    local blocks = table.remove(R.containers).blocks
    local first, items = nil, {}

    for _, b in ipairs(blocks) do
      if b.special then
        if b.special.kind == "picture" or b.special.kind == "shape"
           or b.special.kind == "chart" then
          count("cell_pictures")
        end
      elseif b.table then
        -- A table inside: its cells' words, each paragraph a line.
        count("nested_tables")
        for _, row in ipairs(b.table.rows) do
          for _, cell in ipairs(row) do
            if cell.items and #cell.items > 0 then
              if #items > 0 then items[#items + 1] = { text = "\n", props = {} } end
              for _, it in ipairs(cell.items) do items[#items + 1] = it end
            end
          end
        end
      else
        first = first or b
        if b ~= first and (#items > 0) then items[#items + 1] = { text = "\n", props = {} } end
        for _, it in ipairs(b.items or {}) do items[#items + 1] = it end
      end
    end

    local cell = merge({}, first or {})
    cell.items, cell.special, cell.table = items, nil, nil
    cell.fill = c.fill

    local row = R.row.cells
    row[#row + 1] = cell
    for _ = 2, c.span do
      count("merged")
      row[#row + 1] = { items = {} }
    end
    if c.vcont then count("merged") cell.items = {} end
  end

  local function finish_table()
    local t = R.table
    local outer = table.remove(R.tables)
    R.table, R.row, R.cell = outer.table, outer.row, outer.cell

    local columns = 0
    for _, row in ipairs(t.rows) do columns = math.max(columns, #row.cells) end

    if columns == 0 then return end

    if columns > 20 then
      count("columns", columns - 20)
      columns = 20
    end

    local rows = {}

    for _, row in ipairs(t.rows) do
      local cells = {}
      for c = 1, columns do cells[c] = row.cells[c] or { items = {} } end
      rows[#rows + 1] = cells
    end

    local q = { table = { columns = columns, rows = rows,
                          header = t.rows[1] and t.rows[1].header or false },
                align = nil }

    -- **A text box as Write writes one** (`docxwrite`, W7a): a table of one
    -- cell with eight points of room inside it. Read back as the box it
    -- was; any other table of one cell is a table.
    if columns == 1 and #rows == 1 and t.pad == 160 then
      q.table.box = { width_mm = mm_of_twips(t.width), border = not t.no_border,
                      fill = rows[1][1].fill }
      q.table.header = false
    end

    if t.jc == "center" or t.jc == "right" then q.align = t.jc end
    if t.ind then q.indent_left_mm = mm_of_twips(t.ind) end

    local blocks = container().blocks
    blocks[#blocks + 1] = q
  end

  ---------------------------------------------------------------------
  -- The events.
  ---------------------------------------------------------------------

  local open, close = {}, {}

  function open.p()
    if R.p then return end   -- a paragraph inside a paragraph is not one
    R.p = { ppr = {}, items = {}, in_contents = R.in_contents() }
  end

  function open.r()
    if R.p then begin_run() end
  end

  function open.pPr()
    if R.p and not R.target then R.target = { kind = "ppr", t = R.p.ppr } end
  end

  function open.rPr()
    if R.r then R.target = { kind = "rpr", t = R.r.props } end
  end

  function open.t()
    if R.r then R.reading = true end
  end

  function open.tab()
    if R.r and not R.target then R.r.pieces[#R.r.pieces + 1] = "\t" end
  end

  function open.br(a)
    if not R.r or R.target then return end
    if a["w:type"] == "page" then
      flush_run()
      R.p.items[#R.p.items + 1] = { page_break = true }
    else
      R.r.pieces[#R.r.pieces + 1] = "\n"
    end
  end

  function open.cr()
    if R.r and not R.target then R.r.pieces[#R.r.pieces + 1] = "\n" end
  end

  function open.noBreakHyphen()
    if R.r then R.r.pieces[#R.r.pieces + 1] = "\u{2011}" end
  end

  function open.softHyphen()
    if R.r then R.r.pieces[#R.r.pieces + 1] = "\u{ad}" end
  end

  function open.ins() count("changes") end
  function open.moveTo() count("changes") end

  function open.hyperlink(a)
    local rel = relationship(a["r:id"])
    R.link = rel and rel.external and rel.target or nil
  end

  function close.hyperlink() R.link = nil end

  function open.commentRangeStart(a)
    local id = ctx.comment_ids[a["w:id"]]
    if id then R.comments[#R.comments + 1] = id end
  end

  function open.commentRangeEnd(a)
    local id = ctx.comment_ids[a["w:id"]]
    for i = #R.comments, 1, -1 do
      if R.comments[i] == id then table.remove(R.comments, i) break end
    end
  end

  function open.fldSimple(a)
    local instr = a["w:instr"] or ""
    R.fields[#R.fields + 1] = { phase = "result", instr = instr, link = hyperlink_of(instr) }
  end

  function close.fldSimple()
    local f = table.remove(R.fields)
    if f then field_ended(f.instr) end
  end

  function open.fldChar(a)
    local kind = a["w:fldCharType"]
    if kind == "begin" then
      flush_run()
      R.fields[#R.fields + 1] = { phase = "instr", instr = "" }
    elseif kind == "separate" and #R.fields > 0 then
      local f = R.fields[#R.fields]
      f.phase = "result"
      f.link = hyperlink_of(f.instr)

      if f.instr:upper():find("^%s*TOC%f[%W]") and R.p and not R.in_contents() then
        f.contents = true
        R.p.items[#R.p.items + 1] = { kind = "contents",
                                      levels = tonumber(f.instr:match('\\o%s+"%d+%s*%-%s*(%d+)"')) }
      end

      if R.r then R.r.link = f.link or R.r.link end
    elseif kind == "end" and #R.fields > 0 then
      flush_run()
      local f = table.remove(R.fields)
      field_ended(f.instr)
      if R.r then R.r.link = R.link or field_link() end
    end
  end

  function open.instrText()
    if #R.fields > 0 then R.instr = true end
  end

  -- A footnote, and an endnote as one.
  local function note_met(words, ended)
    if not (words and R.r and R.p) or R.margin or R.in_contents() then return end

    flush_run()
    if ended then count("notes") end
    R.p.items[#R.p.items + 1] = { text = richtext.NOTE, props = {}, note = words, comment = R.r.comment }
  end

  function open.footnoteReference(a) note_met(ctx.footnotes[a["w:id"]]) end
  function open.endnoteReference(a) note_met(ctx.endnotes[a["w:id"]], true) end

  -- Drawings: DrawingML's, and VML's older pictures and boxes.
  local function begin_drawing()
    if R.p and not R.d then
      flush_run()
      R.d = { depth = R.depth }
    end
  end

  open.drawing = begin_drawing
  open.pict = begin_drawing
  open.object = begin_drawing

  function close.drawing(depth)
    if R.d and R.d.depth == depth then finish_drawing() end
  end

  close.pict = close.drawing
  close.object = close.drawing

  function open.txbxContent()
    if R.d then push_frame() end
  end

  function close.txbxContent()
    if #R.frames > 0 then
      local blocks = pop_frame()
      if R.d then R.d.txbx = blocks end
    end
  end

  function open.tbl()
    if R.p then return end
    R.tables[#R.tables + 1] = { table = R.table, row = R.row, cell = R.cell }
    R.table, R.row, R.cell = { rows = {} }, nil, nil
  end

  function close.tbl()
    if R.table and not R.p then finish_table() end
  end

  function open.tblPr()
    if R.table and not R.row then R.target = { kind = "tbl", t = R.table } end
  end

  function open.tr()
    if R.table then
      R.row = { cells = {} }
      R.table.rows[#R.table.rows + 1] = R.row
    end
  end

  function close.tr() R.row = nil end

  function open.trPr()
    if R.row then R.target = { kind = "tr", t = R.row } end
  end

  function open.tc()
    if R.row then
      R.cell = { span = 1 }
      R.containers[#R.containers + 1] = { blocks = {} }
    end
  end

  function close.tc()
    if R.cell then finish_cell() end
  end

  function open.tcPr()
    if R.cell and not R.p then R.target = { kind = "tc", t = R.cell } end
  end

  function open.sectPr()
    if not R.p then
      R.sect = { refs = {} }
      R.target = { kind = "sect", t = R.sect }
    end
  end

  function open.oMath()
    if R.p and not R.r then
      count("equations")
      begin_run()
      R.math = true
    end
  end

  function close.oMath()
    if R.math then
      flush_run()
      R.r, R.math = nil, nil
    end
  end

  -- Properties of tables, rows, cells and sections, by their kind.
  local PROPS = {}

  function PROPS.tbl(name, a, t)
    if name == "w:tblW" then t.width = tonumber(a["w:w"])
    elseif name == "w:jc" then t.jc = JC[a["w:val"]]
    elseif name == "w:tblInd" then t.ind = tonumber(a["w:w"])
    elseif name == "w:top" and R.stack[#R.stack - 1] == "w:tblCellMar" then
      t.pad = tonumber(a["w:w"])
    elseif name == "w:top" and R.stack[#R.stack - 1] == "w:tblBorders" then
      t.no_border = a["w:val"] == "nil" or a["w:val"] == "none"
    end
  end

  function PROPS.tr(name, a, t)
    if name == "w:tblHeader" then t.header = on(a) end
  end

  function PROPS.tc(name, a, t)
    if name == "w:gridSpan" then t.span = math.max(1, math.min(20, tonumber(a["w:val"]) or 1))
    elseif name == "w:vMerge" then t.vcont = a["w:val"] ~= "restart"
    elseif name == "w:shd" then
      local f = a["w:fill"]
      t.fill = f and f ~= "auto" and colour_of(f) or nil
    end
  end

  function PROPS.sect(name, a, t)
    if name == "w:pgSz" then
      t.w, t.h, t.orient = tonumber(a["w:w"]), tonumber(a["w:h"]), a["w:orient"]
    elseif name == "w:pgMar" then
      t.top, t.right, t.bottom, t.left = tonumber(a["w:top"]), tonumber(a["w:right"]),
        tonumber(a["w:bottom"]), tonumber(a["w:left"])
      t.header, t.footer = tonumber(a["w:header"]), tonumber(a["w:footer"])
    elseif name == "w:headerReference" or name == "w:footerReference" then
      local which = name == "w:headerReference" and "header" or "footer"
      local kind = a["w:type"] or "default"
      t.refs[which .. ":" .. kind] = a["r:id"]
    elseif name == "w:titlePg" then t.first = on(a)
    elseif name == "w:type" then t.continuous = a["w:val"] == "continuous"
    elseif name == "w:cols" then t.cols, t.space = tonumber(a["w:num"]), tonumber(a["w:space"])
    end
  end

  -- What a drawing says, wherever in it it is said.
  local function drawing_child(name, a)
    local d = R.d
    local parent = R.stack[#R.stack - 1]

    if name == "wp:anchor" then d.anchor = true
    elseif name == "wp:extent" then
      d.w_mm, d.h_mm = mm_of_emu(a.cx), mm_of_emu(a.cy)
    elseif name == "a:blip" then d.embed = d.embed or a["r:embed"]
    elseif name == "c:chart" then d.chart = a["r:id"]
    elseif name == "a:prstGeom" and parent == "wps:spPr" then d.prst = a.prst
    elseif name == "a:srgbClr" and parent == "a:solidFill"
           and R.stack[#R.stack - 2] == "wps:spPr" then
      d.fill = colour_of(a.val)
    elseif name == "v:imagedata" then d.embed = d.embed or a["r:id"]
    elseif name == "v:shape" or name == "v:rect" then
      -- VML's size, in its style: width and height in points.
      local style = a.style or ""
      local w = tonumber(style:match("width:%s*([%d%.]+)pt"))
      local h = tonumber(style:match("height:%s*([%d%.]+)pt"))
      if w and h then
        d.w_mm, d.h_mm = math.floor(w * 25.4 / 72 * 10 + 0.5) / 10,
                         math.floor(h * 25.4 / 72 * 10 + 0.5) / 10
      end
      if a.fillcolor then
        d.fill = colour_of((a.fillcolor:match("#?(%x%x%x%x%x%x)") or ""))
      end
    end
  end

  R.handlers = {
    open = function(name, a)
      R.depth = R.depth + 1
      R.stack[R.depth] = name
      if R.skip then return end

      local why = SKIP[name]
      if why then
        if why ~= true then count(why) end
        R.skip = R.depth
        return
      end

      -- Markup compatibility: the first choice this reader can read, and
      -- the fallback only when it read none.
      local parent = R.depth - 1

      if name == "mc:Choice" then
        if not R.taken[parent] and requires_known(a.Requires) then
          R.taken[parent] = true
        else
          R.skip = R.depth
        end
        return
      elseif name == "mc:Fallback" then
        if R.taken[parent] then R.skip = R.depth end
        return
      end

      local t = R.target

      if t then
        if t.kind == "ppr" and name == "w:sectPr" then
          -- The paragraph is its section's last.
          t.t.sect = { refs = {} }
          R.targets[R.depth] = t
          R.target = { kind = "sect", t = t.t.sect }
        elseif t.kind == "ppr" and name == "w:rPr" then
          -- The paragraph mark's own look, not the text's.
          R.skip = R.depth
        elseif t.kind == "ppr" then read_ppr(name, a, t.t)
        elseif t.kind == "rpr" then read_rpr(name, a, t.t)
        else PROPS[t.kind](name, a, t.t) end
        return
      end

      if R.d and name:sub(1, 2) ~= "w:" then drawing_child(name, a) end

      local prefix, local_name = split(name)
      local f

      if prefix == "w" then f = open[local_name]
      elseif name == "m:oMath" or name == "m:t" then f = open[local_name] end

      if f then
        local before = R.target
        f(a)
        if R.target ~= before then R.targets[R.depth] = true end
      end
    end,

    text = function(s)
      if R.skip then return end
      if R.instr then
        local f = R.fields[#R.fields]
        if f then f.instr = f.instr .. s end
      elseif R.reading and R.r and not in_instruction() then
        local f = R.fields[#R.fields]
        local named = f and margin_field(f.instr)

        -- The field in place of its last result, once.
        if named then
          if not f.given then R.r.pieces[#R.r.pieces + 1] = "{" .. named .. "}" end
          f.given = true
        else
          R.r.pieces[#R.r.pieces + 1] = s
        end
      end
    end,

    close = function(name)
      local depth = R.depth
      R.stack[depth] = nil
      R.depth = depth - 1

      if R.skip then
        if R.skip == depth then R.skip = nil end
        return
      end

      R.taken[depth] = nil

      if R.targets[depth] then
        R.target = R.targets[depth] ~= true and R.targets[depth] or nil
        R.targets[depth] = nil
        return
      end
 
      if name == "w:t" or name == "m:t" then R.reading = false return end
      if name == "w:instrText" then R.instr = false return end

      if name == "w:r" then
        if R.r and not R.math then flush_run() R.r = nil end
        return
      end

      if name == "w:p" and R.p then
        flush_run()
        finish_paragraph()
        return
      end

      local prefix, local_name = split(name)
      local f

      if prefix == "w" then f = close[local_name]
      elseif name == "m:oMath" then f = close.oMath end

      if f then f(depth) end
    end,
  }

  return R
end

-- One part's story: its blocks. A header's or a footer's, with `margin`,
-- has its fields as Write writes them.
local function read_story(ctx, part, margin)
  local bytes = part and ctx.pkg:part(part)
  if not bytes then return {}, nil end

  local R = new_reader(ctx, part)
  R.margin = margin
  local ok, why = ooxml.parse(bytes, R.handlers)

  if not ok then return nil, nil, part .. ": " .. why end

  return R.containers[1].blocks, R.sect
end

--------------------------------------------------------------------------
-- Into Write's document.
--------------------------------------------------------------------------

-- A style's name as Write shows it: Word's built-in names are lower case
-- in the file ("heading 1"), and its Normal is Write's Body.
local function style_name(ctx, s)
  local n = s.name or s.id or "Style"

  -- Unless the document has a Body of its own, as Pages' do.
  if s.id == ctx.styles.default_id and (n == "Normal" or n == "normal")
     and not ctx.styles.has_body then
    return "Body"
  end

  n = n:gsub("^%l", string.upper):gsub("%c", ""):sub(1, 64)

  return n
end

local function look_of(ctx, rpr)
  local out = {}
  local face = rpr.face

  if not face and rpr.theme_face then
    face = rpr.theme_face:find("^major") and ctx.theme.major or ctx.theme.minor
  end

  local weight

  if face then
    local base, w = split_face(face)
    face, weight = base, w
  end

  if rpr.bold == true then weight = "Bold"
  elseif rpr.bold == false and not weight then weight = "Regular" end

  out.face, out.weight = face, weight
  out.italic, out.underline, out.strike = rpr.italic, rpr.underline, rpr.strike
  out.size_pt, out.colour = rpr.size_pt, rpr.colour

  return out
end

local function list_of(ctx, num_id, ilvl)
  if not num_id or num_id == "0" then return num_id and "none" or nil end

  local levels = ctx.numbering[num_id]
  if not levels then return nil end

  if (ilvl or 0) > 0 then ctx.counts.levels = (ctx.counts.levels or 0) + 1 end

  local fmt = levels[ilvl or 0] or levels[0]
  if fmt == "none" then return "none" end

  return fmt == "bullet" and "bullet" or "number"
end

-- A paragraph style, whole: Word's defaults, the document's, its parents',
-- its own.
local function whole_style(ctx, s)
  local styles = ctx.styles
  local ppr = merge(merge({}, styles.defaults.ppr), chain(styles, s.id, "ppr"))
  local rpr = merge(merge({}, styles.defaults.rpr), chain(styles, s.id, "rpr"))
  local look = look_of(ctx, rpr)

  local out = {
    name = style_name(ctx, s),
    face = look.face or "Times New Roman", weight = look.weight or "Regular",
    italic = look.italic or false, size_pt = look.size_pt or 10,
    colour = look.colour or "#000000", underline = look.underline or false,
    strike = look.strike or false,
    align = ppr.align or "left", spacing_lines = ppr.spacing_lines or 1,
    before_pt = ppr.before_pt or 0, after_pt = ppr.after_pt or 0,
    indent_first_mm = ppr.indent_first_mm or 0, indent_left_mm = ppr.indent_left_mm or 0,
    indent_right_mm = ppr.indent_right_mm or 0, drop_cap_lines = 0,
    list = list_of(ctx, ppr.num_id, ppr.ilvl) or "none",
    keep_with_next = ppr.keep_with_next or false,
    page_break_before = ppr.page_break_before or false,
  }

  local next_style = s.next_id and styles.by_id[s.next_id]
  if next_style then out.next = style_name(ctx, next_style) end

  return out
end

-- A character style of Word's as Write's, or nil for one that changes
-- nothing Write has. A link's is left out: a link has its look already.
local function char_style_of(ctx, id)
  local s = ctx.styles.by_id[id]
  if not s or s.type ~= "character" or (s.name or ""):lower() == "hyperlink" then return nil end

  if ctx.chars[id] == nil then
    local out = look_of(ctx, chain(ctx.styles, id, "rpr"))

    ctx.chars[id] = false

    if next(out) then
      -- Word names a character style after the paragraph's it goes with.
      out.name = style_name(ctx, s):gsub(" Char$", "")
      ctx.chars[id] = out
    end
  end

  return ctx.chars[id] or nil
end

-- A run's look: its character style's name and its own, or both together
-- when the style is not one Write keeps.
local function run_fields(ctx, props)
  local rpr = props
  local worn = props.rstyle_id and char_style_of(ctx, props.rstyle_id)

  if worn then
    local out = look_of(ctx, props)
    out.char_style = worn.name
    return out
  end

  if props.rstyle_id and ctx.styles.by_id[props.rstyle_id] then
    rpr = merge(chain(ctx.styles, props.rstyle_id, "rpr"), props)
  end

  return look_of(ctx, rpr)
end

-- One read paragraph into Write's raw paragraph.
local function to_paragraph(ctx, q, in_header_row)
  local sid = q.style_id

  if not (sid and ctx.styles.by_id[sid]) then sid = ctx.styles.default_id end
  if sid then ctx.used[sid] = true end

  local s = sid and ctx.styles.by_id[sid]
  local out = {
    style = s and style_name(ctx, s) or writedoc.BODY,
    align = q.align, before_pt = q.before_pt, after_pt = q.after_pt,
    spacing_lines = q.spacing_lines, indent_left_mm = q.indent_left_mm,
    indent_right_mm = q.indent_right_mm, indent_first_mm = q.indent_first_mm,
    keep_with_next = q.keep_with_next, page_break_before = q.page_break_before,
    list = q.num_id and list_of(ctx, q.num_id, q.ilvl) or nil,
    runs = {},
  }

  for _, it in ipairs(q.items or {}) do
    local f = run_fields(ctx, it.props or {})
    f.text, f.link, f.comment, f.note = it.text, it.link, it.comment, it.note

    -- A header row is bold by its rule (`richtext`): bold there says
    -- nothing of the run's own.
    if in_header_row and f.weight == "Bold" then f.weight = nil end

    out.runs[#out.runs + 1] = f
  end

  return out
end

local function chart_table(ctx, part, height_mm)
  local bytes = part and ctx.pkg:part(part)
  if not bytes then return nil end

  local kind, series, cur, list, idx, val = nil, {}, nil, nil, nil, nil
  local stack = {}

  ooxml.parse(bytes, {
    open = function(name, a)
      stack[#stack + 1] = name
      if name == "c:barChart" or name == "c:bar3DChart" then kind = kind or "column"
      elseif name == "c:barDir" then kind = a.val == "bar" and "bar" or "column"
      elseif name == "c:lineChart" or name == "c:line3DChart" then kind = kind or "line"
      elseif name == "c:pieChart" or name == "c:pie3DChart" or name == "c:doughnutChart" then
        kind = kind or "pie"
      elseif name:match("^c:%a+Chart$") and name ~= "c:chart" then
        if not kind then ctx.counts.charts = (ctx.counts.charts or 0) + 1 end
        kind = kind or "column"
      elseif name == "c:ser" then
        cur = { name = "", cats = {}, vals = {} }
        series[#series + 1] = cur
      elseif cur and name == "c:tx" then list = "name"
      elseif cur and name == "c:cat" then list = "cats"
      elseif cur and name == "c:val" then list = "vals"
      elseif name == "c:pt" then idx = tonumber(a.idx)
      elseif name == "c:v" then val = ""
      end
    end,
    text = function(s) if val then val = val .. s end end,
    close = function(name)
      stack[#stack] = nil
      if name == "c:v" and cur and list then
        if list == "name" then cur.name = val
        elseif idx then cur[list][idx + 1] = val end
        val = nil
      elseif name == "c:v" then val = nil
      elseif name == "c:pt" then idx = nil
      elseif name == "c:tx" or name == "c:cat" or name == "c:val" then list = nil
      elseif name == "c:ser" then cur = nil
      end
    end,
  })

  if #series == 0 then return nil end

  local cats = series[1].cats
  local columns = math.min(20, #series + 1)

  local function cell(text) return { items = { { text = text or "", props = {} } } } end

  local rows = { { cell("") } }
  for s = 1, columns - 1 do rows[1][s + 1] = cell(series[s].name) end

  local n = 0
  for k in pairs(cats) do n = math.max(n, k) end
  for s = 1, columns - 1 do for k in pairs(series[s].vals) do n = math.max(n, k) end end

  for k = 1, math.min(n, 999) do
    local row = { cell(cats[k]) }
    for s = 1, columns - 1 do row[s + 1] = cell(series[s].vals[k] or "0") end
    rows[#rows + 1] = row
  end

  return { columns = columns, rows = rows, header = true,
           chart = { kind = kind or "column", height_mm = height_mm } }
end

-- A read table's cells into Write's.
local function to_table(ctx, t)
  local out = { columns = t.columns, header = t.header, box = t.box, chart = t.chart,
                rows = {} }

  for r, row in ipairs(t.rows) do
    local cells = {}
    for c, cell in ipairs(row) do
      local p = to_paragraph(ctx, cell, t.header and r == 1 and not t.chart)

      -- A cell has no space round it as Write sets one, which is what
      -- `docxwrite` writes; nothing to keep.
      if p.before_pt == 0 then p.before_pt = nil end
      if p.after_pt == 0 then p.after_pt = nil end
      p.list = nil

      cells[c] = p
    end
    out.rows[r] = cells
  end

  return out
end

-- The blocks of the body into Write's paragraphs.
-- What a section says of its pages: the paper, the margins and the columns.
local function setup_of(sect)
  local w_mm, h_mm = mm_of_twips(sect.w) or 210, mm_of_twips(sect.h) or 297
  local landscape = sect.orient == "landscape" or w_mm > h_mm
  if landscape and w_mm < h_mm then w_mm, h_mm = h_mm, w_mm end
  local up_w, up_h = landscape and h_mm or w_mm, landscape and w_mm or h_mm

  local paper = { name = "Custom", width_mm = up_w, height_mm = up_h, landscape = landscape }
  for _, p in ipairs(writedoc.PAPERS) do
    if math.abs(p.width_mm - up_w) < 0.6 and math.abs(p.height_mm - up_h) < 0.6 then
      paper.name = p.name
    end
  end

  return { paper = paper,
           margins_mm = { top = mm_of_twips(sect.top) or 25, bottom = mm_of_twips(sect.bottom) or 25,
                          left = mm_of_twips(sect.left) or 25, right = mm_of_twips(sect.right) or 25 },
           columns = { count = sect.cols or 1, gap_mm = mm_of_twips(sect.space) or 12.7 } }
end

--
-- `sections` are what the document's sections after the first say, in order:
-- each goes on the paragraph after the one that ended the section before it.
--
local function to_body(ctx, blocks, sections)
  local body = {}
  local now, begins = 0, nil

  local function push(p)
    p.section, begins = begins, nil
    body[#body + 1] = p
  end

  for i, q in ipairs(blocks) do
    local special = q.special

    if q.table then
      local p = to_paragraph(ctx, { style_id = nil, align = q.align,
                                    indent_left_mm = q.indent_left_mm })
      p.table = to_table(ctx, q.table)
      push(p)
    elseif special and special.kind == "chart" then
      local rel = ctx.pkg:relationships(ctx.main).by_id[special.rid]
      local t = rel and chart_table(ctx, rel.target, special.height_mm)
      if t then
        local p = to_paragraph(ctx, {})
        p.table = to_table(ctx, t)
        push(p)
      end
    elseif special and special.kind == "box" then
      local p = to_paragraph(ctx, merge({}, q))
      p.runs = nil
      p.table = to_table(ctx, { columns = 1, header = false,
        box = { width_mm = special.width_mm or 80, border = true, fill = special.fill },
        rows = { { special.cell } } })
      push(p)
    elseif special and special.kind == "contents" then
      local p = to_paragraph(ctx, { page_break_before = q.page_break_before })
      p.contents = { levels = special.levels }
      push(p)
    elseif special then
      local p = to_paragraph(ctx, q)
      p.runs = {}
      p.picture = special.picture
      p.shape = special.shape
      push(p)
    else
      -- Word ends a body, and parts two tables, with an empty paragraph
      -- of no style at all - `docxwrite` too. That paragraph is the
      -- format's, not the document's.
      local prev, nxt = blocks[i - 1], blocks[i + 1]
      local bare = #(q.items or {}) == 0 and q.style_id == nil and q.align == nil
                   and q.before_pt == nil and q.num_id == nil
      if not (bare and prev and prev.table and (not nxt or nxt.table)) then
        push(to_paragraph(ctx, q))
      end
    end

    if q.ends then
      now = now + 1
      begins = sections[now]
    end
  end

  return body
end

-- A header's or a footer's three places: apart by its tabs, or the one its
-- paragraph's alignment says. Several lines are one, a space between.
local function margin_words(blocks)
  local found = { left = {}, middle = {}, right = {} }

  for _, q in ipairs(blocks or {}) do
    local line = {}
    for _, it in ipairs(q.items or {}) do line[#line + 1] = it.text end

    local text = table.concat(line):gsub("\n", " ")
    local slots = q.align == "center" and { "middle" } or q.align == "right" and { "right" }
                  or headfoot.SLOTS
    local n = 0

    for part in (text .. "\t"):gmatch("([^\t]*)\t") do
      n = n + 1
      local slot = found[slots[math.min(n, #slots)]]
      part = part:match("^%s*(.-)%s*$")
      if part ~= "" then slot[#slot + 1] = part end
    end
  end

  return { left = table.concat(found.left, " "), middle = table.concat(found.middle, " "),
           right = table.concat(found.right, " ") }
end

-- The words of a part of comments or notes: `put(id, lines)` for each `tag`
-- in it, but for the rules Word keeps among its notes.
local function read_words(ctx, part, tag, put)
  local bytes = part and ctx.pkg:part(part)
  if not bytes then return end

  local id, lines, line, reading = nil, nil, nil, false

  ooxml.parse(bytes, {
    open = function(name, a)
      if name == tag and not (a["w:type"] or "normal"):lower():find("separat") then id, lines = a["w:id"], {}
      elseif name == "w:p" and lines then line = {}
      elseif name == "w:t" and line then reading = true
      elseif name == "w:tab" and line then line[#line + 1] = "\t"
      elseif name == "w:br" and line then line[#line + 1] = "\n"
      end
    end,
    text = function(s) if reading then line[#line + 1] = s end end,
    close = function(name)
      if name == "w:t" then reading = false
      elseif name == "w:p" and line then
        lines[#lines + 1] = table.concat(line)
        line = nil
      elseif name == tag and id then
        put(id, lines)
        id, lines = nil, nil
      end
    end,
  })
end

local LANGS = { es = "es", en = "en-us" }

--
-- **A package into Write's document**: the raw document - for
-- `writedoc.check` - its pictures by name, and the counts of what was
-- simplified (`docxread.note` makes them a sentence). Nil and why when the
-- package is not a Word document.
--
function docxread.read(pkg)
  local main, why = pkg:main()
  if not main then return nil, why end

  local ct = pkg:type(main) or ""
  if not (ct:find("wordprocessingml", 1, true) or ct:find("ms-word", 1, true)) then
    return nil, "it is not a Word document"
  end

  local ctx = { pkg = pkg, main = main, counts = {}, pictures = {}, picture_names = {},
                comment_ids = {}, comments = {}, footnotes = {}, endnotes = {}, used = {}, chars = {} }

  local function related(kind)
    local r = pkg:related(main, kind)
    return r and r.target
  end

  ctx.theme = read_theme(related("theme") and pkg:part(related("theme")))
  ctx.styles = read_styles(related("styles") and pkg:part(related("styles")))
  ctx.numbering = read_numbering(related("numbering") and pkg:part(related("numbering")))

  local settings = read_settings(related("settings") and pkg:part(related("settings")))

  read_words(ctx, related("comments"), "w:comment", function(id, lines)
    local n = #ctx.comments + 1
    ctx.comment_ids[id] = n
    ctx.comments[n] = { id = n, text = table.concat(lines, "\n") }
  end)

  for _, kind in ipairs{ "footnote", "endnote" } do
    read_words(ctx, related(kind .. "s"), "w:" .. kind, function(id, lines)
      ctx[kind .. "s"][id] = table.concat(lines, " "):gsub("%s+", " "):match("^ ?(.-) ?$")
    end)
  end

  local blocks, sect, oops = read_story(ctx, main)
  if not blocks then return nil, oops end

  -- The headers and footers: the ones most pages have, and the first's.
  local doc_rels = pkg:relationships(main).by_id

  local function words_of(sect_, which, kind)
    local id = sect_.refs[which .. ":" .. kind]
    local rel = id and doc_rels[id]
    return margin_words(rel and read_story(ctx, rel.target, true))
  end

  -- The sections: those that end at a paragraph, and the last. The first is
  -- the document's own, and a later one has its own words when it names any.
  local ends, setups = {}, {}

  for _, q in ipairs(blocks) do ends[#ends + 1] = q.ends end
  ends[#ends + 1] = sect or { refs = {} }
  sect = ends[1]

  local shown = { header = words_of(sect, "header", "default"), footer = words_of(sect, "footer", "default") }
  local header, footer = shown.header, shown.footer
  local setup = setup_of(sect)

  for i = 2, #ends do
    local s = ends[i]
    local own = s.refs["header:default"] or s.refs["footer:default"]

    setups[i - 1] = setup_of(s)
    setups[i - 1].new_page = not s.continuous

    if own then
      local now = {}
      for which, was in pairs(shown) do
        now[which] = s.refs[which .. ":default"] and words_of(s, which, "default") or was
      end
      shown = now
      setups[i - 1].header, setups[i - 1].footer = now.header, now.footer
    end

    if s.first and (s.refs["header:first"] or s.refs["footer:first"]) then
      ctx.counts.sections = (ctx.counts.sections or 0) + 1
    end
  end

  local body = to_body(ctx, blocks, setups)

  header.on, header.from_top_mm = true, mm_of_twips(sect.header) or 12.5
  footer.on, footer.from_bottom_mm = true, mm_of_twips(sect.footer) or 12.5

  -- The language: the document's default text's.
  local lang = (ctx.styles.defaults.rpr.lang or ""):lower()
  local language = LANGS[lang:match("^(%a+)") or ""] or "en-us"

  -- The styles: those the text wears, those Word offers in its gallery,
  -- and the default.
  local styles = {}
  for _, s in ipairs(ctx.styles.order) do
    if s.type == "paragraph"
       and (ctx.used[s.id] or s.quick or s.id == ctx.styles.default_id) then
      styles[#styles + 1] = whole_style(ctx, s)
    end
  end

  -- The character styles: those the text wears, then Write's own, as this
  -- document has them when it does.
  local known, chars, have = {}, {}, {}

  for _, s in ipairs(ctx.styles.order) do
    if s.type == "character" and s.quick then char_style_of(ctx, s.id) end
    if ctx.chars[s.id] then known[#known + 1] = ctx.chars[s.id] end
  end

  for _, list in ipairs({ known, writedoc.CHAR_STYLES }) do
    for _, s in ipairs(list) do
      if not have[s.name] then chars[#chars + 1] = s end
      have[s.name] = true
    end
  end

  local doc = {
    format = writedoc.FORMAT, version = writedoc.VERSION,
    paper = setup.paper, margins_mm = setup.margins_mm, columns = setup.columns,
    header = header, footer = footer,
    first = { on = sect.first or false, header = words_of(sect, "header", "first"),
              footer = words_of(sect, "footer", "first") },
    facing = settings.facing or false, hyphenation = settings.hyphenation or false,
    ligatures = true, language = language,
    styles = styles, char_styles = chars, body = body, comments = ctx.comments,
  }

  return doc, ctx.pictures, ctx.counts
end

--
-- **A `.docx` at `path`**, checked as Write's own files are: the document,
-- its pictures, and the note of what was simplified ("" when nothing was);
-- or nil and why, with the file's name in the why.
--
function docxread.open(path)
  local pkg, why = ooxml.open(path)
  if not pkg then return nil, why end

  local raw, pictures, counts = docxread.read(pkg)
  if not raw then return nil, path .. ": " .. pictures end

  local doc, bad = writedoc.check(raw)
  if not doc then return nil, path .. ": " .. bad end

  return doc, pictures, docxread.note(counts)
end

return docxread

-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text picture files
-- kosmos: icon writer
-- kosmos: name Kosmos Write
-- kosmos: section Work
-- kosmos: about Documents with pages, as they print
-- kosmos: opens write docx txt md
-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Kosmos Write: a document's pages, as they print, typed into and
-- formatted (`docs/write.html`, `docs/write.md` W4).
--
--   wm writer                     a new document
--   wm writer:/Home/Letter.write  that one
--   wm writer:--template /Kosmos/Templates/write/Letter.write
--                                 a new, untitled copy of a template
--
-- `writer` and not `write`, which is `print`'s sibling and a name every
-- program already holds: a program by that name could not be started by it.
--
--   typing, Return, Backspace, Delete      as anywhere
--   arrows, Home, End                      the caret; with Shift, a selection
--   Control-Home, Control-End              the document's ends
--   Page Up, Page Down                     scroll
--   Control-A                              everything
--   Control-C, X, V                        copy, cut, paste (the system's)
--   Control-Z, Control-Y                   undo, redo
--   Control-B, Control-U                   bold, underline
--   Control-S                              save
--   Control-E                              Export PDF, beside the document
--   Control-K                              the words chosen made a link; a press
--                                          with Control opens one
--   Shift-Return                           a line break, in the paragraph
--   in a table: Tab, Shift-Tab             the next cell - a new row after
--                                          the last - and the one before
--               Return                     the cell below, or out of it
--   in a text box: Return                  a line break
--   the right button on a marked word      its suggestions, Ignore and Add
--                                          to Dictionary (spelling, O3)
--
-- **As drawn** (`docs/write.html`): the tools across the top - File, View,
-- Zoom and Page Break; Table, Chart, Text, Shape, Picture and Comment;
-- Export and Inspector at the right - the pages on a dark desk, and the
-- Inspector's panel, Text and Document, at the right.
--
-- **The window orchestrates; the kits do the work** (`CLAUDE.md`'s premise):
-- what an edit or a format does to the text is `richtext`'s, where a line
-- breaks and a caret stands is `pageset`'s, the pixels are `pagedraw`'s,
-- the controls are `pixelkit`'s, the file is `writedoc`'s and the PDF is
-- `pdf`'s. The caret, typing and undo are `textedit`'s, the pages on the
-- desk and their thumbnails `pagedesk`'s, the panel's parts `inspector`'s,
-- the row of tools `pk.toolbar`'s and the charts' kinds `chart`'s - moved
-- out of this file in O1 (`docs/office.md`), so that Mail, Present and
-- Sheets stand on them too. What is here is what each key, click and
-- control means for a document.
--
-- **Each edit is a new body**, the paragraphs it did not touch the same
-- tables (`richtext`): so an undo is the body before, kept, and setting the
-- pages again sets only the paragraphs that changed (`pageset.cache`).
--
-- **A direct window** (`gfx.md` 19.4): a page is drawn once into a surface
-- of its own and blitted after that; an edit or a selection draws again the
-- pages on the screen, and the caret is drawn on the window over them.

local ui        = use("/Kosmos/Libraries/ui.lua")
local files     = use("/Kosmos/Libraries/files.lua")
local keys      = use("/Kosmos/Libraries/keys.lua")
local richtext  = use("/Kosmos/Libraries/richtext.lua")
local writedoc  = use("/Kosmos/Libraries/writedoc.lua")
local pageset   = use("/Kosmos/Libraries/pageset.lua")
local faces     = use("/Kosmos/Libraries/faces.lua")
local pagedraw  = use("/Kosmos/Libraries/pagedraw.lua")
local pdf       = use("/Kosmos/Libraries/pdf.lua")
local docxwrite = use("/Kosmos/Libraries/docxwrite.lua")
local docxread  = use("/Kosmos/Libraries/docxread.lua")
local pk        = use("/Kosmos/Libraries/pixelkit.lua").new(ui)
local hyphen    = use("/Kosmos/Libraries/hyphen.lua")
local textedit  = use("/Kosmos/Libraries/textedit.lua")
local pagedesk  = use("/Kosmos/Libraries/pagedesk.lua")
local pageside  = use("/Kosmos/Libraries/pageside.lua")
local outline   = use("/Kosmos/Libraries/outline.lua")
local inspector = use("/Kosmos/Libraries/inspector.lua")
local chart     = use("/Kosmos/Libraries/chart.lua")

local findbar   = use("/Kosmos/Libraries/findbar.lua")
local docfile   = use("/Kosmos/Libraries/docfile.lua")
local templates = use("/Kosmos/Libraries/templates.lua")
local recentdocs = use("/Kosmos/Libraries/recentdocs.lua")
local prefs     = use("/Kosmos/Libraries/prefs.lua")
local spelling  = use("/Kosmos/Libraries/spelling.lua")

use("/Kosmos/Libraries/toolbar.lua").into(ui, pk)
findbar.into(ui, pk)

local theme = ui.theme

local W, H = 1200, 800
local PANEL_W = 300             -- Format's and Document's panel, at the right
local THUMB_W = 92              -- a thumbnail's width
local GAP = 24                  -- round each page, on the desk

-- The desk is dark whatever the look, as the drawing has it; the chrome is
-- the look's.
local DESK   = 0xff121821
local PAPER  = 0xffffffff
local SHADOW = 0xff0a0e14
local CARET  = 0xff2a55c9       -- the drawing's accent, on paper
local CHOSEN = 0xffc9d8f6       -- a selection, under the text
local NOTED  = 0xfffbeab2       -- words a comment is about (W7d)

local ZOOMS = { 50, 75, 100, 125, 150, 200, 300 }

-- The charts the Chart tool offers (W7c) and the shapes the Shape tool
-- does (W7b): the kits' lists, the ones the panel shows.
local CHART_KINDS = chart.KINDS
local SHAPE_KINDS = inspector.SHAPE_KINDS

-- **A template** (`office.md` O4) is opened as a new document that starts
-- with what it holds: no path, so Save asks nothing of the template's
-- folder and writes a new file, as New does.
local words = files.words(args)
local template = words[1] == "--template" and words[2] or nil
local path = not template and words[1] or nil
local name = path and path:match("([^/]+)$") or "Untitled"

local win, err = ui.window{
  title = name .. " - Kosmos Write", w = W, h = H, x = 40, y = 30,
  direct = true, header = true, resizable = true, sharp = true,
}

if not win then
  print("writer: " .. tostring(err))
  return
end

--
-- **The title band, where the look has no title bars** (`roadmap.md` 6zj,
-- and the drawing's): Write offers a header, so in Plex and Plex Night the
-- window manager puts no bar above it and Write draws the kit's header
-- across its top - its name, and the document's - with the three at its
-- right end and a press on it moving the window. Where the look keeps the
-- bars, the window manager's is the title and there is no band. It opened
-- without one until 4 October 2026, so it wore the old bar in every look.
--
local function head_h() return win.headed and ui.layout.head or 0 end

--
-- **The find bar** (`office.md` O2), open across the window under the
-- tools, as the drawing has it - nil when it is not: what is looked for,
-- what replaces it, the switches, the matches and which one is shown.
--
local find = nil
local FIND_H = findbar.H

-- Where the header ends, its tools in it (`hig.md` 3.3): one row, in
-- every look - where the window manager draws a title bar above the window
-- the row is still Write's, for the tools.
local function tools_bottom() return ui.layout.head end

-- Where the desk, the panel and the thumbnails begin: under the find bar
-- when it is open.
local function work_top() return tools_bottom() + (find and FIND_H or 0) end

-- The three, at the band's right end: said again only when where changes.
local lights_said = nil

local function place_lights()
  local l = win.headed and win.lights or nil

  if not l then
    lights_said = nil
    return
  end

  local x = W - ui.layout.lights_in - l.w
  local y = (ui.layout.head - 1 - l.h) // 2

  if lights_said == x * 65536 + y then return end

  lights_said = x * 65536 + y
  fs.send("/Running/wm", { type = "lights", window = win.handle, x = x, y = y })
end

--------------------------------------------------------------------------
-- The document, set.
--------------------------------------------------------------------------

local catalogue = faces.catalogue(gfx.typefaces())
local measure = faces.measure(catalogue, gfx.typeface)

--
-- **The document's pictures** (W5): each one's bytes, as they came or as
-- the `.write` file holds them - read from the file when it opens, never
-- inside a paint - and decoded once, when a page first shows it.
--
-- **Every picture the file holds is here from the start**, shown or not:
-- the 0.11 review found a picture put in given the name of one on a page
-- not yet viewed, which Save then lost.
--
local pictures = {}

local function decode(bytes)
  local ok, surface

  if bytes:sub(1, 2) == "\xff\xd8" then
    ok, surface = pcall(gfx.jpeg, bytes)
  else
    ok, surface = pcall(gfx.png, bytes)
  end

  return ok and surface or nil
end

local function picture(name)
  local p = pictures[name]

  if not p then return nil end

  if p.surface == nil then p.surface = decode(p.bytes) or false end

  return p.surface and p or nil
end

local drawer = pagedraw.new(measure, function(name)
  local p = picture(name)
  return p and p.surface
end)
local cache = pageset.cache()
local doc, said
local was_read = false

local from = path or template

--
-- **Word's DOCX, opened** (R3, `docxread.lua`): read into a document of
-- Write's own, its pictures held as a `.write` file's are, and what came
-- across simplified said where the tools' row speaks ("1 floating picture
-- placed in the text"). A Word file is never written over: the document is
-- saved beside it as a `.write` of the same name - or as a new one, when
-- that name is taken - and goes back to Word through Export.
--
-- A file of plain text or of Markdown (`textdoc.lua`) is opened the same way.
--
local docx_from = path and not template
                  and (path:lower():match("%.docx$") or use("/Kosmos/Libraries/textdoc.lua").reader(path))
                  and path or nil

if docx_from then
  local word = path:lower():match("%.docx$") ~= nil
  local got, held, note

  if word then
    got, held, note = docxread.open(path)
  else
    got, held = use("/Kosmos/Libraries/textdoc.lua").open(path)
    note = ""
  end

  print(("writer: opened %s, %s"):format(path, got
        and ((word and "a Word document" or "text") .. (note ~= "" and "; " .. note or "")) or tostring(held)))

  if got then
    doc = got
    for pname, bytes in pairs(held or {}) do pictures[pname] = { bytes = bytes } end
    said = note ~= "" and note or nil
  else
    doc = writedoc.new()
    said = tostring(held)
  end

  local beside = path:gsub("%.%w+$", ".write")

  name = beside:match("([^/]+)$")
  path = not fs.getattr(beside) and beside or nil
elseif from then
  local held
  doc, held = writedoc.open(from)

  -- The whole path, as it arrived: what a path with a space in it was cut
  -- at is exactly what this line would show (`testing.md` 18.414).
  if template then
    -- And how it begins, so whoever reads the log sees which text came.
    local run1 = doc and doc.body[1] and doc.body[1].runs and doc.body[1].runs[1]
    local begins = run1 and run1.text and (run1.text:sub(1, 40):gsub("\n", " ")) or ""

    print(("writer: from template %s, %s"):format(template,
          doc and ("%d paragraphs, %q"):format(#doc.body, begins) or tostring(held)))
  else
    print(("writer: opened %s, %s"):format(path, doc and "read" or tostring(held)))
  end

  if not doc then
    said = tostring(held)
    doc = writedoc.new()
  else
    local zip = use("/Kosmos/Libraries/zip.lua")

    was_read = path ~= nil

    for _, name in ipairs(held or {}) do
      local bytes = zip.read(from, name, 64 * 1024 * 1024)
      pictures[name] = bytes and { bytes = bytes } or false
    end
  end
else
  doc = writedoc.new()
end

local by_name = writedoc.by_name(doc)

--
-- **Recent documents** (R1, `recentdocs.lua`, as the PDF Viewer keeps
-- them): in Write's settings, the newest first, a document put at the top
-- when it is opened and when it is saved. Export's list offers them.
--
local store = prefs.open("writer")
local recent = recentdocs.parse(store.recent)

local function remember(p)
  recent = recentdocs.add(recent, p)
  store:set("recent", recentdocs.format(recent))
end

if path and was_read then remember(path) end
if docx_from then remember(docx_from) end

-- The chart whose data is shown as a table above it, for typing into
-- (W7c): its paragraph's number, or nil. The window's, not the document's.
local data_open = nil

-- Words asked for in the panel: `asking.now` is `{ key, label, edit, done }`,
-- `done` given the words and returning why they won't do, or nil.
-- `asking.link` is what a link does, `asking.style` what a style does,
-- `asking.words` a character style, and
-- `asking.margin` a header and a footer, and `asking.contents` a table of
-- contents, and `asking.note` a footnote. `asking.export` writes the document
-- as text.
local asking = {
  link = {},
  words = {},
  contents = {},
  note = {},
  style = { book = use("/Kosmos/Libraries/stylebook.lua") },
  margin = { words = use("/Kosmos/Libraries/headfoot.lua") },
  section = { view = 1, papers = { { name = "A4", label = "A4, 210 by 297 mm" },
                                   { name = "Letter", label = "Letter, 8.5 by 11 in" } } },
}

-- What a header's fields say here: today's date, and the document's name
-- without its ending.
function asking.margin.facts()
  local now = use("/Kosmos/Libraries/clock.lua").now()

  return { title = (name:gsub("%.%w+$", "")),
           date = now and asking.margin.words.date(now.year, now.month, now.day, doc.language) or "" }
end

-- The pages set again: with the document's language's hyphenation when it
-- says so (`hyphen.lua`), and the chart's data when it is shown.
local function setting()
  local facts = asking.margin.facts()

  asking.margin.title = facts.title
  return pageset.set(doc, measure, cache,
                     { hyphenate = doc.hyphenation and hyphen.language(doc.language) or nil,
                       data = data_open, facts = facts })
end

local set = setting()

-- The editor (`textedit.lua`): the caret, the selection, typing, undo.
-- Made below, once what it calls after an edit is.
local ed

--
-- **A chart's data is open while the caret is in it**: in one of its cells
-- it is shown, on the chart it stays as it was, anywhere else it closes.
-- True when that changed, so the pages are set again.
--
local function fit_data()
  local caret = ed.caret
  local p = doc.body[caret.para]
  local chart_ = p and p.table and p.table.chart
  local want = nil

  if chart_ and (caret.row or data_open == caret.para) then want = caret.para end

  if want ~= data_open then
    data_open = want
    return true
  end

  return false
end

local version = 1               -- what the pages on screen were drawn from

-- Which panel is open at the right - "text", "document" or nil - and which
-- of the Text panel's three parts.
local panel, part = "text", "style"
local shown_panel = "text"      -- the tab the Inspector opens on again

-- The sidebar, made below; and a field with the keyboard - the header's
-- words - when one has it.
local side
local focus = nil

-- A frame drawn: made below, and called by what is made before it.
local frame

--------------------------------------------------------------------------
-- The desk, and the pages on it.
--------------------------------------------------------------------------

local function desk_area()
  local left = side.shown and pageside.W or 0
  local right = panel and (W - PANEL_W) or W
  local y = work_top()
  return left, y, right - left, H - y
end

--------------------------------------------------------------------------
-- **Spelling as it is typed** (`docs/office.md` O3, `docs/write.md` R1).
--------------------------------------------------------------------------
--
-- The Spelling Kit checks; `spelling.lua` keeps the person's words over it
-- and what is wrong in this document by paragraph (`spelling.marks`), so an
-- edit re-checks only the paragraph it made new. What is here is when:
--
--   - **a key that finishes a word checks that word** (`marks:typed`), and a
--     key inside one checks nothing;
--   - **any other edit checks the paragraph the caret is in**, one call into
--     C, and hides the word the caret is in while it is being typed or
--     rubbed out;
--   - **a page drawn checks whatever on it was not checked**, so what is on
--     the screen is always right; and
--   - **the rest is checked in the window's idle time** (`win:soon`), a
--     couple of milliseconds a pass, so a page scrolled to has its answer.
--
-- The wave is one more mark under the text, drawn by `pagedraw`. The
-- document's language, from the Document panel, is the dictionary's: an
-- English document checks against `en-US`, a Spanish one against `es`.
-- Check Spelling as You Type, in View, is Write's setting, and on unless
-- turned off.
--

local WAVE = pagedraw.MISSPELLED

-- The desk's scale and where a page stands on it: the desk is made below.
local scale_now, page_now

local SPELL_HZ = (sys.info() or {}).counter_hz or 62500000

-- What the background check spends of a pass, at most: two milliseconds.
local SWEEP_TICKS = SPELL_HZ // 500

-- No more than this many lines about marked words a window: a long
-- document full of names would fill the log with them.
local SPELL_SAID_MOST = 400

local spell = {
  on = store.check_spelling ~= false,
  lang = nil, s = nil,          -- the language checked in, and its speller
  marks = spelling.marks(),
  at = nil,                     -- the text the caret was in after the last edit
  open = nil,                   -- a text with a word typed and not yet checked
  hiding = false,               -- the last pages drawn hid the word being typed
  sweep = nil, sweeping = false,
  swept = 0, sweep_ticks = 0, swept_marked = 0,
  said = {}, said_lines = 0,    -- what the log was told, by paragraph
  waves_said = {}, drawn = {},  -- each wave's place, said once
  wave_ticks = 0, check_ticks = 0,
}

-- The text a place is in: a paragraph, or a table's cell; nil for what has
-- no words to check - a picture, a shape, a chart.
local function text_of(para, row, col)
  local p = doc.body[para]

  if not p then return nil end

  if row then
    local t = p.table
    return t and not t.chart and t.rows[row] and t.rows[row][col] or nil
  end

  if richtext.block(p) then return nil end

  return p
end

local sweep_from

-- The speller for the document's language, opened when it changes - the
-- Document panel, or an undo of it - and everything checked again.
local function speller()
  if not spell.on then return nil end

  local tag = spelling.tag(doc.language)

  if spell.lang ~= tag then
    local why

    spell.lang = tag
    spell.s, why = spelling.open(tag)
    spell.marks:clear()
    spell.said, spell.waves_said = {}, {}
    print(("writer: spelling in %s%s"):format(tag, spell.s and "" or (", which there is no dictionary for: "
                                                                      .. tostring(why))))

    if spell.s then sweep_from(1) end
  end

  return spell.s
end

-- What the log is told about a paragraph's marked words, when they change:
-- for a person reading it and for Write's suite.
local function say_marks(para, row, col, text, spans)
  local words = {}

  for _, sp in ipairs(spans) do
    words[#words + 1] = ("%q"):format(text:sub(sp.at, sp.at + sp.len - 1))
  end

  local key = row and ("%d:%d:%d"):format(para, row, col) or para
  local now = table.concat(words, ", ")
  local before = spell.said[key]

  if now == (before or "") then return end

  spell.said[key] = now

  if spell.said_lines >= SPELL_SAID_MOST then return end

  spell.said_lines = spell.said_lines + 1

  local where = row and ("paragraph %d, row %d, column %d"):format(para, row, col)
                or ("paragraph %d"):format(para)

  print(("writer: spelling %s marks %s"):format(where, now == "" and "nothing" or now))

  if spell.said_lines == SPELL_SAID_MOST then
    print("writer: spelling says no more about marked words in this window")
  end
end

-- A text's spans, checked now when it has not been.
local function check_text(t, para, row, col)
  local s = speller()

  if not s or not t then return nil end

  local entry = spell.marks:get(t)

  if entry then return entry.spans, entry.text end

  local text = asking.note.spelt(t)
  local spans = spell.marks:check(s, t, text)

  say_marks(para, row, col, text, spans)
  return spans, text
end

--
-- **The background check**: the paragraphs not checked yet, from `n`, a
-- couple of milliseconds a pass and then the window's events again. Each
-- answer is kept by its paragraph, so nothing is drawn here: a page shown
-- later finds it already checked.
--
local function sweep_pass()
  spell.sweeping = false

  local s = speller()
  local n = spell.sweep

  if not s or not n then return end

  local t0 = sys.ticks()
  local stop = t0 + SWEEP_TICKS

  while n <= #doc.body do
    local p = doc.body[n]

    if p.table and not p.table.chart then
      for r, row in ipairs(p.table.rows) do
        for c, cell in ipairs(row) do
          if not spell.marks:get(cell) then
            local spans = check_text(cell, n, r, c)
            spell.swept = spell.swept + 1
            spell.swept_marked = spell.swept_marked + #(spans or {})
          end
        end
      end
    elseif not richtext.block(p) and not spell.marks:get(p) then
      local spans = check_text(p, n)
      spell.swept = spell.swept + 1
      spell.swept_marked = spell.swept_marked + #(spans or {})
    end

    n = n + 1

    if sys.ticks() >= stop then break end
  end

  spell.sweep_ticks = spell.sweep_ticks + (sys.ticks() - t0)

  if n > #doc.body then
    if spell.swept > 0 then
      print(("writer: spelling checked %d paragraph%s in %.1f ms, %d word%s marked"):format(
            spell.swept, spell.swept == 1 and "" or "s",
            spell.sweep_ticks * 1000 / SPELL_HZ,
            spell.swept_marked, spell.swept_marked == 1 and "" or "s"))
    end

    spell.sweep, spell.swept, spell.sweep_ticks, spell.swept_marked = nil, 0, 0, 0
  else
    spell.sweep = n
    spell.sweeping = true
    win:soon(sweep_pass)
  end
end

function sweep_from(n)
  spell.sweep = math.min(spell.sweep or n, n)

  if not spell.sweeping then
    spell.sweeping = true
    win:soon(sweep_pass)
  end
end

-- **The spans a page draws** for a line's paragraph or cell (`pageset.
-- spans_on`): checked now if they were not, and without the word the
-- caret is in while it is being typed or rubbed out.
local function spans_of(para, row, col)
  local t = text_of(para, row, col)
  local spans = check_text(t, para, row, col)

  if not spans or #spans == 0 then return spans end

  local c = ed.caret
  local typing = ed.last_kind == "type" or ed.last_kind == "delete"

  if typing and c.para == para and c.row == row and c.col == col then
    local kept = {}

    for _, sp in ipairs(spans) do
      if c.at >= sp.at and c.at <= sp.at + sp.len then
        spell.hiding = true
      else
        kept[#kept + 1] = sp
      end
    end

    return kept
  end

  return spans
end

-- The waves on page `i`, as marks; and kept, so the frame can say where
-- each one stands on the screen.
local function waves_on(i, out)
  if not spell.on or not speller() then return end

  local t0 = sys.ticks()

  for _, r in ipairs(pageset.spans_on(set, measure, i, spans_of)) do
    r.wave, r.colour = true, WAVE
    out[#out + 1] = r
    spell.drawn[#spell.drawn + 1] = r
  end

  spell.wave_ticks = spell.wave_ticks + (sys.ticks() - t0)
end

--
-- **After an edit**: the word typing ended checked, or the caret's
-- paragraph whole for any other edit. What comes back is the words
-- checked, for the timing line the key says once it is drawn.
--
local function spell_edited()
  local s = speller()

  if not s then return nil end

  local c = ed.caret
  local t = text_of(c.para, c.row, c.col)
  local old = spell.at

  spell.at = t

  if not t then
    spell.open = nil
    return nil
  end

  local text = asking.note.spelt(t)
  local spans, checked, open
  local t0 = sys.ticks()

  if ed.last_kind == "type" and old then
    local was = spell.marks:get(old)
    local n = was and (#text - #was.text) or 0

    if n > 0 then
      spans, checked, open = spell.marks:typed(s, old, t, text, c.at - n, n)
    end
  end

  -- What the word's check cost, without the log line `say_marks` prints
  -- for the suite: under QEMU that is a round trip to the console, and it
  -- is no part of what spelling costs a person typing.
  spell.check_ticks = sys.ticks() - t0

  if not spans then
    -- Not typing - a paste, a deletion, a style, a replacement - or typing
    -- where nothing was checked: the paragraph whole.
    spans = spell.marks:check(s, t, text)
    open = false

    -- And whatever else the edit made new, in the background: anything but
    -- typing or rubbing out inside one paragraph may have made others.
    local kind = ed.last_kind

    if (kind ~= "type" and kind ~= "delete") or #doc.body ~= spell.body_n then
      sweep_from(1)
    end
  end

  spell.body_n = #doc.body

  spell.open = open and t or nil
  say_marks(c.para, c.row, c.col, text, spans)

  return checked
end

--
-- **The caret moved**: a word typed and not finished - typing stopped in
-- it, and the caret went somewhere else - is checked now, with its
-- paragraph, and a word hidden while it was typed is shown. True when the
-- pages have to be drawn again for it.
--
local function spell_left()
  local s = speller()
  local redraw = spell.hiding

  spell.hiding = false

  if s and spell.open then
    local t = spell.open
    local c = ed.caret

    spell.open = nil

    -- Where it is in the body - the paragraph, or a cell of a table - if
    -- it still is: an edit since has made it new, and checked that.
    local para, row, col = nil, nil, nil

    for n, p in ipairs(doc.body) do
      if p == t then
        para = n
      elseif p.table and n == c.para then
        for r, cells in ipairs(p.table.rows) do
          for k, cell in ipairs(cells) do
            if cell == t then para, row, col = n, r, k end
          end
        end
      end

      if para then break end
    end

    if para then
      local text = asking.note.spelt(t)
      say_marks(para, row, col, text, spell.marks:check(s, t, text))
      redraw = true
    end
  end

  local c = ed.caret
  spell.at = text_of(c.para, c.row, c.col)

  return redraw
end

-- **An undo or a redo**: an older body, whose paragraphs kept their
-- answers while undo held them; anything never checked is found in the
-- background, and what is on the screen when it is drawn.
local function spell_undone()
  local c = ed.caret

  spell.open, spell.hiding = nil, false
  spell.at = text_of(c.para, c.row, c.col)
  spell.body_n = #doc.body

  if speller() then sweep_from(1) end
end

-- Where each wave drawn stands in the window, said once each - with its
-- word and its paragraph - so a suite can press it.
local function say_waves()
  local drawn = spell.drawn

  if #drawn == 0 then return end

  spell.drawn = {}

  local sc = scale_now()

  for _, r in ipairs(drawn) do
    local entry = spell.marks:get(text_of(r.para, r.row, r.col) or false)
    local word = entry and entry.text:sub(r.at, r.at + r.len - 1) or "?"
    local px, py = page_now(r.page)
    local x = px + math.floor(r.x_pt * sc + 0.5)
    local y = py + math.floor(r.y_pt * sc + 0.5)
    local w = math.max(1, math.floor(r.w_pt * sc + 0.5))
    local h = math.max(1, math.floor((r.baseline_pt - r.y_pt) * sc + 0.5))
    local line = ("writer: wave %q, paragraph %d, at %d,%d %dx%d"):format(word, r.para, x, y, w, h)

    if not spell.waves_said[line] and spell.said_lines < SPELL_SAID_MOST then
      spell.waves_said[line] = true
      spell.said_lines = spell.said_lines + 1
      print(line)
    end
  end
end

-- Where the comments stand, worked out once for what the pages show.
local noted = { version = nil, marks = {} }

-- A match found, under the text; the one shown is the selection over it.
local FOUND = 0xffffe08a

-- No more than this many matches are tinted: past it the count says it.
local FOUND_MOST = 2000

-- What is marked under the text on page `i`: the words comments are
-- about, and the selection.
local function marks_on(i)
  local out = {}

  if noted.version ~= version then
    noted.version = version
    noted.marks = pageset.comment_marks(set, measure, doc.body, doc.comments)
  end

  for _, c in ipairs(noted.marks) do
    for _, r in ipairs(c.rects) do
      if r.page == i then
        out[#out + 1] = { page = r.page, x_pt = r.x_pt, y_pt = r.y_pt, w_pt = r.w_pt,
                          h_pt = r.h_pt, colour = NOTED }
      end
    end
  end

  if find and #find.matches > 0 then
    if noted.found_version ~= version then
      noted.found_version = version
      noted.found = {}

      for k = 1, math.min(#find.matches, FOUND_MOST) do
        local m = find.matches[k]

        for _, r in ipairs(pageset.selection(set, measure, m.from, m.to)) do
          r.colour = FOUND
          noted.found[#noted.found + 1] = r
        end
      end
    end

    for _, r in ipairs(noted.found) do
      if r.page == i then out[#out + 1] = r end
    end
  end

  if ed:selected() then
    for _, r in ipairs(pageset.selection(set, measure, ed.anchor, ed.caret)) do
      if r.page == i then
        r.colour = CHOSEN
        out[#out + 1] = r
      end
    end
  end

  -- And the misspelled words' waves, drawn over the text.
  waves_on(i, out)

  return #out > 0 and out or nil
end

--
-- **The desk** (`pagedesk.lua`): where each page stands at the zoom,
-- scrolled, each drawn once into a surface of its own by `pagedraw` - with
-- the comments' and the selection's marks under the text - and View's
-- thumbnails, drawn small without them.
--
local desk = pagedesk.new{
  zooms = ZOOMS, zoom = 4,      -- 125%
  gap = GAP, thumb_w = THUMB_W, theme = theme,
  pct = function() return win.pct end,
  area = desk_area,
  pages = function() return set.pages, set.facing end,
  version = function() return version end,
  draw = function(i, surface, sc, small)
    if small then
      drawer:page(set, set.pages[i], surface, sc, 0, 0, PAPER)
    else
      drawer:page(set, set.pages[i], surface, sc, 0, 0, PAPER, marks_on(i))
    end
  end,
}

local function scale() return desk:scale() end
local function page_at(i) return desk:page_at(i) end

scale_now, page_now = scale, page_at
local function page_px(page) return desk:page_px(page) end

--------------------------------------------------------------------------
-- The tools, across the top.
--------------------------------------------------------------------------

local TOOLS = {
  { key = "addpage",  icon = "new",      text = "Page Break" },
  { gap = true },
  { key = "table",    icon = "table",    text = "Table" },
  { key = "chart",    icon = "chart",    text = "Chart" },
  { key = "textbox",  icon = "textbox",  text = "Text Box" },
  { key = "shape",    icon = "shape",    text = "Shape" },
  { key = "media",    icon = "pictures", text = "Picture" },
  { key = "comment",  icon = "comment",  text = "Comment" },
  { gap = true },
  { key = "format",   icon = "format",   text = "Format" },
}

-- The document's name without its `.write`, which is the header's subject.
local function subject()
  return (name:gsub("%.write$", ""))
end

--
-- **The header** (`hig.md` 3.1, and Write's drawing in `hig.html`): the
-- document's name, one fact beside it - what was last said, or its pages
-- and whether it is saved - shown whole or not at all, and the tools in
-- their groups with the dots last, against the three.
--
local function draw_tools(s, sub)
  local L = ui.layout
  local right = W - L.head_edge

  if win.headed and win.lights then
    right = W - L.lights_in - win.lights.w - 12
  end

  local tx = pk.header(s, 0, 0, W, subject(), nil)
  local left = pk.header_tools(s, right, 0, TOOLS, {
    min_left = tx + 40,
    on = function(t)
      return (t.key == "format" and panel ~= nil)
             or (t.key == "dots" and win.menus and #win.menus > 0)
    end,
  })

  if sub and sub ~= "" and tx + gfx.measure(sub) <= left - 16 then
    s:text(tx, (L.head - 1 - gfx.height()) // 2, sub, theme.text_dim, nil, "ui")
  end
end

--------------------------------------------------------------------------
-- The panel at the right.
--------------------------------------------------------------------------

-- The panel's controls, where each is, and the list a chooser opens
-- (`inspector.lua`); its log lines are Write's.
local ins = inspector.new(ui, pk, {
  name = "writer", catalogue = catalogue,
  top = work_top, bottom = function() return H end,
  redraw = function() frame() end,
})

local index_of = inspector.index_of

local doc_edit, apply_picture, reshape, delete_table, apply_shape, insert_shape
local spell_switch
local toggle_data, uncomment

-- Once for each panel and part, where each control is - for a harness to
-- press it by name, as the window manager says where a tab is.

local function say_where()
  local caret = ed.caret
  local here = doc.body[caret.para]
  local kind = (panel == "text" and (asking.now and ":ask-" .. asking.now.key
                                    or richtext.link_at(doc.body, caret) and ":link") or "")
               .. (panel == "text" and richtext.comment_at(doc.body, caret) and ":comment" or "")
               .. (panel == "text" and richtext.note_at(doc.body, caret) and ":note" or "")
               .. (here and (here.picture and ":picture" or here.shape and ":shape"
                         or here.contents and ":contents"
                         or here.table and (here.table.box and ":box"
                                            or here.table.chart and ":chart" or ":table")) or "")
  local key = panel == "text" and ("text:" .. part .. kind)
              or tostring(panel) .. (asking.margin.now and ":" .. asking.margin.now.which or "")
                 .. (panel == "document" and asking.section.key() or "")

  ins:say_where(key)
end

-- A stepper with its words at the left, as the Layout part has them. Where
-- the next control goes.
function asking.section.row(s, x0, w0, y, key, words, text, step)
  local st = { x = x0 + 120, y = y, w = w0 - 120, text = text }

  s:text(x0, y + (30 - gfx.height()) // 2, words, theme.text_dim, nil, "ui")
  pk.stepper(s, st)
  ins:control(key, st, function(cx, cy)
    local d = pk.step_at(st, cx, cy)
    if d and d ~= 0 then step(d) end
  end)

  return y + st.h + 8
end

-- The header's words and the footer's in `from`, pressed to change them.
function asking.section.words(s, x0, w0, y, from, own)
  for _, which in ipairs({ "header", "footer" }) do
    local field = { x = x0, y = y, w = w0, h = 30 }
    local words = asking.margin.words.summary(from[which])

    pk.field(s, field, false)
    s:text(field.x + 10, field.y + (30 - gfx.height()) // 2,
           ui.fitted(words or (which == "header" and "No header" or "No footer"), field.w - 20, "ui"),
           words and theme.text or theme.text_dim, nil, "ui")
    ins:control(which .. "_text", field, function() asking.margin.begin(which, false, own) end)

    y = y + 38
  end

  return y
end

-- **A section's part of the panel**: where it begins, its paper, its columns
-- and its margins, and a later section's own header and footer.
function asking.section.draw(s, x0, w0, y, i, section)
  local paper = section.paper

  if i > 1 then
    pk.label(s, x0, y, "Begins")

    local begins = { x = x0, y = y + 18, w = w0, chosen = section.new_page and 1 or 2,
                     items = { { text = "On a new page" }, { text = "Same page" } } }
    pk.segments(s, begins)
    ins:control("section_begins", begins, function(cx, cy)
      local k = pk.segment_at(begins, cx, cy)
      if k then asking.section.begins(k == 1) end
    end)

    y = begins.y + begins.h + 16
  end

  pk.label(s, x0, y, "Paper")
  y = y + 18

  local labels, chosen = {}, nil
  for k, pp in ipairs(asking.section.papers) do
    labels[k] = pp.label
    if pp.name == paper.name then chosen = k end
  end

  local pc = { x = x0, y = y, w = w0, text = chosen and labels[chosen] or paper.name }
  pk.chooser(s, pc)
  ins:control("paper", pc, function()
    ins:open_menu("paper", pc.x, pc.y + pc.h + 4, pc.w, labels, chosen, function(k)
      asking.section.set("paper", { paper = { name = asking.section.papers[k].name, landscape = paper.landscape } })
    end)
  end)

  y = y + pc.h + 8

  local turn = { x = x0, y = y, w = w0,
                 items = { { text = "Portrait" }, { text = "Landscape" } },
                 chosen = paper.landscape and 2 or 1 }
  pk.segments(s, turn)
  ins:control("turn", turn, function(cx, cy)
    local k = pk.segment_at(turn, cx, cy)
    if k then
      asking.section.set("paper", { paper = { name = paper.name, width_mm = paper.width_mm,
                                              height_mm = paper.height_mm, landscape = k == 2 } })
    end
  end)

  y = y + turn.h + 12

  -- The columns, and the room between them when there are any.
  local c = section.columns
  local cols = { x = x0 + 120, y = y, w = w0 - 120, chosen = c.count,
                 items = { { text = "1" }, { text = "2" }, { text = "3" } } }

  pk.segments(s, cols)
  s:text(x0, y + (cols.h - gfx.height()) // 2, "Columns", theme.text_dim, nil, "ui")
  ins:control("columns", cols, function(cx, cy)
    local k = pk.segment_at(cols, cx, cy)
    if k then asking.section.set("columns", { columns = { count = k, gap_mm = c.gap_mm } }) end
  end)

  y = y + cols.h + 8

  if c.count > 1 then
    y = asking.section.row(s, x0, w0, y, "column_gap", "Between them", ("%g mm"):format(c.gap_mm), function(d)
      asking.section.set("columns", { columns = { count = c.count, gap_mm = c.gap_mm + d } })
    end)
  end

  pk.label(s, x0, y + 4, "Margins")
  y = y + 22

  local m = section.margins_mm

  for _, side in ipairs({ { "top", "Top" }, { "bottom", "Bottom" },
                          { "left", "Left" }, { "right", "Right" } }) do
    y = asking.section.row(s, x0, w0, y, "margin_" .. side[1], side[2], ("%g mm"):format(m[side[1]]), function(d)
      local next_m = { top = m.top, bottom = m.bottom, left = m.left, right = m.right }
      next_m[side[1]] = math.max(0, m[side[1]] + d)
      asking.section.set("margins", { margins_mm = next_m })
    end)
  end

  if i > 1 then
    local own = { x = x0, y = y + 4, text = "Its own header and footer", on = section.own }
    pk.check(s, own)
    ins:control("section_words", own, function()
      asking.section.set("header", section.own and { header = false, footer = false }
                                   or { header = section.header, footer = section.footer })
    end)

    y = y + 34
    if section.own then y = asking.section.words(s, x0, w0, y, section, i) end

    local join = { x = x0, y = y + 8, text = "Join to the section before" }
    pk.button(s, join)
    ins:control("section_join", join, function() ed:join_section(section.para) end)
  end

  return y + 4
end

--
-- **The Document panel** (`docs/write.html`): the paper and which way it
-- lies, the columns and the margins; then the header and the footer, how
-- far each is from the edge and what they say, and the page's switches.
-- With more than one section, the caret's and the whole document apart.
--
local function draw_document(s, x0, w0, y)
  local i, sections = asking.section.now()

  if #sections > 1 then
    local which = { x = x0, y = y, w = w0, chosen = asking.section.view,
                    items = { { text = ("Section %d of %d"):format(i, #sections) }, { text = "Whole document" } } }
    pk.segments(s, which)
    ins:control("section_view", which, function(cx, cy)
      asking.section.view = pk.segment_at(which, cx, cy) or asking.section.view
      frame()
    end)

    y = y + which.h + 16
  end

  if #sections == 1 or asking.section.view == 1 then
    y = asking.section.draw(s, x0, w0, y, i, sections[i])
    if #sections > 1 then return end
  end

  local hd = { x = x0, y = y, text = "Header", on = doc.header.on }
  pk.check(s, hd)
  ins:control("header", hd, function()
    asking.margin.set("header", { on = not doc.header.on })
  end)

  local ft = { x = x0 + w0 // 2, y = y, text = "Footer", on = doc.footer.on }
  pk.check(s, ft)
  ins:control("footer", ft, function()
    asking.margin.set("footer", { on = not doc.footer.on })
  end)

  y = y + 30

  y = asking.section.row(s, x0, w0, y, "from_top", "Header margin", ("%g mm"):format(doc.header.from_top_mm), function(d)
    asking.margin.set("header", { from_top_mm = math.max(0, doc.header.from_top_mm + d) })
  end)
  y = asking.section.row(s, x0, w0, y, "from_bottom", "Footer margin", ("%g mm"):format(doc.footer.from_bottom_mm), function(d)
    asking.margin.set("footer", { from_bottom_mm = math.max(0, doc.footer.from_bottom_mm + d) })
  end)

  pk.label(s, x0, y, "Header and footer")
  y = y + 18
  y = asking.section.words(s, x0, w0, y, doc)

  local own = { x = x0, y = y, text = "Different first page", on = doc.first.on }
  pk.check(s, own)
  ins:control("first_page", own, function()
    doc_edit("first", { first = { on = not doc.first.on, header = doc.first.header,
                                  footer = doc.first.footer } })
  end)

  y = y + 28

  local lig = { x = x0, y = y + 4, text = "Ligatures", on = doc.ligatures }
  pk.check(s, lig)
  ins:control("ligatures", lig, function()
    doc_edit("ligatures", { ligatures = not doc.ligatures })
  end)

  y = y + 34

  local fc = { x = x0, y = y, text = "Facing pages", on = doc.facing }
  pk.check(s, fc)
  ins:control("facing", fc, function()
    doc_edit("facing", { facing = not doc.facing })
  end)

  local hy = { x = x0 + w0 // 2, y = y, text = "Hyphenation", on = doc.hyphenation }
  pk.check(s, hy)
  ins:control("hyphenation", hy, function()
    doc_edit("hyphenation", { hyphenation = not doc.hyphenation })
  end)

  y = y + 30

  -- The language the document is hyphenated in, and its spelling checked
  -- in (`spelling.tag`: "en-us" is the kit's "en-US").
  local tags = { "en-us", "es" }
  local names = {}
  for i, t in ipairs(tags) do names[i] = writedoc.LANGUAGES[t] end

  s:text(x0, y + (30 - gfx.height()) // 2, "Language", theme.text_dim, nil, "ui")

  local lang = { x = x0 + 120, y = y, w = w0 - 120,
                 text = writedoc.LANGUAGES[doc.language] or doc.language }
  pk.chooser(s, lang)
  ins:control("language", lang, function()
    ins:open_menu("language", lang.x, lang.y + lang.h + 4, lang.w, names,
              index_of(tags, doc.language),
              function(i) doc_edit("language", { language = tags[i] }) end)
  end)
end

local function draw_panel(s)
  if not panel then return end

  local px = W - PANEL_W
  local x0, w0 = px + 14, PANEL_W - 28
  local look, layout, style, own = ed:look()
  local caret = ed.caret
  local y

  local wt = work_top()

  s:fill(px, wt, PANEL_W, H - wt, theme.window)
  s:fill(px, wt, 1, H - wt, theme.line_soft)

  -- Text and Document, the panel's two faces.
  local tabs = { x = x0, y = wt + 12, w = w0, accent = true,
                 items = { { text = "Text" }, { text = "Document" } },
                 chosen = panel == "text" and 1 or 2 }
  pk.segments(s, tabs)
  ins:control("tabs", tabs, function(cx, cy)
    local i = pk.segment_at(tabs, cx, cy)
    if i == 1 then panel = "text" elseif i == 2 then panel = "document" end
  end)

  y = tabs.y + tabs.h + 16

  local here = doc.body[caret.para]

  local link = panel == "text" and richtext.link_at(doc.body, caret)

  local function ask(at)
    return ins:ask(s, x0, w0, at, asking.now, focus == "ask", {
      press = function(cx, cy) asking.press(cx, cy) end,
      done = function() asking.done() end,
      cancel = function() asking.drop() end,
    })
  end

  if panel == "text" and asking.now and asking.now.key == "link" then
    y = ask(y)
  elseif link then
    y = ins:link(s, x0, w0, y, link.link, {
      change = function() asking.link.start() end,
      open = function() asking.link.open(link.link) end,
      remove = function() asking.link.set(link.a, link.b, false) end,
    })
  end

  -- **In words a comment is about** (W7d).
  local noted_id = panel == "text" and richtext.comment_at(doc.body, caret)

  if noted_id then
    local words = ""
    for _, c in ipairs(doc.comments) do if c.id == noted_id then words = c.text end end

    y = ins:comment(s, x0, w0, y, words, focus == "comment", {
      focus = function() focus = "comment" end,
      delete = function() uncomment(noted_id) end,
    })
  end

  -- **At a footnote** (`docs/write.md` R4).
  local foot, foot_no = nil, nil
  if panel == "text" then foot, foot_no = richtext.note_at(doc.body, caret) end

  if foot then
    y = ins:note(s, x0, w0, y, foot_no, foot.text, focus == "note", {
      focus = function() focus = "note" end,
      delete = function() asking.note.delete() end,
    })
  end

  if panel == "text" and here and here.picture then
    ins:picture(s, x0, w0, y, here.picture, { width = function(mm) apply_picture(mm) end })
    say_where(s)
    return
  end

  if panel == "document" then
    if asking.margin.now then asking.margin.draw(s, x0, w0, y) else draw_document(s, x0, w0, y) end
    say_where(s)
    return
  end

  -- What a table, a text box and a chart change through.
  local tabled = {
    reshape = function(fields) reshape(fields) end,
    delete = function() delete_table() end,
    data = function() toggle_data() end,
  }

  if here and here.table and here.table.chart then
    ins:chart(s, x0, w0, y, here.table, data_open == caret.para, tabled)
    say_where(s)
    return
  end

  if here and here.shape then
    ins:shape(s, x0, w0, y, here.shape, {
      shape = function(fields) apply_shape(fields) end,
      delete = function()
        ed:remove(ed.caret.para, { para = math.max(1, ed.caret.para - 1), at = 1 })
      end,
    })
    say_where(s)
    return
  end

  if here and here.contents then
    ins:contents(s, x0, w0, y, here.contents, {
      levels = function(n) asking.contents.set(n) end,
      delete = function()
        ed:remove(ed.caret.para, { para = math.max(1, ed.caret.para - 1), at = 1 })
      end,
    })
    say_where(s)
    return
  end

  -- A text box, or a table, above the text's part, which works on the
  -- cell's text.
  if here and here.table and here.table.box and caret.row then
    y = ins:box(s, x0, w0, y, here.table.box, tabled)
  elseif here and here.table and caret.row then
    y = ins:table(s, x0, w0, y, here.table, tabled)
  end

  ins:text(s, x0, w0, y, look, layout, style, doc.styles, here and here.table, part, {
    style = function(style_name) ed:restyle(style_name) end,
    part = function(p) part = p end,
    char = function(fields) ed:format(fields) end,
    para = function(fields) ed:arrange(fields) end,
    words = asking.words.choices(own),
    link = not link and function() asking.link.start() end or nil,
    ask = asking.now and asking.now.key ~= "link" and ask or nil,
    add = not caret.row and function() asking.style.new() end or nil,
    update = asking.style.differs() and function() asking.style.update() end or nil,
    rename = asking.style.fixed(style) == nil and function() asking.style.rename() end or nil,
    delete = style ~= writedoc.BODY and function() asking.style.delete() end or nil,
  })

  say_where(s)
end

--------------------------------------------------------------------------
-- A frame.
--------------------------------------------------------------------------

local counted_words

local function caret_page()
  local here = pageset.locate(set, measure, ed.caret)
  return here and here.page or 1
end

local function caret_px()
  local here = pageset.locate(set, measure, ed.caret)

  if not here then return nil end

  local px, py = page_at(here.page)
  local x = px + math.floor(here.x_pt * scale() + 0.5)
  local y = py + math.floor((here.baseline_pt - here.ascent_pt) * scale())
  local h = math.max(8, math.floor(here.height_pt * scale() + 0.5))

  return x, y, h, here
end

-- The look the last frame was drawn in, to know when it changed.
local drawn_in = nil

--
-- **The word count** (R1): the document's words, or the selection's of
-- them, in the note - `textedit` counts, a paragraph at a time - worked
-- out once a version, and said in the log when the words change.
--
local count = { version = nil, words = "", said = nil }

function counted_words()
  if count.version ~= version then
    count.version = version

    local words, chars = ed:count()
    local plural = words == 1 and "" or "s"
    local line

    if ed:selected() then
      local all = select(1, ed:count(true))
      count.words = ("%d of %d words"):format(words, all)
      line = ("writer: %d word%s, %d characters chosen"):format(words, plural, chars)
    else
      count.words = ("%d word%s"):format(words, plural)
      line = ("writer: %d word%s, %d characters"):format(words, plural, chars)
    end

    -- Said when the words change, not at every letter.
    local key = count.words

    if key ~= count.said then
      count.said = key
      print(line)
    end
  end

  return count.words
end

function frame()
  if not win:surface() then return end

  local s = win:canvas()

  local dx, dy, dw = desk_area()

  desk:draw(s, DESK, SHADOW)
  say_waves()

  local cx, cy, ch = caret_px()

  if cx and cy + ch > dy and cy < H and cx >= dx and cx < dx + dw then
    local y0 = math.max(dy, cy)
    s:fill(cx, y0, 2, math.min(cy + ch, H) - y0, CARET)
  end

  ins:begin()

  if side.shown then
    local wt = work_top()
    side:draw(s, wt, H - wt, caret_page())
  end

  -- What was last said, beside the document's name - or its pages, its
  -- words, and whether what is on the screen is what is on the disk.
  -- The words are R1's count, the selection's while there is one.
  draw_tools(s, said or ("%d page%s, %s%s"):format(#set.pages, #set.pages == 1 and "" or "s",
                                                  counted_words(),
                                                  ed.dirty and ", edited"
                                                  or (path and ", saved" or "")))

  if find then
    local b = find.bar
    b.x, b.y, b.w = 0, tools_bottom(), W
    b.needle, b.count, b.current = find.needle, #find.matches, find.current
    b.replacing, b.replacement = find.replacing, find.replacement
    b.case, b.words, b.within = find.case, find.words, find.within
    b.focus = (focus == "find" or focus == "replace") and focus or nil
    b.chosen = find.chosen
    pk.findbar(s, b)

    -- Where each part is, once for each shape of the bar - for a harness
    -- to press it by name, as the panel's controls are said.
    local shape_of = ("%d:%s"):format(W, tostring(b.replacing))

    if find.parts_said ~= shape_of then
      find.parts_said = shape_of

      for _, bit in ipairs(b.parts) do
        local box = bit.box
        print(("writer: find %s at %d,%d %dx%d"):format(bit.key, box.x, box.y,
                                                       box.w or 0, box.h or 0))
      end
    end
  end

  draw_panel(s)
  ins:draw_menu(s)

  drawn_in = { headed = win.headed, window = theme.window, text = theme.text }
  win:paint_canvas(s)
  win:commit()
  place_lights()
end

--
-- **A look changed** - its colours, or whether windows have title bars -
-- which the kit has already taken in, and which Write has to draw again
-- for: it draws everything else the moment it happens, so the kit's call
-- after each event would be a second frame for nothing.
--
win.on_paint = function()
  local d = drawn_in

  if not d or ui.hearing[win] or d.headed ~= win.headed or d.window ~= theme.window
     or d.text ~= theme.text then
    frame()
  end
end

local function report()
  local x, y = page_at(1)
  local w, h = page_px(set.pages[1])

  print(("writer: %s, %d page%s at %d%%, page 1 at %d,%d %dx%d"):format(
    name, #set.pages, #set.pages == 1 and "" or "s", desk:percent(), x, y, w, h))
end

--------------------------------------------------------------------------
-- The view.
--------------------------------------------------------------------------

-- The desk scrolled to show the caret: the whole of its line where that
-- fits - a chart or a shape the caret is on, not only its left edge.
local function follow()
  local cx, cy, ch, here = caret_px()

  if not cy then return end

  local px = page_at(here.page)
  local right = px + math.floor((here.line.x_pt + here.line.width_pt
                                 + set.pages[here.page].shift_pt) * scale() + 0.5)

  desk:follow(cx, cy, ch, right)
end

local function zoom_to(z)
  if not desk:zoom_to(z) then return end

  frame()
  report()
end

--------------------------------------------------------------------------
-- Editing and formatting.
--------------------------------------------------------------------------

local function changed()
  version = version + 1
  frame()
end

local touched

-- What an undo puts back besides the body and the caret: the document's
-- settings, each a table no edit changes in place.
local function settings()
  return { styles = doc.styles, char_styles = doc.char_styles, paper = doc.paper, columns = doc.columns, comments = doc.comments,
           margins_mm = doc.margins_mm, header = doc.header, footer = doc.footer, first = doc.first,
           facing = doc.facing, hyphenation = doc.hyphenation,
           ligatures = doc.ligatures, language = doc.language }
end

local function put_back(entry)
  if doc.styles ~= entry.styles or doc.char_styles ~= entry.char_styles then
    doc.styles, doc.char_styles = entry.styles, entry.char_styles
    writedoc.by_name(doc, by_name)
  end

  doc.comments = entry.comments
  doc.paper, doc.margins_mm, doc.columns = entry.paper, entry.margins_mm, entry.columns
  doc.header, doc.footer, doc.first = entry.header, entry.footer, entry.first
  doc.facing, doc.hyphenation = entry.facing, entry.hyphenation
  doc.ligatures, doc.language = entry.ligatures, entry.language
end

-- The pages' count and size, so the log hears when they change.
local shape = nil

local function report_if_changed()
  local now = ("%d:%s:%s:%s"):format(#set.pages, set.pages[1].width_pt, set.pages[1].height_pt,
                                     tostring(set.facing))

  if now ~= shape then
    shape = now
    report()
  end
end

--
-- **The text, edited** (`textedit.lua`): after an edit the pages are set
-- again, the desk follows the caret and a frame is drawn; after a move the
-- pages are drawn again only when the selection changed, or a chart's
-- data opened or closed.
--
--
-- **Kept copies** (`office.md` O4, `docfile.keep`): a document with changes
-- not saved is kept after thirty seconds of quiet - on the window's own
-- clock, never in a paint - and the copy goes when it is saved. `edits`
-- counts what has changed, so a copy is not kept twice for the same.
--
local KEEP_QUIET_S = 30
local edits, kept_edits, last_edit = 0, 0, 0
local counter_hz = (fs.read("/Devices/cpu") or {}).counter_hz or 62500000

function touched()
  edits = edits + 1
  last_edit = sys.ticks()
end

--
-- **What spelling costs a key**, said when the key finished a word: the
-- word's check, the waves on the pages drawn again, and the whole of what
-- the window did for the key - setting the paragraph, the pages drawn -
-- so a suite can see the first two stay small beside the third.
--
local function say_spelled(checked, t0, spelled_ticks)
  if not checked or #checked == 0 then return end

  local words = {}

  for i, c in ipairs(checked) do
    words[i] = ("%q %s"):format(c.word, c.wrong and "wrong" or "right")
  end

  local us = 1000000 / SPELL_HZ

  print(("writer: spelled %s in %d us, waves %d us, the key %d us"):format(
        table.concat(words, ", "), math.floor(spelled_ticks * us),
        math.floor(spell.wave_ticks * us), math.floor((sys.ticks() - t0) * us)))
end

ed = textedit.new{
  doc = doc, by_name = by_name, measure = measure,
  set = function() return set end,
  body_style = writedoc.BODY,
  keep = settings, put_back = put_back,
  on = {
    edited = function()
      local t0 = sys.ticks()

      touched()
      fit_data()
      said = nil
      set = setting()

      spell.check_ticks = 0
      local checked = spell_edited()
      local spelled = spell.check_ticks

      spell.wave_ticks = 0
      follow()
      changed()
      report_if_changed()
      say_spelled(checked, t0, spelled)
    end,
    undone = function()
      touched()
      fit_data()
      set = setting()
      spell_undone()
      follow()
      changed()
      report_if_changed()
    end,
    moved = function(redraw)
      if spell_left() then redraw = true end
      if redraw then version = version + 1 end

      if fit_data() then
        set = setting()
        version = version + 1
      end

      follow()
      frame()
    end,
    looked = function() frame() end,
    all = function() changed() end,
  },
}

--
-- **A change to the document's settings** - the paper, the margins, a
-- header or a footer - each a new table in place of the old, checked as a
-- file's would be, and undone as an edit is. A run of one kind - the
-- words typed in one of a header's fields - is one step to undo.
--
function doc_edit(kind, fields)
  ed:step(kind, kind:find("^header_text") ~= nil or kind == "comment_text")

  local t = {}
  for k, v in pairs(doc) do t[k] = v end
  for k, v in pairs(fields) do t[k] = v end

  local checked = writedoc.check(t)

  if not checked then return end

  doc.paper, doc.margins_mm, doc.columns = checked.paper, checked.margins_mm, checked.columns
  doc.body = fields.body or doc.body
  doc.header, doc.footer, doc.first = checked.header, checked.footer, checked.first
  doc.facing, doc.hyphenation = checked.facing, checked.hyphenation
  doc.ligatures, doc.language = checked.ligatures, checked.language
  doc.comments = checked.comments
  ed.dirty = true
  touched()
  said = nil
  set = setting()
  changed()
  report_if_changed()
end

-- A shape's kind, size or colour.
function apply_shape(fields)
  local here = doc.body[ed.caret.para]
  local body = {}
  for i, p in ipairs(doc.body) do body[i] = p end

  local raw = {}
  for k, v in pairs(here) do raw[k] = v end

  local sh = {}
  for k, v in pairs(here.shape) do sh[k] = v end
  for k, v in pairs(fields) do sh[k] = v end

  raw.shape = sh
  body[ed.caret.para] = richtext.paragraph(raw, by_name, here.style)

  local now = body[ed.caret.para].shape
  print(("writer: shape %s %g by %g mm, %s"):format(now.kind, now.width_mm, now.height_mm, now.fill))
  ed:edited(body, ed.caret, "format", true)
end

-- A picture's width, its height kept in proportion.
function apply_picture(width_mm)
  local here = doc.body[ed.caret.para]
  local pic = here.picture
  local body = {}
  for i, p in ipairs(doc.body) do body[i] = p end

  local raw = {}
  for k, v in pairs(here) do raw[k] = v end
  raw.picture = { name = pic.name, width_mm = width_mm,
                  height_mm = pic.height_mm * width_mm / pic.width_mm }
  body[ed.caret.para] = richtext.paragraph(raw, by_name, here.style)
  ed:edited(body, ed.caret, "format", true)
end

-- The pictures the body shows, each its bytes as they came - whether or not
-- this build can draw them - for the file and for a kept copy.
local function held_pictures()
  local shown, list = {}, {}

  for _, p in ipairs(doc.body) do
    local pname = p.picture and p.picture.name
    local held = pname and pictures[pname]

    if held and not shown[pname] then
      shown[pname] = true
      list[#list + 1] = { name = pname, bytes = held.bytes }
    end
  end

  return list
end

--
-- **The first page, small** (`office.md` O4): `set`'s first page drawn by
-- `drawer` into a surface `docfile.PREVIEW_W` wide - the caller's to free -
-- for the file's `preview.png` and the template chooser. A page that small
-- sets its text as grey rules where the lines are, and only a title is
-- rasterised; so drawing it is a fill, a few rules and a few glyphs.
--
local function first_page(set_, drawer_)
  local page = set_.pages[1]

  if not page then return nil end

  local scale = docfile.PREVIEW_W / page.width_pt
  local w = docfile.PREVIEW_W
  local h = math.max(1, math.floor(page.height_pt * scale + 0.5))
  local ok, s = pcall(gfx.surface, { w = w, h = h })

  if not ok or not s then return nil end

  drawer_:page(set_, page, s, scale, 0, 0, PAPER)
  return s
end

-- The document's preview, as a PNG, and what it cost: nil when it could not
-- be drawn, which saves the document without one rather than not at all.
local function preview_png()
  local t0 = sys.ticks()
  local s = first_page(set, drawer)

  if not s then return nil end

  local t1 = sys.ticks()
  local ok, png = pcall(gfx.encode_png, s)
  local w, h = s:size()

  s:free()

  if not ok then
    print("writer: no preview: " .. tostring(png))
    return nil
  end

  print(("writer: preview %dx%d, %d bytes, drawn in %.1f ms and encoded in %.1f ms"):format(
        w, h, #png, (t1 - t0) * 1000 / counter_hz, (sys.ticks() - t1) * 1000 / counter_hz))

  return png
end

--
-- **A template's first page, from its text**, for the chooser when the file
-- carries no preview (the system's, which the build makes where no page can
-- be drawn): checked as a file is, set, and drawn by a drawer of its own -
-- its pictures are not this document's, so each shows as its place.
--
local template_drawer = nil

local function draw_template(text)
  local raw = docfile.document(text)
  local tdoc = raw and writedoc.check(raw)

  if not tdoc then return nil end

  template_drawer = template_drawer or pagedraw.new(measure)

  return first_page(pageset.set(tdoc, measure, pageset.cache()), template_drawer)
end

--
-- **New from Template** (`office.md` O4): the chooser, and the template
-- chosen opened as a new, untitled document in a window of its own, as New
-- opens one.
--
local function new_from_template()
  local chooser = templates.choose("write", function(chosen)
    print(("writer: new from template %s"):format(chosen))
    fs.send("/Running/wm", { type = "launch", program = "writer",
                             args = "--template " .. files.quote(chosen), wait = false })
  end, { draw = draw_template })

  if chooser then chooser:run() end

  frame()
end

local function save()
  local was = path

  if not path then
    local n = 1

    repeat
      path = ("/Home/Untitled%s.write"):format(n == 1 and "" or (" " .. n))
      n = n + 1
    until not fs.getattr(path)

    name = path:match("([^/]+)$")
  end

  -- Checked as `writedoc.save` checks it, and saved with its first page
  -- drawn small beside it (`office.md` O4).
  local clean, why = writedoc.check(doc)
  local ok = false

  if clean then
    ok, why = docfile.save(path, clean, held_pictures(), { preview = preview_png() })
  end

  if ok then
    ed.dirty = false

    -- Saved, the kept copy is not needed - under the name it had, and the
    -- one it has now.
    docfile.forget("write", was)
    if was ~= path then docfile.forget("write", path) end
    kept_edits = edits
    remember(path)
    said = "Saved " .. name

    -- A new name, which a header may show.
    if asking.margin.facts().title ~= asking.margin.title then
      set = setting()
      version = version + 1
    end

    print(("writer: saved %s, %d paragraphs"):format(path, #doc.body))
  else
    said = "Couldn't save: " .. tostring(why)
    print("writer: not saved: " .. tostring(why))
  end

  frame()
end

local function export()
  local to = path and path:gsub("%.write$", "") .. ".pdf" or "/Home/Untitled.pdf"
  local ok, notes = pdf.write(to, set, measure,
                              { title = (name:gsub("%.write$", "")), pictures = picture,
                                links = pageset.link_marks(set, measure, doc.body),
                                contents = pageset.contents_marks(set),
                                comments = pageset.comment_marks(set, measure, doc.body,
                                                                 doc.comments) })

  if ok then
    said = "Exported " .. to:match("([^/]+)$")

    if notes.missing > 0 then
      said = said .. (" \u{b7} %d character%s missing from the font"):format(notes.missing,
        notes.missing == 1 and "" or "s")
    end

    print(("writer: exported %s, %d pages, %d bytes"):format(to, notes.pages,
                                                            notes.bytes))
  else
    said = "Couldn't export: " .. tostring(notes)
    print("writer: export stopped: " .. tostring(notes))
  end

  frame()
end

-- **Word's DOCX**, beside the document (`docxwrite.lua`, W6): a document
-- somebody without Kosmos can open and go on editing.
local function export_docx()
  local to = path and path:gsub("%.write$", "") .. ".docx" or "/Home/Untitled.docx"
  local ok, notes = docxwrite.write(to, doc, { title = (name:gsub("%.write$", "")),
                                                date = asking.margin.facts().date,
                                                page_of = set.page_of,
                                                pictures = picture })

  if ok then
    said = "Exported " .. to:match("([^/]+)$")
    print(("writer: exported %s, %d paragraphs, %d bytes"):format(to, notes.paragraphs,
                                                                 notes.bytes))
  else
    said = "Couldn't export: " .. tostring(notes)
    print("writer: export stopped: " .. tostring(notes))
  end

  frame()
end

-- The document as HTML, Markdown or plain text (`richhtml.lua`), where the
-- Save panel says, which asks before it writes over a file. A page's
-- pictures are inside it, so it is one file to send.
function asking.export(ext)
  local rich = use("/Kosmos/Libraries/richhtml.lua")
  local title = name:gsub("%.%w+$", "")

  local function source(pname)
    local p = pictures[pname]
    local mime = use("/Kosmos/Libraries/filetypes.lua").mime_type(pname)

    return p and p.bytes and "data:" .. mime .. ";base64,"
           .. use("/Kosmos/Kits/compress").base64(p.bytes) or nil
  end

  local function write(to)
    if not to:lower():match("%." .. ext .. "$") then to = to .. "." .. ext end

    local text, left

    if ext == "html" then
      text, left = rich.page(doc, { title = title, pictures = source })
    else
      text, left = (ext == "md" and rich.markdown or rich.text)(doc.body, { by_name = by_name })
    end

    local ok, why = use("/Kosmos/Libraries/regions.lua").write_string(to, text)

    if ok then
      said = "Exported " .. to:match("([^/]+)$")
      if left > 0 then
        said = said .. (" \u{b7} %d picture%s or shape%s left out"):format(left, left == 1 and "" or "s",
                                                                          left == 1 and "" or "s")
      end
      print(("writer: exported %s, %d bytes, %d left out"):format(to, #text, left))
    else
      said = "Couldn't export: " .. tostring(why)
      print("writer: export stopped: " .. tostring(why))
    end
  end

  local chooser = use("/Kosmos/Libraries/panel.lua").save{
    start = (path or docx_from) and (path or docx_from):match("^(.*)/") or "/Home",
    name = title .. "." .. ext, on_choose = write,
  }

  if chooser then chooser:run() end

  frame()
end

-- A copy kept now, as the file would be saved.
local function keep_now()
  kept_edits = edits

  local clean = writedoc.check(doc)

  if not clean then return end

  local ok, why = docfile.keep("write", path, clean, held_pictures(), name)

  if ok then
    print(("writer: kept %s"):format(path or name))
  else
    print("writer: not kept: " .. tostring(why))
  end
end

--
-- **The kept copy opened** in place of what the file holds: the document,
-- its pictures and its styles, the caret at the top, edited and not saved.
--
local function restore(kept)
  local kept_doc, held = writedoc.open(kept.file)

  if not kept_doc then
    said = "Can't open the recovered copy: " .. tostring(held)
    frame()
    return
  end

  local zip = use("/Kosmos/Libraries/zip.lua")

  for _, pname in ipairs(held or {}) do
    local bytes = zip.read(kept.file, pname, 64 * 1024 * 1024)
    pictures[pname] = bytes and { bytes = bytes } or false
  end

  -- The same tables, filled again: the editor and the setting hold them.
  for k in pairs(doc) do doc[k] = nil end
  for k, v in pairs(kept_doc) do doc[k] = v end
  writedoc.by_name(doc, by_name)

  ed.caret, ed.anchor, ed.column = { para = 1, at = 1 }, nil, nil
  ed.undo_steps, ed.redo_steps = {}, {}
  ed.dirty = true
  data_open = nil
  said = "Recovered \u{2013} not saved"
  set = setting()
  version = version + 1
  spell_undone()
  follow()
  frame()
  report_if_changed()
  print(("writer: kept copy opened, %d paragraphs"):format(#doc.body))
end

--
-- **Offered back** when the document is opened: a copy kept for this path
-- is what was lost when the machine or Write stopped. A copy of a document
-- never saved is offered to a new one only when it was kept before the
-- machine last started, since one kept since then may be another window's,
-- still open.
--
local function offer_kept()
  local _, boot = docfile.now()

  for _, e in ipairs(docfile.kept("write")) do
    local mine = (path and e.path == path)
                 or (not path and not e.path and boot and e.boot > 0 and e.boot < boot - 5)

    if mine then
      local clock = use("/Kosmos/Libraries/clock.lua")
      local when = e.epoch > 0 and clock.time_string(clock.at(e.epoch)) or "before"

      said = ("Recovered %s from %s"):format(e.name, when)
      print(("writer: kept copy offered, %s from %s"):format(e.name, when))
      ins:open_menu("recovery", 12, tools_bottom() + 2, 300,
                    { "Restore", "Discard" }, nil,
                    function(i)
                      if i == 1 then
                        restore(e)
                      else
                        docfile.forget("write", e.path)
                        said = nil
                        print("writer: kept copy left")
                        frame()
                      end
                    end)
      return
    end
  end
end

-- **A recent document**, opened as Tracker opens one: in a window of its own.
local function open_recent(p)
  local how = use("/Kosmos/Libraries/filetypes.lua").how_to_open(p, fs.getattr(p))

  if not how then
    said = "No app opens " .. (p:match("([^/]+)$") or p)
    frame()
    return
  end

  print(("writer: opening recent %s"):format(p))
  fs.send("/Running/wm", { type = "launch", program = how.program, args = how.args, wait = false })
end

-- **Open...**: the system's Open panel, the document chosen opened in a
-- window of its own.
local function open_other()
  local chooser = use("/Kosmos/Libraries/panel.lua").open{
    start = path and path:match("^(.*)/") or "/Home",
    filter = function(n)
      local low = n:lower()
      return low:match("%.write$") ~= nil or low:match("%.docx$") ~= nil
             or use("/Kosmos/Libraries/textdoc.lua").reader(low) ~= nil
    end,
    on_choose = function(chosen) open_recent(chosen) end,
  }

  if chooser then chooser:run() end

  frame()
end

-- **Save As...**: the system's Save panel, and this document saved there
-- under the name chosen - `.write` added when it is not there.
local function save_as()
  local was = path
  local chooser = use("/Kosmos/Libraries/panel.lua").save{
    start = path and path:match("^(.*)/") or "/Home",
    name = name:match("%.write$") and name or (name .. ".write"),
    on_choose = function(chosen)
      if not chosen:lower():match("%.write$") then chosen = chosen .. ".write" end

      path, name = chosen, chosen:match("([^/]+)$")
      save()

      if was ~= path then docfile.forget("write", was) end
    end,
  }

  if chooser then chooser:run() end

  frame()
end

--------------------------------------------------------------------------
-- Find and replace (`office.md` O2): `textedit:find` the search, and
-- `pk.findbar` the bar.
--------------------------------------------------------------------------

local function find_opts()
  return { case = find.case, words = find.words, within = find.within and find.range or nil }
end

-- Match `i` shown: selected, the desk following it. None: the selection
-- let go, the caret at its start.
local function show_match(i)
  local m = find.matches[i]

  find.current = m and i or 0
  version = version + 1

  if not m then
    if ed:selected() then
      local a, b = ed:range()
      ed:move(richtext.before(b, a) and b or a)
    else
      frame()
    end

    return
  end

  print(("writer: match %d of %d"):format(i, #find.matches))
  ed.anchor = nil
  ed.caret = m.from
  ed:move(m.to, true)
end

--
-- **Looked for again** - a letter typed into the field, a switch pressed,
-- a replacement made - and the first match at or after `from` shown, or
-- the first of all when there is none after it.
--
local function search(from)
  find.matches = ed:find(find.needle, find_opts())
  print(("writer: found %d"):format(#find.matches))

  local first = #find.matches > 0 and 1 or 0

  if from then
    for i, m in ipairs(find.matches) do
      if not richtext.before(m.from, from) then
        first = i
        break
      end
    end
  end

  show_match(first)
end

-- The next match, or the one before: round from the last to the first.
local function step_match(by)
  local n = #find.matches

  if n == 0 then return end

  show_match((find.current - 1 + by) % n + 1)
end

-- The start of the selection, or the caret.
local function selection_start()
  local a, b = ed:range()
  return richtext.before(b, a) and b or a
end

-- Whether the match shown is what is selected: a replacement replaces
-- what a person sees chosen, and a first press only chooses it.
local function showing(m)
  local a, b = ed.anchor, ed.caret

  if not a or not m then return false end

  local function same(p, q)
    return p.para == q.para and p.at == q.at and p.row == q.row and p.col == q.col
  end

  return (same(a, m.from) and same(b, m.to)) or (same(a, m.to) and same(b, m.from))
end

local function replace_one()
  local m = find.matches[find.current]

  if not m then return end

  if not showing(m) then
    show_match(find.current)
    return
  end

  ed:replace(m, find.replacement)
  print("writer: replaced 1")
  search(ed.caret)
end

local function replace_every()
  local n = ed:replace_all(find.matches, find.replacement)

  print(("writer: replaced %d"):format(n))
  search(ed.caret)
end

--
-- **Control-F** opens the bar, its field with the keyboard - holding what
-- is selected, when that is a few words on one line - and Control-Shift-F
-- opens it with Replace. Control-H is Backspace's byte, so it cannot be.
--
local function open_find(replacing)
  if not find then
    find = { needle = "", replacement = "", replacing = false,
             case = false, words = false, within = false,
             matches = {}, current = 0, origin = selection_start(), bar = {} }

    if ed:selected() then
      local t = richtext.text(doc.body, ed.anchor, ed.caret)

      if #t <= 64 and not t:find("\n") then find.needle = t end
    end

    desk:refit()
  end

  find.replacing = find.replacing or replacing
  focus = "find"
  -- What the field holds, chosen: a word typed now replaces it, as
  -- Safari's Control-F and Word's do.
  find.chosen = find.needle ~= ""
  print(("writer: find bar open%s"):format(find.replacing and ", with replace" or ""))

  if find.needle ~= "" then
    search(find.origin)
  else
    version = version + 1
    frame()
  end
end

-- **Escape closes it**, the caret left on the match.
local function close_find()
  find = nil

  if focus == "find" or focus == "replace" then focus = nil end

  desk:refit()
  version = version + 1
  print("writer: find bar closed")
  frame()
end

-- A press on the bar: a field, an arrow, a replacement, a switch.
local function find_press(x, y)
  local hit = pk.findbar_at(find.bar, x, y)

  if hit == "find" then
    focus = "find"
  elseif hit == "replacement" then
    focus = "replace"
  elseif hit == "next" then
    step_match(1)
  elseif hit == "previous" then
    step_match(-1)
  elseif hit == "replace" then
    replace_one()
  elseif hit == "all" then
    replace_every()
  elseif hit == "case" then
    find.case = not find.case
    search(find.origin)
  elseif hit == "words" then
    find.words = not find.words
    search(find.origin)
  elseif hit == "within" then
    -- In what is selected now; nothing selected, nothing to be in.
    if find.within then
      find.within, find.range = false, nil
    elseif ed:selected() then
      find.within, find.range = true, { ed.anchor, ed.caret }
    end

    search(find.origin)
  elseif hit == "close" then
    close_find()
    return
  end

  frame()
end

-- A key with the find bar's field: typed into it, Return the next match -
-- or the replacement, in the Replace field - Shift-Return the one before,
-- Tab the other field, Escape the bar closed.
local function find_key(c)
  local k, mods = keys.parts(c)
  local field = focus == "find" and "needle" or "replacement"
  local chosen = find.chosen and field == "needle"

  find.chosen = false

  if c == 27 then
    close_find()
  elseif c == 9 then
    if find.replacing then focus = (focus == "find") and "replace" or "find" end
    frame()
  elseif k == 13 and mods == keys.SHIFT then
    step_match(-1)
  elseif c == 13 or c == 10 then
    if focus == "replace" then replace_one() else step_match(1) end
  elseif c == 8 or c == 127 then
    local t = chosen and "" or find[field]

    if chosen then
      find[field] = ""
    elseif #t > 0 then find[field] = t:sub(1, (utf8.offset(t, 0, #t) or #t) - 1) end

    if field == "needle" then search(find.origin) else frame() end
  elseif keys.printable(c) then
    find[field] = (chosen and "" or find[field]) .. keys.text(c)

    if field == "needle" and utf8.len(find.needle) then search(find.origin) else frame() end
  end

  return true
end

--------------------------------------------------------------------------
-- What goes in.
--------------------------------------------------------------------------

--
-- **A picture put in** (Picture, W5): read, decoded for its size, named
-- inside the document, and set after the caret's paragraph at its size at
-- 96 to the inch - no wider than the column - with a caption under it in
-- Caption, the caret in the caption, as Pages does.
-- `bytes` are the file's, when they are in hand already.
--
-- A document holds PNG and JPEG: any other picture goes in as a PNG.
--
local function insert_picture(file, bytes)
  local why

  if not bytes and not file:lower():match("%.png$") and not file:lower():match("%.jpe?g$") then
    bytes, why = use("/Kosmos/Libraries/pictures.lua").as_png(file)

    if not bytes then
      said = ("Couldn't insert %s: %s"):format(file:match("([^/]+)$"), tostring(why))
      frame()
      return
    end

    file = file:gsub("%.%w+$", "") .. ".png"
  end

  bytes = bytes or fs.read(file)

  if type(bytes) ~= "string" then
    said = "Could not read " .. tostring(file)
    frame()
    return
  end

  local surface = decode(bytes)

  if not surface then
    said = ("%s is not a picture Write can read"):format(file:match("([^/]+)$"))
    frame()
    return
  end

  local n = 1
  local ext = (file:match("%.(%w+)$") or "png"):lower()

  -- A name no picture in the document has - loaded, or held unread.
  while pictures[("pictures/%d.%s"):format(n, ext)] ~= nil do n = n + 1 end

  local pname = ("pictures/%d.%s"):format(n, ext)
  local pw, ph = surface:size()
  local w_mm = pw * 25.4 / 96
  local i, sections = asking.section.now()
  local column = writedoc.column_mm(sections[i])

  if w_mm > column then w_mm = column end

  local h_mm = w_mm * ph / pw

  pictures[pname] = { bytes = bytes, surface = surface }

  local body = {}
  for i, p in ipairs(doc.body) do body[i] = p end

  local pic = richtext.paragraph({ style = writedoc.BODY, align = "center",
                                   picture = { name = pname, width_mm = w_mm, height_mm = h_mm } },
                                 by_name, writedoc.BODY)
  local caption = richtext.paragraph({ style = by_name.Caption and "Caption" or writedoc.BODY,
                                       align = "center", runs = {} }, by_name, writedoc.BODY)

  table.insert(body, ed.caret.para + 1, pic)
  table.insert(body, ed.caret.para + 2, caption)

  print(("writer: picture %s, %dx%d px, %.1f by %.1f mm"):format(pname, pw, ph, w_mm, h_mm))
  ed:edited(body, { para = ed.caret.para + 2, at = 1 }, "picture")
end

--
-- **A table put in** (Table, W5b): three rows of three cells, the first a
-- header, after the caret's paragraph - or the table the caret is in - the
-- caret in its first cell, and a paragraph after it to type on when there
-- was none.
--
local function insert_table()
  local body = {}
  for i, p in ipairs(doc.body) do body[i] = p end

  local style = by_name[writedoc.BODY] and writedoc.BODY or doc.styles[1].name
  local t = richtext.paragraph(richtext.new_table(3, 3, style, true), by_name, style)
  local n = ed.caret.para + 1

  table.insert(body, n, t)

  if not body[n + 1] then body[n + 1] = { style = style, runs = {} } end

  print(("writer: table %d by %d at paragraph %d"):format(#t.table.rows, t.table.columns, n))
  ed:edited(body, { para = n, at = 1, row = 1, col = 1 }, "table")
end

--
-- **A text box put in** (Text, W7a): 80 mm wide, bordered, centred, after
-- the caret's paragraph, the caret in it.
--
local function insert_box()
  local body = {}
  for i, p in ipairs(doc.body) do body[i] = p end

  local style = by_name[writedoc.BODY] and writedoc.BODY or doc.styles[1].name
  local n = ed.caret.para + 1

  table.insert(body, n, richtext.paragraph(richtext.new_box(style, 80), by_name, style))

  if not body[n + 1] then body[n + 1] = { style = style, runs = {} } end

  print(("writer: text box at paragraph %d"):format(n))
  ed:edited(body, { para = n, at = 1, row = 1, col = 1 }, "table")
end

--
-- **A shape put in** (Shape, W7b): 40 by 30 mm in the drawing's blue,
-- centred, after the caret's paragraph, the caret on it. The log says
-- where it is drawn, for a harness to look.
--
function insert_shape(kind)
  local body = {}
  for i, p in ipairs(doc.body) do body[i] = p end

  local style = by_name[writedoc.BODY] and writedoc.BODY or doc.styles[1].name
  local n = ed.caret.para + 1

  table.insert(body, n, richtext.paragraph(richtext.new_shape(kind, style), by_name, style))

  if not body[n + 1] then body[n + 1] = { style = style, runs = {} } end

  ed:edited(body, { para = n, at = 1 }, "shape")

  local here = pageset.locate(set, measure, ed.caret)
  local line = here.line
  local px, py = page_at(here.page)
  local sc = scale()
  local top = line.baseline_pt - line.ascent_pt + 2

  print(("writer: shape %s at paragraph %d, %dx%d px at %d,%d"):format(kind, n,
    math.floor(line.width_pt * sc + 0.5), math.floor((line.ascent_pt - 2) * sc + 0.5),
    px + math.floor((line.x_pt + set.pages[here.page].shift_pt) * sc + 0.5),
    py + math.floor(top * sc + 0.5)))
end

-- A paragraph's words for the speller: a footnote's character is no part of
-- the word before it, and spaces keep the places after it.
function asking.note.spelt(t)
  return (richtext.plain(t):gsub(richtext.NOTE, (" "):rep(#richtext.NOTE)))
end

-- A table of contents put in before the caret's paragraph, which is most
-- often the document's first heading, the caret on it.
function asking.contents.insert()
  local body = {}
  for i, p in ipairs(doc.body) do body[i] = p end

  local n = ed.caret.para

  table.insert(body, n, richtext.paragraph({ style = writedoc.BODY, contents = { levels = 3 } }, by_name,
                                           writedoc.BODY))
  ed:edited(body, { para = n, at = 1 }, "contents")

  -- And where the last entry is, for a harness to press.
  local marks = pageset.contents_marks(set)
  local last = marks[#marks] or { page = 1, x_pt = 0, y_pt = 0, h_pt = 0 }
  local px, py = page_at(last.page)

  print(("writer: contents at paragraph %d, %d entries, the last at %d,%d"):format(n, #marks,
    px + math.floor((last.x_pt + 10) * scale()), py + math.floor((last.y_pt + last.h_pt / 2) * scale())))
end

function asking.contents.set(levels)
  local n, body = ed.caret.para, {}
  for i, p in ipairs(doc.body) do body[i] = p end

  local raw = {}
  for k, v in pairs(body[n]) do raw[k] = v end
  raw.contents = { levels = levels }
  body[n] = richtext.paragraph(raw, by_name, raw.style)

  print(("writer: contents of %d levels, %d headings"):format(levels, #outline.listed(body, levels)))
  ed:edited(body, ed.caret, "format", true)
end

-- The heading an entry under a point of a page goes to.
function asking.contents.under(page, px, py)
  for _, c in ipairs(pageset.contents_marks(set)) do
    if c.page == page and px >= c.x_pt and px < c.x_pt + c.w_pt and py >= c.y_pt and py < c.y_pt + c.h_pt then
      return c.para
    end
  end
end

--
-- **A chart put in** (Chart, W7c): `kind`, over a year's seasons, after the
-- caret's paragraph, the caret on it. The log says where it is drawn.
--
local function insert_chart(kind)
  local body = {}
  for i, p in ipairs(doc.body) do body[i] = p end

  local style = by_name[writedoc.BODY] and writedoc.BODY or doc.styles[1].name
  local n = ed.caret.para + 1

  table.insert(body, n, richtext.paragraph(richtext.new_chart(kind, style), by_name, style))

  if not body[n + 1] then body[n + 1] = { style = style, runs = {} } end

  ed:edited(body, { para = n, at = 1 }, "chart")

  local here = pageset.locate(set, measure, ed.caret)
  local line = here.line
  local px, py = page_at(here.page)
  local sc = scale()

  print(("writer: chart %s at paragraph %d, %dx%d px at %d,%d"):format(kind, n,
    math.floor(line.width_pt * sc + 0.5), math.floor((line.ascent_pt - 2) * sc + 0.5),
    px + math.floor((line.x_pt + set.pages[here.page].shift_pt) * sc + 0.5),
    py + math.floor((line.baseline_pt - line.ascent_pt + 2) * sc + 0.5)))
end

-- **Edit data**: the chart's table shown above it, the caret in its first
-- number - or hidden again, the caret on the chart.
function toggle_data()
  local n = ed.caret.para
  local t = doc.body[n].table

  if data_open == n then
    data_open = nil
    ed.caret = { para = n, at = 1 }
  else
    data_open = n
    local r, c = math.min(2, #t.rows), math.min(2, t.columns)
    ed.caret = { para = n, row = r, col = c, at = #richtext.plain(t.rows[r][c]) + 1 }
  end

  ed.anchor = nil
  print(("writer: chart data %s"):format(data_open and "shown" or "hidden"))
  set = setting()
  version = version + 1
  follow()
  frame()
end

-- The kinds of chart, as a menu's items: the Chart tool's picker and the
-- dots' Insert submenu are the same list.
local function chart_items()
  local items = {}

  for i, k in ipairs(CHART_KINDS) do
    items[i] = { text = k[2], on_choose = function() insert_chart(k[1]) end }
  end

  return items
end

-- **Chart's picker** (`hig.md` 5): the kit's panel, under the tool.
local function chart_menu(t)
  win:open_picker(t, chart_items())
end

--
-- **A comment put in** (Comment, W7d): on the selection - or the word the
-- caret is in - a number of its own, its words typed into the panel's
-- field, which has the keyboard.
--
-- The words selected, or the one the caret is in: two places, or nil with
-- `else_say` in the header.
function asking.link.words(else_say)
  local a, b = ed:range()

  if not ed:selected() then
    local p = doc.body[ed.caret.para]
    local text = richtext.plain(ed.caret.row and p.table.rows[ed.caret.row][ed.caret.col] or p)
    local from, to = ed.caret.at, ed.caret.at

    while from > 1 and not text:sub(from - 1, from - 1):match("%s") do from = from - 1 end
    while to <= #text and not text:sub(to, to):match("%s") do to = to + 1 end

    a = { para = ed.caret.para, at = from, row = ed.caret.row, col = ed.caret.col }
    b = { para = ed.caret.para, at = to, row = ed.caret.row, col = ed.caret.col }
  end

  if a.para == b.para and a.at == b.at and a.row == b.row and a.col == b.col then
    said = else_say
    frame()
    return nil
  end

  return a, b
end

-- Control-K: the address of the words chosen, typed in the panel.
function asking.link.start()
  local there = not ed:selected() and richtext.link_at(doc.body, ed.caret)
  local a, b

  if there then a, b = there.a, there.b else a, b = asking.link.words("Select the words to link") end
  if not a then return end

  local was = there or richtext.link_at(doc.body, b)

  ed.anchor, ed.caret = a, b
  panel, part = "text", "style"
  version = version + 1

  asking.begin{
    key = "link", label = "Link", text = was and was.link, hint = "www.example.org",
    done = function(text)
      local address = richtext.link_address(text)
      if text:match("%S") and not address then return "That isn't a web or mail address" end
      asking.link.set(a, b, address or false)
    end,
  }
  print(("writer: linking %q"):format(richtext.text(doc.body, a, b)))
end

-- The words from `a` to `b` made a link to `address`, or plain with false.
function asking.link.set(a, b, address)
  asking.now, focus, ed.anchor = nil, nil, nil
  ed:edited(richtext.format(doc.body, a, b, { link = address }, by_name), b, "link")

  local x, y, h = caret_px()
  print(("writer: link on %q to %s, ending at %d,%d"):format(richtext.text(doc.body, a, b),
        address or "nothing", x or 0, y and y + h // 2 or 0))
end

function asking.link.open(address)
  print("writer: opening " .. address)

  local ok, why

  if address:lower():match("^mailto:") then
    ok, why = fs.send("/Running/wm", { type = "launch", program = "mail", wait = false })
  else
    ok, why = use("/Kosmos/Libraries/weblink.lua").open(address)
  end

  if not ok then
    said = "Couldn't open the link: " .. tostring(why)
    frame()
  end
end

-- The number of the section the caret is in, and all of them.
function asking.section.now()
  return writedoc.section_at(doc, ed.caret.para)
end

-- What the panel's controls stand by, so the log says where they are again.
function asking.section.key()
  local i, all = asking.section.now()
  return ("%d:%d:%d:%d:%s"):format(asking.section.view, i, #all, all[i].columns.count, tostring(all[i].own))
end

-- Section `i`, the caret's without one, with `fields` changed: the
-- document's own setup, or what a later one's first paragraph holds.
function asking.section.set(kind, fields, i)
  local at, all = asking.section.now()
  i = i or at

  if i == 1 then
    doc_edit(kind, fields)
  else
    local n, raw, p, body = all[i].para, {}, {}, {}

    for k, v in pairs(doc.body[n].section) do raw[k] = v end
    for k, v in pairs(fields) do raw[k] = v end
    for k, v in pairs(doc.body[n]) do p[k] = v end
    for k, q in ipairs(doc.body) do body[k] = q end

    p.section, body[n] = writedoc.section(raw), p
    doc_edit(kind, { body = body })
  end

  -- The text may have gone to another page.
  follow()
  frame()
  asking.section.say(i)
end

function asking.section.say(i)
  local all = writedoc.sections(doc)
  local c = all[i].columns

  print(("writer: section %d of %d, %d column%s, %d page%s"):format(i, #all, c.count, c.count == 1 and "" or "s",
                                                                  #set.pages, #set.pages == 1 and "" or "s"))
end

function asking.section.begins(new_page)
  asking.section.set("section", { new_page = new_page })

  local i, all = asking.section.now()

  if not new_page and all[i].new_page then
    said = "Another paper or other margins begin a new page"
    frame()
  end
end

-- **Section Break**: what is after the caret a section of its own, on a new
-- page and set as this one is, until the panel says otherwise.
function asking.section.insert()
  local i, all = asking.section.now()
  local caret = ed.caret
  local p = doc.body[caret.para]
  local body, place = {}, { para = caret.para, at = 1 }

  for k, q in ipairs(doc.body) do body[k] = q end

  if richtext.block(p) then
    place.para = caret.para + 1
    table.insert(body, place.para, { style = writedoc.BODY, runs = {} })
  elseif caret.at > 1 or caret.para == 1 or p.section then
    body, place = richtext.split(doc.body, caret, by_name)
  end

  local first = {}
  for k, v in pairs(body[place.para]) do first[k] = v end

  first.section = writedoc.section(all[i])
  first.section.new_page, first.section.header, first.section.footer = true, nil, nil
  body[place.para] = first

  panel, asking.section.view, asking.margin.now = "document", 1, nil
  ed:edited(body, place, "section")
  asking.section.say(i + 1)
end

-- `which`, "header" or "footer", with `fields` changed.
function asking.margin.set(which, fields, kind)
  local t = {}
  for k, v in pairs(doc[which]) do t[k] = v end
  for k, v in pairs(fields) do t[k] = v end

  doc_edit(kind or which, { [which] = t })
end

-- The header or the footer opened to be typed: a field for each place, on
-- the first page's own words when `first`, or on section `own`'s.
function asking.margin.begin(which, first, own)
  local words = own and writedoc.sections(doc)[own][which] or first and doc.first[which] or doc[which]
  local now = { which = which, first = first or false, section = own, edits = {}, at = "middle" }

  for _, slot in ipairs(asking.margin.words.SLOTS) do
    now.edits[slot] = pk.textfield{ text = words[slot] }
    now.edits[slot]:set_text(words[slot])
  end

  asking.margin.now, focus = now, "margin"
  frame()
  print(("writer: the %s opened%s"):format(which, first and ", the first page's" or ""))
end

function asking.margin.done()
  asking.margin.now, focus, ed.last_kind = nil, nil, nil
  frame()
end

-- What is in the field in hand, into the document: a step to undo for
-- each field's typing.
function asking.margin.keep()
  local now = asking.margin.now
  local text = now.edits[now.at].text
  local kind = ("header_text %s %s %s"):format(now.which, now.at, now.first and "first" or "")
  local own = now.section and writedoc.sections(doc)[now.section]
  local was = own and own[now.which] or now.first and doc.first[now.which] or doc[now.which]

  if text == was[now.at] or not utf8.len(text) then return end

  if own then
    asking.section.set(kind .. now.section, { [now.which] = { left = was.left, middle = was.middle, right = was.right,
                                                              [now.at] = text } }, now.section)
  elseif now.first then
    local first = { on = doc.first.on, header = doc.first.header, footer = doc.first.footer }

    first[now.which] = { left = was.left, middle = was.middle, right = was.right, [now.at] = text }
    doc_edit(kind, { first = first })
  else
    asking.margin.set(now.which, { [now.at] = text }, kind)
  end
end

function asking.margin.key(c)
  local now = asking.margin.now
  local k, mods = keys.parts(c)

  if c == 27 or c == 13 or c == 10 then
    asking.margin.done()
  elseif c == 9 or k == 9 then
    local i = inspector.index_of(asking.margin.words.SLOTS, now.at)
    now.at = asking.margin.words.SLOTS[(i - 1 + (mods & keys.SHIFT ~= 0 and 2 or 1)) % 3 + 1]
    frame()
  else
    now.edits[now.at]:key(c)
    asking.margin.keep()
    frame()
  end
end

function asking.margin.draw(s, x0, w0, y)
  local now = asking.margin.now

  s:text(x0, y, now.which == "header" and "Header" or "Footer", theme.text, nil, "title")
  y = y + gfx.height("title") + 14

  if doc.first.on and not now.section then
    local pages = { x = x0, y = y, w = w0, items = { { text = "Other pages" }, { text = "First page" } },
                    chosen = now.first and 2 or 1 }
    pk.segments(s, pages)
    ins:control("which_pages", pages, function(cx, cy)
      local i = pk.segment_at(pages, cx, cy)
      if i then asking.margin.begin(now.which, i == 2) end
    end)
    y = y + pages.h + 16
  end

  for i, slot in ipairs(asking.margin.words.SLOTS) do
    local f = now.edits[slot]

    pk.label(s, x0, y, ({ "Left", "Middle", "Right" })[i])
    f.x, f.y, f.w, f.h = x0, y + 18, w0, 30
    f:draw(s, focus == "margin" and now.at == slot)
    ins:control("margin_words_" .. slot, f, function(cx, cy)
      now.at, focus = slot, "margin"
      f:press(cx, cy)
    end)

    y = y + 60
  end

  local put = { x = x0, y = y, text = "Insert", chevron = true }
  pk.button(s, put)
  ins:control("margin_insert", put, function()
    focus = "margin"
    ins:open_menu("insert", put.x, put.y + put.h + 4, 200,
                  { "Page Number", "Page 1 of 9", "Date", "Document\u{2019}s Name" }, nil, function(i)
      now.edits[now.at]:insert(({ "{page}", asking.margin.words.counted(doc.language), "{date}", "{title}" })[i])
      asking.margin.keep()
      frame()
    end)
  end)

  local done = { x = 0, y = y, text = "Done" }
  done.w = pk.button_width(done.text)
  done.x = x0 + w0 - done.w
  pk.button(s, done)
  ins:control("margin_done", done, function() asking.margin.done() end)
end

function asking.begin(t)
  t.edit = pk.textfield{ text = t.text or "", hint = t.hint }
  t.edit:set_text(t.text or "", true)
  asking.now, focus = t, "ask"
  frame()
end

function asking.drop()
  asking.now, focus = nil, nil
  frame()
end

function asking.done()
  local why = asking.now.done(asking.now.edit.text)

  if why then
    said, focus = why, "ask"
    frame()
  elseif asking.now then
    asking.drop()
  end
end

function asking.press(x, y)
  focus = "ask"
  asking.now.edit:press(x, y)
end

function asking.key(c)
  if c == 27 then
    asking.drop()
  elseif c == 13 or c == 10 or c == 9 then
    asking.done()
  else
    asking.now.edit:key(c)
    frame()
  end
end

-- The look and the layout at the caret, as a style's fields. A break before
-- a paragraph, a link's look and a character style's are never a
-- paragraph style's.
function asking.style.fields()
  local look, layout, name, own = ed:look()
  local fields = {}

  for k, v in pairs(look) do fields[k] = v end
  for k, v in pairs(layout) do fields[k] = v end

  fields.page_break_before = nil

  if richtext.link_at(doc.body, ed.caret) then
    for k in pairs(richtext.LINK_LOOK) do fields[k] = nil end
  end

  local worn = own.char_style and by_name[richtext.BY_CHAR][own.char_style]

  for _, k in ipairs(worn and richtext.CHAR_KEYS or {}) do
    if worn[k] ~= nil and own[k] == nil then fields[k] = nil end
  end

  return fields, name
end

-- Whether the words chosen look otherwise than their style.
function asking.style.differs()
  local fields, name = asking.style.fields()

  for k, v in pairs(fields) do
    if by_name[name] and by_name[name][k] ~= v then return true end
  end

  return false
end

-- A style other parts of Write look for by name keeps it.
function asking.style.fixed(name)
  if name == writedoc.BODY or outline.level(name) then return name end
end

function asking.style.set(styles, body, what, chars)
  chars = chars or doc.char_styles
  writedoc.by_name({ styles = styles, char_styles = chars }, by_name)

  asking.now, focus = nil, nil
  ed:edited(body, ed.caret, "style", true, { styles = styles, char_styles = chars })
  print("writer: style " .. what)
end

function asking.style.update()
  local fields, name = asking.style.fields()
  local styles, body = asking.style.book.update(doc.styles, doc.body, name, fields, doc.char_styles)

  asking.style.set(styles, body, ("%q updated"):format(name))
end

function asking.style.new()
  asking.begin{
    key = "style_name", label = "New style's name", hint = "Name",
    done = function(text)
      local fields, name = asking.style.fields()
      local styles, body = asking.style.book.add(doc.styles, doc.body, text, name, fields)
      if not styles then return body end

      local new = asking.style.book.good_name(doc.styles, text)
      local named = writedoc.by_name({ styles = styles, char_styles = doc.char_styles })

      local a, b = ed:range()
      asking.style.set(styles, richtext.restyle(body, a, b, new, named), ("%q added"):format(new))
    end,
  }
end

function asking.style.rename()
  local _, _, name = ed:look()

  asking.begin{
    key = "style_name", label = "Rename " .. name, text = name, hint = "Name",
    done = function(text)
      if text == name then return nil end

      local styles, body = asking.style.book.rename(doc.styles, doc.body, name, text, doc.char_styles)
      if not styles then return body end

      asking.style.set(styles, body, ("%q renamed"):format(name))
    end,
  }
end

function asking.style.delete()
  local _, _, name = ed:look()
  local styles, body = asking.style.book.delete(doc.styles, doc.body, name, writedoc.BODY,
                                                doc.char_styles)

  if styles then asking.style.set(styles, body, ("%q deleted"):format(name)) end
end

-- The character styles for the panel's list: `names`, the one worn at the
-- caret, `choose` to wear another or none, and `acts` on the styles
-- themselves, each `{ words, does }`.
function asking.words.choices(own)
  local names, worn = {}, own.char_style or nil
  local acts, mine = {}, {}

  for i, s in ipairs(doc.char_styles) do names[i] = s.name end

  for _, k in ipairs(richtext.CHAR_KEYS) do mine[k] = own[k] end

  -- Only for words chosen, whose look is what a style is made from.
  if ed:selected() and not ed.caret.row then
    if worn and next(mine) then
      acts[#acts + 1] = { "Update " .. worn, function() asking.words.update(worn, mine) end }
    end

    if next(mine) then
      acts[#acts + 1] = { "New Style\u{2026}", function() asking.words.new(worn, mine) end }
    end
  end

  if worn then
    acts[#acts + 1] = { "Rename " .. worn .. "\u{2026}", function() asking.words.rename(worn) end }
    acts[#acts + 1] = { "Delete " .. worn, function() asking.words.delete(worn) end }
  end

  return { names = names, worn = worn, acts = acts,
           choose = function(style_name) ed:format({ char_style = style_name or false }) end }
end

function asking.words.update(name, fields)
  local chars, body = asking.style.book.char_update(doc.styles, doc.char_styles, doc.body, name, fields)

  asking.style.set(doc.styles, body, ("of characters %q updated"):format(name), chars)
end

-- What the words wear already goes into the new one with what is their own.
function asking.words.new(worn, own)
  local fields = {}
  for _, t in ipairs({ worn and by_name[richtext.BY_CHAR][worn] or {}, own }) do
    for k, v in pairs(t) do fields[k] = v end
  end

  asking.begin{
    key = "style_name", label = "New character style's name", hint = "Name",
    done = function(text)
      local book = asking.style.book
      local new = book.good_name(doc.char_styles, text)
      local chars, body = book.char_add(doc.styles, doc.char_styles, doc.body, text, fields)
      if not chars then return body end

      local a, b = ed:range()
      local named = writedoc.by_name({ styles = doc.styles, char_styles = chars })

      asking.style.set(doc.styles, richtext.format(body, a, b, { char_style = new }, named),
                       ("of characters %q added"):format(new), chars)
    end,
  }
end

function asking.words.rename(name)
  asking.begin{
    key = "style_name", label = "Rename " .. name, text = name, hint = "Name",
    done = function(text)
      if text == name then return nil end

      local chars, body = asking.style.book.char_rename(doc.styles, doc.char_styles, doc.body, name, text)
      if not chars then return body end

      asking.style.set(doc.styles, body, ("of characters %q renamed"):format(name), chars)
    end,
  }
end

function asking.words.delete(name)
  local chars, body = asking.style.book.char_delete(doc.styles, doc.char_styles, doc.body, name)

  asking.style.set(doc.styles, body, ("of characters %q deleted"):format(name), chars)
end

-- The link under a point of a page, for a press with Control.
function asking.link.under(page, px, py)
  for _, l in ipairs(pageset.link_marks(set, measure, doc.body)) do
    for _, r in ipairs(l.rects) do
      if r.page == page and px >= r.x_pt and px < r.x_pt + r.w_pt
         and py >= r.y_pt and py < r.y_pt + r.h_pt then
        return l.link
      end
    end
  end
end

local function insert_comment()
  local a, b = asking.link.words("Select the words a comment is about")

  if not a then return end

  local id = 0
  local list = {}

  for i, c in ipairs(doc.comments) do
    list[i] = c
    id = math.max(id, c.id)
  end

  -- A number no run is under: the largest kept, and any the body has.
  for _, range_ in ipairs(richtext.comment_ranges(doc.body)) do id = math.max(id, range_.id) end

  id = id + 1
  list[#list + 1] = { id = id, text = "" }

  local body = richtext.format(doc.body, a, b, { comment = id }, by_name)

  panel, focus = "text", "comment"
  ed:edited(body, ed.caret, "comment", true, { comments = list })
  print(("writer: comment %d on %q"):format(id, richtext.text(doc.body, a, b)))
end

-- A footnote put in after the caret, or after what is selected, and its
-- words' field with the keyboard.
function asking.note.insert()
  local at = ed.caret
  if ed.anchor and richtext.before(at, ed.anchor) then at = ed.anchor end
  if richtext.solid(doc.body[at.para]) then return end

  local body, place = richtext.insert_note(doc.body, at)

  panel, focus = "text", "note"
  ed:edited(body, place, "note")
  print(("writer: footnote %d of %d"):format(select(2, richtext.note_at(body, place)), #richtext.notes(body)))
end

function asking.note.delete()
  local note = richtext.note_at(doc.body, ed.caret)

  focus = nil
  if note then ed:edited(richtext.delete(doc.body, note.a, note.b), note.a, "note") end
end

-- One key in the field with a footnote's words.
function asking.note.key(c)
  local note, n = richtext.note_at(doc.body, ed.caret)
  local words = note and asking.typed(note.text, c)

  if not words then
    focus = nil
    ed.last_kind = nil
    frame()

    -- And where its words are, for a harness to press.
    for i, page in ipairs(set.pages) do
      for _, line in ipairs(page.notes) do
        if line.number == n then
          local px, py = page_at(i)
          print(("writer: footnote %d says %q, on page %d at %d,%d"):format(n, note.text, i,
            px + math.floor((line.x_pt + 20) * scale()), py + math.floor(line.baseline_pt * scale()) - 3))
          return
        end
      end
    end
  elseif words ~= note.text and utf8.len(words) then
    ed:edited(richtext.format(doc.body, note.a, note.b, { note = words }, by_name), ed.caret, "note_text", true)
  end
end

-- The caret to a footnote whose words were pressed at the foot of a page,
-- and the keyboard to them.
function asking.note.go(n)
  ed:move(richtext.notes(doc.body)[n].b)
  panel, focus = "text", "note"
  frame()
end

-- `words` after a key in a field of one line: nil when the key leaves it.
function asking.typed(words, c)
  if c == 13 or c == 10 or c == 27 or c == 9 then return nil end

  if c == 8 or c == 127 then
    -- The last character, whatever it is in bytes.
    return #words > 0 and words:sub(1, utf8.offset(words, 0, #words) - 1) or words
  end

  return keys.printable(c) and words .. keys.text(c) or words
end

-- A comment taken away: its mark off the words, its words left behind.
function uncomment(id)
  local list = {}
  for _, c in ipairs(doc.comments) do
    if c.id ~= id then list[#list + 1] = c end
  end

  focus = nil
  print(("writer: comment %d deleted"):format(id))
  ed:edited(richtext.uncomment(doc.body, id), ed.caret, "comment", true, { comments = list })
end

-- The kinds of shape, as a menu's items, for the tool and the dots alike.
local function shape_items()
  local items = {}

  for i, k in ipairs(SHAPE_KINDS) do
    items[i] = { text = k[2], on_choose = function() insert_shape(k[1]) end }
  end

  return items
end

-- **Shape's picker**, the kit's panel under the tool.
local function shape_menu(t)
  win:open_picker(t, shape_items())
end

-- The caret's table with rows, columns or its header changed; the caret
-- kept in the table.
function reshape(fields)
  local n = ed.caret.para
  local body = richtext.reshape(doc.body, n, fields, by_name)
  local t = body[n].table
  local place = { para = n, at = 1 }

  if ed.caret.row then
    local r, c = math.min(ed.caret.row, #t.rows), math.min(ed.caret.col, t.columns)
    place = { para = n, row = r, col = c,
              at = math.min(ed.caret.at, #richtext.plain(t.rows[r][c]) + 1) }
  end

  if t.chart then
    print(("writer: chart %s %g mm, %d categories, %d series"):format(t.chart.kind,
      t.chart.height_mm, #t.rows - 1, t.columns - 1))
  elseif t.box then
    print(("writer: text box %g mm, %s, %s"):format(t.box.width_mm,
      t.box.border and "bordered" or "no border", t.box.fill or "no fill"))
  else
    print(("writer: table %d by %d"):format(#t.rows, t.columns))
  end

  ed:edited(body, place, "table")
end

-- The caret's table taken out, the caret where it stood.
function delete_table()
  local n = ed.caret.para
  local t = doc.body[n].table
  local what = t.chart and "chart" or t.box and "text box" or "table"
  local body = {}
  for i, p in ipairs(doc.body) do body[i] = p end

  table.remove(body, n)

  if #body == 0 then body[1] = { style = writedoc.BODY, runs = {} } end

  local place = body[n] and richtext.enter(body, n, true) or richtext.enter(body, n - 1, false)

  print(("writer: %s deleted"):format(what))
  ed:edited(body, place, "table")
end

local choose_picture

-- **Picture**: the system's Open panel at Photos, any picture chosen.
function choose_picture()
  local start = fs.getattr("/Home/Photos") and "/Home/Photos" or "/Home"
  local picked = use("/Kosmos/Libraries/panel.lua").open{
    start = start, title = "Choose a picture",
    filter = function(n) return use("/Kosmos/Libraries/pictures.lua").decoder(n) ~= nil end,
    on_choose = function(chosen) insert_picture(chosen) end,
  }

  if picked then picked:run() end

  frame()
end

local TOOL_ACTS

--
-- **Check Spelling as You Type**, on or off: Write's setting, kept in its
-- settings (`prefs.lua`) as `check_spelling`, there only while it is off.
-- Turned on, the document is checked again from the start, with the
-- person's words as they are now.
--
function spell_switch(on)
  spell.on = on
  spell.open, spell.hiding = nil, false

  if on then
    store:set("check_spelling", nil)
    spell.lang = nil
  else
    store:set("check_spelling", false)
  end

  print(("writer: spelling as you type %s"):format(on and "on" or "off"))
  version = version + 1
  frame()
end

--
-- **The dots** (`hig.md` 4, and Write's drawing in `hig.html`): every
-- command Write has, the tools in the header among them. New, Open and
-- Save as tiles; the document's commands, Insert's, and View's - the zoom
-- stepped in place, the thumbnails, spelling and the panel ticked - in
-- groups; and Shortcuts at the foot, as Write has no settings window and
-- no pages of help.
--
-- The sidebar opened on "pages" or "outline", or closed when that is open.
local function show_side(kind)
  if side.shown == kind then kind = nil end

  side:show(kind)
  version = version + 1
  frame()

  local x, y = side:row_at(1)
  print(("writer: sidebar %s, its first row at %d,%d"):format(kind or "hidden", x, y))
end

-- The document's headings, found again when its text is another.
local headings = { body = nil, list = {} }

local function outline_now()
  if headings.body ~= doc.body then
    headings.body, headings.list = doc.body, outline.of(doc.body)
  end

  return headings.list, outline.at(headings.list, ed.caret.para)
end

function asking.contents.go(para)
  ed:move({ para = para, at = 1 })
  local _, dy = desk_area()
  local _, cy = caret_px()
  desk:scroll_by(cy - dy - GAP)
  frame()
  print(("writer: gone to paragraph %d, page %d"):format(para, caret_page()))
end

side = pageside.new{
  ui = ui, pk = pk, desk = desk,
  headings = outline_now,
  choose = show_side,
  draw = function() frame() end,

  -- A heading pressed: the caret before its first word, and it at the top
  -- of the desk.
  go = function(i)
    local para = outline_now()[i].para

    asking.contents.go(para)
    print(("writer: at heading %d, paragraph %d"):format(i, para))
  end,

  -- A section dragged, the caret going with its paragraph.
  move = function(i, before)
    local list = outline_now()
    local body, place = outline.move(doc.body, list, i, before)

    if not body then return end

    local c = ed.caret
    ed:edited(body, { para = place(c.para), row = c.row, col = c.col, at = c.at }, "section")
    print(("writer: section %q moved to paragraph %d"):format(list[i].text, place(list[i].para)))
  end,
}

local function dots_items()
  local recent_items = {}

  for _, e in ipairs(recent) do
    if e.path ~= path then
      local p = e.path

      recent_items[#recent_items + 1] = {
        text = ui.fitted(p:match("([^/]+)$") or p, 220, "ui"), line = "document",
        on_choose = function() open_recent(p) end,
      }
    end
  end

  if #recent_items == 0 then
    recent_items[1] = { text = "No Recent Documents", disabled = true }
  end

  local function act(key) return function() TOOL_ACTS[key]() end end

  return {
    { tile = true, text = "New", line = "new",
      on_choose = function()
        fs.send("/Running/wm", { type = "launch", program = "writer", wait = false })
      end },
    { tile = true, text = "Open\u{2026}", line = "open", on_choose = function() open_other() end },
    { tile = true, text = "Save", line = "save", on_choose = function() save() end },

    { heading = true, text = "Document" },
    { text = "Open Recent", line = "recent", submenu = recent_items },
    { text = "Save As\u{2026}", line = "save", on_choose = function() save_as() end },
    { text = "New from Template\u{2026}", line = "page",
      on_choose = function() new_from_template() end },
    { text = "Export", line = "export", submenu = {
        { text = "PDF\u{2026}", line = "document", hint = "Ctrl-E",
          on_choose = function() export() end },
        { text = "Word Document\u{2026}", line = "document",
          on_choose = function() export_docx() end },
        { text = "Web Page\u{2026}", line = "document", on_choose = function() asking.export("html") end },
        { text = "Markdown\u{2026}", line = "document", on_choose = function() asking.export("md") end },
        { text = "Plain Text\u{2026}", line = "document", on_choose = function() asking.export("txt") end },
      } },

    { heading = true, text = "Insert" },
    { text = "Page Break", line = "new", on_choose = act("addpage") },
    { text = "Section Break", line = "page", on_choose = function() asking.section.insert() end },
    { text = "Footnote", line = "text", on_choose = function() asking.note.insert() end },
    { text = "Table of Contents", line = "outline",
      on_choose = function() asking.contents.insert() end },
    { text = "Table", line = "table", on_choose = act("table") },
    { text = "Chart", line = "chart", submenu = chart_items() },
    { text = "Text Box", line = "textbox", on_choose = act("textbox") },
    { text = "Shape", line = "shape", submenu = shape_items() },
    { text = "Picture\u{2026}", line = "pictures", on_choose = act("media") },
    { text = "Link\u{2026}", line = "link", hint = "Ctrl-K",
      on_choose = function() asking.link.start() end },
    { text = "Comment", line = "comment", on_choose = act("comment") },

    { heading = true, text = "View" },
    { text = "Zoom", line = "zoom",
      value = function() return desk:percent() .. "%" end,
      less = function() zoom_to(math.max(1, desk.zoom - 1)) end,
      more = function() zoom_to(math.min(#ZOOMS, desk.zoom + 1)) end },
    { text = "Page Thumbnails", line = "sidebar", mark = side.shown == "pages",
      on_choose = function() show_side("pages") end },
    { text = "Outline", line = "outline", mark = side.shown == "outline",
      on_choose = function() show_side("outline") end },
    { text = "Check Spelling as You Type", line = "keyboard", mark = spell.on and true or false,
      on_choose = function() spell_switch(not spell.on) end },
    { text = "Format Panel", line = "format", mark = panel ~= nil,
      on_choose = act("format") },

    { foot = "right", text = "Shortcuts", line = "keyboard",
      on_choose = function()
        fs.send("/Running/wm", { type = "launch", program = "shortcuts", wait = false })
      end },
  }
end

TOOL_ACTS = {
  table = function() insert_table() end,
  textbox = function() insert_box() end,
  shape = function(t) shape_menu(t) end,
  chart = function(t) chart_menu(t) end,
  comment = function() insert_comment() end,
  media = function() choose_picture() end,
  dots = function(t) win:open_app_menu(t, dots_items()) frame() end,
  --
  -- **Format**: the panel at the right, shown and hidden; its tabs say
  -- whether it is the text's or the document's.
  --
  format = function()
    if panel then
      shown_panel, panel = panel, nil
    else
      panel = shown_panel or "text"
    end

    version = version + 1
    frame()
  end,
  --
  -- **Page Break**: a paragraph after the caret's that begins a page of its
  -- own, the caret in it - Pages' blank page, made of a page break.
  --
  addpage = function()
    local p = doc.body[ed.caret.para]

    if richtext.block(p) then
      local body = {}
      for j, q in ipairs(doc.body) do body[j] = q end
      table.insert(body, ed.caret.para + 1, { style = writedoc.BODY, runs = {}, page_break_before = true })
      ed:edited(body, { para = ed.caret.para + 1, at = 1 }, "page")
      return
    end

    local at_end = { para = ed.caret.para, at = #richtext.plain(p) + 1 }
    local body, place = richtext.split(doc.body, at_end, by_name)

    body = richtext.arrange(body, place, place, { page_break_before = true }, by_name)
    ed:edited(body, place, "page")
  end,
}

--------------------------------------------------------------------------
-- What a person does.
--------------------------------------------------------------------------

local sink = ui.view{ x = 0, y = 0, w = W, h = H }
sink.focusable = true
win.pastes = "text picture files"

-- **Tab is the page's**: a tab in the text, the next cell in a table. A
-- window keeps Tab for moving between its controls unless a view says it
-- takes it (`ui.lua`), and Control-Tab still does that here.
sink.takes_tab = true

function sink:wheel(n, x)
  if side.shown and x and x < pageside.W then
    side:wheel(n)
    return true
  end

  desk:scroll_by(-n * 3 * 40)
  frame()
  return true
end

-- The last press on the pages, `{ x, y, at, n }`, for the second and the
-- third: anything else pressed between, or a key, and the next is a first.
local last_press = nil

--
-- **A key**: a list's Escape while one is open; the find bar's field
-- while it has the keyboard; Control-F and Control-Shift-F, the find bar
-- opened; the comment's or the header's words while a field has the
-- keyboard; Page Up and Down, which scroll; Control-S and Control-E; and
-- anything else is the text's (`textedit`).
--
function sink:key(c)
  local k, mods = keys.parts(c)

  last_press = nil

  if ins.menu then
    if c == 27 then ins.menu = nil frame() return true end
    return true
  end

  -- Control-F, find; Control-Shift-F and Control-Shift-H, with Replace -
  -- from the bar's own field too, to add Replace to it.
  if c == 6 then
    open_find(false)
    return true
  elseif (k == 102 or k == 104 or k == 70 or k == 72) and mods == (keys.CTRL | keys.SHIFT) then
    open_find(true)
    return true
  elseif c == 27 and find and not focus then
    close_find()
    return true
  end

  if find and (focus == "find" or focus == "replace") then return find_key(c) end

  if focus == "ask" and asking.now then
    asking.key(c)
    return true
  end

  -- **The comment's words**, typed into its field.
  if focus == "comment" then
    local id = richtext.comment_at(doc.body, ed.caret)
    local list, words = {}, nil

    for i, cm in ipairs(doc.comments) do
      list[i] = { id = cm.id, text = cm.text }
      if cm.id == id then words = list[i] end
    end

    local typed = words and asking.typed(words.text, c)

    if not typed then
      focus = nil
      ed.last_kind = nil

      if words then print(("writer: comment %d says %q"):format(id, words.text)) end

      frame()
      return true
    end

    if typed == words.text then return true end

    words.text = typed
    if utf8.len(words.text) then doc_edit("comment_text", { comments = list }) end

    return true
  end

  if focus == "note" then
    asking.note.key(c)
    return true
  end

  if focus == "margin" and asking.margin.now then
    asking.margin.key(c)
    return true
  end

  if k == keys.PAGEUP or k == keys.PAGEDOWN then
    local _, _, _, dh = desk_area()
    desk:scroll_by((k == keys.PAGEUP and -1 or 1) * (dh - 40))
    frame()
    return true
  elseif c == 19 then                                    -- Control-S
    save()
    return true
  elseif c == 5 then                                     -- Control-E
    export()
    return true
  elseif c == 11 then                                    -- Control-K
    asking.link.start()
    return true
  end

  return ed:key(c)
end

-- A copied picture put in: the picture files copied, as they are, or the
-- picture itself as a PNG. False when the clipboard has neither, or text.
function sink:paste_picture()
  local wmproto = use("/Kosmos/Libraries/wmproto.lua")

  if not wmproto.only_picture() and not (wmproto.clip_kinds() or { kinds = "" }).kinds:find("files") then
    return false
  end

  local put = false

  for path in tostring(wmproto.paste_into("files") or ""):gmatch("[^\n]+") do
    if use("/Kosmos/Libraries/pictures.lua").decoder(path) then
      insert_picture(path)
      put = true
    end
  end

  if put then return true end

  local got = wmproto.only_picture() and wmproto.paste_into("picture")

  if not got then return false end

  win:soon(function()
    local png, why = wmproto.picture_png(got)

    if png then
      insert_picture("Pasted Picture.png", png)
    else
      said = "Couldn't paste the picture: " .. why
      frame()
    end
  end)

  return true
end

-- A field with the keyboard is what is cut, copied and pasted in. A
-- comment's and the find bar's are typed into, a paste's first line.
function sink:edit(kind)
  if focus == "ask" then
    asking.now.edit:edit(kind)
    frame()
    return true
  elseif focus == "margin" then
    asking.margin.now.edits[asking.margin.now.at]:edit(kind)
    asking.margin.keep()
    frame()
    return true
  elseif focus then
    if kind == "paste" then
      local text = tostring(use("/Kosmos/Libraries/wmproto.lua").paste() or ""):match("[^\r\n]*")

      for _, c in utf8.codes(utf8.len(text) and text:sub(1, 200) or "") do self:key(c) end
    end

    return true
  end

  if kind == "paste" and self:paste_picture() then return true end

  return ed:edit(kind)
end

-- Every checked paragraph's marks said again, where they changed: after a
-- word is ignored or added, which takes its waves away everywhere.
local function spell_resay()
  for n, p in ipairs(doc.body) do
    local entry = spell.marks:get(p)
    if entry then say_marks(n, nil, nil, entry.text, entry.spans) end
  end
end

--
-- **The right button on a misspelled word** (`docs/office.md` O3): up to
-- six suggestions, nearest first - one chosen replaces the word, one step
-- to undo - then Ignore, for as long as Write runs, and Add to Dictionary,
-- the person's own words for every application. The list is Write's own,
-- as its other lists are (`inspector`'s `open_menu`), said in the log with
-- where it stands. Anywhere else the right button does nothing yet.
--
function sink:on_context(x, y)
  if ins.menu then
    ins.menu = nil
    frame()
  end

  local s = speller()

  if not s then return false end

  local dx, dy, dw = desk_area()

  if x < dx or x >= dx + dw or y < dy then return false end

  local page, px, py = desk:point(x, y)
  local place = page and pageset.hit(set, measure, page, px, py)

  if not place then return false end

  local t = text_of(place.para, place.row, place.col)
  local spans, text = check_text(t, place.para, place.row, place.col)
  local found = nil

  for _, sp in ipairs(spans or {}) do
    if place.at >= sp.at and place.at <= sp.at + sp.len then found = sp break end
  end

  if not found then return false end

  last_press = nil

  local word = text:sub(found.at, found.at + found.len - 1)
  local offers = s:suggest(word, 6) or {}
  local labels = {}

  for i, w in ipairs(offers) do labels[i] = w end

  if #offers == 0 then labels[1] = "No Suggestions" end

  local n = #labels

  labels[n + 1] = "Ignore"
  labels[n + 2] = "Add to Dictionary"

  print(("writer: spelling offers for %q: %s"):format(word, table.concat(labels, " | ")))

  local from = { para = place.para, at = found.at, row = place.row, col = place.col }
  local to = { para = place.para, at = found.at + found.len, row = place.row, col = place.col }

  ins:open_menu("spelling", x, y, 240, labels, nil, function(i)
    if i <= #offers then
      print(("writer: spelling replaced %q with %q"):format(word, offers[i]))
      ed:replace({ from = from, to = to }, offers[i])
    elseif i == n + 1 then
      s:ignore(word)
      spell.marks:forget(s)
      print(("writer: spelling ignores %q"):format(word))
      spell_resay()
      version = version + 1
      frame()
    elseif i == n + 2 then
      -- Taken at once, here; written to the person's words on the
      -- window's worker, so the click never waits on the disk.
      s:accept(word)
      spell.marks:forget(s)
      print(("writer: spelling added %q"):format(word))
      spell_resay()
      version = version + 1
      frame()
      win:ask_with("/Kosmos/Libraries/spelling.lua", "keep", word, function(ok, why)
        print(("writer: spelling kept %q in the person's words: %s"):format(word,
              ok and "yes" or tostring(why)))
      end)
    else
      frame()
    end
  end)

  return true
end

local pressed = false

function sink:mouse(action, x, y, mods)
  if action == "release" then
    pressed = false
    side:release()
    if asking.now then asking.now.edit:release() end
    if asking.margin.now then asking.margin.now.edits[asking.margin.now.at]:release() end
    return true
  end

  if action == "move" and not pressed then
    side:drag(x, y)
    if asking.now and asking.now.edit:drag(x, y) then frame() end

    local m = asking.margin.now
    if m and m.edits[m.at]:drag(x, y) then frame() end
  end

  if action ~= "press" and not (action == "move" and pressed) then
    return true
  end

  -- A press counts after one on the pages only when nothing came between.
  local before = last_press

  if action == "press" then last_press = nil end

  if action == "press" and ins.menu then
    ins:pick(x, y)
    return true
  end

  if action == "press" and find and y >= tools_bottom() and y < work_top() then
    find_press(x, y)
    return true
  end

  if action == "press" and focus and not (panel and x >= W - PANEL_W) then
    focus, asking.now = nil, nil
    ed.last_kind = nil
  end

  if action == "press" and side.shown and x < pageside.W and y >= work_top() then
    side:press(x, y)
    return true
  end

  -- **The header**: a tool, the dots among them - or the band, which moves
  -- the window where Write draws the header itself.
  if action == "press" and y < tools_bottom() then
    local t = pk.header_tool_at(TOOLS, x, y)

    if t then
      local act = TOOL_ACTS[t.key]
      if act then act(t) end
    elseif y < head_h() then
      win:take_hold(x, y)
    end

    return true
  end

  if action == "press" and panel and x >= W - PANEL_W then
    focus = nil

    local took = ins:press(x, y)
    if focus ~= "ask" then asking.now = nil end
    if panel ~= "document" then asking.margin.now = nil end
    if took then frame() end

    return true
  end

  local dx, _, dw = desk_area()

  if x >= dx + dw then return true end

  local page, px, py = desk:point(x, y)
  local place = page and pageset.hit(set, measure, page, px, py)
  local foot = page and action == "press" and pageset.note_under(set, page, px, py)

  if foot then
    asking.note.go(foot)
    return true
  end

  if place and action == "press" and (mods or 0) & keys.CTRL ~= 0 then
    local link = asking.link.under(page, px, py)

    if link then
      asking.link.open(link)
      return true
    end

    local para = asking.contents.under(page, px, py)

    if para then
      asking.contents.go(para)
      return true
    end
  end

  if place then
    if action == "press" then
      -- **The second press in a row is the word, the third the paragraph**,
      -- at the kit's double-click speed and within a few pixels.
      local now = sys.ticks()
      local n = 1
      local last = before

      if last and now - last.at <= ui.double_click_ticks()
         and math.abs(x - last.x) <= 4 and math.abs(y - last.y) <= 4 then
        n = last.n % 3 + 1
      end

      last_press = { x = x, y = y, at = now, n = n }
      pressed = true

      if ed:press(place, n) then version = version + 1 end
      if spell_left() then version = version + 1 end

      if n >= 2 then
        print(("writer: pressed %d times, %q chosen"):format(n,
              richtext.text(doc.body, ed.anchor, ed.caret)))
      end

      frame()
    elseif not (last_press and last_press.n >= 2
                and math.abs(x - last_press.x) <= 4 and math.abs(y - last_press.y) <= 4) then
      -- A word or a paragraph chosen stays chosen until the pointer
      -- really moves.
      ed:drag(place)
      version = version + 1
      frame()
    end
  end

  return true
end

--
-- **A new size** (Diego, 5 October 2026: "I need to be able to resizse the
-- window like we do with the browsser"): the kit has already given the
-- window buffers that size (6zz e), and everything here reads `W` and `H`
-- when it draws, so taking the size is the whole of it - the three placed
-- again, the scroll held inside the new desk, and a frame now, since the
-- kit's own repaint after a resize is one this window does not draw.
--
win.on_resize = function(_, w, h)
  W, H = w, h
  sink.w, sink.h = w, h
  lights_said = nil
  ins.menu = nil
  desk:refit()
  frame()

  -- Said with how far in from the right edge the dots now end, which is
  -- laid out from `W`: a window that took the size and drew at the old one
  -- would say a different distance from the one it opened with.
  local dots = TOOLS.dots or {}

  print(("writer: resized to %dx%d, the dots ending %d in from the right"):format(
        W, H, W - (dots.x or 0) - (dots.w or 0)))
end

function sink:tick()
  if ed.dirty and edits ~= kept_edits
     and sys.ticks() - last_edit >= KEEP_QUIET_S * counter_hz then
    keep_now()
  end
end

win:add(sink)
frame()
report()

for _, t in ipairs({ TOOLS.dots, table.unpack(TOOLS) }) do
  if t.key and t.x then
    print(("writer: tool %s at %d,%d %dx%d"):format(t.key, t.x, t.y, t.w, t.h))
  end
end

shape = ("%d:%s:%s:%s"):format(#set.pages, set.pages[1].width_pt, set.pages[1].height_pt,
                               tostring(set.facing))

offer_kept()

win:run()

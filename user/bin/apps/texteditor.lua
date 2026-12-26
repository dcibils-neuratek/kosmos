-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: pastes text
-- kosmos: icon texteditor
-- kosmos: name Text Editor
-- kosmos: section Work
-- kosmos: about Documents in plain text or Markdown
-- kosmos: opens txt md conf log
-- kosmos: words notes write
--
-- **Text Editor**: documents, in plain text or Markdown (`roadmap.md` 6zs,
-- drawn first as `docs/texteditor.html`).
--
--   wm texteditor                            a new document
--   wm texteditor:/Home/Documents/notes.md   one that exists
--
-- It was Editor, which edited Lua and ran it; the IDE does both properly
-- now (6n), so this is for letters, notes and lists, and wears the icon it
-- always had - BeOS's StyledEdit, whose job this is. A `.lua` opens in the
-- IDE.
--
-- **The page is `/Kosmos/Libraries/docview.lua`**: the text in the look's
-- text face, wrapped to a column about seventy characters wide in the
-- middle of the window, with a caret between characters. A document can
-- ask for the mono face instead, and keeps that on itself, as an attribute.
--
-- **Markdown is styled as it is written** (step 2, `mdstyle.lua`): headings
-- larger, bold bold, code in the mono face, a checklist's boxes that tick -
-- and its marks kept, faint, the ones that start a line hanging in the
-- margin. Plain text is nothing but its words. A document's format follows
-- its name: `.md` is Markdown and anything else is text, and `Text |
-- Markdown` switches it.
--
-- **One window per document**, as StyledEdit had. Open in a window that
-- holds an untouched new document fills it; anywhere else it opens another.

local ui       = use("/Kosmos/Libraries/ui.lua")
local panel    = use("/Kosmos/Libraries/panel.lua")
local docview  = use("/Kosmos/Libraries/docview.lua")
local md       = use("/Kosmos/Libraries/mdstyle.lua")
local textsize = use("/Kosmos/Libraries/textsize.lua")
local files    = use("/Kosmos/Libraries/files.lua")

local L = ui.layout

local prefs    = use("/Kosmos/Libraries/prefs.lua")
local spelling = use("/Kosmos/Libraries/spelling.lua")
local filetypes = use("/Kosmos/Libraries/filetypes.lua")
local recentdocs = use("/Kosmos/Libraries/recentdocs.lua")
local DOCUMENTS = "/Home/Documents"
local RECENT    = 8          -- documents Open recent remembers
local FIND_H    = 42         -- the find bar, under the header

local W, H = 760, 560

--------------------------------------------------------------------------
-- The document: where it is, what it is, and how it is shown.
--------------------------------------------------------------------------

local path = files.words(args)[1]

if path == "" then path = nil end

local function base(p) return p and (p:match("([^/]+)$") or p) or "Untitled" end

local function markdown_name(p)
  local lower = tostring(p or ""):lower()

  return lower:match("%.md$") ~= nil or lower:match("%.markdown$") ~= nil
end

-- A new document is Markdown; one that exists is what its name says.
local markdown = (path == nil) or markdown_name(path)

-- Its settings, through the settings kit (`prefs.lua`): wrapping, and what
-- was opened lately - beside the text size, which `textsize` keeps there.
local store = prefs.open("texteditor")
local settings = { wrap = store.wrap, recent = recentdocs.parse(store.recent, RECENT) }

local function keep_settings()
  local ok, why = store:set{ wrap = settings.wrap, recent = recentdocs.format(settings.recent) }

  if not ok then print("texteditor: settings not kept: " .. tostring(why)) end
end

-- What was opened lately, the newest first and each once - the recent
-- documents library's (`recentdocs.lua`), which the PDF Viewer keeps too.
local function remember(p)
  settings.recent = recentdocs.add(settings.recent, p, nil, RECENT)
  keep_settings()
end

local size = textsize.new(ui, "texteditor", nil, "ui")

-- Spelling is checked in what is written to be read: Markdown and `.txt`. A
-- configuration file or a log is not.
local check_spelling = store.check_spelling ~= false

local function speller_now()
  if not check_spelling then return nil end
  if path and not markdown and not path:lower():match("%.txt$") then return nil end
  return spelling.either()
end

-- The mono face, when this document asked for it: kept on the document.
local function asked_mono(p)
  local attrs = p and fs.getattr(p)

  return type(attrs) == "table" and attrs.face == "mono"
end

local mono = asked_mono(path)

local body, unread = "", nil

if path then
  local got, why = fs.read(path)

  if type(got) == "string" then
    body = got
  elseif fs.getattr(path) then
    unread = tostring(why or "not text")
  end
end

-- What is opened is in Open Recent from the first time, not only once it
-- has been saved (`docs/texteditor-review.md` b9).
if path and not unread then remember(path) end

--------------------------------------------------------------------------
-- The window.
--------------------------------------------------------------------------

local win, err = ui.window{ title = base(path) .. " - Text Editor",
                            w = W, h = H, x = 110, y = 70,
                            header = true }

if not win then
  print("texteditor: " .. tostring(err))
  return
end

local header, format, note

-- What the header says beside the name: how long, and Edited when it is -
-- or, until the next change, what the last thing done did.
local function describe(page)
  if note then return note end

  local words = page:words()
  local said = ("%d word%s"):format(words, words == 1 and "" or "s")

  return page.dirty and (said .. " \u{b7} Edited") or said
end

--
-- **The faces a page is drawn in**, at the window's text size: the look's
-- text face and its bold, italic and bold italic; the mono face a little
-- smaller for code; the heading face larger for the first two levels and
-- the text's bold for the third. A monospaced document is in the mono face
-- throughout, its headings still headings.
--
local function faces(kind)
  local px = size:size()

  if kind == "h1" then return ui.sized("heading", (px * 160) // 100) end
  if kind == "h2" then return ui.sized("heading", (px * 130) // 100) end
  if kind == "h3" then return ui.sized("heading", px + 1) end
  if kind == "h4" then return ui.sized(mono and "mono" or "ui", px, "bold") end
  if kind == "h5" or kind == "h6" then
    return ui.sized(mono and "mono" or "ui", px - 1, "bold")
  end
  if kind == "code" then return ui.sized("mono", mono and px or px - 1) end

  local variant = (kind ~= "body") and kind or nil

  if mono then return ui.sized("mono", px, variant) end

  return ui.sized("ui", px, variant)
end

local open_link

local page = docview.new(ui, {
  x = 0, y = L.head, w = W, h = H - L.head,
  follow = { "left", "right", "top", "bottom" },
  text = body,
  wrap = (settings.wrap ~= false),
  faces = faces,
  headings = 6,
  style = markdown and md.line or nil,
  continue = markdown and md.continue or nil,
  speller = speller_now(),
  link_at = md.link_at,
  on_link = function(address) open_link(address) end,
  on_change = function(self)
    note = nil
    if header then header.sub = describe(self) end
  end,
})

win:add(page)

-- What the page is now, after its name or its format changed.
local function restyle()
  page.speller = speller_now()
  page:restyle(markdown and md.line or nil, markdown and md.continue or nil)
end

--------------------------------------------------------------------------
-- Saving and opening.
--------------------------------------------------------------------------

local function retitle()
  header.title = base(path)
  header.sub = describe(page)
  win:retitle(base(path) .. " - Text Editor")
end

-- The attribute that says this document is shown in the mono face, or its
-- absence. A drive that keeps no attributes keeps no preference either.
local function keep_face()
  if path then pcall(fs.setattr, path, { face = mono and "mono" or "" }) end
end

local save_as

--
-- `after`, when given, is called once the document is safely written - the
-- close sheet's Save hands one in (`ui.lua`, `ask_before_closing`), and a
-- save that was cancelled or failed never calls it, so the window stays.
--
-- **A file that could not be read is never written over**
-- (`docs/texteditor-review.md` b2): the page is empty because the file
-- would not read, and saving that over it would turn "could not read" into
-- "gone". Save goes to Save As instead, and a new name clears it.
--
local function save(after)
  if not path or unread then return save_as(after) end

  local ok, why = fs.write(path, page:content())

  if ok then
    page:saved()
    keep_face()
    remember(path)
    note = nil
    header.sub = describe(page)
    print(("texteditor: saved %d lines to %s"):format(#page.lines, path))
    if after then after() end
  else
    note = "could not save: " .. tostring(why)
    header.sub = note
  end
end

-- The name a document is offered to be saved as: its own, with the ending
-- its format has - a Markdown document `.md`, a text one its own ending if
-- it has one that is not Markdown's (`.conf`, `.log`), `.txt` otherwise.
local function name_to_save()
  local name = path and base(path) or "Untitled"
  local stem = name:match("^(.+)%.[^.]+$") or name
  local ending = name:match("%.([^.]+)$")

  if markdown then
    return markdown_name(name) and name or (stem .. ".md")
  end

  if ending and not markdown_name(name) then return name end

  return stem .. ".txt"
end

function save_as(after)
  --
  -- **`/Home/Documents` first**, made if it is missing, as Tracker makes the
  -- places it keeps: a folder that only exists once somebody thinks to make
  -- it is a folder nobody makes.
  --
  local start = path and files.parent(path) or DOCUMENTS

  if not path and not fs.getattr(DOCUMENTS) then
    fs.send(DOCUMENTS, { type = "mkdir" })
  end

  if not fs.getattr(start) then start = "/Home" end

  local chooser = panel.save{
    start = start,
    name = name_to_save(),
    on_choose = function(chosen)
      -- The file that would not read, chosen again: still not written over.
      if unread and chosen == path then
        note = "that file could not be read, so it is not saved over: choose another name"
        header.sub = note
        return
      end

      path = chosen
      unread = nil

      -- A name with an ending that says a format decides it; any other
      -- keeps the one chosen.
      if markdown_name(chosen) then
        markdown = true
      elseif chosen:lower():match("%.txt$") then
        markdown = false
      end

      format.on = markdown and 2 or 1
      restyle()
      retitle()
      save(after)
    end,
  }

  if chooser then chooser:run() end
end

local function launch(p)
  local ok, why = fs.send("/Running/wm", { type = "launch", program = "texteditor",
                                           args = p and files.quote(p) or "" })

  if not ok then
    note = "could not open a window: " .. tostring(why)
    header.sub = note
  end
end

-- A document into this window when this one holds nothing yet; into a
-- window of its own otherwise.
local function open_document(p)
  if path or page.dirty or page:content() ~= "\n" then return launch(p) end

  local got, why = fs.read(p)

  if type(got) ~= "string" then
    note = ("could not open %s: %s"):format(base(p), tostring(why or "not text"))
    header.sub = note
    return
  end

  path = p
  unread = nil
  markdown = markdown_name(p)
  mono = asked_mono(p)
  format.on = markdown and 2 or 1
  page:set(got)
  restyle()
  remember(p)
  note = nil
  retitle()
end

local function open_file()
  local chooser = panel.open{
    start = path and files.parent(path) or (fs.getattr(DOCUMENTS) and DOCUMENTS or "/Home"),
    on_choose = open_document,
  }

  if chooser then chooser:run() end
end

-- A link: a page in the browser, or a file beside this one in what opens its
-- kind. A program is opened as text, never run.
function open_link(address)
  local function failed(why)
    note = ("could not open %s: %s"):format(address, why)
    header.sub = note
  end

  print("texteditor: link " .. address)

  if address:match("^https?://") then
    win:ask_with("/Kosmos/Libraries/weblink.lua", "open", address, function(ok, why)
      if not ok then failed(tostring(why)) end
    end)
    return
  end

  if address:match("^%a[%w+.-]*:") then return failed("nothing here opens that address") end

  local to = files.abs((address:gsub("#.*$", "")), path and files.parent(path) or DOCUMENTS)
  local attrs = fs.getattr(to)
  local program = attrs and (attrs.kind == "directory" and "tracker" or filetypes.opener(to, attrs))

  if not attrs then return failed("there is no such file") end
  if not program then return failed("nothing opens that kind of file") end

  fs.send("/Running/wm", { type = "launch", program = program, args = files.quote(to), wait = false })
end

local function show_in_tracker()
  if not path then return end

  fs.send("/Running/wm", { type = "launch", program = "tracker",
                           args = files.quote(files.parent(path)) })
end

--------------------------------------------------------------------------
-- Find and replace, under the header when it is asked for.
--------------------------------------------------------------------------

local finding = false

local find_field = ui.field{ x = 12, y = L.head + 8, w = 190, text = "",
                             hint = "Find", icon = "search" }
local count = ui.label{ x = 212, y = L.head + 8, w = 66, text = "" }
local prev = ui.iconbutton{ x = 282, y = L.head + 8, icon = "back" }
local nextb = ui.iconbutton{ x = 310, y = L.head + 8, icon = "forward" }
local with_field = ui.field{ x = 348, y = L.head + 8, w = 170, text = "",
                             hint = "Replace with" }
local replace_one = ui.button{ x = 526, y = L.head + 8, text = "Replace" }
local replace_every = ui.button{ x = 526, y = L.head + 8, text = "Replace All" }
local close_find = ui.iconbutton{ x = W - 38, y = L.head + 8, icon = "close",
                                  follow = { "right", "top" } }

replace_every.x = replace_one.x + replace_one.w + 6

-- A label's words are drawn from its top, so it is put where they sit level
-- with the field's.
count.y = find_field.y + (find_field.h - count.h) // 2

local bar = { find_field, count, prev, nextb, with_field, replace_one,
              replace_every, close_find }

local function counted()
  local n = page:match_count()

  if find_field.text == "" then return "" end
  if n == 0 then return "No results" end

  return ("%d of %d"):format(page.current or 0, n)
end

local function show_bar(on)
  finding = on

  for _, v in ipairs(bar) do v.hidden = not on end

  local top = L.head + (on and FIND_H or 0)

  page.h = page.h + page.y - top
  page.y = top
  page._insets.top = top

  if on then
    win:focus_on(find_field)

    if find_field.text ~= "" then page:find(find_field.text) end
  else
    page:find(nil)
    win:focus_on(page)
  end

  count.text = counted()
end

find_field.on_change = function(_, text)
  page:find(text)
  count.text = counted()
end

find_field.on_enter = function()
  page:step_match(1)
  count.text = counted()
end

prev.on_click = function() page:step_match(-1) count.text = counted() end
nextb.on_click = function() page:step_match(1) count.text = counted() end

replace_one.on_click = function()
  page:replace_match(with_field.text)
  count.text = counted()
end

replace_every.on_click = function()
  local n = page:replace_all(with_field.text)

  note = ("Replaced %d"):format(n)
  header.sub = note
  count.text = counted()
end

close_find.on_click = function() show_bar(false) end

for _, v in ipairs(bar) do
  v.hidden = true
  win:add(v)
end

--------------------------------------------------------------------------
-- The header: the name, what it is, Text | Markdown, Save and the dots.
--------------------------------------------------------------------------

format = ui.segments{ items = { "Text", "Markdown" }, on = markdown and 2 or 1,
                      on_change = function(_, i)
                        markdown = (i == 2)
                        restyle()
                        header.sub = describe(page)
                      end }

local more = ui.iconbutton{ icon = "more" }
local doc = ui.iconbutton{ icon = "document", on_click = show_in_tracker }

header = ui.header{
  x = 0, y = 0, w = W, title = base(path), sub = "",
  left = { doc },
  right = { format, ui.button{ text = "Save", on_click = save }, more },
  title_bar = true,
}

header.sub = unread and ("could not read it: " .. unread) or describe(page)

local function recent_items()
  return recentdocs.items(settings.recent, function(p) open_document(p) end)
end

-- What the dots open, said as the button's `menu` so it is also
-- `menu/more/<item>` under the window's controls (`docs/automations.md` A1).
more.menu = function()
  return {
    { text = "New Window",   hint = "Ctrl N", on_choose = function() launch(nil) end },
    { text = "Open\u{2026}",  hint = "Ctrl O", on_choose = function() open_file() end },
    { text = "Open Recent",  submenu = recent_items() },
    { text = "Save",         hint = "Ctrl S", on_choose = function() save() end },
    { text = "Save As\u{2026}", hint = "Ctrl Shift S", on_choose = function() save_as() end },
    { separator = true },
    { text = "Find and Replace", hint = "Ctrl F",
      on_choose = function() show_bar(true) end },
    { separator = true },
    { text = "Wrap Long Lines", mark = page.wrap,
      on_choose = function()
        page.wrap = not page.wrap
        settings.wrap = page.wrap
        keep_settings()
      end },
    { text = "Check Spelling as You Type", mark = check_spelling,
      on_choose = function()
        check_spelling = not check_spelling
        store:set("check_spelling", (not check_spelling) and false or nil)
        restyle()
        print("texteditor: spelling " .. (check_spelling and "on" or "off"))
      end },
    { text = "Monospaced Text", mark = mono,
      on_choose = function()
        mono = not mono
        keep_face()
      end },
    { text = "Text Size", submenu = size:items() },
    { separator = true },
    { text = "Show in Tracker", disabled = (path == nil),
      on_choose = show_in_tracker },
  }
end

more.on_click = function()
  win:open_menu(win.origin_x + more.x, win.origin_y + L.head, more.menu())
end

-- After the page, so the focus starts in it.
win:add(header)

--------------------------------------------------------------------------
-- A right click in the text: the clipboard, and all of it.
--------------------------------------------------------------------------

-- What Format does: marks around the selection, or at the start of the
-- line - the same marks a person would type, and nothing else.
local FORMAT = {
  bold      = function() page:surround("**", "**") end,
  italic    = function() page:surround("*", "*") end,
  code      = function() page:surround("`", "`") end,
  link      = function() page:link() end,
  heading1  = function() page:set_lead("# ") end,
  heading2  = function() page:set_lead("## ") end,
  heading3  = function() page:set_lead("### ") end,
  list      = function() page:set_lead("- ") end,
  checklist = function() page:set_lead("- [ ] ") end,
  quote     = function() page:set_lead("> ") end,
}

local function format_items()
  return {
    { text = "Bold",      hint = "Ctrl B", on_choose = FORMAT.bold },
    { text = "Italic",    hint = "Ctrl I", on_choose = FORMAT.italic },
    { text = "Code",      hint = "Ctrl E", on_choose = FORMAT.code },
    { text = "Link",      hint = "Ctrl K", on_choose = FORMAT.link },
    { separator = true },
    { text = "Heading 1", hint = "Ctrl 1", on_choose = FORMAT.heading1 },
    { text = "Heading 2", hint = "Ctrl 2", on_choose = FORMAT.heading2 },
    { text = "Heading 3", hint = "Ctrl 3", on_choose = FORMAT.heading3 },
    { separator = true },
    { text = "List",      on_choose = FORMAT.list },
    { text = "Checklist", on_choose = FORMAT.checklist },
    { text = "Quote",     on_choose = FORMAT.quote },
  }
end

function page:on_context(x, y)
  -- The kit's four Edit rows (`docs/clipboard.md`, C2), greyed as they
  -- are now, and Format after them where there is something to format.
  win:focus_on(page)

  local items = win:edit_items()
  local found = page.speller and page:misspelled(x, y)

  if found then
    local rows, words = spelling.menu(page.speller, found, {
      asker = win,
      correct = function(with) page:correct(found, with) end,
      accepted = function() page:respell() end,
      kept = function(ok, why)
        print(("texteditor: %s kept in the dictionary: %s"):format(found.word, ok and "yes" or tostring(why)))
      end,
    })

    print(("texteditor: %s in %s could be %s"):format(found.word, found.language, table.concat(words, ", ")))
    rows[#rows + 1] = { separator = true }
    items = table.move(items, 1, #items, #rows + 1, rows)
  end

  if markdown then
    items[#items + 1] = { separator = true }
    items[#items + 1] = { text = "Format", submenu = format_items() }
  end

  win:open_menu(win.origin_x + self.x + x, win.origin_y + self.y + y, items)
  return true
end

--------------------------------------------------------------------------
-- Keys anywhere in the window, not only where the focus is: a save that
-- depends on which control was clicked last is a save work is lost to.
--------------------------------------------------------------------------

function win:on_key(c)
  if c == 19 then save() return true end                              -- Ctrl S
  if c == ui.keywith(115, ui.CTRL | ui.SHIFT) then save_as() return true end -- Ctrl Shift S
  if c == 14 then launch(nil) return true end                         -- Ctrl N
  if c == 15 then open_file() return true end                         -- Ctrl O
  if c == 6 then show_bar(true) return true end                       -- Ctrl F
  if c == ui.keywith(61, ui.CTRL) then size:step(1) return true end   -- Ctrl =
  if c == ui.keywith(45, ui.CTRL) then size:step(-1) return true end  -- Ctrl -
  if c == 27 and finding then show_bar(false) return true end         -- Escape

  -- The formatting keys, in Markdown; plain text has nothing to format.
  if markdown then
    if c == 2 then FORMAT.bold() return true end                      -- Ctrl B
    if c == ui.keywith(105, ui.CTRL) then FORMAT.italic() return true end
    if c == 5 then FORMAT.code() return true end                      -- Ctrl E
    if c == 11 then FORMAT.link() return true end                     -- Ctrl K
    if c == ui.keywith(49, ui.CTRL) then FORMAT.heading1() return true end
    if c == ui.keywith(50, ui.CTRL) then FORMAT.heading2() return true end
    if c == ui.keywith(51, ui.CTRL) then FORMAT.heading3() return true end
  end

  return false
end

--------------------------------------------------------------------------
-- Closing with changes asks first: Save, Don't Save or Cancel, the kit's
-- one sheet (`ui.lua`, `ask_before_closing`) for every way a window closes.
--------------------------------------------------------------------------

win:ask_before_closing{
  changed = function() return page.dirty end,
  name = function() return base(path) end,
  save = function(after) save(after) end,
}

win:focus_on(page)
print(("texteditor: %s, %s, %d lines"):format(path or "a new document",
                                              markdown and "Markdown" or "text",
                                              #page.lines))
win:run()

-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies text
-- kosmos: icon text
-- kosmos: name Reader
-- kosmos: section Work
-- kosmos: about Manuals and tutorials in Markdown
-- A markdown viewer: manuals and tutorials, inside the system they describe.
--
--   wm reader                     an empty window, and Open
--   wm reader:/Home/notes.md      any file
--
--   arrows, PageUp/PageDown       move
--   Open                          choose a file
--
-- `roadmap.md` asked for this at M7 and named the missing piece exactly: not
-- the parser, which is small and in `/Kosmos/Libraries/markdown.lua`, but "a view that
-- wraps text". That is what this is - the parser produces blocks, the
-- wrapper turns them into lines that fit, and this draws the lines with a
-- colour per kind.
--
-- Headings are not larger, because the font is one size. They are brighter
-- and they have space around them, which is the same information carried by
-- what this display can actually do. Pretending to a second font size by
-- drawing a heading twice as wide would be worse than saying it plainly.

local ui       = use("/Kosmos/Libraries/ui.lua")
local files    = use("/Kosmos/Libraries/files.lua")
local panel    = use("/Kosmos/Libraries/panel.lua")
local markdown = use("/Kosmos/Libraries/markdown.lua")
local theme    = ui.theme

local W, H = 620, 460

local path = files.words(args)[1]

local win, err = ui.window{ title = "Reader", w = W, h = H, x = 110, y = 60,
                            header = true }

if not win then
  print("reader: " .. tostring(err))
  return
end

local GW, GH = gfx.font.w, gfx.font.h

local blocks, lines, top = {}, {}, 1

local L = ui.layout

--
-- **As `docs/apps.html` draws it** (`roadmap.md` 5zp): the header names the
-- document and holds Open, and the page is the rest of the window - white,
-- edge to edge, with the drawings' 26 of margin inside it rather than a
-- framed box with a label above and a status line below. What the status
-- line said - how many blocks and lines - is gone: the header names the
-- document and nothing more.
--
local header                          -- made below, once `open_one` exists

local page = ui.view{ x = 0, y = L.head, w = W, h = H - L.head,
                      follow = { "left", "right", "top", "bottom" } }
page.focusable = true

local PAGE_IN = L.page_side

--
-- **A drag selects, and Copy copies it** (`docs/clipboard.md` C3), over the
-- lines as wrapped: a paragraph's lines join with a space again, so a
-- copied paragraph is the paragraph.
--
local sel = ui.selection()

-- The face a kind of line is drawn in, which is the one it is measured in.
local FACE = { code = "mono", heading = "heading" }

local function relayout()
  local columns = (page.w - 2 * PAGE_IN) // GW
  lines = markdown.wrap(blocks, columns)
  top = 1

  local texts, joins = {}, {}

  for n, l in ipairs(lines) do
    texts[n] = l.text or ""
    if l.goes_on then joins[n] = " " end
  end

  sel:set(texts, joins)
end

function page:draw(g)
  g:fill(0, 0, self.w, self.h, theme.sunken)

  local top_pad = L.page_top - 4
  local rows = (self.h - top_pad - L.page_foot) // GH
  self.rows = rows

  for i = 0, rows - 1 do
    local l = lines[top + i]

    if not l then break end

    local y = top_pad + i * GH
    local x = PAGE_IN

    if l.kind == "rule" then
      g:fill(x, y + GH // 2, self.w - 2 * x, 1, theme.line_soft)
    elseif l.kind == "blank" then
      -- nothing, and the space is the point
    elseif l.kind == "code" then
      g:fill(x - 6, y, self.w - 2 * x + 12, GH, theme.window)
      g:text(x, y, l.text, theme.text, theme.window, "mono")
    elseif l.kind == "heading" then
      g:text(x, y, l.text, theme.text, theme.sunken, "heading")
    elseif l.kind == "quote" then
      g:text(x, y, l.text, theme.text_dim, theme.sunken)
    else
      g:text(x, y, l.text, theme.text, theme.sunken)
    end

    sel:paint(g, top + i, x, y, l.text, GH, FACE[l.kind])
  end
end

function page:key(c)
  local rows = self.rows or 20

  if c == -2 then top = math.min(top + 1, math.max(1, #lines - rows + 1))
  elseif c == -1 then top = math.max(1, top - 1)
  elseif c == -3 then top = math.min(top + rows, math.max(1, #lines - rows + 1))
  elseif c == -4 then top = math.max(1, top - rows)
  else return false end

  return true
end

function page:mouse(action, x, y)
  if action ~= "press" and action ~= "move" then return action == "release" end
  if #lines == 0 then return action == "press" end

  local rows = self.rows or 20

  -- A drag past the top or the bottom scrolls a line on the way.
  if action == "move" then
    if y < 0 then top = math.max(1, top - 1) end
    if y > self.h then top = math.min(top + 1, math.max(1, #lines - rows + 1)) end
  end

  local n = top + (y - (L.page_top - 4)) // GH
  local col

  if n < 1 then n, col = 1, 1
  elseif n > #lines then n = #lines; col = #(lines[n].text or "") + 1
  else col = ui.column_at(lines[n].text, x - PAGE_IN, FACE[lines[n].kind]) end

  if action == "press" then sel:press(n, col) else sel:drag(n, col) end

  return true
end

-- Select All and Copy; nothing here takes a paste.
function page:edit(kind) return sel:edit(kind) end
function page:can_edit(kind) return sel:can_edit(kind) end

local empty = path == nil           -- nothing opened yet: the empty state

local open_one
local open_here = ui.button{ text = "Open\u{2026}", go = true, hidden = not empty,
                             on_click = function() open_one() end }

page:add(open_here)

local draw_page = page.draw

function page:draw(g)
  if not empty then return draw_page(self, g) end

  g:fill(0, 0, self.w, self.h, theme.sunken)

  local words = "Open a Markdown file"

  g:text((self.w - gfx.measure(words, "label")) // 2, self.h // 2 - 30, words,
         theme.text, theme.sunken, "label")
  open_here.x = (self.w - open_here.w) // 2
  open_here.y = self.h // 2
end

local function load(from)
  local body, why = fs.read(from)
  local name = tostring(from):match("([^/]+)$") or tostring(from)

  if not body then
    print("reader: could not read " .. tostring(from) .. ": " .. tostring(why))
    header.sub = "Can't read " .. name
    return
  end

  if type(body) ~= "string" then
    header.sub = name .. " is not text"
    return
  end

  blocks = markdown.parse(body)
  relayout()

  empty, open_here.hidden = false, true
  header.title = name
  header.sub = ""
end

function open_one()
  local chooser = panel.open{
    start = path and path:match("^(.*)/") or "/Home",
    on_choose = function(chosen) load(chosen) end,
  }

  if chooser then chooser:run() end
end

--
-- **The three dots** (`docs/dots.html`): Open, and the page keys - which
-- were reachable only by the arrows - as Go.
--
local function page_by(c)
  page:key(c)
end

local dots = ui.dots(function()
  return {
    { heading = true, text = "File" },
    { text = "Open\u{2026}", line = "open", on_choose = function() open_one() end },
    { heading = true, text = "Go" },
    { text = "Page Down", hint = "Right", disabled = empty or nil,
      on_choose = function() page_by(-3) end },
    { text = "Page Up", hint = "Left", disabled = empty or nil,
      on_choose = function() page_by(-4) end },
    ui.shortcuts_foot(),
  }
end)

header = ui.header{ x = 0, y = 0, w = W, title = "Reader", sub = "",
                    right = { ui.button{ text = "Open\u{2026}", on_click = open_one }, dots },
                    title_bar = true }

win:add(header)
win:add(page)

if path then load(path) end

win:run()

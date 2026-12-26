-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- **A terminal's grid, drawn, scrolled back, selected and typed into**
-- (`docs/sshclient.md`, *termview.lua*; step T5): what the Terminal and
-- Remote Terminal both do with a VT Kit terminal, in one place. It was
-- written twice - `draw_grid` and the key handling in `terminal.lua`, and
-- a copy of both in `remoteterm.lua` - and the second copy is the defect
-- the premise names.
--
--   local termview = use("/Kosmos/Libraries/termview.lua")
--   local tv = termview.new{ size = textsize, scheme = function() return s end }
--   tv.t = tv:make(view.w, view.h, 2000)   -- a terminal the view's size,
--                                          -- up to the screen's, and its scrollback
--   tv:grid_size(w, h)                     -- the rows and columns a view holds
--   tv:draw(g, w, h, focused, dimmed)      -- the grid, at its scroll
--   tv:key(c)                              -- bytes to send, or "" when the key
--                                          -- scrolled; nil for a key it leaves
--   tv:wheel(n)                            -- the scrollback, three rows a notch
--   tv:mouse(action, x, y)                 -- a selection with the pointer
--   tv:selected()                          -- its text, or nil
--   tv:select_all()                        -- the scrollback and the screen
--   tv:copy()                              -- to the clipboard; whether it was
--   tv:bottom()                            -- back to the screen
--
-- **It is not a view.** The Terminal's one view draws lines or a grid, and
-- Remote Terminal's draws a session or nothing, so each keeps its view and
-- hands this the grid's part: `draw`, `key`, `wheel`, `mouse` and the
-- copy. What it holds is the terminal, how far it is scrolled back, and the
-- selection.
--
-- **A selection is held in lines ever written**, the VT Kit's `pushed`
-- count plus the row, so it stays on the same text while more arrives
-- under it, and so does a view scrolled back: the newest line kept moves
-- up by one with every line pushed, and the scroll follows it. Lines that
-- fall off the end of the scrollback are simply not copied.
--
-- **Drawing is a row at a time from the VT Kit's runs**, each run one fill
-- where it has a colour of its own and one text call, exactly as the
-- Terminal drew it before: a row of one look is two calls whatever its
-- width, and the cells stay in C.

local keys = use("/Kosmos/Libraries/keys.lua")
local termschemes = use("/Kosmos/Libraries/termschemes.lua")
local wmproto = use("/Kosmos/Libraries/wmproto.lua")

local termview = {}
termview.__index = termview

termview.PAD_X, termview.PAD_Y = 12, 9
termview.WHEEL = 3                  -- rows a notch
termview.LINES = 2000               -- scrollback a terminal keeps, unless asked

-- The VT Kit's names for the keys `keys` numbers -1 to -22, in order.
local VT_KEYS = { "up", "down", "right", "left", "home", "end", "pageup", "pagedown",
                  "insert", "delete", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8",
                  "f9", "f10", "f11", "f12" }

-- `o.size`: a `textsize` (its `face` and `size`); `o.scheme`: a function
-- answering the scheme to draw in; `o.backspace`: nil to send Backspace as
-- it came, or "delete" / "control-h", as a host says.
function termview.new(o)
  local tv = setmetatable({}, termview)

  tv.size = o.size
  tv.scheme = o.scheme or function() return termschemes.list[1] end
  tv.backspace = o.backspace
  tv.pad_x = o.pad_x or termview.PAD_X
  tv.pad_y = o.pad_y or termview.PAD_Y
  tv.t = nil
  tv.offset = 0                   -- rows scrolled back; 0 is the screen
  tv.seen = 0                     -- `pushed` when the offset was last settled
  tv.sel = nil                    -- { a = { line, col }, b = { line, col } }
  return tv
end

-- The monospace cell: its height and width.
function termview:cell()
  local face = self.size:face()

  return math.max(1, gfx.height(face)), math.max(1, gfx.measure("0", face))
end

-- As many cells as a view of `w` by `h` holds inside its padding.
function termview:grid_size(w, h)
  local MH, MW = self:cell()

  return math.max(1, (h - 2 * self.pad_y) // MH), math.max(1, (w - 2 * self.pad_x) // MW)
end

-- A terminal from the VT Kit, the view's size now and up to the screen's,
-- keeping `lines` rows of scrollback (`termview.LINES` when nil).
function termview:make(w, h, lines)
  local vtkit = use("/Kosmos/Kits/vt")
  local rows, cols = self:grid_size(w, h)
  local MH, MW = self:cell()
  local sw, sh = gfx.screen():size()
  local most_rows = math.max(rows, math.min(400, sh // MH))
  local most_cols = math.max(cols, math.min(1000, sw // MW))

  self.offset, self.seen, self.sel = 0, 0, nil
  return vtkit.new(rows, cols, most_rows, most_cols, lines or termview.LINES)
end

-- The scroll held on the same lines while more were pushed under it, and
-- inside what is kept.
function termview:settle()
  local t = self.t

  if not t then return 0, 0 end

  local kept, pushed = t:scrollback()

  if self.offset > 0 then self.offset = self.offset + (pushed - self.seen) end
  self.seen = pushed
  if t:alternate() then self.offset = 0 end
  self.offset = math.max(0, math.min(self.offset, kept))
  return kept, pushed
end

function termview:bottom()
  self.offset = 0
end

-- The selection's two ends, the earlier first.
local function ordered(sel)
  local a, b = sel.a, sel.b

  if b[1] < a[1] or (b[1] == a[1] and b[2] < a[2]) then a, b = b, a end
  return a, b
end

--
-- **The grid, drawn**: the rows the scroll shows, each from the VT Kit's
-- runs; the selection washed over; the cursor where the screen is shown and
-- the view has the keyboard; and, scrolled back, how far, in the corner.
-- `dimmed`: a session that ended, drawn half dark.
--
function termview:draw(g, w, h, focused, dimmed)
  local scheme = self.scheme()
  local function paint(colour) return termschemes.paint(scheme, colour) end
  local ground = paint("console")

  g:fill(0, 0, w, h, ground)

  local t = self.t

  if not t then return end

  local _, pushed = self:settle()
  local face, px = self.size:face(), self.size:size()
  local MH, MW = self:cell()
  local rows, cols = t:size()
  local text_colour = paint("console_text")
  local a, b

  if self.sel then a, b = ordered(self.sel) end

  for i = 0, rows - 1 do
    local r = i - self.offset
    local y = self.pad_y + i * MH

    for _, run in ipairs(t:runs(r)) do
      local fg = run.fg ~= 0 and termschemes.cell(scheme, run.fg) or text_colour
      local bg = run.bg ~= 0 and termschemes.cell(scheme, run.bg) or ground

      if run.reverse then fg, bg = bg, fg end

      local x = self.pad_x + run.col * MW
      local cw = (utf8.len(run.text) or #run.text) * MW

      if bg ~= ground then g:fill(x, y, cw, MH, bg) end
      if run.text:find("[^ ]") then g:text(x, y, run.text, fg, bg, "mono", px) end
      if run.underline then g:fill(x, y + MH - 1, cw, 1, fg) end
    end

    -- The selection over this row, if it reaches it.
    local line = pushed + r

    if a and line >= a[1] and line <= b[1] then
      local c0 = line == a[1] and a[2] or 0
      local c1 = line == b[1] and b[2] or cols
      local wash = (scheme.system or not scheme.selection) and 0x603d7eff
                   or (0x80000000 | (scheme.selection & 0xffffff))

      if c1 > c0 then g:wash(self.pad_x + c0 * MW, y, (c1 - c0) * MW, MH, wash) end
    end
  end

  if self.offset == 0 and not dimmed then
    local row, col, shown = t:cursor()

    if shown and focused then
      g:fill(self.pad_x + col * MW, self.pad_y + row * MH, MW, MH,
             scheme.system and "ring" or scheme.cursor)
    end
  elseif self.offset > 0 then
    local words = ("%d lines up"):format(self.offset)
    local ww = gfx.measure(words, face) + 12

    g:fill(w - ww - 6, 4, ww, MH + 4, paint("text_dim"))
    g:text(w - ww, 6, words, ground, paint("text_dim"), "mono", px)
  end

  if dimmed then g:wash(0, 0, w, h, 0x80000000) end
end

--
-- **A key as the bytes a terminal sends**: the VT Kit's for the keys it
-- names, in the mode the far program asked for; Backspace as the host says;
-- Alt with a character as Escape and the character, as readline reads it;
-- the character itself for the rest. Shift with Page Up and Page Down
-- scrolls the scrollback instead, and answers "" - handled, nothing to
-- send. Anything sent brings the view back to the screen, as typing does
-- in every terminal.
--
function termview:key(c)
  local t = self.t

  if not t then return nil end

  local k, mods = keys.parts(c)
  local name = VT_KEYS[-k]

  if (name == "pageup" or name == "pagedown") and mods & keys.SHIFT ~= 0
     and not t:alternate() then
    local rows = t:size()

    self:settle()
    self.offset = self.offset + (name == "pageup" and 1 or -1) * math.max(1, rows - 1)
    self:settle()
    return ""
  end

  local b

  if name then
    b = t:key(name, mods & (keys.SHIFT | keys.ALT | keys.CTRL))
  elseif (c == 8 or c == 127) and self.backspace then
    b = self.backspace == "control-h" and "\8" or "\127"
  elseif c >= 0 and c <= 127 then
    b = string.char(c)
  elseif keys.printable(c) then
    b = keys.text(c)                -- past ASCII, its UTF-8 (`keys.md` K3)
  elseif c == keys.with(105, keys.CTRL) then
    b = "\t"                        -- the only byte a terminal has for Control-I
  elseif k >= 0 and k <= keys.LAST then
    local ch = k <= 127 and string.char(k) or keys.text(k)

    b = mods & keys.ALT ~= 0 and ("\27" .. ch) or ch
  end

  if b then
    self.offset = 0
    self.sel = nil
  end

  return b
end

-- The wheel: the scrollback, on the main screen. On the alternate one -
-- `vi`, `less` - it is the program's, and left alone.
function termview:wheel(n)
  local t = self.t

  if not t or t:alternate() then return false end

  self:settle()
  self.offset = self.offset + n * termview.WHEEL
  self:settle()
  return true
end

-- A point in the view as a line ever written and a column.
function termview:at(x, y)
  local MH, MW = self:cell()
  local rows, cols = self.t:size()
  local i = math.max(0, math.min(rows - 1, (y - self.pad_y) // MH))
  local col = math.max(0, math.min(cols, (x - self.pad_x + MW // 2) // MW))
  local _, pushed = self.t:scrollback()

  return pushed + i - self.offset, col
end

-- A selection with the pointer: pressed, dragged, let go. A press and a
-- release in one place is a click, and clears it.
function termview:mouse(action, x, y)
  if not self.t then return false end

  self:settle()

  local line, col = self:at(x, y)

  if action == "press" then
    self.sel = { a = { line, col }, b = { line, col } }
  elseif action == "move" and self.sel then
    self.sel.b = { line, col }
  elseif action == "release" and self.sel then
    self.sel.b = { line, col }
    if self.sel.a[1] == self.sel.b[1] and self.sel.a[2] == self.sel.b[2] then self.sel = nil end
  end

  return true
end

-- Everything kept selected: the scrollback's first line to the screen's
-- last. Copy after it takes the whole session, as a log would.
function termview:select_all()
  if not self.t then return false end

  local kept, pushed = self.t:scrollback()
  local rows, cols = self.t:size()

  self.sel = { a = { pushed - kept, 0 }, b = { pushed + rows - 1, cols } }
  return true
end

-- Characters `c0` to `c1` (cells, from 0) of a row's text.
local function cut(text, c0, c1)
  local from = utf8.offset(text, c0 + 1) or (#text + 1)
  local to = (utf8.offset(text, c1 + 1) or (#text + 1)) - 1

  return text:sub(from, to)
end

-- What is selected, its lines joined with newlines; nil when nothing is.
function termview:selected()
  if not (self.sel and self.t) then return nil end

  local a, b = ordered(self.sel)
  local kept, pushed = self.t:scrollback()
  local rows, cols = self.t:size()
  local out = {}

  for line = a[1], b[1] do
    local r = line - pushed

    if r >= -kept and r < rows then
      local c0 = line == a[1] and a[2] or 0
      local c1 = line == b[1] and b[2] or cols

      out[#out + 1] = cut(self.t:text(r), c0, c1)
    end
  end

  if #out == 0 then return nil end
  return table.concat(out, "\n")
end

-- The selection to the clipboard: whether there was one to copy.
function termview:copy()
  local text = self:selected()

  if not text or text == "" then return false end
  return wmproto.copy(text) and true or false
end

return termview

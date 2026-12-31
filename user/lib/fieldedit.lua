-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- One line of text being edited: the caret, the selection, typing,
-- deleting, the pointer, and copy, cut and paste - the editing every field
-- in the system does, whoever draws it.
--
--   local fieldedit = use("/Kosmos/Libraries/fieldedit.lua")
--   local f = fieldedit.attach({ text = "", secret = false })
--
--   f.text, f.caret, f.anchor      the words, and two byte places in them
--   f:selection()  f:selected()    the chosen range [a, b), and its words
--   f:set_text(text, all)          put in by a program; `all` chooses it
--   f:key(c)                       a key (`keys.parts`' encoding): true if
--                                  it was the field's
--   f:can_edit(kind)  f:edit(kind) "selectall", "copy", "cut", "paste"
--   f:from_for(room)               where the shown words start, the caret
--                                  kept in view in `room` pixels
--   f:geometry(room)               what to draw: the words shown, where the
--                                  selection's ends and the caret are
--   f:place_at(x)                  the place nearest `x` from the words' start
--   f:press_at(at, extend)  f:drag_to(at)   a press - a word on the second, the
--                                  whole line on the third - and its drag
--
-- **Two fields drew it and only one could edit.** `ui.field` had a caret,
-- a selection, the pointer and the clipboard; a window that draws its own
-- pixels drew `pk.field`'s box and typed into it with a function of its
-- own that appended and took away the last character - Mail's Add Account
-- sheet, where nothing typed could be chosen or copied (Diego, 6 December
-- 2026: "i cant select text in mail in the add acount panel to copy and
-- paste it in another place, why?"). So the editing is here, once, and
-- `ui.field` and `pk.textfield` are two drawings of it.
--
-- **Byte places, on character boundaries.** `caret` and `anchor` are
-- places in `text`, from 1 to one past its end, never inside a character:
-- moves go through `textbuf`'s, which step a character at a time, and a
-- window may set `text` under them, so every way in brings them inside
-- first (`within`).
--
-- **The clipboard is `wmproto`'s**, or `f.clipboard` - `{ copy(text),
-- paste() }` - which is how the host test holds one in a table. A `secret`
-- field draws a bullet a character, and refuses copy and cut: a password
-- in the clipboard is a password shown. Paste it takes.
--
-- **Measured by `f.measure`**, `gfx.measure` unless a field says
-- otherwise, so the caret, a click and the selection are in the face the
-- words are drawn in. Pure apart from that and the clock: no surface, no
-- window. `tools/test_fieldedit.lua` runs it on the Mac.

local textbuf = use("/Kosmos/Libraries/textbuf.lua")
local keys    = use("/Kosmos/Libraries/keys.lua")

local fieldedit = {}

-- The mockups' bullet (`docs/sharing.html`'s password).
fieldedit.MASK = "\u{2022}"

--
-- Where the character after the one at `i` starts, and the one before it:
-- backwards is Lua's own `utf8.offset`, which never refuses; forwards it
-- would refuse to start inside a character, and a field can be handed
-- bytes that are not UTF-8 - so forwards is the next byte that does not
-- continue one, which is the same question asked of the bytes themselves.
--
local function char_after(text, i)
  return text:find("[^\128-\191]", i + 1) or #text + 1
end

local function char_before(text, i)
  return (i > 1) and utf8.offset(text, 0, i - 1) or 0
end

fieldedit.char_after, fieldedit.char_before = char_after, char_before

-- The system's clipboard, reached the first time it is wanted.
local function clipboard(self)
  if self.clipboard then return self.clipboard end

  local wmproto = use("/Kosmos/Libraries/wmproto.lua")

  return { copy = wmproto.copy, paste = wmproto.paste }
end

local M = {}

--
-- **What a field draws of a stretch of its text**: the text, or for a
-- `secret` field a mask a character. One function, which the drawing, the
-- caret, a click and `shown` all ask, so the caret stands after the bullets
-- rather than where the hidden letters would have ended.
--
function M:masked(text)
  if self.secret then return fieldedit.MASK:rep(utf8.len(text) or #text) end
  return text
end

function M:measured(text)
  return (self.measure or gfx.plain_measure or gfx.measure)(self:masked(text))
end

--
-- **A field's places, inside its text** - a window may set `text` under
-- them: JetSki gives the address field a new tab's empty address while the
-- caret is still at the end of the last one's, and `utf8.offset` refused
-- the place past the end, which ended JetSki on the M700 at the next paint
-- (15 November 2026).
--
function M:within()
  self.text = self.text or ""

  local n = #self.text + 1

  self.caret = math.max(1, math.min(self.caret or n, n))
  if self.anchor then self.anchor = math.max(1, math.min(self.anchor, n)) end
  if self.from then self.from = math.max(1, math.min(self.from, n)) end
end

--
-- **Where the shown text starts**: the earliest character from which the
-- text up to the caret still fits in `room` pixels - so the caret is always
-- in view - kept in `self.from` between paints, so typing at the end of a
-- long address does not shuffle what is shown, and walked back again when
-- the text gets shorter.
--
function M:from_for(room)
  self:within()

  local text, caret = self.text, self.caret
  local from = math.max(1, math.min(self.from or 1, caret))

  while from > 1 and self:measured(text:sub(char_before(text, from), caret - 1)) <= room do
    from = char_before(text, from)
  end

  while from < caret and self:measured(text:sub(from, caret - 1)) > room do
    from = char_after(text, from)
  end

  self.from = from
  return from
end

--
-- **What to draw**, in pixels from where the words start: the words shown
-- from `from` (bullets for a secret field), the selection's two ends - nil
-- when there is none on view - and the caret. Both drawings ask this, so
-- they cannot disagree about where anything is.
--
function M:geometry(room)
  local from = self:from_for(room)
  local out = { from = from, shown = self:masked(self.text:sub(from)) }
  local a, b = self:selection()

  if a and b > from then
    a = math.max(a, from)

    local x0 = self:measured(self.text:sub(from, a - 1))
    local x1 = math.min(room, self:measured(self.text:sub(from, b - 1)))

    if x1 > x0 then
      out.sel_x0, out.sel_x1 = x0, x1
      out.sel_text = self:masked(self.text:sub(a, b - 1))
    end
  end

  out.caret_x = self:measured(self.text:sub(from, self.caret - 1))
  return out
end

-- The selection, in order, as byte places [a, b), or nil.
function M:selection()
  self:within()

  local a, c = self.anchor, self.caret

  if not a or a == c then return nil end
  if a > c then a, c = c, a end
  return a, c
end

-- The selected words, or nil.
function M:selected()
  local a, b = self:selection()
  return a and self.text:sub(a, b - 1) or nil
end

--
-- **The text put in by a program, all of it chosen** when `all`, so what is
-- typed next replaces it - the browser's address on Control-L - or with the
-- caret at its end and nothing chosen.
--
function M:set_text(text, all)
  self.text = text or self.text
  self.caret = #self.text + 1
  self.anchor = (all and self.text ~= "") and 1 or nil
end

function M:changed()
  if self.on_change then self.on_change(self, self.text) end
end

-- **A move, made by the buffer** (`textbuf`): the line lent to it with the
-- caret and the anchor, `fn` run, and the two taken back.
function M:moved_by(fn)
  local buf = self.buf

  if not buf then
    buf = textbuf.new("")
    self.buf = buf
  end

  buf.lines[1], buf.lines[2] = self.text, nil
  buf.cy, buf.want = 1, nil
  buf.cx = self.caret
  buf.anchor = self.anchor and { 1, self.anchor } or nil
  fn(buf)
  self.caret = buf.cx
  self.anchor = buf.anchor and buf.anchor[2] or nil
end

-- The selection taken out, the caret where it was; true when there was one.
function M:take_selection()
  local a, b = self:selection()

  self.anchor = nil
  if not a then return false end

  self.text = self.text:sub(1, a - 1) .. self.text:sub(b)
  self.caret = a
  return true
end

-- Words put in at the caret, over what was chosen.
function M:insert(words)
  self:take_selection()
  self.text = self.text:sub(1, self.caret - 1) .. words .. self.text:sub(self.caret)
  self.caret = self.caret + #words
end

--
-- **A key.** True when it was the field's. `on_change` fires on every edit
-- and `on_enter` on Return; Escape empties the field, and is not the field's
-- when it is empty already, or on a sheet (`on_sheet`) or in a find bar
-- (`leaves_escape`), which it closes.
--
-- Anything that is not a move ends the selection, and a key that puts a
-- character in replaces what was selected first. Backspace is finished
-- once the selection is gone - taking a further character would eat one
-- nobody selected. Return keeps the selection, because submitting a field
-- is not editing it.
--
function M:key(c)
  self:within()

  local k, mods = keys.parts(c)
  local shift = (mods & keys.SHIFT) ~= 0
  local ctrl = (mods & keys.CTRL) ~= 0

  -- Moving: the buffer's own moves, a character or (Ctrl) a word, to
  -- either end, and Shift selecting as it goes.
  if (mods & ~(keys.SHIFT | keys.CTRL)) == 0
     and (k == keys.LEFT or k == keys.RIGHT or k == keys.HOME or k == keys.END) then
    self:moved_by(function(buf)
      if k == keys.LEFT then
        if ctrl then buf:word_left(shift) else buf:left(shift) end
      elseif k == keys.RIGHT then
        if ctrl then buf:word_right(shift) else buf:right(shift) end
      elseif k == keys.HOME then
        buf:home(shift)
      else
        buf:line_end(shift)
      end
    end)
    return true
  end

  if self.read_only then
    if c == 10 or c == 13 then
      if self.on_enter then self.on_enter(self, self.text) end
      return true
    end

    return false
  end

  if k == keys.DELETE and mods == 0 then
    if not self:take_selection() then
      if self.caret > #self.text then return true end
      self.text = self.text:sub(1, self.caret - 1) .. self.text:sub(char_after(self.text, self.caret))
    end
    self:changed()
    return true
  end

  -- A character, not a byte: a paste can put UTF-8 in a field, and taking
  -- one byte of `é` left half of it behind to draw as rubbish.
  if c == 8 or c == 127 then
    if self:take_selection() then
      self:changed()
    elseif self.caret > 1 then
      local at = char_before(self.text, self.caret)

      self.text = self.text:sub(1, at - 1) .. self.text:sub(self.caret)
      self.caret = at
      self:changed()
    end
    return true
  end

  if c == 27 and (self.on_sheet or self.leaves_escape) then return false end
  if c == 27 then                       -- Escape empties it
    self.anchor = nil

    if self.text ~= "" then
      self.text, self.caret = "", 1
      self:changed()
      return true
    end

    return false
  end

  if c == 10 or c == 13 then
    if self.on_enter then self.on_enter(self, self.text) end
    return true
  end

  -- Any character, as its UTF-8 (`docs/keys.md` K3): ñ typed is two bytes
  -- in the field and the caret goes past both.
  if keys.printable(c) then
    self:insert(keys.text(c))
    self:changed()
    return true
  end

  self.anchor = nil
  return false
end

--
-- **Select-all, copy, cut and paste**: what is selected, or with nothing
-- selected the whole of it, as a field's copy always was; a paste goes in
-- at the caret like a typed character does.
--
function M:can_edit(kind)
  if kind == "copy" or kind == "cut" then
    return self.text ~= "" and not self.secret and (kind == "copy" or not self.read_only)
  end
  if kind == "selectall" then return self.text ~= "" end
  return not self.read_only
end

function M:edit(kind)
  self:within()

  if kind == "selectall" then
    if self.text == "" then return false end
    self.anchor, self.caret = 1, #self.text + 1
    return true
  end

  if kind == "copy" or kind == "cut" then
    if not self:can_edit(kind) then return false end
    if not clipboard(self).copy(self:selected() or self.text) then return false end

    if kind == "cut" then
      if not self:take_selection() then self.text, self.caret = "", 1 end
      self:changed()
    end

    return true
  end

  if kind == "paste" then
    if self.read_only then return false end

    local text = clipboard(self).paste()

    if not text or text == "" then return false end

    -- Several lines come in as one: each break a space, the ends trimmed
    -- (`docs/clipboard.md`, decision 5). The first line alone lost an
    -- address that had wrapped.
    text = text:gsub("\r?\n", " "):gsub("^%s+", ""):gsub("%s+$", "")
    self:insert(text)
    self:changed()
    return true
  end

  return false
end

--
-- **The place nearest `x`**, measured from the first character shown - the
-- field may be scrolled - and never inside a character. Past the last
-- character it is after the last character, which is what every text field
-- does and what nobody notices until it does not.
--
function M:place_at(x)
  self:within()

  local from = self.from or 1
  local at = from

  if x < 0 and from > 1 then return char_before(self.text, from) end

  while at <= #self.text do
    local after = char_after(self.text, at)
    local left = self:measured(self.text:sub(from, at - 1))
    local right = self:measured(self.text:sub(from, after - 1))

    if x < (left + right) / 2 then break end

    at = after
  end

  return at
end

--
-- **The press is the anchor, the drag is the caret**, as in `ui.editor`. A
-- second press soon after the first, at the same place, chooses the word
-- under it, and a third the whole line, as every desktop's field does.
-- `extend` - Shift held - keeps the anchor and moves the caret. `now` and
-- `again` are the counter's ticks and the double-click span in them;
-- `self.again` gives the span when the caller does not.
--
function M:press_at(at, extend, now, again)
  self:within()

  now = now or (sys and sys.ticks and sys.ticks()) or 0
  again = again or (self.again and self.again()) or 0

  if extend then
    self.anchor = self.anchor or self.caret
    self.caret, self.presses, self.pressed_at = at, 1, nil
    self.words = false
    return true
  end

  if self.pressed_at and now - self.pressed_at < again and at == self.pressed_place then
    self.presses = (self.presses or 1) + 1
  else
    self.presses = 1
  end

  self.pressed_at, self.pressed_place = now, at

  if self.presses == 2 then
    self:moved_by(function(buf) buf:word_at(1, at) end)
    self.words = true
  elseif self.presses >= 3 then
    self.anchor, self.caret = 1, #self.text + 1
    self.words = true
  else
    self.caret, self.anchor, self.words = at, at, false
  end

  return true
end

-- A drag with the button down: the caret follows, the anchor stays. Not
-- after a word or a line was chosen, which a drag would undo.
function M:drag_to(at)
  if self.words then return false end
  self.caret = at
  return true
end

function fieldedit.attach(v)
  for name, fn in pairs(M) do
    v[name] = fn
  end

  v.text = v.text or ""
  v.caret = v.caret or (#v.text + 1)
  return v
end

return fieldedit

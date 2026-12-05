-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Editing the line being typed, from the keys as they come (`docs/shell.md`,
-- *Line editing*).
--
--   left, right, Control-B, Control-F    a character
--   Alt-B, Alt-F, Control-left/right     a word
--   Home, End, Control-A, Control-E      the line's ends
--   Backspace, Delete, Control-D         a character, behind and under
--   Control-W, Alt-Backspace             the word behind
--   Control-U, Control-K                 everything behind, everything after
--   Control-Y                            what the last of those took
--   up, down, Control-P, Control-N       the lines before; with something
--                                        typed, only lines starting with it
--   Control-R                            search back; again for older
--   Tab, Tab                             complete; list what could follow
--   Control-L                            a clear screen, the line kept
--   Control-C                            abandon the line
--   Control-D on an empty line           the end of input
--
-- readline's keys, which bash, zsh's emacs mode and tcsh all share - so
-- the hands of anyone who has used any of them already know this.
--
-- **The console server edits a line already, and that is the reason this
-- exists.** It has backspace, thirty-two lines of up-arrow and nothing
-- else, by design: its comments say a cursor that moved would need a
-- terminal that knows what a cursor address is. This needs only `\b`,
-- which moves back one cell and draws nothing on both of the console's
-- sinks - the serial line has understood it since teletypes, and the
-- framebuffer's `kernel/console.c` was taught it - so a move left is
-- `\b`, a move right is the character there written again, and a change in
-- the middle is the rest of the line rewritten and walked back. That is
-- what readline does on a dumb terminal, and it is enough.
--
-- **What it cannot do is a line longer than the screen is wide**: `\b`
-- does not go back past the start of a row, so a line that has wrapped
-- edits correctly only at its end. Lines that long are rare at a prompt,
-- and `docs/shell.md` keeps the fix (a cursor-up the console would have to
-- learn) for when they are not.
--
-- Pure: bytes in, *actions* out - `{ "text", s }` to write, `{ "prompt" }`
-- to write the prompt again (after a listing, or Control-L) - and, when the
-- line is finished, what it was. History and completion come in as the
-- objects `history.lua` and a `complete(line, cursor)` function make, so
-- the host test types at it and reads the screen back.

local M = {}
M.__index = M

local function backs(n) return string.rep("\b", math.max(0, n)) end

--
-- **A character is a cell, whatever it is in bytes** (`docs/keys.md` K3):
-- the cursor is a byte offset that only ever sits between characters, and
-- every move, deletion and walk back on the screen counts characters - ñ is
-- two bytes and one `\b`.
--
local function cells(s) return utf8.len(s) or #s end

local function continuation(s, i)
  local b = s:byte(i)

  return b ~= nil and b >= 0x80 and b <= 0xBF
end

-- The character boundary before `pos`, and after it.
local function before(s, pos)
  pos = pos - 1
  while pos > 0 and continuation(s, pos + 1) do pos = pos - 1 end
  return math.max(pos, 0)
end

local function after(s, pos)
  pos = pos + 1
  while pos < #s and continuation(s, pos + 1) do pos = pos + 1 end
  return math.min(pos, #s)
end

--
-- opts.history   a `history.lua` list, or nil
-- opts.complete  function(line, cursor) -> what `complete.lua` returns
-- opts.columns   function(names) -> lines, for the second Tab's listing
--
function M.new(opts)
  local ed = setmetatable({ opts = opts or {} }, M)

  ed:reset()
  return ed
end

function M:reset()
  self.buf, self.pos = "", 0          -- the line and the cursor in it
  self.shown, self.shown_pos = "", 0  -- what the screen has after the prompt
  self.esc = nil                      -- nil, "esc", "csi" or "ss3"
  self.params = ""
  self.browse = nil                   -- { at, prefix, saved } while on history
  self.search = nil                   -- { query, at, saved, saved_pos }
  self.last_tab = false
end

--------------------------------------------------------------------------
-- The screen.
--------------------------------------------------------------------------

--
-- Make the screen show `new` with the cursor at `new_pos`, from whatever
-- it shows now, in the fewest bytes that stay simple: back to the first
-- character that differs, the rest written, the leftover blanked, and back
-- to the cursor.
--
function M:show(acts, new, new_pos)
  local old, old_pos = self.shown, self.shown_pos
  local same = 0

  while same < #old and same < #new and same < old_pos
        and old:sub(same + 1, same + 1) == new:sub(same + 1, same + 1) do
    same = same + 1
  end

  -- Back to where a character starts: two characters can share a first byte.
  while same > 0 and (continuation(new, same + 1) or continuation(old, same + 1)) do
    same = same - 1
  end

  local s = { backs(cells(old:sub(same + 1, old_pos))), new:sub(same + 1) }
  local pad = cells(old) - cells(new)

  if pad > 0 then s[#s + 1] = string.rep(" ", pad) end
  s[#s + 1] = backs(cells(new:sub(new_pos + 1)) + math.max(pad, 0))

  local text = table.concat(s)

  if text ~= "" then acts[#acts + 1] = { "text", text } end

  self.shown, self.shown_pos = new, new_pos
end

function M:set(acts, buf, pos)
  self.buf, self.pos = buf, pos
  self:show(acts, buf, pos)
end

--------------------------------------------------------------------------
-- Editing.
--------------------------------------------------------------------------

function M:insert(acts, s)
  self:set(acts, self.buf:sub(1, self.pos) .. s .. self.buf:sub(self.pos + 1),
           self.pos + #s)
end

-- Where the word before the cursor starts: blanks skipped, then the rest.
function M:word_back(from)
  local i = from

  while i > 0 and self.buf:sub(i, i):match("[%s/]") do i = i - 1 end
  while i > 0 and not self.buf:sub(i, i):match("[%s/]") do i = i - 1 end

  return i
end

function M:word_forward(from)
  local i, len = from, #self.buf

  while i < len and self.buf:sub(i + 1, i + 1):match("[%s/]") do i = i + 1 end
  while i < len and not self.buf:sub(i + 1, i + 1):match("[%s/]") do i = i + 1 end

  return i
end

function M:kill(acts, from, to)
  if to <= from then return end

  self.killed = self.buf:sub(from + 1, to)
  self:set(acts, self.buf:sub(1, from) .. self.buf:sub(to + 1), from)
end

--------------------------------------------------------------------------
-- History.
--------------------------------------------------------------------------

function M:history_up(acts)
  local h = self.opts.history
  if not h then return end

  local b = self.browse or { at = nil, prefix = self.buf, saved = self.buf }
  local n, line = h:prefix(b.prefix, b.at)

  if not n then return end

  b.at = n
  self.browse = b
  self:set(acts, line, #line)
end

function M:history_down(acts)
  local h = self.opts.history
  local b = self.browse
  if not (h and b and b.at) then return end

  local n = b.at + 1

  while n < h:next_number() do
    local line = h:get(n)

    if line:sub(1, #b.prefix) == b.prefix then
      b.at = n
      self:set(acts, line, #line)
      return
    end

    n = n + 1
  end

  -- Past the newest: back to the line that was being typed.
  self.browse = nil
  self:set(acts, b.saved, #b.saved)
end

--------------------------------------------------------------------------
-- Searching back, Control-R.
--------------------------------------------------------------------------

function M:search_show(acts)
  local s = self.search
  local match = s.at and self.opts.history:get(s.at) or ""
  local label = s.failed and "(failed search)`" or "(search)`"
  local text = label .. s.query .. "': " .. match

  self:show(acts, text, #label + #s.query)
end

function M:search_again(acts, older)
  local s = self.search
  local h = self.opts.history
  local before = older and s.at or nil
  local n = h:search(s.query, before)

  if n then
    s.at, s.failed = n, false
  elseif s.query ~= "" then
    s.failed = true
  end

  self:search_show(acts)
end

-- Leave the search with the line it found (or the one there was) to edit.
function M:search_accept(acts)
  local s = self.search
  local line = s.at and self.opts.history:get(s.at) or s.saved
  local pos = s.at and #line or s.saved_pos

  self.search = nil
  self:set(acts, line, pos)
end

function M:search_cancel(acts)
  local s = self.search

  self.search = nil
  self:set(acts, s.saved, s.saved_pos)
end

--------------------------------------------------------------------------
-- Tab.
--------------------------------------------------------------------------

function M:tab(acts, again)
  local complete = self.opts.complete
  if not complete then return end

  local r = complete(self.buf, self.pos)

  if not r then return end

  local current = self.buf:sub(r.start, r.stop)

  if r.insert ~= current then
    self:set(acts, self.buf:sub(1, r.start - 1) .. r.insert .. self.buf:sub(r.stop + 1),
             r.start - 1 + #r.insert)
    return "progress"
  end

  if not r.unique and again then
    local columns = self.opts.columns or function(names) return { table.concat(names, "  ") } end

    acts[#acts + 1] = { "text", self.buf:sub(self.pos + 1) .. "\n"
                                .. table.concat(columns(r.candidates), "\n") .. "\n" }
    acts[#acts + 1] = { "prompt" }
    self.shown, self.shown_pos = "", 0
    self:show(acts, self.buf, self.pos)
  end
end

--------------------------------------------------------------------------
-- Keys.
--------------------------------------------------------------------------

-- A sequence after ESC [ or ESC O, finished by `final`.
function M:sequence(acts, final, params)
  if self.search then self:search_accept(acts) end

  local first = tonumber(params:match("^(%d+)")) or 0
  local ctrl = params:match(";5$") ~= nil or params:match(";3$") ~= nil

  if final == "u" and first == 13 then return "enter" end

  if final == "A" then
    self:history_up(acts)
    return "browse"
  elseif final == "B" then
    self:history_down(acts)
    return "browse"
  elseif final == "C" then
    if ctrl then
      self:set(acts, self.buf, self:word_forward(self.pos))
    elseif self.pos < #self.buf then
      self:set(acts, self.buf, after(self.buf, self.pos))
    end
  elseif final == "D" then
    if ctrl then
      self:set(acts, self.buf, self:word_back(self.pos))
    elseif self.pos > 0 then
      self:set(acts, self.buf, before(self.buf, self.pos))
    end
  elseif final == "H" or (final == "~" and (first == 1 or first == 7)) then
    self:set(acts, self.buf, 0)
  elseif final == "F" or (final == "~" and (first == 4 or first == 8)) then
    self:set(acts, self.buf, #self.buf)
  elseif final == "~" and first == 3 then
    self:kill(acts, self.pos, after(self.buf, self.pos))
    self.killed = nil
  end
end

--
-- One byte. Returns nil while the line goes on, or "line", "eof" or
-- "cancel" when it ends.
--
function M:byte(acts, c)
  --
  -- **A character's UTF-8, gathered whole** and then typed as one: a lead
  -- byte says how many follow. A byte that fits none is dropped, as a byte
  -- past 127 always was.
  --
  if c >= 0x80 and not self.esc then
    if c >= 0xC2 and c <= 0xF4 then
      self.u8, self.u8_need = string.char(c), (c >= 0xF0 and 4 or (c >= 0xE0 and 3 or 2))
    elseif c <= 0xBF and self.u8 then
      self.u8 = self.u8 .. string.char(c)
    else
      self.u8 = nil
    end

    if self.u8 and #self.u8 == self.u8_need then
      local ch = self.u8

      self.u8 = nil

      if utf8.len(ch) then
        if self.search then
          self.search.query = self.search.query .. ch
          self.search.at, self.search.failed = nil, false
          self:search_again(acts, false)
        else
          self:insert(acts, ch)
        end
      end
    end

    return
  end

  self.u8 = nil

  -- Inside an escape sequence: parameters, then one final byte.
  if self.esc == "esc" then
    if c == 91 then self.esc, self.params = "csi", "" return end   -- [
    if c == 79 then self.esc, self.params = "ss3", "" return end   -- O

    self.esc = nil

    if self.search then self:search_accept(acts) end

    if c == 98 then                                       -- Alt-B
      self:set(acts, self.buf, self:word_back(self.pos))
    elseif c == 102 then                                  -- Alt-F
      self:set(acts, self.buf, self:word_forward(self.pos))
    elseif c == 127 or c == 8 then                        -- Alt-Backspace
      self:kill(acts, self:word_back(self.pos), self.pos)
    end

    return
  end

  if self.esc == "csi" or self.esc == "ss3" then
    if self.esc == "csi" and c >= 0x20 and c <= 0x3f then
      self.params = self.params .. string.char(c)
      return
    end

    self.esc = nil

    if c >= 0x40 and c <= 0x7e then
      local what = self:sequence(acts, string.char(c), self.params)

      if what == "enter" then return self:byte(acts, 13) end
      if what ~= "browse" then self.browse = nil end
      return
    end
    -- Cut short by a byte that ends no sequence: that byte is a key.
  end

  if c == 27 then self.esc = "esc" return end

  -- Control-R's own keys.
  if self.search then
    local s = self.search

    if c == 18 then
      self:search_again(acts, true)
      return
    elseif c == 7 or c == 3 then                          -- Control-G, -C
      self:search_cancel(acts)
      return
    elseif c == 8 or c == 127 then
      s.query = s.query:sub(1, before(s.query, #s.query))
      s.at, s.failed = nil, false
      self:search_again(acts, false)
      return
    elseif c >= 32 and c < 127 then
      s.query = s.query .. string.char(c)
      self:search_again(acts, false)
      return
    end

    self:search_accept(acts)
    -- and the key does what it does.
  end

  local was_tab = self.last_tab

  self.last_tab = false

  if c ~= 16 and c ~= 14 then self.browse = nil end

  if c == 13 or c == 10 then
    acts[#acts + 1] = { "text", self.buf:sub(self.pos + 1) .. "\n" }
    return "line"
  elseif c == 3 then
    acts[#acts + 1] = { "text", self.buf:sub(self.pos + 1) .. "^C\n" }
    return "cancel"
  elseif c == 4 then
    if self.buf == "" then return "eof" end
    self:kill(acts, self.pos, after(self.buf, self.pos))
    self.killed = nil
  elseif c == 1 then
    self:set(acts, self.buf, 0)
  elseif c == 5 then
    self:set(acts, self.buf, #self.buf)
  elseif c == 2 then
    if self.pos > 0 then self:set(acts, self.buf, before(self.buf, self.pos)) end
  elseif c == 6 then
    if self.pos < #self.buf then self:set(acts, self.buf, after(self.buf, self.pos)) end
  elseif c == 8 or c == 127 then
    if self.pos > 0 then
      local at = before(self.buf, self.pos)

      self:set(acts, self.buf:sub(1, at) .. self.buf:sub(self.pos + 1), at)
    end
  elseif c == 11 then
    self:kill(acts, self.pos, #self.buf)
  elseif c == 21 then
    self:kill(acts, 0, self.pos)
  elseif c == 23 then
    self:kill(acts, self:word_back(self.pos), self.pos)
  elseif c == 25 then
    if self.killed then self:insert(acts, self.killed) end
  elseif c == 16 then
    self:history_up(acts)
  elseif c == 14 then
    self:history_down(acts)
  elseif c == 18 then
    if self.opts.history then
      self.search = { query = "", at = nil, saved = self.buf, saved_pos = self.pos }
      self:search_show(acts)
    end
  elseif c == 12 then
    acts[#acts + 1] = { "text", string.rep("\n", 50) }
    acts[#acts + 1] = { "prompt" }
    self.shown, self.shown_pos = "", 0
    self:show(acts, self.buf, self.pos)
  elseif c == 9 then
    -- A Tab that put nothing in makes the next one list what could.
    self.last_tab = self:tab(acts, was_tab) ~= "progress"
  elseif c >= 32 and c < 127 then
    self:insert(acts, string.char(c))
  end
end

--
-- Bytes, as many as arrived. The actions to carry out, and - when a line
-- ended in them - { line = text }, { eof = true } or { cancel = true }. A
-- byte after the end of a line is kept for the next one: a paste of two
-- lines is two lines.
--
function M:feed(bytes)
  local acts = {}

  self.pending = (self.pending or "") .. bytes

  while #self.pending > 0 do
    local c = self.pending:byte(1)

    self.pending = self.pending:sub(2)

    -- A Return sent as CR LF (a serial terminal, telnet) is one Return:
    -- the LF after a CR that ended a line is not a second, empty line.
    local after_cr = self.after_cr

    self.after_cr = false

    local ended = not (after_cr and (c == 10 or c == 0)) and self:byte(acts, c)

    if ended then
      local line = self.buf

      self:reset()
      self.after_cr = (c == 13)

      if ended == "line" then return acts, { line = line } end
      if ended == "eof" then return acts, { eof = true } end
      return acts, { cancel = true, line = "" }
    end
  end

  return acts, nil
end

-- Whether bytes are waiting from a feed that ended a line.
function M:has_pending()
  return self.pending ~= nil and #self.pending > 0
end

return M

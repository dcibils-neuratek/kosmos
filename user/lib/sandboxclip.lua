-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Copy and paste of text between Kosmos and a sandbox's guest, by the
-- window that shows it. The guest's script (`tools/alpine.py`) answers on
-- its clipboard line, whose bytes are in the screen region's two rings
-- (`user/include/vmmscreen.h`).
--
--   local clip = sandboxclip.new{ screen = screen, on_error = fn }
--   clip:tick()                every pass, before the events
--   clip:event(ev)             each event, in place of `screen:event`
--
-- Kosmos's text goes in when a paste is pressed there, and the paste waits
-- for it. The guest's text comes out just after a copy is pressed there.

local wmproto = use("/Kosmos/Libraries/wmproto.lua")
local compress = use("/Kosmos/Kits/compress")

local sandboxclip = {}
local Clip = {}
Clip.__index = Clip

sandboxclip.MOST = 1024 * 1024          -- the longest text carried, in bytes

local ITEM, RING = 1020, 16 + 32 * 1024
local PIECE = 3000                      -- bytes a line in, a multiple of 3
local OUT_PIECE = 12288                 -- bytes a piece out, as the script has it
local KEY = { c = 46, x = 45, v = 47, insert = 110 }
local CTRL, SHIFT = { [29] = true, [97] = true }, { [42] = true, [54] = true }

local hz = (sys.info() or {}).counter_hz or 62500000

-- Options: `screen`, the `sandboxscreen` whose guest it is; `on_error(text)`,
-- told what could not be copied; `on_say(text)`, told what was.
function sandboxclip.new(o)
  local self = setmetatable({ screen = o.screen, on_error = o.on_error or function() end,
                              on_say = o.on_say or function() end }, Clip)

  self:restart()
  return self
end

-- Forgets the last guest: a new one has its own region and says "ready".
function Clip:restart()
  self.region, self.ready = self.screen.region, false
  self.unsent, self.sent, self.heard = "", 0, ""
  self.serial, self.text = nil, nil     -- what both sides last had
  self.held, self.wait_until = nil, nil -- events kept until the text is in
  self.ask_at, self.asked_until, self.getting = nil, nil, nil
  self.ctrl, self.shift, self.menu = false, false, false
end

-- Writes what is unsent, as far as the ring has room.
function Clip:push()
  while self.sent < #self.unsent do
    local part = self.unsent:sub(self.sent + 1, self.sent + ITEM)
    local item = string.pack("<I4", #part) .. part .. ("\0"):rep(ITEM - #part)

    if not sys.ring_push(self.region.cap, self.region.clip, item) then return end
    self.sent = self.sent + #part
  end

  self.unsent, self.sent = "", 0
end

function Clip:say(line)
  self.unsent = self.unsent .. line .. "\n"
end

-- Kosmos's text for the guest, unless the guest has it already. Returns
-- true if it was sent, and events are then held.
function Clip:give()
  local holds = wmproto.clip_kinds()
  local size = holds and (holds.sizes or {}).text

  if not size or holds.serial == self.serial then return false end

  if size > sandboxclip.MOST then
    self.on_error("Text over 1 MB can't be pasted here")
    return false
  end

  local text = wmproto.paste()

  if not text or text == "" then return false end

  local lines = {}

  for at = 1, #text, PIECE do
    lines[#lines + 1] = "+" .. compress.base64(text:sub(at, at + PIECE - 1)) .. "\n"
  end

  self.unsent = self.unsent .. table.concat(lines) .. "=\n"
  self.serial, self.text = holds.serial, text
  self.held, self.wait_until = {}, sys.ticks() + (4 + #text // 50000) * hz
  self.done = false
  self.on_say(("gave %d bytes"):format(#text))
  return true
end

-- The guest's text, whole: Kosmos's clipboard now, unless both have it.
-- After a menu, text already known is left: the choice may not have been Copy.
function Clip:took(text)
  local holds = wmproto.clip_kinds()

  if text == "" or text == self.text
     and (self.by_menu or holds and holds.serial == self.serial) then
    return
  end

  local _, serial = wmproto.copy_kinds{ text = text }

  if serial then
    self.serial, self.text = serial, text
    self.on_say(("took %d bytes"):format(#text))
  end
end

-- One line of the guest's.
function Clip:line(line)
  local size = math.tointeger(tonumber(line:match("^size%s+(%d+)$") or ""))

  if line == "ready" then
    self.ready = true
    self.on_say("ready")
  elseif line == "ok" then
    self.done = true
  elseif size and self.asked_until then
    self.asked_until = nil

    if size > sandboxclip.MOST then
      self.on_error("Text over 1 MB can't be copied to Kosmos")
    elseif size > 0 then
      self.getting = { size = size, got = 0 }
      self:say("<0")
    end
  elseif line:sub(1, 1) == ":" and self.getting then
    local g = self.getting
    local piece = compress.unbase64(line:sub(2)) or ""

    g[#g + 1], g.got = piece, g.got + #piece

    if g.got >= g.size or #piece == 0 then
      self.getting = nil
      if g.got == g.size then self:took(table.concat(g)) end
    else
      self:say("<" .. g.got // OUT_PIECE)
    end
  end
end

-- Bytes of the guest's: each line they end, and the rest kept.
function Clip:hear(bytes)
  local from = 1

  while true do
    local at = bytes:find("\n", from, true)

    if not at then break end

    local line = self.heard .. bytes:sub(from, at - 1)

    self.heard, from = "", at + 1
    self:line(line)
  end

  self.heard = self.heard .. bytes:sub(from)
end

-- A pass's work: the lines both ways, the question after a copy, and the
-- events held for a paste, once the guest has the text.
function Clip:tick()
  if self.region ~= self.screen.region then self:restart() end
  if not (self.region and self.region.clip and self.screen.live) then return end

  while true do
    local item = sys.ring_take(self.region.cap, self.region.clip + RING)

    if not item then break end
    self:hear(item:sub(5, 4 + math.min(ITEM, (string.unpack("<I4", item)))))
  end

  local now = sys.ticks()

  if self.ask_at and now >= self.ask_at and not self.held then
    self.ask_at, self.asked_until = nil, now + 10 * hz
    self.getting = nil
    self:say("?")
  end

  if self.asked_until and now > self.asked_until then self.asked_until = nil end

  if self.held and (self.done or now >= self.wait_until) then
    local held = self.held

    -- Not there in time: the first event is the one that pastes, and it is
    -- dropped, since the guest would paste what it had before.
    if not self.done then
      table.remove(held, 1)
      self.serial = nil
      self.on_error("The text couldn't be pasted here")
    end

    self.held, self.wait_until = nil, nil
    for _, ev in ipairs(held) do self:event(ev) end
  end

  self:push()
end

-- Asks for the guest's text in a moment, once its program has copied it.
function Clip:ask(by_menu)
  self.by_menu, self.ask_at = by_menu, sys.ticks() + hz * 3 // 10
end

-- An event of the window's, for the guest: a copy or a paste seen to, and
-- the event passed on, or kept until the text it pastes is there.
function Clip:event(ev)
  if self.held then
    self.held[#self.held + 1] = ev
    return true
  end

  if self.ready and ev.type == "rawkey" and ev.code then
    local code = ev.code

    if CTRL[code] then
      self.ctrl = ev.down
    elseif SHIFT[code] then
      self.shift = ev.down
    elseif ev.down and (self.ctrl and code == KEY.v or self.shift and code == KEY.insert) then
      if self:give() then return self:event(ev) end
    elseif ev.down and self.ctrl and (code == KEY.c or code == KEY.x or code == KEY.insert) then
      self:ask(false)
    end
  elseif self.ready and ev.type == "mouse" and not ev.menu then
    -- The right button opens the guest's own menu, with Copy and Paste in it.
    if ev.action == "press" and ev.button == "right" then
      self.menu = true
      if self:give() then return self:event(ev) end
    elseif ev.action == "release" and self.menu and (ev.button or "left") == "left" then
      self.menu = false
      self:ask(true)
    end
  end

  return self.screen:event(ev)
end

return sandboxclip

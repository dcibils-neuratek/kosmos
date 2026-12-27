-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A stream of server-sent events, read as it arrives: what a model service
-- answers in. Fed text in whatever pieces it came.
--
--   local stream = sse.new(function(data, name) end)
--   stream:feed(text)        -- nil and why when an event is too long
--
-- `data` is an event's lines joined, and `name` its `event:` or "message".
-- Comments, `id:` and `retry:` are passed over.

local sse = {}

local LONGEST = 8 * 1024 * 1024       -- bytes in one event

local stream = {}
stream.__index = stream

function sse.new(on_event)
  return setmetatable({ on_event = on_event, piece = {}, data = {}, size = 0, first = true }, stream)
end

function stream:line(text)
  if self.first then
    text, self.first = text:gsub("^\u{feff}", ""), false
  end

  if text == "" then
    local data, name = self.data, self.name

    self.data, self.name, self.size = {}, nil, 0
    if #data > 0 then self.on_event(table.concat(data, "\n"), name or "message") end
    return
  end

  local field, value = text:match("^([^:]*): ?(.*)$")

  if not field then field, value = text, "" end
  if field == "data" then self.data[#self.data + 1] = value end
  if field == "event" and value ~= "" then self.name = value end
end

function stream:feed(text)
  local at = 1

  -- A line's end may be cut in two, its CR in one piece and its LF here.
  if self.after_cr and text:sub(1, 1) == "\n" then at = 2 end
  if text ~= "" then self.after_cr = false end

  while true do
    local e = text:find("[\r\n]", at)

    self.size = self.size + (e or #text + 1) - at
    if self.size > LONGEST then return nil, "an event longer than 8 MB" end

    self.piece[#self.piece + 1] = text:sub(at, (e or 0) - 1)
    if not e then return true end

    local line = table.concat(self.piece)

    if text:byte(e) == 13 then
      if e == #text then self.after_cr = true
      elseif text:byte(e + 1) == 10 then e = e + 1 end
    end

    self.piece, at = {}, e + 1
    self:line(line)
  end
end

return sse

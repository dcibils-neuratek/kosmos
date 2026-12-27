-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- An invitation to a chat server (`docs/irc.md` S3): one line that the
-- Servers window writes and Chat reads.
--
--   invitation.make{ host =, port =, name =, certificate =, rooms =, people = }
--   invitation.read(text)  -> the same table, or nil and why
--
--   kosmos-chat://192.168.1.40:6697/Studio?certificate=<64 hex>&rooms=studio,office
--
-- `people` says the server lets in only the people it lists, each with a
-- password of their own. The password is never in the line.

local M = {}

local function out(s)
  return (tostring(s):gsub("[^%w%-%._~]", function(c) return ("%%%02X"):format(c:byte()) end))
end

local function back(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

function M.make(t)
  local rooms = {}

  for _, name in ipairs(t.rooms or {}) do rooms[#rooms + 1] = out((name:gsub("^#", ""))) end

  return ("kosmos-chat://%s:%d/%s?certificate=%s"):format(t.host, t.port or 6697, out(t.name), t.certificate)
         .. (#rooms > 0 and "&rooms=" .. table.concat(rooms, ",") or "")
         .. (t.people and "&people=1" or "")
end

function M.read(text)
  local line = tostring(text or ""):match("kosmos%-chat://%S+")

  if not line then return nil, "that is not an invitation" end

  local host, port, name, rest = line:match("^kosmos%-chat://([%w%-%.]+):(%d+)/([^?]*)%?(%S*)$")
  local t = { host = host, port = math.tointeger(tonumber(port or "")), name = name and back(name), rooms = {} }

  for key, value in (rest or ""):gmatch("([^&=]+)=([^&]*)") do
    if key == "certificate" then
      t.certificate = value:lower():match("^%x+$")
    elseif key == "people" then
      t.people = value == "1"
    elseif key == "rooms" then
      for room in value:gmatch("[^,]+") do
        room = "#" .. back(room)
        if room:match("^#[^%s,%c]+$") and #room <= 50 then t.rooms[#t.rooms + 1] = room end
      end
    end
  end

  if not host or not t.port or t.port < 1 or t.port > 65535 or t.name == "" or #t.name > 64
     or t.name:find("[/%c]") or t.name:sub(1, 1) == "." or not t.certificate or #t.certificate ~= 64 then
    return nil, "this invitation is incomplete: ask for it again"
  end

  return t
end

return M

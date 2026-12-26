-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Internet radio stations: a station's playlist file read, and the list of
-- stations a person keeps.
--
--   local stations = use("/Kosmos/Libraries/stations.lua")
--   stations.read(text)          -> { { address =, name = }, ... } from an
--                                   .m3u or a .pls, empty when there are none
--   stations.is_list(type, path) -> whether an answer is such a file
--   stations.pack(list)          -> the kept list as text
--   stations.unpack(text)        -> the list again
--
-- Nothing here reads a file or the network, so it is tested on the Mac.

local stations = {}

local function trimmed(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function is_address(s)
  return s:match("^[Hh][Tt][Tt][Pp][Ss]?://[^%s/]+%S*$") ~= nil
end

-- A .pls: FileN and TitleN, in the order of their numbers.
local function read_pls(text)
  local files, titles, order = {}, {}, {}
  for line in text:gmatch("[^\r\n]+") do
    local key, n, value = line:match("^%s*(%a+)(%d+)%s*=%s*(.-)%s*$")
    key, n = key and key:lower(), tonumber(n)
    if key == "file" and is_address(value) then
      if not files[n] then order[#order + 1] = n end
      files[n] = value
    elseif key == "title" and value ~= "" then
      titles[n] = value
    end
  end
  table.sort(order)
  local list = {}
  for _, n in ipairs(order) do list[#list + 1] = { address = files[n], name = titles[n] } end
  return list
end

-- An .m3u: an address a line, its name in the #EXTINF line before it.
local function read_m3u(text)
  local list, name = {}, nil
  for line in text:gmatch("[^\r\n]+") do
    line = trimmed(line)
    if line:sub(1, 8):upper() == "#EXTINF:" then
      name = line:match(",%s*(.+)$")
    elseif line:sub(1, 1) ~= "#" and line ~= "" then
      if is_address(line) then list[#list + 1] = { address = line, name = name } end
      name = nil
    end
  end
  return list
end

function stations.read(text)
  text = text:gsub("^\xEF\xBB\xBF", "")
  if text:match("^%s*%[[Pp][Ll][Aa][Yy][Ll][Ii][Ss][Tt]%]") then return read_pls(text) end
  return read_m3u(text)
end

function stations.is_list(content_type, path)
  local kind = (content_type or ""):lower()
  if kind:find("mpegurl", 1, true) or kind:find("scpls", 1, true) then return true end
  if kind:find("^audio/") or kind:find("^application/ogg") then return false end
  local ending = (path or ""):gsub("[?#].*$", ""):lower():match("%.(%w+)$")
  return ending == "m3u" or ending == "m3u8" or ending == "pls"
end

-- The kept list: a station a line, its address, name, kind and what it sends
-- with tabs between them, so none may hold a tab or a line's end.
function stations.pack(list)
  local lines = { "kosmos stations 1" }
  for _, s in ipairs(list) do
    local parts = { (s.address:gsub("%c", "")) }
    for i, field in ipairs({ "name", "kind", "sends" }) do
      parts[i + 1] = (s[field] or ""):gsub("%c", " ")
    end
    lines[#lines + 1] = table.concat(parts, "\t")
  end
  return table.concat(lines, "\n") .. "\n"
end

function stations.unpack(text)
  local list = {}
  if not text or not text:match("^kosmos stations 1\n") then return list end
  for line in text:gmatch("[^\n]+") do
    local address, name, kind, sends = line:match("^([^\t]+)\t([^\t]*)\t([^\t]*)\t([^\t]*)$")
    local function said(s) return s ~= "" and s or nil end
    if address and is_address(address) then
      list[#list + 1] = { address = address, name = said(name), kind = said(kind), sends = said(sends) }
    end
  end
  return list
end

return stations

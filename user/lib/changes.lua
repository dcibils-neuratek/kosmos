-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What changed in each version, in words a person reads (`docs/welcome.md`
-- 2.3): the one door to the changes files.
--
--   local changes = use("/Kosmos/Libraries/changes.lua")
--   changes.of("0.12.241")        { "Maps: search from the top of the window.", ... }
--   changes.since("0.12.230")     { { version = "0.12.248", lines = {...} }, ... }
--   changes.about("Mail")         every version with a Mail line, only those lines
--   changes.newest()              "0.12.248", the newest version written
--   changes.parse(text)           the same list, from a file's text
--   changes.compare(a, b)         -1, 0 or 1, as versions go
--
-- The files are written by hand, one per minor version, in the tree as
-- `user/changes/0.12.txt` and in the image as
-- `/Kosmos/Documentation/changes/0.12.txt`: a version alone on a line, a
-- line for each change a person can see, a blank line between versions,
-- newest first. Each line starts with what it is about - "Mail:" - so a
-- page can group them and Packages can pick out one package's.
--
-- Welcome's What's new is the first user; Packages, About and a release's
-- notes read the same files, so nothing is written twice. Newest first in
-- every list returned. Text and tables, read when asked: Lua.
--

local changes = {}

-- "0.12.241" as numbers, or nil when it is not a version.
local function parts(v)
  local a, b, c = tostring(v or ""):match("^%s*(%d+)%.(%d+)%.(%d+)")

  if not a then return nil end
  return { tonumber(a), tonumber(b), tonumber(c) }
end

function changes.compare(x, y)
  local a, b = parts(x), parts(y)

  if not a or not b then return 0 end

  for i = 1, 3 do
    if a[i] ~= b[i] then return a[i] < b[i] and -1 or 1 end
  end

  return 0
end

-- A file's text as versions, each with its lines, in the file's order.
-- A line before any version, or a version with no lines, is dropped.
function changes.parse(text)
  local out, at = {}, nil

  for line in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
    line = line:gsub("\r$", ""):gsub("^%s+", ""):gsub("%s+$", "")

    if line:match("^%d+%.%d+%.%d+$") then
      at = { version = line, lines = {} }
      out[#out + 1] = at
    elseif line ~= "" and at then
      at.lines[#at.lines + 1] = line
    end
  end

  for i = #out, 1, -1 do
    if #out[i].lines == 0 then table.remove(out, i) end
  end

  return out
end

-- Where the files are read from: the image's own, by name. A table of
-- texts can stand in, for a test on the host: `changes.source = {
-- ["0.12"] = "..." }`.
changes.source = nil

local function file_of(minor)
  if type(changes.source) == "table" then return changes.source[minor] end
  if sys and sys.asset then return sys.asset("tutorial/changes/" .. minor .. ".txt") end
  return nil
end

-- The minors there are files for, newest first: from this build's down to
-- the first, which a gap does not stop.
local function minors()
  local out = {}

  if type(changes.source) == "table" then
    for m in pairs(changes.source) do out[#out + 1] = m end
  else
    local b = sys and sys.build and sys.build() or {}
    local v = parts(b.version) or { 0, 12, 0 }

    for major = v[1], 0, -1 do
      for minor = (major == v[1] and v[2] or 40), 0, -1 do
        out[#out + 1] = major .. "." .. minor
      end
    end
  end

  table.sort(out, function(a, b) return changes.compare(a .. ".0", b .. ".0") > 0 end)
  return out
end

-- Every version written, newest first.
function changes.all()
  local out = {}

  for _, m in ipairs(minors()) do
    local text = file_of(m)

    if type(text) == "string" then
      for _, v in ipairs(changes.parse(text)) do out[#out + 1] = v end
    end
  end

  table.sort(out, function(a, b) return changes.compare(a.version, b.version) > 0 end)
  return out
end

function changes.newest()
  local v = changes.all()[1]

  return v and v.version or nil
end

-- One version's lines, or an empty list.
function changes.of(version)
  for _, v in ipairs(changes.all()) do
    if changes.compare(v.version, version) == 0 and v.version == version then return v.lines end
  end

  return {}
end

-- Every version newer than `version`, newest first; all of them when
-- `version` is nil or not one.
function changes.since(version)
  local out = {}

  for _, v in ipairs(changes.all()) do
    if not parts(version) or changes.compare(v.version, version) > 0 then out[#out + 1] = v end
  end

  return out
end

-- The versions with a line about `name` - "Mail" - and only those lines,
-- each without its "Mail: ".
function changes.about(name)
  local out, prefix = {}, tostring(name or "") .. ":"

  for _, v in ipairs(changes.all()) do
    local lines = {}

    for _, line in ipairs(v.lines) do
      if line:sub(1, #prefix) == prefix then
        lines[#lines + 1] = (line:sub(#prefix + 1):gsub("^%s+", ""))
      end
    end

    if #lines > 0 then out[#out + 1] = { version = v.version, lines = lines } end
  end

  return out
end

-- What a line is about, and the rest: "Mail", "send a message later."
function changes.split(line)
  local what, rest = tostring(line or ""):match("^([^:]+):%s*(.*)$")

  if not what then return nil, line end
  return what, rest
end

return changes

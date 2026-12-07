-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What changed in each version, in words a person reads (`docs/welcome.md`
-- 2.3 and *What's New, redesigned*): the one door to the changes files.
--
--   local changes = use("/Kosmos/Libraries/changes.lua")
--   changes.of("0.12.241")        { "Maps: Search from the top of the window", ... }
--   changes.since("0.12.230")     { { version = "0.12.248", date = ..., entries = {...},
--                                     lines = {...} }, ... }
--   changes.about("Mail")         every version with a Mail line, only those lines
--   changes.newest()              "0.12.248", the newest version written
--   changes.parse(text)           the same list, from a file's text
--   changes.compare(a, b)         -1, 0 or 1, as versions go
--   changes.grouped(since, opts)  what came after `since` by application,
--                                 and the earlier updates by day or month
--
-- The files are written by hand, one per minor version, in the tree as
-- `user/changes/0.12.txt` and in the image as
-- `/Kosmos/Documentation/changes/0.12.txt`, newest first:
--
--   0.12.291  6 December 2026
--   new Weather: The weather where you are and in the places you keep
--       Right now, the next two days hour by hour, and the next ten days.
--   better Mail: A new message opens at once  [open mail]
--   inside Drives: Partition tables read more carefully
--
-- A version and its date on a line (`make bump` writes both), then an
-- entry per change: its kind - `new` (a new application), `better`
-- (anything a person can see got better), `inside` (under the hood) -
-- what it is about, a colon and a one-line headline, `[open program:args]`
-- at the end when the name is not an application's, and its longer words
-- on the indented lines under it. A line with no kind word reads as
-- `better`, its whole self the headline, so the versions written before
-- the kinds still show. A blank line between versions.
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

changes.KINDS = { new = true, better = true, inside = true }

-- "6 December 2026" as numbers, or nil.
local MONTHS = { january = 1, february = 2, march = 3, april = 4, may = 5, june = 6,
                 july = 7, august = 8, september = 9, october = 10, november = 11,
                 december = 12 }

function changes.date_parts(date)
  local d, month, y = tostring(date or ""):match("^(%d+)%s+(%a+)%s+(%d+)$")
  local m = month and MONTHS[month:lower()]

  if not m then return nil end
  return tonumber(y), m, tonumber(d)
end

-- Days since 1 January 1970 of a date, for counting between two.
function changes.day_number(y, m, d)
  if not y then return nil end
  y = (m <= 2) and (y - 1) or y

  local era = (y >= 0 and y or y - 399) // 400
  local yoe = y - era * 400
  local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
  local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy

  return era * 146097 + doe - 719468
end

-- One entry from its line: { kind, about, headline, open }.
local function entry_of(line)
  local kind, about, headline = line:match("^(%a+)%s+([^:]+):%s*(.*)$")

  if not (kind and changes.KINDS[kind]) then
    kind = "better"
    about, headline = line:match("^([^:]+):%s*(.*)$")
    if not about then headline = line end
  end

  local open

  headline = headline:gsub("%s*%[open%s+([^%]]+)%]%s*$", function(o)
    open = o:match("^%s*(.-)%s*$")
    return ""
  end)

  -- The old lines start small after their colon: "Maps: search from...".
  headline = headline:gsub("^%l", string.upper)

  return { kind = kind, about = about and about:match("^%s*(.-)%s*$") or nil,
           headline = headline, open = open }
end

-- A file's text as versions, each with its entries and its lines, in the
-- file's order. A line before any version, or a version with no lines, is
-- dropped - which is what `make bump`'s empty heading at the top is.
function changes.parse(text)
  local out, at, last = {}, nil, nil

  for each in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
    local raw = each:gsub("\r$", "")

    local line = raw:gsub("^%s+", ""):gsub("%s+$", "")
    local v, date = raw:match("^(%d+%.%d+%.%d+)%s*(.-)%s*$")

    if v then
      at = { version = v, date = date ~= "" and date or nil, entries = {}, lines = {} }
      out[#out + 1] = at
      last = nil
    elseif line == "" then
      last = nil
    elseif raw:match("^%s") and last then
      last.words = last.words and (last.words .. " " .. line) or line
    elseif at then
      last = entry_of(line)
      last.version, last.date = at.version, at.date
      at.entries[#at.entries + 1] = last
      at.lines[#at.lines + 1] = last.about and (last.about .. ": " .. last.headline) or last.headline
    end
  end

  for i = #out, 1, -1 do
    if #out[i].entries == 0 then table.remove(out, i) end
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

-- Entries as rows, one per application, newest first: the order of each
-- one's newest change. `keep(entry)` chooses which entries are rows.
local function rows_of(versions, keep)
  local rows, by = {}, {}

  for _, v in ipairs(versions) do
    for _, e in ipairs(v.entries) do
      if keep(e) then
        local key = e.about or e.headline
        local r = by[key]

        if not r then
          r = { about = e.about, kind = e.kind, entries = {}, open = nil }
          by[key] = r
          rows[#rows + 1] = r
        end

        r.entries[#r.entries + 1] = e
        if e.kind == "new" then r.kind = "new" end
        if e.open and not r.open then r.open = e.open end
      end
    end
  end

  return rows
end

local function count_entries(rows)
  local n = 0

  for _, r in ipairs(rows) do n = n + #r.entries end
  return n
end

--
-- **What What's New draws** (`docs/welcome.md`, *What's New, redesigned*):
-- everything after `since` as one group, however many versions it took -
-- its new applications (`fresh`), the rest a row per application
-- (`rows`), and what is under the hood (`hood`), folded unless
-- `opts.hood` asks for it among the rows; then the earlier versions, a
-- group a day for `opts.days` (28) before `opts.today`, a day number, and
-- a group a month before that. `since` nil or empty is a first look:
-- nothing is new then. `count` is the changes a person can see, which is
-- what the sidebar's count says.
--
function changes.grouped(since, opts)
  opts = opts or {}

  local new_versions, older = {}, {}
  local first_look = not parts(since)

  for _, v in ipairs(changes.all()) do
    if not first_look and changes.compare(v.version, since) > 0 then
      new_versions[#new_versions + 1] = v
    else
      older[#older + 1] = v
    end
  end

  local function visible(e) return e.kind ~= "inside" or opts.hood end

  local fresh = rows_of(new_versions, function(e) return e.kind == "new" end)
  local is_fresh = {}

  for _, r in ipairs(fresh) do is_fresh[r.about or ""] = true end

  local new = {
    versions = new_versions,
    fresh = fresh,
    rows = rows_of(new_versions, function(e)
      return visible(e) and e.kind ~= "new" and not is_fresh[e.about or ""]
    end),
    hood = opts.hood and {} or rows_of(new_versions, function(e) return e.kind == "inside" end),
    newest = new_versions[1] and new_versions[1].version or nil,
    oldest = new_versions[#new_versions] and new_versions[#new_versions].version or nil,
    date = new_versions[1] and new_versions[1].date or nil,
  }

  -- A new application's other changes in the same update go on its card.
  for _, r in ipairs(fresh) do
    local more = rows_of(new_versions, function(e)
      return e.about == r.about and e.kind == "better"
    end)[1]

    if more then
      for _, e in ipairs(more.entries) do r.entries[#r.entries + 1] = e end
    end
  end

  new.count = count_entries(new.fresh) + count_entries(new.rows)
  new.hood_count = count_entries(new.hood)

  -- The earlier versions, by day and then by month.
  local earlier, at = {}, nil
  local days = opts.days or 28

  for _, v in ipairs(older) do
    local y, m, d = changes.date_parts(v.date)
    local n = changes.day_number(y, m, d)
    local key, month

    if not y then
      key = "undated"
    elseif opts.today and n and opts.today - n >= days then
      key, month = ("%04d-%02d"):format(y, m), true
    else
      key = ("%04d-%02d-%02d"):format(y, m, d)
    end

    if not at or at.key ~= key then
      at = { key = key, year = y, month_of = m, day = d, day_number = n, by_month = month,
             versions = {} }
      earlier[#earlier + 1] = at
    end

    at.versions[#at.versions + 1] = v
  end

  for _, g in ipairs(earlier) do
    g.rows = rows_of(g.versions, visible)
    g.count = count_entries(g.rows)
  end

  return { new = new, earlier = earlier }
end

return changes

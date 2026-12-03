-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- A mailbox's index: a line for each message kept, in one file beside the
-- messages, so a mailbox of 10,000 is opened with one read and no
-- `getattr` (`docs/mailrework.md` R4, decision 4).
--
--   local index = use("/Kosmos/Libraries/mailindex.lua")
--   index.parse(text)                  -> entries, or nil and why
--   index.format(entries)              -> the file's text, by UID
--   index.read(folder)                 -> entries, or nil and why
--   local ix = index.open(folder)      `maild`'s copy, kept in memory:
--   ix:get(uid)  ix:put(entry)  ix:remove(uid)  ix:entries()
--   ix:thread_of_id(message_id)        the key a kept message has
--   ix:save()                          written when something changed
--
-- **One copy of the format**, here, which `maild` writes and the window
-- reads: two that agreed only by being written the same way would drift
-- the first time a field was added.
--
-- **What a line says** is what the list draws and what grouping needs, the
-- same names as the message's attributes (`maild`'s `facts`), so a row read
-- from the index is a row whose facts are already known:
--
--   uid  date  flags  attachments  thread  id  from  from_address
--   subject  preview
--
-- separated by tabs, `flags` as letters - `s` seen, `f` flagged, `a`
-- answered, `p` partial (only its head is kept; the body comes when it is
-- opened, `docs/mailrework.md` R4's Load Older). A tab, a line's end or a
-- backslash in a field is written `\t`, `\n`, `\\`. The first line names
-- the format and its version, and a file that does not begin with it is not
-- read: the window falls back to the folder, which is always right.
--
-- What it does **not** carry: the start of a message's text (`words`, 900
-- bytes) and whom it went to - a search and the address book still ask the
-- message's attributes, as they do today. Ten thousand lines are about a
-- megabyte with them left out, and nine with them in.
--
-- Parsing is Lua, a line at a time; whether that is fast enough for 10,000
-- is what R0 measures. If it is not, the Mail Kit grows a reader for this
-- same format.

local index = {}

index.NAME = "index"
index.HEADER = "kosmos-mail-index 1"

-- The preview a line keeps: what one row of the list shows, and no more.
index.PREVIEW = 100

local FIELDS = { "uid", "date", "flags", "attachments", "thread", "id", "from",
                 "from_address", "subject", "preview" }

local function escaped(v)
  return (tostring(v or ""):gsub("[\\\t\r\n]", { ["\\"] = "\\\\", ["\t"] = "\\t",
                                                 ["\n"] = "\\n", ["\r"] = "" }))
end

local function unescaped(v)
  return (v:gsub("\\(.)", { ["\\"] = "\\", t = "\t", n = "\n" }))
end

-- `text` cut to at most `bytes`, never inside a character.
local function whole_chars(text, bytes)
  text = tostring(text or "")

  if #text <= bytes then return text end

  text = text:sub(1, bytes)

  while #text > 0 and not utf8.len(text) do text = text:sub(1, -2) end

  return text
end

-- One entry as its line, without the line's end.
function index.line(e)
  local flags = (e.seen and "s" or "") .. (e.flagged and "f" or "")
                .. (e.answered and "a" or "") .. (e.partial and "p" or "")

  return table.concat({
    tostring(math.tointeger(e.uid) or 0),
    tostring(math.tointeger(e.date) or ""),
    flags,
    tostring(math.tointeger(e.attachments) or 0),
    escaped(e.thread), escaped(e.id), escaped(e.from), escaped(e.from_address),
    escaped(e.subject), escaped(whole_chars(e.preview, index.PREVIEW)),
  }, "\t")
end

-- A line as its entry, or nil for one that is not a line of this format.
function index.entry(line)
  local f, n = {}, 0

  for part in (line .. "\t"):gmatch("([^\t]*)\t") do
    n = n + 1
    f[n] = part
  end

  if n < #FIELDS then return nil end

  local uid = math.tointeger(tonumber(f[1]))

  if not uid then return nil end

  local flags = f[3]

  return {
    uid = uid,
    date = math.tointeger(tonumber(f[2])),
    seen = flags:find("s", 1, true) ~= nil,
    flagged = flags:find("f", 1, true) ~= nil,
    answered = flags:find("a", 1, true) ~= nil or nil,
    partial = flags:find("p", 1, true) ~= nil or nil,
    attachments = math.tointeger(tonumber(f[4])) or 0,
    thread = f[5] ~= "" and unescaped(f[5]) or nil,
    id = f[6] ~= "" and unescaped(f[6]) or nil,
    from = unescaped(f[7]),
    from_address = unescaped(f[8]),
    subject = unescaped(f[9]),
    preview = unescaped(f[10]),
  }
end

function index.parse(text)
  text = tostring(text or "")

  local nl = text:find("\n", 1, true)
  local head = nl and text:sub(1, nl - 1) or text

  if head ~= index.HEADER then
    return nil, "not a mail index, or one of another version"
  end

  local out = {}

  for line in text:sub(nl + 1):gmatch("([^\n]+)") do
    local e = index.entry(line)

    if e then out[#out + 1] = e end
  end

  return out
end

-- The file's text, oldest UID first: the order IMAP gives, so appending a
-- new message keeps it sorted.
function index.format(entries)
  local sorted = {}

  for _, e in ipairs(entries) do sorted[#sorted + 1] = e end

  table.sort(sorted, function(x, y) return x.uid < y.uid end)

  local lines = { index.HEADER }

  for _, e in ipairs(sorted) do lines[#lines + 1] = index.line(e) end

  lines[#lines + 1] = ""

  return table.concat(lines, "\n")
end

--------------------------------------------------------------------------
-- On the disk. A megabyte is more than one request carries, so the file
-- goes through a region, read whole and written whole (`regions.lua`).
-- `io` stands for the disk in a test: { read = fn(path) -> text,
-- write = fn(path, text) -> true }.
--------------------------------------------------------------------------

local disk = nil

local function real_disk()
  if disk then return disk end

  local regions = use("/Kosmos/Libraries/regions.lua")

  disk = {
    read = function(path)
      local r, size = regions.read_whole(path)

      if not r then return nil, size end

      local text = size > 0 and sys.region_read(r.cap, 0, size) or ""

      regions.free(r)
      return text
    end,
    write = function(path, text)
      return regions.write_string(path, text)
    end,
  }

  return disk
end

function index.path(folder)
  return folder .. "/" .. index.NAME
end

function index.read(folder, io)
  local text, why = (io or real_disk()).read(index.path(folder))

  if not text then return nil, why or "no index" end

  return index.parse(text)
end

--------------------------------------------------------------------------
-- `maild`'s copy: read once, changed as messages come, go and change
-- flags, and written when something changed - once a look, not once a
-- message.
--------------------------------------------------------------------------

local Index = {}
Index.__index = Index

function index.open(folder, io)
  local ix = setmetatable({ folder = folder, io = io or real_disk(), by_uid = {},
                            by_id = {}, dirty = false }, Index)
  local entries = index.read(folder, ix.io)

  ix.found = entries ~= nil

  for _, e in ipairs(entries or {}) do ix:put(e, true) end

  ix.dirty = false

  return ix
end

function Index:get(uid)
  return self.by_uid[math.tointeger(uid) or uid]
end

-- An entry kept, new or replacing the one with its UID. `quiet` keeps it
-- from counting as a change (reading the file).
function Index:put(e, quiet)
  local uid = math.tointeger(e.uid)

  if not uid then return end

  local was = self.by_uid[uid]

  if was and was.id and self.by_id[was.id] == was then self.by_id[was.id] = nil end

  self.by_uid[uid] = e

  if e.id then self.by_id[e.id] = e end

  if not quiet then self.dirty = true end
end

-- Some of an entry's fields changed - its flags.
function Index:update(uid, fields)
  local e = self:get(uid)

  if not e then return false end

  local changed = false

  for k, v in pairs(fields) do
    if e[k] ~= v then
      e[k] = v
      changed = true
    end
  end

  if changed then self.dirty = true end

  return changed
end

function Index:remove(uid)
  local e = self:get(uid)

  if not e then return end

  if e.id and self.by_id[e.id] == e then self.by_id[e.id] = nil end

  self.by_uid[e.uid] = nil
  self.dirty = true
end

function Index:entries()
  local out = {}

  for _, e in pairs(self.by_uid) do out[#out + 1] = e end

  table.sort(out, function(x, y) return x.uid < y.uid end)

  return out
end

function Index:count()
  local n, unseen = 0, 0

  for _, e in pairs(self.by_uid) do
    n = n + 1

    if not e.seen then unseen = unseen + 1 end
  end

  return n, unseen
end

-- The oldest UID kept: where Load Older goes on from.
function Index:oldest()
  local low = nil

  for uid in pairs(self.by_uid) do
    if not low or uid < low then low = uid end
  end

  return low
end

-- What `mailthreads.key` asks: the conversation a kept message is in, by
-- its Message-ID (written with or without its brackets).
function Index:thread_of_id(id)
  id = tostring(id or ""):gsub("^<", ""):gsub(">$", "")

  local e = self.by_id[id] or self.by_id["<" .. id .. ">"]

  return e and e.thread or nil
end

function Index:save()
  if not self.dirty then return true end

  local ok, why = self.io.write(index.path(self.folder), index.format(self:entries()))

  if ok then self.dirty = false end

  return ok, why
end

return index

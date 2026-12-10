-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Kosmos Backlog's items: read, written, answered and listed
-- (`docs/backlog.md` Part 2, B1).
--
--   local backlog = use("/Kosmos/Libraries/backlog.lua")
--   local b = backlog.open(folder, store)       store: nil for the system's files
--   b:list()                                    { { number, kind, title, state, ... } }, newest first
--   b:read(n)                                   item, answers (answers may be nil)
--   b:add(item)                                 its number
--   b:save(n, item)                             the item written whole
--   b:note(n, text, state)                      a note of Diego's, with a state or none
--   b:answer(n, text_of_answer_file)            Claude's answer appended; nil and why if refused
--   backlog.parse(text)  backlog.format(item)  backlog.state(item, answers)
--
-- An item is `N.md`: `key: value` lines, a blank line, the text, then
-- notes under `## YYYY-MM-DD HH:MM [state]`. Claude's answers are
-- `N.answers.md`, the same shape. The window writes only `N.md` and
-- `report answer` only `N.answers.md`, so nothing is locked.
--
-- **Where an item stands** is the newest state written by either side,
-- by time; at the same minute, Diego's.
--
-- Pure apart from `store`: `tools/test_backlog.lua` holds it on the Mac.

local backlog = {}

backlog.KINDS = { "bug", "fix", "feature", "app", "idea", "design" }
backlog.KIND_NAMES = { bug = "Bug", fix = "Fix", feature = "Feature", app = "New App",
                       idea = "Idea", design = "Design" }
backlog.SOON = { "later", "soon", "now" }

-- The states each side may write.
backlog.MINE = { new = true, open = true, done = true, withdrawn = true }
backlog.CLAUDES = { read = true, question = true, planned = true, designing = true, built = true }

backlog.STATE_NAMES = { new = "New", open = "Open", read = "Read", question = "Question",
                        planned = "Planned", designing = "Designing", built = "Built",
                        done = "Done", withdrawn = "Withdrawn" }

local ANSWER_MAX = 64 * 1024

local function set_of(list)
  local s = {}
  for _, v in ipairs(list) do s[v] = true end
  return s
end

local KIND_SET, SOON_SET = set_of(backlog.KINDS), set_of(backlog.SOON)

--------------------------------------------------------------------------
-- The text.
--------------------------------------------------------------------------

--
-- A file's text as { head = { key = value }, keys = { in order }, body,
-- notes = { { time, state, text } } }. Keys it does not know are kept.
--
function backlog.parse(text)
  local t = { head = {}, keys = {}, notes = {} }
  local lines, i = {}, 1

  text = (text or ""):gsub("\r\n", "\n")
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
  if lines[#lines] == "" then lines[#lines] = nil end

  while i <= #lines do
    local k, v = lines[i]:match("^([%w_]+):%s?(.*)$")
    if not k then break end
    if t.head[k] == nil then t.keys[#t.keys + 1] = k end
    t.head[k] = v
    i = i + 1
  end

  if lines[i] == "" then i = i + 1 end

  local body, note = {}, nil

  for j = i, #lines do
    local time, rest = lines[j]:match("^## (%d%d%d%d%-%d%d%-%d%d %d%d:%d%d)%s*(.*)$")

    if time then
      note = { time = time, state = rest ~= "" and rest or nil, lines = {} }
      t.notes[#t.notes + 1] = note
    elseif note then
      note.lines[#note.lines + 1] = lines[j]
    else
      body[#body + 1] = lines[j]
    end
  end

  while body[#body] == "" do body[#body] = nil end
  t.body = table.concat(body, "\n")

  for _, n in ipairs(t.notes) do
    while n.lines[#n.lines] == "" do n.lines[#n.lines] = nil end
    n.text, n.lines = table.concat(n.lines, "\n"), nil
  end

  return t
end

-- The text of `t`, as `parse` reads it back.
function backlog.format(t)
  local out = {}

  for _, k in ipairs(t.keys) do
    local v = t.head[k]
    if v ~= nil then out[#out + 1] = k .. ": " .. tostring(v):gsub("[\r\n]+", " ") end
  end

  for k, v in pairs(t.head) do
    local known = false
    for _, kk in ipairs(t.keys) do if kk == k then known = true end end
    if not known then
      t.keys[#t.keys + 1] = k
      out[#out + 1] = k .. ": " .. tostring(v):gsub("[\r\n]+", " ")
    end
  end

  out[#out + 1] = ""
  if t.body and t.body ~= "" then out[#out + 1] = t.body end

  for _, n in ipairs(t.notes) do
    out[#out + 1] = "## " .. n.time .. (n.state and (" " .. n.state) or "")
    if n.text and n.text ~= "" then out[#out + 1] = n.text end
  end

  return table.concat(out, "\n") .. "\n"
end

--
-- Where an item stands: the newest state of either side and its time.
-- The item's own `state` counts from when it was written.
--
function backlog.state(item, answers)
  local best, at, mine = item.head.state or "new", item.head.written or "", true

  local function consider(state, time, diego)
    if not state then return end
    if time > at or (time == at and diego and not mine) then
      best, at, mine = state, time, diego
    end
  end

  for _, n in ipairs(item.notes) do consider(n.state, n.time, true) end
  if answers then
    for _, n in ipairs(answers.notes) do consider(n.state, n.time, false) end
  end

  return best, at
end

--------------------------------------------------------------------------
-- The folder.
--------------------------------------------------------------------------

local function system_store()
  return {
    read = function(path) return fs.read(path) end,
    write = function(path, text) return fs.write(path, text) end,
    rename = function(from, to) return fs.send(from, { type = "rename", to = to }) end,
    list = function(path) return fs.list(path) end,
    size = function(path) return (fs.getattr(path) or {}).size end,
    mkdir = function(path)
      if fs.getattr(path) then return true end
      return fs.send(path, { type = "mkdir" })
    end,
    now = function()
      local t = use("/Kosmos/Libraries/clock.lua").now()
      return t and ("%04d-%02d-%02d %02d:%02d"):format(t.year, t.month, t.day, t.hour, t.min)
             or "1970-01-01 00:00"
    end,
  }
end

local Folder = {}
Folder.__index = Folder

function backlog.open(folder, store)
  store = store or system_store()
  store.mkdir(folder)
  return setmetatable({ folder = folder, store = store }, Folder)
end

function Folder:path(name) return self.folder .. "/" .. name end

-- Written beside and renamed over, so a reader never sees half a file.
function Folder:write(name, text)
  local beside = self:path("." .. name .. ".new")
  local ok, why = self.store.write(beside, text)

  if not ok then return nil, why end
  return self.store.rename(beside, self:path(name))
end

-- The item numbers in the folder, highest first.
function Folder:numbers()
  local out = {}

  for _, name in ipairs(self.store.list(self.folder) or {}) do
    local n = name:match("^(%d+)%.md$")
    if n then out[#out + 1] = tonumber(n) end
  end

  table.sort(out, function(a, b) return a > b end)
  return out
end

function Folder:next_number()
  return (self:numbers()[1] or 0) + 1
end

function Folder:read(n)
  local text = self.store.read(self:path(n .. ".md"))

  if not text then return nil, "no item " .. n end

  local answers = self.store.read(self:path(n .. ".answers.md"))

  return backlog.parse(text), answers and backlog.parse(answers) or nil
end

--
-- A new item from { kind, title, body, about, soon, and any facts }:
-- checked, numbered, written. Its number, or nil and why.
--
function Folder:add(fields)
  if not KIND_SET[fields.kind] then return nil, "a kind is one of " .. table.concat(backlog.KINDS, ", ") end
  if type(fields.title) ~= "string" or not fields.title:find("%S") then return nil, "an item needs a title" end

  local n = self:next_number()
  local t = { head = {}, keys = {}, notes = {}, body = fields.body or "" }

  for _, k in ipairs({ "kind", "title", "about", "soon", "state", "machine", "version", "screen",
                       "written", "pictures", "log" }) do
    local v = fields[k]
    if k == "soon" then v = SOON_SET[v] and v or "soon" end
    if k == "state" then v = "new" end
    if k == "written" then v = v or self.store.now() end
    if v ~= nil and v ~= "" then
      t.keys[#t.keys + 1] = k
      t.head[k] = v
    end
  end

  local ok, why = self:write(n .. ".md", backlog.format(t))

  if not ok then return nil, why end
  return n
end

function Folder:save(n, item)
  return self:write(n .. ".md", backlog.format(item))
end

-- A note of Diego's on item `n`, with one of his states or none.
function Folder:note(n, text, state)
  if state and not backlog.MINE[state] then return nil, "not a state of yours: " .. tostring(state) end

  local item, why = self:read(n)

  if not item then return nil, why end
  item.notes[#item.notes + 1] = { time = self.store.now(), state = state, text = text or "" }
  return self:save(n, item)
end

--
-- Claude's answer to item `n`, from the text of an answer file: its head
-- (state, and where or version) and its text. Refused whole, with a
-- sentence, for an item that is not there, a state Claude may not write,
-- or more than 64 KB; the answers file is then untouched.
--
function Folder:answer(n, text)
  if #text > ANSWER_MAX then return nil, "an answer is at most 64 KB" end

  local item = self.store.read(self:path(n .. ".md"))

  if not item then return nil, "there is no item " .. n end

  local a = backlog.parse(text)
  local state = a.head.state

  if state and not backlog.CLAUDES[state] then
    return nil, ("%q is not a state an answer can give: %s"):format(state, "read, question, planned, designing or built")
  end

  local old = self.store.read(self:path(n .. ".answers.md"))
  local answers = old and backlog.parse(old) or { head = {}, keys = {}, notes = {}, body = "" }

  for _, k in ipairs(a.keys) do
    if answers.head[k] == nil then answers.keys[#answers.keys + 1] = k end
    answers.head[k] = a.head[k]
  end

  answers.notes[#answers.notes + 1] = { time = self.store.now(), state = state, text = a.body }
  local ok, why = self:write(n .. ".answers.md", backlog.format(answers))

  if not ok then return nil, why end
  return true
end

--
-- Every item, newest first: its number, head, where it stands and when,
-- and each of its files with its size (what `report list` prints and the
-- Mac's pull compares).
--
function Folder:list()
  local names, out = self.store.list(self.folder) or {}, {}

  for _, n in ipairs(self:numbers()) do
    local item, answers = self:read(n)

    if item then
      local state, at = backlog.state(item, answers)
      local files = {}

      for _, name in ipairs(names) do
        if name == n .. ".md" or name:match("^" .. n .. "[%.%-]") then
          files[#files + 1] = { name = name, size = self.store.size(self:path(name)) or 0 }
        end
      end

      table.sort(files, function(a, b) return a.name < b.name end)
      out[#out + 1] = { number = n, item = item, answers = answers, state = state, changed = at,
                        files = files }
    end
  end

  return out
end

return backlog

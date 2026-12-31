-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **A conversation with a model, as a file** (`docs/xavier.md` X4): what
-- Xavier keeps in `/Home/Xavier`, one file a conversation, opened again
-- where it was left and thrown away to the Trash like anything else.
--
-- The format is text a person can read and a program cannot misread:
--
--   kosmos conversation 2
--   title What is the capital of France?
--   created 1794150000
--   updated 1794150300
--   model phi-2.Q4_0.gguf
--   held 412 2048
--   forgotten 0
--   pinned 0
--   turn 31 32 7 400000 700000 500000 phi-2.Q4_0.gguf -
--   <31 bytes: the question>
--   <32 bytes: the answer>
--
-- A turn says its question's and answer's lengths in bytes before them -
-- then the answer's tokens and its three times in microseconds: reading the
-- question, writing the answer, and the wait for its first token - and the
-- model that wrote it, since a conversation may change model partway
-- (`xavier.html`, *A model for each conversation*). The lengths come first
-- so an answer with a line in it that looks like a header is still the
-- answer. A turn kept before 0.11.328 has no model of its own and is the
-- conversation's, which was the only one it could have had.
--
-- `model` is the conversation's: the one it is asked of, loaded when it is
-- opened.
-- `held` is the model's memory the conversation filled, of how much there
-- was; `forgotten` is how many of the first turns no longer fit and are no
-- longer shown to the model, though they are still in the file.
--
-- A model at a service is `service:its name there`, as "openai:gpt-6.2-sol".
-- The turn's last word is what it cost in dollars, "~" before it when that was
-- worked out from a price list, or "-". Version 1 had no cost and no pins.

local files = use("/Kosmos/Libraries/files.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local hardware = use("/Kosmos/Libraries/hardware.lua")

local conversations = {}

conversations.DIR = "/Home/Xavier"
conversations.SUFFIX = ".conversation"

local MAGIC = "kosmos conversation 2"
local BEFORE = "kosmos conversation 1"

-- The model chosen last, for a conversation begun next: a file of its own
-- beside the conversations, holding a model's file name and nothing else.
conversations.CHOSEN = conversations.DIR .. "/chosen-model"

-- A new conversation, not yet on the disk: `save` gives it a file.
function conversations.new(now)
  return { title = "", created = now or 0, updated = now or 0, model = "",
           held = 0, room = 0, forgotten = 0, turns = {} }
end

-- What a conversation is called in a list: its first question, cut.
function conversations.title_of(c)
  if c.title ~= "" then return c.title end

  local first = c.turns[1] and c.turns[1].you or ""

  first = first:gsub("%s+", " "):gsub("^ ", "")
  if first == "" then return "New conversation" end
  if #first > 60 then first = first:sub(1, 57):gsub("[\128-\191]*$", "") .. "..." end

  return first
end

-- A conversation as Markdown, to keep as a file: `name_of(model)` says what
-- each model is called.
function conversations.markdown(c, name_of)
  local out = { "# " .. conversations.title_of(c) }

  for _, t in ipairs(c.turns) do
    out[#out + 1] = "**You**\n\n" .. t.you
    out[#out + 1] = ("**%s**\n\n%s"):format(name_of(t.model or c.model), t.xavier)
  end

  return table.concat(out, "\n\n") .. "\n"
end

-- Whether a conversation holds `words`, given in small letters.
function conversations.holds(c, words)
  if conversations.title_of(c):lower():find(words, 1, true) then return true end

  for _, t in ipairs(c.turns) do
    if t.you:lower():find(words, 1, true) or t.xavier:lower():find(words, 1, true) then return true end
  end

  return false
end

local function number(s) return tonumber(s) or 0 end

-- The file's bytes as a conversation, or nil and why.
function conversations.parse(bytes)
  if type(bytes) ~= "string" then return nil, "not a file" end

  local at = 1
  local c = conversations.new()

  local function line()
    local stop = bytes:find("\n", at, true)

    if not stop then return nil end

    local l = bytes:sub(at, stop - 1)
    at = stop + 1
    return l
  end

  local first = line()

  if first ~= MAGIC and first ~= BEFORE then return nil, "not a conversation" end

  while at <= #bytes do
    local l = line()

    if not l then break end

    local key, rest = l:match("^(%S+) ?(.*)$")

    if key == "title" then c.title = rest
    elseif key == "created" then c.created = number(rest)
    elseif key == "updated" then c.updated = number(rest)
    elseif key == "model" then c.model = rest
    elseif key == "held" then
      local h, r = rest:match("^(%d+) (%d+)$")
      c.held, c.room = number(h), number(r)
    elseif key == "forgotten" then c.forgotten = number(rest)
    elseif key == "pinned" then c.pinned = rest == "1"
    elseif key == "turn" then
      local qn, an, tokens, read_us, write_us, first_us, by, cost =
        rest:match("^(%d+) (%d+) (%d+) (%d+) (%d+) (%d+) ?(%S*) ?(%S*)$")

      qn, an = tonumber(qn), tonumber(an)

      if not qn or at + qn + an + 1 > #bytes + 1 then return nil, "a turn ends too early" end

      local t = { you = bytes:sub(at, at + qn - 1), tokens = number(tokens),
                  read_us = number(read_us), write_us = number(write_us),
                  first_us = number(first_us), model = by ~= "" and by ~= "-" and by or c.model,
                  usd = tonumber((cost:gsub("^~", ""))), about = cost:sub(1, 1) == "~" }

      at = at + qn + 1                -- and the newline after it
      t.xavier = bytes:sub(at, at + an - 1)
      at = at + an + 1
      c.turns[#c.turns + 1] = t
    end
  end

  return c
end

function conversations.format(c)
  local out = { MAGIC,
                "title " .. (c.title or ""):gsub("\n", " "),
                "created " .. math.floor(c.created or 0),
                "updated " .. math.floor(c.updated or 0),
                "model " .. (c.model or ""),
                ("held %d %d"):format(c.held or 0, c.room or 0),
                "forgotten " .. (c.forgotten or 0),
                "pinned " .. (c.pinned and 1 or 0) }

  for _, t in ipairs(c.turns) do
    local by = (t.model or ""):gsub("%s", "")
    local cost = t.usd and ("%s%.6f"):format(t.about and "~" or "", t.usd) or "-"

    out[#out + 1] = ("turn %d %d %d %d %d %d %s %s"):format(#t.you, #t.xavier, t.tokens or 0,
      t.read_us or 0, t.write_us or 0, t.first_us or 0, by ~= "" and by or "-", cost)
    out[#out + 1] = t.you
    out[#out + 1] = t.xavier
  end

  return table.concat(out, "\n") .. "\n"
end

function conversations.read(path)
  local bytes, why = fs.read(path)

  if not bytes then return nil, why end

  local c, said = conversations.parse(bytes)

  if c then c.path = path end

  return c, said
end

-- On the disk: in its own file, or a new one named for when it began.
function conversations.save(c, stamp)
  if not c.path then
    local ok, why = files.make_folder(conversations.DIR)

    if not ok then return nil, why end

    local name, said = files.free_name(conversations.DIR, stamp .. conversations.SUFFIX)

    if not name then return nil, said end

    c.path = files.join(conversations.DIR, name)
  end

  return fs.write(c.path, conversations.format(c))
end

-- Every conversation in the folder, the most recent first. A file that is
-- not one is passed over rather than shown broken.
function conversations.list()
  local out = {}

  for _, name in ipairs(fs.list(conversations.DIR) or {}) do
    if name:sub(-#conversations.SUFFIX) == conversations.SUFFIX then
      local c = conversations.read(files.join(conversations.DIR, name))

      if c then out[#out + 1] = c end
    end
  end

  table.sort(out, function(a, b)
    if a.updated ~= b.updated then return a.updated > b.updated end
    return a.path > b.path
  end)

  return out
end

-- The model chosen last, or nil when none has been.
function conversations.chosen()
  local name = fs.read(conversations.CHOSEN)

  if type(name) ~= "string" then return nil end

  name = name:match("^%s*(%S+)%s*$")
  return name
end

-- Kept, for the next conversation begun - here and after a restart.
function conversations.choose(name)
  local ok, why = files.make_folder(conversations.DIR)

  if not ok then return nil, why end

  return fs.write(conversations.CHOSEN, name .. "\n")
end

-- **What the model is told before a conversation** (`xavier.html`, *Asking
-- from anywhere*): the day and the machine, which it cannot know - a few
-- words at the start of the text, not a tool. The day only, not the time,
-- so the start of a conversation is the same text all day and the server's
-- cache keeps it from one question to the next. The person's name is left
-- out until the system has one to give: Kosmos keeps no user's name.
local DAY_NAMES = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }

--
-- `away` leaves the machine's name out, for a model at a service.
function conversations.preamble(away)
  local now = clock.now()
  local machine = not away and hardware.name(sys.info() or {}) or nil
  local words = {}

  -- What Xavier is for, first: told only "the assistant in Kosmos",
  -- Qwen2.5 1.5B declined anything not about computers (9 November).
  words[#words + 1] = "You are Xavier, a helpful assistant. You run on Kosmos" ..
                      (machine and (", on a " .. machine) or "") .. "."

  if now then
    words[#words + 1] = ("Today is %s, %d %s %d."):format(DAY_NAMES[now.weekday + 1], now.day,
                                                          clock.FULL_MONTHS[now.month], now.year)
  end

  words[#words + 1] = "Answer any question as well as you can, in the language of the question."

  return table.concat(words, " ") .. "\n"
end

-- Into the Trash, where it can be taken back from (`files.to_trash`).
function conversations.trash(c)
  if not c.path then return true end

  local ok, why = files.to_trash(c.path)

  if ok then c.path = nil end

  return ok, why
end

return conversations

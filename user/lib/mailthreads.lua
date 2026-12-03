-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Conversations: which messages belong together, and a mailbox's rows
-- gathered into them (`docs/mail.md` N1, `docs/mailrework.md` R4).
--
--   local threads = use("/Kosmos/Libraries/mailthreads.lua")
--   threads.ids("<a@x> <b@y>")             -> { "a@x", "b@y" }
--   threads.key{ id =, in_reply_to =, references =, gm_thrid = }
--                                          -> the conversation's key
--   threads.key(h, known)                  the same, `known(id)` naming the
--                                          key a message already kept has
--   threads.group(rows, thread_of)         -> conversations, in the order of
--                                          their newest row
--
-- **Where a key comes from.** A reply carries the `Message-ID`s it answers
-- in `References`, oldest first. So a conversation's key is the first of
-- them, or `In-Reply-To` when there are no references, or the message's
-- own `Message-ID` when it answers nothing - and the message it began with
-- has that key too, since its own id is the first reference of every reply.
--
-- **A reply whose References were cut short** - a client that kept only
-- the last few, which RFC 5322 allows - does not name the first message.
-- So before the first reference is taken, each reference is asked of what
-- is already kept (`known`): the conversation of the oldest one found is
-- this message's. `maild` keeps the map, from the mailbox's index.
--
-- **Gmail's own number wins**: for a Google account every message carries
-- its thread's number (`X-GM-THRID`), which is the conversation its owner
-- sees in the browser, and that is the key.
--
-- **A subject alone never joins two messages**: "Hello" from two people is
-- two conversations. Nothing here reads a subject.
--
-- Pure Lua, no system calls: held on the Mac by `tools/test_mailthreads.lua`.

local threads = {}

-- A key is at most this long: it is kept as an attribute and a field of the
-- index's line, and a Message-ID is a few dozen bytes.
local MOST = 200

-- The ids in a header's words, `<a@x> <b@y>`, without their brackets, in
-- the order written. A bare id with no brackets - some clients write one in
-- In-Reply-To - is taken whole.
function threads.ids(text)
  local out = {}

  text = tostring(text or "")

  for id in text:gmatch("<([^<>%s]+)>") do out[#out + 1] = id:sub(1, MOST) end

  if #out == 0 then
    local bare = text:match("^%s*(%S+@%S+)%s*$")

    if bare then out[1] = bare:sub(1, MOST) end
  end

  return out
end

local function first_id(text)
  return threads.ids(text)[1]
end

--
-- A message's conversation, from its headers: `h.id` (its Message-ID),
-- `h.in_reply_to`, `h.references`, each as the header is written, and
-- `h.gm_thrid`, Gmail's number, when there is one. Nil when the message
-- names nothing at all - no id and no references - which the caller keys
-- by itself (its path), so it is a conversation of one.
--
function threads.key(h, known)
  h = h or {}

  if h.gm_thrid and tostring(h.gm_thrid) ~= "" then
    return "gm:" .. tostring(h.gm_thrid)
  end

  local refs = threads.ids(h.references)
  local reply = first_id(h.in_reply_to)

  -- In-Reply-To is the parent; it belongs at the end of the chain when the
  -- references did not already carry it.
  if reply then
    local seen = false

    for _, r in ipairs(refs) do
      if r == reply then seen = true break end
    end

    if not seen then refs[#refs + 1] = reply end
  end

  -- What is already kept names the conversation, the oldest reference
  -- first: the one nearest its beginning.
  if known then
    for _, r in ipairs(refs) do
      local k = known(r)

      if k then return k end
    end
  end

  if refs[1] then return refs[1] end

  local own = first_id(h.id)

  -- A message nothing answers and that nothing it answers is kept: but a
  -- reply to it kept earlier - arriving out of order - named it already.
  if own and known then
    local k = known(own)

    if k then return k end
  end

  return own
end

--
-- **A mailbox's rows as conversations**: each listed once, where its
-- newest row is. `rows` are newest first, as the list keeps them, and
-- `thread_of(row)` says a row's key - nil for one that has none, which is a
-- conversation of its own. Each conversation:
--
--   { key =, newest = row, rows = { newest first }, count =, unseen = }
--
-- `unseen_of(row)`, when given, counts what is unread in each.
--
-- One pass and one table keyed by conversation: for 10,000 rows a few
-- milliseconds, which is what `docs/mailrework.md` R0 measures.
--
function threads.group(rows, thread_of, unseen_of)
  local out, by = {}, {}

  for _, row in ipairs(rows) do
    local key = thread_of(row)
    local c = key and by[key]

    if not c then
      c = { key = key, newest = row, rows = {}, count = 0, unseen = 0 }
      out[#out + 1] = c

      if key then by[key] = c end
    end

    c.rows[#c.rows + 1] = row
    c.count = c.count + 1

    if unseen_of and unseen_of(row) then c.unseen = c.unseen + 1 end
  end

  return out
end

return threads

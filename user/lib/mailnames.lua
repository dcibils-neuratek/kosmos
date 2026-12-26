-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- An account's folders by name: where a new or renamed one goes, and which
-- names it cannot have. Used by Mail's window and by `maild`.
--
--   local names = use("/Kosmos/Libraries/mailnames.lua")
--   names.below(list, box)             -> `box` and every mailbox in it
--   names.leaf(list, box)              -> its own name, without its parents'
--   names.inside(list, box, name)      -> the path of `name` inside `box`, or
--                                         of one at the top with no `box`
--   names.beside(list, box, name)      -> the path of `box` called `name`
--
-- The last two return nil and why when the name cannot be used. `list` is the
-- account's mailboxes, each with a `title`, a `use` and a `delimiter`.

local names = {}

-- What Mail keeps in an account's folder and in a mailbox's. A folder is kept
-- on the disk under its own name, so it cannot have one of these.
local TAKEN = { account = true, mailboxes = true, signatures = true, ["drafts.kept"] = true,
                ["drafts here"] = true, index = true, ["."] = true, [".."] = true }

names.MOST = 100

local function delimiter_of(list)
  for _, b in ipairs(list) do
    if b.delimiter and b.delimiter ~= "" then return b.delimiter end
  end

  return "/"
end

function names.below(list, box)
  local out, head = {}, box.title .. delimiter_of(list)

  for _, b in ipairs(list) do
    if b.title == box.title or b.title:sub(1, #head) == head then out[#out + 1] = b end
  end

  return out
end

-- The path before the last delimiter, with it, and what is after.
local function split(list, title)
  local d = delimiter_of(list)
  local at = 1

  while true do
    local _, last = title:find(d, at, true)

    if not last then break end
    at = last + 1
  end

  return title:sub(1, at - 1), title:sub(at)
end

function names.leaf(list, box)
  local _, leaf = split(list, box.title)

  return leaf
end

-- Some servers keep every folder inside the Inbox and refuse one beside it.
local function top_of(list)
  local head = "INBOX" .. delimiter_of(list)
  local seen = false

  for _, b in ipairs(list) do
    if b.use ~= "inbox" then
      if b.title:sub(1, #head):upper() ~= head then return "" end
      seen = true
    end
  end

  return seen and head or ""
end

local function path(list, parent, name, own)
  local d = delimiter_of(list)

  name = tostring(name or ""):match("^%s*(.-)%s*$")

  if name == "" then return nil, "Type a name." end
  if not utf8.len(name) or name:find("[%c%%*]") then return nil, "A name cannot have % or * in it." end
  if name:find(d, 1, true) or name:find("/", 1, true) then
    return nil, ("A name cannot have %s in it."):format(name:find(d, 1, true) and d or "/")
  end
  if #name > names.MOST then return nil, "That name is too long." end
  if TAKEN[name:lower()] then return nil, "Mail uses that name itself." end

  local title = parent .. name

  for _, b in ipairs(list) do
    if b.title:lower() == title:lower() and b.title ~= own then
      return nil, ("There is already a folder called %s."):format(name)
    end
  end

  return title
end

function names.inside(list, box, name)
  return path(list, box and box.title .. delimiter_of(list) or top_of(list), name)
end

function names.beside(list, box, name)
  return path(list, (split(list, box.title)), name, box.title)
end

return names

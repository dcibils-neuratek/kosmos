-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- Tab: the rest of a word, from what it can be (`docs/shell.md`,
-- *Completion*).
--
--   the first word of a command    a builtin, a function, an alias or a
--                                  program in /Kosmos/Programs and Apps
--   any other word, or one with /  a path, from where you are; a folder
--                                  ends in `/` and the line goes on
--   $na                            a variable's name
--   ~/Doc                          a path under ~, the `~` kept
--
-- One candidate is put in whole, with a space after it - or a `/` after a
-- folder, so the next Tab goes on into it. Several put in what they have in
-- common, and a second Tab lists them (bash's `show-all-if-ambiguous` off,
-- the readline default).
--
-- **A name with a space in it comes back quoted**, the way it was being
-- typed: inside `"` when the word started with one, and with `\ ` when it
-- did not - so what Tab writes is a word the shell reads back as the name.
--
-- Pure: the namespace comes in `ctx.fs` (`list`, `getattr`), the names a
-- command can have in `ctx.commands()`, variables in `ctx.vars()`, and
-- `ctx.abs` (`files.abs`) makes a typed folder whole, `./` and `..` walked.

local M = {}

-- Characters that end a word, and those after which a command starts.
local COMMAND_AFTER = { [";"] = true, ["|"] = true, ["&"] = true, ["("] = true,
                        ["&&"] = true, ["||"] = true }
local RESERVED_BEFORE = { ["then"] = true, ["do"] = true, ["else"] = true,
                          ["elif"] = true, ["if"] = true, ["while"] = true,
                          ["until"] = true, ["{"] = true, ["!"] = true,
                          ["time"] = true }

--
-- The word the cursor is at the end of: where it starts, what it says with
-- its quoting taken off, which quote it is inside (if any), and whether it
-- is where a command's name goes.
--
function M.word_at(line, cursor)
  local text = line:sub(1, cursor)
  local i, len = 1, #text
  local start, quote = 1, nil
  local command = true            -- the next word starts a command
  local this_command = true
  local word = {}
  local in_word = false
  local prev = nil                -- the last whole word before this one

  local function end_word()
    if in_word then
      prev = table.concat(word)
      command = RESERVED_BEFORE[prev] and true or false
    end
    in_word = false
    word = {}
  end

  while i <= len do
    local c = text:sub(i, i)

    if quote == "'" then
      if c == "'" then quote = nil else word[#word + 1] = c end
      i = i + 1
    elseif quote == '"' then
      if c == '"' then
        quote = nil
        i = i + 1
      elseif c == "\\" and i < len then
        word[#word + 1] = text:sub(i + 1, i + 1)
        i = i + 2
      else
        word[#word + 1] = c
        i = i + 1
      end
    elseif c:match("%s") then
      end_word()
      i = i + 1
    elseif c:match("[;&|()<>]") then
      end_word()

      local two = text:sub(i, i + 1)
      local op = (two == "&&" or two == "||") and two or c

      if COMMAND_AFTER[op] then command = true end
      -- After a redirection comes a file, never a command.
      if op == "<" or op == ">" then command = false end
      i = i + #op
    else
      if not in_word then
        in_word = true
        start = i
        this_command = command
      end

      if c == "'" or c == '"' then
        quote = c
      elseif c == "\\" and i < len then
        word[#word + 1] = text:sub(i + 1, i + 1)
        i = i + 1
      else
        word[#word + 1] = c
      end

      i = i + 1
    end
  end

  if not in_word then
    start = cursor + 1
    this_command = command
  end

  return {
    start = start,                  -- the first byte of the word
    text = in_word and table.concat(word) or "",
    quote = quote,                  -- the quote still open, or nil
    command = this_command,
    raw = text:sub(start),
    after = prev,
  }
end

-- `s` written so the shell reads it back as itself: in the quote the word
-- was started with, or with backslashes.
function M.requote(s, quote, opened)
  if quote == '"' then
    return (opened and "" or '"') .. s:gsub('[\\"$`]', "\\%0")
  elseif quote == "'" then
    return (opened and "" or "'") .. s:gsub("'", "'\\''")
  end

  -- A `~` at the start is the one that means home, and stays bare.
  local tilde = s:match("^~/") and "~" or ""

  if tilde ~= "" then s = s:sub(2) end

  return tilde .. (s:gsub("[%s\\'\"$`;&|<>()*?%[%]{}#!~]", "\\%0"))
end

-- The longest start every string in `list` has.
function M.common(list)
  if #list == 0 then return "" end

  local first = list[1]
  local n = #first

  for i = 2, #list do
    local s = list[i]
    local j = 0

    while j < n and j < #s and s:sub(j + 1, j + 1) == first:sub(j + 1, j + 1) do
      j = j + 1
    end

    n = j
  end

  return first:sub(1, n)
end

local function sorted_unique(list)
  local seen, out = {}, {}

  for _, s in ipairs(list) do
    if not seen[s] then seen[s] = true out[#out + 1] = s end
  end

  table.sort(out)
  return out
end

--
-- Names of paths that start with `typed`. A list of `{ name =, dir = }`
-- for the last part, and the part before it as typed.
--
local function paths(typed, ctx)
  local dir_typed, base = typed:match("^(.*/)([^/]*)$")

  if not dir_typed then dir_typed, base = "", typed end

  -- `~/...` is listed at home and written back with the `~`.
  local real_dir = dir_typed

  if real_dir:sub(1, 2) == "~/" then
    real_dir = (ctx.home or "/") .. real_dir:sub(2)
  elseif real_dir == "~" then
    real_dir = ctx.home or "/"
  end

  if real_dir == "" then
    real_dir = ctx.cwd or "/"
  elseif real_dir:sub(1, 1) ~= "/" then
    real_dir = ((ctx.cwd == "/" or not ctx.cwd) and "/" or (ctx.cwd .. "/")) .. real_dir
  end

  local listed = real_dir:gsub("/+$", "")

  if listed == "" then listed = "/" end
  if ctx.abs then listed = ctx.abs(listed) end

  local names = ctx.fs.list(listed) or {}
  local out = {}

  for _, name in ipairs(names) do
    if name:sub(1, #base) == base
       and (name:sub(1, 1) ~= "." or base:sub(1, 1) == ".") then
      local full = (listed == "/" and "" or listed) .. "/" .. name
      local attrs = ctx.fs.getattr(full)

      out[#out + 1] = { name = name, dir = attrs and attrs.kind == "directory" }
    end
  end

  table.sort(out, function(a, b) return a.name < b.name end)
  return out, dir_typed
end

--
-- What Tab does to `line` with the cursor at `cursor`:
--
--   { start, stop,         the bytes of the line to replace (inclusive)
--     insert,              what to put there
--     candidates,          every possibility, as shown in a listing
--     unique }             true when exactly one fits
--
-- or nil when nothing fits.
--
function M.complete(line, cursor, ctx)
  local w = M.word_at(line, cursor)
  local typed = w.text
  local quote = w.quote or (w.raw:match("^[\"']") and w.raw:sub(1, 1)) or nil
  local opened = w.raw:match("^[\"']") ~= nil

  local function result(full_names, shown, suffix_of)
    if #full_names == 0 then return nil end

    local common = M.common(full_names)
    local unique = #full_names == 1
    local insert = M.requote(common, quote, false)

    if unique then
      local suffix = suffix_of(1)

      if suffix == " " and quote then insert = insert .. quote end
      insert = insert .. suffix
    end

    return {
      start = w.start,
      stop = cursor,
      insert = insert,
      candidates = shown,
      unique = unique,
    }
  end

  -- `$name`: a variable.
  local dollar = typed:match("^%$([%w_]*)$") or typed:match("^%${([%w_]*)$")

  if dollar and not (quote == "'") then
    local brace = typed:sub(2, 2) == "{"
    local names = {}

    for _, name in ipairs((ctx.vars and ctx.vars()) or {}) do
      if name:sub(1, #dollar) == dollar then names[#names + 1] = name end
    end

    names = sorted_unique(names)

    if #names == 0 then return nil end

    local fulls = {}

    for i, name in ipairs(names) do fulls[i] = (brace and "${" or "$") .. name end

    local common = M.common(fulls)
    local unique = #fulls == 1

    return {
      start = w.start, stop = cursor,
      insert = (opened and quote or "") .. common
               .. (unique and ((brace and "}" or "") .. (opened and "" or " ")) or ""),
      candidates = fulls, unique = unique,
    }
  end

  -- A command's name, when the word has no `/` in it.
  if w.command and not typed:find("/", 1, true) and typed:sub(1, 1) ~= "~"
     and typed:sub(1, 1) ~= "." then
    local names = {}

    for _, name in ipairs(ctx.commands and ctx.commands() or {}) do
      if name:sub(1, #typed) == typed then names[#names + 1] = name end
    end

    names = sorted_unique(names)

    return result(names, names, function() return " " end)
  end

  -- A path.
  local found, dir_typed = paths(typed, ctx)
  local fulls, shown = {}, {}

  for i, f in ipairs(found) do
    fulls[i] = dir_typed .. f.name
    shown[i] = f.name .. (f.dir and "/" or "")
  end

  return result(fulls, shown, function(i)
    return found[i].dir and "/" or " "
  end)
end

--
-- A listing of candidates in columns, for the second Tab: lines no wider
-- than `width`, names in order down the columns as `ls` lays them out.
--
function M.columns(names, width)
  width = width or 80

  local widest = 0

  for _, n in ipairs(names) do widest = math.max(widest, #n) end

  local col = widest + 2
  local ncols = math.max(1, width // col)
  local nrows = math.ceil(#names / ncols)
  local lines = {}

  for r = 1, nrows do
    local parts = {}

    for c = 1, ncols do
      local n = names[(c - 1) * nrows + r]

      if n then
        local last = (c == ncols) or not names[c * nrows + r]

        parts[#parts + 1] = last and n or (n .. string.rep(" ", col - #n))
      end
    end

    lines[#lines + 1] = table.concat(parts)
  end

  return lines
end

return M

-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- What was typed before, and the ways back to it (`docs/shell.md`,
-- *History*).
--
--   !!          the line before                         (csh)
--   !n  !-n     line n, or the nth back                 (csh)
--   !str        the last line starting with str         (csh)
--   !?str?      the last line containing str            (csh)
--   !$  !^  !*  the last word, the first argument, all of them (csh)
--   !!:n        word n of the line before; !$ is !!:$   (csh)
--   ^old^new    the line before, with old put as new    (csh)
--   Control-R   the newest line containing what is typed (bash, zsh)
--   up, down    lines starting with what is typed so far (zsh's
--               up-line-or-beginning-search)
--
-- **Numbered as csh numbers them**, from one, for the life of the list -
-- so `history` shows `  12  ls /Home` and `!12` is that line, and a line
-- forgotten off the front does not renumber the rest.
--
-- **Expansion is not done inside quotes.** csh and bash expand `!` inside
-- double quotes; here neither quote does, because this prompt is also
-- Lua's, and `print("done!")` must not become an event that is not found.
-- A `!` before a space, `=`, `(` or the end is a `!` as well, as in bash.
--
-- **Kept across boots, in `/Home/Preferences/shell/history`** - the
-- console server's thirty-two lines go when the machine does, deliberately
-- (`user/servers/console.c`), because a server has nowhere to keep them;
-- a shell has `/Home`. The file is the lines, one each, newest last; a
-- line that starts with a space is not kept (zsh's `histignorespace`,
-- bash's `ignorespace`), which is how something is typed once and left
-- out.
--
-- Pure: `load` and `save` take an `fs` with `read` and `write`.

local M = {}
M.__index = M

M.LIMIT = 1000

function M.new(limit)
  return setmetatable({ lines = {}, first = 1, limit = limit or M.LIMIT }, M)
end

-- The number the next line will have.
function M:next_number()
  return self.first + #self.lines
end

-- Line `n` by its number, or nil.
function M:get(n)
  return self.lines[n - self.first + 1]
end

function M:last()
  return self.lines[#self.lines]
end

--
-- Keep a line - unless it is empty, starts with a space, or is the line
-- before it again: the up arrow is for finding something, and `ls` eleven
-- times is eleven lines to walk past.
--
function M:add(line)
  if line == nil or line:match("^%s*$") or line:match("^%s") then return false end

  line = line:gsub("\n+$", "")

  if self.lines[#self.lines] == line then return false end

  self.lines[#self.lines + 1] = line

  while #self.lines > self.limit do
    table.remove(self.lines, 1)
    self.first = self.first + 1
  end

  return true
end

--
-- The words of a line, as `!$` and `!:n` count them: split on blanks
-- outside quotes, quotes kept - the words as they were typed, because
-- what is put back into a line has to read the same way again.
--
function M.words_of(line)
  local out, i, len = {}, 1, #line

  while true do
    i = line:find("%S", i)
    if not i then return out end

    local start = i

    while i <= len and not line:sub(i, i):match("%s") do
      local c = line:sub(i, i)

      if c == "'" then
        i = (line:find("'", i + 1, true) or len) + 1
      elseif c == '"' then
        local j = i + 1

        while j <= len and line:sub(j, j) ~= '"' do
          j = j + (line:sub(j, j) == "\\" and 2 or 1)
        end

        i = j + 1
      elseif c == "\\" then
        i = i + 2
      else
        i = i + 1
      end
    end

    out[#out + 1] = line:sub(start, i - 1)
  end
end

-- The newest line that `test` says yes to, searching back from `before`
-- (a number; the newest when nil). Its number and the line, or nil.
function M:find_back(test, before)
  local n = (before or self:next_number()) - 1

  while n >= self.first do
    local line = self:get(n)

    if test(line) then return n, line end
    n = n - 1
  end

  return nil
end

-- Control-R's question: the newest line containing `text`, before `before`.
function M:search(text, before)
  return self:find_back(function(line)
    return line:find(text, 1, true) ~= nil
  end, before)
end

-- The up arrow's question: the newest line starting with `prefix`, before.
function M:prefix(prefix, before)
  return self:find_back(function(line)
    return line:sub(1, #prefix) == prefix
  end, before)
end

--
-- The event a `!` names, from just after the `!`: the line and how many
-- characters the designator took. Nil and why when there is none.
--
function M:event(src, i)
  local c = src:sub(i, i)

  if c == "!" then
    local line = self:last()
    if not line then return nil, "!!: there is no line before" end
    return line, 1
  end

  if c == "$" or c == "^" or c == "*" then
    -- `!$` is `!!:$`, and so on: a word designator with the event left out.
    local line = self:last()
    if not line then return nil, "!" .. c .. ": there is no line before" end
    return line, 0
  end

  local minus, digits = src:match("^(%-?)(%d+)", i)

  if digits then
    local n = tonumber(digits)
    local number = (minus == "-") and (self:next_number() - n) or n
    local line = self:get(number)

    if not line then return nil, "!" .. minus .. digits .. ": event not found" end
    return line, #minus + #digits
  end

  if c == "?" then
    local stop = src:find("?", i + 1, true)
    local text = src:sub(i + 1, (stop or (#src + 1)) - 1)
    local _, line = self:search(text)

    if not line then return nil, "!?" .. text .. ": event not found" end
    return line, (stop and (stop - i + 1)) or (#src - i + 1)
  end

  local word = src:match("^[^%s:=%(%)!;&|<>\"']+", i)

  if word then
    local _, line = self:prefix(word)

    if not line then return nil, "!" .. word .. ": event not found" end
    return line, #word
  end

  return nil
end

--
-- A word designator after an event, at `i`: `:n`, `:$`, `:^`, `:*`,
-- `:n-m`, or `$ ^ *` straight after the `!`. The words chosen and how many
-- characters it took.
--
local function designate(line, src, i, bare)
  local words = M.words_of(line)
  local spec, took

  if bare then
    spec, took = src:sub(i, i), 1
  elseif src:sub(i, i) == ":" then
    spec = src:match("^%d+%-%d+", i + 1) or src:match("^%d+%-%$", i + 1)
           or src:match("^%d+%*", i + 1)
           or src:match("^%d+", i + 1) or src:match("^[%$%^%*]", i + 1)
    if not spec then return nil end
    took = 1 + #spec
  else
    return line, 0
  end

  local function range(a, b)
    local out = {}
    for n = a, b do
      if words[n + 1] then out[#out + 1] = words[n + 1] end
    end
    return table.concat(out, " ")
  end

  if spec == "$" then return words[#words] or "", took end
  if spec == "^" then return words[2] or "", took end
  if spec == "*" then return range(1, #words - 1), took end

  local a, b = spec:match("^(%d+)%-(%d+)$")

  if a then return range(tonumber(a), tonumber(b)), took end

  a = spec:match("^(%d+)%-%$$")
  if a then return range(tonumber(a), #words - 1), took end

  a = spec:match("^(%d+)%*$")
  if a then return range(tonumber(a), #words - 1), took end

  local n = tonumber(spec)

  if not words[n + 1] then return nil end
  return words[n + 1], took
end

--
-- `line` with its history references replaced: the new line, and whether
-- anything was replaced - which is when a shell prints the line it is
-- about to run, so a person sees what `!!` turned out to be. Nil and why
-- when an event is not there; the line is then not run at all, as in csh.
--
function M:expand(line)
  -- `^old^new^` first: it is the whole line or nothing.
  local old, new = line:match("^%^([^%^]+)%^([^%^]*)%^?$")

  if old then
    local last = self:last()

    if not last then return nil, "^: there is no line before" end

    local at = last:find(old, 1, true)

    if not at then return nil, "^" .. old .. ": not in the line before" end
    return last:sub(1, at - 1) .. new .. last:sub(at + #old), true
  end

  if not line:find("!", 1, true) then return line, false end

  local out, i, len = {}, 1, #line
  local changed = false
  local quote = nil

  while i <= len do
    local c = line:sub(i, i)

    if quote then
      if c == quote then quote = nil end
      if c == "\\" and quote == '"' then
        out[#out + 1] = line:sub(i, i + 1)
        i = i + 2
      else
        out[#out + 1] = c
        i = i + 1
      end
    elseif c == "'" or c == '"' then
      quote = c
      out[#out + 1] = c
      i = i + 1
    elseif c == "\\" then
      out[#out + 1] = line:sub(i, i + 1)
      i = i + 2
    elseif c == "!" then
      local next_c = line:sub(i + 1, i + 1)

      -- `$!` and `${!}` are the last background job, never an event.
      local prev = line:sub(i - 1, i - 1)
      local prev2 = line:sub(math.max(i - 2, 1), i - 1)

      if next_c == "" or next_c:match("[%s=%(]") or prev == "$" or prev2 == "${" then
        out[#out + 1] = c
        i = i + 1
      else
        -- An event, or a reason one named is not there, or neither: then
        -- the `!` is only a `!`.
        local event, took = self:event(line, i + 1)

        if not event and took then
          return nil, took
        elseif not event then
          out[#out + 1] = c
          i = i + 1
        else
          local at = i + 1 + took
          local bare = took == 0
          local chosen, used = designate(event, line, bare and (i + 1) or at, bare)

          if not chosen then return nil, "!: bad word designator" end

          out[#out + 1] = chosen
          i = (bare and (i + 1) or at) + used
          changed = true
        end
      end
    else
      out[#out + 1] = c
      i = i + 1
    end
  end

  return table.concat(out), changed
end

--------------------------------------------------------------------------
-- Kept on the disk.
--
-- A line per entry, so an entry with a newline in it - a `for` typed over
-- three lines - is kept with `\n` for its newlines and `\\` for its
-- backslashes, and read back the same.
--------------------------------------------------------------------------

function M.encode(line)
  return (line:gsub("\\", "\\\\"):gsub("\n", "\\n"))
end

function M.decode(line)
  return (line:gsub("\\(.)", function(c) return c == "n" and "\n" or c end))
end

function M:load(fs, path)
  local text = fs.read(path)

  if type(text) ~= "string" then return false end

  for line in text:gmatch("[^\n]+") do self:add(M.decode(line)) end

  return true
end

function M:save(fs, path)
  local out = {}

  for i, line in ipairs(self.lines) do out[i] = M.encode(line) end

  return fs.write(path, table.concat(out, "\n") .. "\n")
end

return M

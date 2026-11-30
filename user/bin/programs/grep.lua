-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- grep: the lines of a file that match.
--
--   grep deadline notes.txt
--   grep "^local" /Kosmos/Programs/ls.lua
--
-- **The pattern is a Lua pattern, not a regular expression**, and that is
-- worth knowing before it surprises you: `.` matches any character as it
-- would elsewhere, but there is no `|`, no `+` after a group, and a literal
-- dot is `%.` rather than `\.`. It is the pattern language this whole system
-- is written in, and inventing a second one here so that the spelling
-- matched a different operating system would mean carrying a regex engine to
-- do it.
--
-- `find` is the other half of searching and looks at *attributes* - what a
-- file is, rather than what is in it.

local files = use("/Kosmos/Libraries/files.lua")
local text = use("/Kosmos/Libraries/text.lua")

local pattern, name = table.unpack(files.words(args), 1, 2)

if not pattern or not (name or piped) then
  print("grep: grep <pattern> <path>, or after a pipe: ... | grep <pattern>")
  return
end

-- A file, or what a pipe gave it a line at a time (`files.input_lines`),
-- so a match from a producer that never ends is shown as it comes.
local each

if name then
  local path = files.abs(name, cwd)
  local body, err = fs.read(path)

  if body == nil then
    print("grep: " .. path .. ": " .. tostring(err))
    return
  end

  if type(body) ~= "string" then
    print("grep: " .. path .. " holds a " .. type(body) .. "; try `cat`")
    return
  end

  local lines, at = text.lines(body), 0

  each = function()
    at = at + 1
    return lines[at]
  end
else
  each = files.input_lines()
end

local found, i = 0, 0

for line in each do
  i = i + 1

  -- Guarded, because a pattern is a thing somebody typed: an unfinished
  -- `%` or `[` raises out of `find` rather than returning nothing, and a
  -- program that dies on a typo is worse than one that says what was wrong.
  local ok, at = pcall(string.find, line, pattern)

  if not ok then
    print("grep: " .. tostring(at))
    return
  end

  if at then
    found = found + 1
    print(("%4d  %s"):format(i, line))
  end
end

if found == 0 then print("no lines match") end

-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- sort: lines in order.
--
--   sort notes.txt           every line, in byte order
--   ls /Home | sort -r       what a pipe gave it, the other way round
--   sort -n sizes.txt        by the number each line starts with
--   sort -u words.txt        each line once
--
-- A file, or what a pipe or a `<` gave it (`files.input`, `docs/shell.md`).
-- Byte order rather than a language's: it is the same on every machine and
-- says what it does. A line `-n` cannot read a number from sorts after the
-- ones it can, in byte order among themselves.

local files = use("/Kosmos/Libraries/files.lua")
local text = use("/Kosmos/Libraries/text.lua")

local reverse, numeric, unique, name = false, false, false, nil

for _, word in ipairs(files.words(args)) do
  if word == "-r" then reverse = true
  elseif word == "-n" then numeric = true
  elseif word == "-u" then unique = true
  elseif word:match("^%-[rnu]+$") then
    reverse = reverse or word:find("r", 1, true) ~= nil
    numeric = numeric or word:find("n", 1, true) ~= nil
    unique = unique or word:find("u", 1, true) ~= nil
  else name = name or word end
end

if not name and not piped then
  print("sort: sort [-r] [-n] [-u] <path>, or after a pipe: ... | sort")
  return
end

local path = name and files.abs(name, cwd) or "(input)"
local body, err

if name then body, err = fs.read(path) else body = files.input() end

if type(body) ~= "string" then
  print("sort: " .. path .. ": " .. tostring(err or "not text"))
  return
end

local lines = text.lines(body)

if lines[#lines] == "" then lines[#lines] = nil end

local function key(line) return tonumber(line:match("^%s*([-+]?%d+%.?%d*)")) end

table.sort(lines, function(a, b)
  if numeric then
    local x, y = key(a), key(b)

    if x and y and x ~= y then return x < y end
    if x and not y then return true end
    if y and not x then return false end
  end

  return a < b
end)

if reverse then
  for i = 1, #lines // 2 do
    lines[i], lines[#lines - i + 1] = lines[#lines - i + 1], lines[i]
  end
end

local last

for _, line in ipairs(lines) do
  if not unique or line ~= last then print(line) end
  last = line
end

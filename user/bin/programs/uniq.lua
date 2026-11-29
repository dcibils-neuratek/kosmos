-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- uniq: a line repeated on the lines after it, said once.
--
--   uniq log.txt                  runs of the same line, once each
--   sort words.txt | uniq -c      how many times each line comes, counted
--   uniq -d log.txt               only the lines that were repeated
--
-- Neighbours only, as every uniq has done since 1973: a line that comes
-- back later, after another, is a new run. `sort` first to count them all.
-- A file, or what a pipe or a `<` gave it (`files.input`, `docs/shell.md`).

local files = use("/Kosmos/Libraries/files.lua")
local text = use("/Kosmos/Libraries/text.lua")

local count, repeated, name = false, false, nil

for _, word in ipairs(files.words(args)) do
  if word == "-c" then count = true
  elseif word == "-d" then repeated = true
  else name = name or word end
end

if not name and not piped then
  print("uniq: uniq [-c] [-d] <path>, or after a pipe: ... | uniq")
  return
end

local path = name and files.abs(name, cwd) or "(input)"
local body, err

if name then body, err = fs.read(path) else body = files.input() end

if type(body) ~= "string" then
  print("uniq: " .. path .. ": " .. tostring(err or "not text"))
  return
end

local lines = text.lines(body)

if lines[#lines] == "" then lines[#lines] = nil end

local i = 1

while i <= #lines do
  local j = i

  while lines[j + 1] == lines[i] do j = j + 1 end

  local n = j - i + 1

  if not repeated or n > 1 then
    print(count and ("%7d %s"):format(n, lines[i]) or lines[i])
  end

  i = j + 1
end

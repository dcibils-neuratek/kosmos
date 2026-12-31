-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- Looks over `/Home`, or the folder it is given, for what a fault in the
-- disk server could leave between 0.11.438 and 0.12.460 (`testing.md`
-- 18.1362): a folder that cannot be read, and a file with a block of
-- another file's attributes in it. It changes nothing.

local BLOCK, WINDOW = 4096, 64                  -- bytes, and blocks at a time

local files = use("/Kosmos/Libraries/files.lua")
local top = files.words(args)[1] or "/Home"
local region = sys.memory(WINDOW)

if not region then print("checkhome: no memory") return end

local folders, looked, found = 0, 0, 0

local function say(path, what)
  found = found + 1
  print(("  %s: %s"):format(path, what))
end

-- Whether the block at `at` in the window is an attribute block: a length,
-- a packed table of names and values of that length, and zeros to the end.
local function is_attributes(at)
  local length, table_mark, name_mark = string.unpack("<I4BB", sys.region_read(region, at, 6))

  if table_mark ~= 6 or name_mark ~= 5 or length > BLOCK - 4 then return false end

  local block = sys.region_read(region, at, BLOCK)

  return type(sys.unpack(block:sub(5, 4 + length))) == "table"
         and not block:find("[^%z]", 5 + length)
end

local function look_at_file(path, size)
  looked = looked + 1

  for from = 0, size - 1, WINDOW * BLOCK do
    local got, why = fs.read_into(path, region, from, WINDOW * BLOCK)

    if not got then say(path, "couldn't read it: " .. tostring(why)) return end

    -- A shorter last block is filled with zeros on the disk too.
    if got % BLOCK > 0 then
      sys.region_write(region, got, ("\0"):rep(BLOCK - got % BLOCK))
    end

    for at = 0, got - 1, BLOCK do
      if is_attributes(at) then
        say(path, ("the 4 KB at byte %d are another file's attributes"):format(from + at))
      end
    end
  end
end

local function look_in(folder)
  local names, why = fs.list(folder)

  folders = folders + 1

  if not names then say(folder, "couldn't read it: " .. tostring(why)) return end

  for _, name in ipairs(names) do
    local path = files.join(folder, name)
    local facts = fs.getattr(path)

    if not facts then
      say(path, "its folder lists it, but it is not on the disk")
    elseif facts.kind == "directory" then
      look_in(path)
    elseif (facts.size or 0) > 0 then
      look_at_file(path, facts.size)
    end
  end
end

look_in(top)

if found == 0 then
  print(("%s: checked %d folders and %d files, nothing damaged"):format(top, folders, looked))
else
  print(("%s: checked %d folders and %d files, %d damaged; nothing changed")
        :format(top, folders, looked, found))
end

-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The namespace's lookup, taken from init.lua as it is: the deepest mount
-- wins, letter case does not matter, and a name is matched whole.

local source = io.open("user/init/init.lua"):read("a")

local function part(name)
  local s = source:match("\n(  local function " .. name .. "%(.-\n  end)\n")
            or source:match("\n(  local function " .. name .. "%([^\n]- end)\n")
  return assert(s, name .. " is not in init.lua")
end

local fold = source:match("\n(  local function fold%([^\n]+ end)\n")
local match, mount = load(fold .. "\n  local mounts, mount_at, ns = {}, {}, {}\n"
  .. assert(source:match("\n(  function ns%.mount%(.-\n  end)\n")) .. "\n"
  .. part("match") .. "\n  return match, ns.mount")()

local checks = 0

local function is(path, prefix, rest)
  local _, got_rest, got = match(path)

  checks = checks + 1
  if got ~= prefix or got_rest ~= rest then
    error(("%s: %s and %s, wanted %s and %s"):format(path, tostring(got), tostring(got_rest),
                                                     tostring(prefix), tostring(rest)))
  end
end

mount("/Home", 1, "/Home")
mount("/Kosmos/Apps", 2)
mount("/Kosmos", 3)
mount("/Devices/console", 4)

is("/Home", "/Home", "/Home")
is("/Home/Notes/a.txt", "/Home", "/Home/Notes/a.txt")
is("/HOME/Notes/A.txt", "/Home", "/Home/Notes/A.txt")
is("/Kosmos/Apps/clock.lua", "/Kosmos/Apps", "/clock.lua")
is("/Kosmos/Apps2/clock.lua", "/Kosmos", "/Apps2/clock.lua")
is("/Homes/x", nil, nil)
is("/Devices", nil, nil)
is("/", nil, nil)
is("", nil, nil)
is("Home", nil, nil)

-- A second mount at a name replaces the first, whatever its case.
mount("/devices/CONSOLE", 5)
assert(match("/Devices/console") == 5, "the mount was not replaced")
checks = checks + 1

print(("PASS: %d checks on finding a path's mount"):format(checks))

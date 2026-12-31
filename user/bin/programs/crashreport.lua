-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- crashreport: writes the report of an application a fault ended.
--
--   crashreport CODE PC ADDR THREAD PROGRAM|FAULT
--
-- The window manager starts it, with what Nebula told it of the process. One
-- that a Lua error stopped writes its own report before it ends.

local crashreport = use("/Kosmos/Libraries/crashreport.lua")
local code, pc, addr, thread, program, fault =
  tostring(args or ""):match("^(%-?%d+) (%d+) (%d+) (%d+) ([^|]+)|(.+)$")

if not program then
  print("crashreport: the window manager starts this when an app stops")
  return
end

-- The function the fault was in, when the program runs in an image of its own
-- on the disk, which keeps its functions' names.
local function where()
  local source = fs.read(program)
  local image = type(source) == "string" and source:match("\n%-%- kosmos: image ([%w%-_]+%.elf)")

  if not image then return nil end

  local ok, debugkit = pcall(use, "/Kosmos/Kits/debug")

  if not ok or type(debugkit) ~= "table" then return nil end

  local name, offset = debugkit.name(program:match("^(.*/)") .. image, math.tointeger(pc))

  return name and ("%s + 0x%x"):format(name, offset or 0)
end

local name = crashreport.name_of(program)
local path, why = crashreport.write{ program = program, name = name, fault = fault,
                                     code = code, pc = math.tointeger(pc),
                                     addr = math.tointeger(addr),
                                     thread = math.tointeger(thread), where = where() }

print(("crashreport: %s: %s"):format(name, path or tostring(why)))

use("/Kosmos/Libraries/notify.lua").post{
  title = ("%s stopped"):format(name),
  body = path and "Press here to see the report." or "There was no room for a report.",
  alert = true, open = path }

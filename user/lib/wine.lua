-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **Windows programs, for any Kosmos program** (`docs/windows.md` 2.4):
-- one run in Windows' sandbox, a file handed to the Windows window already
-- open, and what a program says about itself before it runs. Requests go
-- through `guestcontrol`, and `windows.sh`'s agent in the guest answers.
--
--   local n = wine.run(path)       a request; wine.answer(n) says how it went
--   wine.peek(path)                { name, arch, version, company, size, runs, installer }
--   wine.hand_over(path)           to the window already open, which asks first
--   wine.handed()                  the paths handed over since last asked
--   wine.programs()                { { id, name, folder, icon }, ... }, or nil
--   wine.open(id)                  an installed program opened
--   wine.launchers(program)        a launcher per program, kept in step

local files = use("/Kosmos/Libraries/files.lua")
local sandboxes = use("/Kosmos/Libraries/sandboxes.lua")
local guestcontrol = use("/Kosmos/Libraries/guestcontrol.lua")
local pe = use("/Kosmos/Libraries/pe.lua")
local launcherfolder = use("/Kosmos/Libraries/launcherfolder.lua")

local wine = {}

wine.DISK = sandboxes.disk_path("windows")
wine.CONTROL = files.parent(wine.DISK) .. "/Windows"

-- Where each program's launcher is, and its icon at 64.
wine.LAUNCHERS = "/Home/Deskbar/Windows"
wine.ICONS = wine.CONTROL .. "/icons"

local control = guestcontrol.new(wine.CONTROL)
local DOWNLOADS = "/Home/Downloads/"

-- Where the guest sees `path`: in its Downloads where it is there, else
-- copied into the control folder. Returns the guest's path, or nil and why.
local function guest_path(path)
  if path:sub(1, #DOWNLOADS) == DOWNLOADS then return "/root/Downloads/" .. path:sub(#DOWNLOADS + 1) end

  local name, why = control:copy_in(path)

  if not name then return nil, why end
  return "/kosmos/control/" .. name
end

-- Runs the program or installer at `path`. Returns the request's name, or
-- nil and why.
function wine.run(path)
  local at, why = guest_path(path)

  if not at then return nil, why end
  return control:request("run " .. at)
end

function wine.answer(n) return control:answer(n) end
function wine.hand_over(path) return control:hand_over(path) end
function wine.handed() return control:handed() end

-- What the file at `path` says about itself, and whether it runs here.
-- Returns its facts, or nil and why.
function wine.peek(path)
  local size = (fs.getattr(path) or {}).size or 0
  local cpu = (fs.read("/Devices/cpu") or {}).arch
  local name = path:match("([^/]+)%.[^./]+$") or path

  if path:lower():match("%.msi$") then
    return { name = name, installer = true, size = size, runs = pe.runs_on("x86", cpu) }
  end

  local p, why = pe.read(path)

  if not p then return nil, why end

  p.name = p.name or name
  p.runs = pe.runs_on(p.arch, cpu) and not p.dll
  return p
end

-- The programs installed, as the agent last listed them from Windows'
-- Start menu: each `{ id, name, folder, icon }`, `folder` where it is
-- installed, as Windows names it (C:\Program Files\...), and `icon` a
-- PNG's path or nil, sorted by name. Nil when Windows has not listed them
-- yet.
function wine.programs()
  local text = fs.read(wine.CONTROL .. "/programs.txt")

  if type(text) ~= "string" then return nil end

  local out = {}

  for line in text:gmatch("[^\n]+") do
    local id, name, _, dir = line:match("^([^\t]+)\t([^\t]*)\t([^\t]*)\t?(.*)$")

    if id then
      local icon = wine.CONTROL .. "/programs/" .. id .. ".png"
      local letter, rest = dir:match("dosdevices/(%a):(.*)$")

      if not letter then rest = dir:match("/drive_c(.*)$") letter = rest and "c" end
      if not letter then letter, rest = dir:match("^(%a):(\\.*)$") end
      out[#out + 1] = { id = id, name = name ~= "" and name or id,
                        folder = letter and (letter:upper() .. ":" .. (rest ~= "" and rest or "/")):gsub("/", "\\") or "",
                        icon = fs.getattr(icon) and icon or nil }
    end
  end

  table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
  return out
end

-- Opens the installed program `id`. Returns the request's name, or nil and
-- why.
function wine.open(id) return control:request("open " .. id) end

-- Runs the uninstaller of the program `id`. Returns the request's number,
-- or nil and why.
function wine.remove(id) return control:request("remove " .. id) end

-- Keeps `/Home/Deskbar/Windows` to one launcher per program, each starting
-- `program --open ID`. Returns what changed, or nil when nothing did, or
-- when Windows has not listed its programs yet.
function wine.launchers(program)
  local programs = wine.programs()

  if not programs then return nil end
  return launcherfolder.keep(wine.LAUNCHERS, wine.ICONS, program, programs)
end

return wine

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

local files = use("/Kosmos/Libraries/files.lua")
local sandboxes = use("/Kosmos/Libraries/sandboxes.lua")
local guestcontrol = use("/Kosmos/Libraries/guestcontrol.lua")
local pe = use("/Kosmos/Libraries/pe.lua")

local wine = {}

wine.DISK = sandboxes.disk_path("windows")
wine.CONTROL = files.parent(wine.DISK) .. "/Windows"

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

return wine

-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **One door to a sandbox's guest** (`docs/windows.md` 2.4): requests the
-- guest's agent answers, and files handed to a window already open. A
-- request is a line in a file in the control folder, which the sandbox
-- shares with its guest; the agent answers with a file beside it. Nothing
-- here waits: a request returns its name at once, and the caller asks
-- `answer` on its own clock. Android and Windows each have one.
--
--   local control = guestcontrol.new("/Sandboxes/Android")
--   local n = control:request("open org.fossify.notes")
--   control:answer(n)          nil until answered, then "ok" or "failed ..."
--   control:copy_in(path)      a file copied in for a request; its name
--   control:hand_over(path)    a path handed to the window already open
--   control:handed()           the paths handed over since last asked

local files = use("/Kosmos/Libraries/files.lua")

local guestcontrol = {}
local Control = {}
Control.__index = Control

local sent = 0

-- A name no other request of this process or another has.
local function fresh()
  sent = sent + 1
  return ("%d-%d"):format(sys.ticks() % 1000000000, sent)
end

-- Writes `text` whole at `at` .. `ext`, under a name nobody reads until it
-- is renamed. Returns true, or nil and why.
local function put(at, ext, text)
  local ok, why = fs.write(at .. ".tmp", text)

  if ok then ok, why = files.move(at .. ".tmp", at .. ext) end
  return ok, why
end

-- The door for the control folder `folder`.
function guestcontrol.new(folder)
  return setmetatable({ folder = folder }, Control)
end

-- A request: `line` for the agent. Returns its name, or nil and why.
function Control:request(line)
  local ok, why = files.make_folder(self.folder)

  if not ok then return nil, why end

  local n = fresh()

  ok, why = put(self.folder .. "/" .. n, ".req", line .. "\n")
  if not ok then return nil, why end

  return n
end

-- A file copied into the control folder, for a request to name. Returns
-- its name there, with the extension it had, or nil and why.
function Control:copy_in(path)
  local ok, why = files.make_folder(self.folder)

  if not ok then return nil, why end

  local name = fresh() .. (path:match("(%.[%w]+)$") or ""):lower()

  ok, why = files.copy(path, self.folder .. "/" .. name)
  if not ok then return nil, why end

  return name
end

-- The agent's answer to request `n`: nil while there is none, then "ok" or
-- "failed" and why, read once.
function Control:answer(n)
  local at = self.folder .. "/" .. n .. ".ans"

  if not fs.getattr(at) then return nil end

  local text = fs.read(at)

  fs.send(at, { type = "delete" })
  return (tostring(text or ""):gsub("%s+$", ""))
end

-- A path handed to the window already open, which offers it. Kept under
-- the path's own extension. Returns true, or nil and why.
function Control:hand_over(path)
  local folder = self.folder .. "/handed"
  local ok, why = files.make_folder(folder)

  if not ok then return nil, why end

  return put(folder .. "/" .. fresh(), (path:match("(%.[%w]+)$") or ".file"):lower(), path)
end

-- The paths handed over since the last call, each taken once.
function Control:handed()
  local folder = self.folder .. "/handed"
  local out = {}

  for _, name in ipairs(fs.list(folder) or {}) do
    if not name:match("%.tmp$") then
      local path = fs.read(folder .. "/" .. name)

      fs.send(folder .. "/" .. name, { type = "delete" })
      if type(path) == "string" and path ~= "" then out[#out + 1] = path end
    end
  end

  return out
end

return guestcontrol

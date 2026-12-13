-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **One door to Android** (`docs/androidapp.md` 2.4): its applications
-- installed, removed, opened and listed, for every Kosmos program. A
-- request is a file in the control folder, which Android's sandbox shares
-- as `/kosmos/control`, and the guest's agent answers it with a file beside
-- it. Nothing here waits: a request returns its name at once, and the
-- caller asks `answer` on its own clock.
--
--   local n = android.install("/Home/Downloads/notes.apk")
--   android.answer(n)       nil until answered, then "ok" or "failed ..."
--   android.open("org.fossify.notes")
--   android.apps()          { { package, name, icon }, ... }

local files = use("/Kosmos/Libraries/files.lua")

local android = {}

-- Android's disk, on the drive for sandboxes where the machine has one,
-- and the control folder beside it.
android.DISK = fs.getattr("/Sandboxes") and "/Sandboxes/android.img" or "/Home/Sandboxes/android.img"
android.CONTROL = files.parent(android.DISK) .. "/Android"

local sent = 0

-- Writes a request whole, under a name the agent ignores until it is
-- renamed. Returns its name, or nil and why.
local function request(line)
  local ok, why = files.make_folder(android.CONTROL)

  if not ok then return nil, why end

  sent = sent + 1
  local n = ("%d-%d"):format(sys.ticks() % 1000000000, sent)
  local at = android.CONTROL .. "/" .. n

  ok, why = fs.write(at .. ".tmp", line .. "\n")
  if ok then ok, why = files.move(at .. ".tmp", at .. ".req") end
  if not ok then return nil, why end

  return n
end

-- An APK installed: copied into the control folder, then asked for.
-- Returns the request's name, or nil and why.
function android.install(path)
  local ok, why = files.make_folder(android.CONTROL)

  if not ok then return nil, why end

  sent = sent + 1
  local copy = ("%d-%d.apk"):format(sys.ticks() % 1000000000, sent)

  ok, why = files.copy(path, android.CONTROL .. "/" .. copy)
  if not ok then return nil, why end

  return request("install " .. copy)
end

-- An application removed, by its package name.
function android.remove(package)
  return request("remove " .. package)
end

-- An application brought to the front of Android's screen.
function android.open(package)
  return request("open " .. package)
end

-- The agent's answer to request `n`: nil while there is none, then "ok" or
-- "failed" and why, read once.
function android.answer(n)
  local at = android.CONTROL .. "/" .. n .. ".ans"

  if not fs.getattr(at) then return nil end

  local text = fs.read(at)

  fs.send(at, { type = "delete" })
  return (tostring(text or ""):gsub("%s+$", ""))
end

-- The applications Android has a launcher for, as the agent last listed
-- them: each `{ package, name, icon, version, size, removable }`, `icon` a
-- PNG's path or nil and `size` in bytes, sorted by name. Android's own
-- applications are not removable.
function android.apps()
  local out = {}
  local folder = android.CONTROL .. "/apps"

  for _, e in ipairs(files.entries(folder) or {}) do
    local package = e.name:match("^(.+)%.txt$")

    if package then
      local icon = folder .. "/" .. package .. ".png"

      local text = tostring(fs.read(folder .. "/" .. e.name) or "")
      local name, facts = text:match("^([^\n]*)\n?([^\n]*)")
      local version, kb, removable = (facts or ""):match("^([^\t]*)\t(%d*)\t(%d*)")

      out[#out + 1] = { package = package, name = (name ~= "" and name) or package,
                        icon = fs.getattr(icon) and icon or nil, version = version or "",
                        size = (math.tointeger(tonumber(kb or "")) or 0) * 1024,
                        removable = removable == "1" }
    end
  end

  table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
  return out
end

return android

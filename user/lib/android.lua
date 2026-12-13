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
--   android.peek(path)      an APK's name, version, icon and whether it runs
--   android.room()          Android's disk: bytes used and whole, or nil
--   android.free()          bytes free on the drive its disk goes on, or nil
--   android.launchers(program)  a launcher per application, kept in step
--   android.hand_over(path)  an APK handed to the window already open
--   android.handed()         the APKs handed over since last asked

local files = use("/Kosmos/Libraries/files.lua")
local zip = use("/Kosmos/Libraries/zip.lua")
local apk = use("/Kosmos/Libraries/apk.lua")

local android = {}

-- Android's disk, on the drive for sandboxes where the machine has one,
-- and the control folder beside it.
android.DISK = fs.getattr("/Sandboxes") and "/Sandboxes/android.img" or "/Home/Sandboxes/android.img"
android.CONTROL = files.parent(android.DISK) .. "/Android"

-- Where each Android application's launcher is, and its icon at 64.
android.LAUNCHERS = "/Home/Deskbar/Android"
android.ICONS = android.CONTROL .. "/icons"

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

-- An APK handed to the Android window that is already open, which asks
-- whether to install it. Written under a name the window ignores until it
-- is renamed. Returns true, or nil and why.
function android.hand_over(path)
  local folder = android.CONTROL .. "/handed"
  local ok, why = files.make_folder(folder)

  if not ok then return nil, why end

  sent = sent + 1
  local at = ("%s/%d-%d"):format(folder, sys.ticks() % 1000000000, sent)

  ok, why = fs.write(at .. ".tmp", path)
  if ok then ok, why = files.move(at .. ".tmp", at .. ".apk") end
  return ok, why
end

-- The paths handed over since the last call, each taken once.
function android.handed()
  local folder = android.CONTROL .. "/handed"
  local out = {}

  for _, name in ipairs(fs.list(folder) or {}) do
    if name:match("%.apk$") then
      local path = fs.read(folder .. "/" .. name)

      fs.send(folder .. "/" .. name, { type = "delete" })
      if type(path) == "string" and path ~= "" then out[#out + 1] = path end
    end
  end

  return out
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

-- Android's disk as the agent last measured it: bytes used and bytes in
-- all, or nil before Android has run.
function android.room()
  local used, all = tostring(fs.read(android.CONTROL .. "/room.txt") or ""):match("^(%d+)%s+(%d+)")

  if not used then return nil end
  return tonumber(used) * 1024, tonumber(all) * 1024
end

-- The bytes free on the drive Android's disk is made on, from its disk
-- server's superblock, or nil where the drive does not say.
function android.free()
  local sb = fs.read((android.DISK:match("^(/[^/]+)") or "/Home") .. "/.super")

  if type(sb) ~= "table" or not sb.free_blocks or not sb.block_size then return nil end
  return sb.free_blocks * sb.block_size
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

-- Android's version for an SDK level, as a person knows it.
local VERSIONS = { [21] = "5", [22] = "5.1", [23] = "6", [24] = "7", [25] = "7.1", [26] = "8",
                   [27] = "8.1", [28] = "9", [29] = "10", [30] = "11", [31] = "12", [32] = "12L",
                   [33] = "13", [34] = "14", [35] = "15", [36] = "16" }

local ABIS = { ["arm64-v8a"] = "ARM 64-bit", ["armeabi-v7a"] = "ARM 32-bit",
               armeabi = "ARM 32-bit", x86_64 = "x86 64-bit", x86 = "x86 32-bit" }

--
-- **What an APK is, before it is installed**: `{ package, name, version,
-- size, android, needs, runs, icon }` - `android` the oldest Android it
-- takes ("8"), `needs` the processors it has code for in words, `runs`
-- whether this machine can run it, and `icon` its picture's bytes, PNG or
-- WebP, or nil. Nil and why when it is not an APK.
--
function android.peek(path)
  local got, list = zip.read_some(path, { "AndroidManifest.xml", "resources.arsc" }, 64 << 20)

  if not got then return nil, list end
  if not got["AndroidManifest.xml"] then return nil, path .. " is not an APK" end

  local m, why = apk.manifest(got["AndroidManifest.xml"])

  if not m then return nil, path .. ": " .. why end

  local t = got["resources.arsc"] and apk.table(got["resources.arsc"])
  local names = {}

  for _, e in ipairs(list) do names[#names + 1] = e.name end

  local abis, needs = apk.abis(names), {}
  local seen = {}

  for _, abi in ipairs(abis) do
    local words = ABIS[abi] or abi

    if not seen[words] then seen[words] = true needs[#needs + 1] = words end
  end

  local cpu = fs.read("/Devices/cpu") or {}
  local out = { package = m.package, name = apk.string(t, m.label) or m.package,
                version = tostring(apk.string(t, m.version) or ""),
                size = (fs.getattr(path) or {}).size or 0,
                android = VERSIONS[m.min_sdk] or (m.min_sdk and ("SDK " .. m.min_sdk)),
                needs = table.concat(needs, ", "), runs = apk.runs_on(abis, cpu.arch) }

  for _, file in ipairs(apk.files(t, m.icon)) do
    if file:match("%.png$") or file:match("%.webp$") then
      local some = zip.read_some(path, { file }, 4 << 20)

      out.icon = some and some[file]
      break
    end
  end

  return out
end

-- Android's icon at `from`, at 64 by 64, written to `to`. Returns true if
-- it was written.
local function icon64(from, to)
  local ok, p = pcall(gfx.png, fs.read(from) or "")

  if not ok or not p then return false end

  local pw, ph = p:size()
  local out = gfx.surface{ w = 64, h = 64 }

  out:fill(0, 0, 64, 64, 0)
  out:stretch(p, 0, 0, pw, ph, 0, 0, 64, 64, 255, true)
  return fs.write(to, gfx.encode_png(out, { alpha = true })) == true
end

local last

-- Keeps `/Home/Deskbar/Android` to one launcher per application, each
-- starting `program --open PACKAGE` with the application's own icon.
-- Returns what changed, as lines such as "wrote org.fossify.notes" and
-- "removed org.fossify.notes", or nil when nothing did.
function android.launchers(program)
  local apps = android.apps()
  local said = {}

  for _, app in ipairs(apps) do said[#said + 1] = app.package .. "=" .. app.name end
  said = table.concat(said, "\n")
  if said == last then return nil end
  last = said

  files.make_folder(android.LAUNCHERS)
  files.make_folder(android.ICONS)

  local wanted, changed = {}, {}

  for _, app in ipairs(apps) do
    local name = app.name:gsub("[/%c]", " ")
    local path = android.LAUNCHERS .. "/" .. name
    local icon = android.ICONS .. "/" .. app.package

    wanted[name] = true
    if app.icon and not fs.getattr(icon .. ".png") then icon64(app.icon, icon .. ".png") end

    local args = "--open " .. app.package
    local had = fs.getattr(path)

    if not (had and had.kind == "launcher" and had.args == args) then
      if not had then fs.write(path, "") end
      fs.setattr(path, { kind = "launcher", type = "launcher", program = program, args = args,
                         icon = fs.getattr(icon .. ".png") and icon or nil, title = app.name })
      changed[#changed + 1] = "wrote " .. app.package
    end
  end

  for _, name in ipairs(fs.list(android.LAUNCHERS) or {}) do
    local attrs = fs.getattr(android.LAUNCHERS .. "/" .. name)

    local package = attrs and tostring(attrs.args or ""):match("^%-%-open (%S+)")

    if not wanted[name] and package then
      fs.send(android.LAUNCHERS .. "/" .. name, { type = "delete" })
      changed[#changed + 1] = "removed " .. package
    end
  end

  if #changed == 0 then return nil end
  fs.write("/Running/Deskbar/menu", "reload")
  return changed
end

return android

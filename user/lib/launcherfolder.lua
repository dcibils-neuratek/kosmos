-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- **A folder of launchers kept in step with a list**: one launcher per
-- application a sandbox has, each starting `program --open ID` with the
-- application's own icon at 64. Android's applications and Windows'
-- programs are kept this way, in `/Home/Deskbar/Android` and
-- `/Home/Deskbar/Windows`.
--
--   launcherfolder.keep("/Home/Deskbar/Windows", icons, "/Home/Apps/Windows/windows.lua",
--                       { { id = "7-zip", name = "7-Zip File Manager", icon = png } })

local files = use("/Kosmos/Libraries/files.lua")

local launcherfolder = {}

-- What each folder was last kept to, so an unchanged list costs nothing.
local last = {}

-- Writes the PNG at `from` as a 64 by 64 PNG at `to`. Returns whether it did.
local function icon64(from, to)
  local ok, p = pcall(gfx.png, fs.read(from) or "")

  if not ok or not p then return false end

  local pw, ph = p:size()
  local out = gfx.surface{ w = 64, h = 64 }

  out:fill(0, 0, 64, 64, 0)
  out:stretch(p, 0, 0, pw, ph, 0, 0, 64, 64, 255, true)
  return fs.write(to, gfx.encode_png(out, { alpha = true })) == true
end

-- Keeps `folder` to one launcher per application in `apps`, each `{ id,
-- name, icon }` with `icon` a PNG's path or nil, and their icons in
-- `icons`. Returns what changed, as lines such as "wrote 7-zip" and
-- "removed 7-zip", or nil when nothing did.
function launcherfolder.keep(folder, icons, program, apps)
  local said = {}

  for _, app in ipairs(apps) do said[#said + 1] = app.id .. "=" .. app.name end
  said = table.concat(said, "\n")
  if said == last[folder] then return nil end
  last[folder] = said

  files.make_folder(folder)
  files.make_folder(icons)

  local wanted, changed = {}, {}

  for _, app in ipairs(apps) do
    local name = app.name:gsub("[/%c]", " ")
    local path = folder .. "/" .. name
    local icon = icons .. "/" .. app.id

    wanted[name] = true
    if app.icon and not fs.getattr(icon .. ".png") then icon64(app.icon, icon .. ".png") end

    local args = "--open " .. app.id
    local had = fs.getattr(path)

    if not (had and had.kind == "launcher" and had.args == args) then
      if not had then fs.write(path, "") end
      fs.setattr(path, { kind = "launcher", type = "launcher", program = program, args = args,
                         icon = fs.getattr(icon .. ".png") and icon or nil, title = app.name })
      changed[#changed + 1] = "wrote " .. app.id
    end
  end

  for _, name in ipairs(fs.list(folder) or {}) do
    local attrs = fs.getattr(folder .. "/" .. name)
    local id = attrs and tostring(attrs.args or ""):match("^%-%-open (%S+)")

    if not wanted[name] and id then
      fs.send(folder .. "/" .. name, { type = "delete" })
      changed[#changed + 1] = "removed " .. id
    end
  end

  if #changed == 0 then return nil end
  fs.write("/Running/Deskbar/menu", "reload")
  return changed
end

return launcherfolder

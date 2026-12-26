-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- machinename: the one name this machine has.
--
--   local machinename = use("/Kosmos/Libraries/machinename.lua")
--   machinename.get()            -- "KOSMOS" until one is chosen
--   machinename.set("studio")    -- kept as "STUDIO"; nil and why if it is not a name
--
-- Kept in /Home/Preferences/machine as `name`. Preferences' System page and
-- the Servers window set it, and file sharing shows it to other computers.
-- init reads the same file when it starts file sharing.

local prefs = use("/Kosmos/Libraries/prefs.lua")

local machinename = { DEFAULT = "KOSMOS", MAX = 15 }

-- `text` as Windows takes a computer's name: 1 to 15 letters, digits and
-- hyphens, in capitals. Nil and why otherwise.
function machinename.valid(text)
  local name = tostring(text or ""):match("^%s*(.-)%s*$"):upper()

  if name == "" then return nil, "Type a name" end
  if #name > machinename.MAX then return nil, "At most 15 characters" end
  if not name:match("^[%w%-]+$") or name:match("^%-") or name:match("%-$") then
    return nil, "Letters, digits and hyphens only"
  end

  return name
end

-- The name chosen; or the one file sharing had before there was one for
-- the machine; or the default.
function machinename.get()
  local sharing = prefs.read("servers").sharing

  return machinename.valid(prefs.read("machine").name)
      or type(sharing) == "table" and machinename.valid(sharing.hostname)
      or machinename.DEFAULT
end

-- `text` kept as the name. The name, or nil and why.
function machinename.set(text)
  local name, why = machinename.valid(text)

  if not name then return nil, why end

  local file = prefs.read("machine")

  file.name = name

  local ok, wrote = prefs.write("machine", file)

  if not ok then return nil, wrote end

  return name
end

return machinename

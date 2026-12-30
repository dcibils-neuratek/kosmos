-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The places inside applications that the launcher pad finds: a page of
-- Preferences, one of its settings, Network's VPN page, a command such as
-- Lock Screen (`docs/search.md`, Q8).
--
-- A place is { name, where, icon, words, kind, program, args }. `kind` is
-- "place" or "command", `words` the other words that find it, and `where`
-- what is shown under its name. A command may carry `press`, a row of the
-- application's own menu, or `message`, sent to the window manager.
--
-- An application declares its places in its opening comment:
--
--   -- kosmos: place wifi | Wi-Fi | wireless internet
--   -- kosmos: command more/Empty Trash | Empty Trash | delete files
--   -- kosmos: words files folders
--
-- `place` opens the application with that argument, `command` presses that
-- row of its menu, and `words` finds the application itself.

local places = {}

local function trim(s) return (tostring(s or ""):match("^%s*(.-)%s*$")) end

--
-- Reads an application's declared lines, as `fs.getattr` gives them in
-- `places`. Returns its places and the words that find the application.
--
function places.declared(lines, app)
  local out, words = {}, ""

  for line in (tostring(lines or "") .. "\n"):gmatch("(.-)\n") do
    local what, rest = line:match("^(%a+)%s+(.*)$")

    if what == "words" then
      words = trim(rest)
    elseif what == "place" or what == "command" then
      local value, name, found = rest:match("^(.-)|(.-)|(.*)$")

      if name and trim(name) ~= "" then
        local p = { kind = what, name = trim(name), words = trim(found), where = app.title,
                    icon = app.icon, program = app.program }

        if what == "place" then p.args = trim(value) else p.press = trim(value) end
        out[#out + 1] = p
      end
    end
  end

  return out, words
end

--
-- Preferences' pages, and the settings on each that a person changes, from
-- `settings.lua`. `read` reads a settings file, so a setting that is not
-- offered now is left out. A setting shown on two pages is listed once, on
-- the later one.
-- An exact size sits beside the row it belongs to, and is not listed itself.
--
local NOT_A_SETTING = { rows = true, machine = true, buttons = true, foot = true,
                        percent_step = true }

function places.of_settings(settings, read)
  local out, last = {}, {}

  local function add(name, where, words, args, id)
    local p = { kind = "place", name = name, where = where, words = words, args = args, id = id,
                icon = "preferences", program = "/Kosmos/Apps/preferences.lua" }

    out[#out + 1] = p
    if id then last[id] = p end
  end

  for _, c in ipairs(settings.CATEGORIES) do
    -- A category that opens another application is that application's.
    if not c.program then add(c.name, "Preferences", c.words or "", c.id, c.id) end

    for _, group in ipairs(c.program and {} or settings.groups(c.id, read)) do
      for _, it in ipairs(group.items) do
        local row = it.key or it.row

        if row and (it.label or "") ~= "" and it.label ~= c.name and not NOT_A_SETTING[it.kind] then
          local where = "Preferences \u{203a} " .. c.name

          if group.name ~= c.name and group.name ~= it.label then
            where = where .. " \u{203a} " .. group.name
          end

          add(it.label, where, (it.words and it.words .. " " or "") .. group.name:lower(),
              c.id .. " --row " .. row, tostring(it.file or c.id) .. "/" .. row)
        end
      end
    end
  end

  local kept = {}

  for _, p in ipairs(out) do
    if last[p.id] == p then kept[#kept + 1] = p end
  end

  return kept
end

-- The system's own commands, which belong to no application's menu.
function places.of_system()
  local power = "/Kosmos/Apps/power.lua"

  return {
    { kind = "command", name = "Lock Screen", where = "Kosmos", icon = "passwords", words = "password",
      hint = "Super L", message = { type = "lock" } },
    { kind = "command", name = "Restart", where = "Kosmos", icon = "power", words = "reboot",
      program = power, args = "restart" },
    { kind = "command", name = "Shut Down", where = "Kosmos", icon = "power", words = "off power",
      program = power, args = "shutdown" },
  }
end

return places

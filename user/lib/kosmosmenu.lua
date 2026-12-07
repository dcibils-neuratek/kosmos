-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The Kosmos menu's items: the sections of `/Kosmos/Deskbar` and
-- `/Home/Deskbar` as submenus of launchers (`deskbarmenu.lua` reads the
-- tree), then Restart and Shut Down.
--
--   local kosmosmenu = use("/Kosmos/Libraries/kosmosmenu.lua")
--   win:open_menu(x, y, kosmosmenu.items(sections, {
--     say = function(text) print("bar: " .. text) end,
--     launching = function(item) ... end,   -- optional, before the launch
--   }))
--
-- **The Deskbar's, and the launcher pad's**: one place builds it, so the
-- two cannot drift apart. It was moved here from the Deskbar when Pewter's
-- menu bar wanted the same menu (`docs/pewter.md` P3); Pewter was removed
-- on 29 November 2026, and the launcher pad still shares it.
--
-- Launching goes through the window manager rather than happening here,
-- because starting a windowed program means handing the new process an
-- endpoint to the desktop, and a bar does not hold that endpoint. The same
-- argument keeps the power items there: the authority to end every process
-- at once lives in one place, and what this menu sends is a request rather
-- than a right.

local menudata = use("/Kosmos/Libraries/deskbarmenu.lua")

local M = {}

--
-- A launcher's row. The program it starts and the arguments it starts with
-- are attributes of its file, and both go in the `launch` message: the
-- same message Tracker sends when a launcher on the desktop is opened.
-- `path` is the file, so a right press on the row has something to edit.
--
-- `how.mark`, when given, says how an application stands in the update at
-- login (`docs/updating.md`): `{ mark, words }` - a fraction and "9 of 15
-- MB", or `waiting` and "Waiting" - which its row wears instead of its own.
--
-- The request is not waited for: the window manager answers at once and
-- says in its list what happened, so the bar is free to breathe while the
-- program starts (`docs/launching.html`). `launching`, when the bar gives
-- one, is told first - the Deskbar puts the button up from what the row
-- already knows, its name and picture.
--
local function launcher(item, how)
  return {
    text = menudata.shown(item),
    icon = item.icon or "app",
    path = item.path,
    -- Not quite here: offered by the package server, or made for another
    -- Kosmos - its mark, and what a click brings (`docs/packages.md` P6).
    -- The window manager does the bringing, so the click is the same.
    install = (how.mark and how.mark(item.program) or {}).mark or item.install,
    hint = (how.mark and how.mark(item.program) or {}).words or item.hint,
    on_choose = function()
      if item.program == "" then
        how.say(item.name .. ": a launcher that names no program")
        return
      end

      if how.launching then how.launching(item) end

      local ok, why = fs.send("/Running/wm", { type = "launch",
                                               program = item.program,
                                               args = item.args, wait = false })

      how.say(ok and ("starting " .. item.program)
              or ("could not: " .. tostring(why)))
    end,
  }
end

--
-- A folder's rows, and a folder inside it is a submenu. The order is the
-- tree's - submenus first, then launchers, each by name - because the
-- order a person sees should be the order the tree has.
--
local function folder_items(items, how)
  local out = {}

  for _, item in ipairs(items) do
    if item.folder then
      out[#out + 1] = { text = item.name, icon = "folder",
                        folder = true, path = item.path,
                        submenu = folder_items(item.items, how) }
    else
      out[#out + 1] = launcher(item, how)
    end
  end

  if #out == 0 then out[1] = { text = "Empty", disabled = true } end

  return out
end

M.folder_items = folder_items

--
-- The menu's sections, read from the tree: four layers - the menu that
-- ships, what the package server offers beneath the applications installed
-- in `/Home/Apps`, and the person's own on top (`deskbarmenu.layers`). A launcher to a program
-- that is gone is not shown: `programs` is what `/Kosmos/Apps` declared,
-- read here when the bar has not read it already. About fifty messages to
-- the disk server, so a bar reads it once and again when told.
--
function M.sections(programs)
  local types = use("/Kosmos/Libraries/filetypes.lua")

  return menudata.layers(fs, M.installed(types), menudata.present(programs or menudata.programs(fs), fs.program),
                         M.offered())
end

--
-- **The installed applications, each stale one marked; and the ones the
-- package server offers** (`docs/packages.md` P6): the Deskbar's menu and
-- the launcher pad ask these, from files on the disk - the kept index, a
-- folder's manifest - and never the server.
--
function M.installed(types)
  local packages = use("/Kosmos/Libraries/packages.lua")

  types = types or use("/Kosmos/Libraries/filetypes.lua")

  return menudata.installed(types.installed(fs), types.declared,
                            function(app) return packages.stale(app.program) end)
end

function M.offered()
  return menudata.offered(use("/Kosmos/Libraries/packages.lua").offered_apps(fs))
end

--
-- **Lock Screen, Restart and Shut Down**, as rows: the menu's last three,
-- and quick settings' three buttons at its top right
-- (`docs/quicksettings.md`), which call this rather than copy it. Each
-- has `text`, `icon` (a picture for a menu row), `button_icon` (a line icon for
-- a button), `hint` and `on_choose`; `how.say` is told what is happening.
--
function M.power_items(how)
  return {
    {
      -- The lock (`docs/login.md` L3), as Super+L: the window manager's to
      -- show, since only it owns every key. Its key beside it, as every
      -- menu row with one has (`hig.md` 4.3).
      text = "Lock Screen",
      icon = "passwords",
      button_icon = "secure",
      hint = "Super L",
      on_choose = function()
        how.say("locking")
        fs.send("/Running/wm", { type = "lock" })
      end,
    },
    {
      text = "Restart",
      icon = "power",
      button_icon = "restart",
      on_choose = function()
        how.say("restarting")
        fs.send("/Running/wm", { type = "power", action = "restart" })
      end,
    },
    {
      text = "Shut Down",
      icon = "power",
      button_icon = "power",
      on_choose = function()
        how.say("shutting down")
        fs.send("/Running/wm", { type = "power", action = "off" })
      end,
    },
  }
end

function M.items(sections, how)
  local items = {}

  for _, section in ipairs(sections) do
    -- The folder's own name, which is what the menu shows: `seed` made it
    -- once, when a program's lower-case `kosmos: section` became a folder,
    -- and from then on the name on the screen is the name on the disk.
    items[#items + 1] = { text = section.name, icon = "folder",
                          submenu = folder_items(section.items, how) }
  end

  if #items == 0 then
    items[1] = { text = "Empty", disabled = true }
  end

  --
  -- Restart and Shut Down, at the bottom behind a separator. BeOS put them
  -- here and so does every desktop since - and the separator is doing real
  -- work: everything above it starts something and these end everything,
  -- and a menu that mixed the two would eventually be a machine somebody
  -- turned off while reaching for a calculator.
  --
  items[#items + 1] = { separator = true }

  for _, item in ipairs(M.power_items(how)) do items[#items + 1] = item end

  return items
end

return M

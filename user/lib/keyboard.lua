-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- keyboard: which layout the keyboard types, chosen and handed to the console.
--
--   local keyboard = use("/Kosmos/Libraries/keyboard.lua")
--   keyboard.chosen()            -- "latam", or "us" until one is chosen
--   keyboard.apply()             -- the chosen one, given to the console
--   keyboard.apply("es")         -- this one, for now
--   keyboard.choose("latam")     -- kept in /Home/Preferences/keyboard, and applied
--   keyboard.layouts()           -- { "es", "latam", "us", "us-intl" }
--
-- `docs/keys.md` K3. A layout is a `.keys` file in `/Kosmos/Keyboards`,
-- made at build time from xkeyboard-config by `tools/xkb2keys.py`. The
-- console server turns keys into characters with the Keymap Kit, and this
-- is the one place a layout is chosen and handed to it: by the window
-- manager when it starts and when Preferences changes it, and by init at
-- boot so the machine's own prompt types it too.
--
-- The file is read here and the Keymap Kit parses it in this process
-- (`fs.keyboard_layout`), so a damaged file is this process's to report and
-- never the console's to read. A new machine types US until a layout is
-- chosen (decision 10).

local prefs = use("/Kosmos/Libraries/prefs.lua")

local keyboard = {}

keyboard.DIR = "/Kosmos/Keyboards"
keyboard.DEFAULT = "us"
keyboard.CONSOLE = "/Devices/console"

-- A layout's name is a word: what a file in `/Kosmos/Keyboards` is called,
-- less `.keys`, and never a path.
local function named(name)
  return type(name) == "string" and name:match("^[%w][%w_%-]*$") ~= nil
end

-- The layouts there are, by name, sorted.
function keyboard.layouts()
  local names = {}

  for _, entry in ipairs(fs.list(keyboard.DIR) or {}) do
    local file = type(entry) == "table" and entry.name or entry
    local name = type(file) == "string" and file:match("^(.+)%.keys$")

    if named(name) then names[#names + 1] = name end
  end

  table.sort(names)
  return names
end

-- The layout chosen in Preferences, or the default.
function keyboard.chosen()
  local layout = prefs.read("keyboard").layout

  return named(layout) and layout or keyboard.DEFAULT
end

-- `name`, or the chosen one, given to the console. Its full name back -
-- "Spanish (Latin American)" - or nil and why.
function keyboard.apply(name)
  name = name or keyboard.chosen()

  if not named(name) then
    return nil, ("%q is not a layout's name"):format(tostring(name))
  end

  local text, why = fs.read(keyboard.DIR .. "/" .. name .. ".keys")

  if type(text) ~= "string" then
    return nil, ("no layout %q%s"):format(name, why and (": " .. tostring(why)) or "")
  end

  local full, refused = fs.keyboard_layout(keyboard.CONSOLE, text)

  if not full then
    return nil, ("%s.keys: %s"):format(name, tostring(refused))
  end

  return full
end

-- `name` kept as the layout, and given to the console. Its full name back,
-- or nil and why; a layout the console refused is not kept.
function keyboard.choose(name)
  local full, why = keyboard.apply(name)

  if not full then return nil, why end

  local file = prefs.read("keyboard")

  file.layout = name

  local ok, wrote = prefs.write("keyboard", file)

  if not ok then return nil, wrote end

  return full
end

return keyboard

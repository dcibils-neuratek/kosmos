-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- keyboard: which layout the keyboard types, chosen and handed to the console.
--
--   local keyboard = use("/Kosmos/Libraries/keyboard.lua")
--   keyboard.chosen()            -- "latam", or "us" until one is chosen
--   keyboard.apply()             -- the chosen one, given to the console
--   keyboard.apply("es")         -- this one, for now
--   keyboard.choose("latam")     -- kept in /Home/Preferences/keyboard, and applied
--   keyboard.layouts()           -- { "es", "latam", "us", "us-intl" }
--   keyboard.keys("latam")       -- what each key types, for a picture of it
--   keyboard.xkb()               -- "latam:", "us:intl": the chosen one in Linux's words
--   keyboard.repeat_chosen()     -- 500, 33: the delay and interval, in ms
--   keyboard.set_repeat(400, 25) -- kept, and given to the console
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

-- The layouts Preferences offers, in its order, by the names people use.
keyboard.OFFERED = { { "latam", "Latin American" }, { "es", "Spanish" },
                     { "us", "US" }, { "us-intl", "US International" } }

-- Repeat's steps: the delay from long to short, the interval from slow to
-- fast. The defaults are the Keymap Kit's, 500 and 33.
keyboard.DELAYS    = { 1000, 800, 650, 500, 400, 300, 250 }
keyboard.INTERVALS = { 100, 80, 60, 45, 33, 25, 20 }
keyboard.DELAY, keyboard.INTERVAL = 500, 33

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

  fs.keyboard_repeat(keyboard.CONSOLE, keyboard.repeat_chosen())
  return full
end

-- What each key of layout `name` types (`con.layout_keys`), or nil and why.
function keyboard.keys(name)
  if not named(name) then return nil, "not a layout's name" end

  local text, why = fs.read(keyboard.DIR .. "/" .. name .. ".keys")

  if type(text) ~= "string" then return nil, why or "no such layout" end
  return fs.keyboard_keys(text)
end

-- The chosen layout as xkb's layout and variant, for Linux in a sandbox.
function keyboard.xkb()
  local name = keyboard.chosen()

  if name == "us-intl" then return "us:intl" end
  return name .. ":"
end

-- The repeat chosen, delay and interval in milliseconds, or the defaults.
function keyboard.repeat_chosen()
  local file = prefs.read("keyboard")
  local delay, interval = tonumber(file.repeat_delay_ms), tonumber(file.repeat_interval_ms)

  return delay or keyboard.DELAY, interval or keyboard.INTERVAL
end

-- A repeat kept and given to the console. True, or nil and why; one the
-- console refuses is not kept.
function keyboard.set_repeat(delay_ms, interval_ms)
  local ok, why = fs.keyboard_repeat(keyboard.CONSOLE, delay_ms, interval_ms)

  if not ok then return nil, why end

  local file = prefs.read("keyboard")

  file.repeat_delay_ms, file.repeat_interval_ms = delay_ms, interval_ms
  return prefs.write("keyboard", file)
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

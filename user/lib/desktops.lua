-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
--
-- The desktop, read from its file.
--
-- **A desktop is a file** (`docs/pewter.md`, agreed 7 November 2026):
-- `/Kosmos/Desktops/Astra.desktop`, `user/desktops/` in the tree, in a
-- look's `key = value` format and read by its line reader
-- (`theme.lines`). It names the programs that are the desktop, which the
-- window manager starts, and the desktop's style.
--
-- There were three, Astra, Pewter and Starlight, and a chooser between
-- them. Pewter and Starlight were removed on 29 November 2026 - Diego: "ive
-- decided i want to remove the pewter and starlight desktops and just
-- leave astra" - and the choosing with them: `/Kosmos/Desktops` is in the
-- image, so nobody can add a fourth, and a choice of one is no choice.
-- What stays is the file, because which programs make the desktop, and in
-- what order, is data rather than code in the window manager.
--
-- **Read by the two programs that care**: the loader names its rows from
-- it, and the window manager starts what it names. If each read the file
-- its own way, they could disagree about what the desktop is.
--
local theme = use("/Kosmos/Libraries/theme.lua")

local M = {}

M.DIR = "/Kosmos/Desktops"

-- The desktop: the one there is.
M.DEFAULT = "Astra"

-- The keys a desktop file may say. Anything else is a complaint, so a
-- word misspelt is told rather than quietly doing nothing.
local KEYS = { name = true, says = true, shell = true, background = true,
               flat = true, title_bars = true, shadow = true }

--
-- **The style a desktop wears, which no look can** (Diego, 18 November
-- 2026: "desktop style is the way it works and looks", "the theme is
-- colors and transparency"). Each `yes` or `no`, but for the shadow:
--
--   - `flat`: a hairline where a bevel would be (`theme.lua`);
--   - `title_bars`: a maximised window leaves room for a bar, or its
--     header is its title bar and it has the screen's width;
--   - `shadow`: how far a window's shadow reaches, in points.
--
-- `theme.STYLE_NONE` is each where a file does not say it.
--
M.STYLE = theme.STYLE

-- A comma-separated list, each word trimmed, the empty ones dropped.
local function words(value)
  local out = {}

  for word in tostring(value or ""):gmatch("[^,]+") do
    word = word:match("^%s*(.-)%s*$")

    if word ~= "" then out[#out + 1] = word end
  end

  return out
end

--
-- A desktop from a file's text: `{ name, says, shell = { "a", "b:words" },
-- background = { a = true }, flat, title_bars, shadow }`, and the lines it
-- did not understand. A desktop that names no shell is refused, since
-- starting it would start nothing and leave a screen with no way to start
-- anything.
--
function M.parse(text, stem)
  local d = { name = stem, says = "", shell = {}, background = {} }

  for k, v in pairs(theme.STYLE_NONE) do d[k] = v end
  local said = {}

  for n, key, value in theme.lines(text) do
    if not key then
      said[#said + 1] = ("line %d: not `key = value`"):format(n)
    elseif not KEYS[key] then
      said[#said + 1] = ("line %d: a desktop has no `%s`"):format(n, key)
    elseif key == "shell" then
      d.shell = words(value)
    elseif key == "background" then
      for _, w in ipairs(words(value)) do d.background[w] = true end
    elseif key == "shadow" then
      local v = math.tointeger(tonumber(value))

      if v and v >= 0 and v <= theme.METRIC_MOST then
        d.shadow = v
      else
        said[#said + 1] = ("line %d: `shadow` is a number of points from 0 to %d, not `%s`")
                          :format(n, theme.METRIC_MOST, value)
      end
    elseif theme.STYLE_NONE[key] ~= nil then
      if value == "yes" or value == "no" then
        d[key] = (value == "yes")
      else
        said[#said + 1] = ("line %d: `%s` is yes or no, not `%s`"):format(n, key, value)
      end
    else
      d[key] = value
    end
  end

  if #d.shell == 0 then
    return nil, "it names no shell to start", said
  end

  return d, nil, said
end

-- One, by its name: `Astra` reads `/Kosmos/Desktops/Astra.desktop`.
function M.read(name)
  name = tostring(name or "")

  if not name:match("^[%w][%w _%-]*$") then
    return nil, ("%q is not a desktop's name"):format(name)
  end

  local text, why = fs.read(M.DIR .. "/" .. name .. ".desktop")

  if type(text) ~= "string" then
    return nil, ("there is no desktop called %s (%s)"):format(name, tostring(why))
  end

  return M.parse(text, name)
end

return M

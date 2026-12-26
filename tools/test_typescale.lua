-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- The type scale held on the host (`docs/astra.md` 3.2, decision 5, A1;
-- `hig.md` 11a): `theme.scale` is the steps agreed, each a size on a role
-- every look names, and no application or library picks a size of its own
-- with a number written into a `ui.sized` call - but those listed below,
-- each with why.
--
--   build/host/lua tools/test_typescale.lua
--
-- What it does not see: a size kept in a named constant (`ui.sized("ui",
-- NUMBER_PX)`) or worked out (Text Editor's headings, a fraction of the
-- body). Those are an application's own drawing - Calculator's keys, the
-- launcher pad's search - and a check that chased them would be reading
-- intentions. A literal is the one kind that is plainly a choice made in
-- passing.

local theme = dofile("user/lib/theme.lua")

local checks, fails = 0, 0

local function check(ok, what)
  checks = checks + 1

  if not ok then
    fails = fails + 1
    print("  FAIL: " .. what)
  end
end

-- The steps, as agreed.
local WANT = {
  caption = { role = "label",   px = 13 },
  small   = { role = "text",    px = 15 },
  page    = { role = "heading", px = 22 },
  display = { role = "title",   px = 28 },
  figure  = { role = "title",   px = 72 },     -- Weather's temperature (weather.md decision 6)
}

local roles = {}

for _, r in ipairs(theme.roles) do roles[r] = true end

local n = 0

for name, step in pairs(theme.scale) do
  n = n + 1
  check(WANT[name] ~= nil, "a step nobody agreed: " .. name)
  check(roles[step.role], name .. " is on " .. tostring(step.role) .. ", which is no role")

  if WANT[name] then
    check(step.role == WANT[name].role and step.px == WANT[name].px,
          ("%s is %s %s, not %s %d"):format(name, tostring(step.role), tostring(step.px),
                                            WANT[name].role, WANT[name].px))
  end
end

check(n == 5, ("%d steps besides body and title, not 5"):format(n))
-- The radii beside the sizes (`theme.radius`, `docs/hig.md` 2.3): a
-- control 7, a card 10 as a window is, and what floats 18.
local R = theme.radius
check(type(R) == "table", "theme.radius is missing")
if type(R) == "table" then
  check(R.control == 7, "a control's radius is " .. tostring(R.control) .. ", not 7")
  check(R.card == 10, "a card's radius is " .. tostring(R.card) .. ", not 10")
  check(R.window == theme.CORNER, "a window's radius is not theme.CORNER")
  check(R.float == 18, "a floating surface's radius is " .. tostring(R.float) .. ", not 18")
  local k = 0
  for _ in pairs(R) do k = k + 1 end
  check(k == 4, ("%d radii, not 4"):format(k))
end

check(theme.fonts.text.px == 18 and theme.fonts.title.px == 18 and theme.fonts.heading.px == 18,
      "body, title and the group heading are not all 18")

-- Every literal size, held to the list. Each entry is a file and how many
-- literal calls it may have, and why.
local ALLOWED = {
  -- A letter drawn as a picture, its size the picture's: the look's
  -- thumbnail in Preferences, and JetSki's start page's letter tiles.
  ["user/bin/apps/preferences.lua"]    = { 1, "title 15, the K on the Kosmos look's thumbnail" },
  ["user/installed/JetSki/startpage.lua"] = { 1, "title 26, a site's letter on its tile" },
}

-- Every literal radius from 8 up - a card's size, where a token was meant -
-- held to its own list (`theme.radius`, `docs/astra.md` 3.1). Smaller ones
-- are details inside pictures: a key's bevel, an icon's dot. A circle or a
-- pill is written as half its height (`22 // 2`), which says what it is.
local ALLOWED_RADIUS = {
  -- Flight's panels are an instrument's, in its own colours, over the
  -- picture of a cockpit rather than over a window (`docs/flight.html`).
  ["user/installed/Flight/flight.lua"] = { 7, "the cockpit's chips, buttons and menu" },
}

-- A call is read whole, however many lines it takes: `pending` holds the
-- lines of one still open, and the radius is the number that closes it.
local pending, depth = nil, 0

local function radius_literal(line)
  if line:match("^%s*%-%-") then return false end

  local _, open = line:gsub("%(", "")
  local _, shut = line:gsub("%)", "")

  if pending then
    pending, depth = pending .. " " .. line, depth + open - shut
    if depth > 0 then return false end
    line, pending = pending, nil
  elseif line:match("[fr][ia][lm][le]_round%(") then
    if open > shut then
      pending, depth = line, open - shut
      return false
    end
  else
    return false
  end

  local n = line:match(",%s*(%d+)%)%s*$") or line:match(",%s*(%d+)%)%s+end%s*$")
  return n ~= nil and tonumber(n) >= 8
end

-- The monospace face is outside the scale: the terminal, Log View and a
-- fingerprint each have a size of their own, which a person changes.
local function mono(line) return line:match('ui%.sized%(%s*"mono"') ~= nil end

-- The files, handed over by `make host-check`: every Lua file under
-- user/bin, user/lib, user/installed and user/desktops.
local seen, seen_r = {}, {}

check(#arg > 100, ("%d files handed over; the check reads nothing without them"):format(#arg))

for _, path in ipairs(arg) do
  do
    local f = io.open(path)
    local count, at = 0, {}
    local rcount, rat = 0, {}
    pending, depth = nil, 0
    local i = 0
    local button_at = -100

    for line in f:lines() do
      i = i + 1

      -- A button is drawn by the kit, inside a row too (`g:button`), so
      -- every one has the size and the edge of `docs/hig.md` 8.
      if path:match("^user/bin/apps/") then
        if line:match("function [%w_.]*button[%w_]*%(g,") then button_at = i end
        check(not (line:match("fill_round%(") and i - button_at < 8),
              ("%s:%d draws a button of its own; use g:button"):format(path, i))
      end

      if radius_literal(line) then
        rcount = rcount + 1
        rat[#rat + 1] = i
      end

      if line:match('ui%.sized%(%s*"[%w_]+"%s*,%s*%d+') and not mono(line)
         and not line:match("^%s*%-%-") then
        count = count + 1
        at[#at + 1] = i
      end
    end

    f:close()

    if rcount > 0 then
      local allowed = ALLOWED_RADIUS[path]

      seen_r[path] = true
      check(allowed and rcount <= allowed[1],
            ("%s rounds %d corner%s by a number of its own (line %s); use theme.radius"
             .. ".control, .card, .window or .float, or half a circle's size")
              :format(path, rcount, rcount == 1 and "" or "s", table.concat(rat, ", ")))
    end

    if count > 0 then
      local allowed = ALLOWED[path]

      seen[path] = true
      check(allowed and count <= allowed[1],
            ("%s picks %d size%s of its own (line %s); draw in a step of the scale, "
             .. "ui.type(\"caption\"|\"small\"|\"page\"|\"display\")")
              :format(path, count, count == 1 and "" or "s", table.concat(at, ", ")))
    end
  end
end

-- A file on the list that no longer needs to be: the list shrinks with it.
for path in pairs(ALLOWED_RADIUS) do
  check(seen_r[path], path .. " is on the radius list and rounds by no number now; take it off")
end

for path, allowed in pairs(ALLOWED) do
  check(seen[path], path .. " is on the list and picks no size of its own now; take it off")
end

if fails > 0 then
  print(("FAIL: %d of %d checks on the type scale"):format(fails, checks))
  os.exit(1)
end

print(("PASS: %d checks on the type scale (caption 13, small 15, page 22, display 28, figure 72 on "
       .. "their roles; no literal size outside the %d files listed)"):format(checks, (function()
         local k = 0
         for _ in pairs(ALLOWED) do k = k + 1 end
         return k
       end)()))

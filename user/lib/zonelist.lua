-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- zonelist: the time zones as cities, searched and chosen.
--
--   local zonelist = use("/Kosmos/Libraries/zonelist.lua")
--   zonelist.words("America/Montevideo")   -- "Montevideo, America"
--   zonelist.keep("America/Montevideo")    -- the machine's zone from now on
--   zonelist.from_network()                -- true when the network gave it
--   zonelist.view{ w = 380, rows = 6 }     -- a search field over the cities
--
-- Preferences' Date & Time page and Welcome's first page use it.

local prefs = use("/Kosmos/Libraries/prefs.lua")
local clock = use("/Kosmos/Libraries/clock.lua")
local tzif = use("/Kosmos/Libraries/tzif.lua")
local timesync = use("/Kosmos/Libraries/timesync.lua")

local zonelist = {}

-- A zone as a person reads it: "Montevideo, America".
function zonelist.words(name)
  local region, place = tostring(name):match("^([^/]+)/(.+)$")

  if not place then return tostring(name) end
  return ("%s, %s"):format(place:gsub("_", " "):gsub("/", ", "), region)
end

-- Keeps `name` as the zone a person chose, or none for the fixed offset.
-- The network's answer stops replacing it. True, or false and why.
function zonelist.keep(name)
  local t = prefs.read("clock") or {}

  t.zone, t.auto_zone = name, false
  return prefs.write("clock", t)
end

-- Whether the zone in force is the one `timed` found from the network.
function zonelist.from_network()
  local zone = clock.zone()

  return zone ~= nil and prefs.read("clock").auto_zone ~= false and timesync.read().zone == zone
end

-- A view `w` wide: a search field, and `rows` rows of the cities matching
-- it, with the one in force selected. `spec.filter` is the search to start
-- from, and `spec.on_filter(text)` hears it change. `spec.on_choose(name)`
-- hears a city pressed or reached with the arrows, and `spec.on_open(name)` one opened, or Return in
-- the field. The view has
-- `field` and `list`, and `view:chosen()` is the selected zone's name.
function zonelist.view(spec)
  local ui = use("/Kosmos/Libraries/ui.lua")
  local list_h = 4 + (spec.rows or 6) * ui.metrics.row
  local box = ui.view{ x = spec.x or 0, y = spec.y or 0, w = spec.w, h = 34 + list_h }
  local list = ui.list{ x = 0, y = 34, w = spec.w, h = list_h, items = {}, bare = true,
                        arrows_choose = true }
  local names, current = {}, clock.zone()

  local function fill(text)
    local items, want = {}, text:lower()

    names, list.selected = {}, 0

    for _, c in ipairs(tzif.cities()) do
      local said = zonelist.words(c.name)

      if want == "" or said:lower():find(want, 1, true) then
        items[#items + 1] = said
        names[#items] = c.name
        if c.name == current then list.selected = #items end
      end
    end

    -- One match is the one meant, so Return or a button takes it.
    if #items == 1 then list.selected = 1 end
    list.items = items
  end

  function box:chosen() return names[list.selected] end

  box.list = list
  box.field = ui.field{ x = 0, y = 0, w = spec.w, text = spec.filter or "", hint = "Search cities",
                        on_change = function(_, text)
                          fill(text)
                          if spec.on_filter then spec.on_filter(text) end
                        end }

  -- A press on the row already selected counts too: it may be the only match.
  list.on_select = function()
    local name = box:chosen()

    if name and spec.on_choose then spec.on_choose(name) end
  end

  local function open()
    local name = box:chosen()

    if name and spec.on_open then spec.on_open(name) end
  end

  list.on_open, box.field.on_enter = open, open

  fill(spec.filter or "")
  box:add(box.field)
  box:add(list)
  return box
end

return zonelist
